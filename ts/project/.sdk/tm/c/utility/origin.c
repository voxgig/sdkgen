// The API's origins, and the bare request sent to any other (mirrors
// utility/OriginUtility.ts).

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// A text as it is put together, malloc'd.
typedef struct {
  char* at;
  size_t len;
} Built;

static void add(Built* out, const char* text, size_t len) {
  out->at = (char*)realloc(out->at, out->len + len + 1);
  memcpy(out->at + out->len, text, len);
  out->len += len;
  out->at[out->len] = '\0';
}

// The length of the scheme a URL opens with, its colon included.
static size_t scheme_size(const char* url) {
  if (!ascii_alpha((unsigned char)url[0])) return 0;
  for (size_t i = 0; '\0' != url[i]; i++) {
    if (':' == url[i]) return i + 1;
    if (!ascii_alnum((unsigned char)url[i]) && NULL == strchr("+.-", url[i])) return 0;
  }
  return 0;
}

// The length of the host that opens an authority: a name, or an address in
// brackets. 0 where it is neither.
static size_t host_size(const char* text, size_t len) {
  size_t n = 0;
  if (0 < len && '[' == text[0]) {
    bool colon = false;
    for (n = 1; n < len && ']' != text[n]; n++) {
      colon = colon || ':' == text[n];
      if (!ascii_xdigit((unsigned char)text[n]) && NULL == strchr(":.", text[n])) return 0;
    }
    return colon && n < len ? n + 1 : 0;
  }
  for (; n < len && ':' != text[n]; n++) {
    unsigned char c = (unsigned char)text[n];
    if (c < 0x80 && !ascii_alnum(c) && NULL == strchr("._~-", c)) return 0;
  }
  return n;
}

// A port as written after its host, -1 where it is none.
static int port_of(const char* text, size_t len, int usual) {
  if (0 == len || (1 == len && ':' == text[0])) return usual;
  int port = 0;
  for (size_t i = 1; i < len; i++) {
    if (!ascii_digit((unsigned char)text[i]) || 65535 < port) return -1;
    port = port * 10 + (text[i] - '0');
  }
  return ':' == text[0] && port <= 65535 ? port : -1;
}

// An http or https URL's origin, malloc'd: empty for any other text, and for a
// host or port that a caller's transport could read another way.
char* origin_of(const char* url) {
  size_t named = NULL == url ? 0 : scheme_size(url);
  int usual = 5 == named && 0 == ascii_ncasecmp(url, "http:", 5) ? 80
    : 6 == named && 0 == ascii_ncasecmp(url, "https:", 6) ? 443 : 0;
  if (0 == usual || 0 != strncmp(url + named, "//", 2)) return strdup("");
  const char* server = url + named + 2;
  size_t len = strcspn(server, "/?#");
  for (size_t i = 0; i < len; i++) {
    unsigned char c = (unsigned char)server[i];
    if ('\\' == c || 0x7f == c || c <= 0x20) return strdup("");
  }
  const char* user = (const char*)memchr(server, '@', len);
  if (NULL != user) {
    len -= (size_t)(user + 1 - server);
    server = user + 1;
  }
  size_t host = host_size(server, len);
  int port = port_of(server + host, len - host, usual);
  if (0 == host || port < 0) return strdup("");
  char tail[12] = "";
  if (usual != port) snprintf(tail, sizeof(tail), ":%d", port);
  size_t size = named + 2 + host + strlen(tail) + 1;
  char* out = (char*)malloc(size);
  snprintf(out, size, "%.*s//%.*s%s", (int)named, url, (int)host, server, tail);
  for (char* c = out; '\0' != *c; c++) *c = (char)ascii_lower((unsigned char)*c);
  return out;
}

// The origins a link declares for itself; the model's bn.link.origins.
voxgig_value* link_origins(voxgig_value* link) { return clean_values(getp(link, "origins")); }

// Where the variable that opens a text ends: `{name}`, with no brace in it;
// else 0.
static size_t variable_end(const char* text) {
  size_t len = '{' == text[0] ? strcspn(text + 1, "{}") : 0;
  return 0 < len && '}' == text[1 + len] ? len + 2 : 0;
}

