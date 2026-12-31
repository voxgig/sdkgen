// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, an option set where or as an earlier release took it is
// refused, and only a generated feature can be switched on.

#include "ctest.h"
#include "ascii.h"

#include <stdlib.h>

static ProjectNameSDK* CLIENT = NULL;

// The options this SDK takes a credential at: those its first scheme binds,
// else each active secret option outside a feature; two at most.
static size_t probe_ids(const char* ids[3]) {
  const char* slots[7];
  size_t n = slot_ids(ct_primary(), slots);
  size_t k = 0;
  for (size_t i = 0; i < n && k < 2; i++) ids[k++] = slots[i];
  for (size_t i = 0; 0 == n && i < OPTION_COUNT && k < 2; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    if (e->active && e->secret && NULL == e->feature && 0 == e->derived) ids[k++] = e->id;
  }
  ids[k] = NULL;
  return k;
}

// The first of the servers the tests declare, by the name this SDK's own has
// where it requires one.
static voxgig_value* probe_server(void) {
  const char* example = option_entry("server.name")->example;
  return NULL == example ? v_str("production") : json_parse(example);
}

static voxgig_value* config_with(const char* base, voxgig_value* variables, voxgig_value* servers) {
  const char* ids[3];
  probe_ids(ids);
  voxgig_value* creds = v_list();
  for (size_t i = 0; NULL != ids[i]; i++) {
    char* path = path_of(ids[i]);
    voxgig_list_push(voxgig_as_list(creds), v_str(path));
    free(path);
  }
  return cmap(5,
    "main", cmap(1, "name", v_str("Probe")),
    "feature", cmap(2, "secrets", v_map(), "test", v_map()),
    "options", at_path(cmap(2, "base", v_str(base), "server", cmap(1, "variable", variables))),
    "servers", servers,
    "credential", creds);
}

static voxgig_value* construct_config(void) {
  return config_with("https://{region}.api.example.test", cmap(1, "region", v_str("eu")),
    clist(2,
      cmap(3, "name", probe_server(), "url", v_str("https://{region}.api.example.test"),
        "variables", cmap(1, "region", v_str("eu"))),
      cmap(2, "name", v_str("sandbox"), "url", v_str("https://sandbox.example.test"))));
}

// make_options over options as given, wherever the model sets them.
static voxgig_value* construct_raw_in(voxgig_value* config, voxgig_value* options, PNError** err) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.client = CLIENT;
  cs.utility = sdk_get_utility(CLIENT);
  cs.options = options;
  cs.config = config;
  Context* ctx = make_context_util(cs, NULL);
  return make_options_util(ctx, err);
}

// A base or a scheme filled in here would replace the config's.
static voxgig_value* construct_in(voxgig_value* config, voxgig_value* options, PNError** err) {
  const char* left[] = { "base", "auth.scheme", NULL };
  voxgig_value* opts = construct_raw_in(config, filled(as_given(options), left), err);
  return NULL == opts ? NULL : at_home(opts);
}

static voxgig_value* construct(voxgig_value* options, PNError** err) {
  return construct_in(construct_config(), options, err);
}

// Options holding a value at each of these ids, beside the others given.
static voxgig_value* holding(const char* const* ids, const char* const* values, voxgig_value* others) {
  voxgig_value* opts = NULL == others ? v_map() : others;
  for (size_t i = 0; NULL != ids[i] && NULL != values[i]; i++) place(opts, ids[i], v_str(values[i]), false);
  return opts;
}

static voxgig_value* active(bool on) {
  return cmap(1, "active", v_bool(on));
}

static voxgig_value* off(void) {
  return active(false);
}

// How a refusal tells a caller to switch auth off. Malloc'd.
static char* auth_off(void) {
  char* path = path_of("auth.active");
  size_t len = strlen(path) + sizeof("set  to false");
  char* out = (char*)malloc(len);
  snprintf(out, len, "set %s to false", path);
  free(path);
  return out;
}

static bool ends_with(const char* text, const char* end) {
  size_t n = NULL == text ? 0 : strlen(text);
  size_t m = strlen(end);
  return NULL != text && m <= n && 0 == strcmp(text + n - m, end);
}

// Refused with code, the message holding each word given.
static void refused_err(PNError* err, bool made, const char* code, const char* w1, const char* w2,
                        const char* label) {
  char msg[1024];
  snprintf(msg, sizeof(msg), "%s: %s", label, NULL == err ? (made ? "a client was made" : "no error") : err->msg);
  CHECK(!made, msg);
  CHECK(NULL != err && 0 == strcmp(err->code, code), msg);
  CHECK(NULL == w1 || (NULL != err && NULL != strstr(err->msg, w1)), msg);
  CHECK(NULL == w2 || (NULL != err && NULL != strstr(err->msg, w2)), msg);
}

static void refused_in(voxgig_value* config, voxgig_value* options, const char* code, const char* w1,
                       const char* w2, const char* label) {
  PNError* err = NULL;
  voxgig_value* opts = construct_in(config, options, &err);
  refused_err(err, NULL != opts, code, w1, w2, label);
}

static void refused(voxgig_value* options, const char* code, const char* w1, const char* w2,
                    const char* label) {
  refused_in(construct_config(), options, code, w1, w2, label);
}

static void refused_raw(voxgig_value* options, const char* code, const char* w1, const char* label) {
  PNError* err = NULL;
  voxgig_value* opts = construct_raw_in(construct_config(), options, &err);
  refused_err(err, NULL != opts, code, w1, NULL, label);
}

static void constructs(voxgig_value* options, const char* label) {
  PNError* err = NULL;
  char msg[1024];
  voxgig_value* made = construct(options, &err);
  snprintf(msg, sizeof(msg), "%s: %s", label, NULL == err ? "" : err->msg);
  CHECK(NULL != made && NULL == err, msg);
}

static const char* base_in(voxgig_value* config, voxgig_value* options) {
  PNError* err = NULL;
  voxgig_value* opts = construct_in(config, options, &err);
  if (NULL == opts) {
    fprintf(stderr, "no client: %s\n", NULL == err ? "" : err->msg);
    return NULL;
  }
  return get_str(opts, "base");
}

static const char* base_of(voxgig_value* options) {
  return base_in(construct_config(), options);
}

// A value at a path of options as the generator sets them; borrowed, NULL where unset.
static voxgig_value* at(voxgig_value* opts, const char* path) {
  voxgig_value* found = NULL;
  return NULL != opts && option_lookup(opts, path, &found) ? found : NULL;
}

static voxgig_value* strlist(size_t n, const char* const* items) {
  voxgig_value* out = v_list();
  for (size_t i = 0; i < n; i++) voxgig_list_push(voxgig_as_list(out), v_str(items[i]));
  return out;
}

static void credential_refusals(void) {
  const char* ids[3];
  size_t n = probe_ids(ids);
  if (0 == n) {
    printf("credential: skipped, this SDK takes no credential\n");
    return;
  }
  char all[512] = "";
  char* paths[2] = { NULL, NULL };
  for (size_t i = 0; i < n; i++) {
    paths[i] = path_of(ids[i]);
    if (0 < i) strncat(all, " and ", sizeof(all) - strlen(all) - 1);
    strncat(all, paths[i], sizeof(all) - strlen(all) - 1);
  }
  strncat(all, 1 < n ? " options" : " option", sizeof(all) - strlen(all) - 1);
  char* offword = auth_off();
  refused(v_map(), "auth_required", all, offword, "no credential is refused, naming each option");
  if (1 < n) {
    char rest[256];
    snprintf(rest, sizeof(rest), "the %s option,", paths[1]);
    const char* one[] = { "k1", NULL };
    const char* blank[] = { "k1", "", NULL };
    refused(holding(ids, one, NULL), "auth_required", rest, NULL, "a key with no secret is refused");
    refused(holding(ids, blank, NULL), "auth_required", rest, NULL, "a key with an empty secret is refused");
  }
  refused(cmap(1, "feature", cmap(1, "secrets", active(false))), "auth_required", NULL, NULL,
    "the secrets feature off is no exemption");
  refused(cmap(1, "feature", cmap(1, "station", active(false))), "auth_required", NULL, NULL,
    "the station feature off is no exemption");
  free(offword);
  free(paths[0]);
  free(paths[1]);
}

static void exemptions(void) {
  const char* ids[3];
  probe_ids(ids);
  const char* both[] = { "k1", "s1", NULL };
  constructs(holding(ids, both, NULL), "every credential constructs");
  constructs(cmap(1, "auth", off()), "auth switched off constructs");
  constructs(cmap(1, "test", active(true)), "the test option constructs");
  constructs(cmap(1, "feature", cmap(1, "test", active(true))), "the test feature constructs");
  constructs(cmap(1, "feature", cmap(1, "secrets", active(true))), "the secrets feature constructs");
}

// The probe's config with station generated beside secrets.
static voxgig_value* stationed(void) {
  voxgig_value* config = construct_config();
  setp(getp(config, "feature"), "station", v_map());
  return config;
}

// The features that resolve a credential.
static const char* const RESOLVERS[] = { "secrets", "station" };

// The one these options hold active, or NULL.
static const char* resolver(voxgig_value* options) {
  for (size_t i = 0; i < 2; i++) {
    char id[64];
    snprintf(id, sizeof(id), "feature.%s.active", RESOLVERS[i]);
    char* path = path_of(id);
    voxgig_value* held = at(options, path);
    free(path);
    if (voxgig_is_bool(held) && voxgig_as_bool(held)) return RESOLVERS[i];
  }
  return NULL;
}

// Station places the credential at the transport, as secrets does. This port
// has no extend option, so only a generated station can be active.
static void station_exemption(void) {
  const char* ids[3];
  if (0 == probe_ids(ids)) {
    printf("station: skipped, this SDK takes no credential\n");
    return;
  }
  PNError* err = NULL;
  char msg[1024];
  voxgig_value* made = construct_in(stationed(), cmap(1, "feature", cmap(1, "station", active(true))), &err);
  snprintf(msg, sizeof(msg), "a generated station constructs: %s", NULL == err ? "" : err->msg);
  CHECK(NULL != made && NULL == err, msg);
  refused_in(stationed(), cmap(1, "feature", cmap(1, "station", active(false))), "auth_required", NULL, NULL,
    "a generated station off is no exemption");
  refused(cmap(1, "feature", cmap(1, "station", active(true))), "feature_unknown",
    "no feature is named 'station'", NULL, "a station the SDK does not generate is refused as unknown");
  CHECK_STR_EQ(resolver(at_path(cmap(1, "feature", cmap(1, "station", active(true))))), "station",
    "an active station resolves the credential");
  CHECK(NULL == resolver(at_path(cmap(1, "feature", cmap(1, "station", active(false))))),
    "a station switched off resolves nothing");
}

static voxgig_value* named(const char* name) {
  return cmap(1, "name", v_str(name));
}

static void server_names(void) {
  CHECK_STR_EQ(base_of(cmap(2, "auth", off(), "server", named("sandbox"))),
    "https://sandbox.example.test", "a name gives that server's URL");
  const char* first = voxgig_as_string(probe_server());
  char list[256];
  snprintf(list, sizeof(list), "%s, sandbox", first);
  CHECK_STR_EQ(base_of(cmap(2, "auth", off(), "server", named(first))),
    "https://eu.api.example.test", "a named server's own variables fill its URL");
  CHECK_STR_EQ(base_of(cmap(3, "auth", off(), "server", named("sandbox"),
    "base", v_str("http://localhost:9000"))), "http://localhost:9000", "a literal base wins");
  CHECK_STR_EQ(base_of(cmap(1, "auth", off())), "https://eu.api.example.test", "no server gives the first");
  CHECK_STR_EQ(base_of(cmap(2, "auth", off(), "server", cmap(1, "variable", cmap(1, "region", v_str("us"))))),
    "https://us.api.example.test", "a variable fills the URL");
  voxgig_value* made = construct(cmap(2, "auth", off(), "server", named(first)), NULL);
  voxgig_value* variables = at(made, "server.variable");
  CHECK(NULL != variables && voxgig_equals(variables, cmap(1, "region", v_str("eu"))),
    "the named server's variables are the client's");
  refused(cmap(2, "auth", off(), "server", named("prod")), "server_unknown", "'prod'", list,
    "an unknown name is refused, listing the names");
  refused(cmap(3, "auth", off(), "server", named("prod"), "test", active(true)), "server_unknown", NULL, NULL,
    "an unknown name is refused in test mode too");
}

#define TENANTED_URL "https://{tenant}.example.test/{region}"

