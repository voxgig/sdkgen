// ProjectName SDK utility: origin - the API's origins, and the bare request
// sent to any other.

#pragma once

#include <map>
#include <memory>
#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

std::string originOf(const std::string& url);
std::vector<std::string> linkOrigins(const Value& link);

struct ServerUrl {
  std::string url;
  std::vector<std::string> missing;
};

ServerUrl serverUrl(const CtxPtr& ctx, const Value& server);
bool apiOrigin(const CtxPtr& ctx, const std::string& url, const Value& link = Value::undef());

// What a bare request was built with. Nothing changes it: a wrapper reads a copy.
struct BareRecord {
  std::string url;
  std::string method;
  std::map<std::string, std::string> headers;
};

using BarePtr = std::shared_ptr<const BareRecord>;

BarePtr markBare(const std::string& url, const Value& fetchdef);
bool isBare(const Value& fetchdef);
BarePtr bareOf(const CtxPtr& ctx, const std::string& url, const Value& fetchdef);
std::vector<BarePtr> bareCalls(const CtxPtr& ctx);
void setBareCalls(const CtxPtr& ctx, std::vector<BarePtr> calls);
SdkErrorPtr bareRefusal(const CtxPtr& ctx, const std::string& url, const Value& fetchdef,
                        const BarePtr& built);
Value bareChecked(const CtxPtr& ctx, const std::string& url, const Value& fetchdef);

}  // namespace util
}  // namespace sdk
