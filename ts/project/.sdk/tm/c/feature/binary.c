// Moves an entity's bytes through its binary handle (mirrors
// tm/ts/src/feature/binary/BinaryFeature.ts): ranges, conditional requests,
// verified downloads into memory or a plugin's sink, uploads from any
// source, progress and cancellation. Each call is one run of the entity's
// own operation. The runtime is synchronous: a reader is a function pulled
// chunk by chunk, and cancellation is ctrl.signal, checked between chunks.

#include "scope.h"
#include "binary/BinaryFeature.h"
#include "ascii.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PROGRESS_INTERVAL 100
#define CHUNK 65536

int64_t (*binary_file_write)(int fd, const uint8_t* buf, size_t len, int64_t at) = NULL;
int (*binary_file_truncate)(int fd, int64_t len) = NULL;
int (*binary_file_sync)(int fd) = NULL;
int (*binary_file_close)(int fd) = NULL;

typedef enum { MODE_MEMORY, MODE_SINK, MODE_DEFER } ReadMode;

typedef struct {
  Entity* entity;
  char* slot;
  BinaryInfo info;
} InfoEntry;

typedef struct {
  Entity* entity;
  char* slot;
  BinaryResumeToken* token;
} TokenEntry;

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* options;
  const BinaryPlugin* stream;
  const BinaryPlugin* fs;
  const BinaryPlugin* digest;
  const BinaryPlugin* resume;
  const BinaryPlugin* session_tus;
  const BinaryPlugin* session_rufh;
  BinaryApi api;
  InfoEntry* infos;
  size_t ninfo;
  TokenEntry* tokens;
  size_t ntoken;
} BinaryFeature;

typedef BinaryExpect Expect;


typedef struct Call Call;

// A download's body, counted and hashed as it passes; its last read fails
// when the count or the digest is not what the answer declared.
typedef struct {
  Call* call;
  Context* ctx;
  Response* response;
  Expect expect;
  BinaryHasher hasher;
  bool hashing;
  bool done;
} Verified;

// One handle call: the transfer record and how its body is taken.
struct Call {
  BinaryFeature* f;
  // The handle's call, copied: a stream() reader outlives the handle's.
  BinaryCall own;
  BinaryCall* hcall;
  BinaryTransfer t;
  ReadMode mode;
  voxgig_value* progress;
  int64_t last_tick;
  // A memory read's bytes, owned until handed to the caller.
  uint8_t* bytes;
  size_t nbytes;
  size_t cap;
  // A sink read's destination.
  BinarySinkFn sinkfn;
  void* user;
  const char* path;
  const char* dir;
  voxgig_value* opts;
  // A deferred read's body, for stream(), and its operation's memory.
  Verified* deferred;
  v_scope* memory;
  // A save() continuing a token: the partial checked before the request,
  // which its sink takes, and the token's copy.
  BinaryKept* kept;
  BinaryResumeToken* resume;
};

struct BinaryReadStream {
  Call* call;
  Verified* v;
  bool taken;
  v_scope* memory;
};

static PNError* err_of(Context* ctx, const char* code, const char* msg) {
  return context_make_error(ctx, code, msg);
}

// ---- names and fields --------------------------------------------------------

static bool reserved_stem(const char* base) {
  static const char* const STEMS[] = { "con", "prn", "aux", "nul", NULL };
  size_t stem = strcspn(base, ".");
  for (const char* const* s = STEMS; *s; s++) {
    if (3 == stem && 0 == ascii_ncasecmp(base, *s, 3)) return true;
  }
  return 4 == stem && (0 == ascii_ncasecmp(base, "com", 3) || 0 == ascii_ncasecmp(base, "lpt", 3)) &&
    ascii_digit((unsigned char)base[3]);
}

// One UTF-8 character at s: its code point and length, or a length of 0
// where the bytes are not UTF-8.
static size_t utf8_at(const unsigned char* s, size_t n, uint32_t* cp) {
  if (0 == n) return 0;
  unsigned char c = s[0];
  size_t len = c < 0x80 ? 1 : 0xC2 <= c && c < 0xE0 ? 2 : 0xE0 <= c && c < 0xF0 ? 3 :
    0xF0 <= c && c < 0xF5 ? 4 : 0;
  if (0 == len || n < len) return 0;
  uint32_t v = 1 == len ? c : 2 == len ? c & 0x1F : 3 == len ? c & 0x0F : c & 0x07;
  for (size_t i = 1; i < len; i++) {
    if (0x80 != (s[i] & 0xC0)) return 0;
    v = (v << 6) | (s[i] & 0x3F);
  }
  if ((3 == len && (v < 0x800 || (0xD800 <= v && v <= 0xDFFF))) || (4 == len && (v < 0x10000 ||
      0x10FFFF < v))) {
    return 0;
  }
  *cp = v;
  return len;
}

// Unicode format characters (category Cf), the bidirectional and
// zero-width ones among them.
static bool format_char(uint32_t c) {
  return 0xAD == c || (0x600 <= c && c <= 0x605) || 0x61C == c || 0x6DD == c || 0x70F == c ||
    (0x890 <= c && c <= 0x891) || 0x8E2 == c || 0x180E == c || (0x200B <= c && c <= 0x200F) ||
    (0x202A <= c && c <= 0x202E) || (0x2060 <= c && c <= 0x2064) ||
    (0x2066 <= c && c <= 0x206F) || 0xFEFF == c || (0xFFF9 <= c && c <= 0xFFFB) ||
    0x110BD == c || 0x110CD == c || (0x13430 <= c && c <= 0x1343F) ||
    (0x1BCA0 <= c && c <= 0x1BCA3) || (0x1D173 <= c && c <= 0x1D17A) || 0xE0001 == c ||
    (0xE0020 <= c && c <= 0xE007F);
}

static bool unsafe_char(uint32_t c) {
  return c < 0x20 || (0x7F <= c && c <= 0x9F) || 0x2028 == c || 0x2029 == c || format_char(c) ||
    (c < 0x80 && NULL != strchr(":*?\"<>|", (int)c));
}

static bool space_char(uint32_t c) {
  return (0x09 <= c && c <= 0x0D) || 0x20 == c || 0x85 == c || 0xA0 == c || 0x1680 == c ||
    (0x2000 <= c && c <= 0x200A) || 0x2028 == c || 0x2029 == c || 0x202F == c || 0x205F == c ||
    0x3000 == c || 0xFEFF == c;
}

// The name a server gives a file, made safe to join to a directory: its base
// name, without control, format or reserved characters, never a dotfile, `.`
// or `..`, cut to 255 bytes at a character. Into out (256 bytes); false when
// nothing usable is left.
static bool safe_name(const char* name, char* out) {
  if (NULL == name) return false;
  const char* base = name;
  for (const char* p = name; *p; p++) {
    if ('/' == *p || '\\' == *p) base = p + 1;
  }
  char buf[1024];
  size_t n = 0;
  const unsigned char* p = (const unsigned char*)base;
  size_t left = strlen(base);
  while (0 < left && n + 5 < sizeof(buf)) {
    uint32_t cp = 0;
    size_t len = utf8_at(p, left, &cp);
    if (0 == len) {
      buf[n++] = (char)*p;
      p++;
      left--;
      continue;
    }
    if (!unsafe_char(cp)) {
      memcpy(buf + n, p, len);
      n += len;
    }
    p += len;
    left -= len;
  }
  buf[n] = '\0';
  size_t lead = 0;
  while ('.' == buf[lead]) lead++;
  memmove(buf, buf + lead, n - lead + 1);
  n -= lead;
  while (0 < n && ('.' == buf[n - 1] || ' ' == buf[n - 1])) n--;
  buf[n] = '\0';
  bool content = false;
  p = (const unsigned char*)buf;
  left = n;
  while (0 < left && !content) {
    uint32_t cp = 0;
    size_t len = utf8_at(p, left, &cp);
    if (0 == len) {
      content = true;
      break;
    }
    if ('.' != cp && !space_char(cp)) content = true;
    p += len;
    left -= len;
  }
  if (!content) return false;
  char safe[1100];
  snprintf(safe, sizeof(safe), "%s%s", reserved_stem(buf) ? "_" : "", buf);
  size_t len = transfer_cut_utf8(safe, 255);
  memcpy(out, safe, len);
  out[len] = '\0';
  return true;
}

