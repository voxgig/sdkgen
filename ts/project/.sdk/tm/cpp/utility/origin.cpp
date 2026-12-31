#include "origin.hpp"

#include <algorithm>
#include <functional>
#include <set>
#include <utility>

#include "media.hpp"
#include "option.hpp"
#include "prepare_headers.hpp"
#include "transfer.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

bool anyOf(const std::string& chars, char c) { return std::string::npos != chars.find(c); }

// The length of the scheme a URL opens with, its colon included.
std::size_t schemeSize(const std::string& url) {
  if (url.empty() || !ascii::alpha(url[0])) return 0;
  for (std::size_t i = 0; i < url.size(); i++) {
    if (':' == url[i]) return i + 1;
    if (!ascii::alnum(url[i]) && !anyOf("+.-", url[i])) return 0;
  }
  return 0;
}

// The host that opens an authority: a name, or an address in brackets.
std::string hostOf(const std::string& text) {
  if (0 == text.compare(0, 1, "[")) {
    const std::string host = text.substr(0, text.find(']'));
    const bool read = host.size() < text.size() && std::string::npos != host.find(':') &&
      std::all_of(host.begin() + 1, host.end(),
        [](char c) { return ascii::xdigit(c) || ':' == c || '.' == c; });
    return read ? host + "]" : std::string();
  }
  const std::string host = text.substr(0, text.find(':'));
  const bool read = std::all_of(host.begin(), host.end(), [](char c) {
    return 0x80 <= static_cast<unsigned char>(c) || ascii::alnum(c) || anyOf("._~-", c);
  });
  return read ? host : std::string();
}

// A port as written after its host, -1 where it is none.
int portOf(const std::string& text, int fallback) {
  if (text.empty() || ":" == text) return fallback;
  int port = 0;
  for (std::size_t i = 1; i < text.size(); i++) {
    if (!ascii::digit(text[i]) || 65535 < port) return -1;
    port = port * 10 + (text[i] - '0');
  }
  return ':' == text[0] && port <= 65535 ? port : -1;
}

// Where the variable that opens a text at a place ends: `{name}`, with no
// brace in it; else 0.
std::size_t variableEnd(const std::string& text, std::size_t at) {
  if ('{' != text[at]) return 0;
  const std::size_t close = text.find_first_of("{}", at + 1);
  return std::string::npos != close && at + 1 < close && '}' == text[close] ? close + 1 : 0;
}

std::string own(const Value& map, const std::string& name) { return as_str(mapget(map, name)); }

bool names(const std::string& declared, const std::string& origin) {
  return std::string::npos == declared.find_first_of("{}") && origin == originOf(declared);
}

std::string methodOf(const Value& fetchdef) {
  std::string method = as_str(getp(fetchdef, "method"));
  if (method.empty()) method = "GET";
  for (auto& c : method) c = ascii::upper(c);
  return method;
}

// As the transport reads headers: a map alone, a null one left unsent, any
// other as the text that goes out, and each spelling of a name as its own line.
bool headerRecord(const Value& headers, std::map<std::string, std::string>& out) {
  if (!headers.is_map()) return is_nullish(headers);
  for (const auto& kv : *headers.as_map()) {
    if (is_nullish(kv.second)) continue;
    const std::string text = trimmed(headerText(kv.first, kv.second));
    const auto held = out.emplace(lowerOf(kv.first), text);
    if (!held.second) held.first->second += ", " + text;
  }
  return true;
}

Value headerMap(const BareRecord& bare) {
  Value out = vmap();
  for (const auto& kv : bare.headers) map_put(out, kv.first, Value(kv.second));
  return out;
}

// A definition carries the record behind a function, the one value of the
// closed union that a wrapper cannot write into.
struct BareBox {
  BarePtr record;
  Value operator()(vs::Injection&, const Value&, const std::string&, const Value&) const {
    return vmap({ { "url", Value(record->url) }, { "method", Value(record->method) },
      { "headers", headerMap(*record) } });
  }
};

BarePtr carried(const Value& fetchdef) {
  const Value held = getp(fetchdef, "bare");
  const BareBox* box = held.is_injector() ? held.as_injector().target<BareBox>() : nullptr;
  return nullptr == box ? nullptr : box->record;
}

}  // namespace

