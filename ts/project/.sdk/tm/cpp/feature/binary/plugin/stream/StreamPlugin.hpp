// The binary feature's stream plugin (mirrors StreamPlugin.ts): a source
// read once from the caller's function, never buffered to be sent again.
// stream() and pipe() are the feature's, refused without this plugin.

#ifndef SDK_FEATURE_BINARY_STREAM_PLUGIN_HPP
#define SDK_FEATURE_BINARY_STREAM_PLUGIN_HPP

#include <algorithm>
#include <functional>
#include <memory>
#include <optional>
#include <string>

#include "../../BinaryFeature.hpp"

namespace sdk {

class BinaryStreamReader : public BinaryReader {
public:
  std::function<std::optional<std::string>()> next;
  int64_t count = 0;

  void start(const CtxPtr& ctx) override {
    if (spent) {
      throw ctx->makeError("binary_source_spent", "A stream source is read once, and this one has "
        "been: build a new one to send it again.");
    }
    spent = true;
    count = 0;
    skip = 0;
    ended = false;
  }

  // The bytes before the offset are read and dropped: a stream cannot seek,
  // and is read once either way.
  void startAt(const CtxPtr& ctx, int64_t offset) override {
    start(ctx);
    skip = offset;
  }

  std::string read(const CtxPtr& ctx) override {
    std::string chunk = pull(ctx);
    while (0 < skip && !chunk.empty()) {
      std::size_t drop = static_cast<std::size_t>(std::min<int64_t>(skip, chunk.size()));
      skip -= static_cast<int64_t>(drop);
      chunk = drop < chunk.size() ? chunk.substr(drop) : pull(ctx);
    }
    return chunk;
  }

private:
  int64_t skip = 0;
  bool ended = false;

  // The next bytes the source gives, and none once it has ended.
  std::string ask(const CtxPtr& ctx) {
    std::string chunk;
    while (!ended && chunk.empty()) {
      std::optional<std::string> got;
      // The caller's failure is named by its code alone: its own message is
      // not repeated.
      try {
        got = next();
      } catch (const SdkErrorPtr& err) {
        throw ctx->makeError("binary_source_refused", "The stream source failed while it was sent (" +
          err->code + ").");
      } catch (...) {
        throw ctx->makeError("binary_source_refused", "The stream source failed while it was sent "
          "(Error).");
      }
      ended = !got;
      if (got) chunk = *got;
    }
    count += static_cast<int64_t>(chunk.size());
    return chunk;
  }

  std::string pull(const CtxPtr& ctx) {
    std::string chunk = ask(ctx);
    // A request is whole with the bytes declared, so the last go once the source has ended.
    if (!chunk.empty() && count == size) ask(ctx);
    if (0 <= size && size < count) {
      throw ctx->makeError("binary_source_refused", "A stream source gave more than the " +
        std::to_string(size) + " bytes it declared.");
    }
    if (chunk.empty() && 0 <= size && count != size) {
      throw ctx->makeError("binary_source_refused", "A stream source gave " + std::to_string(count) +
        " of the " + std::to_string(size) + " bytes it declared.");
    }
    return chunk;
  }
};

inline std::shared_ptr<BinaryPlugin> binaryStreamPlugin() {
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "stream";
  p->streamSource = [](const CtxPtr& ctx, std::function<std::optional<std::string>()> read,
                       int64_t size, std::optional<std::string> name,
                       std::optional<std::string> type) {
    if (!read) throw ctx->makeError("binary_source_refused", "binary::stream() takes a read function.");
    auto r = std::make_shared<BinaryStreamReader>();
    r->kind = "stream";
    r->size = size < 0 ? -1 : size;
    r->replayable = false;
    r->next = std::move(read);
    BinarySource src = binary::bytes(std::string(), std::move(name), std::move(type));
    src.reader = r;
    return src;
  };
  return p;
}

} // namespace sdk

#endif // SDK_FEATURE_BINARY_STREAM_PLUGIN_HPP
