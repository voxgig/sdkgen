// The binary feature's session-tus plugin (mirrors TusPlugin.ts): tus 1.0.0,
// the core protocol. The client sends Tus-Resumable on every request,
// appends with Upload-Offset, and reads the offset back from the answer. No
// extension is asked for.

#ifndef SDK_FEATURE_BINARY_SESSION_TUS_PLUGIN_HPP
#define SDK_FEATURE_BINARY_SESSION_TUS_PLUGIN_HPP

#include <memory>
#include <string>

#include "../../BinaryFeature.hpp"

namespace sdk {

namespace binarytus {

inline const char* const VERSION = "1.0.0";

inline int64_t integerOf(const BinaryHeaders& headers, const std::string& name) {
  auto it = headers.find(name);
  return headers.end() == it ? -1 : util::digitsOf(util::trimmed(it->second));
}

} // namespace binarytus

inline std::shared_ptr<BinaryPlugin> binarySessionTusPlugin() {
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "session-tus";
  p->dialect = "tus";
  p->revision = "tus 1.0.0";
  p->offsetHeaders = []() { return BinaryHeaders{ { "tus-resumable", binarytus::VERSION } }; };
  p->appendHeaders = [](int64_t offset, int64_t, bool) {
    return BinaryHeaders{ { "tus-resumable", binarytus::VERSION },
      { "upload-offset", std::to_string(offset) },
      { "content-type", "application/offset+octet-stream" } };
  };
  p->offsetOf = [](const BinaryHeaders& h) { return binarytus::integerOf(h, "upload-offset"); };
  p->sizeOf = [](const BinaryHeaders& h) { return binarytus::integerOf(h, "upload-length"); };
  return p;
}

} // namespace sdk

#endif // SDK_FEATURE_BINARY_SESSION_TUS_PLUGIN_HPP
