// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.

use std::cell::Cell;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::rc::Rc;

use crate::core::helpers::{call_vfn, getp, setp, vfn};
use crate::utility::voxgigstruct::{self as vs, Value};

// The data key holding a raw request body. Like `$action`, it can never be a
// declared argument name.
pub const RAW_BODY: &str = "$body";

// A body's text without a byte-order mark, as the JSON parser takes it.
pub fn json_text(text: &str) -> &str {
    text.strip_prefix('\u{FEFF}').unwrap_or(text)
}

const TEXT_READ: &str = "read$";

/// Gives an answer its body's text, and a json with the value its transport
/// read of it. The text is known by its hash, so that it is held once.
pub fn set_text(answer: &Value, text: String, value: Value) {
    let hash = text_hash(&text);
    let taken = Rc::new(Cell::new(false));
    let took = taken.clone();
    let json = vfn(move |_| {
        took.set(true);
        value.clone()
    });
    let given = json.clone();
    let unread = move |answer: &Value| {
        let Value::Map(held) = answer else {
            return false;
        };
        let held = held.borrow();
        !taken.get()
            && matches!((held.get("json"), &given), (Some(Value::Func(a)), Value::Func(b)) if Rc::ptr_eq(a, b))
            && matches!(held.get("body"), Some(Value::Str(text)) if hash == text_hash(text))
    };
    setp(answer, "json", json);
    setp(answer, "body", Value::str(text));
    setp(answer, TEXT_READ, vfn(move |answer| Value::Bool(unread(answer))));
}

fn text_hash(text: &str) -> u64 {
    let mut hasher = DefaultHasher::new();
    text.hash(&mut hasher);
    hasher.finish()
}

/// Whether to read an answer's text would give what its json gives. One who
/// took that value may have changed it, so not once it is taken.
pub fn is_unread_text(answer: &Value) -> bool {
    Value::Bool(true) == call_vfn(&getp(answer, TEXT_READ), answer)
}

pub fn is_json_media(media: &str) -> bool {
    let m = media.split(';').next().unwrap_or("").trim().to_lowercase();
    m == "application/json" || m == "text/json" || m.ends_with("+json")
}

fn text_of(v: &Value) -> Option<String> {
    match v {
        Value::Str(s) if !s.is_empty() => Some(s.clone()),
        _ => None,
    }
}

// Every response type a point declares, in model order.
pub fn declared_media(point: &Value) -> Vec<String> {
    let res = getp(point, "response");
    let mut types: Vec<String> = text_of(&getp(&res, "media")).into_iter().collect();
    if let Value::List(alts) = getp(&res, "alternatives") {
        for alt in alts.borrow().iter() {
            if let Some(m) = text_of(&getp(alt, "media")) {
                types.push(m);
            }
        }
    }
    types
}

// The declared type a call names with ctrl.accept, in its declared spelling.
pub fn chosen_media(point: &Value, accept: &str) -> Option<String> {
    let want = accept.trim().to_lowercase();
    declared_media(point).into_iter().find(|media| want == media.to_lowercase())
}

// The declared JSON type alone, else every declared type in the model's
// order; None when no success response declares a body.
pub fn accept_of(point: &Value) -> Option<String> {
    let res = getp(point, "response");
    let media = text_of(&getp(&res, "media"))?;
    if text_of(&getp(&res, "kind")).as_deref() == Some("json") {
        return Some(media);
    }
    let mut types = vec![media];
    if let Value::List(alts) = getp(&res, "alternatives") {
        for alt in alts.borrow().iter() {
            if let Some(m) = text_of(&getp(alt, "media")) {
                types.push(m);
            }
        }
    }
    Some(types.join(", "))
}

pub fn is_raw_request(point: &Value) -> bool {
    text_of(&getp(&getp(point, "body"), "kind")).as_deref() == Some("raw")
}

// A form or multipart body, which its encoder has already made the wire form.
pub fn is_encoded_request(point: &Value) -> bool {
    matches!(
        text_of(&getp(&getp(point, "body"), "kind")).as_deref(),
        Some("form") | Some("multipart")
    )
}

// A server's event stream: text, and no record. A 204 or a 304 has no body.
pub fn is_event_stream(status: i64, headers: &Value) -> bool {
    let media = crate::core::response::header_value(headers, "content-type");
    status < 400
        && 204 != status
        && 304 != status
        && "text/event-stream" == crate::utility::transfer::essence(&media)
}

pub fn is_raw_response(point: &Value) -> bool {
    text_of(&getp(&getp(point, "response"), "kind")).as_deref() == Some("raw")
}

pub fn is_json_request(point: &Value) -> bool {
    text_of(&getp(&getp(point, "body"), "kind")).as_deref() == Some("json")
}

