// ProjectName SDK - what a file transfer is, wherever the fetcher sees one
// (mirrors utility/TransferUtility.ts): the transfer a request carries, the
// checks every file answer passes (the binary feature and the core read call
// the same functions), the connect and idle limits around a supplied fetch,
// the hop rule a governed request is held to, and the bytes a record of it
// counts. Included by pipeline.hpp.

#pragma once

#include <cctype>
#include <cmath>
#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "../feature/options.hpp"
#include "source.hpp"

namespace sdk {
namespace util {

// The transfer a request carries: the fetch definition's, else the call's
// (ctx->transfer, else ctrl.transfer).
struct TransferView {
  bool present = false;
  std::string direction;
  std::string slot;
  BinaryTransferPtr record;
  Value map = Value::undef();
};

inline TransferView transferView(const CtxPtr& ctx, const Value& fetchdef) {
  TransferView out;
  Value given = fetchdef.is_map() ? getp(fetchdef, "transfer") : Value::undef();
  out.record = binaryTransferOf(given);
  if (given.is_map()) out.map = given;
  if (!out.record && !out.map.is_map() && ctx) {
    out.record = ctx->transfer;
    if (!out.record && ctx->ctrl) {
      out.record = binaryTransferOf(ctx->ctrl->transfer);
      if (ctx->ctrl->transfer.is_map()) out.map = ctx->ctrl->transfer;
    }
  }
  if (out.record) {
    out.direction = out.record->direction;
    out.slot = out.record->slot;
  } else if (out.map.is_map()) {
    out.direction = as_str(getp(out.map, "direction"));
    out.slot = as_str(getp(out.map, "slot"));
  } else {
    return out;
  }
  out.present = true;
  return out;
}

inline Value transferOptions(const CtxPtr& ctx) {
  if (!ctx) return Value::undef();
  Value options = ctx->options.is_map() ? ctx->options
    : (nullptr == ctx->client ? Value::undef() : ctx->client->optionsMap());
  return Struct::getpath(options, {"feature", "binary"});
}

// options.feature.binary.connect / .idle in ms, with their defaults; 0 is off.
inline int64_t transferLimit(const CtxPtr& ctx, const std::string& name) {
  return numericOption(getp(transferOptions(ctx), name), "connect" == name ? 10000 : 30000);
}

// Digits only, within a safe integer: -1 for anything else, -2 for digits
// that do not fit.
inline int64_t digitsOf(const std::string& s) {
  if (s.empty()) return -1;
  for (char c : s) {
    if (!std::isdigit(static_cast<unsigned char>(c))) return -1;
  }
  int64_t v = 0;
  for (char c : s) {
    if ((SAFE_MAX - (c - '0')) / 10 < v) return -2;
    v = v * 10 + (c - '0');
  }
  return v;
}

inline std::string trimmed(const std::string& s) {
  std::size_t a = s.find_first_not_of(" \t\r\n");
  if (std::string::npos == a) return "";
  return s.substr(a, s.find_last_not_of(" \t\r\n") - a + 1);
}

// A numeric header, digits only: absent when missing or not all digits,
// unfit when it does not fit a safe integer.
enum class HeaderInt { Absent, Stated, Unfit };

inline HeaderInt headerInteger(const Value& headers, const std::string& name, int64_t& out) {
  int64_t v = digitsOf(trimmed(headerValue(headers, name)));
  if (-2 == v) return HeaderInt::Unfit;
  if (v < 0) return HeaderInt::Absent;
  out = v;
  return HeaderInt::Stated;
}

// `bytes <first>-<last>/<total or *>`, digits only within a safe integer,
// first <= last < total (total -1 when `*`).
struct ContentRange {
  int64_t first = 0;
  int64_t last = 0;
  int64_t total = -1;
};

inline std::optional<ContentRange> contentRange(const std::string& header) {
  if (0 != header.compare(0, 6, "bytes ")) return std::nullopt;
  std::size_t dash = header.find('-', 6);
  std::size_t slash = std::string::npos == dash ? dash : header.find('/', dash);
  if (std::string::npos == slash) return std::nullopt;
  ContentRange r;
  r.first = digitsOf(header.substr(6, dash - 6));
  r.last = digitsOf(header.substr(dash + 1, slash - dash - 1));
  std::string total = header.substr(slash + 1);
  r.total = "*" == total ? -1 : digitsOf(total);
  if (r.first < 0 || r.last < 0 || ("*" != total && r.total < 0)) return std::nullopt;
  if (r.last < r.first || (0 <= r.total && r.total <= r.last)) return std::nullopt;
  return r;
}

// A 206's range is the one the transfer asked for: { start, length } to its
// end or the file's, { last } the file's last bytes, all of them.
inline bool rangeAnswered(const BinaryTransfer& t, const ContentRange& answered) {
  if (!t.ranged) return false;
  if (0 < t.last) {
    return 0 <= answered.total && answered.last == answered.total - 1 &&
      answered.first == (t.last < answered.total ? answered.total - t.last : 0);
  }
  int64_t end = t.start + t.length - 1;
  int64_t want = 0 <= answered.total && answered.total - 1 < end ? answered.total - 1 : end;
  return answered.first == t.start && answered.last == want;
}

// A failure while a body was read, as the SDK's own: a binary_, timeout or
// request_aborted error stands; any other is binary_truncated, its cause kept.
inline SdkErrorPtr bodyFailure(const CtxPtr& ctx, const SdkErrorPtr& err, int64_t count,
                               int64_t total) {
  if (err && (0 == err->code.compare(0, 7, "binary_") || "timeout" == err->code ||
              "request_aborted" == err->code)) {
    return err;
  }
  SdkErrorPtr out = ctx->makeError("binary_truncated", "The transfer stopped after " +
    std::to_string(count) + (0 <= total ? " of " + std::to_string(total) : std::string()) +
    " bytes.");
  out->cause = err;
  return out;
}

inline std::string essence(const std::string& type) {
  return lowerOf(trimmed(type.substr(0, type.find(';'))));
}

// The codings an answer lists, "" where it lists none but identity.
inline std::string contentCoding(const Value& headers) {
  std::string header = headerValue(headers, "content-encoding");
  std::string out;
  std::size_t at = 0;
  while (at <= header.size()) {
    std::size_t comma = header.find(',', at);
    std::string one = lowerOf(trimmed(header.substr(at, std::string::npos == comma
      ? std::string::npos : comma - at)));
    if (!one.empty() && "identity" != one) out += (out.empty() ? "" : ", ") + one;
    if (std::string::npos == comma) break;
    at = comma + 1;
  }
  return out;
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

// What a file answer must be before a byte of it is taken: uncoded where
// identity holds, and of a type the operation declares. Its essence.
inline std::string answeredFile(const CtxPtr& ctx, const Value& headers, bool identity) {
  std::string coding = contentCoding(headers);
  if (!coding.empty() && identity) {
    throw ctx->makeError("binary_type_unexpected", "The server answered a file compressed "
      "(content-encoding " + coding + "), which a file transfer never decodes.");
  }
  std::string type = essence(headerValue(headers, "content-type"));
  if (!declaredType(ctx->point, type)) {
    throw ctx->makeError("binary_type_unexpected", "The server answered " +
      (type.empty() ? std::string("no media type") : type) + " where the operation declares " +
      essence(as_str(getp(getp(ctx->point, "response"), "media"))) + ".");
  }
  return type;
}

// A body's count against its declared length (-1: none): past it as it
// arrives, short of it at the end.
inline SdkErrorPtr lengthFailure(const CtxPtr& ctx, int64_t count, int64_t length, bool ended) {
  if (length < 0) return nullptr;
  if (length < count) {
    return ctx->makeError("binary_truncated", "The server sent more than the " +
      std::to_string(length) + " bytes it declared.");
  }
  if (ended && count != length) {
    return ctx->makeError("binary_truncated", "The server sent " + std::to_string(count) +
      " of the " + std::to_string(length) + " bytes it declared.");
  }
  return nullptr;
}

// At most max bytes of text, cut at a UTF-8 character boundary.
inline std::string cutUtf8(const std::string& text, std::size_t max) {
  if (text.size() <= max) return text;
  std::size_t n = max;
  while (0 < n && 0x80 == (static_cast<unsigned char>(text[n]) & 0xC0)) n--;
  return text.substr(0, n);
}

inline SdkErrorPtr transferTimeout(const CtxPtr& ctx, const std::string& kind, int64_t ms) {
  SdkErrorPtr err = ctx->makeError("timeout", std::string("File transfer ") +
    ("connect" == kind ? "did not start within its connect timeout"
                       : "moved no byte within its idle timeout") +
    " of " + std::to_string(ms) + "ms");
  err->timeout = vmap({ { "kind", Value(kind) }, { "ms", Value(static_cast<long long>(ms)) } });
  return err;
}

inline bool sameText(const std::string& a, const std::string& b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); i++) {
    if (std::tolower(static_cast<unsigned char>(a[i])) !=
        std::tolower(static_cast<unsigned char>(b[i]))) return false;
  }
  return true;
}

// A method that may be sent again, or a request the idempotency feature keyed.
inline bool transferIdempotent(const CtxPtr& ctx, const Value& fetchdef) {
  std::string method = as_str(getp(fetchdef, "method"));
  if (method.empty()) method = "GET";
  for (const char* safe : { "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE" }) {
    if (sameText(method, safe)) return true;
  }
  Value options = ctx && ctx->options.is_map() ? ctx->options
    : (ctx && ctx->client ? ctx->client->optionsMap() : Value::undef());
  std::string name = as_str(Struct::getpath(options, {"feature", "idempotency", "header"}));
  if (name.empty()) name = "idempotency-key";
  Value headers = getp(fetchdef, "headers");
  if (!headers.is_map()) return false;
  for (const auto& kv : *headers.as_map()) {
    if (sameText(kv.first, name)) return true;
  }
  return false;
}

// The bytes the call's transfer moved, never the bytes; false for none;
// -1 for a stream() handed to the caller, whose bytes are read after.
inline bool transferMoved(const CtxPtr& ctx, std::string& slot, std::string& direction,
                          int64_t& bytes) {
  TransferView view = transferView(ctx, Value::undef());
  if (!view.present) return false;
  slot = view.slot;
  direction = view.direction;
  bytes = 0;
  Value count = getp(view.map, "count");
  if (view.record && view.record->streamed) {
    bytes = -1;
  } else if (view.record) {
    bytes = view.record->count;
  } else if (count.is_number()) {
    bytes = static_cast<int64_t>(count.as_double());
  } else if ("read" == direction) {
    Value got = getp(view.map, "bytes");
    bytes = got.is_string() ? static_cast<int64_t>(got.as_string().size()) : 0;
  } else if (ctx->spec) {
    if (ctx->spec->plan) bytes = std::max<int64_t>(0, ctx->spec->plan->size());
    else if (ctx->spec->body.is_string()) bytes = static_cast<int64_t>(ctx->spec->body.as_string().size());
  }
  return true;
}

// A supplied fetch cannot be interrupted, so its limits are checked
// cooperatively: at each pull of the request body, at its return, and inside
// each read of its response stream. The clock is the binary feature's `now`.
// Connect runs until the fetch first pulls a chunk of the body or returns.
struct TransferClock {
  // Weak: the response stream this clock wraps is held by the context.
  std::weak_ptr<Context> ctx;
  int64_t connect = 0;
  int64_t idle = 0;
  int64_t start = 0;
  int64_t last = 0;
  bool moved = false;
  SdkErrorPtr expired;
  fopt::NowFn now;

