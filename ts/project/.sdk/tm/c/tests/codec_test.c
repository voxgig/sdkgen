// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a loopback listener that records what arrives.
// The cases come from the client's own config, so no case names an entity.

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "ctest.h"
#include "ascii.h"
#include "feature_harness.h"
#include "../utility/codec/index.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)

int main(void) {
  printf("codec: skipped, this platform has no POSIX sockets\n");
  return 0;
}

#else

#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct {
  char* data;
  size_t len;
} Bytes;

static void bytes_add(Bytes* b, const void* s, size_t n) {
  b->data = (char*)realloc(b->data, b->len + n + 1);
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = '\0';
}

static bool bytes_eq(const char* a, size_t alen, const char* b, size_t blen) {
  return alen == blen && 0 == memcmp(a, b, alen);
}

// `file:<name>` NUL 0xFF CR LF `--`: a part that ends early, or is read as a
// C string, loses its tail.
static Bytes content(const char* name) {
  Bytes b = { NULL, 0 };
  bytes_add(&b, "file:", 5);
  bytes_add(&b, name, strlen(name));
  bytes_add(&b, "\0\xFF\r\n--", 6);
  return b;
}

// ---- the listener -----------------------------------------------------------

static int LISTEN = -1;
static int PORT = 0;
static pid_t SERVER = -1;
static int ARRIVAL = -1;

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

static void write_all(int fd, const char* s, size_t n) {
  while (0 < n) {
    ssize_t w = write(fd, s, n);
    if (w <= 0) return;
    s += w;
    n -= (size_t)w;
  }
}

static const char* head_end(const Bytes* b) {
  for (size_t i = 0; i + 3 < b->len; i++) {
    if (0 == memcmp(b->data + i, "\r\n\r\n", 4)) return b->data + i;
  }
  return NULL;
}

// A header's value in a request head, malloc'd; "" when absent.
static char* header_of(const char* head, size_t hlen, const char* name) {
  size_t n = strlen(name);
  for (size_t i = 0; i + n + 3 < hlen; i++) {
    if ('\n' == head[i] && 0 == ascii_ncasecmp(head + i + 1, name, n) && ':' == head[i + 1 + n]) {
      const char* v = head + i + 2 + n;
      while (' ' == *v) v++;
      size_t vlen = strcspn(v, "\r\n");
      char* out = (char*)malloc(vlen + 1);
      memcpy(out, v, vlen);
      out[vlen] = '\0';
      return out;
    }
  }
  return strdup("");
}

// One exchange in a child: the request it reads goes back through a pipe,
// then the answer is sent.
static void serve(const char* type, const char* body, size_t blen) {
  int fds[2];
  if (0 != pipe(fds)) abort();
  SERVER = fork();
  if (0 == SERVER) {
    close(fds[0]);
    alarm(10);
    int c = accept(LISTEN, NULL, NULL);
    Bytes req = { NULL, 0 };
    char chunk[4096];
    const char* end = NULL;
    while (NULL == (end = head_end(&req))) {
      ssize_t r = read(c, chunk, sizeof(chunk));
      if (r <= 0) _exit(1);
      bytes_add(&req, chunk, (size_t)r);
    }
    size_t hlen = (size_t)(end - req.data) + 4;
    char* cl = header_of(req.data, hlen, "content-length");
    size_t want = hlen + (size_t)strtoul(cl, NULL, 10);
    while (req.len < want) {
      ssize_t r = read(c, chunk, sizeof(chunk));
      if (r <= 0) break;
      bytes_add(&req, chunk, (size_t)r);
    }
    write_all(fds[1], req.data, req.len);
    close(fds[1]);
    char head[256];
    snprintf(head, sizeof(head), "HTTP/1.1 200 OK\r\nContent-Type: %s\r\nContent-Length: %lu\r\n"
      "Connection: close\r\n\r\n", type, (unsigned long)blen);
    write_all(c, head, strlen(head));
    write_all(c, body, blen);
    close(c);
    _exit(0);
  }
  close(fds[1]);
  ARRIVAL = fds[0];
}

typedef struct {
  Bytes raw;
  size_t hlen;
  char* type;
  const char* body;
  size_t blen;
} Arrived;

static Arrived arrived(void) {
  Arrived a;
  memset(&a, 0, sizeof(a));
  char chunk[4096];
  ssize_t r;
  while (0 < (r = read(ARRIVAL, chunk, sizeof(chunk)))) bytes_add(&a.raw, chunk, (size_t)r);
  close(ARRIVAL);
  waitpid(SERVER, NULL, 0);
  const char* end = NULL == a.raw.data ? NULL : head_end(&a.raw);
  if (NULL == end) {
    a.type = strdup("");
    a.body = "";
    return a;
  }
  a.hlen = (size_t)(end - a.raw.data) + 4;
  a.type = header_of(a.raw.data, a.hlen, "content-type");
  a.body = a.raw.data + a.hlen;
  a.blen = a.raw.len - a.hlen;
  return a;
}

static void arrived_free(Arrived* a) {
  free(a->raw.data);
  free(a->type);
}

// ---- the parts a body must arrive as -----------------------------------------

typedef struct {
  char* name;
  Bytes value;
  char* filename; // NULL for a text part
  char* type;     // NULL when the part carries none
} Part;

typedef struct {
  Part* items;
  size_t n;
} Parts;

static void part_add(Parts* ps, const char* name, const char* v, size_t vlen,
                     const char* filename, const char* type) {
  ps->items = (Part*)realloc(ps->items, (ps->n + 1) * sizeof(Part));
  Part* p = &ps->items[ps->n++];
  p->name = strdup(name);
  p->value.data = NULL;
  p->value.len = 0;
  bytes_add(&p->value, v, vlen);
  p->filename = NULL == filename ? NULL : strdup(filename);
  p->type = NULL == type ? NULL : strdup(type);
}

static void parts_free(Parts* ps) {
  for (size_t i = 0; i < ps->n; i++) {
    free(ps->items[i].name);
    free(ps->items[i].value.data);
    free(ps->items[i].filename);
    free(ps->items[i].type);
  }
  free(ps->items);
}

static const char* find(const char* hay, size_t hlen, const char* needle, size_t nlen) {
  for (size_t i = 0; i + nlen <= hlen; i++) {
    if (0 == memcmp(hay + i, needle, nlen)) return hay + i;
  }
  return NULL;
}

static char* param_of(const char* head, size_t hlen, const char* key) {
  const char* at = find(head, hlen, key, strlen(key));
  if (NULL == at) return NULL;
  at += strlen(key);
  size_t n = 0;
  while (at + n < head + hlen && '"' != at[n]) n++;
  char* out = (char*)malloc(n + 1);
  memcpy(out, at, n);
  out[n] = '\0';
  return out;
}

