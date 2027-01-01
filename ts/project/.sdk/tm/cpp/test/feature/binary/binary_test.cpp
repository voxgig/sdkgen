// Every binary slot this SDK has, moved through the binary feature. This SDK
// ships no transport, so the listener of the shared suite is a supplied
// system.fetch, in memory: it honours ranges and validators, serves digests
// and a file name, and misbehaves when a case asks it to (mirrors
// tm/ts/test/feature/binary/Binary.test.ts). The slots come from the
// client's own config, so no case names an entity.

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <future>
#include <iostream>
#include <memory>
#include <optional>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#if !defined(_WIN32)
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#include "../../../core/sdk.hpp"
#include "../../../feature/binary/BinaryFeature.hpp"
#include "../../testlib.hpp"

using namespace sdk;

namespace {

#if !CODEC_HAS_HANDLE
// The handle is generated only for an SDK that declares a slot. Without one
// the slot blocks find nothing to call this on, and the session block runs.
class BinaryHandle {
public:
  BinaryHandle(SdkEntityPtr, const std::optional<std::string>&) {}
  std::vector<uint8_t> bytes(const Value& = Value::undef(), const Value& = Value::undef()) { throw none(); }
  SdkEntityPtr put(BinarySource, const Value& = Value::undef(), const Value& = Value::undef()) {
    throw none();
  }
  BinaryReadStreamPtr stream(const Value& = Value::undef(), const Value& = Value::undef()) { throw none(); }
  BinaryReadStreamPtr open(const Value& = Value::undef(), const Value& = Value::undef()) { throw none(); }
  SdkEntityPtr pipe(std::function<void(const std::string&)>, const Value& = Value::undef(),
                    const Value& = Value::undef()) {
    throw none();
  }
  SdkEntityPtr save(const std::string&, const Value& = Value::undef(), const Value& = Value::undef()) {
    throw none();
  }
  SdkEntityPtr saveResume(const std::string&, const BinaryResumeToken&, const Value& = Value::undef(),
                          const Value& = Value::undef()) {
    throw none();
  }
  SdkEntityPtr saveInto(const std::string&, const Value& = Value::undef(), const Value& = Value::undef()) {
    throw none();
  }
  std::optional<BinaryInfo> info() { throw none(); }
  std::optional<BinaryResumeToken> token() { throw none(); }

private:
  static SdkErrorPtr none() {
    return std::make_shared<SdkError>("binary_slot_unknown", "This SDK declares no binary slot.", nullptr);
  }
};

BinaryHandle binaryHandle(SdkEntityPtr entity, const std::optional<std::string>& slot = std::nullopt) {
  return BinaryHandle(std::move(entity), slot);
}
#endif

constexpr std::size_t SIZE = 70000;
const std::string ETAG = "\"v1\"";

// ---- SHA-2 and base64, for what the listener serves --------------------------

static const uint32_t K32[64] = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static const uint64_t K64[80] = {
  0x428a2f98d728ae22ULL, 0x7137449123ef65cdULL, 0xb5c0fbcfec4d3b2fULL, 0xe9b5dba58189dbbcULL,
  0x3956c25bf348b538ULL, 0x59f111f1b605d019ULL, 0x923f82a4af194f9bULL, 0xab1c5ed5da6d8118ULL,
  0xd807aa98a3030242ULL, 0x12835b0145706fbeULL, 0x243185be4ee4b28cULL, 0x550c7dc3d5ffb4e2ULL,
  0x72be5d74f27b896fULL, 0x80deb1fe3b1696b1ULL, 0x9bdc06a725c71235ULL, 0xc19bf174cf692694ULL,
  0xe49b69c19ef14ad2ULL, 0xefbe4786384f25e3ULL, 0x0fc19dc68b8cd5b5ULL, 0x240ca1cc77ac9c65ULL,
  0x2de92c6f592b0275ULL, 0x4a7484aa6ea6e483ULL, 0x5cb0a9dcbd41fbd4ULL, 0x76f988da831153b5ULL,
  0x983e5152ee66dfabULL, 0xa831c66d2db43210ULL, 0xb00327c898fb213fULL, 0xbf597fc7beef0ee4ULL,
  0xc6e00bf33da88fc2ULL, 0xd5a79147930aa725ULL, 0x06ca6351e003826fULL, 0x142929670a0e6e70ULL,
  0x27b70a8546d22ffcULL, 0x2e1b21385c26c926ULL, 0x4d2c6dfc5ac42aedULL, 0x53380d139d95b3dfULL,
  0x650a73548baf63deULL, 0x766a0abb3c77b2a8ULL, 0x81c2c92e47edaee6ULL, 0x92722c851482353bULL,
  0xa2bfe8a14cf10364ULL, 0xa81a664bbc423001ULL, 0xc24b8b70d0f89791ULL, 0xc76c51a30654be30ULL,
  0xd192e819d6ef5218ULL, 0xd69906245565a910ULL, 0xf40e35855771202aULL, 0x106aa07032bbd1b8ULL,
  0x19a4c116b8d2d0c8ULL, 0x1e376c085141ab53ULL, 0x2748774cdf8eeb99ULL, 0x34b0bcb5e19b48a8ULL,
  0x391c0cb3c5c95a63ULL, 0x4ed8aa4ae3418acbULL, 0x5b9cca4f7763e373ULL, 0x682e6ff3d6b2b8a3ULL,
  0x748f82ee5defb2fcULL, 0x78a5636f43172f60ULL, 0x84c87814a1f0ab72ULL, 0x8cc702081a6439ecULL,
  0x90befffa23631e28ULL, 0xa4506cebde82bde9ULL, 0xbef9a3f7b2c67915ULL, 0xc67178f2e372532bULL,
  0xca273eceea26619cULL, 0xd186b8c721c0c207ULL, 0xeada7dd6cde0eb1eULL, 0xf57d4f7fee6ed178ULL,
  0x06f067aa72176fbaULL, 0x0a637dc5a2c898a6ULL, 0x113f9804bef90daeULL, 0x1b710b35131c471bULL,
  0x28db77f523047d84ULL, 0x32caab7b40c72493ULL, 0x3c9ebe0a15c9bebcULL, 0x431d67c49c100d4cULL,
  0x4cc5d4becb3e42b6ULL, 0x597f299cfc657e2aULL, 0x5fcb6fab3ad6faecULL, 0x6c44198c4a475817ULL,
};

#define R32(x, n) (((x) >> (n)) | ((x) << (32 - (n))))
#define R64(x, n) (((x) >> (n)) | ((x) << (64 - (n))))

// SHA-256 (wide 0) or SHA-512 (wide 1) of a whole buffer, into out.
static size_t sha(int wide, const uint8_t* data, size_t n, uint8_t* out) {
  uint32_t h[8] = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c,
    0x1f83d9ab, 0x5be0cd19 };
  uint64_t g[8] = { 0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL, 0x3c6ef372fe94f82bULL,
    0xa54ff53a5f1d36f1ULL, 0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL, 0x1f83d9abfb41bd6bULL,
    0x5be0cd19137e2179ULL };
  size_t bs = wide ? 128 : 64;
  size_t lb = wide ? 16 : 8;
  size_t total = ((n + 1 + lb + bs - 1) / bs) * bs;
  uint8_t* m = (uint8_t*)calloc(1, total);
  memcpy(m, data, n);
  m[n] = 0x80;
  uint64_t bits = (uint64_t)n * 8;
  for (int i = 0; i < 8; i++) m[total - 1 - i] = (uint8_t)(bits >> (8 * i));
  for (size_t at = 0; at < total; at += bs) {
    const uint8_t* p = m + at;
    if (!wide) {
      uint32_t w[64];
      for (int i = 0; i < 16; i++) w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
      for (int i = 16; i < 64; i++) w[i] = w[i - 16] + (R32(w[i - 15], 7) ^ R32(w[i - 15], 18) ^ (w[i - 15] >> 3)) + w[i - 7] + (R32(w[i - 2], 17) ^ R32(w[i - 2], 19) ^ (w[i - 2] >> 10));
      uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], gg = h[6], hh = h[7];
      for (int i = 0; i < 64; i++) {
        uint32_t t1 = hh + (R32(e, 6) ^ R32(e, 11) ^ R32(e, 25)) + ((e & f) ^ (~e & gg)) + K32[i] + w[i];
        uint32_t t2 = (R32(a, 2) ^ R32(a, 13) ^ R32(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
        hh = gg; gg = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
      }
      h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += gg; h[7] += hh;
    } else {
      uint64_t w[80];
      for (int i = 0; i < 16; i++) { w[i] = 0; for (int j = 0; j < 8; j++) w[i] = w[i] << 8 | p[8 * i + j]; }
      for (int i = 16; i < 80; i++) w[i] = w[i - 16] + (R64(w[i - 15], 1) ^ R64(w[i - 15], 8) ^ (w[i - 15] >> 7)) + w[i - 7] + (R64(w[i - 2], 19) ^ R64(w[i - 2], 61) ^ (w[i - 2] >> 6));
      uint64_t a = g[0], b = g[1], c = g[2], d = g[3], e = g[4], f = g[5], gg = g[6], hh = g[7];
      for (int i = 0; i < 80; i++) {
        uint64_t t1 = hh + (R64(e, 14) ^ R64(e, 18) ^ R64(e, 41)) + ((e & f) ^ (~e & gg)) + K64[i] + w[i];
        uint64_t t2 = (R64(a, 28) ^ R64(a, 34) ^ R64(a, 39)) + ((a & b) ^ (a & c) ^ (b & c));
        hh = gg; gg = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
      }
      g[0] += a; g[1] += b; g[2] += c; g[3] += d; g[4] += e; g[5] += f; g[6] += gg; g[7] += hh;
    }
  }
  free(m);
  for (int i = 0; i < 8; i++) {
    if (wide) for (int j = 0; j < 8; j++) out[8 * i + j] = (uint8_t)(g[i] >> (56 - 8 * j));
    else for (int j = 0; j < 4; j++) out[4 * i + j] = (uint8_t)(h[i] >> (24 - 8 * j));
  }
  return wide ? 64 : 32;
}

// `sha-256=:<base64>:` of the data, into out.
static void digest_field(int wide, const uint8_t* data, size_t n, char* out) {
  static const char A[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  uint8_t d[64];
  size_t len = sha(wide, data, n, d);
  size_t o = (size_t)snprintf(out, 10, "%s=:", wide ? "sha-512" : "sha-256");
  for (size_t i = 0; i < len; i += 3) {
    uint32_t v = (uint32_t)d[i] << 16 | (i + 1 < len ? (uint32_t)d[i + 1] << 8 : 0) | (i + 2 < len ? d[i + 2] : 0);
    out[o++] = A[v >> 18 & 63];
    out[o++] = A[v >> 12 & 63];
    out[o++] = i + 1 < len ? A[v >> 6 & 63] : '=';
    out[o++] = i + 2 < len ? A[v & 63] : '=';
  }
  out[o++] = ':';
  out[o] = '\0';
}

std::string digestField(int wide, const std::string& data) {
  char out[160];
  digest_field(wide, reinterpret_cast<const uint8_t*>(data.data()), data.size(), out);
  return out;
}

std::string fileOf(const std::string& url) {
  std::string buf(SIZE, '\0');
  for (std::size_t i = 0; i < SIZE; i++) buf[i] = static_cast<char>((i * 7 + url.size()) & 255);
  return buf;
}

// ---- slots -------------------------------------------------------------------

struct Slot {
  std::string entity;
  std::string slot;
  std::string op;
  std::string url;
  std::string media;
  std::string field;
  Value point;
};

std::vector<Slot> READS, WRITES, PARTS;

std::string urlOf(const Value& point) {
  std::string out;
  Value parts = getp(point, "parts");
  if (parts.is_list()) {
    for (const auto& p : *parts.as_list()) {
      std::string s = as_str(p);
      out += "/" + (!s.empty() && '{' == s[0] ? std::string("p1") : s);
    }
  }
  return out;
}

Value pathParams(const Value& point) {
  Value out = vmap();
  Value parts = getp(point, "parts");
  if (parts.is_list()) {
    for (const auto& p : *parts.as_list()) {
      std::string s = as_str(p);
      if (2 < s.size() && '{' == s.front() && '}' == s.back()) {
        map_put(out, s.substr(1, s.size() - 2), Value("p1"));
      }
    }
  }
  return out;
}

// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
Value params(const Value& point) {
  Value out = pathParams(point);
  Value exist = getp(getp(point, "select"), "exist");
  if (exist.is_list()) {
    for (const auto& f : *exist.as_list()) {
      if (f.is_string() && getp(out, f.as_string()).is_undef()) map_put(out, f.as_string(), Value("p1"));
    }
  }
  return out;
}

std::vector<std::string> sortedKeys(const Value& m) {
  std::vector<std::string> out;
  if (m.is_map()) {
    for (const auto& kv : *m.as_map()) out.push_back(kv.first);
  }
  std::sort(out.begin(), out.end());
  return out;
}

bool isBinary(const Value& side) {
  return "raw" == as_str(getp(side, "kind")) && is_true(getp(side, "binary"));
}

// A slot is the generator's: the entity's own table names it, and the
// config holds the point each of its directions runs on.
bool slotted(const std::vector<BinarySlotDef>& defs, const std::string& op, const std::string& action) {
  return std::any_of(defs.begin(), defs.end(), [&](const BinarySlotDef& d) {
    return d.action == action && ("load" == op ? "load" == d.read : op == d.write);
  });
}

void findSlots() {
  Value entities = getp(sharedConfig(), "entity");
  ProjectNameSDK probe(sdktest::atPath(vmap({ { "base", Value("http://127.0.0.1:1") }, { "auth", vmap({ { "active", Value(false) } }) } })));
  for (const auto& ename : sortedKeys(entities)) {
    SdkEntityPtr e = probe.entityByName(ename);
    if (!e) continue;
    std::vector<BinarySlotDef> defs = e->binarySlots();
    Value ops = getp(getp(entities, ename), "op");
    for (const auto& op : sortedKeys(ops)) {
      bool writes = "update" == op || "patch" == op || "create" == op;
      Value points = getp(getp(ops, op), "points");
      if (!points.is_list()) continue;
      for (const auto& point : *points.as_list()) {
        Value action = getp(getp(point, "select"), "$action");
        Slot one{ ename, action.is_string() ? action.as_string() : "", op, urlOf(point), "", "", point };
        if ("load" == op && isBinary(getp(point, "response")) && slotted(defs, op, one.slot)) {
          one.media = as_str(getp(getp(point, "response"), "media"));
          READS.push_back(one);
        }
        if (writes && isBinary(getp(point, "body")) && slotted(defs, op, one.slot) &&
            std::none_of(WRITES.begin(), WRITES.end(), [&](const Slot& w) {
              return w.entity == one.entity && w.slot == one.slot;
            })) {
          WRITES.push_back(one);
        }
        Value body = getp(point, "body");
        Value fields = getp(body, "fields");
        if (writes && "multipart" == as_str(getp(body, "kind")) && fields.is_list()) {
          for (const auto& f : *fields.as_list()) {
            if (is_true(getp(f, "binary")) && one.field.empty()) {
              one.field = as_str(getp(f, "name"));
              PARTS.push_back(one);
            }
          }
        }
      }
    }
  }
}

// ---- the listener, as a system.fetch -------------------------------------------

struct Arrival {
  std::string method;
  std::string url;
  std::map<std::string, std::string> headers;
  std::string body;
};

std::vector<Arrival> ARRIVED;
std::string FAULT;
std::string NAME = "take.bin";
bool SHORT = false;

std::string mediaFor(const std::string& url) {
  for (const auto& s : READS) {
    if (s.url == url) return s.media;
  }
  return "application/octet-stream";
}

std::string lower(std::string s) {
  for (auto& c : s) c = ascii::lower(c);
  return s;
}

// The body as the transport contract's reader: chunks, then undef.
Value reader(std::string data, std::size_t stallAt) {
  auto at = std::make_shared<std::size_t>(0);
  return Value(vs::Injector([data, at, stallAt](vs::Injection&, const Value& arg, const std::string&,
                                                const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) {
      *at = data.size();
      return Value::undef();
    }
    if (*at >= stallAt && stallAt < data.size()) return vmap({ { "error", Value("the body stalled") } });
    if (*at >= data.size()) return Value::undef();
    std::size_t take = std::min<std::size_t>(8192, std::min(data.size(), stallAt) - *at);
    std::string chunk = data.substr(*at, take);
    *at += take;
    return Value(chunk);
  }));
}

Value answer(const std::string& fullurl, const Value& def) {
  Arrival a;
  a.method = as_str(getp(def, "method"));
  std::size_t scheme = fullurl.find("://");
  std::size_t slash = fullurl.find('/', std::string::npos == scheme ? 0 : scheme + 3);
  a.url = std::string::npos == slash ? "/" : fullurl.substr(slash);
  a.url = a.url.substr(0, a.url.find('?'));
  Value headers = getp(def, "headers");
  if (headers.is_map()) {
    for (const auto& kv : *headers.as_map()) {
      if (kv.second.is_string()) a.headers[lower(kv.first)] = kv.second.as_string();
    }
  }
  Value body = mapget(def, "body");
  if (body.is_string()) a.body = body.as_string();
  else if (body.is_injector()) {
    for (;;) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      if (!chunk.is_string()) break;
      a.body += chunk.as_string();
    }
  }
  ARRIVED.push_back(a);

  Value out = vmap();
  if ("GET" != a.method) {
    auto im = a.headers.find("if-match");
    auto inm = a.headers.find("if-none-match");
    bool fail = (im != a.headers.end() && ETAG != im->second) ||
      (inm != a.headers.end() && "*" == inm->second);
    map_put(out, "status", Value(fail ? 412 : 200));
    map_put(out, "statusText", Value(fail ? "Precondition Failed" : "OK"));
    Value h = vmap({ { "content-type", Value("application/json") } });
    if (!fail) map_put(h, "etag", Value("\"v2\""));
    map_put(out, "headers", h);
    Value json = fail ? vmap({ { "error", Value("precondition") } }) : vmap({ { "id", Value("p1") } });
    map_put(out, "json", json_thunk(json));
    map_put(out, "body", Value(vs::jsonify(json, 0)));
    return out;
  }

  std::string file = fileOf(a.url);
  Value h = vmap({ { "content-type", Value("wrongtype" == FAULT ? "text/html" : mediaFor(a.url)) },
    { "etag", Value(ETAG) }, { "accept-ranges", Value("bytes") } });
  bool printable = std::all_of(NAME.begin(), NAME.end(), [](char c) {
    return 0x20 <= static_cast<unsigned char>(c) && 0x7f > static_cast<unsigned char>(c);
  });
  std::string disp;
  if (printable) {
    disp = "attachment; filename=\"";
    for (char c : NAME) {
      if ('"' == c || '\\' == c) disp += '\\';
      disp += c;
    }
    disp += "\"";
  } else {
    disp = "attachment; filename*=UTF-8''";
    for (unsigned char c : NAME) {
      char enc[4];
      if (ascii::alnum(c) || std::strchr("-._~", c)) disp += static_cast<char>(c);
      else {
        std::snprintf(enc, sizeof(enc), "%%%02X", c);
        disp += enc;
      }
    }
  }
  map_put(h, "content-disposition", Value(disp));
  if ("nodigest" != FAULT && "sha512" != FAULT) {
    map_put(h, "repr-digest", Value(digestField(0, "corrupt" == FAULT ? std::string("x") : file)));
  }
  if ("sha512" == FAULT) map_put(h, "content-digest", Value(digestField(1, file)));

  long a0 = -1, b0 = -1;
  auto rh = a.headers.find("range");
  bool ranged = rh != a.headers.end() && "norange" != FAULT;
  if (ranged) {
    if (1 == std::sscanf(rh->second.c_str(), "bytes=-%ld", &b0)) {
      a0 = static_cast<long>(SIZE) - b0;
      b0 = static_cast<long>(SIZE) - 1;
    } else if (2 != std::sscanf(rh->second.c_str(), "bytes=%ld-%ld", &a0, &b0)) {
      ranged = false;
    }
    if (b0 > static_cast<long>(SIZE) - 1) b0 = static_cast<long>(SIZE) - 1;
    if ("badrange" == FAULT) {
      a0 += 1;
      b0 += 1;
    }
  }
  map_put(out, "statusText", Value("OK"));
  map_put(out, "json", json_thunk(Value::undef()));
  std::string sent;
  std::size_t stallAt = std::string::npos;
  if (ranged) {
    map_put(out, "status", Value(206));
    map_put(h, "content-range", Value("bytes " + std::to_string(a0) + "-" + std::to_string(b0) +
      "/" + std::to_string(SIZE)));
    sent = file.substr(static_cast<std::size_t>(a0), static_cast<std::size_t>(b0 - a0 + 1));
    map_put(h, "content-length", Value(std::to_string(sent.size())));
  } else {
    map_put(out, "status", Value(200));
    sent = file;
    if ("gzip" == FAULT) {
      map_put(h, "content-encoding", Value("gzip"));
      sent = std::string("\x1f\x8b\x08\x00", 4);
      map_put(h, "content-length", Value("4"));
    } else if ("chunked" != FAULT) {
      map_put(h, "content-length", Value(std::to_string(SIZE)));
    }
    if ("stall" == FAULT) stallAt = 1000;
  }
  // Every answer is a byte short, a resume's too, as the reference's
  // shortFetch: a save that resumes still fails.
  if (SHORT) sent = sent.substr(0, sent.size() - 1);
  map_put(out, "headers", h);
  map_put(out, "stream", reader(sent, stallAt));
  return out;
}

Value fetchValue() {
  return Value(vs::Injector([](vs::Injection&, const Value& args, const std::string&,
                               const Value&) -> Value {
    return answer(as_str(vs::getelem(args, Value(int64_t(0)))), vs::getelem(args, Value(int64_t(1))));
  }));
}

// ---- clients and handles -------------------------------------------------------

// The listener finds a file by its route, to which a project may add a prefix.
std::shared_ptr<ProjectNameSDK> client(const Value& opts = Value::undef(),
                                       const Value& sdkopts = Value::undef()) {
  Value binary = vmap({ { "active", Value(true) } });
  if (opts.is_map()) {
    for (const auto& kv : *opts.as_map()) map_put(binary, kv.first, kv.second);
  }
  Value all = vmap({ { "base", Value("http://127.0.0.1:1") }, { "auth", vmap({ { "active", Value(false) } }) },
    { "system", vmap({ { "fetch", fetchValue() } }) },
    { "path", vmap({ { "prefix", Value("") }, { "suffix", Value("") } }) },
    { "feature", vmap({ { "binary", binary } }) } });
  if (sdkopts.is_map()) {
    for (const auto& kv : *sdkopts.as_map()) map_put(all, kv.first, kv.second);
  }
  // An entity holds its client by pointer: each client lives until the end.
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(std::make_shared<ProjectNameSDK>(sdktest::atPath(all)));
  return keep.back();
}

// Headers that state a transfer's length, range or condition.
const std::set<std::string> TRANSFER_HEADERS = { "accept-encoding", "content-length", "if-match",
  "if-none-match", "if-range", "range" };

// Headers that the client, a transfer, or a feature that is on, sends by itself.
const std::set<std::string>& setHeaders() {
  static const std::set<std::string> all = [] {
    std::set<std::string> out = { "accept", "content-digest", "content-type", "cookie",
      "idempotency-key", "repr-digest", "traceparent", "user-agent", "x-client-id", "x-request-id",
      "x-span-id", "x-trace-id" };
    out.insert(TRANSFER_HEADERS.begin(), TRANSFER_HEADERS.end());
    for (const auto& name : sortedKeys(getp(getp(sharedConfig(), "options"), "headers"))) out.insert(lower(name));
    return out;
  }();
  return all;
}

std::vector<Value> listed(const Value& val) { return val.is_list() ? *val.as_list() : std::vector<Value>{}; }

std::vector<Value> declared(const Value& point, const std::string& kind) {
  return listed(getp(getp(point, "args"), kind));
}

std::string nameOf(const Value& arg) { return as_str(getp(arg, "name")); }

std::string wireOf(const Value& arg) {
  std::string wire = as_str(getp(arg, "orig"));
  return wire.empty() ? nameOf(arg) : wire;
}

std::vector<Value> pointsOf(const std::string& entity, const std::string& op) {
  return listed(getp(getp(getp(getp(getp(sharedConfig(), "entity"), entity), "op"), op), "points"));
}

// Whether a call reaches a slot's endpoint without a transfer header, for which the
// suite has no value: else it is left out, by name. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
bool reached(const Slot& s) {
  std::vector<Value> points = pointsOf(s.entity, s.op);
  auto rivals = std::count_if(points.begin(), points.end(), [&](const Value& one) {
    return !s.slot.empty() || !getp(getp(one, "select"), "$action").is_string();
  });
  std::vector<Value> exist = listed(getp(getp(s.point, "select"), "exist"));
  for (const auto& arg : declared(s.point, "header")) {
    bool needed = std::any_of(exist.begin(), exist.end(),
      [&](const Value& one) { return nameOf(arg) == as_str(one); });
    if (1 < rivals && needed && 0 < TRANSFER_HEADERS.count(lower(wireOf(arg)))) {
      std::cout << "binary: " << s.entity << "." << s.op << (s.slot.empty() ? "" : ":" + s.slot)
                << " left out, its endpoint requires " << wireOf(arg) << "\n";
      return false;
    }
  }
  return true;
}

// What a slot's entity holds: what the endpoint requires, less each transfer header, and
// less any other header sent by itself where the endpoint is its operation's only one.
Value held(const Slot& s) {
  Value out = params(s.point);
  const auto& sent = 1 == pointsOf(s.entity, s.op).size() ? setHeaders() : TRANSFER_HEADERS;
  for (const auto& arg : declared(s.point, "header")) {
    if (0 < sent.count(lower(wireOf(arg)))) map_remove(out, nameOf(arg));
  }
  return out;
}

SdkEntityPtr entityOf(const std::shared_ptr<ProjectNameSDK>& sdk, const Slot& s) {
  SdkEntityPtr e = sdk->entityByName(s.entity);
  e->data(held(s));
  e->match(held(s));
  return e;
}

BinaryHandle handle(const std::shared_ptr<ProjectNameSDK>& sdk, const Slot& s) {
  return binaryHandle(entityOf(sdk, s), s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot));
}

// The data a call on the slot's point carries, its selector's action with it.
Value callData(const Slot& s) {
  Value data = params(s.point);
  if (!s.slot.empty()) map_put(data, "$action", Value(s.slot));
  return data;
}

bool has(const std::string& plugin) {
  static auto probe = client();
  return probe->binary && probe->binary->has(plugin);
}

bool featured(const std::string& name) {
  return name == makeFeature(name)->getName();
}

// The fs plugin is built on POSIX files: without them it refuses every
// call, so its cases are left out rather than counted.
bool files() {
#if defined(_WIN32)
  return false;
#else
  return has("fs");
#endif
}

std::string bytesOf(const std::vector<uint8_t>& v) { return std::string(v.begin(), v.end()); }

// ---- the cases ---------------------------------------------------------------------

int RAN = 0;
int FAILED = 0;

struct Fail {
  std::string why;
};

void expect(bool cond, const std::string& what) {
  if (!cond) throw Fail{ what };
}

// The code of what fn threw, or "none".
template <typename F>
SdkErrorPtr refused(F fn) {
  try {
    fn();
  } catch (const SdkErrorPtr& err) {
    return err;
  }
  return nullptr;
}

void expectCode(const SdkErrorPtr& err, const std::string& code) {
  expect(err && err->code == code, "wanted " + code + ", got " +
    (err ? err->code + ": " + err->msg : std::string("none")));
}

// A block that needs what this SDK lacks is left out, and says so once, with
// its counted line at zero.
void lacking(const std::string& block, const std::string& why) {
  std::string at = "binary: " + (block.empty() ? std::string() : block + " ");
  std::cout << at << "skipped, " << why << "\n" << at << "ran 0 case(s), 0 failed\n";
}

const std::string NO_READ = "this SDK declares no binary slot to read";
const std::string ONLY_SESSIONS = "this SDK declares no binary slot, only upload sessions";

void run(const std::string& label, const std::string& name, const std::function<void()>& fn,
         const std::string& fault = "", const std::string& sname = "take.bin", bool shortBody = false) {
  RAN++;
  ARRIVED.clear();
  FAULT = fault;
  NAME = sname;
  SHORT = shortBody;
  try {
    fn();
  } catch (const Fail& f) {
    FAILED++;
    std::cerr << "binary: FAIL " << label << ": " << name << ": " << f.why << "\n";
  } catch (const SdkErrorPtr& err) {
    FAILED++;
    std::cerr << "binary: FAIL " << label << ": " << name << ": " << err->code << ": " << err->msg << "\n";
  }
  SHORT = false;
}

std::string tmpdir() {
  std::string tmpl = (std::filesystem::temp_directory_path() / "binary-test-XXXXXX").string();
  std::vector<char> buf(tmpl.begin(), tmpl.end());
  buf.push_back('\0');
#if defined(_WIN32)
  std::filesystem::create_directories(tmpl);
  return tmpl;
#else
  return std::string(mkdtemp(buf.data()));
#endif
}

std::vector<std::string> entries(const std::string& dir) {
  std::vector<std::string> out;
  for (const auto& e : std::filesystem::directory_iterator(dir)) out.push_back(e.path().filename().string());
  std::sort(out.begin(), out.end());
  return out;
}

void writeFile(const std::string& path, const std::string& data) {
  std::ofstream(path, std::ios::binary) << data;
}

