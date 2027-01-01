// An upload session's driver (mirrors BinarySession.ts): send() is a loop
// over the entity's own operations, reading the offset and appending from it
// in chunks, each one run of the pipeline; the dialect's plugin says what
// goes on the wire. It reaches the feature only through BinarySessionHost.
//
// The record of a session lives on its entity instance (EntityVT
// session_state), as C has no weak map, and is freed with it.

#include "scope.h"
#include "BinaryFeature.h"
#include "ascii.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHUNK 8388608
#define ATTEMPTS 5
#define PROGRESS_INTERVAL 100
// The least a server may hold an append to while more than that is left.
#define APPEND_FLOOR 1024
#define READ_CHUNK 65536

struct BinarySessionState {
  char* location;
  char* origin;
  int64_t size;   // -1: not known
  int64_t offset; // -1: none yet
  char* sha256;
  bool resumed;
  int refused;    // 0: not refused
};

static Context* ctx_of(Entity* e) {
  return e->vt->client(e)->rootctx;
}

static BinarySessionState* state_of(Entity* e) {
  BinarySessionState** slot = e->vt->session_state(e);
  if (NULL == *slot) {
    *slot = (BinarySessionState*)calloc(1, sizeof(BinarySessionState));
    (*slot)->size = -1;
    (*slot)->offset = -1;
  }
  return *slot;
}

void binary_session_forget(Entity* e) {
  BinarySessionState** slot = NULL == e->vt->session_state ? NULL : e->vt->session_state(e);
  BinarySessionState* state = NULL == slot ? NULL : *slot;
  if (NULL == state) return;
  *slot = NULL;
  free(state->location);
  free(state->origin);
  free(state->sha256);
  free(state);
}

static void set_text(char** at, const char* value) {
  free(*at);
  *at = NULL == value ? NULL : strdup(value);
}

// A whole number at least 0 in a record.
static bool whole(voxgig_value* v, int64_t* out) {
  if (voxgig_is_int(v)) *out = voxgig_as_int(v);
  else if (voxgig_is_double(v) && voxgig_as_double(v) == (double)(int64_t)voxgig_as_double(v) &&
           voxgig_as_double(v) < 9223372036854775807.0) {
    *out = (int64_t)voxgig_as_double(v);
  } else return false;
  return 0 <= *out;
}

// ---- errors -------------------------------------------------------------------

static PNError* gone(Context* ctx, int status) {
  char msg[160];
  snprintf(msg, sizeof(msg), "The upload session is gone (HTTP %d): it expired or was abandoned; "
    "open a new one.", status);
  PNError* err = context_make_error(ctx, "binary_session_expired", msg);
  err->status = status;
  return err;
}

static PNError* conflict(Context* ctx, const char* why) {
  char msg[256];
  snprintf(msg, sizeof(msg), "The session %s.", why);
  PNError* err = context_make_error(ctx, "binary_session_conflict", msg);
  err->status = 409;
  return err;
}

static PNError* unfit(Context* ctx) {
  return conflict(ctx, "answered an offset or a length that does not fit a safe integer");
}

static PNError* spent(Context* ctx) {
  return context_make_error(ctx, "binary_source_spent", "A stream source is read once: an append "
    "that failed after its bytes left cannot be sent again. Send a source that can be read again "
    "(bytes or a file) to resume.");
}

static PNError* invalid(Context* ctx, const char* why) {
  char msg[160];
  snprintf(msg, sizeof(msg), "The resume token %s.", why);
  return context_make_error(ctx, "binary_resume_invalid", msg);
}

static bool code_is(PNError* err, const char* code) {
  return NULL != err && NULL != err->code && 0 == strcmp(err->code, code);
}

// ---- origins --------------------------------------------------------------------

static size_t listed(voxgig_value* val) { return voxgig_is_list(val) ? voxgig_as_list(val)->len : 0; }

// The URL is on an origin the entity's operations go to: the client's base, or
// a server that one of them declares.
static bool own_origin(Context* ctx, const char* entity, const char* url) {
  voxgig_value* origins = v_list();
  voxgig_value* ops = getp(getp(getp(ctx->config, "entity"), entity), "op");
  for (size_t i = 0; voxgig_is_map(ops) && i < voxgig_as_map(ops)->len; i++) {
    voxgig_value* points = getp(voxgig_as_map(ops)->entries[i].value, "points");
    for (size_t p = 0; p < listed(points); p++) {
      voxgig_value* servers = getp(voxgig_as_list(points)->items[p], "servers");
      for (size_t s = 0; s < listed(servers); s++) {
        voxgig_value* filled = server_url(ctx, voxgig_as_list(servers)->items[s]);
        voxgig_list_push(voxgig_as_list(origins), getp(filled, "url"));
      }
    }
  }
  return api_origin(ctx, url, cmap(1, "origins", origins));
}

