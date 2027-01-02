// Every binary slot this SDK has, moved through the binary feature against a
// loopback listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to (mirrors
// tm/ts/test/feature/binary/Binary.test.ts). The slots come from the
// client's own config, so no case names an entity. The listener is a child
// process per case; what arrived comes back through a pipe.

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "ctest.h"
#include "ascii.h"
#include "../../../utility/codec/index.h"
#include "../../../feature/binary/BinaryFeature.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)

int main(void) {
  printf("binary: skipped, this platform has no POSIX sockets\n");
  return 0;
}

#else

#if !CODEC_HAS_HANDLE
// The handle is generated only for an SDK that declares a slot. Without one
// the slot blocks find nothing to call these on, and the session block runs.
static PNError* no_slot(PNError** err) {
  if (NULL != err) *err = pn_error_new("binary_slot_unknown", "This SDK declares no binary slot.");
  return NULL;
}
BinaryHandle entity_binary(Entity* e, const char* slot) {
  BinaryHandle h = { e, NULL == slot ? "" : slot, NULL };
  return h;
}
uint8_t* binary_handle_bytes(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl, size_t* len,
                             PNError** err) {
  (void)h; (void)opts; (void)ctrl; (void)len;
  no_slot(err);
  return NULL;
}
Entity* binary_handle_put(BinaryHandle* h, BinarySource source, voxgig_value* opts,
                          voxgig_value* ctrl, PNError** err) {
  (void)h; (void)source; (void)opts; (void)ctrl;
  no_slot(err);
  return NULL;
}
BinaryReadStream* binary_handle_stream(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                                       PNError** err) {
  (void)h; (void)opts; (void)ctrl;
  no_slot(err);
  return NULL;
}
BinaryReadStream* binary_handle_open(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                                     PNError** err) {
  return binary_handle_stream(h, opts, ctrl, err);
}
Entity* binary_handle_pipe(BinaryHandle* h, BinarySinkFn sink, void* user, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err) {
  (void)h; (void)sink; (void)user; (void)opts; (void)ctrl;
  no_slot(err);
  return NULL;
}
Entity* binary_handle_save(BinaryHandle* h, const char* path, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err) {
  (void)h; (void)path; (void)opts; (void)ctrl;
  no_slot(err);
  return NULL;
}
Entity* binary_handle_save_into(BinaryHandle* h, const char* dir, voxgig_value* opts,
                                voxgig_value* ctrl, PNError** err) {
  return binary_handle_save(h, dir, opts, ctrl, err);
}
Entity* binary_handle_save_resume(BinaryHandle* h, const char* path,
                                  const BinaryResumeToken* token, voxgig_value* opts,
                                  voxgig_value* ctrl, PNError** err) {
  (void)token;
  return binary_handle_save(h, path, opts, ctrl, err);
}
bool binary_handle_info(BinaryHandle* h, BinaryInfo* out, PNError** err) {
  (void)h; (void)out;
  no_slot(err);
  return false;
}
BinaryResumeToken* binary_handle_token(BinaryHandle* h, PNError** err) {
  (void)h;
  no_slot(err);
  return NULL;
}
#endif

#include <arpa/inet.h>
#include <math.h>
#include <pthread.h>
#include <time.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define SIZE 70000
#define ETAG "\"v1\""
#define BURST 200000
#define LONG_FILE 336000000

typedef struct {
  char* data;
  size_t len;
} Bytes;

static void add(Bytes* b, const void* s, size_t n) {
  b->data = (char*)realloc(b->data, b->len + n + 1);
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = '\0';
}

static void adds(Bytes* b, const char* s) { add(b, s, strlen(s)); }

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

// ---- the file a url serves -----------------------------------------------------

static uint8_t* file_of(const char* url) {
  uint8_t* buf = (uint8_t*)malloc(SIZE);
  size_t n = strlen(url);
  for (size_t i = 0; i < SIZE; i++) buf[i] = (uint8_t)((i * 7 + n) & 255);
  return buf;
}

// ---- slots ---------------------------------------------------------------------

typedef struct {
  char entity[64];
  char slot[64];
  char op[16];
  char url[256];
  char media[96];
  char field[64];
  voxgig_value* point;
} Slot;

static Slot READS[32], WRITES[32], PARTS[32];
static size_t NREAD = 0, NWRITE = 0, NPART = 0;

static void url_of(voxgig_value* point, char* out, size_t cap) {
  size_t o = 0;
  voxgig_value* parts = getp(point, "parts");
  voxgig_list* pl = voxgig_is_list(parts) ? voxgig_as_list(parts) : NULL;
  for (size_t i = 0; NULL != pl && i < pl->len && o + 2 < cap; i++) {
    const char* p = voxgig_is_string(pl->items[i]) ? voxgig_as_string(pl->items[i]) : "";
    o += (size_t)snprintf(out + o, cap - o, "/%s", '{' == p[0] ? "p1" : p);
  }
  out[o] = '\0';
}

static voxgig_value* path_params(voxgig_value* point) {
  voxgig_value* out = voxgig_new_map();
  voxgig_value* parts = getp(point, "parts");
  voxgig_list* pl = voxgig_is_list(parts) ? voxgig_as_list(parts) : NULL;
  for (size_t i = 0; NULL != pl && i < pl->len; i++) {
    const char* p = voxgig_is_string(pl->items[i]) ? voxgig_as_string(pl->items[i]) : "";
    size_t n = strlen(p);
    if (2 < n && '{' == p[0] && '}' == p[n - 1]) {
      char name[128];
      snprintf(name, sizeof(name), "%.*s", (int)(n - 2), p + 1);
      setp(out, name, v_str("p1"));
    }
  }
  return out;
}

// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
static voxgig_value* params(voxgig_value* point) {
  voxgig_value* out = path_params(point);
  voxgig_value* exist = getp(getp(point, "select"), "exist");
  voxgig_list* xl = voxgig_is_list(exist) ? voxgig_as_list(exist) : NULL;
  for (size_t i = 0; NULL != xl && i < xl->len; i++) {
    if (voxgig_is_string(xl->items[i]) && v_is_noval(getp(out, voxgig_as_string(xl->items[i])))) {
      setp(out, voxgig_as_string(xl->items[i]), v_str("p1"));
    }
  }
  return out;
}

// Headers that state a transfer's length, range or condition.
static bool is_transfer(const char* header) {
  static const char* const TRANSFER[] = { "accept-encoding", "content-length", "if-match",
    "if-none-match", "if-range", "range", NULL };
  bool set = false;
  for (size_t i = 0; NULL != TRANSFER[i]; i++) set = set || 0 == ascii_casecmp(TRANSFER[i], header);
  return set;
}

// Headers that the client, a transfer, or a feature that is on, sends by itself.
static bool is_set(const char* header) {
  static const char* const SENT[] = { "accept", "content-digest", "content-type", "cookie",
    "idempotency-key", "repr-digest", "traceparent", "user-agent", "x-client-id", "x-request-id",
    "x-span-id", "x-trace-id", NULL };
  bool set = is_transfer(header);
  for (size_t i = 0; NULL != SENT[i]; i++) set = set || 0 == ascii_casecmp(SENT[i], header);
  voxgig_value* own = getp(getp(shared_config(), "options"), "headers");
  for (size_t i = 0; voxgig_is_map(own) && i < voxgig_as_map(own)->len; i++) {
    set = set || 0 == ascii_casecmp(voxgig_as_map(own)->entries[i].key, header);
  }
  return set;
}

static voxgig_list* listed(voxgig_value* val) {
  return voxgig_is_list(val) ? voxgig_as_list(val) : NULL;
}

static voxgig_list* declared(voxgig_value* point, const char* kind) {
  return listed(getpath2(point, "args", kind));
}

static const char* wire_of(voxgig_value* arg) {
  const char* wire = get_str(arg, "orig");
  return NULL == wire || '\0' == wire[0] ? get_str(arg, "name") : wire;
}

static voxgig_list* points_of(const char* entity, const char* op) {
  voxgig_value* ops = getpath2(getp(shared_config(), "entity"), entity, "op");
  return listed(getpath2(ops, op, "points"));
}

// Whether a call reaches a slot's endpoint without a transfer header, for which the
// suite has no value: else it is left out, by name. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
static bool reached(const Slot* s) {
  voxgig_list* points = points_of(s->entity, s->op);
  voxgig_list* headers = declared(s->point, "header");
  voxgig_list* exist = listed(getpath2(s->point, "select", "exist"));
  size_t rivals = 0;
  for (size_t i = 0; NULL != points && i < points->len; i++) {
    if ('\0' != s->slot[0] || NULL == get_str(getp(points->items[i], "select"), "$action")) rivals++;
  }
  for (size_t i = 0; 1 < rivals && NULL != headers && i < headers->len; i++) {
    const char* wire = wire_of(headers->items[i]);
    bool needed = false;
    for (size_t k = 0; NULL != exist && k < exist->len; k++) {
      needed = needed || v_str_eq(exist->items[k], get_str(headers->items[i], "name"));
    }
    if (needed && is_transfer(wire)) {
      printf("binary: %s.%s%s%s left out, its endpoint requires %s\n", s->entity, s->op,
        '\0' == s->slot[0] ? "" : ":", s->slot, wire);
      return false;
    }
  }
  return true;
}

static size_t keep_reached(Slot* slots, size_t n) {
  size_t kept = 0;
  for (size_t i = 0; i < n; i++) {
    if (reached(&slots[i])) slots[kept++] = slots[i];
  }
  return kept;
}

// What a slot's entity holds: what the endpoint requires, less each transfer header, and
// less any other header sent by itself where the endpoint is its operation's only one.
static voxgig_value* held_by(const Slot* s) {
  voxgig_value* out = params(s->point);
  voxgig_list* points = points_of(s->entity, s->op);
  voxgig_list* headers = declared(s->point, "header");
  bool lone = NULL != points && 1 == points->len;
  for (size_t i = 0; NULL != headers && i < headers->len; i++) {
    const char* wire = wire_of(headers->items[i]);
    if (lone ? is_set(wire) : is_transfer(wire)) {
      voxgig_delprop(out, v_str(get_str(headers->items[i], "name")));
    }
  }
  return out;
}

// A block that needs what this SDK lacks is left out, and says so once, with
// its counted line at zero.
static void lacking(const char* block, const char* why) {
  printf("binary: %s%sskipped, %s\n", block, '\0' == block[0] ? "" : " ", why);
  printf("binary: %s%sran 0 case(s), 0 failed\n", block, '\0' == block[0] ? "" : " ");
}

#define NO_READ "this SDK declares no binary slot to read"
#define ONLY_SESSIONS "this SDK declares no binary slot, only upload sessions"

// The data a call on the slot's point carries, its selector's action with it.
static voxgig_value* call_data(const Slot* s) {
  voxgig_value* data = params(s->point);
  if ('\0' != s->slot[0]) setp(data, "$action", v_str(s->slot));
  return data;
}

static int key_cmp(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

static const char** sorted_keys(voxgig_value* map, size_t* n) {
  *n = voxgig_is_map(map) ? voxgig_as_map(map)->len : 0;
  const char** keys = (const char**)malloc((*n + 1) * sizeof(char*));
  for (size_t i = 0; i < *n; i++) keys[i] = voxgig_as_map(map)->entries[i].key;
  qsort(keys, *n, sizeof(char*), key_cmp);
  return keys;
}

static bool is_binary(voxgig_value* side) {
  bool b = false;
  return v_str_eq(getp(side, "kind"), "raw") && get_bool(side, "binary", &b) && b;
}

// A slot is the generator's: the entity's own table names it, and the config
// holds the point each of its directions runs on.
static bool slotted(const BinarySlotDef* defs, size_t n, const char* op, const char* action) {
  for (size_t i = 0; NULL != defs && i < n; i++) {
    const char* way = 0 == strcmp(op, "load") ? defs[i].read : defs[i].write;
    if (0 == strcmp(defs[i].action, action) && NULL != way && 0 == strcmp(way, op)) return true;
  }
  return false;
}

// A client that only reports what the SDK declares. One that cannot be built
// fails the suite, rather than reading as an SDK with no binary slot.
static ProjectNameSDK* probe_client(void) {
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(cmap(2, "base", v_str("http://127.0.0.1:1"),
    "auth", cmap(1, "active", v_bool(false)))), &err);
  if (NULL == sdk) {
    fprintf(stderr, "binary: no probe client: %s\n", NULL == err ? "" : err->msg);
    abort();
  }
  return sdk;
}

static void find_slots(void) {
  voxgig_value* entities = getp(shared_config(), "entity");
  ProjectNameSDK* probe = probe_client();
  size_t ne = 0;
  const char** enames = sorted_keys(entities, &ne);
  for (size_t i = 0; i < ne; i++) {
    Entity* e = sdk_entity(probe, enames[i], NULL);
    size_t nd = 0;
    const BinarySlotDef* defs = NULL == e || NULL == e->vt->binary_slots ? NULL :
      e->vt->binary_slots(e, &nd);
    voxgig_value* ops = getp(getp(entities, enames[i]), "op");
    size_t no = 0;
    const char** onames = sorted_keys(ops, &no);
    for (size_t j = 0; j < no; j++) {
      const char* op = onames[j];
      bool writes = 0 == strcmp(op, "update") || 0 == strcmp(op, "patch") ||
        0 == strcmp(op, "create");
      voxgig_value* points = getp(getp(ops, op), "points");
      voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
      for (size_t k = 0; NULL != pl && k < pl->len; k++) {
        voxgig_value* point = pl->items[k];
        const char* action = get_str(getp(point, "select"), "$action");
        Slot one;
        memset(&one, 0, sizeof(one));
        snprintf(one.entity, sizeof(one.entity), "%s", enames[i]);
        snprintf(one.slot, sizeof(one.slot), "%s", NULL == action ? "" : action);
        snprintf(one.op, sizeof(one.op), "%s", op);
        url_of(point, one.url, sizeof(one.url));
        one.point = point;
        if (0 == strcmp(op, "load") && is_binary(getp(point, "response")) &&
            slotted(defs, nd, op, one.slot) && NREAD < 32) {
          snprintf(one.media, sizeof(one.media), "%s", get_str(getp(point, "response"), "media"));
          READS[NREAD++] = one;
        }
        if (writes && is_binary(getp(point, "body")) && slotted(defs, nd, op, one.slot) &&
            NWRITE < 32) {
          bool seen = false;
          for (size_t w = 0; w < NWRITE; w++) {
            seen = seen || (0 == strcmp(WRITES[w].entity, one.entity) &&
              0 == strcmp(WRITES[w].slot, one.slot));
          }
          if (!seen) WRITES[NWRITE++] = one;
        }
        voxgig_value* body = getp(point, "body");
        voxgig_value* fields = getp(body, "fields");
        voxgig_list* fl = voxgig_is_list(fields) ? voxgig_as_list(fields) : NULL;
        for (size_t f = 0; writes && v_str_eq(getp(body, "kind"), "multipart") && NULL != fl &&
             f < fl->len; f++) {
          bool b = false;
          if (get_bool(fl->items[f], "binary", &b) && b && NPART < 32 && '\0' == one.field[0]) {
            snprintf(one.field, sizeof(one.field), "%s", get_str(fl->items[f], "name"));
            PARTS[NPART++] = one;
          }
        }
      }
    }
    free(onames);
  }
  free(enames);
  NREAD = keep_reached(READS, NREAD);
  NWRITE = keep_reached(WRITES, NWRITE);
  NPART = keep_reached(PARTS, NPART);
}

// ---- the listener ----------------------------------------------------------------

static int LISTEN = -1;
static int PORT = 0;
static pid_t SERVER = -1;
static int PIPE_IN = -1;
static char FAULT[16] = "";
static char NAME[128] = "take.bin";

typedef struct {
  char method[16];
  char url[256];
  Bytes head;
  Bytes body;
} Arrival;

static Arrival ARRIVED[16];
static size_t NARRIVED = 0;

static const char* media_for(const char* url) {
  for (size_t i = 0; i < NREAD; i++) {
    if (0 == strcmp(READS[i].url, url)) return READS[i].media;
  }
  return "application/octet-stream";
}

static const char* header_in(const char* head, const char* name, char* out, size_t cap) {
  size_t n = strlen(name);
  out[0] = '\0';
  for (const char* line = strstr(head, "\r\n"); NULL != line; line = strstr(line + 2, "\r\n")) {
    if (0 == ascii_ncasecmp(line + 2, name, n) && ':' == line[2 + n]) {
      const char* v = line + 3 + n;
      while (' ' == *v) v++;
      size_t len = strcspn(v, "\r");
      if (len >= cap) len = cap - 1;
      memcpy(out, v, len);
      out[len] = '\0';
      return out;
    }
  }
  return NULL;
}

static void write_all(int fd, const void* data, size_t n) {
  const char* p = (const char*)data;
  while (0 < n) {
    ssize_t w = write(fd, p, n);
    if (w <= 0) return;
    p += w;
    n -= (size_t)w;
  }
}

static ssize_t fill(int c, Bytes* req) {
  char chunk[16384];
  ssize_t r = read(c, chunk, sizeof(chunk));
  if (0 < r) add(req, chunk, (size_t)r);
  return r;
}

static void serve_one(int c, int out) {
  Bytes req = { NULL, 0 };
  char* end = NULL;
  while (NULL == req.data || NULL == (end = strstr(req.data, "\r\n\r\n"))) {
    if (fill(c, &req) <= 0) return;
  }
  size_t hlen = (size_t)(end - req.data) + 4;
  char hv[256];
  Bytes body = { NULL, 0 };
  if (NULL != header_in(req.data, "transfer-encoding", hv, sizeof(hv))) {
    size_t at = hlen;
    for (;;) {
      char* lf;
      while (NULL == (lf = memchr(req.data + at, '\n', req.len - at))) {
        if (fill(c, &req) <= 0) goto done;
      }
      size_t size = (size_t)strtoul(req.data + at, NULL, 16);
      at = (size_t)(lf - req.data) + 1;
      if (0 == size) break;
      while (req.len < at + size + 2) {
        if (fill(c, &req) <= 0) goto done;
      }
      add(&body, req.data + at, size);
      at += size + 2;
    }
  } else {
    size_t want = NULL != header_in(req.data, "content-length", hv, sizeof(hv))
      ? (size_t)strtoul(hv, NULL, 10) : 0;
    while (req.len < hlen + want) {
      if (fill(c, &req) <= 0) break;
    }
    add(&body, req.data + hlen, req.len - hlen < want ? req.len - hlen : want);
  }
done:;
  uint32_t lens[2] = { (uint32_t)hlen, (uint32_t)body.len };
  write_all(out, lens, sizeof(lens));
  write_all(out, req.data, hlen);
  write_all(out, body.data, body.len);

  char method[16] = "";
  char url[256] = "";
  sscanf(req.data, "%15s %255s", method, url);
  char* q = strchr(url, '?');
  if (NULL != q) *q = '\0';

  Bytes res = { NULL, 0 };
  char line[512];
  if (0 != strcmp(method, "GET")) {
    bool fail = (NULL != header_in(req.data, "if-match", hv, sizeof(hv)) && 0 != strcmp(hv, ETAG)) ||
      (NULL != header_in(req.data, "if-none-match", hv, sizeof(hv)) && 0 == strcmp(hv, "*"));
    const char* json = fail ? "{\"error\":\"precondition\"}" : "{\"id\":\"p1\"}";
    snprintf(line, sizeof(line), "HTTP/1.1 %s\r\ncontent-type: application/json\r\n%s"
      "content-length: %zu\r\nconnection: close\r\n\r\n", fail ? "412 Precondition Failed" : "200 OK",
      fail ? "" : "etag: \"v2\"\r\n", strlen(json));
    adds(&res, line);
    adds(&res, json);
    write_all(c, res.data, res.len);
    return;
  }

  uint8_t* file = file_of(url);
  snprintf(line, sizeof(line), "content-type: %s\r\netag: " ETAG "\r\naccept-ranges: bytes\r\n",
    0 == strcmp(FAULT, "wrongtype") ? "text/html" : media_for(url));
  Bytes heads = { NULL, 0 };
  adds(&heads, line);
  bool printable = true;
  for (const char* p = NAME; *p; p++) printable = printable && 0x20 <= (unsigned char)*p && 0x7f > (unsigned char)*p;
  if (printable) {
    adds(&heads, "content-disposition: attachment; filename=\"");
    for (const char* p = NAME; *p; p++) {
      if ('"' == *p || '\\' == *p) adds(&heads, "\\");
      add(&heads, p, 1);
    }
    adds(&heads, "\"\r\n");
  } else {
    adds(&heads, "content-disposition: attachment; filename*=UTF-8''");
    for (const unsigned char* p = (const unsigned char*)NAME; *p; p++) {
      char enc[4];
      if (ascii_alnum(*p) || NULL != strchr("-._~", *p)) add(&heads, p, 1);
      else {
        snprintf(enc, sizeof(enc), "%%%02X", *p);
        adds(&heads, enc);
      }
    }
    adds(&heads, "\r\n");
  }
  char field[160];
  if (0 != strcmp(FAULT, "nodigest") && 0 != strcmp(FAULT, "sha512") && 0 != strcmp(FAULT, "cut") &&
      0 != strcmp(FAULT, "burst") && 0 != strcmp(FAULT, "long")) {
    if (0 == strcmp(FAULT, "corrupt")) digest_field(0, (const uint8_t*)"x", 1, field);
    else digest_field(0, file, SIZE, field);
    adds(&heads, "repr-digest: ");
    adds(&heads, field);
    adds(&heads, "\r\n");
  }
  if (0 == strcmp(FAULT, "sha512")) {
    digest_field(1, file, SIZE, field);
    adds(&heads, "content-digest: ");
    adds(&heads, field);
    adds(&heads, "\r\n");
  }

  long a = -1, b = -1;
  bool ranged = NULL != header_in(req.data, "range", hv, sizeof(hv)) && 0 != strcmp(FAULT, "norange");
  if (ranged) {
    if (1 == sscanf(hv, "bytes=-%ld", &b)) {
      a = SIZE - b;
      b = SIZE - 1;
    } else if (2 != sscanf(hv, "bytes=%ld-%ld", &a, &b)) {
      ranged = false;
    }
    if (b > SIZE - 1) b = SIZE - 1;
    if (0 == strcmp(FAULT, "badrange")) {
      a += 1;
      b += 1;
    }
  }
  if (ranged) {
    snprintf(line, sizeof(line), "HTTP/1.1 206 Partial Content\r\n%scontent-range: bytes %ld-%ld/%d\r\n"
      "content-length: %ld\r\nconnection: close\r\n\r\n", heads.data, a, b, SIZE, b - a + 1);
    adds(&res, line);
    add(&res, file + a, (size_t)(b - a + 1));
  } else if (0 == strcmp(FAULT, "gzip")) {
    snprintf(line, sizeof(line), "HTTP/1.1 200 OK\r\n%scontent-encoding: gzip\r\n"
      "content-length: 4\r\nconnection: close\r\n\r\n", heads.data);
    adds(&res, line);
    add(&res, "\x1f\x8b\x08\x00", 4);
  } else if (0 == strcmp(FAULT, "chunked")) {
    snprintf(line, sizeof(line), "HTTP/1.1 200 OK\r\n%stransfer-encoding: chunked\r\n"
      "connection: close\r\n\r\n", heads.data);
    adds(&res, line);
    snprintf(line, sizeof(line), "%x\r\n", 1000);
    adds(&res, line);
    add(&res, file, 1000);
    snprintf(line, sizeof(line), "\r\n%x\r\n", SIZE - 1000);
    adds(&res, line);
    add(&res, file + 1000, SIZE - 1000);
    adds(&res, "\r\n0\r\n\r\n");
  } else if (0 == strcmp(FAULT, "cut")) {
    snprintf(line, sizeof(line), "HTTP/1.1 200 OK\r\n%scontent-length: 1048576\r\n"
      "connection: close\r\n\r\n", heads.data);
    adds(&res, line);
    static uint8_t part[200000];
    add(&res, part, sizeof(part));
  } else if (0 == strcmp(FAULT, "burst")) {
    snprintf(line, sizeof(line), "HTTP/1.1 200 OK\r\n%scontent-length: %d\r\n"
      "connection: close\r\n\r\n", heads.data, BURST);
    adds(&res, line);
    static uint8_t burst[BURST];
    add(&res, burst, sizeof(burst));
  } else if (0 == strcmp(FAULT, "long")) {
    snprintf(line, sizeof(line), "HTTP/1.1 200 OK\r\n%scontent-length: %d\r\n"
      "connection: close\r\n\r\n", heads.data, LONG_FILE);
    write_all(c, line, strlen(line));
    static uint8_t zeros[65536];
    for (int left = LONG_FILE; 0 < left; left -= (int)sizeof(zeros)) {
      write_all(c, zeros, left < (int)sizeof(zeros) ? (size_t)left : sizeof(zeros));
    }
  } else {
    snprintf(line, sizeof(line), "HTTP/1.1 200 OK\r\n%scontent-length: %d\r\nconnection: close\r\n\r\n",
      heads.data, SIZE);
    adds(&res, line);
    add(&res, file, 0 == strcmp(FAULT, "stall") ? 1000 : SIZE);
  }
  write_all(c, res.data, res.len);
  if (0 == strcmp(FAULT, "stall")) sleep(30);
  free(file);
}

static void (*SERVE)(int c, int out) = serve_one;

static int listen_loopback(int* port) {
  struct sockaddr_in addr;
  socklen_t len = sizeof(addr);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (0 != bind(fd, (struct sockaddr*)&addr, sizeof(addr)) || 0 != listen(fd, 16)) return -1;
  getsockname(fd, (struct sockaddr*)&addr, &len);
  *port = ntohs(addr.sin_port);
  return fd;
}

// A connection the last case left before its listener took it is still
// waiting: the next listener would serve it first, as this case's own.
static void drop_waiting(void) {
  int flags = fcntl(LISTEN, F_GETFL, 0);
  fcntl(LISTEN, F_SETFL, flags | O_NONBLOCK);
  for (;;) {
    int c = accept(LISTEN, NULL, NULL);
    if (c < 0) break;
    close(c);
  }
  fcntl(LISTEN, F_SETFL, flags);
}

static void start(const char* fault, const char* name) {
  drop_waiting();
  snprintf(FAULT, sizeof(FAULT), "%s", NULL == fault ? "" : fault);
  snprintf(NAME, sizeof(NAME), "%s", NULL == name ? "take.bin" : name);
  // What arrives goes to a file, not a pipe: a pipe can hold as little as a
  // page on a loaded machine, and the server would block on a large body.
  char path[] = "/tmp/binary-arrivals-XXXXXX";
  int fds[2];
  fds[1] = mkstemp(path);
  fds[0] = open(path, O_RDONLY);
  unlink(path);
  if (fds[0] < 0 || fds[1] < 0) abort();
  SERVER = fork();
  if (0 == SERVER) {
    close(fds[0]);
    alarm(60);
    for (;;) {
      int c = accept(LISTEN, NULL, NULL);
      if (c < 0) _exit(1);
      SERVE(c, fds[1]);
      close(c);
    }
  }
  close(fds[1]);
  PIPE_IN = fds[0];
  NARRIVED = 0;
}

static void read_exact(int fd, void* out, size_t n) {
  char* p = (char*)out;
  while (0 < n) {
    ssize_t r = read(fd, p, n);
    if (r <= 0) {
      memset(p, 0, n);
      return;
    }
    p += r;
    n -= (size_t)r;
  }
}

// Stops the listener and takes what arrived.
static void stop(void) {
  for (size_t i = 0; i < NARRIVED; i++) {
    free(ARRIVED[i].head.data);
    free(ARRIVED[i].body.data);
  }
  NARRIVED = 0;
  kill(SERVER, SIGKILL);
  waitpid(SERVER, NULL, 0);
  for (;;) {
    uint32_t lens[2];
    ssize_t r = read(PIPE_IN, lens, sizeof(lens));
    if ((ssize_t)sizeof(lens) != r || NARRIVED >= 16) break;
    Arrival* a = &ARRIVED[NARRIVED++];
    memset(a, 0, sizeof(*a));
    a->head.data = (char*)calloc(1, lens[0] + 1);
    a->head.len = lens[0];
    read_exact(PIPE_IN, a->head.data, lens[0]);
    a->body.data = (char*)calloc(1, lens[1] + 1);
    a->body.len = lens[1];
    read_exact(PIPE_IN, a->body.data, lens[1]);
    sscanf(a->head.data, "%15s %255s", a->method, a->url);
  }
  close(PIPE_IN);
}

static const char* arrived_header(size_t i, const char* name, char* out, size_t cap) {
  if (i >= NARRIVED) return NULL;
  return header_in(ARRIVED[i].head.data, name, out, cap);
}

// ---- clients and handles -------------------------------------------------------

static char BASE[64];

// The listener finds a file by its route, to which a project may add a prefix.
static ProjectNameSDK* client(voxgig_value* opts, voxgig_value* sdkopts) {
  voxgig_value* binary = cmap(1, "active", v_bool(true));
  if (voxgig_is_map(opts)) {
    voxgig_map* m = voxgig_as_map(opts);
    for (size_t i = 0; i < m->len; i++) setp(binary, m->entries[i].key, m->entries[i].value);
  }
  voxgig_value* all = cmap(4, "base", v_str(BASE), "auth", cmap(1, "active", v_bool(false)), "feature", cmap(1, "binary", binary),
    "path", cmap(2, "prefix", v_str(""), "suffix", v_str("")));
  if (voxgig_is_map(sdkopts)) {
    voxgig_map* m = voxgig_as_map(sdkopts);
    for (size_t i = 0; i < m->len; i++) setp(all, m->entries[i].key, m->entries[i].value);
  }
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(all), &err);
  if (NULL == sdk) {
    fprintf(stderr, "binary: no client: %s\n", NULL == err ? "" : err->msg);
    abort();
  }
  return sdk;
}

static BinaryHandle handle(ProjectNameSDK* sdk, const Slot* slot, Entity** ent) {
  Entity* e = sdk_entity(sdk, slot->entity, NULL);
  e->vt->data(e, held_by(slot));
  e->vt->matchv(e, held_by(slot));
  if (NULL != ent) *ent = e;
  return entity_binary(e, '\0' == slot->slot[0] ? NULL : slot->slot);
}

static bool has(const char* plugin) {
  static ProjectNameSDK* probe = NULL;
  if (NULL == probe) probe = client(NULL, NULL);
  return binary_has_plugin(probe, plugin);
}

static bool featured(const char* name) {
  return voxgig_is_map(getp(getp(make_config(), "feature"), name));
}

// A transport that answers the listener's headers with one byte fewer than
// they declare, as the transport contract's `stream`.
typedef struct {
  uint8_t* file;
  size_t at;
} ShortBody;

static voxgig_value* short_next(void* ud, voxgig_value* arg) {
  ShortBody* b = (ShortBody*)ud;
  if (v_str_eq(arg, "cancel") || b->at >= SIZE - 1) return voxgig_new_undef();
  size_t take = SIZE - 1 - b->at < 8192 ? SIZE - 1 - b->at : 8192;
  voxgig_value* out = voxgig_new_string_n((const char*)b->file + b->at, take);
  b->at += take;
  return out;
}

static voxgig_value* short_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_value* url = voxgig_getelem(args, v_int(0), NULL);
  const char* full = voxgig_is_string(url) ? voxgig_as_string(url) : "";
  const char* path = strstr(full, "://");
  path = NULL == path ? full : strchr(path + 3, '/');
  char clean[256];
  snprintf(clean, sizeof(clean), "%s", NULL == path ? "/" : path);
  char* q = strchr(clean, '?');
  if (NULL != q) *q = '\0';
  ShortBody* b = (ShortBody*)calloc(1, sizeof(ShortBody));
  b->file = file_of(clean);
  char field[160];
  digest_field(0, b->file, SIZE, field);
  return cmap(5,
    "status", v_int(200),
    "statusText", v_str("OK"),
    "headers", cmap(4, "content-type", v_str(media_for(clean)), "content-length", v_str("70000"),
      "etag", v_str(ETAG), "repr-digest", v_str(field)),
    "json", json_thunk(voxgig_new_undef()),
    "stream", vfn(short_next, b));
}

static voxgig_value* short_opts(void) {
  return cmap(1, "system", cmap(1, "fetch", vfn(short_fetch, NULL)));
}

// ---- temp directories ------------------------------------------------------------

static char* tmpdir(void) {
  char* d = strdup("/tmp/binary-test-XXXXXX");
  if (NULL == mkdtemp(d)) abort();
  return d;
}

static size_t entries(const char* dir, char* first, size_t cap) {
  DIR* d = opendir(dir);
  size_t n = 0;
  if (NULL != first) first[0] = '\0';
  for (struct dirent* e; NULL != d && NULL != (e = readdir(d));) {
    if (0 == strcmp(e->d_name, ".") || 0 == strcmp(e->d_name, "..")) continue;
    if (0 == n && NULL != first) snprintf(first, cap, "%s", e->d_name);
    n++;
  }
  if (NULL != d) closedir(d);
  return n;
}

static void rmtree(char* dir) {
  DIR* d = opendir(dir);
  for (struct dirent* e; NULL != d && NULL != (e = readdir(d));) {
    if (0 == strcmp(e->d_name, ".") || 0 == strcmp(e->d_name, "..")) continue;
    char p[512];
    snprintf(p, sizeof(p), "%s/%s", dir, e->d_name);
    unlink(p);
  }
  if (NULL != d) closedir(d);
  rmdir(dir);
  free(dir);
}

static void write_file(const char* path, const void* data, size_t n) {
  FILE* f = fopen(path, "wb");
  fwrite(data, 1, n, f);
  fclose(f);
}

static bool file_is(const char* path, const void* data, size_t n) {
  FILE* f = fopen(path, "rb");
  if (NULL == f) return false;
  uint8_t* got = (uint8_t*)malloc(n + 1);
  size_t r = fread(got, 1, n + 1, f);
  fclose(f);
  bool same = r == n && 0 == memcmp(got, data, n);
  free(got);
  return same;
}

// ---- the cases ---------------------------------------------------------------------

static int RAN = 0;
static int FAILED = 0;
static const char* WHY = NULL;
static char WHYBUF[512];

#define EXPECT(cond, what) do { if (!(cond)) { WHY = (what); return false; } } while (0)

static bool code_is(PNError* err, const char* code) {
  if (NULL == err || 0 != strcmp(err->code, code)) {
    snprintf(WHYBUF, sizeof(WHYBUF), "wanted %s, got %s%s%s", code, NULL == err ? "none" : err->code,
      NULL == err ? "" : ": ", NULL == err ? "" : err->msg);
    return false;
  }
  return true;
}

#define EXPECT_CODE(err, code) do { if (!code_is((err), (code))) { WHY = WHYBUF; return false; } } while (0)

static void run_case(const char* label, const char* name, bool (*fn)(const Slot*), const Slot* slot,
                     const char* fault, const char* sname) {
  RAN++;
  WHY = NULL;
  start(fault, sname);
  bool ok = fn(slot);
  stop();
  if (!ok) {
    FAILED++;
    fprintf(stderr, "binary: FAIL %s: %s: %s\n", label, name, NULL == WHY ? "" : WHY);
  }
}

// R1
static bool r_bytes(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
  EXPECT(NULL == err && NULL != got, NULL == err ? "no bytes" : err->msg);
  uint8_t* want = file_of(s->url);
  bool same = SIZE == len && 0 == memcmp(got, want, SIZE);
  free(got);
  free(want);
  EXPECT(same, "the bytes differ");
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL), "no info");
  EXPECT(SIZE == info.size, "info size");
  EXPECT(0 == strcmp(info.etag, ETAG), "info etag");
  EXPECT(0 == strcmp(info.name, "take.bin"), "info name");
  EXPECT(info.verified == has("digest"), "info digest verified");
  char hv[64];
  stop();
  EXPECT(NULL != arrived_header(0, "accept-encoding", hv, sizeof(hv)) && 0 == strcmp(hv, "identity"),
    "no accept-encoding: identity");
  start(NULL, NULL);
  return true;
}

// R2
static bool r_range(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, cmap(1, "range", cmap(2, "start", v_int(10), "length",
    v_int(5))), NULL, &len, &err);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  uint8_t* want = file_of(s->url);
  bool same = 5 == len && 0 == memcmp(got, want + 10, 5);
  free(got);
  free(want);
  EXPECT(same, "the range differs");
  stop();
  char hv[64];
  EXPECT(NULL != arrived_header(0, "range", hv, sizeof(hv)) && 0 == strcmp(hv, "bytes=10-14"),
    "no range header");
  start(NULL, NULL);
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL) && info.ranged && 10 == info.start && 14 == info.end &&
    SIZE == info.total, "info range");
  return true;
}

// R3
static bool r_last(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, cmap(1, "range", cmap(1, "last", v_int(4))), NULL, &len,
    &err);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  uint8_t* want = file_of(s->url);
  bool same = 4 == len && 0 == memcmp(got, want + SIZE - 4, 4);
  free(got);
  free(want);
  EXPECT(same, "the last bytes differ");
  return true;
}

// R4
static bool r_norange(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  voxgig_value* range = cmap(2, "start", v_int(0), "length", v_int(4));
  binary_handle_bytes(&h, cmap(1, "range", range), NULL, &len, &err);
  EXPECT_CODE(err, "binary_range_ignored");
  uint8_t* got = binary_handle_bytes(&h, cmap(2, "range", range, "acceptWhole", v_bool(true)),
    NULL, &len, &err);
  free(got);
  EXPECT(NULL == err && SIZE == len, "acceptWhole did not take the whole");
  return true;
}

static bool bytes_refused(const Slot* s, voxgig_value* opts, voxgig_value* sdkopts,
                          voxgig_value* hopts, const char* code) {
  BinaryHandle h = handle(client(opts, sdkopts), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, hopts, NULL, &len, &err));
  EXPECT_CODE(err, code);
  return true;
}

// R5
static bool r_badrange(const Slot* s) {
  return bytes_refused(s, NULL, NULL, cmap(1, "range", cmap(2, "start", v_int(0), "length",
    v_int(4))), "binary_truncated");
}

// R6
static bool r_invalid(const Slot* s) {
  if (!bytes_refused(s, NULL, NULL, cmap(1, "range", cmap(2, "start", v_int(-1), "length",
      v_int(4))), "binary_range_invalid")) return false;
  stop();
  EXPECT(0 == NARRIVED, "a request was sent");
  start(NULL, NULL);
  return true;
}

// R7, R8
static bool r_type(const Slot* s) {
  return bytes_refused(s, NULL, NULL, NULL, "binary_type_unexpected");
}

// R9
static bool r_short(const Slot* s) {
  return bytes_refused(s, NULL, short_opts(), NULL, "binary_truncated");
}

// R10
static bool r_maxbuffer(const Slot* s) {
  return bytes_refused(s, NULL, cmap(1, "limit", cmap(1, "buffer", v_int(100))), NULL, "binary_too_large");
}

// R11
static bool r_corrupt(const Slot* s) {
  if (has("digest")) return bytes_refused(s, NULL, NULL, NULL, "binary_digest_mismatch");
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL) && 0 == strcmp(info.digest, "sha-256") && !info.verified,
    "an unverified digest was not reported");
  return true;
}

// R12
static bool r_sha512(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL) && 0 == strcmp(info.digest, "sha-512") &&
    info.verified == has("digest"), "the sha-512 digest");
  return true;
}

// R13
static bool r_require(const Slot* s) {
  return bytes_refused(s, cmap(1, "digest", cmap(1, "required", v_bool(true))), NULL, NULL,
    "binary_digest_required");
}

// R14
static bool r_denied(const Slot* s) {
  BinaryHandle h = handle(client(cmap(1, "read", v_bool(false)), NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  binary_handle_bytes(&h, NULL, NULL, &len, &err);
  EXPECT_CODE(err, "binary_denied");
  if (has("fs")) {
    char* dir = tmpdir();
    char file[512];
    snprintf(file, sizeof(file), "%s/kept.bin", dir);
    write_file(file, "mine", 4);
    binary_handle_save(&h, file, NULL, NULL, &err);
    rmtree(dir);
    EXPECT_CODE(err, "binary_denied");
  }
  stop();
  EXPECT(0 == NARRIVED, "a request was sent");
  start(NULL, NULL);
  return true;
}

static voxgig_value* LAST_PROGRESS = NULL;
static int PROGRESS_CALLS = 0;

static voxgig_value* progress_fn(void* ud, voxgig_value* p) {
  (void)ud;
  LAST_PROGRESS = voxgig_retain(p);
  PROGRESS_CALLS++;
  return voxgig_new_undef();
}

// R15
static bool r_progress(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  PROGRESS_CALLS = 0;
  free(binary_handle_bytes(&h, NULL, cmap(1, "progress", vfn(progress_fn, NULL)), &len, &err));
  EXPECT(NULL == err && 0 < PROGRESS_CALLS, "no progress");
  voxgig_value* p = LAST_PROGRESS;
  EXPECT(v_str_eq(getp(p, "slot"), s->slot) && v_str_eq(getp(p, "direction"), "read") &&
    SIZE == to_int(getp(p, "count")) && SIZE == to_int(getp(p, "total")) &&
    1 == to_int(getp(p, "attempt")) && v_eq(getp(p, "restarted"), v_bool(false)),
    "the last progress call");
  return true;
}

// A function value fails by answering an error map: a progress that does so
// changes nothing, and the transfer is not requested again.
static voxgig_value* failing_progress(void* ud, voxgig_value* p) {
  (void)ud; (void)p;
  PROGRESS_CALLS++;
  return cmap(2, "error", v_str("the progress callback broke"), "__err__", v_str("broke"));
}

static bool r_progress_fails(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  PROGRESS_CALLS = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, cmap(1, "progress", vfn(failing_progress, NULL)),
    &len, &err);
  free(got);
  EXPECT(NULL == err && SIZE == len, NULL == err ? "the bytes differ" : err->msg);
  EXPECT(0 < PROGRESS_CALLS, "no progress");
  stop();
  EXPECT(1 == NARRIVED, "the transfer was requested again");
  start(NULL, NULL);
  return true;
}

// H10: a 255-byte base name, ASCII or multi-byte, saves whole and leaves no
// partial, the base inside the partial's name cut at a character boundary.
static bool save_long(const Slot* s, const char* unit, size_t ulen) {
  char* dir = tmpdir();
  char name[256];
  size_t n = 0;
  while (n + ulen <= 255) {
    memcpy(name + n, unit, ulen);
    n += ulen;
  }
  while (n < 255) name[n++] = 'a';
  name[n] = '\0';
  char file[1024];
  snprintf(file, sizeof(file), "%s/%s", dir, name);
  int probe = open(file, O_WRONLY | O_CREAT | O_EXCL, 0600);
  if (probe < 0) {
    printf("binary: skip %s: this file system holds no 255-byte name\n", s->entity);
    rmtree(dir);
    return true;
  }
  close(probe);
  unlink(file);
  Entity* e = NULL;
  BinaryHandle h = handle(client(NULL, NULL), s, &e);
  PNError* err = NULL;
  uint8_t* want = file_of(s->url);
  bool ok = e == binary_handle_save(&h, file, NULL, NULL, &err) && file_is(file, want, SIZE) &&
    1 == entries(dir, NULL, 0);
  if (!ok) WHY = NULL != err ? err->msg : "the file was not saved whole, or a partial was left";
  free(want);
  rmtree(dir);
  return ok;
}

static bool r_save_long_ascii(const Slot* s) { return save_long(s, "a", 1); }

static bool r_save_long_wide(const Slot* s) { return save_long(s, "\xe2\x82\xac", 3); }

// R16
static bool r_stream(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
  EXPECT(NULL != rs, NULL == err ? "no reader" : err->msg);
  Bytes got = { NULL, 0 };
  uint8_t buf[4096];
  for (size_t n; 0 < (n = binary_read_stream_read(rs, buf, sizeof(buf), &err));) add(&got, buf, n);
  BinaryInfo info;
  bool known = binary_read_stream_info(rs, &info);
  binary_read_stream_free(rs);
  uint8_t* want = file_of(s->url);
  bool same = SIZE == got.len && 0 == memcmp(got.data, want, SIZE);
  free(want);
  free(got.data);
  EXPECT(NULL == err && same, NULL == err ? "the streamed bytes differ" : err->msg);
  EXPECT(known && SIZE == info.size, "the reader's info");
  return true;
}

// R17
static bool r_stream_short(const Slot* s) {
  BinaryHandle h = handle(client(NULL, short_opts()), s, NULL);
  PNError* err = NULL;
  BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
  EXPECT(NULL != rs, NULL == err ? "no reader" : err->msg);
  uint8_t buf[4096];
  while (0 < binary_read_stream_read(rs, buf, sizeof(buf), &err)) {}
  binary_read_stream_free(rs);
  EXPECT_CODE(err, "binary_truncated");
  return true;
}

static int collect(void* user, const uint8_t* chunk, size_t len) {
  add((Bytes*)user, chunk, len);
  return 0;
}

// R18
static bool r_pipe(const Slot* s) {
  Entity* e = NULL;
  BinaryHandle h = handle(client(NULL, NULL), s, &e);
  PNError* err = NULL;
  Bytes got = { NULL, 0 };
  Entity* r = binary_handle_pipe(&h, collect, &got, NULL, NULL, &err);
  uint8_t* want = file_of(s->url);
  bool same = SIZE == got.len && 0 == memcmp(got.data, want, SIZE);
  free(want);
  free(got.data);
  EXPECT(NULL == err && r == e, NULL == err ? "pipe did not resolve to the entity" : err->msg);
  EXPECT(same, "the piped bytes differ");
  binary_handle_pipe(&h, NULL, NULL, NULL, NULL, &err);
  EXPECT_CODE(err, "binary_sink_required");
  return true;
}

// R24
static bool r_no_stream(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  binary_handle_stream(&h, NULL, NULL, &err);
  EXPECT_CODE(err, "binary_feature_inactive");
  EXPECT(NULL != strstr(err->msg, "stream plugin"), err->msg);
  Bytes got = { NULL, 0 };
  binary_handle_pipe(&h, collect, &got, NULL, NULL, &err);
  EXPECT_CODE(err, "binary_feature_inactive");
  EXPECT(NULL != strstr(err->msg, "stream plugin"), err->msg);
  return true;
}

// R19
static bool r_save(const Slot* s) {
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/out.bin", dir);
  Entity* e = NULL;
  BinaryHandle h = handle(client(NULL, NULL), s, &e);
  PNError* err = NULL;
  uint8_t* want = file_of(s->url);
  bool ok = false;
  struct stat st;
  do {
    if (e != binary_handle_save(&h, file, NULL, NULL, &err)) { WHY = NULL == err ? "save" : err->msg; break; }
    if (!file_is(file, want, SIZE)) { WHY = "the saved file differs"; break; }
    if (0 != stat(file, &st) || 0600 != (st.st_mode & 0777)) { WHY = "the file is not 0600"; break; }
    write_file(file, "mine", 4);
    stop();
    start(NULL, NULL);
    binary_handle_save(&h, file, NULL, NULL, &err);
    if (!code_is(err, "binary_exists")) { WHY = WHYBUF; break; }
    if (!file_is(file, "mine", 4)) { WHY = "the existing file was changed"; break; }
    stop();
    if (0 != NARRIVED) { WHY = "an existing file was not refused before any request"; start(NULL, NULL); break; }
    start(NULL, NULL);
    binary_handle_save(&h, file, cmap(1, "overwrite", v_bool(true)), NULL, &err);
    if (NULL != err || !file_is(file, want, SIZE)) { WHY = "overwrite did not replace"; break; }
    if (1 != entries(dir, NULL, 0)) { WHY = "a part file was left"; break; }
    ok = true;
  } while (0);
  free(want);
  rmtree(dir);
  return ok;
}

// R20
static bool r_link(const Slot* s) {
  char* dir = tmpdir();
  char aim[512], link[512];
  snprintf(aim, sizeof(aim), "%s/aim.txt", dir);
  snprintf(link, sizeof(link), "%s/link.bin", dir);
  write_file(aim, "kept", 4);
  if (0 != symlink(aim, link)) {
    rmtree(dir);
    return true;
  }
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  binary_handle_save(&h, link, cmap(1, "overwrite", v_bool(true)), NULL, &err);
  bool kept = file_is(aim, "kept", 4);
  rmtree(dir);
  EXPECT_CODE(err, "binary_path_refused");
  EXPECT(kept, "the link's target changed");
  stop();
  EXPECT(0 == NARRIVED, "a link was not refused before any request");
  start(NULL, NULL);
  return true;
}

static bool save_fails(const Slot* s, voxgig_value* opts, voxgig_value* sdkopts, voxgig_value* ctrl,
                       const char* code) {
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/x.bin", dir);
  BinaryHandle h = handle(client(opts, sdkopts), s, NULL);
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, ctrl, &err);
  size_t left = entries(dir, NULL, 0);
  rmtree(dir);
  EXPECT_CODE(err, code);
  EXPECT(0 == left, "a partial file was left");
  return true;
}

// R21
static bool r_save_short(const Slot* s) {
  return save_fails(s, NULL, short_opts(), NULL, "binary_truncated");
}

static bool r_save_maxbytes(const Slot* s) {
  return save_fails(s, cmap(1, "size", cmap(1, "max", v_int(100))), NULL, NULL, "binary_too_large");
}

static volatile int CANCEL = 0;

static voxgig_value* cancel_fn(void* ud, voxgig_value* p) {
  (void)ud; (void)p;
  CANCEL = 1;
  return voxgig_new_undef();
}

// R22
static bool r_save_cancel(const Slot* s) {
  CANCEL = 0;
  return save_fails(s, NULL, NULL, cmap(2, "signal", binary_signal(&CANCEL), "progress",
    vfn(cancel_fn, NULL)), "request_aborted");
}

// R23
static const char* SAFE_GIVEN[] = { "../../etc/passwd", "/abs/x.wav", "C:\\dir\\y.wav", "CON.wav",
  "a\x01" "b\r\n.wav", "..", NULL };
static const char* SAFE_WANT[] = { "passwd", "x.wav", "y.wav", "_CON.wav", "ab.wav", NULL };

static int SAFE_AT = 0;

static bool r_save_into(const Slot* s) {
  char* dir = tmpdir();
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  const char* want = SAFE_WANT[SAFE_AT];
  char first[256];
  bool ok = true;
  if (NULL == want) {
    binary_handle_save_into(&h, dir, NULL, NULL, &err);
    if (!code_is(err, "binary_path_refused")) { WHY = WHYBUF; ok = false; }
    if (ok) {
      binary_handle_save_into(&h, dir, cmap(1, "name", v_str("mine.bin")), NULL, &err);
      ok = NULL == err && 1 == entries(dir, first, sizeof(first)) && 0 == strcmp(first, "mine.bin");
      if (!ok) WHY = NULL == err ? "not saved as mine.bin" : err->msg;
    }
  } else {
    binary_handle_save_into(&h, dir, NULL, NULL, &err);
    ok = NULL == err && 1 == entries(dir, first, sizeof(first)) && 0 == strcmp(first, want);
    if (!ok) {
      snprintf(WHYBUF, sizeof(WHYBUF), "saved as \"%s\" (%s)", first, NULL == err ? "" : err->msg);
      WHY = WHYBUF;
    }
    if (ok) {
      char file[512];
      snprintf(file, sizeof(file), "%s/%s", dir, want);
      uint8_t* bytes = file_of(s->url);
      ok = file_is(file, bytes, SIZE);
      free(bytes);
      if (!ok) WHY = "the saved file differs";
    }
  }
  rmtree(dir);
  return ok;
}

// R25
static bool r_no_fs(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  binary_handle_save(&h, "x", NULL, NULL, &err);
  EXPECT_CODE(err, "binary_feature_inactive");
  EXPECT(NULL != strstr(err->msg, "fs plugin"), err->msg);
  binary_handle_save_into(&h, ".", NULL, NULL, &err);
  EXPECT_CODE(err, "binary_feature_inactive");
  EXPECT(NULL != strstr(err->msg, "fs plugin"), err->msg);
  return true;
}

// ---- write cases ---------------------------------------------------------------------

static Bytes content_of(const Slot* s) {
  Bytes b = { NULL, 0 };
  add(&b, "RIFF\0\xFF", 6);
  adds(&b, s->entity);
  adds(&b, ".");
  adds(&b, s->op);
  if ('\0' != s->slot[0]) {
    adds(&b, ":");
    adds(&b, s->slot);
  }
  add(&b, "\r\n--", 4);
  return b;
}

static bool arrived_is(size_t i, const Bytes* want) {
  return i < NARRIVED && ARRIVED[i].body.len == want->len &&
    0 == memcmp(ARRIVED[i].body.data, want->data, want->len);
}

// W1
static bool w_put(const Slot* s) {
  Entity* e = NULL;
  BinaryHandle h = handle(client(NULL, NULL), s, &e);
  Bytes c = content_of(s);
  PNError* err = NULL;
  Entity* r = binary_handle_put(&h, binary_bytes(c.data, c.len, NULL, NULL), NULL, NULL, &err);
  stop();
  bool same = arrived_is(0, &c);
  free(c.data);
  start(NULL, NULL);
  EXPECT(NULL == err && r == e, NULL == err ? "put did not resolve to the entity" : err->msg);
  EXPECT(same, "the bytes did not arrive");
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL) && 0 == strcmp(info.etag, "\"v2\""), "info etag");
  return true;
}

// W2
static bool w_string(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  PNError* err = NULL;
  binary_handle_put(&h, binary_bytes("/etc/passwd", 11, NULL, NULL), NULL, NULL, &err);
  stop();
  Bytes want = { "/etc/passwd", 11 };
  bool same = arrived_is(0, &want);
  start(NULL, NULL);
  EXPECT(NULL == err && same, "a string was not sent as its content");
  return true;
}

// W3
static bool w_conditional(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  Bytes c = content_of(s);
  BinarySource src = binary_bytes(c.data, c.len, NULL, NULL);
  PNError* err = NULL;
  binary_handle_put(&h, src, cmap(1, "ifMatch", v_str("\"other\"")), NULL, &err);
  bool first = NULL != err && 412 == err->status;
  binary_handle_put(&h, src, cmap(1, "ifMatch", v_str(ETAG)), NULL, &err);
  bool second = NULL == err;
  binary_handle_put(&h, src, cmap(1, "ifNoneMatch", v_str("*")), NULL, &err);
  bool third = NULL != err && 412 == err->status;
  free(c.data);
  stop();
  char hv[64];
  bool sent = NULL != arrived_header(1, "if-match", hv, sizeof(hv)) && 0 == strcmp(hv, ETAG);
  start(NULL, NULL);
  EXPECT(first, "a failed ifMatch is not a 412");
  EXPECT(second && sent, "ifMatch was not sent");
  EXPECT(third, "ifNoneMatch * is not a 412");
  return true;
}

// W4
static bool w_denied(const Slot* s) {
  Entity* e = NULL;
  BinaryHandle h = handle(client(cmap(1, "write", v_bool(false)), NULL), s, &e);
  Bytes c = content_of(s);
  PNError* err = NULL;
  binary_handle_put(&h, binary_bytes(c.data, c.len, NULL, NULL), NULL, NULL, &err);
  bool handle_refused = code_is(err, "binary_denied");
  voxgig_value* data = call_data(s);
  BinaryField body = { "$body", binary_bytes(c.data, c.len, NULL, NULL) };
  if (0 == strcmp(s->op, "update")) entity_update_with(e, data, &body, 1, NULL, &err);
  else if (0 == strcmp(s->op, "patch")) entity_patch_with(e, data, &body, 1, NULL, &err);
  else entity_create_with(e, data, &body, 1, NULL, &err);
  bool op_refused = code_is(err, "binary_denied");
  free(c.data);
  EXPECT(handle_refused, "the handle was not refused");
  EXPECT(op_refused, WHYBUF);
  stop();
  EXPECT(0 == NARRIVED, "a request was sent");
  start(NULL, NULL);
  return true;
}

// W5
static bool w_digest(const Slot* s) {
  BinaryHandle h = handle(client(NULL, NULL), s, NULL);
  Bytes c = content_of(s);
  PNError* err = NULL;
  binary_handle_put(&h, binary_bytes(c.data, c.len, NULL, NULL), cmap(1, "digest", v_str("sha-256")),
    NULL, &err);
  char want[160];
  digest_field(0, (const uint8_t*)c.data, c.len, want);
  free(c.data);
  stop();
  char hv[160];
  bool sent = NULL != arrived_header(0, "repr-digest", hv, sizeof(hv)) && 0 == strcmp(hv, want);
  start(NULL, NULL);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(sent, "the repr-digest header differs");
  return true;
}

// W6
static bool w_path(const Slot* s) {
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/up.bin", dir);
  Bytes c = content_of(s);
  write_file(file, c.data, c.len);
  ProjectNameSDK* sdk = client(NULL, NULL);
  BinaryHandle h = handle(sdk, s, NULL);
  PNError* err = NULL;
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  bool ok = NULL == err;
  if (ok) {
    PROGRESS_CALLS = 0;
    binary_handle_put(&h, src, NULL, cmap(1, "progress", vfn(progress_fn, NULL)), &err);
    ok = NULL == err;
  }
  stop();
  char hv[32], len[32];
  snprintf(len, sizeof(len), "%zu", c.len);
  ok = ok && arrived_is(0, &c) && NULL != arrived_header(0, "content-length", hv, sizeof(hv)) &&
    0 == strcmp(hv, len) && 0 < PROGRESS_CALLS && (int64_t)c.len == to_int(getp(LAST_PROGRESS, "count"));
  if (!ok) WHY = NULL == err ? "the file did not arrive whole, with its length" : err->msg;
  start(NULL, NULL);
  binary_source_free(&src);

  char secret[512];
  snprintf(secret, sizeof(secret), "%s/secret-name.bin", dir);
  write_file(secret, c.data, c.len);
  if (ok) {
    BinarySource bad = binary_path(sdk, secret, NULL, NULL, &err);
    binary_handle_put(&h, bad, cmap(1, "ifMatch", v_str("\"other\"")), NULL, &err);
    char* text = NULL == err ? strdup("") : pn_error_str(err);
    char* json = NULL == err ? strdup("") : voxgig_jsonify(pn_error_to_value(err), NULL);
    char label[128];
    snprintf(label, sizeof(label), "%s.%s", s->entity, s->op);
    ok = NULL != err && NULL == strstr(text, label) && NULL == strstr(json, label) &&
      NULL == strstr(text, "secret-name") && NULL == strstr(json, "secret-name") &&
      NULL == strstr(err->msg, "secret-name");
    if (!ok) WHY = "a failed upload carried the file's bytes or its name";
    free(text);
    free(json);
    binary_source_free(&bad);
  }
  free(c.data);
  rmtree(dir);
  return ok;
}

typedef struct {
  const char* data;
  size_t len;
  size_t at;
} Feed;

static size_t feed(void* user, uint8_t* buf, size_t n) {
  Feed* f = (Feed*)user;
  size_t take = f->len - f->at < 3 ? f->len - f->at : 3;
  if (take > n) take = n;
  memcpy(buf, f->data + f->at, take);
  f->at += take;
  return take;
}

// W7
static bool w_stream(const Slot* s) {
  ProjectNameSDK* sdk = client(NULL, NULL);
  BinaryHandle h = handle(sdk, s, NULL);
  Bytes c = content_of(s);
  Feed f = { c.data, c.len, 0 };
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, feed, &f, -1, NULL, NULL, &err);
  bool ok = NULL == err;
  if (ok) {
    binary_handle_put(&h, src, NULL, NULL, &err);
    ok = NULL == err;
  }
  stop();
  ok = ok && arrived_is(0, &c);
  if (!ok) WHY = NULL == err ? "the stream did not arrive whole" : err->msg;
  start(NULL, NULL);
  if (ok) {
    binary_handle_put(&h, src, NULL, NULL, &err);
    ok = code_is(err, "binary_source_spent");
    if (!ok) WHY = WHYBUF;
  }
  binary_source_free(&src);
  free(c.data);
  return ok;
}

static bool w_empty(const Slot* s, ProjectNameSDK* sdk, BinarySource src, PNError* err) {
  BinaryHandle h = handle(sdk, s, NULL);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  stop();
  char len[32];
  bool ok = NULL == err && 0 < NARRIVED && 0 == ARRIVED[0].body.len &&
    NULL != arrived_header(0, "content-length", len, sizeof(len)) && 0 == strcmp(len, "0");
  if (!ok) WHY = NULL == err ? "no request with a length of zero" : err->msg;
  start(NULL, NULL);
  return ok;
}

static bool w_empty_path(const Slot* s) {
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/empty.bin", dir);
  write_file(file, "", 0);
  ProjectNameSDK* sdk = client(NULL, NULL);
  PNError* err = NULL;
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  bool ok = w_empty(s, sdk, src, err);
  rmtree(dir);
  return ok;
}

static bool w_empty_stream(const Slot* s) {
  ProjectNameSDK* sdk = client(NULL, NULL);
  Feed f = { "", 0, 0 };
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, feed, &f, 0, NULL, NULL, &err);
  return w_empty(s, sdk, src, err);
}

// W8
static bool w_no_fs(const Slot* s) {
  (void)s;
  PNError* err = NULL;
  binary_path(client(NULL, NULL), "x", NULL, NULL, &err);
  EXPECT_CODE(err, "binary_feature_inactive");
  EXPECT(NULL != strstr(err->msg, "fs plugin"), err->msg);
  return true;
}

static bool w_no_stream(const Slot* s) {
  (void)s;
  PNError* err = NULL;
  Feed f = { "", 0, 0 };
  binary_stream(client(NULL, NULL), feed, &f, -1, NULL, NULL, &err);
  EXPECT_CODE(err, "binary_feature_inactive");
  EXPECT(NULL != strstr(err->msg, "stream plugin"), err->msg);
  return true;
}

// M1
static bool m_part(const Slot* s) {
  ProjectNameSDK* sdk = client(NULL, NULL);
  Bytes c = { NULL, 0 };
  add(&c, "part\0\xFF", 6);
  adds(&c, s->entity);
  PNError* err = NULL;
  char* dir = NULL;
  Feed f = { NULL, 0, 0 };
  BinarySource src;
  if (has("fs")) {
    dir = tmpdir();
    char file[512];
    snprintf(file, sizeof(file), "%s/part.bin", dir);
    write_file(file, c.data, c.len);
    src = binary_path(sdk, file, NULL, "application/octet-stream", &err);
  } else if (has("stream")) {
    f.data = c.data;
    f.len = c.len;
    src = binary_stream(sdk, feed, &f, -1, "part.bin", NULL, &err);
  } else {
    src = binary_bytes(c.data, c.len, "part.bin", NULL);
  }
  bool ok = NULL == err;
  if (ok) {
    voxgig_value* data = call_data(s);
    BinaryField part = { s->field, src };
    Entity* e = sdk_entity(sdk, s->entity, NULL);
    if (0 == strcmp(s->op, "update")) entity_update_with(e, data, &part, 1, NULL, &err);
    else if (0 == strcmp(s->op, "patch")) entity_patch_with(e, data, &part, 1, NULL, &err);
    else entity_create_with(e, data, &part, 1, NULL, &err);
    ok = NULL == err;
  }
  stop();
  if (ok) {
    Bytes* body = 0 < NARRIVED ? &ARRIVED[0].body : NULL;
    ok = NULL != body && NULL != strstr(body->data, "filename=\"part.bin\"");
    bool found = false;
    for (size_t i = 0; NULL != body && i + c.len <= body->len && !found; i++) {
      found = 0 == memcmp(body->data + i, c.data, c.len);
    }
    ok = ok && found;
    if (!ok) WHY = "the part did not arrive with its name and content";
  } else {
    WHY = NULL == err ? "" : err->msg;
  }
  start(NULL, NULL);
  binary_source_free(&src);
  free(c.data);
  if (NULL != dir) rmtree(dir);
  return ok;
}


// ---- the store meets the feature, offline ---------------------------------------
//
// Clients in test mode, the byte store seeded, the binary feature on, no
// listener: each read slot holds 1000 bytes, byte i = (i * 13 + len(slot)).

#define SEEDED 1000

static int STORE_RAN = 0;
static int STORE_FAILED = 0;

static Bytes seed_of(const Slot* s) {
  Bytes b = { NULL, 0 };
  for (size_t i = 0; i < SEEDED; i++) {
    uint8_t byte = (uint8_t)((i * 13 + strlen(s->slot)) & 255);
    add(&b, &byte, 1);
  }
  return b;
}

static const char* key_of(const Slot* s) {
  return '\0' == s->slot[0] ? "$body" : s->slot;
}

static ProjectNameSDK* offline(const Slot* s, voxgig_value* seed, voxgig_value* sdkopts) {
  if (NULL == seed) {
    Bytes b = seed_of(s);
    seed = cmap(2, "data", voxgig_new_string_n(b.data, b.len), "type", v_str(s->media));
    free(b.data);
  }
  voxgig_value* testopts = cmap(2,
    "entity", cmap(1, s->entity, cmap(1, "p1", params(s->point))),
    "binary", cmap(1, s->entity, cmap(1, "p1", cmap(1, key_of(s), seed))));
  voxgig_value* opts = cmap(1, "feature", cmap(1, "binary", cmap(1, "active", v_bool(true))));
  if (voxgig_is_map(sdkopts)) {
    voxgig_map* m = voxgig_as_map(sdkopts);
    for (size_t i = 0; i < m->len; i++) setp(opts, m->entries[i].key, m->entries[i].value);
  }
  return test_sdk(testopts, at_path(opts));
}

static bool seeded(const uint8_t* got, size_t len, const Slot* s, size_t from, size_t n) {
  Bytes want = seed_of(s);
  bool same = NULL != got && n == len && 0 == memcmp(got, want.data + from, n);
  free(want.data);
  return same;
}

static void run_store(const char* label, const char* name, bool (*fn)(const Slot*), const Slot* s) {
  STORE_RAN++;
  WHY = NULL;
  if (!fn(s)) {
    STORE_FAILED++;
    fprintf(stderr, "binary: store FAIL %s: %s: %s\n", label, name, NULL == WHY ? "" : WHY);
  }
}

// S1
static bool s_bytes(const Slot* s) {
  BinaryHandle h = handle(offline(s, NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
  bool same = seeded(got, len, s, 0, SEEDED);
  free(got);
  EXPECT(NULL == err && same, NULL == err ? "the bytes differ from the seed" : err->msg);
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL) && SEEDED == info.size && 34 == strlen(info.etag),
    "info size and etag");
  EXPECT(info.verified == has("digest"), "info digest verified");
  return true;
}

// A slot seeded with no type is answered as the type its operation declares.
static bool s_untyped(const Slot* s) {
  Bytes b = seed_of(s);
  voxgig_value* seed = cmap(1, "data", voxgig_new_string_n(b.data, b.len));
  free(b.data);
  BinaryHandle h = handle(offline(s, seed, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
  bool same = seeded(got, len, s, 0, SEEDED);
  free(got);
  EXPECT(NULL == err && same, NULL == err ? "the bytes differ from the seed" : err->msg);
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL) && 0 == strcmp(info.type, s->media),
    "answered as another type than the operation declares");
  return true;
}

// S2
static bool s_range(const Slot* s) {
  BinaryHandle h = handle(offline(s, NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, cmap(1, "range", cmap(2, "start", v_int(10), "length",
    v_int(5))), NULL, &len, &err);
  bool same = seeded(got, len, s, 10, 5);
  free(got);
  EXPECT(NULL == err && same, NULL == err ? "the range differs" : err->msg);
  BinaryInfo info;
  EXPECT(binary_handle_info(&h, &info, NULL) && info.ranged && 10 == info.start && 14 == info.end &&
    SEEDED == info.total, "info range");
  got = binary_handle_bytes(&h, cmap(1, "range", cmap(1, "last", v_int(4))), NULL, &len, &err);
  same = seeded(got, len, s, SEEDED - 4, 4);
  free(got);
  EXPECT(NULL == err && same, NULL == err ? "the last bytes differ" : err->msg);
  return true;
}

// S3
static bool s_conditional(const Slot* s) {
  BinaryHandle h = handle(offline(s, NULL, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  BinaryInfo info;
  EXPECT(NULL == err && binary_handle_info(&h, &info, NULL), "a first read");
  char etag[128];
  snprintf(etag, sizeof(etag), "%s", info.etag);
  uint8_t* got = binary_handle_bytes(&h, cmap(1, "ifMatch", v_str(etag)), NULL, &len, &err);
  bool same = seeded(got, len, s, 0, SEEDED);
  free(got);
  EXPECT(NULL == err && same, "ifMatch with the etag reads the seed");
  binary_handle_bytes(&h, cmap(1, "ifMatch", v_str("\"other\"")), NULL, &len, &err);
  EXPECT(NULL != err && 412 == err->status, "ifMatch with another etag is a 412");
  return true;
}

// S4
static bool s_mismatch(const Slot* s) {
  Bytes b = seed_of(s);
  char* digest = sha2_base64("sha-256", (const uint8_t*)"not the content", 15);
  char field[128];
  snprintf(field, sizeof(field), "sha-256=:%s:", digest);
  free(digest);
  voxgig_value* seed = cmap(3, "data", voxgig_new_string_n(b.data, b.len), "type", v_str(s->media),
    "digest", v_str(field));
  free(b.data);
  BinaryHandle h = handle(offline(s, seed, NULL), s, NULL);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
  free(got);
  if (has("digest")) {
    EXPECT_CODE(err, "binary_digest_mismatch");
  } else {
    BinaryInfo info;
    EXPECT(NULL == err && binary_handle_info(&h, &info, NULL) && !info.verified,
      "without the digest plugin the read succeeds unverified");
  }
  return true;
}

// S5
static bool s_stream(const Slot* s) {
  BinaryHandle h = handle(offline(s, NULL, NULL), s, NULL);
  PNError* err = NULL;
  BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
  EXPECT(NULL != rs, NULL == err ? "no reader" : err->msg);
  Bytes got = { NULL, 0 };
  uint8_t buf[300];
  for (size_t n; 0 < (n = binary_read_stream_read(rs, buf, sizeof(buf), &err));) add(&got, buf, n);
  binary_read_stream_free(rs);
  bool same = seeded((const uint8_t*)got.data, got.len, s, 0, SEEDED);
  free(got.data);
  EXPECT(NULL == err && same, "stream() yields the seed");
  Bytes piped = { NULL, 0 };
  binary_handle_pipe(&h, collect, &piped, NULL, NULL, &err);
  same = seeded((const uint8_t*)piped.data, piped.len, s, 0, SEEDED);
  free(piped.data);
  EXPECT(NULL == err && same, "pipe() yields the seed");
  return true;
}

// S6
static bool s_save(const Slot* s) {
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/seed.bin", dir);
  Entity* e = NULL;
  BinaryHandle h = handle(offline(s, NULL, NULL), s, &e);
  PNError* err = NULL;
  Entity* r = binary_handle_save(&h, file, NULL, NULL, &err);
  Bytes want = seed_of(s);
  bool same = file_is(file, want.data, want.len);
  free(want.data);
  rmtree(dir);
  EXPECT(NULL == err && r == e, NULL == err ? "save did not resolve to the entity" : err->msg);
  EXPECT(same, "the saved file differs from the seed");
  return true;
}

static const Slot* write_of(const Slot* r) {
  for (size_t i = 0; i < NWRITE; i++) {
    if (0 == strcmp(WRITES[i].entity, r->entity) && 0 == strcmp(WRITES[i].slot, r->slot)) {
      return &WRITES[i];
    }
  }
  return NULL;
}

static bool s_written(BinaryHandle* h, const Bytes* want) {
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(h, NULL, NULL, &len, &err);
  bool same = NULL != got && len == want->len && 0 == memcmp(got, want->data, len);
  free(got);
  return NULL == err && same;
}

// The handle of a slot on an entity whose match serves its write too.
static BinaryHandle storing(ProjectNameSDK* sdk, const Slot* s) {
  Entity* e = NULL;
  BinaryHandle h = handle(sdk, s, &e);
  voxgig_value* match = held_by(s);
  voxgig_map* write = voxgig_as_map(held_by(write_of(s)));
  for (size_t i = 0; i < write->len; i++) setp(match, write->entries[i].key, write->entries[i].value);
  e->vt->matchv(e, match);
  return h;
}

// S7
static bool s_put(const Slot* s) {
  BinaryHandle h = storing(offline(s, NULL, NULL), s);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  BinaryInfo before;
  EXPECT(NULL == err && binary_handle_info(&h, &before, NULL), "a first read");
  Bytes c = content_of(s);
  BinarySource src = binary_bytes(c.data, c.len, NULL, s->media);
  binary_handle_put(&h, src, cmap(1, "ifMatch", v_str("\"other\"")), NULL, &err);
  bool first = NULL != err && 412 == err->status;
  binary_handle_put(&h, src, cmap(1, "ifNoneMatch", v_str("*")), NULL, &err);
  bool second = NULL != err && 412 == err->status;
  binary_handle_put(&h, src, cmap(1, "ifMatch", v_str(before.etag)), NULL, &err);
  bool third = NULL == err;
  BinaryInfo after;
  bool tagged = binary_handle_info(&h, &after, NULL) && 34 == strlen(after.etag) &&
    0 != strcmp(after.etag, before.etag);
  bool back = s_written(&h, &c);
  free(c.data);
  EXPECT(first, "ifMatch with another etag is a 412");
  EXPECT(second, "ifNoneMatch * on a written slot is a 412");
  EXPECT(third && tagged, NULL == err ? "the put took no new etag" : err->msg);
  EXPECT(back, "the content does not read back");
  return true;
}

// S8
static bool s_digest(const Slot* s) {
  BinaryHandle h = storing(offline(s, NULL, NULL), s);
  Bytes c = content_of(s);
  PNError* err = NULL;
  binary_handle_put(&h, binary_bytes(c.data, c.len, NULL, s->media),
    cmap(1, "digest", v_str("sha-256")), NULL, &err);
  bool back = NULL == err && s_written(&h, &c);
  free(c.data);
  EXPECT(back, NULL == err ? "the content does not read back" : err->msg);
  return true;
}

// S9
static bool s_stream_put(const Slot* s) {
  ProjectNameSDK* sdk = offline(s, NULL, NULL);
  BinaryHandle h = storing(sdk, s);
  Bytes c = content_of(s);
  Feed f = { c.data, c.len, 0 };
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, feed, &f, -1, NULL, NULL, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  bool back = NULL == err && s_written(&h, &c);
  binary_source_free(&src);
  free(c.data);
  EXPECT(back, NULL == err ? "the streamed content does not read back" : err->msg);
  return true;
}

// ---- the byte store, at the mock transport ---------------------------------------

typedef struct {
  int64_t status;
  voxgig_value* headers;
  voxgig_value* body;
  voxgig_value* res;
} Mock;

static Mock mock(ProjectNameSDK* sdk, const char* entity, voxgig_value* point, const char* opname,
                 voxgig_value* match, voxgig_value* headers, voxgig_value* body) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = opname;
  bool write = 0 != strcmp(opname, "load");
  cs.reqmatch = write ? NULL : match;
  cs.reqdata = write ? match : NULL;
  cs.ctrl = cmap(1, "explain", v_map());
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  ctx->op = operation_new(cmap(3, "entity", v_str(entity), "name", v_str(opname),
    "input", v_str(write ? "data" : "match")));
  ctx->point = NULL == point ? voxgig_new_undef() : point;
  voxgig_value* fetchdef = cmap(3, "method", v_str(write ? "PUT" : "GET"),
    "headers", NULL == headers ? v_map() : headers, "body", NULL == body ? voxgig_new_undef() : body);
  PNError* err = NULL;
  voxgig_value* res = utility_fetch(sdk_get_utility(sdk), ctx, "http://mock/", fetchdef, &err);
  Mock out = { to_int(getp(res, "status")), getp(res, "headers"), getp(res, "body"), res };
  if (!v_is_noval(getp(ctx->ctrl->explain, "test"))) setp(res, "explained", getp(ctx->ctrl->explain, "test"));
  return out;
}

static bool hdr_is(Mock* m, const char* name, const char* want) {
  return 0 == strcmp(response_header(m->headers, name), want);
}

static bool body_is(Mock* m, const char* want) {
  return voxgig_is_string(m->body) && voxgig_string_len(m->body) == strlen(want) &&
    0 == memcmp(voxgig_as_string(m->body), want, strlen(want));
}

static voxgig_value* hdrs(const char* a, const char* av, const char* b, const char* bv) {
  voxgig_value* h = cmap(1, a, v_str(av));
  if (NULL != b) setp(h, b, v_str(bv));
  return h;
}

static voxgig_value* abc_next(void* ud, voxgig_value* arg) {
  (void)arg;
  int* at = (int*)ud;
  const char* parts[] = { "a", "bc" };
  return *at < 2 ? v_str(parts[(*at)++]) : voxgig_new_undef();
}

static const char* MOCK_WHY = NULL;
#define MOCK(cond, what) do { if (!(cond)) { MOCK_WHY = (what); return false; } } while (0)

// The mock's own table: one read slot seeded "0123456789", text/plain.
static bool mock_table(const Slot* s) {
  voxgig_value* seed = cmap(2, "data", v_str("0123456789"), "type", v_str("text/plain"));
  ProjectNameSDK* sdk = test_sdk(cmap(2,
    "entity", cmap(1, s->entity, cmap(1, "p1", params(s->point))),
    "binary", cmap(1, s->entity, cmap(1, "p1", cmap(1, key_of(s), seed)))), NULL);
  voxgig_value* m = params(s->point);
  Mock r = mock(sdk, s->entity, s->point, "load", m, NULL, NULL);
  char digest[80];
  char* b64 = sha2_base64("sha-256", (const uint8_t*)"0123456789", 10);
  snprintf(digest, sizeof(digest), "sha-256=:%s:", b64);
  free(b64);
  char etag[64];
  snprintf(etag, sizeof(etag), "%s", response_header(r.headers, "etag"));
  MOCK(200 == r.status && body_is(&r, "0123456789") && hdr_is(&r, "content-length", "10") &&
    hdr_is(&r, "accept-ranges", "bytes") && 34 == strlen(etag) && '"' == etag[0] &&
    hdr_is(&r, "repr-digest", digest) && hdr_is(&r, "content-type", "text/plain"), "GET");
  voxgig_value* told = getp(r.res, "explained");
  MOCK(3 == voxgig_size(getp(told, "slot")) && 10 == to_int(getp(getp(told, "slot"), "size")),
    "the explain record describes the slot");

  struct { const char* range; int64_t status; const char* body; const char* cr; } ranges[] = {
    { "bytes=2-4", 206, "234", "bytes 2-4/10" }, { "bytes=7-", 206, "789", "bytes 7-9/10" },
    { "bytes=-3", 206, "789", "bytes 7-9/10" }, { "bytes=8-20", 206, "89", "bytes 8-9/10" },
    { "bytes=-20", 206, "0123456789", "bytes 0-9/10" }, { "bytes=10-", 416, NULL, "bytes */10" },
    { "bytes=-0", 416, NULL, "bytes */10" }, { "bytes=4-2", 200, "0123456789", "" },
    { "bytes=0-1,4-5", 200, "0123456789", "" },
  };
  for (size_t i = 0; i < sizeof(ranges) / sizeof(ranges[0]); i++) {
    r = mock(sdk, s->entity, s->point, "load", m, hdrs("range", ranges[i].range, NULL, NULL), NULL);
    MOCK(ranges[i].status == r.status && (NULL == ranges[i].body || body_is(&r, ranges[i].body)) &&
      hdr_is(&r, "content-range", ranges[i].cr), ranges[i].range);
  }
  r = mock(sdk, s->entity, s->point, "load", m, hdrs("range", "bytes=2-4", NULL, NULL), NULL);
  MOCK(hdr_is(&r, "content-length", "3"), "a range's content-length");

  char weak[80];
  snprintf(weak, sizeof(weak), "\"other\", W/%s", etag);
  struct { const char* name; const char* value; int64_t status; } conds[] = {
    { "if-none-match", etag, 304 }, { "if-none-match", weak, 304 }, { "if-none-match", "\"other\"", 200 },
    { "if-match", "\"other\"", 412 }, { "if-match", etag, 200 }, { "if-match", NULL, 412 },
  };
  char weakonly[80];
  snprintf(weakonly, sizeof(weakonly), "W/%s", etag);
  conds[5].value = weakonly;
  for (size_t i = 0; i < sizeof(conds) / sizeof(conds[0]); i++) {
    r = mock(sdk, s->entity, s->point, "load", m, hdrs(conds[i].name, conds[i].value, NULL, NULL),
      NULL);
    MOCK(conds[i].status == r.status, conds[i].name);
    if (304 == conds[i].status) MOCK(hdr_is(&r, "etag", etag) && !body_is(&r, "0123456789"), "304");
  }
  r = mock(sdk, s->entity, s->point, "load", m, hdrs("range", "bytes=0-0", "if-range", "\"other\""),
    NULL);
  MOCK(200 == r.status && body_is(&r, "0123456789"), "if-range another etag: the whole");
  r = mock(sdk, s->entity, s->point, "load", m, hdrs("range", "bytes=0-0", "if-range", etag), NULL);
  MOCK(206 == r.status && body_is(&r, "0"), "if-range the etag: the range");

  const Slot* w = write_of(s);
  if (NULL != w) {
    voxgig_value* d = params(w->point);
    r = mock(sdk, w->entity, w->point, w->op, d, hdrs("if-match", "\"other\"", NULL, NULL), v_str("x"));
    MOCK(412 == r.status, "PUT if-match another etag");
    r = mock(sdk, w->entity, w->point, w->op, d, hdrs("if-none-match", "*", NULL, NULL), v_str("x"));
    MOCK(412 == r.status, "PUT if-none-match * on a written slot");
    r = mock(sdk, w->entity, w->point, w->op, d, hdrs("repr-digest", "sha-256=:AAAA:", NULL, NULL),
      v_str("x"));
    MOCK(400 == r.status, "PUT with a digest that does not match");
    r = mock(sdk, w->entity, w->point, w->op, d,
      hdrs("content-type", "image/png", "if-match", etag), voxgig_new_string_n("\0\xff\x01", 3));
    MOCK(200 == r.status && 34 == strlen(response_header(r.headers, "etag")), "PUT bytes");
    MOCK(!voxgig_is_string(getp(call_json(getp(r.res, "json")), "$body")), "the record holds no bytes");
    r = mock(sdk, s->entity, s->point, "load", m, NULL, NULL);
    MOCK(200 == r.status && voxgig_is_string(r.body) && 3 == voxgig_string_len(r.body) &&
      0 == memcmp(voxgig_as_string(r.body), "\0\xff\x01", 3) && hdr_is(&r, "content-type", "image/png")
      && !hdr_is(&r, "etag", etag), "GET after the PUT");
    char* abc = sha2_base64("sha-256", (const uint8_t*)"abc", 3);
    char field[80];
    snprintf(field, sizeof(field), "sha-256=:%s:", abc);
    free(abc);
    int part = 0;
    r = mock(sdk, w->entity, w->point, w->op, d, hdrs("repr-digest", field, NULL, NULL),
      vfn(abc_next, &part));
    MOCK(200 == r.status, "PUT a stream with its digest");
    r = mock(sdk, s->entity, s->point, "load", m, NULL, NULL);
    MOCK(body_is(&r, "abc"), "GET answers the streamed bytes");
    voxgig_value* missing = params(w->point);
    voxgig_map* mm = voxgig_as_map(missing);
    for (size_t i = 0; i < mm->len; i++) setp(missing, mm->entries[i].key, v_str("nobody"));
    // A route with no path parameter names the one record held.
    ProjectNameSDK* holder = 0 < voxgig_size(path_params(w->point)) ? sdk :
      test_sdk(cmap(1, "entity", cmap(1, w->entity, v_map())), NULL);
    r = mock(holder, w->entity, w->point, w->op, missing, NULL, v_str("x"));
    MOCK(404 == r.status, "PUT to a missing record");
  }

  ProjectNameSDK* empty = test_sdk(cmap(1, "entity", cmap(1, s->entity,
    cmap(1, "p1", params(s->point)))), NULL);
  r = mock(empty, s->entity, s->point, "load", m, NULL, NULL);
  MOCK(404 == r.status, "a never-written slot is a 404");
  r = mock(empty, s->entity, s->point, "load", m, hdrs("if-match", "*", NULL, NULL), NULL);
  MOCK(404 == r.status, "a never-written slot is a 404 with if-match *");

  ProjectNameSDK* fresh = test_sdk(NULL, NULL);
  r = mock(fresh, s->entity, NULL, "create", cmap(1, "title", v_str("t")), NULL, NULL);
  voxgig_value* made = call_json(getp(r.res, "json"));
  MOCK(200 == r.status && voxgig_is_string(getp(made, "id")), "create where nothing was seeded");
  r = mock(fresh, s->entity, NULL, "load", cmap(1, "id", getp(made, "id")), NULL, NULL);
  MOCK(200 == r.status, "then load finds it");

  char* view = voxgig_jsonify(test_slots(sdk), NULL);
  MOCK(NULL == strstr(view, "0123456789") && NULL != strstr(view, "\"etag\""),
    "the debug view describes, never copies");
  free(view);
  return true;
}

// The multipart create fills its slot, named for its field.
static bool mock_parts(const Slot* s) {
  ProjectNameSDK* sdk = test_sdk(cmap(1, "entity", cmap(1, s->entity, v_map())), NULL);
  const char* body = "--BB\r\nContent-Disposition: form-data; name=\"" "%s" "\"; filename=\"a.png\"\r\n"
    "Content-Type: image/png\r\n\r\n";
  char head[512];
  snprintf(head, sizeof(head), body, s->field);
  Bytes wire = { NULL, 0 };
  adds(&wire, head);
  add(&wire, "\0PART", 5);
  adds(&wire, "\r\n--BB\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nT\r\n--BB--\r\n");
  Mock r = mock(sdk, s->entity, s->point, "create", params(s->point),
    hdrs("content-type", "multipart/form-data; boundary=BB", NULL, NULL),
    voxgig_new_string_n(wire.data, wire.len));
  free(wire.data);
  voxgig_value* made = call_json(getp(r.res, "json"));
  MOCK(200 == r.status && voxgig_is_string(getp(made, "id")), "the multipart create");
  voxgig_value* desc = getp(getp(getp(test_slots(sdk), s->entity), voxgig_as_string(getp(made, "id"))),
    s->field);
  MOCK(5 == to_int(getp(desc, "size")) && v_str_eq(getp(desc, "type"), "image/png"),
    "its file part fills the slot named for the field");
  return true;
}

static bool mock_case(const Slot* s) {
  MOCK_WHY = NULL;
  bool ok = mock_table(s);
  WHY = MOCK_WHY;
  return ok;
}

static bool mock_parts_case(const Slot* s) {
  MOCK_WHY = NULL;
  bool ok = mock_parts(s);
  WHY = MOCK_WHY;
  return ok;
}

// ---- the joins, through a generated client ----------------------------------------

typedef struct {
  bool seen;
  char direction[16];
  char slot[64];
  bool reopen;
  Bytes reopened;
  size_t arrived;
} Recorded;

static Recorded RECORDED;

static voxgig_value* recording_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_value* fetchdef = voxgig_getelem(args, v_int(1), NULL);
  BinaryTransfer* t = binary_transfer_of(getp(fetchdef, "transfer"));
  RECORDED.seen = NULL != t;
  if (NULL != t) {
    snprintf(RECORDED.direction, sizeof(RECORDED.direction), "%s", t->direction);
    snprintf(RECORDED.slot, sizeof(RECORDED.slot), "%s", t->slot);
  }
  voxgig_value* reopen = getp(fetchdef, "reopen");
  RECORDED.reopen = voxgig_is_func(reopen);
  voxgig_value* body = RECORDED.reopen ? call_vfn(reopen, voxgig_new_undef()) : getp(fetchdef, "body");
  for (voxgig_value* chunk; voxgig_is_func(body) &&
       voxgig_is_string(chunk = call_vfn(body, voxgig_new_undef())) && 0 < voxgig_string_len(chunk);) {
    if (RECORDED.reopen) add(&RECORDED.reopened, voxgig_as_string(chunk), voxgig_string_len(chunk));
    RECORDED.arrived += voxgig_string_len(chunk);
  }
  return cmap(4, "status", v_int(200), "statusText", v_str("OK"),
    "headers", cmap(1, "content-type", v_str("application/json")), "json", json_thunk(v_map()));
}

// G1
static bool g_stream_transfer(const Slot* s) {
  memset(&RECORDED, 0, sizeof(RECORDED));
  ProjectNameSDK* sdk = client(NULL, cmap(1, "system", cmap(1, "fetch", vfn(recording_fetch, NULL))));
  BinaryHandle h = handle(sdk, s, NULL);
  Feed f = { "streamed", 8, 0 };
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, feed, &f, -1, NULL, NULL, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(RECORDED.seen && 0 == strcmp(RECORDED.direction, "write") &&
    0 == strcmp(RECORDED.slot, s->slot) && !RECORDED.reopen, "the transport saw the transfer");
  return true;
}

// G2
static bool g_path_reopen(const Slot* s) {
  memset(&RECORDED, 0, sizeof(RECORDED));
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/up.bin", dir);
  Bytes c = content_of(s);
  write_file(file, c.data, c.len);
  ProjectNameSDK* sdk = client(NULL, cmap(1, "system", cmap(1, "fetch", vfn(recording_fetch, NULL))));
  BinaryHandle h = handle(sdk, s, NULL);
  PNError* err = NULL;
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  bool same = RECORDED.reopened.len == c.len && 0 == memcmp(RECORDED.reopened.data, c.data, c.len);
  free(c.data);
  free(RECORDED.reopened.data);
  rmtree(dir);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(RECORDED.reopen && same, "reopen() gives the file");
  return true;
}

typedef struct {
  size_t sent;
  size_t fail_at;
  size_t total;
} Breaking;

static size_t breaking(void* user, uint8_t* buf, size_t n) {
  Breaking* b = (Breaking*)user;
  if (b->sent >= b->fail_at) return SIZE_MAX;
  size_t take = n < 512 ? n : 512;
  if (b->sent + take > b->total) take = b->total - b->sent;
  memset(buf, 'g', take);
  b->sent += take;
  return take;
}

// G3
static bool g_source_breaks(const Slot* s) {
  ProjectNameSDK* sdk = client(cmap(2, "idle", v_int(5000), "connect", v_int(5000)), NULL);
  BinaryHandle h = handle(sdk, s, NULL);
  Breaking b = { 0, 65536, 1 << 20 };
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, breaking, &b, -1, NULL, NULL, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(NULL != strstr(err->msg, "stream source failed"), err->msg);
  return true;
}

// G5
static bool g_past_buffer(const Slot* s) {
  ProjectNameSDK* sdk = client(NULL, cmap(1, "limit", cmap(1, "buffer", v_int(1024))));
  BinaryHandle h = handle(sdk, s, NULL);
  Breaking b = { 0, SIZE_MAX, 64 * 512 };
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, breaking, &b, -1, NULL, NULL, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  stop();
  size_t got = 0 < NARRIVED ? ARRIVED[0].body.len : 0;
  start(NULL, NULL);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(64 * 512 == got, "the stream did not move past limit.buffer");
  return true;
}

// ---- the hardening and transport blocks ----------------------------------------
//
// Most cases answer through a scripted system.fetch, so each answer is exactly
// the one the rule is about; the cases that need a socket (a stall, a body cut
// by the server, a burst the reader takes slowly) use the listener.

static int HARD_RAN = 0;
static int HARD_FAILED = 0;
static int WIRE_RAN = 0;
static int WIRE_FAILED = 0;

static void run_block(int* ran, int* failed, const char* block, const char* name,
                      bool (*fn)(void)) {
  (*ran)++;
  WHY = NULL;
  if (!fn()) {
    (*failed)++;
    fprintf(stderr, "binary: %s FAIL %s: %s\n", block, name, NULL == WHY ? "" : WHY);
  }
}

static void hard(const char* name, bool (*fn)(void)) {
  run_block(&HARD_RAN, &HARD_FAILED, "hardening", name, fn);
}

static void wire(const char* name, bool (*fn)(void)) {
  run_block(&WIRE_RAN, &WIRE_FAILED, "transport", name, fn);
}

// A scripted body: chunks of `step` bytes, a failure once `fail_at` bytes are
// out, and a record of how far it was pulled and whether it was let go.
typedef struct {
  uint8_t* data;
  size_t len;
  size_t at;
  size_t step;
  size_t fail_at;
  int pulls;
  bool cancelled;
} ScriptBody;

static ScriptBody* LAST_BODY = NULL;
static size_t BODY_FAIL_AT = SIZE_MAX;
static size_t BODY_STEP = 8192;

static voxgig_value* script_next(void* ud, voxgig_value* arg) {
  ScriptBody* b = (ScriptBody*)ud;
  if (v_str_eq(arg, "cancel")) {
    b->cancelled = true;
    return voxgig_new_undef();
  }
  b->pulls++;
  if (b->fail_at <= b->at) return cmap(1, "error", v_str("ECONNRESET socket hang up"));
  if (b->len <= b->at) return voxgig_new_undef();
  size_t n = b->len - b->at < b->step ? b->len - b->at : b->step;
  if (b->fail_at < b->at + n) n = b->fail_at - b->at;
  voxgig_value* out = voxgig_new_string_n((const char*)b->data + b->at, n);
  b->at += n;
  return out;
}

static voxgig_value* answer(int status, voxgig_value* headers, const void* data, size_t len) {
  ScriptBody* b = (ScriptBody*)calloc(1, sizeof(ScriptBody));
  b->data = (uint8_t*)malloc(len + 1);
  if (0 < len) memcpy(b->data, data, len);
  b->len = len;
  b->step = BODY_STEP;
  b->fail_at = BODY_FAIL_AT;
  LAST_BODY = b;
  char text[32];
  snprintf(text, sizeof(text), "%d", status);
  return cmap(5, "status", v_num(status), "statusText", v_str(text), "headers", headers,
    "json", json_thunk(voxgig_new_undef()), "stream", vfn(script_next, b));
}

// What the scripted fetch was asked, call by call.
static int CALLS = 0;
static char CALL_URL[16][512];
static voxgig_value* CALL_DEF[16];
static voxgig_value* (*SCRIPT)(int call, const char* url, voxgig_value* def) = NULL;

static voxgig_value* script_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  const char* url = voxgig_as_string(voxgig_as_list(args)->items[0]);
  voxgig_value* def = voxgig_as_list(args)->items[1];
  int call = CALLS++;
  if (call < 16) {
    snprintf(CALL_URL[call], sizeof(CALL_URL[call]), "%s", url);
    voxgig_release(CALL_DEF[call]);
    CALL_DEF[call] = voxgig_retain(def);
  }
  return SCRIPT(call, url, def);
}

static ProjectNameSDK* scripted(voxgig_value* (*fn)(int, const char*, voxgig_value*),
                                voxgig_value* binary, voxgig_value* sdkopts) {
  SCRIPT = fn;
  CALLS = 0;
  LAST_BODY = NULL;
  voxgig_value* opts = cmap(1, "active", v_bool(true));
  if (voxgig_is_map(binary)) {
    voxgig_map* m = voxgig_as_map(binary);
    for (size_t i = 0; i < m->len; i++) setp(opts, m->entries[i].key, m->entries[i].value);
  }
  voxgig_value* all = cmap(4, "base", v_str("http://api.test"), "auth", cmap(1, "active", v_bool(false)),
    "system", cmap(1, "fetch", vfn(script_fetch, NULL)), "feature", cmap(1, "binary", opts));
  if (voxgig_is_map(sdkopts)) {
    voxgig_map* m = voxgig_as_map(sdkopts);
    for (size_t i = 0; i < m->len; i++) setp(all, m->entries[i].key, m->entries[i].value);
  }
  return projectname_sdk_new(at_path(all), NULL);
}

static const Slot* READ0 = NULL;
static const Slot* WRITE0 = NULL;
static const Slot* PART0 = NULL;

static voxgig_value* file_headers(int64_t length) {
  voxgig_value* h = cmap(1, "content-type", v_str(READ0->media));
  if (0 <= length) {
    char text[32];
    snprintf(text, sizeof(text), "%lld", (long long)length);
    setp(h, "content-length", v_str(text));
  }
  return h;
}

static uint8_t CONTENT[256];

static voxgig_value* plain_file(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  return answer(200, file_headers(sizeof(CONTENT)), CONTENT, sizeof(CONTENT));
}

static BinaryHandle read_handle(ProjectNameSDK* sdk) {
  return handle(sdk, READ0, NULL);
}

static bool bytes_fail(ProjectNameSDK* sdk, voxgig_value* opts, const char* code,
                       const char* says) {
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, opts, NULL, &len, &err));
  if (!code_is(err, code)) return false;
  if (NULL != says && NULL == strstr(err->msg, says)) {
    snprintf(WHYBUF, sizeof(WHYBUF), "the message: %s", err->msg);
    return false;
  }
  return true;
}

#define EXPECT_FAIL(sdk, opts, code, says) do { if (!bytes_fail((sdk), (opts), (code), (says))) { \
  WHY = WHYBUF; return false; } } while (0)

// ---- H1 --------------------------------------------------------------------------

static int STATUS = 200;

static voxgig_value* status_only(int call, const char* url, voxgig_value* def) {
  (void)url; (void)def;
  voxgig_value* h = file_headers(-1);
  if (302 == STATUS) {
    char loc[64];
    snprintf(loc, sizeof(loc), "/loop%d", call);
    setp(h, "location", v_str(loc));
  }
  return answer(STATUS, h, "", 0);
}

static bool h1_statuses(void) {
  int statuses[] = { 204, 300, 302 };
  for (size_t i = 0; i < 3; i++) {
    STATUS = statuses[i];
    ProjectNameSDK* sdk = scripted(status_only, NULL, NULL);
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    size_t len = 0;
    free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
    EXPECT_CODE(err, "request_status");
    EXPECT(statuses[i] == err->status, "the status on the error");
    EXPECT(302 != statuses[i] || 6 == CALLS, "a redirect is followed to its limit, then refused");
  }
  return true;
}

static bool h1_save_304(void) {
  STATUS = 304;
  ProjectNameSDK* sdk = scripted(status_only, NULL, NULL);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/kept.bin", dir);
  write_file(file, "mine", 4);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  binary_handle_save(&h, file, cmap(2, "overwrite", v_bool(true), "ifNoneMatch", v_str(ETAG)),
    NULL, &err);
  bool kept = file_is(file, "mine", 4) && 1 == entries(dir, NULL, 0);
  rmtree(dir);
  EXPECT_CODE(err, "request_status");
  EXPECT(304 == err->status, "the status on the error");
  EXPECT(kept, "the file was changed, or a partial was left");
  return true;
}

// ---- H2, H28 -----------------------------------------------------------------------

static const char* RANGE_ANSWER = "";

static voxgig_value* ranged_file(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  voxgig_value* h = file_headers(-1);
  setp(h, "content-range", v_str(RANGE_ANSWER));
  long first = 0, lastbyte = 9;
  sscanf(RANGE_ANSWER, "bytes %ld-%ld", &first, &lastbyte);
  size_t n = 0 <= first && first <= lastbyte && lastbyte - first < 200 ? (size_t)(lastbyte - first + 1) : 10;
  return answer(206, h, CONTENT, n);
}

static bool range_case(voxgig_value* range, const char* header, bool taken) {
  RANGE_ANSWER = header;
  ProjectNameSDK* sdk = scripted(ranged_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL == range ? NULL : cmap(1, "range", range), NULL, &len, &err));
  if (taken ? NULL != err : !code_is(err, "binary_truncated")) {
    snprintf(WHYBUF, sizeof(WHYBUF), "%s was %s", header, taken ? "refused" : "taken");
    return false;
  }
  return true;
}

static voxgig_value* span(int start, int length) {
  return cmap(2, "start", v_num(start), "length", v_num(length));
}

static voxgig_value* last(int n) {
  return cmap(1, "last", v_num(n));
}

static bool h2_content_range(void) {
  const char* refused[] = { "bytes 5-2/*", "bytes 0-9/5", "bytes 0-9/9", "bytes +0-9/10",
    "bytes 0x0-9/10", "bytes 0-9/99999999999999999999", "bytes 0-9", "Bytes 0-9/10",
    "bytes  0-9/10", NULL };
  for (size_t i = 0; NULL != refused[i]; i++) {
    if (!range_case(span(0, 10), refused[i], false)) {
      WHY = WHYBUF;
      return false;
    }
  }
  struct { voxgig_value* range; const char* header; bool taken; } rows[] = {
    { span(0, 10), "bytes 0-9/*", true }, { span(5, 10), "bytes 5-7/8", true },
    { span(5, 10), "bytes 5-7/*", false }, { last(4), "bytes 6-9/10", true },
    { last(10), "bytes 0-9/*", false }, { last(3), "bytes 6-9/10", false },
    { NULL, "bytes 0-9/10", false },
  };
  for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
    if (!range_case(rows[i].range, rows[i].header, rows[i].taken)) {
      WHY = WHYBUF;
      return false;
    }
  }
  return true;
}

static bool h28_suffix(void) {
  struct { voxgig_value* range; const char* header; bool taken; } rows[] = {
    { last(100), "bytes 900-999/1000", true }, { last(100), "bytes 998-999/1000", false },
    { last(100), "bytes 0-69/70", true },
  };
  for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
    if (!range_case(rows[i].range, rows[i].header, rows[i].taken)) {
      WHY = WHYBUF;
      return false;
    }
  }
  return true;
}

// ---- H3, H4, H5, H6 ------------------------------------------------------------------

static const char* LENGTH_HEADER = "";

static voxgig_value* stated_length(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  voxgig_value* h = file_headers(-1);
  setp(h, "content-length", v_str(LENGTH_HEADER));
  return answer(200, h, CONTENT, sizeof(CONTENT));
}

static bool h3_length(void) {
  LENGTH_HEADER = "0x100";
  ProjectNameSDK* sdk = scripted(stated_length, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
  bool whole = NULL == err && sizeof(CONTENT) == len && 0 == memcmp(got, CONTENT, len);
  free(got);
  EXPECT(whole, NULL == err ? "a length not all digits was read as one" : err->msg);
  LENGTH_HEADER = "99999999999999999999";
  EXPECT_FAIL(scripted(stated_length, NULL, NULL), NULL, "binary_too_large",
    "does not fit a safe integer");
  return true;
}

static voxgig_value* short_file(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  return answer(200, file_headers(sizeof(CONTENT)), CONTENT, 100);
}

static bool h4_short(void) {
  EXPECT_FAIL(scripted(short_file, NULL, NULL), NULL, "binary_truncated", "100 of the 256 bytes");
  BODY_FAIL_AT = 40;
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  BODY_FAIL_AT = SIZE_MAX;
  EXPECT_CODE(err, "binary_truncated");
  EXPECT(NULL != strstr(err->msg, "The transfer stopped after 40 of 256 bytes."), err->msg);
  EXPECT(NULL == strstr(err->msg, "ECONNRESET"), "the platform's text is in the message");
  EXPECT(NULL != err->cause, "the platform's failure is not kept as the cause");
  return true;
}

static bool h5_numeric(void) {
  double values[] = { -1, 1.5, NAN, INFINITY };
  for (size_t i = 0; i < 4; i++) {
    ProjectNameSDK* sdk = scripted(plain_file, cmap(1, "size", cmap(1, "max", v_num(values[i]))), NULL);
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    size_t n = 0;
    free(binary_handle_bytes(&h, NULL, NULL, &n, &err));
    EXPECT(NULL == err && sizeof(CONTENT) == n, "a size.max out of range was taken");
  }
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  EXPECT_FAIL(sdk, cmap(1, "range", cmap(2, "start", v_num(9007199254740991.0), "length",
    v_num(2))), "binary_range_invalid", NULL);
  EXPECT(0 == CALLS, "an invalid range was sent");
  return true;
}

static const char* DIGEST_HEADER = "";

static voxgig_value* digested_file(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  voxgig_value* h = file_headers(sizeof(CONTENT));
  setp(h, "repr-digest", v_str(DIGEST_HEADER));
  return answer(200, h, CONTENT, sizeof(CONTENT));
}

static bool h6_digest(void) {
  DIGEST_HEADER = "sha-256=:not base64!:";
  EXPECT_FAIL(scripted(digested_file, NULL, NULL), NULL, "binary_digest_mismatch",
    "The server's sha-256 digest is not a base64 value.");
  char right[160];
  digest_field(0, CONTENT, sizeof(CONTENT), right);
  char two[400];
  snprintf(two, sizeof(two), "sha-256=:AAAA:, %s", right);
  DIGEST_HEADER = two;
  ProjectNameSDK* sdk = scripted(digested_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  BinaryInfo info;
  EXPECT(NULL == err && binary_handle_info(&h, &info, NULL), NULL == err ? "no info" : err->msg);
  EXPECT(info.verified == has("digest"), "the last of two digests is not the one that counts");
  return true;
}

// ---- H7, H13, H16, H42, H19 -------------------------------------------------------------

static voxgig_value* error_answer(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  static uint8_t big[262144];
  memset(big, 'e', sizeof(big));
  return answer(500, cmap(1, "content-type", v_str("text/plain")), big, sizeof(big));
}

static bool h7_error_body(void) {
  ProjectNameSDK* sdk = scripted(error_answer, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  EXPECT_CODE(err, "request_status");
  EXPECT(NULL != LAST_BODY && LAST_BODY->cancelled, "the rest of the error body was not let go");
  EXPECT(LAST_BODY->at <= 65536 + BODY_STEP, "the error body was read past its bound");
  return true;
}

#define CANARY "H13-CANARY-zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"

static voxgig_value* canary_file(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  return answer(200, file_headers(strlen(CANARY)), CANARY, strlen(CANARY));
}

static bool h13_explain(void) {
  for (int raw = 0; raw < 2; raw++) {
    voxgig_value* opts = raw ? cmap(1, "clean", cmap(1, "active", v_bool(false))) : NULL;
    ProjectNameSDK* sdk = scripted(canary_file, NULL, opts);
    BinaryHandle h = read_handle(sdk);
    voxgig_value* explain = v_map();
    PNError* err = NULL;
    size_t len = 0;
    free(binary_handle_bytes(&h, NULL, cmap(1, "explain", explain), &len, &err));
    char* shown = voxgig_jsonify(explain, NULL);
    voxgig_value* def = getp(explain, "fetchdef");
    bool clean = (raw || NULL == strstr(shown, CANARY)) && voxgig_is_map(def) &&
      !voxgig_is_func(getp(def, "transfer")) && !voxgig_is_func(getp(def, "reopen"));
    free(shown);
    EXPECT(NULL == err && len == strlen(CANARY), NULL == err ? "the bytes" : err->msg);
    EXPECT(0 < voxgig_size(explain), "nothing was explained");
    EXPECT(clean, "the explain record holds the transfer record");
  }
  return true;
}

static voxgig_value* typed_wrong(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  return answer(200, cmap(1, "content-type", v_str("text/html")), CONTENT, sizeof(CONTENT));
}

static bool h16_released(void) {
  EXPECT_FAIL(scripted(typed_wrong, NULL, NULL), NULL, "binary_type_unexpected", NULL);
  EXPECT(NULL != LAST_BODY && LAST_BODY->cancelled, "a refused download kept its body");
  if (has("stream")) {
    ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
    uint8_t buf[16];
    if (NULL != rs) binary_read_stream_read(rs, buf, sizeof(buf), &err);
    binary_read_stream_free(rs);
    EXPECT(NULL == err && LAST_BODY->cancelled, "an abandoned stream kept its body");
  }
  return true;
}

static bool h42_unread(void) {
  for (int twice = 0; twice < 2; twice++) {
    ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
    EXPECT(NULL != rs, NULL == err ? "no stream" : err->msg);
    binary_read_stream_cancel(rs);
    if (twice) binary_read_stream_cancel(rs);
    EXPECT(LAST_BODY->cancelled && 0 == LAST_BODY->pulls, "an unread stream kept its body");
    binary_read_stream_free(rs);
  }
  return true;
}

static bool h19_slow_reader(void) {
  BODY_STEP = 16;
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
  BODY_STEP = 8192;
  EXPECT(NULL != rs, NULL == err ? "no stream" : err->msg);
  uint8_t buf[16];
  bool held = true;
  for (int i = 0; i < 4 && held; i++) {
    binary_read_stream_read(rs, buf, sizeof(buf), &err);
    held = LAST_BODY->pulls <= i + 2;
  }
  binary_read_stream_free(rs);
  EXPECT(held, "the download ran ahead of its reader");
  return true;
}

// ---- H20, H21, H34 ------------------------------------------------------------------------

static voxgig_value* followed_itself(int call, const char* url, voxgig_value* def) {
  (void)url; (void)def;
  voxgig_value* res = answer(200, file_headers(sizeof(CONTENT)), CONTENT, sizeof(CONTENT));
  if (0 == call % 2) setp(res, "redirected", v_bool(true));
  else setp(res, "url", v_str("http://elsewhere.test/file"));
  return res;
}

static bool h20_supplied(void) {
  for (int i = 0; i < 2; i++) {
    ProjectNameSDK* sdk = scripted(followed_itself, NULL, NULL);
    CALLS = i;
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    size_t len = 0;
    free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
    EXPECT_CODE(err, "binary_redirect_refused");
    EXPECT(NULL != strstr(err->msg, "the transport followed a redirect itself"), err->msg);
    EXPECT(v_str_eq(getp(CALL_DEF[i], "redirect"), "manual"), "the fetch was not asked not to follow");
  }
  return true;
}

static int MOVED = 302;
static const char* MOVED_TO = "/moved";

static char* drain_body(voxgig_value* def) {
  voxgig_value* body = getp(def, "body");
  if (voxgig_is_string(body)) return strdup(voxgig_as_string(body));
  char* out = (char*)calloc(1, 1);
  size_t n = 0;
  for (int i = 0; voxgig_is_func(body) && i < 100000; i++) {
    voxgig_value* chunk = call_vfn(body, voxgig_new_undef());
    if (!voxgig_is_string(chunk) || 0 == voxgig_string_len(chunk)) break;
    out = (char*)realloc(out, n + voxgig_string_len(chunk) + 1);
    memcpy(out + n, voxgig_as_string(chunk), voxgig_string_len(chunk));
    n += voxgig_string_len(chunk);
    out[n] = '\0';
  }
  return out;
}

// Each body read while its request is sent, as a transport reads one.
static char* SENT[2];

static voxgig_value* moved_once(int call, const char* url, voxgig_value* def) {
  (void)url;
  if (call < 2) {
    free(SENT[call]);
    SENT[call] = drain_body(def);
  }
  if (0 == call) {
    voxgig_value* h = cmap(1, "content-type", v_str("application/json"));
    if (NULL != MOVED_TO) setp(h, "location", v_str(MOVED_TO));
    return answer(MOVED, h, "", 0);
  }
  return answer(200, cmap(1, "content-type", v_str("application/json")), "{\"id\":\"p1\"}", 11);
}

static bool part_create(PNError** err) {
  ProjectNameSDK* sdk = scripted(moved_once, NULL, NULL);
  Entity* e = sdk_entity(sdk, PART0->entity, NULL);
  voxgig_value* data = call_data(PART0);
  BinaryField src = { PART0->field, binary_bytes("PART-FILE", 9, "part.bin", NULL) };
  *err = NULL;
  entity_create_with(e, data, &src, 1, NULL, err);
  return true;
}

static bool h21_multipart_302(void) {
  if (NULL == PART0) return true;
  PNError* err = NULL;
  MOVED = 302;
  MOVED_TO = "/moved";
  part_create(&err);
  EXPECT_CODE(err, "binary_redirect_refused");
  EXPECT(NULL != strstr(err->msg, "it would send the request again without its file"), err->msg);
  EXPECT(1 == CALLS, "the request was sent again");
  MOVED = 303;
  part_create(&err);
  EXPECT(NULL == err && 2 == CALLS, NULL == err ? "a 303 was not followed" : err->msg);
  return true;
}

static bool h34_case(bool multipart) {
  const char* tos[] = { "/moved", "/moved", "https://elsewhere.test/moved", NULL };
  int statuses[] = { 307, 308, 307, 308 };
  for (size_t i = 0; i < 4; i++) {
    MOVED = statuses[i];
    MOVED_TO = tos[i];
    PNError* err = NULL;
    if (multipart) {
      part_create(&err);
    } else {
      ProjectNameSDK* sdk = scripted(moved_once, NULL, NULL);
      Entity* e = sdk_entity(sdk, WRITE0->entity, NULL);
      voxgig_value* data = call_data(WRITE0);
      BinaryField src = { "$body", binary_bytes("RAW-FILE", 8, NULL, WRITE0->media) };
      if (0 == strcmp(WRITE0->op, "update")) entity_update_with(e, data, &src, 1, NULL, &err);
      else if (0 == strcmp(WRITE0->op, "patch")) entity_patch_with(e, data, &src, 1, NULL, &err);
      else entity_create_with(e, data, &src, 1, NULL, &err);
    }
    if (i < 2) {
      EXPECT(NULL == err && 2 == CALLS, NULL == err ? "a same-origin 307 or 308 was not followed"
        : err->msg);
      EXPECT(NULL != strstr(SENT[1], multipart ? "PART-FILE" : "RAW-FILE"),
        "the body was not sent again whole");
    } else {
      EXPECT_CODE(err, "binary_redirect_refused");
      EXPECT(1 == CALLS, "a refused redirect was followed");
    }
  }
  return true;
}

static bool h34_multipart(void) {
  return NULL == PART0 || h34_case(true);
}

static bool h34_raw(void) {
  return NULL == WRITE0 || h34_case(false);
}

// The same rule holds a file given as data, a string here.
static bool h34_data_case(const Slot* slot, const char* name) {
  static const char* refusals[][2] = {
    { "https://elsewhere.test/moved", "an upload never follows a redirect to another origin" },
    { NULL, "it names no location" },
  };
  int statuses[] = { 307, 308 };
  for (size_t i = 0; i < 2; i++) {
    MOVED = statuses[i];
    for (size_t j = 0; j < 3; j++) {
      MOVED_TO = j < 2 ? refusals[j][0] : "/moved";
      ProjectNameSDK* sdk = scripted(moved_once, NULL, NULL);
      Entity* e = sdk_entity(sdk, slot->entity, NULL);
      voxgig_value* data = call_data(slot);
      setp(data, name, v_str("DATA-FILE"));
      PNError* err = NULL;
      if (0 == strcmp(slot->op, "update")) entity_update_with(e, data, NULL, 0, NULL, &err);
      else if (0 == strcmp(slot->op, "patch")) entity_patch_with(e, data, NULL, 0, NULL, &err);
      else entity_create_with(e, data, NULL, 0, NULL, &err);
      if (j < 2) {
        EXPECT_CODE(err, "binary_redirect_refused");
        EXPECT(NULL != strstr(err->msg, refusals[j][1]), err->msg);
        EXPECT(1 == CALLS, "a refused redirect was followed");
      } else {
        EXPECT(NULL == err && 2 == CALLS, NULL == err ? "a same-origin 307 or 308 was not followed"
          : err->msg);
        EXPECT(strlen(SENT[0]) == strlen(SENT[1]) && NULL != strstr(SENT[1], "DATA-FILE"),
          "the body was not sent again whole");
      }
    }
  }
  return true;
}

static bool h34_data_multipart(void) {
  return NULL == PART0 || h34_data_case(PART0, PART0->field);
}

static bool h34_data_raw(void) {
  return NULL == WRITE0 || h34_data_case(WRITE0, "$body");
}

// ---- H22, B10, H29, A11, A6 ------------------------------------------------------------

static BinaryHandle* PROGRESS_HANDLE = NULL;
static bool SAW_INFO = false;

// A callback fails by answering an error map: the SDK drops what it answers.
static voxgig_value* reporting_progress(void* ud, voxgig_value* p) {
  (void)ud;
  PROGRESS_CALLS++;
  BinaryInfo info;
  if (NULL != PROGRESS_HANDLE && to_int(getp(p, "count")) == to_int(getp(p, "total")) &&
      binary_handle_info(PROGRESS_HANDLE, &info, NULL)) {
    SAW_INFO = true;
  }
  return cmap(1, "error", v_str("CALLER-CALLBACK"));
}

static bool h22_read(void) {
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PROGRESS_HANDLE = &h;
  SAW_INFO = false;
  PROGRESS_CALLS = 0;
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, cmap(1, "progress", vfn(reporting_progress, NULL)),
    &len, &err);
  free(got);
  PROGRESS_HANDLE = NULL;
  EXPECT(NULL == err && sizeof(CONTENT) == len, NULL == err ? "the bytes" : err->msg);
  EXPECT(0 < PROGRESS_CALLS && 1 == CALLS, "the callback changed the transfer");
  EXPECT(SAW_INFO, "the last report came before the record");
  return true;
}

static voxgig_value* stored(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url;
  free(drain_body(def));
  return answer(200, cmap(2, "content-type", v_str("application/json"), "etag", v_str("\"v2\"")),
    "{\"id\":\"p1\"}", 11);
}

static bool h22_put(void) {
  ProjectNameSDK* sdk = scripted(stored, NULL, NULL);
  Entity* e = NULL;
  BinaryHandle h = handle(sdk, WRITE0, &e);
  PNError* err = NULL;
  Entity* got = binary_handle_put(&h, binary_bytes(CONTENT, sizeof(CONTENT), NULL, WRITE0->media),
    NULL, cmap(1, "progress", vfn(reporting_progress, NULL)), &err);
  BinaryInfo info;
  EXPECT(NULL == err && got == e, NULL == err ? "put() did not resolve to the entity" : err->msg);
  EXPECT(binary_handle_info(&h, &info, NULL) && sizeof(CONTENT) == (size_t)info.size,
    "info() does not have the bytes sent");
  return true;
}

static const char* CODING = "";

static voxgig_value* coded_file(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  static const uint8_t gz[] = { 0x1f, 0x8b, 0x08, 0x00, 'z', 'z' };
  char coded[160];
  const uint8_t* over = '\0' == CODING[0] || NULL == strstr(CODING, "gzip") ? CONTENT : gz;
  size_t n = over == gz ? sizeof(gz) : sizeof(CONTENT);
  digest_field(0, over, n, coded);
  voxgig_value* h = cmap(3, "content-type", v_str(READ0->media), "content-encoding", v_str(CODING),
    "repr-digest", v_str(coded));
  if (over == gz) setp(h, "content-digest", v_str(coded));
  return answer(200, h, CONTENT, sizeof(CONTENT));
}

static bool h29_coded(void) {
  CODING = "gzip";
  ProjectNameSDK* sdk = scripted(coded_file, cmap(1, "identity", v_bool(false)), NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  BinaryInfo info;
  EXPECT(NULL == err && binary_handle_info(&h, &info, NULL), NULL == err ? "no info" : err->msg);
  EXPECT(0 == strcmp(info.digest, "sha-256") && !info.verified &&
    0 == strcmp(info.digest_reason, "coded"), "a coded answer's digest");
  EXPECT_FAIL(scripted(coded_file, cmap(2, "identity", v_bool(false), "digest",
    cmap(1, "required", v_bool(true))), NULL), NULL, "binary_digest_required", "coded file");
  const char* identities[] = { "identity, identity", " IDENTITY ,identity" };
  for (size_t i = 0; i < 2; i++) {
    CODING = identities[i];
    sdk = scripted(coded_file, NULL, NULL);
    h = read_handle(sdk);
    err = NULL;
    free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
    EXPECT(NULL == err && binary_handle_info(&h, &info, NULL), NULL == err ? "identity refused" : err->msg);
    EXPECT(info.verified == has("digest"), "identity listed twice is not identity");
  }
  CODING = "";
  return true;
}

static bool a11_unknown_slot(void) {
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  Entity* e = sdk_entity(sdk, READ0->entity, NULL);
  const char* names[] = { "toString", "__proto__", "constructor" };
  for (size_t i = 0; i < 3; i++) {
    BinaryHandle h = entity_binary(e, names[i]);
    BinaryInfo info;
    PNError* err = NULL;
    EXPECT(!binary_handle_info(&h, &info, &err), "an unknown slot has info");
    EXPECT_CODE(err, "binary_slot_unknown");
  }
  return true;
}

static bool a6_prefix(void) {
  if (!has("stream")) return true;
  ProjectNameSDK* sdk = scripted(short_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
  EXPECT(NULL != rs, NULL == err ? "no stream" : err->msg);
  uint8_t buf[512];
  while (NULL == err && 0 < binary_read_stream_read(rs, buf, sizeof(buf), &err)) {}
  binary_read_stream_free(rs);
  EXPECT_CODE(err, "binary_truncated");
  const char* prefix = "ProjectNameSDK: load: ";
  EXPECT(0 == strncmp(err->msg, prefix, strlen(prefix)) &&
    NULL == strstr(err->msg + strlen(prefix), "ProjectNameSDK"), err->msg);
  return true;
}

static Feature* feature_named(ProjectNameSDK* sdk, const char* name) {
  for (size_t i = 0; i < sdk->features_len; i++) {
    if (0 == strcmp(sdk->features[i]->vt->name(sdk->features[i]), name)) return sdk->features[i];
  }
  return NULL;
}

static voxgig_value* AUDITED = NULL;

static voxgig_value* audited(void* ud, voxgig_value* record) {
  (void)ud;
  AUDITED = record;
  return voxgig_new_undef();
}

static bool a6_record(void) {
  ProjectNameSDK* sdk = scripted(plain_file, NULL, cmap(1, "feature", cmap(3,
    "binary", cmap(1, "active", v_bool(true)), "metrics", cmap(1, "active", v_bool(true)),
    "audit", cmap(2, "active", v_bool(true), "sink", vfn(audited, NULL)))));
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
  uint8_t buf[512];
  while (NULL != rs && NULL == err && 0 < binary_read_stream_read(rs, buf, sizeof(buf), &err)) {}
  binary_read_stream_free(rs);
  voxgig_value* metrics = feature_track(feature_named(sdk, "metrics"));
  voxgig_value* entry = AUDITED;
  EXPECT(NULL == err && v_is_noval(getp(getp(metrics, "total"), "bytes")),
    "a stream() counted bytes in metrics");
  EXPECT(NULL != entry && v_eq(getp(entry, "streamed"), v_bool(true)) &&
    v_is_noval(getp(entry, "bytes")), "a stream()'s audit entry");
  size_t len = 0;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &err));
  metrics = feature_track(feature_named(sdk, "metrics"));
  EXPECT(sizeof(CONTENT) == (size_t)to_int(getp(getp(getp(metrics, "total"), "bytes"), "read")),
    "bytes() was not counted");
  return true;
}

// ---- the file system: H8 to H12, H14, H22, H27, H37, H15 --------------------------------

static bool no_path(PNError* err, const char* dir) {
  char* shown = voxgig_jsonify(pn_error_to_value(err), NULL);
  bool clean = NULL == strstr(err->msg, dir) && NULL == strstr(shown, dir);
  free(shown);
  return clean;
}

static bool h8_h9_directory(void) {
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  char* dir = tmpdir();
  char file[1024];
  snprintf(file, sizeof(file), "%s/missing/out.bin", dir);
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, NULL, &err);
  bool missing = code_is(err, "binary_path_refused") && NULL != strstr(err->msg, "ENOENT") &&
    no_path(err, dir) && 0 == CALLS;
  char longname[400];
  memset(longname, 'n', 300);
  longname[300] = '\0';
  snprintf(file, sizeof(file), "%s/%s/out.bin", dir, longname);
  binary_handle_save(&h, file, NULL, NULL, &err);
  bool toolong = code_is(err, "binary_path_refused") && no_path(err, dir) && 0 == CALLS;
  char asfile[1024];
  snprintf(asfile, sizeof(asfile), "%s/plain", dir);
  write_file(asfile, "x", 1);
  snprintf(file, sizeof(file), "%s/plain/out.bin", dir);
  binary_handle_save(&h, file, NULL, NULL, &err);
  bool notdir = code_is(err, "binary_path_refused") && NULL != strstr(err->msg, "is not a directory");
  rmtree(dir);
  EXPECT(missing, "a missing directory");
  EXPECT(toolong, "a name too long");
  EXPECT(notdir, "a directory that is a file");
  return true;
}

static bool h8_removed_source(void) {
  ProjectNameSDK* sdk = scripted(stored, NULL, NULL);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/up.bin", dir);
  write_file(file, CONTENT, sizeof(CONTENT));
  PNError* err = NULL;
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  unlink(file);
  BinaryHandle h = handle(sdk, WRITE0, NULL);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  bool clean = NULL != err && no_path(err, dir);
  rmtree(dir);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(clean, "the path is in the error");
  return true;
}

static bool h9_special(void) {
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  char* dir = tmpdir();
  char fifo[512];
  snprintf(fifo, sizeof(fifo), "%s/fifo", dir);
  bool made = 0 == mkfifo(fifo, 0600);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  if (made) binary_handle_save(&h, fifo, cmap(1, "overwrite", v_bool(true)), NULL, &err);
  bool dest = !made || (code_is(err, "binary_path_refused") && 0 == CALLS);
  err = NULL;
  BinarySource src = binary_path(sdk, made ? fifo : "/dev/null", NULL, NULL, &err);
  binary_source_free(&src);
  rmtree(dir);
  EXPECT(dest, "a FIFO was taken as a destination");
  EXPECT_CODE(err, "binary_source_refused");
  return true;
}

static const char* DISPOSITION = "";

static voxgig_value* named_file(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  voxgig_value* h = file_headers(sizeof(CONTENT));
  setp(h, "content-disposition", v_str(DISPOSITION));
  return answer(200, h, CONTENT, sizeof(CONTENT));
}

// What saveInto() writes for a Content-Disposition: its one entry's name,
// or "" when it refused.
static bool saved_as(const char* disposition, voxgig_value* opts, char* out, size_t cap) {
  DISPOSITION = disposition;
  ProjectNameSDK* sdk = scripted(named_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  char* dir = tmpdir();
  PNError* err = NULL;
  binary_handle_save_into(&h, dir, opts, NULL, &err);
  out[0] = '\0';
  if (NULL == err) entries(dir, out, cap);
  rmtree(dir);
  return NULL == err;
}

static bool h10_long_names(void) {
  char name[320];
  memset(name, 'a', 250);
  snprintf(name + 250, sizeof(name) - 250, ".bin");
  char header[400];
  snprintf(header, sizeof(header), "attachment; filename=\"%s\"", name);
  char got[512];
  EXPECT(saved_as(header, NULL, got, sizeof(got)) && 0 == strcmp(got, name), "a 254-byte name");
  char wide[1100] = "attachment; filename*=UTF-8''";
  for (int i = 0; i < 100; i++) strcat(wide, "%E2%82%AC");
  EXPECT(saved_as(wide, NULL, got, sizeof(got)), "a 300-byte name was not saved");
  EXPECT(255 >= strlen(got) && 0 == strlen(got) % 3 && 0 == strncmp(got, "\xe2\x82\xac", 3),
    "a long name was not cut at a character");
  return true;
}

static bool h11_names(void) {
  struct { const char* header; const char* want; } rows[] = {
    { "attachment; filename=\".bashrc\"", "bashrc" },
    { "attachment; filename*=UTF-8''invoice%E2%80%AEtxt.exe", "invoicetxt.exe" },
    { "attachment; filename*=UTF-8''a%C2%85b%E2%80%A8c.wav", "abc.wav" },
    { "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav" },
    { "attachment; filename*=UTF-8''invoice%D8%9Ctxt.exe", "invoicetxt.exe" },
    { "attachment; filename*=UTF-8''pay%E2%80%8Bpal.exe", "paypal.exe" },
    { "attachment; filename*=UTF-8''%EF%BB%BFreport.pdf", "report.pdf" },
    { "attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"",
      "safe.txt; filename=UTF-8''evil.exe" },
    { "attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav" },
  };
  char got[512];
  for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
    if (!saved_as(rows[i].header, NULL, got, sizeof(got)) || 0 != strcmp(got, rows[i].want)) {
      snprintf(WHYBUF, sizeof(WHYBUF), "%.200s saved as \"%.255s\"", rows[i].header, got);
      WHY = WHYBUF;
      return false;
    }
  }
  const char* none[] = { "attachment; filename*=UTF-8''%E3%80%80", "attachment; filename*=UTF-8''%E2%80%8B",
    "attachment; xfilename=\"chosen.exe\"" };
  for (size_t i = 0; i < 3; i++) {
    EXPECT(!saved_as(none[i], NULL, got, sizeof(got)), "a name with nothing left was saved");
  }
  return true;
}

static bool h12_partial(void) {
  BODY_FAIL_AT = 100;
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/out.bin", dir);
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, cmap(1, "progress", vfn(reporting_progress, NULL)), &err);
  BODY_FAIL_AT = SIZE_MAX;
  size_t left = entries(dir, NULL, 0);
  rmtree(dir);
  EXPECT_CODE(err, "binary_truncated");
  EXPECT(0 == left, "a partial was left");
  return true;
}

static bool h22_save(void) {
  ProjectNameSDK* sdk = scripted(plain_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/out.bin", dir);
  PROGRESS_HANDLE = &h;
  SAW_INFO = false;
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, cmap(1, "progress", vfn(reporting_progress, NULL)), &err);
  PROGRESS_HANDLE = NULL;
  bool whole = file_is(file, CONTENT, sizeof(CONTENT));
  rmtree(dir);
  EXPECT(NULL == err && whole && 1 == CALLS, NULL == err ? "the save was changed" : err->msg);
  EXPECT(SAW_INFO, "the last report came before the record");
  return true;
}

static bool h27_server_name(void) {
  DISPOSITION = "attachment; filename=\"theirs.bin\"";
  ProjectNameSDK* sdk = scripted(named_file, NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/theirs.bin", dir);
  write_file(file, "mine", 4);
  PNError* err = NULL;
  binary_handle_save_into(&h, dir, cmap(1, "overwrite", v_bool(true)), NULL, &err);
  bool kept = file_is(file, "mine", 4);
  rmtree(dir);
  EXPECT_CODE(err, "binary_exists");
  EXPECT(NULL != strstr(err->msg, "a name the server gives never replaces a file"), err->msg);
  EXPECT(kept, "the file was replaced");
  return true;
}

static bool h37_replaced(void) {
  ProjectNameSDK* sdk = scripted(stored, NULL, NULL);
  char* dir = tmpdir();
  char file[512], other[512];
  snprintf(file, sizeof(file), "%s/up.bin", dir);
  snprintf(other, sizeof(other), "%s/other.bin", dir);
  write_file(file, CONTENT, sizeof(CONTENT));
  write_file(other, "Z", 1);
  PNError* err = NULL;
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  unlink(file);
  bool fifo = 0 == mkfifo(file, 0600);
  BinaryHandle h = handle(sdk, WRITE0, NULL);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  bool refused = code_is(err, "binary_source_refused");
  binary_source_free(&src);
  unlink(file);
  memset(CONTENT + 128, 'q', 1);
  write_file(file, CONTENT, sizeof(CONTENT));
  err = NULL;
  src = binary_path(sdk, file, NULL, NULL, &err);
  rename(file, other);
  write_file(file, CONTENT, sizeof(CONTENT));
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  bool other_file = code_is(err, "binary_source_refused") && NULL != strstr(err->msg,
    "no longer the file it named");
  binary_source_free(&src);
  rmtree(dir);
  EXPECT(fifo && refused, "a FIFO in the source's place was opened");
  EXPECT(other_file, "another file in the source's place was sent");
  return true;
}

// The lowest free descriptor, as a probe of what is left open.
static int free_fd(void) {
  int fd = open("/dev/null", O_RDONLY);
  if (0 <= fd) close(fd);
  return fd;
}

static voxgig_value* early(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url;
  voxgig_value* body = getp(def, "body");
  if (voxgig_is_func(body)) call_vfn(body, voxgig_new_undef());
  return answer(412, cmap(1, "content-type", v_str("application/json")), "{}", 2);
}

static bool h15_released(void) {
  ProjectNameSDK* sdk = scripted(early, NULL, NULL);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/up.bin", dir);
  static uint8_t big[262144];
  write_file(file, big, sizeof(big));
  int before = free_fd();
  PNError* err = NULL;
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  BinaryHandle h = handle(sdk, WRITE0, NULL);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  int after = free_fd();
  binary_source_free(&src);
  rmtree(dir);
  EXPECT(NULL != err && 412 == err->status, "an early answer");
  EXPECT(before == after, "the file stayed open");
  return true;
}

static volatile int STOP = 0;

static void* cancel_later(void* arg) {
  (void)arg;
  struct timespec ms300 = { 0, 300000000 };
  nanosleep(&ms300, NULL);
  STOP = 1;
  return NULL;
}

// The listener stalls after a part of the file; the cancel comes from
// another thread, well inside the idle limit.
static bool h14_cancel(void) {
  start("stall", NULL);
  ProjectNameSDK* sdk = client(cmap(1, "idle", v_num(20000)), NULL);
  BinaryHandle h = read_handle(sdk);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/out.bin", dir);
  STOP = 0;
  pthread_t th;
  pthread_create(&th, NULL, cancel_later, NULL);
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, cmap(1, "signal", binary_signal(&STOP)), &err);
  clock_gettime(CLOCK_MONOTONIC, &t1);
  pthread_join(th, NULL);
  stop();
  size_t left = entries(dir, NULL, 0);
  rmtree(dir);
  double secs = (double)(t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9;
  EXPECT_CODE(err, "request_aborted");
  EXPECT(secs < 10, "the cancel did not interrupt the stalled read");
  EXPECT(0 == left, "a partial was left");
  return true;
}

static int count_slowly(void* user, const uint8_t* chunk, size_t len) {
  (void)chunk;
  *(int*)user += (int)len;
  struct timespec ms15 = { 0, 15000000 };
  nanosleep(&ms15, NULL);
  return 0;
}

// ---- the transport block: a socket's own behaviour ----------------------------------

static bool h23_cut(void) {
  if (!has("stream")) return true;
  start("cut", NULL);
  ProjectNameSDK* sdk = client(NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  int n = 0;
  binary_handle_pipe(&h, count_slowly, &n, NULL, NULL, &err);
  stop();
  EXPECT_CODE(err, "binary_truncated");
  EXPECT(0 < n && n < 1048576, "the cut body");
  return true;
}

static bool h23_cut_save(void) {
  if (!has("fs")) return true;
  start("cut", NULL);
  ProjectNameSDK* sdk = client(cmap(1, "attempts", v_int(1)), NULL);
  BinaryHandle h = read_handle(sdk);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/out.bin", dir);
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, NULL, &err);
  stop();
  size_t left = entries(dir, NULL, 0);
  rmtree(dir);
  EXPECT_CODE(err, "binary_truncated");
  EXPECT(0 == left, "something was left behind");
  return true;
}

static int count_all(void* user, const uint8_t* chunk, size_t len) {
  (void)chunk;
  *(int*)user += (int)len;
  return 0;
}

// Far longer than an answer that is read into memory may be.
static bool long_file(void) {
  if (!has("stream")) return true;
  start("long", NULL);
  ProjectNameSDK* sdk = client(NULL, NULL);
  BinaryHandle h = read_handle(sdk);
  PNError* err = NULL;
  int n = 0;
  binary_handle_pipe(&h, count_all, &n, NULL, NULL, &err);
  stop();
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(LONG_FILE == n, "the file did not arrive whole");
  return true;
}

// Half as long again as H30's idle limit.
static const struct timespec H30_WAIT = { 1, 500000000 };

static int wait_sink(void* user, const uint8_t* chunk, size_t len) {
  (void)chunk;
  if (0 == *(int*)user) nanosleep(&H30_WAIT, NULL);
  *(int*)user += (int)len;
  return 0;
}

// The listener sends its whole body at once; each reader waits once.
static bool h30_idle_reader(void) {
  if (!has("stream")) return true;
  for (int way = 0; way < 3; way++) {
    start("burst", NULL);
    ProjectNameSDK* sdk = client(cmap(1, "idle", v_num(1000)), NULL);
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    int n = 0;
    if (1 == way) {
      binary_handle_pipe(&h, wait_sink, &n, NULL, NULL, &err);
    } else {
      BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
      if (2 == way) nanosleep(&H30_WAIT, NULL);
      uint8_t buf[65536];
      for (size_t got; NULL != rs && NULL == err && 0 < (got = binary_read_stream_read(rs, buf,
           sizeof(buf), &err));) {
        if (0 == way && 0 == n) nanosleep(&H30_WAIT, NULL);
        n += (int)got;
      }
      binary_read_stream_free(rs);
    }
    stop();
    EXPECT(NULL == err, NULL == err ? "" : err->msg);
    EXPECT(BURST == n, "the burst did not arrive whole");
  }
  return true;
}

// A source pulled no faster than the transport takes it: the scripted fetch
// reads a chunk, and the source has given at most one more.
typedef struct {
  int given;
  int taken;
  bool ahead;
} Paced;

static Paced PACED;

static size_t paced_read(void* user, uint8_t* buf, size_t n) {
  Paced* p = (Paced*)user;
  if (8 <= p->given) return 0;
  if (p->taken + 1 < p->given) p->ahead = true;
  p->given++;
  size_t len = n < 1024 ? n : 1024;
  memset(buf, 'u', len);
  return len;
}

static voxgig_value* slow_taker(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url;
  voxgig_value* body = getp(def, "body");
  for (int i = 0; voxgig_is_func(body) && i < 64; i++) {
    voxgig_value* chunk = call_vfn(body, voxgig_new_undef());
    if (!voxgig_is_string(chunk) || 0 == voxgig_string_len(chunk)) break;
    PACED.taken++;
  }
  return answer(200, cmap(1, "content-type", v_str("application/json")), "{\"id\":\"p1\"}", 11);
}

static bool h19_slow_transport(void) {
  if (!has("stream")) return true;
  ProjectNameSDK* sdk = scripted(slow_taker, NULL, NULL);
  BinaryHandle h = handle(sdk, WRITE0, NULL);
  memset(&PACED, 0, sizeof(PACED));
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, paced_read, &PACED, -1, NULL, WRITE0->media, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(8 == PACED.given && !PACED.ahead, "the upload ran ahead of the transport");
  return true;
}

// A source that gives 3 bytes and then 2, whatever it is asked for.
typedef struct {
  int pieces;
  size_t went;
} Surplus;

static Surplus SURPLUS;

static size_t surplus_read(void* user, uint8_t* buf, size_t n) {
  size_t len = 0 == ((Surplus*)user)->pieces++ ? 3 : 2;
  if (2 < ((Surplus*)user)->pieces) return 0;
  len = n < len ? n : len;
  memset(buf, 's', len);
  return len;
}

static voxgig_value* counting_taker(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url;
  voxgig_value* body = getp(def, "body");
  for (voxgig_value* chunk; voxgig_is_func(body);) {
    chunk = call_vfn(body, voxgig_new_undef());
    if (!voxgig_is_string(chunk) || 0 == voxgig_string_len(chunk)) break;
    SURPLUS.went += voxgig_string_len(chunk);
  }
  return answer(200, cmap(1, "content-type", v_str("application/json")), "{\"id\":\"p1\"}", 11);
}

static bool stream_surplus(void) {
  ProjectNameSDK* sdk = scripted(counting_taker, NULL, NULL);
  BinaryHandle h = handle(sdk, WRITE0, NULL);
  memset(&SURPLUS, 0, sizeof(SURPLUS));
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, surplus_read, &SURPLUS, 3, NULL, WRITE0->media, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(SURPLUS.went < 3, "a request had all the bytes its source stated");
  return true;
}

static bool stream_zero(void) {
  ProjectNameSDK* sdk = scripted(counting_taker, NULL, NULL);
  BinaryHandle h = handle(sdk, WRITE0, NULL);
  memset(&SURPLUS, 0, sizeof(SURPLUS));
  PNError* err = NULL;
  BinarySource src = binary_stream(sdk, surplus_read, &SURPLUS, 0, NULL, WRITE0->media, &err);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(0 == CALLS, "a request went");
  return true;
}

static const char* LATE;

static voxgig_value* late_taker(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  write_file(LATE, "late", 4);
  return answer(307, cmap(1, "location", v_str("/moved")), "", 0);
}

static bool empty_grown(void) {
  ProjectNameSDK* sdk = scripted(late_taker, NULL, NULL);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/late.bin", dir);
  LATE = file;
  write_file(file, "", 0);
  PNError* err = NULL;
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  BinaryHandle h = handle(sdk, WRITE0, NULL);
  if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
  binary_source_free(&src);
  rmtree(dir);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(1 == CALLS, "the grown file was sent again");
  return true;
}

// ---- the resume block: a broken save() asked again -------------------------------
//
// The listener is the forked child the other blocks use: it serves one
// connection at a time in one process, and reads what a case planned (its
// cuts, its version) as each request arrives, so no request can take
// another's plan.

typedef struct {
  int cuts[8];
  int ncuts;
  int version;
  int retag_after; // -1: never
  bool weak;
  bool norange;
  bool lie;
  bool unsized;    // a 200 declares no length
  int short_range; // a 206's range and body end this many bytes early
  int star_short;  // once: a 206 of total * whose body is this many bytes short
  bool nodigest;
} ResumePlan;

static ResumePlan RPLAN;
static int RSERVED = 0;

static uint8_t* version_of(int v) {
  uint8_t* buf = (uint8_t*)malloc(SIZE);
  for (size_t i = 0; i < SIZE; i++) buf[i] = (uint8_t)((i * 7 + (size_t)v * 31) & 255);
  return buf;
}

static void serve_resume(int c, int out) {
  Bytes req = { NULL, 0 };
  while (NULL == req.data || NULL == strstr(req.data, "\r\n\r\n")) {
    if (fill(c, &req) <= 0) return;
  }
  size_t hlen = (size_t)(strstr(req.data, "\r\n\r\n") - req.data) + 4;
  uint32_t lens[2] = { (uint32_t)hlen, 0 };
  write_all(out, lens, sizeof(lens));
  write_all(out, req.data, hlen);

  RSERVED++;
  if (0 <= RPLAN.retag_after && RPLAN.retag_after < RSERVED) RPLAN.version = 2;
  int cut = RSERVED <= RPLAN.ncuts ? RPLAN.cuts[RSERVED - 1] : -1;
  char url[256] = "";
  sscanf(req.data, "%*15s %255s", url);
  char* q = strchr(url, '?');
  if (NULL != q) *q = '\0';

  uint8_t* body = version_of(RPLAN.version);
  char tag[32];
  snprintf(tag, sizeof(tag), "%s\"r%d\"", RPLAN.weak ? "W/" : "", RPLAN.version);
  char field[160];
  digest_field(0, body, SIZE, field);
  char hv[256];
  char ifr[256];
  long a = -1, b = -1;
  bool range = NULL != header_in(req.data, "range", hv, sizeof(hv));
  if (range) {
    char end[32] = "";
    if (1 > sscanf(hv, "bytes=%ld-%31s", &a, end)) range = false;
    else b = '\0' == end[0] ? SIZE - 1 : strtol(end, NULL, 10);
  }
  bool conditional = NULL != header_in(req.data, "if-range", ifr, sizeof(ifr));
  bool honour = range && !RPLAN.norange && (!conditional || 0 == strcmp(ifr, tag));
  const uint8_t* part = body;
  long len = SIZE;
  char line[1024];
  char digest[200] = "";
  if (!RPLAN.nodigest) snprintf(digest, sizeof(digest), "repr-digest: %s\r\n", field);
  // A body of no declared length is chunked, so that a cut is still a cut.
  bool chunked = false;
  if (honour || (RPLAN.lie && range)) {
    b -= RPLAN.short_range;
    part = body + a;
    len = b - a + 1;
    char total[24];
    snprintf(total, sizeof(total), "%d", SIZE);
    if (0 < RPLAN.star_short) {
      snprintf(total, sizeof(total), "*");
      len -= RPLAN.star_short;
      RPLAN.star_short = 0;
      chunked = true;
    }
    char framing[64];
    snprintf(framing, sizeof(framing), chunked ? "transfer-encoding: chunked\r\n" :
      "content-length: %ld\r\n", len);
    snprintf(line, sizeof(line), "HTTP/1.1 206 Partial Content\r\ncontent-type: %s\r\netag: %s\r\n"
      "accept-ranges: bytes\r\n%scontent-range: bytes %ld-%ld/%s\r\n%sconnection: close\r\n\r\n",
      media_for(url), tag, digest, a, b, total, framing);
  } else {
    chunked = RPLAN.unsized;
    char framing[64];
    snprintf(framing, sizeof(framing), chunked ? "transfer-encoding: chunked\r\n" :
      "content-length: %d\r\n", SIZE);
    snprintf(line, sizeof(line), "HTTP/1.1 200 OK\r\ncontent-type: %s\r\netag: %s\r\n"
      "accept-ranges: bytes\r\n%s%sconnection: close\r\n\r\n", media_for(url), tag, digest,
      framing);
  }
  write_all(c, line, strlen(line));
  bool whole = !(0 <= cut && cut < len);
  if (chunked) {
    snprintf(line, sizeof(line), "%lx\r\n", len);
    write_all(c, line, strlen(line));
  }
  write_all(c, part, whole ? (size_t)len : (size_t)cut);
  if (chunked && whole) write_all(c, "\r\n0\r\n\r\n", 7);
  free(body);
  free(req.data);
}

static void start_resume(const ResumePlan* plan) {
  RPLAN = *plan;
  RSERVED = 0;
  SERVE = serve_resume;
  start(NULL, NULL);
  SERVE = serve_one;
}

static ResumePlan plan_of(int ncuts, const int* cuts) {
  ResumePlan p;
  memset(&p, 0, sizeof(p));
  p.version = 1;
  p.retag_after = -1;
  p.ncuts = ncuts;
  for (int i = 0; i < ncuts && i < 8; i++) p.cuts[i] = cuts[i];
  return p;
}

static int RESUME_RAN = 0;
static int RESUME_FAILED = 0;

static void resumed(const char* name, bool (*fn)(void)) {
  run_block(&RESUME_RAN, &RESUME_FAILED, "resume", name, fn);
}

static bool asked_with(size_t i, const char* name, const char* want) {
  char got[256];
  return NULL != arrived_header(i, name, got, sizeof(got)) && 0 == strcmp(got, want);
}

static int64_t progress_int(const char* key) {
  int64_t n = -1;
  get_i64(LAST_PROGRESS, key, &n);
  return n;
}

static bool progress_restarted(void) {
  bool b = false;
  get_bool(LAST_PROGRESS, "restarted", &b);
  return b;
}

// A save() through a fresh client against the planned listener, into a new
// directory: what it failed with, the requests, and the directory left.
typedef struct {
  PNError* err;
  bool same;     // the file is the version wanted
  size_t left;   // entries left in the directory
  size_t asked;  // requests
} Saved;

static Saved save_planned(const ResumePlan* plan, voxgig_value* binopts, voxgig_value* opts,
                          int want_version) {
  start_resume(plan);
  BinaryHandle h = read_handle(client(binopts, NULL));
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/r.bin", dir);
  LAST_PROGRESS = NULL;
  Saved out;
  memset(&out, 0, sizeof(out));
  binary_handle_save(&h, file, opts, cmap(1, "progress", vfn(progress_fn, NULL)), &out.err);
  stop();
  uint8_t* want = version_of(want_version);
  out.same = file_is(file, want, SIZE);
  free(want);
  out.left = entries(dir, NULL, 0);
  out.asked = NARRIVED;
  rmtree(dir);
  return out;
}

static bool rs1_cut(void) {
  ResumePlan p = plan_of(1, (int[]){ 1000 });
  Saved r = save_planned(&p, NULL, NULL, 1);
  EXPECT(NULL == r.err, r.err->msg);
  EXPECT(r.same, "the file is not version 1");
  EXPECT(2 == r.asked, "not two requests");
  EXPECT(asked_with(1, "range", "bytes=1000-69999"), "the second request's range");
  EXPECT(asked_with(1, "if-range", "\"r1\""), "the second request's if-range");
  EXPECT(SIZE == progress_int("count") && 2 == progress_int("attempt") && !progress_restarted(),
    "the last progress");
  EXPECT(1 == r.left, "a partial was left");
  return true;
}

static bool rs2_cuts(void) {
  ResumePlan p = plan_of(3, (int[]){ 500, 20000, 9000 });
  Saved r = save_planned(&p, NULL, NULL, 1);
  EXPECT(NULL == r.err, r.err->msg);
  EXPECT(r.same, "the file is not version 1");
  EXPECT(4 == r.asked, "not four requests");
  EXPECT(asked_with(1, "range", "bytes=500-69999") && asked_with(2, "range", "bytes=20500-69999") &&
    asked_with(3, "range", "bytes=29500-69999"), "the ranges asked");
  return true;
}

static bool rs3_norange(void) {
  ResumePlan p = plan_of(1, (int[]){ 4000 });
  p.norange = true;
  Saved r = save_planned(&p, NULL, NULL, 1);
  EXPECT(NULL == r.err, r.err->msg);
  EXPECT(r.same, "the file is not version 1, once");
  EXPECT(progress_restarted(), "the last progress does not say restarted");
  return true;
}

static bool rs4_retag(void) {
  ResumePlan p = plan_of(1, (int[]){ 30000 });
  p.retag_after = 1;
  Saved r = save_planned(&p, NULL, NULL, 2);
  EXPECT(NULL == r.err, r.err->msg);
  EXPECT(r.same, "the file is not version 2 byte for byte");
  EXPECT(asked_with(1, "if-range", "\"r1\""), "the second request's if-range");
  return true;
}

static bool rs5_no_restart(void) {
  ResumePlan p = plan_of(1, (int[]){ 30000 });
  p.retag_after = 1;
  Saved r = save_planned(&p, cmap(1, "restart", v_bool(false)), NULL, 2);
  EXPECT_CODE(r.err, "binary_changed");
  EXPECT(0 == r.left, "something was left");
  return true;
}

static bool rs6_lie(void) {
  ResumePlan p = plan_of(1, (int[]){ 30000 });
  p.retag_after = 1;
  p.lie = true;
  Saved r = save_planned(&p, NULL, NULL, 2);
  EXPECT_CODE(r.err, "binary_truncated");
  EXPECT(0 == r.left, "something was left");
  return true;
}

static bool rs6a_unsized(void) {
  ResumePlan p = plan_of(1, (int[]){ 1000 });
  p.unsized = true;
  Saved r = save_planned(&p, NULL, NULL, 1);
  EXPECT(NULL == r.err, r.err->msg);
  EXPECT(r.same, "the file is not version 1");
  EXPECT(asked_with(1, "range", "bytes=1000-"), "the second request's range");
  EXPECT(SIZE == progress_int("total"), "the last progress's total");
  return true;
}

static bool rs6b_short_range(void) {
  ResumePlan p = plan_of(1, (int[]){ 1000 });
  p.unsized = true;
  p.short_range = 100;
  p.nodigest = true;
  Saved r = save_planned(&p, NULL, NULL, 1);
  EXPECT_CODE(r.err, "binary_truncated");
  EXPECT(0 == r.left, "something was left");
  return true;
}

static bool rs6c_star_short(void) {
  ResumePlan p = plan_of(1, (int[]){ 1000 });
  p.unsized = true;
  p.star_short = 2000;
  p.nodigest = true;
  Saved r = save_planned(&p, NULL, NULL, 1);
  EXPECT(NULL == r.err, r.err->msg);
  EXPECT(r.same, "the file is not version 1");
  char closed[64];
  snprintf(closed, sizeof(closed), "bytes=%d-%d", SIZE - 2000, SIZE - 1);
  EXPECT(3 == r.asked, "not three requests");
  EXPECT(asked_with(1, "range", "bytes=1000-") && asked_with(2, "range", closed),
    "the ranges asked");
  return true;
}

static bool rs7_weak(void) {
  ResumePlan p = plan_of(1, (int[]){ 1000 });
  p.weak = true;
  start_resume(&p);
  BinaryHandle h = read_handle(client(NULL, NULL));
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/r.bin", dir);
  PNError* err = NULL;
  binary_handle_save(&h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  stop();
  BinaryResumeToken* token = binary_handle_token(&h, NULL);
  size_t left = entries(dir, NULL, 0);
  rmtree(dir);
  binary_resume_token_free(token);
  EXPECT(NULL != err, "the save did not fail");
  EXPECT(1 == NARRIVED, "not one request");
  EXPECT(0 == left, "something was left");
  EXPECT(NULL == token, "a token was kept");
  return true;
}

static bool rs8_attempts(void) {
  ResumePlan p = plan_of(4, (int[]){ 100, 100, 100, 100 });
  Saved r = save_planned(&p, cmap(1, "attempts", v_int(3)), NULL, 1);
  EXPECT(NULL != r.err, "the save did not fail");
  EXPECT(3 == r.asked, "not three requests");
  EXPECT(0 == r.left, "something was left");
  return true;
}

static bool rs9_digest(void) {
  ResumePlan p = plan_of(1, (int[]){ 33333 });
  start_resume(&p);
  BinaryHandle h = read_handle(client(NULL, NULL));
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/r.bin", dir);
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, NULL, &err);
  stop();
  BinaryInfo info;
  bool known = binary_handle_info(&h, &info, NULL);
  rmtree(dir);
  EXPECT(NULL == err, err->msg);
  EXPECT(known && 0 == strcmp(info.digest, "sha-256") && info.verified,
    "the digest was not verified over the whole file");
  return true;
}

static BinaryResumeToken* with_field(const BinaryResumeToken* t, const char* key, const char* s,
                                     int64_t n) {
  BinaryResumeToken* out = binary_resume_token_copy(t);
  char** field = 0 == strcmp(key, "slot") ? &out->slot : 0 == strcmp(key, "etag") ? &out->etag :
    0 == strcmp(key, "part") ? &out->part : 0 == strcmp(key, "sha256") ? &out->sha256 :
    0 == strcmp(key, "match") ? &out->match : NULL;
  if (NULL != field) {
    free(*field);
    *field = NULL == s ? NULL : strdup(s);
  } else {
    out->offset = n;
  }
  return out;
}

static bool rs10_token(void) {
  ResumePlan p = plan_of(1, (int[]){ 5000 });
  start_resume(&p);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/r.bin", dir);
  BinaryHandle first = read_handle(client(cmap(1, "attempts", v_int(1)), NULL));
  PNError* err = NULL;
  binary_handle_save(&first, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  BinaryResumeToken* token = binary_handle_token(&first, NULL);
  char* json = NULL == token ? NULL : binary_resume_token_json(token);
  size_t parts = entries(dir, NULL, 0);
  bool fits = NULL != token && 5000 == token->offset && SIZE == token->size &&
    0 == strcmp(token->etag, "\"r1\"") && NULL == strstr(json, dir);

  BinaryHandle other = read_handle(client(NULL, NULL));
  int refused = 0;
  BinaryResumeToken* bad[4] = { NULL, NULL, NULL, NULL };
  if (NULL != token) {
    bad[0] = with_field(token, "slot", "other", 0);
    bad[1] = with_field(token, "offset", NULL, 4000);
    bad[2] = with_field(token, "etag", "W/\"r1\"", 0);
    bad[3] = with_field(token, "part", "../x.part", 0);
  }
  for (int i = 0; i < 4 && NULL != token; i++) {
    PNError* e = NULL;
    binary_handle_save_resume(&other, file, bad[i], NULL, NULL, &e);
    if (NULL != e && 0 == strcmp(e->code, "binary_resume_invalid")) refused++;
    binary_resume_token_free(bad[i]);
  }
  PNError* again = NULL;
  if (NULL != token) binary_handle_save_resume(&other, file, token, NULL, NULL, &again);
  stop();
  uint8_t* want = version_of(1);
  bool same = file_is(file, want, SIZE);
  free(want);
  size_t left = entries(dir, NULL, 0);
  rmtree(dir);
  free(json);
  binary_resume_token_free(token);
  EXPECT(NULL != err, "the first save did not fail");
  EXPECT(fits, "the token");
  EXPECT(1 == parts, "not one partial");
  EXPECT(4 == refused, "a token that does not fit was taken");
  EXPECT(NULL == again, again->msg);
  EXPECT(2 == NARRIVED, "a refused token made a request");
  EXPECT(same, "the resumed file is not version 1");
  EXPECT(asked_with(1, "range", "bytes=5000-69999") && asked_with(1, "if-range", "\"r1\""),
    "the resume's range");
  EXPECT(1 == left, "a partial was left");
  return true;
}

static bool rs11_stream(void) {
  ResumePlan p = plan_of(1, (int[]){ 1000 });
  start_resume(&p);
  BinaryHandle h = read_handle(client(NULL, NULL));
  PNError* err = NULL;
  BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
  uint8_t buf[4096];
  if (NULL != rs) {
    while (0 < binary_read_stream_read(rs, buf, sizeof(buf), &err)) {}
    binary_read_stream_free(rs);
  }
  stop();
  EXPECT(NULL != err, "a cut stream() did not fail");
  EXPECT(1 == NARRIVED, "a stream() was asked again");
  return true;
}

static bool rs_without_plugin(void) {
  ResumePlan p = plan_of(1, (int[]){ 1000 });
  start_resume(&p);
  BinaryHandle h = read_handle(client(NULL, NULL));
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/r.bin", dir);
  PNError* err = NULL;
  binary_handle_save(&h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  stop();
  size_t left = entries(dir, NULL, 0);
  BinaryResumeToken token;
  memset(&token, 0, sizeof(token));
  PNError* refused = NULL;
  binary_handle_save_resume(&h, file, &token, NULL, NULL, &refused);
  rmtree(dir);
  EXPECT(NULL != err, "a cut save did not fail");
  EXPECT(1 == NARRIVED, "not one request");
  EXPECT(0 == left, "something was left");
  EXPECT_CODE(refused, "binary_feature_inactive");
  EXPECT(NULL != strstr(refused->msg, "resume plugin"), refused->msg);
  return true;
}

// The same loop against the store and its simulated faults: no socket.
static voxgig_value* SLEPT = NULL;

static voxgig_value* record_sleep(void* ud, voxgig_value* ms) {
  (void)ud;
  voxgig_list_push(voxgig_as_list(SLEPT), voxgig_retain(ms));
  return voxgig_new_undef();
}

static ProjectNameSDK* offline_net(voxgig_value* net) {
  uint8_t* seed = version_of(3);
  voxgig_value* data = cmap(2, "data", voxgig_new_string_n((const char*)seed, SIZE), "type",
    v_str(READ0->media));
  free(seed);
  voxgig_value* testopts = cmap(3,
    "entity", cmap(1, READ0->entity, cmap(1, "p1", params(READ0->point))),
    "binary", cmap(1, READ0->entity, cmap(1, "p1", cmap(1, key_of(READ0), data))),
    "net", net);
  return test_sdk(testopts, at_path(cmap(1, "feature",
    cmap(1, "binary", cmap(1, "active", v_bool(true))))));
}

static bool offline_save(voxgig_value* net, voxgig_value* opts, PNError** err, BinaryInfo* info,
                         size_t* left) {
  BinaryHandle h = read_handle(offline_net(net));
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/r.bin", dir);
  *err = NULL;
  binary_handle_save(&h, file, opts, NULL, err);
  uint8_t* seed = version_of(3);
  bool same = file_is(file, seed, SIZE);
  free(seed);
  memset(info, 0, sizeof(*info));
  binary_handle_info(&h, info, NULL);
  *left = entries(dir, NULL, 0);
  rmtree(dir);
  return same;
}

static bool ro1_cut(void) {
  PNError* err = NULL;
  BinaryInfo info;
  size_t left = 0;
  bool same = offline_save(cmap(1, "body", cmap(1, "cut", cmap(2, "after", v_int(12345), "times",
    v_int(2)))), NULL, &err, &info, &left);
  EXPECT(NULL == err, err->msg);
  EXPECT(same, "the file is not the seed");
  EXPECT(!has("digest") || info.verified, "the digest was not verified");
  return true;
}

static bool ro2_corrupt(void) {
  PNError* err = NULL;
  BinaryInfo info;
  size_t left = 0;
  offline_save(cmap(1, "body", cmap(1, "corrupt", cmap(1, "at", v_int(777)))),
    cmap(1, "keepPartial", v_bool(true)), &err, &info, &left);
  EXPECT_CODE(err, "binary_digest_mismatch");
  EXPECT(0 == left, "something was left");
  return true;
}

static bool ro3_stall(void) {
  SLEPT = voxgig_new_list();
  PNError* err = NULL;
  BinaryInfo info;
  size_t left = 0;
  bool same = offline_save(cmap(2, "sleep", vfn(record_sleep, NULL), "body", cmap(1, "stall",
    cmap(2, "after", v_int(100), "ms", v_int(5)))), NULL, &err, &info, &left);
  voxgig_list* slept = voxgig_as_list(SLEPT);
  EXPECT(NULL == err, err->msg);
  EXPECT(same, "the file is not the seed");
  EXPECT(1 == slept->len && 5 == to_int(slept->items[0]), "sleep was not called with [5]");
  return true;
}

static bool h23_cut_resumed(void) {
  ResumePlan p = plan_of(1, (int[]){ 20000 });
  Saved r = save_planned(&p, NULL, NULL, 1);
  char range[64] = "";
  arrived_header(1, "range", range, sizeof(range));
  char none[64];
  long from = 0;
  sscanf(range, "bytes=%ld-", &from);
  EXPECT(NULL == r.err, r.err->msg);
  EXPECT(2 == r.asked, "not two requests");
  EXPECT(NULL == arrived_header(0, "range", none, sizeof(none)), "the first request asked a range");
  EXPECT(0 < from && from <= 20000, "the second request did not ask from where it stopped");
  EXPECT(r.same, "the file is not whole");
  return true;
}

// ---- H24, H40, H41, H25, H26: a resume against scripted answers ----------------

#define RSIZE 20000

static uint8_t FULL[RSIZE];

static voxgig_value* typed_headers(void) {
  return cmap(1, "content-type", v_str(READ0->media));
}

static void override(voxgig_value* headers, voxgig_value* over) {
  if (!voxgig_is_map(over)) return;
  voxgig_map* m = voxgig_as_map(over);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_value* key = voxgig_new_string(m->entries[i].key);
    voxgig_delprop(headers, key);
    voxgig_release(key);
    if (voxgig_is_string(m->entries[i].value)) {
      setp(headers, m->entries[i].key, voxgig_retain(m->entries[i].value));
    }
  }
}

// A 200 of the whole file, broken after `at` bytes.
static voxgig_value* cut_at(size_t at, voxgig_value* over) {
  voxgig_value* h = typed_headers();
  setp(h, "etag", v_str("\"k1\""));
  setp(h, "content-length", v_str("20000"));
  override(h, over);
  size_t was = BODY_FAIL_AT;
  BODY_FAIL_AT = at;
  voxgig_value* out = answer(200, h, FULL, RSIZE);
  BODY_FAIL_AT = was;
  return out;
}

// A 206 for the rest from `first`, each header overridable or left out
// (null), with `extra` bytes past what it declares.
static voxgig_value* rest_from(size_t first, voxgig_value* over, size_t extra) {
  voxgig_value* h = typed_headers();
  char text[64];
  setp(h, "etag", v_str("\"k1\""));
  snprintf(text, sizeof(text), "bytes %zu-%d/%d", first, RSIZE - 1, RSIZE);
  setp(h, "content-range", v_str(text));
  snprintf(text, sizeof(text), "%zu", RSIZE - first);
  setp(h, "content-length", v_str(text));
  override(h, over);
  uint8_t* body = (uint8_t*)calloc(1, RSIZE - first + extra + 1);
  memcpy(body, FULL + first, RSIZE - first);
  voxgig_value* out = answer(206, h, body, RSIZE - first + extra);
  free(body);
  return out;
}

static size_t CUT_AT = 5000;
static voxgig_value* CUT_OVER = NULL;
static size_t REST_FIRST = 5000;
static voxgig_value* REST_OVER = NULL;
static size_t REST_EXTRA = 0;
static const char* WHOLE_ETAG = "\"k2\"";

static voxgig_value* s_cut(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  return cut_at(CUT_AT, CUT_OVER);
}

static voxgig_value* s_rest(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  return rest_from(REST_FIRST, REST_OVER, REST_EXTRA);
}

static voxgig_value* s_cut_then_rest(int call, const char* url, voxgig_value* def) {
  return 0 == call ? s_cut(call, url, def) : s_rest(call, url, def);
}

static voxgig_value* s_whole(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  voxgig_value* h = typed_headers();
  setp(h, "etag", v_str(WHOLE_ETAG));
  setp(h, "content-length", v_str("20000"));
  return answer(200, h, FULL, RSIZE);
}

static void script_reset(void) {
  CUT_AT = 5000;
  CUT_OVER = NULL;
  REST_FIRST = 5000;
  REST_OVER = NULL;
  REST_EXTRA = 0;
}

// A save broken at CUT_AT bytes that kept its partial.
typedef struct {
  char* dir;
  char file[512];
  char part[600];
  PNError* err;
  BinaryResumeToken* token;
} Kept;

static Kept kept_partial(void) {
  Kept k;
  memset(&k, 0, sizeof(k));
  k.dir = tmpdir();
  snprintf(k.file, sizeof(k.file), "%s/k.bin", k.dir);
  BinaryHandle h = read_handle(scripted(s_cut, cmap(1, "attempts", v_int(1)), NULL));
  binary_handle_save(&h, k.file, cmap(1, "keepPartial", v_bool(true)), NULL, &k.err);
  k.token = binary_handle_token(&h, NULL);
  snprintf(k.part, sizeof(k.part), "%s/%s", k.dir, NULL == k.token || NULL == k.token->part ? "" :
    k.token->part);
  return k;
}

static void kept_free(Kept* k) {
  binary_resume_token_free(k->token);
  rmtree(k->dir);
}

static Bytes read_all(const char* path) {
  Bytes b = { NULL, 0 };
  FILE* f = fopen(path, "rb");
  if (NULL == f) return b;
  char chunk[8192];
  for (size_t n; 0 < (n = fread(chunk, 1, sizeof(chunk), f));) add(&b, chunk, n);
  fclose(f);
  return b;
}

static bool bytes_same(Bytes a, Bytes b) {
  bool same = a.len == b.len && (0 == a.len || 0 == memcmp(a.data, b.data, a.len));
  free(a.data);
  free(b.data);
  return same;
}

static bool exists(const char* path) {
  struct stat st;
  return 0 == lstat(path, &st);
}

// The token used through a fresh scripted client: the code it fails with.
static PNError* resume_with(voxgig_value* (*fn)(int, const char*, voxgig_value*),
                            voxgig_value* binopts, const char* file,
                            const BinaryResumeToken* token, voxgig_value* ctrl, BinaryInfo* info) {
  BinaryHandle h = read_handle(scripted(fn, binopts, NULL));
  PNError* err = NULL;
  binary_handle_save_resume(&h, file, token, NULL, ctrl, &err);
  if (NULL != info) {
    memset(info, 0, sizeof(*info));
    binary_handle_info(&h, info, NULL);
  }
  return err;
}

static char* sha_field(int wide, const uint8_t* data, size_t n) {
  char* out = (char*)malloc(160);
  digest_field(wide, data, n, out);
  return out;
}

static voxgig_value* over1(const char* name, const char* value) {
  return cmap(1, name, NULL == value ? v_null() : v_str(value));
}

static bool h24_continuation(void) {
  script_reset();
  Kept k = kept_partial();
  bool ok = code_is(k.err, "binary_truncated") && NULL != k.token;
  if (!ok) {
    kept_free(&k);
    WHY = "no partial was kept";
    return false;
  }
  Bytes before = read_all(k.part);
  const char* names[] = { "no etag", "a weak etag", "another etag", "another first byte",
    "another total", "no total" };
  voxgig_value* overs[] = { over1("etag", NULL), over1("etag", "W/\"k1\""), over1("etag", "\"k2\""),
    NULL, over1("content-range", "bytes 5000-19999/30000"),
    over1("content-range", "bytes 5000-19999/*") };
  const char* failed_on = NULL;
  for (int i = 0; i < 6 && NULL == failed_on; i++) {
    REST_FIRST = 3 == i ? 4000 : 5000;
    REST_OVER = overs[i];
    PNError* err = resume_with(s_rest, NULL, k.file, k.token, NULL, NULL);
    Bytes b = { (char*)malloc(before.len + 1), before.len };
    memcpy(b.data, before.data, before.len);
    if (!code_is(err, "binary_resume_invalid") || !bytes_same(read_all(k.part), b) ||
        exists(k.file)) {
      failed_on = names[i];
    }
  }
  script_reset();
  PNError* changed = resume_with(s_whole, cmap(1, "restart", v_bool(false)), k.file, k.token, NULL,
    NULL);
  Bytes b = { (char*)malloc(before.len + 1), before.len };
  memcpy(b.data, before.data, before.len);
  bool unchanged = bytes_same(read_all(k.part), b);

  BinaryResumeToken* elsewhere = with_field(k.token, "match", "{\"id\":\"p1\",\"other\":\"p2\"}", 0);
  PNError* other = resume_with(s_rest, NULL, k.file, elsewhere, NULL, NULL);
  int asked = CALLS;
  binary_resume_token_free(elsewhere);

  uint8_t* part = FULL + 5000;
  char* digest = sha_field(0, part, RSIZE - 5000);
  REST_OVER = over1("content-digest", digest);
  BinaryInfo info;
  PNError* saved = resume_with(s_rest, NULL, k.file, k.token, NULL, &info);
  free(digest);
  bool whole = file_is(k.file, FULL, RSIZE);
  size_t left = entries(k.dir, NULL, 0);
  free(before.data);
  kept_free(&k);
  script_reset();
  if (NULL != failed_on) {
    snprintf(WHYBUF, sizeof(WHYBUF), "a 206 with %s was taken", failed_on);
    WHY = WHYBUF;
    return false;
  }
  EXPECT_CODE(changed, "binary_changed");
  EXPECT(unchanged, "the partial changed");
  EXPECT_CODE(other, "binary_resume_invalid");
  EXPECT(0 == asked, "a token for another record made a request");
  EXPECT(NULL == saved, saved->msg);
  EXPECT(whole, "the continuation did not complete the file");
  EXPECT(!info.verified, "a digest of the part verified the file");
  EXPECT(1 == left, "a partial was left");
  return true;
}

static bool h24_final(void) {
  script_reset();
  Kept k = kept_partial();
  REST_EXTRA = 100;
  PNError* more = resume_with(s_rest, NULL, k.file, k.token, NULL, NULL);
  int asked = CALLS;
  bool none = !exists(k.file);
  kept_free(&k);
  script_reset();
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/g.bin", dir);
  REST_FIRST = 6000;
  BinaryHandle h = read_handle(scripted(s_cut_then_rest, NULL, NULL));
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, NULL, &err);
  int calls = CALLS;
  size_t left = entries(dir, NULL, 0);
  rmtree(dir);
  script_reset();
  EXPECT_CODE(more, "binary_truncated");
  EXPECT(1 == asked, "more than one request for a continuation too long");
  EXPECT(none, "a destination was written");
  EXPECT_CODE(err, "binary_truncated");
  EXPECT(2 == calls, "not two requests for a continuation that starts elsewhere");
  EXPECT(0 == left, "something was left");
  return true;
}

static bool h40_checked(void) {
  const char* names[] = { "another media type", "a coded answer" };
  voxgig_value* overs[] = { over1("content-type", "text/html"), over1("content-encoding", "gzip") };
  for (int i = 0; i < 2; i++) {
    script_reset();
    REST_OVER = overs[i];
    char* dir = tmpdir();
    char file[512];
    snprintf(file, sizeof(file), "%s/g.bin", dir);
    BinaryHandle h = read_handle(scripted(s_cut_then_rest, NULL, NULL));
    PNError* err = NULL;
    binary_handle_save(&h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
    int calls = CALLS;
    bool none = !exists(file);
    char part[600] = "";
    if (NULL != err && NULL != err->resume) snprintf(part, sizeof(part), "%s/%s", dir, err->resume->part);
    Bytes first = { (char*)malloc(5000), 5000 };
    memcpy(first.data, FULL, 5000);
    bool kept = '\0' != part[0] && bytes_same(read_all(part), first);
    rmtree(dir);

    char* bare = tmpdir();
    snprintf(file, sizeof(file), "%s/g.bin", bare);
    h = read_handle(scripted(s_cut_then_rest, NULL, NULL));
    PNError* plain = NULL;
    binary_handle_save(&h, file, NULL, NULL, &plain);
    size_t left = entries(bare, NULL, 0);
    rmtree(bare);

    script_reset();
    Kept k = kept_partial();
    Bytes before = read_all(k.part);
    REST_OVER = overs[i];
    PNError* token = resume_with(s_rest, NULL, k.file, k.token, NULL, NULL);
    bool unchanged = bytes_same(read_all(k.part), before);
    bool nofile = !exists(k.file);
    kept_free(&k);
    script_reset();

    bool ok = code_is(err, "binary_type_unexpected") && 2 == calls && none && kept &&
      code_is(plain, "binary_type_unexpected") && 0 == left &&
      code_is(token, "binary_type_unexpected") && unchanged && nofile;
    if (!ok) {
      snprintf(WHYBUF, sizeof(WHYBUF), "%s: calls %d, kept %d, left %zu, unchanged %d, codes %s %s %s",
        names[i], calls, kept, left, unchanged, NULL == err ? "-" : err->code,
        NULL == plain ? "-" : plain->code, NULL == token ? "-" : token->code);
      WHY = WHYBUF;
      return false;
    }
  }
  return true;
}

static bool h41_digest(void) {
  if (!has("digest")) return true;
  uint8_t* part = FULL + 5000;
  char* part256 = sha_field(0, part, RSIZE - 5000);
  char* whole256 = sha_field(0, FULL, RSIZE);
  char* whole512 = sha_field(1, FULL, RSIZE);
  char* wrong = sha_field(0, (const uint8_t*)"another file", 12);
  const char* why = NULL;

  struct { const char* name; const char* value; bool require; const char* code; } cases[] = {
    { "content-digest", wrong, false, "binary_digest_mismatch" },
    { "content-digest", part256, true, "binary_digest_required" },
    { "content-digest", part256, false, NULL },
    { "repr-digest", whole256, true, NULL },
    { "repr-digest", whole512, true, NULL },
    { "repr-digest", wrong, false, "binary_digest_mismatch" },
  };
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]) && NULL == why; i++) {
    script_reset();
    Kept k = kept_partial();
    Bytes before = read_all(k.part);
    REST_OVER = over1(cases[i].name, cases[i].value);
    BinaryInfo info;
    PNError* err = resume_with(s_rest, cases[i].require ? cmap(1, "digest", cmap(1, "required", v_bool(true))) :
      NULL, k.file, k.token, NULL, &info);
    bool written = exists(k.file);
    bool whole = file_is(k.file, FULL, RSIZE);
    bool unchanged = bytes_same(read_all(k.part), before);
    kept_free(&k);
    if (NULL != cases[i].code) {
      if (!code_is(err, cases[i].code) || written) why = WHYBUF;
      if (1 == i && !unchanged) why = "the partial changed under digest.required";
    } else if (NULL != err) {
      snprintf(WHYBUF, sizeof(WHYBUF), "case %zu: %s", i, err->msg);
      why = WHYBUF;
    } else if (!whole) {
      why = "the resumed file is not whole";
    } else if (2 == i && info.verified) {
      why = "a digest of the part verified the file";
    } else if (2 < i && (!info.verified || 0 != strcmp(info.digest, 3 == i ? "sha-256" : "sha-512"))) {
      why = "a whole file's digest was not verified";
    }
  }

  script_reset();
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/g.bin", dir);
  REST_OVER = over1("content-digest", wrong);
  BinaryHandle h = read_handle(scripted(s_cut_then_rest, NULL, NULL));
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, NULL, &err);
  size_t left = entries(dir, NULL, 0);
  bool mismatch = code_is(err, "binary_digest_mismatch");
  CUT_OVER = over1("repr-digest", whole256);
  REST_OVER = over1("content-digest", part256);
  h = read_handle(scripted(s_cut_then_rest, NULL, NULL));
  PNError* ok = NULL;
  binary_handle_save(&h, file, NULL, NULL, &ok);
  BinaryInfo info;
  memset(&info, 0, sizeof(info));
  binary_handle_info(&h, &info, NULL);
  bool whole = file_is(file, FULL, RSIZE);
  rmtree(dir);
  script_reset();
  free(part256);
  free(whole256);
  free(whole512);
  free(wrong);
  EXPECT(NULL == why, why);
  EXPECT(mismatch, "a continuation's wrong digest passed");
  EXPECT(0 == left, "something was left");
  EXPECT(NULL == ok, ok->msg);
  EXPECT(whole && info.verified, "the whole file's digest was not verified across a resume");
  return true;
}

// A link is made only where the platform really makes one.
static bool linked(const char* to, const char* at) {
  struct stat st;
  return 0 == symlink(to, at) && 0 == lstat(at, &st) && S_ISLNK(st.st_mode);
}

static bool h25_reopened(void) {
  script_reset();
  Kept k = kept_partial();
  if (NULL == k.token) {
    kept_free(&k);
    WHY = "no partial was kept";
    return false;
  }
  bool hashed = NULL != k.token->sha256;
  Bytes before = read_all(k.part);
  char* vdir = tmpdir();
  char victim[512];
  snprintf(victim, sizeof(victim), "%s/victim.bin", vdir);
  write_file(victim, before.data, before.len);
  char away[700];
  snprintf(away, sizeof(away), "%s.away", k.part);
  const char* why = NULL;

  rename(k.part, away);
  if (linked(victim, k.part)) {
    PNError* err = resume_with(s_rest, NULL, k.file, k.token, NULL, NULL);
    if (!code_is(err, "binary_resume_invalid") || 0 != CALLS) why = "a link was taken";
    if (!file_is(victim, before.data, before.len)) why = "the victim changed";
    unlink(k.part);
  } else {
    printf("binary: H25's link case skipped, this platform made no symbolic link\n");
  }
  rename(away, k.part);

  char hard[600];
  snprintf(hard, sizeof(hard), "%s.hard", victim);
  if (0 == link(k.part, hard)) {
    PNError* err = resume_with(s_rest, NULL, k.file, k.token, NULL, NULL);
    if (NULL == why && (!code_is(err, "binary_resume_invalid") || 0 != CALLS)) {
      why = "a second link was taken";
    }
    unlink(hard);
  }

  Bytes other = { (char*)malloc(before.len), before.len };
  memcpy(other.data, before.data, before.len);
  other.data[100] = (char)(other.data[100] ^ 0xff);
  write_file(k.part, other.data, other.len);
  PNError* content = resume_with(s_rest, NULL, k.file, k.token, NULL, NULL);
  if (NULL == why && (!code_is(content, "binary_resume_invalid") || 0 != CALLS)) {
    why = "other content was taken";
  }
  if (NULL == why && !file_is(k.part, other.data, other.len)) why = "the partial was written";
  free(other.data);
  write_file(k.part, before.data, before.len);

  char dest[600];
  snprintf(dest, sizeof(dest), "%s/z.bin", k.dir);
  PNError* elsewhere = resume_with(s_rest, NULL, dest, k.token, NULL, NULL);
  if (NULL == why && (!code_is(elsewhere, "binary_resume_invalid") || 0 != CALLS)) {
    why = "another destination took the partial";
  }
  snprintf(dest, sizeof(dest), "%s/k", k.dir);
  PNError* prefixed = resume_with(s_rest, NULL, dest, k.token, NULL, NULL);
  if (NULL == why && (!code_is(prefixed, "binary_resume_invalid") || 0 != CALLS)) {
    why = "a destination it prefixes took the partial";
  }
  BinaryResumeToken* unbound = with_field(k.token, "sha256", NULL, 0);
  PNError* nohash = resume_with(s_rest, NULL, k.file, unbound, NULL, NULL);
  binary_resume_token_free(unbound);
  if (NULL == why && (!code_is(nohash, "binary_resume_invalid") || 0 != CALLS)) {
    why = "a token without a hash was taken";
  }
  bool unchanged = file_is(k.part, before.data, before.len);
  bool nofile = !exists(k.file);
  free(before.data);
  rmtree(vdir);
  kept_free(&k);
  script_reset();
  EXPECT(hashed, "the token binds no content");
  EXPECT(NULL == why, why);
  EXPECT(unchanged, "the partial changed");
  EXPECT(nofile, "a destination was written");
  return true;
}

static const char* SWAP_PART = NULL;
static const char* SWAP_VICTIM = NULL;
static bool SWAPPED = false;
static bool SWAP_LINKED = false;

static voxgig_value* swapping(void* ud, voxgig_value* p) {
  (void)ud; (void)p;
  if (SWAPPED) return voxgig_new_undef();
  SWAPPED = true;
  char away[700];
  snprintf(away, sizeof(away), "%s.away", SWAP_PART);
  rename(SWAP_PART, away);
  SWAP_LINKED = linked(SWAP_VICTIM, SWAP_PART);
  return voxgig_new_undef();
}

static bool h25_swapped(void) {
  script_reset();
  Kept k = kept_partial();
  char* vdir = tmpdir();
  char victim[512];
  snprintf(victim, sizeof(victim), "%s/victim.bin", vdir);
  write_file(victim, "VICTIM", 6);
  SWAP_PART = k.part;
  SWAP_VICTIM = victim;
  SWAPPED = false;
  SWAP_LINKED = false;
  PNError* err = resume_with(s_rest, NULL, k.file, k.token,
    cmap(1, "progress", vfn(swapping, NULL)), NULL);
  bool untouched = file_is(victim, "VICTIM", 6);
  bool nofile = !exists(k.file);
  rmtree(vdir);
  kept_free(&k);
  script_reset();
  if (SWAPPED && !SWAP_LINKED) {
    printf("binary: H25's swap case skipped, this platform made no symbolic link\n");
    return true;
  }
  EXPECT(SWAPPED, "no progress was reported");
  EXPECT_CODE(err, "binary_resume_invalid");
  EXPECT(untouched, "the victim was written");
  EXPECT(nofile, "the destination was written");
  return true;
}

static voxgig_value* s_kept_then_whole(int call, const char* url, voxgig_value* def) {
  if (0 == call) return cut_at(7000, NULL);
  voxgig_value* range = getp(getp(def, "headers"), "range");
  if (voxgig_is_string(range)) return rest_from(7000, NULL, 0);
  WHOLE_ETAG = "\"k1\"";
  voxgig_value* out = s_whole(call, url, def);
  WHOLE_ETAG = "\"k2\"";
  return out;
}

static bool same_token(const BinaryResumeToken* a, const BinaryResumeToken* b) {
  if (NULL == a || NULL == b) return a == b;
  char* x = binary_resume_token_json(a);
  char* y = binary_resume_token_json(b);
  bool same = 0 == strcmp(x, y);
  free(x);
  free(y);
  return same;
}

// The error masks a credential that the token's match holds.
static bool shows_token(const BinaryResumeToken* shown, const BinaryResumeToken* token) {
  if (NULL == shown || NULL == token) return false;
  BinaryResumeToken same = *shown;
  same.match = token->match;
  return same_token(&same, token);
}

static bool h26_on_error(void) {
  script_reset();
  char* dir = tmpdir();
  char a[512];
  char b[512];
  snprintf(a, sizeof(a), "%s/a.bin", dir);
  snprintf(b, sizeof(b), "%s/b.bin", dir);
  BinaryHandle h = read_handle(scripted(s_kept_then_whole, cmap(1, "attempts", v_int(1)), NULL));
  PNError* err = NULL;
  binary_handle_save(&h, a, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  BinaryResumeToken* resume = NULL == err ? NULL : binary_resume_token_copy(err->resume);
  char* shown = NULL == err ? NULL : pn_error_str(err);
  bool offset = NULL != resume && 7000 == resume->offset;
  bool pathless = NULL != shown && NULL == strstr(shown, dir) && NULL != strstr(shown, "resume");
  BinaryResumeToken* token = binary_handle_token(&h, NULL);
  bool first = shows_token(resume, token);
  PNError* other = NULL;
  binary_handle_save(&h, b, NULL, NULL, &other);
  BinaryResumeToken* cell = binary_handle_token(&h, NULL);
  bool kept = same_token(cell, token);
  binary_resume_token_free(cell);
  binary_resume_token_free(token);
  PNError* again = NULL;
  if (NULL != resume) binary_handle_save_resume(&h, a, resume, NULL, NULL, &again);
  bool whole = file_is(a, FULL, RSIZE);
  cell = binary_handle_token(&h, NULL);
  bool dropped = NULL == cell;
  binary_resume_token_free(cell);
  char only[256];
  size_t left = entries(dir, only, sizeof(only));
  bool named = 2 == left && exists(a) && exists(b);
  rmtree(dir);
  free(shown);
  binary_resume_token_free(resume);
  EXPECT(offset, "the error carries no token at its offset");
  EXPECT(pathless, "the error names a path, or shows no token");
  EXPECT(first, "token() is not the error's token");
  EXPECT(NULL == other, other->msg);
  EXPECT(kept, "a later save of the slot dropped the token");
  EXPECT(NULL == again, again->msg);
  EXPECT(whole, "the resumed file is not whole");
  EXPECT(dropped, "the token outlived its partial");
  EXPECT(named, "the directory holds more than the two files");
  return true;
}

// The token an error carries masks a link that its match holds.
static bool linked_match(void) {
  script_reset();
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/a.bin", dir);
  ProjectNameSDK* sdk = scripted(s_cut_then_rest, cmap(1, "attempts", v_int(1)), NULL);
  voxgig_value* config = map_copied(sdk->rootctx->config);
  voxgig_value* entities = map_copied(getp(config, "entity"));
  voxgig_value* entity = map_copied(getp(entities, READ0->entity));
  setp(entity, "links", clist(1, v_str("at")));
  setp(entities, READ0->entity, entity);
  setp(config, "entity", entities);
  sdk->rootctx->config = config;

  Entity* e = NULL;
  BinaryHandle h = handle(sdk, READ0, &e);
  voxgig_value* matched = held_by(READ0);
  setp(matched, "at", v_str("https://files.test/a?sig=1"));
  e->vt->data(e, matched);
  e->vt->matchv(e, matched);
  PNError* err = NULL;
  binary_handle_save(&h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  BinaryResumeToken* resume = NULL == err ? NULL : binary_resume_token_copy(err->resume);
  bool masked = NULL != resume && NULL != strstr(resume->match, "\"at\":\"[redacted]\"");
  PNError* again = NULL;
  if (NULL != resume) binary_handle_save_resume(&h, file, resume, NULL, NULL, &again);
  bool whole = file_is(file, FULL, RSIZE);
  bool kept = NULL != resume;
  binary_resume_token_free(resume);
  rmtree(dir);
  EXPECT(kept, "no token on the error");
  EXPECT(masked, "the link stands in the token's match");
  EXPECT(NULL == again, again->msg);
  EXPECT(whole, "the resumed file is not whole");
  return true;
}

// Every answer the loop leaves behind is let go once: a cut one before the
// rest is asked for, a refused continuation as it fails, an aborted one
// where the signal stopped it.
#define LET_HEAD 5000

// An answer's stream, each cancel counted; with `stall`, the pull after the
// first LET_HEAD bytes waits past the idle limit before it answers.
typedef struct {
  voxgig_value* inner;
  int cancels;
  size_t given;
  bool stall;
} LetGo;

static LetGo LET[3];
static int LET_SEEN[2];
static int LET_ASKS = 0;
// 0: a cut body continued twice; 1: the rest refused; 2: aborted; 3: a
// stall; 4: a body that ends short.
static int LET_WAY = 0;
static char LET_WHY[512];

static voxgig_value* let_go_next(void* ud, voxgig_value* arg) {
  LetGo* g = (LetGo*)ud;
  if (v_str_eq(arg, "cancel")) {
    g->cancels++;
    return call_vfn(g->inner, arg);
  }
  if (g->stall && LET_HEAD <= g->given) {
    g->stall = false;
    struct timespec ms800 = { 0, 800000000L };
    nanosleep(&ms800, NULL);
  }
  voxgig_value* chunk = call_vfn(g->inner, voxgig_new_undef());
  if (voxgig_is_string(chunk)) g->given += voxgig_string_len(chunk);
  return chunk;
}

static voxgig_value* let_go(voxgig_value* res, int i, bool stall) {
  memset(&LET[i], 0, sizeof(LET[i]));
  LET[i].inner = voxgig_retain(getp(res, "stream"));
  LET[i].stall = stall;
  setp(res, "stream", vfn(let_go_next, &LET[i]));
  return res;
}

// A 200 of the whole file in LET_HEAD pieces, of `len` bytes.
static voxgig_value* let_first(size_t len) {
  voxgig_value* h = typed_headers();
  setp(h, "etag", v_str("\"k1\""));
  setp(h, "content-length", v_str("20000"));
  size_t was = BODY_STEP;
  BODY_STEP = LET_HEAD;
  voxgig_value* out = answer(200, h, FULL, len);
  BODY_STEP = was;
  return out;
}

static voxgig_value* s_let_go(int call, const char* url, voxgig_value* def) {
  (void)url; (void)def;
  if (2 < call) return answer(500, typed_headers(), "", 0);
  if (0 < call) LET_SEEN[LET_ASKS++] = LET[call - 1].cancels;
  if (0 == call) {
    if (LET_WAY < 2) return let_go(cut_at(LET_HEAD, NULL), 0, false);
    return let_go(let_first(4 == LET_WAY ? LET_HEAD : RSIZE), 0, 3 == LET_WAY);
  }
  if (1 == LET_WAY) return let_go(rest_from(LET_HEAD + 1, NULL, 0), 1, false);
  size_t was = BODY_FAIL_AT;
  if (0 == LET_WAY && 1 == call) BODY_FAIL_AT = LET_HEAD;
  voxgig_value* out = rest_from((size_t)call * LET_HEAD, NULL, 0);
  BODY_FAIL_AT = was;
  return let_go(out, call, false);
}

// One way's save into `file`: its error, after the asks are recorded.
static PNError* let_save(int way, voxgig_value* binopts, voxgig_value* ctrl, const char* file) {
  LET_WAY = way;
  LET_ASKS = 0;
  memset(LET, 0, sizeof(LET));
  BinaryHandle h = read_handle(scripted(s_let_go, binopts, NULL));
  PNError* err = NULL;
  binary_handle_save(&h, file, NULL, ctrl, &err);
  return err;
}

static void let_problem(bool good, const char* what) {
  size_t n = strlen(LET_WHY);
  if (!good) snprintf(LET_WHY + n, sizeof(LET_WHY) - n, "%s%s", 0 < n ? "; " : "", what);
}

// The cancels each answer had when the next was asked for, as "[1, 1]".
static const char* let_seen(char* out, size_t cap) {
  snprintf(out, cap, "[");
  for (int i = 0; i < LET_ASKS; i++) {
    size_t n = strlen(out);
    snprintf(out + n, cap - n, "%s%d", 0 < i ? ", " : "", LET_SEEN[i]);
  }
  size_t n = strlen(out);
  snprintf(out + n, cap - n, "]");
  return out;
}

static bool let_go_once(void) {
  script_reset();
  LET_WHY[0] = '\0';
  char* dir = tmpdir();
  char file[5][512];
  for (int i = 0; i < 5; i++) snprintf(file[i], sizeof(file[i]), "%s/r%d.bin", dir, i);
  char what[160];
  char seen[64];

  PNError* cut = let_save(0, NULL, NULL, file[0]);
  bool whole = file_is(file[0], FULL, RSIZE);
  snprintf(what, sizeof(what), "cut: released before each ask %s", let_seen(seen, sizeof(seen)));
  let_problem(2 == LET_ASKS && 1 == LET_SEEN[0] && 1 == LET_SEEN[1], what);
  snprintf(what, sizeof(what), "cut: released %d, %d, %d", LET[0].cancels, LET[1].cancels,
    LET[2].cancels);
  let_problem(1 == LET[0].cancels && 1 == LET[1].cancels && 1 == LET[2].cancels, what);

  PNError* refused = let_save(1, NULL, NULL, file[1]);
  snprintf(what, sizeof(what), "refused: released %d, %d", LET[0].cancels, LET[1].cancels);
  let_problem(1 == LET[0].cancels && 1 == LET[1].cancels, what);

  CANCEL = 0;
  PNError* aborted = let_save(2, NULL, cmap(2, "signal", binary_signal(&CANCEL), "progress",
    vfn(cancel_fn, NULL)), file[2]);
  snprintf(what, sizeof(what), "aborted: released %d", LET[0].cancels);
  let_problem(1 == LET[0].cancels, what);

  PNError* stalled = let_save(3, cmap(1, "idle", v_int(200)), NULL, file[3]);
  bool stalled_whole = file_is(file[3], FULL, RSIZE);
  snprintf(what, sizeof(what), "stall: at ask %s, released %d, %d", let_seen(seen, sizeof(seen)),
    LET[0].cancels, LET[1].cancels);
  let_problem(1 == LET_ASKS && 1 == LET_SEEN[0] && 1 == LET[0].cancels && 1 == LET[1].cancels,
    what);

  PNError* ended = let_save(4, NULL, NULL, file[4]);
  bool ended_whole = file_is(file[4], FULL, RSIZE);
  snprintf(what, sizeof(what), "short: at ask %s, released %d, %d", let_seen(seen, sizeof(seen)),
    LET[0].cancels, LET[1].cancels);
  let_problem(1 == LET_ASKS && 1 == LET_SEEN[0] && 1 == LET[0].cancels && 1 == LET[1].cancels,
    what);
  rmtree(dir);
  script_reset();

  EXPECT(NULL == cut, cut->msg);
  EXPECT(whole, "the file is not the whole");
  EXPECT_CODE(refused, "binary_truncated");
  EXPECT_CODE(aborted, "request_aborted");
  EXPECT(NULL == stalled, stalled->msg);
  EXPECT(stalled_whole, "the stalled file is not the whole");
  EXPECT(NULL == ended, ended->msg);
  EXPECT(ended_whole, "the short file is not the whole");
  EXPECT('\0' == LET_WHY[0], LET_WHY);
  return true;
}

// H44: a kept partial holds exactly what its token binds. The fs plugin's
// file calls are faulted through its seam.
static int FILLED = 0;
static int CUTBACKS = 0;

// A disk that fills: the first write passes, the second writes half of what
// it is given, and every one after fails.
static int64_t filling(int fd, const uint8_t* buf, size_t len, int64_t at) {
  if (2 < ++FILLED) {
    errno = ENOSPC;
    return -1;
  }
  return (int64_t)pwrite(fd, buf, 2 == FILLED ? len / 2 : len, (off_t)at);
}

static int stuck(int fd, int64_t len) {
  (void)fd; (void)len;
  CUTBACKS++;
  errno = EIO;
  return -1;
}

static size_t part_files(const char* dir) {
  DIR* d = opendir(dir);
  size_t n = 0;
  for (struct dirent* e; NULL != d && NULL != (e = readdir(d));) {
    size_t len = strlen(e->d_name);
    if (5 <= len && 0 == strcmp(e->d_name + len - 5, ".part")) n++;
  }
  if (NULL != d) closedir(d);
  return n;
}

// The whole file, with a strong validator, a quarter at a time.
static voxgig_value* s_quarters(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url; (void)def;
  voxgig_value* h = typed_headers();
  setp(h, "etag", v_str("\"k1\""));
  setp(h, "content-length", v_str("20000"));
  size_t was = BODY_STEP;
  BODY_STEP = RSIZE / 4;
  voxgig_value* out = answer(200, h, FULL, RSIZE);
  BODY_STEP = was;
  return out;
}

static voxgig_value* s_cut_then_restart(int call, const char* url, voxgig_value* def) {
  if (0 == call) return s_cut(call, url, def);
  return let_go(s_whole(call, url, def), 0, false);
}

static bool h44_rolled_back(void) {
  script_reset();
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/w.bin", dir);
  BinaryHandle h = read_handle(scripted(s_quarters, NULL, NULL));
  FILLED = 0;
  binary_file_write = filling;
  PNError* err = NULL;
  binary_handle_save(&h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  binary_file_write = NULL;
  int calls = CALLS;
  BinaryResumeToken* token = NULL == err ? NULL : binary_resume_token_copy(err->resume);
  long long offset = NULL == token ? 0 : (long long)token->offset;
  char part[600] = "";
  if (NULL != token && NULL != token->part) snprintf(part, sizeof(part), "%s/%s", dir, token->part);
  struct stat st;
  bool there = '\0' != part[0] && 0 == stat(part, &st);
  long long held = there ? (long long)st.st_size : -1;
  PNError* again = NULL;
  bool whole = false;
  size_t left = 1;
  if (there && 0 < offset && held == offset) {
    REST_FIRST = (size_t)offset;
    again = resume_with(s_rest, NULL, file, token, NULL, NULL);
    whole = file_is(file, FULL, RSIZE);
    left = part_files(dir);
  }
  rmtree(dir);
  binary_resume_token_free(token);
  script_reset();
  EXPECT_CODE(err, "binary_path_refused");
  EXPECT(1 == calls, "a write that failed was asked again");
  EXPECT(0 < offset, "the error carries no token");
  EXPECT(there, "the token's partial is gone");
  snprintf(WHYBUF, sizeof(WHYBUF), "the partial holds %lld bytes, its token %lld", held, offset);
  EXPECT(held == offset, WHYBUF);
  EXPECT(NULL == again, again->msg);
  EXPECT(whole, "the file is not the source");
  EXPECT(0 == left, "a partial is left beside the destination");
  return true;
}

static bool h44_not_kept(void) {
  script_reset();
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/w.bin", dir);
  BinaryHandle h = read_handle(scripted(s_quarters, NULL, NULL));
  FILLED = 0;
  CUTBACKS = 0;
  binary_file_write = filling;
  binary_file_truncate = stuck;
  PNError* err = NULL;
  binary_handle_save(&h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  binary_file_write = NULL;
  binary_file_truncate = NULL;
  long long from = NULL == err || NULL == err->resume ? -1 : (long long)err->resume->offset;
  BinaryResumeToken* cell = binary_handle_token(&h, NULL);
  bool held = NULL != cell;
  binary_resume_token_free(cell);
  size_t left = part_files(dir);
  bool written = exists(file);
  rmtree(dir);
  EXPECT_CODE(err, "binary_path_refused");
  snprintf(WHYBUF, sizeof(WHYBUF), "the error carries a token from %lld", from);
  EXPECT(from < 0, WHYBUF);
  EXPECT(!held, "the client holds a token for the slot");
  EXPECT(0 == left, "a partial is left beside the destination");
  EXPECT(!written, "the destination was written");
  EXPECT(0 < CUTBACKS, "the partial was never cut back");
  return true;
}

static bool h44_restart_released(void) {
  script_reset();
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/g.bin", dir);
  memset(LET, 0, sizeof(LET));
  BinaryHandle h = read_handle(scripted(s_cut_then_restart, NULL, NULL));
  binary_file_truncate = stuck;
  PNError* err = NULL;
  binary_handle_save(&h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &err);
  binary_file_truncate = NULL;
  int calls = CALLS;
  int released = LET[0].cancels;
  size_t left = part_files(dir);
  BinaryResumeToken* cell = binary_handle_token(&h, NULL);
  bool held = NULL != cell;
  binary_resume_token_free(cell);
  rmtree(dir);
  EXPECT_CODE(err, "binary_path_refused");
  EXPECT(2 == calls, "not two requests");
  snprintf(WHYBUF, sizeof(WHYBUF), "the restart's answer was let go %d time(s)", released);
  EXPECT(1 == released, WHYBUF);
  EXPECT(0 == left, "a partial is left beside the destination");
  EXPECT(!held, "the client holds a token for the slot");
  return true;
}

// H45: a save is committed by its sync and its close.
static int failed_sync(int fd) {
  (void)fd;
  errno = EIO;
  return -1;
}

// A close that fails has still let its descriptor go.
static int failed_close(int fd) {
  close(fd);
  errno = EIO;
  return -1;
}

static bool h45_commit(void) {
  const char* names[] = { "sync", "close", "resumed" };
  for (int i = 0; i < 3; i++) {
    script_reset();
    Kept k;
    memset(&k, 0, sizeof(k));
    char* dir = NULL;
    char file[512];
    if (2 == i) {
      k = kept_partial();
      if (NULL == k.token) {
        kept_free(&k);
        WHY = "no partial was kept";
        return false;
      }
      dir = k.dir;
      snprintf(file, sizeof(file), "%s", k.file);
    } else {
      dir = tmpdir();
      snprintf(file, sizeof(file), "%s/c.bin", dir);
    }
    PNError* err = NULL;
    if (0 == i) binary_file_sync = failed_sync;
    else binary_file_close = failed_close;
    if (2 == i) {
      err = resume_with(s_rest, NULL, file, k.token, NULL, NULL);
    } else {
      BinaryHandle h = read_handle(scripted(s_quarters, NULL, NULL));
      binary_handle_save(&h, file, NULL, NULL, &err);
    }
    binary_file_sync = NULL;
    binary_file_close = NULL;
    bool refused = NULL != err && 0 == strcmp(err->code, "binary_path_refused");
    bool written = exists(file);
    size_t left = part_files(dir);
    if (2 == i) kept_free(&k);
    else rmtree(dir);
    script_reset();
    snprintf(WHYBUF, sizeof(WHYBUF), "%s: wanted binary_path_refused, got %.200s%s%.200s", names[i],
      NULL == err ? "none" : err->code, NULL == err ? "" : ": ", NULL == err ? "" : err->msg);
    EXPECT(refused, WHYBUF);
    snprintf(WHYBUF, sizeof(WHYBUF), "%s: the destination was written", names[i]);
    EXPECT(!written, WHYBUF);
    snprintf(WHYBUF, sizeof(WHYBUF), "%s: a partial is left beside the destination", names[i]);
    EXPECT(0 == left, WHYBUF);
  }
  return true;
}

// H38: a body fault touches a transfer and nothing else.
static voxgig_value* s_json_then_file(int call, const char* url, voxgig_value* def) {
  (void)url; (void)def;
  if (0 == call) {
    voxgig_value* h = cmap(1, "content-type", v_str("application/json"));
    const char* json = "{\"id\":\"p1\",\"name\":\"abcdefghijklmnop\"}";
    voxgig_value* out = answer(200, h, json, strlen(json));
    setp(out, "body", v_str(json));
    setp(out, "json", json_thunk(json_parse(json)));
    return out;
  }
  return answer(200, file_headers(sizeof(CONTENT)), CONTENT, sizeof(CONTENT));
}

static bool h38_faults(void) {
  voxgig_value* netsim = cmap(2, "active", v_bool(true), "body", cmap(2,
    "cut", cmap(1, "after", v_int(10)), "corrupt", cmap(1, "at", v_int(2))));
  ProjectNameSDK* sdk = scripted(s_json_then_file, NULL, cmap(1, "feature", cmap(2,
    "binary", cmap(1, "active", v_bool(true)), "netsim", netsim)));
  PNError* err = NULL;
  voxgig_value* data = sdk_direct(sdk, cmap(2, "path", v_str("/x"), "method", v_str("GET")), &err);
  bool whole = NULL == err && NULL != strstr(voxgig_jsonify(data, NULL), "abcdefghijklmnop");
  BinaryHandle h = read_handle(sdk);
  size_t len = 0;
  PNError* cut = NULL;
  free(binary_handle_bytes(&h, NULL, NULL, &len, &cut));
  PNError* next = NULL;
  uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &next);
  bool clean = NULL != got && sizeof(CONTENT) == len && 0 == memcmp(got, CONTENT, len);
  free(got);
  EXPECT(whole, NULL == err ? "the JSON call took the fault" : err->msg);
  EXPECT_CODE(cut, "binary_truncated");
  EXPECT(NULL == next && clean, "the next bytes() was not whole");
  return true;
}

static const char* def_header(voxgig_value* def, const char* name) {
  voxgig_value* h = getp(def, "headers");
  if (!voxgig_is_map(h)) return "";
  voxgig_map* m = voxgig_as_map(h);
  for (size_t i = 0; i < m->len; i++) {
    if (0 == ascii_casecmp(m->entries[i].key, name) && voxgig_is_string(m->entries[i].value)) {
      return voxgig_as_string(m->entries[i].value);
    }
  }
  return "";
}

// ---- the arguments block ------------------------------------------------------
//
// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them.

#define ARGS_MAX 16
#define ARG_FILE 1000

static const char* const KINDS[] = { "query", "header", "cookie", "params" };

typedef struct {
  const char* kind;
  const char* name;
  const char* wire;
  voxgig_value* value;
  bool needed;
} Arg;

typedef struct {
  Arg at[ARGS_MAX];
  size_t n;
} Args;

// The slot the cases drive, its arguments, and the entity's own load.
static struct {
  const Slot* slot;
  Args args;
  voxgig_value* load;
} ARGUED;

static int ARG_RAN = 0;
static int ARG_FAILED = 0;
static size_t ARG_CUT = 0;
static bool ARG_RECORD = false;

static bool arg_reads(void) {
  return 0 == strcmp("load", ARGUED.slot->op);
}

static bool selects(voxgig_value* point, const char* name) {
  voxgig_list* exist = listed(getpath2(point, "select", "exist"));
  for (size_t i = 0; NULL != exist && i < exist->len; i++) {
    if (v_str_eq(exist->items[i], name)) return true;
  }
  return false;
}

static bool declares(voxgig_value* point, const char* kind, const char* name) {
  voxgig_list* args = declared(point, kind);
  for (size_t i = 0; NULL != args && i < args->len; i++) {
    if (v_str_eq(getp(args->items[i], "name"), name)) return true;
  }
  return false;
}

// A value of its own for the nth argument, where its type is a plain one.
static voxgig_value* plain_value(voxgig_value* arg, size_t n) {
  const char* type = get_str(arg, "type");
  char text[24];
  snprintf(text, sizeof(text), "a%zu", n);
  if (NULL == type) return NULL;
  if (NULL != strstr(type, "STRING") || NULL != strstr(type, "ANY")) return v_str(text);
  if (NULL != strstr(type, "INTEGER") || NULL != strstr(type, "NUMBER")) return v_int(10 + (int64_t)n);
  return NULL != strstr(type, "BOOLEAN") ? v_bool(true) : NULL;
}

static size_t named_so(voxgig_value* point, const char* name) {
  size_t n = 0;
  for (size_t k = 0; k < 4; k++) {
    voxgig_list* args = declared(point, KINDS[k]);
    for (size_t i = 0; NULL != args && i < args->len; i++) {
      n += v_str_eq(getp(args->items[i], "name"), name) ? 1 : 0;
    }
  }
  return n;
}

// The arguments an endpoint takes outside its path that hold one plain value,
// each by a name no other one has.
static Args slot_args(voxgig_value* point) {
  Args out = { .n = 0 };
  for (size_t k = 0; k < 3; k++) {
    voxgig_list* args = declared(point, KINDS[k]);
    for (size_t i = 0; NULL != args && i < args->len && out.n < ARGS_MAX; i++) {
      const char* name = get_str(args->items[i], "name");
      const char* wire = wire_of(args->items[i]);
      voxgig_value* value = plain_value(args->items[i], out.n);
      if (NULL == value || 1 != named_so(point, name) || (1 == k && is_set(wire))) continue;
      out.at[out.n++] = (Arg){ KINDS[k], name, wire, value, selects(point, name) };
    }
  }
  return out;
}

// The arguments of a kind, or all, each with another value.
static Args changed(Args args, const char* kind) {
  for (size_t i = 0; i < args.n; i++) {
    voxgig_value* value = args.at[i].value;
    char text[64];
    if (NULL != kind && 0 != strcmp(kind, args.at[i].kind)) continue;
    if (voxgig_is_string(value)) {
      snprintf(text, sizeof(text), "%sx", voxgig_as_string(value));
      args.at[i].value = v_str(text);
    } else if (voxgig_is_int(value)) {
      args.at[i].value = v_int(100 + voxgig_as_int(value));
    }
  }
  return args;
}

static bool is_needed(const Arg* arg) { return arg->needed; }

static bool is_header(const Arg* arg) { return 0 == strcmp("header", arg->kind); }

static bool in_query(const Arg* arg) { return 0 == strcmp("query", arg->kind); }

// The client's params are strings and numbers.
static bool in_params(const Arg* arg) { return in_query(arg) && !voxgig_is_bool(arg->value); }

static bool is_renamed(const Arg* arg) { return 0 == named_so(ARGUED.slot->point, arg->wire); }

static bool is_shared(const Arg* arg) {
  return NULL != ARGUED.load && !selects(ARGUED.load, arg->name) &&
    declares(ARGUED.load, arg->kind, arg->name);
}

static Args picked(Args args, bool (*when)(const Arg*)) {
  Args out = { .n = 0 };
  for (size_t i = 0; i < args.n; i++) {
    if (when(&args.at[i])) out.at[out.n++] = args.at[i];
  }
  return out;
}

static voxgig_value* naming(voxgig_value* out, Args args) {
  for (size_t i = 0; i < args.n; i++) setp(out, args.at[i].name, args.at[i].value);
  return out;
}

static voxgig_value* matching(Args args) {
  return naming(held_by(ARGUED.slot), args);
}

static voxgig_value* without(voxgig_value* match, Args args) {
  for (size_t i = 0; i < args.n; i++) voxgig_delprop(match, v_str(args.at[i].name));
  return match;
}

typedef struct {
  char* at[2 * ARGS_MAX];
  size_t n;
} Notes;

static bool same_name(const char* kind, const char* a, const char* b) {
  return 0 == (0 == strcmp("header", kind) ? ascii_casecmp(a, b) : strcmp(a, b));
}

// Notes a value sent under any name of the slot's arguments.
static void note(Notes* out, const char* kind, const char* name, const char* value) {
  bool known = false;
  for (size_t i = 0; i < ARGUED.args.n; i++) {
    const Arg* arg = &ARGUED.args.at[i];
    known = known || same_name(kind, name, arg->name) || same_name(kind, name, arg->wire);
  }
  if (0 == strcmp("header", kind) && is_set(name)) known = false;
  if (!known || 2 * ARGS_MAX <= out->n) return;
  size_t size = strlen(kind) + strlen(name) + strlen(value) + 3;
  char* text = (char*)malloc(size);
  snprintf(text, size, "%s %s=%s", kind, name, value);
  for (char* c = text + strlen(kind); 0 == strcmp("header", kind) && '=' != *c; c++) {
    *c = (char)ascii_lower((unsigned char)*c);
  }
  out->at[out->n++] = text;
}

static char* unescaped(char* text) {
  char* to = text;
  for (const char* from = text; '\0' != *from; from++) {
    unsigned byte = (unsigned char)*from;
    if ('%' == from[0] && '\0' != from[1] && '\0' != from[2] && 1 == sscanf(from + 1, "%2x", &byte)) {
      from += 2;
    }
    *to++ = (char)byte;
  }
  *to = '\0';
  return text;
}

static void note_pairs(Notes* out, const char* kind, const char* text, const char* sep) {
  char* copy = strdup(text);
  for (char* pair = strtok(copy, sep); NULL != pair; pair = strtok(NULL, sep)) {
    char* eq = strchr(pair, '=');
    if (NULL == eq) continue;
    *eq = '\0';
    note(out, kind, unescaped(pair + strspn(pair, " ")), unescaped(eq + 1));
  }
  free(copy);
}

static char* joined(Notes* notes) {
  Bytes out = { NULL, 0 };
  adds(&out, "");
  qsort(notes->at, notes->n, sizeof(char*), key_cmp);
  for (size_t i = 0; i < notes->n; i++) {
    if (0 < i) adds(&out, ", ");
    adds(&out, notes->at[i]);
    free(notes->at[i]);
  }
  return out.data;
}

// What a request carries under any name of the slot's arguments.
static char* carried(const char* url, voxgig_value* def) {
  Notes out = { .n = 0 };
  voxgig_value* headers = getp(def, "headers");
  for (size_t i = 0; voxgig_is_map(headers) && i < voxgig_as_map(headers)->len; i++) {
    char* value = voxgig_stringify(voxgig_as_map(headers)->entries[i].value, -1);
    note(&out, "header", voxgig_as_map(headers)->entries[i].key, value);
    free(value);
  }
  const char* query = strchr(url, '?');
  if (NULL != query) note_pairs(&out, "query", query + 1, "&");
  note_pairs(&out, "cookie", def_header(def, "cookie"), ";");
  return joined(&out);
}

static char* expected(Args args) {
  Notes out = { .n = 0 };
  for (size_t i = 0; i < args.n; i++) {
    char* value = voxgig_stringify(args.at[i].value, -1);
    note(&out, args.at[i].kind, args.at[i].wire, value);
    free(value);
  }
  return joined(&out);
}

static bool carries(const char* got, Args want) {
  char* text = expected(want);
  bool same = 0 == strcmp(got, text);
  if (!same) snprintf(WHYBUF, sizeof(WHYBUF), "a request carried [%s], not [%s]", got, text);
  free(text);
  return same;
}

// Whether the scripted transport was asked n times, with these arguments.
static bool asked_for(int n, const Args want[]) {
  if (n != CALLS) {
    snprintf(WHYBUF, sizeof(WHYBUF), "%d request(s), not %d", CALLS, n);
    return false;
  }
  bool same = true;
  for (int i = 0; same && i < n; i++) {
    char* got = carried(CALL_URL[i], CALL_DEF[i]);
    same = carries(got, want[i]);
    free(got);
  }
  return same;
}

#define EXPECT_ASKED(n, ...) do { if (!asked_for((n), (const Args[]){ __VA_ARGS__ })) { \
  WHY = WHYBUF; return false; } } while (0)

static const uint8_t* arg_file(void) {
  static uint8_t file[ARG_FILE];
  memset(file, 'z', sizeof(file));
  memcpy(file, "FILE-", 5);
  return file;
}

// The part of the file a read asks for, cut short once at ARG_CUT, or a record.
static voxgig_value* argued_answer(int call, const char* url, voxgig_value* def) {
  (void)call; (void)url;
  if (ARG_RECORD || !arg_reads()) {
    const char* json = "{\"id\":\"p1\"}";
    free(drain_body(def));
    voxgig_value* record = answer(200, cmap(1, "content-type", v_str("application/json")), json,
      strlen(json));
    setp(record, "body", v_str(json));
    setp(record, "json", json_thunk(json_parse(json)));
    return record;
  }
  int start = 0;
  int end = ARG_FILE - 1;
  bool ranged = 2 == sscanf(def_header(def, "range"), "bytes=%d-%d", &start, &end);
  size_t size = (size_t)(end - start + 1);
  char length[32];
  char within[64];
  snprintf(length, sizeof(length), "%zu", size);
  snprintf(within, sizeof(within), "bytes %d-%d/%d", start, end, ARG_FILE);
  voxgig_value* headers = cmap(3, "content-type", v_str(ARGUED.slot->media), "etag", v_str(ETAG),
    "content-length", v_str(length));
  if (ranged) setp(headers, "content-range", v_str(within));
  size_t cut = 0 == ARG_CUT ? size : ARG_CUT;
  ARG_CUT = 0;
  return answer(ranged ? 206 : 200, headers, arg_file() + start, cut);
}

// A slot's handle on an entity that holds this match alone.
typedef struct {
  Entity* ent;
  BinaryHandle h;
} ArgCall;

static ArgCall argued(voxgig_value* match, voxgig_value* binary, voxgig_value* sdkopts) {
  ProjectNameSDK* sdk = scripted(argued_answer, binary, sdkopts);
  Entity* e = sdk_entity(sdk, ARGUED.slot->entity, NULL);
  e->vt->matchv(e, match);
  return (ArgCall){ e, entity_binary(e, '\0' == ARGUED.slot->slot[0] ? NULL : ARGUED.slot->slot) };
}

static PNError* arg_send(ArgCall* c, voxgig_value* ctrl) {
  PNError* err = NULL;
  size_t len = 0;
  if (arg_reads()) free(binary_handle_bytes(&c->h, NULL, ctrl, &len, &err));
  else binary_handle_put(&c->h, binary_bytes(arg_file(), ARG_FILE, NULL, NULL), NULL, ctrl, &err);
  return err;
}

#define ARG_SEND(c, ctrl) do { PNError* aerr_ = arg_send((c), (ctrl)); \
  EXPECT(NULL == aerr_, aerr_->msg); } while (0)

static bool a_each_once(void) {
  ArgCall c = argued(matching(ARGUED.args), NULL, NULL);
  PNError* err = NULL;
  int n = 1;
  ARG_SEND(&c, NULL);
  if (arg_reads()) {
    size_t len = 0;
    free(binary_handle_bytes(&c.h, cmap(1, "range", span(0, 5)), NULL, &len, &err));
    EXPECT(NULL == err, err->msg);
    n++;
  }
  if (arg_reads() && has("stream")) {
    BinaryReadStream* rs = binary_handle_stream(&c.h, NULL, NULL, &err);
    uint8_t buf[512];
    while (NULL != rs && 0 < binary_read_stream_read(rs, buf, sizeof(buf), &err)) {}
    binary_read_stream_free(rs);
    EXPECT(NULL == err, err->msg);
    n++;
  }
  EXPECT_ASKED(n, ARGUED.args, ARGUED.args, ARGUED.args);
  return true;
}

static bool a_left_out(void) {
  Args needed = picked(ARGUED.args, is_needed);
  ArgCall c = argued(matching(needed), NULL, NULL);
  ARG_SEND(&c, NULL);
  EXPECT_ASKED(1, needed);
  return true;
}

static bool a_by_sent_name(void) {
  Args renamed = picked(ARGUED.args, is_renamed);
  voxgig_value* match = without(matching(ARGUED.args), renamed);
  for (size_t i = 0; i < renamed.n; i++) setp(match, renamed.at[i].wire, renamed.at[i].value);
  ArgCall c = argued(match, NULL, NULL);
  ARG_SEND(&c, NULL);
  EXPECT_ASKED(1, ARGUED.args);
  return true;
}

static bool a_match_kept(void) {
  Args others = changed(ARGUED.args, NULL);
  ArgCall c = argued(matching(ARGUED.args), NULL, NULL);
  ARG_SEND(&c, NULL);
  ARG_SEND(&c, NULL);
  EXPECT(voxgig_equals(c.ent->vt->matchv(c.ent, NULL), matching(ARGUED.args)),
    "a call changed the match");
  c.ent->vt->matchv(c.ent, matching(others));
  ARG_SEND(&c, NULL);
  EXPECT_ASKED(3, ARGUED.args, ARGUED.args, others);
  return true;
}

static bool a_own_header(void) {
  Args want = ARGUED.args;
  Arg* header = want.at;
  while (!is_header(header)) header++;
  ArgCall c = argued(matching(ARGUED.args), NULL, NULL);
  ARG_SEND(&c, cmap(1, "headers", cmap(1, header->wire, v_str("own"))));
  header->value = v_str("own");
  EXPECT_ASKED(1, want);
  return true;
}

static bool a_before_params(void) {
  Args others = changed(ARGUED.args, "query");
  ArgCall c = argued(matching(ARGUED.args), NULL,
    cmap(1, "params", naming(voxgig_new_map(), picked(others, in_params))));
  ARG_SEND(&c, NULL);
  c.ent->vt->matchv(c.ent, without(matching(ARGUED.args), picked(ARGUED.args, in_params)));
  ARG_SEND(&c, NULL);
  EXPECT_ASKED(2, ARGUED.args, others);
  return true;
}

static bool a_required(void) {
  Args needed = picked(ARGUED.args, is_needed);
  Args last = { .at = { needed.at[needed.n - 1] }, .n = 1 };
  ArgCall c = argued(without(matching(ARGUED.args), last), NULL, NULL);
  EXPECT_CODE(arg_send(&c, NULL), "point_no_match");
  EXPECT_ASKED(0, last);
  return true;
}

static bool loads_shared(voxgig_value* match, Args shared) {
  Args none = { .n = 0 };
  ArgCall c = argued(match, NULL, NULL);
  PNError* err = NULL;
  c.ent->vt->load(c.ent, params(ARGUED.load), NULL, &err);
  EXPECT(NULL == err, err->msg);
  c.ent->vt->load(c.ent, naming(params(ARGUED.load), shared), NULL, &err);
  EXPECT(NULL == err, err->msg);
  EXPECT_ASKED(2, none, shared);
  return true;
}

// Only the arguments the entity's own load takes too are looked for.
static bool a_own_load(void) {
  Args all = ARGUED.args;
  voxgig_value* match = matching(all);
  ARG_RECORD = true;
  ARGUED.args = picked(all, is_shared);
  bool ok = loads_shared(match, ARGUED.args);
  ARGUED.args = all;
  return ok;
}

// What every call gives, each a value of its type, or NULL where one has no
// plain value.
static voxgig_value* given(void) {
  voxgig_value* out = held_by(ARGUED.slot);
  for (size_t k = 0; k < 4; k++) {
    voxgig_list* args = declared(ARGUED.slot->point, KINDS[k]);
    for (size_t i = 0; NULL != args && i < args->len; i++) {
      const char* name = get_str(args->items[i], "name");
      voxgig_value* value = plain_value(args->items[i], 0);
      if (v_is_noval(getp(out, name))) continue;
      if (NULL == value) return NULL;
      setp(out, name, value);
    }
  }
  return out;
}

static bool a_validated(void) {
  for (int strict = 0; strict < 2; strict++) {
    ArgCall c = argued(naming(given(), ARGUED.args), NULL, cmap(1, "feature", cmap(2,
      "binary", cmap(1, "active", v_bool(true)),
      "validate", cmap(2, "active", v_bool(true), "strict", v_bool(1 == strict)))));
    ARG_SEND(&c, NULL);
    EXPECT_ASKED(1, ARGUED.args);
  }
  return true;
}

static bool saved_whole(const char* file) {
  ARG_CUT = 400;
  ArgCall c = argued(matching(ARGUED.args), NULL, NULL);
  PNError* err = NULL;
  binary_handle_save(&c.h, file, NULL, NULL, &err);
  EXPECT(NULL == err, err->msg);
  EXPECT(file_is(file, arg_file(), ARG_FILE), "the saved file is not whole");
  EXPECT_ASKED(2, ARGUED.args, ARGUED.args);
  return true;
}

static bool saved_from_token(const char* file) {
  ARG_CUT = 400;
  ArgCall c = argued(matching(ARGUED.args), cmap(1, "attempts", v_int(1)), NULL);
  PNError* cut = NULL;
  binary_handle_save(&c.h, file, cmap(1, "keepPartial", v_bool(true)), NULL, &cut);
  EXPECT(NULL != cut && NULL != cut->resume, "the cut save kept no token");
  ARG_CUT = 0;
  c = argued(matching(ARGUED.args), NULL, NULL);
  PNError* err = NULL;
  binary_handle_save_resume(&c.h, file, cut->resume, NULL, NULL, &err);
  EXPECT(NULL == err, err->msg);
  EXPECT(file_is(file, arg_file(), ARG_FILE), "the resumed file is not whole");
  EXPECT_ASKED(1, ARGUED.args);
  return true;
}

static bool a_resumed(void) {
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/args.bin", dir);
  bool ok = saved_whole(file) && 0 == unlink(file) && saved_from_token(file);
  rmtree(dir);
  return ok;
}

static void argue(bool when, const char* name, bool (*fn)(void)) {
  char label[256];
  const Slot* s = ARGUED.slot;
  if (!when) return;
  snprintf(label, sizeof(label), "%s.%s:%s: %s", s->entity, s->op,
    '\0' == s->slot[0] ? "(unnamed)" : s->slot, name);
  ARG_CUT = 0;
  ARG_RECORD = false;
  run_block(&ARG_RAN, &ARG_FAILED, "arguments", label, fn);
}

static void argue_slot(const Slot* s) {
  voxgig_list* points = points_of(s->entity, s->op);
  voxgig_list* loads = points_of(s->entity, "load");
  size_t named = 0;
  for (size_t i = 0; NULL != points && i < points->len; i++) {
    const char* action = get_str(getp(points->items[i], "select"), "$action");
    if (0 == strcmp(NULL == action ? "" : action, s->slot)) named++;
  }
  ARGUED.slot = s;
  ARGUED.args = slot_args(s->point);
  ARGUED.load = NULL;
  for (size_t i = 0; NULL != loads && i < loads->len && NULL == ARGUED.load; i++) {
    voxgig_value* point = loads->items[i];
    bool binary = false;
    get_bool(getp(point, "response"), "binary", &binary);
    if (!binary && NULL == get_str(getp(point, "select"), "$action")) ARGUED.load = point;
  }
  if (0 == ARGUED.args.n || 1 != named) return;

  argue(true, "each argument the match holds is sent once, by its own name", a_each_once);
  argue(true, "an argument the match leaves out is not sent", a_left_out);
  argue(0 < picked(ARGUED.args, is_renamed).n,
    "the match may hold an argument by the name it is sent under", a_by_sent_name);
  argue(true, "a call leaves the match as it was, and the next one sends what it then holds",
    a_match_kept);
  argue(0 < picked(ARGUED.args, is_header).n, "a header the call passes itself is sent instead",
    a_own_header);
  argue(0 < picked(ARGUED.args, in_params).n,
    "the match comes before the client's params, which give what it lacks", a_before_params);
  // An operation's only endpoint is taken whatever the match lacks.
  argue(0 < picked(ARGUED.args, is_needed).n && '\0' != s->slot[0] && 1 < points->len,
    "a required argument the match lacks stops the call before a request", a_required);
  argue(0 < picked(ARGUED.args, is_shared).n,
    "the entity's own load takes them from its call alone", a_own_load);
  argue(featured("validate") && NULL != given(), "validate passes what the match holds, strict or not", a_validated);
  argue(arg_reads() && has("fs") && has("resume"),
    "a save that is resumed sends them on each request, from a kept token too", a_resumed);
}

// ---- the session block: an upload that survives a broken connection ------------
//
// The listener is a thread of this process that serves one connection at a
// time, and reads what a case planned (its fault) under one lock as each
// request arrives, before it answers a byte; a case reads what was stored
// under the same lock.

#define SESSION_SIZE 5000

typedef struct {
  char entity[64];
  char path[128];
  char dialect[8];
} SessionRef;

static SessionRef SESSIONS[8];
static size_t NSESSION = 0;

typedef struct {
  char id[16];
  int64_t size;
  Bytes bytes;
  char dialect[8];
  char location[256];
} SessionKept;

static pthread_mutex_t SLOCK = PTHREAD_MUTEX_INITIALIZER;
static SessionKept SKEPT[128];
static int NSKEPT = 0;
static char SFAULT[16] = "";
static int SPATCHES = 0;
static size_t SPATCH_LEN[256];
static char SPATCH_COMPLETE[256][8];
static char SPATCH_TUS[256][16];
static int SREADS = 0;
static int SLISTEN = -1;
static int SPORT = 0;
static int SOTHER = -1;
static int SOTHER_PORT = 0;
static char SBASE[64];
static char SOTHERBASE[64];
#define SESSION_SIGNED "q8Zt4LmW2xYb"
static pthread_t STHREAD;

static int SESSION_RAN = 0;
static int SESSION_FAILED = 0;

static bool is_session(const char* ename) {
  static ProjectNameSDK* probe = NULL;
  if (NULL == probe) probe = probe_client();
  Entity* e = sdk_entity(probe, ename, NULL);
  return NULL != e && NULL != e->vt->session;
}

static void find_sessions(void) {
  voxgig_value* entities = getp(shared_config(), "entity");
  size_t ne = 0;
  const char** enames = sorted_keys(entities, &ne);
  for (size_t i = 0; i < ne && NSESSION < 8; i++) {
    if (!is_session(enames[i])) continue;
    voxgig_value* points = getp(getpath2(getp(entities, enames[i]), "op", "create"), "points");
    if (!voxgig_is_list(points) || 0 == voxgig_as_list(points)->len) continue;
    SessionRef* r = &SESSIONS[NSESSION++];
    memset(r, 0, sizeof(*r));
    snprintf(r->entity, sizeof(r->entity), "%s", enames[i]);
    url_of(voxgig_as_list(points)->items[0], r->path, sizeof(r->path));
    ProjectNameSDK* probe = probe_client();
    snprintf(r->dialect, sizeof(r->dialect), "%s",
      sdk_entity(probe, enames[i], NULL)->vt->session->dialect);
  }
  free(enames);
}

static uint8_t* session_content(int seed, size_t n) {
  uint8_t* buf = (uint8_t*)malloc(n + 1);
  for (size_t i = 0; i < n; i++) buf[i] = (uint8_t)((i * 13 + (size_t)seed) & 255);
  return buf;
}

static const char* plugin_of(const SessionRef* ref) {
  return 0 == strcmp(ref->dialect, "tus") ? "session-tus" : "session-rufh";
}

static bool tus(const SessionRef* ref) {
  return 0 == strcmp(ref->dialect, "tus");
}

// ---- the listener, both dialects by path -------------------------------------------

static SessionKept* kept_of(const char* id) {
  for (int i = 0; i < NSKEPT; i++) {
    if (0 == strcmp(SKEPT[i].id, id)) return &SKEPT[i];
  }
  return NULL;
}

static void session_answer_with(int c, int status, const char* headers, const char* body) {
  char line[1024];
  size_t blen = NULL == body ? 0 : strlen(body);
  snprintf(line, sizeof(line), "HTTP/1.1 %d S\r\n%scontent-length: %zu\r\nconnection: close\r\n\r\n",
    status, headers, blen);
  write_all(c, line, strlen(line));
  if (0 < blen) write_all(c, body, blen);
}

static void serve_session(int c) {
  Bytes req = { NULL, 0 };
  while (NULL == req.data || NULL == strstr(req.data, "\r\n\r\n")) {
    if (fill(c, &req) <= 0) {
      free(req.data);
      return;
    }
  }
  size_t hlen = (size_t)(strstr(req.data, "\r\n\r\n") - req.data) + 4;
  char method[16] = "";
  char url[256] = "";
  sscanf(req.data, "%15s %255s", method, url);
  char* q = strchr(url, '?');
  if (NULL != q) *q = '\0';
  char hv[256];
  size_t want = NULL != header_in(req.data, "content-length", hv, sizeof(hv))
    ? (size_t)strtoul(hv, NULL, 10) : 0;
  bool patch = 0 == strcmp(method, "PATCH");

  pthread_mutex_lock(&SLOCK);
  char fault[16];
  snprintf(fault, sizeof(fault), "%s", SFAULT);
  bool drop = patch && 0 == strcmp(fault, "drop") && 1000 <= want;
  bool advance = patch && 0 == strcmp(fault, "advance");
  if (drop || advance) SFAULT[0] = '\0';
  pthread_mutex_unlock(&SLOCK);

  while (req.len < hlen + (drop ? 1000 : want)) {
    if (fill(c, &req) <= 0) break;
  }
  const char* id = strrchr(url, '/');
  id = NULL == id ? "" : id + 1;
  const char* dialect = "";
  for (size_t i = 0; i < NSESSION; i++) {
    if (0 == strncmp(url, SESSIONS[i].path, strlen(SESSIONS[i].path))) dialect = SESSIONS[i].dialect;
  }
  bool is_tus = 0 == strcmp(dialect, "tus");
  const char* own = is_tus ? "tus-resumable: 1.0.0\r\n" : "";
  const char* body = req.data + hlen;
  size_t blen = req.len - hlen < want ? req.len - hlen : want;

  pthread_mutex_lock(&SLOCK);
  char head[512];
  char json[256];
  SessionKept* k = kept_of(id);
  if (drop) {
    if (NULL != k) add(&k->bytes, body, 600);
    pthread_mutex_unlock(&SLOCK);
    shutdown(c, SHUT_RDWR);
    free(req.data);
    return;
  }
  if (0 == strcmp(method, "POST")) {
    const char* sz = strstr(body, "\"size\"");
    int64_t size = NULL == sz ? 0 : strtoll(sz + 7, NULL, 10);
    SessionKept* n = &SKEPT[NSKEPT];
    memset(n, 0, sizeof(*n));
    snprintf(n->id, sizeof(n->id), "s%d", NSKEPT);
    NSKEPT++;
    n->size = size;
    snprintf(n->dialect, sizeof(n->dialect), "%s", dialect);
    char made[16];
    snprintf(made, sizeof(made), "%s", n->id);
    bool away = 0 == strcmp(fault, "elsewhere");
    snprintf(n->location, sizeof(n->location), "%s%.140s/%s%s", away ? SOTHERBASE : "", url, made,
      away ? "?signature=" SESSION_SIGNED : "");
    snprintf(head, sizeof(head), "content-type: application/json\r\nlocation: %s\r\n%s",
      n->location, own);
    snprintf(json, sizeof(json), "{\"id\":\"%s\",\"size\":%lld,\"offset\":0}", n->id,
      (long long)size);
    pthread_mutex_unlock(&SLOCK);
    session_answer_with(c, 201, head, json);
  } else if (NULL == k || 0 == strcmp(fault, "expire") ||
             (0 == strcmp(fault, "lapse") && patch)) {
    pthread_mutex_unlock(&SLOCK);
    session_answer_with(c, 404, "content-type: application/json\r\n", "{\"error\":\"gone\"}");
  } else if (0 == strcmp(method, "GET")) {
    SREADS++;
    char extra[128] = "";
    if (0 == strcmp(k->dialect, "ietf")) {
      snprintf(extra, sizeof(extra), "upload-offset: %zu\r\n", k->bytes.len);
    }
    snprintf(head, sizeof(head), "content-type: application/json\r\n%s%s%s", own, extra,
      0 == strcmp(fault, "limit") ? "upload-limit: max-append-size=1024\r\n" : "");
    snprintf(json, sizeof(json), "{\"id\":\"%s\",\"size\":%lld,\"offset\":%zu}", k->id,
      (long long)k->size, k->bytes.len);
    pthread_mutex_unlock(&SLOCK);
    session_answer_with(c, 200, head, json);
  } else if (0 == strcmp(method, "DELETE")) {
    pthread_mutex_unlock(&SLOCK);
    session_answer_with(c, 204, own, NULL);
  } else {
    int at = SPATCHES < 256 ? SPATCHES : 255;
    SPATCHES++;
    SPATCH_LEN[at] = blen;
    if (NULL == header_in(req.data, "upload-complete", SPATCH_COMPLETE[at], 8)) {
      SPATCH_COMPLETE[at][0] = '\0';
    }
    if (NULL == header_in(req.data, "tus-resumable", SPATCH_TUS[at], 16)) SPATCH_TUS[at][0] = '\0';
    char type[96] = "";
    header_in(req.data, "content-type", type, sizeof(type));
    char offs[32] = "";
    header_in(req.data, "upload-offset", offs, sizeof(offs));
    char interop[16] = "";
    header_in(req.data, "upload-draft-interop-version", interop, sizeof(interop));
    bool ietf = 0 == strcmp(k->dialect, "ietf");
    int status = 204;
    head[0] = '\0';
    if (!ietf && (0 != strcmp(SPATCH_TUS[at], "1.0.0") ||
                  0 != strcmp(type, "application/offset+octet-stream"))) {
      status = 412;
      snprintf(head, sizeof(head), "%s", own);
    } else if (ietf && (0 != strcmp(interop, "11") ||
                        0 != strcmp(type, "application/partial-upload"))) {
      status = 400;
    } else {
      if (advance) add(&k->bytes, body, blen < 100 ? blen : 100);
      if ((size_t)strtoull(offs, NULL, 10) != k->bytes.len || '\0' == offs[0]) {
        status = 409;
        snprintf(head, sizeof(head), "%supload-offset: %zu\r\n%s", own, k->bytes.len,
          ietf ? "upload-complete: ?0\r\n" : "");
      } else {
        add(&k->bytes, body, blen);
        bool complete = (int64_t)k->bytes.len == k->size;
        if (ietf && complete != (0 == strcmp(SPATCH_COMPLETE[at], "?1"))) {
          status = 400;
        } else {
          snprintf(head, sizeof(head), "%supload-offset: %zu\r\n%s", own, k->bytes.len,
            ietf ? (complete ? "upload-complete: ?1\r\n" : "upload-complete: ?0\r\n") : "");
        }
      }
    }
    pthread_mutex_unlock(&SLOCK);
    session_answer_with(c, status, head, NULL);
  }
  free(req.data);
}

static void* session_listen(void* arg) {
  (void)arg;
  for (;;) {
    int c = accept(SLISTEN, NULL, NULL);
    if (c < 0) return NULL;
    serve_session(c);
    close(c);
  }
}

static void session_start(void) {
  SLISTEN = listen_loopback(&SPORT);
  SOTHER = listen_loopback(&SOTHER_PORT);
  snprintf(SBASE, sizeof(SBASE), "http://127.0.0.1:%d", SPORT);
  snprintf(SOTHERBASE, sizeof(SOTHERBASE), "http://localhost:%d", SOTHER_PORT);
  pthread_create(&STHREAD, NULL, session_listen, NULL);
}

static void session_stop(void) {
  shutdown(SLISTEN, SHUT_RDWR);
  close(SLISTEN);
  pthread_join(STHREAD, NULL);
  close(SOTHER);
  for (int i = 0; i < NSKEPT; i++) free(SKEPT[i].bytes.data);
}

static void session_reset(void) {
  pthread_mutex_lock(&SLOCK);
  SFAULT[0] = '\0';
  SPATCHES = 0;
  SREADS = 0;
  pthread_mutex_unlock(&SLOCK);
}

static void session_fault(const char* fault) {
  pthread_mutex_lock(&SLOCK);
  snprintf(SFAULT, sizeof(SFAULT), "%s", NULL == fault ? "" : fault);
  pthread_mutex_unlock(&SLOCK);
}

static int session_count(int* which) {
  pthread_mutex_lock(&SLOCK);
  int n = *which;
  pthread_mutex_unlock(&SLOCK);
  return n;
}

// What the listener holds for an entity's session: equal to want.
static bool stored_is(Entity* e, const uint8_t* want, size_t n) {
  const char* id = get_str(e->vt->data(e, NULL), "id");
  pthread_mutex_lock(&SLOCK);
  SessionKept* k = NULL == id ? NULL : kept_of(id);
  bool same = NULL != k && k->bytes.len == n && 0 == memcmp(k->bytes.data, want, n);
  pthread_mutex_unlock(&SLOCK);
  return same;
}

static ProjectNameSDK* sclient(const char* base, voxgig_value* binopts, voxgig_value* sdkopts) {
  voxgig_value* binary = cmap(1, "active", v_bool(true));
  if (voxgig_is_map(binopts)) {
    voxgig_map* m = voxgig_as_map(binopts);
    for (size_t i = 0; i < m->len; i++) setp(binary, m->entries[i].key, m->entries[i].value);
  }
  voxgig_value* all = cmap(3, "base", v_str(base), "auth", cmap(1, "active", v_bool(false)), "feature", cmap(1, "binary", binary));
  if (voxgig_is_map(sdkopts)) {
    voxgig_map* m = voxgig_as_map(sdkopts);
    for (size_t i = 0; i < m->len; i++) setp(all, m->entries[i].key, m->entries[i].value);
  }
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(all), &err);
  if (NULL == sdk) {
    fprintf(stderr, "binary: no client: %s\n", NULL == err ? "" : err->msg);
    abort();
  }
  return sdk;
}

static voxgig_value* chunked(int64_t chunk) {
  return cmap(1, "session", cmap(1, "chunk", v_int(chunk)));
}

static Entity* opened(ProjectNameSDK* sdk, const SessionRef* ref, int64_t size, PNError** err) {
  Entity* e = sdk_entity(sdk, ref->entity, NULL);
  *err = NULL;
  e->vt->create(e, cmap(1, "size", v_int(size)), NULL, err);
  return e;
}

#define OPENED(e, sdk, ref, size) do { PNError* oerr_ = NULL; (e) = opened((sdk), (ref), (size), \
  &oerr_); EXPECT(NULL == oerr_, NULL == oerr_ ? "" : oerr_->msg); } while (0)

static voxgig_value* LAST_SEEN = NULL;
static int SEEN_CALLS = 0;

static voxgig_value* seen_progress(void* ud, voxgig_value* p) {
  (void)ud;
  LAST_SEEN = voxgig_retain(p);
  SEEN_CALLS++;
  return voxgig_new_undef();
}

static bool sx_chunks(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient(SBASE, chunked(1000), NULL);
  Entity* e;
  OPENED(e, sdk, ref, SESSION_SIZE);
  uint8_t* content = session_content(1, SESSION_SIZE);
  PNError* err = NULL;
  LAST_SEEN = NULL;
  Entity* got = entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL,
    cmap(1, "progress", vfn(seen_progress, NULL)), &err);
  bool same = stored_is(e, content, SESSION_SIZE);
  free(content);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(got == e, "send() did not resolve to the entity");
  EXPECT(same, "the server does not hold the source");
  EXPECT(5 == session_count(&SPATCHES), "not five appends");
  if (tus(ref)) {
    EXPECT(0 == strcmp(SPATCH_TUS[4], "1.0.0"), "the last append has no Tus-Resumable");
  } else {
    EXPECT(0 == strcmp(SPATCH_COMPLETE[4], "?1"), "the last append is not complete");
    EXPECT(0 == strcmp(SPATCH_COMPLETE[0], "?0"), "the first append is complete");
  }
  int64_t count = -1;
  get_i64(LAST_SEEN, "count", &count);
  EXPECT(SESSION_SIZE == count, "the last progress is not the whole size");
  return true;
}

static bool sx_drop_path(const SessionRef* ref) {
  if (!has("fs")) return true;
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/up.bin", dir);
  uint8_t* content = session_content(2, SESSION_SIZE);
  write_file(file, content, SESSION_SIZE);
  ProjectNameSDK* sdk = sclient(SBASE, chunked(2000), NULL);
  Entity* e = NULL;
  PNError* err = NULL;
  e = opened(sdk, ref, SESSION_SIZE, &err);
  session_fault("drop");
  BinarySource src = binary_path(sdk, file, NULL, NULL, &err);
  if (NULL == err) entity_session_send(e, src, NULL, NULL, &err);
  binary_source_free(&src);
  bool same = stored_is(e, content, SESSION_SIZE);
  free(content);
  rmtree(dir);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(same, "the server does not hold the file");
  return true;
}

typedef struct {
  const uint8_t* data;
  size_t len;
  size_t at;
  size_t step;
  int pulls;
} SessionFeed;

static size_t feed_read(void* user, uint8_t* buf, size_t n) {
  SessionFeed* f = (SessionFeed*)user;
  f->pulls++;
  size_t take = f->len - f->at < f->step ? f->len - f->at : f->step;
  if (n < take) take = n;
  memcpy(buf, f->data + f->at, take);
  f->at += take;
  return take;
}

static bool sx_drop_stream(const SessionRef* ref) {
  if (!has("stream")) return true;
  ProjectNameSDK* sdk = sclient(SBASE, chunked(2000), NULL);
  PNError* err = NULL;
  Entity* e = opened(sdk, ref, SESSION_SIZE, &err);
  session_fault("drop");
  uint8_t* content = session_content(3, SESSION_SIZE);
  SessionFeed f = { content, SESSION_SIZE, 0, 500, 0 };
  BinarySource src = binary_stream(sdk, feed_read, &f, SESSION_SIZE, NULL, NULL, &err);
  if (NULL == err) entity_session_send(e, src, NULL, NULL, &err);
  binary_source_free(&src);
  free(content);
  EXPECT_CODE(err, "binary_source_spent");
  EXPECT(1 == session_count(&SREADS), "the offset was read again");
  return true;
}

static bool sx_advance(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient(SBASE, chunked(1000), NULL);
  Entity* e;
  OPENED(e, sdk, ref, SESSION_SIZE);
  session_fault("advance");
  uint8_t* content = session_content(4, SESSION_SIZE);
  PNError* err = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
  bool same = stored_is(e, content, SESSION_SIZE);
  free(content);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(same, "the server does not hold the source");
  EXPECT(2 == session_count(&SREADS), "not one offset read after the 409");
  return true;
}

static bool sx_expired(const SessionRef* ref) {
  const char* faults[] = { "expire", "lapse" };
  for (int i = 0; i < 2; i++) {
    ProjectNameSDK* sdk = sclient(SBASE, NULL, NULL);
    Entity* e;
    session_fault(NULL);
    OPENED(e, sdk, ref, SESSION_SIZE);
    session_fault(faults[i]);
    uint8_t* content = session_content(5, SESSION_SIZE);
    PNError* err = NULL;
    entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
    free(content);
    EXPECT_CODE(err, "binary_session_expired");
    EXPECT(404 == err->status, faults[i]);
  }
  return true;
}

static bool sx_token(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient(SBASE, cmap(1, "session", cmap(2, "chunk", v_int(2000), "attempts",
    v_int(1))), NULL);
  Entity* e;
  OPENED(e, sdk, ref, SESSION_SIZE);
  session_fault("drop");
  uint8_t* content = session_content(6, SESSION_SIZE);
  PNError* err = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
  bool failed = NULL != err;
  BinarySessionToken* t = entity_session_token(e, &err);
  char* json = NULL == t ? NULL : binary_session_token_json(t);
  BinarySessionToken* back = NULL == json ? NULL : binary_session_token_parse(json, strlen(json));
  bool shaped = NULL != json && NULL != strstr(json, "\"binary$\":\"session\"") &&
    NULL != back && 0 == strcmp(back->entity, ref->entity);
  Entity* other = sdk_entity(sclient(SBASE, chunked(2000), NULL), ref->entity, NULL);
  PNError* rerr = NULL;
  Entity* again = entity_session_resume(other, back, &rerr);
  PNError* serr = NULL;
  if (NULL != again) {
    entity_session_send(again, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &serr);
  }
  bool same = NULL != again && stored_is(again, content, SESSION_SIZE);
  free(content);
  free(json);
  binary_session_token_free(t);
  binary_session_token_free(back);
  EXPECT(failed, "the dropped send did not fail");
  EXPECT(shaped, "the token is not a session token through JSON");
  EXPECT(NULL == rerr, NULL == rerr ? "" : rerr->msg);
  EXPECT(NULL == serr, NULL == serr ? "" : serr->msg);
  EXPECT(same, "the resumed session does not hold the source");
  return true;
}

// A client without a base on a config of its own, whose every operation of this
// entity declares the listener: the generated config is one for every client.
static Entity* unbased(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient("", cmap(1, "session", cmap(2, "chunk", v_int(2000), "attempts",
    v_int(1))), NULL);
  voxgig_value* config = map_copied(sdk->rootctx->config);
  voxgig_value* entities = map_copied(getp(config, "entity"));
  voxgig_value* entity = voxgig_clone(getp(entities, ref->entity));
  voxgig_map* ops = voxgig_as_map(getp(entity, "op"));
  for (size_t i = 0; i < ops->len; i++) {
    voxgig_value* points = getp(ops->entries[i].value, "points");
    for (size_t p = 0; voxgig_is_list(points) && p < voxgig_list_len(voxgig_as_list(points)); p++) {
      setp(voxgig_getelem(points, v_int((int64_t)p), v_undef()), "servers",
        clist(1, cmap(1, "url", v_str(SBASE))));
    }
  }
  setp(entities, ref->entity, entity);
  setp(config, "entity", entities);
  sdk->rootctx->config = config;
  return sdk_entity(sdk, ref->entity, NULL);
}

static bool sx_declared(const SessionRef* ref) {
  Entity* e = unbased(ref);
  PNError* err = NULL;
  e->vt->create(e, cmap(1, "size", v_int(SESSION_SIZE)), NULL, &err);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  session_fault("drop");
  uint8_t* content = session_content(27, SESSION_SIZE);
  PNError* dropped = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &dropped);
  BinarySessionToken* t = entity_session_token(e, &err);
  bool there = NULL != t && NULL != t->url && 0 == strncmp(t->url, SBASE, strlen(SBASE));
  Entity* again = entity_session_resume(unbased(ref), t, &err);
  PNError* serr = NULL;
  if (NULL != again) {
    entity_session_send(again, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &serr);
  }
  bool same = NULL != again && stored_is(again, content, SESSION_SIZE);
  free(content);
  PNError* moved = NULL;
  if (there) {
    char url[128];
    snprintf(url, sizeof(url), "%s/x", SOTHERBASE);
    free(t->url);
    t->url = strdup(url);
    entity_session_resume(unbased(ref), t, &moved);
  }
  binary_session_token_free(t);
  EXPECT(NULL != dropped, "the dropped send did not fail");
  EXPECT(there, "the token's url is not on the declared server");
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(NULL == serr, NULL == serr ? "" : serr->msg);
  EXPECT(same, "the resumed session does not hold the source");
  EXPECT_CODE(moved, "binary_resume_invalid");
  return true;
}

static BinarySessionToken* token_of(const SessionRef* ref, const char* match, int64_t offset,
                                    int64_t size) {
  BinarySessionToken* t = (BinarySessionToken*)calloc(1, sizeof(BinarySessionToken));
  t->entity = strdup(ref->entity);
  t->dialect = strdup(ref->dialect);
  t->match = NULL == match ? NULL : strdup(match);
  t->offset = offset;
  t->size = size;
  return t;
}

static bool sx_refused(const SessionRef* ref) {
  Entity* e = sdk_entity(sclient(SBASE, NULL, NULL), ref->entity, NULL);
  BinarySessionToken* tokens[4];
  tokens[0] = NULL;
  tokens[1] = token_of(ref, "{}", 0, -1);
  free(tokens[1]->entity);
  tokens[1]->entity = strdup("other");
  tokens[2] = token_of(ref, "{\"id\":{}}", 0, -1);
  tokens[3] = token_of(ref, "{}", -1, -1);
  bool all = true;
  for (int i = 0; i < 4; i++) {
    PNError* err = NULL;
    Entity* got = entity_session_resume(e, tokens[i], &err);
    if (NULL != got || !code_is(err, "binary_resume_invalid")) {
      snprintf(WHYBUF, sizeof(WHYBUF), "token %d was taken", i);
      all = false;
    }
    binary_session_token_free(tokens[i]);
  }
  const char* texts[] = { "null", "{\"binary$\":\"session\",\"offset\":1.5}",
    "{\"binary$\":\"resume\",\"entity\":\"x\",\"dialect\":\"tus\",\"match\":{},\"offset\":0}",
    "{\"binary$\":\"session\",\"entity\":\"x\",\"dialect\":\"tus\",\"match\":{},"
    "\"offset\":99999999999999999999}", "{\"binary$\":\"session\",\"entity\":\"x\\u", NULL };
  for (int i = 0; NULL != texts[i]; i++) {
    BinarySessionToken* t = binary_session_token_parse(texts[i], strlen(texts[i]));
    if (NULL != t) {
      snprintf(WHYBUF, sizeof(WHYBUF), "the text %d parsed", i);
      all = false;
    }
    binary_session_token_free(t);
  }
  WHY = WHYBUF;
  return all;
}

// A client of a session masks its URL in every form that says where it is.
static bool masks_session(ProjectNameSDK* sdk, const char* url) {
  const char* forms[] = { url, url + strlen("http://"), "signature=" SESSION_SIGNED, SESSION_SIGNED };
  for (size_t i = 0; i < sizeof(forms) / sizeof(forms[0]); i++) {
    if (v_str_eq(clean_util(sdk->rootctx, v_str(forms[i])), "[redacted]")) continue;
    snprintf(WHYBUF, sizeof(WHYBUF), "a client shows %s", forms[i]);
    return false;
  }
  return true;
}

static bool sx_elsewhere(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient(SBASE, NULL, NULL);
  session_fault("elsewhere");
  Entity* e;
  OPENED(e, sdk, ref, SESSION_SIZE);
  session_fault(NULL);
  const char* id = get_str(e->vt->data(e, NULL), "id");
  char told[256] = "";
  pthread_mutex_lock(&SLOCK);
  SessionKept* k = NULL == id ? NULL : kept_of(id);
  if (NULL != k) snprintf(told, sizeof(told), "%s", k->location);
  pthread_mutex_unlock(&SLOCK);
  char* shown = voxgig_jsonify(clean_util(sdk->rootctx, cmap(1, "told", v_str(told))), NULL);
  bool masked = '\0' != told[0] && NULL == strstr(shown, told);
  free(shown);
  uint8_t* content = session_content(7, SESSION_SIZE);
  PNError* err = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
  free(content);
  EXPECT(masked, "the create's Location was not a secret before token()");
  EXPECT(masks_session(sdk, told), WHYBUF);
  EXPECT_CODE(err, "binary_redirect_refused");
  BinarySessionToken* t = entity_session_token(e, &err);
  bool other = NULL != t && NULL != t->url && 0 == strncmp(t->url, SOTHERBASE, strlen(SOTHERBASE));
  shown = NULL == t ? NULL : voxgig_jsonify(clean_util(sdk->rootctx,
    cmap(1, "url", v_str(NULL == t->url ? "" : t->url))), NULL);
  bool url_masked = NULL != shown && NULL != t->url && NULL == strstr(shown, t->url);
  free(shown);
  bool whole = other && 0 == strcmp(told, t->url);
  ProjectNameSDK* later = sclient(SBASE, cmap(1, "hosts", clist(1, v_str("localhost"))), NULL);
  PNError* rerr = NULL;
  entity_session_resume(sdk_entity(later, ref->entity, NULL), t, &rerr);
  binary_session_token_free(t);
  EXPECT(other, "the token's url is not the other origin's");
  EXPECT(url_masked, "the token's url is not a secret");
  EXPECT(whole, "the token's url is not the one the create named");
  EXPECT(NULL == rerr, rerr->msg);
  EXPECT(masks_session(later, told), WHYBUF);
  return true;
}

static bool sx_denied(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient(SBASE, cmap(1, "write", v_bool(false)), NULL);
  Entity* e;
  OPENED(e, sdk, ref, SESSION_SIZE);
  session_reset();
  uint8_t* content = session_content(8, SESSION_SIZE);
  PNError* err = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
  free(content);
  EXPECT_CODE(err, "binary_denied");
  EXPECT(0 == session_count(&SPATCHES), "an append was sent");
  return true;
}

static bool sx_limit(const SessionRef* ref) {
  if (tus(ref)) return true;
  ProjectNameSDK* sdk = sclient(SBASE, chunked(4000), NULL);
  Entity* e;
  OPENED(e, sdk, ref, SESSION_SIZE);
  session_fault("limit");
  uint8_t* content = session_content(9, SESSION_SIZE);
  PNError* err = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
  bool same = stored_is(e, content, SESSION_SIZE);
  free(content);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  bool bounded = true;
  for (int i = 0; i < session_count(&SPATCHES) && i < 256; i++) bounded = bounded && SPATCH_LEN[i] <= 1024;
  EXPECT(bounded, "an append was larger than max-append-size");
  EXPECT(same, "the server does not hold the source");
  return true;
}

static bool sx_no_plugin(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient(SBASE, NULL, NULL);
  Entity* e;
  OPENED(e, sdk, ref, SESSION_SIZE);
  uint8_t* content = session_content(10, SESSION_SIZE);
  PNError* err = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
  free(content);
  EXPECT_CODE(err, "binary_feature_inactive");
  char want[64];
  snprintf(want, sizeof(want), "%s plugin", plugin_of(ref));
  EXPECT(NULL != strstr(err->msg, want), err->msg);
  return true;
}

// ---- a session server scripted on system.fetch ----------------------------------------
//
// What a session server, a token or the caller's own code may not do to a
// send(): each case scripts the server, so none depends on the listener or
// on a clock.

typedef struct {
  int status;
  voxgig_value* headers;
  const char* body;
} Said;

typedef struct Scripted Scripted;
struct Scripted {
  const SessionRef* ref;
  int64_t size;
  Bytes bytes;
  int patches;
  int reads;
  bool complete;
  char puts[64][4];
  int nputs;
  bool (*read)(Scripted* s, Said* out);
  bool (*append)(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last, Said* out);
  int64_t param;
  const char* location;
  char asked[256];
};

static void drain_into(voxgig_value* def, Bytes* out) {
  voxgig_value* body = getp(def, "body");
  add(out, "", 0);
  if (voxgig_is_string(body)) {
    add(out, voxgig_as_string(body), voxgig_string_len(body));
    return;
  }
  for (int i = 0; voxgig_is_func(body) && i < 100000; i++) {
    voxgig_value* chunk = call_vfn(body, voxgig_new_undef());
    if (!voxgig_is_string(chunk) || 0 == voxgig_string_len(chunk)) break;
    add(out, voxgig_as_string(chunk), voxgig_string_len(chunk));
  }
}

static voxgig_value* ietf_done(const Scripted* s, bool done, voxgig_value* headers) {
  if (!tus(s->ref)) setp(headers, "upload-complete", v_str(done ? "?1" : "?0"));
  return headers;
}

static voxgig_value* offset_header(int64_t offset) {
  char text[32];
  snprintf(text, sizeof(text), "%lld", (long long)offset);
  return cmap(1, "upload-offset", v_str(text));
}

static voxgig_value* say(const Scripted* s, const Said* said) {
  voxgig_value* headers = cmap(1, "content-type", v_str("application/json"));
  if (tus(s->ref)) setp(headers, "tus-resumable", v_str("1.0.0"));
  if (voxgig_is_map(said->headers)) {
    voxgig_map* m = voxgig_as_map(said->headers);
    for (size_t i = 0; i < m->len; i++) setp(headers, m->entries[i].key, m->entries[i].value);
  }
  char text[16];
  snprintf(text, sizeof(text), "%d", said->status);
  voxgig_value* out = cmap(3, "status", v_num(said->status), "statusText", v_str(text),
    "headers", headers);
  if (NULL != said->body) {
    setp(out, "body", v_str(said->body));
    setp(out, "json", json_thunk(json_parse(said->body)));
  }
  return out;
}

static char SAID_BODY[256];

static const char* record_body(const Scripted* s) {
  snprintf(SAID_BODY, sizeof(SAID_BODY), "{\"id\":\"s1\",\"size\":%lld,\"offset\":%zu}",
    (long long)s->size, s->bytes.len);
  return SAID_BODY;
}

static voxgig_value* scripted_fetch(void* ud, voxgig_value* args) {
  Scripted* s = (Scripted*)ud;
  const char* url = voxgig_as_string(voxgig_as_list(args)->items[0]);
  voxgig_value* def = voxgig_as_list(args)->items[1];
  const char* method = get_str(def, "method");
  Bytes body = { NULL, 0 };
  drain_into(def, &body);
  Said said = { 200, NULL, NULL };
  voxgig_value* out = NULL;
  if (NULL != method && 0 == ascii_casecmp(method, "POST")) {
    const char* sz = strstr(body.data, "\"size\"");
    s->size = NULL == sz ? 0 : strtoll(sz + 7, NULL, 10);
    s->complete = tus(s->ref) && 0 == s->size;
    const char* path = strstr(url, "://");
    path = NULL == path ? url : strchr(path + 3, '/');
    char location[256];
    snprintf(location, sizeof(location), "%s/s1", NULL == path ? "" : path);
    snprintf(s->asked, sizeof(s->asked), "%s", url);
    char json[128];
    snprintf(json, sizeof(json), "{\"id\":\"s1\",\"size\":%lld,\"offset\":0}", (long long)s->size);
    said = (Said){ 201, cmap(1, "location", v_str(NULL == s->location ? location : s->location)),
      json };
    out = say(s, &said);
  } else if (NULL == method || 0 == ascii_casecmp(method, "GET")) {
    s->reads++;
    if (NULL == s->read || !s->read(s, &said)) {
      said = (Said){ 200, ietf_done(s, s->complete, offset_header((int64_t)s->bytes.len)),
        record_body(s) };
    }
    out = say(s, &said);
  } else {
    s->patches++;
    if (s->nputs < 64) snprintf(s->puts[s->nputs++], 4, "%s", def_header(def, "upload-complete"));
    int64_t offset = strtoll(def_header(def, "upload-offset"), NULL, 10);
    bool last = 0 == strcmp(def_header(def, "upload-complete"), "?1");
    if (NULL != s->append && s->append(s, offset, (const uint8_t*)body.data, body.len, last, &said)) {
      out = say(s, &said);
    } else if (offset != (int64_t)s->bytes.len) {
      said = (Said){ 409, offset_header((int64_t)s->bytes.len), NULL };
      out = say(s, &said);
    } else {
      add(&s->bytes, body.data, body.len);
      s->complete = (int64_t)s->bytes.len == s->size && (tus(s->ref) || last);
      said = (Said){ 204, ietf_done(s, s->complete, offset_header((int64_t)s->bytes.len)), NULL };
      out = say(s, &said);
    }
  }
  free(body.data);
  return out;
}

static void scripted_init(Scripted* s, const SessionRef* ref) {
  memset(s, 0, sizeof(*s));
  s->ref = ref;
}

static void scripted_free(Scripted* s) {
  free(s->bytes.data);
  s->bytes.data = NULL;
  s->bytes.len = 0;
}

static ProjectNameSDK* scripted_sdk(Scripted* s, voxgig_value* binopts) {
  return sclient("http://api.test", binopts, cmap(1, "system",
    cmap(1, "fetch", vfn(scripted_fetch, s))));
}

static Entity* scripted_open(Scripted* s, voxgig_value* binopts, int64_t size, ProjectNameSDK** sdk,
                             PNError** err) {
  ProjectNameSDK* c = scripted_sdk(s, binopts);
  if (NULL != sdk) *sdk = c;
  return opened(c, s->ref, size, err);
}

#define SOPEN(e, s, opts, size) do { PNError* oerr_ = NULL; \
  (e) = scripted_open((s), (opts), (size), NULL, &oerr_); \
  EXPECT(NULL == oerr_, NULL == oerr_ ? "" : oerr_->msg); } while (0)

static bool conflicted(PNError* err, const char* why) {
  if (!code_is(err, "binary_session_conflict")) {
    WHY = WHYBUF;
    return false;
  }
  if (409 != err->status) {
    snprintf(WHYBUF, sizeof(WHYBUF), "%s: status %d", why, err->status);
    WHY = WHYBUF;
    return false;
  }
  return true;
}

static PNError* send_content(Entity* e, int seed, voxgig_value* opts) {
  uint8_t* content = session_content(seed, SESSION_SIZE);
  PNError* err = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), opts, NULL, &err);
  free(content);
  return err;
}

static bool holds(const Scripted* s, int seed) {
  uint8_t* content = session_content(seed, SESSION_SIZE);
  bool same = SESSION_SIZE == s->bytes.len && 0 == memcmp(s->bytes.data, content, SESSION_SIZE);
  free(content);
  return same;
}

// The arguments outside their path that both endpoints send() calls declare.
static Args session_args(const SessionRef* ref) {
  voxgig_value* ops = getpath2(getp(shared_config(), "entity"), ref->entity, "op");
  voxgig_list* reads = listed(getpath2(ops, "load", "points"));
  const char* const writes[] = { "update", "patch", "create" };
  voxgig_value* append = NULL;
  for (size_t w = 0; w < 3; w++) {
    voxgig_list* points = listed(getpath2(ops, writes[w], "points"));
    for (size_t i = 0; NULL == append && NULL != points && i < points->len; i++) {
      if (is_binary(getp(points->items[i], "body"))) append = points->items[i];
    }
  }
  Args out = { .n = 0 };
  if (NULL == append || NULL == reads || 0 == reads->len) return out;
  Args read = slot_args(reads->items[0]);
  Args sent = slot_args(append);
  for (size_t i = 0; i < read.n; i++) {
    for (size_t j = 0; j < sent.n; j++) {
      if (0 == strcmp(read.at[i].kind, sent.at[j].kind) &&
          0 == strcmp(read.at[i].name, sent.at[j].name) &&
          0 == strcmp(read.at[i].wire, sent.at[j].wire)) {
        out.at[out.n++] = read.at[i];
      }
    }
  }
  return out;
}

static int NOTED = 0;
static int UNLIKE = 0;

static voxgig_value* noting_fetch(void* ud, voxgig_value* args) {
  voxgig_value* def = voxgig_as_list(args)->items[1];
  const char* method = get_str(def, "method");
  if (NULL == method || 0 != ascii_casecmp(method, "POST")) {
    char* got = carried(voxgig_as_string(voxgig_as_list(args)->items[0]), def);
    if (0 == UNLIKE && !carries(got, ARGUED.args)) UNLIKE++;
    NOTED++;
    free(got);
  }
  return scripted_fetch(ud, args);
}

static bool held_arguments(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  ARGUED.args = session_args(ref);
  NOTED = 0;
  UNLIKE = 0;
  ProjectNameSDK* sdk = sclient("http://api.test", chunked(2000), cmap(1, "system",
    cmap(1, "fetch", vfn(noting_fetch, &s))));
  PNError* err = NULL;
  Entity* e = opened(sdk, ref, SESSION_SIZE, &err);
  if (NULL == err) {
    e->vt->matchv(e, naming(e->vt->matchv(e, NULL), ARGUED.args));
    err = send_content(e, 16, NULL);
  }
  bool same = holds(&s, 16);
  bool both = 0 < s.patches && 0 < s.reads;
  int requests = s.patches + s.reads;
  scripted_free(&s);
  EXPECT(NULL == err, err->msg);
  EXPECT(same, "the server does not hold the source");
  EXPECT(both, "send() did not both read the offset and append");
  EXPECT(0 == UNLIKE, WHYBUF);
  EXPECT(requests == NOTED, "a request was not noted");
  return true;
}

static bool past_append(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                        Said* out) {
  (void)offset; (void)last;
  add(&s->bytes, body, len);
  *out = (Said){ 204, cmap(1, "upload-offset", v_str("5000")), NULL };
  return true;
}

static bool h32_past(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.append = past_append;
  Entity* e;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  PNError* err = send_content(e, 11, NULL);
  bool ok = conflicted(err, "offset past the bytes sent");
  int patches = s.patches;
  size_t held = s.bytes.len;
  scripted_free(&s);
  if (!ok) return false;
  EXPECT(1 == patches, "more than one append");
  EXPECT(1000 == held, "the server holds other than the first append");
  return true;
}

static bool read_past(Scripted* s, Said* out) {
  *out = (Said){ 200, cmap(1, "upload-offset", v_str("999999")), record_body(s) };
  return true;
}

static bool h32_read_past(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.read = read_past;
  Entity* e;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  bool ok = conflicted(send_content(e, 12, NULL), "read past the size");
  int patches = s.patches;
  scripted_free(&s);
  if (!ok) return false;
  EXPECT(0 == patches, "an append was sent");
  return true;
}

#define HUGE_OFFSET "99999999999999999999"

static bool read_huge(Scripted* s, Said* out) {
  *out = (Said){ 200, cmap(1, "upload-offset", v_str(HUGE_OFFSET)), record_body(s) };
  return true;
}

static bool append_huge(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                        Said* out) {
  (void)s; (void)offset; (void)body; (void)len; (void)last;
  *out = (Said){ 204, cmap(1, "upload-offset", v_str(HUGE_OFFSET)), NULL };
  return true;
}

static bool h32_unfit(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.read = read_huge;
  Entity* e;
  SOPEN(e, &s, NULL, SESSION_SIZE);
  bool read = conflicted(send_content(e, 13, NULL), "read");
  int read_patches = s.patches;
  scripted_free(&s);
  if (!read) return false;
  EXPECT(0 == read_patches, "an append followed the unfit read");
  scripted_init(&s, ref);
  s.append = append_huge;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  PNError* err = send_content(e, 13, NULL);
  bool answered = conflicted(err, "answered");
  int patches = s.patches;
  scripted_free(&s);
  if (!answered) return false;
  EXPECT(NULL != strstr(err->msg, "safe integer"), err->msg);
  EXPECT(1 == patches, "not one append");
  return true;
}

static bool append_409(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                       Said* out) {
  (void)s; (void)offset; (void)body; (void)len; (void)last;
  *out = (Said){ 409, cmap(1, "upload-offset", v_str("5000")), NULL };
  return true;
}

static bool h32_409(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.append = append_409;
  Entity* e;
  SOPEN(e, &s, cmap(1, "session", cmap(2, "chunk", v_int(1000), "attempts", v_int(3))),
    SESSION_SIZE);
  PNError* err = send_content(e, 14, NULL);
  size_t held = s.bytes.len;
  int patches = s.patches, reads = s.reads;
  scripted_free(&s);
  EXPECT(NULL != err, "the send did not fail");
  EXPECT(0 == held, "bytes were stored");
  EXPECT(3 == patches, "not three appends");
  EXPECT(3 == reads, "not three offset reads");
  return true;
}

static bool append_silent(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                          Said* out) {
  (void)offset; (void)last;
  add(&s->bytes, body, len);
  *out = (Said){ 204, NULL, NULL };
  return true;
}

static bool h32_silent(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.append = append_silent;
  Entity* e;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  PNError* err = send_content(e, 15, NULL);
  bool ok = conflicted(err, "no offset");
  int patches = s.patches;
  scripted_free(&s);
  if (!ok) return false;
  EXPECT(NULL != strstr(err->msg, "without the offset"), err->msg);
  EXPECT(1 == patches, "not one append");
  return true;
}

static bool append_short(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                         Said* out) {
  if (offset != (int64_t)s->bytes.len) return false;
  add(&s->bytes, body, len <= 100 ? len : len - 100);
  s->complete = (int64_t)s->bytes.len == s->size && (tus(s->ref) || last);
  *out = (Said){ 204, ietf_done(s, s->complete, offset_header((int64_t)s->bytes.len)), NULL };
  return true;
}

static bool h32_short(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.append = append_short;
  Entity* e;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  PNError* err = send_content(e, 16, NULL);
  bool same = holds(&s, 16);
  scripted_free(&s);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(same, "the server does not hold the source");
  return true;
}

static bool append_none(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                        Said* out) {
  (void)offset; (void)body; (void)len; (void)last;
  if (20 < s->patches) *out = (Said){ 410, NULL, "{}" };
  else *out = (Said){ 204, ietf_done(s, false, offset_header((int64_t)s->bytes.len)), NULL };
  return true;
}

static bool h32_none(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.append = append_none;
  Entity* e;
  SOPEN(e, &s, cmap(1, "session", cmap(2, "chunk", v_int(1000), "attempts", v_int(3))),
    SESSION_SIZE);
  bool ok = conflicted(send_content(e, 17, NULL), "no advance");
  int patches = s.patches;
  scripted_free(&s);
  if (!ok) return false;
  EXPECT(3 == patches, "not three appends");
  return true;
}

static bool empty_sent(const SessionRef* ref, bool streamed) {
  Scripted s;
  scripted_init(&s, ref);
  ProjectNameSDK* sdk = NULL;
  PNError* err = NULL;
  Entity* e = scripted_open(&s, NULL, 0, &sdk, &err);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  Feed none = { "", 0, 0 };
  BinarySource src = streamed ? binary_stream(sdk, feed, &none, 0, NULL, NULL, &err)
    : binary_bytes("", 0, NULL, NULL);
  Entity* got = NULL == err ? entity_session_send(e, src, NULL, NULL, &err) : NULL;
  binary_source_free(&src);
  bool puts = tus(ref) ? 0 == s.nputs : (1 == s.nputs && 0 == strcmp(s.puts[0], "?1"));
  bool complete = s.complete;
  scripted_free(&s);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(got == e, "send() did not resolve to the entity");
  EXPECT(puts, "the empty source was not sent the dialect's way");
  EXPECT(complete, "the server does not hold the upload complete");
  return true;
}

static bool h32_empty(const SessionRef* ref) {
  return empty_sent(ref, false) && (!has("stream") || empty_sent(ref, true));
}

static bool append_unconfirmed(Scripted* s, int64_t offset, const uint8_t* body, size_t len,
                               bool last, Said* out) {
  if (offset != (int64_t)s->bytes.len) return false;
  add(&s->bytes, body, len);
  voxgig_value* h = offset_header((int64_t)s->bytes.len);
  if (last) setp(h, "upload-complete", v_str("?0"));
  *out = (Said){ 204, h, NULL };
  return true;
}

static bool append_confirmed(Scripted* s, int64_t offset, const uint8_t* body, size_t len,
                             bool last, Said* out) {
  if (offset != (int64_t)s->bytes.len) return false;
  add(&s->bytes, body, len);
  s->complete = last;
  *out = last ? (Said){ 200, cmap(1, "upload-complete", v_str("?1")), "{\"id\":\"s1\"}" } :
    (Said){ 204, offset_header((int64_t)s->bytes.len), NULL };
  return true;
}

static bool stream_zero_send(const SessionRef* ref) {
  if (!has("stream")) return true;
  Scripted s;
  scripted_init(&s, ref);
  ProjectNameSDK* sdk = NULL;
  PNError* err = NULL;
  Entity* e = scripted_open(&s, NULL, 0, &sdk, &err);
  memset(&SURPLUS, 0, sizeof(SURPLUS));
  BinarySource src = binary_stream(sdk, surplus_read, &SURPLUS, 0, NULL, NULL, &err);
  if (NULL == err) entity_session_send(e, src, NULL, NULL, &err);
  binary_source_free(&src);
  int patches = s.patches;
  scripted_free(&s);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(0 == patches, "an append went");
  return true;
}

static bool h32_ietf_complete(const SessionRef* ref) {
  if (tus(ref)) return true;
  Scripted s;
  scripted_init(&s, ref);
  s.append = append_unconfirmed;
  Entity* e;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  bool ok = conflicted(send_content(e, 18, NULL), "unconfirmed");
  int reads = s.reads;
  scripted_free(&s);
  if (!ok) return false;
  EXPECT(2 == reads, "not one offset read after the last append");
  scripted_init(&s, ref);
  s.append = append_confirmed;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  PNError* err = NULL;
  uint8_t* content = session_content(18, SESSION_SIZE);
  Entity* got = entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL,
    &err);
  free(content);
  bool same = holds(&s, 18);
  scripted_free(&s);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(got == e && same, "the confirmed upload did not complete");
  return true;
}

static bool append_alone(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                         Said* out) {
  if (offset != (int64_t)s->bytes.len) return false;
  add(&s->bytes, body, len);
  s->complete = last;
  *out = (Said){ 204, ietf_done(s, last, v_map()), NULL };
  return true;
}

static bool h32_ietf_alone(const SessionRef* ref) {
  if (tus(ref)) return true;
  Scripted s;
  scripted_init(&s, ref);
  s.append = append_alone;
  Entity* e;
  SOPEN(e, &s, chunked(1000), SESSION_SIZE);
  PNError* err = send_content(e, 18, NULL);
  bool same = holds(&s, 18);
  int patches = s.patches, reads = s.reads;
  scripted_free(&s);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(same, "the server does not hold the source");
  EXPECT(5 == patches && 1 == reads, "not five appends and one offset read");
  return true;
}

// The target refuses the file: early on the first append, or with the last.
static bool append_refused(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                           Said* out) {
  (void)offset; (void)last;
  if (s->patches != (403 == s->param ? 1 : 5)) return false;
  add(&s->bytes, body, len);
  s->complete = true;
  *out = (Said){ (int)s->param, ietf_done(s, true, v_map()), "{\"message\":\"refused\"}" };
  return true;
}

static bool h32_ietf_refused(const SessionRef* ref) {
  if (tus(ref)) return true;
  for (int i = 0; i < 2; i++) {
    int status = 0 == i ? 403 : 422;
    Scripted s;
    scripted_init(&s, ref);
    s.append = append_refused;
    s.param = status;
    ProjectNameSDK* sdk = NULL;
    PNError* oerr = NULL;
    Entity* e = scripted_open(&s, chunked(1000), SESSION_SIZE, &sdk, &oerr);
    EXPECT(NULL == oerr, NULL == oerr ? "" : oerr->msg);
    PNError* err = send_content(e, 18, NULL);
    PNError* again = send_content(e, 18, NULL);
    int patches = s.patches, reads = s.reads;
    scripted_free(&s);
    PNError* terr = NULL;
    BinarySessionToken* t = entity_session_token(e, &terr);
    char* json = NULL == t ? NULL : binary_session_token_json(t);
    BinarySessionToken* back = NULL == json ? NULL : binary_session_token_parse(json, strlen(json));
    char want[32];
    snprintf(want, sizeof(want), "\"refused\":%d", status);
    bool told = NULL != back && NULL != strstr(json, want);
    PNError* rerr = NULL;
    entity_session_resume(sdk_entity(sdk, ref->entity, NULL), back, &rerr);
    free(json);
    binary_session_token_free(t);
    binary_session_token_free(back);
    EXPECT(NULL != err && status == err->status, "the refusal's status did not reach the caller");
    if (!conflicted(again, "sent again")) return false;
    snprintf(want, sizeof(want), "ended with HTTP %d", status);
    EXPECT(NULL != strstr(again->msg, want), again->msg);
    EXPECT((0 == i ? 1 : 5) == patches && 1 == reads, "a request followed the refusal");
    EXPECT(told, "the token's JSON does not hold the refusal");
    EXPECT_CODE(rerr, "binary_resume_invalid");
  }
  return true;
}

static bool append_early(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                         Said* out) {
  (void)offset; (void)body; (void)len; (void)last;
  *out = (Said){ 204, ietf_done(s, true, 0 == s->param ? v_map() : offset_header(s->param)), NULL };
  return true;
}

static bool read_early(Scripted* s, Said* out) {
  *out = (Said){ 200, ietf_done(s, true, offset_header(1000)),
    "{\"id\":\"s1\",\"size\":5000,\"offset\":1000}" };
  return true;
}

static bool h32_ietf_early(const SessionRef* ref) {
  if (tus(ref)) return true;
  for (int i = 0; i < 3; i++) {
    Scripted s;
    scripted_init(&s, ref);
    if (2 == i) s.read = read_early;
    else s.append = append_early;
    s.param = 0 == i ? 1000 : 0;
    Entity* e;
    SOPEN(e, &s, chunked(1000), SESSION_SIZE);
    PNError* err = send_content(e, 18, NULL);
    int patches = s.patches, reads = s.reads;
    scripted_free(&s);
    if (!conflicted(err, "complete early")) return false;
    EXPECT(NULL != strstr(err->msg, "before its last byte"), err->msg);
    EXPECT((2 == i ? 0 : 1) == patches && 1 == reads, "a request followed the early completion");
  }
  return true;
}

static voxgig_value* with_parameters(const Scripted* s) {
  char offset[48], length[48];
  snprintf(offset, sizeof(offset), "%zu;a=1", s->bytes.len);
  snprintf(length, sizeof(length), "%lld;a", (long long)s->size);
  return cmap(4, "upload-offset", v_str(offset), "upload-length", v_str(length),
    "upload-complete", v_str(s->complete ? "?1;a=\"b;c\"" : "?0;a=\"b;c\""),
    "upload-limit", v_str("max-size=9000;a, max-append-size=2000;a=\"b\""));
}

static bool read_parameters(Scripted* s, Said* out) {
  *out = (Said){ 200, with_parameters(s), "{\"id\":\"s1\"}" };
  return true;
}

static bool append_parameters(Scripted* s, int64_t offset, const uint8_t* body, size_t len,
                              bool last, Said* out) {
  if (offset != (int64_t)s->bytes.len) return false;
  add(&s->bytes, body, len);
  s->complete = last;
  *out = (Said){ 204, with_parameters(s), NULL };
  return true;
}

static bool h32_ietf_parameters(const SessionRef* ref) {
  if (tus(ref)) return true;
  Scripted s;
  scripted_init(&s, ref);
  s.read = read_parameters;
  s.append = append_parameters;
  Entity* e;
  SOPEN(e, &s, NULL, SESSION_SIZE);
  PNError* err = send_content(e, 18, NULL);
  bool same = holds(&s, 18);
  int patches = s.patches, reads = s.reads;
  scripted_free(&s);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(same, "the server does not hold the source");
  EXPECT(3 == patches && 1 == reads, "not three appends and one offset read");
  return true;
}

static bool append_rewind(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                          Said* out) {
  (void)last;
  if (50 < s->patches) return false;
  if (0 != offset) {
    s->bytes.len = 0;
    *out = (Said){ 409, cmap(1, "upload-offset", v_str("0")), NULL };
    return true;
  }
  s->bytes.len = 0;
  add(&s->bytes, body, len);
  *out = (Said){ 204, ietf_done(s, false, offset_header((int64_t)s->bytes.len)), NULL };
  return true;
}

static bool h33_rewind(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.append = append_rewind;
  Entity* e;
  SOPEN(e, &s, cmap(1, "session", cmap(2, "chunk", v_int(1000), "attempts", v_int(3))),
    SESSION_SIZE);
  bool ok = conflicted(send_content(e, 19, NULL), "rewinds");
  int patches = s.patches;
  scripted_free(&s);
  if (!ok) return false;
  snprintf(WHYBUF, sizeof(WHYBUF), "appends sent: %d", patches);
  WHY = WHYBUF;
  return patches <= 6;
}

static int FAILING_CALLS = 0;

static voxgig_value* failing_number(void* ud, voxgig_value* p) {
  (void)ud; (void)p;
  FAILING_CALLS++;
  return v_int(-1);
}

static voxgig_value* failing_error(void* ud, voxgig_value* p) {
  (void)ud; (void)p;
  FAILING_CALLS++;
  return cmap(1, "error", v_str("caller bug"));
}

static bool h22_send(const SessionRef* ref) {
  v_simple_fn fails[2] = { failing_number, failing_error };
  for (int kind = 0; kind < (has("stream") ? 2 : 1); kind++) {
    for (int f = 0; f < 2; f++) {
      Scripted s;
      scripted_init(&s, ref);
      ProjectNameSDK* sdk = NULL;
      PNError* err = NULL;
      Entity* e = scripted_open(&s, chunked(1000), SESSION_SIZE, &sdk, &err);
      uint8_t* content = session_content(20, SESSION_SIZE);
      SessionFeed feed = { content, SESSION_SIZE, 0, 500, 0 };
      BinarySource src = 0 == kind ? binary_bytes(content, SESSION_SIZE, NULL, NULL) :
        binary_stream(sdk, feed_read, &feed, SESSION_SIZE, NULL, NULL, &err);
      FAILING_CALLS = 0;
      Entity* got = NULL == err ? entity_session_send(e, src, NULL,
        cmap(1, "progress", vfn(fails[f], NULL)), &err) : NULL;
      binary_source_free(&src);
      free(content);
      bool same = holds(&s, 20);
      int reads = s.reads;
      scripted_free(&s);
      EXPECT(NULL == err, NULL == err ? "" : err->msg);
      EXPECT(got == e && same, "the upload is not whole");
      EXPECT(1 == reads, "the offset was read again");
      EXPECT(0 < FAILING_CALLS, "the callback was not called");
    }
  }
  return true;
}

typedef struct {
  int calls;
  size_t arrived[8];
} Arrivals;

static Arrivals ARRIVALS;

static voxgig_value* arriving(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_value* def = voxgig_as_list(args)->items[1];
  Bytes body = { NULL, 0 };
  drain_into(def, &body);
  if (ARRIVALS.calls < 8) ARRIVALS.arrived[ARRIVALS.calls] = body.len;
  ARRIVALS.calls++;
  free(body.data);
  return cmap(5, "status", v_num(200), "statusText", v_str("OK"),
    "headers", cmap(1, "content-type", v_str("application/json")), "body", v_str("{}"),
    "json", json_thunk(json_parse("{}")));
}

static bool h22_put_body(const SessionRef* ref) {
  if (ref != &SESSIONS[0] || NULL == WRITE0) return true;
  size_t n = 70000;
  uint8_t* content = (uint8_t*)malloc(n);
  memset(content, 7, n);
  char* dir = tmpdir();
  char file[512];
  snprintf(file, sizeof(file), "%s/up.bin", dir);
  write_file(file, content, n);
  bool ok = true;
  for (int kind = 0; kind < 2 && ok; kind++) {
    if ((0 == kind && !has("stream")) || (1 == kind && !has("fs"))) continue;
    memset(&ARRIVALS, 0, sizeof(ARRIVALS));
    ProjectNameSDK* sdk = sclient("http://api.test", NULL,
      cmap(1, "system", cmap(1, "fetch", vfn(arriving, NULL))));
    Entity* ent = NULL;
    BinaryHandle h = handle(sdk, WRITE0, &ent);
    SessionFeed feed = { content, n, 0, 7000, 0 };
    PNError* err = NULL;
    BinarySource src = 0 == kind ? binary_stream(sdk, feed_read, &feed, (int64_t)n, NULL, NULL, &err)
      : binary_path(sdk, file, NULL, NULL, &err);
    Entity* got = NULL == err ? binary_handle_put(&h, src, NULL,
      cmap(1, "progress", vfn(failing_error, NULL)), &err) : NULL;
    binary_source_free(&src);
    ok = NULL == err && got == ent && 1 == ARRIVALS.calls && n == ARRIVALS.arrived[0];
    snprintf(WHYBUF, sizeof(WHYBUF), "%s: %s", 0 == kind ? "stream" : "path",
      NULL != err ? err->msg : "the body did not arrive whole, in one request");
  }
  free(content);
  rmtree(dir);
  WHY = WHYBUF;
  return ok;
}

static bool append_status(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                          Said* out) {
  (void)offset; (void)body; (void)len; (void)last;
  *out = (Said){ (int)s->param, NULL, "{}" };
  return true;
}

static bool read_gone(Scripted* s, Said* out) {
  (void)s;
  *out = (Said){ 410, NULL, "{}" };
  return true;
}

// C has no stream to cancel: the caller's stream is let go when send()
// leaves it spent and never reads it again, and a file when its handle is
// closed.
static bool h35_released(const SessionRef* ref) {
  if (!has("stream")) return true;
  int statuses[2] = { 410, 413 };
  for (int i = 0; i < 3; i++) {
    Scripted s;
    scripted_init(&s, ref);
    s.param = i < 2 ? statuses[i] : 0;
    if (i < 2) s.append = append_status;
    else s.read = read_gone;
    ProjectNameSDK* sdk = NULL;
    PNError* err = NULL;
    Entity* e = scripted_open(&s, chunked(1000), SESSION_SIZE, &sdk, &err);
    uint8_t* content = session_content(21, SESSION_SIZE);
    SessionFeed feed = { content, SESSION_SIZE, 0, 500, 0 };
    BinarySource src = binary_stream(sdk, feed_read, &feed, SESSION_SIZE, NULL, NULL, &err);
    if (NULL == err) entity_session_send(e, src, NULL, NULL, &err);
    bool spent = NULL != src.reader && src.reader->spent;
    int pulls = feed.pulls;
    binary_source_free(&src);
    free(content);
    scripted_free(&s);
    EXPECT(NULL != err, "the send did not fail");
    if (2 == i) EXPECT_CODE(err, "binary_session_expired");
    EXPECT(spent, "the caller's stream was kept");
    EXPECT(2 != i || 0 == pulls, "the unread stream was read");
  }
  Scripted s;
  scripted_init(&s, ref);
  ProjectNameSDK* sdk = NULL;
  PNError* err = NULL;
  Entity* e = scripted_open(&s, chunked(1000), 3000, &sdk, &err);
  uint8_t* content = session_content(22, SESSION_SIZE);
  SessionFeed feed = { content, SESSION_SIZE, 0, 500, 0 };
  BinarySource src = binary_stream(sdk, feed_read, &feed, -1, NULL, NULL, &err);
  Entity* got = NULL == err ? entity_session_send(e, src, cmap(1, "size", v_int(3000)), NULL, &err)
    : NULL;
  bool spent = NULL != src.reader && src.reader->spent;
  size_t taken = feed.at;
  binary_source_free(&src);
  free(content);
  size_t held = s.bytes.len;
  scripted_free(&s);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(got == e && 3000 == held, "the session does not hold 3000 bytes");
  EXPECT(spent && 3000 == taken, "the longer stream was read on, or kept");
  if (has("fs")) {
    char* dir = tmpdir();
    char file[512];
    snprintf(file, sizeof(file), "%s/up.bin", dir);
    uint8_t* bytes = session_content(23, SESSION_SIZE);
    write_file(file, bytes, SESSION_SIZE);
    free(bytes);
    scripted_init(&s, ref);
    s.param = 413;
    s.append = append_status;
    e = scripted_open(&s, chunked(1000), SESSION_SIZE, &sdk, &err);
    int before = free_fd();
    src = binary_path(sdk, file, NULL, NULL, &err);
    if (NULL == err) entity_session_send(e, src, NULL, NULL, &err);
    int after = free_fd();
    binary_source_free(&src);
    scripted_free(&s);
    rmtree(dir);
    EXPECT(NULL != err, "the send did not fail");
    EXPECT(before == after, "the file stayed open");
  }
  return true;
}

static bool append_500(Scripted* s, int64_t offset, const uint8_t* body, size_t len, bool last,
                       Said* out) {
  (void)offset; (void)body; (void)len; (void)last;
  if (2 != s->patches) return false;
  *out = (Said){ 500, NULL, "{}" };
  return true;
}

// A session the server dropped after its first append, and its token.
static BinarySessionToken* dropped(Scripted* s, const SessionRef* ref, int seed) {
  scripted_init(s, ref);
  s->append = append_500;
  PNError* err = NULL;
  Entity* e = scripted_open(s, cmap(1, "session", cmap(2, "chunk", v_int(1000), "attempts",
    v_int(1))), SESSION_SIZE, NULL, &err);
  if (NULL != err) return NULL;
  uint8_t* content = session_content(seed, SESSION_SIZE);
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &err);
  free(content);
  if (NULL == err) return NULL;
  BinarySessionToken* t = entity_session_token(e, &err);
  char* json = NULL == t ? NULL : binary_session_token_json(t);
  BinarySessionToken* back = NULL == json ? NULL : binary_session_token_parse(json, strlen(json));
  free(json);
  binary_session_token_free(t);
  s->append = NULL;
  return back;
}

static bool read_length(Scripted* s, Said* out) {
  *out = (Said){ 200, cmap(2, "upload-offset", v_str("0"), "upload-length", v_str("6000")),
    record_body(s) };
  return true;
}

static bool h36_stated_size(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.read = read_length;
  Entity* e;
  SOPEN(e, &s, NULL, SESSION_SIZE);
  PNError* err = send_content(e, 21, NULL);
  int patches = s.patches;
  scripted_free(&s);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(0 == patches, "an append was sent");
  return true;
}

static bool h36_size(const SessionRef* ref) {
  Scripted s;
  BinarySessionToken* token = dropped(&s, ref, 21);
  EXPECT(NULL != token && 1000 == token->offset, "the dropped session has no token at 1000");
  Entity* again = sdk_entity(scripted_sdk(&s, NULL), ref->entity, NULL);
  int patches = s.patches;
  uint8_t* content = session_content(21, SESSION_SIZE);
  uint8_t* bigger = (uint8_t*)malloc(2 * SESSION_SIZE);
  memcpy(bigger, content, SESSION_SIZE);
  memcpy(bigger + SESSION_SIZE, content, SESSION_SIZE);
  PNError* err = NULL;
  Entity* resumed = entity_session_resume(again, token, &err);
  PNError* big = NULL;
  if (NULL != resumed) {
    entity_session_send(resumed, binary_bytes(bigger, 2 * SESSION_SIZE, NULL, NULL), NULL, NULL,
      &big);
  }
  resumed = entity_session_resume(again, token, &err);
  PNError* opt = NULL;
  if (NULL != resumed) {
    entity_session_send(resumed, binary_bytes(content, SESSION_SIZE, NULL, NULL),
      cmap(1, "size", v_int(6000)), NULL, &opt);
  }
  int after = s.patches;
  scripted_free(&s);
  binary_session_token_free(token);
  free(bigger);
  EXPECT_CODE(big, "binary_resume_invalid");
  EXPECT_CODE(opt, "binary_resume_invalid");
  EXPECT(patches == after, "an append was sent");

  Scripted fresh;
  scripted_init(&fresh, ref);
  Entity* e;
  SOPEN(e, &fresh, NULL, SESSION_SIZE);
  PNError* ferr = NULL;
  entity_session_send(e, binary_bytes(content, SESSION_SIZE, NULL, NULL),
    cmap(1, "size", v_int(6000)), NULL, &ferr);
  int fresh_patches = fresh.patches;
  scripted_free(&fresh);
  free(content);
  EXPECT_CODE(ferr, "binary_source_refused");
  EXPECT(0 == fresh_patches, "an append was sent to the fresh session");
  return h36_stated_size(ref);
}

static bool h36_content(const SessionRef* ref) {
  Scripted s;
  BinarySessionToken* token = dropped(&s, ref, 22);
  uint8_t* content = session_content(22, SESSION_SIZE);
  char* want = sha2_base64("sha-256", content, 1000);
  bool first = NULL != token && NULL != token->sha256 && 0 == strcmp(token->sha256, want);
  free(want);
  EXPECT(first, "the token's sha256 is not the first 1000 bytes'");
  Entity* again = sdk_entity(scripted_sdk(&s, chunked(1000)), ref->entity, NULL);
  int patches = s.patches;
  PNError* err = NULL;
  Entity* other = entity_session_resume(again, token, &err);
  PNError* refused = NULL;
  uint8_t* wrong = session_content(23, SESSION_SIZE);
  if (NULL != other) {
    entity_session_send(other, binary_bytes(wrong, SESSION_SIZE, NULL, NULL), NULL, NULL, &refused);
  }
  free(wrong);
  int after = s.patches;
  Entity* resumed = entity_session_resume(again, token, &err);
  PNError* serr = NULL;
  Entity* got = NULL == resumed ? NULL : entity_session_send(resumed,
    binary_bytes(content, SESSION_SIZE, NULL, NULL), NULL, NULL, &serr);
  bool same = holds(&s, 22);
  BinarySessionToken* next = NULL == resumed ? NULL : entity_session_token(resumed, &err);
  char* whole = sha2_base64("sha-256", content, SESSION_SIZE);
  bool digest = NULL != next && NULL != next->sha256 && 0 == strcmp(next->sha256, whole);
  free(whole);
  free(content);
  binary_session_token_free(next);
  binary_session_token_free(token);
  scripted_free(&s);
  EXPECT_CODE(refused, "binary_resume_invalid");
  EXPECT(patches == after, "an append was sent for the other content");
  EXPECT(NULL == serr, NULL == serr ? "" : serr->msg);
  EXPECT(got == resumed && same, "the right source did not complete");
  EXPECT(digest, "the next token's sha256 is not the whole file's");
  return true;
}

static bool h39_tokens(const SessionRef* ref) {
  Entity* e = sdk_entity(sclient("http://api.test", cmap(1, "hosts", clist(1, v_str("cdn.test"))),
    NULL), ref->entity, NULL);
  const char* urls[] = { "http://user:pw@api.test/upload/s1", "ftp://api.test/upload/s1",
    "ftp://cdn.test/upload/s1", "javascript:alert(1)", "http://elsewhere.test/upload/s1", NULL };
  bool all = true;
  for (int i = 0; i < 7; i++) {
    BinarySessionToken* t = token_of(ref, "{\"id\":\"s1\"}", 0, 10);
    if (i < 5) t->url = strdup(urls[i]);
    else if (5 == i) t->offset = 11;
    else t->sha256 = strdup("not a digest");
    PNError* err = NULL;
    Entity* got = entity_session_resume(e, t, &err);
    if (NULL != got || !code_is(err, "binary_resume_invalid")) {
      snprintf(WHYBUF, sizeof(WHYBUF), "token %d was taken", i);
      all = false;
    }
    binary_session_token_free(t);
  }
  const char* taken[] = { "http://api.test/upload/s1", "https://cdn.test/upload/s1", NULL };
  for (int i = 0; NULL != taken[i]; i++) {
    BinarySessionToken* t = token_of(ref, "{\"id\":\"s1\"}", 0, 10);
    t->url = strdup(taken[i]);
    PNError* err = NULL;
    Entity* got = entity_session_resume(e, t, &err);
    BinarySessionToken* back = NULL == got ? NULL : entity_session_token(got, &err);
    if (NULL == back || NULL == back->url || 0 != strcmp(back->url, taken[i])) {
      snprintf(WHYBUF, sizeof(WHYBUF), "%s was not taken: %s", taken[i], NULL == err ? "" : err->msg);
      all = false;
    }
    binary_session_token_free(back);
    binary_session_token_free(t);
  }
  WHY = WHYBUF;
  return all;
}

static bool h39_query(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  s.location = "?upload_id=s1";
  Entity* e;
  SOPEN(e, &s, NULL, SESSION_SIZE);
  scripted_free(&s);
  PNError* err = NULL;
  BinarySessionToken* t = entity_session_token(e, &err);
  char want[300];
  snprintf(want, sizeof(want), "%.*s?upload_id=s1", (int)strcspn(s.asked, "?"), s.asked);
  bool same = NULL != t && NULL != t->url && 0 == strcmp(t->url, want);
  snprintf(WHYBUF, sizeof(WHYBUF), "%s", NULL == t || NULL == t->url ? "no url" : t->url);
  binary_session_token_free(t);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(same, WHYBUF);
  return true;
}

static bool h39_secret(const SessionRef* ref) {
  ProjectNameSDK* sdk = sclient("http://api.test", NULL, NULL);
  const char* url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9";
  const char* id = "CAPID-o9i8u7y6t5";
  char match[64];
  snprintf(match, sizeof(match), "{\"id\":\"%s\"}", id);
  BinarySessionToken* t = token_of(ref, match, 0, -1);
  t->url = strdup(url);
  PNError* err = NULL;
  entity_session_resume(sdk_entity(sdk, ref->entity, NULL), t, &err);
  binary_session_token_free(t);
  char* seen = voxgig_jsonify(clean_util(sdk->rootctx, cmap(2, "url", v_str(url), "id", v_str(id))),
    NULL);
  bool masked = NULL == strstr(seen, "CAPSIG") && NULL == strstr(seen, id);
  snprintf(WHYBUF, sizeof(WHYBUF), "%s", seen);
  free(seen);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  WHY = WHYBUF;
  return masked;
}

static bool read_limited(Scripted* s, Said* out) {
  char limit[48];
  snprintf(limit, sizeof(limit), "max-append-size=%lld", (long long)s->param);
  *out = (Said){ 200, ietf_done(s, s->complete, cmap(2, "upload-offset", v_str("0"),
    "upload-limit", v_str(limit))), record_body(s) };
  char text[32];
  snprintf(text, sizeof(text), "%zu", s->bytes.len);
  setp(out->headers, "upload-offset", v_str(text));
  return true;
}

static bool h39_floor(const SessionRef* ref) {
  if (tus(ref)) return true;
  int64_t limits[2] = { 500, 0 };
  int want[2] = { 0, 5 };
  for (int i = 0; i < 2; i++) {
    Scripted s;
    scripted_init(&s, ref);
    s.read = read_limited;
    s.param = limits[i];
    Entity* e;
    SOPEN(e, &s, chunked(1000), SESSION_SIZE);
    PNError* err = send_content(e, 24, NULL);
    int patches = s.patches;
    scripted_free(&s);
    if (0 == i) {
      if (!conflicted(err, "limit")) return false;
      EXPECT(NULL != strstr(err->msg, "500"), err->msg);
    } else {
      EXPECT(NULL == err, NULL == err ? "" : err->msg);
    }
    snprintf(WHYBUF, sizeof(WHYBUF), "max-append-size=%lld: %d appends", (long long)limits[i],
      patches);
    if (want[i] != patches) {
      WHY = WHYBUF;
      return false;
    }
  }
  return true;
}

static bool chunk_zero(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  Entity* e;
  SOPEN(e, &s, chunked(0), SESSION_SIZE);
  PNError* err = send_content(e, 25, NULL);
  int patches = s.patches;
  bool same = holds(&s, 25);
  scripted_free(&s);
  EXPECT(NULL == err, NULL == err ? "" : err->msg);
  EXPECT(1 == patches, "not one append");
  EXPECT(same, "the server does not hold the source");
  return true;
}

static bool undeclared_field(const SessionRef* ref) {
  Scripted s;
  scripted_init(&s, ref);
  ProjectNameSDK* sdk = scripted_sdk(&s, NULL);
  Entity* e = sdk_entity(sdk, ref->entity, NULL);
  BinaryField field = { "note", binary_bytes("x", 1, NULL, NULL) };
  PNError* err = NULL;
  entity_create_with(e, cmap(1, "size", v_int(5)), &field, 1, NULL, &err);
  int64_t size = s.size;
  scripted_free(&s);
  EXPECT_CODE(err, "binary_source_refused");
  EXPECT(0 == size, "the create was sent");
  return true;
}

static bool source_refusals(const SessionRef* ref) {
  if (ref != &SESSIONS[0] || NULL == WRITE0) return true;
  memset(&ARRIVALS, 0, sizeof(ARRIVALS));
  ProjectNameSDK* sdk = sclient("http://api.test", NULL,
    cmap(1, "system", cmap(1, "fetch", vfn(arriving, NULL))));
  if (has("stream")) {
    uint8_t four[4000];
    memset(four, 0, sizeof(four));
    SessionFeed more = { four, sizeof(four), 0, 4000, 0 };
    PNError* err = NULL;
    BinarySource src = binary_stream(sdk, feed_read, &more, 3000, NULL, NULL, &err);
    BinaryHandle h = handle(sdk, WRITE0, NULL);
    if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
    binary_source_free(&src);
    EXPECT_CODE(err, "binary_source_refused");
    EXPECT(NULL != strstr(err->msg, "more than the 3000 bytes"), err->msg);

    memset(&ARRIVALS, 0, sizeof(ARRIVALS));
    uint8_t hundred[100];
    memset(hundred, 1, sizeof(hundred));
    SessionFeed once = { hundred, sizeof(hundred), 0, 100, 0 };
    err = NULL;
    src = binary_stream(sdk, feed_read, &once, 100, NULL, NULL, &err);
    h = handle(sdk, WRITE0, NULL);
    if (NULL == err) binary_handle_put(&h, src, NULL, NULL, &err);
    EXPECT(NULL == err, NULL == err ? "" : err->msg);
    h = handle(sdk, WRITE0, NULL);
    binary_handle_put(&h, src, NULL, NULL, &err);
    binary_source_free(&src);
    EXPECT_CODE(err, "binary_source_spent");
    EXPECT(1 == ARRIVALS.calls && 100 == ARRIVALS.arrived[0], "the spent stream was sent");
  }
  if (has("fs")) {
    char* dir = tmpdir();
    char file[512];
    snprintf(file, sizeof(file), "%s/grows.bin", dir);
    uint8_t ones[3000];
    memset(ones, 1, sizeof(ones));
    write_file(file, ones, sizeof(ones));
    PNError* err = NULL;
    BinarySource named = binary_path(sdk, file, NULL, NULL, &err);
    FILE* f = fopen(file, "ab");
    fwrite("0123456789", 1, 10, f);
    fclose(f);
    BinaryHandle h = handle(sdk, WRITE0, NULL);
    if (NULL == err) binary_handle_put(&h, named, NULL, NULL, &err);
    binary_source_free(&named);
    rmtree(dir);
    EXPECT_CODE(err, "binary_source_refused");
    EXPECT(NULL != strstr(err->msg, "changed size"), err->msg);
  }
  return true;
}

typedef struct {
  const char* name;
  bool (*fn)(const SessionRef*);
} SessionCase;

static const SessionCase SESSION_CASES[] = {
  { "send() moves the whole source in chunks, with the dialect's own headers", sx_chunks },
  { "send() takes the arguments its entity's match holds", held_arguments },
  { "a dropped append resumes from the offset the server holds", sx_drop_path },
  { "a stream source that failed after bytes left is spent, never buffered", sx_drop_stream },
  { "a 409 moves the append to the offset read after it", sx_advance },
  { "an expired session is final, with its status", sx_expired },
  { "a token resumes the session in another client", sx_token },
  { "a token on the server its operations declare resumes there", sx_declared },
  { "a token for another entity, or none, is refused", sx_refused },
  { "a session on another origin is refused, and its URL is a secret", sx_elsewhere },
  { "write: false refuses before any request", sx_denied },
  { "a server's max-append-size bounds each append", sx_limit },
  { "send() names the dialect's plugin when the SDK lacks it", sx_no_plugin },
  { "H32: an append answered with an offset past what it sent is refused for good", h32_past },
  { "H32: an offset read past the size is refused before any append", h32_read_past },
  { "H32: an offset that does not fit a safe integer is refused, read or answered", h32_unfit },
  { "H32: a 409 is judged by the offset read after it, never by its own header", h32_409 },
  { "H32: an append answered without the offset it reached is refused", h32_silent },
  { "H32: an offset short of what was sent is continued from", h32_short },
  { "H32: an append the server takes no bytes of is a failure", h32_none },
  { "H32: an empty source completes the session the dialect's way", h32_empty },
  { "a stream that declares no bytes and gives some is refused by send()", stream_zero_send },
  { "H32: the IETF upload ends only when the server says it is complete", h32_ietf_complete },
  { "H32: an IETF append answered with Upload-Complete alone took all it was sent", h32_ietf_alone },
  { "H32: an IETF upload whose target refuses it is over", h32_ietf_refused },
  { "H32: an IETF upload that is complete before its last byte is refused", h32_ietf_early },
  { "H32: a parameter on a header of the IETF dialect changes nothing", h32_ietf_parameters },
  { "H33: a server that rewinds after every success fails within attempts", h33_rewind },
  { "H22: a progress callback that fails changes nothing in send()", h22_send },
  { "H22: a progress callback that fails does not cut a put()'s body", h22_put_body },
  { "H35: send() lets the caller's source go, whatever the end", h35_released },
  { "H36: a resumed session refuses a source of another size", h36_size },
  { "H36: a resumed session refuses a source of other content, and takes its own", h36_content },
  { "H39: a token naming credentials, another scheme or an unlisted origin is refused", h39_tokens },
  { "H39: a session whose Location is a query alone keeps the path of its create", h39_query },
  { "H39: resume() makes the token's URL and record a secret of the client", h39_secret },
  { "H39: an append limit below the floor is refused; a limit of zero is none", h39_floor },
  { "a chunk option of 0 takes the default chunk", chunk_zero },
  { "a source in a field the operation does not declare binary is refused, unsent",
    undeclared_field },
  { "a source that changes, says more than it has, or is spent is refused", source_refusals },
  { NULL, NULL },
};

static void run_sessions(void) {
  session_start();
  for (size_t i = 0; i < NSESSION; i++) {
    const SessionRef* ref = &SESSIONS[i];
    bool present = has(plugin_of(ref));
    for (const SessionCase* k = SESSION_CASES; NULL != k->name; k++) {
      bool named = k->fn == sx_no_plugin;
      if (named == present || (k->fn == held_arguments && 0 == session_args(ref).n)) continue;
      SESSION_RAN++;
      WHY = NULL;
      session_reset();
      if (!k->fn(ref)) {
        SESSION_FAILED++;
        fprintf(stderr, "binary: session FAIL %s (%s): %s: %s\n", ref->entity, ref->dialect, k->name,
          NULL == WHY ? "" : WHY);
      }
    }
  }
  session_stop();
  printf("binary: session ran %d case(s), %d failed\n", SESSION_RAN, SESSION_FAILED);
}

int main(void) {
  signal(SIGPIPE, SIG_IGN);
  LISTEN = listen_loopback(&PORT);
  CHECK(0 <= LISTEN, "a loopback listener");
  snprintf(BASE, sizeof(BASE), "http://127.0.0.1:%d", PORT);
  find_slots();
  find_sessions();
  bool any = 0 < NREAD + NWRITE + NPART;
  if (!any && 0 == NSESSION) {
    printf("binary: skipped, this SDK declares no binary slot\n");
    const char* blocks[] = { "", "store ", "arguments ", "resume ", "session ", "hardening ",
      "transport " };
    for (size_t i = 0; i < 7; i++) printf("binary: %sran 0 case(s), 0 failed\n", blocks[i]);
    return 0;
  }

  for (size_t i = 0; i < NREAD; i++) {
    const Slot* s = &READS[i];
    char label[160];
    snprintf(label, sizeof(label), "%s.%s%s%s", s->entity, s->op, '\0' == s->slot[0] ? "" : ":", s->slot);
    run_case(label, "bytes() reads the whole file, verified", r_bytes, s, NULL, NULL);
    run_case(label, "bytes() reads a range { start, length }", r_range, s, NULL, NULL);
    run_case(label, "bytes() reads a range { last }", r_last, s, NULL, NULL);
    run_case(label, "a range the server ignores is refused, unless taken whole", r_norange, s, "norange", NULL);
    run_case(label, "a 206 for another range is refused", r_badrange, s, "badrange", NULL);
    run_case(label, "an invalid range is refused before any request", r_invalid, s, NULL, NULL);
    run_case(label, "an undeclared media type is refused", r_type, s, "wrongtype", NULL);
    run_case(label, "a compressed answer is refused", r_type, s, "gzip", NULL);
    run_case(label, "fewer bytes than declared is a failed transfer", r_short, s, NULL, NULL);
    run_case(label, "past limit.buffer is refused in memory", r_maxbuffer, s, NULL, NULL);
    run_case(label, "past limit.buffer with no declared length is refused as it arrives", r_maxbuffer, s, "chunked", NULL);
    run_case(label, "a digest that does not match fails closed", r_corrupt, s, "corrupt", NULL);
    run_case(label, "a SHA-512 Content-Digest is verified", r_sha512, s, "sha512", NULL);
    run_case(label, "digest.required refuses a file with no digest", r_require, s, "nodigest", NULL);
    run_case(label, "read: false refuses before any request", r_denied, s, NULL, NULL);
    run_case(label, "progress reports the count, and once at the end", r_progress, s, NULL, NULL);
    run_case(label, "a progress callback that fails changes nothing", r_progress_fails, s, NULL, NULL);
    if (has("stream")) {
      run_case(label, "stream() yields the file a chunk at a time", r_stream, s, NULL, NULL);
      run_case(label, "stream() fails on its last read when bytes are missing", r_stream_short, s, NULL, NULL);
      run_case(label, "pipe() writes into a callback", r_pipe, s, NULL, NULL);
    } else {
      run_case(label, "stream() and pipe() name the stream plugin", r_no_stream, s, NULL, NULL);
    }
    if (has("fs")) {
      run_case(label, "save() writes the file whole, owner-only, and never over one", r_save, s, NULL, NULL);
      run_case(label, "save() never writes through a link", r_link, s, NULL, NULL);
      run_case(label, "H10: a 255-byte name saves, its partial's name cut to fit", r_save_long_ascii, s,
        NULL, NULL);
      run_case(label, "H10: a 255-byte name of multi-byte characters saves", r_save_long_wide, s,
        NULL, NULL);
      run_case(label, "a failed save leaves no partial file", r_save_short, s, NULL, NULL);
      run_case(label, "an undeclared length past size.max fails, and leaves no partial file", r_save_maxbytes, s, "chunked", NULL);
      run_case(label, "a cancelled save leaves no partial file", r_save_cancel, s, "stall", NULL);
      for (SAFE_AT = 0; NULL != SAFE_GIVEN[SAFE_AT]; SAFE_AT++) {
        char name[160];
        snprintf(name, sizeof(name), "saveInto() makes the name %d safe", SAFE_AT);
        run_case(label, name, r_save_into, s, NULL, SAFE_GIVEN[SAFE_AT]);
      }
    } else {
      run_case(label, "save() and saveInto() name the fs plugin", r_no_fs, s, NULL, NULL);
    }
  }

  for (size_t i = 0; i < NWRITE; i++) {
    const Slot* s = &WRITES[i];
    char label[160];
    snprintf(label, sizeof(label), "%s.%s%s%s", s->entity, s->op, '\0' == s->slot[0] ? "" : ":", s->slot);
    run_case(label, "put() sends bytes and resolves to the entity", w_put, s, NULL, NULL);
    run_case(label, "a string is content, never a path", w_string, s, NULL, NULL);
    run_case(label, "put() is conditional", w_conditional, s, NULL, NULL);
    run_case(label, "write: false refuses before any request, by handle and by operation", w_denied, s, NULL, NULL);
    if (has("digest")) run_case(label, "put() sends a digest of the content", w_digest, s, NULL, NULL);
    if (has("fs")) run_case(label, "a file that holds no bytes arrives with a length of zero", w_empty_path, s, NULL, NULL);
    if (has("stream")) run_case(label, "a stream that holds no bytes arrives with a length of zero", w_empty_stream, s, NULL, NULL);
    if (has("fs")) run_case(label, "put() streams a file named in code, and a failure carries neither", w_path, s, NULL, NULL);
    else run_case(label, "binary_path() names the fs plugin", w_no_fs, s, NULL, NULL);
    if (has("stream")) run_case(label, "put() streams a source once, and refuses it spent", w_stream, s, NULL, NULL);
    else run_case(label, "binary_stream() names the stream plugin", w_no_stream, s, NULL, NULL);
  }

  for (size_t i = 0; i < NPART; i++) {
    run_case(PARTS[i].entity, "a multipart body carries its file part", m_part, &PARTS[i], NULL, NULL);
  }

  for (size_t i = 0; i < NWRITE; i++) {
    const Slot* s = &WRITES[i];
    char label[160];
    snprintf(label, sizeof(label), "%s.%s%s%s", s->entity, s->op, '\0' == s->slot[0] ? "" : ":", s->slot);
    if (has("stream")) {
      run_case(label, "a stream's transfer reaches the transport, without reopen", g_stream_transfer, s,
        NULL, NULL);
      run_case(label, "a source that breaks mid-send fails with its own error", g_source_breaks, s,
        NULL, NULL);
      run_case(label, "a binary.stream source moves past limit.buffer", g_past_buffer, s, NULL, NULL);
    }
    if (has("fs")) {
      run_case(label, "a file's transfer carries reopen, which reads the file", g_path_reopen, s,
        NULL, NULL);
    }
  }

  // The store block: every read slot offline, and each write slot that has a
  // read slot of its name.
  for (size_t i = 0; i < NREAD; i++) {
    const Slot* s = &READS[i];
    char label[160];
    snprintf(label, sizeof(label), "%s.%s%s%s", s->entity, s->op, '\0' == s->slot[0] ? "" : ":", s->slot);
    if (0 == i) run_store(label, "the mock answers a slot by its table", mock_case, s);
    run_store(label, "bytes() reads the seed, tagged", s_bytes, s);
    run_store(label, "a seed with no type is answered as the operation declares", s_untyped, s);
    run_store(label, "a range of the seed", s_range, s);
    run_store(label, "a read is conditional", s_conditional, s);
    run_store(label, "a seeded digest that does not match", s_mismatch, s);
    if (has("stream")) run_store(label, "stream() and pipe() yield the seed", s_stream, s);
    if (has("fs")) run_store(label, "save() writes the seed", s_save, s);
    const Slot* w = write_of(s);
    if (NULL != w) {
      run_store(label, "put() is conditional, and reads back", s_put, s);
      if (has("digest")) run_store(label, "put() with a digest is accepted, and reads back", s_digest, s);
      if (has("stream")) run_store(label, "put() of a stream reads back whole", s_stream_put, s);
    }
  }
  for (size_t i = 0; 0 < NREAD && i < NPART; i++) {
    if (0 == strcmp(PARTS[i].op, "create")) {
      run_store(PARTS[i].entity, "a multipart create fills the field's slot", mock_parts_case, &PARTS[i]);
      break;
    }
  }
  if (0 < NREAD) printf("binary: store ran %d case(s), %d failed\n", STORE_RAN, STORE_FAILED);
  else lacking("store", NO_READ);

  for (size_t i = 0; i < NREAD; i++) argue_slot(&READS[i]);
  for (size_t i = 0; i < NWRITE; i++) argue_slot(&WRITES[i]);
  if (0 < ARG_RAN) printf("binary: arguments ran %d case(s), %d failed\n", ARG_RAN, ARG_FAILED);
  else lacking("arguments", "this SDK declares no binary slot that takes an argument outside its path");
  CHECK(0 == ARG_FAILED, "every arguments case passes");

  READ0 = 0 < NREAD ? &READS[0] : NULL;
  WRITE0 = 0 < NWRITE ? &WRITES[0] : NULL;
  PART0 = 0 < NPART ? &PARTS[0] : NULL;
  for (size_t i = 0; i < sizeof(CONTENT); i++) CONTENT[i] = (uint8_t)(i * 31 + 7);
  if (NULL != READ0) {
    hard("H1: a 204, a 300 and a redirect past the hop limit are their status errors", h1_statuses);
    hard("H2: a Content-Range other than the range asked, or unparsable, is refused", h2_content_range);
    hard("H3: a Content-Length not all digits is undeclared; one that does not fit is too large", h3_length);
    hard("H4: a body that ends before its declared length is binary_truncated, its cause unseen", h4_short);
    hard("H5: a numeric option out of range takes its default; a range past 2^53 is invalid", h5_numeric);
    hard("H6: a digest that does not parse fails closed; of two, the last counts", h6_digest);
    hard("H7: an error answer to a file point is read to 64 KiB, the rest let go", h7_error_body);
    hard("H13: the explain record never holds the transfer record", h13_explain);
    hard("H16: a refused or abandoned download lets its body go", h16_released);
    if (has("stream")) {
      hard("H42: a stream() that was never read is let go by cancel()", h42_unread);
      hard("H19: a slow reader holds the download back", h19_slow_reader);
      hard("A6: a stream() that fails while it is read is the SDK's error, with its prefix", a6_prefix);
      if (featured("metrics") && featured("audit")) {
        hard("A6: a stream() is recorded as handed over, with no byte count", a6_record);
      }
    }
    hard("H20: a supplied fetch is asked not to follow, and its own redirect is refused", h20_supplied);
    hard("H22: a progress callback that fails never changes a read; its last report sees info()", h22_read);
    hard("H29: a coded answer is never digest-verified; identity listed twice is identity", h29_coded);
    hard("A11: an unknown slot name is refused by info()", a11_unknown_slot);
    if (has("fs")) {
      hard("H1: a 304 to a conditional save leaves the file and creates nothing", h1_save_304);
      hard("H8 H9: a missing directory and a long name are refused before any request, naming no path",
        h8_h9_directory);
      hard("H9: a special file is never a destination, nor a source", h9_special);
      hard("H10: a server name of 254 bytes saves whole; of 300, cut at a character", h10_long_names);
      hard("H11 A11: dotfiles, controls and format characters never reach a saved name; the header is "
        "read parameter by parameter", h11_names);
      hard("H12: a progress callback that fails is dropped; a body that breaks leaves no partial",
        h12_partial);
      hard("H14: a cancel from another thread ends a stalled save, and leaves nothing", h14_cancel);
      hard("H22: a progress callback that fails never changes a save; its last report sees info()",
        h22_save);
      hard("H27: a name the server gives never replaces a file, whatever overwrite says", h27_server_name);
    }
  }
  if (NULL != WRITE0) {
    if (has("fs")) {
      hard("H8: a path source removed after it was made fails naming no path", h8_removed_source);
      hard("H37: a path source replaced by a FIFO or another file is refused, without blocking",
        h37_replaced);
      hard("an empty file that has grown when it is sent again is refused", empty_grown);
      hard("H15: an upload answered early lets its file go", h15_released);
    }
    if (has("stream")) {
      hard("H19: a slow transport holds the upload back", h19_slow_transport);
      hard("a stream that declares no bytes and gives some sends nothing", stream_zero);
      hard("a stream longer than it declares gives no request the whole of that length", stream_surplus);
    }
    hard("H22 B10: a progress callback that fails never changes a put; info() has the bytes sent", h22_put);
  }
  if (NULL != PART0) {
    hard("H21: a multipart create answered 302 is refused; a 303 is followed", h21_multipart_302);
  }
  for (size_t i = 0; i < RSIZE; i++) FULL[i] = (uint8_t)((i * 11 + 17) & 255);
  if (NULL != READ0 && has("fs") && has("resume")) {
    hard("H24: a token resume takes a 206 only as its continuation; the partial is left as it was",
      h24_continuation);
    hard("H24: a continuation that sends more than it declared, or starts elsewhere, is final",
      h24_final);
    hard("H40: a continuation is checked as the first answer is: its media type and its coding",
      h40_checked);
    if (has("digest")) {
      hard("H41: a digest on a resumed download is verified, or it does not count", h41_digest);
    }
    hard("H25: a kept partial that is a link, has another name, or other content is refused",
      h25_reopened);
    hard("H25: a partial swapped for a link while it is written is never moved into place",
      h25_swapped);
    hard("H26: a failed save's token is on its error, and a later save of the slot keeps it",
      h26_on_error);
    hard("a link that a token's match holds is masked on the error, and the token still resumes",
      linked_match);
    hard("H44: a write that fails partway through a chunk keeps the partial its token resumes",
      h44_rolled_back);
    hard("H44: a partial that cannot be rolled back is not kept", h44_not_kept);
    hard("H44: a restart whose truncation fails lets its answer go", h44_restart_released);
    hard("H45: a save whose final sync or close fails places nothing", h45_commit);
    hard("every answer the loop leaves is let go once, a broken one before the rest is asked for",
      let_go_once);
  }
  // A block runs nothing only where this SDK lacks what it drives.
  if (any) printf("binary: hardening ran %d case(s), %d failed\n", HARD_RAN, HARD_FAILED);
  else lacking("hardening", ONLY_SESSIONS);
  CHECK((0 < HARD_RAN || !any) && 0 == HARD_FAILED, "every hardening case passes");

  if (NULL != READ0) {
    if (has("stream")) {
      wire("H23: a body closed early under a slow reader fails the call, never the process", h23_cut);
      wire("H30: the idle limit times the network, not a reader that waits", h30_idle_reader);
      wire("a file of 336 MB arrives whole", long_file);
    }
    if (has("fs")) wire("H23: a body closed early fails a save and leaves nothing behind", h23_cut_save);
    if (has("fs") && has("resume")) {
      wire("H23: a body closed early is asked again from where it stopped, and completes",
        h23_cut_resumed);
    }
    if (featured("netsim")) {
      wire("H38: a simulated body fault touches a transfer and nothing else", h38_faults);
    }
    wire("H28: a suffix range is answered whole, or refused", h28_suffix);
  }
  if (NULL != PART0) {
    wire("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", h34_multipart);
    wire("H34: a multipart create sending a file as data follows a 307 or 308 by the upload rule, "
      "or fails", h34_data_multipart);
  }
  if (NULL != WRITE0) {
    wire("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or "
      "fails", h34_raw);
    wire("H34: a plain operation sending a file as data in $body follows a 307 or 308 by the upload "
      "rule, or fails", h34_data_raw);
  }
  if (any) printf("binary: transport ran %d case(s), %d failed\n", WIRE_RAN, WIRE_FAILED);
  else lacking("transport", ONLY_SESSIONS);
  CHECK((0 < WIRE_RAN || !any) && 0 == WIRE_FAILED, "every transport case passes");
  CHECK((0 < STORE_RAN || 0 == NREAD) && 0 == STORE_FAILED, "every store case passes");

  if (NULL != READ0 && has("fs") && has("resume")) {
    resumed("a cut body is asked again from where it stopped, If-Range on its validator", rs1_cut);
    resumed("three cuts at different offsets still make one whole file", rs2_cuts);
    resumed("a server that ignores the range restarts the file from zero, and says so", rs3_norange);
    resumed("a file that changes between attempts is never joined: it restarts whole", rs4_retag);
    resumed("with restart: false a changed file fails binary_changed, and leaves nothing",
      rs5_no_restart);
    resumed("a server that answers a resume with another version is refused", rs6_lie);
    resumed("a cut body of no declared length takes its length from the resume", rs6a_unsized);
    resumed("a resume of no declared length that stops short of the file is refused",
      rs6b_short_range);
    resumed("a resume of unknown total is held to its own range, and asked again",
      rs6c_star_short);
    resumed("a weak validator means no resume: one request, and the failure is final", rs7_weak);
    resumed("the attempts option bounds the loop", rs8_attempts);
    if (has("digest")) resumed("the digest is verified over the whole resumed file", rs9_digest);
    resumed("a kept partial resumes in another client from its token", rs10_token);
    if (has("stream")) resumed("stream() is not resumed: a cut stream fails once", rs11_stream);
    resumed("offline: a cut in the store's answer is resumed to the whole file", ro1_cut);
    if (has("digest")) {
      resumed("offline: a corrupt byte fails the digest, and nothing is kept", ro2_corrupt);
    }
    resumed("offline: a stall shorter than the idle limit is waited through", ro3_stall);
  } else if (NULL != READ0 && has("fs")) {
    resumed("without the resume plugin a cut save fails once, and a token is refused",
      rs_without_plugin);
  }
  if (NULL != READ0) {
    printf("binary: resume ran %d case(s), %d failed\n", RESUME_RAN, RESUME_FAILED);
    CHECK(0 < RESUME_RAN || !has("fs"), "this SDK has a save() to resume");
    CHECK(0 == RESUME_FAILED, "every resume case passes");
  } else {
    lacking("resume", NO_READ);
  }

  if (0 < NSESSION) {
    run_sessions();
    CHECK(0 < SESSION_RAN && 0 == SESSION_FAILED, "every session case passes");
  } else {
    lacking("session", "this SDK declares no upload session");
  }

  if (any) printf("binary: ran %d case(s), %d failed\n", RAN, FAILED);
  else lacking("", ONLY_SESSIONS);
  CHECK(0 < RAN || !any, "this SDK has a binary slot to drive");
  CHECK(0 == FAILED, "every case passes");
  TEST_SUMMARY("binary_test");
}

#endif
