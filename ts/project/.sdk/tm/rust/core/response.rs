
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, to_int};
use crate::utility::clean::clean_str;
use crate::utility::voxgigstruct::{stringify, Value};

const PREVIEW_LENGTH: usize = 160;

pub struct Response {
    pub status: i64,
    pub status_text: String,
    pub headers: Value,
    pub json: Value,
    pub body: Value,
    // An answer that names no body is read by its json alone.
    pub json_only: bool,
    pub err: Option<ProjectNameError>,
    // Set by a transport that could not read a non-blank body as JSON.
    pub unreadable: bool,
    // The body unread, when the transport hands it over as a reader.
    pub stream: Option<Box<dyn std::io::Read>>,
}

impl Response {
    pub fn new(resmap: &Value) -> Response {
        let status = match getp(resmap, "status") {
            Value::Noval => -1,
            s => to_int(&s),
        };

        let status_text = get_str(resmap, "statusText").unwrap_or_default();
        let headers = getp(resmap, "headers");
        let json = getp(resmap, "json");
        let body = getp(resmap, "body");
        let json_only = (body.is_noval() || body.is_null()) && has_body(resmap);
        let unreadable = getp(resmap, "unreadable") == Value::Bool(true);

        Response {
            status,
            status_text,
            headers,
            json,
            body,
            json_only,
            err: None,
            unreadable,
            stream: None,
        }
    }
}

/// Whether an answer has a body to read. A null one is no content; one left
/// out is read by the answer's json, unless its status or its length says none.
pub fn has_body(res: &Value) -> bool {
    let named = match res {
        Value::Map(m) => m.borrow().get("body").filter(|b| !b.is_noval()).map(|b| !b.is_null()),
        _ => None,
    };
    named.unwrap_or_else(|| {
        !matches!(to_int(&getp(res, "status")), 204 | 304)
            && "0" != header_value(&getp(res, "headers"), "content-length")
    })
}

/// A body that is not JSON. An HTTP failure keeps its own error, with the
/// response described; otherwise the code tells a wrong content type from
/// malformed JSON.
pub fn unreadable_body(
    ctx: &Rc<Context>,
    status: i64,
    headers: &Value,
    text: &Value,
    sent: &Value,
    failed: Option<ProjectNameError>,
) -> ProjectNameError {
    let ctype = header_value(headers, "content-type");
    let agent = clean_str(ctx, &header_value(sent, "user-agent"));
    let detail = format!(
        "HTTP {}, content-type {}, user-agent {}{}",
        status,
        if ctype.is_empty() { "none" } else { &ctype },
        if agent.is_empty() { "transport default" } else { &agent },
        match text {
            Value::Noval | Value::Null => String::new(),
            // Only text is quoted: bytes are a file's.
            t if !is_binary_response(&ctx.point.borrow(), &ctype) => format!(", body: {}", preview(ctx, t)),
            _ => String::new(),
        }
    );

    if let Some(mut err) = failed {
        err.msg = format!("{} ({})", err.msg, detail);
        return err;
    }

    if ctype.is_empty() || ctype.to_lowercase().contains("json") {
        ctx.make_error(
            "response_json_invalid",
            &format!("response: body is not valid JSON ({})", detail),
        )
    } else {
        ctx.make_error(
            "response_content_type",
            &format!("response: expected JSON, got {} ({})", ctype, detail),
        )
    }
}

pub fn header_value(headers: &Value, name: &str) -> String {
    if let Value::Map(m) = headers {
        for (k, v) in m.borrow().iter() {
            if k.eq_ignore_ascii_case(name) {
                return text_of(v);
            }
        }
    }
    String::new()
}

fn text_of(v: &Value) -> String {
    match v {
        Value::Str(s) => s.clone(),
        other => stringify(other, None, false),
    }
}

const TEXT_MEDIA: [&str; 8] = [
    "json", "xml", "html", "javascript", "ecmascript", "yaml", "urlencoded", "graphql",
];

// A response whose body is bytes: by the model, or by the type it declares.
// Text is no declared type, text/*, or a structured text format.
pub fn is_binary_response(point: &Value, ctype: &str) -> bool {
    if getp(&getp(point, "response"), "binary") == Value::Bool(true) {
        return true;
    }
    let media = ctype.split(';').next().unwrap_or("").trim().to_lowercase();
    !(media.is_empty() || media.starts_with("text/") || TEXT_MEDIA.iter().any(|part| media.contains(part)))
}

// Cleaned whole: a secret the bound would split could leave its prefix.
pub(crate) fn preview(ctx: &Rc<Context>, text: &Value) -> String {
    let flat = clean_str(ctx, &text_of(text).split_whitespace().collect::<Vec<_>>().join(" "));
    match flat.char_indices().nth(PREVIEW_LENGTH) {
        Some((end, _)) => format!("{}...", &flat[..end]),
        None => flat,
    }
}