  void check() {
    if (expired) throw expired;
    int64_t at = now();
    if (!moved && 0 < connect && connect < at - start) {
      expired = lapse("connect", connect);
    } else if (moved && 0 < idle && idle < at - last) {
      expired = lapse("idle", idle);
    }
    if (expired) throw expired;
  }

  SdkErrorPtr lapse(const std::string& kind, int64_t ms) {
    CtxPtr held = ctx.lock();
    if (held) return transferTimeout(held, kind, ms);
    auto err = std::make_shared<SdkError>("timeout", "File transfer " + kind + " timeout of " +
      std::to_string(ms) + "ms", nullptr);
    err->timeout = vmap({ { "kind", Value(kind) }, { "ms", Value(static_cast<long long>(ms)) } });
    return err;
  }

  void move() {
    moved = true;
    last = now();
  }
};
using TransferClockPtr = std::shared_ptr<TransferClock>;

inline Value callValue(const Value& fn, const Value& arg) {
  vs::Injection inj(Value::undef(), Value::undef());
  return fn.as_injector()(inj, arg, std::string(""), Value::undef());
}

inline Value timedReader(const TransferClockPtr& clock, const Value& source) {
  return Value(vs::Injector([clock, source](vs::Injection&, const Value& arg, const std::string&,
                                            const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) return callValue(source, arg);
    clock->check();
    Value chunk = callValue(source, Value::undef());
    clock->check();
    if (chunk.is_string() && !chunk.as_string().empty()) clock->move();
    return chunk;
  }));
}

