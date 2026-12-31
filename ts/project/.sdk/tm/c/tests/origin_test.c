// The API's origins are the client's base, the servers a point declares, for
// that point, the origins a link declares, for that link, and, without a base,
// the URL a direct call was given. A request to any other origin is built bare
// and sent bare.

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include <stdio.h>

#if defined(_WIN32)

int main(void) {
  printf("origin: skipped, this platform has no POSIX sockets\n");
  return 0;
}

#else

#include "origin.h"

static int CASES = 0;
#define RUN(fn)                                                                 \
  do {                                                                         \
    CASES++;                                                                   \
    world_fresh();                                                             \
    fn();                                                                      \
    printf("ran %s\n", #fn);                                                   \
  } while (0)

#define BASE "https://api.example.test"
static const char* LANDED = "";

static void skipped(const char* why) { printf("SKIP origin: %s\n", why); }

static bool lacking(const char* feature) {
  if (fh_has_feature(feature)) return false;
  skipped(textf("this SDK was generated without the %s feature", feature));
  return true;
}

// The one arrival of a list; an empty one where it holds none, or more.
static voxgig_value* only(const char* label, voxgig_value* list) {
  CHECK_INT_EQ(sized(list), 1, label);
  return 1 == sized(list) ? item(list, 0) : v_map();
}

static const char* joined(voxgig_value* list, const char* (*read)(voxgig_value* arrival)) {
  const char* out = "";
  for (int i = 0; i < sized(list); i++) out = textf("%s%s\n", out, read(item(list, i)));
  return out;
}

static voxgig_value* sent_with(const char* method, voxgig_value* headers) {
  voxgig_value* given = cmap(2, "method", v_str(method), "headers", headers);
  if (same_text(method, "PUT")) setp(given, "body", v_str("BYTES"));
  return given;
}

static voxgig_value* stated_headers(void) {
  return cmap(2, "content-type", v_str("application/octet-stream"), "range", v_str("bytes=0-9"));
}

// Refused naming a word, and neither of these values, NULL where none.
static void refused(const char* label, Answer answer, const char* word, const char* value,
                    const char* other) {
  CHECK(NULL != answer.err, textf("%s: not refused", label));
  if (NULL == answer.err) return;
  const char* said = answer.err->msg;
  const char* words = textf("%s: %s", label, said);
  CHECK_STR_EQ(answer.err->code, "binary_link_refused", words);
  CHECK(NULL != strstr(said, word), words);
  CHECK(NULL == value || NULL == strstr(said, value), words);
  CHECK(NULL == other || NULL == strstr(said, other), words);
}

// --- a point carries the servers it declares -----------------------------------

static void a_point_carries_the_servers_it_declares(void) {
  voxgig_value* list = clist(2, server_at("https://upload.example.test/api/2.0"),
    cmap(2, "url", v_str("https://eu.upload.example.test"),
         "variables", cmap(1, "region", v_str("eu"))));
  CHECK(v_eq(point_new(servers_of(list))->servers, list), "the servers it declares");
  CHECK(v_is_noval(point_new(v_map())->servers), "none where it declares none");
}

static void a_point_carries_the_links_its_answer_hands_out(void) {
  voxgig_value* list = clist(1,
    cmap(3, "url", v_str("url"), "slot", v_str("audio"), "dir", v_str("read")));
  CHECK(v_eq(point_new(cmap(1, "links", list))->links, list), "the links its answer hands out");
  CHECK(v_is_noval(point_new(v_map())->links), "none where it hands out none");
}

// --- the origins of the API ----------------------------------------------------

// A call, on a point where one is given, of a client with this base and these
// values of its servers' variables.
static Context* reaching(const char* base, voxgig_value* variable, voxgig_value* point) {
  voxgig_value* server = cmap(1, "variable", NULL == variable ? v_map() : variable);
  voxgig_value* options = cmap(3, "base", v_str(base), "server", server, "auth", auth_off());
  return called(sdk_get_root_ctx(made(as_given(options))), point);
}

static void owned(bool expected, Context* ctx, const char* url, voxgig_value* link) {
  CHECK(expected == api_origin(ctx, url, link), textf("'%s' is%s the API's", url, expected ? "" : " not"));
}

static void the_clients_base_is_the_apis(void) {
  Context* ctx = reaching(BASE "/v1", NULL, NULL);
  static const char* const held[] = {
    "https://api.example.test/v2/x",
    "https://API.example.test",
    "https://api.example.test:443/x",
    "HTTPS://api.example.test/v1/a?b=c#d",
    "https://user:pw@api.example.test/x",
  };
  static const char* const others[] = {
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
  };
  for (size_t i = 0; i < sizeof(held) / sizeof(held[0]); i++) owned(true, ctx, held[i], NULL);
  for (size_t i = 0; i < sizeof(others) / sizeof(others[0]); i++) owned(false, ctx, others[i], NULL);
}

// A caller's fetch reads the URL with a parser of its own, so a text that two
// parsers could read as two hosts names no origin.
static void a_url_that_a_fetch_could_read_another_way_names_no_origin(void) {
  static const char* const named[][2] = {
    { "https://a.example.test:443/x", "https://a.example.test" },
    { "http://a.example.test:80", "http://a.example.test" },
    { "https://a.example.test:/x", "https://a.example.test" },
    { "http://[::1]:8080/x", "http://[::1]:8080" },
    { "https://b.example.test\\@a.example.test/", "" },
    { "https://a.example.test\t/x", "" },
    { "https://%61.example.test/", "" },
    { "https://a.example.test:99999/", "" },
    { "https://a.example.test:x/", "" },
    { "http://[::1", "" },
    { "https://", "" },
  };
  for (size_t i = 0; i < sizeof(named) / sizeof(named[0]); i++) {
    CHECK_STR_EQ(origin_of(named[i][0]), named[i][1], named[i][0]);
  }
}

static void a_declared_server_is_the_apis_for_its_point_alone(void) {
  voxgig_value* servers = clist(2, server_at("https://upload.example.test/api/2.0"),
    server_at("https://{region}.example.test"));
  Context* ctx = reaching(BASE, NULL, servers_of(servers));
  const char* upload = "https://upload.example.test/x";
  owned(true, ctx, upload, NULL);
  owned(false, ctx, "http://upload.example.test/x", NULL);
  owned(false, ctx, "https://{region}.example.test/x", NULL);
  owned(false, reaching(BASE, NULL, v_map()), upload, NULL);
  owned(false, reaching(BASE, NULL, NULL), upload, NULL);
}

static void a_links_own_is_the_apis_for_that_link_alone(void) {
  Context* ctx = reaching(BASE, NULL, v_map());
  voxgig_value* origins = clist(1, v_str("https://files.example.test"));
  voxgig_value* link = cmap(1, "origins", origins);
  const char* file = "https://files.example.test/f";
  CHECK(v_eq(link_origins(link), origins), "what the link declares");
  owned(true, ctx, file, link);
  owned(false, ctx, file, NULL);
  owned(false, ctx, file, cmap(1, "origins", v_list()));
  owned(false, ctx, "https://files.example.test:444/f", link);
}

static void a_client_without_a_base_has_none(void) {
  Context* ctx = reaching("", NULL, servers_of(clist(1, server_at("/relative"))));
  owned(false, ctx, BASE "/x", NULL);
  owned(false, ctx, "/relative", NULL);
  owned(false, ctx, "", NULL);
}

static void a_direct_calls_url_is_the_apis_without_a_base(void) {
  for (int based = 0; based < 2; based++) {
    Context* ctx = reaching(based ? BASE : "", NULL, NULL);
    ctx_out_extra_set(ctx, "direct",
      cmap(2, "path", v_str("https://files.example.test/direct"), "query", v_map()));
    owned(!based, ctx, "https://files.example.test/elsewhere", NULL);
    owned(based, ctx, BASE "/elsewhere", NULL);
  }
}

// --- the origins that the client's own tls trust judges ------------------------

static void the_tls_trust_holds_there_and_where_a_request_that_is_not_bare_began(void) {
  const char* files = "https://files.example.test/f";
  const char* moved = "https://eu.example.test/x";
  voxgig_value* plain = v_map();
  voxgig_value* bare = v_map();
  mark_bare(files, bare);
  Context* own = reaching(BASE, NULL, NULL);
  Context* declared = reaching(BASE, NULL,
    servers_of(clist(1, server_at("https://files.example.test"))));
  const struct {
    Context* ctx;
    const char* url;
    const char* first;
    voxgig_value* def;
    bool held;
  } rows[] = {
    { own, BASE "/x", BASE "/x", plain, true },
    { own, files, BASE "/x", plain, false },
    { own, "http://api.example.test/x", BASE "/x", plain, false },
    // A chain that comes back, and a server that the operation declares.
    { own, BASE "/x", files, plain, true },
    { declared, files, BASE "/x", plain, true },
    // A request that a feature sent elsewhere, credentials and all.
    { own, moved, moved, plain, true },
    { own, files, moved, plain, false },
    { own, files, files, bare, false },
    { own, BASE "/x", files, bare, true },
  };
  for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
    CHECK(rows[i].held == trust_holds(rows[i].ctx, rows[i].url, rows[i].first, rows[i].def),
      textf("row %d: %s after %s", (int)i, rows[i].url, rows[i].first));
  }
}

