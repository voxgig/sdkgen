// Direct unit tests for the operation-pipeline utilities (C port of
// tm/rust/tests/pipeline_test.rs). The generated entity tests exercise the
// happy path; these drive the error and edge branches — missing spec/response/
// result, 4xx handling, transport failures, feature-add ordering, auth
// placement — that a normal success-path op never reaches. Contexts are built
// directly (no mock server) and the utilities are called in isolation.

#include "feature_harness.h" // fh_response + Fetcher helpers + ctest.h

#include "ascii.h"

#include <stdio.h>

static int TESTS = 0;
#define RUN(fn)                                                                 \
  do {                                                                         \
    TESTS++;                                                                   \
    fn();                                                                      \
  } while (0)

static ProjectNameSDK* PL_CLIENT;
static Utility* PL_UTIL;

static void pl_client(voxgig_value* sdkopts) {
  PL_CLIENT = test_sdk(v_undef(), at_path(sdkopts));
  PL_UTIL = sdk_get_utility(PL_CLIENT);
}

static Context* pl_ctx(voxgig_value* ctrl) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  cs.client = PL_CLIENT;
  cs.utility = PL_UTIL;
  cs.ctrl = ctrl;
  return make_context_util(cs, sdk_get_root_ctx(PL_CLIENT));
}

// ---- a minimal fake entity for the list-wrap test --------------------------

typedef struct {
  Entity base;
  const char* nm;
  voxgig_value* made;
} PlEntity;

static const char* ple_name(Entity* e) { return ((PlEntity*)e)->nm; }
static Entity* ple_make(Entity* e);
static voxgig_value* ple_data(Entity* e, voxgig_value* args) {
  if (args && !v_is_noval(args) && !v_is_null(args)) {
    voxgig_list_push(voxgig_as_list(((PlEntity*)e)->made), v_share(args));
    return args;
  }
  return v_undef();
}
static voxgig_value* ple_matchv(Entity* e, voxgig_value* args) {
  (void)e; (void)args; return v_undef();
}
static const EntityVT PLE_VT = {
  ple_name, ple_make, ple_data, ple_matchv, NULL, NULL, NULL, NULL, NULL,
};
static Entity* ple_new(const char* nm, voxgig_value* made) {
  PlEntity* p = (PlEntity*)calloc(1, sizeof(PlEntity));
  p->base.vt = &PLE_VT;
  p->nm = nm;
  p->made = made;
  return (Entity*)p;
}
static Entity* ple_make(Entity* e) {
  return ple_new(((PlEntity*)e)->nm, ((PlEntity*)e)->made);
}

// ---- a named custom feature for the feature-add ordering test --------------

typedef struct {
  Feature base;
  const char* nm;
  voxgig_value* addopts;
} NamedFeat;
static const char* nf_name(Feature* f) { return ((NamedFeat*)f)->nm; }
static bool nf_active(Feature* f) { (void)f; return true; }
static voxgig_value* nf_addopts(Feature* f) { return ((NamedFeat*)f)->addopts; }
static void nf_init(Feature* f, Context* c, voxgig_value* o) { (void)f; (void)c; (void)o; }
static void nf_hook(Feature* f, const char* n, Context* c) { (void)f; (void)n; (void)c; }
static const FeatureVT NAMED_VT = {
  nf_name, nf_active, nf_addopts, nf_init, nf_hook, NULL,
};
static Feature* named(const char* nm, voxgig_value* addopts) {
  NamedFeat* f = (NamedFeat*)calloc(1, sizeof(NamedFeat));
  f->base.vt = &NAMED_VT;
  f->nm = nm;
  f->addopts = addopts;
  return (Feature*)f;
}
static void names_join(ProjectNameSDK* client, char* out, size_t n) {
  out[0] = '\0';
  for (size_t i = 0; i < client->features_len; i++) {
    if (i) strncat(out, ",", n - strlen(out) - 1);
    strncat(out, client->features[i]->vt->name(client->features[i]), n - strlen(out) - 1);
  }
}

// ---- custom transports for make_request ------------------------------------

static voxgig_value* fx_ok(Fetcher* s, Context* c, const char* u, voxgig_value* fd, PNError** e) {
  (void)s; (void)c; (void)u; (void)fd; *e = NULL;
  return fh_response(200, cmap(1, "a", v_num(1)), v_undef());
}
static voxgig_value* fx_boom(Fetcher* s, Context* c, const char* u, voxgig_value* fd, PNError** e) {
  (void)s; (void)u; (void)fd;
  *e = context_make_error(c, "boom", "boom");
  return NULL;
}
static voxgig_value* fx_nil(Fetcher* s, Context* c, const char* u, voxgig_value* fd, PNError** e) {
  (void)s; (void)c; (void)u; (void)fd; *e = NULL;
  return v_undef();
}
static void util_with(FetchFn fn) {
  Fetcher* f = (Fetcher*)calloc(1, sizeof(Fetcher));
  f->fn = fn;
  f->state = NULL;
  PL_UTIL->fetcher = f;
}

static Spec* req_spec(void) {
  return spec_new(cmap(5, "base", v_str("http://h"), "path", v_str("a"),
                       "method", v_str("GET"), "headers", v_map(), "step", v_str("s")));
}

static Spec* auth_spec(voxgig_value* headers) {
  voxgig_value* h = voxgig_is_map(headers) ? headers : v_map();
  return spec_new(cmap(2, "headers", h, "step", v_str("s")));
}

// =============================================================================
// make_response
// =============================================================================

static void test_make_response_guards_missing_spec_response_result(void) {
  pl_client(v_undef());

  Context* ctx = pl_ctx(NULL);
  ctx->spec = NULL;
  ctx->response = response_new(v_map());
  ctx->result = result_new(v_map());
  PNError* err = NULL;
  make_response_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : "", "response_no_spec", "make_response: no spec");

  ctx = pl_ctx(NULL);
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->response = NULL;
  ctx->result = result_new(v_map());
  err = NULL;
  make_response_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : "", "response_no_response", "make_response: no response");

  ctx = pl_ctx(NULL);
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->response = response_new(v_map());
  ctx->result = NULL;
  err = NULL;
  make_response_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : "", "response_no_result", "make_response: no result");
}

static void test_make_response_4xx_sets_result_err_and_copies_headers(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(NULL);
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->response = response_new(fh_response(404, v_undef(), cmap(1, "x-a", v_str("1"))));
  ctx->result = result_new(v_map());
  PNError* err = NULL;
  make_response_util(ctx, &err);
  CHECK(err == NULL, "make_response 4xx: no util error");
  CHECK(ctx->result->err != NULL, "make_response 4xx: result.err set");
  CHECK_INT_EQ(ctx->result->status, 404, "make_response 4xx: status 404");
  CHECK_STR_EQ(get_str(ctx->result->headers, "x-a"), "1", "make_response 4xx: header copied");
}

static void test_make_response_2xx_parses_body_and_marks_ok(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(NULL);
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->response = response_new(fh_response(200, cmap(1, "v", v_num(1)), v_undef()));
  ctx->result = result_new(v_map());
  PNError* err = NULL;
  make_response_util(ctx, &err);
  CHECK(ctx->result->ok, "make_response 2xx: ok result");
  CHECK_INT_EQ(to_int(getp(ctx->result->body, "v")), 1, "make_response 2xx: body.v==1");
}

static void test_make_response_records_to_ctrl_explain(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(cmap(1, "explain", v_map()));
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->response = response_new(fh_response(200, cmap(1, "v", v_num(2)), v_undef()));
  ctx->result = result_new(v_map());
  PNError* err = NULL;
  make_response_util(ctx, &err);
  CHECK(!v_is_noval(getp(ctx->ctrl->explain, "result")), "make_response: explain.result recorded");
}

// =============================================================================
// make_result
// =============================================================================

static void test_make_result_guards_missing_spec_result(void) {
  pl_client(v_undef());

  Context* ctx = pl_ctx(NULL);
  ctx->spec = NULL;
  ctx->result = result_new(v_map());
  PNError* err = NULL;
  make_result_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : "", "result_no_spec", "make_result: no spec");

  ctx = pl_ctx(NULL);
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->result = NULL;
  err = NULL;
  make_result_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : "", "result_no_result", "make_result: no result");
}

static void test_make_result_leaves_the_entities_of_a_list_to_the_operation(void) {
  pl_client(v_undef());
  voxgig_value* made = v_list();
  Context* ctx = pl_ctx(NULL);
  ctx->op = operation_new(cmap(2, "entity", v_str("x"), "name", v_str("list")));
  ctx->entity = ple_new("x", made);
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->result = result_new(cmap(1, "resdata",
                                clist(2, cmap(1, "a", v_num(1)), cmap(1, "a", v_num(2)))));
  PNError* err = NULL;
  SdkResult* result = make_result_util(ctx, &err);
  CHECK_INT_EQ(voxgig_size(result->resdata), 2, "make_result list: 2 records");
  CHECK_INT_EQ((int)voxgig_list_len(voxgig_as_list(made)), 0, "make_result list: no data() call");
}

static void test_make_result_empty_list_yields_empty_resdata(void) {
  pl_client(v_undef());
  voxgig_value* made = v_list();
  Context* ctx = pl_ctx(NULL);
  ctx->op = operation_new(cmap(2, "entity", v_str("x"), "name", v_str("list")));
  ctx->entity = ple_new("x", made);
  ctx->spec = spec_new(cmap(1, "step", v_str("s")));
  ctx->result = result_new(cmap(1, "resdata", v_list()));
  PNError* err = NULL;
  SdkResult* result = make_result_util(ctx, &err);
  CHECK(voxgig_is_list(result->resdata), "make_result empty: resdata is list");
  CHECK_INT_EQ(voxgig_size(result->resdata), 0, "make_result empty: 0 entries");
}

// =============================================================================
// make_request
// =============================================================================

static void test_make_request_guards_missing_spec(void) {
  pl_client(v_undef());
  util_with(fx_ok);
  Context* ctx = pl_ctx(NULL);
  ctx->spec = NULL;
  PNError* err = NULL;
  make_request_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : "", "request_no_spec", "make_request: no spec");
}

static void test_make_request_transport_error_carried_on_response(void) {
  pl_client(v_undef());
  util_with(fx_boom);
  Context* ctx = pl_ctx(NULL);
  ctx->spec = req_spec();
  PNError* err = NULL;
  Response* resp = make_request_util(ctx, &err);
  CHECK(resp && resp->err != NULL, "make_request boom: response carries err");
  CHECK_STR_EQ(resp->err ? resp->err->code : "", "boom", "make_request boom: code");
}

static void test_make_request_nil_transport_result_becomes_response_error(void) {
  pl_client(v_undef());
  util_with(fx_nil);
  Context* ctx = pl_ctx(NULL);
  ctx->spec = req_spec();
  PNError* err = NULL;
  Response* resp = make_request_util(ctx, &err);
  CHECK(resp && resp->err != NULL, "make_request nil: response error for nil result");
}

static void test_make_request_normal_transport_response_wrapped(void) {
  pl_client(v_undef());
  util_with(fx_ok);
  Context* ctx = pl_ctx(NULL);
  ctx->spec = req_spec();
  PNError* err = NULL;
  Response* resp = make_request_util(ctx, &err);
  CHECK_INT_EQ(resp->status, 200, "make_request normal: status 200");
}

static void test_make_request_records_fetchdef_to_ctrl_explain(void) {
  pl_client(v_undef());
  util_with(fx_ok);
  Context* ctx = pl_ctx(cmap(1, "explain", v_map()));
  ctx->spec = req_spec();
  PNError* err = NULL;
  make_request_util(ctx, &err);
  CHECK(!v_is_noval(getp(ctx->ctrl->explain, "fetchdef")), "make_request: explain.fetchdef recorded");
}

static voxgig_value* ub_arg(const char* kind, const char* name, const char* orig) {
  return clist(1, cmap(3, "name", v_str(name), "orig", v_str(orig), "kind", v_str(kind)));
}

// The point is what the generated config holds for an update whose definition
// declares no body.
static Spec* undeclared_body_spec(voxgig_value* data, voxgig_value* call, voxgig_value* headers) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(v_undef());
  ctx->op = operation_new(cmap(2, "name", v_str("update"), "input", v_str("data")));
  ctx->point = cmap(6,
    "method", v_str("PUT"),
    "parts", clist(3, v_str("thing"), v_str("{id}"), v_str("seen")),
    "params", clist(1, v_str("id")),
    "args", cmap(4, "params", ub_arg("param", "id", "id"), "header", ub_arg("header", "trace", "X-Trace"),
                 "query", ub_arg("query", "full", "full"), "path", clist(1, cmap(1, "name", v_str("id")))),
    "transform", cmap(2, "req", v_str("`reqdata`"), "res", v_str("`body`")),
    "body", cmap(1, "kind", v_str("none")));
  ctx->reqdata = data;
  ctx->ctrl->headers = call;
  ctx->spec = req_spec();
  spec_set_method(ctx->spec, "PUT");
  ctx->spec->headers = headers;
  PNError* err = NULL;
  ctx->spec->params = prepare_params_util(ctx);
  ctx->spec->body = prepare_body_util(ctx, &err);
  CHECK(NULL == err, "prepare_body: no refusal");
  make_fetch_def_util(ctx, &err);
  CHECK(NULL == err, "prepare_body: no error from the fetch definition");
  return ctx->spec;
}

static void test_prepare_body_undeclared_sends_the_arguments_without_one(void) {
  Spec* spec = undeclared_body_spec(cmap(3, "id", v_str("t1"), "trace", v_str("a1"), "full", v_bool(true)),
    v_undef(), cmap(1, "content-type", v_str("application/json")));
  CHECK(v_is_noval(spec->body), "prepare_body: no body for the arguments alone");
  CHECK(v_eq(spec->headers, v_map()), "prepare_body: no content type without a body");
  CHECK(v_eq(spec->params, cmap(1, "id", v_str("t1"))), "prepare_body: the path is filled all the same");
}

