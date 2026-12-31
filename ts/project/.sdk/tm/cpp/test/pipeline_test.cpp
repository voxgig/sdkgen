// ProjectName SDK — direct unit tests for the operation-pipeline utilities
// (mirrors java test/PipelineTest.java + tm/go/test/pipeline_test.go). The
// generated entity tests exercise the happy path; these drive the error and
// edge branches (missing spec/response/result, 4xx handling, transport
// failures, feature add semantics, auth placement) that a normal
// success-path op never reaches. All utilities are reached through the client
// utility, so this suite is API-agnostic.

#include <functional>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>

#include "harness.hpp"
#include "auth_credential.hpp"
#include "operate.hpp"

using namespace sdk;
using namespace sdk::fh;

// plClient builds a client + isolated utility for pipeline utility tests.
static std::shared_ptr<ProjectNameSDK> plClient(const Value& sdkopts) {
  return ProjectNameSDK::testSDK(Value::undef(), sdktest::atPath(sdkopts));
}

static CtxPtr plCtx(std::shared_ptr<ProjectNameSDK> client, UtilityPtr utility, const Value& ctrl,
                    const Value& options = Value::undef()) {
  CtxSpec cs;
  cs.setOpname("load");
  cs.client = client.get();
  cs.utility = utility;
  if (ctrl.is_map()) cs.ctrlMap = ctrl;
  if (options.is_map()) cs.options = options;
  return utility->makeContext(cs, client->getRootCtx());
}

// PlEntity is a minimal fake entity for the test of a list. C++ Value cannot
// hold entity instances, so data() calls are counted via a shared counter.
struct PlEntity : public Entity {
  std::string nm;
  std::shared_ptr<int> made;
  PlEntity(const std::string& n, std::shared_ptr<int> m) : nm(n), made(m) {}
  std::string getName() override { return nm; }
  EntityPtr make() override { return std::make_shared<PlEntity>(nm, made); }
  Value data(const Value& arg = Value::undef()) override {
    if (!arg.is_undef() && !arg.is_null()) (*made)++;
    return Value::undef();
  }
  Value match(const Value& arg = Value::undef()) override { return Value::undef(); }

  // Every operation resolves to the entity; `remove` marks it. The fake has
  // to satisfy the same interface the real entities do.
  void markDeleted() override {}
  bool deleted() override { return false; }
};

static std::string errCodeOf(const std::function<void()>& fn) {
  try {
    fn();
  } catch (const SdkErrorPtr& e) {
    return e->code;
  }
  return "";
}

static bool threw(const std::function<void()>& fn) {
  try {
    fn();
  } catch (const SdkErrorPtr&) {
    return true;
  }
  return false;
}

static Value stepSpecMap() { return vmap({{"step", Value("s")}}); }

// --- makeResponse -----------------------------------------------------------

static void makeResponse_guardsMissingSpecResponseResult() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = nullptr;
  ctx->response = std::make_shared<Response>(vmap());
  ctx->result = std::make_shared<Result>(vmap());
  ASSERT_EQ(errCodeOf([&] { utility->makeResponse(ctx); }), std::string("response_no_spec"),
            "expected response_no_spec");

  ctx = plCtx(client, utility, Value::undef());
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  ctx->response = nullptr;
  ctx->result = std::make_shared<Result>(vmap());
  ASSERT_EQ(errCodeOf([&] { utility->makeResponse(ctx); }), std::string("response_no_response"),
            "expected response_no_response");

  ctx = plCtx(client, utility, Value::undef());
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  ctx->response = std::make_shared<Response>(vmap());
  ctx->result = nullptr;
  ASSERT_EQ(errCodeOf([&] { utility->makeResponse(ctx); }), std::string("response_no_result"),
            "expected response_no_result");
}

static void makeResponse_4xxSetsResultErrAndCopiesHeaders() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  ctx->response = std::make_shared<Response>(fhResponse(404, Value(nullptr), fhMap({{"x-a", Value("1")}})));
  ctx->result = std::make_shared<Result>(vmap());
  utility->makeResponse(ctx);
  ASSERT_NOTNULL(ctx->result->err, "expected result.err set on 4xx");
  ASSERT_EQ(ctx->result->status, 404, "expected status 404");
  ASSERT_EQ_VAL(getp(ctx->result->headers, "x-a"), Value("1"), "expected header x-a");
}

static void makeResponse_2xxParsesBodyAndMarksOk() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  ctx->response = std::make_shared<Response>(fhResponse(200, fhMap({{"v", Value(1)}}), Value::undef()));
  ctx->result = std::make_shared<Result>(vmap());
  utility->makeResponse(ctx);
  ASSERT_TRUE(ctx->result->ok, "expected ok result");
  Value body = ctx->result->body;
  ASSERT_TRUE(body.is_map(), "expected parsed body");
  ASSERT_EQ_VAL(getp(body, "v"), Value(1), "expected body.v == 1");
}

static void resultBody_readsAFilePointsJsonErrorPastAByteOrderMark() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  auto chunks = std::make_shared<std::vector<std::string>>(1, "\xEF\xBB\xBF{\"id\":\"e1\"}");
  vs::Injector read = [chunks](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    if (chunks->empty()) return Value::undef();
    Value chunk(chunks->back());
    chunks->pop_back();
    return chunk;
  };

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->point = vmap({{"response", vmap({{"kind", Value("raw")}, {"binary", Value(true)}})}});
  ctx->response = std::make_shared<Response>(vmap({{"status", Value(422)}, {"stream", Value(read)}}));
  ctx->result = std::make_shared<Result>(vmap({{"status", Value(422)}}));
  utility->resultBody(ctx);
  ASSERT_EQ_VAL(getp(ctx->result->body, "id"), Value("e1"), "the record of the error");
}

static void makeResponse_recordsToCtrlExplain() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, fhMap({{"explain", vmap()}}));
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  ctx->response = std::make_shared<Response>(fhResponse(200, fhMap({{"v", Value(2)}}), Value::undef()));
  ctx->result = std::make_shared<Result>(vmap());
  utility->makeResponse(ctx);
  ASSERT_NOVAL(getp(ctx->ctrl->explain, "result"), "expected explain.result recorded");
}

// --- makeResult -------------------------------------------------------------

static void makeResult_guardsMissingSpecResult() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = nullptr;
  ctx->result = std::make_shared<Result>(vmap());
  ASSERT_EQ(errCodeOf([&] { utility->makeResult(ctx); }), std::string("result_no_spec"),
            "expected result_no_spec");

  ctx = plCtx(client, utility, Value::undef());
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  ctx->result = nullptr;
  ASSERT_EQ(errCodeOf([&] { utility->makeResult(ctx); }), std::string("result_no_result"),
            "expected result_no_result");
}

static void makeResult_leavesTheEntitiesOfAListToTheOperation() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  auto counter = std::make_shared<int>(0);
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->op = std::make_shared<Operation>(vmap({{"entity", Value("x")}, {"name", Value("list")}}));
  auto pl = std::make_shared<PlEntity>("x", counter);
  ctx->entity = pl.get();
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  Value resdata = vlist({fhMap({{"a", Value(1)}}), fhMap({{"a", Value(2)}})});
  ctx->result = std::make_shared<Result>(vmap({{"resdata", resdata}}));

  ResultPtr result = utility->makeResult(ctx);
  ASSERT_TRUE(result->resdata.is_list(), "expected list resdata");
  ASSERT_EQ((int)result->resdata.as_list()->size(), 2, "expected the 2 records");
  ASSERT_EQ(*counter, 0, "expected no data() call");
}

static void makeResult_emptyListYieldsEmptyResdata() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  auto counter = std::make_shared<int>(0);
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->op = std::make_shared<Operation>(vmap({{"entity", Value("x")}, {"name", Value("list")}}));
  auto pl = std::make_shared<PlEntity>("x", counter);
  ctx->entity = pl.get();
  ctx->spec = std::make_shared<Spec>(stepSpecMap());
  ctx->result = std::make_shared<Result>(vmap({{"resdata", vlist()}}));

  ResultPtr result = utility->makeResult(ctx);
  ASSERT_TRUE(result->resdata.is_list(), "expected list resdata");
  ASSERT_EQ((int)result->resdata.as_list()->size(), 0, "expected empty resdata");
}

// --- makeRequest ------------------------------------------------------------

static SpecPtr reqSpec() {
  return std::make_shared<Spec>(vmap({
      {"base", Value("http://h")},
      {"path", Value("a")},
      {"method", Value("GET")},
      {"headers", vmap()},
      {"step", Value("s")}}));
}

static void makeRequest_guardsMissingSpec() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  utility->fetcher = [](CtxPtr, const std::string&, const Value&) -> Value {
    return fhResponse(200, Value(nullptr), Value::undef());
  };

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = nullptr;
  ASSERT_EQ(errCodeOf([&] { utility->makeRequest(ctx); }), std::string("request_no_spec"),
            "expected request_no_spec");
}

static void makeRequest_transportErrorCarriedOnResponse() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  utility->fetcher = [](CtxPtr ctx, const std::string&, const Value&) -> Value {
    throw ctx->makeError("boom", "boom");
  };

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = reqSpec();
  ResponsePtr resp = utility->makeRequest(ctx);
  ASSERT_NOTNULL(resp->err, "expected transport error carried");
  ASSERT_EQ(fhErrCode(resp->err), std::string("boom"), "expected boom code");
}

static void makeRequest_nilTransportResultBecomesResponseError() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  utility->fetcher = [](CtxPtr, const std::string&, const Value&) -> Value { return Value::undef(); };

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = reqSpec();
  ResponsePtr resp = utility->makeRequest(ctx);
  ASSERT_NOTNULL(resp->err, "expected response error for nil transport result");
}

static void makeRequest_normalTransportResponseWrapped() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  utility->fetcher = [](CtxPtr, const std::string&, const Value&) -> Value {
    return fhResponse(200, fhMap({{"a", Value(1)}}), Value::undef());
  };

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = reqSpec();
  ResponsePtr resp = utility->makeRequest(ctx);
  ASSERT_EQ(resp->status, 200, "expected status 200");
}

static void makeRequest_recordsFetchdefToCtrlExplain() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  utility->fetcher = [](CtxPtr, const std::string&, const Value&) -> Value {
    return fhResponse(200, Value(nullptr), Value::undef());
  };

  CtxPtr ctx = plCtx(client, utility, fhMap({{"explain", vmap()}}));
  ctx->spec = reqSpec();
  utility->makeRequest(ctx);
  ASSERT_NOVAL(getp(ctx->ctrl->explain, "fetchdef"), "expected explain.fetchdef recorded");
}

// The call's own headers, or else the client's.
static Value ownHeaders(const Value& call = Value::undef()) {
  return call.is_map() ? Struct::clone(call) : vmap({{"content-type", Value("application/json")}});
}

// The point is what the generated config holds for an update whose definition
// declares no body.
static std::shared_ptr<Spec> undeclaredBodySpec(const Value& data, const Value& call = Value::undef()) {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  auto arg = [](const char* kind, const char* name, const char* orig) {
    return vlist({vmap({{"name", Value(name)}, {"orig", Value(orig)}, {"kind", Value(kind)}})});
  };
  ctx->op = std::make_shared<Operation>(vmap({{"name", Value("update")}, {"input", Value("data")}}));
  ctx->point = vmap({
    {"method", Value("PUT")}, {"parts", vlist({Value("thing"), Value("{id}"), Value("seen")})},
    {"params", vlist({Value("id")})},
    {"args", vmap({{"params", arg("param", "id", "id")}, {"header", arg("header", "trace", "X-Trace")},
                   {"query", arg("query", "full", "full")}, {"path", vlist({vmap({{"name", Value("id")}})})}})},
    {"transform", vmap({{"req", Value("`reqdata`")}, {"res", Value("`body`")}})},
    {"body", vmap({{"kind", Value("none")}})}});
  ctx->reqdata = data;
  ctx->ctrl->headers = call;
  ctx->spec = reqSpec();
  ctx->spec->method = "PUT";
  ctx->spec->headers = ownHeaders(call);
  ctx->spec->params = utility->prepareParams(ctx);
  ctx->spec->body = utility->prepareBody(ctx);
  utility->makeFetchDef(ctx);
  return ctx->spec;
}