std::string readFile(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  return std::string(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
}

Value range(long long start, long long length) {
  return vmap({ { "range", vmap({ { "start", Value(start) }, { "length", Value(length) } }) } });
}

void readCases(const Slot& s) {
  std::string label = s.entity + "." + s.op + (s.slot.empty() ? "" : ":" + s.slot);
  std::string file = fileOf(s.url);

  run(label, "bytes() reads the whole file, verified", [&]() {
    auto h = handle(client(), s);
    expect(bytesOf(h.bytes()) == file, "the bytes differ");
    auto info = h.info();
    expect(info && SIZE == static_cast<std::size_t>(info->size), "info size");
    expect(info->etag && ETAG == *info->etag, "info etag");
    expect(info->name && "take.bin" == *info->name, "info name");
    expect(info->verified == has("digest"), "info digest verified");
    expect("identity" == ARRIVED[0].headers["accept-encoding"], "no accept-encoding: identity");
  });

  run(label, "bytes() reads a range { start, length }", [&]() {
    auto h = handle(client(), s);
    expect(bytesOf(h.bytes(range(10, 5))) == file.substr(10, 5), "the range differs");
    expect("bytes=10-14" == ARRIVED[0].headers["range"], "no range header");
    auto info = h.info();
    expect(info && info->ranged && 10 == info->start && 14 == info->end &&
      static_cast<long long>(SIZE) == info->total, "info range");
  });

  run(label, "bytes() reads a range { last }", [&]() {
    auto h = handle(client(), s);
    expect(bytesOf(h.bytes(vmap({ { "range", vmap({ { "last", Value(4) } }) } }))) ==
      file.substr(SIZE - 4), "the last bytes differ");
  });

  run(label, "a range the server ignores is refused, unless taken whole", [&]() {
    auto h = handle(client(), s);
    expectCode(refused([&]() { h.bytes(range(0, 4)); }), "binary_range_ignored");
    Value whole = range(0, 4);
    map_put(whole, "acceptWhole", Value(true));
    expect(SIZE == h.bytes(whole).size(), "acceptWhole did not take the whole");
  }, "norange");

  run(label, "a 206 for another range is refused", [&]() {
    auto h = handle(client(), s);
    expectCode(refused([&]() { h.bytes(range(0, 4)); }), "binary_truncated");
  }, "badrange");

  run(label, "an invalid range is refused before any request", [&]() {
    auto h = handle(client(), s);
    expectCode(refused([&]() { h.bytes(range(-1, 4)); }), "binary_range_invalid");
    expect(ARRIVED.empty(), "a request was sent");
  });

  for (const char* fault : { "wrongtype", "gzip" }) {
    run(label, std::string("an answer the operation does not declare is refused: ") + fault, [&]() {
      auto h = handle(client(), s);
      expectCode(refused([&]() { h.bytes(); }), "binary_type_unexpected");
    }, fault);
  }

  run(label, "fewer bytes than declared is a failed transfer", [&]() {
    auto h = handle(client(), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_truncated");
  }, "", "take.bin", true);

  run(label, "past limit.buffer is refused in memory", [&]() {
    auto h = handle(client(Value::undef(), vmap({ { "limit", vmap({ { "buffer", Value(100) } }) } })), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_too_large");
  });

  run(label, "past limit.buffer with no declared length is refused as it arrives", [&]() {
    auto h = handle(client(Value::undef(), vmap({ { "limit", vmap({ { "buffer", Value(100) } }) } })), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_too_large");
  }, "chunked");

  run(label, "a digest that does not match fails closed", [&]() {
    auto h = handle(client(), s);
    if (has("digest")) {
      expectCode(refused([&]() { h.bytes(); }), "binary_digest_mismatch");
    } else {
      h.bytes();
      expect(h.info() && h.info()->digest && !h.info()->verified, "an unverified digest");
    }
  }, "corrupt");

  run(label, "a SHA-512 Content-Digest is verified", [&]() {
    auto h = handle(client(), s);
    h.bytes();
    auto info = h.info();
    expect(info && info->digest && "sha-512" == *info->digest && info->verified == has("digest"),
      "the sha-512 digest");
  }, "sha512");

  run(label, "digest.required refuses a file with no digest", [&]() {
    auto h = handle(client(vmap({ { "digest", vmap({ { "required", Value(true) } }) } })), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_digest_required");
  }, "nodigest");

  run(label, "read: false refuses before any request", [&]() {
    auto h = handle(client(vmap({ { "read", Value(false) } })), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_denied");
    if (files()) {
      std::string dir = tmpdir();
      writeFile(dir + "/kept.bin", "mine");
      auto err = refused([&]() { h.save(dir + "/kept.bin"); });
      std::filesystem::remove_all(dir);
      expectCode(err, "binary_denied");
    }
    expect(ARRIVED.empty(), "a request was sent");
  });

  run(label, "progress reports the count, and once at the end", [&]() {
    auto seen = std::make_shared<std::vector<Value>>();
    Value progress = Value(vs::Injector([seen](vs::Injection&, const Value& p, const std::string&,
                                                const Value&) -> Value {
      seen->push_back(p);
      return Value::undef();
    }));
    auto h = handle(client(), s);
    h.bytes(Value::undef(), vmap({ { "progress", progress } }));
    expect(!seen->empty(), "no progress");
    Value p = seen->back();
    expect(s.slot == as_str(getp(p, "slot")) && "read" == as_str(getp(p, "direction")) &&
      static_cast<long long>(SIZE) == getp(p, "count").as_int() &&
      static_cast<long long>(SIZE) == getp(p, "total").as_int() && 1 == getp(p, "attempt").as_int() &&
      is_false(getp(p, "restarted")), "the last progress call: " + vs::jsonify(p, 0));
  });

  run(label, "a progress function that throws changes nothing", [&]() {
    auto calls = std::make_shared<int>(0);
    Value progress = Value(vs::Injector([calls](vs::Injection&, const Value&, const std::string&,
                                                 const Value&) -> Value {
      (*calls)++;
      throw std::runtime_error("the progress function broke");
    }));
    auto h = handle(client(), s);
    expect(file == bytesOf(h.bytes(Value::undef(), vmap({ { "progress", progress } }))),
      "the bytes differ");
    expect(0 < *calls, "no progress");
    expect(1 == ARRIVED.size(), "the transfer was requested again");
  });

  if (has("stream")) {
    run(label, "stream() yields the file a chunk at a time", [&]() {
      auto h = handle(client(), s);
      auto rs = h.stream();
      std::string got;
      for (std::string chunk; !(chunk = rs->next()).empty();) got += chunk;
      expect(got == file, "the streamed bytes differ");
      auto info = rs->info();
      expect(info && SIZE == static_cast<std::size_t>(info->size), "the reader's info");
    });

    run(label, "stream() fails on its last read when bytes are missing", [&]() {
      auto h = handle(client(), s);
      auto rs = h.stream();
      expectCode(refused([&]() { while (!rs->next().empty()) {} }), "binary_truncated");
    }, "", "take.bin", true);

    run(label, "pipe() writes into a function", [&]() {
      auto sdk = client();
      SdkEntityPtr e = entityOf(sdk, s);
      auto h = binaryHandle(e, s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot));
      std::string got;
      expect(h.pipe([&](const std::string& c) { got += c; }) == e, "pipe did not resolve to the entity");
      expect(got == file, "the piped bytes differ");
      expectCode(refused([&]() { h.pipe(nullptr); }), "binary_sink_required");
    });
  } else {
    run(label, "stream() and pipe() name the stream plugin", [&]() {
      auto h = handle(client(), s);
      for (auto err : { refused([&]() { h.stream(); }),
                        refused([&]() { h.pipe([](const std::string&) {}); }) }) {
        expectCode(err, "binary_feature_inactive");
        expect(std::string::npos != err->msg.find("stream plugin"), err->msg);
      }
    });
  }

  if (files()) {
    run(label, "save() writes the file whole, owner-only, and never over one", [&]() {
      std::string dir = tmpdir();
      std::string out = dir + "/out.bin";
      auto sdk = client();
      SdkEntityPtr e = entityOf(sdk, s);
      auto h = binaryHandle(e, s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot));
      try {
        expect(h.save(out) == e, "save did not resolve to the entity");
        expect(readFile(out) == file, "the saved file differs");
#if !defined(_WIN32)
        struct stat st;
        expect(0 == stat(out.c_str(), &st) && 0600 == (st.st_mode & 0777), "the file is not 0600");
#endif
        writeFile(out, "mine");
        ARRIVED.clear();
        expectCode(refused([&]() { h.save(out); }), "binary_exists");
        expect("mine" == readFile(out), "the existing file was changed");
        expect(ARRIVED.empty(), "an existing file was not refused before any request");
        h.save(out, vmap({ { "overwrite", Value(true) } }));
        expect(readFile(out) == file, "overwrite did not replace");
        expect(1 == entries(dir).size(), "a part file was left");
      } catch (...) {
        std::filesystem::remove_all(dir);
        throw;
      }
      std::filesystem::remove_all(dir);
    });

    for (const std::string& unit : { std::string("a"), std::string("\xe2\x82\xac") }) {
      run(label, std::string("H10: a 255-byte name ") + (1 == unit.size() ? "" : "of multi-byte characters ") +
          "saves, its partial's name cut to fit", [&]() {
        std::string dir = tmpdir();
        std::string name;
        while (name.size() + unit.size() <= 255) name += unit;
        while (name.size() < 255) name += 'a';
        std::string path = dir + "/" + name;
        if (!std::ofstream(path, std::ios::binary)) {
          std::filesystem::remove_all(dir);
          std::cout << "binary: skip " << label << ": this file system holds no 255-byte name\n";
          return;
        }
        std::filesystem::remove(path);
        auto h = handle(client(), s);
        h.save(path);
        bool whole = file == readFile(path);
        std::size_t left = entries(dir).size();
        std::filesystem::remove_all(dir);
        expect(whole, "the file differs");
        expect(1 == left, "a partial was left");
      });
    }

    run(label, "save() never writes through a link", [&]() {
      std::string dir = tmpdir();
      writeFile(dir + "/aim.txt", "kept");
      std::error_code ec;
      std::filesystem::create_symlink(dir + "/aim.txt", dir + "/link.bin", ec);
      if (ec) {
        std::filesystem::remove_all(dir);
        return;
      }
      auto h = handle(client(), s);
      auto err = refused([&]() { h.save(dir + "/link.bin", vmap({ { "overwrite", Value(true) } })); });
      std::string kept = readFile(dir + "/aim.txt");
      std::filesystem::remove_all(dir);
      expectCode(err, "binary_path_refused");
      expect("kept" == kept, "the link's target changed");
      expect(ARRIVED.empty(), "a link was not refused before any request");
    });

    auto saveFails = [&](const std::string& name, Value opts, Value sdkopts, Value ctrl,
                         const std::string& code, const std::string& fault, bool shortBody) {
      run(label, name, [&]() {
        std::string dir = tmpdir();
        auto h = handle(client(opts, sdkopts), s);
        auto err = refused([&]() { h.save(dir + "/x.bin", Value::undef(), ctrl); });
        std::size_t left = entries(dir).size();
        std::filesystem::remove_all(dir);
        expectCode(err, code);
        expect(0 == left, "a partial file was left");
      }, fault, "take.bin", shortBody);
    };
    saveFails("a failed save leaves no partial file", Value::undef(), Value::undef(), Value::undef(),
      "binary_truncated", "", true);
    saveFails("an undeclared length past size.max fails, and leaves no partial file",
      vmap({ { "size", vmap({ { "max", Value(100) } }) } }), Value::undef(), Value::undef(), "binary_too_large",
      "chunked", false);
    auto flag = std::make_shared<std::atomic<bool>>(false);
    Value cancel = Value(vs::Injector([flag](vs::Injection&, const Value&, const std::string&,
                                             const Value&) -> Value {
      flag->store(true);
      return Value::undef();
    }));
    saveFails("a cancelled save leaves no partial file", Value::undef(), Value::undef(),
      vmap({ { "signal", binarySignal(flag) }, { "progress", cancel } }), "request_aborted",
      "stall", false);

    const std::vector<std::pair<std::string, std::string>> names = {
      { "../../etc/passwd", "passwd" }, { "/abs/x.wav", "x.wav" }, { "C:\\dir\\y.wav", "y.wav" },
      { "CON.wav", "_CON.wav" }, { std::string("a\x01" "b\r\n.wav"), "ab.wav" }, { "..", "" },
    };
    for (std::size_t i = 0; i < names.size(); i++) {
      run(label, "saveInto() makes the name " + std::to_string(i) + " safe", [&]() {
        std::string dir = tmpdir();
        auto h = handle(client(), s);
        try {
          const std::string& want = names[i].second;
          if (want.empty()) {
            expectCode(refused([&]() { h.saveInto(dir); }), "binary_path_refused");
            h.saveInto(dir, vmap({ { "name", Value("mine.bin") } }));
            expect(entries(dir) == std::vector<std::string>{ "mine.bin" }, "not saved as mine.bin");
          } else {
            h.saveInto(dir);
            auto got = entries(dir);
            expect(got == std::vector<std::string>{ want }, "saved as " + (got.empty() ? "" : got[0]));
            expect(readFile(dir + "/" + want) == file, "the saved file differs");
          }
        } catch (...) {
          std::filesystem::remove_all(dir);
          throw;
        }
        std::filesystem::remove_all(dir);
      }, "", names[i].first);
    }
  } else if (!has("fs")) {
    run(label, "save() and saveInto() name the fs plugin", [&]() {
      auto h = handle(client(), s);
      for (auto err : { refused([&]() { h.save("x"); }), refused([&]() { h.saveInto("."); }) }) {
        expectCode(err, "binary_feature_inactive");
        expect(std::string::npos != err->msg.find("fs plugin"), err->msg);
      }
    });
  }
}

std::string contentOf(const Slot& s) {
  return std::string("RIFF\0\xFF", 6) + s.entity + "." + s.op + (s.slot.empty() ? "" : ":" + s.slot) +
    "\r\n--";
}

void writeCases(const Slot& s) {
  std::string label = s.entity + "." + s.op + (s.slot.empty() ? "" : ":" + s.slot);
  std::string content = contentOf(s);

  run(label, "put() sends bytes and resolves to the entity", [&]() {
    auto sdk = client();
    SdkEntityPtr e = entityOf(sdk, s);
    auto h = binaryHandle(e, s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot));
    expect(h.put(binary::bytes(content)) == e, "put did not resolve to the entity");
    expect(ARRIVED[0].body == content, "the bytes did not arrive");
    expect(h.info() && h.info()->etag && "\"v2\"" == *h.info()->etag, "info etag");
  });

  run(label, "a string is content, never a path", [&]() {
    auto h = handle(client(), s);
    h.put(binary::bytes(std::string("/etc/passwd")));
    expect("/etc/passwd" == ARRIVED[0].body, "a string was not sent as its content");
  });

  run(label, "put() is conditional", [&]() {
    auto h = handle(client(), s);
    auto first = refused([&]() { h.put(binary::bytes(content), vmap({ { "ifMatch", Value("\"other\"") } })); });
    expect(first && 412 == first->status, "a failed ifMatch is not a 412");
    h.put(binary::bytes(content), vmap({ { "ifMatch", Value(ETAG) } }));
    expect(ETAG == ARRIVED[1].headers["if-match"], "ifMatch was not sent");
    auto third = refused([&]() { h.put(binary::bytes(content), vmap({ { "ifNoneMatch", Value("*") } })); });
    expect(third && 412 == third->status, "ifNoneMatch * is not a 412");
  });

  run(label, "write: false refuses before any request, by handle and by operation", [&]() {
    auto sdk = client(vmap({ { "write", Value(false) } }));
    SdkEntityPtr e = entityOf(sdk, s);
    auto h = binaryHandle(e, s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot));
    expectCode(refused([&]() { h.put(binary::bytes(content)); }), "binary_denied");
    Value data = callData(s);
    BinarySources body{ { "$body", binary::bytes(content) } };
    expectCode(refused([&]() {
      if ("update" == s.op) e->updateWith(data, body, Value::undef());
      else if ("patch" == s.op) e->patchWith(data, body, Value::undef());
      else e->createWith(data, body, Value::undef());
    }), "binary_denied");
    expect(ARRIVED.empty(), "a request was sent");
  });

  if (has("digest")) {
    run(label, "put() sends a digest of the content", [&]() {
      auto h = handle(client(), s);
      h.put(binary::bytes(content), vmap({ { "digest", Value("sha-256") } }));
      expect(digestField(0, content) == ARRIVED[0].headers["repr-digest"], "the repr-digest header differs");
    });
  }

  if (files()) {
    run(label, "put() streams a file named in code, and a failure carries neither", [&]() {
      std::string dir = tmpdir();
      writeFile(dir + "/up.bin", content);
      writeFile(dir + "/secret-name.bin", content);
      auto sdk = client();
      auto h = handle(sdk, s);
      auto seen = std::make_shared<std::vector<Value>>();
      Value progress = Value(vs::Injector([seen](vs::Injection&, const Value& p, const std::string&,
                                                  const Value&) -> Value {
        seen->push_back(p);
        return Value::undef();
      }));
      try {
        h.put(binary::path(*sdk, dir + "/up.bin"), Value::undef(), vmap({ { "progress", progress } }));
        expect(ARRIVED[0].body == content, "the file did not arrive");
        expect(std::to_string(content.size()) == ARRIVED[0].headers["content-length"], "no content-length");
        expect(!seen->empty() && static_cast<long long>(content.size()) == getp(seen->back(), "count").as_int(),
          "the last progress count");
        auto err = refused([&]() {
          h.put(binary::path(*sdk, dir + "/secret-name.bin"), vmap({ { "ifMatch", Value("\"other\"") } }));
        });
        expect(nullptr != err, "the failed upload did not fail");
        std::string text = err->to_string() + err->msg;
        expect(std::string::npos == text.find(s.entity + "." + s.op), "a failed upload carried the bytes");
        expect(std::string::npos == text.find("secret-name"), "a failed upload carried the file's name");
      } catch (...) {
        std::filesystem::remove_all(dir);
        throw;
      }
      std::filesystem::remove_all(dir);
    });
  } else if (!has("fs")) {
    run(label, "binary::path() names the fs plugin", [&]() {
      auto sdk = client();
      auto err = refused([&]() { binary::path(*sdk, "x"); });
      expectCode(err, "binary_feature_inactive");
      expect(std::string::npos != err->msg.find("fs plugin"), err->msg);
    });
  }

  if (has("stream")) {
    run(label, "put() streams a source once, and refuses it spent", [&]() {
      auto sdk = client();
      auto h = handle(sdk, s);
      auto at = std::make_shared<std::size_t>(0);
      BinarySource src = binary::stream(*sdk, [content, at]() -> std::optional<std::string> {
        if (*at >= content.size()) return std::nullopt;
        std::string chunk = content.substr(*at, 3);
        *at += chunk.size();
        return chunk;
      });
      h.put(src);
      expect(ARRIVED[0].body == content, "the stream did not arrive whole");
      expectCode(refused([&]() { h.put(src); }), "binary_source_spent");
    });
  } else {
    run(label, "binary::stream() names the stream plugin", [&]() {
      auto sdk = client();
      auto err = refused([&]() { binary::stream(*sdk, []() -> std::optional<std::string> { return std::nullopt; }); });
      expectCode(err, "binary_feature_inactive");
      expect(std::string::npos != err->msg.find("stream plugin"), err->msg);
    });
  }
}

void partCase(const Slot& s) {
  std::string content = std::string("part\0\xFF", 6) + s.entity;
  run(s.entity, "a multipart body carries its file part", [&]() {
    auto sdk = client();
    std::string dir;
    BinarySource src;
    if (files()) {
      dir = tmpdir();
      writeFile(dir + "/part.bin", content);
      src = binary::path(*sdk, dir + "/part.bin", std::nullopt, std::string("application/octet-stream"));
    } else if (has("stream")) {
      auto done = std::make_shared<bool>(false);
      src = binary::stream(*sdk, [content, done]() -> std::optional<std::string> {
        if (*done) return std::nullopt;
        *done = true;
        return content;
      }, -1, std::string("part.bin"));
    } else {
      src = binary::bytes(content, std::string("part.bin"));
    }
    Value data = callData(s);
    SdkEntityPtr e = sdk->entityByName(s.entity);
    BinarySources parts{ { s.field, src } };
    if ("update" == s.op) e->updateWith(data, parts, Value::undef());
    else if ("patch" == s.op) e->patchWith(data, parts, Value::undef());
    else e->createWith(data, parts, Value::undef());
    if (!dir.empty()) std::filesystem::remove_all(dir);
    expect(!ARRIVED.empty(), "nothing arrived");
    const std::string& body = ARRIVED[0].body;
    expect(std::string::npos != body.find("filename=\"part.bin\""), "the part's name");
    expect(std::string::npos != body.find(content), "the part's content");
  });
}


// ---- the joins, through a recording system.fetch (G1 to G3, G5) -----------------

struct Recorded {
  std::string direction;
  std::string slot;
  bool reopen = false;
  std::string reopened;
  std::string body;
  std::string length;
};

Recorded RECORDED;

Value recordingFetch() {
  return Value(vs::Injector([](vs::Injection&, const Value& args, const std::string&,
                               const Value&) -> Value {
    Value def = vs::getelem(args, Value(int64_t(1)));
    RECORDED = Recorded();
    BinaryTransferPtr t = binaryTransferOf(getp(def, "transfer"));
    if (t) {
      RECORDED.direction = t->direction;
      RECORDED.slot = t->slot;
    }
    Value length = getp(getp(def, "headers"), "content-length");
    if (length.is_string()) RECORDED.length = length.as_string();
    Value reopen = getp(def, "reopen");
    RECORDED.reopen = reopen.is_injector();
    if (RECORDED.reopen) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value again = reopen.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      for (;;) {
        Value chunk = again.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
        if (!chunk.is_string() || chunk.as_string().empty()) break;
        RECORDED.reopened += chunk.as_string();
      }
    }
    Value body = getp(def, "body");
    if (body.is_string()) RECORDED.body = body.as_string();
    else if (body.is_injector()) {
      for (;;) {
        vs::Injection inj(Value::undef(), Value::undef());
        Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
        if (!chunk.is_string() || chunk.as_string().empty()) break;
        RECORDED.body += chunk.as_string();
      }
    }
    return vmap({ { "status", Value(200) }, { "statusText", Value("OK") },
      { "headers", vmap({ { "content-type", Value("application/json") } }) },
      { "json", json_thunk(vmap({ { "id", Value("p1") } })) }, { "body", Value("{\"id\":\"p1\"}") } });
  }));
}

std::shared_ptr<ProjectNameSDK> recordingClient(const Value& binary = Value::undef(),
                                                const Value& sdkopts = Value::undef()) {
  Value opts = vmap({ { "active", Value(true) } });
  if (binary.is_map()) {
    for (const auto& kv : *binary.as_map()) map_put(opts, kv.first, kv.second);
  }
  Value all = vmap({ { "base", Value("http://127.0.0.1:1") }, { "auth", vmap({ { "active", Value(false) } }) },
    { "system", vmap({ { "fetch", recordingFetch() } }) },
    { "feature", vmap({ { "binary", opts } }) } });
  if (sdkopts.is_map()) {
    for (const auto& kv : *sdkopts.as_map()) map_put(all, kv.first, kv.second);
  }
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(std::make_shared<ProjectNameSDK>(sdktest::atPath(all)));
  return keep.back();
}

std::function<std::optional<std::string>()> once(std::string piece) {
  auto given = std::make_shared<bool>(false);
  return [given, piece]() -> std::optional<std::string> {
    if (*given) return std::nullopt;
    *given = true;
    return piece;
  };
}

void joinCases(const Slot& s) {
  std::string label = s.entity + "." + s.op + (s.slot.empty() ? "" : ":" + s.slot);
  if (has("stream")) {
    run(label, "a stream's transfer reaches the transport, without reopen", [&]() {
      auto sdk = recordingClient();
      auto done = std::make_shared<bool>(false);
      handle(sdk, s).put(binary::stream(*sdk, [done]() -> std::optional<std::string> {
        if (*done) return std::nullopt;
        *done = true;
        return std::string("streamed");
      }));
      expect("write" == RECORDED.direction && s.slot == RECORDED.slot, "the transfer");
      expect(!RECORDED.reopen, "a stream carried reopen");
      expect("streamed" == RECORDED.body, "the body");
    });

    run(label, "a stream that holds no bytes arrives with a length of zero", [&]() {
      auto sdk = recordingClient();
      handle(sdk, s).put(binary::stream(*sdk, []() -> std::optional<std::string> { return std::nullopt; }, 0));
      expect("" == RECORDED.body && "0" == RECORDED.length, "length " + RECORDED.length);
    });

    run(label, "a source that breaks mid-send fails with its own error", [&]() {
      auto sdk = recordingClient(vmap({ { "idle", Value(5000) }, { "connect", Value(5000) } }));
      auto sent = std::make_shared<int>(0);
      auto err = refused([&]() {
        handle(sdk, s).put(binary::stream(*sdk, [sent]() -> std::optional<std::string> {
          if (0 < (*sent)++) throw std::runtime_error("the source broke mid-send");
          return std::string(65536, 'x');
        }));
      });
      // H8: wrapped as the SDK's own, its text not repeated.
      expect(err && "binary_source_refused" == err->code &&
        std::string::npos != err->msg.find("The stream source failed while it was sent") &&
        std::string::npos == err->msg.find("the source broke mid-send"),
        err ? err->code + ": " + err->msg : std::string("it did not fail"));
    });

    run(label, "a binary::stream source moves past limit.buffer", [&]() {
      auto sdk = recordingClient(Value::undef(), vmap({ { "limit", vmap({ { "buffer", Value(1024) } }) } }));
      auto n = std::make_shared<int>(0);
      handle(sdk, s).put(binary::stream(*sdk, [n]() -> std::optional<std::string> {
        if (64 <= *n) return std::nullopt;
        (*n)++;
        return std::string(512, 'y');
      }));
      expect(32768 == RECORDED.body.size(), "arrived " + std::to_string(RECORDED.body.size()));
    });
  }
  if (files()) {
    run(label, "a file that holds no bytes arrives with a length of zero", [&]() {
      auto sdk = recordingClient();
      std::string dir = tmpdir();
      writeFile(dir + "/f.bin", "");
      handle(sdk, s).put(binary::path(*sdk, dir + "/f.bin"));
      std::filesystem::remove_all(dir);
      expect("" == RECORDED.body && "0" == RECORDED.length, "length " + RECORDED.length);
    });

    run(label, "a file's transfer carries reopen, which reads the file", [&]() {
      auto sdk = recordingClient();
      std::string dir = tmpdir();
      writeFile(dir + "/f.bin", "from-the-file");
      handle(sdk, s).put(binary::path(*sdk, dir + "/f.bin"));
      std::filesystem::remove_all(dir);
      expect("write" == RECORDED.direction, "the transfer");
      expect(RECORDED.reopen && "from-the-file" == RECORDED.reopened, "reopen: " + RECORDED.reopened);
    });
  }
}

// ---- the store meets the feature, offline -------------------------------------

constexpr std::size_t STORE = 1000;
int STORE_RAN = 0;
int STORE_FAILED = 0;

std::string seedOf(const Slot& s) {
  std::string out(STORE, '\0');
  for (std::size_t i = 0; i < STORE; i++) out[i] = static_cast<char>((i * 13 + s.slot.size()) & 255);
  return out;
}

std::string keyOf(const Slot& s) { return s.slot.empty() ? "$body" : s.slot; }

std::shared_ptr<ProjectNameSDK> offline(const Slot& s, Value seed = Value::undef()) {
  if (seed.is_undef()) seed = vmap({ { "data", Value(seedOf(s)) }, { "type", Value(s.media) } });
  Value testopts = vmap({ { "entity", vmap({ { s.entity, vmap({ { "p1", params(s.point) } }) } }) },
    { "binary", vmap({ { s.entity, vmap({ { "p1", vmap({ { keyOf(s), seed } }) } }) } }) } });
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(ProjectNameSDK::testSDK(testopts,
    sdktest::atPath(vmap({ { "feature", vmap({ { "binary", vmap({ { "active", Value(true) } }) } }) } }))));
  return keep.back();
}

std::shared_ptr<TestFeature> testFeature(const std::shared_ptr<ProjectNameSDK>& sdk) {
  for (const auto& f : sdk->features) {
    if (auto t = std::dynamic_pointer_cast<TestFeature>(f)) return t;
  }
  return nullptr;
}

void store(const std::string& label, const std::string& name, const std::function<void()>& fn) {
  STORE_RAN++;
  try {
    fn();
  } catch (const Fail& f) {
    STORE_FAILED++;
    std::cerr << "binary: store FAIL " << label << ": " << name << ": " << f.why << "\n";
  } catch (const SdkErrorPtr& err) {
    STORE_FAILED++;
    std::cerr << "binary: store FAIL " << label << ": " << name << ": " << err->code << ": " << err->msg << "\n";
  }
}

const Slot* writeOf(const Slot& r) {
  for (const auto& w : WRITES) {
    if (w.entity == r.entity && w.slot == r.slot) return &w;
  }
  return nullptr;
}

// One read slot's request straight at the mock transport.
struct Mocked {
  int status;
  Value headers;
  std::string body;
  Value explained;
};

Mocked mock(const std::shared_ptr<ProjectNameSDK>& sdk, const Slot& s, const std::string& opname,
            const Value& headers, const Value& body = Value::undef(), const Value& explain = vmap()) {
  CtxSpec cs;
  cs.setOpname(opname);
  bool write = "load" != opname;
  if (write) cs.reqdata = params(s.point);
  else cs.reqmatch = params(s.point);
  cs.ctrl = std::make_shared<Control>();
  cs.ctrl->explain = explain;
  CtxPtr ctx = sdk->getUtility()->makeContext(cs, sdk->getRootCtx());
  ctx->op = std::make_shared<Operation>(vmap({ { "entity", Value(s.entity) }, { "name", Value(opname) },
    { "input", Value(write ? "data" : "match") } }));
  ctx->point = s.point;
  Value def = vmap({ { "method", Value(write ? "PUT" : "GET") }, { "headers", headers } });
  if (!body.is_undef()) map_put(def, "body", body);
  Value res = sdk->getUtility()->fetcher(ctx, "http://mock/", def);
  Value b = getp(res, "body");
  return { static_cast<int>(getp(res, "status").as_int()), getp(res, "headers"),
    b.is_string() ? b.as_string() : "", getp(ctx->ctrl->explain, "test") };
}

std::string hdr(const Mocked& m, const std::string& name) { return util::headerValue(m.headers, name); }

// The mock's own table: one read slot seeded "0123456789", text/plain.
void mockTable(const Slot& s) {
  auto sdk = offline(s, vmap({ { "data", Value("0123456789") }, { "type", Value("text/plain") } }));
  auto get = [&](Value h) { return mock(sdk, s, "load", h); };
  Mocked whole = get(vmap());
  std::string etag = hdr(whole, "etag");
  expect(200 == whole.status && "0123456789" == whole.body && "10" == hdr(whole, "content-length") &&
    "bytes" == hdr(whole, "accept-ranges") && 34 == etag.size() &&
    digestField(0, "0123456789") == hdr(whole, "repr-digest") && "text/plain" == hdr(whole, "content-type"),
    "GET");
  struct Row { std::string range; int status; std::string body; std::string cr; };
  for (const Row& r : std::vector<Row>{ { "bytes=2-4", 206, "234", "bytes 2-4/10" },
      { "bytes=7-", 206, "789", "bytes 7-9/10" }, { "bytes=-3", 206, "789", "bytes 7-9/10" },
      { "bytes=8-20", 206, "89", "bytes 8-9/10" }, { "bytes=-20", 206, "0123456789", "bytes 0-9/10" },
      { "bytes=10-", 416, "", "bytes */10" }, { "bytes=-0", 416, "", "bytes */10" },
      { "bytes=4-2", 200, "0123456789", "" }, { "bytes=0-1,4-5", 200, "0123456789", "" } }) {
    Mocked m = get(vmap({ { "range", Value(r.range) } }));
    expect(r.status == m.status && r.body == m.body && r.cr == hdr(m, "content-range"), "range " + r.range);
  }
  expect(304 == get(vmap({ { "if-none-match", Value(etag) } })).status, "if-none-match etag");
  expect(304 == get(vmap({ { "if-none-match", Value("\"other\", W/" + etag) } })).status, "weak list");
  expect(200 == get(vmap({ { "if-none-match", Value("\"other\"") } })).status, "if-none-match other");
  expect(412 == get(vmap({ { "if-match", Value("\"other\"") } })).status, "if-match other");
  expect(200 == get(vmap({ { "if-match", Value(etag) } })).status, "if-match etag");
  expect(412 == get(vmap({ { "if-match", Value("W/" + etag) } })).status, "if-match weak");
  expect(200 == get(vmap({ { "range", Value("bytes=0-0") }, { "if-range", Value("\"other\"") } })).status,
    "if-range other");
  expect(206 == get(vmap({ { "range", Value("bytes=0-0") }, { "if-range", Value(etag) } })).status,
    "if-range etag");
  Mocked desc = get(vmap());
  Value slot = getp(desc.explained, "slot");
  expect(slot.is_map() && 3 == slot.as_map()->size() && 10 == getp(slot, "size").as_int(),
    "test.slot describes the slot");
  expect(std::string::npos == vs::jsonify(desc.explained, 0).find("0123456789"), "the explain holds the bytes");

  // A route with no parameter keeps the explain record it finds, whose map the
  // caller may be reading.
  Slot routed = s;
  routed.point = Value(std::make_shared<vs::Map>(*s.point.as_map()));
  map_put(routed.point, "parts", vlist({ Value("one") }));
  Value earlier = vmap({ { "query", Value("q") } });
  Mocked next = mock(sdk, routed, "load", vmap(), Value::undef(), vmap({ { "test", earlier } }));
  expect(200 == next.status && 1 == earlier.as_map()->size() && 2 == next.explained.as_map()->size(),
    "the earlier explain record");
  Value slots = testFeature(sdk)->slots();
  expect(std::string::npos == vs::jsonify(slots, 0).find("0123456789") &&
    3 == getp(getp(getp(slots, s.entity), "p1"), keyOf(s)).as_map()->size(), "slots()");

  const Slot* w = writeOf(s);
  if (nullptr == w) return;
  auto put = [&](Value h, Value body) { return mock(sdk, *w, w->op, h, body); };
  expect(412 == put(vmap({ { "if-match", Value("\"other\"") } }), Value("x")).status, "PUT if-match");
  expect(412 == put(vmap({ { "if-none-match", Value("*") } }), Value("x")).status, "PUT if-none-match");
  expect(400 == put(vmap({ { "repr-digest", Value("sha-256=:AAAA:") } }), Value("x")).status, "PUT digest");
  Mocked okput = put(vmap({ { "content-type", Value("image/png") }, { "if-match", Value(etag) } }),
    Value(std::string("\x00\xff\x01", 3)));
  expect(200 == okput.status && !hdr(okput, "etag").empty(), "PUT bytes");
  Mocked back = get(vmap());
  expect(std::string("\x00\xff\x01", 3) == back.body && "image/png" == hdr(back, "content-type") &&
    hdr(back, "etag") != etag, "GET after PUT");
  auto at = std::make_shared<int>(0);
  Value abc = Value(vs::Injector([at](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    const char* parts[] = { "a", "bc" };
    return *at < 2 ? Value(std::string(parts[(*at)++])) : Value::undef();
  }));
  expect(200 == put(vmap({ { "repr-digest", Value(digestField(0, "abc")) } }), abc).status, "PUT stream");
  expect("abc" == get(vmap()).body, "GET the stream");
  auto bare = ProjectNameSDK::testSDK(vmap({ { "entity", vmap({ { s.entity, vmap({ { "p1", params(s.point) } }) } }) } }),
    Value::undef());
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(bare);
  expect(404 == mock(bare, s, "load", vmap()).status, "a never-written slot");
  expect(404 == mock(bare, s, "load", vmap({ { "if-match", Value("*") } })).status, "never written, if-match *");
}

// A file's slot as test mode describes it: that of the record the call answered
// or, where the answer is text and names none, the first of its size.
Value filledSlot(const std::shared_ptr<ProjectNameSDK>& sdk, const Slot& p, const SdkEntityPtr& made,
    int64_t size) {
  Value held = getp(testFeature(sdk)->slots(), p.entity);
  if ("raw" != as_str(getp(getp(p.point, "response"), "kind"))) {
    return getp(getp(held, as_str(getp(made->data(), "id"))), p.field);
  }
  if (held.is_map()) {
    for (const auto& kv : *held.as_map()) {
      Value slot = getp(kv.second, p.field);
      if (slot.is_map() && size == getp(slot, "size").as_int()) return slot;
    }
  }
  return Value::undef();
}

void partsCase(const Slot& p) {
  if ("create" != p.op) return;
  store(p.entity, "a multipart create fills the field's slot", [&]() {
    auto sdk = ProjectNameSDK::testSDK(vmap({ { "entity", vmap() } }), Value::undef());
    static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
    keep.push_back(sdk);
    std::string content("\0PART", 5);
    SdkEntityPtr e = sdk->entityByName(p.entity);
    Value data = callData(p);
    map_put(data, "title", Value("t"));
    e->createWith(data, BinarySources{ { p.field, binary::bytes(content, std::nullopt,
      std::string("image/png")) } }, Value::undef());
    Value slot = filledSlot(sdk, p, e, 5);
    expect(slot.is_map() && 5 == getp(slot, "size").as_int() && "image/png" == as_str(getp(slot, "type")),
      "the field's slot: " + vs::jsonify(testFeature(sdk)->slots(), 0));
    expect(std::string::npos == vs::jsonify(e->data(), 0).find("PART"), "the record holds the part");
  });
}

// What a call answers on a thread of its own, within 20 seconds. A source's
// request goes there as a pipe's writer makes it.
template <class T>
T apart(std::function<T()> call) {
  std::packaged_task<T()> made(std::move(call));
  std::future<T> got = made.get_future();
  std::thread(std::move(made)).detach();
  if (std::future_status::ready != got.wait_for(std::chrono::seconds(20))) {
    throw Fail{ "the call did not return" };
  }
  return got.get();
}

void partSourceCase(const Slot& p) {
  if (!has("stream")) return;
  store(p.entity + "." + p.op, "a file part whose source writes with the same client is stored whole", [&]() {
    auto sdk = ProjectNameSDK::testSDK(
      vmap({ { "entity", vmap({ { p.entity, vmap({ { "p1", params(p.point) } }) } }) } }),
      sdktest::atPath(vmap({ { "feature", vmap({ { "binary", vmap({ { "active", Value(true) } }) } }) } })));
    static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
    keep.push_back(sdk);
    auto write = [sdk, p](std::function<std::optional<std::string>()> read) {
      SdkEntityPtr e = sdk->entityByName(p.entity);
      BinarySources parts{ { p.field, binary::stream(*sdk, std::move(read), -1, std::string("part.bin")) } };
      if ("update" == p.op) return e->updateWith(callData(p), parts, Value::undef());
      if ("patch" == p.op) return e->patchWith(callData(p), parts, Value::undef());
      return e->createWith(callData(p), parts, Value::undef());
    };
    auto n = std::make_shared<int>(0);
    SdkEntityPtr made = apart<SdkEntityPtr>([write, n]() {
      return write([write, n]() -> std::optional<std::string> {
        if (0 == (*n)++) return "whole ";
        if (2 < *n) return std::nullopt;
        auto done = std::make_shared<bool>(false);
        apart<SdkEntityPtr>([write, done]() {
          return write([done]() -> std::optional<std::string> {
            if (*done) return std::nullopt;
            *done = true;
            return "other";
          });
        });
        return "part";
      });
    });
    Value slot = filledSlot(sdk, p, made, 10);
    expect(slot.is_map() && 10 == getp(slot, "size").as_int(),
      "the field's slot: " + vs::jsonify(testFeature(sdk)->slots(), 0));
  });
}

void storeCases(const Slot& s) {
  std::string label = s.entity + "." + s.op + (s.slot.empty() ? "" : ":" + s.slot);
  std::string seed = seedOf(s);
  store(label, "the mock answers a slot by its table", [&]() { mockTable(s); });
  store(label, "bytes() reads the seed, tagged", [&]() {
    auto h = handle(offline(s), s);
    expect(seed == bytesOf(h.bytes()), "the bytes differ from the seed");
    auto info = h.info();
    expect(info && STORE == static_cast<std::size_t>(info->size) && 34 == info->etag.value_or("").size(), "info");
    expect(info->verified == has("digest"), "info digest verified");
  });
  store(label, "a seed with no type is answered as the operation declares", [&]() {
    auto h = handle(offline(s, vmap({ { "data", Value(seed) } })), s);
    expect(seed == bytesOf(h.bytes()), "the bytes differ from the seed");
    auto info = h.info();
    expect(info && s.media == info->type.value_or(""), "answered as " + (info ? info->type.value_or("none") : std::string("nothing")));
  });
  store(label, "a range of the seed", [&]() {
    auto h = handle(offline(s), s);
    expect(seed.substr(10, 5) == bytesOf(h.bytes(vmap({ { "range", vmap({ { "start", Value(10) },
      { "length", Value(5) } }) } }))), "start, length");
    auto info = h.info();
    expect(info && info->ranged && 10 == info->start && 14 == info->end && STORE == static_cast<std::size_t>(info->total),
      "info range");
    expect(seed.substr(STORE - 4) == bytesOf(h.bytes(vmap({ { "range", vmap({ { "last", Value(4) } }) } }))),
      "last");
  });
  store(label, "a read is conditional", [&]() {
    auto h = handle(offline(s), s);
    h.bytes();
    std::string etag = h.info()->etag.value_or("");
    expect(seed == bytesOf(h.bytes(vmap({ { "ifMatch", Value(etag) } }))), "ifMatch etag");
    auto err = refused([&]() { h.bytes(vmap({ { "ifMatch", Value("\"other\"") } })); });
    expect(err && 412 == err->status, err ? err->code + ": " + err->msg : std::string("it did not fail"));
  });
  store(label, "a seeded digest that does not match", [&]() {
    auto h = handle(offline(s, vmap({ { "data", Value(seed) }, { "type", Value(s.media) },
      { "digest", Value(digestField(0, "not the content")) } })), s);
    if (has("digest")) {
      expectCode(refused([&]() { h.bytes(); }), "binary_digest_mismatch");
    } else {
      expect(seed == bytesOf(h.bytes()) && !h.info()->verified, "unverified");
    }
  });
  if (has("stream")) {
    store(label, "stream() and pipe() yield the seed", [&]() {
      auto h = handle(offline(s), s);
      auto rs = h.stream();
      std::string got;
      for (std::string chunk; !(chunk = rs->next()).empty();) got += chunk;
      expect(seed == got, "stream()");
      std::string piped;
      handle(offline(s), s).pipe([&piped](const std::string& c) { piped += c; });
      expect(seed == piped, "pipe()");
    });
  }
  if (files()) {
    store(label, "save() writes the seed", [&]() {
      std::string dir = tmpdir();
      SdkEntityPtr e = entityOf(offline(s), s);
      SdkEntityPtr got = binaryHandle(e, s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot))
        .save(dir + "/seed.bin");
      std::string written = readFile(dir + "/seed.bin");
      std::filesystem::remove_all(dir);
      expect(got == e && seed == written, "the file");
    });
  }
  const Slot* w = writeOf(s);
  if (nullptr == w) return;
  // The slot's handle, on an entity whose match serves its write too.
  auto storing = [&](const std::shared_ptr<ProjectNameSDK>& sdk) {
    SdkEntityPtr e = entityOf(sdk, s);
    Value match = held(s);
    const Value write = held(*w);
    for (const auto& kv : *write.as_map()) map_put(match, kv.first, kv.second);
    e->match(match);
    return binaryHandle(e, s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot));
  };
  store(label, "put() is conditional, and reads back", [&]() {
    auto h = storing(offline(s));
    h.bytes();
    std::string etag = h.info()->etag.value_or("");
    auto e1 = refused([&]() { h.put(binary::bytes(std::string("new"))  , vmap({ { "ifMatch", Value("\"other\"") } })); });
    expect(e1 && 412 == e1->status, "ifMatch other");
    auto e2 = refused([&]() { h.put(binary::bytes(std::string("new")), vmap({ { "ifNoneMatch", Value("*") } })); });
    expect(e2 && 412 == e2->status, "ifNoneMatch *");
    h.put(binary::bytes(std::string("new content"), std::nullopt, s.media), vmap({ { "ifMatch", Value(etag) } }));
    expect("new content" == bytesOf(h.bytes()) && h.info()->etag != etag, "read back");
  });
  if (has("digest")) {
    store(label, "put() with a digest is accepted, and reads back", [&]() {
      auto h = storing(offline(s));
      h.put(binary::bytes(std::string("digested"), std::nullopt, s.media), vmap({ { "digest", Value("sha-256") } }));
      expect("digested" == bytesOf(h.bytes()), "read back");
    });
  }
  if (has("stream")) {
    store(label, "put() of a stream reads back whole", [&]() {
      auto sdk = offline(s);
      auto h = storing(sdk);
      auto n = std::make_shared<int>(0);
      h.put(binary::stream(*sdk, [n]() -> std::optional<std::string> {
        if (2 <= *n) return std::nullopt;
        return std::string(0 == (*n)++ ? "two " : "chunks");
      }, -1, std::nullopt, s.media));
      expect("two chunks" == bytesOf(h.bytes()), "read back");
    });
    store(label, "put() of a source that reads from the same client reads back whole", [&]() {
      auto sdk = offline(s);
      auto h = storing(sdk);
      auto other = storing(sdk);
      auto n = std::make_shared<int>(0);
      auto copied = binary::stream(*sdk, [other, n]() -> std::optional<std::string> {
        if (0 == (*n)++) return apart<std::string>([other]() mutable { return bytesOf(other.bytes()); });
        return 2 == *n ? std::optional<std::string>(" more") : std::nullopt;
      }, -1, std::nullopt, s.media);
      apart<bool>([h, copied]() mutable { h.put(copied); return true; });
      expect(seed + " more" == bytesOf(h.bytes()), "read back");
    });
  }
}

