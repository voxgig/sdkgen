// tus 1.0.0, the core protocol (mirrors TusPlugin.ts): the client sends
// Tus-Resumable on every request, appends with Upload-Offset, and reads the
// offset back from the answer. No extension is asked for.

#include "scope.h"
#include "../../BinaryFeature.h"

#include <stdio.h>

#define TUS_VERSION "1.0.0"
#define APPEND_TYPE "application/offset+octet-stream"

static void offset_headers(BinaryHeaders* out) {
  binary_headers_set(out, "tus-resumable", TUS_VERSION);
}

static void append_headers(int64_t offset, int64_t length, bool last, BinaryHeaders* out) {
  (void)length;
  (void)last;
  char text[32];
  snprintf(text, sizeof(text), "%lld", (long long)offset);
  binary_headers_set(out, "tus-resumable", TUS_VERSION);
  binary_headers_set(out, "upload-offset", text);
  binary_headers_set(out, "content-type", APPEND_TYPE);
}

static int offset_of(const BinaryHeaders* answer, int64_t* out) {
  return binary_session_integer(binary_headers_get(answer, "upload-offset"), out);
}

static int size_of(const BinaryHeaders* answer, int64_t* out) {
  return binary_session_integer(binary_headers_get(answer, "upload-length"), out);
}

static const BinaryPlugin SESSION_TUS_PLUGIN = {
  .name = "session-tus",
  .dialect = "tus",
  .revision = "tus 1.0.0",
  .offset_headers = offset_headers,
  .append_headers = append_headers,
  .offset_of = offset_of,
  .size_of = size_of,
};

void* binary_session_tus_plugin(void) {
  return (void*)&SESSION_TUS_PLUGIN;
}
