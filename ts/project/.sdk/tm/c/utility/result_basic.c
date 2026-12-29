// result_basic utility (mirrors utility/result_basic.rs).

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

// A 401 or 403 to a request the auth step marked as sent without a
// credential names the options the set takes that the client has not set, and
// the feature it needed, or says auth is switched off. No mark, no hint.
// Malloc'd; empty when there is nothing to say.
static char* credential_hint(Context* ctx, int64_t status) {
  voxgig_value* mark = ctx_out_extra_get(ctx, "credential");
  voxgig_value* needs = getp(mark, "needs");
  size_t n = v_is_list(needs) ? voxgig_as_list(needs)->len : 0;
  bool sent = true;
  if ((401 != status && 403 != status) || !get_bool(mark, "sent", &sent) || sent || 0 == n) {
    return dup_str("");
  }
  bool off = false;
  if (get_bool(mark, "off", &off) && off) {
    return dup_str(": auth is switched off for this client");
  }
  voxgig_value* unset = getp(mark, "unset");
  size_t u = v_is_list(unset) ? voxgig_as_list(unset)->len : 0;
  const char* feature = get_str(mark, "feature");
  char** names = (char**)calloc(u + 1, sizeof(char*));
  size_t len = 96 + (NULL == feature ? 0 : strlen(feature));
  for (size_t i = 0; i < u; i++) {
    names[i] = voxgig_stringify(voxgig_as_list(unset)->items[i], -1);
    len += strlen(names[i]) + 5;
  }
  char* hint = (char*)malloc(len);
  hint[0] = '\0';
  if (0 < u) {
    strcat(hint, ": the ");
    for (size_t i = 0; i < u; i++) {
      if (0 < i) strcat(hint, 2 < u && i + 1 < u ? ", " : " and ");
      strcat(hint, names[i]);
      free(names[i]);
    }
    strcat(hint, 1 < u ? " options are not set" : " option is not set");
  }
  free(names);
  if (NULL != feature) {
    strcat(hint, 0 == u ? ": the " : 1 < u ? ", and the " : " and the ");
    strcat(hint, feature);
    strcat(hint, " feature is not active");
  }
  return hint;
}

SdkResult* result_basic_util(Context* ctx) {
  Response* response = ctx->response;
  SdkResult* result = ctx->result;

  if (result && response) {
    result->status = response->status;
    free(result->status_text);
    result->status_text = dup_str(response->status_text);

    if (result->status >= 400) {
      char msg[512];
      char* hint = credential_hint(ctx, (int64_t)result->status);
      snprintf(msg, sizeof(msg), "request: %lld: %s%s",
               (long long)result->status, result->status_text, hint);
      free(hint);
      if (result->err) {
        char buf[1024];
        snprintf(buf, sizeof(buf), "%s: %s", result->err->msg, msg);
        result->err = context_make_error(ctx, "request_status", buf);
      } else {
        result->err = context_make_error(ctx, "request_status", msg);
      }
    } else if (response->err) {
      result->err = response->err;
    }
  }

  return result;
}
