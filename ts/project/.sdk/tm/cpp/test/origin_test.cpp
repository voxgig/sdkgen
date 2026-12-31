// The API's origins are the client's base, the servers a point declares, for
// that point, the origins a link declares, for that link, and, without a base,
// the URL a direct() call was given. A request to any other origin is built
// bare and sent bare.

#include <algorithm>
#include <cstdio>
#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "origin.hpp"

using namespace sdk;
using namespace sdk::fh;

static const std::string BASE = "https://api.example.test";
static const std::string LANDED = DECLARED + "/landed";

static void skipped(const std::string& why) { std::printf("SKIP origin: %s\n", why.c_str()); }

static bool lacking(std::initializer_list<std::string> names) {
  for (const auto& name : names) {
    if (fhHasFeature(name)) continue;
    skipped("this SDK was generated without the " + name + " feature");
    return true;
  }
  return false;
}

static bool within(const std::string& text, const std::string& part) {
  return std::string::npos != text.find(part);
}

static int sized(const std::vector<Arrival>& list) { return static_cast<int>(list.size()); }

// The one arrival of a list; an empty one where it holds none, or more.
static Arrival only(const std::string& label, const std::vector<Arrival>& list) {
  ASSERT_EQ(sized(list), 1, label);
  return 1 == list.size() ? list[0] : Arrival();
}

static std::string joined(const std::vector<std::string>& items) {
  std::string out;
  for (const auto& item : items) out += (out.empty() ? "" : "\n") + item;
  return out;
}

static std::string joined(const std::vector<Arrival>& list,
                          const std::function<std::string(const Arrival&)>& read) {
  std::vector<std::string> out;
  for (const auto& one : list) out.push_back(read(one));
  return joined(out);
}

static Value sentAs(const std::string& method, const Value& headers) {
  const Value given = vmap({{"method", Value(method)}, {"headers", headers}});
  if ("PUT" == method) map_put(given, "body", Value("BYTES"));
  return given;
}

static Value statedHeaders() {
  return textMap({{"content-type", "application/octet-stream"}, {"range", "bytes=0-9"}});
}

static void refused(const std::string& label, const Answer& answer, const std::string& word,
                    const std::vector<std::string>& values = {}) {
  ASSERT_NOTNULL(answer.err, label + ": not refused");
  if (!answer.err) return;
  const std::string words = label + ": " + answer.err->msg;
  ASSERT_EQ(answer.err->code, "binary_link_refused", words);
  ASSERT_TRUE(within(answer.err->msg, word), words);
  for (const auto& value : values) ASSERT_FALSE(within(answer.err->msg, value), words);
}

// --- a point carries the servers it declares -----------------------------------

static void a_point_carries_the_servers_it_declares() {
  const Value list = listOf({
    serverAt("https://upload.example.test/api/2.0"),
    vmap({{"url", Value("https://eu.upload.example.test")}, {"variables", textMap({{"region", "eu"}})}}),
  });
  ASSERT_EQ_VAL(Point(vmap({{"servers", list}})).servers, list, "the servers it declares");
  ASSERT_TRUE(Point(vmap()).servers.is_undef(), "none where it declares none");
}

static void a_point_carries_the_links_its_answer_hands_out() {
  const Value list = listOf({textMap({{"url", "url"}, {"slot", "audio"}, {"dir", "read"}})});
  ASSERT_EQ_VAL(Point(vmap({{"links", list}})).links, list, "the links its answer hands out");
  ASSERT_TRUE(Point(vmap()).links.is_undef(), "none where it hands out none");
}

// --- the origins of the API ----------------------------------------------------

// A client of these options, each where this SDK sets it.
static std::shared_ptr<ProjectNameSDK> made(const Value& options) {
  return std::make_shared<ProjectNameSDK>(sdktest::filled(options));
}

// A call of a client on a point, beside the client that must outlive it.
struct Call {
  std::shared_ptr<ProjectNameSDK> client;
  CtxPtr ctx;

  explicit Call(const std::shared_ptr<ProjectNameSDK>& of, const Value& point = Value()) : client(of) {
    CtxSpec cs;
    cs.point = point;
    ctx = client->getUtility()->makeContext(cs, client->getRootCtx());
  }
};

static Call reaching(const std::string& base, const Value& variable = vmap(), const Value& point = Value()) {
  return Call(made(sdktest::asGiven(vmap({
    {"base", Value(base)}, {"server", vmap({{"variable", variable}})}, {"auth", authOff()},
  }))), point);
}

static void owned(bool expected, const Call& call, const std::string& url, const Value& link = Value()) {
  ASSERT_EQ(util::apiOrigin(call.ctx, url, link), expected, url);
}

static void the_clients_base_is_the_apis() {
  const Call call = reaching(BASE + "/v1");
  for (const char* url : {
         "https://api.example.test/v2/x",
         "https://API.example.test",
         "https://api.example.test:443/x",
         "HTTPS://api.example.test/v1/a?b=c#d",
         "https://user:pw@api.example.test/x",
       }) {
    owned(true, call, url);
  }
  for (const char* url : {
         "http://api.example.test/v1/x",
         "https://api.example.test:8443/v1/x",
         "https://upload.example.test/v1/x",
         "https://example.test/v1",
         "https://api.example.test.evil.test/v1",
         "https://user:pw@api.example.test.evil.test/",
         "//api.example.test/x",
         "/v1/x",
         "v1/x",
         "",
         "not a url",
         "file:///etc/passwd",
       }) {
    owned(false, call, url);
  }
}

// A caller's fetch reads the URL with a parser of its own, so a text that two
// parsers could read as two hosts names no origin.
static void a_url_that_a_fetch_could_read_another_way_names_no_origin() {
  const std::vector<std::pair<std::string, std::string>> named = {
    {"https://a.example.test:443/x", "https://a.example.test"},
    {"http://a.example.test:80", "http://a.example.test"},
    {"https://a.example.test:/x", "https://a.example.test"},
    {"http://[::1]:8080/x", "http://[::1]:8080"},
    {"https://b.example.test\\@a.example.test/", ""},
    {"https://a.example.test\t/x", ""},
    {"https://%61.example.test/", ""},
    {"https://a.example.test:99999/", ""},
    {"https://a.example.test:x/", ""},
    {"http://[::1", ""},
    {"https://", ""},
  };
  for (const auto& one : named) ASSERT_EQ(util::originOf(one.first), one.second, one.first);
}

static void a_declared_server_is_the_apis_for_its_point_alone() {
  const Value servers = serversOf({
    serverAt("https://upload.example.test/api/2.0"), serverAt("https://{region}.example.test"),
  });
  const Call call = reaching(BASE, vmap(), servers);
  const std::string upload = "https://upload.example.test/x";
  owned(true, call, upload);
  owned(false, call, "http://upload.example.test/x");
  owned(false, call, "https://{region}.example.test/x");
  for (const Value& point : {vmap(), Value()}) owned(false, reaching(BASE, vmap(), point), upload);
}

