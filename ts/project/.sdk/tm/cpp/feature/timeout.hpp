// ProjectName SDK — timeout feature (mirrors java feature/TimeoutFeature.java).
// Per-request timeout. Wraps the active transport and races each attempt
// against a wall-clock deadline; if the deadline wins, the request resolves
// to a `timeout` error instead of hanging. The inner transport is left to
// finish on its own (detached) thread and its own copy of the call — its
// answer is let go when it lands — matching how the ts feature lets the
// losing racer resolve unobserved.

#ifndef SDK_FEATURE_TIMEOUT_HPP
#define SDK_FEATURE_TIMEOUT_HPP

#include <algorithm>
#include <atomic>
#include <chrono>
#include <climits>
#include <exception>
#include <future>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"
#include "../utility/transfer.hpp"

namespace sdk {

class TimeoutFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Activity tracking (mirrors the ts client._timeout record), changed under
  // the lock.
  int count = 0;
  int ms = 0;

  TimeoutFeature() : BaseFeature("timeout", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
    if (!active) return;

    auto inner = ctx->utility->fetcher;
    ctx->utility->fetcher = [this, inner](CtxPtr ctx2, const std::string& url,
                                          const Value& fetchdef) -> Value {
      return withTimeout(ctx2, url, fetchdef, inner);
    };
  }

private:
  std::mutex lock;

  // An attempt's own copy of what a transport writes on a call: past the
  // deadline it goes on writing while the caller reads the call. keep hands
  // those writes back, once the caller has taken the attempt's answer.
  class Apart {
  public:
    CtxPtr ctx;
    Value fetchdef;

    Apart(const CtxPtr& live_, const Value& def)
        : ctx(std::make_shared<Context>(*live_)), fetchdef(copy(def)), live(live_) {
      // Read here: past the deadline the call's records are its caller's again.
      ctx->links = util::callLinks(live);
      if (live->ctrl) {
        ctx->ctrl = std::make_shared<Control>(*live->ctrl);
        ctx->ctrl->explain = mine(live->ctrl->explain);
      }
      Value headers = getp(def, "headers");
      Value own = mine(headers);
      if (own.is_map()) map_put(fetchdef, "headers", own);
      if (live->spec) {
        ctx->spec = std::make_shared<Spec>(*live->spec);
        const Value& sent = live->spec->headers;
        if (own.is_map() && sent.is_map() && sent.as_map() == headers.as_map()) {
          ctx->spec->headers = own;
        }
      }
    }

    void keep() {
      live->out = ctx->out;
      for (auto& hand : kept) *hand.first.as_map() = *hand.second.as_map();
    }

  private:
    CtxPtr live;
    std::vector<std::pair<Value, Value>> kept;

    static Value copy(const Value& map) {
      return map.is_map() ? Value(std::make_shared<vs::Map>(*map.as_map())) : map;
    }

    Value mine(const Value& map) {
      Value own = copy(map);
      if (own.is_map()) kept.emplace_back(map, own);
      return own;
    }
  };

  // What a deadline, or a limit of a file transfer, has ended stays ended: the
  // definition's signal is done from then on, and a retry beneath neither
  // waits nor sends again.
  static Value ending(const Value& fetchdef, std::function<bool()> over) {
    Value signal = getp(fetchdef, "signal");
    Value def = fetchdef.is_map() ? Value(std::make_shared<vs::Map>(*fetchdef.as_map())) : vmap();
    map_put(def, "signal", Value(vs::Injector([signal, over](vs::Injection&, const Value&,
        const std::string&, const Value&) -> Value {
      return Value(over() || signalCancelled(signal));
    })));
    return def;
  }

