// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

#include "ctest.h"

#include <ctype.h>
#include <stdlib.h>
#include <strings.h>

static ProjectNameSDK* CLIENT = NULL;

static voxgig_value* construct_config(void) {
  return cmap(5,
    "main", cmap(1, "name", v_str("Probe")),
    "feature", cmap(2, "secrets", v_map(), "test", v_map()),
    "options", at_path(cmap(2,
      "base", v_str("https://{region}.api.example.test"),
      "server", cmap(1, "region", v_str("eu")))),
    "servers", clist(2,
      cmap(3, "name", v_str("production"), "url", v_str("https://{region}.api.example.test"),
        "variables", cmap(1, "region", v_str("eu"))),
      cmap(2, "name", v_str("sandbox"), "url", v_str("https://sandbox.example.test"))),
    "credential", clist(2, v_str(path_of("apikey")), v_str(path_of("secret"))));
}

static voxgig_value* construct(voxgig_value* options, PNError** err) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.client = CLIENT;
  cs.utility = sdk_get_utility(CLIENT);
  cs.options = at_path(options);
  cs.config = construct_config();
  Context* ctx = make_context_util(cs, NULL);
  voxgig_value* opts = make_options_util(ctx, err);
  return NULL == opts ? NULL : at_home(opts);
}

// How a refusal names the opt-out, `auth: null` where the model sets auth.
static char* auth_off(void) {
  char* path = path_of("auth");
  char* out = strdup("v_null()");
  for (char* end = path + strlen(path); end > path;) {
    char* start = end;
    while (start > path && '.' != start[-1]) start--;
    size_t len = strlen(out) + (size_t)(end - start) + 16;
    char* next = (char*)malloc(len);
    snprintf(next, len, "cmap(1, \"%.*s\", %s)", (int)(end - start), start, out);
    free(out);
    out = next;
    end = start > path ? start - 1 : path;
  }
  free(path);
  return out;
}

static void refused(voxgig_value* options, const char* code, const char* word, const char* msg) {
  PNError* err = NULL;
  voxgig_value* opts = construct(options, &err);
  CHECK(NULL == opts, msg);
  CHECK(NULL != err && 0 == strcmp(err->code, code), msg);
  CHECK(NULL == word || (NULL != err && NULL != strstr(err->msg, word)), msg);
}

static void constructs(voxgig_value* options, const char* msg) {
  PNError* err = NULL;
  CHECK(NULL != construct(options, &err) && NULL == err, msg);
}

static const char* base_of(voxgig_value* options) {
  voxgig_value* opts = construct(options, NULL);
  return NULL == opts ? NULL : get_str(opts, "base");
}

// A base of its own, so the client takes the first scheme, not a server's.
#define KEYLESS_BASE "https://keyless.example.test"

static int KEYLESS_SENT = 0;
static char* KEYLESS_URL = NULL;
static voxgig_value* KEYLESS_HEADERS = NULL;

// Records the request, args = [url, fetchdef], and answers 200.
static voxgig_value* keyless_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_list* al = v_is_list(args) ? voxgig_as_list(args) : NULL;
  KEYLESS_SENT++;
  if (NULL != al && 2 <= al->len) {
    free(KEYLESS_URL);
    KEYLESS_URL = strdup(voxgig_is_string(al->items[0]) ? voxgig_as_string(al->items[0]) : "");
    KEYLESS_HEADERS = v_clone(getp(al->items[1], "headers"));
  }
  return cmap(4,
    "status", v_num(200),
    "statusText", v_str("OK"),
    "headers", cmap(1, "content-type", v_str("application/json")),
    "json", json_thunk(v_map()));
}

// A value that begins with the word basic or bearer, in any case.
static bool keyless_prefixed(const char* value) {
  const char* words[] = {"basic", "bearer"};
  for (int w = 0; w < 2; w++) {
    size_t n = strlen(words[w]);
    char next = 0 == strncasecmp(value, words[w], n) ? value[n] : 'x';
    if ('\0' == next || !(isalnum((unsigned char)next) || '_' == next)) return true;
  }
  return false;
}

