// Payload validation against the model's own field types (mirrors
// feature/validate.rs and tm/ts/src/feature/validate/ValidateFeature.ts).
//
// The specs are NOT written here and not written in the model either: every
// entity field already carries a canonical type sentinel (`$STRING`,
// `$INTEGER`, a union for an OpenAPI multi-type). The generator maps them
// once (helpers/canonSpec) into the vocabulary voxgig_validate speaks and
// emits `shared_entityspec()` into core/schema.c, so a field whose type
// changes in the API spec changes what this feature enforces with no edit
// anywhere.
//
// WHAT IS CHECKED
//   outbound (PreSpec)  the payload the caller asked to send, against
//                       spec.op[opname] - the operation's request shape.
//   inbound  (PreDone)  each record the operation returned, against
//                       spec.data - the entity's own field types.
//
// WHAT IS NOT. The model carries no array element types, no nested object
// schemas, no enums, formats or bounds, so this checks the shape the model
// knows and nothing more.

#include "scope.h"
#include "validate.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  voxgig_value* spec;

  bool request;
  bool response;
  const char* mode;

  ValidateReportFn on_invalid;
  void* on_invalid_ud;
} ValidateFeature;

// By its codes, so the backticks cannot be lost in an edit.
static const char VALIDATE_OPEN_KEY[] = { 96, '$', 'O', 'P', 'E', 'N', 96, '\0' };

// The entity name for the current op: the resolved entity when present, else
// the operation's declared entity.
static const char* validate_entity_name(Context* ctx) {
  if (ctx->entity) {
    const char* name = ctx->entity->vt->get_name(ctx->entity);
    if (name && '\0' != name[0]) return name;
  }
  return ctx->op ? ctx->op->entity : "";
}

static const char* validate_op_name(Context* ctx) {
  return ctx->op && ctx->op->name ? ctx->op->name : "";
}

static voxgig_value* validate_entity_spec(ValidateFeature* vf, Context* ctx) {
  return getp(vf->spec, validate_entity_name(ctx));
}

// An operation's spec, and for a call that selects an action what that
// action's own route takes laid over it.
static voxgig_value* validate_op_spec(ValidateFeature* vf, Context* ctx, const char* opname) {
  voxgig_value* espec = validate_entity_spec(vf, ctx);
  voxgig_value* plain = getp(getp(espec, "op"), opname);
  const char* action = get_str(getp(ctx->point, "select"), "$action");
  if (NULL == action || !voxgig_is_map(plain)) return plain;
  voxgig_value* own = getp(getp(getp(espec, "action"), opname), action);
  if (!voxgig_is_map(own)) return plain;
  voxgig_value* laid = v_map();
  voxgig_map* parts[] = { voxgig_as_map(plain), voxgig_as_map(own) };
  for (size_t p = 0; p < 2; p++) {
    for (size_t i = 0; i < parts[p]->len; i++) setp(laid, parts[p]->entries[i].key, parts[p]->entries[i].value);
  }
  return laid;
}

// The spec tree with every `$OPEN` marker removed, so an undeclared key is an
// error rather than a pass. Rebuilt rather than mutated: shared_entityspec()
// hands out a process-lifetime singleton every client reads.
static voxgig_value* validate_close(voxgig_value* node) {
  if (voxgig_is_list(node)) {
    voxgig_list* l = voxgig_as_list(node);
    voxgig_value* out = v_list();
    for (size_t i = 0; i < l->len; i++) {
      voxgig_list_push(voxgig_as_list(out), validate_close(l->items[i]));
    }
    return out;
  }

  if (voxgig_is_map(node)) {
    voxgig_map* m = voxgig_as_map(node);
    voxgig_value* out = v_map();
    for (size_t i = 0; i < voxgig_map_len(m); i++) {
      const char* k = voxgig_map_key_at(m, i);
      if (0 == strcmp(k, VALIDATE_OPEN_KEY)) continue;
      setp(out, k, validate_close(voxgig_map_val_at(m, i)));
    }
    return out;
  }

  return node;
}