static void prepareBody_undeclaredSendsTheArgumentsWithoutOne() {
  auto spec = undeclaredBodySpec(vmap({{"id", Value("t1")}, {"trace", Value("a1")}, {"full", Value(true)}}));
  ASSERT_TRUE(spec->body.is_undef(), "no body for the arguments alone");
  ASSERT_EQ_VAL(spec->headers, vmap(), "no content type without a body");
  ASSERT_EQ_VAL(spec->params, vmap({{"id", Value("t1")}}), "the path is filled all the same");
}

static void prepareBody_withoutOneTheContentTypeACallPassesItselfStays() {
  Value own = vmap({{"Content-Type", Value("text/plain")}});
  auto spec = undeclaredBodySpec(vmap({{"id", Value("t1")}}), own);
  ASSERT_TRUE(spec->body.is_undef(), "no body for a content type alone");
  ASSERT_EQ_VAL(spec->headers, own, "the call's own content type stays");
}

static void prepareBody_undeclaredIsSentForANameBeyondTheArguments() {
  auto spec = undeclaredBodySpec(vmap({{"id", Value("t1")}, {"trace", Value("a1")}, {"note", Value("n")}}));
  ASSERT_EQ_VAL(spec->body, vmap({{"note", Value("n")}}), "a name beyond the arguments is sent");
  ASSERT_EQ_VAL(spec->headers, vmap({{"content-type", Value("application/json")}}),
                "a body keeps its content type");
}

static Value sentHeaders(const std::string& method, const Value& body = Value::undef(),
                         const Value& call = Value::undef(), const BodyPlanPtr& plan = nullptr) {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->ctrl->headers = call;
  ctx->spec = reqSpec();
  ctx->spec->method = method;
  ctx->spec->body = body;
  ctx->spec->plan = plan;
  ctx->spec->headers = ownHeaders(call);
  return getp(utility->makeFetchDef(ctx), "headers");
}

static void makeFetchDef_writeOrDeleteWithoutABodyStatesNoContentType() {
  for (const std::string method : {"POST", "PUT", "PATCH", "DELETE"}) {
    ASSERT_EQ_VAL(sentHeaders(method), vmap(), "a " + method + " without a body states no content type");
  }
}

static void makeFetchDef_deleteWithoutABodyKeepsTheContentTypeItsCallPasses() {
  Value own = vmap({{"Content-Type", Value("text/plain")}});
  ASSERT_EQ_VAL(sentHeaders("DELETE", Value::undef(), own), own,
                "a DELETE without a body keeps the content type its call passes");
}

static void makeFetchDef_deleteWithABodyKeepsThatOfTheClientAsAGetOrAHeadDoesWithoutOne() {
  auto plan = std::make_shared<BodyPlan>();
  plan->addBytes("x");
  ASSERT_EQ_VAL(sentHeaders("DELETE", vmap({{"x", Value(1)}})), ownHeaders(), "a DELETE with a body keeps it");
  ASSERT_EQ_VAL(getp(sentHeaders("DELETE", Value::undef(), Value::undef(), plan), "content-type"),
                Value("application/json"), "a DELETE with a streamed body keeps it");
  ASSERT_EQ_VAL(sentHeaders("GET"), ownHeaders(), "a GET without a body keeps it");
  ASSERT_EQ_VAL(sentHeaders("HEAD"), ownHeaders(), "a HEAD without a body keeps it");
}

// With no origin in the base, a path that starts with // names a host.
static void makeUrl_followedLinkIsSentAsWrittenAndNamesNoHost() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  const std::vector<std::vector<std::string>> cases = {
    {"http://h", "/v1//a", "http://h/v1//a"},
    {"http://h", "//other.test/a", "http://h//other.test/a"},
    {"", "//other.test/a", "/other.test/a"},
  };
  for (const auto& c : cases) {
    CtxPtr ctx = plCtx(client, utility, Value::undef());
    ctx->spec = std::make_shared<Spec>(fhMap({{"base", Value(c[0])}, {"path", Value(c[1])}}));
    ctx->spec->followed = true;
    ctx->result = std::make_shared<Result>(vmap());
    ASSERT_EQ(utility->makeUrl(ctx), c[2], "a followed link is sent as written, and names no host");
  }
}

static void makeUrl_theParametersFollowTheQueryAPathHolds() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  auto asked = [&](const std::string& path, const Value& query) -> std::string {
    CtxPtr ctx = plCtx(client, utility, Value::undef());
    ctx->spec = std::make_shared<Spec>(fhMap({{"base", Value("http://h")}, {"path", Value(path)},
      {"params", fhMap({{"id", Value("u1")}})}, {"query", query}}));
    ctx->spec->authquery.push_back("api_key");
    ctx->result = std::make_shared<Result>(vmap());
    std::string url;
    std::string code = errCodeOf([&] { url = utility->makeUrl(ctx); });
    ASSERT_TRUE(getp(ctx->result->resmatch, "api_key").is_undef(), "no credential in the match of " + path);
    return code.empty() ? url : code;
  };
  Value size = fhMap({{"size", Value(static_cast<int64_t>(5))}});
  ASSERT_EQ(asked("/x?page=2", vmap()), "http://h/x?page=2", "the path's own query");
  ASSERT_EQ(asked("/x?page=2", size), "http://h/x?page=2&size=5", "a parameter follows it");
  ASSERT_EQ(asked("/x?page=2", fhMap({{"api_key", Value("KEY01")}})), "http://h/x?page=2&api_key=KEY01",
    "a credential follows it");
  ASSERT_EQ(asked("/x?page=2#top", size), "http://h/x?page=2&size=5#top", "the fragment ends the URL");
  ASSERT_EQ(asked("/x?", size), "http://h/x?size=5", "an empty query");
  ASSERT_EQ(asked("/x/?next=https://a/b", vmap()), "http://h/x/?next=https://a/b", "a URL in the query");
  ASSERT_EQ(asked("/x/{id}?user={id}", vmap()), "http://h/x/u1?user=u1", "a placeholder in the query");
  ASSERT_EQ(asked("/x?user={name}", vmap()), "url_param_missing", "a placeholder left in the query");
  Value nulls = fhMap({{"m", fhMap({{"a", Value(1)}, {"b", Value(nullptr)}})},
    {"q", vlist({Value("a"), Value(nullptr), Value("b")})}});
  ASSERT_EQ(asked("/x", nulls), "http://h/x?a=1&b=&q=a&q=&q=b", "a null in a map or a list of the query");
}

static void makeUrl_aListOrAMapInAPathGoesOutInTheSimpleStyleAndAnEmptyOneFillsNothing() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  auto asked = [&](const Value& id) -> std::string {
    CtxPtr ctx = plCtx(client, utility, Value::undef());
    ctx->spec = std::make_shared<Spec>(fhMap({{"base", Value("http://h")}, {"path", Value("/x/{id}")},
      {"params", fhMap({{"id", id}})}}));
    ctx->result = std::make_shared<Result>(vmap());
    std::string url;
    std::string code = errCodeOf([&] { url = utility->makeUrl(ctx); });
    return code.empty() ? url : code;
  };
  Value map = fhMap({{"r", Value(1)}, {"g", Value(true)}, {"n", Value(nullptr)}});
  ASSERT_EQ(asked(vlist({Value("a"), Value("b c")})), "http://h/x/a,b%20c", "a list's items");
  ASSERT_EQ(asked(map), "http://h/x/g,true,r,1", "a map's names and values, without a null one");
  ASSERT_EQ(asked(Value("a,b")), "http://h/x/a%2Cb", "a text's own comma is escaped");
  ASSERT_EQ(asked(vlist({})), "url_param_missing", "an empty list fills nothing");
}

// The one argument a point declares, named q.
static Value plPoint(const std::string& kind, const std::vector<std::pair<std::string, Value>>& more = {}) {
  Value own = vmap({{"name", Value("q")}, {"orig", Value("q")}});
  for (const auto& [name, val] : more) map_put(own, name, val);
  return vmap({{"args", vmap({{kind, vlist({own})}})}});
}

// The path and the query of a request, which hold a value each.
static std::string plUrl(const Value& id, const Value& val, const Value& point) {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->point = point;
  ctx->spec = std::make_shared<Spec>(fhMap({{"base", Value("http://h")}, {"path", Value("/x/{id}")},
    {"params", fhMap({{"id", id}})}, {"query", fhMap({{"q", val}})}}));
  ctx->result = std::make_shared<Result>(vmap());
  return utility->makeUrl(ctx).substr(std::string("http://h/x/").size());
}

static std::string plAsked(const Value& val, const Value& point = Value::undef()) { return plUrl(val, val, point); }

static std::string plQuery(const Value& val, const std::string& style, const Value& explode = Value::undef()) {
  const std::string sent = plUrl(Value(1), val, plPoint("query", {{"style", Value(style)}, {"explode", explode}}));
  return std::string::npos == sent.find('?') ? "" : sent.substr(sent.find('?') + 1);
}

static void aListOrAMapInsideAnotherGoesOutAsItsJsonText() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  const std::string text = "{\"t\":\"a\\\"b, c\",\"n\":null,\"d\":[1,2.5]}";
  // The items of the simple style, then the names of the form style.
  const std::vector<std::tuple<std::string, std::vector<std::string>, std::vector<std::string>>> cases = {
    {"{\"a\":{\"b\":1}}", {"a", "{\"b\":1}"}, {"a"}},
    {"[{\"a\":1},2]", {"{\"a\":1}", "2"}, {"q", "q"}},
    {"[[1,2],[3]]", {"[1,2]", "[3]"}, {"q", "q"}},
    {"{\"a\":[1,2]}", {"a", "[1,2]"}, {"a"}},
    {"[[],{}]", {"[]", "{}"}, {"q", "q"}},
    {"[" + text + "]", {text}, {"q"}},
  };
  for (const auto& [json, items, names] : cases) {
    const Value val = vs::parse_json(json);
    std::string path, header, query, cookie;
    for (size_t i = 0; i < items.size(); i++) {
      path += (0 == i ? "" : ",") + vs::escurl(Value(items[i]));
      header += (0 == i ? "" : ",") + items[i];
    }
    for (size_t i = 0; i < names.size(); i++) {
      const std::string pair = names[i] + "=" + vs::escurl(Value(items[items.size() - names.size() + i]));
      query += (0 == i ? "?" : "&") + pair;
      cookie += (0 == i ? "" : "; ") + pair;
    }
    ASSERT_EQ(plAsked(val), path + query, "in a URL: " + json);
    CtxPtr ctx = plCtx(client, utility, Value::undef());
    ctx->point = plPoint("cookie");
    ctx->reqmatch = vmap({{"q", val}});
    ctx->ctrl->headers = vmap({{"x-a", val}});
    const Value headers = utility->prepareHeaders(ctx);
    ASSERT_EQ_VAL(getp(headers, "x-a"), Value(header), "in a header: " + json);
    ASSERT_EQ_VAL(getp(headers, "cookie"), Value(cookie), "in a cookie: " + json);
  }
}

static void aListOrAMapInsideAnotherGoesOutSoUnderEachStyleOfAQuery() {
  const Value names = vs::parse_json("{\"a\":{\"b\":1},\"c\":[1,2]}");
  const Value items = vs::parse_json("[{\"b\":1},[1,2],3]");
  const std::string one = "%7B%22b%22%3A1%7D", two = "%5B1%2C2%5D";
  ASSERT_EQ(plQuery(names, "form"), "a=" + one + "&c=" + two, "a map");
  ASSERT_EQ(plQuery(names, "form", Value(false)), "q=a," + one + ",c," + two, "a map in one parameter");
  const std::vector<std::pair<std::string, std::string>> delimiters = {
    {"form", ","}, {"spaceDelimited", "%20"}, {"pipeDelimited", "%7C"}, {"tabDelimited", "%09"},
  };
  for (const auto& [style, delimiter] : delimiters) {
    ASSERT_EQ(plQuery(items, style, Value(false)), "q=" + one + delimiter + two + delimiter + "3", style);
  }
}

