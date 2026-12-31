// prepare_body utility (mirrors utility/prepare_body.rs).

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char* ROUTED_KINDS[] = { "header", "cookie", "query" };

static bool names_contain(voxgig_value* names, const char* key) {
  if (voxgig_is_list(names)) {
    voxgig_list* nl = voxgig_as_list(names);
    for (size_t i = 0; i < nl->len; i++) {
      if (v_str_eq(nl->items[i], key)) return true;
    }
  }
  return false;
}

static bool args_contain(voxgig_value* defs, const char* key, bool unless_field) {
  bool found = false;
  if (voxgig_is_list(defs)) {
    voxgig_list* dl = voxgig_as_list(defs);
    for (size_t i = 0; i < dl->len && !found; i++) {
      voxgig_value* n = getp(dl->items[i], "name");
      voxgig_value* f = getp(dl->items[i], "field");
      found = v_str_eq(n, key) && !(unless_field && voxgig_is_bool(f) && voxgig_as_bool(f));
    }
  }
  return found;
}

static bool routed(voxgig_value* point, const char* key) {
  voxgig_value* params = getp(point, "params");
  voxgig_value* aparams = getpath2(point, "args", "params");
  bool found = names_contain(params, key) || args_contain(aparams, key, false);
  for (size_t k = 0; k < 3 && !found; k++) {
    voxgig_value* defs = getpath2(point, "args", ROUTED_KINDS[k]);
    found = args_contain(defs, key, true);
  }
  return found;
}

// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
static voxgig_value* match_body(Context* ctx, voxgig_value* fields) {
  voxgig_value* body = voxgig_new_map();
  voxgig_list* fl = voxgig_as_list(fields);
  for (size_t i = 0; i < fl->len; i++) {
    if (!voxgig_is_string(fl->items[i])) continue;
    const char* name = voxgig_as_string(fl->items[i]);
    if (strcmp(name, "$action") == 0 || routed(ctx->point, name)) continue;
    voxgig_value* val = getp(ctx->reqmatch, name);
    if (!v_is_noval(val) && !v_is_null(val)) setp(body, name, val);
  }
  return body;
}

// The encoded body, with its content type replacing any the headers carry:
// a multipart boundary is the encoder's alone to choose.
static voxgig_value* encode_body(Context* ctx, const char* kind, voxgig_value* data,
                                 PNError** err) {
  CodecEncodeFn encode = 0 == strcmp(kind, "form") ? codec_table.form : codec_table.multipart;
  if (NULL == encode) {
    char msg[96];
    snprintf(msg, sizeof(msg), "This SDK was generated without a %s encoder.", kind);
    *err = context_make_error(ctx, "body_codec_missing", msg);
    return NULL;
  }

  char* type = NULL;
  voxgig_value* body = encode(ctx, data, &type, err);
  if (NULL != *err) return NULL;

  voxgig_value* headers = NULL != ctx->spec ? ctx->spec->headers : NULL;
  if (voxgig_is_map(headers)) {
    voxgig_map* hm = voxgig_as_map(headers);
    for (size_t j = hm->len; j > 0; j--) {
      if (0 == ascii_casecmp(hm->entries[j - 1].key, "content-type")) {
        voxgig_delprop(headers, voxgig_new_string(hm->entries[j - 1].key));
      }
    }
    setp(headers, "content-type", v_str(type));
  }
  free(type);
  return body;
}

// A raw body: a given source's bytes, else the lifted value as it is. A
// stream or file source makes the body a plan.
static voxgig_value* raw_body(Context* ctx) {
  const BinarySource* src = binary_lifted_source(ctx, "$body");
  if (NULL != src && NULL != src->reader) {
    BodyPlan* plan = body_plan_new(src->type);
    body_plan_add_source(plan, *src);
    if (NULL != ctx->spec) ctx->spec->plan = plan;
    return voxgig_new_undef();
  }
  if (NULL != src) return voxgig_new_string_n((const char*)src->data, src->len);
  return getp(ctx->lifted, "$body");
}

// The definition declares no body, so one goes out only where the call gives
// more than the operation's arguments.
static voxgig_value* undeclared_body(voxgig_value* body) {
  return voxgig_isempty(body) ? voxgig_new_undef() : body;
}

// The kind of body the point declares, a string the point holds.
static const char* body_kind(voxgig_value* point) {
  voxgig_value* body = getp(point, "body");
  voxgig_value* kind = getp(body, "kind");
  const char* name = voxgig_is_string(kind) ? voxgig_as_string(kind) : NULL;
  return name;
}

PNError* circular_body_refusal(Context* ctx, voxgig_value* body) {
  const char* at = ring_at(body);
  if (NULL == at) return NULL;
  const char* of = '\0' == at[0] ? "" : " of \"";
  const char* fmt = "request body: the value%s%s%s has no JSON form (a circular reference)";
  size_t size = strlen(fmt) + strlen(at) + 8;
  char* msg = v_text((char*)malloc(size));
  snprintf(msg, size, fmt, of, at, '\0' == at[0] ? "" : "\"");
  return context_make_error(ctx, "request_body_encode", msg);
}

voxgig_value* prepare_body_util(Context* ctx, PNError** err) {
  *err = NULL;
  const char* kind = body_kind(ctx->point);
  voxgig_value* body;
  if (strcmp(ctx->op->input, "data") == 0) {
    *err = binary_lift_sources(ctx);
    if (NULL != *err) return NULL;
    if (media_is_raw_request(ctx->point)) return raw_body(ctx);
    body = transform_request_util(ctx);
    if (NULL != kind && (0 == strcmp(kind, "form") || 0 == strcmp(kind, "multipart"))) {
      *err = circular_body_refusal(ctx, body);
      if (NULL == *err) *err = circular_body_refusal(ctx, ctx->lifted);
      return NULL == *err ? encode_body(ctx, kind, body, err) : NULL;
    }
  } else {
    voxgig_value* fields = getp(ctx->point, "fields");
    body = voxgig_is_list(fields) && 0 < voxgig_as_list(fields)->len ? match_body(ctx, fields)
                                                                     : voxgig_new_undef();
  }
  return NULL != kind && 0 == strcmp(kind, "none") ? undeclared_body(body) : body;
}
