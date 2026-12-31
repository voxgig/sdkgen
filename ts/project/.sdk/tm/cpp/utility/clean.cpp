#include "clean.hpp"

#include <algorithm>
#include <cmath>
#include <map>
#include <mutex>
#include <optional>
#include <set>
#include <shared_mutex>
#include <string_view>
#include <unordered_set>

#include "media.hpp"
#include "option.hpp"
#include "../core/schema.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, -1 where there
// is none, and the ones that name no host, which are told by standing alone.
struct CleanLinks {
  std::vector<std::string> urls;
  std::vector<std::ptrdiff_t> inner;
  std::set<std::string, std::less<>> alone;
};

namespace {

using LinksPtr = std::shared_ptr<const CleanLinks>;

constexpr std::size_t NOWHERE = std::string_view::npos;
constexpr int MAXDEPTH = 32;
// How deep JSON is followed inside JSON strings. Each level is written back
// with its escapes escaped, so one more level can double the text.
constexpr int MAXNEST = 8;
constexpr const char* CIRCULAR = "[circular]";

// The key of what stands in for a body of bytes; its value is the kind.
constexpr const char* BINARY = "binary$";

// The letters that escape a character in a JSON string, and what each says.
constexpr std::string_view ESCAPES = "\"\\/bfnrt";
constexpr std::string_view CONTROLS = "\"\\/\b\f\n\r\t";

// The search of a text for held links stays linear while no link holds more
// URLs than this.
constexpr std::size_t MOST_URLS = 8;

// What one clean masks by.
struct CleanConfig {
  bool active = true;
  std::vector<std::string> keys;
  std::vector<std::string> values;
  std::string mask;
  std::size_t hint = 0;
  LinksPtr links;
};

// What stands in a text from one place to another, and what to write there.
struct CleanSpan {
  std::size_t from;
  std::size_t to;
  std::string clear;
};

std::string normkey(const std::string& key) {
  std::string out;
  for (char c : key) {
    if ('-' == c || '_' == c) continue;
    out.push_back(ascii::lower(c));
  }
  return out;
}

// The names a list of keys gives, each as a key is compared.
std::vector<std::string> cleanKeys(const Value& keys) {
  std::vector<std::string> out;
  for (const auto& k : cleanStrings(keys)) {
    std::string nk = normkey(k);
    if (!nk.empty()) out.push_back(nk);
  }
  return out;
}

long long count(const Value& v, long long dflt) {
  double n = v.is_number() ? v.as_double() : -1;
  return 0 <= n && n == std::floor(n) ? static_cast<long long>(n) : dflt;
}

// The shortest text that the registry takes for a secret.
std::size_t least(const Value& block) {
  return static_cast<std::size_t>(count(getp(block, "min"), 4));
}

bool isActive(const Value& block) { return !is_false(getp(block, "active")); }

const void* nodeId(const Value& node) {
  return node.is_list() ? static_cast<const void*>(node.as_list().get())
                        : static_cast<const void*>(node.as_map().get());
}

std::size_t pastSpace(std::string_view text, std::size_t at) {
  while (at < text.size() && static_cast<unsigned char>(text[at]) <= ' ') at++;
  return at;
}

// Past the JSON string that begins at `at`.
std::size_t stringEnd(std::string_view text, std::size_t at) {
  for (std::size_t i = at + 1; i < text.size(); i++) {
    if ('\\' == text[i]) i++;
    else if ('"' == text[i]) return i + 1;
  }
  return text.size();
}

// Past the JSON value that begins at `at`, a list or a map whole.
std::size_t valueEnd(std::string_view text, std::size_t at) {
  std::size_t depth = 0;
  for (std::size_t i = at; i < text.size(); i++) {
    const char c = text[i];
    if ('"' == c) {
      i = stringEnd(text, i) - 1;
      if (0 == depth) return i + 1;
    } else if ('{' == c || '[' == c) {
      depth++;
    } else if ('}' == c || ']' == c) {
      if (0 == depth) return i;
      if (0 == --depth) return i + 1;
    } else if (0 == depth && (',' == c || static_cast<unsigned char>(c) <= ' ')) {
      return i;
    }
  }
  return text.size();
}

// Where the value of a JSON field begins, for a name that ends at `end`.
std::size_t fieldValue(std::string_view text, std::size_t end) {
  const std::size_t colon = pastSpace(text, end);
  return colon < text.size() && ':' == text[colon] ? pastSpace(text, colon + 1) : NOWHERE;
}

// The code that `u` and its digits stand for, where a text begins with them.
std::optional<unsigned> escapedCode(std::string_view text) {
  if (text.size() < 5 || 'u' != text[0]) return std::nullopt;
  unsigned code = 0;
  for (char c : text.substr(1, 4)) {
    if (!ascii::xdigit(c)) return std::nullopt;
    code = code << 4 | static_cast<unsigned>(ascii::digit(c) ? c - '0' : ascii::lower(c) - 'a' + 10);
  }
  return code;
}

void utf8(std::string& out, unsigned code) {
  const auto more = [&out, code](int shift) { out += static_cast<char>(0x80 | (code >> shift & 0x3F)); };
  if (code < 0x80) {
    out += static_cast<char>(code);
  } else if (code < 0x800) {
    out += static_cast<char>(0xC0 | code >> 6);
  } else if (code < 0x10000) {
    out += static_cast<char>(0xE0 | code >> 12);
    more(6);
  } else {
    out += static_cast<char>(0xF0 | code >> 18);
    more(12);
    more(6);
  }
  if (0x80 <= code) more(0);
}

// What stands between the quotes of a JSON string, as it says it; nothing where
// it is no JSON. Half of a surrogate pair stays, as the bytes UTF-8 would give
// it, so that quote can write it back.
std::optional<std::string> unescape(std::string_view body) {
  std::string out;
  if (NOWHERE == body.find('\\')) return out.assign(body);
  out.reserve(body.size());
  for (std::size_t at = 0; at < body.size(); at++) {
    if (static_cast<unsigned char>(body[at]) < ' ' || '"' == body[at]) return std::nullopt;
    if ('\\' != body[at]) {
      out += body[at];
      continue;
    }
    const std::string_view rest = body.substr(at + 1);
    const std::size_t plain = rest.empty() ? NOWHERE : ESCAPES.find(rest[0]);
    if (NOWHERE != plain) {
      out += CONTROLS[plain];
      at++;
      continue;
    }
    std::optional<unsigned> code = escapedCode(rest);
    if (!code) return std::nullopt;
    at += 5;
    const bool pair = 0xD800 == (*code & 0xFC00) && 5 < rest.size() && '\\' == rest[5];
    const std::optional<unsigned> low = pair ? escapedCode(rest.substr(6)) : std::nullopt;
    if (low && 0xDC00 == (*low & 0xFC00)) {
      code = 0x10000 + ((*code & 0x3FF) << 10) + (*low & 0x3FF);
      at += 6;
    }
    utf8(out, *code);
  }
  return out;
}

// What a JSON string says; nothing where the text is no whole one.
std::optional<std::string> unquote(std::string_view token) {
  if (token.size() < 2 || '"' != token.front() || '"' != token.back()) return std::nullopt;
  return unescape(token.substr(1, token.size() - 2));
}

// A JSON string as JSON.stringify writes it.
std::string quote(std::string_view text) {
  std::string out = "\"";
  const auto coded = [&out](unsigned code) {
    out += "\\u";
    for (int shift = 12; 0 <= shift; shift -= 4) out += "0123456789abcdef"[code >> shift & 0xF];
  };
  for (std::size_t at = 0; at < text.size(); at++) {
    const unsigned char c = static_cast<unsigned char>(text[at]);
    const std::size_t plain = CONTROLS.find(text[at]);
    if (NOWHERE != plain && '/' != c) {
      out += '\\';
      out += ESCAPES[plain];
    } else if (c < ' ') {
      coded(c);
    } else if (0xED == c && at + 2 < text.size() && 0xA0 == (text[at + 1] & 0xE0)) {
      coded(0xD000u | (text[at + 1] & 0x3Fu) << 6 | (text[at + 2] & 0x3Fu));
      at += 2;
    } else {
      out += text[at];
    }
  }
  return out + '"';
}

// What stands between a string's quotes, the last of which a cut text lacks.
std::string_view between(std::string_view token) {
  token.remove_prefix(1);
  if (!token.empty() && '"' == token.back()) token.remove_suffix(1);
  return token;
}

// Without the escape that the end of a text cuts short.
std::string_view uncut(std::string_view token) {
  const std::size_t at = token.rfind('\\');
  if (NOWHERE == at) return token;
  const std::string_view rest = token.substr(at + 1);
  const bool cut = rest.empty() || (rest.size() < 5 && 'u' == ascii::lower(rest[0]) &&
    std::all_of(rest.begin() + 1, rest.end(), ascii::xdigit));
  return cut ? token.substr(0, at) : token;
}

// As unquote, for a string that may run past the end of its text.
std::optional<std::string> unquoteCut(std::string_view token) {
  std::optional<std::string> held = unquote(token);
  if (!held) held = unescape(token.substr(1));
  if (!held) held = unescape(uncut(token).substr(1));
  return held;
}

// What a text states, as JSON does, for each field of these names, however it
// spells them.
std::vector<std::string> fieldTexts(std::string_view text, const std::set<std::string>& names) {
  std::vector<std::string> out;
  std::size_t next = 0;
  for (std::size_t at = text.find('"'); NOWHERE != at; at = text.find('"', std::max(at + 1, next - 1))) {
    next = stringEnd(text, at);
    const std::size_t from = fieldValue(text, next);
    if (NOWHERE == from || text.size() <= from || '"' != text[from]) continue;
    const std::optional<std::string> name = unquote(text.substr(at, next - at));
    if (!name || 0 == names.count(*name)) continue;
    const std::string_view stated = text.substr(from, stringEnd(text, from) - from);
    if (std::optional<std::string> held = unquoteCut(stated)) out.push_back(*std::move(held));
  }
  return out;
}

// The encoded forms a value travels in: Basic and Bearer both carry base64,
// a query credential is percent-encoded, and a JSON dump escapes it.
std::vector<std::string> forms(const std::string& value) {
  std::vector<std::string> out{value};
  auto add = [&out](const std::string& s) {
    if (!s.empty() && std::find(out.begin(), out.end(), s) == out.end()) out.push_back(s);
  };
  add(cleanBase64(value));
  add(Struct::escurl(Value(value)));
  add(std::string(between(quote(value))));
  return out;
}

// The list with a value and its encoded forms, longest first, so a prefix of
// one value cannot break another. A new list where it grows: another thread, or
// a copy of the call, may be reading the one given.
Value cleanRegister(const Value& values, std::size_t min, const Value& value) {
  if (!value.is_string() || value.as_string().size() < min) return values;
  std::vector<Value> added;
  for (const auto& form : forms(value.as_string())) {
    if (min <= form.size() && !cleanKnown(values, form)) added.push_back(Value(form));
  }
  if (added.empty()) return values;
  Value next = vlist();
  auto& list = *next.as_list();
  if (values.is_list()) list = *values.as_list();
  list.insert(list.end(), added.begin(), added.end());
  std::stable_sort(list.begin(), list.end(), [](const Value& a, const Value& b) {
    return a.as_string().size() > b.as_string().size();
  });
  return next;
}

// What this call alone masks, beside the client's registry.
Value ownValues(const CtxPtr& ctx) {
  const auto own = ctx->out.extra.find("clean");
  return ctx->out.extra.end() == own ? Value::undef() : own->second;
}

CleanConfig readConfig(const Value& block) {
  static const LinksPtr none = std::make_shared<const CleanLinks>();
  CleanConfig cfg;
  cfg.active = isActive(block);
  cfg.keys = cleanStrings(getp(block, "keys"));
  cfg.values = cleanStrings(cleanValues(block));
  cfg.mask = as_str(getp(block, "mask"), "[redacted]");
  cfg.hint = static_cast<std::size_t>(count(getp(block, "hint"), 0));
  cfg.links = none;
  return cfg;
}

// The client's registry, and what this call alone masks beside it.
CleanConfig callConfig(const CtxPtr& ctx) {
  CleanConfig cfg = readConfig(cleanConfig(ctx));
  if (!ctx) return cfg;
  const std::vector<std::string> own = cleanStrings(ownValues(ctx));
  cfg.values.insert(cfg.values.end(), own.begin(), own.end());
  std::stable_sort(cfg.values.begin(), cfg.values.end(),
    [](const std::string& a, const std::string& b) { return a.size() > b.size(); });
  cfg.links = callLinks(ctx);
  return cfg;
}

// Whether a URL begins a text, its scheme in any case: as it stands,
// percent-encoded or in base64.
bool startsUrl(std::string_view text) {
  const auto among = [text](std::size_t at, std::string_view set) {
    return at < text.size() && NOWHERE != set.find(ascii::lower(text[at]));
  };
  const auto begins = [text](std::size_t at, std::string_view start) {
    return at + start.size() <= text.size() && std::equal(start.begin(), start.end(), text.begin() + at,
      [](char want, char c) { return ascii::lower(want) == ascii::lower(c); });
  };
  if (begins(0, "http")) {
    const std::size_t rest = among(4, "s") ? 5 : 4;
    return begins(rest, "://") || begins(rest, "%3A%2F%2F");
  }
  return among(0, "as") && among(1, "hf") && among(2, "r") && among(3, "0u") && among(4, "cu") &&
    (begins(5, "dovl") || (among(5, "hf") && begins(6, "m6ly")));
}

std::vector<std::size_t> urlStarts(std::string_view text) {
  std::vector<std::size_t> starts;
  for (std::size_t at = 0; at < text.size(); at++) {
    if (startsUrl(text.substr(at))) starts.push_back(at);
  }
  return starts;
}

// In order, what one URL begins with stands before it, so the nearest before it
// that it begins with is the longest.
void sortLinks(CleanLinks& links, const std::set<std::string, std::less<>>& held) {
  links.urls.assign(held.begin(), held.end());
  for (const std::string& url : links.urls) {
    std::ptrdiff_t at = static_cast<std::ptrdiff_t>(links.inner.size()) - 1;
    while (0 <= at && 0 != url.compare(0, links.urls[at].size(), links.urls[at])) at = links.inner[at];
    links.inner.push_back(at);
  }
}

// The longest URL held that a text begins with, or none. Where the last in
// order that is not after the text is no such URL, each that is one begins it
// too.
std::string_view linkAt(const CleanLinks& links, std::string_view text) {
  const auto after = std::upper_bound(links.urls.begin(), links.urls.end(), text,
    [](std::string_view given, std::string_view url) { return given < url; });
  std::ptrdiff_t at = after - links.urls.begin() - 1;
  if (at < 0) return {};
  const std::string& last = links.urls[at];
  const std::size_t same = static_cast<std::size_t>(
    std::mismatch(last.begin(), last.end(), text.begin(), text.end()).first - last.begin());
  while (0 <= at && same < links.urls[at].size()) at = links.inner[at];
  return at < 0 ? std::string_view() : links.urls[at];
}

std::string maskValue(const CleanConfig& cfg, std::string_view value) {
  if (0 == cfg.hint || characters(value) <= 2 * cfg.hint) return cfg.mask;
  std::size_t at = value.size();
  for (std::size_t left = cfg.hint; 0 < left;) {
    if (0x80 != (value[--at] & 0xC0)) left--;
  }
  return cfg.mask + std::string(value.substr(at));
}

bool sensitiveKey(const std::vector<std::string>& keys, const std::string& key) {
  const std::string nk = normkey(key);
  return std::any_of(keys.begin(), keys.end(),
    [&nk](const std::string& k) { return NOWHERE != nk.find(k); });
}

std::string cleanString(const CleanConfig& cfg, const std::string& text, int nest = 0);

// A text with what each span says in its place, in order.
std::string written(const std::string& text, const std::vector<CleanSpan>& spans) {
  std::string out;
  std::size_t at = 0;
  for (const CleanSpan& span : spans) {
    out.append(text, at, span.from - at).append(span.clear);
    at = span.to;
  }
  return out.append(text, at);
}

// Where a registered value stands in a text.
std::vector<CleanSpan> valueSpans(const CleanConfig& cfg, const std::string& text,
                                  const std::string& value) {
  std::vector<CleanSpan> spans;
  if (value.empty()) return spans;
  for (std::size_t at = text.find(value); NOWHERE != at; at = text.find(value, at + value.size())) {
    spans.push_back({ at, at + value.size(), maskValue(cfg, value) });
  }
  return spans;
}

// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
std::string maskSpans(const CleanConfig& cfg, const std::string& text, std::vector<CleanSpan> spans) {
  if (spans.empty()) return text;
  for (const auto& value : cfg.values) {
    for (auto& span : valueSpans(cfg, text, value)) spans.push_back(std::move(span));
  }
  std::stable_sort(spans.begin(), spans.end(), [](const CleanSpan& a, const CleanSpan& b) {
    return a.from == b.from ? b.to < a.to : a.from < b.from;
  });
  std::vector<CleanSpan> merged;
  for (auto& span : spans) {
    if (merged.empty() || merged.back().to <= span.from) {
      merged.push_back(std::move(span));
    } else if (merged.back().to < span.to) {
      merged.back().to = span.to;
      merged.back().clear = cfg.mask;
    }
  }
  return written(text, merged);
}

std::vector<CleanSpan> linkSpans(const CleanConfig& cfg, std::string_view text) {
  std::vector<CleanSpan> spans;
  if (cfg.links->urls.empty()) return spans;
  for (std::size_t at : urlStarts(text)) {
    const std::string_view link = linkAt(*cfg.links, text.substr(at));
    if (!link.empty()) spans.push_back({ at, at + link.size(), maskValue(cfg, link) });
  }
  return spans;
}

// Whether an escape in a JSON string can hide what it says from a search of
// the text.
bool isEscaped(std::string_view token) {
  for (std::size_t at = 0; NOWHERE != (at = token.find('\\', at)) && at + 1 < token.size(); at++) {
    if (NOWHERE != std::string_view("\"/u\\").find(token[at + 1])) return true;
  }
  return false;
}

// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
std::vector<CleanSpan> fieldSpans(const CleanConfig& cfg, std::string_view text, int nest) {
  std::vector<CleanSpan> spans;
  std::map<std::string_view, bool> named;
  std::size_t masked[2] = { 0, 0 };
  std::size_t reading = 0;
  std::size_t next = 0;
  for (std::size_t at = text.find('"'); NOWHERE != at; at = text.find('"', std::max(at + 1, next - 1))) {
    next = stringEnd(text, at);
    const std::string_view token = text.substr(at, next - at);
    const std::size_t from = fieldValue(text, next);
    if (NOWHERE != from && masked[reading] <= from) {
      auto secret = named.find(token);
      if (named.end() == secret) {
        const std::optional<std::string> name = unquote(token);
        secret = named.emplace(token, name && sensitiveKey(cfg.keys, *name)).first;
      }
      if (secret->second) {
        const std::size_t to = valueEnd(text, from);
        masked[reading] = to;
        const std::string_view value = text.substr(from, to - from);
        if (!value.empty() && "null" != value) {
          const std::optional<std::string> held = unquote(value);
          spans.push_back({ from, to, quote(held ? maskValue(cfg, *held) : cfg.mask) });
        }
      }
    }
    if (isEscaped(token)) {
      if (const std::optional<std::string> held = unquoteCut(token)) {
        const std::string clear = nest < MAXNEST ? cleanString(cfg, *held, nest + 1) : cfg.mask;
        if (*held != clear) spans.push_back({ at, next, quote(clear) });
      }
    }
    const std::string_view link = between(token);
    if (cfg.links->alone.end() != cfg.links->alone.find(link)) {
      spans.push_back({ at + 1, at + 1 + link.size(), maskValue(cfg, link) });
    }
    reading = 1 - reading;
  }
  return spans;
}

std::string cleanString(const CleanConfig& cfg, const std::string& text, int nest) {
  if (0 < cfg.links->alone.count(text)) return maskValue(cfg, text);
  std::vector<CleanSpan> spans = fieldSpans(cfg, text, nest);
  for (auto& span : linkSpans(cfg, text)) spans.push_back(std::move(span));
  std::string out = maskSpans(cfg, text, std::move(spans));
  for (const auto& value : cfg.values) {
    const std::vector<CleanSpan> found = valueSpans(cfg, out, value);
    if (!found.empty()) out = written(out, found);
  }
  return out;
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
std::string cleanName(const CleanConfig& cfg, const Value& out, const std::string& key) {
  std::string name = cleanString(cfg, key);
  if (name == key || !out.as_map()->contains(name)) return name;
  int i = 1;
  while (out.as_map()->contains(name + "#" + std::to_string(i))) i++;
  return name + "#" + std::to_string(i);
}

// Where the live bodies of this call that are bytes are held, each with its
// type. Handles, so a body is compared in place, never copied.
struct BinaryBodies {
  SpecPtr spec;
  Value reqdata = Value::undef();
  Value lifted = Value::undef();
  Value media = Value::undef();
  ResponsePtr response;
  Value type = Value::undef();
};

// Whether an encoded body of this point can carry a file: a multipart body,
// and a form body with a binary field.
bool encodedBinary(const Value& body) {
  std::string kind = as_str(getp(body, "kind"));
  if ("multipart" == kind) return true;
  if ("form" != kind || !getp(body, "fields").is_list()) return false;
  for (const auto& f : *getp(body, "fields").as_list()) {
    if (is_true(getp(f, "binary"))) return true;
  }
  return false;
}

// The request body of a point the model marks binary, an encoded body that
// can carry a file, and a response body that is bytes. The body is a string
// here, so the point's kind is what tells it is bytes. A string shorter than
// the registry accepts is not told from ordinary text.
BinaryBodies binaryBodies(CtxPtr ctx) {
  BinaryBodies bin;
  if (!ctx) return bin;
  Value body = getp(ctx->point, "body");
  bool encoded = encodedBinary(body) && ctx->spec;
  bool sent = encoded || (isRawRequest(ctx->point) && is_true(getp(body, "binary")));
  std::string type = ctx->response ? headerValue(ctx->response->headers, "content-type") : "";
  bool answered = ctx->response && isBinaryResponse(ctx->point, type);
  if (!sent && !answered) return bin;
  size_t min = least(cleanConfig(ctx));
  auto longEnough = [min](const Value* live) {
    return nullptr != live && live->is_string() && min <= live->as_string().size();
  };
  if (sent) {
    if (ctx->spec && longEnough(&ctx->spec->body)) bin.spec = ctx->spec;
    if (ctx->reqdata.is_map() && longEnough(ctx->reqdata.as_map()->find(RAW_BODY))) {
      bin.reqdata = ctx->reqdata;
    }
    if (ctx->lifted.is_map() && longEnough(ctx->lifted.as_map()->find(RAW_BODY))) {
      bin.lifted = ctx->lifted;
    }
    bin.media = getp(body, "media");
    if (encoded) {
      std::string sentType = headerValue(ctx->spec->headers, "content-type");
      bin.media = sentType.empty() ? Value::undef() : Value(sentType);
    }
  }
  if (answered && longEnough(&ctx->response->body)) {
    bin.response = ctx->response;
    if (!type.empty()) bin.type = Value(type);
  }
  return bin;
}

bool isRequestBody(const BinaryBodies& bin, const std::string& text) {
  if (bin.spec && bin.spec->body.is_string() && bin.spec->body.as_string() == text) return true;
  for (const Value* held : { &bin.reqdata, &bin.lifted }) {
    if (!held->is_map()) continue;
    const Value* given = held->as_map()->find(RAW_BODY);
    if (nullptr != given && given->is_string() && given->as_string() == text) return true;
  }
  return false;
}

// The response's body, and the result's text read from it.
bool isResponseBody(const BinaryBodies& bin, const std::string& text) {
  return bin.response && bin.response->body.is_string() && bin.response->body.as_string() == text;
}

// Bytes are described, never copied (ADR-006). The value union has no
// variant for bytes: a string is bytes only as a live body, by equal
// content. A response read as text does not say how many bytes it was, so
// it is not sized. Undef when val is no live body.
Value describeBinary(const BinaryBodies& bin, const Value& val) {
  if (!val.is_string()) return Value::undef();
  bool sent = isRequestBody(bin, val.as_string());
  if (!sent && !isResponseBody(bin, val.as_string())) return Value::undef();
  Value desc = vmap();
  map_put(desc, BINARY, Value("bytes"));
  if (sent) map_put(desc, "size", Value(static_cast<long long>(val.as_string().size())));
  const Value& type = sent ? bin.media : bin.type;
  if (type.is_string()) map_put(desc, "type", type);
  return desc;
}

Value plain(const CleanConfig& cfg, const BinaryBodies& bin, const Value& val, int depth,
            std::vector<const void*>& seen);

// A plain-data copy of what is about to leave: functions are dropped,
// cycles are cut, and no live container is shared with the copy - masking
// the copy must never mask the pipeline's own spec.
Value snapshot(const CleanConfig& cfg, const BinaryBodies& bin, const Value& val, const std::string* key,
               int depth, std::vector<const void*>& seen) {
  if (val.is_undef() || val.is_null()) return val;

  const bool secret = nullptr != key && sensitiveKey(cfg.keys, *key);
  if (val.is_string()) {
    if (secret) return Value(maskValue(cfg, val.as_string()));
    Value desc = describeBinary(bin, val);
    return desc.is_undef() ? Value(cleanString(cfg, val.as_string())) : desc;
  }

  if (val.is_func() || val.is_sentinel()) return Value::undef();

  if (!val.is_node()) return secret ? Value(cfg.mask) : val;

  const void* id = nodeId(val);
  if (MAXDEPTH <= depth || std::find(seen.begin(), seen.end(), id) != seen.end()) {
    return Value(CIRCULAR);
  }

  if (secret) return Value(cfg.mask);

  seen.push_back(id);
  Value out;
  if (val.is_list()) {
    out = vlist();
    for (const auto& item : *val.as_list()) {
      Value v = snapshot(cfg, bin, item, nullptr, depth + 1, seen);
      if (!v.is_undef()) out.as_list()->push_back(v);
    }
  } else {
    out = plain(cfg, bin, val, depth, seen);
  }
  seen.pop_back();
  return out;
}

Value plain(const CleanConfig& cfg, const BinaryBodies& bin, const Value& val, int depth,
            std::vector<const void*>& seen) {
  Value out = vmap();
  for (const auto& kv : *val.as_map()) {
    Value v = snapshot(cfg, bin, kv.second, &kv.first, depth + 1, seen);
    if (!v.is_undef()) map_put(out, cleanName(cfg, out, kv.first), v);
  }
  return out;
}

Value cleanValue(const CleanConfig& cfg, const Value& val, const BinaryBodies& bin) {
  if (val.is_string()) return Value(cleanString(cfg, val.as_string()));
  std::vector<const void*> seen;
  return snapshot(cfg, bin, val, nullptr, 0, seen);
}

// Every scalar under a sensitive name, at any depth and of any shape, is
// registered: a credential mistyped as a map or a number is still a
// credential, and the validation error that rejects it quotes it.
void addSensitive(const Value& cfg, const std::vector<std::string>& keys, const Value& val, bool under,
                  int depth, std::vector<const void*>& seen) {
  if (MAXDEPTH <= depth) return;
  if (val.is_string() || val.is_number()) {
    if (under) cleanAdd(cfg, val.is_string() ? val : Value(Struct::stringify(val)));
    return;
  }
  if (!val.is_node()) return;
  const void* id = nodeId(val);
  if (std::find(seen.begin(), seen.end(), id) != seen.end()) return;
  seen.push_back(id);
  if (val.is_list()) {
    for (const auto& item : *val.as_list()) addSensitive(cfg, keys, item, under, depth + 1, seen);
  } else {
    for (const auto& kv : *val.as_map()) {
      addSensitive(cfg, keys, kv.second, under || sensitiveKey(keys, kv.first), depth + 1, seen);
    }
  }
}

}  // namespace

std::string cleanBase64(const std::string& in) {
  static const char* ALPHABET =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve(((in.size() + 2) / 3) * 4);
  for (size_t i = 0; i < in.size(); i += 3) {
    unsigned int v = static_cast<unsigned int>(static_cast<unsigned char>(in[i])) << 16;
    if (i + 1 < in.size()) v |= static_cast<unsigned int>(static_cast<unsigned char>(in[i + 1])) << 8;
    if (i + 2 < in.size()) v |= static_cast<unsigned int>(static_cast<unsigned char>(in[i + 2]));
    out += ALPHABET[(v >> 18) & 0x3f];
    out += ALPHABET[(v >> 12) & 0x3f];
    out += (i + 1 < in.size()) ? ALPHABET[(v >> 6) & 0x3f] : '=';
    out += (i + 2 < in.size()) ? ALPHABET[v & 0x3f] : '=';
  }
  return out;
}

std::size_t characters(std::string_view text) {
  return static_cast<std::size_t>(
    std::count_if(text.begin(), text.end(), [](char c) { return 0x80 != (c & 0xC0); }));
}

std::vector<std::string> cleanStrings(const Value& values) {
  std::vector<std::string> out;
  if (!values.is_list()) return out;
  for (const auto& v : *values.as_list()) {
    if (v.is_string()) out.push_back(v.as_string());
  }
  return out;
}

// Each clean setting's default: the table's where the spec holds a type, else the spec's.
Value cleanDefaults() {
  Value out = vmap();
  for (const char* key : {"active", "keys", "values", "mask", "hint", "min"}) {
    std::string id = std::string("clean.") + key;
    const OptionEntry* entry = OPTION(id);
    Value val = nullptr != entry && !entry->dflt.is_undef() ? Struct::clone(entry->dflt)
      : optionWalk(sharedOptspec(), optionPath(id));
    if (!val.is_undef()) map_put(out, key, val);
  }
  return out;
}

// The derived clean block, from the clean options merged over the spec.
Value makeCleanConfig(const Value& cleanopts) {
  Value opts = cleanopts.is_map() ? cleanopts : vmap();
  Value keys = vlist();
  for (const auto& k : cleanKeys(getp(opts, "keys"))) keys.as_list()->push_back(Value(k));
  Value mask = getp(opts, "mask");
  long long min = count(getp(opts, "min"), 4);
  Value cfg = vmap();
  map_put(cfg, "active", Value(!is_false(getp(opts, "active"))));
  map_put(cfg, "keys", keys);
  map_put(cfg, "values", vlist());
  map_put(cfg, "mask", mask.is_string() ? mask : Value("[redacted]"));
  map_put(cfg, "hint", Value(count(getp(opts, "hint"), 0)));
  map_put(cfg, "min", Value(1 > min ? 1LL : min));
  return cfg;
}

// A context without a registry (makeError is reached with a bare one) still
// masks by the defaults.
Value cleanConfig(CtxPtr ctx) {
  if (ctx && ctx->cleancfg.is_map()) return ctx->cleancfg;
  return makeCleanConfig(cleanDefaults());
}

Value cleanValues(const Value& cfg) {
  std::shared_lock<std::shared_mutex> guard(cleanRegistryLock());
  return getp(cfg, "values");
}

bool cleanKnown(const Value& values, const std::string& form) {
  if (!values.is_list()) return false;
  for (const auto& v : *values.as_list()) {
    if (v.is_string() && v.as_string() == form) return true;
  }
  return false;
}

// Register a secret value. Idempotent; shorter than `min` is not a secret
// the SDK can mask without blanking ordinary text. A registration publishes
// a new list and never changes a published one.
void cleanAdd(const Value& cfg, const Value& value) {
  if (!cfg.is_map()) return;
  const Value held = cleanValues(cfg);
  const Value next = cleanRegister(held, least(cfg), value);
  if (!next.is_list() || (held.is_list() && held.as_list() == next.as_list())) return;
  std::unique_lock<std::shared_mutex> guard(cleanRegistryLock());
  map_put(cfg, "values", cleanRegister(getp(cfg, "values"), least(cfg), value));
}

void cleanAdd(CtxPtr ctx, const Value& value) {
  cleanAdd(cleanConfig(ctx), value);
}

// For a value that is a secret of this call alone, which ends with it: a
// client that kept each would hold and search more with every download.
void cleanAddCall(CtxPtr ctx, const Value& value) {
  if (!ctx) return;
  const Value own = cleanRegister(ownValues(ctx), least(cleanConfig(ctx)), value);
  if (own.is_list()) ctx->out.extra["clean"] = own;
}

// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
std::shared_ptr<const CleanLinks> callLinks(CtxPtr ctx) {
  if (ctx->links) return ctx->links;
  auto links = std::make_shared<CleanLinks>();

  Entity* entity = ctx->entityLife.expired() ? nullptr : ctx->entity;
  const std::string name = nullptr != entity ? entity->getName() : ctx->op ? ctx->op->entity : "";
  const Value paths = Struct::getpath(ctx->config, { "entity", name, "links" });
  if (!paths.is_list()) return links;

  const std::size_t min = least(cleanConfig(ctx));
  std::set<std::string, std::less<>> met, held;
  const auto add = [&](const std::string& link) {
    if (link.size() < min || NOWHERE == link.find_first_of("/?") || !met.insert(link).second) return;
    for (const auto& form : forms(link)) {
      const bool url = startsUrl(form) && urlStarts(form).size() <= MOST_URLS;
      (url ? held : links->alone).insert(form);
    }
  };

  std::vector<std::string> fields;
  for (const auto& path : cleanStrings(paths)) {
    if (0 != path.compare(0, 7, "header:")) fields.push_back(path);
    else if (ctx->response) add(headerValue(ctx->response->headers, lowerOf(path.substr(7))));
  }

  // Records can hold each other, so each is walked once.
  Value own = nullptr != entity ? entity->heldData() : Value::undef();
  std::vector<Value> nodes{ own.is_undef() ? ctx->data : own, ctx->reqdata };
  if (ctx->result) nodes.insert(nodes.end(), { ctx->result->body, ctx->result->resdata });
  std::unordered_set<const void*> walked;
  while (!nodes.empty()) {
    const Value node = std::move(nodes.back());
    nodes.pop_back();
    if (!node.is_node() || !walked.insert(nodeId(node)).second) continue;
    if (node.is_list()) {
      nodes.insert(nodes.end(), node.as_list()->begin(), node.as_list()->end());
      continue;
    }
    for (const auto& path : fields) add(as_str(optionWalk(node, path)));
    for (const auto& kv : *node.as_map()) nodes.push_back(kv.second);
  }

  const Value* text = ctx->result ? &ctx->result->text : nullptr;
  // An answer already read has its text on the response before a result is made.
  if ((nullptr == text || text->is_undef()) && ctx->response &&
      !isBinaryResponse(ctx->point, headerValue(ctx->response->headers, "content-type"))) {
    text = &ctx->response->body;
  }
  // An event stream, or an answer that did not parse, has its fields there alone.
  if (nullptr != text && text->is_string() &&
      (!ctx->result || is_nullish(ctx->result->body) || !is_nullish(getp(ctx->result->body, RAW_BODY)))) {
    std::set<std::string> names;
    for (const auto& path : fields) names.insert(path.substr(path.rfind('.') + 1));
    for (const auto& link : fieldTexts(text->as_string(), names)) add(link);
  }

  sortLinks(*links, held);
  return links;
}

std::string cleanString(const Value& cfg, const std::string& text) {
  return cleanString(readConfig(cfg), text);
}

// Clean a value on its way out: a string is redacted; anything else comes
// back as a masked plain-data copy.
Value clean(CtxPtr ctx, const Value& val) {
  return isActive(cleanConfig(ctx)) ? cleanValue(callConfig(ctx), val, binaryBodies(ctx)) : val;
}

// An SdkError is cleaned IN PLACE: it is about to be thrown, and its
// identity matters to the caller.
void cleanError(CtxPtr ctx, const SdkErrorPtr& err) {
  if (!err || !isActive(cleanConfig(ctx))) return;
  const CleanConfig cfg = callConfig(ctx);
  BinaryBodies bin = binaryBodies(ctx);
  err->msg = cleanString(cfg, err->msg);
  err->code = cleanString(cfg, err->code);
  err->result = cleanValue(cfg, err->result, bin);
  err->spec = cleanValue(cfg, err->spec, bin);
  if (err->resume) {
    auto t = std::make_shared<BinaryResumeToken>(*err->resume);
    for (std::string* field : { &t->entity, &t->slot, &t->part, &t->etag, &t->sha256 }) {
      *field = cleanString(cfg, *field);
    }
    for (auto& kv : t->match) kv.second = cleanString(cfg, kv.second);
    err->resume = t;
  }
}

void cleanAddSensitive(const Value& cfg, const Value& val, bool under) {
  std::vector<const void*> seen;
  addSensitive(cfg, cleanStrings(getp(cfg, "keys")), val, under, 0, seen);
}

void cleanAddSensitive(CtxPtr ctx, const Value& val, bool under) {
  cleanAddSensitive(cleanConfig(ctx), val, under);
}

// Is this key name sensitive under the context's clean configuration?
bool cleanKey(CtxPtr ctx, const Value& key) {
  return key.is_string() && sensitiveKey(cleanStrings(getp(cleanConfig(ctx), "keys")), key.as_string());
}

// Whether a named value is a secret: by its name, or since clean would mask
// what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
bool cleanSecret(CtxPtr ctx, const Value& key, const std::string& value) {
  return cleanKey(ctx, key) || value != cleanString(callConfig(ctx), value);
}

}  // namespace util
}  // namespace sdk
