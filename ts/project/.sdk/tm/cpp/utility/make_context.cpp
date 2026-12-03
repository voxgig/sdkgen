#include "make_context.hpp"

#include <memory>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

CtxPtr makeContext(const CtxSpec& cs, CtxPtr basectx) {
  return std::make_shared<Context>(cs, basectx);
}

}  // namespace util
}  // namespace sdk
