// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the c port of tm/ts/test/feature/secrets/Secrets.test.ts, in the shape
// of tm/js/test/feature/secrets/Secrets.test.js and kotlin's SecretsTest.
//
// The contract under test: the credential's OPTION keeps its exact old meaning
// and always wins, because the feature places it FIRST in the provider
// chain (a provider named `options`) - explicit-beats-lookup falls
// out of sekreto's first-hit rule rather than from special-case logic. With
// the feature inactive nothing changes at all. With it active and the
// option unset, the chain (a memory store, a custom provider, a vault)
// supplies the credential instead.
//
// This file lives in the tests/feature/ container on purpose: `target add`
// trims it, along with the feature source and the vendored library, for a
// project whose model does not select `secrets`; the Makefile compiles it
// only when the feature is wired in (its generated kinds.mk exists).
//
// THE CLIENT IS LIVE AND THE TRANSPORT IS THE THING COUNTED. Every wire
// assertion here runs against a real client whose `options.system.fetch` is
// the recorder below - never `test_sdk`, whose test feature REPLACES the
// fetcher with its own in-memory mock and would leave a system.fetch
// counter at zero for a healthy SDK carrying no secrets feature at all. An
// assertion that cannot fail pins no rule, so each fail-closed case carries
// a CONTROL leg: the same construction with a WORKING provider must reach
// the same recorder exactly once, carrying the credential. Only then does
// a zero from the broken provider mean REFUSED rather than UNWIRED. And the
// refusal is matched on the PROVIDER'S OWN message, so an unrelated failure
// (a blocked op, a missing route) cannot stand in for fail-closed.
//
// Both raw paths (sdk_direct, sdk_graphql) are driven, because they run no
// feature hooks at all and are guarded ONLY by the transport wrapper. The
// entity pipeline is driven through the feature harness (feature_harness.h
// fh_op - the same miniature pipeline every other c feature test uses,
// since a template cannot name an entity), whose recorder is the Fetcher
// the wrapper wraps.
//
// NO ENVIRONMENT VARIABLES: the ts/go suites' `env` chains become `memory`
// chains and `custom` providers here. The rule under test - the chain
// answers when the option does not - is identical either way.

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "feature_harness.h" /* test_sdk + Fetcher helpers + ctest.h */

#include "secrets.h"
#include "ascii.h"
#include "sekreto.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32)
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

static int CASES = 0;

// Where the API's scheme signs, each client is pinned to one placing a key.
// opts are at this SDK's model paths.
static voxgig_value* keyed_or(voxgig_value* opts) {
  voxgig_value* pinned = keyed(opts, PLACING);
  return NULL == pinned ? opts : pinned;
}

// The scheme these clients use, the option it reads its credential from, and
// the name a memory provider holds it under.
static voxgig_value* sc_scheme(void) {
  static bool done = false;
  static voxgig_value* scheme = NULL;
  if (!done) {
    voxgig_value* opts = keyed(v_map(), PLACING);
    scheme = NULL == opts ? NULL : scheme_of(opts);
    done = true;
  }
  return scheme;
}

static const char* cred_id(void) {
  const char* ids[7];
  slot_ids(sc_scheme(), ids);
  return NULL == ids[0] ? "apikey" : ids[0];
}

static const char* cred_env(void) {
  static char env[64];
  const char* id = cred_id();
  size_t i = 0;
  for (; '\0' != id[i] && i < sizeof(env) - 1; i++) {
    env[i] = '.' == id[i] ? '_' : (char)ascii_upper((unsigned char)id[i]);
  }
  env[i] = '\0';
  return env;
}

// The credential at its options, for the scheme these clients use.
static voxgig_value* cred(const char* value, const char* second) {
  return credential(value, second, sc_scheme());
}

// Client options: the credential at the options its scheme binds, and the rest.
static voxgig_value* with_cred(voxgig_value* given, voxgig_value* rest) {
  voxgig_map* m = voxgig_is_map(rest) ? voxgig_as_map(rest) : NULL;
  for (size_t i = 0; NULL != m && i < m->len; i++) place(given, m->entries[i].key, m->entries[i].value, false);
  return given;
}
#define RUN(fn)                                                                 \
  do {                                                                         \
    CASES++;                                                                   \
    fn();                                                                      \
  } while (0)

// Where the credential travels, as the scheme says prepare_auth places it,
// and under the DEFAULT client's auth.name, a header's lower-cased. Read from
// a default client because a test's auth switched off leaves no name to read.
// Computed once, held for the run.
static const char* cred_in(void) {
  const char* at = get_str(getp(sc_scheme(), "auth"), "in");
  return NULL != at && (0 == strcmp(at, "query") || 0 == strcmp(at, "cookie")) ? at : "header";
}

static const char* cred_name(void) {
  static char* name = NULL;
  if (NULL != name) return name;
  voxgig_value* v = getpath2(at_home(sdk_options(test_sdk(NULL, keyed_or(at_path(v_map()))))),
    "auth", "name");
  const char* given = voxgig_is_string(v) ? voxgig_as_string(v) : "";
  name = strdup('\0' == given[0] ? "authorization" : given);
  if (0 == strcmp(cred_in(), "header")) {
    for (char* c = name; '\0' != *c; c++) {
      if ('A' <= *c && *c <= 'Z') *c = (char)(*c - 'A' + 'a');
    }
  }
  return name;
}

// The credential a request carries where the scheme places it, or undef.
static voxgig_value* placed(const char* url, voxgig_value* headers) {
  char* found = found_at(url, headers, cred_in(), cred_name());
  voxgig_value* out = NULL == found ? v_undef() : v_str(found);
  free(found);
  return out;
}

static const char* placed_str(const char* url, voxgig_value* headers) {
  voxgig_value* v = placed(url, headers);
  return voxgig_is_string(v) ? voxgig_as_string(v) : NULL;
}

// ---- the recording live transport ------------------------------------------

#define MAX_CALLS 16

typedef struct {
  // Every call, API and token endpoint alike: { url, fetchdef }.
  voxgig_value* calls;
  int api;    // API calls seen
  int token;  // token-endpoint calls seen
  // Status script for API calls, by API call index; 0 means 200.
  int64_t script[MAX_CALLS];
  // Tokens the endpoint answers, by token call index; NULL means "ACCESS0N".
  const char* tokens[MAX_CALLS];
  int64_t tokenstatus; // 0 means 200
  const char* tokenpath;  // substring that marks the token endpoint
  const char* tokenfield; // the response field name
  int64_t expires;  // expires_in on each token; 0 means none
  voxgig_value* answer; // what each token's answer holds beside it; NULL for nothing
  char takes[32];   // the one refresh token it takes, each answer giving the next; "" for any
  int tokenfail;    // refreshes from this one (1-based) answer 500; 0 means none
  bool marked;      // the endpoint answers by its text alone, after a byte-order mark
} Rec;

static Rec* rec_new(void) {
  Rec* r = (Rec*)calloc(1, sizeof(Rec));
  r->calls = v_list();
  r->tokenpath = "/auth/token";
  r->tokenfield = "access_token";
  return r;
}

static voxgig_value* respond(int64_t status, voxgig_value* data) {
  return cmap(5,
    "status", v_num((double)status),
    "statusText", v_str(status >= 400 ? "ERR" : "OK"),
    "headers", v_map(),
    "json", json_thunk(data),
    "body", v_str("not-used"));
}

// args = [url, fetchdef], the system.fetch calling convention.
static voxgig_value* live_fetch(void* ud, voxgig_value* args) {
  Rec* r = (Rec*)ud;
  voxgig_value* urlv = voxgig_getelem(args, v_int(0), voxgig_new_undef());
  voxgig_value* fetchdef = voxgig_getelem(args, v_int(1), voxgig_new_undef());
  const char* url = voxgig_is_string(urlv) ? voxgig_as_string(urlv) : "";
  // A SNAPSHOT, not a share: the exchange rewrites the credential header
  // of the SAME fetchdef in place before it retries, so a shared reference
  // would show the retry's token on the first attempt's record.
  voxgig_list_push(voxgig_as_list(r->calls),
                   cmap(3, "url", v_str(url), "fetchdef", voxgig_clone(fetchdef),
                        "auth", placed(url, getp(fetchdef, "headers"))));

  if (NULL != strstr(url, r->tokenpath)) {
    int n = r->token++;
    char buf[32];
    snprintf(buf, sizeof(buf), "ACCESS0%d", n + 1);
    const char* tok = (n < MAX_CALLS && r->tokens[n]) ? r->tokens[n] : buf;
    int64_t st = 0 == r->tokenstatus ? 200 : r->tokenstatus;
    if (0 < r->tokenfail && r->tokenfail <= n + 1) st = 500;
    if (r->marked) {
      char text[128];
      snprintf(text, sizeof(text), "\xEF\xBB\xBF{\"%s\":\"%s\"}", r->tokenfield, tok);
      return cmap(2, "status", v_num((double)st), "body", v_str(text));
    }
    voxgig_value* body = NULL == r->answer ? v_map() : v_clone(r->answer);
    setp(body, r->tokenfield, v_str(tok));
    if (0 != r->expires) setp(body, "expires_in", v_num((double)r->expires));
    if ('\0' != r->takes[0]) {
      if (!v_str_eq(getp(json_parse(get_str(fetchdef, "body")), "refresh_token"), r->takes)) {
        return respond(401, v_map());
      }
      snprintf(r->takes, sizeof(r->takes), "ROTATED0%d", n + 1);
      setp(body, "refresh_token", v_str(r->takes));
    }
    return respond(st, body);
  }

  int n = r->api++;
  int64_t st = (n < MAX_CALLS && 0 != r->script[n]) ? r->script[n] : 200;
  return respond(st, cmap(2, "ok", v_bool(true), "n", v_num((double)n + 1)));
}

static voxgig_value* call_fetchdef(Rec* r, int i) {
  return getp(voxgig_getelem(r->calls, v_int(i), voxgig_new_undef()), "fetchdef");
}

// The credential call i carried, or NULL when it carried none: a present but
// EMPTY one is not suppression.
static const char* call_auth(Rec* r, int i, bool* present) {
  const char* auth = get_str(voxgig_getelem(r->calls, v_int(i), voxgig_new_undef()), "auth");
  if (present) *present = NULL != auth;
  return auth;
}

// The value prepare_auth places for a token, in the form the DEFAULT client's
// auth gives: under Basic the token is the key half of the encoded pair, and
// a prefix is space-joined. The query and the cookie take the key as it is.
static bool paired_is(const char* header, const char* token, const char* secret) {
  if (NULL == header) return false;
  voxgig_value* auth = 0 != strcmp(cred_in(), "header") ? v_map() :
    getp(at_home(sdk_options(test_sdk(NULL, keyed_or(at_path(v_map()))))), "auth");
  const char* prefix = get_str(auth, "prefix");
  bool basic = 0 == strcmp(cred_in(), "header") && v_str_eq(getp(sc_scheme(), "kind"), "basic");

  char* value = NULL;
  if (basic) {
    size_t n = strlen(token) + 1 + strlen(secret) + 1;
    char* pair = (char*)malloc(n);
    snprintf(pair, n, "%s:%s", token, secret);
    value = clean_base64(pair);
    free(pair);
  } else {
    value = strdup(token);
  }

  bool same;
  if (NULL == prefix || '\0' == prefix[0]) {
    same = 0 == strcmp(header, value);
  } else {
    size_t pl = strlen(prefix);
    same = 0 == strncmp(header, prefix, pl) && ' ' == header[pl] && 0 == strcmp(header + pl + 1, value);
  }
  free(value);
  return same;
}

static bool credential_is(const char* header, const char* token) {
  return paired_is(header, token, "");
}

// ---- a LIVE client ----------------------------------------------------------

// A live-mode client whose system.fetch is the recorder. `secretsopts` is
// the feature's option map (active is forced true unless the map says
// otherwise); `extra` is client options at their ids beside the feature's
// own (the credential's options, auth, ...).
static ProjectNameSDK* live_or(Rec* r, voxgig_value* secretsopts, voxgig_value* extra,
                               PNError** err) {
  voxgig_value* fopts = voxgig_is_map(secretsopts) ? secretsopts : v_map();
  if (v_is_noval(getp(fopts, "active"))) setp(fopts, "active", v_bool(true));
  voxgig_value* opts = cmap(3,
    "base", v_str("http://api.test"),
    "system", cmap(1, "fetch", vfn(live_fetch, r)),
    "feature", cmap(1, "secrets", fopts));
  if (voxgig_is_map(extra)) with_cred(opts, extra);
  return projectname_sdk_new(keyed_or(at_path(opts)), err);
}

static ProjectNameSDK* live(Rec* r, voxgig_value* secretsopts, voxgig_value* extra) {
  return live_or(r, secretsopts, extra, NULL);
}

static voxgig_value* direct_at(ProjectNameSDK* sdk, const char* path) {
  PNError* err = NULL;
  voxgig_value* res = sdk_direct(sdk, cmap(2, "path", v_str(path), "method", v_str("GET")), &err);
  CHECK(NULL == err, "sdk_direct never sets *err for a refused request");
  return res;
}

static voxgig_value* direct(ProjectNameSDK* sdk) {
  return direct_at(sdk, "/thing");
}

static bool res_ok(voxgig_value* res) {
  voxgig_value* okv = getp(res, "ok");
  return voxgig_is_bool(okv) && voxgig_as_bool(okv);
}

static const char* res_err(voxgig_value* res) {
  const char* e = get_str(res, "err");
  return e ? e : "";
}

// ---- providers --------------------------------------------------------------

static voxgig_value* memory(const char* name, const char* key, const char* value) {
  voxgig_value* spec = cmap(2, "kind", v_str("memory"), "values", cmap(1, key, v_str(value)));
  if (name) setp(spec, "name", v_str(name));
  return spec;
}

#define CUSTOM_NAMES 8

// A scripted custom provider: records the names it is asked for, fails the
// first `failfirst` lookups with its own message, then answers `value` for
// the credential alone (a miss when NULL), counting those asks. The chain is
// asked for every record of the set, so a store answering every name would
// stand in for the other records too.
typedef struct {
  int calls;
  int asked;
  char names[CUSTOM_NAMES][128];
  int nnames;
  int failfirst;
  const char* value;
  const char* message;
  const char* want; // the name it holds the credential under; the credential's id when NULL
} Custom;

static voxgig_value* custom_lookup(void* ud, voxgig_value* arg) {
  Custom* c = (Custom*)ud;
  const char* name = voxgig_is_string(arg) ? voxgig_as_string(arg) : "(not a name)";
  c->calls++;
  if (c->nnames < CUSTOM_NAMES) snprintf(c->names[c->nnames++], sizeof(c->names[0]), "%s", name);
  if (c->calls <= c->failfirst) {
    return cmap(1, "__err__", v_str(c->message ? c->message : "vault unreachable"));
  }
  if (0 != strcmp(name, NULL == c->want ? cred_id() : c->want)) return v_undef();
  c->asked++;
  if (NULL == c->value) return v_undef();
  return v_str(c->value);
}

// Whether the store was asked for these names, and only these, in order.
static bool asked_for(Custom* c, const char** names) {
  int n = 0;
  for (; NULL != names[n]; n++) {
    if (n >= c->nnames || 0 != strcmp(c->names[n], names[n])) return false;
  }
  return n == c->nnames;
}

static Custom* custom_new(const char* value, int failfirst) {
  Custom* c = (Custom*)calloc(1, sizeof(Custom));
  c->value = value;
  c->failfirst = failfirst;
  return c;
}

static voxgig_value* custom_spec(Custom* c, const char* name) {
  voxgig_value* spec = cmap(2, "kind", v_str("custom"), "lookup", vfn(custom_lookup, c));
  if (name) setp(spec, "name", v_str(name));
  return spec;
}

static voxgig_value* providers1(voxgig_value* a) { return cmap(1, "providers", clist(1, a)); }

// ---- inactive ---------------------------------------------------------------

static void t_inactive_credential_as_before(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, cmap(1, "active", v_bool(false)), cred("OPTKEY01", "PASS01"));
  CHECK(NULL == sdk_feature_secrets(sdk), "inactive: no secrets feature is installed");
  voxgig_value* res = direct(sdk);
  CHECK(res_ok(res), "inactive: the request succeeds");
  CHECK_INT_EQ(r->api, 1, "inactive: the recorder IS the wire (control)");
  CHECK(paired_is(call_auth(r, 0, NULL), "OPTKEY01", "PASS01"),
        "inactive: the credential option is sent as before");
}

static void t_inactive_no_credential_no_header(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, cmap(1, "active", v_bool(false)), cmap(1, "auth", cmap(1, "active", v_bool(false))));
  direct(sdk);
  bool present = true;
  call_auth(r, 0, &present);
  CHECK_INT_EQ(r->api, 1, "inactive: one call");
  CHECK(!present, "inactive: no credential option means no credential header");
}

// ---- active: the chain ------------------------------------------------------

static void t_credential_wins_over_chain(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(memory("store", cred_env(), "CHAIN01")), cred("OPTKEY01", NULL));
  Feature* f = sdk_feature_secrets(sdk);
  CHECK(NULL != f, "active: the feature is installed");
  CHECK(NULL == feature_secrets_initerr(f), "active: the chain built");
  direct(sdk);
  CHECK_INT_EQ(r->api, 1, "active: one call");
  CHECK(credential_is(call_auth(r, 0, NULL), "OPTKEY01"), "active: the credential option wins over the chain");

  // The seat is a REAL store, not a special case: a directed read finds it.
  sek_sekreto* sek = feature_secrets_sekreto(f);
  char* got = NULL;
  sek_err e = sek_getfrom(sek, "options", cred_id(), &got);
  CHECK(NULL == e, "active: the `options` store can be read directly");
  CHECK_STR_EQ(got, "OPTKEY01", "active: the `options` store holds the option");
}

