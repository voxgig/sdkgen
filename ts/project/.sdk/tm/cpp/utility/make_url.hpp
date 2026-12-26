#pragma once

#include <array>
#include <string>

#include "../core/types.hpp"

namespace sdk {
namespace util {

std::string makeUrl(CtxPtr ctx);

// A URL's or a path's route, its query with the ?, and its fragment with the #.
std::array<std::string, 3> partUrl(const std::string& url);

}  // namespace util
}  // namespace sdk