// An http or https URL's origin: empty for any other text, and for a host or
// port that a caller's transport could read another way.
std::string originOf(const std::string& url) {
  const std::size_t named = schemeSize(url);
  const std::string scheme = lowerOf(url.substr(0, named));
  const int usual = "http:" == scheme ? 80 : "https:" == scheme ? 443 : 0;
  if (0 == usual || 0 != url.compare(named, 2, "//")) return "";
  const std::string rest = url.substr(named + 2);
  const std::string authority = rest.substr(0, rest.find_first_of("/?#"));
  for (char c : authority) {
    if ('\\' == c || 0x7f == c || static_cast<unsigned char>(c) <= 0x20) return "";
  }
  const std::size_t at = authority.find('@');
  const std::string server = std::string::npos == at ? authority : authority.substr(at + 1);
  const std::string host = hostOf(server);
  const int port = portOf(server.substr(host.size()), usual);
  if (host.empty() || port < 0) return "";
  return scheme + "//" + lowerOf(host) + (usual == port ? std::string() : ":" + std::to_string(port));
}

// The origins a link declares for itself; the model's bn.link.origins.
std::vector<std::string> linkOrigins(const Value& link) { return cleanStrings(getp(link, "origins")); }

// A point's server as the client reaches it: each variable at the caller's
// value by its name, else its default, else, in test mode, a stand-in.
ServerUrl serverUrl(const CtxPtr& ctx, const Value& server) {
  const Value given = getp(option(ctx, DERIVED().server), "variable");
  const bool testmode = is_true(option(ctx, DERIVED().testmode));
  std::string declared = own(server, "template");
  if (declared.empty()) declared = own(server, "url");
  ServerUrl out;
  for (std::size_t at = 0; at < declared.size();) {
    const std::size_t end = variableEnd(declared, at);
    if (0 == end) {
      out.url += declared[at++];
      continue;
    }
    const std::string name = declared.substr(at + 1, end - at - 2);
    std::string value = own(given, name);
    if (value.empty()) value = own(getp(server, "variables"), name);
    if (value.empty() && testmode) value = "test-" + name;
    if (value.empty()) out.missing.push_back(name);
    out.url += value.empty() ? declared.substr(at, end - at) : value;
    at = end;
  }
  if (!out.missing.empty()) return out;

  // A variable that opens the URL stands for its origin, as apidef reads it.
  const std::size_t opened = declared.empty() ? 0 : variableEnd(declared, 0);
  if (0 < opened && (opened == declared.size() || anyOf("/?#", declared[opened])) &&
      0 != out.url.compare(schemeSize(out.url), 2, "//") && 0 != out.url.compare(0, 1, "/")) {
    out.url = "https://" + out.url;
  }
  const std::string base = as_str(option(ctx, OPTION("base")));
  if (!out.url.empty() && 0 == schemeSize(out.url) && !base.empty()) {
    const std::string joined = joinUrl(base, out.url);
    if (!joined.empty()) out.url = joined;
  }
  return out;
}

// The API's origins: the client's base, a server the point declares, an
// origin the link declares, and, without a base, a direct() call's URL. A
// server with a variable left names none.
bool apiOrigin(const CtxPtr& ctx, const std::string& url, const Value& link) {
  const std::string origin = originOf(url);
  if (origin.empty()) return false;
  std::string first = as_str(option(ctx, OPTION("base")));
  if (first.empty()) {
    const auto direct = ctx->out.extra.find("direct");
    if (ctx->out.extra.end() != direct) first = as_str(getp(direct->second, "path"));
  }
  if (names(first, origin)) return true;
  const Value servers = getp(ctx->point, "servers");
  if (servers.is_list()) {
    for (const auto& server : *servers.as_list()) {
      const ServerUrl filled = serverUrl(ctx, server);
      if (filled.missing.empty() && names(filled.url, origin)) return true;
    }
  }
  const std::vector<std::string> declared = linkOrigins(link);
  return std::any_of(declared.begin(), declared.end(),
    [&](const std::string& one) { return names(one, origin); });
}

