// An entity's named bytes (mirrors utility/codec/HandleCodec.ts). Each call
// is one run of the entity's own operation on the slot's point.

#include "scope.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

BinaryHandle entity_binary(Entity* e, const char* slot) {
  BinaryHandle h;
  h.entity = e;
  h.slot = NULL == slot ? "" : slot;
  h.def = NULL;
  size_t n = 0;
  const BinarySlotDef* slots = NULL != e->vt->binary_slots ? e->vt->binary_slots(e, &n) : NULL;
  for (size_t i = 0; NULL != slots && i < n; i++) {
    if (0 == strcmp(slots[i].name, h.slot)) h.def = &slots[i];
  }
  return h;
}

static PNError* handle_error(const char* code, const char* fmt, const char* slot,
                             const char* entity, const char* what) {
  size_t n = strlen(fmt) + strlen(slot) + strlen(entity) + strlen(what) + 8;
  char* msg = (char*)malloc(n);
  snprintf(msg, n, fmt, slot, entity, what);
  PNError* err = pn_error_new(code, msg);
  free(msg);
  return err;
}

static PNError* inactive(BinaryHandle* h, const char* what) {
  return handle_error("binary_feature_inactive", "The binary slot \"%s\" of entity \"%s\" cannot "
    "%s without the binary feature; in core it answers bytes() and put().", h->slot,
    h->entity->vt->get_name(h->entity), what);
}

static PNError* direction(BinaryHandle* h, bool read) {
  const char* entity = h->entity->vt->get_name(h->entity);
  if (NULL == h->def) {
    return handle_error("binary_slot_unknown", "Entity \"%s\" has no binary slot \"%s\".%s",
      entity, h->slot, "");
  }
  if (NULL == (read ? h->def->read : h->def->write)) {
    return handle_error("binary_slot_direction", "The binary slot \"%s\" of entity \"%s\" cannot "
      "be %s.", h->slot, entity, read ? "read" : "written");
  }
  return NULL;
}

// A copy of the caller's ctrl with the transfer: the caller's map gains no key.
static voxgig_value* transfer_ctrl(voxgig_value* ctrl, voxgig_value* transfer) {
  voxgig_value* out = voxgig_new_map();
  if (voxgig_is_map(ctrl)) {
    voxgig_map* m = voxgig_as_map(ctrl);
    for (size_t i = 0; i < m->len; i++) {
      setp(out, m->entries[i].key, m->entries[i].value);
    }
  }
  setp(out, "transfer", transfer);
  return out;
}

static voxgig_value* select_of(BinaryHandle* h) {
  return '\0' == h->def->action[0] ? voxgig_new_map()
    : cmap(1, "$action", v_str(h->def->action));
}

// The client's active binary feature, else NULL: Phase 1 behaviour.
static BinaryApi* feature_of(BinaryHandle* h) {
  Entity* e = h->entity;
  ProjectNameSDK* client = NULL == e->vt->client ? NULL : e->vt->client(e);
  return NULL == client ? NULL : client->binary;
}

static BinaryCall call_of(BinaryHandle* h, bool read) {
  BinaryCall call;
  call.entity = h->entity;
  call.slot = h->slot;
  call.op = read ? h->def->read : h->def->write;
  call.select = select_of(h);
  call.direction = read ? "read" : "write";
  return call;
}

static uint8_t* handle_bytes(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                             size_t* len, PNError** err) {
  *len = 0;
  if (NULL != (*err = direction(h, true))) return NULL;
  BinaryApi* api = feature_of(h);
  if (NULL != api) {
    BinaryCall call = call_of(h, true);
    return api->bytes(api->feature, &call, opts, ctrl, len, err);
  }
  voxgig_value* range = getp(opts, "range");
  if (!v_is_noval(range) && !v_is_null(range)) {
    *err = inactive(h, "read a range");
    return NULL;
  }

  voxgig_value* transfer = cmap(2, "slot", v_str(h->slot), "direction", v_str("read"));
  voxgig_value* run = transfer_ctrl(ctrl, transfer);
  Entity* e = h->entity;
  if (0 == strcmp(h->def->read, "load")) e->vt->load(e, select_of(h), run, err);
  if (NULL != pn_error_own(*err)) return NULL;

  voxgig_value* bytes = getp(transfer, "bytes");
  size_t n = voxgig_is_string(bytes) ? voxgig_string_len(bytes) : 0;
  uint8_t* out = (uint8_t*)malloc(0 == n ? 1 : n);
  if (0 < n) memcpy(out, voxgig_as_string(bytes), n);
  *len = n;
  return out;
}

static Entity* handle_put(BinaryHandle* h, BinarySource source, voxgig_value* opts,
                          voxgig_value* ctrl, PNError** err) {
  if (NULL != (*err = direction(h, false))) return NULL;
  BinaryApi* api = feature_of(h);
  if (NULL != api) {
    BinaryCall call = call_of(h, false);
    return api->put(api->feature, &call, source, opts, ctrl, err);
  }

  voxgig_value* transfer = cmap(2, "slot", v_str(h->slot), "direction", v_str("write"));
  voxgig_value* run = transfer_ctrl(ctrl, transfer);
  BinaryField body = { "$body", source };
  Entity* e = h->entity;
  const char* write = h->def->write;
  if (0 == strcmp(write, "update")) entity_update_with(e, select_of(h), &body, 1, run, err);
  else if (0 == strcmp(write, "patch")) entity_patch_with(e, select_of(h), &body, 1, run, err);
  else entity_create_with(e, select_of(h), &body, 1, run, err);
  return NULL == pn_error_own(*err) ? e : NULL;
}