static int hexv(char c) {
  return '0' <= c && c <= '9' ? c - '0' : 'a' <= c && c <= 'f' ? c - 'a' + 10 :
    'A' <= c && c <= 'F' ? c - 'A' + 10 : -1;
}

// One parameter of a Content-Disposition header, by name (any case): each
// value a token or a quoted string, so a quoted value never holds a
// parameter. The first of a repeated name counts. Into out; false if absent.
static bool disposition_param(const char* header, const char* want, char* out, size_t cap) {
  const char* at = strchr(header, ';');
  while (NULL != at) {
    const char* eq = strchr(at + 1, '=');
    const char* semi = strchr(at + 1, ';');
    if (NULL == eq) break;
    if (NULL != semi && semi < eq) {
      at = semi;
      continue;
    }
    const char* ns = at + 1;
    while (ns < eq && ascii_space((unsigned char)*ns)) ns++;
    const char* ne = eq;
    while (ne > ns && ascii_space((unsigned char)ne[-1])) ne--;
    const char* i = eq + 1;
    while (' ' == *i || '\t' == *i) i++;
    size_t n = 0;
    if ('"' == *i) {
      for (i++; *i && '"' != *i; i++) {
        if ('\\' == *i && i[1]) i++;
        if (n + 1 < cap) out[n++] = *i;
      }
      at = strchr(i, ';');
    } else {
      const char* end = strchr(i, ';');
      size_t len = NULL == end ? strlen(i) : (size_t)(end - i);
      while (0 < len && ascii_space((unsigned char)i[len - 1])) len--;
      for (size_t k = 0; k < len && n + 1 < cap; k++) out[n++] = i[k];
      at = end;
    }
    out[n] = '\0';
    if ((size_t)(ne - ns) == strlen(want) && 0 == ascii_ncasecmp(ns, want, strlen(want))) return true;
  }
  return false;
}

// `utf-8''<percent-encoded>`, decoded strictly: false for another charset, a
// bad escape or bytes that are not UTF-8.
static bool extended_value(const char* value, char* out, size_t cap) {
  if (0 != ascii_ncasecmp(value, "utf-8'", 6)) return false;
  const char* q = strchr(value + 6, '\'');
  if (NULL == q) return false;
  size_t n = 0;
  for (const char* p = q + 1; *p; p++) {
    if (n + 1 >= cap) return false;
    if ('%' == *p) {
      if (hexv(p[1]) < 0 || hexv(p[2]) < 0) return false;
      out[n++] = (char)(hexv(p[1]) * 16 + hexv(p[2]));
      p += 2;
    } else {
      out[n++] = *p;
    }
  }
  out[n] = '\0';
  const unsigned char* u = (const unsigned char*)out;
  for (size_t left = n; 0 < left;) {
    uint32_t cp;
    size_t len = utf8_at(u, left, &cp);
    if (0 == len) return false;
    u += len;
    left -= len;
  }
  return true;
}

// RFC 6266: an extended `filename*` wins over a plain `filename`.
static bool disposition_name(const char* header, char* out) {
  char value[1024];
  char decoded[1024];
  if (disposition_param(header, "filename*", value, sizeof(value)) &&
      extended_value(value, decoded, sizeof(decoded))) {
    return safe_name(decoded, out);
  }
  return disposition_param(header, "filename", value, sizeof(value)) && safe_name(value, out);
}

// strndup is not in every C library (mingw has none).
static char* copy_n(const char* s, size_t n) {
  size_t len = 0;
  while (len < n && '\0' != s[len]) len++;
  char* out = (char*)malloc(len + 1);
  memcpy(out, s, len);
  out[len] = '\0';
  return out;
}

// A digest value as the field writes it: `:<base64, padded>:`.
static bool digest_value(const char* v, size_t n) {
  if (n < 2 || ':' != v[0] || ':' != v[n - 1]) return false;
  const char* b = v + 1;
  size_t m = n - 2;
  if (0 == m || 0 != m % 4) return false;
  for (size_t i = 0; i < m; i++) {
    char c = b[i];
    bool alpha = ascii_alnum((unsigned char)c) || '+' == c || '/' == c;
    bool pad = '=' == c && (i == m - 1 || (i == m - 2 && '=' == b[m - 1]));
    if (!alpha && !pad) return false;
  }
  return true;
}

// Digest fields: the strongest SHA-2 digest offered, if any. An offered
// SHA-2 value that is not `:<base64>:` fails closed: *invalid names its
// algorithm. The last of a repeated key counts.
static bool offered_digest(const char* header, char* algorithm, char** value, bool* invalid) {
  char v256[256] = "", v512[256] = "";
  bool has256 = false, has512 = false;
  *invalid = false;
  const char* p = header;
  while (*p) {
    size_t len = strcspn(p, ",");
    const char* eq = memchr(p, '=', len);
    if (NULL != eq) {
      const char* s = p;
      while (s < eq && ascii_space((unsigned char)*s)) s++;
      const char* ne = eq;
      while (ne > s && ascii_space((unsigned char)ne[-1])) ne--;
      const char* v = eq + 1;
      const char* ve = p + len;
      while (v < ve && ascii_space((unsigned char)*v)) v++;
      while (ve > v && ascii_space((unsigned char)ve[-1])) ve--;
      size_t vl = (size_t)(ve - v);
      if (vl >= sizeof(v256)) vl = sizeof(v256) - 1;
      if (7 == ne - s && 0 == ascii_ncasecmp(s, "sha-512", 7)) {
        snprintf(v512, sizeof(v512), "%.*s", (int)vl, v);
        has512 = true;
      } else if (7 == ne - s && 0 == ascii_ncasecmp(s, "sha-256", 7)) {
        snprintf(v256, sizeof(v256), "%.*s", (int)vl, v);
        has256 = true;
      }
    }
    p += len;
    if (',' == *p) p++;
  }
  const char* alg = has512 ? "sha-512" : has256 ? "sha-256" : NULL;
  if (NULL == alg) return false;
  if (has512 && !digest_value(v512, strlen(v512))) alg = "sha-512";
  else if (has256 && !digest_value(v256, strlen(v256))) alg = "sha-256";
  else {
    const char* v = has512 ? v512 : v256;
    strcpy(algorithm, alg);
    *value = copy_n(v + 1, strlen(v) - 2);
    return true;
  }
  strcpy(algorithm, alg);
  *value = NULL;
  *invalid = true;
  return true;
}

static void range_text(const BinaryTransfer* t, char* out, size_t cap) {
  if (0 < t->last) snprintf(out, cap, "bytes=-%lld", (long long)t->last);
  else snprintf(out, cap, "bytes=%lld-%lld", (long long)t->start,
                (long long)(t->start + t->length - 1));
}

