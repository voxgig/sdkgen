// ProjectNameSDK client (generated — mirrors the rust Main fragment).

#include "scope.h"
#include "api.h"
#include "ascii.h"

#include <stdio.h>   // snprintf
#include <stdlib.h>
#include <string.h>

static bool sdk_build(ProjectNameSDK* sdk, voxgig_value* options, PNError** err) {
  sdk->utility = utility_new();

  /* The process-wide config (sdkgen rung L2): read-only on the request path,
   * so every client shares one rather than rebuilding it. */
  voxgig_value* config = shared_config();

  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.client = sdk;
  cs.utility = sdk->utility;
  cs.config = config;
  // A copy, so another thread may build a client of the same options.
  cs.options = options ? voxgig_clone(options) : voxgig_new_undef();
  cs.shared = voxgig_new_map();
  Context* rootctx = make_context_util(cs, NULL);

  voxgig_value* opts = make_options_util(rootctx, err);
  if (NULL == opts) return false;
  sdk->_options = opts;

  voxgig_value* testactive = feature_option(rootctx, "test", "active");
  if (voxgig_is_bool(testactive) && voxgig_as_bool(testactive)) {
    free(sdk->mode);
    sdk->mode = strdup("test");
  }

  // A copy, so a write into the context's leaves the client's own as built.
  rootctx->options = voxgig_clone(opts);
  sdk->rootctx = rootctx;

  // Add features in the resolved order (make_options puts an explicit list
  // order first, else defaults to test-first). Ordering matters: the `test`
  // feature installs the base mock transport and the features whose model
  // declares `transport: 'wrap'` wrap whatever is current, so `test`
  // must be added before them to sit at the base of the transport chain.
  voxgig_value* feature_order = option_value(rootctx, DERIVED.featureorder);
  if (v_is_list(feature_order)) {
    voxgig_list* order = voxgig_as_list(feature_order);
    for (size_t i = 0; i < order->len; i++) {
      voxgig_value* fname_v = order->items[i];
      if (!v_is_str(fname_v)) continue;
      const char* fname = voxgig_as_string(fname_v);
      voxgig_value* active = feature_option(rootctx, fname, "active");
      if (voxgig_is_bool(active) && voxgig_as_bool(active)) {
        feature_add_util(rootctx, make_feature(fname));
      }
    }
  }

  // Base features init first, then the check of a bare request wraps their
  // transport, then signers, wherever they sit in the order, then the rest.
  size_t n = sdk->features_len;
  Feature** ordered = (Feature**)malloc(sizeof(Feature*) * (n + 1));
  size_t at = 0;
  size_t rest = 0;
  for (size_t i = 0; i < n; i++) {
    const char* role = get_str(getpath2(rootctx->config, "feature",
      sdk->features[i]->vt->name(sdk->features[i])), "transport");
    if (NULL != role && 0 == strcmp("sign", role)) continue;
    ordered[rest++] = sdk->features[i];
    if (NULL != role && 0 == strcmp("base", role)) at = rest;
  }
  size_t signers = n - rest;
  memmove(ordered + at + signers, ordered + at, sizeof(Feature*) * (rest - at));
  for (size_t i = 0, s = at; i < n; i++) {
    const char* role = get_str(getpath2(rootctx->config, "feature",
      sdk->features[i]->vt->name(sdk->features[i])), "transport");
    if (NULL != role && 0 == strcmp("sign", role)) ordered[s++] = sdk->features[i];
  }
  for (size_t i = 0; i < at; i++) feature_init_util(rootctx, ordered[i]);
  sdk->utility->fetcher = bare_guard(sdk->utility->fetcher);
  for (size_t i = at; i < n; i++) feature_init_util(rootctx, ordered[i]);
  free(ordered);

  feature_hook_util(rootctx, "PostConstruct");

  return true;
}

ProjectNameSDK* projectname_sdk_new(voxgig_value* options, PNError** err) {
  ProjectNameSDK* sdk = (ProjectNameSDK*)calloc(1, sizeof(ProjectNameSDK));
  sdk->mode = strdup("live");
  sdk->holders = 1;

  v_scope* scope = scope_open();
  PNError* refused = NULL;
  bool built = sdk_build(sdk, options, &refused);
  if (!built) pn_error_keep(refused);
  sdk->memory = scope_rest(scope);

  if (err) *err = built ? NULL : pn_error_note(refused);
  else if (!built) pn_error_free(refused);
  if (built) return sdk;
  projectname_sdk_free(sdk);
  return NULL;
}

