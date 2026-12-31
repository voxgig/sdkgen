// Response caching for safe (read) requests, per client (mirrors
// feature/cache.rs): see the features reference for the key, the write
// invalidation and the Cache-Control rules.

// C has no HMAC: SipHash-2-4 under a random per-client key separates header
// sets within one store without holding a header value. It is not a
// cryptographic commitment.

#include "scope.h"
#include "ascii.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
  // string-keyed store (voxgig_map, insertion-ordered) mapping
  // "METHOD url" -> { expiry: num, scope: str, size: num, snap: <snapshot map> }.
  voxgig_value* store;
  // FIFO insertion order of keys (may contain duplicates, mirrors rust Vec).
  voxgig_value* order;
  // The sizes of the store's entries together.
  int64_t size;
  uint8_t secret[16];

  // Activity tracking (mirrors the ts client._cache record).
  int64_t hit;
  int64_t miss;
  int64_t bypass;
} CacheTrack;

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  CacheTrack* track;
} CacheFeature;

typedef struct {
  Fetcher* inner;
  voxgig_value* options;
  CacheTrack* track;
} CacheState;

// ---- local string helpers -------------------------------------------------

static char* str_upper(const char* s) {
  size_t n = strlen(s);
  char* r = (char*)malloc(n + 1);
  for (size_t i = 0; i < n; i++) r[i] = (char)ascii_upper((unsigned char)s[i]);
  r[n] = '\0';
  return r;
}

static char* str_lower(const char* s) {
  size_t n = strlen(s);
  char* r = (char*)malloc(n + 1);
  for (size_t i = 0; i < n; i++) r[i] = (char)ascii_lower((unsigned char)s[i]);
  r[n] = '\0';
  return r;
}

// Mirrors fopt_str_list(options,key).unwrap_or_else(defaults) followed by an
// `any(...)` membership test: when the option is a list, only its string
// elements are considered (defaults ignored); otherwise the defaults apply.
// Comparison is case-insensitive when `ci`.
static bool option_list_match(voxgig_value* options, const char* key,
                              const char* needle, const char** defaults,
                              size_t ndefaults, bool ci) {
  voxgig_value* lst = getp(options, key);
  if (voxgig_is_list(lst)) {
    voxgig_list* l = voxgig_as_list(lst);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_value* item = l->items[i];
      if (voxgig_is_string(item)) {
        const char* s = voxgig_as_string(item);
        if (ci ? (ascii_casecmp(s, needle) == 0) : (strcmp(s, needle) == 0)) return true;
      }
    }
    return false;
  }
  for (size_t i = 0; i < ndefaults; i++) {
    if (ci ? (ascii_casecmp(defaults[i], needle) == 0) : (strcmp(defaults[i], needle) == 0))
      return true;
  }
  return false;
}

#define SIP_ROTL(x, b) (uint64_t)(((x) << (b)) | ((x) >> (64 - (b))))
#define SIP_ROUND(v0, v1, v2, v3) do { \
    v0 += v1; v1 = SIP_ROTL(v1, 13); v1 ^= v0; v0 = SIP_ROTL(v0, 32); \
    v2 += v3; v3 = SIP_ROTL(v3, 16); v3 ^= v2; \
    v0 += v3; v3 = SIP_ROTL(v3, 21); v3 ^= v0; \
    v2 += v1; v1 = SIP_ROTL(v1, 17); v1 ^= v2; v2 = SIP_ROTL(v2, 32); } while (0)

static uint64_t sip_le64(const uint8_t* p) {
  uint64_t v = 0;
  for (int i = 7; i >= 0; i--) v = (v << 8) | p[i];
  return v;
}

