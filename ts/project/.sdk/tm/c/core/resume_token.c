// A kept partial's resume token (the binary feature's resume plugin) and an
// upload session's token: plain data, written as JSON text and read back.
// Here rather than beside the handle, so an error can carry one in every
// SDK, and a session entity's surface answers without the feature.

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  char* data;
  size_t len;
  size_t cap;
} Text;

static void text_add(Text* t, const char* s, size_t n) {
  if (t->cap < t->len + n + 1) {
    t->cap = 2 * (t->len + n + 1);
    t->data = (char*)realloc(t->data, t->cap);
  }
  memcpy(t->data + t->len, s, n);
  t->len += n;
  t->data[t->len] = '\0';
}

static void text_str(Text* t, const char* s) {
  text_add(t, s, strlen(s));
}

static void text_quoted(Text* t, const char* s, size_t n) {
  text_add(t, "\"", 1);
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    char esc[8];
    if ('"' == c || '\\' == c) {
      esc[0] = '\\';
      esc[1] = (char)c;
      text_add(t, esc, 2);
    } else if (c < 0x20) {
      snprintf(esc, sizeof(esc), "\\u%04x", c);
      text_add(t, esc, 6);
    } else {
      text_add(t, (const char*)&c, 1);
    }
  }
  text_add(t, "\"", 1);
}

