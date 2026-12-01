// The transport the pipeline calls (mirrors utility/fetcher.rs): a
// caller-supplied system.fetch when there is one, else the SDK's own
// (utility/http.c).

#include "sdk.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define GETONLY_ENV "VOXGIG_GETONLY_GUARD"

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
PNError* fetcher_getonly_refusal(Context* ctx, const char* fullurl, const char* raw) {
  const char* flag = getenv(GETONLY_ENV);
  char method[16] = "GET";
  if (NULL != raw && '\0' != raw[0]) {
    size_t n = 0;
    for (; '\0' != raw[n] && n < sizeof(method) - 1; n++) {
      method[n] = (char)toupper((unsigned char)raw[n]);
    }
    method[n] = '\0';
  }
  if (NULL == flag || 0 != strcmp(flag, "TRUE") || 0 == strcmp(method, "GET")) {
    return NULL;
  }
  const char* scheme = strstr(fullurl, "://");
  const char* path = NULL == scheme ? fullurl : scheme + 3 + strcspn(scheme + 3, "/?#");
  int plen = (int)strcspn(path, "?#");
  char buf[512];
  snprintf(buf, sizeof(buf), "[GET-ONLY GUARD] blocked %s %.*s", method,
           0 == plen ? 1 : plen, 0 == plen ? "/" : path);
  return context_make_error(ctx, "fetch_getonly_block", buf);
}

#define REDIRECT_MAX 5

static int same_text(const char* a, const char* b) {
  for (; '\0' != *a && tolower((unsigned char)*a) == tolower((unsigned char)*b); a++, b++) {}
  return tolower((unsigned char)*a) == tolower((unsigned char)*b);
}

// The Location resolved against the URL that answered with it (RFC 3986
// 5.2), or NULL when the base has no scheme. The caller frees it.
static char* resolve_location(const char* base, const char* raw) {
  size_t n = 0, rlen = strlen(raw);
  char* loc = (char*)malloc(rlen + 1);
  for (size_t i = 0; i < rlen && '#' != raw[i]; i++) {
    if (!isspace((unsigned char)raw[i])) loc[n++] = raw[i];
  }
  loc[n] = '\0';
  size_t s = 0;
  while (isalnum((unsigned char)loc[s]) || (0 < s && '\0' != loc[s] && NULL != strchr("+-.", loc[s]))) {
    s++;
  }
  if (0 < s && isalpha((unsigned char)loc[0]) && ':' == loc[s]) return loc;

  const char* sep = strstr(base, "://");
  if (NULL == sep) {
    free(loc);
    return NULL;
  }
  const char* auth = sep + 3;
  const char* path = auth + strcspn(auth, "/?#");
  size_t plen = strcspn(path, "?#");
  const char* query = '?' == path[plen] ? path + plen : "";
  size_t qlen = strcspn(query, "#");
  size_t cap = strlen(base) + n + 4;
  char* out = (char*)malloc(cap);
  if ('/' == loc[0] && '/' == loc[1]) {
    snprintf(out, cap, "%.*s:%s", (int)(sep - base), base, loc);
    free(loc);
    return out;
  }

  const char* lq = strchr(loc, '?');
  size_t lplen = NULL == lq ? n : (size_t)(lq - loc);
  char* merged = (char*)malloc(cap);
  if (0 == lplen) {
    snprintf(merged, cap, "%.*s", 0 == plen ? 1 : (int)plen, 0 == plen ? "/" : path);
    if (NULL == lq) lq = query;
  } else if ('/' == loc[0]) {
    snprintf(merged, cap, "%.*s", (int)lplen, loc);
  } else {
    size_t dir = plen;
    while (0 < dir && '/' != path[dir - 1]) dir--;
    snprintf(merged, cap, "%.*s%.*s", 0 == dir ? 1 : (int)dir, 0 == dir ? "/" : path,
      (int)lplen, loc);
  }
  if (NULL == lq) lq = "";

  size_t mlen = strlen(merged), count = 0;
  const char** segs = (const char**)malloc(sizeof(char*) * (mlen + 2));
  size_t* lens = (size_t*)malloc(sizeof(size_t) * (mlen + 2));
  for (const char* p = merged;; ) {
    size_t len = strcspn(p, "/");
    if (2 == len && 0 == strncmp(p, "..", 2)) {
      if (1 < count) count--;
    } else if (!(1 == len && '.' == p[0])) {
      segs[count] = p;
      lens[count++] = len;
    }
    if ('\0' == p[len]) {
      if ((1 == len && '.' == p[0]) || (2 == len && 0 == strncmp(p, "..", 2))) {
        segs[count] = p + len;
        lens[count++] = 0;
      }
      break;
    }
    p += len + 1;
  }
  size_t o = (size_t)snprintf(out, cap, "%.*s", (int)(path - base), base);
  for (size_t i = 0; i < count; i++) {
    o += (size_t)snprintf(out + o, cap - o, "%s%.*s", 0 == i ? "" : "/", (int)lens[i], segs[i]);
  }
  snprintf(out + o, cap - o, "%.*s", (int)(lq == query ? qlen : strlen(lq)), lq);
  free(segs);
  free(lens);
  free(merged);
  free(loc);
  return out;
}

