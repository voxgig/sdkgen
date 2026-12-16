use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{jo, setp};
use crate::core::response::Response;
use crate::utility::binary::max_buffer;
use crate::utility::media::{body_bytes, RAW_BODY};
use crate::utility::option::path;
use crate::utility::transfer::{answered_file, body_failure, header_integer, length_failure, HeaderInt};
use crate::utility::voxgigstruct::Value;

fn too_large(ctx: &Context, code: &str, max: usize, declared: Option<usize>) -> ProjectNameError {
    let what = match declared {
        Some(n) => format!("of {} bytes exceeds", n),
        None => "is longer than".to_string(),
    };
    ctx.make_error(code, &format!("response: body {} {} ({} bytes)", what, path("limit.buffer"), max))
}

// The whole body, refused past the bound: by its declared length before a
// byte is taken, else by the count. The transport has already read it: the
// default one reads no further than the bound for a raw point. A file is
// also held to its declared length, and a read that fails is a truncated
// transfer.
pub fn read_bounded(
    ctx: &Context,
    response: &mut Response,
    max: usize,
    code: &str,
    file: bool,
) -> Result<Vec<u8>, ProjectNameError> {
    let stated = match header_integer(&response.headers, "content-length") {
        HeaderInt::Value(n) => Some(n),
        HeaderInt::Unfit => return Err(too_large(ctx, code, max, None)),
        HeaderInt::Absent => None,
    };
    if let Some(declared) = stated.filter(|n| (max as u64) < *n) {
        return Err(too_large(ctx, code, max, Some(declared as usize)));
    }

    // A body handed over as a reader is read no further than the bound.
    let streamed = match response.stream.take() {
        Some(reader) => {
            use std::io::Read;
            let mut out = Vec::new();
            match reader.take(max as u64 + 1).read_to_end(&mut out) {
                Ok(_) => Some(out),
                Err(e) if file => return Err(body_failure(e, out.len() as u64, stated)),
                Err(e) => {
                    return Err(ctx.make_error("response_body_read", &format!("response: body could not be read ({})", e)))
                }
            }
        }
        None => None,
    };

    let bytes = match &response.body {
        _ if streamed.is_some() => streamed.unwrap_or_default(),
        Value::Noval | Value::Null => Vec::new(),
        Value::Str(s) => s.as_bytes().to_vec(),
        other => body_bytes(other).unwrap_or_else(|| {
            crate::utility::voxgigstruct::stringify(other, None, false).into_bytes()
        }),
    };
    if max < bytes.len() {
        return Err(too_large(ctx, code, max, None));
    }
    if file {
        if let Some(e) = length_failure(bytes.len() as u64, stated, true) {
            return Err(e);
        }
    }
    Ok(bytes)
}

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

    let max = max_buffer(ctx);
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
                if let Err(e) = answered_file(ctx, &headers, true) {
                    response.borrow_mut().stream = None;
                    return Err(e);
                }
                let bytes = read_bounded(ctx, &mut response.borrow_mut(), max, "binary_too_large", true)?;
                transfer.borrow_mut().bytes = Some(bytes);
            }
        }
        return Ok(());
    }

    let bytes = read_bounded(ctx, &mut response.borrow_mut(), max, "response_too_large", false)?;
    let text = String::from_utf8_lossy(&bytes).to_string();
    let out = jo(vec![]);
    setp(&out, RAW_BODY, Value::str(text.clone()));
    let mut result = result.borrow_mut();
    result.body = out;
    result.text = Value::str(text);
    Ok(())
}