// --- a declared server as the client reaches it --------------------------------

// Its URL, and the one variable it is missing, NULL for none.
static void reached(Context* ctx, voxgig_value* server, const char* url, const char* missing) {
  voxgig_value* found = server_url(ctx, server);
  CHECK_STR_EQ(get_str(found, "url"), url, "the server's URL");
  CHECK(v_eq(getp(found, "missing"), NULL == missing ? v_list() : clist(1, v_str(missing))), url);
}

static voxgig_value* templated(const char* url, const char* text, voxgig_value* variables) {
  return cmap(3, "url", v_str(url), "template", v_str(text), "variables", variables);
}

static void a_server_takes_the_callers_variables_by_name(void) {
  const char* eu = "https://eu.files.example.test/v1";
  voxgig_value* variables = cmap(2, "region", v_str("eu"), "version", v_str("v1"));
  voxgig_value* server = templated(eu, "https://{region}.files.example.test/{version}", variables);
  reached(reaching(BASE, NULL, NULL), server, eu, NULL);
  Context* given = reaching(BASE, cmap(2, "region", v_str("us"), "other", v_str("x")), NULL);
  reached(given, server, "https://us.files.example.test/v1", NULL);
  // Without the template, only a variable the URL still names can be given.
  reached(given, cmap(2, "url", v_str(eu), "variables", variables), eu, NULL);
}

static void a_servers_variable_without_a_value_is_missing(void) {
  voxgig_value* server = server_at("https://{tenant}.example.test");
  reached(reaching(BASE, NULL, NULL), server, "https://{tenant}.example.test", "tenant");
  ProjectNameSDK* mock = test_sdk(NULL, at_path(cmap(1, "base", v_str(BASE))));
  reached(called(sdk_get_root_ctx(mock), NULL), server, "https://test-tenant.example.test", NULL);
}

static void a_relative_server_is_read_against_the_base(void) {
  Context* ctx = reaching(BASE "/v2/", NULL, NULL);
  reached(ctx, server_at("/upload"), BASE "/upload", NULL);
  reached(ctx, server_at("upload"), BASE "/v2/upload", NULL);
  reached(ctx, server_at("/open?next=https://files.example.test/a"), BASE "/open?next=https://files.example.test/a", NULL);
  reached(reaching(BASE "/v2", NULL, NULL), server_at("?version=2"), BASE "/v2?version=2", NULL);
}

static void a_variable_that_opens_the_url_stands_for_its_origin(void) {
  const char* files = "https://files.example.test/files";
  voxgig_value* server = templated(files, "{origin}/files", cmap(1, "origin", v_str("files.example.test")));
  voxgig_value* hosted = server_at("{host}/v1");
  reached(reaching(BASE "/v2/", NULL, NULL), server, files, NULL);
  reached(reaching(BASE "/v2/", cmap(1, "origin", v_str("http://localhost:9000")), NULL), server,
    "http://localhost:9000/files", NULL);
  reached(reaching(BASE "/v2/", cmap(1, "host", v_str("eu.example.test:8443")), NULL), hosted,
    "https://eu.example.test:8443/v1", NULL);
  reached(reaching(BASE "/v2/", cmap(1, "host", v_str("/up")), NULL), hosted, BASE "/up/v1", NULL);
  reached(reaching(BASE "/v2/", NULL, NULL), hosted, "{host}/v1", "host");
}

static void a_servers_variable_may_be_named_with_hyphens(void) {
  const char* url = "https://upload.box.test/api/2.0";
  const char* name = "box-upload-server";
  voxgig_value* server = templated(url, "https://{box-upload-server}/api/2.0",
    cmap(1, name, v_str("upload.box.test")));
  reached(reaching(BASE, NULL, NULL), server, url, NULL);
  reached(reaching(BASE, cmap(1, name, v_str("eu.box.test")), NULL), server,
    "https://eu.box.test/api/2.0", NULL);
  const char* tenant = "https://{tenant-id}.example.test";
  reached(reaching(BASE, NULL, NULL), server_at(tenant), tenant, "tenant-id");
}

static void a_server_names_the_origin_it_is_reached_at(void) {
  voxgig_value* eu = templated("https://eu.example.test", "https://{region}.example.test",
    cmap(1, "region", v_str("eu")));
  Context* us = reaching(BASE, cmap(1, "region", v_str("us")), servers_of(clist(1, eu)));
  owned(true, us, "https://us.example.test/f", NULL);
  owned(false, us, "https://eu.example.test/f", NULL);
  voxgig_value* tenant = servers_of(clist(1, server_at("https://{tenant}.example.test")));
  owned(false, reaching(BASE, NULL, tenant), "https://acme.example.test/f", NULL);
}

// --- a request to another origin is built bare and sent bare -------------------

static Stack signer(FetchFn wrap, void* how) {
  Case given = { .wrap = wrap, .how = how };
  if (fh_has_feature("hmac")) add_feature(&given, "hmac", NULL);
  return stack_of(given);
}

static bool unrefreshing(void) { return lacking("hmac") || lacking("secrets"); }

// A client that signs, and refreshes its token on these statuses.
static Stack refresher(voxgig_value* statuses, FetchFn wrap, void* how) {
  Case given = { .wrap = wrap, .how = how, .schemes = clist(2, hmac_scheme(), bearer_scheme()) };
  add_feature(&given, "hmac", NULL);
  add_feature(&given, "secrets", refreshing(statuses));
  return stack_of(given);
}

static Stack refresher_401_403(FetchFn wrap, void* how) {
  return refresher(clist(2, v_num(401), v_num(403)), wrap, how);
}

// A call the API refuses once, after one for the client's credentials, so it
// starts with them held.
static void refreshed(Stack stack) {
  CHECK_INT_EQ(status_of(asked(stack, NULL, textf("%s/ok", API))), 200, "the first call");
  world_reset();
  CHECK_INT_EQ(status_of(asked(stack, NULL, textf("%s/guarded", API))), 200, "the guarded call");
  CHECK_INT_EQ(refreshes(), 1, "refreshes for the guarded call");
}

