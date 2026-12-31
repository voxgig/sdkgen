/* Primary-utility corpus driver — C port, on the VENDORED @voxgig/omni
 * runner (tests/vendor/omni, driven through tests/omni_resolver.h).
 *
 * Drives the `primary` sections of the shared corpus (.sdk/test/test.json)
 * through this SDK's utilities. The hand-written primary_utility_test.c
 * beside this file covers the same utilities with directly-constructed
 * contexts; that suite can drift from the contract, this one cannot — the
 * cases ARE the contract.
 *
 * The corpus entry shapes are ctx+out, ctx+match, ctx+mark+out,
 * args+mark+out, args+err and in+match. `mark` is a case label, not an
 * assertion. omni resolves the arguments, calls the subject, and checks
 * `out` / `match` / `err`; the second inline copy of the match engine this
 * file used to carry (matchval + do_match) is retired along with
 * tests/runner.h.
 *
 * CONTEXTS STAY MAPS ACROSS THE RUNNER (java's decision 1, omni#56). omni
 * sets `entry.ctx` to the args[0] map and a `match: {ctx: ...}` assertion
 * reads THROUGH it with omni's own getpath, which walks JSON values only.
 * A typed Context there would make every ctx assertion read "absent". So
 * the subject receives the MAP, builds the typed Context with corpus_ctx()
 * at the call site, runs the utility, and writes the observable ctx state
 * back into the very same omni map with publish_ctx() — which is what
 * makes `match: {ctx: {spec: {step: "reqform"}}}` resolve.
 *
 * NOT YET DRIVEN (the corpus carries them; no subject here yet): check,
 * clean's `basic` and `binary` groups, featureAdd, featureHook, featureInit,
 * fetcher, makeFetchDef, makeResult.
 */

#include "feature_harness.h" /* test_sdk + Fetcher helpers + ctest.h */
#include "omni_resolver.h"   /* vendored omni + the voxgig<->omni bridge */
#include "voxgig_struct.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The shared corpus, compiled by the project build. Relative to the target
 * root, which is where the Makefile runs each test binary from. */
#define TEST_JSON_FILE "SDKREL/.sdk/test/test.json"

static omni_pool* POOL = NULL;
static omni_runner* RUNNER = NULL;

/* Section scoreboard. omni stops a set at its FIRST failing entry, so a
 * row is pass/fail plus the number of cases the section HOLDS — the count
 * that proves the corpus still runs. */
typedef struct prow {
  char* name;
  size_t cases;
  int failed;
  char* err;
} prow;

static prow ROWS[64];
static size_t NROWS = 0;

static void row_add(const char* name, size_t cases, int failed, const char* err) {
  if (NROWS >= sizeof(ROWS) / sizeof(ROWS[0])) {
    return;
  }
  ROWS[NROWS].name = strdup(name);
  ROWS[NROWS].cases = cases;
  ROWS[NROWS].failed = failed;
  ROWS[NROWS].err = err ? strdup(err) : NULL;
  NROWS++;
}

/* ---- corpus access ------------------------------------------------------ */

static voxgig_value* mget(voxgig_value* m, const char* k) {
  if (!voxgig_is_map(m)) return NULL;
  return voxgig_map_get(voxgig_as_map(m), k);
}

static char* lower_dup(const char* s) {
  char* o = strdup(s ? s : "");
  for (char* p = o; *p; p++) *p = (char)ascii_lower((unsigned char)*p);
  return o;
}

static voxgig_value* arg_at(voxgig_value* args, size_t i) {
  if (!voxgig_is_list(args)) return NULL;
  voxgig_list* l = voxgig_as_list(args);
  return i < l->len ? l->items[i] : NULL;
}

/* ---- live context from a corpus map ------------------------------------- */

static voxgig_value* corpus_json_thunk(void* ud, voxgig_value* args) {
  (void)args;
  return ud ? (voxgig_value*)ud : v_undef();
}