// The feature a read needs, else NULL with the refusal.
static BinaryApi* reader_of(BinaryHandle* h, const char* what, PNError** err) {
  *err = direction(h, true);
  BinaryApi* api = NULL == *err ? feature_of(h) : NULL;
  if (NULL == *err && NULL == api) *err = inactive(h, what);
  return api;
}

static BinaryReadStream* handle_stream(BinaryHandle* h, const char* what, voxgig_value* opts,
                                       voxgig_value* ctrl, PNError** err) {
  BinaryApi* api = reader_of(h, what, err);
  if (NULL == api) return NULL;
  BinaryCall call = call_of(h, true);
  return api->stream(api->feature, &call, opts, ctrl, err);
}

static Entity* handle_pipe(BinaryHandle* h, BinarySinkFn sink, void* user, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err) {
  BinaryApi* api = reader_of(h, "pipe", err);
  if (NULL == api) return NULL;
  BinaryCall call = call_of(h, true);
  return api->pipe(api->feature, &call, sink, user, opts, ctrl, err);
}

static Entity* handle_save(BinaryHandle* h, const char* path, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err) {
  BinaryApi* api = reader_of(h, "save", err);
  if (NULL == api) return NULL;
  BinaryCall call = call_of(h, true);
  return api->save(api->feature, &call, path, opts, ctrl, err);
}

static Entity* handle_save_into(BinaryHandle* h, const char* dir, voxgig_value* opts,
                                voxgig_value* ctrl, PNError** err) {
  BinaryApi* api = reader_of(h, "saveInto", err);
  if (NULL == api) return NULL;
  BinaryCall call = call_of(h, true);
  return api->save_into(api->feature, &call, dir, opts, ctrl, err);
}

static Entity* handle_save_resume(BinaryHandle* h, const char* path,
                                  const BinaryResumeToken* token, voxgig_value* opts,
                                  voxgig_value* ctrl, PNError** err) {
  BinaryApi* api = reader_of(h, "save", err);
  if (NULL == api) return NULL;
  BinaryCall call = call_of(h, true);
  return api->save_resume(api->feature, &call, path, token, opts, ctrl, err);
}

// The feature that tells of a slot, else NULL: with an error where the entity
// has no such slot.
static BinaryApi* teller_of(BinaryHandle* h, PNError** err) {
  if (NULL != h->def) return feature_of(h);
  *err = handle_error("binary_slot_unknown", "Entity \"%s\" has no binary slot \"%s\".%s",
    h->entity->vt->get_name(h->entity), h->slot, "");
  return NULL;
}

static bool handle_info(BinaryHandle* h, BinaryInfo* out, PNError** err) {
  BinaryApi* api = teller_of(h, err);
  return NULL != api && api->info(api->feature, h->entity, h->slot, out);
}

static BinaryResumeToken* handle_token(BinaryHandle* h, PNError** err) {
  BinaryApi* api = teller_of(h, err);
  return NULL == api ? NULL : api->token(api->feature, h->entity, h->slot);
}

uint8_t* binary_handle_bytes(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                             size_t* len, PNError** err) {
  V_CALL(uint8_t*, handle_bytes(h, opts, ctrl, len, &failed))
}

Entity* binary_handle_put(BinaryHandle* h, BinarySource source, voxgig_value* opts,
                          voxgig_value* ctrl, PNError** err) {
  V_CALL(Entity*, handle_put(h, source, opts, ctrl, &failed))
}

BinaryReadStream* binary_handle_stream(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                                       PNError** err) {
  V_CALL(BinaryReadStream*, handle_stream(h, "stream", opts, ctrl, &failed))
}

BinaryReadStream* binary_handle_open(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                                     PNError** err) {
  V_CALL(BinaryReadStream*, handle_stream(h, "open", opts, ctrl, &failed))
}

Entity* binary_handle_pipe(BinaryHandle* h, BinarySinkFn sink, void* user, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err) {
  V_CALL(Entity*, handle_pipe(h, sink, user, opts, ctrl, &failed))
}

Entity* binary_handle_save(BinaryHandle* h, const char* path, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err) {
  V_CALL(Entity*, handle_save(h, path, opts, ctrl, &failed))
}

Entity* binary_handle_save_into(BinaryHandle* h, const char* dir, voxgig_value* opts,
                                voxgig_value* ctrl, PNError** err) {
  V_CALL(Entity*, handle_save_into(h, dir, opts, ctrl, &failed))
}

bool binary_handle_info(BinaryHandle* h, BinaryInfo* out, PNError** err) {
  V_CALL(bool, handle_info(h, out, &failed))
}

Entity* binary_handle_save_resume(BinaryHandle* h, const char* path,
                                  const BinaryResumeToken* token, voxgig_value* opts,
                                  voxgig_value* ctrl, PNError** err) {
  V_CALL(Entity*, handle_save_resume(h, path, token, opts, ctrl, &failed))
}

BinaryResumeToken* binary_handle_token(BinaryHandle* h, PNError** err) {
  V_CALL(BinaryResumeToken*, handle_token(h, &failed))
}