inline Value transferTimedFetch(const CtxPtr& ctx, const Value& fetchdef,
                                const std::function<Value(const Value&)>& send) {
  auto clock = std::make_shared<TransferClock>();
  clock->ctx = ctx;
  clock->connect = transferLimit(ctx, "connect");
  clock->idle = transferLimit(ctx, "idle");
  if (0 >= clock->connect && 0 >= clock->idle) return send(fetchdef);
  clock->now = fopt::foptNow(transferOptions(ctx));
  clock->start = clock->now();

  Value def = vmap();
  if (fetchdef.is_map()) {
    for (const auto& kv : *fetchdef.as_map()) map_put(def, kv.first, kv.second);
  }
  Value body = getp(fetchdef, "body");
  if (body.is_injector()) map_put(def, "body", timedReader(clock, body));
  Value reopen = getp(fetchdef, "reopen");
  if (reopen.is_injector()) {
    map_put(def, "reopen", Value(vs::Injector([clock, reopen](vs::Injection&, const Value&,
        const std::string&, const Value&) -> Value {
      return timedReader(clock, callValue(reopen, Value::undef()));
    })));
  }

  Value res = send(def);
  Value stream = getp(res, "stream");
  try {
    clock->check();
  } catch (...) {
    if (stream.is_injector()) callValue(stream, Value("cancel"));
    throw;
  }
  if (!res.is_map()) return res;
  clock->move();
  if (!stream.is_injector()) return res;
  Value out = vmap();
  for (const auto& kv : *res.as_map()) map_put(out, kv.first, kv.second);
  map_put(out, "stream", Value(vs::Injector([clock, stream](vs::Injection&, const Value& arg,
      const std::string&, const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) return callValue(stream, arg);
    try {
      if (clock->expired) throw clock->expired;
      // The idle timer runs only while a read waits on the network: a reader
      // that has not asked for more is not an idle network.
      clock->last = clock->now();
      Value chunk = callValue(stream, Value::undef());
      clock->check();
      if (chunk.is_string() && !chunk.as_string().empty()) clock->move();
      return chunk;
    } catch (...) {
      if (clock->expired) callValue(stream, Value("cancel"));
      throw;
    }
  })));
  return out;
}