static bool multipart_parts(const Arrived* a, Parts* out) {
  const char* b = strstr(a->type, "boundary=");
  if (NULL == b) return false;
  char delim[256];
  snprintf(delim, sizeof(delim), "--%s", b + 9);
  size_t dlen = strlen(delim);
  char close_[260];
  snprintf(close_, sizeof(close_), "%s--\r\n", delim);
  size_t clen = strlen(close_);
  if (a->blen < clen || 0 != memcmp(a->body + a->blen - clen, close_, clen)) return false;

  const char* at = find(a->body, a->blen, delim, dlen);
  while (NULL != at) {
    const char* start = at + dlen;
    const char* stop = a->body + a->blen;
    const char* next = find(start, (size_t)(stop - start), delim, dlen);
    if (NULL == next) break;
    if (!(2 <= stop - start && '\r' == start[0] && '\n' == start[1])) return false;
    start += 2;
    const char* hend = find(start, (size_t)(next - start), "\r\n\r\n", 4);
    if (NULL == hend) return false;
    size_t hlen = (size_t)(hend - start);
    char* name = param_of(start, hlen, "; name=\"");
    char* filename = param_of(start, hlen, "; filename=\"");
    char* type = NULL;
    const char* ct = find(start, hlen, "Content-Type: ", 14);
    if (NULL != ct) {
      size_t tn = strcspn(ct + 14, "\r");
      if (ct + 14 + tn > start + hlen) tn = (size_t)(start + hlen - ct - 14);
      type = (char*)malloc(tn + 1);
      memcpy(type, ct + 14, tn);
      type[tn] = '\0';
    }
    const char* body = hend + 4;
    size_t blen = (size_t)(next - body) - 2;
    part_add(out, NULL == name ? "" : name, body, blen, filename, type);
    free(name);
    free(filename);
    free(type);
    at = next;
  }
  return true;
}

static int hexv(char c) {
  return '0' <= c && c <= '9' ? c - '0' : 'A' <= c && c <= 'F' ? c - 'A' + 10 :
    'a' <= c && c <= 'f' ? c - 'a' + 10 : -1;
}

static Bytes form_decode(const char* s, size_t n) {
  Bytes out = { NULL, 0 };
  bytes_add(&out, "", 0);
  for (size_t i = 0; i < n; i++) {
    char c = s[i];
    if ('+' == c) c = ' ';
    else if ('%' == c && i + 2 < n + 0 && 0 <= hexv(s[i + 1]) && 0 <= hexv(s[i + 2])) {
      c = (char)(hexv(s[i + 1]) * 16 + hexv(s[i + 2]));
      i += 2;
    }
    bytes_add(&out, &c, 1);
  }
  return out;
}

static void form_parts(const Arrived* a, Parts* out) {
  const char* s = a->body;
  const char* end = a->body + a->blen;
  while (s < end) {
    const char* amp = memchr(s, '&', (size_t)(end - s));
    const char* stop = NULL == amp ? end : amp;
    const char* eq = memchr(s, '=', (size_t)(stop - s));
    const char* vstart = NULL == eq ? stop : eq + 1;
    Bytes name = form_decode(s, (size_t)((NULL == eq ? stop : eq) - s));
    Bytes value = form_decode(vstart, (size_t)(stop - vstart));
    part_add(out, name.data, value.data, value.len, NULL, NULL);
    free(name.data);
    free(value.data);
    s = NULL == amp ? end : amp + 1;
  }
}

static bool opt_eq(const char* a, const char* b) {
  return (NULL == a && NULL == b) || (NULL != a && NULL != b && 0 == strcmp(a, b));
}

static bool expected_name(const Parts* expect, const char* name) {
  for (size_t i = 0; i < expect->n; i++) {
    if (0 == strcmp(expect->items[i].name, name)) return true;
  }
  return false;
}

// The arrived parts the case declares, in order, against the expected ones.
static bool parts_match(const Parts* got, const Parts* expect, const char* label) {
  size_t j = 0;
  for (size_t i = 0; i < got->n; i++) {
    const Part* g = &got->items[i];
    if (!expected_name(expect, g->name)) continue;
    if (j == expect->n) return false;
    const Part* e = &expect->items[j++];
    if (0 != strcmp(g->name, e->name) ||
        !bytes_eq(g->value.data, g->value.len, e->value.data, e->value.len) ||
        !opt_eq(g->filename, e->filename) || !opt_eq(g->type, e->type)) {
      fprintf(stderr, "codec: %s: the part \"%s\" arrived as %zu byte(s), filename %s, type %s\n",
        label, g->name, g->value.len, g->filename ? g->filename : "(none)",
        g->type ? g->type : "(none)");
      return false;
    }
  }
  return j == expect->n;
}

// ---- the cases ------------------------------------------------------------------

static int RAN = 0;
static int FAILED = 0;
// The endpoints a case ran for, and those left out, by label.
static voxgig_value* REACHED = NULL;
static ProjectNameSDK* CLIENT = NULL;

static const char* str_of(voxgig_value* m, const char* k) {
  const char* s = get_str(m, k);
  return NULL == s ? "" : s;
}

// The wire name of a header the point declares by this name, where it states a
// transfer's length, coding, range or condition. A value of a test's own there would
// spoil it, so a point that requires one goes without.
static const char* transfer_wire(voxgig_value* point, const char* name) {
  static const char* const HEADERS[] = { "accept-encoding", "content-length", "if-match",
    "if-none-match", "if-range", "range", "transfer-encoding", NULL };
  voxgig_value* args = getp(getp(point, "args"), "header");
  voxgig_list* al = voxgig_is_list(args) ? voxgig_as_list(args) : NULL;
  for (size_t i = 0; NULL != al && i < al->len; i++) {
    const char* wire = get_str(al->items[i], "orig");
    if (!v_str_eq(getp(al->items[i], "name"), name)) continue;
    if (NULL == wire) wire = name;
    for (size_t h = 0; NULL != HEADERS[h]; h++) {
      if (0 == ascii_casecmp(HEADERS[h], wire)) return wire;
    }
  }
  return NULL;
}

// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
static voxgig_value* params(voxgig_value* point) {
  voxgig_value* out = voxgig_new_map();
  voxgig_value* parts = getp(point, "parts");
  voxgig_list* pl = voxgig_is_list(parts) ? voxgig_as_list(parts) : NULL;
  for (size_t i = 0; NULL != pl && i < pl->len; i++) {
    if (!voxgig_is_string(pl->items[i])) continue;
    const char* p = voxgig_as_string(pl->items[i]);
    for (const char* open = strchr(p, '{'); NULL != open; open = strchr(open + 1, '{')) {
      const char* end = strchr(open, '}');
      if (NULL == end) break;
      char name[128];
      snprintf(name, sizeof(name), "%.*s", (int)(end - open - 1), open + 1);
      setp(out, name, v_str("p1"));
    }
  }
  voxgig_value* exist = getp(getp(point, "select"), "exist");
  voxgig_list* xl = voxgig_is_list(exist) ? voxgig_as_list(exist) : NULL;
  for (size_t i = 0; NULL != xl && i < xl->len; i++) {
    if (voxgig_is_string(xl->items[i]) && v_is_noval(getp(out, voxgig_as_string(xl->items[i]))) &&
        NULL == transfer_wire(point, voxgig_as_string(xl->items[i]))) {
      setp(out, voxgig_as_string(xl->items[i]), v_str("p1"));
    }
  }
  return out;
}

static const char* action_of(voxgig_value* point) {
  return get_str(getp(point, "select"), "$action");
}

static void label_of(char* out, size_t len, const char* ename, const char* op, voxgig_value* point) {
  const char* action = action_of(point);
  snprintf(out, len, "%s.%s%s%s", ename, op, NULL == action ? "" : ":", NULL == action ? "" : action);
}

static bool is_write(const char* op) {
  return 0 == strcmp(op, "create") || 0 == strcmp(op, "update") || 0 == strcmp(op, "patch");
}

static bool is_coded(voxgig_value* side) {
  const char* kind = str_of(side, "kind");
  return 0 == strcmp(kind, "form") || 0 == strcmp(kind, "multipart") || 0 == strcmp(kind, "raw");
}

