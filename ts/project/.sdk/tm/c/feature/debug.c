// Request/response capture for debugging (mirrors feature/debug.rs): a bounded
// ring buffer (`max`) of per-operation traces, cleaned whole, with header names
// in `redact` masked on top. With `trace` on, each entry also holds the
// context, the spec and the fetch definition, by step. `onEntry` receives each
// finished entry.

#include "scope.h"
#include "ascii.h"

#include <stdlib.h>
#include <string.h>

#define DEBUG_ENTRY_KEY "debug_entry"

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;

  // Activity tracking (mirrors the ts client._debug record).
  voxgig_value* entries; // List of Value
} DebugFeature;

// Case-insensitive equality.
static bool eq_lower(const char* key, const char* pat) {
  size_t i = 0;
  for (; key[i] != '\0' && pat[i] != '\0'; i++) {
    if (ascii_lower((unsigned char)key[i]) != ascii_lower((unsigned char)pat[i])) return false;
  }
  return key[i] == '\0' && pat[i] == '\0';
}

// The feature's own `redact` list; the core clean rules apply beside it.
static bool is_redacted(DebugFeature* df, const char* key) {
  voxgig_value* rl = getp(df->options, "redact");
  if (!voxgig_is_list(rl)) return false;
  voxgig_list* l = voxgig_as_list(rl);
  for (size_t i = 0; i < l->len; i++) {
    voxgig_value* pv = l->items[i];
    if (voxgig_is_string(pv) && eq_lower(key, voxgig_as_string(pv))) return true;
  }
  return false;
}

// The core clean rules apply (clean.keys, every registered value); the
// feature's own `redact` list ADDS header names on top of them.
static voxgig_value* debug_redact(DebugFeature* df, Context* ctx, voxgig_value* headers) {
  voxgig_value* out = v_map();
  if (voxgig_is_map(headers)) {
    voxgig_map* m = voxgig_as_map(headers);
    for (size_t i = 0; i < m->len; i++) {
      const char* k = m->entries[i].key;
      if (is_redacted(df, k)) {
        setp(out, k, v_str("[redacted]"));
      } else {
        setp(out, k, m->entries[i].value); // v.clone(): setp retains
      }
    }
  }
  return clean_util(ctx, out);
}

static char* dot_join(const char* a, const char* b) {
  size_t na = a ? strlen(a) : 0;
  size_t nb = b ? strlen(b) : 0;
  char* s = (char*)malloc(na + nb + 2);
  memcpy(s, a ? a : "", na);
  s[na] = '.';
  memcpy(s + na + 1, b ? b : "", nb);
  s[na + 1 + nb] = '\0';
  return s;
}

static void debug_finish(DebugFeature* df, Context* ctx, bool ok) {
  // Finish once per operation: the marker in ctx.out is consumed here.
  voxgig_value* entry = ctx_out_extra_get(ctx, DEBUG_ENTRY_KEY);
  if (!voxgig_is_map(entry)) {
    return;
  }
  ctx_out_extra_set(ctx, DEBUG_ENTRY_KEY, v_undef()); // out_take

  bool result_ok = ctx->result ? ctx->result->ok : true;
  setp(entry, "ok", v_bool(ok && result_ok));

  int64_t start = 0;
  get_i64(entry, "start", &start); // unwrap_or(0)
  int64_t dur = fopt_now_call(df->options) - start;
  if (dur < 0) dur = 0;
  setp(entry, "durationMs", v_num((double)dur));

  if (v_is_noval(getp(entry, "status"))) {
    if (ctx->result) {
      setp(entry, "status", v_num((double)ctx->result->status));
    }
  }

  // The whole entry leaves through the buffer and the callback: the url and
  // the error message can carry a query credential the header mask above
  // never saw.
  entry = clean_util(ctx, entry);

  voxgig_list_push(voxgig_as_list(df->entries), entry);
  int64_t max = fopt_int(df->options, "max", 100);
  while (0 < voxgig_list_len(voxgig_as_list(df->entries)) &&
         max < (int64_t)voxgig_list_len(voxgig_as_list(df->entries))) {
    voxgig_list_erase(voxgig_as_list(df->entries), 0);
  }

  voxgig_value* on_entry = getp(df->options, "onEntry");
  if (voxgig_is_func(on_entry)) {
    call_vfn(on_entry, entry);
  }
}

