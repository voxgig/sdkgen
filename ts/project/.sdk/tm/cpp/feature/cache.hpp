// ProjectName SDK — cache feature (mirrors java feature/CacheFeature.java).
// Response caching for safe (read) requests, per client: see the features
// reference for the key, the write invalidation and the Cache-Control rules.
// No HMAC in std: SipHash-2-4 under a random per-client key separates header
// sets within one store without holding a header value. It is not a
// cryptographic commitment.

#ifndef SDK_FEATURE_CACHE_HPP
#define SDK_FEATURE_CACHE_HPP

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <exception>
#include <map>
#include <memory>
#include <mutex>
#include <random>
#include <string>
#include <utility>
#include <vector>

#include "../core/types.hpp"
#include "../utility/origin.hpp"
#include "../utility/pipeline.hpp"
#include "../utility/prepare_headers.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class CacheFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Activity tracking (mirrors the ts client._cache record), changed under
  // the lock with the store and its order.
  int hit = 0;
  int miss = 0;
  int bypass = 0;
  // The sizes of the store's entries together.
  size_t size = 0;

  CacheFeature() : BaseFeature("cache", "0.0.1", true) {}

  static uint64_t le64(const uint8_t* p) {
    uint64_t v = 0;
    for (int i = 7; i >= 0; i--) v = (v << 8) | p[i];
    return v;
  }

  static uint64_t rotl(uint64_t x, int b) { return (x << b) | (x >> (64 - b)); }

  static void sipround(uint64_t& v0, uint64_t& v1, uint64_t& v2, uint64_t& v3) {
    v0 += v1; v1 = rotl(v1, 13); v1 ^= v0; v0 = rotl(v0, 32);
    v2 += v3; v3 = rotl(v3, 16); v3 ^= v2;
    v0 += v3; v3 = rotl(v3, 21); v3 ^= v0;
    v2 += v1; v1 = rotl(v1, 17); v1 ^= v2; v2 = rotl(v2, 32);
  }

  static uint64_t siphash24(const uint8_t key[16], const std::string& in) {
    const uint8_t* p = reinterpret_cast<const uint8_t*>(in.data());
    size_t len = in.size();
    uint64_t k0 = le64(key), k1 = le64(key + 8);
    uint64_t v0 = 0x736f6d6570736575ULL ^ k0, v1 = 0x646f72616e646f6dULL ^ k1;
    uint64_t v2 = 0x6c7967656e657261ULL ^ k0, v3 = 0x7465646279746573ULL ^ k1;
    size_t full = len - (len % 8);
    for (size_t i = 0; i < full; i += 8) {
      uint64_t m = le64(p + i);
      v3 ^= m;
      sipround(v0, v1, v2, v3);
      sipround(v0, v1, v2, v3);
      v0 ^= m;
    }
    uint64_t b = static_cast<uint64_t>(len) << 56;
    for (size_t i = 0; i < len % 8; i++) b |= static_cast<uint64_t>(p[full + i]) << (8 * i);
    v3 ^= b;
    sipround(v0, v1, v2, v3);
    sipround(v0, v1, v2, v3);
    v0 ^= b;
    v2 ^= 0xff;
    for (int i = 0; i < 4; i++) sipround(v0, v1, v2, v3);
    return v0 ^ v1 ^ v2 ^ v3;
  }

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
    if (!active) return;

    store.clear();
    order.clear();
    size = 0;
    std::random_device rd;
    for (auto& b : secret) b = static_cast<uint8_t>(rd() & 0xff);

    auto inner = ctx->utility->fetcher;
    ctx->utility->fetcher = [this, inner](CtxPtr ctx2, const std::string& url,
                                          const Value& fetchdef) -> Value {
      // A request to another origin is not the API's to keep.
      if (util::bareOf(ctx2, url, fetchdef)) return inner(ctx2, url, fetchdef);
      return through(ctx2, url, fetchdef, inner);
    };
  }

