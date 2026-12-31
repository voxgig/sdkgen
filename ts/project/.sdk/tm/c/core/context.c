// Operation context (mirrors core/context.rs). Plain heap struct; single
// threaded — fields mutated in place.

#include "scope.h"

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static char* dup_str(const char* s) {
  if (!s) s = "";
  size_t n = strlen(s);
  char* d = (char*)malloc(n + 1);
  memcpy(d, s, n + 1);
  return d;
}

PNError* context_make_error(Context* ctx, const char* code, const char* msg) {
  (void)ctx;
  return pn_error_new(code, msg);
}

Utility* context_util(Context* ctx) { return ctx->utility; }

voxgig_value* context_to_value(Context* ctx) {
  if (!ctx) return voxgig_new_undef();
  voxgig_value* response = voxgig_new_undef();
  if (ctx->response) {
    response = cmap(3,
      "status", v_num((double)ctx->response->status),
      "statusText", v_str(ctx->response->status_text),
      "headers", ctx->response->headers ? v_share(ctx->response->headers) : voxgig_new_undef());
  }
  voxgig_value* record = cmap(6,
    "id", v_str(ctx->id),
    "op", cmap(2,
      "entity", v_str(ctx->op ? ctx->op->entity : ""),
      "name", v_str(ctx->op ? ctx->op->name : "")),
    "spec", ctx->spec ? spec_to_value(ctx->spec) : voxgig_new_undef(),
    "result", ctx->result ? result_to_value(ctx->result) : voxgig_new_undef(),
    "response", response,
    "meta", ctx->meta ? v_share(ctx->meta) : voxgig_new_undef());
  return clean_util(ctx, record);
}

char* context_str(Context* ctx) {
  v_scope* step = scope_step();
  char* text = voxgig_jsonify(context_to_value(ctx), NULL);
  scope_close(step);
  return text;
}

void ctx_out_set_point_val(Context* ctx, voxgig_value* v) {
  ctx->out_point_kind = OUT_VAL;
  ctx->out_point_val = v;
  ctx->out_point_err = NULL;
}
void ctx_out_set_point_err(Context* ctx, PNError* e) {
  ctx->out_point_kind = OUT_ERR;
  ctx->out_point_err = e;
  ctx->out_point_val = NULL;
}
void ctx_out_set_spec_err(Context* ctx, PNError* e) {
  ctx->out_spec_err = e;
}
voxgig_value* ctx_out_extra_get(Context* ctx, const char* key) {
  return getp(ctx->out_extra, key);
}
void ctx_out_extra_set(Context* ctx, const char* key, voxgig_value* v) {
  setp(ctx->out_extra, key, v);
}

static Operation* resolve_op(Context* ctx, const char* opname) {
  const char* entname = ctx->entity ? ctx->entity->vt->get_name(ctx->entity) : "";

  if (opname == NULL || opname[0] == '\0') {
    return operation_new(voxgig_new_map());
  }

  voxgig_value* opcfg;
  {
    const char* keys[5] = {"entity", entname, "op", opname, NULL};
    opcfg = getpath_c(ctx->config, keys);
  }

  const char* input =
      (strcmp(opname, "update") == 0 || strcmp(opname, "create") == 0 ||
       strcmp(opname, "patch") == 0) ? "data" : "match";

  voxgig_value* targets = getp(opcfg, "points");
  if (!voxgig_is_list(targets)) targets = voxgig_new_list();

  voxgig_value* opmap = cmap(4, "entity", v_str(entname), "name", v_str(opname),
                            "input", v_str(input), "points", targets);
  return operation_new(opmap);
}

static void context_free(void* ptr) {
  free(((Context*)ptr)->id);
  free(ptr);
}

// A map the caller may replace or release before the context ends.
static voxgig_value* map_or_new(Context* ctx, voxgig_value* v) {
  if (!voxgig_is_map(v)) return voxgig_new_map();
  voxgig_value* cut = ring_cut(v);
  if (cut != v) ctx->circular = true;
  return voxgig_retain(cut);
}