// The last that holds the client frees it, so its entities may go after it.
void projectname_sdk_free(ProjectNameSDK* sdk) {
  if (NULL == sdk || 0 < --sdk->holders) return;
  scope_end(sdk->memory);
  free(sdk->features);
  free(sdk->mode);
  free(sdk);
  scope_sweep();
}

static voxgig_value* raw_prepare(ProjectNameSDK* sdk, voxgig_value* fetchargs, PNError** err) {
  fetchargs = direct_args(sdk_get_root_ctx(sdk), fetchargs, err);
  if (*err) return NULL;

  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "prepare";
  cs.ctrl = direct_ctrl(fetchargs);
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  ctx_out_extra_set(ctx, "direct", v_share(fetchargs));

  const char* path = get_str(fetchargs, "path");
  path = path ? path : "";
  const char* given = get_str(fetchargs, "method");
  if (!given || given[0] == '\0') given = "GET";
  size_t mlen = strlen(given);
  char* method = v_text((char*)malloc(mlen + 1));
  for (size_t i = 0; i <= mlen; i++) method[i] = (char)ascii_upper((unsigned char)given[i]);

  if (!allows(option_value(ctx, DERIVED.allowmethod), method)) {
    char* allow_method = allow_text(option_value(ctx, option_entry("allow.method")));
    char buf[512];
    snprintf(buf, sizeof(buf),
      "Method \"%s\" not allowed by SDK option %s value: \"%s\"", method,
      option_path("allow.method"), allow_method);
    free(allow_method);
    *err = context_make_error(ctx, "spec_method_allow", buf);
    return NULL;
  }

  voxgig_value* params = direct_params(ctx, path, to_map(getp(fetchargs, "params")));
  voxgig_value* query = map_copied(getp(fetchargs, "query"));

  voxgig_value* headers = prepare_headers_util(ctx);

  voxgig_value* specmap = cmap(10,
    "base", option_value(ctx, option_entry("base")),
    "prefix", option_value(ctx, option_entry("path.prefix")),
    "suffix", option_value(ctx, option_entry("path.suffix")),
    "path", v_str(path),
    "method", v_str(method),
    "params", params,
    "query", query,
    "headers", headers,
    "body", getp(fetchargs, "body"),
    "step", v_str("start"));
  Spec* spec = spec_new(specmap);
  ctx->spec = spec;

  // A raw request has no point to declare its response type, so it asks for
  // the JSON it reads: an API that negotiates on Accept otherwise answers in
  // its own default format. A caller's own accept wins.
  int has_accept = 0;
  if (voxgig_is_map(spec->headers)) {
    voxgig_map* hm = voxgig_as_map(spec->headers);
    for (size_t i = 0; i < hm->len && !has_accept; i++) {
      const char* k = hm->entries[i].key;
      const char* a = "accept";
      while (*k && *a && ascii_lower((unsigned char)*k) == *a) { k++; a++; }
      has_accept = '\0' == *k && '\0' == *a;
    }
    if (!has_accept) setp(spec->headers, "accept", v_str("application/json"));
  }

  prepare_auth_util(ctx, err);
  if (*err) return NULL;

  return make_fetch_def_util(ctx, err);
}

voxgig_value* sdk_prepare(ProjectNameSDK* sdk, voxgig_value* fetchargs, PNError** err) {
  v_scope* scope = scope_open();
  PNError* failed = NULL;
  voxgig_value* out = raw_prepare(sdk, fetchargs, &failed);
  out = scope_out(scope, out, &failed);
  *err = failed;
  return out;
}

static voxgig_value* err_map(const char* msg) {
  return cmap(2, "ok", v_bool(false), "err", v_str(msg));
}

// Is this raw-access op permitted by the SDK's allow.op option?
static bool sdk_op_allowed(ProjectNameSDK* sdk, const char* op) {
  return allows(option_value(sdk->rootctx, DERIVED.allowop), op);
}

