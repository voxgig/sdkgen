#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

// The data key holding a raw request body. Like `$action`, it can never be a
// declared argument name.
constexpr const char* RAW_BODY = "$body";

// The JSON of a body's text, past a byte-order mark at its start.
Value parseJson(const std::string& text);
bool isJsonMedia(const Value& v);
bool isTextMedia(const std::string& type);
bool isBinaryResponse(const Value& point, const std::string& declared);
bool isRawResponse(const Value& point);
// A server's event stream: text, and no record. A 204 or a 304 has no body.
bool isEventStream(int status, const Value& headers);
std::string headerValue(const Value& headers, const std::string& name);
std::vector<std::string> declaredMedia(const Value& point);
std::string chosenMedia(const Value& point, const std::string& accept);
std::string acceptOf(const Value& point);
bool isRawRequest(const Value& point);
bool isJsonRequest(const Value& point);
Value mediaHeaders(const Value& point, Value headers);
Value rawBody(const Value& reqdata);

}  // namespace util
}  // namespace sdk
