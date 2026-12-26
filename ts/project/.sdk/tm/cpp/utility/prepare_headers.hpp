#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value prepareHeaders(CtxPtr ctx);
std::vector<std::string> cookieKeep(const std::string& header,
                                    const std::vector<std::string>& names);

// Each list of header names is in lower case.
std::string headerLower(std::string name);
bool holds(const std::vector<std::string>& names, const std::string& name);
void dropHeaders(const Value& headers, const std::vector<std::string>& names);
std::vector<std::string> ownHeaders(const CtxPtr& ctx);
std::vector<std::string> schemeHeaders(const CtxPtr& ctx, const std::vector<Value>& schemes, bool lone);
void dropCallerHeaders(const CtxPtr& ctx, const Value& headers, const std::vector<std::string>& own,
                       const std::vector<Value>& lacking);
void registerHeaders(const CtxPtr& ctx);

}  // namespace util
}  // namespace sdk
