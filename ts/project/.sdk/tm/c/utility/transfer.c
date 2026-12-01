// What a file transfer is, wherever the transport sees one (mirrors
// utility/TransferUtility.ts): the transfer a request carries, the rule for
// another origin, the connect and idle limits, a body sent again, and the
// bytes a record of it counts.

#include "sdk.h"

#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TRANSFER_CONNECT 10000
#define TRANSFER_IDLE 30000

bool transfer_view(Context* ctx, voxgig_value* fetchdef, TransferView* out) {
  memset(out, 0, sizeof(*out));
  voxgig_value* given = NULL == fetchdef ? NULL : getp(fetchdef, "transfer");
  BinaryTransfer* record = binary_transfer_of(given);
  voxgig_value* map = voxgig_is_map(given) ? given : NULL;
  if (NULL == record && NULL == map && NULL != ctx) {
    record = ctx->transfer;
    if (NULL == record && NULL != ctx->ctrl) {
      record = binary_transfer_of(ctx->ctrl->transfer);
      if (voxgig_is_map(ctx->ctrl->transfer)) map = ctx->ctrl->transfer;
    }
  }
  if (NULL != record) {
    out->record = record;
    out->direction = record->direction;
    out->slot = record->slot;
  } else if (NULL != map) {
    out->map = map;
    out->direction = get_str(map, "direction");
    out->slot = get_str(map, "slot");
  } else {
    return false;
  }
  if (NULL == out->direction) out->direction = "";
  if (NULL == out->slot) out->slot = "";
  out->present = true;
  return true;
}

static voxgig_value* binary_options(Context* ctx) {
  return getpath2(NULL == ctx ? NULL : ctx->options, "feature", "binary");
}

static int same_text(const char* a, const char* b) {
  for (; '\0' != *a && tolower((unsigned char)*a) == tolower((unsigned char)*b); a++, b++) {}
  return tolower((unsigned char)*a) == tolower((unsigned char)*b);
}

// A map's entries in a new map: the values shared.
static voxgig_value* shallow(voxgig_value* map) {
  voxgig_value* out = voxgig_new_map();
  if (!voxgig_is_map(map)) return out;
  voxgig_map* m = voxgig_as_map(map);
  for (size_t i = 0; i < m->len; i++) setp(out, m->entries[i].key, voxgig_retain(m->entries[i].value));
  return out;
}

int64_t transfer_limit(Context* ctx, const char* name) {
  int64_t fallback = 0 == strcmp(name, "connect") ? TRANSFER_CONNECT : TRANSFER_IDLE;
  // A whole number within a safe integer, at least zero; anything else takes
  // the default, never "no limit".
  voxgig_value* given = getp(binary_options(ctx), name);
  if (!voxgig_is_number(given)) return fallback;
  double n = voxgig_as_double(given);
  return isfinite(n) && 0 <= n && n <= 9007199254740991.0 && n == floor(n) ? (int64_t)n : fallback;
}

int64_t transfer_now(Context* ctx) {
  return fopt_now_call(binary_options(ctx));
}

PNError* transfer_timeout_error(Context* ctx, const char* kind, int64_t ms) {
  char msg[160];
  snprintf(msg, sizeof(msg), "File transfer %s of %lldms", 0 == strcmp(kind, "connect")
    ? "did not start within its connect timeout" : "moved no byte within its idle timeout",
    (long long)ms);
  PNError* err = context_make_error(ctx, "timeout", msg);
  err->timeout = cmap(2, "kind", v_str(kind), "ms", v_num((double)ms));
  return err;
}

// ---- a URL, as far as the hop rule reads one --------------------------------

typedef struct {
  char scheme[16];
  char host[256];     // with the port, lower case, no userinfo
  char hostname[256]; // without the port
  char origin[300];
} HopUrl;

