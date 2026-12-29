// The default live transport: HTTP/1.1 over a socket, one request per
// connection. https:// goes through the TLS backend the Makefile selects
// (utility/tls/), and a build without one refuses it by name.

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "scope.h"
#include "ascii.h"

#include "tls/tls.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// A record request's exchange, from the first connection attempt to the last
// byte read. Name resolution runs before it, bounded by the system resolver
// alone. A file transfer has no such deadline: its connect and idle limits
// (utility/transfer.c) bound it instead.
#ifndef HTTP_TIMEOUT_MS
#define HTTP_TIMEOUT_MS 30000
#endif

// Every byte of a response, its headers included.
#ifndef HTTP_MAX_BYTES
#define HTTP_MAX_BYTES (32 * 1024 * 1024)
#endif

#define HTTP_USER_AGENT "PROJECTUSERAGENT"

// The URL as an error may quote it: no userinfo, query or fragment.
static char* bare_url(const char* url) {
  const char* scheme = strstr(url, "://");
  const char* auth = NULL == scheme ? url : scheme + 3;
  size_t alen = strcspn(auth, "/?#");
  const char* from = auth;
  for (size_t i = 0; i < alen; i++) {
    if ('@' == auth[i]) from = auth + i + 1;
  }
  size_t head = (size_t)(auth - url);
  size_t tail = strcspn(from, "?#");
  char* out = (char*)malloc(head + tail + 1);
  memcpy(out, url, head);
  memcpy(out + head, from, tail);
  out[head + tail] = '\0';
  return out;
}

static PNError* coded_error(Context* ctx, const char* code, const char* url, const char* what,
                            const char* why) {
  char* bare = bare_url(url);
  size_t n = strlen(what) + (NULL == why ? 0 : strlen(why) + 2) + strlen(bare) + 16;
  char* msg = (char*)malloc(n);
  snprintf(msg, n, "%s%s%s (URL was: \"%s\")", what, NULL == why ? "" : ": ",
    NULL == why ? "" : why, bare);
  PNError* e = context_make_error(ctx, code, msg);
  free(bare);
  free(msg);
  return e;
}

PNError* request_timeout_error(Context* ctx, int64_t ms) {
  char msg[64];
  snprintf(msg, sizeof(msg), "Request exceeded timeout of %lldms", (long long)ms);
  return context_make_error(ctx, "timeout", msg);
}

#if defined(_WIN32)

voxgig_value* http_fetch(Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err) {
  (void)fetchdef;
  *err = coded_error(ctx, "fetch_no_transport", NULL == url ? "" : url, "the default transport needs "
    "POSIX sockets, which this platform does not have; supply options.system.fetch", NULL);
  return NULL;
}

#else

#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#if defined(MSG_NOSIGNAL)
#define HTTP_SEND_FLAGS MSG_NOSIGNAL
#else
#define HTTP_SEND_FLAGS 0
#endif

static PNError* transport_error(Context* ctx, const char* url, const char* what,
                                const char* why) {
  return coded_error(ctx, "fetch_transport", url, what, why);
}

// ---- bytes and words -----------------------------------------------------------

typedef struct {
  char* data;
  size_t len;
  size_t cap;
} HttpBuf;

static void buf_add(HttpBuf* b, const char* s, size_t n) {
  if (b->len + n + 1 > b->cap) {
    size_t cap = 0 == b->cap ? 1024 : b->cap;
    while (b->len + n + 1 > cap) cap *= 2;
    b->data = (char*)realloc(b->data, cap);
    b->cap = cap;
  }
  if (0 < n) memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = '\0';
}

static void buf_str(HttpBuf* b, const char* s) { buf_add(b, s, strlen(s)); }

static int ieqn(const char* a, size_t n, const char* b) {
  if (strlen(b) != n) return 0;
  for (size_t i = 0; i < n; i++) {
    if (ascii_lower((unsigned char)a[i]) != ascii_lower((unsigned char)b[i])) return 0;
  }
  return 1;
}

static int ieq(const char* a, const char* b) { return ieqn(a, strlen(a), b); }

static int is_token(const char* s) {
  if ('\0' == *s) return 0;
  for (; *s; s++) {
    unsigned char ch = (unsigned char)*s;
    if (!ascii_alnum(ch) && NULL == strchr("!#$%&'*+-.^_`|~", ch)) return 0;
  }
  return 1;
}

static int is_field_value(const char* s, size_t n) {
  for (size_t i = 0; i < n; i++) {
    if ('\r' == s[i] || '\n' == s[i] || '\0' == s[i]) return 0;
  }
  return 1;
}

static int hexval(char ch) {
  return ascii_digit((unsigned char)ch) ? ch - '0' : ascii_lower((unsigned char)ch) - 'a' + 10;
}

static int percent_decode(char* out, size_t cap, const char* s, size_t n) {
  size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    char ch = s[i];
    if ('%' == ch && i + 2 < n && ascii_xdigit((unsigned char)s[i + 1]) &&
        ascii_xdigit((unsigned char)s[i + 2])) {
      ch = (char)(hexval(s[i + 1]) * 16 + hexval(s[i + 2]));
      i += 2;
    }
    if (o + 1 >= cap) return 0;
    out[o++] = ch;
  }
  out[o] = '\0';
  return 1;
}

// ---- URLs ---------------------------------------------------------------------

typedef struct {
  int tls;
  char host[256];      // bare: what is dialled, and what TLS verifies
  char authority[300]; // as the Host header carries it
  int port;
  const char* target;  // path and query, pointing into the URL
  size_t target_len;
  char user[256];      // a proxy URL's userinfo, decoded
  char pass[256];
} HttpUrl;

// Splits an absolute http:// or https:// URL; a message on failure. Only a
// proxy's URL may carry userinfo.
static const char* parse_url(const char* url, HttpUrl* u, int userinfo) {
  memset(u, 0, sizeof(*u));
  const char* auth;
  if (0 == strncmp(url, "http://", 7)) {
    auth = url + 7;
  } else if (0 == strncmp(url, "https://", 8)) {
    auth = url + 8;
    u->tls = 1;
  } else {
    return "it is not an http:// or https:// URL";
  }

  size_t alen = strcspn(auth, "/?#");
  const char* at = NULL;
  for (size_t i = 0; i < alen; i++) {
    if ('@' == auth[i]) at = auth + i;
  }
  if (NULL != at) {
    if (!userinfo) return "the URL carries credentials, and a URL never sends them";
    const char* colon = memchr(auth, ':', (size_t)(at - auth));
    size_t ulen = (size_t)((NULL == colon ? at : colon) - auth);
    if (!percent_decode(u->user, sizeof(u->user), auth, ulen) ||
        (NULL != colon &&
         !percent_decode(u->pass, sizeof(u->pass), colon + 1, (size_t)(at - colon - 1)))) {
      return "the URL's userinfo is too long";
    }
    alen -= (size_t)(at + 1 - auth);
    auth = at + 1;
  }

  const char* end = auth + alen;
  const char* port = NULL;
  const char* host = auth;
  size_t hlen;
  if (0 < alen && '[' == auth[0]) {
    const char* close = memchr(auth, ']', alen);
    if (NULL == close) return "the URL's IPv6 address has no closing bracket";
    host = auth + 1;
    hlen = (size_t)(close - host);
    if (close + 1 < end) {
      if (':' != close[1]) return "the URL's authority is malformed";
      port = close + 2;
    }
  } else {
    const char* colon = memchr(auth, ':', alen);
    hlen = (size_t)((NULL == colon ? end : colon) - auth);
    if (NULL != colon) port = colon + 1;
  }
  if (0 == hlen) return "the URL has no host";
  if (hlen >= sizeof(u->host)) return "the URL's host is too long";
  for (size_t i = 0; i < hlen; i++) {
    unsigned char ch = (unsigned char)host[i];
    if (ch <= 0x20 || 0x7f <= ch || NULL != strchr("\"<>\\^`{|}/?#@[]", ch)) {
      return "the URL's host is malformed";
    }
  }
  memcpy(u->host, host, hlen);
  u->host[hlen] = '\0';

  int fallback = u->tls ? 443 : 80;
  u->port = fallback;
  if (NULL != port) {
    long n = 0;
    if (port == end) return "the URL's port is malformed";
    for (const char* p = port; p < end; p++) {
      if (!ascii_digit((unsigned char)*p) || 65535 < (n = n * 10 + (*p - '0'))) {
        return "the URL's port is malformed";
      }
    }
    if (0 == n) return "the URL's port is malformed";
    u->port = (int)n;
  }

  const char* open = NULL == strchr(u->host, ':') ? "" : "[";
  const char* shut = '\0' == open[0] ? "" : "]";
  if (fallback == u->port) {
    snprintf(u->authority, sizeof(u->authority), "%s%s%s", open, u->host, shut);
  } else {
    snprintf(u->authority, sizeof(u->authority), "%s%s%s:%d", open, u->host, shut, u->port);
  }

  u->target = end;
  u->target_len = strcspn(end, "#");
  return NULL;
}

