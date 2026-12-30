// Outbound HTTP(S) proxy support (mirrors feature/proxy.rs). Wraps the active
// transport and annotates each request's fetch definition with the proxy
// target (`fetchdef.proxy`). The default transport honours the annotation by
// routing the request through an agent configured with that proxy; custom
// transports can do the same. The proxy target comes from options (`url`) or,
// when `fromEnv` is set, the standard HTTPS_PROXY / HTTP_PROXY / NO_PROXY
// environment variables. Hosts matching `noProxy` bypass the proxy.

#include "scope.h"
#include "ascii.h"

#include <stdlib.h>
#include <string.h>

typedef struct {
  // Activity tracking (mirrors the ts client._proxy record).
  int64_t routed;
  char* url;     // as it may be shown: userinfo masked; "" when none
  char* raw_url; // as it is used, kept off the tracking record
  char** no_proxy;
  size_t no_proxy_len;
} ProxyTrack;

static void track_clear(ProxyTrack* t) {
  for (size_t i = 0; i < t->no_proxy_len; i++) free(t->no_proxy[i]);
  free(t->no_proxy);
  free(t->url);
  free(t->raw_url);
}

static void track_free(void* ptr) {
  track_clear((ProxyTrack*)ptr);
  free(ptr);
}

static char* percent_decode(const char* s) {
  size_t n = strlen(s);
  char* out = (char*)malloc(n + 1);
  size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    if ('%' == s[i] && i + 2 < n && ascii_xdigit((unsigned char)s[i + 1]) &&
        ascii_xdigit((unsigned char)s[i + 2])) {
      char hex[3] = { s[i + 1], s[i + 2], '\0' };
      out[o++] = (char)strtol(hex, NULL, 16);
      i += 2;
    } else {
      out[o++] = s[i];
    }
  }
  out[o] = '\0';
  return out;
}

// A proxy URL may carry credentials as userinfo, from the option or the
// environment, and neither is under a sensitive key name.
static void register_userinfo(Context* ctx, const char* url) {
  const char* rest = url;
  const char* p = strstr(url, "://");
  if (p) rest = p + 3;
  const char* slash = strchr(rest, '/');
  size_t alen = slash ? (size_t)(slash - rest) : strlen(rest);
  const char* at = NULL;
  for (size_t i = 0; i < alen; i++) {
    if ('@' == rest[i]) at = rest + i;
  }
  if (!at) return;
  char* userinfo = (char*)malloc((size_t)(at - rest) + 1);
  memcpy(userinfo, rest, (size_t)(at - rest));
  userinfo[at - rest] = '\0';
  char* colon = strchr(userinfo, ':');
  if (colon) *colon = '\0';
  const char* parts[2] = { userinfo, colon ? colon + 1 : NULL };
  for (int i = 0; i < 2; i++) {
    if (!parts[i] || parts[i][0] == '\0') continue;
    clean_add_util(ctx, parts[i]);
    char* decoded = percent_decode(parts[i]);
    clean_add_util(ctx, decoded);
    free(decoded);
  }
  free(userinfo);
}

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  ProxyTrack* track;
} ProxyFeature;

typedef struct {
  Fetcher* inner;
  ProxyTrack* track;
} ProxyState;

// The first non-empty environment variable value among names, else "".
// Returns a malloc'd string.
static char* first_env(const char** names, size_t n) {
  for (size_t i = 0; i < n; i++) {
    const char* v = getenv(names[i]);
    if (v && v[0] != '\0') return strdup(v);
  }
  return strdup("");
}

static char* trim_dup(const char* s) {
  while (*s && ascii_space((unsigned char)*s)) s++;
  const char* end = s + strlen(s);
  while (end > s && ascii_space((unsigned char)*(end - 1))) end--;
  size_t len = (size_t)(end - s);
  char* out = (char*)malloc(len + 1);
  memcpy(out, s, len);
  out[len] = '\0';
  return out;
}

// Split a string on ',' (no trimming; rust trims later). Returns a malloc'd
// array of malloc'd strings; *out_len set to the count (>= 1).
static char** split_commas(const char* s, size_t* out_len) {
  size_t count = 1;
  for (const char* p = s; *p; p++) {
    if (*p == ',') count++;
  }
  char** arr = (char**)malloc(sizeof(char*) * count);
  size_t n = 0;
  const char* start = s;
  while (1) {
    const char* comma = strchr(start, ',');
    size_t seglen = comma ? (size_t)(comma - start) : strlen(start);
    char* seg = (char*)malloc(seglen + 1);
    memcpy(seg, start, seglen);
    seg[seglen] = '\0';
    arr[n++] = seg;
    if (!comma) break;
    start = comma + 1;
  }
  *out_len = n;
  return arr;
}

// <scheme>://<host>[:port][/...]  — returns a malloc'd host string.
static char* host_of(const char* url) {
  const char* rest = url;
  const char* p = strstr(url, "://");
  if (p) rest = p + 3;
  size_t end = 0;
  while (rest[end] && rest[end] != '/' && rest[end] != ':') end++;
  char* host = (char*)malloc(end + 1);
  memcpy(host, rest, end);
  host[end] = '\0';
  return host;
}