static void underDeepObjectAListOfPlainValuesInAMapIsItsItems() {
  const std::vector<std::pair<std::string, std::string>> cases = {
    {"[500,1000]", "500,1000"}, {"[\"Brand\",\"a, b\"]", "Brand,a, b"}, {"[1,null,true]", "1,true"}, {"null", ""},
  };
  for (const auto& [val, text] : cases) {
    ASSERT_EQ(plQuery(vs::parse_json("{\"a\":" + val + ",\"z\":1}"), "deepObject"),
      "q%5Ba%5D=" + vs::escurl(Value(text)) + "&q%5Bz%5D=1", "a name that holds " + val);
  }
  for (const std::string none : {"[]", "[null]"}) {
    ASSERT_EQ(plQuery(vs::parse_json("{\"a\":" + none + ",\"z\":1}"), "deepObject"), "q%5Bz%5D=1", none);
  }
}

// The body that sends one field under deepObject, or an error's code.
static std::string plBody(const std::string& kind, const Value& val) {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  const Value field = vmap({{"name", Value("q")}, {"style", Value("deepObject")}});
  ctx->op = std::make_shared<Operation>(vmap({{"name", Value("create")}, {"input", Value("data")}}));
  ctx->point = vmap({{"transform", vmap({{"req", Value("`reqdata`")}, {"res", Value("`body`")}})},
    {"body", vmap({{"kind", Value(kind)}, {"fields", vlist({field})}})}});
  ctx->reqdata = vmap({{"q", val}});
  std::string body;
  const std::string code = errCodeOf([&] { body = utility->prepareBody(ctx).as_string(); });
  return code.empty() ? body : code;
}

// The names and the values of some pairs.
static std::vector<std::pair<std::string, std::string>> plPairs(const std::string& text) {
  std::vector<std::pair<std::string, std::string>> out;
  std::istringstream in(text);
  for (std::string pair; std::getline(in, pair, '&');) {
    out.emplace_back(pair.substr(0, pair.find('=')), pair.substr(pair.find('=') + 1));
  }
  return out;
}

static void underDeepObjectAListOrAMapGoesOutInBrackets() {
  // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
  const std::vector<std::vector<std::string>> cases = {
    {"\"x y\"", "q=x y"},
    {"{\"b\":1,\"c d\":\"x y\"}", "q[b]=1&q[c d]=x y"},
    {"{\"b\":{\"d\":{\"e\":true},\"c\":2}}", "q[b][d][e]=true&q[b][c]=2"},
    {"[\"x y\",2,false]", "q[]=x y&q[]=2&q[]=false"},
    {"[{\"b\":\"p\",\"c\":2},{\"b\":\"r\"}]", "q[0][b]=p&q[0][c]=2&q[1][b]=r"},
    {"[1,{\"b\":2},\"c\"]", "q[0]=1&q[1][b]=2&q[2]=c"},
    {"[[1,2],[3]]", "q[0][]=1&q[0][]=2&q[1][]=3"},
    {"{\"b\":[1,\"x y\"]}", "q[b][]=1&q[b][]=x y", "q[b]=1,x y"},
    {"{\"b\":{\"c\":[1,2]}}", "q[b][c][]=1&q[b][c][]=2"},
    {"{\"b\":[{\"c\":1,\"d\":[2,3]},4]}", "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4"},
    {"{\"b\":[[1],2]}", "q[b][0][]=1&q[b][1]=2"},
    {"[null,1]", "q[]=1"},
    {"[null,{\"b\":1,\"c\":null}]", "q[1][b]=1"},
    {"{\"b\":null,\"c\":{\"d\":null},\"e\":[null]}", "", "q[b]="},
    {"{}", ""}, {"[]", ""}, {"{\"b\":{},\"c\":[],\"d\":[{}]}", ""},
    {"{\"b\":\"\",\"c\":[\"\"]}", "q[b]=&q[c][]=", "q[b]=&q[c]="},
    {"{\"b\":2.50,\"c\":[{\"d\":9007199254740993}]}", "q[b]=2.5&q[c][0][d]=9007199254740993"},
  };
  auto escaped = [](const std::string& pairs, const std::string& space) {
    std::string out;
    for (const auto& pair : plPairs(pairs)) {
      out += (out.empty() ? "" : "&") + vs::escurl(Value(pair.first)) + "=" + vs::escurl(Value(pair.second));
    }
    return replace_all(out, "%20", space);
  };
  for (const auto& row : cases) {
    const Value val = vs::parse_json(row[0]);
    for (const Value& explode : {Value::undef(), Value(false)}) {
      ASSERT_EQ(plQuery(val, "deepObject", explode), escaped(row.back(), "%20"), "a query for " + row[0]);
    }
    const std::string form = plBody("form", val);
    if ("body_codec_missing" != form) ASSERT_EQ(form, escaped(row[1], "+"), "a form for " + row[0]);
    const std::string body = plBody("multipart", val);
    if ("body_codec_missing" == body) continue;
    const std::string edge = body.substr(0, body.find('\r') - (row[1].empty() ? 2 : 0));
    std::string parts;
    for (const auto& pair : plPairs(row[1])) {
      parts += edge + "\r\nContent-Disposition: form-data; name=\"" + pair.first + "\"\r\n\r\n" + pair.second + "\r\n";
    }
    ASSERT_EQ(body, parts + edge + "--\r\n", "a multipart body for " + row[0]);
  }
}

static void prepareHeaders_aHeaderGoesOutAsTextWhateverTheCallGives() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  auto sent = [&](const Value& call) -> Value {
    CtxPtr ctx = plCtx(client, utility, Value::undef());
    Value tags = vmap({{"name", Value("tags")}, {"orig", Value("X-Tags")}, {"kind", Value("header")}});
    ctx->point = vmap({{"args", vmap({{"header", vlist({tags})}})}});
    ctx->reqmatch = vmap({{"tags", vlist({Value("a"), Value(1)})}});
    ctx->ctrl->headers = call;
    return utility->prepareHeaders(ctx);
  };
  const std::vector<std::pair<Value, std::string>> texts = {
    {Value(5), "5"}, {Value(2.5), "2.5"}, {Value(false), "false"}, {vlist({Value("a"), Value(1)}), "a,1"},
    {vmap({{"a", Value(1)}}), "a,1"},
  };
  for (const auto& [given, text] : texts) {
    ASSERT_EQ_VAL(getp(sent(vmap({{"X-A", given}})), "X-A"), Value(text), "a header sent as " + text);
  }
  Value out = sent(vmap({{"Cookie", vlist({Value("a=1"), Value("b=2")})}}));
  ASSERT_EQ_VAL(getp(out, "Cookie"), Value("a=1; b=2"), "the cookies of a list");
  ASSERT_EQ_VAL(getp(out, "x-tags"), Value("a,1"), "a declared header's list");
}

static void aNumberGoesOutAsJavaScriptWritesIt() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  const std::vector<std::pair<Value, std::string>> texts = {
    {Value(12345678.9), "12345678.9"}, {Value(0.0005), "0.0005"}, {Value(0.00005), "0.00005"},
    {Value(0.000001), "0.000001"}, {Value(0.0000005), "5e-7"}, {Value(-0.0000000015), "-1.5e-9"},
    {Value(1767225600.123456), "1767225600.123456"}, {Value(0.1 + 0.2), "0.30000000000000004"},
    {Value(2.0), "2"}, {Value(-0.0), "0"}, {Value(1e20), "100000000000000000000"},
    {Value(123456789012345683968.0), "123456789012345680000"}, {Value(1e21), "1e+21"},
    {Value(1.5e300), "1.5e+300"}, {Value(int64_t{9007199254740993}), "9007199254740993"},
  };
  for (const auto& [given, text] : texts) {
    const std::string sent = Struct::escurl(Value(text));
    CtxPtr ctx = plCtx(client, utility, Value::undef());
    ctx->spec = std::make_shared<Spec>(fhMap({{"base", Value("http://h")}, {"path", Value("/x/{id}")},
      {"params", fhMap({{"id", given}})}, {"query", fhMap({{"q", vlist({given, Value(1)})}})}}));
    ctx->result = std::make_shared<Result>(vmap());
    ASSERT_EQ(utility->makeUrl(ctx), "http://h/x/" + sent + "?q=" + sent + "&q=1", "a number in the URL");

    ctx = plCtx(client, utility, Value::undef());
    Value sid = vmap({{"name", Value("sid")}, {"orig", Value("sid")}, {"kind", Value("cookie")}});
    ctx->point = vmap({{"args", vmap({{"cookie", vlist({sid})}})}});
    ctx->reqmatch = vmap({{"sid", given}});
    ctx->ctrl->headers = vmap({{"x-a", given}});
    Value headers = utility->prepareHeaders(ctx);
    ASSERT_EQ_VAL(getp(headers, "x-a"), Value(text), "a number in a header");
    ASSERT_EQ_VAL(getp(headers, "cookie"), Value("sid=" + sent), "a number in a cookie");
    ASSERT_EQ(util::itemText(given), text, "a number in a form");
  }
}

static void done_cleanedExplainKeepsTheBodySizeNeverASensitiveField() {
  const std::string field = "CANARY-PW-j4k8m2n6p0";
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  auto sent = std::make_shared<Value>(Value::undef());
  utility->fetcher = [sent](CtxPtr, const std::string&, const Value& fetchdef) -> Value {
    *sent = getp(fetchdef, "body");
    return fhResponse(200, Value(nullptr), Value::undef());
  };
  CtxPtr ctx = plCtx(client, utility, fhMap({{"explain", vmap()}}));
  ctx->spec = reqSpec();
  ctx->spec->method = "POST";
  ctx->spec->body = fhMap({{"password", Value(field)}, {"title", Value("t")}});
  utility->makeRequest(ctx);
  map_put(ctx->ctrl->explain, "spec", ctx->spec->toValue());
  ctx->result = std::make_shared<Result>(vmap({{"ok", Value(true)}}));
  utility->done(ctx);
  ASSERT_TRUE(sent->is_string() && sent->as_string().find(field) != std::string::npos,
    "expected the transport to be handed the field");
  if (!sent->is_string()) return;
  std::string text = vs::jsonify(ctx->ctrl->explain, 0);
  ASSERT_TRUE(text.find(field) == std::string::npos, "the explain record carries the field: " + text);
  Value fetchdef = getp(ctx->ctrl->explain, "fetchdef");
  Value size = getp(fetchdef, "bodySize");
  ASSERT_TRUE(size.is_number() && size.as_int() == (int64_t)sent->as_string().size(),
    "expected the size of the body sent");
  ASSERT_TRUE(getp(fetchdef, "body").is_undef(), "expected no body in the fetch definition");
  ASSERT_EQ_VAL(getp(fetchdef, "method"), Value("POST"), "expected the fetch definition's method");
}

// --- done / makeError -------------------------------------------------------

static void done_returnsResdataOnSuccess() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->result = std::make_shared<Result>(vmap({{"ok", Value(true)}, {"resdata", fhMap({{"id", Value("i1")}})}}));
  Value out = utility->done(ctx);
  ASSERT_TRUE(out.is_map(), "expected resdata");
  ASSERT_EQ_VAL(getp(out, "id"), Value("i1"), "expected id i1");
}

static void done_errorsWhenNotOk() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->result = std::make_shared<Result>(vmap({{"ok", Value(false)}}));
  ASSERT_TRUE(threw([&] { utility->done(ctx); }), "expected an error when result not ok");
}

static void makeError_returnsResdataWhenThrowFalse() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->ctrl->throwing = Value(false);
  ctx->result = std::make_shared<Result>(vmap({{"ok", Value(false)}, {"resdata", Value("fallback")}}));
  Value out = utility->makeError(ctx, ctx->makeError("test_code", "test message"));
  ASSERT_EQ_VAL(out, Value("fallback"), "expected fallback");
}

