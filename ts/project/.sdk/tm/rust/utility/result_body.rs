use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{call_json, getp, jo};
use crate::core::response::{header_value, is_binary_response, preview, unreadable_body, Response};
use crate::core::result::SdkResult;
use crate::utility::binary::{max_buffer, sdk_error};
use crate::utility::jsonparse::json_parse;
use crate::utility::media::{body_bytes, is_event_stream, is_raw_response, json_text, RAW_BODY};
use crate::utility::option::path;
use crate::utility::transfer::{
    body_failure, content_coding, header_integer, length_failure, HeaderInt, ERROR_BODY_MAX,
};
use crate::utility::voxgigstruct::Value;

pub fn result_body_util(ctx: &Rc<Context>) -> Option<Rc<RefCell<SdkResult>>> {
    let response = ctx.response.borrow().clone();
    let result = ctx.result.borrow().clone();

    if let Some(result) = &result {
        if let (Some(response), Some(read)) = (&response, crate::utility::codec::reader()) {
            let raw = crate::core::helpers::get_str(
                &crate::core::helpers::getp(&ctx.point.borrow(), "response"),
                "kind",
            )
            .as_deref()
                == Some("raw");
            let clear = {
                let r = result.borrow();
                r.err.is_none() && response.borrow().err.is_none() && r.status < 400
            };
            if raw && clear {
                if let Err(err) = read(ctx) {
                    result.borrow_mut().err = Some(err);
                }
                return Some(result.clone());
            }
        }
        if let Some(response) = &response {
            let (json, body, json_only, unreadable) = {
                let r = response.borrow();
                (r.json.clone(), r.body.clone(), r.json_only, r.unreadable)
            };
            let events = {
                let (r, held) = (result.borrow(), response.borrow());
                r.err.is_none()
                    && (held.stream.is_some() || !(body.is_noval() || body.is_null()))
                    && is_event_answer(ctx, r.status, &held.headers)
            };
            if events {
                read_events(ctx, response, result);
                return Some(result.clone());
            }
            if matches!(json, Value::Func(_)) && ((!body.is_noval() && !body.is_null()) || json_only) {
                result.borrow_mut().body = call_json(&json);
            }
            if let Value::Str(_) = body {
                result.borrow_mut().text = body.clone();
            }
            if unreadable {
                let sent = match ctx.spec.borrow().clone() {
                    Some(spec) => spec.borrow().headers.clone(),
                    None => Value::Noval,
                };
                let (status, headers, failed) = {
                    let r = result.borrow();
                    (r.status, r.headers.clone(), r.err.clone())
                };
                result.borrow_mut().err =
                    Some(unreadable_body(ctx, status, &headers, &body, &sent, failed));
            }
        }
    }

    result
}

// An event stream where the model gives JSON. A list keeps its error: a stream
// is no list of records.
pub fn is_event_answer(ctx: &Context, status: i64, headers: &Value) -> bool {
    "list" != ctx.op.borrow().name
        && !is_raw_response(&ctx.point.borrow())
        && is_event_stream(status, headers)
}

// An event stream's text as the record. JSON sent under this type is read as
// JSON. A stream is read once, so its text comes first.
fn read_events(ctx: &Context, response: &Rc<RefCell<Response>>, result: &Rc<RefCell<SdkResult>>) {
    let (json, body, streamed) = {
        let r = response.borrow();
        (r.json.clone(), r.body.clone(), r.stream.is_some())
    };
    let given = match json {
        Value::Func(_) if !streamed => call_json(&json),
        _ => Value::Noval,
    };
    if !(given.is_noval() || given.is_null()) {
        let mut result = result.borrow_mut();
        result.body = given;
        if let Value::Str(_) = body {
            result.text = body;
        }
        return;
    }
    let read = read_text(ctx, &mut response.borrow_mut());
    let mut result = result.borrow_mut();
    match read {
        Ok(text) => {
            result.text = Value::str(text.as_str());
            result.body = match json_parse(json_text(&text)) {
                Ok(value) if !value.is_null() => value,
                _ => jo(vec![(RAW_BODY, Value::str(text))]),
            };
        }
        Err(refused) => result.err = Some(refused),
    }
}

