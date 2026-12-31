// The content a file flow's steps move, by the rule apidef writes beside the
// flow: k = (seed + 7 * floor(i / 2)) mod n. Bytes take n = 256 and byte k;
// text takes n = 96 and the character 32 + k, or a line feed where k is 95.

#ifndef SDK_TEST_FILECONTENT_HPP
#define SDK_TEST_FILECONTENT_HPP

#include <cstdio>
#include <string>

#include "../core/sdk.hpp"

namespace sdk {
namespace ff {

inline std::string fileContent(const std::string& content, std::size_t size, int seed) {
  bool text = "text" == content;
  std::size_t n = text ? 96 : 256;
  std::string out(size, '\0');
  for (std::size_t i = 0; i < size; i++) {
    std::size_t k = (static_cast<std::size_t>(seed) + 7 * (i / 2)) % n;
    out[i] = static_cast<char>(text ? (95 == k ? '\n' : 32 + k) : k);
  }
  return out;
}

// The SHA-256 of the data in lowercase hex.
inline std::string fileSha256(const std::string& data) {
  std::string sum = sha2::sha_of("sha-256", data);
  std::string out;
  char hex[3];
  for (unsigned char c : sum) {
    std::snprintf(hex, sizeof(hex), "%02x", c);
    out += hex;
  }
  return out;
}

// The step's record afresh: a new entity, its data the record and the
// binding, its match the binding.
inline SdkEntityPtr at(const std::shared_ptr<ProjectNameSDK>& sdk, const std::string& name,
                       const Value& record, const Value& match) {
  SdkEntityPtr e = sdk->entityByName(name);
  Value data = record.is_map() ? Struct::clone(record) : vmap();
  for (const auto& kv : *match.as_map()) map_put(data, kv.first, kv.second);
  e->data(data);
  e->match(match);
  return e;
}

// What the mock serves for a slot the flow did not write: 64 bytes of the content
// rule, under the record the binding names, or with no id under each there is.
inline Value seed(const std::string& entity, const Value& match, const Value& own,
                  const std::string& slot) {
  Value named = getp(match, "id");
  Value held = vmap();
  for (const Value& id : named.is_string() ? std::vector<Value>{ named } :
       std::vector<Value>(own.as_list()->begin(), own.as_list()->end())) {
    if (!id.is_string()) continue;
    map_put(held, id.as_string(), vmap({ { slot.empty() ? "$body" : slot, Value(fileContent("bytes", 64, 0)) } }));
  }
  return vmap({ { entity, held } });
}

}  // namespace ff
}  // namespace sdk

#endif  // SDK_TEST_FILECONTENT_HPP