// A SHA-256 fingerprint, as hex with or without colons, after an optional
// "sha256:".
static int parse_pin(const char* text, unsigned char pin[32]) {
  size_t n = 0;
  if (0 == strncmp(text, "sha256:", 7) || 0 == strncmp(text, "SHA256:", 7)) text += 7;
  for (const char* p = text; *p; p++) {
    if (':' == *p) continue;
    if (!ascii_xdigit((unsigned char)*p) || 64 <= n) return 0;
    if (0 == n % 2) pin[n / 2] = (unsigned char)(hexval(*p) << 4);
    else pin[n / 2] |= (unsigned char)hexval(*p);
    n++;
  }
  return 64 == n;
}

// ---- the connection -------------------------------------------------------------

// A transfer's limits are measured at the socket: connect runs from the
// first connection attempt until a byte of the request body is sent or a
// byte of the response read, then idle between bytes moved. 0 is no limit.
typedef struct {
  int fd;
  int64_t deadline;
  HttpTls* tls;
  int transfer;
  int64_t connect_ms;
  int64_t idle_ms;
  int64_t start;
  int64_t last;
  int moved;
  const char* lapsed; // "connect" or "idle" once a limit expired
  int64_t bound;      // the timeout feature's deadline in ms, else 0
  int expired;        // a record request outlived its deadline
  // The call whose signal a blocked transfer read or write listens for.
  Context* ctx;
  int aborted;
} HttpConn;

static int64_t monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

#define HTTP_UNBOUNDED ((int64_t)1 << 40)

static int64_t remaining(HttpConn* c) {
  if (NULL != c->lapsed) return 0;
  if (!c->transfer) return c->deadline - monotonic_ms();
  int64_t ms = c->moved ? c->idle_ms : c->connect_ms;
  if (0 >= ms) return HTTP_UNBOUNDED;
  int64_t left = (c->moved ? c->last : c->start) + ms - monotonic_ms();
  if (left <= 0) c->lapsed = c->moved ? "idle" : "connect";
  return left;
}

// A record request's wait ran out with its deadline.
static const char* timed_out(HttpConn* c) {
  if (!c->transfer) c->expired = 1;
  return "timed out";
}

static void conn_moved(HttpConn* c) {
  c->moved = 1;
  c->last = monotonic_ms();
}

// A transfer waits in slices, so that its call's signal ends a read the
// network holds.
#define HTTP_SLICE_MS 50

static int64_t slice(HttpConn* c, int64_t left) {
  return c->transfer && HTTP_SLICE_MS < left ? HTTP_SLICE_MS : left;
}

static int stop(HttpConn* c) {
  if (c->transfer && binary_aborted(c->ctx)) c->aborted = 1;
  return c->aborted;
}

// What is left of the deadline, as the socket's bound on one call.
static void bound(int fd, int opt, int64_t ms) {
  struct timeval tv;
  if (ms < 1) ms = 1;
  tv.tv_sec = (time_t)(ms / 1000);
  tv.tv_usec = (suseconds_t)((ms % 1000) * 1000);
  setsockopt(fd, SOL_SOCKET, opt, &tv, sizeof(tv));
}

static long sock_send(void* io, const char* data, size_t len, const char** why) {
  HttpConn* c = (HttpConn*)io;
  for (;;) {
    int64_t left = remaining(c);
    if (left <= 0) {
      *why = timed_out(c);
      return -1;
    }
    if (stop(c)) {
      *why = "request aborted";
      return -1;
    }
    bound(c->fd, SO_SNDTIMEO, slice(c, left));
    ssize_t n = send(c->fd, data, len, HTTP_SEND_FLAGS);
    if (0 <= n) return (long)n;
    if (EINTR == errno || (c->transfer && (EAGAIN == errno || EWOULDBLOCK == errno))) continue;
    *why = EAGAIN == errno || EWOULDBLOCK == errno ? timed_out(c) : strerror(errno);
    return -1;
  }
}

static long sock_recv(void* io, char* data, size_t len, const char** why) {
  HttpConn* c = (HttpConn*)io;
  for (;;) {
    int64_t left = remaining(c);
    if (left <= 0) {
      *why = timed_out(c);
      return -1;
    }
    if (stop(c)) {
      *why = "request aborted";
      return -1;
    }
    bound(c->fd, SO_RCVTIMEO, slice(c, left));
    ssize_t n = recv(c->fd, data, len, 0);
    if (0 <= n) return (long)n;
    if (EINTR == errno || (c->transfer && (EAGAIN == errno || EWOULDBLOCK == errno))) continue;
    *why = EAGAIN == errno || EWOULDBLOCK == errno ? timed_out(c) : strerror(errno);
    return -1;
  }
}

// The idle limit times the network, not the reader: it runs from the
// start of each read.
static long conn_recv(HttpConn* c, char* data, size_t len, const char** why) {
  if (c->transfer && c->moved && NULL == c->lapsed) c->last = monotonic_ms();
  long n = NULL == c->tls ? sock_recv(c, data, len, why) : http_tls_read(c->tls, data, len, why);
  if (0 < n) conn_moved(c);
  return n;
}

// The TLS backend names an option by its id, and the model may move it.
static void tls_refused(char* why, size_t len, const char* host, const char* refused) {
  static const char* const IDS[] = { "tls.fingerprint", "tls.ca", NULL };
  for (size_t i = 0; NULL != IDS[i]; i++) {
    const char* at = strstr(refused, IDS[i]);
    const char* path = NULL == at ? NULL : option_path(IDS[i]);
    if (NULL != path) {
      snprintf(why, len, "TLS with %s failed: %.*s%s%s", host, (int)(at - refused), refused,
        path, at + strlen(IDS[i]));
      return;
    }
  }
  snprintf(why, len, "TLS with %s failed: %s", host, refused);
}

static const char* send_all(HttpConn* c, const char* data, size_t len) {
  while (0 < len) {
    const char* why = "the connection closed";
    long n = NULL == c->tls ? sock_send(c, data, len, &why)
                            : http_tls_write(c->tls, data, len, &why);
    if (n <= 0) return why;
    data += n;
    len -= (size_t)n;
  }
  return NULL;
}

