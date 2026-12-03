// ProjectName SDK - makeOptions over a config that declares a credential and
// its servers: a client without the credential is refused unless exempt, and
// a server is chosen by name.

#include "harness.hpp"

using namespace sdk;

static Value constructConfig() {
  return vmap({
    {"main", vmap({{"name", Value("Probe")}})},
    {"options", vmap({
      {"base", Value("https://{region}.api.example.test")},
      {"server", vmap({{"region", Value("eu")}})}})},
    {"servers", vlist({
      vmap({{"name", Value("production")}, {"url", Value("https://{region}.api.example.test")},
            {"variables", vmap({{"region", Value("eu")}})}}),
      vmap({{"name", Value("sandbox")}, {"url", Value("https://sandbox.example.test")}})})},
    {"credential", vlist({Value("apikey"), Value("secret")})}});
}

static Value construct(const Value& options) {
  auto client = ProjectNameSDK::testSDK(Value::undef(), Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxSpec cs;
  cs.options = options;
  cs.config = constructConfig();
  CtxPtr ctx = utility->makeContext(cs, nullptr);
  ctx->client = client.get();
  ctx->utility = utility;
  return utility->makeOptions(ctx);
}

static SdkErrorPtr refusal(const Value& options) {
  try {
    construct(options);
  } catch (const SdkErrorPtr& e) {
    return e;
  }
  return nullptr;
}

static void refusedWith(const Value& options, const std::string& code, const std::string& word) {
  SdkErrorPtr err = refusal(options);
  ASSERT_TRUE((bool)err, "expected a " + code + " error");
  if (err) {
    ASSERT_EQ(err->code, code, err->msg);
    ASSERT_TRUE(word.empty() || std::string::npos != err->msg.find(word), word + ": " + err->msg);
  }
}

static void refuses_a_client_with_no_credential() {
  refusedWith(vmap(), "auth_required", "apikey and secret options");
  refusedWith(vmap(), "auth_required", "{\"auth\", Value(nullptr)}");
  refusedWith(vmap({{"apikey", Value("k1")}}), "auth_required", "the secret option");
  refusedWith(vmap({{"apikey", Value("k1")}, {"secret", Value("")}}), "auth_required",
              "the secret option");
  refusedWith(vmap({{"feature", vmap({{"secrets", vmap({{"active", Value(false)}})}})}}),
              "auth_required", "");
}

static void exemptions() {
  for (const Value& options : {
         vmap({{"apikey", Value("k1")}, {"secret", Value("s1")}}),
         vmap({{"auth", Value(nullptr)}}),
         vmap({{"test", vmap({{"active", Value(true)}})}}),
         vmap({{"feature", vmap({{"test", vmap({{"active", Value(true)}})}})}}),
         vmap({{"feature", vmap({{"secrets", vmap({{"active", Value(true)}})}})}})}) {
    ASSERT_FALSE((bool)refusal(options), "an exempt client constructs");
  }
}

static void names_a_server() {
  auto base = [](Value options) {
    map_put(options, "auth", Value(nullptr));
    return getp(construct(options), "base");
  };
  ASSERT_EQ_VAL(base(vmap({{"server", Value("sandbox")}})), Value("https://sandbox.example.test"),
                "a name gives that server's URL");
  ASSERT_EQ_VAL(base(vmap({{"server", Value("production")}})), Value("https://eu.api.example.test"),
                "a named server's own variables fill its URL");
  ASSERT_EQ_VAL(base(vmap({{"server", Value("sandbox")}, {"base", Value("http://localhost:9000")}})),
                Value("http://localhost:9000"), "a literal base wins");
  ASSERT_EQ_VAL(base(vmap()), Value("https://eu.api.example.test"), "no server gives the first");
  ASSERT_EQ_VAL(base(vmap({{"server", vmap({{"region", Value("us")}})}})),
                Value("https://us.api.example.test"), "the map form is unchanged");
  refusedWith(vmap({{"auth", Value(nullptr)}, {"server", Value("prod")}}), "server_unknown",
              "production, sandbox");
  refusedWith(vmap({{"auth", Value(nullptr)}, {"server", Value("prod")},
                    {"test", vmap({{"active", Value(true)}})}}), "server_unknown", "'prod'");
}

int main() {
  T_RUN(refuses_a_client_with_no_credential);
  T_RUN(exemptions);
  T_RUN(names_a_server);
  return sdktest::summary("construction_test");
}
