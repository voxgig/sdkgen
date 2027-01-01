// ProjectName SDK — core runtime types.
//
// The whole pipeline type graph (mirrors the java core/* classes): the
// swappable Utility function bundle, the per-operation Context, the
// transport Spec/Response/Result, the Feature/Entity contracts and the
// SdkClient/EntityBase bases. Shared-mutable objects are held by
// std::shared_ptr so mutations are visible through every alias (the same
// reference semantics the java donor gets from GC references); the JSON
// data model is the vendored voxgig struct Value.

#ifndef SDK_CORE_TYPES_HPP
#define SDK_CORE_TYPES_HPP

// A library that binds to an SDK reads this name to learn that one is in scope.
#define SDK_CORE_TYPES_HPP

#include <algorithm>
#include <atomic>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <ostream>
#include <shared_mutex>
#include <stdexcept>
#include <string>
#include <vector>

#include "struct.hpp"

namespace sdk {

// ---- forward declarations --------------------------------------------

class SdkError;
class Control;
class Spec;
class Response;
class Result;
class Operation;
class Point;
class Entity;
class Feature;
class Utility;
class Context;
class SdkClient;
struct BinaryApi;

using SdkErrorPtr = std::shared_ptr<SdkError>;
using ControlPtr = std::shared_ptr<Control>;
using SpecPtr = std::shared_ptr<Spec>;
using ResponsePtr = std::shared_ptr<Response>;
using ResultPtr = std::shared_ptr<Result>;
using OperationPtr = std::shared_ptr<Operation>;
using EntityPtr = std::shared_ptr<Entity>;
using FeaturePtr = std::shared_ptr<Feature>;
using UtilityPtr = std::shared_ptr<Utility>;
using CtxPtr = std::shared_ptr<Context>;

// Shared by every context of one client, so by requests on several threads.
struct OpMap {
  std::mutex lock;
  std::map<std::string, OperationPtr> ops;
};
using OpMapPtr = std::shared_ptr<OpMap>;

// An option as the generated table holds it (schema.hpp's option_json): its
// slot, the path a caller sets it at, the generator's path where the model
// moved it, the earlier paths a caller is refused at, its flags, and for an
// option that is off, its default and whether it is retired.
// The form an earlier release took an option in: where, of what kind, and
// the code and words a caller who sets it so is refused with.
struct OptionEarlier {
  std::string at;
  std::string from;
  std::string code;
  std::string text;
};

struct OptionEntry {
  std::string id;
  size_t slot = 0;
  std::string path;
  std::string home;
  std::vector<std::string> was;
  bool active = false;
  bool required = false;
  bool secret = false;
  Value retired = Value::undef();
  // Why no scheme of the SDK reads a value set here.
  Value unused = Value::undef();
  std::optional<OptionEarlier> earlier;
  Value dflt = Value::undef();
  Value example = Value::undef();
  std::string feature;
  std::string key;
  Value (*derive)(const Value& options) = nullptr;
};

// The slots after the options, which make-options derives.
struct OptionDerivedEntries {
  const OptionEntry* featureorder;
  const OptionEntry* testmode;
  const OptionEntry* set;
  const OptionEntry* allowmethod;
  const OptionEntry* allowop;
  const OptionEntry* server;
};

// Generated (core/config.hpp) — the embedded API config + feature factory.
inline Value makeConfig();
inline const Value& sharedConfig();
inline FeaturePtr makeFeature(const std::string& name);

// Defined in utility/utility.cpp; wires the Utility function fields.
void register_all(Utility& u);

// Utilities the inline code below calls, compiled into libsdk.a.
namespace util {
struct CleanLinks;
const OptionEntry* OPTION(const std::string& id);
const OptionDerivedEntries& DERIVED();
Value option(const CtxPtr& ctx, const OptionEntry* entry);
Value featureOption(const CtxPtr& ctx, const std::string& name, const std::string& key);
std::string featurePath(const std::string& name, const std::string& key);
std::string optionPath(const std::string& id);
bool allows(const Value& set, const std::string& item);
[[deprecated("use allows(allowSet(names), item)")]]
bool allowed(const Value& names, const std::string& item);
std::string allowText(const Value& list);
std::string headerValue(const Value& headers, const std::string& name);
Value copied(const Value& val);
Value directArgs(const CtxPtr& ctx, const Value& given);
Value directCtrl(const Value& fetchargs);
bool isBinaryResponse(const Value& point, const std::string& declared);
bool isEventStream(int status, const Value& headers);
std::string graphqlErrorCode(const Value& gqlerr);
void cancelBody(const Value& answer);
using Fetcher = std::function<Value(CtxPtr, const std::string&, const Value&)>;
Fetcher bareGuard(Fetcher inner);
SdkErrorPtr unreadableBody(CtxPtr ctx, int status, const Value& headers, const Value& text,
                           const Value& sent, SdkErrorPtr failed);
SdkErrorPtr bodyError(CtxPtr ctx, int status, const Value& headers, const Value& sent,
                      SdkErrorPtr failed, std::exception_ptr raised);
}  // namespace util

// ---- Helpers ----------------------------------------------------------

namespace Helpers {

inline int toInt(const Value& v) { return v.is_number() ? static_cast<int>(v.as_int()) : -1; }
inline long long toLong(const Value& v, long long def) {
  return v.is_number() ? static_cast<long long>(v.as_int()) : def;
}
inline Value toMapAny(const Value& v) { return v.is_map() ? v : Value::undef(); }

SdkErrorPtr unsupportedOp(const std::string& opname, const std::string& entityname);

} // namespace Helpers

// ---- the resume token -------------------------------------------------

// A kept partial download's token: plain data, never bytes or a path.
// `part` is the partial's base name beside the destination; `sha256` binds
// its content; `match` holds the record's match, each value as its text.
// Request data is a closed value union, so the token is a record of its own,
// and its value and JSON forms are helpers.
struct BinaryResumeToken {
  std::string entity;
  std::map<std::string, std::string> match;
  std::string slot;
  std::string part;
  int64_t offset = 0;
  int64_t size = 0;
  std::string etag;
  std::string sha256;

  bool operator==(const BinaryResumeToken& o) const {
    return entity == o.entity && match == o.match && slot == o.slot && part == o.part &&
      offset == o.offset && size == o.size && etag == o.etag && sha256 == o.sha256;
  }
  bool operator!=(const BinaryResumeToken& o) const { return !(*this == o); }

  // A match's value as the token holds it.
  static std::string matchText(const Value& v) {
    return v.is_string() ? v.as_string() : vs::jsonify(v, 0);
  }

  static std::map<std::string, std::string> matchOf(const Value& match) {
    std::map<std::string, std::string> out;
    if (match.is_map()) {
      for (const auto& kv : *match.as_map()) {
        if (!kv.second.is_undef()) out[kv.first] = matchText(kv.second);
      }
    }
    return out;
  }

  Value toValue() const {
    Value m = vmap();
    for (const auto& kv : match) map_put(m, kv.first, Value(kv.second));
    return vmap({ { "binary$", Value("resume") }, { "entity", Value(entity) }, { "match", m },
      { "slot", Value(slot) }, { "part", Value(part) }, { "offset", Value(offset) },
      { "size", Value(size) }, { "etag", Value(etag) }, { "sha256", Value(sha256) } });
  }

  std::string json() const { return vs::jsonify(toValue(), 0); }

  // A token read back from its value form: nothing where the value is not a
  // resume token's. A number that is not a whole one reads as -1, which no
  // check passes.
  static std::optional<BinaryResumeToken> fromValue(const Value& v) {
    if (!v.is_map() || "resume" != as_str(getp(v, "binary$"))) return std::nullopt;
    auto whole = [](const Value& n) -> int64_t {
      if (n.is_int()) return n.as_int();
      if (n.is_double() && n.as_double() == static_cast<double>(static_cast<int64_t>(n.as_double())) &&
          n.as_double() < 9007199254740992.0 && -9007199254740992.0 < n.as_double()) {
        return static_cast<int64_t>(n.as_double());
      }
      return -1;
    };
    BinaryResumeToken t;
    t.entity = as_str(getp(v, "entity"));
    t.match = matchOf(getp(v, "match"));
    t.slot = as_str(getp(v, "slot"));
    t.part = as_str(getp(v, "part"));
    t.offset = whole(getp(v, "offset"));
    t.size = whole(getp(v, "size"));
    t.etag = as_str(getp(v, "etag"));
    t.sha256 = as_str(getp(v, "sha256"));
    return t;
  }

  static std::optional<BinaryResumeToken> parse(const std::string& json) {
    return fromValue(vs::parse_json(json));
  }
};

// An upload session's token: plain data, and a capability. `size` is -1
// where it is not known; an empty `url` or `sha256` is none; `refused` is the
// status its target refused the upload with, else 0. Request data is a closed
// value union, so the token is a record of its own.
struct BinarySessionToken {
  std::string entity;
  std::string dialect;
  std::map<std::string, std::string> match;
  int64_t offset = 0;
  int64_t size = -1;
  std::string url;
  std::string sha256;
  int refused = 0;

  Value toValue() const {
    Value m = vmap();
    for (const auto& kv : match) map_put(m, kv.first, Value(kv.second));
    Value v = vmap({ { "binary$", Value("session") }, { "entity", Value(entity) },
      { "dialect", Value(dialect) }, { "match", m }, { "offset", Value(offset) } });
    if (0 <= size) map_put(v, "size", Value(size));
    if (!url.empty()) map_put(v, "url", Value(url));
    if (!sha256.empty()) map_put(v, "sha256", Value(sha256));
    if (0 != refused) map_put(v, "refused", Value(refused));
    return v;
  }

  std::string json() const { return vs::jsonify(toValue(), 0); }

  // A token read back from its value form: nothing where the struct cannot
  // hold it (not a session's, a match that is not a map of scalars, a number
  // that is not whole, a size below zero). An offset below zero is held, and
  // resume() refuses it.
  static std::optional<BinarySessionToken> fromValue(const Value& v) {
    if (!v.is_map() || "session" != as_str(getp(v, "binary$"))) return std::nullopt;
    auto whole = [](const Value& n, int64_t& out) {
      if (n.is_int()) {
        out = n.as_int();
        return true;
      }
      if (n.is_double() && n.as_double() == static_cast<double>(static_cast<int64_t>(n.as_double())) &&
          n.as_double() < 9007199254740992.0 && -9007199254740992.0 < n.as_double()) {
        out = static_cast<int64_t>(n.as_double());
        return true;
      }
      return false;
    };
    auto text = [](const Value& t) { return t.is_undef() || t.is_string(); };
    Value entity = getp(v, "entity"), dialect = getp(v, "dialect"), match = getp(v, "match");
    Value url = getp(v, "url"), sha = getp(v, "sha256"), size = getp(v, "size");
    if (!entity.is_string() || !dialect.is_string() || !match.is_map() || !text(url) || !text(sha)) {
      return std::nullopt;
    }
    BinarySessionToken t;
    for (const auto& kv : *match.as_map()) {
      if (kv.second.is_map() || kv.second.is_list()) return std::nullopt;
      if (!is_nullish(kv.second)) t.match[kv.first] = BinaryResumeToken::matchText(kv.second);
    }
    if (!whole(getp(v, "offset"), t.offset)) return std::nullopt;
    if (!is_nullish(size) && (!whole(size, t.size) || t.size < 0)) return std::nullopt;
    t.entity = entity.as_string();
    t.dialect = dialect.as_string();
    t.url = as_str(url);
    t.sha256 = as_str(sha);
    Value refused = getp(v, "refused");
    int64_t status = 0;
    if (!is_nullish(refused)) t.refused = whole(refused, status) && 0 != status ? static_cast<int>(status) : -1;
    return t;
  }

