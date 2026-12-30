// EJECT-START

    pub fn create(self: *EntyClass, reqdata: Value, ctrl: Value) EntResult {
        return self.create_with(reqdata, ctrl, .{});
    }

    pub fn create_with(self: *EntyClass, reqdata: Value, ctrl: Value, opwith: binmod.OpWith) EntResult {
        const ctx = self.utility.make_context(CtxSpec{
            .opname = "create",
            .ctrl = ctrl,
            .mtch = self.mtch,
            .data = self.data,
            .reqdata = reqdata,
            .sources = opwith.sources,
            .transfer = opwith.transfer,
        }, self.ent_ctx());
        return self.run_op_ent(ctx, store_data);
    }
// EJECT-END
