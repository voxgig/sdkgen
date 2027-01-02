// The default transport (utility/http.c), live against a server this test
// forks on the loopback interface.

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "ctest.h"
#include "ascii.h"
#include "feature_harness.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)

int main(void) {
  printf("transport: skipped, this platform has no POSIX sockets\n");
  return 0;
}

#else

#include "../utility/tls/tls.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int listen_loopback(int* port) {
  struct sockaddr_in addr;
  socklen_t len = sizeof(addr);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  addr.sin_port = 0;
  if (0 != bind(fd, (struct sockaddr*)&addr, sizeof(addr)) || 0 != listen(fd, 16)) return -1;
  getsockname(fd, (struct sockaddr*)&addr, &len);
  *port = ntohs(addr.sin_port);
  return fd;
}

static void say(int c, const char* text) {
  size_t n = strlen(text);
  while (0 < n) {
    ssize_t w = write(c, text, n);
    if (w <= 0) return;
    text += w;
    n -= (size_t)w;
  }
}

static void reply(int c, const char* status, const char* type, const char* body) {
  char head[512];
  snprintf(head, sizeof(head), "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %lu\r\n\r\n",
    status, type, (unsigned long)strlen(body));
  say(c, head);
  say(c, body);
}

static const char* header_of(const char* head, const char* name) {
  static char value[512];
  size_t n = strlen(name);
  for (const char* line = strstr(head, "\r\n"); NULL != line; line = strstr(line + 2, "\r\n")) {
    if (0 == ascii_ncasecmp(line + 2, name, n) && ':' == line[2 + n]) {
      const char* v = line + 3 + n;
      while (' ' == *v) v++;
      size_t len = strcspn(v, "\r");
      if (len >= sizeof(value)) len = sizeof(value) - 1;
      memcpy(value, v, len);
      value[len] = '\0';
      return value;
    }
  }
  return NULL;
}

#define REDIRECT_SECRET "REDIRECT-SECRET-q7w3e9r1"

// All but the last are credentials: x-acme-auth by the value it holds.
static const char* SENT[] = {
  "authorization", "cookie", "x-api-key", "private-token", "x-acme-auth", "x-tenant",
};
#define SENT_COUNT (sizeof(SENT) / sizeof(SENT[0]))
#define SENT_CREDENTIALS (SENT_COUNT - 1)

// The other origin: another port on the loopback interface.
static int other_port = 0;

#define CAPABILITY "CAPSIG-q1w2e3r4t5"

static void keep(voxgig_value* arrived, const char* head, const char* target, const char* body) {
  char method[16] = "";
  sscanf(head, "%15s", method);
  voxgig_value* headers = v_map();
  for (size_t i = 0; i < SENT_COUNT; i++) {
    const char* value = header_of(head, SENT[i]);
    if (NULL != value) setp(headers, SENT[i], v_str(value));
  }
  voxgig_list_push(voxgig_as_list(arrived), cmap(4, "method", v_str(method),
    "target", v_str(target), "body", v_str(body), "headers", headers));
}

// A file transfer's routes: the API redirects a download or an upload to
// the other origin (named localhost) or to itself; the landing points answer.
static int transfer_route(int c, const char* head, const char* target, const char* body,
                          voxgig_value* arrived) {
  size_t plen = strcspn(target, "?");
  char path[128];
  snprintf(path, sizeof(path), "%.*s", (int)(plen < sizeof(path) ? plen : sizeof(path) - 1), target);
  const char* routes[] = { "/dl-out", "/dl-in", "/up-out", "/up-in", "/file", "/up", "/up-landed" };
  size_t r = 0;
  for (; r < sizeof(routes) / sizeof(routes[0]) && 0 != strcmp(path, routes[r]); r++) {}
  if (sizeof(routes) / sizeof(routes[0]) == r) return 0;
  keep(arrived, head, target, body);
  char moved[256];
  if (0 == r) {
    snprintf(moved, sizeof(moved), "HTTP/1.1 302 Found\r\nLocation: http://localhost:%d/file?sig="
      CAPABILITY "&x=1\r\nContent-Length: 0\r\n\r\n", other_port);
  } else if (1 == r) {
    snprintf(moved, sizeof(moved), "HTTP/1.1 302 Found\r\nLocation: /file\r\nContent-Length: 0\r\n\r\n");
  } else if (2 == r) {
    snprintf(moved, sizeof(moved), "HTTP/1.1 307 Temporary Redirect\r\nLocation: "
      "http://localhost:%d/up\r\nContent-Length: 0\r\n\r\n", other_port);
  } else if (3 == r) {
    snprintf(moved, sizeof(moved), "HTTP/1.1 307 Temporary Redirect\r\nLocation: /up-landed\r\n"
      "Content-Length: 0\r\n\r\n");
  } else if (4 == r) {
    reply(c, "200 OK", "application/octet-stream", "BYTES");
    return 1;
  } else {
    reply(c, "200 OK", "application/json", "{\"id\":\"r1\"}");
    return 1;
  }
  say(c, moved);
  return 1;
}

// The origins' routes: the API's redirects, to the other origin or to
// itself. Each keeps what it is sent, and "/seen" answers with that and
// forgets it. 0 when the target is none of them.
static int answer_origin(int c, const char* head, const char* target, const char* body) {
  static voxgig_value* arrived = NULL;
  if (NULL == arrived) arrived = v_list();
  if (0 == strcmp(target, "/seen")) {
    reply(c, "200 OK", "application/json", voxgig_jsonify(arrived, NULL));
    arrived = v_list();
    return 1;
  }
  if (transfer_route(c, head, target, body, arrived)) return 1;
  int away = 0 == strcmp(target, "/out") || 0 == strcmp(target, "/out307");
  int landed = 0 == strcmp(target, "/landed");
  if (!away && !landed && 0 != strcmp(target, "/in")) return 0;

  voxgig_value* headers = v_map();
  for (size_t i = 0; i < SENT_COUNT; i++) {
    const char* value = header_of(head, SENT[i]);
    if (NULL != value) setp(headers, SENT[i], v_str(value));
  }
  voxgig_list_push(voxgig_as_list(arrived),
    cmap(3, "target", v_str(target), "body", v_str(body), "headers", headers));

  if (landed) {
    reply(c, "200 OK", "application/json", "{\"id\":\"r1\"}");
    return 1;
  }
  char moved[256];
  if (away) {
    snprintf(moved, sizeof(moved), "HTTP/1.1 %s\r\nLocation: http://127.0.0.1:%d/landed\r\n"
      "Content-Length: 0\r\n\r\n", 0 == strcmp(target, "/out") ? "302 Found" : "307 Temporary Redirect",
      other_port);
  } else {
    snprintf(moved, sizeof(moved), "HTTP/1.1 302 Found\r\nLocation: /landed\r\nContent-Length: 0\r\n\r\n");
  }
  say(c, moved);
  return 1;
}