// A call through a handle takes its arguments from the entity's match, which
// may hold one under the name it is sent by. One the spec does not name is
// the slot's own: it is left out, for strict to find no unknown key.
static void handle_payload(Context* ctx, voxgig_value* opspec, voxgig_value* out) {
  static const char* const kinds[] = { "query", "header", "cookie", "params" };
  for (size_t k = 0; k < 4; k++) {
    voxgig_value* defs = getpath2(ctx->point, "args", kinds[k]);
    voxgig_list* dl = voxgig_is_list(defs) ? voxgig_as_list(defs) : NULL;
    for (size_t i = 0; NULL != dl && i < dl->len; i++) {
      bool path = 0 == strcmp(kinds[k], "params");
      const char* name = get_str(dl->items[i], "name");
      const char* orig = get_str(dl->items[i], "orig");
      if (NULL == name) continue;
      voxgig_value* val = path ? param_value(ctx, ctx->point, name) :
        handle_arg(ctx, ctx->point, kinds[k], dl->items[i]);
      if (v_is_noval(val) || v_is_null(val)) continue;
      if (!path) {
        if (NULL != orig) voxgig_map_erase(voxgig_as_map(out), orig);
        voxgig_map_erase(voxgig_as_map(out), name);
      }
      if (path || !v_is_noval(getp(opspec, name))) setp(out, name, val);
    }
  }
}

// The payload an operation is about to send.
//
// TWO SLOTS, AND THE OP PICKS. A body op (create/update/patch) carries the
// caller's argument in `reqdata` over the entity's `data`; a match op
// (load/list/remove) carries it in `reqmatch` over `mtch`. That is what the
// entity operations pass to context_new and what make_point reads - so
// reading `reqdata` for every op would check a `load({id})` against the
// entity's STALE stored match and reject it for the id the caller had just
// supplied.
static voxgig_value* validate_payload(Context* ctx, const char* opname, voxgig_value* opspec) {
  bool body = 0 == strcmp(opname, "create") || 0 == strcmp(opname, "update") ||
              0 == strcmp(opname, "patch");

  voxgig_value* srcs[2];
  srcs[0] = body ? ctx->data : ctx->mtch;
  srcs[1] = body ? ctx->reqdata : ctx->reqmatch;

  voxgig_value* out = v_map();
  for (int s = 0; s < 2; s++) {
    if (!voxgig_is_map(srcs[s])) continue;
    voxgig_map* m = voxgig_as_map(srcs[s]);
    for (size_t i = 0; i < voxgig_map_len(m); i++) {
      setp(out, voxgig_map_key_at(m, i), voxgig_map_val_at(m, i));
    }
  }
  if (through_handle(ctx)) handle_payload(ctx, opspec, out);

  // `$action` SELECTS A CUSTOM ENDPOINT; it is not a field of the record.
  // make_point reads it off this same argument and the request transformer
  // drops it before the body is built, so a spec built from the API's own
  // fields will never name it - and under `strict` every custom-action call
  // would be rejected for the one key that made it reachable.
  voxgig_map_erase(voxgig_as_map(out), "$action");
  // Nor is `$body`, the raw request body.
  voxgig_map_erase(voxgig_as_map(out), "$body");

  return body ? canonical_request(ctx->point, out) : out;
}

// Join the collected failures into one message. Returns a malloc'd string the
// caller frees.
static char* validate_join(voxgig_value* errs) {
  size_t total = 1;
  voxgig_list* l = voxgig_as_list(errs);
  for (size_t i = 0; i < l->len; i++) {
    const char* s = voxgig_is_string(l->items[i]) ? voxgig_as_string(l->items[i]) : "?";
    total += strlen(s) + 2;
  }

  char* out = (char*)calloc(1, total);
  for (size_t i = 0; i < l->len; i++) {
    const char* s = voxgig_is_string(l->items[i]) ? voxgig_as_string(l->items[i]) : "?";
    if (0 < i) strcat(out, "; ");
    strcat(out, s);
  }
  return out;
}

