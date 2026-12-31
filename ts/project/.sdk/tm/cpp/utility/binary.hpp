#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "../core/types.hpp"

namespace sdk {
namespace util {

// One value a form or multipart body carries, in wire order.
struct BodyItem {
  std::string name;
  bool binary = false;
  Value media = Value::undef();         // the field's declared media
  const BinarySource* source = nullptr; // the given source
  std::string content;
};

void liftSources(CtxPtr ctx);
void bytesRefused(CtxPtr ctx);
const BinarySource* liftedSource(CtxPtr ctx, const std::string& name);
constexpr int64_t SAFE_MAX = 9007199254740991LL;

int64_t numericOption(const Value& v, int64_t fallback, int64_t min = 0);
std::size_t maxBuffer(CtxPtr ctx);
std::string itemText(const Value& v);
// Whether a value is a list that holds no list or map.
bool isFlat(const Value& val);
// A name and a value as the pairs that brackets send, in the order sent.
std::vector<std::pair<std::string, Value>> deepPairs(const std::string& name, const Value& val);
std::vector<BodyItem> bodyItems(CtxPtr ctx, const Value& data);

}  // namespace util
}  // namespace sdk
