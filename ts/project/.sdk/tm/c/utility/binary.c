// Binary sources, the lift and the body items (mirrors utility/BinaryUtility.ts).
// Nothing here opens a file: a string is content.

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RAW_BODY "$body"
#define MAX_BUFFER_DEFAULT 16777216

BinarySource binary_bytes(const void* data, size_t len, const char* name, const char* type) {
  BinarySource src;
  src.data = (const uint8_t*)data;
  src.len = NULL == data ? 0 : len;
  src.name = name;
  src.type = NULL != type && '\0' != type[0] ? type : NULL;
  src.reader = NULL;
  return src;
}

voxgig_value* binary_source_describe(const BinarySource* src) {
  BinaryReader* r = src->reader;
  voxgig_value* desc = cmap(1, "binary$", v_str(NULL == r ? "bytes" : r->kind));
  int64_t size = NULL == r ? (int64_t)src->len : r->size;
  if (0 <= size) setp(desc, "size", v_int(size));
  if (NULL != src->type) setp(desc, "type", v_str(src->type));
  return desc;
}

void binary_source_free(BinarySource* src) {
  if (NULL != src && NULL != src->reader) {
    src->reader->destroy(src->reader);
    src->reader = NULL;
  }
}

static PNError* plugin_inactive(Context* ctx, const char* what, const char* plugin) {
  char msg[192];
  snprintf(msg, sizeof(msg), "%s needs the binary feature's %s plugin, which this SDK does "
    "not have active.", what, plugin);
  return context_make_error(ctx, "binary_feature_inactive", msg);
}

BinarySource binary_stream(ProjectNameSDK* client, BinaryReadFn read, void* user, int64_t size,
                           const char* name, const char* type, PNError** err) {
  BinaryApi* api = client->binary;
  PNError* failed = NULL;
  BinarySource source = binary_bytes(NULL, 0, NULL, NULL);
  if (NULL == api || NULL == api->stream_source || !api->has(api->feature, "stream")) {
    failed = plugin_inactive(client->rootctx, "binary_stream()", "stream");
  } else {
    source = api->stream_source(api->feature, client->rootctx, read, user, size, name, type, &failed);
  }
  *err = pn_error_handed(failed);
  return source;
}

BinarySource binary_path(ProjectNameSDK* client, const char* path, const char* name,
                         const char* type, PNError** err) {
  BinaryApi* api = client->binary;
  PNError* failed = NULL;
  BinarySource source = binary_bytes(NULL, 0, NULL, NULL);
  if (NULL == api || NULL == api->path_source || !api->has(api->feature, "fs")) {
    failed = plugin_inactive(client->rootctx, "binary_path()", "fs");
  } else {
    source = api->path_source(api->feature, client->rootctx, path, name, type, &failed);
  }
  *err = pn_error_handed(failed);
  return source;
}

bool binary_has_plugin(ProjectNameSDK* client, const char* name) {
  BinaryApi* api = NULL == client ? NULL : client->binary;
  return NULL != api && api->has(api->feature, name);
}

voxgig_value* binary_signal(volatile int* flag) { return cancel_signal(flag); }

bool binary_aborted(Context* ctx) { return NULL != ctx && control_cancelled(ctx->ctrl); }

static voxgig_value* transfer_inj(voxgig_injection* inj, voxgig_value* val, const char* ref,
                                  voxgig_value* store, void* ud) {
  (void)inj; (void)val; (void)ref; (void)store; (void)ud;
  return voxgig_new_undef();
}

voxgig_value* binary_transfer_value(BinaryTransfer* t) {
  return voxgig_new_injector(transfer_inj, t);
}

BinaryTransfer* binary_transfer_of(voxgig_value* v) {
  if (NULL == v || !voxgig_is_func(v)) return NULL;
  const voxgig_func* f = &v->as.fn;
  return f->kind == VOXGIG_FUNC_INJECTOR && f->fn.inj == transfer_inj ? (BinaryTransfer*)f->ud : NULL;
}

// ---- a response body, as it arrives ----------------------------------------