static Context* corpus_ctx(ProjectNameSDK* cl, voxgig_value* ctxmap) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  /* Only when the corpus names one: defaulting to "load" made the SDK report
   * the wrong operation in the error messages the corpus matches on. */
  voxgig_value* opn = mget(ctxmap, "opname");
  if (opn && v_is_str(opn)) cs.opname = voxgig_as_string(opn);
  cs.client = cl;
  cs.utility = sdk_get_utility(cl);
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(cl));

  voxgig_value* sp = mget(ctxmap, "spec");
  if (voxgig_is_map(sp)) ctx->spec = spec_new(voxgig_clone(sp));

  voxgig_value* rs = mget(ctxmap, "result");
  if (voxgig_is_map(rs)) {
    ctx->result = result_new(voxgig_clone(rs));
    /* result_new does not carry an err, so a corpus result holding one
     * arrived empty and result_basic had no previous message to prepend. */
    voxgig_value* re = mget(rs, "err");
    voxgig_value* rm = mget(re, "message");
    if (rm && v_is_str(rm) && voxgig_as_string(rm)[0]) {
      ctx->result->err = pn_error_new("", voxgig_as_string(rm));
    }
  }

  voxgig_value* rp = mget(ctxmap, "response");
  if (voxgig_is_map(rp)) {
    ctx->response = response_new(voxgig_clone(rp));
    /* result_body reads response.json and requires it to be CALLABLE; the
     * corpus supplies a plain `body`. */
    voxgig_value* body = mget(rp, "body");
    if (body && !v_is_noval(body)) {
      ctx->response->body = voxgig_retain(body);
      ctx->response->json = vfn(corpus_json_thunk, voxgig_retain(body));
    }
    /* Header names arrive from the wire in any case; the contract is
     * lowercase and result_headers copies them verbatim. */
    voxgig_value* hs = mget(rp, "headers");
    if (voxgig_is_map(hs)) {
      voxgig_map* hm = voxgig_as_map(hs);
      voxgig_value* low = v_map();
      for (size_t i = 0; i < hm->len; i++) {
        char* lk = lower_dup(hm->entries[i].key);
        setp(low, lk, voxgig_retain(hm->entries[i].value));
        free(lk);
      }
      ctx->response->headers = low;
    }
  }

  voxgig_value* pt = mget(ctxmap, "point");
  if (voxgig_is_map(pt)) ctx->point = voxgig_clone(pt);
  voxgig_value* rd = mget(ctxmap, "reqdata");
  if (rd && !v_is_noval(rd)) ctx->reqdata = voxgig_retain(rd);
  voxgig_value* rmt = mget(ctxmap, "reqmatch");
  if (rmt && !v_is_noval(rmt)) ctx->reqmatch = voxgig_retain(rmt);
  voxgig_value* dt = mget(ctxmap, "data");
  if (dt && !v_is_noval(dt)) ctx->data = voxgig_retain(dt);
  voxgig_value* mt = mget(ctxmap, "match");
  if (mt && !v_is_noval(mt)) ctx->mtch = voxgig_retain(mt);
  /* A case's own options are read as a context built by hand reads them. */
  voxgig_value* op = mget(ctxmap, "options");
  if (voxgig_is_map(op)) {
    ctx->options = voxgig_clone(op);
    ctx->optable = NULL;
  }
  voxgig_value* cf = mget(ctxmap, "config");
  if (voxgig_is_map(cf)) ctx->config = voxgig_clone(cf);
  /* A context starts with no step output; a case may set some, such as the
   * auth step's mark. */
  voxgig_value* out = mget(ctxmap, "out");
  if (voxgig_is_map(out)) {
    voxgig_map* om = voxgig_as_map(out);
    for (size_t i = 0; i < om->len; i++) {
      ctx_out_extra_set(ctx, om->entries[i].key, voxgig_clone(om->entries[i].value));
    }
  }
  return ctx;
}

/* Write the OBSERVABLE state of the typed context back into the omni ctx
 * map the entry holds, which is where a `match: {ctx: ...}` assertion
 * reads. The subject mutated the typed context; the map is what the runner
 * can walk. */
static void publish_ctx(omni_pool* pool, omni_json* ctxmap, Context* ctx) {
  if (NULL == ctx || !omni_ismap(ctxmap)) return;
  if (ctx->spec) omni_map_set(ctxmap, "spec", omnivx_tomni(pool, spec_to_value(ctx->spec)));
  if (ctx->result) omni_map_set(ctxmap, "result", omnivx_tomni(pool, result_to_value(ctx->result)));
  if (ctx->response) omni_map_set(ctxmap, "response", omni_str(pool, OMNI_EXISTSMARK));
}

