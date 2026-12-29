// EJECT-START

static Entity* entyvar_update_with(Entity* e, voxgig_value* reqdata, const BinaryField* sources,
                                 size_t nsources, voxgig_value* ctrl, PNError** err) {
  entyvar_entity* self = (entyvar_entity*)e;
  v_scope scope;
  scope_open(&scope);
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "update";
  cs.ctrl = ctrl;
  cs.mtch = self->mtch;
  cs.data = self->data;
  cs.reqdata = reqdata;
  cs.sources = sources;
  cs.nsources = nsources;
  Context* ctx = make_context_util(cs, entyvar_ent_ctx(self));
  PNError* failed = NULL;
  entity_run_op(self, ctx, entity_store_result, &failed);
  scope_out(&scope, NULL, &failed);
  *err = failed;
  if (failed) return NULL;

  // The operation resolves to THIS entity: run_op has just absorbed the
  // result into it, and the caller reaches the record through vt->data.

  return e;
}

static Entity* entyvar_update(Entity* e, voxgig_value* reqdata, voxgig_value* ctrl, PNError** err) {
  return entyvar_update_with(e, reqdata, NULL, 0, ctrl, err);
}

// EJECT-END
