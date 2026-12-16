// feature_init utility (mirrors utility/feature_init.rs).

#include "sdk.h"

void feature_init_util(Context* ctx, Feature* f) {
  voxgig_value* fopts = feature_options(ctx, f->vt->name(f));

  bool active = false;
  if (get_bool(fopts, "active", &active) && active) {
    f->vt->init(f, ctx, fopts);
  }
}
