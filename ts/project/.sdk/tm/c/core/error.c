// ProjectNameError — the SDK error type (mirrors core/error.rs).

#include "sdk.h"

#include <stdlib.h>
#include <string.h>

static char* dup_str(const char* s) {
  if (!s) s = "";
  size_t n = strlen(s);
  char* d = (char*)malloc(n + 1);
  memcpy(d, s, n + 1);
  return d;
}

PNError* pn_error_new(const char* code, const char* msg) {
  PNError* e = (PNError*)calloc(1, sizeof(PNError));
  e->sdk = dup_str("ProjectName");
  e->code = dup_str(code);
  e->msg = dup_str(msg);
  e->result = NULL;
  e->spec = NULL;
  e->status = -1;
  return e;
}

bool pn_error_not_found(const PNError* e) {
  return e && 404 == e->status;
}

// What make_error attached is already cleaned; the error carries no
// context.
voxgig_value* pn_error_to_value(PNError* e) {
  if (!e) return voxgig_new_undef();
  voxgig_value* out = cmap(6,
    "sdk", v_str(e->sdk),
    "code", v_str(e->code),
    "message", v_str(e->msg),
    "status", v_num((double)e->status),
    "result", e->result ? v_share(e->result) : voxgig_new_undef(),
    "spec", e->spec ? v_share(e->spec) : voxgig_new_undef());
  if (NULL != e->resume) {
    char* json = binary_resume_token_json(e->resume);
    setp(out, "resume", json_parse(json));
    free(json);
  }
  return out;
}

char* pn_error_str(PNError* e) {
  return voxgig_jsonify(pn_error_to_value(e), NULL);
}
