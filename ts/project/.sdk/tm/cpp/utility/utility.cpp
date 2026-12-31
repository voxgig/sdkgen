#include "../core/sdk.hpp"

namespace sdk {

void register_all(Utility& u) {
  u.clean = util::clean;
  u.cleanAdd = static_cast<void (*)(CtxPtr, const Value&)>(util::cleanAdd);
  u.cleanAddCall = util::cleanAddCall;
  u.cleanExplain = util::cleanExplain;
  u.done = util::done;
  u.makeError = util::makeError;
  u.featureAdd = util::featureAdd;
  u.featureHook = util::featureHook;
  u.featureInit = util::featureInit;
  u.fetcher = util::fetcher;
  u.makeFetchDef = util::makeFetchDef;
  u.makeContext = util::makeContext;
  u.makeOptions = util::makeOptions;
  u.makeRequest = util::makeRequest;
  u.makeResponse = util::makeResponse;
  u.makeResult = util::makeResult;
  u.makePoint = util::makePoint;
  u.makeSpec = util::makeSpec;
  u.makeUrl = util::makeUrl;
  u.param = util::param;
  u.prepareAuth = util::prepareAuth;
  u.prepareBody = util::prepareBody;
  u.prepareHeaders = util::prepareHeaders;
  u.prepareMethod = util::prepareMethod;
  u.prepareParams = util::prepareParams;
  u.preparePath = util::preparePath;
  u.prepareQuery = util::prepareQuery;
  u.resultBasic = util::resultBasic;
  u.resultBody = util::resultBody;
  u.resultHeaders = util::resultHeaders;
  u.transformRequest = util::transformRequest;
  u.transformResponse = util::transformResponse;
  u.directParams = util::directParams;
  util::registerCodecs(u);
}

}  // namespace sdk
