// ProjectName SDK — retry feature (mirrors java feature/RetryFeature.java).
// Retries transient failures with exponential backoff + jitter; wraps the
// active transport so one op call may make several attempts.

#ifndef SDK_FEATURE_RETRY_HPP
#define SDK_FEATURE_RETRY_HPP

#include <cmath>
#include <cstdint>
#include <mutex>
#include <set>
#include <string>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"
#include "../utility/transfer.hpp"

namespace sdk {

class RetryFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();
  // The jitter's seed and the activity tracking change under the lock.
  long long jseed = 1;
  int attempts = 0;
  Value retries = vlist();

  RetryFeature() : BaseFeature("retry", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
    if (!active) return;

    auto inner = ctx->utility->fetcher;
    ctx->utility->fetcher = [this, inner](CtxPtr ctx2, const std::string& url,
                                          const Value& fetchdef) -> Value {
      return withRetry(ctx2, url, fetchdef, inner);
    };
  }

private:
  Value withRetry(CtxPtr ctx, const std::string& url, const Value& fetchdef,
                  std::function<Value(CtxPtr, const std::string&, const Value&)> inner) {
    int max = fopt::foptInt(options, "retries", 2);
    int minDelay = fopt::foptInt(options, "minDelay", 50);
    int maxDelay = fopt::foptInt(options, "maxDelay", 2000);
    double factor = fopt::foptNum(options, "factor", 2);

    // A stream body is sent again only from its reopen, and only where the
    // method may be repeated; nothing buffers it to make it so.
    bool streamed = getp(fetchdef, "body").is_injector();
    Value reopen = getp(fetchdef, "reopen");

    int attempt = 0;
    Value def = fetchdef;
    while (true) {
      Value res = Value::undef();
      SdkErrorPtr err;
      try {
        res = inner(ctx, url, def);
      } catch (const SdkErrorPtr& e) {
        err = e;
      }

      if (fopt::fcancelled(fetchdef) || !retryable(res, err) || attempt >= max ||
          (streamed && !util::transferIdempotent(ctx, fetchdef))) {
        if (err) throw err;
        return res;
      }
      if (streamed && !reopen.is_injector()) {
        SdkErrorPtr failed = spent(ctx, res, err);
        util::cancelBody(res);
        throw failed;
      }

      int wait = backoff(res, attempt, minDelay, maxDelay, factor);
      track(ctx, attempt + 1, res, err, wait);
      util::cancelBody(res);
      sleep(ctx, fetchdef, wait);
      attempt++;

      if (streamed) {
        def = vmap();
        for (const auto& kv : *fetchdef.as_map()) map_put(def, kv.first, kv.second);
        map_put(def, "body", util::callValue(reopen, Value::undef()));
      }
    }
  }

  static SdkErrorPtr spent(const CtxPtr& ctx, const Value& res, const SdkErrorPtr& err) {
    int status = fopt::fresStatus(res);
    std::string failed = err ? err->getMessage()
      : 0 <= status ? "status " + std::to_string(status) : std::string("no response");
    SdkErrorPtr out = ctx->makeError("binary_source_spent", "The request failed (" + failed +
      ") and is not retried: its body is a stream, which cannot be sent again.");
    if (err) {
      out->cause = err;
    } else {
      out->cause = std::make_shared<SdkError>("request_status", failed, nullptr);
      out->cause->status = status;
    }
    return out;
  }

  // The SDK's own refusals: another attempt would be refused the same way.
  static bool refused(const std::string& code) {
    static const std::set<std::string> codes = {
      "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
      "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_no_transport",
      "fetch_test_block", "hmac_body", "hmac_credential", "hmac_digest", "hmac_secret",
      "request_aborted"};
    return 0 < codes.count(code);
  }

  bool retryable(const Value& res, const SdkErrorPtr& err) {
    if (err) return !refused(err->code);
    if (is_nullish(res)) return true;
    int status = fopt::fresStatus(res);
    if (status < 0) return false;
    Value statuses = fopt::foptList(options, "statuses");
    if (!statuses.is_list()) {
      statuses = vlist({Value(408), Value(425), Value(429), Value(500), Value(502), Value(503), Value(504)});
    }
    for (const auto& s : *statuses.as_list()) {
      if (s.is_number() && static_cast<int>(s.as_int()) == status) return true;
    }
    return false;
  }