// ---- the hardening and transport blocks (H1 to H42, A6, A11, B10) ---------------
//
// Every case answers through a scripted system.fetch, so each answer is exactly
// the one the rule is about. This SDK ships no transport: the transport block's
// cases run around the scripted fetch too, and where the reference cuts a
// socket, the scripted body ends early or fails mid-body instead.

int HARD_RAN = 0;
int HARD_FAILED = 0;
int WIRE_RAN = 0;
int WIRE_FAILED = 0;

void runBlock(int& ran, int& failed, const std::string& block, const std::string& name,
              const std::function<void()>& fn) {
  ran++;
  try {
    fn();
    return;
  } catch (const Fail& f) {
    std::cerr << "binary: " << block << " FAIL " << name << ": " << f.why << "\n";
  } catch (const SdkErrorPtr& err) {
    std::cerr << "binary: " << block << " FAIL " << name << ": " << err->code << ": " << err->msg << "\n";
  } catch (const std::exception& e) {
    std::cerr << "binary: " << block << " FAIL " << name << ": " << e.what() << "\n";
  }
  failed++;
}

void hard(const std::string& name, const std::function<void()>& fn) {
  runBlock(HARD_RAN, HARD_FAILED, "hardening", name, fn);
}

void wire(const std::string& name, const std::function<void()>& fn) {
  runBlock(WIRE_RAN, WIRE_FAILED, "transport", name, fn);
}

// A scripted body: chunks of `step` bytes, a failure once `failAt` bytes are
// out, and a record of how far it was pulled and whether it was let go.
struct ScriptBody {
  std::string data;
  std::size_t at = 0;
  std::size_t step = 8192;
  std::size_t failAt = std::string::npos;
  int pulls = 0;
  bool cancelled = false;
  int cancels = 0;
  std::function<void()> onPull;
};

std::shared_ptr<ScriptBody> LAST_BODY;
std::size_t BODY_FAIL_AT = std::string::npos;
std::size_t BODY_STEP = 8192;
std::function<void()> BODY_PULL;

Value answerOf(int status, const Value& headers, const std::string& data) {
  auto b = std::make_shared<ScriptBody>();
  b->data = data;
  b->step = BODY_STEP;
  b->failAt = BODY_FAIL_AT;
  b->onPull = BODY_PULL;
  LAST_BODY = b;
  Value stream = Value(vs::Injector([b](vs::Injection&, const Value& arg, const std::string&,
                                        const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) {
      b->cancelled = true;
      b->cancels++;
      return Value::undef();
    }
    b->pulls++;
    if (b->onPull) b->onPull();
    if (b->failAt <= b->at) return vmap({ { "error", Value("ECONNRESET socket hang up") } });
    if (b->data.size() <= b->at) return Value::undef();
    std::size_t n = std::min(b->step, b->data.size() - b->at);
    if (std::string::npos != b->failAt && b->failAt < b->at + n) n = b->failAt - b->at;
    std::string chunk = b->data.substr(b->at, n);
    b->at += n;
    return Value(chunk);
  }));
  return vmap({ { "status", Value(status) }, { "statusText", Value(std::to_string(status)) },
    { "headers", headers }, { "json", json_thunk(Value::undef()) }, { "stream", stream } });
}

using Script = std::function<Value(int call, const std::string& url, const Value& def)>;

int CALLS = 0;
std::vector<std::string> CALL_URL;
std::vector<Value> CALL_DEF;
std::vector<std::string> CALL_BODY;
Script SCRIPT;

// Whatever a request's body holds, as a transport would send it.
std::string drained(const Value& body) {
  if (body.is_string()) return body.as_string();
  std::string out;
  for (int i = 0; body.is_injector() && i < 100000; i++) {
    vs::Injection inj(Value::undef(), Value::undef());
    Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
    if (!chunk.is_string() || chunk.as_string().empty()) break;
    out += chunk.as_string();
  }
  return out;
}

Value scriptFetch() {
  return Value(vs::Injector([](vs::Injection&, const Value& args, const std::string&,
                               const Value&) -> Value {
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    Value def = vs::getelem(args, Value(int64_t(1)));
    int call = CALLS++;
    CALL_URL.push_back(url);
    CALL_DEF.push_back(def);
    return SCRIPT(call, url, def);
  }));
}

std::shared_ptr<ProjectNameSDK> scripted(Script fn, const Value& binary = Value::undef(),
                                         const Value& sdkopts = Value::undef()) {
  SCRIPT = std::move(fn);
  CALLS = 0;
  CALL_URL.clear();
  CALL_DEF.clear();
  CALL_BODY.clear();
  LAST_BODY = nullptr;
  Value opts = vmap({ { "active", Value(true) } });
  if (binary.is_map()) {
    for (const auto& kv : *binary.as_map()) map_put(opts, kv.first, kv.second);
  }
  Value all = vmap({ { "base", Value("http://api.test") }, { "auth", vmap({ { "active", Value(false) } }) },
    { "system", vmap({ { "fetch", scriptFetch() } }) },
    { "feature", vmap({ { "binary", opts } }) } });
  if (sdkopts.is_map()) {
    for (const auto& kv : *sdkopts.as_map()) map_put(all, kv.first, kv.second);
  }
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(std::make_shared<ProjectNameSDK>(sdktest::atPath(all)));
  return keep.back();
}

const Slot* READ0 = nullptr;
const Slot* WRITE0 = nullptr;
const Slot* PART0 = nullptr;
std::string CONTENT;

Value fileHeaders(long long length) {
  Value h = vmap({ { "content-type", Value(READ0->media) } });
  if (0 <= length) map_put(h, "content-length", Value(std::to_string(length)));
  return h;
}

Value plainFile(int, const std::string&, const Value&) {
  return answerOf(200, fileHeaders(static_cast<long long>(CONTENT.size())), CONTENT);
}

Value shortFile(int, const std::string&, const Value&) {
  return answerOf(200, fileHeaders(static_cast<long long>(CONTENT.size())), CONTENT.substr(0, 100));
}

BinaryHandle readHandle(const std::shared_ptr<ProjectNameSDK>& sdk) {
  return handle(sdk, *READ0);
}

std::string said(const SdkErrorPtr& err) {
  return err ? err->code + ": " + err->msg : std::string("it did not fail");
}

void failsWith(const std::shared_ptr<ProjectNameSDK>& sdk, const Value& opts, const std::string& code,
               const std::string& says) {
  auto h = readHandle(sdk);
  SdkErrorPtr err = refused([&]() { h.bytes(opts); });
  expectCode(err, code);
  expect(says.empty() || std::string::npos != err->msg.find(says), "the message: " + err->msg);
}

bool contains(const std::string& text, const std::string& part) {
  return std::string::npos != text.find(part);
}

// ---- H1 --------------------------------------------------------------------------

int STATUS = 200;

Value statusOnly(int call, const std::string&, const Value&) {
  Value h = fileHeaders(-1);
  if (302 == STATUS) map_put(h, "location", Value("/loop" + std::to_string(call)));
  return answerOf(STATUS, h, "");
}

void h1Statuses() {
  for (int status : { 204, 300, 302 }) {
    STATUS = status;
    auto sdk = scripted(statusOnly);
    SdkErrorPtr err = refused([&]() { readHandle(sdk).bytes(); });
    expectCode(err, "request_status");
    expect(status == err->status, "the status on the error: " + std::to_string(err->status));
    expect(302 != status || 6 == CALLS, "a redirect is followed to its limit, then refused: " +
      std::to_string(CALLS) + " request(s)");
  }
}

void h1Save304() {
  STATUS = 304;
  auto sdk = scripted(statusOnly);
  std::string dir = tmpdir();
  std::string file = dir + "/kept.bin";
  writeFile(file, "mine");
  SdkErrorPtr err = refused([&]() {
    readHandle(sdk).save(file, vmap({ { "overwrite", Value(true) }, { "ifNoneMatch", Value(ETAG) } }));
  });
  bool kept = "mine" == readFile(file) && 1 == entries(dir).size();
  std::filesystem::remove_all(dir);
  expectCode(err, "request_status");
  expect(304 == err->status, "the status on the error");
  expect(kept, "the file was changed, or a partial was left");
}

// ---- H2, H28 -----------------------------------------------------------------------

std::string RANGE_ANSWER;

Value rangedFile(int, const std::string&, const Value&) {
  Value h = fileHeaders(-1);
  map_put(h, "content-range", Value(RANGE_ANSWER));
  long first = 0, lastbyte = 9;
  std::sscanf(RANGE_ANSWER.c_str(), "bytes %ld-%ld", &first, &lastbyte);
  std::size_t n = 0 <= first && first <= lastbyte && lastbyte - first < 200
    ? static_cast<std::size_t>(lastbyte - first + 1) : 10;
  return answerOf(206, h, CONTENT.substr(0, n));
}

void rangeCase(const Value& range, const std::string& header, bool taken) {
  RANGE_ANSWER = header;
  auto sdk = scripted(rangedFile);
  SdkErrorPtr err = refused([&]() {
    readHandle(sdk).bytes(range.is_map() ? vmap({ { "range", range } }) : Value::undef());
  });
  expect(taken ? !err : (err && "binary_truncated" == err->code),
    header + " was " + (taken ? "refused: " + said(err) : "taken"));
}

Value span(long long start, long long length) {
  return vmap({ { "start", Value(start) }, { "length", Value(length) } });
}

Value lastOf(long long n) {
  return vmap({ { "last", Value(n) } });
}

void h2ContentRange() {
  for (const char* header : { "bytes 5-2/*", "bytes 0-9/5", "bytes 0-9/9", "bytes +0-9/10",
       "bytes 0x0-9/10", "bytes 0-9/99999999999999999999", "bytes 0-9", "Bytes 0-9/10",
       "bytes  0-9/10" }) {
    rangeCase(span(0, 10), header, false);
  }
  rangeCase(span(0, 10), "bytes 0-9/*", true);
  rangeCase(span(5, 10), "bytes 5-7/8", true);
  rangeCase(span(5, 10), "bytes 5-7/*", false);
  rangeCase(lastOf(4), "bytes 6-9/10", true);
  rangeCase(lastOf(10), "bytes 0-9/*", false);
  rangeCase(lastOf(3), "bytes 6-9/10", false);
  rangeCase(Value::undef(), "bytes 0-9/10", false);
}

void h28Suffix() {
  rangeCase(lastOf(100), "bytes 900-999/1000", true);
  rangeCase(lastOf(100), "bytes 998-999/1000", false);
  rangeCase(lastOf(100), "bytes 0-69/70", true);
}

// ---- H3, H4, H5, H6 ------------------------------------------------------------------

std::string LENGTH_HEADER;

Value statedLength(int, const std::string&, const Value&) {
  Value h = fileHeaders(-1);
  map_put(h, "content-length", Value(LENGTH_HEADER));
  return answerOf(200, h, CONTENT);
}

void h3Length() {
  LENGTH_HEADER = "0x100";
  auto sdk = scripted(statedLength);
  expect(CONTENT == bytesOf(readHandle(sdk).bytes()), "a length not all digits was read as one");
  LENGTH_HEADER = "99999999999999999999";
  failsWith(scripted(statedLength), Value::undef(), "binary_too_large", "does not fit a safe integer");
}

void h4Short() {
  failsWith(scripted(shortFile), Value::undef(), "binary_truncated", "100 of the 256 bytes");
  BODY_FAIL_AT = 40;
  auto sdk = scripted(plainFile);
  SdkErrorPtr err = refused([&]() { readHandle(sdk).bytes(); });
  BODY_FAIL_AT = std::string::npos;
  expectCode(err, "binary_truncated");
  expect(contains(err->msg, "The transfer stopped after 40 of 256 bytes."), err->msg);
  expect(!contains(err->msg, "ECONNRESET"), "the platform's text is in the message");
  expect(nullptr != err->cause, "the platform's failure is not kept as the cause");
}

Value undeclaredFile(int, const std::string&, const Value&) {
  return answerOf(200, fileHeaders(-1), CONTENT);
}

// size.max bounds a body of undeclared length that goes to a sink.
void h5Numeric() {
  for (double v : { -1.0, 1.5, std::nan(""), HUGE_VAL }) {
    std::string dir = files() ? tmpdir() : std::string();
    SdkErrorPtr err = refused([&]() {
      auto sdk = scripted(undeclaredFile, vmap({ { "size", vmap({ { "max", Value(v) } }) } }));
      if (files()) readHandle(sdk).save(dir + "/out.bin");
      else if (has("stream")) readHandle(sdk).pipe([](const std::string&) {});
      else readHandle(sdk).bytes();
    });
    if (!dir.empty()) std::filesystem::remove_all(dir);
    // The options' own check refuses a value that is not finite: a refusal,
    // never "no limit".
    bool nan = !std::isfinite(v) && err && "options_invalid" == err->code;
    expect(!err || nan, "a size.max out of range was taken: " + said(err));
  }
  auto sdk = scripted(plainFile);
  failsWith(sdk, vmap({ { "range", span(9007199254740991LL, 2) } }), "binary_range_invalid", "");
  expect(0 == CALLS, "an invalid range was sent");
}

std::string DIGEST_HEADER;

Value digestedFile(int, const std::string&, const Value&) {
  Value h = fileHeaders(static_cast<long long>(CONTENT.size()));
  map_put(h, "repr-digest", Value(DIGEST_HEADER));
  return answerOf(200, h, CONTENT);
}

void h6Digest() {
  DIGEST_HEADER = "sha-256=:not base64!:";
  failsWith(scripted(digestedFile), Value::undef(), "binary_digest_mismatch",
    "The server's sha-256 digest is not a base64 value.");
  DIGEST_HEADER = "sha-256=:AAAA:, " + digestField(0, CONTENT);
  auto sdk = scripted(digestedFile);
  auto h = readHandle(sdk);
  h.bytes();
  expect(h.info() && h.info()->verified == has("digest"), "the last of two digests is not the one that counts");
}

// ---- H7, H13, H16, H42, H19 -------------------------------------------------------------

Value errorAnswer(int, const std::string&, const Value&) {
  return answerOf(500, vmap({ { "content-type", Value("text/plain") } }), std::string(262144, 'e'));
}

void h7ErrorBody() {
  auto sdk = scripted(errorAnswer);
  expectCode(refused([&]() { readHandle(sdk).bytes(); }), "request_status");
  expect(LAST_BODY && LAST_BODY->cancelled, "the rest of the error body was not let go");
  expect(LAST_BODY->at <= 65536 + BODY_STEP, "the error body was read past its bound");
}

const std::string CANARY = "H13-CANARY-zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz";

Value canaryFile(int, const std::string&, const Value&) {
  return answerOf(200, fileHeaders(static_cast<long long>(CANARY.size())), CANARY);
}

void h13Explain() {
  for (bool raw : { false, true }) {
    auto sdk = scripted(canaryFile, Value::undef(),
      raw ? vmap({ { "clean", vmap({ { "active", Value(false) } }) } }) : Value::undef());
    Value explain = vmap();
    auto got = readHandle(sdk).bytes(Value::undef(), vmap({ { "explain", explain } }));
    Value def = getp(explain, "fetchdef");
    std::string shown = vs::jsonify(explain, 0);
    expect(CANARY.size() == got.size(), "the bytes");
    expect(def.is_map() && !explain.as_map()->empty(), "nothing was explained");
    expect((raw || !contains(shown, CANARY)) && !map_contains(def, "transfer") &&
      !map_contains(def, "reopen"), "the explain record holds the transfer record");
  }
}

Value typedWrong(int, const std::string&, const Value&) {
  return answerOf(200, vmap({ { "content-type", Value("text/html") } }), CONTENT);
}

