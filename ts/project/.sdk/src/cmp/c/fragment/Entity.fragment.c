// EntityName entity client (generated — mirrors the rust Entity fragment).

#include "entity_base.h"

#include <stdlib.h>
#include <string.h>

// What the entities share, by the names an operation of this one calls it.
typedef EntityBase entyvar_entity;
#define entyvar_ent_ctx(self) ((self)->entctx)
#define entyvar_run_op entity_run_op

static Entity* entyvar_make(Entity* e) {
  return entyvar_entity_new(entity_client(e), entity_clone_opts(e));
}

// Ops resolve to the ENTITY (`list` to a NULL-terminated array of them).

// #LoadOp

// #ListOp

// #CreateOp

// #UpdateOp

// #PatchOp

// #RemoveOp

// #BinarySlot

// #SessionDriver

static const EntityVT entyvar_VT = {
  entity_get_name,
  entyvar_make,
  entity_data,
  entity_matchv,
  entity_mark_deleted,
  entity_deleted,
  entyvar_load,
  entyvar_list,
  entyvar_create,
  entyvar_update,
  entyvar_patch,
  entyvar_remove,
  entyvar_create_with,
  entyvar_update_with,
  entyvar_patch_with,
  entyvar_binary_slots,
  entity_client,
  SESSION_DEF_REF,
  entity_session_state,
};

Entity* entyvar_entity_new(ProjectNameSDK* client, voxgig_value* entarg) {
  return entity_new(&entyvar_VT, "entityname", client, entarg);
}

voxgig_value* entyvar_stream(Entity* e, const char* action, voxgig_value* args,
                             voxgig_value* callopts, PNError** err) {
  return entity_stream(e, action, args, callopts, err);
}