private:
  struct CacheSnapshot {
    std::string url;
    int status = 0;
    std::string statusText = "";
    Value headers = vmap();
    Value text = Value::undef();
    bool empty = false;
    // Whether the body is these values rather than the text.
    bool valued = false;
    Value data = Value::undef();
  };

  struct CacheEntry {
    long long expiry = 0;
    std::string scope;
    size_t size = 0;
    std::shared_ptr<const CacheSnapshot> snapshot;
  };

  std::mutex lock;
  std::map<std::string, CacheEntry> store;
  std::vector<std::string> order;
  uint8_t secret[16] = {0};

  static std::string upper(std::string s) {
    for (auto& c : s) c = ascii::upper(c);
    return s;
  }

  Value through(CtxPtr ctx, const std::string& url, const Value& fetchdef,
                std::function<Value(CtxPtr, const std::string&, const Value&)> inner) {
    std::string method = "GET";
    Value m = getp(fetchdef, "method");
    if (m.is_string() && !m.as_string().empty()) {
      method = upper(m.as_string());
    }

    std::vector<std::string> methods = fopt::foptStrList(options, "methods");
    if (!fopt::foptList(options, "methods").is_list()) {
      methods = {"GET"};
    }
    bool cacheable = false;
    for (const auto& cm : methods) {
      if (upper(cm) == method) {
        cacheable = true;
        break;
      }
    }
    if (!cacheable) {
      if (method == "GET" || method == "HEAD") {
        return inner(ctx, url, fetchdef);
      }
      struct Invalidate {
        CacheFeature* self;
        const std::string& url;
        ~Invalidate() { self->invalidate(url); }
      } after{this, url};
      return inner(ctx, url, fetchdef);
    }

    // A link to a file is good for a while, and may be good once: a stored one
    // would answer the call that asks for a fresh one.
    if (!is_nullish(getp(ctx->point, "links"))) {
      {
        std::lock_guard<std::mutex> hold(lock);
        bypass++;
      }
      return inner(ctx, url, fetchdef);
    }

    std::string key = method + " " + url + " " + digest(ctx, getp(fetchdef, "headers"));
    long long now = fopt::foptNow(options)();

    std::shared_ptr<const CacheSnapshot> found;
    {
      std::lock_guard<std::mutex> hold(lock);
      auto it = store.find(key);
      if (it != store.end() && it->second.expiry > now) {
        hit++;
        found = it->second.snapshot;
      } else {
        drop(key);
      }
    }
    if (found) return replay(*found, bodyOf(*found));

    Value res;
    try {
      res = inner(ctx, url, fetchdef);
    } catch (const SdkErrorPtr& err) {
      std::lock_guard<std::mutex> hold(lock);
      bypass++;
      throw err;
    }

    // No text where the store may hold no entry.
    double sizeMax = fopt::foptInt(options, "max", 256) < 1
                         ? -1 : fopt::foptNum(getp(options, "size"), "max", 33554432);
    long long ttl = 0;
    if (storable(res, sizeMax)) {
      ttl = lifetime(getp(res, "headers"), fopt::foptInt(options, "ttl", 5000));
    }
    if (ttl > 0) {
      Value given = Value::undef();
      try {
        if (Response::hasBody(res)) given = jsonOf(res);
      } catch (...) {
        // Not stored: the operation meets the failure.
        std::lock_guard<std::mutex> hold(lock);
        bypass++;
        return failing(res, std::current_exception());
      }
      auto snap = std::make_shared<CacheSnapshot>(snapshot(res));
      Value data = keep(*snap, given);
      CacheEntry entry;
      entry.expiry = now + ttl;
      entry.scope = urlScope(url);
      entry.size = sizeOf(*snap);
      entry.snapshot = snap;
      {
        std::lock_guard<std::mutex> hold(lock);
        if (sizeMax < static_cast<double>(entry.size)) {
          bypass++;
        } else {
          put(key, entry, sizeMax);
          miss++;
        }
      }
      return replay(*snap, data);
    }

    std::lock_guard<std::mutex> hold(lock);
    bypass++;
    return res;
  }

  static std::string lower(std::string s) {
    for (auto& c : s) c = ascii::lower(c);
    return s;
  }

  // A header that a feature writes anew for each call is no part of the request.
  std::string digest(const CtxPtr& ctx, const Value& headers) {
    std::vector<std::string> percall;
    auto named = ctx->out.extra.find("percall");
    if (named != ctx->out.extra.end() && named->second.is_list()) {
      for (const auto& name : *named->second.as_list()) percall.push_back(name.as_string());
    }
    std::vector<std::pair<std::string, std::string>> pairs;
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) {
        if (std::find(percall.begin(), percall.end(), kv.first) != percall.end()) continue;
        if (!is_nullish(kv.second)) pairs.emplace_back(lower(kv.first), util::headerText(kv.first, kv.second));
      }
    }
    std::sort(pairs.begin(), pairs.end());
    std::string text;
    for (const auto& p : pairs) text += p.first + ":" + p.second + "\n";
    char hex[17];
    std::snprintf(hex, sizeof(hex), "%016llx",
                  static_cast<unsigned long long>(siphash24(secret, text)));
    return std::string(hex);
  }

  void invalidate(const std::string& url) {
    std::string path = urlScope(url);
    std::string collection = urlParent(path);
    std::lock_guard<std::mutex> hold(lock);
    std::vector<std::string> dropped;
    for (const auto& kv : store) {
      if (under(kv.second.scope, path) || kv.second.scope == collection) dropped.push_back(kv.first);
    }
    for (const auto& key : dropped) drop(key);
  }

  // put and drop run under the lock. The oldest entries go first.
  void put(const std::string& key, const CacheEntry& entry, double sizeMax) {
    drop(key);
    int max = fopt::foptInt(options, "max", 256);
    while (!order.empty() &&
           ((int) store.size() >= max || sizeMax < static_cast<double>(size + entry.size))) {
      drop(std::string(order.front()));
    }
    store[key] = entry;
    order.push_back(key);
    size += entry.size;
  }

  void drop(const std::string& key) {
    auto it = store.find(key);
    if (it == store.end()) return;
    size -= it->second.size;
    store.erase(it);
    order.erase(std::remove(order.begin(), order.end(), key), order.end());
  }

  static std::string trim(const std::string& s) {
    size_t a = 0, b = s.size();
    while (a < b && ascii::space(s[a])) a++;
    while (b > a && ascii::space(s[b - 1])) b--;
    return s.substr(a, b - a);
  }

  // The configured ttl capped by the response's Cache-Control; zero when the
  // response may not be stored.
  static long long lifetime(const Value& headers, long long ttl) {
    std::string control;
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) {
        if (lower(kv.first) == "cache-control") control = lower(util::headerText(kv.first, kv.second));
      }
    }
    long long life = ttl;
    size_t start = 0;
    while (start <= control.size()) {
      size_t comma = control.find(',', start);
      std::string directive = trim(control.substr(start, comma == std::string::npos ? std::string::npos : comma - start));
      if (directive == "no-store" || directive == "private" || directive == "no-cache") return 0;
      if (directive.rfind("max-age", 0) == 0) {
        std::string value = trim(directive.substr(7));
        if (!value.empty() && value[0] == '=') {
          value = trim(value.substr(1));
          if (value.size() >= 2 && value.front() == '"' && value.back() == '"') value = value.substr(1, value.size() - 2);
          if (!value.empty() && value.size() < 16 &&
              std::all_of(value.begin(), value.end(), [](char c) { return ascii::digit(c); })) {
            life = std::min(life, std::stoll(value) * 1000);
          }
        }
      }
      if (comma == std::string::npos) break;
      start = comma + 1;
    }
    return life;
  }

  static std::string urlScope(const std::string& url) {
    std::string out = url.substr(0, url.find_first_of("?#"));
    while (!out.empty() && out.back() == '/') out.pop_back();
    return out;
  }

  static std::string urlParent(const std::string& scope) {
    size_t root = 0;
    size_t scheme = scope.find("://");
    if (scheme != std::string::npos) {
      root = scope.find('/', scheme + 3);
      if (root == std::string::npos) return scope;
    }
    size_t cut = scope.rfind('/');
    if (cut == std::string::npos || cut < root) cut = root;
    return scope.substr(0, cut);
  }

  static bool under(const std::string& scope, const std::string& prefix) {
    return scope == prefix || scope.rfind(prefix + "/", 0) == 0;
  }

  // A body the transport could not read as JSON passes through, for the operation to report.
  // A body that declares another type than JSON, or is too long, passes by unread.
  static bool storable(const Value& res, double sizeMax) {
    int status = fopt::fresStatus(res);
    Value unreadable = getp(res, "unreadable");
    Value text = getp(res, "body");
    return status >= 200 && status < 300 && !(unreadable.is_bool() && unreadable.as_bool()) &&
           json(res) && !(text.is_string() && sizeMax < static_cast<double>(text.as_string().size()));
  }

  static bool json(const Value& res) {
    Value headers = getp(res, "headers");
    if (!headers.is_map()) return true;
    for (const auto& kv : *headers.as_map()) {
      if (lowerOf(kv.first) != "content-type" || !kv.second.is_string()) continue;
      return std::string::npos == kv.second.as_string().find_first_not_of(" \t") ||
             util::isJsonMedia(kv.second);
    }
    return true;
  }

  static CacheSnapshot snapshot(const Value& res) {
    CacheSnapshot snap;
    snap.url = as_str(getp(res, "url"));
    snap.status = fopt::fresStatus(res);

    Value st = getp(res, "statusText");
    if (st.is_string()) snap.statusText = st.as_string();

    Value text = getp(res, "body");
    if (text.is_string()) snap.text = text;
    snap.empty = !Response::hasBody(res);

    if (snap.empty || !mapget(res, "json").is_injector()) util::cancelBody(res);

    Value headers = getp(res, "headers");
    if (headers.is_map()) {
      for (const auto& kv : *headers.as_map()) map_put(snap.headers, lower(kv.first), kv.second);
    }
    return snap;
  }

  static Value jsonOf(const Value& res) {
    Value jf = mapget(res, "json");
    if (!jf.is_injector()) return Value::undef();
    vs::Injection inj(Value::undef(), Value::undef());
    return jf.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
  }

  // The answer with a json that fails as its own did.
  static Value failing(const Value& res, std::exception_ptr failed) {
    Value out = vmap();
    for (const auto& kv : *res.as_map()) map_put(out, kv.first, kv.second);
    vs::Injector json = [failed](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
      std::rethrow_exception(failed);
    };
    map_put(out, "json", Value(json));
    return out;
  }

  // The body of this answer, once the snapshot has it too. It keeps the text
  // where reading it gives what the answer's json gave, else a copy of those
  // values.
  static Value keep(CacheSnapshot& snap, const Value& given) {
    if (snap.text.is_string()) {
      Value data = bodyOf(snap);
      if (same(data, given)) return data;
    }
    snap.valued = true;
    snap.data = Struct::clone(given);
    return bodyOf(snap);
  }

  // A body of one answer's own.
  static Value bodyOf(const CacheSnapshot& snap) {
    return snap.valued ? Struct::clone(snap.data) : util::parseJson(snap.text.as_string());
  }

  // Whether two bodies are the same in kind, in value and in order: a Value's
  // own equality takes a whole double for an integer. A function is the same
  // as nothing.
  static bool same(const Value& a, const Value& b) {
    if (a.storage.index() != b.storage.index() || a.is_func()) return false;
    if (a.is_double()) {
      double x = a.as_double(), y = b.as_double();
      return 0 == std::memcmp(&x, &y, sizeof(x));
    }
    if (a.is_list()) {
      const List& x = *a.as_list();
      const List& y = *b.as_list();
      return x.size() == y.size() && std::equal(x.begin(), x.end(), y.begin(), same);
    }
    if (a.is_map()) {
      const Map& x = *a.as_map();
      const Map& y = *b.as_map();
      return x.size() == y.size() &&
             std::equal(x.begin(), x.end(), y.begin(), [](const auto& v, const auto& w) {
               return v.first == w.first && same(v.second, w.second);
             });
    }
    return a == b;
  }

  static size_t sizeOf(const CacheSnapshot& snap) {
    size_t n = snap.text.is_string() ? snap.text.as_string().size() : 0;
    return snap.valued ? n + vs::jsonify(snap.data, 0).size() : n;
  }

  // replay builds a fresh transport-shaped response. Its body is the text the
  // transport read, or chunks when it read none, so a replay offers no text
  // the original did not.
  static Value replay(const CacheSnapshot& snap, const Value& data) {
    Value out = vmap();
    map_put(out, "status", Value(snap.status));
    map_put(out, "statusText", Value(snap.statusText));
    map_put(out, "body", snap.empty ? Value(nullptr) :
      snap.text.is_string() ? snap.text : vlist({ Value("not-used") }));
    map_put(out, "json", json_thunk(data));
    map_put(out, "headers", Struct::clone(snap.headers));
    if (!snap.url.empty()) map_put(out, "url", Value(snap.url));
    return out;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_CACHE_HPP
