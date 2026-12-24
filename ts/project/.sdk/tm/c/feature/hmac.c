// Request signing with the hmac security scheme (mirrors feature/hmac.rs).
// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.

// rand_s is declared only when asked for, before the first <stdlib.h>.
#if defined(_WIN32)
#define _CRT_RAND_S
#endif

#include "hmac.h"

#include <stdio.h>
#include <string.h>

#if defined(__linux__)
#include <sys/random.h>
#endif

typedef struct {
  int64_t signed_;
  int64_t refused;
} HmacTrack;

typedef struct {
  Feature base;
  char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  HmacTrack* track;
} HmacFeature;

typedef struct {
  Fetcher* inner;
  voxgig_value* format;
  HmacTrack* track;
} HmacState;

typedef struct {
  unsigned char* data;
  size_t len;
} Bytes;

void feature_hmac_sha256(const unsigned char* key, size_t keylen, const unsigned char* data,
                         size_t datalen, unsigned char out[32]) {
  sek_hmac_sha256(key, keylen, data, datalen, out);
}

static bool filled(const char* text) {
  return NULL != text && '\0' != text[0];
}

static const char* text(voxgig_value* val, const char* key) {
  const char* found = get_str(val, key);
  return NULL == found ? "" : found;
}

static bool ascii_same(const char* a, const char* b) {
  for (; *a && *b; a++, b++) {
    char x = ('A' <= *a && *a <= 'Z') ? (char)(*a - 'A' + 'a') : *a;
    char y = ('A' <= *b && *b <= 'Z') ? (char)(*b - 'A' + 'a') : *b;
    if (x != y) return false;
  }
  return *a == *b;
}

static const char* header_value(voxgig_value* headers, const char* name) {
  if (!v_is_map(headers)) return "";
  voxgig_map* hm = voxgig_as_map(headers);
  for (size_t i = 0; i < hm->len; i++) {
    if (ascii_same(hm->entries[i].key, name) && voxgig_is_string(hm->entries[i].value)) {
      return voxgig_as_string(hm->entries[i].value);
    }
  }
  return "";
}

// The hmac scheme of the client's set; none where it signs with none.
static voxgig_value* signing_scheme(Context* ctx) {
  voxgig_value* schemes = getp(option_auth_set(ctx), "scheme");
  for (size_t i = 0; v_is_list(schemes) && i < voxgig_as_list(schemes)->len; i++) {
    voxgig_value* scheme = voxgig_as_list(schemes)->items[i];
    if (v_str_eq(getp(scheme, "kind"), "hmac")) return scheme;
  }
  return NULL;
}

// The signing scheme's format, as the signer holds it.
static voxgig_value* signing_format(Context* ctx) {
  voxgig_value* format = getp(signing_scheme(ctx), "hmac");
  return v_is_map(format) ? format : NULL;
}

static PNError* refuse(HmacTrack* track, Context* ctx, const char* code, const char* why) {
  track->refused++;
  PNError* err = context_make_error(ctx, code, why);
  clean_error_util(ctx, err);
  return err;
}

// Bytes in a buffer of their own, so the parts below free alike.
// Allocated, and filled from data where there is some: a decoder asks for
// room with NULL and writes the bytes itself.
static Bytes copied(const void* data, size_t len) {
  Bytes out = { (unsigned char*)malloc(len + 1), len };
  if (0 < len && NULL != data) memcpy(out.data, data, len);
  return out;
}

static int unhex(char c) {
  if ('0' <= c && c <= '9') return c - '0';
  if ('a' <= c && c <= 'f') return c - 'a' + 10;
  if ('A' <= c && c <= 'F') return c - 'A' + 10;
  return -1;
}

static const char B64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

// As lenient as atob: padding may be left off, never misplaced.
static bool unbase64(const char* secret, Bytes* out) {
  size_t n = strlen(secret);
  size_t pad = 0;
  while (0 < n && '=' == secret[n - 1] && pad < 3) { n--; pad++; }
  if (2 < pad || 1 == n % 4) return false;
  *out = copied(NULL, n * 3 / 4);
  unsigned int acc = 0;
  int bits = 0;
  size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    const char* at = strchr(B64, secret[i]);
    if (NULL == at || '\0' == secret[i]) {
      free(out->data);
      return false;
    }
    acc = (acc << 6) | (unsigned int)(at - B64);
    bits += 6;
    if (8 <= bits) {
      bits -= 8;
      out->data[o++] = (unsigned char)((acc >> bits) & 0xff);
    }
  }
  out->len = o;
  return true;
}

