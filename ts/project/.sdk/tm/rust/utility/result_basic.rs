use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::getp;
use crate::core::result::SdkResult;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub fn result_basic_util(ctx: &Rc<Context>) -> Option<Rc<RefCell<SdkResult>>> {
    let response = ctx.response.borrow().clone();
    let result = ctx.result.borrow().clone();

    if let (Some(result), Some(response)) = (&result, &response) {
        let (status, status_text, resp_err) = {
            let r = response.borrow();
            (r.status, r.status_text.clone(), r.err.clone())
        };

        let mut res = result.borrow_mut();
        res.status = status;
        res.status_text = status_text.clone();

        if res.status >= 400 {
            let msg = format!("request: {}: {}{}", res.status, res.status_text,
                credential_hint(ctx, res.status));
            if let Some(prev) = &res.err {
                let prevmsg = prev.msg.clone();
                res.err = Some(ctx.make_error("request_status", &format!("{}: {}", prevmsg, msg)));
            } else {
                res.err = Some(ctx.make_error("request_status", &msg));
            }
        } else if let Some(rerr) = resp_err {
            res.err = Some(rerr);
        }
    }

    result
}

// A 401 or 403 to a request the auth step marked as sent without a
// credential names the options the scheme takes that the client has not set,
// or says auth is switched off. No mark, no hint.
fn credential_hint(ctx: &Rc<Context>, status: i64) -> String {
    let mark = ctx.out_val("credential");
    let names = |key: &str| -> Vec<String> {
        match getp(&mark, key) {
            Value::List(items) => items.borrow().iter().map(|v| vs::stringify(v, None, false)).collect(),
            _ => Vec::new(),
        }
    };
    let needs = names("needs");
    let unset = names("unset");
    if (401 != status && 403 != status) || Value::Bool(false) != getp(&mark, "sent") || needs.is_empty() {
        return String::new();
    }
    if Value::Bool(true) == getp(&mark, "off") {
        return ": auth is switched off for this client".to_string();
    }
    match unset.len() {
        0 => String::new(),
        1 => format!(": the {} option is not set", unset[0]),
        _ => format!(": the {} options are not set", unset.join(" and ")),
    }
}