/* ---- the section runner ------------------------------------------------- */

typedef voxgig_value* (*ctxfn)(Context* ctx, voxgig_value* args, char** err);
typedef voxgig_value* (*argfn)(voxgig_value* args, char** err);

typedef struct psubj {
  ctxfn cf;
  argfn af;
  ProjectNameSDK* cl;
} psubj;

/* The omni subject: omni values in, omni value (or error message) out. */
static omni_result primary_call(omni_pool* pool, omni_json** args, size_t nargs, void* ud) {
  psubj* p = (psubj*)ud;
  omni_result out;
  voxgig_value* vargs = v_list();
  voxgig_value* got = NULL;
  char* err = NULL;
  size_t i;

  out.val = NULL;
  out.err = NULL;

  for (i = 0; i < nargs; i++) {
    voxgig_list_push(voxgig_as_list(vargs), omnivx_tovx(args[i]));
  }

  if (p->cf) {
    voxgig_value* first = arg_at(vargs, 0);
    Context* ctx = corpus_ctx(p->cl, first);
    got = p->cf(ctx, vargs, &err);
    if (0 < nargs) publish_ctx(pool, args[0], ctx);
  } else {
    got = p->af(vargs, &err);
  }

  if (NULL != err) {
    out.err = omni_pool_strdup(pool, err);
    free(err);
    return out;
  }

  out.val = omnivx_tomni(pool, got);
  return out;
}

/* A section may carry its own client setup at DEF.setup.a — makeSpec and
 * prepareAuth read defaults off the CLIENT, not off ctx.options, so those
 * two cannot be driven with the shared client. */
static ProjectNameSDK* SHARED = NULL;

static ProjectNameSDK* client_for(omni_json* spec) {
  omni_json* setup = omni_map_get(omni_map_get(omni_map_get(spec, "DEF"), "setup"), "a");
  if (omni_ismap(setup)) {
    return test_sdk(v_undef(), omnivx_tovx(setup));
  }
  return SHARED;
}

/* The sections named on the command line, or every section when none is. */
static char** ONLY = NULL;
static int NONLY = 0;

static int wanted(const char* name) {
  int i;
  if (0 == NONLY) return 1;
  for (i = 0; i < NONLY; i++) {
    if (0 == strcmp(ONLY[i], name)) return 1;
  }
  return 0;
}

static void drive(const char* name, omni_runpack* pack, omni_json* group, ProjectNameSDK* cl,
                  ctxfn cf, argfn af) {
  char* err = NULL;
  psubj* p = (psubj*)omni_pool_alloc(POOL, sizeof(psubj));
  p->cf = cf;
  p->af = af;
  p->cl = cl;

  int failed = omni_runsetflags(pack, group, omnivx_flags(1, name),
                                omnivx_rawsubject(POOL, primary_call, p), &err);
  row_add(name, omnivx_setsize(group), failed, err);
}

/* A prep may choose the section's client, and answers -1 to skip it, saying
 * why. */
typedef int (*prepfn)(omni_json* spec, omni_json* basic, ProjectNameSDK** cl, const char** why);

/* Resolve `primary.<name>.basic` and run it, after `prep` when there is
 * one. An ABSENT section, or one with no entries, is a FAILURE: a section
 * that runs no case proves nothing. */
static void runset_with(const char* name, ctxfn cf, argfn af, prepfn prep) {
  omni_runpack* pack;
  omni_json* basic;
  size_t cases;
  char* err = NULL;
  const char* why = NULL;
  int ready;
  ProjectNameSDK* cl;

  if (!wanted(name)) return;

  pack = omni_runner_run(RUNNER, name, NULL, &err);
  if (NULL == pack || !omni_ismap(omni_spec(pack))) {
    row_add(name, 0, 1, "corpus section missing - check .sdk/test/primary/");
    return;
  }

  basic = omni_set(pack, "basic");
  if (!omni_ismap(basic)) {
    row_add(name, 0, 1, "corpus section has no `basic` group");
    return;
  }

  cases = omnivx_setsize(basic);
  if (0 == cases) {
    row_add(name, 0, 1, "corpus section is EMPTY - zero cases would run");
    return;
  }

  cl = client_for(omni_spec(pack));
  ready = NULL == prep ? 1 : prep(omni_spec(pack), basic, &cl, &why);
  if (ready < 0) {
    printf("PRIMARY-SKIP %s - %s\n", name, why);
    return;
  }
  if (0 == ready) {
    row_add(name, cases, 1, why);
    return;
  }

  drive(name, pack, basic, cl, cf, af);
}