static bool key_bytes(const char* secret, const char* decode, Bytes* out) {
  size_t n = strlen(secret);
  if (0 == strcmp("hex", decode)) {
    if (0 == n || 0 != n % 2) return false;
    for (size_t i = 0; i < n; i++) {
      if (0 > unhex(secret[i])) return false;
    }
    *out = copied(NULL, n / 2);
    for (size_t i = 0; i < n / 2; i++) {
      out->data[i] = (unsigned char)(unhex(secret[2 * i]) * 16 + unhex(secret[2 * i + 1]));
    }
    return true;
  }
  if (0 == strcmp("base64", decode)) return unbase64(secret, out);
  *out = copied(secret, n);
  return true;
}

// Malloc'd: the bytes in the output the format names.
static char* encode(const unsigned char* bytes, size_t len, const char* output) {
  if (0 == strcmp("hex", output)) return sek_hex(NULL, bytes, len);
  bool url = 0 == strcmp("base64url", output);
  char* out = (char*)malloc((len + 2) / 3 * 4 + 1);
  size_t o = 0;
  for (size_t i = 0; i < len; i += 3) {
    unsigned int v = (unsigned int)bytes[i] << 16;
    if (i + 1 < len) v |= (unsigned int)bytes[i + 1] << 8;
    if (i + 2 < len) v |= bytes[i + 2];
    out[o++] = B64[(v >> 18) & 63];
    out[o++] = B64[(v >> 12) & 63];
    out[o++] = i + 1 < len ? B64[(v >> 6) & 63] : '=';
    out[o++] = i + 2 < len ? B64[v & 63] : '=';
  }
  out[o] = '\0';
  if (url) {
    for (size_t i = 0; i < o; i++) {
      if ('+' == out[i]) out[i] = '-';
      if ('/' == out[i]) out[i] = '_';
    }
    while (0 < o && '=' == out[o - 1]) out[--o] = '\0';
  }
  return out;
}

static void random_bytes(unsigned char* bytes, size_t len) {
#if defined(__linux__)
  size_t got = 0;
  while (got < len) {
    ssize_t r = getrandom(bytes + got, len - got, 0);
    if (r <= 0) abort();
    got += (size_t)r;
  }
#elif defined(_WIN32)
  for (size_t i = 0; i < len; i++) {
    unsigned int r = 0;
    if (0 != rand_s(&r)) abort();
    bytes[i] = (unsigned char)r;
  }
#else
  arc4random_buf(bytes, len);
#endif
}

// Room for each field of a stamp at the full width of its type, which is what
// the compiler measures a format against.
#define STAMP_SIZE 128

// The instant as JavaScript's toISOString writes it, in UTC.
static void iso(int64_t ms, char out[STAMP_SIZE]) {
  int64_t days = ms >= 0 ? ms / 86400000 : -((-ms + 86399999) / 86400000);
  int64_t rem = ms - days * 86400000;
  int64_t z = days + 719468;
  int64_t era = (z >= 0 ? z : z - 146096) / 146097;
  int64_t doe = z - era * 146097;
  int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  int64_t mp = (5 * doy + 2) / 153;
  int64_t day = doy - (153 * mp + 2) / 5 + 1;
  int64_t month = mp < 10 ? mp + 3 : mp - 9;
  int64_t year = yoe + era * 400 + (month <= 2 ? 1 : 0);
  snprintf(out, STAMP_SIZE, "%04lld-%02lld-%02lldT%02lld:%02lld:%02lld.%03lldZ", (long long)year,
    (long long)month, (long long)day, (long long)(rem / 3600000), (long long)(rem / 60000 % 60),
    (long long)(rem / 1000 % 60), (long long)(rem % 1000));
}

static void stamp(int64_t ms, const char* time, char out[STAMP_SIZE]) {
  if (0 == strcmp("unixms", time)) {
    snprintf(out, STAMP_SIZE, "%lld", (long long)ms);
  } else if (0 == strcmp("iso", time)) {
    iso(ms, out);
  } else {
    snprintf(out, STAMP_SIZE, "%lld", (long long)(ms >= 0 ? ms / 1000 : -((-ms + 999) / 1000)));
  }
}