static void control_the_api_gets_every_credential(void) {
  if (unrefreshing()) return;
  refreshed(refresher(clist(1, v_num(403)), NULL, NULL));
  voxgig_value* sent = arrivals("api");
  int guarded = 0;
  bool held = false;
  for (int i = 0; i < sized(sent); i++) {
    voxgig_value* one = item(sent, i);
    if (!same_text(field(one, "url"), "/guarded")) continue;
    guarded++;
    held = holds(one, REFRESHED);
    CHECK('\0' != header(one, "x-hmac")[0], textf("unsigned: %s", line(one)));
    CHECK_STR_EQ(header(one, "x-opt"), OPT, line(one));
  }
  CHECK_INT_EQ(guarded, 2, "the call and the one after the refresh");
  CHECK(held, "the second holds the refreshed token");
}

static void another_origin_gets_nothing_of_the_clients(void) {
  if (unrefreshing()) return;
  Stack stack = refresher(clist(1, v_num(403)), NULL, NULL);
  refreshed(stack);
  int before = signatures(stack);
  world_reset();
  static const struct { const char* method; const char* path; int status; } asks[] = {
    { "GET", "/denied", 403 }, { "PUT", "/denied", 403 }, { "GET", "/unauthorized", 401 },
    { "HEAD", "/landed", 200 },
  };
  for (int i = 0; i < 4; i++) {
    Answer answer = bare(call_of(stack), textf("%s%s", DECLARED, asks[i].path),
      sent_with(asks[i].method, stated_headers()));
    CHECK_INT_EQ(status_of(answer), asks[i].status, textf("%s %s", asks[i].method, asks[i].path));
  }
  CHECK_INT_EQ(refreshes(), 0, "refreshes");
  CHECK_INT_EQ(signatures(stack), before, "signatures");
  CHECK_INT_EQ(sized(arrivals("api")), 0, "arrivals at the API");
  voxgig_value* sent = arrivals("other");
  CHECK_INT_EQ(sized(sent), 4, "arrivals at the other");
  for (int i = 0; i < sized(sent); i++) {
    voxgig_value* one = item(sent, i);
    CHECK_STR_EQ(leaked(one), "", line(one));
    CHECK_STR_EQ(header(one, "range"), "bytes=0-9", line(one));
    CHECK_STR_EQ(header(one, "content-type"), "application/octet-stream", line(one));
    CHECK_STR_EQ(header(one, "user-agent"), "", line(one));
  }
}

static void a_stated_credential_is_sent_as_stated_and_masked(void) {
  Stack stack = signer(NULL, NULL);
  Context* ctx = call_of(stack);
  const char* token = "Token " STATED;
  CHECK(!clean_secret_util(ctx, "x-note", token), "a secret before it was stated");
  voxgig_value* headers = cmap(2, "authorization", v_str(token), "x-amz-meta-note", v_str("kept"));
  CHECK_INT_EQ(status_of(bare(ctx, LANDED, sent_with("GET", headers))), 200, "the request");
  voxgig_value* sent = only("the request", arrivals("other"));
  CHECK_STR_EQ(header(sent, "authorization"), token, "the stated credential");
  CHECK_STR_EQ(header(sent, "x-amz-meta-note"), "kept", "the stated note");
  CHECK_STR_EQ(header(sent, "x-hmac"), "", "the signature");
  CHECK(clean_secret_util(ctx, "x-note", token), "a secret once stated");
  voxgig_value* cleaned = clean_util(ctx, cmap(1, "note", v_str("the token is " STATED)));
  const char* note = field(cleaned, "note");
  CHECK('\0' != note[0] && NULL == strstr(note, STATED), note);

  CHECK(!clean_secret_util(call_of(stack), "x-note", token), "a later call masks it");
  CHECK(NULL == strstr(kept(stack), STATED), textf("the client keeps it: %s", kept(stack)));
}

static void shows(Context* ctx, const char* given, const char* expected) {
  CHECK_STR_EQ(voxgig_as_string(clean_util(ctx, v_str(given))), expected, given);
}

static void a_redirect_names_a_capability_of_its_call_alone(void) {
  Stack stack = signer(NULL, NULL);
  const char* before = kept(stack);
  const char* seen = textf("CAPSIG %s %s %s %s%s", CAPSIG, CAPKEY, CAPTOKEN, OTHERHOST, SIGNED);
  const char* hidden = "CAPSIG [redacted] [redacted] [redacted] [redacted]";
  const char* plain = "host 3600 application/octet-stream attachment; filename=talk.wav";

  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.ctrl = cmap(1, "transfer", cmap(2, "slot", v_str("file"), "direction", v_str("read")));
  Context* download = make_context_util(cs, stack.rootctx);
  Answer answer = { NULL, NULL };
  answer.value = utility_fetch(stack.utility, download, textf("%s/signed", API),
    cmap(2, "method", v_str("GET"), "headers", api_headers()), &answer.err);
  CHECK_INT_EQ(status_of(answer), 200, "the download");
  only("at the other", arrivals("other"));
  shows(download, seen, hidden);
  shows(download, plain, plain);

  // An answer that names a resource there, as the create of an upload session does.
  Context* create = called(stack.rootctx, v_map());
  create->spec = spec_new(cmap(3, "base", v_str(API), "path", v_str("created"), "method", v_str("POST")));
  PNError* err = NULL;
  Response* created = make_request_util(create, &err);
  CHECK(NULL == err && NULL != created && 201 == created->status, "the create");
  shows(create, seen, hidden);
  shows(create, plain, plain);

  CHECK_STR_EQ(kept(stack), before, "the client keeps what a redirect names");
  shows(call_of(stack), seen, seen);
}

static const char* line_and_token(voxgig_value* one) {
  return textf("%s %s%s", line(one), header(one, "authorization"), header(one, "x-hmac"));
}

static void a_hop_of_a_bare_request_is_never_signed(void) {
  if (lacking("hmac")) return;
  Stack stack = signer(NULL, NULL);
  static const char* const paths[] = { "/hop-same", "/hop" };
  for (int i = 0; i < 2; i++) {
    voxgig_value* given = sent_with("GET", cmap(1, "authorization", v_str("Token " STATED)));
    CHECK_INT_EQ(status_of(bare(call_of(stack), textf("%s%s", DECLARED, paths[i]), given)), 200, paths[i]);
  }
  CHECK_INT_EQ(signatures(stack), 0, "signatures");
  CHECK_STR_EQ(joined(arrivals("other"), line_and_token),
    textf("GET %s/hop-same Token " STATED "\nGET %s Token " STATED "\nGET %s/hop Token " STATED
      "\nGET %s/landed \n", DECLARED, LANDED, DECLARED, OTHERHOST), "the hops");
}

typedef struct {
  const char* name;
  voxgig_value* value;
} Header;

// The definition with its headers copied and one set.
static voxgig_value* heading(voxgig_value* def, const char* name, voxgig_value* value) {
  return with(def, "headers", with(getp(def, "headers"), name, value));
}

static voxgig_value* adds(Fetcher* self, Context* ctx, const char* url, voxgig_value* def, PNError** err) {
  Header* added = (Header*)how_of(self);
  return handed(self, ctx, url, heading(def, added->name, added->value), err);
}

static voxgig_value* adds_in_place(Fetcher* self, Context* ctx, const char* url, voxgig_value* def,
                                   PNError** err) {
  setp(getp(def, "headers"), "X-Added", v_str("added-value"));
  return handed(self, ctx, url, def, err);
}

