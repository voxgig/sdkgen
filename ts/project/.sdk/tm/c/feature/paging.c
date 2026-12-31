// Pagination support for list operations (mirrors feature/paging.rs). On the
// way out (PreRequest) it stamps page/limit (or a cursor) into the request
// query; on the way back (PreResult) it reads the server's pagination
// signals — a `Link: rel="next"` header, `X-Page`/`X-Next-Page`/
// `X-Total-Count` headers, or `next`/`cursor`/`nextCursor`/`hasMore` fields
// in the body (snake_case forms too) — and records them on `result.paging`
// and the caller's ctrl paging. A per-call cursor/page
// from ctrl takes priority (used by auto-iteration). Parameter names
// (`pageParam`, `limitParam`, `cursorParam`), the page size (`limit`) and
// the start page (`startPage`, default 1) are configurable.

#include "scope.h"
#include "ascii.h"

#include <stdlib.h>
#include <stdio.h>
#include <string.h>

// What the next page can be asked for with, best first.
static const char* const PAGING_PARTS[] = { "cursor", "next", "nextPage" };

// The places of a next page in a body. A body with one of them, even an empty
// one, says there whether a page follows, and its counts are not read.
static const char* const PAGING_PLACES[] = {
  "next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page", "hasMore", "has_more", NULL,
};

static const char* const PAGING_PAGES[] = {
  "totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page", "numPages",
  "num_pages", "pages", NULL,
};

static const char* const PAGING_SIZES[] = {
  "pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page", "limit", NULL,
};

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;

  // Activity tracking (mirrors the ts client._paging record).
  voxgig_value* last;
} PagingFeature;

// True when opname is in the configured "ops" list (default ["list"]).
static bool is_list_op(voxgig_value* options, const char* opname) {
  voxgig_value* ops = fopt_list(options, "ops");
  if (voxgig_is_list(ops)) {
    voxgig_list* l = voxgig_as_list(ops);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_value* v = l->items[i];
      if (voxgig_is_string(v) && strcmp(voxgig_as_string(v), opname) == 0) return true;
    }
    return false;
  }
  return strcmp(opname, "list") == 0;
}

// Extract the URL of the `rel="next"` entry from a Link header value. The URL
// may hold a comma. Returns a malloc'd string (caller frees) or NULL.
static char* link_next(const char* link) {
  const char* open = strchr(link, '<');
  while (open) {
    const char* close = strchr(open, '>');
    if (!close) return NULL;
    const char* after = strchr(close, '<');
    size_t len = after ? (size_t)(after - close) : strlen(close);

    char* params = (char*)malloc(len + 1);
    for (size_t i = 0; i < len; i++) params[i] = (char)ascii_lower((unsigned char)close[i]);
    params[len] = '\0';
    bool match = strstr(params, "rel=\"next\"") != NULL || strstr(params, "rel=next") != NULL;
    free(params);

    if (match) {
      size_t n = (size_t)(close - open) - 1;
      char* out = (char*)malloc(n + 1);
      memcpy(out, open + 1, n);
      out[n] = '\0';
      return out;
    }
    open = after;
  }
  return NULL;
}

static void paging_num(voxgig_value* v, voxgig_value* paging, const char* key) {
  if (v_is_noval(v)) return; // None
  if (voxgig_is_string(v)) {
    int64_t n = fparse_int(voxgig_as_string(v), -1);
    if (n >= 0) setp(paging, key, v_num((double)n));
  } else if (voxgig_is_number(v)) {
    double d = voxgig_is_int(v) ? (double)voxgig_as_int(v) : voxgig_as_double(v);
    setp(paging, key, v_num(d));
  }
}

static void header_num(voxgig_value* headers, const char* name, voxgig_value* paging,
                       const char* key) {
  paging_num(fheader_get(headers, name), paging, key);
}

static const char* paging_name(Feature* f) { return ((PagingFeature*)f)->name; }
static bool paging_active(Feature* f) { return ((PagingFeature*)f)->active; }
static voxgig_value* paging_add_options(Feature* f) { return ((PagingFeature*)f)->add_opts; }

static void paging_init(Feature* f, Context* ctx, voxgig_value* options) {
  (void)ctx;
  PagingFeature* pf = (PagingFeature*)f;
  pf->options = options;
  pf->active = fopt_bool(options, "active", false);
}

// The model records connection/cursor/more as dot paths; getpath_c takes a
// NULL-terminated segment array. Both the copy and the segment array are
// sized from the path itself: a fixed buffer would silently truncate a long
// generated path and look up the wrong node, which reads as "no cursor" and
// stops pagination after one page.
static voxgig_value* getpath_dotted(voxgig_value* store, const char* path) {
  if (!path || path[0] == '\0') return store;

  size_t len = strlen(path);

  // Segment count is bounded by dots + 1, so one allocation covers any path.
  size_t maxseg = 2;
  for (size_t i = 0; i < len; i++) {
    if (path[i] == '.') maxseg++;
  }

  char* buf = (char*)malloc(len + 1);
  const char** keys = (const char**)malloc(maxseg * sizeof(char*));
  if (!buf || !keys) {
    free(buf);
    free(keys);
    return voxgig_new_undef();
  }
  memcpy(buf, path, len + 1);

  size_t n = 0;
  char* save = NULL;
  for (char* tok = strtok_r(buf, ".", &save); tok;
       tok = strtok_r(NULL, ".", &save)) {
    keys[n++] = tok;
  }
  keys[n] = NULL;

  voxgig_value* out = getpath_c(store, keys);

  // getpath_c does not retain the key strings, so both buffers are ours to
  // release once the lookup has returned.
  free(buf);
  free(keys);

  return out;
}

