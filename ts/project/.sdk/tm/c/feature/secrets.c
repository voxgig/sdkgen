// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The c port of
// tm/ts/src/feature/secrets/SecretsFeature.ts, following the GO port's
// structure (tm/go/feature/secrets_feature.go) - same contract, c idiom.
//
// The credential option keeps exactly its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a `memory` store named `options` - so an explicit value always
// wins, by sekreto's own first-hit rule rather than by special-case logic.
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
// vault never degrades into an unauthenticated request.
//
// WHERE RESOLUTION HAPPENS, and why it is not the PreSpec hook. c's hook
// slot is `void (*hook)(Feature*, const char*, Context*)` (core/sdk.h): a
// hook cannot fail an operation the way ts's awaited rejection can - and
// sdk_direct / sdk_graphql run no feature hooks at all (Main.fragment.c's
// sdk_raw_request calls utility_fetch directly). So, exactly as in go and
// rust, resolution happens at the TRANSPORT SEAM: `Utility.fetcher`, the
// one place every wire path crosses (entity ops through make_request,
// the raw paths through sdk_raw_request, both reading the client's one
// Utility). The wrapper refuses to send while the last resolution stands
// failed, which is fail-closed for the entity pipeline and the raw paths
// alike, with one implementation.
//
// WHERE THE CREDENTIAL LIVES, and why it is not the options map. As in
// every port, this feature never writes the credential option. prepare_auth
// places the credential from the client's options on every request, and
// this feature re-places it at the seam from a value it holds itself -
// same construction, same suppression rules - so `sdk_options` stays
// exactly what the caller passed, and the raw paths and the entity path
// cannot disagree about it. (go's structural rule, kept here for the same
// reason even though c is single threaded.)
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which buys a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when
// a response status in `exchange.statuses` (401) says it is spent the
// wrapper buys another and retries the same request once. Test mode buys
// nothing and answers with a deterministic fake token.
//
// THE c-SPECIFIC SEAMS, stated because the parity table cannot check them:
//
//   * A live provider object cannot travel in the options: voxgig_value is
//     a closed union (UNDEF|NULL|BOOL|INT|DOUBLE|STRING|LIST|MAP|FUNC|
//     SENTINEL), so go's `providers: [&customProvider{}]` has no c spelling.
//     The answer is the `custom` pseudo-kind: a providers entry that is a
//     FUNC, or a map `{ kind: "custom", lookup: <FUNC>, name?: "..." }`,
//     bridged by a sek_provider whose lookup calls the FUNC through
//     call_vfn - the same shape options.system.fetch and the retry
//     feature's injected sleep already use. The FUNC is handed the secret
//     NAME and answers a STRING (a hit), Noval/Null (a MISS - the chain
//     continues) or a map `{ "__err__": "..." }` (an ERROR - the operation
//     fails). Conflating the last two is the failure this library exists
//     to prevent.
//
//   * The exchange goes through fetcher_util, the SDK's own transport
//     beneath every feature's wrapper: options.system.fetch when supplied,
//     else the SDK's own client (utility/http.c).
//
//   * sek_new is documented NOT REENTRANT (a file-scope slot for the
//     duration of the call). It runs once, in the client constructor,
//     which is single threaded by core/context.c's own declaration; the
//     same declaration is what lets this port drop go's mutex / in-flight
//     promise apparatus. The pool a chain is built from is never freed:
//     the c SDK is never-free (core/sdk.h "MEMORY MODEL"), and plugin's
//     C port holds its declarations in a process arena regardless.

#include "sdk.h"

#include "secrets.h"

#include "sekreto.h"

#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

typedef struct {
  // The client-credentials grant; else the refresh-token grant.
  bool client;
  const char* path;
  const char* url;
  const char* method;
  const char* request;
  const char* response;
  const char* scope;
  int64_t* statuses;
  size_t nstatuses;
  int64_t retries;
  bool sameorigin;
} SecretsExchange;

#define SECRETS_GRANT_CLIENT "client_credentials"

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
#define SECRETS_CLIENT_ID "client.id"
#define SECRETS_CLIENT_SECRET "client.secret"

typedef struct {
  int64_t resolves; // chain resolutions that completed (hit or miss)
  int64_t buys;     // token purchases (test mode included)
  int64_t refused;  // requests the fail-closed gate refused to send
} SecretsTrack;

typedef struct {
  Feature base;
  char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;

  ProjectNameSDK* client;
  // The client's root context, whose option table every read of an option
  // goes through; never written.
  Context* rootctx;
  // The client's clean registry, which a resolved value joins.
  voxgig_value* cleancfg;
  // The client's shared map, where a signer reads the held credential.
  voxgig_value* shared;

  // What prepare_auth was generated from: the config declares auth only
  // where it places a credential, and composes Basic where the primary or a
  // scheme the caller may choose is Basic.
  bool declared;
  bool basic;
  // Where it places the credential, "header", "query" or "cookie", and the
  // name the config declares for it.
  const char* where;
  char* credname;

  const char* secretname;
  bool cache;

  sek_pool* pool;
  sek_sekreto* sek;

  // sekreto's own message when construction failed; the gate reads it.
  char* initerr;

  // The RESOLVED credential (the access token when exchanging), held here
  // and injected at the seam - never written into the options map.
  char* cred;
  // A cached resolution stands (cache: true only); a FAILURE never sets it,
  // so the next request asks the chain again.
  bool resolved;

  SecretsExchange* exchange;
  char* refresh;
  char* clientid;
  char* clientsecret;
  // When a token that stated its life is bought again, in now_ms() time;
  // zero when it stated none.
  int64_t renewat;
  // The transport's refusal of the last purchase, which the gate answers
  // in place of a resolution error.
  PNError* refused;

  SecretsTrack track;
} SecretsFeature;

typedef struct {
  Fetcher* inner;
  SecretsFeature* f;
} SecretsState;

// ---- the custom-provider bridge --------------------------------------------

typedef struct {
  voxgig_value* fn;
  sek_pool* pool;
} CustomData;

static sek_err custom_lookup(sek_provider* self, const char* name, char** out) {
  CustomData* d = (CustomData*)self->data;
  voxgig_value* got = call_vfn(d->fn, v_str(name));
  *out = NULL;
  if (voxgig_is_string(got)) {
    *out = sek_strdup(d->pool, voxgig_as_string(got));
    return NULL;
  }
  if (voxgig_is_map(got)) {
    const char* emsg = get_str(got, "__err__");
    if (NULL != emsg) return sek_strdup(d->pool, emsg);
  }
  // Noval, Null, or anything that is not a value: a MISS.
  return NULL;
}