// A server whose URL names a variable the default leaves empty.
static voxgig_value* tenanted(void) {
  return config_with(TENANTED_URL, cmap(2, "tenant", v_str(""), "region", v_str("eu")),
    clist(1, cmap(3, "name", probe_server(), "url", v_str(TENANTED_URL),
      "variables", cmap(2, "tenant", v_str(""), "region", v_str("eu")))));
}

static voxgig_value* variable(voxgig_value* pairs) {
  return cmap(1, "variable", pairs);
}

static void server_variables(void) {
  int fails = CT_FAILS;
  for (int t = 0; t < 2; t++) {
    voxgig_value* opts = 0 == t ? cmap(2, "auth", off(), "test", active(true))
      : cmap(2, "auth", off(), "feature", cmap(1, "test", active(true)));
    CHECK_STR_EQ(base_in(tenanted(), v_clone(opts)), "https://test-tenant.example.test/eu",
      "test mode fills test-<name>");
    setp(opts, "server", variable(cmap(1, "tenant", v_str(""))));
    CHECK_STR_EQ(base_in(tenanted(), opts), "https://test-tenant.example.test/eu",
      "test mode fills an empty value with test-<name>");
  }
  CHECK_STR_EQ(base_in(tenanted(), cmap(2, "auth", off(), "server", variable(cmap(1, "tenant", v_str("acme"))))),
    "https://acme.example.test/eu", "a value fills the variable");
  CHECK_STR_EQ(base_in(tenanted(), cmap(2, "auth", off(), "server",
    variable(cmap(2, "tenant", v_str("acme"), "region", v_str("us"))))),
    "https://acme.example.test/us", "values fill each variable");

  const char* words = "Probe: the server variable 'tenant' is required: the API base URL is '"
    TENANTED_URL "' \u2014 pass { server: { variable: { tenant: '...' } } } in the SDK options";
  voxgig_value* servers[3] = { NULL, variable(cmap(1, "tenant", v_str(""))),
    variable(cmap(1, "region", v_str("us"))) };
  for (int i = 0; i < 3; i++) {
    voxgig_value* opts = cmap(1, "auth", off());
    if (NULL != servers[i]) setp(opts, "server", servers[i]);
    PNError* err = NULL;
    voxgig_value* made = construct_in(tenanted(), opts, &err);
    CHECK(NULL == made, "a client was made with no tenant");
    CHECK(NULL != err && 0 == strcmp(err->code, "server_var_required"), NULL == err ? "no error" : err->msg);
    CHECK_STR_EQ(NULL == err ? NULL : err->msg, words, "the refusal's words");
  }

  // The URL it quotes is the caller's, which can carry a credential.
  const char* canary = "Url5ecretCanary";
  const char* given = "https://probe:Url5ecretCanary@{tenant}.example.test";
  const char* ids[3];
  probe_ids(ids);
  const char* values[] = { canary, NULL };
  voxgig_value* marks[2] = { cmap(1, "clean", cmap(1, "values", clist(1, v_str(canary)))),
    holding(ids, values, NULL) };
  int said = 0;
  for (int i = 0; i < 2; i++) {
    if (0 == voxgig_as_map(marks[i])->len) continue;
    place(marks[i], "auth", off(), false);
    place(marks[i], "base", v_str(given), false);
    PNError* err = NULL;
    voxgig_value* made = construct_in(tenanted(), marks[i], &err);
    CHECK(NULL == made, "a client was made with no tenant");
    CHECK(NULL != err && 0 == strcmp(err->code, "server_var_required"), NULL == err ? "no error" : err->msg);
    CHECK(NULL != err && NULL == strstr(err->msg, canary), NULL == err ? "no error" : err->msg);
    CHECK(NULL != err && NULL != strstr(err->msg, "https://probe:[redacted]@{tenant}.example.test"),
      NULL == err ? "no error" : err->msg);
    said++;
  }
  if (fails == CT_FAILS) {
    printf("server: %d refusal(s) quoting a base URL with a credential, each cleaned\n", said);
  }
}

// The refusal quotes the value the spec does not admit, cleaned of each value
// to clean.
static void invalid_cleaned(void) {
  int fails = CT_FAILS;
  const char* canary = "Inval1dSecretCanary";
  const char* ids[3];
  probe_ids(ids);
  const char* values[] = { canary, NULL };
  voxgig_value* marks[2] = { cmap(1, "clean", cmap(1, "values", clist(1, v_str(canary)))),
    holding(ids, values, NULL) };
  int said = 0;
  for (int i = 0; i < 2; i++) {
    if (0 == voxgig_as_map(marks[i])->len) continue;
    place(marks[i], "headers", v_str(canary), false);
    PNError* err = NULL;
    voxgig_value* made = construct(marks[i], &err);
    CHECK(NULL == made, "a client was made with an invalid option");
    CHECK(NULL != err && 0 == strcmp(err->code, "options_invalid"), NULL == err ? "no error" : err->msg);
    CHECK(NULL != err && NULL == strstr(err->msg, canary), NULL == err ? "no error" : err->msg);
    CHECK(NULL != err && NULL != strstr(err->msg, "[redacted]"), NULL == err ? "no error" : err->msg);
    said++;
  }
  if (fails == CT_FAILS) printf("options: %d invalid option(s) quoting a value to clean, each cleaned\n", said);
}

static void feature_refusals(void) {
  voxgig_value* nosuch = cmap(1, "nosuch", active(true));
  refused(cmap(2, "auth", off(), "feature", nosuch), "feature_unknown", "no feature is named 'nosuch'",
    "the SDK generates secrets, test", "an unknown active feature is refused, naming it");
  refused(cmap(2, "auth", off(), "feature", clist(1, cmap(2, "name", v_str("nosuch"), "active", v_bool(true)))),
    "feature_unknown", "'nosuch'", NULL, "an unknown active feature in the list form is refused");
  refused(cmap(1, "feature", cmap(2, "nosuch", active(true), "secrets", active(true))), "feature_unknown",
    "'nosuch'", NULL, "an unknown feature is refused before the credential exemption is read");
  refused(cmap(3, "auth", off(), "clean", cmap(1, "values", clist(1, v_str("nosuch"))),
    "feature", cmap(1, "nosuch", active(true))), "feature_unknown", "no feature is named '[redacted]'", NULL,
    "the refusal is cleaned");
  constructs(cmap(2, "auth", off(), "feature", cmap(1, "nosuch", active(false))),
    "an unknown inactive feature constructs");
  constructs(cmap(2, "auth", off(), "feature", cmap(1, "nosuch", v_map())),
    "an unknown feature with no active flag constructs");
}

static int TEST_ASKED = 0;

static voxgig_value* counted_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  (void)args;
  TEST_ASKED++;
  return cmap(4,
    "status", v_num(200),
    "statusText", v_str("OK"),
    "headers", v_map(),
    "json", json_thunk(v_map()));
}

// A base of its own, so the client takes the first scheme, not a server's.
#define KEYLESS_BASE "https://keyless.example.test"

// Either test switch puts a client in test mode: the mock answers, and the
// caller's transport is never asked.
static void test_switch(void) {
  int fails = CT_FAILS;
  voxgig_value* made = construct(cmap(1, "test", active(true)), NULL);
  voxgig_value* mock = at(made, "feature.test.active");
  CHECK(NULL != mock && voxgig_is_bool(mock) && voxgig_as_bool(mock), "test.active: the mock is on");
  voxgig_value* quiet = construct(cmap(2, "test", active(true), "feature", cmap(1, "test", active(false))), NULL);
  voxgig_value* kept = at(quiet, "feature.test.active");
  CHECK(NULL != kept && voxgig_is_bool(kept) && !voxgig_as_bool(kept),
    "test.active: the caller's own switch for the mock is kept");

  TEST_ASKED = 0;
  PNError* err = NULL;
  ProjectNameSDK* client = projectname_sdk_new(at_path(cmap(3,
    "test", active(true),
    "base", v_str(KEYLESS_BASE),
    "system", cmap(1, "fetch", vfn(counted_fetch, NULL)))), &err);
  CHECK(NULL != client, NULL == err ? "test.active: no client" : err->msg);
  if (NULL == client) return;
  sdk_direct(client, cmap(2, "path", v_str("/probe"), "method", v_str("GET")), &err);
  CHECK_INT_EQ(TEST_ASKED, 0, "test.active: a client in test mode asked the caller's transport");
  if (fails == CT_FAILS) printf("test.active: the mock is on, and the caller's transport was not asked\n");
}

// A list replaces the list beneath it whole, the config's and the default alike.
static void list_replaces(void) {
  const char* get[] = { "GET" };
  const char* three[] = { "GET", "PUT", "POST" };
  const char* del[] = { "DELETE" };
  const char* zz[] = { "zz" };
  voxgig_value* made = construct(cmap(2, "auth", off(), "allow", cmap(1, "method", strlist(1, get))), NULL);
  CHECK(NULL != made && voxgig_equals(at(made, "allow.method"), strlist(1, get)),
    "a list replaces the default whole");

  voxgig_value* cfg = construct_config();
  char* mpath = path_of("allow.method");
  place(getp(cfg, "options"), mpath, strlist(3, three), false);
  free(mpath);
  made = construct_in(cfg, cmap(2, "auth", off(), "allow", cmap(1, "method", strlist(1, del))), NULL);
  CHECK(NULL != made && voxgig_equals(at(made, "allow.method"), strlist(1, del)),
    "a list replaces the config's whole");

  made = construct(cmap(2, "auth", off(), "clean", cmap(1, "keys", strlist(1, zz))), NULL);
  CHECK(NULL != made && voxgig_equals(at(made, "clean.keys"), strlist(1, zz)), "clean.keys is replaced whole");

  made = construct(cmap(1, "auth", off()), NULL);
  const OptionEntry* entry = option_entry("allow.method");
  CHECK(NULL != made && NULL != entry && NULL != entry->dflt &&
    voxgig_equals(at(made, "allow.method"), json_parse(entry->dflt)), "the default where none is given");
}

static int BOUND_SENT = 0;
static ProjectNameSDK* BOUND_CLIENT = NULL;
static char* BOUND_URL = NULL;
static voxgig_value* BOUND_HEADERS = NULL;

// Records the request, args = [url, fetchdef], and answers 200.
static voxgig_value* bound_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_list* al = v_is_list(args) ? voxgig_as_list(args) : NULL;
  BOUND_SENT++;
  if (NULL != al && 2 <= al->len) {
    free(BOUND_URL);
    BOUND_URL = strdup(voxgig_is_string(al->items[0]) ? voxgig_as_string(al->items[0]) : "");
    BOUND_HEADERS = v_clone(getp(al->items[1], "headers"));
  }
  return cmap(4,
    "status", v_num(200),
    "statusText", v_str("OK"),
    "headers", cmap(1, "content-type", v_str("application/json")),
    "json", json_thunk(v_map()));
}

// Records the request as bound_fetch does, and answers 401.
static voxgig_value* refusing_fetch(void* ud, voxgig_value* args) {
  voxgig_value* answer = bound_fetch(ud, args);
  setp(answer, "status", v_num(401));
  setp(answer, "statusText", v_str("Unauthorized"));
  return answer;
}

// A client of these options over this transport, held as the one that sent
// last; NULL where it was not made.
static ProjectNameSDK* bound_client(voxgig_value* options, voxgig_value* fetch, const char* label) {
  voxgig_value* opts = v_clone(options);
  place(opts, "base", v_str(KEYLESS_BASE), false);
  place(opts, "system.fetch", fetch, false);
  PNError* err = NULL;
  char msg[1024];
  BOUND_CLIENT = projectname_sdk_new(at_path(opts), &err);
  snprintf(msg, sizeof(msg), "%s: no client: %s: %s", label, NULL == err ? "" : err->code,
    NULL == err ? "" : err->msg);
  CHECK(NULL != BOUND_CLIENT, msg);
  BOUND_HEADERS = NULL;
  free(BOUND_URL);
  BOUND_URL = NULL;
  return BOUND_CLIENT;
}

// What the last request carried: its URL and every header. Malloc'd.
static char* sent_text(void) {
  char* sent = NULL == BOUND_HEADERS ? strdup("{}") : voxgig_jsonify(BOUND_HEADERS, NULL);
  size_t len = (NULL == BOUND_URL ? 0 : strlen(BOUND_URL)) + strlen(sent) + 2;
  char* wire = (char*)malloc(len);
  snprintf(wire, len, "%s %s", NULL == BOUND_URL ? "" : BOUND_URL, sent);
  free(sent);
  return wire;
}

// What the last request carried under a scheme, where that scheme places it.
// Malloc'd; NULL where none.
static char* carried(voxgig_value* scheme) {
  return found_at(BOUND_URL, BOUND_HEADERS, ct_placed(scheme), sent_as(scheme));
}

