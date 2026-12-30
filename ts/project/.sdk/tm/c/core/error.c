// ProjectNameError — the SDK error type (mirrors core/error.rs).

#define V_SCOPE_RAW
#include "scope.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char* dup_str(const char* s) {
  if (!s) s = "";
  size_t n = strlen(s);
  char* d = (char*)malloc(n + 1);
  memcpy(d, s, n + 1);
  return d;
}

static PNError* error_of(const char* code, const char* msg) {
  PNError* e = (PNError*)calloc(1, sizeof(PNError));
  e->sdk = dup_str("ProjectName");
  e->code = dup_str(code);
  e->msg = dup_str(msg);
  e->result = NULL;
  e->spec = NULL;
  e->status = -1;
  return e;
}

PNError* pn_error_new(const char* code, const char* msg) {
  return pn_error_note(error_of(code, msg));
}

PNError* scoped_pn_error_new(const char* code, const char* msg) {
  return pn_error_own(error_of(code, msg));
}

void pn_error_free(PNError* e) {
  if (NULL == e) return;
  if (0 < e->shared) {
    e->shared--;
    return;
  }
  free(e->sdk);
  free(e->code);
  free(e->msg);
  voxgig_release(e->result);
  voxgig_release(e->spec);
  voxgig_release(e->timeout);
  pn_error_free(e->cause);
  binary_resume_token_free(e->resume);
  free(e);
}

PNError* unsupported_op(const char* opname, const char* entityname) {
  char buf[256];
  snprintf(buf, sizeof(buf), "operation '%s' not supported by entity '%s'",
           opname, entityname);
  return pn_error_new("unsupported_op", buf);
}

// A GraphQL server says so in its errors, under any status.
bool pn_error_not_found(const PNError* e) {
  return e && (404 == e->status || (e->code && 0 == strcmp("request_notfound", e->code)));
}

// What make_error attached is already cleaned; the error carries no
// context.
static voxgig_value* record_of(PNError* e) {
  if (!e) return v_noval();
  voxgig_value* out = voxgig_new_map();
  voxgig_map* m = voxgig_as_map(out);
  voxgig_map_set(m, "sdk", voxgig_new_string(e->sdk));
  voxgig_map_set(m, "code", voxgig_new_string(e->code));
  voxgig_map_set(m, "message", voxgig_new_string(e->msg));
  voxgig_map_set(m, "status", voxgig_new_double((double)e->status));
  if (!v_is_noval(e->result)) voxgig_map_set(m, "result", voxgig_retain(e->result));
  if (!v_is_noval(e->spec)) voxgig_map_set(m, "spec", voxgig_retain(e->spec));
  if (NULL != e->resume) {
    char* json = binary_resume_token_json(e->resume);
    voxgig_map_set(m, "resume", json_parse(json));
    free(json);
  }
  return out;
}

voxgig_value* pn_error_to_value(PNError* e) { return v_note(record_of(e)); }

voxgig_value* scoped_pn_error_to_value(PNError* e) { return v_own(record_of(e)); }

char* pn_error_str(PNError* e) {
  voxgig_value* record = record_of(e);
  char* text = voxgig_jsonify(record, NULL);
  voxgig_release(record);
  return text;
}