uint64_t feature_cache_siphash24(const uint8_t key[16], const uint8_t* in, size_t len) {
  uint64_t k0 = sip_le64(key), k1 = sip_le64(key + 8);
  uint64_t v0 = 0x736f6d6570736575ULL ^ k0, v1 = 0x646f72616e646f6dULL ^ k1;
  uint64_t v2 = 0x6c7967656e657261ULL ^ k0, v3 = 0x7465646279746573ULL ^ k1;
  size_t full = len - (len % 8);
  for (size_t i = 0; i < full; i += 8) {
    uint64_t m = sip_le64(in + i);
    v3 ^= m;
    SIP_ROUND(v0, v1, v2, v3);
    SIP_ROUND(v0, v1, v2, v3);
    v0 ^= m;
  }
  uint64_t b = ((uint64_t)len) << 56;
  for (size_t i = 0; i < len % 8; i++) b |= ((uint64_t)in[full + i]) << (8 * i);
  v3 ^= b;
  SIP_ROUND(v0, v1, v2, v3);
  SIP_ROUND(v0, v1, v2, v3);
  v0 ^= b;
  v2 ^= 0xff;
  for (int i = 0; i < 4; i++) SIP_ROUND(v0, v1, v2, v3);
  return v0 ^ v1 ^ v2 ^ v3;
}

// The system's random source where it has one; otherwise rand(), which is
// not a cryptographic generator.
static void cache_secret(uint8_t out[16]) {
  size_t got = 0;
  FILE* f = fopen("/dev/urandom", "rb");
  if (f) {
    got = fread(out, 1, 16, f);
    fclose(f);
  }
  uint64_t mix = (uint64_t)time(NULL) ^ (uint64_t)(uintptr_t)out;
  for (size_t i = got; i < 16; i++) out[i] = (uint8_t)((rand() ^ (int)(mix >> (i % 8 * 8))) & 0xff);
}

typedef struct {
  char* name;
  char* value;
} HeaderPair;

static int pair_cmp(const void* a, const void* b) {
  const HeaderPair* x = (const HeaderPair*)a;
  const HeaderPair* y = (const HeaderPair*)b;
  int c = strcmp(x->name, y->name);
  return c != 0 ? c : strcmp(x->value, y->value);
}

// A header that a feature writes anew for each call is no part of the request.
static char* digest(const uint8_t secret[16], Context* ctx, voxgig_value* headers) {
  size_t n = 0, total = 0;
  HeaderPair* pairs = NULL;
  if (voxgig_is_map(headers)) {
    voxgig_map* hm = voxgig_as_map(headers);
    pairs = (HeaderPair*)calloc(hm->len + 1, sizeof(HeaderPair));
    for (size_t i = 0; i < hm->len; i++) {
      const char* name = hm->entries[i].key;
      voxgig_value* val = hm->entries[i].value;
      if (v_is_noval(val) || v_is_null(val) || fis_percall(ctx, name)) continue;
      pairs[n].name = str_lower(name);
      pairs[n].value = header_text(name, val);
      total += strlen(pairs[n].name) + strlen(pairs[n].value) + 2;
      n++;
    }
    qsort(pairs, n, sizeof(HeaderPair), pair_cmp);
  }
  char* text = (char*)calloc(total + 1, 1);
  size_t at = 0;
  for (size_t i = 0; i < n; i++) {
    at += (size_t)sprintf(text + at, "%s:%s\n", pairs[i].name, pairs[i].value);
    free(pairs[i].name);
    free(pairs[i].value);
  }
  free(pairs);
  char* hex = (char*)malloc(17);
  snprintf(hex, 17, "%016llx", (unsigned long long)feature_cache_siphash24(secret, (const uint8_t*)text, at));
  free(text);
  return hex;
}

static char* url_scope(const char* url) {
  size_t n = strcspn(url, "?#");
  while (n > 0 && url[n - 1] == '/') n--;
  char* r = (char*)malloc(n + 1);
  memcpy(r, url, n);
  r[n] = '\0';
  return r;
}

