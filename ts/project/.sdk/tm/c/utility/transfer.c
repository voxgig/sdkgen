// What a file transfer is, wherever the transport sees one (mirrors
// utility/TransferUtility.ts): the transfer a request carries, the rule for
// another origin, the connect and idle limits, a body sent again, and the
// bytes a record of it counts.

#include "scope.h"
#include "ascii.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TRANSFER_CONNECT 10000
#define TRANSFER_IDLE 30000
#define TRANSFER_SAFE_MAX 9007199254740991LL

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
  return feature_options(ctx, "binary");
}

static int same_text(const char* a, const char* b) {
  for (; '\0' != *a && ascii_lower((unsigned char)*a) == ascii_lower((unsigned char)*b); a++, b++) {}
  return ascii_lower((unsigned char)*a) == ascii_lower((unsigned char)*b);
}

// A map's entries in a new map: the values shared.
static voxgig_value* shallow(voxgig_value* map) {
  voxgig_value* out = voxgig_new_map();
  if (!voxgig_is_map(map)) return out;
  voxgig_map* m = voxgig_as_map(map);
  for (size_t i = 0; i < m->len; i++) setp(out, m->entries[i].key, m->entries[i].value);
  return out;
}

int64_t transfer_numeric_option(voxgig_value* v, int64_t fallback, int64_t min) {
  if (!voxgig_is_number(v)) return fallback;
  double n = voxgig_as_double(v);
  if (!isfinite(n) || n != floor(n) || n < 0 || TRANSFER_SAFE_MAX < n) return fallback;
  return min <= (int64_t)n ? (int64_t)n : fallback;
}

int64_t transfer_limit(Context* ctx, const char* name) {
  int64_t fallback = 0 == strcmp(name, "connect") ? TRANSFER_CONNECT : TRANSFER_IDLE;
  return transfer_numeric_option(getp(binary_options(ctx), name), fallback, 0);
}

// Digits only, within a safe integer: -1 for anything else, -2 for digits
// that do not fit.
static int64_t digits_of(const char* s, size_t n) {
  if (0 == n) return -1;
  int64_t v = 0;
  for (size_t i = 0; i < n; i++) {
    if (!ascii_digit((unsigned char)s[i])) return -1;
  }
  for (size_t i = 0; i < n; i++) {
    if ((TRANSFER_SAFE_MAX - (s[i] - '0')) / 10 < v) return -2;
    v = v * 10 + (s[i] - '0');
  }
  return v;
}

TransferInt transfer_header_integer(voxgig_value* headers, const char* name, int64_t* out) {
  const char* text = response_header(headers, name);
  while (ascii_space((unsigned char)*text)) text++;
  size_t n = strlen(text);
  while (0 < n && ascii_space((unsigned char)text[n - 1])) n--;
  int64_t v = digits_of(text, n);
  if (-2 == v) return TRANSFER_INT_UNFIT;
  if (v < 0) return TRANSFER_INT_ABSENT;
  *out = v;
  return TRANSFER_INT_VALUE;
}

bool transfer_content_range(const char* header, TransferRange* out) {
  if (0 != strncmp(header, "bytes ", 6)) return false;
  const char* p = header + 6;
  const char* dash = strchr(p, '-');
  const char* slash = NULL == dash ? NULL : strchr(dash, '/');
  if (NULL == slash) return false;
  int64_t first = digits_of(p, (size_t)(dash - p));
  int64_t last = digits_of(dash + 1, (size_t)(slash - dash - 1));
  int64_t total = 0 == strcmp(slash + 1, "*") ? -1 : digits_of(slash + 1, strlen(slash + 1));
  if (first < 0 || last < 0 || (-1 > total) || (-1 == total && 0 != strcmp(slash + 1, "*"))) {
    return false;
  }
  if (last < first || (0 <= total && total <= last)) return false;
  out->first = first;
  out->last = last;
  out->total = total;
  return true;
}

bool transfer_range_answered(const BinaryTransfer* t, const TransferRange* answered) {
  if (NULL == answered || !t->ranged) return false;
  if (0 < t->last) {
    return 0 <= answered->total && answered->last == answered->total - 1 &&
      answered->first == (t->last < answered->total ? answered->total - t->last : 0);
  }
  int64_t end = t->start + t->length - 1;
  int64_t want = 0 <= answered->total && answered->total - 1 < end ? answered->total - 1 : end;
  return answered->first == t->start && answered->last == want;
}

