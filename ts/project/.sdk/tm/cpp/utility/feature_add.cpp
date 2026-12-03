#include "feature_add.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

void featureAdd(CtxPtr ctx, FeaturePtr f) {
  SdkClient* client = ctx->client;
  auto& features = client->features;

  Value fopts = f->addOptions();

  if (fopts.is_map()) {
    std::string before = as_str(getp(fopts, "__before__"));
    std::string after = as_str(getp(fopts, "__after__"));
    std::string replace = as_str(getp(fopts, "__replace__"));

    if (!before.empty() || !after.empty() || !replace.empty()) {
      for (size_t i = 0; i < features.size(); i++) {
        std::string name = features[i]->getName();
        if (before == name) {
          features.insert(features.begin() + i, f);
          return;
        }
        if (after == name) {
          features.insert(features.begin() + i + 1, f);
          return;
        }
        if (replace == name) {
          features[i] = f;
          return;
        }
      }
    }
  }

  features.push_back(f);
}

}  // namespace util
}  // namespace sdk