// The request's host, path and query, the query with its `?`; a bare path has no host.
static void split_url(const char* url, char** host, char** path, char** query) {
  size_t end = strcspn(url, "#");
  const char* rest = url;
  const char* scheme = strstr(url, "://");
  *host = strdup("");
  if (NULL != scheme && (size_t)(scheme - url) < end) {
    const char* at = scheme + 3;
    size_t hl = strcspn(at, "/?#");
    free(*host);
    *host = (char*)malloc(hl + 1);
    memcpy(*host, at, hl);
    (*host)[hl] = '\0';
    rest = at + hl;
  }
  size_t rl = end - (size_t)(rest - url);
  size_t pl = strcspn(rest, "?#");
  if (pl > rl) pl = rl;
  *path = (char*)malloc(pl + 2);
  if (0 == pl) {
    strcpy(*path, "/");
  } else {
    memcpy(*path, rest, pl);
    (*path)[pl] = '\0';
  }
  size_t ql = rl - pl;
  *query = (char*)malloc(ql + 1);
  memcpy(*query, rest + pl, ql);
  (*query)[ql] = '\0';
  if (0 == strcmp("?", *query)) (*query)[0] = '\0';
}

typedef struct {
  const char* name;
  char* value;
} Token;

static const char* token(Token* tokens, size_t n, const char* name) {
  for (size_t i = 0; i < n; i++) {
    if (0 == strcmp(tokens[i].name, name)) return tokens[i].value;
  }
  return "";
}

// Malloc'd: the parts joined, a literal at each even index and a token at each odd.
static char* fill(voxgig_value* parts, Token* tokens, size_t n) {
  voxgig_list* pl = v_is_list(parts) ? voxgig_as_list(parts) : NULL;
  size_t len = 1;
  for (size_t i = 0; NULL != pl && i < pl->len; i++) {
    const char* part = voxgig_is_string(pl->items[i]) ? voxgig_as_string(pl->items[i]) : "";
    len += strlen(0 == i % 2 ? part : token(tokens, n, part));
  }
  char* out = (char*)malloc(len);
  out[0] = '\0';
  for (size_t i = 0; NULL != pl && i < pl->len; i++) {
    const char* part = voxgig_is_string(pl->items[i]) ? voxgig_as_string(pl->items[i]) : "";
    strcat(out, 0 == i % 2 ? part : token(tokens, n, part));
  }
  return out;
}

static bool names(voxgig_value* parts, const char* name) {
  voxgig_list* pl = v_is_list(parts) ? voxgig_as_list(parts) : NULL;
  for (size_t i = 1; NULL != pl && i < pl->len; i += 2) {
    if (v_str_eq(pl->items[i], name)) return true;
  }
  return false;
}

// The bytes the transport sends, or the kind of a body it would have to buffer.
static const char* body_bytes(Context* ctx, voxgig_value* fetchdef, Bytes* out) {
  if (v_str_eq(getp(getp(ctx->point, "body"), "kind"), "multipart") ||
      0 == strncmp("multipart/", header_value(getp(fetchdef, "headers"), "content-type"), 10)) {
    return "multipart";
  }
  voxgig_value* body = getp(fetchdef, "body");
  // A function body is read by the transport as it sends (a body plan).
  if (voxgig_is_func(body)) return "stream";
  if (voxgig_is_string(body)) {
    *out = copied(voxgig_as_string(body), voxgig_string_len(body));
  } else if (v_is_noval(body) || v_is_null(body)) {
    *out = copied(NULL, 0);
  } else {
    voxgig_value* flags = cmap(1, "indent", v_int(0));
    char* js = voxgig_jsonify(body, flags);
    voxgig_release(flags);
    *out = copied(NULL == js ? "" : js, NULL == js ? 0 : strlen(js));
    free(js);
  }
  return NULL;
}

// A copy, so the signature never lands in the spec a later attempt starts from.
static voxgig_value* with_header(voxgig_value* fetchdef, const char* name, const char* value) {
  voxgig_value* out = v_map();
  if (v_is_map(fetchdef)) {
    voxgig_map* fm = voxgig_as_map(fetchdef);
    for (size_t i = 0; i < fm->len; i++) {
      setp(out, fm->entries[i].key, v_share(fm->entries[i].value));
    }
  }
  voxgig_value* headers = v_map();
  voxgig_value* given = getp(fetchdef, "headers");
  if (v_is_map(given)) {
    voxgig_map* hm = voxgig_as_map(given);
    for (size_t i = 0; i < hm->len; i++) {
      if (!ascii_same(hm->entries[i].key, name)) {
        setp(headers, hm->entries[i].key, v_share(hm->entries[i].value));
      }
    }
  }
  setp(headers, name, v_str(value));
  setp(out, "headers", headers);
  return out;
}

// The path of the option a slot of the scheme reads.
static const char* slot_path(voxgig_value* scheme, const char* slot) {
  const char* id = option_slot_id(scheme, slot);
  return option_path(NULL == id ? slot : id);
}