static bool paging_given(voxgig_value* val) { return !v_is_noval(val) && !v_is_null(val); }

// Where the model says a list on this point puts the parts of a page.
static voxgig_value* paging_form(voxgig_value* point) {
  return getpath2(point, "transform", "page");
}

// What a value holds at a path, which the model writes between backticks.
static voxgig_value* paging_at(voxgig_value* val, voxgig_value* path) {
  if (!voxgig_is_string(path) || '\0' == voxgig_as_string(path)[0]) return v_undef();
  char* bare = voxgig_replace_str(voxgig_as_string(path), "`", "");
  voxgig_value* out = getpath_dotted(val, bare);
  free(bare);
  return out;
}

static bool paging_graphql(voxgig_value* point) {
  return v_str_eq(getp(point, "kind"), "graphql");
}

static bool paging_has(voxgig_value* val, const char* name) {
  return voxgig_is_map(val) && voxgig_map_has(voxgig_as_map(val), name);
}

// A link, a page number or a count is text or a number. A last page often holds
// blank text where the others hold a cursor.
static voxgig_value* paging_mark(voxgig_value* val) {
  if (voxgig_is_number(val)) return val;
  const char* text = voxgig_is_string(val) ? voxgig_as_string(val) : "";
  while (ascii_space((unsigned char)*text)) text++;
  return *text ? val : v_undef();
}

// What stands for a next page. A scan that is over holds 0 there.
static voxgig_value* paging_next(voxgig_value* val) {
  return v_text_eq(val, v_str("0")) ? v_undef() : paging_mark(val);
}

// A whole number, or text of digits alone, else -1.
static int64_t paging_whole(voxgig_value* val) {
  char* text = voxgig_stringify(paging_mark(val), -1);
  size_t n = strspn(text, "0123456789");
  bool whole = 0 < n && n <= 18 && '\0' == text[n];
  int64_t out = whole ? (int64_t)strtoll(text, NULL, 10) : -1;
  free(text);
  return out;
}

// What an answer says of a page after this one: 1, 0, or -1 for no word.
static int paging_flag(voxgig_value* val, int before) {
  return voxgig_is_bool(val) ? (voxgig_as_bool(val) ? 1 : 0) : before;
}

static bool paging_lists(voxgig_value* names, const char* name) {
  if (!voxgig_is_list(names)) return false;
  voxgig_list* l = voxgig_as_list(names);
  for (size_t i = 0; i < l->len; i++) {
    if (v_str_eq(l->items[i], name)) return true;
  }
  return false;
}

static bool paging_in_body(voxgig_value* point, const char* name) {
  return paging_lists(getp(point, "fields"), name);
}

static bool paging_declares(voxgig_value* point, const char* name) {
  if (paging_in_body(point, name)) return true;
  voxgig_value* args[] = { getpath2(point, "args", "query"), getpath2(point, "graphql", "vars") };
  for (size_t a = 0; a < 2; a++) {
    if (!voxgig_is_list(args[a])) continue;
    voxgig_list* l = voxgig_as_list(args[a]);
    for (size_t i = 0; i < l->len; i++) {
      if (v_str_eq(getp(l->items[i], "name"), name)) return true;
      if (v_str_eq(getp(l->items[i], "orig"), name)) return true;
    }
  }
  return false;
}

// A route that takes or answers a cursor and declares no page number starts
// without one, since its server may refuse a parameter it does not declare.
static bool paging_by_cursor(voxgig_value* point, const char* cursor_param,
                             const char* page_param) {
  return !paging_declares(point, page_param) &&
         (paging_given(getp(paging_form(point), "cursor")) || paging_declares(point, cursor_param));
}

// Where a name travels: in the body where the route's body declares it, else
// in the query.
static voxgig_value* paging_place(Context* ctx, const char* name) {
  Spec* spec = ctx->spec;
  if (paging_in_body(ctx->point, name)) {
    if (!paging_given(spec->body)) spec->body = voxgig_new_map();
    if (voxgig_is_map(spec->body)) return spec->body;
  }
  if (!voxgig_is_map(spec->query)) spec->query = voxgig_new_map();
  return spec->query;
}

static void paging_fill(Context* ctx, const char* name, voxgig_value* val) {
  voxgig_value* to = paging_place(ctx, name);
  if (paging_given(val) && !paging_given(getp(to, name))) setp(to, name, val);
}

