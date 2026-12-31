// prepare_headers utility (mirrors utility/prepare_headers.rs).

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool same_name(const char* a, const char* b) {
  return 0 == ascii_casecmp(a, b);
}

// Appends a part to a joined string, growing it.
static void join_part(char** text, size_t* len, const char* sep, const char* part) {
  size_t plen = strlen(part);
  size_t slen = 0 < *len ? strlen(sep) : 0;
  char* grown = (char*)realloc(*text, *len + slen + plen + 1);
  if (slen) memcpy(grown + *len, sep, slen);
  memcpy(grown + *len + slen, part, plen);
  *len += slen + plen;
  grown[*len] = '\0';
  *text = grown;
}

// Some text without the blanks around it, malloc'd.
static char* trimmed(const char* text, size_t len) {
  while (0 < len && ascii_space((unsigned char)*text)) text++, len--;
  while (0 < len && ascii_space((unsigned char)text[len - 1])) len--;
  char* out = (char*)malloc(len + 1);
  memcpy(out, text, len);
  out[len] = '\0';
  return out;
}

static bool given(voxgig_value* val) {
  return !v_is_noval(val) && !v_is_null(val);
}

static voxgig_map* map_of(voxgig_value* val) {
  return voxgig_is_map(val) ? voxgig_as_map(val) : NULL;
}

char* wire_text(voxgig_value* val) {
  if (!voxgig_isnode(val)) return voxgig_stringify(val, -1);
  return voxgig_jsonify(val, cmap(1, "indent", v_int(0)));
}

// A value's text, percent-encoded, as a new string.
static char* esc_text(voxgig_value* val) {
  char* text = wire_text(val);
  char* out = voxgig_escurl(voxgig_new_string(text));
  free(text);
  return out;
}

static void push_item(voxgig_strvec* out, voxgig_value* val) {
  if (!given(val)) return;
  char* text = wire_text(val);
  voxgig_strvec_push(out, text);
  free(text);
}

voxgig_strvec simple_items(voxgig_value* val) {
  voxgig_strvec out = { 0 };
  if (voxgig_is_map(val)) {
    voxgig_strvec keys = voxgig_keysof(val);
    for (size_t i = 0; i < keys.len; i++) {
      voxgig_value* item = getp(val, keys.data[i]);
      if (given(item)) voxgig_strvec_push(&out, keys.data[i]);
      push_item(&out, item);
    }
    voxgig_strvec_free(&keys);
  } else if (voxgig_is_list(val)) {
    voxgig_list* items = voxgig_as_list(val);
    for (size_t i = 0; i < items->len; i++) push_item(&out, items->items[i]);
  } else {
    push_item(&out, val);
  }
  return out;
}

char* header_text(const char* name, voxgig_value* val) {
  voxgig_strvec items = simple_items(val);
  char* out = strdup(0 < items.len ? items.data[0] : "");
  for (size_t i = 1; i < items.len; i++) {
    size_t len = strlen(out);
    out = (char*)realloc(out, len + 2 + strlen(items.data[i]) + 1);
    strcpy(out + len, same_name(name, "cookie") ? "; " : ",");
    strcat(out + len, items.data[i]);
  }
  voxgig_strvec_free(&items);
  return out;
}

static voxgig_value* header_value(const char* name, voxgig_value* val) {
  char* text = header_text(name, val);
  return voxgig_new_string_take(text, strlen(text));
}

static char* name_value(const char* name, const char* value) {
  size_t len = strlen(name) + 1 + strlen(value);
  char* pair = (char*)malloc(len + 1);
  snprintf(pair, len + 1, "%s=%s", name, value);
  return pair;
}