static voxgig_value* sign(HmacState* st, Context* ctx, const char* url, voxgig_value* fetchdef,
                          PNError** err) {
  voxgig_value* format = st->format;
  voxgig_value* mode = option_value(ctx, DERIVED.testmode);
  bool testmode = voxgig_is_bool(mode) && voxgig_as_bool(mode);
  voxgig_value* scheme = signing_scheme(ctx);
  const char* idpath = slot_path(scheme, "id");
  const char* secretpath = slot_path(scheme, "secret");

  // Each read as the secrets feature resolved it, where it is on.
  voxgig_value* idv = option_held(ctx, option_slot_id(scheme, "id"));
  voxgig_value* secretv = option_held(ctx, option_slot_id(scheme, "secret"));
  const char* id = voxgig_is_string(idv) ? voxgig_as_string(idv) : NULL;
  const char* secret = voxgig_is_string(secretv) ? voxgig_as_string(secretv) : NULL;
  if (!filled(id) || !filled(secret)) {
    if (testmode) return v_share(fetchdef);
    char why[512];
    snprintf(why, sizeof(why), "the hmac scheme signs with the %s and %s options, and %s is not set",
      idpath, secretpath, filled(id) ? secretpath : idpath);
    *err = refuse(st->track, ctx, "hmac_credential", why);
    return NULL;
  }

  const char* digest = make_options_uncarried_digest(scheme);
  if (NULL != digest) {
    const char* sdkname = get_str(getp(ctx->config, "main"), "name");
    char* why = make_options_digest_refusal(filled(sdkname) ? sdkname : "SDK",
      text(scheme, "name"), digest);
    *err = refuse(st->track, ctx, "hmac_digest", why);
    free(why);
    return NULL;
  }

  Bytes key;
  const char* decode = text(format, "decode");
  if (!key_bytes(secret, decode, &key)) {
    char why[320];
    snprintf(why, sizeof(why), "the %s option is not %s", secretpath, decode);
    *err = refuse(st->track, ctx, "hmac_secret", why);
    return NULL;
  }

  voxgig_value* sign_parts = getp(format, "sign");
  voxgig_value* value_parts = getp(format, "value");
  bool hashed = names(sign_parts, "bodyhash") || names(value_parts, "bodyhash");
  Bytes body = { NULL, 0 };
  const char* unhashable = hashed ? body_bytes(ctx, fetchdef, &body) : NULL;
  if (NULL != unhashable) {
    free(key.data);
    char why[128];
    snprintf(why, sizeof(why), "the hmac scheme hashes the body it signs, and a %s body cannot"
      " be hashed without buffering it", unhashable);
    *err = refuse(st->track, ctx, "hmac_body", why);
    return NULL;
  }

  voxgig_value* seamnonce = testmode ? option_value(ctx, option_entry("system.nonce")) : NULL;
  voxgig_value* seamnow = testmode ? option_value(ctx, option_entry("system.now")) : NULL;
  char *host, *path, *query;
  split_url(url, &host, &path, &query);

  char* nonce;
  if (voxgig_is_string(seamnonce)) {
    nonce = strdup(voxgig_as_string(seamnonce));
  } else {
    voxgig_value* size = getpath2(format, "nonce", "bytes");
    size_t n = voxgig_is_number(size) && 1 <= to_int(size) ? (size_t)to_int(size) : 16;
    unsigned char* bytes = (unsigned char*)malloc(n);
    random_bytes(bytes, n);
    nonce = encode(bytes, n, text(getp(format, "nonce"), "output"));
    free(bytes);
  }
  int64_t ms = voxgig_is_number(seamnow) ? (int64_t)(voxgig_as_double(seamnow) * 1000) : now_ms();
  char when[STAMP_SIZE];
  stamp(ms, text(format, "time"), when);

  char* method = strdup(text(fetchdef, "method"));
  for (char* c = method; *c; c++) if ('a' <= *c && *c <= 'z') *c = (char)(*c - 'a' + 'A');
  if ('\0' == method[0]) { free(method); method = strdup("GET"); }

  size_t pql = strlen(path) + strlen(query) + 1;
  char* signedpath = (char*)malloc(pql);
  snprintf(signedpath, pql, "%s%s", path,
    0 == strcmp("path+query", text(format, "path")) ? query : "");

  char* bodyhash = strdup("");
  if (hashed) {
    unsigned char sum[SEK_SHA256_LEN];
    sek_sha256(body.data, body.len, sum);
    free(bodyhash);
    bodyhash = encode(sum, SEK_SHA256_LEN, text(getp(format, "body"), "output"));
  }

  Token tokens[10] = {
    { "method", method },
    { "path", signedpath },
    { "query", (char*)('?' == query[0] ? query + 1 : query) },
    { "host", host },
    // The transport adds no type of its own, so the header given is the type sent.
    { "contenttype", (char*)header_value(getp(fetchdef, "headers"), "content-type") },
    { "nonce", nonce },
    { "timestamp", when },
    { "bodyhash", bodyhash },
    { "id", (char*)id },
    { "signature", NULL },
  };
  char* signing = fill(sign_parts, tokens, 9);
  unsigned char mac[SEK_SHA256_LEN];
  sek_hmac_sha256(key.data, key.len, (const unsigned char*)signing, strlen(signing), mac);
  tokens[9].value = encode(mac, SEK_SHA256_LEN, text(format, "output"));
  char* value = fill(value_parts, tokens, 10);

  st->track->signed_++;
  voxgig_value* out = with_header(fetchdef, text(format, "header"), value);

  free(value);
  free(tokens[9].value);
  free(signing);
  free(bodyhash);
  free(signedpath);
  free(method);
  free(nonce);
  free(host);
  free(path);
  free(query);
  free(body.data);
  free(key.data);
  return out;
}

