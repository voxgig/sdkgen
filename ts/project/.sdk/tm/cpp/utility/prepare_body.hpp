#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value prepareBody(CtxPtr ctx);
// A body that holds itself has no JSON form: it is refused by name.
void refuseCircularBody(const CtxPtr& ctx, const Value& body);

}  // namespace util
}  // namespace sdk