static bool hop_url(const char* url, HopUrl* u) {
  memset(u, 0, sizeof(*u));
  const char* sep = NULL == url ? NULL : strstr(url, "://");
  if (NULL == sep || sep == url || (size_t)(sep - url) >= sizeof(u->scheme)) return false;
  for (size_t i = 0; i < (size_t)(sep - url); i++) {
    u->scheme[i] = (char)tolower((unsigned char)url[i]);
  }
  const char* auth = sep + 3;
  size_t alen = strcspn(auth, "/?#");
  const char* at = NULL;
  for (size_t i = 0; i < alen; i++) {
    if ('@' == auth[i]) at = auth + i;
  }
  if (NULL != at) {
    alen -= (size_t)(at + 1 - auth);
    auth = at + 1;
  }
  if (0 == alen || alen >= sizeof(u->host)) return false;
  for (size_t i = 0; i < alen; i++) u->host[i] = (char)tolower((unsigned char)auth[i]);
  size_t hlen = alen;
  const char* colon = '[' == u->host[0] ? strchr(u->host, ']') : u->host;
  if (NULL != colon) colon = strchr(colon, ':');
  if (NULL != colon) {
    hlen = (size_t)(colon - u->host);
    const char* port = colon + 1;
    bool fallback = ('\0' == port[0]) || (0 == strcmp(u->scheme, "http") && 0 == strcmp(port, "80"))
      || (0 == strcmp(u->scheme, "https") && 0 == strcmp(port, "443"));
    if (fallback) u->host[hlen] = '\0';
  }
  memcpy(u->hostname, u->host, hlen);
  snprintf(u->origin, sizeof(u->origin), "%s://%s", u->scheme, u->host);
  return true;
}

static bool loopback(const HopUrl* u) {
  return 0 == strcmp(u->hostname, "127.0.0.1") || 0 == strcmp(u->hostname, "[::1]") ||
    0 == strcmp(u->hostname, "localhost");
}

// The binary feature's hosts option, read whether or not the feature is on.
static bool host_listed(Context* ctx, const HopUrl* to, size_t* count) {
  voxgig_value* hosts = getp(binary_options(ctx), "hosts");
  bool listed = false;
  *count = 0;
  if (!voxgig_is_list(hosts)) return false;
  voxgig_list* l = voxgig_as_list(hosts);
  for (size_t i = 0; i < l->len; i++) {
    if (!voxgig_is_string(l->items[i])) continue;
    const char* raw = voxgig_as_string(l->items[i]);
    while (isspace((unsigned char)*raw)) raw++;
    size_t n = strlen(raw);
    while (0 < n && isspace((unsigned char)raw[n - 1])) n--;
    if (0 == n) continue;
    (*count)++;
    char name[256];
    if (n >= sizeof(name)) continue;
    for (size_t j = 0; j < n; j++) name[j] = (char)tolower((unsigned char)raw[j]);
    name[n] = '\0';
    if (0 == strcmp(name, to->hostname) || 0 == strcmp(name, to->host)) listed = true;
  }
  return listed;
}

const char* transfer_hop_refusal(Context* ctx, bool upload, const char* from, const char* to) {
  HopUrl f, t;
  if (!hop_url(to, &t) || (0 != strcmp(t.scheme, "http") && 0 != strcmp(t.scheme, "https"))) {
    return "it leaves http and https";
  }
  if (!hop_url(from, &f)) return "it leaves http and https";
  if (0 == strcmp(f.scheme, "https") && 0 == strcmp(t.scheme, "http")) {
    return "it leaves https for http";
  }
  if (0 == strcmp(f.origin, t.origin)) return NULL;
  size_t count = 0;
  bool listed = host_listed(ctx, &t, &count);
  if (upload && !listed) return "an upload never follows a redirect to another origin";
  if (0 < count && !listed) return "its host is not one the binary feature's hosts option names";
  if (0 == strcmp(t.scheme, "http") && !listed && !(loopback(&f) && loopback(&t))) {
    return "another origin is reached only over https";
  }
  return NULL;
}

bool transfer_same_origin(const char* a, const char* b) {
  HopUrl x, y;
  return hop_url(a, &x) && hop_url(b, &y) && 0 == strcmp(x.origin, y.origin);
}

PNError* transfer_redirect_refused(Context* ctx, int64_t status, const char* why) {
  char msg[256];
  snprintf(msg, sizeof(msg), "The file transfer was answered by a redirect (%lld) that it does "
    "not follow: %s.", (long long)status, why);
  return context_make_error(ctx, "binary_redirect_refused", msg);
}