static void a_links_own_is_the_apis_for_that_link_alone() {
  const Call call = reaching(BASE, vmap(), vmap());
  const Value link = vmap({{"origins", listOf({Value("https://files.example.test")})}});
  const std::string file = "https://files.example.test/f";
  ASSERT_EQ(joined(util::linkOrigins(link)), "https://files.example.test", "what the link declares");
  owned(true, call, file, link);
  owned(false, call, file);
  owned(false, call, file, vmap({{"origins", vlist()}}));
  owned(false, call, "https://files.example.test:444/f", link);
}

static void a_client_without_a_base_has_none() {
  const Call call = reaching("", vmap(), serversOf({serverAt("/relative")}));
  for (const auto& url : {BASE + "/x", std::string("/relative"), std::string()}) owned(false, call, url);
}

static void a_direct_calls_url_is_the_apis_without_a_base() {
  for (const auto& base : {std::string(), BASE}) {
    const Call call = reaching(base);
    call.ctx->out.extra["direct"] =
      vmap({{"path", Value("https://files.example.test/direct")}, {"query", vmap()}});
    owned(base.empty(), call, "https://files.example.test/elsewhere");
    owned(!base.empty(), call, BASE + "/elsewhere");
  }
}

// --- a declared server as the client reaches it --------------------------------

static void reached(const Call& call, const Value& server, const std::string& url,
                    const std::vector<std::string>& missing = {}) {
  const util::ServerUrl filled = util::serverUrl(call.ctx, server);
  ASSERT_EQ(filled.url, url, "the server's URL");
  ASSERT_EQ(joined(filled.missing), joined(missing), url);
}

static Value templated(const std::string& url, const std::string& text, const Value& variables) {
  return vmap({{"url", Value(url)}, {"template", Value(text)}, {"variables", variables}});
}

static void a_server_takes_the_callers_variables_by_name() {
  const std::string eu = "https://eu.files.example.test/v1";
  const Value variables = textMap({{"region", "eu"}, {"version", "v1"}});
  const Value server = templated(eu, "https://{region}.files.example.test/{version}", variables);
  reached(reaching(BASE), server, eu);
  const Call given = reaching(BASE, textMap({{"region", "us"}, {"other", "x"}}));
  reached(given, server, "https://us.files.example.test/v1");
  // Without the template, only a variable the URL still names can be given.
  reached(given, vmap({{"url", Value(eu)}, {"variables", variables}}), eu);
}

static void a_servers_variable_without_a_value_is_missing() {
  const std::string url = "https://{tenant}.example.test";
  reached(reaching(BASE), serverAt(url), url, {"tenant"});
  const Call mock(ProjectNameSDK::testSDK(Value(), sdktest::atPath(vmap({{"base", Value(BASE)}}))));
  reached(mock, serverAt(url), "https://test-tenant.example.test");
}

static void a_relative_server_is_read_against_the_base() {
  const Call call = reaching(BASE + "/v2/");
  reached(call, serverAt("/upload"), BASE + "/upload");
  reached(call, serverAt("upload"), BASE + "/v2/upload");
  const std::string next = "/open?next=https://files.example.test/a";
  reached(call, serverAt(next), BASE + next);
  reached(reaching(BASE + "/v2"), serverAt("?version=2"), BASE + "/v2?version=2");
}

static void a_variable_that_opens_the_url_stands_for_its_origin() {
  const std::string files = "https://files.example.test/files";
  const Value server = templated(files, "{origin}/files", textMap({{"origin", "files.example.test"}}));
  const std::string base = BASE + "/v2/";
  reached(reaching(base), server, files);
  reached(reaching(base, textMap({{"origin", "http://localhost:9000"}})), server, "http://localhost:9000/files");
  reached(reaching(base, textMap({{"host", "eu.example.test:8443"}})), serverAt("{host}/v1"),
          "https://eu.example.test:8443/v1");
  reached(reaching(base, textMap({{"host", "/up"}})), serverAt("{host}/v1"), BASE + "/up/v1");
  reached(reaching(base), serverAt("{host}/v1"), "{host}/v1", {"host"});
}

static void a_servers_variable_may_be_named_with_hyphens() {
  const std::string url = "https://upload.box.test/api/2.0";
  const Value variables = textMap({{"box-upload-server", "upload.box.test"}});
  const Value server = templated(url, "https://{box-upload-server}/api/2.0", variables);
  reached(reaching(BASE), server, url);
  reached(reaching(BASE, textMap({{"box-upload-server", "eu.box.test"}})), server, "https://eu.box.test/api/2.0");
  const std::string tenant = "https://{tenant-id}.example.test";
  reached(reaching(BASE), serverAt(tenant), tenant, {"tenant-id"});
}

static void a_server_names_the_origin_it_is_reached_at() {
  const Value eu = templated("https://eu.example.test", "https://{region}.example.test", textMap({{"region", "eu"}}));
  const Call us = reaching(BASE, textMap({{"region", "us"}}), serversOf({eu}));
  owned(true, us, "https://us.example.test/f");
  owned(false, us, "https://eu.example.test/f");
  const Call unfilled = reaching(BASE, vmap(), serversOf({serverAt("https://{tenant}.example.test")}));
  owned(false, unfilled, "https://acme.example.test/f");
}

// --- a request to another origin is built bare and sent bare -------------------

// A client that signs, and refreshes its token on these statuses.
static Stack refresher(World& world, std::initializer_list<int> statuses, const Wrap& wrap = nullptr) {
  Case how;
  how.features = signing({refreshing(statuses)});
  how.schemes = {hmacScheme(), bearerScheme()};
  how.wrap = wrap;
  return Stack(world, how);
}

static Stack signer(World& world, const Wrap& wrap = nullptr) {
  Case how;
  how.features = signing();
  how.wrap = wrap;
  return Stack(world, how);
}

static Stack wrapped(World& world, const Wrap& wrap) {
  Case how;
  how.wrap = wrap;
  return Stack(world, how);
}

// A call the API refuses once, after one for the client's credentials, so it
// starts with them held.
static void refreshed(World& world, const Stack& stack) {
  ASSERT_EQ(stack.get(stack.ctx(), API + "/ok").status(), 200, "the first call");
  world.reset();
  ASSERT_EQ(stack.get(stack.ctx(), API + "/guarded").status(), 200, "the guarded call");
  ASSERT_EQ(world.refreshes, 1, "refreshes for the guarded call");
}