static const char* custom_describe(sek_provider* self) {
  (void)self;
  return "custom";
}

static sek_provider* custom_provider(sek_pool* pool, voxgig_value* fn) {
  CustomData* d = (CustomData*)sek_alloc(pool, sizeof(CustomData));
  d->fn = v_share(fn);
  d->pool = pool;
  return sek_provider_new(pool, custom_lookup, custom_describe, d);
}

// ---- options map -> sek_spec ------------------------------------------------

// The spec's own key names paired with where each lands in a sek_spec - the
// same table upstream's providers.c keeps (specof), because the two
// directions must not drift. Strings only, as upstream reads them; `values`,
// `kv` and `auth` are not strings and are handled below.
typedef struct {
  const char* key;
  size_t at;
} SpecField;

#define SF(name, member) {name, offsetof(sek_spec, member)}
#define SAF(name, member) {name, offsetof(sek_authspec, member)}

static const SpecField SPECFIELDS[] = {
  SF("kind", kind), SF("name", name), SF("prefix", prefix), SF("file", file),
  SF("dir", dir), SF("addr", addr), SF("token", token), SF("mount", mount),
  SF("vaultnamespace", vaultnamespace), SF("command", command),
  SF("profile", profile), SF("backend", backend), SF("reason", reason),
  SF("namespace", namespace_), SF("home", home), SF("region", region),
  SF("keyid", keyid), SF("secret", secret), SF("session", session),
  SF("project", project), SF("vault", vault), SF("tenant", tenant),
  SF("clientid", clientid), SF("clientsecret", clientsecret),
  SF("loginaddr", loginaddr), SF("imdsaddr", imdsaddr),
  SF("metadataaddr", metadataaddr), SF("apiversion", apiversion),
  SF("config", config), SF("environment", environment), SF("path", path),
};

static const SpecField AUTHFIELDS[] = {
  SAF("method", method), SAF("mount", mount), SAF("role", role), SAF("jwt", jwt),
  SAF("jwtfile", jwtfile), SAF("roleid", roleid), SAF("secretid", secretid),
};

// A providers entry that is a map, as a spec. Answers false, with the
// refusal in *why, when the map says `custom` but carries no callable.
static bool spec_of_map(sek_pool* pool, voxgig_value* m, sek_spec* spec, const char** why) {
  *spec = sek_spec_new(NULL);
  *why = NULL;

  const char* kind = get_str(m, "kind");
  if (NULL != kind && 0 == strcmp(kind, "custom")) {
    voxgig_value* lookup = getp(m, "lookup");
    if (!voxgig_is_func(lookup)) {
      *why = "a `custom` provider needs a `lookup` callable";
      return false;
    }
    spec->provider = custom_provider(pool, lookup);
    const char* name = get_str(m, "name");
    if (NULL != name && '\0' != name[0]) spec->name = sek_own(pool, name);
    return true;
  }

  for (size_t i = 0; i < sizeof(SPECFIELDS) / sizeof(SPECFIELDS[0]); i++) {
    const char* held = get_str(m, SPECFIELDS[i].key);
    if (NULL != held) {
      *(const char**)((char*)spec + SPECFIELDS[i].at) = sek_own(pool, held);
    }
  }

  voxgig_value* values = getp(m, "values");
  if (voxgig_is_map(values)) {
    voxgig_map* vm = voxgig_as_map(values);
    spec->values = sek_map_new(pool);
    for (size_t i = 0; i < vm->len; i++) {
      voxgig_value* held = vm->entries[i].value;
      char* text = voxgig_is_string(held) ? strdup(voxgig_as_string(held))
                                          : voxgig_stringify(held, 0);
      sek_map_set(spec->values, vm->entries[i].key, sek_own(pool, text));
      free(text);
    }
  }

  voxgig_value* kv = getp(m, "kv");
  if (voxgig_is_number(kv)) {
    spec->kv = (int)to_int(kv);
    spec->haskv = 1;
  }

  voxgig_value* auth = getp(m, "auth");
  if (voxgig_is_map(auth)) {
    sek_authspec* use = (sek_authspec*)sek_alloc(pool, sizeof(sek_authspec));
    for (size_t i = 0; i < sizeof(AUTHFIELDS) / sizeof(AUTHFIELDS[0]); i++) {
      const char* held = get_str(auth, AUTHFIELDS[i].key);
      if (NULL != held) {
        *(const char**)((char*)use + AUTHFIELDS[i].at) = sek_own(pool, held);
      }
    }
    spec->auth = use;
  }

  return true;
}

// ---- credential injection ---------------------------------------------------

// prepare_auth's decision: auth the config declares, not switched off by the caller.
static bool secrets_authon(SecretsFeature* f) {
  voxgig_value* active = option_value(f->rootctx, option_entry("auth.active"));
  bool off = voxgig_is_bool(active) && !voxgig_as_bool(active);
  voxgig_release(active);
  return f->declared && !off;
}

static const char* secrets_text(SecretsFeature* f, const char* id) {
  voxgig_value* v = option_value(f->rootctx, option_entry(id));
  return voxgig_is_string(v) ? voxgig_as_string(v) : NULL;
}

// The option a slot of the client's scheme reads; the credential's by default.
static const char* secrets_slot(SecretsFeature* f, const char* slot) {
  voxgig_value* v = option_slot_value(f->rootctx, option_auth_scheme(f->rootctx), slot);
  return voxgig_is_string(v) ? voxgig_as_string(v) : NULL;
}

// prepare_auth's other exit: a signing scheme's credential is the signature
// the hmac feature writes on each attempt.
static bool secrets_signs(SecretsFeature* f) {
  return v_str_eq(getp(option_auth_scheme(f->rootctx), "kind"), "hmac");
}

// Whether a header name is the declared one or the run-time one, in any case.
static bool secrets_credheader(SecretsFeature* f, const char* key) {
  const char* runtime = secrets_text(f, "auth.name");
  return 0 == strcasecmp(key, f->credname) ||
         (NULL != runtime && '\0' != runtime[0] && 0 == strcasecmp(key, runtime));
}

// prepare_auth's first exit: the call passes the credential header itself,
// under the declared or the run-time name, in any case.
static bool secrets_own(SecretsFeature* f, Context* ctx) {
  if (0 != strcmp(f->where, "header")) return false;
  bool own = false;
  voxgig_value* hargs = call_args(ctx, "header");
  voxgig_list* hl = voxgig_as_list(hargs);
  for (size_t i = 0; !own && i < hl->len; i++) {
    voxgig_list* arg = voxgig_as_list(hl->items[i]);
    voxgig_value* val = arg->items[2];
    own = !v_is_noval(val) && !v_is_null(val) &&
          secrets_credheader(f, voxgig_as_string(arg->items[1]));
  }
  voxgig_release(hargs);
  voxgig_value* call = NULL == ctx->ctrl ? NULL : ctx->ctrl->headers;
  voxgig_map* cm = v_is_map(call) ? voxgig_as_map(call) : NULL;
  for (size_t i = 0; !own && NULL != cm && i < cm->len; i++) {
    voxgig_value* val = cm->entries[i].value;
    own = !v_is_noval(val) && !v_is_null(val) && secrets_credheader(f, cm->entries[i].key);
  }
  return own;
}

