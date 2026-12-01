// ProjectName SDK - what a file transfer is, wherever the fetcher sees one
// (mirrors utility/TransferUtility.ts): the transfer a request carries, the
// connect and idle limits around a supplied fetch, a body sent again, and the
// bytes a record of it counts. There is no transport here, so no redirect
// rule: a supplied system.fetch decides redirects for itself. Included by
// pipeline.hpp.

#pragma once

#include <cctype>
#include <cmath>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>

#include "../core/types.hpp"
#include "../feature/options.hpp"

namespace sdk {
namespace util {

// The transfer a request carries: the fetch definition's, else the call's
// (ctx->transfer, else ctrl.transfer).
struct TransferView {
  bool present = false;
  std::string direction;
  std::string slot;
  BinaryTransferPtr record;
  Value map = Value::undef();
};

inline TransferView transferView(const CtxPtr& ctx, const Value& fetchdef) {
  TransferView out;
  Value given = fetchdef.is_map() ? getp(fetchdef, "transfer") : Value::undef();
  out.record = binaryTransferOf(given);
  if (given.is_map()) out.map = given;
  if (!out.record && !out.map.is_map() && ctx) {
    out.record = ctx->transfer;
    if (!out.record && ctx->ctrl) {
      out.record = binaryTransferOf(ctx->ctrl->transfer);
      if (ctx->ctrl->transfer.is_map()) out.map = ctx->ctrl->transfer;
    }
  }
  if (out.record) {
    out.direction = out.record->direction;
    out.slot = out.record->slot;
  } else if (out.map.is_map()) {
    out.direction = as_str(getp(out.map, "direction"));
    out.slot = as_str(getp(out.map, "slot"));
  } else {
    return out;
  }
  out.present = true;
  return out;
}

inline Value transferOptions(const CtxPtr& ctx) {
  if (!ctx) return Value::undef();
  Value options = ctx->options.is_map() ? ctx->options
    : (nullptr == ctx->client ? Value::undef() : ctx->client->optionsMap());
  return Struct::getpath(options, {"feature", "binary"});
}

// options.feature.binary.connect / .idle in ms: a whole number within a safe
// integer, at least zero; anything else takes the default, never "no limit".
inline int64_t transferLimit(const CtxPtr& ctx, const std::string& name) {
  int64_t fallback = "connect" == name ? 10000 : 30000;
  Value given = getp(transferOptions(ctx), name);
  if (!given.is_number()) return fallback;
  double n = given.as_double();
  return std::isfinite(n) && 0 <= n && n <= 9007199254740991.0 && n == std::floor(n)
    ? static_cast<int64_t>(n) : fallback;
}

inline SdkErrorPtr transferTimeout(const CtxPtr& ctx, const std::string& kind, int64_t ms) {
  SdkErrorPtr err = ctx->makeError("timeout", std::string("File transfer ") +
    ("connect" == kind ? "did not start within its connect timeout"
                       : "moved no byte within its idle timeout") +
    " of " + std::to_string(ms) + "ms");
  err->timeout = vmap({ { "kind", Value(kind) }, { "ms", Value(static_cast<long long>(ms)) } });
  return err;
}

inline bool sameText(const std::string& a, const std::string& b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); i++) {
    if (std::tolower(static_cast<unsigned char>(a[i])) !=
        std::tolower(static_cast<unsigned char>(b[i]))) return false;
  }
  return true;
}

// A method that may be sent again, or a request the idempotency feature keyed.
inline bool transferIdempotent(const CtxPtr& ctx, const Value& fetchdef) {
  std::string method = as_str(getp(fetchdef, "method"));
  if (method.empty()) method = "GET";
  for (const char* safe : { "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE" }) {
    if (sameText(method, safe)) return true;
  }
  Value options = ctx && ctx->options.is_map() ? ctx->options
    : (ctx && ctx->client ? ctx->client->optionsMap() : Value::undef());
  std::string name = as_str(Struct::getpath(options, {"feature", "idempotency", "header"}));
  if (name.empty()) name = "idempotency-key";
  Value headers = getp(fetchdef, "headers");
  if (!headers.is_map()) return false;
  for (const auto& kv : *headers.as_map()) {
    if (sameText(kv.first, name)) return true;
  }
  return false;
}