static bool keyless_query_has(const char* url, const char* name) {
  const char* at = NULL == url ? NULL : strchr(url, '?');
  size_t n = strlen(name);
  while (NULL != at) {
    at++;
    if (0 == strncmp(at, name, n) && ('=' == at[n] || '&' == at[n] || '\0' == at[n])) return true;
    at = strchr(at, '&');
  }
  return false;
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
static void keyless(void) {
  int fails = CT_FAILS;
  char msg[512];
  voxgig_value* config = make_config();
  voxgig_value* options = at_home(getp(config, "options"));
  voxgig_value* schemes = getp(config, "schemes");
  voxgig_value* scheme = v_is_list(schemes) && 0 < voxgig_as_list(schemes)->len
    ? voxgig_as_list(schemes)->items[0] : NULL;
  voxgig_value* credential = NULL != scheme && v_is_list(getp(scheme, "credential"))
    ? getp(scheme, "credential") : getp(config, "credential");
  voxgig_value* auth = NULL != scheme && v_is_map(getp(scheme, "auth"))
    ? getp(scheme, "auth") : getp(options, "auth");
  const char* kind = NULL == scheme ? NULL : get_str(scheme, "kind");
  if (NULL != kind && 0 == strcmp(kind, "hmac")) {
    printf("keyless: skipped, the first scheme signs, which the hmac feature does\n");
    return;
  }
  const char* apikey = get_str(options, "apikey");
  const char* secret = get_str(options, "secret");
  if ((NULL != apikey && '\0' != apikey[0]) || (NULL != secret && '\0' != secret[0])) {
    printf("keyless: skipped, this SDK's config sets a credential\n");
    return;
  }

  voxgig_value* opts = at_path(cmap(2,
    "base", v_str(KEYLESS_BASE),
    "system", cmap(1, "fetch", vfn(keyless_fetch, NULL))));
  PNError* err = NULL;

  voxgig_list* names = v_is_list(credential) ? voxgig_as_list(credential) : NULL;
  if (NULL != names && 0 < names->len) {
    ProjectNameSDK* refused_client = projectname_sdk_new(opts, &err);
    CHECK(NULL == refused_client, "keyless: a client built without its credential is refused");
    CHECK(NULL != err && 0 == strcmp(err->code, "auth_required"), "keyless: the refusal is auth_required");
    char line[512] = "keyless: refused without ";
    for (size_t i = 0; i < names->len; i++) {
      const char* name = voxgig_is_string(names->items[i]) ? voxgig_as_string(names->items[i]) : "";
      snprintf(msg, sizeof(msg), "keyless: the refusal names %s", name);
      CHECK(NULL != err && NULL != strstr(err->msg, name), msg);
      if (0 < i) strncat(line, ", ", sizeof(line) - strlen(line) - 1);
      strncat(line, name, sizeof(line) - strlen(line) - 1);
    }
    char* off = auth_off();
    CHECK(NULL != err && NULL != strstr(err->msg, off), "keyless: the refusal names the opt-out");
    free(off);
    CHECK_INT_EQ(KEYLESS_SENT, 0, "keyless: a refused client sends nothing");
    if (fails == CT_FAILS) printf("%s\n", line);
    return;
  }

  ProjectNameSDK* client = projectname_sdk_new(opts, &err);
  CHECK(NULL != client && NULL == err, "keyless: a client built without a credential is created");
  if (NULL == client) return;
  voxgig_value* res = sdk_direct(client, cmap(2, "path", v_str("/keyless"), "method", v_str("GET")), &err);
  voxgig_value* okv = getp(res, "ok");
  CHECK(NULL == err && voxgig_is_bool(okv) && voxgig_as_bool(okv), "keyless: the request succeeds");
  CHECK_INT_EQ(KEYLESS_SENT, 1, "keyless: one request");
  if (1 != KEYLESS_SENT) return;

  const char* name = NULL == auth ? NULL : get_str(auth, "name");
  const char* where = NULL == auth ? NULL : get_str(auth, "in");
  if (NULL == where || '\0' == where[0]) where = "header";
  bool named = NULL != name && '\0' != name[0];
  voxgig_map* hm = v_is_map(KEYLESS_HEADERS) ? voxgig_as_map(KEYLESS_HEADERS) : NULL;
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    const char* header = hm->entries[i].key;
    voxgig_value* value = hm->entries[i].value;
    snprintf(msg, sizeof(msg), "keyless: the header %s was sent", header);
    CHECK(!(0 == strcasecmp(header, "authorization") || 0 == strcasecmp(header, "cookie") ||
      (0 == strcmp(where, "header") && named && 0 == strcasecmp(header, name))), msg);
    snprintf(msg, sizeof(msg), "keyless: the header %s carries a credential", header);
    CHECK(!(voxgig_is_string(value) && keyless_prefixed(voxgig_as_string(value))), msg);
  }
  if (0 == strcmp(where, "query") && named) {
    CHECK(!keyless_query_has(KEYLESS_URL, name), "keyless: the credential parameter was sent");
  }
  if (fails == CT_FAILS) printf("keyless: sent 1 request, no credential\n");
}