static voxgig_value* sdk_op_denied(ProjectNameSDK* sdk, const char* op) {
  char* allow = allow_text(option_value(sdk->rootctx, option_entry("allow.op")));
  char msg[512];
  snprintf(msg, sizeof(msg),
    "ProjectNameSDK: %s: operation not allowed by"
    " SDK option %s value: \"%s\"", op, option_path("allow.op"), allow);
  free(allow);
  return err_map(msg);
}

// Ungated request path shared by sdk_direct and sdk_graphql, each of which
// checks its own allow.op token first. Static, rather than a flag on
// fetchargs: a caller-supplied marker would let anyone opt straight back out
// of the gate by passing it.
static voxgig_value* raw_request(ProjectNameSDK* sdk, voxgig_value* fetchargs) {
  Utility* utility = sdk->utility;

  PNError* perr = NULL;
  voxgig_value* fetchdef = raw_prepare(sdk, fetchargs, &perr);
  if (perr) {
    return err_map(perr->msg);
  }
  fetchargs = direct_args(sdk_get_root_ctx(sdk), fetchargs, &perr);

  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "direct";
  cs.ctrl = direct_ctrl(fetchargs);
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  ctx_out_extra_set(ctx, "direct", v_share(fetchargs));

  const char* url = get_str(fetchdef, "url");
  url = url ? url : "";
  PNError* ferr = NULL;
  voxgig_value* fetched = utility_fetch(utility, ctx, url, fetchdef, &ferr);
  if (ferr) {
    answer_body_cancel(fetched);
    return err_map(v_text(clean_str(ctx, ferr->msg)));
  }

  if (v_is_noval(fetched) || v_is_null(fetched)) {
    return err_map("response: undefined");
  }

  if (voxgig_is_map(fetched)) {
    int64_t status = to_int(getp(fetched, "status"));
    voxgig_value* headers = getp(fetched, "headers");

    voxgig_value* cl = getp(headers, "content-length");
    char clbuf[32];
    clbuf[0] = '\0';
    if (voxgig_is_string(cl)) {
      snprintf(clbuf, sizeof(clbuf), "%s", voxgig_as_string(cl));
    } else if (voxgig_is_number(cl)) {
      snprintf(clbuf, sizeof(clbuf), "%lld", (long long)to_int(cl));
    }
    bool no_body = (status == 204 || status == 304 || strcmp(clbuf, "0") == 0);

    voxgig_value* jf = getp(fetched, "json");
    voxgig_value* json_data;
    if (no_body || !voxgig_is_func(jf) || !response_has_body(fetched)) {
      json_data = voxgig_new_undef();
      answer_body_cancel(fetched);
    } else {
      json_data = call_json(jf);
    }

    bool events = media_is_event_stream(status, headers);
    PNError* body_err = NULL;
    bool unreadable = false;
    if (!no_body && !events && get_bool(fetched, "unreadable", &unreadable) && unreadable) {
      PNError* failed = NULL;
      if (status < 200 || status >= 300) {
        const char* st = get_str(fetched, "statusText");
        char msg[160];
        snprintf(msg, sizeof(msg), "request: %lld: %s", (long long)status, st ? st : "");
        failed = context_make_error(ctx, "request_status", msg);
      }
      body_err = unreadable_body(ctx, status, headers, getp(fetched, "body"),
        getp(fetchdef, "headers"), failed);
    }

    voxgig_value* body = getp(fetched, "body");
    if (events && voxgig_is_string(body) && (v_is_noval(json_data) || v_is_null(json_data))) {
      json_data = v_share(body);
    }

    voxgig_value* out = cmap(4,
      "ok", v_bool(NULL == body_err && status >= 200 && status < 300),
      "status", v_num((double)status),
      "headers", v_share(headers),
      "data", json_data);
    // Bytes are not text: decoding them would invent characters.
    if ((no_body || voxgig_is_string(body)) &&
        !response_is_binary(NULL, response_header(headers, "content-type"))) {
      setp(out, "text", no_body ? v_str("") : v_share(body));
    }
    if (body_err) {
      setp(out, "err", v_str(v_text(clean_str(ctx, body_err->msg))));
    }
    return out;
  }

  return err_map("invalid response type");
}

// Raw endpoint access is operator-controllable, like every entity op.
// Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
// either one reaches the same endpoint.
voxgig_value* sdk_direct(ProjectNameSDK* sdk, voxgig_value* fetchargs, PNError** err) {
  *err = NULL;
  v_scope* scope = scope_open();
  voxgig_value* res = sdk_op_allowed(sdk, "direct") ? raw_request(sdk, fetchargs)
                                                    : sdk_op_denied(sdk, "direct");
  return scope_out(scope, res, NULL);
}

