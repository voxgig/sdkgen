// EJECT-START

static Entity* entyvar_remove(Entity* e, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err) {
  entyvar_entity* self = (entyvar_entity*)e;
  v_scope scope;
  scope_open(&scope);
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "remove";
  cs.ctrl = ctrl;
  cs.mtch = self->mtch;
  cs.data = self->data;
  cs.reqmatch = reqmatch;
  Context* ctx = make_context_util(cs, entyvar_ent_ctx(self));
  PNError* failed = NULL;
  entity_run_op(self, ctx, entity_store_result, &failed);
  scope_out(&scope, NULL, &failed);
  *err = failed;
  if (failed) return NULL;

  // The operation resolves to THIS entity: run_op has just absorbed the
  // result into it, and the caller reaches the record through vt->data.

  // A removed entity keeps its data but is no longer a live record.
  self->deleted = true;

  return e;
}

// EJECT-END