static voxgig_value* KEYLESS_401_HEADERS = NULL;

// Answers every request 401, with a JSON body of {}, and keeps the headers
// it was given.
static voxgig_value* keyless_401_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_list* al = v_is_list(args) ? voxgig_as_list(args) : NULL;
  KEYLESS_401_HEADERS = NULL != al && 2 <= al->len ? v_clone(getp(al->items[1], "headers")) : NULL;
  return cmap(4,
    "status", v_num(401),
    "statusText", v_str("Unauthorized"),
    "headers", cmap(1, "content-type", v_str("application/json")),
    "json", json_thunk(v_map()));
}

// The error message a client built with the extra options gets, its request
// answered 401 through the steps an operation takes from its point to its
// response. Malloc'd; NULL when a step fails.
static char* keyless_answer(voxgig_value* extra) {
  voxgig_value* opts = cmap(2,
    "base", v_str(KEYLESS_BASE),
    "system", cmap(1, "fetch", vfn(keyless_401_fetch, NULL)));
  voxgig_map* em = voxgig_as_map(extra);
  for (size_t i = 0; i < em->len; i++) {
    setp(opts, em->entries[i].key, voxgig_retain(em->entries[i].value));
  }
  PNError* err = NULL;
  ProjectNameSDK* client = projectname_sdk_new(at_path(opts), &err);
  CHECK(NULL != client && NULL == err, "keyless 401: the client is created");
  if (NULL == client) return NULL;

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
  if (NULL == make_spec_util(ctx, &err) || NULL == make_request_util(ctx, &err) ||
      NULL == make_response_util(ctx, &err)) {
    CHECK(false, NULL == err ? "keyless 401: a step failed" : err->msg);
    return NULL;
  }
  PNError* rerr = NULL == ctx->result ? NULL : ctx->result->err;
  CHECK(NULL != rerr && 0 == strcmp(rerr->code, "request_status"), "keyless 401: the error is request_status");
  CHECK(NULL != ctx->result && 401 == ctx->result->status, "keyless 401: the status is 401");
  return NULL == rerr ? NULL : strdup(rerr->msg);
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
static void keyless_401(void) {
  int fails = CT_FAILS;
  voxgig_value* config = make_config();
  voxgig_value* options = at_home(getp(config, "options"));
  voxgig_value* schemes = getp(config, "schemes");
  voxgig_value* scheme = v_is_list(schemes) && 0 < voxgig_as_list(schemes)->len
    ? voxgig_as_list(schemes)->items[0] : NULL;
  voxgig_value* credential = NULL != scheme && v_is_list(getp(scheme, "credential"))
    ? getp(scheme, "credential") : getp(config, "credential");
  voxgig_value* needs = NULL != scheme && v_is_list(getp(scheme, "needs"))
    ? getp(scheme, "needs") : getp(config, "needs");
  const char* kind = NULL == scheme ? NULL : get_str(scheme, "kind");
  if (NULL != kind && 0 == strcmp(kind, "hmac")) {
    printf("keyless: skipped, the first scheme signs, which the hmac feature does\n");
    return;
  }
  const char* apikey = get_str(options, "apikey");
  const char* secret = get_str(options, "secret");
  if ((NULL != apikey && '\0' != apikey[0]) || (NULL != secret && '\0' != secret[0])) {
    printf("keyless: skipped, this SDK's config sets a credential\n");
    return;
  }

  voxgig_list* nl = v_is_list(needs) ? voxgig_as_list(needs) : NULL;
  size_t nn = NULL == nl ? 0 : nl->len;
  size_t ncred = v_is_list(credential) ? voxgig_as_list(credential)->len : 0;
  char named[512] = "";
  for (size_t i = 0; i < nn; i++) {
    if (0 < i) strncat(named, " and ", sizeof(named) - strlen(named) - 1);
    const char* name = voxgig_is_string(nl->items[i]) ? voxgig_as_string(nl->items[i]) : "";
    strncat(named, name, sizeof(named) - strlen(named) - 1);
  }
  const char* bare = "request: 401: Unauthorized";
  char want[1024];

  if (0 == ncred) {
    if (0 == nn) {
      snprintf(want, sizeof(want), "%s", bare);
    } else {
      snprintf(want, sizeof(want), "%s: the %s %s not set", bare, named, 1 < nn ? "options are" : "option is");
    }
    char* got = keyless_answer(v_map());
    CHECK_STR_EQ(got, want, "keyless 401: the keyless client's error");
    free(got);
    if (fails != CT_FAILS) return;
    printf("keyless: 401 names %s\n", 0 == nn ? "no option" : named);
    if (1 < nn) {
      // Only the options the client has not set are named.
      voxgig_value* only = v_map();
      char others[512] = "";
      for (size_t i = 1; i < nn; i++) {
        const char* other = voxgig_is_string(nl->items[i]) ? voxgig_as_string(nl->items[i]) : "";
        if (1 < i) strncat(others, " and ", sizeof(others) - strlen(others) - 1);
        strncat(others, other, sizeof(others) - strlen(others) - 1);
        option_place(only, home_of(other), v_str("k1"));
      }
      const char* first = voxgig_is_string(nl->items[0]) ? voxgig_as_string(nl->items[0]) : "";
      snprintf(want, sizeof(want), "%s: the %s option is not set", bare, first);
      char* one = keyless_answer(only);
      CHECK_STR_EQ(one, want, "keyless 401: the error names only the options not set");
      free(one);
      if (fails != CT_FAILS) return;
      printf("keyless: 401 with %s set names %s\n", others, first);
    }
  }
  if (0 < nn) {
    snprintf(want, sizeof(want), "%s: auth is switched off for this client", bare);
    char* got = keyless_answer(cmap(1, "auth", v_null()));
    CHECK_STR_EQ(got, want, "keyless 401: the error with auth off");
    free(got);
    if (fails != CT_FAILS) return;
    printf("keyless: 401 with auth off says so\n");
  }
  voxgig_value* keyed_opts = v_map();
  for (size_t i = 0; i < (0 < nn ? nn : 1); i++) {
    const char* name = 0 == nn ? "apikey"
      : voxgig_is_string(nl->items[i]) ? voxgig_as_string(nl->items[i]) : "";
    option_place(keyed_opts, 0 == nn ? name : home_of(name), v_str("k1"));
  }
  char* keyed = keyless_answer(keyed_opts);
  CHECK_STR_EQ(keyed, bare, "keyless 401: the error with a credential");
  if (fails == CT_FAILS) printf("keyless: 401 with a credential reads %s\n", keyed);
  free(keyed);
  if (0 < ncred || fails != CT_FAILS) return;

  // The caller's own header under the scheme's name, its first letter upper
  // case: where it went out, the refusal names no option.
  voxgig_value* auth = NULL != scheme && v_is_map(getp(scheme, "auth"))
    ? getp(scheme, "auth") : getp(options, "auth");
  const char* name = NULL == auth ? NULL : get_str(auth, "name");
  const char* where = NULL == auth ? NULL : get_str(auth, "in");
  // The config omits the name where it is the default.
  if ((NULL == name || '\0' == name[0]) && 0 < nn) name = "authorization";
  if (!(NULL == where || '\0' == where[0] || 0 == strcmp(where, "header")) || NULL == name || '\0' == name[0]) {
    printf("keyless: 401 with the caller's own header: none, the scheme places no header\n");
    return;
  }
  char own[256];
  snprintf(own, sizeof(own), "%s", name);
  for (size_t i = 0; '\0' != own[i]; i++) own[i] = (char)tolower((unsigned char)own[i]);
  own[0] = (char)toupper((unsigned char)own[0]);
  char prefix[256];
  snprintf(prefix, sizeof(prefix), "%s: ", bare);
  int sent = 0, read = 0, removed = 0;
  for (int off = 0; off < 2; off++) {
    voxgig_value* extra = cmap(1, "headers", cmap(1, own, v_str("OWN01")));
    if (off) setp(extra, "auth", v_null());
    char* said = keyless_answer(extra);
    bool went = false;
    voxgig_map* hm = v_is_map(KEYLESS_401_HEADERS) ? voxgig_as_map(KEYLESS_401_HEADERS) : NULL;
    for (size_t i = 0; NULL != hm && i < hm->len; i++) {
      voxgig_value* value = hm->entries[i].value;
      if (0 == strcasecmp(hm->entries[i].key, name) && voxgig_is_string(value) &&
          0 == strcmp(voxgig_as_string(value), "OWN01")) went = true;
    }
    if (went) {
      sent++;
      CHECK_STR_EQ(said, bare, "keyless 401: the caller's own header went out, so the refusal reads bare");
      if (NULL != said && 0 == strcmp(said, bare)) read++;
    } else {
      removed++;
      CHECK(0 == nn || (NULL != said && 0 == strncmp(said, prefix, strlen(prefix))),
        NULL == said ? "keyless 401: no message" : said);
    }
    free(said);
  }
  if (fails != CT_FAILS) return;
  if (0 < removed) {
    printf("keyless: 401 with the caller's own header: sent %d, bare %d, removed %d\n", sent, read, removed);
  } else {
    printf("keyless: 401 with the caller's own header: sent %d, bare %d\n", sent, read);
  }
}

// A path inside another option's earlier or retired path is refused as that one.
static bool covered(const char* path) {
  size_t len = strlen(path);
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    for (size_t w = 0; NULL != e->was && NULL != e->was[w]; w++) {
      size_t n = strlen(e->was[w]);
      if (n < len && 0 == strncmp(path, e->was[w], n) && '.' == path[n]) return true;
    }
    size_t n = strlen(e->path);
    if (NULL != e->retired && n < len && 0 == strncmp(path, e->path, n) && '.' == path[n]) {
      return true;
    }
  }
  return false;
}