// Write the resolved credential into THIS request's credential header,
// the way prepare_auth builds it (same options auth name and prefix, same
// suppression rule), so the two cannot drift.
//
// Switching auth off is the documented way to send NO credential:
// prepare_auth places none and leaves the caller's headers as they are, and
// so does this, which keeps the exchange from transmitting the credential
// the caller suppressed on a retry. An EMPTY credential leaves prepare_auth's
// header alone: nothing was resolved, so there is nothing to inject.
static void secrets_reheader(SecretsFeature* f, voxgig_value* fetchdef) {
  voxgig_value* headers = getp(fetchdef, "headers");
  if (!voxgig_is_map(headers) || !secrets_authon(f)) return;
  if (NULL == f->cred || '\0' == f->cred[0]) return;

  // The header prepare_auth writes: auth.name, or the declared name,
  // lower-cased into a copy this function frees.
  const char* given = secrets_text(f, "auth.name");
  char* name = strdup(NULL == given || '\0' == given[0] ? f->credname : given);
  if (NULL == name) return;
  for (char* c = name; '\0' != *c; c++) {
    if ('A' <= *c && *c <= 'Z') *c = (char)(*c - 'A' + 'a');
  }

  // The credential replaces a header of either name, whatever its case, as
  // prepare_auth's does.
  for (bool again = true; again;) {
    again = false;
    voxgig_map* m = voxgig_as_map(headers);
    for (size_t i = 0; i < m->len; i++) {
      const char* key = m->entries[i].key;
      if (0 != strcmp(key, name) && secrets_credheader(f, key)) {
        voxgig_value* k = voxgig_new_string(key);
        voxgig_delprop(headers, k);
        voxgig_release(k);
        again = true;
        break;
      }
    }
  }

  // Under Basic the token is the user half: prepare_auth's pair.
  char* value = NULL;
  if (f->basic) {
    const char* secret = secrets_slot(f, "pass");
    if (NULL == secret) secret = "";
    size_t n = strlen(f->cred) + 1 + strlen(secret) + 1;
    char* pair = (char*)malloc(n);
    if (NULL == pair) {
      free(name);
      return;
    }
    snprintf(pair, n, "%s:%s", f->cred, secret);
    value = clean_base64(pair);
    free(pair);
    if (NULL != value) clean_add_cfg(f->cleancfg, value);
  } else {
    value = strdup(f->cred);
  }
  if (NULL == value) {
    free(name);
    return;
  }

  const char* prefix = secrets_text(f, "auth.prefix");
  if (NULL == prefix || '\0' == prefix[0]) {
    setp(headers, name, v_str(value));
  } else {
    size_t n = strlen(prefix) + 1 + strlen(value) + 1;
    char* buf = (char*)malloc(n);
    snprintf(buf, n, "%s %s", prefix, value);
    setp(headers, name, v_str(buf));
    free(buf);
  }
  free(value);
  free(name);
}

static char* secrets_escurl(const char* text) {
  voxgig_value* v = voxgig_new_string(text);
  char* out = voxgig_escurl(v);
  voxgig_release(v);
  return out;
}

// The URL with the credential's pair in its query, as make_url writes one:
// the token in place of the first pair of that name, any repeat dropped, and
// appended when absent. A NULL token leaves no pair of that name, and no `?`
// before nothing. Malloc'd.
static char* secrets_requery(const char* url, const char* name, const char* token) {
  char* key = secrets_escurl(name);
  char* value = NULL == token ? NULL : secrets_escurl(token);
  size_t klen = strlen(key);
  const char* query = strchr(url, '?');
  size_t len = NULL == query ? strlen(url) : (size_t)(query - url);
  char* out = (char*)malloc(strlen(url) + klen + (NULL == value ? 0 : strlen(value)) + 3);
  if (NULL != out) {
    memcpy(out, url, len);
    out[len] = '\0';
    const char* sep = "?";
    bool held = false;
    for (const char* pair = NULL == query ? NULL : query + 1; NULL != pair;) {
      size_t plen = strcspn(pair, "&");
      bool mine = klen == strcspn(pair, "=&") && 0 == strncmp(pair, key, klen);
      if (!mine) {
        len += (size_t)sprintf(out + len, "%s%.*s", sep, (int)plen, pair);
        sep = "&";
      } else if (NULL != value && !held) {
        len += (size_t)sprintf(out + len, "%s%s=%s", sep, key, value);
        sep = "&";
        held = true;
      }
      pair = '\0' == pair[plen] ? NULL : pair + plen + 1;
    }
    if (NULL != value && !held) sprintf(out + len, "%s%s=%s", sep, key, value);
  }
  free(key);
  free(value);
  return out;
}

static bool secrets_named(const char* name, size_t nlen, void* ud) {
  const char* cred = (const char*)ud;
  return strlen(cred) == nlen && 0 == strncmp(cred, name, nlen);
}

// The cookie header with the credential's cookie holding the token, every
// other cookie kept. A NULL token leaves no cookie of that name, and no
// header when no cookie is left.
static void secrets_recookie(voxgig_value* headers, const char* name, const char* token) {
  const char* existing = get_str(headers, "cookie");
  char* kept = NULL == existing ? NULL : cookie_keep(existing, secrets_named, (void*)name);
  char* out = kept;
  if (NULL != token) {
    size_t n = (NULL == kept ? 0 : strlen(kept) + 2) + strlen(name) + 1 + strlen(token) + 1;
    out = (char*)malloc(n);
    if (NULL != out) {
      snprintf(out, n, "%s%s%s=%s", NULL == kept ? "" : kept, NULL == kept ? "" : "; ", name,
               token);
    }
    free(kept);
    if (NULL == out) return;
  }
  if (NULL == out) {
    voxgig_value* k = voxgig_new_string("cookie");
    voxgig_delprop(headers, k);
    voxgig_release(k);
    return;
  }
  voxgig_value* v = voxgig_new_string(out);
  setp(headers, "cookie", v);
  voxgig_release(v);
  free(out);
}