// ---- the hop rule, around whatever fetch is supplied -------------------------

inline void cleanAdd(CtxPtr ctx, const Value& value);
inline bool cleanKey(CtxPtr ctx, const Value& key);
inline Value cleanConfig(CtxPtr ctx);
inline std::string cleanString(const Value& cfg, const std::string& text);

constexpr int REDIRECT_MAX = 5;

// The scheme, the host as a URL writes it (its port only when not the
// scheme's own), and the host's name alone.
struct Origin {
  std::string scheme;
  std::string hostname;
  std::string host;
};

inline std::optional<Origin> originOf(const std::string& url) {
  std::size_t sep = url.find("://");
  if (std::string::npos == sep || 0 == sep) return std::nullopt;
  Origin o;
  o.scheme = lowerOf(url.substr(0, sep));
  std::string rest = url.substr(sep + 3);
  std::string auth = rest.substr(0, std::min(rest.find_first_of("/?#"), rest.size()));
  std::size_t at = auth.rfind('@');
  if (std::string::npos != at) auth = auth.substr(at + 1);
  auth = lowerOf(auth);
  if (auth.empty()) return std::nullopt;
  if ('[' == auth[0]) {
    std::size_t close = auth.find(']');
    o.hostname = std::string::npos == close ? auth : auth.substr(0, close + 1);
  } else {
    o.hostname = auth.substr(0, auth.find(':'));
  }
  std::string port = o.hostname.size() < auth.size() && ':' == auth[o.hostname.size()]
    ? auth.substr(o.hostname.size() + 1) : std::string();
  bool fallback = port.empty() || ("http" == o.scheme && "80" == port) ||
    ("https" == o.scheme && "443" == port);
  o.host = fallback ? o.hostname : auth;
  return o;
}