static voxgig_value* raw_graphql(ProjectNameSDK* sdk, const char* query,
                                 voxgig_value* variables, voxgig_value* ctrl) {
  voxgig_value* vars = voxgig_is_map(variables) ? v_share(variables) : voxgig_new_map();
  voxgig_value* ctl = voxgig_is_map(ctrl) ? v_share(ctrl) : voxgig_new_map();

  voxgig_value* fetchargs = cmap(4,
    "method", v_str("POST"),
    "headers", cmap(1, "content-type", v_str(GRAPHQL_CONTENT_TYPE)),
    "body", cmap(2, "query", v_str(query ? query : ""), "variables", vars),
    "ctrl", ctl);

  voxgig_value* res = raw_request(sdk, fetchargs);
  if (!voxgig_is_map(res)) return res;

  // Errors are read BEFORE any status check: a GraphQL parse or validation
  // failure comes back as HTTP 400 carrying the standard { errors: [...] }
  // body, and the raw path represents a non-2xx as ok:false with no err — so
  // returning early on status would discard the server's own diagnostics,
  // which are the only useful part of that response.
  voxgig_value* errors = getp(getp(res, "data"), "errors");

  if (voxgig_is_list(errors) && 0 < voxgig_as_list(errors)->len) {
    voxgig_value* first = voxgig_as_list(errors)->items[0];
    const char* m = get_str(first, "message");
    if (!m || '\0' == m[0]) m = "graphql error";
    char msg[512];
    snprintf(msg, sizeof(msg), "ProjectNameSDK: graphql: %s", m);
    setp(res, "ok", v_bool(false));
    setp(res, "err", v_str(msg));
    setp(res, "graphql", v_share(errors));
  }

  return res;
}

// Raw GraphQL access: the pressure valve that makes the generated surface's
// deliberate omissions (per-call selection sets, typed filter builders,
// batching, subscriptions) livable — the whole schema stays reachable.
//
// Thin wrapper over the same prepare/fetch path sdk_direct uses, with the one
// thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200 as
// a top-level `errors` array, so status alone would report a failed query as
// ok.
//
// NOTE: like sdk_direct, this bypasses the feature pipeline: no feature
// hook runs on this path.
voxgig_value* sdk_graphql(ProjectNameSDK* sdk, const char* query,
                          voxgig_value* variables, voxgig_value* ctrl,
                          PNError** err) {
  *err = NULL;
  v_scope* scope = scope_open();
  voxgig_value* res = sdk_op_allowed(sdk, "graphql") ? raw_graphql(sdk, query, variables, ctrl)
                                                     : sdk_op_denied(sdk, "graphql");
  return scope_out(scope, res, NULL);
}

// <[SLOT]>

ProjectNameSDK* test_sdk(voxgig_value* testopts, voxgig_value* sdkopts) {
  v_scope* scope = scope_open();
  sdkopts = voxgig_is_map(sdkopts) ? voxgig_clone(sdkopts) : voxgig_new_map();
  testopts = voxgig_is_map(testopts) ? voxgig_clone(testopts) : voxgig_new_map();
  setp(testopts, "active", v_bool(true));

  // Each test option at the path the model gives it.
  size_t tlen = strlen(option_path("feature")) + sizeof(".test");
  char* tpath = (char*)malloc(tlen);
  snprintf(tpath, tlen, "%s.test", option_path("feature"));
  option_place(sdkopts, tpath, voxgig_new_map());
  free(tpath);
  voxgig_map* tm = voxgig_as_map(testopts);
  for (size_t i = 0; i < tm->len; i++) {
    char* path = feature_path("test", tm->entries[i].key);
    option_place(sdkopts, path, tm->entries[i].value);
    free(path);
  }

  // Test mode fills every server variable, so construction cannot refuse.
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(sdkopts, &err);
  if (NULL == sdk) {
    fprintf(stderr, "%s\n", NULL != err ? err->msg : "test_sdk: construction refused");
    abort();
  }
  free(sdk->mode);
  sdk->mode = strdup("test");
  scope_close(scope);
  return sdk;
}