// Whether the record is an event stream's text, which no response transform reads.
pub fn is_event_record(ctx: &Context) -> bool {
    let (Some(response), Some(result)) = (ctx.response.borrow().clone(), ctx.result.borrow().clone())
    else {
        return false;
    };
    let (response, result) = (response.borrow(), result.borrow());
    matches!(getp(&result.body, RAW_BODY), Value::Str(_))
        && is_event_answer(ctx, result.status, &response.headers)
}

// The whole body as text, within the bound.
pub fn read_text(ctx: &Context, response: &mut Response) -> Result<String, ProjectNameError> {
    let bytes = read_bounded(ctx, response, max_buffer(ctx), "response_too_large", false)?;
    Ok(String::from_utf8_lossy(&bytes).to_string())
}

/// The text of an answer that carries no file, from its first bytes: at most
/// `max` of them as they came, and as many with their coding undone. Whatever
/// ends the reading ends the text alone, and a body that is not coded as its
/// headers say has none.
pub fn bounded_text(headers: &Value, reader: Box<dyn std::io::Read>, max: u64) -> String {
    use std::io::Read;
    let coding = content_coding(headers);
    let mut bytes = Vec::new();
    if matches!(coding.as_str(), "" | "gzip" | "x-gzip" | "deflate") {
        let plain = crate::utility::fetcher::decoded(Box::new(reader.take(max)), &coding);
        let _ = plain.and_then(|plain| plain.take(max).read_to_end(&mut bytes));
    }
    String::from_utf8_lossy(&bytes).to_string()
}

/// The text of a transport's answer, which a body it holds unread ends with.
pub fn answer_text(ctx: &Context, answer: &Value, max: u64) -> String {
    let unread = ctx.stream_in.borrow_mut().take();
    if let Some(reader) = unread {
        return bounded_text(&getp(answer, "headers"), reader, max);
    }
    match getp(answer, "body") {
        Value::Str(text) => crate::utility::binary::cut_utf8(&text, max as usize),
        body => {
            let bytes = body_bytes(&body).unwrap_or_default();
            String::from_utf8_lossy(&bytes[..bytes.len().min(max as usize)]).to_string()
        }
    }
}

/// What an answer that carries no file says of it: the start of a text body, and
/// none of any other.
pub fn answer_detail(ctx: &Rc<Context>, answer: &Value) -> String {
    let media = header_value(&getp(answer, "headers"), "content-type");
    let quoted = !is_binary_response(&Value::Noval, &media);
    let text = if quoted { answer_text(ctx, answer, ERROR_BODY_MAX) } else { String::new() };
    *ctx.stream_in.borrow_mut() = None;
    let status = match getp(answer, "status") {
        Value::Num(n) => n as i64,
        _ => -1,
    };
    let quote = if text.trim().is_empty() {
        String::new()
    } else {
        format!(", body: {}", preview(ctx, &Value::str(text)))
    };
    format!("HTTP {}, content-type {}{}", status, if media.is_empty() { "none" } else { &media }, quote)
}

// A body that stopped before its end. Its message can carry a value, so the
// failure is the cause alone.
fn read_error(ctx: &Context, response: &Response, e: std::io::Error) -> ProjectNameError {
    if let Some(coded) = sdk_error(&e) {
        return coded;
    }
    if ctx.ctrl.borrow().clone().borrow().cancelled() {
        return ctx.make_error("request_aborted", "request aborted");
    }
    let mtype = header_value(&response.headers, "content-type");
    let mut failed = ctx.make_error(
        "response_body_read",
        &format!(
            "response: body could not be read (HTTP {}, content-type {})",
            response.status,
            if mtype.is_empty() { "none" } else { &mtype }
        ),
    );
    failed.cause = Some(Rc::new(e));
    failed
}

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
                Err(e) => return Err(read_error(ctx, response, e)),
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