static bool whole(voxgig_value* v, int64_t min, int64_t* out) {
  if (voxgig_is_int(v)) *out = voxgig_as_int(v);
  else if (voxgig_is_double(v) && voxgig_as_double(v) == (double)(int64_t)voxgig_as_double(v) &&
           voxgig_as_double(v) < 9007199254740992.0 && -9007199254740992.0 < voxgig_as_double(v)) {
    *out = (int64_t)voxgig_as_double(v);
  } else return false;
  return min <= *out;
}

static bool absent(voxgig_value* v) {
  return NULL == v || v_is_noval(v) || v_is_null(v);
}

// { start, length } or { last }, in whole bytes.
static bool read_range(voxgig_value* range, BinaryTransfer* t) {
  if (!voxgig_is_map(range)) return false;
  voxgig_value* last = getp(range, "last");
  voxgig_value* start = getp(range, "start");
  voxgig_value* length = getp(range, "length");
  if (!absent(last)) {
    return absent(start) && absent(length) && whole(last, 1, &t->last);
  }
  t->last = 0;
  return whole(start, 0, &t->start) && whole(length, 1, &t->length) &&
    t->start <= 9007199254740991LL - t->length + 1;
}

// ---- headers -----------------------------------------------------------------

static void header_set(voxgig_value* headers, const char* name, const char* value) {
  voxgig_map* hm = voxgig_as_map(headers);
  for (size_t j = hm->len; j > 0; j--) {
    if (0 == ascii_casecmp(hm->entries[j - 1].key, name)) {
      voxgig_value* dk = voxgig_new_string(hm->entries[j - 1].key);
      voxgig_delprop(headers, dk);
    }
  }
  setp(headers, name, v_str(value));
}

// ---- options -----------------------------------------------------------------

static bool option_on(BinaryFeature* f, const char* key) {
  return fopt_bool(f->options, key, true);
}

static PNError* denied(Context* ctx, const char* way) {
  return err_of(ctx, "binary_denied", 0 == strcmp(way, "read")
    ? "This SDK's binary feature is set not to download bytes (option read: false)."
    : "This SDK's binary feature is set not to upload bytes (option write: false).");
}

static Context* ent_ctx(BinaryCall* call) {
  ProjectNameSDK* client = call->entity->vt->client(call->entity);
  return client->rootctx;
}

static PNError* plugin_missing(BinaryCall* call, const char* name, const char* what) {
  char msg[192];
  snprintf(msg, sizeof(msg), "%s needs the binary feature's %s plugin, which this SDK does "
    "not have active.", what, name);
  return err_of(ent_ctx(call), "binary_feature_inactive", msg);
}

// ---- progress and the record -------------------------------------------------

static void tick(BinaryTransfer* t, bool final) {
  Call* c = (Call*)t->feature;
  if (NULL == c || !voxgig_is_func(c->progress)) return;
  int64_t now = now_ms();
  if (!final && now - c->last_tick < PROGRESS_INTERVAL) return;
  c->last_tick = now;
  v_scope* step = scope_step();
  voxgig_value* p = cmap(6,
    "slot", v_str(t->slot),
    "direction", v_str(t->direction),
    "count", v_int(t->count),
    "total", 0 <= t->total ? v_int(t->total) : voxgig_new_undef(),
    "attempt", v_int(t->attempt),
    "restarted", v_bool(0 <= t->restarted ? 1 == t->restarted : 1 < t->attempt));
  call_vfn(c->progress, p);
  scope_close(step);
}

static void record(BinaryFeature* f, Entity* e, const char* slot, const BinaryTransfer* t) {
  if (!t->has_info) return;
  for (size_t i = 0; i < f->ninfo; i++) {
    if (f->infos[i].entity == e && 0 == strcmp(f->infos[i].slot, slot)) {
      f->infos[i].info = t->info;
      return;
    }
  }
  f->infos = (InfoEntry*)realloc(f->infos, (f->ninfo + 1) * sizeof(InfoEntry));
  f->infos[f->ninfo].entity = e;
  f->infos[f->ninfo].slot = strdup(slot);
  f->infos[f->ninfo].info = t->info;
  f->ninfo++;
}

static TokenEntry* token_cell(BinaryFeature* f, Entity* e, const char* slot) {
  for (size_t i = 0; i < f->ntoken; i++) {
    if (f->tokens[i].entity == e && 0 == strcmp(f->tokens[i].slot, slot)) return &f->tokens[i];
  }
  f->tokens = (TokenEntry*)realloc(f->tokens, (f->ntoken + 1) * sizeof(TokenEntry));
  TokenEntry* cell = &f->tokens[f->ntoken++];
  cell->entity = e;
  cell->slot = strdup(slot);
  cell->token = NULL;
  return cell;
}

// The slot's last kept partial, a convenience: the call that kept it also
// has it on its error.
static void keep_token(void* call, BinaryResumeToken* token) {
  Call* c = (Call*)call;
  TokenEntry* cell = token_cell(c->f, c->hcall->entity, c->hcall->slot);
  binary_resume_token_free(cell->token);
  cell->token = token;
}

// A call forgets the slot's token only when it is that call's own partial.
static void drop_token(void* call, const char* part) {
  Call* c = (Call*)call;
  TokenEntry* cell = token_cell(c->f, c->hcall->entity, c->hcall->slot);
  if (NULL != cell->token && NULL != part && NULL != cell->token->part &&
      0 == strcmp(cell->token->part, part)) {
    binary_resume_token_free(cell->token);
    cell->token = NULL;
  }
}

static BinaryResumeToken* token_of(void* feature, Entity* e, const char* slot) {
  BinaryFeature* f = (BinaryFeature*)feature;
  for (size_t i = 0; i < f->ntoken; i++) {
    if (f->tokens[i].entity == e && 0 == strcmp(f->tokens[i].slot, slot)) {
      return binary_resume_token_copy(f->tokens[i].token);
    }
  }
  return NULL;
}

static bool info_of(void* feature, Entity* e, const char* slot, BinaryInfo* out) {
  BinaryFeature* f = (BinaryFeature*)feature;
  for (size_t i = 0; i < f->ninfo; i++) {
    if (f->infos[i].entity == e && 0 == strcmp(f->infos[i].slot, slot)) {
      *out = f->infos[i].info;
      return true;
    }
  }
  return false;
}

// The record is written before the last report, which may read info().
static void finish(Call* c) {
  record(c->f, c->hcall->entity, c->hcall->slot, &c->t);
  tick(&c->t, true);
}

// A body from memory went in one attempt, whole.
static void sent(BinaryTransfer* t) {
  if (0 == t->attempt) {
    t->attempt = 1;
    t->count = t->total < 0 ? 0 : t->total;
  }
}

// ---- the call ------------------------------------------------------------------

static void call_free(void* ptr) {
  Call* c = (Call*)ptr;
  if (NULL != c->kept) c->f->fs->release(c->kept);
  binary_resume_token_free(c->resume);
  free(c->bytes);
  free((char*)c->own.slot);
  free(c);
}

static Call* call_new(BinaryFeature* f, BinaryCall* hcall, voxgig_value* opts, voxgig_value* ctrl) {
  Call* c = (Call*)v_defer(calloc(1, sizeof(Call)), call_free);
  c->f = f;
  c->own = *hcall;
  c->own.slot = strdup(hcall->slot);
  c->hcall = &c->own;
  c->opts = opts;
  c->t.slot = c->own.slot;
  c->t.direction = hcall->direction;
  c->t.total = -1;
  c->t.feature = c;
  c->t.tick = tick;
  c->t.restarted = -1;
  c->last_tick = -PROGRESS_INTERVAL;
  c->t.if_match = get_str(opts, "ifMatch");
  c->t.if_none_match = get_str(opts, "ifNoneMatch");
  voxgig_value* progress = getp(ctrl, "progress");
  c->progress = voxgig_is_func(progress) ? progress : voxgig_new_undef();
  return c;
}

