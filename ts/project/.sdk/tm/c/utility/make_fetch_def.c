// make_fetch_def utility (mirrors utility/make_fetch_def.rs).

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// A plan's body as the transport contract's function: each call answers
// the next chunk, Noval at the end, or {error} when a source failed.
static voxgig_value* plan_next(void* ud, voxgig_value* arg) {
  (void)arg;
  BodyPlan* plan = (BodyPlan*)ud;
  uint8_t buf[65536];
  PNError* failed = NULL;
  size_t n = body_plan_read(plan, buf, sizeof(buf), &failed);
  if (NULL != failed) return cmap(1, "error", v_str(failed->msg));
  return 0 == n ? voxgig_new_undef() : voxgig_new_string_n((const char*)buf, n);
}

static voxgig_value* plan_reopen(void* ud, voxgig_value* arg) {
  (void)arg;
  BodyPlan* plan = (BodyPlan*)ud;
  body_plan_open(plan, plan->ctx);
  return vfn(plan_next, plan);
}

// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
static void plan_body(Context* ctx, BodyPlan* plan, voxgig_value* fetchdef) {
  body_plan_open(plan, ctx);
  voxgig_value* headers = voxgig_new_map();
  voxgig_value* given = getp(fetchdef, "headers");
  if (voxgig_is_map(given)) {
    voxgig_map* hm = voxgig_as_map(given);
    for (size_t i = 0; i < hm->len; i++) {
      if (0 != ascii_casecmp(hm->entries[i].key, "content-length")) {
        setp(headers, hm->entries[i].key, voxgig_retain(hm->entries[i].value));
      }
    }
  }
  int64_t size = body_plan_size(plan);
  if (0 <= size) {
    char text[32];
    snprintf(text, sizeof(text), "%lld", (long long)size);
    setp(headers, "content-length", v_str(text));
  }
  setp(fetchdef, "headers", headers);
  setp(fetchdef, "body", vfn(plan_next, plan));
  if (body_plan_replayable(plan)) setp(fetchdef, "reopen", vfn(plan_reopen, plan));
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
static void drop_unused_type(Context* ctx, Spec* spec) {
  bool bare = NULL == spec->plan && (v_is_noval(spec->body) || v_is_null(spec->body)) &&
    0 != strcmp("GET", spec->method) && 0 != strcmp("HEAD", spec->method);
  if (!bare) return;
  voxgig_strvec own = own_names(ctx);
  if (!names_hold(&own, "header", "content-type")) drop_header(spec->headers, "content-type");
  voxgig_strvec_free(&own);
}

voxgig_value* make_fetch_def_util(Context* ctx, PNError** err) {
  *err = NULL;
  Spec* spec = ctx->spec;
  if (!spec) {
    *err = context_make_error(ctx, "fetchdef_no_spec", "Expected context spec property to be defined.");
    return NULL;
  }

  if (!ctx->result) {
    ctx->result = result_new(voxgig_new_map());
  }

  spec_set_step(spec, "prepare");

  *err = circular_arg_refusal(ctx);
  if (NULL == *err) *err = circular_body_refusal(ctx, spec->body);
  if (*err) return NULL;

  char* url = v_text(make_url_util(ctx, err));
  if (*err) return NULL;

  spec_set_url(spec, url);
  drop_unused_type(ctx, spec);

  voxgig_value* fetchdef = voxgig_new_map();
  setp(fetchdef, "url", v_str(url));
  setp(fetchdef, "method", v_str(spec->method));
  setp(fetchdef, "headers", v_share(spec->headers));
  if (ctx->ctrl && voxgig_is_func(ctx->ctrl->signal)) {
    setp(fetchdef, "signal", v_share(ctx->ctrl->signal));
  }

  if (NULL != ctx->transfer) setp(fetchdef, "transfer", binary_transfer_value(ctx->transfer));

  // The core read asks for the bytes as stored; the feature's transfer asks
  // for itself.
  TransferView view;
  if (transfer_view(ctx, NULL, &view) && NULL == view.record && 0 == strcmp(view.direction, "read")) {
    voxgig_value* headers = voxgig_new_map();
    voxgig_value* given = getp(fetchdef, "headers");
    if (voxgig_is_map(given)) {
      voxgig_map* hm = voxgig_as_map(given);
      for (size_t i = 0; i < hm->len; i++) {
        if (0 != ascii_casecmp(hm->entries[i].key, "accept-encoding")) {
          setp(headers, hm->entries[i].key, voxgig_retain(hm->entries[i].value));
        }
      }
    }
    setp(headers, "accept-encoding", v_str("identity"));
    setp(fetchdef, "headers", headers);
  }
  // A governed request's redirects are the SDK's to decide, whatever fetch
  // sends it.
  if (transfer_governed(ctx)) setp(fetchdef, "redirect", v_str("manual"));

  if (NULL != spec->plan) {
    if (body_plan_spent(spec->plan)) {
      *err = context_make_error(ctx, "binary_source_spent", "A stream source is read once, and "
        "this one has been: build a new one to send it again.");
      return NULL;
    }
    plan_body(ctx, spec->plan, fetchdef);
    return fetchdef;
  }

  // A text goes as given unless the point declares a JSON body, and a stream
  // always does. Any other value is JSON, a number's own text.
  voxgig_value* body = spec->body;
  if (!v_is_noval(body)) {
    bool encode = voxgig_is_node(body) || voxgig_is_number(body) || voxgig_is_bool(body) ||
      (voxgig_is_string(body) && media_is_json_request(ctx->point));
    if (encode) {
      voxgig_value* flags = cmap(1, "indent", v_int(0));
      char* js = voxgig_jsonify(body, flags);
      setp(fetchdef, "body", v_str(js ? js : ""));
      free(js);
    } else {
      setp(fetchdef, "body", v_share(body));
    }
  }

  return fetchdef;
}
