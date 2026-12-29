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

namespace {

// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
Value sentFetchdef(const Value& cleaned, const Value& live) {
  Value fetchdef = vmap();
  for (const char* key : {"url", "method", "headers"}) {
    Value val = getp(cleaned, key);
    if (!val.is_undef()) map_put(fetchdef, key, val);
  }
  Value body = getp(live, "body");
  Value size = body.is_string()
    ? Value(static_cast<long long>(body.as_string().size())) : getp(live, "bodySize");
  if (!size.is_undef()) map_put(fetchdef, "bodySize", size);
  return fetchdef;
}

}  // namespace

// The explain record is the CALLER'S map (a control map is shared, not
// copied), so the cleaned copy is written back into it in place. err is
// pruned from its result, a toValue snapshot rather than the live result.
void cleanExplain(CtxPtr ctx) {
  Value explain = ctx->ctrl ? ctx->ctrl->explain : Value::undef();
  if (!explain.is_map()) return;
  Value cleaned = clean(ctx, explain);
  bool off = cleaned.is_map() && cleaned.as_map() == explain.as_map();
  if (cleaned.is_map() && !off) {
    Value live = getp(explain, "fetchdef");
    Value copied = getp(cleaned, "fetchdef");
    if (live.is_map() && copied.is_map()) map_put(cleaned, "fetchdef", sentFetchdef(copied, live));
    explain.as_map()->clear();
    for (const auto& kv : *cleaned.as_map()) map_put(explain, kv.first, kv.second);
  }
  Value rm = Helpers::toMapAny(getp(explain, "result"));
  if (rm.is_map()) map_remove(rm, "err");
  // With clean off it holds the live result's data, as the entity does.
  for (const char* key : {"body", "resdata"}) {
    if (off && map_contains(rm, key)) map_put(rm, key, Struct::clone(mapget(rm, key)));
  }
}

}  // namespace util
}  // namespace sdk
