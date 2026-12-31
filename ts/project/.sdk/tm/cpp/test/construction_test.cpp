// ProjectName SDK - makeOptions over a config that declares a credential, its
// servers and its features: a client without the credential is refused unless
// exempt, a server is chosen by name, an option set where or as an earlier
// release took it is refused, and only a generated feature can be switched on.
// A built client's options are fixed, and a call's own headers reach that call
// alone.

#include <algorithm>
#include <memory>
#include <set>
#include <type_traits>

#include "harness.hpp"

using namespace sdk;

static std::string lower(std::string text) {
  std::transform(text.begin(), text.end(), text.begin(),
                 [](unsigned char c) { return ascii::lower(c); });
  return text;
}

static std::string textOf(const Value& v) { return v.is_string() ? v.as_string() : std::string(); }

// The options this SDK takes a credential at: those its first scheme binds,
// else each active secret option outside a feature; two at most.
static std::vector<std::string> probeIds() {
  std::vector<std::string> ids = sdktest::slotIds(sdktest::primary());
  if (ids.empty()) {
    for (const OptionEntry* e : util::optionEntries()) {
      if (e->active && e->secret && e->feature.empty() && nullptr == e->derive) ids.push_back(e->id);
    }
  }
  if (2 < ids.size()) ids.resize(2);
  return ids;
}

// The first of the servers the tests declare, by the name this SDK's own has
// where it requires one.
static std::string probeServer() {
  std::string name = as_str(util::OPTION("server.name")->example);
  return name.empty() ? "production" : name;
}

static Value configWith(const std::string& base, const Value& variables, const Value& servers) {
  Value creds = vlist();
  for (const std::string& id : probeIds()) creds.as_list()->push_back(Value(sdktest::pathOf(id)));
  return vmap({
    {"main", vmap({{"name", Value("Probe")}})},
    {"feature", vmap({{"secrets", vmap()}, {"test", vmap()}})},
    {"options", sdktest::atPath(vmap({{"base", Value(base)},
                                      {"server", vmap({{"variable", variables}})}}))},
    {"servers", servers},
    {"credential", creds}});
}

static Value constructConfig() {
  return configWith("https://{region}.api.example.test", vmap({{"region", Value("eu")}}), vlist({
    vmap({{"name", Value(probeServer())}, {"url", Value("https://{region}.api.example.test")},
          {"variables", vmap({{"region", Value("eu")}})}}),
    vmap({{"name", Value("sandbox")}, {"url", Value("https://sandbox.example.test")}})}));
}