PNError* transfer_body_failure(Context* ctx, PNError* err, int64_t count, int64_t total) {
  if (NULL != err && (0 == strncmp(err->code, "binary_", 7) || 0 == strcmp(err->code, "timeout") ||
      0 == strcmp(err->code, "request_aborted"))) {
    return err;
  }
  char msg[160];
  if (0 <= total) {
    snprintf(msg, sizeof(msg), "The transfer stopped after %lld of %lld bytes.", (long long)count,
      (long long)total);
  } else {
    snprintf(msg, sizeof(msg), "The transfer stopped after %lld bytes.", (long long)count);
  }
  PNError* out = context_make_error(ctx, "binary_truncated", msg);
  out->cause = pn_error_keep(err);
  return out;
}

void transfer_essence(const char* type, char* out, size_t cap) {
  const char* t = NULL == type ? "" : type;
  while (ascii_space((unsigned char)*t)) t++;
  size_t n = strcspn(t, ";");
  while (0 < n && ascii_space((unsigned char)t[n - 1])) n--;
  if (n >= cap) n = cap - 1;
  for (size_t i = 0; i < n; i++) out[i] = (char)ascii_lower((unsigned char)t[i]);
  out[n] = '\0';
}

void transfer_content_coding(voxgig_value* headers, char* out, size_t cap) {
  const char* p = response_header(headers, "content-encoding");
  size_t o = 0;
  out[0] = '\0';
  while (*p) {
    size_t len = strcspn(p, ",");
    size_t b = 0;
    while (b < len && ascii_space((unsigned char)p[b])) b++;
    size_t e = len;
    while (b < e && ascii_space((unsigned char)p[e - 1])) e--;
    bool identity = 8 == e - b && 0 == ascii_ncasecmp(p + b, "identity", 8);
    if (b < e && !identity && o + (e - b) + 3 < cap) {
      if (0 < o) {
        out[o++] = ',';
        out[o++] = ' ';
      }
      for (size_t i = b; i < e; i++) out[o++] = (char)ascii_lower((unsigned char)p[i]);
      out[o] = '\0';
    }
    p += len;
    if (',' == *p) p++;
  }
}

static bool type_matches(const char* declared, const char* answered) {
  char media[128];
  transfer_essence(declared, media, sizeof(media));
  if ('\0' == media[0]) return false;
  size_t n = strlen(media);
  return 0 == strcmp(media, answered) || 0 == strcmp(media, "*/*") ||
    (2 <= n && 0 == strcmp(media + n - 2, "/*") && 0 == strncmp(answered, media, n - 1));
}

bool transfer_declared_type(voxgig_value* point, const char* answered) {
  if ('\0' == answered[0]) return false;
  voxgig_value* res = getp(point, "response");
  if (type_matches(get_str(res, "media"), answered)) return true;
  voxgig_value* alts = getp(res, "alternatives");
  voxgig_list* al = voxgig_is_list(alts) ? voxgig_as_list(alts) : NULL;
  for (size_t i = 0; NULL != al && i < al->len; i++) {
    if (type_matches(get_str(al->items[i], "media"), answered)) return true;
  }
  return false;
}

PNError* transfer_answered_file(Context* ctx, voxgig_value* headers, bool identity, char* type,
                                size_t cap) {
  char coding[128];
  transfer_content_coding(headers, coding, sizeof(coding));
  char msg[384];
  if ('\0' != coding[0] && identity) {
    snprintf(msg, sizeof(msg), "The server answered a file compressed (content-encoding %s), "
      "which a file transfer never decodes.", coding);
    return context_make_error(ctx, "binary_type_unexpected", msg);
  }
  transfer_essence(response_header(headers, "content-type"), type, cap);
  if (!transfer_declared_type(ctx->point, type)) {
    char declared[128];
    transfer_essence(get_str(getp(ctx->point, "response"), "media"), declared, sizeof(declared));
    snprintf(msg, sizeof(msg), "The server answered %s where the operation declares %s.",
      '\0' == type[0] ? "no media type" : type, declared);
    return context_make_error(ctx, "binary_type_unexpected", msg);
  }
  return NULL;
}

PNError* transfer_length_failure(Context* ctx, int64_t count, int64_t length, bool ended) {
  if (length < 0) return NULL;
  char msg[160];
  if (length < count) {
    snprintf(msg, sizeof(msg), "The server sent more than the %lld bytes it declared.",
      (long long)length);
    return context_make_error(ctx, "binary_truncated", msg);
  }
  if (ended && count != length) {
    snprintf(msg, sizeof(msg), "The server sent %lld of the %lld bytes it declared.",
      (long long)count, (long long)length);
    return context_make_error(ctx, "binary_truncated", msg);
  }
  return NULL;
}

