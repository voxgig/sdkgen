// ProjectName SDK - the option table and its accessor (mirrors
// utility/OptionUtility.ts). OPTION and DERIVED are declared in core/types.hpp
// with the accessor the inline client reads through.

#pragma once

#include <string>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

// What make-options derives, for the slots after the options.
struct OptionDerived {
  Value featureorder = Value::undef();
  bool testmode = false;
  Value scheme = Value::undef();
  Value allowmethod = Value::undef();
  Value allowop = Value::undef();
};

// Where a caller set a moved or retired option; no entry where none is set.
struct OptionRefusal {
  const OptionEntry* entry = nullptr;
  std::string at;
  bool moved = false;
};

// Each option in slot order.
const std::vector<const OptionEntry*>& optionEntries();

Value configOption(const CtxPtr& ctx, const OptionEntry* entry);
Value optionAt(const CtxPtr& ctx, const std::string& path);
bool secretsActive(const CtxPtr& ctx);
Value featureOptions(const CtxPtr& ctx, const std::string& name);

Value makeOptionTable(const Value& opts, const OptionDerived& derived);
OptionRefusal refusedOption(const Value& opts);
Value allowSet(const Value& list);

// An option's value in an options map, as a context without a table reads it.
Value optionRead(const Value& options, const OptionEntry* entry);
Value optionWalk(const Value& node, const std::string& path);

}  // namespace util
}  // namespace sdk