// Adds the cookies a header sends, less the named ones: a cookie is one
// ;-delimited piece, whatever its value holds.
static void cookie_keep(voxgig_strvec* out, const char* header, const voxgig_strvec* names) {
  for (const char* text = header; '\0' != *text;) {
    size_t plen = strcspn(text, ";");
    char* cookie = trimmed(text, plen);
    char* name = trimmed(cookie, strcspn(cookie, "="));
    if ('\0' != *cookie && !names_hold(names, "cookie", name)) voxgig_strvec_push(out, cookie);
    free(name);
    free(cookie);
    text += plen + (';' == text[plen] ? 1 : 0);
  }
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
static char* cookie_pair(const char* wire, voxgig_value* val) {
  char* joined = NULL;
  size_t jlen = 0;
  if (voxgig_is_list(val)) {
    voxgig_list* items = voxgig_as_list(val);
    for (size_t i = 0; i < items->len; i++) {
      char* text = esc_text(items->items[i]);
      char* pair = name_value(wire, text);
      join_part(&joined, &jlen, "; ", pair);
      free(pair);
      free(text);
    }
  } else if (voxgig_is_map(val)) {
    voxgig_strvec keys = voxgig_keysof(val);
    for (size_t i = 0; i < keys.len; i++) {
      char* name = voxgig_escurl(voxgig_new_string(keys.data[i]));
      char* text = esc_text(getp(val, keys.data[i]));
      char* pair = name_value(name, text);
      join_part(&joined, &jlen, "; ", pair);
      free(pair);
      free(text);
      free(name);
    }
    voxgig_strvec_free(&keys);
  } else {
    char* text = esc_text(val);
    joined = name_value(wire, text);
    free(text);
  }
  if (NULL == joined) {
    joined = (char*)malloc(1);
    joined[0] = '\0';
  }
  return joined;
}

char* header_lower(const char* name) {
  char* out = strdup(name);
  for (char* c = out; '\0' != *c; c++) *c = (char)ascii_lower((unsigned char)*c);
  return out;
}

// A name after the place it is sent in, malloc'd. A header's has no case; a
// cookie's and a query parameter's have one.
static char* placed_name(const char* where, const char* name) {
  char* own = 0 == strcmp("header", where) ? header_lower(name) : strdup(name);
  char* out = NULL;
  size_t len = 0;
  join_part(&out, &len, "", where);
  join_part(&out, &len, ":", own);
  free(own);
  return out;
}

// The name itself, of one sent in this place; else NULL.
static const char* placed_in(const char* name, const char* where) {
  size_t len = strlen(where);
  return 0 == strncmp(name, where, len) && ':' == name[len] ? name + len + 1 : NULL;
}

static bool holds(const voxgig_strvec* names, const char* name) {
  for (size_t i = 0; NULL != names && i < names->len; i++) {
    if (0 == strcmp(names->data[i], name)) return true;
  }
  return false;
}

void names_add(voxgig_strvec* names, const char* where, const char* name) {
  char* full = placed_name(where, name);
  voxgig_strvec_push(names, full);
  free(full);
}

bool names_hold(const voxgig_strvec* names, const char* where, const char* name) {
  char* full = placed_name(where, name);
  bool held = holds(names, full);
  free(full);
  return held;
}

// Removes every header of the name, whatever its case.
void drop_header(voxgig_value* headers, const char* name) {
  voxgig_map* hm = voxgig_is_map(headers) ? voxgig_as_map(headers) : NULL;
  for (size_t j = NULL == hm ? 0 : hm->len; j > 0; j--) {
    if (same_name(hm->entries[j - 1].key, name)) {
      voxgig_delprop(headers, voxgig_new_string(hm->entries[j - 1].key));
    }
  }
}

// A map's own copy, and an empty one of any other value.
voxgig_value* map_copied(voxgig_value* val) {
  voxgig_value* out = voxgig_new_map();
  voxgig_map* m = map_of(val);
  for (size_t i = 0; NULL != m && i < m->len; i++) setp(out, m->entries[i].key, v_share(m->entries[i].value));
  return out;
}

// The control of a direct call, with the headers it passes beside it over the control's own.
voxgig_value* direct_ctrl(voxgig_value* fetchargs) {
  voxgig_value* ctrl = map_copied(getp(fetchargs, "ctrl"));
  voxgig_value* own = getp(fetchargs, "headers");
  if (voxgig_is_map(own)) {
    voxgig_value* headers = map_copied(getp(ctrl, "headers"));
    voxgig_map* m = voxgig_as_map(own);
    for (size_t i = 0; i < m->len; i++) drop_header(headers, m->entries[i].key);
    for (size_t i = 0; i < m->len; i++) setp(headers, m->entries[i].key, v_share(m->entries[i].value));
    setp(ctrl, "headers", headers);
  }
  return ctrl;
}

// The cookies these headers send, however the header is spelled, less the
// named ones.
voxgig_strvec sent_cookies(voxgig_value* headers, const voxgig_strvec* names) {
  voxgig_strvec cookies = { 0 };
  voxgig_map* hm = map_of(headers);
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    voxgig_value* val = hm->entries[i].value;
    if (same_name(hm->entries[i].key, "cookie") && voxgig_is_string(val)) {
      cookie_keep(&cookies, voxgig_as_string(val), names);
    }
  }
  return cookies;
}