static void test_prepare_body_without_one_the_content_type_a_call_passes_itself_stays(void) {
  Spec* spec = undeclared_body_spec(cmap(1, "id", v_str("t1")),
    cmap(1, "Content-Type", v_str("text/plain")), cmap(1, "Content-Type", v_str("text/plain")));
  CHECK(v_is_noval(spec->body), "prepare_body: no body for a content type alone");
  CHECK(v_eq(spec->headers, cmap(1, "Content-Type", v_str("text/plain"))),
        "prepare_body: the call's own content type stays");
}

static void test_prepare_body_undeclared_is_sent_for_a_name_beyond_the_arguments(void) {
  Spec* spec = undeclared_body_spec(cmap(3, "id", v_str("t1"), "trace", v_str("a1"), "note", v_str("n")),
    v_undef(), cmap(1, "content-type", v_str("application/json")));
  CHECK(v_eq(spec->body, cmap(1, "note", v_str("n"))), "prepare_body: a name beyond the arguments is sent");
  CHECK(v_eq(spec->headers, cmap(1, "content-type", v_str("application/json"))),
        "prepare_body: a body keeps its content type");
}

static voxgig_value* sent_headers(const char* method, voxgig_value* body, BodyPlan* plan,
                                  voxgig_value* call, voxgig_value* headers) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(v_undef());
  ctx->ctrl->headers = call;
  ctx->spec = spec_new(cmap(5, "base", v_str("http://h"), "path", v_str("a"), "method", v_str(method),
                            "headers", headers, "body", body));
  ctx->spec->plan = plan;
  PNError* err = NULL;
  voxgig_value* fetchdef = make_fetch_def_util(ctx, &err);
  CHECK(NULL == err, "make_fetch_def: no error");
  return getp(fetchdef, "headers");
}

static void test_make_fetch_def_a_write_or_a_delete_without_a_body_states_no_content_type(void) {
  const char* methods[] = {"POST", "PUT", "PATCH", "DELETE"};
  for (size_t i = 0; i < 4; i++) {
    voxgig_value* sent = sent_headers(methods[i], v_undef(), NULL, v_undef(),
      cmap(1, "content-type", v_str("application/json")));
    CHECK(v_eq(sent, v_map()), "make_fetch_def: a write or a DELETE without a body states no content type");
  }
}

static void test_make_fetch_def_a_delete_without_a_body_keeps_the_content_type_its_call_passes(void) {
  voxgig_value* sent = sent_headers("DELETE", v_undef(), NULL,
    cmap(1, "Content-Type", v_str("text/plain")), cmap(1, "Content-Type", v_str("text/plain")));
  CHECK(v_eq(sent, cmap(1, "Content-Type", v_str("text/plain"))),
        "make_fetch_def: a DELETE without a body keeps the content type its call passes");
}

static void test_make_fetch_def_a_delete_with_a_body_keeps_that_of_the_client_as_a_get_or_a_head_does(void) {
  BodyPlan* plan = body_plan_new(NULL);
  body_plan_add_bytes(plan, "x", 1);
  const char* wants[] = {"DELETE", "DELETE", "GET", "HEAD"};
  for (size_t i = 0; i < 4; i++) {
    voxgig_value* sent = sent_headers(wants[i], 0 == i ? cmap(1, "x", v_int(1)) : v_undef(), 1 == i ? plan : NULL,
      v_undef(), cmap(1, "content-type", v_str("application/json")));
    CHECK_STR_EQ(get_str(sent, "content-type"), "application/json",
                 "make_fetch_def: a DELETE with a body, streamed or not, a GET and a HEAD keep that of the client");
  }
}

// With no origin in the base, a path that starts with // names a host.
static void test_make_url_followed_link_is_sent_as_written_and_names_no_host(void) {
  static const char* CASES[][3] = {
    {"http://h", "/v1//a", "http://h/v1//a"},
    {"http://h", "//other.test/a", "http://h//other.test/a"},
    {"", "//other.test/a", "/other.test/a"},
  };
  pl_client(v_undef());
  for (size_t i = 0; i < sizeof(CASES) / sizeof(CASES[0]); i++) {
    Context* ctx = pl_ctx(v_undef());
    ctx->spec = spec_new(cmap(2, "base", v_str(CASES[i][0]), "path", v_str(CASES[i][1])));
    ctx->spec->followed = true;
    ctx->result = result_new(v_map());
    PNError* err = NULL;
    char* url = make_url_util(ctx, &err);
    CHECK(err == NULL, "make_url: no error for a followed link");
    CHECK_STR_EQ(url, CASES[i][2], "make_url: a followed link is sent as written, and names no host");
    free(url);
  }
}

// The parameters follow the query a path holds, and its fragment ends the URL.
static void test_make_url_the_parameters_follow_the_query_a_path_holds(void) {
  static const char* CASES[][4] = {
    {"/x?page=2", NULL, NULL, "http://h/x?page=2"},
    {"/x?page=2", "size", "5", "http://h/x?page=2&size=5"},
    {"/x?page=2", "api_key", "KEY01", "http://h/x?page=2&api_key=KEY01"},
    {"/x?page=2#top", "size", "5", "http://h/x?page=2&size=5#top"},
    {"/x?", "size", "5", "http://h/x?size=5"},
    {"/x/?next=https://a/b", NULL, NULL, "http://h/x/?next=https://a/b"},
    {"/x/{id}?user={id}", NULL, NULL, "http://h/x/u1?user=u1"},
    {"/x?user={name}", NULL, NULL, "url_param_missing"},
  };
  pl_client(v_undef());
  for (size_t i = 0; i < sizeof(CASES) / sizeof(CASES[0]); i++) {
    Context* ctx = pl_ctx(v_undef());
    voxgig_value* query = NULL == CASES[i][1] ? v_map() : cmap(1, CASES[i][1], v_str(CASES[i][2]));
    ctx->spec = spec_new(cmap(4, "base", v_str("http://h"), "path", v_str(CASES[i][0]),
                              "params", cmap(1, "id", v_str("u1")), "query", query));
    voxgig_list_push(voxgig_as_list(ctx->spec->authquery), v_str("api_key"));
    ctx->result = result_new(v_map());
    PNError* err = NULL;
    char* url = make_url_util(ctx, &err);
    CHECK_STR_EQ(err ? err->code : url, CASES[i][3], CASES[i][0]);
    CHECK(v_is_noval(getp(ctx->result->resmatch, "api_key")), "make_url: no credential in the match");
    if (NULL == err) free(url);
  }
}

static void test_make_url_a_null_in_a_list_or_a_map_of_the_query_goes_out_empty(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(v_undef());
  voxgig_value* query = cmap(2, "m", cmap(2, "a", v_int(1), "b", v_null()),
                             "q", clist(3, v_str("a"), v_null(), v_str("b")));
  ctx->spec = spec_new(cmap(3, "base", v_str("http://h"), "path", v_str("/x"), "query", query));
  ctx->result = result_new(v_map());
  PNError* err = NULL;
  char* url = make_url_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : url, "http://h/x?a=1&b=&q=a&q=&q=b", "make_url: an empty value for each null");
  if (NULL == err) free(url);
}

// OpenAPI's simple style, which a path and a header have where they declare none.
static void test_make_url_a_list_or_a_map_in_a_path_goes_out_in_the_simple_style(void) {
  const struct { voxgig_value* id; const char* want; } cases[] = {
    {clist(2, v_str("a"), v_str("b c")), "http://h/x/a,b%20c"},
    {cmap(3, "r", v_num(1), "g", v_bool(true), "n", v_null()), "http://h/x/g,true,r,1"},
    {v_str("a,b"), "http://h/x/a%2Cb"},
    {v_list(), "url_param_missing"},
  };
  pl_client(v_undef());
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    Context* ctx = pl_ctx(v_undef());
    ctx->spec = spec_new(cmap(3, "base", v_str("http://h"), "path", v_str("/x/{id}"),
                              "params", cmap(1, "id", cases[i].id)));
    ctx->result = result_new(v_map());
    PNError* err = NULL;
    char* url = make_url_util(ctx, &err);
    CHECK_STR_EQ(err ? err->code : url, cases[i].want, cases[i].want);
    if (NULL == err) free(url);
  }
}

// The one argument a point declares, named q.
static voxgig_value* pl_point(const char* kind, const char* style, voxgig_value* explode) {
  voxgig_value* own = cmap(2, "name", v_str("q"), "orig", v_str("q"));
  if (NULL != style) setp(own, "style", v_str(style));
  if (NULL != explode) setp(own, "explode", explode);
  return cmap(1, "args", cmap(1, kind, clist(1, own)));
}

// The path and the query of a request that sends a value in both, or its query.
static char* pl_url(voxgig_value* id, voxgig_value* val, voxgig_value* point, bool query) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(v_undef());
  ctx->point = point;
  ctx->spec = spec_new(cmap(4, "base", v_str("http://h"), "path", v_str("/x/{id}"),
                            "params", cmap(1, "id", id), "query", cmap(1, "q", v_share(val))));
  ctx->result = result_new(v_map());
  PNError* err = NULL;
  char* url = make_url_util(ctx, &err);
  if (NULL != err) return strdup(err->code);
  const char* part = strchr(url, '?');
  char* out = strdup(!query ? url + strlen("http://h/x/") : NULL == part ? "" : part + 1);
  free(url);
  return out;
}

static char* pl_asked(voxgig_value* val, voxgig_value* point, bool query) {
  return pl_url(v_share(val), val, point, query);
}

static void check_asked(const char* json, voxgig_value* point, bool query, const char* want) {
  char* got = pl_asked(json_parse(json), point, query);
  CHECK_STR_EQ(got, want, want);
  free(got);
}

static void test_a_list_or_a_map_inside_another_goes_out_as_its_json_text(void) {
  const struct { const char* val; const char* header; const char* path; const char* pairs[3]; } cases[] = {
    {"{\"a\":{\"b\":1}}", "a,{\"b\":1}", "a,%7B%22b%22%3A1%7D", {"a=%7B%22b%22%3A1%7D"}},
    {"[{\"a\":1},2]", "{\"a\":1},2", "%7B%22a%22%3A1%7D,2", {"q=%7B%22a%22%3A1%7D", "q=2"}},
    {"[[1,2],[3]]", "[1,2],[3]", "%5B1%2C2%5D,%5B3%5D", {"q=%5B1%2C2%5D", "q=%5B3%5D"}},
    {"{\"a\":[1,2]}", "a,[1,2]", "a,%5B1%2C2%5D", {"a=%5B1%2C2%5D"}},
    {"[[],{}]", "[],{}", "%5B%5D,%7B%7D", {"q=%5B%5D", "q=%7B%7D"}},
    {"[{\"t\":\"a\\\"b\",\"n\":null}]", "{\"t\":\"a\\\"b\",\"n\":null}",
     "%7B%22t%22%3A%22a%5C%22b%22%2C%22n%22%3Anull%7D", {"q=%7B%22t%22%3A%22a%5C%22b%22%2C%22n%22%3Anull%7D"}},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    char url[256] = "", cookie[256] = "";
    snprintf(url, sizeof(url), "%s?", cases[i].path);
    for (size_t j = 0; NULL != cases[i].pairs[j]; j++) {
      snprintf(url + strlen(url), sizeof(url) - strlen(url), "%s%s", 0 == j ? "" : "&", cases[i].pairs[j]);
      snprintf(cookie + strlen(cookie), sizeof(cookie) - strlen(cookie), "%s%s", 0 == j ? "" : "; ", cases[i].pairs[j]);
    }
    check_asked(cases[i].val, v_undef(), false, url);
    pl_client(v_undef());
    Context* ctx = pl_ctx(v_undef());
    ctx->point = pl_point("cookie", NULL, NULL);
    ctx->reqmatch = cmap(1, "q", json_parse(cases[i].val));
    ctx->ctrl->headers = cmap(1, "x-a", json_parse(cases[i].val));
    voxgig_value* headers = prepare_headers_util(ctx);
    CHECK_STR_EQ(get_str(headers, "x-a"), cases[i].header, cases[i].header);
    CHECK_STR_EQ(get_str(headers, "cookie"), cookie, cookie);
  }
}

static void test_a_list_or_a_map_inside_another_goes_out_so_under_each_style_of_a_query(void) {
  const char* names = "{\"a\":{\"b\":1},\"c\":[1,2]}";
  const char* items = "[{\"b\":1},[1,2],3]";
  const struct { const char* val; const char* style; bool whole; const char* want; } cases[] = {
    {names, "form", false, "a=%7B%22b%22%3A1%7D&c=%5B1%2C2%5D"},
    {names, "form", true, "q=a,%7B%22b%22%3A1%7D,c,%5B1%2C2%5D"},
    {items, "form", true, "q=%7B%22b%22%3A1%7D,%5B1%2C2%5D,3"},
    {items, "spaceDelimited", true, "q=%7B%22b%22%3A1%7D%20%5B1%2C2%5D%203"},
    {items, "pipeDelimited", true, "q=%7B%22b%22%3A1%7D%7C%5B1%2C2%5D%7C3"},
    {items, "tabDelimited", true, "q=%7B%22b%22%3A1%7D%09%5B1%2C2%5D%093"},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    voxgig_value* explode = cases[i].whole ? v_bool(false) : NULL;
    check_asked(cases[i].val, pl_point("query", cases[i].style, explode), true, cases[i].want);
  }
}

static void test_under_deep_object_a_list_of_plain_values_in_a_map_is_its_items(void) {
  static const char* CASES[][2] = {
    {"[500,1000]", "q%5Ba%5D=500%2C1000&"},
    {"[\"Brand\",\"a, b\"]", "q%5Ba%5D=Brand%2Ca%2C%20b&"},
    {"[1,null,true]", "q%5Ba%5D=1%2Ctrue&"},
    {"null", "q%5Ba%5D=&"},
    {"[]", ""},
    {"[null]", ""},
  };
  for (size_t i = 0; i < sizeof(CASES) / sizeof(CASES[0]); i++) {
    char val[64], want[96];
    snprintf(val, sizeof(val), "{\"a\":%s,\"z\":1}", CASES[i][0]);
    snprintf(want, sizeof(want), "%sq%%5Bz%%5D=1", CASES[i][1]);
    check_asked(val, pl_point("query", "deepObject", NULL), true, want);
  }
}

