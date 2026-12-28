// transform_request utility (mirrors utility/transform_request.rs).

#include "sdk.h"
#include "ascii.h"

#include <stdlib.h>
#include <string.h>

static const char* ROUTED_KINDS[] = { "header", "cookie", "query", "path" };

static bool field_arg(Context* ctx, const char* name) {
  bool found = false;
  for (size_t k = 0; k < 4 && !found; k++) {
    voxgig_value* defs = getpath2(ctx->point, "args", ROUTED_KINDS[k]);
    if (voxgig_is_list(defs)) {
      voxgig_list* dl = voxgig_as_list(defs);
      for (size_t i = 0; i < dl->len && !found; i++) {
        voxgig_value* n = getp(dl->items[i], "name");
        voxgig_value* f = getp(dl->items[i], "field");
        found = v_str_eq(n, name) && voxgig_is_bool(f) && voxgig_as_bool(f);
        voxgig_release(n);
        voxgig_release(f);
      }
    }
    voxgig_release(defs);
  }
  return found;
}

/* A header, cookie or query argument travels where prepare_headers_util or
   prepare_query_util sends it, and a `path` one in the URL, so the body is
   built from the request data without it, unless the point marks it as a
   field the body keeps. */
static voxgig_value* routed_args(Context* ctx) {
  voxgig_value* routed = voxgig_new_list();
  for (size_t k = 0; k < 4; k++) {
    voxgig_value* more = call_args(ctx, ROUTED_KINDS[k]);
    voxgig_list* ml = voxgig_as_list(more);
    for (size_t i = 0; i < ml->len; i++) {
      voxgig_list* arg = voxgig_as_list(ml->items[i]);
      if (field_arg(ctx, voxgig_as_string(arg->items[0]))) continue;
      voxgig_list_push(voxgig_as_list(routed), v_share(ml->items[i]));
    }
    voxgig_release(more);
  }
  return routed;
}

static bool routed_arg(voxgig_value* routed, const char* key) {
  voxgig_list* rl = voxgig_as_list(routed);
  for (size_t i = 0; i < rl->len; i++) {
    voxgig_list* arg = voxgig_as_list(rl->items[i]);
    if (strcmp(voxgig_as_string(arg->items[0]), key) == 0) return true;
  }
  return false;
}

/* `$action` selects the point (see make_point_util); it is never an API
   field, so the body is a copy without it, or, given the routed arguments,
   without those. The caller's map is left untouched. */
static bool dropped(const char* key, voxgig_value* routed) {
  return NULL == routed ? strcmp(key, "$action") == 0 : routed_arg(routed, key);
}

static voxgig_value* omit_keys(voxgig_value* reqdata, voxgig_value* routed) {
  if (!voxgig_is_map(reqdata)) return reqdata;
  voxgig_map* rm = voxgig_as_map(reqdata);
  bool has = false;
  for (size_t i = 0; i < rm->len; i++) {
    if (dropped(rm->entries[i].key, routed)) { has = true; break; }
  }
  if (!has) return reqdata;
  voxgig_value* body = voxgig_new_map();
  for (size_t i = 0; i < rm->len; i++) {
    if (!dropped(rm->entries[i].key, routed)) {
      setp(body, rm->entries[i].key, v_share(rm->entries[i].value));
    }
  }
  return body;
}

static voxgig_value* strip_action(voxgig_value* reqdata) {
  return omit_keys(reqdata, NULL);
}

typedef struct { const char* orig; char* canon; } BodyField;

/* The field a `reqdata.<name>` reference reads, where the name is an
   identifier; NULL otherwise. Malloc'd. */