static void carries(voxgig_value* scheme, const char* value, const char* label) {
  char* got = carried(scheme);
  char* wire = sent_text();
  size_t len = strlen(label) + strlen(wire) + 3;
  char* msg = (char*)malloc(len);
  snprintf(msg, len, "%s: %s", label, wire);
  if (NULL == value) CHECK(NULL == got, msg);
  else CHECK_STR_EQ(got, value, msg);
  free(msg);
  free(wire);
  free(got);
}

// Whether the last request carried one credential under a scheme, and nowhere
// this text.
static void carries_one(voxgig_value* scheme, const char* without, const char* label) {
  char* got = carried(scheme);
  char* wire = sent_text();
  size_t len = strlen(label) + strlen(wire) + 3;
  char* msg = (char*)malloc(len);
  snprintf(msg, len, "%s: %s", label, wire);
  CHECK(NULL != got && NULL == strstr(got, ", ") && (NULL == without || NULL == strstr(wire, without)), msg);
  free(msg);
  free(wire);
  free(got);
}

// A value that went out as a credential is one the cleaned copies mask.
static bool registered(const char* value) {
  char* cleaned = NULL == BOUND_CLIENT ? NULL
    : voxgig_jsonify(clean_util(sdk_get_root_ctx(BOUND_CLIENT), cmap(1, "probe", v_str(value))), NULL);
  bool masked = NULL != cleaned && NULL == strstr(cleaned, value);
  free(cleaned);
  return masked;
}

// What one direct call of a client of these options carried, given arguments
// beside its path, or NULL. Malloc'd; NULL where the client was not made.
static char* sent_with(voxgig_value* options, voxgig_value* call, const char* label) {
  ProjectNameSDK* client = bound_client(options, vfn(bound_fetch, NULL), label);
  if (NULL == client) return NULL;
  voxgig_value* args = cmap(2, "path", v_str("/probe"), "method", v_str("GET"));
  voxgig_map* cm = voxgig_is_map(call) ? voxgig_as_map(call) : NULL;
  for (size_t i = 0; NULL != cm && i < cm->len; i++) setp(args, cm->entries[i].key, cm->entries[i].value);
  PNError* err = NULL;
  char msg[1024];
  voxgig_value* res = sdk_direct(client, args, &err);
  voxgig_value* okv = getp(res, "ok");
  snprintf(msg, sizeof(msg), "%s: the request failed: %s", label, NULL == err ? "" : err->msg);
  CHECK(NULL == err && voxgig_is_bool(okv) && voxgig_as_bool(okv), msg);
  return sent_text();
}

// The message of a request the server refuses as unauthorized, for a client of
// these options. Its operation declares the scheme's name as an argument, which
// the call gives or not. Malloc'd; NULL where a step fails.
static char* refused_call(voxgig_value* options, voxgig_value* scheme, CtxSpec cs) {
  ProjectNameSDK* client = bound_client(options, vfn(refusing_fetch, NULL), "401");
  if (NULL == client) return NULL;
  cs.opname = "list";
  cs.point = point_with(scheme);
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(client));
  PNError* err = NULL;
  if (NULL == make_spec_util(ctx, &err) || NULL == make_request_util(ctx, &err) ||
      NULL == make_response_util(ctx, &err)) {
    CHECK(false, NULL == err ? "401: a step failed" : err->msg);
    return NULL;
  }
  PNError* rerr = NULL == ctx->result ? NULL : ctx->result->err;
  CHECK(NULL != rerr && 0 == strcmp(rerr->code, "request_status"), "401: the error is request_status");
  CHECK(NULL != ctx->result && 401 == ctx->result->status, "401: the status is 401");
  return NULL == rerr ? NULL : strdup(rerr->msg);
}

static char* answer_401(voxgig_value* options, voxgig_value* scheme, voxgig_value* reqmatch) {
  return refused_call(options, scheme, (CtxSpec){ .reqmatch = reqmatch });
}

// Each scheme a set sends alone, placing a credential, reads it from the
// options its slots bind: a key or a token as given, HTTP Basic the user and
// password joined and base64-encoded. With auth off nothing goes out.
static void binding(void) {
  voxgig_list* sets = ct_sets();
  voxgig_value* placing[32];
  size_t np = 0;
  for (size_t i = 0; NULL != sets && i < sets->len && np < 32; i++) {
    voxgig_list* held = ct_set_schemes(sets->items[i]);
    if (NULL != held && 1 == held->len && ct_kinded(held->items[0], PLACING)) placing[np++] = held->items[0];
  }
  if (0 == np) {
    printf("credential: skipped, this SDK declares no scheme placing a credential that a set sends alone\n");
    return;
  }
  char* pair = clean_base64("ZZKEY01:ZZPASS01");
  char msg[2048];
  for (size_t p = 0; p < np; p++) {
    voxgig_value* scheme = placing[p];
    int before = CT_FAILS;
    const char* kind = get_str(scheme, "kind");
    voxgig_value* keys = credential("ZZKEY01", "ZZPASS01", scheme);
    char* shown = voxgig_jsonify(scheme, NULL);
    CHECK(0 < voxgig_as_map(keys)->len, shown);
    free(shown);
    const char* name = get_str(scheme, "name");
    for (int switched = 0; switched < 2; switched++) {
      voxgig_value* opts = v_clone(keys);
      if (switched) {
        place(opts, "auth", off(), true);
      } else if (NULL != name && '\0' != name[0]) {
        place(opts, "auth.scheme", v_str(name), false);
      }
      char* wire = sent_with(opts, NULL, kind);
      if (NULL == wire) break;
      if (switched) {
        snprintf(msg, sizeof(msg), "credential: %s: a credential went out with auth off: %s", kind, wire);
        CHECK(NULL == strstr(wire, "ZZKEY01") && NULL == strstr(wire, "ZZPASS01") && NULL == strstr(wire, pair),
          msg);
      } else {
        snprintf(msg, sizeof(msg), "credential: %s: %s", kind, wire);
        CHECK(NULL != strstr(wire, 0 == strcmp(kind, "basic") ? pair : "ZZKEY01"), msg);
      }
      free(wire);
    }
    if (before != CT_FAILS) continue;
    const char* ids[7];
    slot_ids(scheme, ids);
    char line[512] = "";
    for (size_t i = 0; NULL != ids[i]; i++) {
      if (0 < i) strncat(line, ", ", sizeof(line) - strlen(line) - 1);
      strncat(line, ids[i], sizeof(line) - strlen(line) - 1);
    }
    printf("credential: %s through %s, none with auth off\n", kind, line);
  }
  free(pair);
}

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
    char next = 0 == ascii_ncasecmp(value, words[w], n) ? value[n] : 'x';
    if ('\0' == next || !(ascii_alnum((unsigned char)next) || '_' == next)) return true;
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

// Whether the config itself sets a credential the first set reads.
static bool keyed_config(voxgig_value* options) {
  const char* ids[CT_SET_IDS + 1];
  ct_bound(ids);
  for (size_t i = 0; NULL != ids[i]; i++) {
    voxgig_value* held = NULL;
    if (option_lookup(options, ids[i], &held) && voxgig_is_string(held) && '\0' != voxgig_as_string(held)[0]) {
      return true;
    }
  }
  return false;
}

// What the first set is refused without ("credential"), or the options that
// set it ("needs"), by path; NULL-terminated, borrowed.
static size_t first_named(const char* key, const char* out[CT_SET_IDS + 1]) {
  size_t n = 0;
  voxgig_list* sets = ct_sets();
  voxgig_value* list = NULL;
  bool ids = NULL != sets && 0 < sets->len;
  if (ids) {
    list = getp(sets->items[0], 0 == strcmp(key, "needs") ? "option" : "credential");
  } else {
    voxgig_value* scheme = ct_primary();
    list = NULL != scheme && v_is_list(getp(scheme, key)) ? getp(scheme, key) : getp(make_config(), key);
  }
  voxgig_list* l = v_is_list(list) ? voxgig_as_list(list) : NULL;
  for (size_t i = 0; NULL != l && i < l->len && n < CT_SET_IDS; i++) {
    const char* item = voxgig_is_string(l->items[i]) ? voxgig_as_string(l->items[i]) : "";
    out[n++] = ids ? option_path(item) : item;
  }
  out[n] = NULL;
  return n;
}

// Whether the first set signs, which the hmac feature does.
static bool first_signs(void) {
  voxgig_list* sets = ct_sets();
  if (NULL == sets || 0 == sets->len) return v_str_eq(getp(ct_primary(), "kind"), "hmac");
  voxgig_list* held = ct_set_schemes(sets->items[0]);
  for (size_t i = 0; NULL != held && i < held->len; i++) {
    if (v_str_eq(getp(held->items[i], "kind"), "hmac")) return true;
  }
  return false;
}

// Whether the config starts a feature that resolves the credential, which
// leaves the keyless tests nothing to prove.
static bool resolved_config(void) {
  PNError* err = NULL;
  ProjectNameSDK* client = projectname_sdk_new(at_path(cmap(2,
    "base", v_str(KEYLESS_BASE),
    "auth", active(false))), &err);
  CHECK(NULL != client && NULL == err, "keyless: a client with auth switched off is created");
  const char* name = NULL == client ? NULL : resolver(sdk_options(client));
  if (NULL == name) return false;
  printf("keyless: skipped, the %s feature resolves the credential\n", name);
  return true;
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
static void keyless(void) {
  int fails = CT_FAILS;
  char msg[512];
  voxgig_value* config = make_config();
  voxgig_value* options = at_home(getp(config, "options"));
  const char* names[CT_SET_IDS + 1];
  size_t nnames = first_named("credential", names);
  // The placement of each scheme of the first set that places a credential.
  voxgig_value* placing[CT_SET_IDS];
  size_t np = 0;
  voxgig_list* sets = ct_sets();
  if (NULL == sets || 0 == sets->len) {
    placing[np++] = getp(options, "auth");
  } else {
    voxgig_list* held = ct_set_schemes(sets->items[0]);
    for (size_t i = 0; NULL != held && i < held->len && np < CT_SET_IDS; i++) {
      if (!v_str_eq(getp(held->items[i], "kind"), "hmac")) placing[np++] = getp(held->items[i], "auth");
    }
  }
  if (first_signs()) {
    printf("keyless: skipped, the first scheme signs, which the hmac feature does\n");
    return;
  }
  if (resolved_config()) return;
  if (keyed_config(options)) {
    printf("keyless: skipped, this SDK's config sets a credential\n");
    return;
  }

  voxgig_value* opts = at_path(cmap(2,
    "base", v_str(KEYLESS_BASE),
    "system", cmap(1, "fetch", vfn(keyless_fetch, NULL))));
  PNError* err = NULL;

  if (0 < nnames) {
    ProjectNameSDK* refused_client = projectname_sdk_new(opts, &err);
    CHECK(NULL == refused_client, "keyless: a client built without its credential is refused");
    CHECK(NULL != err && 0 == strcmp(err->code, "auth_required"), "keyless: the refusal is auth_required");
    char line[512] = "keyless: refused without ";
    for (size_t i = 0; i < nnames; i++) {
      const char* name = names[i];
      snprintf(msg, sizeof(msg), "keyless: the refusal names %s", name);
      CHECK(NULL != err && NULL != strstr(err->msg, name), msg);
      if (0 < i) strncat(line, ", ", sizeof(line) - strlen(line) - 1);
      strncat(line, name, sizeof(line) - strlen(line) - 1);
    }
    char* off = auth_off();
    CHECK(NULL != err && NULL != strstr(err->msg, off), "keyless: the refusal names how to switch auth off");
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

  voxgig_map* hm = v_is_map(KEYLESS_HEADERS) ? voxgig_as_map(KEYLESS_HEADERS) : NULL;
  for (size_t p = 0; p < np; p++) {
    voxgig_value* auth = placing[p];
    const char* name = NULL == auth ? NULL : get_str(auth, "name");
    const char* where = NULL == auth ? NULL : get_str(auth, "in");
    if (NULL == where || '\0' == where[0]) where = "header";
    bool named = NULL != name && '\0' != name[0];
    for (size_t i = 0; NULL != hm && i < hm->len; i++) {
      const char* header = hm->entries[i].key;
      snprintf(msg, sizeof(msg), "keyless: the header %s was sent", header);
      CHECK(!(0 == ascii_casecmp(header, "authorization") || 0 == ascii_casecmp(header, "cookie") ||
        (0 == strcmp(where, "header") && named && 0 == ascii_casecmp(header, name))), msg);
    }
    if (0 == strcmp(where, "query") && named) {
      CHECK(!keyless_query_has(KEYLESS_URL, name), "keyless: the credential parameter was sent");
    }
  }
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    voxgig_value* value = hm->entries[i].value;
    snprintf(msg, sizeof(msg), "keyless: the header %s carries a credential", hm->entries[i].key);
    CHECK(!(voxgig_is_string(value) && keyless_prefixed(voxgig_as_string(value))), msg);
  }
  if (fails == CT_FAILS) printf("keyless: sent 1 request, no credential\n");
}

static const char* header_of(voxgig_value* headers, const char* name) {
  const char* value = NULL;
  voxgig_map* hm = v_is_map(headers) ? voxgig_as_map(headers) : NULL;
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    if (0 == ascii_casecmp(hm->entries[i].key, name) && voxgig_is_string(hm->entries[i].value)) {
      value = voxgig_as_string(hm->entries[i].value);
    }
  }
  return value;
}