// One request, answered as its path says; the routes are the cases below.
static void answer(int c) {
  char buf[65536];
  size_t n = 0;
  char* end = NULL;
  while (NULL == end && n < sizeof(buf) - 1) {
    ssize_t got = read(c, buf + n, sizeof(buf) - 1 - n);
    if (got <= 0) return;
    n += (size_t)got;
    buf[n] = '\0';
    // A TLS handshake record: this server speaks none, and says so at once.
    if (0x16 == (unsigned char)buf[0]) {
      say(c, "HTTP/1.1 400 Bad Request\r\n\r\n");
      return;
    }
    end = strstr(buf, "\r\n\r\n");
  }
  if (NULL == end) return;
  *end = '\0';
  const char* cl = header_of(buf, "content-length");
  size_t want = NULL == cl ? 0 : (size_t)strtoul(cl, NULL, 10);
  char* body = end + 4;
  while ((size_t)(buf + n - body) < want && n < sizeof(buf) - 1) {
    ssize_t got = read(c, buf + n, sizeof(buf) - 1 - n);
    if (got <= 0) break;
    n += (size_t)got;
  }
  if ((size_t)(buf + n - body) < want) want = (size_t)(buf + n - body);
  // A chunked body, read to its last chunk and decoded in place.
  if (NULL != header_of(buf, "transfer-encoding")) {
    while (NULL == strstr(body, "\r\n0\r\n\r\n") && 0 != strncmp(body, "0\r\n\r\n", 5) &&
           n < sizeof(buf) - 1) {
      ssize_t got = read(c, buf + n, sizeof(buf) - 1 - n);
      if (got <= 0) break;
      n += (size_t)got;
      buf[n] = '\0';
    }
    char* in = body;
    want = 0;
    for (;;) {
      size_t size = (size_t)strtoul(in, NULL, 16);
      char* lf = strstr(in, "\r\n");
      if (0 == size || NULL == lf) break;
      memmove(body + want, lf + 2, size);
      want += size;
      in = lf + 2 + size + 2;
    }
  }
  body[want] = '\0';

  char method[16] = "";
  char target[1024] = "";
  sscanf(buf, "%15s %1023s", method, target);
  if (0 == strncmp(target, "http://", 7)) {
    voxgig_value* seen = cmap(2, "proxied", v_str(target),
      "auth", v_str(NULL == header_of(buf, "proxy-authorization") ? ""
        : header_of(buf, "proxy-authorization")));
    reply(c, "200 OK", "application/json", voxgig_jsonify(seen, NULL));
    return;
  }

  if (answer_origin(c, buf, target, body)) return;

  // A Django route answers its slashless form with a relative Location.
  if (0 == strcmp(target, "/redirect/r1")) {
    say(c, "HTTP/1.1 301 Moved Permanently\r\nLocation: /redirect/r1/\r\nContent-Length: 0\r\n\r\n");
    return;
  }
  if (0 == strcmp(target, "/redirect/r1/")) {
    say(c, "HTTP/1.1 308 Permanent Redirect\r\nLocation: done\r\nContent-Length: 0\r\n\r\n");
    return;
  }
  if (0 == strcmp(target, "/redirect/r1/done")) {
    reply(c, "200 OK", "application/json", "{\"id\":\"r1\"}");
    return;
  }

  // The last segment names the case, whatever prefix the API's config adds.
  char path[256];
  size_t plen = strcspn(target, "?");
  const char* seg = target;
  for (size_t i = 0; i < plen; i++) {
    if ('/' == target[i]) seg = target + i;
  }
  snprintf(path, sizeof(path), "%.*s", (int)(target + plen - seg), seg);

  if (0 == strcmp(path, "/echo")) {
    const char* names[] = { "user-agent", "content-type", "content-length", "connection", "host",
      "transfer-encoding", "x-rate", "x-tags", "x-none" };
    voxgig_value* seen = cmap(3, "method", v_str(method), "target", v_str(target),
      "body", v_str(body));
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
      const char* v = header_of(buf, names[i]);
      if (NULL != v) setp(seen, names[i], v_str(v));
    }
    reply(c, "200 OK", "application/json", voxgig_jsonify(seen, NULL));
  } else if (0 == strcmp(path, "/length")) {
    reply(c, "200 OK", "application/json", "{\"framing\":\"length\"}");
  } else if (0 == strcmp(path, "/chunked")) {
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n"
      "X-Twice: a\r\nX-Twice: b\r\n\r\n"
      "5\r\n{\"fra\r\n7;ext=1\r\nming\":\"\r\n8\r\nchunked\"\r\n1\r\n}\r\n0\r\nX-Trailer: t\r\n\r\n");
  } else if (0 == strcmp(path, "/close")) {
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n"
      "{\"framing\":\"close\"}");
  } else if (0 == strcmp(path, "/informational")) {
    say(c, "HTTP/1.1 100 Continue\r\n\r\n");
    reply(c, "200 OK", "application/json", "{\"after\":100}");
  } else if (0 == strcmp(path, "/head")) {
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 1000\r\n\r\n");
  } else if (0 == strcmp(path, "/asked")) {
    char head[256];
    snprintf(head, sizeof(head), "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\n"
      "X-Asked: %s\r\n\r\n%s", method, 0 == strcmp(method, "HEAD") ? "" : "{\"id\":\"e1\"}");
    say(c, head);
  } else if (0 == strcmp(path, "/moved")) {
    say(c, "HTTP/1.1 302 Found\r\nLocation: /length\r\nContent-Length: 0\r\n\r\n");
  } else if (0 == strcmp(path, "/missing")) {
    reply(c, "404 Not Found", "application/json", "{\"error\":\"no such thing\"}");
  } else if (0 == strcmp(path, "/text")) {
    reply(c, "200 OK", "text/plain", "plain words");
  } else if (0 == strcmp(path, "/partial")) {
    reply(c, "200 OK", "application/json", "{\"id\": \"x01\", \"title\":");
  } else if (0 == strcmp(path, "/huge")) {
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
      "Content-Length: 1099511627776\r\n\r\n{");
  } else if (0 == strcmp(path, "/endless")) {
    static char chunk[65536 + 16];
    memset(chunk, ' ', sizeof(chunk));
    memcpy(chunk, "10000\r\n", 7);
    memcpy(chunk + 7 + 65536, "\r\n", 2);
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n");
    for (;;) {
      if (write(c, chunk, 7 + 65536 + 2) <= 0) return;
    }
  } else if (0 == strcmp(path, "/events")) {
    // Goes on for seconds, so a client that reads it whole waits for its end.
    struct timespec pause = { 0, 20000000 };
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n");
    for (int i = 0; i < 500; i++) {
      if (write(c, "b\r\ndata: one\n\n\r\n", 16) <= 0) return;
      nanosleep(&pause, NULL);
    }
    say(c, "0\r\n\r\n");
  } else if (0 == strcmp(path, "/truncated")) {
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n"
      "{\"short\":");
  } else if (0 == strncmp(path, "/cut-", 5)) {
    // Half of what each sends: a chunk without the last one, a part of a
    // chunk, and the start of coded data that its connection ends.
    static const char gzip[] = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff\x4b\x49\x2c\x49\xb4\x52\xc8\xcf";
    static const char deflate[] = "\x78\xda\x4b\x49\x2c\x49\xb4\x52\xc8\xcf\x4b\xe5";
    bool events = NULL != strstr(target, "?events");
    say(c, events ? "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
      : "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n");
    if (0 == strcmp(path, "/cut-gzip")) {
      say(c, "Content-Encoding: gzip\r\n\r\n");
      if (write(c, gzip, sizeof(gzip) - 1) < 0) return;
    } else if (0 == strcmp(path, "/cut-deflate")) {
      say(c, "Content-Encoding: deflate\r\n\r\n");
      if (write(c, deflate, sizeof(deflate) - 1) < 0) return;
    } else {
      say(c, "Transfer-Encoding: chunked\r\n\r\nb\r\ndata: one\n\n");
      if (0 == strcmp(path, "/cut-chunks")) say(c, "\r\n");
    }
  } else {
    reply(c, "400 Bad Request", "application/json", "{}");
  }
}

static void serve(int fd) {
  signal(SIGPIPE, SIG_IGN);
  for (;;) {
    int c = accept(fd, NULL, NULL);
    if (c < 0) continue;
    answer(c);
    shutdown(c, SHUT_WR);
    close(c);
  }
}

static int closed_port(void) {
  int port = 0;
  int fd = listen_loopback(&port);
  close(fd);
  return port;
}

