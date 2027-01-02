use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, setp};
use crate::core::response::Response;
use crate::core::result::SdkResult;
use crate::core::types::OutVal;
use crate::utility::result_body::bounded_text;
use crate::utility::transfer::{call_cancelled, register_location, ERROR_BODY_MAX};
use crate::utility::voxgigstruct::Value;

pub fn make_request_util(
    ctx: &Rc<Context>,
) -> Result<Rc<RefCell<Response>>, ProjectNameError> {
    match ctx.out_get("request") {
        Some(OutVal::Response(resp)) => return Ok(resp),
        // A PreRequest hook (the binary feature's switches) refuses here.
        Some(OutVal::Err(err)) => return Err(err),
        _ => {}
    }

    let response = Rc::new(RefCell::new(Response::new(&Value::empty_map())));
    let result = Rc::new(RefCell::new(SdkResult::new(&Value::empty_map())));
    *ctx.result.borrow_mut() = Some(result);

    let spec = ctx.spec.borrow().clone().ok_or_else(|| {
        ctx.make_error("request_no_spec", "Expected context spec property to be defined.")
    })?;

    let fetchdef = match crate::utility::make_fetch_def::make_fetch_def_util(ctx) {
        Ok(fd) => fd,
        Err(err) => {
            response.borrow_mut().err = Some(err);
            *ctx.response.borrow_mut() = Some(response.clone());
            spec.borrow_mut().step = "postrequest".to_string();
            return Ok(response);
        }
    };

    {
        let ctrl = ctx.ctrl.borrow().clone();
        let c = ctrl.borrow();
        // A copy without the transfer: what it later holds is never shown.
        if c.has_explain() {
            let shown = Value::empty_map();
            if let Value::Map(m) = &fetchdef {
                for (k, v) in m.borrow().iter() {
                    if "transfer" != k && "reopen" != k {
                        setp(&shown, k, v.clone());
                    }
                }
            }
            setp(&c.explain, "fetchdef", shown);
        }
    }

    // What the transport is handed, for the hooks after this step.
    ctx.out_set("fetchdef", OutVal::Val(fetchdef.clone()));

    spec.borrow_mut().step = "prerequest".to_string();

    let url = get_str(&fetchdef, "url").unwrap_or_default();
    let cancelled = || call_cancelled(ctx);
    let ask = || ctx.util().fetch(ctx, &url, &fetchdef);
    let method = spec.borrow().method.clone();
    let ready = ctx.transfer().and_then(|transfer| transfer.borrow().ready.clone());
    let fetched = if cancelled() {
        Err(ctx.make_error("request_aborted", "request aborted"))
    } else if let Some(ready) = ready {
        ready(ctx, &method, &ask)
    } else {
        ask()
    };

    // The transport runs to its end: a request whose signal cancelled
    // meanwhile is cancelled, whatever the transport returned for it.
    let response = match fetched {
        _ if cancelled() => {
            response.borrow_mut().err =
                Some(ctx.make_error("request_aborted", "request aborted"));
            response
        }
        Err(fetch_err) => {
            response.borrow_mut().err = Some(fetch_err);
            response
        }
        Ok(Value::Map(fm)) => {
            let fetched = Value::Map(fm);
            let answered = get_str(&fetched, "url").filter(|url| !url.is_empty());
            let answered = answered.unwrap_or_else(|| url.clone());
            ctx.out_set("answerurl", OutVal::Val(Value::str(answered)));
            register_location(ctx, &url, &getp(&fetched, "headers"));
            Rc::new(RefCell::new(Response::new(&fetched)))
        }
        Ok(Value::Noval) | Ok(Value::Null) => {
            let r = Rc::new(RefCell::new(Response::new(&Value::empty_map())));
            r.borrow_mut().err =
                Some(ctx.make_error("request_no_response", "response: undefined"));
            r
        }
        Ok(_) => {
            response.borrow_mut().err =
                Some(ctx.make_error("request_invalid_response", "response: invalid type"));
            response
        }
    };

    // A source that failed while the transport read it says why; the
    // transport's own report names only itself.
    let failure = ctx.plan.borrow().as_ref().and_then(|p| p.failure.borrow().clone());
    // Read before the write below: a borrow in the condition lives through the block.
    let failed = response.borrow().err.is_some();
    if let (Some(failure), true) = (failure, failed) {
        response.borrow_mut().err = Some(failure);
    }
    response.borrow_mut().stream = ctx.stream_in.borrow_mut().take();
    if let Some(plan) = ctx.plan.borrow().as_ref() {
        plan.release();
    }
    bound_error_body(ctx, &response);

    spec.borrow_mut().step = "postrequest".to_string();
    *ctx.response.borrow_mut() = Some(response.clone());

    Ok(response)
}

// A failed answer to a file transfer is read to a small bound for the
// error's preview; the rest of its body is let go.
fn bound_error_body(ctx: &Rc<Context>, response: &Rc<RefCell<Response>>) {
    if ctx.transfer().is_none() || response.borrow().status < 400 {
        return;
    }
    let Some(stream) = response.borrow_mut().stream.take() else {
        return;
    };
    let headers = response.borrow().headers.clone();
    let text = bounded_text(&headers, stream, ERROR_BODY_MAX);
    let json = crate::utility::media::json_text(&text);
    let parsed = crate::utility::jsonparse::json_parse(json).unwrap_or(Value::Noval);
    let mut r = response.borrow_mut();
    r.json = crate::core::helpers::json_thunk(parsed);
    r.body = Value::str(text);
}