static void t_omitted_credential_defers(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(memory(NULL, cred_env(), "CHAIN01")), v_map());
  direct(sdk);
  CHECK(credential_is(call_auth(r, 0, NULL), "CHAIN01"), "active: an OMITTED credential defers to the chain");
  // The options map is FROZEN: the feature never writes the credential
  // into it, so the raw paths and the entity path agree by construction.
  voxgig_value* held = NULL;
  char* hpath = path_of(cred_id());
  bool written = option_lookup(sdk_options(sdk), hpath, &held) && voxgig_is_string(held) &&
    '\0' != voxgig_as_string(held)[0];
  free(hpath);
  CHECK(!written, "active: the credential option is never written by the feature");
  CHECK_STR_EQ(feature_secrets_credential(sdk_feature_secrets(sdk)), "CHAIN01",
               "active: the resolved credential is held by the feature");
}

static void t_empty_credential_defers(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(memory(NULL, cred_env(), "CHAIN01")), cred("", NULL));
  direct(sdk);
  CHECK(credential_is(call_auth(r, 0, NULL), "CHAIN01"), "active: an explicitly EMPTY credential also defers");
}

static void t_resolved_key_paired(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(memory(NULL, cred_env(), "CHAIN05")), cred(NULL, "PASS01"));
  direct(sdk);
  CHECK(paired_is(call_auth(r, 0, NULL), "CHAIN05", "PASS01"),
        "active: a resolved key is placed as prepare_auth places it, the secret kept");
}

static void t_auth_off_suppresses(void) {
  // Chain AND explicit credential both set: suppression beats both.
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(memory(NULL, cred_env(), "CHAIN01")),
                             with_cred(cred("OPTKEY01", NULL), cmap(1, "auth", cmap(1, "active", v_bool(false)))));
  voxgig_value* res = direct(sdk);
  CHECK(res_ok(res), "auth off: the request still goes out");
  CHECK_INT_EQ(r->api, 1, "auth off: one call");
  bool present = true;
  call_auth(r, 0, &present);
  CHECK(!present, "auth off: suppresses the credential, chain or no chain");
  // ...and the switch survives option validation.
  char* apath = path_of("auth.active");
  voxgig_value* active = NULL;
  bool off = option_lookup(sdk_options(sdk), apath, &active) && voxgig_is_bool(active) &&
    !voxgig_as_bool(active);
  free(apath);
  CHECK(off, "auth off: auth.active survives as false");
}

static void t_custom_provider_verbatim(void) {
  // Both spellings: a bare FUNC, and the `custom` pseudo-kind map with a
  // store name a directed read can address.
  Rec* r = rec_new();
  Custom* bare = custom_new(NULL, 0);
  Custom* named = custom_new("CUSTOM01", 0);
  ProjectNameSDK* sdk = live(r,
    cmap(1, "providers", clist(2, vfn(custom_lookup, bare), custom_spec(named, "mine"))),
    v_map());
  Feature* f = sdk_feature_secrets(sdk);
  CHECK(NULL == feature_secrets_initerr(f), "custom: both entries joined the chain");
  direct(sdk);
  CHECK(credential_is(call_auth(r, 0, NULL), "CUSTOM01"), "custom: the provider's value reaches the wire");
  const char* ids[7];
  slot_ids(sc_scheme(), ids);
  if (NULL == ids[0]) {
    ids[0] = cred_id();
    ids[1] = NULL;
  }
  CHECK(asked_for(named, ids), "custom: asked for each record of the scheme by its option's id");
  CHECK_INT_EQ(bare->asked, 1, "custom: the bare FUNC was asked first (a miss, so the chain went on)");
  char* got = NULL;
  sek_err e = sek_getfrom(feature_secrets_sekreto(f), "mine", cred_id(), &got);
  CHECK(NULL == e && NULL != got && 0 == strcmp(got, "CUSTOM01"), "custom: addressable by its store name");
}

static void t_miss_everywhere_no_header(void) {
  Rec* r = rec_new();
  Custom* c = custom_new(NULL, 0);
  ProjectNameSDK* sdk = live(r, providers1(custom_spec(c, NULL)), v_map());
  voxgig_value* res = direct(sdk);
  CHECK(res_ok(res), "miss: the op still runs");
  CHECK_INT_EQ(r->api, 1, "miss: one call");
  bool present = true;
  call_auth(r, 0, &present);
  CHECK(!present, "miss: a miss everywhere leaves the header off");
  CHECK_INT_EQ(c->asked, 1, "miss: the chain was asked");
}

// ---- active: fail closed ----------------------------------------------------

static void t_provider_error_fails_direct(void) {
  Rec* r = rec_new();
  Custom* broken = custom_new("NEVER", 99);
  broken->message = "vault unreachable";
  ProjectNameSDK* sdk = live(r, providers1(custom_spec(broken, NULL)), v_map());
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "error: direct() fails");
  CHECK(NULL != strstr(res_err(res), "vault unreachable"), "error: direct() carries the PROVIDER'S OWN message");
  CHECK_INT_EQ(r->api, 0, "error: nothing reached the wire");

  // CONTROL: the same construction with a working provider reaches the
  // same recorder exactly once, carrying the credential.
  Rec* r2 = rec_new();
  ProjectNameSDK* ok = live(r2, providers1(custom_spec(custom_new("CUSTOM01", 0), NULL)), v_map());
  CHECK(res_ok(direct(ok)), "control: the working chain succeeds");
  CHECK_INT_EQ(r2->api, 1, "control: the working chain reached the wire once");
  CHECK(credential_is(call_auth(r2, 0, NULL), "CUSTOM01"), "control: with the credential");
}

static voxgig_value* graphql(ProjectNameSDK* sdk) {
  PNError* err = NULL;
  voxgig_value* res = sdk_graphql(sdk, "{ thing { id } }", v_map(), v_map(), &err);
  CHECK(NULL == err, "sdk_graphql never sets *err for a refused request");
  return res;
}

static void t_provider_error_fails_graphql(void) {
  Rec* r = rec_new();
  Custom* broken = custom_new("NEVER", 99);
  broken->message = "vault unreachable";
  ProjectNameSDK* sdk = live(r, providers1(custom_spec(broken, NULL)), v_map());
  voxgig_value* res = graphql(sdk);
  CHECK(!res_ok(res), "error: graphql() fails");
  CHECK(NULL != strstr(res_err(res), "vault unreachable"), "error: graphql() carries the provider's own message");
  CHECK_INT_EQ(r->api, 0, "error: graphql sent nothing");

  Rec* r2 = rec_new();
  ProjectNameSDK* ok = live(r2, providers1(custom_spec(custom_new("CUSTOM01", 0), NULL)), v_map());
  CHECK(res_ok(graphql(ok)), "control: graphql with a working chain succeeds");
  CHECK_INT_EQ(r2->api, 1, "control: graphql reached the wire once");
  CHECK(credential_is(call_auth(r2, 0, NULL), "CUSTOM01"), "control: graphql carried the credential");
}

// The ENTITY pipeline, through the harness's miniature of it: the wrapper
// wraps the harness recorder, so a refusal here is the refusal every
// generated entity op gets from make_request.
static void t_provider_error_fails_entity_op(void) {
  voxgig_value* calls = NULL;
  Fetcher* server = fh_recorder(NULL, NULL, &calls);
  Custom* broken = custom_new("NEVER", 99);
  broken->message = "vault unreachable";
  FhFeat feats[1] = {{feature_secrets_new(), providers1(custom_spec(broken, NULL))}};
  FhHarness h = fh_make_opts(keyed_or(v_map()), server, feats, 1);
  FhOpSpec o;
  memset(&o, 0, sizeof(o));
  FhOpResult res = fh_op(&h, o);
  CHECK(!res.ok, "entity: the op fails");
  CHECK(NULL != res.err && NULL != res.err->msg && NULL != strstr(res.err->msg, "vault unreachable"),
        "entity: the op carries the provider's own message");
  CHECK_INT_EQ(rec_count(calls), 0, "entity: nothing reached the transport");

  voxgig_value* calls2 = NULL;
  Fetcher* server2 = fh_recorder(NULL, NULL, &calls2);
  FhFeat feats2[1] = {{feature_secrets_new(), providers1(custom_spec(custom_new("CUSTOM01", 0), NULL))}};
  FhHarness h2 = fh_make_opts(keyed_or(v_map()), server2, feats2, 1);
  FhOpResult res2 = fh_op(&h2, o);
  CHECK(res2.ok, "control: the entity op with a working chain succeeds");
  CHECK_INT_EQ(rec_count(calls2), 1, "control: the entity op reached the transport once");
  CHECK(credential_is(placed_str(rec_url(calls2, 0), rec_headers(calls2, 0)), "CUSTOM01"),
        "control: the entity op carried the credential");
}

static void t_recovers_after_transient_failure(void) {
  Rec* r = rec_new();
  Custom* flaky = custom_new("CUSTOM01", 1);
  ProjectNameSDK* sdk = live(r, providers1(custom_spec(flaky, NULL)), v_map());
  voxgig_value* first = direct(sdk);
  CHECK(!res_ok(first), "recover: the first request is refused");
  CHECK_INT_EQ(r->api, 0, "recover: nothing sent on the failure");
  voxgig_value* second = direct(sdk);
  CHECK(res_ok(second), "recover: a failed resolution is never cached - the next op asks again");
  CHECK_INT_EQ(r->api, 1, "recover: the second request went out");
  CHECK(credential_is(call_auth(r, 0, NULL), "CUSTOM01"), "recover: with the credential");
}

static void t_cache_false_asks_every_time(void) {
  Rec* r = rec_new();
  Custom* c = custom_new("CUSTOM01", 0);
  voxgig_value* fopts = providers1(custom_spec(c, NULL));
  setp(fopts, "cache", v_bool(false));
  ProjectNameSDK* sdk = live(r, fopts, v_map());
  direct(sdk);
  direct(sdk);
  CHECK_INT_EQ(c->asked, 2, "cache false: the chain is asked on every request");

  Rec* r2 = rec_new();
  Custom* c2 = custom_new("CUSTOM01", 0);
  ProjectNameSDK* cached = live(r2, providers1(custom_spec(c2, NULL)), v_map());
  direct(cached);
  direct_at(cached, "/next");
  CHECK_INT_EQ(c2->asked, 1, "cache true (default): the chain is asked once");
  CHECK_INT_EQ(r2->api, 2, "cache true: both requests went out");
}

static void t_cache_false_miss_retracts(void) {
  Rec* r = rec_new();
  Custom* c = custom_new("CUSTOM01", 0);
  voxgig_value* fopts = providers1(custom_spec(c, NULL));
  setp(fopts, "cache", v_bool(false));
  ProjectNameSDK* sdk = live(r, fopts, v_map());
  direct(sdk);
  CHECK(credential_is(call_auth(r, 0, NULL), "CUSTOM01"), "retract: the first request carries the hit");
  c->value = NULL; // the store no longer holds it
  direct(sdk);
  bool present = true;
  call_auth(r, 1, &present);
  CHECK(!present, "retract: an uncached miss after a hit takes the credential off the wire");
  CHECK_STR_EQ(feature_secrets_credential(sdk_feature_secrets(sdk)), "", "retract: the held credential is cleared");
}

static void t_secret_name_configurable(void) {
  Rec* r = rec_new();
  Custom* c = custom_new("TOKEN01", 0);
  c->want = "api.token";
  voxgig_value* fopts = providers1(custom_spec(c, NULL));
  setp(fopts, "name", v_str("api.token"));
  ProjectNameSDK* sdk = live(r, fopts, v_map());
  direct(sdk);
  CHECK_STR_EQ(0 < c->nnames ? c->names[0] : NULL, "api.token",
               "name: the configured secret name is what the chain is asked for");
  CHECK(credential_is(call_auth(r, 0, NULL), "TOKEN01"), "name: and its value is the credential");
}

static void t_sekreto_is_live(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r,
    providers1(cmap(2, "kind", v_str("memory"),
      "values", cmap(2, cred_env(), v_str("CHAIN01"), "OTHER_SECRET", v_str("sesame-open")))),
    v_map());
  sek_sekreto* sek = feature_secrets_sekreto(sdk_feature_secrets(sdk));
  CHECK(NULL != sek, "live: the sekreto instance is exposed");
  char* got = NULL;
  sek_err e = sek_get(sek, "other.secret", &got);
  CHECK(NULL == e && NULL != got && 0 == strcmp(got, "sesame-open"), "live: arbitrary secrets resolve");
  char* red = sek_redact_text(sek, "the value sesame-open was logged");
  CHECK_STR_EQ(red, "the value [redacted] was logged", "live: redaction knows every resolved value");
}

static void t_unknown_kind_refused(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(cmap(1, "kind", v_str("nosuchkind"))), v_map());
  Feature* f = sdk_feature_secrets(sdk);
  const char* ie = feature_secrets_initerr(f);
  CHECK(NULL != ie && NULL != strstr(ie, "unknown provider kind: nosuchkind"),
        "init: an unknown kind is refused with sekreto's own message");
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "init: the request is refused");
  CHECK(NULL != strstr(res_err(res), "unknown provider kind"), "init: the refusal carries sekreto's message");
  CHECK_INT_EQ(r->api, 0, "init: nothing reached the wire");
  CHECK(res_ok(graphql(sdk)) == false && r->api == 0, "init: graphql is refused too");

  Rec* r2 = rec_new();
  ProjectNameSDK* ok = live(r2, providers1(memory(NULL, cred_env(), "CHAIN01")), v_map());
  CHECK(res_ok(direct(ok)) && 1 == r2->api, "control: a known kind reaches the wire once");
}

static void t_malformed_entry_never_dropped(void) {
  // A bare kind name where a spec map was meant, AFTER a working store: the
  // chain must not be quietly shortened to the working store.
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r,
    cmap(1, "providers", clist(2, memory(NULL, cred_env(), "CHAIN01"), v_str("hashicorp"))),
    v_map());
  const char* ie = feature_secrets_initerr(sdk_feature_secrets(sdk));
  CHECK(NULL != ie && NULL != strstr(ie, "not a provider or a provider spec"),
        "malformed: a bare string entry is refused, not dropped");
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res) && NULL != strstr(res_err(res), "not a provider or a provider spec"),
        "malformed: the request is refused with the message");
  CHECK_INT_EQ(r->api, 0, "malformed: nothing sent");

  // A number, and a `custom` map with no callable.
  Rec* r2 = rec_new();
  ProjectNameSDK* num = live(r2, providers1(v_num(42)), v_map());
  CHECK(!res_ok(direct(num)) && 0 == r2->api, "malformed: a numeric entry is refused");
  Rec* r3 = rec_new();
  ProjectNameSDK* nolookup = live(r3, providers1(cmap(1, "kind", v_str("custom"))), v_map());
  CHECK(!res_ok(direct(nolookup)) && 0 == r3->api, "malformed: a custom entry without a lookup is refused");

  Rec* r4 = rec_new();
  ProjectNameSDK* ok = live(r4, providers1(memory(NULL, cred_env(), "CHAIN01")), v_map());
  CHECK(res_ok(direct(ok)) && 1 == r4->api, "control: the well-formed store alone reaches the wire once");
}

static void t_selected_kinds_in_vocabulary(void) {
  // The definitions the model selected are what the chain can build. This
  // file cannot know which groups a project chose, so it checks the
  // contract from both sides: every selected definition is in the live
  // catalog, and a kind NOT selected is refused by name (see the unknown
  // kind case). With no group selected the list is empty and only the
  // four built-ins remain.
  size_t n = 0;
  void** defs = feature_plugins("secrets", &n);
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(memory(NULL, cred_env(), "CHAIN01")), v_map());
  Catalog* cat = sek_catalog(feature_secrets_sekreto(sdk_feature_secrets(sdk)));
  CHECK(catalog_has(cat, "memory") && catalog_has(cat, "env"), "vocabulary: the built-ins are always there");
  for (size_t i = 0; i < n; i++) {
    Definition* d = (Definition*)defs[i];
    CHECK(NULL != d && NULL != d->name, "vocabulary: a selected definition is a real one");
    CHECK(catalog_has(cat, d->name), "vocabulary: a selected kind is in the live catalog");
  }
  printf("secrets: %zu plugin definition(s) selected by the model\n", n);
  CHECK(0 == n || NULL != defs, "vocabulary: a non-empty count comes with a list");
}

static void t_raw_paths_get_chain_credential(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, providers1(memory(NULL, cred_env(), "CHAIN01")), v_map());
  CHECK(res_ok(direct(sdk)), "raw: direct succeeds");
  CHECK(res_ok(graphql(sdk)), "raw: graphql succeeds");
  CHECK_INT_EQ(r->api, 2, "raw: both raw paths reached the wire");
  CHECK(credential_is(call_auth(r, 0, NULL), "CHAIN01"), "raw: direct carries the chain credential");
  CHECK(credential_is(call_auth(r, 1, NULL), "CHAIN01"), "raw: graphql carries the chain credential");
}

// ---- the exchange -----------------------------------------------------------

static voxgig_value* exchange_opts(voxgig_value* providers, voxgig_value* xextra) {
  voxgig_value* x = cmap(1, "active", v_bool(true));
  if (voxgig_is_map(xextra)) {
    voxgig_map* m = voxgig_as_map(xextra);
    for (size_t i = 0; i < m->len; i++) setp(x, m->entries[i].key, m->entries[i].value);
  }
  return cmap(2, "providers", providers, "exchange", x);
}

