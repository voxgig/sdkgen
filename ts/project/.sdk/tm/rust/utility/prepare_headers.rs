use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{getp, jo, setp};
use crate::utility::clean::{clean_add, clean_add_sensitive};
use crate::utility::media::media_headers;
use crate::utility::option::{declared_set, entry, option};
use crate::utility::param::call_args;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub fn prepare_headers_util(ctx: &Rc<Context>) -> Value {
    // A call's own headers replace the client's of the same name, whatever its case.
    let own = match option(ctx, entry("headers")) {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };
    let call = ctx.ctrl.borrow().borrow().headers.clone();
    if let Value::Map(call) = &call {
        clean_add_sensitive(ctx, &jo(vec![("headers", Value::Map(call.clone()))]));
        for (name, val) in call.borrow().iter() {
            drop_headers(&own, &[name.clone()]);
            if !val.is_noval() && !val.is_null() {
                setp(&own, name, val.clone());
            }
        }
    }
    let out = media_headers(&ctx.point.borrow(), own);

    // A header argument replaces a default of the same name, whatever its case.
    for (_, wire, val) in call_args(ctx, "header") {
        if !val.is_noval() && !val.is_null() {
            drop_headers(&out, &[wire.clone()]);
            setp(&out, &wire.to_lowercase(), Value::Str(vs::stringify(&val, None, false)));
        }
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a cookie of the same name among those the
    // caller's headers already send.
    let sent: Vec<(String, String, Value)> = call_args(ctx, "cookie")
        .into_iter()
        .filter(|(_, _, val)| !val.is_noval() && !val.is_null())
        .collect();
    if !sent.is_empty() {
        let names: Vec<String> = sent
            .iter()
            .flat_map(|(_, wire, val)| match val {
                Value::Map(_) => vs::keysof_vec(val)
                    .iter()
                    .map(|k| vs::esc_url(&Value::Str(k.clone())))
                    .collect::<Vec<String>>(),
                _ => vec![wire.clone()],
            })
            .collect();
        let mut kept: Vec<String> = Vec::new();
        if let Value::Map(m) = &out {
            let given: Vec<String> =
                m.borrow().keys().filter(|k| k.to_lowercase() == "cookie").cloned().collect();
            for k in given {
                if let Some(Value::Str(s)) = m.borrow_mut().shift_remove(&k) {
                    kept.extend(cookie_keep(&s, &names));
                }
            }
        }
        for (_, wire, val) in &sent {
            let pair = cookie_pair(wire, val);
            if !pair.is_empty() {
                kept.push(pair);
            }
        }
        if !kept.is_empty() {
            setp(&out, "cookie", Value::Str(kept.join("; ")));
        }
    }

    out
}

/// Removes the headers of these names, whatever their case.
pub fn drop_headers(headers: &Value, names: &[String]) {
    if let Value::Map(m) = headers {
        let lower: Vec<String> = names.iter().map(|name| name.to_lowercase()).collect();
        let same: Vec<String> =
            m.borrow().keys().filter(|k| lower.contains(&k.to_lowercase())).cloned().collect();
        for k in same {
            m.borrow_mut().shift_remove(&k);
        }
    }
}

/// The control of a direct call, with the headers it passes beside it over the control's own.
pub fn direct_ctrl(fetchargs: &Value) -> Value {
    let copied = |given: Value| {
        let out = Value::empty_map();
        if let Value::Map(m) = given {
            for (k, v) in m.borrow().iter() {
                setp(&out, k, v.clone());
            }
        }
        out
    };
    let ctrl = copied(getp(fetchargs, "ctrl"));
    if let Value::Map(own) = getp(fetchargs, "headers") {
        let headers = copied(getp(&ctrl, "headers"));
        drop_headers(&headers, &own.borrow().keys().cloned().collect::<Vec<String>>());
        for (k, v) in own.borrow().iter() {
            setp(&headers, k, v.clone());
        }
        setp(&ctrl, "headers", headers);
    }
    ctrl
}

/// The lower-case names of the headers a call passes itself.
pub fn own_headers(ctx: &Rc<Context>) -> Vec<String> {
    let mut own: Vec<String> = call_args(ctx, "header")
        .iter()
        .filter(|(_, _, val)| !val.is_noval() && !val.is_null())
        .map(|(_, wire, _)| wire.to_lowercase())
        .collect();
    let call = ctx.ctrl.borrow().borrow().headers.clone();
    if let Value::Map(call) = call {
        for (name, val) in call.borrow().iter() {
            if !val.is_noval() && !val.is_null() {
                own.push(name.to_lowercase());
            }
        }
    }
    own
}

/// The lower-case names of the headers the schemes send a credential in.
pub fn scheme_headers(ctx: &Context, schemes: &[Value], lone: bool) -> Vec<String> {
    let mut names: Vec<Value> = Vec::new();
    for scheme in schemes {
        let auth = getp(scheme, "auth");
        if Some("hmac") == getp(scheme, "kind").as_str() {
            names.push(getp(&getp(scheme, "hmac"), "header"));
        } else if matches!(getp(&auth, "in").as_str(), None | Some("header")) {
            names.push(getp(&auth, "name"));
            if lone {
                names.push(option(ctx, entry("auth.name")));
            }
        }
    }
    names
        .iter()
        .filter_map(|name| name.as_str())
        .filter(|name| !name.is_empty())
        .map(|name| name.to_lowercase())
        .collect()
}

/// Beside a credential of the client's, a caller's header under a scheme's
/// name stays only where the call passes it or its scheme lacks a credential.
pub fn drop_caller_headers(ctx: &Context, headers: &Value, own: &[String], lacking: &[Value]) {
    let schemes = set_schemes(&declared_set(ctx));
    let lone = 1 == schemes.len();
    let kept = scheme_headers(ctx, lacking, lone);
    let mut names = scheme_headers(ctx, &schemes, lone);
    names.extend(scheme_headers(ctx, &first_schemes(ctx), false));
    names.retain(|name| !own.contains(name) && !kept.contains(name));
    drop_headers(headers, &names);
}

// A redirect to another origin drops only the headers the registry knows.
pub fn register_headers(ctx: &Rc<Context>) {
    let schemes = set_schemes(&declared_set(ctx));
    let mut names = scheme_headers(ctx, &schemes, 1 == schemes.len());
    for set in config_sets(ctx) {
        names.extend(scheme_headers(ctx, &set_schemes(&set), false));
    }
    let headers = ctx.spec.borrow().as_ref().map_or(Value::Noval, |spec| spec.borrow().headers.clone());
    if let Value::Map(headers) = headers {
        for (name, val) in headers.borrow().iter() {
            if !val.is_noval() && !val.is_null() && names.contains(&name.to_lowercase()) {
                clean_add(ctx, &vs::stringify(val, None, false));
            }
        }
    }
}

/// The schemes of the API's first set.
pub fn first_schemes(ctx: &Context) -> Vec<Value> {
    config_sets(ctx).first().map(set_schemes).unwrap_or_default()
}

/// A set's schemes, in order.
pub fn set_schemes(set: &Value) -> Vec<Value> {
    match getp(set, "scheme") {
        Value::List(schemes) => schemes.borrow().clone(),
        _ => Vec::new(),
    }
}

fn config_sets(ctx: &Context) -> Vec<Value> {
    match getp(&ctx.config.borrow(), "sets") {
        Value::List(sets) => sets.borrow().clone(),
        _ => Vec::new(),
    }
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
fn cookie_pair(wire: &str, val: &Value) -> String {
    let esc = |v: &Value| vs::esc_url(&Value::Str(vs::stringify(v, None, false)));
    let pairs: Vec<String> = match val {
        Value::List(items) => {
            items.borrow().iter().map(|item| format!("{}={}", wire, esc(item))).collect()
        }
        Value::Map(m) => vs::keysof_vec(val)
            .iter()
            .map(|k| {
                let v = m.borrow().get(k).cloned().unwrap_or(Value::Null);
                format!("{}={}", vs::esc_url(&Value::Str(k.clone())), esc(&v))
            })
            .collect(),
        _ => vec![format!("{}={}", wire, esc(val))],
    };
    pairs.join("; ")
}

// The caller's cookie pieces with the named cookies removed: a cookie is one
// ;-delimited piece, whatever its value holds.
pub fn cookie_keep(header: &str, names: &[String]) -> Vec<String> {
    let mut kept: Vec<String> = Vec::new();
    for piece in header.split(';') {
        let cookie = piece.trim();
        let name = cookie.split('=').next().unwrap_or("").trim();
        if !cookie.is_empty() && !names.iter().any(|n| n == name) {
            kept.push(cookie.to_string());
        }
    }
    kept
}
