#include "transform_response.hpp"

#include "result_body.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// The path of a transform that is one plain path, else undef: it reads a value
// and shapes none, so its reader takes the value as it stands.
Value formPath(const Value& form) {
  if (!form.is_string()) return Value::undef();
  const std::string& text = form.as_string();
  if (text.size() < 3 || '`' != text.front() || '`' != text.back()) return Value::undef();
  char before = '.';
  for (size_t i = 1; i < text.size() - 1; i++) {
    if ('`' == text[i] || '$' == text[i] || ('.' == text[i] && '.' == before)) return Value::undef();
    before = text[i];
  }
  return '.' == before ? Value::undef() : Value(text.substr(1, text.size() - 2));
}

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

  Value path = formPath(resform);
  Value resdata = path.is_string() ? vs::getpath_v(data, path) : Struct::transform(data, resform);
  result->resdata = resdata;
  return resdata;
}

}  // namespace util
}  // namespace sdk