static voxgig_value* refresh_store(void) { return clist(1, memory(NULL, cred_env(), "REFRESH01")); }

static const char* call_body(Rec* r, int i) {
  const char* b = get_str(call_fetchdef(r, i), "body");
  return b ? b : "";
}

static void t_exchange_refreshes_and_carries(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  CHECK(res_ok(direct(sdk)), "exchange: the request succeeds");
  CHECK_INT_EQ(r->token, 1, "exchange: one token refresh");
  CHECK_INT_EQ(r->api, 1, "exchange: one API call");
  CHECK(NULL != strstr(call_body(r, 0), "\"refresh_token\":\"REFRESH01\""), "exchange: the refresh carries the refresh token, marshalled");
  CHECK(credential_is(call_auth(r, 1, NULL), "ACCESS01"), "exchange: the request carries the refreshed access token");
  CHECK(NULL != strstr(get_str(call_fetchdef(r, 0), "method"), "POST"), "exchange: the refresh is a POST");
  CHECK_STR_EQ(get_str(call_fetchdef(r, 0), "redirect"), "manual", "exchange: the refresh follows no redirect");
  CHECK_INT_EQ(to_int(getp(call_fetchdef(r, 0), "timeout")), 30000, "exchange: the refresh is bound, in milliseconds");
}

static void t_exchange_reads_a_text_past_a_byte_order_mark(void) {
  Rec* r = rec_new();
  r->marked = true;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  CHECK(res_ok(direct(sdk)), "exchange marked: the request succeeds");
  CHECK_INT_EQ(r->token, 1, "exchange marked: one token refresh");
  CHECK(credential_is(call_auth(r, 1, NULL), "ACCESS01"), "exchange marked: the request carries the token");
}

static void t_exchange_explicit_refresh_wins(void) {
  Rec* r = rec_new();
  // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), cmap(1, "url", v_str("http://api.test/auth/token"))),
                             cmap(1, "refresh", v_str("REFRESH-OPT")));
  direct(sdk);
  CHECK(NULL != strstr(call_body(r, 0), "REFRESH-OPT"), "exchange: the refresh option seats first and wins over the chain");
}

static void t_exchange_one_refresh_many_requests(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  direct(sdk); direct_at(sdk, "/next"); direct_at(sdk, "/last");
  CHECK_INT_EQ(r->token, 1, "exchange: one refresh serves many requests");
  CHECK_INT_EQ(r->api, 3, "exchange: all three went out");
}

static void t_exchange_401_refreshes_and_retries(void) {
  Rec* r = rec_new();
  r->script[0] = 401;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  voxgig_value* res = direct(sdk);
  CHECK(res_ok(res), "401: the retried request succeeds");
  CHECK_INT_EQ(r->api, 2, "401: the SAME request was tried again once");
  CHECK_INT_EQ(r->token, 2, "401: a second token was refreshed");
  // calls: 0 token, 1 api(401), 2 token, 3 api(200)
  CHECK(credential_is(call_auth(r, 1, NULL), "ACCESS01"), "401: the first attempt carried the first token");
  CHECK(credential_is(call_auth(r, 3, NULL), "ACCESS02"), "401: the retry carried the fresh token, rebuilt from auth.prefix");
}

typedef struct {
  Rec* rec;
  char bodies[64];
} StreamRec;

static voxgig_value* stream_read(void* ud, voxgig_value* arg) {
  (void)arg;
  bool given = *(bool*)ud;
  *(bool*)ud = true;
  return given ? voxgig_new_undef() : v_str("FILE");
}

static voxgig_value* stream_open(void* ud, voxgig_value* arg) {
  (void)ud; (void)arg;
  return vfn(stream_read, calloc(1, sizeof(bool)));
}

static voxgig_value* stream_fetch(void* ud, voxgig_value* args) {
  StreamRec* s = (StreamRec*)ud;
  const char* url = voxgig_as_string(voxgig_getelem(args, v_int(0), voxgig_new_undef()));
  voxgig_value* body = getp(voxgig_getelem(args, v_int(1), voxgig_new_undef()), "body");
  if (NULL == strstr(url, s->rec->tokenpath)) {
    size_t at = strlen(s->bodies);
    snprintf(s->bodies + at, sizeof(s->bodies) - at, "%s%s", 0 == at ? "" : ",", v_is_noval(body) ? "none" : "");
    while (voxgig_is_func(body)) {
      voxgig_value* piece = call_vfn(body, voxgig_new_undef());
      if (!voxgig_is_string(piece)) break;
      at = strlen(s->bodies);
      snprintf(s->bodies + at, sizeof(s->bodies) - at, "%s", voxgig_as_string(piece));
    }
  }
  return live_fetch(s->rec, args);
}

// A PUT with the body and reopen given, refused once: what it came to.
static const char* sent_again(StreamRec* s, ProjectNameSDK** sdk, voxgig_value* body, voxgig_value* reopen,
                              PNError** err) {
  static char came[128];
  s->rec = rec_new();
  s->bodies[0] = '\0';
  s->rec->script[0] = 401;
  *sdk = live(s->rec, exchange_opts(refresh_store(), v_undef()),
    cmap(1, "system", cmap(1, "fetch", vfn(stream_fetch, s))));
  Utility* utility = sdk_get_utility(*sdk);
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "direct";
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(*sdk));
  *err = NULL;
  voxgig_value* prepared = sdk_prepare(*sdk, cmap(1, "path", v_str("/thing")), err);
  voxgig_value* fetchdef = cmap(3, "url", getp(prepared, "url"), "headers", getp(prepared, "headers"),
    "method", v_str("PUT"));
  if (!v_is_noval(body)) setp(fetchdef, "body", body);
  if (!v_is_noval(reopen)) setp(fetchdef, "reopen", reopen);
  voxgig_value* res = NULL == *err ? utility_fetch(utility, ctx, get_str(fetchdef, "url"), fetchdef, err) : v_undef();
  char status[32];
  snprintf(status, sizeof(status), "%lld", (long long)to_int(getp(res, "status")));
  snprintf(came, sizeof(came), "%s %s %d", NULL == *err ? status : (*err)->code, s->bodies, s->rec->token);
  return came;
}

// A body that is read once goes out again only from a fresh copy; the calls
// after it carry the renewed token either way.
static void t_exchange_refused_stream(void) {
  StreamRec s;
  ProjectNameSDK* sdk = NULL;
  PNError* err = NULL;
  const char* came = sent_again(&s, &sdk, stream_open(NULL, NULL), vfn(stream_open, NULL), &err);
  CHECK_STR_EQ(came, "200 FILE,FILE 2", "refused stream: sent again from a fresh copy");
  CHECK(credential_is(call_auth(s.rec, 3, NULL), "ACCESS02"), "refused stream: with the new token");

  came = sent_again(&s, &sdk, stream_open(NULL, NULL), v_undef(), &err);
  CHECK_STR_EQ(came, "binary_source_spent FILE 2", "refused stream: not sent again without one");
  CHECK(NULL != err && NULL != strstr(err->msg, "(status 401)"), "refused stream: its cause");
  direct(sdk);
  CHECK_INT_EQ(s.rec->token, 2, "refused stream: the next call refreshes no token");
  CHECK(credential_is(call_auth(s.rec, 3, NULL), "ACCESS02"), "refused stream: the next call carries it");

  came = sent_again(&s, &sdk, v_undef(), v_undef(), &err);
  CHECK_STR_EQ(came, "200 none,none 2", "refused stream: a request without a body");
}

// Whichever scheme the client chose, the re-placed token is what
// prepare_auth places with it as the credential.
static void t_exchange_retry_as_prepare_auth(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_schemes();
  const char* primary = NULL == all || 0 == all->len ? "header" : ct_placed(all->items[0]);
  const char* ours = get_str(sc_scheme(), "name");
  voxgig_value* auths = clist(1, v_map());
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    const char* name = get_str(all->items[i], "name");
    if (NULL != name && '\0' != name[0] && (NULL == ours || 0 != strcmp(name, ours)) &&
        ct_kinded(all->items[i], PLACING) && 0 == strcmp(ct_placed(all->items[i]), primary)) {
      voxgig_list_push(voxgig_as_list(auths), cmap(1, "scheme", v_str(name)));
    }
  }
  int count = (int)voxgig_list_len(voxgig_as_list(auths));
  for (int a = 0; a < count; a++) {
    voxgig_value* auth = voxgig_getelem(auths, v_int(a), voxgig_new_undef());
    const char* named = get_str(auth, "scheme");
    voxgig_value* chosen = sc_scheme();
    for (size_t i = 0; NULL != named && NULL != all && i < all->len; i++) {
      if (v_str_eq(getp(all->items[i], "name"), named)) chosen = all->items[i];
    }
    Rec* r = rec_new();
    r->script[0] = 401;
    // Named, as ts does: unnamed, the chain is asked under the chosen scheme's own id.
    voxgig_value* fopts = exchange_opts(clist(1, memory(NULL, "REFRESH_TOKEN", "REFRESH01")), v_undef());
    setp(fopts, "name", v_str("refresh_token"));
    ProjectNameSDK* sdk = live(r, fopts,
      with_cred(credential(NULL, "PASS01", chosen), cmap(1, "auth", v_clone(auth))));
    direct(sdk);
    PNError* pe = NULL;
    voxgig_value* fetchdef = sdk_prepare(
      test_sdk(NULL, keyed_or(at_path(with_cred(credential("ACCESS02", "PASS01", chosen),
        cmap(1, "auth", v_clone(auth)))))),
      cmap(1, "path", v_str("/")), &pe);
    char why[160];
    snprintf(why, sizeof(why), "auth {%s%s}: the re-placed token differs from prepare_auth's",
             NULL == named ? "" : "scheme: ", NULL == named ? "" : named);
    CHECK_INT_EQ(r->api, 2, "re-placed: the request was tried again once");
    const char* got = call_auth(r, 3, NULL);
    const char* want = NULL == pe ? placed_str(get_str(fetchdef, "url"), getp(fetchdef, "headers")) : NULL;
    // Both absent, as ts compares them, where the chosen scheme places under another name.
    if (NULL != got || NULL != want) CHECK_STR_EQ(got, want, why);
  }
  if (fails == CT_FAILS) {
    printf("secrets: re-placed %d refreshed token(s) in the %s as prepareAuth places one\n",
           count, cred_in());
  }
}

static void t_exchange_retry_paired(void) {
  Rec* r = rec_new();
  r->script[0] = 401;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), cred(NULL, "PASS01"));
  direct(sdk);
  CHECK_INT_EQ(r->api, 2, "paired 401: the request was tried again once");
  // calls: 0 token, 1 api(401), 2 token, 3 api(200)
  CHECK(paired_is(call_auth(r, 1, NULL), "ACCESS01", "PASS01"), "paired 401: the first attempt kept the secret");
  CHECK(paired_is(call_auth(r, 3, NULL), "ACCESS02", "PASS01"),
        "paired 401: a token refreshed on a refusal is placed as prepare_auth places it");
}

// The refresh grant renews a token past its expires_in before it is sent, as
// the client grant does, and keeps one still in its life.
static void t_exchange_renews_on_expiry(void) {
  Rec* r = rec_new();
  r->expires = 3600;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  direct(sdk);
  direct(sdk);
  CHECK_INT_EQ(r->token, 1, "expiry: a token still in its life is not refreshed");

  r = rec_new();
  r->expires = 1;
  sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  direct(sdk);
  int before = r->token;
  sleep_ms(1100);
  direct(sdk);
  int renewed = r->token - before;
  CHECK(0 < renewed, "expiry: an expired token went out instead of a new one");
  for (int i = 0; i < r->api + r->token; i++) {
    const char* url = get_str(voxgig_getelem(r->calls, v_int(i), voxgig_new_undef()), "url");
    if (NULL == url || NULL == strstr(url, r->tokenpath)) continue;
    CHECK(NULL != strstr(call_body(r, i), "\"refresh_token\":\"REFRESH01\""),
          "expiry: the renewal sends the refresh token");
  }
  CHECK_INT_EQ(r->api, 2, "expiry: the renewal waited for no refusal");
  char want[32];
  snprintf(want, sizeof(want), "ACCESS0%d", r->token);
  CHECK(credential_is(call_auth(r, r->api + r->token - 1, NULL), want),
        "expiry: the renewed token is sent");
  printf("secrets: refresh grant renewed %d token(s) on expiry\n", renewed);
}

// 1 where call i sent this value alone, in this field; else 0, saying what it sent.
static int call_sent(Rec* r, int i, const char* field, const char* value) {
  char want[64];
  snprintf(want, sizeof(want), "{\"%s\":\"%s\"}", field, value);
  CHECK_STR_EQ(call_body(r, i), want, "rotated: the token a refresh sends");
  return 0 == strcmp(call_body(r, i), want);
}

// A new refresh token an answer gives is the one sent next, until the store
// changes its own.
static void t_exchange_new_refresh_token_sent_next(void) {
  int next[2] = { 0, 0 };
  int changed = 0;
  int kept = 0;
  for (int cache = 1; 0 <= cache; cache--) {
    // The endpoint takes each refresh token once, and answers with the next.
    Rec* r = rec_new();
    snprintf(r->takes, sizeof(r->takes), "REFRESH01");
    r->script[0] = r->script[2] = r->script[4] = 401;
    Custom* store = custom_new("REFRESH01", 0);
    voxgig_value* fopts = exchange_opts(clist(1, custom_spec(store, NULL)), v_undef());
    setp(fopts, "cache", v_bool(1 == cache));
    ProjectNameSDK* sdk = live(r, fopts, v_map());
    CHECK(res_ok(direct_at(sdk, "/one")), "rotated: the first request is answered");
    CHECK(res_ok(direct_at(sdk, "/two")), "rotated: the second request is answered");
    // calls: 0 token, 1 api(401), 2 token, 3 api(200), 4 api(401), 5 token, 6 api(200)
    call_sent(r, 0, "refresh_token", "REFRESH01");
    next[cache] += call_sent(r, 2, "refresh_token", "ROTATED01");
    next[cache] += call_sent(r, 5, "refresh_token", "ROTATED02");
    char* said = clean_str(sdk->rootctx, "sent ROTATED01, then ROTATED02");
    CHECK(NULL == strstr(said, "ROTATED0"), "rotated: the clean registry holds each new refresh token");
    free(said);

    if (0 == cache) {
      store->value = "REFRESH02";
      snprintf(r->takes, sizeof(r->takes), "REFRESH02");
      CHECK(res_ok(direct_at(sdk, "/three")), "rotated: a changed store is answered");
      // calls: 7 api(401), 8 token, 9 api(200)
      changed += call_sent(r, 8, "refresh_token", "REFRESH02");
    }
  }

  // What each kind of request sends next, by what the answer holds.
  const struct { const char* request; voxgig_value* answer; const char* next; } kinds[] = {
    { "refresh", cmap(1, "refresh", v_str("NEXT01")), "NEXT01" },
    { "refreshToken", cmap(2, "refreshToken", v_str("NEXT01"), "refresh_token", v_str("OTHER01")), "NEXT01" },
    { "refreshToken", cmap(1, "refresh_token", v_str("NEXT01")), "NEXT01" },
    { "refresh_token", cmap(1, "refresh_token", v_str("")), "REFRESH01" },
    { "api_key", cmap(2, "api_key", v_str("OTHER01"), "refresh_token", v_str("OTHER01")), "REFRESH01" },
  };
  for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); i++) {
    Rec* r = rec_new();
    r->script[0] = 401;
    r->answer = kinds[i].answer;
    direct(live(r, exchange_opts(refresh_store(), cmap(1, "request", v_str(kinds[i].request))), v_map()));
    // calls: 0 token, 1 api(401), 2 token, 3 api(200)
    call_sent(r, 0, kinds[i].request, "REFRESH01");
    int right = call_sent(r, 2, kinds[i].request, kinds[i].next);
    if (0 == strcmp(kinds[i].next, "REFRESH01")) kept += right;
  }

  printf("secrets: rotated refresh tokens: sent next %d of 2, with cache off %d of 2, a changed store's %d of 1, "
         "another kind's kept %d of 2\n", next[1], next[0], changed, kept);
}

// exchange.url is the token endpoint and path is not read, and a client cannot
// be built with a url that is not absolute http(s).
static void t_exchange_url(void) {
  const char* url = "https://auth.example.com/auth/token";
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(),
    cmap(2, "url", v_str(url), "path", v_str("not/here"))), v_map());
  direct(sdk);
  CHECK_INT_EQ(r->token, 1, "url: one token was refreshed");
  CHECK_INT_EQ(r->api, 1, "url: one API call");
  // calls: 0 token, 1 api
  CHECK_STR_EQ(get_str(voxgig_getelem(r->calls, v_int(0), voxgig_new_undef()), "url"), url,
               "url: the refresh went to exchange.url");
  const char* apiurl = get_str(voxgig_getelem(r->calls, v_int(1), voxgig_new_undef()), "url");
  CHECK(NULL != apiurl && 0 == strncmp(apiurl, "http://api.test/", 16), "url: the API stays on the base");
  CHECK(credential_is(call_auth(r, 1, NULL), "ACCESS01"), "url: the token refreshed there is sent");

  const char* bad[] = { "auth/token", "/auth/token", "ftp://auth.example.com/token", "https://",
                        "auth.example.com/token", "http://?x" };
  int refused = 0;
  for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
    PNError* err = NULL;
    ProjectNameSDK* built = live_or(rec_new(),
      exchange_opts(refresh_store(), cmap(1, "url", v_str(bad[i]))), v_map(), &err);
    const char* msg = (NULL != err && NULL != err->msg) ? err->msg : "";
    char want[64];
    snprintf(want, sizeof(want), "url:%s", bad[i]);
    bool ok = NULL == built && NULL != strstr(msg, "feature.secrets") && NULL != strstr(msg, want);
    if (!ok) fprintf(stderr, "exchange.url %s was not refused at construction: %s\n", bad[i], msg);
    CHECK(ok, "url: construction refuses a url that is not absolute http(s)");
    refused++;
  }
  printf("secrets: exchange.url refreshed %d token(s) at its endpoint, and construction refused %d url(s)\n",
         r->token, refused);
}