// Where the model moves an option, its earlier path is refused, naming where
// it is set now; a retired option is refused; the first required one, unset,
// is refused outside test mode.
static void option_refusals(void) {
  int fails = CT_FAILS;
  int moved = 0, retired = 0, required = 0;
  char want[512];
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    for (size_t w = 0; NULL != e->was && NULL != e->was[w]; w++) {
      if (covered(e->was[w])) continue;
      voxgig_value* opts = v_map();
      option_place(opts, e->was[w], v_str("x"));
      PNError* err = NULL;
      CHECK(NULL == projectname_sdk_new(opts, &err), "refusals: an earlier path constructs");
      snprintf(want, sizeof(want), "the %s option has moved: set %s instead", e->was[w], e->path);
      CHECK(NULL != err && 0 == strcmp(err->code, "option_moved") && NULL != strstr(err->msg, want), want);
      moved++;
    }
    if (NULL != e->retired && !covered(e->path)) {
      voxgig_value* opts = v_map();
      option_place(opts, e->path, v_list());
      PNError* err = NULL;
      CHECK(NULL == projectname_sdk_new(opts, &err), "refusals: a retired option constructs");
      snprintf(want, sizeof(want), "the %s option is retired%s%s", e->path,
        '\0' == e->retired[0] ? "" : ": ", e->retired);
      CHECK(NULL != err && 0 == strcmp(err->code, "option_retired") && NULL != strstr(err->msg, want), want);
      retired++;
    }
    if (e->required && 0 == required) {
      PNError* err = NULL;
      CHECK(NULL == projectname_sdk_new(v_map(), &err), "refusals: a required option unset constructs");
      snprintf(want, sizeof(want), "the %s option is required", e->path);
      CHECK(NULL != err && 0 == strcmp(err->code, "option_required") && NULL != strstr(err->msg, want), want);
      CHECK(NULL != test_sdk(NULL, NULL), "refusals: a required option unset refuses a test client");
      required++;
    }
  }
  if (fails == CT_FAILS) {
    printf("refusals: %d moved, %d retired, %d required\n", moved, retired, required);
  }
}

