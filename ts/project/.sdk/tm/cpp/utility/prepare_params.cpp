#include "prepare_params.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

Value prepareParams(CtxPtr ctx) {
  UtilityPtr utility = ctx->utility;
  Value point = ctx->point;

  Value params = Value::undef();
  Value argsMap = Helpers::toMapAny(getp(point, "args"));
  if (argsMap.is_map()) {
    Value p = getp(argsMap, "params");
    if (p.is_list()) params = p;
  }
  if (!params.is_list()) params = vlist();

  Value out = vmap();
  for (const auto& pd : *params.as_list()) {
    Value val = utility->param(ctx, pd);
    if (!is_nullish(val)) {
      Value pdm = Helpers::toMapAny(pd);
      if (pdm.is_map()) {
        Value name = getp(pdm, "name");
        if (name.is_string() && !name.as_string().empty()) {
          map_put(out, name.as_string(), val);
        }
      }
    }
  }
  return out;
}

}  // namespace util
}  // namespace sdk
