// ProjectName SDK — minimal test harness (green-bar style; no framework).
// Each test/*.cpp includes this, defines test functions, RUN()s them from
// main() and returns summary(). ASSERT_* record failures (they do not abort)
// so all checks in a run are reported.

#ifndef SDK_TEST_TESTLIB_HPP
#define SDK_TEST_TESTLIB_HPP

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <functional>
#include <iostream>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "../core/sdk.hpp"

namespace sdktest {

inline int& fails() { static int f = 0; return f; }
inline int& checks() { static int c = 0; return c; }
inline int& tests() { static int t = 0; return t; }

inline void record_fail(const std::string& where, const std::string& msg) {
  fails()++;
  std::cerr << "  FAIL [" << where << "]: " << msg << "\n";
}

inline std::string vstr(const sdk::Value& v) { return sdk::vs::jsonify(v, 0); }

inline void expect_true(bool cond, const std::string& where, const std::string& msg) {
  checks()++;
  if (!cond) record_fail(where, msg);
}

template <typename A, typename B>
inline void expect_eq(const A& a, const B& b, const std::string& where, const std::string& msg) {
  checks()++;
  if (!(a == b)) {
    std::ostringstream oss;
    oss << msg << " (got " << a << ", want " << b << ")";
    record_fail(where, oss.str());
  }
}

inline void expect_eq_val(const sdk::Value& a, const sdk::Value& b, const std::string& where,
                          const std::string& msg) {
  checks()++;
  if (!(a == b)) {
    record_fail(where, msg + " (got " + vstr(a) + ", want " + vstr(b) + ")");
  }
}

inline int summary(const std::string& name) {
  std::cout << name << ": " << tests() << " tests, " << checks() << " checks, " << fails()
            << " failures\n";
  return fails() > 0 ? 1 : 0;
}

// Runs one test file's suite inside a grouped program (test/entities_<k>_test.cpp),
// counting from zero so that its summary reports that file alone.
inline int grouped(int (*suite)()) {
  fails() = 0;
  checks() = 0;
  tests() = 0;
  return suite();
}

using OptionMoves = std::vector<std::pair<std::string, std::string>>;

// Each option the model sets elsewhere than the generator, deepest first: from
// the generator's path to the model's, or back.
inline const OptionMoves& optionMoves(bool topath) {
  static const std::pair<OptionMoves, OptionMoves> moves = [] {
    OptionMoves to, back;
    for (const sdk::OptionEntry* entry : sdk::util::optionEntries()) {
      if (entry->home.empty()) continue;
      to.push_back({entry->home, entry->path});
      back.push_back({entry->path, entry->home});
    }
    auto depth = [](const std::string& path) { return std::count(path.begin(), path.end(), '.'); };
    for (OptionMoves* list : {&to, &back}) {
      std::stable_sort(list->begin(), list->end(), [&](const auto& a, const auto& b) {
        return depth(a.first) > depth(b.first);
      });
    }
    return std::make_pair(to, back);
  }();
  return topath ? moves.first : moves.second;
}

inline std::vector<std::string> pathKeys(const std::string& path) {
  std::vector<std::string> keys;
  size_t start = 0;
  for (size_t dot = path.find('.'); std::string::npos != dot; dot = path.find('.', start)) {
    keys.push_back(path.substr(start, dot - start));
    start = dot + 1;
  }
  keys.push_back(path.substr(start));
  return keys;
}

inline sdk::Value copyMaps(const sdk::Value& val) {
  if (!val.is_map()) return val;
  sdk::Value out = sdk::vmap();
  for (const auto& kv : *val.as_map()) out.as_map()->set(kv.first, copyMaps(kv.second));
  return out;
}

// The value at keys, removed with each map it leaves empty; undef where none is.
inline sdk::Value takeAt(const sdk::Value& root, const std::vector<std::string>& keys) {
  std::vector<sdk::Value> chain{root};
  sdk::Value node = root;
  for (size_t i = 0; i + 1 < keys.size(); i++) {
    node = sdk::mapget(node, keys[i]);
    if (!node.is_map()) return sdk::Value::undef();
    chain.push_back(node);
  }
  if (!node.as_map()->contains(keys.back())) return sdk::Value::undef();
  sdk::Value val = sdk::mapget(node, keys.back());
  node.as_map()->erase(keys.back());
  for (size_t i = chain.size() - 1; 0 < i && chain[i].as_map()->empty(); i--) {
    chain[i - 1].as_map()->erase(keys[i - 1]);
  }
  return val;
}

inline void putAt(const sdk::Value& root, const std::vector<std::string>& keys, const sdk::Value& val) {
  sdk::Value node = root;
  for (size_t i = 0; i + 1 < keys.size(); i++) {
    sdk::Value next = sdk::mapget(node, keys[i]);
    if (!next.is_map()) {
      next = sdk::vmap();
      node.as_map()->set(keys[i], next);
    }
    node = next;
  }
  sdk::Value here = sdk::mapget(node, keys.back());
  if (!here.is_map() || !val.is_map()) {
    node.as_map()->set(keys.back(), val);
    return;
  }
  sdk::Value merged = copyMaps(val);
  for (const auto& kv : *here.as_map()) merged.as_map()->set(kv.first, kv.second);
  node.as_map()->set(keys.back(), merged);
}

// A copy of options, changed while a feature list is the map it names.
inline sdk::Value changedOptions(const sdk::Value& opts, const std::function<void(const sdk::Value&)>& change) {
  if (!opts.is_map()) return opts;
  sdk::Value out = copyMaps(opts);
  sdk::Value list = sdk::mapget(out, "feature");
  auto nameOf = [](const sdk::Value& item) {
    return item.is_map() ? sdk::as_str(sdk::mapget(item, "name")) : std::string();
  };
  if (list.is_list()) {
    sdk::Value fmap = sdk::vmap();
    for (const auto& item : *list.as_list()) {
      if (nameOf(item).empty()) continue;
      sdk::Value rest = copyMaps(item);
      rest.as_map()->erase("name");
      fmap.as_map()->set(nameOf(item), rest);
    }
    out.as_map()->set("feature", fmap);
  }
  change(out);
  if (list.is_list()) {
    sdk::Value fmap = sdk::mapget(out, "feature");
    if (!fmap.is_map()) fmap = sdk::vmap();
    auto entry = [&](const std::string& name) {
      sdk::Value item = sdk::vmap({{"name", sdk::Value(name)}});
      sdk::Value rest = sdk::mapget(fmap, name);
      if (rest.is_map()) {
        for (const auto& kv : *rest.as_map()) item.as_map()->set(kv.first, kv.second);
      }
      return item;
    };
    sdk::Value rebuilt = sdk::vlist();
    std::vector<std::string> seen;
    for (const auto& item : *list.as_list()) {
      std::string name = nameOf(item);
      if (!name.empty()) seen.push_back(name);
      rebuilt.as_list()->push_back(name.empty() ? item : entry(name));
    }
    for (const auto& kv : *fmap.as_map()) {
      if (seen.end() == std::find(seen.begin(), seen.end(), kv.first)) {
        rebuilt.as_list()->push_back(entry(kv.first));
      }
    }
    out.as_map()->set("feature", rebuilt);
  }
  return out;
}

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path.
inline sdk::Value movedOptions(const sdk::Value& opts, const OptionMoves& moves) {
  if (moves.empty()) return opts;
  return changedOptions(opts, [&](const sdk::Value& out) {
    for (const auto& move : moves) {
      sdk::Value val = takeAt(out, pathKeys(move.first));
      if (!val.is_undef()) putAt(out, pathKeys(move.second), val);
    }
  });
}

inline std::string renamed(const std::string& path, const OptionMoves& moves) {
  const std::pair<std::string, std::string>* best = nullptr;
  for (const auto& move : moves) {
    bool under = path == move.first || 0 == path.rfind(move.first + ".", 0);
    if (under && (nullptr == best || move.first.size() > best->first.size())) best = &move;
  }
  return nullptr == best ? path : best->second + path.substr(best->first.size());
}

// Options at their paths, with the example of each required one a live client
// lacks but those at `left`: a feature's only where they, or the model, turn
// the feature on, and for the scheme the set their own credential chooses.
inline sdk::Value filled(const sdk::Value& opts, const std::vector<std::string>& left = {});

// Options a test writes at the generator's paths, at this SDK's model paths,
// with nothing added: for a test whose subject is an option left out.
inline sdk::Value asGiven(const sdk::Value& opts) { return movedOptions(opts, optionMoves(true)); }

// Options less each retired one they only clear, which this SDK refuses in any form.
inline sdk::Value cleared(const sdk::Value& opts) {
  std::vector<std::string> retired;
  for (const sdk::OptionEntry* entry : sdk::util::optionEntries()) {
    if (!sdk::is_nullish(entry->retired)) retired.push_back(entry->path);
  }
  if (retired.empty()) return opts;
  return changedOptions(opts, [&](const sdk::Value& out) {
    for (const std::string& path : retired) {
      sdk::Value val = sdk::util::optionWalk(out, path);
      if ((val.is_bool() && !val.as_bool()) || (val.is_string() && val.as_string().empty())) {
        takeAt(out, pathKeys(path));
      }
    }
  });
}

// The same, with each option this SDK requires that the test leaves out.
inline sdk::Value atPath(const sdk::Value& opts) { return filled(cleared(asGiven(opts))); }

// Options this SDK hands back, where the generator sets them.
inline sdk::Value atHome(const sdk::Value& opts) { return movedOptions(opts, optionMoves(false)); }

// Where this SDK's model sets what the generator sets at a path.
inline std::string homeOf(const std::string& path) { return renamed(path, optionMoves(false)); }

// ---- options by name -------------------------------------------------------

// The option ids a scheme binds, a key or user slot before a secret, and a
// slot of no such kind before either.
inline std::vector<std::string> slotIds(const sdk::Value& scheme) {
  static const std::vector<std::string> SLOTS = {"key", "token", "user", "id", "pass", "secret"};
  std::vector<std::string> ids;
  sdk::Value slots = scheme.is_map() ? sdk::mapget(scheme, "slot") : sdk::Value::undef();
  if (!slots.is_map()) return ids;
  for (const auto& kv : *slots.as_map()) {
    if (kv.second.is_string() && SLOTS.end() == std::find(SLOTS.begin(), SLOTS.end(), kv.first)) {
      ids.push_back(kv.second.as_string());
    }
  }
  for (const std::string& slot : SLOTS) {
    sdk::Value id = sdk::mapget(slots, slot);
    if (id.is_string()) ids.push_back(id.as_string());
  }
  return ids;
}

// The schemes this SDK declares, the primary first.
inline std::vector<sdk::Value> schemes() {
  sdk::Value all = sdk::mapget(sdk::sharedConfig(), "schemes");
  return all.is_list() ? *all.as_list() : std::vector<sdk::Value>{};
}

inline sdk::Value primary() {
  std::vector<sdk::Value> all = schemes();
  return all.empty() ? sdk::Value::undef() : all[0];
}

// The sets of schemes this SDK chooses between, the first the default.
inline std::vector<sdk::Value> sets() {
  sdk::Value all = sdk::mapget(sdk::sharedConfig(), "sets");
  return all.is_list() ? *all.as_list() : std::vector<sdk::Value>{};
}

// A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
inline std::vector<std::string> setIds(const sdk::Value& set) {
  std::vector<std::string> ids;
  sdk::Value held = set.is_map() ? sdk::mapget(set, "scheme") : sdk::Value::undef();
  if (!held.is_list()) return ids;
  for (const sdk::Value& scheme : *held.as_list()) {
    std::string kind = sdk::as_str(sdk::mapget(scheme, "kind"));
    std::vector<std::string> each;
    if ("client" == kind || "refresh" == kind) {
      sdk::Value token = sdk::getp(sdk::mapget(scheme, "slot"), "token");
      if (token.is_string()) each.push_back(token.as_string());
    } else {
      each = slotIds(scheme);
    }
    for (const std::string& id : each) {
      if (ids.end() == std::find(ids.begin(), ids.end(), id)) ids.push_back(id);
    }
  }
  return ids;
}

// The option ids the first set binds, a key or user slot before a secret.
inline std::vector<std::string> bound() {
  std::vector<sdk::Value> all = sets();
  return all.empty() ? slotIds(primary()) : setIds(all[0]);
}

using OptionNames = std::vector<std::pair<std::string, const sdk::OptionEntry*>>;

// Each option by its id, and each active one by each path it was set at. A
// former path several options list names the one the first set binds, else
// the first.
inline const OptionNames& optionNames() {
  static const OptionNames names = [] {
    OptionNames out;
    const auto& entries = sdk::util::optionEntries();
    for (const sdk::OptionEntry* e : entries) out.push_back({e->id, e});
    std::vector<std::string> ids = bound();
    for (int claimed = 1; 0 <= claimed; claimed--) {
      for (const sdk::OptionEntry* e : entries) {
        bool binds = ids.end() != std::find(ids.begin(), ids.end(), e->id);
        if (binds != (1 == claimed) || !e->active) continue;
        for (const std::string& was : e->was) {
          auto held = std::find_if(out.begin(), out.end(), [&](const auto& n) { return n.first == was; });
          if (out.end() == held) {
            out.push_back({was, e});
          } else if (!held->second->active) {
            held->second = e;
          }
        }
      }
    }
    return out;
  }();
  return names;
}

inline const sdk::OptionEntry* namedEntry(const std::string& name) {
  for (const auto& n : optionNames()) {
    if (n.first == name) return n.second;
  }
  return nullptr;
}

inline std::string joined(const std::string& a, const std::string& b) {
  return a + (a.empty() || b.empty() ? "" : ".") + b;
}

inline bool heads(const std::string& name, const std::string& path) {
  return 0 == path.rfind(name, 0) && (path.size() == name.size() || '.' == path[name.size()]);
}

// Whether an option is named at the path or beneath it; beneath only, with strict.
inline bool namedAt(const std::string& path, bool strict) {
  for (const auto& n : optionNames()) {
    if (0 == n.first.rfind(path, 0) &&
        ((n.first.size() == path.size() && !strict) || (n.first.size() > path.size() && '.' == n.first[path.size()]))) {
      return true;
    }
  }
  return false;
}

// The value at a dotted path, null included; false where a key is missing.
inline bool lookupAt(const sdk::Value& node, const std::string& path, sdk::Value* out) {
  sdk::Value cur = node;
  for (const std::string& key : pathKeys(path)) {
    if (!cur.is_map() || !cur.as_map()->contains(key)) return false;
    cur = sdk::mapget(cur, key);
  }
  if (nullptr != out) *out = cur;
  return true;
}

// A value at a dotted path, making the maps on the way, merged into a map
// already there unless it replaces it.
inline void placeAt(const sdk::Value& node, const std::string& path, const sdk::Value& value,
                    bool replace = false) {
  sdk::Value here;
  if (!replace && value.is_map() && lookupAt(node, path, &here) && here.is_map()) {
    for (const auto& kv : *value.as_map()) here.as_map()->set(kv.first, kv.second);
    return;
  }
  std::vector<std::string> keys = pathKeys(path);
  sdk::Value cur = node;
  for (size_t i = 0; i + 1 < keys.size(); i++) {
    sdk::Value next = sdk::mapget(cur, keys[i]);
    if (!next.is_map()) {
      next = sdk::vmap();
      cur.as_map()->set(keys[i], next);
    }
    cur = next;
  }
  cur.as_map()->set(keys.back(), value);
}

inline std::string settingPath(const std::string& id) {
  const sdk::OptionEntry* entry = sdk::util::OPTION(id);
  if (nullptr == entry) return id;
  return entry->home.empty() ? entry->path : entry->home;
}

// The options giving a scheme (the first set's where undef) value and second by slot.
inline sdk::Value withCredential(const sdk::Value& opts, const char* value, const char* second = nullptr,
                                 const sdk::Value& scheme = sdk::Value::undef()) {
  std::vector<std::string> ids = scheme.is_map() ? slotIds(scheme) : bound();
  if (nullptr != value && !ids.empty()) placeAt(opts, settingPath(ids[0]), sdk::Value(value));
  if (nullptr != second && 1 < ids.size()) placeAt(opts, settingPath(ids[1]), sdk::Value(second));
  return opts;
}

inline sdk::Value credential(const char* value, const char* second = nullptr,
                             const sdk::Value& scheme = sdk::Value::undef()) {
  return withCredential(sdk::vmap(), value, second, scheme);
}

// Where this SDK sets an option a test names by its id, by a path it was set
// at, or at the generator's path. A name no option has, beneath one that has,
// follows it.
inline std::string pathOf(const std::string& name) {
  const std::pair<std::string, const sdk::OptionEntry*>* head = nullptr;
  for (const auto& n : optionNames()) {
    if (heads(n.first, name) && (nullptr == head || head->first.size() < n.first.size())) head = &n;
  }
  if (nullptr == head) return renamed(name, optionMoves(true));
  std::string rest = name.substr(head->first.size());
  return joined(head->second->path, rest.empty() ? rest : rest.substr(1));
}

// Whether a value put at a path would replace none.
inline bool vacantAt(const sdk::Value& opts, const std::string& path) {
  sdk::Value node = opts;
  for (const std::string& key : pathKeys(path)) {
    if (!node.is_map()) return false;
    if (!node.as_map()->contains(key)) return true;
    node = sdk::mapget(node, key);
  }
  return false;
}

inline bool turnedOn(const sdk::Value& opts, const std::string& name) {
  std::string path = pathOf("feature." + name + ".active");
  sdk::Value given = sdk::util::optionWalk(opts, path);
  if (!sdk::is_nullish(given)) return sdk::is_true(given);
  // The options of a client that sets none, read once.
  static const sdk::Value started =
    sdk::ProjectNameSDK::testSDK(sdk::Value::undef(), sdk::Value::undef())->options();
  return sdk::is_true(sdk::util::optionWalk(started, path));
}

inline sdk::Value setOf(const sdk::Value& opts);

inline sdk::Value filled(const sdk::Value& opts, const std::vector<std::string>& left) {
  // The options the model requires, each with the value a test that leaves it out gives.
  std::vector<const sdk::OptionEntry*> asked;
  for (const sdk::OptionEntry* entry : sdk::util::optionEntries()) {
    if (!sdk::is_nullish(entry->example)) asked.push_back(entry);
  }
  if (asked.empty()) return opts;
  return changedOptions(opts.is_undef() ? sdk::vmap() : opts, [&](const sdk::Value& out) {
    for (const char* id : {"test.active", "feature.test.active"}) {
      if (sdk::is_true(sdk::util::optionWalk(out, pathOf(id)))) return;
    }
    for (const sdk::OptionEntry* entry : asked) {
      if (left.end() != std::find(left.begin(), left.end(), entry->path) || !vacantAt(out, entry->path) ||
          !(entry->feature.empty() || turnedOn(out, entry->feature))) {
        continue;
      }
      std::string name = "auth.scheme" == entry->id ? sdk::as_str(sdk::getp(setOf(out), "name")) : "";
      putAt(out, pathKeys(entry->path), name.empty() ? copyMaps(entry->example) : sdk::Value(name));
    }
  });
}

// A feature's option by the key its source reads, where no id or former path names it.
inline std::string byKey(const std::string& name) {
  const auto& entries = sdk::util::optionEntries();
  for (auto it = entries.rbegin(); it != entries.rend(); ++it) {
    const sdk::OptionEntry* e = *it;
    if (!e->active || e->feature.empty() || e->key.empty()) continue;
    std::string key = "feature." + e->feature + "." + e->key;
    if (key == name && nullptr == namedEntry(key)) return e->id;
  }
  return "";
}

inline std::string optionAt(const std::string& name) {
  std::string id = byKey(name);
  return pathOf(id.empty() ? name : id);
}

using Into = std::function<void(const std::string&, const sdk::Value&)>;

// A corpus value in a former form, given to into in today's; true where it was one.
// A map holding keys no option has replaced a scalar: a number sets each leaf; a
// string sets a list of its comma-separated parts, or a number; null switches it off.
inline bool former(const std::string& name, const sdk::Value& value, const Into& into) {
  std::string kind = sdk::util::kindOf(value);
  bool formed = "map" != kind;
  if (!formed) {
    for (const auto& kv : *value.as_map()) {
      if (!namedAt(joined(name, kv.first), false)) {
        formed = true;
        break;
      }
    }
  }
  if (!formed) return false;
  std::string at = pathOf(name);
  const sdk::OptionEntry* found = nullptr;
  for (const sdk::OptionEntry* e : sdk::util::optionEntries()) {
    if (e->earlier && (name == e->earlier->at || at == e->earlier->at) && kind == e->earlier->from) {
      found = e;
      break;
    }
  }
  if (nullptr == found) return false;
  if ("option_moved" == found->earlier->code) {
    into(found->id, value);
  } else if ("null" == kind) {
    into(joined(name, "active"), sdk::Value(false));
  } else if (found->id != name) {
    for (const sdk::OptionEntry* e : sdk::util::optionEntries()) {
      if (e->active && heads(name, e->id) && name != e->id) into(e->id, value);
    }
  } else {
    std::string text = value.is_string() ? value.as_string() : "";
    if (found->dflt.is_list()) {
      sdk::Value parts = sdk::vlist();
      size_t start = 0;
      while (start <= text.size()) {
        size_t comma = text.find(',', start);
        std::string part = text.substr(start, std::string::npos == comma ? std::string::npos : comma - start);
        size_t a = part.find_first_not_of(" \t\r\n");
        size_t b = part.find_last_not_of(" \t\r\n");
        if (std::string::npos != a) parts.as_list()->push_back(sdk::Value(part.substr(a, b - a + 1)));
        if (std::string::npos == comma) break;
        start = comma + 1;
      }
      into(found->id, parts);
    } else {
      const char* end = nullptr;
      double num = value.is_number() ? value.as_double() : sdk::vs::_strtod_c(text.c_str(), &end);
      if (!value.is_number() && (text.empty() || nullptr == end || '\0' != *end)) num = NAN;
      into(found->id, std::isfinite(num) && num == std::floor(num)
        ? sdk::Value(static_cast<int64_t>(num)) : sdk::Value(num));
    }
  }
  return true;
}

inline void visit(const sdk::Value& node, const std::string& prefix, const Into& into) {
  if (!node.is_map()) return;
  for (const auto& kv : *node.as_map()) {
    const sdk::Value& value = kv.second;
    std::string name = joined(prefix, kv.first);
    if (value.is_undef() || former(name, value, into)) continue;
    if (value.is_map() && !value.as_map()->empty() && namedAt(name, true)) {
      visit(value, name, into);
    } else {
      const sdk::OptionEntry* held = namedEntry(name);
      if (nullptr == held || held->active) into(name, value);
    }
  }
}

// The options a corpus case writes, where this SDK sets them: by id or former
// path, in today's form, less any it does not take, a retired one among them.
// A feature's options in the array form of `feature` stay in its entry.
inline sdk::Value translated(const sdk::Value& opts) {
  sdk::Value out = sdk::vmap();
  if (!opts.is_map()) return out;
  sdk::Value feature = sdk::mapget(opts, "feature");
  bool listed = feature.is_list();
  sdk::Value top = sdk::vmap();
  for (const auto& kv : *opts.as_map()) {
    if (!listed || "feature" != kv.first) top.as_map()->set(kv.first, kv.second);
  }
  visit(top, "", [&](const std::string& name, const sdk::Value& value) {
    placeAt(out, optionAt(name), value);
  });
  if (listed) {
    std::string fpath = pathOf("feature");
    sdk::Value items = sdk::vlist();
    for (const auto& item : *feature.as_list()) {
      sdk::Value fname = item.is_map() ? sdk::mapget(item, "name") : sdk::Value::undef();
      if (!fname.is_string()) {
        items.as_list()->push_back(item);
        continue;
      }
      sdk::Value entry = sdk::vmap({{"name", fname}});
      std::string own = fpath + "." + fname.as_string() + ".";
      sdk::Value rest = sdk::vmap();
      for (const auto& kv : *item.as_map()) {
        if ("name" != kv.first) rest.as_map()->set(kv.first, kv.second);
      }
      visit(rest, "feature." + fname.as_string(), [&](const std::string& name, const sdk::Value& value) {
        std::string path = optionAt(name);
        if (0 == path.rfind(own, 0)) {
          placeAt(entry, path.substr(own.size()), value);
        } else {
          placeAt(out, path, value);
        }
      });
      items.as_list()->push_back(entry);
    }
    placeAt(out, fpath, items, true);
  }
  return out;
}

inline bool wordChar(char c) {
  return sdk::ascii::alnum(c) || '_' == c || '$' == c;
}

// Each match of name standing as a whole name replaced: no word character or
// dot before it, no word character after.
inline std::string replaceName(const std::string& text, const std::string& name, const std::string& with) {
  std::string out;
  for (size_t i = 0; i < text.size();) {
    bool whole = 0 == text.compare(i, name.size(), name) &&
      (0 == i || !(wordChar(text[i - 1]) || '.' == text[i - 1])) &&
      (text.size() == i + name.size() || !wordChar(text[i + name.size()]));
    if (whole) {
      out += with;
      i += name.size();
    } else {
      out += text[i++];
    }
  }
  return out;
}

// A message naming an option by a former name, renamed as this SDK sets it.
inline std::string renamedText(const std::string& text) {
  const OptionNames& names = optionNames();
  std::vector<bool> done(names.size(), false);
  std::string out = text;
  for (;;) {
    // The earlier names a message can quote, camel-cased or dotted, longest first.
    size_t next = names.size();
    for (size_t i = 0; i < names.size(); i++) {
      const auto& c = names[i];
      bool quoted = c.first != c.second->id && (std::string::npos != c.first.find('.') ||
        std::any_of(c.first.begin(), c.first.end(), [](char ch) { return 'A' <= ch && ch <= 'Z'; }));
      if (!done[i] && quoted && (names.size() == next || names[next].first.size() < c.first.size())) next = i;
    }
    if (names.size() == next) break;
    done[next] = true;
    out = replaceName(out, names[next].first, names[next].second->path);
  }
  return out;
}

// The kinds of scheme that place a credential, and those that send it as given.
inline const std::vector<std::string> PLACING = {"apikey", "bearer", "basic"};
inline const std::vector<std::string> RAW = {"apikey", "bearer"};

// Why a test of where the credential goes skips: no scheme places one alone where
// the client signs or sends several, or each encodes the key a raw case sends as given.
inline const char* const UNKEYED =
  "a client of these options signs or sends several credentials, and this SDK declares no scheme placing one alone where its primary does";
inline const char* const UNRAW = "this SDK declares no scheme sending a key as given where its primary places one";

inline bool kinded(const sdk::Value& scheme, const std::vector<std::string>& kinds) {
  std::string kind = sdk::as_str(sdk::mapget(scheme, "kind"));
  return kinds.end() != std::find(kinds.begin(), kinds.end(), kind);
}

inline std::string placed(const sdk::Value& scheme) {
  std::string at = sdk::as_str(sdk::mapget(sdk::mapget(scheme, "auth"), "in"));
  return at.empty() ? "header" : at;
}

// A header name in lower case, and with its first letter upper case.
inline std::vector<std::string> spellings(const std::string& name) {
  std::string low = name;
  for (auto& c : low) c = sdk::ascii::lower(c);
  std::string up = low;
  up[0] = sdk::ascii::upper(up[0]);
  return {low, up};
}

// Where a scheme sends its credential, and under what name, a header's in lower case.
using Place = std::pair<std::string, std::string>;

inline Place sentAt(const sdk::Value& scheme) {
  std::string where = placed(scheme);
  std::string name = sdk::as_str(sdk::mapget(sdk::mapget(scheme, "auth"), "name"));
  if (name.empty()) name = "Authorization";
  return {where, "header" == where ? spellings(name)[0] : name};
}

inline sdk::Value schemeAt(const std::string& where, const std::string& name) {
  return sdk::vmap({{"auth", sdk::vmap({{"in", sdk::Value(where)}, {"name", sdk::Value(name)}})}});
}

// The option that sets a value under a scheme's name for every call: a header
// or a cookie, in each spelling of the header, or a parameter's default.
using Way = std::pair<std::string, sdk::Value>;

inline std::vector<Way> ways(const sdk::Value& scheme, const std::string& value) {
  const Place at = sentAt(scheme);
  if ("query" == at.first) return {{"params", sdk::vmap({{at.second, sdk::Value(value)}})}};
  bool cookie = "cookie" == at.first;
  std::vector<Way> out;
  for (const std::string& own : spellings(cookie ? "cookie" : at.second)) {
    std::string text = cookie ? "theme=dark; " + at.second + "=" + value : value;
    out.push_back({"headers", sdk::vmap({{own, sdk::Value(text)}})});
  }
  return out;
}

// Whether a scheme of each of these lists sends its credential under one name.
inline bool sharesName(const std::vector<sdk::Value>& one, const std::vector<sdk::Value>& other) {
  return std::any_of(one.begin(), one.end(), [&other](const sdk::Value& scheme) {
    return std::any_of(other.begin(), other.end(),
                       [&scheme](const sdk::Value& theirs) { return sentAt(scheme) == sentAt(theirs); });
  });
}

// Whether the scheme at an index of a set sends under one name with another of
// it, from an index on.
inline bool placeShared(const std::vector<sdk::Value>& held, size_t at, size_t from) {
  for (size_t i = from; i < held.size(); i++) {
    if (i != at && sentAt(held[at]) == sentAt(held[i])) return true;
  }
  return false;
}

// A request's headers, each name in lower case, so every spelling of one is an entry.
using Headers = std::vector<std::pair<std::string, std::string>>;

inline Headers headersOf(const sdk::Value& headers) {
  Headers out;
  if (!headers.is_map()) return out;
  for (const auto& kv : *headers.as_map()) out.push_back({spellings(kv.first)[0], sdk::as_str(kv.second)});
  return out;
}

inline std::string pctDecode(const std::string& text) {
  auto hex = [](char c) {
    return '0' <= c && c <= '9' ? c - '0' : 'a' <= c && c <= 'f' ? c - 'a' + 10 :
      'A' <= c && c <= 'F' ? c - 'A' + 10 : -1;
  };
  std::string out;
  for (size_t i = 0; i < text.size(); i++) {
    if ('%' == text[i] && i + 2 < text.size() && 0 <= hex(text[i + 1]) && 0 <= hex(text[i + 2])) {
      out += static_cast<char>(hex(text[i + 1]) * 16 + hex(text[i + 2]));
      i += 2;
    } else {
      out += text[i];
    }
  }
  return out;
}

// What a request carries under a name where it is sent, or undef: every copy,
// joined, so one still holding a refused credential fails.
inline sdk::Value foundAt(const std::string& url, const Headers& headers, const Place& at) {
  std::vector<std::string> found;
  auto split = [&found, &at](const std::string& text, char by) {
    bool query = '&' == by;
    for (size_t from = 0; from <= text.size();) {
      size_t end = std::min(text.find(by, from), text.size());
      std::string piece = text.substr(from, end - from);
      piece.erase(0, piece.find_first_not_of(' '));
      size_t eq = std::min(piece.find('='), piece.size());
      std::string name = piece.substr(0, eq), value = piece.substr(std::min(eq + 1, piece.size()));
      if (at.second == (query ? pctDecode(name) : name)) found.push_back(query ? pctDecode(value) : value);
      from = end + 1;
    }
  };
  if ("query" == at.first && std::string::npos != url.find('?')) split(url.substr(url.find('?') + 1), '&');
  for (const auto& kv : headers) {
    if ("cookie" == at.first && "cookie" == kv.first) split(kv.second, ';');
    if ("header" == at.first && at.second == kv.first) found.push_back(kv.second);
  }
  if (found.empty()) return sdk::Value::undef();
  std::string all;
  for (size_t i = 0; i < found.size(); i++) all += (0 < i ? ", " : "") + found[i];
  return sdk::Value(all);
}

// The schemes of a set.
inline std::vector<sdk::Value> setSchemes(const sdk::Value& set) {
  sdk::Value held = set.is_map() ? sdk::mapget(set, "scheme") : sdk::Value::undef();
  return held.is_list() ? *held.as_list() : std::vector<sdk::Value>{};
}

// The schemes of a set that place a credential, where a signer signs.
inline std::vector<sdk::Value> placers(const sdk::Value& set) {
  std::vector<sdk::Value> out;
  for (const sdk::Value& scheme : setSchemes(set)) {
    if ("hmac" != sdk::as_str(sdk::mapget(scheme, "kind"))) out.push_back(scheme);
  }
  return out;
}

// The set a client of these options uses; undef where none. A set is chosen by
// the values its schemes' records hold too.
inline sdk::Value setOf(const sdk::Value& opts) {
  std::vector<std::string> ids = {"auth.active", "auth.scheme", "server.name", "base"};
  for (const sdk::Value& set : sets()) {
    for (const sdk::Value& scheme : setSchemes(set)) {
      sdk::Value slot = sdk::mapget(scheme, "slot");
      if (!slot.is_map()) continue;
      for (const auto& kv : *slot.as_map()) {
        if (kv.second.is_string() && ids.end() == std::find(ids.begin(), ids.end(), kv.second.as_string())) {
          ids.push_back(kv.second.as_string());
        }
      }
    }
  }
  sdk::Value scope = sdk::vmap();
  for (const std::string& id : ids) {
    std::string path = pathOf(id);
    sdk::Value val;
    if (lookupAt(opts, path, &val)) placeAt(scope, path, val);
  }
  sdk::Value held = sdk::ProjectNameSDK::testSDK(sdk::Value::undef(), scope)->options();
  sdk::Value name;
  if (!lookupAt(held, pathOf("auth.scheme"), &name) || !name.is_string()) return sdk::Value::undef();
  for (const sdk::Value& set : sets()) {
    if (sdk::as_str(sdk::mapget(set, "name")) == name.as_string()) return set;
  }
  return sdk::Value::undef();
}

// The scheme of the set of one scheme a client of these options uses; undef
// where its set holds several, or none.
inline sdk::Value schemeOf(const sdk::Value& opts) {
  std::vector<sdk::Value> held = setSchemes(setOf(opts));
  if (1 != held.size()) return sdk::Value::undef();
  for (const sdk::Value& scheme : schemes()) {
    if (sdk::as_str(sdk::mapget(scheme, "name")) == sdk::as_str(sdk::mapget(held[0], "name"))) return scheme;
  }
  return sdk::Value::undef();
}

// Whether a client of these options would sign.
inline bool signs(const sdk::Value& opts) {
  for (const sdk::Value& scheme : setSchemes(setOf(opts))) {
    if ("hmac" == sdk::as_str(sdk::mapget(scheme, "kind"))) return true;
  }
  return false;
}

// A test of where the credential goes needs a scheme of one of kinds, sent
// alone: options whose client would use another set, or that hold no value its
// scheme reads but one another scheme of those kinds reads, are pinned to the
// first such scheme placing it where the primary does, each value moved by
// position to the option of its slot; undef where none.
inline sdk::Value keyed(const sdk::Value& opts, const std::vector<std::string>& kinds) {
  sdk::Value given = opts.is_map() ? sdk::Struct::clone(opts) : sdk::vmap();
  sdk::Value set = setOf(given);
  sdk::Value chosen = schemeOf(given);
  if (!set.is_map()) return given;
  std::vector<std::string> own = chosen.is_map() ? slotIds(chosen) : setIds(set);
  auto holds = [&](const std::string& id) {
    sdk::Value val;
    return lookupAt(given, sdk::util::optionPath(id), &val) && !val.is_undef();
  };
  sdk::Value held = sdk::Value::undef();
  if (std::none_of(own.begin(), own.end(), holds)) {
    for (const sdk::Value& each : sets()) {
      for (const sdk::Value& s : setSchemes(each)) {
        std::vector<std::string> ids = slotIds(s);
        if (!held.is_map() && kinded(s, kinds) && std::any_of(ids.begin(), ids.end(), holds)) held = s;
      }
    }
  }
  if (chosen.is_map() && kinded(chosen, kinds) && !held.is_map()) return given;
  std::vector<std::string> alone;
  for (const sdk::Value& each : sets()) {
    std::vector<sdk::Value> held = setSchemes(each);
    if (1 == held.size()) alone.push_back(sdk::as_str(sdk::mapget(held[0], "name")));
  }
  std::vector<sdk::Value> all = schemes();
  std::string at = all.empty() ? "header" : placed(all[0]);
  sdk::Value scheme = sdk::Value::undef();
  for (const sdk::Value& s : all) {
    bool sent = alone.end() != std::find(alone.begin(), alone.end(), sdk::as_str(sdk::mapget(s, "name")));
    if (sent && kinded(s, kinds) && placed(s) == at) {
      scheme = s;
      break;
    }
  }
  if (!scheme.is_map()) return sdk::Value::undef();
  std::vector<std::string> from = held.is_map() ? slotIds(held) : own;
  std::vector<std::string> to = slotIds(scheme);
  std::vector<sdk::Value> values;
  for (const std::string& id : from) values.push_back(takeAt(given, pathKeys(sdk::util::optionPath(id))));
  placeAt(given, pathOf("auth.scheme"), sdk::mapget(scheme, "name"));
  for (size_t i = 0; i < from.size() && i < to.size(); i++) {
    if (!values[i].is_undef()) placeAt(given, sdk::util::optionPath(to[i]), values[i]);
  }
  return given;
}

} // namespace sdktest