fn has_header(headers: &Value, name: &str) -> bool {
    match headers {
        Value::Map(m) => m.borrow().keys().any(|k| k.to_lowercase() == name),
        _ => false,
    }
}

// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
pub fn media_headers(point: &Value, headers: Value) -> Value {
    if let Some(accept) = accept_of(point) {
        if !has_header(&headers, "accept") {
            setp(&headers, "accept", Value::Str(accept));
        }
    }

    let body = getp(point, "body");
    let kind = text_of(&getp(&body, "kind"));
    if let (Some(kind), Some(media)) = (kind, text_of(&getp(&body, "media"))) {
        if kind == "raw" || kind == "json" {
            if let Value::Map(m) = &headers {
                let json: Vec<String> = m
                    .borrow()
                    .iter()
                    .filter(|(k, v)| {
                        k.to_lowercase() == "content-type"
                            && matches!(v, Value::Str(s) if is_json_media(s))
                    })
                    .map(|(k, _)| k.clone())
                    .collect();
                for k in json {
                    m.borrow_mut().shift_remove(&k);
                }
            }
            if !has_header(&headers, "content-type") {
                setp(&headers, "content-type", Value::Str(media));
            }
        }
    }

    headers
}

// A struct string must be UTF-8, so a binary body is a list of byte values.
pub fn bytes_value(bytes: &[u8]) -> Value {
    Value::list(bytes.iter().map(|b| Value::Num(*b as f64)).collect())
}

fn byte_of(item: &Value) -> Option<u8> {
    match item {
        Value::Num(n) if (0.0..=255.0).contains(n) && 0.0 == n.fract() => Some(*n as u8),
        _ => None,
    }
}

// The bytes a raw body sends: a string's UTF-8, or a list of byte values.
pub fn body_bytes(body: &Value) -> Option<Vec<u8>> {
    match body {
        Value::Str(s) => Some(s.as_bytes().to_vec()),
        Value::List(items) => items.borrow().iter().map(byte_of).collect(),
        _ => None,
    }
}

// What the transport sends for a definition's body, JSON for a value a hook left there.
pub fn sent_bytes(body: &Value) -> Vec<u8> {
    body_bytes(body).unwrap_or_else(|| match body {
        Value::Map(_) | Value::List(_) | Value::Num(_) | Value::Bool(_) => {
            vs::jsonify(body, Some(&vs::JsonFlags { indent: 0, offset: 0 })).into_bytes()
        }
        _ => Vec::new(),
    })
}

// The first item of a list that is not a byte value, with its index.
pub fn first_non_byte(body: &Value) -> Option<(usize, Value)> {
    match body {
        Value::List(items) => items
            .borrow()
            .iter()
            .enumerate()
            .find(|(_, item)| byte_of(item).is_none())
            .map(|(at, item)| (at, item.clone())),
        _ => None,
    }
}

/// RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else None.
pub fn retry_after_ms(value: &str, now: i64) -> Option<i64> {
    let s = value.trim_matches(|c| c == ' ' || c == '\t').as_bytes();
    if !s.is_empty() && s.iter().all(u8::is_ascii_digit) {
        let seconds = s.iter().fold(0i64, |n, c| {
            (n * 10 + (c - b'0') as i64).min(i64::MAX / 10_000)
        });
        return Some(seconds * 1000);
    }
    let text = |from: usize, to: usize| std::str::from_utf8(&s[from..to]).unwrap_or("");
    let num = |from: usize, to: usize| -> i64 {
        if s[from..to].iter().all(u8::is_ascii_digit) {
            text(from, to).parse().unwrap_or(-1)
        } else {
            -1
        }
    };
    if s.len() != 29
        || text(3, 5) != ", "
        || s[7] != b' '
        || s[11] != b' '
        || s[16] != b' '
        || s[19] != b':'
        || s[22] != b':'
        || text(25, 29) != " GMT"
        || !["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].contains(&text(0, 3))
    {
        return None;
    }
    let months = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ];
    let m = months.iter().position(|&m| m == text(8, 11))? as i64 + 1;
    let (day, year, hour, min, sec) = (
        num(5, 7),
        num(12, 16),
        num(17, 19),
        num(20, 22),
        num(23, 25),
    );
    if !(1..=31).contains(&day)
        || year < 0
        || !(0..=23).contains(&hour)
        || !(0..=59).contains(&min)
        || !(0..=60).contains(&sec)
    {
        return None;
    }
    let at = (((epoch_days(year, m, day) * 24 + hour) * 60 + min) * 60 + sec) * 1000;
    Some((at - now).max(0))
}

/// The days from 1 January 1970 to a date of the Gregorian calendar.
pub fn epoch_days(year: i64, month: i64, day: i64) -> i64 {
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}
