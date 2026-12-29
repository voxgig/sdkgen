#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value prepareHeaders(CtxPtr ctx);

std::string headerLower(std::string name);
std::string headerText(const std::string& name, const Value& val);
bool holds(const std::vector<std::string>& names, const std::string& name);
void dropHeaders(const Value& headers, const std::vector<std::string>& names);
std::vector<std::string> sentCookies(const Value& headers, const std::vector<std::string>& names);
void setCookies(const Value& headers, const std::vector<std::string>& cookies);

// Names, each after the place it is sent in, as header:x-key.
std::string placed(const std::string& where, const std::string& name);
std::vector<std::string> ownNames(const CtxPtr& ctx);
std::vector<std::string> sentNames(const CtxPtr& ctx);
std::vector<std::string> schemeNames(const CtxPtr& ctx, const std::vector<Value>& schemes, bool lone);
std::vector<Value> configSets(const CtxPtr& ctx);
std::vector<std::string> credentialNames(const CtxPtr& ctx, const std::vector<Value>& sets);
std::vector<std::string> dropCaller(const CtxPtr& ctx, const Value& headers, const std::vector<std::string>& own,
                                    const std::vector<Value>& lacking);
void registerCaller(const CtxPtr& ctx, const std::vector<std::string>& own);
void registerQuery(const CtxPtr& ctx, const std::string& url, const Value& params = Value::undef());

}  // namespace util
}  // namespace sdk
