// "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
// (interop version 11), mirrors RufhPlugin.ts: appends carry Upload-Offset
// and Upload-Complete, the last one true, and a server's Upload-Limit
// max-append-size bounds each.

#include "scope.h"
#include "../../BinaryFeature.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define REVISION "draft-ietf-httpbis-resumable-upload-16"
#define INTEROP_VERSION "11"
#define APPEND_TYPE "application/partial-upload"

static void offset_headers(BinaryHeaders* out) {
  binary_headers_set(out, "upload-draft-interop-version", INTEROP_VERSION);
}

static void append_headers(int64_t offset, int64_t length, bool last, BinaryHeaders* out) {
  (void)length;
  char text[32];
  snprintf(text, sizeof(text), "%lld", (long long)offset);
  binary_headers_set(out, "upload-draft-interop-version", INTEROP_VERSION);
  binary_headers_set(out, "upload-offset", text);
  binary_headers_set(out, "upload-complete", last ? "?1" : "?0");
  binary_headers_set(out, "content-type", APPEND_TYPE);
}

// A value without the parameters a structured field may carry.
static int bare_integer(const char* text, int64_t* out) {
  size_t n = NULL == text ? 0 : strcspn(text, ";");
  char* bare = (char*)calloc(n + 1, 1);
  if (0 < n) memcpy(bare, text, n);
  int told = binary_session_integer(bare, out);
  free(bare);
  return told;
}

static int offset_of(const BinaryHeaders* answer, int64_t* out) {
  return bare_integer(binary_headers_get(answer, "upload-offset"), out);
}

static int size_of(const BinaryHeaders* answer, int64_t* out) {
  return bare_integer(binary_headers_get(answer, "upload-length"), out);
}

// Upload-Complete is a structured boolean; anything else says nothing.
static int complete_of(const BinaryHeaders* answer) {
  const char* text = binary_headers_get(answer, "upload-complete");
  if (NULL == text) return -1;
  while (ascii_space((unsigned char)*text)) text++;
  size_t n = strcspn(text, ";");
  while (0 < n && ascii_space((unsigned char)text[n - 1])) n--;
  return 2 != n || '?' != text[0] ? -1 : '1' == text[1] ? 1 : '0' == text[1] ? 0 : -1;
}

// Upload-Limit is a structured dictionary; only max-append-size bounds an
// append, and only above 0.
static int64_t limit_of(const BinaryHeaders* answer) {
  const char* text = binary_headers_get(answer, "upload-limit");
  for (const char* p = NULL == text ? "" : text; '\0' != *p;) {
    size_t len = strcspn(p, ",");
    char item[128];
    snprintf(item, sizeof(item), "%.*s", (int)(len < sizeof(item) - 1 ? len : sizeof(item) - 1), p);
    char* eq = strchr(item, '=');
    if (NULL != eq) {
      *eq = '\0';
      char* key = item;
      while (ascii_space((unsigned char)*key)) key++;
      size_t k = strlen(key);
      while (0 < k && ascii_space((unsigned char)key[k - 1])) key[--k] = '\0';
      int64_t v = 0;
      if (0 == strcmp(key, "max-append-size") &&
          TRANSFER_INT_VALUE == bare_integer(eq + 1, &v) && 0 < v) {
        return v;
      }
    }
    p += len;
    if (',' == *p) p++;
  }
  return -1;
}

static const BinaryPlugin SESSION_RUFH_PLUGIN = {
  .name = "session-rufh",
  .dialect = "ietf",
  .revision = REVISION,
  .offset_headers = offset_headers,
  .append_headers = append_headers,
  .offset_of = offset_of,
  .size_of = size_of,
  .limit_of = limit_of,
  .complete_of = complete_of,
};

void* binary_session_rufh_plugin(void) {
  return (void*)&SESSION_RUFH_PLUGIN;
}
