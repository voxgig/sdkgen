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

// The refusal of an option set in a former form or path, retired or unused:
// its code, the path, and the words that follow it. No code where none is set.
struct OptionRefusal {
  std::string code;
  std::string at;
  std::string text;
};

// Each option in slot order.
const std::vector<const OptionEntry*>& optionEntries();

Value configOption(const CtxPtr& ctx, const OptionEntry* entry);
Value optionAt(const CtxPtr& ctx, const std::string& path);
bool secretsActive(const CtxPtr& ctx);
Value featureOptions(const CtxPtr& ctx, const std::string& name);

Value makeOptionTable(const Value& opts, const OptionDerived& derived);
OptionRefusal refusedOption(const Value& opts);
std::string kindOf(const Value& val);
Value allowSet(const Value& list);

// The scheme the client authenticates with: none where auth is off, the
// primary for a context built by hand.
Value authScheme(const CtxPtr& ctx);
// The client's scheme whether or not auth is off: the primary where it is.
// Undef where the API declares none.
Value declaredScheme(const CtxPtr& ctx);
// The id of the option a slot of a scheme reads; the credential's slot where
// slot is empty. Empty where the scheme has none.
std::string slotId(const Value& scheme, const std::string& slot = "");
Value slotOption(const CtxPtr& ctx, const Value& scheme, const std::string& slot = "");

// An option's value in an options map, as a context without a table reads it.
Value optionRead(const Value& options, const OptionEntry* entry);
Value optionWalk(const Value& node, const std::string& path);

}  // namespace util
}  // namespace sdk
