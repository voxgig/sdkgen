// ProjectName SDK — test feature: in-memory mock transport (mirrors java
// feature/TestFeature.java). Serves entity fixtures (options.entity) through
// the normal pipeline, and optionally simulates network conditions via the
// `net` block (latency / failures / outages) over the mock.

#ifndef SDK_FEATURE_TEST_HPP
#define SDK_FEATURE_TEST_HPP

#include <algorithm>
#include <cstdio>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "../utility/param.hpp"
#include "base.hpp"
#include "options.hpp"
#include "../utility/sha2.hpp"
#include "../utility/transfer.hpp"

namespace sdk {

class TestFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();
  int netcalls = 0;

  TestFeature() : BaseFeature("test", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;

    Value entity = Helpers::toMapAny(getp(options, "entity"));
    client->mode = "test";

    // Ensure entity ids are correct (2-deep maps get id = their key).
    if (entity.is_map()) {
      Value config = ctx->config;
      Struct::walk(entity, [config](const Value& key, const Value& val, const Value& parent,
                                    const std::vector<std::string>& path) -> Value {
        if (path.size() == 2 && val.is_map() && key.is_string()) {
          map_put(val, "id", key);
          std::string declared = declaredIdField(config, path[0]);
          for (const std::string& idField : ownIdFields(config, path[0])) {
            // A seed that says what its route's parameter holds keeps it.
            if (idField == declared || is_nullish(getp(val, idField))) map_put(val, idField, key);
          }
        }
        return val;
      });
    }

    entities = entity.is_map() ? entity : vmap();
    seedSlots(getp(options, "binary"));

    std::function<Value(CtxPtr, const std::string&, const Value&)> testFetcher =
        [this](CtxPtr fctx, const std::string& fullurl, const Value& fetchdef) -> Value {
      return this->serve(fctx, fetchdef);
    };

    Value net = Helpers::toMapAny(getp(options, "net"));
    if (!net.is_map()) {
      ctx->utility->fetcher = testFetcher;
    } else {
      ctx->utility->fetcher = makeNetsim(net, testFetcher);
    }
  }

  // The byte store's slots described, never their bytes:
  // {entity: {id: {slot: {size, type, etag}}}}, the unnamed slot as `$body`.
  Value slots() {
    std::lock_guard<std::mutex> hold(lock);
    Value out = vmap();
    for (auto& kv : store) {
      StoredSlot& s = tagged(kv.second);
      Value em = getp(out, s.entity);
      if (!em.is_map()) { em = vmap(); map_put(out, s.entity, em); }
      Value im = getp(em, s.id);
      if (!im.is_map()) { im = vmap(); map_put(em, s.id, im); }
      map_put(im, s.slot.empty() ? "$body" : s.slot, describe(s));
    }
    return out;
  }

  // `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`:
  // content is a string (its bytes) or a list of byte values; the unnamed slot
  // is seeded as `$body`. A seed with no type is answered as the type its
  // operation declares; a seeded digest is answered as given.
  void seedSlots(const Value& seeds) {
    if (!seeds.is_map()) return;
    std::lock_guard<std::mutex> hold(lock);
    for (const auto& e : *seeds.as_map()) {
      if (!e.second.is_map()) continue;
      for (const auto& i : *e.second.as_map()) {
        if (!i.second.is_map()) continue;
        for (const auto& k : *i.second.as_map()) {
          Value seed = k.second;
          std::string type, digest;
          bool hasDigest = false;
          if (seed.is_map()) {
            type = as_str(getp(seed, "type"));
            Value d = getp(seed, "digest");
            hasDigest = d.is_string();
            if (hasDigest) digest = d.as_string();
            seed = getp(seed, "data");
          }
          std::string data;
          if (seed.is_string()) {
            data = seed.as_string();
          } else if (seed.is_list()) {
            for (const auto& b : *seed.as_list()) {
              data += static_cast<char>(b.is_number() ? static_cast<int>(b.as_int()) & 255 : 0);
            }
          }
          StoredSlot& s = put(e.first, i.first, "$body" == k.first ? "" : k.first, data, type, true);
          if (hasDigest) s.digest = digest;
        }
      }
    }
  }

private:
  // Requests at once share the records, the byte store and the call count,
  // under the lock.
  std::mutex lock;
  Value entities = Value::undef();

  // The byte store: bytes per (entity, record id, slot), beside the records
  // and never in them. The unnamed slot is "".
  struct StoredSlot {
    std::string entity, id, slot;
    std::string data;
    std::string type;
    bool untyped = false;
    std::string etag;   // empty until first used
    std::string digest; // as seeded, else computed with the etag
  };
  std::map<std::string, StoredSlot> store;
  enum class SlotKind { None, Read, Write, Parts };
  static constexpr size_t SLOT_CHUNK = 65536;

  static std::string slotKey(const std::string& e, const std::string& i, const std::string& s) {
    return e + std::string(1, '\0') + i + std::string(1, '\0') + s;
  }

  StoredSlot* find(const std::string& e, const std::string& i, const std::string& s) {
    auto it = store.find(slotKey(e, i, s));
    return it == store.end() ? nullptr : &it->second;
  }

  // Keeps a copy of the bytes, replacing what the slot held.
  StoredSlot& put(const std::string& e, const std::string& i, const std::string& s,
                  const std::string& data, const std::string& type, bool seeded) {
    StoredSlot& out = store[slotKey(e, i, s)];
    out = StoredSlot();
    out.entity = e;
    out.id = i;
    out.slot = s;
    out.data = data;
    out.untyped = seeded && type.empty();
    out.type = type.empty() ? "application/octet-stream" : type;
    return out;
  }