static int key_order(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

// JSON with every map's keys sorted, so equal matches are equal text.
static void canonical(Text* t, voxgig_value* v) {
  char num[40];
  if (voxgig_is_map(v)) {
    voxgig_map* m = voxgig_as_map(v);
    size_t n = voxgig_map_len(m);
    const char** keys = (const char**)malloc((n + 1) * sizeof(char*));
    for (size_t i = 0; i < n; i++) keys[i] = voxgig_map_key_at(m, i);
    qsort(keys, n, sizeof(char*), key_order);
    text_add(t, "{", 1);
    for (size_t i = 0; i < n; i++) {
      if (0 < i) text_add(t, ",", 1);
      text_quoted(t, keys[i], strlen(keys[i]));
      text_add(t, ":", 1);
      canonical(t, voxgig_map_get(m, keys[i]));
    }
    text_add(t, "}", 1);
    free(keys);
  } else if (voxgig_is_list(v)) {
    voxgig_list* l = voxgig_as_list(v);
    text_add(t, "[", 1);
    for (size_t i = 0; i < voxgig_list_len(l); i++) {
      if (0 < i) text_add(t, ",", 1);
      canonical(t, voxgig_list_get(l, i));
    }
    text_add(t, "]", 1);
  } else if (voxgig_is_string(v)) {
    text_quoted(t, voxgig_as_string(v), voxgig_string_len(v));
  } else if (voxgig_is_int(v)) {
    snprintf(num, sizeof(num), "%lld", (long long)voxgig_as_int(v));
    text_str(t, num);
  } else if (voxgig_is_double(v)) {
    char* shown = voxgig_stringify(v, -1);
    text_str(t, shown);
    free(shown);
  } else if (voxgig_is_bool(v)) {
    text_str(t, voxgig_as_bool(v) ? "true" : "false");
  } else {
    text_str(t, "null");
  }
}

char* binary_match_json(voxgig_value* match) {
  Text t = { NULL, 0, 0 };
  if (voxgig_is_map(match)) canonical(&t, match);
  else text_str(&t, "{}");
  return t.data;
}

static char* dup_or_null(const char* s) {
  return NULL == s ? NULL : strdup(s);
}

BinaryResumeToken* binary_resume_token_copy(const BinaryResumeToken* t) {
  if (NULL == t) return NULL;
  BinaryResumeToken* out = (BinaryResumeToken*)calloc(1, sizeof(BinaryResumeToken));
  out->entity = dup_or_null(t->entity);
  out->match = dup_or_null(t->match);
  out->slot = dup_or_null(t->slot);
  out->part = dup_or_null(t->part);
  out->offset = t->offset;
  out->size = t->size;
  out->etag = dup_or_null(t->etag);
  out->sha256 = dup_or_null(t->sha256);
  return out;
}

void binary_resume_token_free(BinaryResumeToken* t) {
  if (NULL == t) return;
  free(t->entity);
  free(t->match);
  free(t->slot);
  free(t->part);
  free(t->etag);
  free(t->sha256);
  free(t);
}

static void field_str(Text* t, const char* key, const char* value) {
  text_add(t, ",", 1);
  text_quoted(t, key, strlen(key));
  text_add(t, ":", 1);
  if (NULL == value) text_str(t, "null");
  else text_quoted(t, value, strlen(value));
}

char* binary_resume_token_json(const BinaryResumeToken* t) {
  Text out = { NULL, 0, 0 };
  char num[32];
  text_str(&out, "{\"binary$\":\"resume\"");
  field_str(&out, "entity", t->entity);
  text_str(&out, ",\"match\":");
  text_str(&out, NULL == t->match ? "null" : t->match);
  field_str(&out, "slot", t->slot);
  field_str(&out, "part", t->part);
  snprintf(num, sizeof(num), ",\"offset\":%lld", (long long)t->offset);
  text_str(&out, num);
  snprintf(num, sizeof(num), ",\"size\":%lld", (long long)t->size);
  text_str(&out, num);
  field_str(&out, "etag", t->etag);
  field_str(&out, "sha256", t->sha256);
  text_add(&out, "}", 1);
  return out.data;
}

static char* string_field(voxgig_value* v, const char* key) {
  voxgig_value* f = getp(v, key);
  if (!voxgig_is_string(f)) return NULL;
  size_t n = voxgig_string_len(f);
  char* out = (char*)malloc(n + 1);
  memcpy(out, voxgig_as_string(f), n);
  out[n] = '\0';
  return out;
}

// A whole number, else -1: a length that does not fit is no length.
static int64_t whole_field(voxgig_value* v, const char* key) {
  voxgig_value* f = getp(v, key);
  if (voxgig_is_int(f)) return voxgig_as_int(f);
  if (voxgig_is_double(f)) {
    double d = voxgig_as_double(f);
    if (d == (double)(int64_t)d && d < 9007199254740992.0 && -9007199254740992.0 < d) {
      return (int64_t)d;
    }
  }
  return -1;
}

static BinaryResumeToken* resume_token(voxgig_value* v) {
  if (!voxgig_is_map(v) || !v_str_eq(getp(v, "binary$"), "resume")) return NULL;
  BinaryResumeToken* t = (BinaryResumeToken*)calloc(1, sizeof(BinaryResumeToken));
  t->entity = string_field(v, "entity");
  voxgig_value* match = getp(v, "match");
  t->match = voxgig_is_map(match) ? binary_match_json(match) : NULL;
  t->slot = string_field(v, "slot");
  t->part = string_field(v, "part");
  t->offset = whole_field(v, "offset");
  t->size = whole_field(v, "size");
  t->etag = string_field(v, "etag");
  t->sha256 = string_field(v, "sha256");
  return t;
}

BinaryResumeToken* binary_resume_token_parse(const char* json) {
  if (NULL == json) return NULL;
  v_scope* step = scope_step();
  BinaryResumeToken* t = resume_token(json_parse(json));
  scope_close(step);
  return t;
}

// ---- an upload session's token --------------------------------------------

void binary_headers_set(BinaryHeaders* h, const char* name, const char* value) {
  for (size_t i = 0; i < h->n; i++) {
    if (0 == ascii_casecmp(h->items[i].name, name)) {
      free(h->items[i].value);
      h->items[i].value = strdup(value);
      return;
    }
  }
  h->items = (BinaryHeader*)realloc(h->items, (h->n + 1) * sizeof(BinaryHeader));
  h->items[h->n].name = strdup(name);
  h->items[h->n].value = strdup(value);
  h->n++;
}

const char* binary_headers_get(const BinaryHeaders* h, const char* name) {
  for (size_t i = 0; NULL != h && i < h->n; i++) {
    if (0 == ascii_casecmp(h->items[i].name, name)) return h->items[i].value;
  }
  return NULL;
}

void binary_headers_clear(BinaryHeaders* h) {
  for (size_t i = 0; i < h->n; i++) {
    free(h->items[i].name);
    free(h->items[i].value);
  }
  free(h->items);
  h->items = NULL;
  h->n = 0;
}

int binary_session_integer(const char* text, int64_t* out) {
  if (NULL == text) return TRANSFER_INT_ABSENT;
  while (ascii_space((unsigned char)*text)) text++;
  size_t n = strlen(text);
  while (0 < n && ascii_space((unsigned char)text[n - 1])) n--;
  if (0 == n) return TRANSFER_INT_ABSENT;
  for (size_t i = 0; i < n; i++) {
    if (!ascii_digit((unsigned char)text[i])) return TRANSFER_INT_ABSENT;
  }
  int64_t v = 0;
  for (size_t i = 0; i < n; i++) {
    int d = text[i] - '0';
    if ((INT64_MAX - d) / 10 < v) return TRANSFER_INT_UNFIT;
    v = v * 10 + d;
  }
  *out = v;
  return TRANSFER_INT_VALUE;
}

// JSON read within its len bytes, never past them: a value, else NULL. A
// number with no fraction or exponent is an integer only where it fits an
// int64_t; one that does not fit is refused.
typedef struct {
  const char* s;
  size_t n;
  size_t i;
  int depth;
} Scan;

static void scan_space(Scan* sc) {
  while (sc->i < sc->n && NULL != strchr(" \t\r\n", sc->s[sc->i]) && '\0' != sc->s[sc->i]) sc->i++;
}

static bool scan_lit(Scan* sc, const char* word) {
  size_t k = strlen(word);
  if (sc->n - sc->i < k || 0 != memcmp(sc->s + sc->i, word, k)) return false;
  sc->i += k;
  return true;
}

static int scan_hex4(Scan* sc) {
  if (sc->n - sc->i < 4) return -1;
  int v = 0;
  for (int k = 0; k < 4; k++) {
    char c = sc->s[sc->i + (size_t)k];
    int d = ascii_digit((unsigned char)c) ? c - '0' : ('a' <= c && c <= 'f') ? c - 'a' + 10 :
      ('A' <= c && c <= 'F') ? c - 'A' + 10 : -1;
    if (d < 0) return -1;
    v = v * 16 + d;
  }
  sc->i += 4;
  return v;
}

static void utf8_put(Text* t, uint32_t cp) {
  char b[4];
  size_t k = 0;
  if (cp < 0x80) b[k++] = (char)cp;
  else if (cp < 0x800) {
    b[k++] = (char)(0xC0 | (cp >> 6));
    b[k++] = (char)(0x80 | (cp & 0x3F));
  } else if (cp < 0x10000) {
    b[k++] = (char)(0xE0 | (cp >> 12));
    b[k++] = (char)(0x80 | ((cp >> 6) & 0x3F));
    b[k++] = (char)(0x80 | (cp & 0x3F));
  } else {
    b[k++] = (char)(0xF0 | (cp >> 18));
    b[k++] = (char)(0x80 | ((cp >> 12) & 0x3F));
    b[k++] = (char)(0x80 | ((cp >> 6) & 0x3F));
    b[k++] = (char)(0x80 | (cp & 0x3F));
  }
  text_add(t, b, k);
}

// A string at the opening quote: its text, malloc'd, in *out.
static bool scan_string(Scan* sc, char** out, size_t* len) {
  if (sc->n <= sc->i || '"' != sc->s[sc->i]) return false;
  sc->i++;
  Text t = { NULL, 0, 0 };
  text_add(&t, "", 0);
  while (sc->i < sc->n) {
    unsigned char c = (unsigned char)sc->s[sc->i++];
    if ('"' == c) {
      *out = t.data;
      *len = t.len;
      return true;
    }
    if (c < 0x20) break;
    if ('\\' != c) {
      text_add(&t, (const char*)&c, 1);
      continue;
    }
    if (sc->n <= sc->i) break;
    char e = sc->s[sc->i++];
    const char* plain = strchr("\"\\/bfnrt", e);
    if ('\0' != e && NULL != plain) {
      static const char MAP[] = "\"\\/\b\f\n\r\t";
      text_add(&t, &MAP[plain - "\"\\/bfnrt"], 1);
      continue;
    }
    if ('u' != e) break;
    int hi = scan_hex4(sc);
    if (hi < 0) break;
    uint32_t cp = (uint32_t)hi;
    if (0xD800 <= cp && cp < 0xDC00) {
      if (sc->n - sc->i < 2 || '\\' != sc->s[sc->i] || 'u' != sc->s[sc->i + 1]) break;
      sc->i += 2;
      int lo = scan_hex4(sc);
      if (lo < 0xDC00 || 0xE000 <= lo) break;
      cp = 0x10000 + ((cp - 0xD800) << 10) + ((uint32_t)lo - 0xDC00);
    } else if (0xDC00 <= cp && cp < 0xE000) {
      break;
    }
    utf8_put(&t, cp);
  }
  free(t.data);
  return false;
}

static voxgig_value* scan_value(Scan* sc);

static voxgig_value* scan_number(Scan* sc) {
  size_t start = sc->i;
  bool whole = true;
  if (sc->i < sc->n && '-' == sc->s[sc->i]) sc->i++;
  size_t digits = sc->i;
  while (sc->i < sc->n && ascii_digit((unsigned char)sc->s[sc->i])) sc->i++;
  if (digits == sc->i) return NULL;
  if (sc->i < sc->n && '.' == sc->s[sc->i]) {
    whole = false;
    size_t f = ++sc->i;
    while (sc->i < sc->n && ascii_digit((unsigned char)sc->s[sc->i])) sc->i++;
    if (f == sc->i) return NULL;
  }
  if (sc->i < sc->n && ('e' == sc->s[sc->i] || 'E' == sc->s[sc->i])) {
    whole = false;
    sc->i++;
    if (sc->i < sc->n && ('+' == sc->s[sc->i] || '-' == sc->s[sc->i])) sc->i++;
    size_t x = sc->i;
    while (sc->i < sc->n && ascii_digit((unsigned char)sc->s[sc->i])) sc->i++;
    if (x == sc->i) return NULL;
  }
  size_t len = sc->i - start;
  char* copy = (char*)malloc(len + 1);
  memcpy(copy, sc->s + start, len);
  copy[len] = '\0';
  voxgig_value* out = NULL;
  int64_t v = 0;
  if (whole) {
    bool negative = '-' == copy[0];
    if (TRANSFER_INT_VALUE == binary_session_integer(copy + (negative ? 1 : 0), &v)) {
      out = v_int(negative ? -v : v);
    }
  } else {
    out = v_num(voxgig_strtod(copy, NULL));
  }
  free(copy);
  return out;
}

static voxgig_value* scan_value(Scan* sc) {
  scan_space(sc);
  if (sc->n <= sc->i || 64 < sc->depth) return NULL;
  char c = sc->s[sc->i];
  if ('"' == c) {
    char* text = NULL;
    size_t len = 0;
    if (!scan_string(sc, &text, &len)) return NULL;
    voxgig_value* out = voxgig_new_string_n(text, len);
    free(text);
    return out;
  }
  if ('{' == c || '[' == c) {
    bool map = '{' == c;
    voxgig_value* out = map ? v_map() : v_list();
    sc->i++;
    sc->depth++;
    scan_space(sc);
    if (sc->i < sc->n && (map ? '}' : ']') == sc->s[sc->i]) {
      sc->i++;
      sc->depth--;
      return out;
    }
    for (;;) {
      char* key = NULL;
      size_t klen = 0;
      if (map) {
        scan_space(sc);
        if (!scan_string(sc, &key, &klen)) return NULL;
        scan_space(sc);
        if (sc->n <= sc->i || ':' != sc->s[sc->i]) {
          free(key);
          return NULL;
        }
        sc->i++;
      }
      voxgig_value* item = scan_value(sc);
      if (NULL == item || (map && strlen(key) != klen)) {
        free(key);
        return NULL;
      }
      if (map) setp(out, key, item);
      else voxgig_list_push(voxgig_as_list(out), item);
      free(key);
      scan_space(sc);
      if (sc->n <= sc->i) return NULL;
      char sep = sc->s[sc->i++];
      if (',' == sep) continue;
      if ((map ? '}' : ']') == sep) break;
      return NULL;
    }
    sc->depth--;
    return out;
  }
  if (scan_lit(sc, "true")) return v_bool(true);
  if (scan_lit(sc, "false")) return v_bool(false);
  if (scan_lit(sc, "null")) return v_null();
  return scan_number(sc);
}

voxgig_value* binary_json_scan(const char* json, size_t len) {
  if (NULL == json) return NULL;
  Scan sc = { json, len, 0, 0 };
  voxgig_value* v = scan_value(&sc);
  scan_space(&sc);
  return NULL != v && sc.i == sc.n ? v : NULL;
}

BinarySessionToken* binary_session_token_copy(const BinarySessionToken* t) {
  if (NULL == t) return NULL;
  BinarySessionToken* out = (BinarySessionToken*)calloc(1, sizeof(BinarySessionToken));
  out->entity = dup_or_null(t->entity);
  out->dialect = dup_or_null(t->dialect);
  out->match = dup_or_null(t->match);
  out->offset = t->offset;
  out->size = t->size;
  out->url = dup_or_null(t->url);
  out->sha256 = dup_or_null(t->sha256);
  out->refused = t->refused;
  return out;
}

void binary_session_token_free(BinarySessionToken* t) {
  if (NULL == t) return;
  free(t->entity);
  free(t->dialect);
  free(t->match);
  free(t->url);
  free(t->sha256);
  free(t);
}

char* binary_session_token_json(const BinarySessionToken* t) {
  Text out = { NULL, 0, 0 };
  char num[40];
  text_str(&out, "{\"binary$\":\"session\"");
  field_str(&out, "entity", t->entity);
  field_str(&out, "dialect", t->dialect);
  text_str(&out, ",\"match\":");
  text_str(&out, NULL == t->match ? "{}" : t->match);
  snprintf(num, sizeof(num), ",\"offset\":%lld", (long long)t->offset);
  text_str(&out, num);
  if (0 <= t->size) {
    snprintf(num, sizeof(num), ",\"size\":%lld", (long long)t->size);
    text_str(&out, num);
  }
  if (NULL != t->url) field_str(&out, "url", t->url);
  if (NULL != t->sha256) field_str(&out, "sha256", t->sha256);
  if (0 != t->refused) {
    snprintf(num, sizeof(num), ",\"refused\":%d", t->refused);
    text_str(&out, num);
  }
  text_add(&out, "}", 1);
  return out.data;
}

// A string field, else NULL; *ok false where the field is there and not a
// string.
static char* token_string(voxgig_value* v, const char* key, bool* ok) {
  voxgig_value* f = getp(v, key);
  if (v_is_noval(f) || v_is_null(f)) return NULL;
  if (!voxgig_is_string(f)) {
    *ok = false;
    return NULL;
  }
  size_t n = voxgig_string_len(f);
  char* out = (char*)malloc(n + 1);
  memcpy(out, voxgig_as_string(f), n);
  out[n] = '\0';
  return out;
}

static BinarySessionToken* session_token(voxgig_value* v) {
  if (!voxgig_is_map(v) || !v_str_eq(getp(v, "binary$"), "session")) return NULL;
  voxgig_value* offset = getp(v, "offset");
  voxgig_value* size = getp(v, "size");
  bool sized = !v_is_noval(size) && !v_is_null(size);
  if (!voxgig_is_int(offset) || (sized && !(voxgig_is_int(size) && 0 <= voxgig_as_int(size)))) {
    return NULL;
  }
  bool ok = true;
  BinarySessionToken* t = (BinarySessionToken*)calloc(1, sizeof(BinarySessionToken));
  t->entity = token_string(v, "entity", &ok);
  t->dialect = token_string(v, "dialect", &ok);
  voxgig_value* match = getp(v, "match");
  t->match = voxgig_is_map(match) ? binary_match_json(match) : NULL;
  t->offset = voxgig_as_int(offset);
  t->size = sized ? voxgig_as_int(size) : -1;
  t->url = token_string(v, "url", &ok);
  t->sha256 = token_string(v, "sha256", &ok);
  voxgig_value* refused = getp(v, "refused");
  if (!v_is_noval(refused) && !v_is_null(refused)) {
    t->refused = voxgig_is_int(refused) && 0 != voxgig_as_int(refused) ? (int)voxgig_as_int(refused) : -1;
  }
  if (!ok || NULL == t->entity || NULL == t->dialect || NULL == t->match) {
    binary_session_token_free(t);
    return NULL;
  }
  return t;
}

BinarySessionToken* binary_session_token_parse(const char* json, size_t len) {
  v_scope* step = scope_step();
  BinarySessionToken* t = session_token(binary_json_scan(json, len));
  scope_close(step);
  return t;
}

// ---- a session entity's surface, the feature on or off ---------------------

static BinaryApi* session_api(Entity* e, const char* what, PNError** err) {
  *err = NULL;
  const char* name = NULL == e ? "" : e->vt->get_name(e);
  if (NULL == e || NULL == e->vt->session) {
    *err = pn_error_own(unsupported_op(what, name));
    return NULL;
  }
  ProjectNameSDK* client = NULL == e->vt->client ? NULL : e->vt->client(e);
  BinaryApi* api = NULL == client ? NULL : client->binary;
  if (NULL == api || NULL == api->session_send) {
    char msg[256];
    snprintf(msg, sizeof(msg), "Entity \"%s\" is an upload session: send(), token() and resume() "
      "need the binary feature.", name);
    *err = pn_error_new("binary_feature_inactive", msg);
    return NULL;
  }
  return api;
}

static Entity* session_send(Entity* e, BinarySource source, voxgig_value* opts,
                            voxgig_value* ctrl, PNError** err) {
  BinaryApi* api = session_api(e, "send", err);
  return NULL == api ? NULL : api->session_send(api->feature, e, source, opts, ctrl, err);
}

static BinarySessionToken* session_tell(Entity* e, PNError** err) {
  BinaryApi* api = session_api(e, "token", err);
  return NULL == api ? NULL : api->session_token(api->feature, e, err);
}

static Entity* session_resume(Entity* e, const BinarySessionToken* token, PNError** err) {
  BinaryApi* api = session_api(e, "resume", err);
  return NULL == api ? NULL : api->session_resume(api->feature, e, token, err);
}

Entity* entity_session_send(Entity* e, BinarySource source, voxgig_value* opts,
                            voxgig_value* ctrl, PNError** err) {
  V_CALL(Entity*, session_send(e, source, opts, ctrl, &failed))
}

BinarySessionToken* entity_session_token(Entity* e, PNError** err) {
  V_CALL(BinarySessionToken*, session_tell(e, &failed))
}

Entity* entity_session_resume(Entity* e, const BinarySessionToken* token, PNError** err) {
  V_CALL(Entity*, session_resume(e, token, &failed))
}