// The options as given, wherever the model sets them.
static Value constructRawIn(const Value& config, const Value& options) {
  auto client = ProjectNameSDK::testSDK(Value::undef(), Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxSpec cs;
  cs.options = options;
  cs.config = config;
  CtxPtr ctx = utility->makeContext(cs, nullptr);
  ctx->client = client.get();
  ctx->utility = utility;
  return utility->makeOptions(ctx);
}


// A base or a scheme filled in here would replace the config's.
static Value constructIn(const Value& config, const Value& options) {
  return sdktest::atHome(constructRawIn(config, sdktest::filled(sdktest::asGiven(options),
    {sdktest::pathOf("base"), sdktest::pathOf("auth.scheme")})));
}

static Value construct(const Value& options) { return constructIn(constructConfig(), options); }

static SdkErrorPtr refusalIn(const Value& config, const Value& options, bool raw = false) {
  try {
    if (raw) {
      constructRawIn(config, options);
    } else {
      constructIn(config, options);
    }
  } catch (const SdkErrorPtr& e) {
    return e;
  }
  return nullptr;
}

static SdkErrorPtr refusal(const Value& options, bool raw = false) {
  return refusalIn(constructConfig(), options, raw);
}

static void refusedWith(const Value& options, const std::string& code, const std::string& word,
                        bool raw = false, const std::string& word2 = "") {
  SdkErrorPtr err = refusal(options, raw);
  ASSERT_TRUE((bool)err, "expected a " + code + " error");
  if (err) {
    ASSERT_EQ(err->code, code, err->msg);
    ASSERT_TRUE(word.empty() || std::string::npos != err->msg.find(word), word + ": " + err->msg);
    ASSERT_TRUE(word2.empty() || std::string::npos != err->msg.find(word2), word2 + ": " + err->msg);
  }
}

static void constructs(const Value& options, const std::string& label) {
  SdkErrorPtr err = refusal(options);
  ASSERT_FALSE((bool)err, label + ": " + (err ? err->msg : std::string()));
}

// Options holding a value at each of these ids, beside the others given.
static Value holding(const std::vector<std::string>& ids, const std::vector<std::string>& values,
                     Value others = vmap()) {
  for (size_t i = 0; i < ids.size() && i < values.size(); i++) sdktest::placeAt(others, ids[i], Value(values[i]));
  return others;
}

static Value active(bool on) { return vmap({{"active", Value(on)}}); }

static Value off() { return active(false); }

// How a refusal tells a caller to switch auth off.
static std::string authOff() { return "set " + sdktest::pathOf("auth.active") + " to false"; }

static bool endsWith(const std::string& text, const std::string& end) {
  return end.size() <= text.size() && 0 == text.compare(text.size() - end.size(), end.size(), end);
}

// A value at a path of options as the generator sets them; undef where unset.
static Value at(const Value& opts, const std::string& path) {
  Value found = Value::undef();
  sdktest::lookupAt(opts, path, &found);
  return found;
}

static Value strlist(const std::vector<std::string>& items) {
  Value out = vlist();
  for (const auto& item : items) out.as_list()->push_back(Value(item));
  return out;
}

static void credential_refusals() {
  std::vector<std::string> ids = probeIds();
  if (ids.empty()) {
    std::cout << "credential: skipped, this SDK takes no credential\n";
    return;
  }
  std::string all;
  for (const auto& id : ids) all += (all.empty() ? "" : " and ") + sdktest::pathOf(id);
  all += 1 < ids.size() ? " options" : " option";
  refusedWith(vmap(), "auth_required", all, false, authOff());
  if (1 < ids.size()) {
    std::string rest = "the " + sdktest::pathOf(ids[1]) + " option,";
    refusedWith(holding(ids, {"k1"}), "auth_required", rest);
    refusedWith(holding(ids, {"k1", ""}), "auth_required", rest);
  }
  refusedWith(vmap({{"feature", vmap({{"secrets", active(false)}})}}), "auth_required", "");
  refusedWith(vmap({{"feature", vmap({{"station", active(false)}})}}), "auth_required", "");
}

static void exemptions() {
  constructs(holding(probeIds(), {"k1", "s1"}), "every credential constructs");
  constructs(vmap({{"auth", off()}}), "auth switched off constructs");
  constructs(vmap({{"test", active(true)}}), "the test option constructs");
  constructs(vmap({{"feature", vmap({{"test", active(true)}})}}), "the test feature constructs");
  constructs(vmap({{"feature", vmap({{"secrets", active(true)}})}}), "the secrets feature constructs");
}

// The active feature that resolves the credential, in these options, or "".
static std::string resolver(const Value& options) {
  for (const std::string name : {"secrets", "station"}) {
    if (is_true(util::optionWalk(options, sdktest::pathOf("feature." + name + ".active")))) return name;
  }
  return "";
}

// Station places the credential at the transport, as secrets does. This port
// has no extend option, so only a generated station can be active.
static void station_exemption() {
  if (probeIds().empty()) {
    std::cout << "station: skipped, this SDK takes no credential\n";
    return;
  }
  auto stationed = []() {
    Value config = constructConfig();
    sdktest::placeAt(config, "feature.station", vmap(), true);
    return config;
  };
  SdkErrorPtr err = refusalIn(stationed(), vmap({{"feature", vmap({{"station", active(true)}})}}));
  ASSERT_FALSE((bool)err, "a generated station constructs: " + (err ? err->msg : std::string()));
  err = refusalIn(stationed(), vmap({{"feature", vmap({{"station", active(false)}})}}));
  ASSERT_TRUE((bool)err && "auth_required" == err->code, "a generated station off is no exemption");
  refusedWith(vmap({{"feature", vmap({{"station", active(true)}})}}), "feature_unknown",
    "no feature is named 'station'");
  ASSERT_EQ(resolver(sdktest::atPath(vmap({{"feature", vmap({{"station", active(true)}})}}))), std::string("station"),
    "an active station resolves the credential");
  ASSERT_EQ(resolver(sdktest::atPath(vmap({{"feature", vmap({{"station", active(false)}})}}))), std::string(),
    "a station switched off resolves nothing");
}

// An invalid option is refused with the struct port's own validation message,
// which quotes the value, cleaned of each value to clean.
static void refuses_an_invalid_option() {
  int fails = sdktest::fails();
  SdkErrorPtr err = refusal(vmap({{"auth", off()}, {"headers", Value("none")}}));
  ASSERT_TRUE((bool)err, "an invalid option is refused");
  if (err) {
    std::string says = "Expected field " + sdktest::pathOf("headers") + " to be map, but found string";
    ASSERT_EQ(err->code, std::string("options_invalid"), err->msg);
    ASSERT_TRUE(0 == err->msg.rfind(says, 0), "the struct port's message: " + err->msg);
  }
  const std::string canary = "Inval1dSecretCanary";
  int said = 0;
  for (Value mark : {vmap({{"clean", vmap({{"values", strlist({canary})}})}}), holding(probeIds(), {canary})}) {
    if (mark.as_map()->empty()) continue;
    sdktest::placeAt(mark, "headers", Value(canary));
    SdkErrorPtr cleaned = refusal(mark);
    ASSERT_TRUE((bool)cleaned, "a client was made with an invalid option");
    if (!cleaned) continue;
    ASSERT_EQ(cleaned->code, std::string("options_invalid"), cleaned->msg);
    ASSERT_TRUE(std::string::npos == cleaned->msg.find(canary), cleaned->msg);
    ASSERT_TRUE(std::string::npos != cleaned->msg.find("[redacted]"), cleaned->msg);
    said++;
  }
  if (fails == sdktest::fails()) {
    std::cout << "options: " << said << " invalid option(s) quoting a value to clean, each cleaned\n";
  }
}

static Value named(const std::string& name) { return vmap({{"name", Value(name)}}); }

static void server_names() {
  auto base = [](const Value& options) {
    sdktest::placeAt(options, "auth", off());
    return getp(construct(options), "base");
  };
  ASSERT_EQ_VAL(base(vmap({{"server", named("sandbox")}})), Value("https://sandbox.example.test"),
                "a name gives that server's URL");
  ASSERT_EQ_VAL(base(vmap({{"server", named(probeServer())}})), Value("https://eu.api.example.test"),
                "a named server's own variables fill its URL");
  ASSERT_EQ_VAL(base(vmap({{"server", named("sandbox")}, {"base", Value("http://localhost:9000")}})),
                Value("http://localhost:9000"), "a literal base wins");
  ASSERT_EQ_VAL(base(vmap()), Value("https://eu.api.example.test"), "no server gives the first");
  ASSERT_EQ_VAL(base(vmap({{"server", vmap({{"variable", vmap({{"region", Value("us")}})}})}})),
                Value("https://us.api.example.test"), "a variable fills the URL");
  Value made = construct(vmap({{"auth", off()}, {"server", named(probeServer())}}));
  ASSERT_EQ_VAL(at(made, "server.variable"), vmap({{"region", Value("eu")}}),
                "the named server's variables are the client's");
  refusedWith(vmap({{"auth", off()}, {"server", named("prod")}}), "server_unknown", "'prod'", false,
              probeServer() + ", sandbox");
  refusedWith(vmap({{"auth", off()}, {"server", named("prod")}, {"test", active(true)}}),
              "server_unknown", "'prod'");
}

static const char* TENANTED_URL = "https://{tenant}.example.test/{region}";

// A server whose URL names a variable the default leaves empty.
static Value tenanted() {
  Value variables = vmap({{"tenant", Value("")}, {"region", Value("eu")}});
  return configWith(TENANTED_URL, variables, vlist({
    vmap({{"name", Value(probeServer())}, {"url", Value(TENANTED_URL)}, {"variables", Struct::clone(variables)}})}));
}

static Value variable(const Value& pairs) { return vmap({{"variable", pairs}}); }

static std::string baseIn(const Value& config, const Value& options) {
  try {
    return textOf(getp(constructIn(config, options), "base"));
  } catch (const SdkErrorPtr& e) {
    return "no client: " + e->msg;
  }
}

static void server_variables() {
  int fails = sdktest::fails();
  for (int t = 0; t < 2; t++) {
    Value opts = 0 == t ? vmap({{"auth", off()}, {"test", active(true)}})
                        : vmap({{"auth", off()}, {"feature", vmap({{"test", active(true)}})}});
    ASSERT_EQ(baseIn(tenanted(), Struct::clone(opts)), std::string("https://test-tenant.example.test/eu"),
              "test mode fills test-<name>");
    map_put(opts, "server", variable(vmap({{"tenant", Value("")}})));
    ASSERT_EQ(baseIn(tenanted(), opts), std::string("https://test-tenant.example.test/eu"),
              "test mode fills an empty value with test-<name>");
  }
  ASSERT_EQ(baseIn(tenanted(), vmap({{"auth", off()}, {"server", variable(vmap({{"tenant", Value("acme")}}))}})),
            std::string("https://acme.example.test/eu"), "a value fills the variable");
  ASSERT_EQ(baseIn(tenanted(), vmap({{"auth", off()},
                                     {"server", variable(vmap({{"tenant", Value("acme")}, {"region", Value("us")}}))}})),
            std::string("https://acme.example.test/us"), "values fill each variable");

  const std::string words = std::string("Probe: the server variable 'tenant' is required: the API base URL is '") +
    TENANTED_URL + "' \u2014 pass { server: { variable: { tenant: '...' } } } in the SDK options";
  for (const Value& server : {Value::undef(), variable(vmap({{"tenant", Value("")}})),
                              variable(vmap({{"region", Value("us")}}))}) {
    Value opts = vmap({{"auth", off()}});
    if (!server.is_undef()) map_put(opts, "server", server);
    SdkErrorPtr err = refusalIn(tenanted(), opts);
    ASSERT_TRUE((bool)err, "a client was made with no tenant");
    if (!err) continue;
    ASSERT_EQ(err->code, std::string("server_var_required"), err->msg);
    ASSERT_EQ(err->msg, words, "the refusal's words");
  }

  // The URL it quotes is the caller's, which can carry a credential.
  const std::string canary = "Url5ecretCanary";
  const std::string given = "https://probe:" + canary + "@{tenant}.example.test";
  int said = 0;
  for (Value mark : {vmap({{"clean", vmap({{"values", strlist({canary})}})}}), holding(probeIds(), {canary})}) {
    if (mark.as_map()->empty()) continue;
    sdktest::placeAt(mark, "auth", off());
    sdktest::placeAt(mark, "base", Value(given));
    SdkErrorPtr err = refusalIn(tenanted(), mark);
    ASSERT_TRUE((bool)err, "a client was made with no tenant");
    if (!err) continue;
    ASSERT_EQ(err->code, std::string("server_var_required"), err->msg);
    ASSERT_TRUE(std::string::npos == err->msg.find(canary), err->msg);
    ASSERT_TRUE(std::string::npos != err->msg.find("https://probe:[redacted]@{tenant}.example.test"), err->msg);
    said++;
  }
  if (fails == sdktest::fails()) {
    std::cout << "server: " << said << " refusal(s) quoting a base URL with a credential, each cleaned\n";
  }
}

static void feature_refusals() {
  Value nosuch = vmap({{"nosuch", active(true)}});
  refusedWith(vmap({{"auth", off()}, {"feature", nosuch}}), "feature_unknown", "no feature is named 'nosuch'",
              false, "the SDK generates secrets, test");
  refusedWith(vmap({{"auth", off()},
                    {"feature", vlist({vmap({{"name", Value("nosuch")}, {"active", Value(true)}})})}}),
              "feature_unknown", "'nosuch'");
  refusedWith(vmap({{"feature", vmap({{"nosuch", active(true)}, {"secrets", active(true)}})}}),
              "feature_unknown", "'nosuch'");
  refusedWith(vmap({{"auth", off()}, {"clean", vmap({{"values", strlist({"nosuch"})}})},
                    {"feature", vmap({{"nosuch", active(true)}})}}),
              "feature_unknown", "no feature is named '[redacted]'");
  constructs(vmap({{"auth", off()}, {"feature", vmap({{"nosuch", active(false)}})}}),
             "an unknown inactive feature constructs");
  constructs(vmap({{"auth", off()}, {"feature", vmap({{"nosuch", vmap()}})}}),
             "an unknown feature with no active flag constructs");
}

// A base of its own, so the client takes the first scheme, not a server's.
static const char* KEYLESS_BASE = "https://keyless.example.test";

struct KeylessRequest {
  std::string url;
  sdktest::Headers headers;

  std::vector<std::string> valuesOf(const std::string& name) const {
    std::vector<std::string> out;
    for (const auto& kv : headers) {
      if (lower(name) == kv.first) out.push_back(kv.second);
    }
    return out;
  }

  std::string shown() const {
    std::string out = url;
    for (const auto& kv : headers) out += " " + kv.first + ": " + kv.second;
    return out;
  }
};

using Values = std::vector<std::string>;

// What a transport was given.
static KeylessRequest requestOf(const Value& args) {
  return {textOf(vs::getelem(args, Value(int64_t(0)))),
          sdktest::headersOf(getp(vs::getelem(args, Value(int64_t(1))), "headers"))};
}

// A value that begins with the word basic or bearer, in any case.
static bool prefixed(const std::string& value) {
  for (const std::string word : {"basic", "bearer"}) {
    std::string head = lower(value.substr(0, word.size()));
    char next = value.size() > word.size() ? value[word.size()] : '\0';
    if (head == word && !(ascii::alnum(next) || '_' == next)) return true;
  }
  return false;
}

static bool queryHas(const std::string& url, const std::string& name) {
  size_t at = url.find('?');
  while (std::string::npos != at) {
    size_t end = url.find_first_of("=&", at + 1);
    if (url.substr(at + 1, std::string::npos == end ? std::string::npos : end - at - 1) == name) return true;
    at = url.find('&', at + 1);
  }
  return false;
}

// Whether the config sets a credential at an option the first set binds.
static bool keyedConfig(const Value& options) {
  for (const std::string& id : sdktest::bound()) {
    if (!textOf(at(options, id)).empty()) return true;
  }
  return false;
}

// The ids a node lists under a key.
static std::vector<std::string> idsOf(const Value& node, const std::string& key) {
  std::vector<std::string> out;
  Value list = getp(node, key);
  if (list.is_list()) {
    for (const Value& id : *list.as_list()) out.push_back(textOf(id));
  }
  return out;
}

// What the first set is refused without, or the options that set it, by path.
static std::vector<std::string> firstNamed(const std::string& key) {
  std::vector<Value> all = sdktest::sets();
  std::vector<std::string> out;
  if (!all.empty()) {
    for (const std::string& id : idsOf(all[0], "needs" == key ? "option" : "credential")) {
      out.push_back(util::optionPath(id));
    }
    return out;
  }
  std::vector<Value> schemes = sdktest::schemes();
  Value scheme = schemes.empty() ? Value::undef() : schemes[0];
  return idsOf(getp(scheme, key).is_list() ? scheme : makeConfig(), key);
}

// The schemes of the first set.
static std::vector<Value> firstSchemes() {
  std::vector<Value> all = sdktest::sets();
  return all.empty() ? std::vector<Value>{} : sdktest::setSchemes(all[0]);
}

// Whether the first set signs, which the hmac feature does.
static bool firstSigns() {
  std::vector<Value> all = sdktest::sets();
  std::vector<Value> held = all.empty() ? sdktest::schemes() : sdktest::setSchemes(all[0]);
  if (all.empty() && 1 < held.size()) held.resize(1);
  for (const Value& scheme : held) {
    if ("hmac" == textOf(getp(scheme, "kind"))) return true;
  }
  return false;
}

// Whether the config starts a feature that resolves the credential, which
// leaves the keyless tests nothing to prove.
static bool resolvedConfig() {
  auto client = std::make_shared<ProjectNameSDK>(
    sdktest::atPath(vmap({{"base", Value(KEYLESS_BASE)}, {"auth", off()}})));
  std::string name = resolver(client->options());
  if (name.empty()) return false;
  std::cout << "keyless: skipped, the " << name << " feature resolves the credential\n";
  return true;
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
static void keyless() {
  int fails = sdktest::fails();
  Value config = makeConfig();
  Value options = sdktest::atHome(getp(config, "options"));
  std::vector<std::string> names = firstNamed("credential");
  // The schemes of the first set that place a credential.
  std::vector<Value> placing;
  std::vector<Value> all = sdktest::sets();
  if (all.empty()) {
    placing.push_back(vmap({{"auth", getp(options, "auth")}}));
  } else {
    placing = sdktest::placers(all[0]);
  }
  if (firstSigns()) {
    std::cout << "keyless: skipped, the first scheme signs, which the hmac feature does\n";
    return;
  }
  if (resolvedConfig()) return;
  if (keyedConfig(options)) {
    std::cout << "keyless: skipped, this SDK's config sets a credential\n";
    return;
  }

  auto sent = std::make_shared<std::vector<KeylessRequest>>();
  vs::Injector fetch = [sent](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    sent->push_back(requestOf(args));
    return fh::fhResponse(200, vmap(), vmap({{"content-type", Value("application/json")}}));
  };
  Value opts = sdktest::atPath(vmap({{"base", Value(KEYLESS_BASE)},
                                     {"system", vmap({{"fetch", Value(fetch)}})}}));

  if (!names.empty()) {
    SdkErrorPtr err;
    try {
      auto refused = std::make_shared<ProjectNameSDK>(opts);
      (void)refused;
    } catch (const SdkErrorPtr& e) {
      err = e;
    }
    ASSERT_TRUE((bool)err, "keyless: a client built without its credential is refused");
    std::string line = "keyless: refused without ";
    for (size_t i = 0; i < names.size(); i++) {
      ASSERT_TRUE(err && std::string::npos != err->msg.find(names[i]), "keyless: the refusal names " + names[i]);
      line += (0 < i ? ", " : "") + names[i];
    }
    if (err) {
      ASSERT_EQ(err->code, std::string("auth_required"), err->msg);
      ASSERT_TRUE(std::string::npos != err->msg.find(authOff()), err->msg);
    }
    ASSERT_EQ((int)sent->size(), 0, "keyless: a refused client sends nothing");
    if (fails == sdktest::fails()) std::cout << line << "\n";
    return;
  }

  auto client = std::make_shared<ProjectNameSDK>(opts);
  Value res = client->direct(vmap({{"path", Value("/keyless")}, {"method", Value("GET")}}));
  ASSERT_TRUE(getp(res, "ok").is_bool() && getp(res, "ok").as_bool(), "keyless: the request failed: " + sdktest::vstr(res));
  ASSERT_EQ((int)sent->size(), 1, "keyless: one request");
  if (1 != sent->size()) return;

  const KeylessRequest& request = (*sent)[0];
  for (const Value& scheme : placing) {
    Value auth = getp(scheme, "auth");
    std::string name = textOf(getp(auth, "name"));
    std::string where = textOf(getp(auth, "in"));
    if (where.empty()) where = "header";
    for (const auto& header : request.headers) {
      bool credential_header = "authorization" == header.first || "cookie" == header.first ||
                               ("header" == where && !name.empty() && lower(name) == header.first);
      ASSERT_FALSE(credential_header, "keyless: the header " + header.first + " was sent");
    }
    if ("query" == where && !name.empty()) {
      ASSERT_FALSE(queryHas(request.url, name), "keyless: the credential parameter was sent: " + request.url);
    }
  }
  for (const auto& header : request.headers) {
    ASSERT_FALSE(prefixed(header.second), "keyless: the header " + header.first + " carries a credential");
  }
  if (fails == sdktest::fails()) std::cout << "keyless: sent 1 request, no credential\n";
}

// The options with a base of their own, which leaves the set to the caller
// and the values.
static Value withBase(const Value& options) {
  Value given = Struct::clone(options);
  sdktest::placeAt(given, "base", Value(KEYLESS_BASE));
  return given;
}

// A client, the request it sent, and the message of a refused one.
struct Sent {
  std::shared_ptr<ProjectNameSDK> client;
  KeylessRequest wire;
  std::string said;
};

// A request the server refuses as unauthorized, for a client of these options.
// Its operation declares the scheme's name as an argument, which the call
// gives or not.
static Sent refusedCall(const Value& options, const Value& scheme, CtxSpec cs) {
  auto wire = std::make_shared<KeylessRequest>();
  vs::Injector fetch = [wire](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    *wire = requestOf(args);
    Value response = fh::fhResponse(401, vmap(), vmap({{"content-type", Value("application/json")}}));
    map_put(response, "statusText", Value("Unauthorized"));
    return response;
  };
  Value opts = withBase(options);
  sdktest::placeAt(opts, "system.fetch", Value(fetch));
  Value args = vmap({{"params", vlist()}});
  if (scheme.is_map()) {
    const auto at = sdktest::sentAt(scheme);
    map_put(args, at.first, vlist({vmap({{"name", Value(at.second)}, {"orig", Value(at.second)},
                                         {"kind", Value(at.first)}})}));
  }
  std::shared_ptr<ProjectNameSDK> client;
  try {
    client = std::make_shared<ProjectNameSDK>(sdktest::atPath(opts));
  } catch (const SdkErrorPtr& e) {
    ASSERT_TRUE(false, "no client: " + e->code + ": " + e->msg);
    return {};
  }
  UtilityPtr utility = client->getUtility();
  cs.setOpname("list");
  cs.point = vmap({{"parts", vlist()}, {"args", args}, {"params", vlist()}, {"alias", vmap()}, {"transform", vmap()}});
  CtxPtr ctx = utility->makeContext(cs, client->getRootCtx());
  utility->makeSpec(ctx);
  utility->makeRequest(ctx);
  utility->makeResponse(ctx);
  ASSERT_TRUE(ctx->result && ctx->result->err, "a 401 is an error");
  if (!ctx->result || !ctx->result->err) return {client, *wire, ""};
  std::string said = ctx->result->err->getMessage();
  ASSERT_EQ(ctx->result->err->code, std::string("request_status"), said);
  ASSERT_EQ(ctx->result->status, 401, said);
  return {client, *wire, said};
}

static Sent answer401(const Value& options, const Value& scheme = Value::undef(),
                      const Value& reqmatch = Value::undef()) {
  CtxSpec call;
  call.reqmatch = reqmatch;
  return refusedCall(options, scheme, call);
}

// What one request carries under a scheme, where that scheme places it, or undef.
static Value carried(const KeylessRequest& wire, const Value& scheme) {
  return sdktest::foundAt(wire.url, wire.headers, sdktest::sentAt(scheme));
}

// Whether a request carries one credential under a scheme, and not this value.
static bool carriesOne(const KeylessRequest& wire, const Value& scheme, const std::string& but = "") {
  std::string value = textOf(carried(wire, scheme));
  return !value.empty() && std::string::npos == value.find(", ") &&
    (but.empty() || std::string::npos == wire.shown().find(but));
}

static std::string shownWay(const sdktest::Way& way) { return way.first + " " + sdktest::vstr(way.second); }

// A key for the first set, which may need no option.
static Value firstKeys(const std::string& value) {
  std::vector<std::string> needs = firstNamed("needs");
  Value keys = needs.empty() ? sdktest::credential(value.c_str()) : vmap();
  for (const auto& need : needs) sdktest::placeAt(keys, sdktest::homeOf(need), Value(value));
  return keys;
}

// What an unauthorized answer says where the first set lacks these options, and
// the feature that would place a credential for one of its schemes.
static std::string unset(const std::vector<std::string>& names) {
  bool many = 1 < names.size();
  std::string said = ": the ";
  for (size_t i = 0; i < names.size(); i++) {
    said += (0 == i ? "" : i + 1 < names.size() ? ", " : " and ") + names[i];
  }
  said += many ? " options are not set" : " option is not set";
  for (const Value& scheme : firstSchemes()) {
    std::vector<std::string> ids = sdktest::slotIds(scheme);
    Value feature = getp(scheme, "feature");
    if (feature.is_string() && std::any_of(ids.begin(), ids.end(), [&names](const std::string& id) {
          return names.end() != std::find(names.begin(), names.end(), util::optionPath(id));
        })) {
      return said + (many ? ", and" : " and") + " the " + feature.as_string() + " feature is not active";
    }
  }
  return said;
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
static void keyless_401() {
  int fails = sdktest::fails();
  Value config = makeConfig();
  Value options = sdktest::atHome(getp(config, "options"));
  std::vector<std::string> credential = firstNamed("credential");
  std::vector<std::string> needs = firstNamed("needs");
  if (firstSigns()) {
    std::cout << "keyless: skipped, the first scheme signs, which the hmac feature does\n";
    return;
  }
  if (resolvedConfig()) return;
  if (keyedConfig(options)) {
    std::cout << "keyless: skipped, this SDK's config sets a credential\n";
    return;
  }

  auto answer = [](const Value& extra) { return answer401(extra).said; };

  const std::string bare = "request: 401: Unauthorized";
  std::string named;
  for (const auto& name : needs) named += (named.empty() ? "" : " and ") + name;
  if (credential.empty()) {
    ASSERT_EQ(answer(vmap()), needs.empty() ? bare : bare + unset(needs), "keyless: the keyless client's error");
    if (fails != sdktest::fails()) return;
    std::cout << "keyless: 401 names " << (needs.empty() ? "no option" : named) << "\n";
    if (1 < needs.size()) {
      std::vector<std::string> others(needs.begin() + 1, needs.end());
      Value only = vmap();
      for (const auto& name : others) vs::setpath_v(only, Value(sdktest::homeOf(name)), Value("k1"));
      ASSERT_EQ(answer(only), bare + unset({needs[0]}), "keyless: the error names only the options not set");
      if (fails != sdktest::fails()) return;
      std::string set;
      for (const auto& name : others) set += (set.empty() ? "" : " and ") + name;
      std::cout << "keyless: 401 with " << set << " set names " << needs[0] << "\n";
    }
  }
  if (!needs.empty()) {
    ASSERT_EQ(answer(vmap({{"auth", off()}})),
      bare + ": auth is switched off for this client", "keyless: the error with auth off");
    if (fails != sdktest::fails()) return;
    std::cout << "keyless: 401 with auth off says so\n";
  }
  std::string keyed = answer(firstKeys("k1"));
  ASSERT_EQ(keyed, bare, "keyless: the error with a credential");
  if (fails == sdktest::fails()) std::cout << "keyless: 401 with a credential reads " << keyed << "\n";
  if (!credential.empty() || fails != sdktest::fails()) return;

  // What the caller sets under the scheme's name goes out where the client
  // places no credential and gives way to the one it places, once either way,
  // and the refusal names no option. A set of several schemes has no one name.
  std::vector<Value> firsts = firstSchemes();
  Value scheme = firsts.empty() ? vmap({{"auth", getp(options, "auth")}}) : firsts[0];
  if (1 < firsts.size() || (needs.empty() && textOf(getp(getp(scheme, "auth"), "name")).empty())) {
    std::cout << "keyless: 401 with the caller's own credential: none, the first set has no one name\n";
    return;
  }
  int sent = 0, replaced = 0, read = 0;
  for (const auto& way : sdktest::ways(scheme, "OWN01")) {
    for (const std::string set : {"no key", "auth off", "a key"}) {
      bool gives = "a key" == set;
      Value given = gives ? firstKeys("k1") : vmap();
      if ("auth off" == set) sdktest::placeAt(given, "auth", off());
      sdktest::placeAt(given, way.first, way.second);
      Sent got = answer401(given, scheme);
      std::string label = "keyless: " + shownWay(way) + " with " + set + ": " + got.wire.shown();
      if (gives) ASSERT_TRUE(carriesOne(got.wire, scheme, "OWN01"), label);
      else ASSERT_EQ(textOf(carried(got.wire, scheme)), std::string("OWN01"), label);
      ASSERT_EQ(got.said, bare, label);
      (gives ? replaced : sent)++;
      read++;
    }
  }
  if (fails != sdktest::fails()) return;
  std::cout << "keyless: 401 with the caller's own " << sdktest::sentAt(scheme).first << ": sent " << sent
            << ", replaced " << replaced << ", bare " << read << "\n";
}

// Either test switch puts a client in test mode: the mock answers, and the
// caller's transport is never asked.
static void test_switch() {
  int fails = sdktest::fails();
  Value made = construct(vmap({{"test", active(true)}}));
  ASSERT_TRUE(is_true(at(made, "feature.test.active")), "test.active: the mock is on");
  Value quiet = construct(vmap({{"test", active(true)}, {"feature", vmap({{"test", active(false)}})}}));
  Value kept = at(quiet, "feature.test.active");
  ASSERT_TRUE(kept.is_bool() && !kept.as_bool(), "test.active: the caller's own switch for the mock is kept");

  auto asked = std::make_shared<int>(0);
  vs::Injector fetch = [asked](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    (*asked)++;
    return fh::fhResponse(200, vmap(), vmap({{"content-type", Value("application/json")}}));
  };
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({
    {"test", active(true)}, {"base", Value(KEYLESS_BASE)}, {"system", vmap({{"fetch", Value(fetch)}})}})));
  client->direct(vmap({{"path", Value("/probe")}, {"method", Value("GET")}}));
  ASSERT_EQ(*asked, 0, "test.active: a client in test mode asked the caller's transport");
  if (fails == sdktest::fails()) {
    std::cout << "test.active: the mock is on, and the caller's transport was not asked\n";
  }
}

// A list replaces the list beneath it whole, the config's and the default alike.
static void list_replaces() {
  Value made = construct(vmap({{"auth", off()}, {"allow", vmap({{"method", strlist({"GET"})}})}}));
  ASSERT_EQ_VAL(at(made, "allow.method"), strlist({"GET"}), "a list replaces the default whole");

  Value cfg = constructConfig();
  sdktest::placeAt(getp(cfg, "options"), sdktest::pathOf("allow.method"), strlist({"GET", "PUT", "POST"}));
  made = constructIn(cfg, vmap({{"auth", off()}, {"allow", vmap({{"method", strlist({"DELETE"})}})}}));
  ASSERT_EQ_VAL(at(made, "allow.method"), strlist({"DELETE"}), "a list replaces the config's whole");

  made = construct(vmap({{"auth", off()}, {"clean", vmap({{"keys", strlist({"zz"})}})}}));
  ASSERT_EQ_VAL(at(made, "clean.keys"), strlist({"zz"}), "clean.keys is replaced whole");

  made = construct(vmap({{"auth", off()}}));
  const OptionEntry* entry = util::OPTION("allow.method");
  ASSERT_TRUE(nullptr != entry && !entry->dflt.is_undef(), "allow.method has a default");
  if (nullptr != entry) ASSERT_EQ_VAL(at(made, "allow.method"), entry->dflt, "the default where none is given");
}

// Each map an option with a default sits in: an empty one is filled, and a
// value of another kind is refused, never replaced by the defaults. So is one
// in place of the feature map that test mode switches the mock on in.
static void map_refusals() {
  int fails = sdktest::fails();
  std::vector<const OptionEntry*> typed;
  for (const OptionEntry* e : util::optionEntries()) {
    if (e->active && !e->dflt.is_undef()) typed.push_back(e);
  }
  std::set<std::string> maps;
  for (const OptionEntry* e : typed) {
    for (size_t dot = e->path.find('.'); std::string::npos != dot; dot = e->path.find('.', dot + 1)) {
      maps.insert(e->path.substr(0, dot));
    }
  }
  ASSERT_TRUE(!maps.empty(), "this SDK's table has no option with a default inside a map");

  for (const std::string& path : maps) {
    Value given = vmap();
    sdktest::placeAt(given, path, vmap());
    sdktest::placeAt(given, sdktest::pathOf("auth.active"), Value(false));
    SdkErrorPtr err = refusal(given, true);
    ASSERT_FALSE((bool)err, "an empty " + path + ": " + (err ? err->msg : std::string()));
    if (err) continue;
    Value made = constructRawIn(constructConfig(), given);
    for (const OptionEntry* e : typed) {
      if (0 != e->path.rfind(path + ".", 0)) continue;
      ASSERT_EQ_VAL(at(made, e->path), e->dflt, e->path);
    }
  }

  std::vector<Value> cases;
  for (const std::string& path : maps) {
    for (const Value& value : {Value(123), Value("x")}) {
      Value given = vmap();
      sdktest::placeAt(given, path, value);
      cases.push_back(given);
    }
  }
  for (const std::string& path : {util::OPTION("feature")->path, sdktest::pathOf("feature.test")}) {
    Value given = vmap();
    sdktest::placeAt(given, path, Value(5));
    sdktest::placeAt(given, util::OPTION("test.active")->path, Value(true));
    cases.push_back(given);
  }
  for (const Value& given : cases) {
    SdkErrorPtr err = refusal(given, true);
    ASSERT_TRUE(err && "options_invalid" == err->code,
      vs::stringify(given) + ": " + (err ? err->code + " " + err->msg : std::string("a client was made")));
  }
  if (fails == sdktest::fails()) {
    std::cout << "construction: refused " << cases.size() << " value(s) given where a map is expected\n";
  }
}

// Each scheme a set sends alone, placing a credential, reads it from the
// options its slots bind: a key or a token as given, HTTP Basic the user and
// password joined and base64-encoded. With auth off nothing goes out.
static void binding() {
  std::vector<Value> placing;
  for (const Value& set : sdktest::sets()) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (1 == held.size() && sdktest::kinded(held[0], sdktest::PLACING)) placing.push_back(held[0]);
  }
  if (placing.empty()) {
    std::cout << "credential: skipped, this SDK declares no scheme placing a credential that a set sends alone\n";
    return;
  }
  // What the last request carried: its URL and every header.
  auto wire = std::make_shared<std::string>();
  vs::Injector fetch = [wire](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    *wire = textOf(vs::getelem(args, Value(int64_t(0)))) + " " +
            vs::jsonify(getp(vs::getelem(args, Value(int64_t(1))), "headers"), 0);
    return fh::fhResponse(200, vmap(), vmap({{"content-type", Value("application/json")}}));
  };
  const std::string pair = util::cleanBase64("ZZKEY01:ZZPASS01");
  for (const Value& scheme : placing) {
    int before = sdktest::fails();
    std::string kind = textOf(getp(scheme, "kind"));
    Value keys = sdktest::credential("ZZKEY01", "ZZPASS01", scheme);
    ASSERT_FALSE(keys.as_map()->empty(), "credential: " + sdktest::vstr(scheme));
    std::string name = textOf(getp(scheme, "name"));
    for (bool switched : {false, true}) {
      Value opts = Struct::clone(keys);
      if (switched) {
        sdktest::placeAt(opts, "auth", off(), true);
      } else if (!name.empty()) {
        sdktest::placeAt(opts, "auth.scheme", Value(name));
      }
      sdktest::placeAt(opts, "base", Value(KEYLESS_BASE));
      sdktest::placeAt(opts, "system.fetch", Value(fetch));
      std::shared_ptr<ProjectNameSDK> client;
      try {
        client = std::make_shared<ProjectNameSDK>(sdktest::atPath(opts));
      } catch (const SdkErrorPtr& e) {
        ASSERT_TRUE(false, "credential: " + kind + ": " + e->msg);
        break;
      }
      wire->clear();
      Value res = client->direct(vmap({{"path", Value("/probe")}, {"method", Value("GET")}}));
      ASSERT_TRUE(is_true(getp(res, "ok")), "credential: " + kind + ": the request failed: " + sdktest::vstr(res));
      if (switched) {
        ASSERT_TRUE(std::string::npos == wire->find("ZZKEY01") && std::string::npos == wire->find("ZZPASS01") &&
                      std::string::npos == wire->find(pair),
                    "credential: " + kind + ": a credential went out with auth off: " + *wire);
      } else {
        ASSERT_TRUE(std::string::npos != wire->find("basic" == kind ? pair : std::string("ZZKEY01")),
                    "credential: " + kind + ": " + *wire);
      }
    }
    if (before != sdktest::fails()) continue;
    std::string ids;
    for (const std::string& id : sdktest::slotIds(scheme)) ids += (ids.empty() ? "" : ", ") + id;
    std::cout << "credential: " << kind << " through " << ids << ", none with auth off\n";
  }
}

