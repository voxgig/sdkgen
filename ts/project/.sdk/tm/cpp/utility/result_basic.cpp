#include "result_basic.hpp"

#include <string>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

ResultPtr resultBasic(CtxPtr ctx) {
  ResponsePtr response = ctx->response;
  ResultPtr result = ctx->result;

  if (result && response) {
    result->status = response->status;
    result->statusText = response->statusText;

    if (result->status >= 400) {
      std::string msg = "request: " + std::to_string(result->status) + ": " + result->statusText;
      if (result->err) {
        std::string prevmsg = result->err->getMessage();
        result->err = ctx->makeError("request_status", prevmsg + ": " + msg);
      } else {
        result->err = ctx->makeError("request_status", msg);
      }
    } else if (response->err) {
      result->err = response->err;
    }
  }

  return result;
}

}  // namespace util
}  // namespace sdk