size_t transfer_cut_utf8(const char* text, size_t max) {
  size_t n = strlen(text);
  if (n <= max) return n;
  n = max;
  while (0 < n && 0x80 == ((unsigned char)text[n] & 0xC0)) n--;
  return n;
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
  err->timeout = v_keep(cmap(2, "kind", v_str(kind), "ms", v_num((double)ms)));
  if (NULL != ctx) ctx_out_extra_set(ctx, "lapsed", v_bool(true));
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
    u->scheme[i] = (char)ascii_lower((unsigned char)url[i]);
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
  for (size_t i = 0; i < alen; i++) u->host[i] = (char)ascii_lower((unsigned char)auth[i]);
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
  if (!voxgig_is_list(hosts)) {
    return false;
  }
  voxgig_list* l = voxgig_as_list(hosts);
  for (size_t i = 0; i < l->len; i++) {
    if (!voxgig_is_string(l->items[i])) continue;
    const char* raw = voxgig_as_string(l->items[i]);
    while (ascii_space((unsigned char)*raw)) raw++;
    size_t n = strlen(raw);
    while (0 < n && ascii_space((unsigned char)raw[n - 1])) n--;
    if (0 == n) continue;
    (*count)++;
    char name[256];
    if (n >= sizeof(name)) continue;
    for (size_t j = 0; j < n; j++) name[j] = (char)ascii_lower((unsigned char)raw[j]);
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
  if (transfer_same_origin(from, to)) return NULL;
  size_t count = 0;
  bool listed = host_listed(ctx, &t, &count);
  if (upload && !listed) return "an upload never follows a redirect to another origin";
  if (0 < count && !listed) return "its host is not one the binary feature's hosts option names";
  if (0 == strcmp(t.scheme, "http") && !listed && !(loopback(&f) && loopback(&t))) {
    return "another origin is reached only over https";
  }
  return NULL;
}

// A request that lifted a value under a binary name: a source, or data, null included.
bool transfer_carries_file(Context* ctx) {
  return NULL != ctx && (0 < ctx->ngiven ||
    (voxgig_is_map(ctx->lifted) && 0 < voxgig_as_map(ctx->lifted)->len));
}

bool transfer_governed(Context* ctx) {
  TransferView view;
  return transfer_view(ctx, NULL, &view) || transfer_carries_file(ctx);
}

bool transfer_same_origin(const char* a, const char* b) {
  char* x = origin_of(a);
  char* y = origin_of(b);
  bool same = '\0' != x[0] && 0 == strcmp(x, y);
  free(x);
  free(y);
  return same;
}

PNError* transfer_redirect_refused(Context* ctx, int64_t status, const char* why) {
  char msg[256];
  snprintf(msg, sizeof(msg), "The file transfer was answered by a redirect (%lld) that it does "
    "not follow: %s.", (long long)status, why);
  return context_make_error(ctx, "binary_redirect_refused", msg);
}

static int hexval(char c) {
  return ascii_digit((unsigned char)c) ? c - '0' : ascii_lower((unsigned char)c) - 'a' + 10;
}

static char* percent_decoded(const char* s, size_t n) {
  char* out = (char*)malloc(n + 1);
  size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    if ('%' == s[i] && i + 2 < n && ascii_xdigit((unsigned char)s[i + 1]) &&
        ascii_xdigit((unsigned char)s[i + 2])) {
      out[o++] = (char)(hexval(s[i + 1]) * 16 + hexval(s[i + 2]));
      i += 2;
    } else {
      out[o++] = '+' == s[i] ? ' ' : s[i];
    }
  }
  out[o] = '\0';
  return out;
}

// The shortest text in a URL's query that is taken for a secret by its length.
#define SECRET_LENGTH 16

static const char* const MEDIA_TYPE[] = {
  "application/", "audio/", "font/", "image/", "message/", "model/", "multipart/", "text/",
  "video/", NULL,
};

// By its name, or as text too long for a word. A signed URL states plain values
// too, such as `host` and `3600`, which a mask would hide wherever they occur.
static bool secret_value(Context* ctx, const char* name, const char* value) {
  if (clean_key_util(ctx, name)) return true;
  size_t characters = 0;
  for (const char* c = value; '\0' != *c; c++) {
    if (ascii_space((unsigned char)*c)) return false;
    characters += 0x80 != (*c & 0xC0);
  }
  for (size_t i = 0; NULL != MEDIA_TYPE[i]; i++) {
    if (0 == strncmp(value, MEDIA_TYPE[i], strlen(MEDIA_TYPE[i]))) return false;
  }
  return SECRET_LENGTH <= characters;
}