static size_t body_next(Response* r, uint8_t* buf, size_t n, PNError** err) {
  if (voxgig_is_func(r->stream)) {
    for (;;) {
      if (NULL != r->pending) {
        size_t left = voxgig_string_len(r->pending) - r->pending_at;
        if (0 < left) {
          size_t take = left < n ? left : n;
          memcpy(buf, voxgig_as_string(r->pending) + r->pending_at, take);
          r->pending_at += take;
          return take;
        }
        v_hold(&r->pending, NULL);
      }
      voxgig_value* chunk = call_vfn(r->stream, voxgig_new_undef());
      if (voxgig_is_map(chunk)) {
        const char* why = get_str(chunk, "error");
        const char* code = get_str(chunk, "code");
        *err = pn_error_new(NULL == code ? "response_body_read" : code,
          NULL == why ? "response: body could not be read" : why);
        voxgig_value* lapse = getp(chunk, "timeout");
        if (voxgig_is_map(lapse)) (*err)->timeout = v_keep(lapse);
        return 0;
      }
      if (!voxgig_is_string(chunk)) return 0;
      v_hold(&r->pending, chunk);
      r->pending_at = 0;
    }
  }
  if (!r->body_taken && voxgig_is_string(r->body)) {
    if (NULL == r->pending) {
      v_hold(&r->pending, r->body);
      r->pending_at = 0;
    }
    size_t left = voxgig_string_len(r->pending) - r->pending_at;
    size_t take = left < n ? left : n;
    memcpy(buf, voxgig_as_string(r->pending) + r->pending_at, take);
    r->pending_at += take;
    if (0 == take) r->body_taken = true;
    return take;
  }
  return 0;
}

// Each chunk goes with its read, so a file larger than memory passes through.
size_t response_body_read(Response* r, uint8_t* buf, size_t n, PNError** err) {
  PNError* failed = NULL;
  v_scope* step = scope_step();
  size_t got = body_next(r, buf, n, &failed);
  scope_out(step, NULL, &failed);
  *err = pn_error_own(failed);
  return got;
}

void response_body_cancel(Response* r) {
  if (voxgig_is_func(r->stream)) call_vfn(r->stream, v_str("cancel"));
  r->stream = voxgig_new_undef();
  r->body_taken = true;
}

void answer_body_cancel(voxgig_value* answer) {
  voxgig_value* stream = getp(answer, "stream");
  if (voxgig_is_func(stream)) call_vfn(stream, v_str("cancel"));
}

// ---- the body plan ---------------------------------------------------------

static void body_plan_free(void* ptr) {
  BodyPlan* plan = (BodyPlan*)ptr;
  body_plan_release(plan);
  for (size_t i = 0; i < plan->n; i++) free((void*)plan->parts[i].data);
  free(plan->parts);
  free(plan->type);
  pn_error_free(plan->failure);
  free(plan);
}

BodyPlan* body_plan_new(const char* type) {
  BodyPlan* plan = (BodyPlan*)v_defer(calloc(1, sizeof(BodyPlan)), body_plan_free);
  plan->type = NULL == type ? NULL : strdup(type);
  return plan;
}

static BodyPlanPart* plan_part(BodyPlan* plan) {
  plan->parts = (BodyPlanPart*)realloc(plan->parts, (plan->n + 1) * sizeof(BodyPlanPart));
  BodyPlanPart* part = &plan->parts[plan->n++];
  memset(part, 0, sizeof(*part));
  return part;
}

void body_plan_add_bytes(BodyPlan* plan, const void* data, size_t len) {
  if (0 == len) return;
  BodyPlanPart* part = plan_part(plan);
  uint8_t* copy = (uint8_t*)malloc(len);
  memcpy(copy, data, len);
  part->data = copy;
  part->len = len;
}

void body_plan_add_source(BodyPlan* plan, BinarySource source) {
  if (NULL == source.reader) {
    body_plan_add_bytes(plan, source.data, source.len);
    return;
  }
  plan_part(plan)->source = source;
}

int64_t body_plan_size(const BodyPlan* plan) {
  int64_t size = 0;
  for (size_t i = 0; i < plan->n; i++) {
    BinaryReader* r = plan->parts[i].source.reader;
    int64_t one = NULL == r ? (int64_t)plan->parts[i].len : r->size;
    if (one < 0) return -1;
    size += one;
  }
  return size;
}

bool body_plan_replayable(const BodyPlan* plan) {
  for (size_t i = 0; i < plan->n; i++) {
    BinaryReader* r = plan->parts[i].source.reader;
    if (NULL != r && !r->replayable) return false;
  }
  return true;
}

bool body_plan_spent(const BodyPlan* plan) {
  for (size_t i = 0; i < plan->n; i++) {
    BinaryReader* r = plan->parts[i].source.reader;
    if (NULL != r && r->spent) return true;
  }
  return false;
}