static void control_the_api_gets_every_credential() {
  if (lacking({"hmac", "secrets"})) return;
  World world;
  const Stack stack = refresher(world, {403});
  refreshed(world, stack);
  std::vector<Arrival> sent = world.at("api");
  sent.erase(std::remove_if(sent.begin(), sent.end(), [](const Arrival& one) { return "/guarded" != one.url; }),
             sent.end());
  ASSERT_EQ(sized(sent), 2, "the call and the one after the refresh");
  ASSERT_TRUE(!sent.empty() && sent.back().holds(REFRESHED), "the second holds the refreshed token");
  for (const auto& one : sent) {
    ASSERT_FALSE(one.header("x-hmac").empty(), "unsigned: " + one.line());
    ASSERT_EQ(one.header("x-opt"), OPT, one.line());
  }
}

static void another_origin_gets_nothing_of_the_clients() {
  if (lacking({"hmac", "secrets"})) return;
  World world;
  const Stack stack = refresher(world, {403});
  refreshed(world, stack);
  const int signatures = stack.signatures();
  world.reset();
  struct Ask { const char* method; const char* path; int status; };
  for (const Ask& ask : {Ask{"GET", "/denied", 403}, Ask{"PUT", "/denied", 403},
                         Ask{"GET", "/unauthorized", 401}, Ask{"HEAD", "/landed", 200}}) {
    ASSERT_EQ(stack.bare(stack.ctx(), DECLARED + ask.path, sentAs(ask.method, statedHeaders())).status(),
              ask.status, std::string(ask.method) + " " + ask.path);
  }
  ASSERT_EQ(world.refreshes, 0, "refreshes");
  ASSERT_EQ(stack.signatures(), signatures, "signatures");
  ASSERT_EQ(sized(world.at("api")), 0, "arrivals at the API");
  ASSERT_EQ(sized(world.at("other")), 4, "arrivals at the other");
  for (const auto& one : world.at("other")) {
    ASSERT_EQ(world.leaked(one), "", one.line());
    ASSERT_EQ(one.header("range"), "bytes=0-9", one.line());
    ASSERT_EQ(one.header("content-type"), "application/octet-stream", one.line());
    ASSERT_EQ(one.header("user-agent"), "", one.line());
  }
}

static void a_stated_credential_is_sent_as_stated_and_masked() {
  World world;
  const Stack stack = signer(world);
  const CtxPtr ctx = stack.ctx();
  const std::string token = "Token " + STATED;
  ASSERT_FALSE(util::cleanSecret(ctx, Value("x-note"), token), "a secret before it was stated");
  const Value headers = textMap({{"authorization", token}, {"x-amz-meta-note", "kept"}});
  ASSERT_EQ(stack.bare(ctx, LANDED, sentAs("GET", headers)).status(), 200, "the request");
  const Arrival sent = only("the request", world.at("other"));
  ASSERT_EQ(sent.header("authorization"), token, "the stated credential");
  ASSERT_EQ(sent.header("x-amz-meta-note"), "kept", "the stated note");
  ASSERT_EQ(sent.header("x-hmac"), "", "the signature");
  ASSERT_TRUE(util::cleanSecret(ctx, Value("x-note"), token), "a secret once stated");
  const Value note = vmap({{"note", Value("the token is " + STATED)}});
  const std::string cleaned = as_str(getp(stack.utility->clean(ctx, note), "note"));
  ASSERT_TRUE(!cleaned.empty() && !within(cleaned, STATED), cleaned);

  ASSERT_FALSE(util::cleanSecret(stack.ctx(), Value("x-note"), token), "a later call masks it");
  ASSERT_FALSE(within(joined(stack.kept()), STATED), "the client keeps it: " + joined(stack.kept()));
}

static void shows(const Stack& stack, const CtxPtr& ctx, const std::string& given,
                  const std::string& expected) {
  ASSERT_EQ_VAL(stack.utility->clean(ctx, Value(given)), Value(expected), given);
}

static void a_redirect_names_a_capability_of_its_call_alone() {
  World world;
  const Stack stack = signer(world);
  const std::string kept = joined(stack.kept());
  const std::string seen = "CAPSIG " + CAPSIG + " " + CAPKEY + " " + CAPTOKEN + " " + OTHERHOST + SIGNED;
  const std::string hidden = "CAPSIG [redacted] [redacted] [redacted] [redacted]";
  const std::string plain = "host 3600 application/octet-stream attachment; filename=talk.wav";

  const CtxPtr download = stack.filed();
  ASSERT_EQ(stack.get(download, API + "/signed").status(), 200, "the download");
  ASSERT_EQ(sized(world.at("other")), 1, "arrivals at the other");
  shows(stack, download, seen, hidden);
  shows(stack, download, plain, plain);

  // An answer that names a resource there, as the create of an upload session does.
  const CtxPtr create = stack.ctx(vmap());
  create->spec = std::make_shared<Spec>(textMap({{"base", API}, {"path", "created"}, {"method", "POST"}}));
  ASSERT_EQ(stack.utility->makeRequest(create)->status, 201, "the create");
  shows(stack, create, seen, hidden);
  shows(stack, create, plain, plain);

  ASSERT_EQ(joined(stack.kept()), kept, "the client keeps what a redirect names");
  shows(stack, stack.ctx(), seen, seen);
}

static void a_hop_of_a_bare_request_is_never_signed() {
  if (lacking({"hmac"})) return;
  World world;
  const Stack stack = signer(world);
  const std::string token = "Token " + STATED;
  for (const char* path : {"/hop-same", "/hop"}) {
    const Value given = sentAs("GET", textMap({{"authorization", token}}));
    ASSERT_EQ(stack.bare(stack.filed(), DECLARED + path, given).status(), 200, path);
  }
  ASSERT_EQ(stack.signatures(), 0, "signatures");
  const std::string sent = joined(world.at("other"), [](const Arrival& one) {
    return one.line() + " " + one.header("authorization") + one.header("x-hmac");
  });
  ASSERT_EQ(sent, joined({
    "GET " + DECLARED + "/hop-same " + token,
    "GET " + LANDED + " " + token,
    "GET " + DECLARED + "/hop " + token,
    "GET " + OTHERHOST + "/landed ",
  }), "the hops");
}

// The definition with its headers copied and one set.
static Value heading(const Value& def, const std::string& name, const Value& value) {
  return with(def, "headers", with(getp(def, "headers"), name, value));
}

static Wrap adds(const std::string& name, const Value& value) {
  return [name, value](const FetcherFn& inner, const CtxPtr& ctx, const std::string& url, const Value& def) {
    return inner(ctx, url, heading(def, name, value));
  };
}

static Value addsInPlace(const FetcherFn& inner, const CtxPtr& ctx, const std::string& url, const Value& def) {
  map_put(getp(def, "headers"), "X-Added", Value("added-value"));
  return inner(ctx, url, def);
}

