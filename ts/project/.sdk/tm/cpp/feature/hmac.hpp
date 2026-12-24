// ProjectName SDK — hmac feature (mirrors ts feature/hmac/HmacFeature.ts).
// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.

#ifndef SDK_FEATURE_HMAC_HPP
#define SDK_FEATURE_HMAC_HPP

#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <mutex>
#include <random>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "../utility/clean.hpp"
#include "../utility/make_options.hpp"
#include "../utility/media.hpp"
#include "../utility/option.hpp"
#include "base.hpp"
#include "hmac/HmacCrypto.hpp"
#include "options.hpp"

namespace sdk {

class HmacFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Activity tracking (mirrors the ts client._hmac record).
  std::atomic<int> signedCount{0};
  std::atomic<int> refusedCount{0};

  HmacFeature() : BaseFeature("hmac", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
    if (!active) return;

    format_ = signingFormat(ctx);
    if (format_.is_undef()) return;

    // The signature's header is masked by its name, as a credential header is.
    std::string header = text(format_, "header");
    if (!util::cleanKey(ctx, Value(header)) && ctx->cleancfg.is_map()) {
      Value keys = getp(ctx->cleancfg, "keys");
      if (keys.is_list()) {
        std::string norm;
        for (char c : header) {
          if ('-' != c && '_' != c) norm += static_cast<char>(std::tolower((unsigned char)c));
        }
        std::unique_lock<std::shared_mutex> guard(cleanRegistryLock());
        keys.as_list()->push_back(Value(norm));
      }
    }

    auto inner = ctx->utility->fetcher;
    ctx->utility->fetcher = [this, inner](CtxPtr ctx2, const std::string& url,
                                          const Value& fetchdef) -> Value {
      return inner(ctx2, url, sign(ctx2, url, fetchdef));
    };
    if (ctx->client) {
      ctx->client->signer = [this](CtxPtr ctx2, const std::string& url, const Value& fetchdef) {
        return sign(ctx2, url, fetchdef);
      };
    }
  }

  // HMAC-SHA256: the one digest the vendored crypto carries.
  static std::string hmac(const std::string& key, const std::string& data) {
    return hmaccrypto::frombytes(hmaccrypto::hmacsha256(hmaccrypto::tobytes(key),
                                                        hmaccrypto::tobytes(data)));
  }

  // The hmac scheme of the client's set; none where it signs with none.
  static Value signingScheme(const CtxPtr& ctx) {
    Value schemes = getp(util::authSet(ctx), "scheme");
    if (schemes.is_list()) {
      for (const Value& scheme : *schemes.as_list()) {
        if ("hmac" == as_str(getp(scheme, "kind"))) return scheme;
      }
    }
    return Value::undef();
  }

  // The signing scheme's format, as the signer holds it.
  static Value signingFormat(const CtxPtr& ctx) {
    Value format = getp(signingScheme(ctx), "hmac");
    return format.is_map() ? format : Value::undef();
  }

private:
  Value format_ = Value::undef();

  // The path of the option a slot of the scheme reads.
  static std::string slotPath(const Value& scheme, const std::string& slot) {
    std::string id = util::slotId(scheme, slot);
    return util::optionPath(id.empty() ? slot : id);
  }

