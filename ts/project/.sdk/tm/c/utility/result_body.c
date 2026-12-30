// result_body utility (mirrors utility/result_body.rs).

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
  voxgig_value* parsed = json_parse(json_text(text));
  if (!v_is_noval(parsed)) response->json = json_thunk(parsed);
  free(text);
}

PNError* result_too_large(Context* ctx, const char* code, size_t max, long long declared) {
  char msg[320];
  const char* path = option_path("limit.buffer");
  if (declared < 0) {
    snprintf(msg, sizeof(msg), "response: body is longer than %s (%llu bytes)", path,
      (unsigned long long)max);
  } else {
    snprintf(msg, sizeof(msg), "response: body of %lld bytes exceeds %s (%llu bytes)",
      declared, path, (unsigned long long)max);
  }
  return context_make_error(ctx, code, msg);
}

// The declared content-length when it is all digits, else -1.
static long long declared_length(voxgig_value* headers) {
  const char* cl = response_header(headers, "content-length");
  while (ascii_space((unsigned char)*cl)) cl++;
  size_t n = strlen(cl);
  while (0 < n && ascii_space((unsigned char)cl[n - 1])) n--;
  if (0 == n || 18 < n) return 0 == n ? -1 : (long long)1e18;
  long long v = 0;
  for (size_t i = 0; i < n; i++) {
    if (!ascii_digit((unsigned char)cl[i])) return -1;
    v = v * 10 + (cl[i] - '0');
  }
  return v;
}

// A body in chunks, as one string: each chunk's bytes, in order.
static voxgig_value* joined(voxgig_value* chunks) {
  voxgig_list* list = voxgig_as_list(chunks);
  size_t len = 0;
  for (size_t i = 0; i < list->len; i++) {
    if (voxgig_is_string(list->items[i])) len += voxgig_string_len(list->items[i]);
  }
  char* buf = malloc(len + 1);
  size_t at = 0;
  for (size_t i = 0; NULL != buf && i < list->len; i++) {
    if (!voxgig_is_string(list->items[i])) continue;
    size_t n = voxgig_string_len(list->items[i]);
    memcpy(buf + at, voxgig_as_string(list->items[i]), n);
    at += n;
  }
  voxgig_value* out = voxgig_new_string_n(NULL != buf ? buf : "", at);
  free(buf);
  return out;
}

voxgig_value* result_read_text(Context* ctx, PNError** err) {
  const char* code = "response_too_large";
  size_t max = binary_max_buffer(ctx);
  Response* response = ctx->response;
  long long declared = declared_length(response->headers);
  if (0 <= declared && (unsigned long long)max < (unsigned long long)declared) {
    *err = result_too_large(ctx, code, max, declared);
    return NULL;
  }
  voxgig_value* body = voxgig_is_list(response->body) ? joined(response->body) : response->body;
  size_t count = voxgig_is_string(body) ? voxgig_string_len(body) : 0;
  // A body stopped early by the transport is past the bound.
  if (response->overflow || max < count) {
    *err = result_too_large(ctx, code, max, -1);
    return NULL;
  }
  return voxgig_is_string(body) ? body : voxgig_new_string_n("", 0);
}

bool result_is_event_answer(Context* ctx, int64_t status, voxgig_value* headers) {
  return (NULL == ctx->op || 0 != strcmp(ctx->op->name, "list")) &&
    !binary_raw_response(ctx->point) && media_is_event_stream(status, headers);
}

bool result_is_event_record(Context* ctx) {
  SdkResult* result = ctx->result;
  return NULL != result && NULL != ctx->response && voxgig_is_string(getp(result->body, "$body")) &&
    result_is_event_answer(ctx, result->status, ctx->response->headers);
}

// An event stream's text as the record. JSON sent under this type is read as JSON.
static void read_events(Context* ctx) {
  Response* response = ctx->response;
  SdkResult* result = ctx->result;
  voxgig_value* given = voxgig_new_undef();
  if (voxgig_is_func(response->json) && !response->overflow) given = call_json(response->json);
  if (!v_is_noval(given) && !v_is_null(given)) {
    result->body = given;
    if (voxgig_is_string(response->body)) result->text = v_share(response->body);
    return;
  }
  voxgig_value* text = result_read_text(ctx, &result->err);
  if (NULL == text) return;
  result->body = cmap(1, "$body", v_share(text));
  result->text = v_share(text);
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
    if (NULL == result->err && !v_is_noval(body) && !v_is_null(body) &&
        result_is_event_answer(ctx, result->status, response->headers)) {
      read_events(ctx);
      return result;
    }
    if (voxgig_is_func(json) && ((!v_is_noval(body) && !v_is_null(body)) || response->json_only)) {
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