// What a wrapper reads of the record is a copy, so rewriting it changes nothing.
static Value rewrites(const FetcherFn& inner, const CtxPtr& ctx, const std::string& url, const Value& def) {
  if (util::isBare(def)) {
    const Value record = util::callValue(getp(def, "bare"), Value());
    map_put(getp(record, "headers"), "x-added", Value("added-value"));
    map_put(record, "url", Value("https://moved.example.test"));
  }
  return inner(ctx, url, heading(def, "x-added", Value("added-value")));
}

static void a_wrapper_that_changes_a_bare_requests_headers_fails_it() {
  const Value added = Value("added-value");
  struct Edit { std::string label; std::string name; Wrap wrap; };
  const std::vector<Edit> edits = {
    {"adds", "x-added", adds("x-added", added)},
    {"adds in place", "x-added", addsInPlace},
    {"changes", "range", adds("range", Value("bytes=0-99999"))},
    {"adds a number", "x-added", adds("x-added", Value(99999))},
    {"adds a list", "x-added", adds("x-added", listOf({added, Value("b")}))},
    {"rewrites the record", "x-added", rewrites},
  };
  for (const auto& edit : edits) {
    for (bool signs : {false, true}) {
      World world;
      const Stack stack = signs ? signer(world, edit.wrap) : wrapped(world, edit.wrap);
      for (const char* method : {"GET", "HEAD", "PUT"}) {
        refused(edit.label, stack.bare(stack.ctx(), LANDED, sentAs(method, statedHeaders())), edit.name,
                {"added-value", "99999"});
      }
      ASSERT_EQ(sized(world.at("other")), 0, edit.label);
      ASSERT_EQ(stack.get(stack.ctx(), API + "/ok").status(), 200, edit.label);
    }
  }
}

static void a_wrapper_that_moves_a_bare_request_fails_it() {
  struct Move { std::string word; Wrap wrap; };
  const std::vector<Move> moves = {
    {"URL", [](const FetcherFn& inner, const CtxPtr& ctx, const std::string&, const Value& def) {
      return inner(ctx, OTHERHOST + "/moved", def);
    }},
    {"method", [](const FetcherFn& inner, const CtxPtr& ctx, const std::string& url, const Value& def) {
      return inner(ctx, url, with(def, "method", Value("POST")));
    }},
  };
  for (const auto& move : moves) {
    World world;
    const Stack stack = wrapped(world, move.wrap);
    refused(move.word, stack.bare(stack.ctx(), LANDED, sentAs("GET", vmap())), move.word);
    ASSERT_EQ(sized(world.arrivals), 0, move.word);
  }
}

// Only a method and headers, as a wrapper that builds a definition afresh gives them.
static Wrap rebuilds(const std::string& to = "", const Value& added = vmap()) {
  return [to, added](const FetcherFn& inner, const CtxPtr& ctx, const std::string& url, const Value& def) {
    const Value headers = util::copied(getp(def, "headers"));
    for (const auto& kv : *added.as_map()) map_put(headers, kv.first, kv.second);
    return inner(ctx, to.empty() ? url : to, vmap({{"method", getp(def, "method")}, {"headers", headers}}));
  };
}

static Value authorized() { return textMap({{"authorization", "Bearer " + BEARER}}); }

static void a_rebuilt_bare_request_is_still_sent_bare() {
  if (lacking({"hmac", "secrets"})) return;
  World world;
  const Stack stack = refresher(world, {401, 403}, rebuilds());
  const CtxPtr ctx = stack.ctx();
  const Value given = sentAs("GET", textMap({{"range", "bytes=0-9"}}));
  ASSERT_EQ(stack.bare(ctx, DECLARED + "/unauthorized", given).status(), 401, "the request");
  ASSERT_EQ(stack.signatures(), 0, "signatures");
  ASSERT_EQ(world.refreshes, 0, "refreshes");
  const Arrival sent = only("the request", world.arrivals);
  ASSERT_EQ(world.leaked(sent), "", "what it carried");
  ASSERT_EQ(sent.header("range"), "bytes=0-9", "the stated header");
  ASSERT_TRUE(util::bareCalls(ctx).empty(), "the requests its call holds");

  world.reset();
  const Stack adding = refresher(world, {401, 403}, rebuilds("", authorized()));
  refused("rebuilt with a header", adding.bare(adding.ctx(), LANDED, sentAs("GET", vmap())), "authorization", {BEARER});
  ASSERT_EQ(sized(world.arrivals), 0, "rebuilt with a header");
}

static void a_wrapper_that_rebuilds_a_bare_request_and_moves_it_fails_it() {
  if (lacking({"hmac", "secrets"})) return;
  World world;
  for (const auto& to : {LANDED + "?added=1", OTHERHOST + "/moved"}) {
    for (const Value& added : {vmap(), authorized()}) {
      const Stack stack = refresher(world, {401, 403}, rebuilds(to, added));
      refused(to, stack.bare(stack.ctx(), LANDED, sentAs("GET", vmap())), "URL", {BEARER});
      ASSERT_EQ(stack.signatures(), 0, to);
      ASSERT_EQ(sized(world.arrivals), 0, to);
    }
  }
}

static void a_request_to_the_api_beside_a_bare_one_of_its_call_is_the_apis() {
  if (lacking({"hmac"})) return;
  World world;
  int own = 0;
  const Stack stack = signer(world, [&own](const FetcherFn& inner, const CtxPtr& ctx, const std::string& url, const Value& def) {
    own = Answer{inner(ctx, API + "/ok", vmap({{"method", Value("GET")}, {"headers", vmap()}})), nullptr}.status();
    return inner(ctx, url, def);
  });
  ASSERT_EQ(stack.bare(stack.ctx(), LANDED, sentAs("GET", vmap())).status(), 200, "the bare request");
  ASSERT_EQ(own, 200, "the API's own request");
  const std::string sent = joined(world.arrivals, [](const Arrival& one) {
    return one.line() + (one.header("x-hmac").empty() ? "" : " signed");
  });
  ASSERT_EQ(sent, "GET " + API + "/ok signed\nGET " + LANDED, "what was sent");
}

static void a_header_added_under_another_spelling_is_refused() {
  World world;
  const Stack stack = wrapped(world, adds("Authorization", Value("Bearer " + BEARER)));
  const Value given = sentAs("GET", textMap({{"authorization", "Token " + STATED}}));
  refused("respelled", stack.bare(stack.ctx(), LANDED, given), "authorization", {BEARER, STATED});
  ASSERT_EQ(sized(world.arrivals), 0, "respelled");
}