// Connects within the exchange's deadline. Every address a name resolves to
// shares it, so a name with many addresses cannot multiply the wait.
static const char* dial(HttpConn* c, const char* host, int port, char* why, size_t whylen) {
  struct addrinfo hints;
  struct addrinfo* found = NULL;
  char service[16];
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  snprintf(service, sizeof(service), "%d", port);

  int code = getaddrinfo(host, service, &hints, &found);
  if (0 != code) {
    snprintf(why, whylen, "cannot resolve %s: %s", host, gai_strerror(code));
    return why;
  }

  const char* last = "no address";
  for (struct addrinfo* at = found; NULL != at; at = at->ai_next) {
    if (remaining(c) <= 0) {
      last = timed_out(c);
      break;
    }
    int fd = socket(at->ai_family, at->ai_socktype, at->ai_protocol);
    if (fd < 0) {
      last = strerror(errno);
      continue;
    }
#if defined(SO_NOSIGPIPE)
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    int connected = 0 == connect(fd, at->ai_addr, at->ai_addrlen);
    if (!connected && EINPROGRESS == errno) {
      struct pollfd wait;
      int ready;
      wait.fd = fd;
      wait.events = POLLOUT;
      wait.revents = 0;
      do {
        int64_t left = remaining(c);
        ready = left <= 0 ? 0 : poll(&wait, 1, left < 0x7fffffff ? (int)left : -1);
      } while (ready < 0 && EINTR == errno);
      if (0 < ready) {
        int problem = 0;
        socklen_t size = sizeof(problem);
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &problem, &size);
        connected = 0 == problem;
        if (!connected) last = strerror(problem);
      } else {
        last = 0 == ready ? timed_out(c) : strerror(errno);
      }
    } else if (!connected) {
      last = strerror(errno);
    }
    if (connected) {
      fcntl(fd, F_SETFL, flags);
      freeaddrinfo(found);
      c->fd = fd;
      return NULL;
    }
    close(fd);
  }
  freeaddrinfo(found);
  snprintf(why, whylen, "cannot connect to %s port %d: %s", host, port, last);
  return why;
}

// ---- the response -----------------------------------------------------------------

typedef struct {
  HttpBuf raw;
  HttpBuf body;
  int status;
  char reason[128];
  voxgig_value* headers;
  char why[128];
  // The bound on a success body, past which reading stops and `over` is set.
  size_t cap;
  int over;
  // A success body left on the connection for the caller to read as it
  // arrives: from raw[from], framed by stream_mode and stream_left.
  int defer;
  int deferred;
  size_t from;
  int stream_mode;
  long long stream_left;
} HttpResp;

static const char* too_large(HttpResp* r) {
  snprintf(r->why, sizeof(r->why), "the response is larger than %ld bytes",
    (long)HTTP_MAX_BYTES);
  return r->why;
}

static const char* find_end_of_head(const char* s, size_t n) {
  for (size_t i = 0; i + 3 < n; i++) {
    if ('\r' == s[i] && '\n' == s[i + 1] && '\r' == s[i + 2] && '\n' == s[i + 3]) return s + i;
  }
  return NULL;
}

// Reads more of the response into raw: 0 at the end of the stream, -1 on
// failure, which includes a response grown past the bound.
static long fill(HttpConn* c, HttpResp* r, const char** why) {
  char chunk[16384];
  long n = conn_recv(c, chunk, sizeof(chunk), why);
  if (0 < n) {
    if ((size_t)HTTP_MAX_BYTES < r->raw.len + (size_t)n) {
      *why = too_large(r);
      return -1;
    }
    buf_add(&r->raw, chunk, (size_t)n);
  }
  return n;
}

// Repeated header lines are joined with ", ", under the name in lower case.
static void add_header(voxgig_value* headers, const char* name, size_t nlen, const char* value,
                       size_t vlen) {
  char* key = (char*)malloc(nlen + 1);
  for (size_t i = 0; i < nlen; i++) key[i] = (char)ascii_lower((unsigned char)name[i]);
  key[nlen] = '\0';
  voxgig_value* prior = getp(headers, key);
  HttpBuf joined = { NULL, 0, 0 };
  if (voxgig_is_string(prior)) {
    buf_add(&joined, voxgig_as_string(prior), voxgig_string_len(prior));
    buf_str(&joined, ", ");
  }
  buf_add(&joined, value, vlen);
  setp(headers, key, voxgig_new_string_n(joined.data, joined.len));
  free(joined.data);
  free(key);
}

// The status line and headers in raw[from, from + n); a message on failure.
static const char* parse_head(HttpResp* r, size_t from, size_t n) {
  const char* s = r->raw.data + from;
  size_t eol = 0;
  while (eol < n && '\n' != s[eol]) eol++;
  size_t line = 0 < eol && '\r' == s[eol - 1] ? eol - 1 : eol;
  if (line < 12 || 0 != strncmp(s, "HTTP/1.", 7) || ' ' != s[8] ||
      !ascii_digit((unsigned char)s[9]) || !ascii_digit((unsigned char)s[10]) ||
      !ascii_digit((unsigned char)s[11]) || (12 < line && ' ' != s[12])) {
    return "its status line is malformed";
  }
  r->status = (s[9] - '0') * 100 + (s[10] - '0') * 10 + (s[11] - '0');
  r->reason[0] = '\0';
  if (13 < line) {
    size_t rlen = line - 13 < sizeof(r->reason) ? line - 13 : sizeof(r->reason) - 1;
    memcpy(r->reason, s + 13, rlen);
    r->reason[rlen] = '\0';
  }

  r->headers = voxgig_new_map();
  const char* name = NULL;
  size_t nlen = 0;
  HttpBuf value = { NULL, 0, 0 };
  for (size_t at = eol + 1; at < n;) {
    size_t e = at;
    while (e < n && '\n' != s[e]) e++;
    size_t len = e - at;
    if (0 < len && '\r' == s[at + len - 1]) len--;
    if (0 < len && (' ' == s[at] || '\t' == s[at])) {
      // An obsolete folded line continues the header before it.
      size_t skip = 0;
      while (skip < len && (' ' == s[at + skip] || '\t' == s[at + skip])) skip++;
      if (NULL != name) {
        buf_str(&value, " ");
        buf_add(&value, s + at + skip, len - skip);
      }
    } else {
      if (NULL != name) add_header(r->headers, name, nlen, value.data, value.len);
      name = NULL;
      value.len = 0;
      const char* colon = memchr(s + at, ':', len);
      if (NULL != colon && colon > s + at) {
        const char* v = colon + 1;
        const char* vend = s + at + len;
        while (v < vend && (' ' == *v || '\t' == *v)) v++;
        while (vend > v && (' ' == vend[-1] || '\t' == vend[-1])) vend--;
        name = s + at;
        nlen = (size_t)(colon - name);
        buf_add(&value, v, (size_t)(vend - v));
      }
    }
    at = e + 1;
  }
  if (NULL != name) add_header(r->headers, name, nlen, value.data, value.len);
  free(value.data);
  return NULL;
}

// Whether chunked is the last coding a transfer-encoding names.
static int ends_chunked(const char* te) {
  const char* last = te;
  for (const char* p = te; *p; p++) {
    if (',' == *p) last = p + 1;
  }
  while (' ' == *last || '\t' == *last) last++;
  size_t n = strlen(last);
  while (0 < n && (' ' == last[n - 1] || '\t' == last[n - 1])) n--;
  return ieqn(last, n, "chunked");
}

// The one length a content-length names, -1 for none it could mean: a list
// of equal lengths is one length, and a list that disagrees is no length.
static long long content_length(const char* s) {
  long long len = -1;
  while (*s) {
    while (' ' == *s || '\t' == *s || ',' == *s) s++;
    if ('\0' == *s) break;
    if (!ascii_digit((unsigned char)*s)) return -1;
    long long v = 0;
    for (; ascii_digit((unsigned char)*s); s++) {
      if (v > (long long)HTTP_MAX_BYTES) return (long long)HTTP_MAX_BYTES + 1;
      v = v * 10 + (*s - '0');
    }
    while (' ' == *s || '\t' == *s) s++;
    if (('\0' != *s && ',' != *s) || (0 <= len && v != len)) return -1;
    len = v;
  }
  return len;
}