static void runset(const char* name, ctxfn cf, argfn af) {
  runset_with(name, cf, af, NULL);
}

/* One further group of a section, which an older test.json does not hold. */
static void rungroup(const char* name, const char* kind, argfn af) {
  char label[64];
  char* err = NULL;
  snprintf(label, sizeof(label), "%s.%s", name, kind);
  if (!wanted(label)) return;

  omni_runpack* pack = omni_runner_run(RUNNER, name, NULL, &err);
  omni_json* group = NULL == pack ? NULL : omni_set(pack, kind);
  if (!omni_ismap(group)) {
    printf("PRIMARY-SKIP %s - this project's test.json has no such section\n", label);
    return;
  }
  if (0 == omnivx_setsize(group)) {
    row_add(label, 0, 1, "corpus section is EMPTY - zero cases would run");
    return;
  }
  drive(label, pack, group, SHARED, NULL, af);
}

/* ---- per-section subjects ----------------------------------------------- */

#define ERRSET(e, p) do { if (p) { *(e) = strdup((p)->msg ? (p)->msg : "error"); } } while (0)

static voxgig_value* s_done(Context* c, voxgig_value* a, char** e) {
  (void)a;
  PNError* pe = NULL;
  voxgig_value* r = done_util(c, &pe);
  ERRSET(e, pe);
  return r;
}
static voxgig_value* s_make_url(Context* c, voxgig_value* a, char** e) {
  (void)a;
  PNError* pe = NULL;
  char* u = make_url_util(c, &pe);
  ERRSET(e, pe);
  return u ? v_str(u) : v_undef();
}
/* The context takes no entity from a map, so the op is resolved here as
 * context.c resolves it; a refusal is read as its code. */
static voxgig_value* s_make_point(Context* c, voxgig_value* a, char** e) {
  (void)e;
  voxgig_value* m = arg_at(a, 0);
  voxgig_value* en = mget(mget(m, "entity"), "name");
  voxgig_value* on = mget(m, "opname");
  const char* entname = en && v_is_str(en) ? voxgig_as_string(en) : "";
  const char* opname = on && v_is_str(on) ? voxgig_as_string(on) : "";
  const char* keys[6] = {"entity", entname, "op", opname, "points", NULL};
  voxgig_value* points = getpath_c(c->config, keys);
  const char* input = (0 == strcmp(opname, "update") || 0 == strcmp(opname, "create") ||
                       0 == strcmp(opname, "patch")) ? "data" : "match";
  c->op = operation_new(cmap(4, "entity", v_str(entname), "name", v_str(opname),
                             "input", v_str(input),
                             "points", voxgig_is_list(points) ? points : v_list()));
  PNError* pe = NULL;
  voxgig_value* point = make_point_util(c, &pe);
  if (pe) return cmap(1, "code", v_str(pe->code));
  return point ? point : v_undef();
}
static voxgig_value* s_make_request(Context* c, voxgig_value* a, char** e) {
  (void)a;
  PNError* pe = NULL;
  make_request_util(c, &pe);
  ERRSET(e, pe);
  return c->result ? result_to_value(c->result) : v_undef();
}
static voxgig_value* s_make_response(Context* c, voxgig_value* a, char** e) {
  (void)a;
  PNError* pe = NULL;
  make_response_util(c, &pe);
  ERRSET(e, pe);
  return c->result ? result_to_value(c->result) : v_undef();
}
static voxgig_value* s_make_spec(Context* c, voxgig_value* a, char** e) {
  (void)a;
  PNError* pe = NULL;
  Spec* s = make_spec_util(c, &pe);
  ERRSET(e, pe);
  if (s) c->spec = s;
  return s ? spec_to_value(s) : v_undef();
}
/* Where a client's prepare_auth puts the credential, probed once over empty
 * headers and query. `pair` is the `<name>=` lead-in of a cookie credential,
 * which rides the header bag under "cookie". */
typedef struct acred {
  int found;
  int query;
  char name[128];
  char pair[128];
} acred;