// Place the resolved credential where prepare_auth places it for the declared
// scheme: a header, the query of the URL sent, or the cookie. Answers the URL
// to send; one rebuilt here replaces *owned, which the caller frees.
static const char* secrets_reauth(SecretsFeature* f, const char* url, voxgig_value* fetchdef,
                                  char** owned) {
  if (secrets_signs(f)) return url;
  if (0 == strcmp(f->where, "header")) {
    secrets_reheader(f, fetchdef);
    return url;
  }

  // As prepare_auth: removed with auth off, left alone when nothing resolved.
  bool on = secrets_authon(f);
  if (on && (NULL == f->cred || '\0' == f->cred[0])) return url;
  const char* token = on ? f->cred : NULL;
  const char* given = secrets_text(f, "auth.name");
  const char* name = NULL == given || '\0' == given[0] ? f->credname : given;

  if (0 == strcmp(f->where, "query")) {
    char* next = secrets_requery(url, name, token);
    if (NULL == next) return url;
    free(*owned);
    *owned = next;
    return next;
  }

  voxgig_value* headers = getp(fetchdef, "headers");
  if (voxgig_is_map(headers)) secrets_recookie(headers, name, token);
  return url;
}

// Every value this feature resolves or buys is a secret the SDK handles,
// and none arrives under an option key the intake registration saw. The
// live options map is the client's own, so the registry it carries is the
// one every context reads.
static void secrets_setcred(SecretsFeature* f, const char* value) {
  free(f->cred);
  f->cred = strdup(NULL == value ? "" : value);
  if ('\0' != f->cred[0]) clean_add_cfg(f->cleancfg, f->cred);
  if (v_is_map(f->shared)) setp(f->shared, "secrets", cmap(1, "credential", v_str(f->cred)));
}

// ---- the exchange -----------------------------------------------------------

#define SECRETS_REDIRECT_MAX 5

// "scheme://host:port" of an absolute http(s) URL, the port defaulted; and,
// in *rest, where its authority ends. 0 when it is not one.
static int secrets_origin(const char* url, char* out, size_t size, const char** rest) {
  const char* sep = strstr(url, "://");
  size_t slen = NULL == sep ? 0 : (size_t)(sep - url);
  char scheme[6] = "";
  if (5 < slen) return 0;
  for (size_t i = 0; i < slen; i++) {
    scheme[i] = (char)('A' <= url[i] && url[i] <= 'Z' ? url[i] - 'A' + 'a' : url[i]);
  }
  int https = 0 == strcmp(scheme, "https");
  if (!https && 0 != strcmp(scheme, "http")) return 0;
  const char* auth = sep + 3;
  const char* end = auth + strcspn(auth, "/?#");
  for (const char* at = auth; at < end; at++) if ('@' == *at) auth = at + 1;
  const char* colon = '[' == *auth ? memchr(auth, ']', (size_t)(end - auth)) : auth;
  if (NULL == colon) return 0;
  colon = memchr(colon, ':', (size_t)(end - colon));
  const char* hostend = NULL == colon ? end : colon;
  if (hostend == auth) return 0;
  long port = https ? 443 : 80;
  if (NULL != colon && colon + 1 < end) {
    char* stop = NULL;
    port = strtol(colon + 1, &stop, 10);
    if (stop != end || port < 0 || 65535 < port) return 0;
  }
  int n = snprintf(out, size, "%s://%.*s:%ld", https ? "https" : "http",
                   (int)(hostend - auth), auth, port);
  if (n < 0 || (size_t)n >= size) return 0;
  for (char* c = out; '\0' != *c; c++) if ('A' <= *c && *c <= 'Z') *c = (char)(*c - 'A' + 'a');
  if (NULL != rest) *rest = end;
  return 1;
}

// Where a 307 or 308 points, when that is on the exchange's own origin. Any
// other redirect would drop the body or leave the origin.
static char* secrets_moved(sek_pool* pool, const char* url, const char* at, voxgig_value* res) {
  int64_t status = to_int(getp(res, "status"));
  const char* location = get_str(getp(res, "headers"), "location");
  char own[320];
  char from[320];
  char to[320];
  const char* rest = NULL;
  if ((307 != status && 308 != status) || NULL == location || '\0' == location[0] ||
      !secrets_origin(url, own, sizeof(own), NULL) ||
      !secrets_origin(at, from, sizeof(from), &rest)) {
    return NULL;
  }
  char* next;
  if (NULL != strstr(location, "://")) {
    next = sek_strdup(pool, location);
  } else if ('/' == location[0] && '/' == location[1]) {
    next = sek_fmt(pool, "%.*s:%s", (int)(strstr(at, "://") - at), at, location);
  } else if ('/' == location[0]) {
    next = sek_fmt(pool, "%.*s%s", (int)(rest - at), at, location);
  } else if ('?' == location[0]) {
    next = sek_fmt(pool, "%.*s%s", (int)strcspn(at, "?#"), at, location);
  } else {
    size_t dir = (size_t)(rest - at);
    for (size_t i = dir; '\0' != at[i] && '?' != at[i] && '#' != at[i]; i++) {
      if ('/' == at[i]) dir = i + 1;
    }
    next = sek_fmt(pool, "%.*s%s%s", (int)dir, at, dir == (size_t)(rest - at) ? "/" : "", location);
  }
  return secrets_origin(next, to, sizeof(to), NULL) && 0 == strcmp(own, to) ? next : NULL;
}

// One request of the exchange, through the SDK's own transport beneath every
// feature's wrapper: it holds the test feature's block and the GET-only
// guard, and its refusal is kept for the gate. A pool-owned message on failure.
static const char* secrets_send(SecretsFeature* f, Context* ctx,
                                const char* url, voxgig_value* fetchdef, voxgig_value** res) {
  PNError* ferr = NULL;
  *res = fetcher_util(NULL, ctx, url, fetchdef, &ferr);
  if (NULL == ferr) return NULL;
  f->refused = ferr;
  return sek_strdup(f->pool, ferr->msg ? ferr->msg : "secrets: transport failed");
}

// The form codec's serialisation, repeated: that codec ships only with a
// model whose points send a form body, and the grant is chosen at run time.
static char* secrets_form_part(sek_pool* pool, const char* in) {
  static const char HEX[] = "0123456789ABCDEF";
  size_t n = strlen(in);
  char* out = (char*)sek_alloc(pool, 3 * n + 1);
  size_t len = 0;
  for (size_t i = 0; i < n; i++) {
    unsigned char b = (unsigned char)in[i];
    if (('0' <= b && b <= '9') || ('A' <= b && b <= 'Z') || ('a' <= b && b <= 'z') ||
        '*' == b || '-' == b || '.' == b || '_' == b) {
      out[len++] = (char)b;
    } else if (' ' == b) {
      out[len++] = '+';
    } else {
      out[len++] = '%';
      out[len++] = HEX[b >> 4];
      out[len++] = HEX[b & 15];
    }
  }
  out[len] = '\0';
  return out;
}

// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the purchase. No expires_in sets no expiry.
static int64_t secrets_expiry(voxgig_value* expires) {
  double seconds = 0;
  if (voxgig_is_number(expires)) {
    seconds = (double)to_int(expires);
  } else if (voxgig_is_string(expires)) {
    seconds = strtod(voxgig_as_string(expires), NULL);
  }
  if (!(0 < seconds)) return 0;
  double life = seconds - 60 < 1 ? 1 : seconds - 60;
  return now_ms() + (int64_t)(life * 1000);
}

// The client grant's request: RFC 6749 section 2.3.1 Basic, each half
// form-encoded before the pair is joined, and the grant as a form body.
static voxgig_value* secrets_grantdef(SecretsFeature* f) {
  SecretsExchange* x = f->exchange;
  char* pair = sek_fmt(f->pool, "%s:%s", secrets_form_part(f->pool, f->clientid),
                       secrets_form_part(f->pool, f->clientsecret));
  char* basic = clean_base64(pair);
  if (NULL != basic) clean_add_cfg(f->cleancfg, basic);
  char* authz = sek_fmt(f->pool, "Basic %s", NULL == basic ? "" : basic);
  free(basic);
  char* body = '\0' == x->scope[0]
    ? sek_fmt(f->pool, "grant_type=%s", SECRETS_GRANT_CLIENT)
    : sek_fmt(f->pool, "grant_type=%s&scope=%s", SECRETS_GRANT_CLIENT,
              secrets_form_part(f->pool, x->scope));
  return cmap(4,
    "method", v_str(x->method),
    "headers", cmap(2,
      "content-type", v_str("application/x-www-form-urlencoded"),
      "authorization", v_str(authz)),
    "body", v_str(body),
    "redirect", v_str("manual"));
}

// Buy an access token by the exchange's grant. Answers sekreto-style: a
// pool-owned message, or NULL for success with the token in f->cred.
static const char* secrets_buy(SecretsFeature* f, Context* ctx) {
  SecretsExchange* x = f->exchange;
  f->refused = NULL;

  // TEST MODE BUYS NOTHING. The test feature replaces the transport so no
  // request leaves the process; an exchange here would be the one HTTP
  // call it could not stop, and it would need a live token endpoint for a
  // suite whose whole point is not needing one. A deterministic,
  // obviously-fake token instead - the same answer make_options gives a
  // required server variable, for the same reason.
  if (0 != strcmp(f->client->mode, "live")) {
    size_t n = 5 + strlen(x->response) + 1;
    char* fake = (char*)malloc(n);
    snprintf(fake, n, "test-%s", x->response);
    secrets_setcred(f, fake);
    free(fake);
    f->track.buys++;
    return NULL;
  }

  const char* missing = NULL;
  if (x->client) {
    const char* held[2][3] = {
      {f->clientid, SECRETS_CLIENT_ID, "exchange.clientid"},
      {f->clientsecret, SECRETS_CLIENT_SECRET, "exchange.clientsecret"},
    };
    for (int i = 0; i < 2 && NULL == missing; i++) {
      if (NULL == held[i][0] || '\0' == held[i][0][0]) {
        char* at = feature_path("secrets", held[i][2]);
        missing = sek_fmt(f->pool,
          "secrets: no client credentials: the provider chain has no '%s', and "
          "%s is unset", held[i][1], at);
        free(at);
      }
    }
  } else if (NULL == f->refresh || '\0' == f->refresh[0]) {
    char* at = feature_path("secrets", "exchange.refresh");
    missing = sek_fmt(f->pool,
      "secrets: no refresh token: the provider chain has no '%s', and "
      "%s is unset", f->secretname, at);
    free(at);
  }
  if (NULL != missing) return missing;

  // Without exchange.url the token endpoint is RELATIVE to the base, which
  // already carries whatever account or tenant segment the server URL declares.
  const char* base = secrets_text(f, "base");
  base = base ? base : "";
  size_t blen = strlen(base);
  while (0 < blen && '/' == base[blen - 1]) blen--;
  const char* path = x->path;
  while ('/' == path[0]) path++;
  char* url = '\0' != x->url[0] ? sek_fmt(f->pool, "%s", x->url)
                                 : sek_fmt(f->pool, "%.*s/%s", (int)blen, base, path);

  // The body is MARSHALLED, never concatenated: a refresh token (or a
  // configured request-field name) carrying a quote, backslash or newline
  // must arrive as that literal value, not as malformed JSON. sekreto's
  // own JSON writer does it.
  voxgig_value* fetchdef;
  if (x->client) {
    fetchdef = secrets_grantdef(f);
  } else {
    sek_json* body = sek_json_obj(f->pool);
    sek_json_set(f->pool, body, x->request, sek_json_str(f->pool, f->refresh));
    char* bodytext = sek_json_stringify(f->pool, body);

    // Never followed: a redirect would carry the refresh token on.
    fetchdef = cmap(4,
      "method", v_str(x->method),
      "headers", cmap(1, "content-type", v_str("application/json")),
      "body", v_str(bodytext),
      "redirect", v_str("manual"));
  }

  voxgig_value* res = NULL;
  const char* sent = secrets_send(f, ctx, url, fetchdef, &res);
  if (NULL != sent) return sent;

  // By option alone, and only while the exchange stays on its own origin.
  const char* at = url;
  for (int hops = 0; x->sameorigin && hops < SECRETS_REDIRECT_MAX; hops++) {
    char* next = secrets_moved(f->pool, url, at, res);
    if (NULL == next) break;
    at = next;
    sent = secrets_send(f, ctx, at, fetchdef, &res);
    if (NULL != sent) return sent;
  }

  int64_t status = to_int(getp(res, "status"));
  if (200 > status || 300 <= status) {
    return sek_fmt(f->pool, "secrets: token exchange failed: %lld from %s",
                   (long long)status, url);
  }

  voxgig_value* jf = getp(res, "json");
  voxgig_value* parsed;
  if (voxgig_is_func(jf)) {
    parsed = call_json(jf);
  } else {
    voxgig_value* raw = getp(res, "body");
    parsed = voxgig_is_string(raw) ? json_parse(voxgig_as_string(raw)) : raw;
  }

  const char* token = get_str(parsed, x->response);
  if (NULL == token || '\0' == token[0]) {
    return sek_fmt(f->pool, "secrets: token exchange returned no '%s' field from %s",
                   x->response, url);
  }

  f->renewat = secrets_expiry(getp(parsed, "expires_in"));
  secrets_setcred(f, token);
  f->track.buys++;
  return NULL;
}