static void set_cookies(voxgig_value* headers, const voxgig_strvec* cookies) {
  drop_header(headers, "cookie");
  char* joined = NULL;
  size_t len = 0;
  for (size_t i = 0; i < cookies->len; i++) join_part(&joined, &len, "; ", cookies->data[i]);
  if (NULL != joined) setp(headers, "cookie", voxgig_new_string(joined));
  free(joined);
}

void set_cookie(voxgig_value* headers, const char* name, const char* value) {
  voxgig_strvec own = { 0 };
  names_add(&own, "cookie", name);
  voxgig_strvec cookies = sent_cookies(headers, &own);
  char* pair = name_value(name, value);
  voxgig_strvec_push(&cookies, pair);
  set_cookies(headers, &cookies);
  free(pair);
  voxgig_strvec_free(&cookies);
  voxgig_strvec_free(&own);
}

// The cookies an argument sends.
static voxgig_strvec arg_cookies(voxgig_list* arg) {
  voxgig_strvec cookies = { 0 };
  char* pair = cookie_pair(voxgig_as_string(arg->items[1]), arg->items[2]);
  cookie_keep(&cookies, pair, NULL);
  free(pair);
  return cookies;
}

static char* unescaped(const char* text) {
  char* out = strdup(text);
  size_t len = 0;
  for (const char* c = text; '\0' != *c; c++) {
    if ('%' == *c && ascii_xdigit((unsigned char)c[1]) && ascii_xdigit((unsigned char)c[2])) {
      const char hex[3] = { c[1], c[2], '\0' };
      out[len++] = (char)strtol(hex, NULL, 16);
      c += 2;
    } else {
      out[len++] = *c;
    }
  }
  out[len] = '\0';
  return out;
}

// The names, decoded, and the values of the query a path holds, in turn.
static voxgig_strvec path_query(const char* path) {
  voxgig_strvec out = { 0 };
  size_t route, qlen;
  part_url(path, &route, &qlen);
  const char* end = path + route + qlen;
  for (const char* pair = path + route + 1; pair < end;) {
    size_t plen = strcspn(pair, "&#");
    size_t nlen = strcspn(pair, "=&#");
    char* raw = trimmed(pair, nlen);
    char* name = unescaped(raw);
    char* value = nlen < plen ? trimmed(pair + nlen + 1, plen - nlen - 1) : strdup("");
    if (0 < plen) {
      voxgig_strvec_push(&out, name);
      voxgig_strvec_push(&out, value);
    }
    free(raw);
    free(name);
    free(value);
    pair += plen + 1;
  }
  return out;
}

static void add_cookies(voxgig_strvec* names, const voxgig_strvec* cookies) {
  for (size_t i = 0; i < cookies->len; i++) {
    char* name = trimmed(cookies->data[i], strcspn(cookies->data[i], "="));
    names_add(names, "cookie", name);
    free(name);
  }
}

static void add_names_in(voxgig_strvec* names, voxgig_value* headers, voxgig_value* query, const char* path) {
  voxgig_strvec cookies = sent_cookies(headers, NULL);
  add_cookies(names, &cookies);
  voxgig_strvec_free(&cookies);
  voxgig_map* hm = map_of(headers);
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    if (given(hm->entries[i].value)) names_add(names, "header", hm->entries[i].key);
  }
  voxgig_map* qm = map_of(query);
  for (size_t i = 0; NULL != qm && i < qm->len; i++) {
    if (given(qm->entries[i].value)) names_add(names, "query", qm->entries[i].key);
  }
  voxgig_strvec pairs = path_query(NULL == path ? "" : path);
  for (size_t i = 0; i < pairs.len; i += 2) names_add(names, "query", pairs.data[i]);
  voxgig_strvec_free(&pairs);
}