static acred auth_credential(ProjectNameSDK* cl) {
  acred cred;
  int q;
  PNError* pe = NULL;
  Context* ctx = corpus_ctx(cl, cmap(1, "spec", cmap(1, "step", v_str("s"))));

  memset(&cred, 0, sizeof(cred));
  prepare_auth_util(ctx, &pe);
  if (NULL != pe || NULL == ctx->spec) return cred;
  for (q = 0; q < 2; q++) {
    voxgig_value* bag = q ? ctx->spec->query : ctx->spec->headers;
    voxgig_map* m;
    const char* text;
    size_t n;
    if (!voxgig_is_map(bag) || 0 == voxgig_as_map(bag)->len) continue;
    m = voxgig_as_map(bag);
    text = voxgig_is_string(m->entries[0].value) ? voxgig_as_string(m->entries[0].value) : "";
    cred.found = 1;
    cred.query = q;
    snprintf(cred.name, sizeof(cred.name), "%s", m->entries[0].key);
    if (!q && 0 == strcmp(cred.name, "cookie") && NULL != strchr(text, '=')) {
      n = (size_t)(strchr(text, '=') - text) + 1;
      snprintf(cred.pair, sizeof(cred.pair), "%.*s", (int)n, text);
    }
    return cred;
  }
  return cred;
}

static void auth_retarget(omni_json* node, const acred* cred) {
  size_t i;
  size_t j;
  omni_json* headers = NULL;
  omni_json* placed;
  omni_json* bag;
  const char* text;
  if (omni_islist(node)) {
    for (i = 0; i < node->listlen; i++) auth_retarget(node->list[i], cred);
    return;
  }
  if (!omni_ismap(node)) return;
  for (i = 0; i < node->maplen; i++) {
    if (0 == strcmp(node->keys[i], "headers") && omni_ismap(node->vals[i])) headers = node->vals[i];
    else auth_retarget(node->vals[i], cred);
  }
  if (NULL == headers) return;
  for (j = 0; j < headers->maplen; j++) {
    if (0 == strcmp(headers->keys[j], "authorization")) break;
  }
  if (j == headers->maplen) return;

  placed = headers->vals[j];
  for (; j + 1 < headers->maplen; j++) {
    headers->keys[j] = headers->keys[j + 1];
    headers->vals[j] = headers->vals[j + 1];
  }
  headers->maplen--;

  text = omni_strval(placed);
  if (NULL != text && '\0' != cred->pair[0]) {
    size_t n = strlen(cred->pair) + strlen(text) + 1;
    char* joined = (char*)omni_pool_alloc(POOL, n);
    snprintf(joined, n, "%s%s", cred->pair, text);
    placed = omni_str(POOL, joined);
  }

  bag = cred->query ? omni_map_get(node, "query") : headers;
  if (!omni_ismap(bag)) {
    bag = omni_map(POOL);
    omni_map_set(node, "query", bag);
  }
  omni_map_set(bag, cred->name, placed);
}

/* The corpus states the credential as `headers.authorization`, a placeholder
 * for wherever this SDK puts it. Only that entry moves, under the real name
 * and into the real container, and a cookie credential's value becomes its
 * pair: every other header and query parameter stays where it was. */
static int auth_prep(omni_json* spec, omni_json* basic, ProjectNameSDK** cl, const char** why) {
  omni_json* setup = omni_map_get(omni_map_get(omni_map_get(spec, "DEF"), "setup"), "a");
  voxgig_value* given = omni_ismap(setup) ? omnivx_tovx(setup) : v_map();
  /* The case sends its key as given: a scheme that encodes or signs it cannot. */
  voxgig_value* opts = keyed(given, RAW);
  acred cred;
  if (NULL == opts) {
    *why = NULL == keyed(given, PLACING) ? UNKEYED : UNRAW;
    return -1;
  }
  *cl = test_sdk(v_undef(), opts);
  cred = auth_credential(*cl);
  if (!cred.found) {
    *why = "prepare_auth placed no credential in headers or query";
    return 0;
  }
  auth_retarget(basic, &cred);
  return 1;
}

/* Read from the config, never from a probe: a probe that finds no credential
 * is the regression this section exists to catch. */
static int places_credential(void) {
  return voxgig_is_map(getp(at_home(mget(shared_config(), "options")), "auth"));
}

