// make_result utility (mirrors utility/make_result.rs).

#include "scope.h"

#include <string.h>

SdkResult* make_result_util(Context* ctx, PNError** err) {
  *err = NULL;

  if (ctx->out_result) {
    return ctx->out_result;
  }

  Operation* op = ctx->op;
  Spec* spec = ctx->spec;
  if (!spec) {
    *err = context_make_error(ctx, "result_no_spec", "Expected context spec property to be defined.");
    return NULL;
  }
  SdkResult* result = ctx->result;
  if (!result) {
    *err = context_make_error(ctx, "result_no_result", "Expected context result property to be defined.");
    return NULL;
  }

  spec_set_step(spec, "result");

  transform_response_util(ctx);

  // A value has no slot for an entity, so the operation makes one of each
  // record that a list holds.
  if (strcmp(op->name, "list") == 0 && !voxgig_is_list(result->resdata)) {
    result->resdata = voxgig_new_list();
  }

  Control* c = ctx->ctrl;
  if (control_has_explain(c)) {
    setp(c->explain, "result", result_to_value(result));
  }

  return result;
}