static bool secrets_spent(SecretsFeature* f, voxgig_value* res) {
  int64_t status;
  if (!fres_status(res, &status)) return false;
  for (size_t i = 0; i < f->exchange->nstatuses; i++) {
    if (f->exchange->statuses[i] == status) return true;
  }
  return false;
}

// ---- resolution -------------------------------------------------------------

// A vault provider's own requests meet the GET-only guard too. sekreto
// carries the message; the error itself waits for the gate in f->refused.
static sek_err secrets_refuse(void* ctx, sek_pool* pool, const char* method, const char* url) {
  SecretsFeature* f = (SecretsFeature*)ctx;
  PNError* refused = fetcher_getonly_refusal(f->client->rootctx, url, method);
  if (NULL == refused) return NULL;
  f->refused = refused;
  return sek_strdup(pool, NULL != refused->msg ? refused->msg : "secrets: refused");
}

// One resolution. A settled SUCCESS is kept only when caching is on
// (`cache: false` means every request asks the chain again, and sekreto's
// own cache is off with it); a FAILURE is never kept, so a transient vault
// outage never poisons the client - the next request asks again. Answers
// the provider's own message, or NULL.
static const char* secrets_hold(SecretsFeature* f, Context* ctx);

// A value the chain resolved, held by the feature and registered.
static void secrets_held(SecretsFeature* f, char** slot, const char* value) {
  free(*slot);
  *slot = strdup(NULL == value ? "" : value);
  if ('\0' != (*slot)[0]) clean_add_cfg(f->cleancfg, *slot);
}

static const char* secrets_resolve(SecretsFeature* f, Context* ctx) {
  if (NULL != f->initerr) return f->initerr;
  if (f->cache && f->resolved) return NULL;
  if (NULL == f->sek || !secrets_authon(f)) return NULL;

  // The client-credentials grant asks the chain for the client's pair, not
  // for `name`.
  if (NULL != f->exchange && f->exchange->client) {
    char* id = NULL;
    char* secret = NULL;
    f->refused = NULL;
    sek_err cerr = sek_try(f->sek, SECRETS_CLIENT_ID, &id);
    if (NULL == cerr) cerr = sek_try(f->sek, SECRETS_CLIENT_SECRET, &secret);
    if (NULL != cerr) return cerr;
    f->track.resolves++;
    secrets_held(f, &f->clientid, id);
    secrets_held(f, &f->clientsecret, secret);
    return secrets_hold(f, ctx);
  }

  char* found = NULL;
  f->refused = NULL;
  sek_err err = sek_try(f->sek, f->secretname, &found);
  if (NULL != err) {
    // A provider ERROR fails the op (via the transport gate); only a MISS
    // falls through.
    return err;
  }
  f->track.resolves++;

  if (NULL == f->exchange) {
    // A hit is the credential. An UNCACHED miss after an earlier hit is a
    // revocation: the chain now says no provider has the secret, so the
    // resolved value must not keep going out on the wire. (An explicit
    // credential OPTION is never lost here - it seats FIRST in the chain as a
    // memory provider, so the chain HITS while one is set.)
    secrets_setcred(f, found);
    f->resolved = true;
    return NULL;
  }

  // Exchanging: what the chain resolved is the REFRESH token, kept for
  // every later purchase. A miss is not fatal here - the credential the
  // caller set may already be a usable access token, and the API is what
  // gets to say whether it does.
  free(f->refresh);
  f->refresh = strdup(found ? found : "");
  if ('\0' != f->refresh[0]) clean_add_cfg(f->cleancfg, f->refresh);

  return secrets_hold(f, ctx);
}

static const char* secrets_hold(SecretsFeature* f, Context* ctx) {
  if ('\0' == f->cred[0]) {
    // A starting access token supplied as the OPTION: read from the frozen
    // options map (no feature ever writes it).
    const char* held = secrets_slot(f, NULL);
    if (NULL != held && '\0' != held[0]) secrets_setcred(f, held);
  }
  if ('\0' != f->cred[0]) {
    // Spend it: if it is stale the API answers with an expiry status and
    // the wrapper buys another, which is the same path expiry takes anyway.
    f->resolved = true;
    return NULL;
  }

  const char* berr = secrets_buy(f, ctx);
  if (NULL != berr) return berr;
  f->resolved = true;
  return NULL;
}

// A token past the life its purchase stated is replaced before it is sent.
// A failed purchase leaves it held for the API to judge, as a failed
// purchase on a refusal does.
static void secrets_renew(SecretsFeature* f, Context* ctx) {
  if (0 == f->renewat || now_ms() < f->renewat) return;
  if (NULL != secrets_buy(f, ctx)) f->refused = NULL;
}

// ---- the transport wrapper --------------------------------------------------

static voxgig_value* secrets_fetch(Fetcher* self, Context* ctx, const char* url,
                                   voxgig_value* fetchdef, PNError** err) {
  SecretsState* st = (SecretsState*)self->state;
  SecretsFeature* f = st->f;
  *err = NULL;

  // FAIL-CLOSED, at the ONE seam every wire path crosses. Entity ops,
  // sdk_direct, sdk_graphql and the exchange retries all come through
  // here, so resolving HERE is what gives the raw paths - which run no
  // feature hooks at all - the same credential the entity pipeline gets.
  // A construction failure (initerr) or a provider ERROR refuses the
  // request with sekreto's own message - never an unauthenticated send.
  if (NULL != f->initerr) {
    f->track.refused++;
    *err = context_make_error(ctx, "secrets_init", f->initerr);
    return NULL;
  }
  const char* rerr = secrets_resolve(f, ctx);
  if (NULL != rerr) {
    f->track.refused++;
    *err = NULL != f->refused ? f->refused : context_make_error(ctx, "secrets_resolve", rerr);
    f->refused = NULL;
    return NULL;
  }

  secrets_renew(f, ctx);

  // Inject the resolved credential into THIS request (prepare_auth placed it
  // from the credential option; the chain-resolved value lives in feature state
  // instead). A credential in the query rides in the URL sent. A call that
  // passes its own credential header sends that, as prepare_auth leaves it.
  char* owned = NULL;
  bool own = secrets_own(f, ctx);
  const char* sent = own ? url : secrets_reauth(f, url, fetchdef, &owned);

  // A refusal of an unauthenticated request is not an expired token, and
  // retrying would transmit the credential that auth off withholds. Nor is a
  // refusal of the call's own credential.
  if (NULL == f->exchange || !secrets_authon(f) || own) {
    voxgig_value* out = st->inner->fn(st->inner, ctx, sent, fetchdef, err);
    free(owned);
    return out;
  }

  int64_t max = f->exchange->retries;
  int64_t attempt = 0;
  for (;;) {
    // The credential THIS attempt goes out with, captured before it leaves:
    // it is what tells a stale refusal apart from a fresh one.
    char* used = strdup(f->cred);

    PNError* e = NULL;
    voxgig_value* out = st->inner->fn(st->inner, ctx, sent, fetchdef, &e);

    if (NULL != e || attempt >= max || !secrets_spent(f, out)) {
      free(used);
      free(owned);
      *err = e;
      return out;
    }

    // A token bought since this attempt left (single threaded, so only by
    // a nested request from a callback) is spent before another is bought:
    // a second exchange for a token that is already fresh is wasted, and
    // on a provider that invalidates the previous credential on issuance
    // it breaks this request's own retry.
    if ('\0' == f->cred[0] || 0 == strcmp(f->cred, used)) {
      const char* berr = secrets_buy(f, ctx);
      if (NULL != berr) {
        // The purchase failed: answer with the API's own refusal rather
        // than this one. The caller asked for data, and the refusal is
        // the more useful of the two - the exchange error is a symptom.
        f->refused = NULL;
        free(used);
        free(owned);
        return out;
      }
    }
    free(used);

    sent = secrets_reauth(f, sent, fetchdef, &owned);
    attempt++;
  }
}