// What a wrapper reads of the record is a copy, so rewriting it changes nothing.
static voxgig_value* rewrites(Fetcher* self, Context* ctx, const char* url, voxgig_value* def,
                              PNError** err) {
  if (is_bare(def)) {
    voxgig_value* record = call_vfn(getp(def, "bare"), v_undef());
    setp(getp(record, "headers"), "x-added", v_str("added-value"));
    setp(record, "url", v_str("https://moved.example.test"));
  }
  return adds(self, ctx, url, def, err);
}

static void a_wrapper_that_changes_a_bare_requests_headers_fails_it(void) {
  voxgig_value* text = v_str("added-value");
  Header added = { "x-added", text };
  Header changed = { "range", v_str("bytes=0-99999") };
  Header number = { "x-added", v_num(99999) };
  Header list = { "x-added", clist(2, text, v_str("b")) };
  const struct { const char* label; const char* name; FetchFn wrap; void* how; } edits[] = {
    { "adds", "x-added", adds, &added },
    { "adds in place", "x-added", adds_in_place, NULL },
    { "changes", "range", adds, &changed },
    { "adds a number", "x-added", adds, &number },
    { "adds a list", "x-added", adds, &list },
    { "rewrites the record", "x-added", rewrites, &added },
  };
  static const char* const methods[] = { "GET", "HEAD", "PUT" };
  for (size_t i = 0; i < 2 * sizeof(edits) / sizeof(edits[0]); i++) {
    const char* label = edits[i / 2].label;
    FetchFn wrap = edits[i / 2].wrap;
    void* how = edits[i / 2].how;
    Stack stack = i % 2 ? signer(wrap, how) : stack_of((Case){ .wrap = wrap, .how = how });
    world_fresh();
    for (int m = 0; m < 3; m++) {
      Answer answer = bare(call_of(stack), LANDED, sent_with(methods[m], stated_headers()));
      refused(label, answer, edits[i / 2].name, "added-value", "99999");
    }
    CHECK_INT_EQ(sized(arrivals("other")), 0, label);
    CHECK_INT_EQ(status_of(asked(stack, NULL, textf("%s/ok", API))), 200, label);
  }
}

static voxgig_value* moves_the_url(Fetcher* self, Context* ctx, const char* url, voxgig_value* def,
                                   PNError** err) {
  return handed(self, ctx, textf("%s/moved", OTHERHOST), def, err);
}

static voxgig_value* moves_the_method(Fetcher* self, Context* ctx, const char* url, voxgig_value* def,
                                      PNError** err) {
  return handed(self, ctx, url, with(def, "method", v_str("POST")), err);
}

static void a_wrapper_that_moves_a_bare_request_fails_it(void) {
  const struct { const char* word; FetchFn wrap; } moves[] = {
    { "URL", moves_the_url }, { "method", moves_the_method },
  };
  for (int i = 0; i < 2; i++) {
    Stack stack = stack_of((Case){ .wrap = moves[i].wrap });
    refused(moves[i].word, bare(call_of(stack), LANDED, sent_with("GET", v_map())), moves[i].word, NULL, NULL);
    CHECK_INT_EQ(sized(arrivals(NULL)), 0, moves[i].word);
  }
}

// Where a wrapper sends what it builds afresh, NULL for where it was going,
// and the headers it adds.
typedef struct {
  const char* to;
  voxgig_value* added;
} Rebuilt;

// Only a method and headers, as a wrapper that builds a definition afresh gives them.
static voxgig_value* rebuilds(Fetcher* self, Context* ctx, const char* url, voxgig_value* def,
                              PNError** err) {
  Rebuilt* how = (Rebuilt*)how_of(self);
  voxgig_value* headers = map_copied(getp(def, "headers"));
  voxgig_map* added = voxgig_as_map(how->added);
  for (size_t i = 0; i < added->len; i++) setp(headers, added->entries[i].key, added->entries[i].value);
  return handed(self, ctx, NULL == how->to ? url : how->to,
    cmap(2, "method", getp(def, "method"), "headers", headers), err);
}

static voxgig_value* authorized(void) { return cmap(1, "authorization", v_str("Bearer " BEARER)); }

static void a_rebuilt_bare_request_is_still_sent_bare(void) {
  if (unrefreshing()) return;
  Rebuilt same = { NULL, v_map() };
  Stack stack = refresher_401_403(rebuilds, &same);
  Context* ctx = call_of(stack);
  Answer answer = bare(ctx, textf("%s/unauthorized", DECLARED),
    sent_with("GET", cmap(1, "range", v_str("bytes=0-9"))));
  CHECK_INT_EQ(status_of(answer), 401, "the request");
  CHECK_INT_EQ(signatures(stack), 0, "signatures");
  voxgig_value* sent = only("the request", arrivals(NULL));
  CHECK_STR_EQ(leaked(sent), "", "what it carried");
  CHECK_STR_EQ(header(sent, "range"), "bytes=0-9", "the stated header");
  CHECK(v_eq(ctx_out_extra_get(ctx, "bare"), v_list()), "the requests its call holds");

  world_reset();
  Rebuilt more = { NULL, authorized() };
  stack = refresher_401_403(rebuilds, &more);
  refused("rebuilt with a header", bare(call_of(stack), LANDED, sent_with("GET", v_map())),
    "authorization", BEARER, NULL);
  CHECK_INT_EQ(sized(arrivals(NULL)), 0, "rebuilt with a header");
}

static void a_wrapper_that_rebuilds_a_bare_request_and_moves_it_fails_it(void) {
  if (unrefreshing()) return;
  const char* const places[] = { textf("%s?added=1", LANDED), textf("%s/moved", OTHERHOST) };
  for (int i = 0; i < 4; i++) {
    Rebuilt how = { places[i / 2], i % 2 ? authorized() : v_map() };
    Stack stack = refresher_401_403(rebuilds, &how);
    refused(how.to, bare(call_of(stack), LANDED, sent_with("GET", v_map())), "URL", BEARER, NULL);
    CHECK_INT_EQ(signatures(stack), 0, how.to);
    CHECK_INT_EQ(sized(arrivals(NULL)), 0, how.to);
  }
}

// Asks the API first, on the bare request's own call.
static voxgig_value* asks_the_api(Fetcher* self, Context* ctx, const char* url, voxgig_value* def,
                                  PNError** err) {
  Answer own = { NULL, NULL };
  own.value = handed(self, ctx, textf("%s/ok", API),
    cmap(2, "method", v_str("GET"), "headers", v_map()), &own.err);
  *(int*)how_of(self) = status_of(own);
  return handed(self, ctx, url, def, err);
}

static const char* line_and_signed(voxgig_value* one) {
  return textf("%s%s", line(one), '\0' == header(one, "x-hmac")[0] ? "" : " signed");
}

static void a_request_to_the_api_beside_a_bare_one_of_its_call_is_the_apis(void) {
  if (lacking("hmac")) return;
  int own = 0;
  Stack stack = signer(asks_the_api, &own);
  CHECK_INT_EQ(status_of(bare(call_of(stack), LANDED, sent_with("GET", v_map()))), 200, "the bare request");
  CHECK_INT_EQ(own, 200, "the API's own request");
  CHECK_STR_EQ(joined(arrivals(NULL), line_and_signed),
    textf("GET %s/ok signed\nGET %s\n", API, LANDED), "what was sent");
}

static void a_header_added_under_another_spelling_is_refused(void) {
  Header added = { "Authorization", v_str("Bearer " BEARER) };
  Stack stack = stack_of((Case){ .wrap = adds, .how = &added });
  voxgig_value* given = sent_with("GET", cmap(1, "authorization", v_str("Token " STATED)));
  refused("respelled", bare(call_of(stack), LANDED, given), "authorization", BEARER, STATED);
  CHECK_INT_EQ(sized(arrivals(NULL)), 0, "respelled");
}