// Relay pagination: the cursor is the `after` variable (or whatever the
// model named it), and the page size is `first`.
static void paging_graphql_pre_request(PagingFeature* pf, Context* ctx,
                                       voxgig_value* paging) {
  voxgig_value* options = pf->options;
  voxgig_value* body = ctx->spec->body;
  if (!voxgig_is_map(body)) return;

  voxgig_value* variables = getp(body, "variables");
  if (!voxgig_is_map(variables)) {
    variables = voxgig_new_map();
    setp(body, "variables", variables);
  }

  const char* after_var = fopt_str(options, "afterVar", "after");
  const char* first_var = fopt_str(options, "firstVar", "first");

  // Only bind variables the operation actually declares, or the server
  // rejects the document.
  bool after_declared = false, first_declared = false;
  voxgig_value* varlist = getpath2(ctx->point, "graphql", "vars");
  if (voxgig_is_list(varlist)) {
    voxgig_list* vl = voxgig_as_list(varlist);
    for (size_t i = 0; i < vl->len; i++) {
      voxgig_value* nv = getp(vl->items[i], "name");
      if (!voxgig_is_string(nv)) continue;
      const char* n = voxgig_as_string(nv);
      if (strcmp(n, after_var) == 0) after_declared = true;
      if (strcmp(n, first_var) == 0) first_declared = true;
    }
  }

  voxgig_value* cursor = getp(paging, "cursor");
  if (after_declared && !v_is_noval(cursor) && !v_is_null(cursor)) {
    setp(variables, after_var, v_share(cursor));
  }

  voxgig_value* limit = getp(options, "limit");
  if (first_declared && !v_is_noval(limit) && !v_is_null(limit) &&
      v_is_noval(getp(variables, first_var))) {
    setp(variables, first_var, v_num((double)fopt_int(options, "limit", 0)));
  }
}

// The length of a URL's scheme and authority, or zero when it has none.
static size_t paging_origin_len(const char* text) {
  if (!text || !ascii_alpha((unsigned char)text[0])) return 0;
  size_t i = 1;
  while (ascii_alnum((unsigned char)text[i]) || text[i] == '+' || text[i] == '.' || text[i] == '-') i++;
  if (strncmp(text + i, "://", 3) != 0) return 0;
  i += 3;
  while (text[i] && text[i] != '/' && text[i] != '?' && text[i] != '#') i++;
  return i;
}

// Under the `next` option's default, a URL or an absolute path is a link and
// anything else a cursor; `cursor` and `url` pin the reading.
static bool paging_is_link(voxgig_value* next, const char* mode) {
  if (!voxgig_is_string(next)) return false;
  if (strcmp(mode, "url") == 0) return true;
  if (strcmp(mode, "cursor") == 0) return false;
  const char* s = voxgig_as_string(next);
  return paging_origin_len(s) > 0 || s[0] == '/';
}

// The link a value holds, else NULL. HAL writes one as an object.
static const char* paging_link(voxgig_value* val, const char* mode) {
  if (voxgig_is_map(val)) {
    voxgig_value* href = paging_mark(getp(val, "href"));
    if (!voxgig_is_string(href)) href = paging_mark(getp(val, "url"));
    if (!voxgig_is_string(href)) href = paging_mark(getp(val, "uri"));
    return voxgig_is_string(href) ? voxgig_as_string(href) : NULL;
  }
  voxgig_value* next = paging_next(val);
  return paging_is_link(next, mode) ? voxgig_as_string(next) : NULL;
}

static bool paging_foreign(Context* ctx, const char* link) {
  return 0 < paging_origin_len(link) && !api_origin(ctx, link, NULL);
}

// The operation's own origin, on a request that followed a link; else "".
static const char* paging_home(Context* ctx) {
  const char* origin = get_str(ctx_out_extra_get(ctx, "paging"), "origin");
  return origin ? origin : "";
}

static char* paging_unescape(const char* text, size_t len) {
  char* out = (char*)malloc(len + 1);
  size_t o = 0;
  for (size_t i = 0; i < len; i++) {
    if (text[i] == '+') {
      out[o++] = ' ';
    } else if (text[i] == '%' && i + 2 < len &&
               ascii_xdigit((unsigned char)text[i + 1]) && ascii_xdigit((unsigned char)text[i + 2])) {
      char hex[3] = { text[i + 1], text[i + 2], 0 };
      out[o++] = (char)strtol(hex, NULL, 16);
      i += 2;
    } else {
      out[o++] = text[i];
    }
  }
  out[o] = 0;
  return out;
}

static void paging_set_str(char** slot, const char* text, size_t len) {
  char* d = (char*)malloc(len + 1);
  memcpy(d, text, len);
  d[len] = 0;
  free(*slot);
  *slot = d;
}

static char* paging_copy(const char* text, size_t len) {
  char* d = (char*)malloc(len + 1);
  memcpy(d, text, len);
  d[len] = 0;
  return d;
}

static bool paging_has_scheme(const char* text) {
  if (!ascii_alpha((unsigned char)text[0])) return false;
  size_t i = 1;
  while (ascii_alnum((unsigned char)text[i]) || text[i] == '+' || text[i] == '.' || text[i] == '-') i++;
  return text[i] == ':';
}

typedef struct { const char* p; size_t n; } PagingSeg;

