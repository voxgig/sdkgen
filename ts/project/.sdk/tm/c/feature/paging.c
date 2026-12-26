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

#include "sdk.h"
#include "ascii.h"

#include <stdlib.h>
#include <stdio.h>
#include <string.h>

typedef struct {
  Feature base;
  char* name;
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

// Extract the URL of the `rel="next"` entry from a Link header value. Returns
// a malloc'd string (caller frees) or NULL.
static char* link_next(const char* link) {
  const char* p = link;
  while (1) {
    const char* comma = strchr(p, ',');
    size_t seglen = comma ? (size_t)(comma - p) : strlen(p);

    // Lowercase copy of the segment for the rel="next" test.
    char* lower = (char*)malloc(seglen + 1);
    for (size_t i = 0; i < seglen; i++) lower[i] = (char)ascii_lower((unsigned char)p[i]);
    lower[seglen] = '\0';
    bool match = strstr(lower, "rel=\"next\"") != NULL || strstr(lower, "rel=next") != NULL;
    free(lower);

    if (match) {
      // rust: seg.find('<')? and seg.find('>')? — absence returns None from
      // the whole function.
      const char* open = NULL;
      for (size_t i = 0; i < seglen; i++) {
        if (p[i] == '<') { open = &p[i]; break; }
      }
      if (!open) return NULL;
      const char* close = NULL;
      for (size_t i = 0; i < seglen; i++) {
        if (p[i] == '>') { close = &p[i]; break; }
      }
      if (!close) return NULL;
      if (open < close) {
        size_t len = (size_t)(close - open) - 1;
        char* out = (char*)malloc(len + 1);
        memcpy(out, open + 1, len);
        out[len] = '\0';
        return out;
      }
    }

    if (!comma) break;
    p = comma + 1;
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

// What the answer holds at a path the model writes between backticks.
static voxgig_value* paging_at(SdkResult* result, voxgig_value* path) {
  if (!voxgig_is_string(path)) return v_undef();
  char* bare = voxgig_replace_str(voxgig_as_string(path), "`", "");
  voxgig_value* answer = cmap(2, "headers", result->headers, "body", result->body);
  voxgig_value* out = getpath_dotted(answer, bare);
  free(bare);
  return out;
}

// A cursor or a link is text or a number. An empty text is none, as a last
// page's cursor often is.
static voxgig_value* paging_mark(voxgig_value* val) {
  bool text = voxgig_is_string(val) && voxgig_as_string(val)[0] != '\0';
  return text || voxgig_is_number(val) ? val : v_undef();
}

static bool paging_in_body(voxgig_value* point, const char* name) {
  voxgig_value* fields = getp(point, "fields");
  if (!voxgig_is_list(fields)) return false;
  voxgig_list* l = voxgig_as_list(fields);
  for (size_t i = 0; i < l->len; i++) {
    if (v_str_eq(l->items[i], name)) return true;
  }
  return false;
}

static bool paging_declares(voxgig_value* point, const char* name) {
  if (paging_in_body(point, name)) return true;
  voxgig_value* query = getpath2(point, "args", "query");
  if (!voxgig_is_list(query)) return false;
  voxgig_list* l = voxgig_as_list(query);
  for (size_t i = 0; i < l->len; i++) {
    if (v_str_eq(getp(l->items[i], "name"), name)) return true;
    if (v_str_eq(getp(l->items[i], "orig"), name)) return true;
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

static bool paging_foreign(const char* link, const char* base) {
  size_t n = paging_origin_len(link);
  if (n == 0) return false;
  size_t b = paging_origin_len(base ? base : "");
  return n != b || ascii_ncasecmp(link, base, n) != 0;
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
// the link, by hand: C has no resolver. A link on that URL's origin comes back
// as its path and query; an absolute link is left as it is. The caller frees.
static char* paging_resolve(const char* link, const char* url) {
  if (!url || !url[0] || paging_has_scheme(link)) return paging_copy(link, strlen(link));
  size_t ln = strcspn(link, "#");
  size_t on = paging_origin_len(url);
  if (ln >= 2 && link[0] == '/' && link[1] == '/') {
    size_t sn = on ? strcspn(url, ":") + 1 : 0;
    char* out = (char*)malloc(sn + ln + 1);
    memcpy(out, url, sn);
    memcpy(out + sn, link, ln);
    out[sn + ln] = 0;
    return out;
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
  if (rp == 0) {
    path = paging_copy(from, bp);
    if (!q && bp < fn) {
      q = from + bp + 1;
      qn = fn - bp - 1;
    }
  } else {
    size_t dn = 0;
    if (link[0] != '/') {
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
  size_t size = strlen(path) + qn + 3;
  char* out = (char*)malloc(size);
  snprintf(out, size, "%s%s%s%.*s", '/' == path[0] ? "" : "/", path, q ? "?" : "", (int)qn, q ? q : "");
  free(path);
  return out;
}

// The request goes to the link's path and query, on the SDK's own origin.
static void paging_follow(Spec* spec, const char* next) {
  const char* rest = next + paging_origin_len(next);
  size_t restlen = strcspn(rest, "#");
  size_t pathlen = strcspn(rest, "?#");

  voxgig_value* query = voxgig_new_map();
  const char* q = rest + pathlen;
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
      setp(query, key, v_str(val));
      free(key);
      free(val);
    }
    q += pairlen + 1;
  }
  if (v_is_list(spec->authquery)) {
    voxgig_list* names = voxgig_as_list(spec->authquery);
    for (size_t i = 0; i < names->len; i++) {
      if (!voxgig_is_string(names->items[i])) continue;
      const char* key = voxgig_as_string(names->items[i]);
      setp(query, key, getp(spec->query, key));
    }
  }

  paging_set_str(&spec->base, spec->base, paging_origin_len(spec->base));
  paging_set_str(&spec->prefix, "", 0);
  paging_set_str(&spec->path, rest, pathlen);
  paging_set_str(&spec->suffix, "", 0);
  spec->followed = true;
  spec->query = query;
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
  voxgig_value* kind = getp(ctx->point, "kind");
  if (voxgig_is_string(kind) && strcmp(voxgig_as_string(kind), "graphql") == 0) {
    paging_graphql_pre_request(pf, ctx, paging);
    return;
  }

  voxgig_value* cursor = getp(paging, "cursor");
  voxgig_value* next = getp(paging, "next");
  if (paging_given(cursor)) {
    setp(paging_place(ctx, cursor_param), cursor_param, cursor);
  } else if (voxgig_is_string(next) && !paging_foreign(voxgig_as_string(next), ctx->spec->base)) {
    paging_follow(ctx->spec, voxgig_as_string(next));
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

static void paging_pre_result(PagingFeature* pf, Context* ctx) {
  voxgig_value* options = pf->options;
  if (!pf->active || !is_list_op(options, ctx->op->name)) return;
  if (!ctx->result) return;

  voxgig_value* headers = ctx->result->headers;
  voxgig_value* body = ctx->result->body;

  // The parts of a page the model finds in the answer. Each is read at its
  // path alone, and the others under their usual names in the body.
  voxgig_value* form = paging_form(ctx->point);
  bool own_cursor = paging_given(getp(form, "cursor"));

  voxgig_value* paging = voxgig_new_map();
  setp(paging, "hasMore", v_bool(false));
  header_num(headers, "x-page", paging, "page");
  paging_num(paging_at(ctx->result, getp(form, "total")), paging, "totalCount");
  header_num(headers, "x-total-count", paging, "totalCount");
  header_num(headers, "x-next-page", paging, "nextPage");

  // Link: <...>; rel="next"
  voxgig_value* linkv = fheader_get(headers, "link");
  if (voxgig_is_string(linkv)) {
    char* next = link_next(voxgig_as_string(linkv));
    if (next) {
      setp(paging, "next", v_str(next));
      free(next);
    }
  }

  // Set when the response states hasMore outright, rather than leaving it to
  // be inferred from the presence of a cursor.
  bool explicit_more = false;

  // Relay connections carry the cursor in pageInfo, at the path the model
  // recorded for this op.
  voxgig_value* page = getpath2(ctx->point, "graphql", "page");
  if (voxgig_is_map(page) && voxgig_is_map(body)) {
    // `connpath` locates the connection object inside the response envelope
    // (data.<field>); the cursor/more paths are relative to it.
    voxgig_value* conn = body;
    voxgig_value* cpv = getp(page, "connpath");
    if (voxgig_is_string(cpv) && voxgig_as_string(cpv)[0] != '\0') {
      voxgig_value* sub = getpath_dotted(body, voxgig_as_string(cpv));
      if (!v_is_noval(sub) && !v_is_null(sub)) conn = sub;
    }

    voxgig_value* curv = getp(page, "cursor");
    if (voxgig_is_string(curv) && voxgig_as_string(curv)[0] != '\0') {
      voxgig_value* cursor = getpath_dotted(conn, voxgig_as_string(curv));
      if (!v_is_noval(cursor) && !v_is_null(cursor)) {
        setp(paging, "cursor", v_share(cursor));
      }
    }

    voxgig_value* morev = getp(page, "more");
    if (voxgig_is_string(morev) && voxgig_as_string(morev)[0] != '\0') {
      voxgig_value* mv = getpath_dotted(conn, voxgig_as_string(morev));
      if (voxgig_is_bool(mv)) {
        setp(paging, "hasMore", v_bool(voxgig_as_bool(mv)));
        explicit_more = true;
      }
    }
  }

  const char* mode = fopt_str(options, "next", "auto");
  voxgig_value* onward = paging_mark(paging_at(ctx->result, getp(form, "next")));
  if (paging_given(onward)) {
    setp(paging, paging_is_link(onward, mode) ? "next" : "cursor", onward);
  }
  if (own_cursor) {
    setp(paging, "cursor", paging_mark(paging_at(ctx->result, getp(form, "cursor"))));
  }
  voxgig_value* flag = paging_at(ctx->result, getp(form, "more"));
  if (voxgig_is_bool(flag)) {
    setp(paging, "hasMore", flag);
    explicit_more = true;
  }

  // Body-level signals; snake_case forms are read first so camelCase wins.
  if (voxgig_is_map(body)) {
    voxgig_value* next = getp(body, "next");
    if (!paging_given(getp(form, "next")) && paging_given(next)) {
      if (!paging_is_link(next, mode)) {
        if (!own_cursor) setp(paging, "cursor", next);
      } else if (v_is_noval(getp(paging, "next"))) {
        setp(paging, "next", next);
      }
    }
    const char* cursors[] = { "next_cursor", "cursor", "nextCursor" };
    for (size_t i = 0; !own_cursor && i < 3; i++) {
      voxgig_value* cursor = getp(body, cursors[i]);
      if (paging_given(cursor)) setp(paging, "cursor", cursor);
    }
    if (v_is_noval(getp(paging, "nextPage"))) {
      voxgig_value* np = getp(body, "nextPage");
      if (v_is_noval(np) || v_is_null(np)) np = getp(body, "next_page");
      if (voxgig_is_number(np) || voxgig_is_string(np)) {
        setp(paging, "nextPage", np);
      }
    }
    const char* flags[] = { "has_more", "hasMore" };
    for (size_t i = 0; !paging_given(getp(form, "more")) && i < 2; i++) {
      bool has_more;
      if (get_bool(body, flags[i], &has_more)) {
        setp(paging, "hasMore", v_bool(has_more));
        explicit_more = true;
      }
    }
  }

  // A link to another origin is recorded, never followed, and ends the walk.
  voxgig_value* given = ctx->spec ? NULL : option_value(ctx, option_entry("base"));
  const char* base = ctx->spec ? ctx->spec->base
    : voxgig_is_string(given) ? voxgig_as_string(given) : NULL;
  if (ctx->spec && voxgig_is_string(getp(paging, "next"))) {
    char* resolved = paging_resolve(voxgig_as_string(getp(paging, "next")), ctx->spec->url);
    setp(paging, "next", v_str(resolved));
    free(resolved);
  }
  voxgig_value* link = getp(paging, "next");
  if (voxgig_is_string(link) && paging_foreign(voxgig_as_string(link), base)) {
    setp(paging, "foreign", link);
    setp(paging, "next", v_undef());
  }

  // Cursor presence only INFERS another page. When the server stated the
  // answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
  // that wins: a final page normally carries both an end cursor and
  // hasNextPage false, and inferring from the cursor there would send the
  // caller back for a page that does not exist, forever.
  bool hm = false;
  bool has = get_bool(paging, "hasMore", &hm);
  bool is_true = has && hm;
  if (!explicit_more && !is_true &&
      (!v_is_noval(getp(paging, "next")) || !v_is_noval(getp(paging, "cursor")) ||
       !v_is_noval(getp(paging, "nextPage")))) {
    setp(paging, "hasMore", v_bool(true));
  }

  if (!v_is_noval(getp(paging, "foreign")) && v_is_noval(getp(paging, "cursor")) &&
      v_is_noval(getp(paging, "nextPage"))) {
    setp(paging, "hasMore", v_bool(false));
  }

  ctx->result->paging = paging;
  pf->last = paging;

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
    paging_pre_result(pf, ctx);
  }
}

static const FeatureVT PAGING_VT = {
  paging_name, paging_active, paging_add_options, paging_init, paging_hook,
  NULL, // paging state observed via result.paging, not a track snapshot
};

Feature* feature_paging_new(void) {
  PagingFeature* pf = (PagingFeature*)calloc(1, sizeof(PagingFeature));
  pf->base.vt = &PAGING_VT;
  pf->name = strdup("paging");
  pf->active = true; // matches rust new() (overridden by init from options)
  pf->add_opts = NULL;
  pf->options = voxgig_new_undef();
  pf->last = voxgig_new_undef();
  return (Feature*)pf;
}
