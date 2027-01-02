// Per-request timeout (mirrors feature/timeout.rs). The active transport is
// wrapped with a deadline of `ms` milliseconds (default 30000; <= 0
// disables), passed to the default transport as fetchdef `timeout`, with the
// instant it ends at, by monotonic_ms(), as `deadline`. The transport is
// synchronous, so the elapsed (injectable `now`) clock is also checked around
// the inner call: when the call took longer than the deadline its result is
// let go and a `timeout` error is returned instead.

#include "scope.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  // Activity tracking (mirrors the ts client._timeout record).
  int64_t count;
  int64_t ms;
} TimeoutTrack;

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  TimeoutTrack* track;
} TimeoutFeature;

typedef struct {
  Fetcher* inner;
  voxgig_value* options;
  TimeoutTrack* track;
} TimeoutState;

// What a deadline, or a limit of a file transfer, has ended stays ended: the
// definition's signal is done from then on, and a retry beneath neither waits
// nor sends again.
typedef struct {
  Context* ctx;
  int64_t end; // 0: a file transfer, which has its limits alone
  voxgig_value* signal;
} Ending;

static voxgig_value* ending(void* ud, voxgig_value* arg) {
  (void)arg;
  Ending* e = (Ending*)ud;
  bool over = 0 < e->end ? e->end <= monotonic_ms()
    : voxgig_is_bool(ctx_out_extra_get(e->ctx, "lapsed"));
  return v_bool(over || signal_cancelled(e->signal));
}

static voxgig_value* ending_def(Context* ctx, voxgig_value* fetchdef, int64_t end) {
  Ending* e = (Ending*)calloc(1, sizeof(Ending));
  e->ctx = ctx;
  e->end = end;
  e->signal = getp(fetchdef, "signal");
  voxgig_value* def = map_copied(fetchdef);
  setp(def, "signal", v_closure(ending, e, free));
  return def;
}

static voxgig_value* timeout_fetch(Fetcher* self, Context* ctx, const char* url,
                                   voxgig_value* fetchdef, PNError** err) {
  TimeoutState* st = (TimeoutState*)self->state;
  voxgig_value* options = st->options;

  // A file transfer is bounded by its connect and idle limits instead,
  // which the core fetcher applies.
  TransferView view;
  if (transfer_view(ctx, fetchdef, &view)) {
    ctx_out_extra_set(ctx, "lapsed", v_undef());
    return fetcher_call(st->inner, ctx, url, ending_def(ctx, fetchdef, 0), err);
  }
  int64_t ms = fopt_int(options, "ms", 30000);
  if (ms <= 0) return fetcher_call(st->inner, ctx, url, fetchdef, err);

  // The deadline also bounds the default transport's own wait.
  int64_t end = monotonic_ms() + ms;
  voxgig_value* def = ending_def(ctx, fetchdef, end);
  setp(def, "timeout", v_num((double)ms));
  setp(def, "deadline", v_num((double)end));

  int64_t start = fopt_now_call(options);
  PNError* e = NULL;
  voxgig_value* out = fetcher_call(st->inner, ctx, url, def, &e);

  // The default transport reports a lapse of this deadline, which the clock
  // here may not show yet, as a timeout carrying no transfer limit.
  bool lapsed = NULL != e && 0 == strcmp(e->code, "timeout") && NULL == e->timeout;
  if (lapsed || (NULL != e && end <= monotonic_ms()) || fopt_now_call(options) - start > ms) {
    answer_body_cancel(out);
    st->track->count += 1;
    st->track->ms = ms;
    *err = lapsed ? e : request_timeout_error(ctx, ms);
    return NULL;
  }

  *err = e;
  return out;
}

static const char* timeout_name(Feature* f) { return ((TimeoutFeature*)f)->name; }
static bool timeout_active(Feature* f) { return ((TimeoutFeature*)f)->active; }
static voxgig_value* timeout_add_options(Feature* f) { return ((TimeoutFeature*)f)->add_opts; }

static void timeout_init(Feature* f, Context* ctx, voxgig_value* options) {
  TimeoutFeature* tf = (TimeoutFeature*)f;
  tf->options = options;
  tf->active = fopt_bool(options, "active", false);
  if (!tf->active) return;

  Utility* util = context_util(ctx);
  TimeoutState* st = (TimeoutState*)v_defer(calloc(1, sizeof(TimeoutState)), free);
  st->inner = util->fetcher;
  st->options = options;
  st->track = tf->track;

  util->fetcher = fetcher_new(timeout_fetch, st);
}

static void timeout_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* timeout_track(Feature* f) {
  TimeoutTrack* t = ((TimeoutFeature*)f)->track;
  return v_handed(cmap(2, "count", v_num((double)t->count), "ms", v_num((double)t->ms)));
}

static const FeatureVT TIMEOUT_VT = {
  timeout_name, timeout_active, timeout_add_options, timeout_init, timeout_hook,
  timeout_track,
};

Feature* feature_timeout_new(void) {
  TimeoutFeature* tf = (TimeoutFeature*)v_defer(calloc(1, sizeof(TimeoutFeature)), free);
  tf->base.vt = &TIMEOUT_VT;
  tf->name = "timeout";
  tf->active = true; // matches rust default (overridden by init from options)
  tf->add_opts = NULL;
  tf->options = voxgig_new_undef();
  tf->track = (TimeoutTrack*)v_defer(calloc(1, sizeof(TimeoutTrack)), free);
  return (Feature*)tf;
}