// RFC 3986 section 5.2.4.
static char* paging_remove_dots(const char* path) {
  size_t len = strlen(path);
  bool abs = path[0] == '/';
  PagingSeg* segs = (PagingSeg*)malloc(sizeof(PagingSeg) * (len + 1));
  size_t ns = 0;
  const char* p = path + (abs ? 1 : 0);
  for (;;) {
    const char* e = strchr(p, '/');
    size_t n = e ? (size_t)(e - p) : strlen(p);
    bool dot = n == 1 && p[0] == '.';
    bool dotdot = n == 2 && p[0] == '.' && p[1] == '.';
    if (dot || dotdot) {
      if (dotdot && ns > 0) ns--;
      if (!e) segs[ns++] = (PagingSeg){ p, 0 };
    } else {
      segs[ns++] = (PagingSeg){ p, n };
    }
    if (!e) break;
    p = e + 1;
  }
  char* out = (char*)malloc(len + 2);
  size_t o = 0;
  if (abs) out[o++] = '/';
  for (size_t i = 0; i < ns; i++) {
    if (i > 0) out[o++] = '/';
    memcpy(out + o, segs[i].p, segs[i].n);
    o += segs[i].n;
  }
  out[o] = 0;
  free(segs);
  return out;
}

// RFC 3986 reference resolution against the URL of the request that returned
// the link, by hand: C has no resolver. A link on the operation's own origin,
// which a followed request passes as own, comes back as its path and query, any
// other whole; an absolute link is left as it is. The caller frees.
static char* paging_resolve(const char* link, const char* url, const char* own) {
  if (!url || !url[0] || paging_has_scheme(link)) return paging_copy(link, strlen(link));
  size_t ln = strcspn(link, "#");
  size_t on = paging_origin_len(url);
  char* to = paging_copy(url, on);
  bool named = ln >= 2 && link[0] == '/' && link[1] == '/';
  if (named) {
    size_t sn = on ? strcspn(url, ":") + 1 : 5;
    size_t hn = 2 + strcspn(link + 2, "/?#");
    to = (char*)realloc(to, sn + hn + 1);
    memcpy(to, on ? url : "http:", sn);
    memcpy(to + sn, link, hn);
    to[sn + hn] = 0;
    link += hn;
    ln -= hn;
  }
  const char* from = url + on;
  size_t fn = strcspn(from, "#");
  size_t bp = strcspn(from, "?#");
  size_t rp = strcspn(link, "?#");
  const char* q = NULL;
  size_t qn = 0;
  if (rp < ln) {
    q = link + rp + 1;
    qn = ln - rp - 1;
  }
  char* path;
  if (rp == 0 && !named) {
    path = paging_copy(from, bp);
    if (!q && bp < fn) {
      q = from + bp + 1;
      qn = fn - bp - 1;
    }
  } else {
    size_t dn = 0;
    if (!named && link[0] != '/') {
      for (size_t k = bp; k > 0; k--) {
        if (from[k - 1] == '/') {
          dn = k;
          break;
        }
      }
    }
    char* merged = (char*)malloc(dn + rp + 1);
    memcpy(merged, from, dn);
    memcpy(merged + dn, link, rp);
    merged[dn + rp] = 0;
    path = paging_remove_dots(merged);
    free(merged);
  }
  const char* at = v_text(origin_of(on && own[0] ? own : url));
  if (0 == strcmp(at, v_text(origin_of(to)))) to[0] = 0;
  size_t size = strlen(to) + strlen(path) + qn + 3;
  char* out = (char*)malloc(size);
  snprintf(out, size, "%s%s%s%s%.*s", to, '/' == path[0] ? "" : "/", path, q ? "?" : "", (int)qn,
    q ? q : "");
  free(to);
  free(path);
  return out;
}

// A URL's path as it is written, and the pairs of its query decoded, each a list
// of a key and a value.
static voxgig_value* paging_split(const char* text, const char** path, size_t* pathlen) {
  const char* rest = text + paging_origin_len(text);
  size_t restlen = strcspn(rest, "#");
  *path = rest;
  *pathlen = strcspn(rest, "?#");

  voxgig_value* query = voxgig_new_list();
  const char* q = rest + *pathlen;
  const char* end = rest + restlen;
  if (q < end && *q == '?') q++;
  while (q < end) {
    size_t pairlen = 0;
    while (q + pairlen < end && q[pairlen] != '&') pairlen++;
    if (pairlen > 0) {
      size_t keylen = 0;
      while (keylen < pairlen && q[keylen] != '=') keylen++;
      char* key = paging_unescape(q, keylen);
      char* val = keylen < pairlen ? paging_unescape(q + keylen + 1, pairlen - keylen - 1)
                                   : paging_unescape("", 0);
      voxgig_list_push(voxgig_as_list(query), clist(2, v_str(key), v_str(val)));
      free(key);
      free(val);
    }
    q += pairlen + 1;
  }
  return query;
}