void h16Released() {
  failsWith(scripted(typedWrong), Value::undef(), "binary_type_unexpected", "");
  expect(LAST_BODY && LAST_BODY->cancelled, "a refused download kept its body");
  if (has("stream")) {
    auto sdk = scripted(plainFile);
    BODY_STEP = 16;
    auto rs = readHandle(sdk).stream();
    BODY_STEP = 8192;
    rs->next();
    rs->cancel();
    expect(LAST_BODY->cancelled, "an abandoned stream kept its body");
  }
}

void h42Unread() {
  for (int twice = 0; twice < 2; twice++) {
    auto sdk = scripted(plainFile);
    auto rs = readHandle(sdk).stream();
    rs->cancel();
    if (twice) rs->cancel();
    expect(LAST_BODY->cancelled && 0 == LAST_BODY->pulls, "an unread stream kept its body");
  }
}

void h19SlowReader() {
  BODY_STEP = 16;
  auto sdk = scripted(plainFile);
  auto rs = readHandle(sdk).stream();
  BODY_STEP = 8192;
  bool held = true;
  for (int i = 0; i < 4 && held; i++) {
    rs->next();
    held = LAST_BODY->pulls <= i + 2;
  }
  rs->cancel();
  expect(held, "the download ran ahead of its reader");
}

// ---- H20, H21, H34 ------------------------------------------------------------------------

Value followedItself(int call, const std::string&, const Value&) {
  Value res = answerOf(200, fileHeaders(static_cast<long long>(CONTENT.size())), CONTENT);
  if (0 == call % 2) map_put(res, "redirected", Value(true));
  else map_put(res, "url", Value("http://elsewhere.test/file"));
  return res;
}

void h20Supplied() {
  for (int i = 0; i < 2; i++) {
    auto sdk = scripted(followedItself);
    CALLS = i;
    SdkErrorPtr err = refused([&]() { readHandle(sdk).bytes(); });
    expectCode(err, "binary_redirect_refused");
    expect(contains(err->msg, "the transport followed a redirect itself"), err->msg);
    expect("manual" == as_str(getp(CALL_DEF[0], "redirect")), "the fetch was not asked not to follow");
  }
}

int MOVED = 302;
std::optional<std::string> MOVED_TO = std::string("/moved");

Value movedOnce(int call, const std::string&, const Value& def) {
  CALL_BODY.push_back(drained(getp(def, "body")));
  if (0 == call) {
    Value h = vmap({ { "content-type", Value("application/json") } });
    if (MOVED_TO) map_put(h, "location", Value(*MOVED_TO));
    return answerOf(MOVED, h, "");
  }
  return answerOf(200, vmap({ { "content-type", Value("application/json") } }), "{\"id\":\"p1\"}");
}

void sendWith(const Slot& s, const std::shared_ptr<ProjectNameSDK>& sdk, BinarySources body) {
  SdkEntityPtr e = sdk->entityByName(s.entity);
  Value data = callData(s);
  if ("update" == s.op) e->updateWith(data, std::move(body), Value::undef());
  else if ("patch" == s.op) e->patchWith(data, std::move(body), Value::undef());
  else e->createWith(data, std::move(body), Value::undef());
}

SdkErrorPtr partCreate() {
  auto sdk = scripted(movedOnce);
  return refused([&]() {
    sendWith(*PART0, sdk, BinarySources{ { PART0->field, binary::bytes(std::string("PART-FILE"),
      std::string("part.bin")) } });
  });
}

void h21Multipart302() {
  MOVED = 302;
  MOVED_TO = std::string("/moved");
  SdkErrorPtr err = partCreate();
  expectCode(err, "binary_redirect_refused");
  expect(contains(err->msg, "it would send the request again without its file"), err->msg);
  expect(1 == CALLS, "the request was sent again");
  MOVED = 303;
  err = partCreate();
  expect(!err && 2 == CALLS, err ? said(err) : std::string("a 303 was not followed"));
}

void h34Case(bool multipart) {
  const std::optional<std::string> tos[] = { std::string("/moved"), std::string("/moved"),
    std::string("https://elsewhere.test/moved"), std::nullopt };
  const int statuses[] = { 307, 308, 307, 308 };
  for (int i = 0; i < 4; i++) {
    MOVED = statuses[i];
    MOVED_TO = tos[i];
    SdkErrorPtr err;
    if (multipart) {
      err = partCreate();
    } else {
      auto sdk = scripted(movedOnce);
      err = refused([&]() {
        sendWith(*WRITE0, sdk, BinarySources{ { "$body", binary::bytes(std::string("RAW-FILE"),
          std::nullopt, WRITE0->media) } });
      });
    }
    if (i < 2) {
      expect(!err && 2 == CALLS, err ? said(err) : "a same-origin " + std::to_string(MOVED) +
        " was not followed");
      expect(contains(CALL_BODY[1], multipart ? "PART-FILE" : "RAW-FILE"), "the body was not sent again whole");
    } else {
      expectCode(err, "binary_redirect_refused");
      expect(1 == CALLS, "a refused redirect was followed");
    }
  }
}

// ---- H22, B10, H29, A11, A6 ------------------------------------------------------------

BinaryHandle* PROGRESS_HANDLE = nullptr;
bool SAW_INFO = false;
int PROGRESS_CALLS = 0;

// A callback that fails: the SDK drops what it throws.
Value failingProgress() {
  return Value(vs::Injector([](vs::Injection&, const Value& p, const std::string&,
                               const Value&) -> Value {
    PROGRESS_CALLS++;
    Value total = getp(p, "total");
    if (nullptr != PROGRESS_HANDLE && total.is_number() && getp(p, "count").as_int() == total.as_int() &&
        PROGRESS_HANDLE->info()) {
      SAW_INFO = true;
    }
    throw std::runtime_error("CALLER-CALLBACK");
  }));
}

void h22Read() {
  auto sdk = scripted(plainFile);
  auto h = readHandle(sdk);
  PROGRESS_HANDLE = &h;
  SAW_INFO = false;
  PROGRESS_CALLS = 0;
  std::vector<uint8_t> got;
  SdkErrorPtr err = refused([&]() { got = h.bytes(Value::undef(), vmap({ { "progress", failingProgress() } })); });
  PROGRESS_HANDLE = nullptr;
  expect(!err && CONTENT.size() == got.size(), said(err));
  expect(0 < PROGRESS_CALLS && 1 == CALLS, "the callback changed the transfer");
  expect(SAW_INFO, "the last report came before the record");
}

Value stored(int, const std::string&, const Value& def) {
  CALL_BODY.push_back(drained(getp(def, "body")));
  return answerOf(200, vmap({ { "content-type", Value("application/json") }, { "etag", Value("\"v2\"") } }),
    "{\"id\":\"p1\"}");
}

void h22Put() {
  auto sdk = scripted(stored);
  SdkEntityPtr e = entityOf(sdk, *WRITE0);
  auto h = binaryHandle(e, WRITE0->slot.empty() ? std::nullopt : std::optional<std::string>(WRITE0->slot));
  SdkEntityPtr got = h.put(binary::bytes(CONTENT, std::nullopt, WRITE0->media), Value::undef(),
    vmap({ { "progress", failingProgress() } }));
  expect(got == e, "put() did not resolve to the entity");
  expect(h.info() && static_cast<long long>(CONTENT.size()) == h.info()->size, "info() does not have the bytes sent");
}

std::string CODING;

Value codedFile(int, const std::string&, const Value&) {
  std::string gz("\x1f\x8b\x08\x00zz", 6);
  bool gzip = contains(CODING, "gzip");
  std::string coded = digestField(0, gzip ? gz : CONTENT);
  Value h = vmap({ { "content-type", Value(READ0->media) }, { "content-encoding", Value(CODING) },
    { "repr-digest", Value(coded) } });
  if (gzip) map_put(h, "content-digest", Value(coded));
  return answerOf(200, h, CONTENT);
}

void h29Coded() {
  CODING = "gzip";
  auto h = readHandle(scripted(codedFile, vmap({ { "identity", Value(false) } })));
  h.bytes();
  auto info = h.info();
  expect(info && info->digest && "sha-256" == *info->digest && !info->verified &&
    info->digestReason && "coded" == *info->digestReason, "a coded answer's digest");
  failsWith(scripted(codedFile, vmap({ { "identity", Value(false) }, { "digest", vmap({ { "required", Value(true) } }) } })),
    Value::undef(), "binary_digest_required", "coded file");
  for (const char* identity : { "identity, identity", " IDENTITY ,identity" }) {
    CODING = identity;
    auto h2 = readHandle(scripted(codedFile));
    h2.bytes();
    expect(h2.info() && h2.info()->verified == has("digest"), "identity listed twice is not identity");
  }
  CODING = "";
}

void a11UnknownSlot() {
  auto sdk = scripted(plainFile);
  SdkEntityPtr e = sdk->entityByName(READ0->entity);
  for (const char* name : { "toString", "__proto__", "constructor" }) {
    auto h = binaryHandle(e, std::string(name));
    expectCode(refused([&]() { h.info(); }), "binary_slot_unknown");
  }
}

void a6Prefix() {
  auto sdk = scripted(shortFile);
  auto rs = readHandle(sdk).stream();
  SdkErrorPtr err = refused([&]() { while (!rs->next().empty()) {} });
  expectCode(err, "binary_truncated");
  std::string prefix = "ProjectNameSDK: load: ";
  expect(0 == err->msg.compare(0, prefix.size(), prefix) &&
    !contains(err->msg.substr(prefix.size()), "ProjectNameSDK"), err->msg);
}

void a6Record() {
  auto counters = std::make_shared<Value>();
  auto entry = std::make_shared<Value>();
  Value metricsSink = Value(vs::Injector([counters](vs::Injection&, const Value& args, const std::string&,
                                                    const Value&) -> Value {
    *counters = vs::getelem(args, Value(int64_t(0)));
    return Value::undef();
  }));
  Value auditSink = Value(vs::Injector([entry](vs::Injection&, const Value& args, const std::string&,
                                               const Value&) -> Value {
    *entry = vs::getelem(args, Value(int64_t(0)));
    return Value::undef();
  }));
  auto sdk = scripted(plainFile, Value::undef(), vmap({ { "feature", vmap({
    { "binary", vmap({ { "active", Value(true) } }) },
    { "metrics", vmap({ { "active", Value(true) }, { "sink", metricsSink } }) },
    { "audit", vmap({ { "active", Value(true) }, { "sink", auditSink } }) } }) } }));
  auto h = readHandle(sdk);
  auto rs = h.stream();
  while (!rs->next().empty()) {}
  expect(counters->is_map() && is_nullish(getp(getp(*counters, "total"), "bytes")),
    "a stream() counted bytes in metrics: " + vs::jsonify(*counters, 0));
  expect(entry->is_map() && is_true(getp(*entry, "streamed")) && is_nullish(getp(*entry, "bytes")),
    "a stream()'s audit entry: " + vs::jsonify(*entry, 0));
  h.bytes();
  expect(static_cast<long long>(CONTENT.size()) ==
    getp(getp(getp(*counters, "total"), "bytes"), "read").as_int(), "bytes() was not counted");
  expect(!is_true(getp(*entry, "streamed")) &&
    static_cast<long long>(CONTENT.size()) == getp(*entry, "bytes").as_int(), "bytes()'s audit entry");
}

// ---- the file system: H8 to H12, H14, H15, H22, H27, H37 --------------------------------

bool noPath(const SdkErrorPtr& err, const std::string& dir) {
  return err && !contains(err->msg, dir) && !contains(err->to_string(), dir);
}

void h8h9Directory() {
  auto sdk = scripted(plainFile);
  auto h = readHandle(sdk);
  std::string dir = tmpdir();
  SdkErrorPtr missing = refused([&]() { h.save(dir + "/missing/out.bin"); });
  bool missingOk = missing && "binary_path_refused" == missing->code && contains(missing->msg, "ENOENT") &&
    noPath(missing, dir) && 0 == CALLS;
  SdkErrorPtr toolong = refused([&]() { h.save(dir + "/" + std::string(300, 'n') + "/out.bin"); });
  bool toolongOk = toolong && "binary_path_refused" == toolong->code && noPath(toolong, dir) && 0 == CALLS;
  writeFile(dir + "/plain", "x");
  SdkErrorPtr notdir = refused([&]() { h.save(dir + "/plain/out.bin"); });
  bool notdirOk = notdir && "binary_path_refused" == notdir->code && contains(notdir->msg, "is not a directory");
  std::filesystem::remove_all(dir);
  expect(missingOk, "a missing directory: " + said(missing));
  expect(toolongOk, "a name too long: " + said(toolong));
  expect(notdirOk, "a directory that is a file: " + said(notdir));
}

void h8RemovedSource() {
  auto sdk = scripted(stored);
  std::string dir = tmpdir();
  std::string file = dir + "/up.bin";
  writeFile(file, CONTENT);
  SdkErrorPtr err = refused([&]() {
    BinarySource src = binary::path(*sdk, file);
    std::filesystem::remove(file);
    handle(sdk, *WRITE0).put(src);
  });
  bool clean = noPath(err, dir);
  std::filesystem::remove_all(dir);
  expectCode(err, "binary_source_refused");
  expect(clean, "the path is in the error: " + said(err));
}

void h9Special() {
#if !defined(_WIN32)
  auto sdk = scripted(plainFile);
  std::string dir = tmpdir();
  std::string fifo = dir + "/fifo";
  bool made = 0 == mkfifo(fifo.c_str(), 0600);
  SdkErrorPtr dest;
  if (made) dest = refused([&]() { readHandle(sdk).save(fifo, vmap({ { "overwrite", Value(true) } })); });
  bool destOk = !made || (dest && "binary_path_refused" == dest->code && 0 == CALLS);
  SdkErrorPtr src = refused([&]() { binary::path(*sdk, made ? fifo : std::string("/dev/null")); });
  std::filesystem::remove_all(dir);
  expect(destOk, "a FIFO was taken as a destination: " + said(dest));
  expectCode(src, "binary_source_refused");
#endif
}

std::string DISPOSITION;

Value namedFile(int, const std::string&, const Value&) {
  Value h = fileHeaders(static_cast<long long>(CONTENT.size()));
  map_put(h, "content-disposition", Value(DISPOSITION));
  return answerOf(200, h, CONTENT);
}

// What saveInto() writes for a Content-Disposition: its one entry's name, or
// nothing when it refused.
std::optional<std::string> savedAs(const std::string& disposition) {
  DISPOSITION = disposition;
  auto sdk = scripted(namedFile);
  std::string dir = tmpdir();
  SdkErrorPtr err = refused([&]() { readHandle(sdk).saveInto(dir); });
  std::vector<std::string> names = entries(dir);
  std::filesystem::remove_all(dir);
  if (err || 1 != names.size()) return std::nullopt;
  return names[0];
}

void h10LongNames() {
  std::string name = std::string(250, 'a') + ".bin";
  std::optional<std::string> got = savedAs("attachment; filename=\"" + name + "\"");
  expect(got && name == *got, "a 254-byte name");
  // A leading ASCII byte puts the cut inside a character.
  std::string wide = "attachment; filename*=UTF-8''a";
  for (int i = 0; i < 100; i++) wide += "%E2%82%AC";
  got = savedAs(wide);
  expect(got.has_value(), "a 301-byte name was not saved");
  expect(got->size() <= 255 && 1 == got->size() % 3 && 0 == got->compare(0, 4, "a\xe2\x82\xac"),
    "a long name was not cut at a character");
}

void h11Names() {
  const std::pair<const char*, const char*> rows[] = {
    { "attachment; filename=\".bashrc\"", "bashrc" },
    { "attachment; filename*=UTF-8''invoice%E2%80%AEtxt.exe", "invoicetxt.exe" },
    { "attachment; filename*=UTF-8''a%C2%85b%E2%80%A8c.wav", "abc.wav" },
    { "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav" },
    { "attachment; filename*=UTF-8''invoice%D8%9Ctxt.exe", "invoicetxt.exe" },
    { "attachment; filename*=UTF-8''pay%E2%80%8Bpal.exe", "paypal.exe" },
    { "attachment; filename*=UTF-8''%EF%BB%BFreport.pdf", "report.pdf" },
    { "attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe" },
    { "attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav" },
  };
  for (const auto& row : rows) {
    std::optional<std::string> got = savedAs(row.first);
    expect(got && row.second == *got, std::string(row.first) + " saved as \"" + got.value_or("") + "\"");
  }
  for (const char* none : { "attachment; filename*=UTF-8''%E3%80%80", "attachment; filename*=UTF-8''%E2%80%8B",
       "attachment; xfilename=\"chosen.exe\"" }) {
    expect(!savedAs(none), std::string("a name with nothing left was saved: ") + none);
  }
}

void h12Partial() {
  BODY_FAIL_AT = 100;
  auto sdk = scripted(plainFile);
  std::string dir = tmpdir();
  SdkErrorPtr err = refused([&]() {
    readHandle(sdk).save(dir + "/out.bin", Value::undef(), vmap({ { "progress", failingProgress() } }));
  });
  BODY_FAIL_AT = std::string::npos;
  std::size_t left = entries(dir).size();
  std::filesystem::remove_all(dir);
  expectCode(err, "binary_truncated");
  expect(0 == left, "a partial was left");
}

void h22Save() {
  auto sdk = scripted(plainFile);
  auto h = readHandle(sdk);
  std::string dir = tmpdir();
  PROGRESS_HANDLE = &h;
  SAW_INFO = false;
  SdkErrorPtr err = refused([&]() {
    h.save(dir + "/out.bin", Value::undef(), vmap({ { "progress", failingProgress() } }));
  });
  PROGRESS_HANDLE = nullptr;
  bool whole = CONTENT == readFile(dir + "/out.bin");
  std::filesystem::remove_all(dir);
  expect(!err && whole && 1 == CALLS, err ? said(err) : std::string("the save was changed"));
  expect(SAW_INFO, "the last report came before the record");
}

void h27ServerName() {
  DISPOSITION = "attachment; filename=\"theirs.bin\"";
  auto sdk = scripted(namedFile);
  std::string dir = tmpdir();
  writeFile(dir + "/theirs.bin", "mine");
  SdkErrorPtr err = refused([&]() { readHandle(sdk).saveInto(dir, vmap({ { "overwrite", Value(true) } })); });
  bool kept = "mine" == readFile(dir + "/theirs.bin");
  std::filesystem::remove_all(dir);
  expectCode(err, "binary_exists");
  expect(contains(err->msg, "a name the server gives never replaces a file"), err->msg);
  expect(kept, "the file was replaced");
}

void h37Replaced() {
#if !defined(_WIN32)
  auto sdk = scripted(stored);
  std::string dir = tmpdir();
  std::string file = dir + "/up.bin";
  std::string other = dir + "/other.bin";
  writeFile(file, CONTENT);
  writeFile(other, "Z");
  SdkErrorPtr fifoErr = refused([&]() {
    BinarySource src = binary::path(*sdk, file);
    std::filesystem::remove(file);
    if (0 != mkfifo(file.c_str(), 0600)) throw Fail{ "no FIFO could be made" };
    handle(sdk, *WRITE0).put(src);
  });
  std::filesystem::remove(file);
  std::string same = CONTENT;
  same[128] = 'q';
  writeFile(file, same);
  SdkErrorPtr otherErr = refused([&]() {
    BinarySource src = binary::path(*sdk, file);
    std::filesystem::rename(file, other);
    writeFile(file, same);
    handle(sdk, *WRITE0).put(src);
  });
  std::filesystem::remove_all(dir);
  expect(fifoErr && "binary_source_refused" == fifoErr->code, "a FIFO in the source's place was opened: " +
    said(fifoErr));
  expect(otherErr && "binary_source_refused" == otherErr->code &&
    contains(otherErr->msg, "no longer the file it named"), "another file in the source's place was sent: " +
    said(otherErr));
#endif
}

#if !defined(_WIN32)
// The lowest free descriptor, as a probe of what is left open.
int freeFd() {
  int fd = ::open("/dev/null", O_RDONLY);
  if (0 <= fd) ::close(fd);
  return fd;
}
#endif

Value early(int, const std::string&, const Value& def) {
  Value body = getp(def, "body");
  if (body.is_injector()) {
    vs::Injection inj(Value::undef(), Value::undef());
    body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
  }
  return answerOf(412, vmap({ { "content-type", Value("application/json") } }), "{}");
}

void h15Released() {
#if !defined(_WIN32)
  auto sdk = scripted(early);
  std::string dir = tmpdir();
  writeFile(dir + "/up.bin", std::string(262144, 'u'));
  int before = freeFd();
  SdkErrorPtr err = refused([&]() { handle(sdk, *WRITE0).put(binary::path(*sdk, dir + "/up.bin")); });
  int after = freeFd();
  std::filesystem::remove_all(dir);
  expect(err && 412 == err->status, "an early answer: " + said(err));
  expect(before == after, "the file stayed open");
#endif
}

// The body stalls after a part of the file, as a supplied fetch stalls: it
// waits on the network and watches the call's signal, which it is given.
// The cancel comes from another thread, well inside the idle limit.
void h14Cancel() {
  auto stop = std::make_shared<std::atomic<bool>>(false);
  auto sdk = scripted([](int, const std::string&, const Value& def) -> Value {
    Value signal = getp(def, "signal");
    Value res = answerOf(200, fileHeaders(static_cast<long long>(CONTENT.size())), CONTENT);
    auto b = LAST_BODY;
    map_put(res, "stream", Value(vs::Injector([b, signal](vs::Injection&, const Value& arg,
                                                          const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) {
        b->cancelled = true;
        return Value::undef();
      }
      if (0 == b->pulls++) return Value(b->data.substr(0, 100));
      for (int i = 0; i < 1000; i++) {
        if (signalCancelled(signal)) return vmap({ { "error", Value("aborted") } });
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
      }
      return vmap({ { "error", Value("the stall outlived the test") } });
    })));
    return res;
  }, vmap({ { "idle", Value(60000) } }));
  std::string dir = tmpdir();
  std::thread later([stop]() {
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    stop->store(true);
  });
  auto t0 = std::chrono::steady_clock::now();
  SdkErrorPtr err = refused([&]() {
    readHandle(sdk).save(dir + "/out.bin", Value::undef(), vmap({ { "signal", binarySignal(stop) } }));
  });
  double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  later.join();
  std::size_t left = entries(dir).size();
  std::filesystem::remove_all(dir);
  expectCode(err, "request_aborted");
  expect(secs < 8, "the cancel did not end the stalled read");
  expect(0 == left, "a partial was left");
}

// A source pulled no faster than the transport takes it.
void h19SlowTransport() {
  struct Paced {
    int given = 0;
    int taken = 0;
    bool ahead = false;
  };
  auto paced = std::make_shared<Paced>();
  auto sdk = scripted([paced](int, const std::string&, const Value& def) -> Value {
    Value body = getp(def, "body");
    for (int i = 0; body.is_injector() && i < 64; i++) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      if (!chunk.is_string() || chunk.as_string().empty()) break;
      paced->taken++;
    }
    return answerOf(200, vmap({ { "content-type", Value("application/json") } }), "{\"id\":\"p1\"}");
  });
  handle(sdk, *WRITE0).put(binary::stream(*sdk, [paced]() -> std::optional<std::string> {
    if (8 <= paced->given) return std::nullopt;
    if (paced->taken + 1 < paced->given) paced->ahead = true;
    paced->given++;
    return std::string(1024, 'u');
  }, -1, std::nullopt, WRITE0->media));
  expect(8 == paced->given && !paced->ahead, "the upload ran ahead of the transport");
}

void streamSurplus() {
  auto went = std::make_shared<std::size_t>(0);
  auto sdk = scripted([went](int, const std::string&, const Value& def) -> Value {
    Value body = getp(def, "body");
    while (body.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      if (!chunk.is_string() || chunk.as_string().empty()) break;
      *went += chunk.as_string().size();
    }
    return answerOf(200, vmap({ { "content-type", Value("application/json") } }), "{\"id\":\"p1\"}");
  });
  auto given = std::make_shared<int>(0);
  auto err = refused([&]() {
    handle(sdk, *WRITE0).put(binary::stream(*sdk, [given]() -> std::optional<std::string> {
      if (2 <= *given) return std::nullopt;
      return std::string(0 == (*given)++ ? "abc" : "de");
    }, 3, std::nullopt, WRITE0->media));
  });
  expect(err && "binary_source_refused" == err->code, err ? err->code + ": " + err->msg : std::string("it did not fail"));
  expect(*went < 3, std::to_string(*went) + " of the 3 bytes went");
}

void emptyGrown() {
  const std::string dir = tmpdir();
  const std::string file = dir + "/late.bin";
  writeFile(file, "");
  auto sdk = scripted([file](int, const std::string&, const Value&) -> Value {
    writeFile(file, "late");
    return answerOf(307, vmap({ { "location", Value("/moved") } }), "");
  });
  auto err = refused([&]() { handle(sdk, *WRITE0).put(binary::path(*sdk, file)); });
  std::filesystem::remove_all(dir);
  expect(err && "binary_source_refused" == err->code, err ? err->code + ": " + err->msg : std::string("it did not fail"));
  expect(1 == CALLS, std::to_string(CALLS) + " request(s)");
}

void streamZero() {
  auto sdk = scripted([](int, const std::string&, const Value&) -> Value {
    return answerOf(200, vmap({ { "content-type", Value("application/json") } }), "{\"id\":\"p1\"}");
  });
  auto err = refused([&]() { handle(sdk, *WRITE0).put(binary::stream(*sdk, once("abc"), 0, std::nullopt, WRITE0->media)); });
  expect(err && "binary_source_refused" == err->code, err ? err->code + ": " + err->msg : std::string("it did not fail"));
  expect(0 == CALLS, std::to_string(CALLS) + " request(s)");
}

// ---- the transport block: what a network does, around the scripted fetch -------

const std::size_t DECLARED = 1048576;
const std::size_t CUT = 200000;

// A declared megabyte of which the scripted body gives a part, then fails as
// a connection closed early would.
Value cutFile(int, const std::string&, const Value&) {
  BODY_FAIL_AT = CUT;
  Value res = answerOf(200, fileHeaders(static_cast<long long>(DECLARED)), std::string(DECLARED, 'c'));
  BODY_FAIL_AT = std::string::npos;
  return res;
}

void h23Cut() {
  auto sdk = scripted(cutFile);
  std::size_t n = 0;
  SdkErrorPtr err = refused([&]() {
    readHandle(sdk).pipe([&n](const std::string& chunk) {
      n += chunk.size();
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    });
  });
  expectCode(err, "binary_truncated");
  expect(0 < n && n < DECLARED, "the cut body: " + std::to_string(n));
}

void h23CutSave() {
  auto sdk = scripted(cutFile);
  std::string dir = tmpdir();
  SdkErrorPtr err = refused([&]() { readHandle(sdk).save(dir + "/out.bin"); });
  std::size_t left = entries(dir).size();
  std::filesystem::remove_all(dir);
  expectCode(err, "binary_truncated");
  expect(0 == left, "something was left behind");
}

long long CLOCK = 0;

// Half as long again as H30's idle limit.
const long long H30_WAIT = 1500;

// The scripted network answers at once; each reader waits once, on the
// feature's own clock. A read that waits as long on the network lapses.
void h30IdleReader() {
  Value now = Value(vs::Injector([](vs::Injection&, const Value&, const std::string&,
                                    const Value&) -> Value { return Value(CLOCK); }));
  Value limits = vmap({ { "idle", Value(1000) }, { "now", now } });
  std::string burst(200000, 'b');
  auto burstFile = [burst](int, const std::string&, const Value&) -> Value {
    return answerOf(200, fileHeaders(static_cast<long long>(burst.size())), burst);
  };
  for (int way = 0; way < 3; way++) {
    CLOCK = 0;
    auto h = readHandle(scripted(burstFile, limits));
    std::size_t n = 0;
    SdkErrorPtr err = refused([&]() {
      if (1 == way) {
        h.pipe([&n](const std::string& chunk) {
          if (0 == n) CLOCK += H30_WAIT;
          n += chunk.size();
        });
      } else {
        auto rs = h.stream();
        if (2 == way) CLOCK += H30_WAIT;
        for (std::string chunk; !(chunk = rs->next()).empty();) {
          if (0 == way && 0 == n) CLOCK += H30_WAIT;
          n += chunk.size();
        }
      }
    });
    expect(!err, "way " + std::to_string(way) + ": " + said(err));
    expect(burst.size() == n, "the burst did not arrive whole");
  }
  CLOCK = 0;
  BODY_PULL = []() { CLOCK += H30_WAIT; };
  auto h = readHandle(scripted(burstFile, limits));
  SdkErrorPtr err = refused([&]() { h.pipe([](const std::string&) {}); });
  BODY_PULL = nullptr;
  expect(err && "timeout" == err->code && "idle" == as_str(getp(err->timeout, "kind")),
    "a read that waits on the network did not lapse: " + said(err));
}

// A redirect's body is let go whether the hop is followed or refused.
void a11RedirectBody() {
  std::vector<std::shared_ptr<ScriptBody>> bodies;
  auto hop = [&bodies](const std::string& to) {
    return [&bodies, to](int call, const std::string&, const Value&) -> Value {
      Value res = 0 == call
        ? answerOf(302, vmap({ { "location", Value(to) } }), "moved")
        : answerOf(200, fileHeaders(static_cast<long long>(CONTENT.size())), CONTENT);
      bodies.push_back(LAST_BODY);
      return res;
    };
  };
  auto followed = readHandle(scripted(hop("/elsewhere")));
  expect(CONTENT == bytesOf(followed.bytes()) && 2 == CALLS, "a same-origin 302 was not followed");
  expect(bodies[0]->cancelled, "a followed redirect's body was kept");
  bodies.clear();
  auto refusedHop = readHandle(scripted(hop("http://elsewhere.test/file")));
  expectCode(refused([&]() { refusedHop.bytes(); }), "binary_redirect_refused");
  expect(1 == CALLS && bodies[0]->cancelled, "a refused redirect's body was kept");
}

// ---- a resumed save(): the hardening and transport cases (H23 to H26, H40, H41)

// A temporary directory, removed with everything in it when the case ends.
struct Scratch {
  std::string dir = tmpdir();
  ~Scratch() {
    std::error_code ec;
    std::filesystem::remove_all(dir, ec);
  }
};

std::vector<std::string> partials(const std::string& dir) {
  std::vector<std::string> out;
  for (const auto& e : entries(dir)) {
    if (5 < e.size() && 0 == e.compare(e.size() - 5, 5, ".part")) out.push_back(e);
  }
  return out;
}

bool exists(const std::string& path) {
  std::error_code ec;
  return std::filesystem::exists(std::filesystem::symlink_status(path, ec));
}