  static std::optional<BinarySessionToken> parse(const std::string& json) {
    return fromValue(vs::parse_json(json));
  }
};

// What the SDK knows of one upload session, kept on its entity instance for
// as long as that lives: where the create said it is, and how far it has
// gone. -1 and "" are not known; `refused` is 0 for an upload that was not.
struct BinarySessionState {
  std::string location;
  std::string origin;
  int64_t size = -1;
  int64_t offset = -1;
  std::string sha256;
  bool resumed = false;
  int refused = 0;
};

// A session entity's model fact: its dialect and the operations it runs.
struct BinarySessionDef {
  std::string dialect;
  std::string append;
  std::string offset;
};

// ---- SdkError ---------------------------------------------------------

class SdkError : public std::runtime_error {
public:
  std::string sdk = "ProjectName";
  std::string code;
  std::string msg;
  // Reachable for a debugger, never printed: the context holds the live
  // spec and options, and an error is what gets logged (ADR-003).
  Context* ctx = nullptr;
  int status = -1;
  // Masked plain-data copies, never the live Result/Spec: masking them can
  // never mask the pipeline's own request.
  Value result = Value::undef();
  Value spec = Value::undef();
  // A file transfer's lapsed limit, {kind, ms}; undef otherwise.
  Value timeout = Value::undef();
  // The failure this error reports, else null.
  std::shared_ptr<SdkError> cause;
  // A failed save()'s token, where it kept its partial; never named `token`,
  // which the clean sweep masks whole.
  std::shared_ptr<BinaryResumeToken> resume;

  SdkError(const std::string& code_, const std::string& msg_, Context* ctx_)
      : std::runtime_error(msg_), code(code_), msg(msg_), ctx(ctx_) {}

  const char* what() const noexcept override { return msg.c_str(); }
  const std::string& getMessage() const { return msg; }
  // A GraphQL server says so in its errors, under any status.
  bool notFound() const { return 404 == status || "request_notfound" == code; }

  // What makeError attached is already cleaned; the context is not part of
  // the record.
  Value toValue() const {
    Value o = vmap();
    map_put(o, "sdk", Value(sdk));
    map_put(o, "code", Value(code));
    map_put(o, "message", Value(msg));
    map_put(o, "status", Value(status));
    if (!result.is_undef()) map_put(o, "result", result);
    if (!spec.is_undef()) map_put(o, "spec", spec);
    if (resume) map_put(o, "resume", resume->toValue());
    return o;
  }

  std::string to_string() const { return sdk + "Error " + vs::jsonify(toValue(), 0); }
};

inline std::ostream& operator<<(std::ostream& os, const SdkError& err) {
  return os << err.to_string();
}

// ---- Control ----------------------------------------------------------

class Control {
public:
  // Tri-state: undef (default: throw), true, or false (return fallback data).
  Value throwing = Value::undef();
  SdkErrorPtr err;
  Value explain = Value::undef(); // map when explain-capture is active
  std::string actor = "";
  Value paging = Value::undef();
  // A binary handle's {slot, direction}: a map when supplied. A read leaves
  // the body under `bytes`, a string holding them.
  Value transfer = Value::undef();
  // Cancels the request: a func Value answering true once cancelled, such as
  // cancelSignal() over a flag another thread sets.
  Value signal = Value::undef();

  bool cancelled() const;
  // One of the point's declared response types, sent as Accept; empty for none.
  std::string accept = "";
  // Headers for this call alone, over the client's headers option; a null
  // value removes the client's header of that name.
  Value headers = Value::undef();
};

// True once `signal` (a func Value, as above) answers true.
inline bool signalCancelled(const Value& signal) {
  if (!signal.is_injector()) return false;
  vs::Injection inj(Value::undef(), Value::undef());
  Value answer = signal.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
  return answer.is_bool() && answer.as_bool();
}

inline bool Control::cancelled() const { return signalCancelled(signal); }

// A signal reading the flag: set it, from any thread, to cancel.
inline Value cancelSignal(std::shared_ptr<std::atomic<bool>> flag) {
  vs::Injector fn = [flag](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    return Value(flag->load());
  };
  return Value(fn);
}

// ---- Binary sources ---------------------------------------------------
//
// `Value` has no variant for a source or for bytes held as bytes, so a
// source travels as a typed argument BESIDE the data (createWith and its
// siblings), never inside it. A string is content, never a path.

// The content of a stream or path source, read one attempt at a time. A
// failure is thrown as an SdkErrorPtr.
class BinaryReader {
public:
  virtual ~BinaryReader() = default;
  std::string kind;     // "stream" | "path"
  int64_t size = -1;    // -1: not known
  bool replayable = false;
  bool spent = false;   // not replayable, and read
  virtual void start(const CtxPtr& ctx) = 0;
  // An attempt from `offset`: a source that can be read again opens there; a
  // stream reads past the bytes before it, once. start() is startAt(0).
  virtual void startAt(const CtxPtr& ctx, int64_t offset) {
    if (0 != offset) {
      throw std::make_shared<SdkError>("binary_source_refused", "This source cannot be opened at "
        "an offset.", ctx.get());
    }
    start(ctx);
  }
  // The next chunk, empty at the end.
  virtual std::string read(const CtxPtr& ctx) = 0;
  virtual void close() {}
};

// File content a caller hands the SDK, owned. The bytes are a std::string,
// the byte container the request body and system.fetch already carry. A
// stream or path source carries its reader instead.
class BinarySource {
public:
  std::string data;
  std::optional<std::string> name;
  std::optional<std::string> type;
  std::shared_ptr<BinaryReader> reader;

  int64_t size() const {
    return reader ? reader->size : static_cast<int64_t>(data.size());
  }

  // A source serialised anywhere is described, never copied, and never
  // names a path or a name.
  Value describe() const {
    Value desc = vmap();
    map_put(desc, "binary$", Value(reader ? reader->kind : std::string("bytes")));
    if (0 <= size()) map_put(desc, "size", Value(static_cast<long long>(size())));
    if (type) map_put(desc, "type", Value(*type));
    return desc;
  }
};

// The sources of a create, update or patch, by field name. A repeated name
// is a list of files; the name `$body` is a raw body.
using BinarySources = std::vector<std::pair<std::string, BinarySource>>;

namespace binary {

// The one source core builds: bytes, or a string's own bytes. An empty type
// is no type.
inline BinarySource bytes(std::string data, std::optional<std::string> name = std::nullopt,
                          std::optional<std::string> type = std::nullopt) {
  BinarySource src;
  src.data = std::move(data);
  src.name = std::move(name);
  if (type && !type->empty()) src.type = std::move(type);
  return src;
}

inline BinarySource bytes(const std::vector<uint8_t>& data,
                          std::optional<std::string> name = std::nullopt,
                          std::optional<std::string> type = std::nullopt) {
  return bytes(std::string(data.begin(), data.end()), std::move(name), std::move(type));
}

}  // namespace binary

// What the server said of a transfer: plain data.
struct BinaryInfo {
  int status = -1;
  std::optional<std::string> name;
  int64_t size = -1;
  std::optional<std::string> type;
  std::optional<std::string> etag;
  std::optional<std::string> digest; // the algorithm offered
  // "coded" when the answer's coding kept the digest unverified.
  std::optional<std::string> digestReason;
  bool verified = false;
  bool ranged = false;
  int64_t start = 0;
  int64_t end = 0;
  int64_t total = -1;
};

// The transfer record: the handle's call, as the operation's own pipeline
// sees it (ctx->transfer), shared by the handle's call.
struct BinaryTransfer {
  std::string slot;
  std::string direction;
  int64_t count = 0;
  int64_t total = -1;
  int attempt = 0;
  int status = -1;
  bool ranged = false;
  int64_t start = 0;
  int64_t length = 0;
  int64_t last = 0; // > 0: the last bytes
  std::optional<std::string> ifMatch;
  std::optional<std::string> ifNoneMatch;
  bool acceptWhole = false;
  std::optional<std::string> reprDigest;
  std::optional<BinaryInfo> info;
  // A resume's own fields: If-Range on a read, the partial kept on a final
  // failure, whether the last answer restarted the file, and the token a
  // save() continues.
  std::optional<std::string> ifRange;
  bool keepPartial = false;
  std::optional<bool> restarted;
  std::optional<BinaryResumeToken> resumeFrom;
  // An upload session's run: the dialect's headers, lowercase, which the
  // feature sends, and the answer's headers, which it records.
  struct Session {
    std::string dialect;
    std::string phase; // "offset" | "append"
    std::map<std::string, std::string> headers;
    std::optional<std::map<std::string, std::string>> answer;
  };
  std::optional<Session> session;
  // A stream() handed to the caller: its bytes are read after the record,
  // so it carries no count.
  bool streamed = false;
  // The feature's copy of a response body, called by the raw reader.
  std::function<void(const CtxPtr&)> receive;
  std::function<void(bool)> tick;
  const void* owner = nullptr;
};
using BinaryTransferPtr = std::shared_ptr<BinaryTransfer>;

// The record as a function value for ctrl.transfer, and back.
struct BinaryTransferBox {
  BinaryTransferPtr transfer;
  Value operator()(vs::Injection&, const Value&, const std::string&, const Value&) const {
    return Value::undef();
  }
};

inline Value binaryTransferValue(const BinaryTransferPtr& t) {
  return Value(vs::Injector(BinaryTransferBox{ t }));
}

inline BinaryTransferPtr binaryTransferOf(const Value& v) {
  if (!v.is_injector()) return nullptr;
  const BinaryTransferBox* box = v.as_injector().target<BinaryTransferBox>();
  return nullptr == box ? nullptr : box->transfer;
}

// A cancellation flag for ctrl.signal: the transfer stops at its next chunk
// once it is set. The flag is shared with the caller.
inline Value binarySignal(std::shared_ptr<std::atomic<bool>> flag) {
  return Value(vs::Injector([flag](vs::Injection&, const Value&, const std::string&,
                                   const Value&) -> Value { return Value(flag->load()); }));
}

// A download as it arrives (the stream plugin). Its last read verifies the
// length and the digest; an empty chunk is the end.
class BinaryReadStream {
public:
  std::function<std::string()> next;
  std::function<std::optional<BinaryInfo>()> info;
  std::function<void()> cancel;
};
using BinaryReadStreamPtr = std::shared_ptr<BinaryReadStream>;

// A body streamed from its parts, part by part per attempt (7.4).
class BodyPlan {
public:
  struct Part {
    std::string data;
    BinarySource source; // reader set: a source part
  };
  std::vector<Part> parts;
  std::optional<std::string> type;
  // What a source failed with while the transport read it.
  SdkErrorPtr failure;

