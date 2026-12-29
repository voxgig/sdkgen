// EJECT-START

    pub fn remove(self: *EntyClass, reqmatch: Value, ctrl: Value) EntResult {
        const ctx = self.utility.make_context(CtxSpec{
            .opname = "remove",
            .ctrl = ctrl,
            .mtch = self.mtch,
            .data = self.data,
            .reqmatch = reqmatch,
        }, self.ent_ctx());
        const res = self.run_op_ent(ctx, store_result);
        // A removed entity keeps its data but is no longer a live record.
        if (res == .ok) self.mark_deleted();
        return res;
    }
// EJECT-END