// The caller's ctrl, copied, with the transfer record: the caller's map
// gains no key.
static voxgig_value* run_ctrl(voxgig_value* ctrl, BinaryTransfer* t) {
  voxgig_value* out = voxgig_new_map();
  if (voxgig_is_map(ctrl)) {
    voxgig_map* m = voxgig_as_map(ctrl);
    for (size_t i = 0; i < m->len; i++) {
      setp(out, m->entries[i].key, m->entries[i].value);
    }
  }
  setp(out, "transfer", binary_transfer_value(t));
  return out;
}

static void run_op(BinaryCall* hcall, voxgig_value* data, BinaryField* body, voxgig_value* ctrl,
                   PNError** err) {
  Entity* e = hcall->entity;
  const char* op = hcall->op;
  size_t n = NULL == body ? 0 : 1;
  PNError* failed = NULL;
  if (0 == strcmp(op, "load")) e->vt->load(e, data, ctrl, &failed);
  else if (0 == strcmp(op, "update")) entity_update_with(e, data, body, n, ctrl, &failed);
  else if (0 == strcmp(op, "patch")) entity_patch_with(e, data, body, n, ctrl, &failed);
  else entity_create_with(e, data, body, n, ctrl, &failed);
  *err = pn_error_own(failed);
}

// ---- the checks on an answer -------------------------------------------------

// The checks an answer must pass before a byte of it is taken, and what its
// body must then add up to.
static PNError* expect_of(Call* c, Context* ctx, Response* response, Expect* out) {
  BinaryFeature* f = c->f;
  BinaryTransfer* t = &c->t;
  voxgig_value* headers = response->headers;
  memset(out, 0, sizeof(*out));
  out->length = -1;
  out->cap = -1;
  memset(&t->info, 0, sizeof(t->info));
  t->info.size = -1;
  t->info.total = -1;
  t->info.status = response->status;
  t->status = response->status;
  t->has_info = true;

  // Only a 200, or a 206 to a range, carries the file; any other answer is
  // its status's error, before a sink exists.
  if (200 != response->status && 206 != response->status) {
    char msg[192];
    snprintf(msg, sizeof(msg), "request: %lld: %s", (long long)response->status,
      NULL == response->status_text ? "" : response->status_text);
    PNError* err = err_of(ctx, "request_status", msg);
    err->status = (int)response->status;
    return err;
  }

  PNError* err = transfer_answered_file(ctx, headers, option_on(f, "identity"), t->info.type,
    sizeof(t->info.type));
  if (NULL != err) return err;
  char coding[128];
  transfer_content_coding(headers, coding, sizeof(coding));
  bool encoded = '\0' != coding[0];
  out->coded = encoded;
  snprintf(t->info.etag, sizeof(t->info.etag), "%s", response_header(headers, "etag"));
  disposition_name(response_header(headers, "content-disposition"), t->info.name);

  int64_t declared = -1;
  if (!encoded && TRANSFER_INT_UNFIT == transfer_header_integer(headers, "content-length",
      &declared)) {
    return err_of(ctx, "binary_too_large", "response: body declares a length that does not fit "
      "a safe integer");
  }
  int64_t length = declared;

  if (206 == response->status) {
    char cr[128];
    const char* raw = response_header(headers, "content-range");
    while (ascii_space((unsigned char)*raw)) raw++;
    snprintf(cr, sizeof(cr), "%s", raw);
    size_t n = strlen(cr);
    while (0 < n && ascii_space((unsigned char)cr[n - 1])) cr[--n] = '\0';
    TransferRange answered;
    if (!transfer_content_range(cr, &answered) || !transfer_range_answered(t, &answered)) {
      char msg[192];
      char rt[64];
      if (NULL != t->resume_from) {
        return err_of(ctx, "binary_resume_invalid", "The resume token does not fit this download: "
          "the server answered a range other than the rest of the file.");
      }
      if (t->ranged) {
        range_text(t, rt, sizeof(rt));
        snprintf(msg, sizeof(msg), "The server answered a range other than the one asked for "
          "(%s).", rt + 6);
      } else {
        snprintf(msg, sizeof(msg), "The server answered part of a file where the whole was "
          "asked for.");
      }
      return err_of(ctx, "binary_truncated", msg);
    }
    length = answered.last - answered.first + 1;
    t->info.ranged = true;
    t->info.start = answered.first;
    t->info.end = answered.last;
    t->info.total = answered.total;
    if (0 <= answered.total) t->info.size = answered.total;
  } else if (t->ranged && !t->accept_whole) {
    return err_of(ctx, "binary_range_ignored", "The server answered the whole file where a "
      "range was asked for; pass acceptWhole: true to take it.");
  } else if (0 <= declared) {
    t->info.size = declared;
  }

  t->total = length;

  bool memory = MODE_MEMORY == c->mode;
  int64_t max = (int64_t)binary_max_buffer(ctx);
  if (memory && 0 <= length && length > max) {
    char msg[320];
    snprintf(msg, sizeof(msg), "response: body of %lld bytes exceeds %s (%lld bytes)",
      (long long)length, option_path("limit.buffer"), (long long)max);
    return err_of(ctx, "binary_too_large", msg);
  }

  char algorithm[16] = "";
  char* value = NULL;
  bool invalid = false;
  bool offered = offered_digest(response_header(headers, "content-digest"), algorithm, &value,
    &invalid) || (206 != response->status &&
    offered_digest(response_header(headers, "repr-digest"), algorithm, &value, &invalid));
  // Both digest fields cover the coded bytes (RFC 9530), and a coded answer
  // reaches the SDK decoded: neither can be compared.
  bool digest = offered && !encoded;
  if (digest && invalid) {
    char msg[96];
    snprintf(msg, sizeof(msg), "The server's %s digest is not a base64 value.", algorithm);
    return err_of(ctx, "binary_digest_mismatch", msg);
  }
  bool require = fopt_bool(f->options, "requireDigest", false);
  // A resume's partial answer: the plugin asks for a digest of the whole file.
  bool resuming = 206 == response->status && NULL != t->resume_from;
  if (!digest && require && !resuming) {
    free(value);
    char* option = feature_path("binary", "requireDigest");
    char msg[320];
    snprintf(msg, sizeof(msg), encoded
      ? "The server answered a coded file, whose digest cannot be verified, and this SDK "
        "requires one (option %s)."
      : "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option "
        "%s).", option);
    free(option);
    return err_of(ctx, "binary_digest_required", msg);
  }
  if (encoded && offered && !invalid) {
    snprintf(t->info.digest, sizeof(t->info.digest), "%s", algorithm);
    snprintf(t->info.digest_reason, sizeof(t->info.digest_reason), "coded");
  }
  if (digest) {
    if (NULL == f->digest && require) {
      free(value);
      return err_of(ctx, "binary_feature_inactive", "A digest cannot be verified without the "
        "binary feature's digest plugin, which this SDK does not have active.");
    }
    snprintf(t->info.digest, sizeof(t->info.digest), "%s", algorithm);
    t->info.verified = false;
  }

  out->length = length;
  out->cap = memory ? max : length < 0
    ? transfer_numeric_option(getp(f->options, "maxBytes"), 1073741824, 0) : -1;
  // Where a caller sets the cap, kept for the process like the option table.
  static char* _Atomic max_bytes = NULL;
  if (NULL == max_bytes) max_bytes = feature_path("binary", "maxBytes");
  out->cap_name = memory ? option_path("limit.buffer") : max_bytes;
  if (digest && NULL != f->digest) {
    snprintf(out->algorithm, sizeof(out->algorithm), "%s", algorithm);
    out->value = value;
  } else {
    free(value);
  }
  return NULL;
}

