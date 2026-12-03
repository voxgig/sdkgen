// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

#include "ctest.h"

#include <stdlib.h>

static ProjectNameSDK* CLIENT = NULL;

static voxgig_value* construct_config(void) {
  return cmap(5,
    "main", cmap(1, "name", v_str("Probe")),
    "feature", cmap(2, "secrets", v_map(), "test", v_map()),
    "options", cmap(2,
      "base", v_str("https://{region}.api.example.test"),
      "server", cmap(1, "region", v_str("eu"))),
    "servers", clist(2,
      cmap(3, "name", v_str("production"), "url", v_str("https://{region}.api.example.test"),
        "variables", cmap(1, "region", v_str("eu"))),
      cmap(2, "name", v_str("sandbox"), "url", v_str("https://sandbox.example.test"))),
    "credential", clist(2, v_str("apikey"), v_str("secret")));
}

static voxgig_value* construct(voxgig_value* options, PNError** err) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.client = CLIENT;
  cs.utility = sdk_get_utility(CLIENT);
  cs.options = options;
  cs.config = construct_config();
  Context* ctx = make_context_util(cs, NULL);
  return make_options_util(ctx, err);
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

int main(void) {
  CLIENT = test_sdk(NULL, NULL);

  refused(v_map(), "auth_required", "apikey and secret options", "no credential is refused");
  refused(v_map(), "auth_required", "cmap(1, \"auth\", v_null())", "the refusal names the opt-out");
  refused(cmap(1, "apikey", v_str("k1")), "auth_required", "the secret option",
    "a key with no secret is refused");
  refused(cmap(2, "apikey", v_str("k1"), "secret", v_str("")), "auth_required",
    "the secret option", "a key with an empty secret is refused");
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

  TEST_SUMMARY("construction_test");
}
