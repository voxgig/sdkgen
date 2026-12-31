// Client-side rate limiting via a token bucket (mirrors feature/
// ratelimit.rs). Each request consumes a token; when the bucket is empty the
// request waits until the bucket refills at `rate` tokens per second (with
// capacity `burst`, default: rate). The clock (`now`) and the wait (`sleep`)
// are injectable so the accounting can be tested deterministically.

#include "scope.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  double tokens;
  int64_t last;

  // Activity tracking (mirrors the ts client._ratelimit record).
  int64_t throttled;
  int64_t wait_ms;
} RatelimitTrack;

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  RatelimitTrack* track;
} RatelimitFeature;

typedef struct {
  Fetcher* inner;
  voxgig_value* options;
  RatelimitTrack* track;
} RatelimitState;

static bool acquire(RatelimitTrack* t, voxgig_value* options, voxgig_value* fetchdef) {
  double rate = fopt_num(options, "rate", 5.0);
  double burst = fopt_num(options, "burst", rate);

  // Refill, then reserve this call's token before any wait: a negative
  // count is the calls already queued, so overlapping calls pace in turn.
  int64_t now = fopt_now_call(options);
  int64_t elapsed = now - t->last;
  t->last = now;
  double refilled = t->tokens + ((double)elapsed / 1000.0) * rate;
  t->tokens = (burst < refilled ? burst : refilled) - 1.0;

  if (t->tokens >= 0.0) {
    return false;
  }

  int64_t wait_ms = (int64_t)ceil((-t->tokens / rate) * 1000.0);
  t->throttled += 1;
  t->wait_ms += wait_ms;

  return fwait(options, fetchdef, wait_ms);
}

static voxgig_value* ratelimit_fetch(Fetcher* self, Context* ctx, const char* url,
                                     voxgig_value* fetchdef, PNError** err) {
  RatelimitState* st = (RatelimitState*)self->state;
  // A request to another origin is not the API's to pace.
  if (NULL != bare_of(ctx, url, fetchdef)) return fetcher_call(st->inner, ctx, url, fetchdef, err);
  if (acquire(st->track, st->options, fetchdef)) {
    *err = context_make_error(ctx, "request_aborted", "request aborted");
    return NULL;
  }
  return fetcher_call(st->inner, ctx, url, fetchdef, err);
}

static const char* ratelimit_name(Feature* f) { return ((RatelimitFeature*)f)->name; }
static bool ratelimit_active(Feature* f) { return ((RatelimitFeature*)f)->active; }
static voxgig_value* ratelimit_add_options(Feature* f) { return ((RatelimitFeature*)f)->add_opts; }

static void ratelimit_init(Feature* f, Context* ctx, voxgig_value* options) {
  RatelimitFeature* rf = (RatelimitFeature*)f;
  rf->options = options;
  rf->active = fopt_bool(options, "active", false);
  if (!rf->active) return;

  double rate = fopt_num(options, "rate", 5.0);
  double burst = fopt_num(options, "burst", rate);
  rf->track->tokens = burst;
  rf->track->last = fopt_now_call(options);

  Utility* util = context_util(ctx);
  RatelimitState* st = (RatelimitState*)v_defer(calloc(1, sizeof(RatelimitState)), free);
  st->inner = util->fetcher;
  st->options = options;
  st->track = rf->track;

  util->fetcher = fetcher_new(ratelimit_fetch, st);
}

static void ratelimit_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* ratelimit_track(Feature* f) {
  RatelimitTrack* t = ((RatelimitFeature*)f)->track;
  return v_handed(cmap(2, "throttled", v_num((double)t->throttled),
              "waitMs", v_num((double)t->wait_ms)));
}

static const FeatureVT RATELIMIT_VT = {
  ratelimit_name, ratelimit_active, ratelimit_add_options, ratelimit_init, ratelimit_hook,
  ratelimit_track,
};

Feature* feature_ratelimit_new(void) {
  RatelimitFeature* rf = (RatelimitFeature*)v_defer(calloc(1, sizeof(RatelimitFeature)), free);
  rf->base.vt = &RATELIMIT_VT;
  rf->name = "ratelimit";
  rf->active = true; // matches rust default (overridden by init from options)
  rf->add_opts = NULL;
  rf->options = voxgig_new_undef();
  rf->track = (RatelimitTrack*)v_defer(calloc(1, sizeof(RatelimitTrack)), free);
  return (Feature*)rf;
}