std::string asked(int call, const std::string& name) {
  return util::headerValue(getp(CALL_DEF[static_cast<std::size_t>(call)], "headers"), name);
}

const std::size_t RSIZE = 20000;

const std::string& rfull() {
  static const std::string full = []() {
    std::string out(RSIZE, '\0');
    for (std::size_t i = 0; i < RSIZE; i++) out[i] = static_cast<char>((i * 11 + 17) & 255);
    return out;
  }();
  return full;
}

using Over = std::vector<std::pair<std::string, std::optional<std::string>>>;

Value overridden(Value h, const Over& over) {
  for (const auto& kv : over) {
    if (kv.second) map_put(h, kv.first, Value(*kv.second));
    else map_remove(h, kv.first);
  }
  return h;
}

// The whole file, broken after `at` bytes.
Value cutAt(std::size_t at, const Over& over = {}) {
  Value h = overridden(vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"k1\"") },
    { "content-length", Value(std::to_string(RSIZE)) } }), over);
  BODY_FAIL_AT = at;
  Value res = answerOf(200, h, rfull());
  BODY_FAIL_AT = std::string::npos;
  return res;
}

// A 206 for the rest of the file from `first`, each header overridable, or
// left out when given none.
Value restFrom(std::size_t first, const Over& over = {}, std::optional<std::string> body = std::nullopt) {
  Value h = overridden(vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"k1\"") },
    { "content-range", Value("bytes " + std::to_string(first) + "-" + std::to_string(RSIZE - 1) + "/" +
      std::to_string(RSIZE)) },
    { "content-length", Value(std::to_string(RSIZE - first)) } }), over);
  return answerOf(206, h, body ? *body : rfull().substr(first));
}

Value keepOpts() { return vmap({ { "keepPartial", Value(true) } }); }

// A save broken at `at` bytes that kept its partial.
struct Kept {
  std::shared_ptr<Scratch> scratch;
  std::string dir;
  std::string file;
  SdkErrorPtr err;
  BinaryResumeToken token;
  std::string part;
  std::string bytes() const { return readFile(part); }
};

Kept kept(std::size_t at = 5000) {
  Kept k;
  k.scratch = std::make_shared<Scratch>();
  k.dir = k.scratch->dir;
  k.file = k.dir + "/k.bin";
  auto h = readHandle(scripted([at](int, const std::string&, const Value&) { return cutAt(at); },
    vmap({ { "attempts", Value(1) } })));
  k.err = refused([&]() { h.save(k.file, keepOpts()); });
  std::optional<BinaryResumeToken> t = h.token();
  expect(t.has_value(), "the broken save kept no token: " + said(k.err));
  k.token = *t;
  k.part = k.dir + "/" + t->part;
  return k;
}

Script answers(std::function<Value()> fn) {
  return [fn](int, const std::string&, const Value&) { return fn(); };
}

void h24Continuation() {
  Kept k = kept();
  expectCode(k.err, "binary_truncated");
  std::string before = k.bytes();
  const std::vector<std::pair<std::string, std::function<Value()>>> others = {
    { "no etag", []() { return restFrom(5000, { { "etag", std::nullopt } }); } },
    { "a weak etag", []() { return restFrom(5000, { { "etag", std::string("W/\"k1\"") } }); } },
    { "another etag", []() { return restFrom(5000, { { "etag", std::string("\"k2\"") } }); } },
    { "another first byte", []() { return restFrom(4000); } },
    { "another total", []() {
      return restFrom(5000, { { "content-range", std::string("bytes 5000-19999/30000") } }); } },
    { "no total", []() { return restFrom(5000, { { "content-range", std::string("bytes 5000-19999/*") } }); } },
  };
  for (const auto& other : others) {
    auto h = readHandle(scripted(answers(other.second)));
    SdkErrorPtr err = refused([&]() { h.saveResume(k.file, k.token); });
    expect(err && "binary_resume_invalid" == err->code, other.first + ": " + said(err));
    expect(k.bytes() == before, other.first + ": the partial changed");
    expect(!exists(k.file), other.first + ": the destination was written");
  }
  auto whole = readHandle(scripted(answers([]() {
    return answerOf(200, vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"k2\"") },
      { "content-length", Value(std::to_string(RSIZE)) } }), rfull());
  }), vmap({ { "restart", Value(false) } })));
  expectCode(refused([&]() { whole.saveResume(k.file, k.token); }), "binary_changed");
  expect(k.bytes() == before, "a whole answer under restart: false changed the partial");
  BinaryResumeToken elsewhere = k.token;
  elsewhere.match["other"] = "p2";
  auto other = readHandle(scripted(answers([]() { return restFrom(5000); })));
  expectCode(refused([&]() { other.saveResume(k.file, elsewhere); }), "binary_resume_invalid");
  expect(0 == CALLS, "a token for another record made a request");
  auto h = readHandle(scripted(answers([]() {
    return restFrom(5000, { { "content-digest", digestField(0, rfull().substr(5000)) } });
  })));
  h.saveResume(k.file, k.token);
  expect(readFile(k.file) == rfull(), "the resumed file differs");
  expect(!h.info()->verified, "a digest of the part verified the file");
  expect(partials(k.dir).empty(), "a partial was left");
}

void h24Final() {
  Kept k = kept();
  auto more = readHandle(scripted(answers([]() {
    return restFrom(5000, {}, rfull().substr(5000) + std::string(100, '\0'));
  })));
  expectCode(refused([&]() { more.saveResume(k.file, k.token); }), "binary_truncated");
  expect(1 == CALLS, "more than declared was asked again: " + std::to_string(CALLS));
  expect(!exists(k.file), "the destination was written");
  Scratch s;
  auto h = readHandle(scripted([](int call, const std::string&, const Value&) {
    return 0 == call ? cutAt(5000) : restFrom(6000);
  }));
  expectCode(refused([&]() { h.save(s.dir + "/g.bin"); }), "binary_truncated");
  expect(2 == CALLS, "a continuation from elsewhere: " + std::to_string(CALLS) + " requests");
  expect(entries(s.dir).empty(), "something was left");
}

void h40Continuation() {
  const std::vector<std::pair<std::string, Over>> wrongs = {
    { "another media type", { { "content-type", std::string("text/html") } } },
    { "a coded answer", { { "content-encoding", std::string("gzip") } } },
  };
  for (const auto& wrong : wrongs) {
    const std::string& name = wrong.first;
    Over over = wrong.second;
    auto broken = [over](int call, const std::string&, const Value&) {
      return 0 == call ? cutAt(5000) : restFrom(5000, over);
    };
    Scratch s;
    auto h = readHandle(scripted(broken));
    SdkErrorPtr err = refused([&]() { h.save(s.dir + "/g.bin", keepOpts()); });
    expect(err && "binary_type_unexpected" == err->code, name + ": " + said(err));
    expect(2 == CALLS, name + ": " + std::to_string(CALLS) + " requests");
    expect(!exists(s.dir + "/g.bin"), name + ": the destination was written");
    expect(err->resume && readFile(s.dir + "/" + err->resume->part) == rfull().substr(0, 5000),
      name + ": the continuation was written");

    Scratch bare;
    auto b = readHandle(scripted(broken));
    expectCode(refused([&]() { b.save(bare.dir + "/g.bin"); }), "binary_type_unexpected");
    expect(entries(bare.dir).empty(), name + ": something was left");

    Kept k = kept();
    std::string before = k.bytes();
    auto u = readHandle(scripted(answers([over]() { return restFrom(5000, over); })));
    expectCode(refused([&]() { u.saveResume(k.file, k.token); }), "binary_type_unexpected");
    expect(k.bytes() == before, name + ": the partial changed");
    expect(!exists(k.file), name + ": the destination was written");
  }
}

void h41Digest() {
  auto part = [](int wide) { return digestField(wide, rfull().substr(5000)); };
  std::string wrong = digestField(0, "another file");
  struct Resumed {
    Kept k;
    std::optional<BinaryHandle> h;
    SdkErrorPtr err;
    std::string before;
  };
  auto resumed = [](const Over& over, const Value& opts = Value::undef()) {
    Resumed r;
    r.k = kept();
    r.before = r.k.bytes();
    r.h = readHandle(scripted(answers([over]() { return restFrom(5000, over); }), opts));
    r.err = refused([&]() { r.h->saveResume(r.k.file, r.k.token); });
    return r;
  };
  Value require = vmap({ { "digest", vmap({ { "required", Value(true) } }) } });

  Resumed r = resumed({ { "content-digest", wrong } });
  expectCode(r.err, "binary_digest_mismatch");
  expect(!exists(r.k.file), "a wrong digest of the part left a destination");

  r = resumed({ { "content-digest", part(0) } }, require);
  expectCode(r.err, "binary_digest_required");
  expect(!exists(r.k.file) && r.k.bytes() == r.before, "a digest of the part stood for the file");

  r = resumed({ { "content-digest", part(0) } });
  expect(!r.err, said(r.err));
  expect(!r.h->info()->verified, "a digest of the part verified the file");

  for (int wide : { 0, 1 }) {
    std::string alg = wide ? "sha-512" : "sha-256";
    r = resumed({ { "repr-digest", digestField(wide, rfull()) } }, require);
    expect(!r.err, alg + ": " + said(r.err));
    expect(readFile(r.k.file) == rfull(), alg + ": the file differs");
    auto info = r.h->info();
    expect(info && info->digest == alg && info->verified, alg + ": the whole file was not verified");
  }

  r = resumed({ { "repr-digest", wrong } });
  expectCode(r.err, "binary_digest_mismatch");
  expect(!exists(r.k.file), "a wrong digest of the file left a destination");

  Scratch s;
  auto h = readHandle(scripted([wrong](int call, const std::string&, const Value&) {
    return 0 == call ? cutAt(5000) : restFrom(5000, { { "content-digest", wrong } });
  }));
  expectCode(refused([&]() { h.save(s.dir + "/g.bin"); }), "binary_digest_mismatch");
  expect(entries(s.dir).empty(), "a continuation's wrong digest left something");
  auto t = readHandle(scripted([part](int call, const std::string&, const Value&) {
    return 0 == call ? cutAt(5000, { { "repr-digest", digestField(0, rfull()) } })
      : restFrom(5000, { { "content-digest", part(0) } });
  }));
  t.save(s.dir + "/g.bin");
  expect(readFile(s.dir + "/g.bin") == rfull(), "the resumed file differs");
  expect(t.info()->verified, "the whole file's digest was not verified");
}

// A link is made only where the platform makes one.
bool linked(const std::string& to, const std::string& at) {
#if defined(_WIN32)
  return false;
#else
  return 0 == symlink(to.c_str(), at.c_str());
#endif
}

void h25Refused() {
  Kept k = kept();
  expect(!k.token.sha256.empty(), "the token binds no content");
  std::string before = k.bytes();
  Scratch v;
  std::string victim = v.dir + "/victim.bin";
  auto codeOf = [&](const std::string& file, const BinaryResumeToken& token) {
    auto h = readHandle(scripted(answers([]() { return restFrom(5000); })));
    SdkErrorPtr err = refused([&]() { h.saveResume(file, token); });
    expect(0 == CALLS, "a refused token made a request");
    return err ? err->code : std::string("none");
  };

  writeFile(victim, before);
  std::filesystem::rename(k.part, k.part + ".away");
  if (linked(victim, k.part)) {
    expect("binary_resume_invalid" == codeOf(k.file, k.token), "a link");
    expect(readFile(victim) == before, "the link's target changed");
    std::filesystem::remove(k.part);
  } else {
    std::cout << "binary: H25's link case skipped, this platform made no link\n";
  }
  std::filesystem::rename(k.part + ".away", k.part);

  std::error_code ec;
  std::filesystem::create_hard_link(k.part, victim + ".hard", ec);
  if (!ec) {
    expect("binary_resume_invalid" == codeOf(k.file, k.token), "a second link");
    std::filesystem::remove(victim + ".hard");
  } else {
    std::cout << "binary: H25's hard link case skipped, this platform made no hard link\n";
  }

  std::string other = before;
  other[100] = static_cast<char>(other[100] ^ 0xff);
  writeFile(k.part, other);
  expect("binary_resume_invalid" == codeOf(k.file, k.token), "other content");
  expect(k.bytes() == other, "the partial was written");
  writeFile(k.part, before);

  expect("binary_resume_invalid" == codeOf(k.dir + "/z.bin", k.token), "another destination");
  expect("binary_resume_invalid" == codeOf(k.dir + "/k", k.token), "a destination it prefixes");
  BinaryResumeToken unbound = k.token;
  unbound.sha256.clear();
  expect("binary_resume_invalid" == codeOf(k.file, unbound), "no hash");
  expect(k.bytes() == before, "the partial changed");
  expect(!exists(k.file), "the destination was written");
}

void h25Swapped() {
  Kept k = kept();
  Scratch v;
  std::string victim = v.dir + "/victim.bin";
  writeFile(victim, "VICTIM");
  if (!linked(victim, v.dir + "/probe")) {
    std::cout << "binary: H25's swap case skipped, this platform made no link\n";
    return;
  }
  auto swapped = std::make_shared<bool>(false);
  std::string part = k.part;
  Value progress = Value(vs::Injector([swapped, part, victim](vs::Injection&, const Value&,
                                                              const std::string&, const Value&) -> Value {
    if (*swapped) return Value::undef();
    *swapped = true;
    std::filesystem::rename(part, part + ".away");
    linked(victim, part);
    return Value::undef();
  }));
  auto h = readHandle(scripted(answers([]() { return restFrom(5000); })));
  SdkErrorPtr err = refused([&]() { h.saveResume(k.file, k.token, Value::undef(),
    vmap({ { "progress", progress } })); });
  expect(*swapped, "no progress was reported");
  expectCode(err, "binary_resume_invalid");
  expect("VICTIM" == readFile(victim), "the victim changed");
  expect(!exists(k.file), "the destination was written");
}

void h26Token() {
  Scratch s;
  auto h = readHandle(scripted([](int call, const std::string&, const Value& def) {
    if (0 == call) return cutAt(7000);
    if (!util::headerValue(getp(def, "headers"), "range").empty()) return restFrom(7000);
    return answerOf(200, vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"k1\"") },
      { "content-length", Value(std::to_string(RSIZE)) } }), rfull());
  }, vmap({ { "attempts", Value(1) } })));
  SdkErrorPtr err = refused([&]() { h.save(s.dir + "/a.bin", keepOpts()); });
  expect(err && err->resume && 7000 == err->resume->offset, "no token on the error: " + said(err));
  expect(!contains(err->to_string(), s.dir), "the error names a path");
  // The error masks a credential that the token's match holds.
  auto token = h.token();
  auto shown = *err->resume;
  if (token) shown.match = token->match;
  expect(token == shown, "the slot's token is not the error's");
  h.save(s.dir + "/b.bin");
  expect(token == h.token(), "a later save dropped the token");
  h.saveResume(s.dir + "/a.bin", *err->resume);
  expect(readFile(s.dir + "/a.bin") == rfull(), "the resumed file differs");
  expect(!h.token(), "a completed resume kept its token");
  expect((std::vector<std::string>{ "a.bin", "b.bin" }) == entries(s.dir), "the directory");
}

// The token an error carries masks a link that its match holds.
void linkedMatch() {
  Scratch s;
  auto sdk = scripted([](int call, const std::string&, const Value&) {
    return 0 == call ? cutAt(7000) : restFrom(7000);
  }, vmap({ { "attempts", Value(1) } }));
  Value config = vs::clone(sdk->rootctx->config);
  map_put(getp(getp(config, "entity"), READ0->entity), "links", vlist({ Value("at") }));
  sdk->rootctx->config = config;
  SdkEntityPtr ent = entityOf(sdk, *READ0);
  Value matched = held(*READ0);
  map_put(matched, "at", Value("https://files.test/a?sig=1"));
  ent->data(matched);
  ent->match(matched);
  auto h = binaryHandle(ent, READ0->slot.empty() ? std::nullopt : std::optional<std::string>(READ0->slot));
  SdkErrorPtr err = refused([&]() { h.save(s.dir + "/a.bin", keepOpts()); });
  expect(err && err->resume, "no token on the error: " + said(err));
  expect("[redacted]" == err->resume->match["at"], "the link in the token's match: " + err->resume->match["at"]);
  h.saveResume(s.dir + "/a.bin", *err->resume);
  expect(readFile(s.dir + "/a.bin") == rfull(), "the resumed file differs");
}

// Every answer the loop leaves behind is let go once: a cut one before the
// rest is asked for, a refused continuation as it fails, an aborted one
// where the signal stopped it.
void letGoOnce() {
  const std::size_t head = 5000;
  std::vector<std::string> problems;
  auto problem = [&problems](bool ok, const std::string& what) {
    if (!ok) problems.push_back(what);
  };
  // Each answer a script gave, and the releases of the one before each
  // request after the first.
  auto given = std::make_shared<std::vector<std::shared_ptr<ScriptBody>>>();
  auto seen = std::make_shared<std::vector<int>>();
  auto take = [given](Value res) {
    given->push_back(LAST_BODY);
    return res;
  };
  auto atAsk = [given, seen]() { seen->push_back(given->back()->cancels); };
  auto released = [given]() {
    std::string out;
    for (const auto& b : *given) out += (out.empty() ? "" : ", ") + std::to_string(b->cancels);
    return out;
  };
  auto shown = [seen]() {
    std::string out;
    for (int n : *seen) out += (out.empty() ? "" : ", ") + std::to_string(n);
    return "[" + out + "]";
  };
  auto each = [given](int n) {
    if (given->size() != static_cast<std::size_t>(n)) return false;
    for (const auto& b : *given) {
      if (1 != b->cancels) return false;
    }
    return true;
  };
  auto wholeHeaders = []() {
    return vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"k1\"") },
      { "content-length", Value(std::to_string(RSIZE)) } });
  };
  Scratch s;

  auto cut = readHandle(scripted([=](int call, const std::string&, const Value&) {
    if (0 == call) return take(cutAt(head));
    atAsk();
    if (2 == call) return take(restFrom(2 * head));
    BODY_FAIL_AT = head;
    Value res = restFrom(head);
    BODY_FAIL_AT = std::string::npos;
    return take(res);
  }));
  cut.save(s.dir + "/r0.bin");
  expect(readFile(s.dir + "/r0.bin") == rfull(), "the file is not the whole");
  problem(*seen == std::vector<int>{ 1, 1 }, "cut: released before each ask " + shown());
  problem(each(3), "cut: released " + released());

  given->clear();
  auto refusedRest = readHandle(scripted([=](int call, const std::string&, const Value&) {
    return take(0 == call ? cutAt(head) : restFrom(head + 1));
  }));
  expectCode(refused([&]() { refusedRest.save(s.dir + "/r1.bin"); }), "binary_truncated");
  problem(each(2), "refused: released " + released());

  given->clear();
  auto flag = std::make_shared<std::atomic<bool>>(false);
  Value stop = Value(vs::Injector([flag](vs::Injection&, const Value&, const std::string&,
                                         const Value&) -> Value {
    flag->store(true);
    return Value::undef();
  }));
  auto aborted = readHandle(scripted([=](int, const std::string&, const Value&) {
    Value res = answerOf(200, wholeHeaders(), rfull());
    LAST_BODY->step = head;
    return take(res);
  }));
  expectCode(refused([&]() {
    aborted.save(s.dir + "/r2.bin", Value::undef(),
      vmap({ { "signal", binarySignal(flag) }, { "progress", stop } }));
  }), "request_aborted");
  problem(each(1), "aborted: released " + released());

  given->clear();
  seen->clear();
  auto stalled = readHandle(scripted([=](int call, const std::string&, const Value&) {
    if (0 < call) {
      atAsk();
      return take(restFrom(head));
    }
    Value res = answerOf(200, wholeHeaders(), rfull());
    ScriptBody* b = LAST_BODY.get();
    b->step = head;
    b->onPull = [b]() {
      if (2 == b->pulls) std::this_thread::sleep_for(std::chrono::milliseconds(800));
    };
    return take(res);
  }, vmap({ { "idle", Value(200) } })));
  stalled.save(s.dir + "/r3.bin");
  expect(readFile(s.dir + "/r3.bin") == rfull(), "the stalled file is not the whole");
  problem(*seen == std::vector<int>{ 1 } && each(2), "stall: at ask " + shown() + ", released " + released());

  given->clear();
  seen->clear();
  auto ended = readHandle(scripted([=](int call, const std::string&, const Value&) {
    if (0 < call) {
      atAsk();
      return take(restFrom(head));
    }
    return take(answerOf(200, wholeHeaders(), rfull().substr(0, head)));
  }));
  ended.save(s.dir + "/r4.bin");
  expect(readFile(s.dir + "/r4.bin") == rfull(), "the short file is not the whole");
  problem(*seen == std::vector<int>{ 1 } && each(2), "short: at ask " + shown() + ", released " + released());

  std::string why;
  for (const auto& p : problems) why += (why.empty() ? "" : "; ") + p;
  expect(problems.empty(), why);
}

#if !defined(_WIN32)
// H44: a kept partial holds exactly what its token binds. The fs plugin's
// file calls are faulted through its seam, the platform's put back however
// a case ends.
struct Faulted {
  Faulted(std::function<int64_t(int, const char*, std::size_t, int64_t)> write,
          std::function<int(int, int64_t)> truncate, std::function<int(int)> sync = nullptr,
          std::function<int(int)> close = nullptr) {
    binaryFileWrite = std::move(write);
    binaryFileTruncate = std::move(truncate);
    binaryFileSync = std::move(sync);
    binaryFileClose = std::move(close);
  }
  ~Faulted() {
    binaryFileWrite = nullptr;
    binaryFileTruncate = nullptr;
    binaryFileSync = nullptr;
    binaryFileClose = nullptr;
  }
};

// A disk that fills: the first write passes, the second writes half of what
// it is given, and every one after fails.
std::function<int64_t(int, const char*, std::size_t, int64_t)> filling() {
  auto calls = std::make_shared<int>(0);
  return [calls](int fd, const char* buf, std::size_t len, int64_t at) -> int64_t {
    if (2 < ++*calls) {
      errno = ENOSPC;
      return -1;
    }
    return pwrite(fd, buf, 2 == *calls ? len / 2 : len, static_cast<off_t>(at));
  };
}

std::function<int(int, int64_t)> stuck(const std::shared_ptr<int>& asked) {
  return [asked](int, int64_t) {
    ++*asked;
    errno = EIO;
    return -1;
  };
}

// The whole file, with a strong validator, a quarter at a time.
Value quarters() {
  Value res = answerOf(200, vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"k1\"") },
    { "content-length", Value(std::to_string(RSIZE)) } }), rfull());
  LAST_BODY->step = RSIZE / 4;
  return res;
}

void h44RolledBack() {
  Scratch s;
  std::string file = s.dir + "/w.bin";
  auto h = readHandle(scripted(answers(quarters)));
  SdkErrorPtr err;
  {
    Faulted disk(filling(), nullptr);
    err = refused([&]() { h.save(file, keepOpts()); });
  }
  expectCode(err, "binary_path_refused");
  expect(1 == CALLS, "a write that failed was asked again");
  expect(err->resume && 0 < err->resume->offset, "the error carries no token");
  BinaryResumeToken token = *err->resume;
  std::string part = s.dir + "/" + token.part;
  expect(exists(part), "the token's partial is gone");
  auto held = static_cast<int64_t>(std::filesystem::file_size(part));
  expect(held == token.offset, "the partial holds " + std::to_string(held) + " bytes, its token " +
    std::to_string(token.offset));
  auto again = readHandle(scripted(answers([token]() { return restFrom(static_cast<std::size_t>(token.offset)); })));
  again.saveResume(file, token);
  expect(readFile(file) == rfull(), "the file is not the source");
  expect(partials(s.dir).empty(), "a partial is left beside the destination");
}

void h44NotKept() {
  Scratch s;
  std::string file = s.dir + "/w.bin";
  auto h = readHandle(scripted(answers(quarters)));
  auto asked = std::make_shared<int>(0);
  SdkErrorPtr err;
  {
    Faulted disk(filling(), stuck(asked));
    err = refused([&]() { h.save(file, keepOpts()); });
  }
  expectCode(err, "binary_path_refused");
  expect(!err->resume, "the error carries a token from " + std::to_string(err->resume ? err->resume->offset : 0));
  expect(!h.token(), "the client holds a token for the slot");
  expect(partials(s.dir).empty(), "a partial is left beside the destination");
  expect(!exists(file), "the destination was written");
  expect(0 < *asked, "the partial was never cut back");
}

void h44RestartReleased() {
  Scratch s;
  auto restarted = std::make_shared<std::shared_ptr<ScriptBody>>();
  auto h = readHandle(scripted([restarted](int call, const std::string&, const Value&) {
    if (0 == call) return cutAt(5000);
    Value res = answerOf(200, vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"k2\"") },
      { "content-length", Value(std::to_string(RSIZE)) } }), rfull());
    *restarted = LAST_BODY;
    return res;
  }));
  SdkErrorPtr err;
  {
    Faulted disk(nullptr, stuck(std::make_shared<int>(0)));
    err = refused([&]() { h.save(s.dir + "/g.bin", keepOpts()); });
  }
  expectCode(err, "binary_path_refused");
  expect(2 == CALLS, "not two requests");
  int released = *restarted ? (*restarted)->cancels : 0;
  expect(1 == released, "the restart's answer was let go " + std::to_string(released) + " time(s)");
  expect(partials(s.dir).empty(), "a partial is left beside the destination");
  expect(!h.token(), "the client holds a token for the slot");
}

// H45: a save is committed by its sync and its close.
void h45Commit() {
  std::function<int(int)> failing = [](int) {
    errno = EIO;
    return -1;
  };
  // A close that fails has still let its descriptor go.
  std::function<int(int)> closing = [](int fd) {
    ::close(fd);
    errno = EIO;
    return -1;
  };
  auto check = [](const std::string& call, const SdkErrorPtr& err, const std::string& dir,
                  const std::string& file) {
    expect(err && "binary_path_refused" == err->code, call + ": wanted binary_path_refused, got " +
      (err ? err->code + ": " + err->msg : std::string("none")));
    expect(!exists(file), call + ": the destination was written");
    expect(partials(dir).empty(), call + ": a partial is left beside the destination");
  };
  for (const std::string call : { "sync", "close" }) {
    Scratch s;
    std::string file = s.dir + "/c.bin";
    auto h = readHandle(scripted(answers(quarters)));
    SdkErrorPtr err;
    {
      Faulted disk(nullptr, nullptr, "sync" == call ? failing : nullptr, "close" == call ? closing : nullptr);
      err = refused([&]() { h.save(file); });
    }
    check(call, err, s.dir, file);
  }
  Kept k = kept();
  auto h = readHandle(scripted(answers([]() { return restFrom(5000); })));
  SdkErrorPtr err;
  {
    Faulted disk(nullptr, nullptr, nullptr, closing);
    err = refused([&]() { h.saveResume(k.file, k.token); });
  }
  check("resumed", err, k.dir, k.file);
}
#endif

// A declared megabyte, its first answer broken after CUT bytes, the rest
// answered from where it was asked.
void h23Resumed() {
  std::string whole(DECLARED, '\0');
  for (std::size_t i = 0; i < DECLARED; i++) whole[i] = static_cast<char>((i * 13 + 5) & 255);
  auto h = readHandle(scripted([whole](int call, const std::string&, const Value& def) {
    Value head = vmap({ { "content-type", Value(READ0->media) }, { "etag", Value("\"w1\"") } });
    if (0 == call) {
      map_put(head, "content-length", Value(std::to_string(DECLARED)));
      BODY_FAIL_AT = CUT;
      Value res = answerOf(200, head, whole);
      BODY_FAIL_AT = std::string::npos;
      return res;
    }
    long start = 0;
    std::sscanf(util::headerValue(getp(def, "headers"), "range").c_str(), "bytes=%ld-", &start);
    map_put(head, "content-range", Value("bytes " + std::to_string(start) + "-" +
      std::to_string(DECLARED - 1) + "/" + std::to_string(DECLARED)));
    map_put(head, "content-length", Value(std::to_string(DECLARED - static_cast<std::size_t>(start))));
    return answerOf(206, head, whole.substr(static_cast<std::size_t>(start)));
  }));
  Scratch s;
  h.save(s.dir + "/resumed.bin");
  expect(2 == CALLS, std::to_string(CALLS) + " requests");
  expect(asked(0, "range").empty(), "the first request asked a range");
  long start = 0;
  std::sscanf(asked(1, "range").c_str(), "bytes=%ld-", &start);
  expect(0 < start && start <= static_cast<long>(CUT), "the second request: " + asked(1, "range"));
  expect(readFile(s.dir + "/resumed.bin") == whole, "the resumed file differs");
}


// ---- the resume block (RS1 to RS11, RO1 to RO3) ------------------------------
//
// The listener is a scripted system.fetch that answers one call at a time, as
// it arrives, reading the case's plan in that step: no answer outlives its
// case, so there is no window between cases.

int RES_RAN = 0;
int RES_FAILED = 0;

struct ResumePlan {
  std::vector<std::size_t> cuts;
  int version = 1;
  bool weak = false;
  bool norange = false;
  bool lie = false;
  int retagAfter = -1;
  bool unsized = false;
  long shortRange = 0;
  long starShort = -1;
  bool nodigest = false;
};

ResumePlan RPLAN;

void resumed(const std::string& name, const std::function<void()>& fn) {
  RPLAN = ResumePlan();
  runBlock(RES_RAN, RES_FAILED, "resume", name, fn);
}

std::string versionOf(int v) {
  std::string out(SIZE, '\0');
  for (std::size_t i = 0; i < SIZE; i++) out[i] = static_cast<char>((i * 7 + v * 31) & 255);
  return out;
}

std::string rtag(int v) {
  return (RPLAN.weak ? "W/\"r" : "\"r") + std::to_string(v) + "\"";
}