// ---- the feature ------------------------------------------------------------

static const char* secrets_name(Feature* f) { return ((SecretsFeature*)f)->name; }
static bool secrets_is_active(Feature* f) { return ((SecretsFeature*)f)->active; }
static voxgig_value* secrets_add_options(Feature* f) { return ((SecretsFeature*)f)->add_opts; }

static void secrets_fail(SecretsFeature* f, const char* msg) {
  // The FIRST failure stands: it names the entry the caller has to fix.
  if (NULL == f->initerr) f->initerr = strdup(msg);
}

// Init is sync by feature contract: build the chain, never look anything up
// here.
static void secrets_init(Feature* fb, Context* ctx, voxgig_value* options) {
  SecretsFeature* f = (SecretsFeature*)fb;
  f->options = options;
  f->active = fopt_bool(options, "active", false);
  if (!f->active) return;

  f->client = ctx->client;
  f->rootctx = ctx;
  f->cleancfg = ctx->cleancfg;
  f->shared = ctx->shared;

  // What prepare_auth places: the config declares auth only where it places a
  // credential, and the client's scheme gives its kind and placement.
  voxgig_value* scheme = option_auth_scheme(ctx);
  f->declared = voxgig_is_map(config_option(ctx, option_entry("auth")));
  f->basic = v_str_eq(getp(scheme, "kind"), "basic");
  voxgig_value* where = getpath2(scheme, "auth", "in");
  f->where = v_str_eq(where, "query") ? "query" : v_str_eq(where, "cookie") ? "cookie" : "header";
  voxgig_value* credname = config_option(ctx, option_entry("auth.name"));
  if (voxgig_is_string(credname) && '\0' != voxgig_as_string(credname)[0]) {
    free(f->credname);
    f->credname = strdup(voxgig_as_string(credname));
  }

  // WRAP FIRST. The fail-closed gate needs the seam whatever happens
  // below - a chain that fails to build must still refuse to send - so the
  // wrapper is installed before anything here can fail, and the exchange
  // (when on) additionally needs to SEE responses: a spent token is only
  // ever discovered from one, and this is the one place a response can be
  // seen and the request tried again.
  Utility* util = context_util(ctx);
  SecretsState* st = (SecretsState*)calloc(1, sizeof(SecretsState));
  st->inner = util->fetcher;
  st->f = f;
  Fetcher* wrapped = (Fetcher*)calloc(1, sizeof(Fetcher));
  wrapped->fn = secrets_fetch;
  wrapped->state = st;
  util->fetcher = wrapped;

  // The provider chain is asked for the credential by its option's id.
  const char* named = fopt_str(options, "name", "");
  const char* slotid = option_slot_id(scheme, NULL);
  f->secretname = '\0' != named[0] ? named : NULL == slotid ? "" : slotid;
  f->cache = fopt_bool(options, "cache", true);
  f->pool = sek_pool_new();

  // Exchange config, normalised once. NULL when off, so every later
  // decision is a NULL check.
  voxgig_value* xopts = fopt_map(options, "exchange");
  if (fopt_bool(xopts, "active", false)) {
    SecretsExchange* x = (SecretsExchange*)calloc(1, sizeof(SecretsExchange));
    x->client = 0 == strcmp(SECRETS_GRANT_CLIENT, fopt_str(xopts, "grant", "refresh_token"));
    x->scope = fopt_str(xopts, "scope", "");
    x->path = fopt_str(xopts, "path", "auth/token");
    x->url = fopt_str(xopts, "url", "");
    x->method = fopt_str(xopts, "method", "POST");
    x->request = fopt_str(xopts, "request", "refresh_token");
    x->response = fopt_str(xopts, "response", "access_token");
    x->retries = fopt_int(xopts, "retries", 1);
    x->sameorigin = 0 == strcmp("same-origin", fopt_str(xopts, "redirect", "refuse"));
    voxgig_value* sl = fopt_list(xopts, "statuses");
    if (voxgig_is_list(sl) && 0 < voxgig_as_list(sl)->len) {
      voxgig_list* l = voxgig_as_list(sl);
      x->statuses = (int64_t*)calloc(l->len, sizeof(int64_t));
      for (size_t i = 0; i < l->len; i++) {
        if (voxgig_is_number(l->items[i])) x->statuses[x->nstatuses++] = to_int(l->items[i]);
      }
    }
    if (0 == x->nstatuses) {
      x->statuses = (int64_t*)calloc(1, sizeof(int64_t));
      x->statuses[0] = 401;
      x->nstatuses = 1;
    }
    f->exchange = x;
  }

  // The explicit credential, when set, is the first store in the chain.
  //
  // WHICH option that is depends on the exchange. Without one, the secret
  // being resolved IS the credential the transport sends, so the credential
  // option is it. With one, the secret is a REFRESH token and the credential
  // means the opposite thing - an access token the caller already holds - so
  // the explicit seat belongs to the refresh option, and the credential is
  // left alone to serve as the starting access token (see secrets_resolve).
  //
  // Read DIRECTLY, not through fopt_str, which answers its default for an
  // empty string: an explicitly EMPTY credential means "defer to the chain". The
  // client grant seats its client id and secret there instead.
  const char* seatname[2] = {f->secretname, NULL};
  const char* seatvalue[2] = {NULL, NULL};
  if (NULL == f->exchange) {
    seatvalue[0] = secrets_slot(f, NULL);
  } else if (f->exchange->client) {
    seatname[0] = SECRETS_CLIENT_ID;
    seatvalue[0] = get_str(xopts, "clientid");
    seatname[1] = SECRETS_CLIENT_SECRET;
    seatvalue[1] = get_str(xopts, "clientsecret");
  } else {
    seatvalue[0] = get_str(xopts, "refresh");
  }
  for (int i = 0; i < 2; i++) {
    if (NULL != seatvalue[i] && '\0' != seatvalue[i][0]) {
      clean_add_cfg(f->cleancfg, seatvalue[i]);
    }
  }

  size_t cap = 4;
  size_t count = 0;
  sek_spec* specs = (sek_spec*)calloc(cap, sizeof(sek_spec));
#define SPEC_PUSH(s) do { \
    if (count == cap) { cap *= 2; specs = (sek_spec*)realloc(specs, cap * sizeof(sek_spec)); } \
    specs[count++] = (s); \
  } while (0)

  sek_spec seat = sek_spec_new("memory");
  seat.name = "options";
  for (int i = 0; i < 2; i++) {
    const char* explicit = seatvalue[i];
    if (NULL == explicit || '\0' == explicit[0]) continue;
    char* key = NULL;
    sek_err kerr = sek_envkey(f->pool, seatname[i], "", &key);
    if (NULL != kerr) {
      secrets_fail(f, kerr);
      continue;
    }
    if (NULL == seat.values) seat.values = sek_map_new(f->pool);
    sek_map_set(seat.values, key, sek_own(f->pool, explicit));
  }
  if (NULL != seat.values) SPEC_PUSH(seat);

  voxgig_value* providers = fopt_list(options, "providers");
  if (voxgig_is_list(providers)) {
    voxgig_list* pl = voxgig_as_list(providers);
    for (size_t i = 0; i < pl->len; i++) {
      voxgig_value* p = pl->items[i];
      if (voxgig_is_func(p)) {
        // A provider already built (as built as c can spell it): joins
        // the chain as it is.
        sek_spec live = sek_spec_new(NULL);
        live.provider = custom_provider(f->pool, p);
        SPEC_PUSH(live);
      } else if (voxgig_is_map(p)) {
        sek_spec spec;
        const char* why = NULL;
        if (spec_of_map(f->pool, p, &spec, &why)) {
          SPEC_PUSH(spec);
        } else {
          char* shown = voxgig_stringify(p, 0);
          secrets_fail(f, sek_fmt(f->pool,
            "sekreto: not a provider or a provider spec: %s (%s)", shown, why));
          free(shown);
        }
      } else {
        // FAIL CLOSED, never drop. An entry that is neither a callable nor
        // a spec map (a bare "hashicorp" where a spec was meant, a number,
        // a null) must not leave the chain quietly shorter than the
        // options say: sekreto's own wording lands in the init-failure
        // gate, which refuses to send. A loop that skipped the entry would
        // SHORTEN the chain instead of failing it - a misconfigured
        // providers list then sends ordinary unauthenticated requests, the
        // exact fail-open the gate exists to prevent.
        char* shown = voxgig_stringify(p, 0);
        secrets_fail(f, sek_fmt(f->pool,
          "sekreto: not a provider or a provider spec: %s", shown));
        free(shown);
      }
    }
  }