  void addBytes(const std::string& data) {
    if (!data.empty()) parts.push_back({ data, BinarySource() });
  }
  void addSource(const BinarySource& src) {
    if (src.reader) parts.push_back({ std::string(), src });
    else addBytes(src.data);
  }
  int64_t size() const {
    int64_t n = 0;
    for (const auto& p : parts) {
      int64_t one = p.source.reader ? p.source.reader->size : static_cast<int64_t>(p.data.size());
      if (one < 0) return -1;
      n += one;
    }
    return n;
  }
  bool replayable() const {
    for (const auto& p : parts) {
      if (p.source.reader && !p.source.reader->replayable) return false;
    }
    return true;
  }
  bool spent() const {
    for (const auto& p : parts) {
      if (p.source.reader && p.source.reader->spent) return true;
    }
    return false;
  }
  Value describe() const {
    Value desc = vmap({ { "binary$", Value("stream") } });
    if (0 <= size()) map_put(desc, "size", Value(static_cast<long long>(size())));
    if (type) map_put(desc, "type", Value(*type));
    return desc;
  }
  // One attempt: counts into ctx->transfer as it reads.
  void begin(const CtxPtr& ctx);
  // The next chunk, empty at the end; a source's failure is kept and thrown.
  std::string read();
  // A request that declares no bytes is whole with its headers, so what its
  // sources give is seen before they go.
  void checkEmpty() {
    if (0 == size()) read();
  }
  // Closes the reader an attempt left open: a request answered before its
  // body was read lets its source go.
  void release() {
    if (opened_ && at_ < parts.size() && parts[at_].source.reader) parts[at_].source.reader->close();
    opened_ = false;
  }

private:
  // Weak: the context holds the spec that holds this plan.
  std::weak_ptr<Context> ctx_;
  std::size_t at_ = 0;
  bool opened_ = false;
};
using BodyPlanPtr = std::shared_ptr<BodyPlan>;

// A slot the entity component derived from the model: the action whose
// points move its bytes ("" for the entity's own), and the operations that
// read and write them (empty for none).
struct BinarySlotDef {
  std::string name;
  std::string action;
  std::string read;
  std::string write;
};

// ---- Spec -------------------------------------------------------------

class Spec {
public:
  Value parts = Value::undef();
  Value headers;
  Value alias;
  std::string base = "";
  std::string prefix = "";
  std::string suffix = "";
  Value params;
  Value query;
  std::string step = "";
  std::string method = "GET";
  Value body = Value::undef();
  std::string url = "";
  std::string path = "";
  // The query parameters prepareAuth placed: the credential, which the
  // request sends and the entity's match leaves out.
  std::vector<std::string> authquery;
  // Whether the path is a followed link's, not the route's.
  bool followed = false;
  // A body that streams from its sources, in place of `body`.
  BodyPlanPtr plan;

  Spec() {
    headers = vmap();
    alias = vmap();
    params = vmap();
    query = vmap();
  }

  explicit Spec(const Value& m) : Spec() {
    if (!m.is_map()) return;
    Value v = getp(m, "parts");
    if (v.is_list()) parts = v;
    v = getp(m, "headers");
    if (v.is_map()) headers = v;
    v = getp(m, "alias");
    if (v.is_map()) alias = v;
    v = getp(m, "base");
    if (v.is_string()) base = v.as_string();
    v = getp(m, "prefix");
    if (v.is_string()) prefix = v.as_string();
    v = getp(m, "suffix");
    if (v.is_string()) suffix = v.as_string();
    v = getp(m, "params");
    if (v.is_map()) params = v;
    v = getp(m, "query");
    if (v.is_map()) query = v;
    v = getp(m, "step");
    if (v.is_string()) step = v.as_string();
    v = getp(m, "method");
    if (v.is_string()) method = v.as_string();
    if (map_contains(m, "body")) body = mapget(m, "body");
    v = getp(m, "url");
    if (v.is_string()) url = v.as_string();
    v = getp(m, "path");
    if (v.is_string()) path = v.as_string();
  }

  // Value view for explain capture.
  Value toValue() const {
    Value o = vmap();
    map_put(o, "base", Value(base));
    map_put(o, "prefix", Value(prefix));
    map_put(o, "suffix", Value(suffix));
    map_put(o, "path", Value(path));
    map_put(o, "method", Value(method));
    map_put(o, "step", Value(step));
    map_put(o, "url", Value(url));
    map_put(o, "headers", headers);
    map_put(o, "params", params);
    map_put(o, "query", query);
    if (plan) map_put(o, "body", plan->describe());
    else if (!body.is_undef()) map_put(o, "body", body);
    return o;
  }
};

// ---- Response ---------------------------------------------------------

// jsonFunc: a thunk yielding the parsed JSON body.
using JsonFunc = std::function<Value()>;

class Response {
public:
  int status = -1;
  std::string statusText = "";
  Value headers = Value::undef();
  JsonFunc jsonFunc;
  Value body = Value::undef();
  // An answer that names no body is read by its json alone.
  bool jsonOnly = false;
  SdkErrorPtr err;
  // Set by a transport that could not read a non-blank body as JSON.
  bool unreadable = false;
  // The transport contract's reader of the body (a function value: each
  // call answers the next chunk, undef at the end; called with "cancel" it
  // releases the body), else undef.
  Value stream = Value::undef();

  Response() = default;

  // The next chunk of the body as it arrives: from `stream`, else the whole
  // body once. Empty at the end.
  std::string readChunk(const CtxPtr& ctx);

  void cancelBody() {
    if (stream.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      stream.as_injector()(inj, Value("cancel"), std::string(""), Value::undef());
    }
    stream = Value::undef();
    bodyTaken = true;
  }

  bool bodyTaken = false;

  explicit Response(const Value& m) {
    if (!m.is_map()) return;
    Value s = getp(m, "status");
    if (s.is_number()) status = Helpers::toInt(s);
    Value st = getp(m, "statusText");
    if (st.is_string()) statusText = st.as_string();
    headers = getp(m, "headers");
    Value jf = mapget(m, "json");
    if (jf.is_func()) {
      // A struct Injector thunk: invoke with dummy args to obtain the body.
      Value fnv = jf;
      jsonFunc = [fnv]() -> Value {
        if (fnv.is_injector()) {
          vs::Injection inj(Value::undef(), Value::undef());
          return fnv.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
        }
        return Value::undef();
      };
    }
    body = getp(m, "body");
    jsonOnly = is_nullish(body) && hasBody(m);
    if (jsonFunc && 400 <= status) {
      // An HTTP failure stays the error where its json throws.
      jsonFunc = [json = jsonFunc]() -> Value {
        try {
          return json();
        } catch (...) {
          return Value::undef();
        }
      };
    }
    Value ur = getp(m, "unreadable");
    unreadable = ur.is_bool() && ur.as_bool();
    Value reader = mapget(m, "stream");
    if (reader.is_injector()) stream = reader;
  }

  // Whether an answer has a body to read. A null one is no content; one left
  // out is read by the answer's json, unless its status or its length says none.
  static bool hasBody(const Value& res) {
    Value named = mapget(res, "body");
    if (!named.is_undef()) return !named.is_null();
    int code = Helpers::toInt(getp(res, "status"));
    return 204 != code && 304 != code &&
           "0" != util::headerValue(getp(res, "headers"), "content-length");
  }
};

// ---- Result -----------------------------------------------------------

class Result {
public:
  bool ok = false;
  int status = -1;
  std::string statusText = "";
  Value headers;
  Value body = Value::undef();
  // The body verbatim, where the transport read it as text.
  Value text = Value::undef();
  SdkErrorPtr err;
  Value resdata = Value::undef();
  Value resmatch = Value::undef();

  // Feature extensions.
  Value paging = Value::undef();
  bool streaming = false;
  std::function<std::vector<Value>()> stream;

  Result() { headers = vmap(); }

  explicit Result(const Value& m) : Result() {
    if (!m.is_map()) return;
    Value o = getp(m, "ok");
    if (o.is_bool()) ok = o.as_bool();
    Value s = getp(m, "status");
    if (s.is_number()) status = Helpers::toInt(s);
    Value st = getp(m, "statusText");
    if (st.is_string()) statusText = st.as_string();
    Value h = getp(m, "headers");
    if (h.is_map()) headers = h;
    body = getp(m, "body");
    Value t = getp(m, "text");
    if (t.is_string()) text = t;
    resdata = getp(m, "resdata");
    Value rm = getp(m, "resmatch");
    if (rm.is_map()) resmatch = rm;
  }

  Value toValue() const {
    Value o = vmap();
    map_put(o, "ok", Value(ok));
    map_put(o, "status", Value(status));
    map_put(o, "statusText", Value(statusText));
    map_put(o, "headers", headers);
    if (!body.is_undef()) map_put(o, "body", body);
    if (text.is_string()) map_put(o, "text", text);
    if (!resdata.is_undef()) map_put(o, "resdata", resdata);
    if (!resmatch.is_undef()) map_put(o, "resmatch", resmatch);
    if (err) map_put(o, "err", vmap({{"message", Value(err->msg)}}));
    return o;
  }
};

// ---- Operation --------------------------------------------------------

class Operation {
public:
  std::string entity = "_";
  std::string name = "_";
  std::string input = "_";
  std::vector<Value> points; // each point is a map Value
  Value alias = Value::undef();

  Operation() = default;

  explicit Operation(const Value& m) {
    Value v = getp(m, "entity");
    if (v.is_string() && !v.as_string().empty()) entity = v.as_string();
    v = getp(m, "name");
    if (v.is_string() && !v.as_string().empty()) name = v.as_string();
    v = getp(m, "input");
    if (v.is_string() && !v.as_string().empty()) input = v.as_string();
    Value pts = getp(m, "points");
    if (pts.is_list()) {
      for (const auto& t : *pts.as_list()) {
        if (t.is_map()) points.push_back(t);
      }
    }
    Value a = getp(m, "alias");
    if (a.is_map()) alias = a;
  }
};

// ---- Point (typed view over a point map) ------------------------------

class Point {
public:
  Value args;
  Value rename;
  std::string method = "";
  std::string orig = "";
  Value parts;
  Value params = Value::undef();
  Value select = Value::undef();
  bool active = false;
  Value relations = Value::undef();
  Value alias;
  Value transform;
  // The operation's declared servers, which the request goes to the first of
  // unless the caller gave a base: origins of the API for this point alone.
  Value servers;
  Value links;