static voxgig_value* WRITTEN_SENT = NULL;

// Records the request, args = [url, fetchdef], each header name lower-cased,
// and answers 200.
static voxgig_value* written_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_list* al = v_is_list(args) ? voxgig_as_list(args) : NULL;
  voxgig_value* headers = v_map();
  voxgig_value* given = NULL != al && 2 <= al->len ? getp(al->items[1], "headers") : NULL;
  for (size_t i = 0; v_is_map(given) && i < voxgig_as_map(given)->len; i++) {
    char* name = strdup(voxgig_as_map(given)->entries[i].key);
    for (char* c = name; '\0' != *c; c++) *c = (char)tolower((unsigned char)*c);
    setp(headers, name, voxgig_as_map(given)->entries[i].value);
    free(name);
  }
  WRITTEN_SENT = cmap(2, "url", NULL != al && 1 <= al->len ? al->items[0] : v_str(""),
    "headers", headers);
  return cmap(4,
    "status", v_num(200),
    "statusText", v_str("OK"),
    "headers", cmap(1, "content-type", v_str("application/json")),
    "json", json_thunk(v_map()));
}

// A write a caller can make into the options, the root context's at any
// depth or a new map in their place, or the copy sdk_options_map returns,
// reaches neither a request nor a later sdk_options_map.
static void written(void) {
  int fails = CT_FAILS;
  const char* before = "http://before.example.test";
  const char* after = "http://after.example.test";
  char* headers = path_of("headers");
  char hpath[256];
  snprintf(hpath, sizeof(hpath), "%s.x-written", headers);
  char* bpath = path_of("base");
  const char* labels[] = { "a header added inside the root context's options",
    "base replaced in the copy sdk_options_map returns",
    "a new map assigned to the root context's options" };
  char msg[512];
  for (int c = 0; c < 3; c++) {
    PNError* err = NULL;
    ProjectNameSDK* client = projectname_sdk_new(at_path(cmap(4,
      "auth", v_null(),
      "base", v_str(before),
      "headers", cmap(1, "x-kept", v_str("kept")),
      "system", cmap(1, "fetch", vfn(written_fetch, NULL)))), &err);
    snprintf(msg, sizeof(msg), "options written: %s, the client is created", labels[c]);
    CHECK(NULL != client && NULL == err, msg);
    if (NULL == client) continue;
    Context* root = sdk_get_root_ctx(client);
    const char* path = 0 == c ? hpath : bpath;
    const char* value = 0 == c ? "written" : after;
    voxgig_value* into = 1 == c ? sdk_options_map(client) : root->options;
    if (2 == c) {
      into = at_path(cmap(2, "base", v_str(after),
        "headers", cmap(1, "x-written", v_str("written"))));
      root->options = into;
    }
    else {
      option_place(into, path, v_str(value));
    }
    snprintf(msg, sizeof(msg), "options written: %s, in place", labels[c]);
    CHECK(v_str_eq(option_walk(into, path), value), msg);

    WRITTEN_SENT = NULL;
    voxgig_value* res = sdk_direct(client, cmap(2, "path", v_str("/written"), "method", v_str("GET")), &err);
    voxgig_value* okv = getp(res, "ok");
    snprintf(msg, sizeof(msg), "options written: %s, the request succeeds", labels[c]);
    CHECK(NULL == err && voxgig_is_bool(okv) && voxgig_as_bool(okv), msg);
    char url[256];
    snprintf(url, sizeof(url), "%s/written", before);
    snprintf(msg, sizeof(msg), "options written: %s, the request goes to the base built with", labels[c]);
    CHECK_STR_EQ(get_str(WRITTEN_SENT, "url"), url, msg);
    voxgig_value* sent = getp(WRITTEN_SENT, "headers");
    snprintf(msg, sizeof(msg), "options written: %s, the header built with is sent", labels[c]);
    CHECK(v_str_eq(getp(sent, "x-kept"), "kept"), msg);
    snprintf(msg, sizeof(msg), "options written: %s, no header written in is sent", labels[c]);
    CHECK(v_is_noval(getp(sent, "x-written")), msg);

    voxgig_value* read = at_home(sdk_options_map(client));
    snprintf(msg, sizeof(msg), "options written: %s, sdk_options_map reads the base built with", labels[c]);
    CHECK(v_str_eq(getp(read, "base"), before), msg);
    snprintf(msg, sizeof(msg), "options written: %s, sdk_options_map reads no header written in", labels[c]);
    CHECK(v_is_noval(getpath2(read, "headers", "x-written")), msg);
  }
  free(headers);
  free(bpath);
  if (fails == CT_FAILS) printf("options written: 3 writes, no request changed\n");
}

