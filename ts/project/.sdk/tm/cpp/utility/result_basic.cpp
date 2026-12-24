#include "result_basic.hpp"

#include <string>
#include <vector>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// A 401 or 403 to a request the auth step marked as sent without a
// credential names the options the set takes that the client has not set, and
// the feature it needed, or says auth is switched off. No mark, no hint.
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
  std::vector<std::string> unset;
  Value listed = getp(mark, "unset");
  if (listed.is_list()) {
    for (const auto& name : *listed.as_list()) unset.push_back(Struct::stringify(name));
  }
  std::string named;
  for (size_t i = 0; i < unset.size(); i++) {
    std::string sep = 0 == i ? "" : 2 < unset.size() && i + 1 < unset.size() ? ", " : " and ";
    named += sep + unset[i];
  }
  std::vector<std::string> missing;
  if (!unset.empty()) {
    missing.push_back("the " + named + (1 < unset.size() ? " options are" : " option is") + " not set");
  }
  Value feature = getp(mark, "feature");
  if (feature.is_string()) missing.push_back("the " + feature.as_string() + " feature is not active");
  std::string out;
  for (const auto& part : missing) {
    out += (out.empty() ? ": " : 1 < unset.size() ? ", and " : " and ") + part;
  }
  return out;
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
