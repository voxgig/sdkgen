#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value transformRequest(CtxPtr ctx);
Value canonicalRequest(const Value& point, const Value& data);

}  // namespace util
}  // namespace sdk