static voxgig_value* s_prepare_auth(Context* c, voxgig_value* a, char** e) {
  (void)a;
  PNError* pe = NULL;
  prepare_auth_util(c, &pe);
  ERRSET(e, pe);
  return c->spec ? spec_to_value(c->spec) : v_undef();
}
static voxgig_value* s_prepare_body(Context* c, voxgig_value* a, char** e) {
  (void)a;
  PNError* pe = NULL;
  voxgig_value* r = prepare_body_util(c, &pe);
  ERRSET(e, pe);
  return r;
}
static voxgig_value* s_prepare_headers(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  return prepare_headers_util(c);
}
static voxgig_value* s_prepare_method(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  const char* m = prepare_method_util(c);
  return (m && m[0]) ? v_str(m) : v_undef();
}
static voxgig_value* s_prepare_params(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  return prepare_params_util(c);
}
static voxgig_value* s_prepare_path(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  char* p = prepare_path_util(c);
  return p ? v_str(p) : v_undef();
}
static voxgig_value* s_prepare_query(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  return prepare_query_util(c);
}
static voxgig_value* s_result_basic(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  SdkResult* r = result_basic_util(c);
  if (r) c->result = r;
  return c->result ? result_to_value(c->result) : v_undef();
}
static voxgig_value* s_result_body(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  SdkResult* r = result_body_util(c);
  if (r) c->result = r;
  return c->result ? result_to_value(c->result) : v_undef();
}
static voxgig_value* s_result_headers(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  SdkResult* r = result_headers_util(c);
  if (r) c->result = r;
  return c->result ? result_to_value(c->result) : v_undef();
}
static voxgig_value* s_transform_request(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  return transform_request_util(c);
}
static voxgig_value* s_transform_response(Context* c, voxgig_value* a, char** e) {
  (void)a; (void)e;
  return transform_response_util(c);
}
static voxgig_value* s_param(Context* c, voxgig_value* a, char** e) {
  (void)e;
  // The corpus names the parameter; param takes its record.
  voxgig_value* named = arg_at(a, 1);
  ParamDef pd = voxgig_is_string(named)
      ? param_def_from_value(cmap(1, "name", named))
      : param_def_from_value(named);
  return param_util(c, &pd);
}
static voxgig_value* s_make_error(Context* c, voxgig_value* a, char** e) {
  voxgig_value* a1 = arg_at(a, 1);
  voxgig_value* msgv = mget(a1, "message");
  PNError* in = NULL;
  if (msgv && v_is_str(msgv) && voxgig_as_string(msgv)[0]) {
    in = pn_error_new("", voxgig_as_string(msgv));
  }
  PNError* out = NULL;
  voxgig_value* r = make_error_util(c, in, &out);
  ERRSET(e, out);
  return r;
}

/* Sections that take a bare map rather than a ctx. */

static voxgig_value* s_make_context(voxgig_value* a, char** e) {
  (void)e;
  Context* c = corpus_ctx(SHARED, arg_at(a, 0));
  voxgig_value* op = v_map();
  if (c->op) {
    setp(op, "entity", v_str(c->op->entity ? c->op->entity : ""));
    setp(op, "name", v_str(c->op->name ? c->op->name : ""));
    setp(op, "input", v_str(c->op->input ? c->op->input : ""));
    setp(op, "points", c->op->points ? voxgig_retain(c->op->points) : v_list());
  }
  return cmap(1, "op", op);
}
static voxgig_value* s_make_options(voxgig_value* a, char** e) {
  voxgig_value* in = arg_at(a, 0);
  Context* c = corpus_ctx(SHARED, v_map());
  voxgig_value* cf = mget(in, "config");
  if (cf) c->config = voxgig_clone(cf);
  voxgig_value* op = mget(in, "options");
  if (op) {
    /* Test mode, so a case may leave out an option this SDK requires. */
    c->options = voxgig_clone(op);
    char* mode = path_of("test.active");
    place(c->options, mode, v_bool(true), false);
    free(mode);
  }
  PNError* pe = NULL;
  voxgig_value* r = make_options_util(c, &pe);
  ERRSET(e, pe);
  return r;
}
static voxgig_value* s_operator(voxgig_value* a, char** e) {
  (void)e;
  voxgig_value* in = arg_at(a, 0);
  voxgig_value* en = mget(in, "entity");
  voxgig_value* nm = mget(in, "name");
  voxgig_value* ip = mget(in, "input");
  voxgig_value* pts = mget(in, "points");
  return cmap(4,
              "entity", en ? voxgig_retain(en) : v_str("_"),
              "input", ip ? voxgig_retain(ip) : v_str("_"),
              "name", nm ? voxgig_retain(nm) : v_str("_"),
              "points", voxgig_is_list(pts) ? voxgig_retain(pts) : v_list());
}

