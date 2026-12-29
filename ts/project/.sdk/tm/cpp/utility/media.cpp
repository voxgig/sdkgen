#include "media.hpp"

#include "transfer.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

bool hasHeader(const Value& headers, const std::string& name) {
  for (const auto& item : Struct::items(headers)) {
    if (lowerOf(as_str(pair_key(item))) == name) return true;
  }
  return false;
}

}  // namespace

Value parseJson(const std::string& text) {
  return 0 == text.compare(0, 3, "\xEF\xBB\xBF") ? vs::parse_json(text.substr(3)) : vs::parse_json(text);
}

bool isJsonMedia(const Value& v) {
  if (!v.is_string()) return false;
  std::string m = v.as_string().substr(0, v.as_string().find(';'));
  size_t b = m.find_first_not_of(" \t");
  size_t e = m.find_last_not_of(" \t");
  m = std::string::npos == b ? "" : lowerOf(m.substr(b, e - b + 1));
  return m == "application/json" || m == "text/json" ||
    (m.size() >= 5 && 0 == m.compare(m.size() - 5, 5, "+json"));
}

// A type whose body is text: none declared, text/*, or a structured text
// format. A body of any other type is bytes, which no message quotes.
bool isTextMedia(const std::string& type) {
  std::string media = lowerOf(type.substr(0, type.find(';')));
  media.erase(0, media.find_first_not_of(" \t"));
  media.erase(media.find_last_not_of(" \t") + 1);
  if (media.empty() || 0 == media.compare(0, 5, "text/")) return true;
  for (const char* part : {"json", "xml", "html", "javascript", "ecmascript", "yaml",
                           "urlencoded", "graphql"}) {
    if (std::string::npos != media.find(part)) return true;
  }
  return false;
}

// A response whose body is bytes: by the model, or by the type it declares.
bool isBinaryResponse(const Value& point, const std::string& declared) {
  Value binary = getp(getp(point, "response"), "binary");
  return (binary.is_bool() && binary.as_bool()) || !isTextMedia(declared);
}

bool isRawResponse(const Value& point) {
  return "raw" == as_str(getp(getp(point, "response"), "kind"));
}

bool isEventStream(int status, const Value& headers) {
  return status < 400 && 204 != status && 304 != status &&
    "text/event-stream" == essence(headerValue(headers, "content-type"));
}

// A header's value under its name in any case; empty when it has none.
std::string headerValue(const Value& headers, const std::string& name) {
  if (!headers.is_map()) return "";
  for (const auto& kv : *headers.as_map()) {
    if (lowerOf(kv.first) == name) {
      return kv.second.is_string() ? kv.second.as_string() : Struct::stringify(kv.second);
    }
  }
  return "";
}

// Every response type a point declares, in model order.
std::vector<std::string> declaredMedia(const Value& point) {
  Value res = getp(point, "response");
  std::vector<std::string> types;
  Value media = getp(res, "media");
  if (media.is_string() && !media.as_string().empty()) types.push_back(media.as_string());
  Value alts = getp(res, "alternatives");
  if (alts.is_list()) {
    for (const auto& alt : *alts.as_list()) {
      Value m = getp(alt, "media");
      if (m.is_string() && !m.as_string().empty()) types.push_back(m.as_string());
    }
  }
  return types;
}

// The declared type a call names with ctrl.accept, in its declared spelling.
std::string chosenMedia(const Value& point, const std::string& accept) {
  size_t from = accept.find_first_not_of(" \t");
  size_t to = accept.find_last_not_of(" \t");
  std::string want = std::string::npos == from ? "" : lowerOf(accept.substr(from, to - from + 1));
  for (const auto& media : declaredMedia(point)) {
    if (want == lowerOf(media)) return media;
  }
  return "";
}

// The declared JSON type alone, else every declared type in the model's
// order; empty when no success response declares a body.
std::string acceptOf(const Value& point) {
  Value res = getp(point, "response");
  Value media = getp(res, "media");
  if (!media.is_string() || media.as_string().empty()) return "";
  Value kind = getp(res, "kind");
  if (kind.is_string() && kind.as_string() == "json") return media.as_string();
  std::string out = media.as_string();
  Value alts = getp(res, "alternatives");
  if (alts.is_list()) {
    for (const auto& alt : *alts.as_list()) {
      Value m = getp(alt, "media");
      if (m.is_string() && !m.as_string().empty()) out += ", " + m.as_string();
    }
  }
  return out;
}

bool isRawRequest(const Value& point) {
  Value kind = getp(getp(point, "body"), "kind");
  return kind.is_string() && kind.as_string() == "raw";
}

bool isJsonRequest(const Value& point) {
  Value kind = getp(getp(point, "body"), "kind");
  return kind.is_string() && kind.as_string() == "json";
}

// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
Value mediaHeaders(const Value& point, Value headers) {
  std::string accept = acceptOf(point);
  if (!accept.empty() && !hasHeader(headers, "accept")) {
    map_put(headers, "accept", Value(accept));
  }

  Value body = getp(point, "body");
  Value kind = getp(body, "kind");
  Value media = getp(body, "media");
  if (kind.is_string() && (kind.as_string() == "raw" || kind.as_string() == "json") &&
      media.is_string() && !media.as_string().empty()) {
    for (const auto& item : Struct::items(headers)) {
      std::string key = as_str(pair_key(item));
      if (lowerOf(key) == "content-type" && isJsonMedia(getp(headers, key))) {
        headers.as_map()->erase(key);
      }
    }
    if (!hasHeader(headers, "content-type")) map_put(headers, "content-type", media);
  }
  return headers;
}

// A string Value holds any bytes, and they are sent as they are.
Value rawBody(const Value& reqdata) { return getp(reqdata, RAW_BODY); }

}  // namespace util
}  // namespace sdk
