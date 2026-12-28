// ProjectName SDK — telemetry feature (mirrors java feature/TelemetryFeature.java).
// Distributed-tracing telemetry. Opens a span per operation (PrePoint),
// propagates trace context to the server as W3C `traceparent` plus
// `X-Trace-Id`/`X-Span-Id` headers (PreRequest), and closes the span on
// completion (PreDone) or failure (PreUnexpected). Each span closes exactly
// once. The per-context span marker (java ctx.out) is kept here keyed by
// ctx.id, since the C++ CtxOut has no generic key/value store. Trace/span id
// generation (`idgen`) and the clock (`now`) are injectable.

#ifndef SDK_FEATURE_TELEMETRY_HPP
#define SDK_FEATURE_TELEMETRY_HPP

#include <cstdio>
#include <map>
#include <mutex>
#include <random>
#include <string>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class TelemetryFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Activity tracking (mirrors the ts client._telemetry record), changed
  // under the lock.
  Value spans = vlist();
  int activeSpans = 0;

  TelemetryFeature() : BaseFeature("telemetry", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
  }

  void prePoint(CtxPtr ctx) override {
    if (!active) return;

    std::string entity = "_";
    std::string opname = "_";
    if (ctx->op) {
      entity = ctx->op->entity;
      opname = ctx->op->name;
    }

    Value span = vmap();
    map_put(span, "traceId", Value(id("trace")));
    map_put(span, "spanId", Value(id("span")));
    map_put(span, "correlationId", Value(ctx->id));
    map_put(span, "name", Value(entity + "." + opname));
    map_put(span, "start", Value((long long) fopt::foptNow(options)()));
    std::lock_guard<std::mutex> hold(lock);
    pending[ctx->id] = span;
    activeSpans++;
  }

  void preRequest(CtxPtr ctx) override {
    if (!active) return;

    Value span = Helpers::toMapAny(getPending(ctx));
    SpecPtr spec = ctx->spec;
    if (!span.is_map() || !spec) return;
    if (!spec->headers.is_map()) spec->headers = vmap();

    Value h = fopt::foptMap(options, "headers");
    std::string traceId = getp(span, "traceId").is_string() ? getp(span, "traceId").as_string() : "";
    std::string spanId = getp(span, "spanId").is_string() ? getp(span, "spanId").as_string() : "";
    std::string trace = fopt::foptStr(h, "trace", "X-Trace-Id");
    std::string own = fopt::foptStr(h, "span", "X-Span-Id");
    std::string parent = fopt::foptStr(h, "parent", "traceparent");
    map_put(spec->headers, trace, Value(traceId));
    map_put(spec->headers, own, Value(spanId));
    map_put(spec->headers, parent, Value("00-" + traceId + "-" + spanId + "-01"));
    fopt::fpercall(ctx, {trace, own, parent});
  }

  void preDone(CtxPtr ctx) override {
    close(ctx, ctx->result && ctx->result->ok && !ctx->result->err);
  }

  void preUnexpected(CtxPtr ctx) override {
    close(ctx, false);
  }

private:
  std::mutex lock;
  std::map<std::string, Value> pending;

  Value getPending(CtxPtr ctx) {
    std::lock_guard<std::mutex> hold(lock);
    auto it = pending.find(ctx->id);
    return it == pending.end() ? Value::undef() : it->second;
  }

  void close(CtxPtr ctx, bool ok) {
    // Close once per operation; a PreDone followed by a pipeline failure
    // (non-2xx) fires PreUnexpected too, which then finds no open span.
    Value span;
    {
      std::lock_guard<std::mutex> hold(lock);
      auto it = pending.find(ctx->id);
      if (it == pending.end() || !it->second.is_map()) return;
      span = it->second;
      pending.erase(it);
    }

    long long end = fopt::foptNow(options)();
    long long start = Helpers::toLong(getp(span, "start"), 0);
    long long dur = end - start;
    if (dur < 0) dur = 0;
    map_put(span, "end", Value(end));
    map_put(span, "durationMs", Value(dur));
    map_put(span, "ok", Value(ok));

    Value out = ctx->utility->clean(ctx, span);

    int max = std::max(0, fopt::foptInt(options, "max", 1000));
    {
      std::lock_guard<std::mutex> hold(lock);
      activeSpans--;
      spans.as_list()->push_back(out);
      while (max < (int) spans.as_list()->size()) {
        spans.as_list()->erase(spans.as_list()->begin());
      }
    }

    Value exporter = getp(options, "exporter");
    if (exporter.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      // A failing exporter never changes the operation's outcome.
      try {
        exporter.as_injector()(inj, vlist({out}), std::string(""), Value::undef());
      }
      catch (...) {
      }
    }
  }

  std::string id(const std::string& kind) {
    Value idgen = getp(options, "idgen");
    if (idgen.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value r = idgen.as_injector()(inj, vlist({Value(kind)}), std::string(""), Value::undef());
      return r.is_string() ? r.as_string() : Struct::stringify(r);
    }
    return randomHex(kind == "trace" ? 16 : 8);
  }

  // W3C trace context: lowercase hex from the platform's random source, never all zeros.
  static std::string randomHex(size_t bytes) {
    static std::random_device rd;
    std::string out;
    while (out.empty() || out.find_first_not_of('0') == std::string::npos) {
      out.clear();
      for (size_t i = 0; i < bytes; i++) {
        char buf[3];
        std::snprintf(buf, sizeof(buf), "%02x", (unsigned) (rd() & 0xff));
        out += buf;
      }
    }
    return out;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_TELEMETRY_HPP