// The body that sends one field under deepObject, malloc'd, or NULL where the
// SDK has no such encoder.
static char* pl_body(const char* kind, voxgig_value* val) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(v_undef());
  ctx->op = operation_new(cmap(2, "name", v_str("create"), "input", v_str("data")));
  voxgig_value* field = cmap(2, "name", v_str("q"), "style", v_str("deepObject"));
  ctx->point = cmap(2, "transform", cmap(2, "req", v_str("`reqdata`"), "res", v_str("`body`")),
                    "body", cmap(2, "kind", v_str(kind), "fields", clist(1, field)));
  ctx->reqdata = cmap(1, "q", val);
  PNError* err = NULL;
  voxgig_value* body = prepare_body_util(ctx, &err);
  if (NULL != err) CHECK_STR_EQ(err->code, "body_codec_missing", "a body under deepObject");
  return NULL != err ? NULL : strdup(voxgig_as_string(body));
}

// The pairs as a URL or a form has them, or as the parts between a body's edges, malloc'd.
static char* pl_pairs(const char* pairs, const char* edge) {
  size_t cap = strlen(pairs) * 3 + 1024 * (NULL == edge ? 1 : 4);
  char* out = (char*)calloc(1, cap);
  char* text = strdup(pairs);
  size_t n = 0;
  for (char* at = text; '\0' != *at; n++) {
    char* end = at + strcspn(at, "&");
    char* next = '&' == *end ? end + 1 : end;
    *end = '\0';
    char* value = at + strcspn(at, "=");
    *value++ = '\0';
    size_t len = strlen(out);
    if (NULL != edge) {
      snprintf(out + len, cap - len, "%s\r\nContent-Disposition: form-data; name=\"%s\"\r\n\r\n%s\r\n",
               edge, at, value);
    } else {
      char* name = voxgig_escurl(v_str(at));
      char* sent = voxgig_escurl(v_str(value));
      snprintf(out + len, cap - len, "%s%s=%s", 0 == n ? "" : "&", name, sent);
      free(name);
      free(sent);
    }
    at = next;
  }
  free(text);
  if (NULL != edge) snprintf(out + strlen(out), cap - strlen(out), "%s--\r\n", edge);
  return out;
}

static void test_under_deep_object_a_list_or_a_map_goes_out_in_brackets(void) {
  // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
  static const char* CASES[][3] = {
    {"\"x y\"", "q=x y", NULL},
    {"{\"b\":1,\"c d\":\"x y\"}", "q[b]=1&q[c d]=x y", NULL},
    {"{\"b\":{\"d\":{\"e\":true},\"c\":2}}", "q[b][d][e]=true&q[b][c]=2", NULL},
    {"[\"x y\",2,false]", "q[]=x y&q[]=2&q[]=false", NULL},
    {"[{\"b\":\"p\",\"c\":2},{\"b\":\"r\"}]", "q[0][b]=p&q[0][c]=2&q[1][b]=r", NULL},
    {"[1,{\"b\":2},\"c\"]", "q[0]=1&q[1][b]=2&q[2]=c", NULL},
    {"[[1,2],[3]]", "q[0][]=1&q[0][]=2&q[1][]=3", NULL},
    {"{\"b\":[1,\"x y\"]}", "q[b][]=1&q[b][]=x y", "q[b]=1,x y"},
    {"{\"b\":{\"c\":[1,2]}}", "q[b][c][]=1&q[b][c][]=2", NULL},
    {"{\"b\":[{\"c\":1,\"d\":[2,3]},4]}", "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4", NULL},
    {"{\"b\":[[1],2]}", "q[b][0][]=1&q[b][1]=2", NULL},
    {"[null,1]", "q[]=1", NULL},
    {"[null,{\"b\":1,\"c\":null}]", "q[1][b]=1", NULL},
    {"{\"b\":null,\"c\":{\"d\":null},\"e\":[null]}", "", "q[b]="},
    {"{}", "", NULL},
    {"[]", "", NULL},
    {"{\"b\":{},\"c\":[],\"d\":[{}]}", "", NULL},
    {"{\"b\":\"\",\"c\":[\"\"]}", "q[b]=&q[c][]=", "q[b]=&q[c]="},
    {"{\"b\":2.50,\"c\":[{\"d\":9007199254740993}]}", "q[b]=2.5&q[c][0][d]=9007199254740993", NULL},
  };
  for (size_t i = 0; i < sizeof(CASES) / sizeof(CASES[0]); i++) {
    voxgig_value* val = json_parse(CASES[i][0]);
    char* query = pl_pairs(NULL == CASES[i][2] ? CASES[i][1] : CASES[i][2], NULL);
    for (int whole = 0; whole < 2; whole++) {
      voxgig_value* point = pl_point("query", "deepObject", whole ? v_bool(false) : NULL);
      char* got = pl_url(v_num(1), val, point, true);
      CHECK_STR_EQ(got, query, CASES[i][0]);
      free(got);
    }
    free(query);

    char* form = pl_body("form", val);
    char* pairs = pl_pairs(CASES[i][1], NULL);
    char* want = voxgig_re_replace("%20", pairs, "+");
    if (NULL != form) CHECK_STR_EQ(form, want, CASES[i][0]);
    free(form);
    free(pairs);
    free(want);

    char* parts = pl_body("multipart", val);
    if (NULL != parts) {
      size_t len = strcspn(parts, "\r");
      char edge[128];
      snprintf(edge, sizeof(edge), "%.*s", (int)('\0' == CASES[i][1][0] ? len - 2 : len), parts);
      want = pl_pairs(CASES[i][1], edge);
      CHECK_STR_EQ(parts, want, CASES[i][0]);
      free(want);
    }
    free(parts);
  }
}

static voxgig_value* prepared_headers(voxgig_value* call) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(v_undef());
  ctx->point = cmap(1, "args", cmap(1, "header", ub_arg("header", "tags", "X-Tags")));
  ctx->reqmatch = cmap(1, "tags", clist(2, v_str("a"), v_num(1)));
  ctx->ctrl->headers = call;
  return prepare_headers_util(ctx);
}

static void test_prepare_headers_a_header_goes_out_as_text_whatever_the_call_gives(void) {
  const struct { voxgig_value* given; const char* want; } cases[] = {
    {v_num(5), "5"}, {v_num(2.5), "2.5"}, {v_bool(false), "false"},
    {clist(3, v_str(""), v_str("a"), v_num(1)), ",a,1"}, {cmap(1, "a", v_num(1)), "a,1"},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    CHECK_STR_EQ(get_str(prepared_headers(cmap(1, "X-A", cases[i].given)), "X-A"), cases[i].want, cases[i].want);
  }
  voxgig_value* out = prepared_headers(cmap(1, "Cookie", clist(2, v_str("a=1"), v_str("b=2"))));
  CHECK_STR_EQ(get_str(out, "Cookie"), "a=1; b=2", "prepare_headers: the cookies of a list");
  CHECK_STR_EQ(get_str(out, "x-tags"), "a,1", "prepare_headers: the list of a declared header");
}

static void test_a_number_goes_out_as_javascript_writes_it(void) {
  const struct { voxgig_value* given; const char* text; } cases[] = {
    {v_num(12345678.9), "12345678.9"}, {v_num(0.0005), "0.0005"}, {v_num(0.00005), "0.00005"},
    {v_num(0.000001), "0.000001"}, {v_num(0.0000005), "5e-7"}, {v_num(-0.0000000015), "-1.5e-9"},
    {v_num(1767225600.123456), "1767225600.123456"}, {v_num(0.1 + 0.2), "0.30000000000000004"},
    {v_num(2.0), "2"}, {v_num(-0.0), "0"}, {v_num(1e20), "100000000000000000000"},
    {v_num(123456789012345683968.0), "123456789012345680000"}, {v_num(1e21), "1e+21"},
    {v_num(1.5e300), "1.5e+300"}, {v_int(INT64_C(9007199254740993)), "9007199254740993"},
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    voxgig_value* given = cases[i].given;
    const char* text = cases[i].text;
    char* sent = voxgig_escurl(v_str(text));
    char want[128];
    pl_client(v_undef());
    Context* ctx = pl_ctx(v_undef());
    ctx->spec = spec_new(cmap(4, "base", v_str("http://h"), "path", v_str("/x/{id}"),
                              "params", cmap(1, "id", v_share(given)),
                              "query", cmap(1, "q", clist(2, v_share(given), v_num(1)))));
    ctx->result = result_new(v_map());
    PNError* err = NULL;
    char* url = make_url_util(ctx, &err);
    snprintf(want, sizeof(want), "http://h/x/%s?q=%s&q=1", sent, sent);
    CHECK_STR_EQ(err ? err->code : url, want, "a number in the URL");
    if (NULL == err) free(url);

    ctx = pl_ctx(v_undef());
    ctx->point = cmap(1, "args", cmap(1, "cookie", ub_arg("cookie", "sid", "sid")));
    ctx->reqmatch = cmap(1, "sid", v_share(given));
    ctx->ctrl->headers = cmap(1, "x-a", v_share(given));
    voxgig_value* headers = prepare_headers_util(ctx);
    snprintf(want, sizeof(want), "sid=%s", sent);
    CHECK_STR_EQ(get_str(headers, "x-a"), text, "a number in a header");
    CHECK_STR_EQ(get_str(headers, "cookie"), want, "a number in a cookie");
    size_t len = 0;
    char* item = binary_item_text(given, &len);
    CHECK_STR_EQ(item, text, "a number in a form");
    free(item);
    free(sent);
  }
}

static voxgig_value* FX_SENT = NULL;
static voxgig_value* fx_record(Fetcher* s, Context* c, const char* u, voxgig_value* fd, PNError** e) {
  (void)s; (void)c; (void)u; *e = NULL;
  FX_SENT = voxgig_retain(getp(fd, "body"));
  return fh_response(200, v_undef(), v_undef());
}

static void test_done_cleaned_explain_keeps_the_body_size_never_a_sensitive_field(void) {
  const char* field = "CANARY-PW-j4k8m2n6p0";
  pl_client(v_undef());
  util_with(fx_record);
  Context* ctx = pl_ctx(cmap(1, "explain", v_map()));
  ctx->spec = spec_new(cmap(6, "base", v_str("http://h"), "path", v_str("a"),
                            "method", v_str("POST"), "headers", v_map(), "step", v_str("s"),
                            "body", cmap(2, "password", v_str(field), "title", v_str("t"))));
  PNError* err = NULL;
  make_request_util(ctx, &err);
  setp(ctx->ctrl->explain, "spec", spec_to_value(ctx->spec));
  ctx->result->ok = true;
  done_util(ctx, &err);
  CHECK(voxgig_is_string(FX_SENT) && strstr(voxgig_as_string(FX_SENT), field),
        "explain: the transport was handed the field");
  char* text = voxgig_jsonify(ctx->ctrl->explain, NULL);
  CHECK(text && strstr(text, "fetchdef") && !strstr(text, field),
        "explain: a field under a sensitive name never leaves in the cleaned record");
  free(text);
  voxgig_value* fetchdef = getp(ctx->ctrl->explain, "fetchdef");
  int64_t size = -1;
  CHECK(get_i64(fetchdef, "bodySize", &size) && voxgig_is_string(FX_SENT) &&
        size == (int64_t)voxgig_string_len(FX_SENT), "explain: the size of the body sent");
  CHECK(v_is_noval(getp(fetchdef, "body")), "explain: no body in the cleaned fetch definition");
  CHECK(v_eq(getp(fetchdef, "method"), v_str("POST")), "explain: the method kept");
}

// =============================================================================
// done / make_error
// =============================================================================

static void test_done_returns_resdata_on_success(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(NULL);
  ctx->result = result_new(cmap(2, "ok", v_bool(true), "resdata", cmap(1, "id", v_str("i1"))));
  PNError* err = NULL;
  voxgig_value* out = done_util(ctx, &err);
  CHECK(err == NULL, "done ok: no error");
  CHECK_STR_EQ(get_str(out, "id"), "i1", "done ok: resdata.id");
}

static void test_done_errors_when_not_ok(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(NULL);
  ctx->result = result_new(cmap(1, "ok", v_bool(false)));
  PNError* err = NULL;
  done_util(ctx, &err);
  CHECK(err != NULL, "done not-ok: expected an error");
}

static void test_make_error_returns_resdata_when_throw_false(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(cmap(1, "throw", v_bool(false)));
  ctx->result = result_new(cmap(2, "ok", v_bool(false), "resdata", v_str("fallback")));
  PNError* out = NULL;
  voxgig_value* ret = make_error_util(ctx, context_make_error(ctx, "test_code", "test message"), &out);
  CHECK(out == NULL, "make_error throw=false: no error out");
  CHECK(v_eq(ret, v_str("fallback")), "make_error throw=false: returns resdata");
}

static void test_make_error_records_to_ctrl_explain(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(cmap(2, "explain", v_map(), "throw", v_bool(false)));
  ctx->result = result_new(cmap(1, "ok", v_bool(false)));
  PNError* out = NULL;
  make_error_util(ctx, context_make_error(ctx, "x", "x"), &out);
  CHECK(!v_is_noval(getp(ctx->ctrl->explain, "err")), "make_error: explain.err recorded");
}

// =============================================================================
// feature_add
// =============================================================================

static void test_feature_add_appends_by_default(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(NULL);
  size_t start = PL_CLIENT->features_len;
  feature_add_util(ctx, feature_base_new());
  CHECK_INT_EQ(PL_CLIENT->features_len, (int64_t)(start + 1), "feature_add: appended");
  Feature* last = PL_CLIENT->features[PL_CLIENT->features_len - 1];
  CHECK_STR_EQ(last->vt->name(last), "base", "feature_add: last is base");
}