// The transfer header a call must give to reach an endpoint. The suite has no value for
// one, so it leaves the endpoint out and says so. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
static const char* transfer_header(voxgig_value* ops, const char* op, voxgig_value* point) {
  voxgig_value* points = getp(getp(ops, op), "points");
  voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
  size_t rivals = 0;
  for (size_t i = 0; NULL != pl && i < pl->len; i++) {
    if (NULL != action_of(point) || NULL == action_of(pl->items[i])) rivals++;
  }
  voxgig_value* exist = getp(getp(point, "select"), "exist");
  voxgig_list* xl = voxgig_is_list(exist) ? voxgig_as_list(exist) : NULL;
  const char* wire = NULL;
  for (size_t i = 0; 1 < rivals && NULL != xl && NULL == wire && i < xl->len; i++) {
    if (voxgig_is_string(xl->items[i])) wire = transfer_wire(point, voxgig_as_string(xl->items[i]));
  }
  return wire;
}

static bool raw_binary(voxgig_value* side) {
  bool bin = false;
  return v_str_eq(getp(side, "kind"), "raw") && get_bool(side, "binary", &bin) && bin;
}

// The point's slot in the entity's own table, the generator's; NULL where it has none.
static const BinarySlotDef* slot_for(Entity* e, voxgig_value* point) {
  const char* action = NULL == action_of(point) ? "" : action_of(point);
  size_t n = 0;
  const BinarySlotDef* defs = NULL == e || NULL == e->vt->binary_slots ? NULL : e->vt->binary_slots(e, &n);
  for (size_t i = 0; NULL != defs && i < n; i++) {
    if (0 == strcmp(defs[i].action, action)) return &defs[i];
  }
  return NULL;
}

// A load point answering bytes, or the write point of a slot of the same name.
static bool is_slot(Entity* e, const char* op, voxgig_value* point) {
  bool read = 0 == strcmp(op, "load");
  if (!raw_binary(getp(point, read ? "response" : "body"))) return false;
  const BinarySlotDef* def = slot_for(e, point);
  const char* way = NULL == def ? NULL : read ? def->read : def->write;
  return NULL != way && 0 == strcmp(way, op);
}

static voxgig_value* call_data(voxgig_value* point) {
  voxgig_value* data = params(point);
  if (NULL != action_of(point)) setp(data, "$action", v_str(action_of(point)));
  return data;
}

static Entity* fresh(const char* ename, voxgig_value* point) {
  Entity* e = sdk_entity(CLIENT, ename, NULL);
  e->vt->data(e, params(point));
  e->vt->matchv(e, params(point));
  return e;
}

static Entity* send_with(Entity* e, const char* op, voxgig_value* data, const BinaryField* src,
                         size_t n, PNError** err) {
  if (0 == strcmp(op, "update")) return entity_update_with(e, data, src, n, NULL, err);
  if (0 == strcmp(op, "patch")) return entity_patch_with(e, data, src, n, NULL, err);
  return entity_create_with(e, data, src, n, NULL, err);
}

static void report(bool ok, const char* label, PNError* err) {
  RAN++;
  if (!ok) {
    FAILED++;
    fprintf(stderr, "codec: FAIL %s%s%s\n", label, NULL == err ? "" : ": ",
      NULL == err ? "" : err->msg);
  }
}

static void encoded_case(const char* ename, const char* op, voxgig_value* point, const char* label) {
  voxgig_value* rb = getp(point, "body");
  bool form = v_str_eq(getp(rb, "kind"), "form");
  voxgig_value* data = call_data(point);
  BinaryField sources[16];
  Bytes contents[16];
  char paths[16][160];
  size_t nsrc = 0;
  Parts expect = { NULL, 0 };

  voxgig_value* fields = getp(rb, "fields");
  voxgig_list* fl = voxgig_is_list(fields) ? voxgig_as_list(fields) : NULL;
  for (size_t i = 0; NULL != fl && i < fl->len; i++) {
    voxgig_value* field = fl->items[i];
    const char* name = str_of(field, "name");
    bool binary = false;
    bool list = false;
    get_bool(field, "binary", &binary);
    get_bool(field, "list", &list);
    const char* join = get_str(field, "join");
    if (binary && nsrc < 16) {
      const char* media = get_str(field, "media");
      const char* type = form ? NULL : NULL == media ? "application/octet-stream" : media;
      contents[nsrc] = content(name);
      snprintf(paths[nsrc], sizeof(paths[nsrc]), "/local/dir/%s.bin", name);
      sources[nsrc].name = name;
      sources[nsrc].source = binary_bytes(contents[nsrc].data, contents[nsrc].len,
        paths[nsrc], type);
      const char* last = name;
      for (const char* p = name; *p; p++) {
        if ('/' == *p || '\\' == *p) last = p + 1;
      }
      char filename[160];
      snprintf(filename, sizeof(filename), "%s.bin", last);
      part_add(&expect, name, contents[nsrc].data, contents[nsrc].len, form ? NULL : filename,
        type);
      nsrc++;
    } else if (v_str_eq(getp(field, "style"), "deepObject")) {
      voxgig_value* items = clist(1, cmap(1, "e", clist(1, v_str("f"))));
      setp(data, name, list ? clist(2, v_str("a"), v_str("b c")) : cmap(2, "a", v_str("b c"), "d", items));
      char at[2][160];
      snprintf(at[0], sizeof(at[0]), "%s%s", name, list ? "[]" : "[a]");
      snprintf(at[1], sizeof(at[1]), "%s%s", name, list ? "[]" : "[d][0][e][]");
      part_add(&expect, at[0], list ? "a" : "b c", list ? 1 : 3, NULL, NULL);
      part_add(&expect, at[1], list ? "b c" : "f", list ? 3 : 1, NULL, NULL);
    } else if (list) {
      setp(data, name, clist(2, v_str("a"), v_str("b c")));
      part_add(&expect, name, "a", 1, NULL, NULL);
      part_add(&expect, name, "b c", 3, NULL, NULL);
    } else if (NULL != join) {
      setp(data, name, clist(2, v_str("a"), v_str("b")));
      char joined[128];
      snprintf(joined, sizeof(joined), "a%sb", join);
      part_add(&expect, name, joined, strlen(joined), NULL, NULL);
    } else {
      char text[160];
      snprintf(text, sizeof(text), "v\"%s\r\n", name);
      setp(data, name, v_str(text));
      part_add(&expect, name, text, strlen(text), NULL, get_str(field, "media"));
    }
  }

  serve("application/json", "{\"id\":\"p1\"}", 11);
  PNError* err = NULL;
  Entity* e = sdk_entity(CLIENT, ename, NULL);
  Entity* got = send_with(e, op, data, sources, nsrc, &err);
  Arrived a = arrived();
  bool ok = NULL == err && got == e;
  Parts parts = { NULL, 0 };
  if (ok && form) {
    ok = 0 == strcmp(a.type, str_of(rb, "media"));
    form_parts(&a, &parts);
  } else if (ok) {
    ok = multipart_parts(&a, &parts);
  }
  ok = ok && parts_match(&parts, &expect, label);
  report(ok, label, err);

  parts_free(&parts);
  parts_free(&expect);
  arrived_free(&a);
  for (size_t i = 0; i < nsrc; i++) free(contents[i].data);
}

