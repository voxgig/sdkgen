#pragma once

#include <array>
#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

std::string makeUrl(CtxPtr ctx);

// What the simple style of a path or a header sends: a list's items, or a map's
// names and values in turn, without a null one.
std::vector<std::string> simpleItems(const Value& val);

// The text a value goes out as in a URL, a header or a cookie: its own, or the
// JSON text of a list or a map.
std::string wireText(const Value& val);

// A URL's or a path's route, its query with the ?, and its fragment with the #.
std::array<std::string, 3> partUrl(const std::string& url);

}  // namespace util
}  // namespace sdk
