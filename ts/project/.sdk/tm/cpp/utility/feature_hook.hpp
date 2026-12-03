#pragma once

#include <string>

#include "../core/types.hpp"

namespace sdk {
namespace util {

void featureHook(CtxPtr ctx, const std::string& name);

}  // namespace util
}  // namespace sdk
