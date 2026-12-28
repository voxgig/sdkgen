// ProjectName SDK - the bounded raw reader (mirrors utility/codec/RawCodec.ts).
// There is no transport here: the bound applies to what system.fetch
// returned. Reached through codec/index.hpp.

#pragma once

#include <string>

#include "../binary.hpp"
#include "../transfer.hpp"
#include "../media.hpp"
#include "../result_body.hpp"

namespace sdk {
namespace util {

// The core read of a slot's bytes holds the rules the feature holds, by the
// same functions: only a 200 carries the file; uncoded, of a declared type;
// exactly its declared length, within limit.buffer; a read that fails is
// binary_truncated.
inline Value rawReadFile(CtxPtr ctx, std::size_t max) {
  ResponsePtr response = ctx->response;
  int64_t length = -1;
  try {
    if (200 != response->status) {
      SdkErrorPtr err = ctx->makeError("request_status", "request: " +
        std::to_string(response->status) + ": " + response->statusText);
      err->status = response->status;
      throw err;
    }
    answeredFile(ctx, response->headers, true);
    HeaderInt stated = headerInteger(response->headers, "content-length", length);
    if (HeaderInt::Unfit == stated) {
      throw ctx->makeError("binary_too_large", "response: body declares a length that does not "
        "fit a safe integer");
    }
    if (HeaderInt::Stated != stated) length = -1;
    if (0 <= length && static_cast<int64_t>(max) < length) {
      throw bodyTooLarge(ctx, "binary_too_large", max, std::to_string(length));
    }
    std::string data;
    for (;;) {
      std::string chunk;
      try {
        chunk = response->readChunk(ctx);
      } catch (const SdkErrorPtr& err) {
        throw bodyFailure(ctx, err, static_cast<int64_t>(data.size()), length);
      }
      if (chunk.empty()) {
        if (SdkErrorPtr err = lengthFailure(ctx, static_cast<int64_t>(data.size()), length, true)) {
          throw err;
        }
        return Value(data);
      }
      data += chunk;
      if (SdkErrorPtr err = lengthFailure(ctx, static_cast<int64_t>(data.size()), length, false)) {
        throw err;
      }
      if (max < data.size()) throw bodyTooLarge(ctx, "binary_too_large", max, "");
    }
  } catch (...) {
    response->cancelBody();
    throw;
  }
}

// Text into the record under `$body`, and as the result's text; bytes only
// into a binary handle's read, never into the record.
inline void readRaw(CtxPtr ctx) {
  if (ctx->transfer && ctx->transfer->receive) {
    ctx->transfer->receive(ctx);
    return;
  }
  ResultPtr result = ctx->result;
  Value transfer = ctx->ctrl ? ctx->ctrl->transfer : Value::undef();

  if (is_true(getp(getp(ctx->point, "response"), "binary"))) {
    result->body = Value::undef();
    if (transfer.is_map() && "read" == as_str(getp(transfer, "direction"))) {
      map_put(transfer, "bytes", rawReadFile(ctx, maxBuffer(ctx)));
    }
    return;
  }

  Value text = readText(ctx);
  result->body = vmap({ { RAW_BODY, text } });
  result->text = text;
}

}  // namespace util
}  // namespace sdk
