// ProjectName SDK - makeOptions over a config that declares a credential, its
// servers and its features: a client without the credential is refused unless
// exempt, a server is chosen by name, and only a generated feature can be
// switched on. A built client's options are fixed, and a call's own headers
// reach that call alone.

#include <algorithm>
#include <cctype>
#include <memory>
#include <type_traits>

#include "harness.hpp"

using namespace sdk;

static Value constructConfig() {
  return vmap({
    {"main", vmap({{"name", Value("Probe")}})},
    {"feature", vmap({{"secrets", vmap()}, {"test", vmap()}})},
    {"options", sdktest::atPath(vmap({
      {"base", Value("https://{region}.api.example.test")},
      {"server", vmap({{"region", Value("eu")}})}}))},
    {"servers", vlist({
      vmap({{"name", Value("production")}, {"url", Value("https://{region}.api.example.test")},
            {"variables", vmap({{"region", Value("eu")}})}}),
      vmap({{"name", Value("sandbox")}, {"url", Value("https://sandbox.example.test")}})})},
    {"credential", vlist({Value(sdktest::pathOf("apikey")), Value(sdktest::pathOf("secret"))})}});
}

// The options as given, wherever the model sets them.
static Value constructRaw(const Value& options) {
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

static Value construct(const Value& options) { return constructRaw(sdktest::atPath(options)); }

static SdkErrorPtr refusal(const Value& options, bool raw = false) {
  try {
    if (raw) {
      constructRaw(options);
    } else {
      construct(options);
    }
  } catch (const SdkErrorPtr& e) {
    return e;
  }
  return nullptr;
}

static void refusedWith(const Value& options, const std::string& code, const std::string& word,
                        bool raw = false) {
  SdkErrorPtr err = refusal(options, raw);
  ASSERT_TRUE((bool)err, "expected a " + code + " error");
  if (err) {
    ASSERT_EQ(err->code, code, err->msg);
    ASSERT_TRUE(word.empty() || std::string::npos != err->msg.find(word), word + ": " + err->msg);
  }
}

// How make-options spells a map that sets one option, as a caller passes it.
static std::string passedAt(const std::string& path, const std::string& value) {
  std::vector<std::string> keys = sdktest::pathKeys(path);
  std::string inner = value;
  for (size_t i = keys.size() - 1; 0 < i; i--) inner = "vmap({{\"" + keys[i] + "\", " + inner + "}})";
  return "{\"" + keys[0] + "\", " + inner + "}";
}

static void refuses_a_client_with_no_credential() {
  using sdktest::pathOf;
  refusedWith(vmap(), "auth_required", pathOf("apikey") + " and " + pathOf("secret") + " options");
  refusedWith(vmap(), "auth_required", passedAt(pathOf("auth"), "Value(nullptr)"));
  refusedWith(vmap({{"apikey", Value("k1")}}), "auth_required", "the " + pathOf("secret") + " option");
  refusedWith(vmap({{"apikey", Value("k1")}, {"secret", Value("")}}), "auth_required",
              "the " + pathOf("secret") + " option");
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

// An invalid option is refused with the struct port's own validation message.
static void refuses_an_invalid_option() {
  SdkErrorPtr err = refusal(sdktest::atPath(vmap({{"auth", Value(nullptr)}, {"headers", Value("none")}})), true);
  ASSERT_TRUE((bool)err, "an invalid option is refused");
  if (err) {
    std::string says = "Expected field " + sdktest::pathOf("headers") + " to be map, but found string";
    ASSERT_EQ(err->code, std::string("options_invalid"), err->msg);
    ASSERT_TRUE(0 == err->msg.rfind(says, 0), "the struct port's message: " + err->msg);
  }
}

static void names_a_server() {
  auto base = [](Value options) {
    map_put(options, "auth", Value(nullptr));
    return getp(sdktest::atHome(construct(options)), "base");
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

static void refuses_an_unknown_feature() {
  Value on = vmap({{"active", Value(true)}});
  refusedWith(vmap({{"auth", Value(nullptr)}, {"feature", vmap({{"nosuch", on}})}}),
              "feature_unknown", "'nosuch'");
  refusedWith(vmap({{"auth", Value(nullptr)}, {"feature", vmap({{"nosuch", on}})}}),
              "feature_unknown", "the SDK generates secrets, test");
  refusedWith(vmap({{"auth", Value(nullptr)},
                    {"feature", vlist({vmap({{"name", Value("nosuch")}, {"active", Value(true)}})})}}),
              "feature_unknown", "'nosuch'");
  refusedWith(vmap({{"feature", vmap({{"nosuch", on}, {"secrets", on}})}}),
              "feature_unknown", "'nosuch'");
  ASSERT_FALSE((bool)refusal(vmap({{"auth", Value(nullptr)},
                                   {"feature", vmap({{"nosuch", vmap({{"active", Value(false)}})}})}})),
               "an unknown inactive feature constructs");
  ASSERT_FALSE((bool)refusal(vmap({{"auth", Value(nullptr)}, {"feature", vmap({{"nosuch", vmap()}})}})),
               "an unknown feature with no active flag constructs");
}

// A path inside another option's earlier or retired path is refused as that one.
static bool covered(const std::string& path) {
  for (const OptionEntry* e : util::optionEntries()) {
    for (const std::string& was : e->was) {
      if (0 == path.rfind(was + ".", 0)) return true;
    }
    if (!is_nullish(e->retired) && 0 == path.rfind(e->path + ".", 0)) return true;
  }
  return false;
}

// Where the model moves an option, its earlier path is refused, naming where
// it is set now; a retired option is refused; the first required one, unset,
// is refused outside test mode.
static void refuses_an_option_where_it_was() {
  int fails = sdktest::fails();
  int moved = 0, retired = 0, required = 0;
  auto off = [] { return sdktest::atPath(vmap({{"auth", Value(nullptr)}})); };
  const Value given = Value("probe-was-q9");
  for (const OptionEntry* entry : util::optionEntries()) {
    for (const std::string& was : entry->was) {
      if (covered(was)) continue;
      Value opts = off();
      sdktest::putAt(opts, sdktest::pathKeys(was), given);
      refusedWith(opts, "option_moved",
                  "the " + was + " option has moved: set " + entry->path + " instead", true);
      moved++;
    }
    if (!is_nullish(entry->retired) && !covered(entry->path)) {
      Value opts = off();
      sdktest::putAt(opts, sdktest::pathKeys(entry->path), given);
      std::string reason = as_str(entry->retired);
      refusedWith(opts, "option_retired",
                  "the " + entry->path + " option is retired" + (reason.empty() ? "" : ": " + reason),
                  true);
      retired++;
    }
    if (entry->required && 0 == required) {
      refusedWith(off(), "option_required", "the " + entry->path + " option is required", true);
      bool built = true;
      try {
        ProjectNameSDK::testSDK(Value::undef(), Value::undef());
      } catch (const SdkErrorPtr&) {
        built = false;
      }
      ASSERT_TRUE(built, "a required option unset refuses no test client");
      required++;
    }
  }
  if (fails == sdktest::fails()) {
    std::cout << "refusals: " << moved << " moved, " << retired << " retired, " << required
              << " required\n";
  }
}

// A base of its own, so the client takes the first scheme, not a server's.
static const char* KEYLESS_BASE = "https://keyless.example.test";

struct KeylessRequest {
  std::string url;
  std::vector<std::pair<std::string, std::string>> headers;
};

static std::string lower(std::string text) {
  std::transform(text.begin(), text.end(), text.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return text;
}

static std::string textOf(const Value& v) { return v.is_string() ? v.as_string() : std::string(); }

// A value that begins with the word basic or bearer, in any case.
static bool prefixed(const std::string& value) {
  for (const std::string word : {"basic", "bearer"}) {
    std::string head = lower(value.substr(0, word.size()));
    char next = value.size() > word.size() ? value[word.size()] : '\0';
    if (head == word && !(std::isalnum(static_cast<unsigned char>(next)) || '_' == next)) return true;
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

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
static void keyless() {
  int fails = sdktest::fails();
  Value config = makeConfig();
  Value options = sdktest::atHome(getp(config, "options"));
  Value schemes = getp(config, "schemes");
  Value scheme = schemes.is_list() && !schemes.as_list()->empty() ? (*schemes.as_list())[0] : Value::undef();
  Value credential = getp(scheme, "credential").is_list() ? getp(scheme, "credential") : getp(config, "credential");
  Value auth = getp(scheme, "auth").is_map() ? getp(scheme, "auth") : getp(options, "auth");
  if ("hmac" == textOf(getp(scheme, "kind"))) {
    std::cout << "keyless: skipped, the first scheme signs, which the hmac feature does\n";
    return;
  }
  if (!textOf(getp(options, "apikey")).empty() || !textOf(getp(options, "secret")).empty()) {
    std::cout << "keyless: skipped, this SDK's config sets a credential\n";
    return;
  }

  auto sent = std::make_shared<std::vector<KeylessRequest>>();
  vs::Injector fetch = [sent](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    KeylessRequest request{textOf(vs::getelem(args, Value(int64_t(0)))), {}};
    Value headers = getp(vs::getelem(args, Value(int64_t(1))), "headers");
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) request.headers.push_back({lower(kv.first), textOf(kv.second)});
    }
    sent->push_back(request);
    return fh::fhResponse(200, vmap(), vmap({{"content-type", Value("application/json")}}));
  };
  Value opts = sdktest::atPath(vmap({{"base", Value(KEYLESS_BASE)},
                                     {"system", vmap({{"fetch", Value(fetch)}})}}));

  std::vector<std::string> names;
  if (credential.is_list()) {
    for (const Value& name : *credential.as_list()) names.push_back(textOf(name));
  }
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
      ASSERT_TRUE(std::string::npos != err->msg.find(passedAt(sdktest::pathOf("auth"), "Value(nullptr)")),
                  err->msg);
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
  std::string name = textOf(getp(auth, "name"));
  std::string where = textOf(getp(auth, "in"));
  if (where.empty()) where = "header";
  for (const auto& header : request.headers) {
    bool credential_header = "authorization" == header.first || "cookie" == header.first ||
                             ("header" == where && !name.empty() && lower(name) == header.first);
    ASSERT_FALSE(credential_header, "keyless: the header " + header.first + " was sent");
    ASSERT_FALSE(prefixed(header.second), "keyless: the header " + header.first + " carries a credential");
  }
  if ("query" == where && !name.empty()) {
    ASSERT_FALSE(queryHas(request.url, name), "keyless: the credential parameter was sent: " + request.url);
  }
  if (fails == sdktest::fails()) std::cout << "keyless: sent 1 request, no credential\n";
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
static void keyless_401() {
  int fails = sdktest::fails();
  Value config = makeConfig();
  Value options = sdktest::atHome(getp(config, "options"));
  Value schemes = getp(config, "schemes");
  Value scheme = schemes.is_list() && !schemes.as_list()->empty() ? (*schemes.as_list())[0] : Value::undef();
  auto listed = [&](const std::string& key) {
    Value list = getp(scheme, key).is_list() ? getp(scheme, key) : getp(config, key);
    std::vector<std::string> out;
    if (list.is_list()) {
      for (const Value& name : *list.as_list()) out.push_back(textOf(name));
    }
    return out;
  };
  std::vector<std::string> credential = listed("credential");
  std::vector<std::string> needs = listed("needs");
  if ("hmac" == textOf(getp(scheme, "kind"))) {
    std::cout << "keyless: skipped, the first scheme signs, which the hmac feature does\n";
    return;
  }
  if (!textOf(getp(options, "apikey")).empty() || !textOf(getp(options, "secret")).empty()) {
    std::cout << "keyless: skipped, this SDK's config sets a credential\n";
    return;
  }

  // What the transport was given last, by lower-cased name.
  auto given = std::make_shared<std::vector<std::pair<std::string, std::string>>>();
  vs::Injector fetch = [given](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    given->clear();
    Value headers = getp(vs::getelem(args, Value(int64_t(1))), "headers");
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) given->push_back({lower(kv.first), textOf(kv.second)});
    }
    Value response = fh::fhResponse(401, vmap(), vmap({{"content-type", Value("application/json")}}));
    map_put(response, "statusText", Value("Unauthorized"));
    return response;
  };
  Value point = vmap({{"parts", vlist()}, {"args", vmap({{"params", vlist()}})}, {"params", vlist()},
                      {"alias", vmap()}, {"transform", vmap()}});

  auto answer = [&](const Value& extra) -> std::string {
    Value opts = vmap({{"base", Value(KEYLESS_BASE)}, {"system", vmap({{"fetch", Value(fetch)}})}});
    for (const auto& kv : *extra.as_map()) map_put(opts, kv.first, kv.second);
    auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(opts));
    UtilityPtr utility = client->getUtility();
    CtxSpec cs;
    cs.setOpname("list");
    cs.point = point;
    CtxPtr ctx = utility->makeContext(cs, client->getRootCtx());
    utility->makeSpec(ctx);
    utility->makeRequest(ctx);
    utility->makeResponse(ctx);
    ASSERT_TRUE(ctx->result && ctx->result->err, "keyless: a 401 is an error");
    if (!ctx->result || !ctx->result->err) return "";
    ASSERT_EQ(ctx->result->err->code, std::string("request_status"), ctx->result->err->getMessage());
    ASSERT_EQ(ctx->result->status, 401, "keyless: the status is 401");
    return ctx->result->err->getMessage();
  };

  const std::string bare = "request: 401: Unauthorized";
  std::string named;
  for (const auto& name : needs) named += (named.empty() ? "" : " and ") + name;
  auto unset = [](const std::vector<std::string>& names) {
    std::string joined;
    for (const auto& name : names) joined += (joined.empty() ? "" : " and ") + name;
    return ": the " + joined + (1 < names.size() ? " options are" : " option is") + " not set";
  };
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
    ASSERT_EQ(answer(vmap({{"auth", Value(nullptr)}})),
      bare + ": auth is switched off for this client", "keyless: the error with auth off");
    if (fails != sdktest::fails()) return;
    std::cout << "keyless: 401 with auth off says so\n";
  }
  Value keyedOpts = vmap();
  for (const auto& name : needs.empty() ? std::vector<std::string>{"apikey"} : needs) {
    vs::setpath_v(keyedOpts, Value(sdktest::homeOf(name)), Value("k1"));
  }
  std::string keyed = answer(keyedOpts);
  ASSERT_EQ(keyed, bare, "keyless: the error with a credential");
  if (fails == sdktest::fails()) std::cout << "keyless: 401 with a credential reads " << keyed << "\n";
  if (!credential.empty() || fails != sdktest::fails()) return;

  // The caller's own header under the scheme's name, its first letter upper
  // case: where it went out, the refusal names no option.
  Value auth = getp(scheme, "auth").is_map() ? getp(scheme, "auth") : getp(options, "auth");
  // The config omits the name where it is the default.
  std::string name = lower(textOf(getp(auth, "name")));
  if (name.empty() && !needs.empty()) name = "authorization";
  std::string where = textOf(getp(auth, "in"));
  if (!(where.empty() || "header" == where) || name.empty()) {
    std::cout << "keyless: 401 with the caller's own header: none, the scheme places no header\n";
    return;
  }
  std::string own = name;
  own[0] = static_cast<char>(std::toupper(static_cast<unsigned char>(own[0])));
  int sent = 0, read = 0, removed = 0;
  for (bool off : {false, true}) {
    Value extra = vmap({{"headers", vmap({{own, Value("OWN01")}})}});
    if (off) map_put(extra, "auth", Value(nullptr));
    std::string said = answer(extra);
    bool went = false;
    for (const auto& header : *given) {
      if (name == header.first && "OWN01" == header.second) went = true;
    }
    if (went) {
      sent++;
      ASSERT_EQ(said, bare, own + " went out, yet the refusal reads: " + said);
      if (bare == said) read++;
    } else {
      removed++;
      ASSERT_TRUE(needs.empty() || 0 == said.rfind(bare + ": ", 0), said);
    }
  }
  if (fails != sdktest::fails()) return;
  std::cout << "keyless: 401 with the caller's own header: sent " << sent << ", bare " << read
            << (0 < removed ? ", removed " + std::to_string(removed) : std::string()) << "\n";
}

template <typename T, typename = void>
struct AssignableOptions : std::false_type {};
template <typename T>
struct AssignableOptions<T, std::void_t<decltype(&T::options)>>
    : std::is_member_object_pointer<decltype(&T::options)> {};

static_assert(!AssignableOptions<ProjectNameSDK>::value && !AssignableOptions<Context>::value,
              "the options of a client and of its contexts take no assignment");

// The client reads its options once, from a map of its own: options(),
// optionsMap() and a context's options() each hand out a copy, so a write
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
  auto client = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({
    {"base", Value(KEYLESS_BASE)}, {"auth", Value(nullptr)},
    {"headers", vmap({{"x-probe-a", Value("1")}})},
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
  map_put(util::optionWalk(client->optionsMap(), sdktest::pathOf("headers")), "x-probe-c", Value("3"));
  call();

  ASSERT_EQ((int)sent->size(), 4, "one request a call");
  for (const auto& line : *sent) ASSERT_EQ(line, std::string("base x-probe-a"), "a write reached a request");
  ASSERT_FALSE(map_contains(util::optionWalk(client->getRootCtx()->options(), sdktest::pathOf("headers")),
                            "x-probe-b"), "the root context's options hold the caller's headers");
  Value held = util::optionWalk(client->optionsMap(), sdktest::pathOf("headers"));
  ASSERT_TRUE(held.is_map() && map_contains(held, "x-probe-a") && !map_contains(held, "x-probe-b") &&
              !map_contains(held, "x-probe-c"), "the options hold the caller's headers: " + sdktest::vstr(held));
  ASSERT_EQ_VAL(util::optionWalk(client->optionsMap(), sdktest::pathOf("base")), Value(KEYLESS_BASE),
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
    {"base", Value(KEYLESS_BASE)}, {"auth", Value(nullptr)},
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
  const OptionEntry* key = util::OPTION("apikey");
  if (!auth.is_map() || "hmac" == textOf(getp(scheme, "kind")) || !(where.empty() || "header" == where) ||
      nullptr == key || !key->active) {
    std::cout << "construction: no scheme sends a credential header, so a call's own goes unpinned\n";
    return;
  }
  Value keyed = sdktest::atPath(vmap({
    {"base", Value(KEYLESS_BASE)}, {"apikey", Value("client-key-q7")},
    {"auth", vmap({{"name", Value("x-probe-key")}})},
    {"feature", vmap({{"secrets", vmap({{"active", Value(false)}})}})},
    {"system", vmap({{"fetch", Value(fetch)}})}}));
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

int main() {
  T_RUN(refuses_a_client_with_no_credential);
  T_RUN(exemptions);
  T_RUN(refuses_an_invalid_option);
  T_RUN(names_a_server);
  T_RUN(refuses_an_unknown_feature);
  T_RUN(refuses_an_option_where_it_was);
  T_RUN(keyless);
  T_RUN(keyless_401);
  T_RUN(a_write_into_the_options_changes_no_request);
  T_RUN(headers_in_a_call_s_control_reach_that_call_alone);
  return sdktest::summary("construction_test");
}