static void t_exchange_retry_once_not_loop(void) {
  Rec* r = rec_new();
  r->script[0] = 401;
  r->script[1] = 401;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "retry budget: a second 401 on a fresh token is a real failure");
  CHECK_INT_EQ(to_int(getp(res, "status")), 401, "retry budget: the API's own status is answered");
  CHECK_INT_EQ(r->api, 2, "retry budget: two attempts, not a spin");
  CHECK_INT_EQ(r->token, 2, "retry budget: two refreshes, not a spin");
}

static void t_exchange_other_status_not_expiry(void) {
  Rec* r = rec_new();
  r->script[0] = 403;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), v_map());
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "403: not ok");
  CHECK_INT_EQ(r->api, 1, "403: a status outside exchange.statuses is not an expiry - no retry");
  CHECK_INT_EQ(r->token, 1, "403: no second refresh");
}

static void t_exchange_statuses_configurable(void) {
  Rec* r = rec_new();
  r->script[0] = 419;
  ProjectNameSDK* sdk = live(r,
    exchange_opts(refresh_store(), cmap(1, "statuses", clist(1, v_num(419)))), v_map());
  CHECK(res_ok(direct(sdk)), "statuses: a configured status is an expiry");
  CHECK_INT_EQ(r->api, 2, "statuses: retried once");
  CHECK_INT_EQ(r->token, 2, "statuses: refreshed once");
}

static void t_exchange_fields_configurable(void) {
  Rec* r = rec_new();
  r->tokenpath = "/oauth/exchange";
  r->tokenfield = "token";
  ProjectNameSDK* sdk = live(r,
    exchange_opts(refresh_store(), cmap(3,
      "path", v_str("/oauth/exchange"), "request", v_str("grant"), "response", v_str("token"))),
    v_map());
  CHECK(res_ok(direct(sdk)), "fields: the configured endpoint and fields work");
  CHECK(NULL != strstr(get_str(voxgig_getelem(r->calls, v_int(0), voxgig_new_undef()), "url"), "http://api.test/oauth/exchange"),
        "fields: the token endpoint is relative to base");
  CHECK(NULL != strstr(call_body(r, 0), "\"grant\":\"REFRESH01\""), "fields: the request field name is configurable");
  CHECK(credential_is(call_auth(r, 1, NULL), "ACCESS01"), "fields: the response field name is configurable");
}

static void t_exchange_explicit_credential_spent_first(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), cred("HELD01", NULL));
  CHECK(res_ok(direct(sdk)), "held: the request succeeds");
  CHECK_INT_EQ(r->token, 0, "held: an explicit credential is used before anything is refreshed");
  CHECK(credential_is(call_auth(r, 0, NULL), "HELD01"), "held: the held access token went out");
}

static void t_exchange_expired_credential_falls_through(void) {
  Rec* r = rec_new();
  r->script[0] = 401;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), cred("STALE01", NULL));
  CHECK(res_ok(direct(sdk)), "expired: the retry succeeds");
  CHECK_INT_EQ(r->token, 1, "expired: a stale held token falls through to ONE refresh");
  CHECK(credential_is(call_auth(r, 0, NULL), "STALE01"), "expired: the stale token was spent first");
  CHECK(credential_is(call_auth(r, 2, NULL), "ACCESS01"), "expired: the retry carried the refreshed token");
}

static void t_exchange_no_refresh_is_error(void) {
  Rec* r = rec_new();
  Custom* miss = custom_new(NULL, 0);
  ProjectNameSDK* sdk = live(r, exchange_opts(clist(1, custom_spec(miss, NULL)), v_undef()), v_map());
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "no refresh: the request fails");
  CHECK(NULL != strstr(res_err(res), "no refresh token"), "no refresh: with the feature's own message");
  CHECK_INT_EQ(r->api, 0, "no refresh: never an unauthenticated call");
  CHECK_INT_EQ(r->token, 0, "no refresh: nothing refreshed");

  Rec* r2 = rec_new();
  ProjectNameSDK* ok = live(r2, exchange_opts(refresh_store(), v_undef()), v_map());
  CHECK(res_ok(direct(ok)) && 1 == r2->api && 1 == r2->token, "control: a refresh token refreshes and sends once each");
}

static void t_exchange_failing_endpoint_surfaces_refusal(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), cred("STALE01", NULL));
  r->script[0] = 401;
  r->tokenstatus = 500;
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "endpoint down: the request fails");
  CHECK_INT_EQ(to_int(getp(res, "status")), 401, "endpoint down: the API's refusal is answered, not the exchange error");
  CHECK_INT_EQ(r->token, 1, "endpoint down: one attempted refresh, no spin");
  CHECK_INT_EQ(r->api, 1, "endpoint down: no retry without a token");
}

static void t_exchange_auth_off_suppresses(void) {
  Rec* r = rec_new();
  r->script[0] = 401;
  ProjectNameSDK* sdk = live(r, exchange_opts(refresh_store(), v_undef()), cmap(1, "auth", cmap(1, "active", v_bool(false))));
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "auth off + exchange: the refusal stands");
  CHECK_INT_EQ(r->api, 1, "auth off + exchange: a refusal of a deliberately unauthenticated request is not retried");
  CHECK_INT_EQ(r->token, 0, "auth off + exchange: no token is refreshed");
  bool present = true;
  call_auth(r, r->token, &present); // the first API call follows any refresh
  CHECK(!present, "auth off + exchange: no credential on the wire, refusal or not");
}

static void t_exchange_off_leaves_feature_as_before(void) {
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r,
    cmap(2, "providers", clist(1, memory(NULL, cred_env(), "CHAIN01")), "exchange", cmap(1, "active", v_bool(false))),
    v_map());
  CHECK(res_ok(direct(sdk)), "exchange off: succeeds");
  CHECK_INT_EQ(r->token, 0, "exchange off: nothing refreshed");
  CHECK(credential_is(call_auth(r, 0, NULL), "CHAIN01"), "exchange off: the chain credential goes out as is");
}

static void t_exchange_test_mode_refreshes_nothing(void) {
  // A TEST-mode client (fh_make builds one) with the exchange on: the
  // feature answers a deterministic fake token and no token endpoint is
  // ever reached. The harness recorder is the whole transport, so a
  // refresh would be visible as a call it never gets.
  voxgig_value* calls = NULL;
  Fetcher* server = fh_recorder(NULL, NULL, &calls);
  FhFeat feats[1] = {{feature_secrets_new(), exchange_opts(refresh_store(), v_undef())}};
  FhHarness h = fh_make_opts(keyed_or(v_map()), server, feats, 1);
  FhOpSpec o;
  memset(&o, 0, sizeof(o));
  FhOpResult res = fh_op(&h, o);
  CHECK(res.ok, "test mode: the op succeeds");
  CHECK_INT_EQ(rec_count(calls), 1, "test mode: one call, and it is the API call");
  CHECK(credential_is(placed_str(rec_url(calls, 0), rec_headers(calls, 0)), "test-access_token"),
        "test mode: refreshes nothing and carries the deterministic fake token");
  CHECK_INT_EQ(fh_track_int(feats[0].f, "refreshes"), 1, "test mode: counted as a (fake) refresh");
}

// The bundled transport hands the feature a Location already resolved, so
// only a supplied system.fetch reaches the feature's own resolver with it raw.
typedef struct {
  voxgig_value* calls;
  const char* exchange;
  const char* next;
} QueryFetch;

static voxgig_value* query_fetch(void* ud, voxgig_value* args) {
  QueryFetch* q = (QueryFetch*)ud;
  voxgig_value* urlv = voxgig_getelem(args, v_int(0), voxgig_new_undef());
  voxgig_value* fetchdef = voxgig_getelem(args, v_int(1), voxgig_new_undef());
  const char* url = voxgig_is_string(urlv) ? voxgig_as_string(urlv) : "";
  voxgig_list_push(voxgig_as_list(q->calls),
                   cmap(2, "url", v_str(url), "fetchdef", voxgig_clone(fetchdef)));
  if (0 == strcmp(url, q->exchange)) {
    voxgig_value* moved = respond(307, v_map());
    setp(moved, "headers", cmap(1, "location", v_str("?step=2")));
    return moved;
  }
  if (0 == strcmp(url, q->next)) return respond(200, cmap(1, "access_token", v_str("MOVED01")));
  return respond(200, cmap(1, "ok", v_bool(true)));
}

static void t_exchange_redirect_query_supplied(void) {
  QueryFetch q = { v_list(), "http://api.test/auth/token", "http://api.test/auth/token?step=2" };
  // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
  voxgig_value* exchange = cmap(3, "active", v_bool(true), "redirect", v_str("same-origin"),
                                "url", v_str(q.exchange));
  ProjectNameSDK* sdk = projectname_sdk_new(keyed_or(at_path(cmap(4,
    "base", v_str("http://api.test"),
    "refresh", v_str("REFRESH01"),
    "system", cmap(1, "fetch", vfn(query_fetch, &q)),
    "feature", cmap(1, "secrets", cmap(3,
      "active", v_bool(true),
      "name", v_str("refresh_token"),
      "exchange", exchange))))), NULL);
  voxgig_value* res = direct(sdk);
  voxgig_value* first = voxgig_getelem(q.calls, v_int(0), voxgig_new_undef());
  voxgig_value* second = voxgig_getelem(q.calls, v_int(1), voxgig_new_undef());
  CHECK(res_ok(res), res_err(res));
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(q.calls)), 3,
               "query-only: the exchange, once again, then the API call");
  CHECK_STR_EQ(get_str(first, "url"), q.exchange, "query-only: the exchange is asked first");
  CHECK_STR_EQ(get_str(second, "url"), q.next, "query-only: asked again at its own path");
  CHECK_STR_EQ(get_str(getp(second, "fetchdef"), "method"), get_str(getp(first, "fetchdef"), "method"),
               "query-only: the same method");
  CHECK_STR_EQ(get_str(getp(second, "fetchdef"), "body"), get_str(getp(first, "fetchdef"), "body"),
               "query-only: the same body");
  CHECK_STR_EQ(get_str(getp(first, "fetchdef"), "redirect"), "manual", "query-only: manual first");
  CHECK_STR_EQ(get_str(getp(second, "fetchdef"), "redirect"), "manual", "query-only: manual again");
}

// ---- an answer the feature does not hand on is let go, once ----------------

typedef struct {
  int at;
  int64_t status[8];
  const char* location[8];
  char seen[8][48];
  int released[8];
} Letgo;

static voxgig_value* letgo_stream(void* ud, voxgig_value* arg) {
  if (v_str_eq(arg, "cancel")) (*(int*)ud)++;
  return voxgig_new_undef();
}

// Answers each call by the script, with a stream that counts its let-go.
static voxgig_value* letgo_fetch(void* ud, voxgig_value* args) {
  Letgo* g = (Letgo*)ud;
  int n = g->at < 7 ? g->at++ : 7;
  voxgig_value* urlv = voxgig_getelem(args, v_int(0), voxgig_new_undef());
  const char* url = voxgig_is_string(urlv) ? voxgig_as_string(urlv) : "";
  const char* host = strstr(url, "://");
  const char* path = NULL == host ? url : strchr(host + 3, '/');
  if (NULL == path) path = url;
  snprintf(g->seen[n], sizeof(g->seen[n]), "%lld %.*s", (long long)g->status[n],
    (int)strcspn(path, "?"), path);
  voxgig_value* res = respond(g->status[n], cmap(1, "access_token", v_str("ACCESS01")));
  if (NULL != g->location[n]) setp(res, "headers", cmap(1, "location", v_str(g->location[n])));
  setp(res, "stream", vfn(letgo_stream, &g->released[n]));
  return res;
}

static const char* letgo_line(Letgo* g, char* out, size_t size) {
  out[0] = '\0';
  for (int i = 0; i < g->at; i++) {
    size_t len = strlen(out);
    snprintf(out + len, size - len, "%s%s: %d", 0 < i ? ", " : "", g->seen[i], g->released[i]);
  }
  return out;
}

static void letgo_direct(Letgo* g, voxgig_value* secretsopts, voxgig_value* extra) {
  setp(secretsopts, "active", v_bool(true));
  /* The project may give every client a prefix, which the paths below leave out. */
  voxgig_value* opts = cmap(4,
    "base", v_str("http://api.test"),
    "path", cmap(1, "prefix", v_str("")),
    "system", cmap(1, "fetch", vfn(letgo_fetch, g)),
    "feature", cmap(1, "secrets", secretsopts));
  with_cred(opts, extra);
  direct(projectname_sdk_new(keyed_or(at_path(opts)), NULL));
}

static void t_exchange_answers_let_go(void) {
  char line[256];
  Letgo retried = { 0, { 200, 401, 200, 200 }, { NULL }, { "" }, { 0 } };
  letgo_direct(&retried, exchange_opts(refresh_store(), v_undef()), v_map());
  CHECK_STR_EQ(letgo_line(&retried, line, sizeof(line)),
    "200 /auth/token: 0, 401 /thing: 1, 200 /auth/token: 0, 200 /thing: 0",
    "let go: the 401 a token is refreshed for, once");

  Letgo refused = { 0, { 401, 500 }, { NULL }, { "" }, { 0 } };
  letgo_direct(&refused, exchange_opts(refresh_store(), v_undef()), cred("STALE01", NULL));
  CHECK_STR_EQ(letgo_line(&refused, line, sizeof(line)), "401 /thing: 0, 500 /auth/token: 1",
    "let go: the answer the exchange refuses, once");

  Letgo moved = { 0, { 307, 200, 200 }, { "/auth/moved" }, { "" }, { 0 } };
  letgo_direct(&moved, cmap(2, "name", v_str("refresh_token"), "exchange", cmap(3,
    "active", v_bool(true), "url", v_str("http://api.test/auth/token"),
    "redirect", v_str("same-origin"))),
    cmap(1, "refresh", v_str("REFRESH01")));
  CHECK_STR_EQ(letgo_line(&moved, line, sizeof(line)),
    "307 /auth/token: 1, 200 /auth/moved: 0, 200 /thing: 0",
    "let go: the redirect the exchange follows, once");
}

// The exchange answers 2xx in one shape: a reader alone, data beside it, or json.
typedef struct {
  const char* shape;
  int released;
} Unread;

static voxgig_value* unread_fetch(void* ud, voxgig_value* args) {
  Unread* u = (Unread*)ud;
  voxgig_value* urlv = voxgig_getelem(args, v_int(0), voxgig_new_undef());
  const char* url = voxgig_is_string(urlv) ? voxgig_as_string(urlv) : "";
  if (NULL == strstr(url, "/auth/token")) return respond(200, cmap(1, "ok", v_bool(true)));
  voxgig_value* token = cmap(1, "access_token", v_str("ACCESS01"));
  voxgig_value* res = 0 == strcmp(u->shape, "read by its json") ? respond(200, token)
    : cmap(3, "status", v_num(200), "statusText", v_str("OK"), "headers", v_map());
  if (0 == strcmp(u->shape, "data")) setp(res, "body", token);
  setp(res, "stream", vfn(letgo_stream, &u->released));
  return res;
}

static void t_exchange_unread_answer_let_go(void) {
  Unread shapes[] = { { "a reader", 0 }, { "data", 0 }, { "read by its json", 0 } };
  bool ok[3];
  for (int i = 0; i < 3; i++) {
    voxgig_value* secretsopts = exchange_opts(refresh_store(), v_undef());
    setp(secretsopts, "active", v_bool(true));
    voxgig_value* opts = cmap(3,
      "base", v_str("http://api.test"),
      "system", cmap(1, "fetch", vfn(unread_fetch, &shapes[i])),
      "feature", cmap(1, "secrets", secretsopts));
    with_cred(opts, v_map());
    ok[i] = res_ok(direct(projectname_sdk_new(keyed_or(at_path(opts)), NULL)));
  }
  CHECK(!ok[0] && ok[1] && ok[2], "let go: the token is taken from data or json, not a reader");
  char line[96];
  snprintf(line, sizeof(line), "a reader %d, data %d, read by its json %d",
    shapes[0].released, shapes[1].released, shapes[2].released);
  CHECK_STR_EQ(line, "a reader 1, data 1, read by its json 0",
    "let go: an exchange answer json does not read, once");
}

#if !defined(_WIN32)

static int redirect_listener(int* port) {
  struct sockaddr_in addr;
  socklen_t len = sizeof(addr);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (0 != bind(fd, (struct sockaddr*)&addr, sizeof(addr)) || 0 != listen(fd, 16)) return -1;
  getsockname(fd, (struct sockaddr*)&addr, &len);
  *port = ntohs(addr.sin_port);
  return fd;
}

static void redirect_say(int c, const char* text) {
  size_t n = strlen(text);
  while (0 < n) {
    ssize_t w = write(c, text, n);
    if (w <= 0) return;
    text += w;
    n -= (size_t)w;
  }
}