// The request goes to the link's path and query, on its base's origin unless
// the link names another of the API's.
static void paging_follow(Spec* spec, const char* next) {
  const char* path;
  size_t pathlen;
  voxgig_list* pairs = voxgig_as_list(paging_split(next, &path, &pathlen));
  voxgig_value* query = voxgig_new_map();
  for (size_t i = 0; i < pairs->len; i++) {
    voxgig_list* pair = voxgig_as_list(pairs->items[i]);
    setp(query, voxgig_as_string(pair->items[0]), pair->items[1]);
  }
  if (v_is_list(spec->authquery)) {
    voxgig_list* names = voxgig_as_list(spec->authquery);
    for (size_t i = 0; i < names->len; i++) {
      if (!voxgig_is_string(names->items[i])) continue;
      const char* key = voxgig_as_string(names->items[i]);
      setp(query, key, getp(spec->query, key));
    }
  }

  char* other = origin_of(next);
  if ('\0' == other[0] || transfer_same_origin(next, spec->base)) {
    paging_set_str(&spec->base, spec->base, paging_origin_len(spec->base));
  } else {
    paging_set_str(&spec->base, other, strlen(other));
  }
  free(other);
  paging_set_str(&spec->prefix, "", 0);
  paging_set_str(&spec->path, path, pathlen);
  paging_set_str(&spec->suffix, "", 0);
  spec->followed = true;
  spec->query = query;
}

// The name a cursor or a page number travels under.
static const char* paging_param(PagingFeature* pf, voxgig_value* point, const char* part) {
  if (0 == strcmp(part, "nextPage")) return fopt_str(pf->options, "pageParam", "page");
  if (paging_graphql(point)) return fopt_str(pf->options, "afterVar", "after");
  return fopt_str(pf->options, "cursorParam", "cursor");
}

typedef struct { const char* part[3]; size_t n; } PagingOrder;

// The parts a route can be asked with, best first. A link holds its own request,
// and a server may ignore a name that its route does not declare.
static PagingOrder paging_order(PagingFeature* pf, voxgig_value* point) {
  PagingOrder order = { { NULL, NULL, NULL }, 0 };
  if (paging_graphql(point)) {
    if (paging_declares(point, paging_param(pf, point, "cursor"))) order.part[order.n++] = "cursor";
    return order;
  }
  for (int loose = 0; loose < 2; loose++) {
    for (size_t i = 0; i < 3; i++) {
      const char* part = PAGING_PARTS[i];
      bool declared = 0 == strcmp(part, "next") ||
                      paging_declares(point, paging_param(pf, point, part));
      if (declared == (0 == loose)) order.part[order.n++] = part;
    }
  }
  return order;
}

static int paging_cmp(const void* a, const void* b) {
  return strcmp(*(char* const*)a, *(char* const*)b);
}

// The pairs of a URL's query in order, without the credential and with the page
// size a followed link is given, then its path and its origin.
static void paging_own(PagingFeature* pf, Spec* spec, const char* text, const char* unnamed,
                       voxgig_strvec* own) {
  const char* path;
  size_t pathlen;
  voxgig_list* pairs = voxgig_as_list(paging_split(text, &path, &pathlen));
  const char* limit_param = fopt_str(pf->options, "limitParam", "limit");
  bool sized = v_is_noval(getp(pf->options, "limit"));
  for (size_t i = 0; i < pairs->len; i++) {
    if (v_str_eq(voxgig_as_list(pairs->items[i])->items[0], limit_param)) sized = true;
  }
  if (!sized) {
    voxgig_list_push(pairs, clist(2, v_str(limit_param), v_int(fopt_int(pf->options, "limit", 0))));
  }

  voxgig_strvec_init(own);
  for (size_t i = 0; i < pairs->len; i++) {
    voxgig_list* pair = voxgig_as_list(pairs->items[i]);
    const char* key = voxgig_as_string(pair->items[0]);
    if (paging_lists(spec->authquery, key)) continue;
    char* val = voxgig_stringify(pair->items[1], -1);
    size_t size = strlen(key) + strlen(val) + 2;
    char* both = (char*)malloc(size);
    snprintf(both, size, "%s=%s", key, val);
    voxgig_strvec_push(own, both);
    free(both);
    free(val);
  }
  if (1 < own->len) qsort(own->data, own->len, sizeof(char*), paging_cmp);
  while (0 < pathlen && '/' == *path) {
    path++;
    pathlen--;
  }
  voxgig_strvec_push_n(own, path, pathlen);
  char* origin = origin_of(text);
  voxgig_strvec_push(own, origin[0] ? origin : unnamed);
  free(origin);
}

// Whether following a link would send the request just answered once more.
static bool paging_repeats(PagingFeature* pf, Context* ctx, const char* link) {
  if (!ctx->spec || !ctx->spec->url || '\0' == ctx->spec->url[0]) return false;
  const char* held = paging_home(ctx);
  const char* origin = held[0] ? held : v_text(origin_of(ctx->spec->url));
  voxgig_strvec was, now;
  paging_own(pf, ctx->spec, ctx->spec->url, origin, &was);
  paging_own(pf, ctx->spec, link, origin, &now);
  bool same = was.len == now.len;
  for (size_t i = 0; same && i < was.len; i++) same = 0 == strcmp(was.data[i], now.data[i]);
  voxgig_strvec_free(&was);
  voxgig_strvec_free(&now);
  return same;
}

static voxgig_value* paging_asked(PagingFeature* pf, Context* ctx, const char* part) {
  if (!ctx->spec) return v_undef();
  const char* name = paging_param(pf, ctx->point, part);
  voxgig_value* body = ctx->spec->body;
  if (paging_graphql(ctx->point)) return getp(getp(body, "variables"), name);
  bool inside = voxgig_is_map(body) && paging_in_body(ctx->point, name);
  return getp(inside ? body : ctx->spec->query, name);
}