static void plan_close_part(BodyPlan* plan) {
  if (plan->opened && plan->at < plan->n) {
    BinaryReader* r = plan->parts[plan->at].source.reader;
    if (NULL != r) r->close(r);
  }
  plan->opened = false;
}

void body_plan_release(BodyPlan* plan) {
  plan_close_part(plan);
}

// A step of the call reads the plan, and the call reads why one failed.
static void plan_failure(BodyPlan* plan, PNError* failure) {
  pn_error_own(plan->failure);
  plan->failure = pn_error_keep(failure);
}

PNError* body_plan_open(BodyPlan* plan, Context* ctx) {
  plan_close_part(plan);
  plan->ctx = ctx;
  plan->at = 0;
  plan->off = 0;
  plan_failure(plan, NULL);
  BinaryTransfer* t = NULL == ctx ? NULL : ctx->transfer;
  if (NULL != t) {
    t->attempt += 1;
    t->count = 0;
  }
  return NULL;
}

size_t body_plan_read(BodyPlan* plan, uint8_t* buf, size_t n, PNError** err) {
  *err = NULL;
  BinaryTransfer* t = NULL == plan->ctx ? NULL : plan->ctx->transfer;
  while (plan->at < plan->n) {
    BodyPlanPart* part = &plan->parts[plan->at];
    BinaryReader* r = part->source.reader;
    size_t got = 0;
    if (NULL == r) {
      size_t left = part->len - plan->off;
      got = left < n ? left : n;
      memcpy(buf, part->data + plan->off, got);
      plan->off += got;
    } else {
      if (!plan->opened) {
        PNError* refused = r->start(r, plan->ctx);
        if (NULL != refused) {
          plan_failure(plan, *err = refused);
          return 0;
        }
        plan->opened = true;
      }
      got = r->read(r, plan->ctx, buf, n, err);
      if (NULL != *err) {
        plan_failure(plan, *err);
        r->close(r);
        plan->opened = false;
        return 0;
      }
    }
    if (0 < got) {
      if (NULL != t) {
        t->count += (int64_t)got;
        if (NULL != t->tick) t->tick(t, false);
      }
      return got;
    }
    if (NULL != r) {
      r->close(r);
      plan->opened = false;
    }
    plan->at += 1;
    plan->off = 0;
  }
  return 0;
}

// A request that declares no bytes is whole with its headers, so what its
// sources give is seen before they go.
PNError* body_plan_check_empty(BodyPlan* plan) {
  PNError* err = NULL;
  uint8_t one;
  if (0 == body_plan_size(plan)) body_plan_read(plan, &one, 1, &err);
  return err;
}

voxgig_value* body_plan_describe(const BodyPlan* plan) {
  voxgig_value* desc = cmap(1, "binary$", v_str("stream"));
  int64_t size = body_plan_size(plan);
  if (0 <= size) setp(desc, "size", v_int(size));
  if (NULL != plan->type) setp(desc, "type", v_str(plan->type));
  return desc;
}

Entity* entity_create_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                           voxgig_value* ctrl, PNError** err) {
  if (NULL == e->vt->create_with) return e->vt->create(e, data, ctrl, err);
  return e->vt->create_with(e, data, sources, n, ctrl, err);
}

Entity* entity_update_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                           voxgig_value* ctrl, PNError** err) {
  if (NULL == e->vt->update_with) return e->vt->update(e, data, ctrl, err);
  return e->vt->update_with(e, data, sources, n, ctrl, err);
}

Entity* entity_patch_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                          voxgig_value* ctrl, PNError** err) {
  if (NULL == e->vt->patch_with) return e->vt->patch(e, data, ctrl, err);
  return e->vt->patch_with(e, data, sources, n, ctrl, err);
}

static bool names_have(voxgig_value* names, const char* name) {
  voxgig_list* nl = voxgig_as_list(names);
  for (size_t i = 0; i < nl->len; i++) {
    if (0 == strcmp(voxgig_as_string(nl->items[i]), name)) return true;
  }
  return false;
}