  explicit Point(const Value& m) {
    args = getp(m, "args");
    if (!args.is_map()) {
      args = vmap();
      map_put(args, "params", vlist());
    }
    rename = getp(m, "rename");
    if (!rename.is_map()) {
      rename = vmap();
      map_put(rename, "params", vmap());
    }
    Value v = getp(m, "method");
    if (v.is_string()) method = v.as_string();
    v = getp(m, "orig");
    if (v.is_string()) orig = v.as_string();
    parts = getp(m, "parts");
    if (!parts.is_list()) parts = vlist();
    params = getp(m, "params");
    select = getp(m, "select");
    v = getp(m, "active");
    if (v.is_bool()) active = v.as_bool();
    relations = getp(m, "relations");
    alias = getp(m, "alias");
    if (!alias.is_map()) alias = vmap();
    transform = getp(m, "transform");
    if (!transform.is_map()) transform = vmap();
    servers = getp(m, "servers");
    if (!servers.is_list()) servers = Value::undef();
    links = getp(m, "links");
    if (!links.is_list()) links = Value::undef();
  }
};

// One entry of a point's `args.params`, as the model declares it.
struct ParamDef {
  std::string name;
  std::string orig;
  std::string type;
  std::string kind;
  bool reqd = false;
  std::optional<Value> example;

  static ParamDef fromValue(const Value& pd) {
    ParamDef def;
    Value v = getp(pd, "name");
    if (v.is_string()) def.name = v.as_string();
    v = getp(pd, "orig");
    if (v.is_string()) def.orig = v.as_string();
    v = getp(pd, "type");
    if (v.is_string()) def.type = v.as_string();
    v = getp(pd, "kind");
    if (v.is_string()) def.kind = v.as_string();
    v = getp(pd, "reqd");
    if (v.is_bool()) def.reqd = v.as_bool();
    v = getp(pd, "example");
    if (!v.is_undef()) def.example = v;
    return def;
  }
};

// ---- Entity contract --------------------------------------------------

class Entity {
public:
  virtual ~Entity() = default;
  virtual std::string getName() = 0;
  virtual EntityPtr make() = 0;
  virtual Value data(const Value& arg = Value::undef()) = 0;
  virtual Value match(const Value& arg = Value::undef()) = 0;

  // A remove resolves to the entity, marked deleted. The instance KEEPS the
  // data it held - a caller can still read what was deleted - but it is no
  // longer a live record.
  virtual void markDeleted() = 0;
  virtual bool deleted() = 0;

  // The record as the entity holds it, for the SDK's own use: `data` copies
  // it, and runs a hook that can clean in its turn.
  virtual Value heldData() { return Value::undef(); }

  // Ends with the entity, so a context that outlives it can tell.
  const std::shared_ptr<void> life = std::make_shared<char>();
};

// ---- Feature contract -------------------------------------------------

class Feature {
public:
  virtual ~Feature() = default;
  virtual std::string getVersion() = 0;
  virtual std::string getName() = 0;
  virtual bool getActive() = 0;
  // FeaturePlacement: add-time ordering options ("__before__"/"__after__"/
  // "__replace__"); undef when the feature has no placement preference.
  virtual Value addOptions() { return Value::undef(); }

  virtual void init(CtxPtr ctx, const Value& options) {}
  // What the feature holds for a credential record, as the secrets feature
  // holds what its chain resolved; undef where it holds none.
  virtual Value heldCredential(const std::string& id) { return Value::undef(); }
  virtual void postConstruct(CtxPtr ctx) {}
  virtual void postConstructEntity(CtxPtr ctx) {}
  virtual void setData(CtxPtr ctx) {}
  virtual void getData(CtxPtr ctx) {}
  virtual void getMatch(CtxPtr ctx) {}
  virtual void setMatch(CtxPtr ctx) {}
  virtual void prePoint(CtxPtr ctx) {}
  virtual void preSpec(CtxPtr ctx) {}
  virtual void preRequest(CtxPtr ctx) {}
  virtual void preResponse(CtxPtr ctx) {}
  virtual void preResult(CtxPtr ctx) {}
  virtual void preDone(CtxPtr ctx) {}
  virtual void preUnexpected(CtxPtr ctx) {}
};

// ---- CtxSpec (the makeContext argument; java's heterogeneous ctxmap) --

struct CtxSpec {
  bool has_opname = false;
  std::string opname;

  SdkClient* client = nullptr;
  UtilityPtr utility;
  Entity* entity = nullptr;
  ControlPtr ctrl;   // object form (rare)
  Value ctrlMap = Value::undef(); // map form: throw/explain/actor/paging

  Value config = Value::undef();
  Value options = Value::undef();
  Value cleancfg = Value::undef();
  Value optable = Value::undef();
  Value shared = Value::undef();
  Value meta = Value::undef();
  Value entopts = Value::undef();
  Value point = Value::undef();
  Value data = Value::undef();
  Value reqdata = Value::undef();
  Value match = Value::undef();
  Value reqmatch = Value::undef();

  OpMapPtr opmap;

  // The sources a create, update or patch was given.
  std::shared_ptr<const BinarySources> sources;

  void setOpname(const std::string& n) {
    opname = n;
    has_opname = true;
  }
};

// ---- CtxOut (the feature -> pipeline short-circuit channel) -----------

struct CtxOut {
  bool has_point = false;
  Value point = Value::undef();
  SdkErrorPtr pointError;
  SpecPtr spec;
  // A PreSpec hook (e.g. validate) rejecting the operation. `spec` above is
  // a Spec, so it cannot carry the error the way go's `out["spec"]` map slot
  // does; this is the same seam as pointError, one stage later.
  SdkErrorPtr specError;
  ResponsePtr request;
  ResponsePtr response;
  ResultPtr result;
  // Per-call feature state that must end with the call (the c port's
  // ctx_out_extra).
  std::map<std::string, Value> extra;
  // The same, by feature, for a record a Value cannot hold.
  std::map<std::string, std::shared_ptr<void>> held;
};

// ---- Context ----------------------------------------------------------

class Context {
public:
  std::string id;
  CtxOut out;
  ControlPtr ctrl;
  Value meta = Value::undef();
  SdkClient* client = nullptr;
  UtilityPtr utility;
  OperationPtr op;
  Value point = Value::undef();
  Value config = Value::undef();
  Value entopts = Value::undef();
  // The clean registry, beside the options rather than in them.
  Value cleancfg = Value::undef();
  // The option table make-options builds: read it through util::option.
  Value optable = Value::undef();
  OpMapPtr opmap;
  ResponsePtr response;
  ResultPtr result;
  SpecPtr spec;
  Value data = Value::undef();
  Value reqdata = Value::undef();
  Value match = Value::undef();
  Value reqmatch = Value::undef();
  Entity* entity = nullptr;
  std::weak_ptr<void> entityLife;
  Value shared = Value::undef();
  // The links that the call held when an attempt took a copy of it, else null.
  std::shared_ptr<const util::CleanLinks> links;

  // The sources the call was given, never inherited.
  std::shared_ptr<const BinarySources> given;
  // Set once the binary values of the point are lifted out of reqdata;
  // `lifted` then maps each name lifted from the data to its value.
  bool sourcesLifted = false;
  Value lifted = Value::undef();
  // A binary feature transfer's record (ctrl.transfer), else null.
  BinaryTransferPtr transfer;

  Context(const CtxSpec& cs, const CtxPtr& basectx);

  // The validated options, as a hook sees them: a copy, so a write into it
  // reaches no request. A context built by hand takes its own in CtxSpec.
  Value options() const;

  SdkErrorPtr makeError(const std::string& code, const std::string& msg);

  // The raw record, for the pipeline's own use.
  Value toValue() const;

  // The serialised context leaves the pipeline (a logger, an error dump), so
  // it is cleaned; the live fields stay raw.
  std::string to_string() const;

private:
  Value _options = Value::undef();
  friend class SdkClient;

  OperationPtr resolveOp(const std::string& opname);
};

inline std::ostream& operator<<(std::ostream& os, const Context& ctx) {
  return os << ctx.to_string();
}

// ---- Utility (swappable pipeline function bundle) ---------------------

class Utility {
public:
  std::function<Value(CtxPtr, const Value&)> clean;
  std::function<void(CtxPtr, const Value&)> cleanAdd;
  std::function<void(CtxPtr, const Value&)> cleanAddCall;
  std::function<void(CtxPtr)> cleanExplain;
  std::function<Value(CtxPtr)> done;
  std::function<Value(CtxPtr, SdkErrorPtr)> makeError;
  std::function<void(CtxPtr, FeaturePtr)> featureAdd;
  std::function<void(CtxPtr, const std::string&)> featureHook;
  std::function<void(CtxPtr, FeaturePtr)> featureInit;
  std::function<Value(CtxPtr, const std::string&, const Value&)> fetcher;
  std::function<Value(CtxPtr)> makeFetchDef;
  std::function<CtxPtr(const CtxSpec&, CtxPtr)> makeContext;
  std::function<Value(CtxPtr)> makeOptions;
  std::function<ResponsePtr(CtxPtr)> makeRequest;
  std::function<ResponsePtr(CtxPtr)> makeResponse;
  std::function<ResultPtr(CtxPtr)> makeResult;
  std::function<Value(CtxPtr)> makePoint;
  std::function<SpecPtr(CtxPtr)> makeSpec;
  std::function<std::string(CtxPtr)> makeUrl;
  std::function<Value(CtxPtr, const ParamDef&)> param;
  std::function<SpecPtr(CtxPtr)> prepareAuth;
  std::function<Value(CtxPtr)> prepareBody;
  std::function<Value(CtxPtr)> prepareHeaders;
  std::function<std::string(CtxPtr)> prepareMethod;
  std::function<Value(CtxPtr)> prepareParams;
  std::function<std::string(CtxPtr)> preparePath;
  std::function<Value(CtxPtr)> prepareQuery;
  std::function<ResultPtr(CtxPtr)> resultBasic;
  std::function<ResultPtr(CtxPtr)> resultBody;
  std::function<ResultPtr(CtxPtr)> resultHeaders;
  std::function<Value(CtxPtr)> transformRequest;
  std::function<Value(CtxPtr)> transformResponse;
  // SdkClient::prepare reaches it here: it is defined after this header.
  std::function<Value(CtxPtr, const std::string&, const Value&)> directParams;
  Value custom = vmap();

