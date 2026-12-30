// prepare_params utility (mirrors utility/prepare_params.rs).

#include "scope.h"

voxgig_value* prepare_params_util(Context* ctx) {
  voxgig_value* point = ctx->point;

  voxgig_value* args = to_map(getp(point, "args"));
  voxgig_value* params = voxgig_new_list();
  if (voxgig_is_map(args)) {
    voxgig_value* p = getp(args, "params");
    if (voxgig_is_list(p)) params = p;
  }

  voxgig_value* out = voxgig_new_map();
  if (voxgig_is_list(params)) {
    voxgig_list* pl = voxgig_as_list(params);
    for (size_t i = 0; i < pl->len; i++) {
      if (!voxgig_is_map(pl->items[i])) continue;
      ParamDef pd = param_def_from_value(pl->items[i]);
      voxgig_value* val = param_util(ctx, &pd);
      if (!v_is_noval(val) && !v_is_null(val) && pd.name[0] != '\0') {
        setp(out, pd.name, v_share(val));
      }
    }
  }
  return out;
}
