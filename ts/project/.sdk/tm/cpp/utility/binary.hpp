#pragma once

#include <cstddef>
#include <string>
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
std::size_t maxBuffer(CtxPtr ctx);
std::string itemText(const Value& v);
std::vector<BodyItem> bodyItems(CtxPtr ctx, const Value& data);

}  // namespace util
}  // namespace sdk
