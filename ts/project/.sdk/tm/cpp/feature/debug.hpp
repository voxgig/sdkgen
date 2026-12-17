// ProjectName SDK — debug feature (mirrors java feature/DebugFeature.java):
// a bounded ring buffer (`max`) of per-operation traces, cleaned whole, with
// header names in `redact` masked on top. With `trace` on, each entry also
// holds the context, the spec and the fetch definition, by step. `onEntry`
// receives each finished entry. The per-context entry marker (java ctx.out)
// is kept here keyed by ctx.id.

#ifndef SDK_FEATURE_DEBUG_HPP
#define SDK_FEATURE_DEBUG_HPP

#include <algorithm>
#include <cctype>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class DebugFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Activity tracking (mirrors the ts client._debug record), changed under
  // the lock.
  Value entries = vlist();

  DebugFeature() : BaseFeature("debug", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
  }

  // A trace opens the entry with the call, so a call that stops before its
  // request is recorded too.
  void prePoint(CtxPtr ctx) override {
    if (!active || !tracing()) return;
    Value trace = getp(open(ctx), "trace");
    if (trace.is_map()) {
      map_put(trace, "context", context(ctx));
    }
  }

  void preRequest(CtxPtr ctx) override {
    if (!active) return;

    Value entry = open(ctx);
    if (ctx->spec) {
      map_put(entry, "method", Value(ctx->spec->method));
      if (!ctx->spec->url.empty()) {
        map_put(entry, "url", Value(ctx->spec->url));
      } else {
        map_put(entry, "url", Value(ctx->spec->path));
      }
      Value headers = redact(ctx, ctx->spec->headers);
      map_put(entry, "headers", headers);

      // Copied now: a later hook adds to the live spec.
      Value trace = getp(entry, "trace");
      if (trace.is_map()) {
        Value snap = vmap();
        map_put(snap, "method", Value(ctx->spec->method));
        if (!ctx->spec->url.empty()) {
          map_put(snap, "url", Value(ctx->spec->url));
        }
        map_put(snap, "path", Value(ctx->spec->path));
        map_put(snap, "params", copy(ctx->spec->params));
        map_put(snap, "query", copy(ctx->spec->query));
        map_put(snap, "headers", headers);
        if (!ctx->spec->body.is_undef()) {
          map_put(snap, "body", ctx->spec->body);
        }
        map_put(trace, "spec", snap);
      }
    }
  }

  void preResponse(CtxPtr ctx) override {
    if (!active) return;

    Value entry = Helpers::toMapAny(getPending(ctx));
    if (!entry.is_map()) return;
    if (ctx->response) {
      map_put(entry, "status", Value(ctx->response->status));
      Value url = getp(entry, "url");
      if ((is_nullish(url) || (url.is_string() && url.as_string().empty())) && ctx->spec) {
        map_put(entry, "url", Value(ctx->spec->url));
      }
    }

    // The body is serialised here, where clean cannot mask a field by its
    // name, so only its size is kept; trace.spec.body holds the payload.
    Value trace = getp(entry, "trace");
    auto fd = ctx->out.extra.find("fetchdef");
    if (trace.is_map() && fd != ctx->out.extra.end() && fd->second.is_map()) {
      const Value& fetchdef = fd->second;
      Value sent = vmap();
      map_put(sent, "url", getp(fetchdef, "url"));
      map_put(sent, "method", getp(fetchdef, "method"));
      map_put(sent, "headers", redact(ctx, getp(fetchdef, "headers")));
      Value body = getp(fetchdef, "body");
      if (body.is_string()) {
        map_put(sent, "bodySize", Value(static_cast<long long>(body.as_string().size())));
      }
      map_put(trace, "fetchdef", sent);
    }
  }

  void preDone(CtxPtr ctx) override {
    finish(ctx, true);
  }

  void preUnexpected(CtxPtr ctx) override {
    Value entry = Helpers::toMapAny(getPending(ctx));
    if (entry.is_map() && ctx->ctrl && ctx->ctrl->err) {
      map_put(entry, "error", Value(ctx->ctrl->err->getMessage()));
    }
    finish(ctx, false);
  }