// A forked listener. The token path of the origin answers `moved`, with a
// line to `count`; every other request is written to `log` as one line and
// answered with a token.
static pid_t redirect_serve(int fd, int log, int count, const char* moved) {
  fflush(NULL);
  pid_t pid = fork();
  if (0 != pid) return pid;
  signal(SIGPIPE, SIG_IGN);
  for (;;) {
    int c = accept(fd, NULL, NULL);
    if (c < 0) continue;
    char buf[8192];
    size_t n = 0;
    char* end = NULL;
    while (NULL == end && n < sizeof(buf) - 1) {
      ssize_t got = read(c, buf + n, sizeof(buf) - 1 - n);
      if (got <= 0) break;
      n += (size_t)got;
      buf[n] = '\0';
      end = strstr(buf, "\r\n\r\n");
    }
    if (NULL != end) {
      *end = '\0';
      char method[16] = "";
      char target[512] = "";
      sscanf(buf, "%15s %511s", method, target);
      for (char* at = buf; '\0' != *at; at++) {
        if ('A' <= *at && *at <= 'Z') *at = (char)(*at - 'A' + 'a');
      }
      const char* cl = strstr(buf, "\r\ncontent-length:");
      size_t want = NULL == cl ? 0 : (size_t)strtoul(cl + 17, NULL, 10);
      char* body = end + 4;
      while ((size_t)(buf + n - body) < want && n < sizeof(buf) - 1) {
        ssize_t got = read(c, buf + n, sizeof(buf) - 1 - n);
        if (got <= 0) break;
        n += (size_t)got;
      }
      if ((size_t)(buf + n - body) < want) want = (size_t)(buf + n - body);
      body[want] = '\0';
      if (NULL != moved && 0 == strcmp(target, "/api/auth/token")) {
        redirect_say(count, "x\n");
        redirect_say(c, moved);
      } else {
        char line[1024];
        snprintf(line, sizeof(line), "%s %s %s\n", method, target, body);
        redirect_say(log, line);
        redirect_say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
          "Content-Length: 30\r\nConnection: close\r\n\r\n{\"access_token\":\"ELSEWHERE01\"}");
      }
    }
    shutdown(c, SHUT_WR);
    close(c);
  }
}

static int redirect_lines(int log, char* into, size_t size) {
  size_t n = 0;
  ssize_t got;
  while (n < size - 1 && 0 < (got = read(log, into + n, size - 1 - n))) n += (size_t)got;
  into[n] = '\0';
  int lines = 0;
  for (size_t i = 0; i < n; i++) lines += '\n' == into[i];
  return lines;
}

enum { TO_MOVED, TO_AWAY, TO_MOVED_ABSOLUTE, TO_SELF, TO_QUERY };

typedef struct {
  voxgig_value* res;
  char base[64];
  char location[128];
  char away[512];
  char again[512];
  int reached;
  int after;
  int exchanged;
} RedirectRun;

// One exchange, on a fresh client, against a fresh origin answering it with
// `status` to `where`, and a fresh other origin.
static void redirect_run(int status, int where, const char* redirect, RedirectRun* r) {
  int port = 0;
  int otherport = 0;
  int fd = redirect_listener(&port);
  int otherfd = redirect_listener(&otherport);
  int elsewhere[2];
  int beyond[2];
  int count[2];
  CHECK(0 <= fd && 0 <= otherfd && 0 == pipe(elsewhere) && 0 == pipe(beyond) &&
        0 == pipe(count), "redirect: loopback listeners");

  if (TO_AWAY == where) {
    snprintf(r->location, sizeof(r->location), "http://127.0.0.1:%d/api/auth/token", otherport);
  } else if (TO_MOVED_ABSOLUTE == where) {
    snprintf(r->location, sizeof(r->location), "http://127.0.0.1:%d/api/moved/token", port);
  } else if (TO_QUERY == where) {
    snprintf(r->location, sizeof(r->location), "?step=2");
  } else {
    snprintf(r->location, sizeof(r->location), TO_SELF == where ? "/api/auth/token" : "/api/moved/token");
  }
  char moved[256];
  snprintf(moved, sizeof(moved), "HTTP/1.1 %d Moved\r\nLocation: %s\r\n"
    "Content-Length: 0\r\nConnection: close\r\n\r\n", status, r->location);

  pid_t origin = redirect_serve(fd, beyond[1], count[1], moved);
  pid_t other = redirect_serve(otherfd, elsewhere[1], -1, NULL);
  close(fd);
  close(otherfd);
  close(beyond[1]);
  close(elsewhere[1]);
  close(count[1]);

  snprintf(r->base, sizeof(r->base), "http://127.0.0.1:%d/api", port);
  // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
  char endpoint[sizeof(r->base) + 16];
  snprintf(endpoint, sizeof(endpoint), "%s/auth/token", r->base);
  voxgig_value* exchange = cmap(2, "active", v_bool(true), "url", v_str(endpoint));
  if (NULL != redirect) setp(exchange, "redirect", v_str(redirect));
  ProjectNameSDK* sdk = projectname_sdk_new(keyed_or(at_path(cmap(3,
    "base", v_str(r->base),
    "refresh", v_str("REFRESH01"),
    "feature", cmap(1, "secrets", cmap(3,
      "active", v_bool(true),
      "name", v_str("refresh_token"),
      "exchange", exchange))))), NULL);
  r->res = direct(sdk);

  kill(origin, SIGTERM);
  kill(other, SIGTERM);
  waitpid(origin, NULL, 0);
  waitpid(other, NULL, 0);

  char counted[64];
  r->reached = redirect_lines(elsewhere[0], r->away, sizeof(r->away));
  r->after = redirect_lines(beyond[0], r->again, sizeof(r->again));
  r->exchanged = redirect_lines(count[0], counted, sizeof(counted));
  close(elsewhere[0]);
  close(beyond[0]);
  close(count[0]);
}

static int redirect_refused_with(RedirectRun* r, int status) {
  char want[160];
  snprintf(want, sizeof(want), "token exchange failed: %d from %s/auth/token", status, r->base);
  return !res_ok(r->res) && NULL != strstr(res_err(r->res), want);
}

// Real listeners and the SDK's own exchange transport: a stub follows nothing.
static void t_exchange_redirect_refused(void) {
  struct { int status; int where; } cases[] =
    { {307, TO_AWAY}, {308, TO_AWAY}, {302, TO_AWAY}, {307, TO_MOVED} };
  char labels[4][1400];
  int clean[4];
  int refused = 0;
  int followed = 0;
  int ncases = (int)(sizeof(cases) / sizeof(cases[0]));

  for (int i = 0; i < ncases; i++) {
    RedirectRun r;
    redirect_run(cases[i].status, cases[i].where, NULL, &r);
    followed += r.reached + r.after;

    int failed = redirect_refused_with(&r, cases[i].status);
    refused += failed;

    snprintf(labels[i], sizeof(labels[i]),
             "redirect %d to %s: other origin got [%s], origin got [%s], ended: %s",
             cases[i].status, r.location, r.away, r.again, res_err(r.res));
    clean[i] = failed && 0 == r.reached && 0 == r.after;
  }

  printf("secrets: exchange refused %d redirect(s), %d followed\n", refused, followed);
  for (int i = 0; i < ncases; i++) CHECK(clean[i], labels[i]);
  CHECK_INT_EQ(refused, ncases, "redirect: every case is a failed exchange");
  CHECK_INT_EQ(followed, 0, "redirect: nothing followed a refused exchange");
}

// Each case names the target the exchange is asked again at, or NULL when
// refused; a Location of a query alone keeps the path that answered.
static void t_exchange_redirect_same_origin(void) {
  struct { int status; int where; const char* next; } cases[] = {
    {307, TO_MOVED, "/api/moved/token"}, {308, TO_MOVED_ABSOLUTE, "/api/moved/token"},
    {307, TO_QUERY, "/api/auth/token?step=2"}, {307, TO_AWAY, NULL},
    {302, TO_MOVED, NULL}, {307, TO_SELF, NULL} };
  char labels[6][1400];
  int clean[6];
  int followed = 0;
  int refused = 0;
  int elsewhere = 0;
  int looped = 0;
  int ncases = (int)(sizeof(cases) / sizeof(cases[0]));

  for (int i = 0; i < ncases; i++) {
    RedirectRun r;
    redirect_run(cases[i].status, cases[i].where, "same-origin", &r);
    elsewhere += r.reached;

    if (NULL != cases[i].next) {
      char want[160];
      int wn = snprintf(want, sizeof(want), "POST %s {\"refresh_token\":\"REFRESH01\"}\n",
                        cases[i].next);
      clean[i] = res_ok(r.res) && 2 == r.after && 0 == strncmp(r.again, want, (size_t)wn);
      followed += clean[i];
    } else {
      clean[i] = 0 == r.after && redirect_refused_with(&r, cases[i].status);
      refused += clean[i];
    }
    if (TO_SELF == cases[i].where) looped = r.exchanged;

    snprintf(labels[i], sizeof(labels[i]),
             "same-origin %d to %s: other origin got [%s], origin got [%s], ended: %s",
             cases[i].status, r.location, r.away, r.again, res_err(r.res));
  }

  printf("secrets: exchange opt-in followed %d redirect(s) on its own origin, "
         "refused %d, %d elsewhere\n", followed, refused, elsewhere);
  for (int i = 0; i < ncases; i++) CHECK(clean[i], labels[i]);
  CHECK_INT_EQ(followed, 3, "same-origin: every redirect on the origin followed");
  CHECK_INT_EQ(refused, 3, "same-origin: every other redirect refused");
  CHECK_INT_EQ(elsewhere, 0, "same-origin: the other origin got nothing");
  CHECK_INT_EQ(looped, 6, "same-origin: a redirect to itself is followed five times");
}

#else

static void t_exchange_redirect_refused(void) {
  printf("secrets: redirect skipped, this platform has no POSIX sockets\n");
}

static void t_exchange_redirect_same_origin(void) {
  printf("secrets: redirect skipped, this platform has no POSIX sockets\n");
}

#endif

// ---- the client-credentials grant -----------------------------------------
//
// A form body, the client's own Basic credentials, and the token renewed on
// a refusal or once its life is spent.

#define GRANT "grant_type=client_credentials"
#define CLIENTID "CLIENT01"
// Each half is form-encoded before the pair is joined: the colon, the slash
// and the space must not reach the Basic value as they are.
#define CLIENTSECRET "S3CR:ET/01 x"

static voxgig_value* client_lookup(void* ud, voxgig_value* arg) {
  (void)ud;
  const char* name = voxgig_is_string(arg) ? voxgig_as_string(arg) : "";
  if (0 == strcmp(name, "client.id")) return v_str(CLIENTID);
  if (0 == strcmp(name, "client.secret")) return v_str(CLIENTSECRET);
  return v_undef();
}

// A custom store, so the options the caller set do not carry the pair.
static voxgig_value* grant_opts(voxgig_value* xextra) {
  voxgig_value* store = cmap(2, "kind", v_str("custom"), "lookup", vfn(client_lookup, NULL));
  voxgig_value* x = cmap(2, "active", v_bool(true), "grant", v_str("client_credentials"));
  if (voxgig_is_map(xextra)) {
    voxgig_map* m = voxgig_as_map(xextra);
    for (size_t i = 0; i < m->len; i++) setp(x, m->entries[i].key, m->entries[i].value);
  }
  return cmap(2, "providers", clist(1, store), "exchange", x);
}

// The index in the recorder of the i-th API call, or -1.
static int api_call(Rec* r, int i) {
  int n = (int)voxgig_list_len(voxgig_as_list(r->calls));
  for (int k = 0; k < n; k++) {
    const char* url = get_str(voxgig_getelem(r->calls, v_int(k), voxgig_new_undef()), "url");
    if (NULL != url && NULL == strstr(url, r->tokenpath) && 0 == i--) return k;
  }
  return -1;
}

// The index in the recorder of the first refresh, or -1.
static int token_call(Rec* r) {
  int n = (int)voxgig_list_len(voxgig_as_list(r->calls));
  for (int k = 0; k < n; k++) {
    const char* url = get_str(voxgig_getelem(r->calls, v_int(k), voxgig_new_undef()), "url");
    if (NULL != url && NULL != strstr(url, r->tokenpath)) return k;
  }
  return -1;
}

// Where a declared exchange refreshes, as the recorder marks a refresh: its URL's
// path, else the default.
static const char* token_path(voxgig_value* exchange, char* out, size_t size) {
  const char* url = get_str(exchange, "url");
  const char* rest = NULL == url ? NULL : strstr(url, "://");
  const char* path = NULL == rest ? NULL : strchr(rest + 3, '/');
  if (NULL == path) return "/auth/token";
  size_t n = strcspn(path, "?#");
  snprintf(out, size, "%.*s", (int)n, path);
  return out;
}

// The form codec's serialisation of one value, as the grant body carries it.
static const char* form_part(const char* in, char* out, size_t size) {
  size_t n = 0;
  for (const unsigned char* p = (const unsigned char*)in; '\0' != *p && n + 4 < size; p++) {
    if (('0' <= *p && *p <= '9') || ('A' <= *p && *p <= 'Z') || ('a' <= *p && *p <= 'z') ||
        '*' == *p || '-' == *p || '.' == *p || '_' == *p) out[n++] = (char)*p;
    else if (' ' == *p) out[n++] = '+';
    else n += (size_t)snprintf(out + n, size - n, "%%%02X", *p);
  }
  out[n] = '\0';
  return out;
}

// Every refresh was the grant: this form body, and the client's own Basic
// credentials. Answers the refreshes counted.
static int granted(Rec* r, const char* body, const char* pair, const char* what) {
  char* basic = clean_base64(pair);
  char authz[256];
  snprintf(authz, sizeof(authz), "Basic %s", NULL == basic ? "" : basic);
  free(basic);
  int refreshed = 0;
  for (int i = 0; i < r->api + r->token; i++) {
    const char* url = get_str(voxgig_getelem(r->calls, v_int(i), voxgig_new_undef()), "url");
    if (NULL == url || NULL == strstr(url, r->tokenpath)) continue;
    voxgig_value* fetchdef = call_fetchdef(r, i);
    voxgig_value* headers = getp(fetchdef, "headers");
    CHECK_STR_EQ(get_str(headers, "content-type"), "application/x-www-form-urlencoded", what);
    CHECK_STR_EQ(get_str(headers, "authorization"), authz, what);
    CHECK_STR_EQ(get_str(fetchdef, "body"), body, what);
    CHECK_STR_EQ(get_str(fetchdef, "redirect"), "manual", what);
    CHECK_INT_EQ(to_int(getp(fetchdef, "timeout")), 30000, what);
    refreshed++;
  }
  return refreshed;
}

static int surfaced(const char* text) {
  if (NULL == text) return 0;
  return NULL != strstr(text, CLIENTID) || NULL != strstr(text, CLIENTSECRET) ||
    NULL != strstr(text, "Q0xJRU5UMDE6UzNDUiUzQUVUJTJGMDEreA==");
}

