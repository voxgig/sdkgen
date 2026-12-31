// make_url utility (mirrors utility/make_url.rs). Returns a malloc'd URL.

#include "scope.h"

#include <stdio.h>   // snprintf
#include <stdlib.h>
#include <string.h>

// Append `add` to a heap string `*buf` (realloc), returns new buffer.
static char* str_append(char* buf, const char* add) {
  size_t bl = buf ? strlen(buf) : 0;
  size_t al = strlen(add);
  char* nb = (char*)realloc(buf, bl + al + 1);
  memcpy(nb + bl, add, al + 1);
  return nb;
}

// The {name} placeholders in a text, joined with a comma, malloc'd, or NULL
// when there are none.
static char* placeholders(const char* text) {
  char* out = NULL;
  const char* at = text;
  while (*at) {
    size_t n = '{' == *at ? strcspn(at + 1, "{}/") : 0;
    if (0 < n && '}' == at[1 + n]) {
      if (NULL != out) out = str_append(out, ", ");
      size_t ol = NULL == out ? 0 : strlen(out);
      out = (char*)realloc(out, ol + n + 3);
      memcpy(out + ol, at, n + 2);
      out[ol + n + 2] = '\0';
      at += n + 2;
    }
    else {
      at++;
    }
  }
  return out;
}

// Whether a URL holds the {name} placeholder of a parameter.
static bool holds_param(const char* url, const char* key) {
  size_t n = strlen(key);
  for (const char* at = strchr(url, '{'); NULL != at; at = strchr(at + 1, '{')) {
    if (0 == strncmp(at + 1, key, n) && '}' == at[1 + n]) return true;
  }
  return false;
}

// A text escaped for a URL, malloc'd.
static char* url_esc_text(const char* text) {
  char* out = voxgig_escurl(v_str(text));
  return NULL == out ? strdup("") : out;
}

// A query value escaped for a URL, malloc'd.
static char* url_esc_value(voxgig_value* val) {
  if (v_is_null(val)) return strdup("");
  char* text = wire_text(val);
  char* out = url_esc_text(NULL == text ? "" : text);
  free(text);
  return out;
}

// What the simple style sends of a value, each item escaped, malloc'd, or NULL
// where it sends none.
static char* url_esc_items(voxgig_value* val, const char* delimiter) {
  voxgig_strvec items = simple_items(val);
  char* out = NULL;
  for (size_t i = 0; i < items.len; i++) {
    char* text = url_esc_text(items.data[i]);
    out = str_append(str_append(out, 0 == i ? "" : delimiter), text);
    free(text);
  }
  voxgig_strvec_free(&items);
  return out;
}

static const char* url_query_delimiter(const char* style) {
  if (0 == strcmp(style, "spaceDelimited")) return "%20";
  if (0 == strcmp(style, "pipeDelimited")) return "%7C";
  if (0 == strcmp(style, "tabDelimited")) return "%09";
  return ",";
}

// The point's query argument that travels under key: by its orig, else its name.
static voxgig_value* url_query_arg(voxgig_value* point, const char* key) {
  voxgig_value* aquery = NULL == point ? NULL : getpath2(point, "args", "query");
  if (!voxgig_is_list(aquery)) return NULL;
  voxgig_list* ql = voxgig_as_list(aquery);
  const char* fields[2] = {"orig", "name"};
  for (int f = 0; f < 2; f++) {
    for (size_t i = 0; i < ql->len; i++) {
      voxgig_value* wire = getp(ql->items[i], fields[f]);
      if (voxgig_is_string(wire) && 0 == strcmp(voxgig_as_string(wire), key)) return ql->items[i];
    }
  }
  return NULL;
}

// Appends name=value after the separator, and frees both.
static char* url_append_pair(char* url, const char** qsep, char* name, char* value) {
  url = str_append(url, *qsep);
  url = str_append(url, name);
  url = str_append(url, "=");
  url = str_append(url, value);
  *qsep = "&";
  free(name);
  free(value);
  return url;
}

