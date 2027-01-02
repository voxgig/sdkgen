use crate::core::context::Context;
use crate::core::control::Filed;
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

fn op_called(ctx: &Context) -> Filed {
    Filed { op: ctx.op.borrow().name.clone(), action: op_action(ctx) }
}

// A file that a link moves is filed as its slot's own operation.
pub fn op_filed(ctx: &Context) -> Filed {
    let filed = ctx.transfer().and_then(|transfer| transfer.borrow().filed.clone());
    filed.unwrap_or_else(|| op_called(ctx))
}

// The operations that a call is held to: the one it makes, and the one it is
// filed under.
pub fn ops_held(ctx: &Context) -> [Filed; 2] {
    [op_called(ctx), op_filed(ctx)]
}

pub fn op_keys(ctx: &Context) -> Vec<String> {
    op_keys_of(ctx, &op_called(ctx))
}

// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
pub fn op_keys_of(ctx: &Context, filed: &Filed) -> Vec<String> {
    let opentity = ctx.op.borrow().entity.clone();
    let name = filed.op.clone();
    let entity = if "_" != opentity && !opentity.is_empty() {
        opentity
    } else {
        match ctx.entity().map(|e| e.get_name()) {
            Some(n) if !n.is_empty() => n,
            _ => "_".to_string(),
        }
    };
    let base = format!("{}.{}", entity, name);
    match &filed.action {
        Some(action) => vec![format!("{}:{}", base, action), base, name, "*".to_string()],
        None => vec![base, name, "*".to_string()],
    }
}

// The key a call is filed under where a consumer reads it: the first of
// `op_keys`, with the action cleaned.
pub fn op_file_key(ctx: &Context) -> String {
    let filed = op_filed(ctx);
    let mut keys = op_keys_of(ctx, &filed);
    match filed.action {
        None => keys.swap_remove(0),
        Some(action) => {
            let cleaned = clean_value(ctx, &jo(vec![("action", Value::str(action.clone()))]));
            format!("{}:{}", keys[1], get_str(&cleaned, "action").unwrap_or(action))
        }
    }
}
