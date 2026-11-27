// The binary feature's digest plugin (mirrors DigestPlugin.ts): SHA-256 and
// SHA-512 for a download's digest field and an upload's Repr-Digest. The
// hashes are this header's own (FIPS 180-4), so no library is linked; the
// suite checks the published test vectors.

#ifndef SDK_FEATURE_BINARY_DIGEST_PLUGIN_HPP
#define SDK_FEATURE_BINARY_DIGEST_PLUGIN_HPP

#include <cstdint>
#include <cstring>
#include <memory>
#include <optional>
#include <string>

#include "../../BinaryFeature.hpp"

namespace sdk {
namespace binarydigest {

struct Sha {
  bool wide; // SHA-512
  uint32_t h32[8];
  uint64_t h64[8];
  uint8_t block[128];
  size_t used;
  uint64_t total;
};

inline const uint32_t K32[64] = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

inline const uint64_t K64[80] = {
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

#define ROR32(x, n) (((x) >> (n)) | ((x) << (32 - (n))))
#define ROR64(x, n) (((x) >> (n)) | ((x) << (64 - (n))))

inline void block32(Sha* s, const uint8_t* p) {
  uint32_t w[64];
  for (int i = 0; i < 16; i++) {
    w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 |
      (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
  }
  for (int i = 16; i < 64; i++) {
    uint32_t s0 = ROR32(w[i - 15], 7) ^ ROR32(w[i - 15], 18) ^ (w[i - 15] >> 3);
    uint32_t s1 = ROR32(w[i - 2], 17) ^ ROR32(w[i - 2], 19) ^ (w[i - 2] >> 10);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }
  uint32_t a = s->h32[0], b = s->h32[1], c = s->h32[2], d = s->h32[3];
  uint32_t e = s->h32[4], f = s->h32[5], g = s->h32[6], h = s->h32[7];
  for (int i = 0; i < 64; i++) {
    uint32_t t1 = h + (ROR32(e, 6) ^ ROR32(e, 11) ^ ROR32(e, 25)) + ((e & f) ^ (~e & g)) + K32[i] + w[i];
    uint32_t t2 = (ROR32(a, 2) ^ ROR32(a, 13) ^ ROR32(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
    h = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
  }
  s->h32[0] += a; s->h32[1] += b; s->h32[2] += c; s->h32[3] += d;
  s->h32[4] += e; s->h32[5] += f; s->h32[6] += g; s->h32[7] += h;
}

inline void block64(Sha* s, const uint8_t* p) {
  uint64_t w[80];
  for (int i = 0; i < 16; i++) {
    w[i] = 0;
    for (int j = 0; j < 8; j++) w[i] = w[i] << 8 | p[8 * i + j];
  }
  for (int i = 16; i < 80; i++) {
    uint64_t s0 = ROR64(w[i - 15], 1) ^ ROR64(w[i - 15], 8) ^ (w[i - 15] >> 7);
    uint64_t s1 = ROR64(w[i - 2], 19) ^ ROR64(w[i - 2], 61) ^ (w[i - 2] >> 6);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }
  uint64_t a = s->h64[0], b = s->h64[1], c = s->h64[2], d = s->h64[3];
  uint64_t e = s->h64[4], f = s->h64[5], g = s->h64[6], h = s->h64[7];
  for (int i = 0; i < 80; i++) {
    uint64_t t1 = h + (ROR64(e, 14) ^ ROR64(e, 18) ^ ROR64(e, 41)) + ((e & f) ^ (~e & g)) + K64[i] + w[i];
    uint64_t t2 = (ROR64(a, 28) ^ ROR64(a, 34) ^ ROR64(a, 39)) + ((a & b) ^ (a & c) ^ (b & c));
    h = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
  }
  s->h64[0] += a; s->h64[1] += b; s->h64[2] += c; s->h64[3] += d;
  s->h64[4] += e; s->h64[5] += f; s->h64[6] += g; s->h64[7] += h;
}

inline void sha_update(Sha* s, const uint8_t* data, size_t len) {
  size_t size = s->wide ? 128 : 64;
  s->total += len;
  while (0 < len) {
    size_t take = size - s->used < len ? size - s->used : len;
    memcpy(s->block + s->used, data, take);
    s->used += take;
    data += take;
    len -= take;
    if (s->used == size) {
      if (s->wide) block64(s, s->block);
      else block32(s, s->block);
      s->used = 0;
    }
  }
}

inline std::string base64(const uint8_t* in, size_t n) {
  static const char ALPHA[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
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

inline std::string sha_finish(Sha* s) {
  size_t size = s->wide ? 128 : 64;
  size_t lenbytes = s->wide ? 16 : 8;
  uint64_t bits = s->total * 8;
  uint8_t pad[256];
  size_t padlen = size - ((s->used + lenbytes) % size);
  if (0 == padlen) padlen = size;
  memset(pad, 0, sizeof(pad));
  pad[0] = 0x80;
  for (int i = 0; i < 8; i++) pad[padlen + lenbytes - 1 - i] = (uint8_t)(bits >> (8 * i));
  uint64_t total = s->total;
  sha_update(s, pad, padlen + lenbytes);
  s->total = total;
  uint8_t out[64];
  size_t outlen = s->wide ? 64 : 32;
  for (size_t i = 0; i < 8; i++) {
    if (s->wide) {
      for (int j = 0; j < 8; j++) out[8 * i + j] = (uint8_t)(s->h64[i] >> (56 - 8 * j));
    } else {
      for (int j = 0; j < 4; j++) out[4 * i + j] = (uint8_t)(s->h32[i] >> (24 - 8 * j));
    }
  }
  return base64(out, outlen);
}

} // namespace binarydigest

// Digest field algorithm names. MD5 is not one.
inline std::shared_ptr<BinaryPlugin> binaryDigestPlugin() {
  static const uint32_t H256[8] = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 };
  static const uint64_t H512[8] = { 0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL,
    0x3c6ef372fe94f82bULL, 0xa54ff53a5f1d36f1ULL, 0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL,
    0x1f83d9abfb41bd6bULL, 0x5be0cd19137e2179ULL };
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "digest";
  p->hasher = [](const std::string& algorithm) -> std::optional<BinaryHasher> {
    bool wide = "sha-512" == algorithm;
    if (!wide && "sha-256" != algorithm) return std::nullopt;
    auto s = std::make_shared<binarydigest::Sha>();
    s->wide = wide;
    std::memcpy(s->h32, H256, sizeof(H256));
    std::memcpy(s->h64, H512, sizeof(H512));
    BinaryHasher h;
    h.update = [s](const std::string& chunk) {
      binarydigest::sha_update(s.get(), reinterpret_cast<const uint8_t*>(chunk.data()), chunk.size());
    };
    h.finish = [s]() { return binarydigest::sha_finish(s.get()); };
    return h;
  };
  return p;
}

} // namespace sdk

#endif // SDK_FEATURE_BINARY_DIGEST_PLUGIN_HPP
