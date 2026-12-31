// make_spec utility (mirrors utility/make_spec.rs).

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// An operation that declares servers goes to the first, unless the caller gave
// a base; any other goes to the client's base.
static voxgig_value* spec_base(Context* ctx, PNError** err) {
  voxgig_value* servers = getp(ctx->point, "servers");
  voxgig_list* sl = voxgig_is_list(servers) ? voxgig_as_list(servers) : NULL;
  voxgig_value* first = NULL == sl || 0 == sl->len ? NULL : sl->items[0];
  voxgig_value* given = getp(option_value(ctx, DERIVED.server), "base");
  if (v_is_noval(first) || v_is_null(first) || !voxgig_is_bool(given) || voxgig_as_bool(given)) {
    return option_value(ctx, option_entry("base"));
  }
  voxgig_value* filled = server_url(ctx, first);
  voxgig_list* missing = voxgig_as_list(getp(filled, "missing"));
  if (0 == missing->len) return getp(filled, "url");
  const char* declared = get_str(first, "template");
  if (NULL == declared || '\0' == declared[0]) declared = get_str(first, "url");
  const char* fmt = "The server variable '%s' is required: operation \"%s\" is sent to %s, which has"
    " no default for it. Pass it in the SDK option %s.";
  const char* name = voxgig_as_string(missing->items[0]);
  const char* opname = NULL == ctx->op ? "" : ctx->op->name;
  const char* path = option_path("server.variable");
  size_t len = strlen(fmt) + strlen(name) + strlen(opname) + strlen(declared) + strlen(path) + 1;
  char* msg = (char*)malloc(len);
  snprintf(msg, len, fmt, name, opname, declared, path);
  *err = context_make_error(ctx, "server_var_required", msg);
  free(msg);
  return NULL;
}

Spec* make_spec_util(Context* ctx, PNError** err) {
  *err = NULL;

  /* A PreSpec feature hook (e.g. validate) may short-circuit by storing an
   * error; surface it before the request is built, the same way make_point
   * surfaces out_point_err. */
  if (ctx->out_spec_err) {
    *err = ctx->out_spec_err;
    return NULL;
  }

  if (ctx->out_spec) {
    ctx->spec = ctx->out_spec;
    return ctx->out_spec;
  }

  voxgig_value* point = ctx->point;

  voxgig_value* base = spec_base(ctx, err);
  if (*err) return NULL;

  voxgig_value* specmap = voxgig_new_map();
  setp(specmap, "base", base);
  setp(specmap, "prefix", option_value(ctx, option_entry("path.prefix")));
  setp(specmap, "suffix", option_value(ctx, option_entry("path.suffix")));
  setp(specmap, "parts", getp(point, "parts"));
  setp(specmap, "step", v_str("start"));

  Spec* spec = spec_new(specmap);
  ctx->spec = spec;

  const char* method = prepare_method_util(ctx);
  spec_set_method(spec, method);

  if (!allows(option_value(ctx, DERIVED.allowmethod), method)) {
    char* allow_method = allow_text(option_value(ctx, option_entry("allow.method")));
    char buf[512];
    snprintf(buf, sizeof(buf),
             "Method \"%s\" not allowed by SDK option %s value: \"%s\"",
             method, option_path("allow.method"), allow_method);
    free(allow_method);
    *err = context_make_error(ctx, "spec_method_allow", buf);
    return NULL;
  }

  spec->params = prepare_params_util(ctx);
  spec->query = prepare_query_util(ctx);
  *err = circular_arg_refusal(ctx);
  if (*err) return NULL;
  spec->headers = prepare_headers_util(ctx);

  // A call's accept names one declared response type, and wins over the client's.
  if (ctx->ctrl && ctx->ctrl->accept) {
    const char* accept = media_chosen(ctx->point, ctx->ctrl->accept);
    if (NULL == accept) {
      voxgig_value* declared = media_declared(ctx->point);
      voxgig_list* dl = voxgig_as_list(declared);
      char names[512] = "";
      for (size_t i = 0; i < dl->len; i++) {
        if (0 < i) strncat(names, ", ", sizeof(names) - strlen(names) - 1);
        strncat(names, voxgig_as_string(dl->items[i]), sizeof(names) - strlen(names) - 1);
      }
      char buf[768];
      snprintf(buf, sizeof(buf),
               "Accept \"%s\" is not a response type operation \"%s\" declares (declared: %s).",
               ctx->ctrl->accept, ctx->op ? ctx->op->name : "", '\0' == names[0] ? "none" : names);
      *err = context_make_error(ctx, "spec_accept_undeclared", buf);
      return NULL;
    }
    voxgig_strvec keys = voxgig_keysof(spec->headers);
    for (size_t i = 0; i < keys.len; i++) {
      if (0 == ascii_casecmp(keys.data[i], "accept")) {
        voxgig_delprop(spec->headers, voxgig_new_string(keys.data[i]));
      }
    }
    voxgig_strvec_free(&keys);
    setp(spec->headers, "accept", voxgig_new_string(accept));
  }

  voxgig_value* pkind = getp(ctx->point, "kind");
  bool is_graphql = voxgig_is_string(pkind) &&
                    strcmp(voxgig_as_string(pkind), "graphql") == 0;

  if (is_graphql) {
    // GraphQL addresses one endpoint: no path parts, no query string, and
    // the body carries the operation. prepare_body is skipped deliberately
    // — it builds only a REST body, whereas every GraphQL op
    // posts one, including load/list/remove.
    spec->body = graphql_body_util(ctx);
    spec_set_path(spec, "");
    // prepare_query already copied the op's match arguments into the query
    // string. Those same values are bound as operation variables, so
    // leaving them would send /graphql?id=i1.
    spec->query = voxgig_new_map();
    setp(spec->headers, "content-type",
         voxgig_new_string(GRAPHQL_CONTENT_TYPE));
  } else {
    spec->body = prepare_body_util(ctx, err);
    if (*err) return NULL;
    spec_set_path(spec, v_text(prepare_path_util(ctx)));
  }

  Control* c = ctx->ctrl;
  if (control_has_explain(c)) {
    setp(c->explain, "spec", spec_to_value(spec));
  }

  // Whatever prepare_auth sets in the query, under whichever name, is a
  // credential, and so is what the caller sends under a scheme's name.
  voxgig_value* query = v_clone(spec->query);

  Spec* spec2 = prepare_auth_util(ctx, err);
  if (*err) return NULL;

  spec2->authquery = voxgig_new_list();
  voxgig_strvec names = credential_names(ctx, SIZE_MAX);
  if (voxgig_is_map(spec2->query)) {
    voxgig_map* qm = voxgig_as_map(spec2->query);
    for (size_t i = 0; i < qm->len; i++) {
      voxgig_value* was = getp(query, qm->entries[i].key);
      if (v_is_noval(was) || !v_eq(was, qm->entries[i].value) ||
          names_hold(&names, "query", qm->entries[i].key)) {
        voxgig_list_push(voxgig_as_list(spec2->authquery),
          voxgig_new_string(qm->entries[i].key));
      }
    }
  }
  voxgig_strvec_free(&names);

  ctx->spec = spec2;
  return spec2;
}