// How many headers a request carried under a name, however spelled.
static size_t header_count(voxgig_value* headers, const char* name) {
  size_t n = 0;
  voxgig_map* hm = v_is_map(headers) ? voxgig_as_map(headers) : NULL;
  for (size_t i = 0; NULL != hm && i < hm->len; i++) n += 0 == ascii_casecmp(hm->entries[i].key, name) ? 1 : 0;
  return n;
}

// Whether a request carried one header under a name, with this value.
static bool sent_once(voxgig_value* headers, const char* name, const char* value) {
  const char* held = header_of(headers, name);
  return 1 == header_count(headers, name) && NULL != held && 0 == strcmp(held, value);
}

// The schemes of the first set; NULL where none.
static voxgig_list* first_schemes(void) {
  voxgig_list* all = ct_sets();
  return NULL == all || 0 == all->len ? NULL : ct_set_schemes(all->items[0]);
}

// The first of them that places a credential, where a signer signs; or NULL.
static voxgig_value* first_placer(void) {
  voxgig_list* held = first_schemes();
  for (size_t i = 0; NULL != held && i < held->len; i++) {
    if (!v_str_eq(getp(held->items[i], "kind"), "hmac")) return held->items[i];
  }
  return NULL;
}

// A key for the first set, which may need no option.
static voxgig_value* first_keys(const char* value) {
  const char* ids[CT_SET_IDS + 1];
  size_t n = first_named("needs", ids);
  voxgig_value* opts = 0 == n ? credential(value, NULL, NULL) : v_map();
  for (size_t i = 0; i < n; i++) option_place(opts, home_of(ids[i]), v_str(value));
  return opts;
}

static bool holds(const char* const* names, size_t n, const char* name) {
  for (size_t i = 0; i < n; i++) {
    if (0 == strcmp(names[i], name)) return true;
  }
  return false;
}

// What an unauthorized answer says where the first set lacks these options, and
// the feature that would place a credential for one of its schemes.
static void unset_said(char* out, size_t size, const char* const* names, size_t n) {
  snprintf(out, size, "request: 401: Unauthorized: the ");
  for (size_t i = 0; i < n; i++) {
    strncat(out, 0 == i ? "" : i + 1 < n ? ", " : " and ", size - strlen(out) - 1);
    strncat(out, names[i], size - strlen(out) - 1);
  }
  strncat(out, 1 < n ? " options are not set" : " option is not set", size - strlen(out) - 1);
  voxgig_list* held = first_schemes();
  for (size_t i = 0; NULL != held && i < held->len; i++) {
    const char* feature = get_str(held->items[i], "feature");
    const char* ids[7];
    size_t count = slot_ids(held->items[i], ids);
    for (size_t k = 0; NULL != feature && k < count; k++) {
      if (!holds(names, n, option_path(ids[k]))) continue;
      size_t len = strlen(out);
      snprintf(out + len, size - len, "%s the %s feature is not active", 1 < n ? ", and" : " and", feature);
      return;
    }
  }
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
static void keyless_401(void) {
  int fails = CT_FAILS;
  voxgig_value* config = make_config();
  voxgig_value* options = at_home(getp(config, "options"));
  const char* required[CT_SET_IDS + 1];
  const char* nl[CT_SET_IDS + 1];
  size_t ncred = first_named("credential", required);
  size_t nn = first_named("needs", nl);
  if (first_signs()) {
    printf("keyless: skipped, the first scheme signs, which the hmac feature does\n");
    return;
  }
  if (resolved_config()) return;
  if (keyed_config(options)) {
    printf("keyless: skipped, this SDK's config sets a credential\n");
    return;
  }

  char named[512] = "";
  for (size_t i = 0; i < nn; i++) {
    if (0 < i) strncat(named, " and ", sizeof(named) - strlen(named) - 1);
    strncat(named, nl[i], sizeof(named) - strlen(named) - 1);
  }
  const char* bare = "request: 401: Unauthorized";
  char want[1024];

  if (0 == ncred) {
    if (0 == nn) snprintf(want, sizeof(want), "%s", bare);
    else unset_said(want, sizeof(want), nl, nn);
    char* got = answer_401(v_map(), NULL, NULL);
    CHECK_STR_EQ(got, want, "keyless 401: the keyless client's error");
    free(got);
    if (fails != CT_FAILS) return;
    printf("keyless: 401 names %s\n", 0 == nn ? "no option" : named);
    if (1 < nn) {
      // Only the options the client has not set are named.
      voxgig_value* only = v_map();
      char others[512] = "";
      for (size_t i = 1; i < nn; i++) {
        const char* other = nl[i];
        if (1 < i) strncat(others, " and ", sizeof(others) - strlen(others) - 1);
        strncat(others, other, sizeof(others) - strlen(others) - 1);
        option_place(only, home_of(other), v_str("k1"));
      }
      unset_said(want, sizeof(want), nl, 1);
      char* one = answer_401(only, NULL, NULL);
      CHECK_STR_EQ(one, want, "keyless 401: the error names only the options not set");
      free(one);
      if (fails != CT_FAILS) return;
      printf("keyless: 401 with %s set names %s\n", others, nl[0]);
    }
  }
  if (0 < nn) {
    snprintf(want, sizeof(want), "%s: auth is switched off for this client", bare);
    char* got = answer_401(cmap(1, "auth", off()), NULL, NULL);
    CHECK_STR_EQ(got, want, "keyless 401: the error with auth off");
    free(got);
    if (fails != CT_FAILS) return;
    printf("keyless: 401 with auth off says so\n");
  }
  char* keyed = answer_401(first_keys("k1"), NULL, NULL);
  CHECK_STR_EQ(keyed, bare, "keyless 401: the error with a credential");
  if (fails == CT_FAILS) printf("keyless: 401 with a credential reads %s\n", keyed);
  free(keyed);
  if (0 < ncred || fails != CT_FAILS) return;

  // What the caller sets under the scheme's name goes out where the client
  // places no credential and gives way to the one it places, once either way,
  // and the refusal names no option. A set of several schemes has no one name.
  voxgig_list* firsts = first_schemes();
  size_t held = NULL == firsts ? 0 : firsts->len;
  voxgig_value* scheme = 0 == held ? cmap(1, "auth", getp(options, "auth")) : firsts->items[0];
  const char* name = get_str(getp(scheme, "auth"), "name");
  // The config omits the name where it is the default.
  if (1 < held || (0 == nn && (NULL == name || '\0' == name[0]))) {
    printf("keyless: 401 with the caller's own credential: none, the first set has no one name\n");
    return;
  }
  const char* states[3] = { "no key", "auth off", "a key" };
  int sent = 0, replaced = 0, read = 0;
  for (int w = 0; w < way_count(scheme); w++) {
    for (int s = 0; s < 3; s++) {
      voxgig_value* given = 2 == s ? first_keys("k1") : v_map();
      if (1 == s) place(given, "auth.active", v_bool(false), false);
      char* said = answer_401(with_way(given, scheme, "OWN01", w), scheme, NULL);
      snprintf(want, sizeof(want), "keyless 401: the caller's own %s, %s", ct_placed(scheme), states[s]);
      if (2 == s) {
        carries_one(scheme, "OWN01", want);
        replaced++;
      } else {
        carries(scheme, "OWN01", want);
        sent++;
      }
      CHECK_STR_EQ(said, bare, want);
      read++;
      free(said);
    }
  }
  if (fails != CT_FAILS) return;
  printf("keyless: 401 with the caller's own %s: sent %d, replaced %d, bare %d\n", ct_placed(scheme), sent,
    replaced, read);
}

// A value of the kind an option's earlier form took, beneath a path no option has.
static voxgig_value* earlier_value(const char* from) {
  if (0 == strcmp(from, "null")) return v_null();
  if (0 == strcmp(from, "map")) return cmap(1, "earlier", v_str("x"));
  if (0 == strcmp(from, "list")) return clist(1, v_str("x"));
  if (0 == strcmp(from, "number")) return v_num(2);
  if (0 == strcmp(from, "boolean")) return v_bool(true);
  return v_str("2");
}

static bool was_of(const OptionEntry* e, const char* at) {
  for (size_t w = 0; NULL != e->was && NULL != e->was[w]; w++) {
    if (0 == strcmp(e->was[w], at)) return true;
  }
  return false;
}

static int path_cmp(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

// Each map an option with a default sits in: an empty one is filled, and a
// value of another kind is refused, never replaced by the defaults. So is one
// in place of the feature map that test mode switches the mock on in.
static void map_refusals(void) {
  int fails = CT_FAILS;
  char* maps[64];
  size_t nmaps = 0;
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    if (!e->active || NULL == e->dflt) continue;
    for (const char* dot = strchr(e->path, '.'); NULL != dot; dot = strchr(dot + 1, '.')) {
      size_t n = (size_t)(dot - e->path);
      bool seen = false;
      for (size_t k = 0; k < nmaps && !seen; k++) seen = n == strlen(maps[k]) && 0 == strncmp(maps[k], e->path, n);
      if (seen || nmaps == sizeof(maps) / sizeof(maps[0])) continue;
      maps[nmaps] = (char*)malloc(n + 1);
      memcpy(maps[nmaps], e->path, n);
      maps[nmaps++][n] = '\0';
    }
  }
  qsort(maps, nmaps, sizeof(maps[0]), path_cmp);
  CHECK(0 < nmaps, "this SDK's table has no option with a default inside a map");

  char* offpath = path_of("auth.active");
  char msg[512];
  for (size_t k = 0; k < nmaps; k++) {
    voxgig_value* given = v_map();
    option_place(given, maps[k], v_map());
    option_place(given, offpath, v_bool(false));
    PNError* err = NULL;
    voxgig_value* made = construct_raw_in(construct_config(), given, &err);
    snprintf(msg, sizeof(msg), "an empty %s: %s", maps[k], NULL == err ? "" : err->msg);
    CHECK(NULL != made, msg);
    size_t n = strlen(maps[k]);
    for (size_t i = 0; NULL != made && i < OPTION_COUNT; i++) {
      const OptionEntry* e = &OPTION_ENTRIES[i];
      if (!e->active || NULL == e->dflt || 0 != strncmp(e->path, maps[k], n) || '.' != e->path[n]) continue;
      CHECK(voxgig_equals(at(made, e->path), json_parse(e->dflt)), e->path);
    }
  }
  free(offpath);

  const OptionEntry* feature = option_entry("feature");
  const OptionEntry* testactive = option_entry("test.active");
  char* ftest = path_of("feature.test");
  const char* tested[2] = { NULL == feature ? NULL : feature->path, ftest };
  size_t ncases = 0;
  for (size_t k = 0; k < nmaps + 1; k++) {
    for (int v = 0; v < 2; v++) {
      voxgig_value* given = v_map();
      const char* path = k < nmaps ? maps[k] : tested[v];
      if (NULL == path || NULL == testactive) continue;
      if (k < nmaps) {
        option_place(given, path, 0 == v ? v_num(123) : v_str("x"));
      } else {
        option_place(given, path, v_num(5));
        option_place(given, testactive->path, v_bool(true));
      }
      PNError* err = NULL;
      voxgig_value* made = construct_raw_in(construct_config(), given, &err);
      snprintf(msg, sizeof(msg), "%s: %s", path, NULL == err ? "a client was made" : err->msg);
      CHECK(NULL == made && NULL != err && 0 == strcmp(err->code, "options_invalid"), msg);
      ncases++;
    }
  }
  free(ftest);
  for (size_t k = 0; k < nmaps; k++) free(maps[k]);
  if (fails == CT_FAILS) {
    printf("construction: refused %zu value(s) given where a map is expected\n", ncases);
  }
}

// Why a caller who sets a path no scheme reads is refused: the first option in
// the table that no scheme reads and that sits there.
static const char* unused_at(const char* at) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    if (NULL != e->unused && (0 == strcmp(e->path, at) || was_of(e, at))) return e->unused;
  }
  return "";
}