// Headers are read from a map alone, and each value a transport writes is the
// text of the one helper, a number's and a list's too.
static void headers_are_read_as_a_transport_reads_them() {
  const std::string bearer = "Bearer " + BEARER;
  for (const Value& carrier : {listOf({listOf({Value("authorization"), Value(bearer)})}),
                               Value("authorization: " + bearer)}) {
    World world;
    const Stack stack = wrapped(world,
      [carrier](const FetcherFn& inner, const CtxPtr& ctx, const std::string& url, const Value& def) {
        return inner(ctx, url, with(def, "headers", carrier));
      });
    refused("another carrier", stack.bare(stack.ctx(), LANDED, sentAs("GET", vmap())),
            "carries headers that cannot be read", {BEARER});
    ASSERT_EQ(sized(world.arrivals), 0, "another carrier");
  }

  World world;
  const Stack stack(world);
  const Value headers = vmap({
    {"x-count", Value(5)}, {"x-list", listOf({Value("a"), Value(2)})}, {"x-on", Value(true)},
  });
  ASSERT_EQ(stack.bare(stack.ctx(), LANDED, sentAs("GET", headers)).status(), 200, "the request");
  const Arrival sent = only("the request", world.at("other"));
  ASSERT_EQ(sent.header("x-count"), "5", "a number");
  ASSERT_EQ(sent.header("x-list"), "a,2", "a list");
  ASSERT_EQ(sent.header("x-on"), "true", "a boolean");
}

static void a_bare_requests_streamed_body_arrives_and_its_operation_keeps_its_own() {
  World world;
  const Stack stack(world);
  const auto own = std::make_shared<BodyPlan>();
  own->addBytes("the operation's own");
  const CtxPtr ctx = stack.ctx();
  ctx->spec = std::make_shared<Spec>(vmap());
  ctx->spec->plan = own;
  const Value given = vmap({
    {"method", Value("PUT")}, {"headers", textMap({{"content-type", "application/octet-stream"}})},
    {"body", chunked({"STREAMED-", "BYTES"})},
  });
  ASSERT_EQ(stack.bare(ctx, LANDED, given).status(), 200, "the request");
  ASSERT_EQ(only("the request", world.at("other")).body, "STREAMED-BYTES", "its body");
  ASSERT_TRUE(own == ctx->spec->plan, "the operation's own body");
}

static void every_transport_feature_passes_a_bare_request_as_it_is() {
  const std::vector<std::pair<std::string, Value>> given = {
    {"cache", Value()},
    {"cost", textMap({{"header", "x-cost"}})},
    {"hmac", Value()},
    {"netsim", Value()},
    {"proxy", textMap({{"url", "http://proxy.example.test:3128"}})},
    {"ratelimit", vmap({{"rate", Value(100)}})},
    {"retry", Value()},
    {"secrets", refreshing({401, 403}).options},
    {"timeout", vmap({{"ms", Value(5000)}})},
  };
  World world;
  for (const auto& one : given) {
    const std::string& name = one.first;
    if (!fhHasFeature(name)) continue;
    FhRecorder rec;
    rec.reply = [](int, const Value&) { return emptyReply(403); };
    Case how;
    how.features = {feature(name, one.second)};
    how.transport = [&rec](CtxPtr ctx, const std::string& url, const Value& def) { return rec.fetch(ctx, url, def); };
    const Stack stack(world, how);
    ASSERT_EQ(stack.bare(stack.ctx(), DECLARED + "/denied", sentAs("GET", statedHeaders())).status(), 403, name);
    ASSERT_EQ(static_cast<int>(rec.calls.size()), 1, name);
    if (rec.calls.empty()) continue;
    ASSERT_EQ_VAL(rec.headers(0), statedHeaders(), name);
    ASSERT_TRUE(util::isBare(rec.fetchdef(0)), name);
    ASSERT_EQ(as_str(getp(rec.fetchdef(0), "credentials")), "omit", name);
  }
  ASSERT_EQ(sized(world.arrivals), 0, "past the recorder");
}

// --- the redirect loop asks apiOrigin ------------------------------------------

static void a_redirect_to_a_declared_server_keeps_the_credential() {
  World world;
  const Stack stack(world);
  ASSERT_EQ(stack.get(stack.filed(declaring(DECLARED)), API + "/up").status(), 200, "the request");
  const Arrival sent = only("the redirect", world.at("other"));
  ASSERT_EQ(sent.line(), "GET " + LANDED, "the redirect");
  ASSERT_EQ(sent.header("authorization"), "Bearer " + BEARER, "authorization");
  ASSERT_EQ(sent.header("x-api-key"), KEY, "x-api-key");
  ASSERT_EQ(sent.header("cookie"), "origin-probe=" + COOKIE, "cookie");
  ASSERT_EQ(sent.header("x-opt"), OPT, "x-opt");
}

static void a_redirect_elsewhere_drops_the_credential() {
  const std::vector<std::pair<std::string, Value>> hops = {
    {"/up-other", declaring(DECLARED)}, {"/up", vmap()}, {"/up", Value()},
  };
  for (const auto& hop : hops) {
    World world;
    const Stack stack(world);
    ASSERT_EQ(stack.get(stack.filed(hop.second), API + hop.first).status(), 200, hop.first);
    const Arrival sent = only(hop.first, world.at("other"));
    for (const char* name : {"authorization", "x-api-key", "cookie"}) ASSERT_EQ(sent.header(name), "", name);
    ASSERT_EQ(sent.header("x-opt"), OPT, hop.first);
  }
}

static void a_hop_between_two_of_the_apis_origins_is_signed_again() {
  if (lacking({"hmac"})) return;
  World world;
  const Stack stack = signer(world);
  ASSERT_EQ(stack.get(stack.filed(declaring(DECLARED)), API + "/up").status(), 200, "the request");
  ASSERT_EQ(stack.signatures(), 2, "signatures");
  const std::string first = only("the request", world.at("api")).header("x-hmac");
  const std::string again = only("the hop", world.at("other")).header("x-hmac");
  ASSERT_TRUE(!first.empty() && !again.empty() && first != again, first + " then " + again);
}

static void a_chain_that_left_the_api_is_never_signed_again() {
  if (lacking({"hmac"})) return;
  World world;
  const Stack stack = signer(world);
  ASSERT_EQ(stack.get(stack.filed(declaring(DECLARED)), API + "/away-back").status(), 200, "the request");
  ASSERT_EQ(stack.signatures(), 1, "signatures");
  const std::string sent = joined(world.arrivals, [](const Arrival& one) {
    return one.at + " " + one.url + (one.header("x-hmac").empty() ? " -" : " signed");
  });
  ASSERT_EQ(sent, "api /away-back signed\nother /back -\napi /home -", "the hops");
}

