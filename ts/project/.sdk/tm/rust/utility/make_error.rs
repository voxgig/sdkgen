use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{jo, setp};
use crate::core::result::SdkResult;
use crate::utility::voxgigstruct::Value;

pub fn make_error_util(
    ctx: &Rc<Context>,
    err: Option<ProjectNameError>,
) -> Result<Value, ProjectNameError> {
    let op = ctx.op.borrow().clone();
    let mut opname = op.name.clone();
    if opname.is_empty() || opname == "_" {
        opname = "unknown operation".to_string();
    }

    // Bind the clone to a local first: a `match` scrutinee keeps its
    // temporary `Ref` alive for the whole match, which would collide with the
    // `borrow_mut()` in the None arm ("RefCell already borrowed").
    let cur_result = ctx.result.borrow().clone();
    let result = match cur_result {
        Some(r) => r,
        None => {
            let r = Rc::new(RefCell::new(SdkResult::new(&Value::empty_map())));
            *ctx.result.borrow_mut() = Some(r.clone());
            r
        }
    };
    result.borrow_mut().ok = false;

    let err = err
        .or_else(|| result.borrow().err.clone())
        .unwrap_or_else(|| ctx.make_error("unknown", "unknown error"));

    let errmsg = err.msg.clone();
    let msg = format!("ProjectNameSDK: {}: {}", opname, errmsg);
    let msg = crate::utility::clean::clean_str(ctx, &msg);

    result.borrow_mut().err = None;

    let spec_val = match ctx.spec.borrow().clone() {
        Some(s) => s.borrow().to_value(),
        None => Value::Noval,
    };

    crate::utility::done::clean_explain_util(ctx);

    let ctrl = ctx.ctrl.borrow().clone();
    {
        let c = ctrl.borrow();
        if c.has_explain() {
            setp(
                &c.explain,
                "err",
                jo(vec![("message", Value::str(msg.clone()))]),
            );
        }
    }

    let mut sdk_err = ProjectNameError::new("", &msg);
    // A hook's own error supplies the code as well as the message.
    sdk_err.code = crate::utility::clean::clean_str(ctx, &err.code);
    sdk_err.result = crate::utility::clean::clean_util(ctx, &result.borrow().to_value());
    sdk_err.spec = crate::utility::clean::clean_util(ctx, &spec_val);

    sdk_err.status = result.borrow().status;
    sdk_err.cause = err.cause.clone().filter(|cause| {
        let mut text = String::new();
        let mut at: Option<&dyn std::error::Error> = Some(cause.as_ref());
        while let Some(e) = at {
            text.push_str(&e.to_string());
            text.push('\n');
            at = e.source();
        }
        text == crate::utility::clean::clean_str(ctx, &text)
    });
    sdk_err.timeout = err.timeout.clone();
    sdk_err.resume = err.resume.as_ref().map(|token| clean_token(ctx, token));

    ctrl.borrow_mut().err = Some(sdk_err.clone());

    // Fire PreUnexpected so features hooked on it close/record error paths that
    // never reach PreDone (e.g. a PrePoint short-circuit). Fires after
    // ctx.ctrl.err is set so hooks can read the error; features guard against
    // double-recording when PreDone already fired.
    crate::utility::feature_hook::feature_hook_util(ctx, "PreUnexpected");

    if ctrl.borrow().throw == Some(false) {
        return Ok(result.borrow().resdata.clone());
    }

    Err(sdk_err)
}

fn clean_token(
    ctx: &Rc<Context>,
    token: &crate::core::control::ResumeToken,
) -> crate::core::control::ResumeToken {
    let clean = |text: &str| crate::utility::clean::clean_str(ctx, text);
    crate::core::control::ResumeToken {
        entity: clean(&token.entity),
        matched: token.matched.iter().map(|(k, v)| (clean(k), clean(v))).collect(),
        slot: clean(&token.slot),
        part: clean(&token.part),
        offset: token.offset,
        size: token.size,
        etag: clean(&token.etag),
        sha256: clean(&token.sha256),
    }
}
