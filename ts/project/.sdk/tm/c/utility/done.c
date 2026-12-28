// done utility (mirrors utility/done.rs).

#include "sdk.h"

voxgig_value* done_util(Context* ctx, PNError** err) {
  clean_explain_util(ctx);

  SdkResult* result = ctx->result;
  if (result && result->ok) {
    if (err) *err = NULL;
    return v_share(result->resdata);
  }

  return make_error_util(ctx, NULL, err);
}

// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
static voxgig_value* sent_fetchdef(voxgig_value* cleaned, voxgig_value* live) {
  voxgig_value* fetchdef = v_map();
  setp(fetchdef, "url", getp(cleaned, "url"));
  setp(fetchdef, "method", getp(cleaned, "method"));
  setp(fetchdef, "headers", getp(cleaned, "headers"));
  voxgig_value* body = getp(live, "body");
  if (voxgig_is_string(body)) {
    setp(fetchdef, "bodySize", v_num((double)voxgig_string_len(body)));
  } else {
    setp(fetchdef, "bodySize", getp(live, "bodySize"));
  }
  return fetchdef;
}

// Clean the explain record in place. It is the caller's own map (Control
// keeps the pointer), so its entries are replaced by the cleaned copy's; with
// clean off the cleaned record is that map, already current.
void clean_explain_util(Context* ctx) {
  Control* c = ctx->ctrl;
  if (!control_has_explain(c)) return;
  voxgig_value* explain = c->explain;
  voxgig_value* cleaned = clean_util(ctx, explain);
  if (cleaned != explain && voxgig_is_map(cleaned)) {
    voxgig_value* live = getp(explain, "fetchdef");
    voxgig_value* copied = getp(cleaned, "fetchdef");
    if (voxgig_is_map(live) && voxgig_is_map(copied)) {
      setp(cleaned, "fetchdef", sent_fetchdef(copied, live));
    }
    voxgig_map* em = voxgig_as_map(explain);
    // Clearing releases each value; pipeline code never frees one.
    for (size_t i = 0; i < em->len; i++) voxgig_retain(em->entries[i].value);
    voxgig_map_clear(em);
    voxgig_map* cm = voxgig_as_map(cleaned);
    for (size_t i = 0; i < cm->len; i++) {
      setp(explain, cm->entries[i].key, voxgig_retain(cm->entries[i].value));
    }
  }
  // explain.result is a result_to_value snapshot, never the live result. With
  // clean off it holds that one's data, as the entity does, so it gets its own.
  voxgig_value* res = getp(explain, "result");
  if (voxgig_is_map(res)) {
    voxgig_value* k = voxgig_new_string("err");
    voxgig_delprop(res, k);
    voxgig_release(k);
    static const char* HELD[] = { "body", "resdata" };
    for (size_t i = 0; cleaned == explain && i < 2; i++) {
      voxgig_value* held = voxgig_map_get(voxgig_as_map(res), HELD[i]);
      if (held) voxgig_map_set(voxgig_as_map(res), HELD[i], v_clone(held));
    }
  }
}
