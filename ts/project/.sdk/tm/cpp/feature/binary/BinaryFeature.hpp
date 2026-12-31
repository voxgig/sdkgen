// The binary feature's plugin interface (mirrors the plugin objects of
// tm/ts/src/feature/binary/). The feature reads its plugins from the
// generated featurePlugins("binary") table and never names a plugin file.

#ifndef SDK_FEATURE_BINARY_PLUGIN_HPP
#define SDK_FEATURE_BINARY_PLUGIN_HPP

#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>

#include "../../core/types.hpp"
#include "../../utility/transfer.hpp"

namespace sdk {

// Where a download is copied: each chunk, then commit or abort. A failure
// is thrown as an SdkErrorPtr. A file's sink can also be kept for a resume:
// its partial's base name, its size, truncate (to zero), read (its bytes so
// far, to fn), keep (close and leave it) and the SHA-256 of what it holds.
struct BinarySink {
  std::function<void(const std::string& chunk)> write;
  std::function<void()> commit;
  std::function<void()> abort;
  std::function<std::string()> part;
  std::function<int64_t()> size;
  std::function<void()> truncate;
  std::function<void(const std::function<void(const std::string&)>& fn)> read;
  std::function<void()> keep;
  std::function<std::string()> sha256;
};

// The calls the fs plugin's sink writes, cuts, syncs and closes its partial
// through: the platform's own where empty, replaced only by this SDK's suite.
inline std::function<int64_t(int fd, const char* buf, std::size_t len, int64_t at)> binaryFileWrite;
inline std::function<int(int fd, int64_t len)> binaryFileTruncate;
inline std::function<int(int fd)> binaryFileSync;
inline std::function<int(int fd)> binaryFileClose;

// A kept partial the fs plugin opened and checked for a token, which its
// sink takes; close is idempotent.
struct BinaryKept {
  std::string part;
  std::shared_ptr<void> state;
  std::function<void()> close;
};
using BinaryKeptPtr = std::shared_ptr<BinaryKept>;

// A hash fed chunk by chunk, answered once as base64.
struct BinaryHasher {
  std::function<void(const std::string& chunk)> update;
  std::function<std::string()> finish;
};

// A digest field's strongest SHA-2 value; invalid where it is not
// `:<base64>:`, which fails closed.
struct BinaryOffered {
  std::string algorithm;
  std::string value;
  bool invalid = false;
};

// What a download's body must add up to: its declared length (-1: none),
// else a cap, and the digest it is verified against; coded where the answer
// has a content coding.
struct BinaryExpect {
  int64_t length = -1;
  int64_t cap = -1;
  std::string capName;
  std::optional<BinaryOffered> digest;
  bool coded = false;
};

// What the resume plugin's loop needs of the feature, as plain values: the
// plugin never names the feature.
struct BinaryResumeEnv {
  std::string entity;
  std::map<std::string, std::string> match;
  Value options = Value::undef();
  // The checks a whole answer passes before a byte of it is taken.
  std::function<BinaryExpect(const CtxPtr&, const ResponsePtr&)> expect;
  std::function<std::optional<BinaryOffered>(const std::string& header)> offeredDigest;
  // nullopt without the digest plugin, or for an algorithm it does not hash.
  std::function<std::optional<BinaryHasher>(const std::string& algorithm)> hasher;
  bool digest = false;
  // The slot's token: kept, or dropped where it names this partial.
  std::function<void(const BinaryResumeToken&)> keepToken;
  std::function<void(const std::string& part)> dropToken;
};

// An answer's headers, by lowercase name.
using BinaryHeaders = std::map<std::string, std::string>;

struct BinaryPlugin {
  std::string name;
  // session-tus, session-rufh: an upload session's wire dialect. A number
  // read from a header is util::digitsOf's: -1 not stated, -2 does not fit.
  std::string dialect;
  std::string revision;
  std::function<BinaryHeaders()> offsetHeaders;
  std::function<BinaryHeaders(int64_t offset, int64_t length, bool last)> appendHeaders;
  std::function<int64_t(const BinaryHeaders&)> offsetOf;
  std::function<int64_t(const BinaryHeaders&)> sizeOf;
  // Empty where the dialect has none: -1 is no limit; nullopt no statement.
  std::function<int64_t(const BinaryHeaders&)> limitOf;
  std::function<std::optional<bool>(const BinaryHeaders&)> completeOf;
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
  std::function<BinarySink(const CtxPtr&, const std::string& file, bool overwrite,
                           const BinaryKeptPtr& kept)> sink;
  // fs: the partial a token names, opened and checked before any request.
  std::function<BinaryKeptPtr(const CtxPtr&, const std::string& file, const BinaryResumeToken& token)>
      resumePart;
  // digest: nullopt for an algorithm it does not hash.
  std::function<std::optional<BinaryHasher>(const std::string& algorithm)> hasher;
  // resume: a token checked against the call, and a save()'s receive step,
  // which takes the sink.
  std::function<void(const CtxPtr&, const BinaryResumeToken& token, const std::string& entity,
                     const std::map<std::string, std::string>& match,
                     const std::map<std::string, std::string>& cleaned, const std::string& slot)> check;
  std::function<void(const BinaryResumeEnv&, const CtxPtr&, const ResponsePtr&, BinaryTransfer&,
                     const BinaryExpect&, BinarySink&)> receive;
};
using BinaryPluginPtr = std::shared_ptr<BinaryPlugin>;

} // namespace sdk

#endif // SDK_FEATURE_BINARY_PLUGIN_HPP