static void makeError_recordsToCtrlExplain() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();

  CtxPtr ctx = plCtx(client, utility, fhMap({{"explain", vmap()}}));
  ctx->ctrl->throwing = Value(false);
  ctx->result = std::make_shared<Result>(vmap({{"ok", Value(false)}}));
  utility->makeError(ctx, ctx->makeError("x", "x"));
  ASSERT_NOVAL(getp(ctx->ctrl->explain, "err"), "expected explain.err recorded");
}

// --- featureAdd -------------------------------------------------------------

static std::shared_ptr<BaseFeature> named(const std::string& nm) {
  auto f = std::make_shared<BaseFeature>();
  f->name = nm;
  return f;
}

static std::string names(std::shared_ptr<ProjectNameSDK> client) {
  std::string out;
  for (size_t i = 0; i < client->features.size(); i++) {
    if (i > 0) out += ",";
    out += client->features[i]->getName();
  }
  return out;
}

static void featureAdd_appendsByDefault() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  int start = (int)client->features.size();
  auto f = std::make_shared<BaseFeature>();
  utility->featureAdd(ctx, f);
  ASSERT_EQ((int)client->features.size(), start + 1, "expected one more feature");
  ASSERT_TRUE(client->features.back().get() == f.get(), "expected the feature appended last");
}

static void featureAdd_orderingBeforeAfterReplace() {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  client->features.clear();

  utility->featureAdd(ctx, named("a"));
  utility->featureAdd(ctx, named("b"));
  ASSERT_EQ(names(client), std::string("a,b"), "setup");

  auto before = named("z1");
  before->addOpts = fhMap({{"__before__", Value("b")}});
  utility->featureAdd(ctx, before);
  ASSERT_EQ(names(client), std::string("a,z1,b"), "__before__");

  auto after = named("z2");
  after->addOpts = fhMap({{"__after__", Value("a")}});
  utility->featureAdd(ctx, after);
  ASSERT_EQ(names(client), std::string("a,z2,z1,b"), "__after__");

  auto repl = named("z3");
  repl->addOpts = fhMap({{"__replace__", Value("z1")}});
  utility->featureAdd(ctx, repl);
  ASSERT_EQ(names(client), std::string("a,z2,z3,b"), "__replace__");

  auto miss = named("z4");
  miss->addOpts = fhMap({{"__before__", Value("missing")}});
  utility->featureAdd(ctx, miss);
  ASSERT_EQ(names(client), std::string("a,z2,z3,b,z4"), "fallback append");
}

// --- prepareAuth ------------------------------------------------------------

static SpecPtr authSpec(const Value& headers) {
  return std::make_shared<Spec>(vmap({
      {"headers", headers.is_map() ? headers : vmap()},
      {"step", Value("s")}}));
}

// The scheme the cases run on: the client's own, the first where its options
// name none, or where it signs, the one keyed pins in its place; undef where
// none.
static Value plScheme() {
  Value given = sdktest::keyed(vmap(), sdktest::PLACING);
  if (given.is_undef()) return Value::undef();
  Value scheme = sdktest::schemeOf(given);
  return scheme.is_map() ? scheme : sdktest::primary();
}

// The name of the scheme keyed pins where a client of the primary signs.
static Value plPinned() {
  Value given = sdktest::keyed(vmap(), sdktest::PLACING);
  return given.is_undef() ? Value::undef() : util::optionWalk(given, sdktest::pathOf("auth.scheme"));
}

// The probe's credential, on the scheme the cases run on.
static AuthCredential plCredential() { return authCredential(plPinned()); }

// The scheme the cases run on decides what goes out: a key or a token as it
// is, HTTP Basic the user and password joined and base64-encoded (RFC 7617).
static bool plBasic() { return "basic" == as_str(getp(plScheme(), "kind")); }

// What a credential of key and pass is sent as.
static std::string plSent(const std::string& key, const std::string& pass) {
  return plBasic() ? util::cleanBase64(key + ":" + pass) : key;
}

// Options giving the first scheme's slots key and pass, beside these auth
// options, moved to the scheme keyed pins where a client of the first signs.
static Value plOpts(const char* key, const char* pass, const Value& auth) {
  Value opts = sdktest::credential(key, pass);
  if (auth.is_map()) map_put(opts, "auth", auth);
  Value pinned = sdktest::keyed(opts, sdktest::PLACING);
  return pinned.is_undef() ? opts : pinned;
}

static Value plAuth(const std::string& prefix) { return fhMap({{"prefix", Value(prefix)}}); }

// prepareAuth over a fresh spec, seeded with a stale credential where asked.
static Value plPlaced(const Value& sdkopts, const AuthCredential& cred, bool seed) {
  auto client = plClient(sdkopts);
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = seed ? authSeed(cred) : authSpec(Value::undef());
  utility->prepareAuth(ctx);
  return authActual(ctx->spec, cred);
}

// Where no credential is placed, what holds the scheme's name is the caller's and goes out.
static void plLeft(const Value& sdkopts, const AuthCredential& cred, const std::string& what) {
  Value left = cred.name.empty() ? Value::undef() : Value(cred.pair + "stale");
  ASSERT_EQ_VAL(plPlaced(sdkopts, cred, true), left, what);
}

static void prepareAuth_guardsMissingSpec() {
  auto client = plClient(sdktest::credential("K"));
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = nullptr;
  ASSERT_EQ(errCodeOf([&] { utility->prepareAuth(ctx); }), std::string("auth_no_spec"),
            "expected auth_no_spec");
}

static void prepareAuth_credentialWithPrefixSpaceJoined() {
  auto cred = plCredential();
  ASSERT_EQ_VAL(plPlaced(plOpts("K", nullptr, plAuth("Bearer")), cred, false),
                authExpected(cred, "Bearer", plSent("K", "")), "credential with prefix");
}

static void prepareAuth_rawCredentialEmptyPrefixAsIs() {
  auto cred = plCredential();
  ASSERT_EQ_VAL(plPlaced(plOpts("K", nullptr, plAuth("")), cred, false),
                authExpected(cred, "", plSent("K", "")), "raw credential");
}

static void prepareAuth_emptyCredentialPlacesNone() {
  plLeft(plOpts("", nullptr, plAuth("Bearer")), plCredential(), "an empty credential places none");
}

static void prepareAuth_switchedOffPlacesNoCredential() {
  plLeft(plOpts("K", nullptr, fhMap({{"active", Value(false)}})), plCredential(),
         "auth switched off places no credential");
}

static void prepareAuth_missingCredentialPlacesNone() {
  auto cred = plCredential();
  Value sdkopts = plOpts(nullptr, nullptr, plAuth("Bearer"));
  auto client = plClient(sdkopts);
  Value options = client->options();
  for (const std::string& id : sdktest::slotIds(plScheme())) {
    Value held = util::optionWalk(options, sdktest::pathOf(id));
    if (held.is_string() && !held.as_string().empty()) {
      std::cout << "  skip: this SDK's config sets a credential\n";
      return;
    }
  }
  plLeft(sdkopts, cred, "a missing credential places none");
}

// A header's name has no case, the header that holds the cookies included; a
// cookie's and a query parameter's name has one. A query argument gives way.
static void prepareAuth_replacesTheCallersAndWhatACallPassesStays() {
  const AuthCredential cred = plCredential();
  if (cred.name.empty()) return;
  const bool query = "query" == cred.bag, cookie = !cred.pair.empty();
  const std::string name = cookie ? cred.pair.substr(0, cred.pair.size() - 1) : cred.name;
  std::string other = name;
  for (auto& c : other) c = ascii::upper(c);
  if (other == name) other = sdktest::spellings(name)[0];
  auto bag = [&](const std::string& key, const std::string& own) {
    if (query) return vmap({{"other", Value("1")}, {other, Value("2")}, {name, Value(own)}});
    if (cookie) return vmap({{key, Value("other=1; " + other + "=2; " + name + "=" + own)}});
    return vmap({{"x-other", Value("1")}, {key, Value(own)}});
  };
  const Value seeded = bag(cookie ? "Cookie" : other, "stale");
  const Value wanted = bag(cookie ? "cookie" : name, plSent("K", ""));
  const Value arg = vmap({{"name", Value("own")}, {"orig", Value(name)}});
  for (const bool passes : {false, true}) {
    auto client = plClient(plOpts("K", nullptr, plAuth("")));
    UtilityPtr utility = client->getUtility();
    CtxPtr ctx = plCtx(client, utility, Value::undef());
    ctx->spec = authSpec(Value::undef());
    (query ? ctx->spec->query : ctx->spec->headers) = Struct::clone(seeded);
    ctx->point = vmap({{"args", vmap({{query ? "query" : cookie ? "cookie" : "header", vlist({arg})}})}});
    ctx->reqmatch = passes ? vmap({{"own", Value("stale")}}) : vmap();
    utility->prepareAuth(ctx);
    ASSERT_EQ_VAL(authBag(ctx->spec, cred), passes && !query ? seeded : wanted,
                  passes ? "what the call passes stays" : "the credential replaces the caller's");
  }
}

// HTTP Basic joins the user with a password, which may be empty (RFC 7617).
static void prepareAuth_basicSendsTheUserWithABlankPassword() {
  auto cred = plCredential();
  if (plBasic() && cred.name.empty()) {
    ASSERT_TRUE(false, "HTTP Basic: the scheme the cases run on is HTTP Basic, and the probe found no credential");
    return;
  }
  if (!plBasic() || "query" == cred.bag || !cred.pair.empty()) {
    std::cout << "  SKIP HTTP Basic: the scheme the cases run on is not HTTP Basic in a header\n";
    return;
  }
  const char* pairs[][3] = {{"K", "S", "K:S"}, {"K", nullptr, "K:"}, {"K", "", "K:"}};
  for (const auto& pair : pairs) {
    ASSERT_EQ_VAL(plPlaced(plOpts(pair[0], pair[1], plAuth("Basic")), cred, false),
                  Value("Basic " + util::cleanBase64(pair[2])), "HTTP Basic joins the user and the password");
  }
  plLeft(plOpts("", "S", plAuth("Basic")), cred, "HTTP Basic with no user places none");
}

// --- feature order (array form + test-first default) ------------------------

// The config declares each feature named here, and the server the options
// name: makeOptions refuses any other.
static CtxPtr featureOrderCtx(const Value& feature, Value* validated = nullptr) {
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  CtxSpec cs;
  cs.utility = utility;
  cs.options = sdktest::atPath(vmap({{"feature", feature}}));
  Value server = fhMap({{"name", util::optionWalk(cs.options, sdktest::pathOf("server.name"))},
    {"url", Value("https://order.example.test")}});
  cs.config = fhMap({{"options", vmap()}, {"servers", vlist({server})},
    {"feature", fhMap({{"cache", vmap()}, {"metrics", vmap()}, {"retry", vmap()}, {"test", vmap()}})}});
  CtxPtr ctx = utility->makeContext(cs, nullptr);
  Value options = utility->makeOptions(ctx);
  if (nullptr != validated) *validated = options;
  return ctx;
}

// Of the active ones, as the constructor reads it: an option filled in names
// its feature too.
static std::string orderJoin(const CtxPtr& ctx) {
  Value order = util::option(ctx, util::DERIVED().featureorder);
  std::string out;
  if (order.is_list()) {
    for (const auto& v : *order.as_list()) {
      if (!v.is_string() || !is_true(util::featureOption(ctx, v.as_string(), "active"))) continue;
      if (!out.empty()) out += ",";
      out += v.as_string();
    }
  }
  return out;
}

static void featureOrder_mapIsTestFirst() {
  CtxPtr ctx = featureOrderCtx(fhMap({
      {"metrics", fhMap({{"active", Value(true)}})},
      {"test", fhMap({{"active", Value(true)}})}}));
  ASSERT_EQ(orderJoin(ctx), std::string("test,metrics"), "map is test-first");
}