// Records the request as written_fetch does, with each header name sent,
// lower-cased, in a list, so a name sent twice in two cases counts twice.
static voxgig_value* call_fetch(void* ud, voxgig_value* args) {
  voxgig_value* out = written_fetch(ud, args);
  voxgig_list* al = v_is_list(args) ? voxgig_as_list(args) : NULL;
  voxgig_value* given = NULL != al && 2 <= al->len ? getp(al->items[1], "headers") : NULL;
  voxgig_value* names = v_list();
  for (size_t i = 0; v_is_map(given) && i < voxgig_as_map(given)->len; i++) {
    char* name = strdup(voxgig_as_map(given)->entries[i].key);
    for (char* c = name; '\0' != *c; c++) *c = (char)tolower((unsigned char)*c);
    voxgig_list_push(voxgig_as_list(names), v_str(name));
    free(name);
  }
  setp(WRITTEN_SENT, "names", names);
  return out;
}

static size_t sent_named(const char* name) {
  voxgig_value* names = getp(WRITTEN_SENT, "names");
  size_t n = 0;
  for (size_t i = 0; v_is_list(names) && i < voxgig_as_list(names)->len; i++) {
    n += v_str_eq(voxgig_as_list(names)->items[i], name) ? 1 : 0;
  }
  return n;
}

