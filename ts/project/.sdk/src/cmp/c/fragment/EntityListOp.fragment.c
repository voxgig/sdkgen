// EJECT-START

static Entity** entyvar_list(Entity* e, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err) {
  entyvar_entity* self = (entyvar_entity*)e;
  v_scope scope;
  scope_open(&scope);
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "list";
  cs.ctrl = ctrl;
  cs.mtch = self->mtch;
  cs.data = self->data;
  cs.reqmatch = reqmatch;
  Context* ctx = make_context_util(cs, entyvar_ent_ctx(self));
  PNError* failed = NULL;
  voxgig_value* out = entity_run_op(self, ctx, entity_store_match, &failed);

  // `list` resolves to one ENTITY per record. make_result cannot build them
  // here - it works in voxgig_value, which has no slot for an entity - so the
  // op does, mirroring what the dynamic targets get from make_result. The
  // array is NULL-terminated.
  size_t n = voxgig_is_list(out) ? voxgig_as_list(out)->len : 0;
  Entity** items = failed ? NULL : (Entity**)calloc(n + 1, sizeof(Entity*));
  for (size_t i = 0; items && i < n; i++) {
    items[i] = e->vt->make(e);
    v_own(items[i]->vt->data(items[i], voxgig_as_list(out)->items[i]));
  }

  scope_out(&scope, NULL, &failed);
  *err = failed;
  return items;
}

// EJECT-END