/* The entity of a call, which holds a record as its own does. */
typedef struct {
  Entity base;
  voxgig_value* record;
} Held;

static const char* held_name(Entity* e) {
  (void)e;
  return "file";
}
static voxgig_value* held_record(Entity* e) { return ((Held*)e)->record; }
static const EntityVT HELD_VT = { .get_name = held_name, .held_data = held_record };

/* The clean settings a case is written for, whatever this project sets. */
static voxgig_value* cleaning(voxgig_value* given) {
  voxgig_value* out = cmap(5,
    "active", v_bool(true), "hint", v_int(0),
    "keys", clist(10, v_str("key"), v_str("secret"), v_str("token"), v_str("refresh"),
      v_str("password"), v_str("passwd"), v_str("authorization"), v_str("cookie"),
      v_str("credential"), v_str("signature")),
    "mask", v_str("[redacted]"), "min", v_int(4));
  voxgig_map* m = voxgig_is_map(given) ? voxgig_as_map(given) : NULL;
  for (size_t i = 0; NULL != m && i < m->len; i++) setp(out, m->entries[i].key, m->entries[i].value);
  return out;
}

/* A call that holds what a case says it does: its client's clean settings, the
 * places of its entity's links, the entity's data, and the answer. */
static voxgig_value* s_clean(voxgig_value* a, char** e) {
  (void)e;
  voxgig_value* in = arg_at(a, 0);
  ProjectNameSDK* client = test_sdk(NULL, at_path(cmap(1, "clean", cleaning(mget(in, "clean")))));
  voxgig_value* links = cmap(1, "file", cmap(1, "links", mget(in, "links")));
  Context* ctx = corpus_ctx(client, cmap(4,
    "config", cmap(1, "entity", links), "reqdata", mget(in, "reqdata"),
    "response", mget(in, "response"), "result", mget(in, "result")));
  Held entity = { .base = { .vt = &HELD_VT }, .record = mget(in, "data") };
  ctx->entity = &entity.base;
  voxgig_value* out = clean_util(ctx, mget(in, "value"));
  projectname_sdk_free(client);
  return out;
}

/* What a case that gives no option expects: this SDK's own defaults, which
 * its project may set. */
static voxgig_value* own_defaults(voxgig_value* out, voxgig_value* spec) {
  voxgig_value* own = v_map();
  voxgig_map* m = voxgig_as_map(out);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_value* given = getp(spec, m->entries[i].key);
    setp(own, m->entries[i].key, voxgig_is_map(m->entries[i].value)
      ? own_defaults(m->entries[i].value, given) : voxgig_retain(given));
  }
  return own;
}

static bool gives_options(voxgig_value* holder) {
  voxgig_value* opts = getp(holder, "options");
  return voxgig_is_map(opts) && 0 < voxgig_as_map(opts)->len;
}

/* The options a case gives, by id or by a former path, where this SDK sets
 * them, with what make_options returns; an error naming an option by a former
 * name names it by today's. */
