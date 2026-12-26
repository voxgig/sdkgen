// The bounded raw reader (mirrors utility/codec/RawCodec.ts).

#include "index.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static PNError* too_large(Context* ctx, const char* code, size_t max, long long declared) {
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

// The whole body, refused past the bound: by its declared length, then by
// its count. A body stopped early by the transport is past the bound.
static voxgig_value* read_bounded(Context* ctx, size_t max, const char* code, PNError** err) {
  Response* response = ctx->response;
  long long declared = declared_length(response->headers);
  if (0 <= declared && (unsigned long long)max < (unsigned long long)declared) {
    *err = too_large(ctx, code, max, declared);
    return NULL;
  }
  voxgig_value* body = voxgig_is_list(response->body) ? joined(response->body) : response->body;
  size_t count = voxgig_is_string(body) ? voxgig_string_len(body) : 0;
  if (response->overflow || max < count) {
    *err = too_large(ctx, code, max, -1);
    return NULL;
  }
  return voxgig_is_string(body) ? body : voxgig_new_string_n("", 0);
}

// The core read of a slot's bytes holds the rules the feature holds, by the
// same functions: only a 200 carries the file; uncoded, of a declared type;
// exactly its declared length, within limit.buffer; a read that fails is
// binary_truncated.
static voxgig_value* read_file(Context* ctx, size_t max, PNError** err) {
  Response* response = ctx->response;
  if (200 != response->status) {
    char msg[192];
    snprintf(msg, sizeof(msg), "request: %lld: %s", (long long)response->status,
      NULL == response->status_text ? "" : response->status_text);
    *err = context_make_error(ctx, "request_status", msg);
    (*err)->status = (int)response->status;
    response_body_cancel(response);
    return NULL;
  }
  char type[128];
  *err = transfer_answered_file(ctx, response->headers, true, type, sizeof(type));
  int64_t length = -1;
  TransferInt stated = TRANSFER_INT_ABSENT;
  if (NULL == *err) {
    stated = transfer_header_integer(response->headers, "content-length", &length);
    if (TRANSFER_INT_UNFIT == stated) {
      *err = context_make_error(ctx, "binary_too_large", "response: body declares a length that "
        "does not fit a safe integer");
    } else if (TRANSFER_INT_VALUE != stated) {
      length = -1;
    } else if ((int64_t)max < length) {
      *err = too_large(ctx, "binary_too_large", max, length);
    }
  }
  if (NULL != *err) {
    response_body_cancel(response);
    return NULL;
  }
  char* data = NULL;
  size_t count = 0;
  uint8_t buf[65536];
  for (;;) {
    PNError* failed = NULL;
    size_t got = response_body_read(response, buf, sizeof(buf), &failed);
    if (NULL != failed) {
      *err = transfer_body_failure(ctx, failed, (int64_t)count, length);
      break;
    }
    if (0 == got) {
      *err = transfer_length_failure(ctx, (int64_t)count, length, true);
      break;
    }
    count += got;
    *err = transfer_length_failure(ctx, (int64_t)count, length, false);
    if (NULL == *err && max < count) *err = too_large(ctx, "binary_too_large", max, -1);
    if (NULL != *err) break;
    data = (char*)realloc(data, count);
    memcpy(data + count - got, buf, got);
  }
  if (NULL != *err) {
    response_body_cancel(response);
    free(data);
    return NULL;
  }
  voxgig_value* out = voxgig_new_string_n(NULL == data ? "" : data, count);
  free(data);
  return out;
}

// Text into the record under `$body`, and as the result's text; bytes only
// into a binary handle's read, never into the record.
PNError* codec_read_raw(Context* ctx) {
  BinaryTransfer* record = ctx->transfer;
  if (NULL != record && NULL != record->receive) return record->receive(record, ctx, ctx->response);
  SdkResult* result = ctx->result;
  voxgig_value* transfer = NULL != ctx->ctrl ? ctx->ctrl->transfer : NULL;
  size_t max = binary_max_buffer(ctx);
  PNError* err = NULL;

  bool binary = false;
  if (get_bool(getp(ctx->point, "response"), "binary", &binary) && binary) {
    result->body = voxgig_new_undef();
    if (voxgig_is_map(transfer) && v_str_eq(getp(transfer, "direction"), "read")) {
      voxgig_value* bytes = read_file(ctx, max, &err);
      if (NULL == err) setp(transfer, "bytes", bytes);
    }
    return err;
  }

  voxgig_value* text = read_bounded(ctx, max, "response_too_large", &err);
  if (NULL == err) {
    result->body = cmap(1, "$body", v_share(text));
    result->text = v_share(text);
  }
  return err;
}
