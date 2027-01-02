use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::jo;
use crate::utility::binary::max_buffer;
use crate::utility::media::RAW_BODY;
use crate::utility::result_body::{read_bounded, read_text};
use crate::utility::transfer::answered_file;
use crate::utility::voxgigstruct::Value;

// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
pub fn read_raw(ctx: &Rc<Context>) -> Result<(), ProjectNameError> {
    let response = match ctx.response.borrow().clone() {
        Some(r) => r,
        None => return Ok(()),
    };
    let result = match ctx.result.borrow().clone() {
        Some(r) => r,
        None => return Ok(()),
    };
    // The binary feature's copy, when it moves this transfer.
    let receive = ctx.transfer().and_then(|t| t.borrow().receive.clone());
    if let Some(receive) = receive {
        result.borrow_mut().body = Value::Noval;
        return receive(ctx, &response);
    }

    let binary = crate::core::helpers::getp(
        &crate::core::helpers::getp(&ctx.point.borrow(), "response"),
        "binary",
    ) == Value::Bool(true);

    if binary {
        result.borrow_mut().body = Value::Noval;
        let transfer = ctx.ctrl.borrow().borrow().transfer.clone();
        if let Some(transfer) = transfer {
            if "read" == transfer.borrow().direction {
                // A file is a 200's body, uncoded and of a declared type.
                let (status, status_text, headers) = {
                    let r = response.borrow();
                    (r.status, r.status_text.clone(), r.headers.clone())
                };
                if 200 != status {
                    response.borrow_mut().stream = None;
                    let mut e = ctx.make_error("request_status", &format!("request: {}: {}", status, status_text));
                    e.status = status;
                    return Err(e);
                }
                if let Err(e) = answered_file(ctx, &headers, true, None) {
                    response.borrow_mut().stream = None;
                    return Err(e);
                }
                let max = max_buffer(ctx);
                let bytes = read_bounded(ctx, &mut response.borrow_mut(), max, "binary_too_large", true)?;
                transfer.borrow_mut().bytes = Some(bytes);
            }
        }
        return Ok(());
    }

    let text = Value::str(read_text(ctx, &mut response.borrow_mut())?);
    let mut result = result.borrow_mut();
    result.body = jo(vec![(RAW_BODY, text.clone())]);
    result.text = text;
    Ok(())
}