// ---- the verified body ---------------------------------------------------------

static void verified_free(void* ptr) {
  Verified* v = (Verified*)ptr;
  if (v->hashing) free(v->hasher.finish(v->hasher.state));
  free(v->expect.value);
  free(v);
}

static Verified* verified_new(Call* c, Context* ctx, Response* response, Expect* expect) {
  Verified* v = (Verified*)v_defer(calloc(1, sizeof(Verified)), verified_free);
  v->call = c;
  v->ctx = ctx;
  v->response = response;
  v->expect = *expect;
  if ('\0' != expect->algorithm[0]) {
    v->hashing = c->f->digest->hasher(expect->algorithm, &v->hasher);
  }
  c->t.attempt += 1;
  c->t.count = 0;
  return v;
}

static size_t verified_read(Verified* v, uint8_t* buf, size_t n, PNError** err) {
  *err = NULL;
  if (v->done) return 0;
  BinaryTransfer* t = &v->call->t;
  if (binary_aborted(v->ctx)) {
    *err = err_of(v->ctx, "request_aborted", "request aborted");
    return 0;
  }
  size_t got = response_body_read(v->response, buf, n, err);
  if (NULL != *err) {
    *err = transfer_body_failure(v->ctx, *err, t->count, v->expect.length);
    return 0;
  }
  if (0 < got) {
    t->count += (int64_t)got;
    char msg[192];
    *err = transfer_length_failure(v->ctx, t->count, v->expect.length, false);
    if (NULL != *err) return 0;
    if (0 <= v->expect.cap && v->expect.cap < t->count) {
      snprintf(msg, sizeof(msg), "response: body is longer than %s (%lld bytes)",
        v->expect.cap_name, (long long)v->expect.cap);
      *err = err_of(v->ctx, "binary_too_large", msg);
      return 0;
    }
    if (v->hashing) v->hasher.update(v->hasher.state, buf, got);
    tick(t, false);
    return got;
  }

  v->done = true;
  *err = transfer_length_failure(v->ctx, t->count, v->expect.length, true);
  if (NULL != *err) return 0;
  if (v->hashing) {
    char* digest = v->hasher.finish(v->hasher.state);
    v->hashing = false;
    bool same = 0 == strcmp(digest, v->expect.value);
    free(digest);
    if (!same) {
      char msg[96];
      snprintf(msg, sizeof(msg), "The file does not match its %s digest.", v->expect.algorithm);
      *err = err_of(v->ctx, "binary_digest_mismatch", msg);
      return 0;
    }
    t->info.verified = true;
  }
  return 0;
}

// ---- sinks ---------------------------------------------------------------------

static PNError* memory_write(void* state, const uint8_t* chunk, size_t len) {
  Call* c = (Call*)state;
  if (c->cap < c->nbytes + len) {
    c->cap = 2 * (c->nbytes + len);
    c->bytes = (uint8_t*)realloc(c->bytes, c->cap);
  }
  memcpy(c->bytes + c->nbytes, chunk, len);
  c->nbytes += len;
  return NULL;
}

static PNError* memory_commit(void* state) {
  (void)state;
  return NULL;
}

static void memory_abort(void* state) {
  Call* c = (Call*)state;
  free(c->bytes);
  c->bytes = NULL;
  c->nbytes = 0;
}

typedef struct {
  Call* call;
  Context* ctx;
} CallbackSink;

static PNError* callback_write(void* state, const uint8_t* chunk, size_t len) {
  CallbackSink* s = (CallbackSink*)state;
  v_window* w = window_open();
  int refused = s->call->sinkfn(s->call->user, chunk, len);
  window_close(w);
  return 0 == refused ? NULL : err_of(s->ctx, "request_aborted", "request aborted");
}

static PNError* callback_commit(void* state) {
  free(state);
  return NULL;
}

static void callback_abort(void* state) {
  free(state);
}

static PNError* make_sink(Call* c, Context* ctx, BinarySink* out) {
  if (MODE_MEMORY == c->mode) {
    out->state = c;
    out->write = memory_write;
    out->commit = memory_commit;
    out->abort = memory_abort;
    return NULL;
  }
  if (NULL != c->sinkfn) {
    CallbackSink* s = (CallbackSink*)calloc(1, sizeof(CallbackSink));
    s->call = c;
    s->ctx = ctx;
    out->state = s;
    out->write = callback_write;
    out->commit = callback_commit;
    out->abort = callback_abort;
    return NULL;
  }
  const BinaryPlugin* fs = c->f->fs;
  bool overwrite = fopt_bool(c->opts, "overwrite", false);
  if (NULL != c->dir) {
    char name[256];
    const char* chosen = c->t.info.name;
    // A name the server gives never replaces a file, whatever overwrite says.
    bool served = '\0' != chosen[0];
    if (!served) {
      chosen = safe_name(get_str(c->opts, "name"), name) ? name : NULL;
    }
    if (NULL == chosen) {
      return err_of(ctx, "binary_path_refused", "The server gave no usable file name, and "
        "saveInto() was given none in its name option.");
    }
    bool replace = overwrite && !served;
    PNError* err = NULL;
    char* inside = fs->inside(ctx, c->dir, chosen, &err);
    if (NULL != err) return err;
    char* file = fs->target(ctx, inside, replace, &err);
    free(inside);
    if (NULL == err) {
      err = fs->sink(ctx, file, replace, NULL, out);
      free(file);
    }
    if (NULL != err && served && 0 == strcmp(err->code, "binary_exists")) {
      char msg[512];
      snprintf(msg, sizeof(msg), "The server named the file \"%s\", and a file of that name "
        "exists: a name the server gives never replaces a file.", chosen);
      err = err_of(ctx, "binary_exists", msg);
    }
    return err;
  }
  return fs->sink(ctx, c->path, overwrite, c->kept, out);
}

// ---- what the resume plugin is handed ------------------------------------------

static PNError* env_expect(void* call, Context* ctx, Response* response, BinaryExpect* out) {
  return expect_of((Call*)call, ctx, response, out);
}

static bool env_hasher(void* call, const char* algorithm, BinaryHasher* out) {
  const BinaryPlugin* digest = ((Call*)call)->f->digest;
  return NULL != digest && digest->hasher(algorithm, out);
}

// The feature's copy of a download, called by the raw reader.
static PNError* receive(BinaryTransfer* t, Context* ctx, Response* response) {
  Call* c = (Call*)t->feature;
  ctx->result->body = voxgig_new_undef();
  Expect expect;
  PNError* err = expect_of(c, ctx, response, &expect);
  if (NULL != err) {
    response_body_cancel(response);
    return err;
  }

  if (MODE_DEFER == c->mode) {
    c->deferred = verified_new(c, ctx, response, &expect);
    scope_leave(&c->memory);
    return NULL;
  }

  BinarySink sink;
  memset(&sink, 0, sizeof(sink));
  err = make_sink(c, ctx, &sink);
  if (NULL != err) {
    free(expect.value);
    response_body_cancel(response);
    return err;
  }

  // A sink that can be kept is resumed through, where the plugin is.
  if (NULL != c->f->resume && NULL != sink.keep) {
    Entity* e = c->hcall->entity;
    char* match = binary_match_json(v_own(e->vt->matchv(e, NULL)));
    BinaryResumeEnv env = {
      c, e->vt->get_name(e), match, c->f->options, NULL != c->f->digest,
      env_expect, offered_digest, env_hasher, keep_token, drop_token,
    };
    err = c->f->resume->receive(&env, ctx, response, &c->t, &expect, &sink);
    free(match);
    free(expect.value);
    return err;
  }

  Verified* v = verified_new(c, ctx, response, &expect);

  uint8_t* buf = (uint8_t*)malloc(CHUNK);
  for (;;) {
    size_t got = verified_read(v, buf, CHUNK, &err);
    if (NULL == err && 0 < got) err = sink.write(sink.state, buf, got);
    if (NULL != err || 0 == got) break;
  }
  free(buf);
  if (NULL == err) err = sink.commit(sink.state);
  else {
    sink.abort(sink.state);
    response_body_cancel(response);
  }
  return err;
}