// One validate call. Errors are COLLECTED, never returned one at a time:
// voxgig_validate stops at the first failure unless given an `errs` list, and
// a caller fixing a payload wants every problem with it, not the first one.
// Failures are APPENDED to `errs`, which the caller owns; the callback gets
// those from `from` on, where a check made before this one put its own.
static void validate_check(ValidateFeature* vf, Context* ctx, voxgig_value* data,
                           voxgig_value* spec, const char* direction,
                           voxgig_value* errs, size_t from) {
  voxgig_injection* sub = voxgig_inj_new(NULL, NULL);
  sub->mode = 0;
  v_hold(&sub->errs, voxgig_new_list());

  voxgig_validate(data, spec, sub);

  voxgig_list* collected = voxgig_as_list(sub->errs);
  for (size_t i = 0; i < collected->len; i++) {
    voxgig_list_push(voxgig_as_list(errs), collected->items[i]);
  }

  voxgig_inj_free(sub);

  if (from == voxgig_list_len(voxgig_as_list(errs)) || NULL == vf->on_invalid) return;

  // A callback receiving every failure, whatever `mode` does with it, so a
  // client can log or count invalid payloads without changing what the SDK
  // returns.
  voxgig_value* reported = v_list();
  voxgig_list* all = voxgig_as_list(errs);
  for (size_t i = from; i < all->len; i++) {
    voxgig_list_push(voxgig_as_list(reported), all->items[i]);
  }

  voxgig_value* report = clean_util(ctx, cmap(5,
      "entity", v_str(validate_entity_name(ctx)),
      "op", v_str(validate_op_name(ctx)),
      "direction", v_str(direction),
      "errs", reported,
      "data", data));
  v_window* w = window_open();
  vf->on_invalid(report, vf->on_invalid_ud);
  window_close(w);
}

// A lifted value as file content: a string's bytes, or a list of them,
// described; NULL for anything else. A list of numbers is not content.
static voxgig_value* describe_content(voxgig_value* value) {
  if (voxgig_is_string(value)) {
    return cmap(2, "binary$", v_str("bytes"), "size", v_num((double)voxgig_string_len(value)));
  }
  if (!voxgig_is_list(value)) return NULL;
  voxgig_list* l = voxgig_as_list(value);
  voxgig_value* out = v_list();
  for (size_t i = 0; i < l->len; i++) {
    if (v_is_noval(l->items[i]) || v_is_null(l->items[i])) continue;
    voxgig_value* item = voxgig_is_string(l->items[i]) ? describe_content(l->items[i]) : NULL;
    if (NULL == item) return NULL;
    voxgig_list_push(voxgig_as_list(out), item);
  }
  return out;
}

static const char* type_word(voxgig_value* v) {
  return voxgig_is_list(v) ? "a list holding other values" : voxgig_is_number(v) ? "number"
    : voxgig_is_bool(v) ? "boolean" : voxgig_is_map(v) ? "object" : "a value of another type";
}

static bool named(voxgig_value* names, const char* name) {
  return !v_is_noval(getp(names, name));
}

// A binary field's value was lifted out of the data before this hook, or
// given as a source beside it: checked as file content and described in the
// payload, never typed as text. Answers the spec to check against.
static voxgig_value* lifted_content(Context* ctx, voxgig_value* opspec, voxgig_value* payload,
                                    voxgig_value* errs) {
  voxgig_value* found = v_map();
  for (size_t i = 0; i < ctx->ngiven; i++) {
    const char* name = ctx->given[i].name;
    if (NULL == name || '\0' == name[0] || 0 == strcmp(name, "$body")) continue;
    voxgig_value* desc = binary_source_describe(&ctx->given[i].source);
    voxgig_value* had = getp(found, name);
    if (v_is_noval(had)) {
      setp(found, name, desc);
    } else {
      if (!voxgig_is_list(had)) {
        had = clist(1, had);
        setp(found, name, had);
      }
      voxgig_list_push(voxgig_as_list(had), desc);
    }
  }
  if (voxgig_is_map(ctx->lifted)) {
    voxgig_map* lm = voxgig_as_map(ctx->lifted);
    for (size_t i = 0; i < lm->len; i++) {
      const char* name = lm->entries[i].key;
      if (0 == strcmp(name, "$body") || named(found, name)) continue;
      voxgig_value* desc = describe_content(lm->entries[i].value);
      if (NULL == desc) {
        char msg[320];
        snprintf(msg, sizeof(msg), "Expected field %s to be file content (a binary source, bytes "
          "or a string), but found %s.", name, type_word(lm->entries[i].value));
        voxgig_list_push(voxgig_as_list(errs), v_str(msg));
        desc = v_null();
      }
      setp(found, name, desc);
    }
  }
  voxgig_map* fm = voxgig_as_map(found);
  if (0 == fm->len || !voxgig_is_map(opspec)) return opspec;
  voxgig_value* spec = v_map();
  voxgig_map* om = voxgig_as_map(opspec);
  for (size_t i = 0; i < om->len; i++) setp(spec, om->entries[i].key, om->entries[i].value);
  for (size_t i = 0; i < fm->len; i++) {
    setp(spec, fm->entries[i].key, v_str("`$ANY`"));
    setp(payload, fm->entries[i].key, fm->entries[i].value);
  }
  return spec;
}

