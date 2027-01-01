// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The c port of
// tm/ts/src/feature/secrets/SecretsFeature.ts, following the GO port's
// structure (tm/go/feature/secrets_feature.go) - same contract, c idiom.
//
// The credential option keeps exactly its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a store named `options` - so an explicit value always wins, by
// sekreto's own first-hit rule rather than by special-case logic.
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
// the chain resolves is then a REFRESH token, which refreshes a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when
// a response status in `exchange.statuses` (401) says it is spent the
// wrapper refreshes it and retries the same request once. Test mode refreshes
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
//     promise apparatus. The pool a chain is built from goes with the
//     client, and a refresh has one of its own that goes with the call;
//     plugin's C port holds its declarations in a process arena regardless.

#include "scope.h"
#include "ascii.h"

#include "secrets.h"

#include "sekreto.h"

#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
  int64_t refreshes;     // token refreshes (test mode included)
  int64_t refused;  // requests the fail-closed gate refused to send
} SecretsTrack;

typedef struct {
  Feature base;
  const char* name;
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

  // What prepare_auth places: the config declares auth only where it places
  // a credential, and the client's set gives each scheme's kind and
  // placement. A refreshed token goes to the scheme at target, -1 for none.
  bool declared;
  voxgig_value* schemes;
  long target;
  bool lone;
  const char* tokenid;

  // Each record's id and the name the chain is asked for it by, and the ids
  // a scheme sends, which decide a hit; what the chain resolved, by id.
  const char** ids;
  const char** names;
  size_t nnames;
  const char** sends;
  size_t nsends;
  voxgig_value* held;

  const char* secretname;
  const char* refreshname;
  const char* clientnames[2];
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
  // The refresh token the chain gave last, and the one the next refresh sends.
  char* stored;
  char* refresh;
  char* clientid;
  char* clientsecret;
  // When a token that stated its life is refreshed again, in now_ms() time;
  // zero when it stated none.
  int64_t renewat;
  // The transport's refusal of the last refresh, which the gate answers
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

// A program reaches it through the live chain too, outside every call.
static sek_err custom_lookup(sek_provider* self, const char* name, char** out) {
  CustomData* d = (CustomData*)self->data;
  sek_err failed = NULL;
  v_scope* step = scope_step();
  voxgig_value* got = call_vfn(d->fn, v_str(name));
  const char* emsg = voxgig_is_map(got) ? get_str(got, "__err__") : NULL;
  if (NULL != emsg) failed = sek_strdup(d->pool, emsg);
  // Noval, Null, or anything else that is not a string: a MISS.
  *out = voxgig_is_string(got) ? sek_strdup(d->pool, voxgig_as_string(got)) : NULL;
  scope_close(step);
  return failed;
}

static const char* custom_describe(sek_provider* self) {
  (void)self;
  return "custom";
}

static sek_provider* custom_provider(sek_pool* pool, voxgig_value* fn) {
  CustomData* d = (CustomData*)sek_alloc(pool, sizeof(CustomData));
  d->fn = fn;
  d->pool = pool;
  return sek_provider_new(pool, custom_lookup, custom_describe, d);
}

// ---- the values given in code ----------------------------------------------

static sek_err given_lookup(sek_provider* self, const char* name, char** out) {
  sek_map* given = (sek_map*)self->data;
  const char* found = sek_map_get(given, name);
  *out = NULL == found ? NULL : sek_strdup(given->pool, found);
  return NULL;
}

static const char* given_describe(sek_provider* self) {
  (void)self;
  return "options";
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
  return f->declared && !off;
}

static const char* secrets_text(SecretsFeature* f, const char* id) {
  voxgig_value* v = option_value(f->rootctx, option_entry(id));
  return voxgig_is_string(v) ? voxgig_as_string(v) : NULL;
}

static size_t secrets_count(voxgig_value* list) {
  return v_is_list(list) ? voxgig_as_list(list)->len : 0;
}

static voxgig_value* secrets_item(voxgig_value* list, size_t i) {
  return voxgig_as_list(list)->items[i];
}

// The scheme a refreshed token goes to; NULL where the set has none.
static voxgig_value* secrets_target(SecretsFeature* f) {
  return 0 <= f->target ? secrets_item(f->schemes, (size_t)f->target) : NULL;
}

// Whether the target is a scheme this feature refreshes a token for.
static bool secrets_refreshes(SecretsFeature* f, voxgig_value* scheme) {
  return NULL != scheme && v_str_eq(getp(scheme, "feature"), f->name);
}

// A record's option, as the caller set it.
static const char* secrets_option(SecretsFeature* f, const char* id) {
  voxgig_value* v = NULL == id ? NULL : option_value(f->rootctx, option_entry(id));
  return voxgig_is_string(v) ? voxgig_as_string(v) : NULL;
}

// The option a slot of the target reads; the credential's by default.
static const char* secrets_slot(SecretsFeature* f, const char* slot) {
  voxgig_value* target = secrets_target(f);
  return NULL == target ? NULL : secrets_option(f, option_slot_id(target, slot));
}

// What the signer and option_held read: the token held, and each record the
// chain resolved. The feature is gated, so its state travels in the shared map.
static void secrets_share(SecretsFeature* f) {
  if (!v_is_map(f->shared)) return;
  setp(f->shared, "secrets", cmap(3,
    "credential", v_str(f->cred),
    "tokenid", v_str(NULL == f->tokenid ? "" : f->tokenid),
    "held", f->held));
}

static bool secrets_holds(SecretsFeature* f, const char* id) {
  return NULL != id && NULL != get_str(f->held, id);
}

// Under Basic the token is the user half: prepare_auth's pair. Malloc'd.
static char* secrets_pair(SecretsFeature* f, voxgig_value* scheme, const char* token) {
  voxgig_value* held = option_held(f->rootctx, get_str(getp(scheme, "slot"), "pass"));
  const char* pass = voxgig_is_string(held) ? voxgig_as_string(held) : "";
  size_t n = strlen(token) + 1 + strlen(pass) + 1;
  char* pair = (char*)malloc(n);
  if (NULL == pair) return NULL;
  snprintf(pair, n, "%s:%s", token, pass);
  char* value = clean_base64(pair);
  free(pair);
  if (NULL != value) clean_add_cfg(f->cleancfg, value);
  return value;
}

static char* secrets_escurl(const char* text) {
  voxgig_value* v = voxgig_new_string(text);
  char* out = voxgig_escurl(v);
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
  size_t len, qlen;
  part_url(url, &len, &qlen);
  const char* query = url + len;
  char* out = (char*)malloc(strlen(url) + klen + (NULL == value ? 0 : strlen(value)) + 3);
  if (NULL != out) {
    memcpy(out, url, len);
    out[len] = '\0';
    const char* sep = "?";
    bool held = false;
    for (const char* pair = qlen < 2 ? NULL : query + 1; NULL != pair;) {
      size_t plen = strcspn(pair, "&#");
      bool mine = klen == strcspn(pair, "=&#") && 0 == strncmp(pair, key, klen);
      if (!mine) {
        len += (size_t)sprintf(out + len, "%s%.*s", sep, (int)plen, pair);
        sep = "&";
      } else if (NULL != value && !held) {
        len += (size_t)sprintf(out + len, "%s%s=%s", sep, key, value);
        sep = "&";
        held = true;
      }
      pair = '&' == pair[plen] ? pair + plen + 1 : NULL;
    }
    if (NULL != value && !held) len += (size_t)sprintf(out + len, "%s%s=%s", sep, key, value);
    strcpy(out + len, query + qlen);
  }
  free(key);
  free(value);
  return out;
}

// The URL to send; one rebuilt here replaces *owned, which the caller frees.
static const char* secrets_sent(const char* url, const char* name, const char* token, char** owned) {
  char* next = secrets_requery(url, name, token);
  if (NULL == next) return url;
  free(*owned);
  *owned = next;
  return next;
}

// A scheme's credential where prepare_auth places it: a set of one scheme
// takes the client's auth.name and auth.prefix options. Answers the URL to send.
static const char* secrets_replace(SecretsFeature* f, const char* url, voxgig_value* fetchdef,
                                   voxgig_value* scheme, const char* token, char** owned) {
  voxgig_value* auth = getp(scheme, "auth");
  const char* in = get_str(auth, "in");
  const char* where = NULL == in ? "header" : 0 == strcmp("query", in) ? "query"
    : 0 == strcmp("cookie", in) ? "cookie" : "header";
  const char* declared = get_str(auth, "name");
  if (NULL == declared || '\0' == declared[0]) declared = "Authorization";
  const char* asked = f->lone ? secrets_text(f, "auth.name") : NULL;
  const char* name = NULL != asked && '\0' != asked[0] ? asked : declared;

  if (0 == strcmp(where, "query")) return secrets_sent(url, name, token, owned);

  voxgig_value* headers = getp(fetchdef, "headers");
  if (!voxgig_is_map(headers)) return url;
  if (0 == strcmp(where, "cookie")) {
    set_cookie(headers, name, token);
    return url;
  }

  char* lower = header_lower(name);
  drop_header(headers, lower);
  char* value = v_str_eq(getp(scheme, "kind"), "basic") ? secrets_pair(f, scheme, token) : strdup(token);
  const char* prefix = f->lone ? secrets_text(f, "auth.prefix") : get_str(auth, "prefix");
  if (NULL != value) {
    // Empty prefix (a raw apiKey credential) must not add a leading space.
    if (NULL == prefix || '\0' == prefix[0]) {
      setp(headers, lower, v_str(value));
    } else {
      size_t n = strlen(prefix) + 1 + strlen(value) + 1;
      char* buf = (char*)malloc(n);
      snprintf(buf, n, "%s %s", prefix, value);
      setp(headers, lower, v_str(buf));
      free(buf);
    }
  }
  free(value);
  free(lower);
  return url;
}

// prepare_auth runs before the chain is asked here, at the transport, so each
// scheme of the set whose credential the chain resolved, or the exchange
// holds, is placed again where prepare_auth places it, over what the caller set
// under a scheme's name and beside what the call passes. A signing scheme is
// the hmac feature's, which reads the resolved key itself.
static const char* secrets_place(SecretsFeature* f, const voxgig_strvec* own, const char* url,
                                 voxgig_value* fetchdef, char** owned) {
  if (!secrets_authon(f)) return url;
  voxgig_value* on = feature_option(f->rootctx, "hmac", "active");
  bool signing = voxgig_is_bool(on) && voxgig_as_bool(on);
  size_t n = secrets_count(f->schemes);
  const char** tokens = (const char**)calloc(n + 1, sizeof(char*));
  voxgig_value** lacking = (voxgig_value**)calloc(n + 1, sizeof(voxgig_value*));
  size_t nlacking = 0;
  bool held = false;
  for (size_t i = 0; i < n; i++) {
    voxgig_value* scheme = secrets_item(f->schemes, i);
    bool signs = v_str_eq(getp(scheme, "kind"), "hmac");
    if ((signs && signing) || scheme_carried(f->rootctx, scheme, f->lone, own)) continue;
    const char* token = NULL;
    if (NULL != f->exchange && (long)i == f->target) {
      token = f->cred;
    } else if (v_str_eq(getp(scheme, "kind"), "basic")) {
      voxgig_value* slot = getp(scheme, "slot");
      if (secrets_holds(f, get_str(slot, "user")) || secrets_holds(f, get_str(slot, "pass"))) {
        voxgig_value* user = option_held(f->rootctx, get_str(slot, "user"));
        token = voxgig_is_string(user) ? voxgig_as_string(user) : NULL;
      }
    } else if (!signs) {
      const char* id = option_slot_id(scheme, NULL);
      token = NULL == id ? NULL : get_str(f->held, id);
    }
    if (NULL != token && '\0' != token[0]) {
      tokens[i] = token;
      held = true;
    } else {
      lacking[nlacking++] = scheme;
    }
  }

  const char* sent = url;
  if (held) {
    voxgig_strvec gone = drop_caller(f->rootctx, getp(fetchdef, "headers"), own, lacking, nlacking);
    for (size_t i = 0; i < gone.len; i++) sent = secrets_sent(sent, gone.data[i], NULL, owned);
    voxgig_strvec_free(&gone);
  }
  for (size_t i = 0; i < n; i++) {
    if (NULL == tokens[i]) continue;
    sent = secrets_replace(f, sent, fetchdef, secrets_item(f->schemes, i), tokens[i], owned);
  }
  free(tokens);
  free(lacking);
  return sent;
}

// Where prepare_auth placed the credential the API refused: the target's.
static const char* secrets_reauth(SecretsFeature* f, const char* url, voxgig_value* fetchdef,
                                  char** owned) {
  voxgig_value* target = secrets_target(f);
  return NULL == target ? url : secrets_replace(f, url, fetchdef, target, f->cred, owned);
}

// Every value this feature resolves or refreshes is a secret the SDK handles,
// and none arrives under an option key the intake registration saw. The
// live options map is the client's own, so the registry it carries is the
// one every context reads.
static void secrets_setcred(SecretsFeature* f, const char* value) {
  free(f->cred);
  f->cred = strdup(NULL == value ? "" : value);
  if ('\0' != f->cred[0]) clean_add_cfg(f->cleancfg, f->cred);
  secrets_share(f);
}

// A value the chain or an exchange gave, held by the feature and registered.
static void secrets_held(SecretsFeature* f, char** slot, const char* value) {
  free(*slot);
  *slot = strdup(NULL == value ? "" : value);
  if ('\0' != (*slot)[0]) clean_add_cfg(f->cleancfg, *slot);
}

// The transport's own refusal, in place of the last; NULL for none.
static void secrets_refusal(SecretsFeature* f, PNError* e) {
  PNError* was = f->refused;
  f->refused = pn_error_keep(e);
  pn_error_free(was);
}

// ---- the exchange -----------------------------------------------------------

#define SECRETS_REDIRECT_MAX 5

// The exchange's own bound: the timeout feature's wrapper is above it.
#define SECRETS_TIMEOUT_MS 30000

static void secrets_pool_free(void* pool) { sek_pool_free((sek_pool*)pool); }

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

// The refresh token an answer gives in place of the one sent, by the name that
// one had, else `refresh_token`. An exchange can also send a key or a password,
// which it is asked with again whatever the answer holds.
static const char* secrets_reissued(const SecretsExchange* x, voxgig_value* body) {
  const char* word = x->request;
  while ('\0' != *word && 0 != ascii_ncasecmp(word, "refresh", 7)) word++;
  if ('\0' == *word) return NULL;
  const char* names[2] = {x->request, "refresh_token"};
  for (int i = 0; i < 2; i++) {
    const char* value = 0 == strcmp(names[i], x->response) ? NULL : get_str(body, names[i]);
    if (NULL != value && '\0' != value[0]) return value;
  }
  return NULL;
}

// One request of the exchange, through the SDK's own transport beneath every
// feature's wrapper: it holds the test feature's block and the GET-only
// guard, and its refusal is kept for the gate. A pool-owned message on failure.
static const char* secrets_send(SecretsFeature* f, sek_pool* pool, Context* ctx,
                                const char* url, voxgig_value* fetchdef, voxgig_value** res) {
  PNError* ferr = NULL;
  *res = fetcher_util(NULL, ctx, url, fetchdef, &ferr);
  if (NULL == ferr) return NULL;
  // The exchange's own limit lapsed. Under that code the timeout feature would
  // count it as the call's.
  if (NULL != ferr->code && 0 == strcmp("timeout", ferr->code)) {
    ferr = context_make_error(ctx, "fetch_transport",
      sek_fmt(pool, "secrets: token exchange failed: no answer within %dms from %s", SECRETS_TIMEOUT_MS, url));
  }
  secrets_refusal(f, ferr);
  return sek_strdup(pool, ferr->msg ? ferr->msg : "secrets: transport failed");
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
// a second of the refresh. No expires_in sets no expiry.
static int64_t secrets_expiry(voxgig_value* expires) {
  double seconds = 0;
  if (voxgig_is_number(expires)) {
    seconds = (double)to_int(expires);
  } else if (voxgig_is_string(expires)) {
    seconds = voxgig_strtod(voxgig_as_string(expires), NULL);
  }
  if (!(0 < seconds)) return 0;
  double life = seconds - 60 < 1 ? 1 : seconds - 60;
  return now_ms() + (int64_t)(life * 1000);
}

// The client grant's request: RFC 6749 section 2.3.1 Basic, each half
// form-encoded before the pair is joined, and the grant as a form body.
static voxgig_value* secrets_grantdef(SecretsFeature* f, sek_pool* pool) {
  SecretsExchange* x = f->exchange;
  char* pair = sek_fmt(pool, "%s:%s", secrets_form_part(pool, f->clientid),
                       secrets_form_part(pool, f->clientsecret));
  char* basic = clean_base64(pair);
  if (NULL != basic) clean_add_cfg(f->cleancfg, basic);
  char* authz = sek_fmt(pool, "Basic %s", NULL == basic ? "" : basic);
  free(basic);
  char* body = '\0' == x->scope[0]
    ? sek_fmt(pool, "grant_type=%s", SECRETS_GRANT_CLIENT)
    : sek_fmt(pool, "grant_type=%s&scope=%s", SECRETS_GRANT_CLIENT,
              secrets_form_part(pool, x->scope));
  return cmap(5,
    "method", v_str(x->method),
    "headers", cmap(2,
      "content-type", v_str("application/x-www-form-urlencoded"),
      "authorization", v_str(authz)),
    "body", v_str(body),
    "redirect", v_str("manual"),
    "timeout", v_num(SECRETS_TIMEOUT_MS));
}

// Where a caller sets what refreshes a token: the record's option where the scheme
// names one, else the feature's own. Malloc'd.
static char* secrets_at(voxgig_value* slot, const char* key, const char* fkey) {
  const char* id = NULL == slot ? NULL : get_str(slot, key);
  return NULL != id && NULL != option_entry(id) ? strdup(option_path(id)) : feature_path("secrets", fkey);
}

// Refresh an access token by the exchange's grant. Answers sekreto-style: a
// pool-owned message, or NULL for success with the token in f->cred.
static const char* secrets_refresh_now(SecretsFeature* f, Context* ctx) {
  SecretsExchange* x = f->exchange;
  secrets_refusal(f, NULL);

  // TEST MODE REFRESHES NOTHING. The test feature replaces the transport so no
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
    f->track.refreshes++;
    return NULL;
  }

  sek_pool* pool = (sek_pool*)v_defer(sek_pool_new(), secrets_pool_free);
  // Copied, since a nested request from a callback may replace the one held.
  const char* refresh = sek_strdup(pool, f->refresh);

  // Each named by the option the caller sets it with.
  voxgig_value* target = secrets_target(f);
  voxgig_value* slot = secrets_refreshes(f, target) ? getp(target, "slot") : NULL;
  const char* missing = NULL;
  if (x->client) {
    const char* held[2][4] = {
      {f->clientid, f->clientnames[0], "id", "exchange.clientid"},
      {f->clientsecret, f->clientnames[1], "secret", "exchange.clientsecret"},
    };
    for (int i = 0; i < 2 && NULL == missing; i++) {
      if (NULL == held[i][0] || '\0' == held[i][0][0]) {
        char* at = secrets_at(slot, held[i][2], held[i][3]);
        missing = sek_fmt(pool,
          "secrets: no client credentials: the provider chain has no '%s', and "
          "%s is unset", held[i][1], at);
        free(at);
      }
    }
  } else if (NULL == refresh || '\0' == refresh[0]) {
    char* at = secrets_at(slot, "refresh", "exchange.refresh");
    bool or = '\0' != f->secretname[0] && 0 != strcmp(f->secretname, f->refreshname);
    missing = sek_fmt(pool,
      "secrets: no refresh token: the provider chain has no '%s%s%s', and "
      "%s is unset", f->refreshname, or ? "' or '" : "", or ? f->secretname : "", at);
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
  char* url = '\0' != x->url[0] ? sek_fmt(pool, "%s", x->url)
                                 : sek_fmt(pool, "%.*s/%s", (int)blen, base, path);

  // The body is MARSHALLED, never concatenated: a refresh token (or a
  // configured request-field name) carrying a quote, backslash or newline
  // must arrive as that literal value, not as malformed JSON. sekreto's
  // own JSON writer does it.
  voxgig_value* fetchdef;
  if (x->client) {
    fetchdef = secrets_grantdef(f, pool);
  } else {
    sek_json* body = sek_json_obj(pool);
    sek_json_set(pool, body, x->request, sek_json_str(pool, refresh));
    char* bodytext = sek_json_stringify(pool, body);

    // Never followed: a redirect would carry the refresh token on.
    fetchdef = cmap(5,
      "method", v_str(x->method),
      "headers", cmap(1, "content-type", v_str("application/json")),
      "body", v_str(bodytext),
      "redirect", v_str("manual"),
      "timeout", v_num(SECRETS_TIMEOUT_MS));
  }

  voxgig_value* res = NULL;
  const char* sent = secrets_send(f, pool, ctx, url, fetchdef, &res);
  if (NULL != sent) return sent;

  // By option alone, and only while the exchange stays on its own origin.
  const char* at = url;
  for (int hops = 0; x->sameorigin && hops < SECRETS_REDIRECT_MAX; hops++) {
    char* next = secrets_moved(pool, url, at, res);
    if (NULL == next) break;
    at = next;
    answer_body_cancel(res);
    sent = secrets_send(f, pool, ctx, at, fetchdef, &res);
    if (NULL != sent) return sent;
  }

  int64_t status = to_int(getp(res, "status"));
  if (200 > status || 300 <= status) {
    answer_body_cancel(res);
    return sek_fmt(pool, "secrets: token exchange failed: %lld from %s",
                   (long long)status, url);
  }

  voxgig_value* jf = getp(res, "json");
  bool read = voxgig_is_func(jf);
  voxgig_value* parsed;
  if (read) {
    parsed = call_json(jf);
  } else {
    voxgig_value* raw = getp(res, "body");
    parsed = voxgig_is_string(raw) ? json_parse(json_text(voxgig_as_string(raw))) : raw;
  }

  const char* token = get_str(parsed, x->response);

  if (!read) answer_body_cancel(res);

  if (NULL == token || '\0' == token[0]) {
    return sek_fmt(pool, "secrets: token exchange returned no '%s' field from %s",
                   x->response, url);
  }

  // The endpoint may refuse the token sent from now on, or revoke both.
  const char* next = x->client ? NULL : secrets_reissued(x, parsed);
  if (NULL != next) {
    clean_add_cfg(f->cleancfg, next);
    if (0 == strcmp(refresh, f->refresh)) secrets_held(f, &f->refresh, next);
  }

  f->renewat = secrets_expiry(getp(parsed, "expires_in"));
  secrets_setcred(f, token);
  f->track.refreshes++;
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
  secrets_refusal(f, refused);
  return sek_strdup(pool, NULL != refused->msg ? refused->msg : "secrets: refused");
}

// One resolution. A settled SUCCESS is kept only when caching is on
// (`cache: false` means every request asks the chain again, and sekreto's
// own cache is off with it); a FAILURE is never kept, so a transient vault
// outage never poisons the client - the next request asks again. Answers
// the provider's own message, or NULL.
static const char* secrets_hold(SecretsFeature* f, Context* ctx, bool hit);

static bool secrets_sends(SecretsFeature* f, const char* id) {
  for (size_t i = 0; i < f->nsends; i++) {
    if (0 == strcmp(f->sends[i], id)) return true;
  }
  return false;
}

static const char* secrets_resolve(SecretsFeature* f, Context* ctx) {
  if (NULL != f->initerr) return f->initerr;
  if (f->cache && f->resolved) return NULL;
  if (NULL == f->sek || !secrets_authon(f)) return NULL;

  // A miss after a hit, with caching off, withdraws the credential. A
  // credential each scheme sends decides the hit. A provider ERROR fails the
  // op (via the transport gate); only a MISS falls through.
  bool hit = true;
  secrets_refusal(f, NULL);
  for (size_t i = 0; i < f->nnames; i++) {
    char* found = NULL;
    sek_err err = sek_try(f->sek, f->names[i], &found);
    if (NULL != err) return err;
    if (NULL == found) {
      if (secrets_sends(f, f->ids[i])) hit = false;
      voxgig_map_erase(voxgig_as_map(f->held), f->ids[i]);
    } else {
      clean_add_cfg(f->cleancfg, found);
      setp(f->held, f->ids[i], v_str(found));
    }
  }
  secrets_share(f);

  // The client-credentials grant asks the chain for the client's pair.
  if (NULL != f->exchange && f->exchange->client) {
    char* id = NULL;
    char* secret = NULL;
    sek_err cerr = sek_try(f->sek, f->clientnames[0], &id);
    if (NULL == cerr) cerr = sek_try(f->sek, f->clientnames[1], &secret);
    if (NULL != cerr) return cerr;
    f->track.resolves++;
    secrets_held(f, &f->clientid, id);
    secrets_held(f, &f->clientsecret, secret);
    return secrets_hold(f, ctx, hit);
  }

  if (NULL == f->exchange) {
    // An UNCACHED miss after an earlier hit is a revocation: the chain now
    // says no provider has the secret, so the resolved value must not keep
    // going out on the wire, and only a hit is kept.
    f->track.resolves++;
    secrets_setcred(f, NULL == f->tokenid ? NULL : get_str(f->held, f->tokenid));
    f->resolved = hit;
    return NULL;
  }

  // A refresh token is asked for by its record's id, else the credential's name.
  char* found = NULL;
  sek_err err = sek_try(f->sek, f->refreshname, &found);
  if (NULL == err && NULL == found && '\0' != f->secretname[0] &&
      0 != strcmp(f->secretname, f->refreshname)) {
    err = sek_try(f->sek, f->secretname, &found);
  }
  if (NULL != err) return err;
  f->track.resolves++;

  // Exchanging: the chain resolves the REFRESH token. A miss is not fatal:
  // the credential the caller set may be a usable access token. A chain that
  // answers as before leaves the token an exchange gave in place of it.
  const char* stored = NULL == found ? "" : found;
  if (0 != strcmp(f->stored, stored)) {
    secrets_held(f, &f->stored, stored);
    secrets_held(f, &f->refresh, stored);
  }

  return secrets_hold(f, ctx, hit);
}

static const char* secrets_hold(SecretsFeature* f, Context* ctx, bool hit) {
  if ('\0' == f->cred[0]) {
    // A starting access token supplied as the OPTION: read from the frozen
    // options map (no feature ever writes it).
    const char* held = secrets_slot(f, NULL);
    if (NULL != held && '\0' != held[0]) secrets_setcred(f, held);
  }
  if ('\0' != f->cred[0]) {
    // Spend it: if it is stale the API answers with an expiry status and
    // the wrapper refreshes it, which is the same path expiry takes anyway.
    f->resolved = hit;
    return NULL;
  }

  const char* berr = secrets_refresh_now(f, ctx);
  if (NULL != berr) return berr;
  f->resolved = hit;
  return NULL;
}

// A token past the life its refresh stated is replaced before it is sent.
// A failed refresh leaves it held for the API to judge, as a failed
// refresh on a refusal does.
static void secrets_renew(SecretsFeature* f, Context* ctx) {
  if (0 == f->renewat || now_ms() < f->renewat) return;
  if (NULL != secrets_refresh_now(f, ctx)) secrets_refusal(f, NULL);
}

// ---- the transport wrapper --------------------------------------------------

static voxgig_value* secrets_fetch(Fetcher* self, Context* ctx, const char* url,
                                   voxgig_value* fetchdef, PNError** err) {
  SecretsState* st = (SecretsState*)self->state;
  SecretsFeature* f = st->f;
  *err = NULL;
  if (NULL != bare_of(ctx, url, fetchdef)) return fetcher_call(st->inner, ctx, url, fetchdef, err);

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
  // A call that passes the client's one credential itself needs nothing
  // resolved or refreshed for it.
  voxgig_strvec own = own_names(ctx);
  voxgig_value* target = secrets_target(f);
  bool mine = NULL != target && scheme_carried(f->rootctx, target, f->lone, &own);
  if (mine && f->lone) {
    voxgig_strvec_free(&own);
    register_query(f->rootctx, url, NULL);
    return fetcher_call(st->inner, ctx, url, fetchdef, err);
  }
  const char* rerr = secrets_resolve(f, ctx);
  if (NULL != rerr) {
    voxgig_strvec_free(&own);
    f->track.refused++;
    *err = NULL != f->refused ? pn_error_own(pn_error_keep(f->refused))
                              : context_make_error(ctx, "secrets_resolve", rerr);
    secrets_refusal(f, NULL);
    return NULL;
  }

  secrets_renew(f, ctx);

  // Inject what the chain resolved into THIS request (prepare_auth placed the
  // options; the chain-resolved values live in feature state instead). A
  // credential in the query rides in the URL sent.
  char* owned = NULL;
  const char* sent = secrets_place(f, &own, url, fetchdef, &owned);
  voxgig_strvec_free(&own);
  register_query(f->rootctx, sent, NULL);

  // A refusal of an unauthenticated request, or of the call's own credential,
  // is not an expired token, and retrying would transmit the credential that
  // auth off withholds.
  if (NULL == f->exchange || !secrets_authon(f) || mine) {
    voxgig_value* out = fetcher_call(st->inner, ctx, sent, fetchdef, err);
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
    voxgig_value* out = fetcher_call(st->inner, ctx, sent, fetchdef, &e);

    if (NULL != e || attempt >= max || !secrets_spent(f, out)) {
      free(used);
      free(owned);
      *err = e;
      return out;
    }

    // A token refreshed since this attempt left (single threaded, so only by
    // a nested request from a callback) is used before another is refreshed:
    // a second exchange for a token that is already fresh is wasted, and
    // on a provider that invalidates the previous credential on issuance
    // it breaks this request's own retry.
    if ('\0' == f->cred[0] || 0 == strcmp(f->cred, used)) {
      const char* berr = secrets_refresh_now(f, ctx);
      if (NULL != berr) {
        // The refresh failed: answer with the API's own refusal rather
        // than this one. The caller asked for data, and the refusal is
        // the more useful of the two - the exchange error is a symptom.
        secrets_refusal(f, NULL);
        free(used);
        free(owned);
        return out;
      }
    }
    free(used);

    answer_body_cancel(out);
    voxgig_value* again = transfer_resend(fetchdef);
    if (NULL == again) {
      free(owned);
      *err = transfer_body_spent(ctx, out, NULL, "repeated with the new token");
      return NULL;
    }
    fetchdef = again;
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

// The name the chain is asked for a record by: its id, or for the credential
// of a set of one scheme the name the caller gives.
static const char* secrets_name_of(SecretsFeature* f, const char* named, voxgig_value* scheme,
                                   const char* id) {
  const char* sends = option_slot_id(scheme, NULL);
  return f->lone && '\0' != named[0] && NULL != sends && 0 == strcmp(id, sends) ? named : id;
}

// A value the caller set joins the first store under its name. Registered
// even with no name to ask by, since it is a secret the SDK handles.
static void secrets_give(SecretsFeature* f, sek_map** given, const char* name, const char* value) {
  if (NULL == value || '\0' == value[0]) return;
  clean_add_cfg(f->cleancfg, value);
  if (NULL == name || '\0' == name[0]) return;
  if (NULL == *given) *given = sek_map_new(f->pool);
  sek_map_set(*given, name, value);
}

static void secrets_unchain(SecretsFeature* f) {
  if (NULL != f->sek) sek_close(f->sek);
  f->sek = NULL;
  sek_pool_free(f->pool);
  f->pool = NULL;
}

static void secrets_free(void* ptr) {
  SecretsFeature* f = (SecretsFeature*)ptr;
  secrets_unchain(f);
  secrets_refusal(f, NULL);
  free(f->initerr);
  free(f->cred);
  free(f->stored);
  free(f->refresh);
  free(f->clientid);
  free(f->clientsecret);
  free(f);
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
  // credential, and the client's set gives each scheme's kind and placement,
  // with auth on or off. A refreshed token goes to the scheme that refreshes its token,
  // else to the set's first that sends a credential.
  voxgig_value* schemes = getp(option_declared_set(ctx), "scheme");
  f->schemes = v_is_list(schemes) ? schemes : v_list();
  size_t nschemes = secrets_count(f->schemes);
  for (size_t i = 0; i < nschemes && 0 > f->target; i++) {
    if (secrets_refreshes(f, secrets_item(f->schemes, i))) f->target = (long)i;
  }
  for (size_t i = 0; i < nschemes && 0 > f->target; i++) {
    if (!v_str_eq(getp(secrets_item(f->schemes, i), "kind"), "hmac")) f->target = (long)i;
  }
  voxgig_value* tscheme = secrets_target(f);
  f->lone = 1 == nschemes;
  f->declared = voxgig_is_map(config_option(ctx, option_entry("auth")));
  f->tokenid = option_slot_id(tscheme, NULL);

  // WRAP FIRST. The fail-closed gate needs the seam whatever happens
  // below - a chain that fails to build must still refuse to send - so the
  // wrapper is installed before anything here can fail, and the exchange
  // (when on) additionally needs to SEE responses: a spent token is only
  // ever discovered from one, and this is the one place a response can be
  // seen and the request tried again.
  Utility* util = context_util(ctx);
  SecretsState* st = (SecretsState*)v_defer(calloc(1, sizeof(SecretsState)), free);
  st->inner = util->fetcher;
  st->f = f;
  util->fetcher = fetcher_new(secrets_fetch, st);

  // The provider chain is asked for each credential by its option's id, or
  // for the one of a set of one scheme by the name the caller gives.
  const char* named = fopt_str(options, "name", "");
  f->secretname = NULL == f->tokenid ? named : secrets_name_of(f, named, tscheme, f->tokenid);
  // A refresh token is asked for by its record's id, else the credential's name.
  const char* refreshid = secrets_refreshes(f, tscheme) ? get_str(getp(tscheme, "slot"), "refresh") : NULL;
  f->refreshname = NULL == refreshid ? f->secretname : f->lone && '\0' != named[0] ? named : refreshid;
  f->cache = fopt_bool(options, "cache", true);
  secrets_unchain(f);
  f->pool = sek_pool_new();

  // Exchange config, normalised once. NULL when off, so every later
  // decision is a NULL check. A set with no scheme to place a refreshed token
  // refreshes none.
  voxgig_value* xopts = fopt_map(options, "exchange");
  if (0 <= f->target && fopt_bool(xopts, "active", false)) {
    SecretsExchange* x = (SecretsExchange*)v_defer(calloc(1, sizeof(SecretsExchange)), free);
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
      x->statuses = (int64_t*)v_defer(calloc(l->len, sizeof(int64_t)), free);
      for (size_t i = 0; i < l->len; i++) {
        if (voxgig_is_number(l->items[i])) x->statuses[x->nstatuses++] = to_int(l->items[i]);
      }
    }
    if (0 == x->nstatuses) {
      x->statuses = (int64_t*)v_defer(calloc(1, sizeof(int64_t)), free);
      x->statuses[0] = 401;
      x->nstatuses = 1;
    }
    f->exchange = x;
  }

  size_t cap = 4;
  size_t count = 0;
  sek_spec* specs = (sek_spec*)calloc(cap, sizeof(sek_spec));
#define SPEC_PUSH(s) do { \
    if (count == cap) { cap *= 2; specs = (sek_spec*)realloc(specs, cap * sizeof(sek_spec)); } \
    specs[count++] = (s); \
  } while (0)

  // The explicit values, when set, are the first store in the chain: each
  // record under the name the chain is asked for it by. Read DIRECTLY, not
  // through fopt_str, which answers its default for an empty string: an
  // explicitly EMPTY value means "defer to the chain".
  sek_map* given = NULL;

  // A scheme that refreshes its token is asked for that token alone, and with the
  // exchange on, the chain holds what refreshes it instead.
  size_t records = 0;
  for (size_t i = 0; i < nschemes; i++) {
    voxgig_value* slot = getp(secrets_item(f->schemes, i), "slot");
    records += v_is_map(slot) ? voxgig_as_map(slot)->len : 0;
  }
  f->ids = (const char**)v_defer(calloc(records + 1, sizeof(char*)), free);
  f->names = (const char**)v_defer(calloc(records + 1, sizeof(char*)), free);
  f->sends = (const char**)v_defer(calloc(records + 1, sizeof(char*)), free);
  for (size_t i = 0; i < nschemes; i++) {
    voxgig_value* scheme = secrets_item(f->schemes, i);
    if (NULL != f->exchange && (long)i == f->target) continue;
    bool refreshes = secrets_refreshes(f, scheme);
    const char* sends = option_slot_id(scheme, NULL);
    voxgig_value* slot = getp(scheme, "slot");
    voxgig_map* sm = v_is_map(slot) ? voxgig_as_map(slot) : NULL;
    size_t nids = refreshes ? (NULL == sends ? 0 : 1) : NULL == sm ? 0 : sm->len;
    for (size_t j = 0; j < nids; j++) {
      voxgig_value* entry = refreshes ? NULL : sm->entries[j].value;
      const char* id = refreshes ? sends : voxgig_is_string(entry) ? voxgig_as_string(entry) : NULL;
      bool known = false;
      for (size_t k = 0; NULL != id && k < f->nnames && !known; k++) known = 0 == strcmp(f->ids[k], id);
      if (NULL == id || known) continue;
      const char* name = secrets_name_of(f, named, scheme, id);
      f->ids[f->nnames] = id;
      f->names[f->nnames++] = name;
      secrets_give(f, &given, name, secrets_option(f, id));
      if (NULL != sends && 0 == strcmp(id, sends)) f->sends[f->nsends++] = id;
    }
  }

  // The exchange reads the records of the scheme it refreshes for, where the set
  // has one, else the feature's own options.
  voxgig_value* xslot = secrets_refreshes(f, tscheme) ? getp(tscheme, "slot") : v_map();
  if (NULL != f->exchange && f->exchange->client) {
    const char* id = get_str(xslot, "id");
    const char* secret = get_str(xslot, "secret");
    if (NULL != id) f->clientnames[0] = id;
    if (NULL != secret) f->clientnames[1] = secret;
    secrets_give(f, &given, f->clientnames[0],
      NULL != id ? secrets_option(f, id) : get_str(xopts, "clientid"));
    secrets_give(f, &given, f->clientnames[1],
      NULL != secret ? secrets_option(f, secret) : get_str(xopts, "clientsecret"));
    const char* scope = get_str(xslot, "scope");
    if (NULL != scope) {
      const char* given = secrets_option(f, scope);
      f->exchange->scope = NULL == given ? "" : given;
    }
  } else if (NULL != f->exchange) {
    const char* refresh = get_str(xslot, "refresh");
    secrets_give(f, &given, f->refreshname,
      NULL != refresh ? secrets_option(f, refresh) : get_str(xopts, "refresh"));
  }
  if (NULL != given) {
    sek_spec seat = sek_spec_new(NULL);
    seat.provider = sek_provider_new(f->pool, given_lookup, given_describe, given);
    SPEC_PUSH(seat);
  }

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
  free(specs);
}

static void secrets_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* secrets_track(Feature* fb) {
  SecretsFeature* f = (SecretsFeature*)fb;
  return v_handed(cmap(3,
    "resolves", v_num((double)f->track.resolves),
    "refreshes", v_num((double)f->track.refreshes),
    "refused", v_num((double)f->track.refused)));
}

static const FeatureVT SECRETS_VT = {
  secrets_name, secrets_is_active, secrets_add_options, secrets_init, secrets_hook,
  secrets_track,
};

Feature* feature_secrets_new(void) {
  SecretsFeature* f = (SecretsFeature*)v_defer(calloc(1, sizeof(SecretsFeature)), secrets_free);
  f->base.vt = &SECRETS_VT;
  f->name = "secrets";
  f->active = true; // overridden by init from options
  f->add_opts = NULL;
  f->options = voxgig_new_undef();
  f->target = -1;
  f->schemes = v_list();
  f->held = v_map();
  f->secretname = "";
  f->refreshname = "";
  f->clientnames[0] = SECRETS_CLIENT_ID;
  f->clientnames[1] = SECRETS_CLIENT_SECRET;
  f->cred = strdup("");
  f->stored = strdup("");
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
