#pragma once

#include <memory>
#include <string>
#include <string_view>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value clean(CtxPtr ctx, const Value& val);
void cleanAdd(CtxPtr ctx, const Value& value);
void cleanAdd(const Value& cfg, const Value& value);
void cleanAddCall(CtxPtr ctx, const Value& value);
void cleanAddSensitive(CtxPtr ctx, const Value& val, bool under = false);
void cleanAddSensitive(const Value& cfg, const Value& val, bool under = false);
bool cleanKey(CtxPtr ctx, const Value& key);
bool cleanSecret(CtxPtr ctx, const Value& key, const std::string& value);
Value makeCleanConfig(const Value& cleanopts);
// The strings a list holds; anything else holds none.
std::vector<std::string> cleanStrings(const Value& values);
// How many characters a text holds.
std::size_t characters(std::string_view text);
Value cleanDefaults();

// The registry is shared by threads, an attempt takes a copy of its call to
// another, the error is an object rather than a value, and nothing else here
// encodes base64.
std::shared_ptr<const CleanLinks> callLinks(CtxPtr ctx);
Value cleanConfig(CtxPtr ctx);
Value cleanValues(const Value& cfg);
bool cleanKnown(const Value& values, const std::string& form);
std::string cleanBase64(const std::string& in);
std::string cleanString(const Value& cfg, const std::string& text);
void cleanError(CtxPtr ctx, const SdkErrorPtr& err);

}  // namespace util
}  // namespace sdk