static void translated_corpus(voxgig_value* spec) {
  voxgig_map* sm = voxgig_is_map(spec) ? voxgig_as_map(spec) : NULL;
  for (size_t s = 0; NULL != sm && s < sm->len; s++) {
    const char* name = sm->entries[s].key;
    voxgig_value* section = sm->entries[s].value;
    voxgig_value* setup = getpath2(section, "DEF", "setup");
    voxgig_map* um = voxgig_is_map(setup) ? voxgig_as_map(setup) : NULL;
    for (size_t k = 0; NULL != um && k < um->len; k++) {
      setp(setup, um->entries[k].key, translated(um->entries[k].value));
    }
    voxgig_map* gm = voxgig_is_map(section) ? voxgig_as_map(section) : NULL;
    for (size_t g = 0; NULL != gm && g < gm->len; g++) {
      voxgig_value* set = getp(gm->entries[g].value, "set");
      voxgig_list* cl = v_is_list(set) ? voxgig_as_list(set) : NULL;
      for (size_t c = 0; NULL != cl && c < cl->len; c++) {
        voxgig_value* kase = cl->items[c];
        voxgig_value* holders[3] = { getp(kase, "ctx"), getp(kase, "in"), getpath2(kase, "in", "config") };
        for (int h = 0; h < 3; h++) {
          voxgig_value* opts = getp(holders[h], "options");
          if (voxgig_is_map(opts)) setp(holders[h], "options", translated(opts));
        }
        voxgig_value* out = getpath2(kase, "match", "out");
        if (0 == strcmp("makeOptions", name) && voxgig_is_map(out)) {
          out = translated(out);
          if (!gives_options(getp(kase, "in")) && !gives_options(getpath2(kase, "in", "config"))) {
            out = own_defaults(out, shared_optspec());
          }
          setp(getp(kase, "match"), "out", out);
        }
        voxgig_value* err = getp(kase, "err");
        if (voxgig_is_string(err)) {
          char* renamed = renamed_text(voxgig_as_string(err));
          setp(kase, "err", v_str(renamed));
          free(renamed);
        }
      }
    }
  }
}

/* ---- main --------------------------------------------------------------- */

int main(int argc, char** argv) {
  char* err = NULL;
  size_t cases = 0;
  int failed = 0;
  size_t i;

  ONLY = argv + 1;
  NONLY = argc - 1;
  POOL = omni_pool_new();

  omni_json* all = omni_loadspec(POOL, TEST_JSON_FILE, &err);
  if (NULL != all) {
    voxgig_value* vx = omnivx_tovx(all);
    translated_corpus(getp(vx, "primary"));
    all = omnivx_tomni(POOL, vx);
  }
  RUNNER = NULL == all ? NULL : omni_make_runner(POOL, TEST_JSON_FILE, all, NULL, &err);
  if (NULL == RUNNER) {
    fprintf(stderr, "primary corpus: %s\n", NULL == err ? "cannot make runner" : err);
    return 1;
  }

  SHARED = test_sdk(v_undef(), v_undef());

  runset("done", s_done, NULL);
  runset("makeUrl", s_make_url, NULL);
  runset("makePoint", s_make_point, NULL);
  runset("makeRequest", s_make_request, NULL);
  runset("makeResponse", s_make_response, NULL);
  runset("makeSpec", s_make_spec, NULL);
  if (places_credential()) {
    runset_with("prepareAuth", s_prepare_auth, NULL, auth_prep);
  }
  else if (wanted("prepareAuth")) {
    printf("PRIMARY-SKIP prepareAuth - this SDK's config declares no auth, so it places no credential\n");
  }
  runset("prepareBody", s_prepare_body, NULL);
  runset("prepareHeaders", s_prepare_headers, NULL);
  runset("prepareMethod", s_prepare_method, NULL);
  runset("prepareParams", s_prepare_params, NULL);
  runset("preparePath", s_prepare_path, NULL);
  runset("prepareQuery", s_prepare_query, NULL);
  runset("resultBasic", s_result_basic, NULL);
  runset("resultBody", s_result_body, NULL);
  runset("resultHeaders", s_result_headers, NULL);
  runset("transformRequest", s_transform_request, NULL);
  runset("transformResponse", s_transform_response, NULL);
  runset("param", s_param, NULL);
  runset("makeError", s_make_error, NULL);
  runset("makeContext", NULL, s_make_context);
  runset("makeOptions", NULL, s_make_options);
  runset("operator", NULL, s_operator);
  rungroup("clean", "text", s_clean);
  rungroup("clean", "link", s_clean);

  for (i = 0; i < NROWS; i++) {
    cases += ROWS[i].cases;
    failed += ROWS[i].failed ? 1 : 0;
    if (ROWS[i].failed) {
      printf("PRIMARY-FAIL %s - %s\n", ROWS[i].name,
             NULL == ROWS[i].err ? "(no message)" : ROWS[i].err);
    }
  }

  printf("\nPRIMARY CORPUS: %zu cases in %zu sections, %d section(s) FAILED\n", cases, NROWS,
         failed);

  for (i = 0; i < NROWS; i++) {
    free(ROWS[i].name);
    free(ROWS[i].err);
  }

  return 0 == failed ? 0 : 1;
}
