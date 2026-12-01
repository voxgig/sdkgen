// The binary feature's digest plugin (mirrors DigestPlugin.ts): SHA-256 and
// SHA-512 for a download's digest field and an upload's Repr-Digest, with
// the SDK's own hashes (utility/sha2.hpp), so no library is linked; the
// suite checks the published test vectors.

#ifndef SDK_FEATURE_BINARY_DIGEST_PLUGIN_HPP
#define SDK_FEATURE_BINARY_DIGEST_PLUGIN_HPP

#include <cstdint>
#include <cstring>
#include <memory>
#include <optional>
#include <string>

#include "../../BinaryFeature.hpp"
#include "../../../../utility/sha2.hpp"

namespace sdk {

// Digest field algorithm names. MD5 is not one.
inline std::shared_ptr<BinaryPlugin> binaryDigestPlugin() {
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "digest";
  p->hasher = [](const std::string& algorithm) -> std::optional<BinaryHasher> {
    auto s = sha2::sha_new(algorithm);
    if (!s) return std::nullopt;
    BinaryHasher h;
    h.update = [s](const std::string& chunk) {
      sha2::sha_update(s.get(), reinterpret_cast<const uint8_t*>(chunk.data()), chunk.size());
    };
    h.finish = [s]() { return sha2::sha_finish(s.get()); };
    return h;
  };
  return p;
}

} // namespace sdk

#endif // SDK_FEATURE_BINARY_DIGEST_PLUGIN_HPP