static voxgig_value* carries(Fetcher* self, Context* ctx, const char* url, voxgig_value* def,
                             PNError** err) {
  return handed(self, ctx, url, with(def, "headers", (voxgig_value*)how_of(self)), err);
}

// Headers are read from a map alone, and each value the transport writes is the
// text of the one helper, a number's and a list's too.
static void headers_are_read_as_the_transport_reads_them(void) {
  voxgig_value* carriers[] = {
    clist(1, clist(2, v_str("authorization"), v_str("Bearer " BEARER))),
    v_str("authorization: Bearer " BEARER),
  };
  for (int i = 0; i < 2; i++) {
    Stack stack = stack_of((Case){ .wrap = carries, .how = carriers[i] });
    refused("another carrier", bare(call_of(stack), LANDED, sent_with("GET", v_map())),
      "carries headers that cannot be read", BEARER, NULL);
    CHECK_INT_EQ(sized(arrivals(NULL)), 0, "another carrier");
  }

  voxgig_value* headers = cmap(3, "x-count", v_num(5), "x-list", clist(2, v_str("a"), v_num(2)),
    "x-on", v_bool(true));
  Answer answer = bare(call_of(stack_of((Case){ 0 })), LANDED, sent_with("GET", headers));
  CHECK_INT_EQ(status_of(answer), 200, "the request");
  voxgig_value* sent = only("the request", arrivals("other"));
  CHECK_STR_EQ(header(sent, "x-count"), "5", "a number");
  CHECK_STR_EQ(header(sent, "x-list"), "a,2", "a list");
  CHECK_STR_EQ(header(sent, "x-on"), "true", "a boolean");
}

// A body read a chunk at a time, the empty one its end.
static voxgig_value* next_chunk(void* ud, voxgig_value* arg) {
  static const char* const chunks[] = { "STREAMED-", "BYTES", "" };
  int* at = (int*)ud;
  return v_str(chunks[*at < 2 ? (*at)++ : 2]);
}

static void a_bare_requests_streamed_body_arrives_and_its_operation_keeps_its_own(void) {
  Context* ctx = call_of(stack_of((Case){ 0 }));
  BodyPlan* own = body_plan_new(NULL);
  body_plan_add_bytes(own, "the operation's own", 19);
  ctx->spec = spec_new(v_map());
  ctx->spec->plan = own;
  int at = 0;
  voxgig_value* given = cmap(3, "method", v_str("PUT"),
    "headers", cmap(1, "content-type", v_str("application/octet-stream")), "body", vfn(next_chunk, &at));
  CHECK_INT_EQ(status_of(bare(ctx, LANDED, given)), 200, "the request");
  CHECK_STR_EQ(field(only("the request", arrivals("other")), "body"), "STREAMED-BYTES", "its body");
  CHECK(own == ctx->spec->plan, "the operation's own body");
}

// Notes whether what it was handed is still bare.
static voxgig_value* denies(void* ud, int64_t n, voxgig_value* def, Context* ctx, PNError** err) {
  *err = NULL;
  *(bool*)ud = is_bare(def);
  return fh_response(403, v_map(), cmap(1, "content-type", v_str("application/json")));
}

static void every_transport_feature_passes_a_bare_request_as_it_is(void) {
  const struct { const char* name; voxgig_value* options; } given[] = {
    { "cache", NULL },
    { "cost", cmap(1, "header", v_str("x-cost")) },
    { "hmac", NULL },
    { "netsim", NULL },
    { "proxy", cmap(1, "url", v_str("http://proxy.example.test:3128")) },
    { "ratelimit", cmap(1, "rate", v_num(100)) },
    { "retry", NULL },
    { "secrets", refreshing(clist(2, v_num(401), v_num(403))) },
    { "timeout", cmap(1, "ms", v_num(5000)) },
  };
  for (size_t i = 0; i < sizeof(given) / sizeof(given[0]); i++) {
    const char* name = given[i].name;
    if (!fh_has_feature(name)) continue;
    bool still = false;
    voxgig_value* calls = NULL;
    Case how = { .transport = fh_recorder(denies, &still, &calls) };
    add_feature(&how, name, given[i].options);
    Answer answer = bare(call_of(stack_of(how)), textf("%s/denied", DECLARED),
      sent_with("GET", stated_headers()));
    CHECK_INT_EQ(status_of(answer), 403, name);
    CHECK_INT_EQ(rec_count(calls), 1, name);
    CHECK(v_eq(rec_headers(calls, 0), stated_headers()), name);
    CHECK(still, name);
    CHECK_STR_EQ(field(rec_fetchdef(calls, 0), "credentials"), "omit", name);
  }
  CHECK_INT_EQ(sized(arrivals(NULL)), 0, "past the recorder");
}

// --- the redirect loop asks api_origin -----------------------------------------

static void a_redirect_to_a_declared_server_keeps_the_credential(void) {
  Answer answer = asked(stack_of((Case){ 0 }), declaring(DECLARED), textf("%s/up", API));
  CHECK_INT_EQ(status_of(answer), 200, "the request");
  voxgig_value* sent = only("the redirect", arrivals("other"));
  CHECK_STR_EQ(line(sent), textf("GET %s", LANDED), "the redirect");
  CHECK_STR_EQ(header(sent, "authorization"), "Bearer " BEARER, "authorization");
  CHECK_STR_EQ(header(sent, "x-api-key"), KEY, "x-api-key");
  CHECK_STR_EQ(header(sent, "cookie"), "origin-probe=" COOKIE, "cookie");
  CHECK_STR_EQ(header(sent, "x-opt"), OPT, "x-opt");
}

static void a_redirect_elsewhere_drops_the_credential(void) {
  const struct { const char* path; voxgig_value* point; } hops[] = {
    { "/up-other", declaring(DECLARED) }, { "/up", v_map() }, { "/up", NULL },
  };
  static const char* const names[] = { "authorization", "x-api-key", "cookie" };
  for (int i = 0; i < 3; i++) {
    world_fresh();
    Answer answer = asked(stack_of((Case){ 0 }), hops[i].point, textf("%s%s", API, hops[i].path));
    CHECK_INT_EQ(status_of(answer), 200, hops[i].path);
    voxgig_value* sent = only(hops[i].path, arrivals("other"));
    for (int n = 0; n < 3; n++) CHECK_STR_EQ(header(sent, names[n]), "", names[n]);
    CHECK_STR_EQ(header(sent, "x-opt"), OPT, hops[i].path);
  }
}

static void a_hop_between_two_of_the_apis_origins_is_signed_again(void) {
  if (lacking("hmac")) return;
  Stack stack = signer(NULL, NULL);
  CHECK_INT_EQ(status_of(asked(stack, declaring(DECLARED), textf("%s/up", API))), 200, "the request");
  CHECK_INT_EQ(signatures(stack), 2, "signatures");
  const char* first = header(only("the request", arrivals("api")), "x-hmac");
  const char* again = header(only("the hop", arrivals("other")), "x-hmac");
  CHECK('\0' != first[0] && '\0' != again[0] && !same_text(first, again), textf("%s then %s", first, again));
}

static const char* path_and_signed(voxgig_value* one) {
  return textf("%s %s %s", field(one, "at"), field(one, "url"),
    '\0' == header(one, "x-hmac")[0] ? "-" : "signed");
}