// Run a void() test function, catching escaped exceptions as failures.
#define T_RUN(fn)                                                                                  \
  do {                                                                                             \
    sdktest::tests()++;                                                                            \
    try {                                                                                          \
      fn();                                                                                        \
    } catch (const sdk::SdkErrorPtr& e) {                                                          \
      sdktest::record_fail(#fn, std::string("uncaught SdkError: ") + e->msg);                      \
    } catch (const std::exception& e) {                                                            \
      sdktest::record_fail(#fn, std::string("uncaught exception: ") + e.what());                   \
    } catch (...) {                                                                                \
      sdktest::record_fail(#fn, "uncaught unknown exception");                                     \
    }                                                                                              \
  } while (0)

#define ASSERT_TRUE(cond, msg) sdktest::expect_true((cond), __func__, (msg))
#define ASSERT_FALSE(cond, msg) sdktest::expect_true(!(cond), __func__, (msg))
#define ASSERT_EQ(a, b, msg) sdktest::expect_eq((a), (b), __func__, (msg))
#define ASSERT_EQ_VAL(a, b, msg) sdktest::expect_eq_val((a), (b), __func__, (msg))
#define ASSERT_NOTNULL(p, msg) sdktest::expect_true((bool)(p), __func__, (msg))
#define ASSERT_NULL(p, msg) sdktest::expect_true(!(bool)(p), __func__, (msg))
#define ASSERT_NOVAL(v, msg) sdktest::expect_true(!(v).is_undef(), __func__, (msg))

#endif // SDK_TEST_TESTLIB_HPP