private:
  std::mutex lock;
  std::map<std::string, Value> pending;

  Value getPending(CtxPtr ctx) {
    std::lock_guard<std::mutex> hold(lock);
    auto it = pending.find(ctx->id);
    return it == pending.end() ? Value::undef() : it->second;
  }

  bool tracing() {
    return fopt::foptBool(options, "trace", false);
  }

  Value open(CtxPtr ctx) {
    Value prior = Helpers::toMapAny(getPending(ctx));
    if (prior.is_map()) return prior;

    std::string entity = "_";
    std::string opname = "_";
    if (ctx->op) {
      entity = ctx->op->entity;
      opname = ctx->op->name;
    }

    Value entry = vmap();
    map_put(entry, "op", Value(entity + "." + opname));
    map_put(entry, "correlationId", Value(ctx->id));
    map_put(entry, "start", Value((long long) fopt::foptNow(options)()));
    if (tracing()) {
      map_put(entry, "trace", vmap());
    }
    std::lock_guard<std::mutex> hold(lock);
    pending[ctx->id] = entry;
    return entry;
  }

  // Names, never values: bounded whatever the call carries.
  static Value keys(const Value& val) {
    std::vector<std::string> names;
    if (val.is_map()) {
      for (const auto& kv : *val.as_map()) names.push_back(kv.first);
    }
    std::sort(names.begin(), names.end());
    Value out = vlist();
    for (const auto& n : names) out.as_list()->push_back(Value(n));
    return out;
  }

  static Value context(CtxPtr ctx) {
    Value out = vmap();
    if (ctx->op) {
      map_put(out, "op", Value(ctx->op->name));
      map_put(out, "entity", Value(ctx->op->entity));
    }
    map_put(out, "match", keys(ctx->match));
    map_put(out, "data", keys(ctx->data));
    map_put(out, "reqmatch", keys(ctx->reqmatch));
    map_put(out, "reqdata", keys(ctx->reqdata));
    return out;
  }

  static Value copy(const Value& val) {
    Value out = vmap();
    if (val.is_map()) {
      for (const auto& kv : *val.as_map()) map_put(out, kv.first, kv.second);
    }
    return out;
  }

  void finish(CtxPtr ctx, bool ok) {
    // Finish once per operation: the marker is consumed here.
    Value entry;
    {
      std::lock_guard<std::mutex> hold(lock);
      auto it = pending.find(ctx->id);
      if (it == pending.end() || !it->second.is_map()) return;
      entry = it->second;
      pending.erase(it);
    }

    map_put(entry, "ok", Value(ok && (!ctx->result || ctx->result->ok)));
    long long start = Helpers::toLong(getp(entry, "start"), 0);
    long long dur = fopt::foptNow(options)() - start;
    if (dur < 0) dur = 0;
    map_put(entry, "durationMs", Value(dur));
    if (is_nullish(getp(entry, "status")) && ctx->result) {
      map_put(entry, "status", Value(ctx->result->status));
    }

    // The whole entry leaves through the buffer and the callback: the url
    // and the error message can carry a query credential the header mask
    // above never saw.
    entry = ctx->utility->clean(ctx, entry);

    int max = fopt::foptInt(options, "max", 100);
    {
      std::lock_guard<std::mutex> hold(lock);
      entries.as_list()->push_back(entry);
      while ((int) entries.as_list()->size() > max) {
        entries.as_list()->erase(entries.as_list()->begin());
      }
    }

    Value onEntry = getp(options, "onEntry");
    if (onEntry.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      // A failing callback never changes the operation's outcome.
      try {
        onEntry.as_injector()(inj, vlist({entry}), std::string(""), Value::undef());
      }
      catch (...) {
      }
    }
  }

  // The core clean rules apply (clean.keys, every registered value); the
  // feature's own `redact` list ADDS header names on top of them.
  Value redact(CtxPtr ctx, const Value& headers) {
    Value out = vmap();
    if (!headers.is_map()) return out;

    std::vector<std::string> patterns;
    for (std::string p : fopt::foptStrList(options, "redact")) {
      for (auto& c : p) c = static_cast<char>(std::tolower((unsigned char)c));
      patterns.push_back(p);
    }
    for (const auto& kv : *headers.as_map()) {
      std::string lk = kv.first;
      for (auto& c : lk) c = static_cast<char>(std::tolower((unsigned char)c));
      bool masked = false;
      for (const auto& p : patterns) {
        if (lk == p) {
          masked = true;
          break;
        }
      }
      if (masked) {
        map_put(out, kv.first, Value("[redacted]"));
      } else {
        map_put(out, kv.first, kv.second);
      }
    }
    return ctx->utility->clean(ctx, out);
  }
};

} // namespace sdk

#endif // SDK_FEATURE_DEBUG_HPP