  static std::string base64(const std::string& raw) {
    static const char ALPHA[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    const auto* in = reinterpret_cast<const uint8_t*>(raw.data());
    size_t n = raw.size();
    for (size_t i = 0; i < n; i += 3) {
      uint32_t v = (uint32_t)in[i] << 16 | (i + 1 < n ? (uint32_t)in[i + 1] << 8 : 0) |
        (i + 2 < n ? in[i + 2] : 0);
      out += ALPHA[v >> 18 & 63];
      out += ALPHA[v >> 12 & 63];
      out += i + 1 < n ? ALPHA[v >> 6 & 63] : '=';
      out += i + 2 < n ? ALPHA[v & 63] : '=';
    }
    return out;
  }

  // The strong etag (the first half of the SHA-256, in hex) and the digest.
  static StoredSlot& tagged(StoredSlot& s) {
    if (!s.etag.empty()) return s;
    std::string sum = sha2::sha_of("sha-256", s.data);
    if (s.digest.empty()) s.digest = "sha-256=:" + base64(sum) + ":";
    char hex[3];
    s.etag = "\"";
    for (int i = 0; i < 16; i++) {
      std::snprintf(hex, sizeof(hex), "%02x", static_cast<unsigned char>(sum[i]));
      s.etag += hex;
    }
    s.etag += "\"";
    return s;
  }

  static Value describe(const StoredSlot& s) {
    return vmap({{"size", Value(static_cast<long long>(s.data.size()))}, {"type", Value(s.type)},
                 {"etag", Value(s.etag)}});
  }

  static bool sideBinary(const Value& side, const std::string& kind) {
    return kind == as_str(getp(side, "kind")) && is_true(getp(side, "binary"));
  }

  // Whether the entity answers its own bytes: an unnamed load point whose
  // response is raw and binary.
  static bool unnamedRead(const Value& config, const std::string& entityName) {
    Value points = Struct::getpath(config, {"entity", entityName, "op", "load", "points"});
    if (!points.is_list()) return false;
    for (const auto& p : *points.as_list()) {
      if (sideBinary(getp(p, "response"), "raw") && is_nullish(actionOf(p))) return true;
    }
    return false;
  }

  // What a point moves: bytes out of a slot, bytes into one, or a multipart
  // body whose binary fields each fill a slot. A raw binary body is a slot
  // write only when the slot is named, or is the entity's own bytes; any
  // other is the plain operation's body, not kept.
  static SlotKind slotKind(const Value& config, const std::string& entityName, const Value& point,
                           const std::string& opname) {
    bool writes = "create" == opname || "update" == opname || "patch" == opname;
    if ("load" == opname && sideBinary(getp(point, "response"), "raw")) return SlotKind::Read;
    Value body = getp(point, "body");
    if (writes && sideBinary(body, "raw") &&
        (!is_nullish(actionOf(point)) || unnamedRead(config, entityName))) {
      return SlotKind::Write;
    }
    if (writes && "multipart" == as_str(getp(body, "kind"))) {
      Value fields = getp(body, "fields");
      if (fields.is_list()) {
        for (const auto& f : *fields.as_list()) {
          if (is_true(getp(f, "binary"))) return SlotKind::Parts;
        }
      }
    }
    return SlotKind::None;
  }

  // The whole request body, as the server reads it: a string's bytes, or a
  // body function's chunks.
  static std::string bodyBytes(const Value& body) {
    if (body.is_string()) return body.as_string();
    std::string out;
    if (!body.is_injector()) return out;
    for (;;) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      if (!chunk.is_string() || chunk.as_string().empty()) break;
      out += chunk.as_string();
    }
    return out;
  }

  static std::string trim(const std::string& s) {
    size_t b = s.find_first_not_of(" \t");
    if (std::string::npos == b) return "";
    return s.substr(b, s.find_last_not_of(" \t") - b + 1);
  }

  // Whether a comma list of etags holds the tag: strongly, or ignoring W/.
  static bool etagIn(const std::string& list, const std::string& etag, bool weak) {
    auto bare = [weak](std::string t) { return weak && 0 == t.rfind("W/", 0) ? t.substr(2) : t; };
    std::string want = bare(etag);
    size_t at = 0;
    for (;;) {
      size_t comma = list.find(',', at);
      std::string tag = trim(list.substr(at, std::string::npos == comma ? std::string::npos : comma - at));
      if (bare(tag) == want) return true;
      if (std::string::npos == comma) return false;
      at = comma + 1;
    }
  }

  // The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), or 0.
  static int precondition(StoredSlot* s, const Value& headers, bool read) {
    std::string ifMatch = trim(util::headerValue(headers, "if-match"));
    if (!ifMatch.empty() && (nullptr == s || ("*" != ifMatch && !etagIn(ifMatch, s->etag, false)))) {
      return 412;
    }
    std::string ifNone = trim(util::headerValue(headers, "if-none-match"));
    if (!ifNone.empty() && nullptr != s && ("*" == ifNone || etagIn(ifNone, s->etag, true))) {
      return read ? 304 : 412;
    }
    return 0;
  }