// A whole answer, a raw one and one whose body is a stream.
static void an_answer_after_a_hop_names_the_url_that_gave_it() {
  struct Read { std::string label; Value point; bool streams; };
  const Value raw = vmap({{"response", textMap({{"kind", "raw"}})}});
  for (const Read& read : {Read{"whole", vmap(), false}, Read{"raw", raw, false}, Read{"a stream", vmap(), true}}) {
    World world;
    world.streams = read.streams;
    const Stack stack(world);
    const Answer answer = stack.get(stack.filed(read.point), API + "/up-other");
    ASSERT_EQ(answer.status(), 200, read.label);
    ASSERT_EQ(as_str(getp(answer.value, "url")), OTHERHOST + "/landed", read.label);
    ASSERT_EQ(getp(answer.value, "stream").is_injector(), read.streams, read.label);
  }
}

// --- what a generated client sends to another origin ---------------------------

// The first entity, by name, whose load the config declares at one point with
// no path parameter; an empty name, and why, where there is none. A plain load
// takes no action and gives no bytes.
static std::string loadable() {
  std::string found;
  const Value entities = getp(sharedConfig(), "entity");
  for (const auto& entity : *entities.as_map()) {
    const Value points = Struct::getpath(entity.second, {"op", "load", "points"});
    if (!points.is_list() || 1 != points.as_list()->size()) continue;
    const Value point = (*points.as_list())[0];
    if (!is_nullish(getp(getp(point, "select"), "$action")) ||
        is_true(getp(getp(point, "response"), "binary"))) continue;
    const Value parts = getp(point, "parts");
    const bool given = parts.is_list() &&
      std::any_of(parts.as_list()->begin(), parts.as_list()->end(),
                  [](const Value& part) { return 0 == as_str(part).compare(0, 1, "{"); });
    if (!given && (found.empty() || entity.first < found)) found = entity.first;
  }
  if (found.empty()) skipped("this SDK has no entity whose load takes no path parameter");
  return found;
}

// The config with these servers at the point of an entity's load: a copy along
// the path, since every client shares the one the SDK generates.
static Value serving(const Value& config, const std::string& name, const Value& servers) {
  const Value entities = getp(config, "entity");
  const Value entity = getp(entities, name);
  const Value ops = getp(entity, "op");
  const Value load = getp(ops, "load");
  const Value point = with((*getp(load, "points").as_list())[0], "servers", servers);
  const Value loads = with(ops, "load", with(load, "points", listOf({point})));
  return with(config, "entity", with(entities, name, with(entity, "op", loads)));
}

struct Load {
  // The servers its operation declares, where the case gives them.
  Value servers;
  // Whether it reads a file, whose redirects alone the SDK follows itself.
  bool file = false;
};

// A client's load of an entity: the error it ended in, if any.
static SdkErrorPtr load(const Value& options, const std::string& name, const Load& how = {}) {
  const auto client = made(options);
  const CtxPtr rootctx = client->getRootCtx();
  if (how.servers.is_list()) rootctx->config = serving(rootctx->config, name, how.servers);
  return answered([&] {
    client->entityByName(name)->load(vmap(), how.file ? vmap({{"transfer", Stack::reading()}}) : vmap());
    return Value();
  }).err;
}

// A load whose subject is what it sends: not every operation reads this answer.
static void loaded(const Value& options, const std::string& name, const Load& how = {}) {
  if (const SdkErrorPtr err = load(options, name, how)) {
    std::printf("origin: the load ended in %s: %s\n", err->code.c_str(), err->msg.c_str());
  }
}

using Options = std::vector<std::pair<std::string, Value>>;

struct Credentialed {
  Value options;
  bool keyed;
};

// The options of a client holding a credential its scheme sends as given, where
// this SDK declares one, else its auth is off; and these options by their ids.
static Credentialed credentialed(World& world, const Options& more) {
  const Value held = sdktest::sets().empty() ? Value()
    : sdktest::keyed(sdktest::asGiven(sdktest::credential(BEARER.c_str())), sdktest::RAW);
  Options given = {
    {"auth.active", Value(held.is_map())},
    {"headers", textMap({{"x-opt", OPT}, {"cookie", "origin-probe=" + COOKIE}})},
    {"system.fetch", world.fetch()},
  };
  given.insert(given.end(), more.begin(), more.end());
  Credentialed out{held.is_map() ? held : vmap(), held.is_map()};
  for (const auto& one : given) sdktest::placeAt(out.options, util::optionPath(one.first), one.second);
  return out;
}

static Value asked(const std::string& url) { return textMap({{"path", url}, {"method", "GET"}}); }

// Whether this SDK's credential is itself a header named Cookie, which the API
// is then sent in place of the options'.
static bool replaced() {
  const Value held = sdktest::keyed(sdktest::asGiven(sdktest::credential(BEARER.c_str())), sdktest::RAW);
  const Value auth = mapget(sdktest::schemeOf(held), "auth");
  const std::string where = as_str(mapget(auth, "in"));
  return where != "query" && where != "cookie" && lowerOf(as_str(mapget(auth, "name"))) == "cookie";
}

// The caller's own cookie, beside which the SDK may place its credential's.
static bool cookieHeld(const Arrival& arrival) {
  const std::string text = "; " + arrival.header("cookie") + ";";
  return replaced() || within(text, "; origin-probe=" + COOKIE + ";");
}

static void direct_sends_its_credential_where_the_client_has_no_base() {
  World world;
  const Credentialed given = credentialed(world, {{"base", Value("")}});
  if (!given.keyed) return skipped(sdktest::UNRAW);
  const auto client = made(given.options);
  const std::string url = OTHERHOST + "/direct";
  const Value def = answered([&] { return client->prepare(asked(url)); }).value;
  if (0 != as_str(getp(def, "url")).compare(0, url.size(), url)) {
    return skipped("direct() sends no absolute URL as given here: the URL join drops a slash of its scheme");
  }
  ASSERT_TRUE(is_true(getp(client->direct(asked(url)), "ok")), "the call");
  ASSERT_EQ(sized(world.at("api")), 0, "arrivals at the API");
  const Arrival sent = only("the call", world.at("other"));
  ASSERT_EQ(sent.origin, OTHERHOST, "its origin");
  ASSERT_TRUE(sent.holds(BEARER), "its credential");
  ASSERT_TRUE(cookieHeld(sent), "its cookie");
  ASSERT_EQ(sent.header("x-opt"), OPT, "its header");
}

static void direct_sends_to_the_base_where_the_client_has_one() {
  World world;
  made(credentialed(world, {{"base", Value(API)}}).options)->direct(asked(OTHERHOST + "/direct"));
  ASSERT_EQ(sized(world.at("api")), 1, "arrivals at the API");
  ASSERT_EQ(sized(world.at("other")), 0, "arrivals at the other");
}

// A base with a path of its own, so no route of an SDK is one of the server's.
static const std::string BASED = "/based";

static Credentialed based(World& world) { return credentialed(world, {{"base", Value(API + BASED)}}); }

// What follows the base in a request's URL.
static std::string beyond(const Arrival& arrival) {
  return arrival.url.substr(std::min(BASED.size(), arrival.url.size()));
}

