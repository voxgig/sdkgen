#include "done.hpp"

#include "clean.hpp"
#include "make_error.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

Value done(CtxPtr ctx) {
  cleanExplain(ctx);

  if (ctx->result && ctx->result->ok) {
    return ctx->result->resdata;
  }

  return makeError(ctx, nullptr);
}

// The explain record is the CALLER'S map (a control map is shared, not
// copied), so the cleaned copy is written back into it in place. err is
// pruned from its result, a toValue snapshot rather than the live result.
void cleanExplain(CtxPtr ctx) {
  Value explain = ctx->ctrl ? ctx->ctrl->explain : Value::undef();
  if (!explain.is_map()) return;
  Value cleaned = clean(ctx, explain);
  if (cleaned.is_map() && cleaned.as_map() != explain.as_map()) {
    explain.as_map()->clear();
    for (const auto& kv : *cleaned.as_map()) map_put(explain, kv.first, kv.second);
  }
  Value rm = Helpers::toMapAny(getp(explain, "result"));
  if (rm.is_map()) map_remove(rm, "err");
}

}  // namespace util
}  // namespace sdk
