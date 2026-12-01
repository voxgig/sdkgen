// A kept partial's resume token (the binary feature's resume plugin): plain
// data, written as JSON text and read back. Here rather than beside the
// handle, so an error can carry one in every SDK.

#include "sdk.h"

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
    double d = voxgig_as_double(v);
    if (d == (double)(int64_t)d && d < 9007199254740992.0 && -9007199254740992.0 < d) {
      snprintf(num, sizeof(num), "%lld", (long long)d);
    } else {
      snprintf(num, sizeof(num), "%.17g", d);
    }
    text_str(t, num);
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

BinaryResumeToken* binary_resume_token_parse(const char* json) {
  if (NULL == json) return NULL;
  voxgig_value* v = json_parse(json);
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