// The request of a load at the API: its method, what follows the base, its body.
static Arrival route(World& world, const std::string& name) {
  loaded(based(world).options, name);
  Arrival sent = only("a load at the API", world.at("api"));
  world.reset();
  sent.url = beyond(sent);
  return sent;
}

static void a_clients_redirect_to_a_declared_server_keeps_its_credential() {
  const std::string name = loadable();
  if (name.empty()) return;
  World world;
  const Credentialed given = based(world);
  if (!given.keyed) return skipped(sdktest::UNRAW);
  world.moved = LANDED;
  loaded(given.options, name, {listOf({serverAt(DECLARED)}), true});
  const Arrival first = only("the request", world.at("api"));
  // A redirect to another origin carries no body, and so ends there.
  if (!first.body.empty()) {
    ASSERT_EQ(sized(world.at("other")), 0, "a redirect of a request with a body");
    return;
  }
  if (!first.headerHolds(BEARER)) {
    return skipped("this SDK places its credential outside the headers, where a redirect's Location replaces it");
  }
  const Arrival sent = only("the redirect", world.at("other"));
  ASSERT_EQ(sent.origin + sent.url, LANDED, "the redirect");
  ASSERT_TRUE(sent.headerHolds(BEARER), "its credential");
  ASSERT_TRUE(cookieHeld(sent), "its cookie");
  ASSERT_EQ(sent.header("x-opt"), OPT, "its header");
}

// The server variables the API's own base names and leaves empty, each at test
// mode's value: a client that gives no base is refused where one is missing.
static Value ownVariables() {
  const Value defaults = getp(sharedConfig(), "options");
  const std::string base = as_str(util::optionWalk(defaults, util::optionPath("base")));
  const Value held = util::optionWalk(defaults, util::optionPath("server.variable"));
  Value out = vmap();
  for (size_t at = base.find('{'); std::string::npos != at; at = base.find('{', at + 1)) {
    const std::string name = base.substr(at + 1, base.find('}', at) - at - 1);
    if (as_str(getp(held, name)).empty()) map_put(out, name, Value("test-" + name));
  }
  return out;
}

// A client that gives no base.
static Credentialed baseless(World& world, const Value& variable = vmap()) {
  Value own = ownVariables();
  for (const auto& kv : *variable.as_map()) map_put(own, kv.first, kv.second);
  return credentialed(world, own.as_map()->empty() ? Options() : Options{{"server.variable", own}});
}

static std::string elsewhere(const World& world) {
  return joined(world.at("other"), [](const Arrival& one) { return one.line(); });
}

static std::string declaredLine(const Arrival& own, const std::string& path) {
  return own.method + " " + DECLARED + "/" + path + own.url;
}

static void an_operation_goes_to_the_server_it_declares() {
  const std::string name = loadable();
  if (name.empty()) return;
  World world;
  const Arrival own = route(world, name);
  const Load how = {listOf({serverAt(DECLARED + "/up")}), false};
  const Credentialed given = baseless(world);
  loaded(given.options, name, how);
  ASSERT_EQ(elsewhere(world), declaredLine(own, "up"), "the declared server");
  ASSERT_EQ(sized(world.at("api")), 0, "arrivals at the API");
  if (given.keyed) ASSERT_TRUE(only("the declared server", world.at("other")).holds(BEARER), "its credential");

  world.reset();
  loaded(based(world).options, name, how);
  ASSERT_EQ(sized(world.at("other")), 0, "arrivals beside the caller's base");
  ASSERT_EQ(beyond(only("the caller's base", world.at("api"))), own.url, "the caller's base");
}

static void required(const SdkErrorPtr& err, const std::string& name, const std::string& url) {
  ASSERT_NOTNULL(err, "not refused: " + url);
  if (!err) return;
  ASSERT_EQ(err->code, "server_var_required", err->msg);
  ASSERT_TRUE(within(err->msg, "The server variable '" + name + "' is required: operation \"load\" is sent to " + url +
                                 ", which has no default for it. Pass it in the SDK option " +
                                 util::optionPath("server.variable") + "."),
              err->msg);
}

// A server that leaves one variable of its path to the caller.
static Load leaving(const std::string& url, const std::string& name) {
  return {listOf({vmap({{"url", Value(url)}, {"variables", textMap({{name, ""}})}})}), false};
}

static void a_declared_servers_variable_is_the_callers_to_give() {
  const std::string name = loadable();
  if (name.empty()) return;
  World world;
  const Arrival own = route(world, name);
  const std::string url = DECLARED + "/{zzver}";
  const Load how = leaving(url, "zzver");
  loaded(baseless(world, textMap({{"zzver", "v9"}})).options, name, how);
  ASSERT_EQ(elsewhere(world), declaredLine(own, "v9"), "with its variable");

  world.reset();
  required(load(baseless(world).options, name, how), "zzver", url);
  ASSERT_EQ(sized(world.arrivals), 0, "without its variable");
}

// A variable the option's own record gives a default, which a caller's map replaces.
static void the_server_variable_options_own_default_fills_a_declared_server() {
  const OptionEntry* entry = util::OPTION("server.variable");
  std::string variable, value;
  if (nullptr != entry && entry->active && entry->dflt.is_map()) {
    for (const auto& kv : *entry->dflt.as_map()) {
      if (!value.empty() || as_str(kv.second).empty()) continue;
      variable = kv.first;
      value = as_str(kv.second);
    }
  }
  if (value.empty()) return skipped("this SDK's server.variable option has no default of its own");
  if (!ownVariables().as_map()->empty()) {
    return skipped("this API's own base names a server variable, so a client that sets none is refused");
  }
  const std::string name = loadable();
  if (name.empty()) return;
  World world;
  const Arrival own = route(world, name);
  const std::string url = DECLARED + "/{" + variable + "}";
  const Load how = leaving(url, variable);
  loaded(baseless(world).options, name, how);
  ASSERT_EQ(elsewhere(world), declaredLine(own, value), "the option's own default");
  world.reset();
  loaded(baseless(world, textMap({{variable, "z2"}})).options, name, how);
  ASSERT_EQ(elsewhere(world), declaredLine(own, "z2"), "the caller's");
  world.reset();
  required(load(baseless(world, textMap({{"zzver", "v9"}})).options, name, how), variable, url);
  ASSERT_EQ(sized(world.arrivals), 0, "without its variable");
}

static Value built(const std::string& url) {
  const Value def = sentAs("GET", textMap({{"range", "bytes=0-9"}}));
  util::markBare(url, def);
  return def;
}