static voxgig_value* fetch(ProjectNameSDK* sdk, const char* url, voxgig_value* fetchdef,
                           PNError** err) {
  return http_fetch(sdk_get_root_ctx(sdk), url, fetchdef, err);
}

static voxgig_value* get(ProjectNameSDK* sdk, const char* url, PNError** err) {
  return fetch(sdk, url, cmap(2, "method", v_str("GET"), "headers", v_map()), err);
}

static voxgig_value* json_of(voxgig_value* res) { return call_json(getp(res, "json")); }

static int mentions(PNError* err, const char* code, const char* text) {
  return NULL != err && 0 == strcmp(err->code, code) && NULL != strstr(err->msg, text);
}

// Through the fetcher, on a context of the client's own: its options hold
// what the client registered as a secret.
static voxgig_value* fetch_on(ProjectNameSDK* sdk, const char* url, voxgig_value* fetchdef,
                              PNError** err) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  *err = NULL;
  return utility_fetch(sdk_get_utility(sdk), make_context_util(cs, sdk_get_root_ctx(sdk)), url,
    fetchdef, err);
}

static voxgig_value* credential_headers(void) {
  return cmap(6, "authorization", v_str("Bearer " REDIRECT_SECRET),
    "cookie", v_str("sid=" REDIRECT_SECRET), "x-api-key", v_str(REDIRECT_SECRET),
    "private-token", v_str("pt-12345"), "x-acme-auth", v_str("v1 " REDIRECT_SECRET),
    "x-tenant", v_str("acme"));
}

// What the origin on `port` was sent since it was last asked.
static voxgig_value* seen_by(ProjectNameSDK* sdk, int port) {
  char url[64];
  PNError* err = NULL;
  snprintf(url, sizeof(url), "http://127.0.0.1:%d/seen", port);
  voxgig_value* seen = json_of(get(sdk, url, &err));
  return voxgig_is_list(seen) ? seen : v_list();
}

static size_t count_of(voxgig_value* seen) { return voxgig_as_list(seen)->len; }

// A request body read from a function as it is sent, a chunk per call.
static voxgig_value* body_part(void* ud, voxgig_value* arg) {
  (void)arg;
  int* at = (int*)ud;
  static const char* PARTS[] = { "one,", "two,", "three", NULL };
  const char* part = PARTS[*at];
  if (NULL == part) return voxgig_new_undef();
  (*at)++;
  return v_str(part);
}

static PNError* no_receive(BinaryTransfer* t, Context* ctx, Response* response) {
  (void)t; (void)ctx; (void)response;
  return NULL;
}

// A success body left on the connection, read as it arrives.
static char* streamed(ProjectNameSDK* sdk, const char* url, PNError** err) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  BinaryTransfer t;
  memset(&t, 0, sizeof(t));
  t.receive = no_receive;
  ctx->transfer = &t;
  voxgig_value* res = http_fetch(ctx, url, cmap(2, "method", v_str("GET"), "headers", v_map()), err);
  if (NULL != *err) return NULL;
  if (!v_is_noval(getp(res, "body")) || !voxgig_is_func(getp(res, "stream"))) return strdup("(not streamed)");
  Response* r = response_new(res);
  char* out = (char*)calloc(1, 1);
  size_t len = 0;
  uint8_t buf[7];
  for (size_t got; 0 < (got = response_body_read(r, buf, sizeof(buf), err));) {
    out = (char*)realloc(out, len + got + 1);
    memcpy(out + len, buf, got);
    len += got;
    out[len] = '\0';
  }
  return out;
}

static voxgig_value* headers_of(voxgig_value* seen, size_t at) {
  return at < count_of(seen) ? getp(voxgig_as_list(seen)->items[at], "headers") : NULL;
}

// ---- the limits listener: each connection in a child of its own, so a stall
// holds only itself.
static void limit_answer(int c) {
  char buf[4096];
  size_t n = 0;
  while (n < sizeof(buf) - 1) {
    ssize_t got = read(c, buf + n, sizeof(buf) - 1 - n);
    if (got <= 0) return;
    n += (size_t)got;
    buf[n] = '\0';
    if (NULL != strstr(buf, "\r\n\r\n")) break;
  }
  char method[16] = "";
  char target[256] = "";
  sscanf(buf, "%15s %255s", method, target);
  if (0 == strcmp(target, "/stall-upload")) {
    // A peer that never reads the upload cannot see the client close.
    pause();
    return;
  }
  if (0 == strcmp(target, "/stall-headers")) {
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 10\r\n\r\n");
  } else if (0 == strcmp(target, "/stall-body")) {
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 10\r\n\r\nabc");
  } else if (0 == strcmp(target, "/trickle")) {
    // Each byte leaves when written: held back for the peer's acknowledgement,
    // they would arrive in bursts whose gaps are the peer's, not the trickle's.
    int now = 1;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &now, sizeof(now));
    say(c, "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 8\r\n\r\n");
    for (int i = 0; i < 8; i++) {
      struct timespec pause = { 0, 80 * 1000000L };
      nanosleep(&pause, NULL);
      say(c, "x");
    }
    return;
  }
  // A GET sends nothing after its head: the stall ends when the client closes.
  while (0 < read(c, buf, sizeof(buf))) {
  }
}

static void limit_serve(int fd, int noted) {
  signal(SIGPIPE, SIG_IGN);
  signal(SIGCHLD, SIG_IGN);
  for (;;) {
    int c = accept(fd, NULL, NULL);
    if (c < 0 || 1 != write(noted, "c", 1)) continue;
    if (0 == fork()) {
      close(fd);
      alarm(10);
      limit_answer(c);
      shutdown(c, SHUT_WR);
      close(c);
      _exit(0);
    }
    close(c);
  }
}

// How many connections the limits listener took since the last look.
static int connections(int noted) {
  char seen[256];
  ssize_t n = read(noted, seen, sizeof(seen));
  return n < 0 ? 0 : (int)n;
}

static Context* transfer_ctx(ProjectNameSDK* sdk, const char* direction) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  cs.ctrl = cmap(1, "transfer", cmap(2, "slot", v_str("file"), "direction", v_str(direction)));
  return make_context_util(cs, sdk_get_root_ctx(sdk));
}

// A request the call's transfer marks, through the fetcher.
static voxgig_value* transfer_on(ProjectNameSDK* sdk, const char* direction, const char* url,
                                 voxgig_value* fetchdef, PNError** err) {
  *err = NULL;
  return utility_fetch(sdk_get_utility(sdk), transfer_ctx(sdk, direction), url, fetchdef, err);
}

// The secret registered as a caller's is: as the credential, or as a clean
// value where the client takes none.
static voxgig_value* with_secret(voxgig_value* opts, const char* second) {
  const char* ids[7];
  if (0 < slot_ids(ct_primary(), ids)) return with_credential(opts, REDIRECT_SECRET, second, NULL);
  place(opts, "clean.values", clist(1, v_str(REDIRECT_SECRET)), false);
  return opts;
}

static voxgig_value* binary_opts(const char* base, voxgig_value* binary) {
  return with_secret(cmap(2, "base", v_str(base), "feature", cmap(1, "binary", binary)),
    REDIRECT_SECRET);
}

// With retry on, where this SDK carries it: it repeats no refusal.
static voxgig_value* retrying_opts(const char* base) {
  voxgig_value* opts = binary_opts(base, v_map());
  if (fh_has_feature("retry")) {
    setp(getp(opts, "feature"), "retry", cmap(2, "active", v_bool(true), "delay", cmap(1, "min", v_num(1))));
  }
  return opts;
}

static ProjectNameSDK* binary_client(const char* base, voxgig_value* binary) {
  return projectname_sdk_new(at_path(binary_opts(base, binary)), NULL);
}