  // Digits only, and no larger than a size can be: -1 for anything else.
  static long long digits(const std::string& s) {
    if (s.empty() || 18 < s.size()) return -1;
    long long v = 0;
    for (char c : s) {
      if (!ascii::digit(c)) return -1;
      v = v * 10 + (c - '0');
    }
    return v;
  }

  // One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`: 1 with the range, -1
  // when it cannot be satisfied, 0 when it is ignored and the whole answers.
  static int rangeOf(const std::string& header, size_t size, size_t& start, size_t& end) {
    std::string h;
    for (char c : header) {
      if (' ' != c && '\t' != c) h += c;
    }
    if (0 != lowerOf(h.substr(0, 6)).compare("bytes=")) return 0;
    h = h.substr(6);
    size_t dash = h.find('-');
    if (std::string::npos == dash || std::string::npos != h.find_first_not_of("0123456789-") ||
        std::string::npos != h.find('-', dash + 1)) return 0;
    std::string a = h.substr(0, dash), b = h.substr(dash + 1);
    if (a.empty() && b.empty()) return 0;
    if (a.empty()) {
      long long last = digits(b);
      if (last < 0) return 0;
      if (0 == last || 0 == size) return -1;
      start = static_cast<size_t>(last) < size ? size - static_cast<size_t>(last) : 0;
      end = size - 1;
      return 1;
    }
    long long from = digits(a);
    long long to = b.empty() ? static_cast<long long>(size) - 1 : digits(b);
    if (from < 0 || (!b.empty() && to < 0)) return 0;
    if (static_cast<long long>(size) <= from) return -1;
    if (to < from) return 0;
    start = static_cast<size_t>(from);
    end = static_cast<size_t>(std::min(to, static_cast<long long>(size) - 1));
    return 1;
  }

  // An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
  // match what arrived.
  static bool digestHolds(const std::string& header, const std::string& data) {
    std::string lower = lowerOf(header);
    for (const char* alg : { "sha-256", "sha-512" }) {
      std::string name = alg;
      for (size_t at = lower.find(name); std::string::npos != at; at = lower.find(name, at + 1)) {
        if (0 != at && ',' != lower[at - 1] && ' ' != lower[at - 1]) continue;
        size_t q = lower.find_first_not_of(' ', at + name.size());
        if (std::string::npos == q || '=' != lower[q]) continue;
        q = lower.find_first_not_of(' ', q + 1);
        if (std::string::npos == q || ':' != lower[q]) continue;
        size_t close = header.find(':', q + 1);
        std::string given = header.substr(q + 1, std::string::npos == close ? std::string::npos : close - q - 1);
        return given == base64(sha2::sha_of(name, data));
      }
    }
    return true;
  }

  // An answer of bytes: a stream in chunks, as a streaming transport gives
  // one, and the whole as the body.
  static Value bytesAnswer(int status, const std::string& text, const Value& headers,
                           const std::string* data) {
    Value out = vmap({{"status", Value(status)}, {"statusText", Value(text)}, {"headers", headers},
                      {"json", json_thunk(Value::undef())}});
    if (nullptr != data) {
      auto bytes = std::make_shared<std::string>(*data);
      auto at = std::make_shared<size_t>(0);
      map_put(out, "body", Value(*bytes));
      map_put(out, "stream", Value(vs::Injector([bytes, at](vs::Injection&, const Value& arg,
          const std::string&, const Value&) -> Value {
        if ((arg.is_string() && "cancel" == arg.as_string()) || bytes->size() <= *at) {
          *at = bytes->size();
          return Value::undef();
        }
        size_t n = std::min(SLOT_CHUNK, bytes->size() - *at);
        Value chunk(bytes->substr(*at, n));
        *at += n;
        return chunk;
      })));
    }
    return out;
  }

  static void explainSlot(const CtxPtr& ctx, const StoredSlot& s) {
    if (!ctx->ctrl || !ctx->ctrl->explain.is_map()) return;
    const Value held = getp(ctx->ctrl->explain, "test");
    const Value test = held.is_map() ? Value(std::make_shared<vs::Map>(*held.as_map())) : vmap();
    map_put(test, "slot", describe(s));
    map_put(ctx->ctrl->explain, "test", test);
  }

  Value notFound(CtxPtr ctx) {
    return respond(ctx, 404, Value(nullptr), extra1("statusText", Value("Not found")));
  }

  static std::string idText(const Value& id) {
    return id.is_string() ? id.as_string() : Struct::stringify(id);
  }

  // The record a slot point names by its path parameters. A point with none
  // names the entity's one record: the first by key, where more are held.
  Value slotRecord(CtxPtr ctx, const Value& entmap) {
    Value args = vmap();
    for (const std::string& name : pathParams(ctx->point)) {
      map_put(args, name, util::paramValue(ctx, ctx->point, name));
    }
    if (args.as_map()->empty()) {
      std::vector<std::string> keys = Struct::keysof(entmap);
      Value ent = keys.empty() ? Value::undef() : getp(entmap, Value(keys[0]));
      return ent.is_map() ? ent : Value::undef();
    }
    std::vector<Value> found = matching(ctx, entmap, args);
    if (found.empty() || !found[0].is_map()) return Value::undef();
    Struct::delprop(found[0], Value("$KEY"));
    return found[0];
  }

  // A slot with no type, or with one that its read does not declare, is
  // answered as the type that the read declares.
  static std::string answeredType(const CtxPtr& ctx, const StoredSlot& s) {
    Value media = getp(getp(ctx->point, "response"), "media");
    bool undeclared = s.untyped || !util::declaredType(ctx->point, util::essence(s.type));
    return undeclared && media.is_string() && !media.as_string().empty() ? media.as_string() : s.type;
  }

