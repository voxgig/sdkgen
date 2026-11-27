// The binary feature's plugin interface (mirrors the plugin objects of
// tm/ts/src/feature/binary/). The feature reads its plugins from the
// generated featurePlugins("binary") table and never names a plugin file.

#ifndef SDK_FEATURE_BINARY_PLUGIN_HPP
#define SDK_FEATURE_BINARY_PLUGIN_HPP

#include <functional>
#include <memory>
#include <optional>
#include <string>

#include "../../core/types.hpp"

namespace sdk {

// Where a download is copied: each chunk, then commit or abort. A failure
// is thrown as an SdkErrorPtr.
struct BinarySink {
  std::function<void(const std::string& chunk)> write;
  std::function<void()> commit;
  std::function<void()> abort;
};

// A hash fed chunk by chunk, answered once as base64.
struct BinaryHasher {
  std::function<void(const std::string& chunk)> update;
  std::function<std::string()> finish;
};

struct BinaryPlugin {
  std::string name;
  // stream: a source read once from the caller's function.
  std::function<BinarySource(const CtxPtr&, std::function<std::optional<std::string>()> read,
                             int64_t size, std::optional<std::string> name,
                             std::optional<std::string> type)>
      streamSource;
  // fs: a file named in code, the destination checks, and the atomic sink.
  std::function<BinarySource(const CtxPtr&, const std::string& path,
                             std::optional<std::string> name, std::optional<std::string> type)>
      pathSource;
  std::function<std::string(const CtxPtr&, const std::string& path, bool overwrite)> target;
  std::function<std::string(const CtxPtr&, const std::string& dir)> directory;
  std::function<std::string(const CtxPtr&, const std::string& dir, const std::string& name)> inside;
  std::function<BinarySink(const CtxPtr&, const std::string& file, bool overwrite)> sink;
  // digest: nullopt for an algorithm it does not hash.
  std::function<std::optional<BinaryHasher>(const std::string& algorithm)> hasher;
};
using BinaryPluginPtr = std::shared_ptr<BinaryPlugin>;

} // namespace sdk

#endif // SDK_FEATURE_BINARY_PLUGIN_HPP