static int same_origin(const char* a, const char* b) {
  const char* as = strstr(a, "://");
  const char* bs = strstr(b, "://");
  if (NULL == as || NULL == bs) return 0;
  size_t alen = (size_t)(as - a) + 3 + strcspn(as + 3, "/?#");
  size_t blen = (size_t)(bs - b) + 3 + strcspn(bs + 3, "/?#");
  if (alen != blen) return 0;
  for (size_t i = 0; i < alen; i++) {
    if (tolower((unsigned char)a[i]) != tolower((unsigned char)b[i])) return 0;
  }
  return 1;
}

// What another origin is not sent: the names every client drops, and
// whatever the SDK holds as a secret, by its name or by its value.
static int is_credential(Context* ctx, const char* name, voxgig_value* value) {
  return same_text(name, "authorization") || same_text(name, "cookie") ||
    same_text(name, "proxy-authorization") ||
    clean_secret_util(ctx, name, voxgig_is_string(value) ? voxgig_as_string(value) : NULL);
}

// The request as another origin may see it: without its credentials.
static voxgig_value* without_credentials(Context* ctx, voxgig_value* fetchdef) {
  voxgig_value* copy = voxgig_clone(fetchdef);
  voxgig_value* headers = getp(copy, "headers");
  if (voxgig_is_map(headers)) {
    voxgig_map* hm = voxgig_as_map(headers);
    voxgig_value* kept = cmap(0);
    for (size_t i = 0; i < hm->len; i++) {
      const char* name = hm->entries[i].key;
      if (!is_credential(ctx, name, hm->entries[i].value)) {
        setp(kept, name, hm->entries[i].value);
      }
    }
    setp(copy, "headers", kept);
  }
  return copy;
}

static bool content_header(const char* name) {
  const char* want = "content-";
  for (; '\0' != *want; want++, name++) {
    if (tolower((unsigned char)*name) != *want) return false;
  }
  return true;
}

static bool has_body(voxgig_value* def) {
  voxgig_value* body = getp(def, "body");
  return !v_is_noval(body) && !v_is_null(body);
}

// The next hop's request: the method a 303, or a 301 or 302 to a POST, turns
// into GET, without the content headers then, and without the credentials on
// another origin.
static voxgig_value* hop_def(Context* ctx, voxgig_value* def, const char* method, bool toget,
                             bool cross, voxgig_value* body) {
  voxgig_value* next = voxgig_new_map();
  voxgig_map* dm = voxgig_as_map(def);
  for (size_t i = 0; i < dm->len; i++) {
    const char* key = dm->entries[i].key;
    if (0 != strcmp(key, "headers") && 0 != strcmp(key, "body")) {
      setp(next, key, voxgig_retain(dm->entries[i].value));
    }
  }
  setp(next, "method", v_str(toget ? "GET" : method));
  voxgig_value* headers = getp(def, "headers");
  voxgig_value* kept = voxgig_new_map();
  if (voxgig_is_map(headers)) {
    voxgig_map* hm = voxgig_as_map(headers);
    for (size_t i = 0; i < hm->len; i++) {
      const char* name = hm->entries[i].key;
      bool dropped = (toget && content_header(name)) ||
        (cross && is_credential(ctx, name, hm->entries[i].value));
      if (!dropped) setp(kept, name, voxgig_retain(hm->entries[i].value));
    }
  }
  setp(next, "headers", kept);
  if (NULL != body) setp(next, "body", body);
  return next;
}

// A file transfer decides each hop for itself: a capability URL on another
// origin is registered before anything can record it, the hop rule refuses,
// and a stream body is sent again only from its reopen.
static voxgig_value* transfer_hop(Context* ctx, const TransferView* view, voxgig_value** def,
                                  const char* url, const char* next, voxgig_value* res,
                                  int64_t status, PNError** err) {
  const char* method = get_str(*def, "method");
  if (NULL == method || '\0' == method[0]) method = "GET";
  bool toget = 303 == status ? !same_text(method, "HEAD") && !same_text(method, "GET")
    : same_text(method, "POST") && 307 != status && 308 != status;
  bool cross = !same_origin(url, next);
  if (cross) transfer_register_capability(ctx, next);
  bool upload = 0 == strcmp(view->direction, "write") || has_body(*def);
  const char* why = transfer_hop_refusal(ctx, upload, url, next);
  voxgig_value* body = toget || !has_body(*def) ? NULL : getp(*def, "body");
  if (NULL == why && NULL != body && voxgig_is_func(body)) {
    voxgig_value* reopen = getp(*def, "reopen");
    if (voxgig_is_func(reopen)) body = call_vfn(reopen, voxgig_new_undef());
    else why = "its body, a stream, cannot be sent again";
  }
  voxgig_value* stream = getp(res, "stream");
  if (voxgig_is_func(stream)) call_vfn(stream, v_str("cancel"));
  if (NULL != why) {
    *err = transfer_redirect_refused(ctx, status, why);
    return NULL;
  }
  *def = hop_def(ctx, *def, method, toget, cross, body);
  return *def;
}

