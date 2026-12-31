#include "clean.hpp"

#include <algorithm>
#include <cmath>
#include <mutex>
#include <shared_mutex>

#include "media.hpp"
#include "option.hpp"
#include "ring.hpp"
#include "../core/schema.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

constexpr int MAXDEPTH = 32;
constexpr const char* CIRCULAR = "[circular]";

// The key of what stands in for a body of bytes; its value is the kind.
constexpr const char* BINARY = "binary$";

std::string normkey(const std::string& key) {
  std::string out;
  for (char c : key) {
    if ('-' == c || '_' == c) continue;
    out.push_back(ascii::lower(c));
  }
  return out;
}

// The names a list of keys gives, each as a key is compared.
std::vector<std::string> cleanKeys(const Value& keys) {
  std::vector<std::string> out;
  for (const auto& k : cleanStrings(keys)) {
    std::string nk = normkey(k);
    if (!nk.empty()) out.push_back(nk);
  }
  return out;
}

long long count(const Value& v, long long dflt) {
  double n = v.is_number() ? v.as_double() : -1;
  return 0 <= n && n == std::floor(n) ? static_cast<long long>(n) : dflt;
}

// The encoded forms a value travels in: Basic and Bearer both carry base64,
// a query credential is percent-encoded, and a JSON dump escapes it.
std::vector<std::string> forms(const std::string& value) {
  std::vector<std::string> out{value};
  auto add = [&out](const std::string& s) {
    if (!s.empty() && std::find(out.begin(), out.end(), s) == out.end()) out.push_back(s);
  };
  add(cleanBase64(value));
  add(Struct::escurl(Value(value)));
  std::string json = vs::jsonify(Value(value), 0);
  if (2 <= json.size()) add(json.substr(1, json.size() - 2));
  return out;
}

std::string maskValue(const Value& cfg, const std::string& value) {
  std::string mask = as_str(getp(cfg, "mask"), "[redacted]");
  size_t hint = static_cast<size_t>(count(getp(cfg, "hint"), 0));
  if (0 < hint && value.size() > 2 * hint) return mask + value.substr(value.size() - hint);
  return mask;
}

