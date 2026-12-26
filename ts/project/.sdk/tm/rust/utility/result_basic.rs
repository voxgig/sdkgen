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
// credential names the options the set takes that the client has not set, and
// the feature it needed, or says auth is switched off. No mark, no hint.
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
    let named = match unset.split_last() {
        Some((last, rest)) if 1 < rest.len() => format!("{} and {}", rest.join(", "), last),
        _ => unset.join(" and "),
    };
    let mut missing: Vec<String> = Vec::new();
    if !unset.is_empty() {
        missing.push(format!("the {}{} not set", named, if 1 < unset.len() { " options are" } else { " option is" }));
    }
    if let Value::Str(feature) = getp(&mark, "feature") {
        missing.push(format!("the {} feature is not active", feature));
    }
    if missing.is_empty() {
        String::new()
    } else {
        format!(": {}", missing.join(if 1 < unset.len() { ", and " } else { " and " }))
    }
}