static void test_feature_add_ordering_before_after_replace(void) {
  pl_client(v_undef());
  Context* ctx = pl_ctx(NULL);
  PL_CLIENT->features_len = 0;
  char buf[256];

  feature_add_util(ctx, named("a", NULL));
  feature_add_util(ctx, named("b", NULL));
  names_join(PL_CLIENT, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "a,b", "feature_add ordering: setup");

  feature_add_util(ctx, named("z1", cmap(1, "__before__", v_str("b"))));
  names_join(PL_CLIENT, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "a,z1,b", "feature_add ordering: __before__");

  feature_add_util(ctx, named("z2", cmap(1, "__after__", v_str("a"))));
  names_join(PL_CLIENT, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "a,z2,z1,b", "feature_add ordering: __after__");

  feature_add_util(ctx, named("z3", cmap(1, "__replace__", v_str("z1"))));
  names_join(PL_CLIENT, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "a,z2,z3,b", "feature_add ordering: __replace__");

  feature_add_util(ctx, named("z4", cmap(1, "__before__", v_str("missing"))));
  names_join(PL_CLIENT, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "a,z2,z3,b,z4", "feature_add ordering: fallback append");
}

// =============================================================================
// prepare_auth
// =============================================================================

static void test_prepare_auth_guards_missing_spec(void) {
  pl_client(credential("K", NULL, NULL));
  Context* ctx = pl_ctx(NULL);
  ctx->spec = NULL;
  PNError* err = NULL;
  prepare_auth_util(ctx, &err);
  CHECK_STR_EQ(err ? err->code : "", "auth_no_spec", "prepare_auth: no spec");
}

// Where this SDK's prepare_auth puts the credential. The API's own scheme
// decides the container and the name, so the cases read them from a probe
// run instead of assuming the authorization header. `pair` is the
// `<scheme>=` lead-in of a cookie credential, which rides the header bag
// under "cookie"; it is empty for a header or query credential.
typedef struct {
  bool found;
  bool query;
  char name[128];
  char value[256];
  char pair[128];
} PlCred;

// A cookie credential as prepare_auth writes it for the probe key: one
// `<scheme>=K` pair and nothing else.
static bool pl_cookie_pair(const char* text) {
  const char* eq = strchr(text, '=');
  return NULL != eq && eq != text && NULL == strchr(text, ';') && 0 == strcmp(eq + 1, "K");
}

// The scheme the cases run on: the client's own, the first where its options
// name none, or where it signs, the one keyed pins in its place. Borrowed;
// NULL where none.
static voxgig_value* pl_scheme(void) {
  voxgig_value* given = keyed(NULL, PLACING);
  voxgig_value* scheme = NULL == given ? NULL : scheme_of(given);
  return NULL == scheme && NULL != given ? ct_primary() : scheme;
}

// The scheme the cases run on decides what goes out: a key or a token as it
// is, HTTP Basic the user and password joined and base64-encoded (RFC 7617).
static bool pl_basic(void) {
  voxgig_value* scheme = pl_scheme();
  return NULL != scheme && v_str_eq(getp(scheme, "kind"), "basic");
}

// What a credential of key and pass is sent as. Malloc'd.
static char* pl_sent(const char* key, const char* pass) {
  if (!pl_basic()) return strdup(key);
  char pair[256];
  snprintf(pair, sizeof(pair), "%s:%s", key, pass);
  return clean_base64(pair);
}

// Options giving the first scheme's slots key and pass, beside these auth options.
static voxgig_value* pl_opts(const char* key, const char* pass, voxgig_value* auth) {
  voxgig_value* opts = credential(key, pass, NULL);
  if (NULL != auth) place(opts, "auth", auth, false);
  return opts;
}

static voxgig_value* pl_auth(const char* prefix) {
  return cmap(1, "prefix", v_str(prefix));
}

static voxgig_value* pl_bag(Spec* spec, bool query) {
  return query ? spec->query : spec->headers;
}

// Runs prepare_auth once over empty headers and query, and reports which it
// wrote to, and under what name. Not found is a public API, a legitimate shape.
static PlCred pl_auth_probe(voxgig_value* sdkopts) {
  PlCred cred;
  memset(&cred, 0, sizeof(cred));
  pl_client(sdkopts);
  Context* ctx = pl_ctx(NULL);
  ctx->spec = auth_spec(v_undef());
  PNError* err = NULL;
  prepare_auth_util(ctx, &err);
  if (err) return cred;
  for (int q = 0; q < 2; q++) {
    voxgig_value* bag = pl_bag(ctx->spec, 1 == q);
    if (!voxgig_is_map(bag) || 0 == voxgig_as_map(bag)->len) continue;
    voxgig_map* m = voxgig_as_map(bag);
    voxgig_value* v = m->entries[0].value;
    cred.found = true;
    cred.query = 1 == q;
    snprintf(cred.name, sizeof(cred.name), "%s", m->entries[0].key);
    snprintf(cred.value, sizeof(cred.value), "%s", voxgig_is_string(v) ? voxgig_as_string(v) : "");
    if (!cred.query && 0 == strcmp(cred.name, "cookie") && pl_cookie_pair(cred.value)) {
      snprintf(cred.pair, sizeof(cred.pair), "%.*s", (int)(strlen(cred.value) - 1), cred.value);
    }
    return cred;
  }
  return cred;
}

static PlCred pl_auth_credential(void) {
  return pl_auth_probe(keyed(pl_opts("K", NULL, pl_auth("Bearer")), PLACING));
}

// Every credential this SDK could place: each slot its scheme binds set, so
// something lands unless the API is public.
static PlCred pl_auth_any_credential(void) {
  return pl_auth_probe(keyed(pl_opts("K", "S", pl_auth("Bearer")), PLACING));
}

// Runs prepare_auth over a fresh spec, seeding the credential's slot first
// when seed is not NULL, and returns what is left there: NULL when nothing.
static const char* pl_auth_placed(voxgig_value* sdkopts, const char* seed) {
  PlCred cred = pl_auth_credential();
  if (!cred.found) return NULL;
  pl_client(keyed(sdkopts, PLACING));
  Context* ctx = pl_ctx(NULL);
  ctx->spec = auth_spec(v_undef());
  if (seed) {
    // cred.pair keeps a cookie seed from reading as a stranger's cookie.
    char seeded[256];
    snprintf(seeded, sizeof(seeded), "%s%s", cred.pair, seed);
    setp(pl_bag(ctx->spec, cred.query), cred.name, v_str(seeded));
  }
  PNError* err = NULL;
  prepare_auth_util(ctx, &err);
  CHECK(NULL == err, "prepare_auth: no error");
  voxgig_value* left = getp(pl_bag(ctx->spec, cred.query), cred.name);
  return v_is_noval(left) ? NULL : (voxgig_is_string(left) ? voxgig_as_string(left) : "");
}

// Without this the cases below cannot fail for an SDK whose credential the
// probe misses: every one of them takes the public-API path instead.
static void test_prepare_auth_probe_finds_the_credential_this_sdk_places(void) {
  CHECK(pl_auth_credential().found == pl_auth_any_credential().found,
        "prepare_auth: the probe missed a credential this SDK places");
  // A static scheme that does not sign places a credential, so the probe finds one.
  voxgig_value* scheme = pl_scheme();
  CHECK(NULL == scheme || !ct_kinded(scheme, PLACING) || pl_auth_credential().found,
        "prepare_auth: the probe found no credential, where the scheme the cases run on places one");
}

static void test_prepare_auth_credential_placed_where_this_api_puts_it(void) {
  voxgig_value* sdkopts = pl_opts("K", NULL, pl_auth("Bearer"));
  PlCred cred = pl_auth_credential();
  if (!cred.found) {
    CHECK(NULL == pl_auth_placed(sdkopts, NULL), "prepare_auth: a public api places nothing");
    return;
  }
  if ('\0' != cred.pair[0]) {
    // A cookie credential is a `<scheme>=<key>` pair, with no room for a prefix.
    CHECK(pl_cookie_pair(cred.value), "prepare_auth: a cookie pair");
    return;
  }
  // A header credential is prefix-joined; a query credential is the raw key.
  char* sent = pl_sent("K", "");
  char want[300];
  snprintf(want, sizeof(want), "%s%s", cred.query ? "" : "Bearer ", cred.query ? "K" : sent);
  CHECK_STR_EQ(cred.value, want, "prepare_auth: the credential where this api puts it");
  free(sent);
}

static void test_prepare_auth_raw_credential_empty_prefix_as_is(void) {
  PlCred cred = pl_auth_credential();
  const char* placed = pl_auth_placed(pl_opts("K", NULL, pl_auth("")), NULL);
  if (!cred.found) {
    CHECK(NULL == placed, "prepare_auth: a public api places nothing");
    return;
  }
  char* sent = pl_sent("K", "");
  char want[300];
  snprintf(want, sizeof(want), "%s%s", cred.pair, sent);
  CHECK_STR_EQ(placed, want, "prepare_auth: raw credential");
  free(sent);
}

// Where no credential is placed, what holds the scheme's name is the caller's
// and goes out.
static void pl_auth_left(const char* left, const char* what) {
  PlCred cred = pl_auth_credential();
  char want[256];
  snprintf(want, sizeof(want), "%sstale", cred.pair);
  if (cred.found) CHECK_STR_EQ(left, want, what);
  else CHECK(NULL == left, what);
}

static void test_prepare_auth_empty_credential_places_none(void) {
  pl_auth_left(pl_auth_placed(pl_opts("", NULL, pl_auth("Bearer")), "stale"),
               "prepare_auth: an empty credential places none");
}

static void test_prepare_auth_switched_off_places_no_credential(void) {
  pl_auth_left(pl_auth_placed(pl_opts("K", NULL, cmap(1, "active", v_bool(false))), "stale"),
               "prepare_auth: auth switched off places no credential");
}

static void test_prepare_auth_missing_credential_places_none(void) {
  voxgig_value* sdkopts = pl_opts(NULL, NULL, pl_auth("Bearer"));
  pl_client(keyed(sdkopts, PLACING));
  voxgig_value* options = sdk_options(PL_CLIENT);
  const char* ids[7];
  slot_ids(pl_scheme(), ids);
  for (size_t i = 0; NULL != ids[i]; i++) {
    char* path = path_of(ids[i]);
    voxgig_value* held = NULL;
    bool set = option_lookup(options, path, &held) && voxgig_is_string(held) &&
      '\0' != voxgig_as_string(held)[0];
    free(path);
    if (set) {
      fprintf(stderr, "skip: this SDK's config sets a credential\n");
      return;
    }
  }
  pl_auth_left(pl_auth_placed(sdkopts, "stale"), "prepare_auth: a missing credential places none");
}

// What a request holds beside a credential of this name: under another name, the
// name in the other case, and the name itself, a cookie's in the header as spelled.
static voxgig_value* pl_seeded(PlCred cred, const char* name, const char* upper, const char* key, const char* own) {
  char pairs[512];
  snprintf(pairs, sizeof(pairs), "other=1; %s=2; %s=%s", upper, name, own);
  if (cred.query) return cmap(3, "other", v_str("1"), upper, v_str("2"), name, v_str(own));
  if ('\0' != cred.pair[0]) return cmap(1, key, v_str(pairs));
  return cmap(2, "x-other", v_str("1"), key, v_str(own));
}

// A header's name has no case, the header that holds the cookies included; a
// cookie's and a query parameter's name has one. A query argument gives way.
static void test_prepare_auth_replaces_the_callers_and_what_a_call_passes_stays(void) {
  PlCred cred = pl_auth_credential();
  if (!cred.found) return;
  bool cookie = '\0' != cred.pair[0];
  char name[128], upper[128];
  snprintf(name, sizeof(name), "%.*s", cookie ? (int)strlen(cred.pair) - 1 : (int)sizeof(name) - 1,
    cookie ? cred.pair : cred.name);
  bool low = false;
  for (const char* c = name; '\0' != *c; c++) low = low || ('a' <= *c && *c <= 'z');
  for (size_t i = 0; i <= strlen(name); i++) {
    upper[i] = (char)(low ? ascii_upper((unsigned char)name[i]) : ascii_lower((unsigned char)name[i]));
  }
  const char* where = cred.query ? "query" : cookie ? "cookie" : "header";
  char* sent = pl_sent("K", "");
  for (int own = 0; own < 2; own++) {
    voxgig_value* seeded = pl_seeded(cred, name, upper, cookie ? "Cookie" : upper, "stale");
    pl_client(keyed(pl_opts("K", NULL, pl_auth("")), PLACING));
    Context* ctx = pl_ctx(NULL);
    ctx->spec = auth_spec(v_undef());
    if (cred.query) ctx->spec->query = v_clone(seeded);
    else ctx->spec->headers = v_clone(seeded);
    ctx->point = cmap(1, "args", cmap(1, where, clist(1, cmap(2, "name", v_str("own"), "orig", v_str(name)))));
    ctx->reqmatch = own ? cmap(1, "own", v_str("stale")) : v_map();
    PNError* err = NULL;
    prepare_auth_util(ctx, &err);
    CHECK(NULL == err, "prepare_auth: no error");
    voxgig_value* want = own && !cred.query ? seeded
      : pl_seeded(cred, name, upper, cookie ? "cookie" : name, sent);
    char* got = voxgig_jsonify(pl_bag(ctx->spec, cred.query), NULL);
    char* wanted = voxgig_jsonify(want, NULL);
    CHECK_STR_EQ(got, wanted, own ? "prepare_auth: what a call passes stays" :
      "prepare_auth: the credential replaces the caller's");
    free(got);
    free(wanted);
  }
  free(sent);
}