// Decodes the chunks from raw[*at]: 1 when the body is complete, 0 when more
// is needed, -1 when the framing is malformed, -2 past the bound, -3 past
// the success body's own bound.
static int dechunk(HttpResp* r, size_t* at, int* trailer) {
  for (;;) {
    const char* s = r->raw.data + *at;
    size_t n = r->raw.len - *at;
    const char* lf = memchr(s, '\n', n);
    if (NULL == lf) return 0;
    size_t line = (size_t)(lf - s);
    if (*trailer) {
      *at += line + 1;
      if (0 == line || (1 == line && '\r' == s[0])) return 1;
      continue;
    }
    size_t size = 0;
    size_t i = 0;
    for (; i < line && ascii_xdigit((unsigned char)s[i]); i++) {
      if (size > (size_t)HTTP_MAX_BYTES) return -2;
      size = size * 16 + (size_t)hexval(s[i]);
    }
    if (0 == i || (i < line && ('\0' == s[i] || NULL == strchr("; \t\r", s[i])))) return -1;
    if (0 == size) {
      *at += line + 1;
      *trailer = 1;
      continue;
    }
    if (r->cap < r->body.len + size) return -3;
    if ((size_t)HTTP_MAX_BYTES < r->body.len + size) return -2;
    if (n < line + 1 + size + 2) return 0;
    const char* data = lf + 1;
    size_t crlf = '\r' == data[size] && '\n' == data[size + 1] ? 2 : '\n' == data[size] ? 1 : 0;
    if (0 == crlf) return -1;
    buf_add(&r->body, data, size);
    *at += line + 1 + size + crlf;
  }
}

// Reads the final response, past any 1xx, framed as its headers say.
static const char* read_response(HttpConn* c, HttpResp* r, int head) {
  const char* why = NULL;
  size_t from = 0;
  for (;;) {
    const char* end = NULL;
    while (r->raw.len < from + 4 ||
           NULL == (end = find_end_of_head(r->raw.data + from, r->raw.len - from))) {
      long n = fill(c, r, &why);
      if (n < 0) return why;
      if (0 == n) return 0 == r->raw.len ? "the server closed the connection without answering"
                                         : "the response ended inside its headers";
    }
    size_t stop = (size_t)(end - r->raw.data);
    const char* bad = parse_head(r, from, stop + 2 - from);
    if (NULL != bad) return bad;
    from = stop + 4;
    if (101 == r->status || 200 <= r->status) break;
  }

  if (head || 204 == r->status || 304 == r->status || r->status < 200) return NULL;
  if (400 <= r->status) r->cap = SIZE_MAX;
  if (NULL != c->ctx && voxgig_is_map(c->ctx->point) &&
      result_is_event_answer(c->ctx, r->status, r->headers)) {
    r->cap = binary_max_buffer(c->ctx);
  }
  // A length the transfer cannot read is undeclared here: the body runs to
  // the close, and the feature judges the header.
  if (r->defer) {
    const char* dte = get_str(r->headers, "transfer-encoding");
    const char* dcl = get_str(r->headers, "content-length");
    r->deferred = 1;
    r->from = from;
    r->stream_mode = NULL != dte && ends_chunked(dte) ? 1 : NULL == dte && NULL != dcl &&
      0 <= content_length(dcl) ? 0 : 2;
    r->stream_left = 0 == r->stream_mode ? content_length(dcl) : 0;
    return NULL;
  }

  const char* te = get_str(r->headers, "transfer-encoding");
  const char* cl = get_str(r->headers, "content-length");

  if (NULL != te && ends_chunked(te)) {
    size_t at = from;
    int trailer = 0;
    for (;;) {
      int done = dechunk(r, &at, &trailer);
      if (1 == done) return NULL;
      if (-1 == done) return "its chunked framing is malformed";
      if (-2 == done) return too_large(r);
      if (-3 == done) {
        r->over = 1;
        return NULL;
      }
      long n = fill(c, r, &why);
      if (n < 0) return why;
      if (0 == n) return "the response ended before its last chunk";
    }
  }

  if (NULL == te && NULL != cl) {
    long long want = content_length(cl);
    if (want < 0) return "its content-length is malformed";
    if ((unsigned long long)r->cap < (unsigned long long)want) {
      r->over = 1;
      return NULL;
    }
    if ((long long)HTTP_MAX_BYTES < want) return too_large(r);
    while ((long long)(r->raw.len - from) < want) {
      long n = fill(c, r, &why);
      if (n < 0) return why;
      if (0 == n) return "the response ended before its content-length";
    }
    buf_add(&r->body, r->raw.data + from, (size_t)want);
    return NULL;
  }

  for (;;) {
    if (r->cap < r->raw.len - from) {
      r->over = 1;
      return NULL;
    }
    long n = fill(c, r, &why);
    if (n < 0) return why;
    if (0 == n) break;
  }
  buf_add(&r->body, r->raw.data + from, r->raw.len - from);
  return NULL;
}

// ---- content coding ------------------------------------------------------------

// Inflate: a server may compress its answer whatever the request
// asked for. Canonical Huffman decoding a bit at a time, as zlib's puff.c
// does, so there is no library to link.
typedef struct {
  short count[16];
  short symbol[288];
} InfHuff;

typedef struct {
  const unsigned char* in;
  size_t len;
  size_t pos;
  unsigned long buf;
  int cnt;
  HttpBuf* out;
  const char* err;
} Inf;

static const short INF_LBASE[29] = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 };
static const short INF_LEXT[29] = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
static const short INF_DBASE[30] = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 };
static const short INF_DEXT[30] = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };

static int inf_bits(Inf* s, int need) {
  unsigned long val = s->buf;
  while (s->cnt < need) {
    if (s->pos >= s->len) {
      s->err = "it ends early";
      return 0;
    }
    val |= (unsigned long)s->in[s->pos++] << s->cnt;
    s->cnt += 8;
  }
  s->buf = val >> need;
  s->cnt -= need;
  return (int)(val & ((1UL << need) - 1));
}

static void inf_huff(InfHuff* h, const unsigned char* lens, int n) {
  short offs[16];
  memset(h, 0, sizeof(*h));
  for (int sym = 0; sym < n; sym++) h->count[lens[sym]]++;
  offs[1] = 0;
  for (int len = 1; len < 15; len++) offs[len + 1] = (short)(offs[len] + h->count[len]);
  for (int sym = 0; sym < n; sym++) {
    if (0 != lens[sym]) h->symbol[offs[lens[sym]]++] = (short)sym;
  }
}

static int inf_decode(Inf* s, const InfHuff* h) {
  int code = 0, first = 0, index = 0;
  for (int len = 1; len < 16; len++) {
    code |= inf_bits(s, 1);
    if (NULL != s->err) return -1;
    int count = h->count[len];
    if (code - count < first) return h->symbol[index + (code - first)];
    index += count;
    first = (first + count) << 1;
    code <<= 1;
  }
  s->err = "it holds an invalid code";
  return -1;
}

static void inf_byte(Inf* s, char ch) {
  if ((size_t)HTTP_MAX_BYTES <= s->out->len) {
    s->err = "it inflates past the response bound";
    return;
  }
  buf_add(s->out, &ch, 1);
}

static void inf_codes(Inf* s, const InfHuff* lencode, const InfHuff* distcode) {
  for (;;) {
    int sym = inf_decode(s, lencode);
    if (NULL != s->err || 256 == sym) return;
    if (sym < 256) {
      inf_byte(s, (char)sym);
      if (NULL != s->err) return;
      continue;
    }
    sym -= 257;
    if (29 <= sym) {
      s->err = "it holds an invalid length";
      return;
    }
    int len = INF_LBASE[sym] + inf_bits(s, INF_LEXT[sym]);
    int dsym = inf_decode(s, distcode);
    if (NULL != s->err) return;
    if (30 <= dsym) {
      s->err = "it holds an invalid distance";
      return;
    }
    size_t dist = (size_t)INF_DBASE[dsym] + (size_t)inf_bits(s, INF_DEXT[dsym]);
    if (NULL != s->err) return;
    if (dist > s->out->len) {
      s->err = "it reaches back past its start";
      return;
    }
    for (int i = 0; i < len && NULL == s->err; i++) {
      inf_byte(s, s->out->data[s->out->len - dist]);
    }
    if (NULL != s->err) return;
  }
}