static voxgig_value* hmac_sign_hop(Fetcher* self, Context* ctx, const char* url,
                                   voxgig_value* fetchdef, PNError** err) {
  return sign((HmacState*)self->state, ctx, url, fetchdef, err);
}

static voxgig_value* hmac_fetch(Fetcher* self, Context* ctx, const char* url,
                                voxgig_value* fetchdef, PNError** err) {
  HmacState* st = (HmacState*)self->state;
  voxgig_value* signedef = sign(st, ctx, url, fetchdef, err);
  if (NULL == signedef) return NULL;
  return st->inner->fn(st->inner, ctx, url, signedef, err);
}

static const char* hmac_name(Feature* f) { return ((HmacFeature*)f)->name; }
static bool hmac_active(Feature* f) { return ((HmacFeature*)f)->active; }
static voxgig_value* hmac_add_options(Feature* f) { return ((HmacFeature*)f)->add_opts; }

static void hmac_init(Feature* f, Context* ctx, voxgig_value* options) {
  HmacFeature* hf = (HmacFeature*)f;
  hf->options = options;
  hf->active = fopt_bool(options, "active", false);
  if (!hf->active) return;

  voxgig_value* format = signing_format(ctx);
  if (NULL == format) return;

  // The signature's header is masked by its name, as a credential header is.
  const char* header = text(format, "header");
  voxgig_value* keys = getp(ctx->cleancfg, "keys");
  if (v_is_list(keys) && !clean_secret_util(ctx, header, "")) {
    char* norm = strdup(header);
    size_t o = 0;
    for (size_t i = 0; norm[i]; i++) {
      char c = norm[i];
      if ('-' == c || '_' == c) continue;
      norm[o++] = ('A' <= c && c <= 'Z') ? (char)(c - 'A' + 'a') : c;
    }
    norm[o] = '\0';
    voxgig_list_push(voxgig_as_list(keys), v_str(norm));
    free(norm);
  }

  Utility* util = context_util(ctx);
  HmacState* st = (HmacState*)calloc(1, sizeof(HmacState));
  st->inner = util->fetcher;
  st->format = format;
  st->track = hf->track;

  Fetcher* wrapped = (Fetcher*)calloc(1, sizeof(Fetcher));
  wrapped->fn = hmac_fetch;
  wrapped->state = st;
  util->fetcher = wrapped;

  // The base transport asks it to sign each redirect hop it follows itself.
  if (NULL != ctx->client) {
    Fetcher* signer = (Fetcher*)calloc(1, sizeof(Fetcher));
    signer->fn = hmac_sign_hop;
    signer->state = st;
    ctx->client->signer = signer;
  }
}

static void hmac_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* hmac_track(Feature* f) {
  HmacTrack* t = ((HmacFeature*)f)->track;
  return cmap(2, "signed", v_num((double)t->signed_), "refused", v_num((double)t->refused));
}

static const FeatureVT HMAC_VT = {
  hmac_name, hmac_active, hmac_add_options, hmac_init, hmac_hook,
  hmac_track,
};

Feature* feature_hmac_new(void) {
  HmacFeature* hf = (HmacFeature*)calloc(1, sizeof(HmacFeature));
  hf->base.vt = &HMAC_VT;
  hf->name = strdup("hmac");
  hf->active = true;
  hf->add_opts = NULL;
  hf->options = voxgig_new_undef();
  hf->track = (HmacTrack*)calloc(1, sizeof(HmacTrack));
  return (Feature*)hf;
}
