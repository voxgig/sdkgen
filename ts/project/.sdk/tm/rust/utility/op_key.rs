use crate::core::context::Context;
use crate::core::helpers::{get_str, getp, jo};
use crate::utility::clean::clean_value;
use crate::utility::voxgigstruct::Value;

// The custom action a call names: `$action` in its own request argument.
pub fn op_action(ctx: &Context) -> Option<String> {
    let req = if "data" == ctx.op.borrow().input {
        ctx.reqdata.borrow().clone()
    } else {
        ctx.reqmatch.borrow().clone()
    };
    match getp(&req, "$action") {
        Value::Str(s) if !s.is_empty() => Some(s),
        _ => None,
    }
}

// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
pub fn op_keys(ctx: &Context) -> Vec<String> {
    let (opentity, name) = {
        let op = ctx.op.borrow();
        (op.entity.clone(), op.name.clone())
    };
    let entity = if "_" != opentity && !opentity.is_empty() {
        opentity
    } else {
        match ctx.entity.borrow().as_ref().map(|e| e.get_name()) {
            Some(n) if !n.is_empty() => n,
            _ => "_".to_string(),
        }
    };
    let base = format!("{}.{}", entity, name);
    match op_action(ctx) {
        Some(action) => vec![format!("{}:{}", base, action), base, name, "*".to_string()],
        None => vec![base, name, "*".to_string()],
    }
}

// The key a call is filed under where a consumer reads it: the first of
// `op_keys`, with the action cleaned.
pub fn op_file_key(ctx: &Context) -> String {
    let mut keys = op_keys(ctx);
    match op_action(ctx) {
        None => keys.swap_remove(0),
        Some(action) => {
            let cleaned = clean_value(ctx, &jo(vec![("action", Value::str(action.clone()))]));
            format!("{}:{}", keys[1], get_str(&cleaned, "action").unwrap_or(action))
        }
    }
}
