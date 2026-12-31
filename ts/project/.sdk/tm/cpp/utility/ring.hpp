#pragma once

#include <optional>
#include <string>

#include "../core/types.hpp"

namespace sdk {
namespace util {

// A value that holds itself, which the struct library follows without end. A
// copy of what a program gives has a mark there instead, which has no JSON
// form and no text. ringCopy and ringCut are declared in core/types.hpp.
bool ringMark(const Value& val);

// The dotted place where a value first holds itself or has the mark, if any.
std::optional<std::string> ringAt(const Value& val);

}  // namespace util
}  // namespace sdk