void transfer_capability_forms(Context* ctx, const char* url,
                               void (*add)(Context* ctx, const char* form)) {
  add(ctx, url);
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
  add(ctx, tail);
  char* q = strchr(tail, '?');
  if (NULL != q && '\0' != q[1]) {
    add(ctx, q + 1);
    for (const char* p = q + 1; '\0' != *p;) {
      size_t len = strcspn(p, "&");
      const char* eq = memchr(p, '=', len);
      if (NULL != eq) {
        char* name = percent_decoded(p, (size_t)(eq - p));
        char* value = percent_decoded(eq + 1, len - (size_t)(eq + 1 - p));
        if (secret_value(ctx, name, value)) add(ctx, value);
        free(name);
        free(value);
      }
      p += len;
      if ('&' == *p) p++;
    }
  }
  free(tail);
}

// A capability URL on another origin is a secret of this call from the moment
// it is seen.
void transfer_register_capability(Context* ctx, const char* url) {
  transfer_capability_forms(ctx, url, clean_add_call_util);
}

void transfer_register_location(Context* ctx, const char* requested, voxgig_value* headers) {
  const char* location = response_header(headers, "location");
  if (NULL == requested || NULL == location || '\0' == location[0]) return;
  char* to = transfer_resolve_location(requested, location);
  if (NULL != to && !transfer_same_origin(requested, to)) transfer_register_capability(ctx, to);
  free(to);
}

bool transfer_origin(const char* url, char* out, size_t cap) {
  HopUrl u;
  if (!hop_url(url, &u)) return false;
  snprintf(out, cap, "%s", u.origin);
  return true;
}

bool transfer_host_listed(Context* ctx, const char* url) {
  HopUrl u;
  size_t count = 0;
  return hop_url(url, &u) && host_listed(ctx, &u, &count);
}

bool transfer_idempotent(Context* ctx, voxgig_value* fetchdef) {
  static const char* SAFE[] = { "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE", NULL };
  const char* method = get_str(fetchdef, "method");
  if (NULL == method || '\0' == method[0]) method = "GET";
  for (size_t i = 0; NULL != SAFE[i]; i++) {
    if (same_text(method, SAFE[i])) return true;
  }
  voxgig_value* header = feature_option(ctx, "idempotency", "header");
  const char* name = voxgig_is_string(header) ? voxgig_as_string(header) : NULL;
  if (NULL == name || '\0' == name[0]) name = "idempotency-key";
  voxgig_value* headers = getp(fetchdef, "headers");
  if (!voxgig_is_map(headers)) return false;
  voxgig_map* hm = voxgig_as_map(headers);
  for (size_t i = 0; i < hm->len; i++) {
    if (same_text(hm->entries[i].key, name)) return true;
  }
  return false;
}

PNError* transfer_body_spent(Context* ctx, voxgig_value* out, PNError* e, const char* again) {
  char failed[256];
  int64_t status = voxgig_is_map(out) ? to_int(getp(out, "status")) : -1;
  if (NULL != e) snprintf(failed, sizeof(failed), "%s", e->msg);
  else if (0 <= status) snprintf(failed, sizeof(failed), "status %lld", (long long)status);
  else snprintf(failed, sizeof(failed), "no response");
  char msg[440];
  snprintf(msg, sizeof(msg), "The request failed (%s) and is not %s: its body is a stream, "
    "which cannot be sent again.", failed, again);
  PNError* err = context_make_error(ctx, "binary_source_spent", msg);
  if (NULL != e) {
    err->cause = pn_error_keep(e);
  } else {
    err->cause = pn_error_keep(pn_error_new("http_status", failed));
    err->cause->status = (int)status;
  }
  return err;
}

voxgig_value* transfer_resend(voxgig_value* fetchdef) {
  if (!voxgig_is_func(getp(fetchdef, "body"))) return fetchdef;
  voxgig_value* reopen = getp(fetchdef, "reopen");
  if (!voxgig_is_func(reopen)) return NULL;
  voxgig_value* def = shallow(fetchdef);
  setp(def, "body", call_vfn(reopen, voxgig_new_undef()));
  return def;
}

