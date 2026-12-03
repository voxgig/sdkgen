#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value prepareHeaders(CtxPtr ctx);
std::vector<std::string> cookieKeep(const std::string& header,
                                    const std::vector<std::string>& names);

}  // namespace util
}  // namespace sdk
