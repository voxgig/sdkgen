// Every binary slot this SDK has, moved through the binary feature. This SDK
// ships no transport, so the listener of the shared suite is a supplied
// system.fetch, in memory: it honours ranges and validators, serves digests
// and a file name, and misbehaves when a case asks it to (mirrors
// tm/ts/test/feature/binary/Binary.test.ts). The slots come from the
// client's own config, so no case names an entity.

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#if !defined(_WIN32)
#include <sys/stat.h>
#endif

#include "../../../core/sdk.hpp"

using namespace sdk;

namespace {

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
  size_t o = (size_t)sprintf(out, "%s=:", wide ? "sha-512" : "sha-256");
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

Value params(const Value& point) {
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

void findSlots() {
  Value entities = getp(sharedConfig(), "entity");
  for (const auto& ename : sortedKeys(entities)) {
    Value ops = getp(getp(entities, ename), "op");
    for (const auto& op : sortedKeys(ops)) {
      bool writes = "update" == op || "patch" == op || "create" == op;
      Value points = getp(getp(ops, op), "points");
      if (!points.is_list()) continue;
      for (const auto& point : *points.as_list()) {
        Value action = getp(getp(point, "select"), "$action");
        Slot one{ ename, action.is_string() ? action.as_string() : "", op, urlOf(point), "", "", point };
        if ("load" == op && isBinary(getp(point, "response"))) {
          one.media = as_str(getp(getp(point, "response"), "media"));
          READS.push_back(one);
        }
        if (writes && isBinary(getp(point, "body")) &&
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
  for (auto& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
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
      if (std::isalnum(c) || std::strchr("-._~", c)) disp += static_cast<char>(c);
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
    if (SHORT) sent = sent.substr(0, sent.size() - 1);
  }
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

std::shared_ptr<ProjectNameSDK> client(const Value& opts = Value::undef(),
                                       const Value& sdkopts = Value::undef()) {
  Value binary = vmap({ { "active", Value(true) } });
  if (opts.is_map()) {
    for (const auto& kv : *opts.as_map()) map_put(binary, kv.first, kv.second);
  }
  Value all = vmap({ { "base", Value("http://127.0.0.1:1") },
    { "system", vmap({ { "fetch", fetchValue() } }) },
    { "feature", vmap({ { "binary", binary } }) } });
  if (sdkopts.is_map()) {
    for (const auto& kv : *sdkopts.as_map()) map_put(all, kv.first, kv.second);
  }
  // An entity holds its client by pointer: each client lives until the end.
  static std::vector<std::shared_ptr<ProjectNameSDK>> keep;
  keep.push_back(std::make_shared<ProjectNameSDK>(all));
  return keep.back();
}

SdkEntityPtr entityOf(const std::shared_ptr<ProjectNameSDK>& sdk, const Slot& s) {
  SdkEntityPtr e = sdk->entityByName(s.entity);
  e->data(params(s.point));
  e->match(params(s.point));
  return e;
}

BinaryHandle handle(const std::shared_ptr<ProjectNameSDK>& sdk, const Slot& s) {
  return binaryHandle(entityOf(sdk, s), s.slot.empty() ? std::nullopt : std::optional<std::string>(s.slot));
}

bool has(const std::string& plugin) {
  static auto probe = client();
  return probe->binary && probe->binary->has(plugin);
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

  run(label, "past maxBuffer is refused in memory", [&]() {
    auto h = handle(client(Value::undef(), vmap({ { "maxBuffer", Value(100) } })), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_too_large");
  });

  run(label, "past maxBuffer with no declared length is refused as it arrives", [&]() {
    auto h = handle(client(Value::undef(), vmap({ { "maxBuffer", Value(100) } })), s);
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

  run(label, "requireDigest refuses a file with no digest", [&]() {
    auto h = handle(client(vmap({ { "requireDigest", Value(true) } })), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_digest_required");
  }, "nodigest");

  run(label, "read: false refuses before any request", [&]() {
    auto h = handle(client(vmap({ { "read", Value(false) } })), s);
    expectCode(refused([&]() { h.bytes(); }), "binary_denied");
    if (has("fs")) {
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

  if (has("fs")) {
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
    saveFails("an undeclared length past maxBytes fails, and leaves no partial file",
      vmap({ { "maxBytes", Value(100) } }), Value::undef(), Value::undef(), "binary_too_large",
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
  } else {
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
    Value data = params(s.point);
    if (!s.slot.empty()) map_put(data, "$action", Value(s.slot));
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

  if (has("fs")) {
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
  } else {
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
  if (!has("fs") && !has("stream")) return;
  std::string content = std::string("part\0\xFF", 6) + s.entity;
  run(s.entity, "a multipart body streams its file part", [&]() {
    auto sdk = client();
    std::string dir;
    BinarySource src;
    if (has("fs")) {
      dir = tmpdir();
      writeFile(dir + "/part.bin", content);
      src = binary::path(*sdk, dir + "/part.bin", std::nullopt, std::string("application/octet-stream"));
    } else {
      auto done = std::make_shared<bool>(false);
      src = binary::stream(*sdk, [content, done]() -> std::optional<std::string> {
        if (*done) return std::nullopt;
        *done = true;
        return content;
      }, -1, std::string("part.bin"));
    }
    Value data = params(s.point);
    if (!s.slot.empty()) map_put(data, "$action", Value(s.slot));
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

}  // namespace

int main() {
  std::cout << "binary: the listener is a supplied system.fetch, in memory\n";
  findSlots();
  for (const auto& s : READS) readCases(s);
  for (const auto& s : WRITES) writeCases(s);
  for (const auto& s : PARTS) partCase(s);
  std::cout << "binary: ran " << RAN << " case(s), " << FAILED << " failed\n";
  if (0 == RAN) std::cerr << "binary: this SDK has no binary slot to drive\n";
  return 0 < RAN && 0 == FAILED ? 0 : 1;
}