static void raw_send_case(const char* ename, const char* op, voxgig_value* point,
                          const char* label) {
  voxgig_value* rb = getp(point, "body");
  bool binary = false;
  get_bool(rb, "binary", &binary);
  const char* media = str_of(rb, "media");
  Entity* e = fresh(ename, point);
  PNError* err = NULL;
  bool ok = true;
  Bytes want = { NULL, 0 };

  serve("application/json", "{\"id\":\"p1\"}", 11);
  if (is_slot(e, op, point)) {
#if CODEC_HAS_HANDLE
    want = content(label);
    BinaryHandle h = entity_binary(e, action_of(point));
    Entity* got = binary_handle_put(&h, binary_bytes(want.data, want.len, NULL, media), NULL, NULL,
      &err);
    ok = got == e;
#else
    ok = false;
#endif
  } else if (binary) {
    want = content(label);
    BinaryField src = { "$body", binary_bytes(want.data, want.len, NULL, media) };
    Entity* got = send_with(e, op, call_data(point), &src, 1, &err);
    ok = got == e;
  } else {
    char text[256];
    snprintf(text, sizeof(text), "text \"%s\"\n", label);
    bytes_add(&want, text, strlen(text));
    voxgig_value* data = call_data(point);
    setp(data, "$body", v_str(text));
    send_with(e, op, data, NULL, 0, &err);
  }
  Arrived a = arrived();
  ok = ok && NULL == err && bytes_eq(a.body, a.blen, want.data, want.len) &&
    0 == strcmp(a.type, media);
  report(ok, label, err);
  arrived_free(&a);
  free(want.data);
}

static void raw_read_case(const char* ename, voxgig_value* point, const char* label) {
  voxgig_value* rs = getp(point, "response");
  bool binary = false;
  get_bool(rs, "binary", &binary);
  const char* media = str_of(rs, "media");
  Entity* e = fresh(ename, point);
  PNError* err = NULL;
  bool ok = false;

  if (binary) {
#if CODEC_HAS_HANDLE
    Bytes want = content(label);
    serve(media, want.data, want.len);
    BinaryHandle h = entity_binary(e, action_of(point));
    size_t len = 0;
    uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
    Arrived a = arrived();
    ok = NULL != got && bytes_eq((const char*)got, len, want.data, want.len);
    free(got);
    arrived_free(&a);
    if (ok) {
      PNError* refused = NULL;
      e->vt->load(e, call_data(point), NULL, &refused);
      ok = NULL != refused && 0 == strcmp(refused->code, "binary_sink_required");
    }
    free(want.data);
#endif
  } else {
    char text[256];
    snprintf(text, sizeof(text), "caf\xC3\xA9 %s", label);
    serve(media, text, strlen(text));
    voxgig_value* explain = v_map();
    Entity* got = e->vt->load(e, call_data(point), cmap(1, "explain", explain), &err);
    Arrived a = arrived();
    voxgig_value* body = getp(e->vt->data(e, NULL), "$body");
    voxgig_value* rtext = getpath2(explain, "result", "text");
    ok = got == e && voxgig_is_string(body) &&
      bytes_eq(voxgig_as_string(body), voxgig_string_len(body), text, strlen(text)) &&
      voxgig_is_string(rtext) &&
      bytes_eq(voxgig_as_string(rtext), voxgig_string_len(rtext), text, strlen(text));
    arrived_free(&a);
  }
  report(ok, label, err);
}


// ---- a bare stream given as the body ------------------------------------------

typedef struct {
  int pulled;
  int count;
  size_t size;
} Bare;

static voxgig_value* bare_next(void* ud, voxgig_value* arg) {
  Bare* b = (Bare*)ud;
  if (v_str_eq(arg, "cancel") || b->pulled >= b->count) return voxgig_new_undef();
  b->pulled++;
  char block[1024];
  memset(block, 'b', sizeof(block));
  return voxgig_new_string_n(block, b->size);
}

// A client the suite cannot build fails it, naming why.
static ProjectNameSDK* built(voxgig_value* opts) {
  PNError* err = NULL;
  ProjectNameSDK* sdk = projectname_sdk_new(at_path(opts), &err);
  if (NULL == sdk) {
    fprintf(stderr, "codec: no client: %s\n", NULL == err ? "" : err->msg);
    abort();
  }
  return sdk;
}

// A raw point's bare stream past limit.buffer is refused before any request,
// read no further; one within it is sent whole.
static void bare_stream_case(const char* ename, const char* op, voxgig_value* point,
                             const char* label) {
  char base[64];
  snprintf(base, sizeof(base), "http://127.0.0.1:%d", PORT);
  ProjectNameSDK* small = built(cmap(3, "base", v_str(base), "auth", cmap(1, "active", v_bool(false)),
    "limit", cmap(1, "buffer", v_num(1024))));
  Entity* e = sdk_entity(small, ename, NULL);
  e->vt->data(e, params(point));
  e->vt->matchv(e, params(point));
  Bare big = { 0, 64, 512 };
  voxgig_value* data = call_data(point);
  setp(data, "$body", vfn(bare_next, &big));
  PNError* err = NULL;
  send_with(e, op, data, NULL, 0, &err);
  bool ok = NULL != err && 0 == strcmp(err->code, "binary_too_large") &&
    NULL != strstr(err->msg, "binary_stream(") && big.pulled <= 4;

  serve("application/json", "{\"id\":\"p1\"}", 11);
  Bare fits = { 0, 1, 1024 };
  data = call_data(point);
  setp(data, "$body", vfn(bare_next, &fits));
  PNError* sent = NULL;
  send_with(e, op, data, NULL, 0, &sent);
  Arrived a = arrived();
  ok = ok && NULL == sent && 1024 == a.blen;
  char name[200];
  snprintf(name, sizeof(name), "%s refuses a bare stream past limit.buffer, read no further", label);
  report(ok, name, NULL == err ? sent : (ok ? NULL : err));
  arrived_free(&a);
}

// ---- the test feature's byte store, offline --------------------------------------

static ProjectNameSDK* offline(const char* ename, voxgig_value* point, voxgig_value* seeds) {
  voxgig_value* testopts = cmap(1, "entity", cmap(1, ename, cmap(1, "p1", params(point))));
  if (NULL != seeds) setp(testopts, "binary", seeds);
  return test_sdk(testopts, NULL);
}

static Entity* offline_entity(ProjectNameSDK* client, const char* ename, voxgig_value* point) {
  Entity* e = sdk_entity(client, ename, NULL);
  e->vt->data(e, params(point));
  e->vt->matchv(e, params(point));
  return e;
}