bool sensitiveKey(const Value& cfg, const Value& key) {
  if (!key.is_string()) return false;
  std::string nk = normkey(key.as_string());
  Value keys = getp(cfg, "keys");
  if (!keys.is_list()) return false;
  for (const auto& k : *keys.as_list()) {
    if (k.is_string() && std::string::npos != nk.find(k.as_string())) return true;
  }
  return false;
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
std::string cleanName(const Value& cfg, const Value& out, const std::string& key) {
  std::string name = cleanString(cfg, key);
  if (name == key || !out.as_map()->contains(name)) return name;
  int i = 1;
  while (out.as_map()->contains(name + "#" + std::to_string(i))) i++;
  return name + "#" + std::to_string(i);
}

// Where the live bodies of this call that are bytes are held, each with its
// type. Handles, so a body is compared in place, never copied.
struct BinaryBodies {
  SpecPtr spec;
  Value reqdata = Value::undef();
  Value lifted = Value::undef();
  Value media = Value::undef();
  ResponsePtr response;
  Value type = Value::undef();
};

// Whether an encoded body of this point can carry a file: a multipart body,
// and a form body with a binary field.
bool encodedBinary(const Value& body) {
  std::string kind = as_str(getp(body, "kind"));
  if ("multipart" == kind) return true;
  if ("form" != kind || !getp(body, "fields").is_list()) return false;
  for (const auto& f : *getp(body, "fields").as_list()) {
    if (is_true(getp(f, "binary"))) return true;
  }
  return false;
}

// The request body of a point the model marks binary, an encoded body that
// can carry a file, and a response body that is bytes. The body is a string
// here, so the point's kind is what tells it is bytes. A string shorter than
// the registry accepts is not told from ordinary text.
BinaryBodies binaryBodies(CtxPtr ctx) {
  BinaryBodies bin;
  if (!ctx) return bin;
  Value body = getp(ctx->point, "body");
  bool encoded = encodedBinary(body) && ctx->spec;
  bool sent = encoded || (isRawRequest(ctx->point) && is_true(getp(body, "binary")));
  std::string type = ctx->response ? headerValue(ctx->response->headers, "content-type") : "";
  bool answered = ctx->response && isBinaryResponse(ctx->point, type);
  if (!sent && !answered) return bin;
  size_t min = static_cast<size_t>(count(getp(cleanConfig(ctx), "min"), 4));
  auto longEnough = [min](const Value* live) {
    return nullptr != live && live->is_string() && min <= live->as_string().size();
  };
  if (sent) {
    if (ctx->spec && longEnough(&ctx->spec->body)) bin.spec = ctx->spec;
    if (ctx->reqdata.is_map() && longEnough(ctx->reqdata.as_map()->find(RAW_BODY))) {
      bin.reqdata = ctx->reqdata;
    }
    if (ctx->lifted.is_map() && longEnough(ctx->lifted.as_map()->find(RAW_BODY))) {
      bin.lifted = ctx->lifted;
    }
    bin.media = getp(body, "media");
    if (encoded) {
      std::string sentType = headerValue(ctx->spec->headers, "content-type");
      bin.media = sentType.empty() ? Value::undef() : Value(sentType);
    }
  }
  if (answered && longEnough(&ctx->response->body)) {
    bin.response = ctx->response;
    if (!type.empty()) bin.type = Value(type);
  }
  return bin;
}

bool isRequestBody(const BinaryBodies& bin, const std::string& text) {
  if (bin.spec && bin.spec->body.is_string() && bin.spec->body.as_string() == text) return true;
  for (const Value* held : { &bin.reqdata, &bin.lifted }) {
    if (!held->is_map()) continue;
    const Value* given = held->as_map()->find(RAW_BODY);
    if (nullptr != given && given->is_string() && given->as_string() == text) return true;
  }
  return false;
}

// The response's body, and the result's text read from it.
bool isResponseBody(const BinaryBodies& bin, const std::string& text) {
  return bin.response && bin.response->body.is_string() && bin.response->body.as_string() == text;
}

// Bytes are described, never copied (ADR-006). The value union has no
// variant for bytes: a string is bytes only as a live body, by equal
// content. A response read as text does not say how many bytes it was, so
// it is not sized. Undef when val is no live body.
Value describeBinary(const BinaryBodies& bin, const Value& val) {
  if (!val.is_string()) return Value::undef();
  bool sent = isRequestBody(bin, val.as_string());
  if (!sent && !isResponseBody(bin, val.as_string())) return Value::undef();
  Value desc = vmap();
  map_put(desc, BINARY, Value("bytes"));
  if (sent) map_put(desc, "size", Value(static_cast<long long>(val.as_string().size())));
  const Value& type = sent ? bin.media : bin.type;
  if (type.is_string()) map_put(desc, "type", type);
  return desc;
}

Value plain(const Value& cfg, const BinaryBodies& bin, const Value& val, int depth,
            std::vector<const void*>& seen);

// A plain-data copy of what is about to leave: functions are dropped,
// cycles are cut, and no live container is shared with the copy - masking
// the copy must never mask the pipeline's own spec.
Value snapshot(const Value& cfg, const BinaryBodies& bin, const Value& val, const Value& key,
               int depth, std::vector<const void*>& seen) {
  if (val.is_undef() || val.is_null()) return val;

  if (val.is_string()) {
    if (sensitiveKey(cfg, key)) return Value(maskValue(cfg, val.as_string()));
    Value desc = describeBinary(bin, val);
    return desc.is_undef() ? Value(cleanString(cfg, val.as_string())) : desc;
  }

  if (ringMark(val)) return Value(CIRCULAR);
  if (val.is_func() || val.is_sentinel()) return Value::undef();

  if (!val.is_node()) {
    return sensitiveKey(cfg, key) ? getp(cfg, "mask") : val;
  }

  const void* id = val.is_list() ? static_cast<const void*>(val.as_list().get())
                                 : static_cast<const void*>(val.as_map().get());
  if (MAXDEPTH <= depth || std::find(seen.begin(), seen.end(), id) != seen.end()) {
    return Value(CIRCULAR);
  }

  if (sensitiveKey(cfg, key)) return getp(cfg, "mask");

  seen.push_back(id);
  Value out;
  if (val.is_list()) {
    out = vlist();
    long long i = 0;
    for (const auto& item : *val.as_list()) {
      Value v = snapshot(cfg, bin, item, Value(i++), depth + 1, seen);
      if (!v.is_undef()) out.as_list()->push_back(v);
    }
  } else {
    out = plain(cfg, bin, val, depth, seen);
  }
  seen.pop_back();
  return out;
}

Value plain(const Value& cfg, const BinaryBodies& bin, const Value& val, int depth,
            std::vector<const void*>& seen) {
  Value out = vmap();
  for (const auto& kv : *val.as_map()) {
    Value v = snapshot(cfg, bin, kv.second, Value(kv.first), depth + 1, seen);
    if (!v.is_undef()) map_put(out, cleanName(cfg, out, kv.first), v);
  }
  return out;
}

Value cleanValue(const Value& cfg, const Value& val, const BinaryBodies& bin = BinaryBodies()) {
  if (is_false(getp(cfg, "active"))) return val;
  if (val.is_string()) return Value(cleanString(cfg, val.as_string()));
  std::vector<const void*> seen;
  return snapshot(cfg, bin, ringCut(val), Value::undef(), 0, seen);
}

// Every scalar under a sensitive name, at any depth and of any shape, is
// registered: a credential mistyped as a map or a number is still a
// credential, and the validation error that rejects it quotes it.
void addSensitive(const Value& cfg, const Value& val, bool under, int depth,
                  std::vector<const void*>& seen) {
  if (MAXDEPTH <= depth) return;
  if (val.is_string() || val.is_number()) {
    if (under) cleanAdd(cfg, val.is_string() ? val : Value(Struct::stringify(val)));
    return;
  }
  if (!val.is_node()) return;
  const void* id = val.is_list() ? static_cast<const void*>(val.as_list().get())
                                 : static_cast<const void*>(val.as_map().get());
  if (std::find(seen.begin(), seen.end(), id) != seen.end()) return;
  seen.push_back(id);
  if (val.is_list()) {
    for (const auto& item : *val.as_list()) addSensitive(cfg, item, under, depth + 1, seen);
  } else {
    for (const auto& kv : *val.as_map()) {
      bool sub = under || sensitiveKey(cfg, Value(kv.first));
      addSensitive(cfg, kv.second, sub, depth + 1, seen);
    }
  }
}

}  // namespace

