// ProjectName SDK — ratelimit feature (mirrors java feature/RatelimitFeature.java).
// Client-side rate limiting via a token bucket. Each request consumes a
// token; when the bucket is empty the request waits until the bucket refills
// at `rate` tokens per second (capacity `burst`, default: rate). The clock
// (`now`) and the wait (`sleep`) are injectable so accounting is testable.

#ifndef SDK_FEATURE_RATELIMIT_HPP
#define SDK_FEATURE_RATELIMIT_HPP

#include <algorithm>
#include <cmath>
#include <mutex>
#include <string>

#include "../core/types.hpp"
#include "../utility/origin.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class RatelimitFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();
  double tokens = 0;
  long long last = 0;

  // Activity tracking (mirrors the ts client._ratelimit record).
  int throttled = 0;
  int waitMs = 0;

  RatelimitFeature() : BaseFeature("ratelimit", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
    if (!active) return;

    double rate = fopt::foptNum(options, "rate", 5);
    double burst = fopt::foptNum(options, "burst", rate);
    tokens = burst;
    last = fopt::foptNow(options)();

    auto inner = ctx->utility->fetcher;
    ctx->utility->fetcher = [this, inner](CtxPtr ctx2, const std::string& url,
                                          const Value& fetchdef) -> Value {
      // A request to another origin is not the API's to pace.
      if (util::bareOf(ctx2, url, fetchdef)) return inner(ctx2, url, fetchdef);
      if (fopt::fwait(options, fetchdef, reserve())) {
        throw ctx2->makeError("request_aborted", "request aborted");
      }
      return inner(ctx2, url, fetchdef);
    };
  }

private:
  std::mutex lock;

  // Refill, then reserve this call's token before any wait, under the lock:
  // a negative count is the calls already queued, so overlapping calls pace
  // in turn.
  int reserve() {
    double rate = fopt::foptNum(options, "rate", 5);
    double burst = fopt::foptNum(options, "burst", rate);

    std::lock_guard<std::mutex> hold(lock);
    long long now = fopt::foptNow(options)();
    long long elapsed = now - last;
    last = now;
    tokens = std::min(burst, tokens + (elapsed / 1000.0) * rate) - 1;

    if (tokens >= 0) return 0;

    int wait = (int) std::ceil((-tokens / rate) * 1000);
    track(wait);
    return wait;
  }

  void track(int wait) {
    throttled++;
    waitMs += wait;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_RATELIMIT_HPP
