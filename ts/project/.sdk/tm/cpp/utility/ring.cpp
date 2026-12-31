// Values that hold themselves. The struct library follows every reference, so
// what a program gives is looked at here before it goes there.

#include "ring.hpp"

#include <algorithm>
#include <unordered_map>
#include <vector>

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// A value nested deeper than this is read again by a walk that remembers where
// it has been, as one that holds itself has no end.
constexpr int RING_DEPTH = 64;

const vs::Sentinel CIRCULAR{"circular"};

const Map* mapOf(const Value& val) {
  const auto* held = std::get_if<std::shared_ptr<Map>>(&val.storage);
  return held ? held->get() : nullptr;
}

const List* listOf(const Value& val) {
  const auto* held = std::get_if<std::shared_ptr<List>>(&val.storage);
  return held ? held->get() : nullptr;
}

// What tells one map or list from another; null for any other value.
const void* nodeOf(const Value& val) {
  if (const Map* map = mapOf(val)) return map;
  return listOf(val);
}

// Whether a value is nested deeper than this many levels, or has the mark.
bool suspect(const Value& val, int levels) {
  const auto past = [levels](const Value& item) {
    return nullptr == nodeOf(item) ? ringMark(item) : 0 == levels || suspect(item, levels - 1);
  };
  if (const Map* map = mapOf(val)) {
    return std::any_of(map->begin(), map->end(), [&past](const auto& entry) { return past(entry.second); });
  }
  if (const List* list = listOf(val)) return std::any_of(list->begin(), list->end(), past);
  return ringMark(val);
}

// A part of a value that a copy is made of. One that has a mark is written
// once, so a value whose maps all hold one another stays small.
struct Met {
  Value made = Value::undef();
  bool open = true;
  bool marked = false;
};

class Copier {
public:
  Value copy(const Value& val) {
    const void* node = nodeOf(val);
    if (nullptr == node) return val;
    const auto place = met_.emplace(node, Met());
    Met& met = place.first->second;
    if (!place.second) {
      if (!met.open && !met.marked) return met.made;
      marks_ += 1;
      return Value(&CIRCULAR);
    }
    const size_t before = marks_;
    if (const Map* map = mapOf(val)) {
      met.made = vmap();
      for (const auto& entry : *map) map_put(met.made, entry.first, copy(entry.second));
    } else {
      met.made = vlist();
      for (const Value& item : *listOf(val)) met.made.as_list()->push_back(copy(item));
    }
    met.open = false;
    met.marked = before < marks_;
    return met.made;
  }

private:
  std::unordered_map<const void*, Met> met_;
  size_t marks_ = 0;
};

// Whether the walk is within each part it has met.
using Within = std::unordered_map<const void*, bool>;

std::optional<std::string> placeIn(const Value& val, Within& within) {
  const void* node = nodeOf(val);
  if (nullptr == node) return ringMark(val) ? std::optional<std::string>("") : std::nullopt;
  const auto place = within.emplace(node, true);
  bool& open = place.first->second;
  if (!place.second) return open ? std::optional<std::string>("") : std::nullopt;
  std::optional<std::string> at;
  const auto look = [&at, &within](const std::string& name, const Value& item) {
    const std::optional<std::string> rest = placeIn(item, within);
    if (rest) at = name + (rest->empty() ? "" : "." + *rest);
    return rest.has_value();
  };
  if (const Map* map = mapOf(val)) {
    for (const auto& entry : *map) {
      if (look(entry.first, entry.second)) return at;
    }
  } else {
    size_t index = 0;
    for (const Value& item : *listOf(val)) {
      if (look(std::to_string(index++), item)) return at;
    }
  }
  open = false;
  return std::nullopt;
}

}  // namespace

bool ringMark(const Value& val) { return val.is_sentinel() && &CIRCULAR == val.as_sentinel(); }

// It ends where the value meets itself, as no count of references would ever
// free a copy that held itself.
Value ringCopy(const Value& val) {
  return suspect(val, RING_DEPTH) ? Copier().copy(val) : Struct::clone(val);
}

Value ringCut(const Value& val) { return ringAt(val) ? ringCopy(val) : val; }

std::optional<std::string> ringAt(const Value& val) {
  Within within;
  return suspect(val, RING_DEPTH) ? placeIn(val, within) : std::nullopt;
}

}  // namespace util
}  // namespace sdk