// Outbound. make_spec surfaces an out_spec_err before the request is built,
// the same seam rbac uses one stage earlier through out_point_err.
static void validate_pre_spec(ValidateFeature* vf, Context* ctx) {
  if (!vf->active || !vf->request) return;

  const char* opname = validate_op_name(ctx);
  voxgig_value* opspec = validate_op_spec(vf, ctx, opname);
  if (v_is_noval(opspec) || v_is_null(opspec)) return;

  voxgig_value* errs = v_list();
  voxgig_value* payload = validate_payload(ctx, opname, opspec);
  voxgig_value* checked = lifted_content(ctx, opspec, payload, errs);
  validate_check(vf, ctx, payload, checked, "request", errs, 0);

  if (0 == voxgig_list_len(voxgig_as_list(errs))) return;
  if (0 == strcmp(vf->mode, "report")) return;

  char* joined = validate_join(errs);
  size_t msgsz = strlen(joined) + strlen(opname) + 128;
  char* msg = (char*)malloc(msgsz);
  snprintf(msg, msgsz, "Invalid %s request for entity \"%s\": %s", opname,
           validate_entity_name(ctx), joined);
  free(joined);

  ctx_out_set_spec_err(ctx, context_make_error(ctx, "validate_failed", msg));
  free(msg);
}

// Inbound. PreDone rather than PreResult: the records are extracted from the
// response body by make_result, which runs between the two, so at PreResult
// there is nothing to check but the envelope.
//
// HOOK ORDER MATTERS HERE, and the default order is not the one you want.
// PreDone hooks fire in feature ADD order, which defaults to `test` first and
// then names sorted - and `validate` sorts last, after audit, cost, debug,
// metrics and telemetry. Those observers therefore record the operation as a
// success before this hook has looked at it. Activating features as an
// ORDERED LIST fixes it.
static void validate_pre_done(ValidateFeature* vf, Context* ctx) {
  if (!vf->active || !vf->response) return;

  voxgig_value* dataspec = getp(validate_entity_spec(vf, ctx), "data");
  if (v_is_noval(dataspec) || v_is_null(dataspec)) return;

  SdkResult* result = ctx->result;
  if (NULL == result) return;

  voxgig_value* resdata = result->resdata;
  if (v_is_noval(resdata) || v_is_null(resdata)) return;

  // A list op returns many records and a load returns one; both are checked
  // against the same record spec, because they are the same entity.
  //
  // NO UNWRAP STEP, unlike the ts and go ports: make_result already stores a
  // list entry as the item's own data (a voxgig_value cannot hold an Entity),
  // so what arrives here is records either way.
  voxgig_value* errs = v_list();
  if (voxgig_is_list(resdata)) {
    voxgig_list* l = voxgig_as_list(resdata);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_value* record = l->items[i];
      if (v_is_noval(record) || v_is_null(record)) continue;

      // A NON-OBJECT IS A FAILURE, not something to skip. A load that
      // answered 42 where the entity's spec wants a record must not pass this
      // feature silently - struct rejects it with the field it could not find.
      validate_check(vf, ctx, record, dataspec, "response", errs,
                     voxgig_list_len(voxgig_as_list(errs)));
    }
  } else {
    validate_check(vf, ctx, resdata, dataspec, "response", errs, 0);
  }

  if (0 == voxgig_list_len(voxgig_as_list(errs))) return;
  if (0 == strcmp(vf->mode, "report")) return;

  char* joined = validate_join(errs);
  size_t msgsz = strlen(joined) + 128;
  char* msg = (char*)malloc(msgsz);
  snprintf(msg, msgsz, "Invalid response for entity \"%s\": %s",
           validate_entity_name(ctx), joined);
  free(joined);

  PNError* err = context_make_error(ctx, "validate_failed", msg);
  free(msg);

  // BOTH, and `ok` is the load-bearing half: done returns resdata whenever
  // result->ok is true and never looks at err, so setting the error alone
  // would hand the caller the very records that failed the spec.
  result->ok = false;
  result->err = err;

  // AND THE DATA GOES. The load/update paths copy result->resdata into the
  // entity's own state on any non-null value, BEFORE done raises - so
  // rejecting the operation while leaving the records in place would leave
  // the caller holding an entity populated from a payload this feature had
  // just declared invalid.
  result->resdata = v_undef();
}