// A value of the kind an option's earlier form took, beneath a path no option has.
static Value earlierValue(const std::string& from) {
  if ("null" == from) return Value(nullptr);
  if ("map" == from) return vmap({{"earlier", Value("x")}});
  if ("list" == from) return vlist({Value("x")});
  if ("number" == from) return Value(int64_t(2));
  if ("boolean" == from) return Value(true);
  return Value("2");
}

static bool wasOf(const OptionEntry* e, const std::string& at) {
  return e->was.end() != std::find(e->was.begin(), e->was.end(), at);
}

// Where an option set at a former path is set now: each option that names it.
static std::string movedTo(const std::string& at) {
  std::vector<std::string> paths;
  for (const OptionEntry* e : util::optionEntries()) {
    if (e->active && wasOf(e, at)) paths.push_back(e->path);
  }
  std::sort(paths.begin(), paths.end());
  std::string out;
  for (const auto& path : paths) out += (out.empty() ? "" : " or ") + path;
  return out;
}

// Why a caller who sets a path no scheme reads is refused: the first option in
// the table that no scheme reads and that sits there.
static std::string unusedAt(const std::string& at) {
  for (const OptionEntry* e : util::optionEntries()) {
    if (!is_nullish(e->unused) && (e->path == at || wasOf(e, at))) return as_str(e->unused);
  }
  return "";
}

