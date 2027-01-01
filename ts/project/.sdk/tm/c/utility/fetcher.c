// The transport the pipeline calls (mirrors utility/fetcher.rs): a
// caller-supplied system.fetch when there is one, else the SDK's own
// (utility/http.c).

#include "scope.h"
#include "ascii.h"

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
      method[n] = (char)ascii_upper((unsigned char)raw[n]);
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
  for (; '\0' != *a && ascii_lower((unsigned char)*a) == ascii_lower((unsigned char)*b); a++, b++) {}
  return ascii_lower((unsigned char)*a) == ascii_lower((unsigned char)*b);
}

// The Location resolved against the URL that answered with it (RFC 3986
// 5.2), or NULL when the base has no scheme. The caller frees it.
static char* resolve_location(const char* base, const char* raw) {
  size_t n = 0, rlen = strlen(raw);
  char* loc = (char*)malloc(rlen + 1);
  for (size_t i = 0; i < rlen && '#' != raw[i]; i++) {
    if (!ascii_space((unsigned char)raw[i])) loc[n++] = raw[i];
  }
  loc[n] = '\0';
  size_t s = 0;
  while (ascii_alnum((unsigned char)loc[s]) || (0 < s && '\0' != loc[s] && NULL != strchr("+-.", loc[s]))) {
    s++;
  }
  if (0 < s && ascii_alpha((unsigned char)loc[0]) && ':' == loc[s]) return loc;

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

char* transfer_resolve_location(const char* base, const char* location) {
  return NULL == base || NULL == location ? NULL : resolve_location(base, location);
}

// What another origin is not sent: a secret, by its name or by its value.
static int is_credential(Context* ctx, const char* name, voxgig_value* value) {
  return same_text(name, "authorization") || same_text(name, "cookie") ||
    same_text(name, "proxy-authorization") ||
    clean_secret_util(ctx, name, voxgig_is_string(value) ? voxgig_as_string(value)
      : v_text(header_text(name, value)));
}

// A credential crosses origins only between two of the API's own.
static bool leaves_api(Context* ctx, const char* url, const char* next) {
  return !(api_origin(ctx, url, NULL) && api_origin(ctx, next, NULL));
}

// An answer after a hop names the URL that gave it, where the fetch did not.
static voxgig_value* answered(voxgig_value* res, const char* url) {
  const char* named = get_str(res, "url");
  if (!voxgig_is_map(res) || (NULL != named && '\0' != named[0])) return res;
  voxgig_value* out = map_copied(res);
  setp(out, "url", v_str(url));
  return out;
}

static bool content_header(const char* name) {
  const char* want = "content-";
  for (; '\0' != *want; want++, name++) {
    if (ascii_lower((unsigned char)*name) != *want) return false;
  }
  return true;
}

static bool has_body(voxgig_value* def) {
  voxgig_value* body = getp(def, "body");
  return !v_is_noval(body) && !v_is_null(body);
}

// The next hop's request: the method a 303, or a 301 or 302 to a POST, turns
// into GET, without the content headers then, and without the credentials on
// an origin that is not the API's.
static voxgig_value* hop_def(Context* ctx, voxgig_value* def, const char* method, bool toget,
                             bool leaves, voxgig_value* body) {
  voxgig_value* next = voxgig_new_map();
  voxgig_map* dm = voxgig_as_map(def);
  for (size_t i = 0; i < dm->len; i++) {
    const char* key = dm->entries[i].key;
    if (0 != strcmp(key, "headers") && 0 != strcmp(key, "body")) {
      setp(next, key, dm->entries[i].value);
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
        (leaves && is_credential(ctx, name, hm->entries[i].value));
      if (!dropped) setp(kept, name, hm->entries[i].value);
    }
  }
  setp(next, "headers", kept);
  if (NULL != body) setp(next, "body", body);
  return next;
}

typedef enum { HOP_ANSWER, HOP_REFUSE, HOP_FOLLOW } HopKind;

typedef struct {
  HopKind kind;
  const char* why;
  char* next;
  bool toget;
  bool cross;
} Hop;

static Hop hop_refuse(const char* why) {
  Hop h = { HOP_REFUSE, why, NULL, false, false };
  return h;
}

// What a request does with an answer: takes it, refuses it, or asks again
// where it points. A governed request (a transfer, or one that carries a
// file) is held to the hop rule; every loop asks this.
static Hop next_hop(Context* ctx, const char* url, voxgig_value* def, voxgig_value* res,
                    int hops) {
  Hop answer = { HOP_ANSWER, NULL, NULL, false, false };
  TransferView view;
  bool transfer = transfer_view(ctx, def, &view);
  bool file = transfer_carries_file(ctx);
  bool governed = transfer || file;
  bool redirected = false;
  get_bool(res, "redirected", &redirected);
  const char* final = get_str(res, "url");
  if (governed && (redirected || (NULL != final && '\0' != final[0] && 0 != strcmp(url, final) &&
      !transfer_same_origin(url, final)))) {
    return hop_refuse("the transport followed a redirect itself");
  }
  int64_t status = to_int(getp(res, "status"));
  bool filed = !transfer && file && (301 == status || 302 == status || 307 == status ||
    308 == status);
  const char* location = get_str(getp(res, "headers"), "location");
  if (NULL == location) location = response_header(getp(res, "headers"), "location");
  bool moved = 301 == status || 302 == status || 303 == status || 307 == status || 308 == status;
  if (!moved) return answer;
  if (NULL == location || '\0' == location[0]) {
    return filed ? hop_refuse("it names no location") : answer;
  }
  if (REDIRECT_MAX <= hops) return filed ? hop_refuse("it is past the redirect limit") : answer;
  char* next = resolve_location(url, location);
  if (NULL == next) return filed ? hop_refuse("its location is not a URL") : answer;

  const char* method = get_str(def, "method");
  if (NULL == method || '\0' == method[0]) method = "GET";
  // As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
  bool toget = 303 == status ? !same_text(method, "HEAD") && !same_text(method, "GET")
    : same_text(method, "POST") && 307 != status && 308 != status;
  if (file && 303 != status && toget) {
    free(next);
    return hop_refuse("it would send the request again without its file");
  }
  bool cross = !transfer_same_origin(url, next);
  bool body = has_body(def);
  const char* direction = transfer ? view.direction : (body && file) ? "write" : NULL;
  if (NULL != direction) {
    if (cross) transfer_register_capability(ctx, next);
    bool upload = 0 == strcmp(direction, "write") || body;
    const char* why = transfer_hop_refusal(ctx, upload, url, next);
    if (NULL == why && body && !toget && voxgig_is_func(getp(def, "body")) &&
        !voxgig_is_func(getp(def, "reopen"))) {
      why = "its body, a stream, cannot be sent again";
    }
    if (NULL != why) {
      free(next);
      return hop_refuse(why);
    }
  } else if (body && cross) {
    free(next);
    return answer;
  }
  Hop h = { HOP_FOLLOW, NULL, next, toget, cross };
  return h;
}

typedef voxgig_value* (*SendFn)(void* user, Context* ctx, const char* url, voxgig_value* def,
                                PNError** err);

static voxgig_value* own_send(void* user, Context* ctx, const char* url, voxgig_value* fetchdef,
                              PNError** err) {
  return http_fetch_hop(ctx, (const char*)user, url, fetchdef, err);
}

// A request that states no bytes is whole with its headers, so what its body
// gives is read before they go.
static PNError* check_empty(Context* ctx, voxgig_value* fetchdef) {
  voxgig_value* body = getp(fetchdef, "body");
  const char* length = get_str(getp(fetchdef, "headers"), "content-length");
  if (!voxgig_is_func(body) || NULL == length || 0 != strcmp("0", length)) return NULL;
  voxgig_value* given = call_vfn(body, voxgig_new_undef());
  const char* failed = get_str(given, "error");
  const char* code = get_str(given, "code");
  return NULL == failed ? NULL : context_make_error(ctx, NULL == code ? "fetch_body" : code, failed);
}

// Each hop passes the GET-only guard first. A request the hop rule does not
// govern follows only as it did: by the SDK's own transport, a GET or HEAD
// not asked to stay manual.
static voxgig_value* hop_loop(Context* ctx, const char* fullurl, voxgig_value* fetchdef,
                              bool follow, SendFn send, void* user, PNError** err) {
  bool governed = transfer_governed(ctx);
  char* url = (char*)malloc(strlen(fullurl) + 1);
  strcpy(url, fullurl);
  int resign = 0;
  bool left = false;
  for (int hops = 0;; hops++) {
    *err = fetcher_getonly_refusal(ctx, url, get_str(fetchdef, "method"));
    // A signature covers one request, so a hop is signed afresh while the
    // chain stays on the API's origins; once it has left them, no hop is
    // signed, and a bare request never is.
    Fetcher* signer = is_bare(fetchdef) ? NULL : ctx->client->signer;
    if (NULL == *err && resign && NULL != signer) {
      fetchdef = fetcher_call(signer, ctx, url, fetchdef, err);
    }
    // Every attempt and every hop: a file can have grown since the last one.
    if (NULL == *err) *err = check_empty(ctx, fetchdef);
    voxgig_value* res = NULL != *err ? NULL : send(user, ctx, url, fetchdef, err);
    if (NULL == res || NULL != *err || (!governed && !follow)) {
      free(url);
      return res;
    }
    Hop h = next_hop(ctx, url, fetchdef, res, hops);
    if (HOP_ANSWER == h.kind) {
      if (0 < hops) res = answered(res, url);
      free(url);
      return res;
    }
    answer_body_cancel(res);
    if (HOP_REFUSE == h.kind) {
      *err = transfer_redirect_refused(ctx, to_int(getp(res, "status")), h.why);
      free(url);
      return NULL;
    }
    const char* method = get_str(fetchdef, "method");
    voxgig_value* body = h.toget || !has_body(fetchdef) ? NULL : getp(fetchdef, "body");
    if (NULL != body && voxgig_is_func(body)) body = call_vfn(getp(fetchdef, "reopen"),
      voxgig_new_undef());
    bool leaves = h.cross && leaves_api(ctx, url, h.next);
    fetchdef = hop_def(ctx, fetchdef, NULL == method || '\0' == method[0] ? "GET" : method,
      h.toget, leaves, body);
    left = left || leaves;
    resign = !left;
    free(url);
    url = h.next;
  }
}

typedef struct {
  voxgig_value* fetch;
} SuppliedCall;

typedef struct {
  SuppliedCall* call;
  const char* url;
  Context* ctx;
} SuppliedSend;

static voxgig_value* supplied_send(void* user, voxgig_value* fetchdef, PNError** err) {
  SuppliedSend* one = (SuppliedSend*)user;
  voxgig_value* args = clist(2, v_str(one->url), fetchdef);
  voxgig_value* out = call_vfn(one->call->fetch, args);
  const char* emsg = get_str(out, "__err__");
  if (emsg) {
    *err = context_make_error(one->ctx, "fetch_system", emsg);
    return NULL;
  }
  return out;
}

// A supplied fetch: a transfer's limits are checked around each call.
static voxgig_value* supplied_hop(void* user, Context* ctx, const char* url, voxgig_value* def,
                                  PNError** err) {
  SuppliedSend one = { (SuppliedCall*)user, url, ctx };
  TransferView view;
  return transfer_view(ctx, def, &view) ? transfer_timed_fetch(ctx, def, supplied_send, &one, err)
    : supplied_send(&one, def, err);
}

// The whole value, and the token after a scheme word.
static void add_stated(Context* ctx, const char* value) {
  clean_add_call_util(ctx, value);
  while (ascii_space((unsigned char)*value)) value++;
  size_t word = ascii_alpha((unsigned char)*value) ? 1 : 0;
  while (0 < word && (ascii_alnum((unsigned char)value[word]) ||
         ('\0' != value[word] && NULL != strchr("_.+-", value[word])))) {
    word++;
  }
  const char* token = value + word;
  while (ascii_space((unsigned char)*token)) token++;
  size_t len = strlen(token);
  while (0 < len && ascii_space((unsigned char)token[len - 1])) len--;
  if (0 == word || token == value + word || 0 == len) return;
  for (size_t i = 0; i < len; i++) {
    if (ascii_space((unsigned char)token[i])) return;
  }
  clean_add_call_util(ctx, voxgig_as_string(voxgig_new_string_n(token, len)));
}

// The one way to send a request to another origin: bare, with the headers
// given and nothing of the client's. A credential among them is the link's
// own, sent as stated and masked for its call. A body that streams is a
// function, as make_fetch_def gives one, beside a `reopen` where it has one.
voxgig_value* bare_request(Context* ctx, const char* url, voxgig_value* given, PNError** err) {
  *err = NULL;
  voxgig_value* headers = v_map();
  voxgig_value* stated = getp(given, "headers");
  for (size_t i = 0; voxgig_is_map(stated) && i < voxgig_as_map(stated)->len; i++) {
    const char* name = voxgig_as_map(stated)->entries[i].key;
    voxgig_value* val = voxgig_as_map(stated)->entries[i].value;
    voxgig_value* text = voxgig_is_string(val) ? val
      : v_str(v_is_noval(val) || v_is_null(val) ? "null" : v_text(header_text(name, val)));
    if (is_credential(ctx, name, text)) add_stated(ctx, voxgig_as_string(text));
    setp(headers, v_text(header_lower(name)), text);
  }
  const char* asked = get_str(given, "method");
  char* method = v_text(strdup(NULL == asked || '\0' == asked[0] ? "GET" : asked));
  for (char* c = method; '\0' != *c; c++) *c = (char)ascii_upper((unsigned char)*c);
  voxgig_value* fetchdef = cmap(3, "method", v_str(method), "headers", headers,
    "credentials", v_str("omit"));
  const char* keys[] = { "body", "reopen", "signal", "transfer" };
  for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
    voxgig_value* val = getp(given, keys[i]);
    if (!v_is_noval(val)) setp(fetchdef, keys[i], val);
  }

  voxgig_value* record = mark_bare(url, fetchdef);
  if (!voxgig_is_list(ctx_out_extra_get(ctx, "bare"))) ctx_out_extra_set(ctx, "bare", v_list());
  voxgig_list* calls = voxgig_as_list(ctx_out_extra_get(ctx, "bare"));
  voxgig_list_push(calls, record);
  voxgig_value* res = utility_fetch(ctx->utility, ctx, url, fetchdef, err);
  for (size_t i = 0; i < calls->len; i++) {
    if (record != calls->items[i]) continue;
    voxgig_list_erase(calls, i);
    break;
  }
  return res;
}

