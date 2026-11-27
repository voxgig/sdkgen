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
#include <cctype>
#include <chrono>
#include <cstdio>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"
#include "binary/BinaryFeature.hpp"

namespace sdk {

// Defined in core/config.hpp, which includes this header first.
inline std::vector<std::shared_ptr<void>> featurePlugins(const std::string& name);

namespace binaryfeature {

constexpr long long PROGRESS_INTERVAL = 100;

inline std::string lower(std::string s) {
  for (auto& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return s;
}

inline std::string trim(const std::string& s) {
  std::size_t a = s.find_first_not_of(" \t\r\n");
  if (std::string::npos == a) return "";
  std::size_t b = s.find_last_not_of(" \t\r\n");
  return s.substr(a, b - a + 1);
}

inline std::string essence(const std::string& type) {
  return lower(trim(type.substr(0, type.find(';'))));
}

inline bool reservedStem(const std::string& base) {
  std::string stem = lower(base.substr(0, base.find('.')));
  if ("con" == stem || "prn" == stem || "aux" == stem || "nul" == stem) return true;
  return 4 == stem.size() && ("com" == stem.substr(0, 3) || "lpt" == stem.substr(0, 3)) &&
    std::isdigit(static_cast<unsigned char>(stem[3]));
}

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never `.` or `..`.
inline std::optional<std::string> safeName(const std::string& name) {
  std::size_t cut = name.find_last_of("/\\");
  std::string base = std::string::npos == cut ? name : name.substr(cut + 1);
  std::string out;
  for (unsigned char c : base) {
    if (c < 0x20 || 0x7f == c || std::string::npos != std::string(":*?\"<>|").find(static_cast<char>(c))) continue;
    out += static_cast<char>(c);
  }
  while (!out.empty() && ('.' == out.back() || ' ' == out.back())) out.pop_back();
  bool content = false;
  for (unsigned char c : out) {
    if ('.' != c && !std::isspace(c)) content = true;
  }
  if (!content) return std::nullopt;
  if (reservedStem(out)) out = "_" + out;
  if (255 < out.size()) {
    std::size_t len = 255;
    while (0 < len && 0x80 == (static_cast<unsigned char>(out[len]) & 0xC0)) len--;
    out.resize(len);
  }
  return out;
}

inline int hexv(char c) {
  return '0' <= c && c <= '9' ? c - '0' : 'a' <= c && c <= 'f' ? c - 'a' + 10 :
    'A' <= c && c <= 'F' ? c - 'A' + 10 : -1;
}

// RFC 6266: an extended `filename*` wins over a plain `filename`.
inline std::optional<std::string> dispositionName(const std::string& header) {
  std::string low = lower(header);
  std::size_t ext = low.find("filename*");
  if (std::string::npos != ext) {
    std::size_t q1 = header.find('\'', ext);
    std::size_t q2 = std::string::npos == q1 ? q1 : header.find('\'', q1 + 1);
    if (std::string::npos != q2) {
      std::string decoded;
      for (std::size_t i = q2 + 1; i < header.size() && ';' != header[i]; i++) {
        if ('%' == header[i] && i + 2 < header.size() && 0 <= hexv(header[i + 1]) &&
            0 <= hexv(header[i + 2])) {
          decoded += static_cast<char>(hexv(header[i + 1]) * 16 + hexv(header[i + 2]));
          i += 2;
        } else if (!std::isspace(static_cast<unsigned char>(header[i]))) {
          decoded += header[i];
        }
      }
      return safeName(decoded);
    }
  }
  std::size_t at = 0;
  for (;;) {
    at = low.find("filename", at);
    if (std::string::npos == at) return std::nullopt;
    std::size_t p = at + 8;
    while (p < header.size() && ' ' == header[p]) p++;
    if (p < header.size() && '=' == header[p]) {
      at = p + 1;
      break;
    }
    at = p;
  }
  while (at < header.size() && ' ' == header[at]) at++;
  std::string name;
  if (at < header.size() && '"' == header[at]) {
    for (std::size_t i = at + 1; i < header.size() && '"' != header[i]; i++) {
      if ('\\' == header[i] && i + 1 < header.size()) i++;
      name += header[i];
    }
  } else {
    name = trim(header.substr(at, header.find(';', at) - at));
  }
  return safeName(name);
}

struct Offered {
  std::string algorithm;
  std::string value;
};

// Digest fields: the strongest SHA-2 digest offered, if any.
inline std::optional<Offered> offeredDigest(const std::string& header) {
  std::optional<std::string> s256;
  std::optional<std::string> s512;
  std::size_t at = 0;
  while (at <= header.size()) {
    std::size_t comma = header.find(',', at);
    std::string item = trim(header.substr(at, std::string::npos == comma ? std::string::npos : comma - at));
    std::size_t eq = item.find('=');
    if (std::string::npos != eq) {
      std::string name = lower(trim(item.substr(0, eq)));
      std::string v = trim(item.substr(eq + 1));
      if (2 <= v.size() && ':' == v.front() && ':' == v.back()) {
        if ("sha-512" == name) s512 = v.substr(1, v.size() - 2);
        if ("sha-256" == name) s256 = v.substr(1, v.size() - 2);
      }
    }
    if (std::string::npos == comma) break;
    at = comma + 1;
  }
  if (s512) return Offered{ "sha-512", *s512 };
  if (s256) return Offered{ "sha-256", *s256 };
  return std::nullopt;
}

inline bool typeMatches(const Value& declared, const std::string& answered) {
  std::string media = essence(as_str(declared));
  if (media.empty()) return false;
  return media == answered || "*/*" == media ||
    (2 <= media.size() && "/*" == media.substr(media.size() - 2) &&
     0 == answered.compare(0, media.size() - 1, media, 0, media.size() - 1));
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
inline bool declaredType(const Value& point, const std::string& answered) {
  if (answered.empty()) return false;
  Value res = getp(point, "response");
  if (typeMatches(getp(res, "media"), answered)) return true;
  Value alts = getp(res, "alternatives");
  if (alts.is_list()) {
    for (const auto& alt : *alts.as_list()) {
      if (typeMatches(getp(alt, "media"), answered)) return true;
    }
  }
  return false;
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
  if (!whole(start, 0, a) || !whole(length, 1, b)) return false;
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

  BinaryFeature() : BaseFeature("binary", "0.1.0", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    options = options_;
    active = fopt::foptBool(options, "active", false);
    for (const auto& erased : featurePlugins("binary")) {
      auto p = std::static_pointer_cast<BinaryPlugin>(erased);
      if ("stream" == p->name) streamPlugin = p;
      else if ("fs" == p->name) fsPlugin = p;
      else if ("digest" == p->name) digestPlugin = p;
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
    if ("read" == t->direction) {
      if (t->ranged) binaryfeature::headerSet(headers, "range", binaryfeature::rangeText(*t));
      if (on("identity")) binaryfeature::headerSet(headers, "accept-encoding", "identity");
    } else if (t->reprDigest) {
      binaryfeature::headerSet(headers, "repr-digest", *t->reprDigest);
    }
    if (t->ifMatch) binaryfeature::headerSet(headers, "if-match", *t->ifMatch);
    if (t->ifNoneMatch) binaryfeature::headerSet(headers, "if-none-match", *t->ifNoneMatch);
  }

  // What an upload's answer says of the stored version.
  void preDone(CtxPtr ctx) override {
    BinaryTransferPtr t = ctx->transfer;
    if (!active || !t || t->owner != this || "write" != t->direction || !ctx->result) return;
    BinaryInfo info;
    info.status = ctx->result->status;
    info.size = t->count;
    std::string etag = headerValue(ctx->result->headers, "etag");
    if (!etag.empty()) info.etag = etag;
    t->status = info.status;
    t->info = info;
  }

private:
  enum class Mode { Memory, Sink, Defer };

  // What a body must add up to: its declared length, else a cap.
  struct Expect {
    int64_t length = -1;
    int64_t cap = -1;
    std::string capName;
    std::optional<binaryfeature::Offered> digest;
  };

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

  struct InfoKey {
    const SdkEntity* entity;
    std::string slot;
    bool operator<(const InfoKey& o) const {
      return entity != o.entity ? entity < o.entity : slot < o.slot;
    }
  };
  std::map<InfoKey, BinaryInfo> infos;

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
        { "attempt", Value(raw->attempt) }, { "restarted", Value(1 < raw->attempt) } });
      if (0 <= raw->total) map_put(p, "total", Value(static_cast<long long>(raw->total)));
      vs::Injection inj(Value::undef(), Value::undef());
      progress.as_injector()(inj, p, std::string(""), Value::undef());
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
    if (t.info) infos[InfoKey{ call.entity.get(), call.slot }] = *t.info;
  }

  void finish(const BinaryCall& call, BinaryTransfer& t) {
    if (t.tick) t.tick(true);
    record(call, t);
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

    std::string encoding = essence(headerValue(headers, "content-encoding"));
    bool encoded = !encoding.empty() && "identity" != encoding;
    if (encoded && on("identity")) {
      throw ctx->makeError("binary_type_unexpected", "The server answered a file compressed "
        "(content-encoding " + encoding + "), which a file transfer never decodes.");
    }

    std::string type = essence(headerValue(headers, "content-type"));
    if (!declaredType(ctx->point, type)) {
      throw ctx->makeError("binary_type_unexpected", "The server answered " +
        (type.empty() ? std::string("no media type") : type) + " where the operation declares " +
        essence(as_str(getp(getp(ctx->point, "response"), "media"))) + ".");
    }
    info.type = type;
    std::string etag = headerValue(headers, "etag");
    if (!etag.empty()) info.etag = etag;
    info.name = dispositionName(headerValue(headers, "content-disposition"));

    std::string cl = trim(headerValue(headers, "content-length"));
    int64_t declared = -1;
    if (!cl.empty() && !encoded &&
        std::all_of(cl.begin(), cl.end(), [](char c) { return std::isdigit(static_cast<unsigned char>(c)); }) &&
        cl.size() < 19) {
      declared = std::stoll(cl);
    }
    int64_t length = declared;

    if (206 == response->status) {
      long long a = -1, b = -1, total = -1;
      std::string cr = trim(headerValue(headers, "content-range"));
      char star[2] = "";
      int got = std::sscanf(cr.c_str(), "bytes %lld-%lld/%lld", &a, &b, &total);
      if (got < 3 && 3 == std::sscanf(cr.c_str(), "bytes %lld-%lld/%1[*]", &a, &b, star)) {
        got = 3;
        total = -1;
      }
      bool asked = false;
      if (3 == got && 0 <= a && a <= b && t.ranged) {
        if (0 < t.last) {
          asked = total < 0 ? b - a + 1 <= t.last
            : b == total - 1 && b - a + 1 == std::min<long long>(t.last, total);
        } else {
          asked = a == t.start && (b == t.start + t.length - 1 ||
            (0 <= total && b == total - 1 && b < t.start + t.length - 1));
        }
      }
      if (!asked) {
        throw ctx->makeError("binary_truncated", !t.ranged
          ? std::string("The server answered part of a file where the whole was asked for.")
          : "The server answered a range other than the one asked for (" +
            rangeText(t).substr(6) + ").");
      }
      length = b - a + 1;
      info.ranged = true;
      info.start = a;
      info.end = b;
      info.total = total;
      if (0 <= total) info.size = total;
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
        " bytes exceeds maxBuffer (" + std::to_string(max) + " bytes)");
    }

    std::optional<Offered> digest = offeredDigest(headerValue(headers, "content-digest"));
    if (!digest && 206 != response->status) digest = offeredDigest(headerValue(headers, "repr-digest"));
    bool require = fopt::foptBool(options, "requireDigest", false);
    if (!digest && require) {
      throw ctx->makeError("binary_digest_required", "The server offered no SHA-256 or SHA-512 "
        "digest, and this SDK requires one (option requireDigest).");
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
    out.cap = memory ? max : length < 0 ? fopt::foptLong(options, "maxBytes", 1073741824LL) : -1;
    out.capName = memory ? "maxBuffer" : "maxBytes";
    if (digest && digestPlugin) out.digest = digest;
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
    std::string chunk = v.response->readChunk(v.ctx);
    if (!chunk.empty()) {
      t.count += static_cast<int64_t>(chunk.size());
      if (0 <= v.expect.length && v.expect.length < t.count) {
        throw v.ctx->makeError("binary_truncated", "The server sent more than the " +
          std::to_string(v.expect.length) + " bytes it declared.");
      }
      if (0 <= v.expect.cap && v.expect.cap < t.count) {
        throw v.ctx->makeError("binary_too_large", "response: body is longer than " +
          v.expect.capName + " (" + std::to_string(v.expect.cap) + " bytes)");
      }
      if (v.hasher) v.hasher->update(chunk);
      if (t.tick) t.tick(false);
      return chunk;
    }
    v.done = true;
    if (0 <= v.expect.length && t.count != v.expect.length) {
      throw v.ctx->makeError("binary_truncated", "The server sent " + std::to_string(t.count) +
        " of the " + std::to_string(v.expect.length) + " bytes it declared.");
    }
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
               std::shared_ptr<Verified>* deferred) {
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

  SdkEntityPtr save(const BinaryCall& call, const std::string& path, const Value& opts,
                    const Value& ctrl) {
    if (!fsPlugin) throw missing(call, "fs", "save()");
    allowed(call);
    bool overwrite = is_true(getp(opts, "overwrite"));
    std::string file = fsPlugin->target(entCtx(call), path, overwrite);
    auto t = readCall(call, opts, ctrl);
    BinaryPluginPtr fs = fsPlugin;
    t->receive = [this, t, fs, file, overwrite](const CtxPtr& ctx) {
      receive(ctx, t, Mode::Sink, [fs, file, overwrite](const CtxPtr& c, BinaryTransfer&) {
        return fs->sink(c, file, overwrite);
      }, nullptr);
    };
    readRun(call, t, ctrl, false);
    return call.entity;
  }

  SdkEntityPtr saveInto(const BinaryCall& call, const std::string& dir, const Value& opts,
                        const Value& ctrl) {
    if (!fsPlugin) throw missing(call, "fs", "saveInto()");
    allowed(call);
    bool overwrite = is_true(getp(opts, "overwrite"));
    std::string into = fsPlugin->directory(entCtx(call), dir);
    Value given = getp(opts, "name");
    std::optional<std::string> fallback =
      given.is_string() ? binaryfeature::safeName(given.as_string()) : std::nullopt;
    auto t = readCall(call, opts, ctrl);
    BinaryPluginPtr fs = fsPlugin;
    t->receive = [this, t, fs, into, overwrite, fallback](const CtxPtr& ctx) {
      receive(ctx, t, Mode::Sink, [fs, into, overwrite, fallback](const CtxPtr& c,
          BinaryTransfer& tr) {
        std::optional<std::string> name = tr.info ? tr.info->name : std::nullopt;
        if (!name) name = fallback;
        if (!name) {
          throw c->makeError("binary_path_refused", "The server gave no usable file name, and "
            "saveInto() was given none in its name option.");
        }
        std::string file = fs->target(c, fs->inside(c, into, *name), overwrite);
        return fs->sink(c, file, overwrite);
      }, nullptr);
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
    if (0 == t->attempt) {
      t->attempt = 1;
      t->count = t->total < 0 ? 0 : t->total;
    }
    finish(call, *t);
    return call.entity;
  }

  std::shared_ptr<BinaryApi> makeApi(const CtxPtr& ctx) {
    auto api = std::make_shared<BinaryApi>();
    BinaryFeature* self = this;
    CtxPtr root = ctx;
    api->has = [self](const std::string& plugin) {
      return ("stream" == plugin && self->streamPlugin) || ("fs" == plugin && self->fsPlugin) ||
        ("digest" == plugin && self->digestPlugin);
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
    api->info = [self](const SdkEntity* e, const std::string& slot) -> std::optional<BinaryInfo> {
      auto it = self->infos.find(InfoKey{ e, slot });
      if (it == self->infos.end()) return std::nullopt;
      return it->second;
    };
    return api;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_BINARY_HPP