static void t_exchange_client_credentials(void) {
  const char* pair = "CLIENT01:S3CR%3AET%2F01+x";
  int refreshed = 0;
  int refusal = 0;
  int expiry = 0;
  int getonly = 0;
  int leaks = 0;

  // The grant posts a form body with Basic client authentication, and the
  // request carries the token.
  Rec* r = rec_new();
  ProjectNameSDK* sdk = live(r, grant_opts(v_undef()),
                             cmap(1, "client", cmap(1, "scope", v_str("payments:read accounts"))));
  CHECK(res_ok(direct(sdk)), "grant: the request succeeds");
  CHECK_INT_EQ(r->token, 1, "grant: one refresh");
  refreshed += granted(r, GRANT "&scope=payments%3Aread+accounts", pair, "grant: with a scope");
  CHECK_INT_EQ(r->api, 1, "grant: one API call");
  CHECK(credential_is(call_auth(r, 1, NULL), "ACCESS01"), "grant: the request carries the token");

  // Without a scope the body is the grant alone, and a token with a life
  // serves the next request.
  r = rec_new();
  r->expires = 3600;
  sdk = live(r, grant_opts(v_undef()), v_map());
  direct(sdk);
  direct_at(sdk, "/next");
  CHECK_INT_EQ(r->token, 1, "grant: a token still in its life is not refreshed");
  refreshed += granted(r, GRANT, pair, "grant: without a scope");
  CHECK(credential_is(call_auth(r, 2, NULL), "ACCESS01"), "grant: the token serves the next request");

  // An explicit client.id and client.secret win over the chain.
  voxgig_value* explicit_pair = cmap(1, "client", cmap(2, "id", v_str("EXPLICITID01"),
                                                       "secret", v_str("EXPLICITSECRET01")));
  // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
  voxgig_list* pairschemes =
    ct_set_schemes(set_of(at_path(with_cred(cmap(1, "base", v_str("http://api.test")), explicit_pair))));
  voxgig_value* exchange = NULL;
  for (size_t i = 0; NULL != pairschemes && NULL == exchange && i < pairschemes->len; i++) {
    voxgig_value* x = getp(pairschemes->items[i], "exchange");
    if (voxgig_is_map(x)) exchange = x;
  }
  char xpath[256];
  r = rec_new();
  r->tokenpath = token_path(exchange, xpath, sizeof(xpath));
  sdk = live(r, grant_opts(v_undef()), explicit_pair);
  voxgig_value* xres = direct(sdk);
  CHECK(res_ok(xres), res_err(xres));
  CHECK_INT_EQ(r->token, 1, "grant: explicit client credentials, one refresh");
  const char* xurl = get_str(exchange, "url");
  if (NULL != xurl) {
    CHECK_STR_EQ(get_str(voxgig_getelem(r->calls, v_int(token_call(r)), voxgig_new_undef()), "url"), xurl,
                 "grant: explicit client credentials, the refresh goes to the declared exchange");
  }
  const char* xscope = get_str(exchange, "scope");
  char xscoped[256];
  char xbody[320];
  snprintf(xbody, sizeof(xbody), "%s%s%s", GRANT, NULL == xscope ? "" : "&scope=",
           NULL == xscope ? "" : form_part(xscope, xscoped, sizeof(xscoped)));
  refreshed += granted(r, xbody, "EXPLICITID01:EXPLICITSECRET01", "grant: explicit client credentials");
  char* seated = NULL;
  sek_err serr = sek_getfrom(feature_secrets_sekreto(sdk_feature_secrets(sdk)), "options", "client.id", &seated);
  CHECK(NULL == serr, "grant: the options store can be read");
  CHECK_STR_EQ(seated, "EXPLICITID01", "grant: the explicit client id is the options store's");

  // A 401 refreshes the token with the grant and retries the request.
  r = rec_new();
  r->script[0] = 401;
  sdk = live(r, grant_opts(v_undef()), v_map());
  CHECK(res_ok(direct(sdk)), "grant 401: the retried request succeeds");
  CHECK_INT_EQ(r->token, 2, "grant 401: a second refresh");
  refreshed += granted(r, GRANT, pair, "grant 401: the refreshes");
  CHECK_INT_EQ(r->api, 2, "grant 401: the request was retried");
  // calls: 0 token, 1 api(401), 2 token, 3 api(200)
  CHECK(credential_is(call_auth(r, 3, NULL), "ACCESS02"), "grant 401: the retry carries the new token");
  refusal++;

  // A token past its expires_in is renewed before it is sent.
  r = rec_new();
  r->expires = 1;
  sdk = live(r, grant_opts(v_undef()), v_map());
  direct(sdk);
  int before = r->token;
  sleep_ms(1100);
  direct(sdk);
  CHECK(r->token > before, "grant expiry: an expired token went out instead of a new one");
  refreshed += granted(r, GRANT, pair, "grant expiry: the refreshes");
  CHECK_INT_EQ(r->api, 2, "grant expiry: the renewal waited for no refusal");
  char want[32];
  snprintf(want, sizeof(want), "ACCESS0%d", r->token);
  CHECK(credential_is(call_auth(r, r->api + r->token - 1, NULL), want),
        "grant expiry: the renewed token is sent");
  expiry++;

  // No client credentials anywhere is an error, not an unauthenticated call.
  r = rec_new();
  sdk = live(r, cmap(2, "providers", v_list(),
                     "exchange", cmap(2, "active", v_bool(true), "grant", v_str("client_credentials"))),
             v_map());
  voxgig_value* res = direct(sdk);
  CHECK(!res_ok(res), "grant: no client credentials fails the request");
  CHECK(NULL != strstr(res_err(res), "no client credentials: the provider chain has no 'client.id'"),
        "grant: with the feature's own message");
  CHECK_INT_EQ(r->api + r->token, 0, "grant: nothing went out without the client credentials");

  // A GET-only run refuses the refresh before anything is sent. No
  // system.fetch: a supplied one is the caller's, and is not guarded.
  // Nothing listens on port 9, so a refresh the guard let through fails there.
#if defined(_WIN32)
  _putenv_s("VOXGIG_GETONLY_GUARD", "TRUE");
#else
  setenv("VOXGIG_GETONLY_GUARD", "TRUE", 1);
#endif
  voxgig_value* guardopts = grant_opts(v_undef());
  setp(guardopts, "active", v_bool(true));
  ProjectNameSDK* guarded = projectname_sdk_new(keyed_or(at_path(cmap(2,
    "base", v_str("http://127.0.0.1:9/api"),
    "feature", cmap(1, "secrets", guardopts)))), NULL);
  res = direct(guarded);
#if defined(_WIN32)
  _putenv_s("VOXGIG_GETONLY_GUARD", "");
#else
  unsetenv("VOXGIG_GETONLY_GUARD");
#endif
  CHECK(!res_ok(res), "grant: a GET-only run fails the request");
  CHECK(NULL != strstr(res_err(res), "[GET-ONLY GUARD] blocked POST /api/auth/token"),
        "grant: a GET-only run refuses the refresh before anything is sent");
  getonly++;

  // The client credentials stay in the feature: the options and an error
  // hold none of them. Refreshed, refused, and the second refresh fails: the
  // refusal is the answer. Then the first refresh fails.
  r = rec_new();
  r->script[0] = 401;
  r->script[1] = 401;
  r->tokenfail = 2;
  sdk = live(r, grant_opts(v_undef()), v_map());
  voxgig_value* failed = direct(sdk);
  CHECK_INT_EQ(r->token, 2, "grant: refreshed, then the second refresh failed");
  CHECK(!res_ok(failed), "grant: the refusal is the answer");

  Rec* rb = rec_new();
  rb->tokenfail = 1;
  voxgig_value* broken = direct(live(rb, grant_opts(v_undef()), v_map()));
  CHECK(!res_ok(broken), "grant: a failed first refresh fails the request");
  CHECK(NULL != strstr(res_err(broken), "token exchange failed: 500"), "grant: with the exchange's message");

  char* shown[4] = {
    voxgig_stringify(sdk_options(sdk), 0),
    voxgig_stringify(failed, 0),
    voxgig_stringify(broken, 0),
    clean_str(sdk->rootctx, "id " CLIENTID ", secret " CLIENTSECRET
              ", basic Q0xJRU5UMDE6UzNDUiUzQUVUJTJGMDEreA=="),
  };
  for (int i = 0; i < 4; i++) {
    leaks += surfaced(shown[i]);
    free(shown[i]);
  }
  CHECK_INT_EQ(leaks, 0, "grant: no client credential is carried out");

  printf("secrets: client credentials grant refreshed %d token(s), renewed %d on a refusal and %d "
         "on expiry, refused %d under GET-only, %d leak(s)\n",
         refreshed, refusal, expiry, getonly, leaks);
}

// ---- auth off ----------------------------------------------------------------

// Off by the config where it declares no auth, else by `auth: null`: either
// way the feature places no credential, refreshes no token and retries nothing.
// The credential prepare_auth places, or a header or URL holding a secret.
static bool carries(Rec* r, int i) {
  static const char* SECRETS[] = {"OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01", NULL};
  bool present = false;
  call_auth(r, i, &present);
  if (present) return true;
  const char* url = get_str(voxgig_getelem(r->calls, v_int(i), voxgig_new_undef()), "url");
  for (int s = 0; NULL != url && NULL != SECRETS[s]; s++) {
    if (NULL != strstr(url, SECRETS[s])) return true;
  }
  voxgig_value* headers = getp(call_fetchdef(r, i), "headers");
  if (!voxgig_is_map(headers)) return false;
  voxgig_map* m = voxgig_as_map(headers);
  for (size_t k = 0; k < m->len; k++) {
    voxgig_value* v = m->entries[k].value;
    if (!voxgig_is_string(v)) continue;
    for (int s = 0; NULL != SECRETS[s]; s++) {
      if (NULL != strstr(voxgig_as_string(v), SECRETS[s])) return true;
    }
  }
  return false;
}

// An unnamed exchange names its secret as with auth on, by the scheme's
// credential option, or not at all where the API declares no scheme.
static void t_auth_off(void) {
  bool declared = voxgig_is_map(getp(at_home(getp(shared_config(), "options")), "auth"));
  int sent = 0;
  int credentials = 0;
  int refreshed = 0;
  int unnamed = 0;

  for (int scenario = 0; scenario < 5; scenario++) {
    Rec* r = rec_new();
    voxgig_value* fopts = v_map();
    voxgig_value* extra = v_map();
    if (0 == scenario) {
      fopts = providers1(memory(NULL, cred_env(), "OFFKEY01"));
    } else if (1 == scenario) {
      with_cred(extra, cred("OFFKEY02", NULL));
    } else if (2 == scenario) {
      r->script[0] = 401;
      fopts = exchange_opts(clist(1, memory(NULL, cred_env(), "OFFREFRESH01")), v_undef());
    } else if (3 == scenario) {
      r->script[0] = 401;
      fopts = exchange_opts(v_list(), v_undef());
      setp(extra, "refresh", v_str("OFFREFRESH01"));
    } else {
      r->script[0] = 401;
      fopts = exchange_opts(v_list(), cmap(1, "grant", v_str("client_credentials")));
      setp(extra, "client", cmap(2, "id", v_str("OFFKEY01"), "secret", v_str("OFFKEY02")));
    }
    if (declared) setp(extra, "auth", cmap(1, "active", v_bool(false)));

    ProjectNameSDK* sdk = live(r, fopts, extra);
    direct(sdk);

    CHECK_INT_EQ(r->api, 1, "auth off: one request, not retried");
    CHECK_INT_EQ(r->token, 0, "auth off: no token refreshed");
    CHECK(!carries(r, r->token), "auth off: no credential sent");
    CHECK_STR_EQ(feature_secrets_credential(sdk_feature_secrets(sdk)), "", "auth off: nothing resolved");

    for (int i = 0; i < r->api + r->token; i++) {
      const char* url = get_str(voxgig_getelem(r->calls, v_int(i), voxgig_new_undef()), "url");
      if (NULL != url && NULL == strstr(url, r->tokenpath) && carries(r, i)) credentials++;
    }
    sent += r->api;
    refreshed += r->token;
    if (3 <= scenario) unnamed++;
  }

  printf("secrets: auth off by %s: %d request(s), %d credential(s), %d token(s)\n",
         declared ? "option" : "config", sent, credentials, refreshed);
  printf("secrets: auth off with an unnamed exchange: %d client(s) built\n", unnamed);
}

// A list call through the whole pipeline: the auth step, the secrets transport
// and the result step. Returns the message the call fails with.
static const char* refusal(ProjectNameSDK* client) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "list";
  cs.point = cmap(5,
    "parts", v_list(),
    "args", cmap(1, "params", v_list()),
    "params", v_list(),
    "alias", v_map(),
    "transform", v_map());
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(client));
  PNError* err = NULL;
  if (NULL == make_spec_util(ctx, &err) || NULL == make_request_util(ctx, &err) ||
      NULL == make_response_util(ctx, &err)) {
    return NULL == err ? "" : err->msg;
  }
  PNError* rerr = NULL == ctx->result ? NULL : ctx->result->err;
  return NULL == rerr ? "" : rerr->msg;
}

static bool bare(const char* msg) {
  const char* at = strstr(msg, "request: 401: ");
  return NULL != at && NULL == strchr(at + strlen("request: 401: "), ':');
}

// With the feature active the auth step leaves no mark, since the
// credential is placed later, at the transport: a refusal reads as the
// server sent it.
static void t_refusal_reads_bare(void) {
  int seen[3] = {0, 0, 0};

  Rec* r = rec_new();
  r->script[0] = 401;
  const char* msg = refusal(live(r, providers1(memory(NULL, cred_env(), "BAREKEY01")), v_map()));
  if (!bare(msg)) printf("expected a bare message, got: %s\n", msg);
  CHECK(bare(msg), "bare: resolved: the refusal reads as the server sent it");
  CHECK(credential_is(call_auth(r, 0, NULL), "BAREKEY01"), "bare: resolved: the chain's key was sent");
  if (bare(msg)) seen[0]++;

  r = rec_new();
  r->script[0] = 401;
  r->script[1] = 401;
  msg = refusal(live(r, exchange_opts(clist(1, memory(NULL, cred_env(), "BAREREFRESH01")), v_undef()), v_map()));
  if (!bare(msg)) printf("expected a bare message, got: %s\n", msg);
  CHECK(bare(msg), "bare: refreshed: the refusal reads as the server sent it");
  CHECK_INT_EQ(r->token, 2, "bare: refreshed: the first refresh and one on the refusal");
  CHECK_INT_EQ(r->api, 2, "bare: refreshed: retried once");
  // calls: 0 token, 1 api(401), 2 token, 3 api(401)
  CHECK(credential_is(call_auth(r, 3, NULL), "ACCESS02"), "bare: refreshed: the retry's token");
  if (bare(msg)) seen[1]++;

  r = rec_new();
  r->script[0] = 401;
  msg = refusal(live(r, providers1(custom_spec(custom_new(NULL, 0), NULL)), v_map()));
  if (!bare(msg)) printf("expected a bare message, got: %s\n", msg);
  CHECK(bare(msg), "bare: none: the refusal reads as the server sent it");
  bool present = true;
  call_auth(r, 0, &present);
  CHECK(!present, "bare: none: nothing resolved, yet a credential went out");
  if (bare(msg)) seen[2]++;

  printf("secrets: 401 bare with a resolved credential: %d, after a refresh: %d, with none: %d\n",
         seen[0], seen[1], seen[2]);
}

// ---- beside a credential the caller set ---------------------------------------

// Where the credential goes, as a scheme declares it.
static voxgig_value* owned(void) {
  return scheme_at(cred_in(), cred_name());
}

// What call i carried under a scheme, where that scheme places it. Malloc'd;
// NULL where none.
static char* carried(Rec* r, int i, voxgig_value* scheme) {
  voxgig_value* call = voxgig_getelem(r->calls, v_int(i), voxgig_new_undef());
  return found_at(get_str(call, "url"), getp(getp(call, "fetchdef"), "headers"), ct_placed(scheme),
    sent_as(scheme));
}

static const char* const STATES[] = { "option", "empty", "key", "token" };

// A client: the key as its option with the feature off, or the feature on with
// a chain that resolves nothing, the key, or a refresh token that gets one. The
// API answers each request 401.
static ProjectNameSDK* sdk_in(Rec* r, int state, voxgig_value* given) {
  for (int i = 0; i < MAX_CALLS; i++) r->script[i] = 401;
  voxgig_value* fopts = 0 == state ? cmap(1, "active", v_bool(false))
    : 1 == state ? cmap(1, "providers", v_list())
    : 2 == state ? providers1(memory(NULL, cred_env(), "HELDKEY01"))
    : exchange_opts(refresh_store(), v_undef());
  return live(r, fopts, 0 == state ? with_cred(cred("HELDKEY01", "PASS01"), given) : given);
}

// A value that went out as a credential is one the cleaned copies mask.
static bool registered(ProjectNameSDK* sdk, const char* value) {
  char* cleaned = voxgig_jsonify(clean_util(sdk_get_root_ctx(sdk), cmap(1, "probe", v_str(value))), NULL);
  bool masked = NULL == strstr(cleaned, value);
  free(cleaned);
  return masked;
}

// An operation that declares the scheme's name as an argument, which its match
// gives or not, through the steps it takes to its request.
static void operate(ProjectNameSDK* sdk, voxgig_value* scheme, voxgig_value* reqmatch) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  cs.point = point_with(scheme);
  cs.reqmatch = reqmatch;
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  PNError* err = NULL;
  if (NULL != make_spec_util(ctx, &err)) make_request_util(ctx, &err);
  CHECK(NULL == err, NULL == err ? "" : err->msg);
}

static void t_what_a_call_passes_itself_goes_out_as_passed(void) {
  int own = 0, kept = 0;
  char which[256], path[256];
  voxgig_value* scheme = owned();
  bool query = 1 == way_count(scheme);
  snprintf(path, sizeof(path), "/thing?%s=OWN01", cred_name());
  for (int state = 0; state < 4; state++) {
    for (int w = 0; w < way_count(scheme); w++) {
      snprintf(which, sizeof(which), "a call's own %s: %s, %d", cred_in(), STATES[state], w);
      Rec* r = rec_new();
      ProjectNameSDK* sdk = sdk_in(r, state, v_map());
      voxgig_value* passed = with_way(v_map(), scheme, "OWN01", w);
      voxgig_value* by_control = query ? cmap(1, "query", getp(passed, "params")) : cmap(1, "ctrl", passed);
      voxgig_value* beside = query ? v_map() : passed;
      setp(by_control, "path", v_str("/thing"));
      setp(beside, "path", v_str(query ? path : "/thing"));
      voxgig_value* calls[2] = { by_control, beside };
      for (int c = 0; c < 2; c++) {
        PNError* err = NULL;
        setp(calls[c], "method", v_str("GET"));
        sdk_direct(sdk, calls[c], &err);
        CHECK(NULL == err, which);
      }
      // A query argument is not the call's own.
      if (!query) operate(sdk, scheme, cmap(1, cred_name(), v_str("OWN01")));

      CHECK_INT_EQ(r->token, 0, which);
      CHECK_INT_EQ(r->api, query ? 2 : 3, which);
      for (int i = 0; i < r->api; i++) {
        char* value = carried(r, api_call(r, i), scheme);
        CHECK_STR_EQ(value, "OWN01", which);
        own++;
        if (NULL != value && 0 == strcmp(value, "OWN01")) kept++;
        free(value);
      }
    }
  }
  printf("secrets: the call's own %s kept on %d of %d request(s)\n", cred_in(), kept, own);
}

