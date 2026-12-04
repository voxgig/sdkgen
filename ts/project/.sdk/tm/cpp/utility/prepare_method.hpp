#pragma once

#include <string>

#include "../core/types.hpp"

namespace sdk {
namespace util {

std::string prepareMethod(CtxPtr ctx);
bool allowed(const Value& names, const std::string& item);

}  // namespace util
}  // namespace sdk
