#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

// One argument a point declares, with the name it travels under, the value the
// call passes for it, and whether the entity's match holds that value.
struct CallArg {
  std::string name;
  std::string wire;
  Value val;
  bool held;
};

Value param(CtxPtr ctx, const ParamDef& paramdef);
Value paramValue(CtxPtr ctx, const Value& point, const std::string& key);
std::string paramAlias(const Value& point, const std::string& key);
Value paramDefault(CtxPtr ctx, const std::string& name, const std::string& orig = "");
Value directParams(CtxPtr ctx, const std::string& path, const Value& params);
std::vector<CallArg> callArgs(CtxPtr ctx, const std::string& kind);
std::vector<Value> declaredArgs(const Value& point, const std::string& kind);
// Whether an entity's binary handle makes the call.
bool throughHandle(const CtxPtr& ctx);
Value handleArg(CtxPtr ctx, const Value& point, const std::string& kind, const Value& arg);
// An argument of the call that holds itself has no text: it is refused by name.
void refuseCircularArg(const CtxPtr& ctx);

}  // namespace util
}  // namespace sdk