static void featureOrder_arrayIsExplicit() {
  Value validated;
  CtxPtr ctx = featureOrderCtx(vlist({
      fhMap({{"name", Value("metrics")}, {"active", Value(true)}}),
      fhMap({{"name", Value("test")}, {"active", Value(true)}})}), &validated);
  ASSERT_EQ(orderJoin(ctx), std::string("metrics,test"), "array is explicit");
  Value opts = sdktest::atHome(validated);
  // the list is normalized to a map for merge/init, opts preserved.
  ASSERT_TRUE(is_true(Struct::getpath(opts, {"feature", "metrics", "active"})),
              "metrics.active preserved");
  ASSERT_TRUE(is_true(Struct::getpath(opts, {"feature", "test", "active"})),
              "test.active preserved");
}

static void featureOrder_mapNoTestSorted() {
  CtxPtr ctx = featureOrderCtx(fhMap({
      {"retry", fhMap({{"active", Value(true)}})},
      {"cache", fhMap({{"active", Value(true)}})}}));
  ASSERT_EQ(orderJoin(ctx), std::string("cache,retry"), "map no-test sorted");
}

// --- makePoint: allow.op ---------------------------------------------------

static void makePoint_allowEntryMayNameAnAction() {
  Value plain = vmap({{"method", Value("GET")}, {"parts", vlist({Value("episode"), Value("{id}")})},
                      {"select", vmap({{"exist", vlist({Value("id")})}})}});
  Value audio = vmap({{"method", Value("GET")},
                      {"parts", vlist({Value("episode"), Value("{id}"), Value("audio")})},
                      {"select", vmap({{"exist", vlist({Value("id")})}, {"$action", Value("audio")}})}});
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  auto run = [&](const std::string& allow, const Value& reqmatch) {
    // A context built by hand reads its own options, not its client's table.
    CtxPtr ctx = plCtx(client, utility, Value::undef(),
                       sdktest::atPath(vmap({{"allow", vmap({{"op", vlist({Value(allow)})}})}})));
    ctx->optable = Value::undef();
    ctx->op = std::make_shared<Operation>(vmap({{"entity", Value("episode")}, {"name", Value("load")},
        {"input", Value("match")}, {"points", vlist({plain, audio})}}));
    ctx->reqmatch = reqmatch;
    ctx->match = vmap();
    return utility->makePoint(ctx);
  };
  auto point = [&](const std::string& allow, const Value& reqmatch) {
    try { return run(allow, reqmatch); } catch (const SdkErrorPtr&) { return Value::undef(); }
  };
  auto code = [&](const std::string& allow, const Value& reqmatch) {
    return errCodeOf([&]() { run(allow, reqmatch); });
  };
  Value AUDIO = vmap({{"$action", Value("audio")}, {"id", Value("e1")}});
  Value RECORD = vmap({{"id", Value("e1")}});

  ASSERT_EQ_VAL(point("episode.load:audio", AUDIO), audio, "allow episode.load:audio admits the action");
  ASSERT_EQ(code("episode.load:audio", RECORD), std::string("point_op_allow"),
            "allow episode.load:audio refuses the plain op");
  ASSERT_EQ_VAL(point("Episode.Load:AUDIO", AUDIO), audio, "allow matches any case");
  ASSERT_EQ(code("episode.load:video", AUDIO), std::string("point_op_allow"),
            "allow episode.load:video refuses audio");
  ASSERT_EQ_VAL(point("episode.load", AUDIO), audio, "allow episode.load admits its actions");
  ASSERT_EQ_VAL(point("load", AUDIO), audio, "allow load admits its actions");
  ASSERT_EQ_VAL(point("load", RECORD), plain, "allow load admits the plain op");
  ASSERT_EQ(code("list", RECORD), std::string("point_op_allow"), "allow list refuses load");

  std::string msg;
  try { run("episode.load:video", AUDIO); } catch (const SdkErrorPtr& e) { msg = e->msg; }
  ASSERT_TRUE(msg.find("Operation \"load:audio\"") != std::string::npos, "allow refusal names load:audio");
}

// --- an answer and its body --------------------------------------------------
// A transport may answer with its json alone, as one that parses by itself does.

struct PlAnswer {
  std::string name;
  Value more;
  std::function<Value()> json;
  // What an operation and a raw request make of it.
  std::string operation;
  std::string direct;
  // The calls of its json in two of each, without the cache and with it.
  int calls;
  int cached;
};

static std::string plOutcome(bool ok, const Value& body, const std::string& error) {
  return std::string(ok ? "ok " : "failed ") +
         (is_nullish(body) ? std::string("nothing") : vs::jsonify(body, 0)) + " " + error;
}

static std::string plOperate(std::shared_ptr<ProjectNameSDK> client) {
  UtilityPtr utility = client->getUtility();
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = reqSpec();
  utility->makeRequest(ctx);
  utility->makeResponse(ctx);
  return plOutcome(ctx->result->ok, ctx->result->body, fhErrCode(ctx->result->err));
}

// direct() gives a failure's message alone, whose end is the answer's detail.
static std::string plAsk(std::shared_ptr<ProjectNameSDK> client, const Value& status) {
  Value res = client->direct(vmap({{"path", Value("b")}}));
  ASSERT_EQ_VAL(getp(res, "status"), status, "the status of a raw request");
  std::string message = as_str(getp(getp(res, "err"), "message"));
  return plOutcome(Value(true) == getp(res, "ok"), getp(res, "data"), message.substr(0, message.find(" (")));
}

static void readAnswers(bool cached) {
  Value record = fhMap({{"id", Value("mock01")}});
  std::function<Value()> item = [record]() { return record; };
  std::function<Value()> fails = []() -> Value { throw std::runtime_error("[json.exception.parse_error.101]"); };
  std::function<Value()> cut = []() -> Value { throw std::runtime_error("cut off"); };
  std::string read = plOutcome(true, record, "");
  std::string none = plOutcome(true, Value::undef(), "");
  auto failed = [](const std::string& err) { return plOutcome(false, Value::undef(), err); };
  std::string refused = failed("request_status");
  std::vector<PlAnswer> answers = {
    {"one that names no body", vmap(), item, read, read, 4, 2},
    {"a null body", vmap({{"body", Value(nullptr)}}), item, none, none, 0, 0},
    {"a 204", vmap({{"status", Value(204)}}), item, none, none, 0, 0},
    {"no length", vmap({{"headers", vmap({{"Content-Length", Value("0")}})}}), item, none, none, 0, 0},
    {"a json that fails", vmap(), fails, failed("response_json_invalid"),
      failed("response: body is not valid JSON"), 4, 4},
    {"a body that is cut off", vmap(), cut, failed("response_body_read"),
      failed("response: body could not be read"), 4, 4},
    {"an HTTP failure", vmap({{"status", Value(500)}}), fails, refused, failed("request: 500: OK"), 4, 4},
    {"an HTTP failure that is cut off", vmap({{"status", Value(500)}}), cut, refused,
      failed("request: 500: OK"), 4, 4},
    {"an HTTP failure that names a body", vmap({{"status", Value(500)}, {"body", Value("x")}}), fails,
      refused, failed("request: 500: OK"), 4, 4},
  };
  for (const PlAnswer& answer : answers) {
    auto calls = std::make_shared<int>(0);
    vs::Injector json = [calls, answer](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
      (*calls)++;
      return answer.json();
    };
    vs::Injector fetch = [json, answer](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
      Value res = vmap({{"status", Value(200)}, {"statusText", Value("OK")}, {"headers", vmap()}, {"json", Value(json)}});
      for (const auto& kv : *answer.more.as_map()) map_put(res, kv.first, kv.second);
      return res;
    };
    // A project may start retry or the cache for every client.
    Value feature = vmap({{"retry", vmap({{"active", Value(false)}})},
      {"cache", vmap({{"active", Value(cached)}, {"ttl", Value(10000)}})}});
    auto client = std::make_shared<ProjectNameSDK>(
      sdktest::atPath(vmap({{"base", Value("http://h")}, {"auth", vmap({{"active", Value(false)}})},
        {"feature", feature}, {"system", vmap({{"fetch", Value(fetch)}})}})));
    for (int i = 0; i < 2; i++) {
      ASSERT_EQ(plOperate(client), answer.operation, answer.name + ", an operation");
      Value status = getp(answer.more, "status");
      ASSERT_EQ(plAsk(client, is_nullish(status) ? Value(200) : status), answer.direct, answer.name + ", a raw request");
    }
    ASSERT_EQ(*calls, cached ? answer.cached : answer.calls, answer.name + ", the calls of its json");
  }
}

static void anAnswerIsReadByItsJsonUnlessItSaysItHasNoBody() { readAnswers(false); }

static void anAnswerReadsTheSameThroughTheCache() {
  if (!fhHasFeature("cache")) {
    std::cout << "  SKIP [anAnswerReadsTheSameThroughTheCache]: no cache in this SDK\n";
    return;
  }
  readAnswers(true);
}

// --- a transform that is one path ----------------------------------------------

static Value opRecord() {
  return vmap({{"id", Value("item0")}, {"list", vlist({Value(1), vmap({{"deep", Value(2.5)}})})},
    {"none", Value(nullptr)}});
}

static void opChange(const Value& data) {
  setp(Struct::getelem(getp(data, "list"), 1), "deep", Value("changed"));
  setp(data, "id", Value("changed"));
}

// Gives each operation the test's own endpoint, and keeps its context.
struct OpDriver : public BaseFeature {
  CtxPtr ctx;
  bool write = false;
  Value parts = vlist({Value("a")});
  Value args = vmap();
  void prePoint(CtxPtr c) override {
    ctx = c;
    c->out.has_point = true;
    c->out.point = vmap({{"method", Value("load" == c->op->name ? "GET" : "POST")},
      {"parts", parts}, {"params", vlist()}, {"args", args},
      {"transform", vmap({{"req", Value("`reqdata`")}, {"res", Value("`body.items`")}})}});
  }
  void preRequest(CtxPtr c) override {
    if (write) opChange(c->spec->body);
  }
};

struct OpDriven {
  std::shared_ptr<OpDriver> driver = std::make_shared<OpDriver>();
  std::shared_ptr<std::vector<Value>> sent = std::make_shared<std::vector<Value>>();
  std::shared_ptr<ProjectNameSDK> client;

  // Its hooks are the test's alone, so that no feature of the project takes a part.
  explicit OpDriven(bool clean) {
    auto bodies = sent;
    vs::Injector fetch = [bodies](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
      bodies->push_back(getp(Struct::getelem(args, 1), "body"));
      return fhResponse(200, vmap({{"items", opRecord()}}), Value::undef());
    };
    auto off = [] { return vmap({{"active", Value(false)}}); };
    client = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({{"base", Value("http://h")}, {"auth", off()},
      {"clean", vmap({{"active", Value(clean)}})}, {"feature", vmap({{"retry", off()}, {"cache", off()}})},
      {"system", vmap({{"fetch", Value(fetch)}})}})));
    client->features = {driver};
  }

  // Null where no entity has the operation.
  SdkEntityPtr run(const std::string& op, const Value& arg, const Value& ctrl = Value::undef()) {
    driver->ctx = nullptr;
    return sdktest::operate(*client, op, arg, ctrl);
  }
};

static void onePath_anEntityHoldsTheRecordItselfAndHandsOutCopies() {
  for (const std::string op : {"load", "create", "update", "patch"}) {
    OpDriven sdk(true);
    SdkEntityPtr ent = sdk.run(op, vmap());
    if (!ent) continue;
    opChange(ent->data());
    ASSERT_EQ_VAL(ent->data(), opRecord(), op + ": a change to what data() gave reached the entity");
    opChange(getp(sdk.driver->ctx->result->body, "items"));
    ASSERT_EQ_VAL(getp(ent->data(), "id"), Value("changed"), op + ": the record was copied");
  }
}