// HTTP Basic joins the user with a password, which may be empty (RFC 7617).
static void test_prepare_auth_basic_sends_the_user_with_a_blank_password(void) {
  PlCred cred = pl_auth_credential();
  if (pl_basic() && !cred.found) {
    CHECK(false, "prepare_auth: the scheme the cases run on is HTTP Basic, and the probe found no credential");
    return;
  }
  if (!pl_basic() || cred.query || '\0' != cred.pair[0]) {
    printf("SKIP HTTP Basic: the scheme the cases run on is not HTTP Basic in a header\n");
    return;
  }
  const char* pairs[][3] = { {"K", "S", "K:S"}, {"K", NULL, "K:"}, {"K", "", "K:"} };
  for (size_t i = 0; i < 3; i++) {
    char* encoded = clean_base64(pairs[i][2]);
    char want[300];
    snprintf(want, sizeof(want), "Basic %s", encoded);
    CHECK_STR_EQ(pl_auth_placed(pl_opts(pairs[i][0], pairs[i][1], pl_auth("Basic")), NULL), want,
      "prepare_auth: HTTP Basic joins the user and the password");
    free(encoded);
  }
  pl_auth_left(pl_auth_placed(pl_opts("", "S", pl_auth("Basic")), "stale"),
               "prepare_auth: HTTP Basic with no user places none");
}

// =============================================================================

// ---- feature order (array form + test-first default) -----------------------

// The config declares each feature named here, and the server the options
// name: make_options refuses any other. The context make_options ran on, which
// carries the table it built.
static Context* make_opts_feature(voxgig_value* feature) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.client = PL_CLIENT;
  cs.utility = PL_UTIL;
  cs.options = at_path(cmap(1, "feature", feature));
  char* path = path_of("server.name");
  voxgig_value* named = NULL;
  voxgig_value* server = cmap(1, "url", v_str("https://order.example.test"));
  if (option_lookup(cs.options, path, &named)) setp(server, "name", voxgig_retain(named));
  free(path);
  cs.config = cmap(3, "options", v_map(), "servers", clist(1, server), "feature", cmap(4,
    "cache", v_map(), "metrics", v_map(), "retry", v_map(), "test", v_map()));
  Context* ctx = make_context_util(cs, NULL);
  make_options_util(ctx, NULL);
  return ctx;
}

// Of the active ones, as the constructor reads it: an option filled in names
// its feature too.
static void order_join(Context* ctx, char* out, size_t n) {
  voxgig_value* order = option_value(ctx, DERIVED.featureorder);
  out[0] = '\0';
  if (v_is_list(order)) {
    voxgig_list* l = voxgig_as_list(order);
    for (size_t i = 0; i < l->len; i++) {
      if (!v_is_str(l->items[i])) continue;
      const char* name = voxgig_as_string(l->items[i]);
      voxgig_value* active = feature_option(ctx, name, "active");
      if (voxgig_is_bool(active) && voxgig_as_bool(active)) {
        if ('\0' != out[0]) strncat(out, ",", n - strlen(out) - 1);
        strncat(out, name, n - strlen(out) - 1);
      }
      voxgig_release(active);
    }
  }
}

static void test_feature_order_map_is_test_first(void) {
  pl_client(v_undef());
  Context* ctx = make_opts_feature(cmap(2,
    "metrics", cmap(1, "active", v_bool(true)),
    "test", cmap(1, "active", v_bool(true))));
  char buf[128];
  order_join(ctx, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "test,metrics", "feature order: map is test-first");
}

static void test_feature_order_array_is_explicit(void) {
  pl_client(v_undef());
  Context* ctx = make_opts_feature(clist(2,
    cmap(2, "name", v_str("metrics"), "active", v_bool(true)),
    cmap(2, "name", v_str("test"), "active", v_bool(true))));
  char buf[128];
  order_join(ctx, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "metrics,test", "feature order: array is explicit");
  // the list is normalized to a map for merge/init, opts preserved.
  bool ma = false, ta = false;
  CHECK(get_bool(feature_options(ctx, "metrics"), "active", &ma) && ma,
        "feature order: array metrics.active preserved");
  CHECK(get_bool(feature_options(ctx, "test"), "active", &ta) && ta,
        "feature order: array test.active preserved");
}

static void test_feature_order_map_no_test_is_sorted(void) {
  pl_client(v_undef());
  Context* ctx = make_opts_feature(cmap(2,
    "retry", cmap(1, "active", v_bool(true)),
    "cache", cmap(1, "active", v_bool(true))));
  char buf[128];
  order_join(ctx, buf, sizeof(buf));
  CHECK_STR_EQ(buf, "cache,retry", "feature order: map no-test is sorted");
}

// =============================================================================
// make_point: allow.op
// =============================================================================

static voxgig_value* AP_PLAIN;
static voxgig_value* AP_AUDIO;

static voxgig_value* ap_point(const char* allow, voxgig_value* reqmatch, PNError** err) {
  pl_client(NULL);
  Context* ctx = pl_ctx(v_map());
  ctx->op = operation_new(cmap(4, "entity", v_str("episode"), "name", v_str("load"),
                               "input", v_str("match"), "points", clist(2, AP_PLAIN, AP_AUDIO)));
  // A context built by hand: its own options, and no table.
  ctx->options = at_path(cmap(1, "allow", cmap(1, "op", clist(1, v_str(allow)))));
  ctx->optable = NULL;
  ctx->reqmatch = reqmatch;
  ctx->mtch = v_map();
  *err = NULL;
  return make_point_util(ctx, err);
}

static const char* ap_code(const char* allow, voxgig_value* reqmatch) {
  PNError* err = NULL;
  ap_point(allow, reqmatch, &err);
  return err ? err->code : "";
}

static bool ap_is(const char* allow, voxgig_value* reqmatch, voxgig_value* want) {
  PNError* err = NULL;
  voxgig_value* got = ap_point(allow, reqmatch, &err);
  return NULL == err && NULL != got && v_eq(got, want);
}

static void test_make_point_allow_entry_may_name_an_action(void) {
  AP_PLAIN = cmap(3, "method", v_str("GET"), "parts", clist(2, v_str("episode"), v_str("{id}")),
                  "select", cmap(1, "exist", clist(1, v_str("id"))));
  AP_AUDIO = cmap(3, "method", v_str("GET"),
                  "parts", clist(3, v_str("episode"), v_str("{id}"), v_str("audio")),
                  "select", cmap(2, "exist", clist(1, v_str("id")), "$action", v_str("audio")));
  voxgig_value* audio = cmap(2, "$action", v_str("audio"), "id", v_str("e1"));
  voxgig_value* record = cmap(1, "id", v_str("e1"));

  CHECK(ap_is("episode.load:audio", audio, AP_AUDIO), "allow episode.load:audio admits the action");
  CHECK_STR_EQ(ap_code("episode.load:audio", record), "point_op_allow",
               "allow episode.load:audio refuses the plain op");
  CHECK(ap_is("Episode.Load:AUDIO", audio, AP_AUDIO), "allow matches any case");
  CHECK_STR_EQ(ap_code("episode.load:video", audio), "point_op_allow",
               "allow episode.load:video refuses audio");
  CHECK(ap_is("episode.load", audio, AP_AUDIO), "allow episode.load admits its actions");
  CHECK(ap_is("load", audio, AP_AUDIO), "allow load admits its actions");
  CHECK(ap_is("load", record, AP_PLAIN), "allow load admits the plain op");
  CHECK_STR_EQ(ap_code("list", record), "point_op_allow", "allow list refuses load");

  PNError* err = NULL;
  ap_point("episode.load:video", audio, &err);
  CHECK(err && strstr(err->msg, "Operation \"load:audio\""), "allow refusal names load:audio");
}

static voxgig_value* marked_chunk(void* ud, voxgig_value* arg) {
  int* left = (int*)ud;
  (void)arg;
  return 0 < (*left)-- ? v_str("\xEF\xBB\xBF{\"id\":\"e1\"}") : v_undef();
}

static void test_result_body_reads_a_file_points_json_error_past_a_byte_order_mark(void) {
  pl_client(v_undef());
  int left = 1;
  Context* ctx = pl_ctx(NULL);
  ctx->point = cmap(1, "response", cmap(2, "kind", v_str("raw"), "binary", v_bool(true)));
  ctx->response = response_new(cmap(2, "status", v_num(422), "stream", vfn(marked_chunk, &left)));
  ctx->result = result_new(cmap(1, "status", v_num(422)));
  result_body_util(ctx);
  CHECK(v_str_eq(getp(ctx->result->body, "id"), "e1"), "the record of a file point's error");
}

// =============================================================================
// an answer and its body
// =============================================================================
// A transport may answer with its json alone, as the README's does.

typedef struct {
  voxgig_value* more;
  int calls;
} PlAnswer;

static voxgig_value* an_record(void* ud, voxgig_value* arg) {
  (void)arg;
  ((PlAnswer*)ud)->calls++;
  return cmap(1, "id", v_str("mock01"));
}

static voxgig_value* an_fetch(void* ud, voxgig_value* arg) {
  (void)arg;
  voxgig_value* res = cmap(4, "status", v_num(200), "statusText", v_str("OK"),
    "headers", v_map(), "json", vfn(an_record, ud));
  voxgig_map* more = voxgig_as_map(((PlAnswer*)ud)->more);
  for (size_t i = 0; i < more->len; i++) setp(res, more->entries[i].key, more->entries[i].value);
  return res;
}

static void check_outcome(voxgig_value* ok, voxgig_value* body, bool want_ok, bool want_body, const char* what) {
  bool got = voxgig_is_bool(ok) && voxgig_as_bool(ok);
  bool read = want_body ? v_eq(body, cmap(1, "id", v_str("mock01"))) : v_is_noval(body);
  char msg[200];
  snprintf(msg, sizeof(msg), "%s: ok %d, body %s", what, got, voxgig_stringify(body, -1));
  CHECK(want_ok == got && read, msg);
}

static void read_answers(bool cached) {
  static const struct {
    const char* name;
    bool ok;
    bool body;
    const char* code;
    // The calls of json in two operations and two raw requests, without the
    // cache and with it.
    int calls;
    int cached;
  } CASES[] = {
    {"names no body", true, true, "", 4, 2},
    {"a null body", true, false, "", 0, 0},
    {"a 204", true, false, "", 0, 0},
    {"no length", true, false, "", 0, 0},
    {"an HTTP failure", false, true, "request_status", 4, 4},
  };
  voxgig_value* more[] = {
    v_map(),
    cmap(1, "body", v_null()),
    cmap(1, "status", v_num(204)),
    cmap(1, "headers", cmap(1, "Content-Length", v_str("0"))),
    cmap(1, "status", v_num(500)),
  };
  for (size_t i = 0; i < sizeof(CASES) / sizeof(CASES[0]); i++) {
    PlAnswer answer = {more[i], 0};
    // A project may start retry or the cache for every client.
    voxgig_value* feature = cmap(2, "retry", cmap(1, "active", v_bool(false)),
      "cache", cmap(2, "active", v_bool(cached), "ttl", v_num(10000)));
    PNError* err = NULL;
    PL_CLIENT = projectname_sdk_new(at_path(cmap(4, "base", v_str("http://h"), "auth", cmap(1, "active", v_bool(false)),
      "feature", feature, "system", cmap(1, "fetch", vfn(an_fetch, &answer)))), &err);
    CHECK(PL_CLIENT != NULL, err ? err->msg : "a client");
    if (!PL_CLIENT) return;
    PL_UTIL = sdk_get_utility(PL_CLIENT);

    for (int round = 0; round < 2; round++) {
      char what[120];
      Context* ctx = pl_ctx(NULL);
      ctx->spec = req_spec();
      make_request_util(ctx, &err);
      CHECK(err == NULL, "no request error");
      make_response_util(ctx, &err);
      CHECK(err == NULL, "no response error");
      snprintf(what, sizeof(what), "%s%s, an operation", CASES[i].name, cached ? ", cached" : "");
      check_outcome(v_bool(ctx->result->ok), ctx->result->body, CASES[i].ok, CASES[i].body, what);
      CHECK_STR_EQ(ctx->result->err ? ctx->result->err->code : "", CASES[i].code, what);

      voxgig_value* res = sdk_direct(PL_CLIENT, cmap(1, "path", v_str("b")), &err);
      CHECK(err == NULL, "no direct error");
      snprintf(what, sizeof(what), "%s%s, a raw request", CASES[i].name, cached ? ", cached" : "");
      check_outcome(getp(res, "ok"), getp(res, "data"), CASES[i].ok, CASES[i].body, what);
    }
    CHECK_INT_EQ(answer.calls, cached ? CASES[i].cached : CASES[i].calls, CASES[i].name);
  }
}

static void test_an_answer_is_read_by_its_json_unless_it_says_it_has_no_body(void) {
  read_answers(false);
}

static void test_an_answer_reads_the_same_through_the_cache(void) {
  if (!fh_has_feature("cache")) {
    printf("SKIP [an_answer_reads_the_same_through_the_cache]: no cache in this SDK\n");
    return;
  }
  read_answers(true);
}

// =============================================================================
// a transform that is one path
// =============================================================================

static voxgig_value* op_record(void) {
  return cmap(3, "id", v_str("item0"), "list",
    clist(2, v_num(1), cmap(1, "deep", v_num(2.5))), "none", v_null());
}

static void op_change(voxgig_value* data) {
  setp(voxgig_getelem(getp(data, "list"), v_int(1), v_undef()), "deep", v_str("changed"));
  setp(data, "id", v_str("changed"));
}

// Gives each operation the test's own endpoint, and keeps what it resolved to.
typedef struct {
  Feature base;
  bool asked;
  bool write;
  voxgig_value* parts;
  voxgig_value* args;
  char* text; // The context of a call that failed
  voxgig_value* sent;
  voxgig_value* body;
  voxgig_value* resdata;
} OpDriver;

static const char* op_driver_name(Feature* f) { (void)f; return "driver"; }

static void op_driver_hook(Feature* f, const char* name, Context* ctx) {
  OpDriver* d = (OpDriver*)f;
  if (0 == strcmp(name, "PrePoint")) {
    d->asked = true;
    ctx_out_set_point_val(ctx, cmap(5, "method", v_str(0 == strcmp(ctx->op->name, "load") ? "GET" : "POST"),
      "parts", v_clone(d->parts), "params", v_list(), "args", v_clone(d->args),
      "transform", cmap(2, "req", v_str("`reqdata`"), "res", v_str("`body.items`"))));
  }
  if (0 == strcmp(name, "PreUnexpected")) d->text = context_str(ctx);
  if (d->write && 0 == strcmp(name, "PreRequest")) op_change(ctx->spec->body);
  // The context ends with the call.
  if (0 == strcmp(name, "PreDone")) {
    d->body = voxgig_retain(ctx->result->body);
    d->resdata = voxgig_retain(ctx->result->resdata);
  }
}