inline bool sameOrigin(const std::string& a, const std::string& b) {
  std::optional<Origin> x = originOf(a);
  std::optional<Origin> y = originOf(b);
  return x && y && x->scheme == y->scheme && x->host == y->host;
}

inline bool loopback(const Origin& o) {
  return "127.0.0.1" == o.hostname || "[::1]" == o.hostname || "localhost" == o.hostname;
}

// The binary feature's hosts option, read whether or not the feature is on.
inline std::vector<std::string> transferHosts(const CtxPtr& ctx) {
  std::vector<std::string> out;
  Value hosts = getp(transferOptions(ctx), "hosts");
  if (!hosts.is_list()) return out;
  for (const auto& h : *hosts.as_list()) {
    if (!h.is_string()) continue;
    std::string name = lowerOf(trimmed(h.as_string()));
    if (!name.empty()) out.push_back(name);
  }
  return out;
}

// Why a governed request may not take a redirect hop from `from` to `to`,
// else null.
inline const char* hopRefusal(const std::string& from, const std::string& to, bool upload,
                              const std::vector<std::string>& hosts) {
  std::optional<Origin> t = originOf(to);
  std::optional<Origin> f = originOf(from);
  if (!t || !f || ("http" != t->scheme && "https" != t->scheme)) return "it leaves http and https";
  if ("https" == f->scheme && "http" == t->scheme) return "it leaves https for http";
  if (f->scheme == t->scheme && f->host == t->host) return nullptr;
  bool listed = false;
  for (const auto& name : hosts) {
    if (name == t->hostname || name == t->host) listed = true;
  }
  if (upload && !listed) return "an upload never follows a redirect to another origin";
  if (!hosts.empty() && !listed) return "its host is not one the binary feature's hosts option names";
  if ("http" == t->scheme && !listed && !(loopback(*f) && loopback(*t))) {
    return "another origin is reached only over https";
  }
  return nullptr;
}

inline SdkErrorPtr redirectRefused(const CtxPtr& ctx, int status, const std::string& why) {
  return ctx->makeError("binary_redirect_refused", "The file transfer was answered by a redirect (" +
    std::to_string(status) + ") that it does not follow: " + why + ".");
}

inline std::string percentDecoded(const std::string& s) {
  std::string out;
  auto hex = [](char c) {
    return std::isdigit(static_cast<unsigned char>(c)) ? c - '0'
      : std::tolower(static_cast<unsigned char>(c)) - 'a' + 10;
  };
  for (std::size_t i = 0; i < s.size(); i++) {
    if ('%' == s[i] && i + 2 < s.size() && std::isxdigit(static_cast<unsigned char>(s[i + 1])) &&
        std::isxdigit(static_cast<unsigned char>(s[i + 2]))) {
      out += static_cast<char>(hex(s[i + 1]) * 16 + hex(s[i + 2]));
      i += 2;
    } else {
      out += '+' == s[i] ? ' ' : s[i];
    }
  }
  return out;
}

// A capability URL on another origin is a secret from the moment it is
// seen: the whole of it, and what its query carries.
inline void registerCapability(const CtxPtr& ctx, const std::string& url) {
  cleanAdd(ctx, Value(url));
  std::size_t sep = url.find("://");
  if (std::string::npos == sep) return;
  std::string rest = url.substr(sep + 3);
  std::size_t alen = std::min(rest.find_first_of("/?#"), rest.size());
  std::size_t at = rest.substr(0, alen).rfind('@');
  std::string tail = std::string::npos == at ? rest : rest.substr(at + 1);
  tail = tail.substr(0, tail.find('#'));
  cleanAdd(ctx, Value(tail));
  std::size_t q = tail.find('?');
  if (std::string::npos == q || q + 1 == tail.size()) return;
  std::string query = tail.substr(q + 1);
  cleanAdd(ctx, Value(query));
  std::size_t from = 0;
  while (from <= query.size()) {
    std::size_t amp = query.find('&', from);
    std::string pair = query.substr(from, std::string::npos == amp ? std::string::npos : amp - from);
    std::size_t eq = pair.find('=');
    if (std::string::npos != eq) {
      std::string v = percentDecoded(pair.substr(eq + 1));
      if (!v.empty()) cleanAdd(ctx, Value(v));
    }
    if (std::string::npos == amp) break;
    from = amp + 1;
  }
}