  // An encoded body: the content type and the bytes.
  struct Encoded {
    std::string type;
    std::string body;
  };
  // The body codecs this SDK was generated with (utility/codec/index.hpp);
  // one the model does not use is empty.
  struct Codecs {
    std::function<Encoded(CtxPtr, const Value&)> form;
    std::function<Encoded(CtxPtr, const Value&)> multipart;
    std::function<void(CtxPtr)> raw;
  };
  Codecs codec;
  // Swappable; empty when this SDK was generated without a multipart encoder.
  std::function<std::string(CtxPtr)> multipartBoundary;

  Utility() { register_all(*this); }

private:
  struct NoRegister {};
  explicit Utility(NoRegister) {}

public:
  // A field-level copy sharing nothing mutable but the function refs and a
  // shallow copy of the custom map (function values preserved).
  UtilityPtr copy() const {
    auto u = std::shared_ptr<Utility>(new Utility(NoRegister{}));
    u->clean = clean;
    u->cleanAdd = cleanAdd;
    u->cleanAddCall = cleanAddCall;
    u->cleanExplain = cleanExplain;
    u->done = done;
    u->makeError = makeError;
    u->featureAdd = featureAdd;
    u->featureHook = featureHook;
    u->featureInit = featureInit;
    u->fetcher = fetcher;
    u->makeFetchDef = makeFetchDef;
    u->makeContext = makeContext;
    u->makeOptions = makeOptions;
    u->makeRequest = makeRequest;
    u->makeResponse = makeResponse;
    u->makeResult = makeResult;
    u->makePoint = makePoint;
    u->makeSpec = makeSpec;
    u->makeUrl = makeUrl;
    u->param = param;
    u->prepareAuth = prepareAuth;
    u->prepareBody = prepareBody;
    u->prepareHeaders = prepareHeaders;
    u->prepareMethod = prepareMethod;
    u->prepareParams = prepareParams;
    u->preparePath = preparePath;
    u->prepareQuery = prepareQuery;
    u->resultBasic = resultBasic;
    u->resultBody = resultBody;
    u->resultHeaders = resultHeaders;
    u->transformRequest = transformRequest;
    u->transformResponse = transformResponse;
    u->directParams = directParams;
    u->codec = codec;
    u->multipartBoundary = multipartBoundary;
    // Shallow copy of custom: keep the (function) Values by reference.
    u->custom = vmap();
    if (custom.is_map()) {
      for (const auto& kv : *custom.as_map()) {
        map_put(u->custom, kv.first, kv.second);
      }
    }
    return u;
  }
};

// ---- SdkClient --------------------------------------------------------

// A registration replaces the secret registry's `values` slot while other
// threads clean: it holds this lock exclusively, and every read of that slot
// holds it shared.
inline std::shared_mutex& cleanRegistryLock() {
  // winpthreads sets up a static rwlock on its first lock, failing threads
  // that race it with EINVAL; that first lock runs in this static's
  // initialization, which every other caller waits for.
  struct Warmed {
    std::shared_mutex lock;
    Warmed() {
      lock.lock();
      lock.unlock();
    }
  };
  static Warmed warmed;
  return warmed.lock;
}

class SdkClient {
public:
  std::string mode = "live";
  std::vector<FeaturePtr> features;

  UtilityPtr utility;
  CtxPtr rootctx;
  // The active binary feature's answers, else null.
  std::shared_ptr<BinaryApi> binary;
  // A signing feature's signer, which the hop rule asks to sign each redirect
  // hop it follows; empty where none is installed.
  std::function<Value(CtxPtr, const std::string&, const Value&)> signer;

  explicit SdkClient(const Value& options_);
  virtual ~SdkClient() = default;

  // A copy of the validated options, as ts's options() returns.
  Value options();
  UtilityPtr getUtility();
  CtxPtr getRootCtx() { return rootctx; }

  // The options hold the credential; the printed client names itself only.
  std::string to_string() const { return "ProjectNameSDK{mode=" + mode + "}"; }

  Value prepare(const Value& fetchargs);
  Value direct(const Value& fetchargs);
  Value graphql(const std::string& query, const Value& variables = Value::undef(),
                const Value& ctrl = Value::undef());

private:
  Value _options = Value::undef();

  bool opAllowed(const std::string& op);
  Value opDenied(const std::string& op);
  Value rawRequest(const Value& fetchargs);

public:

  static Value testOptions(const Value& testopts, const Value& sdkopts);
};

inline std::ostream& operator<<(std::ostream& os, const SdkClient& client) {
  return os << client.to_string();
}

// ---- SdkEntity contract -----------------------------------------------

class SdkEntity;
using SdkEntityPtr = std::shared_ptr<SdkEntity>;

// Every operation resolves to the ENTITY, not the raw data - `list` to a
// vector of them, one per record. The record is reached through `data()`.
//
// `Value` cannot carry an entity: it is a closed data union, and adding a
// variant to a general-purpose struct library to hold SDK objects would be
// wrong. So the CONTRACT lives in these signatures instead.
class SdkEntity : public Entity {
public:
  virtual SdkEntityPtr load(const Value& reqmatch, const Value& ctrl) = 0;
  virtual std::vector<SdkEntityPtr> list(const Value& reqmatch, const Value& ctrl) = 0;
  virtual SdkEntityPtr create(const Value& reqdata, const Value& ctrl) = 0;
  virtual SdkEntityPtr update(const Value& reqdata, const Value& ctrl) = 0;
  virtual SdkEntityPtr patch(const Value& reqdata, const Value& ctrl) = 0;
  virtual SdkEntityPtr remove(const Value& reqmatch, const Value& ctrl) = 0;