Context* context_new(CtxSpec cs, Context* basectx) {
  Context* ctx = (Context*)v_defer(calloc(1, sizeof(Context)), context_free);

  char idbuf[32];
  snprintf(idbuf, sizeof(idbuf), "C%lld", (long long)(rand_int(90000000) + 10000000));
  ctx->id = dup_str(idbuf);

  ctx->out_point_kind = OUT_NONE;
  ctx->out_extra = voxgig_new_map();

  // Client.
  ctx->client = cs.client ? cs.client : (basectx ? basectx->client : NULL);
  // Utility.
  ctx->utility = cs.utility ? cs.utility : (basectx ? basectx->utility : NULL);

  // Ctrl.
  if (cs.ctrl) {
    Control* c = control_new();
    bool t;
    if (get_bool(cs.ctrl, "throw", &t)) { c->has_throw = true; c->throw_v = t; }
    voxgig_value* explain = getp(cs.ctrl, "explain");
    if (voxgig_is_map(explain)) c->explain = explain;
    const char* actor = get_str(cs.ctrl, "actor");
    if (actor) { free(c->actor); c->actor = dup_str(actor); }
    voxgig_value* paging = getp(cs.ctrl, "paging");
    if (voxgig_is_map(paging)) c->paging = ring_cut(paging);
    voxgig_value* transfer = getp(cs.ctrl, "transfer");
    if (voxgig_is_map(transfer)) c->transfer = transfer;
    c->record = binary_transfer_of(transfer);
    voxgig_value* signal = getp(cs.ctrl, "signal");
    if (voxgig_is_func(signal)) c->signal = signal;
    const char* accept = get_str(cs.ctrl, "accept");
    if (accept) c->accept = dup_str(accept);
    voxgig_value* headers = getp(cs.ctrl, "headers");
    if (voxgig_is_map(headers)) c->headers = ring_cut(headers);
    ctx->ctrl = c;
  } else if (cs.ctrl_obj) {
    ctx->ctrl = cs.ctrl_obj;
    // An empty opname is no operation, exactly as resolve_op reads it below
    // and as the cpp port's cs.opname.empty() reads it.
  } else if (basectx && (!cs.opname || cs.opname[0] == '\0')) {
    ctx->ctrl = basectx->ctrl;
  } else {
    ctx->ctrl = control_new();
  }

  // Meta.
  if (cs.meta) {
    ctx->meta = cs.meta;
  } else if (basectx && voxgig_is_map(basectx->meta)) {
    ctx->meta = basectx->meta;
  } else {
    ctx->meta = voxgig_new_map();
  }

  // Config / entopts / options / entity / shared: fall back to base.
  ctx->config = cs.config ? cs.config : (basectx ? basectx->config : voxgig_new_undef());
  ctx->entopts = cs.entopts ? cs.entopts : (basectx ? basectx->entopts : voxgig_new_undef());
  ctx->options = cs.options ? cs.options : (basectx ? basectx->options : voxgig_new_undef());
  ctx->cleancfg = cs.cleancfg ? cs.cleancfg : (basectx ? basectx->cleancfg : voxgig_new_undef());
  ctx->optable = cs.optable ? cs.optable : (basectx ? basectx->optable : NULL);
  ctx->entity = cs.entity ? cs.entity : (basectx ? basectx->entity : NULL);
  if (cs.shared) {
    ctx->shared = cs.shared;
  } else if (basectx && voxgig_is_map(basectx->shared)) {
    ctx->shared = basectx->shared;
  } else {
    ctx->shared = voxgig_new_undef();
  }

  // Data maps (never inherited).
  ctx->data = map_or_new(ctx, cs.data);
  ctx->reqdata = map_or_new(ctx, cs.reqdata);
  ctx->mtch = map_or_new(ctx, cs.mtch);
  ctx->reqmatch = map_or_new(ctx, cs.reqmatch);

  // Point / spec / result / response: fall back to base.
  if (cs.point) {
    ctx->point = cs.point;
  } else if (basectx && voxgig_is_map(basectx->point)) {
    ctx->point = basectx->point;
  } else {
    ctx->point = voxgig_new_undef();
  }
  ctx->spec = cs.spec ? cs.spec : (basectx ? basectx->spec : NULL);
  ctx->result = cs.result ? cs.result : (basectx ? basectx->result : NULL);
  ctx->response = cs.response ? cs.response : (basectx ? basectx->response : NULL);

  ctx->transfer = NULL != ctx->ctrl ? ctx->ctrl->record : NULL;
  ctx->given = cs.sources;
  ctx->ngiven = cs.nsources;
  ctx->lifted = voxgig_new_map();

  // Resolve operation.
  ctx->op = resolve_op(ctx, cs.opname);

  return ctx;
}
