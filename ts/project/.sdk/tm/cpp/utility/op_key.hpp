#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

std::string opAction(const CtxPtr& ctx);
std::vector<std::string> opKeys(const CtxPtr& ctx);
std::string opFileKey(const CtxPtr& ctx);

}  // namespace util
}  // namespace sdk