// A raw binary body that is no slot is the operation's own: in test mode it
// answers as declared, a record or text, and no bytes are kept.
static void plain_cases(const char* ename, voxgig_value* ops) {
  Entity* probe = sdk_entity(CLIENT, ename, NULL);
  if (NULL == probe || NULL != probe->vt->session) return;
  const char* writes[] = { "create", "update", "patch" };
  for (size_t w = 0; w < 3; w++) {
    voxgig_value* points = getp(getp(ops, writes[w]), "points");
    voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
    for (size_t i = 0; NULL != pl && i < pl->len; i++) {
      voxgig_value* point = pl->items[i];
      voxgig_value* rb = getp(point, "body");
      if (!raw_binary(rb) || NULL != slot_for(probe, point) ||
          NULL != transfer_header(ops, writes[w], point)) {
        continue;
      }
      char label[200];
      snprintf(label, sizeof(label), "%s.%s: a plain raw binary body answers a record offline", ename,
        writes[w]);
      ProjectNameSDK* client = offline(ename, point, NULL);
      Entity* e = sdk_entity(client, ename, NULL);
      if (0 != strcmp(writes[w], "create")) {
        e->vt->data(e, params(point));
        e->vt->matchv(e, params(point));
      }
      Bytes c = content(label);
      BinaryField src = { "$body", binary_bytes(c.data, c.len, NULL, str_of(rb, "media")) };
      PNError* err = NULL;
      Entity* got = send_with(e, writes[w], call_data(point), &src, 1, &err);
      voxgig_value* made = e->vt->data(e, NULL);
      char* record = voxgig_jsonify(made, NULL);
      voxgig_value* kept = getp(test_slots(client), ename);
      bool text = v_str_eq(getp(getp(point, "response"), "kind"), "raw");
      bool ok = NULL == err && got == e && (text || voxgig_is_string(getp(made, "id"))) &&
        NULL == strstr(record, "file:") && (!voxgig_is_map(kept) || 0 == voxgig_size(kept));
      report(ok, label, err);
      free(record);
      free(c.data);
    }
  }
}

static void store_cases(const char* ename, voxgig_value* ops) {
#if CODEC_HAS_HANDLE
  Entity* probe = sdk_entity(CLIENT, ename, NULL);
  voxgig_value* loads = getp(getp(ops, "load"), "points");
  voxgig_list* ll = voxgig_is_list(loads) ? voxgig_as_list(loads) : NULL;
  for (size_t i = 0; NULL != ll && i < ll->len; i++) {
    voxgig_value* point = ll->items[i];
    voxgig_value* rs = getp(point, "response");
    if (!is_slot(probe, "load", point) || NULL != transfer_header(ops, "load", point)) continue;
    const char* slot = action_of(point);
    const char* key = NULL == slot ? "$body" : slot;
    char label[200];
    snprintf(label, sizeof(label), "%s: slot \"%s\" never written answers 404, and a seeded one its "
      "bytes", ename, NULL == slot ? "" : slot);

    Entity* e = offline_entity(offline(ename, point, NULL), ename, point);
    BinaryHandle h = entity_binary(e, slot);
    PNError* missing = NULL;
    size_t len = 0;
    binary_handle_bytes(&h, NULL, NULL, &len, &missing);
    bool ok = NULL != missing && 404 == missing->status;

    Bytes seed = { NULL, 0 };
    bytes_add(&seed, "seed\0", 5);
    bytes_add(&seed, key, strlen(key));
    voxgig_value* seeds = cmap(1, ename, cmap(1, "p1", cmap(1, key,
      cmap(2, "data", voxgig_new_string_n(seed.data, seed.len), "type", v_str(str_of(rs, "media"))))));
    ProjectNameSDK* seeded = offline(ename, point, seeds);
    h = entity_binary(offline_entity(seeded, ename, point), slot);
    PNError* err = NULL;
    uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
    ok = ok && NULL != got && bytes_eq((const char*)got, len, seed.data, seed.len);
    voxgig_value* desc = getp(getp(getp(test_slots(seeded), ename), "p1"), key);
    ok = ok && 3 == voxgig_size(desc) && (size_t)to_int(getp(desc, "size")) == seed.len &&
      34 == strlen(get_str(desc, "etag"));
    report(ok, label, NULL == missing ? NULL : err);
    free(got);
    free(seed.data);
  }

  const char* writes[] = { "create", "update", "patch" };
  for (size_t w = 0; w < 3; w++) {
    voxgig_value* points = getp(getp(ops, writes[w]), "points");
    voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
    for (size_t i = 0; NULL != pl && i < pl->len; i++) {
      voxgig_value* point = pl->items[i];
      if (NULL != transfer_header(ops, writes[w], point)) continue;
      voxgig_value* rb = getp(point, "body");
      const char* slot = action_of(point);
      bool binary = false;
      bool raw = v_str_eq(getp(rb, "kind"), "raw") && get_bool(rb, "binary", &binary) && binary;
      voxgig_value* read = NULL;
      for (size_t j = 0; NULL != ll && j < ll->len && NULL == read; j++) {
        const char* rslot = action_of(ll->items[j]);
        bool same = (NULL == rslot && NULL == slot) ||
          (NULL != rslot && NULL != slot && 0 == strcmp(rslot, slot));
        bool rbin = false;
        if (same && get_bool(getp(ll->items[j], "response"), "binary", &rbin) && rbin &&
            NULL == transfer_header(ops, "load", ll->items[j])) {
          read = ll->items[j];
        }
      }
      if (raw && NULL != read && is_slot(probe, writes[w], point)) {
        char label[200];
        snprintf(label, sizeof(label), "%s.%s: slot \"%s\" round-trips offline, outside the record",
          ename, writes[w], NULL == slot ? "" : slot);
        ProjectNameSDK* client = offline(ename, point, NULL);
        Entity* e = offline_entity(client, ename, point);
        voxgig_value* both = params(read);
        voxgig_map* own = voxgig_as_map(params(point));
        for (size_t m = 0; m < own->len; m++) setp(both, own->entries[m].key, own->entries[m].value);
        e->vt->matchv(e, both);
        BinaryHandle h = entity_binary(e, slot);
        Bytes c = content(label);
        PNError* err = NULL;
        Entity* put = binary_handle_put(&h, binary_bytes(c.data, c.len, NULL, str_of(rb, "media")),
          NULL, NULL, &err);
        size_t len = 0;
        uint8_t* got = NULL == err ? binary_handle_bytes(&h, NULL, NULL, &len, &err) : NULL;
        char* record = voxgig_jsonify(e->vt->data(e, NULL), NULL);
        const char* key = NULL == slot ? "$body" : slot;
        voxgig_value* desc = getp(getp(getp(test_slots(client), ename), "p1"), key);
        bool ok = put == e && NULL != got && bytes_eq((const char*)got, len, c.data, c.len) &&
          NULL == strstr(record, "file:") && 3 == voxgig_size(desc) &&
          (size_t)to_int(getp(desc, "size")) == c.len;
        report(ok, label, err);
        free(got);
        free(c.data);
      }
      voxgig_value* fields = getp(rb, "fields");
      voxgig_list* fl = voxgig_is_list(fields) ? voxgig_as_list(fields) : NULL;
      for (size_t f = 0; 0 == w && v_str_eq(getp(rb, "kind"), "multipart") && NULL != fl &&
           f < fl->len; f++) {
        const char* name = str_of(fl->items[f], "name");
        bool fbin = false;
        bool readable = false;
        for (size_t j = 0; NULL != ll && j < ll->len; j++) {
          const char* rslot = action_of(ll->items[j]);
          readable = readable || (NULL != rslot && 0 == strcmp(rslot, name) &&
            NULL == transfer_header(ops, "load", ll->items[j]));
        }
        if (!get_bool(fl->items[f], "binary", &fbin) || !fbin || !readable) continue;
        char label[200];
        snprintf(label, sizeof(label), "%s.create: multipart field \"%s\" fills its slot offline",
          ename, name);
        ProjectNameSDK* client = test_sdk(cmap(1, "entity", cmap(1, ename, v_map())), NULL);
        Entity* e = sdk_entity(client, ename, NULL);
        Bytes c = content(label);
        BinaryField src = { name, binary_bytes(c.data, c.len, NULL, get_str(fl->items[f], "media")) };
        PNError* err = NULL;
        entity_create_with(e, call_data(point), &src, 1, NULL, &err);
        voxgig_value* made = e->vt->data(e, NULL);
        char* record = voxgig_jsonify(made, NULL);
        bool ok = NULL == err && NULL == strstr(record, "file:");
        voxgig_value* rpoint = NULL;
        for (size_t j = 0; NULL != ll && j < ll->len; j++) {
          const char* rslot = action_of(ll->items[j]);
          if (NULL != rslot && 0 == strcmp(rslot, name)) rpoint = ll->items[j];
        }
        voxgig_value* match = params(rpoint);
        voxgig_map* mm = voxgig_as_map(match);
        for (size_t k = 0; k < mm->len; k++) {
          voxgig_value* v = getp(made, mm->entries[k].key);
          setp(match, mm->entries[k].key, v_is_noval(v) ? getp(made, "id") : v);
        }
        e->vt->matchv(e, match);
        BinaryHandle h = entity_binary(e, name);
        size_t len = 0;
        uint8_t* got = NULL == err ? binary_handle_bytes(&h, NULL, NULL, &len, &err) : NULL;
        ok = ok && NULL != got && bytes_eq((const char*)got, len, c.data, c.len);
        report(ok, label, err);
        free(got);
        free(c.data);
      }
    }
  }
#else
  (void)ename;
  (void)ops;
#endif
}


