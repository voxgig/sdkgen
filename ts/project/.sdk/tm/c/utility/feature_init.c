// feature_init utility (mirrors utility/feature_init.rs).

#include "scope.h"

static void init(Context* ctx, Feature* f) {
  voxgig_value* fopts = feature_options(ctx, f->vt->name(f));

  bool active = false;
  if (get_bool(fopts, "active", &active) && active) {
    f->vt->init(f, ctx, fopts);
  }
}

// What a feature keeps of its options lives as long as its client, whose
// construction may be over.
void feature_init_util(Context* ctx, Feature* f) {
  v_scope* kept = NULL == ctx->client ? NULL : ctx->client->memory;
  if (NULL == kept) {
    init(ctx, f);
    return;
  }
  v_scope scope;
  scope_open(&scope);
  init(ctx, f);
  scope_join(&scope, kept);
}