// The API's own origin, or a host the hosts option names.
static bool reachable(Context* ctx, bool own, const char* url) {
  return own || transfer_host_listed(ctx, url);
}

static bool http_url(const char* url) {
  char origin[300];
  return (0 == ascii_ncasecmp(url, "http://", 7) || 0 == ascii_ncasecmp(url, "https://", 8)) &&
    transfer_origin(url, origin, sizeof(origin));
}

static bool has_userinfo(const char* url) {
  const char* sep = strstr(url, "://");
  if (NULL == sep) return false;
  const char* auth = sep + 3;
  size_t alen = strcspn(auth, "/?#");
  return NULL != memchr(auth, '@', alen);
}

static void capability(Context* ctx, const char* url, const char* match) {
  if (NULL != url) transfer_capability_forms(ctx, url, clean_add_util);
  voxgig_value* m = NULL == match ? NULL : binary_json_scan(match, strlen(match));
  if (!voxgig_is_map(m)) return;
  voxgig_map* mm = voxgig_as_map(m);
  for (size_t i = 0; i < mm->len; i++) {
    if (voxgig_is_string(mm->entries[i].value)) {
      clean_add_util(ctx, voxgig_as_string(mm->entries[i].value));
    }
  }
}

// ---- the running digest ---------------------------------------------------------

static void sha_drop(Sha2* h) {
  uint8_t out[64];
  if (NULL != h) sha2_finish(h, out);
}

