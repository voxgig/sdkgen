#include "prepare_method.hpp"

#include <cctype>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

std::string prepareMethod(CtxPtr ctx) {
  const std::string& opname = ctx->op->name;

  // The API definition is authoritative: a POST-only or PATCH-based API
  // exposes `update` as POST or PATCH, not the PUT the op name implies.
  // Only fall back to the op-name convention when the point has no method.
  Value pm = getp(ctx->point, "method");
  if (pm.is_string()) {
    std::string m = as_str(pm);
    if (!m.empty()) {
      for (auto& c : m) c = (char)std::toupper((unsigned char)c);
      return m;
    }
  }

  if (opname == "create") return "POST";
  if (opname == "update") return "PUT";
  if (opname == "load") return "GET";
  if (opname == "list") return "GET";
  if (opname == "remove") return "DELETE";
  if (opname == "patch") return "PATCH";

  // An op the API does not define resolves NO method — ts answers undefined
  // here (`methodMap[key]`), and "" is C++'s spelling of the same "no
  // value", as it is go's. The stray "GET" that used to sit here was hidden
  // by the retired silent-pass engine; the shared corpus pins it now
  // (primary.prepareMethod, opname "bad" -> no output).
  return "";
}

}  // namespace util
}  // namespace sdk