// Where an option set at a former path is set now: each option that names it. Malloc'd.
static char* moved_to(const char* at) {
  const char** paths = (const char**)malloc((OPTION_COUNT + 1) * sizeof(const char*));
  size_t n = 0;
  size_t len = 1;
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    if (e->active && was_of(e, at)) {
      paths[n++] = e->path;
      len += strlen(e->path) + 4;
    }
  }
  qsort(paths, n, sizeof(paths[0]), path_cmp);
  char* out = (char*)calloc(len, 1);
  for (size_t i = 0; i < n; i++) {
    if (0 < i) strcat(out, " or ");
    strcat(out, paths[i]);
  }
  free(paths);
  return out;
}

// Options with auth off, at the paths this SDK sets them, and value set at a raw path.
static voxgig_value* off_with(const char* path, voxgig_value* value) {
  voxgig_value* given = at_path(cmap(1, "auth", off()));
  option_place(given, path, value);
  return given;
}

// Each option the model moved, retyped or retired: set where it was, set as it
// was, or set at all, construction is refused, naming where it is set now or
// what to pass.
static void option_refusals(void) {
  int fails = CT_FAILS;
  int moved = 0, earlier = 0, retired = 0, unused = 0;
  char want[1024];
  char msg[1024];
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    for (size_t w = 0; e->active && NULL != e->was && NULL != e->was[w]; w++) {
      PNError* err = NULL;
      voxgig_value* made = construct_raw_in(construct_config(), off_with(e->was[w], v_str("x")), &err);
      // The deepest key set is the one refused, though a map beneath another
      // moved option sets that option too.
      char* to = moved_to(e->was[w]);
      snprintf(want, sizeof(want), ": the %s option has moved: set %s instead", e->was[w], to);
      free(to);
      snprintf(msg, sizeof(msg), "%s: %s", want, NULL == err ? "no refusal" : err->msg);
      CHECK(NULL == made && NULL != err && 0 == strcmp(err->code, "option_moved") && ends_with(err->msg, want), msg);
      moved++;
    }
    if (NULL != e->earlier) {
      PNError* err = NULL;
      voxgig_value* made = construct_raw_in(construct_config(),
        off_with(e->earlier->at, earlier_value(e->earlier->from)), &err);
      snprintf(want, sizeof(want), ": the %s option %s", e->earlier->at, e->earlier->text);
      snprintf(msg, sizeof(msg), "%s: %s", want, NULL == err ? "no refusal" : err->msg);
      CHECK(NULL == made && NULL != err && 0 == strcmp(err->code, e->earlier->code) && ends_with(err->msg, want),
        msg);
      earlier++;
    }
    if (NULL != e->retired) {
      snprintf(want, sizeof(want), "the %s option is retired%s%s", e->path,
        '\0' == e->retired[0] ? "" : ": ", e->retired);
      refused_raw(off_with(e->path, v_str("x")), "option_retired", want, want);
      retired++;
    }
    for (size_t w = 0; NULL != e->unused && (0 == w || (NULL != e->was && NULL != e->was[w - 1])); w++) {
      const char* at = 0 == w ? e->path : e->was[w - 1];
      char* to = moved_to(at);
      if ('\0' == to[0]) {
        snprintf(want, sizeof(want), ": the %s option is not used: %s", at, unused_at(at));
        refused_raw(off_with(at, v_str("x")), "option_unused", want, want);
        unused++;
      }
      free(to);
    }
  }
  if (fails == CT_FAILS) {
    printf("options: refused %d moved, %d in an earlier form, %d retired, %d unused\n",
           moved, earlier, retired, unused);
  }
}

#define CT_FEATURES 64

static void switch_feature(voxgig_value* opts, const char* name, bool on) {
  char id[256];
  snprintf(id, sizeof(id), "feature.%s.active", name);
  char* path = path_of(id);
  place(opts, path, v_bool(on), false);
  free(path);
}

// Options for a live client that turns each of these features on.
static voxgig_value* turning_on(const char* const* names, size_t n, bool testmode) {
  voxgig_value* opts = as_given(cmap(2, "base", v_str("https://required.example.test"), "auth", off()));
  for (size_t i = 0; i < n; i++) switch_feature(opts, names[i], true);
  if (testmode) {
    char* path = path_of("test.active");
    place(opts, path, v_bool(true), false);
    free(path);
  }
  return opts;
}

static voxgig_value* turning_off(const char* name) {
  voxgig_value* opts = turning_on(NULL, 0, false);
  switch_feature(opts, name, false);
  return opts;
}

// Where a feature is switched on beneath its own block; NULL where the option sits elsewhere.
static const char* inside_block(const char* name, const char* path) {
  char block[320];
  char* feature = path_of("feature");
  snprintf(block, sizeof(block), "%s.%s.", feature, name);
  free(feature);
  return 0 == strncmp(path, block, strlen(block)) ? path + strlen(block) : NULL;
}

// The config as a model that turns the feature on leaves it.
static voxgig_value* switched_on(const char* name) {
  voxgig_value* config = make_config();
  char id[256], where[512];
  snprintf(id, sizeof(id), "feature.%s.active", name);
  char* path = path_of(id);
  const char* inside = inside_block(name, path);
  if (NULL == inside) snprintf(where, sizeof(where), "options.%s", path);
  else snprintf(where, sizeof(where), "feature.%s.options.%s", name, inside);
  place(config, where, v_bool(true), false);
  free(path);
  return config;
}

// The first option a client with these features on has to set and starts without.
static const OptionEntry* wanted(voxgig_value* held, const char* const* on, size_t n) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    voxgig_value* val = NULL;
    bool unset = !option_lookup(held, e->path, &val) || voxgig_is_null(val) || v_str_eq(val, "");
    if (e->required && unset && (NULL == e->feature || holds(on, n, e->feature))) return e;
  }
  return NULL;
}

static void judge_required(voxgig_value* config, voxgig_value* options, const OptionEntry* want, int* count) {
  PNError* err = NULL;
  voxgig_value* opts = construct_raw_in(config, options, &err);
  if (NULL == want) {
    CHECK(NULL != opts && NULL == err, NULL == err ? "a client that needs no required option" : err->msg);
    count[1]++;
    return;
  }
  char says[512];
  snprintf(says, sizeof(says), ": the %s option is required", want->path);
  refused_err(err, NULL != opts, "option_required", says, NULL, says);
  count[0]++;
}

// A client outside test mode has to set a required option, and one of a
// feature's only where it turns the feature on, however it does.
static void a_required_option(void) {
  int fails = CT_FAILS;
  bool any = false;
  const char* names[CT_FEATURES];
  size_t n = 0;
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    any = any || e->required;
    if (e->required && NULL != e->feature && 0 != strcmp("test", e->feature) && n < CT_FEATURES - 1 &&
        !holds(names, n, e->feature)) names[n++] = e->feature;
  }
  if (!any) {
    printf("required: skipped, this SDK requires no option\n");
    return;
  }

  // A test client is refused for none, and shows which start with no value.
  PNError* err = NULL;
  voxgig_value* held = construct_raw_in(make_config(), turning_on(names, n, true), &err);
  CHECK(NULL != held && NULL == err, NULL == err ? "a test client" : err->msg);
  voxgig_value* starts = construct_raw_in(make_config(), turning_on(NULL, 0, true), &err);
  CHECK(NULL != starts && NULL == err, NULL == err ? "a test client" : err->msg);
  if (NULL == held || NULL == starts) return;
  const char* own[CT_FEATURES];
  size_t nown = 0;
  for (size_t i = 0; i < n; i++) {
    char id[256];
    snprintf(id, sizeof(id), "feature.%s.active", names[i]);
    char* path = path_of(id);
    voxgig_value* on = NULL;
    if (option_lookup(starts, path, &on) && voxgig_is_bool(on) && voxgig_as_bool(on)) own[nown++] = names[i];
    free(path);
  }

  int count[2] = { 0, 0 };
  judge_required(make_config(), turning_on(NULL, 0, false), wanted(held, own, nown), count);
  for (size_t i = 0; i < n; i++) {
    const char* with[CT_FEATURES];
    size_t others = 0;
    for (size_t o = 0; o < nown; o++) {
      if (0 != strcmp(own[o], names[i])) with[others++] = own[o];
    }
    with[others] = names[i];
    const OptionEntry* on = wanted(held, with, others + 1);
    const OptionEntry* off_ = wanted(held, with, others);
    judge_required(make_config(), turning_on(&names[i], 1, false), on, count);
    judge_required(switched_on(names[i]), turning_on(NULL, 0, false), on, count);
    judge_required(make_config(), turning_off(names[i]), off_, count);
    judge_required(switched_on(names[i]), turning_off(names[i]), off_, count);

    char id[256];
    snprintf(id, sizeof(id), "feature.%s.active", names[i]);
    char* path = path_of(id);
    const char* inside = inside_block(names[i], path);
    if (NULL != inside && 0 == strcmp("active", inside)) {
      voxgig_value* listed = turning_on(NULL, 0, false);
      char* block = path_of("feature");
      place(listed, block, clist(1, cmap(2, "name", v_str(names[i]), "active", v_bool(true))), true);
      judge_required(make_config(), listed, on, count);
      free(block);
    }
    free(path);
  }
  if (fails == CT_FAILS) {
    printf("required: refused %d client(s), created %d with its feature off\n", count[0], count[1]);
  }
}

static bool switched(voxgig_value* opts, const char* name) {
  char id[256];
  snprintf(id, sizeof(id), "feature.%s.active", name);
  char* path = path_of(id);
  voxgig_value* on = NULL;
  bool out = option_lookup(opts, path, &on) && voxgig_is_bool(on) && voxgig_as_bool(on);
  free(path);
  return out;
}

// A feature that starts has the settings the model gives it, whether its switch
// alone is given or the model starts it, and wherever this SDK sets the switch.
static void model_settings(void) {
  int fails = CT_FAILS, held = 0;
  voxgig_value* carried = getp(make_config(), "feature");
  voxgig_map* features = voxgig_is_map(carried) ? voxgig_as_map(carried) : NULL;
  size_t n = NULL == features ? 0 : features->len;
  char* block = path_of("feature");
  for (size_t on = 0; on <= n; on++) {
    const char* name = on < n ? features->entries[on].key : NULL;
    voxgig_value* options = filled(turning_on(&name, on < n ? 1 : 0, false), NULL);
    PNError* err = NULL;
    voxgig_value* made = construct_raw_in(make_config(), options, &err);
    CHECK(NULL != made && NULL == err, NULL == err ? "features: a client" : err->msg);
    for (size_t f = 0; NULL != made && f < n; f++) {
      voxgig_value* own = getp(features->entries[f].value, "options");
      if (!voxgig_is_map(own) || !switched(made, features->entries[f].key)) continue;
      for (size_t i = 0; i < voxgig_as_map(own)->len; i++) {
        voxgig_map_entry* each = &voxgig_as_map(own)->entries[i];
        voxgig_value* val = NULL;
        char path[512];
        snprintf(path, sizeof(path), "%s.%s.%s", block, features->entries[f].key, each->key);
        if (0 == strcmp("active", each->key) || option_lookup(options, path, &val)) continue;
        CHECK(option_lookup(made, path, &val) && voxgig_equals(each->value, val), path);
        held++;
      }
    }
  }
  free(block);
  if (fails == CT_FAILS) printf("features: a client held %d setting(s) of the model\n", held);
}

// Whether this SDK's table refuses a key as given: set at a former path, in a
// former form, or retired.
static bool refuses(const char* at_, voxgig_value* value, const char* code) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    const OptionEarlier* form = e->earlier;
    bool formed = NULL != form && 0 == strcmp(form->at, at_) && 0 == strcmp(form->code, code);
    if (0 == strcmp(code, "option_moved")) {
      if ((e->active && was_of(e, at_)) || formed) return true;
    } else if (0 == strcmp(code, "option_retired")) {
      if (NULL != e->retired && 0 == strcmp(e->path, at_)) return true;
    } else if (formed && (0 == strcmp(form->from, "null")) == voxgig_is_null(value)) {
      return true;
    }
  }
  return false;
}

