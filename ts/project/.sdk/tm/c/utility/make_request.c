// make_request utility (mirrors utility/make_request.rs).

#include "scope.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static voxgig_value* read_within(Context* ctx, voxgig_value* stream, size_t max, PNError** err) {
  char* data = NULL;
  size_t len = 0;
  size_t n = 1;
  bool failed = false;
  while (0 < n && !failed && len <= max) {
    v_scope* step = scope_step();
    voxgig_value* chunk = call_vfn(stream, voxgig_new_undef());
    failed = voxgig_is_map(chunk);
    n = voxgig_is_string(chunk) ? voxgig_string_len(chunk) : 0;
    if (0 < n && len + n <= max) {
      data = (char*)realloc(data, len + n + 1);
      memcpy(data + len, voxgig_as_string(chunk), n);
    }
    len += n;
    scope_close(step);
  }
  if (failed) {
    free(data);
    *err = context_make_error(ctx, "binary_source_refused", "The stream given as the body failed.");
    return NULL;
  }
  if (max < len) {
    free(data);
    call_vfn(stream, v_str("cancel"));
    char msg[480];
    snprintf(msg, sizeof(msg), "A stream given as the body is read into memory before it is "
      "sent, and this one is longer than %s (%zu bytes): send it as "
      "binary_stream(client, ...), which the binary feature streams.",
      option_path("limit.buffer"), max);
    *err = context_make_error(ctx, "binary_too_large", msg);
    return NULL;
  }
  voxgig_value* out = voxgig_new_string_n(NULL == data ? "" : data, len);
  free(data);
  return out;
}

Response* make_request_util(Context* ctx, PNError** err) {
  *err = NULL;

  if (ctx->out_request) {
    return ctx->out_request;
  }

  Response* response = response_new(voxgig_new_map());
  SdkResult* result = result_new(voxgig_new_map());
  ctx->result = result;

  Spec* spec = ctx->spec;
  if (!spec) {
    *err = context_make_error(ctx, "request_no_spec", "Expected context spec property to be defined.");
    return NULL;
  }

  PNError* fderr = NULL;
  voxgig_value* fetchdef = make_fetch_def_util(ctx, &fderr);
  if (fderr) {
    response->err = fderr;
    ctx->response = response;
    spec_set_step(spec, "postrequest");
    return response;  // note: not an *err — pipeline continues
  }

  // A caller's bare stream can be read once; read it now, within limit.buffer,
  // so that a retry sends the same bytes. A source's stream is never buffered.
  voxgig_value* bare = getp(fetchdef, "body");
  if (NULL == spec->plan && voxgig_is_func(bare)) {
    PNError* berr = NULL;
    voxgig_value* bytes = read_within(ctx, bare, binary_max_buffer(ctx), &berr);
    if (NULL != berr) {
      response->err = berr;
      ctx->response = response;
      spec_set_step(spec, "postrequest");
      return response;
    }
    setp(fetchdef, "body", bytes);
  }

  Control* c = ctx->ctrl;
  // A copy without the transfer record or reopen: what the explain record
  // holds is the caller's to print.
  if (control_has_explain(c)) {
    voxgig_value* shown = voxgig_new_map();
    voxgig_map* fm = voxgig_as_map(fetchdef);
    for (size_t i = 0; i < fm->len; i++) {
      if (0 != strcmp(fm->entries[i].key, "transfer") && 0 != strcmp(fm->entries[i].key, "reopen")) {
        setp(shown, fm->entries[i].key, voxgig_retain(fm->entries[i].value));
      }
    }
    setp(c->explain, "fetchdef", shown);
  }

  // What the transport is handed, for the hooks after this step.
  ctx_out_extra_set(ctx, "fetchdef", v_share(fetchdef));

  spec_set_step(spec, "prerequest");

  const char* url = get_str(fetchdef, "url");
  url = url ? url : "";
  PNError* ferr = NULL;
  voxgig_value* fetched = NULL;
  if (control_cancelled(c)) {
    ferr = context_make_error(ctx, "request_aborted", "request aborted");
  } else {
    if (NULL != spec->plan) ferr = body_plan_check_empty(spec->plan);
    if (NULL == ferr) fetched = utility_fetch(ctx->utility, ctx, url, fetchdef, &ferr);
  }
  if (NULL != spec->plan) body_plan_release(spec->plan);

  // A request that failed once its signal cancelled failed because of it,
  // whatever the transport returned for it.
  if (ferr && control_cancelled(c) && 0 != strcmp(ferr->code, "request_aborted")) {
    ferr = context_make_error(ctx, "request_aborted", "request aborted");
  }

  Response* out_response;
  if (ferr) {
    answer_body_cancel(fetched);
    response->err = ferr;
    out_response = response;
  } else if (voxgig_is_map(fetched)) {
    transfer_register_location(ctx, url, getp(fetched, "headers"));
    out_response = response_new(fetched);
  } else if (v_is_noval(fetched) || v_is_null(fetched)) {
    Response* r = response_new(voxgig_new_map());
    r->err = context_make_error(ctx, "request_no_response", "response: undefined");
    out_response = r;
  } else {
    response->err = context_make_error(ctx, "request_invalid_response", "response: invalid type");
    out_response = response;
  }

  // A source that failed while the transport read it says why; the
  // transport's own report names only itself.
  if (NULL != spec->plan && NULL != spec->plan->failure && !binary_aborted(ctx)) {
    out_response->err = spec->plan->failure;
  }

  spec_set_step(spec, "postrequest");
  ctx->response = out_response;

  return out_response;
}
