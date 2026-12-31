// What the entities share: their state, the operation runner and the stream.
// Only the SDK's own sources include it, so the Makefile leaves its names out of
// core/prefix_api.h.

#ifndef PROJECTNAME_ENTITY_BASE_H
#define PROJECTNAME_ENTITY_BASE_H

#include "scope.h"
#include "api.h"

typedef struct EntityBase {
  Entity base;            // vtable pointer (first member)
  char* name;
  ProjectNameSDK* client;
  Utility* utility;
  voxgig_value* entopts;
  voxgig_value* data;     // Map
  voxgig_value* mtch;     // Map
  Context* entctx;
  // Set when a remove marks this instance deleted.
  bool deleted;
  // The binary feature's record of this instance, where it is a session.
  BinarySessionState* session;
  v_scope* memory;        // What the entity made, freed with it
} EntityBase;

typedef void (*entity_postdone_fn)(EntityBase* self, Context* ctx);

// An entity holding the vtable and the name that are its own.
Entity* entity_new(const EntityVT* vt, const char* name, ProjectNameSDK* client,
                   voxgig_value* entarg);

// The vtable entries that no entity changes.
const char* entity_get_name(Entity* e);
Entity* entity_make(Entity* e);
voxgig_value* entity_data(Entity* e, voxgig_value* args);
voxgig_value* entity_held_data(Entity* e);
voxgig_value* entity_matchv(Entity* e, voxgig_value* args);
void entity_mark_deleted(Entity* e);
bool entity_deleted(Entity* e);
ProjectNameSDK* entity_client(Entity* e);
BinarySessionState** entity_session_state(Entity* e);
void entity_end(Entity* e);

// What an operation keeps of its result: the match, the record, or both. Each
// runs in the scope its operation opened.
void entity_store_match(EntityBase* self, Context* ctx);
void entity_store_data(EntityBase* self, Context* ctx);
void entity_store_result(EntityBase* self, Context* ctx);

voxgig_value* entity_run_op(EntityBase* self, Context* ctx, entity_postdone_fn post_done,
                            PNError** err);
voxgig_value* entity_stream(Entity* e, const char* action, voxgig_value* args,
                            voxgig_value* callopts, PNError** err);

#endif // PROJECTNAME_ENTITY_BASE_H