// The text a map holds under a name, NULL for none and for an empty one.
static const char* own(voxgig_value* map, const char* name) {
  const char* text = get_str(map, name);
  return NULL == text || '\0' == text[0] ? NULL : text;
}

// A point's server as the client reaches it, `{ url, missing }`: each variable
// at the caller's value by its name, else its default, else, in test mode, a
// stand-in.
voxgig_value* server_url(Context* ctx, voxgig_value* server) {
  voxgig_value* given = getp(option_value(ctx, DERIVED.server), "variable");
  voxgig_value* testmode = option_value(ctx, DERIVED.testmode);
  const char* declared = own(server, "template");
  if (NULL == declared) declared = own(server, "url");
  if (NULL == declared) declared = "";
  voxgig_value* missing = v_list();
  Built url = { strdup(""), 0 };
  for (const char* at = declared; '\0' != *at;) {
    size_t end = variable_end(at);
    if (0 == end) {
      add(&url, at++, 1);
      continue;
    }
    voxgig_value* name = voxgig_new_string_n(at + 1, end - 2);
    const char* value = own(given, voxgig_as_string(name));
    if (NULL == value) value = own(getp(server, "variables"), voxgig_as_string(name));
    if (NULL != value) {
      add(&url, value, strlen(value));
    } else if (voxgig_is_bool(testmode) && voxgig_as_bool(testmode)) {
      add(&url, "test-", 5);
      add(&url, at + 1, end - 2);
    } else {
      voxgig_list_push(voxgig_as_list(missing), name);
      add(&url, at, end);
    }
    at += end;
  }

  // A variable that opens the URL stands for its origin, as apidef reads it.
  size_t opened = variable_end(declared);
  bool whole = 0 == voxgig_as_list(missing)->len;
  if (whole && 0 < opened && ('\0' == declared[opened] || NULL != strchr("/?#", declared[opened])) &&
      '/' != url.at[0] && 0 != strncmp(url.at + scheme_size(url.at), "//", 2)) {
    Built named = { strdup("https://"), 8 };
    add(&named, url.at, url.len);
    free(url.at);
    url = named;
  }
  voxgig_value* base = option_value(ctx, option_entry("base"));
  if (whole && 0 < url.len && 0 == scheme_size(url.at) && voxgig_is_string(base)) {
    char* joined = transfer_resolve_location(voxgig_as_string(base), url.at);
    if (NULL != joined) {
      free(url.at);
      url = (Built){ joined, strlen(joined) };
    }
  }
  return cmap(2, "url", voxgig_new_string_take(url.at, url.len), "missing", missing);
}

static bool names(const char* declared, const char* origin) {
  if (NULL == declared || NULL != strpbrk(declared, "{}")) return false;
  char* named = origin_of(declared);
  bool same = 0 == strcmp(named, origin);
  free(named);
  return same;
}

static bool declares(Context* ctx, const char* origin, voxgig_value* link) {
  voxgig_value* base = option_value(ctx, option_entry("base"));
  const char* first = voxgig_is_string(base) ? voxgig_as_string(base) : "";
  if ('\0' == first[0]) first = own(ctx_out_extra_get(ctx, "direct"), "path");
  if (names(first, origin)) return true;
  voxgig_value* servers = getp(ctx->point, "servers");
  for (size_t i = 0; voxgig_is_list(servers) && i < voxgig_as_list(servers)->len; i++) {
    voxgig_value* filled = server_url(ctx, voxgig_as_list(servers)->items[i]);
    if (0 == voxgig_as_list(getp(filled, "missing"))->len && names(own(filled, "url"), origin)) {
      return true;
    }
  }
  voxgig_list* origins = voxgig_as_list(link_origins(link));
  for (size_t i = 0; i < origins->len; i++) {
    if (names(voxgig_as_string(origins->items[i]), origin)) return true;
  }
  return false;
}

