// ProjectName SDK — clienttrack feature (mirrors java feature/ClienttrackFeature.java).
// Client tracking. Establishes a stable per-client session id at construction
// and stamps identifying headers on every request: a `User-Agent`
// (`<clientName>/<clientVersion>`), an `X-Client-Id` (session), and a fresh
// per-request `X-Request-Id`. Header names, client name/version and the id
// generator (`idgen`) are configurable; caller-provided User-Agent /
// X-Client-Id values are never clobbered.

#ifndef SDK_FEATURE_CLIENTTRACK_HPP
#define SDK_FEATURE_CLIENTTRACK_HPP

#include <mutex>
#include <string>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class ClienttrackFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Activity tracking (mirrors the ts client._clienttrack record), changed
  // under the lock.
  std::string session = "";
  int requests = 0;
  std::string lastRequestId = "";
  std::string clientName = "";

  ClienttrackFeature() : BaseFeature("clienttrack", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
    requests = 0;
  }

  void postConstruct(CtxPtr ctx) override {
    if (!active) return;
    std::lock_guard<std::mutex> hold(lock);
    session = fopt::foptStr(options, "sessionId", genid("session"));
    clientName = name();
  }

  void preRequest(CtxPtr ctx) override {
    if (!active) return;

    SpecPtr spec = ctx->spec;
    if (!spec) return;
    if (!spec->headers.is_map()) spec->headers = vmap();

    // Requests at once share the session the first of them sets, and the
    // last request id is the one generated last.
    std::string current;
    std::string requestId;
    {
      std::lock_guard<std::mutex> hold(lock);
      // Lazily establish the session when PostConstruct never fired.
      if (session.empty()) {
        session = fopt::foptStr(options, "sessionId", genid("session"));
      }
      current = session;
      requests++;
      requestId = genid("request");
      lastRequestId = requestId;
      clientName = name();
    }

    Value h = fopt::foptMap(options, "headers");
    fopt::fheaderSetDefault(spec->headers, fopt::foptStr(h, "agent", "User-Agent"), name());
    fopt::fheaderSetDefault(spec->headers, fopt::foptStr(h, "client", "X-Client-Id"), current);
    std::string request = fopt::foptStr(h, "request", "X-Request-Id");
    map_put(spec->headers, request, Value(requestId));
    fopt::fpercall(ctx, {request});
  }

private:
  std::mutex lock;

  std::string name() {
    std::string nm = fopt::foptStr(options, "clientName", "ProjectName-SDK");
    std::string version = fopt::foptStr(options, "clientVersion", "0.0.1");
    return nm + "/" + version;
  }

  // Runs under the lock.
  std::string genid(const std::string& kind) {
    Value idgen = getp(options, "idgen");
    if (idgen.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value r = idgen.as_injector()(inj, vlist({Value(kind)}), std::string(""), Value::undef());
      return r.is_string() ? r.as_string() : Struct::stringify(r);
    }
    return kind.substr(0, 1) + "-" + fopt::frandomHex(9);
  }
};

} // namespace sdk

#endif // SDK_FEATURE_CLIENTTRACK_HPP