// ---- the core read: the binary feature off, a scripted system.fetch --------------

typedef struct {
  const char* type;
  const char* coding;
  const char* length;
  int status;
  const char* body;
  size_t len;
  size_t fail_at;
  size_t at;
  char asked[64];
} CoreAnswer;

static CoreAnswer CORE;

static voxgig_value* core_next(void* ud, voxgig_value* arg) {
  (void)ud;
  if (v_str_eq(arg, "cancel")) return voxgig_new_undef();
  if (CORE.fail_at <= CORE.at) return cmap(1, "error", v_str("ECONNRESET socket hang up"));
  if (CORE.len <= CORE.at) return voxgig_new_undef();
  size_t n = CORE.len - CORE.at;
  if (CORE.fail_at < CORE.at + n) n = CORE.fail_at - CORE.at;
  voxgig_value* out = voxgig_new_string_n(CORE.body + CORE.at, n);
  CORE.at += n;
  return out;
}

static voxgig_value* core_fetch(void* ud, voxgig_value* args) {
  (void)ud;
  voxgig_value* def = voxgig_as_list(args)->items[1];
  snprintf(CORE.asked, sizeof(CORE.asked), "%s", response_header(getp(def, "headers"),
    "accept-encoding"));
  voxgig_value* h = cmap(1, "content-type", v_str(CORE.type));
  if (NULL != CORE.coding) setp(h, "content-encoding", v_str(CORE.coding));
  if (NULL != CORE.length) setp(h, "content-length", v_str(CORE.length));
  CORE.at = 0;
  int status = 0 == CORE.status ? 200 : CORE.status;
  const char* text = 200 == status ? "OK" : "Partial Content";
  return cmap(5, "status", v_num(status), "statusText", v_str(text), "headers", h,
    "json", json_thunk(voxgig_new_undef()), "stream", vfn(core_next, NULL));
}

static void core_case(const char* ename, voxgig_value* point, const char* label,
                      const char* code, const char* says) {
#if CODEC_HAS_HANDLE
  ProjectNameSDK* sdk = built(cmap(4, "base", v_str("http://api.test"), "auth", cmap(1, "active", v_bool(false)),
    "feature", cmap(1, "binary", cmap(1, "active", v_bool(false))),
    "system", cmap(1, "fetch", vfn(core_fetch, NULL))));
  Entity* e = sdk_entity(sdk, ename, NULL);
  e->vt->data(e, params(point));
  e->vt->matchv(e, params(point));
  BinaryHandle h = entity_binary(e, action_of(point));
  PNError* err = NULL;
  size_t len = 0;
  uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
  bool ok;
  if (NULL == code) {
    ok = NULL == err && len == CORE.len && 0 == memcmp(got, CORE.body, len) &&
      0 == strcmp(CORE.asked, "identity");
  } else {
    ok = NULL != err && 0 == strcmp(err->code, code) && NULL != strstr(err->msg, says) &&
      NULL == strstr(err->msg, "ECONNRESET");
  }
  free(got);
  report(ok, label, err);
#else
  (void)ename; (void)point; (void)label; (void)code; (void)says;
#endif
}

static void core_cases(const char* ename, voxgig_value* point, const char* base) {
  const char* media = str_of(getp(point, "response"), "media");
  char label[240];
  memset(&CORE, 0, sizeof(CORE));
  CORE.type = media;
  CORE.body = "core-read-bytes";
  CORE.len = 15;
  CORE.fail_at = SIZE_MAX;
  CORE.coding = "identity, IDENTITY";
  snprintf(label, sizeof(label), "%s: the core read asks for identity, and takes it listed twice", base);
  core_case(ename, point, label, NULL, NULL);
  CORE.coding = NULL;
  CORE.status = 206;
  snprintf(label, sizeof(label), "%s: the core read takes a 200 and nothing else", base);
  core_case(ename, point, label, "request_status", "request: 206: Partial Content");
  CORE.status = 0;
  CORE.coding = "gzip";
  snprintf(label, sizeof(label), "%s: the core read refuses a coded answer", base);
  core_case(ename, point, label, "binary_type_unexpected", "content-encoding gzip");
  CORE.coding = NULL;
  CORE.type = "text/html";
  snprintf(label, sizeof(label), "%s: the core read refuses an undeclared type", base);
  core_case(ename, point, label, "binary_type_unexpected", "text/html");
  CORE.type = media;
  static char hundred[100];
  memset(hundred, 'h', sizeof(hundred));
  CORE.body = hundred;
  CORE.len = 100;
  CORE.length = "200";
  snprintf(label, sizeof(label), "%s: the core read refuses a body short of its length", base);
  core_case(ename, point, label, "binary_truncated", "100 of the 200 bytes");
  CORE.length = NULL;
  CORE.fail_at = 40;
  snprintf(label, sizeof(label), "%s: the core read fails a broken body as truncated", base);
  core_case(ename, point, label, "binary_truncated", "stopped after 40 bytes");
}

// ---- other origins, through the client's own handle ---------------------------------

#define ORIGIN_SECRET "ORIGIN-SECRET-w2e3r4t5"
#define CAPABILITY "CAPSIG-q1w2e3r4t5"

static int OTHER_PORT = 0;

