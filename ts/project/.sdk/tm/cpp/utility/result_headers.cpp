#include "result_headers.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

ResultPtr resultHeaders(CtxPtr ctx) {
  ResponsePtr response = ctx->response;
  ResultPtr result = ctx->result;

  if (result) {
    if (response && response->headers.is_map()) {
      result->headers = response->headers;
    } else {
      result->headers = vmap();
    }
  }
  return result;
}

}  // namespace util
}  // namespace sdk