static void onePath_aBodyIsACopyWhichAHookMayWriteInto() {
  for (const std::string op : {"create", "update", "patch"}) {
    OpDriven sdk(true);
    Value data = opRecord();
    if (!sdk.run(op, data)) continue;
    sdk.driver->write = true;
    sdk.run(op, data);
    ASSERT_EQ_VAL(data, opRecord(), op + ": a hook changed the data of the caller");
    ASSERT_EQ_VAL(Value(std::make_shared<List>(*sdk.sent)), vlist({
      Value("{\"id\":\"item0\",\"list\":[1,{\"deep\":2.5}],\"none\":null}"),
      Value("{\"id\":\"changed\",\"list\":[1,{\"deep\":\"changed\"}],\"none\":null}")}), op + ": the bodies sent");
  }
}

// What a path that leads nowhere gives, and a stored null, is what transform() gives.
static void onePath_thatLeadsNowhereGivesNothingAndAMapIsShaped() {
  Value shape = vmap({{"id", Value("`body.items.id`")}, {"none", Value("`body.nope`")}});
  for (const auto& [form, want] : std::vector<std::pair<Value, Value>>{
         {Value("`body.items`"), opRecord()}, {Value("`body.items.list.0`"), Value(1)},
         {Value("`body.nope`"), Value::undef()}, {Value("`body.items.none`"), Value::undef()},
         {shape, vmap({{"id", Value("item0")}})}}) {
    auto client = plClient(Value::undef());
    CtxPtr ctx = plCtx(client, client->getUtility(), Value::undef());
    ctx->spec = reqSpec();
    ctx->point = vmap({{"transform", vmap({{"res", form}})}});
    ctx->result = std::make_shared<Result>(vmap({{"ok", Value(true)}, {"body", vmap({{"items", opRecord()}})}}));
    Value items = getp(ctx->result->body, "items");
    client->getUtility()->makeResult(ctx);
    ASSERT_EQ_VAL(ctx->result->resdata, want, vs::jsonify(form, 0));
    if (want.is_map() && form.is_string()) {
      ASSERT_TRUE(items.as_map() == ctx->result->resdata.as_map(), "the record was copied");
    }
  }
}

static void onePath_anExplainRecordHoldsDataOfItsOwnWithCleanOffToo() {
  for (bool clean : {true, false}) {
    Value explain = vmap();
    OpDriven sdk(clean);
    SdkEntityPtr ent = sdk.run("load", vmap(), vmap({{"explain", explain}}));
    if (!ent) continue;
    Value held = getp(explain, "result");
    for (const Value& data : {getp(getp(held, "body"), "items"), getp(held, "resdata")}) {
      ASSERT_EQ_VAL(data, opRecord(), "the data of the explain record");
      opChange(data);
    }
    ASSERT_EQ_VAL(ent->data(), opRecord(), "a change to the explain record reached the entity");
  }
}

// --- a value that holds itself --------------------------------------------------

static const std::vector<std::string> OP_SINGLE = {"load", "create", "update", "patch", "remove"};

static std::string noForm(const std::string& at) {
  return "request body: the value of \"" + at + "\" has no JSON form (a circular reference)";
}

static std::string noText(const std::string& at) {
  return "the value of \"" + at + "\" has no text (a circular reference)";
}

// Nothing frees it, as its references go round.
static Value ring() {
  Value out = vmap({{"list", vlist({Value(1)})}});
  map_put(out, "self", out);
  return out;
}

// The entity's copy has a mark where the value meets itself.
static bool endsThere(const Value& val) {
  Value mark = val.is_map() ? mapget(val, "self") : val;
  return mark.is_sentinel() && std::string("circular") == mark.as_sentinel()->name;
}

// Maps that all hold one another, along more ways than a walk could take.
static Value linked(int count) {
  std::vector<Value> maps;
  for (int i = 0; i < count; i++) maps.push_back(vmap());
  for (const Value& map : maps) map_put(map, "all", Value(std::make_shared<List>(maps)));
  return maps[0];
}

static Value nested(int levels) {
  Value out("end");
  for (int i = 0; i < levels; i++) out = vmap({{"in", out}});
  return out;
}

static int levelsOf(Value val) {
  int levels = 0;
  for (; val.is_map(); val = getp(val, "in")) levels++;
  return levels;
}

static std::vector<std::string> entityNames() { return Struct::keysof(getp(makeConfig(), "entity")); }

// Null where no entity has the operation.
static SdkEntityPtr opEntity(OpDriven& sdk, const std::string& op) {
  const Value entities = getp(makeConfig(), "entity");
  for (const std::string& name : entityNames()) {
    if (getp(getp(getp(entities, name), "op"), op).is_map()) return sdk.client->entityByName(name);
  }
  std::cout << "  SKIP [" << op << "]: no entity of this SDK has it\n";
  return nullptr;
}

static SdkEntityPtr opCall(const SdkEntityPtr& ent, const std::string& op, const Value& arg,
                           const Value& ctrl = Value::undef()) {
  if ("load" == op) return ent->load(arg, ctrl);
  if ("create" == op) return ent->create(arg, ctrl);
  if ("update" == op) return ent->update(arg, ctrl);
  return "patch" == op ? ent->patch(arg, ctrl) : ent->remove(arg, ctrl);
}

// The endpoint takes its id in the path, and an argument in each other place.
static OpDriven drivenById() {
  OpDriven sdk(true);
  const auto named = [](const char* name, const char* orig) {
    return vlist({vmap({{"name", Value(name)}, {"orig", Value(orig)}})});
  };
  sdk.driver->parts = vlist({Value("a"), Value("{id}")});
  sdk.driver->args = vmap({{"params", named("id", "id")}, {"query", named("page", "Page")},
    {"header", named("trace", "X-Trace")}, {"cookie", named("seen", "Seen")}});
  return sdk;
}

static SdkErrorPtr refusalOf(const std::function<void()>& call) {
  try {
    call();
  } catch (const SdkErrorPtr& err) {
    return err;
  }
  return nullptr;
}

static void expectRefused(const std::function<void()>& call, const std::string& code, const std::string& said,
                          const std::string& what) {
  const SdkErrorPtr err = refusalOf(call);
  const std::string got = err ? err->code + " " + err->getMessage() : "no error";
  ASSERT_TRUE(err && code == err->code && std::string::npos != got.find(said), what + ": got " + got);
}

static void aValueThatHoldsItself_anEntityKeepsIt() {
  OpDriven sdk(true);
  const Value given = ring();
  for (const std::string& name : entityNames()) {
    SdkEntityPtr ent = sdk.client->entityByName(name, given);
    ASSERT_TRUE(endsThere(ent->match()), name + ": the match an accessor starts");
    for (const bool data : {true, false}) {
      const auto held = [&](const Value& val) { return data ? ent->data(val) : ent->match(val); };
      Value handed = held(given);
      map_put(given, "late", Value(true));
      map_put(handed, "mine", Value(true));
      Value again = held(Value::undef());
      map_remove(given, "late");
      ASSERT_TRUE(endsThere(handed) && endsThere(again), name + (data ? ": data" : ": match"));
      ASSERT_EQ(again.as_map()->size(), static_cast<size_t>(2), name + ": a later change reached the entity");
    }
  }
  ASSERT_TRUE(mapget(given, "self").as_map() == given.as_map() && 2 == given.as_map()->size(),
              "the given value was changed");
}

static void aValueThatHoldsItself_aCallThatWouldSendItIsRefusedByName() {
  const std::string arg = "request_param_encode";
  const Value id("i1");
  for (const std::string& op : OP_SINGLE) {
    const bool writes = "load" != op && "remove" != op;
    OpDriven sdk = drivenById();
    if (!opEntity(sdk, op)) continue;
    const auto refused = [&](const std::string& what, const Value& given, const std::string& code,
                             const std::string& said, const Value& data = Value::undef(),
                             const Value& match = Value::undef(), const Value& ctrl = Value::undef()) {
      SdkEntityPtr ent = opEntity(sdk, op);
      if (data.is_map()) ent->data(data);
      if (match.is_map()) ent->match(match);
      expectRefused([&] { opCall(ent, op, given, ctrl); }, code, said, op + ", " + what);
    };
    refused("the call", vmap({{"id", id}, {"more", ring()}}), writes ? "request_body_encode" : arg,
            writes ? noForm("more.self") : noText("more.self"));
    refused("the path", vmap({{"id", ring()}}), arg, noText("id.self"));
    for (const std::string name : {"page", "trace", "seen"}) {
      refused(name, vmap({{"id", id}, {name, ring()}}), arg, noText(name + ".self"));
    }
    refused("the entity's data", vmap(), arg, noText("id.self"), vmap({{"id", ring()}}));
    refused("the entity's match", vmap(), arg, noText("id.self"), Value::undef(), vmap({{"id", ring()}}));
    refused("ctrl", vmap({{"id", id}}), arg, noText("x-a.self"), Value::undef(), Value::undef(),
            vmap({{"headers", vmap({{"x-a", ring()}})}}));
    ASSERT_TRUE(sdk.sent->empty(), op + ": a refused call went out");
  }
}

static void aValueThatHoldsItself_aCallThatDoesNotSendItSucceeds() {
  for (const std::string& op : OP_SINGLE) {
    OpDriven sdk = drivenById();
    SdkEntityPtr ent = opEntity(sdk, op);
    if (!ent) continue;
    ent->data(ring());
    ent->match(ring());
    const SdkErrorPtr err = refusalOf([&] { opCall(ent, op, vmap({{"id", Value("i1")}})); });
    ASSERT_TRUE(!err && 1 == sdk.sent->size(), op + ": " + (err ? err->getMessage() : "not sent"));
  }
}

static void aValueThatHoldsItself_whatIsWrittenOfItEnds() {
  for (const std::string& op : OP_SINGLE) {
    OpDriven sdk = drivenById();
    SdkEntityPtr ent = opEntity(sdk, op);
    if (!ent) continue;
    const Value explain = vmap({{"mine", ring()}});
    const SdkErrorPtr err = refusalOf([&] {
      opCall(ent, op, vmap({{"id", Value("i1")}, {"more", linked(40)}}), vmap({{"explain", explain}}));
    });
    for (const std::string& text : {err ? err->to_string() : "", vs::jsonify(explain, 0), sdk.driver->ctx->to_string()}) {
      ASSERT_TRUE(std::string::npos != text.find("circular"), op + ": " + text);
    }
  }
}

static void aValueThatHoldsItself_aRawRequestThatWouldSendItIsRefusedByName() {
  OpDriven sdk(true);
  const std::string arg = "request_param_encode";
  const auto refused = [&](const std::string& code, const std::string& said, const Value& args) {
    expectRefused([&] { sdk.client->prepare(args); }, code, said, "prepare");
    ASSERT_EQ(as_str(getp(getp(sdk.client->direct(args), "err"), "message")), said, "direct");
  };
  const Value path("x"), held = vmap({{"h", ring()}});
  refused("request_body_encode", noForm("self"), vmap({{"path", path}, {"method", Value("POST")}, {"body", ring()}}));
  refused(arg, noText("h.self"), vmap({{"path", path}, {"query", held}}));
  refused(arg, noText("h.self"), vmap({{"path", Value("x/{h}")}, {"params", held}}));
  refused(arg, noText("h.self"), vmap({{"path", path}, {"headers", held}}));
  refused(arg, noText("h.self"), vmap({{"path", path}, {"ctrl", vmap({{"headers", held}})}}));

  const Value res = sdk.client->graphql("query($v: V) { a(v: $v) }", vmap({{"v", ring()}}));
  ASSERT_EQ(as_str(getp(getp(res, "err"), "message")), noForm("variables.v.self"), "graphql");
  ASSERT_TRUE(sdk.sent->empty(), "a refused request went out");
}

static void expectOptionRefused(const std::string& path, const Value& held, const std::string& at,
                                const bool test = false) {
  Value given = vmap();
  sdktest::placeAt(given, path, held);
  expectRefused([&] {
    if (test) ProjectNameSDK::testSDK(Value::undef(), given);
    else ProjectNameSDK client(given);
  }, "options_invalid", ": the " + at + " option is a circular reference", at);
}