voxgig_value* binary_names(voxgig_value* point) {
  voxgig_value* names = voxgig_new_list();
  voxgig_value* body = getp(point, "body");
  const char* kind = get_str(body, "kind");
  if (NULL == kind) return names;
  if (0 == strcmp(kind, "raw")) {
    voxgig_list_push(voxgig_as_list(names), v_str(RAW_BODY));
  } else if (0 == strcmp(kind, "multipart") || 0 == strcmp(kind, "form")) {
    voxgig_value* fields = getp(body, "fields");
    voxgig_list* fl = voxgig_is_list(fields) ? voxgig_as_list(fields) : NULL;
    for (size_t i = 0; NULL != fl && i < fl->len; i++) {
      bool binary = false;
      const char* name = get_str(fl->items[i], "name");
      if (NULL != name && get_bool(fl->items[i], "binary", &binary) && binary) {
        voxgig_list_push(voxgig_as_list(names), v_str(name));
      }
    }
  }
  return names;
}

static PNError* refused_at(Context* ctx, const char* where) {
  size_t n = strlen(where) + 128;
  char* msg = (char*)malloc(n);
  snprintf(msg, n, "A binary source was passed in \"%s\", which is not a field the "
    "operation declares binary.", where);
  PNError* err = context_make_error(ctx, "binary_source_refused", msg);
  free(msg);
  return err;
}

// Closed union: a source cannot hide inside the data, so instead of walking
// it for strays the lift refuses a given source under a name the point does
// not declare binary. A data value under a binary name is content.
PNError* binary_lift_sources(Context* ctx) {
  if (ctx->sources_lifted) return NULL;

  voxgig_value* names = binary_names(ctx->point);
  for (size_t i = 0; i < ctx->ngiven; i++) {
    const char* name = NULL == ctx->given[i].name ? "" : ctx->given[i].name;
    if (!names_have(names, name)) {
      return refused_at(ctx, name);
    }
  }

  voxgig_value* reqdata = ctx->reqdata;
  if (voxgig_is_map(reqdata)) {
    voxgig_map* rm = voxgig_as_map(reqdata);
    bool any = false;
    for (size_t i = 0; i < rm->len && !any; i++) any = names_have(names, rm->entries[i].key);
    if (any) {
      voxgig_value* copy = voxgig_new_map();
      for (size_t i = 0; i < rm->len; i++) {
        voxgig_value* target = names_have(names, rm->entries[i].key) ? ctx->lifted : copy;
        setp(target, rm->entries[i].key, rm->entries[i].value);
      }
      ctx->reqdata = copy;
    }
  }

  ctx->sources_lifted = true;
  return NULL;
}

bool binary_raw_response(voxgig_value* point) {
  return v_str_eq(getp(getp(point, "response"), "kind"), "raw");
}

PNError* binary_bytes_refused(Context* ctx) {
  voxgig_value* response = getp(ctx->point, "response");
  bool binary = false;
  if (!binary_raw_response(ctx->point) || !get_bool(response, "binary", &binary) || !binary ||
      through_handle(ctx)) {
    return NULL;
  }
  const char* action = get_str(getp(ctx->point, "select"), "$action");
  const char* opname = ctx->op ? ctx->op->name : "";
  const char* entity = ctx->op ? ctx->op->entity : "";
  size_t n = strlen(opname) + strlen(entity) + (action ? strlen(action) : 0) + 256;
  char* msg = (char*)malloc(n);
  snprintf(msg, n, "Operation \"%s\" on entity \"%s\" answers bytes, which never enter the "
    "entity's data: read them with binary_handle_bytes(entity_binary(entity, %s%s%s)).",
    opname, entity, action ? "\"" : "", action ? action : "NULL", action ? "\"" : "");
  PNError* err = context_make_error(ctx, "binary_sink_required", msg);
  free(msg);
  return err;
}

const BinarySource* binary_lifted_source(Context* ctx, const char* name) {
  for (size_t i = 0; i < ctx->ngiven; i++) {
    if (NULL != ctx->given[i].name && 0 == strcmp(ctx->given[i].name, name)) {
      return &ctx->given[i].source;
    }
  }
  return NULL;
}

size_t binary_max_buffer(Context* ctx) {
  voxgig_value* spec = option_walk(shared_optspec(), option_path("limit.buffer"));
  voxgig_value* given = option_value(ctx, option_entry("limit.buffer"));
  int64_t fallback = transfer_numeric_option(spec, MAX_BUFFER_DEFAULT, 0);
  size_t max = (size_t)transfer_numeric_option(given, fallback, 0);
  return max;
}