// Whether a part holds what the request just answered was asked for with.
static bool paging_same(PagingFeature* pf, Context* ctx, const char* part, voxgig_value* val) {
  if (0 == strcmp(part, "next") && voxgig_is_string(val)) {
    return paging_repeats(pf, ctx, voxgig_as_string(val));
  }
  voxgig_value* asked = paging_asked(pf, ctx, part);
  return paging_given(asked) && paging_given(val) && v_text_eq(asked, val);
}

// The walk goes on with the first part that asks for something new, else with the
// cursor of a scroll. A part that comes before it leaves the record.
static void paging_advance(PagingFeature* pf, Context* ctx, voxgig_value* paging) {
  PagingOrder order = paging_order(pf, ctx->point);
  size_t at = order.n;
  for (size_t i = order.n; 0 < i; i--) {
    voxgig_value* val = getp(paging, order.part[i - 1]);
    if (paging_given(val) && !paging_same(pf, ctx, order.part[i - 1], val)) at = i - 1;
  }
  bool scroll = paging_given(getp(paging, "cursor")) &&
                paging_declares(ctx->point, paging_param(pf, ctx->point, "cursor"));
  for (size_t i = 0; scroll && order.n == at && i < order.n; i++) {
    if (0 == strcmp(order.part[i], "cursor")) at = i;
  }
  bool more = at < order.n;
  setp(paging, "hasMore", v_bool(more));
  if (!more) setp(paging, "unreachable", v_bool(true));
  for (size_t i = 0; more && i < at; i++) setp(paging, order.part[i], v_undef());
}

// The page after the one asked for, on a route that takes a page number, else -1.
static int64_t paging_page_after(PagingFeature* pf, Context* ctx) {
  if (paging_graphql(ctx->point) ||
      !paging_declares(ctx->point, paging_param(pf, ctx->point, "nextPage"))) {
    return -1;
  }
  voxgig_value* asked = voxgig_new_map();
  int64_t page = -1;
  paging_num(paging_asked(pf, ctx, "nextPage"), asked, "page");
  return get_i64(asked, "page", &page) ? page + 1 : -1;
}

static int64_t paging_count(voxgig_value* form, voxgig_value* answer, const char* part,
                            const char* const* names) {
  voxgig_value* path = getp(form, part);
  if (paging_given(path)) return paging_whole(paging_at(answer, path));
  int64_t count = -1;
  for (size_t i = 0; count < 0 && names[i]; i++) {
    count = paging_whole(getp(getp(answer, "body"), names[i]));
  }
  return count;
}

// Whether the counts in an answer leave a page after this one: the number of
// pages, else a page's size and the total.
static bool paging_counts(PagingFeature* pf, Context* ctx, voxgig_value* answer,
                          voxgig_value* paging) {
  voxgig_value* form = paging_form(ctx->point);
  voxgig_value* headers = getp(answer, "headers");
  int64_t after = paging_page_after(pf, ctx);
  if (after < 0 || paging_given(getp(form, "cursor")) || paging_given(getp(form, "next")) ||
      paging_given(getp(form, "more")) || !v_is_noval(fheader_get(headers, "link")) ||
      !v_is_noval(fheader_get(headers, "x-next-page"))) {
    return false;
  }
  for (size_t i = 0; PAGING_PLACES[i]; i++) {
    if (paging_has(getp(answer, "body"), PAGING_PLACES[i])) return false;
  }

  int64_t asked = after - fopt_int(pf->options, "startPage", 1);
  int64_t pages = paging_count(form, answer, "pages", PAGING_PAGES);
  if (0 <= pages) return asked < pages;
  int64_t size = paging_count(form, answer, "size", PAGING_SIZES);
  int64_t total = 0;
  get_i64(paging, "totalCount", &total);
  return 0 < size && (double)asked * (double)size < (double)total;
}

// Text or a number, and an object or a list too where the body carries it.
static voxgig_value* paging_cursor(PagingFeature* pf, voxgig_value* point, voxgig_value* val) {
  bool node = voxgig_isnode(val) && !voxgig_isempty(val);
  return node && paging_in_body(point, paging_param(pf, point, "cursor")) ? val : paging_next(val);
}

// Whether a number in `next` is that of a page: the route takes one, and no
// cursor.
static bool paging_by_number(PagingFeature* pf, voxgig_value* point) {
  return 0 != strcmp(fopt_str(pf->options, "next", "auto"), "cursor") &&
         paging_declares(point, paging_param(pf, point, "nextPage")) &&
         !paging_declares(point, paging_param(pf, point, "cursor"));
}

