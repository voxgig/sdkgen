#include "fetcher.hpp"

#include <algorithm>
#include <cctype>
#include <cstdlib>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
SdkErrorPtr getOnlyRefusal(CtxPtr ctx, const std::string& fullurl, const Value& fetchdef) {
  Value raw = getp(fetchdef, "method");
  std::string method = raw.is_string() && !raw.as_string().empty() ? raw.as_string() : "GET";
  for (auto& c : method) c = (char)std::toupper((unsigned char)c);
  const char* flag = std::getenv("VOXGIG_GETONLY_GUARD");
  if (nullptr == flag || std::string(flag) != "TRUE" || "GET" == method) return nullptr;
  std::string rest = fullurl;
  size_t scheme = rest.find("://");
  if (std::string::npos != scheme) {
    rest = rest.substr(scheme + 3);
    rest = rest.substr(std::min(rest.find_first_of("/?#"), rest.size()));
  }
  std::string path = rest.substr(0, rest.find_first_of("?#"));
  return ctx->makeError("fetch_getonly_block",
      "[GET-ONLY GUARD] blocked " + method + " " + (path.empty() ? "/" : path));
}

Value fetcher(CtxPtr ctx, const std::string& fullurl, const Value& fetchdef) {
  if (ctx->client->mode != "live") {
    throw ctx->makeError("fetch_mode_block",
        "Request blocked by mode: \"" + ctx->client->mode + "\" (URL was: \"" + fullurl + "\")");
  }

  Value options = ctx->client->optionsMap();
  if (is_true(Struct::getpath(options, {"feature", "test", "active"}))) {
    throw ctx->makeError("fetch_test_block",
        "Request blocked as test feature is active (URL was: \"" + fullurl + "\")");
  }

  Value sysFetch = Struct::getpath(options, {"system", "fetch"});

  if (sysFetch.is_injector()) {
    vs::Injection inj(Value::undef(), Value::undef());
    Value args = vlist({Value(fullurl), fetchdef});
    return sysFetch.as_injector()(inj, args, std::string(""), Value::undef());
  }

  if (is_nullish(sysFetch)) {
    if (SdkErrorPtr refused = getOnlyRefusal(ctx, fullurl, fetchdef)) throw refused;
    // No live HTTP transport is built into the generated C++ SDK; supply a
    // system.fetch callable for live requests. So nothing here can honour the
    // tls option: the options carry it, and a supplied fetch reads it there.
    throw ctx->makeError("fetch_no_transport",
        "live HTTP transport not available; provide options.system.fetch");
  }

  throw ctx->makeError("fetch_invalid", "system.fetch is not a valid function");
}

}  // namespace util
}  // namespace sdk