// A call's own headers go with that call alone, over the client's of the same
// name in any case; a null one leaves the client's out of that call, and a
// credential among them is masked from then on.
static void call_headers(void) {
  int fails = CT_FAILS;
  const char* token = "CALLTOKEN-q8w6e4r2";
  PNError* err = NULL;
  ProjectNameSDK* client = projectname_sdk_new(at_path(cmap(4,
    "auth", v_null(),
    "base", v_str("http://call.example.test"),
    "headers", cmap(2, "x-kept", v_str("kept"), "x-over", v_str("client")),
    "system", cmap(1, "fetch", vfn(call_fetch, NULL)))), &err);
  CHECK(NULL != client && NULL == err, "call headers: the client is created");
  if (NULL == client) return;
  for (int c = 0; c < 2; c++) {
    voxgig_value* fetchargs = cmap(2, "path", v_str("/call"), "method", v_str("GET"));
    if (0 == c) {
      setp(fetchargs, "ctrl", cmap(1, "headers", cmap(3, "X-Over", v_str("call"),
        "x-kept", v_null(), "x-call-token", v_str(token))));
    }
    WRITTEN_SENT = NULL;
    sdk_direct(client, fetchargs, &err);
    CHECK(NULL == err && NULL != WRITTEN_SENT, "call headers: the request is sent");
    if (NULL == WRITTEN_SENT) continue;
    voxgig_value* sent = getp(WRITTEN_SENT, "headers");
    CHECK(1 == sent_named("x-over"), "call headers: a name goes once, in one case");
    if (0 == c) {
      CHECK(v_str_eq(getp(sent, "x-over"), "call"), "call headers: the call's replaces the client's");
      CHECK(0 == sent_named("x-kept"), "call headers: a null one leaves the client's out");
      CHECK(v_str_eq(getp(sent, "x-call-token"), token), "call headers: the call's own is sent");
    } else {
      CHECK(v_str_eq(getp(sent, "x-over"), "client"), "call headers: the next call sends the client's");
      CHECK(v_str_eq(getp(sent, "x-kept"), "kept"), "call headers: the next call keeps the client's");
      CHECK(0 == sent_named("x-call-token"), "call headers: the next call sends none of the first's");
    }
  }
  voxgig_value* cleaned = clean_util(sdk_get_root_ctx(client), v_str(token));
  CHECK(voxgig_is_string(cleaned) && NULL == strstr(voxgig_as_string(cleaned), token),
    "call headers: a credential a call sends is masked from then on");
  if (fails == CT_FAILS) printf("call headers: the first call's own went with it alone\n");
}