// The API's origins: the client's base, a server the point declares, an
// origin the link declares, and, without a base, a direct() call's URL. A
// server with a variable left names none. The link is NULL where there is none.
bool api_origin(Context* ctx, const char* url, voxgig_value* link) {
  char* origin = origin_of(url);
  v_scope* step = scope_step();
  bool held = '\0' != origin[0] && declares(ctx, origin, link);
  scope_close(step);
  free(origin);
  return held;
}

static char* method_of(voxgig_value* fetchdef) {
  const char* given = own(fetchdef, "method");
  char* out = strdup(NULL == given ? "GET" : given);
  for (char* c = out; '\0' != *c; c++) *c = (char)ascii_upper((unsigned char)*c);
  return out;
}

// As the transport reads headers: a map alone, a null one left unsent, any
// other as the text that goes out, and each spelling of a name as its own line.
// NULL where it can read none.
static voxgig_value* header_record(voxgig_value* headers) {
  voxgig_value* out = v_map();
  if (!voxgig_is_map(headers)) return v_is_noval(headers) ? out : NULL;
  voxgig_map* m = voxgig_as_map(headers);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_value* val = m->entries[i].value;
    if (v_is_noval(val) || v_is_null(val)) continue;
    const char* name = v_text(header_lower(m->entries[i].key));
    bool whole = voxgig_is_string(val);
    const char* text = whole ? voxgig_as_string(val) : v_text(header_text(name, val));
    size_t len = whole ? voxgig_string_len(val) : strlen(text);
    while (0 < len && ascii_space((unsigned char)*text)) text++, len--;
    while (0 < len && ascii_space((unsigned char)text[len - 1])) len--;
    Built line = { strdup(""), 0 };
    voxgig_value* before = getp(out, name);
    if (voxgig_is_string(before)) {
      add(&line, voxgig_as_string(before), voxgig_string_len(before));
      add(&line, ", ", 2);
    }
    add(&line, text, len);
    setp(out, name, voxgig_new_string_take(line.at, line.len));
  }
  return out;
}

static voxgig_value* bare_read(void* ud, voxgig_value* arg) {
  (void)arg;
  return voxgig_clone((voxgig_value*)ud);
}

static void bare_end(void* ud) {
  v_scope* step = scope_step();
  v_own((voxgig_value*)ud);
  scope_close(step);
}

static voxgig_value* record_of(voxgig_value* bare) {
  return (voxgig_value*)v_closure_of(bare, bare_read);
}

// A bare request's `bare` key holds its URL, method and headers as built, and
// bare_request records the same on its call, so a wrapper that rebuilds the
// definition does not lose it. No wrapper signs it or adds to it, and it is
// refused unless all three still read as built. The record is behind a
// function, which answers a copy: a wrapper can write into any other value.
voxgig_value* mark_bare(const char* url, voxgig_value* fetchdef) {
  v_scope* step = scope_step();
  char* method = method_of(fetchdef);
  voxgig_value* headers = header_record(getp(fetchdef, "headers"));
  voxgig_value* record = v_keep(cmap(3, "url", v_str(url), "method", v_str(method),
    "headers", NULL == headers ? v_map() : headers));
  free(method);
  scope_close(step);
  voxgig_value* bare = v_closure(bare_read, record, bare_end);
  setp(fetchdef, "bare", bare);
  return bare;
}

bool is_bare(voxgig_value* fetchdef) {
  v_scope* step = scope_step();
  bool bare = NULL != record_of(getp(fetchdef, "bare"));
  scope_close(step);
  return bare;
}

bool trust_holds(Context* ctx, const char* url, const char* first, voxgig_value* fetchdef) {
  char* began = origin_of(first);
  char* origin = origin_of(url);
  bool same = 0 == strcmp(began, origin);
  free(began);
  free(origin);
  return (same && !is_bare(fetchdef)) || api_origin(ctx, url, NULL);
}

