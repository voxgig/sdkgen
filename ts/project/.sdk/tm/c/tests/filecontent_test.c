// The content rule a file flow's steps share with apidef, which pins the
// same rows in its own content fixture: bytes as hex, text as a string.

#include "ctest.h"
#include "filecontent.h"

static void hex(const uint8_t* data, size_t len, char* out) {
  for (size_t i = 0; i < len; i++) snprintf(out + 2 * i, 3, "%02x", data[i]);
  out[2 * len] = '\0';
}

static bool holds(const uint8_t* data, size_t len, uint8_t a) {
  for (size_t i = 0; i + 1 < len; i++) {
    if (a == data[i] && a == data[i + 1]) return true;
  }
  return false;
}

int main(void) {
  struct { const char* content; size_t size; int seed; const char* want; } rows[] = {
    { "bytes", 8, 0, "000007070e0e1515" }, { "bytes", 6, 250, "fafa01010808" },
    { "bytes", 1, 9, "09" }, { "bytes", 0, 3, "" },
    { "text", 6, 0, "  ''.." }, { "text", 4, 94, "~~%%" }, { "text", 3, 95, "\n\n&" },
  };
  for (size_t r = 0; r < sizeof(rows) / sizeof(rows[0]); r++) {
    uint8_t* got = file_content(rows[r].content, rows[r].size, rows[r].seed);
    char shown[64];
    if (0 == strcmp(rows[r].content, "bytes")) hex(got, rows[r].size, shown);
    else snprintf(shown, sizeof(shown), "%s", (const char*)got);
    char label[64];
    snprintf(label, sizeof(label), "%s %zu %d", rows[r].content, rows[r].size, rows[r].seed);
    CHECK_STR_EQ(shown, rows[r].want, label);
    free(got);
  }

  uint8_t* bytes = file_content("bytes", 512, 1);
  const uint8_t pairs[] = { 0x00, 0xff, 0x0d, 0x0a, 0x22, 0x2d };
  for (size_t i = 0; i < sizeof(pairs); i++) {
    char label[48];
    snprintf(label, sizeof(label), "a full write holds the pair %02x %02x", pairs[i], pairs[i]);
    CHECK(holds(bytes, 512, pairs[i]), label);
  }
  char digest[65];
  file_sha256(bytes, 512, digest);
  CHECK_STR_EQ(digest, "ddd540005ae24dd0c14a6cb6541891da9ea5af577ae4067b498339cf477d0c55",
    "bytes 512 from seed 1: its digest");
  free(bytes);

  uint8_t* text = file_content("text", 192, 1);
  CHECK(NULL != strstr((const char*)text, "\n\n") && NULL != strstr((const char*)text, "\"\"") &&
    NULL != strstr((const char*)text, "--"), "a full text holds each pair");
  free(text);
  text = file_content("text", 192, 3);
  file_sha256(text, 192, digest);
  CHECK_STR_EQ(digest, "6e5f47a5c04411079936bfbe517637b5090023380d391fe882034a7621b67a5c",
    "text 192 from seed 3: its digest");
  free(text);
  TEST_SUMMARY("filecontent");
}