// RFC 4648 base64 into a NUL-terminated malloc'd string; other bytes are skipped.
static char* unbase64(const char* in) {
  static const char A[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  char* out = (char*)malloc(strlen(in) + 1);
  size_t n = 0;
  unsigned acc = 0;
  int bits = 0;
  for (const char* c = in; '\0' != *c; c++) {
    const char* at = strchr(A, *c);
    if (NULL == at) continue;
    acc = ((acc << 6) | (unsigned)(at - A)) & 0xFFFFu;
    bits += 6;
    if (8 <= bits) {
      bits -= 8;
      out[n++] = (char)((acc >> bits) & 0xFFu);
    }
  }
  out[n] = '\0';
  return out;
}

// The credential where a listener may see it: where this API's own auth puts
// it (a header, a Basic pair, a cookie, the query), or in the header these
// cases set, which is all an API declaring no auth carries.
static bool carries(const char* req, size_t hlen) {
  char* head = (char*)malloc(hlen + 1);
  memcpy(head, req, hlen);
  head[hlen] = '\0';
  bool found = NULL != strstr(head, ORIGIN_SECRET);
  char* auth = header_of(head, hlen, "authorization");
  if (!found && 0 == ascii_ncasecmp(auth, "basic ", 6)) {
    char* pair = unbase64(auth + 6);
    found = NULL != strstr(pair, ORIGIN_SECRET);
    free(pair);
  }
  free(auth);
  free(head);
  return found;
}

// One origin in a child, until it is killed: each request it reads is a
// line on the pipe (where, method, whether the credential reached it); the
// API redirects to the other origin, which answers.
static pid_t origin(int fd, const char* where, int out) {
  fflush(NULL);
  pid_t pid = fork();
  if (0 != pid) return pid;
  alarm(20);
  for (;;) {
    int c = accept(fd, NULL, NULL);
    if (c < 0) continue;
    Bytes req = { NULL, 0 };
    char chunk[4096];
    const char* end = NULL;
    while (NULL == (end = head_end(&req))) {
      ssize_t r = read(c, chunk, sizeof(chunk));
      if (r <= 0) break;
      bytes_add(&req, chunk, (size_t)r);
    }
    if (NULL == end) {
      close(c);
      continue;
    }
    size_t hlen = (size_t)(end - req.data) + 4;
    char* cl = header_of(req.data, hlen, "content-length");
    size_t want = hlen + (size_t)strtoul(cl, NULL, 10);
    while (req.len < want) {
      ssize_t r = read(c, chunk, sizeof(chunk));
      if (r <= 0) break;
      bytes_add(&req, chunk, (size_t)r);
    }
    char method[16] = "";
    sscanf(req.data, "%15s", method);
    char line[128];
    snprintf(line, sizeof(line), "%s %s %d\n", where, method, carries(req.data, hlen));
    write_all(out, line, strlen(line));
    char head[512];
    if (0 == strcmp(where, "other")) {
      char* type = header_of(req.data, hlen, "x-want");
      const char* body = 0 == strcmp(method, "GET") ? "FAR-BYTES" : "{}";
      snprintf(head, sizeof(head), "HTTP/1.1 200 OK\r\nContent-Type: %s\r\nContent-Length: %lu\r\n"
        "Connection: close\r\n\r\n%s", '\0' == type[0] ? "application/octet-stream" : type,
        (unsigned long)strlen(body), body);
    } else {
      snprintf(head, sizeof(head), "HTTP/1.1 %s\r\nLocation: http://localhost:%d/far?sig=" CAPABILITY
        "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        0 == strcmp(method, "GET") ? "302 Found" : "307 Temporary Redirect", OTHER_PORT);
    }
    write_all(c, head, strlen(head));
    close(c);
    free(req.data);
  }
}

static int REFUSED = 0;
static int FOLLOWED = 0;
static int LEAKED = 0;
static int ORIGIN_CASES = 0;
static int ORIGIN_READS = 0;
static int ORIGIN_WRITES = 0;

static void origins_case(int apifd, const char* ename, voxgig_value* point, bool download,
                         const char* label) {
#if CODEC_HAS_HANDLE
  int fds[2];
  if (0 != pipe(fds)) abort();
  int otherfd = listen_loopback(&OTHER_PORT);
  pid_t api = origin(apifd, "api", fds[1]);
  pid_t other = origin(otherfd, "other", fds[1]);
  close(fds[1]);
  close(otherfd);

  char base[64];
  struct sockaddr_in addr;
  socklen_t alen = sizeof(addr);
  getsockname(apifd, (struct sockaddr*)&addr, &alen);
  snprintf(base, sizeof(base), "http://127.0.0.1:%d", ntohs(addr.sin_port));
  const char* want = download ? str_of(getp(point, "response"), "media") : "application/json";
  ProjectNameSDK* client = built(fh_signed(with_credential(cmap(3, "base", v_str(base),
    "clean", cmap(1, "values", clist(1, v_str(ORIGIN_SECRET))),
    "headers", cmap(2, "authorization", v_str("Bearer " ORIGIN_SECRET), "x-want", v_str(want))),
    ORIGIN_SECRET, ORIGIN_SECRET, NULL)));
  Entity* e = sdk_entity(client, ename, NULL);
  e->vt->data(e, params(point));
  e->vt->matchv(e, params(point));
  BinaryHandle h = entity_binary(e, action_of(point));
  voxgig_value* explain = v_map();
  voxgig_value* ctrl = cmap(1, "explain", explain);
  PNError* err = NULL;
  bool ok = false;
  size_t len = 0;
  uint8_t* got = NULL;
  if (download) {
    got = binary_handle_bytes(&h, NULL, ctrl, &len, &err);
    ok = NULL != got && bytes_eq((const char*)got, len, "FAR-BYTES", 9);
  } else {
    binary_handle_put(&h, binary_bytes("UP", 2, NULL, str_of(getp(point, "body"), "media")), NULL,
      ctrl, &err);
    char* shown = voxgig_jsonify(explain, NULL);
    ok = NULL != err && 0 == strcmp(err->code, "binary_redirect_refused") &&
      0 < voxgig_size(explain) && NULL == strstr(shown, CAPABILITY) &&
      NULL == strstr(err->msg, CAPABILITY);
    free(shown);
  }
  kill(api, SIGKILL);
  kill(other, SIGKILL);
  waitpid(api, NULL, 0);
  waitpid(other, NULL, 0);
  Bytes seen = { NULL, 0 };
  char chunk[512];
  ssize_t r;
  while (0 < (r = read(fds[0], chunk, sizeof(chunk)))) bytes_add(&seen, chunk, (size_t)r);
  close(fds[0]);
  const char* lines = NULL == seen.data ? "" : seen.data;
  if (NULL != strstr(lines, "other GET 1") || NULL != strstr(lines, "other PUT 1") ||
      NULL != strstr(lines, "other POST 1") || NULL != strstr(lines, "other PATCH 1")) {
    LEAKED++;
  }
  bool api_cred = false;
  for (const char* l = lines; '\0' != *l; l = strchr(l, '\n') + 1) {
    const char* nl = strchr(l, '\n');
    if (NULL == nl) break;
    if (0 == strncmp(l, "api ", 4) && 2 <= nl - l && 0 == strncmp(nl - 2, " 1", 2)) api_cred = true;
  }
  if (download) {
    ok = ok && api_cred && NULL != strstr(lines, "other GET");
    if (ok) FOLLOWED++;
  } else {
    ok = ok && NULL == strstr(lines, "other ");
    if (ok) REFUSED++;
  }
  report(ok && 0 == LEAKED, label, err);
  free(got);
  free(seen.data);
#else
  (void)apifd; (void)ename; (void)point; (void)download; (void)label;
#endif
}

static int key_cmp(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

static const char** sorted_keys(voxgig_value* map, size_t* n) {
  *n = voxgig_is_map(map) ? voxgig_as_map(map)->len : 0;
  const char** keys = (const char**)malloc((*n + 1) * sizeof(char*));
  for (size_t i = 0; i < *n; i++) keys[i] = voxgig_as_map(map)->entries[i].key;
  qsort(keys, *n, sizeof(char*), key_cmp);
  return keys;
}

// Checks that a case ran for every endpoint the suite can drive. Of those whose body or
// answer is no JSON it sends the body of a write and reads the answer of a load; an SDK with
// none of these says so.
static void drives_every_point(voxgig_value* entities, const char** enames, size_t ne) {
  Bytes coded = { NULL, 0 };
  Bytes missed = { NULL, 0 };
  bool driven = false;
  for (size_t i = 0; i < ne; i++) {
    voxgig_value* ops = getp(getp(entities, enames[i]), "op");
    size_t no = 0;
    const char** onames = sorted_keys(ops, &no);
    for (size_t j = 0; j < no; j++) {
      voxgig_value* points = getp(getp(ops, onames[j]), "points");
      voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
      for (size_t k = 0; NULL != pl && k < pl->len; k++) {
        bool sends = is_coded(getp(pl->items[k], "body"));
        bool answers = is_coded(getp(pl->items[k], "response"));
        if (!sends && !answers) continue;
        char label[160];
        label_of(label, sizeof(label), enames[i], onames[j], pl->items[k]);
        bytes_add(&coded, 0 < coded.len ? ", " : "", 0 < coded.len ? 2 : 0);
        bytes_add(&coded, label, strlen(label));
        if (!(sends && is_write(onames[j])) && !(answers && 0 == strcmp(onames[j], "load"))) continue;
        driven = true;
        if (!v_is_noval(getp(REACHED, label))) continue;
        bytes_add(&missed, 0 < missed.len ? ", " : "", 0 < missed.len ? 2 : 0);
        bytes_add(&missed, label, strlen(label));
      }
    }
    free(onames);
  }
  CHECK(0 < coded.len, "this SDK has a point to drive");
  if (0 < missed.len) fprintf(stderr, "codec: no case drives %.*s\n", (int)missed.len, missed.data);
  CHECK(0 == missed.len, "a case drives every point the suite can drive");
  if (0 < coded.len && !driven) {
    printf("codec: skipped, the suite sends what a write sends and reads what a load reads, "
      "so it drives none of %.*s\n", (int)coded.len, coded.data);
  }
  free(coded.data);
  free(missed.data);
}

int main(void) {
  signal(SIGPIPE, SIG_IGN);
  REACHED = v_map();
  LISTEN = listen_loopback(&PORT);
  CHECK(0 <= LISTEN, "a loopback listener");

  char base[64];
  snprintf(base, sizeof(base), "http://127.0.0.1:%d", PORT);
  PNError* cerr = NULL;
  CLIENT = projectname_sdk_new(at_path(cmap(2, "base", v_str(base), "auth", cmap(1, "active", v_bool(false)))), &cerr);
  CHECK(NULL != CLIENT, "a live client");

  voxgig_value* entities = getp(shared_config(), "entity");
  size_t ne = 0;
  const char** enames = sorted_keys(entities, &ne);
  for (size_t i = 0; NULL != CLIENT && i < ne; i++) {
    const char* ename = enames[i];
    Entity* probe = sdk_entity(CLIENT, ename, NULL);
    if (NULL == probe) continue;
    bool session = NULL != probe->vt->session;
    voxgig_value* ops = getp(getp(entities, ename), "op");
    size_t no = 0;
    const char** onames = sorted_keys(ops, &no);
    for (size_t j = 0; j < no; j++) {
      const char* op = onames[j];
      bool writes = is_write(op);
      voxgig_value* points = getp(getp(ops, op), "points");
      voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
      for (size_t k = 0; NULL != pl && k < pl->len; k++) {
        voxgig_value* point = pl->items[k];
        char label[160];
        label_of(label, sizeof(label), ename, op, point);
        const char* rbk = str_of(getp(point, "body"), "kind");
        const char* header = transfer_header(ops, op, point);
        if (NULL != header) {
          if (is_coded(getp(point, "body")) || is_coded(getp(point, "response"))) {
            setp(REACHED, label, v_bool(true));
            printf("codec: %s left out, its endpoint requires %s\n", label, header);
          }
          continue;
        }
        int before = RAN;
        if (writes && (0 == strcmp(rbk, "form") || 0 == strcmp(rbk, "multipart"))) {
          encoded_case(ename, op, point, label);
        }
        bool slot = is_slot(probe, op, point);
        // On a session entity a raw write that is no slot is the session's
        // append, its driver's, but a bare stream sent through its operation
        // is refused past limit.buffer as any raw body is.
        if (writes && 0 == strcmp(rbk, "raw")) {
          if (!session || slot) raw_send_case(ename, op, point, label);
          bare_stream_case(ename, op, point, label);
        }
        if (0 == strcmp(op, "load") && (!session || slot) &&
            v_str_eq(getp(getp(point, "response"), "kind"), "raw")) {
          raw_read_case(ename, point, label);
          if (slot) core_cases(ename, point, label);
        }
        if (before < RAN) setp(REACHED, label, v_bool(true));
      }
    }
    free(onames);
    store_cases(ename, ops);
    plain_cases(ename, ops);
  }

  // A slot's transfer redirected to another origin (localhost): a download
  // follows bare of every credential, an upload is refused, and the
  // Location's query never reaches a diagnostic. A record never holds a
  // source here by construction: a source is a typed argument, never a value.
  int apiport = 0;
  int apifd = listen_loopback(&apiport);
  for (size_t i = 0; NULL != CLIENT && i < ne; i++) {
    const char* ename = enames[i];
    Entity* probe = sdk_entity(CLIENT, ename, NULL);
    if (NULL == probe) continue;
    voxgig_value* ops = getp(getp(entities, ename), "op");
    size_t no = 0;
    const char** onames = sorted_keys(ops, &no);
    for (size_t j = 0; j < no; j++) {
      const char* op = onames[j];
      bool load = 0 == strcmp(op, "load");
      voxgig_value* points = getp(getp(ops, op), "points");
      voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
      for (size_t k = 0; NULL != pl && k < pl->len; k++) {
        voxgig_value* point = pl->items[k];
        if (load || 0 == strcmp(op, "update") || 0 == strcmp(op, "patch") || 0 == strcmp(op, "create")) {
          if (is_slot(probe, op, point) && NULL == transfer_header(ops, op, point)) {
            const char* action = action_of(point);
            char label[200];
            snprintf(label, sizeof(label), "%s.%s%s%s: %s", ename, op, NULL == action ? "" : ":",
              NULL == action ? "" : action, load ? "a download follows to another origin, bare"
              : "an upload never follows to another origin");
            ORIGIN_CASES++;
            if (load) ORIGIN_READS++;
            else ORIGIN_WRITES++;
            origins_case(apifd, ename, point, load, label);
          }
        }
      }
    }
    free(onames);
  }
  close(apifd);
  // An SDK that declares no binary slot has no transfer to redirect.
  if (0 < ORIGIN_CASES) {
    if (0 == ORIGIN_READS || 0 == ORIGIN_WRITES) {
      printf("binary: origins has %s\n", 0 == ORIGIN_READS ? "no read slot to follow" : "no write slot to refuse");
    }
    printf("binary: origins refused %d redirect(s), followed %d, leaked %d credential(s)\n",
      REFUSED, FOLLOWED, LEAKED);
  } else {
    printf("binary: origins skipped, this SDK declares no binary slot\n");
    printf("binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)\n");
  }

  printf("codec: ran %d case(s), %d failed\n", RAN, FAILED);
  drives_every_point(entities, enames, ne);
  free(enames);
  CHECK(0 == FAILED, "every case passes");
  TEST_SUMMARY("codec_test");
}

#endif
