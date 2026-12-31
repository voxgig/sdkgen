use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_bool, get_str, getp, jo, setp};
use crate::utility::binary::{bytes_body, lift_sources, BodyPlan, Lifted, PlanPart};
use crate::utility::media::{first_non_byte, is_raw_request, RAW_BODY};
use crate::utility::ring::ring_at;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub fn prepare_body_util(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    let op = ctx.op.borrow().clone();
    let kind = get_str(&getp(&ctx.point.borrow(), "body"), "kind").unwrap_or_default();

    let body = if op.input == "data" {
        lift_sources(ctx)?;

        if is_raw_request(&ctx.point.borrow()) {
            return raw_body(ctx);
        }

        let body = crate::utility::transform_request::transform_request_util(ctx);

        if "form" == kind || "multipart" == kind {
            circular_body(ctx, &body)?;
            for (name, held) in ctx.sources.borrow().iter().flatten() {
                if let Lifted::Data(given) = held {
                    circular_body(ctx, &jo(vec![(name.as_str(), given.clone())]))?;
                }
            }
            return encode_body(ctx, &kind, &body);
        }
        body
    } else if !point_fields(&ctx.point.borrow()).is_empty() {
        match_body(ctx)
    } else {
        Value::Noval
    };

    Ok(if "none" == kind {
        undeclared_body(body)
    } else {
        body
    })
}

/// A body that holds itself has no JSON form: it is refused by name.
pub fn circular_body(ctx: &Rc<Context>, body: &Value) -> Result<(), ProjectNameError> {
    let Some(at) = ring_at(body) else {
        return Ok(());
    };
    let of = if at.is_empty() { at } else { format!(" of \"{at}\"") };
    Err(ctx.make_error(
        "request_body_encode",
        &format!("request body: the value{of} has no JSON form (a circular reference)"),
    ))
}

// The definition declares no body, so one goes out only where the call gives
// more than the operation's arguments.
fn undeclared_body(body: Value) -> Value {
    if vs::is_empty(&body) {
        Value::Noval
    } else {
        body
    }
}

// A source is sent as its bytes, or streamed when a plugin's; the data's own
// `$body` as it was. ts sends an array there as JSON. Here a list is bytes, and
// one holding anything else would go out as no body, so it is refused.
fn raw_body(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    let sources = ctx.sources.borrow().clone();
    let lifted = sources.iter().flatten().filter(|(name, _)| RAW_BODY == name);
    let mut out = Value::Noval;
    for (_, value) in lifted {
        match value {
            Lifted::Source(src) if src.streams() => {
                let plan = BodyPlan::new(vec![PlanPart::Source(src.clone())], src.ty.clone());
                let desc = plan.to_value();
                *ctx.plan.borrow_mut() = Some(Rc::new(plan));
                return Ok(desc);
            }
            Lifted::Source(src) => return Ok(bytes_body(&src.data)),
            Lifted::Data(v) => out = v.clone(),
        }
    }
    if let Some((at, item)) = first_non_byte(&out) {
        return Err(ctx.make_error(
            "binary_source_refused",
            &format!(
                "The raw body is a list, which is sent as bytes, but it holds {} at index {}, \
                 which is not a byte (a whole number from 0 to 255).",
                item_shown(&item),
                at
            ),
        ));
    }
    Ok(out)
}

// A number as written; any other value by its kind alone, as body content
// never enters a message.
fn item_shown(item: &Value) -> String {
    match item {
        Value::Num(n) => n.to_string(),
        Value::Bool(b) => b.to_string(),
        Value::Null => "null".to_string(),
        Value::Str(_) => "a string".to_string(),
        Value::List(_) => "a list".to_string(),
        Value::Map(_) => "a map".to_string(),
        _ => "a value".to_string(),
    }
}

// The encoded body, with its content type replacing any the headers carry:
// a multipart boundary is the encoder's alone to choose.
fn encode_body(ctx: &Rc<Context>, kind: &str, data: &Value) -> Result<Value, ProjectNameError> {
    let encode = crate::utility::codec::encoder(kind).ok_or_else(|| {
        ctx.make_error(
            "body_codec_missing",
            &format!("This SDK was generated without a {} encoder.", kind),
        )
    })?;

    let lifted = ctx.sources.borrow().clone().unwrap_or_default();
    let encoded = encode(ctx, data, &lifted)?;

    if let Some(spec) = ctx.spec.borrow().clone() {
        let headers = spec.borrow().headers.clone();
        if let Value::Map(m) = &headers {
            let named: Vec<String> = m
                .borrow()
                .keys()
                .filter(|k| k.eq_ignore_ascii_case("content-type"))
                .cloned()
                .collect();
            for k in named {
                m.borrow_mut().shift_remove(&k);
            }
            setp(&headers, "content-type", Value::str(encoded.ty));
        }
    }

    if let Some(plan) = encoded.plan {
        *ctx.plan.borrow_mut() = Some(Rc::new(plan));
    }
    Ok(encoded.body)
}

// The names a point lists as its body fields.
fn point_fields(point: &Value) -> Vec<String> {
    match getp(point, "fields") {
        Value::List(l) => l
            .borrow()
            .iter()
            .filter_map(|v| v.as_str().map(String::from))
            .collect(),
        _ => Vec::new(),
    }
}

// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
fn match_body(ctx: &Rc<Context>) -> Value {
    let point = ctx.point.borrow().clone();
    let args = getp(&point, "args");
    let reqmatch = ctx.reqmatch.borrow().clone();

    let mut routed: Vec<String> = Vec::new();
    if let Value::List(pl) = getp(&point, "params") {
        routed.extend(pl.borrow().iter().filter_map(|v| v.as_str().map(String::from)));
    }
    for kind in ["params", "header", "cookie", "query"] {
        if let Value::List(al) = getp(&args, kind) {
            for arg in al.borrow().iter() {
                if "params" == kind || Some(true) != get_bool(arg, "field") {
                    if let Some(name) = get_str(arg, "name") {
                        routed.push(name);
                    }
                }
            }
        }
    }

    let body = Value::empty_map();
    for name in point_fields(&point) {
        let val = getp(&reqmatch, &name);
        if !val.is_nullish() && "$action" != name && !routed.contains(&name) {
            setp(&body, &name, val);
        }
    }
    body
}
