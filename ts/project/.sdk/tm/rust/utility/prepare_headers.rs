use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{get_str, getp, jo, setp};
use crate::utility::binary::wire_text;
use crate::utility::clean::{clean_add, clean_add_sensitive};
use crate::utility::make_url::{part_url, simple_items};
use crate::utility::media::media_headers;
use crate::utility::option::{declared_set, entry, feature_option, option};
use crate::utility::param::{call_args, CallArg};
use crate::utility::transfer::percent_decode;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub fn prepare_headers_util(ctx: &Rc<Context>) -> Value {
    // A call's own headers replace the client's of the same name, whatever its case.
    let own = match option(ctx, entry("headers")) {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };
    if let Value::Map(call) = &call_headers(ctx) {
        clean_add_sensitive(ctx, &jo(vec![("headers", Value::Map(call.clone()))]));
        for (name, val) in call.borrow().iter() {
            drop_headers(&own, &[name.clone()]);
            if given(val) {
                setp(&own, name, val.clone());
            }
        }
    }
    let out = media_headers(&ctx.point.borrow(), own);

    // A header argument replaces a default of the same name, whatever its case.
    for arg in carried_args(ctx, "header") {
        drop_headers(&out, &[arg.wire.clone()]);
        setp(&out, &arg.wire.to_lowercase(), Value::Str(header_text(&arg.wire, &arg.val)));
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a same-named cookie the caller's headers send.
    let args = carried_args(ctx, "cookie");
    if !args.is_empty() {
        let names: Vec<String> = args
            .iter()
            .flat_map(|arg| match &arg.val {
                Value::Map(_) => vs::keysof_vec(&arg.val)
                    .iter()
                    .map(|k| vs::esc_url(&Value::Str(k.clone())))
                    .collect::<Vec<String>>(),
                _ => vec![arg.wire.clone()],
            })
            .collect();
        let mut cookies = sent_cookies(&out, &names);
        cookies.extend(args.iter().map(|arg| cookie_pair(&arg.wire, &arg.val)).filter(|pair| !pair.is_empty()));
        set_cookies(&out, &cookies);
    }

    // One cookie header goes out, however often the caller spells its name.
    if 1 < entries(&out).iter().filter(|(key, _)| "cookie" == key.to_lowercase()).count() {
        set_cookies(&out, &sent_cookies(&out, &[]));
    }

    out
}

/// A header's value as the text that goes out.
pub fn header_text(name: &str, val: &Value) -> String {
    simple_items(val).join(if name.eq_ignore_ascii_case("cookie") { "; " } else { "," })
}

// A call's own headers, each value as the text that goes out. A null stays,
// since it drops the client's header of its name.
fn call_headers(ctx: &Context) -> Value {
    let headers = ctx.ctrl.borrow().borrow().headers.clone();
    Value::map_of(entries(&headers).into_iter().map(|(name, val)| {
        let sent = if given(&val) { Value::Str(header_text(&name, &val)) } else { val };
        (name, sent)
    }))
}

// An argument that the entity's match holds gives way to the call's own headers.
fn carried_args(ctx: &Rc<Context>, kind: &str) -> Vec<CallArg> {
    let headers = call_headers(ctx);
    let mut own = cookie_names(&sent_cookies(&headers, &[]));
    own.extend(entries(&headers).iter().map(|(name, _)| placed("header", name)));
    call_args(ctx, kind)
        .into_iter()
        .filter(|arg| given(&arg.val) && !(arg.held && own.contains(&placed(kind, &arg.wire))))
        .collect()
}

fn given(val: &Value) -> bool {
    !val.is_noval() && !val.is_null()
}

fn entries(map: &Value) -> Vec<(String, Value)> {
    match map {
        Value::Map(m) => m.borrow().iter().map(|(k, v)| (k.clone(), v.clone())).collect(),
        _ => Vec::new(),
    }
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

/// A map's own copy, and an empty one of any other value.
pub fn copied(map: &Value) -> Value {
    Value::map_of(entries(map))
}

/// The control of a direct call, with the headers it passes beside it over the control's own.
pub fn direct_ctrl(fetchargs: &Value) -> Value {
    let ctrl = copied(&getp(fetchargs, "ctrl"));
    if let Value::Map(own) = getp(fetchargs, "headers") {
        let headers = copied(&getp(&ctrl, "headers"));
        drop_headers(&headers, &own.borrow().keys().cloned().collect::<Vec<String>>());
        for (k, v) in own.borrow().iter() {
            setp(&headers, k, v.clone());
        }
        setp(&ctrl, "headers", headers);
    }
    ctrl
}

/// The cookies these headers send, however the header is spelled, less the named ones.
pub fn sent_cookies(headers: &Value, names: &[String]) -> Vec<String> {
    entries(headers)
        .iter()
        .filter(|(key, _)| "cookie" == key.to_lowercase())
        .flat_map(|(_, val)| cookie_keep(val.as_str().unwrap_or(""), names))
        .collect()
}

pub fn set_cookies(headers: &Value, cookies: &[String]) {
    drop_headers(headers, &["cookie".to_string()]);
    if !cookies.is_empty() {
        setp(headers, "cookie", Value::Str(cookies.join("; ")));
    }
}

/// A name after the place it is sent in. A header's has no case; a cookie's
/// and a query parameter's have one.
pub fn placed(place: &str, name: &str) -> String {
    if "header" == place {
        return format!("{}:{}", place, name.to_lowercase());
    }
    format!("{}:{}", place, name)
}

fn parted(pair: &str) -> (&str, &str) {
    let (name, value) = pair.split_once('=').unwrap_or((pair, ""));
    (name.trim(), value.trim())
}

fn unescaped(text: &str) -> String {
    percent_decode(&text.replace('+', "%2B"))
}

fn path_query(path: &str) -> Vec<(String, String)> {
    let (_, query, _) = part_url(path);
    query
        .trim_start_matches('?')
        .split('&')
        .filter(|pair| !pair.is_empty())
        .map(|pair| parted(pair))
        .map(|(name, value)| (unescaped(name), value.to_string()))
        .collect()
}

fn cookie_names(cookies: &[String]) -> Vec<String> {
    cookies.iter().map(|cookie| placed("cookie", parted(cookie).0)).collect()
}

fn names_in(headers: &Value, query: &Value, path: &str) -> Vec<String> {
    let mut names = cookie_names(&sent_cookies(headers, &[]));
    for (place, bag) in [("header", headers), ("query", query)] {
        names.extend(entries(bag).iter().filter(|(_, val)| given(val)).map(|(name, _)| placed(place, name)));
    }
    names.extend(path_query(path).iter().map(|(name, _)| placed("query", name)));
    names
}

/// The names a call passes itself: in its headers, in the header and cookie
/// arguments its operation declares, in the query of a direct call or of the
/// path, and in the headers that its link states. A query argument gives way to
/// the client's credential: the types name it, so a call may pass a placeholder
/// there.
pub fn own_names(ctx: &Rc<Context>) -> Vec<String> {
    let point = ctx.point.borrow().clone();
    let mut own: Vec<String> = Vec::new();
    for place in ["header", "cookie"] {
        for arg in carried_args(ctx, place) {
            if "cookie" == place {
                own.extend(cookie_names(&cookie_keep(&cookie_pair(&arg.wire, &arg.val), &[])));
            } else {
                own.push(placed(place, &arg.wire));
            }
        }
    }
    let direct = ctx.out_val("direct");
    let path = get_str(&direct, "path").or_else(|| get_str(&point, "orig")).unwrap_or_default();
    own.extend(names_in(&call_headers(ctx), &getp(&direct, "query"), &path));
    own.extend(names_in(&getp(&direct, "headers"), &Value::Noval, ""));
    own
}

pub fn sent_names(ctx: &Context) -> Vec<String> {
    ctx.spec.borrow().as_ref().map_or_else(Vec::new, |spec| {
        let spec = spec.borrow();
        names_in(&spec.headers, &spec.query, &spec.path)
    })
}

pub fn scheme_names(ctx: &Context, schemes: &[Value], lone: bool) -> Vec<String> {
    let mut names: Vec<(String, Value)> = Vec::new();
    for scheme in schemes {
        if Some("hmac") == getp(scheme, "kind").as_str() {
            names.push(("header".to_string(), getp(&getp(scheme, "hmac"), "header")));
            continue;
        }
        let auth = getp(scheme, "auth");
        let place = get_str(&auth, "in").unwrap_or_else(|| "header".to_string());
        if lone {
            names.push((place.clone(), option(ctx, entry("auth.name"))));
        }
        names.push((place, getp(&auth, "name")));
    }
    names
        .iter()
        .filter_map(|(place, name)| name.as_str().filter(|name| !name.is_empty()).map(|name| placed(place, name)))
        .collect()
}

/// The names these sets and the client's own send a credential under.
pub fn credential_names(ctx: &Context, sets: &[Value]) -> Vec<String> {
    let schemes = set_schemes(&declared_set(ctx));
    let mut names = scheme_names(ctx, &schemes, 1 == schemes.len());
    for set in sets {
        names.extend(scheme_names(ctx, &set_schemes(set), false));
    }
    names
}

/// Beside a credential of the client's, what the caller set under a scheme's
/// name stays only where the call passes it or its scheme lacks a credential.
/// Takes the rest out of the headers, and returns the query parameters that go.
pub fn drop_caller(ctx: &Context, headers: &Value, own: &[String], lacking: &[Value]) -> Vec<String> {
    let kept = scheme_names(ctx, lacking, 1 == set_schemes(&declared_set(ctx)).len());
    let sets = config_sets(ctx);
    let mut names = credential_names(ctx, &sets[..sets.len().min(1)]);
    names.retain(|name| !own.contains(name) && !kept.contains(name));
    let sent_in = |place: &str| -> Vec<String> {
        names.iter().filter_map(|name| name.strip_prefix(place)).map(|name| name.to_string()).collect()
    };
    drop_headers(headers, &sent_in("header:"));
    let cookies = sent_cookies(headers, &sent_in("cookie:"));
    if cookies.len() < sent_cookies(headers, &[]).len() {
        set_cookies(headers, &cookies);
    }
    sent_in("query:")
}

fn register_named(ctx: &Rc<Context>, names: &[String], name: String, values: &[Value]) {
    if names.contains(&name) {
        for val in values.iter().filter(|val| given(val)) {
            clean_add(ctx, &wire_text(val));
        }
    }
}

/// A value the caller sends under a scheme's name is a credential: a redirect
/// to another origin and a cleaned copy drop only what the registry knows. A
/// parameter the call does not pass itself may yet give way to what the secrets
/// feature resolves, so that feature registers those it leaves.
pub fn register_caller(ctx: &Rc<Context>, own: &[String]) {
    let Some(spec) = ctx.spec.borrow().clone() else {
        return;
    };
    let names = credential_names(ctx, &config_sets(ctx));
    let spec = spec.borrow();
    for (name, val) in entries(&spec.headers) {
        register_named(ctx, &names, placed("header", &name), &[val]);
    }
    for cookie in sent_cookies(&spec.headers, &[]) {
        let (name, value) = parted(&cookie);
        register_named(ctx, &names, placed("cookie", name), &[Value::str(value), Value::Str(unescaped(value))]);
    }
    let resolves = Value::Bool(true) == feature_option(ctx, "secrets", "active");
    for (name, val) in entries(&spec.query) {
        let name = placed("query", &name);
        if !resolves || own.contains(&name) {
            register_named(ctx, &names, name, &[val]);
        }
    }
    register_query(ctx, &spec.path, &spec.params);
}

/// Registers what the query of a URL or a path carries under a scheme's name.
pub fn register_query(ctx: &Rc<Context>, url: &str, params: &Value) {
    let names = credential_names(ctx, &config_sets(ctx));
    for (name, value) in path_query(url) {
        let name = placed("query", &name);
        match value.strip_prefix('{').and_then(|value| value.strip_suffix('}')) {
            Some(param) => register_named(ctx, &names, name, &[getp(params, param)]),
            None => register_named(ctx, &names, name, &[Value::Str(unescaped(&value)), Value::Str(value)]),
        }
    }
}

/// A set's schemes, in order.
pub fn set_schemes(set: &Value) -> Vec<Value> {
    match getp(set, "scheme") {
        Value::List(schemes) => schemes.borrow().clone(),
        _ => Vec::new(),
    }
}

pub fn config_sets(ctx: &Context) -> Vec<Value> {
    match getp(&ctx.config.borrow(), "sets") {
        Value::List(sets) => sets.borrow().clone(),
        _ => Vec::new(),
    }
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
fn cookie_pair(wire: &str, val: &Value) -> String {
    let esc = |v: &Value| vs::esc_url(&Value::Str(wire_text(v)));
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
fn cookie_keep(header: &str, names: &[String]) -> Vec<String> {
    header
        .split(';')
        .map(|piece| piece.trim())
        .filter(|cookie| !cookie.is_empty() && !names.iter().any(|name| name == parted(cookie).0))
        .map(|cookie| cookie.to_string())
        .collect()
}