voxgig_value* fetcher_util(Fetcher* self, Context* ctx, const char* fullurl,
                           voxgig_value* given, PNError** err) {
  (void)self;
  voxgig_value* fetchdef = bare_checked(ctx, fullurl, given, err);
  if (NULL != *err) return NULL;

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

  voxgig_value* testactive = feature_option(ctx, "test", "active");
  if (voxgig_is_bool(testactive) && voxgig_as_bool(testactive)) {
    char buf[512];
    snprintf(buf, sizeof(buf),
             "Request blocked as test feature is active (URL was: \"%s\")", fullurl);
    *err = context_make_error(ctx, "fetch_test_block", buf);
    return NULL;
  }

  voxgig_value* sys_fetch = option_value(ctx, option_entry("system.fetch"));

  if (v_is_noval(sys_fetch) || v_is_null(sys_fetch)) {
    const char* method = get_str(fetchdef, "method");
    const char* redirect = get_str(fetchdef, "redirect");
    bool follow = (NULL == method || '\0' == method[0] || same_text(method, "GET") ||
      same_text(method, "HEAD")) && !(NULL != redirect && 0 == strcmp(redirect, "manual"));
    return hop_loop(ctx, fullurl, fetchdef, follow, own_send, (void*)fullurl, err);
  }

  if (voxgig_is_func(sys_fetch)) {
    // Caller-supplied transport: called with [url, fetchdef]; returns a
    // transport-shaped response map (an "__err__" entry signals failure). A
    // governed request is asked not to follow, and the hop rule decides each
    // 3xx it returns; anything else is its own to decide.
    SuppliedCall call = { sys_fetch };
    return hop_loop(ctx, fullurl, fetchdef, false, supplied_hop, &call, err);
  }

  char buf[256];
  snprintf(buf, sizeof(buf), "%s is not a valid function", option_path("system.fetch"));
  *err = context_make_error(ctx, "fetch_invalid", buf);
  return NULL;
}