Value resumeListener(int call, const std::string&, const Value& def) {
  if (0 <= RPLAN.retagAfter && RPLAN.retagAfter < call + 1) RPLAN.version = 2;
  std::string body = versionOf(RPLAN.version);
  Value h = vmap({ { "content-type", Value(READ0->media) }, { "etag", Value(rtag(RPLAN.version)) },
    { "accept-ranges", Value("bytes") } });
  if (!RPLAN.nodigest) map_put(h, "repr-digest", Value(digestField(0, body)));
  std::string range = util::headerValue(getp(def, "headers"), "range");
  std::string ifRange = util::headerValue(getp(def, "headers"), "if-range");
  long a = -1, b = -1;
  int got = std::sscanf(range.c_str(), "bytes=%ld-%ld", &a, &b);
  if (1 == got) b = static_cast<long>(SIZE) - 1;
  bool parsed = 1 <= got && 0 <= a;
  bool honour = parsed && !RPLAN.norange && (ifRange.empty() || ifRange == rtag(RPLAN.version));
  int status = 200;
  std::string part = body;
  bool star = false;
  if (honour || (RPLAN.lie && parsed)) {
    b -= RPLAN.shortRange;
    part = body.substr(static_cast<std::size_t>(a), static_cast<std::size_t>(b - a + 1));
    status = 206;
    star = 0 <= RPLAN.starShort;
    map_put(h, "content-range", Value("bytes " + std::to_string(a) + "-" + std::to_string(b) + "/" +
      (star ? std::string("*") : std::to_string(SIZE))));
    if (star) {
      part = part.substr(0, part.size() - static_cast<std::size_t>(RPLAN.starShort));
      RPLAN.starShort = -1;
    }
  }
  if (!star && !(RPLAN.unsized && 200 == status)) {
    map_put(h, "content-length", Value(std::to_string(part.size())));
  }
  if (!RPLAN.cuts.empty()) {
    BODY_FAIL_AT = RPLAN.cuts.front();
    RPLAN.cuts.erase(RPLAN.cuts.begin());
  }
  Value res = answerOf(status, h, part);
  BODY_FAIL_AT = std::string::npos;
  return res;
}

BinaryHandle listened(const Value& opts = Value::undef()) {
  return readHandle(scripted(resumeListener, opts));
}

Value recorder(std::shared_ptr<std::vector<Value>> seen) {
  return Value(vs::Injector([seen](vs::Injection&, const Value& p, const std::string&, const Value&) -> Value {
    seen->push_back(p);
    return Value::undef();
  }));
}

std::shared_ptr<ProjectNameSDK> resumeOffline(const std::string& seed, const Value& net) {
  Value testopts = vmap({ { "entity", vmap({ { READ0->entity, vmap({ { "p1", params(READ0->point) } }) } }) },
    { "binary", vmap({ { READ0->entity, vmap({ { "p1", vmap({ { keyOf(*READ0), vmap({
      { "data", Value(seed) }, { "type", Value(READ0->media) } }) } }) } }) } }) },
    { "net", net } });
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(ProjectNameSDK::testSDK(testopts,
    sdktest::atPath(vmap({ { "feature", vmap({ { "binary", vmap({ { "active", Value(true) } }) } }) } }))));
  return keep.back();
}

void resumeCases() {
  if (nullptr == READ0) return lacking("resume", NO_READ);
  if (!files()) return;
  if (has("resume")) {
    resumed("a cut body is asked again from where it stopped, If-Range on its validator", []() {
      RPLAN.cuts = { 1000 };
      Scratch s;
      auto seen = std::make_shared<std::vector<Value>>();
      listened().save(s.dir + "/r.bin", Value::undef(), vmap({ { "progress", recorder(seen) } }));
      expect(readFile(s.dir + "/r.bin") == versionOf(1), "the file is not v1");
      expect(2 == CALLS, std::to_string(CALLS) + " requests");
      expect("bytes=1000-69999" == asked(1, "range"), "range " + asked(1, "range"));
      expect("\"r1\"" == asked(1, "if-range"), "if-range " + asked(1, "if-range"));
      Value last = seen->empty() ? Value::undef() : seen->back();
      expect(70000 == getp(last, "count").as_int() && 2 == getp(last, "attempt").as_int() &&
        is_false(getp(last, "restarted")), "the last progress: " + vs::jsonify(last, 0));
      expect(partials(s.dir).empty(), "a partial was left");
    });

    resumed("three cuts at different offsets still make one whole file", []() {
      RPLAN.cuts = { 500, 20000, 9000 };
      Scratch s;
      listened().save(s.dir + "/r.bin");
      expect(readFile(s.dir + "/r.bin") == versionOf(1), "the file is not v1");
      expect(4 == CALLS, std::to_string(CALLS) + " requests");
      expect("bytes=500-69999" == asked(1, "range") && "bytes=20500-69999" == asked(2, "range") &&
        "bytes=29500-69999" == asked(3, "range"), "the ranges asked");
    });

    resumed("a server that ignores the range restarts the file from zero, and says so", []() {
      RPLAN.cuts = { 4000 };
      RPLAN.norange = true;
      Scratch s;
      auto seen = std::make_shared<std::vector<Value>>();
      listened().save(s.dir + "/r.bin", Value::undef(), vmap({ { "progress", recorder(seen) } }));
      expect(readFile(s.dir + "/r.bin") == versionOf(1), "the file is not v1");
      expect(!seen->empty() && is_true(getp(seen->back(), "restarted")), "the last progress did not restart");
    });

    resumed("a file that changes between attempts is never joined: it restarts whole", []() {
      RPLAN.cuts = { 30000 };
      RPLAN.retagAfter = 1;
      Scratch s;
      listened().save(s.dir + "/r.bin");
      expect(readFile(s.dir + "/r.bin") == versionOf(2), "the file is not v2");
      expect("\"r1\"" == asked(1, "if-range"), "if-range " + asked(1, "if-range"));
    });

    resumed("with restart: false a changed file fails binary_changed, and leaves nothing", []() {
      RPLAN.cuts = { 30000 };
      RPLAN.retagAfter = 1;
      Scratch s;
      auto h = listened(vmap({ { "restart", Value(false) } }));
      expectCode(refused([&]() { h.save(s.dir + "/r.bin"); }), "binary_changed");
      expect(entries(s.dir).empty(), "something was left");
    });

    resumed("a server that answers a resume with another version is refused", []() {
      RPLAN.cuts = { 30000 };
      RPLAN.retagAfter = 1;
      RPLAN.lie = true;
      Scratch s;
      auto h = listened();
      expectCode(refused([&]() { h.save(s.dir + "/r.bin"); }), "binary_truncated");
      expect(entries(s.dir).empty(), "something was left");
    });

    resumed("a cut body of no declared length takes its length from the resume", []() {
      RPLAN.cuts = { 1000 };
      RPLAN.unsized = true;
      Scratch s;
      auto seen = std::make_shared<std::vector<Value>>();
      listened().save(s.dir + "/r.bin", Value::undef(), vmap({ { "progress", recorder(seen) } }));
      expect(readFile(s.dir + "/r.bin") == versionOf(1), "the file is not v1");
      expect("bytes=1000-" == asked(1, "range"), "range " + asked(1, "range"));
      Value last = seen->empty() ? Value::undef() : seen->back();
      expect(getp(last, "total").is_number() && static_cast<long long>(SIZE) == getp(last, "total").as_int(),
        "the last progress: " + vs::jsonify(last, 0));
    });

    resumed("a resume of no declared length that stops short of the file is refused", []() {
      RPLAN.cuts = { 1000 };
      RPLAN.unsized = true;
      RPLAN.shortRange = 100;
      RPLAN.nodigest = true;
      Scratch s;
      auto h = listened();
      expectCode(refused([&]() { h.save(s.dir + "/r.bin"); }), "binary_truncated");
      expect(entries(s.dir).empty(), "something was left");
    });

    resumed("a resume of unknown total is held to its own range, and asked again", []() {
      RPLAN.cuts = { 1000 };
      RPLAN.unsized = true;
      RPLAN.starShort = 2000;
      RPLAN.nodigest = true;
      Scratch s;
      listened().save(s.dir + "/r.bin");
      expect(readFile(s.dir + "/r.bin") == versionOf(1), "the file is not v1");
      std::string again = "bytes=" + std::to_string(SIZE - 2000) + "-" + std::to_string(SIZE - 1);
      expect(3 == CALLS && "bytes=1000-" == asked(1, "range") && again == asked(2, "range"),
        std::to_string(CALLS) + " requests, ranges " + asked(1, "range") + " " + asked(2, "range"));
    });

    resumed("a weak validator means no resume: one request, and the failure is final", []() {
      RPLAN.cuts = { 1000 };
      RPLAN.weak = true;
      Scratch s;
      auto h = listened();
      expect(nullptr != refused([&]() { h.save(s.dir + "/r.bin", keepOpts()); }), "it did not fail");
      expect(1 == CALLS, std::to_string(CALLS) + " requests");
      expect(entries(s.dir).empty(), "something was left");
      expect(!h.token(), "a token was kept");
    });

    resumed("the attempts option bounds the loop", []() {
      RPLAN.cuts = { 100, 100, 100, 100 };
      Scratch s;
      auto h = listened(vmap({ { "attempts", Value(3) } }));
      expect(nullptr != refused([&]() { h.save(s.dir + "/r.bin"); }), "it did not fail");
      expect(3 == CALLS, std::to_string(CALLS) + " requests");
      expect(entries(s.dir).empty(), "something was left");
    });

    if (has("digest")) {
      resumed("the digest is verified over the whole resumed file", []() {
        RPLAN.cuts = { 33333 };
        Scratch s;
        auto h = listened();
        h.save(s.dir + "/r.bin");
        auto info = h.info();
        expect(info && "sha-256" == info->digest && info->verified, "the digest was not verified");
      });
    }

    resumed("a kept partial resumes in another client from its token", []() {
      RPLAN.cuts = { 5000 };
      Scratch s;
      std::string file = s.dir + "/r.bin";
      auto first = listened(vmap({ { "attempts", Value(1) } }));
      expect(nullptr != refused([&]() { first.save(file, keepOpts()); }), "it did not fail");
      std::optional<BinaryResumeToken> token = first.token();
      expect(token && 5000 == token->offset && 70000 == token->size && "\"r1\"" == token->etag,
        "the token: " + (token ? token->json() : std::string("none")));
      expect(!contains(token->json(), s.dir), "the token names a path");
      expect(1 == partials(s.dir).size(), "no single partial");

      auto other = listened();
      BinaryResumeToken slot = *token, early = *token, weak = *token, away = *token;
      slot.slot = "other";
      early.offset = 4000;
      weak.etag = "W/\"r1\"";
      away.part = "../x.part";
      expectCode(refused([&]() { other.save(file, vmap({ { "resume", slot.toValue() } })); }),
        "binary_resume_invalid");
      for (const auto& bad : { early, weak, away }) {
        expectCode(refused([&]() { other.saveResume(file, bad); }), "binary_resume_invalid");
      }
      expect(0 == CALLS, "a bad token made a request");
      other.save(file, vmap({ { "resume", BinaryResumeToken::parse(token->json())->toValue() } }));
      expect(readFile(file) == versionOf(1), "the file is not v1");
      expect("bytes=5000-69999" == asked(0, "range") && "\"r1\"" == asked(0, "if-range"),
        "the resume asked " + asked(0, "range") + " if-range " + asked(0, "if-range"));
      expect(partials(s.dir).empty(), "a partial was left");
    });

    if (has("stream")) {
      resumed("stream() is not resumed: a cut stream fails once", []() {
        RPLAN.cuts = { 1000 };
        auto rs = listened().stream();
        expect(nullptr != refused([&]() { while (!rs->next().empty()) {} }), "the stream did not fail");
        expect(1 == CALLS, std::to_string(CALLS) + " requests");
      });
    }

    // The same loop against the store and its simulated faults: no listener.
    std::string seed = versionOf(3);
    resumed("offline: a cut in the store's answer is resumed to the whole file", [seed]() {
      auto h = readHandle(resumeOffline(seed, vmap({ { "body", vmap({ { "cut",
        vmap({ { "after", Value(12345) }, { "times", Value(2) } }) } }) } })));
      Scratch s;
      h.save(s.dir + "/r.bin");
      expect(readFile(s.dir + "/r.bin") == seed, "the file is not the seed");
      if (has("digest")) expect(h.info()->verified, "the digest was not verified");
    });

    if (has("digest")) {
      resumed("offline: a corrupt byte fails the digest, and nothing is kept", [seed]() {
        auto h = readHandle(resumeOffline(seed, vmap({ { "body", vmap({ { "corrupt",
          vmap({ { "at", Value(777) } }) } }) } })));
        Scratch s;
        expectCode(refused([&]() { h.save(s.dir + "/r.bin", keepOpts()); }), "binary_digest_mismatch");
        expect(entries(s.dir).empty(), "something was left");
      });
    }

    resumed("offline: a stall shorter than the idle limit is waited through", [seed]() {
      auto slept = std::make_shared<std::vector<int64_t>>();
      Value sleep = Value(vs::Injector([slept](vs::Injection&, const Value& args, const std::string&,
                                               const Value&) -> Value {
        slept->push_back(vs::getelem(args, Value(int64_t(0))).as_int());
        return Value::undef();
      }));
      auto h = readHandle(resumeOffline(seed, vmap({ { "sleep", sleep }, { "body", vmap({ { "stall",
        vmap({ { "after", Value(100) }, { "ms", Value(5) } }) } }) } })));
      Scratch s;
      h.save(s.dir + "/r.bin");
      expect(readFile(s.dir + "/r.bin") == seed, "the file is not the seed");
      expect((std::vector<int64_t>{ 5 }) == *slept, "the stall did not sleep 5 ms once");
    });
  } else {
    resumed("without the resume plugin a cut save fails once, and a token is refused", []() {
      RPLAN.cuts = { 1000 };
      Scratch s;
      auto h = listened();
      expect(nullptr != refused([&]() { h.save(s.dir + "/r.bin", keepOpts()); }), "it did not fail");
      expect(1 == CALLS, std::to_string(CALLS) + " requests");
      expect(entries(s.dir).empty(), "something was left");
      SdkErrorPtr err = refused([&]() {
        h.save(s.dir + "/r.bin", vmap({ { "resume", vmap({ { "binary$", Value("resume") } }) } }));
      });
      expectCode(err, "binary_feature_inactive");
      expect(contains(err->msg, "resume plugin"), err->msg);
    });
  }
  std::cout << "binary: resume ran " << RES_RAN << " case(s), " << RES_FAILED << " failed\n";
}

// ---- the arguments block -----------------------------------------------------
//
// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them.

int ARG_RAN = 0;
int ARG_FAILED = 0;

const std::vector<std::string> KINDS = { "query", "header", "cookie" };

struct Arg {
  std::string kind;
  std::string name;
  std::string wire;
  Value value;
  bool needed;

  bool same(const Arg& other) const { return kind == other.kind && name == other.name && wire == other.wire; }
};

using Args = std::vector<Arg>;
using Carried = std::vector<std::string>;

std::vector<Value> everyArg(const Value& point) {
  std::vector<Value> out;
  for (const std::string kind : { "params", "query", "header", "cookie" }) {
    for (const auto& arg : declared(point, kind)) out.push_back(arg);
  }
  return out;
}

bool selects(const Value& point, const std::string& name) {
  std::vector<Value> exist = listed(getp(getp(point, "select"), "exist"));
  return std::any_of(exist.begin(), exist.end(), [&](const Value& one) { return name == as_str(one); });
}

// A value of its own for the nth argument, where its type is a plain one.
std::optional<Value> plainValue(const Value& arg, std::size_t n) {
  std::string type;
  for (char c : as_str(getp(arg, "type"))) {
    if ('A' <= c && c <= 'Z') type += c;
  }
  if ("STRING" == type || "ANY" == type) return Value("a" + std::to_string(n));
  if ("INTEGER" == type || "NUMBER" == type) return Value(static_cast<int64_t>(10 + n));
  if ("BOOLEAN" == type) return Value(true);
  return std::nullopt;
}

// The arguments an endpoint takes outside its path that hold one plain value,
// each by a name no other one has.
Args slotArgs(const Value& point) {
  Args out;
  const std::vector<Value> every = everyArg(point);
  for (const auto& kind : KINDS) {
    for (const auto& arg : declared(point, kind)) {
      std::string name = nameOf(arg);
      std::string wire = wireOf(arg);
      std::optional<Value> value = plainValue(arg, out.size());
      auto named = std::count_if(every.begin(), every.end(), [&](const Value& one) { return name == nameOf(one); });
      if (!value || 1 != named || ("header" == kind && 0 < setHeaders().count(lower(wire)))) continue;
      out.push_back({ kind, name, wire, *value, selects(point, name) });
    }
  }
  return out;
}

template <typename F>
Args only(const Args& args, F when) {
  Args out;
  std::copy_if(args.begin(), args.end(), std::back_inserter(out), when);
  return out;
}

Args changed(Args args, const std::vector<std::string>& kinds = KINDS) {
  for (auto& arg : args) {
    if (kinds.end() == std::find(kinds.begin(), kinds.end(), arg.kind)) continue;
    if (arg.value.is_string()) arg.value = Value(arg.value.as_string() + "x");
    else if (arg.value.is_int()) arg.value = Value(arg.value.as_int() + 100);
  }
  return args;
}

Value naming(Value out, const Args& args) {
  for (const auto& arg : args) map_put(out, arg.name, arg.value);
  return out;
}

std::string cased(const std::string& kind, const std::string& name) { return "header" == kind ? lower(name) : name; }

std::string unescaped(const std::string& text) {
  std::string out;
  for (std::size_t i = 0; i < text.size(); i++) {
    bool coded = '%' == text[i] && i + 2 < text.size();
    out += coded ? static_cast<char>(std::stoi(text.substr(i + 1, 2), nullptr, 16)) : text[i];
    if (coded) i += 2;
  }
  return out;
}

// What a request carries under any name of these arguments, and what it is to.
Carried carried(const std::string& url, const Value& def, const Args& args) {
  Carried out;
  auto note = [&](const std::string& kind, const std::string& name, const std::string& value) {
    std::string key = cased(kind, name);
    if ("header" == kind && 0 < setHeaders().count(key)) return;
    if (std::any_of(args.begin(), args.end(), [&](const Arg& arg) {
          return key == cased(kind, arg.name) || key == cased(kind, arg.wire);
        })) {
      out.push_back(kind + " " + key + "=" + value);
    }
  };
  auto pairs = [&](const std::string& kind, const std::string& text, char sep) {
    std::istringstream in(text);
    for (std::string pair; std::getline(in, pair, sep);) {
      pair.erase(0, pair.find_first_not_of(' '));
      std::size_t eq = pair.find('=');
      if (std::string::npos != eq) note(kind, unescaped(pair.substr(0, eq)), unescaped(pair.substr(eq + 1)));
    }
  };
  Value headers = getp(def, "headers");
  for (const auto& name : sortedKeys(headers)) note("header", name, util::itemText(getp(headers, name)));
  std::size_t query = url.find('?');
  if (std::string::npos != query) pairs("query", url.substr(query + 1), '&');
  pairs("cookie", util::headerValue(headers, "cookie"), ';');
  std::sort(out.begin(), out.end());
  return out;
}

Carried expected(const Args& args) {
  Carried out;
  for (const auto& arg : args) {
    out.push_back(arg.kind + " " + cased(arg.kind, arg.wire) + "=" + util::itemText(arg.value));
  }
  std::sort(out.begin(), out.end());
  return out;
}

std::string shown(const std::vector<Carried>& all) {
  std::string out;
  for (const auto& one : all) {
    out += "[";
    for (const auto& text : one) out += " " + text;
    out += " ]";
  }
  return all.empty() ? "nothing" : out;
}

void expectSame(const std::vector<Carried>& got, const std::vector<Carried>& want) {
  expect(got == want, "the requests carried " + shown(got) + ", not " + shown(want));
}

// What each request to the scripted transport carried of these arguments.
void expectSent(const Args& args, const std::vector<Args>& each) {
  std::vector<Carried> got, want;
  for (std::size_t i = 0; i < CALL_URL.size(); i++) got.push_back(carried(CALL_URL[i], CALL_DEF[i], args));
  for (const auto& one : each) want.push_back(expected(one));
  expectSame(got, want);
}

const std::string& argFile() {
  static const std::string file = "FILE-" + std::string(995, 'z');
  return file;
}

// A read is cut short once at `cut`, or answered by a record.
struct ArgOptions {
  Value binary = Value::undef();
  Value sdkopts = Value::undef();
  std::size_t cut = std::string::npos;
  bool record = false;
};

// A slot's handle on an entity that holds this match alone.
struct ArgCall {
  bool reads;
  SdkEntityPtr ent;
  BinaryHandle h;

  void send(const Value& ctrl = Value::undef()) {
    if (reads) h.bytes(Value::undef(), ctrl);
    else h.put(binary::bytes(argFile()), Value::undef(), ctrl);
  }
};

ArgCall argCall(const Slot& s, const Value& match, const ArgOptions& o = ArgOptions()) {
  bool reads = "load" == s.op;
  bool record = o.record || !reads;
  auto cut = std::make_shared<std::size_t>(o.cut);
  auto sdk = scripted([=](int, const std::string&, const Value& def) {
    drained(getp(def, "body"));
    if (record) {
      Value out = answerOf(200, vmap({ { "content-type", Value("application/json") } }), "{\"id\":\"p1\"}");
      map_put(out, "json", json_thunk(vmap({ { "id", Value("p1") } })));
      return out;
    }
    unsigned long start = 0;
    unsigned long end = argFile().size() - 1;
    std::string range = util::headerValue(getp(def, "headers"), "range");
    bool ranged = 2 == std::sscanf(range.c_str(), "bytes=%lu-%lu", &start, &end);
    std::string part = argFile().substr(start, end - start + 1);
    Value h = vmap({ { "content-type", Value(s.media) }, { "etag", Value(ETAG) },
      { "content-length", Value(std::to_string(part.size())) } });
    if (ranged) {
      map_put(h, "content-range", Value("bytes " + std::to_string(start) + "-" + std::to_string(end) + "/" +
        std::to_string(argFile().size())));
    }
    Value out = answerOf(ranged ? 206 : 200, h, part.substr(0, *cut));
    *cut = std::string::npos;
    return out;
  }, o.binary, o.sdkopts);
  SdkEntityPtr ent = sdk->entityByName(s.entity);
  ent->match(match);
  return { reads, ent, binaryHandle(ent, s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot)) };
}

void argumentCases(const Slot& s) {
  const Args args = slotArgs(s.point);
  const std::vector<Value> points = pointsOf(s.entity, s.op);
  auto action = [](const Value& point) { return as_str(getp(getp(point, "select"), "$action")); };
  if (args.empty() ||
      1 != std::count_if(points.begin(), points.end(), [&](const Value& p) { return s.slot == action(p); })) {
    return;
  }

  bool reads = "load" == s.op;
  const Args needed = only(args, [](const Arg& arg) { return arg.needed; });
  // The client's params are strings and numbers.
  const Args query = only(args, [](const Arg& arg) { return "query" == arg.kind && !arg.value.is_bool(); });
  const Args headers = only(args, [](const Arg& arg) { return "header" == arg.kind; });
  auto matching = [&](const Args& given) { return naming(held(s), given); };
  auto lacking = [&](const Args& gone) {
    Value out = matching(args);
    for (const auto& arg : gone) map_remove(out, arg.name);
    return out;
  };
  auto add = [&](bool when, const std::string& name, const std::function<void()>& fn) {
    std::string slot = s.slot.empty() ? "(unnamed)" : s.slot;
    if (when) runBlock(ARG_RAN, ARG_FAILED, "arguments", s.entity + "." + s.op + ":" + slot + ": " + name, fn);
  };

  add(true, "each argument the match holds is sent once, by its own name", [&]() {
    ArgCall call = argCall(s, matching(args));
    std::vector<Args> want = { args };
    call.send();
    if (reads) {
      call.h.bytes(vmap({ { "range", vmap({ { "start", Value(0) }, { "length", Value(5) } }) } }));
      want.push_back(args);
    }
    if (reads && has("stream")) {
      auto rs = call.h.stream();
      while (!rs->next().empty()) {}
      want.push_back(args);
    }
    expectSent(args, want);
  });

  add(true, "an argument the match leaves out is not sent", [&]() {
    argCall(s, matching(needed)).send();
    expectSent(args, { needed });
  });

  std::set<std::string> names;
  for (const auto& arg : everyArg(s.point)) names.insert(nameOf(arg));
  const Args renamed = only(args, [&](const Arg& arg) { return 0 == names.count(arg.wire); });
  add(!renamed.empty(), "the match may hold an argument by the name it is sent under", [&]() {
    Value match = lacking(renamed);
    for (const auto& arg : renamed) map_put(match, arg.wire, arg.value);
    argCall(s, match).send();
    expectSent(args, { args });
  });

  add(true, "a call leaves the match as it was, and the next one sends what it then holds", [&]() {
    ArgCall call = argCall(s, matching(args));
    call.send();
    call.send();
    expect(matching(args) == call.ent->match(), "a call changed the match: " + vs::jsonify(call.ent->match(), 0));
    call.ent->match(matching(changed(args)));
    call.send();
    expectSent(args, { args, args, changed(args) });
  });

  add(!headers.empty(), "a header the call passes itself is sent instead", [&]() {
    Args want = args;
    for (auto& arg : want) {
      if (arg.same(headers[0])) arg.value = Value("own");
    }
    argCall(s, matching(args)).send(vmap({ { "headers", vmap({ { headers[0].wire, Value("own") } }) } }));
    expectSent(args, { want });
  });

  add(!query.empty(), "the match comes before the client's params, which give what it lacks", [&]() {
    ArgOptions o;
    o.sdkopts = vmap({ { "params", naming(vmap(), changed(query)) } });
    ArgCall call = argCall(s, matching(args), o);
    call.send();
    call.ent->match(lacking(query));
    call.send();
    expectSent(args, { args, changed(args, { "query" }) });
  });

  // An operation's only endpoint is taken whatever the match lacks.
  add(!needed.empty() && !s.slot.empty() && 1 < points.size(),
    "a required argument the match lacks stops the call before a request", [&]() {
      ArgCall call = argCall(s, lacking({ needed.back() }));
      expectCode(refused([&]() { call.send(); }), "point_no_match");
      expectSent(args, {});
    });

  Value load = Value::undef();
  for (const auto& point : pointsOf(s.entity, "load")) {
    if (load.is_undef() && action(point).empty() && !is_true(getp(getp(point, "response"), "binary"))) load = point;
  }
  const Args shared = only(args, [&](const Arg& arg) {
    std::vector<Value> its = declared(load, arg.kind);
    return !selects(load, arg.name) &&
      std::any_of(its.begin(), its.end(), [&](const Value& one) { return arg.name == nameOf(one); });
  });
  add(!shared.empty(), "the entity's own load takes them from its call alone", [&]() {
    ArgOptions o;
    o.record = true;
    ArgCall call = argCall(s, matching(args), o);
    call.ent->load(params(load), Value::undef());
    call.ent->load(naming(params(load), shared), Value::undef());
    expectSent(shared, { {}, shared });
  });

  // What every call gives, each a value of its type where that is a plain one.
  Value given = held(s);
  bool plain = true;
  for (const auto& arg : everyArg(s.point)) {
    if (getp(given, nameOf(arg)).is_undef()) continue;
    std::optional<Value> value = plainValue(arg, 0);
    if (value) map_put(given, nameOf(arg), *value);
    plain = plain && value;
  }
  add(plain && featured("validate"), "validate passes what the match holds, strict or not", [&]() {
    for (bool strict : { false, true }) {
      Value match = held(s);
      for (const auto& kv : *given.as_map()) map_put(match, kv.first, kv.second);
      naming(match, args);
      ArgOptions o;
      o.sdkopts = vmap({ { "feature", vmap({ { "binary", vmap({ { "active", Value(true) } }) },
        { "validate", vmap({ { "active", Value(true) }, { "strict", Value(strict) } }) } }) } });
      argCall(s, match, o).send();
      expectSent(args, { args });
    }
  });

  add(reads && files() && has("resume"),
    "a save that is resumed sends them on each request, from a kept token too", [&]() {
      Scratch d;
      std::string file = d.dir + "/args.bin";
      ArgOptions o;
      o.cut = 400;
      argCall(s, matching(args), o).h.save(file);
      expect(argFile() == readFile(file), "the saved file is not whole");
      expectSent(args, { args, args });

      std::filesystem::remove(file);
      o.binary = vmap({ { "attempts", Value(1) } });
      ArgCall first = argCall(s, matching(args), o);
      SdkErrorPtr err = refused([&]() { first.h.save(file, keepOpts()); });
      expect(err && err->resume, "the error has no token: " + said(err));
      argCall(s, matching(args)).h.saveResume(file, *err->resume);
      expect(argFile() == readFile(file), "the resumed file is not whole");
      expectSent(args, { args });
    });
}

// ---- the session block (upload sessions, both dialects) ----------------------
//
// This SDK ships no transport: the session listener is a scripted
// system.fetch that keeps each upload in this process and answers one call at
// a time, reading the case's fault as the call arrives, so no answer outlives
// its case and there is no window between cases. Where the reference cuts a
// socket, the fetch reads part of the append's body and then fails.

int SES_RAN = 0;
int SES_FAILED = 0;

constexpr std::size_t SESSION_SIZE = 5000;

std::string sessionContent(int seed) {
  std::string buf(SESSION_SIZE, '\0');
  for (std::size_t i = 0; i < SESSION_SIZE; i++) buf[i] = static_cast<char>((i * 13 + seed) & 255);
  return buf;
}

struct SessionRef {
  std::string entity;
  std::string path;
  std::string dialect;
};

std::vector<SessionRef> FOUND;

void findSessions() {
  auto probe = client();
  Value entities = getp(sharedConfig(), "entity");
  for (const auto& ename : sortedKeys(entities)) {
    SdkEntityPtr e = probe->entityByName(ename);
    BinarySessionEntity* s = e ? binarySessionOf(e.get()) : nullptr;
    Value points = getp(getp(getp(getp(entities, ename), "op"), "create"), "points");
    if (nullptr == s || !points.is_list() || points.as_list()->empty()) continue;
    FOUND.push_back({ ename, urlOf((*points.as_list())[0]), s->sessionDef().dialect });
  }
}

BinarySessionEntity* sess(const SdkEntityPtr& e) {
  BinarySessionEntity* s = binarySessionOf(e.get());
  if (nullptr == s) throw Fail{ "not a session entity" };
  return s;
}

std::string pluginOf(const SessionRef& ref) { return "tus" == ref.dialect ? "session-tus" : "session-rufh"; }

std::shared_ptr<ProjectNameSDK> sessionClient(const std::string& base, Value fetch,
                                              const Value& binary = Value::undef()) {
  Value opts = vmap({ { "active", Value(true) } });
  if (binary.is_map()) {
    for (const auto& kv : *binary.as_map()) map_put(opts, kv.first, kv.second);
  }
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({ { "base", Value(base) },
    { "auth", vmap({ { "active", Value(false) } }) }, { "system", vmap({ { "fetch", fetch } }) }, { "feature", vmap({ { "binary", opts } }) } }))));
  return keep.back();
}