static char* url_parent(const char* scope) {
  const char* scheme = strstr(scope, "://");
  size_t root = 0;
  if (scheme) {
    const char* slash = strchr(scheme + 3, '/');
    if (!slash) return strdup(scope);
    root = (size_t)(slash - scope);
  }
  const char* last = strrchr(scope, '/');
  size_t cut = last ? (size_t)(last - scope) : 0;
  if (cut < root) cut = root;
  char* r = (char*)malloc(cut + 1);
  memcpy(r, scope, cut);
  r[cut] = '\0';
  return r;
}

static bool scope_under(const char* scope, const char* prefix) {
  size_t n = strlen(prefix);
  return strncmp(scope, prefix, n) == 0 && (scope[n] == '\0' || scope[n] == '/');
}

static void drop_entry(CacheTrack* t, const char* key) {
  voxgig_value* entry = voxgig_map_get(voxgig_as_map(t->store), key);
  if (!entry) return;
  t->size -= to_int(getp(entry, "size"));
  voxgig_list* order = voxgig_as_list(t->order);
  for (size_t i = order->len; i > 0; i--) {
    if (strcmp(voxgig_as_string(order->items[i - 1]), key) == 0) voxgig_list_erase(order, i - 1);
  }
  voxgig_map_erase(voxgig_as_map(t->store), key);
}

static void invalidate(CacheTrack* t, const char* url) {
  char* path = url_scope(url);
  char* collection = url_parent(path);
  voxgig_map* store = voxgig_as_map(t->store);
  for (size_t i = store->len; i > 0; i--) {
    const char* scope = get_str(store->entries[i - 1].value, "scope");
    if (scope && (scope_under(scope, path) || strcmp(scope, collection) == 0)) {
      char* key = strdup(store->entries[i - 1].key);
      drop_entry(t, key);
      free(key);
    }
  }
  free(collection);
  free(path);
}

// The configured ttl capped by the response's Cache-Control; zero when the
// response may not be stored.
static int64_t lifetime(voxgig_value* headers, int64_t ttl) {
  char* control = NULL;
  if (voxgig_is_map(headers)) {
    voxgig_map* hm = voxgig_as_map(headers);
    for (size_t i = 0; i < hm->len; i++) {
      if (ascii_casecmp(hm->entries[i].key, "cache-control") == 0) {
        free(control);
        char* raw = header_text(hm->entries[i].key, hm->entries[i].value);
        control = str_lower(raw);
        free(raw);
      }
    }
  }
  int64_t life = ttl;
  if (!control) return life;
  for (char* part = control; part; ) {
    char* comma = strchr(part, ',');
    if (comma) *comma = '\0';
    char* next = comma ? comma + 1 : NULL;
    while (ascii_space((unsigned char)*part)) part++;
    size_t n = strlen(part);
    while (n > 0 && ascii_space((unsigned char)part[n - 1])) part[--n] = '\0';
    if (strcmp(part, "no-store") == 0 || strcmp(part, "private") == 0 ||
        strcmp(part, "no-cache") == 0) {
      free(control);
      return 0;
    }
    if (strncmp(part, "max-age", 7) == 0) {
      char* v = part + 7;
      while (ascii_space((unsigned char)*v)) v++;
      if (*v != '=') { part = next; continue; }
      v++;
      while (ascii_space((unsigned char)*v)) v++;
      if (*v == '"') v++;
      char* end = v;
      while (ascii_digit((unsigned char)*end)) end++;
      if (end != v && end - v < 16 && (*end == '\0' || (*end == '"' && end[1] == '\0'))) {
        int64_t secs = (int64_t)strtoll(v, NULL, 10);
        if (secs * 1000 < life) life = secs * 1000;
      }
    }
    part = next;
  }
  free(control);
  return life;
}

