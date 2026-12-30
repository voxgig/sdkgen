// EJECT-START

fn remove(self: &Rc<Self>, reqmatch: Value, ctrl: Value) -> Result<Rc<Self>, ProjectNameError> {
    let ctx = self.utility.make_context(
        CtxSpec {
            opname: Some("remove".to_string()),
            ctrl: Some(ctrl),
            mtch: Some(self.mtch.borrow().clone()),
            data: Some(self.data.borrow().clone()),
            reqmatch: Some(reqmatch),
            ..Default::default()
        },
        Some(&self.ent_ctx()),
    );

    self.run_op(&ctx, &|ctx| {
        self.store_match(ctx);
        self.store_data(ctx);
    })?;

    self.mark_deleted();

    Ok(self.clone())
}

// EJECT-END
