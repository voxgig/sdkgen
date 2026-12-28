#include "transform_response.hpp"

#include "result_body.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

Value transformResponse(CtxPtr ctx) {
  ResultPtr result = ctx->result;

  if (ctx->spec) ctx->spec->step = "resform";

  if (!result || !result->ok) return Value::undef();

  if (isEventRecord(ctx)) {
    result->resdata = result->body;
    return result->resdata;
  }

  Value transform = Helpers::toMapAny(getp(ctx->point, "transform"));
  if (!transform.is_map()) return Value::undef();

  Value resform = getp(transform, "res");
  if (is_nullish(resform)) return Value::undef();

  Value data = vmap();
  map_put(data, "ok", Value(result->ok));
  map_put(data, "status", Value(result->status));
  map_put(data, "statusText", Value(result->statusText));
  map_put(data, "headers", result->headers);
  map_put(data, "body", result->body);
  if (result->err) map_put(data, "err", vmap({{"message", Value(result->err->msg)}}));
  map_put(data, "resdata", result->resdata);
  map_put(data, "resmatch", result->resmatch);

  Value resdata = Struct::transform(data, resform);
  result->resdata = resdata;
  return resdata;
}

}  // namespace util
}  // namespace sdk