static void inf_dynamic(Inf* s) {
  static const unsigned char order[19] = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13,
    2, 14, 1, 15 };
  unsigned char lens[320];
  InfHuff lencode, distcode;
  int nlen = inf_bits(s, 5) + 257;
  int ndist = inf_bits(s, 5) + 1;
  int ncode = inf_bits(s, 4) + 4;
  if (NULL != s->err) return;
  if (286 < nlen || 30 < ndist) {
    s->err = "it declares too many codes";
    return;
  }
  memset(lens, 0, sizeof(lens));
  for (int i = 0; i < ncode; i++) lens[order[i]] = (unsigned char)inf_bits(s, 3);
  if (NULL != s->err) return;
  inf_huff(&lencode, lens, 19);
  memset(lens, 0, sizeof(lens));
  int index = 0;
  while (index < nlen + ndist) {
    int sym = inf_decode(s, &lencode);
    if (NULL != s->err) return;
    if (sym < 16) {
      lens[index++] = (unsigned char)sym;
      continue;
    }
    unsigned char len = 0;
    int rep;
    if (16 == sym) {
      if (0 == index) {
        s->err = "it repeats a length before the first";
        return;
      }
      len = lens[index - 1];
      rep = 3 + inf_bits(s, 2);
    }
    else if (17 == sym) rep = 3 + inf_bits(s, 3);
    else rep = 11 + inf_bits(s, 7);
    if (NULL != s->err) return;
    if (index + rep > nlen + ndist) {
      s->err = "it declares too many lengths";
      return;
    }
    while (rep--) lens[index++] = len;
  }
  if (0 == lens[256]) {
    s->err = "it has no end-of-block code";
    return;
  }
  inf_huff(&lencode, lens, nlen);
  inf_huff(&distcode, lens + nlen, ndist);
  inf_codes(s, &lencode, &distcode);
}

static const char* inflate_raw(const unsigned char* in, size_t len, HttpBuf* out) {
  Inf s;
  memset(&s, 0, sizeof(s));
  s.in = in;
  s.len = len;
  s.out = out;
  int last;
  do {
    last = inf_bits(&s, 1);
    int kind = inf_bits(&s, 2);
    if (NULL != s.err) return s.err;
    if (0 == kind) {
      // A stored block starts on a byte boundary: what is left of this byte goes.
      s.buf = 0;
      s.cnt = 0;
      if (s.pos + 4 > s.len) return "it ends early";
      size_t n = (size_t)s.in[s.pos] | ((size_t)s.in[s.pos + 1] << 8);
      size_t check = (size_t)s.in[s.pos + 2] | ((size_t)s.in[s.pos + 3] << 8);
      if (n != (~check & 0xffff)) return "a stored block's length is corrupt";
      s.pos += 4;
      if (s.pos + n > s.len) return "it ends early";
      if ((size_t)HTTP_MAX_BYTES < s.out->len + n) return "it inflates past the response bound";
      buf_add(s.out, (const char*)s.in + s.pos, n);
      s.pos += n;
    }
    else if (1 == kind) {
      InfHuff fixlen, fixdist;
      unsigned char lens[288];
      int sym = 0;
      for (; sym < 144; sym++) lens[sym] = 8;
      for (; sym < 256; sym++) lens[sym] = 9;
      for (; sym < 280; sym++) lens[sym] = 7;
      for (; sym < 288; sym++) lens[sym] = 8;
      inf_huff(&fixlen, lens, 288);
      for (sym = 0; sym < 30; sym++) lens[sym] = 5;
      inf_huff(&fixdist, lens, 30);
      inf_codes(&s, &fixlen, &fixdist);
    }
    else if (2 == kind) inf_dynamic(&s);
    else return "it holds an invalid block type";
    if (NULL != s.err) return s.err;
  } while (!last);
  return NULL;
}

// A gzip or deflate body decoded. Deflate is zlib-wrapped,
// or raw as some servers send it.
static const char* decode_body(HttpResp* r) {
  const char* enc = get_str(r->headers, "content-encoding");
  if (NULL == enc || 0 == r->body.len) return NULL;
  while (ascii_space((unsigned char)*enc)) enc++;
  size_t elen = strlen(enc);
  while (0 < elen && ascii_space((unsigned char)enc[elen - 1])) elen--;
  int gzip = ieqn(enc, elen, "gzip") || ieqn(enc, elen, "x-gzip");
  if (!gzip && !ieqn(enc, elen, "deflate")) return NULL;

  const unsigned char* in = (const unsigned char*)r->body.data;
  size_t len = r->body.len;
  size_t at = 0;
  const char* bad = NULL;
  if (gzip) {
    if (len < 18 || 0x1f != in[0] || 0x8b != in[1] || 8 != in[2]) bad = "it is not gzip data";
    else {
      int flags = in[3];
      at = 10;
      if (flags & 4) at = at + 2 <= len ? at + 2 + ((size_t)in[at] | ((size_t)in[at + 1] << 8)) : len;
      if (flags & 8) { while (at < len && 0 != in[at]) at++; at++; }
      if (flags & 16) { while (at < len && 0 != in[at]) at++; at++; }
      if (flags & 2) at += 2;
      if (at >= len) bad = "it ends early";
    }
  }
  else if (2 <= len && 8 == (in[0] & 0x0f) && 0 == (((unsigned)in[0] << 8) | in[1]) % 31) {
    at = 2;
  }

  HttpBuf out = { NULL, 0, 0 };
  if (NULL == bad) bad = inflate_raw(in + at, len - at, &out);
  if (NULL != bad) {
    free(out.data);
    snprintf(r->why, sizeof(r->why), "its %.*s body is not valid: %s", (int)elen, enc, bad);
    return r->why;
  }
  if (NULL == out.data) buf_add(&out, "", 0);
  free(r->body.data);
  r->body = out;
  return NULL;
}

// ---- JSON ----------------------------------------------------------------------

// A strict recognizer, because the vendored parser reads a truncated
// document as the part it got, and that part is not what the server sent.
typedef struct {
  const char* s;
  size_t n;
  size_t i;
  int depth;
} JsonScan;

static void js_space(JsonScan* j) {
  while (j->i < j->n && NULL != memchr(" \t\r\n", j->s[j->i], 4)) j->i++;
}

static int js_digits(JsonScan* j) {
  size_t from = j->i;
  while (j->i < j->n && ascii_digit((unsigned char)j->s[j->i])) j->i++;
  return j->i > from;
}

static int js_string(JsonScan* j) {
  if (j->i >= j->n || '"' != j->s[j->i]) return 0;
  j->i++;
  while (j->i < j->n) {
    unsigned char ch = (unsigned char)j->s[j->i++];
    if ('"' == ch) return 1;
    if (ch < 0x20) return 0;
    if ('\\' != ch) continue;
    if (j->i >= j->n) return 0;
    char e = j->s[j->i++];
    if ('u' == e) {
      for (int k = 0; k < 4; k++, j->i++) {
        if (j->i >= j->n || !ascii_xdigit((unsigned char)j->s[j->i])) return 0;
      }
    } else if ('\0' == e || NULL == strchr("\"\\/bfnrt", e)) {
      return 0;
    }
  }
  return 0;
}

