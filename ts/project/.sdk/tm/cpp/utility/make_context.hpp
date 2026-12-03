#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

CtxPtr makeContext(const CtxSpec& cs, CtxPtr basectx);

}  // namespace util
}  // namespace sdk
