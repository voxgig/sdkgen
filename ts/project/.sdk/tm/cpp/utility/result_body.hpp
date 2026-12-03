#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

ResultPtr resultBody(CtxPtr ctx);
SdkErrorPtr unreadableBody(CtxPtr ctx, int status, const Value& headers, const Value& text,
                           const Value& sent, SdkErrorPtr failed);

}  // namespace util
}  // namespace sdk