int main(void) {
  CLIENT = test_sdk(NULL, NULL);

  char* keypath = path_of("apikey");
  char* secretpath = path_of("secret");
  char* off = auth_off();
  char both[256];
  snprintf(both, sizeof(both), "%s and %s options", keypath, secretpath);
  char second[256];
  snprintf(second, sizeof(second), "the %s option", secretpath);
  refused(v_map(), "auth_required", both, "no credential is refused");
  refused(v_map(), "auth_required", off, "the refusal names the opt-out");
  refused(cmap(1, "apikey", v_str("k1")), "auth_required", second,
    "a key with no secret is refused");
  refused(cmap(2, "apikey", v_str("k1"), "secret", v_str("")), "auth_required",
    second, "a key with an empty secret is refused");
  refused(cmap(1, "feature", cmap(1, "secrets", cmap(1, "active", v_bool(false)))),
    "auth_required", NULL, "the secrets feature off is no exemption");

  constructs(cmap(2, "apikey", v_str("k1"), "secret", v_str("s1")), "both credentials construct");
  constructs(cmap(1, "auth", v_null()), "auth null constructs");
  constructs(cmap(1, "test", cmap(1, "active", v_bool(true))), "the test option constructs");
  constructs(cmap(1, "feature", cmap(1, "test", cmap(1, "active", v_bool(true)))),
    "the test feature constructs");
  constructs(cmap(1, "feature", cmap(1, "secrets", cmap(1, "active", v_bool(true)))),
    "the secrets feature constructs");

  CHECK_STR_EQ(base_of(cmap(2, "auth", v_null(), "server", v_str("sandbox"))),
    "https://sandbox.example.test", "a name gives that server's URL");
  CHECK_STR_EQ(base_of(cmap(2, "auth", v_null(), "server", v_str("production"))),
    "https://eu.api.example.test", "a named server's own variables fill its URL");
  CHECK_STR_EQ(base_of(cmap(3, "auth", v_null(), "server", v_str("sandbox"),
    "base", v_str("http://localhost:9000"))), "http://localhost:9000", "a literal base wins");
  CHECK_STR_EQ(base_of(cmap(1, "auth", v_null())), "https://eu.api.example.test",
    "no server gives the first");
  CHECK_STR_EQ(base_of(cmap(2, "auth", v_null(), "server", cmap(1, "region", v_str("us")))),
    "https://us.api.example.test", "the map form is unchanged");

  refused(cmap(2, "auth", v_null(), "server", v_str("prod")), "server_unknown",
    "production, sandbox", "an unknown name is refused, listing the names");
  refused(cmap(3, "auth", v_null(), "server", v_str("prod"), "test",
    cmap(1, "active", v_bool(true))), "server_unknown", "'prod'",
    "an unknown name is refused in test mode too");

  voxgig_value* nosuch = cmap(1, "nosuch", cmap(1, "active", v_bool(true)));
  refused(cmap(2, "auth", v_null(), "feature", nosuch), "feature_unknown", "'nosuch'",
    "an unknown active feature is refused, naming it");
  refused(cmap(2, "auth", v_null(), "feature", v_clone(nosuch)), "feature_unknown",
    "the SDK generates secrets, test", "the refusal lists the generated features");
  refused(cmap(2, "auth", v_null(), "feature",
    clist(1, cmap(2, "name", v_str("nosuch"), "active", v_bool(true)))), "feature_unknown",
    "'nosuch'", "an unknown active feature in the list form is refused");
  refused(cmap(1, "feature", cmap(2, "nosuch", cmap(1, "active", v_bool(true)),
    "secrets", cmap(1, "active", v_bool(true)))), "feature_unknown", "'nosuch'",
    "an unknown feature is refused before the credential exemption is read");
  constructs(cmap(2, "auth", v_null(), "feature",
    cmap(1, "nosuch", cmap(1, "active", v_bool(false)))), "an unknown inactive feature constructs");
  constructs(cmap(2, "auth", v_null(), "feature", cmap(1, "nosuch", v_map())),
    "an unknown feature with no active flag constructs");

  PNError* invalid = NULL;
  char* hdrs = path_of("headers");
  char struct_says[256];
  snprintf(struct_says, sizeof(struct_says), "Expected field %s to be map, but found string", hdrs);
  CHECK(NULL == construct(cmap(2, "auth", v_null(), "headers", v_str("none")), &invalid),
    "an invalid option is refused");
  CHECK(NULL != invalid && 0 == strcmp(invalid->code, "options_invalid"),
    "an invalid option is refused as options_invalid");
  CHECK(NULL != invalid && 0 == strncmp(invalid->msg, struct_says, strlen(struct_says)),
    "an invalid option's refusal is struct's validation message");
  free(hdrs);

  keyless();
  keyless_401();
  option_refusals();
  written();
  call_headers();

  TEST_SUMMARY("construction_test");
}