  Value sign(CtxPtr ctx, const std::string& url, const Value& fetchdef) {
    const Value& format = format_;
    bool testmode = is_true(util::option(ctx, util::DERIVED().testmode));

    Value scheme = signingScheme(ctx);
    std::string idpath = slotPath(scheme, "id");
    std::string secretpath = slotPath(scheme, "secret");
    // Each read as the secrets feature resolved it, where it is on.
    std::string id = as_str(util::heldOption(ctx, util::slotId(scheme, "id")));
    std::string secret = as_str(util::heldOption(ctx, util::slotId(scheme, "secret")));
    if (id.empty() || secret.empty()) {
      if (testmode) return fetchdef;
      refuse(ctx, "hmac_credential",
             "the hmac scheme signs with the " + idpath + " and " + secretpath +
                 " options, and " + (id.empty() ? idpath : secretpath) + " is not set");
    }

    std::string digest = util::uncarriedDigest(scheme);
    if (!digest.empty()) {
      std::string sdkname = as_str(Struct::getpath(ctx->config, {"main", "name"}), "SDK");
      refuse(ctx, "hmac_digest", util::digestRefusal(sdkname, text(scheme, "name"), digest));
    }

    std::string decode = text(format, "decode");
    std::string key;
    if (!keyBytes(secret, decode, key)) {
      refuse(ctx, "hmac_secret", "the " + secretpath + " option is not " + decode);
    }

    std::vector<std::string> signParts = parts(format, "sign");
    std::vector<std::string> valueParts = parts(format, "value");
    bool hashed = has(signParts, "bodyhash") || has(valueParts, "bodyhash");
    std::string body;
    if (hashed) {
      std::string kind = bodyBytes(ctx, fetchdef, body);
      if (!kind.empty()) {
        refuse(ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a " + kind +
                                     " body cannot be hashed without buffering it");
      }
    }

    std::string host, path, search;
    splitUrl(url, host, path, search);

    Value nonceSeam = testmode ? util::option(ctx, util::OPTION("system.nonce")) : Value::undef();
    std::string nonce = nonceSeam.is_string() ? nonceSeam.as_string()
                                              : encode(randomBytes(nonceSize(format)),
                                                       text(getp(format, "nonce"), "output"));
    Value nowSeam = testmode ? util::option(ctx, util::OPTION("system.now")) : Value::undef();
    long long ms = nowSeam.is_number() ? static_cast<long long>(nowSeam.as_double() * 1000)
                                       : fopt::foptNow(Value::undef())();

    std::vector<std::pair<std::string, std::string>> values = {
        {"method", upper(as_str(getp(fetchdef, "method"), "GET"))},
        {"path", "path+query" == text(format, "path") ? path + search : path},
        {"query", search.empty() ? "" : search.substr(1)},
        {"host", host},
        // No transport here adds a type of its own, so the header given is the type sent.
        {"contenttype", util::headerValue(getp(fetchdef, "headers"), "content-type")},
        {"nonce", nonce},
        {"timestamp", stamp(ms, text(format, "time"))},
        {"bodyhash", hashed ? encode(hmaccrypto::frombytes(hmaccrypto::sha256(
                                         hmaccrypto::tobytes(body))),
                                     text(getp(format, "body"), "output"))
                            : ""},
        {"id", id},
    };
    values.push_back({"signature", encode(hmac(key, fill(signParts, values)),
                                          text(format, "output"))});

    signedCount++;
    return withHeader(fetchdef, text(format, "header"), fill(valueParts, values));
  }

  [[noreturn]] void refuse(CtxPtr ctx, const std::string& code, const std::string& why) {
    refusedCount++;
    SdkErrorPtr err = ctx->makeError(code, why);
    util::cleanError(ctx, err);
    throw err;
  }

  static std::string text(const Value& v, const std::string& key) {
    return as_str(getp(v, key));
  }

  static std::vector<std::string> parts(const Value& format, const std::string& key) {
    std::vector<std::string> out;
    Value list = getp(format, key);
    if (!list.is_list()) return out;
    for (const auto& p : *list.as_list()) out.push_back(p.is_string() ? p.as_string() : "");
    return out;
  }

  static bool has(const std::vector<std::string>& list, const std::string& name) {
    for (const auto& p : list) {
      if (p == name) return true;
    }
    return false;
  }

  static std::string fill(const std::vector<std::string>& parts,
                          const std::vector<std::pair<std::string, std::string>>& values) {
    std::string out;
    for (size_t i = 0; i < parts.size(); i++) {
      if (0 == i % 2) {
        out += parts[i];
        continue;
      }
      for (const auto& kv : values) {
        if (kv.first == parts[i]) out += kv.second;
      }
    }
    return out;
  }

  static std::string upper(std::string s) {
    for (auto& c : s) c = static_cast<char>(std::toupper((unsigned char)c));
    return s;
  }

  static size_t nonceSize(const Value& format) {
    Value n = Struct::getpath(format, {"nonce", "bytes"});
    return n.is_number() && 1 <= n.as_double() ? static_cast<size_t>(n.as_double()) : 16;
  }

  static std::string randomBytes(size_t n) {
    static std::mutex mu;
    static std::random_device rd;
    std::lock_guard<std::mutex> lk(mu);
    std::string out(n, '\0');
    for (auto& c : out) c = static_cast<char>(rd() & 0xff);
    return out;
  }

  // The bytes the transport sends into `out`; else the kind of a body it would
  // have to buffer: a stream the transport reads while sending, or multipart.
  static std::string bodyBytes(CtxPtr ctx, const Value& fetchdef, std::string& out) {
    Value body = getp(fetchdef, "body");
    if (body.is_injector()) return "stream";
    std::string type = util::headerValue(getp(fetchdef, "headers"), "content-type");
    if ("multipart" == as_str(Struct::getpath(ctx->point, {"body", "kind"})) ||
        0 == upper(type).rfind("MULTIPART/", 0)) {
      return "multipart";
    }
    out = is_nullish(body) ? "" : body.is_string() ? body.as_string() : Struct::jsonify(body);
    return "";
  }