// The refusals a caller of an earlier release meets first, word for word.
static void earlier_forms(void) {
  int fails = CT_FAILS;
  char* pprefix = path_of("path.prefix");
  char* psuffix = path_of("path.suffix");
  char* pbuffer = path_of("limit.buffer");
  char* pname = path_of("server.name");
  char* pvariable = path_of("server.variable");
  char moved[5][256];
  snprintf(moved[0], sizeof(moved[0]), "has moved: set %s instead", pprefix);
  snprintf(moved[1], sizeof(moved[1]), "has moved: set %s instead", psuffix);
  snprintf(moved[2], sizeof(moved[2]), "has moved: set %s instead", pbuffer);
  snprintf(moved[3], sizeof(moved[3]), "has moved: set %s instead", pname);
  snprintf(moved[4], sizeof(moved[4]), "has moved: set %s instead", pvariable);
  struct { const char* at; voxgig_value* value; const char* code; const char* words; } cases[] = {
    { "prefix", v_str("/v1"), "option_moved", moved[0] },
    { "suffix", v_str(".json"), "option_moved", moved[1] },
    { "maxBuffer", v_num(10), "option_moved", moved[2] },
    { "server", v_str("sandbox"), "option_moved", moved[3] },
    { "server", cmap(1, "region", v_str("us")), "option_moved", moved[4] },
    { "auth", v_null(), "option_retyped", "is a map now: pass { active: false } in place of null" },
    { "allow.op", v_str("load,list"), "option_retyped",
      "is a list now: pass ['load', 'list'] in place of 'load,list'" },
    { "allow.method", v_str("GET,POST"), "option_retyped",
      "is a list now: pass ['GET', 'POST'] in place of 'GET,POST'" },
    { "clean.keys", v_str("key,secret"), "option_retyped",
      "is a list now: pass ['key', 'secret'] in place of 'key,secret'" },
    { "clean.hint", v_str("2"), "option_retyped", "is an integer now: pass 2 in place of '2'" },
    { "entity", v_map(), "option_retired", "is retired: no client reads it" },
  };
  int pinned = 0;
  char want[512];
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    if (!refuses(cases[i].at, cases[i].value, cases[i].code)) {
      printf("options: %s is not refused as %s in this SDK\n", cases[i].at, cases[i].code);
      continue;
    }
    voxgig_value* given = v_map();
    option_place(given, cases[i].at, cases[i].value);
    PNError* err = NULL;
    voxgig_value* made = construct_raw_in(construct_config(), given, &err);
    snprintf(want, sizeof(want), "Probe: the %s option %s", cases[i].at, cases[i].words);
    CHECK(NULL == made, want);
    CHECK(NULL != err && 0 == strcmp(err->code, cases[i].code), NULL == err ? want : err->msg);
    CHECK_STR_EQ(NULL == err ? NULL : err->msg, want, "the earlier form's refusal, word for word");
    pinned++;
  }
  free(pprefix);
  free(psuffix);
  free(pbuffer);
  free(pname);
  free(pvariable);
  if (fails == CT_FAILS) printf("options: %d earlier form(s) refused word for word\n", pinned);
}

