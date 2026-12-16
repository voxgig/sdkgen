// ProjectName SDK — minimal test harness (green-bar style; no framework).
// Each test/*.cpp includes this, defines test functions, RUN()s them from
// main() and returns summary(). ASSERT_* record failures (they do not abort)
// so all checks in a run are reported.

#ifndef SDK_TEST_TESTLIB_HPP
#define SDK_TEST_TESTLIB_HPP

#include <algorithm>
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

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path. A feature list is moved as the map it names.
inline sdk::Value movedOptions(const sdk::Value& opts, const OptionMoves& moves) {
  if (moves.empty() || !opts.is_map()) return opts;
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
  for (const auto& move : moves) {
    sdk::Value val = takeAt(out, pathKeys(move.first));
    if (!val.is_undef()) putAt(out, pathKeys(move.second), val);
  }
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

inline std::string renamed(const std::string& path, const OptionMoves& moves) {
  const std::pair<std::string, std::string>* best = nullptr;
  for (const auto& move : moves) {
    bool under = path == move.first || 0 == path.rfind(move.first + ".", 0);
    if (under && (nullptr == best || move.first.size() > best->first.size())) best = &move;
  }
  return nullptr == best ? path : best->second + path.substr(best->first.size());
}

// Options a test writes at the generator's paths, at this SDK's model paths.
inline sdk::Value atPath(const sdk::Value& opts) { return movedOptions(opts, optionMoves(true)); }

// Options this SDK hands back, where the generator sets them.
inline sdk::Value atHome(const sdk::Value& opts) { return movedOptions(opts, optionMoves(false)); }

// Where this SDK's model sets what the generator sets at a path, and back.
inline std::string pathOf(const std::string& home) { return renamed(home, optionMoves(true)); }
inline std::string homeOf(const std::string& path) { return renamed(path, optionMoves(false)); }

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