static void a_chain_that_left_the_api_is_never_signed_again(void) {
  if (lacking("hmac")) return;
  Stack stack = signer(NULL, NULL);
  Answer answer = asked(stack, declaring(DECLARED), textf("%s/away-back", API));
  CHECK_INT_EQ(status_of(answer), 200, "the request");
  CHECK_INT_EQ(signatures(stack), 1, "signatures");
  CHECK_STR_EQ(joined(arrivals(NULL), path_and_signed),
    "api /away-back signed\nother /back -\napi /home -\n", "the hops");
}

// A whole answer, a raw one and a file read as it arrives.
static void every_answer_names_the_url_that_gave_it(void) {
  voxgig_value* reading = cmap(1, "transfer", cmap(2, "slot", v_str("body"), "direction", v_str("read")));
  const struct { const char* label; voxgig_value* point; voxgig_value* ctrl; } reads[] = {
    { "whole", v_map(), NULL },
    { "raw", cmap(1, "response", cmap(1, "kind", v_str("raw"))), NULL },
    { "a file", v_map(), reading },
  };
  for (int i = 0; i < 3; i++) {
    Stack stack = stack_of((Case){ 0 });
    CtxSpec cs;
    memset(&cs, 0, sizeof(cs));
    cs.point = reads[i].point;
    cs.ctrl = reads[i].ctrl;
    Answer answer = { NULL, NULL };
    answer.value = utility_fetch(stack.utility, make_context_util(cs, stack.rootctx),
      textf("%s/up-other", API), sent_with("GET", api_headers()), &answer.err);
    CHECK_INT_EQ(status_of(answer), 200, reads[i].label);
    if (200 != status_of(answer)) continue;
    CHECK_STR_EQ(field(answer.value, "url"), textf("%s/landed", OTHERHOST), reads[i].label);
    CHECK(voxgig_is_func(getp(answer.value, "stream")) == (NULL != reads[i].ctrl), reads[i].label);
  }
}

// --- what a generated client sends to another origin ---------------------------

// Whether a load at the point takes no path parameter and no action, and gives no bytes.
static bool plain(voxgig_value* point) {
  bool binary = false;
  if (get_bool(getp(point, "response"), "binary", &binary) && binary) return false;
  if (!v_is_noval(getp(getp(point, "select"), "$action"))) return false;
  voxgig_value* parts = getp(point, "parts");
  for (int i = 0; v_is_list(parts) && i < sized(parts); i++) {
    if (voxgig_is_string(item(parts, i)) && '{' == voxgig_as_string(item(parts, i))[0]) return false;
  }
  return true;
}

// The first entity, by name, whose load the config declares at one point, a
// plain one; NULL, saying why, where there is none.
static const char* loadable(void) {
  const char* found = NULL;
  voxgig_map* entities = voxgig_as_map(getp(shared_config(), "entity"));
  for (size_t i = 0; i < entities->len; i++) {
    voxgig_value* points = getp(getp(getp(entities->entries[i].value, "op"), "load"), "points");
    if (!v_is_list(points) || 1 != sized(points) || !plain(item(points, 0))) continue;
    const char* name = entities->entries[i].key;
    if (NULL == found || strcmp(name, found) < 0) found = name;
  }
  if (NULL == found) skipped("this SDK has no entity whose load takes no path parameter");
  return found;
}

// The config with these servers at the point of an entity's load: a copy along
// the path, since every client shares the one the SDK generates.
static voxgig_value* serving(voxgig_value* config, const char* name, voxgig_value* servers) {
  voxgig_value* entities = getp(config, "entity");
  voxgig_value* entity = getp(entities, name);
  voxgig_value* ops = getp(entity, "op");
  voxgig_value* load = getp(ops, "load");
  voxgig_value* point = with(item(getp(load, "points"), 0), "servers", servers);
  voxgig_value* loads = with(ops, "load", with(load, "points", clist(1, point)));
  return with(config, "entity", with(entities, name, with(entity, "op", loads)));
}

// A client's load of an entity whose operation declares these servers, NULL
// for its own: the error it ended in, if any.
static PNError* load(voxgig_value* options, const char* name, voxgig_value* servers) {
  ProjectNameSDK* client = made(options);
  Context* rootctx = sdk_get_root_ctx(client);
  if (NULL != servers) rootctx->config = serving(rootctx->config, name, servers);
  Entity* entity = sdk_entity(client, name, NULL);
  PNError* err = NULL;
  entity->vt->load(entity, v_map(), v_map(), &err);
  return err;
}

// A load whose subject is what it sends: not every operation reads this answer.
static void loaded(voxgig_value* options, const char* name, voxgig_value* servers) {
  PNError* err = load(options, name, servers);
  if (NULL != err) printf("origin: the load ended in %s: %s\n", err->code, err->msg);
}

typedef struct {
  voxgig_value* options;
  bool keyed;
} Credentialed;

// The options of a client holding a credential its scheme sends as given, where
// this SDK declares one, else its auth is off; and its base, NULL for none.
static Credentialed credentialed(const char* base) {
  bool declares = NULL != ct_sets() && 0 < ct_sets()->len;
  voxgig_value* held = declares ? keyed(as_given(credential(BEARER, NULL, NULL)), RAW) : NULL;
  Credentialed out = { NULL == held ? v_map() : held, NULL != held };
  place(out.options, option_path("auth.active"), v_bool(out.keyed), false);
  place(out.options, option_path("headers"),
    cmap(2, "x-opt", v_str(OPT), "cookie", v_str("origin-probe=" COOKIE)), false);
  if (NULL != base) place(out.options, option_path("base"), v_str(base), false);
  return out;
}

static voxgig_value* asking(const char* url) {
  return cmap(2, "path", v_str(url), "method", v_str("GET"));
}

// Whether this SDK's credential is itself a header named Cookie, which the API
// is then sent in place of the options'.
static bool replaced(void) {
  voxgig_value* auth = getp(scheme_of(keyed(as_given(credential(BEARER, NULL, NULL)), RAW)), "auth");
  const char* name = get_str(auth, "name");
  return !v_str_eq(getp(auth, "in"), "query") && !v_str_eq(getp(auth, "in"), "cookie") &&
    NULL != name && 0 == ascii_casecmp("cookie", name);
}

// The caller's own cookie, beside which the SDK may place its credential's.
static bool cookie_held(voxgig_value* arrival) {
  return replaced() ||
    NULL != strstr(textf("; %s;", header(arrival, "cookie")), "; origin-probe=" COOKIE ";");
}

static void direct_sends_its_credential_where_the_client_has_no_base(void) {
  Credentialed given = credentialed("");
  if (!given.keyed) {
    skipped(UNRAW);
    return;
  }
  ProjectNameSDK* client = made(given.options);
  const char* url = textf("%s/direct", OTHERHOST);
  PNError* err = NULL;
  voxgig_value* prepared = sdk_prepare(client, asking(url), &err);
  if (NULL == err && 0 != strncmp(field(prepared, "url"), url, strlen(url))) {
    skipped("direct() sends no absolute URL as given here: the URL join drops a slash of its scheme");
    return;
  }
  CHECK(v_eq(getp(sdk_direct(client, asking(url), &err), "ok"), v_bool(true)), "the call");
  CHECK_INT_EQ(sized(arrivals("api")), 0, "arrivals at the API");
  voxgig_value* sent = only("the call", arrivals("other"));
  CHECK_STR_EQ(field(sent, "origin"), OTHERHOST, "its origin");
  CHECK(holds(sent, BEARER), "its credential");
  CHECK(cookie_held(sent), "its cookie");
  CHECK_STR_EQ(header(sent, "x-opt"), OPT, "its header");
}

static void direct_sends_to_the_base_where_the_client_has_one(void) {
  PNError* err = NULL;
  sdk_direct(made(credentialed(API).options), asking(textf("%s/direct", OTHERHOST)), &err);
  CHECK_INT_EQ(sized(arrivals("api")), 1, "arrivals at the API");
  CHECK_INT_EQ(sized(arrivals("other")), 0, "arrivals at the other");
}