Value fetchOf(std::function<Value(const std::string&, const Value&)> fn) {
  return Value(vs::Injector([fn](vs::Injection&, const Value& args, const std::string&, const Value&) -> Value {
    return fn(as_str(vs::getelem(args, Value(int64_t(0)))), vs::getelem(args, Value(int64_t(1))));
  }));
}

struct Req {
  std::string method;
  std::string path;
  std::map<std::string, std::string> headers;
  Value body;
};

Req reqOf(const std::string& url, const Value& def) {
  Req r;
  r.method = as_str(getp(def, "method"));
  std::size_t scheme = url.find("://");
  std::size_t slash = url.find('/', std::string::npos == scheme ? 0 : scheme + 3);
  r.path = std::string::npos == slash ? "/" : url.substr(slash);
  r.path = r.path.substr(0, r.path.find('?'));
  Value headers = getp(def, "headers");
  if (headers.is_map()) {
    for (const auto& kv : *headers.as_map()) r.headers[lower(kv.first)] = util::itemText(kv.second);
  }
  r.body = mapget(def, "body");
  return r;
}

std::string hdr(const Req& r, const std::string& name) {
  auto it = r.headers.find(name);
  return r.headers.end() == it ? std::string() : it->second;
}

// A body's first `limit` bytes as a transport reads them; a source's failure
// is the transport's, and goes on up.
std::string bodyOf(const Value& body, std::size_t limit = std::string::npos) {
  if (body.is_string()) return body.as_string();
  std::string out;
  while (body.is_injector() && out.size() < limit) {
    vs::Injection inj(Value::undef(), Value::undef());
    Value chunk = body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
    if (!chunk.is_string() || chunk.as_string().empty()) break;
    out += chunk.as_string();
  }
  return out;
}

std::string lastSegment(const std::string& path) {
  std::size_t at = path.rfind('/');
  return std::string::npos == at ? path : path.substr(at + 1);
}

Value said(int status, Value headers, const Value& body = Value::undef()) {
  Value out = vmap({ { "status", Value(status) }, { "statusText", Value(std::to_string(status)) },
    { "headers", headers }, { "json", json_thunk(body) } });
  if (!body.is_undef()) map_put(out, "body", Value(vs::jsonify(body, 0)));
  return out;
}

SdkErrorPtr hangup() {
  return std::make_shared<SdkError>("request_failed", "socket hang up", nullptr);
}

// ---- the listener: every session of both dialects, by path ----

struct Upload {
  int64_t size = 0;
  std::string bytes;
  std::string dialect;
  std::string location;
};

struct Patch {
  std::map<std::string, std::string> headers;
  std::size_t length;
};

std::map<std::string, Upload> KEPT;
std::string SFAULT;
std::vector<Patch> PATCHES;
int OFFSET_READS = 0;
const std::string SESSION_BASE = "http://127.0.0.1:1";
const std::string ELSEWHERE = "http://localhost:9";
const std::string SESSION_SIGNED = "q8Zt4LmW2xYb";

Value sessionListener(const std::string& url, const Value& def) {
  Req r = reqOf(url, def);
  std::string dialect;
  for (const auto& f : FOUND) {
    if (0 == r.path.compare(0, f.path.size(), f.path)) dialect = f.dialect;
  }
  auto own = [&]() {
    Value h = vmap({ { "content-type", Value("application/json") } });
    if ("tus" == dialect) map_put(h, "tus-resumable", Value("1.0.0"));
    return h;
  };
  if ("POST" == r.method) {
    Value spec = vs::parse_json(bodyOf(r.body));
    std::string id = "s" + std::to_string(KEPT.size());
    std::string location = r.path + "/" + id;
    if ("elsewhere" == SFAULT) location = ELSEWHERE + location + "?signature=" + SESSION_SIGNED;
    int64_t size = getp(spec, "size").is_number() ? static_cast<int64_t>(getp(spec, "size").as_double()) : 0;
    KEPT[id] = Upload{ size, std::string(), dialect, location };
    Value h = own();
    map_put(h, "location", Value(location));
    return said(201, h, vmap({ { "id", Value(id) }, { "size", Value(size) }, { "offset", Value(0) } }));
  }
  std::string id = lastSegment(r.path);
  auto it = KEPT.find(id);
  if (KEPT.end() == it || "expire" == SFAULT || ("lapse" == SFAULT && "PATCH" == r.method)) {
    return said(404, vmap({ { "content-type", Value("application/json") } }), vmap({ { "error", Value("gone") } }));
  }
  Upload& k = it->second;
  int64_t held = static_cast<int64_t>(k.bytes.size());
  if ("GET" == r.method) {
    OFFSET_READS++;
    Value h = own();
    if ("ietf" == k.dialect) map_put(h, "upload-offset", Value(std::to_string(held)));
    if ("limit" == SFAULT) map_put(h, "upload-limit", Value("max-append-size=1024"));
    return said(200, h, vmap({ { "id", Value(id) }, { "size", Value(k.size) }, { "offset", Value(held) } }));
  }
  if ("DELETE" == r.method) {
    KEPT.erase(it);
    return said(204, own());
  }
  if ("drop" == SFAULT) {
    SFAULT = "";
    std::string part = bodyOf(r.body, 1000);
    k.bytes += part.substr(0, 600);
    throw hangup();
  }
  std::string body = bodyOf(r.body);
  PATCHES.push_back({ r.headers, body.size() });
  std::string type = hdr(r, "content-type");
  int64_t offset = util::digitsOf(hdr(r, "upload-offset"));
  if ("tus" == k.dialect && ("1.0.0" != hdr(r, "tus-resumable") || "application/offset+octet-stream" != type)) {
    return said(412, own());
  }
  if ("ietf" == k.dialect && ("11" != hdr(r, "upload-draft-interop-version") ||
      "application/partial-upload" != type)) {
    return said(400, vmap());
  }
  if ("advance" == SFAULT) {
    SFAULT = "";
    k.bytes += body.substr(0, 100);
  }
  if (offset != static_cast<int64_t>(k.bytes.size())) {
    Value h = own();
    map_put(h, "upload-offset", Value(std::to_string(k.bytes.size())));
    if ("ietf" == k.dialect) map_put(h, "upload-complete", Value("?0"));
    return said(409, h);
  }
  k.bytes += body;
  bool complete = static_cast<int64_t>(k.bytes.size()) == k.size;
  if ("ietf" == k.dialect && complete != ("?1" == hdr(r, "upload-complete"))) return said(400, vmap());
  Value h = own();
  map_put(h, "upload-offset", Value(std::to_string(k.bytes.size())));
  if ("ietf" == k.dialect) map_put(h, "upload-complete", Value(complete ? "?1" : "?0"));
  return said(204, h);
}

std::shared_ptr<ProjectNameSDK> listening(const Value& binary = Value::undef()) {
  return sessionClient(SESSION_BASE, fetchOf(sessionListener), binary);
}

Value chunked(int64_t chunk, int64_t attempts = 0) {
  Value s = vmap({ { "chunk", Value(chunk) } });
  if (0 < attempts) map_put(s, "attempts", Value(attempts));
  return vmap({ { "session", s } });
}

// The server a session entity's operations declare, for a client without a base.
const std::string FILES = "http://files.local";

// A client on a config of its own, whose every operation of this entity
// declares the server: the generated config is one for every client.
std::shared_ptr<ProjectNameSDK> unbased(const SessionRef& ref) {
  auto sdk = sessionClient("", fetchOf(sessionListener), chunked(2000, 1));
  const CtxPtr rootctx = sdk->getRootCtx();
  Value config = util::copied(rootctx->config);
  Value entities = util::copied(getp(config, "entity"));
  Value entity = vs::clone(getp(entities, ref.entity));
  for (const auto& op : *getp(entity, "op").as_map()) {
    for (const auto& point : listed(getp(op.second, "points"))) {
      map_put(point, "servers", vlist({ vmap({ { "url", Value(FILES) } }) }));
    }
  }
  map_put(entities, ref.entity, entity);
  map_put(config, "entity", entities);
  rootctx->config = config;
  return sdk;
}

SdkEntityPtr opened(const std::shared_ptr<ProjectNameSDK>& sdk, const SessionRef& ref,
                    int64_t size = SESSION_SIZE) {
  SdkEntityPtr ent = sdk->entityByName(ref.entity);
  ent->create(vmap({ { "size", Value(size) } }), Value::undef());
  return ent;
}

// A client of a session masks its URL in every form that says where it is.
void masksSession(const std::shared_ptr<ProjectNameSDK>& sdk, const std::string& url) {
  for (const std::string& form : { url, url.substr(std::string("http://").size()),
                                   "signature=" + SESSION_SIGNED, SESSION_SIGNED }) {
    expect(Value("[redacted]") == util::clean(sdk->rootctx, Value(form)), "a client shows " + form);
  }
}

std::string storedOf(const SdkEntityPtr& ent) {
  auto it = KEPT.find(as_str(getp(ent->data(), "id")));
  return KEPT.end() == it ? std::string("(none)") : it->second.bytes;
}

// A stream source of the content in 500-byte chunks.
BinarySource streamOf(const std::shared_ptr<ProjectNameSDK>& sdk, const std::string& content,
                      int64_t size, std::shared_ptr<std::size_t> given = nullptr) {
  if (!given) given = std::make_shared<std::size_t>(0);
  return binary::stream(*sdk, [content, given]() -> std::optional<std::string> {
    if (content.size() <= *given) return std::nullopt;
    std::string chunk = content.substr(*given, 500);
    *given += chunk.size();
    return chunk;
  }, size);
}

Value progressOf(std::shared_ptr<std::vector<Value>> seen, bool fails = false) {
  return Value(vs::Injector([seen, fails](vs::Injection&, const Value& p, const std::string&, const Value&) -> Value {
    seen->push_back(p);
    if (fails) throw std::runtime_error("caller bug");
    return Value::undef();
  }));
}

// ---- the scripted server: one upload, each case's script answering first ----

struct Scripted {
  std::string dialect;
  int64_t size = 0;
  std::string bytes;
  int patches = 0;
  int reads = 0;
  bool created = false;
  bool complete = false;
  std::string location;
  std::string asked;
  std::vector<std::string> puts;
  std::function<std::optional<Value>(Scripted&)> read;
  std::function<std::optional<Value>(Scripted&, int64_t offset, const std::string& body, bool last)> append;

  Value own(Value extra = vmap()) const {
    Value h = vmap({ { "content-type", Value("application/json") } });
    if ("tus" == dialect) map_put(h, "tus-resumable", Value("1.0.0"));
    for (const auto& kv : *extra.as_map()) map_put(h, kv.first, kv.second);
    return h;
  }

  Value done(bool flag) const {
    return "ietf" == dialect ? vmap({ { "upload-complete", Value(flag ? "?1" : "?0") } }) : vmap();
  }

  Value offsetHeaders(Value extra = vmap()) const {
    Value h = done(complete);
    map_put(h, "upload-offset", Value(std::to_string(bytes.size())));
    for (const auto& kv : *extra.as_map()) map_put(h, kv.first, kv.second);
    return own(h);
  }

  Value record() const {
    return vmap({ { "id", Value("s1") }, { "size", Value(size) },
      { "offset", Value(static_cast<int64_t>(bytes.size())) } });
  }
};
using ScriptedPtr = std::shared_ptr<Scripted>;

ScriptedPtr scriptedSession(const SessionRef& ref) {
  auto s = std::make_shared<Scripted>();
  s->dialect = ref.dialect;
  return s;
}

Value scriptedFetch(const ScriptedPtr& s) {
  return fetchOf([s](const std::string& url, const Value& def) -> Value {
    Req r = reqOf(url, def);
    std::string body = bodyOf(r.body);
    if ("POST" == r.method) {
      Value spec = vs::parse_json(body);
      s->size = getp(spec, "size").is_number() ? static_cast<int64_t>(getp(spec, "size").as_double()) : 0;
      s->created = true;
      s->complete = "tus" == s->dialect && 0 == s->size;
      s->asked = url;
      std::string location = s->location.empty() ? r.path + "/s1" : s->location;
      return said(201, s->own(vmap({ { "location", Value(location) } })), s->record());
    }
    if ("GET" == r.method) {
      s->reads++;
      if (s->read) {
        if (std::optional<Value> told = s->read(*s)) return *told;
      }
      return said(200, s->offsetHeaders(), s->record());
    }
    s->patches++;
    s->puts.push_back(hdr(r, "upload-complete"));
    int64_t offset = util::digitsOf(hdr(r, "upload-offset"));
    bool last = "?1" == hdr(r, "upload-complete");
    if (s->append) {
      if (std::optional<Value> told = s->append(*s, offset, body, last)) return *told;
    }
    if (offset != static_cast<int64_t>(s->bytes.size())) return said(409, s->offsetHeaders());
    s->bytes += body;
    s->complete = static_cast<int64_t>(s->bytes.size()) == s->size && ("tus" == s->dialect || last);
    return said(204, s->offsetHeaders());
  });
}

struct Open {
  std::shared_ptr<ProjectNameSDK> sdk;
  SdkEntityPtr ent;
};

Open scriptedOpen(const SessionRef& ref, const ScriptedPtr& s, const Value& binary = Value::undef(),
                  int64_t size = SESSION_SIZE) {
  auto sdk = sessionClient("http://api.test", scriptedFetch(s), binary);
  return { sdk, opened(sdk, ref, size) };
}

void conflicted(const SdkErrorPtr& err, const std::string& why) {
  expect(err && "binary_session_conflict" == err->code && 409 == err->status,
    why + ": " + (err ? err->code + " " + std::to_string(err->status) + ": " + err->msg : std::string("none")));
}

std::string sha256Of(const std::string& bytes) {
  std::string raw = sha2::sha_of("sha-256", bytes);
  return sha2::base64(reinterpret_cast<const uint8_t*>(raw.data()), raw.size());
}

// The arguments outside their path that both endpoints send() calls declare.
Args sessionArgs(const SessionRef& ref) {
  Value ops = getp(getp(getp(sharedConfig(), "entity"), ref.entity), "op");
  std::vector<Value> reads = listed(getp(getp(ops, "load"), "points"));
  std::vector<Value> appends;
  for (const std::string op : { "update", "patch", "create" }) {
    for (const auto& point : listed(getp(getp(ops, op), "points"))) {
      if (isBinary(getp(point, "body"))) appends.push_back(point);
    }
  }
  if (reads.empty() || appends.empty()) return {};
  const Args sent = slotArgs(appends[0]);
  return only(slotArgs(reads[0]), [&](const Arg& arg) {
    return std::any_of(sent.begin(), sent.end(), [&](const Arg& one) { return one.same(arg); });
  });
}

// ---- the cases ----

const std::string HELD_ARGUMENTS = "send() takes the arguments its entity's match holds";

using SessionCase = std::function<void(const SessionRef&)>;
std::vector<std::pair<std::string, SessionCase>> SESSION_CASES;

void addSession(const std::string& name, SessionCase fn) { SESSION_CASES.push_back({ name, std::move(fn) }); }