// Options with auth off, at the paths this SDK sets them, and value set at a raw path.
static Value offWith(const std::string& path, const Value& value) {
  Value given = sdktest::atPath(vmap({{"auth", off()}}));
  sdktest::placeAt(given, path, value, true);
  return given;
}

static void refusedRaw(const Value& options, const std::string& code, const std::string& want) {
  SdkErrorPtr err = refusal(options, true);
  ASSERT_TRUE(err && code == err->code && endsWith(err->msg, want), want + ": " + (err ? err->msg : "no refusal"));
}

// Each option the model moved, retyped or retired: set where it was, set as it
// was, or set at all, construction is refused, naming where it is set now or
// what to pass.
static void option_refusals() {
  int fails = sdktest::fails();
  int moved = 0, earlier = 0, retired = 0, unused = 0;
  for (const OptionEntry* e : util::optionEntries()) {
    for (const std::string& was : e->active ? e->was : std::vector<std::string>{}) {
      // The deepest key set is the one refused, though a map beneath another
      // moved option sets that option too.
      refusedRaw(offWith(was, Value("x")), "option_moved",
                 ": the " + was + " option has moved: set " + movedTo(was) + " instead");
      moved++;
    }
    if (e->earlier) {
      refusedRaw(offWith(e->earlier->at, earlierValue(e->earlier->from)), e->earlier->code,
                 ": the " + e->earlier->at + " option " + e->earlier->text);
      earlier++;
    }
    if (!is_nullish(e->retired)) {
      std::string reason = as_str(e->retired);
      refusedRaw(offWith(e->path, Value("x")), "option_retired",
                 "the " + e->path + " option is retired" + (reason.empty() ? "" : ": " + reason));
      retired++;
    }
    if (!is_nullish(e->unused)) {
      std::vector<std::string> paths{e->path};
      paths.insert(paths.end(), e->was.begin(), e->was.end());
      for (const std::string& at : paths) {
        if (!movedTo(at).empty()) continue;
        refusedRaw(offWith(at, Value("x")), "option_unused", ": the " + at + " option is not used: " + unusedAt(at));
        unused++;
      }
    }
  }
  if (fails == sdktest::fails()) {
    std::cout << "options: refused " << moved << " moved, " << earlier << " in an earlier form, " << retired
              << " retired, " << unused << " unused\n";
  }
}

static std::string activePath(const std::string& name) { return sdktest::pathOf("feature." + name + ".active"); }

// Options for a live client that turns each of these features on.
static Value turningOn(const std::vector<std::string>& names, bool testmode = false) {
  Value opts = sdktest::asGiven(vmap({{"base", Value("https://required.example.test")}, {"auth", off()}}));
  for (const std::string& name : names) sdktest::placeAt(opts, activePath(name), Value(true));
  if (testmode) sdktest::placeAt(opts, sdktest::pathOf("test.active"), Value(true));
  return opts;
}

static Value turningOff(const std::string& name) {
  Value opts = turningOn({});
  sdktest::placeAt(opts, activePath(name), Value(false));
  return opts;
}

// The config as a model that turns the feature on leaves it.
static Value switchedOn(const std::string& name) {
  Value config = makeConfig();
  const std::string inside = sdktest::pathOf("feature") + "." + name + ".";
  const std::string path = activePath(name);
  sdktest::placeAt(config, 0 == path.rfind(inside, 0) ? "feature." + name + ".options." + path.substr(inside.size())
                                                      : "options." + path, Value(true));
  return config;
}