std::string cleanBase64(const std::string& in) {
  static const char* ALPHABET =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve(((in.size() + 2) / 3) * 4);
  for (size_t i = 0; i < in.size(); i += 3) {
    unsigned int v = static_cast<unsigned int>(static_cast<unsigned char>(in[i])) << 16;
    if (i + 1 < in.size()) v |= static_cast<unsigned int>(static_cast<unsigned char>(in[i + 1])) << 8;
    if (i + 2 < in.size()) v |= static_cast<unsigned int>(static_cast<unsigned char>(in[i + 2]));
    out += ALPHABET[(v >> 18) & 0x3f];
    out += ALPHABET[(v >> 12) & 0x3f];
    out += (i + 1 < in.size()) ? ALPHABET[(v >> 6) & 0x3f] : '=';
    out += (i + 2 < in.size()) ? ALPHABET[v & 0x3f] : '=';
  }
  return out;
}

std::vector<std::string> cleanStrings(const Value& values) {
  std::vector<std::string> out;
  if (!values.is_list()) return out;
  for (const auto& v : *values.as_list()) {
    if (v.is_string()) out.push_back(v.as_string());
  }
  return out;
}

// Each clean setting's default: the table's where the spec holds a type, else the spec's.
Value cleanDefaults() {
  Value out = vmap();
  for (const char* key : {"active", "keys", "values", "mask", "hint", "min"}) {
    std::string id = std::string("clean.") + key;
    const OptionEntry* entry = OPTION(id);
    Value val = nullptr != entry && !entry->dflt.is_undef() ? Struct::clone(entry->dflt)
      : optionWalk(sharedOptspec(), optionPath(id));
    if (!val.is_undef()) map_put(out, key, val);
  }
  return out;
}

// The derived clean block, from the clean options merged over the spec.
Value makeCleanConfig(const Value& cleanopts) {
  Value opts = cleanopts.is_map() ? cleanopts : vmap();
  Value keys = vlist();
  for (const auto& k : cleanKeys(getp(opts, "keys"))) keys.as_list()->push_back(Value(k));
  Value mask = getp(opts, "mask");
  long long min = count(getp(opts, "min"), 4);
  Value cfg = vmap();
  map_put(cfg, "active", Value(!is_false(getp(opts, "active"))));
  map_put(cfg, "keys", keys);
  map_put(cfg, "values", vlist());
  map_put(cfg, "mask", mask.is_string() ? mask : Value("[redacted]"));
  map_put(cfg, "hint", Value(count(getp(opts, "hint"), 0)));
  map_put(cfg, "min", Value(1 > min ? 1LL : min));
  return cfg;
}

// A context without a registry (makeError is reached with a bare one) still
// masks by the defaults.
Value cleanConfig(CtxPtr ctx) {
  if (ctx && ctx->cleancfg.is_map()) return ctx->cleancfg;
  return makeCleanConfig(cleanDefaults());
}

Value cleanValues(const Value& cfg) {
  std::shared_lock<std::shared_mutex> guard(cleanRegistryLock());
  return getp(cfg, "values");
}