static void paging_pre_request(PagingFeature* pf, Context* ctx) {
  voxgig_value* options = pf->options;
  if (!pf->active || !is_list_op(options, ctx->op->name)) return;
  if (!ctx->spec) return;

  const char* page_param = fopt_str(options, "pageParam", "page");
  const char* limit_param = fopt_str(options, "limitParam", "limit");
  const char* cursor_param = fopt_str(options, "cursorParam", "cursor");

  // A per-call cursor/page from ctrl takes priority (auto-iteration).
  voxgig_value* paging = ctx->ctrl->paging;

  // GraphQL paginates through operation VARIABLES, not the query string.
  // This hook runs after make_spec, so spec->body already holds the
  // { query, variables } envelope, and before make_fetch_def serialises it.
  if (paging_graphql(ctx->point)) {
    paging_graphql_pre_request(pf, ctx, paging);
    return;
  }

  const char* linked = get_str(paging, "next");
  if (linked && paging_foreign(ctx, linked)) linked = NULL;
  PagingOrder order = paging_order(pf, ctx->point);
  const char* part = "";
  for (size_t i = order.n; 0 < i; i--) {
    bool link = 0 == strcmp(order.part[i - 1], "next");
    if (link ? NULL != linked : paging_given(getp(paging, order.part[i - 1]))) part = order.part[i - 1];
  }

  if (0 == strcmp(part, "cursor")) {
    setp(paging_place(ctx, cursor_param), cursor_param, getp(paging, "cursor"));
  } else if (0 == strcmp(part, "next")) {
    const char* origin = v_text(origin_of(ctx->spec->base));
    ctx_out_extra_set(ctx, "paging", cmap(1, "origin", v_str(origin)));
    paging_follow(ctx->spec, linked);
  } else {
    // A record written back by pre_result holds the page just fetched as
    // "page" and the one to fetch as "nextPage", so nextPage wins.
    voxgig_value* page = getp(paging, "nextPage");
    if (!paging_given(page)) page = getp(paging, "page");
    if (!paging_given(page) && !paging_by_cursor(ctx->point, cursor_param, page_param)) {
      page = v_num((double)fopt_int(options, "startPage", 1));
    }
    paging_fill(ctx, page_param, page);
  }

  if (!v_is_noval(getp(options, "limit"))) {
    paging_fill(ctx, limit_param, v_num((double)fopt_int(options, "limit", 0)));
  }
}