static void aValueThatHoldsItself_anOptionIsRefusedByName() {
  for (const OptionEntry* entry : util::optionEntries()) {
    expectOptionRefused(entry->path, ring(), entry->path + ".self");
  }
  const std::string base = util::optionPath("base"), feature = util::optionPath("feature");
  expectOptionRefused(base, ring(), base + ".self", true);
  expectOptionRefused(feature, vmap({{"mine", vmap({{"held", ring()}})}}), feature + ".mine.held.self");
  expectOptionRefused(feature, vlist({vmap({{"name", Value("mine")}, {"held", ring()}})}), feature + ".0.held.self");
}

static void aValueThatHoldsItself_aSeedIsRefusedByName() {
  expectRefused([] { ProjectNameSDK::testSDK(vmap({{"entity", vmap({{"thing", vmap({{"a", ring()}})}})}}), Value::undef()); },
                "options_invalid",
                ": the " + util::featurePath("test", "entity") + ".thing.a.self option is a circular reference", "a seed");
}

static void aValueThatHoldsItself_200LevelsWorkEverywhere() {
  const Value deep = vmap({{"id", Value("i1")}, {"deep", nested(200)}});
  auto client = ProjectNameSDK::testSDK(vmap({{"entity", vmap({{"thing", vmap({{"a", deep}})}})}}),
                                        sdktest::atPath(Value::undef()));
  for (const std::string& name : entityNames()) {
    SdkEntityPtr ent = client->entityByName(name, deep);
    for (const Value& held : {ent->match(), ent->match(deep), ent->data(deep)}) {
      ASSERT_EQ(levelsOf(getp(held, "deep")), 200, name);
    }
  }
  OpDriven sdk(true);
  if (!sdk.run("create", deep)) return;
  const std::string body = as_str(sdk.sent->at(0));
  int sent = 0;
  for (size_t at = body.find("{\"in\":"); std::string::npos != at; at = body.find("{\"in\":", at + 1)) sent++;
  ASSERT_EQ(sent, 200, "the body");
}

// --- event stream -------------------------------------------------------------

using FetcherFunc = std::function<Value(CtxPtr, const std::string&, const Value&)>;

static const std::string EVENTS = "text/event-stream";
static const std::string STREAM = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n";

// Answers as a transport of the caller's does: the JSON value where the text is one.
static FetcherFunc evAnswers(int status, const std::string& media, const std::string& text) {
  return [=](CtxPtr, const std::string&, const Value&) -> Value {
    Value json = vs::parse_json(text);
    bool one = !is_nullish(json);
    return vmap({
      {"status", Value(status)}, {"statusText", Value("Said")},
      {"headers", vmap({{"content-type", Value(media)}})},
      {"json", json_thunk(one ? json : Value::undef())}, {"body", Value(text)},
      {"unreadable", Value(!one && !text.empty())},
    });
  };
}

static CtxPtr evCall(const std::string& opname, const FetcherFunc& fetcher,
                     const Value& sdkopts = Value::undef()) {
  auto client = plClient(sdkopts);
  UtilityPtr utility = client->getUtility();
  utility->fetcher = fetcher;
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->op = std::make_shared<Operation>(vmap({{"name", Value(opname)}}));
  ctx->point = vmap({
    {"response", vmap({{"kind", Value("json")}, {"media", Value("application/json")}})},
    {"transform", vmap({{"res", Value("`body.item`")}})},
  });
  ctx->spec = reqSpec();
  utility->makeRequest(ctx);
  utility->makeResponse(ctx);
  utility->makeResult(ctx);
  return ctx;
}

// An entity may be named utility too, which hides the client's own.
static Value evDirect(const FetcherFunc& fetcher) {
  auto client = plClient(Value::undef());
  SdkClient& base = *client;
  base.utility->fetcher = fetcher;
  return client->direct(vmap({{"method", Value("POST")}, {"path", Value("/thing")},
    {"body", vmap({{"stream", Value(true)}})}}));
}

// The query of the URL a raw request asks, or the code that refuses it.
static std::string rawAsked(ProjectNameSDK& client, const Value& args) {
  try {
    const std::string url = getp(client.prepare(args), "url").as_string();
    return url.substr(std::min(url.find('?'), url.size()));
  } catch (const SdkErrorPtr& err) {
    return err->code;
  }
}

static void rawRequest_takesAQueryAsTextAndRefusesAnArgumentWithoutNames() {
  auto client = plClient(vmap({{"base", Value("http://h")}}));
  const auto asked = [&](const std::string& name, const Value& val) {
    return rawAsked(*client, vmap({{"path", Value("x?z=0#end")}, {name, val}}));
  };
  ASSERT_EQ(asked("query", Value("q=1")), std::string("?z=0&q=1#end"), "a text");
  ASSERT_EQ(asked("query", Value("?q=1")), std::string("?z=0&q=1#end"), "a text with its ?");
  ASSERT_EQ(asked("query", Value("")), std::string("?z=0#end"), "an empty text");
  for (const std::string name : {"headers", "query", "params"}) {
    ASSERT_EQ(asked(name, Value(nullptr)), std::string("?z=0#end"), name);
    ASSERT_EQ(asked(name, vlist({Value("a")})), std::string("request_args_invalid"), name);
    ASSERT_EQ(asked(name, Value(5)), std::string("request_args_invalid"), name);
  }
  ASSERT_EQ(rawAsked(*client, Value("x")), std::string("request_args_invalid"), "a text in place of the arguments");
  const Value res = client->direct(vmap({{"path", Value("x")}, {"headers", Value("X-A: 1")}}));
  const std::string told = getp(getp(res, "err"), "message").as_string();
  ASSERT_TRUE(std::string::npos != told.find("takes names with their values, got string"), told);
}

static Value textRecord(const std::string& text) { return vmap({{"$body", Value(text)}}); }

static void eventStream_itsTextIsTheRecordWhichNoResponseTransformReads() {
  for (const char* opname : {"load", "create", "update", "patch", "remove"}) {
    CtxPtr ctx = evCall(opname, evAnswers(200, EVENTS, STREAM));
    ASSERT_TRUE(ctx->result->ok, opname);
    ASSERT_EQ_VAL(ctx->result->text, Value(STREAM), opname);
    ASSERT_EQ_VAL(ctx->result->resdata, textRecord(STREAM), opname);
  }
}

static void eventStream_itsTypeCountsInAnyCaseAndWithParameters() {
  for (const char* media : {"text/event-stream; charset=utf-8", "TEXT/Event-Stream", "text/event-stream;x=y"}) {
    ASSERT_EQ_VAL(evCall("create", evAnswers(200, media, STREAM))->result->resdata, textRecord(STREAM), media);
  }
}

static void eventStream_anEmptyOneIsAnEmptyTextAndA204HasNone() {
  CtxPtr ctx = evCall("load", evAnswers(200, EVENTS, ""));
  ASSERT_TRUE(ctx->result->ok, "an empty stream");
  ASSERT_EQ_VAL(ctx->result->resdata, textRecord(""), "an empty stream");
  ctx = evCall("load", evAnswers(204, EVENTS, ""));
  ASSERT_TRUE(ctx->result->ok, "a 204");
  ASSERT_TRUE(ctx->result->resdata.is_undef(), "a 204");
}

// A server may send plain JSON under this type, which has always given its record.
static void eventStream_aBodyThatIsOneJsonValueIsItsRecordNotAText() {
  CtxPtr ctx = evCall("load", evAnswers(200, EVENTS, "{\"item\": {\"id\": \"e1\"}}"));
  ASSERT_EQ_VAL(ctx->result->resdata, vmap({{"id", Value("e1")}}), "one JSON value");
}

static void eventStream_aJsonReaderThatThrowsOnItLeavesTheText() {
  FetcherFunc answers = evAnswers(200, EVENTS, STREAM);
  FetcherFunc throwing = [=](CtxPtr ctx, const std::string& url, const Value& fetchdef) -> Value {
    Value res = answers(ctx, url, fetchdef);
    map_put(res, "json", Value(vs::Injector([](vs::Injection&, const Value&, const std::string&,
      const Value&) -> Value { throw std::runtime_error("no JSON"); })));
    return res;
  };
  ASSERT_EQ_VAL(evCall("load", throwing)->result->resdata, textRecord(STREAM), "the pipeline");
  ASSERT_EQ_VAL(getp(evDirect(throwing), "data"), Value(STREAM), "direct");
}

static void eventStream_aJsonReaderCutOffIsTheCallsError() {
  auto failing = [](std::function<Value()> json) {
    return errCodeOf([&] {
      evCall("load", [=](CtxPtr ctx, const std::string& url, const Value& fetchdef) -> Value {
        Value res = evAnswers(200, EVENTS, STREAM)(ctx, url, fetchdef);
        map_put(res, "json", Value(vs::Injector([json](vs::Injection&, const Value&, const std::string&,
          const Value&) -> Value { return json(); })));
        return res;
      });
    });
  };
  ASSERT_EQ(failing([]() -> Value { throw std::runtime_error("cut off"); }), std::string("response_body_read"),
            "a failure of the connection");
  ASSERT_EQ(failing([]() -> Value { throw std::make_shared<SdkError>("boom", "boom", nullptr); }), std::string("boom"),
            "an error of the SDK's own");
}

static void eventStream_aListAnotherTypeAndAFailedStatusKeepTheirErrors() {
  struct Case { const char* opname; int status; std::string media; std::string code; };
  for (const Case& c : std::vector<Case>{
         {"list", 200, EVENTS, "response_content_type"},
         {"load", 200, "text/html", "response_content_type"},
         {"load", 200, "text/plain", "response_content_type"},
         {"load", 401, EVENTS, "request_status"}}) {
    CtxPtr ctx = evCall(c.opname, evAnswers(c.status, c.media, STREAM));
    ASSERT_FALSE(ctx->result->ok, c.media);
    ASSERT_NOTNULL(ctx->result->err, c.media);
    if (!ctx->result->err) continue;
    ASSERT_EQ(ctx->result->err->code, c.code, c.media);
    ASSERT_TRUE(std::string::npos != ctx->result->err->msg.find("body: event: ping"), ctx->result->err->msg);
  }
}

static void eventStream_itIsHeldToLimitBuffer() {
  Value bound = vmap({{"limit", vmap({{"buffer", Value(64)}})}});
  std::string text(64, 'x');
  ASSERT_EQ_VAL(evCall("load", evAnswers(200, EVENTS, text), bound)->result->resdata, textRecord(text),
                "a text as long as the bound");
  ASSERT_EQ(errCodeOf([&] { evCall("load", evAnswers(200, EVENTS, text + "x"), bound); }),
            std::string("response_too_large"), "one byte past it");
}

static void eventStream_aCleanedCopyMasksASecretInItAndCallsItNoFile() {
  Value clean = vmap({{"values", vlist({Value("PIPELINE-STREAM-a1b2c3d4e5f6")})}, {"mask", Value("[redacted]")}});
  CtxPtr ctx = evCall("load", evAnswers(200, EVENTS, "data: PIPELINE-STREAM-a1b2c3d4e5f6\n\n"),
    vmap({{"clean", clean}}));
  ASSERT_EQ_VAL(ctx->utility->clean(ctx, ctx->result->body), textRecord("data: [redacted]\n\n"), "the cleaned copy");
}

static void eventStream_directAnswersItsTextAsTheData() {
  for (const std::string& text : {STREAM, std::string()}) {
    Value res = evDirect(evAnswers(200, "text/event-stream; charset=utf-8", text));
    ASSERT_EQ_VAL(getp(res, "ok"), Value(true), "the call is a success");
    ASSERT_TRUE(getp(res, "err").is_undef(), "without an error");
    ASSERT_EQ_VAL(getp(res, "data"), Value(text), "its data");
    ASSERT_EQ_VAL(getp(res, "text"), Value(text), "its text");
  }
  Value one = evDirect(evAnswers(200, EVENTS, "{\"id\": \"e1\"}"));
  ASSERT_EQ_VAL(getp(one, "data"), vmap({{"id", Value("e1")}}), "one JSON value");
  struct Case { int status; std::string media; std::string code; std::string said; };
  for (const Case& c : std::vector<Case>{
         {200, "text/html", "response_content_type", "expected JSON, got text/html"},
         {401, EVENTS, "request_status", "request: 401: Said"}}) {
    Value res = evDirect(evAnswers(c.status, c.media, STREAM));
    ASSERT_EQ_VAL(getp(res, "ok"), Value(false), c.said);
    ASSERT_EQ_VAL(getp(getp(res, "err"), "code"), Value(c.code), c.said);
    ASSERT_EQ_VAL(getp(getp(res, "err"), "status"), Value(c.status), c.said);
    std::string said = as_str(getp(getp(res, "err"), "message"));
    ASSERT_TRUE(std::string::npos != said.find(c.said), said);
  }
}

