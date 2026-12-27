// result_body utility (mirrors utility/result_body.rs).

#include "sdk.h"

#include <stdlib.h>

#define ERROR_BODY_MAX 65536

static void error_preview(Response* response) {
  char* text = (char*)malloc(ERROR_BODY_MAX + 1);
  size_t len = 0;
  PNError* err = NULL;
  while (len < ERROR_BODY_MAX) {
    size_t got = response_body_read(response, (uint8_t*)text + len, ERROR_BODY_MAX - len, &err);
    if (NULL != err || 0 == got) break;
    len += got;
  }
  response_body_cancel(response);
  text[len] = '\0';
  response->body = voxgig_new_string_n(text, len);
  voxgig_value* parsed = json_parse(text);
  if (!v_is_noval(parsed)) response->json = json_thunk(parsed);
  free(text);
}

SdkResult* result_body_util(Context* ctx) {
  Response* response = ctx->response;
  SdkResult* result = ctx->result;

  if (result && response) {
    if (binary_raw_response(ctx->point) && NULL != codec_table.raw && NULL == result->err &&
        NULL == response->err && result->status < 400) {
      result->err = codec_table.raw(ctx);
      return result;
    }
    // An error answer to a file point is read to a bound for its preview;
    // the rest is let go.
    if (binary_raw_response(ctx->point) && 400 <= result->status &&
        voxgig_is_func(response->stream)) {
      error_preview(response);
    }
    voxgig_value* json = response->json;
    voxgig_value* body = response->body;
    if (voxgig_is_func(json) && !v_is_noval(body) && !v_is_null(body)) {
      result->body = call_json(json);
    } else if (NULL != result->err) {
      response_body_cancel(response);
    }
    if (voxgig_is_string(body)) {
      result->text = v_share(body);
    }
    if (response->unreadable) {
      voxgig_value* sent = ctx->spec ? ctx->spec->headers : NULL;
      result->err = unreadable_body(ctx, result->status, result->headers, body, sent, result->err);
    }
  }
  return result;
}