static void paging_read(PagingFeature* pf, Context* ctx, bool empty) {
  voxgig_value* options = pf->options;
  if (!pf->active || !is_list_op(options, ctx->op->name)) return;
  if (!ctx->result) return;

  voxgig_value* headers = ctx->result->headers;
  voxgig_value* body = ctx->result->body;

  // The parts of a page the model finds in the answer. Each is read at its
  // path alone, and the others under their usual names in the body.
  voxgig_value* form = paging_form(ctx->point);
  voxgig_value* answer = cmap(2, "headers", headers, "body", body);
  bool own_cursor = paging_given(getp(form, "cursor"));
  bool own_next = paging_given(getp(form, "next"));
  bool own_more = paging_given(getp(form, "more"));

  voxgig_value* paging = voxgig_new_map();
  setp(paging, "hasMore", v_bool(false));
  header_num(headers, "x-page", paging, "page");
  paging_num(paging_at(answer, getp(form, "total")), paging, "totalCount");
  header_num(headers, "x-total-count", paging, "totalCount");
  header_num(headers, "x-next-page", paging, "nextPage");
  setp(paging, "nextPage", paging_next(getp(paging, "nextPage")));

  // Link: <...>; rel="next"
  voxgig_value* linkv = fheader_get(headers, "link");
  if (voxgig_is_string(linkv)) {
    char* next = link_next(voxgig_as_string(linkv));
    if (next) {
      setp(paging, "next", paging_mark(v_str(next)));
      free(next);
    }
  }

  // Whether another page follows, where the answer states it.
  int explicit_more = -1;

  // Relay connections carry the cursor in pageInfo, at the path the model
  // recorded for this op.
  voxgig_value* page = getpath2(ctx->point, "graphql", "page");
  if (voxgig_is_map(page) && voxgig_is_map(body)) {
    // `connpath` locates the connection object inside the response envelope
    // (data.<field>); the cursor/more paths are relative to it.
    voxgig_value* conn = paging_at(body, getp(page, "connpath"));
    if (!paging_given(conn)) conn = body;
    setp(paging, "cursor", paging_mark(paging_at(conn, getp(page, "cursor"))));
    explicit_more = paging_flag(paging_at(conn, getp(page, "more")), explicit_more);
  }

  // A `next` is a link, the number of a page, a cursor, or whether one follows.
  const char* mode = fopt_str(options, "next", "auto");
  voxgig_value* held = own_next ? paging_at(answer, getp(form, "next")) : getp(body, "next");
  voxgig_value* next = paging_cursor(pf, ctx->point, held);
  const char* href = paging_link(held, mode);
  if (href) {
    if (own_next || v_is_noval(getp(paging, "next"))) setp(paging, "next", v_str(href));
  } else if (0 <= paging_whole(next) && paging_by_number(pf, ctx->point)) {
    if (v_is_noval(getp(paging, "nextPage"))) paging_num(next, paging, "nextPage");
  } else if (paging_given(next)) {
    setp(paging, "cursor", next);
  }
  if (own_cursor) {
    voxgig_value* cursor = paging_at(answer, getp(form, "cursor"));
    setp(paging, "cursor", paging_cursor(pf, ctx->point, cursor));
  }
  explicit_more = paging_flag(own_more ? paging_at(answer, getp(form, "more")) : held, explicit_more);

  // Body-level signals; camelCase forms win over snake_case ones.
  if (!own_cursor) {
    // Beside a next cursor, even an empty one, `cursor` names the page at hand.
    bool beside = paging_has(body, "nextCursor") || paging_has(body, "next_cursor");
    const char* cursors[] = { beside ? "next_cursor" : "cursor", beside ? "nextCursor" : "cursor" };
    for (size_t i = 0; i < 2; i++) {
      voxgig_value* cursor = paging_cursor(pf, ctx->point, getp(body, cursors[i]));
      if (paging_given(cursor)) setp(paging, "cursor", cursor);
    }
  }
  voxgig_value* number = paging_next(getp(body, "nextPage"));
  if (!paging_given(number)) number = paging_next(getp(body, "next_page"));
  const char* along = paging_whole(number) < 0 ? paging_link(getp(body, "nextPage"), mode) : NULL;
  if (!along && paging_whole(number) < 0) along = paging_link(getp(body, "next_page"), mode);
  if (!along) {
    if (v_is_noval(getp(paging, "nextPage"))) setp(paging, "nextPage", number);
  } else if (!own_next && v_is_noval(getp(paging, "next"))) {
    setp(paging, "next", v_str(along));
  }
  if (!own_more) {
    explicit_more = paging_flag(getp(body, "has_more"), explicit_more);
    explicit_more = paging_flag(getp(body, "hasMore"), explicit_more);
  }

  // A link to an origin that is not the API's is recorded, never followed, and
  // ends the walk.
  if (ctx->spec && voxgig_is_string(getp(paging, "next"))) {
    char* resolved = paging_resolve(voxgig_as_string(getp(paging, "next")), ctx->spec->url,
      paging_home(ctx));
    setp(paging, "next", v_str(resolved));
    free(resolved);
  }
  voxgig_value* link = getp(paging, "next");
  if (voxgig_is_string(link) && paging_foreign(ctx, voxgig_as_string(link))) {
    setp(paging, "foreign", link);
    setp(paging, "next", v_undef());
  }

  // An unchanged cursor is no next one where no record came with it, or where
  // the link that was followed held it.
  if ((empty || (ctx->spec && ctx->spec->followed)) &&
      paging_same(pf, ctx, "cursor", getp(paging, "cursor"))) {
    setp(paging, "cursor", v_undef());
  }

  // What the server states wins over what a cursor implies: a last page
  // normally carries both an end cursor and `hasNextPage: false`.
  bool found = paging_has(paging, "foreign");
  for (size_t i = 0; i < 3; i++) found = found || paging_has(paging, PAGING_PARTS[i]);
  if (explicit_more < 0) {
    explicit_more = found || (!empty && paging_counts(pf, ctx, answer, paging)) ? 1 : 0;
  }
  if (1 == explicit_more) {
    int64_t after = found ? -1 : paging_page_after(pf, ctx);
    if (0 <= after) setp(paging, "nextPage", v_num((double)after));
    paging_advance(pf, ctx, paging);
  }

  ctx->result->paging = paging;
  v_hold(&pf->last, paging);

  if (ctx->ctrl) {
    // The Context shares the caller's paging map by pointer, so refill it in
    // place; a fresh map on ctrl never reaches the caller.
    if (voxgig_is_map(ctx->ctrl->paging)) {
      voxgig_map* dst = voxgig_as_map(ctx->ctrl->paging);
      voxgig_map* src = voxgig_as_map(paging);
      voxgig_map_clear(dst);
      for (size_t i = 0; i < voxgig_map_len(src); i++) {
        voxgig_map_set(dst, voxgig_map_key_at(src, i), v_share(voxgig_map_val_at(src, i)));
      }
    } else {
      ctx->ctrl->paging = paging;
    }
  }
}

static void paging_hook(Feature* f, const char* name, Context* ctx) {
  PagingFeature* pf = (PagingFeature*)f;
  if (strcmp(name, "PreRequest") == 0) {
    paging_pre_request(pf, ctx);
  } else if (strcmp(name, "PreResult") == 0) {
    paging_read(pf, ctx, false);
  } else if (strcmp(name, "PreDone") == 0 && ctx->result && paging_given(ctx->result->paging) &&
             voxgig_is_list(ctx->result->resdata) && voxgig_isempty(ctx->result->resdata)) {
    // Only now are the records of a page unwrapped, and one without any ends a
    // scroll.
    paging_read(pf, ctx, true);
  }
}

static const FeatureVT PAGING_VT = {
  paging_name, paging_active, paging_add_options, paging_init, paging_hook,
  NULL, // paging state observed via result.paging, not a track snapshot
};

Feature* feature_paging_new(void) {
  PagingFeature* pf = (PagingFeature*)v_defer(calloc(1, sizeof(PagingFeature)), free);
  pf->base.vt = &PAGING_VT;
  pf->name = "paging";
  pf->active = true; // matches rust new() (overridden by init from options)
  pf->add_opts = NULL;
  pf->options = voxgig_new_undef();
  pf->last = v_noval();
  v_slot(&pf->last);
  return (Feature*)pf;
}