// The record of a bare request: its definition's, else its call's for the URL.
// While a call has one on its way, a request to neither its URL nor one of the
// API's origins is that request with its URL changed.
voxgig_value* bare_of(Context* ctx, const char* url, voxgig_value* fetchdef) {
  voxgig_value* held = getp(fetchdef, "bare");
  if (NULL != record_of(held)) return held;
  voxgig_value* calls = ctx_out_extra_get(ctx, "bare");
  size_t len = voxgig_is_list(calls) ? voxgig_as_list(calls)->len : 0;
  for (size_t i = 0; i < len; i++) {
    voxgig_value* one = voxgig_as_list(calls)->items[i];
    const char* built = own(record_of(one), "url");
    if (NULL != built && 0 == strcmp(url, built)) return one;
  }
  return 0 == len || api_origin(ctx, url, NULL) ? NULL : voxgig_as_list(calls)->items[len - 1];
}

static void differing(voxgig_strvec* out, voxgig_value* from, voxgig_value* to) {
  voxgig_map* m = voxgig_as_map(from);
  for (size_t i = 0; i < m->len; i++) {
    const char* name = m->entries[i].key;
    bool seen = v_eq(m->entries[i].value, getp(to, name));
    for (size_t k = 0; !seen && k < out->len; k++) seen = 0 == strcmp(name, out->data[k]);
    if (!seen) voxgig_strvec_push(out, name);
  }
}

static int by_text(const void* a, const void* b) {
  return strcmp(*(char* const*)a, *(char* const*)b);
}

PNError* bare_refusal(Context* ctx, const char* url, voxgig_value* fetchdef, voxgig_value* bare) {
  const char* code = "binary_link_refused";
  voxgig_value* built = record_of(bare);
  char* method = method_of(fetchdef);
  const char* changed = 0 != strcmp(url, get_str(built, "url")) ? "URL"
    : 0 != strcmp(method, get_str(built, "method")) ? "method" : NULL;
  free(method);
  if (NULL != changed) {
    char msg[96];
    snprintf(msg, sizeof(msg), "a request to another origin had its %s changed after it was built",
      changed);
    return context_make_error(ctx, code, msg);
  }
  voxgig_value* now = header_record(getp(fetchdef, "headers"));
  if (NULL == now) {
    return context_make_error(ctx, code,
      "a request to another origin carries headers that cannot be read");
  }
  voxgig_strvec differ = { 0 };
  differing(&differ, getp(built, "headers"), now);
  differing(&differ, now, getp(built, "headers"));
  if (0 == differ.len) return NULL;
  qsort(differ.data, differ.len, sizeof(char*), by_text);
  Built msg = { NULL, 0 };
  const char* said = "a request to another origin had its headers changed after it was built: ";
  add(&msg, said, strlen(said));
  for (size_t i = 0; i < differ.len; i++) {
    if (0 < i) add(&msg, ", ", 2);
    add(&msg, differ.data[i], strlen(differ.data[i]));
  }
  voxgig_strvec_free(&differ);
  return context_make_error(ctx, code, v_text(msg.at));
}

// A bare request as sent, with its own headers and none of a caller's
// transport's credentials, else refused; any other request as it is.
voxgig_value* bare_checked(Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err) {
  *err = NULL;
  voxgig_value* bare = bare_of(ctx, url, fetchdef);
  if (NULL == bare) return fetchdef;
  *err = bare_refusal(ctx, url, fetchdef, bare);
  if (NULL != *err) return NULL;
  voxgig_value* sent = map_copied(fetchdef);
  setp(sent, "headers", map_copied(getp(record_of(bare), "headers")));
  setp(sent, "credentials", v_str("omit"));
  setp(sent, "bare", bare);
  return sent;
}

static voxgig_value* guarded(Fetcher* self, Context* ctx, const char* url, voxgig_value* fetchdef,
                             PNError** err) {
  voxgig_value* checked = bare_checked(ctx, url, fetchdef, err);
  return NULL == checked ? NULL : fetcher_call((Fetcher*)self->state, ctx, url, checked, err);
}

// The check in front of the transport the client installed: its own, or the
// test feature's mock.
Fetcher* bare_guard(Fetcher* inner) { return fetcher_new(guarded, inner); }
