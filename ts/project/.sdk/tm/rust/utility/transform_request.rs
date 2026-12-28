use std::collections::HashSet;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{getp, jo, setp, to_map};
use crate::utility::param::call_args;
use crate::utility::transform_response::form_path;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

// `$action` selects the point (see make_point_util); it is never an API
// field, so the body is a copy without it. The caller's map is left untouched.
fn strip_action(reqdata: Value) -> Value {
    omit_keys(reqdata, &["$action".to_string()])
}

// A header, cookie or query argument travels where prepare_headers_util or
// prepare_query_util sends it, and a `path` one in the URL, so the body is
// built from the request data without it, unless the point marks it as a field
// the body keeps.
fn routed_arg_names(ctx: &Rc<Context>) -> Vec<String> {
    let mut names = Vec::new();
    for kind in ["header", "cookie", "query", "path"] {
        for arg in call_args(ctx, kind) {
            if !field_arg(ctx, &arg.name) {
                names.push(arg.name);
            }
        }
    }
    names
}

fn field_arg(ctx: &Rc<Context>, name: &str) -> bool {
    let point = ctx.point.borrow().clone();
    ["header", "cookie", "query"].iter().any(|kind| {
        match getp(&getp(&point, "args"), kind) {
            Value::List(al) => al.borrow().iter().any(|ad| {
                matches!(getp(ad, "name"), Value::Str(ref n) if n == name)
                    && matches!(getp(ad, "field"), Value::Bool(true))
            }),
            _ => false,
        }
    })
}

fn omit_keys(reqdata: Value, names: &[String]) -> Value {
    let has = match &reqdata {
        Value::Map(src) => names.iter().any(|n| src.borrow().contains_key(n)),
        _ => false,
    };
    if !has {
        return reqdata;
    }
    let body = Value::empty_map();
    if let Value::Map(src) = &reqdata {
        let entries: Vec<(String, Value)> = src
            .borrow()
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        for (k, v) in entries {
            if !names.contains(&k) {
                setp(&body, &k, v);
            }
        }
    }
    body
}

pub fn transform_request_util(ctx: &Rc<Context>) -> Value {
    let spec = ctx.spec.borrow().clone();
    let point = ctx.point.borrow().clone();

    if let Some(sp) = &spec {
        sp.borrow_mut().step = "reqform".to_string();
    }

    let reqdata = omit_keys(ctx.reqdata.borrow().clone(), &routed_arg_names(ctx));

    let transform = to_map(&getp(&point, "transform"));
    if transform.is_noval() {
        return strip_action(reqdata);
    }

    let reqform = getp(&transform, "req");
    if reqform.is_noval() || reqform.is_null() {
        return strip_action(reqdata);
    }

    if let Some(path) = form_path(&reqform) {
        // A copy, since a step or a hook may write into the body.
        let store = jo(vec![("reqdata", reqdata)]);
        return strip_action(vs::clone(&vs::get_path(&store, &Value::str(path), None)));
    }

    let fields = body_fields(&reqform);
    let store = jo(vec![("reqdata", canonical_data(&reqdata, &fields))]);
    let body = match vs::transform(&store, &reqform, None) {
        Ok(out) => out,
        Err(_) => reqdata.clone(),
    };
    strip_action(pass_through(&point, &reqdata, body, &fields))
}

// The field a `reqdata.<name>` reference reads, where the name is an identifier.
fn field_ref(val: &Value) -> Option<String> {
    let name = match val {
        Value::Str(s) => s.strip_prefix("`reqdata.")?.strip_suffix('`')?,
        _ => return None,
    };
    let first = name.chars().next()?;
    if (first == '_' || first.is_ascii_alphabetic())
        && name.chars().all(|c| c == '_' || c.is_ascii_alphanumeric())
    {
        Some(name.to_string())
    } else {
        None
    }
}

// The (original, canonical) name pairs of a request transform that maps each
// top-level body field to one request data field; None for any other shape.
fn body_fields(reqform: &Value) -> Option<Vec<(String, String)>> {
    let form = match reqform {
        Value::Map(m) => m.borrow(),
        _ => return None,
    };
    if form.is_empty() {
        return None;
    }
    form.iter()
        .map(|(key, val)| field_ref(val).map(|canon| (key.clone(), canon)))
        .collect()
}

// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
fn canonical_data(data: &Value, fields: &Option<Vec<(String, String)>>) -> Value {
    let (Some(fields), Value::Map(_)) = (fields, data) else {
        return data.clone();
    };
    let mut out: Option<Value> = None;
    for (orig, canon) in fields {
        let given = getp(data, orig);
        if orig != canon && getp(data, canon).is_nullish() && !given.is_nullish() {
            let target = out.get_or_insert_with(|| shallow_copy(data));
            setp(target, canon, given);
        }
    }
    out.unwrap_or_else(|| data.clone())
}

fn shallow_copy(data: &Value) -> Value {
    let copy = Value::empty_map();
    if let Value::Map(src) = data {
        for (k, v) in src.borrow().iter() {
            setp(&copy, k, v.clone());
        }
    }
    copy
}

// The request data read the way the transform reads it, as a copy holding each
// field of a flat transform under its canonical name only.
pub fn canonical_request(point: &Value, data: &Value) -> Value {
    let fields = body_fields(&getp(&to_map(&getp(point, "transform")), "req"));
    let (Some(pairs), Value::Map(_)) = (&fields, data) else {
        return data.clone();
    };
    let out = shallow_copy(&canonical_data(data, &fields));
    let canons: HashSet<&String> = pairs.iter().map(|(_, canon)| canon).collect();
    if let Value::Map(m) = &out {
        for (orig, _) in pairs {
            if !canons.contains(orig) {
                m.borrow_mut().shift_remove(orig.as_str());
            }
        }
    }
    out
}

// A field the point neither sends nor routes keeps the name the caller gave.
fn pass_through(
    point: &Value,
    data: &Value,
    body: Value,
    fields: &Option<Vec<(String, String)>>,
) -> Value {
    let kind = getp(&getp(point, "body"), "kind");
    let (Some(fields), Value::Map(src), Value::Map(_)) = (fields, data, &body) else {
        return body;
    };
    if matches!(kind, Value::Str(ref k) if k == "form" || k == "multipart") {
        return body;
    }
    let mut known = point_names(point);
    for (orig, canon) in fields {
        known.insert(orig.clone());
        known.insert(canon.clone());
    }
    let entries: Vec<(String, Value)> =
        src.borrow().iter().map(|(k, v)| (k.clone(), v.clone())).collect();
    for (key, val) in entries {
        if getp(&body, &key).is_noval() && !known.contains(&key) && !key.starts_with('$') {
            setp(&body, &key, val);
        }
    }
    body
}

// Every name, in either spelling, of a point's arguments and its id alias.
fn point_names(point: &Value) -> HashSet<String> {
    let mut names = HashSet::new();
    for kind in ["params", "header", "cookie", "query"] {
        if let Value::List(al) = getp(&getp(point, "args"), kind) {
            for ad in al.borrow().iter() {
                for key in ["name", "orig"] {
                    if let Value::Str(n) = getp(ad, key) {
                        names.insert(n);
                    }
                }
            }
        }
    }
    if let Value::Map(alias) = getp(point, "alias") {
        for (key, val) in alias.borrow().iter() {
            names.insert(key.clone());
            if let Value::Str(n) = val {
                names.insert(n.clone());
            }
        }
    }
    names
}