// Given several keys it refuses, a constructor names the deepest, and of keys
// as deep, the first in its option table: test.entity before entity, though
// entity comes first.
static void deepest_key(void) {
  int fails = CT_FAILS;
  if (!refuses("entity", v_map(), "option_retired") || !refuses("test.entity", v_map(), "option_retired")) {
    printf("options: deepest skipped, entity and test.entity are not both retired here\n");
    return;
  }
  const char* reason = NULL;
  for (size_t i = 0; NULL == reason && i < OPTION_COUNT; i++) {
    if (0 == strcmp(OPTION_ENTRIES[i].path, "test.entity")) reason = OPTION_ENTRIES[i].retired;
  }
  if (NULL == reason) reason = "";
  char want[512];
  snprintf(want, sizeof(want), "Probe: the test.entity option is retired: %s", reason);
  // Each pair is given in both orders: the table decides, not the caller.
  for (int reverse = 0; reverse < 2; reverse++) {
    PNError* err = NULL;
    voxgig_value* given = reverse
      ? cmap(2, "test", cmap(1, "entity", v_map()), "entity", v_map())
      : cmap(2, "entity", v_map(), "test", cmap(1, "entity", v_map()));
    voxgig_value* made = construct_raw_in(construct_config(), given, &err);
    CHECK(NULL == made, "a client was made with entity and test.entity set");
    CHECK(NULL != err && 0 == strcmp(err->code, "option_retired"), NULL == err ? want : err->msg);
    CHECK_STR_EQ(NULL == err ? NULL : err->msg, want, "the deepest key is refused");
  }

  const char* first = NULL;
  for (size_t i = 0; NULL == first && i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    if (NULL != e->retired && 0 == strcmp(e->path, "entity")) first = e->path;
    for (size_t w = 0; NULL == first && e->active && NULL != e->was && NULL != e->was[w]; w++) {
      if (0 == strcmp(e->was[w], "prefix") || 0 == strcmp(e->was[w], "maxBuffer")) first = e->was[w];
    }
  }
  char said[256];
  snprintf(said, sizeof(said), ": the %s option ", NULL == first ? "" : first);
  for (int reverse = 0; reverse < 2; reverse++) {
    PNError* err = NULL;
    voxgig_value* given = reverse
      ? cmap(3, "maxBuffer", v_num(1), "prefix", v_str("/v1"), "entity", v_map())
      : cmap(3, "entity", v_map(), "prefix", v_str("/v1"), "maxBuffer", v_num(1));
    voxgig_value* made = construct_raw_in(construct_config(), given, &err);
    CHECK(NULL == made && NULL != first && NULL != err && NULL != strstr(err->msg, said),
      NULL == err ? "expected a refusal" : err->msg);
  }
  if (fails == CT_FAILS) printf("options: the deepest key refused, then the first in the table\n");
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
    for (char* c = name; '\0' != *c; c++) *c = (char)ascii_lower((unsigned char)*c);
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
// depth or a new map in their place, or the copy sdk_options returns,
// reaches neither a request nor a later sdk_options.
static void written(void) {
  int fails = CT_FAILS;
  const char* before = "http://before.example.test";
  const char* after = "http://after.example.test";
  char* headers = path_of("headers");
  char hpath[256];
  snprintf(hpath, sizeof(hpath), "%s.x-written", headers);
  char* bpath = path_of("base");
  const char* labels[] = { "a header added inside the root context's options",
    "base replaced in the copy sdk_options returns",
    "a new map assigned to the root context's options" };
  char msg[512];
  for (int c = 0; c < 3; c++) {
    PNError* err = NULL;
    ProjectNameSDK* client = projectname_sdk_new(at_path(cmap(5,
      "auth", cmap(1, "active", v_bool(false)),
      "base", v_str(before),
      "path", cmap(2, "prefix", v_str(""), "suffix", v_str("")),
      "headers", cmap(1, "x-kept", v_str("kept")),
      "system", cmap(1, "fetch", vfn(written_fetch, NULL)))), &err);
    snprintf(msg, sizeof(msg), "options written: %s, the client is created", labels[c]);
    CHECK(NULL != client && NULL == err, msg);
    if (NULL == client) continue;
    Context* root = sdk_get_root_ctx(client);
    const char* path = 0 == c ? hpath : bpath;
    const char* value = 0 == c ? "written" : after;
    voxgig_value* into = 1 == c ? sdk_options(client) : root->options;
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

    voxgig_value* read = at_home(sdk_options(client));
    snprintf(msg, sizeof(msg), "options written: %s, sdk_options reads the base built with", labels[c]);
    CHECK(v_str_eq(getp(read, "base"), before), msg);
    snprintf(msg, sizeof(msg), "options written: %s, sdk_options reads no header written in", labels[c]);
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
    for (char* c = name; '\0' != *c; c++) *c = (char)ascii_lower((unsigned char)*c);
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
    "auth", cmap(1, "active", v_bool(false)),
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

// ---- sets -----------------------------------------------------------------

static const char* name_of(voxgig_value* node) {
  const char* name = get_str(node, "name");
  return NULL == name ? "" : name;
}

static bool set_signing(voxgig_value* set) {
  voxgig_list* held = ct_set_schemes(set);
  for (size_t i = 0; NULL != held && i < held->len; i++) {
    if (v_str_eq(getp(held->items[i], "kind"), "hmac")) return true;
  }
  return false;
}

static size_t set_count(voxgig_value* set, const char* key) {
  voxgig_value* ids = getp(set, key);
  return v_is_list(ids) ? voxgig_as_list(ids)->len : 0;
}

static bool has_feature(const char* name) {
  return v_is_map(getpath2(shared_config(), "feature", name));
}

// What a set is refused without, by path, each quoted and joined by and.
// Malloc'd.
static char* required_paths(voxgig_value* set, const char* quote) {
  voxgig_value* ids = getp(set, "credential");
  voxgig_list* l = v_is_list(ids) ? voxgig_as_list(ids) : NULL;
  char out[1024] = "";
  for (size_t i = 0; NULL != l && i < l->len; i++) {
    if (0 < i) strncat(out, " and ", sizeof(out) - strlen(out) - 1);
    strncat(out, quote, sizeof(out) - strlen(out) - 1);
    strncat(out, option_path(voxgig_is_string(l->items[i]) ? voxgig_as_string(l->items[i]) : ""),
      sizeof(out) - strlen(out) - 1);
    strncat(out, quote, sizeof(out) - strlen(out) - 1);
  }
  return strdup(out);
}

// The options with a base of their own, which leaves the set to the caller
// and the values.
static voxgig_value* with_base(voxgig_value* options) {
  voxgig_value* given = v_clone(options);
  place(given, "base", v_str(KEYLESS_BASE), false);
  return given;
}

// The set a client of this SDK's own config chooses for these options.
static const char* chosen(voxgig_value* options) {
  PNError* err = NULL;
  voxgig_value* made = construct_in(make_config(), with_base(options), &err);
  if (NULL == made) {
    char msg[1024];
    snprintf(msg, sizeof(msg), "no client: %s: %s", NULL == err ? "" : err->code, NULL == err ? "" : err->msg);
    CHECK(false, msg);
    return "";
  }
  voxgig_value* name = at(made, "auth.scheme");
  return voxgig_is_string(name) ? voxgig_as_string(name) : "";
}

static void refused_by(voxgig_value* options, const char* code, const char* w1, const char* w2) {
  char* shown = voxgig_jsonify(options, NULL);
  refused_in(make_config(), with_base(options), code, w1, w2, shown);
  free(shown);
}

// The options with auth naming a set, its other auth options gone.
static voxgig_value* naming(voxgig_value* options, const char* set) {
  place(options, "auth", cmap(1, "scheme", v_str(set)), true);
  return options;
}

// A value for each option a set's schemes read, and the signer on where the
// set signs and this SDK carries it.
static voxgig_value* keys_of(voxgig_value* set) {
  voxgig_value* keys = v_map();
  const char* ids[CT_SET_IDS + 1];
  set_ids(set, ids);
  for (size_t i = 0; NULL != ids[i]; i++) place(keys, option_path(ids[i]), v_str("v1"), false);
  if (set_signing(set) && has_feature("hmac")) {
    char* path = path_of("feature.hmac.active");
    place(keys, path, v_bool(true), false);
    free(path);
  }
  return keys;
}

// The options with the secrets and station features off, where this SDK carries
// them: a model that switches one on exempts every client from the refusal.
static voxgig_value* quietly(voxgig_value* options) {
  for (size_t i = 0; i < 2; i++) {
    if (!has_feature(RESOLVERS[i])) continue;
    char id[64];
    snprintf(id, sizeof(id), "feature.%s.active", RESOLVERS[i]);
    char* path = path_of(id);
    place(options, path, v_bool(false), false);
    free(path);
  }
  return options;
}

// Whether a client of a set can be built outside test mode.
static bool buildable(voxgig_value* set) {
  return !set_signing(set) || has_feature("hmac") || 0 == set_count(set, "credential");
}

// A set is named by its schemes' declared names joined by +, in any order; a
// set of one scheme by that name, or by a kind no other scheme has. A name no
// set sends alone, an unknown name and a shared kind are refused, listing the sets.
static void auth_scheme_names_a_set(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_sets();
  size_t nsets = NULL == all ? 0 : all->len;
  size_t named = 0;
  for (size_t i = 0; i < nsets; i++) {
    if ('\0' != name_of(all->items[i])[0] && buildable(all->items[i])) named++;
  }
  if (0 == named) {
    printf("sets: skipped, this SDK declares no named set\n");
    return;
  }
  // Each scheme the sets declare, once by name, the last declaration kept.
  voxgig_value* declared[64];
  size_t nd = 0;
  for (size_t i = 0; i < nsets; i++) {
    voxgig_list* held = ct_set_schemes(all->items[i]);
    for (size_t k = 0; NULL != held && k < held->len; k++) {
      size_t at_ = nd;
      for (size_t d = 0; d < nd; d++) {
        if (0 == strcmp(name_of(declared[d]), name_of(held->items[k]))) at_ = d;
      }
      if (at_ == nd && nd < 64) nd++;
      if (at_ < 64) declared[at_] = held->items[k];
    }
  }
  int bykind = 0;
  char msg[1024];
  for (size_t i = 0; i < nsets; i++) {
    voxgig_value* set = all->items[i];
    if ('\0' == name_of(set)[0] || !buildable(set)) continue;
    voxgig_list* held = ct_set_schemes(set);
    char reversed[512] = "";
    for (size_t k = held->len; 0 < k; k--) {
      if (k < held->len) strncat(reversed, "+", sizeof(reversed) - strlen(reversed) - 1);
      strncat(reversed, name_of(held->items[k - 1]), sizeof(reversed) - strlen(reversed) - 1);
    }
    const char* names[2] = { name_of(set), reversed };
    for (int n = 0; n < 2; n++) {
      CHECK_STR_EQ(chosen(naming(keys_of(set), names[n])), name_of(set), names[n]);
    }
    const char* kind = get_str(held->items[0], "kind");
    size_t many = 0;
    bool isname = false;
    for (size_t d = 0; NULL != kind && d < nd; d++) {
      if (v_str_eq(getp(declared[d], "kind"), kind)) many++;
      if (0 == strcmp(name_of(declared[d]), kind)) isname = true;
    }
    if (1 == held->len && 1 == many && !isname) {
      CHECK_STR_EQ(chosen(naming(keys_of(set), kind)), name_of(set), kind);
      bykind++;
    }
  }
  char listed[1024] = "";
  for (size_t i = 0; i < nsets; i++) {
    if (0 < i) strncat(listed, ", ", sizeof(listed) - strlen(listed) - 1);
    strncat(listed, name_of(all->items[i]), sizeof(listed) - strlen(listed) - 1);
  }
  refused_by(naming(v_map(), "zznoset"), "scheme_unknown", "'zznoset'", listed);
  const char* inner = NULL;
  for (size_t d = 0; NULL == inner && d < nd; d++) {
    bool alone = false;
    for (size_t i = 0; !alone && i < nsets; i++) {
      voxgig_list* held = ct_set_schemes(all->items[i]);
      alone = NULL != held && 1 == held->len && 0 == strcmp(name_of(held->items[0]), name_of(declared[d]));
    }
    if (!alone) inner = name_of(declared[d]);
  }
  if (NULL != inner) {
    const char* holder = "";
    for (size_t i = 0; '\0' == holder[0] && i < nsets; i++) {
      voxgig_list* held = ct_set_schemes(all->items[i]);
      for (size_t k = 0; NULL != held && k < held->len; k++) {
        if (0 == strcmp(name_of(held->items[k]), inner)) holder = name_of(all->items[i]);
      }
    }
    snprintf(msg, sizeof(msg), "'%s'", inner);
    refused_by(naming(v_map(), inner), "scheme_unknown", msg, holder);
  }
  const char* shared = NULL;
  for (size_t d = 0; NULL == shared && d < nd; d++) {
    const char* kind = get_str(declared[d], "kind");
    size_t many = 0;
    bool isname = false;
    for (size_t e = 0; NULL != kind && e < nd; e++) {
      if (v_str_eq(getp(declared[e], "kind"), kind)) many++;
      if (0 == strcmp(name_of(declared[e]), kind)) isname = true;
    }
    if (1 < many && !isname) shared = kind;
  }
  if (NULL != shared) {
    snprintf(msg, sizeof(msg), "'%s'", shared);
    refused_by(naming(v_map(), shared), "scheme_ambiguous", msg, NULL);
  }
  if (fails == CT_FAILS) {
    printf("sets: named %zu set(s), %d by kind, refused %d name(s)\n", named, bykind,
      1 + (NULL == inner ? 0 : 1) + (NULL == shared ? 0 : 1));
  }
}

// With none named, the server in use names the set; else the first set whose
// every option has a value; else the first, sent with what it has.
static void with_no_set_named_the_first_whose_every_option_has_a_value(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_sets();
  size_t nsets = NULL == all ? 0 : all->len;
  size_t usable = 0;
  for (size_t i = 0; i < nsets; i++) usable += buildable(all->items[i]) ? 1 : 0;
  if (nsets < 2 || usable < 2) {
    printf("sets: skipped, this SDK declares one set\n");
    return;
  }
  int met = 0;
  for (size_t i = 0; i < nsets; i++) {
    voxgig_value* set = all->items[i];
    if (!buildable(set)) continue;
    const char* given[CT_SET_IDS + 1];
    set_ids(set, given);
    const char* expected = NULL;
    for (size_t h = 0; NULL == expected && h < nsets; h++) {
      const char* ids[CT_SET_IDS + 1];
      set_ids(all->items[h], ids);
      bool every = true;
      for (size_t k = 0; NULL != ids[k] && every; k++) {
        bool in = false;
        for (size_t g = 0; NULL != given[g] && !in; g++) in = 0 == strcmp(given[g], ids[k]);
        every = in;
      }
      if (every) expected = name_of(all->items[h]);
    }
    CHECK_STR_EQ(chosen(keys_of(set)), expected, name_of(set));
    if (NULL != expected && 0 == strcmp(expected, name_of(set))) met++;
  }
  CHECK_STR_EQ(chosen(cmap(1, "test", active(true))), name_of(all->items[0]), "test mode sends the first set");
  int byserver = 0;
  voxgig_value* servers = getp(make_config(), "servers");
  voxgig_list* sl = v_is_list(servers) ? voxgig_as_list(servers) : NULL;
  for (size_t i = 0; NULL != sl && i < sl->len; i++) {
    const char* setname = get_str(sl->items[i], "set");
    if (NULL == setname) continue;
    voxgig_value* set = NULL;
    for (size_t h = 0; NULL == set && h < nsets; h++) {
      if (0 == strcmp(name_of(all->items[h]), setname)) set = all->items[h];
    }
    if (NULL == set || !buildable(set)) continue;
    voxgig_value* opts = keys_of(set);
    place(opts, "server", cmap(1, "name", v_str(name_of(sl->items[i]))), true);
    CHECK_STR_EQ(chosen(opts), name_of(set), name_of(sl->items[i]));
    byserver++;
  }
  if (fails == CT_FAILS) {
    printf("sets: chose %d of %zu set(s) by their values, %d by the server\n", met, usable, byserver);
  }
}

// Where the project requires its credential, a client no set of which it can
// send is refused, naming every set that needs one, sets by or and options by
// and; a set the caller names is refused without its own options, by path.
static void refuses_a_client_that_can_send_no_set_naming_each(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_sets();
  size_t nsets = NULL == all ? 0 : all->len;
  size_t required = 0;
  for (size_t i = 0; i < nsets; i++) required += 0 < set_count(all->items[i], "credential") ? 1 : 0;
  if (0 == required || 0 == set_count(all->items[0], "credential")) {
    printf("sets: skipped, this SDK's project requires no credential of its first set\n");
    return;
  }
  char words[2048] = "set ";
  if (1 < required) {
    size_t k = 0;
    for (size_t i = 0; i < nsets; i++) {
      if (0 == set_count(all->items[i], "credential")) continue;
      if (0 < k++) strncat(words, ", or ", sizeof(words) - strlen(words) - 1);
      char* paths = required_paths(all->items[i], "`");
      strncat(words, paths, sizeof(words) - strlen(words) - 1);
      free(paths);
    }
  } else {
    char* paths = required_paths(all->items[0], "");
    snprintf(words, sizeof(words), "set the %s option", paths);
    free(paths);
  }
  char* aoff = auth_off();
  refused_by(quietly(v_map()), "auth_required", words, aoff);
  free(aoff);
  int named = 0;
  char msg[1024];
  for (size_t i = 0; i < nsets; i++) {
    voxgig_value* set = all->items[i];
    if (0 == set_count(set, "credential") || '\0' == name_of(set)[0] || !buildable(set)) continue;
    char* paths = required_paths(set, "");
    snprintf(msg, sizeof(msg), "set the %s option", paths);
    free(paths);
    refused_by(naming(quietly(v_map()), name_of(set)), "auth_required", msg, NULL);
    PNError* err = NULL;
    voxgig_value* made = construct_in(make_config(), with_base(naming(quietly(keys_of(set)), name_of(set))), &err);
    snprintf(msg, sizeof(msg), "%s: no client: %s", name_of(set), NULL == err ? "" : err->msg);
    CHECK(NULL != made, msg);
    named++;
  }
  if (fails == CT_FAILS) {
    printf("sets: refused naming %zu set(s), and %d named set(s) without their own options\n", required, named);
  }
}

// auth.name and auth.prefix place the credential of a set of one scheme; a
// set of several places each where the API declares it, and refuses either.
static void a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_sets();
  size_t several = 0;
  char msg[512];
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_value* set = all->items[i];
    voxgig_list* held = ct_set_schemes(set);
    if (NULL == held || held->len < 2 || !buildable(set)) continue;
    several++;
    const char* keys[2] = { "name", "prefix" };
    for (int k = 0; k < 2; k++) {
      voxgig_value* opts = keys_of(set);
      place(opts, "auth", cmap(2, "scheme", v_str(name_of(set)), keys[k], v_str("zz")), true);
      char key[32];
      snprintf(key, sizeof(key), "auth.%s", keys[k]);
      char* path = path_of(key);
      snprintf(msg, sizeof(msg), "'%s'", name_of(set));
      refused_by(opts, "set_placement", msg, path);
      free(path);
    }
  }
  if (0 == several) {
    printf("sets: skipped, every set of this SDK holds one scheme\n");
    return;
  }
  if (fails == CT_FAILS) {
    printf("sets: refused auth.name and auth.prefix for %zu set(s) of several schemes\n", several);
  }
}

static char* formed(voxgig_value* scheme, const char* value) {
  voxgig_value* auth = getp(scheme, "auth");
  const char* where = get_str(auth, "in");
  const char* prefix = NULL == where || 0 == strcmp(where, "header") ? get_str(auth, "prefix") : NULL;
  if (NULL == prefix || '\0' == prefix[0]) return strdup(value);
  size_t len = strlen(prefix) + strlen(value) + 2;
  char* out = (char*)malloc(len);
  snprintf(out, len, "%s %s", prefix, value);
  return out;
}

// With no feature placing it, each scheme of a set of several sends its own
// options where the API declares it, whether the set is named or chosen by
// its values. Of schemes that share a place the last one's credential is there.
static void a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_sets();
  size_t several = 0;
  int count = 0;
  char msg[4096];
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_value* set = all->items[i];
    voxgig_list* held = ct_set_schemes(set);
    bool placing = NULL != held && 1 < held->len;
    for (size_t k = 0; placing && k < held->len; k++) placing = ct_kinded(held->items[k], PLACING);
    if (!placing) continue;
    several++;
    voxgig_value* keys = v_map();
    for (size_t k = 0; k < held->len; k++) {
      char value[32], second[32];
      snprintf(value, sizeof(value), "ZZSET%zuA", k);
      snprintf(second, sizeof(second), "ZZSET%zuB", k);
      with_credential(keys, value, v_str_eq(getp(held->items[k], "kind"), "basic") ? second : NULL, held->items[k]);
    }
    voxgig_value* ways[2] = { naming(v_clone(keys), name_of(set)), NULL };
    if (0 == strcmp(name_of(set), chosen(keys))) ways[1] = keys;
    for (int w = 0; w < 2 && NULL != ways[w]; w++) {
      char* wire = sent_with(quietly(ways[w]), NULL, name_of(set));
      if (NULL == wire) continue;
      for (size_t k = 0; k < held->len; k++) {
        if (ct_shared(held, k, k + 1)) continue;
        voxgig_value* scheme = held->items[k];
        char value[32], pair[80];
        snprintf(value, sizeof(value), "ZZSET%zuA", k);
        snprintf(pair, sizeof(pair), "%s:ZZSET%zuB", value, k);
        char* encoded = v_str_eq(getp(scheme, "kind"), "basic") ? clean_base64(pair) : NULL;
        char* got = carried(scheme);
        char* want = formed(scheme, NULL == encoded ? value : encoded);
        snprintf(msg, sizeof(msg), "%s: %s: %s", name_of(set), name_of(scheme), wire);
        CHECK_STR_EQ(got, want, msg);
        count++;
        free(got);
        free(want);
        free(encoded);
      }
      free(wire);
    }
    voxgig_release(ways[0]);
    voxgig_release(keys);
  }
  if (0 == several) {
    printf("sets: skipped, this SDK declares no set of several schemes that each place a credential\n");
    return;
  }
  if (fails == CT_FAILS) {
    printf("sets: placed %d credential(s) of %zu set(s) of several schemes, each where its scheme declares it\n",
      count, several);
  }
}