static const FeatureVT OP_DRIVER_VT = {
  op_driver_name, nf_active, NULL, nf_init, op_driver_hook, NULL,
};

static voxgig_value* op_fetch(void* ud, voxgig_value* arg) {
  voxgig_value* body = getp(voxgig_getelem(arg, v_int(1), v_undef()), "body");
  voxgig_list_push(voxgig_as_list(((OpDriver*)ud)->sent), body);
  return cmap(4, "status", v_num(200), "statusText", v_str("OK"), "headers", v_map(),
    "json", json_thunk(cmap(1, "items", op_record())));
}

// Its hooks are the test's alone, so that no feature of the project takes a part.
static OpDriver* op_driver(bool clean) {
  OpDriver* d = (OpDriver*)calloc(1, sizeof(OpDriver));
  d->base.vt = &OP_DRIVER_VT;
  d->parts = clist(1, v_str("a"));
  d->args = v_map();
  d->sent = v_list();
  voxgig_value* feature = cmap(2, "retry", cmap(1, "active", v_bool(false)),
    "cache", cmap(1, "active", v_bool(false)));
  PNError* err = NULL;
  PL_CLIENT = projectname_sdk_new(at_path(cmap(5, "base", v_str("http://h"), "auth", cmap(1, "active", v_bool(false)),
    "clean", cmap(1, "active", v_bool(clean)), "feature", feature,
    "system", cmap(1, "fetch", vfn(op_fetch, d)))), &err);
  CHECK(NULL != PL_CLIENT, err ? err->msg : "one path: a client");
  PL_CLIENT->features = (Feature**)calloc(1, sizeof(Feature*));
  PL_CLIENT->features[0] = (Feature*)d;
  PL_CLIENT->features_len = PL_CLIENT->features_cap = 1;
  return d;
}

// A new entity that has the operation, or NULL where none has it.
static Entity* op_entity(const char* op) {
  voxgig_map* names = voxgig_as_map(getp(make_config(), "entity"));
  for (size_t i = 0; i < names->len; i++) {
    voxgig_value* found = getp(getp(names->entries[i].value, "op"), op);
    if (voxgig_is_map(found)) return sdk_entity(PL_CLIENT, names->entries[i].key, NULL);
  }
  printf("SKIP [%s]: no entity of this SDK has it\n", op);
  return NULL;
}

static Entity* op_call(Entity* e, const char* op, voxgig_value* arg, voxgig_value* ctrl, PNError** err) {
  const EntityVT* vt = e->vt;
  Entity* (*call)(Entity*, voxgig_value*, voxgig_value*, PNError**) =
    0 == strcmp(op, "load") ? vt->load : 0 == strcmp(op, "create") ? vt->create
    : 0 == strcmp(op, "update") ? vt->update : 0 == strcmp(op, "patch") ? vt->patch : vt->remove;
  return call(e, arg, ctrl, err);
}

// The entity the operation resolves to, or NULL where none has it.
static Entity* op_run(OpDriver* d, const char* op, voxgig_value* arg, voxgig_value* ctrl) {
  Entity* e = op_entity(op);
  if (NULL == e) return NULL;
  PNError* err = NULL;
  d->asked = false;
  Entity* got = op_call(e, op, arg, ctrl, &err);
  CHECK(NULL == err && NULL != got && d->asked, err ? err->msg : op);
  return err || !d->asked ? NULL : got;
}

static const char* OP_SINGLE[] = { "load", "create", "update", "patch", "remove" };

static void test_one_path_an_entity_holds_the_record_itself_and_hands_out_copies(void) {
  for (int i = 0; i < 5; i++) {
    OpDriver* d = op_driver(true);
    Entity* e = op_run(d, OP_SINGLE[i], v_map(), v_undef());
    if (NULL == e) continue;
    op_change(e->vt->data(e, NULL));
    CHECK(v_eq(e->vt->data(e, NULL), op_record()), "one path: a change to what data() gave reached the entity");
    voxgig_value* items = getp(d->body, "items");
    CHECK(items == d->resdata, "one path: the result is the value at that path itself");
    op_change(items);
    CHECK(v_str_eq(getp(e->vt->data(e, NULL), "id"), "changed"), "one path: the record was copied");
  }
}

static void test_one_path_a_body_is_a_copy_which_a_hook_may_write_into(void) {
  for (int i = 1; i < 4; i++) {
    OpDriver* d = op_driver(true);
    voxgig_value* data = op_record();
    op_run(d, OP_SINGLE[i], data, v_undef());
    d->write = true;
    op_run(d, OP_SINGLE[i], data, v_undef());
    CHECK(v_eq(data, op_record()), "one path: a hook changed the data of the caller");
    voxgig_list* sent = voxgig_as_list(d->sent);
    if (0 == sent->len) continue;
    CHECK(v_str_eq(sent->items[0], "{\"id\":\"item0\",\"list\":[1,{\"deep\":2.5}],\"none\":null}"), "one path: the body");
    CHECK(v_str_eq(sent->items[1], "{\"id\":\"changed\",\"list\":[1,{\"deep\":\"changed\"}],\"none\":null}"),
      "one path: the body a hook wrote into");
  }
}

// What a path that leads nowhere gives, and a stored null, is what transform() gives.
static void test_one_path_that_leads_nowhere_gives_nothing_and_a_map_is_shaped(void) {
  voxgig_value* shape = cmap(2, "id", v_str("`body.items.id`"), "none", v_str("`body.nope`"));
  struct { voxgig_value* form; voxgig_value* want; } cases[] = {
    { v_str("`body.items`"), op_record() },
    { v_str("`body.items.list.0`"), v_num(1) },
    { v_str("`body.nope`"), v_undef() },
    { v_str("`body.items.none`"), v_undef() },
    { shape, cmap(1, "id", v_str("item0")) },
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    pl_client(v_undef());
    Context* ctx = pl_ctx(NULL);
    ctx->spec = req_spec();
    ctx->point = cmap(1, "transform", cmap(1, "res", cases[i].form));
    ctx->result = result_new(cmap(2, "ok", v_bool(true), "body", cmap(1, "items", op_record())));
    PNError* err = NULL;
    make_result_util(ctx, &err);
    voxgig_value* got = ctx->result->resdata;
    CHECK(NULL == err && (v_is_noval(cases[i].want) ? v_is_noval(got) : v_eq(got, cases[i].want)),
      voxgig_stringify(cases[i].form, -1));
  }
}

static void test_one_path_an_explain_record_holds_data_of_its_own_with_clean_off_too(void) {
  for (int clean = 0; clean < 2; clean++) {
    voxgig_value* explain = v_map();
    Entity* e = op_run(op_driver(1 == clean), "load", v_map(), cmap(1, "explain", explain));
    if (NULL == e) continue;
    voxgig_value* held = getp(explain, "result");
    voxgig_value* data[] = { getp(getp(held, "body"), "items"), getp(held, "resdata") };
    for (int i = 0; i < 2; i++) {
      CHECK(v_eq(data[i], op_record()), "one path: the data of the explain record");
      op_change(data[i]);
    }
    CHECK(v_eq(e->vt->data(e, NULL), op_record()), "one path: a change to the explain record reached the entity");
  }
}

// =============================================================================
// a value that holds itself
// =============================================================================

#define NO_FORM(at) "request body: the value of \"" at "\" has no JSON form (a circular reference)"
#define NO_TEXT(at) "the value of \"" at "\" has no text (a circular reference)"

// Nothing frees it, as its references go round.
static voxgig_value* ring(void) {
  voxgig_value* out = cmap(1, "list", clist(1, v_num(1)));
  setp(out, "self", out);
  return out;
}

// The entity's copy has a mark where the value meets itself.
static bool ends_there(voxgig_value* val) {
  voxgig_value* mark = getp(val, "self");
  return voxgig_is_sentinel(mark) && 0 == strcmp("circular", voxgig_as_sentinel(mark)->name);
}

// Maps that all hold one another, along more ways than a walk could take.
static voxgig_value* linked(int count) {
  voxgig_list* maps = voxgig_as_list(v_list());
  for (int i = 0; i < count; i++) voxgig_list_push(maps, v_map());
  for (int i = 0; i < count; i++) {
    voxgig_value* all = v_list();
    for (int k = 0; k < count; k++) voxgig_list_push(voxgig_as_list(all), voxgig_retain(maps->items[k]));
    setp(maps->items[i], "all", all);
  }
  return maps->items[0];
}

static voxgig_value* nested(int levels) {
  voxgig_value* out = v_str("end");
  for (int i = 0; i < levels; i++) out = cmap(1, "in", out);
  return out;
}

static int levels_of(voxgig_value* val) {
  int levels = 0;
  for (; voxgig_is_map(val); val = getp(val, "in")) levels++;
  return levels;
}

// The endpoint takes its id in the path, and an argument in each other place.
static OpDriver* op_driver_by_id(void) {
  OpDriver* d = op_driver(true);
  d->parts = clist(2, v_str("a"), v_str("{id}"));
  d->args = cmap(4, "params", clist(1, cmap(3, "name", v_str("id"), "orig", v_str("id"), "reqd", v_bool(true))),
    "query", clist(1, cmap(2, "name", v_str("page"), "orig", v_str("Page"))),
    "header", clist(1, cmap(2, "name", v_str("trace"), "orig", v_str("X-Trace"))),
    "cookie", clist(1, cmap(2, "name", v_str("seen"), "orig", v_str("Seen"))));
  return d;
}

static size_t op_sent(OpDriver* d) { return voxgig_list_len(voxgig_as_list(d->sent)); }

static void check_refused(PNError* err, const char* code, const char* said, const char* what) {
  char msg[512];
  snprintf(msg, sizeof(msg), "%s: got %s %s", what, err ? err->code : "no error", err ? err->msg : "");
  CHECK(NULL != err && 0 == strcmp(err->code, code) && NULL != strstr(err->msg, said), msg);
}

static void test_a_value_that_holds_itself_an_entity_keeps_it(void) {
  pl_client(v_undef());
  voxgig_map* names = voxgig_as_map(getp(make_config(), "entity"));
  voxgig_value* given = ring();
  for (size_t i = 0; i < names->len; i++) {
    Entity* e = sdk_entity(PL_CLIENT, names->entries[i].key, given);
    CHECK(ends_there(e->vt->matchv(e, NULL)), names->entries[i].key);
    for (int k = 0; k < 2; k++) {
      voxgig_value* (*hold)(Entity*, voxgig_value*) = 0 == k ? e->vt->data : e->vt->matchv;
      voxgig_value* handed = hold(e, given);
      setp(given, "late", v_bool(true));
      setp(handed, "mine", v_bool(true));
      voxgig_value* again = hold(e, NULL);
      voxgig_map_erase(voxgig_as_map(given), "late");
      CHECK(ends_there(handed) && ends_there(again) && 2 == voxgig_map_len(voxgig_as_map(again)),
        0 == k ? "circular: data" : "circular: match");
    }
    CHECK(given == getp(given, "self") && 2 == voxgig_map_len(voxgig_as_map(given)), "circular: the given value");
    entity_free(e);
  }
}

static void test_a_value_that_holds_itself_a_call_that_would_send_it_is_refused_by_name(void) {
  for (int i = 0; i < 5; i++) {
    const char* op = OP_SINGLE[i];
    bool writes = 0 < i && i < 4;
    OpDriver* d = op_driver_by_id();
    const char* arg = "request_param_encode";
    struct {
      const char* what;
      voxgig_value* data;
      voxgig_value* match;
      voxgig_value* given;
      const char* code;
      const char* said;
    } cases[] = {
      { "the call", NULL, NULL, cmap(2, "id", v_str("i1"), "more", ring()),
        writes ? "request_body_encode" : arg, writes ? NO_FORM("more.self") : NO_TEXT("more.self") },
      { "the path", NULL, NULL, cmap(1, "id", ring()), arg, NO_TEXT("id.self") },
      { "the query", NULL, NULL, cmap(2, "id", v_str("i1"), "page", ring()), arg, NO_TEXT("page.self") },
      { "a header", NULL, NULL, cmap(2, "id", v_str("i1"), "trace", ring()), arg, NO_TEXT("trace.self") },
      { "a cookie", NULL, NULL, cmap(2, "id", v_str("i1"), "seen", ring()), arg, NO_TEXT("seen.self") },
      { "the entity's data", cmap(1, "id", ring()), NULL, v_map(), arg, NO_TEXT("id.self") },
      { "the entity's match", NULL, cmap(1, "id", ring()), v_map(), arg, NO_TEXT("id.self") },
      { "ctrl", NULL, NULL, cmap(1, "id", v_str("i1")), arg, NO_TEXT("x-a.self") },
    };
    size_t ncases = sizeof(cases) / sizeof(cases[0]);
    for (size_t k = 0; k < ncases; k++) {
      Entity* e = op_entity(op);
      if (NULL == e) break;
      if (NULL != cases[k].data) e->vt->data(e, cases[k].data);
      if (NULL != cases[k].match) e->vt->matchv(e, cases[k].match);
      PNError* err = NULL;
      op_call(e, op, cases[k].given,
        k + 1 < ncases ? NULL : cmap(1, "headers", cmap(1, "x-a", ring())), &err);
      char what[64];
      snprintf(what, sizeof(what), "circular: %s, %s", op, cases[k].what);
      check_refused(err, cases[k].code, cases[k].said, what);
    }
    CHECK_INT_EQ(op_sent(d), 0, "circular: a refused call went out");
  }
}