// ---- reads ---------------------------------------------------------------------

static PNError* allowed(BinaryFeature* f, BinaryCall* hcall) {
  return option_on(f, hcall->direction) ? NULL : denied(ent_ctx(hcall), hcall->direction);
}

static Call* read_call(BinaryFeature* f, BinaryCall* hcall, voxgig_value* opts,
                       voxgig_value* ctrl, ReadMode mode, PNError** err) {
  *err = allowed(f, hcall);
  if (NULL != *err) return NULL;
  voxgig_value* range = getp(opts, "range");
  Call* c = call_new(f, hcall, opts, ctrl);
  if (!absent(range)) {
    if (!read_range(range, &c->t)) {
      *err = err_of(ent_ctx(hcall), "binary_range_invalid", "A range is { start, length } or "
        "{ last }, in whole bytes, with length and last at least 1.");
      return NULL;
    }
    c->t.ranged = true;
  }
  bool whole_ok = false;
  get_bool(opts, "acceptWhole", &whole_ok);
  c->t.accept_whole = whole_ok;
  bool keep = false;
  get_bool(opts, "keepPartial", &keep);
  c->t.keep_partial = keep;
  c->t.receive = receive;
  c->mode = mode;
  return c;
}

static void read_run(Call* c, voxgig_value* ctrl, PNError** err) {
  voxgig_value* run = run_ctrl(ctrl, &c->t);
  run_op(c->hcall, c->hcall->select, NULL, run, err);
  if (MODE_DEFER != c->mode && NULL == *err) finish(c);
  else if (MODE_DEFER != c->mode) record(c->f, c->hcall->entity, c->hcall->slot, &c->t);
}

static uint8_t* api_bytes(void* feature, BinaryCall* hcall, voxgig_value* opts,
                          voxgig_value* ctrl, size_t* len, PNError** err) {
  *len = 0;
  Call* c = read_call((BinaryFeature*)feature, hcall, opts, ctrl, MODE_MEMORY, err);
  if (NULL == c) return NULL;
  read_run(c, ctrl, err);
  *len = c->nbytes;
  if (NULL != *err) return NULL;
  uint8_t* out = c->bytes;
  c->bytes = NULL;
  return NULL == out ? (uint8_t*)calloc(1, 1) : out;
}

static BinaryReadStream* api_stream(void* feature, BinaryCall* hcall, voxgig_value* opts,
                                    voxgig_value* ctrl, PNError** err) {
  BinaryFeature* f = (BinaryFeature*)feature;
  if (NULL == f->stream) {
    *err = plugin_missing(hcall, "stream", "stream()");
    return NULL;
  }
  Call* c = read_call(f, hcall, opts, ctrl, MODE_DEFER, err);
  if (NULL == c) return NULL;
  c->t.streamed = true;
  read_run(c, ctrl, err);
  record(f, hcall->entity, hcall->slot, &c->t);
  if (NULL == *err && NULL == c->deferred) {
    *err = err_of(ent_ctx(hcall), "binary_truncated", "The server answered no body.");
  }
  if (NULL != *err) {
    scope_end(c->memory);
    return NULL;
  }
  BinaryReadStream* rs = (BinaryReadStream*)v_defer(calloc(1, sizeof(BinaryReadStream)), free);
  rs->call = c;
  rs->v = c->deferred;
  scope_leave(&rs->memory);
  hcall->entity->readers++;
  return rs;
}

// A failure while the caller reads a stream() is the SDK's error, with the
// prefix every operation's error has; no hook runs, as the operation is done.
static PNError* reported(Call* c, PNError* err) {
  char prefix[160];
  snprintf(prefix, sizeof(prefix), "ProjectNameSDK: %s: ", c->hcall->op);
  if (0 == strncmp(err->msg, prefix, strlen(prefix))) return err;
  size_t n = strlen(prefix) + strlen(err->msg) + 1;
  char* msg = (char*)malloc(n);
  snprintf(msg, n, "%s%s", prefix, err->msg);
  PNError* out = pn_error_new(err->code, msg);
  free(msg);
  out->status = err->status;
  out->cause = pn_error_keep(err->cause);
  out->timeout = v_keep(err->timeout);
  return out;
}

size_t binary_read_stream_read(BinaryReadStream* rs, uint8_t* buf, size_t n, PNError** err) {
  *err = NULL;
  if (rs->taken) return 0;
  PNError* failed = NULL;
  v_scope* scope = scope_open();
  size_t got = verified_read(rs->v, buf, n, &failed);
  if (NULL != failed) {
    failed = reported(rs->call, failed);
    response_body_cancel(rs->v->response);
  } else if (0 == got) {
    finish(rs->call);
  }
  rs->taken = 0 == got;
  scope_out(scope, NULL, &failed);
  *err = failed;
  return got;
}

bool binary_read_stream_info(BinaryReadStream* rs, BinaryInfo* out) {
  if (!rs->call->t.has_info) return false;
  *out = rs->call->t.info;
  return true;
}

void binary_read_stream_cancel(BinaryReadStream* rs) {
  v_scope* scope = scope_open();
  if (!rs->taken) response_body_cancel(rs->v->response);
  scope_close(scope);
  rs->taken = true;
}

void binary_read_stream_free(BinaryReadStream* rs) {
  if (NULL == rs) return;
  binary_read_stream_cancel(rs);
  Entity* e = rs->call->hcall->entity;
  v_scope* memory = rs->memory;
  scope_end(rs->call->memory);
  scope_end(memory);
  entity_free(e);
}

static Entity* api_pipe(void* feature, BinaryCall* hcall, BinarySinkFn sinkfn, void* user,
                        voxgig_value* opts, voxgig_value* ctrl, PNError** err) {
  BinaryFeature* f = (BinaryFeature*)feature;
  if (NULL == f->stream) {
    *err = plugin_missing(hcall, "stream", "pipe()");
    return NULL;
  }
  if (NULL == sinkfn) {
    *err = err_of(ent_ctx(hcall), "binary_sink_required", "pipe() takes a function.");
    return NULL;
  }
  Call* c = read_call(f, hcall, opts, ctrl, MODE_SINK, err);
  if (NULL == c) return NULL;
  c->sinkfn = sinkfn;
  c->user = user;
  read_run(c, ctrl, err);
  return NULL == *err ? hcall->entity : NULL;
}

static Entity* api_save(void* feature, BinaryCall* hcall, const char* path, voxgig_value* opts,
                        voxgig_value* ctrl, PNError** err) {
  BinaryFeature* f = (BinaryFeature*)feature;
  if (NULL == f->fs) {
    *err = plugin_missing(hcall, "fs", "save()");
    return NULL;
  }
  *err = allowed(f, hcall);
  if (NULL != *err) return NULL;
  char* file = v_text(f->fs->target(ent_ctx(hcall), path, fopt_bool(opts, "overwrite", false),
    err));
  if (NULL != *err) return NULL;
  Call* c = read_call(f, hcall, opts, ctrl, MODE_SINK, err);
  if (NULL == c) return NULL;
  c->path = file;
  read_run(c, ctrl, err);
  return NULL == *err ? hcall->entity : NULL;
}