// A call's own headers, each value as the text that goes out. A null stays,
// since it drops the client's header of its name.
static voxgig_value* call_headers(Context* ctx) {
  voxgig_value* out = map_copied(NULL == ctx->ctrl ? NULL : ctx->ctrl->headers);
  voxgig_map* hm = voxgig_as_map(out);
  for (size_t i = 0; i < hm->len; i++) {
    voxgig_value* val = hm->entries[i].value;
    if (given(val) && !voxgig_is_string(val)) setp(out, hm->entries[i].key, header_value(hm->entries[i].key, val));
  }
  return out;
}

// The arguments given for one location. One that the entity's match holds gives
// way to the call's own headers.
static voxgig_value* carried_args(Context* ctx, const char* kind) {
  voxgig_value* headers = call_headers(ctx);
  voxgig_strvec own = { 0 };
  voxgig_strvec cookies = sent_cookies(headers, NULL);
  add_cookies(&own, &cookies);
  voxgig_strvec_free(&cookies);
  voxgig_map* hm = map_of(headers);
  for (size_t i = 0; NULL != hm && i < hm->len; i++) names_add(&own, "header", hm->entries[i].key);

  voxgig_value* out = voxgig_new_list();
  voxgig_value* args = call_args(ctx, kind);
  voxgig_list* al = voxgig_as_list(args);
  for (size_t i = 0; i < al->len; i++) {
    voxgig_list* arg = voxgig_as_list(al->items[i]);
    if (given(arg->items[2]) && !(voxgig_as_bool(arg->items[3]) &&
                                  names_hold(&own, kind, voxgig_as_string(arg->items[1])))) {
      voxgig_list_push(voxgig_as_list(out), v_share(al->items[i]));
    }
  }
  voxgig_strvec_free(&own);
  return out;
}

// The names a call passes itself: in its headers, in the header and cookie
// arguments its operation declares, and in the query of a direct call or of
// the path. A query argument gives way to the client's credential: the types
// name it, so a call may pass a placeholder there.
voxgig_strvec own_names(Context* ctx) {
  static const char* const places[] = { "header", "cookie" };
  voxgig_strvec own = { 0 };
  for (size_t p = 0; p < 2; p++) {
    voxgig_value* args = carried_args(ctx, places[p]);
    voxgig_list* al = voxgig_as_list(args);
    for (size_t i = 0; i < al->len; i++) {
      voxgig_list* arg = voxgig_as_list(al->items[i]);
      if (1 == p) {
        voxgig_strvec cookies = arg_cookies(arg);
        add_cookies(&own, &cookies);
        voxgig_strvec_free(&cookies);
      } else {
        names_add(&own, places[p], voxgig_as_string(arg->items[1]));
      }
    }
  }
  voxgig_value* direct = ctx_out_extra_get(ctx, "direct");
  const char* path = get_str(direct, "path");
  add_names_in(&own, call_headers(ctx), getp(direct, "query"),
               NULL == path ? get_str(ctx->point, "orig") : path);
  return own;
}

// The names what the request carries is sent under.
voxgig_strvec sent_names(Context* ctx) {
  voxgig_strvec sent = { 0 };
  add_names_in(&sent, ctx->spec->headers, ctx->spec->query, ctx->spec->path);
  return sent;
}

static void add_scheme_name(voxgig_strvec* names, const char* where, voxgig_value* name) {
  if (voxgig_is_string(name) && '\0' != voxgig_as_string(name)[0]) {
    names_add(names, where, voxgig_as_string(name));
  }
}

static void add_scheme_names(voxgig_strvec* names, Context* ctx, voxgig_value** schemes, size_t n, bool lone) {
  for (size_t i = 0; i < n; i++) {
    voxgig_value* auth = getp(schemes[i], "auth");
    const char* in = get_str(auth, "in");
    const char* where = NULL == in || '\0' == in[0] ? "header" : in;
    if (v_str_eq(getp(schemes[i], "kind"), "hmac")) {
      add_scheme_name(names, "header", getp(getp(schemes[i], "hmac"), "header"));
    } else {
      add_scheme_name(names, where, getp(auth, "name"));
      if (lone) add_scheme_name(names, where, option_value(ctx, option_entry("auth.name")));
    }
  }
}

static void add_set_names(voxgig_strvec* names, Context* ctx, voxgig_value* set, bool lone) {
  voxgig_value* schemes = getp(set, "scheme");
  if (!v_is_list(schemes)) return;
  voxgig_list* sl = voxgig_as_list(schemes);
  add_scheme_names(names, ctx, sl->items, sl->len, lone && 1 == sl->len);
}