static bool json(voxgig_value* res) {
  voxgig_value* rh = getp(res, "headers");
  if (!voxgig_is_map(rh)) return true;
  voxgig_map* hm = voxgig_as_map(rh);
  for (size_t i = 0; i < hm->len; i++) {
    voxgig_value* v = hm->entries[i].value;
    if (0 == ascii_casecmp(hm->entries[i].key, "content-type") && voxgig_is_string(v)) {
      const char* t = voxgig_as_string(v);
      return '\0' == t[strspn(t, " \t")] || media_is_json(t);
    }
  }
  return true;
}

// A body the transport could not read as JSON passes through, for the operation to report.
// A body that declares another type than JSON, or is too long, passes by unread.
static bool storable(voxgig_value* res, double size_max) {
  int64_t status;
  bool unreadable = false;
  get_bool(res, "unreadable", &unreadable);
  const char* text = get_str(res, "body");
  return fres_status(res, &status) && status >= 200 && status < 300 && !unreadable &&
         json(res) && (!text || (double)strlen(text) <= size_max);
}

// A body of one answer's own.
static voxgig_value* body(voxgig_value* snap) {
  voxgig_value* data = voxgig_map_get(voxgig_as_map(snap), "data");
  return data ? v_clone(data) : json_parse(json_text(get_str(snap, "text")));
}

// Whether two bodies are the same in kind, in value and in order: v_eq takes
// a whole double for an integer and reads no order. A function is the same as
// nothing.
static bool same(voxgig_value* a, voxgig_value* b) {
  if (!a || !b || a->kind != b->kind) return false;
  if (voxgig_is_double(a)) return 0 == memcmp(&a->as.d, &b->as.d, sizeof(double));
  if (voxgig_is_list(a)) {
    voxgig_list* x = voxgig_as_list(a);
    voxgig_list* y = voxgig_as_list(b);
    if (x->len != y->len) return false;
    for (size_t i = 0; i < x->len; i++) {
      if (!same(x->items[i], y->items[i])) return false;
    }
    return true;
  }
  if (voxgig_is_map(a)) {
    voxgig_map* x = voxgig_as_map(a);
    voxgig_map* y = voxgig_as_map(b);
    if (x->len != y->len) return false;
    for (size_t i = 0; i < x->len; i++) {
      if (0 != strcmp(x->entries[i].key, y->entries[i].key) ||
          !same(x->entries[i].value, y->entries[i].value)) {
        return false;
      }
    }
    return true;
  }
  return v_eq(a, b);
}

// snapshot captures the response as a re-readable map: { url: str, status: num,
// statusText: str, headers: <lowercased map>, empty: bool, text?: str,
// data?: <values> }, and the body of this answer in *own. It has the text where
// reading it gives what the answer's json gave, else a copy of those values too.
static voxgig_value* snapshot(voxgig_value* res, voxgig_value** own) {
  voxgig_value* headers = voxgig_new_map();
  voxgig_value* rh = getp(res, "headers");
  if (voxgig_is_map(rh)) {
    voxgig_map* hm = voxgig_as_map(rh);
    for (size_t i = 0; i < hm->len; i++) {
      char* lower = str_lower(hm->entries[i].key);
      setp(headers, lower, hm->entries[i].value);
      free(lower);
    }
  }

  int64_t status = 0;
  fres_status(res, &status); // unwrap_or(0)
  const char* stext = get_str(res, "statusText");
  const char* url = get_str(res, "url");

  bool full = response_has_body(res);
  voxgig_value* snap = cmap(5,
    "url", v_str(url ? url : ""),
    "status", v_num((double)status),
    "statusText", v_str(stext ? stext : ""),
    "headers", headers,
    "empty", v_bool(!full));
  voxgig_value* jf = getp(res, "json");
  bool unread = text_unread(res);
  voxgig_value* given = full ? call_json(jf) : voxgig_new_undef();
  voxgig_value* text = getp(res, "body");
  if (!full || !voxgig_is_func(jf)) answer_body_cancel(res);
  if (voxgig_is_string(text)) {
    setp(snap, "text", v_share(text));
    *own = unread ? given : body(snap);
    if (unread || same(*own, given)) return snap;
  }
  // Past setp, which does not store an absent value.
  voxgig_map_set(voxgig_as_map(snap), "data", v_clone(given));
  *own = body(snap);
  return snap;
}

