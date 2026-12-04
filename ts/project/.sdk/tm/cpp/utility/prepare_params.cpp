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
  for (const auto& pv : *params.as_list()) {
    Value pdm = Helpers::toMapAny(pv);
    if (!pdm.is_map()) continue;
    ParamDef pd = ParamDef::fromValue(pdm);
    Value val = utility->param(ctx, pd);
    if (!is_nullish(val) && !pd.name.empty()) {
      map_put(out, pd.name, val);
    }
  }
  return out;
}

}  // namespace util
}  // namespace sdk