// The names the first sets of the API, at most this many, and the client's own
// set send a credential under.
voxgig_strvec credential_names(Context* ctx, size_t most) {
  voxgig_strvec names = { 0 };
  add_set_names(&names, ctx, option_declared_set(ctx), true);
  voxgig_value* sets = getp(ctx->config, "sets");
  for (size_t i = 0; v_is_list(sets) && i < most && i < voxgig_as_list(sets)->len; i++) {
    add_set_names(&names, ctx, voxgig_as_list(sets)->items[i], false);
  }
  return names;
}

// Whether one of these names is one the scheme sends under.
bool scheme_carried(Context* ctx, voxgig_value* scheme, bool lone, const voxgig_strvec* names) {
  voxgig_strvec own = { 0 };
  add_scheme_names(&own, ctx, &scheme, 1, lone);
  bool carried = false;
  for (size_t i = 0; i < own.len && !carried; i++) carried = holds(names, own.data[i]);
  voxgig_strvec_free(&own);
  return carried;
}

// Beside a credential of the client's, what the caller set under a scheme's
// name stays only where the call passes it or its scheme lacks a credential.
// Takes the rest out of the headers, and returns the query parameters that go.
voxgig_strvec drop_caller(Context* ctx, voxgig_value* headers, const voxgig_strvec* own,
                          voxgig_value** lacking, size_t nlacking) {
  voxgig_value* schemes = getp(option_declared_set(ctx), "scheme");
  voxgig_strvec kept = { 0 }, cookies = { 0 }, query = { 0 };
  add_scheme_names(&kept, ctx, lacking, nlacking, v_is_list(schemes) && 1 == voxgig_as_list(schemes)->len);
  voxgig_strvec names = credential_names(ctx, 1);
  for (size_t i = 0; i < names.len; i++) {
    const char* name = names.data[i];
    if (holds(own, name) || holds(&kept, name)) continue;
    const char* header = placed_in(name, "header");
    const char* param = placed_in(name, "query");
    if (NULL != header) drop_header(headers, header);
    else if (NULL != param) voxgig_strvec_push(&query, param);
    else voxgig_strvec_push(&cookies, name);
  }
  voxgig_strvec sent = sent_cookies(headers, NULL);
  voxgig_strvec left = sent_cookies(headers, &cookies);
  if (left.len < sent.len) set_cookies(headers, &left);
  voxgig_strvec_free(&left);
  voxgig_strvec_free(&sent);
  voxgig_strvec_free(&names);
  voxgig_strvec_free(&cookies);
  voxgig_strvec_free(&kept);
  return query;
}

static void register_value(Context* ctx, const voxgig_strvec* names, const char* where, const char* name,
                           voxgig_value* val) {
  if (!given(val) || !names_hold(names, where, name)) return;
  char* text = wire_text(val);
  clean_add_util(ctx, text);
  free(text);
}

// A value as sent, and decoded.
static void register_text(Context* ctx, const voxgig_strvec* names, const char* where, const char* name,
                          const char* value) {
  if (!names_hold(names, where, name)) return;
  char* plain = unescaped(value);
  clean_add_util(ctx, value);
  clean_add_util(ctx, plain);
  free(plain);
}

// A value the caller sends under a scheme's name is a credential: a redirect
// to another origin and a cleaned copy drop only what the registry knows. A
// parameter the call does not pass itself may yet give way to what the secrets
// feature resolves, so that feature registers those it leaves.
void register_caller(Context* ctx, const voxgig_strvec* own) {
  Spec* spec = ctx->spec;
  voxgig_strvec names = credential_names(ctx, SIZE_MAX);
  voxgig_map* hm = map_of(spec->headers);
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    register_value(ctx, &names, "header", hm->entries[i].key, hm->entries[i].value);
  }
  voxgig_strvec cookies = sent_cookies(spec->headers, NULL);
  for (size_t i = 0; i < cookies.len; i++) {
    const char* cookie = cookies.data[i];
    size_t nlen = strcspn(cookie, "=");
    char* name = trimmed(cookie, nlen);
    char* value = '=' == cookie[nlen] ? trimmed(cookie + nlen + 1, strlen(cookie + nlen + 1)) : strdup("");
    register_text(ctx, &names, "cookie", name, value);
    free(name);
    free(value);
  }
  voxgig_strvec_free(&cookies);
  bool resolves = feature_on(ctx, "secrets");
  voxgig_map* qm = map_of(spec->query);
  for (size_t i = 0; NULL != qm && i < qm->len; i++) {
    const char* name = qm->entries[i].key;
    if (!resolves || names_hold(own, "query", name)) register_value(ctx, &names, "query", name, qm->entries[i].value);
  }
  voxgig_strvec_free(&names);
  register_query(ctx, spec->path, spec->params);
}