void sessionCases() {
  if (FOUND.empty()) return lacking("session", "this SDK declares no upload session");

  addSession("send() moves the whole source in chunks, with the dialect's own headers", [](const SessionRef& ref) {
    auto sdk = listening(chunked(1000));
    SdkEntityPtr ent = opened(sdk, ref);
    auto seen = std::make_shared<std::vector<Value>>();
    expect(ent == sess(ent)->send(binary::bytes(sessionContent(1)), Value::undef(),
      vmap({ { "progress", progressOf(seen) } })), "send() did not resolve to the entity");
    expect(storedOf(ent) == sessionContent(1), "the upload is not stored whole");
    expect(5 == PATCHES.size(), std::to_string(PATCHES.size()) + " appends");
    if ("tus" == ref.dialect) {
      expect("1.0.0" == PATCHES.back().headers["tus-resumable"], "no tus-resumable on the last append");
    } else {
      expect("?1" == PATCHES.back().headers["upload-complete"] && "?0" == PATCHES[0].headers["upload-complete"],
        "upload-complete was not ?0 first and ?1 last");
    }
    expect(!seen->empty() && 5000 == getp(seen->back(), "count").as_int(), "the last progress count");
  });

  addSession(HELD_ARGUMENTS, [](const SessionRef& ref) {
    const Args args = sessionArgs(ref);
    auto s = scriptedSession(ref);
    auto sent = std::make_shared<std::vector<Carried>>();
    Value inner = scriptedFetch(s);
    auto sdk = sessionClient("http://api.test", fetchOf([=](const std::string& url, const Value& def) {
      if ("POST" != as_str(getp(def, "method"))) sent->push_back(carried(url, def, args));
      vs::Injection inj(Value::undef(), Value::undef());
      return inner.as_injector()(inj, vlist({ Value(url), def }), std::string(""), Value::undef());
    }), chunked(2000));
    SdkEntityPtr ent = opened(sdk, ref);
    ent->match(naming(ent->match(), args));
    sess(ent)->send(binary::bytes(sessionContent(16)));
    expect(sessionContent(16) == s->bytes, "the upload is not stored whole");
    expect(0 < s->patches && 0 < s->reads, "send() did not both read the offset and append");
    expectSame(*sent, std::vector<Carried>(static_cast<std::size_t>(s->patches + s->reads), expected(args)));
  });

  addSession("a dropped append resumes from the offset the server holds", [](const SessionRef& ref) {
    if (!files()) return;
    Scratch d;
    std::string file = d.dir + "/up.bin";
    writeFile(file, sessionContent(2));
    auto sdk = listening(chunked(2000));
    SdkEntityPtr ent = opened(sdk, ref);
    SFAULT = "drop";
    sess(ent)->send(binary::path(*sdk, file));
    expect(storedOf(ent) == sessionContent(2), "the upload is not stored whole");
  });

  addSession("a stream source that failed after bytes left is spent, never buffered", [](const SessionRef& ref) {
    if (!has("stream")) return;
    auto sdk = listening(chunked(2000));
    SdkEntityPtr ent = opened(sdk, ref);
    SFAULT = "drop";
    expectCode(refused([&]() { sess(ent)->send(streamOf(sdk, sessionContent(3), SESSION_SIZE)); }),
      "binary_source_spent");
    expect(1 == OFFSET_READS, std::to_string(OFFSET_READS) + " offset reads");
  });

  addSession("a 409 moves the append to the offset read after it", [](const SessionRef& ref) {
    auto sdk = listening(chunked(1000));
    SdkEntityPtr ent = opened(sdk, ref);
    SFAULT = "advance";
    sess(ent)->send(binary::bytes(sessionContent(4)));
    expect(storedOf(ent) == sessionContent(4), "the upload is not stored whole");
    expect(2 == OFFSET_READS, std::to_string(OFFSET_READS) + " offset reads");
  });

  addSession("an expired session is final, with its status", [](const SessionRef& ref) {
    for (const char* lapse : { "expire", "lapse" }) {
      auto sdk = listening();
      SdkEntityPtr ent = opened(sdk, ref);
      SFAULT = lapse;
      SdkErrorPtr err = refused([&]() { sess(ent)->send(binary::bytes(sessionContent(5))); });
      expectCode(err, "binary_session_expired");
      expect(404 == err->status, std::string(lapse) + ": status " + std::to_string(err->status));
    }
  });

  addSession("a token resumes the session in another client", [](const SessionRef& ref) {
    auto sdk = listening(chunked(2000, 1));
    SdkEntityPtr ent = opened(sdk, ref);
    SFAULT = "drop";
    expect(nullptr != refused([&]() { sess(ent)->send(binary::bytes(sessionContent(6))); }), "it did not fail");
    std::optional<BinarySessionToken> token = BinarySessionToken::parse(sess(ent)->token().json());
    expect(token && ref.entity == token->entity, "the token: " + sess(ent)->token().json());
    expect("session" == as_str(getp(token->toValue(), "binary$")), "the token's mark");
    SdkEntityPtr again = sess(listening(chunked(2000))->entityByName(ref.entity))->resume(*token);
    sess(again)->send(binary::bytes(sessionContent(6)));
    expect(KEPT[token->match["id"]].bytes == sessionContent(6), "the upload is not stored whole");
  });

  addSession("a token on the server its operations declare resumes there", [](const SessionRef& ref) {
    SdkEntityPtr ent = opened(unbased(ref), ref);
    SFAULT = "drop";
    expect(nullptr != refused([&]() { sess(ent)->send(binary::bytes(sessionContent(27))); }), "it did not fail");
    BinarySessionToken token = sess(ent)->token();
    expect(0 == token.url.compare(0, FILES.size() + 1, FILES + "/"), "the token's url: " + token.url);
    SdkEntityPtr again = sess(unbased(ref)->entityByName(ref.entity))->resume(token);
    sess(again)->send(binary::bytes(sessionContent(27)));
    expect(storedOf(ent) == sessionContent(27), "the upload is not stored whole");
    token.url = ELSEWHERE + "/x";
    expectCode(refused([&]() { sess(unbased(ref)->entityByName(ref.entity))->resume(token); }),
      "binary_resume_invalid");
  });

  addSession("a token for another entity, or none, is refused", [](const SessionRef& ref) {
    SdkEntityPtr ent = listening()->entityByName(ref.entity);
    expect(!BinarySessionToken::parse("null"), "null was read as a token");
    expect(!BinarySessionToken::parse("{\"binary$\":\"session\",\"entity\":\"" + ref.entity + "\",\"dialect\":\"" +
      ref.dialect + "\",\"match\":{\"id\":{}},\"offset\":0}"), "a match that is not scalars was read");
    BinarySessionToken other{ "other", ref.dialect, {}, 0, -1, "", "" };
    BinarySessionToken back{ ref.entity, ref.dialect, {}, -1, -1, "", "" };
    for (const auto& token : { other, back }) {
      expectCode(refused([&]() { sess(ent)->resume(token); }), "binary_resume_invalid");
    }
  });

  addSession("a session on another origin is refused, and its URL is a secret", [](const SessionRef& ref) {
    auto sdk = listening();
    SFAULT = "elsewhere";
    SdkEntityPtr ent = opened(sdk, ref);
    SFAULT = "";
    std::string told = KEPT[as_str(getp(ent->data(), "id"))].location;
    expect(!contains(vs::jsonify(util::clean(sdk->rootctx, vmap({ { "told", Value(told) } })), 0), told),
      "the create's Location was not a secret");
    masksSession(sdk, told);
    expectCode(refused([&]() { sess(ent)->send(binary::bytes(sessionContent(7))); }), "binary_redirect_refused");
    std::string url = sess(ent)->token().url;
    expect(0 == url.compare(0, ELSEWHERE.size(), ELSEWHERE), "the token's url: " + url);
    expect(!contains(vs::jsonify(util::clean(sdk->rootctx, vmap({ { "url", Value(url) } })), 0), url),
      "the token's url was not a secret");
    expect(told == url, "the token's url: " + url);
    auto later = listening(vmap({ { "hosts", vlist({ Value("localhost") }) } }));
    sess(later->entityByName(ref.entity))->resume(sess(ent)->token());
    masksSession(later, told);
  });

  addSession("write: false refuses before any request", [](const SessionRef& ref) {
    SdkEntityPtr ent = opened(listening(vmap({ { "write", Value(false) } })), ref);
    PATCHES.clear();
    expectCode(refused([&]() { sess(ent)->send(binary::bytes(sessionContent(8))); }), "binary_denied");
    expect(PATCHES.empty(), "an append was sent");
  });

  addSession("a server's max-append-size bounds each append", [](const SessionRef& ref) {
    if ("ietf" != ref.dialect) return;
    auto sdk = listening(chunked(4000));
    SdkEntityPtr ent = opened(sdk, ref);
    SFAULT = "limit";
    sess(ent)->send(binary::bytes(sessionContent(9)));
    for (const auto& p : PATCHES) expect(p.length <= 1024, "an append of " + std::to_string(p.length));
    expect(storedOf(ent) == sessionContent(9), "the upload is not stored whole");
  });

  addSession("send() names the dialect's plugin when the SDK lacks it", [](const SessionRef& ref) {
    if (has(pluginOf(ref))) return;
    SdkEntityPtr ent = opened(listening(), ref);
    SdkErrorPtr err = refused([&]() { sess(ent)->send(binary::bytes(sessionContent(10))); });
    expectCode(err, "binary_feature_inactive");
    expect(contains(err->msg, pluginOf(ref) + " plugin"), err->msg);
  });

  addSession("H32: an append answered with an offset past what it sent is refused for good", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t, const std::string& body, bool) -> std::optional<Value> {
      s.bytes += body;
      return said(204, s.own(vmap({ { "upload-offset", Value(std::to_string(SESSION_SIZE)) } })));
    };
    Open o = scriptedOpen(ref, s, chunked(1000));
    conflicted(refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(11))); }), "offset past the bytes sent");
    expect(1 == s->patches && 1000 == s->bytes.size(), std::to_string(s->patches) + " appends");
  });

  addSession("H32: an offset read past the size is refused before any append", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->read = [](Scripted& s) -> std::optional<Value> {
      Value rec = s.record();
      map_put(rec, "offset", Value(999999));
      return said(200, s.own(vmap({ { "upload-offset", Value("999999") } })), rec);
    };
    Open o = scriptedOpen(ref, s, chunked(1000));
    conflicted(refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(12))); }), "read past the size");
    expect(0 == s->patches, "an append was sent");
  });

  addSession("H32: an offset that does not fit a safe integer is refused, read or answered", [](const SessionRef& ref) {
    const std::string huge = "99999999999999999999";
    auto read = scriptedSession(ref);
    read->read = [huge](Scripted& s) -> std::optional<Value> {
      return said(200, s.own(vmap({ { "upload-offset", Value(huge) } })), vmap({ { "id", Value("s1") }, { "size", Value(s.size) } }));
    };
    Open first = scriptedOpen(ref, read);
    conflicted(refused([&]() { sess(first.ent)->send(binary::bytes(sessionContent(13))); }), "read");
    expect(0 == read->patches, "an append was sent");
    auto answered = scriptedSession(ref);
    answered->append = [huge](Scripted& s, int64_t, const std::string&, bool) -> std::optional<Value> {
      return said(204, s.own(vmap({ { "upload-offset", Value(huge) } })));
    };
    Open second = scriptedOpen(ref, answered, chunked(1000));
    SdkErrorPtr err = refused([&]() { sess(second.ent)->send(binary::bytes(sessionContent(13))); });
    conflicted(err, "answered");
    expect(contains(err->msg, "safe integer"), err->msg);
    expect(1 == answered->patches, std::to_string(answered->patches) + " appends");
  });

  addSession("H32: a 409 is judged by the offset read after it, never by its own header", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t, const std::string&, bool) -> std::optional<Value> {
      return said(409, s.own(vmap({ { "upload-offset", Value(std::to_string(SESSION_SIZE)) } })));
    };
    Open o = scriptedOpen(ref, s, chunked(1000, 3));
    expect(nullptr != refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(14))); }), "it did not fail");
    expect(s->bytes.empty() && 3 == s->patches && 3 == s->reads,
      std::to_string(s->patches) + " appends, " + std::to_string(s->reads) + " reads");
  });

  addSession("H32: an append answered without the offset it reached is refused", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t, const std::string& body, bool) -> std::optional<Value> {
      s.bytes += body;
      return said(204, s.own());
    };
    Open o = scriptedOpen(ref, s, chunked(1000));
    SdkErrorPtr err = refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(15))); });
    conflicted(err, "no offset");
    expect(contains(err->msg, "without the offset"), err->msg);
    expect(1 == s->patches, std::to_string(s->patches) + " appends");
  });

  addSession("H32: an offset short of what was sent is continued from", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t offset, const std::string& body, bool last) -> std::optional<Value> {
      if (offset != static_cast<int64_t>(s.bytes.size())) return std::nullopt;
      s.bytes += body.size() <= 100 ? body : body.substr(0, body.size() - 100);
      s.complete = static_cast<int64_t>(s.bytes.size()) == s.size && ("tus" == s.dialect || last);
      return said(204, s.offsetHeaders());
    };
    Open o = scriptedOpen(ref, s, chunked(1000));
    sess(o.ent)->send(binary::bytes(sessionContent(16)));
    expect(s->bytes == sessionContent(16), "the upload is not stored whole");
  });

  addSession("H32: an append the server takes no bytes of is a failure", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t, const std::string&, bool) -> std::optional<Value> {
      if (20 < s.patches) return said(410, s.own(), vmap());
      Value h = s.done(false);
      map_put(h, "upload-offset", Value(std::to_string(s.bytes.size())));
      return said(204, s.own(h));
    };
    Open o = scriptedOpen(ref, s, chunked(1000, 3));
    conflicted(refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(17))); }), "no advance");
    expect(3 == s->patches, std::to_string(s->patches) + " appends");
  });

  addSession("H32: an empty source completes the session the dialect's way", [](const SessionRef& ref) {
    for (bool streamed : { false, has("stream") }) {
      auto s = scriptedSession(ref);
      Open o = scriptedOpen(ref, s, Value::undef(), 0);
      auto none = []() -> std::optional<std::string> { return std::nullopt; };
      auto source = streamed ? binary::stream(*o.sdk, none, 0) : binary::bytes(std::string());
      expect(o.ent == sess(o.ent)->send(source), "send() did not resolve to the entity");
      expect(("ietf" == ref.dialect ? std::vector<std::string>{ "?1" } : std::vector<std::string>{}) == s->puts,
        std::to_string(s->puts.size()) + " appends");
      expect(s->complete, "the server does not hold the upload complete");
    }
  });

  addSession("a stream that declares no bytes and gives some is refused by send()", [](const SessionRef& ref) {
    if (!has("stream")) return;
    auto s = scriptedSession(ref);
    Open o = scriptedOpen(ref, s, Value::undef(), 0);
    auto err = refused([&]() { sess(o.ent)->send(binary::stream(*o.sdk, once("abc"), 0)); });
    expect(err && "binary_source_refused" == err->code, err ? err->code + ": " + err->msg : std::string("it did not fail"));
    expect(0 == s->patches, std::to_string(s->patches) + " appends");
  });

  addSession("H32: the IETF upload ends only when the server says it is complete", [](const SessionRef& ref) {
    if ("ietf" != ref.dialect) return;
    auto unconfirmed = scriptedSession(ref);
    unconfirmed->append = [](Scripted& s, int64_t offset, const std::string& body, bool last) -> std::optional<Value> {
      if (offset != static_cast<int64_t>(s.bytes.size())) return std::nullopt;
      s.bytes += body;
      Value h = vmap({ { "upload-offset", Value(std::to_string(s.bytes.size())) } });
      if (last) map_put(h, "upload-complete", Value("?0"));
      return said(204, s.own(h));
    };
    Open first = scriptedOpen(ref, unconfirmed, chunked(1000));
    conflicted(refused([&]() { sess(first.ent)->send(binary::bytes(sessionContent(18))); }), "unconfirmed");
    expect(2 == unconfirmed->reads, std::to_string(unconfirmed->reads) + " reads");

    auto confirmed = scriptedSession(ref);
    confirmed->append = [](Scripted& s, int64_t offset, const std::string& body, bool last) -> std::optional<Value> {
      if (offset != static_cast<int64_t>(s.bytes.size())) return std::nullopt;
      s.bytes += body;
      s.complete = last;
      if (last) return said(200, s.own(vmap({ { "upload-complete", Value("?1") } })), vmap({ { "id", Value("s1") } }));
      return said(204, s.own(vmap({ { "upload-offset", Value(std::to_string(s.bytes.size())) } })));
    };
    Open second = scriptedOpen(ref, confirmed, chunked(1000));
    expect(second.ent == sess(second.ent)->send(binary::bytes(sessionContent(18))), "send() did not resolve");
    expect(confirmed->bytes == sessionContent(18), "the upload is not stored whole");
  });

  addSession("H32: an IETF append answered with Upload-Complete alone took all it was sent", [](const SessionRef& ref) {
    if ("ietf" != ref.dialect) return;
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t offset, const std::string& body, bool last) -> std::optional<Value> {
      if (offset != static_cast<int64_t>(s.bytes.size())) return std::nullopt;
      s.bytes += body;
      s.complete = last;
      return said(204, s.own(s.done(last)));
    };
    Open o = scriptedOpen(ref, s, chunked(1000));
    expect(o.ent == sess(o.ent)->send(binary::bytes(sessionContent(18))), "send() did not resolve");
    expect(s->bytes == sessionContent(18), "the upload is not stored whole");
    expect(5 == s->patches && 1 == s->reads,
      std::to_string(s->patches) + " appends, " + std::to_string(s->reads) + " reads");
  });

  addSession("H32: an IETF upload whose target refuses it is over", [](const SessionRef& ref) {
    if ("ietf" != ref.dialect) return;
    for (const auto& [status, nth] : std::vector<std::pair<int, int>>{ { 403, 1 }, { 422, 5 } }) {
      int code = status, at = nth;
      auto s = scriptedSession(ref);
      s->append = [code, at](Scripted& s, int64_t, const std::string& body, bool) -> std::optional<Value> {
        if (at != s.patches) return std::nullopt;
        s.bytes += body;
        s.complete = true;
        return said(code, s.own(s.done(true)), vmap({ { "message", Value("refused") } }));
      };
      Open o = scriptedOpen(ref, s, chunked(1000));
      auto send = [&]() { sess(o.ent)->send(binary::bytes(sessionContent(18))); };
      SdkErrorPtr err = refused(send);
      expect(err && code == err->status, err ? err->code + ": " + err->msg : std::string("none"));
      SdkErrorPtr again = refused(send);
      conflicted(again, "sent again");
      expect(contains(again->msg, "ended with HTTP " + std::to_string(code)), again->msg);
      expect(at == s->patches && 1 == s->reads,
        std::to_string(s->patches) + " appends, " + std::to_string(s->reads) + " reads");
      std::string json = sess(o.ent)->token().json();
      expect(contains(json, "\"refused\":" + std::to_string(code)), json);
      std::optional<BinarySessionToken> token = BinarySessionToken::parse(json);
      expect(token.has_value(), "the token did not parse");
      expectCode(refused([&]() { sess(o.sdk->entityByName(ref.entity))->resume(*token); }),
        "binary_resume_invalid");
    }
  });

  addSession("H32: an IETF upload that is complete before its last byte is refused", [](const SessionRef& ref) {
    if ("ietf" != ref.dialect) return;
    auto early = [&ref](const ScriptedPtr& s, int patches) {
      Open o = scriptedOpen(ref, s, chunked(1000));
      SdkErrorPtr err = refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(18))); });
      conflicted(err, "complete early");
      expect(contains(err->msg, "before its last byte"), err->msg);
      expect(patches == s->patches && 1 == s->reads,
        std::to_string(s->patches) + " appends, " + std::to_string(s->reads) + " reads");
    };
    for (bool stated : { true, false }) {
      auto s = scriptedSession(ref);
      s->append = [stated](Scripted& s, int64_t, const std::string&, bool) -> std::optional<Value> {
        Value h = s.done(true);
        if (stated) map_put(h, "upload-offset", Value("1000"));
        return said(204, s.own(h));
      };
      early(s, 1);
    }
    auto s = scriptedSession(ref);
    s->read = [](Scripted& s) -> std::optional<Value> {
      Value h = s.done(true);
      map_put(h, "upload-offset", Value("1000"));
      return said(200, s.own(h),
        vmap({ { "id", Value("s1") }, { "size", Value(s.size) }, { "offset", Value(1000) } }));
    };
    early(s, 0);
  });

  addSession("H32: a parameter on a header of the IETF dialect changes nothing", [](const SessionRef& ref) {
    if ("ietf" != ref.dialect) return;
    auto stated = [](const Scripted& s) {
      return s.own(vmap({ { "upload-offset", Value(std::to_string(s.bytes.size()) + ";a=1") },
        { "upload-length", Value(std::to_string(s.size) + ";a") },
        { "upload-complete", Value(std::string(s.complete ? "?1" : "?0") + ";a=\"b;c\"") },
        { "upload-limit", Value("max-size=9000;a, max-append-size=2000;a=\"b\"") } }));
    };
    auto s = scriptedSession(ref);
    s->read = [stated](Scripted& s) -> std::optional<Value> {
      return said(200, stated(s), vmap({ { "id", Value("s1") } }));
    };
    s->append = [stated](Scripted& s, int64_t offset, const std::string& body, bool last) -> std::optional<Value> {
      if (offset != static_cast<int64_t>(s.bytes.size())) return std::nullopt;
      s.bytes += body;
      s.complete = last;
      return said(204, stated(s));
    };
    Open o = scriptedOpen(ref, s);
    expect(o.ent == sess(o.ent)->send(binary::bytes(sessionContent(18))), "send() did not resolve");
    expect(s->bytes == sessionContent(18), "the upload is not stored whole");
    expect(3 == s->patches && 1 == s->reads,
      std::to_string(s->patches) + " appends, " + std::to_string(s->reads) + " reads");
  });

  addSession("H33: a server that rewinds after every success fails within attempts", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t offset, const std::string& body, bool) -> std::optional<Value> {
      if (50 < s.patches) return std::nullopt;
      if (0 != offset) {
        s.bytes.clear();
        return said(409, s.own(vmap({ { "upload-offset", Value("0") } })));
      }
      s.bytes = body;
      Value h = s.done(false);
      map_put(h, "upload-offset", Value(std::to_string(s.bytes.size())));
      return said(204, s.own(h));
    };
    Open o = scriptedOpen(ref, s, chunked(1000, 3));
    conflicted(refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(19))); }), "rewinds");
    expect(s->patches <= 6, "appends sent: " + std::to_string(s->patches));
  });

  addSession("H22: a progress callback that throws, or rejects, changes nothing in send()", [](const SessionRef& ref) {
    for (const char* kind : { "bytes", "stream" }) {
      if ("stream" == std::string(kind) && !has("stream")) continue;
      auto s = scriptedSession(ref);
      Open o = scriptedOpen(ref, s, chunked(1000));
      auto seen = std::make_shared<std::vector<Value>>();
      BinarySource src = "bytes" == std::string(kind) ? binary::bytes(sessionContent(20))
        : streamOf(o.sdk, sessionContent(20), SESSION_SIZE);
      expect(o.ent == sess(o.ent)->send(src, Value::undef(), vmap({ { "progress", progressOf(seen, true) } })),
        std::string(kind) + ": send() did not resolve to the entity");
      expect(s->bytes == sessionContent(20), std::string(kind) + ": the upload is not stored whole");
      expect(1 == s->reads, std::string(kind) + ": " + std::to_string(s->reads) + " reads");
      expect(!seen->empty(), std::string(kind) + ": the callback was not called");
    }
  });

  addSession("H22: a progress callback that throws does not cut a put()'s body", [](const SessionRef& ref) {
    if (ref.entity != FOUND[0].entity || WRITES.empty()) return;
    const Slot& write = WRITES[0];
    std::string content(70000, '\7');
    Scratch d;
    std::string file = d.dir + "/up.bin";
    writeFile(file, content);
    for (const char* kind : { "stream", "path" }) {
      if ("stream" == std::string(kind) ? !has("stream") : !files()) continue;
      auto arrived = std::make_shared<std::vector<std::size_t>>();
      auto sdk = sessionClient("http://api.test", fetchOf([arrived](const std::string&, const Value& def) {
        arrived->push_back(bodyOf(mapget(def, "body")).size());
        return said(200, vmap({ { "content-type", Value("application/json") } }), vmap());
      }));
      BinarySource src = "stream" == std::string(kind) ? streamOf(sdk, content, static_cast<int64_t>(content.size()))
        : binary::path(*sdk, file);
      SdkEntityPtr e = entityOf(sdk, write);
      auto h = binaryHandle(e, write.slot.empty() ? std::nullopt : std::optional<std::string>(write.slot));
      auto seen = std::make_shared<std::vector<Value>>();
      expect(e == h.put(src, Value::undef(), vmap({ { "progress", progressOf(seen, true) } })),
        std::string(kind) + ": put() did not resolve to the entity");
      expect((std::vector<std::size_t>{ content.size() }) == *arrived, std::string(kind) + ": the body arrived cut");
    }
  });

  addSession("H35: send() lets the caller's stream go, whatever the end", [](const SessionRef& ref) {
    if (!has("stream")) return;
    // A stream source has nothing to cancel: let go, it is spent, and its
    // read function is not called again.
    for (int status : { 410, 413 }) {
      auto s = scriptedSession(ref);
      s->append = [status](Scripted& s, int64_t, const std::string&, bool) -> std::optional<Value> {
        return said(status, s.own(), vmap());
      };
      Open o = scriptedOpen(ref, s, chunked(1000));
      auto given = std::make_shared<std::size_t>(0);
      BinarySource src = streamOf(o.sdk, sessionContent(21), SESSION_SIZE, given);
      expect(nullptr != refused([&]() { sess(o.ent)->send(src); }), std::to_string(status) + ": it did not fail");
      std::size_t before = *given;
      expect(src.reader->spent, std::to_string(status) + ": the caller's stream was kept");
      expectCode(refused([&]() { sess(o.ent)->send(src); }), "binary_source_spent");
      expect(before == *given, std::to_string(status) + ": the stream was read after it was let go");
    }
    auto unread = scriptedSession(ref);
    unread->read = [](Scripted& s) -> std::optional<Value> { return said(410, s.own(), vmap()); };
    Open early = scriptedOpen(ref, unread);
    auto given = std::make_shared<std::size_t>(0);
    BinarySource caller = streamOf(early.sdk, sessionContent(21), SESSION_SIZE, given);
    expectCode(refused([&]() { sess(early.ent)->send(caller); }), "binary_session_expired");
    expect(caller.reader->spent && 0 == *given, "the unread stream was kept");

    auto s = scriptedSession(ref);
    Open o = scriptedOpen(ref, s, chunked(1000), 3000);
    auto longer = std::make_shared<std::size_t>(0);
    BinarySource src = streamOf(o.sdk, sessionContent(21), -1, longer);
    expect(o.ent == sess(o.ent)->send(src, vmap({ { "size", Value(3000) } })), "send() did not resolve");
    expect(3000 == s->bytes.size() && 3000 == *longer, "sent " + std::to_string(s->bytes.size()));
    expect(src.reader->spent, "the longer stream was kept after the send");
  });

  // A session the server dropped after its first append, and its token.
  auto dropped = [](const SessionRef& ref, const std::string& content) {
    auto s = scriptedSession(ref);
    s->append = [](Scripted& s, int64_t, const std::string&, bool) -> std::optional<Value> {
      return 2 == s.patches ? std::optional<Value>(said(500, s.own(), vmap())) : std::nullopt;
    };
    Open o = scriptedOpen(ref, s, chunked(1000, 1));
    expect(nullptr != refused([&]() { sess(o.ent)->send(binary::bytes(content)); }), "the drop did not fail");
    return std::make_pair(s, *BinarySessionToken::parse(sess(o.ent)->token().json()));
  };

  addSession("H36: a resumed session refuses a source of another size", [dropped](const SessionRef& ref) {
    auto d = dropped(ref, sessionContent(22));
    ScriptedPtr s = d.first;
    BinarySessionToken token = d.second;
    expect(1000 == token.offset, "the token's offset " + std::to_string(token.offset));
    SdkEntityPtr again = sessionClient("http://api.test", scriptedFetch(s))->entityByName(ref.entity);
    int patches = s->patches;
    std::string bigger = sessionContent(22) + sessionContent(22);
    expectCode(refused([&]() { sess(sess(again)->resume(token))->send(binary::bytes(bigger)); }), "binary_resume_invalid");
    expectCode(refused([&]() {
      sess(sess(again)->resume(token))->send(binary::bytes(sessionContent(22)), vmap({ { "size", Value(6000) } }));
    }), "binary_resume_invalid");
    expect(patches == s->patches, "an append was sent");

    auto fresh = scriptedSession(ref);
    Open o = scriptedOpen(ref, fresh);
    expectCode(refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(22)), vmap({ { "size", Value(6000) } })); }),
      "binary_source_refused");
    auto told = scriptedSession(ref);
    told->read = [](Scripted& s) -> std::optional<Value> {
      return said(200, s.own(vmap({ { "upload-offset", Value("0") }, { "upload-length", Value("6000") } })), s.record());
    };
    Open t = scriptedOpen(ref, told);
    expectCode(refused([&]() { sess(t.ent)->send(binary::bytes(sessionContent(22))); }), "binary_source_refused");
    expect(0 == fresh->patches + told->patches, "an append was sent");
  });

  addSession("H36: a resumed session refuses a source of other content, and takes its own", [dropped](const SessionRef& ref) {
    auto d = dropped(ref, sessionContent(23));
    ScriptedPtr s = d.first;
    BinarySessionToken token = d.second;
    expect(sha256Of(sessionContent(23).substr(0, 1000)) == token.sha256, "the token's sha256: " + token.sha256);
    SdkEntityPtr again = sessionClient("http://api.test", scriptedFetch(s), chunked(1000))->entityByName(ref.entity);
    int patches = s->patches;
    expectCode(refused([&]() { sess(sess(again)->resume(token))->send(binary::bytes(sessionContent(24))); }),
      "binary_resume_invalid");
    expect(patches == s->patches, "an append was sent");
    SdkEntityPtr resumed = sess(again)->resume(token);
    expect(resumed == sess(resumed)->send(binary::bytes(sessionContent(23))), "send() did not resolve");
    expect(s->bytes == sessionContent(23), "the upload is not stored whole");
    expect(sha256Of(sessionContent(23)) == sess(resumed)->token().sha256, "the next token's sha256");
  });

  addSession("H39: a token naming credentials, another scheme or an unlisted origin is refused", [](const SessionRef& ref) {
    auto token = [&ref](const std::string& url, int64_t offset = 0, const std::string& sha = "") {
      return BinarySessionToken{ ref.entity, ref.dialect, { { "id", "s1" } }, offset, 10, url, sha };
    };
    SdkEntityPtr ent = sessionClient("http://api.test", fetchOf(sessionListener),
      vmap({ { "hosts", vlist({ Value("cdn.test") }) } }))->entityByName(ref.entity);
    for (const auto& bad : { token("http://user:pw@api.test/upload/s1"), token("ftp://api.test/upload/s1"),
        token("ftp://cdn.test/upload/s1"), token("javascript:alert(1)"), token("http://elsewhere.test/upload/s1"),
        token("", 11), token("", 0, "not a digest") }) {
      expectCode(refused([&]() { sess(ent)->resume(bad); }), "binary_resume_invalid");
    }
    for (const char* url : { "http://api.test/upload/s1", "https://cdn.test/upload/s1" }) {
      expect(url == sess(sess(ent)->resume(token(url)))->token().url, std::string("refused ") + url);
    }
  });

  addSession("H39: a session whose Location is a query alone keeps the path of its create", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    s->location = "?upload_id=s1";
    Open o = scriptedOpen(ref, s);
    std::string url = sess(o.ent)->token().url;
    expect(s->asked.substr(0, s->asked.find('?')) + "?upload_id=s1" == url, url);
  });

  addSession("H39: resume() makes the token's URL and record a secret of the client", [](const SessionRef& ref) {
    auto sdk = sessionClient("http://api.test", fetchOf(sessionListener));
    std::string url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9";
    std::string id = "CAPID-o9i8u7y6t5";
    sess(sdk->entityByName(ref.entity))->resume(BinarySessionToken{ ref.entity, ref.dialect, { { "id", id } }, 0, -1, url, "" });
    std::string seen = vs::jsonify(util::clean(sdk->rootctx, vmap({ { "url", Value(url) }, { "id", Value(id) } })), 0);
    expect(!contains(seen, "CAPSIG") && !contains(seen, id), seen);
  });

  addSession("H39: an append limit below the floor is refused; a limit of zero is none", [](const SessionRef& ref) {
    if ("ietf" != ref.dialect) return;
    for (const auto& [limit, patches] : std::vector<std::pair<std::string, int>>{ { "500", 0 }, { "0", 5 } }) {
      auto s = scriptedSession(ref);
      std::string l = limit;
      s->read = [l](Scripted& s) -> std::optional<Value> {
        return said(200, s.offsetHeaders(vmap({ { "upload-limit", Value("max-append-size=" + l) } })), s.record());
      };
      Open o = scriptedOpen(ref, s, chunked(1000));
      if ("500" == limit) {
        SdkErrorPtr err = refused([&]() { sess(o.ent)->send(binary::bytes(sessionContent(25))); });
        conflicted(err, "limit");
        expect(contains(err->msg, "500"), err->msg);
      } else {
        sess(o.ent)->send(binary::bytes(sessionContent(25)));
      }
      expect(patches == s->patches, "max-append-size=" + limit + ": " + std::to_string(s->patches) + " appends");
    }
  });

  addSession("a chunk option of 0 takes the default chunk", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    Open o = scriptedOpen(ref, s, chunked(0));
    sess(o.ent)->send(binary::bytes(sessionContent(26)));
    expect(1 == s->patches && s->bytes == sessionContent(26), std::to_string(s->patches) + " appends");
  });

  addSession("a source in a field the operation does not declare binary is refused, unsent", [](const SessionRef& ref) {
    auto s = scriptedSession(ref);
    auto sdk = sessionClient("http://api.test", scriptedFetch(s));
    expectCode(refused([&]() {
      sdk->entityByName(ref.entity)->createWith(vmap({ { "size", Value(5) } }),
        BinarySources{ { "note", binary::bytes(std::string("x")) } }, Value::undef());
    }), "binary_source_refused");
    expect(!s->created, "the create was sent");
  });

  addSession("a source that changes, says more than it has, or is spent is refused", [](const SessionRef& ref) {
    if (ref.entity != FOUND[0].entity || WRITES.empty()) return;
    const Slot& write = WRITES[0];
    auto calls = std::make_shared<std::vector<std::size_t>>();
    auto sdk = sessionClient("http://api.test", fetchOf([calls](const std::string&, const Value& def) {
      calls->push_back(bodyOf(mapget(def, "body")).size());
      return said(200, vmap({ { "content-type", Value("application/json") } }), vmap());
    }));
    auto put = [&](BinarySource src) {
      binaryHandle(entityOf(sdk, write), write.slot.empty() ? std::nullopt : std::optional<std::string>(write.slot))
        .put(std::move(src));
    };
    if (has("stream")) {
      SdkErrorPtr err = refused([&]() { put(streamOf(sdk, std::string(4000, '\0'), 3000)); });
      expectCode(err, "binary_source_refused");
      expect(contains(err->msg, "more than the 3000 bytes"), err->msg);
      calls->clear();
      BinarySource once = streamOf(sdk, std::string(100, '\0'), 100);
      put(once);
      expectCode(refused([&]() { put(once); }), "binary_source_spent");
      expect((std::vector<std::size_t>{ 100 }) == *calls, "the spent source was sent");
    }
    if (files()) {
      Scratch d;
      std::string file = d.dir + "/grows.bin";
      writeFile(file, std::string(3000, '\1'));
      BinarySource named = binary::path(*sdk, file);
      std::ofstream(file, std::ios::binary | std::ios::app) << std::string(10, '\2');
      SdkErrorPtr err = refused([&]() { put(named); });
      expectCode(err, "binary_source_refused");
      expect(contains(err->msg, "changed size"), err->msg);
    }
  });

  for (const auto& ref : FOUND) {
    for (const auto& kase : SESSION_CASES) {
      const std::string& name = kase.first;
      const SessionCase& fn = kase.second;
      bool named = 0 == name.rfind("send() names", 0);
      if (named == has(pluginOf(ref)) || (HELD_ARGUMENTS == name && sessionArgs(ref).empty())) continue;
      SFAULT = "";
      PATCHES.clear();
      OFFSET_READS = 0;
      runBlock(SES_RAN, SES_FAILED, "session", ref.entity + " (" + ref.dialect + "): " + name,
        [&]() { fn(ref); });
    }
  }
  std::cout << "binary: session ran " << SES_RAN << " case(s), " << SES_FAILED << " failed\n";
}

void hardCases() {
  for (std::size_t i = 0; i < 256; i++) CONTENT += static_cast<char>((i * 31 + 7) & 255);
  READ0 = READS.empty() ? nullptr : &READS[0];
  WRITE0 = WRITES.empty() ? nullptr : &WRITES[0];
  PART0 = PARTS.empty() ? nullptr : &PARTS[0];
  if (nullptr != READ0) {
    hard("H1: a 204, a 300 and a redirect past the hop limit are their status errors", h1Statuses);
    hard("H2: a Content-Range other than the range asked, or unparsable, is refused", h2ContentRange);
    hard("H3: a Content-Length not all digits is undeclared; one that does not fit is too large", h3Length);
    hard("H4: a body that ends before its declared length is binary_truncated, its cause unseen", h4Short);
    hard("H5: a numeric option out of range takes its default; a range past 2^53 is invalid", h5Numeric);
    hard("H6: a digest that does not parse fails closed; of two, the last counts", h6Digest);
    hard("H7: an error answer to a file point is read to 64 KiB, the rest let go", h7ErrorBody);
    hard("H13: the explain record never holds the transfer record", h13Explain);
    hard("H16: a refused or abandoned download lets its body go", h16Released);
    if (has("stream")) {
      hard("H42: a stream() that was never read is let go by cancel()", h42Unread);
      hard("H19: a slow reader holds the download back", h19SlowReader);
      hard("A6: a stream() that fails while it is read is the SDK's error, with its prefix", a6Prefix);
      if (featured("metrics") && featured("audit")) {
        hard("A6: a stream() is recorded as handed over, with no byte count", a6Record);
      }
    }
    hard("H20: a supplied fetch is asked not to follow, and its own redirect is refused", h20Supplied);
    hard("H22: a progress callback that throws never changes a read; its last report sees info()", h22Read);
    hard("H29: a coded answer is never digest-verified; identity listed twice is identity", h29Coded);
    hard("A11: an unknown slot name is refused by info()", a11UnknownSlot);
    if (files()) {
      hard("H1: a 304 to a conditional save leaves the file and creates nothing", h1Save304);
      hard("H8 H9: a missing directory and a long name are refused before any request, naming no path",
        h8h9Directory);
      hard("H9: a special file is never a destination, nor a source", h9Special);
      hard("H10: a server name of 254 bytes saves whole; of 301, cut at a character", h10LongNames);
      hard("H11 A11: dotfiles, controls and format characters never reach a saved name; the header is "
        "read parameter by parameter", h11Names);
      hard("H12: a progress callback that throws is dropped; a body that breaks leaves no partial", h12Partial);
      hard("H14: a cancel from another thread ends a stalled save, and leaves nothing", h14Cancel);
      hard("H22: a progress callback that throws never changes a save; its last report sees info()", h22Save);
      hard("H27: a name the server gives never replaces a file, whatever overwrite says", h27ServerName);
      if (has("resume")) {
        hard("H24: a token resume takes a 206 only as its continuation; the partial is left as it was",
          h24Continuation);
        hard("H24: a continuation that sends more than it declared, or starts elsewhere, is final", h24Final);
        hard("H40: a continuation is checked as the first answer is: its media type and its coding",
          h40Continuation);
        if (has("digest")) hard("H41: a digest on a resumed download is verified, or it does not count", h41Digest);
        hard("H25: a kept partial that is a link, has another name, or other content is refused", h25Refused);
        hard("H25: a partial swapped for a link while it is written is never moved into place", h25Swapped);
        hard("H26: a failed save's token is on its error, and a later save of the slot keeps it", h26Token);
        hard("a link that a token's match holds is masked on the error, and the token still resumes", linkedMatch);
#if !defined(_WIN32)
        hard("H44: a write that fails partway through a chunk keeps the partial its token resumes",
          h44RolledBack);
        hard("H44: a partial that cannot be rolled back is not kept", h44NotKept);
        hard("H44: a restart whose truncation fails lets its answer go", h44RestartReleased);
        hard("H45: a save whose final sync or close fails places nothing", h45Commit);
#endif
        hard("every answer the loop leaves is let go once, a broken one before the rest is asked for",
          letGoOnce);
      }
    }
  }
  if (nullptr != WRITE0) {
    if (files()) {
      hard("H8: a path source removed after it was made fails naming no path", h8RemovedSource);
      hard("H37: a path source replaced by a FIFO or another file is refused, without blocking", h37Replaced);
      hard("an empty file that has grown when it is sent again is refused", emptyGrown);
      hard("H15: an upload answered early lets its file go", h15Released);
    }
    if (has("stream")) {
      hard("H19: a slow transport holds the upload back", h19SlowTransport);
      hard("a stream that declares no bytes and gives some sends nothing", streamZero);
      hard("a stream longer than it declares gives no request the whole of that length", streamSurplus);
    }
    hard("H22 B10: a progress callback that throws never changes a put; info() has the bytes sent", h22Put);
  }
  if (nullptr != PART0) {
    hard("H21: a multipart create answered 302 is refused; a 303 is followed", h21Multipart302);
  }
  bool any = nullptr != READ0 || nullptr != WRITE0 || nullptr != PART0;
  if (any) std::cout << "binary: hardening ran " << HARD_RAN << " case(s), " << HARD_FAILED << " failed\n";
  else lacking("hardening", ONLY_SESSIONS);

  // This SDK ships no transport: the transport block runs around the scripted
  // fetch, a body that fails mid-way standing for a socket closed early.
  if (nullptr != READ0) {
    if (has("stream")) {
      wire("H23: a body that fails mid-way under a slow reader fails the call, never the process", h23Cut);
      wire("H30: the idle limit times the network, not a reader that waits", h30IdleReader);
    }
    if (files()) wire("H23: a body that fails mid-way fails a save and leaves nothing behind", h23CutSave);
    if (files() && has("resume")) {
      wire("H23: a body closed early is asked again from where it stopped, and completes", h23Resumed);
    }
    wire("H28: a suffix range is answered whole, or refused", h28Suffix);
    wire("A11: a redirect's body is let go, followed or refused", a11RedirectBody);
  }
  if (nullptr != PART0) {
    wire("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails",
      []() { h34Case(true); });
  }
  if (nullptr != WRITE0) {
    wire("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or "
      "fails", []() { h34Case(false); });
  }
  if (any) std::cout << "binary: transport ran " << WIRE_RAN << " case(s), " << WIRE_FAILED << " failed\n";
  else lacking("transport", ONLY_SESSIONS);
}

}  // namespace

int main() {
  findSlots();
  for (auto* found : { &READS, &WRITES, &PARTS }) {
    found->erase(std::remove_if(found->begin(), found->end(), [](const Slot& s) { return !reached(s); }),
      found->end());
  }
  findSessions();
  bool any = !READS.empty() || !WRITES.empty() || !PARTS.empty();
  if (!any && FOUND.empty()) {
    std::cout << "binary: skipped, this SDK declares no binary slot\n";
    for (const char* block : { "", "store ", "arguments ", "resume ", "session ", "hardening ", "transport " }) {
      std::cout << "binary: " << block << "ran 0 case(s), 0 failed\n";
    }
    return 0;
  }
  std::cout << "binary: the listener is a supplied system.fetch, in memory\n";
  if (has("fs") && !files()) std::cout << "binary: fs cases skipped, this platform has no POSIX files\n";
  for (const auto& s : READS) readCases(s);
  for (const auto& s : WRITES) writeCases(s);
  for (const auto& s : PARTS) partCase(s);
  for (const auto& s : WRITES) joinCases(s);

  if (READS.empty()) {
    lacking("store", NO_READ);
  } else {
    for (const auto& s : READS) storeCases(s);
    for (const auto& p : PARTS) partsCase(p);
    for (const auto& p : PARTS) partSourceCase(p);
    std::cout << "binary: store ran " << STORE_RAN << " case(s), " << STORE_FAILED << " failed\n";
  }

  for (const auto& s : READS) argumentCases(s);
  for (const auto& s : WRITES) argumentCases(s);
  if (0 < ARG_RAN) {
    std::cout << "binary: arguments ran " << ARG_RAN << " case(s), " << ARG_FAILED << " failed\n";
  } else {
    lacking("arguments", "this SDK declares no binary slot that takes an argument outside its path");
  }

  hardCases();
  resumeCases();
  sessionCases();

  // A block runs nothing only where this SDK lacks what it drives.
  if (any) {
    std::cout << "binary: ran " << RAN << " case(s), " << FAILED << " failed\n";
    if (0 == RAN) std::cerr << "binary: this SDK has no binary slot to drive\n";
  } else {
    lacking("", ONLY_SESSIONS);
  }
  return (0 < RAN || !any) && 0 == FAILED && (0 < STORE_RAN || READS.empty()) &&
    0 == STORE_FAILED && 0 == ARG_FAILED && (0 < HARD_RAN || !any) && 0 == HARD_FAILED &&
    (0 < WIRE_RAN || !any) && 0 == WIRE_FAILED && 0 == RES_FAILED &&
    (0 < SES_RAN || FOUND.empty()) && 0 == SES_FAILED &&
    (0 < RES_RAN || READS.empty() || !files()) ? 0 : 1;
}
