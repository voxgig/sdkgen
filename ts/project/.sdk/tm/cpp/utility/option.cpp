// ProjectName SDK - the option table and its accessor (mirrors
// utility/OptionUtility.ts).

#include "option.hpp"

#include <algorithm>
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

// A base the caller gave wins over a point's servers; its variables fill theirs.
Value serverGiven(const Value& options) {
  return vmap({ { "base", Value(true) }, { "variable", optionRead(options, OPTION("server.variable")) } });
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
        if (map_contains(e, "unused")) entry.unused = mapget(e, "unused");
        Value earlier = mapget(e, "earlier");
        if (earlier.is_map()) {
          entry.earlier = OptionEarlier{text(mapget(earlier, "at")), text(mapget(earlier, "from")),
                                        text(mapget(earlier, "code")), text(mapget(earlier, "text"))};
        }
        if (map_contains(e, "default")) entry.dflt = mapget(e, "default");
        if (map_contains(e, "example")) entry.example = mapget(e, "example");
        entry.feature = text(mapget(e, "feature"));
        entry.key = text(mapget(e, "key"));
        entries.push_back(entry);
      }
    }
    std::sort(entries.begin(), entries.end(),
              [](const OptionEntry& a, const OptionEntry& b) { return a.slot < b.slot; });

    const char* names[] = {"featureorder", "testmode", "set", "allowmethod", "allowop", "server"};
    for (size_t i = 0; i < 6; i++) {
      OptionEntry slot;
      slot.id = names[i];
      slot.slot = entries.size() + i;
      slot.active = true;
      derived.push_back(slot);
    }
    derived[3].derive = allowMethod;
    derived[4].derive = allowOp;
    derived[5].derive = serverGiven;

    for (const auto& entry : entries) {
      order.push_back(&entry);
      byId[entry.id] = &entry;
      if (!entry.feature.empty() && !entry.key.empty()) byFeature[entry.feature].push_back(&entry);
      if (entry.active) at[entry.path] = &entry;
    }
    derivedEntries = {&derived[0], &derived[1], &derived[2], &derived[3], &derived[4], &derived[5]};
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
      nullptr != client ? client->options() : Value::undef();
  return optionRead(options, entry);
}

std::string upper(std::string s) {
  for (auto& c : s) c = ascii::upper(c);
  return s;
}

std::vector<std::string> keysOf(const std::string& path) {
  std::vector<std::string> keys;
  size_t start = 0;
  for (;;) {
    size_t dot = path.find('.', start);
    keys.push_back(path.substr(start, std::string::npos == dot ? std::string::npos : dot - start));
    if (std::string::npos == dot) return keys;
    start = dot + 1;
  }
}

// A copy of a map without the value at a path, and without a map that held only it.
Value without(const Value& map, const std::vector<std::string>& keys, size_t at = 0) {
  if (!map.is_map() || !map_contains(map, keys[at])) return map;
  Value out = vmap();
  for (const auto& kv : *map.as_map()) map_put(out, kv.first, kv.second);
  Value inner = at + 1 == keys.size() ? Value::undef() : without(mapget(map, keys[at]), keys, at + 1);
  if (inner.is_undef() || (inner.is_map() && inner.as_map()->empty())) {
    map_remove(out, keys[at]);
  } else {
    map_put(out, keys[at], inner);
  }
  return out;
}

// A copy of a map with a value at a path, making the maps on the way.
Value within(const Value& map, const std::vector<std::string>& keys, const Value& val, size_t at = 0) {
  Value out = vmap();
  if (map.is_map()) {
    for (const auto& kv : *map.as_map()) map_put(out, kv.first, kv.second);
  }
  map_put(out, keys[at], at + 1 == keys.size() ? val : within(mapget(out, keys[at]), keys, val, at + 1));
  return out;
}

size_t depth(const std::string& path) {
  return 1 + static_cast<size_t>(std::count(path.begin(), path.end(), '.'));
}