// Where a Location leads from the URL that answered with it (RFC 3986 5.2),
// or "" when it cannot be read as one.
inline std::string joinUrl(const std::string& base, const std::string& location) {
  for (char c : location) {
    if (static_cast<unsigned char>(c) <= 0x20 || 0x7f == c) return "";
  }
  std::string loc = location.substr(0, location.find('#'));
  std::size_t s = 0;
  while (s < loc.size() && (std::isalnum(static_cast<unsigned char>(loc[s])) ||
         (0 < s && std::string::npos != std::string("+-.").find(loc[s])))) {
    s++;
  }
  if (0 < s && s < loc.size() && ':' == loc[s] && std::isalpha(static_cast<unsigned char>(loc[0]))) {
    return loc;
  }
  std::size_t sep = base.find("://");
  if (std::string::npos == sep) return "";
  if (0 == loc.compare(0, 2, "//")) return base.substr(0, sep) + ":" + loc;
  std::size_t pathAt = sep + 3 + std::min(base.find_first_of("/?#", sep + 3) - (sep + 3),
                                          base.size() - (sep + 3));
  std::string prefix = base.substr(0, pathAt);
  std::string rest = base.substr(pathAt);
  std::string path = rest.substr(0, rest.find_first_of("?#"));
  std::string query = std::string::npos == rest.find('?') ? std::string()
    : rest.substr(rest.find('?'), rest.find('#') == std::string::npos ? std::string::npos
                  : rest.find('#') - rest.find('?'));
  std::size_t lq = loc.find('?');
  std::string lpath = loc.substr(0, lq);
  std::string lquery = std::string::npos == lq ? std::string() : loc.substr(lq);
  std::string merged;
  if (lpath.empty()) {
    merged = path.empty() ? "/" : path;
    if (std::string::npos == lq) lquery = query;
  } else if ('/' == lpath[0]) {
    merged = lpath;
  } else {
    std::size_t dir = path.rfind('/');
    merged = (std::string::npos == dir ? std::string("/") : path.substr(0, dir + 1)) + lpath;
  }
  std::vector<std::string> segs;
  std::size_t from = 1;
  bool trailing = false;
  while (from <= merged.size()) {
    std::size_t slash = merged.find('/', from);
    std::string seg = merged.substr(from, std::string::npos == slash ? std::string::npos : slash - from);
    bool last = std::string::npos == slash;
    if (".." == seg) {
      if (!segs.empty()) segs.pop_back();
      trailing = last;
    } else if ("." == seg) {
      trailing = last;
    } else {
      segs.push_back(seg);
      trailing = false;
    }
    if (last) break;
    from = slash + 1;
  }
  std::string out = prefix;
  for (const auto& seg : segs) out += "/" + seg;
  if (trailing || segs.empty()) out += "/";
  return out + lquery;
}

// A Location an answer gives on another origin than the request's names a
// resource there, such as an upload session: a capability from the moment
// the answer arrives.
inline void registerLocation(const CtxPtr& ctx, const std::string& requested, const Value& res) {
  std::string location = headerValue(getp(res, "headers"), "location");
  if (location.empty()) return;
  std::string to = joinUrl(requested, location);
  if (!to.empty() && originOf(to) && !sameOrigin(requested, to)) registerCapability(ctx, to);
}

// A request whose body was built from a binary source.
inline bool carriesFile(const CtxPtr& ctx) {
  return ctx && ((ctx->given && !ctx->given->empty()) ||
                 (ctx->lifted.is_map() && !ctx->lifted.as_map()->empty()));
}

// A transfer, or a request that carries a file: held to the hop rule
// whatever fetch is supplied.
inline bool governed(const CtxPtr& ctx, const Value& fetchdef) {
  return transferView(ctx, fetchdef).present || carriesFile(ctx);
}