  int backoff(const Value& res, int attempt, int minDelay, int maxDelay, double factor) {
    int ra = retryAfter(res);
    if (ra >= 0) return std::min(ra, maxDelay);
    double base = minDelay * std::pow(factor, attempt);
    int jitter = 0;
    if (fopt::foptBool(options, "jitter", true) && minDelay > 0) {
      jitter = (int)(nextRand() % (unsigned long long)minDelay);
    }
    int wait = (int)base + jitter;
    return std::min(wait, maxDelay);
  }

  int retryAfter(const Value& res) {
    return retryAfterMs(fopt::fresHeader(res, "retry-after"), fopt::foptNow(Value::undef())());
  }

public:
  // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else -1.
  static int retryAfterMs(const std::string& value, long long now) {
    size_t b = value.find_first_not_of(" \t");
    size_t e = value.find_last_not_of(" \t");
    std::string s = b == std::string::npos ? "" : value.substr(b, e - b + 1);
    auto num = [&s](size_t from, size_t to) -> long long {
      long long n = 0;
      for (size_t i = from; i < to; i++) {
        if (s[i] < '0' || s[i] > '9') return -1;
        if (n < 1000000000000LL) n = n * 10 + (s[i] - '0');
      }
      return n;
    };
    if (!s.empty() && num(0, s.size()) >= 0) {
      long long ms = num(0, s.size()) * 1000;
      return ms > INT32_MAX ? INT32_MAX : (int) ms;
    }
    static const std::string months = "JanFebMarAprMayJunJulAugSepOctNovDec";
    static const std::string days = " Mon Tue Wed Thu Fri Sat Sun ";
    if (s.size() != 29 || s.compare(3, 2, ", ") != 0 || s[7] != ' ' || s[11] != ' ' ||
        s[16] != ' ' || s[19] != ':' || s[22] != ':' || s.compare(25, 4, " GMT") != 0 ||
        days.find(" " + s.substr(0, 3) + " ") == std::string::npos) {
      return -1;
    }
    size_t mi = months.find(s.substr(8, 3));
    long long day = num(5, 7), year = num(12, 16), hour = num(17, 19), min = num(20, 22),
              sec = num(23, 25);
    if (mi == std::string::npos || mi % 3 != 0 || day < 1 || day > 31 || year < 0 || hour < 0 ||
        hour > 23 || min < 0 || min > 59 || sec < 0 || sec > 60) {
      return -1;
    }
    long long m = (long long) mi / 3 + 1;
    long long y = m <= 2 ? year - 1 : year;
    long long era = (y >= 0 ? y : y - 399) / 400;
    long long yoe = y - era * 400;
    long long doy = (153 * ((m + 9) % 12) + 2) / 5 + day - 1;
    long long doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    long long at = ((((era * 146097 + doe - 719468) * 24 + hour) * 60 + min) * 60 + sec) * 1000;
    long long wait = at > now ? at - now : 0;
    return wait > INT32_MAX ? INT32_MAX : (int) wait;
  }

private:
  void sleep(CtxPtr ctx, const Value& fetchdef, int ms) {
    if (fopt::fwait(options, fetchdef, ms)) {
      throw ctx->makeError("request_aborted", "request aborted");
    }
  }

  std::mutex lock;

  unsigned long long nextRand() {
    std::lock_guard<std::mutex> hold(lock);
    jseed = (jseed * 1103515245LL + 12345LL) & 0x7fffffffLL;
    return (unsigned long long)jseed;
  }

  void track(const CtxPtr& ctx, int attempt, const Value& res, const SdkErrorPtr& err, int wait) {
    Value entry = vmap();
    map_put(entry, "attempt", Value(attempt));
    map_put(entry, "wait", Value(wait));
    int status = fopt::fresStatus(res);
    if (status >= 0) map_put(entry, "status", Value(status));
    if (err) map_put(entry, "error", ctx->utility->clean(ctx, Value(err->getMessage())));

    int max = std::max(0, fopt::foptInt(options, "max", 1000));
    std::lock_guard<std::mutex> hold(lock);
    attempts++;
    retries.as_list()->push_back(entry);
    while (max < (int) retries.as_list()->size()) {
      retries.as_list()->erase(retries.as_list()->begin());
    }
  }
};

} // namespace sdk

#endif // SDK_FEATURE_RETRY_HPP
