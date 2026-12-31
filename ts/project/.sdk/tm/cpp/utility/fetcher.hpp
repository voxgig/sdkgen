#pragma once

#include <string>

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value fetcher(CtxPtr ctx, const std::string& fullurl, const Value& given);
Value bareRequest(CtxPtr ctx, const std::string& url, const Value& given);
SdkErrorPtr getOnlyRefusal(CtxPtr ctx, const std::string& fullurl, const Value& fetchdef);

}  // namespace util
}  // namespace sdk
