#include "result_basic.hpp"

#include <string>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// A 401 or 403 to a request the auth step marked as sent without a
// credential names the options the scheme takes that the client has not set,
// or says auth is switched off. No mark, no hint.
std::string credentialHint(CtxPtr ctx, int64_t status) {
  auto found = ctx->out.extra.find("credential");
  Value mark = ctx->out.extra.end() == found ? Value::undef() : found->second;
  Value needs = getp(mark, "needs");
  size_t count = needs.is_list() ? needs.as_list()->size() : 0;
  if ((401 != status && 403 != status) || !is_false(getp(mark, "sent")) || 0 == count) {
    return "";
  }
  if (is_true(getp(mark, "off"))) {
    return ": auth is switched off for this client";
  }
  Value unset = getp(mark, "unset");
  size_t left = unset.is_list() ? unset.as_list()->size() : 0;
  if (0 == left) {
    return "";
  }
  std::string named;
  for (const auto& name : *unset.as_list()) {
    named += (named.empty() ? "" : " and ") + Struct::stringify(name);
  }
  return ": the " + named + (1 < left ? " options are" : " option is") + " not set";
}

}  // namespace

ResultPtr resultBasic(CtxPtr ctx) {
  ResponsePtr response = ctx->response;
  ResultPtr result = ctx->result;

  if (result && response) {
    result->status = response->status;
    result->statusText = response->statusText;

    if (result->status >= 400) {
      std::string msg = "request: " + std::to_string(result->status) + ": " + result->statusText +
        credentialHint(ctx, result->status);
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
