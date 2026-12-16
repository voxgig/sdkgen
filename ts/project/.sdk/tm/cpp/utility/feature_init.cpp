#include "feature_init.hpp"

#include "option.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

void featureInit(CtxPtr ctx, FeaturePtr f) {
  Value fopts = featureOptions(ctx, f->getName());
  if (is_true(getp(fopts, "active"))) {
    f->init(ctx, fopts);
  }
}

}  // namespace util
}  // namespace sdk
