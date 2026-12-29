// Transport response wrapper (mirrors core/response.rs).

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PREVIEW_LENGTH 160

static char* dup_str(const char* s) {
  if (!s) s = "";
  size_t n = strlen(s);
  char* d = (char*)malloc(n + 1);
  memcpy(d, s, n + 1);
  return d;
}

static void response_free(void* ptr) {
  free(((Response*)ptr)->status_text);
  free(ptr);
}

Response* response_new(voxgig_value* resmap) {
  Response* r = (Response*)v_defer(calloc(1, sizeof(Response)), response_free);

  voxgig_value* status = getp(resmap, "status");
  r->status = v_is_noval(status) ? -1 : to_int(status);

  const char* st = get_str(resmap, "statusText");
  r->status_text = dup_str(st ? st : "");
  r->headers = getp(resmap, "headers");
  r->json = getp(resmap, "json");
  r->body = getp(resmap, "body");
  r->json_only = (v_is_noval(r->body) || v_is_null(r->body)) && response_has_body(resmap);
  r->err = NULL;
  bool unreadable = false;
  r->unreadable = get_bool(resmap, "unreadable", &unreadable) && unreadable;
  bool overflow = false;
  r->overflow = get_bool(resmap, "overflow", &overflow) && overflow;
  voxgig_value* stream = getp(resmap, "stream");
  r->stream = voxgig_is_func(stream) ? stream : voxgig_new_undef();
  v_slot(&r->pending);
  return r;
}

static bool no_length(voxgig_value* headers) {
  if (!v_is_map(headers)) return false;
  voxgig_map* m = voxgig_as_map(headers);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_value* v = m->entries[i].value;
    if (0 != ascii_casecmp(m->entries[i].key, "content-length")) continue;
    return voxgig_is_string(v) ? 0 == strcmp(voxgig_as_string(v), "0")
      : voxgig_is_number(v) && 0 == to_int(v);
  }
  return false;
}

bool response_has_body(voxgig_value* res) {
  voxgig_value* body = v_is_map(res) ? voxgig_map_get(voxgig_as_map(res), "body") : NULL;
  if (!v_is_noval(body)) return !v_is_null(body);
  int64_t status = to_int(getp(res, "status"));
  return 204 != status && 304 != status && !no_length(getp(res, "headers"));
}

const char* response_header(voxgig_value* headers, const char* name) {
  if (v_is_map(headers)) {
    voxgig_map* m = voxgig_as_map(headers);
    for (size_t i = 0; i < m->len; i++) {
      if (ascii_casecmp(m->entries[i].key, name) == 0 && voxgig_is_string(m->entries[i].value)) {
        return voxgig_as_string(m->entries[i].value);
      }
    }
  }
  return "";
}

static bool names_json(const char* type) {
  for (; *type; type++) {
    if (ascii_ncasecmp(type, "json", 4) == 0) return true;
  }
  return false;
}

// Text is no declared type, text/*, or a structured text format.
bool response_is_binary(voxgig_value* point, const char* type) {
  static const char* const TEXT_MEDIA[] = { "json", "xml", "html", "javascript",
    "ecmascript", "yaml", "urlencoded", "graphql", NULL };
  bool binary = false;
  if (get_bool(getp(point, "response"), "binary", &binary) && binary) return true;

  while (ascii_space((unsigned char)*type)) type++;
  size_t len = strcspn(type, ";");
  while (0 < len && ascii_space((unsigned char)type[len - 1])) len--;
  if (0 == len || (5 <= len && ascii_ncasecmp(type, "text/", 5) == 0)) return false;

  for (size_t i = 0; i < len; i++) {
    for (const char* const* part = TEXT_MEDIA; *part; part++) {
      size_t n = strlen(*part);
      if (i + n <= len && ascii_ncasecmp(type + i, *part, n) == 0) return false;
    }
  }
  return true;
}

// Whitespace runs as one space, trimmed. Returns malloc'd.
static char* flatten_space(const char* s) {
  char* out = (char*)malloc(strlen(s) + 1);
  size_t j = 0;
  bool space = false;
  for (; *s; s++) {
    if (ascii_space((unsigned char)*s)) {
      space = 0 < j;
      continue;
    }
    if (space) {
      out[j++] = ' ';
      space = false;
    }
    out[j++] = *s;
  }
  out[j] = '\0';
  return out;
}

// Cleaned whole: a secret the bound would split could leave its prefix.
static char* body_preview(Context* ctx, voxgig_value* text) {
  char* raw = voxgig_is_string(text) ? dup_str(voxgig_as_string(text)) : voxgig_stringify(text, -1);
  char* spaced = flatten_space(raw);
  char* flat = clean_str(ctx, spaced);
  free(raw);
  free(spaced);
  size_t points = 0;
  for (size_t i = 0; flat[i]; i++) {
    if (((unsigned char)flat[i] & 0xC0) == 0x80) continue;
    if (points == PREVIEW_LENGTH) {
      char* out = (char*)malloc(i + 4);
      memcpy(out, flat, i);
      memcpy(out + i, "...", 4);
      free(flat);
      return out;
    }
    points++;
  }
  return flat;
}

PNError* unreadable_body(Context* ctx, int64_t status, voxgig_value* headers,
                         voxgig_value* text, voxgig_value* sent, PNError* failed) {
  const char* type = response_header(headers, "content-type");
  char* agent = clean_str(ctx, response_header(sent, "user-agent"));
  // Only text is quoted: bytes are a file's.
  char* preview = (v_is_noval(text) || v_is_null(text) || response_is_binary(ctx->point, type))
    ? NULL : body_preview(ctx, text);

  size_t size = strlen(type) + strlen(agent) + (preview ? strlen(preview) : 0) + 128;
  char* detail = (char*)malloc(size);
  snprintf(detail, size, "HTTP %lld, content-type %s, user-agent %s%s%s", (long long)status,
    '\0' == type[0] ? "none" : type, '\0' == agent[0] ? "transport default" : agent,
    preview ? ", body: " : "", preview ? preview : "");
  free(agent);
  free(preview);

  PNError* out = failed;
  size_t n = strlen(type) + strlen(detail) + (failed ? strlen(failed->msg) : 0) + 64;
  char* msg = (char*)malloc(n);
  if (failed) {
    snprintf(msg, n, "%s (%s)", failed->msg, detail);
    free(failed->msg);
    failed->msg = msg;
  } else {
    bool json = '\0' == type[0] || names_json(type);
    if (json) {
      snprintf(msg, n, "response: body is not valid JSON (%s)", detail);
    } else {
      snprintf(msg, n, "response: expected JSON, got %s (%s)", type, detail);
    }
    out = context_make_error(ctx, json ? "response_json_invalid" : "response_content_type", msg);
    free(msg);
  }
  free(detail);
  return out;
}
