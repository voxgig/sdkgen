// ProjectName SDK — log feature (mirrors java feature/LogFeature.java).
// Hook logging. The java donor uses java.util.logging; the C++ target has no
// such facility, so this emits the same "hook=… op=… spec=…" lines to
// std::cerr, gated by a level threshold, unless the `logger` option names a
// callable, which then receives [level, record] for every line instead.
// Active by default (like the java donor: the constructor sets active=true
// and init only overrides it when options.active is an explicit boolean).

#ifndef SDK_FEATURE_LOG_HPP
#define SDK_FEATURE_LOG_HPP

#include <iostream>
#include <string>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class LogFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();
  bool hasLogger = false;
  int levelThreshold = 0;

  LogFeature() : BaseFeature("log", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;

    Value a = getp(options, "active");
    if (a.is_bool()) active = a.as_bool();

    if (active) {
      hasLogger = true;
      logger = getp(options, "logger");
      // The level is the built-in logger's: a supplied one takes every record.
      levelThreshold = logger.is_injector() ? 0 : levelOf(as_str(getp(options, "level"))).num;
    }
  }

  void postConstruct(CtxPtr ctx) override { loghook("PostConstruct", ctx, ""); }
  void postConstructEntity(CtxPtr ctx) override { loghook("PostConstructEntity", ctx, ""); }
  void setData(CtxPtr ctx) override { loghook("SetData", ctx, ""); }
  void getData(CtxPtr ctx) override { loghook("GetData", ctx, ""); }
  void setMatch(CtxPtr ctx) override { loghook("SetMatch", ctx, ""); }
  void getMatch(CtxPtr ctx) override { loghook("GetMatch", ctx, ""); }
  void prePoint(CtxPtr ctx) override { loghook("PrePoint", ctx, ""); }
  void preSpec(CtxPtr ctx) override { loghook("PreSpec", ctx, ""); }
  void preRequest(CtxPtr ctx) override { loghook("PreRequest", ctx, ""); }
  void preResponse(CtxPtr ctx) override { loghook("PreResponse", ctx, ""); }
  void preResult(CtxPtr ctx) override { loghook("PreResult", ctx, ""); }

private:
  Value logger = Value::undef();

  // A level's number, and the tag java.util.logging gives its lines.
  struct LogLevel {
    int num;
    std::string tag;
  };

  static LogLevel levelOf(const std::string& name) {
    if (name == "trace") return {10, "FINER"};
    if (name == "debug") return {20, "FINE"};
    if (name == "warn") return {40, "WARNING"};
    if (name == "error") return {50, "SEVERE"};
    if (name == "fatal") return {60, "FATAL"};
    if (name == "silent") return {70, "OFF"};
    return {30, "INFO"}; // as is any other name
  }

  // A log line leaves the pipeline, so it carries the cleaned record: the
  // spec after auth holds the credential, and a logger serialises whatever
  // it is handed.
  void loghook(const std::string& hook, CtxPtr ctx, std::string level) {
    if (!hasLogger) return;

    if (level.empty()) level = "info";

    const LogLevel at = levelOf(level);
    if (at.num < levelThreshold) return;

    Value record = vmap();
    map_put(record, "hook", Value(hook));
    if (ctx->op) map_put(record, "op", Value(ctx->op->name));
    if (ctx->spec) map_put(record, "spec", ctx->spec->toValue());
    map_put(record, "ctx", ctx->toValue());
    record = ctx->utility->clean(ctx, record);

    if (logger.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      logger.as_injector()(inj, vlist({Value(level), record}), std::string(""), Value::undef());
      return;
    }

    std::string msg = "hook=" + hook;
    if (ctx->op) msg += " op=" + ctx->op->name;
    if (ctx->spec) {
      Value spec = getp(record, "spec");
      msg += " spec=" + as_str(getp(spec, "method")) + " " + as_str(getp(spec, "path"));
    }
    // One write, or the lines of calls on other threads mix.
    const std::string line = "ProjectNameSDK.log " + at.tag + ": " + msg + "\n";
    std::cerr.write(line.data(), static_cast<std::streamsize>(line.size()));
  }
};

} // namespace sdk

#endif // SDK_FEATURE_LOG_HPP
