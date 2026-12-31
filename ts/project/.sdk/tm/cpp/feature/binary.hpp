// ProjectName SDK - the binary feature (mirrors
// tm/ts/src/feature/binary/BinaryFeature.ts): ranges, conditional requests,
// verified downloads into memory or a plugin's sink, uploads from any
// source, progress and cancellation. Each call is one run of the entity's
// own operation. This SDK ships no transport: a body moves through the
// supplied system.fetch as the transport contract's reader functions, and
// cancellation is ctrl.signal, checked between chunks.

#ifndef SDK_FEATURE_BINARY_HPP
#define SDK_FEATURE_BINARY_HPP

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"
#include "../utility/transfer.hpp"
#include "binary/BinaryFeature.hpp"
#include "binary/BinarySession.hpp"

namespace sdk {

// Defined in core/config.hpp, which includes this header first.
inline std::vector<std::shared_ptr<void>> featurePlugins(const std::string& name);

namespace binaryfeature {

constexpr long long PROGRESS_INTERVAL = 100;

inline std::string lower(std::string s) {
  for (auto& c : s) c = ascii::lower(c);
  return s;
}

inline std::string trim(const std::string& s) {
  std::size_t a = s.find_first_not_of(" \t\r\n");
  if (std::string::npos == a) return "";
  std::size_t b = s.find_last_not_of(" \t\r\n");
  return s.substr(a, b - a + 1);
}

inline bool reservedStem(const std::string& base) {
  std::string stem = lower(base.substr(0, base.find('.')));
  if ("con" == stem || "prn" == stem || "aux" == stem || "nul" == stem) return true;
  return 4 == stem.size() && ("com" == stem.substr(0, 3) || "lpt" == stem.substr(0, 3)) &&
    ascii::digit(stem[3]);
}

// One UTF-8 character at s[i]: its length, 0 where the bytes are not UTF-8.
inline std::size_t utf8At(const std::string& s, std::size_t i, uint32_t& cp) {
  if (s.size() <= i) return 0;
  unsigned char c = static_cast<unsigned char>(s[i]);
  std::size_t len = c < 0x80 ? 1 : 0xC2 <= c && c < 0xE0 ? 2 : 0xE0 <= c && c < 0xF0 ? 3 :
    0xF0 <= c && c < 0xF5 ? 4 : 0;
  if (0 == len || s.size() - i < len) return 0;
  uint32_t v = 1 == len ? c : 2 == len ? c & 0x1F : 3 == len ? c & 0x0F : c & 0x07;
  for (std::size_t k = 1; k < len; k++) {
    unsigned char b = static_cast<unsigned char>(s[i + k]);
    if (0x80 != (b & 0xC0)) return 0;
    v = (v << 6) | (b & 0x3F);
  }
  if ((3 == len && (v < 0x800 || (0xD800 <= v && v <= 0xDFFF))) ||
      (4 == len && (v < 0x10000 || 0x10FFFF < v))) {
    return 0;
  }
  cp = v;
  return len;
}

// Unicode format characters (category Cf), the bidirectional and
// zero-width ones among them.
inline bool formatChar(uint32_t c) {
  return 0xAD == c || (0x600 <= c && c <= 0x605) || 0x61C == c || 0x6DD == c || 0x70F == c ||
    (0x890 <= c && c <= 0x891) || 0x8E2 == c || 0x180E == c || (0x200B <= c && c <= 0x200F) ||
    (0x202A <= c && c <= 0x202E) || (0x2060 <= c && c <= 0x2064) ||
    (0x2066 <= c && c <= 0x206F) || 0xFEFF == c || (0xFFF9 <= c && c <= 0xFFFB) ||
    0x110BD == c || 0x110CD == c || (0x13430 <= c && c <= 0x1343F) ||
    (0x1BCA0 <= c && c <= 0x1BCA3) || (0x1D173 <= c && c <= 0x1D17A) || 0xE0001 == c ||
    (0xE0020 <= c && c <= 0xE007F);
}

inline bool unsafeChar(uint32_t c) {
  return c < 0x20 || (0x7F <= c && c <= 0x9F) || 0x2028 == c || 0x2029 == c || formatChar(c) ||
    (c < 0x80 && std::string::npos != std::string(":*?\"<>|").find(static_cast<char>(c)));
}

inline bool spaceChar(uint32_t c) {
  return (0x09 <= c && c <= 0x0D) || 0x20 == c || 0x85 == c || 0xA0 == c || 0x1680 == c ||
    (0x2000 <= c && c <= 0x200A) || 0x2028 == c || 0x2029 == c || 0x202F == c || 0x205F == c ||
    0x3000 == c || 0xFEFF == c;
}

// The name a server gives a file, made safe to join to a directory: its base
// name, without control, format or reserved characters, never a dotfile, `.`
// or `..`, cut to 255 bytes at a character.
inline std::optional<std::string> safeName(const std::string& name) {
  std::size_t cut = name.find_last_of("/\\");
  std::string base = std::string::npos == cut ? name : name.substr(cut + 1);
  std::string out;
  for (std::size_t i = 0; i < base.size();) {
    uint32_t cp = 0;
    std::size_t len = utf8At(base, i, cp);
    if (0 == len) {
      out += base[i++];
      continue;
    }
    if (!unsafeChar(cp)) out += base.substr(i, len);
    i += len;
  }
  out.erase(0, out.find_first_not_of('.') == std::string::npos ? out.size() : out.find_first_not_of('.'));
  while (!out.empty() && ('.' == out.back() || ' ' == out.back())) out.pop_back();
  bool content = false;
  for (std::size_t i = 0; i < out.size() && !content;) {
    uint32_t cp = 0;
    std::size_t len = utf8At(out, i, cp);
    if (0 == len || ('.' != cp && !spaceChar(cp))) content = true;
    i += 0 == len ? 1 : len;
  }
  if (!content) return std::nullopt;
  if (reservedStem(out)) out = "_" + out;
  return util::cutUtf8(out, 255);
}

inline int hexv(char c) {
  return '0' <= c && c <= '9' ? c - '0' : 'a' <= c && c <= 'f' ? c - 'a' + 10 :
    'A' <= c && c <= 'F' ? c - 'A' + 10 : -1;
}

// The parameters of a Content-Disposition header after its type, by lower
// name: each value a token or a quoted string, so a quoted value never holds
// a parameter. The first of a repeated name counts.
inline std::map<std::string, std::string> dispositionParams(const std::string& header) {
  std::map<std::string, std::string> out;
  std::size_t at = header.find(';');
  while (std::string::npos != at) {
    std::size_t eq = header.find('=', at + 1);
    std::size_t semi = header.find(';', at + 1);
    if (std::string::npos == eq) break;
    if (std::string::npos != semi && semi < eq) {
      at = semi;
      continue;
    }
    std::string name = lower(trim(header.substr(at + 1, eq - at - 1)));
    std::size_t i = eq + 1;
    while (i < header.size() && (' ' == header[i] || '\t' == header[i])) i++;
    std::string value;
    if (i < header.size() && '"' == header[i]) {
      for (i++; i < header.size() && '"' != header[i]; i++) {
        if ('\\' == header[i] && i + 1 < header.size()) i++;
        value += header[i];
      }
      at = header.find(';', i);
    } else {
      std::size_t end = header.find(';', i);
      value = trim(header.substr(i, std::string::npos == end ? std::string::npos : end - i));
      at = end;
    }
    out.emplace(name, value);
  }
  return out;
}

// `utf-8''<percent-encoded>`, decoded strictly: nothing for another charset,
// a bad escape or bytes that are not UTF-8.
inline std::optional<std::string> extendedValue(const std::string& value) {
  if (lower(value.substr(0, 6)) != "utf-8'") return std::nullopt;
  std::size_t q = value.find('\'', 6);
  if (std::string::npos == q) return std::nullopt;
  std::string out;
  for (std::size_t i = q + 1; i < value.size(); i++) {
    if ('%' == value[i]) {
      if (value.size() <= i + 2 || hexv(value[i + 1]) < 0 || hexv(value[i + 2]) < 0) return std::nullopt;
      out += static_cast<char>(hexv(value[i + 1]) * 16 + hexv(value[i + 2]));
      i += 2;
    } else {
      out += value[i];
    }
  }
  for (std::size_t i = 0; i < out.size();) {
    uint32_t cp = 0;
    std::size_t len = utf8At(out, i, cp);
    if (0 == len) return std::nullopt;
    i += len;
  }
  return out;
}

// RFC 6266: an extended `filename*` wins over a plain `filename`.
inline std::optional<std::string> dispositionName(const std::string& header) {
  std::map<std::string, std::string> params = dispositionParams(header);
  auto ext = params.find("filename*");
  if (params.end() != ext) {
    if (std::optional<std::string> decoded = extendedValue(ext->second)) return safeName(*decoded);
  }
  auto plain = params.find("filename");
  return params.end() == plain ? std::nullopt : safeName(plain->second);
}

// A digest value as the field writes it: `:<base64, padded>:`.
inline bool digestValue(const std::string& v) {
  if (v.size() < 2 || ':' != v.front() || ':' != v.back()) return false;
  std::string b = v.substr(1, v.size() - 2);
  if (b.empty() || 0 != b.size() % 4) return false;
  for (std::size_t i = 0; i < b.size(); i++) {
    char c = b[i];
    bool alpha = ascii::alnum(c) || '+' == c || '/' == c;
    bool pad = '=' == c && (i == b.size() - 1 || (i == b.size() - 2 && '=' == b.back()));
    if (!alpha && !pad) return false;
  }
  return true;
}

using Offered = BinaryOffered;

// Digest fields: the strongest SHA-2 digest offered, if any. The last of a
// repeated algorithm counts.
inline std::optional<Offered> offeredDigest(const std::string& header) {
  std::map<std::string, std::string> found;
  std::size_t at = 0;
  while (at <= header.size()) {
    std::size_t comma = header.find(',', at);
    std::string item = trim(header.substr(at, std::string::npos == comma ? std::string::npos : comma - at));
    std::size_t eq = item.find('=');
    if (std::string::npos != eq) {
      std::string name = lower(trim(item.substr(0, eq)));
      if ("sha-512" == name || "sha-256" == name) found[name] = trim(item.substr(eq + 1));
    }
    if (std::string::npos == comma) break;
    at = comma + 1;
  }
  for (const char* algorithm : { "sha-512", "sha-256" }) {
    auto it = found.find(algorithm);
    if (found.end() == it) continue;
    if (!digestValue(it->second)) return Offered{ algorithm, "", true };
    return Offered{ algorithm, it->second.substr(1, it->second.size() - 2), false };
  }
  return std::nullopt;
}

inline std::string rangeText(const BinaryTransfer& t) {
  if (0 < t.last) return "bytes=-" + std::to_string(t.last);
  return "bytes=" + std::to_string(t.start) + "-" + std::to_string(t.start + t.length - 1);
}

inline bool whole(const Value& v, long long min, long long& out) {
  if (v.is_int()) out = v.as_int();
  else if (v.is_double() && v.as_double() == static_cast<double>(static_cast<long long>(v.as_double())) &&
           v.as_double() < 9007199254740992.0 && -9007199254740992.0 < v.as_double()) {
    out = static_cast<long long>(v.as_double());
  } else return false;
  return min <= out;
}

// { start, length } or { last }, in whole bytes.
inline bool readRange(const Value& range, BinaryTransfer& t) {
  if (!range.is_map()) return false;
  Value last = getp(range, "last");
  Value start = getp(range, "start");
  Value length = getp(range, "length");
  long long a = 0, b = 0;
  if (!is_nullish(last)) {
    if (!is_nullish(start) || !is_nullish(length) || !whole(last, 1, a)) return false;
    t.last = a;
    return true;
  }
  if (!whole(start, 0, a) || !whole(length, 1, b) || util::SAFE_MAX - b + 1 < a) return false;
  t.start = a;
  t.length = b;
  t.last = 0;
  return true;
}

inline void headerSet(Value& headers, const std::string& name, const std::string& value) {
  std::vector<std::string> named;
  for (const auto& kv : *headers.as_map()) {
    if (lower(kv.first) == name) named.push_back(kv.first);
  }
  for (const auto& key : named) map_remove(headers, key);
  map_put(headers, name, Value(value));
}

inline long long nowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
    std::chrono::steady_clock::now().time_since_epoch()).count();
}