static void the_check_is_in_front_of_a_callers_fetch_and_of_the_mock() {
  std::vector<std::string> taken;
  const Value fetch = Value(vs::Injector(
    [&taken](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
      const Value def = (*args.as_list())[1];
      taken.push_back(as_str((*args.as_list())[0]) + " " + as_str(getp(def, "credentials")) + " " +
                      sdktest::vstr(getp(def, "headers")));
      return emptyReply(200);
    }));
  const auto caller = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({
    {"base", Value(API)}, {"system", vmap({{"fetch", fetch}})}, {"auth", authOff()},
  })));
  const auto mock = ProjectNameSDK::testSDK(Value(), sdktest::atPath(vmap({{"base", Value(API)}})));
  const std::string file = DECLARED + "/file";
  const auto sent = [](const std::shared_ptr<ProjectNameSDK>& client, const std::string& url, const Value& def) {
    const Call call(client);
    return answered([&] { return client->getUtility()->fetcher(call.ctx, url, def); });
  };
  for (const auto& client : {caller, mock}) {
    refused(client->mode, sent(client, file, heading(built(file), "authorization", Value("Bearer " + BEARER))),
            "authorization", {BEARER});
    refused(client->mode, sent(client, OTHERHOST + "/file", built(file)), "URL");
  }
  ASSERT_TRUE(taken.empty(), "what the caller's fetch was handed");
  ASSERT_EQ(sent(caller, file, built(file)).status(), 200, "an unchanged one");
  ASSERT_EQ(joined(taken), file + " omit {\"range\":\"bytes=0-9\"}", "what the caller's fetch was handed");
}

static void a_clients_redirect_elsewhere_drops_its_credential() {
  const std::string name = loadable();
  if (name.empty()) return;
  for (bool declares : {true, false}) {
    World world;
    world.moved = declares ? OTHERHOST + "/landed" : LANDED;
    loaded(based(world).options, name, {declares ? listOf({serverAt(DECLARED)}) : Value(), true});
    // A redirect to another origin carries no body, and so ends there.
    if (!only("the request", world.at("api")).body.empty()) {
      ASSERT_EQ(sized(world.at("other")), 0, world.moved);
      continue;
    }
    const Arrival sent = only(world.moved, world.at("other"));
    for (const char* header : {"authorization", "cookie"}) ASSERT_EQ(sent.header(header), "", header);
    ASSERT_FALSE(sent.holds(BEARER), world.moved);
    ASSERT_EQ(sent.header("x-opt"), OPT, world.moved);
  }
}

static void a_bare_request_is_found_by_its_definition_or_by_its_call() {
  World world;
  const Stack stack(world);
  const CtxPtr ctx = stack.ctx();
  const std::string file = DECLARED + "/file";
  const Value def = sentAs("put", textMap({{"Range", " bytes=0-9 "}}));
  const util::BarePtr record = util::markBare(file, def);
  ASSERT_EQ(record->url, file, "its URL");
  ASSERT_EQ(record->method, "PUT", "its method");
  ASSERT_TRUE((std::map<std::string, std::string>{{"range", "bytes=0-9"}}) == record->headers, "its headers");

  const Value plain = sentAs("PUT", vmap());
  ASSERT_TRUE(record == util::bareOf(ctx, file, def), "by its definition");
  ASSERT_NULL(util::bareOf(ctx, file, plain), "a plain request");
  util::setBareCalls(ctx, {record});
  ASSERT_TRUE(record == util::bareOf(ctx, file, plain), "by its call and URL");
  ASSERT_TRUE(record == util::bareOf(ctx, OTHERHOST + "/other", plain), "moved to another host");
  ASSERT_NULL(util::bareOf(ctx, API + "/ok", plain), "the API's own, beside it");
}

int main() {
  T_RUN(a_point_carries_the_servers_it_declares);
  T_RUN(a_point_carries_the_links_its_answer_hands_out);
  T_RUN(the_clients_base_is_the_apis);
  T_RUN(a_url_that_a_fetch_could_read_another_way_names_no_origin);
  T_RUN(a_declared_server_is_the_apis_for_its_point_alone);
  T_RUN(a_links_own_is_the_apis_for_that_link_alone);
  T_RUN(a_client_without_a_base_has_none);
  T_RUN(a_direct_calls_url_is_the_apis_without_a_base);
  T_RUN(a_server_takes_the_callers_variables_by_name);
  T_RUN(a_servers_variable_without_a_value_is_missing);
  T_RUN(a_relative_server_is_read_against_the_base);
  T_RUN(a_variable_that_opens_the_url_stands_for_its_origin);
  T_RUN(a_servers_variable_may_be_named_with_hyphens);
  T_RUN(a_server_names_the_origin_it_is_reached_at);
  T_RUN(control_the_api_gets_every_credential);
  T_RUN(another_origin_gets_nothing_of_the_clients);
  T_RUN(a_stated_credential_is_sent_as_stated_and_masked);
  T_RUN(a_redirect_names_a_capability_of_its_call_alone);
  T_RUN(a_hop_of_a_bare_request_is_never_signed);
  T_RUN(a_wrapper_that_changes_a_bare_requests_headers_fails_it);
  T_RUN(a_wrapper_that_moves_a_bare_request_fails_it);
  T_RUN(a_rebuilt_bare_request_is_still_sent_bare);
  T_RUN(a_wrapper_that_rebuilds_a_bare_request_and_moves_it_fails_it);
  T_RUN(a_request_to_the_api_beside_a_bare_one_of_its_call_is_the_apis);
  T_RUN(a_header_added_under_another_spelling_is_refused);
  T_RUN(headers_are_read_as_a_transport_reads_them);
  T_RUN(a_bare_requests_streamed_body_arrives_and_its_operation_keeps_its_own);
  T_RUN(every_transport_feature_passes_a_bare_request_as_it_is);
  T_RUN(a_redirect_to_a_declared_server_keeps_the_credential);
  T_RUN(a_redirect_elsewhere_drops_the_credential);
  T_RUN(a_hop_between_two_of_the_apis_origins_is_signed_again);
  T_RUN(a_chain_that_left_the_api_is_never_signed_again);
  T_RUN(an_answer_after_a_hop_names_the_url_that_gave_it);
  T_RUN(direct_sends_its_credential_where_the_client_has_no_base);
  T_RUN(direct_sends_to_the_base_where_the_client_has_one);
  T_RUN(a_clients_redirect_to_a_declared_server_keeps_its_credential);
  T_RUN(an_operation_goes_to_the_server_it_declares);
  T_RUN(a_declared_servers_variable_is_the_callers_to_give);
  T_RUN(the_server_variable_options_own_default_fills_a_declared_server);
  T_RUN(the_check_is_in_front_of_a_callers_fetch_and_of_the_mock);
  T_RUN(a_clients_redirect_elsewhere_drops_its_credential);
  T_RUN(a_bare_request_is_found_by_its_definition_or_by_its_call);
  return sdktest::summary("origin_test");
}
