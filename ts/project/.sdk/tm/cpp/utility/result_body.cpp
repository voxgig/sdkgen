#include "result_body.hpp"

#include <cctype>
#include <string>

#include "media.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

constexpr size_t PREVIEW_LENGTH = 160;

std::string cleanText(CtxPtr ctx, const std::string& s) {
  if (!ctx->utility || !ctx->utility->clean) return s;
  Value v = ctx->utility->clean(ctx, Value(s));
  return v.is_string() ? v.as_string() : s;
}

// Cleaned whole: a secret the bound would split could leave its prefix.
std::string preview(CtxPtr ctx, const Value& text) {
  std::string raw = text.is_string() ? text.as_string() : Struct::stringify(text);
  std::string flat;
  bool space = false;
  for (unsigned char c : raw) {
    if (std::isspace(c)) {
      space = !flat.empty();
      continue;
    }
    if (space) {
      flat += ' ';
      space = false;
    }
    flat += static_cast<char>(c);
  }
  flat = cleanText(ctx, flat);
  size_t points = 0;
  size_t end = 0;
  for (; end < flat.size(); end++) {
    if ((static_cast<unsigned char>(flat[end]) & 0xC0) == 0x80) continue;
    if (PREVIEW_LENGTH == points) break;
    points++;
  }
  return end < flat.size() ? flat.substr(0, end) + "..." : flat;
}

}  // namespace

ResultPtr resultBody(CtxPtr ctx) {
  ResponsePtr response = ctx->response;
  ResultPtr result = ctx->result;

  if (result) {
    if (response && isRawResponse(ctx->point) && ctx->utility->codec.raw && !result->err &&
        !response->err && result->status < 400) {
      ctx->utility->codec.raw(ctx);
      return result;
    }
    if (response && response->jsonFunc && !is_nullish(response->body)) {
      result->body = response->jsonFunc();
    }
    if (response && response->body.is_string()) result->text = response->body;
    if (response && response->unreadable) {
      Value sent = ctx->spec ? ctx->spec->headers : Value::undef();
      result->err = unreadableBody(ctx, result->status, result->headers, response->body, sent,
        result->err);
    }
  }
  return result;
}

// A body that is not JSON. An HTTP failure keeps its own error, with the
// response described; otherwise the code tells a wrong content type from
// malformed JSON.
SdkErrorPtr unreadableBody(CtxPtr ctx, int status, const Value& headers, const Value& text,
                           const Value& sent, SdkErrorPtr failed) {
  std::string type = headerValue(headers, "content-type");
  std::string agent = cleanText(ctx, headerValue(sent, "user-agent"));
  std::string detail = "HTTP " + std::to_string(status) + ", content-type " +
    (type.empty() ? std::string("none") : type) + ", user-agent " +
    (agent.empty() ? std::string("transport default") : agent);

  // Only text is quoted: bytes are a file's.
  if (!is_nullish(text) && !isBinaryResponse(ctx->point, type)) {
    detail += ", body: " + preview(ctx, text);
  }

  if (failed) {
    failed->msg += " (" + detail + ")";
    return failed;
  }
  if (type.empty() || lowerOf(type).find("json") != std::string::npos) {
    return ctx->makeError("response_json_invalid", "response: body is not valid JSON (" + detail + ")");
  }
  return ctx->makeError("response_content_type",
    "response: expected JSON, got " + type + " (" + detail + ")");
}

}  // namespace util
}  // namespace sdk