static char* field_ref(voxgig_value* val) {
  static const char PREFIX[] = "`reqdata.";
  if (!voxgig_is_string(val)) return NULL;
  const char* ref = voxgig_as_string(val);
  size_t len = strlen(ref);
  size_t plen = sizeof(PREFIX) - 1;
  if (len < plen + 2 || strncmp(ref, PREFIX, plen) != 0 || ref[len - 1] != '`') return NULL;
  const char* name = ref + plen;
  size_t nlen = len - plen - 1;
  if (ascii_digit((unsigned char)name[0])) return NULL;
  for (size_t i = 0; i < nlen; i++) {
    if (!(ascii_alnum((unsigned char)name[i]) || name[i] == '_')) return NULL;
  }
  char* out = malloc(nlen + 1);
  memcpy(out, name, nlen);
  out[nlen] = '\0';
  return out;
}

static void free_fields(BodyField* fields, size_t n) {
  for (size_t i = 0; i < n; i++) free(fields[i].canon);
  free(fields);
}

/* The (original, canonical) name pairs of a request transform that maps each
   top-level body field to one request data field; NULL for any other shape. */
static BodyField* body_fields(voxgig_value* reqform, size_t* n) {
  *n = 0;
  if (!voxgig_is_map(reqform) || 0 == voxgig_as_map(reqform)->len) return NULL;
  voxgig_map* fm = voxgig_as_map(reqform);
  BodyField* fields = calloc(fm->len, sizeof(BodyField));
  for (size_t i = 0; i < fm->len; i++) {
    char* canon = field_ref(fm->entries[i].value);
    if (NULL == canon) {
      free_fields(fields, *n);
      *n = 0;
      return NULL;
    }
    fields[i].orig = fm->entries[i].key;
    fields[i].canon = canon;
    *n = i + 1;
  }
  return fields;
}

static bool nullish(voxgig_value* v) {
  return v_is_noval(v) || v_is_null(v);
}

/* The request data with each field given only under its original name copied
   to its canonical name, which the transform reads. */
static voxgig_value* canonical_data(voxgig_value* data, BodyField* fields, size_t n) {
  if (NULL == fields || !voxgig_is_map(data)) return data;
  voxgig_value* out = NULL;
  for (size_t i = 0; i < n; i++) {
    voxgig_value* given = getp(data, fields[i].orig);
    voxgig_value* canon = getp(data, fields[i].canon);
    if (strcmp(fields[i].orig, fields[i].canon) != 0 && nullish(canon) && !nullish(given)) {
      if (NULL == out) {
        out = voxgig_new_map();
        voxgig_map* dm = voxgig_as_map(data);
        for (size_t j = 0; j < dm->len; j++) {
          setp(out, dm->entries[j].key, v_share(dm->entries[j].value));
        }
      }
      setp(out, fields[i].canon, v_share(given));
    }
    voxgig_release(given);
    voxgig_release(canon);
  }
  return NULL == out ? data : out;
}

static bool names_arg(voxgig_value* point, const char* key) {
  static const char* KINDS[] = { "params", "header", "cookie", "query" };
  bool found = false;
  for (size_t k = 0; k < 4 && !found; k++) {
    voxgig_value* defs = getpath2(point, "args", KINDS[k]);
    if (voxgig_is_list(defs)) {
      voxgig_list* dl = voxgig_as_list(defs);
      for (size_t i = 0; i < dl->len && !found; i++) {
        voxgig_value* name = getp(dl->items[i], "name");
        voxgig_value* orig = getp(dl->items[i], "orig");
        found = v_str_eq(name, key) || v_str_eq(orig, key);
        voxgig_release(name);
        voxgig_release(orig);
      }
    }
    voxgig_release(defs);
  }
  return found;
}

/* Whether a key is a name, in either spelling, of a point's arguments or its
   id alias. */
static bool point_name(voxgig_value* point, const char* key) {
  if (names_arg(point, key)) return true;
  voxgig_value* alias = getp(point, "alias");
  bool found = false;
  if (voxgig_is_map(alias)) {
    voxgig_map* am = voxgig_as_map(alias);
    for (size_t i = 0; i < am->len && !found; i++) {
      found = strcmp(am->entries[i].key, key) == 0 || v_str_eq(am->entries[i].value, key);
    }
  }
  voxgig_release(alias);
  return found;
}

