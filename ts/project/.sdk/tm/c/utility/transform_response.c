// transform_response utility (mirrors utility/transform_response.rs).

#include "scope.h"

// The path of a transform that is one plain path, else NULL: it reads a value
// and shapes none, so its reader takes the value as it stands.
voxgig_value* form_path(voxgig_value* form) {
  size_t len = voxgig_is_string(form) ? voxgig_string_len(form) : 0;
  const char* text = 0 < len ? voxgig_as_string(form) : "";
  if (len < 3 || '`' != text[0] || '`' != text[len - 1]) return NULL;
  char before = '.';
  for (size_t i = 1; i < len - 1; i++) {
    if ('`' == text[i] || '$' == text[i] || ('.' == text[i] && '.' == before)) return NULL;
    before = text[i];
  }
  return '.' == before ? NULL : voxgig_new_string_n(text + 1, len - 2);
}

voxgig_value* transform_response_util(Context* ctx) {
  Spec* spec = ctx->spec;
  SdkResult* result = ctx->result;
  voxgig_value* point = ctx->point;

  if (spec) spec_set_step(spec, "resform");

  if (!result) return voxgig_new_undef();
  if (!result->ok) return voxgig_new_undef();

  if (result_is_event_record(ctx)) {
    result->resdata = v_share(result->body);
    return result->resdata;
  }

  voxgig_value* transform = to_map(getp(point, "transform"));
  if (v_is_noval(transform)) return voxgig_new_undef();

  voxgig_value* resform = getp(transform, "res");
  if (v_is_noval(resform) || v_is_null(resform)) return voxgig_new_undef();

  voxgig_value* store = cmap(7,
      "ok", v_bool(result->ok),
      "status", v_num((double)result->status),
      "statusText", v_str(result->status_text),
      "headers", v_share(result->headers),
      "body", v_share(result->body),
      "resdata", v_share(result->resdata),
      "resmatch", v_share(result->resmatch));

  voxgig_value* path = form_path(resform);
  voxgig_value* out = NULL == path ? voxgig_transform(store, resform, NULL) : voxgig_getpath(store, path, NULL);
  if (out && !v_is_noval(out)) {
    result->resdata = out;
    return out;
  }
  return voxgig_new_undef();
}
