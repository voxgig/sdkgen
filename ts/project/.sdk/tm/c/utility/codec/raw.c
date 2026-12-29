// The bounded raw reader (mirrors utility/codec/RawCodec.ts).

#include "scope.h"
#include "index.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
      *err = result_too_large(ctx, "binary_too_large", max, length);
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
    if (NULL == *err && max < count) *err = result_too_large(ctx, "binary_too_large", max, -1);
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
  PNError* err = NULL;

  bool binary = false;
  if (get_bool(getp(ctx->point, "response"), "binary", &binary) && binary) {
    result->body = voxgig_new_undef();
    if (voxgig_is_map(transfer) && v_str_eq(getp(transfer, "direction"), "read")) {
      voxgig_value* bytes = read_file(ctx, binary_max_buffer(ctx), &err);
      if (NULL == err) setp(transfer, "bytes", bytes);
    }
    return err;
  }

  voxgig_value* text = result_read_text(ctx, &err);
  if (NULL == err) {
    result->body = cmap(1, "$body", v_share(text));
    result->text = v_share(text);
  }
  return err;
}