static int js_value(JsonScan* j) {
  js_space(j);
  if (j->i >= j->n) return 0;
  char c = j->s[j->i];
  if ('{' == c || '[' == c) {
    char close = '{' == c ? '}' : ']';
    if (1024 < ++j->depth) return 0;
    j->i++;
    js_space(j);
    if (j->i < j->n && close == j->s[j->i]) {
      j->i++;
      j->depth--;
      return 1;
    }
    for (;;) {
      if ('}' == close) {
        js_space(j);
        if (!js_string(j)) return 0;
        js_space(j);
        if (j->i >= j->n || ':' != j->s[j->i++]) return 0;
      }
      if (!js_value(j)) return 0;
      js_space(j);
      if (j->i >= j->n) return 0;
      char d = j->s[j->i++];
      if (close == d) {
        j->depth--;
        return 1;
      }
      if (',' != d) return 0;
    }
  }
  if ('"' == c) return js_string(j);
  const char* words[] = { "true", "false", "null" };
  for (size_t k = 0; k < 3; k++) {
    size_t len = strlen(words[k]);
    if (len <= j->n - j->i && 0 == memcmp(j->s + j->i, words[k], len)) {
      j->i += len;
      return 1;
    }
  }
  if ('-' == c) j->i++;
  if (j->i < j->n && '0' == j->s[j->i]) j->i++;
  else if (!js_digits(j)) return 0;
  if (j->i < j->n && '.' == j->s[j->i]) {
    j->i++;
    if (!js_digits(j)) return 0;
  }
  if (j->i < j->n && ('e' == j->s[j->i] || 'E' == j->s[j->i])) {
    j->i++;
    if (j->i < j->n && ('+' == j->s[j->i] || '-' == j->s[j->i])) j->i++;
    if (!js_digits(j)) return 0;
  }
  return 1;
}

static int json_valid(const char* s, size_t n) {
  JsonScan j = { s, n, 0, 0 };
  if (!js_value(&j)) return 0;
  js_space(&j);
  return j.i == n;
}

// ---- the request ------------------------------------------------------------------

// The transport frames the request itself, and a proxy credential goes only
// to the proxy, never to an origin.
static int owned_header(const char* name) {
  return ieq(name, "host") || ieq(name, "content-length") || ieq(name, "transfer-encoding") ||
    ieq(name, "connection") || ieq(name, "proxy-authorization");
}

static void proxy_credentials(HttpBuf* req, const HttpUrl* proxy) {
  if ('\0' == proxy->user[0]) return;
  HttpBuf plain = { NULL, 0, 0 };
  buf_str(&plain, proxy->user);
  buf_str(&plain, ":");
  buf_str(&plain, proxy->pass);
  char* encoded = clean_base64(plain.data);
  buf_str(req, "Proxy-Authorization: Basic ");
  buf_str(req, encoded);
  buf_str(req, "\r\n");
  free(encoded);
  free(plain.data);
}

// The path and query as the request line carries them: a space or a byte
// past ASCII is percent-encoded, and a control character, which could end
// the line, is refused.
static int add_target(HttpBuf* req, const char* s, size_t n) {
  for (size_t i = 0; i < n; i++) {
    unsigned char ch = (unsigned char)s[i];
    if (ch < 0x20 || 0x7f == ch) return 0;
    if (' ' == ch || 0x80 <= ch) {
      char esc[4];
      snprintf(esc, sizeof(esc), "%%%02X", ch);
      buf_add(req, esc, 3);
    } else {
      buf_add(req, s + i, 1);
    }
  }
  return 1;
}

// The bytes to send, or a message naming what cannot be sent.
static const char* build_request(HttpBuf* req, const char* method, const HttpUrl* u,
                                 const char* url, const HttpUrl* proxy, voxgig_value* fetchdef) {
  buf_str(req, method);
  buf_str(req, " ");
  // Through a proxy, an http:// request names the whole URL.
  if (NULL != proxy && !u->tls) buf_add(req, url, (size_t)(u->target - url));
  if (0 == u->target_len || '/' != u->target[0]) buf_str(req, "/");
  if (!add_target(req, u->target, u->target_len)) {
    return "the URL's path or query has a control character HTTP cannot carry";
  }
  buf_str(req, " HTTP/1.1\r\nHost: ");
  buf_str(req, u->authority);
  buf_str(req, "\r\n");

  int agent = 0;
  voxgig_value* headers = getp(fetchdef, "headers");
  if (voxgig_is_map(headers)) {
    voxgig_map* hm = voxgig_as_map(headers);
    for (size_t i = 0; i < hm->len; i++) {
      const char* name = hm->entries[i].key;
      voxgig_value* val = hm->entries[i].value;
      char num[64];
      const char* text = num;
      size_t tlen;
      if (voxgig_is_string(val)) {
        text = voxgig_as_string(val);
        tlen = voxgig_string_len(val);
      } else if (voxgig_is_int(val)) {
        tlen = (size_t)snprintf(num, sizeof(num), "%lld", (long long)voxgig_as_int(val));
      } else if (voxgig_is_double(val)) {
        char* shown = voxgig_stringify(val, -1);
        tlen = (size_t)snprintf(num, sizeof(num), "%s", shown);
        free(shown);
      } else if (voxgig_is_bool(val)) {
        tlen = (size_t)snprintf(num, sizeof(num), "%s", voxgig_as_bool(val) ? "true" : "false");
      } else {
        continue;
      }
      if (owned_header(name)) continue;
      if (!is_token(name) || !is_field_value(text, tlen)) {
        return "a request header has a name or a value HTTP cannot carry";
      }
      if (ieq(name, "user-agent")) agent = 1;
      buf_str(req, name);
      buf_str(req, ": ");
      buf_add(req, text, tlen);
      buf_str(req, "\r\n");
    }
  }
  if (!agent) {
    buf_str(req, "User-Agent: " HTTP_USER_AGENT "\r\n");
    if (voxgig_is_map(headers)) setp(headers, "user-agent", v_str(HTTP_USER_AGENT));
  }
  if (NULL != proxy && !u->tls) proxy_credentials(req, proxy);

  voxgig_value* body = getp(fetchdef, "body");
  char* encoded = NULL;
  const char* bytes = NULL;
  size_t blen = 0;
  // A body read from its sources as it is sent: sized where the plan is,
  // else chunked.
  if (voxgig_is_func(body)) {
    const char* declared = response_header(headers, "content-length");
    if (0 <= content_length(declared) && '\0' != declared[0]) {
      buf_str(req, "Content-Length: ");
      buf_str(req, declared);
      buf_str(req, "\r\n");
    } else {
      buf_str(req, "Transfer-Encoding: chunked\r\n");
    }
    buf_str(req, "Connection: close\r\n\r\n");
    return NULL;
  }
  if (voxgig_is_string(body)) {
    bytes = voxgig_as_string(body);
    blen = voxgig_string_len(body);
  } else if (!v_is_noval(body) && !v_is_null(body)) {
    voxgig_value* flags = cmap(1, "indent", v_int(0));
    encoded = voxgig_jsonify(body, flags);
    bytes = NULL == encoded ? "" : encoded;
    blen = strlen(bytes);
  }
  if (NULL != bytes || ieq(method, "POST") || ieq(method, "PUT") || ieq(method, "PATCH")) {
    char len[48];
    snprintf(len, sizeof(len), "Content-Length: %lu\r\n", (unsigned long)blen);
    buf_str(req, len);
  }
  buf_str(req, "Connection: close\r\n\r\n");
  if (NULL != bytes) buf_add(req, bytes, blen);
  free(encoded);
  return NULL;
}