// The value at a path, null included; nothing where a key is missing.
bool lookup(const Value& node, const std::string& path, Value* out) {
  Value cur = node;
  for (const auto& key : keysOf(path)) {
    if (!cur.is_map() || !map_contains(cur, key)) return false;
    cur = mapget(cur, key);
  }
  if (nullptr != out) *out = cur;
  return true;
}

// A value of the kind an option's former form took. A map where the options
// now sit beneath the same path is the former form only with a key of its own.
bool former(const Value& opts, const std::string& at, const std::string& from) {
  Value val;
  if (!lookup(opts, at, &val) || kindOf(val) != from) return false;
  if ("map" != from) return true;
  std::vector<std::string> keys;
  for (const OptionEntry* entry : registry().order) {
    if (entry->active && 0 == entry->path.rfind(at + ".", 0)) {
      keys.push_back(keysOf(entry->path.substr(at.size() + 1))[0]);
    }
  }
  if (keys.empty()) return true;
  for (const auto& kv : *val.as_map()) {
    if (keys.end() == std::find(keys.begin(), keys.end(), kv.first)) return true;
  }
  return false;
}

// Where an option set at a former path is set now: each option that names it.
std::string movedTo(const std::string& at) {
  std::vector<std::string> paths;
  for (const OptionEntry* entry : registry().order) {
    if (entry->active && entry->was.end() != std::find(entry->was.begin(), entry->was.end(), at)) {
      paths.push_back(entry->path);
    }
  }
  std::sort(paths.begin(), paths.end());
  std::string out;
  for (const auto& p : paths) out += (out.empty() ? "" : " or ") + p;
  return out;
}

// The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
std::string credentialSlot(const std::string& kind) {
  if ("apikey" == kind) return "key";
  if ("bearer" == kind || "client" == kind || "refresh" == kind) return "token";
  if ("basic" == kind) return "user";
  if ("hmac" == kind) return "id";
  return "";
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
  return is_true(featureOption(ctx, "secrets", "active")) ||
         is_true(featureOption(ctx, "station", "active"));
}

// A feature's options by the keys its source reads, a dotted key as a member.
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
    // Every path a key replaces goes before any key is placed: a key may be another's path.
    for (const OptionEntry* entry : own->second) {
      if (0 == entry->path.rfind(prefix, 0) && entry->path != prefix + entry->key) {
        out = without(out, keysOf(entry->path.substr(prefix.size())));
      }
    }
    for (const OptionEntry* entry : own->second) {
      Value val = option(ctx, entry);
      if (!val.is_undef()) out = within(out, keysOf(entry->key), val);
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
  list->push_back(derived.set);
  list->push_back(derived.allowmethod);
  list->push_back(derived.allowop);
  list->push_back(derived.server);
  return table;
}

// The refusal for the deepest path a caller set in a former form or path, or at
// all where retired, the first by id of paths as deep.
OptionRefusal refusedOption(const Value& opts) {
  OptionRefusal refused;
  auto deeper = [&refused](const std::string& at) {
    return refused.code.empty() || depth(refused.at) < depth(at);
  };
  for (const OptionEntry* entry : optionEntries()) {
    if (entry->earlier && deeper(entry->earlier->at) &&
        former(opts, entry->earlier->at, entry->earlier->from)) {
      refused = {entry->earlier->code, entry->earlier->at, entry->earlier->text};
    }
    for (const std::string& at : entry->active ? entry->was : std::vector<std::string>{}) {
      if (deeper(at) && lookup(opts, at, nullptr)) {
        refused = {"option_moved", at, "has moved: set " + movedTo(at) + " instead"};
      }
    }
    if (!is_nullish(entry->retired) && deeper(entry->path) && lookup(opts, entry->path, nullptr)) {
      refused = {"option_retired", entry->path, "is retired: " + as_str(entry->retired)};
    }
    if (!is_nullish(entry->unused)) {
      std::vector<std::string> paths{entry->path};
      paths.insert(paths.end(), entry->was.begin(), entry->was.end());
      for (const std::string& at : paths) {
        if (deeper(at) && lookup(opts, at, nullptr) && movedTo(at).empty()) {
          refused = {"option_unused", at, "is not used: " + as_str(entry->unused)};
        }
      }
    }
  }
  return refused;
}