bool transfer_moved(Context* ctx, const char** slot, const char** direction, int64_t* bytes) {
  TransferView view;
  if (!transfer_view(ctx, NULL, &view)) return false;
  *slot = view.slot;
  *direction = view.direction;
  *bytes = 0;
  bool read = 0 == strcmp(view.direction, "read");
  voxgig_value* count = getp(view.map, "count");
  if (NULL != view.record && view.record->streamed) {
    *bytes = -1;
  } else if (NULL != view.record) {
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
  bool released;
} Timed;

static void timed_free(void* ptr) {
  pn_error_free(((Timed*)ptr)->expired);
  free(ptr);
}

static PNError* lapse(Timed* t) {
  if (NULL != t->expired) return t->expired;
  int64_t now = transfer_now(t->ctx);
  if (!t->moved && 0 < t->connect && t->connect < now - t->start) {
    t->expired = pn_error_keep(transfer_timeout_error(t->ctx, "connect", t->connect));
  } else if (t->moved && 0 < t->idle && t->idle < now - t->last) {
    t->expired = pn_error_keep(transfer_timeout_error(t->ctx, "idle", t->idle));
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
  v_hold(&t->body, call_vfn(t->reopen, voxgig_new_undef()));
  return vfn(timed_body, t);
}

// The answer's stream is let go once, whoever asks for it first.
static voxgig_value* timed_release(Timed* t) {
  if (t->released) return voxgig_new_undef();
  t->released = true;
  return call_vfn(t->stream, v_str("cancel"));
}

static voxgig_value* timed_stream(void* ud, voxgig_value* arg) {
  Timed* t = (Timed*)ud;
  if (v_str_eq(arg, "cancel")) return timed_release(t);
  if (NULL != t->expired) return failed_chunk(t->expired);
  voxgig_value* chunk = timed_pull(t, t->stream);
  if (NULL != t->expired) timed_release(t);
  return chunk;
}

voxgig_value* transfer_timed_fetch(Context* ctx, voxgig_value* fetchdef,
                                   TransferSend send, void* user, PNError** err) {
  *err = NULL;
  int64_t connect = transfer_limit(ctx, "connect");
  int64_t idle = transfer_limit(ctx, "idle");
  if (0 >= connect && 0 >= idle) return send(user, fetchdef, err);
  Timed* t = (Timed*)v_defer(calloc(1, sizeof(Timed)), timed_free);
  v_slot(&t->body);
  t->ctx = ctx;
  t->connect = connect;
  t->idle = idle;
  t->start = transfer_now(ctx);

  voxgig_value* def = shallow(fetchdef);
  voxgig_value* body = getp(fetchdef, "body");
  if (voxgig_is_func(body)) {
    v_hold(&t->body, body);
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
    answer_body_cancel(res);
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

// ---- faults inside a body (netsim's and the test feature's `body`) -------------

struct TransferFaults {
  voxgig_value* spec;
  voxgig_value* options;
  int64_t left[3]; // cut, stall, corrupt
};

static const char* const FAULT_KINDS[3] = { "cut", "stall", "corrupt" };

TransferFaults* transfer_faults_new(voxgig_value* spec, voxgig_value* options) {
  TransferFaults* f = (TransferFaults*)v_defer(calloc(1, sizeof(TransferFaults)), free);
  f->spec = voxgig_is_map(spec) ? spec : NULL;
  f->options = options;
  for (int i = 0; i < 3; i++) {
    voxgig_value* fault = NULL == f->spec ? NULL : getp(f->spec, FAULT_KINDS[i]);
    f->left[i] = voxgig_is_map(fault) ? transfer_numeric_option(getp(fault, "times"), 1, 0) : 0;
  }
  return f;
}

typedef struct {
  Context* ctx;
  voxgig_value* options;
  voxgig_value* inner;  // the answer's stream, else NULL
  voxgig_value* whole;  // its body, read once, when it has no stream
  int64_t cut, stall, corrupt; // -1: none
  int64_t stall_ms;
  int64_t at;
  bool stalled;
  voxgig_value* chunk;
  size_t chunk_at;
} FaultyBody;

static void faulty_free(void* ud) {
  v_own(((FaultyBody*)ud)->chunk);
  free(ud);
}

static voxgig_value* cut_error(FaultyBody* b) {
  char msg[96];
  snprintf(msg, sizeof(msg), "Simulated connection cut after %lld bytes", (long long)b->cut);
  return cmap(2, "error", v_str(msg), "code", v_str("netsim_cut"));
}

// The next piece of the body: each chunk split at the marks, so a cut or a
// stall falls on its byte whatever the chunking.
static voxgig_value* faulty_next(void* ud, voxgig_value* arg) {
  FaultyBody* b = (FaultyBody*)ud;
  if (v_str_eq(arg, "cancel")) {
    if (NULL != b->inner) call_vfn(b->inner, v_str("cancel"));
    b->inner = NULL;
    b->whole = NULL;
    v_hold(&b->chunk, NULL);
    return voxgig_new_undef();
  }
  while (NULL == b->chunk || voxgig_string_len(b->chunk) <= b->chunk_at) {
    voxgig_value* next = NULL;
    if (NULL != b->inner) {
      next = call_vfn(b->inner, voxgig_new_undef());
      if (voxgig_is_map(next)) return next;
    } else if (NULL != b->whole) {
      next = b->whole;
      b->whole = NULL;
    }
    if (NULL == next || !voxgig_is_string(next) || 0 == voxgig_string_len(next)) {
      v_hold(&b->chunk, NULL);
      if (0 <= b->cut && b->cut <= b->at) return cut_error(b);
      return voxgig_new_undef();
    }
    v_hold(&b->chunk, next);
    b->chunk_at = 0;
  }
  size_t len = voxgig_string_len(b->chunk) - b->chunk_at;
  int64_t mark = -1;
  int64_t marks[2] = { b->cut, b->stall };
  for (int i = 0; i < 2; i++) {
    if (b->at < marks[i] && marks[i] < b->at + (int64_t)len && (mark < 0 || marks[i] < mark)) {
      mark = marks[i];
    }
  }
  size_t take = mark < 0 ? len : (size_t)(mark - b->at);
  if (0 <= b->cut && b->cut <= b->at) return cut_error(b);
  if (0 <= b->stall && !b->stalled && b->stall <= b->at) {
    b->stalled = true;
    fopt_sleep_call(b->options, b->stall_ms);
  }
  char* piece = (char*)malloc(take + 1);
  memcpy(piece, voxgig_as_string(b->chunk) + b->chunk_at, take);
  if (0 <= b->corrupt && b->at <= b->corrupt && b->corrupt < b->at + (int64_t)take) {
    piece[b->corrupt - b->at] = (char)(piece[b->corrupt - b->at] ^ 0xff);
  }
  b->chunk_at += take;
  b->at += (int64_t)take;
  voxgig_value* out = voxgig_new_string_n(piece, take);
  free(piece);
  return out;
}

// A transfer's 2xx answer with a body of bytes or a stream, its body
// faulted by each kind with times left; any other answer passes untouched
// and spends nothing.
voxgig_value* transfer_faults_apply(TransferFaults* f, Context* ctx, voxgig_value* res,
                                    voxgig_value* fetchdef) {
  TransferView view;
  int64_t status = 0;
  if (NULL == f || NULL == f->spec || !voxgig_is_map(res) || !transfer_view(ctx, fetchdef, &view) ||
      !fres_status(res, &status) || status < 200 || 300 <= status) {
    return res;
  }
  voxgig_value* stream = getp(res, "stream");
  voxgig_value* body = getp(res, "body");
  // Bytes ride in a string here, and a JSON answer carries one too: a whole
  // body is the file's only on a read.
  bool bytes = voxgig_is_string(body) && 0 == strcmp(view.direction, "read");
  if (!voxgig_is_func(stream) && !bytes) return res;
  int64_t mark[3] = { -1, -1, -1 };
  bool any = false;
  for (int i = 0; i < 3; i++) {
    if (0 < f->left[i]) {
      f->left[i]--;
      voxgig_value* fault = getp(f->spec, FAULT_KINDS[i]);
      mark[i] = transfer_numeric_option(getp(fault, 0 == i || 1 == i ? "after" : "at"), 0, 0);
      any = true;
    }
  }
  if (!any) return res;
  FaultyBody* b = (FaultyBody*)calloc(1, sizeof(FaultyBody));
  b->ctx = ctx;
  b->options = f->options;
  b->inner = voxgig_is_func(stream) ? stream : NULL;
  b->whole = NULL == b->inner ? body : NULL;
  b->cut = mark[0];
  b->stall = mark[1];
  b->corrupt = mark[2];
  b->stall_ms = 0 <= mark[1]
    ? transfer_numeric_option(getp(getp(f->spec, "stall"), "ms"), 0, 0) : 0;
  voxgig_value* out = shallow(res);
  setp(out, "stream", v_closure(faulty_next, b, faulty_free));
  return out;
}
