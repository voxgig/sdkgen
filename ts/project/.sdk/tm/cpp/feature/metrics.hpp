// ProjectName SDK — metrics feature (mirrors java feature/MetricsFeature.java).
// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by the call's first op key
// (`<entity>.<op>`, or `<entity>.<op>:<action>`). Timing starts at
// endpoint resolution (PrePoint) and stops when the call returns (PreDone) or
// fails (PreUnexpected); each operation is recorded exactly once (the
// per-context start marker — java ctx.out — is kept here keyed by ctx.id).
// The clock is injectable (`now`).

#ifndef SDK_FEATURE_METRICS_HPP
#define SDK_FEATURE_METRICS_HPP

#include <map>
#include <mutex>
#include <string>

#include "../core/types.hpp"
#include "../utility/op_key.hpp"
#include "base.hpp"
#include "options.hpp"
#include "../utility/transfer.hpp"

namespace sdk {

class MetricsFeature : public BaseFeature {
public:
  struct MetricsBucket {
    int count = 0;
    int ok = 0;
    int err = 0;
    long long totalMs = 0;
    long long maxMs = 0;
    // Bytes file transfers moved, once a transfer is recorded here.
    bool hasBytes = false;
    long long read = 0;
    long long written = 0;

    Value value() const {
      Value out = vmap({{"count", Value(count)}, {"ok", Value(ok)}, {"err", Value(err)},
                        {"totalMs", Value(totalMs)}, {"maxMs", Value(maxMs)}});
      if (hasBytes) map_put(out, "bytes", vmap({{"read", Value(read)}, {"written", Value(written)}}));
      return out;
    }

    void add(const std::string& direction, int64_t bytes) {
      hasBytes = true;
      if ("read" == direction) read += bytes;
      else written += bytes;
    }
  };

  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Aggregates (mirrors the ts client._metrics record), changed under the
  // lock.
  MetricsBucket total;
  std::map<std::string, MetricsBucket> ops;

  MetricsFeature() : BaseFeature("metrics", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);

    total = MetricsBucket();
    ops.clear();
  }

  void prePoint(CtxPtr ctx) override {
    if (!active) return;
    long long start = fopt::foptNow(options)();
    std::lock_guard<std::mutex> hold(lock);
    starts[ctx->id] = start;
  }

  void preDone(CtxPtr ctx) override {
    // Classify by the actual result: a 4xx/5xx that flows through still
    // reaches PreDone before the pipeline errors.
    record(ctx, ctx->result && ctx->result->ok && !ctx->result->err);
  }

  void preUnexpected(CtxPtr ctx) override {
    record(ctx, false);
  }

private:
  std::mutex lock;
  std::map<std::string, long long> starts;

  void record(CtxPtr ctx, bool ok) {
    // Record once per operation: the missing start marker makes a second
    // call (PreDone followed by PreUnexpected on failure) a no-op.
    long long start = 0;
    {
      std::lock_guard<std::mutex> hold(lock);
      auto it = starts.find(ctx->id);
      if (it == starts.end()) return;
      start = it->second;
      starts.erase(it);
    }

    long long dur = fopt::foptNow(options)() - start;
    if (dur < 0) dur = 0;

    std::string key = util::opFileKey(ctx);
    std::string slot, direction;
    int64_t bytes = 0;
    bool moved = util::transferMoved(ctx, slot, direction, bytes) && 0 <= bytes;
    Value sink = getp(options, "sink");

    Value totalv;
    std::map<std::string, Value> records;
    {
      std::lock_guard<std::mutex> hold(lock);
      MetricsBucket& op = ops[key];
      bump(total, ok, dur);
      bump(op, ok, dur);
      if (moved) {
        total.add(direction, bytes);
        op.add(direction, bytes);
      }

      // The sink reads a copy of the counters.
      if (sink.is_injector()) {
        totalv = total.value();
        for (const auto& entry : ops) records[entry.first] = entry.second.value();
      }
    }

    if (sink.is_injector()) {
      Value sent = counters(ctx, totalv, records);
      vs::Injection inj(Value::undef(), Value::undef());
      // A failing sink never changes the operation's outcome.
      try {
        sink.as_injector()(inj, vlist({sent}), std::string(""), Value::undef());
      }
      catch (...) {
      }
    }
  }

  // Each bucket is cleaned on its own, so a sensitive word in an operation
  // name cannot mask the counters filed under it.
  static Value counters(CtxPtr ctx, const Value& totalv,
                        const std::map<std::string, Value>& records) {
    Value opsv = vmap();
    for (const auto& entry : records) map_put(opsv, entry.first, ctx->utility->clean(ctx, entry.second));
    return vmap({{"total", ctx->utility->clean(ctx, totalv)}, {"ops", opsv}});
  }

  void bump(MetricsBucket& bucket, bool ok, long long dur) {
    bucket.count++;
    if (ok) bucket.ok++;
    else bucket.err++;
    bucket.totalMs += dur;
    if (dur > bucket.maxMs) bucket.maxMs = dur;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_METRICS_HPP
