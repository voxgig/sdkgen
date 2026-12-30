#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

ResultPtr resultBody(CtxPtr ctx);
// An event stream where the model gives JSON. A list keeps its error: a stream
// is no list of records.
bool isEventAnswer(CtxPtr ctx, int status, const Value& headers);
// Whether the record is an event stream's text, which no response transform reads.
bool isEventRecord(CtxPtr ctx);
// The whole body as text, within limit.buffer.
Value readText(CtxPtr ctx);
SdkErrorPtr bodyTooLarge(CtxPtr ctx, const std::string& code, std::size_t max,
                         const std::string& declared);
SdkErrorPtr unreadableBody(CtxPtr ctx, int status, const Value& headers, const Value& text,
                           const Value& sent, SdkErrorPtr failed);

}  // namespace util
}  // namespace sdk