// A client outside test mode has to set a required option, and one of a
// feature's only where it turns the feature on, however it does.
static void a_required_option() {
  int fails = sdktest::fails();
  std::vector<const OptionEntry*> required;
  std::vector<std::string> names;
  for (const OptionEntry* e : util::optionEntries()) {
    if (!e->required) continue;
    required.push_back(e);
    if (!e->feature.empty() && "test" != e->feature &&
        names.end() == std::find(names.begin(), names.end(), e->feature)) names.push_back(e->feature);
  }
  if (required.empty()) {
    std::cout << "required: skipped, this SDK requires no option\n";
    return;
  }

  // A test client is refused for none, and shows which start with no value.
  const Value held = constructRawIn(makeConfig(), turningOn(names, true));
  const Value starts = constructRawIn(makeConfig(), turningOn({}, true));
  std::vector<std::string> own;
  for (const std::string& name : names) {
    if (is_true(util::optionWalk(starts, activePath(name)))) own.push_back(name);
  }
  auto wanted = [&](const std::vector<std::string>& on) -> const OptionEntry* {
    for (const OptionEntry* e : required) {
      Value val = util::optionWalk(held, e->path);
      if (!is_nullish(val) && !(val.is_string() && val.as_string().empty())) continue;
      if (e->feature.empty() || on.end() != std::find(on.begin(), on.end(), e->feature)) return e;
    }
    return nullptr;
  };
  int refused = 0, created = 0;
  auto judge = [&](const Value& config, const Value& options, const std::vector<std::string>& on) {
    const OptionEntry* want = wanted(on);
    SdkErrorPtr err = refusalIn(config, options, true);
    if (nullptr == want) {
      ASSERT_FALSE((bool)err, "a client that needs no required option: " + (err ? err->msg : std::string()));
      created++;
      return;
    }
    const std::string says = ": the " + want->path + " option is required";
    ASSERT_TRUE(err && "option_required" == err->code && endsWith(err->msg, says),
                says + ": " + (err ? err->msg : "no refusal"));
    refused++;
  };

  judge(makeConfig(), turningOn({}), own);
  for (const std::string& name : names) {
    std::vector<std::string> others;
    for (const std::string& one : own) {
      if (one != name) others.push_back(one);
    }
    std::vector<std::string> with = others;
    with.push_back(name);
    judge(makeConfig(), turningOn({name}), with);
    judge(switchedOn(name), turningOn({}), with);
    judge(makeConfig(), turningOff(name), others);
    judge(switchedOn(name), turningOff(name), others);
    if (activePath(name) == sdktest::pathOf("feature") + "." + name + ".active") {
      Value listed = turningOn({});
      sdktest::placeAt(listed, sdktest::pathOf("feature"),
                       vlist({vmap({{"name", Value(name)}, {"active", Value(true)}})}), true);
      judge(makeConfig(), listed, with);
    }
  }
  if (fails == sdktest::fails()) {
    std::cout << "required: refused " << refused << " client(s), created " << created << " with its feature off\n";
  }
}

// Whether two values are equal, the members of a map in any order.
static bool alike(const Value& a, const Value& b) {
  if (!a.is_map() || !b.is_map()) return a == b;
  bool same = a.as_map()->size() == b.as_map()->size();
  for (const auto& kv : *a.as_map()) same = same && alike(kv.second, getp(b, kv.first));
  return same;
}

// A feature that starts has the settings the model gives it, whether its switch
// alone is given or the model starts it, and wherever this SDK sets the switch.
static void model_settings() {
  int fails = sdktest::fails(), held = 0;
  const Value features = getp(makeConfig(), "feature");
  std::vector<std::vector<std::string>> switches = {{}};
  if (features.is_map()) {
    for (const auto& kv : *features.as_map()) switches.push_back({kv.first});
  }
  for (const std::vector<std::string>& on : switches) {
    const Value options = sdktest::filled(turningOn(on));
    const Value made = constructRawIn(makeConfig(), options);
    for (size_t i = 1; i < switches.size(); i++) {
      const std::string& name = switches[i][0];
      const Value own = getp(getp(features, name), "options");
      if (!own.is_map() || !is_true(util::optionWalk(made, activePath(name)))) continue;
      for (const auto& kv : *own.as_map()) {
        const std::string path = sdktest::pathOf("feature") + "." + name + "." + kv.first;
        if ("active" == kv.first || !is_nullish(util::optionWalk(options, path))) continue;
        const Value got = util::optionWalk(made, path);
        ASSERT_TRUE(alike(got, kv.second), path + " is " + sdktest::vstr(got));
        held++;
      }
    }
  }
  if (fails == sdktest::fails()) std::cout << "features: a client held " << held << " setting(s) of the model\n";
}

// Whether this SDK's table refuses a key as given: set at a former path, in a
// former form, or retired.
static bool refuses(const std::string& at, const Value& value, const std::string& code) {
  for (const OptionEntry* e : util::optionEntries()) {
    bool formed = e->earlier && e->earlier->at == at && e->earlier->code == code;
    if ("option_moved" == code) {
      if ((e->active && wasOf(e, at)) || formed) return true;
    } else if ("option_retired" == code) {
      if (!is_nullish(e->retired) && e->path == at) return true;
    } else if (formed && ("null" == e->earlier->from) == value.is_null()) {
      return true;
    }
  }
  return false;
}

// The refusals a caller of an earlier release meets first, word for word.
static void earlier_forms() {
  int fails = sdktest::fails();
  auto moved = [](const std::string& id) { return "has moved: set " + sdktest::pathOf(id) + " instead"; };
  struct Case {
    std::string at;
    Value value;
    std::string code;
    std::string words;
  };
  std::vector<Case> cases = {
    {"prefix", Value("/v1"), "option_moved", moved("path.prefix")},
    {"suffix", Value(".json"), "option_moved", moved("path.suffix")},
    {"maxBuffer", Value(int64_t(10)), "option_moved", moved("limit.buffer")},
    {"server", Value("sandbox"), "option_moved", moved("server.name")},
    {"server", vmap({{"region", Value("us")}}), "option_moved", moved("server.variable")},
    {"auth", Value(nullptr), "option_retyped", "is a map now: pass { active: false } in place of null"},
    {"allow.op", Value("load,list"), "option_retyped",
     "is a list now: pass ['load', 'list'] in place of 'load,list'"},
    {"allow.method", Value("GET,POST"), "option_retyped",
     "is a list now: pass ['GET', 'POST'] in place of 'GET,POST'"},
    {"clean.keys", Value("key,secret"), "option_retyped",
     "is a list now: pass ['key', 'secret'] in place of 'key,secret'"},
    {"clean.hint", Value("2"), "option_retyped", "is an integer now: pass 2 in place of '2'"},
    {"entity", vmap(), "option_retired", "is retired: no client reads it"},
  };
  int pinned = 0;
  for (const Case& c : cases) {
    if (!refuses(c.at, c.value, c.code)) {
      std::cout << "options: " << c.at << " is not refused as " << c.code << " in this SDK\n";
      continue;
    }
    Value given = vmap();
    sdktest::placeAt(given, c.at, c.value, true);
    SdkErrorPtr err = refusal(given, true);
    std::string want = "Probe: the " + c.at + " option " + c.words;
    ASSERT_TRUE((bool)err, want);
    if (!err) continue;
    ASSERT_EQ(err->code, c.code, err->msg);
    ASSERT_EQ(err->msg, want, "the earlier form's refusal, word for word");
    pinned++;
  }
  if (fails == sdktest::fails()) std::cout << "options: " << pinned << " earlier form(s) refused word for word\n";
}

// Given several keys it refuses, a constructor names the deepest, and of keys
// as deep, the first in its option table: test.entity before entity, though
// entity comes first.
static void deepest_key() {
  int fails = sdktest::fails();
  if (!refuses("entity", vmap(), "option_retired") || !refuses("test.entity", vmap(), "option_retired")) {
    std::cout << "options: deepest skipped, entity and test.entity are not both retired here\n";
    return;
  }
  std::string reason;
  for (const OptionEntry* e : util::optionEntries()) {
    if ("test.entity" == e->path && !is_nullish(e->retired)) {
      reason = as_str(e->retired);
      break;
    }
  }
  // Each pair is given in both orders: the table decides, not the caller.
  std::string want = "Probe: the test.entity option is retired: " + reason;
  for (bool reverse : {false, true}) {
    SdkErrorPtr err = refusal(reverse ? vmap({{"test", vmap({{"entity", vmap()}})}, {"entity", vmap()}})
                                      : vmap({{"entity", vmap()}, {"test", vmap({{"entity", vmap()}})}}), true);
    ASSERT_TRUE((bool)err, "a client was made with entity and test.entity set");
    if (err) {
      ASSERT_EQ(err->code, std::string("option_retired"), err->msg);
      ASSERT_EQ(err->msg, want, "the deepest key is refused");
    }
  }

  std::string first;
  for (const OptionEntry* e : util::optionEntries()) {
    if (!first.empty()) break;
    if (!is_nullish(e->retired) && "entity" == e->path) first = e->path;
    for (const std::string& was : e->was) {
      if (first.empty() && e->active && ("prefix" == was || "maxBuffer" == was)) first = was;
    }
  }
  for (bool reverse : {false, true}) {
    SdkErrorPtr err = refusal(reverse
      ? vmap({{"maxBuffer", Value(int64_t(1))}, {"prefix", Value("/v1")}, {"entity", vmap()}})
      : vmap({{"entity", vmap()}, {"prefix", Value("/v1")}, {"maxBuffer", Value(int64_t(1))}}), true);
    ASSERT_TRUE(err && !first.empty() && std::string::npos != err->msg.find(": the " + first + " option "),
                err ? err->msg : std::string("expected a refusal"));
  }
  if (fails == sdktest::fails()) std::cout << "options: the deepest key refused, then the first in the table\n";
}

template <typename T, typename = void>
struct AssignableOptions : std::false_type {};
template <typename T>
struct AssignableOptions<T, std::void_t<decltype(&T::options)>>
    : std::is_member_object_pointer<decltype(&T::options)> {};

static_assert(!AssignableOptions<ProjectNameSDK>::value && !AssignableOptions<Context>::value,
              "the options of a client and of its contexts take no assignment");