  static bool keyBytes(const std::string& secret, const std::string& decode, std::string& out) {
    if ("hex" == decode) {
      if (secret.empty() || 0 != secret.size() % 2) return false;
      out.clear();
      for (size_t i = 0; i < secret.size(); i += 2) {
        if (!std::isxdigit((unsigned char)secret[i]) ||
            !std::isxdigit((unsigned char)secret[i + 1])) {
          return false;
        }
        out += static_cast<char>(std::stoi(secret.substr(i, 2), nullptr, 16));
      }
      return true;
    }
    if ("base64" == decode) return unbase64(secret, out);
    out = secret;
    return true;
  }

  // As lenient as atob: padding may be left off, never misplaced.
  static bool unbase64(const std::string& text, std::string& out) {
    static const std::string B64 =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t end = text.find_last_not_of('=');
    std::string raw = std::string::npos == end ? "" : text.substr(0, end + 1);
    if (1 == raw.size() % 4 || 2 < text.size() - raw.size()) return false;
    out.clear();
    uint32_t acc = 0;
    int bits = 0;
    for (char c : raw) {
      size_t at = B64.find(c);
      if (std::string::npos == at) return false;
      acc = (acc << 6) | static_cast<uint32_t>(at);
      bits += 6;
      if (8 <= bits) {
        bits -= 8;
        out += static_cast<char>((acc >> bits) & 0xff);
      }
    }
    return true;
  }

  static std::string encode(const std::string& bytes, const std::string& output) {
    if ("hex" == output) return hmaccrypto::hex(hmaccrypto::tobytes(bytes));
    std::string b64 = util::cleanBase64(bytes);
    if ("base64url" != output) return b64;
    for (auto& c : b64) c = '+' == c ? '-' : '/' == c ? '_' : c;
    size_t end = b64.find_last_not_of('=');
    return std::string::npos == end ? "" : b64.substr(0, end + 1);
  }

  static std::string stamp(long long ms, const std::string& time) {
    if ("unixms" == time) return std::to_string(ms);
    if ("iso" == time) return iso(ms);
    return std::to_string(floordiv(ms, 1000));
  }

  static long long floordiv(long long a, long long b) {
    long long q = a / b;
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q;
  }

  // The instant as JavaScript's toISOString writes it, in UTC.
  static std::string iso(long long ms) {
    long long days = floordiv(ms, 86400000);
    long long rem = ms - days * 86400000;
    long long z = days + 719468;
    long long era = floordiv(z, 146097);
    long long doe = z - era * 146097;
    long long yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    long long doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    long long mp = (5 * doy + 2) / 153;
    long long day = doy - (153 * mp + 2) / 5 + 1;
    long long month = mp < 10 ? mp + 3 : mp - 9;
    long long year = yoe + era * 400 + (month <= 2 ? 1 : 0);
    char buf[96];
    std::snprintf(buf, sizeof(buf), "%04lld-%02lld-%02lldT%02lld:%02lld:%02lld.%03lldZ", year,
                  month, day, rem / 3600000, rem / 60000 % 60, rem / 1000 % 60, rem % 1000);
    return buf;
  }

  // The request's host, path and query, the query with its `?`; a bare path has no host.
  static void splitUrl(std::string url, std::string& host, std::string& path,
                       std::string& search) {
    url = url.substr(0, url.find('#'));
    std::string rest = url;
    host.clear();
    size_t scheme = url.find("://");
    if (std::string::npos != scheme) {
      std::string after = url.substr(scheme + 3);
      size_t end = after.find_first_of("/?");
      if (std::string::npos == end) end = after.size();
      host = after.substr(0, end);
      rest = after.substr(end);
    }
    size_t q = rest.find('?');
    path = rest.substr(0, q);
    search = std::string::npos == q ? "" : rest.substr(q);
    if (path.empty()) path = "/";
    if ("?" == search) search.clear();
  }

  // A copy, so the signature never lands in the spec a later attempt starts from.
  static Value withHeader(const Value& fetchdef, const std::string& name,
                          const std::string& value) {
    Value out = vmap();
    if (fetchdef.is_map()) {
      for (const auto& kv : *fetchdef.as_map()) map_put(out, kv.first, kv.second);
    }
    Value headers = vmap();
    Value given = getp(fetchdef, "headers");
    if (given.is_map()) {
      for (const auto& kv : *given.as_map()) {
        std::string lk = kv.first;
        for (auto& c : lk) c = static_cast<char>(std::tolower((unsigned char)c));
        if (lk != name) map_put(headers, kv.first, kv.second);
      }
    }
    map_put(headers, name, Value(value));
    map_put(out, "headers", headers);
    return out;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_HMAC_HPP