  Value slotAnswer(CtxPtr ctx, const Value& entmap, const Value& fetchdef, SlotKind way,
                   const std::string* body) {
    Value ent = slotRecord(ctx, entmap);
    if (!ent.is_map()) return notFound(ctx);
    std::string id = idText(getp(ent, "id"));
    Value action = actionOf(ctx->point);
    std::string slot = action.is_string() ? action.as_string() : "";
    Value headers = getp(fetchdef, "headers");
    StoredSlot* stored = find(ctx->op->entity, id, slot);
    if (nullptr != stored) tagged(*stored);

    if (SlotKind::Write == way) {
      if (nullptr == body) return Value::undef();
      const std::string& data = *body;
      if (0 != precondition(stored, headers, false)) {
        return respond(ctx, 412, Value(nullptr), extra1("statusText", Value("Precondition Failed")));
      }
      if (!digestHolds(util::headerValue(headers, "repr-digest"), data)) {
        return respond(ctx, 400, Value(nullptr), extra1("statusText", Value("Digest Mismatch")));
      }
      StoredSlot& s = tagged(put(ctx->op->entity, id, slot, data,
        trim(util::headerValue(headers, "content-type")), false));
      explainSlot(ctx, s);
      return respond(ctx, 200, Struct::clone(ent), extra1("headers", vmap({{"etag", Value(s.etag)}})));
    }

    if (nullptr == stored) return notFound(ctx);
    explainSlot(ctx, *stored);

    int failed = precondition(stored, headers, true);
    if (412 == failed) return bytesAnswer(412, "Precondition Failed", vmap(), nullptr);
    if (304 == failed) return bytesAnswer(304, "Not Modified", vmap({{"etag", Value(stored->etag)}}), nullptr);

    std::string ifRange = trim(util::headerValue(headers, "if-range"));
    size_t start = 0, end = 0;
    int ranged = ifRange.empty() || ifRange == stored->etag
      ? rangeOf(util::headerValue(headers, "range"), stored->data.size(), start, end) : 0;
    std::string total = std::to_string(stored->data.size());
    if (ranged < 0) {
      return bytesAnswer(416, "Range Not Satisfiable", vmap({{"content-range", Value("bytes */" + total)}}),
        nullptr);
    }
    Value tags = vmap({{"etag", Value(stored->etag)}, {"accept-ranges", Value("bytes")},
                       {"repr-digest", Value(stored->digest)},
                       {"content-type", Value(answeredType(ctx, *stored))}});
    if (0 < ranged) {
      std::string part = stored->data.substr(start, end - start + 1);
      map_put(tags, "content-length", Value(std::to_string(part.size())));
      map_put(tags, "content-range", Value("bytes " + std::to_string(start) + "-" +
        std::to_string(end) + "/" + total));
      return bytesAnswer(206, "Partial Content", tags, &part);
    }
    map_put(tags, "content-length", Value(total));
    return bytesAnswer(200, "OK", tags, &stored->data);
  }

  // A multipart write fills a slot per binary field, named for the field: a
  // list field keeps its last part.
  bool partsStored(CtxPtr ctx, const std::string& id, const Value& fetchdef, const std::string& raw) {
    std::string type = util::headerValue(getp(fetchdef, "headers"), "content-type");
    size_t b = type.find("boundary=");
    if (std::string::npos == b) return false;
    b += 9;
    bool quoted = b < type.size() && '"' == type[b];
    if (quoted) b++;
    size_t bend = type.find_first_of(quoted ? "\"" : "; \t", b);
    std::string delim = "--" + type.substr(b, std::string::npos == bend ? std::string::npos : bend - b);
    Value fields = getp(getp(ctx->point, "body"), "fields");

    size_t at = raw.find(delim);
    while (std::string::npos != at) {
      size_t start = at + delim.size();
      if (0 == raw.compare(start, 2, "--")) return true;
      if (raw.size() < start + 2) return false;
      size_t part = start + 2;
      size_t next = raw.find("\r\n" + delim, part);
      if (std::string::npos == next) return false;
      size_t split = raw.find("\r\n\r\n", part);
      if (std::string::npos == split || next < split) return false;
      std::string head = raw.substr(part, split - part);
      std::string lower = lowerOf(head);
      std::string name, ptype;
      size_t disp = lower.find("content-disposition:");
      if (std::string::npos != disp) {
        size_t nm = lower.find("name=\"", disp);
        while (std::string::npos != nm && 0 < nm &&
               ('_' == lower[nm - 1] || ascii::alnum(lower[nm - 1]))) {
          nm = lower.find("name=\"", nm + 1);
        }
        if (std::string::npos != nm) name = head.substr(nm + 6, head.find('"', nm + 6) - nm - 6);
      }
      size_t ct = lower.find("content-type:");
      if (std::string::npos != ct) {
        size_t eol = head.find_first_of("\r\n", ct);
        ptype = trim(head.substr(ct + 13, std::string::npos == eol ? std::string::npos : eol - ct - 13));
      }
      if (!name.empty() && fields.is_list()) {
        for (const auto& f : *fields.as_list()) {
          if (name == as_str(getp(f, "name")) && is_true(getp(f, "binary"))) {
            tagged(put(ctx->op->entity, id, name, raw.substr(split + 4, next - split - 4), ptype, false));
          }
        }
      }
      at = next + 2;
    }
    return false;
  }