static int hexval(char c) {
  return isdigit((unsigned char)c) ? c - '0' : tolower((unsigned char)c) - 'a' + 10;
}

static void add_decoded(Context* ctx, const char* s, size_t n) {
  char* out = (char*)malloc(n + 1);
  size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    if ('%' == s[i] && i + 2 < n && isxdigit((unsigned char)s[i + 1]) &&
        isxdigit((unsigned char)s[i + 2])) {
      out[o++] = (char)(hexval(s[i + 1]) * 16 + hexval(s[i + 2]));
      i += 2;
    } else {
      out[o++] = '+' == s[i] ? ' ' : s[i];
    }
  }
  out[o] = '\0';
  if (0 < o) clean_add_util(ctx, out);
  free(out);
}

// A capability URL on another origin is a secret from the moment it is
// seen: the whole of it, and what its query carries.
void transfer_register_capability(Context* ctx, const char* url) {
  clean_add_util(ctx, url);
  const char* sep = strstr(url, "://");
  if (NULL == sep) return;
  const char* auth = sep + 3;
  size_t alen = strcspn(auth, "/?#");
  const char* at = NULL;
  for (size_t i = 0; i < alen; i++) {
    if ('@' == auth[i]) at = auth + i;
  }
  const char* host = NULL == at ? auth : at + 1;
  size_t rest = strcspn(host, "#");
  char* tail = (char*)malloc(rest + 1);
  memcpy(tail, host, rest);
  tail[rest] = '\0';
  clean_add_util(ctx, tail);
  char* q = strchr(tail, '?');
  if (NULL != q && '\0' != q[1]) {
    clean_add_util(ctx, q + 1);
    for (const char* p = q + 1; '\0' != *p;) {
      size_t len = strcspn(p, "&");
      const char* eq = memchr(p, '=', len);
      if (NULL != eq) add_decoded(ctx, eq + 1, len - (size_t)(eq + 1 - p));
      p += len;
      if ('&' == *p) p++;
    }
  }
  free(tail);
}

bool transfer_idempotent(Context* ctx, voxgig_value* fetchdef) {
  static const char* SAFE[] = { "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE", NULL };
  const char* method = get_str(fetchdef, "method");
  if (NULL == method || '\0' == method[0]) method = "GET";
  for (size_t i = 0; NULL != SAFE[i]; i++) {
    if (same_text(method, SAFE[i])) return true;
  }
  const char* name = get_str(getpath2(NULL == ctx ? NULL : ctx->options, "feature",
    "idempotency"), "header");
  if (NULL == name || '\0' == name[0]) name = "idempotency-key";
  voxgig_value* headers = getp(fetchdef, "headers");
  if (!voxgig_is_map(headers)) return false;
  voxgig_map* hm = voxgig_as_map(headers);
  for (size_t i = 0; i < hm->len; i++) {
    if (same_text(hm->entries[i].key, name)) return true;
  }
  return false;
}

bool transfer_moved(Context* ctx, const char** slot, const char** direction, int64_t* bytes) {
  TransferView view;
  if (!transfer_view(ctx, NULL, &view)) return false;
  *slot = view.slot;
  *direction = view.direction;
  *bytes = 0;
  bool read = 0 == strcmp(view.direction, "read");
  voxgig_value* count = getp(view.map, "count");
  if (NULL != view.record) {
    *bytes = view.record->count;
  } else if (voxgig_is_number(count)) {
    *bytes = to_int(count);
  } else if (read) {
    voxgig_value* got = getp(view.map, "bytes");
    *bytes = voxgig_is_string(got) ? (int64_t)voxgig_string_len(got) : 0;
  } else if (NULL != ctx->spec) {
    if (NULL != ctx->spec->plan) {
      int64_t size = body_plan_size(ctx->spec->plan);
      *bytes = 0 <= size ? size : 0;
    } else if (voxgig_is_string(ctx->spec->body)) {
      *bytes = (int64_t)voxgig_string_len(ctx->spec->body);
    }
  }
  return true;
}

// ---- the limits around a supplied fetch -------------------------------------
//
// A supplied system.fetch cannot be interrupted, so its limits are checked
// cooperatively: at each pull of the request body, at its return, and at each
// chunk of its response stream. The clock is the binary feature's `now`.