static void test_a_value_that_holds_itself_a_call_that_does_not_send_it_succeeds(void) {
  for (int i = 0; i < 5; i++) {
    OpDriver* d = op_driver_by_id();
    Entity* e = op_entity(OP_SINGLE[i]);
    if (NULL == e) continue;
    e->vt->data(e, ring());
    e->vt->matchv(e, ring());
    PNError* err = NULL;
    op_call(e, OP_SINGLE[i], cmap(1, "id", v_str("i1")), NULL, &err);
    CHECK(NULL == err && 1 == op_sent(d), err ? err->msg : OP_SINGLE[i]);
  }
}

static void test_a_value_that_holds_itself_what_is_written_of_it_ends(void) {
  for (int i = 0; i < 5; i++) {
    OpDriver* d = op_driver_by_id();
    Entity* e = op_entity(OP_SINGLE[i]);
    if (NULL == e) continue;
    voxgig_value* explain = cmap(1, "mine", ring());
    PNError* err = NULL;
    op_call(e, OP_SINGLE[i], cmap(2, "id", v_str("i1"), "more", linked(40)), cmap(1, "explain", explain), &err);
    const char* written[] = { NULL == err ? NULL : pn_error_str(err), voxgig_jsonify(explain, NULL), d->text };
    const char* what[] = { "circular: the error", "circular: the explain record", "circular: the context" };
    for (int k = 0; k < 3; k++) CHECK(NULL != written[k] && NULL != strstr(written[k], "circular"), what[k]);
  }
}

static void test_a_value_that_holds_itself_a_raw_request_that_would_send_it_is_refused_by_name(void) {
  OpDriver* d = op_driver(true);
  struct { voxgig_value* args; const char* code; const char* said; } cases[] = {
    { cmap(3, "path", v_str("x"), "method", v_str("POST"), "body", ring()),
      "request_body_encode", NO_FORM("self") },
    { cmap(2, "path", v_str("x"), "query", cmap(1, "q", ring())), "request_param_encode", NO_TEXT("q.self") },
    { cmap(2, "path", v_str("x/{v}"), "params", cmap(1, "v", ring())), "request_param_encode", NO_TEXT("v.self") },
    { cmap(2, "path", v_str("x"), "headers", cmap(1, "h", ring())), "request_param_encode", NO_TEXT("h.self") },
    { cmap(2, "path", v_str("x"), "ctrl", cmap(1, "headers", cmap(1, "h", ring()))),
      "request_param_encode", NO_TEXT("h.self") },
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    PNError* err = NULL;
    sdk_prepare(PL_CLIENT, cases[i].args, &err);
    check_refused(err, cases[i].code, cases[i].said, "circular: prepare");
    CHECK_STR_EQ(get_str(sdk_direct(PL_CLIENT, cases[i].args, &err), "err"), cases[i].said, "circular: direct");
  }
  PNError* err = NULL;
  voxgig_value* res = sdk_graphql(PL_CLIENT, "query($v: V) { a(v: $v) }", cmap(1, "v", ring()), NULL, &err);
  CHECK_STR_EQ(get_str(res, "err"), NO_FORM("variables.v.self"), "circular: graphql");
  CHECK_INT_EQ(op_sent(d), 0, "circular: a refused request went out");
}

static void check_option_refused(const char* path, voxgig_value* held, const char* at) {
  voxgig_value* given = v_map();
  option_place(given, path, held);
  PNError* err = NULL;
  projectname_sdk_new(given, &err);
  char said[256];
  snprintf(said, sizeof(said), ": the %s.self option is a circular reference", at);
  check_refused(err, "options_invalid", said, at);
}

static void test_a_value_that_holds_itself_an_option_is_refused_by_name(void) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    check_option_refused(OPTION_ENTRIES[i].path, ring(), OPTION_ENTRIES[i].path);
  }
  const char* feature = option_path("feature");
  char at[128];
  snprintf(at, sizeof(at), "%s.mine.held", feature);
  check_option_refused(feature, cmap(1, "mine", cmap(1, "held", ring())), at);
  snprintf(at, sizeof(at), "%s.0.held", feature);
  check_option_refused(feature, clist(1, cmap(2, "name", v_str("mine"), "held", ring())), at);
}

// test_sdk ends the program where construction refuses, so the seed is given
// to the test feature itself.
static void test_a_value_that_holds_itself_a_seed_is_refused_by_name(void) {
  char* seeds = feature_path("test", "entity");
  char at[128];
  snprintf(at, sizeof(at), "%s.thing.a", seeds);
  check_option_refused(seeds, cmap(1, "thing", cmap(1, "a", ring())), at);
  free(seeds);
}

static void test_a_value_that_holds_itself_200_levels_work_everywhere(void) {
  voxgig_value* deep = cmap(2, "id", v_str("i1"), "deep", nested(200));
  PL_CLIENT = test_sdk(cmap(1, "entity", cmap(1, "thing", cmap(1, "a", deep))), at_path(v_undef()));
  voxgig_map* names = voxgig_as_map(getp(make_config(), "entity"));
  for (size_t i = 0; i < names->len; i++) {
    Entity* e = sdk_entity(PL_CLIENT, names->entries[i].key, deep);
    CHECK_INT_EQ(levels_of(getp(e->vt->matchv(e, NULL), "deep")), 200, names->entries[i].key);
    CHECK_INT_EQ(levels_of(getp(e->vt->matchv(e, deep), "deep")), 200, "200 levels: match");
    CHECK_INT_EQ(levels_of(getp(e->vt->data(e, deep), "deep")), 200, "200 levels: data");
  }
  OpDriver* d = op_driver(true);
  if (NULL == op_run(d, "create", deep, v_undef())) return;
  int sent = 0;
  const char* text = voxgig_as_string(voxgig_list_get(voxgig_as_list(d->sent), 0));
  while (NULL != (text = strstr(text, "{\"in\":"))) sent++, text++;
  CHECK_INT_EQ(sent, 200, "200 levels: the body");
}

// =============================================================================
// event stream
// =============================================================================

#define EVENTS "text/event-stream"
#define STREAM "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n"

static int EV_STATUS;
static const char* EV_TYPE;
static const char* EV_TEXT;

// Answers as the SDK's own transport does: the JSON value where the text is one.
static voxgig_value* fx_events(Fetcher* s, Context* c, const char* u, voxgig_value* fd, PNError** e) {
  (void)s; (void)c; (void)u; (void)fd; *e = NULL;
  voxgig_value* json = json_parse(EV_TEXT);
  return cmap(6, "status", v_num(EV_STATUS), "statusText", v_str("Said"),
    "headers", cmap(1, "content-type", v_str(EV_TYPE)), "json", json_thunk(json),
    "body", v_str(EV_TEXT), "unreadable", v_bool('\0' != EV_TEXT[0] && v_is_noval(json)));
}

static void ev_answers(voxgig_value* sdkopts, int status, const char* type, const char* text) {
  pl_client(sdkopts);
  util_with(fx_events);
  EV_STATUS = status;
  EV_TYPE = type;
  EV_TEXT = text;
}

static Context* ev_call(const char* opname, voxgig_value* sdkopts, int status, const char* type,
                        const char* text) {
  ev_answers(sdkopts, status, type, text);
  Context* ctx = pl_ctx(v_undef());
  ctx->op = operation_new(cmap(1, "name", v_str(opname)));
  ctx->point = cmap(2, "response", cmap(2, "kind", v_str("json"), "media", v_str("application/json")),
    "transform", cmap(1, "res", v_str("`body.item`")));
  ctx->spec = req_spec();
  PNError* err = NULL;
  make_request_util(ctx, &err);
  make_response_util(ctx, &err);
  make_result_util(ctx, &err);
  CHECK(NULL == err, "the pipeline's steps raise nothing");
  return ctx;
}

static bool ev_record_is(Context* ctx, const char* text) {
  return ctx->result->ok && v_eq(ctx->result->resdata, cmap(1, "$body", v_str(text)));
}

static void test_event_stream_its_text_is_the_record_which_no_response_transform_reads(void) {
  const char* ops[] = { "load", "create", "update", "patch", "remove" };
  for (size_t i = 0; i < sizeof(ops) / sizeof(ops[0]); i++) {
    Context* ctx = ev_call(ops[i], v_undef(), 200, EVENTS, STREAM);
    CHECK(ev_record_is(ctx, STREAM), ops[i]);
    CHECK_STR_EQ(voxgig_as_string(ctx->result->text), STREAM, ops[i]);
  }
}

static void test_event_stream_its_type_counts_in_any_case_and_with_parameters(void) {
  const char* types[] = { "text/event-stream; charset=utf-8", "TEXT/Event-Stream", "text/event-stream;x=y" };
  for (size_t i = 0; i < sizeof(types) / sizeof(types[0]); i++) {
    CHECK(ev_record_is(ev_call("create", v_undef(), 200, types[i], STREAM), STREAM), types[i]);
  }
}

static void test_event_stream_an_empty_one_is_an_empty_text_and_a_204_has_none(void) {
  CHECK(ev_record_is(ev_call("load", v_undef(), 200, EVENTS, ""), ""), "an empty stream");
  Context* ctx = ev_call("load", v_undef(), 204, EVENTS, "");
  CHECK(ctx->result->ok && v_is_noval(ctx->result->resdata), "a 204");
}

// A server may send plain JSON under this type, which has always given its record.
static void test_event_stream_a_body_that_is_one_json_value_is_its_record_not_a_text(void) {
  Context* ctx = ev_call("load", v_undef(), 200, EVENTS, "{\"item\": {\"id\": \"e1\"}}");
  CHECK(v_eq(ctx->result->resdata, cmap(1, "id", v_str("e1"))), "one JSON value");
}

static void test_event_stream_a_list_another_type_and_a_failed_status_keep_their_errors(void) {
  struct { const char* op; int status; const char* type; const char* code; } cases[] = {
    { "list", 200, EVENTS, "response_content_type" },
    { "load", 200, "text/html", "response_content_type" },
    { "load", 200, "text/plain", "response_content_type" },
    { "load", 401, EVENTS, "request_status" },
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    Context* ctx = ev_call(cases[i].op, v_undef(), cases[i].status, cases[i].type, STREAM);
    PNError* err = ctx->result->err;
    CHECK(!ctx->result->ok && NULL != err, cases[i].code);
    if (NULL == err) continue;
    CHECK_STR_EQ(err->code, cases[i].code, cases[i].type);
    CHECK(NULL != strstr(err->msg, "body: event: ping"), err->msg);
  }
}

static void test_event_stream_it_is_held_to_limit_buffer(void) {
  char text[66];
  memset(text, 'x', sizeof(text));
  text[64] = '\0';
  voxgig_value* bound = cmap(1, "limit", cmap(1, "buffer", v_num(64)));
  CHECK(ev_record_is(ev_call("load", bound, 200, EVENTS, text), text), "a text as long as the bound");
  text[64] = 'x';
  text[65] = '\0';
  Context* ctx = ev_call("load", bound, 200, EVENTS, text);
  CHECK_STR_EQ(NULL == ctx->result->err ? "" : ctx->result->err->code, "response_too_large", "one byte past it");
}

static void test_event_stream_a_cleaned_copy_masks_a_secret_in_it_and_calls_it_no_file(void) {
  voxgig_value* clean = cmap(2, "values", clist(1, v_str("PIPELINE-STREAM-a1b2c3d4e5f6")),
    "mask", v_str("[redacted]"));
  Context* ctx = ev_call("load", cmap(1, "clean", clean), 200, EVENTS,
    "data: PIPELINE-STREAM-a1b2c3d4e5f6\n\n");
  CHECK(v_eq(clean_util(ctx, ctx->result->body), cmap(1, "$body", v_str("data: [redacted]\n\n"))),
    "the cleaned copy");
}

static voxgig_value* ev_direct(int status, const char* type, const char* text) {
  ev_answers(v_undef(), status, type, text);
  PL_CLIENT->utility->fetcher = PL_UTIL->fetcher;
  PNError* err = NULL;
  voxgig_value* res = sdk_direct(PL_CLIENT, cmap(3, "method", v_str("POST"), "path", v_str("/thing"),
    "body", cmap(1, "stream", v_bool(true))), &err);
  CHECK(NULL == err, "a direct call raises nothing");
  return res;
}

static void test_event_stream_direct_answers_its_text_as_the_data(void) {
  const char* texts[] = { STREAM, "" };
  for (size_t i = 0; i < 2; i++) {
    voxgig_value* res = ev_direct(200, "text/event-stream; charset=utf-8", texts[i]);
    CHECK(v_eq(getp(res, "ok"), v_bool(true)) && v_is_noval(getp(res, "err")), "the call is a success");
    CHECK(v_eq(getp(res, "data"), v_str(texts[i])), "its data");
    CHECK(v_eq(getp(res, "text"), v_str(texts[i])), "its text");
  }
  voxgig_value* one = ev_direct(200, EVENTS, "{\"id\": \"e1\"}");
  CHECK(v_eq(getp(one, "data"), cmap(1, "id", v_str("e1"))), "one JSON value");
  struct { int status; const char* type; const char* said; } failed[] = {
    { 200, "text/html", "expected JSON, got text/html" }, { 401, EVENTS, "request: 401: Said" },
  };
  for (size_t i = 0; i < 2; i++) {
    voxgig_value* res = ev_direct(failed[i].status, failed[i].type, STREAM);
    const char* said = get_str(res, "err");
    CHECK(v_eq(getp(res, "ok"), v_bool(false)), failed[i].said);
    CHECK(NULL != said && NULL != strstr(said, failed[i].said), NULL == said ? "no error" : said);
  }
}

static void test_failed_graphql_gives_the_code_of_the_kind_its_server_names(void) {
  struct { const char* first; const char* code; bool missing; } cases[] = {
    { "{\"type\": \"NOT_FOUND\"}", "request_notfound", true },
    { "{\"extensions\": {\"code\": \"THROTTLED\"}}", "request_ratelimit", false },
    { "{\"message\": \"No kind\"}", "request_graphql", false },
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
    const char* code = graphql_error_code(json_parse(cases[i].first));
    CHECK_STR_EQ(code, cases[i].code, cases[i].first);
    PNError* named = pn_error_new(code, "x");
    CHECK(cases[i].missing == pn_error_not_found(named), cases[i].first);
    pn_error_free(named);
  }
  ev_answers(v_undef(), 200, "application/json", "{\"errors\": [{\"message\": \"No such thing\"}]}");
  PL_CLIENT->utility->fetcher = PL_UTIL->fetcher;
  PNError* err = NULL;
  voxgig_value* res = sdk_graphql(PL_CLIENT, "query { a }", v_undef(), v_undef(), &err);
  CHECK(NULL == err && v_eq(getp(res, "ok"), v_bool(false)), "a failed request");
  CHECK(v_eq(getp(res, "err"), v_str("ProjectNameSDK: graphql: No such thing")), "its message");
}