// A bare request's `bare` key holds its URL, method and headers as built, and
// bareRequest records the same on its call, so a wrapper that rebuilds the
// definition does not lose it. No wrapper signs it or adds to it, and it is
// refused unless all three still read as built.
BarePtr markBare(const std::string& url, const Value& fetchdef) {
  BareRecord built{ url, methodOf(fetchdef), {} };
  headerRecord(getp(fetchdef, "headers"), built.headers);
  auto record = std::make_shared<const BareRecord>(std::move(built));
  map_put(fetchdef, "bare", Value(vs::Injector(BareBox{ record })));
  return record;
}

bool isBare(const Value& fetchdef) { return nullptr != carried(fetchdef); }

// The record of a bare request: its definition's, else its call's for the URL.
// While a call has one on its way, a request to neither its URL nor one of the
// API's origins is that request with its URL changed.
BarePtr bareOf(const CtxPtr& ctx, const std::string& url, const Value& fetchdef) {
  if (const BarePtr record = carried(fetchdef)) return record;
  const std::vector<BarePtr> calls = bareCalls(ctx);
  for (const auto& record : calls) {
    if (url == record->url) return record;
  }
  return calls.empty() || apiOrigin(ctx, url) ? nullptr : calls.back();
}

std::vector<BarePtr> bareCalls(const CtxPtr& ctx) {
  const auto held = ctx->out.held.find("bare");
  return ctx->out.held.end() == held ? std::vector<BarePtr>()
    : *std::static_pointer_cast<const std::vector<BarePtr>>(held->second);
}

// A list in use is never changed: an attempt on another thread may hold it.
void setBareCalls(const CtxPtr& ctx, std::vector<BarePtr> calls) {
  ctx->out.held["bare"] = std::make_shared<std::vector<BarePtr>>(std::move(calls));
}

SdkErrorPtr bareRefusal(const CtxPtr& ctx, const std::string& url, const Value& fetchdef,
                        const BarePtr& built) {
  const std::string code = "binary_link_refused";
  const std::string changed = url != built->url ? "URL" : methodOf(fetchdef) != built->method ? "method" : "";
  if (!changed.empty()) {
    return ctx->makeError(code, "a request to another origin had its " + changed + " changed after it was built");
  }
  std::map<std::string, std::string> now;
  if (!headerRecord(getp(fetchdef, "headers"), now)) {
    return ctx->makeError(code, "a request to another origin carries headers that cannot be read");
  }
  std::set<std::string> differ;
  const auto compare = [&differ](const auto& from, const auto& to) {
    for (const auto& kv : from) {
      const auto other = to.find(kv.first);
      if (to.end() == other || other->second != kv.second) differ.insert(kv.first);
    }
  };
  compare(built->headers, now);
  compare(now, built->headers);
  if (differ.empty()) return nullptr;
  std::string listed;
  for (const auto& name : differ) listed += (listed.empty() ? "" : ", ") + name;
  return ctx->makeError(code, "a request to another origin had its headers changed after it was built: " + listed);
}

// A bare request as sent, with its own headers and none of a caller's
// transport's credentials, else refused; any other request as it is.
Value bareChecked(const CtxPtr& ctx, const std::string& url, const Value& fetchdef) {
  const BarePtr bare = bareOf(ctx, url, fetchdef);
  if (!bare) return fetchdef;
  if (SdkErrorPtr refused = bareRefusal(ctx, url, fetchdef, bare)) throw refused;
  Value sent = vmap();
  if (fetchdef.is_map()) {
    for (const auto& kv : *fetchdef.as_map()) map_put(sent, kv.first, kv.second);
  }
  map_put(sent, "headers", headerMap(*bare));
  map_put(sent, "credentials", Value("omit"));
  map_put(sent, "bare", Value(vs::Injector(BareBox{ bare })));
  return sent;
}

// The check in front of the transport the client installed: its own, or the
// test feature's mock.
Fetcher bareGuard(Fetcher inner) {
  return [inner](CtxPtr ctx, const std::string& url, const Value& fetchdef) -> Value {
    return inner(ctx, url, bareChecked(ctx, url, fetchdef));
  };
}

}  // namespace util
}  // namespace sdk
