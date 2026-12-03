#include "prepare_path.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

std::string preparePath(CtxPtr ctx) {
  Value parts = getp(ctx->point, "parts");
  if (!parts.is_list()) parts = vlist();
  return Struct::join(parts, "/", true);
}

}  // namespace util
}  // namespace sdk