char* binary_item_text(voxgig_value* val, size_t* len) {
  char* out;
  if (voxgig_is_string(val)) {
    *len = voxgig_string_len(val);
    out = (char*)malloc(*len + 1);
    memcpy(out, voxgig_as_string(val), *len);
    out[*len] = '\0';
    return out;
  }
  if (voxgig_is_bool(val)) {
    out = strdup(voxgig_as_bool(val) ? "true" : "false");
  } else if (voxgig_is_int(val)) {
    char buf[32];
    snprintf(buf, sizeof(buf), "%lld", (long long)voxgig_as_int(val));
    out = strdup(buf);
  } else if (voxgig_is_double(val)) {
    out = voxgig_stringify(val, -1);
  } else {
    voxgig_value* flags = cmap(1, "indent", v_int(0));
    out = voxgig_jsonify(val, flags);
  }
  *len = strlen(out);
  return out;
}

typedef struct {
  BodyItem* items;
  size_t n;
  size_t cap;
} Items;

static BodyItem* item_add(Items* it, const char* name, bool binary, const char* media) {
  if (it->n == it->cap) {
    it->cap = 0 == it->cap ? 8 : it->cap * 2;
    it->items = (BodyItem*)realloc(it->items, it->cap * sizeof(BodyItem));
  }
  BodyItem* item = &it->items[it->n++];
  memset(item, 0, sizeof(*item));
  item->name = name;
  item->binary = binary;
  item->media = media;
  return item;
}

static void item_value(BodyItem* item, voxgig_value* val) {
  if (voxgig_is_string(val)) {
    item->bytes = voxgig_as_string(val);
    item->len = voxgig_string_len(val);
  } else {
    item->own = binary_item_text(val, &item->len);
    item->bytes = item->own;
  }
}

bool is_flat(voxgig_value* val) {
  bool flat = voxgig_is_list(val);
  for (size_t i = 0; flat && i < voxgig_as_list(val)->len; i++) {
    flat = !voxgig_isnode(voxgig_as_list(val)->items[i]);
  }
  return flat;
}

static char* bracketed(const char* name, const char* at) {
  size_t size = strlen(name) + strlen(at) + 3;
  char* out = (char*)malloc(size);
  snprintf(out, size, "%s[%s]", name, at);
  return out;
}

static void deep_push(voxgig_value* out, const char* name, voxgig_value* val) {
  if (NULL == val || v_is_noval(val) || v_is_null(val) || voxgig_is_func(val)) return;
  if (!voxgig_isnode(val)) {
    voxgig_list_push(voxgig_as_list(out), clist(2, v_str(name), val));
    return;
  }
  voxgig_list* list = voxgig_is_list(val) ? voxgig_as_list(val) : NULL;
  voxgig_map* map = NULL == list ? voxgig_as_map(val) : NULL;
  bool flat = is_flat(val);
  size_t n = NULL == list ? map->len : list->len;
  for (size_t i = 0; i < n; i++) {
    char at[24] = "";
    if (!flat) snprintf(at, sizeof(at), "%zu", i);
    char* inner = bracketed(name, NULL == list ? map->entries[i].key : at);
    deep_push(out, inner, NULL == list ? map->entries[i].value : list->items[i]);
    free(inner);
  }
}

// A value as the pairs that brackets send: a map's under each name, a list's
// under [] where every item is plain, else under its position. A null sends
// nothing, nor does a function.
voxgig_value* deep_pairs(const char* name, voxgig_value* val) {
  voxgig_value* out = voxgig_new_list();
  deep_push(out, name, val);
  return out;
}

