// JSON parse bridge — wraps the vendored struct JSON parser.

#include "scope.h"

#include <string.h>

const char* json_text(const char* text) {
  return text && 0 == strncmp(text, "\xEF\xBB\xBF", 3) ? text + 3 : text;
}

voxgig_value* json_parse(const char* text) {
  if (!text) return voxgig_new_undef();
  voxgig_value* v = voxgig_parse_json(text, strlen(text));
  return v ? v : voxgig_new_undef();
}
