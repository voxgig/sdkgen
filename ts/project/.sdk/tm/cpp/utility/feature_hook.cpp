#include "feature_hook.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

void dispatchHook(const FeaturePtr& f, const std::string& name, const CtxPtr& ctx) {
  if (name == "PostConstruct") f->postConstruct(ctx);
  else if (name == "PostConstructEntity") f->postConstructEntity(ctx);
  else if (name == "SetData") f->setData(ctx);
  else if (name == "GetData") f->getData(ctx);
  else if (name == "GetMatch") f->getMatch(ctx);
  else if (name == "SetMatch") f->setMatch(ctx);
  else if (name == "PrePoint") f->prePoint(ctx);
  else if (name == "PreSpec") f->preSpec(ctx);
  else if (name == "PreRequest") f->preRequest(ctx);
  else if (name == "PreResponse") f->preResponse(ctx);
  else if (name == "PreResult") f->preResult(ctx);
  else if (name == "PreDone") f->preDone(ctx);
  else if (name == "PreUnexpected") f->preUnexpected(ctx);
}

}  // namespace

void featureHook(CtxPtr ctx, const std::string& name) {
  SdkClient* client = ctx->client;
  if (client == nullptr) return;
  if (name.empty()) return;
  std::vector<FeaturePtr> snapshot = client->features;
  for (auto& f : snapshot) {
    dispatchHook(f, name, ctx);
  }
}

}  // namespace util
}  // namespace sdk
