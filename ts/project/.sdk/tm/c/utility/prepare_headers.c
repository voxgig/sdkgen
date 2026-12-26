// prepare_headers utility (mirrors utility/prepare_headers.rs).

#include "sdk.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// ASCII rules, as a field name is ASCII: tolower follows the C locale.
static char lower_ascii(char c) {
  return 'A' <= c && c <= 'Z' ? (char)(c - 'A' + 'a') : c;
}

static bool same_name(const char* a, const char* b) {
  for (; *a && *b; a++, b++) {
    if (lower_ascii(*a) != lower_ascii(*b)) return false;
  }
  return *a == *b;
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

// Strips the blanks around a cookie piece, in place.
static char* trim_blank(char* s) {
  while (isspace((unsigned char)*s)) s++;
  size_t n = strlen(s);
  while (0 < n && isspace((unsigned char)s[n - 1])) s[--n] = '\0';
  return s;
}

static bool same_text(const char* name, const char* text, size_t len) {
  return strlen(name) == len && 0 == strncmp(name, text, len);
}

// Whether a cookie the caller sends has a name a cookie argument sends: a
// map's own keys as the pair sends them, percent-encoded, else the
// argument's wire name.
static bool sent_named(const char* name, size_t nlen, void* ud) {
  voxgig_list* cargs = (voxgig_list*)ud;
  for (size_t i = 0; i < cargs->len; i++) {
    voxgig_list* arg = voxgig_as_list(cargs->items[i]);
    voxgig_value* val = arg->items[2];
    if (v_is_noval(val) || v_is_null(val)) continue;
    if (voxgig_is_map(val)) {
      voxgig_strvec keys = voxgig_keysof(val);
      bool found = false;
      for (size_t k = 0; k < keys.len && !found; k++) {
        voxgig_value* kv = voxgig_new_string(keys.data[k]);
        char* key = voxgig_escurl(kv);
        found = same_text(key, name, nlen);
        free(key);
        voxgig_release(kv);
      }
      voxgig_strvec_free(&keys);
      if (found) return true;
    } else if (same_text(voxgig_as_string(arg->items[1]), name, nlen)) {
      return true;
    }
  }
  return false;
}

// A value's text, percent-encoded, as a new string.
static char* esc_text(voxgig_value* val) {
  char* text = voxgig_stringify(val, -1);
  voxgig_value* sv = voxgig_new_string(text);
  char* out = voxgig_escurl(sv);
  voxgig_release(sv);
  free(text);
  return out;
}

static char* name_value(const char* name, const char* value) {
  size_t len = strlen(name) + 1 + strlen(value);
  char* pair = (char*)malloc(len + 1);
  snprintf(pair, len + 1, "%s=%s", name, value);
  return pair;
}

// Whether a cookie's name, blanks aside, is one the predicate owns.
static bool cookie_named(const char* cookie, bool (*named)(const char* name, size_t nlen, void* ud), void* ud) {
  size_t nlen = strcspn(cookie, "=");
  while (0 < nlen && isspace((unsigned char)cookie[nlen - 1])) nlen--;
  return named(cookie, nlen, ud);
}

// The caller's cookie pieces with the owned cookies removed, "; "-joined and
// malloc'd, or NULL when none is kept: a cookie is one ;-delimited piece,
// whatever its value holds.
char* cookie_keep(const char* header, bool (*named)(const char* name, size_t nlen, void* ud), void* ud) {
  char* joined = NULL;
  size_t jlen = 0;
  const char* text = header;
  while ('\0' != *text) {
    size_t plen = strcspn(text, ";");
    char* piece = (char*)malloc(plen + 1);
    memcpy(piece, text, plen);
    piece[plen] = '\0';
    char* cookie = trim_blank(piece);
    if ('\0' != *cookie && !cookie_named(cookie, named, ud)) join_part(&joined, &jlen, "; ", cookie);
    free(piece);
    text += plen + (';' == text[plen] ? 1 : 0);
  }
  return joined;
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
      voxgig_value* kv = voxgig_new_string(keys.data[i]);
      char* name = voxgig_escurl(kv);
      voxgig_release(kv);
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
  for (char* c = out; '\0' != *c; c++) *c = lower_ascii(*c);
  return out;
}

void header_names_add(HeaderNames* names, const char* name) {
  names->items = (char**)realloc(names->items, (names->len + 1) * sizeof(char*));
  names->items[names->len++] = header_lower(name);
}

bool header_names_has(const HeaderNames* names, const char* name) {
  for (size_t i = 0; i < names->len; i++) {
    if (0 == strcmp(names->items[i], name)) return true;
  }
  return false;
}

void header_names_free(HeaderNames* names) {
  for (size_t i = 0; i < names->len; i++) free(names->items[i]);
  free(names->items);
  names->items = NULL;
  names->len = 0;
}

// Removes every header of the name, whatever its case.
void drop_header(voxgig_value* headers, const char* name) {
  voxgig_map* hm = voxgig_is_map(headers) ? voxgig_as_map(headers) : NULL;
  for (size_t j = NULL == hm ? 0 : hm->len; j > 0; j--) {
    if (same_name(hm->entries[j - 1].key, name)) {
      voxgig_value* dk = voxgig_new_string(hm->entries[j - 1].key);
      voxgig_delprop(headers, dk);
      voxgig_release(dk);
    }
  }
}

static voxgig_value* copied(voxgig_value* given) {
  voxgig_value* out = voxgig_new_map();
  voxgig_map* m = voxgig_is_map(given) ? voxgig_as_map(given) : NULL;
  for (size_t i = 0; NULL != m && i < m->len; i++) setp(out, m->entries[i].key, v_share(m->entries[i].value));
  return out;
}

// The control of a direct call, with the headers it passes beside it over the control's own.
voxgig_value* direct_ctrl(voxgig_value* fetchargs) {
  voxgig_value* ctrl = copied(getp(fetchargs, "ctrl"));
  voxgig_value* own = getp(fetchargs, "headers");
  if (voxgig_is_map(own)) {
    voxgig_value* headers = copied(getp(ctrl, "headers"));
    voxgig_map* m = voxgig_as_map(own);
    for (size_t i = 0; i < m->len; i++) drop_header(headers, m->entries[i].key);
    for (size_t i = 0; i < m->len; i++) setp(headers, m->entries[i].key, v_share(m->entries[i].value));
    setp(ctrl, "headers", headers);
  }
  return ctrl;
}

// The names of the headers a call passes itself.
HeaderNames own_headers(Context* ctx) {
  HeaderNames own = { NULL, 0 };
  voxgig_value* hargs = call_args(ctx, "header");
  voxgig_list* hl = voxgig_as_list(hargs);
  for (size_t i = 0; i < hl->len; i++) {
    voxgig_list* arg = voxgig_as_list(hl->items[i]);
    voxgig_value* val = arg->items[2];
    if (!v_is_noval(val) && !v_is_null(val)) header_names_add(&own, voxgig_as_string(arg->items[1]));
  }
  voxgig_release(hargs);
  voxgig_value* call = NULL == ctx->ctrl ? NULL : ctx->ctrl->headers;
  voxgig_map* cm = v_is_map(call) ? voxgig_as_map(call) : NULL;
  for (size_t i = 0; NULL != cm && i < cm->len; i++) {
    voxgig_value* val = cm->entries[i].value;
    if (!v_is_noval(val) && !v_is_null(val)) header_names_add(&own, cm->entries[i].key);
  }
  return own;
}

static void add_header(HeaderNames* names, voxgig_value* name) {
  if (voxgig_is_string(name) && '\0' != voxgig_as_string(name)[0]) {
    header_names_add(names, voxgig_as_string(name));
  }
}

// The names of the headers the schemes send a credential in.
HeaderNames scheme_headers(Context* ctx, voxgig_value** schemes, size_t n, bool lone) {
  HeaderNames names = { NULL, 0 };
  for (size_t i = 0; i < n; i++) {
    voxgig_value* auth = getp(schemes[i], "auth");
    const char* in = get_str(auth, "in");
    if (v_str_eq(getp(schemes[i], "kind"), "hmac")) {
      add_header(&names, getp(getp(schemes[i], "hmac"), "header"));
    } else if (NULL == in || 0 == strcmp("header", in)) {
      add_header(&names, getp(auth, "name"));
      if (lone) add_header(&names, option_value(ctx, option_entry("auth.name")));
    }
  }
  return names;
}

static HeaderNames set_headers(Context* ctx, voxgig_value* set, bool lone) {
  voxgig_value* schemes = getp(set, "scheme");
  if (!v_is_list(schemes)) return (HeaderNames){ NULL, 0 };
  voxgig_list* sl = voxgig_as_list(schemes);
  return scheme_headers(ctx, sl->items, sl->len, lone && 1 == sl->len);
}

// Whether these headers hold the one a scheme sends its credential in.
bool scheme_carried(Context* ctx, voxgig_value* scheme, bool lone, const HeaderNames* held) {
  HeaderNames names = scheme_headers(ctx, &scheme, 1, lone);
  bool carried = false;
  for (size_t i = 0; i < names.len && !carried; i++) carried = header_names_has(held, names.items[i]);
  header_names_free(&names);
  return carried;
}

// Beside a credential of the client's, a caller's header under a scheme's name
// stays only where the call passes it or its scheme lacks a credential.
void drop_caller_headers(Context* ctx, voxgig_value* headers, const HeaderNames* own,
                         voxgig_value** lacking, size_t nlacking) {
  voxgig_value* set = option_declared_set(ctx);
  voxgig_value* schemes = getp(set, "scheme");
  bool lone = v_is_list(schemes) && 1 == voxgig_as_list(schemes)->len;
  HeaderNames kept = scheme_headers(ctx, lacking, nlacking, lone);
  voxgig_value* sets = getp(ctx->config, "sets");
  bool first = v_is_list(sets) && 0 < voxgig_as_list(sets)->len;
  HeaderNames named[2] = {
    set_headers(ctx, first ? voxgig_as_list(sets)->items[0] : NULL, false),
    set_headers(ctx, set, true),
  };
  for (int i = 0; i < 2; i++) {
    for (size_t j = 0; j < named[i].len; j++) {
      const char* name = named[i].items[j];
      if (!header_names_has(own, name) && !header_names_has(&kept, name)) drop_header(headers, name);
    }
    header_names_free(&named[i]);
  }
  header_names_free(&kept);
}

// A redirect to another origin drops only the headers the registry knows.
void register_headers(Context* ctx) {
  voxgig_value* headers = NULL == ctx->spec ? NULL : ctx->spec->headers;
  voxgig_value* sets = getp(ctx->config, "sets");
  size_t nsets = v_is_list(sets) ? voxgig_as_list(sets)->len : 0;
  voxgig_map* hm = v_is_map(headers) ? voxgig_as_map(headers) : NULL;
  for (size_t i = 0; NULL != hm && i <= nsets; i++) {
    bool mine = i == nsets;
    HeaderNames names =
      set_headers(ctx, mine ? option_declared_set(ctx) : voxgig_as_list(sets)->items[i], mine);
    for (size_t j = 0; j < hm->len; j++) {
      voxgig_value* val = hm->entries[j].value;
      char* name = header_lower(hm->entries[j].key);
      if (header_names_has(&names, name) && !v_is_noval(val) && !v_is_null(val)) {
        char* text = voxgig_stringify(val, -1);
        clean_add_util(ctx, text);
        free(text);
      }
      free(name);
    }
    header_names_free(&names);
  }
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
  voxgig_value* call = NULL != ctx->ctrl ? ctx->ctrl->headers : NULL;
  if (voxgig_is_map(call)) {
    voxgig_value* given = cmap(1, "headers", call);
    clean_add_sensitive_util(ctx, given);
    voxgig_release(given);
    voxgig_map* cm = voxgig_as_map(call);
    for (size_t i = 0; i < cm->len; i++) {
      drop_header(out, cm->entries[i].key);
      voxgig_value* val = cm->entries[i].value;
      if (!v_is_noval(val) && !v_is_null(val)) setp(out, cm->entries[i].key, val);
    }
  }
  media_headers(ctx->point, out);

  // A header argument replaces a default of the same name, whatever its case.
  voxgig_value* hargs = call_args(ctx, "header");
  voxgig_list* hl = voxgig_as_list(hargs);
  for (size_t i = 0; i < hl->len; i++) {
    voxgig_list* arg = voxgig_as_list(hl->items[i]);
    const char* wire = voxgig_as_string(arg->items[1]);
    voxgig_value* val = arg->items[2];
    if (v_is_noval(val) || v_is_null(val)) continue;

    char* key = header_lower(wire);
    drop_header(out, key);
    char* text = voxgig_stringify(val, -1);
    setp(out, key, voxgig_new_string_take(text, strlen(text)));
    free(key);
  }
  voxgig_release(hargs);

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a cookie of the same name among those the
  // caller's headers already send.
  voxgig_value* cargs = call_args(ctx, "cookie");
  voxgig_list* cl = voxgig_as_list(cargs);
  bool any = false;
  for (size_t i = 0; i < cl->len; i++) {
    voxgig_value* val = voxgig_as_list(cl->items[i])->items[2];
    if (!v_is_noval(val) && !v_is_null(val)) any = true;
  }
  if (any) {
    char* joined = NULL;
    size_t jlen = 0;
    voxgig_map* om = voxgig_as_map(out);
    for (size_t j = om->len; j > 0; j--) {
      if (!same_name(om->entries[j - 1].key, "cookie")) continue;
      voxgig_value* given = om->entries[j - 1].value;
      if (voxgig_is_string(given)) {
        char* rest = cookie_keep(voxgig_as_string(given), sent_named, cl);
        if (NULL != rest) {
          join_part(&joined, &jlen, "; ", rest);
          free(rest);
        }
      }
      voxgig_value* dk = voxgig_new_string(om->entries[j - 1].key);
      voxgig_delprop(out, dk);
      voxgig_release(dk);
    }
    for (size_t i = 0; i < cl->len; i++) {
      voxgig_list* arg = voxgig_as_list(cl->items[i]);
      voxgig_value* val = arg->items[2];
      if (v_is_noval(val) || v_is_null(val)) continue;
      char* pair = cookie_pair(voxgig_as_string(arg->items[1]), val);
      if ('\0' != *pair) join_part(&joined, &jlen, "; ", pair);
      free(pair);
    }
    if (NULL != joined) setp(out, "cookie", voxgig_new_string_take(joined, jlen));
  }
  voxgig_release(cargs);

  return out;
}