// A signer that hashes the body cannot read a stream, so a stream goes out on
// the scheme keyed pins; NULL where the API declares none.
static ProjectNameSDK* stream_client(voxgig_value* opts) {
  opts = keyed(opts, PLACING);
  return NULL == opts ? NULL : projectname_sdk_new(at_path(opts), NULL);
}

// A transfer's limits beside the timeout feature's deadline of 50 ms.
static ProjectNameSDK* timed_client(const char* base, double idle) {
  return projectname_sdk_new(at_path(cmap(3, "base", v_str(base), "auth", cmap(1, "active", v_bool(false)),
    "feature", cmap(2, "binary", cmap(1, "idle", v_num(idle)),
    "timeout", cmap(2, "active", v_bool(true), "ms", v_num(50))))), NULL);
}

static voxgig_value* frozen_now(void* ud, voxgig_value* arg) {
  (void)ud; (void)arg;
  return v_num(1000);
}

// The timeout feature's deadline of 50 ms, on a clock that never moves.
static ProjectNameSDK* frozen_client(const char* base) {
  return projectname_sdk_new(at_path(cmap(3, "base", v_str(base), "auth", cmap(1, "active", v_bool(false)),
    "feature", cmap(1, "timeout", cmap(3, "active", v_bool(true), "ms", v_num(50),
    "now", vfn(frozen_now, NULL))))), NULL);
}

static int REOPENED = 0;

static voxgig_value* reopen_part(void* ud, voxgig_value* arg) {
  (void)arg;
  REOPENED++;
  *(int*)ud = 0;
  return vfn(body_part, ud);
}

static voxgig_value* endless(void* ud, voxgig_value* arg) {
  (void)ud; (void)arg;
  static char block[65536];
  memset(block, 'z', sizeof(block));
  return voxgig_new_string_n(block, sizeof(block));
}

static bool sent_credential(voxgig_value* seen) {
  char* text = voxgig_jsonify(seen, NULL);
  bool leaked = NULL != strstr(text, REDIRECT_SECRET);
  free(text);
  return leaked;
}

// A transfer whose response body is read as it arrives.
static voxgig_value* deferred_on(ProjectNameSDK* sdk, BinaryTransfer* t, const char* url,
                                 PNError** err) {
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  memset(t, 0, sizeof(*t));
  t->slot = "file";
  t->direction = "read";
  t->receive = no_receive;
  ctx->transfer = t;
  *err = NULL;
  return utility_fetch(sdk_get_utility(sdk), ctx, url,
    cmap(2, "method", v_str("GET"), "headers", v_map()), err);
}

static char* drained(voxgig_value* res, PNError** err) {
  Response* r = response_new(res);
  char* out = (char*)calloc(1, 1);
  size_t len = 0;
  uint8_t buf[64];
  *err = NULL;
  for (size_t got; 0 < (got = response_body_read(r, buf, sizeof(buf), err));) {
    out = (char*)realloc(out, len + got + 1);
    memcpy(out + len, buf, got);
    len += got;
    out[len] = '\0';
  }
  return out;
}

// What a download's answer carries: its body, or its stream read to the end.
static bool arrived_is(voxgig_value* res, const char* want) {
  if (voxgig_is_string(getp(res, "body"))) return v_str_eq(getp(res, "body"), want);
  PNError* err = NULL;
  char* got = drained(res, &err);
  bool same = NULL == err && 0 == strcmp(got, want);
  free(got);
  return same;
}


static bool lapsed(PNError* err, const char* kind, int64_t ms) {
  return NULL != err && 0 == strcmp(err->code, "timeout") && NULL != err->timeout &&
    v_str_eq(getp(err->timeout, "kind"), kind) && ms == to_int(getp(err->timeout, "ms"));
}