// The bytes the call's transfer moved, never the bytes; false for none.
inline bool transferMoved(const CtxPtr& ctx, std::string& slot, std::string& direction,
                          int64_t& bytes) {
  TransferView view = transferView(ctx, Value::undef());
  if (!view.present) return false;
  slot = view.slot;
  direction = view.direction;
  bytes = 0;
  Value count = getp(view.map, "count");
  if (view.record) {
    bytes = view.record->count;
  } else if (count.is_number()) {
    bytes = static_cast<int64_t>(count.as_double());
  } else if ("read" == direction) {
    Value got = getp(view.map, "bytes");
    bytes = got.is_string() ? static_cast<int64_t>(got.as_string().size()) : 0;
  } else if (ctx->spec) {
    if (ctx->spec->plan) bytes = std::max<int64_t>(0, ctx->spec->plan->size());
    else if (ctx->spec->body.is_string()) bytes = static_cast<int64_t>(ctx->spec->body.as_string().size());
  }
  return true;
}

// A supplied fetch cannot be interrupted, so its limits are checked
// cooperatively: at each pull of the request body, at its return, and at each
// chunk of its response stream. The clock is the binary feature's `now`.
// Connect runs until the fetch first pulls a chunk of the body or returns.
struct TransferClock {
  // Weak: the response stream this clock wraps is held by the context.
  std::weak_ptr<Context> ctx;
  int64_t connect = 0;
  int64_t idle = 0;
  int64_t start = 0;
  int64_t last = 0;
  bool moved = false;
  SdkErrorPtr expired;
  fopt::NowFn now;

  void check() {
    if (expired) throw expired;
    int64_t at = now();
    if (!moved && 0 < connect && connect < at - start) {
      expired = lapse("connect", connect);
    } else if (moved && 0 < idle && idle < at - last) {
      expired = lapse("idle", idle);
    }
    if (expired) throw expired;
  }

  SdkErrorPtr lapse(const std::string& kind, int64_t ms) {
    CtxPtr held = ctx.lock();
    if (held) return transferTimeout(held, kind, ms);
    auto err = std::make_shared<SdkError>("timeout", "File transfer " + kind + " timeout of " +
      std::to_string(ms) + "ms", nullptr);
    err->timeout = vmap({ { "kind", Value(kind) }, { "ms", Value(static_cast<long long>(ms)) } });
    return err;
  }

  void move() {
    moved = true;
    last = now();
  }
};
using TransferClockPtr = std::shared_ptr<TransferClock>;

inline Value callValue(const Value& fn, const Value& arg) {
  vs::Injection inj(Value::undef(), Value::undef());
  return fn.as_injector()(inj, arg, std::string(""), Value::undef());
}

inline Value timedReader(const TransferClockPtr& clock, const Value& source) {
  return Value(vs::Injector([clock, source](vs::Injection&, const Value& arg, const std::string&,
                                            const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) return callValue(source, arg);
    clock->check();
    Value chunk = callValue(source, Value::undef());
    clock->check();
    if (chunk.is_string() && !chunk.as_string().empty()) clock->move();
    return chunk;
  }));
}

inline Value transferTimedFetch(const CtxPtr& ctx, const Value& fetchdef,
                                const std::function<Value(const Value&)>& send) {
  auto clock = std::make_shared<TransferClock>();
  clock->ctx = ctx;
  clock->connect = transferLimit(ctx, "connect");
  clock->idle = transferLimit(ctx, "idle");
  if (0 >= clock->connect && 0 >= clock->idle) return send(fetchdef);
  clock->now = fopt::foptNow(transferOptions(ctx));
  clock->start = clock->now();

  Value def = vmap();
  if (fetchdef.is_map()) {
    for (const auto& kv : *fetchdef.as_map()) map_put(def, kv.first, kv.second);
  }
  Value body = getp(fetchdef, "body");
  if (body.is_injector()) map_put(def, "body", timedReader(clock, body));
  Value reopen = getp(fetchdef, "reopen");
  if (reopen.is_injector()) {
    map_put(def, "reopen", Value(vs::Injector([clock, reopen](vs::Injection&, const Value&,
        const std::string&, const Value&) -> Value {
      return timedReader(clock, callValue(reopen, Value::undef()));
    })));
  }

  Value res = send(def);
  Value stream = getp(res, "stream");
  try {
    clock->check();
  } catch (...) {
    if (stream.is_injector()) callValue(stream, Value("cancel"));
    throw;
  }
  if (!res.is_map()) return res;
  clock->move();
  if (!stream.is_injector()) return res;
  Value out = vmap();
  for (const auto& kv : *res.as_map()) map_put(out, kv.first, kv.second);
  map_put(out, "stream", Value(vs::Injector([clock, stream](vs::Injection&, const Value& arg,
      const std::string&, const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) return callValue(stream, arg);
    try {
      clock->check();
      Value chunk = callValue(stream, Value::undef());
      clock->check();
      if (chunk.is_string() && !chunk.as_string().empty()) clock->move();
      return chunk;
    } catch (...) {
      if (clock->expired) callValue(stream, Value("cancel"));
      throw;
    }
  })));
  return out;
}

}  // namespace util
}  // namespace sdk
