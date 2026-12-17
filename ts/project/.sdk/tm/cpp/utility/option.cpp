// ProjectName SDK - the option table and its accessor (mirrors
// utility/OptionUtility.ts).

#include "option.hpp"

#include <algorithm>
#include <cctype>
#include <map>

#include "../core/schema.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

Value allowMethod(const Value& options) {
  return allowSet(optionWalk(options, optionPath("allow.method")));
}

Value allowOp(const Value& options) {
  return allowSet(optionWalk(options, optionPath("allow.op")));
}

std::string text(const Value& v) { return v.is_string() ? v.as_string() : std::string(); }

// Built in place once, so the pointers into its own vectors stay valid.
struct Registry {
  std::vector<OptionEntry> entries;
  std::vector<OptionEntry> derived;
  std::vector<const OptionEntry*> order;
  std::map<std::string, const OptionEntry*> byId;
  std::map<std::string, std::vector<const OptionEntry*>> byFeature;
  std::map<std::string, const OptionEntry*> at;
  OptionDerivedEntries derivedEntries{};

  Registry() {
    const Value& option = sharedOption();
    if (option.is_map()) {
      for (const auto& kv : *option.as_map()) {
        const Value& e = kv.second;
        OptionEntry entry;
        entry.id = kv.first;
        entry.slot = static_cast<size_t>(as_long(mapget(e, "slot")));
        entry.path = text(mapget(e, "path"));
        entry.home = text(mapget(e, "home"));
        Value was = mapget(e, "was");
        if (was.is_list()) {
          for (const auto& path : *was.as_list()) {
            if (path.is_string()) entry.was.push_back(path.as_string());
          }
        }
        entry.active = is_true(mapget(e, "active"));
        entry.required = is_true(mapget(e, "required"));
        entry.secret = is_true(mapget(e, "secret"));
        if (map_contains(e, "retired")) entry.retired = mapget(e, "retired");
        if (map_contains(e, "default")) entry.dflt = mapget(e, "default");
        entry.feature = text(mapget(e, "feature"));
        entry.key = text(mapget(e, "key"));
        entries.push_back(entry);
      }
    }
    std::sort(entries.begin(), entries.end(),
              [](const OptionEntry& a, const OptionEntry& b) { return a.slot < b.slot; });

    const char* names[] = {"featureorder", "testmode", "scheme", "allowmethod", "allowop"};
    for (size_t i = 0; i < 5; i++) {
      OptionEntry slot;
      slot.id = names[i];
      slot.slot = entries.size() + i;
      slot.active = true;
      derived.push_back(slot);
    }
    derived[3].derive = allowMethod;
    derived[4].derive = allowOp;

    for (const auto& entry : entries) {
      order.push_back(&entry);
      byId[entry.id] = &entry;
      if (!entry.feature.empty() && !entry.key.empty()) byFeature[entry.feature].push_back(&entry);
      if (entry.active) at[entry.path] = &entry;
    }
    derivedEntries = {&derived[0], &derived[1], &derived[2], &derived[3], &derived[4]};
  }
};

const Registry& registry() {
  static const Registry reg;
  return reg;
}

const OptionEntry* featureEntry(const std::string& name, const std::string& key) {
  const auto& by = registry().byFeature;
  auto own = by.find(name);
  if (own == by.end()) return nullptr;
  const OptionEntry* found = nullptr;
  for (const OptionEntry* entry : own->second) {
    if (entry->key == key) found = entry;
  }
  return found;
}

Value slotValue(const Value& table, size_t slot) {
  auto list = table.as_list();
  return list && slot < list->size() ? (*list)[slot] : Value::undef();
}

// A context built by hand has no table: its options map is read as
// make-options would read it, else its client's table, else its client's options.
Value untabled(const CtxPtr& ctx, const OptionEntry* entry) {
  SdkClient* client = ctx->client;
  Value own = ctx->options();
  if (is_nullish(own) && nullptr != client && client->getRootCtx() &&
      client->getRootCtx()->optable.is_list()) {
    return slotValue(client->getRootCtx()->optable, entry->slot);
  }
  Value options = !is_nullish(own) ? own :
      nullptr != client ? client->optionsMap() : Value::undef();
  return optionRead(options, entry);
}

std::string upper(std::string s) {
  for (auto& c : s) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
  return s;
}

}  // namespace

const std::vector<const OptionEntry*>& optionEntries() { return registry().order; }

const OptionEntry* OPTION(const std::string& id) {
  const auto& by = registry().byId;
  auto it = by.find(id);
  return it == by.end() ? nullptr : it->second;
}

const OptionDerivedEntries& DERIVED() { return registry().derivedEntries; }

std::string optionPath(const std::string& id) {
  const OptionEntry* entry = OPTION(id);
  return nullptr == entry ? id : entry->path;
}

Value optionWalk(const Value& node, const std::string& path) {
  if (path.empty()) return Value::undef();
  Value cur = node;
  size_t start = 0;
  for (;;) {
    size_t dot = path.find('.', start);
    if (!cur.is_map()) return Value::undef();
    cur = mapget(cur, path.substr(start, std::string::npos == dot ? std::string::npos : dot - start));
    if (std::string::npos == dot) return cur;
    start = dot + 1;
  }
}