inline bool aborted(const CtxPtr& ctx) {
  Value signal = ctx && ctx->ctrl ? ctx->ctrl->signal : Value::undef();
  if (!signal.is_injector()) return false;
  vs::Injection inj(Value::undef(), Value::undef());
  Value got = signal.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
  return got.is_bool() && got.as_bool();
}

} // namespace binaryfeature

// Moves an entity's bytes through its binary handle.
class BinaryFeature : public BaseFeature,
                      public std::enable_shared_from_this<BinaryFeature> {
public:
  Value options = Value::undef();
  BinaryPluginPtr streamPlugin;
  BinaryPluginPtr fsPlugin;
  BinaryPluginPtr digestPlugin;
  BinaryPluginPtr resumePlugin;
  BinaryPluginPtr tusPlugin;
  BinaryPluginPtr rufhPlugin;

  BinaryFeature() : BaseFeature("binary", "0.1.0", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    options = options_;
    active = fopt::foptBool(options, "active", false);
    for (const auto& erased : featurePlugins("binary")) {
      auto p = std::static_pointer_cast<BinaryPlugin>(erased);
      if ("stream" == p->name) streamPlugin = p;
      else if ("fs" == p->name) fsPlugin = p;
      else if ("digest" == p->name) digestPlugin = p;
      else if ("resume" == p->name) resumePlugin = p;
      else if ("session-tus" == p->name) tusPlugin = p;
      else if ("session-rufh" == p->name) rufhPlugin = p;
    }
    if (!active || nullptr == ctx->client) return;
    ctx->client->binary = makeApi(ctx);
  }

  void preRequest(CtxPtr ctx) override {
    if (!active) return;
    std::string way = moves(ctx);
    if (!way.empty() && !on(way)) {
      auto r = std::make_shared<Response>();
      r->err = denied(ctx, way);
      if (!ctx->result) ctx->result = std::make_shared<Result>();
      ctx->response = r;
      ctx->out.request = r;
      return;
    }
    BinaryTransferPtr t = ctx->transfer;
    if (!t || t->owner != this || !ctx->spec) return;
    if (!ctx->spec->headers.is_map()) ctx->spec->headers = vmap();
    Value headers = ctx->spec->headers;
    if (t->session) {
      for (const auto& kv : t->session->headers) binaryfeature::headerSet(headers, kv.first, kv.second);
    }
    if ("read" == t->direction) {
      if (t->ranged) binaryfeature::headerSet(headers, "range", binaryfeature::rangeText(*t));
      if (on("identity")) binaryfeature::headerSet(headers, "accept-encoding", "identity");
      if (t->ifRange) binaryfeature::headerSet(headers, "if-range", *t->ifRange);
    } else if (t->reprDigest) {
      binaryfeature::headerSet(headers, "repr-digest", *t->reprDigest);
    }
    if (t->ifMatch) binaryfeature::headerSet(headers, "if-match", *t->ifMatch);
    if (t->ifNoneMatch) binaryfeature::headerSet(headers, "if-none-match", *t->ifNoneMatch);
  }

  // What an upload's answer says of the stored version.
  void preDone(CtxPtr ctx) override {
    BinaryTransferPtr t = ctx->transfer;
    if (active) {
      if (t && t->owner == this) binarysession::answer(ctx, t);
      binarysession::done(ctx);
    }
    if (!active || !t || t->owner != this || "write" != t->direction || !ctx->result) return;
    sent(*t);
    BinaryInfo info;
    info.status = ctx->result->status;
    info.size = t->count;
    std::string etag = util::headerValue(ctx->result->headers, "etag");
    if (!etag.empty()) info.etag = etag;
    t->status = info.status;
    t->info = info;
  }

private:
  enum class Mode { Memory, Sink, Defer };

  using Expect = BinaryExpect;

  // A download's body, counted and hashed as it passes; its last read fails
  // when the count or the digest is not what the answer declared.
  struct Verified {
    CtxPtr ctx;
    ResponsePtr response;
    BinaryTransferPtr t;
    Expect expect;
    std::optional<BinaryHasher> hasher;
    bool done = false;
  };


  bool on(const std::string& key) { return fopt::foptBool(options, key, true); }

  SdkErrorPtr denied(const CtxPtr& ctx, const std::string& way) {
    return ctx->makeError("binary_denied", "read" == way
      ? "This SDK's binary feature is set not to download bytes (option read: false)."
      : "This SDK's binary feature is set not to upload bytes (option write: false).");
  }

  static CtxPtr entCtx(const BinaryCall& call) {
    return call.entity->sdkClient()->rootctx;
  }

  SdkErrorPtr missing(const BinaryCall& call, const std::string& plugin, const std::string& what) {
    return entCtx(call)->makeError("binary_feature_inactive", what + " needs the binary feature's " +
      plugin + " plugin, which this SDK does not have active.");
  }

  void allowed(const BinaryCall& call) {
    if (!on(call.direction)) throw denied(entCtx(call), call.direction);
  }

  std::string moves(const CtxPtr& ctx) {
    Value response = getp(ctx->point, "response");
    if ("raw" == as_str(getp(response, "kind")) && is_true(getp(response, "binary")) &&
        (ctx->transfer || (ctx->ctrl && ctx->ctrl->transfer.is_map()))) {
      return "read";
    }
    Value body = getp(ctx->point, "body");
    if (("raw" == as_str(getp(body, "kind")) && is_true(getp(body, "binary"))) ||
        (ctx->given && !ctx->given->empty()) ||
        (ctx->lifted.is_map() && !ctx->lifted.as_map()->empty())) {
      return "write";
    }
    return "";
  }

  BinaryTransferPtr transfer(const BinaryCall& call, const Value& opts, const Value& ctrl) {
    auto t = std::make_shared<BinaryTransfer>();
    t->slot = call.slot;
    t->direction = call.direction;
    t->owner = this;
    Value im = getp(opts, "ifMatch");
    if (im.is_string()) t->ifMatch = im.as_string();
    Value inm = getp(opts, "ifNoneMatch");
    if (inm.is_string()) t->ifNoneMatch = inm.as_string();
    Value progress = mapget(ctrl, "progress");
    auto last = std::make_shared<long long>(-binaryfeature::PROGRESS_INTERVAL - 1);
    BinaryTransfer* raw = t.get();
    t->tick = [progress, last, raw](bool final) {
      if (!progress.is_injector()) return;
      long long now = binaryfeature::nowMs();
      if (!final && now - *last < binaryfeature::PROGRESS_INTERVAL) return;
      *last = now;
      Value p = vmap({ { "slot", Value(raw->slot) }, { "direction", Value(raw->direction) },
        { "count", Value(static_cast<long long>(raw->count)) },
        { "attempt", Value(raw->attempt) }, { "restarted", Value(raw->restarted ? *raw->restarted : 1 < raw->attempt) } });
      if (0 <= raw->total) map_put(p, "total", Value(static_cast<long long>(raw->total)));
      vs::Injection inj(Value::undef(), Value::undef());
      // A report to the caller never changes the transfer it reports on.
      try {
        progress.as_injector()(inj, p, std::string(""), Value::undef());
      } catch (...) {
      }
    };
    return t;
  }

  // The caller's ctrl, copied, with the transfer record: the caller's map
  // gains no key.
  static Value runCtrl(const Value& ctrl, const BinaryTransferPtr& t) {
    Value out = vmap();
    if (ctrl.is_map()) {
      for (const auto& kv : *ctrl.as_map()) map_put(out, kv.first, kv.second);
    }
    map_put(out, "transfer", binaryTransferValue(t));
    return out;
  }

  static void runOp(const BinaryCall& call, const Value& ctrl, BinarySources body = {}) {
    if ("load" == call.op) call.entity->load(call.select, ctrl);
    else if ("update" == call.op) call.entity->updateWith(call.select, std::move(body), ctrl);
    else if ("patch" == call.op) call.entity->patchWith(call.select, std::move(body), ctrl);
    else call.entity->createWith(call.select, std::move(body), ctrl);
  }

  void record(const BinaryCall& call, const BinaryTransfer& t) {
    if (t.info) call.entity->binaryInfo[call.slot] = *t.info;
  }

  // The record is written before the last report, which may read info().
  void finish(const BinaryCall& call, BinaryTransfer& t) {
    record(call, t);
    if (t.tick) t.tick(true);
  }

  // A body from memory went in one attempt, whole.
  static void sent(BinaryTransfer& t) {
    if (0 == t.attempt) {
      t.attempt = 1;
      t.count = t.total < 0 ? 0 : t.total;
    }
  }

  // The checks an answer must pass before a byte of it is taken, and what
  // its body must then add up to.
  Expect expectOf(const CtxPtr& ctx, const ResponsePtr& response, BinaryTransfer& t, Mode mode) {
    using namespace binaryfeature;
    Value headers = response->headers;
    BinaryInfo info;
    info.status = response->status;
    t.status = response->status;
    t.info = info;

    // Only a 200, or a 206 to a range, carries the file; any other answer is
    // its status's error, before a sink exists.
    if (200 != response->status && 206 != response->status) {
      SdkErrorPtr err = ctx->makeError("request_status", "request: " +
        std::to_string(response->status) + ": " + response->statusText);
      err->status = response->status;
      throw err;
    }
    info.type = util::answeredFile(ctx, headers, on("identity"));
    bool encoded = !util::contentCoding(headers).empty();
    std::string etag = util::headerValue(headers, "etag");
    if (!etag.empty()) info.etag = etag;
    info.name = dispositionName(util::headerValue(headers, "content-disposition"));

    int64_t declared = -1;
    if (!encoded && util::HeaderInt::Unfit == util::headerInteger(headers, "content-length", declared)) {
      throw ctx->makeError("binary_too_large", "response: body declares a length that does not "
        "fit a safe integer");
    }
    int64_t length = declared;

    if (206 == response->status) {
      std::optional<util::ContentRange> answered =
        util::contentRange(util::trimmed(util::headerValue(headers, "content-range")));
      if (!answered || !util::rangeAnswered(t, *answered)) {
        if (t.resumeFrom) {
          throw ctx->makeError("binary_resume_invalid", "The resume token does not fit this "
            "download: the server answered a range other than the rest of the file.");
        }
        throw ctx->makeError("binary_truncated", !t.ranged
          ? std::string("The server answered part of a file where the whole was asked for.")
          : "The server answered a range other than the one asked for (" +
            rangeText(t).substr(6) + ").");
      }
      length = answered->last - answered->first + 1;
      info.ranged = true;
      info.start = answered->first;
      info.end = answered->last;
      info.total = answered->total;
      if (0 <= answered->total) info.size = answered->total;
    } else if (t.ranged && !t.acceptWhole) {
      throw ctx->makeError("binary_range_ignored", "The server answered the whole file where a "
        "range was asked for; pass acceptWhole: true to take it.");
    } else if (0 <= declared) {
      info.size = declared;
    }

    t.total = length;
    bool memory = Mode::Memory == mode;
    int64_t max = static_cast<int64_t>(util::maxBuffer(ctx));
    if (memory && 0 <= length && length > max) {
      throw ctx->makeError("binary_too_large", "response: body of " + std::to_string(length) +
        " bytes exceeds " + util::optionPath("limit.buffer") + " (" + std::to_string(max) +
        " bytes)");
    }

    std::optional<Offered> offered = offeredDigest(util::headerValue(headers, "content-digest"));
    if (!offered && 206 != response->status) offered = offeredDigest(util::headerValue(headers, "repr-digest"));
    // Both digest fields cover the coded bytes (RFC 9530), and a coded answer
    // reaches the SDK decoded: neither can be compared.
    std::optional<Offered> digest = encoded ? std::nullopt : offered;
    if (digest && digest->invalid) {
      throw ctx->makeError("binary_digest_mismatch", "The server's " + digest->algorithm +
        " digest is not a base64 value.");
    }
    bool require = fopt::foptBool(options, "requireDigest", false);
    // A resume's partial answer: the plugin asks for a digest of the whole file.
    bool resuming = 206 == response->status && t.resumeFrom;
    if (!digest && require && !resuming) {
      std::string option = util::featurePath("binary", "requireDigest");
      throw ctx->makeError("binary_digest_required", encoded
        ? "The server answered a coded file, whose digest cannot be verified, and this SDK "
          "requires one (option " + option + ")."
        : "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option " +
          option + ").");
    }
    if (encoded && offered && !offered->invalid) {
      info.digest = offered->algorithm;
      info.digestReason = "coded";
    }
    if (digest) {
      if (!digestPlugin && require) {
        throw ctx->makeError("binary_feature_inactive", "A digest cannot be verified without the "
          "binary feature's digest plugin, which this SDK does not have active.");
      }
      info.digest = digest->algorithm;
      info.verified = false;
    }
    t.info = info;

    Expect out;
    out.length = length;
    out.cap = memory ? max : length < 0
      ? util::numericOption(getp(options, "maxBytes"), 1073741824LL) : -1;
    out.capName = memory ? util::optionPath("limit.buffer") : util::featurePath("binary", "maxBytes");
    if (digest && digestPlugin) out.digest = digest;
    out.coded = encoded;
    return out;
  }

  std::shared_ptr<Verified> verified(const CtxPtr& ctx, const ResponsePtr& response,
                                     const BinaryTransferPtr& t, const Expect& expect) {
    auto v = std::make_shared<Verified>();
    v->ctx = ctx;
    v->response = response;
    v->t = t;
    v->expect = expect;
    if (expect.digest) v->hasher = digestPlugin->hasher(expect.digest->algorithm);
    t->attempt += 1;
    t->count = 0;
    return v;
  }

  // The next verified chunk, empty at the end.
  static std::string verifiedRead(Verified& v) {
    if (v.done) return std::string();
    BinaryTransfer& t = *v.t;
    if (binaryfeature::aborted(v.ctx)) throw v.ctx->makeError("request_aborted", "request aborted");
    std::string chunk;
    try {
      chunk = v.response->readChunk(v.ctx);
    } catch (const SdkErrorPtr& err) {
      // A read the call's signal ended failed because of it.
      if (binaryfeature::aborted(v.ctx)) throw v.ctx->makeError("request_aborted", "request aborted");
      throw util::bodyFailure(v.ctx, err, t.count, v.expect.length);
    }
    if (!chunk.empty()) {
      t.count += static_cast<int64_t>(chunk.size());
      if (SdkErrorPtr err = util::lengthFailure(v.ctx, t.count, v.expect.length, false)) throw err;
      if (0 <= v.expect.cap && v.expect.cap < t.count) {
        throw v.ctx->makeError("binary_too_large", "response: body is longer than " +
          v.expect.capName + " (" + std::to_string(v.expect.cap) + " bytes)");
      }
      if (v.hasher) v.hasher->update(chunk);
      if (t.tick) t.tick(false);
      return chunk;
    }
    v.done = true;
    if (SdkErrorPtr err = util::lengthFailure(v.ctx, t.count, v.expect.length, true)) throw err;
    if (v.hasher) {
      std::string got = v.hasher->finish();
      v.hasher.reset();
      if (got != v.expect.digest->value) {
        throw v.ctx->makeError("binary_digest_mismatch", "The file does not match its " +
          v.expect.digest->algorithm + " digest.");
      }
      if (t.info) t.info->verified = true;
    }
    return std::string();
  }

  // The feature's copy of a download, called by the raw reader.
  void receive(const CtxPtr& ctx, const BinaryTransferPtr& t, Mode mode,
               std::function<BinarySink(const CtxPtr&, BinaryTransfer&)> makeSink,
               std::shared_ptr<Verified>* deferred, const std::shared_ptr<BinaryResumeEnv>& env = nullptr) {
    ResponsePtr response = ctx->response;
    ctx->result->body = Value::undef();
    Expect expect;
    try {
      expect = expectOf(ctx, response, *t, mode);
    } catch (...) {
      response->cancelBody();
      throw;
    }
    auto v = verified(ctx, response, t, expect);
    if (Mode::Defer == mode) {
      *deferred = v;
      return;
    }
    BinarySink sink;
    try {
      sink = makeSink(ctx, *t);
    } catch (...) {
      response->cancelBody();
      throw;
    }
    // A sink that can be kept is resumed through, where the plugin is.
    if (env && sink.keep) {
      resumePlugin->receive(*env, ctx, response, *t, expect, sink);
      return;
    }
    try {
      for (std::string chunk; !(chunk = verifiedRead(*v)).empty();) sink.write(chunk);
    } catch (...) {
      sink.abort();
      response->cancelBody();
      throw;
    }
    sink.commit();
  }

  BinaryTransferPtr readCall(const BinaryCall& call, const Value& opts, const Value& ctrl) {
    allowed(call);
    Value range = getp(opts, "range");
    auto t = transfer(call, opts, ctrl);
    if (!is_nullish(range)) {
      if (!binaryfeature::readRange(range, *t)) {
        throw entCtx(call)->makeError("binary_range_invalid", "A range is { start, length } or "
          "{ last }, in whole bytes, with length and last at least 1.");
      }
      t->ranged = true;
    }
    t->acceptWhole = is_true(getp(opts, "acceptWhole"));
    return t;
  }

  // receive holds t, so it is dropped once the request is over.
  void readRun(const BinaryCall& call, const BinaryTransferPtr& t, const Value& ctrl, bool deferred) {
    try {
      runOp(call, runCtrl(ctrl, t));
    } catch (...) {
      t->receive = nullptr;
      record(call, *t);
      throw;
    }
    t->receive = nullptr;
    if (!deferred) finish(call, *t);
  }

  std::vector<uint8_t> bytes(const BinaryCall& call, const Value& opts, const Value& ctrl) {
    auto t = readCall(call, opts, ctrl);
    auto out = std::make_shared<std::string>();
    t->receive = [this, t, out](const CtxPtr& ctx) {
      receive(ctx, t, Mode::Memory, [out](const CtxPtr&, BinaryTransfer&) {
        BinarySink s;
        s.write = [out](const std::string& chunk) { out->append(chunk); };
        s.commit = []() {};
        s.abort = [out]() { out->clear(); };
        return s;
      }, nullptr);
    };
    readRun(call, t, ctrl, false);
    return std::vector<uint8_t>(out->begin(), out->end());
  }

  BinaryReadStreamPtr stream(const BinaryCall& call, const Value& opts, const Value& ctrl) {
    if (!streamPlugin) throw missing(call, "stream", "stream()");
    auto t = readCall(call, opts, ctrl);
    t->streamed = true;
    auto deferred = std::make_shared<std::shared_ptr<Verified>>();
    t->receive = [this, t, deferred](const CtxPtr& ctx) {
      receive(ctx, t, Mode::Defer, nullptr, deferred.get());
    };
    readRun(call, t, ctrl, true);
    record(call, *t);
    auto v = *deferred;
    if (!v) throw entCtx(call)->makeError("binary_truncated", "The server answered no body.");
    auto rs = std::make_shared<BinaryReadStream>();
    auto taken = std::make_shared<bool>(false);
    auto self = this;
    BinaryCall own = call;
    rs->next = [self, v, taken, own]() -> std::string {
      if (*taken) return std::string();
      std::string chunk;
      try {
        chunk = verifiedRead(*v);
      } catch (const SdkErrorPtr& err) {
        *taken = true;
        v->response->cancelBody();
        throw reported(own, err);
      } catch (...) {
        *taken = true;
        v->response->cancelBody();
        throw;
      }
      if (chunk.empty()) {
        *taken = true;
        self->finish(own, *v->t);
      }
      return chunk;
    };
    rs->info = [t]() { return t->info; };
    rs->cancel = [v, taken]() {
      if (!*taken) v->response->cancelBody();
      *taken = true;
    };
    return rs;
  }

  // A failure while the caller reads a stream() is the SDK's error, with the
  // prefix every operation's error has; no hook runs, as the operation is done.
  static SdkErrorPtr reported(const BinaryCall& call, const SdkErrorPtr& err) {
    std::string prefix = "ProjectNameSDK: " + call.op + ": ";
    if (0 == err->msg.compare(0, prefix.size(), prefix)) return err;
    auto out = std::make_shared<SdkError>(err->code, prefix + err->msg, err->ctx);
    out->status = err->status;
    out->cause = err->cause;
    out->timeout = err->timeout;
    out->resume = err->resume;
    return out;
  }

  SdkEntityPtr pipe(const BinaryCall& call, std::function<void(const std::string&)> fn,
                    const Value& opts, const Value& ctrl) {
    if (!streamPlugin) throw missing(call, "stream", "pipe()");
    if (!fn) throw entCtx(call)->makeError("binary_sink_required", "pipe() takes a function.");
    auto t = readCall(call, opts, ctrl);
    t->receive = [this, t, fn](const CtxPtr& ctx) {
      receive(ctx, t, Mode::Sink, [fn](const CtxPtr&, BinaryTransfer&) {
        BinarySink s;
        s.write = fn;
        s.commit = []() {};
        s.abort = []() {};
        return s;
      }, nullptr);
    };
    readRun(call, t, ctrl, false);
    return call.entity;
  }

  // What the resume plugin's loop needs of this feature, for one call.
  std::shared_ptr<BinaryResumeEnv> resumeEnv(const BinaryCall& call, const BinaryTransferPtr& t) {
    if (!resumePlugin) return nullptr;
    auto out = std::make_shared<BinaryResumeEnv>();
    BinaryResumeEnv& env = *out;
    SdkEntityPtr entity = call.entity;
    env.entity = entity->getName();
    env.match = BinaryResumeToken::matchOf(entity->match());
    env.options = options;
    env.digest = static_cast<bool>(digestPlugin);
    BinaryFeature* self = this;
    BinaryTransfer* raw = t.get();
    env.expect = [self, raw](const CtxPtr& c, const ResponsePtr& res) {
      bool ranged = raw->ranged;
      raw->ranged = false;
      try {
        Expect ex = self->expectOf(c, res, *raw, Mode::Sink);
        raw->ranged = ranged;
        return ex;
      } catch (...) {
        raw->ranged = ranged;
        throw;
      }
    };
    env.offeredDigest = [](const std::string& h) { return binaryfeature::offeredDigest(h); };
    BinaryPluginPtr digest = digestPlugin;
    env.hasher = [digest](const std::string& algorithm) -> std::optional<BinaryHasher> {
      return digest ? digest->hasher(algorithm) : std::nullopt;
    };
    std::string slot = t->slot;
    env.keepToken = [entity, slot](const BinaryResumeToken& token) { entity->binaryToken[slot] = token; };
    // A call forgets the slot's token only when it names that call's partial.
    env.dropToken = [entity, slot](const std::string& part) {
      auto it = entity->binaryToken.find(slot);
      if (it != entity->binaryToken.end() && it->second.part == part) entity->binaryToken.erase(it);
    };
    return out;
  }

  SdkEntityPtr save(const BinaryCall& call, const std::string& path, const Value& opts,
                    const Value& ctrl) {
    Value given = getp(opts, "resume");
    if (is_nullish(given)) return saveFrom(call, path, nullptr, opts, ctrl);
    if (!resumePlugin) throw missing(call, "resume", "save() with a resume token");
    std::optional<BinaryResumeToken> token = BinaryResumeToken::fromValue(given);
    if (!token) {
      throw entCtx(call)->makeError("binary_resume_invalid", "The resume token does not fit this "
        "download: it is not a resume token.");
    }
    return saveFrom(call, path, &*token, opts, ctrl);
  }

  // A save, or one asked to continue a kept partial: its token checked
  // against this call and its partial before any request, which asks from
  // the offset, only if unchanged.
  SdkEntityPtr saveFrom(const BinaryCall& call, const std::string& path, const BinaryResumeToken* token,
                        const Value& opts, const Value& ctrl) {
    if (!fsPlugin) throw missing(call, "fs", "save()");
    allowed(call);
    if (token) {
      if (!resumePlugin) throw missing(call, "resume", "save() with a resume token");
      const auto match = BinaryResumeToken::matchOf(call.entity->match());
      // The token an error carries is a cleaned copy, its match too.
      auto cleaned = match;
      for (auto& kv : cleaned) kv.second = as_str(util::clean(call.entity->context(), Value(kv.second)));
      resumePlugin->check(entCtx(call), *token, call.entity->getName(), match, cleaned, call.slot);
    }
    bool overwrite = is_true(getp(opts, "overwrite"));
    std::string file = fsPlugin->target(entCtx(call), path, overwrite);
    BinaryKeptPtr kept = token ? fsPlugin->resumePart(entCtx(call), file, *token) : nullptr;
    try {
      auto t = readCall(call, opts, ctrl);
      t->keepPartial = is_true(getp(opts, "keepPartial"));
      if (token) {
        t->ranged = true;
        t->start = token->offset;
        t->length = token->size - token->offset;
        t->last = 0;
        t->acceptWhole = true;
        t->ifRange = token->etag;
        t->resumeFrom = *token;
      }
      BinaryPluginPtr fs = fsPlugin;
      auto env = resumeEnv(call, t);
      t->receive = [this, t, fs, file, overwrite, kept, env](const CtxPtr& ctx) {
        receive(ctx, t, Mode::Sink, [fs, file, overwrite, kept](const CtxPtr& c, BinaryTransfer&) {
          return fs->sink(c, file, overwrite, kept);
        }, nullptr, env);
      };
      readRun(call, t, ctrl, false);
    } catch (...) {
      if (kept) kept->close();
      throw;
    }
    if (kept) kept->close();
    return call.entity;
  }

  SdkEntityPtr saveInto(const BinaryCall& call, const std::string& dir, const Value& opts,
                        const Value& ctrl) {
    if (!fsPlugin) throw missing(call, "fs", "saveInto()");
    allowed(call);
    if (!is_nullish(getp(opts, "resume"))) {
      throw entCtx(call)->makeError("binary_resume_invalid", "saveInto() takes no resume token: "
        "resume with save() and the path the partial belongs to.");
    }
    bool overwrite = is_true(getp(opts, "overwrite"));
    std::string into = fsPlugin->directory(entCtx(call), dir);
    Value given = getp(opts, "name");
    std::optional<std::string> fallback =
      given.is_string() ? binaryfeature::safeName(given.as_string()) : std::nullopt;
    auto t = readCall(call, opts, ctrl);
    BinaryPluginPtr fs = fsPlugin;
    t->keepPartial = is_true(getp(opts, "keepPartial"));
    auto env = resumeEnv(call, t);
    t->receive = [this, t, fs, into, overwrite, fallback, env](const CtxPtr& ctx) {
      receive(ctx, t, Mode::Sink, [fs, into, overwrite, fallback](const CtxPtr& c,
          BinaryTransfer& tr) {
        std::optional<std::string> name = tr.info ? tr.info->name : std::nullopt;
        // A name the server gives never replaces a file, whatever overwrite says.
        bool served = name.has_value();
        if (!name) name = fallback;
        if (!name) {
          throw c->makeError("binary_path_refused", "The server gave no usable file name, and "
            "saveInto() was given none in its name option.");
        }
        bool replace = overwrite && !served;
        try {
          std::string file = fs->target(c, fs->inside(c, into, *name), replace);
          return fs->sink(c, file, replace, nullptr);
        } catch (const SdkErrorPtr& err) {
          if (!served || "binary_exists" != err->code) throw;
          throw c->makeError("binary_exists", "The server named the file \"" + *name + "\", and a "
            "file of that name exists: a name the server gives never replaces a file.");
        }
      }, nullptr, env);
    };
    readRun(call, t, ctrl, false);
    return call.entity;
  }

  // A digest of a source that can be read twice: bytes or a file.
  std::string uploadDigest(const BinaryCall& call, const BinarySource& src,
                           const std::string& algorithm) {
    CtxPtr ctx = entCtx(call);
    if (!digestPlugin) throw missing(call, "digest", "put() with a digest");
    std::optional<BinaryHasher> h = digestPlugin->hasher(algorithm);
    if (!h) throw ctx->makeError("binary_source_refused", "A digest is sha-256 or sha-512.");
    if (src.reader && !src.reader->replayable) {
      throw ctx->makeError("binary_source_refused", "A digest is sent only for a source that can "
        "be read twice: bytes or a file.");
    }
    if (!src.reader) {
      h->update(src.data);
    } else {
      src.reader->start(ctx);
      try {
        for (std::string chunk; !(chunk = src.reader->read(ctx)).empty();) h->update(chunk);
      } catch (...) {
        src.reader->close();
        throw;
      }
      src.reader->close();
    }
    return algorithm + "=:" + h->finish() + ":";
  }

  SdkEntityPtr put(const BinaryCall& call, BinarySource source, const Value& opts,
                   const Value& ctrl) {
    allowed(call);
    auto t = transfer(call, opts, ctrl);
    t->total = source.size();
    Value algorithm = getp(opts, "digest");
    if (algorithm.is_string()) t->reprDigest = uploadDigest(call, source, algorithm.as_string());
    try {
      runOp(call, runCtrl(ctrl, t), BinarySources{ { "$body", source } });
    } catch (...) {
      record(call, *t);
      throw;
    }
    sent(*t);
    finish(call, *t);
    return call.entity;
  }

  // What an upload session's driver needs of this feature.
  binarysession::Env sessionEnv() {
    binarysession::Env env;
    env.options = options;
    env.tus = tusPlugin;
    env.rufh = rufhPlugin;
    env.owner = this;
    env.write = on("write");
    env.denied = [this](const CtxPtr& c) { return denied(c, "write"); };
    return env;
  }

  std::shared_ptr<BinaryApi> makeApi(const CtxPtr& ctx) {
    auto api = std::make_shared<BinaryApi>();
    BinaryFeature* self = this;
    CtxPtr root = ctx;
    api->has = [self](const std::string& plugin) {
      return ("stream" == plugin && self->streamPlugin) || ("fs" == plugin && self->fsPlugin) ||
        ("digest" == plugin && self->digestPlugin) || ("resume" == plugin && self->resumePlugin) ||
        ("session-tus" == plugin && self->tusPlugin) || ("session-rufh" == plugin && self->rufhPlugin);
    };
    api->streamSource = [self, root](std::function<std::optional<std::string>()> read,
                                     int64_t size, std::optional<std::string> name,
                                     std::optional<std::string> type) {
      return self->streamPlugin->streamSource(root, std::move(read), size, std::move(name),
                                              std::move(type));
    };
    api->pathSource = [self, root](const std::string& path, std::optional<std::string> name,
                                   std::optional<std::string> type) {
      return self->fsPlugin->pathSource(root, path, std::move(name), std::move(type));
    };
    api->bytes = [self](const BinaryCall& c, const Value& o, const Value& k) { return self->bytes(c, o, k); };
    api->put = [self](const BinaryCall& c, BinarySource s, const Value& o, const Value& k) {
      return self->put(c, std::move(s), o, k);
    };
    api->stream = [self](const BinaryCall& c, const Value& o, const Value& k) { return self->stream(c, o, k); };
    api->pipe = [self](const BinaryCall& c, std::function<void(const std::string&)> f, const Value& o,
                       const Value& k) { return self->pipe(c, std::move(f), o, k); };
    api->save = [self](const BinaryCall& c, const std::string& p, const Value& o, const Value& k) {
      return self->save(c, p, o, k);
    };
    api->saveInto = [self](const BinaryCall& c, const std::string& d, const Value& o, const Value& k) {
      return self->saveInto(c, d, o, k);
    };
    api->saveResume = [self](const BinaryCall& c, const std::string& p, const BinaryResumeToken& token,
                             const Value& o, const Value& k) { return self->saveFrom(c, p, &token, o, k); };
    api->token = [](const SdkEntity* e, const std::string& slot) -> std::optional<BinaryResumeToken> {
      auto it = e->binaryToken.find(slot);
      if (it == e->binaryToken.end()) return std::nullopt;
      return it->second;
    };
    api->sessionSend = [self](const BinarySessionCall& c, BinarySource s, const Value& o, const Value& k) {
      return binarysession::send(self->sessionEnv(), c, std::move(s), o, k);
    };
    api->sessionToken = [](const BinarySessionCall& c) { return binarysession::token(c); };
    api->sessionResume = [](const BinarySessionCall& c, const BinarySessionToken& token) {
      return binarysession::resume(c, token);
    };
    api->info = [](const SdkEntity* e, const std::string& slot) -> std::optional<BinaryInfo> {
      auto it = e->binaryInfo.find(slot);
      if (it == e->binaryInfo.end()) return std::nullopt;
      return it->second;
    };
    return api;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_BINARY_HPP
