#include "entity_base.h"

#include <stdlib.h>
#include <string.h>

// `active` is the one entity option; any other member of the accessor's
// argument starts the match, so an argument holding `planet_id` names the parent.
Entity* entity_new(const EntityVT* vt, const char* name, ProjectNameSDK* client,
                   voxgig_value* entarg) {
  EntityBase* self = (EntityBase*)calloc(1, sizeof(EntityBase));
  v_scope* scope = scope_open();

  voxgig_value* entopts = voxgig_new_map();
  voxgig_value* mtch = voxgig_new_map();
  if (voxgig_is_map(entarg)) {
    voxgig_map* m = voxgig_as_map(entarg);
    for (size_t i = 0; i < m->len; i++) {
      const char* key = m->entries[i].key;
      setp(0 == strcmp(key, "active") ? entopts : mtch, key, voxgig_clone(m->entries[i].value));
    }
  }

  bool act;
  if (!get_bool(entopts, "active", &act)) {
    setp(entopts, "active", v_bool(true));
  } else if (act != false) {
    setp(entopts, "active", v_bool(true));
  }

  self->base.vt = vt;
  self->name = v_text(strdup(name));
  self->client = client;
  client->holders++;
  self->utility = utility_copy(client->utility);
  self->entopts = entopts;
  self->data = v_keep(voxgig_new_map());
  v_slot(&self->data);
  self->mtch = v_keep(mtch);
  v_slot(&self->mtch);

  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.entity = (Entity*)self;
  cs.entopts = entopts;
  Context* entctx = make_context_util(cs, sdk_get_root_ctx(client));

  feature_hook_util(entctx, "PostConstructEntity");

  self->entctx = entctx;
  self->memory = scope_rest(scope);
  return (Entity*)self;
}

void entity_end(Entity* e) {
  EntityBase* self = (EntityBase*)e;
  ProjectNameSDK* client = self->client;
  if (NULL != client->binary && NULL != client->binary->forget) {
    client->binary->forget(client->binary->feature, e);
  }
  scope_end(self->memory);
  free(self);
  projectname_sdk_free(client);
}

void entity_free(Entity* e) {
  if (NULL == e || NULL == e->vt->end) return;
  if (0 < e->readers) e->readers--;
  else e->vt->end(e);
}

void entity_list_free(Entity** list) {
  for (size_t i = 0; NULL != list && NULL != list[i]; i++) entity_free(list[i]);
  free(list);
}

// A new entity of the same client, with the options of this one.
Entity* entity_make(Entity* e) {
  EntityBase* self = (EntityBase*)e;
  return entity_new(e->vt, self->name, self->client, self->entopts);
}

const char* entity_get_name(Entity* e) {
  return ((EntityBase*)e)->name;
}

ProjectNameSDK* entity_client(Entity* e) {
  return ((EntityBase*)e)->client;
}

BinarySessionState** entity_session_state(Entity* e) {
  return &((EntityBase*)e)->session;
}

// A remove resolves to the entity, marked deleted. The instance KEEPS the
// data it held - a caller can still read what was deleted - but it is no
// longer a live record.
void entity_mark_deleted(Entity* e) {
  ((EntityBase*)e)->deleted = true;
}

bool entity_deleted(Entity* e) {
  return ((EntityBase*)e)->deleted;
}

voxgig_value* entity_data(Entity* e, voxgig_value* args) {
  EntityBase* self = (EntityBase*)e;
  v_scope* step = scope_step();
  if (args && !v_is_noval(args) && !v_is_null(args)) {
    v_hold(&self->data, voxgig_clone(args));
    feature_hook_util(self->entctx, "SetData");
  }
  feature_hook_util(self->entctx, "GetData");
  return scope_out(step, voxgig_clone(self->data), NULL);
}

voxgig_value* entity_held_data(Entity* e) { return ((EntityBase*)e)->data; }

voxgig_value* entity_matchv(Entity* e, voxgig_value* args) {
  EntityBase* self = (EntityBase*)e;
  v_scope* step = scope_step();
  if (args && !v_is_noval(args) && !v_is_null(args)) {
    voxgig_value* cloned = to_map(voxgig_clone(args));
    v_hold(&self->mtch, voxgig_is_map(cloned) ? cloned : voxgig_new_map());
    feature_hook_util(self->entctx, "SetMatch");
  }
  feature_hook_util(self->entctx, "GetMatch");
  return scope_out(step, voxgig_clone(self->mtch), NULL);
}

void entity_store_match(EntityBase* self, Context* ctx) {
  SdkResult* result = ctx->result;
  if (result && voxgig_is_map(result->resmatch)) v_hold(&self->mtch, result->resmatch);
}

void entity_store_data(EntityBase* self, Context* ctx) {
  SdkResult* result = ctx->result;
  if (result && !v_is_noval(result->resdata) && !v_is_null(result->resdata)) {
    voxgig_value* m = to_map(result->resdata);
    v_hold(&self->data, voxgig_is_map(m) ? m : voxgig_new_map());
  }
}

void entity_store_result(EntityBase* self, Context* ctx) {
  entity_store_match(self, ctx);
  entity_store_data(self, ctx);
}

// A failed step leaves through make_error, then PreDone, which it skipped.
static voxgig_value* failed(Context* ctx, PNError* e, PNError** err) {
  voxgig_value* out = make_error_util(ctx, e, err);
  feature_hook_util(ctx, "PreDone");
  return out;
}