// The client reads its options once, from a map of its own: its options()
// and a context's options() each hand out a copy, so a write
// into one, at any depth, changes no request.
static void a_write_into_the_options_changes_no_request() {
  auto sent = std::make_shared<std::vector<std::string>>();
  vs::Injector fetch = [sent](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    std::string url = textOf(vs::getelem(args, Value(int64_t(0))));
    std::string line = 0 == url.rfind(KEYLESS_BASE, 0) ? "base" : url;
    std::vector<std::string> probes;
    Value headers = getp(vs::getelem(args, Value(int64_t(1))), "headers");
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) {
        if (0 == lower(kv.first).rfind("x-probe-", 0)) probes.push_back(lower(kv.first));
      }
    }
    std::sort(probes.begin(), probes.end());
    for (const auto& probe : probes) line += " " + probe;
    sent->push_back(line);
    return fh::fhResponse(200, vmap(), vmap({{"content-type", Value("application/json")}}));
  };
  // A project may start cache for every client, which would answer the repeats.
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({
    {"base", Value(KEYLESS_BASE)}, {"auth", off()},
    {"headers", vmap({{"x-probe-a", Value("1")}})},
    {"feature", vmap({{"cache", off()}})},
    {"system", vmap({{"fetch", Value(fetch)}})}})));
  auto call = [&]() {
    Value res = client->direct(vmap({{"path", Value("/probe")}, {"method", Value("GET")}}));
    ASSERT_TRUE(is_true(getp(res, "ok")), "the probe request failed: " + sdktest::vstr(res));
  };

  call();
  Value copy = client->options();
  map_put(util::optionWalk(copy, sdktest::pathOf("headers")), "x-probe-b", Value("2"));
  ASSERT_TRUE(map_contains(util::optionWalk(copy, sdktest::pathOf("headers")), "x-probe-b"),
              "the copy options() returns takes a write");
  call();
  const std::string written = "https://written.example.test";
  std::vector<std::string> keys = sdktest::pathKeys(sdktest::pathOf("base"));
  Value root = client->getRootCtx()->options();
  Value up = root;
  for (size_t i = 0; i + 1 < keys.size(); i++) up = mapget(up, keys[i]);
  map_put(up, keys.back(), Value(written));
  ASSERT_EQ_VAL(util::optionWalk(root, sdktest::pathOf("base")), Value(written),
                "the copy the root context's options() returns takes a write");
  call();
  map_put(util::optionWalk(client->options(), sdktest::pathOf("headers")), "x-probe-c", Value("3"));
  call();

  ASSERT_EQ((int)sent->size(), 4, "one request a call");
  for (const auto& line : *sent) ASSERT_EQ(line, std::string("base x-probe-a"), "a write reached a request");
  ASSERT_FALSE(map_contains(util::optionWalk(client->getRootCtx()->options(), sdktest::pathOf("headers")),
                            "x-probe-b"), "the root context's options hold the caller's headers");
  Value held = util::optionWalk(client->options(), sdktest::pathOf("headers"));
  ASSERT_TRUE(held.is_map() && map_contains(held, "x-probe-a") && !map_contains(held, "x-probe-b") &&
              !map_contains(held, "x-probe-c"), "the options hold the caller's headers: " + sdktest::vstr(held));
  ASSERT_EQ_VAL(util::optionWalk(client->options(), sdktest::pathOf("base")), Value(KEYLESS_BASE),
                "the options hold the caller's base");
}

// D21: a call's control headers replace the client's of the same name,
// whatever its case, for that call alone; a null removes one, a value under
// a credential name is masked from then on, and one under the scheme's
// header name is sent in place of the client's credential.
static void headers_in_a_call_s_control_reach_that_call_alone() {
  auto sent = std::make_shared<std::vector<std::string>>();
  vs::Injector fetch = [sent](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    std::vector<std::string> probes;
    Value headers = getp(vs::getelem(args, Value(int64_t(1))), "headers");
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) {
        std::string name = lower(kv.first);
        if (0 == name.rfind("x-probe-", 0)) probes.push_back(name + "=" + textOf(kv.second));
      }
    }
    std::sort(probes.begin(), probes.end());
    std::string line;
    for (const auto& probe : probes) line += (line.empty() ? "" : " ") + probe;
    sent->push_back(line);
    return fh::fhResponse(200, vmap(), vmap({{"content-type", Value("application/json")}}));
  };
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({
    {"base", Value(KEYLESS_BASE)}, {"auth", off()},
    {"headers", vmap({{"x-probe-a", Value("1")}, {"x-probe-b", Value("2")}})},
    {"system", vmap({{"fetch", Value(fetch)}})}})));
  auto call = [&](const Value& headers) {
    Value args = vmap({{"path", Value("/probe")}, {"method", Value("GET")}});
    if (headers.is_map()) map_put(args, "ctrl", vmap({{"headers", headers}}));
    Value res = client->direct(args);
    ASSERT_TRUE(is_true(getp(res, "ok")), "the probe request failed: " + sdktest::vstr(res));
  };

  const std::string token = "call-token-k3v8";
  call(vmap({{"X-Probe-A", Value("9")}, {"x-probe-b", Value(nullptr)}, {"x-probe-c", Value("3")}}));
  call(Value::undef());
  call(vmap({{"Authorization", Value("Bearer " + token)}}));

  ASSERT_EQ((int)sent->size(), 3, "one request a call");
  ASSERT_EQ((*sent)[0], std::string("x-probe-a=9 x-probe-c=3"), "the call's own headers");
  ASSERT_EQ((*sent)[1], std::string("x-probe-a=1 x-probe-b=2"), "the next call's headers");
  std::string seen = textOf(client->getUtility()->clean(client->getRootCtx(), Value("sent Bearer " + token)));
  ASSERT_TRUE(std::string::npos == seen.find(token), "a call's credential header is masked: " + seen);

  // Where the scheme places its credential in a header, a call's own goes in its place.
  Value config = makeConfig();
  Value schemes = getp(config, "schemes");
  Value scheme = schemes.is_list() && !schemes.as_list()->empty() ? (*schemes.as_list())[0] : Value::undef();
  Value auth = getp(scheme, "auth").is_map() ? getp(scheme, "auth")
                                             : getp(sdktest::atHome(getp(config, "options")), "auth");
  std::string where = textOf(getp(auth, "in"));
  // A first set of several schemes takes no auth.name.
  if (!auth.is_map() || !sdktest::kinded(scheme, sdktest::RAW) || 1 < firstSchemes().size() ||
      !(where.empty() || "header" == where)) {
    std::cout << "construction: no scheme sends a credential header, so a call's own goes unpinned\n";
    return;
  }
  Value keyed = sdktest::atPath(sdktest::withCredential(vmap({
    {"base", Value(KEYLESS_BASE)},
    {"auth", vmap({{"name", Value("x-probe-key")}})},
    {"feature", vmap({{"secrets", vmap({{"active", Value(false)}})}})},
    {"system", vmap({{"fetch", Value(fetch)}})}}), "client-key-q7"));
  Value credential = getp(scheme, "credential").is_list() ? getp(scheme, "credential") : getp(config, "credential");
  if (credential.is_list()) {
    for (const Value& name : *credential.as_list()) vs::setpath_v(keyed, name, Value("client-key-q7"));
  }
  sent->clear();
  client = std::make_shared<ProjectNameSDK>(keyed);
  call(vmap({{"X-Probe-Key", Value("call-key-w2")}}));
  ASSERT_EQ((int)sent->size(), 1, "one request a call");
  if (1 == sent->size()) {
    ASSERT_EQ((*sent)[0], std::string("x-probe-key=call-key-w2"),
              "a call's credential header goes in place of the client's");
  }
}

// ---- sets -----------------------------------------------------------------

static std::string nameOf(const Value& node) { return textOf(getp(node, "name")); }

static bool signing(const Value& set) {
  for (const Value& scheme : sdktest::setSchemes(set)) {
    if ("hmac" == textOf(getp(scheme, "kind"))) return true;
  }
  return false;
}

static std::string joinedOf(const std::vector<std::string>& items, const std::string& quote) {
  std::string out;
  for (const auto& item : items) out += (out.empty() ? "" : " and ") + quote + item + quote;
  return out;
}

// What a set is refused without, by path.
static std::vector<std::string> requiredPaths(const Value& set) {
  std::vector<std::string> out;
  for (const std::string& id : idsOf(set, "credential")) out.push_back(util::optionPath(id));
  return out;
}

// The options a client of this SDK's own config makes, where the generator
// sets each.
static std::string chosen(const Value& options) {
  try {
    return textOf(at(constructIn(makeConfig(), withBase(options)), "auth.scheme"));
  } catch (const SdkErrorPtr& e) {
    ASSERT_TRUE(false, "no client: " + e->code + ": " + e->msg);
  }
  return "";
}

static void refusedBy(const Value& options, const std::string& code, const std::vector<std::string>& words) {
  SdkErrorPtr err = refusalIn(makeConfig(), withBase(options));
  ASSERT_TRUE((bool)err, "expected a " + code + " error: " + sdktest::vstr(options));
  if (!err) return;
  ASSERT_EQ(err->code, code, err->msg);
  for (const auto& word : words) ASSERT_TRUE(std::string::npos != err->msg.find(word), word + ": " + err->msg);
}

// The options with auth naming a set, its other auth options gone.
static Value naming(Value options, const std::string& set) {
  sdktest::placeAt(options, "auth", vmap({{"scheme", Value(set)}}), true);
  return options;
}

// A value for each option a set's schemes read, and the signer on where the
// set signs and this SDK carries it.
static Value keysOf(const Value& set) {
  Value keys = vmap();
  for (const std::string& id : sdktest::setIds(set)) sdktest::placeAt(keys, util::optionPath(id), Value("v1"));
  if (signing(set) && fh::fhHasFeature("hmac")) sdktest::placeAt(keys, "feature.hmac.active", Value(true));
  return keys;
}

// The options with the secrets and station features off, where this SDK carries
// them: a model that switches one on exempts every client from the refusal.
static Value quietly(Value options) {
  for (const std::string name : {"secrets", "station"}) {
    if (fh::fhHasFeature(name)) sdktest::placeAt(options, "feature." + name + ".active", Value(false));
  }
  return options;
}

// Whether a client of a set can be built outside test mode.
static bool buildable(const Value& set) {
  return !signing(set) || fh::fhHasFeature("hmac") || idsOf(set, "credential").empty();
}

// A set is named by its schemes' declared names joined by +, in any order; a
// set of one scheme by that name, or by a kind no other scheme has. A name no
// set sends alone, an unknown name and a shared kind are refused, listing the sets.
static void auth_scheme_names_a_set() {
  int fails = sdktest::fails();
  std::vector<Value> all = sdktest::sets();
  std::vector<Value> named;
  for (const Value& set : all) {
    if (!nameOf(set).empty() && buildable(set)) named.push_back(set);
  }
  if (named.empty()) {
    std::cout << "sets: skipped, this SDK declares no named set\n";
    return;
  }
  std::vector<Value> declared;
  for (const Value& set : all) {
    for (const Value& scheme : sdktest::setSchemes(set)) {
      auto held = std::find_if(declared.begin(), declared.end(),
                               [&](const Value& each) { return nameOf(each) == nameOf(scheme); });
      if (declared.end() == held) {
        declared.push_back(scheme);
      } else {
        *held = scheme;
      }
    }
  }
  std::vector<std::string> kinds;
  for (const Value& scheme : declared) kinds.push_back(textOf(getp(scheme, "kind")));
  auto isName = [&](const std::string& kind) {
    return std::any_of(declared.begin(), declared.end(), [&](const Value& s) { return nameOf(s) == kind; });
  };
  auto many = [&](const std::string& kind) { return std::count(kinds.begin(), kinds.end(), kind); };
  int bykind = 0;
  for (const Value& set : named) {
    std::vector<Value> held = sdktest::setSchemes(set);
    std::string reversed;
    for (auto it = held.rbegin(); it != held.rend(); ++it) reversed += (reversed.empty() ? "" : "+") + nameOf(*it);
    for (const std::string& name : {nameOf(set), reversed}) {
      ASSERT_EQ(chosen(naming(keysOf(set), name)), nameOf(set), name);
    }
    std::string kind = textOf(getp(held[0], "kind"));
    if (1 == held.size() && 1 == many(kind) && !isName(kind)) {
      ASSERT_EQ(chosen(naming(keysOf(set), kind)), nameOf(set), kind);
      bykind++;
    }
  }
  std::string listed;
  for (const Value& set : all) listed += (listed.empty() ? "" : ", ") + nameOf(set);
  refusedBy(naming(vmap(), "zznoset"), "scheme_unknown", {"'zznoset'", listed});
  std::vector<std::string> alone;
  for (const Value& set : all) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (1 == held.size()) alone.push_back(nameOf(held[0]));
  }
  std::string inner;
  for (const Value& scheme : declared) {
    if (alone.end() == std::find(alone.begin(), alone.end(), nameOf(scheme))) {
      inner = nameOf(scheme);
      break;
    }
  }
  if (!inner.empty()) {
    std::string holder;
    for (const Value& set : all) {
      std::vector<Value> held = sdktest::setSchemes(set);
      if (std::any_of(held.begin(), held.end(), [&](const Value& s) { return nameOf(s) == inner; })) {
        holder = nameOf(set);
        break;
      }
    }
    refusedBy(naming(vmap(), inner), "scheme_unknown", {"'" + inner + "'", holder});
  }
  std::string shared;
  for (const std::string& kind : kinds) {
    if (1 < many(kind) && !isName(kind)) {
      shared = kind;
      break;
    }
  }
  if (!shared.empty()) refusedBy(naming(vmap(), shared), "scheme_ambiguous", {"'" + shared + "'"});
  if (fails == sdktest::fails()) {
    std::cout << "sets: named " << named.size() << " set(s), " << bykind << " by kind, refused "
              << (1 + (inner.empty() ? 0 : 1) + (shared.empty() ? 0 : 1)) << " name(s)\n";
  }
}