  Value withTimeout(CtxPtr ctx, const std::string& url, const Value& fetchdef,
                    std::function<Value(CtxPtr, const std::string&, const Value&)> inner) {
    // A file transfer is bounded by its connect and idle limits instead,
    // which the core fetcher applies.
    if (util::transferView(ctx, fetchdef).present) {
      auto lapsed = std::make_shared<std::atomic<bool>>(false);
      ctx->out.held["lapsed"] = lapsed;
      return inner(ctx, url, ending(fetchdef, [lapsed]() { return lapsed->load(); }));
    }
    int deadline = fopt::foptInt(options, "ms", 30000);
    if (deadline <= 0) return inner(ctx, url, fetchdef);

    // The deadline runs from here, not from the wait below: a caller paused
    // between the two would otherwise find a late response complete and take
    // it. The worker notes when it finished, so a response or a failure after
    // the deadline is a timeout however late the caller looks. The shared
    // promise keeps the future's state alive after the loser resolves
    // unobserved on its detached thread.
    fopt::NowFn now = fopt::foptNow(options);
    const long long start = now();
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(deadline);
    auto past = [end]() { return end <= std::chrono::steady_clock::now(); };
    auto arrived = std::make_shared<std::atomic<long long>>(LLONG_MAX);
    auto prom = std::make_shared<std::promise<Value>>();
    auto late = std::make_shared<Late>();
    std::future<Value> fut = prom->get_future();
    Apart apart(ctx, ending(fetchdef, past));
    std::thread([own = apart.ctx, url, sent = apart.fetchdef, inner, prom, now, past, arrived, late]() {
      try {
        Value out = inner(own, url, sent);
        arrived->store(now());
        std::lock_guard<std::mutex> hold(late->mu);
        if (late->gone) util::cancelBody(out);
        else prom->set_value(out);
      } catch (...) {
        if (!past()) arrived->store(now());
        try {
          prom->set_exception(std::current_exception());
        } catch (...) {
        }
      }
    }).detach();

    long long remaining = std::max(0LL, static_cast<long long>(deadline) - (now() - start));
    if (awaitOrCancel(fut, remaining, fetchdef)) {
      abandon(fut, late);
      throw ctx->makeError("request_aborted", "request aborted");
    }
    if (fut.wait_for(std::chrono::milliseconds(0)) == std::future_status::timeout) {
      abandon(fut, late);
      throw timeout(ctx, deadline);
    }
    if (deadline < arrived->load() - start) {
      abandon(fut, late);
      throw timeout(ctx, deadline);
    }
    apart.keep();
    return fut.get();
  }

  struct Late {
    std::mutex mu;
    bool gone = false;
  };

  // The caller gives up on the attempt: an answer already landed is let go
  // here, and one still to come by the worker.
  static void abandon(std::future<Value>& fut, const std::shared_ptr<Late>& late) {
    std::lock_guard<std::mutex> hold(late->mu);
    late->gone = true;
    if (fut.wait_for(std::chrono::milliseconds(0)) != std::future_status::ready) return;
    try {
      util::cancelBody(fut.get());
    } catch (...) {
    }
  }

  // Waits for the worker up to ms, or until the caller cancels; true when
  // the caller did.
  static bool awaitOrCancel(std::future<Value>& fut, long long ms, const Value& fetchdef) {
    if (!getp(fetchdef, "signal").is_injector()) {
      fut.wait_for(std::chrono::milliseconds(ms));
      return false;
    }
    auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(ms);
    while (std::chrono::steady_clock::now() < end) {
      if (fopt::fcancelled(fetchdef)) return true;
      if (fut.wait_for(std::chrono::milliseconds(10)) == std::future_status::ready) return false;
    }
    return fopt::fcancelled(fetchdef);
  }

  SdkErrorPtr timeout(CtxPtr ctx, int deadline) {
    track(deadline);
    return ctx->makeError("timeout",
        "Request exceeded timeout of " + std::to_string(deadline) + "ms");
  }

  void track(int deadline) {
    std::lock_guard<std::mutex> hold(lock);
    count++;
    ms = deadline;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_TIMEOUT_HPP