// Through an http:// proxy to an https:// origin: CONNECT, then TLS inside it.
static const char* tunnel(HttpConn* c, const HttpUrl* u, const HttpUrl* proxy) {
  char target[300];
  const char* open = NULL == strchr(u->host, ':') ? "" : "[";
  snprintf(target, sizeof(target), "%s%s%s:%d", open, u->host, '\0' == open[0] ? "" : "]",
    u->port);
  HttpBuf req = { NULL, 0, 0 };
  buf_str(&req, "CONNECT ");
  buf_str(&req, target);
  buf_str(&req, " HTTP/1.1\r\nHost: ");
  buf_str(&req, target);
  buf_str(&req, "\r\n");
  proxy_credentials(&req, proxy);
  buf_str(&req, "\r\n");
  const char* failed = send_all(c, req.data, req.len);
  free(req.data);
  if (NULL != failed) return failed;

  // A byte at a time, so nothing after the proxy's answer is consumed.
  char head[4096];
  size_t n = 0;
  while (n < 4 || NULL == find_end_of_head(head, n)) {
    const char* why = "the proxy closed the connection";
    if (sizeof(head) == n) return "the proxy's answer is too long";
    if (1 != sock_recv(c, head + n, 1, &why)) return why;
    n++;
  }
  return 12 <= n && 0 == strncmp(head, "HTTP/1.", 7) && '2' == head[9]
    ? NULL : "the proxy refused the tunnel";
}

// The next chunk of a body function: how long it was, 0 at the end.
static size_t send_chunk(HttpConn* c, voxgig_value* body, int chunked, const char** bad) {
  voxgig_value* chunk = call_vfn(body, voxgig_new_undef());
  if (voxgig_is_map(chunk)) *bad = "its body could not be read";
  if (!voxgig_is_string(chunk) || 0 == voxgig_string_len(chunk)) return 0;
  size_t n = voxgig_string_len(chunk);
  if (chunked) {
    char size[32];
    snprintf(size, sizeof(size), "%zx\r\n", n);
    *bad = send_all(c, size, strlen(size));
  }
  if (NULL == *bad) *bad = send_all(c, voxgig_as_string(chunk), n);
  if (NULL == *bad && chunked) *bad = send_all(c, "\r\n", 2);
  if (NULL == *bad) conn_moved(c);
  return n;
}

// Sends a body function's chunks, framed as the head declared.
static const char* send_body(HttpConn* c, voxgig_value* body, int chunked) {
  const char* bad = NULL;
  for (size_t n = 1; 0 < n && NULL == bad;) {
    v_scope* step = scope_step();
    n = send_chunk(c, body, chunked, &bad);
    scope_close(step);
  }
  return NULL != bad ? bad : chunked ? send_all(c, "0\r\n\r\n", 5) : NULL;
}

// A success body read as it arrives, for a transfer that copies it itself:
// the connection stays open until the end, a failure or a cancel.
typedef struct {
  HttpConn c;
  HttpBuf raw;
  size_t at;
  int mode; // 0 by length, 1 chunked, 2 until the connection closes
  long long left;
  int in_chunk;
  int done;
  voxgig_value* failed;
} HttpStream;

static void stream_close(HttpStream* st) {
  if (st->done) return;
  st->done = 1;
  if (NULL != st->c.tls) http_tls_close(st->c.tls);
  if (0 <= st->c.fd) close(st->c.fd);
  free(st->raw.data);
  st->raw.data = NULL;
  st->raw.len = 0;
}

static void stream_free(void* ud) {
  HttpStream* st = (HttpStream*)ud;
  stream_close(st);
  v_own(st->failed);
  free(st);
}

// At least `need` unread bytes, or a whole line when need is 0: 1, else 0
// at the end of the connection, -1 on a failure.
static int stream_fill(HttpStream* st, size_t need, const char** why) {
  for (;;) {
    size_t have = st->raw.len - st->at;
    if (0 == need ? (0 < have && NULL != memchr(st->raw.data + st->at, '\n', have))
                  : need <= have) {
      return 1;
    }
    char chunk[16384];
    long n = conn_recv(&st->c, chunk, sizeof(chunk), why);
    if (n < 0) return -1;
    if (0 == n) return 0;
    buf_add(&st->raw, chunk, (size_t)n);
  }
}

// A failed body stays failed: a later read answers the same failure, never
// the end.
static voxgig_value* stream_failed(HttpStream* st, const char* why) {
  if (NULL == st->failed) {
    voxgig_value* failed;
    const char* kind = st->c.lapsed;
    if (st->c.aborted) {
      failed = cmap(2, "error", v_str("request aborted"), "code", v_str("request_aborted"));
    } else if (NULL != kind) {
      int64_t ms = 0 == strcmp(kind, "idle") ? st->c.idle_ms : st->c.connect_ms;
      char msg[160];
      snprintf(msg, sizeof(msg), "File transfer %s of %lldms", 0 == strcmp(kind, "connect")
        ? "did not start within its connect timeout" : "moved no byte within its idle timeout",
        (long long)ms);
      failed = cmap(3, "error", v_str(msg), "code", v_str("timeout"),
        "timeout", cmap(2, "kind", v_str(kind), "ms", v_num((double)ms)));
    } else {
      char msg[192];
      snprintf(msg, sizeof(msg), "response: body could not be read (%s)", why);
      failed = cmap(1, "error", v_str(msg));
    }
    st->failed = v_keep(failed);
  }
  stream_close(st);
  return st->failed;
}

// Up to `left` of what is buffered, as the next chunk.
static voxgig_value* stream_take(HttpStream* st, long long left) {
  size_t have = st->raw.len - st->at;
  size_t take = 0 <= left && (long long)have > left ? (size_t)left : have;
  voxgig_value* out = voxgig_new_string_n(st->raw.data + st->at, take);
  st->at += take;
  if (st->at == st->raw.len) st->raw.len = st->at = 0;
  if (0 <= left) st->left -= (long long)take;
  return out;
}

static voxgig_value* stream_next(void* ud, voxgig_value* arg) {
  HttpStream* st = (HttpStream*)ud;
  if (v_str_eq(arg, "cancel")) {
    stream_close(st);
    return voxgig_new_undef();
  }
  if (NULL != st->failed) return st->failed;
  if (st->done) return voxgig_new_undef();
  const char* why = "the connection closed";
  if (2 == st->mode) {
    int got = stream_fill(st, 1, &why);
    if (got < 0) return stream_failed(st, why);
    if (0 == got) {
      stream_close(st);
      return voxgig_new_undef();
    }
    return stream_take(st, -1);
  }
  if (0 == st->mode) {
    if (0 == st->left) {
      stream_close(st);
      return voxgig_new_undef();
    }
    int got = stream_fill(st, 1, &why);
    if (got <= 0) return stream_failed(st, got < 0 ? why : "it ended before its content-length");
    return stream_take(st, st->left);
  }
  for (;;) {
    if (st->in_chunk && 0 < st->left) {
      int got = stream_fill(st, 1, &why);
      if (got <= 0) return stream_failed(st, got < 0 ? why : "it ended inside a chunk");
      return stream_take(st, st->left);
    }
    int got = stream_fill(st, 0, &why);
    if (got <= 0) return stream_failed(st, got < 0 ? why : "it ended before its last chunk");
    char* line = st->raw.data + st->at;
    char* lf = (char*)memchr(line, '\n', st->raw.len - st->at);
    st->at = (size_t)(lf - st->raw.data) + 1;
    if (st->in_chunk) {
      st->in_chunk = 0;
      continue;
    }
    long long size = 0;
    size_t i = 0;
    for (; line + i < lf && ascii_xdigit((unsigned char)line[i]) && i < 15; i++) {
      size = size * 16 + hexval(line[i]);
    }
    if (0 == i) return stream_failed(st, "its chunked framing is malformed");
    if (0 == size) {
      stream_close(st);
      return voxgig_new_undef();
    }
    st->in_chunk = 1;
    st->left = size;
  }
}