static bool bypass(char** no_proxy, size_t n, const char* url) {
  if (n == 0) return false;
  char* host = host_of(url);
  bool result = false;
  for (size_t i = 0; i < n; i++) {
    const char* np = no_proxy[i];
    if (strcmp(np, "*") == 0) { result = true; break; }
    const char* np_trim = np;
    while (*np_trim == '.') np_trim++;
    if (strcmp(host, np) == 0) { result = true; break; }
    // host.ends_with(".{np_trim}")
    size_t hlen = strlen(host);
    size_t suffixlen = strlen(np_trim) + 1; // leading '.'
    if (hlen >= suffixlen) {
      const char* hend = host + (hlen - suffixlen);
      if (hend[0] == '.' && strcmp(hend + 1, np_trim) == 0) { result = true; break; }
    }
  }
  free(host);
  return result;
}

// Annotate fetchdef with the proxy address, unless there is no proxy or the
// host is bypassed. Returns fetchdef unchanged in those cases.
static voxgig_value* route(ProxyTrack* track, const char* url, voxgig_value* fetchdef) {
  const char* proxy_url = track->raw_url;
  if (proxy_url == NULL || proxy_url[0] == '\0' || bypass(track->no_proxy, track->no_proxy_len, url)) {
    return fetchdef;
  }

  voxgig_value* out = voxgig_new_map();
  if (voxgig_is_map(fetchdef)) {
    voxgig_map* m = voxgig_as_map(fetchdef);
    for (size_t i = 0; i < m->len; i++) {
      setp(out, m->entries[i].key, m->entries[i].value);
    }
  }
  setp(out, "proxy", v_str(proxy_url));

  track->routed += 1;
  return out;
}

static voxgig_value* proxy_fetch(Fetcher* self, Context* ctx, const char* url,
                                 voxgig_value* fetchdef, PNError** err) {
  ProxyState* st = (ProxyState*)self->state;
  voxgig_value* routed = route(st->track, url, fetchdef);
  return fetcher_call(st->inner, ctx, url, routed, err);
}

static const char* proxy_name(Feature* f) { return ((ProxyFeature*)f)->name; }
static bool proxy_active(Feature* f) { return ((ProxyFeature*)f)->active; }
static voxgig_value* proxy_add_options(Feature* f) { return ((ProxyFeature*)f)->add_opts; }

static void proxy_init(Feature* f, Context* ctx, voxgig_value* options) {
  ProxyFeature* pf = (ProxyFeature*)f;
  pf->options = options;
  pf->active = fopt_bool(options, "active", false);
  if (!pf->active) return;

  char* url = strdup(fopt_str(options, "url", ""));

  char** raw = NULL;
  size_t raw_len = 0;
  {
    voxgig_value* v = getp(options, "noProxy");
    if (voxgig_is_list(v)) {
      voxgig_list* l = voxgig_as_list(v);
      raw = (char**)malloc(sizeof(char*) * (l->len > 0 ? l->len : 1));
      for (size_t i = 0; i < l->len; i++) {
        if (voxgig_is_string(l->items[i])) {
          raw[raw_len++] = strdup(voxgig_as_string(l->items[i]));
        }
      }
    }
  }

  if (fopt_bool(options, "fromEnv", false)) {
    if (url[0] == '\0') {
      free(url);
      const char* names[] = {"HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"};
      url = first_env(names, 4);
    }
    if (raw_len == 0) {
      const char* names[] = {"NO_PROXY", "no_proxy"};
      char* np = first_env(names, 2);
      if (np[0] != '\0') {
        free(raw);
        raw = split_commas(np, &raw_len);
      }
      free(np);
    }
  }

  // Final noProxy = trim each and drop empties.
  char** final_np = (char**)malloc(sizeof(char*) * (raw_len > 0 ? raw_len : 1));
  size_t final_len = 0;
  for (size_t i = 0; i < raw_len; i++) {
    char* t = trim_dup(raw[i]);
    if (t[0] != '\0') {
      final_np[final_len++] = t;
    } else {
      free(t);
    }
    free(raw[i]);
  }
  free(raw);

  register_userinfo(ctx, url);

  track_clear(pf->track);
  pf->track->url = clean_str(ctx, url);
  pf->track->raw_url = url;
  pf->track->no_proxy = final_np;
  pf->track->no_proxy_len = final_len;

  Utility* util = context_util(ctx);
  ProxyState* st = (ProxyState*)v_defer(calloc(1, sizeof(ProxyState)), free);
  st->inner = util->fetcher;
  st->track = pf->track;

  util->fetcher = fetcher_new(proxy_fetch, st);
}

static void proxy_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* proxy_track(Feature* f) {
  ProxyTrack* t = ((ProxyFeature*)f)->track;
  return v_handed(cmap(1, "routed", v_num((double)t->routed)));
}

static const FeatureVT PROXY_VT = {
  proxy_name, proxy_active, proxy_add_options, proxy_init, proxy_hook,
  proxy_track,
};

Feature* feature_proxy_new(void) {
  ProxyFeature* pf = (ProxyFeature*)v_defer(calloc(1, sizeof(ProxyFeature)), free);
  pf->base.vt = &PROXY_VT;
  pf->name = "proxy";
  pf->active = true; // matches rust new() (overridden by init from options)
  pf->add_opts = NULL;
  pf->options = voxgig_new_undef();
  pf->track = (ProxyTrack*)v_defer(calloc(1, sizeof(ProxyTrack)), track_free);
  pf->track->routed = 0;
  pf->track->url = strdup("");
  pf->track->raw_url = strdup("");
  pf->track->no_proxy = NULL;
  pf->track->no_proxy_len = 0;
  return (Feature*)pf;
}