// an answer the SDK does not hand on is let go, once
// =============================================================================

static int PL_RELEASED = 0;

static voxgig_value* pl_stream(void* ud, voxgig_value* arg) {
  (void)ud;
  if (v_str_eq(arg, "cancel")) PL_RELEASED++;
  return voxgig_new_undef();
}

static voxgig_value* pl_held(int64_t status, bool json) {
  voxgig_value* res = json ? fh_response(status, cmap(1, "a", v_num(1)), v_undef())
    : cmap(3, "status", v_num((double)status), "statusText", v_str("OK"), "headers", v_map());
  setp(res, "stream", vfn(pl_stream, NULL));
  return res;
}

static voxgig_value* fx_beside(Fetcher* s, Context* c, const char* u, voxgig_value* fd,
                               PNError** e) {
  (void)s; (void)u; (void)fd;
  *e = context_make_error(c, "boom", "boom");
  return pl_held(200, true);
}
static voxgig_value* fx_204(Fetcher* s, Context* c, const char* u, voxgig_value* fd, PNError** e) {
  (void)s; (void)c; (void)u; (void)fd; *e = NULL;
  return pl_held(204, true);
}
static voxgig_value* fx_unread(Fetcher* s, Context* c, const char* u, voxgig_value* fd,
                               PNError** e) {
  (void)s; (void)c; (void)u; (void)fd; *e = NULL;
  return pl_held(200, false);
}
static voxgig_value* fx_null_body(Fetcher* s, Context* c, const char* u, voxgig_value* fd,
                                  PNError** e) {
  (void)s; (void)c; (void)u; (void)fd; *e = NULL;
  voxgig_value* res = pl_held(200, true);
  voxgig_map_set(voxgig_as_map(res), "body", v_null());
  return res;
}
static voxgig_value* fx_read(Fetcher* s, Context* c, const char* u, voxgig_value* fd, PNError** e) {
  (void)s; (void)c; (void)u; (void)fd; *e = NULL;
  return pl_held(200, true);
}

// The query of the URL a raw request asks, or the code that refuses it.
static const char* ra_asked(voxgig_value* args) {
  PNError* err = NULL;
  voxgig_value* def = sdk_prepare(PL_CLIENT, args, &err);
  if (NULL != err) return err->code;
  const char* url = get_str(def, "url");
  const char* query = NULL == url ? NULL : strchr(url, '?');
  return NULL == query ? "" : query;
}

static void test_raw_request_takes_a_query_as_text_and_refuses_an_argument_without_names(void) {
  pl_client(cmap(1, "base", v_str("http://h")));
  const char* path = "x?z=0#end";
  const char* texts[] = { "q=1", "?q=1" };
  for (size_t i = 0; i < 2; i++) {
    CHECK_STR_EQ(ra_asked(cmap(2, "path", v_str(path), "query", v_str(texts[i]))), "?z=0&q=1#end", texts[i]);
  }
  CHECK_STR_EQ(ra_asked(cmap(2, "path", v_str(path), "query", v_str(""))), "?z=0#end", "an empty text");
  const char* names[] = { "headers", "query", "params" };
  for (size_t i = 0; i < 3; i++) {
    CHECK_STR_EQ(ra_asked(cmap(2, "path", v_str(path), names[i], v_null())), "?z=0#end", names[i]);
    CHECK_STR_EQ(ra_asked(cmap(2, "path", v_str(path), names[i], clist(1, v_str("a")))),
      "request_args_invalid", names[i]);
    CHECK_STR_EQ(ra_asked(cmap(2, "path", v_str(path), names[i], v_num(5))), "request_args_invalid", names[i]);
  }
  CHECK_STR_EQ(ra_asked(v_str("x")), "request_args_invalid", "a text in place of the arguments");
  PNError* err = NULL;
  voxgig_value* res = sdk_direct(PL_CLIENT, cmap(2, "path", v_str("x"), "headers", v_str("X-A: 1")), &err);
  const char* told = get_str(res, "err");
  CHECK(NULL != told && NULL != strstr(told, "takes names with their values, got string"), "what direct() says");
}

static void test_letgo_make_request_beside_an_error(void) {
  pl_client(v_undef());
  util_with(fx_beside);
  Context* ctx = pl_ctx(NULL);
  ctx->spec = req_spec();
  PNError* err = NULL;
  PL_RELEASED = 0;
  Response* resp = make_request_util(ctx, &err);
  CHECK_STR_EQ(resp && resp->err ? resp->err->code : "", "boom", "let go: the error is carried");
  CHECK_INT_EQ(PL_RELEASED, 1, "let go: the answer returned beside the error, once");
}

static void test_letgo_direct(void) {
  FetchFn fns[] = { fx_beside, fx_204, fx_unread, fx_null_body, fx_read };
  int released[5];
  for (int i = 0; i < 5; i++) {
    pl_client(cmap(1, "base", v_str("http://h")));
    Fetcher* f = (Fetcher*)calloc(1, sizeof(Fetcher));
    f->fn = fns[i];
    PL_CLIENT->utility->fetcher = f;
    PL_RELEASED = 0;
    PNError* err = NULL;
    sdk_direct(PL_CLIENT, cmap(2, "path", v_str("/a"), "method", v_str("GET")), &err);
    released[i] = PL_RELEASED;
  }
  char got[96];
  snprintf(got, sizeof(got), "beside an error %d, 204 %d, no json %d, a null body %d, read %d",
    released[0], released[1], released[2], released[3], released[4]);
  CHECK_STR_EQ(got, "beside an error 1, 204 1, no json 1, a null body 1, read 0",
    "let go: an answer direct() does not read, once");
}

// A failed call's answer that offers no json: no step reads it.
static void test_letgo_an_unread_answer_to_a_failed_call(void) {
  int released[3];
  for (int i = 0; i < 3; i++) {
    pl_client(v_undef());
    Context* ctx = pl_ctx(NULL);
    ctx->spec = spec_new(cmap(1, "step", v_str("s")));
    ctx->response = response_new(pl_held(0 == i ? 200 : 503, 2 == i));
    if (0 == i) ctx->response->err = context_make_error(ctx, "own", "own");
    ctx->result = result_new(v_map());
    PL_RELEASED = 0;
    PNError* err = NULL;
    make_response_util(ctx, &err);
    CHECK(NULL != ctx->result->err, "let go: the call failed");
    released[i] = PL_RELEASED;
  }
  char got[96];
  snprintf(got, sizeof(got), "its own error %d, a failed status %d, read by its json %d",
    released[0], released[1], released[2]);
  CHECK_STR_EQ(got, "its own error 1, a failed status 1, read by its json 0",
    "let go: an unread answer to a failed call, once");
}

int main(void) {
  RUN(test_make_response_guards_missing_spec_response_result);
  RUN(test_make_response_4xx_sets_result_err_and_copies_headers);
  RUN(test_make_response_2xx_parses_body_and_marks_ok);
  RUN(test_make_response_records_to_ctrl_explain);
  RUN(test_make_result_guards_missing_spec_result);
  RUN(test_make_result_leaves_the_entities_of_a_list_to_the_operation);
  RUN(test_make_result_empty_list_yields_empty_resdata);
  RUN(test_make_request_guards_missing_spec);
  RUN(test_make_request_transport_error_carried_on_response);
  RUN(test_make_request_nil_transport_result_becomes_response_error);
  RUN(test_make_request_normal_transport_response_wrapped);
  RUN(test_make_request_records_fetchdef_to_ctrl_explain);
  RUN(test_prepare_body_undeclared_sends_the_arguments_without_one);
  RUN(test_prepare_body_without_one_the_content_type_a_call_passes_itself_stays);
  RUN(test_prepare_body_undeclared_is_sent_for_a_name_beyond_the_arguments);
  RUN(test_make_fetch_def_a_write_or_a_delete_without_a_body_states_no_content_type);
  RUN(test_make_fetch_def_a_delete_without_a_body_keeps_the_content_type_its_call_passes);
  RUN(test_make_fetch_def_a_delete_with_a_body_keeps_that_of_the_client_as_a_get_or_a_head_does);
  RUN(test_make_url_followed_link_is_sent_as_written_and_names_no_host);
  RUN(test_make_url_the_parameters_follow_the_query_a_path_holds);
  RUN(test_make_url_a_null_in_a_list_or_a_map_of_the_query_goes_out_empty);
  RUN(test_make_url_a_list_or_a_map_in_a_path_goes_out_in_the_simple_style);
  RUN(test_a_list_or_a_map_inside_another_goes_out_as_its_json_text);
  RUN(test_a_list_or_a_map_inside_another_goes_out_so_under_each_style_of_a_query);
  RUN(test_under_deep_object_a_list_of_plain_values_in_a_map_is_its_items);
  RUN(test_under_deep_object_a_list_or_a_map_goes_out_in_brackets);
  RUN(test_prepare_headers_a_header_goes_out_as_text_whatever_the_call_gives);
  RUN(test_a_number_goes_out_as_javascript_writes_it);
  RUN(test_done_cleaned_explain_keeps_the_body_size_never_a_sensitive_field);
  RUN(test_done_returns_resdata_on_success);
  RUN(test_done_errors_when_not_ok);
  RUN(test_make_error_returns_resdata_when_throw_false);
  RUN(test_make_error_records_to_ctrl_explain);
  RUN(test_feature_add_appends_by_default);
  RUN(test_feature_add_ordering_before_after_replace);
  RUN(test_feature_order_map_is_test_first);
  RUN(test_feature_order_array_is_explicit);
  RUN(test_feature_order_map_no_test_is_sorted);
  // A first set of several schemes places each where the API declares it, and
  // takes no auth.prefix.
  voxgig_list* sets = ct_sets();
  voxgig_list* firsts = NULL == sets || 0 == sets->len ? NULL : ct_set_schemes(sets->items[0]);
  if (NULL != firsts && 1 < firsts->len) {
    printf("SKIP [prepare_auth]: the first set of this SDK sends several schemes, each placed where the API "
      "declares it\n");
  } else {
    RUN(test_prepare_auth_guards_missing_spec);
    // A client that signs leaves the credential to the hmac feature, so the
    // cases below run on the scheme keyed pins.
    if (NULL == keyed(NULL, PLACING)) {
      printf("SKIP [prepare_auth]: %s\n", UNKEYED);
    } else {
      RUN(test_prepare_auth_probe_finds_the_credential_this_sdk_places);
      RUN(test_prepare_auth_credential_placed_where_this_api_puts_it);
      RUN(test_prepare_auth_raw_credential_empty_prefix_as_is);
      RUN(test_prepare_auth_empty_credential_places_none);
      RUN(test_prepare_auth_switched_off_places_no_credential);
      RUN(test_prepare_auth_missing_credential_places_none);
      RUN(test_prepare_auth_replaces_the_callers_and_what_a_call_passes_stays);
      RUN(test_prepare_auth_basic_sends_the_user_with_a_blank_password);
    }
  }
  RUN(test_make_point_allow_entry_may_name_an_action);
  RUN(test_result_body_reads_a_file_points_json_error_past_a_byte_order_mark);
  RUN(test_an_answer_is_read_by_its_json_unless_it_says_it_has_no_body);
  RUN(test_an_answer_reads_the_same_through_the_cache);
  RUN(test_one_path_an_entity_holds_the_record_itself_and_hands_out_copies);
  RUN(test_one_path_a_body_is_a_copy_which_a_hook_may_write_into);
  RUN(test_one_path_that_leads_nowhere_gives_nothing_and_a_map_is_shaped);
  RUN(test_one_path_an_explain_record_holds_data_of_its_own_with_clean_off_too);
  RUN(test_a_value_that_holds_itself_an_entity_keeps_it);
  RUN(test_a_value_that_holds_itself_a_call_that_would_send_it_is_refused_by_name);
  RUN(test_a_value_that_holds_itself_a_call_that_does_not_send_it_succeeds);
  RUN(test_a_value_that_holds_itself_what_is_written_of_it_ends);
  RUN(test_a_value_that_holds_itself_a_raw_request_that_would_send_it_is_refused_by_name);
  RUN(test_a_value_that_holds_itself_an_option_is_refused_by_name);
  RUN(test_a_value_that_holds_itself_a_seed_is_refused_by_name);
  RUN(test_a_value_that_holds_itself_200_levels_work_everywhere);
  RUN(test_event_stream_its_text_is_the_record_which_no_response_transform_reads);
  RUN(test_event_stream_its_type_counts_in_any_case_and_with_parameters);
  RUN(test_event_stream_an_empty_one_is_an_empty_text_and_a_204_has_none);
  RUN(test_event_stream_a_body_that_is_one_json_value_is_its_record_not_a_text);
  RUN(test_event_stream_a_list_another_type_and_a_failed_status_keep_their_errors);
  RUN(test_event_stream_it_is_held_to_limit_buffer);
  RUN(test_event_stream_a_cleaned_copy_masks_a_secret_in_it_and_calls_it_no_file);
  RUN(test_event_stream_direct_answers_its_text_as_the_data);
  RUN(test_failed_graphql_gives_the_code_of_the_kind_its_server_names);
  RUN(test_raw_request_takes_a_query_as_text_and_refuses_an_argument_without_names);
  RUN(test_letgo_make_request_beside_an_error);
  RUN(test_letgo_direct);
  RUN(test_letgo_an_unread_answer_to_a_failed_call);

  printf("pipeline: %d unit tests run\n", TESTS);
  TEST_SUMMARY("pipeline");
}