static const char* validate_name(Feature* f) { return ((ValidateFeature*)f)->name; }
static bool validate_active(Feature* f) { return ((ValidateFeature*)f)->active; }
static voxgig_value* validate_add_options(Feature* f) {
  return ((ValidateFeature*)f)->add_opts;
}

static void validate_init(Feature* f, Context* ctx, voxgig_value* options) {
  (void)ctx;
  ValidateFeature* vf = (ValidateFeature*)f;
  vf->options = options;
  vf->active = fopt_bool(options, "active", false);

  // DEFAULTS ARE APPLIED HERE, not by the option spec. The model's
  // `config.options` documents them and types them; it does not inject them,
  // because each feature entry in the spec is optional and struct fills in
  // nothing through an optional union. So every feature resolves its own.
  vf->request = fopt_bool(options, "request", true);
  vf->response = fopt_bool(options, "response", false);

  // FAIL CLOSED. Only the exact string "report" selects report mode, so a
  // typo (`mode: "thow"`) still rejects rather than silently turning
  // enforcement off - the failure nobody would notice. The option spec
  // rejects the typo outright; this is what happens if it ever does not.
  vf->mode = 0 == strcmp(fopt_str(options, "mode", "throw"), "report") ? "report" : "throw";

  // `strict` is applied ONCE, here, by rebuilding the spec tree without the
  // `$OPEN` markers - rather than per call, which would clone a spec for
  // every request an SDK ever makes.
  feature_validate_spec(f, shared_entityspec());
}

static void validate_hook(Feature* f, const char* name, Context* ctx) {
  ValidateFeature* vf = (ValidateFeature*)f;
  if (0 == strcmp(name, "PreSpec")) {
    validate_pre_spec(vf, ctx);
  } else if (0 == strcmp(name, "PreDone")) {
    validate_pre_done(vf, ctx);
  }
}

static const FeatureVT VALIDATE_VT = {
  validate_name, validate_active, validate_add_options, validate_init,
  validate_hook, NULL,
};

Feature* feature_validate_new(void) {
  ValidateFeature* vf = (ValidateFeature*)v_defer(calloc(1, sizeof(ValidateFeature)), free);
  vf->base.vt = &VALIDATE_VT;
  vf->name = "validate";
  vf->active = true; // matches rust new() (overridden by init from options)
  vf->add_opts = NULL;
  vf->options = voxgig_new_undef();
  vf->spec = v_keep(voxgig_new_map());
  v_slot(&vf->spec);
  vf->request = true;
  vf->response = false;
  vf->mode = "throw";
  vf->on_invalid = NULL;
  vf->on_invalid_ud = NULL;
  return (Feature*)vf;
}

// The `onInvalid` callback, set after construction (feature/validate.h).
void feature_validate_on_invalid(Feature* f, ValidateReportFn fn, void* ud) {
  ValidateFeature* vf = (ValidateFeature*)f;
  vf->on_invalid = fn;
  vf->on_invalid_ud = ud;
}

void feature_validate_spec(Feature* f, voxgig_value* spec) {
  ValidateFeature* vf = (ValidateFeature*)f;
  v_scope* scope = scope_open();
  v_hold(&vf->spec, fopt_bool(vf->options, "strict", false) ? validate_close(spec) : spec);
  scope_close(scope);
}