voxgig_value* http_fetch(Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err) {
  *err = NULL;
  if (NULL == url) url = "";

  HttpUrl u;
  const char* bad = parse_url(url, &u, 0);
  if (NULL != bad) {
    *err = transport_error(ctx, url, "the request cannot be sent", bad);
    return NULL;
  }

  HttpUrl proxy;
  const char* via = get_str(fetchdef, "proxy");
  int proxied = NULL != via && '\0' != via[0];
  if (proxied) {
    bad = parse_url(via, &proxy, 1);
    if (NULL == bad && proxy.tls) bad = "the default transport reaches no https:// proxy";
    if (NULL != bad) {
      *err = transport_error(ctx, url, "the proxy cannot be used", bad);
      return NULL;
    }
  }

  // The tls option comes first; the environment's pin and bundle stand in
  // where the option sets neither.
  voxgig_value* pinv = option_value(ctx, option_entry("tls.fingerprint"));
  voxgig_value* cav = option_value(ctx, option_entry("tls.ca"));
  const char* optpin = voxgig_is_string(pinv) ? voxgig_as_string(pinv) : NULL;
  const char* ca = voxgig_is_string(cav) ? voxgig_as_string(cav) : NULL;
  if (NULL != ca && '\0' == ca[strspn(ca, " \t\r\n")]) ca = NULL;
  int fromopt = NULL != optpin && '\0' != optpin[strspn(optpin, " \t\r\n")];
  const char* pintext = fromopt ? optpin + strspn(optpin, " \t\r\n") : NULL;
  if (!fromopt && NULL == ca) pintext = getenv("PROJECTENV_TLS_PIN");
  const char* bundle = NULL == ca && !fromopt ? getenv("PROJECTENV_CA_BUNDLE") : NULL;
  int pinned = NULL != pintext && '\0' != pintext[0];
  unsigned char pin[32];
  if (pinned && !parse_pin(pintext, pin)) {
    char why[256];
    snprintf(why, sizeof(why), "%s is not a SHA-256 fingerprint of 64 hex digits",
      option_path("tls.fingerprint"));
    *err = coded_error(ctx, "fetch_tls", url, "the server cannot be verified", fromopt
      ? why : "PROJECTENV_TLS_PIN is not a SHA-256 fingerprint (64 hex digits, colons allowed)");
    return NULL;
  }
  if (u.tls) {
    if (!http_tls_available()) {
      char what[256];
      snprintf(what, sizeof(what), "an https:// request needs TLS, and this SDK was built "
        "without it (TLS=none): rebuild it with TLS=openssl, or supply options.%s",
        option_path("system.fetch"));
      *err = coded_error(ctx, "fetch_no_transport", url, what, NULL);
      return NULL;
    }
  }

  const char* method = get_str(fetchdef, "method");
  if (NULL == method || '\0' == method[0]) method = "GET";
  if (!is_token(method)) {
    *err = transport_error(ctx, url, "the request cannot be sent", "its method is not a token");
    return NULL;
  }

  HttpBuf req = { NULL, 0, 0 };
  bad = build_request(&req, method, &u, url, proxied ? &proxy : NULL, fetchdef);
  if (NULL != bad) {
    free(req.data);
    *err = transport_error(ctx, url, "the request cannot be sent", bad);
    return NULL;
  }

  HttpConn c;
  char why[512];
  memset(&c, 0, sizeof(c));
  c.fd = -1;
  c.tls = NULL;
  c.start = monotonic_ms();
  c.ctx = ctx;
  TransferView view;
  c.transfer = transfer_view(ctx, fetchdef, &view);
  c.connect_ms = c.transfer ? transfer_limit(ctx, "connect") : 0;
  c.idle_ms = c.transfer ? transfer_limit(ctx, "idle") : 0;
  // The timeout feature's deadline, where it set one, bounds a record request.
  int64_t deadline = HTTP_TIMEOUT_MS;
  voxgig_value* bounded = getp(fetchdef, "timeout");
  if (voxgig_is_number(bounded) && 0 < to_int(bounded) && to_int(bounded) <= deadline) {
    deadline = to_int(bounded);
    c.bound = deadline;
  }
  c.deadline = c.start + deadline;
  bad = dial(&c, proxied ? proxy.host : u.host, proxied ? proxy.port : u.port, why, sizeof(why));
  if (NULL == bad && proxied && u.tls) bad = tunnel(&c, &u, &proxy);
  if (NULL == bad && u.tls) {
    HttpTlsIo io;
    io.io = &c;
    io.send = sock_send;
    io.recv = sock_recv;
    // Verified before it returns: a refused certificate is refused before
    // any byte of the request is written.
    char* refused = http_tls_open(io, u.host, pinned ? pin : NULL,
      NULL != bundle && '\0' != bundle[0] ? bundle : NULL, ca, &c.tls);
    if (NULL != refused) {
      tls_refused(why, sizeof(why), u.host, refused);
      free(refused);
      bad = why;
    }
  }
  if (NULL == bad) bad = send_all(&c, req.data, req.len);
  free(req.data);
  voxgig_value* reqbody = getp(fetchdef, "body");
  if (NULL == bad && voxgig_is_func(reqbody)) {
    const char* declared = response_header(getp(fetchdef, "headers"), "content-length");
    bad = send_body(&c, reqbody, '\0' == declared[0] || content_length(declared) < 0);
  }

  HttpResp r;
  memset(&r, 0, sizeof(r));
  r.cap = NULL != ctx && binary_raw_response(ctx->point) ? binary_max_buffer(ctx) : SIZE_MAX;
  // A download is read as it arrives, by the feature or the core read, and
  // never decoded.
  r.defer = c.transfer && (0 == strcmp(view.direction, "read") ||
    (NULL != view.record && NULL != view.record->receive)) && !ieq(method, "HEAD");
  if (NULL == bad) bad = read_response(&c, &r, ieq(method, "HEAD"));
  if (NULL == bad && r.deferred) {
    HttpStream* st = (HttpStream*)calloc(1, sizeof(HttpStream));
    st->c = c;
    buf_add(&st->raw, r.raw.data + r.from, r.raw.len - r.from);
    st->mode = r.stream_mode;
    st->left = r.stream_left;
    free(r.raw.data);
    return cmap(5,
      "status", v_num((double)r.status),
      "statusText", v_str(r.reason),
      "headers", r.headers,
      "json", json_thunk(voxgig_new_undef()),
      "stream", v_closure(stream_next, st, stream_free));
  }
  if (NULL != c.tls) http_tls_close(c.tls);
  if (0 <= c.fd) close(c.fd);
  // A body stopped at its bound is refused, whatever its coding.
  if (NULL == bad && !r.over) bad = decode_body(&r);
  if (NULL != bad) {
    *err = c.aborted ? context_make_error(ctx, "request_aborted", "request aborted")
      : NULL != c.lapsed
      ? transfer_timeout_error(ctx, c.lapsed, 0 == strcmp(c.lapsed, "idle") ? c.idle_ms : c.connect_ms)
      : c.expired && 0 < c.bound
      ? request_timeout_error(ctx, c.bound)
      : transport_error(ctx, url, "the request failed", bad);
    free(r.raw.data);
    free(r.body.data);
    return NULL;
  }

  const char* text = NULL == r.body.data ? "" : r.body.data;
  size_t len = r.body.len;
  size_t bom = (size_t)(json_text(text) - text);
  int blank = 1;
  for (size_t i = bom; i < len && blank; i++) blank = ascii_space((unsigned char)text[i]);
  int valid = !blank && json_valid(text + bom, len - bom);
  voxgig_value* parsed = valid ? voxgig_parse_json(text + bom, len - bom) : voxgig_new_undef();

  voxgig_value* body = voxgig_new_string_n(text, len);
  voxgig_value* out = cmap(7,
    "status", v_num((double)r.status),
    "statusText", v_str(r.reason),
    "headers", r.headers,
    "json", text_thunk(body, parsed),
    "body", body,
    "unreadable", v_bool(!blank && !valid),
    "overflow", v_bool(0 != r.over));
  free(r.raw.data);
  free(r.body.data);
  return out;
}

#endif