static char* sha_digest(const Sha2* h) {
  uint8_t out[64];
  size_t n = sha2_finish(sha2_copy(h), out);
  return base64_encode(out, n);
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
typedef struct {
  Sha2* base;
  Sha2* run;
  int64_t at;
  int64_t run_at;
} Prefix;

static Prefix* prefix_new(void) {
  Prefix* p = (Prefix*)calloc(1, sizeof(Prefix));
  p->base = sha2_new("sha-256");
  p->run = sha2_copy(p->base);
  return p;
}

static void prefix_free(Prefix* p) {
  if (NULL == p) return;
  sha_drop(p->base);
  sha_drop(p->run);
  free(p);
}

static void prefix_feed(Prefix* p, int64_t at, const uint8_t* chunk, size_t len) {
  if (NULL != p && at <= p->run_at && p->run_at < at + (int64_t)len) {
    sha2_update(p->run, chunk + (p->run_at - at), (size_t)(at + (int64_t)len - p->run_at));
    p->run_at = at + (int64_t)len;
  }
}

// ---- the source, from an offset ---------------------------------------------------

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails.
typedef struct {
  BinarySource src;
  Prefix* prefix;
  bool started;
  int64_t at;
  bool failed;
} Cursor;

static bool replayable(const Cursor* c) {
  BinaryReader* r = c->src.reader;
  return NULL == r || (r->replayable && NULL != r->start_at);
}

static int64_t source_size(const Cursor* c) {
  return NULL == c->src.reader ? (int64_t)c->src.len : c->src.reader->size;
}

// A source that can be read again, read from `from` until `until`, into each.
static PNError* read_span(Cursor* c, Context* ctx, int64_t from, int64_t until,
                          void (*each)(void* user, const uint8_t* chunk, size_t len), void* user) {
  BinaryReader* r = c->src.reader;
  if (NULL == r) {
    if (from < until && until <= (int64_t)c->src.len) {
      each(user, c->src.data + from, (size_t)(until - from));
    }
    return NULL;
  }
  PNError* err = r->start_at(r, ctx, from);
  uint8_t* buf = (uint8_t*)malloc(READ_CHUNK);
  for (int64_t left = until - from; NULL == err && 0 < left;) {
    size_t got = r->read(r, ctx, buf, (size_t)(left < READ_CHUNK ? left : READ_CHUNK), &err);
    if (NULL != err || 0 == got) break;
    each(user, buf, got);
    left -= (int64_t)got;
  }
  free(buf);
  r->close(r);
  return err;
}

typedef struct {
  Sha2* run;
  int64_t* run_at;
} Hashing;

static void hash_each(void* user, const uint8_t* chunk, size_t len) {
  Hashing* h = (Hashing*)user;
  sha2_update(h->run, chunk, len);
  *h->run_at += (int64_t)len;
}

// The digest moves to a stated offset: false when the bytes up to it cannot
// be read again.
static bool prefix_settle(Prefix* p, Cursor* c, Context* ctx, int64_t offset, PNError** err) {
  *err = NULL;
  if (offset != p->run_at) {
    if (!replayable(c)) return false;
    int64_t from = offset < p->at ? 0 : p->at;
    sha_drop(p->run);
    p->run = 0 == from ? sha2_new("sha-256") : sha2_copy(p->base);
    p->run_at = from;
    Hashing h = { p->run, &p->run_at };
    *err = read_span(c, ctx, from, offset, hash_each, &h);
    if (NULL != *err || offset != p->run_at) return false;
  }
  sha_drop(p->base);
  p->base = sha2_copy(p->run);
  p->at = offset;
  return true;
}

// One append's share of a source, as a reader the body plan reads.
typedef struct {
  BinaryReader base;
  Cursor* cursor;
  int64_t start;
  int64_t length;
  int64_t pos;
} Slice;

static PNError* slice_start(BinaryReader* r, Context* ctx) {
  Slice* s = (Slice*)r;
  Cursor* c = s->cursor;
  BinaryReader* src = c->src.reader;
  s->pos = s->start;
  if (NULL == src) return NULL;
  if (replayable(c)) return src->start_at(src, ctx, s->start);
  if (c->failed || (c->started && s->start != c->at)) return spent(ctx);
  if (!c->started) {
    c->started = true;
    PNError* err = src->start(src, ctx);
    if (NULL != err) return err;
    c->at = 0;
    uint8_t buf[4096];
    while (NULL == err && c->at < s->start) {
      int64_t want = s->start - c->at;
      size_t got = src->read(src, ctx, buf, (size_t)(want < 4096 ? want : 4096), &err);
      if (NULL == err && 0 == got) break;
      c->at += (int64_t)got;
    }
    if (NULL != err) return err;
  }
  return NULL;
}

static size_t slice_read(BinaryReader* r, Context* ctx, uint8_t* buf, size_t n, PNError** err) {
  Slice* s = (Slice*)r;
  Cursor* c = s->cursor;
  *err = NULL;
  int64_t left = s->start + s->length - s->pos;
  if (0 == n || left <= 0) return 0;
  size_t want = (int64_t)n < left ? n : (size_t)left;
  size_t got = 0;
  BinaryReader* src = c->src.reader;
  if (NULL == src) {
    if ((int64_t)c->src.len < s->pos + (int64_t)want) want = (size_t)((int64_t)c->src.len - s->pos);
    memcpy(buf, c->src.data + s->pos, want);
    got = want;
  } else {
    got = src->read(src, ctx, buf, want, err);
    if (NULL != *err) return 0;
  }
  if (0 == got) {
    char msg[160];
    snprintf(msg, sizeof(msg), "The source ended %lld bytes before the size the session was given.",
      (long long)left);
    *err = context_make_error(ctx, "binary_source_refused", msg);
    return 0;
  }
  prefix_feed(c->prefix, s->pos, buf, got);
  s->pos += (int64_t)got;
  if (!replayable(c)) c->at += (int64_t)got;
  return got;
}

static void slice_close(BinaryReader* r) {
  Slice* s = (Slice*)r;
  if (NULL != s->cursor->src.reader && replayable(s->cursor)) {
    s->cursor->src.reader->close(s->cursor->src.reader);
  }
}

static void slice_destroy(BinaryReader* r) {
  free(r);
}

static Slice* slice_new(Cursor* c, int64_t start, int64_t length) {
  Slice* s = (Slice*)calloc(1, sizeof(Slice));
  s->base.kind = "bytes";
  s->base.size = length;
  s->base.replayable = replayable(c);
  s->base.start = slice_start;
  s->base.read = slice_read;
  s->base.close = slice_close;
  s->base.destroy = slice_destroy;
  s->cursor = c;
  s->start = start;
  s->length = length;
  return s;
}

// No append reads a source that declares no bytes: what it gives is seen here.
static PNError* cursor_check_empty(Cursor* c, Context* ctx) {
  BinaryReader* r = c->src.reader;
  if (NULL == r || 0 != r->size) return NULL;
  c->started = true;
  PNError* err = r->start(r, ctx);
  uint8_t one;
  if (NULL == err) r->read(r, ctx, &one, 1, &err);
  if (replayable(c)) r->close(r);
  return err;
}

// The caller's source is let go: a file closed, a stream spent.
static void cursor_release(Cursor* c) {
  c->failed = true;
  BinaryReader* r = c->src.reader;
  if (NULL != r) {
    r->close(r);
    if (!r->replayable) r->spent = true;
  }
  prefix_free(c->prefix);
  c->prefix = NULL;
}

// ---- one run of the entity's own operation ----------------------------------------

static void run_named(Entity* e, const char* op, BinaryField* body, voxgig_value* ctrl,
                      PNError** err) {
  voxgig_value* data = voxgig_new_map();
  size_t n = NULL == body ? 0 : 1;
  PNError* failed = NULL;
  if (0 == strcmp(op, "load")) e->vt->load(e, data, ctrl, &failed);
  else if (0 == strcmp(op, "update")) entity_update_with(e, data, body, n, ctrl, &failed);
  else if (0 == strcmp(op, "patch")) entity_patch_with(e, data, body, n, ctrl, &failed);
  else if (0 == strcmp(op, "create")) entity_create_with(e, data, body, n, ctrl, &failed);
  else if (0 == strcmp(op, "remove")) e->vt->remove(e, data, ctrl, &failed);
  else failed = unsupported_op(op, e->vt->get_name(e));
  *err = pn_error_own(failed);
}

// The caller's ctrl, copied without its progress, with the transfer record.
static voxgig_value* run_ctrl(voxgig_value* ctrl, BinaryTransfer* t) {
  voxgig_value* out = voxgig_new_map();
  if (voxgig_is_map(ctrl)) {
    voxgig_map* m = voxgig_as_map(ctrl);
    for (size_t i = 0; i < m->len; i++) {
      if (0 != strcmp(m->entries[i].key, "progress")) {
        setp(out, m->entries[i].key, m->entries[i].value);
      }
    }
  }
  setp(out, "transfer", binary_transfer_value(t));
  return out;
}

static void transfer_init(const BinarySessionHost* host, const BinaryPlugin* dialect,
                          const char* phase, BinaryTransfer* t) {
  memset(t, 0, sizeof(*t));
  t->slot = "";
  t->direction = "write";
  t->total = -1;
  t->restarted = -1;
  host->own(t);
  t->session_dialect = dialect->dialect;
  t->session_phase = phase;
}

static void transfer_done(BinaryTransfer* t) {
  binary_headers_clear(&t->session_headers);
  binary_headers_clear(&t->session_answer);
}

typedef struct {
  int64_t offset;
  int64_t size;     // -1: not known
  int64_t limit;    // -1: none
  int complete;     // 1, 0, -1: not said
} OffsetRead;

static PNError* read_offset(const BinarySessionHost* host, Entity* e, const BinarySessionDef* def,
                            const BinaryPlugin* dialect, voxgig_value* ctrl, OffsetRead* out) {
  Context* ctx = ctx_of(e);
  BinaryTransfer t;
  transfer_init(host, dialect, "offset", &t);
  dialect->offset_headers(&t.session_headers);
  PNError* err = NULL;
  run_named(e, def->offset, NULL, run_ctrl(ctrl, &t), &err);
  if (NULL != err) {
    transfer_done(&t);
    return 404 == err->status || 410 == err->status ? gone(ctx, err->status) : err;
  }
  int64_t told = 0, stated = 0;
  int at = dialect->offset_of(&t.session_answer, &told);
  int sized = dialect->size_of(&t.session_answer, &stated);
  if (TRANSFER_INT_UNFIT == at || TRANSFER_INT_UNFIT == sized) {
    transfer_done(&t);
    return unfit(ctx);
  }
  voxgig_value* record = v_own(e->vt->data(e, NULL));
  int64_t n = 0;
  out->offset = TRANSFER_INT_VALUE == at ? told : whole(getp(record, "offset"), &n) ? n : 0;
  out->size = TRANSFER_INT_VALUE == sized ? stated : whole(getp(record, "size"), &n) ? n : -1;
  out->limit = NULL == dialect->limit_of ? -1 : dialect->limit_of(&t.session_answer);
  out->complete = NULL == dialect->complete_of ? -1 : dialect->complete_of(&t.session_answer);
  transfer_done(&t);
  return NULL;
}

// One append of [offset, offset + length): the answer's headers into answer,
// a refusal's too.
static PNError* append(const BinarySessionHost* host, Entity* e, const BinarySessionDef* def,
                       const BinaryPlugin* dialect, Cursor* c, int64_t offset, int64_t length,
                       int64_t size, voxgig_value* ctrl, BinaryHeaders* answer) {
  BinaryTransfer t;
  transfer_init(host, dialect, "append", &t);
  dialect->append_headers(offset, length, offset + length == size, &t.session_headers);
  t.total = length;
  Slice* slice = slice_new(c, offset, length);
  BinaryField body = { "$body", binary_bytes(NULL, 0, NULL, c->src.type) };
  body.source.reader = &slice->base;
  PNError* err = NULL;
  run_named(e, def->append, &body, run_ctrl(ctrl, &t), &err);
  *answer = t.session_answer;
  memset(&t.session_answer, 0, sizeof(t.session_answer));
  transfer_done(&t);
  slice_destroy(&slice->base);
  return err;
}

// ---- send() -------------------------------------------------------------------------

typedef struct {
  voxgig_value* progress;
  int64_t last;
  int attempt;
} Report;

// The caller's progress reports and never changes the outcome: its answer
// is not read.
static void report(Report* r, int64_t offset, int64_t size, bool final) {
  if (!voxgig_is_func(r->progress)) return;
  int64_t now = now_ms();
  if (!final && now - r->last < PROGRESS_INTERVAL) return;
  r->last = now;
  call_vfn(r->progress, cmap(6,
    "slot", v_str(""),
    "direction", v_str("write"),
    "count", v_int(offset),
    "total", v_int(size),
    "attempt", v_int(r->attempt),
    "restarted", v_bool(1 < r->attempt)));
}

// A source that can be read from its start must begin with the bytes the
// session already holds, as far as a digest of them was kept.
static PNError* verify(Context* ctx, BinarySessionState* state, Cursor* c, int64_t offset) {
  PNError* err = NULL;
  c->prefix = prefix_new();
  if (NULL != state->sha256 && 0 <= state->offset && replayable(c)) {
    bool settled = prefix_settle(c->prefix, c, ctx, state->offset, &err);
    if (NULL != err) return err;
    char* digest = settled ? sha_digest(c->prefix->base) : NULL;
    bool same = NULL != digest && 0 == strcmp(digest, state->sha256);
    free(digest);
    if (!same) {
      char msg[160];
      snprintf(msg, sizeof(msg), "The source is not the file the session holds: its first %lld "
        "bytes differ.", (long long)state->offset);
      return context_make_error(ctx, "binary_resume_invalid", msg);
    }
  }
  state->offset = offset;
  bool settled = prefix_settle(c->prefix, c, ctx, offset, &err);
  if (NULL != err) return err;
  set_text(&state->sha256, NULL);
  if (settled) state->sha256 = sha_digest(c->prefix->base);
  else {
    prefix_free(c->prefix);
    c->prefix = NULL;
  }
  return NULL;
}

// The loop, as its own state: what the server has stated, and what was sent.
typedef struct {
  const BinarySessionHost* host;
  Entity* e;
  const BinarySessionDef* def;
  const BinaryPlugin* dialect;
  BinarySessionState* state;
  Cursor* c;
  voxgig_value* ctrl;
  Context* ctx;
  int64_t size;
  int64_t offset;
  int64_t acked;
  int64_t sent;
  int64_t attempts;
  int rewinds;
  bool signals;
  bool complete;
  int64_t chunk;
  int64_t failures;
  Report report;
} Loop;

// An offset the server states: whole, within what was sent and the size;
// one behind what it acknowledged is a rewind, which no later success
// forgives.
static PNError* stated(Loop* l, int told, int64_t value, int64_t* out) {
  if (TRANSFER_INT_UNFIT == told) return unfit(l->ctx);
  int64_t most = l->sent < l->acked ? l->acked : l->sent;
  if (TRANSFER_INT_VALUE != told || value < 0 || l->size < value || most < value) {
    return conflict(l->ctx, "answered an offset past the bytes sent or the size of the upload");
  }
  if (value < l->acked) {
    l->rewinds++;
    if (l->attempts <= l->rewinds) {
      return conflict(l->ctx, "moved its offset back behind bytes it had acknowledged, more often "
        "than the attempts option allows");
    }
  }
  if (l->acked < value) l->acked = value;
  *out = value;
  return NULL;
}

static PNError* settle(Loop* l, int64_t at) {
  l->offset = at;
  l->state->offset = at;
  set_text(&l->state->sha256, NULL);
  if (NULL == l->c->prefix) return NULL;
  PNError* err = NULL;
  if (prefix_settle(l->c->prefix, l->c, l->ctx, at, &err)) {
    l->state->sha256 = sha_digest(l->c->prefix->base);
  } else {
    prefix_free(l->c->prefix);
    l->c->prefix = NULL;
  }
  return err;
}

// The server's word completes an upload at its last byte, and refuses one before it.
static PNError* judge(Loop* l, int said) {
  if (1 == said && l->offset < l->size) {
    return conflict(l->ctx, "marked the upload complete before its last byte");
  }
  l->complete = l->offset == l->size && (!l->signals || 1 == said);
  return NULL;
}

static PNError* reread(Loop* l) {
  OffsetRead read;
  PNError* err = read_offset(l->host, l->e, l->def, l->dialect, l->ctrl, &read);
  int64_t at = 0;
  if (NULL == err) err = stated(l, TRANSFER_INT_VALUE, read.offset, &at);
  if (NULL == err) err = settle(l, at);
  return NULL == err ? judge(l, read.complete) : err;
}

static bool cancelled(PNError* err, voxgig_value* ctrl) {
  return code_is(err, "request_aborted") || signal_cancelled(getp(ctrl, "signal"));
}

// One append, and what its answer says of the offset.
static PNError* turn(Loop* l) {
  Context* ctx = l->ctx;
  int64_t size = l->size;
  int64_t length = l->chunk < size - l->offset ? l->chunk : size - l->offset;
  int64_t end = l->offset + length;
  bool final = end == size;
  if (l->sent < end) l->sent = end;
  BinaryHeaders answer = { NULL, 0 };
  PNError* err = append(l->host, l->e, l->def, l->dialect, l->c, l->offset, length, size, l->ctrl,
    &answer);
  int64_t moved = 0;
  int told = l->dialect->offset_of(&answer, &moved);
  int confirms = l->signals ? l->dialect->complete_of(&answer) : -1;
  binary_headers_clear(&answer);
  if (NULL != err) {
    if (cancelled(err, l->ctrl)) return err;
    // The upload is whole, and what it was for refused it: no append changes that.
    if (400 <= err->status && 1 == confirms) {
      l->state->refused = err->status;
      return err;
    }
    if (404 == err->status || 410 == err->status) return gone(ctx, err->status);
    if (!replayable(l->c)) {
      l->c->failed = true;
      return code_is(err, "binary_source_spent") ? err : spent(ctx);
    }
    l->failures++;
    l->report.attempt++;
    return l->attempts <= l->failures ? err : reread(l);
  }

  if (TRANSFER_INT_ABSENT == told) {
    if (-1 == confirms && !(l->signals && final)) {
      return conflict(ctx, "answered an append without the offset it reached");
    }
    if (final && 1 != confirms) {
      err = reread(l);
      if (NULL != err) return err;
      return l->complete ? NULL : conflict(ctx, "did not confirm the upload complete");
    }
    // An answer that says only whether the upload is complete took the whole append.
    told = TRANSFER_INT_VALUE;
    moved = end;
  }
  int64_t was = l->offset;
  int64_t at = 0;
  err = stated(l, told, moved, &at);
  if (NULL == err) err = settle(l, at);
  if (NULL == err && 1 == confirms) err = judge(l, confirms);
  if (NULL != err) return err;
  if (final && l->offset == size) {
    if (!l->signals || 0 != confirms) {
      l->complete = true;
    } else {
      err = reread(l);
      if (NULL != err) return err;
      if (!l->complete) return conflict(ctx, "did not confirm the upload complete");
    }
  } else if (l->offset <= was) {
    l->failures++;
    l->report.attempt++;
    return l->failures < l->attempts ? NULL : conflict(ctx, "took no bytes of an append, more "
      "often than the attempts option allows");
  } else {
    l->failures = 0;
  }
  report(&l->report, l->offset, size, false);
  return NULL;
}

static PNError* loop(const BinarySessionHost* host, Entity* e, const BinarySessionDef* def,
                     const BinaryPlugin* dialect, BinarySessionState* state, Cursor* c,
                     voxgig_value* opts, voxgig_value* ctrl) {
  Context* ctx = ctx_of(e);
  if (0 != state->refused) {
    char why[96];
    snprintf(why, sizeof(why), "ended with HTTP %d and takes no more bytes: open a new one",
      state->refused);
    return conflict(ctx, why);
  }
  voxgig_value* options = getp(host->options, "session");
  int64_t attempts = transfer_numeric_option(getp(options, "attempts"), ATTEMPTS, 1);
  int64_t chunk = transfer_numeric_option(getp(opts, "chunk"),
    transfer_numeric_option(getp(options, "chunk"), CHUNK, 1), 1);
  Report rep = { getp(ctrl, "progress"), 0, 1 };
  rep.last = now_ms() - PROGRESS_INTERVAL;

  OffsetRead first;
  PNError* err = read_offset(host, e, def, dialect, ctrl, &first);
  if (NULL != err) return err;

  int64_t known[4];
  size_t nknown = 0;
  int64_t given = 0;
  if (whole(getp(opts, "size"), &given)) known[nknown++] = given;
  if (0 <= source_size(c)) known[nknown++] = source_size(c);
  if (0 <= state->size) known[nknown++] = state->size;
  if (0 <= first.size) known[nknown++] = first.size;
  if (0 == nknown) {
    return context_make_error(ctx, "binary_source_refused", "send() needs the size of what it "
      "sends: give a source that knows it, or the size option.");
  }
  int64_t size = known[0];
  for (size_t i = 1; i < nknown; i++) {
    if (known[i] != size) {
      return state->resumed
        ? context_make_error(ctx, "binary_resume_invalid", "The source is not the file the "
          "session holds: their sizes differ.")
        : context_make_error(ctx, "binary_source_refused", "The source's size, the size option "
          "and the session's size do not agree.");
    }
  }
  if (size < first.offset) {
    return conflict(ctx, "answered an offset past the size of the upload");
  }
  if (0 <= first.limit) {
    if (first.limit < APPEND_FLOOR && first.limit < size - first.offset) {
      char why[160];
      snprintf(why, sizeof(why), "limits an append to %lld bytes, below the least this SDK sends "
        "(%d)", (long long)first.limit, APPEND_FLOOR);
      return conflict(ctx, why);
    }
    if (first.limit < chunk) chunk = first.limit;
  }
  state->size = size;

  err = verify(ctx, state, c, first.offset);
  if (NULL == err) err = cursor_check_empty(c, ctx);
  if (NULL != err) return err;

  Loop l = { host, e, def, dialect, state, c, ctrl, ctx, size, first.offset, first.offset,
    first.offset, attempts, 0, NULL != dialect->complete_of, false, chunk, 0, rep };
  err = judge(&l, first.complete);

  while (!l.complete && NULL == err) {
    v_scope* step = scope_step();
    err = turn(&l);
    scope_out(step, NULL, &err);
    pn_error_own(err);
  }

  if (NULL == err) report(&l.report, l.offset, size, true);
  return err;
}

static const char* plugin_name(const char* dialect) {
  return 0 == strcmp(dialect, "tus") ? "session-tus" : 0 == strcmp(dialect, "ietf") ?
    "session-rufh" : NULL;
}

Entity* binary_session_send(const BinarySessionHost* host, Entity* e, BinarySource source,
                            voxgig_value* opts, voxgig_value* ctrl, PNError** err) {
  *err = NULL;
  Context* ctx = ctx_of(e);
  const BinarySessionDef* def = e->vt->session;
  const char* name = plugin_name(def->dialect);
  const BinaryPlugin* dialect = NULL == name ? NULL : host->plugin(host->feature, name);
  if (NULL == dialect) {
    char msg[192];
    snprintf(msg, sizeof(msg), "send() needs the binary feature's %s plugin, which this SDK does "
      "not have active.", NULL == name ? "session" : name);
    *err = context_make_error(ctx, "binary_feature_inactive", msg);
    return NULL;
  }
  if (!fopt_bool(host->options, "write", true)) {
    *err = context_make_error(ctx, "binary_denied", "This SDK's binary feature is set not to upload "
      "bytes (option write: false).");
    return NULL;
  }
  BinarySessionState* state = state_of(e);
  if (NULL != state->location &&
      !reachable(ctx, transfer_same_origin(state->origin, state->location), state->location)) {
    *err = context_make_error(ctx, "binary_redirect_refused", "The upload session is on another "
      "origin, which no append reaches unless the binary feature's hosts option names it.");
    return NULL;
  }

  Cursor c;
  memset(&c, 0, sizeof(c));
  c.src = source;
  *err = loop(host, e, def, dialect, state, &c, opts, ctrl);
  cursor_release(&c);
  return NULL == *err ? e : NULL;
}

// ---- token() and resume() ---------------------------------------------------------------

BinarySessionToken* binary_session_token(const BinarySessionHost* host, Entity* e,
                                         PNError** err) {
  (void)host;
  *err = NULL;
  BinarySessionState* state = state_of(e);
  voxgig_value* record = v_own(e->vt->data(e, NULL));
  voxgig_value* match = voxgig_new_map();
  voxgig_value* id = getp(record, "id");
  if (!v_is_noval(id) && !v_is_null(id)) setp(match, "id", id);
  voxgig_value* own = v_own(e->vt->matchv(e, NULL));
  if (voxgig_is_map(own)) {
    voxgig_map* m = voxgig_as_map(own);
    for (size_t i = 0; i < m->len; i++) {
      // binary_session_resume() takes no list and no map in a token's match.
      voxgig_value* val = m->entries[i].value;
      if (!voxgig_is_list(val) && !voxgig_is_map(val)) setp(match, m->entries[i].key, val);
    }
  }
  BinarySessionToken* t = (BinarySessionToken*)calloc(1, sizeof(BinarySessionToken));
  t->entity = strdup(e->vt->get_name(e));
  t->dialect = strdup(e->vt->session->dialect);
  t->match = binary_match_json(match);
  t->offset = 0 <= state->offset ? state->offset : 0;
  int64_t n = 0;
  t->size = 0 <= state->size ? state->size : whole(getp(record, "size"), &n) ? n : -1;
  if (NULL != state->location) t->url = strdup(state->location);
  if (NULL != state->sha256 && 0 <= state->offset) t->sha256 = strdup(state->sha256);
  t->refused = state->refused;
  capability(ctx_of(e), t->url, t->match);
  return t;
}

static bool sha256_form(const char* text) {
  if (44 != strlen(text) || '=' != text[43]) return false;
  for (int i = 0; i < 43; i++) {
    if (!ascii_alnum((unsigned char)text[i]) && '+' != text[i] && '/' != text[i]) return false;
  }
  return true;
}

static bool scalars(voxgig_value* match) {
  if (!voxgig_is_map(match)) return false;
  voxgig_map* m = voxgig_as_map(match);
  for (size_t i = 0; i < m->len; i++) {
    if (voxgig_is_map(m->entries[i].value) || voxgig_is_list(m->entries[i].value)) return false;
  }
  return true;
}

Entity* binary_session_resume(const BinarySessionHost* host, Entity* e,
                              const BinarySessionToken* token, PNError** err) {
  (void)host;
  *err = NULL;
  Context* ctx = ctx_of(e);
  if (NULL == token) {
    *err = invalid(ctx, "is not an upload session's");
    return NULL;
  }
  if (NULL == token->entity || NULL == token->dialect ||
      0 != strcmp(token->entity, e->vt->get_name(e)) ||
      0 != strcmp(token->dialect, e->vt->session->dialect)) {
    *err = invalid(ctx, "is for another entity or dialect");
    return NULL;
  }
  voxgig_value* match = NULL == token->match ? NULL :
    binary_json_scan(token->match, strlen(token->match));
  if (!scalars(match)) {
    *err = invalid(ctx, "names no record");
    return NULL;
  }
  if (token->offset < 0 || token->size < -1) {
    *err = invalid(ctx, "holds no whole offset and size");
    return NULL;
  }
  if (0 <= token->size && token->size < token->offset) {
    *err = invalid(ctx, "holds an offset past its size");
    return NULL;
  }
  if (NULL != token->sha256 && !sha256_form(token->sha256)) {
    *err = invalid(ctx, "holds a digest that is not a SHA-256 value");
    return NULL;
  }
  if (0 != token->refused) {
    *err = invalid(ctx, "is of an upload that was refused: open a new one");
    return NULL;
  }
  if (NULL != token->url) {
    const char* why = !http_url(token->url) ? "holds a session URL that is not http or https" :
      has_userinfo(token->url) ? "holds a session URL with credentials in it" :
      !reachable(ctx, own_origin(ctx, token->entity, token->url), token->url) ?
        "holds a session URL on an origin this client does not reach" : NULL;
    if (NULL != why) {
      *err = invalid(ctx, why);
      return NULL;
    }
  }
  capability(ctx, token->url, token->match);

  Entity* next = e->vt->make(e);
  v_own(next->vt->matchv(next, match));
  v_own(next->vt->data(next, match));
  BinarySessionState* state = state_of(next);
  state->offset = token->offset;
  state->size = token->size;
  set_text(&state->sha256, token->sha256);
  set_text(&state->location, token->url);
  free(state->origin);
  state->origin = origin_of(token->url);
  state->resumed = true;
  return next;
}

// A create of a session entity says where the session is.
void binary_session_done(Context* ctx) {
  Entity* e = ctx->entity;
  if (NULL == e || NULL == e->vt->session || NULL == e->vt->session_state || NULL == ctx->op ||
      NULL == ctx->op->name || 0 != strcmp(ctx->op->name, "create") || NULL == ctx->result ||
      NULL != ctx->result->err || 400 <= ctx->result->status || NULL == ctx->spec ||
      NULL == ctx->spec->url) {
    return;
  }
  BinarySessionState* state = state_of(e);
  free(state->origin);
  state->origin = origin_of(ctx->spec->url);
  const char* location = response_header(ctx->result->headers, "location");
  if (NULL != location && '\0' != location[0]) {
    free(state->location);
    state->location = transfer_resolve_location(ctx->spec->url, location);
    // The session keeps this URL, so its mask outlives the call that met it.
    if (NULL != state->location && !transfer_same_origin(state->origin, state->location)) {
      capability(ctx, state->location, NULL);
    }
  }
}