// With none named, the server in use names the set; else the first set whose
// every option has a value; else the first, sent with what it has.
static void with_no_set_named_the_first_whose_every_option_has_a_value() {
  int fails = sdktest::fails();
  std::vector<Value> all = sdktest::sets();
  std::vector<Value> usable;
  for (const Value& set : all) {
    if (buildable(set)) usable.push_back(set);
  }
  if (all.size() < 2 || usable.size() < 2) {
    std::cout << "sets: skipped, this SDK declares one set\n";
    return;
  }
  int met = 0;
  for (const Value& set : usable) {
    std::vector<std::string> given = sdktest::setIds(set);
    std::string expected;
    for (const Value& held : all) {
      std::vector<std::string> ids = sdktest::setIds(held);
      if (std::all_of(ids.begin(), ids.end(), [&](const std::string& id) {
            return given.end() != std::find(given.begin(), given.end(), id);
          })) {
        expected = nameOf(held);
        break;
      }
    }
    ASSERT_EQ(chosen(keysOf(set)), expected, nameOf(set));
    if (expected == nameOf(set)) met++;
  }
  ASSERT_EQ(chosen(vmap({{"test", active(true)}})), nameOf(all[0]), "test mode sends the first set");
  int byserver = 0;
  Value servers = getp(makeConfig(), "servers");
  for (const Value& server : servers.is_list() ? *servers.as_list() : std::vector<Value>{}) {
    Value setname = getp(server, "set");
    if (!setname.is_string()) continue;
    auto set = std::find_if(all.begin(), all.end(), [&](const Value& s) { return nameOf(s) == setname.as_string(); });
    if (all.end() == set || !buildable(*set)) continue;
    Value opts = keysOf(*set);
    sdktest::placeAt(opts, "server", vmap({{"name", getp(server, "name")}}), true);
    ASSERT_EQ(chosen(opts), nameOf(*set), nameOf(server));
    byserver++;
  }
  if (fails == sdktest::fails()) {
    std::cout << "sets: chose " << met << " of " << usable.size() << " set(s) by their values, " << byserver
              << " by the server\n";
  }
}

// Where the project requires its credential, a client no set of which it can
// send is refused, naming every set that needs one, sets by or and options by
// and; a set the caller names is refused without its own options, by path.
static void refuses_a_client_that_can_send_no_set_naming_each() {
  int fails = sdktest::fails();
  std::vector<Value> all = sdktest::sets();
  std::vector<Value> required;
  for (const Value& set : all) {
    if (!idsOf(set, "credential").empty()) required.push_back(set);
  }
  if (required.empty() || idsOf(all[0], "credential").empty()) {
    std::cout << "sets: skipped, this SDK's project requires no credential of its first set\n";
    return;
  }
  std::string words = "set ";
  if (1 < required.size()) {
    for (size_t i = 0; i < required.size(); i++) {
      words += (0 < i ? ", or " : "") + joinedOf(requiredPaths(required[i]), "`");
    }
  } else {
    words += "the " + joinedOf(requiredPaths(all[0]), "") + " option";
  }
  refusedBy(quietly(vmap()), "auth_required", {words, authOff()});
  int named = 0;
  for (const Value& set : required) {
    if (nameOf(set).empty() || !buildable(set)) continue;
    refusedBy(naming(quietly(vmap()), nameOf(set)), "auth_required",
              {"set the " + joinedOf(requiredPaths(set), "") + " option"});
    SdkErrorPtr err = refusalIn(makeConfig(), withBase(naming(quietly(keysOf(set)), nameOf(set))));
    ASSERT_FALSE((bool)err, nameOf(set) + ": no client: " + (err ? err->msg : std::string()));
    named++;
  }
  if (fails == sdktest::fails()) {
    std::cout << "sets: refused naming " << required.size() << " set(s), and " << named
              << " named set(s) without their own options\n";
  }
}

// auth.name and auth.prefix place the credential of a set of one scheme; a
// set of several places each where the API declares it, and refuses either.
static void a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix() {
  int fails = sdktest::fails();
  std::vector<Value> several;
  for (const Value& set : sdktest::sets()) {
    if (1 < sdktest::setSchemes(set).size() && buildable(set)) several.push_back(set);
  }
  if (several.empty()) {
    std::cout << "sets: skipped, every set of this SDK holds one scheme\n";
    return;
  }
  for (const Value& set : several) {
    for (const std::string key : {"name", "prefix"}) {
      Value opts = keysOf(set);
      sdktest::placeAt(opts, "auth", vmap({{"scheme", Value(nameOf(set))}, {key, Value("zz")}}), true);
      refusedBy(opts, "set_placement", {"'" + nameOf(set) + "'", sdktest::pathOf("auth." + key)});
    }
  }
  if (fails == sdktest::fails()) {
    std::cout << "sets: refused auth.name and auth.prefix for " << several.size() << " set(s) of several schemes\n";
  }
}

// One direct call of a client of these options, given parts of its own.
static Sent sentWith(const Value& options, const sdktest::Way& call = {}) {
  auto sent = std::make_shared<std::vector<KeylessRequest>>();
  vs::Injector fetch = [sent](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    sent->push_back(requestOf(args));
    return fh::fhResponse(200, vmap(), vmap({{"content-type", Value("application/json")}}));
  };
  Value opts = withBase(options);
  sdktest::placeAt(opts, "system.fetch", Value(fetch));
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(opts));
  Value args = vmap({{"path", Value("/probe")}, {"method", Value("GET")}});
  if (!call.first.empty()) map_put(args, call.first, call.second);
  Value res = client->direct(args);
  ASSERT_TRUE(is_true(getp(res, "ok")), "the request failed: " + sdktest::vstr(res));
  return {client, sent->empty() ? KeylessRequest{} : sent->front(), ""};
}

// A value that went out as a credential is one the cleaned copies mask.
static bool registered(const Sent& sent, const std::string& value) {
  if (!sent.client) return false;
  return std::string::npos == textOf(sent.client->getUtility()->clean(sent.client->getRootCtx(), Value(value))).find(value);
}

static std::string formed(const Value& scheme, const std::string& value) {
  Value auth = getp(scheme, "auth");
  Value in = getp(auth, "in");
  Value prefix = getp(auth, "prefix");
  std::string by = (!in.is_string() || "header" == in.as_string()) && prefix.is_string() ? prefix.as_string() : "";
  return by.empty() ? value : by + " " + value;
}

// With no feature placing it, each scheme of a set of several sends its own
// options where the API declares it, whether the set is named or chosen by
// its values. Of schemes that share a place the last one's credential is there.
static void a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it() {
  int fails = sdktest::fails();
  std::vector<Value> several;
  for (const Value& set : sdktest::sets()) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (1 < held.size() &&
        std::all_of(held.begin(), held.end(), [](const Value& s) { return sdktest::kinded(s, sdktest::PLACING); })) {
      several.push_back(set);
    }
  }
  if (several.empty()) {
    std::cout << "sets: skipped, this SDK declares no set of several schemes that each place a credential\n";
    return;
  }
  int count = 0;
  for (const Value& set : several) {
    std::vector<Value> held = sdktest::setSchemes(set);
    std::vector<std::pair<std::string, std::string>> own;
    for (size_t i = 0; i < held.size(); i++) {
      own.push_back({"ZZSET" + std::to_string(i) + "A", "ZZSET" + std::to_string(i) + "B"});
    }
    Value keys = vmap();
    for (size_t i = 0; i < held.size(); i++) {
      bool basic = "basic" == textOf(getp(held[i], "kind"));
      sdktest::withCredential(keys, own[i].first.c_str(), basic ? own[i].second.c_str() : nullptr, held[i]);
    }
    std::vector<Value> ways = {naming(Struct::clone(keys), nameOf(set))};
    if (nameOf(set) == chosen(keys)) ways.push_back(keys);
    for (const Value& options : ways) {
      KeylessRequest wire = sentWith(quietly(options)).wire;
      std::string shown = wire.shown();
      for (size_t i = 0; i < held.size(); i++) {
        if (sdktest::placeShared(held, i, i + 1)) continue;
        std::string value = "basic" == textOf(getp(held[i], "kind")) ?
          util::cleanBase64(own[i].first + ":" + own[i].second) : own[i].first;
        ASSERT_EQ_VAL(carried(wire, held[i]), Value(formed(held[i], value)),
                      nameOf(set) + ": " + nameOf(held[i]) + ": " + shown);
        count++;
      }
    }
  }
  if (fails == sdktest::fails()) {
    std::cout << "sets: placed " << count << " credential(s) of " << several.size()
              << " set(s) of several schemes, each where its scheme declares it\n";
  }
}

// auth.name moves the credential of a set of one scheme. What the caller sets
// under either name goes out where the client places none, and is a value to
// clean; both names give way to a credential the client places.
static void what_a_caller_sets_under_a_renamed_credential() {
  int fails = sdktest::fails();
  std::vector<Value> held = firstSchemes();
  if (1 != held.size() || firstSigns() || keyedConfig(sdktest::atHome(getp(makeConfig(), "options")))) {
    std::cout << "renamed: skipped, the first set of this SDK places no one credential a client could rename\n";
    return;
  }
  if (resolvedConfig()) return;
  const std::string renamed = "X-App-Id";
  const std::string where = sdktest::sentAt(held[0]).first;
  const Value moved = sdktest::schemeAt(where, renamed);
  std::vector<Value> without = {vmap({{"auth", off()}})};
  if (firstNamed("credential").empty()) without.push_back(vmap());
  int sent = 0, replaced = 0;
  for (const Value& scheme : {held[0], moved}) {
    for (const auto& way : sdktest::ways(scheme, "RENAMED01")) {
      auto answer = [&](const Value& given) {
        Value opts = Struct::clone(given);
        sdktest::placeAt(opts, "auth.name", Value(renamed));
        sdktest::placeAt(opts, way.first, way.second);
        return answer401(opts, scheme);
      };
      for (const Value& given : without) {
        Sent got = answer(given);
        std::string label = "renamed: " + shownWay(way) + ": " + got.wire.shown();
        ASSERT_EQ(textOf(carried(got.wire, scheme)), std::string("RENAMED01"), label);
        ASSERT_TRUE(registered(got, "RENAMED01"), label + ": went out unregistered");
        sent++;
      }
      KeylessRequest wire = answer(firstKeys("KEYED01")).wire;
      ASSERT_TRUE(carriesOne(wire, moved, "RENAMED01"), "renamed: " + shownWay(way) + ": " + wire.shown());
      replaced++;
    }
  }
  if (fails == sdktest::fails()) {
    std::cout << "renamed: the caller's " << where << " went out " << sent << " time(s) and gave way " << replaced
              << " time(s)\n";
  }
}