#undef SPEC_PUSH

  if (NULL == f->initerr) {
    // The plugin DEFINITIONS the model selected for this feature, from the
    // generated feature/secrets/kinds.c through core/config.c's accessor.
    // Upstream sekreto's contract since the registry was retired: a kind
    // not passed here is unknown to this Sekreto, so the model's choice of
    // plugin groups IS the SDK's provider vocabulary.
    size_t ndefs = 0;
    void** defs = feature_plugins("secrets", &ndefs);

    sek_options sopts;
    memset(&sopts, 0, sizeof(sopts));
    sopts.providers = specs;
    sopts.count = count;
    sopts.plugins = (Definition**)defs;
    sopts.plugincount = ndefs;
    sopts.nocache = f->cache ? 0 : 1;
    sopts.refuse.fn = secrets_refuse;
    sopts.refuse.ctx = f;

    sek_sekreto* sek = NULL;
    sek_err serr = sek_new(f->pool, &sopts, &sek);
    if (NULL != serr) {
      // Init cannot fail the construction the way ts's throwing init does;
      // the transport gate refuses to send instead, which keeps a
      // misconfigured chain fail-closed rather than silently
      // unauthenticated.
      secrets_fail(f, serr);
    } else {
      f->sek = sek;
    }
  }
}

static void secrets_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* secrets_track(Feature* fb) {
  SecretsFeature* f = (SecretsFeature*)fb;
  return cmap(3,
    "resolves", v_num((double)f->track.resolves),
    "buys", v_num((double)f->track.buys),
    "refused", v_num((double)f->track.refused));
}

static const FeatureVT SECRETS_VT = {
  secrets_name, secrets_is_active, secrets_add_options, secrets_init, secrets_hook,
  secrets_track,
};

Feature* feature_secrets_new(void) {
  SecretsFeature* f = (SecretsFeature*)calloc(1, sizeof(SecretsFeature));
  f->base.vt = &SECRETS_VT;
  f->name = strdup("secrets");
  f->active = true; // overridden by init from options
  f->add_opts = NULL;
  f->options = voxgig_new_undef();
  f->where = "header";
  f->credname = strdup("Authorization");
  f->cred = strdup("");
  f->refresh = strdup("");
  f->clientid = strdup("");
  f->clientsecret = strdup("");
  return (Feature*)f;
}

// ---- accessors (secrets.h) --------------------------------------------------

Feature* sdk_feature_secrets(ProjectNameSDK* sdk) {
  if (NULL == sdk) return NULL;
  for (size_t i = 0; i < sdk->features_len; i++) {
    Feature* f = sdk->features[i];
    if (0 == strcmp(f->vt->name(f), "secrets")) return f;
  }
  return NULL;
}

struct sek_sekreto* feature_secrets_sekreto(Feature* f) {
  return NULL == f ? NULL : ((SecretsFeature*)f)->sek;
}

const char* feature_secrets_credential(Feature* f) {
  return NULL == f ? "" : ((SecretsFeature*)f)->cred;
}

const char* feature_secrets_initerr(Feature* f) {
  return NULL == f ? NULL : ((SecretsFeature*)f)->initerr;
}
