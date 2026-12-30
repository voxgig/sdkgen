// EJECT-START

fn update_with(self: &Rc<Self>, reqdata: Value, ctrl: Value, opwith: OpWith) -> Result<Rc<Self>, ProjectNameError> {
    let ctx = self.utility.make_context(
        CtxSpec {
            opname: Some("update".to_string()),
            ctrl: Some(ctrl),
            mtch: Some(self.mtch.borrow().clone()),
            data: Some(self.data.borrow().clone()),
            reqdata: Some(reqdata),
            sources: Some(opwith.sources),
            transfer: opwith.transfer,
            ..Default::default()
        },
        Some(&self.ent_ctx()),
    );

    self.run_op(&ctx, &|ctx| {
        self.store_match(ctx);
        self.store_data(ctx);
    })?;

    // The operation resolves to THIS entity: `run_op` has just absorbed the
    // result into it, and the caller reaches the record through `.data(None)`.

    Ok(self.clone())
}

// EJECT-END