  // A create, update or patch with sources for binary fields beside the data.
  virtual SdkEntityPtr createWith(const Value& reqdata, BinarySources sources,
                                  const Value& ctrl) = 0;
  virtual SdkEntityPtr updateWith(const Value& reqdata, BinarySources sources,
                                  const Value& ctrl) = 0;
  virtual SdkEntityPtr patchWith(const Value& reqdata, BinarySources sources,
                                 const Value& ctrl) = 0;
  // The entity's binary slots, sorted by name; empty when it has none.
  virtual std::vector<BinarySlotDef> binarySlots() const { return {}; }
  // The client the entity is bound to.
  virtual SdkClient* sdkClient() { return nullptr; }
  // The context that each of its calls begins from.
  virtual CtxPtr context() { return nullptr; }
  // What the last completed transfer of each slot recorded: it lives exactly
  // as long as the entity.
  std::map<std::string, BinaryInfo> binaryInfo;
  // Each slot's last kept partial's token, for as long as the entity lives.
  std::map<std::string, BinaryResumeToken> binaryToken;
  // An upload session entity's record: a member, where ts keeps a WeakMap,
  // so it goes with the instance.
  BinarySessionState binarySession;
};

// The mark of an upload session entity, and its surface: send() moves a
// whole source through the entity's own operations, token() is what resumes
// the session elsewhere, resume() a new instance from a token.
class BinarySessionEntity {
public:
  virtual ~BinarySessionEntity() = default;
  virtual const BinarySessionDef& sessionDef() const = 0;
  virtual SdkEntityPtr send(BinarySource source, const Value& opts = Value::undef(),
                            const Value& ctrl = Value::undef()) = 0;
  virtual BinarySessionToken token() = 0;
  virtual SdkEntityPtr resume(const BinarySessionToken& token) = 0;
};

// An entity as a session, or null.
inline BinarySessionEntity* binarySessionOf(SdkEntity* entity) {
  return dynamic_cast<BinarySessionEntity*>(entity);
}

// A session's call, as the binary feature receives it.
struct BinarySessionCall {
  SdkEntityPtr entity;
  BinarySessionDef def;
};

// A handle's call, as the binary feature receives it.
struct BinaryCall {
  SdkEntityPtr entity;
  std::string slot;
  std::string op;
  Value select;
  std::string direction; // "read" | "write"
};

// What the active binary feature answers on the client. `opts` and `ctrl`
// are maps: opts range, acceptWhole, ifMatch, ifNoneMatch, overwrite, name,
// digest; ctrl the caller's explain and throw, `progress` and `signal`.
struct BinaryApi {
  std::function<bool(const std::string& plugin)> has;
  std::function<BinarySource(std::function<std::optional<std::string>()> read, int64_t size,
                             std::optional<std::string> name, std::optional<std::string> type)>
      streamSource;
  std::function<BinarySource(const std::string& path, std::optional<std::string> name,
                             std::optional<std::string> type)>
      pathSource;
  std::function<std::vector<uint8_t>(const BinaryCall&, const Value& opts, const Value& ctrl)> bytes;
  std::function<SdkEntityPtr(const BinaryCall&, BinarySource, const Value& opts, const Value& ctrl)> put;
  std::function<BinaryReadStreamPtr(const BinaryCall&, const Value& opts, const Value& ctrl)> stream;
  std::function<SdkEntityPtr(const BinaryCall&, std::function<void(const std::string&)> sink,
                             const Value& opts, const Value& ctrl)> pipe;
  std::function<SdkEntityPtr(const BinaryCall&, const std::string& path, const Value& opts,
                             const Value& ctrl)> save;
  std::function<SdkEntityPtr(const BinaryCall&, const std::string& dir, const Value& opts,
                             const Value& ctrl)> saveInto;
  std::function<std::optional<BinaryInfo>(const SdkEntity* entity, const std::string& slot)> info;
  // save() continuing the partial a token names (resume plugin).
  std::function<SdkEntityPtr(const BinaryCall&, const std::string& path, const BinaryResumeToken& token,
                             const Value& opts, const Value& ctrl)> saveResume;
  std::function<std::optional<BinaryResumeToken>(const SdkEntity* entity, const std::string& slot)> token;
  // An upload session's driver.
  std::function<SdkEntityPtr(const BinarySessionCall&, BinarySource, const Value& opts,
                             const Value& ctrl)> sessionSend;
  std::function<BinarySessionToken(const BinarySessionCall&)> sessionToken;
  std::function<SdkEntityPtr(const BinarySessionCall&, const BinarySessionToken&)> sessionResume;
};

// The binary feature's API for a session entity, or binary_feature_inactive.
inline BinaryApi* binarySessionApi(SdkEntity* entity) {
  SdkClient* client = entity->sdkClient();
  BinaryApi* api = nullptr == client ? nullptr : client->binary.get();
  if (nullptr == api) {
    throw std::make_shared<SdkError>("binary_feature_inactive", "Entity \"" + entity->getName() +
      "\" is an upload session: send(), token() and resume() need the binary feature.", nullptr);
  }
  return api;
}

// ---- EntityBase (shared entity runtime + runOp) -----------------------

class EntityBase : public SdkEntity,
                   public std::enable_shared_from_this<EntityBase> {
public:
  std::string name_ = "";
  // Set once a successful `remove` resolves on this instance.
  bool deleted_ = false;
  SdkClient* client = nullptr;
  UtilityPtr utility;
  Value entopts = Value::undef();
  Value data_ = Value::undef();
  Value match_ = Value::undef();
  CtxPtr entctx;

  EntityBase(const std::string& name, SdkClient* client_, const Value& entopts_);

  std::string getName() override { return name_; }

  SdkClient* sdkClient() override { return client; }
  CtxPtr context() override { return entctx; }
  Value heldData() override { return data_; }

  void markDeleted() override { deleted_ = true; }
  bool deleted() override { return deleted_; }

  // The handle for this instance, as the ops return it.
  SdkEntityPtr self() {
    return std::static_pointer_cast<SdkEntity>(shared_from_this());
  }

  Value data(const Value& arg = Value::undef()) override;
  Value match(const Value& arg = Value::undef()) override;

  // stream runs `action` through the full pipeline and returns the result
  // items, so the streaming feature's incremental output, when that feature is
  // active, is reachable from a generated entity (a normal op call
  // materialises the whole result). This runtime is synchronous, so the
  // returned vector is a materialised cursor the caller iterates. `callopts`
  // parameterises the call: inbound yields the streaming feature's items when
  // active, else the materialised items; `ctrl` threads pipeline control.
  std::vector<Value> stream(const std::string& action,
                            const Value& args = Value::undef(),
                            const Value& callopts = Value::undef());

protected:
  // runOp drives one operation through the pipeline with feature hooks.
  Value runOp(CtxPtr ctx, const std::function<void()>& postDone);

  // PreDone on an exit that left before it.
  void lateDone(CtxPtr ctx);
};

// =======================================================================
// Out-of-line method definitions (all classes now complete).
// =======================================================================

// ---- Helpers ----
inline SdkErrorPtr Helpers::unsupportedOp(const std::string& opname,
                                          const std::string& entityname) {
  return std::make_shared<SdkError>(
      "op_unsupported",
      "operation '" + opname + "' not supported by entity '" + entityname + "'", nullptr);
}

// ---- Context ----
inline Context::Context(const CtxSpec& cs, const CtxPtr& basectx) {
  static std::atomic<long long> counter{10000000};
  id = "C" + std::to_string(++counter);

  // Client
  client = cs.client;
  if (client == nullptr && basectx) client = basectx->client;

  // Utility
  utility = cs.utility;
  if (!utility && basectx) utility = basectx->utility;

  // Ctrl
  ctrl = std::make_shared<Control>();
  if (cs.ctrl) {
    ctrl = cs.ctrl;
  } else if (cs.ctrlMap.is_map()) {
    Value t = getp(cs.ctrlMap, "throw");
    if (t.is_bool()) ctrl->throwing = t;
    Value e = getp(cs.ctrlMap, "explain");
    if (e.is_map()) ctrl->explain = e;
    Value a = getp(cs.ctrlMap, "actor");
    if (a.is_string()) ctrl->actor = a.as_string();
    Value p = getp(cs.ctrlMap, "paging");
    if (p.is_map()) ctrl->paging = p;
    Value tr = mapget(cs.ctrlMap, "transfer");
    if (tr.is_map()) ctrl->transfer = tr;
    transfer = binaryTransferOf(tr);
    Value s = getp(cs.ctrlMap, "signal");
    if (s.is_injector()) ctrl->signal = s;
    Value acc = getp(cs.ctrlMap, "accept");
    if (acc.is_string()) ctrl->accept = acc.as_string();
    Value hd = mapget(cs.ctrlMap, "headers");
    if (hd.is_map()) ctrl->headers = hd;
  } else if (basectx && basectx->ctrl && cs.opname.empty()) {
    ctrl = basectx->ctrl;
  }

  // Meta
  meta = vmap();
  if (cs.meta.is_map()) meta = cs.meta;
  else if (basectx && basectx->meta.is_map()) meta = basectx->meta;

  // Config
  if (cs.config.is_map()) config = cs.config;
  if (config.is_undef() && basectx) config = basectx->config;

  // Entopts
  if (cs.entopts.is_map()) entopts = cs.entopts;
  if (entopts.is_undef() && basectx) entopts = basectx->entopts;

  // Options
  if (cs.options.is_map()) _options = cs.options;
  if (_options.is_undef() && basectx) _options = basectx->_options;
  if (cs.cleancfg.is_map()) cleancfg = cs.cleancfg;
  if (cleancfg.is_undef() && basectx) cleancfg = basectx->cleancfg;
  if (cs.optable.is_list()) optable = cs.optable;
  if (optable.is_undef() && basectx) optable = basectx->optable;

  // Entity
  entity = cs.entity;
  if (entity) {
    entityLife = entity->life;
  } else if (basectx) {
    entity = basectx->entity;
    entityLife = basectx->entityLife;
  }

  // Shared
  if (cs.shared.is_map()) shared = cs.shared;
  if (shared.is_undef() && basectx) shared = basectx->shared;

  // Opmap
  opmap = cs.opmap;
  if (!opmap && basectx) opmap = basectx->opmap;
  if (!opmap) opmap = std::make_shared<OpMap>();

  // Data / reqdata / match / reqmatch
  data = cs.data.is_map() ? cs.data : vmap();
  reqdata = cs.reqdata.is_map() ? cs.reqdata : vmap();
  match = cs.match.is_map() ? cs.match : vmap();
  reqmatch = cs.reqmatch.is_map() ? cs.reqmatch : vmap();

  // Point
  if (cs.point.is_map()) point = cs.point;
  if (point.is_undef() && basectx) point = basectx->point;

  // Spec / Result / Response inherited from basectx if present.
  if (!spec && basectx) spec = basectx->spec;
  if (!result && basectx) result = basectx->result;
  if (!response && basectx) response = basectx->response;

  given = cs.sources;
  lifted = vmap();

  // Resolve operation.
  op = resolveOp(cs.has_opname ? cs.opname : std::string(""));
}

inline OperationPtr Context::resolveOp(const std::string& opname) {
  std::string entname = "";
  if (entity) entname = entity->getName();
  std::string cacheKey = entname + ":" + opname;

  {
    std::lock_guard<std::mutex> guard(opmap->lock);
    auto it = opmap->ops.find(cacheKey);
    if (it != opmap->ops.end()) return it->second;
  }

  if (opname.empty()) {
    return std::make_shared<Operation>(vmap());
  }

  Value opcfg = Struct::getpath(config, {"entity", entname, "op", opname});

  std::string input = "match";
  if (opname == "update" || opname == "create" || opname == "patch") input = "data";

  Value points = Value::undef();
  if (opcfg.is_map()) {
    Value t = getp(opcfg, "points");
    if (t.is_list()) points = t;
  }
  if (!points.is_list()) points = vlist();

  Value opdef = vmap();
  map_put(opdef, "entity", Value(entname));
  map_put(opdef, "name", Value(opname));
  map_put(opdef, "input", Value(input));
  map_put(opdef, "points", points);

  auto op_ = std::make_shared<Operation>(opdef);
  // Every request racing to build this Operation gets the one stored first.
  std::lock_guard<std::mutex> guard(opmap->lock);
  return opmap->ops.emplace(cacheKey, op_).first->second;
}

inline SdkErrorPtr Context::makeError(const std::string& code, const std::string& msg) {
  return std::make_shared<SdkError>(code, msg, this);
}

inline Value Context::options() const { return Struct::clone(_options); }

inline Value Context::toValue() const {
  Value o = vmap();
  map_put(o, "id", Value(id));
  if (op) {
    map_put(o, "op", vmap({{"entity", Value(op->entity)}, {"name", Value(op->name)},
                           {"input", Value(op->input)}}));
  }
  if (spec) map_put(o, "spec", spec->toValue());
  if (entity) map_put(o, "entity", Value(entity->getName()));
  if (result) map_put(o, "result", result->toValue());
  if (response) {
    Value r = vmap();
    map_put(r, "status", Value(response->status));
    map_put(r, "statusText", Value(response->statusText));
    if (response->headers.is_map()) map_put(r, "headers", response->headers);
    if (!response->body.is_undef()) map_put(r, "body", response->body);
    if (response->err) map_put(r, "err", vmap({{"message", Value(response->err->msg)}}));
    map_put(o, "response", r);
  }
  if (meta.is_map()) map_put(o, "meta", meta);
  return o;
}

inline std::string Context::to_string() const {
  Value record = toValue();
  if (utility && utility->clean) {
    // clean takes the context by shared pointer; the record is what it reads
    // the configuration from, so a non-owning alias is enough here.
    CtxPtr self(const_cast<Context*>(this), [](Context*) {});
    record = utility->clean(self, record);
  }
  return "Context " + vs::jsonify(record, 0);
}
// ---- SdkClient ----
inline SdkClient::SdkClient(const Value& options_) {
  utility = std::make_shared<Utility>();

  // The process-wide config (sdkgen rung L2): read-only on the request path,
  // so every client shares one rather than rebuilding it.
  Value config = sharedConfig();

  CtxSpec cs;
  cs.client = this;
  cs.utility = utility;
  cs.config = config;
  if (options_.is_map()) cs.options = options_;
  cs.shared = vmap();

  rootctx = utility->makeContext(cs, nullptr);

  _options = utility->makeOptions(rootctx);

  if (is_true(util::featureOption(rootctx, "test", "active"))) {
    mode = "test";
  }

  rootctx->_options = _options;

  // Add features in the resolved order (makeOptions puts an explicit list
  // order first, else defaults to test-first). Ordering matters: the `test`
  // feature installs the base mock transport and the features whose model
  // declares `transport: 'wrap'` wrap whatever is current, so `test`
  // must be added before them to sit at the base of the transport chain.
  Value featureOrder = util::option(rootctx, util::DERIVED().featureorder);
  if (featureOrder.is_list()) {
    for (const auto& fnamev : *featureOrder.as_list()) {
      if (!fnamev.is_string()) continue;
      if (is_true(util::featureOption(rootctx, fnamev.as_string(), "active"))) {
        FeaturePtr f = makeFeature(fnamev.as_string());
        if (f) utility->featureAdd(rootctx, f);
      }
    }
  }

  // Extension features (options.extend is a list of Feature ptrs — not
  // representable as struct Values; extension via options is not wired for
  // the C++ target, matching the "no extend list in Value" constraint).

  // Base features init first, then the check of a bare request wraps their
  // transport, then signers, wherever they sit in the order, then the rest.
  auto role = [this](const FeaturePtr& f) {
    Value r = Struct::getpath(rootctx->config, {"feature", f->getName(), "transport"});
    return r.is_string() ? r.as_string() : std::string();
  };
  std::vector<FeaturePtr> snapshot;
  std::vector<FeaturePtr> signers;
  std::ptrdiff_t at = 0;
  for (auto& f : features) {
    std::string r = role(f);
    if ("sign" == r) {
      signers.push_back(f);
      continue;
    }
    snapshot.push_back(f);
    if ("base" == r) at = static_cast<std::ptrdiff_t>(snapshot.size());
  }
  std::vector<FeaturePtr> wrapping(snapshot.begin() + at, snapshot.end());
  snapshot.resize(static_cast<size_t>(at));
  for (auto& f : snapshot) utility->featureInit(rootctx, f);
  utility->fetcher = util::bareGuard(utility->fetcher);
  for (const auto& later : { signers, wrapping }) {
    for (const auto& f : later) utility->featureInit(rootctx, f);
  }

  utility->featureHook(rootctx, "PostConstruct");
}

inline Value SdkClient::options() {
  Value out = Struct::clone(_options);
  return out.is_map() ? out : vmap();
}

inline UtilityPtr SdkClient::getUtility() { return utility->copy(); }

inline Value SdkClient::testOptions(const Value& testopts, const Value& sdkopts) {
  Value sopts = sdkopts.is_map() ? Struct::clone(sdkopts) : vmap();
  Value topts = testopts.is_map() ? Struct::clone(testopts) : vmap();
  map_put(topts, "active", Value(true));
  vs::setpath_v(sopts, Value(util::optionPath("feature") + ".test"), vmap());
  for (const auto& kv : *topts.as_map()) {
    vs::setpath_v(sopts, Value(util::featurePath("test", kv.first)), kv.second);
  }
  return sopts;
}

inline Value SdkClient::prepare(const Value& fetchargs_) {
  UtilityPtr u = utility;
  Value fetchargs = util::directArgs(rootctx, fetchargs_);

  CtxSpec cs;
  cs.setOpname("prepare");
  cs.ctrlMap = util::directCtrl(fetchargs);
  CtxPtr ctx = u->makeContext(cs, rootctx);
  ctx->out.extra["direct"] = fetchargs;

  Value pathRaw = getp(fetchargs, "path");
  std::string path = pathRaw.is_string() ? pathRaw.as_string() : "";
  Value methodRaw = getp(fetchargs, "method");
  std::string method = methodRaw.is_string() ? methodRaw.as_string() : "";
  if (method.empty()) method = "GET";
  for (auto& ch : method) ch = ascii::upper(ch);

  if (!util::allows(util::option(ctx, util::DERIVED().allowmethod), method)) {
    throw ctx->makeError("spec_method_allow",
        "Method \"" + method + "\" not allowed by SDK option " +
        util::optionPath("allow.method") + " value: \"" +
        util::allowText(util::option(ctx, util::OPTION("allow.method"))) + "\"");
  }

  Value params = u->directParams(ctx, path, Helpers::toMapAny(getp(fetchargs, "params")));
  Value query = util::copied(getp(fetchargs, "query"));

  Value headers = u->prepareHeaders(ctx);

  Value base = util::option(ctx, util::OPTION("base"));
  Value prefix = util::option(ctx, util::OPTION("path.prefix"));
  Value suffix = util::option(ctx, util::OPTION("path.suffix"));

  Value specmap = vmap();
  map_put(specmap, "base", base.is_string() ? base : Value(""));
  map_put(specmap, "prefix", prefix.is_string() ? prefix : Value(""));
  map_put(specmap, "suffix", suffix.is_string() ? suffix : Value(""));
  map_put(specmap, "path", Value(path));
  map_put(specmap, "method", Value(method));
  map_put(specmap, "params", params);
  map_put(specmap, "query", query);
  map_put(specmap, "headers", headers);
  map_put(specmap, "body", getp(fetchargs, "body"));
  map_put(specmap, "step", Value("start"));
  ctx->spec = std::make_shared<Spec>(specmap);

  // A raw request has no point to declare its response type, so it asks for
  // the JSON it reads: an API that negotiates on Accept otherwise answers in
  // its own default format. A caller's own accept wins.
  bool hasAccept = false;
  for (const auto& item : Struct::items(ctx->spec->headers)) {
    std::string key = pair_key(item).as_string();
    for (auto& ch : key) ch = ascii::lower(ch);
    if ("accept" == key) {
      hasAccept = true;
      break;
    }
  }
  if (!hasAccept) map_put(ctx->spec->headers, "accept", Value("application/json"));

  u->prepareAuth(ctx);

  return u->makeFetchDef(ctx);
}

// Is this raw-access op permitted by the SDK's allow.op option?
inline bool SdkClient::opAllowed(const std::string& op) {
  return util::allows(util::option(rootctx, util::DERIVED().allowop), op);
}

inline Value SdkClient::opDenied(const std::string& op) {
  std::string a = util::allowText(util::option(rootctx, util::OPTION("allow.op")));
  Value out = vmap();
  map_put(out, "ok", Value(false));
  map_put(out, "err", vmap({{"message", Value(
    "ProjectNameSDK: " + op + ": operation not allowed by"
    " SDK option " + util::optionPath("allow.op") + " value: \"" + a + "\"")}}));
  return out;
}

// Raw endpoint access is operator-controllable, like every entity op.
// Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
// either one reaches the same endpoint.
inline Value SdkClient::direct(const Value& fetchargs_) {
  if (!opAllowed("direct")) return opDenied("direct");
  return rawRequest(fetchargs_);
}

// Raw GraphQL access: the pressure valve that makes the generated surface's
// deliberate omissions (per-call selection sets, typed filter builders,
// batching, subscriptions) livable — the whole schema stays reachable.
//
// Thin wrapper over the same prepare/fetch path direct uses, with the one
// thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200 as
// a top-level `errors` array, so status alone would report a failed query as
// ok.
//
// NOTE: like direct, this bypasses the feature pipeline: no feature hook runs
// on this path.
inline Value SdkClient::graphql(const std::string& query, const Value& variables,
                                const Value& ctrl) {
  if (!opAllowed("graphql")) return opDenied("graphql");

  Value res = rawRequest(vmap({
    {"method", Value(std::string("POST"))},
    {"headers", vmap({{"content-type", Value(std::string("application/json"))}})},
    {"body", vmap({
      {"query", Value(query)},
      {"variables", variables.is_map() ? variables : vmap()}})},
    {"ctrl", ctrl.is_map() ? ctrl : vmap()}}));

  // Errors are read BEFORE any status check: a GraphQL parse or validation
  // failure comes back as HTTP 400 carrying the standard { errors: [...] }
  // body, and the raw path represents a non-2xx as ok:false with no err — so
  // returning early on status would discard the server's own diagnostics,
  // which are the only useful part of that response.
  Value errors = getp(getp(res, "data"), "errors");

  if (errors.is_list() && !errors.as_list()->empty()) {
    Value first = (*errors.as_list())[0];
    Value m = getp(first, "message");
    std::string msg = m.is_string() && !m.as_string().empty()
      ? m.as_string() : "graphql error";
    map_put(res, "ok", Value(false));
    map_put(res, "err", vmap({{"code", Value(util::graphqlErrorCode(first))},
      {"message", utility->clean(rootctx, Value("ProjectNameSDK: graphql: " + msg))},
      {"status", getp(res, "status")}}));
    map_put(res, "graphql", errors);
  }

  return res;
}

inline std::string lowerOf(std::string s) {
  for (auto& c : s) c = ascii::lower(c);
  return s;
}

// Ungated request path shared by direct and graphql, each of which checks its
// own allow.op token first. Private, rather than a flag on fetchargs: a
// caller-supplied marker would let anyone opt straight back out of the gate
// by passing it.
inline Value SdkClient::rawRequest(const Value& fetchargs_) {
  UtilityPtr u = utility;
  Value out = vmap();

  Value fetchargs;
  Value fetchdef;
  try {
    fetchargs = util::directArgs(rootctx, fetchargs_);
    fetchdef = this->prepare(fetchargs);
  } catch (const SdkErrorPtr& err) {
    map_put(out, "ok", Value(false));
    map_put(out, "err", vmap({{"message", Value(err->msg)}}));
    return out;
  }

  CtxSpec cs;
  cs.setOpname("direct");
  cs.ctrlMap = util::directCtrl(fetchargs);
  CtxPtr ctx = u->makeContext(cs, rootctx);
  ctx->out.extra["direct"] = fetchargs;

  Value url = getp(fetchdef, "url");
  Value fetched;
  try {
    fetched = u->fetcher(ctx, url.is_string() ? url.as_string() : "", fetchdef);
  } catch (const SdkErrorPtr& err) {
    map_put(out, "ok", Value(false));
    map_put(out, "err", vmap({{"message", u->clean(ctx, Value(err->msg))}}));
    return out;
  }

  if (is_nullish(fetched)) {
    map_put(out, "ok", Value(false));
    auto e = ctx->makeError("direct_no_response", "response: undefined");
    map_put(out, "err", vmap({{"message", Value(e->msg)}}));
    return out;
  }

  if (fetched.is_map()) {
    int status = Helpers::toInt(getp(fetched, "status"));
    Value headers = getp(fetched, "headers");

    std::string contentLength = "";
    if (headers.is_map()) {
      Value cl = mapget(headers, "content-length");
      if (!cl.is_undef() && !cl.is_null()) contentLength = Struct::stringify(cl);
    }
    bool noBody = status == 204 || status == 304 || contentLength == "0";

    bool events = util::isEventStream(status, headers);
    Value body = getp(fetched, "body");
    Value jsonData = Value::undef();
    Value jf = !noBody && Response::hasBody(fetched) ? mapget(fetched, "json") : Value::undef();
    std::exception_ptr raised;
    if (jf.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      try {
        jsonData = jf.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      } catch (...) {
        raised = std::current_exception();
      }
    } else {
      util::cancelBody(fetched);
    }
    if (events && is_nullish(jsonData) && body.is_string()) jsonData = body;

    SdkErrorPtr bodyErr;
    Value ur = getp(fetched, "unreadable");
    if (!noBody && !(events && body.is_string()) && (raised || (ur.is_bool() && ur.as_bool()))) {
      SdkErrorPtr failed;
      if (status < 200 || status >= 300) {
        Value st = getp(fetched, "statusText");
        failed = ctx->makeError("request_status", "request: " + std::to_string(status) + ": " +
          (st.is_string() ? st.as_string() : std::string("")));
      }
      Value sent = getp(fetchdef, "headers");
      bodyErr = raised ? util::bodyError(ctx, status, headers, sent, failed, raised)
        : util::unreadableBody(ctx, status, headers, body, sent, failed);
    }

    map_put(out, "ok", Value(!bodyErr && status >= 200 && status < 300));
    map_put(out, "status", Value(status));
    map_put(out, "headers", headers);
    map_put(out, "data", jsonData);
    // Bytes are not text: decoding them would invent characters.
    if ((noBody || body.is_string()) &&
        !util::isBinaryResponse(Value::undef(), util::headerValue(headers, "content-type"))) {
      map_put(out, "text", noBody ? Value("") : body);
    }
    if (bodyErr) {
      map_put(out, "err", vmap({{"code", Value(bodyErr->code)},
        {"message", u->clean(ctx, Value(bodyErr->msg))}, {"status", Value(status)}}));
    }
    return out;
  }

  map_put(out, "ok", Value(false));
  auto e = ctx->makeError("direct_invalid", "invalid response type");
  map_put(out, "err", vmap({{"message", Value(e->msg)}}));
  return out;
}

// ---- EntityBase ----
// `active` is the one entity option; any other member of the accessor's
// argument starts the match, so an argument holding `planet_id` names the parent.
inline EntityBase::EntityBase(const std::string& name, SdkClient* client_, const Value& entarg)
    : name_(name), client(client_) {
  Value eo = vmap();
  Value start = vmap();
  if (entarg.is_map()) {
    for (const auto& kv : *entarg.as_map()) {
      map_put("active" == kv.first ? eo : start, kv.first, kv.second);
    }
  }
  if (!map_contains(eo, "active")) {
    map_put(eo, "active", Value(true));
  } else if (is_false(getp(eo, "active"))) {
    // keep false
  } else {
    map_put(eo, "active", Value(true));
  }

  utility = client_->getUtility();
  entopts = eo;
  data_ = vmap();
  match_ = Struct::clone(start);

  CtxSpec cs;
  cs.entity = this;
  cs.entopts = eo;
  entctx = utility->makeContext(cs, client_->getRootCtx());

  utility->featureHook(entctx, "PostConstructEntity");
}

inline Value EntityBase::data(const Value& arg) {
  if (!arg.is_undef()) {
    data_ = arg.is_null() ? vmap() : Struct::clone(arg);
    utility->featureHook(entctx, "SetData");
  }
  utility->featureHook(entctx, "GetData");
  return Struct::clone(data_);
}

inline Value EntityBase::match(const Value& arg) {
  if (!arg.is_undef()) {
    Value m = Helpers::toMapAny(Struct::clone(arg));
    match_ = m.is_map() ? m : vmap();
    utility->featureHook(entctx, "SetMatch");
  }
  utility->featureHook(entctx, "GetMatch");
  return Struct::clone(match_);
}

namespace binary {

// The client's constructors beyond bytes, each a plugin's of the binary
// feature: binary_feature_inactive unless the feature and plugin are active.
inline BinarySource stream(SdkClient& client, std::function<std::optional<std::string>()> read,
                           int64_t size = -1, std::optional<std::string> name = std::nullopt,
                           std::optional<std::string> type = std::nullopt) {
  if (!client.binary || !client.binary->has("stream")) {
    throw client.rootctx->makeError("binary_feature_inactive", "binary::stream() needs the "
      "binary feature's stream plugin, which this SDK does not have active.");
  }
  return client.binary->streamSource(std::move(read), size, std::move(name), std::move(type));
}

inline BinarySource path(SdkClient& client, const std::string& p,
                         std::optional<std::string> name = std::nullopt,
                         std::optional<std::string> type = std::nullopt) {
  if (!client.binary || !client.binary->has("fs")) {
    throw client.rootctx->makeError("binary_feature_inactive", "binary::path() needs the "
      "binary feature's fs plugin, which this SDK does not have active.");
  }
  return client.binary->pathSource(p, std::move(name), std::move(type));
}

} // namespace binary

// ---- BodyPlan, Response ----
inline void BodyPlan::begin(const CtxPtr& ctx) {
  if (opened_ && at_ < parts.size() && parts[at_].source.reader) parts[at_].source.reader->close();
  ctx_ = ctx;
  at_ = 0;
  opened_ = false;
  failure = nullptr;
  if (ctx && ctx->transfer) {
    ctx->transfer->attempt += 1;
    ctx->transfer->count = 0;
  }
}

inline std::string BodyPlan::read() {
  CtxPtr ctx = ctx_.lock();
  while (at_ < parts.size()) {
    Part& part = parts[at_];
    std::string chunk;
    if (!part.source.reader) {
      chunk = part.data;
      at_ += 1;
    } else {
      try {
        if (!opened_) {
          part.source.reader->start(ctx);
          opened_ = true;
        }
        chunk = part.source.reader->read(ctx);
      } catch (const SdkErrorPtr& err) {
        failure = err;
        part.source.reader->close();
        opened_ = false;
        throw;
      }
      if (chunk.empty()) {
        part.source.reader->close();
        opened_ = false;
        at_ += 1;
        continue;
      }
    }
    if (ctx && ctx->transfer) {
      ctx->transfer->count += static_cast<int64_t>(chunk.size());
      if (ctx->transfer->tick) ctx->transfer->tick(false);
    }
    return chunk;
  }
  return std::string();
}

inline std::string Response::readChunk(const CtxPtr& ctx) {
  if (stream.is_injector()) {
    vs::Injection inj(Value::undef(), Value::undef());
    Value chunk = stream.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
    if (chunk.is_map()) {
      Value why = getp(chunk, "error");
      Value code = getp(chunk, "code");
      throw ctx->makeError(code.is_string() ? code.as_string() : std::string("response_body_read"),
        why.is_string() ? why.as_string() : std::string("response: body could not be read"));
    }
    return chunk.is_string() ? chunk.as_string() : std::string();
  }
  if (bodyTaken) return std::string();
  bodyTaken = true;
  if (body.is_string()) return body.as_string();
  return is_nullish(body) ? std::string() : vs::jsonify(body, 0);
}

inline Value EntityBase::runOp(CtxPtr ctx, const std::function<void()>& postDone) {
  UtilityPtr u = utility;
  bool predone = false;
  // A refusal, a failed step or a throw left before PreDone.
  auto late = [&]() {
    if (!predone) {
      predone = true;
      lateDone(ctx);
    }
  };
  auto steps = [&]() -> Value {
    try {
      u->featureHook(ctx, "PrePoint");

      Value point = u->makePoint(ctx);
      ctx->out.has_point = true;
      ctx->out.point = point;

      u->featureHook(ctx, "PreSpec");

      SpecPtr spec = u->makeSpec(ctx);
      ctx->out.spec = spec;

      u->featureHook(ctx, "PreRequest");

      ResponsePtr request = u->makeRequest(ctx);
      ctx->out.request = request;

      u->featureHook(ctx, "PreResponse");

      ResponsePtr response = u->makeResponse(ctx);
      ctx->out.response = response;

      u->featureHook(ctx, "PreResult");

      ResultPtr result = u->makeResult(ctx);
      ctx->out.result = result;

      predone = true;
      u->featureHook(ctx, "PreDone");

      postDone();

      return u->done(ctx);
    } catch (const SdkErrorPtr& err) {
      if (ctx->ctrl->err && err == ctx->ctrl->err) throw;
      return u->makeError(ctx, err);
    } catch (const std::exception& e) {
      // An exception a hook threw never passed through makeError.
      return u->makeError(ctx, ctx->makeError("unexpected", e.what()));
    }
  };
  try {
    Value out = steps();
    late();
    return out;
  } catch (...) {
    late();
    throw;
  }
}

// What the late hook throws leaves cleaned, in place of the error already
// on its way out; under throw false it is recorded and dropped.
inline void EntityBase::lateDone(CtxPtr ctx) {
  UtilityPtr u = utility;
  SdkErrorPtr raised;
  try {
    u->featureHook(ctx, "PreDone");
  } catch (const SdkErrorPtr& err) {
    raised = err;
  } catch (const std::exception& e) {
    raised = ctx->makeError("unexpected", e.what());
  }
  if (!raised) return;
  Value msg = u->clean(ctx, Value(raised->msg));
  if (msg.is_string()) raised->msg = msg.as_string();
  Value code = u->clean(ctx, Value(raised->code));
  if (code.is_string()) raised->code = code.as_string();
  raised->result = u->clean(ctx, raised->result);
  raised->spec = u->clean(ctx, raised->spec);
  ctx->ctrl->err = raised;
  if (ctx->ctrl->explain.is_map()) {
    map_put(ctx->ctrl->explain, "unexpected",
      vmap({{"code", Value(raised->code)}, {"message", Value(raised->msg)}}));
    u->cleanExplain(ctx);
  }
  if (is_false(ctx->ctrl->throwing)) return;
  throw raised;
}

inline std::vector<Value> EntityBase::stream(const std::string& action,
                                             const Value& args,
                                             const Value& callopts) {
  UtilityPtr u = utility;

  Value streamOpts = callopts.is_map() ? callopts : vmap();

  // A copy: the caller's ctrl gains no key, and explain stays its own record.
  Value ctrl = vmap();
  Value given = Helpers::toMapAny(getp(streamOpts, "ctrl"));
  if (given.is_map()) {
    for (const auto& kv : *given.as_map()) {
      map_put(ctrl, kv.first, kv.second);
    }
  }
  map_put(ctrl, "stream", streamOpts);

  CtxSpec cs;
  cs.setOpname(action);
  cs.ctrlMap = ctrl;
  cs.match = match_;
  cs.data = data_;
  cs.reqmatch = args.is_map() ? args : vmap();
  CtxPtr ctx = u->makeContext(cs, entctx);

  bool predone = false;
  auto late = [&]() {
    if (!predone) {
      predone = true;
      lateDone(ctx);
    }
  };
  auto steps = [&]() -> std::vector<Value> {
    try {
      u->featureHook(ctx, "PrePoint");
      Value point = u->makePoint(ctx);
      ctx->out.has_point = true;
      ctx->out.point = point;

      u->featureHook(ctx, "PreSpec");
      SpecPtr spec = u->makeSpec(ctx);
      ctx->out.spec = spec;

      u->featureHook(ctx, "PreRequest");
      ResponsePtr request = u->makeRequest(ctx);
      ctx->out.request = request;

      u->featureHook(ctx, "PreResponse");
      ResponsePtr response = u->makeResponse(ctx);
      ctx->out.response = response;

      u->featureHook(ctx, "PreResult");
      ResultPtr result = u->makeResult(ctx);
      ctx->out.result = result;

      predone = true;
      u->featureHook(ctx, "PreDone");

      // Inbound: prefer the streaming feature's incremental producer; else fall
      // back to the materialised items so stream always yields.
      ResultPtr res = ctx->result;
      if (res && res->stream) {
        // done() does not run on this path, so its record is cleaned here.
        u->cleanExplain(ctx);
        return res->stream();
      }

      Value data = u->done(ctx);
      std::vector<Value> out;
      if (data.is_list()) {
        for (const auto& item : *data.as_list()) out.push_back(item);
      } else if (!is_nullish(data)) {
        out.push_back(data);
      }
      return out;
    } catch (const SdkErrorPtr& err) {
      if (ctx->ctrl->err && err == ctx->ctrl->err) throw;
      u->makeError(ctx, err);
      return std::vector<Value>();
    } catch (const std::exception& e) {
      u->makeError(ctx, ctx->makeError("unexpected", e.what()));
      return std::vector<Value>();
    }
  };
  try {
    std::vector<Value> out = steps();
    late();
    return out;
  } catch (...) {
    late();
    throw;
  }
}

} // namespace sdk

#endif // SDK_CORE_TYPES_HPP