static void t_what_the_client_sets_gives_way_to_a_credential_alone(void) {
  int sent = 0, replaced = 0;
  char which[256];
  voxgig_value* scheme = owned();
  // A query argument does as the client's own parameter.
  bool query = 1 == way_count(scheme);
  for (int on = 1; 0 <= on; on--) {
    for (int state = 0; state < 4; state++) {
      for (int w = 0; w < way_count(scheme) + (query ? 1 : 0); w++) {
        bool argued = w == way_count(scheme);
        snprintf(which, sizeof(which), "the client's %s: auth %s, %s, %d", cred_in(), on ? "on" : "off",
          STATES[state], w);
        voxgig_value* given = argued ? v_map() : with_way(v_map(), scheme, "OWN01", w);
        if (!on) place(given, "auth", cmap(1, "active", v_bool(false)), false);
        Rec* r = rec_new();
        ProjectNameSDK* sdk = sdk_in(r, state, given);
        operate(sdk, scheme, argued ? cmap(1, cred_name(), v_str("OWN01")) : NULL);

        bool refreshed = on && 3 == state;
        bool held = on && 1 != state;
        CHECK_INT_EQ(r->token, refreshed ? 2 : 0, which);
        CHECK_INT_EQ(r->api, refreshed ? 2 : 1, which);
        for (int i = 0; i < r->api; i++) {
          char* value = carried(r, api_call(r, i), scheme);
          char token[32];
          snprintf(token, sizeof(token), refreshed ? "ACCESS0%d" : "HELDKEY0%d", refreshed ? i + 1 : 1);
          if (held) {
            bool right = paired_is(value, token, 0 == state ? "PASS01" : "");
            CHECK(right, which);
            replaced += right ? 1 : 0;
          } else {
            CHECK_STR_EQ(value, "OWN01", which);
            sent += NULL != value && 0 == strcmp(value, "OWN01") ? 1 : 0;
          }
          free(value);
        }
        CHECK(!argued || held != registered(sdk, "OWN01"), which);
      }
    }
  }
  printf("secrets: the client's %s sent on %d request(s), replaced on %d\n", cred_in(), sent, replaced);
}

// ---- sets ---------------------------------------------------------------------
//
// These cases send real requests through the recorder, not sdk_prepare: this
// port resolves the chain at the transport, where it places each scheme of the set.

typedef struct {
  int records;
  int several;
  int basic;
  int signing;
  int first;
  int refresh;
  int credname;
  int given;
  int scope;
  int again;
  int beside;
  int gave;
  int alone;
} SetsSeen;

// The kinds of scheme that refresh a token.
static const char* const REFRESHING[] = { "client", "refresh", NULL };

// The name a record is held under in an environment-keyed store. Malloc'd.
static char* env_of(const char* id) {
  char* env = strdup(id);
  for (char* c = env; '\0' != *c; c++) *c = '.' == *c ? '_' : (char)ascii_upper((unsigned char)*c);
  return env;
}

// Whether each record of a set has an environment name of its own.
static bool env_apart(voxgig_value* set) {
  const char* ids[CT_SET_IDS + 1];
  size_t n = set_ids(set, ids);
  bool apart = true;
  for (size_t i = 0; apart && i < n; i++) {
    char* one = env_of(ids[i]);
    for (size_t j = i + 1; apart && j < n; j++) {
      char* other = env_of(ids[j]);
      apart = 0 != strcmp(one, other);
      free(other);
    }
    free(one);
  }
  return apart;
}

// The feature's options: active, its chain a memory store holding each record
// under its id. ids and values are NULL-terminated together.
static voxgig_value* chained(const char** ids, const char** values) {
  voxgig_value* held = v_map();
  for (size_t i = 0; NULL != ids[i]; i++) {
    char* env = env_of(ids[i]);
    setp(held, env, v_str(values[i]));
    free(env);
  }
  return cmap(2, "active", v_bool(true),
    "providers", clist(1, cmap(2, "kind", v_str("memory"), "values", held)));
}

// Options holding each value at the path of its option.
static voxgig_value* holding(const char** ids, const char** values) {
  voxgig_value* opts = v_map();
  for (size_t i = 0; NULL != ids[i]; i++) {
    char* path = path_of(ids[i]);
    place(opts, path, v_str(values[i]), false);
    free(path);
  }
  return opts;
}

// The set of one scheme of this kind that passes the check, or NULL.
static voxgig_value* lone_set(const char* kind, bool (*check)(voxgig_value* scheme)) {
  voxgig_list* all = ct_sets();
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_list* held = ct_set_schemes(all->items[i]);
    if (NULL != held && 1 == held->len && v_str_eq(getp(held->items[0], "kind"), kind) &&
        (NULL == check || check(held->items[0]))) {
      return all->items[i];
    }
  }
  return NULL;
}

// The value a scheme places for a credential: a header's prefix, space-joined.
// Malloc'd.
static char* formed(voxgig_value* scheme, const char* value) {
  voxgig_value* auth = getp(scheme, "auth");
  const char* in = get_str(auth, "in");
  const char* prefix = NULL == in || 0 == strcmp(in, "header") ? get_str(auth, "prefix") : NULL;
  if (NULL == prefix || '\0' == prefix[0]) return strdup(value);
  size_t n = strlen(prefix) + 1 + strlen(value) + 1;
  char* out = (char*)malloc(n);
  snprintf(out, n, "%s %s", prefix, value);
  return out;
}

static void carried_is(Rec* r, int i, voxgig_value* scheme, const char* value, const char* what) {
  char* got = carried(r, i, scheme);
  char* want = formed(scheme, value);
  CHECK_STR_EQ(got, want, what);
  free(got);
  free(want);
}

// A client naming a set, not pinned to a key, its options at the paths this
// SDK sets them, the secrets feature's own beside them.
static ProjectNameSDK* set_client(Rec* r, const char* base, voxgig_value* set, voxgig_value* given,
                                  voxgig_value* fopts, PNError** err) {
  voxgig_value* opts = cmap(4,
    "base", v_str(base),
    "system", cmap(1, "fetch", vfn(live_fetch, r)),
    "auth", cmap(1, "scheme", v_str(get_str(set, "name"))),
    "feature", cmap(1, "secrets", fopts));
  return projectname_sdk_new(at_path(with_cred(given, opts)), err);
}

static bool sent_ok(ProjectNameSDK* sdk, const char* path) {
  PNError* err = NULL;
  voxgig_value* res = sdk_direct(sdk, cmap(2, "path", v_str(path), "method", v_str("GET")), &err);
  bool ok = NULL == err && res_ok(res);
  CHECK(ok, NULL != err ? err->msg : res_err(res));
  return ok;
}

static bool keys_only(voxgig_value* set) {
  voxgig_list* held = ct_set_schemes(set);
  bool keys = NULL != held && 1 < held->len;
  for (size_t j = 0; keys && j < held->len; j++) {
    keys = v_str_eq(getp(held->items[j], "kind"), "apikey") || v_str_eq(getp(held->items[j], "kind"), "bearer");
  }
  return keys;
}