Value optionRead(const Value& options, const OptionEntry* entry) {
  if (nullptr == entry) return Value::undef();
  if (nullptr != entry->derive) return entry->derive(options);
  if (entry->path.empty()) return Value::undef();
  if (!entry->active) return Struct::clone(entry->dflt);
  return optionWalk(options, entry->path);
}

// An option's value, from the table the client's context carries.
Value option(const CtxPtr& ctx, const OptionEntry* entry) {
  if (nullptr == entry || !ctx) return Value::undef();
  return ctx->optable.is_list() ? slotValue(ctx->optable, entry->slot) : untabled(ctx, entry);
}

Value configOption(const CtxPtr& ctx, const OptionEntry* entry) {
  if (nullptr == entry || !ctx) return Value::undef();
  return optionWalk(mapget(ctx->config, "options"), entry->path);
}

// The option a caller sets at a path, as the config's `needs` names it.
Value optionAt(const CtxPtr& ctx, const std::string& path) {
  const auto& at = registry().at;
  auto it = at.find(path);
  return option(ctx, it == at.end() ? nullptr : it->second);
}

// A feature's option by the key its source reads. The feature need not be in
// this SDK: one a project adds has only its place in the feature map.
Value featureOption(const CtxPtr& ctx, const std::string& name, const std::string& key) {
  const OptionEntry* entry = featureEntry(name, key);
  return nullptr != entry ? option(ctx, entry) :
      mapget(mapget(option(ctx, OPTION("feature")), name), key);
}

std::string featurePath(const std::string& name, const std::string& key) {
  const OptionEntry* entry = featureEntry(name, key);
  return nullptr != entry ? entry->path : optionPath("feature") + "." + name + "." + key;
}

// One predicate for the constructor's credential check and the mark a call carries.
bool secretsActive(const CtxPtr& ctx) {
  return is_true(featureOption(ctx, "secrets", "active"));
}

// A feature's options in the shape its own model declares, wherever a project sets them.
Value featureOptions(const CtxPtr& ctx, const std::string& name) {
  Value given = mapget(option(ctx, OPTION("feature")), name);
  Value out = vmap();
  if (given.is_map()) {
    for (const auto& kv : *given.as_map()) map_put(out, kv.first, kv.second);
  }
  const auto& by = registry().byFeature;
  auto own = by.find(name);
  if (own != by.end()) {
    const std::string prefix = optionPath("feature") + "." + name + ".";
    // Every moved key goes before any is restored, since options may swap paths.
    for (const OptionEntry* entry : own->second) {
      if (0 == entry->path.rfind(prefix, 0) && entry->path != prefix + entry->key) {
        std::string rest = entry->path.substr(prefix.size());
        map_remove(out, rest.substr(0, rest.find('.')));
      }
    }
    for (const OptionEntry* entry : own->second) {
      Value val = option(ctx, entry);
      if (!val.is_undef()) map_put(out, entry->key, val);
    }
  }
  return out;
}

// Each option read once at its path, or its default where it is off, then the derived values.
Value makeOptionTable(const Value& opts, const OptionDerived& derived) {
  Value table = vlist();
  auto list = table.as_list();
  for (const OptionEntry* entry : optionEntries()) {
    list->push_back(entry->active ? optionWalk(opts, entry->path) : Struct::clone(entry->dflt));
  }
  list->push_back(derived.featureorder);
  list->push_back(Value(derived.testmode));
  list->push_back(derived.scheme);
  list->push_back(derived.allowmethod);
  list->push_back(derived.allowop);
  return table;
}

// Where a caller set a moved or retired option: the first, by id.
OptionRefusal refusedOption(const Value& opts) {
  for (const OptionEntry* entry : optionEntries()) {
    for (const std::string& at : entry->was) {
      if (!optionWalk(opts, at).is_undef()) return {entry, at, true};
    }
    if (!is_nullish(entry->retired) && !optionWalk(opts, entry->path).is_undef()) {
      return {entry, entry->path, false};
    }
  }
  return {};
}

// The names a comma-separated allow option lists, upper-cased, as the keys of a map.
Value allowSet(const Value& list) {
  Value set = vmap();
  if (!list.is_string()) return set;
  const std::string names = list.as_string();
  size_t start = 0;
  for (;;) {
    size_t end = names.find(',', start);
    size_t s = start;
    size_t e = std::string::npos == end ? names.size() : end;
    while (s < e && std::isspace(static_cast<unsigned char>(names[s]))) s++;
    while (e > s && std::isspace(static_cast<unsigned char>(names[e - 1]))) e--;
    if (e > s) map_put(set, upper(names.substr(s, e - s)), Value(true));
    if (std::string::npos == end) return set;
    start = end + 1;
  }
}

bool allows(const Value& set, const std::string& item) {
  return set.is_map() && map_contains(set, upper(item));
}

bool allowed(const Value& names, const std::string& item) {
  return allows(allowSet(names), item);
}

}  // namespace util
}  // namespace sdk