static void graphql_aFailedRequestGivesTheCodeOfTheKindItsServerNames() {
  struct Case { std::string first; std::string code; std::string said; bool missing; };
  for (const Case& c : std::vector<Case>{
         {R"({"type": "NOT_FOUND", "message": "No such thing"})", "request_notfound", "No such thing", true},
         {R"({"extensions": {"code": "THROTTLED"}, "message": "Too fast"})", "request_ratelimit", "Too fast", false},
         {R"({"message": "No kind"})", "request_graphql", "No kind", false}}) {
    auto client = plClient(Value::undef());
    static_cast<SdkClient&>(*client).utility->fetcher =
      evAnswers(200, "application/json", "{\"errors\": [" + c.first + "]}");
    Value res = client->graphql("query { a }", Value::undef(), Value::undef());
    ASSERT_EQ_VAL(getp(res, "ok"), Value(false), c.code);
    ASSERT_EQ_VAL(getp(res, "err"), vmap({{"code", Value(c.code)},
      {"message", Value("ProjectNameSDK: graphql: " + c.said)}, {"status", Value(200)}}), c.code);
    ASSERT_TRUE(c.missing == SdkError(c.code, "", nullptr).notFound(), c.code);
  }
}

// --- direct: a body it does not read is let go --------------------------------

// The times direct() lets go of an answer with an open stream: 1 for one
// whose body it does not read, 0 for one it reads.
static int directReleased(int status, bool json, bool nullBody = false) {
  auto released = std::make_shared<int>(0);
  auto client = plClient(Value::undef());
  // Through the base: an entity may be named utility.
  static_cast<SdkClient&>(*client).utility->fetcher = [released, status, json, nullBody](
      CtxPtr, const std::string&, const Value&) -> Value {
    Value res = vmap({{"status", Value(status)}, {"statusText", Value("OK")},
                      {"headers", vmap()}});
    if (nullBody) map_put(res, "body", Value(nullptr));
    map_put(res, "stream", Value(vs::Injector([released](vs::Injection&, const Value& arg,
                                                         const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) (*released)++;
      return Value::undef();
    })));
    if (json) {
      map_put(res, "json", Value(vs::Injector([](vs::Injection&, const Value&, const std::string&,
                                                 const Value&) -> Value { return vmap(); })));
    }
    return res;
  };
  client->direct(vmap({{"path", Value("/thing")}, {"method", Value("GET")}}));
  return *released;
}

static void direct_letsGoOfABodyItDoesNotRead() {
  std::string got = "204 " + std::to_string(directReleased(204, true)) + ", no json " +
    std::to_string(directReleased(200, false)) + ", a null body " +
    std::to_string(directReleased(200, true, true)) + ", read " + std::to_string(directReleased(200, true));
  ASSERT_EQ(got, std::string("204 1, no json 1, a null body 1, read 0"),
            "direct: a body it does not read is let go");
}

// --- makeResponse: a failed call's unread answer is let go ---------------------

// The times the pipeline lets go of an answer to a failed call: 1 for one
// that offers no json, whose body no step reads, 0 for one it reads.
static int failedReleased(bool json) {
  auto released = std::make_shared<int>(0);
  auto client = plClient(Value::undef());
  UtilityPtr utility = client->getUtility();
  utility->fetcher = [released, json](CtxPtr, const std::string&, const Value&) -> Value {
    Value res = json ? fhResponse(503, vmap(), vmap())
                     : vmap({{"status", Value(503)}, {"statusText", Value("ERR")}, {"headers", vmap()}});
    map_put(res, "stream", Value(vs::Injector([released](vs::Injection&, const Value& arg,
                                                         const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) (*released)++;
      return Value::undef();
    })));
    return res;
  };
  CtxPtr ctx = plCtx(client, utility, Value::undef());
  ctx->spec = reqSpec();
  utility->makeRequest(ctx);
  utility->makeResponse(ctx);
  ASSERT_NOTNULL(ctx->result->err, "makeResponse: the call failed");
  return *released;
}

static void makeResponse_letsGoOfAFailedCallsUnreadAnswer() {
  std::string got = "a failed status " + std::to_string(failedReleased(false)) +
    ", read by its json " + std::to_string(failedReleased(true));
  ASSERT_EQ(got, std::string("a failed status 1, read by its json 0"),
            "makeResponse: an unread answer to a failed call is let go once");
}

int main() {
  T_RUN(makeResponse_guardsMissingSpecResponseResult);
  T_RUN(makePoint_allowEntryMayNameAnAction);
  T_RUN(makeResponse_4xxSetsResultErrAndCopiesHeaders);
  T_RUN(makeResponse_2xxParsesBodyAndMarksOk);
  T_RUN(resultBody_readsAFilePointsJsonErrorPastAByteOrderMark);
  T_RUN(makeResponse_recordsToCtrlExplain);
  T_RUN(makeResult_guardsMissingSpecResult);
  T_RUN(makeResult_leavesTheEntitiesOfAListToTheOperation);
  T_RUN(makeResult_emptyListYieldsEmptyResdata);
  T_RUN(makeRequest_guardsMissingSpec);
  T_RUN(makeRequest_transportErrorCarriedOnResponse);
  T_RUN(makeRequest_nilTransportResultBecomesResponseError);
  T_RUN(makeRequest_normalTransportResponseWrapped);
  T_RUN(makeRequest_recordsFetchdefToCtrlExplain);
  T_RUN(prepareBody_undeclaredSendsTheArgumentsWithoutOne);
  T_RUN(prepareBody_withoutOneTheContentTypeACallPassesItselfStays);
  T_RUN(prepareBody_undeclaredIsSentForANameBeyondTheArguments);
  T_RUN(makeFetchDef_writeOrDeleteWithoutABodyStatesNoContentType);
  T_RUN(makeFetchDef_deleteWithoutABodyKeepsTheContentTypeItsCallPasses);
  T_RUN(makeFetchDef_deleteWithABodyKeepsThatOfTheClientAsAGetOrAHeadDoesWithoutOne);
  T_RUN(makeUrl_followedLinkIsSentAsWrittenAndNamesNoHost);
  T_RUN(makeUrl_theParametersFollowTheQueryAPathHolds);
  T_RUN(makeUrl_aListOrAMapInAPathGoesOutInTheSimpleStyleAndAnEmptyOneFillsNothing);
  T_RUN(aListOrAMapInsideAnotherGoesOutAsItsJsonText);
  T_RUN(aListOrAMapInsideAnotherGoesOutSoUnderEachStyleOfAQuery);
  T_RUN(underDeepObjectAListOfPlainValuesInAMapIsItsItems);
  T_RUN(underDeepObjectAListOrAMapGoesOutInBrackets);
  T_RUN(prepareHeaders_aHeaderGoesOutAsTextWhateverTheCallGives);
  T_RUN(aNumberGoesOutAsJavaScriptWritesIt);
  T_RUN(done_cleanedExplainKeepsTheBodySizeNeverASensitiveField);
  T_RUN(done_returnsResdataOnSuccess);
  T_RUN(done_errorsWhenNotOk);
  T_RUN(makeError_returnsResdataWhenThrowFalse);
  T_RUN(makeError_recordsToCtrlExplain);
  T_RUN(featureAdd_appendsByDefault);
  T_RUN(featureAdd_orderingBeforeAfterReplace);
  T_RUN(featureOrder_mapIsTestFirst);
  T_RUN(featureOrder_arrayIsExplicit);
  T_RUN(featureOrder_mapNoTestSorted);
  T_RUN(anAnswerIsReadByItsJsonUnlessItSaysItHasNoBody);
  T_RUN(anAnswerReadsTheSameThroughTheCache);
  T_RUN(onePath_anEntityHoldsTheRecordItselfAndHandsOutCopies);
  T_RUN(onePath_aBodyIsACopyWhichAHookMayWriteInto);
  T_RUN(onePath_thatLeadsNowhereGivesNothingAndAMapIsShaped);
  T_RUN(onePath_anExplainRecordHoldsDataOfItsOwnWithCleanOffToo);
  T_RUN(aValueThatHoldsItself_anEntityKeepsIt);
  T_RUN(aValueThatHoldsItself_aCallThatWouldSendItIsRefusedByName);
  T_RUN(aValueThatHoldsItself_aCallThatDoesNotSendItSucceeds);
  T_RUN(aValueThatHoldsItself_whatIsWrittenOfItEnds);
  T_RUN(aValueThatHoldsItself_aRawRequestThatWouldSendItIsRefusedByName);
  T_RUN(aValueThatHoldsItself_anOptionIsRefusedByName);
  T_RUN(aValueThatHoldsItself_aSeedIsRefusedByName);
  T_RUN(aValueThatHoldsItself_200LevelsWorkEverywhere);
  T_RUN(eventStream_itsTextIsTheRecordWhichNoResponseTransformReads);
  T_RUN(eventStream_itsTypeCountsInAnyCaseAndWithParameters);
  T_RUN(eventStream_anEmptyOneIsAnEmptyTextAndA204HasNone);
  T_RUN(eventStream_aBodyThatIsOneJsonValueIsItsRecordNotAText);
  T_RUN(eventStream_aJsonReaderThatThrowsOnItLeavesTheText);
  T_RUN(eventStream_aJsonReaderCutOffIsTheCallsError);
  T_RUN(eventStream_aListAnotherTypeAndAFailedStatusKeepTheirErrors);
  T_RUN(eventStream_itIsHeldToLimitBuffer);
  T_RUN(eventStream_aCleanedCopyMasksASecretInItAndCallsItNoFile);
  T_RUN(eventStream_directAnswersItsTextAsTheData);
  T_RUN(graphql_aFailedRequestGivesTheCodeOfTheKindItsServerNames);
  T_RUN(rawRequest_takesAQueryAsTextAndRefusesAnArgumentWithoutNames);
  T_RUN(direct_letsGoOfABodyItDoesNotRead);
  T_RUN(makeResponse_letsGoOfAFailedCallsUnreadAnswer);
  // A first set of several schemes places each where the API declares it, and
  // takes no auth.prefix.
  std::vector<Value> sets = sdktest::sets();
  if (!sets.empty() && 1 < sdktest::setSchemes(sets[0]).size()) {
    std::cout << "  SKIP [prepareAuth]: the first set of this SDK sends several schemes, each placed where the API "
                 "declares it\n";
    return sdktest::summary("pipeline_test");
  }
  T_RUN(prepareAuth_guardsMissingSpec);
  // A client that signs leaves the credential to the hmac feature, so the
  // cases below run on the scheme keyed pins.
  if (sdktest::keyed(vmap(), sdktest::PLACING).is_undef()) {
    std::cout << "  SKIP [prepareAuth]: " << sdktest::UNKEYED << "\n";
  } else {
    T_RUN(prepareAuth_credentialWithPrefixSpaceJoined);
    T_RUN(prepareAuth_rawCredentialEmptyPrefixAsIs);
    T_RUN(prepareAuth_emptyCredentialPlacesNone);
    T_RUN(prepareAuth_switchedOffPlacesNoCredential);
    T_RUN(prepareAuth_missingCredentialPlacesNone);
    T_RUN(prepareAuth_replacesTheCallersAndWhatACallPassesStays);
    T_RUN(prepareAuth_basicSendsTheUserWithABlankPassword);
  }
  return sdktest::summary("pipeline_test");
}