static bool field_name(BodyField* fields, size_t n, const char* key) {
  for (size_t i = 0; i < n; i++) {
    if (strcmp(fields[i].orig, key) == 0 || strcmp(fields[i].canon, key) == 0) return true;
  }
  return false;
}

static bool canon_name(BodyField* fields, size_t n, const char* key) {
  for (size_t i = 0; i < n; i++) {
    if (strcmp(fields[i].canon, key) == 0) return true;
  }
  return false;
}

/* The request data read the way the transform reads it, holding each field of
   a flat transform under its canonical name only. Takes `data`, a map the
   caller owns, and returns it or the copy that replaces it. */
voxgig_value* canonical_request(voxgig_value* point, voxgig_value* data) {
  voxgig_value* transform = to_map(getp(point, "transform"));
  if (v_is_noval(transform) || !voxgig_is_map(data)) return data;
  size_t n = 0;
  BodyField* fields = body_fields(getp(transform, "req"), &n);
  if (NULL == fields) return data;
  voxgig_value* out = canonical_data(data, fields, n);
  if (out != data) voxgig_release(data);
  for (size_t i = 0; i < n; i++) {
    if (!canon_name(fields, n, fields[i].orig)) voxgig_map_erase(voxgig_as_map(out), fields[i].orig);
  }
  free_fields(fields, n);
  return out;
}

/* A field the point neither sends nor routes keeps the name the caller gave. */
static voxgig_value* pass_through(voxgig_value* point, voxgig_value* data, voxgig_value* body,
                                  BodyField* fields, size_t n) {
  voxgig_value* kind = getpath2(point, "body", "kind");
  bool coded = v_str_eq(kind, "form") || v_str_eq(kind, "multipart");
  voxgig_release(kind);
  if (NULL == fields || coded || !voxgig_is_map(data) || !voxgig_is_map(body)) return body;
  voxgig_map* dm = voxgig_as_map(data);
  for (size_t i = 0; i < dm->len; i++) {
    const char* key = dm->entries[i].key;
    if ('$' == key[0] || field_name(fields, n, key) || point_name(point, key)) continue;
    voxgig_value* have = getp(body, key);
    bool has = !v_is_noval(have);
    voxgig_release(have);
    if (!has) setp(body, key, v_share(dm->entries[i].value));
  }
  return body;
}

voxgig_value* transform_request_util(Context* ctx) {
  Spec* spec = ctx->spec;
  voxgig_value* point = ctx->point;

  if (spec) spec_set_step(spec, "reqform");

  voxgig_value* routed = NULL == point ? NULL : routed_args(ctx);
  voxgig_value* data = NULL == routed ? ctx->reqdata : omit_keys(ctx->reqdata, routed);
  if (NULL != routed) voxgig_release(routed);

  voxgig_value* transform = to_map(getp(point, "transform"));
  if (v_is_noval(transform)) return strip_action(data);

  voxgig_value* reqform = getp(transform, "req");
  if (v_is_noval(reqform) || v_is_null(reqform)) return strip_action(data);

  voxgig_value* path = form_path(reqform);
  if (NULL != path) {
    /* A copy, since a step or a hook may write into the body. */
    voxgig_value* given = cmap(1, "reqdata", v_share(data));
    return strip_action(v_clone(voxgig_getpath(given, path, NULL)));
  }

  size_t nfields = 0;
  BodyField* fields = body_fields(reqform, &nfields);
  voxgig_value* store = cmap(1, "reqdata", v_share(canonical_data(data, fields, nfields)));
  /* Return the transform result verbatim, as the ts reference does. Falling
     back to ctx->reqdata meant a reqform naming a path that does not resolve
     sent the WHOLE request data instead of nothing. */
  voxgig_value* body = pass_through(point, data, voxgig_transform(store, reqform, NULL), fields, nfields);
  if (NULL != fields) free_fields(fields, nfields);
  return strip_action(body);
}
