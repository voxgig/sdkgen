// ProjectName SDK — shared feature option readers (mirrors java
// feature/FeatureOptions.java). Feature options arrive as struct Value
// maps; injectable clocks (now/sleep) arrive as struct function Values so
// tests can drive timing-based features deterministically.

#ifndef SDK_FEATURE_OPTIONS_HPP
#define SDK_FEATURE_OPTIONS_HPP

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdio>
#include <functional>
#include <initializer_list>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace fopt {

inline bool foptBool(const Value& options, const std::string& key, bool def) {
  Value v = getp(options, key);
  return v.is_bool() ? v.as_bool() : def;
}

inline int foptInt(const Value& options, const std::string& key, int def) {
  Value v = getp(options, key);
  return v.is_number() ? static_cast<int>(v.as_int()) : def;
}

inline long long foptLong(const Value& options, const std::string& key, long long def) {
  Value v = getp(options, key);
  return v.is_number() ? static_cast<long long>(v.as_int()) : def;
}

inline double foptNum(const Value& options, const std::string& key, double def) {
  Value v = getp(options, key);
  return v.is_number() ? v.as_double() : def;
}

inline std::string foptStr(const Value& options, const std::string& key, const std::string& def) {
  Value v = getp(options, key);
  return (v.is_string() && !v.as_string().empty()) ? v.as_string() : def;
}

inline Value foptMap(const Value& options, const std::string& key) {
  Value v = getp(options, key);
  return v.is_map() ? v : Value::undef();
}

inline Value foptList(const Value& options, const std::string& key) {
  Value v = getp(options, key);
  return v.is_list() ? v : Value::undef();
}

inline std::vector<std::string> foptStrList(const Value& options, const std::string& key) {
  std::vector<std::string> out;
  Value raw = foptList(options, key);
  if (raw.is_list()) {
    for (const auto& v : *raw.as_list()) {
      if (v.is_string()) out.push_back(v.as_string());
    }
  }
  return out;
}

using SleepFn = std::function<void(int)>;
using NowFn = std::function<long long()>;

// The injectable sleep: option "sleep" is a struct func taking [ms].
inline SleepFn foptSleep(const Value& options) {
  Value v = getp(options, "sleep");
  if (v.is_injector()) {
    Value fn = v;
    return [fn](int ms) {
      vs::Injection inj(Value::undef(), Value::undef());
      fn.as_injector()(inj, vlist({Value(ms)}), std::string(""), Value::undef());
    };
  }
  return [](int ms) {
    if (ms > 0) std::this_thread::sleep_for(std::chrono::milliseconds(ms));
  };
}

// Sleeps as foptSleep does, polling fetchdef's signal; true once it is
// cancelled.
inline bool fwait(const Value& options, const Value& fetchdef, int ms) {
  Value signal = getp(fetchdef, "signal");
  if (signalCancelled(signal)) return true;
  if (ms <= 0) return false;
  if (getp(options, "sleep").is_injector() || !signal.is_injector()) {
    foptSleep(options)(ms);
  } else {
    auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(ms);
    while (!signalCancelled(signal)) {
      auto now = std::chrono::steady_clock::now();
      if (now >= end) break;
      std::this_thread::sleep_for(std::min<std::chrono::steady_clock::duration>(
          end - now, std::chrono::milliseconds(10)));
    }
  }
  return signalCancelled(signal);
}

inline bool fcancelled(const Value& fetchdef) { return signalCancelled(getp(fetchdef, "signal")); }

// The injectable clock: option "now" is a struct func returning ms.
inline NowFn foptNow(const Value& options) {
  Value v = getp(options, "now");
  if (v.is_injector()) {
    Value fn = v;
    return [fn]() -> long long {
      vs::Injection inj(Value::undef(), Value::undef());
      Value r = fn.as_injector()(inj, vlist(), std::string(""), Value::undef());
      return r.is_number() ? static_cast<long long>(r.as_int()) : 0;
    };
  }
  return []() -> long long {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
  };
}

// Header helpers (case-insensitive), operating on struct Value maps.
inline Value fheaderGet(const Value& headers, const std::string& name) {
  if (!headers.is_map()) return Value::undef();
  std::string lname = name;
  for (auto& c : lname) c = ascii::lower(c);
  for (const auto& kv : *headers.as_map()) {
    std::string k = kv.first;
    for (auto& c : k) c = ascii::lower(c);
    if (k == lname) return kv.second;
  }
  return Value::undef();
}

inline bool fheaderHas(const Value& headers, const std::string& name) {
  return !fheaderGet(headers, name).is_undef();
}

inline void fheaderSetDefault(const Value& headers, const std::string& name,
                              const std::string& value) {
  if (!headers.is_map()) return;
  if (fheaderHas(headers, name)) return;
  map_put(headers, name, Value(value));
}

// Names headers a feature wrote anew for this call: the cache leaves them out
// of its key.
inline void fpercall(const CtxPtr& ctx, std::initializer_list<std::string> names) {
  Value& all = ctx->out.extra["percall"];
  if (!all.is_list()) all = vlist();
  for (const auto& name : names) all.as_list()->push_back(Value(name));
}

inline int fresStatus(const Value& res) {
  if (!res.is_map()) return -1;
  Value s = getp(res, "status");
  return s.is_number() ? static_cast<int>(s.as_int()) : -1;
}

inline std::string fresHeader(const Value& res, const std::string& name) {
  if (!res.is_map()) return "";
  Value headers = getp(res, "headers");
  if (!headers.is_map()) return "";
  Value v = fheaderGet(headers, name);
  return v.is_string() ? v.as_string() : "";
}

inline int fparseInt(const std::string& s, int def) {
  try {
    size_t pos = 0;
    std::string t = s;
    size_t a = t.find_first_not_of(" \t");
    if (a != std::string::npos) t = t.substr(a);
    int r = std::stoi(t, &pos);
    return r;
  } catch (...) {
    return def;
  }
}

// The system's random source, as hex digits, never all zeros: a seed of the
// SDK's own would start every client with the same ids. The clocks and a count
// are mixed in, since with an old MinGW each random_device repeats the last.
inline std::string frandomHex(std::size_t bytes) {
  static std::atomic<unsigned> drawn{0};
  const long long wall = std::chrono::system_clock::now().time_since_epoch().count();
  const long long tick = std::chrono::steady_clock::now().time_since_epoch().count();
  std::seed_seq apart{++drawn, static_cast<unsigned>(wall), static_cast<unsigned>(wall >> 32),
                      static_cast<unsigned>(tick), static_cast<unsigned>(tick >> 32)};
  std::mt19937 mix(apart);
  std::random_device rd;
  std::string out;
  while (out.empty() || std::string::npos == out.find_first_not_of('0')) {
    out.clear();
    for (std::size_t i = 0; i < bytes; i++) {
      char buf[3];
      std::snprintf(buf, sizeof(buf), "%02x", static_cast<unsigned>((rd() ^ mix()) & 0xff));
      out += buf;
    }
  }
  return out;
}

} // namespace fopt
} // namespace sdk

#endif // SDK_FEATURE_OPTIONS_HPP