static int64_t size_of(voxgig_value* snap) {
  const char* text = get_str(snap, "text");
  size_t size = text ? strlen(text) : 0;
  voxgig_value* data = voxgig_map_get(voxgig_as_map(snap), "data");
  if (data) {
    char* s = voxgig_jsonify(data, cmap(1, "indent", v_num(0)));
    size += strlen(s);
    free(s);
  }
  return (int64_t)size;
}

// replay builds a fresh transport-shaped response. Its body is the text the
// transport read, or chunks when it read none, so a replay offers no text the
// original did not.
static voxgig_value* replay(voxgig_value* snap, voxgig_value* data) {
  voxgig_value* headers = voxgig_new_map();
  voxgig_value* sh = getp(snap, "headers");
  if (voxgig_is_map(sh)) {
    voxgig_map* hm = voxgig_as_map(sh);
    for (size_t i = 0; i < hm->len; i++) {
      setp(headers, hm->entries[i].key, hm->entries[i].value);
    }
  }

  int64_t status = to_int(getp(snap, "status"));
  const char* stext = get_str(snap, "statusText");

  voxgig_value* text = getp(snap, "text");
  bool empty = false;
  get_bool(snap, "empty", &empty);
  voxgig_value* out = cmap(5,
    "status", v_num((double)status),
    "statusText", v_str(stext ? stext : ""),
    "body", empty ? v_null() : voxgig_is_string(text) ? v_share(text) : clist(1, v_str("not-used")),
    "json", json_thunk(data),
    "headers", headers);
  const char* url = get_str(snap, "url");
  if (url && url[0] != '\0') setp(out, "url", v_str(url));
  return out;
}

// The oldest entries go first.
static void put(CacheTrack* t, voxgig_value* options, const char* key, voxgig_value* entry,
                int64_t size, double size_max) {
  drop_entry(t, key);
  int64_t max = fopt_int(options, "max", 256);
  voxgig_map* store = voxgig_as_map(t->store);
  voxgig_list* order = voxgig_as_list(t->order);
  while (order->len > 0 &&
         ((int64_t)store->len >= max || size_max < (double)(t->size + size))) {
    char* oldest = strdup(voxgig_as_string(order->items[0]));
    drop_entry(t, oldest);
    free(oldest);
  }
  voxgig_map_set(store, key, entry);
  voxgig_list_push(order, v_str(key));
  t->size += size;
}