static int name_cmp(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

static voxgig_value* field_of(voxgig_value* fields, const char* name) {
  voxgig_list* fl = voxgig_as_list(fields);
  for (size_t i = 0; i < fl->len; i++) {
    if (v_str_eq(getp(fl->items[i], "name"), name)) return fl->items[i];
  }
  return NULL;
}

static bool has_key(voxgig_value* map, const char* key) {
  return voxgig_is_map(map) && NULL != voxgig_map_get(voxgig_as_map(map), key);
}

static void items_of(Context* ctx, Items* it, const char* name, voxgig_value* field,
                     voxgig_value* data) {
  bool binary = false;
  if (NULL != field) get_bool(field, "binary", &binary);
  const char* media = NULL == field ? NULL : get_str(field, "media");
  const char* join = NULL == field ? NULL : get_str(field, "join");
  bool deep = NULL != field && v_str_eq(getp(field, "style"), "deepObject");

  bool many = false;
  if (deep) get_bool(field, "list", &many);
  size_t files = 0;
  for (size_t i = 0; i < ctx->ngiven; i++) {
    if (NULL != ctx->given[i].name && 0 == strcmp(ctx->given[i].name, name)) files++;
  }
  const char* at = deep && 0 < files && (many || 1 < files) ? v_text(bracketed(name, "")) : name;

  for (size_t i = 0; i < ctx->ngiven; i++) {
    if (NULL == ctx->given[i].name || 0 != strcmp(ctx->given[i].name, name)) continue;
    BodyItem* item = item_add(it, at, binary, media);
    item->source = &ctx->given[i].source;
    item->bytes = (const char*)ctx->given[i].source.data;
    item->len = ctx->given[i].source.len;
  }
  if (0 < files) return;

  voxgig_value* val = has_key(ctx->lifted, name) ? voxgig_map_get(voxgig_as_map(ctx->lifted), name)
                                                : voxgig_map_get(voxgig_as_map(data), name);
  if (NULL == val || voxgig_is_undef(val) || voxgig_is_null(val)) return;

  if (deep) {
    voxgig_list* pairs = voxgig_as_list(deep_pairs(name, val));
    for (size_t i = 0; i < pairs->len; i++) {
      voxgig_list* pair = voxgig_as_list(pairs->items[i]);
      item_value(item_add(it, voxgig_as_string(pair->items[0]), binary, media), pair->items[1]);
    }
    return;
  }

  if (!voxgig_is_list(val)) {
    item_value(item_add(it, name, binary, media), val);
    return;
  }

  voxgig_list* vl = voxgig_as_list(val);
  if (!binary && NULL != join) {
    size_t jlen = strlen(join);
    size_t len = 0;
    char* text = (char*)calloc(1, 1);
    bool first = true;
    for (size_t i = 0; i < vl->len; i++) {
      if (voxgig_is_undef(vl->items[i]) || voxgig_is_null(vl->items[i])) continue;
      size_t tlen = 0;
      char* part = binary_item_text(vl->items[i], &tlen);
      text = (char*)realloc(text, len + (first ? 0 : jlen) + tlen + 1);
      if (!first) {
        memcpy(text + len, join, jlen);
        len += jlen;
      }
      memcpy(text + len, part, tlen);
      len += tlen;
      text[len] = '\0';
      free(part);
      first = false;
    }
    BodyItem* item = item_add(it, name, binary, media);
    item->own = text;
    item->bytes = text;
    item->len = len;
    return;
  }

  for (size_t i = 0; i < vl->len; i++) {
    if (voxgig_is_undef(vl->items[i]) || voxgig_is_null(vl->items[i])) continue;
    item_value(item_add(it, name, binary, media), vl->items[i]);
  }
}

// Wire order: the fields the model declares, in its order, then every other
// key of the data in code point order.
BodyItem* binary_body_items(Context* ctx, voxgig_value* data, size_t* n) {
  Items it = { NULL, 0, 0 };
  voxgig_value* fields = getp(getp(ctx->point, "body"), "fields");
  if (!voxgig_is_list(fields)) fields = voxgig_new_list();
  voxgig_value* plain = voxgig_is_map(data) ? data : voxgig_new_map();

  voxgig_list* fl = voxgig_as_list(fields);
  for (size_t i = 0; i < fl->len; i++) {
    const char* name = get_str(fl->items[i], "name");
    if (NULL == name) continue;
    if (has_key(plain, name) || has_key(ctx->lifted, name) ||
        NULL != binary_lifted_source(ctx, name)) {
      items_of(ctx, &it, name, fl->items[i], plain);
    }
  }

  voxgig_map* pm = voxgig_as_map(plain);
  const char** rest = (const char**)malloc((pm->len + 1) * sizeof(char*));
  size_t nrest = 0;
  for (size_t i = 0; i < pm->len; i++) {
    if (NULL == field_of(fields, pm->entries[i].key)) rest[nrest++] = pm->entries[i].key;
  }
  qsort(rest, nrest, sizeof(char*), name_cmp);
  for (size_t i = 0; i < nrest; i++) items_of(ctx, &it, rest[i], NULL, plain);
  free(rest);

  *n = it.n;
  return it.items;
}

void binary_body_items_free(BodyItem* items, size_t n) {
  for (size_t i = 0; i < n; i++) free(items[i].own);
  free(items);
}
