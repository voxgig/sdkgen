// feature_hook utility (mirrors utility/feature_hook.rs). Snapshot the list
// so a hook that mutates the feature set does not invalidate iteration.

#include "scope.h"

#include <stdlib.h>
#include <string.h>

// A hook answers through the context, and what it put there the call reads on.
static void run_hook(Feature* f, const char* name, Context* ctx) {
  voxgig_value* point = ctx->out_point_val;
  PNError* refused = ctx->out_point_err;
  PNError* unfit = ctx->out_spec_err;
  v_window* w = window_open();
  f->vt->hook(f, name, ctx);
  point = point == ctx->out_point_val ? NULL : window_take(w, ctx->out_point_val);
  refused = refused == ctx->out_point_err ? NULL : window_take_error(w, ctx->out_point_err);
  unfit = unfit == ctx->out_spec_err ? NULL : window_take_error(w, ctx->out_spec_err);
  window_close(w);
  v_own(point);
  pn_error_own(refused);
  pn_error_own(unfit);
}

void feature_hook_util(Context* ctx, const char* name) {
  ProjectNameSDK* client = ctx->client;
  if (!client) return;

  size_t n = client->features_len;
  if (n == 0) return;
  Feature** snapshot = (Feature**)malloc(n * sizeof(Feature*));
  memcpy(snapshot, client->features, n * sizeof(Feature*));

  for (size_t i = 0; i < n; i++) {
    run_hook(snapshot[i], name, ctx);
  }
  free(snapshot);
}
