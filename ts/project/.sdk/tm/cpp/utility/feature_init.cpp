#include "feature_init.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

void featureInit(CtxPtr ctx, FeaturePtr f) {
  std::string fname = f->getName();
  Value fopts = vmap();

  if (ctx->options.is_map()) {
    Value featureOpts = Helpers::toMapAny(getp(ctx->options, "feature"));
    if (featureOpts.is_map()) {
      Value fo = Helpers::toMapAny(getp(featureOpts, fname));
      if (fo.is_map()) fopts = fo;
    }
  }

  if (is_true(getp(fopts, "active"))) {
    f->init(ctx, fopts);
  }
}

}  // namespace util
}  // namespace sdk