// A base with a path of its own, so no route of an SDK is one of the server's.
#define BASED "/based"

static Credentialed based(void) { return credentialed(textf("%s" BASED, API)); }

// What follows the base in a request's URL.
static const char* beyond(voxgig_value* arrival) {
  const char* url = field(arrival, "url");
  return 0 == strncmp(url, BASED, strlen(BASED)) ? url + strlen(BASED) : url;
}

// The request of a load at the API.
static voxgig_value* route(const char* name) {
  loaded(based().options, name, NULL);
  voxgig_value* sent = only("a load at the API", arrivals("api"));
  world_reset();
  return sent;
}

static void redirecting_to(const char* url) {
  snprintf(WORLD->moved, sizeof(WORLD->moved), "%s", url);
}

// Whether a redirect of this request to another origin ends at the API: only a
// GET or a HEAD follows one, without a body.
static bool stays(voxgig_value* first) {
  const char* method = field(first, "method");
  const bool followed = same_text(method, "GET") || same_text(method, "HEAD");
  if (followed && '\0' == field(first, "body")[0]) return false;
  CHECK_INT_EQ(sized(arrivals("other")), 0, "a redirect that is not followed");
  return true;
}

static void a_clients_redirect_to_a_declared_server_keeps_its_credential(void) {
  const char* name = loadable();
  if (NULL == name) return;
  Credentialed given = based();
  if (!given.keyed) {
    skipped(UNRAW);
    return;
  }
  redirecting_to(LANDED);
  loaded(given.options, name, clist(1, server_at(DECLARED)));
  voxgig_value* first = only("the request", arrivals("api"));
  if (stays(first)) return;
  if (!header_holds(first, BEARER)) {
    skipped("this SDK places its credential outside the headers, where a redirect's Location replaces it");
    return;
  }
  voxgig_value* sent = only("the redirect", arrivals("other"));
  CHECK_STR_EQ(textf("%s%s", field(sent, "origin"), field(sent, "url")), LANDED, "the redirect");
  CHECK(header_holds(sent, BEARER), "its credential");
  CHECK(cookie_held(sent), "its cookie");
  CHECK_STR_EQ(header(sent, "x-opt"), OPT, "its header");
}

// The server variables the API's own base names and leaves empty, each at test
// mode's value: a client that gives no base is refused where one is missing.
static voxgig_value* own_variables(void) {
  voxgig_value* defaults = getp(shared_config(), "options");
  voxgig_value* base = option_walk(defaults, option_path("base"));
  voxgig_value* held = option_walk(defaults, option_path("server.variable"));
  voxgig_value* out = v_map();
  const char* at = voxgig_is_string(base) ? strchr(voxgig_as_string(base), '{') : NULL;
  for (; NULL != at; at = strchr(at + 1, '{')) {
    const char* name = textf("%.*s", (int)strcspn(at + 1, "}"), at + 1);
    if ('\0' == field(held, name)[0]) setp(out, name, v_str(textf("test-%s", name)));
  }
  return out;
}

// A client that gives no base, and this value of a variable, NULL for none.
static voxgig_value* baseless(const char* variable, const char* value) {
  voxgig_value* given = own_variables();
  if (NULL != variable) setp(given, variable, v_str(value));
  voxgig_value* options = credentialed(NULL).options;
  if (0 < voxgig_as_map(given)->len) place(options, option_path("server.variable"), given, false);
  return options;
}

static void sent_elsewhere(voxgig_value* own, const char* path, const char* label) {
  const char* expected = textf("%s %s/%s%s\n", field(own, "method"), DECLARED, path, beyond(own));
  CHECK_STR_EQ(joined(arrivals("other"), line), expected, label);
}

static void an_operation_goes_to_the_server_it_declares(void) {
  const char* name = loadable();
  if (NULL == name) return;
  voxgig_value* own = route(name);
  voxgig_value* servers = clist(1, server_at(textf("%s/up", DECLARED)));
  loaded(baseless(NULL, NULL), name, servers);
  sent_elsewhere(own, "up", "the declared server");
  CHECK_INT_EQ(sized(arrivals("api")), 0, "arrivals at the API");
  if (based().keyed) CHECK(holds(only("the declared server", arrivals("other")), BEARER), "its credential");

  world_reset();
  loaded(based().options, name, servers);
  CHECK_INT_EQ(sized(arrivals("other")), 0, "arrivals beside the caller's base");
  CHECK_STR_EQ(beyond(only("the caller's base", arrivals("api"))), beyond(own), "the caller's base");
}

static void required(PNError* err, const char* name, const char* url) {
  CHECK(NULL != err, textf("not refused: %s", url));
  if (NULL == err) return;
  CHECK_STR_EQ(err->code, "server_var_required", err->msg);
  const char* said = textf("The server variable '%s' is required: operation \"load\" is sent to %s, which has "
    "no default for it. Pass it in the SDK option %s.", name, url, option_path("server.variable"));
  CHECK(NULL != strstr(err->msg, said), err->msg);
}

// A server that leaves one variable of its path to the caller.
static voxgig_value* leaving(const char* url, const char* name) {
  return clist(1, cmap(2, "url", v_str(url), "variables", cmap(1, name, v_str(""))));
}

static void a_declared_servers_variable_is_the_callers_to_give(void) {
  const char* name = loadable();
  if (NULL == name) return;
  voxgig_value* own = route(name);
  const char* url = textf("%s/{zzver}", DECLARED);
  loaded(baseless("zzver", "v9"), name, leaving(url, "zzver"));
  sent_elsewhere(own, "v9", "with its variable");

  world_reset();
  required(load(baseless(NULL, NULL), name, leaving(url, "zzver")), "zzver", url);
  CHECK_INT_EQ(sized(arrivals(NULL)), 0, "without its variable");
}

// A variable the option's own record gives a default, which a caller's map replaces.
static void the_server_variable_options_own_default_fills_a_declared_server(void) {
  const OptionEntry* entry = option_entry("server.variable");
  bool given = NULL != entry && entry->active && NULL != entry->dflt;
  voxgig_value* defaults = given ? json_parse(entry->dflt) : v_undef();
  const char* variable = NULL;
  for (size_t i = 0; voxgig_is_map(defaults) && i < voxgig_as_map(defaults)->len; i++) {
    const char* key = voxgig_as_map(defaults)->entries[i].key;
    if (NULL == variable && '\0' != field(defaults, key)[0]) variable = key;
  }
  if (NULL == variable) {
    skipped("this SDK's server.variable option has no default of its own");
    return;
  }
  if (0 < voxgig_as_map(own_variables())->len) {
    skipped("this API's own base names a server variable, so a client that sets none is refused");
    return;
  }
  const char* name = loadable();
  if (NULL == name) return;
  voxgig_value* own = route(name);
  const char* url = textf("%s/{%s}", DECLARED, variable);
  loaded(baseless(NULL, NULL), name, leaving(url, variable));
  sent_elsewhere(own, field(defaults, variable), "the option's own default");
  world_reset();
  loaded(baseless(variable, "z2"), name, leaving(url, variable));
  sent_elsewhere(own, "z2", "the caller's");
  world_reset();
  required(load(baseless("zzver", "v9"), name, leaving(url, variable)), variable, url);
  CHECK_INT_EQ(sized(arrivals(NULL)), 0, "without its variable");
}

static voxgig_value* built(const char* url) {
  voxgig_value* def = sent_with("GET", cmap(1, "range", v_str("bytes=0-9")));
  mark_bare(url, def);
  return def;
}