// Appends the pairs that brackets send for a value.
static char* url_append_deep(char* url, const char** qsep, const char* name, voxgig_value* val) {
  voxgig_list* pairs = voxgig_as_list(deep_pairs(name, val));
  for (size_t i = 0; i < pairs->len; i++) {
    voxgig_list* pair = voxgig_as_list(pairs->items[i]);
    url = url_append_pair(url, qsep, url_esc_text(voxgig_as_string(pair->items[0])),
                          url_esc_value(pair->items[1]));
  }
  return url;
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing. A list of
// plain values under a name of a deepObject's map is one pair, with commas.
static char* url_append_query(char* url, const char** qsep, voxgig_value* point,
                              const char* key, voxgig_value* val) {
  bool is_list = voxgig_is_list(val);
  bool is_map = voxgig_is_map(val);
  if (!is_list && !is_map) return url_append_pair(url, qsep, url_esc_text(key), url_esc_value(val));
  voxgig_value* arg = url_query_arg(point, key);
  voxgig_value* style_v = NULL == arg ? NULL : getp(arg, "style");
  const char* style = voxgig_is_string(style_v) ? voxgig_as_string(style_v) : "form";
  voxgig_value* explode_v = NULL == arg ? NULL : getp(arg, "explode");
  bool explode = voxgig_is_bool(explode_v) ? voxgig_as_bool(explode_v) : 0 == strcmp(style, "form");
  bool deep = 0 == strcmp(style, "deepObject");
  if (deep && is_list) return url_append_deep(url, qsep, key, val);
  voxgig_strvec keys;
  voxgig_strvec_init(&keys);
  if (is_map) keys = voxgig_keysof(val);
  size_t n = is_list ? voxgig_as_list(val)->len : keys.len;
  char* joined = NULL;
  for (size_t i = 0; i < n; i++) {
    const char* k = is_map ? keys.data[i] : NULL;
    voxgig_value* v = is_map ? getp(val, k) : voxgig_as_list(val)->items[i];
    if (deep) {
      size_t size = strlen(key) + strlen(k) + 3;
      char* name = (char*)malloc(size);
      snprintf(name, size, "%s[%s]", key, k);
      bool flat = is_flat(v);
      char* text = flat ? url_esc_items(v, "%2C") : v_is_noval(v) ? strdup("") : NULL;
      if (NULL != text) url = url_append_pair(url, qsep, url_esc_text(name), text);
      else if (!flat) url = url_append_deep(url, qsep, name, v);
      free(name);
    }
    else if (explode) {
      url = url_append_pair(url, qsep, url_esc_text(is_list ? key : k), url_esc_value(v));
    }
    else {
      if (is_map) {
        char* ek = url_esc_text(k);
        if (NULL != joined) joined = str_append(joined, url_query_delimiter(style));
        joined = str_append(joined, ek);
        free(ek);
      }
      char* ev = url_esc_value(v);
      if (NULL != joined) joined = str_append(joined, url_query_delimiter(style));
      joined = str_append(joined, ev);
      free(ev);
    }
  }
  voxgig_strvec_free(&keys);
  if (NULL != joined) url = url_append_pair(url, qsep, url_esc_text(key), joined);
  return url;
}

void part_url(const char* url, size_t* route, size_t* query) {
  *route = strcspn(url, "?#");
  *query = strcspn(url + *route, "#");
}

char* make_url_util(Context* ctx, PNError** err) {
  *err = NULL;
  Spec* spec = ctx->spec;
  if (!spec) {
    *err = context_make_error(ctx, "url_no_spec", "Expected context spec property to be defined.");
    return NULL;
  }
  SdkResult* result = ctx->result;
  if (!result) {
    *err = context_make_error(ctx, "url_no_result", "Expected context result property to be defined.");
    return NULL;
  }

  // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
  const char* path = NULL == spec->path ? "" : spec->path;
  size_t rlen, qlen;
  part_url(path, &rlen, &qlen);
  char* tail = strdup(path + rlen);
  char* route = strdup(path);
  route[rlen] = '\0';

  // join([base, prefix, route, suffix], "/", url=true)
  voxgig_value* parts = clist(4, v_str(spec->base), v_str(spec->prefix),
                              v_str(route), v_str(spec->suffix));
  voxgig_value* sep = v_str("/");
  char* joined = voxgig_join_v(parts, sep, v_bool(true));
  char* url = str_append(NULL, joined ? joined : "");
  free(joined);
  if (spec->followed) {
    const char* base = NULL == spec->base ? "" : spec->base;
    const char* rest = '/' == route[0] ? route + 1 : route;
    while ('\0' == base[0] && '/' == rest[0]) rest++;
    free(url);
    url = str_append(str_append(str_append(NULL, base), "/"), rest);
  }
  free(route);

  // A route ending in a slash keeps it, as defined or as passed to direct(), for
  // Django, and a host with no path takes /, or luasocket reads a query as the host.
  // A followed link keeps its own ending, whatever the route's.
  voxgig_value* orig = getp(ctx->point, "orig");
  if (NULL == spec->suffix || '\0' == spec->suffix[0]) {
    const char* o = !spec->followed && voxgig_is_string(orig) ? voxgig_as_string(orig) : "";
    size_t olen = strcspn(o, "?#"), ulen = strlen(url);
    if (((0 < olen && '/' == o[olen - 1]) || (0 < rlen && '/' == path[rlen - 1])) &&
        (0 == ulen || '/' != url[ulen - 1])) {
      url = str_append(url, "/");
    }
  }
  const char* authority = strstr(url, "://");
  if (NULL != authority && url < authority && NULL == strpbrk(authority + 3, "/?#")) {
    url = str_append(url, "/");
  }

  bool handled = through_handle(ctx);
  voxgig_value* resmatch = handled ? map_copied(ctx->mtch) : voxgig_new_map();

  // Path params substitution.
  if (voxgig_is_map(spec->params)) {
    voxgig_map* pm = voxgig_as_map(spec->params);
    for (size_t i = 0; i < pm->len; i++) {
      const char* key = pm->entries[i].key;
      voxgig_value* val = pm->entries[i].value;
      char* fill = url_esc_items(val, ",");
      if (NULL != fill) {
        // pattern: \{escaped_key\}
        char* esc_key = voxgig_escre(v_str(key));
        char pat[512];
        snprintf(pat, sizeof(pat), "\\{%s\\}", esc_key ? esc_key : key);
        free(esc_key);
        // A whole . or .. in the route is a dot segment, which moves the request to another one.
        if (holds_param(url, key) && (0 == strcmp(fill, ".") || 0 == strcmp(fill, ".."))) {
          char buf[512];
          snprintf(buf, sizeof(buf), "URL path parameter %s cannot be \"%s\".", key, fill);
          free(fill);
          free(tail);
          free(url);
          *err = context_make_error(ctx, "url_param_invalid", buf);
          return NULL;
        }
        char* newurl = voxgig_re_replace(pat, url, fill);
        char* newtail = voxgig_re_replace(pat, tail, fill);
        free(fill);
        if (newurl) { free(url); url = newurl; }
        if (newtail) { free(tail); tail = newtail; }
        setp(resmatch, key, v_share(val));
      }
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  size_t blen = NULL == spec->base ? 0 : strlen(spec->base);
  while (0 < blen && '/' == spec->base[blen - 1]) blen--;
  bool based = 0 == strncmp(url, NULL == spec->base ? "" : spec->base, blen);
  char* filled = str_append(str_append(NULL, based ? url + blen : url), tail);
  char* unfilled = placeholders(filled);
  free(filled);
  if (NULL != unfilled) {
    char buf[512];
    snprintf(buf, sizeof(buf), "URL path has no value for %s.", unfilled);
    free(unfilled);
    free(tail);
    free(url);
    *err = context_make_error(ctx, "url_param_missing", buf);
    return NULL;
  }

  // Query string.
  part_url(tail, &rlen, &qlen);
  char* fragment = strdup(tail + qlen);
  tail[qlen] = '\0';
  url = str_append(url, tail);
  const char* qsep = 0 == qlen ? "?" : NULL != strchr("?&", tail[qlen - 1]) ? "" : "&";
  if (voxgig_is_map(spec->query)) {
    voxgig_map* qm = voxgig_as_map(spec->query);
    for (size_t i = 0; i < qm->len; i++) {
      const char* key = qm->entries[i].key;
      voxgig_value* val = qm->entries[i].value;
      if (!v_is_noval(val) && !v_is_null(val)) {
        // A name that a followed link repeats goes out as the link has it.
        url = url_append_query(url, &qsep, spec->followed ? NULL : ctx->point, key, val);
        // Sent with the request, never recorded as the entity's match.
        if (!handled && !spec_authquery_has(spec, key)) setp(resmatch, key, v_share(val));
      }
    }
  }

  url = str_append(url, fragment);
  free(fragment);
  free(tail);

  result->resmatch = resmatch;
  return url;
}