// Each record of a set of several schemes is asked of the chain by its own id.
static void sets_several(SetsSeen* seen) {
  voxgig_value* set = NULL;
  voxgig_list* all = ct_sets();
  // Records that meet as environment names are one variable there.
  for (size_t i = 0; NULL == set && NULL != all && i < all->len; i++) {
    if (keys_only(all->items[i]) && env_apart(all->items[i])) set = all->items[i];
  }
  if (NULL == set) {
    printf("SKIP [secrets]: no set of this SDK sends several schemes that each place a key\n");
    return;
  }
  const char* ids[CT_SET_IDS + 1];
  size_t n = set_ids(set, ids);
  char held[CT_SET_IDS][16];
  const char* values[CT_SET_IDS + 1];
  for (size_t i = 0; i < n; i++) {
    snprintf(held[i], sizeof(held[i]), "CHAINED0%zu", i);
    values[i] = held[i];
  }
  values[n] = NULL;
  Rec* r = rec_new();
  PNError* err = NULL;
  ProjectNameSDK* sdk = set_client(r, "http://api.test", set, v_map(), chained(ids, values), &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no client");
  if (NULL == sdk || !sent_ok(sdk, "/")) return;
  voxgig_list* schemes = ct_set_schemes(set);
  for (size_t s = 0; s < schemes->len; s++) {
    const char* each[7];
    slot_ids(schemes->items[s], each);
    size_t at = 0;
    for (size_t i = 0; i < n; i++) {
      if (NULL != each[0] && 0 == strcmp(ids[i], each[0])) at = i;
    }
    carried_is(r, api_call(r, 0), schemes->items[s], held[at], get_str(schemes->items[s], "name"));
  }
  seen->records += (int)n;
  seen->several++;
}

// feature.secrets.name is refused where the chosen set asks for several records.
static void sets_name_refused(void) {
  voxgig_value* set = NULL;
  voxgig_list* all = ct_sets();
  for (size_t i = 0; NULL == set && NULL != all && i < all->len; i++) {
    voxgig_list* held = ct_set_schemes(all->items[i]);
    if (NULL != held && 1 < held->len) set = all->items[i];
  }
  if (NULL == set) {
    printf("SKIP [secrets]: every set of this SDK holds one scheme\n");
    return;
  }
  const char* none[1] = { NULL };
  voxgig_value* fopts = chained(none, none);
  setp(fopts, "name", v_str("zzname"));
  PNError* err = NULL;
  ProjectNameSDK* sdk = set_client(rec_new(), "http://api.test", set, v_map(), fopts, &err);
  CHECK(NULL == sdk && NULL != err, "sets: a client naming one secret for a set of several schemes was made");
  if (NULL == err) return;
  CHECK_STR_EQ(err->code, "secrets_name", err->msg);
  char quoted[256];
  snprintf(quoted, sizeof(quoted), "'%s'", get_str(set, "name"));
  CHECK(NULL != strstr(err->msg, quoted), err->msg);
}

// A Basic set asks the chain for its user and its password by their ids.
static void sets_basic(SetsSeen* seen) {
  voxgig_value* set = lone_set("basic", NULL);
  if (NULL == set) {
    printf("SKIP [secrets]: no set of this SDK sends HTTP Basic alone\n");
    return;
  }
  voxgig_value* scheme = ct_set_schemes(set)->items[0];
  const char* ids[7];
  slot_ids(scheme, ids);
  const char* records[3] = { ids[0], ids[1], NULL };
  const char* values[3] = { "CHAINUSER01", "CHAINPASS01", NULL };
  Rec* r = rec_new();
  PNError* err = NULL;
  ProjectNameSDK* sdk = set_client(r, "http://api.test", set, v_map(), chained(records, values), &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no client");
  if (NULL == sdk || !sent_ok(sdk, "/")) return;
  char* pair = clean_base64("CHAINUSER01:CHAINPASS01");
  carried_is(r, api_call(r, 0), scheme, pair, "sets: the Basic pair the chain held");
  free(pair);
  seen->records += 2;
  seen->basic++;
}

// The signature a signing set's client sends in the one request it makes, its
// options and its feature's own given. Malloc'd; NULL where it sent none.
static char* signed_by(Rec* r, voxgig_value* set, const char* header, voxgig_value* given, voxgig_value* fopts) {
  int at = (int)voxgig_list_len(voxgig_as_list(r->calls));
  voxgig_value* feature = cmap(2, "hmac", cmap(1, "active", v_bool(true)), "secrets", fopts);
  if (v_is_map(getpath2(shared_config(), "feature", "test"))) {
    setp(feature, "test", cmap(1, "active", v_bool(false)));
  }
  voxgig_value* opts = cmap(6,
    "test", cmap(1, "active", v_bool(true)),
    "base", v_str("http://sign.test"),
    "path", cmap(2, "prefix", v_str(""), "suffix", v_str("")),
    "auth", cmap(1, "scheme", v_str(get_str(set, "name"))),
    "system", cmap(3, "fetch", vfn(live_fetch, r), "now", v_num(1664932648.0), "nonce", v_str("n0")),
    "feature", feature);
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(with_cred(given, opts)), &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no signing client");
  if (NULL == sdk) return NULL;
  PNError* derr = NULL;
  sdk_direct(sdk, cmap(2, "method", v_str("GET"), "path", v_str("/thing")), &derr);
  const char* sig = get_str(getp(call_fetchdef(r, at), "headers"), header);
  return NULL == sig ? NULL : strdup(sig);
}

// The signer asks the chain for its key by each record's id.
static void sets_signing(SetsSeen* seen) {
  voxgig_value* set = lone_set("hmac", NULL);
  if (NULL == set || !v_is_map(getpath2(shared_config(), "feature", "hmac"))) {
    printf("SKIP [secrets]: no set of this SDK signs alone with the hmac feature generated\n");
    return;
  }
  voxgig_value* scheme = ct_set_schemes(set)->items[0];
  const char* ids[7];
  slot_ids(scheme, ids);
  const char* named = get_str(getp(scheme, "hmac"), "header");
  char header[128];
  snprintf(header, sizeof(header), "%s", NULL == named ? "authorization" : named);
  for (char* c = header; '\0' != *c; c++) *c = (char)ascii_lower((unsigned char)*c);
  const char* records[3] = { ids[0], ids[1], NULL };
  const char* values[3] = { "SIGNID01", "SIGNSECRET01", NULL };
  Rec* r = rec_new();
  char* given = signed_by(r, set, header, holding(records, values), cmap(1, "active", v_bool(false)));
  char* from = signed_by(r, set, header, v_map(), chained(records, values));
  // With the exchange on, the set has no scheme to place a refreshed token: it
  // refreshes none, and its request goes out signed as before.
  voxgig_value* keyed = holding(records, values);
  setp(keyed, "refresh", v_str("REFRESH01"));
  char* exchanged = signed_by(r, set, header, keyed,
    cmap(2, "active", v_bool(true), "exchange", cmap(1, "active", v_bool(true))));
  CHECK(NULL != given && '\0' != given[0], "sets: the signer signed nothing with its key given");
  CHECK_STR_EQ(from, given, "sets: the signature from the chain's key");
  CHECK_STR_EQ(exchanged, given, "sets: with the exchange on, the signing set did not sign as without it");
  free(given);
  free(from);
  free(exchanged);
  int sent = (int)voxgig_list_len(voxgig_as_list(r->calls));
  int beside = 0;
  const char* const held[] = { "SIGNID01", "SIGNSECRET01", "ACCESS" };
  for (int i = 0; i < sent; i++) {
    voxgig_value* headers = getp(call_fetchdef(r, i), "headers");
    voxgig_map* hm = v_is_map(headers) ? voxgig_as_map(headers) : NULL;
    for (size_t k = 0; NULL != hm && k < hm->len; k++) {
      const char* name = hm->entries[k].key;
      const char* value = voxgig_is_string(hm->entries[k].value) ? voxgig_as_string(hm->entries[k].value) : "";
      bool credential_in = 0 == ascii_casecmp(name, "authorization");
      for (int s = 0; s < 3; s++) credential_in = credential_in || NULL != strstr(value, held[s]);
      if (!credential_in || 0 == ascii_casecmp(name, header)) continue;
      CHECK(false, name);
      beside++;
    }
  }
  CHECK_INT_EQ(sent, 3, "sets: one request of each signing client");
  printf("secrets: signed %d request(s) in %s, %d credential header(s) beside it\n", sent, header, beside);
  seen->records += 2;
  seen->signing++;
}

// The one request of a client of a set, with what the caller set under a scheme
// and a chain that holds these options.
static Rec* called(voxgig_value* set, voxgig_value* scheme, int w, const char** ids) {
  const char* values[CT_SET_IDS + 1] = { NULL };
  for (size_t i = 0; NULL != ids[i]; i++) values[i] = "CHAINED01";
  Rec* r = rec_new();
  PNError* err = NULL;
  ProjectNameSDK* sdk = set_client(r, "http://api.test", set, with_way(v_map(), scheme, "CALLER01", w),
    chained(ids, values), &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no client");
  if (NULL != sdk) operate(sdk, scheme, NULL);
  CHECK_INT_EQ(r->api, 1, sent_as(scheme));
  return r;
}

static void carries_callers(Rec* r, voxgig_value* scheme) {
  char* value = carried(r, api_call(r, 0), scheme);
  CHECK_STR_EQ(value, "CALLER01", sent_as(scheme));
  free(value);
}

// As the auth step has it for the options' own credentials: what the caller
// sets stands in for the scheme it names, and under the first set's name
// gives way to another set the chain resolves.
static void sets_beside(SetsSeen* seen) {
  voxgig_list* all = ct_sets();
  voxgig_list* first = NULL == all || 0 == all->len ? NULL : ct_set_schemes(all->items[0]);
  bool leaves = false;
  for (size_t i = 0; NULL != first && i < all->len; i++) {
    voxgig_value* set = all->items[i];
    voxgig_list* held = ct_set_schemes(set);
    bool raw = NULL != held && env_apart(set);
    for (size_t s = 0; raw && s < held->len; s++) raw = ct_kinded(held->items[s], RAW);
    if (!raw) continue;

    leaves = leaves || 1 < held->len;
    for (size_t s = 0; 1 < held->len && s < held->len; s++) {
      voxgig_value* scheme = held->items[s];
      const char* rest[CT_SET_IDS + 1];
      size_t n = 0;
      for (size_t o = 0; o < held->len; o++) {
        if (o != s) n += slot_ids(held->items[o], rest + n);
      }
      for (int w = 0; w < way_count(scheme); w++) {
        Rec* r = called(set, scheme, w, rest);
        carries_callers(r, scheme);
        for (size_t o = 0; o < held->len; o++) {
          if (o != s) carried_is(r, api_call(r, 0), held->items[o], "CHAINED01", sent_as(scheme));
        }
        seen->beside++;
      }
    }

    for (size_t s = 0; !shares_name(first, held) && s < first->len; s++) {
      voxgig_value* scheme = first->items[s];
      if (v_str_eq(getp(scheme, "kind"), "hmac")) continue;
      leaves = true;
      const char* ids[CT_SET_IDS + 1];
      const char* none[1] = { NULL };
      set_ids(set, ids);
      for (int w = 0; w < way_count(scheme); w++) {
        Rec* r = called(set, scheme, w, ids);
        char* value = carried(r, api_call(r, 0), scheme);
        CHECK(NULL == value, sent_as(scheme));
        free(value);
        seen->gave++;
        carries_callers(called(set, scheme, w, none), scheme);
        seen->alone++;
      }
    }
  }
  if (!leaves) printf("SKIP [secrets]: no set of this SDK leaves a name for the caller to set\n");
}

static bool exchanges(voxgig_value* scheme) {
  return v_is_map(getp(scheme, "exchange"));
}

static bool exchanges_refresh(voxgig_value* scheme) {
  return exchanges(scheme) && NULL != get_str(getp(scheme, "slot"), "refresh");
}

// A client scheme spends the caller's token first, then refreshes with its declared exchange.
static void sets_client(SetsSeen* seen) {
  voxgig_value* set = lone_set("client", exchanges);
  if (NULL == set) {
    printf("SKIP [secrets]: no set of this SDK sends a client credentials scheme with a declared exchange\n");
    return;
  }
  voxgig_value* scheme = ct_set_schemes(set)->items[0];
  voxgig_value* exchange = getp(scheme, "exchange");
  voxgig_value* slot = getp(scheme, "slot");
  char path[256];
  Rec* r = rec_new();
  r->script[0] = 401;
  r->tokenpath = token_path(exchange, path, sizeof(path));
  const char* records[4] = { get_str(slot, "token"), get_str(slot, "id"), get_str(slot, "secret"), NULL };
  const char* values[4] = { "CALLER01", "CLIENT01", "SECRET01", NULL };
  voxgig_value* fopts = cmap(3, "active", v_bool(true), "providers", v_list(),
    "exchange", cmap(1, "active", v_bool(true)));
  PNError* err = NULL;
  ProjectNameSDK* sdk = set_client(r, "http://grant.test/api", set, holding(records, values), fopts, &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no client");
  if (NULL == sdk || !sent_ok(sdk, "/thing")) return;
  CHECK_INT_EQ(r->api, 2, "sets: the refused request and its retry");
  carried_is(r, api_call(r, 0), scheme, "CALLER01", "sets: the caller's token went first");
  carried_is(r, api_call(r, 1), scheme, "ACCESS01", "sets: the retry carried the refreshed token");
  CHECK_INT_EQ(r->token, 1, "sets: one refresh, on the refusal");
  int at = token_call(r);
  voxgig_value* refreshed = getp(voxgig_getelem(r->calls, v_int(at), voxgig_new_undef()), "fetchdef");
  const char* url = get_str(exchange, "url");
  if (NULL != url) {
    CHECK_STR_EQ(get_str(voxgig_getelem(r->calls, v_int(at), voxgig_new_undef()), "url"), url,
                 "sets: refreshed where the scheme declares");
  }
  const char* body = get_str(refreshed, "body");
  CHECK(NULL != body && 0 == strncmp(body, "grant_type=client_credentials", 29), NULL == body ? "(no body)" : body);
  char* pair = clean_base64("CLIENT01:SECRET01");
  char authz[128];
  snprintf(authz, sizeof(authz), "Basic %s", pair);
  free(pair);
  CHECK_STR_EQ(get_str(getp(refreshed, "headers"), "authorization"), authz, "sets: the client's own Basic pair");
  seen->first++;
}

// The refresh token a refresh set's exchange sent, the chain holding these records.
// Malloc'd; NULL where it sent none.
static char* refreshed_with(voxgig_value* set, const char** records, const char** values) {
  voxgig_value* scheme = ct_set_schemes(set)->items[0];
  voxgig_value* exchange = getp(scheme, "exchange");
  char path[256];
  Rec* r = rec_new();
  r->script[0] = 401;
  r->tokenpath = token_path(exchange, path, sizeof(path));
  voxgig_value* fopts = chained(records, values);
  setp(fopts, "exchange", cmap(1, "active", v_bool(true)));
  const char* token[2] = { get_str(getp(scheme, "slot"), "token"), NULL };
  const char* caller[2] = { "CALLER01", NULL };
  PNError* err = NULL;
  ProjectNameSDK* sdk = set_client(r, "http://grant.test/api", set, holding(token, caller), fopts, &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no client");
  if (NULL == sdk || !sent_ok(sdk, "/thing")) return NULL;
  CHECK_INT_EQ(r->api, 2, "sets: the refused request and its retry");
  carried_is(r, api_call(r, 0), scheme, "CALLER01", "sets: the caller's token went first");
  carried_is(r, api_call(r, 1), scheme, "ACCESS01", "sets: the retry carried the refreshed token");
  CHECK_INT_EQ(r->token, 1, "sets: one refresh, on the refusal");
  const char* field = get_str(exchange, "request");
  const char* body = get_str(getp(voxgig_getelem(r->calls, v_int(token_call(r)), voxgig_new_undef()),
                                  "fetchdef"), "body");
  const char* sent = NULL == body ? NULL : get_str(json_parse(body), NULL == field ? "refresh_token" : field);
  return NULL == sent ? NULL : strdup(sent);
}

// A refresh scheme asks the chain for its refresh token by that record's id,
// and where the chain holds it under the credential's name alone, as 5.1.0
// asked for it, the exchange still finds it.
static void sets_refresh(SetsSeen* seen) {
  voxgig_value* set = lone_set("refresh", exchanges_refresh);
  if (NULL == set) {
    printf("SKIP [secrets]: no set of this SDK sends a refresh scheme with a declared exchange\n");
    return;
  }
  voxgig_value* slot = getp(ct_set_schemes(set)->items[0], "slot");
  const char* both[3] = { get_str(slot, "refresh"), get_str(slot, "token"), NULL };
  const char* held[3] = { "CHAINREFRESH01", "WRONGREFRESH01", NULL };
  char* sent = refreshed_with(set, both, held);
  CHECK_STR_EQ(sent, "CHAINREFRESH01", "sets: the refresh token asked for by its own id");
  free(sent);
  seen->refresh++;
  const char* named[2] = { get_str(slot, "token"), NULL };
  const char* old[2] = { "OLDREFRESH01", NULL };
  sent = refreshed_with(set, named, old);
  CHECK_STR_EQ(sent, "OLDREFRESH01", "sets: the refresh token asked for by the credential's name");
  free(sent);
  seen->credname++;
}

// Each value given in code reaches its own scheme where records meet as
// environment names.
static void sets_given(SetsSeen* seen) {
  voxgig_value* set = NULL;
  voxgig_list* all = ct_sets();
  for (size_t i = 0; NULL == set && NULL != all && i < all->len; i++) {
    if (keys_only(all->items[i]) && !env_apart(all->items[i])) set = all->items[i];
  }
  if (NULL == set) {
    printf("SKIP [secrets]: no set of this SDK sends two keys whose records meet as environment names\n");
    return;
  }
  const char* ids[CT_SET_IDS + 1];
  size_t n = set_ids(set, ids);
  char held[CT_SET_IDS][16];
  const char* values[CT_SET_IDS + 1];
  for (size_t i = 0; i < n; i++) {
    snprintf(held[i], sizeof(held[i]), "GIVEN0%zu", i);
    values[i] = held[i];
  }
  values[n] = NULL;
  Rec* r = rec_new();
  PNError* err = NULL;
  voxgig_value* fopts = cmap(2, "active", v_bool(true), "providers", v_list());
  ProjectNameSDK* sdk = set_client(r, "http://api.test", set, holding(ids, values), fopts, &err);
  CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no client");
  if (NULL == sdk || !sent_ok(sdk, "/")) return;
  voxgig_list* schemes = ct_set_schemes(set);
  for (size_t s = 0; s < schemes->len; s++) {
    const char* each[7];
    slot_ids(schemes->items[s], each);
    size_t at = 0;
    for (size_t i = 0; i < n; i++) {
      if (NULL != each[0] && 0 == strcmp(ids[i], each[0])) at = i;
    }
    carried_is(r, api_call(r, 0), schemes->items[s], held[at], get_str(schemes->items[s], "name"));
  }
  seen->given += (int)n;
}

// One field of a form body, decoded. Malloc'd; NULL where the body has none.
static char* form_value(const char* body, const char* key) {
  if (NULL == body) return NULL;
  size_t n = strlen(body);
  char* query = (char*)malloc(n + 2);
  query[0] = '?';
  for (size_t i = 0; i <= n; i++) query[i + 1] = '+' == body[i] ? ' ' : body[i];
  char* found = found_at(query, NULL, "query", key);
  free(query);
  return found;
}

// Each client scheme asks for its token with the scope its own exchange declares.
static void sets_scope(SetsSeen* seen) {
  voxgig_list* all = ct_sets();
  int found = 0;
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_value* set = all->items[i];
    voxgig_list* held = ct_set_schemes(set);
    voxgig_value* scheme = NULL != held && 1 == held->len ? held->items[0] : NULL;
    if (NULL == scheme || !v_str_eq(getp(scheme, "kind"), "client")) continue;
    voxgig_value* exchange = getp(scheme, "exchange");
    const char* declared = get_str(exchange, "scope");
    if (NULL == declared || '\0' == declared[0]) continue;
    found++;
    voxgig_value* slot = getp(scheme, "slot");
    char path[256];
    Rec* r = rec_new();
    r->tokenpath = token_path(exchange, path, sizeof(path));
    const char* records[3] = { get_str(slot, "id"), get_str(slot, "secret"), NULL };
    const char* values[3] = { "CLIENT01", "SECRET01", NULL };
    voxgig_value* fopts = cmap(3, "active", v_bool(true), "providers", v_list(),
      "exchange", cmap(1, "active", v_bool(true)));
    PNError* err = NULL;
    ProjectNameSDK* sdk = set_client(r, "http://grant.test/api", set, holding(records, values), fopts, &err);
    CHECK(NULL != sdk, NULL != err ? err->msg : "sets: no client");
    if (NULL == sdk || !sent_ok(sdk, "/thing")) continue;
    CHECK_INT_EQ(r->token, 1, "sets: one refresh");
    const char* body = get_str(call_fetchdef(r, token_call(r)), "body");
    char* scope = form_value(body, "scope");
    CHECK_STR_EQ(scope, declared, NULL == body ? "(no body)" : body);
    free(scope);
    seen->scope++;
  }
  if (0 == found) {
    printf("SKIP [secrets]: no set of this SDK sends a client scheme whose exchange declares a scope\n");
  }
}

// A set the chain resolves in part is asked again on the next request.
static void sets_again(SetsSeen* seen) {
  voxgig_list* all = ct_sets();
  int found = 0;
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_value* set = all->items[i];
    voxgig_list* held = ct_set_schemes(set);
    voxgig_value* refresher = NULL;
    voxgig_value* key = NULL;
    bool refreshes = false;
    for (size_t s = 0; NULL != held && 2 == held->len && s < held->len; s++) {
      voxgig_value* scheme = held->items[s];
      if (ct_kinded(scheme, REFRESHING)) {
        refreshes = refreshes || exchanges(scheme);
        if (NULL == refresher) refresher = scheme;
      }
      if (ct_kinded(scheme, RAW) && NULL == key) key = scheme;
    }
    if (!refreshes || NULL == key) continue;
    found++;
    const char* name = get_str(set, "name");
    voxgig_value* slot = getp(refresher, "slot");
    bool client = v_str_eq(getp(refresher, "kind"), "client");
    const char* records[3] = {
      client ? get_str(slot, "id") : get_str(slot, "refresh"), client ? get_str(slot, "secret") : NULL, NULL };
    const char* values[3] = { client ? "CLIENT01" : "REFRESH01", client ? "SECRET01" : NULL, NULL };
    // No environment here, as in the rest of this suite: a provider whose
    // value changes between the requests stands in for it.
    const char* each[7];
    slot_ids(key, each);
    Custom* late = custom_new(NULL, 0);
    late->want = each[0];
    char path[256];
    Rec* r = rec_new();
    r->tokenpath = token_path(getp(refresher, "exchange"), path, sizeof(path));
    voxgig_value* fopts = cmap(3, "active", v_bool(true), "providers", clist(1, custom_spec(late, NULL)),
      "exchange", cmap(1, "active", v_bool(true)));
    PNError* err = NULL;
    ProjectNameSDK* sdk = set_client(r, "http://grant.test/api", set, holding(records, values), fopts, &err);
    CHECK(NULL != sdk, NULL != err ? err->msg : name);
    if (NULL == sdk || !sent_ok(sdk, "/one")) continue;
    late->value = "LATEKEY01";
    if (!sent_ok(sdk, "/two")) continue;
    CHECK_INT_EQ(r->api, 2, name);
    char* first = carried(r, api_call(r, 0), key);
    CHECK(NULL == first, NULL == first ? name : first);
    free(first);
    carried_is(r, api_call(r, 1), key, "LATEKEY01", name);
    carried_is(r, api_call(r, 1), refresher, "ACCESS01", name);
    seen->again++;
  }
  if (0 == found) {
    printf("SKIP [secrets]: no set of this SDK sends a key beside a scheme that refreshes its token\n");
  }
}

static void t_sets(void) {
  SetsSeen seen;
  memset(&seen, 0, sizeof(seen));
  sets_several(&seen);
  sets_name_refused();
  sets_basic(&seen);
  sets_signing(&seen);
  sets_beside(&seen);
  sets_client(&seen);
  sets_refresh(&seen);
  sets_given(&seen);
  sets_scope(&seen);
  sets_again(&seen);
  printf("secrets: sets asked the chain for %d record(s) of %d set(s) of several schemes, %d Basic set(s) and "
         "%d signing set(s), and spent the caller's token first in %d client set(s)\n",
         seen.records, seen.several, seen.basic, seen.signing, seen.first);
  printf("secrets: refresh sets asked the chain for the refresh token by its own id in %d set(s), and by the "
         "credential's name where that held none in %d\n",
         seen.refresh, seen.credname);
  printf("secrets: %d value(s) given in code reached their own scheme, %d token request(s) carried their "
         "scheme's scope, and %d set(s) resolved in part were asked again\n",
         seen.given, seen.scope, seen.again);
  printf("secrets: the caller's credential went out beside %d set(s) resolved in part, gave way to %d other set(s), "
         "and went out for %d that resolved none\n",
         seen.beside, seen.gave, seen.alone);
}

int main(void) {
  // Read from the config, never from a probe: an SDK whose config declares no
  // auth places no credential, and these tests assert on the one it places.
  if (!voxgig_is_map(getp(at_home(getp(shared_config(), "options")), "auth"))) {
    printf("SKIP [secrets]: this SDK's config declares no auth, so it places no credential\n");
    RUN(t_auth_off);
    TEST_SUMMARY("secrets");
  }

  // Where the API's scheme signs, each client is pinned to one placing a key.
  if (NULL == keyed(v_map(), PLACING)) {
    printf("SKIP [secrets]: %s\n", UNKEYED);
  }
  else {
    RUN(t_inactive_credential_as_before);
    RUN(t_inactive_no_credential_no_header);
    RUN(t_credential_wins_over_chain);
    RUN(t_omitted_credential_defers);
    RUN(t_empty_credential_defers);
    RUN(t_resolved_key_paired);
    RUN(t_auth_off_suppresses);
    RUN(t_custom_provider_verbatim);
    RUN(t_miss_everywhere_no_header);
    RUN(t_provider_error_fails_direct);
    RUN(t_provider_error_fails_graphql);
    RUN(t_provider_error_fails_entity_op);
    RUN(t_recovers_after_transient_failure);
    RUN(t_cache_false_asks_every_time);
    RUN(t_cache_false_miss_retracts);
    RUN(t_secret_name_configurable);
    RUN(t_sekreto_is_live);
    RUN(t_unknown_kind_refused);
    RUN(t_malformed_entry_never_dropped);
    RUN(t_selected_kinds_in_vocabulary);
    RUN(t_raw_paths_get_chain_credential);
    RUN(t_exchange_refreshes_and_carries);
    RUN(t_exchange_reads_a_text_past_a_byte_order_mark);
    RUN(t_exchange_explicit_refresh_wins);
    RUN(t_exchange_one_refresh_many_requests);
    RUN(t_exchange_401_refreshes_and_retries);
    RUN(t_exchange_refused_stream);
    RUN(t_refusal_reads_bare);
    RUN(t_what_a_call_passes_itself_goes_out_as_passed);
    RUN(t_what_the_client_sets_gives_way_to_a_credential_alone);
    RUN(t_exchange_retry_paired);
    RUN(t_exchange_retry_as_prepare_auth);
    RUN(t_exchange_renews_on_expiry);
    RUN(t_exchange_new_refresh_token_sent_next);
    RUN(t_exchange_url);
    RUN(t_exchange_retry_once_not_loop);
    RUN(t_exchange_other_status_not_expiry);
    RUN(t_exchange_statuses_configurable);
    RUN(t_exchange_fields_configurable);
    RUN(t_exchange_explicit_credential_spent_first);
    RUN(t_exchange_expired_credential_falls_through);
    RUN(t_exchange_no_refresh_is_error);
    RUN(t_exchange_failing_endpoint_surfaces_refusal);
    RUN(t_exchange_auth_off_suppresses);
    RUN(t_exchange_off_leaves_feature_as_before);
    RUN(t_exchange_test_mode_refreshes_nothing);
    RUN(t_exchange_redirect_refused);
    RUN(t_exchange_redirect_same_origin);
    RUN(t_exchange_redirect_query_supplied);
    RUN(t_exchange_answers_let_go);
    RUN(t_exchange_unread_answer_let_go);
    RUN(t_exchange_client_credentials);
    RUN(t_sets);
  }
  RUN(t_auth_off);

  // The generator's runtime lane reads this line: a suite that RAN fewer
  // cases than it declares was trimmed, not passed.
  printf("secrets: ran %d case(s)\n", CASES);
  TEST_SUMMARY("secrets");
}
