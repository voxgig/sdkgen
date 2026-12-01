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
#include "../../../utility/codec/index.h"

#include <ctype.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if !CODEC_HAS_HANDLE

// The handle is generated only for an SDK that declares a slot.
int main(void) {
  (void)CT_CHECKS;
  (void)CT_FAILS;
  printf("binary: skipped, this SDK declares no binary slot\n");
  return 0;
}

#elif defined(_WIN32)

int main(void) {
  printf("binary: skipped, this platform has no POSIX sockets\n");
  return 0;
}

#else

#include <arpa/inet.h>
#include <math.h>
#include <pthread.h>
#include <time.h>
#include <dirent.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define SIZE 70000
#define ETAG "\"v1\""
#define BURST 200000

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

static voxgig_value* params(voxgig_value* point) {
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

static void find_slots(void) {
  voxgig_value* entities = getp(shared_config(), "entity");
  size_t ne = 0;
  const char** enames = sorted_keys(entities, &ne);
  for (size_t i = 0; i < ne; i++) {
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
        if (0 == strcmp(op, "load") && is_binary(getp(point, "response")) && NREAD < 32) {
          snprintf(one.media, sizeof(one.media), "%s", get_str(getp(point, "response"), "media"));
          READS[NREAD++] = one;
        }
        if (writes && is_binary(getp(point, "body")) && NWRITE < 32) {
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
    if (0 == strncasecmp(line + 2, name, n) && ':' == line[2 + n]) {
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
      if (isalnum(*p) || NULL != strchr("-._~", *p)) add(&heads, p, 1);
      else {
        snprintf(enc, sizeof(enc), "%%%02X", *p);
        adds(&heads, enc);
      }
    }
    adds(&heads, "\r\n");
  }
  char field[160];
  if (0 != strcmp(FAULT, "nodigest") && 0 != strcmp(FAULT, "sha512") && 0 != strcmp(FAULT, "cut") &&
      0 != strcmp(FAULT, "burst")) {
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

static void start(const char* fault, const char* name) {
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
      serve_one(c, fds[1]);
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

static ProjectNameSDK* client(voxgig_value* opts, voxgig_value* sdkopts) {
  voxgig_value* binary = cmap(1, "active", v_bool(true));
  if (voxgig_is_map(opts)) {
    voxgig_map* m = voxgig_as_map(opts);
    for (size_t i = 0; i < m->len; i++) setp(binary, m->entries[i].key, m->entries[i].value);
  }
  voxgig_value* all = cmap(2, "base", v_str(BASE), "feature", cmap(1, "binary", binary));
  if (voxgig_is_map(sdkopts)) {
    voxgig_map* m = voxgig_as_map(sdkopts);
    for (size_t i = 0; i < m->len; i++) setp(all, m->entries[i].key, m->entries[i].value);
  }
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(all, &err);
  if (NULL == sdk) {
    fprintf(stderr, "binary: no client: %s\n", NULL == err ? "" : err->msg);
    abort();
  }
  return sdk;
}

static BinaryHandle handle(ProjectNameSDK* sdk, const Slot* slot, Entity** ent) {
  Entity* e = sdk_entity(sdk, slot->entity, NULL);
  e->vt->data(e, params(slot->point));
  e->vt->matchv(e, params(slot->point));
  if (NULL != ent) *ent = e;
  return entity_binary(e, '\0' == slot->slot[0] ? NULL : slot->slot);
}

static bool has(const char* plugin) {
  static ProjectNameSDK* probe = NULL;
  if (NULL == probe) probe = client(NULL, NULL);
  return binary_has_plugin(probe, plugin);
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
  return bytes_refused(s, NULL, cmap(1, "maxBuffer", v_int(100)), NULL, "binary_too_large");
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
  return bytes_refused(s, cmap(1, "requireDigest", v_bool(true)), NULL, NULL,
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
  return save_fails(s, cmap(1, "maxBytes", v_int(100)), NULL, NULL, "binary_too_large");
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
  voxgig_value* data = params(s->point);
  if ('\0' != s->slot[0]) setp(data, "$action", v_str(s->slot));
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
  } else {
    f.data = c.data;
    f.len = c.len;
    src = binary_stream(sdk, feed, &f, -1, "part.bin", NULL, &err);
  }
  bool ok = NULL == err;
  if (ok) {
    voxgig_value* data = params(s->point);
    if ('\0' != s->slot[0]) setp(data, "$action", v_str(s->slot));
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
  return test_sdk(testopts, opts);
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

static bool s_written(BinaryHandle* h, const Bytes* want) {
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(h, NULL, NULL, &len, &err);
  bool same = NULL != got && len == want->len && 0 == memcmp(got, want->data, len);
  free(got);
  return NULL == err && same;
}

// S7
static bool s_put(const Slot* s) {
  BinaryHandle h = handle(offline(s, NULL, NULL), s, NULL);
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
  BinaryHandle h = handle(offline(s, NULL, NULL), s, NULL);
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
  BinaryHandle h = handle(sdk, s, NULL);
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

static const Slot* write_of(const Slot* r) {
  for (size_t i = 0; i < NWRITE; i++) {
    if (0 == strcmp(WRITES[i].entity, r->entity) && 0 == strcmp(WRITES[i].slot, r->slot)) {
      return &WRITES[i];
    }
  }
  return NULL;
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
    r = mock(sdk, w->entity, w->point, w->op, missing, NULL, v_str("x"));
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
  ProjectNameSDK* sdk = client(NULL, cmap(1, "maxBuffer", v_int(1024)));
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
  EXPECT(64 * 512 == got, "the stream did not move past maxBuffer");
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
    CALL_DEF[call] = def;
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
  voxgig_value* all = cmap(3, "base", v_str("http://api.test"),
    "system", cmap(1, "fetch", vfn(script_fetch, NULL)), "feature", cmap(1, "binary", opts));
  if (voxgig_is_map(sdkopts)) {
    voxgig_map* m = voxgig_as_map(sdkopts);
    for (size_t i = 0; i < m->len; i++) setp(all, m->entries[i].key, m->entries[i].value);
  }
  return projectname_sdk_new(all, NULL);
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
    ProjectNameSDK* sdk = scripted(plain_file, cmap(1, "maxBytes", v_num(values[i])), NULL);
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    size_t n = 0;
    free(binary_handle_bytes(&h, NULL, NULL, &n, &err));
    EXPECT(NULL == err && sizeof(CONTENT) == n, "a maxBytes out of range was taken");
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

static voxgig_value* moved_once(int call, const char* url, voxgig_value* def) {
  (void)url; (void)def;
  if (0 == call) {
    voxgig_value* h = cmap(1, "content-type", v_str("application/json"));
    if (NULL != MOVED_TO) setp(h, "location", v_str(MOVED_TO));
    return answer(MOVED, h, "", 0);
  }
  return answer(200, cmap(1, "content-type", v_str("application/json")), "{\"id\":\"p1\"}", 11);
}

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

static bool part_create(PNError** err) {
  ProjectNameSDK* sdk = scripted(moved_once, NULL, NULL);
  Entity* e = sdk_entity(sdk, PART0->entity, NULL);
  voxgig_value* data = params(PART0->point);
  if ('\0' != PART0->slot[0]) setp(data, "$action", v_str(PART0->slot));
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
      voxgig_value* data = params(WRITE0->point);
      if ('\0' != WRITE0->slot[0]) setp(data, "$action", v_str(WRITE0->slot));
      BinaryField src = { "$body", binary_bytes("RAW-FILE", 8, NULL, WRITE0->media) };
      if (0 == strcmp(WRITE0->op, "update")) entity_update_with(e, data, &src, 1, NULL, &err);
      else if (0 == strcmp(WRITE0->op, "patch")) entity_patch_with(e, data, &src, 1, NULL, &err);
      else entity_create_with(e, data, &src, 1, NULL, &err);
    }
    if (i < 2) {
      EXPECT(NULL == err && 2 == CALLS, NULL == err ? "a same-origin 307 or 308 was not followed"
        : err->msg);
      char* first = drain_body(CALL_DEF[0]);
      char* again = drain_body(CALL_DEF[1]);
      bool same = 0 < strlen(again) && NULL != strstr(again, multipart ? "PART-FILE" : "RAW-FILE");
      free(first);
      free(again);
      EXPECT(same, "the body was not sent again whole");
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
  EXPECT_FAIL(scripted(coded_file, cmap(2, "identity", v_bool(false), "requireDigest",
    v_bool(true)), NULL), NULL, "binary_digest_required", "coded file");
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
  voxgig_value* features = getp(make_config(), "feature");
  if (!has("stream") || !voxgig_is_map(getp(features, "metrics")) ||
      !voxgig_is_map(getp(features, "audit"))) {
    printf("binary: A6's record case skipped, this SDK has no metrics, audit or stream plugin\n");
    return true;
  }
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
  ProjectNameSDK* sdk = client(NULL, NULL);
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

static int wait_sink(void* user, const uint8_t* chunk, size_t len) {
  (void)chunk;
  *(int*)user += (int)len;
  struct timespec ms300 = { 0, 300000000 };
  nanosleep(&ms300, NULL);
  return 0;
}

// The listener sends its whole body at once; the reader takes its time.
static bool h30_idle_reader(void) {
  if (!has("stream")) return true;
  struct timespec ms300 = { 0, 300000000 };
  struct timespec ms500 = { 0, 500000000 };
  for (int way = 0; way < 3; way++) {
    start("burst", NULL);
    ProjectNameSDK* sdk = client(cmap(1, "idle", v_num(200)), NULL);
    BinaryHandle h = read_handle(sdk);
    PNError* err = NULL;
    int n = 0;
    if (1 == way) {
      binary_handle_pipe(&h, wait_sink, &n, NULL, NULL, &err);
    } else {
      BinaryReadStream* rs = binary_handle_stream(&h, NULL, NULL, &err);
      if (2 == way) nanosleep(&ms500, NULL);
      uint8_t buf[65536];
      for (size_t got; NULL != rs && NULL == err && 0 < (got = binary_read_stream_read(rs, buf,
           sizeof(buf), &err));) {
        n += (int)got;
        if (0 == way) nanosleep(&ms300, NULL);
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

int main(void) {
  signal(SIGPIPE, SIG_IGN);
  LISTEN = listen_loopback(&PORT);
  CHECK(0 <= LISTEN, "a loopback listener");
  snprintf(BASE, sizeof(BASE), "http://127.0.0.1:%d", PORT);
  find_slots();
  if (0 == NREAD + NWRITE + NPART) {
    printf("binary: skipped, this SDK declares no binary slot\n");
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
    run_case(label, "past maxBuffer is refused in memory", r_maxbuffer, s, NULL, NULL);
    run_case(label, "past maxBuffer with no declared length is refused as it arrives", r_maxbuffer, s, "chunked", NULL);
    run_case(label, "a digest that does not match fails closed", r_corrupt, s, "corrupt", NULL);
    run_case(label, "a SHA-512 Content-Digest is verified", r_sha512, s, "sha512", NULL);
    run_case(label, "requireDigest refuses a file with no digest", r_require, s, "nodigest", NULL);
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
      run_case(label, "an undeclared length past maxBytes fails, and leaves no partial file", r_save_maxbytes, s, "chunked", NULL);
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
    if (has("fs")) run_case(label, "put() streams a file named in code, and a failure carries neither", w_path, s, NULL, NULL);
    else run_case(label, "binary_path() names the fs plugin", w_no_fs, s, NULL, NULL);
    if (has("stream")) run_case(label, "put() streams a source once, and refuses it spent", w_stream, s, NULL, NULL);
    else run_case(label, "binary_stream() names the stream plugin", w_no_stream, s, NULL, NULL);
  }

  for (size_t i = 0; i < NPART && (has("fs") || has("stream")); i++) {
    run_case(PARTS[i].entity, "a multipart body streams its file part", m_part, &PARTS[i], NULL, NULL);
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
      run_case(label, "a binary.stream source moves past maxBuffer", g_past_buffer, s, NULL, NULL);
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
  for (size_t i = 0; i < NPART; i++) {
    if (0 == strcmp(PARTS[i].op, "create")) {
      run_store(PARTS[i].entity, "a multipart create fills the field's slot", mock_parts_case, &PARTS[i]);
      break;
    }
  }
  printf("binary: store ran %d case(s), %d failed\n", STORE_RAN, STORE_FAILED);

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
      hard("A6: a stream() is recorded as handed over, with no byte count", a6_record);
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
      hard("H15: an upload answered early lets its file go", h15_released);
    }
    if (has("stream")) hard("H19: a slow transport holds the upload back", h19_slow_transport);
    hard("H22 B10: a progress callback that fails never changes a put; info() has the bytes sent", h22_put);
  }
  if (NULL != PART0) {
    hard("H21: a multipart create answered 302 is refused; a 303 is followed", h21_multipart_302);
  }
  printf("binary: hardening ran %d case(s), %d failed\n", HARD_RAN, HARD_FAILED);
  CHECK(0 < HARD_RAN && 0 == HARD_FAILED, "every hardening case passes");

  if (NULL != READ0) {
    if (has("stream")) {
      wire("H23: a body closed early under a slow reader fails the call, never the process", h23_cut);
      wire("H30: the idle limit times the network, not a reader that waits", h30_idle_reader);
    }
    if (has("fs")) wire("H23: a body closed early fails a save and leaves nothing behind", h23_cut_save);
    wire("H28: a suffix range is answered whole, or refused", h28_suffix);
  }
  if (NULL != PART0) {
    wire("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", h34_multipart);
  }
  if (NULL != WRITE0) {
    wire("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or "
      "fails", h34_raw);
  }
  printf("binary: transport ran %d case(s), %d failed\n", WIRE_RAN, WIRE_FAILED);
  CHECK(0 < WIRE_RAN && 0 == WIRE_FAILED, "every transport case passes");
  CHECK(0 < STORE_RAN && 0 == STORE_FAILED, "every store case passes");

  printf("binary: ran %d case(s), %d failed\n", RAN, FAILED);
  CHECK(0 < RAN, "this SDK has a binary slot to drive");
  CHECK(0 == FAILED, "every case passes");
  TEST_SUMMARY("binary");
}

#endif