// A save asked to continue a kept partial: its token checked against this
// call, the partial checked before any request, and the request from the
// offset, taken whole only if the file changed.
static Entity* api_save_resume(void* feature, BinaryCall* hcall, const char* path,
                               const BinaryResumeToken* token, voxgig_value* opts,
                               voxgig_value* ctrl, PNError** err) {
  BinaryFeature* f = (BinaryFeature*)feature;
  if (NULL == f->fs) {
    *err = plugin_missing(hcall, "fs", "save()");
    return NULL;
  }
  *err = allowed(f, hcall);
  if (NULL != *err) return NULL;
  if (NULL == f->resume) {
    *err = plugin_missing(hcall, "resume", "save() with a resume token");
    return NULL;
  }
  Context* ctx = ent_ctx(hcall);
  Entity* e = hcall->entity;
  char* match = binary_match_json(v_own(e->vt->matchv(e, NULL)));
  // The entity's own context, for what its record hands out is masked in a token.
  CtxSpec own;
  memset(&own, 0, sizeof(own));
  own.entity = e;
  *err = f->resume->check(make_context_util(own, ctx), token, e->vt->get_name(e), match,
    hcall->slot);
  free(match);
  if (NULL != *err) return NULL;
  char* file = v_text(f->fs->target(ctx, path, fopt_bool(opts, "overwrite", false), err));
  if (NULL != *err) return NULL;
  BinaryKept* kept = NULL;
  *err = f->fs->resume_part(ctx, file, token, &kept);
  if (NULL != *err) return NULL;
  Call* c = read_call(f, hcall, opts, ctrl, MODE_SINK, err);
  if (NULL == c) {
    f->fs->release(kept);
    return NULL;
  }
  c->kept = kept;
  c->resume = binary_resume_token_copy(token);
  c->t.ranged = true;
  c->t.last = 0;
  c->t.start = token->offset;
  c->t.length = token->size - token->offset;
  c->t.accept_whole = true;
  c->t.if_range = c->resume->etag;
  c->t.resume_from = c->resume;
  c->path = file;
  read_run(c, ctrl, err);
  return NULL == *err ? hcall->entity : NULL;
}

static Entity* api_save_into(void* feature, BinaryCall* hcall, const char* dir,
                             voxgig_value* opts, voxgig_value* ctrl, PNError** err) {
  BinaryFeature* f = (BinaryFeature*)feature;
  if (NULL == f->fs) {
    *err = plugin_missing(hcall, "fs", "saveInto()");
    return NULL;
  }
  *err = allowed(f, hcall);
  if (NULL != *err) return NULL;
  char* into = v_text(f->fs->directory(ent_ctx(hcall), dir, err));
  if (NULL != *err) return NULL;
  Call* c = read_call(f, hcall, opts, ctrl, MODE_SINK, err);
  if (NULL == c) return NULL;
  c->dir = into;
  read_run(c, ctrl, err);
  return NULL == *err ? hcall->entity : NULL;
}

// ---- uploads -------------------------------------------------------------------

// A digest of a source that can be read twice: bytes or a file.
static char* upload_digest(BinaryFeature* f, BinaryCall* hcall, BinarySource* src,
                           const char* algorithm, PNError** err) {
  Context* ctx = ent_ctx(hcall);
  if (NULL == f->digest) {
    *err = plugin_missing(hcall, "digest", "put() with a digest");
    return NULL;
  }
  BinaryHasher h;
  if (!f->digest->hasher(algorithm, &h)) {
    *err = err_of(ctx, "binary_source_refused", "A digest is sha-256 or sha-512.");
    return NULL;
  }
  BinaryReader* r = src->reader;
  if (NULL != r && !r->replayable) {
    free(h.finish(h.state));
    *err = err_of(ctx, "binary_source_refused", "A digest is sent only for a source that can be "
      "read twice: bytes or a file.");
    return NULL;
  }
  if (NULL == r) {
    h.update(h.state, src->data, src->len);
  } else {
    *err = r->start(r, ctx);
    uint8_t* buf = (uint8_t*)malloc(CHUNK);
    for (size_t got; NULL == *err && 0 < (got = r->read(r, ctx, buf, CHUNK, err));) {
      h.update(h.state, buf, got);
    }
    free(buf);
    r->close(r);
    if (NULL != *err) {
      free(h.finish(h.state));
      return NULL;
    }
  }
  char* b64 = h.finish(h.state);
  size_t n = strlen(algorithm) + strlen(b64) + 4;
  char* out = (char*)malloc(n);
  snprintf(out, n, "%s=:%s:", algorithm, b64);
  free(b64);
  return out;
}

static Entity* api_put(void* feature, BinaryCall* hcall, BinarySource source, voxgig_value* opts,
                       voxgig_value* ctrl, PNError** err) {
  BinaryFeature* f = (BinaryFeature*)feature;
  *err = allowed(f, hcall);
  if (NULL != *err) return NULL;
  Call* c = call_new(f, hcall, opts, ctrl);
  c->t.total = NULL == source.reader ? (int64_t)source.len : source.reader->size;

  const char* algorithm = get_str(opts, "digest");
  if (NULL != algorithm) {
    c->t.repr_digest = v_text(upload_digest(f, hcall, &source, algorithm, err));
    if (NULL != *err) return NULL;
  }

  BinaryField body = { "$body", source };
  voxgig_value* run = run_ctrl(ctrl, &c->t);
  run_op(hcall, hcall->select, &body, run, err);

  sent(&c->t);
  if (NULL == *err) finish(c);
  else record(f, hcall->entity, hcall->slot, &c->t);
  return NULL == *err ? hcall->entity : NULL;
}

// ---- hooks ---------------------------------------------------------------------

static const char* moves(Context* ctx) {
  voxgig_value* point = ctx->point;
  voxgig_value* response = getp(point, "response");
  bool binary = false;
  if (v_str_eq(getp(response, "kind"), "raw") && get_bool(response, "binary", &binary) && binary &&
      (NULL != ctx->transfer || (NULL != ctx->ctrl && voxgig_is_map(ctx->ctrl->transfer)))) {
    return "read";
  }
  voxgig_value* body = getp(point, "body");
  binary = false;
  if ((v_str_eq(getp(body, "kind"), "raw") && get_bool(body, "binary", &binary) && binary) ||
      0 < ctx->ngiven || (voxgig_is_map(ctx->lifted) && 0 < voxgig_as_map(ctx->lifted)->len)) {
    return "write";
  }
  return NULL;
}

// A plain operation that moves bytes is held to the switches too; a
// transfer of this feature's also gets its headers.
static void pre_request(BinaryFeature* f, Context* ctx) {
  const char* way = moves(ctx);
  if (NULL != way && !option_on(f, way)) {
    Response* r = response_new(voxgig_new_map());
    r->err = denied(ctx, way);
    if (NULL == ctx->result) ctx->result = result_new(voxgig_new_map());
    ctx->response = r;
    ctx->out_request = r;
    return;
  }

  BinaryTransfer* t = ctx->transfer;
  if (NULL == t || t->tick != tick || NULL == ctx->spec) return;
  if (!voxgig_is_map(ctx->spec->headers)) ctx->spec->headers = voxgig_new_map();
  voxgig_value* headers = ctx->spec->headers;

  for (size_t i = 0; i < t->session_headers.n; i++) {
    header_set(headers, t->session_headers.items[i].name, t->session_headers.items[i].value);
  }

  if (0 == strcmp(t->direction, "read")) {
    if (t->ranged) {
      char rt[64];
      range_text(t, rt, sizeof(rt));
      header_set(headers, "range", rt);
    }
    if (option_on(f, "identity")) header_set(headers, "accept-encoding", "identity");
    if (NULL != t->if_range) header_set(headers, "if-range", t->if_range);
  } else if (NULL != t->repr_digest) {
    header_set(headers, "repr-digest", t->repr_digest);
  }
  if (NULL != t->if_match) header_set(headers, "if-match", t->if_match);
  if (NULL != t->if_none_match) header_set(headers, "if-none-match", t->if_none_match);
}