bool cleanKnown(const Value& values, const std::string& form) {
  if (!values.is_list()) return false;
  for (const auto& v : *values.as_list()) {
    if (v.is_string() && v.as_string() == form) return true;
  }
  return false;
}

// Register a secret value. Idempotent; shorter than `min` is not a secret
// the SDK can mask without blanking ordinary text. A registration publishes
// a new list and never changes a published one.
void cleanAdd(const Value& cfg, const Value& value) {
  if (!cfg.is_map() || !value.is_string()) return;
  size_t min = static_cast<size_t>(count(getp(cfg, "min"), 4));
  const std::string& raw = value.as_string();
  if (raw.size() < min) return;
  std::vector<std::string> longForms;
  for (const auto& form : forms(raw)) {
    if (min <= form.size()) longForms.push_back(form);
  }
  auto unknown = [&longForms](const Value& values) {
    std::vector<std::string> out;
    for (const auto& form : longForms) {
      if (!cleanKnown(values, form)) out.push_back(form);
    }
    return out;
  };
  if (unknown(cleanValues(cfg)).empty()) return;
  std::unique_lock<std::shared_mutex> guard(cleanRegistryLock());
  Value values = getp(cfg, "values");
  std::vector<std::string> added = unknown(values);
  if (added.empty()) return;
  Value next = vlist();
  if (values.is_list()) *next.as_list() = *values.as_list();
  auto& list = *next.as_list();
  for (const auto& form : added) list.push_back(Value(form));
  std::stable_sort(list.begin(), list.end(), [](const Value& a, const Value& b) {
    return a.as_string().size() > b.as_string().size();
  });
  map_put(cfg, "values", next);
}

void cleanAdd(CtxPtr ctx, const Value& value) {
  cleanAdd(cleanConfig(ctx), value);
}

std::string cleanString(const Value& cfg, const std::string& text) {
  std::string out = text;
  Value values = cleanValues(cfg);
  if (!values.is_list()) return out;
  for (const auto& v : *values.as_list()) {
    if (!v.is_string() || v.as_string().empty()) continue;
    if (std::string::npos != out.find(v.as_string())) {
      out = replace_all(out, v.as_string(), maskValue(cfg, v.as_string()));
    }
  }
  return out;
}

// Clean a value on its way out: a string is redacted; anything else comes
// back as a masked plain-data copy.
Value clean(CtxPtr ctx, const Value& val) {
  return cleanValue(cleanConfig(ctx), val, binaryBodies(ctx));
}

// An SdkError is cleaned IN PLACE: it is about to be thrown, and its
// identity matters to the caller.
void cleanError(CtxPtr ctx, const SdkErrorPtr& err) {
  if (!err) return;
  Value cfg = cleanConfig(ctx);
  if (is_false(getp(cfg, "active"))) return;
  BinaryBodies bin = binaryBodies(ctx);
  err->msg = cleanString(cfg, err->msg);
  err->code = cleanString(cfg, err->code);
  err->result = cleanValue(cfg, err->result, bin);
  err->spec = cleanValue(cfg, err->spec, bin);
  if (err->resume) {
    auto t = std::make_shared<BinaryResumeToken>(*err->resume);
    for (std::string* field : { &t->entity, &t->slot, &t->part, &t->etag, &t->sha256 }) {
      *field = cleanString(cfg, *field);
    }
    for (auto& kv : t->match) kv.second = cleanString(cfg, kv.second);
    err->resume = t;
  }
}

void cleanAddSensitive(const Value& cfg, const Value& val, bool under) {
  std::vector<const void*> seen;
  addSensitive(cfg, val, under, 0, seen);
}

void cleanAddSensitive(CtxPtr ctx, const Value& val, bool under) {
  cleanAddSensitive(cleanConfig(ctx), val, under);
}

// Is this key name sensitive under the context's clean configuration?
bool cleanKey(CtxPtr ctx, const Value& key) {
  return sensitiveKey(cleanConfig(ctx), key);
}

// Whether a named value is a secret: by its name, or by a registered value it
// holds. Answered with clean off too: a redirect asks, not a diagnostic.
bool cleanSecret(CtxPtr ctx, const Value& key, const std::string& value) {
  const Value cfg = cleanConfig(ctx);
  if (sensitiveKey(cfg, key)) return true;
  const std::vector<std::string> known = cleanStrings(cleanValues(cfg));
  return std::any_of(known.begin(), known.end(), [&value](const std::string& form) {
    return !form.empty() && std::string::npos != value.find(form);
  });
}

}  // namespace util
}  // namespace sdk