// What another origin is not sent: the names every client drops, and
// whatever the SDK holds as a secret, by its name or by its value.
inline bool isCredential(const CtxPtr& ctx, const std::string& name, const Value& value) {
  std::string low = lowerOf(name);
  if ("authorization" == low || "cookie" == low || "proxy-authorization" == low) return true;
  if (cleanKey(ctx, Value(name))) return true;
  return value.is_string() && cleanString(cleanConfig(ctx), value.as_string()) != value.as_string();
}

struct Hop {
  enum Kind { Answer, Refuse, Follow } kind = Answer;
  std::string why;
  std::string next;
  bool toget = false;
  bool cross = false;
};

inline Hop hopRefused(const std::string& why) {
  Hop h;
  h.kind = Hop::Refuse;
  h.why = why;
  return h;
}

// What a governed request does with an answer: takes it, refuses it, or asks
// again where it points.
inline Hop nextHop(const CtxPtr& ctx, const std::string& url, const Value& def, const Value& res,
                   int hops) {
  Hop answer;
  TransferView view = transferView(ctx, def);
  bool file = carriesFile(ctx);
  std::string final = as_str(getp(res, "url"));
  if (is_true(getp(res, "redirected")) || (!final.empty() && !sameOrigin(url, final))) {
    return hopRefused("the transport followed a redirect itself");
  }
  Value s = getp(res, "status");
  int status = s.is_number() ? static_cast<int>(s.as_double()) : 0;
  bool moved = 301 == status || 302 == status || 303 == status || 307 == status || 308 == status;
  if (!moved) return answer;
  bool filed = !view.present && file && 303 != status;
  auto unfollowed = [&](const char* why) { return filed ? hopRefused(why) : answer; };
  std::string location = headerValue(getp(res, "headers"), "location");
  if (location.empty()) return unfollowed("it names no location");
  if (REDIRECT_MAX <= hops) return unfollowed("it is past the redirect limit");
  std::string next = joinUrl(url, location);
  if (next.empty()) return unfollowed("its location is not a URL");

  std::string method = as_str(getp(def, "method"));
  if (method.empty()) method = "GET";
  // As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
  bool toget = 303 == status ? !sameText(method, "GET") && !sameText(method, "HEAD")
    : sameText(method, "POST") && 307 != status && 308 != status;
  if (file && 303 != status && toget) {
    return hopRefused("it would send the request again without its file");
  }
  bool cross = !sameOrigin(url, next);
  bool body = !is_nullish(getp(def, "body"));
  std::string direction = view.present ? view.direction : (body && file) ? "write" : "";
  if (!direction.empty()) {
    if (cross) registerCapability(ctx, next);
    const char* why = hopRefusal(url, next, "write" == direction || body, transferHosts(ctx));
    if (nullptr == why && body && !toget && getp(def, "body").is_injector() &&
        !getp(def, "reopen").is_injector()) {
      why = "its body, a stream, cannot be sent again";
    }
    if (nullptr != why) return hopRefused(why);
  } else if (body && cross) {
    return answer;
  }
  Hop h;
  h.kind = Hop::Follow;
  h.next = next;
  h.toget = toget;
  h.cross = cross;
  return h;
}


// ---- faults inside a body (netsim's and the test feature's `body`) -------------

// `body: { cut: { after, times }, stall: { after, ms, times }, corrupt: { at,
// times } }`, each kind counted down per answer it applied to. The stall
// waits through the options' `sleep`.
class BodyFaults {
public:
  BodyFaults(const Value& spec, const Value& options) : spec_(spec.is_map() ? spec : Value::undef()),
      options_(options) {
    for (int i = 0; i < 3; i++) {
      Value fault = getp(spec_, KINDS[i]);
      left_[i] = fault.is_map() ? numericOption(getp(fault, "times"), 1) : 0;
    }
  }

