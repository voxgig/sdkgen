#include "transfer.hpp"

#include <atomic>

#include "option.hpp"
#include "origin.hpp"
#include "prepare_headers.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

Value transferOptions(const CtxPtr& ctx) {
  return ctx ? featureOptions(ctx, "binary") : Value::undef();
}

// options.feature.binary.connect / .idle in ms, with their defaults; 0 is off.
int64_t transferLimit(const CtxPtr& ctx, const std::string& name) {
  return numericOption(getp(transferOptions(ctx), name), "connect" == name ? 10000 : 30000);
}

bool typeMatches(const Value& declared, const std::string& answered) {
  std::string media = essence(as_str(declared));
  if (media.empty()) return false;
  return media == answered || "*/*" == media ||
    (2 <= media.size() && "/*" == media.substr(media.size() - 2) &&
     0 == answered.compare(0, media.size() - 1, media, 0, media.size() - 1));
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
bool declaredType(const Value& point, const std::string& answered) {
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

SdkErrorPtr transferTimeout(const CtxPtr& ctx, const std::string& kind, int64_t ms) {
  SdkErrorPtr err = ctx->makeError("timeout", std::string("File transfer ") +
    ("connect" == kind ? "did not start within its connect timeout"
                       : "moved no byte within its idle timeout") +
    " of " + std::to_string(ms) + "ms");
  err->timeout = vmap({ { "kind", Value(kind) }, { "ms", Value(static_cast<long long>(ms)) } });
  const auto lapsed = ctx->out.held.find("lapsed");
  if (ctx->out.held.end() != lapsed) {
    std::static_pointer_cast<std::atomic<bool>>(lapsed->second)->store(true);
  }
  return err;
}

bool sameText(const std::string& a, const std::string& b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); i++) {
    if (ascii::lower(a[i]) !=
        ascii::lower(b[i])) return false;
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

Value timedReader(const TransferClockPtr& clock, const Value& source) {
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

bool loopback(const Origin& o) {
  return "127.0.0.1" == o.hostname || "[::1]" == o.hostname || "localhost" == o.hostname;
}

// Why a governed request may not take a redirect hop from `from` to `to`,
// else null.
const char* hopRefusal(const std::string& from, const std::string& to, bool upload,
                       const std::vector<std::string>& hosts) {
  std::optional<Origin> t = originParts(to);
  std::optional<Origin> f = originParts(from);
  if (!t || !f || ("http" != t->scheme && "https" != t->scheme)) return "it leaves http and https";
  if ("https" == f->scheme && "http" == t->scheme) return "it leaves https for http";
  if (sameOrigin(from, to)) return nullptr;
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

std::string percentDecoded(const std::string& s) {
  std::string out;
  auto hex = [](char c) {
    return ascii::digit(c) ? c - '0'
      : ascii::lower(c) - 'a' + 10;
  };
  for (std::size_t i = 0; i < s.size(); i++) {
    if ('%' == s[i] && i + 2 < s.size() && ascii::xdigit(s[i + 1]) &&
        ascii::xdigit(s[i + 2])) {
      out += static_cast<char>(hex(s[i + 1]) * 16 + hex(s[i + 2]));
      i += 2;
    } else {
      out += '+' == s[i] ? ' ' : s[i];
    }
  }
  return out;
}

// The shortest text in a URL's query that is taken for a secret by its length.
constexpr std::size_t SECRET_LENGTH = 16;

constexpr const char* MEDIA_TYPE[] = {
  "application/", "audio/", "font/", "image/", "message/", "model/", "multipart/", "text/", "video/",
};

// By its name, or as text too long for a word. A signed URL states plain values
// too, such as `host` and `3600`, which a mask would hide wherever they occur.
bool secretValue(const CtxPtr& ctx, const std::string& name, const std::string& value) {
  return cleanKey(ctx, Value(name)) || (SECRET_LENGTH <= characters(value) &&
    std::none_of(value.begin(), value.end(), ascii::space) &&
    std::none_of(std::begin(MEDIA_TYPE), std::end(MEDIA_TYPE),
      [&value](const char* kind) { return 0 == value.rfind(kind, 0); }));
}

// A capability URL on another origin is a secret of this call from the moment
// it is seen.
void registerCapability(const CtxPtr& ctx, const std::string& url) {
  for (const std::string& form : capabilityForms(ctx, url)) cleanAddCall(ctx, Value(form));
}

// A request whose body was built from a binary source.
bool carriesFile(const CtxPtr& ctx) {
  return ctx && ((ctx->given && !ctx->given->empty()) ||
                 (ctx->lifted.is_map() && !ctx->lifted.as_map()->empty()));
}

Hop hopRefused(const std::string& why) {
  Hop h;
  h.kind = Hop::Refuse;
  h.why = why;
  return h;
}

}  // namespace

TransferView transferView(const CtxPtr& ctx, const Value& fetchdef) {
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

// Digits only, within a safe integer: -1 for anything else, -2 for digits
// that do not fit.
int64_t digitsOf(const std::string& s) {
  if (s.empty()) return -1;
  for (char c : s) {
    if (!ascii::digit(c)) return -1;
  }
  int64_t v = 0;
  for (char c : s) {
    if ((SAFE_MAX - (c - '0')) / 10 < v) return -2;
    v = v * 10 + (c - '0');
  }
  return v;
}

std::string trimmed(const std::string& s) {
  std::size_t a = s.find_first_not_of(" \t\r\n");
  if (std::string::npos == a) return "";
  return s.substr(a, s.find_last_not_of(" \t\r\n") - a + 1);
}

HeaderInt headerInteger(const Value& headers, const std::string& name, int64_t& out) {
  int64_t v = digitsOf(trimmed(headerValue(headers, name)));
  if (-2 == v) return HeaderInt::Unfit;
  if (v < 0) return HeaderInt::Absent;
  out = v;
  return HeaderInt::Stated;
}

std::optional<ContentRange> contentRange(const std::string& header) {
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
bool rangeAnswered(const BinaryTransfer& t, const ContentRange& answered) {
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
SdkErrorPtr bodyFailure(const CtxPtr& ctx, const SdkErrorPtr& err, int64_t count,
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

std::string essence(const std::string& type) {
  return lowerOf(trimmed(type.substr(0, type.find(';'))));
}

// The codings an answer lists, "" where it lists none but identity.
std::string contentCoding(const Value& headers) {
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

// What a file answer must be before a byte of it is taken: uncoded where
// identity holds, and of a type the operation declares. Its essence.
std::string answeredFile(const CtxPtr& ctx, const Value& headers, bool identity) {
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
SdkErrorPtr lengthFailure(const CtxPtr& ctx, int64_t count, int64_t length, bool ended) {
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
std::string cutUtf8(const std::string& text, std::size_t max) {
  if (text.size() <= max) return text;
  std::size_t n = max;
  while (0 < n && 0x80 == (static_cast<unsigned char>(text[n]) & 0xC0)) n--;
  return text.substr(0, n);
}

// A method that may be sent again, or a request the idempotency feature keyed.
bool transferIdempotent(const CtxPtr& ctx, const Value& fetchdef) {
  std::string method = as_str(getp(fetchdef, "method"));
  if (method.empty()) method = "GET";
  for (const char* safe : { "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE" }) {
    if (sameText(method, safe)) return true;
  }
  std::string name = ctx ? as_str(featureOption(ctx, "idempotency", "header")) : "";
  if (name.empty()) name = "idempotency-key";
  Value headers = getp(fetchdef, "headers");
  if (!headers.is_map()) return false;
  for (const auto& kv : *headers.as_map()) {
    if (sameText(kv.first, name)) return true;
  }
  return false;
}

SdkErrorPtr bodySpent(const CtxPtr& ctx, const Value& res, const SdkErrorPtr& err,
                      const std::string& again) {
  const Value stated = getp(res, "status");
  const int status = stated.is_number() ? static_cast<int>(stated.as_double()) : -1;
  const std::string failed = err ? err->getMessage()
    : 0 <= status ? "status " + std::to_string(status) : std::string("no response");
  SdkErrorPtr out = ctx->makeError("binary_source_spent", "The request failed (" + failed +
    ") and is not " + again + ": its body is a stream, which cannot be sent again.");
  if (err) {
    out->cause = err;
  } else {
    out->cause = std::make_shared<SdkError>("request_status", failed, nullptr);
    out->cause->status = status;
  }
  return out;
}

std::optional<Value> resend(const Value& fetchdef) {
  if (!getp(fetchdef, "body").is_injector()) return fetchdef;
  const Value reopen = getp(fetchdef, "reopen");
  if (!reopen.is_injector()) return std::nullopt;
  Value def = vmap();
  for (const auto& kv : *fetchdef.as_map()) map_put(def, kv.first, kv.second);
  map_put(def, "body", callValue(reopen, Value::undef()));
  return def;
}

// The bytes the call's transfer moved, never the bytes; false for none;
// -1 for a stream() handed to the caller, whose bytes are read after.
bool transferMoved(const CtxPtr& ctx, std::string& slot, std::string& direction,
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

Value callValue(const Value& fn, const Value& arg) {
  vs::Injection inj(Value::undef(), Value::undef());
  return fn.as_injector()(inj, arg, std::string(""), Value::undef());
}

void cancelBody(const Value& answer) {
  Value stream = getp(answer, "stream");
  if (stream.is_injector()) callValue(stream, Value("cancel"));
}

Value transferTimedFetch(const CtxPtr& ctx, const Value& fetchdef,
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
    cancelBody(res);
    throw;
  }
  if (!res.is_map()) return res;
  clock->move();
  if (!stream.is_injector()) return res;
  // The answer's stream is let go once, whoever asks for it first.
  auto released = std::make_shared<bool>(false);
  auto release = [stream, released]() {
    if (*released) return Value::undef();
    *released = true;
    return callValue(stream, Value("cancel"));
  };
  Value out = vmap();
  for (const auto& kv : *res.as_map()) map_put(out, kv.first, kv.second);
  map_put(out, "stream", Value(vs::Injector([clock, stream, release](vs::Injection&, const Value& arg,
      const std::string&, const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) return release();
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
      if (clock->expired) release();
      throw;
    }
  })));
  return out;
}

std::optional<Origin> originParts(const std::string& url) {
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

bool sameOrigin(const std::string& a, const std::string& b) {
  const std::string origin = originOf(a);
  return !origin.empty() && origin == originOf(b);
}

// The binary feature's hosts option, read whether or not the feature is on.
std::vector<std::string> transferHosts(const CtxPtr& ctx) {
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

SdkErrorPtr redirectRefused(const CtxPtr& ctx, int status, const std::string& why) {
  return ctx->makeError("binary_redirect_refused", "The file transfer was answered by a redirect (" +
    std::to_string(status) + ") that it does not follow: " + why + ".");
}

// Where a Location leads from the URL that answered with it (RFC 3986 5.2),
// or "" when it cannot be read as one.
std::string joinUrl(const std::string& base, const std::string& location) {
  for (char c : location) {
    if (static_cast<unsigned char>(c) <= 0x20 || 0x7f == c) return "";
  }
  std::string loc = location.substr(0, location.find('#'));
  std::size_t s = 0;
  while (s < loc.size() && (ascii::alnum(loc[s]) ||
         (0 < s && std::string::npos != std::string("+-.").find(loc[s])))) {
    s++;
  }
  if (0 < s && s < loc.size() && ':' == loc[s] && ascii::alpha(loc[0])) {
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

// What a capability URL holds that is a secret: the whole of it, its query, and
// each value there that may be one.
std::vector<std::string> capabilityForms(const CtxPtr& ctx, const std::string& url) {
  const std::size_t sep = url.find("://");
  std::string rest = std::string::npos == sep ? url : url.substr(sep + 3);
  rest = rest.substr(0, rest.find('#'));
  const std::size_t at = rest.substr(0, rest.find_first_of("/?")).rfind('@');
  if (std::string::npos != at) rest = rest.substr(at + 1);
  std::vector<std::string> forms{ url, rest };
  const std::size_t mark = rest.find('?');
  if (std::string::npos == mark) return forms;
  const std::string query = rest.substr(mark + 1);
  forms.push_back(query);
  for (std::size_t from = 0; from < query.size();) {
    const std::size_t end = std::min(query.find('&', from), query.size());
    const std::string pair = query.substr(from, end - from);
    const std::size_t eq = std::min(pair.find('='), pair.size());
    const std::string value = percentDecoded(pair.substr(std::min(eq + 1, pair.size())));
    if (secretValue(ctx, percentDecoded(pair.substr(0, eq)), value)) forms.push_back(value);
    from = end + 1;
  }
  return forms;
}

// A Location an answer gives on another origin than the request's names a
// resource there, such as an upload session: a capability from the moment
// the answer arrives.
void registerLocation(const CtxPtr& ctx, const std::string& requested, const Value& res) {
  std::string location = headerValue(getp(res, "headers"), "location");
  if (location.empty()) return;
  std::string to = joinUrl(requested, location);
  if (!to.empty() && originParts(to) && !sameOrigin(requested, to)) registerCapability(ctx, to);
}

// A transfer, or a request that carries a file: held to the hop rule
// whatever fetch is supplied.
bool governed(const CtxPtr& ctx, const Value& fetchdef) {
  return transferView(ctx, fetchdef).present || carriesFile(ctx);
}

// What another origin is not sent: a secret, by its name or by its value.
bool isCredential(const CtxPtr& ctx, const std::string& name, const Value& value) {
  std::string low = lowerOf(name);
  if ("authorization" == low || "cookie" == low || "proxy-authorization" == low) return true;
  return cleanSecret(ctx, Value(name), headerText(name, value));
}

// What a governed request does with an answer: takes it, refuses it, or asks
// again where it points.
Hop nextHop(const CtxPtr& ctx, const std::string& url, const Value& def, const Value& res,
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

}  // namespace util
}  // namespace sdk