static voxgig_value* through(Fetcher* self, Context* ctx, const char* url,
                             voxgig_value* fetchdef, PNError** err) {
  CacheState* st = (CacheState*)self->state;
  voxgig_value* options = st->options;
  CacheTrack* track = st->track;

  // A request to another origin is not the API's to keep.
  if (NULL != bare_of(ctx, url, fetchdef)) return fetcher_call(st->inner, ctx, url, fetchdef, err);

  const char* mraw = get_str(fetchdef, "method");
  char* method = (mraw && mraw[0] != '\0') ? str_upper(mraw) : strdup("GET");

  static const char* MDEF[] = {"GET"};
  bool cacheable = option_list_match(options, "methods", method, MDEF, 1, true);
  if (!cacheable) {
    bool safe = strcmp(method, "GET") == 0 || strcmp(method, "HEAD") == 0;
    free(method);
    voxgig_value* passed = fetcher_call(st->inner, ctx, url, fetchdef, err);
    if (!safe) invalidate(track, url);
    return passed;
  }

  // A link to a file is good for a while, and may be good once: a stored one
  // would answer the call that asks for a fresh one.
  if (!v_is_noval(getp(ctx->point, "links"))) {
    free(method);
    track->bypass++;
    return fetcher_call(st->inner, ctx, url, fetchdef, err);
  }

  char* hdigest = digest(track->secret, ctx, getp(fetchdef, "headers"));
  size_t klen = strlen(method) + 1 + strlen(url) + 1 + strlen(hdigest) + 1;
  char* key = (char*)malloc(klen);
  snprintf(key, klen, "%s %s %s", method, url, hdigest);
  free(hdigest);
  free(method);

  int64_t now = fopt_now_call(options);

  voxgig_value* entry = voxgig_map_get(voxgig_as_map(track->store), key);
  if (entry && to_int(getp(entry, "expiry")) > now) {
    voxgig_value* snap = getp(entry, "snap");
    track->hit += 1;
    free(key);
    *err = NULL;
    return replay(snap, body(snap));
  }
  drop_entry(track, key);

  PNError* e = NULL;
  voxgig_value* out = fetcher_call(st->inner, ctx, url, fetchdef, &e);

  // No text where the store may hold no entry.
  double size_max = fopt_int(options, "max", 256) < 1
                        ? -1 : fopt_num(fopt_map(options, "size"), "max", 33554432);
  int64_t ttl = 0;
  if (!e && storable(out, size_max)) {
    ttl = lifetime(getp(out, "headers"), fopt_int(options, "ttl", 5000));
  }
  if (ttl > 0) {
    voxgig_value* own = NULL;
    voxgig_value* snap = snapshot(out, &own);
    int64_t size = size_of(snap);
    if (size_max < (double)size) {
      track->bypass += 1;
    } else {
      char* scope = url_scope(url);
      voxgig_value* newentry = cmap(4,
        "expiry", v_num((double)(now + ttl)),
        "scope", v_str(scope),
        "size", v_num((double)size),
        "snap", snap);
      free(scope);
      put(track, options, key, newentry, size, size_max);
      track->miss += 1;
    }
    free(key);
    *err = NULL;
    return replay(snap, own);
  }

  track->bypass += 1;
  free(key);
  *err = e;
  return out;
}

static const char* cache_name(Feature* f) { return ((CacheFeature*)f)->name; }
static bool cache_active(Feature* f) { return ((CacheFeature*)f)->active; }
static voxgig_value* cache_add_options(Feature* f) { return ((CacheFeature*)f)->add_opts; }

static void cache_init(Feature* f, Context* ctx, voxgig_value* options) {
  CacheFeature* cf = (CacheFeature*)f;
  cf->options = options;
  cf->active = fopt_bool(options, "active", false);
  if (!cf->active) return;

  Utility* util = context_util(ctx);
  CacheState* st = (CacheState*)v_defer(calloc(1, sizeof(CacheState)), free);
  st->inner = util->fetcher;
  st->options = options;
  st->track = cf->track;
  cache_secret(cf->track->secret);

  util->fetcher = fetcher_new(through, st);
}

static void cache_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* cache_track(Feature* f) {
  CacheTrack* t = ((CacheFeature*)f)->track;
  return v_handed(cmap(4, "hit", v_num((double)t->hit), "miss", v_num((double)t->miss),
              "bypass", v_num((double)t->bypass), "size", v_num((double)t->size)));
}

static const FeatureVT CACHE_VT = {
  cache_name, cache_active, cache_add_options, cache_init, cache_hook,
  cache_track,
};

Feature* feature_cache_new(void) {
  CacheFeature* cf = (CacheFeature*)v_defer(calloc(1, sizeof(CacheFeature)), free);
  cf->base.vt = &CACHE_VT;
  cf->name = "cache";
  cf->active = true; // matches rust default (overridden by init from options)
  cf->add_opts = NULL;
  cf->options = voxgig_new_undef();
  cf->track = (CacheTrack*)v_defer(calloc(1, sizeof(CacheTrack)), free);
  cf->track->store = voxgig_new_map();
  cf->track->order = voxgig_new_list();
  return (Feature*)cf;
}
