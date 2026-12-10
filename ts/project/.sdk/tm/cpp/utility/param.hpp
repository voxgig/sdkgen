#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

// One argument a point declares, with the name it travels under and the
// value the call passes for it.
struct CallArg {
  std::string name;
  std::string wire;
  Value val;
};

Value param(CtxPtr ctx, const ParamDef& paramdef);
Value paramValue(CtxPtr ctx, const Value& point, const std::string& key);
std::string paramAlias(const Value& point, const std::string& key);
Value paramDefault(CtxPtr ctx, const std::string& name, const std::string& orig = "");
Value directParams(CtxPtr ctx, const std::string& path, const Value& params);
std::vector<CallArg> callArgs(CtxPtr ctx, const std::string& kind);

}  // namespace util
}  // namespace sdk