static bool debug_tracing(DebugFeature* df) {
  return fopt_bool(df->options, "trace", false);
}

static voxgig_value* debug_open(DebugFeature* df, Context* ctx) {
  voxgig_value* prior = ctx_out_extra_get(ctx, DEBUG_ENTRY_KEY);
  if (voxgig_is_map(prior)) {
    return prior;
  }

  const char* entity = ctx->op->entity;
  const char* opname = ctx->op->name;

  voxgig_value* entry = v_map();
  setp(entry, "op", v_str(v_text(dot_join(entity, opname))));
  setp(entry, "correlationId", v_str(ctx->id));
  setp(entry, "start", v_num((double)fopt_now_call(df->options)));
  if (debug_tracing(df)) {
    setp(entry, "trace", v_map());
  }
  ctx_out_extra_set(ctx, DEBUG_ENTRY_KEY, entry);
  return entry;
}

static int debug_name_cmp(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

// Names, never values: bounded whatever the call carries.
static voxgig_value* debug_keys(voxgig_value* val) {
  voxgig_value* out = v_list();
  if (!voxgig_is_map(val)) {
    return out;
  }
  voxgig_map* m = voxgig_as_map(val);
  if (0 == m->len) {
    return out;
  }
  const char** names = (const char**)malloc(m->len * sizeof(char*));
  for (size_t i = 0; i < m->len; i++) {
    names[i] = m->entries[i].key;
  }
  qsort(names, m->len, sizeof(char*), debug_name_cmp);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_list_push(voxgig_as_list(out), v_str(names[i]));
  }
  free(names);
  return out;
}

static voxgig_value* debug_context(Context* ctx) {
  voxgig_value* out = v_map();
  setp(out, "op", v_str(ctx->op->name ? ctx->op->name : ""));
  setp(out, "entity", v_str(ctx->op->entity ? ctx->op->entity : ""));
  setp(out, "match", debug_keys(ctx->mtch));
  setp(out, "data", debug_keys(ctx->data));
  setp(out, "reqmatch", debug_keys(ctx->reqmatch));
  setp(out, "reqdata", debug_keys(ctx->reqdata));
  return out;
}

static voxgig_value* debug_copy(voxgig_value* val) {
  voxgig_value* out = v_map();
  if (voxgig_is_map(val)) {
    voxgig_map* m = voxgig_as_map(val);
    for (size_t i = 0; i < m->len; i++) {
      setp(out, m->entries[i].key, m->entries[i].value);
    }
  }
  return out;
}

// A trace opens the entry with the call, so a call that stops before its
// request is recorded too.
static void debug_pre_point(DebugFeature* df, Context* ctx) {
  if (!df->active || !debug_tracing(df)) {
    return;
  }
  voxgig_value* trace = getp(debug_open(df, ctx), "trace");
  if (voxgig_is_map(trace)) {
    setp(trace, "context", debug_context(ctx));
  }
}

static void debug_pre_request(DebugFeature* df, Context* ctx) {
  if (!df->active) {
    return;
  }

  voxgig_value* entry = debug_open(df, ctx);
  if (ctx->spec) {
    Spec* s = ctx->spec;
    setp(entry, "method", v_str(s->method ? s->method : ""));
    if (s->url && s->url[0] != '\0') {
      setp(entry, "url", v_str(s->url));
    } else {
      setp(entry, "url", v_str(s->path ? s->path : ""));
    }
    voxgig_value* headers = debug_redact(df, ctx, s->headers);
    setp(entry, "headers", headers);

    // Copied now: a later hook adds to the live spec.
    voxgig_value* trace = getp(entry, "trace");
    if (voxgig_is_map(trace)) {
      voxgig_value* snap = v_map();
      setp(snap, "method", v_str(s->method ? s->method : ""));
      if (s->url && s->url[0] != '\0') {
        setp(snap, "url", v_str(s->url));
      }
      setp(snap, "path", v_str(s->path ? s->path : ""));
      setp(snap, "params", debug_copy(s->params));
      setp(snap, "query", debug_copy(s->query));
      setp(snap, "headers", headers);
      if (s->body && !v_is_noval(s->body)) {
        setp(snap, "body", s->body);
      }
      setp(trace, "spec", snap);
    }
  }
}