// A value's kind as the table's former forms name it.
std::string kindOf(const Value& val) {
  if (val.is_null()) return "null";
  if (val.is_list()) return "list";
  if (val.is_map()) return "map";
  if (val.is_string()) return "string";
  if (val.is_number()) return "number";
  if (val.is_bool()) return "boolean";
  return "other";
}

Value authSet(const CtxPtr& ctx) {
  Value active = option(ctx, OPTION("auth.active"));
  if (active.is_bool() && !active.as_bool()) return Value::undef();
  return declaredSet(ctx);
}

Value declaredSet(const CtxPtr& ctx) {
  Value set = option(ctx, DERIVED().set);
  if (set.is_map()) return set;
  Value sets = ctx ? getp(ctx->config, "sets") : Value::undef();
  return sets.is_list() && !sets.as_list()->empty() ? (*sets.as_list())[0] : Value::undef();
}

Value heldOption(const CtxPtr& ctx, const std::string& id) {
  if (id.empty() || !ctx) return Value::undef();
  SdkClient* client = ctx->client;
  if (nullptr != client) {
    for (const auto& f : client->features) {
      if (!f || "secrets" != f->getName()) continue;
      Value held = f->heldCredential(id);
      if (held.is_string() && !held.as_string().empty()) return held;
    }
  }
  return option(ctx, OPTION(id));
}

std::string slotId(const Value& scheme, const std::string& slot) {
  if (!scheme.is_map()) return "";
  Value id = getp(getp(scheme, "slot"), slot.empty() ? credentialSlot(as_str(getp(scheme, "kind"))) : slot);
  return id.is_string() ? id.as_string() : "";
}

Value authScheme(const CtxPtr& ctx) {
  Value active = option(ctx, OPTION("auth.active"));
  if (active.is_bool() && !active.as_bool()) return Value::undef();
  return declaredScheme(ctx);
}

Value declaredScheme(const CtxPtr& ctx) {
  Value held = getp(declaredSet(ctx), "scheme");
  Value first = held.is_list() && !held.as_list()->empty() ? (*held.as_list())[0] : Value::undef();
  Value schemes = ctx ? getp(ctx->config, "schemes") : Value::undef();
  if (schemes.is_list()) {
    for (const Value& s : *schemes.as_list()) {
      if (first.is_map() && as_str(getp(s, "name")) == as_str(getp(first, "name"))) return s;
    }
  }
  return first;
}

Value slotOption(const CtxPtr& ctx, const Value& scheme, const std::string& slot) {
  std::string id = slotId(scheme, slot);
  return id.empty() ? Value::undef() : option(ctx, OPTION(id));
}

// The names an allow option lists, upper-cased, as the keys of a map.
Value allowSet(const Value& list) {
  Value set = vmap();
  if (!list.is_list()) return set;
  for (const auto& item : *list.as_list()) {
    if (!item.is_string()) continue;
    const std::string& name = item.as_string();
    size_t s = 0;
    size_t e = name.size();
    while (s < e && ascii::space(name[s])) s++;
    while (e > s && ascii::space(name[e - 1])) e--;
    if (e > s) map_put(set, upper(name.substr(s, e - s)), Value(true));
  }
  return set;
}

// An allow option as a refusal quotes it: its names joined by commas.
std::string allowText(const Value& list) {
  std::string out;
  if (!list.is_list()) return out;
  bool first = true;
  for (const auto& item : *list.as_list()) {
    out += (first ? "" : ",") + (item.is_string() ? item.as_string() : std::string());
    first = false;
  }
  return out;
}

bool allows(const Value& set, const std::string& item) {
  return set.is_map() && map_contains(set, upper(item));
}

bool allowed(const Value& names, const std::string& item) {
  return allows(allowSet(names), item);
}

}  // namespace util
}  // namespace sdk