// A client's header replaces the default of the same name, so one goes out.
static void a_clients_header_replaces_a_default_whatever_its_case() {
  Value defaults = getp(sdktest::atHome(getp(makeConfig(), "options")), "headers");
  if (!defaults.is_map()) return;
  for (const auto& kv : *defaults.as_map()) {
    for (const std::string& own : sdktest::spellings(kv.first)) {
      KeylessRequest wire = sentWith(vmap({{"auth", off()}, {"headers", vmap({{own, Value("CLIENT01")}})}})).wire;
      ASSERT_TRUE(Values{"CLIENT01"} == wire.valuesOf(own), own + ": " + wire.shown());
    }
  }
}

// What a call passes under a name, itself or as its operation's argument, goes
// out in place of the client's and of the credential, and the call is not
// changed. A query argument gives way to the credential, and is then no secret.
static void what_a_call_passes_replaces_the_clients_whatever_a_headers_case() {
  int fails = sdktest::fails();
  std::vector<std::pair<Value, bool>> cases = {{sdktest::schemeAt("header", "x-probe-a"), false}};
  std::vector<Value> all = sdktest::sets();
  std::vector<Value> placers = all.empty() ? std::vector<Value>{} : sdktest::placers(all[0]);
  if (!placers.empty()) cases.push_back({placers[0], false});
  if (!placers.empty() && 1 == firstSchemes().size()) cases.push_back({placers[0], true});
  int sent = 0;
  for (size_t i = 0; i < cases.size(); i++) {
    const Value& scheme = cases[i].first;
    const auto at = sdktest::sentAt(scheme);
    std::vector<sdktest::Way> clients = sdktest::ways(scheme, "CLIENT01");
    std::vector<sdktest::Way> calls = sdktest::ways(scheme, "CALL01");
    std::reverse(calls.begin(), calls.end());
    if ("query" == at.first) {
      calls = {{"query", vmap({{at.second, Value("CALL01")}})}, {"path", Value("/probe?" + at.second + "=CALL01")}};
    }
    for (size_t j = 0; j < calls.size(); j++) {
      Value options = cases[i].second ? firstKeys("KEYED01") : vmap({{"auth", off()}});
      const sdktest::Way& way = clients[j % clients.size()];
      sdktest::placeAt(options, way.first, way.second);
      std::string passed = shownWay(calls[j]);
      Sent got = sentWith(options, calls[j]);
      ASSERT_EQ(textOf(carried(got.wire, scheme)), std::string("CALL01"), passed + ": " + got.wire.shown());
      ASSERT_EQ(shownWay(calls[j]), passed, "the call was changed");
      ASSERT_TRUE(0 == i || registered(got, "CALL01"), passed + " went out unregistered");
      Sent argued = answer401(options, scheme, vmap({{at.second, Value("CALL01")}}));
      const bool yields = "query" == at.first && cases[i].second;
      ASSERT_EQ(textOf(carried(argued.wire, scheme)), std::string(yields ? "KEYED01" : "CALL01"),
                "an argument: " + argued.wire.shown());
      ASSERT_TRUE(!yields || !registered(argued, "CALL01"), "what gave way was registered");
      // Through a binary handle, what the entity's match holds is the call's own.
      CtxSpec filed;
      filed.match = vmap({{at.second, Value("HELD01")}});
      filed.ctrlMap = vmap({{"transfer", vmap({{"slot", Value("")}, {"direction", Value("write")}})}});
      const KeylessRequest wire = refusedCall(options, scheme, filed).wire;
      ASSERT_EQ(textOf(carried(wire, scheme)), std::string(yields ? "KEYED01" : "HELD01"),
                "a handle's argument: " + wire.shown());
      sent += yields ? 1 : 2;
    }
  }
  if (fails == sdktest::fails()) std::cout << "call: what a call passed went out " << sent << " time(s)\n";
}

// In a set of several, what the caller sets stands in for the one scheme it names
// and goes out beside the credentials of the others. Under the first set's
// name it gives way to another set, and goes out where that one sends nothing.
static void what_a_caller_sets_beside_a_set() {
  int fails = sdktest::fails();
  const std::string caller = "CALLER01";
  std::vector<Value> all = sdktest::sets();
  std::vector<Value> first = all.empty() ? std::vector<Value>{} : sdktest::placers(all[0]);
  if (!all.empty() && resolvedConfig()) return;
  auto send = [](const Value& set, const Value& scheme, const sdktest::Way& way, const Value& keys) {
    Value given = Struct::clone(keys);
    sdktest::placeAt(given, way.first, way.second);
    return answer401(naming(given, nameOf(set)), scheme);
  };
  int beside = 0, dropped = 0, kept = 0;
  for (const Value& set : all) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (held.empty() || !idsOf(set, "credential").empty() ||
        !std::all_of(held.begin(), held.end(), [](const Value& s) { return sdktest::kinded(s, sdktest::PLACING); })) {
      continue;
    }
    for (size_t i = 0; 1 < held.size() && i < held.size(); i++) {
      if (sdktest::placeShared(held, i, 0)) continue;
      Value keys = vmap();
      for (size_t j = 0; j < held.size(); j++) {
        if (j != i) sdktest::withCredential(keys, "SETKEY01", "SETKEY01", held[j]);
      }
      for (const auto& way : sdktest::ways(held[i], caller)) {
        Sent got = send(set, held[i], way, keys);
        std::string label = nameOf(set) + ": " + shownWay(way) + ": " + got.wire.shown();
        ASSERT_EQ(textOf(carried(got.wire, held[i])), caller, label);
        for (size_t j = 0; j < held.size(); j++) {
          if (j != i) ASSERT_TRUE(carriesOne(got.wire, held[j]), nameOf(held[j]) + " beside " + label);
        }
        ASSERT_EQ(got.said, std::string("request: 401: Unauthorized"), label);
        beside++;
      }
    }

    if (sdktest::sharesName(first, held)) continue;
    for (const Value& scheme : first) {
      for (const auto& way : sdktest::ways(scheme, caller)) {
        KeylessRequest gave = send(set, scheme, way, keysOf(set)).wire;
        ASSERT_TRUE(carried(gave, scheme).is_undef(), nameOf(set) + ": beside the set: " + gave.shown());
        dropped++;
        KeylessRequest wire = send(set, scheme, way, vmap()).wire;
        ASSERT_EQ(textOf(carried(wire, scheme)), caller, nameOf(set) + ": " + wire.shown());
        kept++;
      }
    }
  }
  if (0 == beside + dropped) {
    std::cout << "sets: skipped, no set of this SDK leaves a name for the caller to set\n";
    return;
  }
  if (fails == sdktest::fails()) {
    std::cout << "sets: the caller's credential went out beside " << beside << " credential(s), gave way to " << dropped
              << " other set(s), and went out for " << kept << " that sent none\n";
  }
}

// A set whose scheme needs a feature that is off, the signer or the secrets
// feature that refreshes a token the caller does not hold, constructs where the
// project does not require its credential, and an unauthorized answer names it.
// What the caller sets under the scheme's name goes out in its place.
static void a_401_names_the_feature_a_set_needs_that_is_off() {
  int fails = sdktest::fails();
  std::vector<Value> needing;
  for (const Value& set : sdktest::sets()) {
    std::vector<Value> held = sdktest::setSchemes(set);
    if (!nameOf(set).empty() &&
        std::any_of(held.begin(), held.end(), [](const Value& s) { return getp(s, "feature").is_string(); })) {
      needing.push_back(set);
    }
  }
  if (needing.empty()) {
    std::cout << "features: skipped, no set of this SDK needs a feature\n";
    return;
  }
  int named = 0, refused = 0, stood = 0;
  for (const Value& set : needing) {
    bool signs = signing(set);
    Value options = vmap();
    if (signs) {
      for (const std::string& id : sdktest::setIds(set)) sdktest::placeAt(options, id, Value("v1"));
    }
    std::vector<std::string> needed;
    for (const Value& scheme : sdktest::setSchemes(set)) {
      Value feature = getp(scheme, "feature");
      if (!feature.is_string()) continue;
      needed.push_back(feature.as_string());
      if (fh::fhHasFeature(feature.as_string())) {
        sdktest::placeAt(options, "feature." + feature.as_string() + ".active", Value(false));
      }
    }
    options = naming(options, nameOf(set));
    if (!idsOf(set, "credential").empty()) {
      refusedBy(options, signs ? "hmac_inactive" : "auth_required", {});
      refused++;
      continue;
    }
    std::string said = answer401(options).said;
    for (const std::string& feature : needed) {
      ASSERT_TRUE(std::string::npos != said.find("the " + feature + " feature is not active"), said);
    }
    named++;
    std::vector<Value> held = sdktest::setSchemes(set);
    if (1 != held.size()) continue;
    std::string header = textOf(getp(getp(held[0], "hmac"), "header"));
    if (signs && header.empty()) continue;
    const Value scheme = signs ? sdktest::schemeAt("header", header) : held[0];
    for (const auto& way : sdktest::ways(scheme, "CALLER01")) {
      Value given = Struct::clone(options);
      sdktest::placeAt(given, way.first, way.second);
      Sent got = answer401(given, scheme);
      std::string label = nameOf(set) + ": " + shownWay(way) + ": " + got.wire.shown();
      ASSERT_EQ(got.said, std::string("request: 401: Unauthorized"), label);
      ASSERT_EQ(textOf(carried(got.wire, scheme)), std::string("CALLER01"), label);
      stood++;
    }
  }
  if (fails == sdktest::fails()) {
    std::cout << "features: " << named << " set(s) constructed with a feature off and a 401 named it, " << refused
              << " refused, the caller's credential sent for one on " << stood << " request(s)\n";
  }
}

int main() {
  T_RUN(credential_refusals);
  T_RUN(exemptions);
  T_RUN(station_exemption);
  T_RUN(refuses_an_invalid_option);
  T_RUN(server_names);
  T_RUN(server_variables);
  T_RUN(feature_refusals);
  T_RUN(test_switch);
  T_RUN(list_replaces);
  T_RUN(map_refusals);
  T_RUN(binding);
  T_RUN(keyless);
  T_RUN(keyless_401);
  T_RUN(option_refusals);
  T_RUN(a_required_option);
  T_RUN(model_settings);
  T_RUN(earlier_forms);
  T_RUN(deepest_key);
  T_RUN(a_write_into_the_options_changes_no_request);
  T_RUN(headers_in_a_call_s_control_reach_that_call_alone);
  T_RUN(auth_scheme_names_a_set);
  T_RUN(with_no_set_named_the_first_whose_every_option_has_a_value);
  T_RUN(refuses_a_client_that_can_send_no_set_naming_each);
  T_RUN(a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix);
  T_RUN(a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it);
  T_RUN(what_a_caller_sets_under_a_renamed_credential);
  T_RUN(a_clients_header_replaces_a_default_whatever_its_case);
  T_RUN(what_a_call_passes_replaces_the_clients_whatever_a_headers_case);
  T_RUN(what_a_caller_sets_beside_a_set);
  T_RUN(a_401_names_the_feature_a_set_needs_that_is_off);
  return sdktest::summary("construction_test");
}