static void debug_pre_response(DebugFeature* df, Context* ctx) {
  if (!df->active) {
    return;
  }

  voxgig_value* entry = ctx_out_extra_get(ctx, DEBUG_ENTRY_KEY);
  if (!voxgig_is_map(entry)) {
    return;
  }
  if (ctx->response) {
    setp(entry, "status", v_num((double)ctx->response->status));
    const char* url = get_str(entry, "url");
    if (!url || url[0] == '\0') {
      if (ctx->spec) {
        setp(entry, "url", v_str(ctx->spec->url ? ctx->spec->url : ""));
      }
    }
  }

  // The body is serialised here, where clean cannot mask a field by its
  // name, so only its size is kept; trace.spec.body holds the payload.
  voxgig_value* trace = getp(entry, "trace");
  voxgig_value* fetchdef = ctx_out_extra_get(ctx, "fetchdef");
  if (voxgig_is_map(trace) && voxgig_is_map(fetchdef)) {
    voxgig_value* sent = v_map();
    setp(sent, "url", getp(fetchdef, "url"));
    setp(sent, "method", getp(fetchdef, "method"));
    setp(sent, "headers", debug_redact(df, ctx, getp(fetchdef, "headers")));
    voxgig_value* body = getp(fetchdef, "body");
    if (voxgig_is_string(body)) {
      setp(sent, "bodySize", v_num((double)voxgig_string_len(body)));
    }
    setp(trace, "fetchdef", sent);
  }
}

static void debug_pre_done(DebugFeature* df, Context* ctx) {
  debug_finish(df, ctx, true);
}

static void debug_pre_unexpected(DebugFeature* df, Context* ctx) {
  voxgig_value* entry = ctx_out_extra_get(ctx, DEBUG_ENTRY_KEY);
  if (voxgig_is_map(entry)) {
    if (ctx->ctrl && ctx->ctrl->err) {
      setp(entry, "error", v_str(ctx->ctrl->err->msg ? ctx->ctrl->err->msg : ""));
    }
  }
  debug_finish(df, ctx, false);
}

static const char* debug_name(Feature* f) { return ((DebugFeature*)f)->name; }
static bool debug_active(Feature* f) { return ((DebugFeature*)f)->active; }
static voxgig_value* debug_add_options(Feature* f) { return ((DebugFeature*)f)->add_opts; }

static void debug_init(Feature* f, Context* ctx, voxgig_value* options) {
  (void)ctx;
  DebugFeature* df = (DebugFeature*)f;
  df->options = options;
  df->active = fopt_bool(options, "active", false);
}

static void debug_hook(Feature* f, const char* name, Context* ctx) {
  DebugFeature* df = (DebugFeature*)f;
  if (strcmp(name, "PrePoint") == 0) {
    debug_pre_point(df, ctx);
  } else if (strcmp(name, "PreRequest") == 0) {
    debug_pre_request(df, ctx);
  } else if (strcmp(name, "PreResponse") == 0) {
    debug_pre_response(df, ctx);
  } else if (strcmp(name, "PreDone") == 0) {
    debug_pre_done(df, ctx);
  } else if (strcmp(name, "PreUnexpected") == 0) {
    debug_pre_unexpected(df, ctx);
  }
}

static voxgig_value* debug_track(Feature* f) {
  DebugFeature* df = (DebugFeature*)f;
  int64_t n = (int64_t)voxgig_list_len(voxgig_as_list(df->entries));
  return v_handed(cmap(1, "entries", v_num((double)n)));
}

static const FeatureVT DEBUG_VT = {
  debug_name, debug_active, debug_add_options, debug_init, debug_hook,
  debug_track,
};

Feature* feature_debug_new(void) {
  DebugFeature* df = (DebugFeature*)v_defer(calloc(1, sizeof(DebugFeature)), free);
  df->base.vt = &DEBUG_VT;
  df->name = "debug";
  df->active = true;
  df->add_opts = NULL;
  df->options = voxgig_new_undef();
  df->entries = voxgig_new_list();
  return (Feature*)df;
}