int main(void) {
  int port = 0;
  int fd = listen_loopback(&port);
  int otherfd = listen_loopback(&other_port);
  CHECK(0 <= fd && 0 <= otherfd, "a loopback listener");
  if (fd < 0 || otherfd < 0) TEST_SUMMARY("transport");

  fflush(NULL);
  pid_t server = fork();
  if (0 == server) {
    close(otherfd);
    serve(fd);
    _exit(0);
  }
  pid_t other = fork();
  if (0 == other) {
    close(fd);
    serve(otherfd);
    _exit(0);
  }
  close(fd);
  close(otherfd);

  char base[64];
  char url[256];
  snprintf(base, sizeof(base), "http://127.0.0.1:%d", port);
  // A project may start cache for every client, which would answer the second redirect.
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(cmap(4, "base", v_str(base), "auth", cmap(1, "active", v_bool(false)),
    "allow", cmap(1, "op", clist(1, v_str("direct"))),
    "feature", cmap(1, "cache", cmap(1, "active", v_bool(false))))), NULL);
  PNError* err = NULL;

  // A GET with a query, and what the transport put on the wire.
  voxgig_value* sent = cmap(3, "x-rate", v_num(2.5), "x-tags", clist(2, v_str("a"), v_bool(true)),
    "x-none", v_null());
  snprintf(url, sizeof(url), "%s/echo?x=1&y=two", base);
  voxgig_value* res = fetch(sdk, url, cmap(2, "method", v_str("GET"), "headers", sent), &err);
  CHECK(NULL == err, "a GET with a query is answered");
  // The cache then needs no reading of its own for a miss.
  CHECK(text_unread(res), "its text is to be read again");
  voxgig_value* own = getp(res, "body");
  setp(res, "body", v_str(voxgig_as_string(own)));
  CHECK(!text_unread(res), "a text of a wrapper's own is not what was read");
  setp(res, "body", own);
  voxgig_value* seen = json_of(res);
  CHECK(!text_unread(res), "a value that was taken may have changed");
  CHECK_INT_EQ(to_int(getp(res, "status")), 200, "the GET's status");
  CHECK_STR_EQ(get_str(seen, "target"), "/echo?x=1&y=two", "the query reaches the server");
  CHECK_STR_EQ(get_str(seen, "user-agent"), "PROJECTUSERAGENT",
    "the default agent is sent");
  CHECK_STR_EQ(get_str(sent, "user-agent"), "PROJECTUSERAGENT",
    "the default agent is recorded with the headers sent");
  CHECK_STR_EQ(get_str(seen, "x-rate"), "2.5", "a fraction in a header has a point in every locale");
  CHECK_STR_EQ(get_str(seen, "x-tags"), "a,true", "a list in a header goes out with commas");
  CHECK(NULL == get_str(seen, "x-none"), "a null header does not go out");
  CHECK_STR_EQ(get_str(seen, "connection"), "close", "one request per connection");
  snprintf(url, sizeof(url), "127.0.0.1:%d", port);
  CHECK_STR_EQ(get_str(seen, "host"), url, "the Host header names the authority");
  CHECK(NULL == get_str(seen, "content-length"), "a GET without a body sends no length");

  // A POST with a JSON body, byte for byte.
  snprintf(url, sizeof(url), "%s/echo", base);
  err = NULL;
  res = fetch(sdk, url, cmap(3, "method", v_str("POST"),
    "headers", cmap(1, "content-type", v_str("application/json")),
    "body", v_str("{\"a\":1,\"b\":\"two\"}")), &err);
  CHECK(NULL == err, "a POST is answered");
  seen = json_of(res);
  CHECK_STR_EQ(get_str(seen, "method"), "POST", "the method is sent");
  CHECK_STR_EQ(get_str(seen, "content-type"), "application/json", "the caller's header is sent");
  CHECK_STR_EQ(get_str(seen, "content-length"), "17", "the body's length is sent");
  CHECK_STR_EQ(get_str(seen, "body"), "{\"a\":1,\"b\":\"two\"}", "the body arrives intact");

  // A body read from a function as it is sent: sized where the length is
  // declared, else chunked.
  int at = 0;
  err = NULL;
  res = fetch(sdk, url, cmap(3, "method", v_str("PUT"),
    "headers", cmap(1, "content-length", v_str("13")), "body", vfn(body_part, &at)), &err);
  seen = json_of(res);
  CHECK(NULL == err, "a streamed body is sent");
  CHECK_STR_EQ(get_str(seen, "content-length"), "13", "a sized streamed body declares its length");
  CHECK_STR_EQ(get_str(seen, "body"), "one,two,three", "a sized streamed body arrives intact");
  at = 0;
  err = NULL;
  res = fetch(sdk, url, cmap(3, "method", v_str("PUT"), "headers", v_map(),
    "body", vfn(body_part, &at)), &err);
  seen = json_of(res);
  CHECK(NULL == err, "an unsized streamed body is sent");
  CHECK_STR_EQ(get_str(seen, "transfer-encoding"), "chunked", "an unsized streamed body is chunked");
  CHECK(NULL == get_str(seen, "content-length"), "a chunked body declares no length");
  CHECK_STR_EQ(get_str(seen, "body"), "one,two,three", "a chunked body arrives intact");

  // A body a transfer copies itself is left on the connection, in each framing.
  const char* left[][2] = {
    { "/length", "{\"framing\":\"length\"}" }, { "/chunked", "{\"framing\":\"chunked\"}" },
    { "/close", "{\"framing\":\"close\"}" },
  };
  for (size_t i = 0; i < 3; i++) {
    snprintf(url, sizeof(url), "%s%s", base, left[i][0]);
    err = NULL;
    char* got = streamed(sdk, url, &err);
    CHECK(NULL == err, left[i][0]);
    CHECK_STR_EQ(got, left[i][1], left[i][0]);
    free(got);
  }
  snprintf(url, sizeof(url), "%s/echo", base);

  // Three framings, a 1xx, a HEAD, a status and a body that is not JSON.
  const char* framed[][2] = {
    { "/length", "length" }, { "/chunked", "chunked" }, { "/close", "close" },
  };
  for (size_t i = 0; i < 3; i++) {
    snprintf(url, sizeof(url), "%s%s", base, framed[i][0]);
    err = NULL;
    res = get(sdk, url, &err);
    CHECK(NULL == err, framed[i][0]);
    CHECK_STR_EQ(get_str(json_of(res), "framing"), framed[i][1], framed[i][0]);
    if (0 == i) CHECK_STR_EQ(get_str(getp(res, "headers"), "content-length"), "20",
      "response headers are read, in lower case");
    if (1 == i) CHECK_STR_EQ(get_str(getp(res, "headers"), "x-twice"), "a, b",
      "a repeated header is joined");
  }

  snprintf(url, sizeof(url), "%s/informational", base);
  err = NULL;
  res = get(sdk, url, &err);
  CHECK(NULL == err && 100 == to_int(getp(json_of(res), "after")), "a 1xx is passed over");

  snprintf(url, sizeof(url), "%s/head", base);
  err = NULL;
  res = fetch(sdk, url, cmap(2, "method", v_str("HEAD"), "headers", v_map()), &err);
  CHECK(NULL == err && 0 == voxgig_string_len(getp(res, "body")), "a HEAD reads no body");

  snprintf(url, sizeof(url), "%s/missing", base);
  err = NULL;
  res = get(sdk, url, &err);
  CHECK(NULL == err, "a 404 is a response, not a transport failure");
  CHECK_INT_EQ(to_int(getp(res, "status")), 404, "the 404's status");
  CHECK_STR_EQ(get_str(res, "statusText"), "Not Found", "the 404's reason");
  CHECK_STR_EQ(get_str(json_of(res), "error"), "no such thing", "the 404's body");

  snprintf(url, sizeof(url), "%s/moved", base);
  err = NULL;
  res = get(sdk, url, &err);
  CHECK(NULL == err && 302 == to_int(getp(res, "status")), "a redirect is answered as it is");
  CHECK_STR_EQ(get_str(getp(res, "headers"), "location"), "/length", "and is not followed");

  snprintf(url, sizeof(url), "%s/text", base);
  err = NULL;
  res = get(sdk, url, &err);
  bool unreadable = false;
  CHECK(get_bool(res, "unreadable", &unreadable) && unreadable, "a body that is not JSON");
  CHECK_STR_EQ(get_str(res, "body"), "plain words", "and its text is kept");

  snprintf(url, sizeof(url), "%s/partial", base);
  err = NULL;
  res = get(sdk, url, &err);
  unreadable = false;
  CHECK(get_bool(res, "unreadable", &unreadable) && unreadable,
    "a JSON document cut short is not read as the part that arrived");

  // An operation reads an event stream no further than limit.buffer, then lets it go.
  ProjectNameSDK* bounded = projectname_sdk_new(at_path(cmap(3, "base", v_str(base),
    "auth", cmap(1, "active", v_bool(false)), "limit", cmap(1, "buffer", v_num(64)))), NULL);
  CtxSpec events;
  memset(&events, 0, sizeof(events));
  events.opname = "load";
  events.client = bounded;
  events.utility = sdk_get_utility(bounded);
  events.point = cmap(1, "response", cmap(1, "kind", v_str("json")));
  snprintf(url, sizeof(url), "%s/events", base);
  err = NULL;
  time_t from = time(NULL);
  res = http_fetch(make_context_util(events, NULL), url,
    cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
  bool overflow = false;
  CHECK(NULL == err && get_bool(res, "overflow", &overflow) && overflow, "an event stream past the bound");
  CHECK(time(NULL) - from < 5, "an event stream past the bound is let go");

  // The failures, each a fetch_transport error.
  snprintf(url, sizeof(url), "http://127.0.0.1:%d/length", closed_port());
  err = NULL;
  CHECK(NULL == get(sdk, url, &err) && mentions(err, "fetch_transport", "cannot connect"),
    "a refused connection");

  const char* failed[][2] = {
    { "/huge", "larger than" }, { "/endless", "larger than" },
    { "/truncated", "ended before its content-length" },
  };
  for (size_t i = 0; i < 3; i++) {
    snprintf(url, sizeof(url), "%s%s", base, failed[i][0]);
    err = NULL;
    CHECK(NULL == get(sdk, url, &err) && mentions(err, "fetch_transport", failed[i][1]),
      failed[i][0]);
  }

  // An answer that its connection cuts short is none, whatever it holds.
  const char* cut[][2] = {
    { "/cut-chunks", "ended before its last chunk" }, { "/cut-chunk", "ended before its last chunk" },
    { "/cut-gzip", "gzip" }, { "/cut-deflate", "deflate" },
  };
  events.client = sdk;
  events.utility = sdk_get_utility(sdk);
  for (size_t i = 0; i < 8; i++) {
    snprintf(url, sizeof(url), "%s%s%s", base, cut[i / 2][0], 0 == i % 2 ? "" : "?events");
    err = NULL;
    CHECK(NULL == http_fetch(make_context_util(events, NULL), url, cmap(2, "method", v_str("GET"),
      "headers", v_map()), &err) && mentions(err, "fetch_transport", cut[i / 2][1]), url);
  }

  err = NULL;
  CHECK(NULL == fetch(sdk, base, cmap(2, "method", v_str("GET"),
    "headers", cmap(1, "x-split", v_str("one\r\nInjected: two"))), &err) &&
    mentions(err, "fetch_transport", "cannot carry"), "a header with a line break is refused");

  snprintf(url, sizeof(url), "%s/x HTTP/1.1\r\nInjected: two\r\n\r\nGET /echo", base);
  err = NULL;
  CHECK(NULL == get(sdk, url, &err) && mentions(err, "fetch_transport", "control character"),
    "a path with a line break is refused");

  snprintf(url, sizeof(url), "%s/a b/echo?q=\xC3\xA9 f", base);
  err = NULL;
  res = get(sdk, url, &err);
  CHECK(NULL == err, "a path with a space is answered");
  CHECK_STR_EQ(get_str(json_of(res), "target"), "/a%20b/echo?q=%C3%A9%20f",
    "a space and a byte past ASCII are percent-encoded");

  // A name resolves through getaddrinfo.
  snprintf(url, sizeof(url), "http://localhost:%d/length", port);
  err = NULL;
  res = get(sdk, url, &err);
  CHECK(NULL == err && 200 == to_int(getp(res, "status")), "a host name");

  // An http:// request through a proxy names the whole URL, with credentials.
  err = NULL;
  snprintf(url, sizeof(url), "http://u:p@127.0.0.1:%d", port);
  res = fetch(sdk, "http://origin.invalid/path?q=1", cmap(3, "method", v_str("GET"),
    "headers", v_map(), "proxy", v_str(url)), &err);
  CHECK(NULL == err, "a request through a proxy");
  CHECK_STR_EQ(get_str(json_of(res), "proxied"), "http://origin.invalid/path?q=1",
    "the proxy is sent the whole URL");
  CHECK_STR_EQ(get_str(json_of(res), "auth"), "Basic dTpw", "and the proxy's own credentials");

  // https:// without TLS says so; with it, a server that speaks no TLS fails
  // the handshake.
  snprintf(url, sizeof(url), "https://127.0.0.1:%d/length", port);
  err = NULL;
  CHECK(NULL == get(sdk, url, &err), "https:// to a plain server");
  if (http_tls_available()) {
    CHECK(mentions(err, "fetch_transport", "TLS with 127.0.0.1 failed"), "the handshake fails");
  } else {
    CHECK(mentions(err, "fetch_no_transport", "TLS=none") &&
      mentions(err, "fetch_no_transport", "options.system.fetch"),
      "a build without TLS names it, and the seam that replaces it");
  }

  // The pipeline reaches it: no system.fetch, so fetcher_util calls it.
  err = NULL;
  voxgig_value* direct = sdk_direct(sdk, cmap(2, "method", v_str("GET"),
    "path", v_str("/length")), &err);
  CHECK(NULL == err && v_eq(getp(direct, "ok"), v_bool(true)), "a direct request goes live");
  CHECK_STR_EQ(get_str(getp(direct, "data"), "framing"), "length", "and reads the response");

  // A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
  const char* methods[] = { "HEAD", "OPTIONS", "PURGE" };
  ProjectNameSDK* any = projectname_sdk_new(at_path(cmap(4, "base", v_str(base),
    "auth", cmap(1, "active", v_bool(false)),
    "allow", cmap(2, "op", clist(1, v_str("direct")),
      "method", clist(3, v_str(methods[0]), v_str(methods[1]), v_str(methods[2]))),
    "feature", cmap(2, "retry", cmap(1, "active", v_bool(false)), "cache", cmap(1, "active", v_bool(false))))), NULL);
  for (size_t i = 0; i < 3; i++) {
    err = NULL;
    direct = sdk_direct(any, cmap(2, "method", v_str(methods[i]), "path", v_str("/asked")), &err);
    CHECK(NULL == err && v_eq(getp(direct, "ok"), v_bool(true)), methods[i]);
    CHECK_STR_EQ(get_str(getp(direct, "headers"), "x-asked"), methods[i], "goes out as it is");
    CHECK(0 == i ? v_is_noval(getp(direct, "data"))
      : 0 == strcmp(get_str(getp(direct, "data"), "id"), "e1"), "and is answered");
  }
  err = NULL;
  direct = sdk_direct(any, cmap(2, "method", v_str("TRACE"), "path", v_str("/asked")), &err);
  CHECK(v_eq(getp(direct, "ok"), v_bool(false)) &&
    NULL != strstr(voxgig_jsonify(getp(direct, "err"), NULL), "HEAD,OPTIONS,PURGE"),
    "another is refused, by the names the client allows");

  // The fetcher follows each hop, relative Location and all, and answers a
  // "manual" fetch with the 3xx.
  Utility* util = sdk_get_utility(sdk);
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  cs.client = sdk;
  cs.utility = util;
  Context* ctx = make_context_util(cs, NULL);
  snprintf(url, sizeof(url), "%s/redirect/r1", base);
  err = NULL;
  res = utility_fetch(util, ctx, url, cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
  CHECK(NULL == err && 200 == to_int(getp(res, "status")), "a redirect is followed, hop by hop");
  CHECK_STR_EQ(get_str(json_of(res), "id"), "r1", "to the route its Location names");
  err = NULL;
  res = utility_fetch(util, ctx, url, cmap(3, "method", v_str("GET"), "headers", v_map(),
    "redirect", v_str("manual")), &err);
  CHECK(NULL == err && 301 == to_int(getp(res, "status")), "a manual fetch is answered by the 301");

  // The API's origin redirects, and the other origin keeps what reaches it.
  char msg[128];
  for (int cleanon = 1; 0 <= cleanon; cleanon--) {
    const char* with = cleanon ? "" : ", with clean switched off";
    ProjectNameSDK* keyed = projectname_sdk_new(at_path(with_secret(cmap(3, "base", v_str(base),
      "auth", cmap(1, "active", v_bool(false)),
      "clean", cmap(1, "active", v_bool(1 == cleanon))), NULL)), NULL);
    snprintf(url, sizeof(url), "%s/out", base);
    res = fetch_on(keyed, url, cmap(2, "method", v_str("GET"), "headers", credential_headers()),
      &err);
    snprintf(msg, sizeof(msg), "a hop to another origin is followed%s", with);
    CHECK(NULL == err && 200 == to_int(getp(res, "status")), msg);
    voxgig_value* api = seen_by(sdk, port);
    voxgig_value* away = seen_by(sdk, other_port);
    snprintf(msg, sizeof(msg), "each origin is sent one request%s", with);
    CHECK(1 == count_of(api) && 1 == count_of(away), msg);
    for (size_t i = 0; i < SENT_CREDENTIALS; i++) {
      snprintf(msg, sizeof(msg), "the API itself is sent %s%s", SENT[i], with);
      CHECK(NULL != get_str(headers_of(api, 0), SENT[i]), msg);
      snprintf(msg, sizeof(msg), "another origin is not sent %s%s", SENT[i], with);
      CHECK(NULL == get_str(headers_of(away, 0), SENT[i]), msg);
    }
    snprintf(msg, sizeof(msg), "another origin is sent what is no credential%s", with);
    CHECK_STR_EQ(get_str(headers_of(away, 0), "x-tenant"), "acme", msg);
    snprintf(msg, sizeof(msg), "another origin is sent no secret%s", with);
    CHECK(NULL == strstr(voxgig_jsonify(away, NULL), REDIRECT_SECRET), msg);
  }

  ProjectNameSDK* keyed = projectname_sdk_new(at_path(with_secret(cmap(2, "base", v_str(base),
    "auth", cmap(1, "active", v_bool(false))), NULL)), NULL);
  snprintf(url, sizeof(url), "%s/in", base);
  res = fetch_on(keyed, url, cmap(2, "method", v_str("GET"), "headers", credential_headers()), &err);
  CHECK(NULL == err && 200 == to_int(getp(res, "status")), "a hop on the same origin is followed");
  voxgig_value* api = seen_by(sdk, port);
  CHECK(2 == count_of(api) && 0 == count_of(seen_by(sdk, other_port)), "and stays on it");
  for (size_t i = 0; i < SENT_COUNT; i++) {
    snprintf(msg, sizeof(msg), "the same origin keeps %s", SENT[i]);
    CHECK(NULL != get_str(headers_of(api, 1), SENT[i]), msg);
  }

  // A PUT follows nothing. A GET follows, and the transport sends the body
  // it is given.
  const char* bodied[] = { "PUT", "GET" };
  snprintf(url, sizeof(url), "%s/out307", base);
  for (size_t i = 0; i < sizeof(bodied) / sizeof(bodied[0]); i++) {
    res = fetch_on(keyed, url, cmap(3, "method", v_str(bodied[i]), "headers", credential_headers(),
      "body", v_str("BODY-" REDIRECT_SECRET)), &err);
    snprintf(msg, sizeof(msg), "a %s's body is not sent on: the 307 is the answer", bodied[i]);
    CHECK(NULL == err && 307 == to_int(getp(res, "status")), msg);
    api = seen_by(sdk, port);
    snprintf(msg, sizeof(msg), "another origin is sent nothing of a %s", bodied[i]);
    CHECK(1 == count_of(api) && 0 == count_of(seen_by(sdk, other_port)), msg);
    snprintf(msg, sizeof(msg), "the API itself is sent the %s's body", bodied[i]);
    CHECK_STR_EQ(1 == count_of(api) ? get_str(voxgig_as_list(api)->items[0], "body") : NULL,
      "BODY-" REDIRECT_SECRET, msg);
  }


  // ---- a file transfer and other origins (O1 to O8) ----------------------
  ProjectNameSDK* plain = binary_client(base, v_map());
  snprintf(url, sizeof(url), "%s/dl-out", base);
  Context* download = transfer_ctx(plain, "read");
  err = NULL;
  res = utility_fetch(sdk_get_utility(plain), download, url, cmap(2, "method", v_str("GET"),
    "headers", credential_headers()), &err);
  CHECK(NULL == err && 200 == to_int(getp(res, "status")) && arrived_is(res, "BYTES"),
    "O1: a download follows to another origin");
  api = seen_by(sdk, port);
  voxgig_value* far = seen_by(sdk, other_port);
  CHECK(1 == count_of(api) && 1 == count_of(far) &&
    0 == strncmp(get_str(voxgig_as_list(far)->items[0], "target"), "/file", 5),
    "O1: the API, then the other origin's file");
  CHECK(!sent_credential(far) && sent_credential(api), "O1: the other origin got no credential");
  char* shown = voxgig_jsonify(clean_util(download, v_str("redirected to /file?sig=" CAPABILITY "&x=1")),
    NULL);
  CHECK(NULL == strstr(shown, CAPABILITY), "O1: the Location's capability is masked");

  ProjectNameSDK* bare = binary_client(base, v_map());
  res = fetch_on(bare, url, cmap(2, "method", v_str("GET"), "headers", credential_headers()), &err);
  CHECK(NULL == err && 200 == to_int(getp(res, "status")), "O2: without a transfer it is followed");
  seen_by(sdk, port);
  seen_by(sdk, other_port);
  {
    CtxSpec cs;
    memset(&cs, 0, sizeof(cs));
    cs.opname = "load";
    Context* cctx = make_context_util(cs, sdk_get_root_ctx(bare));
    char* shown = voxgig_jsonify(clean_util(cctx, v_str("sig=" CAPABILITY)), NULL);
    CHECK(NULL != strstr(shown, CAPABILITY), "O2: nothing was registered");
  }
  snprintf(url, sizeof(url), "%s/up-out", base);
  res = fetch_on(bare, url, cmap(3, "method", v_str("PUT"), "headers", v_map(),
    "body", v_str("UP")), &err);
  CHECK(NULL == err && 307 == to_int(getp(res, "status")), "O2: a PUT with a body answers the 307");
  seen_by(sdk, port);

  ProjectNameSDK* uploader = projectname_sdk_new(at_path(retrying_opts(base)), NULL);
  ProjectNameSDK* streamer = stream_client(retrying_opts(base));
  const char* upwhat[] = { "bytes, write", "a stream, write", "bytes, read" };
  for (int i = 0; i < 3; i++) {
    ProjectNameSDK* via = 1 == i ? streamer : uploader;
    if (NULL == via) {
      printf("transport: O3 (%s) skipped: %s\n", upwhat[i], UNKEYED);
      continue;
    }
    at = 0;
    voxgig_value* body = 1 == i ? vfn(body_part, &at) : v_str("UP");
    res = transfer_on(via, 2 == i ? "read" : "write", url, cmap(3, "method", v_str("PUT"),
      "headers", credential_headers(), "body", body), &err);
    snprintf(msg, sizeof(msg), "O3: an upload (%s) to another origin is refused", upwhat[i]);
    CHECK(mentions(err, "binary_redirect_refused", "an upload never follows"), msg);
    snprintf(msg, sizeof(msg), "O3: only the API is reached (%s)", upwhat[i]);
    CHECK(1 == count_of(seen_by(sdk, port)) && 0 == count_of(seen_by(sdk, other_port)), msg);
  }

  ProjectNameSDK* listed = binary_client(base, cmap(1, "hosts", clist(1, v_str("localhost"))));
  res = transfer_on(listed, "write", url, cmap(3, "method", v_str("PUT"),
    "headers", credential_headers(), "body", v_str("UP-LISTED")), &err);
  CHECK(NULL == err && 200 == to_int(getp(res, "status")), "O4: a listed host takes the upload");
  seen_by(sdk, port);
  far = seen_by(sdk, other_port);
  CHECK(1 == count_of(far) && v_str_eq(getp(voxgig_as_list(far)->items[0], "body"), "UP-LISTED") &&
    !sent_credential(far), "O4: the other origin got the body and no credential");

  snprintf(url, sizeof(url), "%s/up-in", base);
  if (NULL == streamer) {
    printf("transport: O5 and O6 (a stream sent again) skipped: %s\n", UNKEYED);
  } else {
    at = 0;
    res = transfer_on(streamer, "write", url, cmap(3, "method", v_str("PUT"),
      "headers", credential_headers(), "body", vfn(body_part, &at)), &err);
    CHECK(mentions(err, "binary_redirect_refused", "cannot be sent again"),
      "O5: a stream without reopen is refused");
    CHECK(1 == count_of(seen_by(sdk, port)), "O5: one arrival");

    at = 0;
    REOPENED = 0;
    res = transfer_on(streamer, "write", url, cmap(4, "method", v_str("PUT"),
      "headers", credential_headers(), "body", vfn(body_part, &at), "reopen", vfn(reopen_part, &at)),
      &err);
    api = seen_by(sdk, port);
    CHECK(NULL == err && 200 == to_int(getp(res, "status")) && 1 == REOPENED,
      "O6: a stream with reopen is sent again once");
    CHECK(2 == count_of(api) && v_str_eq(getp(voxgig_as_list(api)->items[0], "body"), "one,two,three") &&
      v_str_eq(getp(voxgig_as_list(api)->items[1], "body"), "one,two,three"),
      "O6: both arrivals carry the body");
    CHECK(NULL != get_str(headers_of(api, 1), "authorization"), "O6: the same origin keeps its credential");
  }

  ProjectNameSDK* cdn = binary_client(base, cmap(1, "hosts", clist(1, v_str("cdn.example.com"))));
  snprintf(url, sizeof(url), "%s/dl-out", base);
  res = transfer_on(cdn, "read", url, cmap(2, "method", v_str("GET"),
    "headers", credential_headers()), &err);
  CHECK(mentions(err, "binary_redirect_refused", "hosts option") &&
    NULL == strstr(err->msg, CAPABILITY), "O7: an unlisted host is refused, its URL unnamed");
  CHECK(1 == count_of(seen_by(sdk, port)) && 0 == count_of(seen_by(sdk, other_port)),
    "O7: only the API is reached");

  {
    CtxSpec cs;
    memset(&cs, 0, sizeof(cs));
    cs.opname = "load";
    Context* hctx = make_context_util(cs, sdk_get_root_ctx(plain));
    Context* lctx = make_context_util(cs, sdk_get_root_ctx(binary_client(base,
      cmap(1, "hosts", clist(1, v_str("files.example.com"))))));
    struct { Context* ctx; bool upload; const char* from; const char* to; bool ok; } hops[] = {
      { hctx, false, "https://a.example.com/x", "https://b.example.com/y", true },
      { hctx, false, "https://a.example.com/x", "http://b.example.com/y", false },
      { hctx, false, "https://a.example.com/x", "http://a.example.com/y", false },
      { hctx, false, "https://127.0.0.1/x", "http://localhost/y", false },
      { hctx, false, "http://a.example.com/x", "http://b.example.com/y", false },
      { hctx, false, "http://a.example.com/x", "ftp://a.example.com/y", false },
      { hctx, false, "http://127.0.0.1:1/x", "http://localhost:2/y", true },
      { lctx, false, "http://a.example.com/x", "http://files.example.com/y", true },
      { lctx, false, "https://a.example.com/x", "http://files.example.com/y", false },
      { hctx, true, "https://a.example.com/x", "https://b.example.com/y", false },
    };
    for (size_t i = 0; i < sizeof(hops) / sizeof(hops[0]); i++) {
      const char* why = transfer_hop_refusal(hops[i].ctx, hops[i].upload, hops[i].from, hops[i].to);
      snprintf(msg, sizeof(msg), "O8: %s %s -> %s %s", hops[i].upload ? "upload" : "download",
        hops[i].from, hops[i].to, hops[i].ok ? "is taken" : "is refused");
      CHECK((NULL == why) == hops[i].ok, msg);
    }
  }

  // ---- connect and idle limits (L1 to L7) --------------------------------
  int lport = 0;
  int lfd = listen_loopback(&lport);
  int noted[2];
  CHECK(0 == pipe(noted), "a pipe for the limits listener");
  fcntl(noted[0], F_SETFL, O_NONBLOCK);
  fflush(NULL);
  pid_t limits = fork();
  if (0 == limits) {
    setpgid(0, 0);
    limit_serve(lfd, noted[1]);
    _exit(0);
  }
  close(lfd);
  char lbase[64];
  snprintf(lbase, sizeof(lbase), "http://127.0.0.1:%d", lport);
  BinaryTransfer rec;

  snprintf(url, sizeof(url), "%s/silent", lbase);
  res = transfer_on(binary_client(lbase, cmap(1, "connect", v_num(60))), "read", url,
    cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
  CHECK(lapsed(err, "connect", 60), "L1: no answer is a connect timeout");

  const char* stalls[] = { "/stall-headers", "/stall-body" };
  for (int i = 0; i < 2; i++) {
    snprintf(url, sizeof(url), "%s%s", lbase, stalls[i]);
    res = deferred_on(binary_client(lbase, cmap(1, "idle", v_num(1000))), &rec, url, &err);
    snprintf(msg, sizeof(msg), "L%d: %s answers its headers", 2 + i, stalls[i]);
    CHECK(NULL == err && 200 == to_int(getp(res, "status")), msg);
    if (NULL == err) {
      free(drained(res, &err));
      snprintf(msg, sizeof(msg), "L%d: its body fails an idle timeout", 2 + i);
      CHECK(lapsed(err, "idle", 1000), msg);
      PNError* again = NULL;
      free(drained(res, &again));
      CHECK(lapsed(again, "idle", 1000), "a lapsed body refuses to read again");
    }
  }

  snprintf(url, sizeof(url), "%s/stall-upload", lbase);
  // With retry off: another attempt would find the stream spent.
  voxgig_value* once = binary_opts(lbase, cmap(1, "idle", v_num(100)));
  setp(getp(once, "feature"), "retry", cmap(1, "active", v_bool(false)));
  ProjectNameSDK* stalled = stream_client(once);
  if (NULL == stalled) {
    printf("transport: L4 (an upload the server never reads) skipped: %s\n", UNKEYED);
  } else {
    res = transfer_on(stalled, "write", url,
      cmap(3, "method", v_str("PUT"), "headers", v_map(), "body", vfn(endless, NULL)), &err);
    CHECK(lapsed(err, "idle", 100), "L4: an upload the server never reads fails idle");
  }

  // The limit is many times the trickle's gap, for a loaded machine.
  snprintf(url, sizeof(url), "%s/trickle", lbase);
  res = transfer_on(binary_client(lbase, cmap(1, "idle", v_num(1500))), "read", url,
    cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
  CHECK(NULL == err && arrived_is(res, "xxxxxxxx"), "L5: a trickle within idle arrives");

  res = fetch_on(binary_client(lbase, cmap(2, "connect", v_num(1), "idle", v_num(1))), url,
    cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
  CHECK(NULL == err && v_str_eq(getp(res, "body"), "xxxxxxxx"),
    "L6: a record request is not bound by the limits");

  if (voxgig_is_map(getp(getp(make_config(), "feature"), "timeout"))) {
    ProjectNameSDK* timed = timed_client(lbase, 1500);
    res = transfer_on(timed, "read", url, cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
    CHECK(NULL == err && arrived_is(res, "xxxxxxxx"),
      "L7: the timeout feature leaves a transfer to its limits");
    snprintf(url, sizeof(url), "%s/stall-body", lbase);
    res = deferred_on(timed_client(lbase, 1000), &rec, url, &err);
    if (NULL == err) free(drained(res, &err));
    CHECK(lapsed(err, "idle", 1000), "L7: a stalled transfer still fails idle");
    snprintf(url, sizeof(url), "%s/silent", lbase);
    res = fetch_on(timed, url, cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
    CHECK(NULL != err && 0 == strcmp(err->code, "timeout") && NULL == err->timeout,
      "L7: a record request fails the feature's own timeout");
    res = fetch_on(frozen_client(lbase), url,
      cmap(2, "method", v_str("GET"), "headers", v_map()), &err);
    CHECK(NULL != err && 0 == strcmp(err->code, "timeout") && NULL == err->timeout &&
      NULL != strstr(err->msg, "exceeded timeout of 50ms"),
      "L7: the transport's lapse of the deadline is the feature's timeout");
  }

  if (fh_has_feature("timeout") && fh_has_feature("retry")) {
    ProjectNameSDK* both = projectname_sdk_new(at_path(cmap(3, "base", v_str(lbase),
      "auth", cmap(1, "active", v_bool(false)), "feature", cmap(3,
      "binary", cmap(2, "connect", v_num(300), "idle", v_num(20000)),
      "retry", cmap(1, "active", v_bool(true)),
      "timeout", cmap(2, "active", v_bool(true), "ms", v_num(300))))), NULL);
    voxgig_value* asks = cmap(2, "method", v_str("GET"), "headers", v_map());
    snprintf(url, sizeof(url), "%s/silent", lbase);
    connections(noted[0]);
    fetch_on(both, url, asks, &err);
    CHECK(NULL != err && 0 == strcmp(err->code, "timeout") && NULL == err->timeout,
      "L8: the deadline ends a request and its retries");
    CHECK_INT_EQ(connections(noted[0]), 1, "L8: one request within the deadline");
    transfer_on(both, "read", url, asks, &err);
    CHECK(lapsed(err, "connect", 300), "L8: a limit ends a file's request and its retries");
    CHECK_INT_EQ(connections(noted[0]), 1, "L8: one request within the limit");
  }
  kill(-limits, SIGKILL);
  kill(limits, SIGKILL);
  waitpid(limits, NULL, 0);

  kill(server, SIGKILL);
  kill(other, SIGKILL);
  waitpid(server, NULL, 0);
  waitpid(other, NULL, 0);
  TEST_SUMMARY("transport");
}

#endif
