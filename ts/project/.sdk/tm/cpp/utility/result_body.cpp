#include "result_body.hpp"

#include <algorithm>
#include <string>

#include "binary.hpp"
#include "media.hpp"
#include "transfer.hpp"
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
    if (ascii::space(c)) {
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

constexpr std::size_t ERROR_BODY_MAX = 65536;

void errorPreview(CtxPtr ctx, const ResponsePtr& response) {
  std::string text;
  try {
    while (text.size() < ERROR_BODY_MAX) {
      std::string chunk = response->readChunk(ctx);
      if (chunk.empty()) break;
      text += chunk;
    }
  } catch (const SdkErrorPtr&) {
  }
  if (ERROR_BODY_MAX < text.size()) text.resize(ERROR_BODY_MAX);
  response->cancelBody();
  response->body = Value(text);
  Value parsed = parseJson(text);
  if (parsed.is_null() && "null" != trimmed(text)) parsed = Value::undef();
  response->jsonFunc = [parsed]() { return parsed; };
}

// Whether a transport's json failed at its text. C++ has no JSON parser of its
// own, and each library names JSON in what it throws.
bool isJsonError(std::exception_ptr raised) {
  try {
    std::rethrow_exception(raised);
  } catch (const std::exception& err) {
    return lowerOf(err.what()).find("json") != std::string::npos;
  } catch (...) {
    return false;
  }
}

// An event stream's text as the record. JSON sent under this type is read as JSON.
void readEvents(CtxPtr ctx) {
  ResponsePtr response = ctx->response;
  ResultPtr result = ctx->result;
  Value given = Value::undef();
  try {
    if (response->jsonFunc) given = response->jsonFunc();
  } catch (...) {
    std::exception_ptr raised = std::current_exception();
    if (!isJsonError(raised)) {
      throw bodyError(ctx, result->status, result->headers, Value::undef(), nullptr, raised);
    }
  }
  if (!is_nullish(given)) {
    result->body = given;
    if (response->body.is_string()) result->text = response->body;
    return;
  }
  Value text = readText(ctx);
  result->body = vmap({ { RAW_BODY, text } });
  result->text = text;
}

}  // namespace

SdkErrorPtr bodyTooLarge(CtxPtr ctx, const std::string& code, std::size_t max,
                         const std::string& declared) {
  return ctx->makeError(code, "response: body " + (declared.empty() ? std::string("is longer than")
    : "of " + declared + " bytes exceeds") + " " + optionPath("limit.buffer") + " (" +
    std::to_string(max) + " bytes)");
}

// Refused past the bound by its declared length, then by its count. A list is
// the body in chunks.
Value readText(CtxPtr ctx) {
  const std::string code = "response_too_large";
  std::size_t max = maxBuffer(ctx);
  ResponsePtr response = ctx->response;
  std::string length = headerValue(response->headers, "content-length");
  std::size_t from = length.find_first_not_of(" \t");
  std::size_t to = length.find_last_not_of(" \t");
  length = std::string::npos == from ? "" : length.substr(from, to - from + 1);
  bool digits = !length.empty() && std::all_of(length.begin(), length.end(),
    [](char c) { return ascii::digit(c); });
  if (digits) {
    std::string trimmed = length.substr(std::min(length.find_first_not_of('0'), length.size() - 1));
    std::string bound = std::to_string(max);
    if (trimmed.size() > bound.size() || (trimmed.size() == bound.size() && trimmed > bound)) {
      throw bodyTooLarge(ctx, code, max, trimmed);
    }
  }
  const Value& body = response->body;
  std::string bytes;
  if (body.is_list()) {
    auto chunks = body.as_list();
    for (const Value& chunk : *chunks) {
      bytes += chunk.is_string() ? chunk.as_string() : Struct::jsonify(chunk);
    }
  } else if (body.is_string()) {
    bytes = body.as_string();
  } else if (!is_nullish(body)) {
    bytes = Struct::jsonify(body);
  }
  if (max < bytes.size()) throw bodyTooLarge(ctx, code, max, "");
  return Value(bytes);
}

bool isEventAnswer(CtxPtr ctx, int status, const Value& headers) {
  return !(ctx->op && "list" == ctx->op->name) && !isRawResponse(ctx->point) &&
    isEventStream(status, headers);
}

bool isEventRecord(CtxPtr ctx) {
  return ctx->result && ctx->response && getp(ctx->result->body, RAW_BODY).is_string() &&
    isEventAnswer(ctx, ctx->result->status, ctx->response->headers);
}

ResultPtr resultBody(CtxPtr ctx) {
  ResponsePtr response = ctx->response;
  ResultPtr result = ctx->result;

  if (result) {
    if (response && isRawResponse(ctx->point) && ctx->utility->codec.raw && !result->err &&
        !response->err && result->status < 400) {
      ctx->utility->codec.raw(ctx);
      return result;
    }
    // An error answer to a file point is read to a bound for its preview;
    // the rest is let go.
    if (response && isRawResponse(ctx->point) && is_true(getp(getp(ctx->point, "response"), "binary")) &&
        400 <= result->status && response->stream.is_injector()) {
      errorPreview(ctx, response);
    }
    if (response && !result->err && !is_nullish(response->body) &&
        isEventAnswer(ctx, result->status, response->headers)) {
      readEvents(ctx);
      return result;
    }
    Value sent = ctx->spec ? ctx->spec->headers : Value::undef();
    bool read = true;
    if (response && response->jsonFunc && (!is_nullish(response->body) || response->jsonOnly)) {
      try {
        result->body = response->jsonFunc();
      } catch (...) {
        read = false;
        result->err = bodyError(ctx, result->status, result->headers, sent, result->err,
          std::current_exception());
      }
    } else if (response && result->err) {
      response->cancelBody();
    }
    if (response && response->body.is_string()) result->text = response->body;
    if (response && response->unreadable && read) {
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

// What a transport's json threw, as a call reports it. A failure that is not
// JSON's is a body that stopped before its end, whose message can carry a value.
SdkErrorPtr bodyError(CtxPtr ctx, int status, const Value& headers, const Value& sent,
                      SdkErrorPtr failed, std::exception_ptr raised) {
  if (isJsonError(raised)) return unreadableBody(ctx, status, headers, Value::undef(), sent, failed);
  if (failed) return failed;
  try {
    std::rethrow_exception(raised);
  } catch (const SdkErrorPtr& err) {
    return err;
  } catch (...) {
  }
  std::string type = headerValue(headers, "content-type");
  return ctx->makeError("response_body_read", "response: body could not be read (HTTP " +
    std::to_string(status) + ", content-type " + (type.empty() ? std::string("none") : type) + ")");
}

}  // namespace util
}  // namespace sdk
