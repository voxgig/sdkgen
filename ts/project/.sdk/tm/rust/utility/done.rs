use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, setp};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub fn done_util(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    clean_explain_util(ctx);

    let result = ctx.result.borrow().clone();
    if let Some(res) = result {
        if res.borrow().ok {
            return Ok(res.borrow().resdata.clone());
        }
    }

    crate::utility::make_error::make_error_util(ctx, None)
}

/// Clean the explain record in place. It is the caller's own map (Control
/// copies the Rc), so its entries are replaced by the cleaned copy's; with
/// clean off the cleaned record is that map, already current.
pub fn clean_explain_util(ctx: &Rc<Context>) {
    let ctrl = ctx.ctrl.borrow().clone();
    let explain = ctrl.borrow().explain.clone();
    let Value::Map(orig) = &explain else {
        return;
    };
    let cleaned = crate::utility::clean::clean_util(ctx, &explain);
    let mut off = false;
    if let Value::Map(copy) = &cleaned {
        off = Rc::ptr_eq(orig, copy);
        if !off {
            let live = getp(&explain, "fetchdef");
            let copied = getp(&cleaned, "fetchdef");
            if let (Value::Map(_), Value::Map(_)) = (&live, &copied) {
                setp(&cleaned, "fetchdef", sent_fetchdef(&copied, &live));
            }
            let entries = copy.borrow().clone();
            *orig.borrow_mut() = entries;
        }
    }
    // A to_value snapshot: with clean off its data is the entity's too.
    let record = getp(&explain, "result");
    if let Value::Map(_) = record {
        vs::del_prop(record.clone(), &Value::str("err"));
        for key in ["body", "resdata"] {
            let held = getp(&record, key);
            if off && !held.is_noval() {
                setp(&record, key, vs::clone(&held));
            }
        }
    }
}

/// The body is serialised here, where clean cannot mask a field by its name,
/// so only its size is kept; explain.spec.body holds the payload. A record
/// cleaned before has no body left, and keeps the size it was given.
fn sent_fetchdef(cleaned: &Value, live: &Value) -> Value {
    let fetchdef = Value::empty_map();
    for key in ["url", "method", "headers"] {
        let val = getp(cleaned, key);
        if !val.is_noval() {
            setp(&fetchdef, key, val);
        }
    }
    // A list is a raw or encoded body's bytes.
    let size = match getp(live, "body") {
        Value::Str(s) => Value::Num(s.len() as f64),
        Value::List(items) => Value::Num(items.borrow().len() as f64),
        _ => getp(live, "bodySize"),
    };
    if !size.is_noval() {
        setp(&fetchdef, "bodySize", size);
    }
    fetchdef
}