typedef struct {
  Context* ctx;
  int64_t connect;
  int64_t idle;
  int64_t start;
  int64_t last;
  bool moved;
  PNError* expired;
  voxgig_value* body;
  voxgig_value* reopen;
  voxgig_value* stream;
} Timed;

static PNError* lapse(Timed* t) {
  if (NULL != t->expired) return t->expired;
  int64_t now = transfer_now(t->ctx);
  if (!t->moved && 0 < t->connect && t->connect < now - t->start) {
    t->expired = transfer_timeout_error(t->ctx, "connect", t->connect);
  } else if (t->moved && 0 < t->idle && t->idle < now - t->last) {
    t->expired = transfer_timeout_error(t->ctx, "idle", t->idle);
  }
  return t->expired;
}

static void moved(Timed* t) {
  t->moved = true;
  t->last = transfer_now(t->ctx);
}

static voxgig_value* failed_chunk(PNError* err) {
  return cmap(3, "error", v_str(err->msg), "code", v_str(err->code),
    "timeout", NULL == err->timeout ? voxgig_new_undef() : v_share(err->timeout));
}

static voxgig_value* timed_pull(Timed* t, voxgig_value* source) {
  PNError* stop = lapse(t);
  if (NULL != stop) return failed_chunk(stop);
  voxgig_value* chunk = call_vfn(source, voxgig_new_undef());
  stop = lapse(t);
  if (NULL != stop) return failed_chunk(stop);
  if (voxgig_is_string(chunk) && 0 < voxgig_string_len(chunk)) moved(t);
  return chunk;
}

static voxgig_value* timed_body(void* ud, voxgig_value* arg) {
  (void)arg;
  Timed* t = (Timed*)ud;
  return timed_pull(t, t->body);
}

static voxgig_value* timed_reopen(void* ud, voxgig_value* arg) {
  (void)arg;
  Timed* t = (Timed*)ud;
  t->body = call_vfn(t->reopen, voxgig_new_undef());
  return vfn(timed_body, t);
}

static voxgig_value* timed_stream(void* ud, voxgig_value* arg) {
  Timed* t = (Timed*)ud;
  if (v_str_eq(arg, "cancel")) return call_vfn(t->stream, arg);
  if (NULL != t->expired) return failed_chunk(t->expired);
  voxgig_value* chunk = timed_pull(t, t->stream);
  if (NULL != t->expired) call_vfn(t->stream, v_str("cancel"));
  return chunk;
}

voxgig_value* transfer_timed_fetch(Context* ctx, voxgig_value* fetchdef,
                                   TransferSend send, void* user, PNError** err) {
  *err = NULL;
  Timed* t = (Timed*)calloc(1, sizeof(Timed));
  t->ctx = ctx;
  t->connect = transfer_limit(ctx, "connect");
  t->idle = transfer_limit(ctx, "idle");
  if (0 >= t->connect && 0 >= t->idle) {
    free(t);
    return send(user, fetchdef, err);
  }
  t->start = transfer_now(ctx);

  voxgig_value* def = shallow(fetchdef);
  voxgig_value* body = getp(fetchdef, "body");
  if (voxgig_is_func(body)) {
    t->body = body;
    setp(def, "body", vfn(timed_body, t));
  }
  voxgig_value* reopen = getp(fetchdef, "reopen");
  if (voxgig_is_func(reopen)) {
    t->reopen = reopen;
    setp(def, "reopen", vfn(timed_reopen, t));
  }

  voxgig_value* res = send(user, def, err);
  PNError* stop = lapse(t);
  if (NULL != stop) {
    voxgig_value* stream = getp(res, "stream");
    if (voxgig_is_func(stream)) call_vfn(stream, v_str("cancel"));
    *err = stop;
    return NULL;
  }
  if (NULL != *err || !voxgig_is_map(res)) return res;
  moved(t);
  voxgig_value* stream = getp(res, "stream");
  if (voxgig_is_func(stream)) {
    t->stream = stream;
    voxgig_value* out = shallow(res);
    setp(out, "stream", vfn(timed_stream, t));
    return out;
  }
  return res;
}