  Value partsAnswer(CtxPtr ctx, const Value& ent, const Value& fetchdef, const std::string& body,
                    const Value& answer) {
    if (!partsStored(ctx, idText(getp(ent, "id")), fetchdef, body)) {
      return respond(ctx, 400, Value(nullptr), extra1("statusText", Value("Bad Request")));
    }
    return answer;
  }

  // The entity's declared identity field (`entity.id.field`), where it names
  // one other than the `id` every record already carries; empty otherwise.
  static std::string declaredIdField(const Value& config, const std::string& entityName) {
    Value field = Struct::getpath(config, {"entity", entityName, "id", "field"});
    if (!field.is_string()) return "";
    std::string f = field.as_string();
    return "id" == f ? "" : f;
  }

  // The keys besides `id` a record is found by: declared field, then route
  // parameter.
  static std::vector<std::string> ownIdFields(const Value& config, const std::string& entityName) {
    std::vector<std::string> out;
    for (const std::string& f : {declaredIdField(config, entityName), routeIdField(config, entityName)}) {
      if (!f.empty() && "id" != f && std::find(out.begin(), out.end(), f) == out.end()) out.push_back(f);
    }
    return out;
  }

  // The names of a route's path parameters, in order.
  static std::vector<std::string> pathParams(const Value& point) {
    std::vector<std::string> names;
    Value parts = getp(point, "parts");
    if (!parts.is_list()) return names;
    for (const auto& part : *parts.as_list()) {
      if (!part.is_string()) continue;
      const std::vector<std::string> found = util::pathNames(part.as_string());
      names.insert(names.end(), found.begin(), found.end());
    }
    return names;
  }

  // The parameter each part of a path starts with, where it starts with one.
  static std::vector<std::string> leadParams(const Value& point) {
    std::vector<std::string> names;
    Value parts = getp(point, "parts");
    if (!parts.is_list()) return names;
    for (const auto& part : *parts.as_list()) {
      if (!part.is_string() || 0 != part.as_string().rfind("{", 0)) continue;
      const std::vector<std::string> found = util::pathNames(part.as_string());
      if (!found.empty()) names.push_back(found[0]);
    }
    return names;
  }

  // The parameter the entity's own route ends in, else the one query parameter
  // it requires. A route that ends in a literal gives its last parameter, where
  // no operation has a better answer.
  static std::string routeIdField(const Value& config, const std::string& entityName) {
    std::string fallback;
    for (const char* opname : {"load", "remove", "update", "patch"}) {
      Value best = pickPoint(Struct::getpath(config, {"entity", entityName, "op", opname, "points"}));
      std::vector<std::string> names = leadParams(best);
      if (pointTerminal(best) && !names.empty()) return names.back();
      std::vector<std::string> reqd = reqdNames(best, {"query"});
      if (1 == reqd.size()) return reqd[0];
      if (fallback.empty() && !names.empty()) fallback = names.back();
    }
    return fallback.empty() ? "id" : fallback;
  }

  // The key a list's response transform
  // ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record
  // under; empty for any other transform.
  static std::string itemEnvelopeKey(const Value& restf) {
    if (!restf.is_list()) return "";
    const List& spec = *restf.as_list();
    if (3 != spec.size() || !spec[0].is_string() || "`$EACH`" != spec[0].as_string() ||
        !spec[1].is_string() || "body" != spec[1].as_string()) return "";
    Value merge = getp(spec[2], Value("`$MERGE`"));
    if (!merge.is_string()) return "";
    std::string m = merge.as_string();
    if (m.size() < 4 || 0 != m.compare(0, 2, "`.") || '`' != m[m.size() - 1]) return "";
    std::string key = m.substr(2, m.size() - 3);
    return std::string::npos == key.find_first_of(".`$") ? key : "";
  }

  // THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  // `transform.res: `body.item`` describes an API that answers {"item": {...}}
  // and the response transform unwraps that key on the way back. Returning the
  // bare payload means the transform unwraps a property that is not there and
  // the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  Value envelope(CtxPtr ctx, const Value& data) {
    if (is_nullish(data) || !ctx) return data;
    Value tm = getp(ctx->point, "transform");
    Value restf = getp(tm, "res");
    std::string key = itemEnvelopeKey(restf);
    if (!key.empty() && data.is_list()) {
      Value out = vlist();
      for (const auto& item : *data.as_list()) {
        Value wrapped = vmap();
        map_put(wrapped, key, item);
        out.as_list()->push_back(wrapped);
      }
      return out;
    }
    if (!restf.is_string()) return data;
    std::string spec = restf.as_string();
    // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
    // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
    if (spec.size() < 8) return data;
    if (0 != spec.compare(0, 6, "`body.")) return data;
    if ('`' != spec[spec.size() - 1]) return data;
    std::string inner = spec.substr(6, spec.size() - 7);
    if (inner.empty()) return data;
    std::vector<std::string> segs;
    for (size_t at = 0;;) {
      size_t dot = inner.find('.', at);
      if (std::string::npos == dot) { segs.push_back(inner.substr(at)); break; }
      segs.push_back(inner.substr(at, dot - at));
      at = dot + 1;
    }
    Value out = data;
    for (size_t i = segs.size(); i > 0; i--) {
      Value wrapped = vmap();
      map_put(wrapped, segs[i - 1], out);
      out = wrapped;
    }
    return out;
  }

  Value respond(CtxPtr ctx, int status, const Value& data, const Value& extra) {
    Value out = vmap();
    map_put(out, "status", Value(status));
    map_put(out, "statusText", Value("OK"));
    map_put(out, "json", json_thunk(envelope(ctx, data)));
    // Chunks, not text: the mock offers no text.
    map_put(out, "body", vlist({ Value("not-used") }));
    if (extra.is_map()) {
      for (const auto& kv : *extra.as_map()) map_put(out, kv.first, kv.second);
    }
    return out;
  }

  Value extra1(const std::string& key, const Value& val) {
    Value out = vmap();
    map_put(out, key, val);
    return out;
  }

  static bool held(const Value& src, const std::string& key) {
    if (!src.is_map()) return false;
    Value v = getp(src, key, Value(nullptr));
    return !is_nullish(v) && !(v.is_string() && v.as_string() == "__UNDEFINED__");
  }

  // Requests at once read and write the records one at a time. A body is read
  // only for a record that is there, and outside the lock, as its source can
  // make a request of its own; the answer then looks the record up again.
  Value serve(CtxPtr ctx, const Value& fetchdef) {
    {
      std::lock_guard<std::mutex> hold(lock);
      Value out = serve(ctx, fetchdef, nullptr);
      if (!out.is_undef()) return out;
    }
    std::string body = bodyBytes(getp(fetchdef, "body"));
    std::lock_guard<std::mutex> hold(lock);
    return serve(ctx, fetchdef, &body);
  }

  // Answers undef where it needs the request's body and was not given it.
  Value serve(CtxPtr ctx, const Value& fetchdef, const std::string* body) {
    OperationPtr op = ctx->op;
    // A record created for an entity nothing seeded is kept for the next call.
    Value entmap = getp(entities, op->entity);
    if (!entmap.is_map()) {
      entmap = vmap();
      map_put(entities, op->entity, entmap);
    }
    SlotKind slotkind = slotKind(ctx->config, op->entity, ctx->point, op->name);
    if (SlotKind::Read == slotkind || SlotKind::Write == slotkind) {
      return slotAnswer(ctx, entmap, fetchdef, slotkind, body);
    }
    bool unread = SlotKind::Parts == slotkind && nullptr == body;

    if (op->name == "load") {
      std::vector<Value> found = matching(ctx, entmap, ctx->reqmatch);
      Value ent = found.empty() ? Value::undef() : found[0];
      if (is_nullish(ent)) return respond(ctx, 404, Value(nullptr), extra1("statusText", Value("Not found")));
      Struct::delprop(ent, Value("$KEY"));
      Value out = Struct::clone(ent);
      return respond(ctx, 200, out, Value::undef());
    } else if (op->name == "list") {
      std::vector<Value> found = matching(ctx, entmap, ctx->reqmatch);
      Value outlist = vlist();
      for (auto& item : found) {
        Struct::delprop(item, Value("$KEY"));
        outlist.as_list()->push_back(item);
      }
      Value out = Struct::clone(outlist);
      return respond(ctx, 200, out, Value::undef());
    } else if (op->name == "update" || op->name == "patch") {
      Value rec = ctx->reqdata.is_map() ? record(ctx) : vmap();
      std::vector<Value> found = matching(ctx, entmap, rec);
      Value ent = found.empty() ? Value::undef() : found[0];
      // update miss: 404, never another record
      if (is_nullish(ent)) return respond(ctx, 404, Value(nullptr), extra1("statusText", Value("Not found")));
      if (unread) return Value::undef();
      if (ent.is_map() && ctx->reqdata.is_map()) {
        take_over(ent, rec);
      }
      Struct::delprop(ent, Value("$KEY"));
      Value out = respond(ctx, 200, Struct::clone(ent), Value::undef());
      return SlotKind::Parts == slotkind ? partsAnswer(ctx, ent, fetchdef, *body, out) : out;
    } else if (op->name == "remove") {
      std::vector<Value> found = matching(ctx, entmap, ctx->reqmatch);
      Value ent = found.empty() ? Value::undef() : found[0];
      // An action has an endpoint of its own, which leaves the record.
      if (ent.is_map() && is_nullish(actionOf(ctx->point))) {
        Value id = getp(ent, "id", Value(nullptr));
        Struct::delprop(entmap, id);
      }
      return respond(ctx, 200, Value(nullptr), Value::undef());
    } else if (op->name == "create") {
      if (unread) return Value::undef();
      buildArgs(ctx, op, ctx->reqdata);
      Value id = util::paramValue(ctx, ctx->point, "id");
      if (is_nullish(id)) {
        // deterministic-ish 16-hex-digit id, from a sequence every client shares
        static std::mutex drawing;
        static unsigned long long s = 0x2545F4914F6CDD1DULL;
        std::lock_guard<std::mutex> draw(drawing);
        auto nib = [&]() {
          s = s * 6364136223846793005ULL + 1442695040888963407ULL;
          return (unsigned)((s >> 48) & 0xffff);
        };
        char buf[20];
        std::snprintf(buf, sizeof(buf), "%04x%04x%04x%04x", nib(), nib(), nib(), nib());
        id = Value(std::string(buf));
      }
      Value ent = record(ctx);
      if (ent.is_map()) {
        Value stored = is_nullish(actionOf(ctx->point)) ? Value::undef() : getp(entmap, id);
        if (stored.is_map()) ent = take_over(stored, ent);
        map_put(ent, "id", id);
        for (const std::string& idField : ownIdFields(ctx->config, op->entity)) {
          if (is_nullish(getp(ent, idField))) map_put(ent, idField, id);
        }
        Struct::setprop(entmap, id, ent);
        Struct::delprop(ent, Value("$KEY"));
        Value out = respond(ctx, 200, Struct::clone(ent), Value::undef());
        return SlotKind::Parts == slotkind ? partsAnswer(ctx, ent, fetchdef, *body, out) : out;
      }
      return respond(ctx, 200, ent, Value::undef());
    }

    return respond(ctx, 404, Value(nullptr), extra1("statusText", Value("Unknown operation")));
  }

  // ---- net simulation over the mock -----------------------------------

  std::function<Value(CtxPtr, const std::string&, const Value&)>
  makeNetsim(const Value& net,
             std::function<Value(CtxPtr, const std::string&, const Value&)> inner) {
    netcalls = 0;
    auto faults = std::make_shared<util::BodyFaults>(getp(net, "body"), net);
    return [this, net, inner, faults](CtxPtr ctx, const std::string& url, const Value& fetchdef) -> Value {
      int call = 0;
      {
        std::lock_guard<std::mutex> hold(lock);
        call = ++netcalls;
      }

      if (fopt::foptBool(net, "offline", false)) {
        netSleep(ctx, fetchdef, net, pickLatency(net));
        throw ctx->makeError("netsim_offline",
            "Simulated network offline (URL was: \"" + url + "\")");
      }
      if (call <= fopt::foptInt(net, "errorTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net));
        throw ctx->makeError("netsim_conn", "Simulated connection error (call " + std::to_string(call) + ")");
      }
      if (call <= fopt::foptInt(net, "failTimes", 0)) {
        netSleep(ctx, fetchdef, net, pickLatency(net));
        int status = fopt::foptInt(net, "failStatus", 503);
        Value out = vmap();
        map_put(out, "status", Value(status));
        map_put(out, "statusText", Value("Simulated Failure"));
        map_put(out, "body", vlist({ Value("not-used") }));
        map_put(out, "json", json_thunk(Value(nullptr)));
        map_put(out, "headers", vmap());
        return out;
      }
      netSleep(ctx, fetchdef, net, pickLatency(net));
      return faults->apply(ctx, inner(ctx, url, fetchdef), fetchdef);
    };
  }

  int pickLatency(const Value& net) {
    Value l = getp(net, "latency");
    if (is_nullish(l)) return 0;
    if (l.is_map()) {
      int mn = fopt::foptInt(l, "min", 0);
      int mx = fopt::foptInt(l, "max", mn);
      if (mx <= mn) return mn;
      return mn + ((mx - mn) >> 1);
    }
    int fixed = fopt::foptInt(net, "latency", 0);
    return fixed < 0 ? 0 : fixed;
  }

  void netSleep(CtxPtr ctx, const Value& fetchdef, const Value& net, int ms) {
    if (fopt::fwait(net, fetchdef, ms)) {
      throw ctx->makeError("request_aborted", "request aborted");
    }
  }

  static bool pointTerminal(const Value& p) {
    Value parts = getp(p, "parts");
    if (!parts.is_list() || parts.as_list()->empty()) return false;
    const Value& last = parts.as_list()->back();
    return last.is_string() && 0 == last.as_string().rfind("{", 0);
  }

  static size_t pointDepth(const Value& p) {
    Value parts = getp(p, "parts");
    return parts.is_list() ? parts.as_list()->size() : 0;
  }

  static Value actionOf(const Value& point) { return getp(getp(point, "select"), "$action"); }

  // The names an endpoint requires among its arguments of these kinds.
  static std::vector<std::string> reqdNames(const Value& point, const std::vector<std::string>& kinds) {
    std::vector<std::string> names;
    for (const std::string& kind : kinds) {
      Value list = getp(getp(point, "args"), kind);
      if (!list.is_list()) continue;
      for (const Value& arg : *list.as_list()) {
        if (is_true(getp(arg, "reqd"))) names.push_back(as_str(getp(arg, "name")));
      }
    }
    return names;
  }

  // The record the mock keeps: the request data without `$body`, which only
  // the wire carries, and `$action`.
  static Value record(const CtxPtr& ctx) {
    Value out = Struct::clone(ctx->reqdata);
    if (out.is_map()) {
      Struct::delprop(out, Value("$body"));
      Struct::delprop(out, Value("$action"));
    }
    return out;
  }

  // Merges what a call gives into a stored record. A list takes the stored one's
  // place, where struct's merge joins the two item by item.
  static Value take_over(const Value& held, const Value& given) {
    clear_lists(held, given);
    return Struct::merge(vlist({held, given}));
  }

  static void clear_lists(const Value& held, const Value& given) {
    for (const auto& kv : *given.as_map()) {
      Value old = getp(held, kv.first);
      if (kv.second.is_list() && old.is_list()) {
        map_put(held, kv.first, vlist());
      } else if (kv.second.is_map() && old.is_map()) {
        clear_lists(old, kv.second);
      }
    }
  }

  // The entity's own endpoint: one that no action names, then a terminal
  // `{param}`, which marks a record route, then the shallower path (the same
  // rule as makePoint).
  static Value pickPoint(const Value& points) {
    if (!points.is_list() || points.as_list()->empty()) return Value::undef();
    Value point = (*points.as_list())[0];
    for (const Value& cand : *points.as_list()) {
      if (is_nullish(actionOf(cand)) != is_nullish(actionOf(point))) {
        if (is_nullish(actionOf(cand))) point = cand;
      } else if (pointTerminal(cand) != pointTerminal(point)) {
        if (pointTerminal(cand)) point = cand;
      } else if (pointDepth(cand) < pointDepth(point)) {
        point = cand;
      }
    }
    return point;
  }

  // The stored records a call means. The route it took may ask for more than the
  // one buildArgs reads, or take it from the entity. Most seeds name no parent,
  // so that rules out only a record that holds another value.
  std::vector<Value> matching(CtxPtr ctx, const Value& entmap, const Value& args) {
    std::vector<Value> found = Struct::select(entmap, buildArgs(ctx, ctx->op, args));
    if (!ctx->point.is_map() || !is_nullish(actionOf(ctx->point))) {
      return found;
    }

    Value idfrom = Struct::getpath(ctx->config, {"entity", ctx->op->entity, "id", "from"});
    for (const char* kind : {"params", "query"}) {
      Value list = Struct::getpath(ctx->point, {"args", kind});
      if (!list.is_list()) continue;
      for (const Value& arg : *list.as_list()) {
        const std::string name = as_str(getp(arg, "name"));
        if (!is_true(getp(arg, "reqd")) || name.empty() || "id" == name) continue;
        Value want = "query" == std::string(kind) ? getp(args, name)
                                                  : util::paramValue(ctx, ctx->point, name);
        if (is_nullish(want)) continue;
        std::vector<Value> kept;
        for (const Value& ent : found) {
          if (agrees(ent, name, as_str(getp(idfrom, name)), want)) kept.push_back(ent);
        }
        found = kept;
      }
    }
    return found;
  }

  // Whether a record holds a value under a name, or none there at all.
  static bool agrees(const Value& ent, const std::string& name, const std::string& from,
                     const Value& want) {
    std::vector<Value> found{getp(ent, name)};
    if (!from.empty()) found.push_back(vs::getpath_v(ent, Value(from)));
    bool none = true;
    for (const Value& one : found) {
      if (is_nullish(one) || Struct::isnode(one)) continue;
      if (Struct::stringify(one) == Struct::stringify(want)) return true;
      none = false;
    }
    return none;
  }

  // An id is compared as text: the call or the record may hold it as a number.
  static std::vector<Value> idForms(const Value& val) {
    const std::string text = Struct::stringify(val);
    if (!text.empty() && std::all_of(text.begin(), text.end(), ascii::digit)) {
      return {vmap({{"`$LIKE`", Value("^" + text + "$")}})};
    }
    return val.is_number() ? std::vector<Value>{val, Value(text)} : std::vector<Value>{val};
  }

  Value buildArgs(CtxPtr ctx, OperationPtr op, const Value& args) {
    std::string opname = op->name;

    Value points = Struct::getpath(ctx->config,
        {"entity", ctx->entity == nullptr ? std::string("") : ctx->entity->getName(),
         "op", opname, "points"});
    Value point = pickPoint(points);

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    std::vector<std::string> compared = reqdNames(point, {"params", "query"});
    compared.push_back("id");

    Value qand = vlist();
    Value q = vmap({{"`$AND`", qand}});

    std::string entityName = ctx->entity == nullptr ? std::string("") : ctx->entity->getName();
    Value idfrom = Struct::getpath(ctx->config, {"entity", entityName, "id", "from"});

    std::vector<std::string> names;
    if (args.is_map()) {
      for (const auto& key : Struct::keysof(args)) names.push_back(key);
    }

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (!held(args, "id")) {
      Value parts = Struct::getpath(ctx->config, {"entity", entityName, "id", "parts"});
      if (!parts.is_list()) parts = opname == "list" ? vlist() : vlist({Value("id")});
      for (const auto& part : *parts.as_list()) {
        if (!part.is_string()) continue;
        std::string pname = part.as_string();
        if (std::find(names.begin(), names.end(), pname) == names.end() &&
            (held(ctx->match, pname) || held(ctx->data, pname))) {
          names.push_back(pname);
        }
      }
    }

    for (const auto& key : names) {
      if (std::find(compared.begin(), compared.end(), key) != compared.end()) {
        Value v = util::paramValue(ctx, ctx->point, key);
        Value ka = getp(op->alias, key);

        Value kf = getp(idfrom, key);

        Value qor = vlist();
        for (const Value& form : idForms(v)) {
          qor.as_list()->push_back(vmap({{key, form}}));
          if (ka.is_string()) {
            qor.as_list()->push_back(vmap({{ka.as_string(), form}}));
          }

          // An alternative, never a replacement: a seed keeping the parameter
          // flat is still found.
          if (kf.is_string() && kf.as_string() != key) {
            Value nest = form;
            std::string path = kf.as_string();
            size_t end = path.size();
            while (true) {
              size_t dot = path.rfind('.', end == 0 ? 0 : end - 1);
              size_t start = (dot == std::string::npos || dot >= end) ? 0 : dot + 1;
              nest = vmap({{path.substr(start, end - start), nest}});
              if (start == 0) break;
              end = start - 1;
            }
            qor.as_list()->push_back(nest);
          }
        }
        qand.as_list()->push_back(vmap({{"`$OR`", qor}}));
      }
    }

    if (ctx->ctrl->explain.is_map()) {
      map_put(ctx->ctrl->explain, "test", vmap({{"query", q}}));
    }

    return q;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_TEST_HPP