// Pipeline: make_point -> make_spec -> make_request -> make_response ->
// make_result -> post_done -> done. Feature hooks fire between stages.
voxgig_value* entity_run_op(EntityBase* self, Context* ctx, entity_postdone_fn post_done,
                            PNError** err) {
  PNError* e = NULL;

  // #PrePoint-Hook

  voxgig_value* point = make_point_util(ctx, &e);
  if (e) return failed(ctx, e, err);
  ctx_out_set_point_val(ctx, point);

  // #PreSpec-Hook

  Spec* spec = make_spec_util(ctx, &e);
  if (e) return failed(ctx, e, err);
  ctx->out_spec = spec;

  // #PreRequest-Hook

  Response* resp = make_request_util(ctx, &e);
  if (e) return failed(ctx, e, err);
  ctx->out_request = resp;

  // #PreResponse-Hook

  Response* resp2 = make_response_util(ctx, &e);
  if (e) return failed(ctx, e, err);
  ctx->out_response = resp2;

  // #PreResult-Hook

  SdkResult* result = make_result_util(ctx, &e);
  if (e) return failed(ctx, e, err);
  ctx->out_result = result;

  // #PreDone-Hook

  post_done(self, ctx);

  return done_util(ctx, err);
}

// The items of what done or make_error hands back: NULL with *err set, or
// under `throw: false` the data there is, as a List.
static voxgig_value* stream_items(voxgig_value* data, PNError** err) {
  if (*err) return NULL;
  voxgig_value* out = voxgig_new_list();
  if (voxgig_is_list(data)) {
    voxgig_list* l = voxgig_as_list(data);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_list_push(voxgig_as_list(out), l->items[i]);
    }
  } else if (data && !v_is_noval(data) && !v_is_null(data)) {
    voxgig_list_push(voxgig_as_list(out), data);
  }
  return out;
}

static voxgig_value* stream_run(EntityBase* self, const char* action, voxgig_value* args,
                                voxgig_value* callopts, PNError** err) {
  voxgig_value* stream_opts = voxgig_is_map(callopts) ? callopts : voxgig_new_map();

  // A copy: the caller's ctrl gains no key, and explain stays its own record.
  voxgig_value* ctrl = voxgig_new_map();
  voxgig_value* given = to_map(getp(stream_opts, "ctrl"));
  if (voxgig_is_map(given)) {
    voxgig_map* gm = voxgig_as_map(given);
    for (size_t i = 0; i < gm->len; i++) {
      setp(ctrl, gm->entries[i].key, gm->entries[i].value);
    }
  }
  setp(ctrl, "stream", stream_opts);

  voxgig_value* reqmatch = to_map(args);
  if (!voxgig_is_map(reqmatch)) reqmatch = voxgig_new_map();

  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = action;
  cs.ctrl = ctrl;
  cs.mtch = self->mtch;
  cs.data = self->data;
  cs.reqmatch = reqmatch;
  Context* ctx = make_context_util(cs, self->entctx);

  PNError* pe = NULL;

  feature_hook_util(ctx, "PrePoint");
  voxgig_value* point = make_point_util(ctx, &pe);
  if (pe) return stream_items(failed(ctx, pe, err), err);
  ctx_out_set_point_val(ctx, point);

  feature_hook_util(ctx, "PreSpec");
  Spec* spec = make_spec_util(ctx, &pe);
  if (pe) return stream_items(failed(ctx, pe, err), err);
  ctx->out_spec = spec;

  feature_hook_util(ctx, "PreRequest");
  Response* resp = make_request_util(ctx, &pe);
  if (pe) return stream_items(failed(ctx, pe, err), err);
  ctx->out_request = resp;

  feature_hook_util(ctx, "PreResponse");
  Response* resp2 = make_response_util(ctx, &pe);
  if (pe) return stream_items(failed(ctx, pe, err), err);
  ctx->out_response = resp2;

  feature_hook_util(ctx, "PreResult");
  SdkResult* result = make_result_util(ctx, &pe);
  if (pe) return stream_items(failed(ctx, pe, err), err);
  ctx->out_result = result;

  feature_hook_util(ctx, "PreDone");

  // Inbound: prefer the streaming feature's incremental producer; else fall
  // back to the materialised items so `stream` always yields.
  SdkResult* res = ctx->result;
  if (res && res->stream) {
    // done() does not run on this path, so its record is cleaned here.
    clean_explain_util(ctx);
    v_window* w = window_open();
    voxgig_value* items = window_take(w, res->stream(res->stream_ud));
    window_close(w);
    v_own(items);
    return items;
  }

  return stream_items(done_util(ctx, err), err);
}

// Streaming operation. Runs `action` through the full pipeline and returns a
// List of the result items, so the `streaming` feature's incremental output,
// when that feature is active, is reachable from a generated entity (a
// normal op call materialises the whole result). This runtime is synchronous
// and C has no lazy iterators, so the returned value is a List cursor the
// caller walks (voxgig_as_list). `callopts` parameterises the call:
//   - inbound (download): the items/chunks the streaming feature produces when
//     active, else the materialised items;
//   - `ctrl` (pipeline control) threads pipeline options.
voxgig_value* entity_stream(Entity* e, const char* action, voxgig_value* args,
                            voxgig_value* callopts, PNError** err) {
  v_scope* scope = scope_open();
  PNError* failure = NULL;
  voxgig_value* items = stream_run((EntityBase*)e, action, args, callopts, &failure);
  items = scope_out(scope, items, &failure);
  if (NULL != err) *err = failure;
  else pn_error_free(failure);
  return items;
}