// A caller's fetch, which keeps what it was handed.
static voxgig_value* takes(void* ud, voxgig_value* args) {
  voxgig_value* def = item(args, 1);
  voxgig_list_push(voxgig_as_list((voxgig_value*)ud),
    v_str(textf("%s %s %s", voxgig_as_string(item(args, 0)), field(def, "credentials"),
      voxgig_jsonify(getp(def, "headers"), cmap(1, "indent", v_int(0))))));
  return fh_response(200, v_map(), cmap(1, "content-type", v_str("application/json")));
}

static Answer handed_to(ProjectNameSDK* client, const char* url, voxgig_value* def) {
  Answer out = { NULL, NULL };
  Context* ctx = called(sdk_get_root_ctx(client), NULL);
  out.value = utility_fetch(sdk_get_utility(client), ctx, url, def, &out.err);
  return out;
}

static void the_check_is_in_front_of_a_callers_fetch_and_of_the_mock(void) {
  voxgig_value* taken = v_list();
  voxgig_value* fetch = cmap(1, "fetch", vfn(takes, taken));
  ProjectNameSDK* clients[] = {
    made(at_path(cmap(3, "base", v_str(API), "system", fetch, "auth", auth_off()))),
    test_sdk(NULL, at_path(cmap(1, "base", v_str(API)))),
  };
  const char* file = textf("%s/file", DECLARED);
  for (int i = 0; i < 2; i++) {
    const char* mode = clients[i]->mode;
    voxgig_value* added = heading(built(file), "authorization", v_str("Bearer " BEARER));
    refused(mode, handed_to(clients[i], file, added), "authorization", BEARER, NULL);
    refused(mode, handed_to(clients[i], textf("%s/file", OTHERHOST), built(file)), "URL", NULL, NULL);
  }
  CHECK_INT_EQ(sized(taken), 0, "what the caller's fetch was handed");
  CHECK_INT_EQ(status_of(handed_to(clients[0], file, built(file))), 200, "an unchanged one");
  voxgig_value* expected = clist(1, v_str(textf("%s omit {\"range\":\"bytes=0-9\"}", file)));
  CHECK(v_eq(taken, expected), voxgig_jsonify(taken, NULL));
}

static void a_clients_redirect_elsewhere_drops_its_credential(void) {
  const char* name = loadable();
  if (NULL == name) return;
  static const char* const names[] = { "authorization", "cookie" };
  for (int declares = 0; declares < 2; declares++) {
    world_fresh();
    redirecting_to(declares ? textf("%s/landed", OTHERHOST) : LANDED);
    loaded(based().options, name, declares ? clist(1, server_at(DECLARED)) : NULL);
    if (stays(only("the request", arrivals("api")))) continue;
    voxgig_value* sent = only(WORLD->moved, arrivals("other"));
    for (int i = 0; i < 2; i++) CHECK_STR_EQ(header(sent, names[i]), "", names[i]);
    CHECK(!holds(sent, BEARER), WORLD->moved);
    CHECK_STR_EQ(header(sent, "x-opt"), OPT, WORLD->moved);
  }
}

static void a_bare_request_is_found_by_its_definition_or_by_its_call(void) {
  Context* ctx = call_of(stack_of((Case){ 0 }));
  const char* file = textf("%s/file", DECLARED);
  voxgig_value* def = sent_with("put", cmap(1, "Range", v_str(" bytes=0-9 ")));
  voxgig_value* bare = mark_bare(file, def);
  voxgig_value* record = cmap(3, "url", v_str(file), "method", v_str("PUT"),
    "headers", cmap(1, "range", v_str("bytes=0-9")));
  CHECK(v_eq(call_vfn(bare, v_undef()), record), "what it was built with");

  voxgig_value* plain = sent_with("PUT", v_map());
  CHECK(bare == bare_of(ctx, file, def), "by its definition");
  CHECK(NULL == bare_of(ctx, file, plain), "a plain request");
  ctx_out_extra_set(ctx, "bare", clist(1, bare));
  CHECK(bare == bare_of(ctx, file, plain), "by its call and URL");
  CHECK(bare == bare_of(ctx, textf("%s/other", OTHERHOST), plain), "moved to another host");
  CHECK(NULL == bare_of(ctx, textf("%s/ok", API), plain), "the API's own, beside it");
}

int main(void) {
  bool open = world_open();
  CHECK(open, "the servers of these cases");
  if (!open) TEST_SUMMARY("origin");
  LANDED = textf("%s/landed", DECLARED);

  RUN(a_point_carries_the_servers_it_declares);
  RUN(a_point_carries_the_links_its_answer_hands_out);
  RUN(the_clients_base_is_the_apis);
  RUN(a_url_that_a_fetch_could_read_another_way_names_no_origin);
  RUN(a_declared_server_is_the_apis_for_its_point_alone);
  RUN(a_links_own_is_the_apis_for_that_link_alone);
  RUN(a_client_without_a_base_has_none);
  RUN(a_direct_calls_url_is_the_apis_without_a_base);
  RUN(the_tls_trust_holds_there_and_where_a_request_that_is_not_bare_began);
  RUN(a_server_takes_the_callers_variables_by_name);
  RUN(a_servers_variable_without_a_value_is_missing);
  RUN(a_relative_server_is_read_against_the_base);
  RUN(a_variable_that_opens_the_url_stands_for_its_origin);
  RUN(a_servers_variable_may_be_named_with_hyphens);
  RUN(a_server_names_the_origin_it_is_reached_at);
  RUN(control_the_api_gets_every_credential);
  RUN(another_origin_gets_nothing_of_the_clients);
  RUN(a_stated_credential_is_sent_as_stated_and_masked);
  RUN(a_redirect_names_a_capability_of_its_call_alone);
  RUN(a_hop_of_a_bare_request_is_never_signed);
  RUN(a_wrapper_that_changes_a_bare_requests_headers_fails_it);
  RUN(a_wrapper_that_moves_a_bare_request_fails_it);
  RUN(a_rebuilt_bare_request_is_still_sent_bare);
  RUN(a_wrapper_that_rebuilds_a_bare_request_and_moves_it_fails_it);
  RUN(a_request_to_the_api_beside_a_bare_one_of_its_call_is_the_apis);
  RUN(a_header_added_under_another_spelling_is_refused);
  RUN(headers_are_read_as_the_transport_reads_them);
  RUN(a_bare_requests_streamed_body_arrives_and_its_operation_keeps_its_own);
  RUN(every_transport_feature_passes_a_bare_request_as_it_is);
  RUN(a_redirect_to_a_declared_server_keeps_the_credential);
  RUN(a_redirect_elsewhere_drops_the_credential);
  RUN(a_hop_between_two_of_the_apis_origins_is_signed_again);
  RUN(a_chain_that_left_the_api_is_never_signed_again);
  RUN(every_answer_names_the_url_that_gave_it);
  RUN(direct_sends_its_credential_where_the_client_has_no_base);
  RUN(direct_sends_to_the_base_where_the_client_has_one);
  RUN(a_clients_redirect_to_a_declared_server_keeps_its_credential);
  RUN(an_operation_goes_to_the_server_it_declares);
  RUN(a_declared_servers_variable_is_the_callers_to_give);
  RUN(the_server_variable_options_own_default_fills_a_declared_server);
  RUN(the_check_is_in_front_of_a_callers_fetch_and_of_the_mock);
  RUN(a_clients_redirect_elsewhere_drops_its_credential);
  RUN(a_bare_request_is_found_by_its_definition_or_by_its_call);

  world_close();
  printf("origin: %d case(s)\n", CASES);
  TEST_SUMMARY("origin");
}

#endif