  // A transfer's 2xx answer with a body of bytes or a stream, its body
  // faulted by each kind with times left; any other answer passes untouched
  // and spends nothing.
  Value apply(const CtxPtr& ctx, const Value& res, const Value& fetchdef) {
    if (!spec_.is_map() || !res.is_map()) return res;
    TransferView view = transferView(ctx, fetchdef);
    Value s = getp(res, "status");
    int status = s.is_number() ? static_cast<int>(s.as_double()) : 0;
    if (!view.present || status < 200 || 300 <= status) return res;
    Value stream = mapget(res, "stream");
    Value body = getp(res, "body");
    // A JSON answer carries text too: a whole body is the file's only on a read.
    bool bytes = body.is_string() && "read" == view.direction;
    if (!stream.is_injector() && !bytes) return res;
    auto b = std::make_shared<Faulty>();
    bool any = false;
    {
      std::lock_guard<std::mutex> hold(lock_);
      int64_t* marks[3] = { &b->cut, &b->stall, &b->corrupt };
      for (int i = 0; i < 3; i++) {
        if (0 < left_[i]) {
          left_[i]--;
          *marks[i] = numericOption(getp(getp(spec_, KINDS[i]), 2 == i ? "at" : "after"), 0);
          any = true;
        }
      }
    }
    if (!any) return res;
    if (0 <= b->stall) b->stallMs = numericOption(getp(getp(spec_, "stall"), "ms"), 0);
    b->inner = stream.is_injector() ? stream : Value::undef();
    if (!stream.is_injector()) b->whole = body;
    b->sleep = fopt::foptSleep(options_);
    Value out = vmap();
    for (const auto& kv : *res.as_map()) map_put(out, kv.first, kv.second);
    map_put(out, "stream", Value(vs::Injector([b](vs::Injection&, const Value& arg, const std::string&,
                                                   const Value&) -> Value { return b->next(arg); })));
    return out;
  }

private:
  static constexpr const char* KINDS[3] = { "cut", "stall", "corrupt" };

  struct Faulty {
    Value inner = Value::undef();
    Value whole = Value::undef();
    int64_t cut = -1;
    int64_t stall = -1;
    int64_t corrupt = -1;
    int64_t stallMs = 0;
    int64_t at = 0;
    bool stalled = false;
    std::string chunk;
    std::size_t chunkAt = 0;
    fopt::SleepFn sleep;

    Value cutError() const {
      return vmap({ { "error", Value("Simulated connection cut after " + std::to_string(cut) + " bytes") },
        { "code", Value("netsim_cut") } });
    }

    // The next piece: each chunk split at the marks, so a cut or a stall
    // falls on its byte whatever the chunking.
    Value next(const Value& arg) {
      if (arg.is_string() && "cancel" == arg.as_string()) {
        if (inner.is_injector()) callValue(inner, Value("cancel"));
        inner = Value::undef();
        whole = Value::undef();
        chunk.clear();
        chunkAt = 0;
        return Value::undef();
      }
      while (chunk.size() <= chunkAt) {
        Value got = Value::undef();
        if (inner.is_injector()) {
          got = callValue(inner, Value::undef());
          if (got.is_map()) return got;
        } else if (whole.is_string()) {
          got = whole;
          whole = Value::undef();
        }
        if (!got.is_string() || got.as_string().empty()) {
          chunk.clear();
          chunkAt = 0;
          if (0 <= cut && cut <= at) return cutError();
          return Value::undef();
        }
        chunk = got.as_string();
        chunkAt = 0;
      }
      if (0 <= cut && cut <= at) return cutError();
      if (0 <= stall && !stalled && stall <= at) {
        stalled = true;
        if (sleep) sleep(static_cast<int>(stallMs));
      }
      int64_t len = static_cast<int64_t>(chunk.size() - chunkAt);
      int64_t mark = -1;
      for (int64_t m : { cut, stall }) {
        if (at < m && m < at + len && (mark < 0 || m < mark)) mark = m;
      }
      int64_t take = mark < 0 ? len : mark - at;
      std::string piece = chunk.substr(chunkAt, static_cast<std::size_t>(take));
      if (0 <= corrupt && at <= corrupt && corrupt < at + take) {
        piece[static_cast<std::size_t>(corrupt - at)] =
          static_cast<char>(piece[static_cast<std::size_t>(corrupt - at)] ^ 0xff);
      }
      chunkAt += static_cast<std::size_t>(take);
      at += take;
      return Value(piece);
    }
  };

  Value spec_;
  Value options_;
  int64_t left_[3] = { 0, 0, 0 };
  std::mutex lock_;
};

using BodyFaultsPtr = std::shared_ptr<BodyFaults>;


}  // namespace util
}  // namespace sdk
