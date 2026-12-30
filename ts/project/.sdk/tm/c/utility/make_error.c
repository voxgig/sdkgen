// make_error utility (mirrors utility/make_error.rs). On success (throw ==
// false) returns resdata and *out = NULL; otherwise *out = the SDK error and
// returns NULL.

#include "scope.h"

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static char* cleaned(Context* ctx, const char* s) {
  return NULL == s ? NULL : clean_str(ctx, s);
}

// The failed call's resume token, on the error that reaches the caller.
static BinaryResumeToken* cleaned_token(Context* ctx, const BinaryResumeToken* t) {
  if (NULL == t) return NULL;
  BinaryResumeToken* out = binary_resume_token_copy(t);
  char** fields[] = { &out->entity, &out->match, &out->slot, &out->part, &out->etag, &out->sha256 };
  for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); i++) {
    char* raw = *fields[i];
    *fields[i] = cleaned(ctx, raw);
    free(raw);
  }
  return out;
}

voxgig_value* make_error_util(Context* ctx, PNError* err, PNError** out) {
  Operation* op = ctx->op;
  const char* opname = op->name;
  if (opname == NULL || opname[0] == '\0' || strcmp(opname, "_") == 0) {
    opname = "unknown operation";
  }

  SdkResult* result = ctx->result;
  if (!result) {
    result = result_new(voxgig_new_map());
    ctx->result = result;
  }
  result->ok = false;

  PNError* use = err;
  if (!use) use = result->err;
  if (!use) use = context_make_error(ctx, "unknown", "unknown error");

  const char* errmsg = use->msg;
  char msgbuf[1024];
  snprintf(msgbuf, sizeof(msgbuf), "ProjectNameSDK: %s: %s", opname, errmsg);
  char* msg = v_text(clean_str(ctx, msgbuf));

  result->err = NULL;

  voxgig_value* spec_val = ctx->spec ? spec_to_value(ctx->spec) : voxgig_new_undef();

  clean_explain_util(ctx);

  Control* c = ctx->ctrl;
  if (control_has_explain(c)) {
    setp(c->explain, "err", cmap(1, "message", v_str(msg)));
  }

  // A hook's own error supplies the code as well as the message.
  PNError* sdk_err = pn_error_new(v_text(clean_str(ctx, use->code)), msg);
  sdk_err->result = v_keep(clean_util(ctx, result_to_value(result)));
  sdk_err->spec = v_keep(clean_util(ctx, spec_val));
  sdk_err->status = result->status;
  sdk_err->cause = pn_error_keep(use->cause);
  sdk_err->timeout = v_keep(use->timeout);
  sdk_err->resume = cleaned_token(ctx, use->resume);

  c->err = sdk_err;

  // Fire PreUnexpected so features hooked on it close/record error paths that
  // never reach PreDone (e.g. a PrePoint short-circuit). Fires after c->err is
  // set so hooks can read the error; features guard against double-recording
  // when PreDone already fired.
  feature_hook_util(ctx, "PreUnexpected");

  if (c->has_throw && c->throw_v == false) {
    if (out) *out = NULL;
    return v_share(result->resdata);
  }

  if (out) *out = sdk_err;
  return NULL;
}
