// The content rule a file flow's steps share with apidef, which pins the
// same rows in its own content fixture: bytes as hex, text as a string.

#include <cstdio>

#include "filecontent.hpp"
#include "testlib.hpp"

using namespace sdk;

namespace {

std::string hex(const std::string& data) {
  std::string out;
  char h[3];
  for (unsigned char c : data) {
    std::snprintf(h, sizeof(h), "%02x", c);
    out += h;
  }
  return out;
}

bool holds(const std::string& data, char a) {
  return std::string::npos != data.find(std::string(2, a));
}

void content_rows() {
  struct Row { std::string content; std::size_t size; int seed; std::string want; };
  for (const Row& r : std::vector<Row>{ { "bytes", 8, 0, "000007070e0e1515" },
      { "bytes", 6, 250, "fafa01010808" }, { "bytes", 1, 9, "09" }, { "bytes", 0, 3, "" },
      { "text", 6, 0, "  ''.." }, { "text", 4, 94, "~~%%" }, { "text", 3, 95, "\n\n&" } }) {
    std::string got = ff::fileContent(r.content, r.size, r.seed);
    ASSERT_EQ("bytes" == r.content ? hex(got) : got, r.want,
      r.content + " " + std::to_string(r.size) + " " + std::to_string(r.seed));
  }
}

void content_full_length() {
  std::string bytes = ff::fileContent("bytes", 512, 1);
  for (char a : { '\x00', '\xff', '\x0d', '\x0a', '\x22', '\x2d' }) {
    ASSERT_TRUE(holds(bytes, a), "a full write holds the pair " + hex(std::string(1, a)));
  }
  ASSERT_EQ(ff::fileSha256(bytes),
    std::string("ddd540005ae24dd0c14a6cb6541891da9ea5af577ae4067b498339cf477d0c55"),
    "bytes 512 from seed 1: its digest");
  std::string text = ff::fileContent("text", 192, 1);
  ASSERT_TRUE(holds(text, '\n') && holds(text, '"') && holds(text, '-'), "a full text holds each pair");
  ASSERT_EQ(ff::fileSha256(ff::fileContent("text", 192, 3)),
    std::string("6e5f47a5c04411079936bfbe517637b5090023380d391fe882034a7621b67a5c"),
    "text 192 from seed 3: its digest");
}

}  // namespace

int main() {
  T_RUN(content_rows);
  T_RUN(content_full_length);
  return sdktest::summary("filecontent");
}
