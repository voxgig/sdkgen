// The binary feature's session-rufh plugin (mirrors RufhPlugin.ts):
// "Resumable Uploads for HTTP", pinned to
// draft-ietf-httpbis-resumable-upload-16 (interop version 11). Appends carry
// Upload-Offset and Upload-Complete, the last one true, and a server's
// Upload-Limit max-append-size bounds each.

#ifndef SDK_FEATURE_BINARY_SESSION_RUFH_PLUGIN_HPP
#define SDK_FEATURE_BINARY_SESSION_RUFH_PLUGIN_HPP

#include <memory>
#include <optional>
#include <string>

#include "../../BinaryFeature.hpp"

namespace sdk {

namespace binaryrufh {

inline const char* const INTEROP_VERSION = "11";

inline std::string headerOf(const BinaryHeaders& headers, const std::string& name) {
  auto it = headers.find(name);
  return headers.end() == it ? std::string() : it->second;
}

// A value without the parameters a structured field may carry.
inline std::string bareItem(const std::string& text) {
  return util::trimmed(text.substr(0, text.find(';')));
}

inline int64_t integerOf(const BinaryHeaders& headers, const std::string& name) {
  auto it = headers.find(name);
  return headers.end() == it ? -1 : util::digitsOf(bareItem(it->second));
}

// Upload-Complete is a structured boolean; anything else says nothing.
inline std::optional<bool> completeOf(const BinaryHeaders& headers) {
  std::string text = bareItem(headerOf(headers, "upload-complete"));
  if ("?1" == text) return true;
  if ("?0" == text) return false;
  return std::nullopt;
}

// Upload-Limit is a structured dictionary; only max-append-size bounds an
// append, and only above zero.
inline int64_t limitOf(const BinaryHeaders& headers) {
  std::string limit = headerOf(headers, "upload-limit");
  std::size_t from = 0;
  while (from <= limit.size()) {
    std::size_t comma = limit.find(',', from);
    std::string item = limit.substr(from, std::string::npos == comma ? std::string::npos : comma - from);
    std::size_t eq = item.find('=');
    if (std::string::npos != eq && "max-append-size" == util::trimmed(item.substr(0, eq))) {
      int64_t n = util::digitsOf(bareItem(item.substr(eq + 1)));
      if (0 < n) return n;
    }
    if (std::string::npos == comma) break;
    from = comma + 1;
  }
  return -1;
}

} // namespace binaryrufh

inline std::shared_ptr<BinaryPlugin> binarySessionRufhPlugin() {
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "session-rufh";
  p->dialect = "ietf";
  p->revision = "draft-ietf-httpbis-resumable-upload-16";
  p->offsetHeaders = []() {
    return BinaryHeaders{ { "upload-draft-interop-version", binaryrufh::INTEROP_VERSION } };
  };
  p->appendHeaders = [](int64_t offset, int64_t, bool last) {
    return BinaryHeaders{ { "upload-draft-interop-version", binaryrufh::INTEROP_VERSION },
      { "upload-offset", std::to_string(offset) }, { "upload-complete", last ? "?1" : "?0" },
      { "content-type", "application/partial-upload" } };
  };
  p->offsetOf = [](const BinaryHeaders& h) { return binaryrufh::integerOf(h, "upload-offset"); };
  p->sizeOf = [](const BinaryHeaders& h) { return binaryrufh::integerOf(h, "upload-length"); };
  p->limitOf = binaryrufh::limitOf;
  p->completeOf = binaryrufh::completeOf;
  return p;
}

} // namespace sdk

#endif // SDK_FEATURE_BINARY_SESSION_RUFH_PLUGIN_HPP