// Registers what the query of a URL or a path carries under a scheme's name.
void register_query(Context* ctx, const char* url, voxgig_value* params) {
  voxgig_strvec names = credential_names(ctx, SIZE_MAX);
  voxgig_strvec pairs = path_query(NULL == url ? "" : url);
  for (size_t i = 0; i < pairs.len; i += 2) {
    const char* value = pairs.data[i + 1];
    size_t len = strlen(value);
    if (1 < len && '{' == value[0] && '}' == value[len - 1]) {
      char* param = trimmed(value + 1, len - 2);
      register_value(ctx, &names, "query", pairs.data[i], getp(params, param));
      free(param);
    } else {
      register_text(ctx, &names, "query", pairs.data[i], value);
    }
  }
  voxgig_strvec_free(&pairs);
  voxgig_strvec_free(&names);
}

voxgig_value* prepare_headers_util(Context* ctx) {
  voxgig_value* headers = option_value(ctx, option_entry("headers"));
  voxgig_value* out = NULL;
  if (!v_is_noval(headers) && !v_is_null(headers)) {
    voxgig_value* cloned = voxgig_clone(headers);
    if (voxgig_is_map(cloned)) out = cloned;
  }
  if (NULL == out) out = voxgig_new_map();

  // A call's own headers replace the client's of the same name, whatever its case.
  voxgig_value* call = call_headers(ctx);
  clean_add_sensitive_util(ctx, cmap(1, "headers", call));
  voxgig_map* cm = voxgig_as_map(call);
  for (size_t i = 0; i < cm->len; i++) {
    drop_header(out, cm->entries[i].key);
    if (given(cm->entries[i].value)) setp(out, cm->entries[i].key, v_share(cm->entries[i].value));
  }
  media_headers(ctx->point, out);

  // A header argument replaces a default of the same name, whatever its case.
  voxgig_value* hargs = carried_args(ctx, "header");
  voxgig_list* hl = voxgig_as_list(hargs);
  for (size_t i = 0; i < hl->len; i++) {
    voxgig_list* arg = voxgig_as_list(hl->items[i]);
    char* key = header_lower(voxgig_as_string(arg->items[1]));
    drop_header(out, key);
    setp(out, key, header_value(key, arg->items[2]));
    free(key);
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a same-named cookie the caller's headers send.
  voxgig_value* cargs = carried_args(ctx, "cookie");
  voxgig_list* cl = voxgig_as_list(cargs);
  voxgig_strvec names = { 0 }, pairs = { 0 };
  for (size_t i = 0; i < cl->len; i++) {
    voxgig_list* arg = voxgig_as_list(cl->items[i]);
    voxgig_strvec cookies = arg_cookies(arg);
    if (!voxgig_is_map(arg->items[2])) names_add(&names, "cookie", voxgig_as_string(arg->items[1]));
    add_cookies(&names, &cookies);
    for (size_t j = 0; j < cookies.len; j++) voxgig_strvec_push(&pairs, cookies.data[j]);
    voxgig_strvec_free(&cookies);
  }

  // One cookie header goes out, however often the caller spells its name.
  voxgig_map* om = voxgig_as_map(out);
  size_t spelled = 0;
  for (size_t i = 0; i < om->len; i++) spelled += same_name(om->entries[i].key, "cookie") ? 1 : 0;
  if (0 < names.len || 1 < spelled) {
    voxgig_strvec cookies = sent_cookies(out, &names);
    for (size_t i = 0; i < pairs.len; i++) voxgig_strvec_push(&cookies, pairs.data[i]);
    set_cookies(out, &cookies);
    voxgig_strvec_free(&cookies);
  }
  voxgig_strvec_free(&names);
  voxgig_strvec_free(&pairs);

  return out;
}