// The default transport follows no redirect. A GET or HEAD follows one here,
// unless the fetch definition says "manual", each hop passing the GET-only
// guard first; past REDIRECT_MAX hops, or where a body would go to another
// origin, the 3xx is the answer. Another origin is not sent the request's
// credentials. A file transfer follows by its own rule (transfer_hop).
static voxgig_value* follow_redirects(Context* ctx, const char* fullurl,
                                      voxgig_value* fetchdef, PNError** err) {
  TransferView view;
  bool transfer = transfer_view(ctx, fetchdef, &view);
  const char* method = get_str(fetchdef, "method");
  const char* redirect = get_str(fetchdef, "redirect");
  int follow = (transfer || NULL == method || '\0' == method[0] || same_text(method, "GET") ||
    same_text(method, "HEAD")) && !(NULL != redirect && 0 == strcmp(redirect, "manual"));
  char* url = (char*)malloc(strlen(fullurl) + 1);
  strcpy(url, fullurl);
  for (int hops = 0;; hops++) {
    *err = fetcher_getonly_refusal(ctx, url, get_str(fetchdef, "method"));
    voxgig_value* res = NULL != *err ? NULL : http_fetch(ctx, url, fetchdef, err);
    const char* location = NULL == res ? NULL : get_str(getp(res, "headers"), "location");
    int64_t status = NULL == res ? -1 : to_int(getp(res, "status"));
    int moved = 301 == status || 302 == status || 303 == status || 307 == status || 308 == status;
    char* next = follow && moved && NULL != location && hops < REDIRECT_MAX
      ? resolve_location(url, location) : NULL;
    if (NULL == next) {
      free(url);
      return res;
    }
    if (transfer) {
      if (NULL == transfer_hop(ctx, &view, &fetchdef, url, next, res, status, err)) {
        free(next);
        free(url);
        return NULL;
      }
    } else if (!same_origin(url, next)) {
      if (has_body(fetchdef)) {
        free(next);
        free(url);
        return res;
      }
      fetchdef = without_credentials(ctx, fetchdef);
    }
    free(url);
    url = next;
  }
}

typedef struct {
  Context* ctx;
  voxgig_value* fetch;
  const char* url;
} SuppliedCall;

static voxgig_value* supplied_send(void* user, voxgig_value* fetchdef, PNError** err) {
  SuppliedCall* call = (SuppliedCall*)user;
  voxgig_value* args = clist(2, v_str(call->url), v_share(fetchdef));
  voxgig_value* out = call_vfn(call->fetch, args);
  const char* emsg = get_str(out, "__err__");
  if (emsg) {
    *err = context_make_error(call->ctx, "fetch_system", emsg);
    return NULL;
  }
  return out;
}

voxgig_value* fetcher_util(Fetcher* self, Context* ctx, const char* fullurl,
                           voxgig_value* fetchdef, PNError** err) {
  (void)self;
  *err = NULL;

  ProjectNameSDK* client = ctx->client;
  if (!client) {
    *err = context_make_error(ctx, "fetch_no_client", "Expected context client.");
    return NULL;
  }

  const char* mode = client->mode;
  if (strcmp(mode, "live") != 0) {
    char buf[512];
    snprintf(buf, sizeof(buf), "Request blocked by mode: \"%s\" (URL was: \"%s\")",
             mode, fullurl);
    *err = context_make_error(ctx, "fetch_mode_block", buf);
    return NULL;
  }

  voxgig_value* options = sdk_options_map(client);
  voxgig_value* testactive;
  {
    const char* keys[4] = {"feature", "test", "active", NULL};
    testactive = getpath_c(options, keys);
  }
  if (voxgig_is_bool(testactive) && voxgig_as_bool(testactive)) {
    char buf[512];
    snprintf(buf, sizeof(buf),
             "Request blocked as test feature is active (URL was: \"%s\")", fullurl);
    *err = context_make_error(ctx, "fetch_test_block", buf);
    return NULL;
  }

  voxgig_value* sys_fetch = getpath2(options, "system", "fetch");

  if (v_is_noval(sys_fetch) || v_is_null(sys_fetch)) {
    return follow_redirects(ctx, fullurl, fetchdef, err);
  }

  if (voxgig_is_func(sys_fetch)) {
    // Caller-supplied transport: called with [url, fetchdef]; returns a
    // transport-shaped response map (an "__err__" entry signals failure). It
    // decides redirects for itself; a transfer's limits are checked around it.
    SuppliedCall call = { ctx, sys_fetch, fullurl };
    TransferView view;
    return transfer_view(ctx, fetchdef, &view)
      ? transfer_timed_fetch(ctx, fetchdef, supplied_send, &call, err)
      : supplied_send(&call, fetchdef, err);
  }

  *err = context_make_error(ctx, "fetch_invalid", "system.fetch is not a valid function");
  return NULL;
}