// auth.name moves the credential of a set of one scheme. What the caller sets
// under either name goes out where the client places none, and is a value to
// clean; both names give way to a credential the client places.
static void what_a_caller_sets_under_a_renamed_credential(void) {
  int fails = CT_FAILS;
  voxgig_list* held = first_schemes();
  voxgig_value* declared = NULL == held || 1 != held->len ? NULL : first_placer();
  if (NULL == declared || keyed_config(at_home(getp(make_config(), "options")))) {
    printf("renamed: skipped, the first set of this SDK places no one credential a client could rename\n");
    return;
  }
  if (resolved_config()) return;
  voxgig_value* moved = scheme_at(ct_placed(declared), "X-App-Id");
  const char* ids[CT_SET_IDS + 1];
  bool open = 0 == first_named("credential", ids);
  const char* states[3] = { "auth off", "no key", "a key" };
  int ways = way_count(declared), sent = 0, replaced = 0;
  char label[256];
  for (int i = 0; i < 2 * ways; i++) {
    voxgig_value* scheme = i < ways ? declared : moved;
    for (int s = 0; s < 3; s++) {
      if (1 == s && !open) continue;
      voxgig_value* opts = 2 == s ? first_keys("KEYED01") : v_map();
      place(opts, "auth.name", v_str("X-App-Id"), false);
      if (0 == s) place(opts, "auth.active", v_bool(false), false);
      free(answer_401(with_way(opts, scheme, "RENAMED01", i % ways), scheme, NULL));
      snprintf(label, sizeof(label), "renamed: the caller's %s, %s", sent_as(scheme), states[s]);
      if (2 == s) {
        carries_one(moved, "RENAMED01", label);
        replaced++;
      } else {
        carries(scheme, "RENAMED01", label);
        CHECK(registered("RENAMED01"), label);
        sent++;
      }
    }
  }
  if (fails == CT_FAILS) {
    printf("renamed: the caller's %s went out %d time(s) and gave way %d time(s)\n", ct_placed(declared), sent,
      replaced);
  }
}

// A client's header replaces the default of the same name, so one goes out.
static void a_clients_header_replaces_a_default_whatever_its_case(void) {
  voxgig_value* defaults = getp(at_home(getp(make_config(), "options")), "headers");
  for (size_t i = 0; v_is_map(defaults) && i < 2 * voxgig_as_map(defaults)->len; i++) {
    char* own = spelled(voxgig_as_map(defaults)->entries[i / 2].key, 1 == i % 2);
    char* wire = sent_with(cmap(2, "auth", off(), "headers", cmap(1, own, v_str("CLIENT01"))), NULL, own);
    CHECK(sent_once(BOUND_HEADERS, own, "CLIENT01"), NULL == wire ? own : wire);
    free(wire);
    free(own);
  }
}

// What a call passes under a name, itself or as its operation's argument, goes
// out in place of the client's and of the credential, and the call is not
// changed. A query argument gives way to the credential, and is then no secret.
static void what_a_call_passes_replaces_the_clients_whatever_a_headers_case(void) {
  int fails = CT_FAILS;
  voxgig_list* held = first_schemes();
  voxgig_value* placer = first_placer();
  voxgig_value* cases[3] = { scheme_at("header", "x-probe-a"), placer, NULL };
  if (NULL != held && 1 == held->len) cases[2] = placer;
  int sent = 0;
  char path[256];
  for (int i = 0; i < 6; i++) {
    voxgig_value* scheme = cases[i / 2];
    if (NULL == scheme) continue;
    const char* name = sent_as(scheme);
    snprintf(path, sizeof(path), "/probe?%s=CALL01", name);
    voxgig_value* opts = i < 4 ? cmap(1, "auth", off()) : first_keys("KEYED01");
    with_way(opts, scheme, "CLIENT01", i % 2);
    voxgig_value* call = 1 < way_count(scheme) ? with_way(v_map(), scheme, "CALL01", 1 - i % 2)
      : 0 == i % 2 ? cmap(1, "query", cmap(1, name, v_str("CALL01"))) : cmap(1, "path", v_str(path));
    char* passed = voxgig_jsonify(call, NULL);
    free(sent_with(opts, call, passed));
    carries(scheme, "CALL01", passed);
    CHECK(i < 2 || registered("CALL01"), passed);
    char* after = voxgig_jsonify(call, NULL);
    CHECK_STR_EQ(after, passed, "the call was changed");
    bool yields = 1 == way_count(scheme) && 3 < i;
    free(answer_401(opts, scheme, cmap(1, name, v_str("CALL01"))));
    carries(scheme, yields ? "KEYED01" : "CALL01", "an operation's argument");
    CHECK(!yields || !registered("CALL01"), "what gave way was registered");
    // Through a binary handle, what the entity's match holds is the call's own.
    free(refused_call(opts, scheme, (CtxSpec){ .mtch = cmap(1, name, v_str("HELD01")),
      .ctrl = cmap(1, "transfer", cmap(2, "slot", v_str(""), "direction", v_str("write"))) }));
    carries(scheme, yields ? "KEYED01" : "HELD01", "a handle's argument");
    sent += yields ? 1 : 2;
    free(after);
    free(passed);
  }
  if (fails == CT_FAILS) printf("call: what a call passed went out %d time(s)\n", sent);
}

// In a set of several, what the caller sets stands in for the one scheme it names
// and goes out beside the credentials of the others. Under the first set's
// name it gives way to another set, and goes out where that one sends nothing.
static void what_a_caller_sets_beside_a_set(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_sets();
  voxgig_list* first = first_schemes();
  if (NULL != first && resolved_config()) return;
  int beside = 0, dropped = 0, kept = 0;
  bool leaves = false;
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_value* set = all->items[i];
    voxgig_list* held = ct_set_schemes(set);
    bool placing = NULL != held && 0 == set_count(set, "credential");
    for (size_t k = 0; placing && k < held->len; k++) placing = ct_kinded(held->items[k], PLACING);
    if (!placing) continue;
    for (size_t k = 0; 1 < held->len && k < held->len; k++) {
      if (ct_shared(held, k, 0)) continue;
      leaves = true;
      voxgig_value* scheme = held->items[k];
      for (int w = 0; w < way_count(scheme); w++) {
        voxgig_value* keys = v_map();
        for (size_t j = 0; j < held->len; j++) {
          if (j != k) with_credential(keys, "SETKEY01", "SETKEY01", held->items[j]);
        }
        char* said = answer_401(naming(with_way(keys, scheme, "CALLER01", w), name_of(set)), scheme, NULL);
        carries(scheme, "CALLER01", name_of(set));
        for (size_t j = 0; j < held->len; j++) {
          if (j != k) carries_one(held->items[j], NULL, name_of(set));
        }
        CHECK_STR_EQ(said, "request: 401: Unauthorized", name_of(set));
        beside++;
        free(said);
      }
    }

    for (size_t k = 0; !shares_name(first, held) && k < first->len; k++) {
      voxgig_value* scheme = first->items[k];
      if (v_str_eq(getp(scheme, "kind"), "hmac")) continue;
      leaves = true;
      for (int w = 0; w < way_count(scheme); w++) {
        free(answer_401(naming(with_way(keys_of(set), scheme, "CALLER01", w), name_of(set)), scheme, NULL));
        carries(scheme, NULL, name_of(set));
        dropped++;
        free(answer_401(naming(with_way(v_map(), scheme, "CALLER01", w), name_of(set)), scheme, NULL));
        carries(scheme, "CALLER01", name_of(set));
        kept++;
      }
    }
  }
  if (!leaves) {
    printf("sets: skipped, no set of this SDK leaves a name for the caller to set\n");
    return;
  }
  if (fails == CT_FAILS) {
    printf("sets: the caller's credential went out beside %d credential(s), gave way to %d other set(s), "
      "and went out for %d that sent none\n", beside, dropped, kept);
  }
}

// A set whose scheme needs a feature that is off, the signer or the secrets
// feature that refreshes a token the caller does not hold, constructs where the
// project does not require its credential, and an unauthorized answer names it.
// What the caller sets under the scheme's name goes out in its place.
static void a_401_names_the_feature_a_set_needs_that_is_off(void) {
  int fails = CT_FAILS;
  voxgig_list* all = ct_sets();
  int named = 0, refused = 0, stood = 0;
  size_t needing = 0;
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    voxgig_value* set = all->items[i];
    voxgig_list* held = ct_set_schemes(set);
    bool needs = false;
    for (size_t k = 0; NULL != held && k < held->len; k++) needs = needs || NULL != get_str(held->items[k], "feature");
    if (!needs || '\0' == name_of(set)[0]) continue;
    needing++;
    bool signs_ = set_signing(set);
    voxgig_value* options = v_map();
    if (signs_) {
      const char* ids[CT_SET_IDS + 1];
      set_ids(set, ids);
      for (size_t k = 0; NULL != ids[k]; k++) place(options, option_path(ids[k]), v_str("v1"), false);
    }
    for (size_t k = 0; k < held->len; k++) {
      const char* feature = get_str(held->items[k], "feature");
      if (NULL == feature || !has_feature(feature)) continue;
      char at_[128];
      snprintf(at_, sizeof(at_), "feature.%s.active", feature);
      char* path = path_of(at_);
      place(options, path, v_bool(false), false);
      free(path);
    }
    options = naming(options, name_of(set));
    if (0 < set_count(set, "credential")) {
      refused_by(options, signs_ ? "hmac_inactive" : "auth_required", NULL, NULL);
      refused++;
      continue;
    }
    char* said = answer_401(options, NULL, NULL);
    for (size_t k = 0; k < held->len; k++) {
      const char* feature = get_str(held->items[k], "feature");
      if (NULL == feature) continue;
      char want[128];
      snprintf(want, sizeof(want), "the %s feature is not active", feature);
      CHECK(NULL != said && NULL != strstr(said, want), NULL == said ? "(no message)" : said);
    }
    free(said);
    named++;
    const char* signer = get_str(getp(held->items[0], "hmac"), "header");
    voxgig_value* scheme = !signs_ ? held->items[0] : NULL == signer ? NULL : scheme_at("header", signer);
    for (int w = 0; 1 == held->len && NULL != scheme && w < way_count(scheme); w++) {
      char* instead = answer_401(with_way(v_clone(options), scheme, "CALLER01", w), scheme, NULL);
      CHECK_STR_EQ(instead, "request: 401: Unauthorized", name_of(set));
      carries(scheme, "CALLER01", name_of(set));
      stood++;
      free(instead);
    }
  }
  if (0 == needing) {
    printf("features: skipped, no set of this SDK needs a feature\n");
    return;
  }
  if (fails == CT_FAILS) {
    printf("features: %d set(s) constructed with a feature off and a 401 named it, %d refused, "
      "the caller's credential sent for one on %d request(s)\n", named, refused, stood);
  }
}

int main(void) {
  CLIENT = test_sdk(NULL, NULL);

  credential_refusals();
  exemptions();
  station_exemption();
  server_names();
  server_variables();
  feature_refusals();
  test_switch();
  list_replaces();
  map_refusals();
  binding();

  PNError* invalid = NULL;
  char* hdrs = path_of("headers");
  char struct_says[256];
  snprintf(struct_says, sizeof(struct_says), "Expected field %s to be map, but found string", hdrs);
  CHECK(NULL == construct(cmap(2, "auth", off(), "headers", v_str("none")), &invalid),
    "an invalid option is refused");
  CHECK(NULL != invalid && 0 == strcmp(invalid->code, "options_invalid"),
    "an invalid option is refused as options_invalid");
  CHECK(NULL != invalid && 0 == strncmp(invalid->msg, struct_says, strlen(struct_says)),
    "an invalid option's refusal is struct's validation message");
  free(hdrs);
  invalid_cleaned();

  keyless();
  keyless_401();
  option_refusals();
  a_required_option();
  model_settings();
  earlier_forms();
  deepest_key();
  written();
  call_headers();
  auth_scheme_names_a_set();
  with_no_set_named_the_first_whose_every_option_has_a_value();
  refuses_a_client_that_can_send_no_set_naming_each();
  a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix();
  a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it();
  what_a_caller_sets_under_a_renamed_credential();
  a_clients_header_replaces_a_default_whatever_its_case();
  what_a_call_passes_replaces_the_clients_whatever_a_headers_case();
  what_a_caller_sets_beside_a_set();
  a_401_names_the_feature_a_set_needs_that_is_off();

  TEST_SUMMARY("construction_test");
}