// The headers of a session run's answer, plain, names in lower case.
static void session_answer(BinaryTransfer* t, voxgig_value* headers) {
  binary_headers_clear(&t->session_answer);
  if (!voxgig_is_map(headers)) return;
  voxgig_map* m = voxgig_as_map(headers);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_value* v = m->entries[i].value;
    if (!voxgig_is_string(v)) continue;
    char name[128];
    size_t n = 0;
    for (const char* k = m->entries[i].key; '\0' != *k && n + 1 < sizeof(name); k++) {
      name[n++] = (char)ascii_lower((unsigned char)*k);
    }
    name[n] = '\0';
    binary_headers_set(&t->session_answer, name, voxgig_as_string(v));
  }
}

// What an upload's answer says of the stored version.
static void pre_done(Context* ctx) {
  BinaryTransfer* t = ctx->transfer;
  if (NULL != t && t->tick == tick && NULL != t->session_dialect && NULL != ctx->result) {
    session_answer(t, ctx->result->headers);
  }
  binary_session_done(ctx);
  if (NULL == t || t->tick != tick || 0 != strcmp(t->direction, "write") || NULL == ctx->result) {
    return;
  }
  sent(t);
  memset(&t->info, 0, sizeof(t->info));
  t->info.status = ctx->result->status;
  t->info.size = t->count;
  t->info.total = -1;
  snprintf(t->info.etag, sizeof(t->info.etag), "%s", response_header(ctx->result->headers, "etag"));
  t->status = t->info.status;
  t->has_info = true;
}

// ---- the api and the feature ---------------------------------------------------

static const BinaryPlugin* plugin_named(void* feature, const char* name) {
  BinaryFeature* f = (BinaryFeature*)feature;
  return 0 == strcmp(name, "stream") ? f->stream : 0 == strcmp(name, "fs") ? f->fs :
    0 == strcmp(name, "digest") ? f->digest : 0 == strcmp(name, "resume") ? f->resume :
    0 == strcmp(name, "session-tus") ? f->session_tus :
    0 == strcmp(name, "session-rufh") ? f->session_rufh : NULL;
}

static bool api_has(void* feature, const char* plugin) {
  return NULL != plugin_named(feature, plugin);
}

// ---- upload sessions -------------------------------------------------------------

static void own(BinaryTransfer* t) {
  t->tick = tick;
  t->feature = NULL;
}

static BinarySessionHost host_of(void* feature) {
  BinarySessionHost host = { feature, ((BinaryFeature*)feature)->options, plugin_named, own };
  return host;
}

static Entity* api_session_send(void* feature, Entity* e, BinarySource source, voxgig_value* opts,
                                voxgig_value* ctrl, PNError** err) {
  BinarySessionHost host = host_of(feature);
  return binary_session_send(&host, e, source, opts, ctrl, err);
}

static BinarySessionToken* api_session_token(void* feature, Entity* e, PNError** err) {
  BinarySessionHost host = host_of(feature);
  return binary_session_token(&host, e, err);
}

static Entity* api_session_resume(void* feature, Entity* e, const BinarySessionToken* token,
                                  PNError** err) {
  BinarySessionHost host = host_of(feature);
  return binary_session_resume(&host, e, token, err);
}

static BinarySource api_stream_source(void* feature, Context* ctx, BinaryReadFn read, void* user,
                                      int64_t size, const char* name, const char* type,
                                      PNError** err) {
  return ((BinaryFeature*)feature)->stream->stream_source(ctx, read, user, size, name, type, err);
}

static BinarySource api_path_source(void* feature, Context* ctx, const char* path,
                                    const char* name, const char* type, PNError** err) {
  return ((BinaryFeature*)feature)->fs->path_source(ctx, path, name, type, err);
}

static void api_forget(void* feature, Entity* e) {
  BinaryFeature* f = (BinaryFeature*)feature;
  for (size_t i = f->ninfo; i-- > 0;) {
    if (f->infos[i].entity != e) continue;
    free(f->infos[i].slot);
    f->infos[i] = f->infos[--f->ninfo];
  }
  for (size_t i = f->ntoken; i-- > 0;) {
    if (f->tokens[i].entity != e) continue;
    free(f->tokens[i].slot);
    binary_resume_token_free(f->tokens[i].token);
    f->tokens[i] = f->tokens[--f->ntoken];
  }
  binary_session_forget(e);
}

static const char* binary_name(Feature* f) { return ((BinaryFeature*)f)->name; }
static bool binary_active(Feature* f) { return ((BinaryFeature*)f)->active; }
static voxgig_value* binary_add_options(Feature* f) { (void)f; return NULL; }

static void binary_init(Feature* feature, Context* ctx, voxgig_value* options) {
  BinaryFeature* f = (BinaryFeature*)feature;
  f->options = options;
  f->active = fopt_bool(options, "active", false);
  size_t n = 0;
  void** plugins = feature_plugins("binary", &n);
  for (size_t i = 0; i < n; i++) {
    const BinaryPlugin* p = (const BinaryPlugin*)plugins[i];
    if (0 == strcmp(p->name, "stream")) f->stream = p;
    else if (0 == strcmp(p->name, "fs")) f->fs = p;
    else if (0 == strcmp(p->name, "digest")) f->digest = p;
    else if (0 == strcmp(p->name, "resume")) f->resume = p;
    else if (0 == strcmp(p->name, "session-tus")) f->session_tus = p;
    else if (0 == strcmp(p->name, "session-rufh")) f->session_rufh = p;
  }
  if (!f->active || NULL == ctx->client) return;
  BinaryApi* api = &f->api;
  api->feature = f;
  api->has = api_has;
  api->stream_source = api_stream_source;
  api->path_source = api_path_source;
  api->bytes = api_bytes;
  api->put = api_put;
  api->stream = api_stream;
  api->pipe = api_pipe;
  api->save = api_save;
  api->save_into = api_save_into;
  api->info = info_of;
  api->save_resume = api_save_resume;
  api->token = token_of;
  api->session_send = api_session_send;
  api->session_token = api_session_token;
  api->session_resume = api_session_resume;
  api->forget = api_forget;
  ctx->client->binary = api;
}

static void binary_hook(Feature* feature, const char* name, Context* ctx) {
  BinaryFeature* f = (BinaryFeature*)feature;
  if (!f->active) return;
  if (0 == strcmp(name, "PreRequest")) pre_request(f, ctx);
  else if (0 == strcmp(name, "PreDone")) pre_done(ctx);
}

static const FeatureVT BINARY_VT = {
  binary_name, binary_active, binary_add_options, binary_init, binary_hook, NULL,
};

static void binary_free(void* ptr) {
  BinaryFeature* f = (BinaryFeature*)ptr;
  free(f->infos);
  free(f->tokens);
  free(f);
}

Feature* feature_binary_new(void) {
  BinaryFeature* f = (BinaryFeature*)v_defer(calloc(1, sizeof(BinaryFeature)), binary_free);
  f->base.vt = &BINARY_VT;
  f->name = "binary";
  f->active = true;
  f->options = voxgig_new_undef();
  return (Feature*)f;
}
