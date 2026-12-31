use std::cell::RefCell;
use std::collections::{BTreeSet, HashMap};
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, setp, to_map};
use crate::core::types::ParamDef;
use crate::utility::make_url::{part_url, placeholders};
use crate::utility::option::{entry, kind_of, option};
use crate::utility::prepare_headers::copied;
use crate::utility::ring::{ring_at, ring_cut};
use crate::utility::voxgigstruct::value::VMap;
use crate::utility::voxgigstruct::Value;

pub fn param_util(ctx: &Rc<Context>, paramdef: &ParamDef) -> Value {
    let point = ctx.point.borrow().clone();
    let spec = ctx.spec.borrow().clone();

    let key = &paramdef.name;
    let akey = param_alias(&point, key);
    if !akey.is_empty()
        && getp(&ctx.reqmatch.borrow().clone(), key).is_noval()
        && getp(&ctx.mtch.borrow().clone(), key).is_noval()
    {
        if let Some(sp) = &spec {
            let alias = sp.borrow().alias.clone();
            setp(&alias, &akey, Value::str(key.clone()));
        }
    }

    param_value(ctx, &point, key)
}

// The name a point gives a parameter in the call, if it renames it.
pub fn param_alias(point: &Value, key: &str) -> String {
    if point.is_noval() {
        return String::new();
    }
    let alias = to_map(&getp(point, "alias"));
    if alias.is_noval() {
        return String::new();
    }
    get_str(&alias, key).unwrap_or_default()
}

// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
pub fn param_value(ctx: &Rc<Context>, point: &Value, key: &str) -> Value {
    let akey = param_alias(point, key);
    let mtch = ctx.mtch.borrow().clone();
    let reqmatch = ctx.reqmatch.borrow().clone();
    let data = ctx.data.borrow().clone();
    let reqdata = ctx.reqdata.borrow().clone();

    let mut val = getp(&reqmatch, key);

    if val.is_noval() {
        val = getp(&mtch, key);
    }

    if val.is_noval() && !akey.is_empty() {
        val = getp(&reqmatch, &akey);
    }

    if val.is_noval() {
        val = getp(&reqdata, key);
    }

    if val.is_noval() {
        val = getp(&data, key);
    }

    if val.is_noval() && !akey.is_empty() {
        val = getp(&reqdata, &akey);
        if val.is_noval() {
            val = getp(&data, &akey);
        }
    }

    if val.is_noval() {
        if let Value::List(pl) = getp(&getp(point, "args"), "params") {
            let found = pl.borrow().iter().find(|pd| get_str(pd, "name").as_deref() == Some(key)).cloned();
            if let Some(pd) = found {
                val = param_default(ctx, key, &get_str(&pd, "orig").unwrap_or_default());
            }
        }
    }

    val
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
pub fn param_default(ctx: &Rc<Context>, name: &str, orig: &str) -> Value {
    let params = option(ctx, entry("params"));

    let mut val = getp(&params, name);

    if val.is_noval() && !orig.is_empty() {
        val = getp(&params, orig);
    }

    val
}

type ModelNames = Rc<HashMap<String, Vec<String>>>;

thread_local! {
    // A model-names table beside the config it came from.
    static MODEL_NAMES: RefCell<Option<(VMap, ModelNames)>> = const { RefCell::new(None) };
}

fn map_values(v: &Value) -> Vec<Value> {
    match v {
        Value::Map(m) => m.borrow().values().cloned().collect(),
        _ => Vec::new(),
    }
}

pub fn list_items(v: &Value) -> Vec<Value> {
    match v {
        Value::List(l) => l.borrow().clone(),
        _ => Vec::new(),
    }
}

// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
fn model_names(config: &Value) -> ModelNames {
    if let Value::Map(cm) = config {
        let known = MODEL_NAMES.with(|memo| match &*memo.borrow() {
            Some((c, names)) if Rc::ptr_eq(c, cm) => Some(names.clone()),
            _ => None,
        });
        if let Some(names) = known {
            return names;
        }
    }

    let mut found: HashMap<String, BTreeSet<String>> = HashMap::new();
    for entity in map_values(&getp(config, "entity")) {
        for op in map_values(&getp(&entity, "op")) {
            for point in list_items(&getp(&op, "points")) {
                for pd in list_items(&getp(&getp(&point, "args"), "params")) {
                    if let (Some(name), Some(orig)) = (get_str(&pd, "name"), get_str(&pd, "orig")) {
                        if !name.is_empty() && !orig.is_empty() {
                            found.entry(orig).or_default().insert(name);
                        }
                    }
                }
            }
        }
    }

    let names: ModelNames =
        Rc::new(found.into_iter().map(|(orig, named)| (orig, named.into_iter().collect())).collect());
    if let Value::Map(cm) = config {
        MODEL_NAMES.with(|memo| *memo.borrow_mut() = Some((cm.clone(), names.clone())));
    }
    names
}

// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
fn direct_default(ctx: &Rc<Context>, name: &str) -> Value {
    let config = ctx.config.borrow().clone();
    for model in model_names(&config).get(name).into_iter().flatten() {
        let val = param_default(ctx, model, "");
        if !val.is_noval() && !val.is_null() {
            return val;
        }
    }
    param_default(ctx, name, "")
}

// A raw request's arguments as the pipeline reads them: its path takes a query
// given as text. An error's text names an argument that holds no names.
pub fn direct_args(given: &Value) -> Result<Value, String> {
    if !matches!(given, Value::Noval | Value::Null | Value::Map(_)) {
        return Err(format!("raw request: takes a map of arguments, got {}", kind_of(given)));
    }
    let args = copied(&ring_cut(given));
    if let Value::Str(text) = getp(&args, "query") {
        let path = with_query(&get_str(&args, "path").unwrap_or_default(), &text);
        setp(&args, "path", Value::str(path));
        setp(&args, "query", Value::Null);
    }
    for name in ["headers", "query", "params"] {
        let val = getp(&args, name);
        if !matches!(val, Value::Noval | Value::Null | Value::Map(_)) {
            return Err(format!("raw request: \"{}\" takes names with their values, got {}", name, kind_of(&val)));
        }
    }
    Ok(args)
}

fn with_query(path: &str, text: &str) -> String {
    let text = text.strip_prefix(['?', '&']).unwrap_or(text);
    if text.is_empty() {
        return path.to_string();
    }
    let (route, query, fragment) = part_url(path);
    let sep = match query {
        "" => "?",
        _ if query.ends_with(['?', '&']) => "",
        _ => "&",
    };
    [route, query, sep, text, fragment].concat()
}

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
pub fn direct_params(ctx: &Rc<Context>, path: &str, params: &Value) -> Value {
    let out = Value::empty_map();
    if let Value::Map(pm) = params {
        for (key, val) in pm.borrow().iter() {
            setp(&out, key, val.clone());
        }
    }

    for placeholder in placeholders(path) {
        let name = &placeholder[1..placeholder.len() - 1];
        let have = getp(&out, name);
        if have.is_noval() || have.is_null() {
            let val = direct_default(ctx, name);
            if !val.is_noval() && !val.is_null() {
                setp(&out, name, val);
            }
        }
    }

    out
}


// One declared argument: its name, the name it travels under, and its value.
pub struct CallArg {
    pub name: String,
    pub wire: String,
    pub val: Value,
    pub held: bool,
}

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. The entity's stored match gives one only to a call through a
// binary handle, which takes none of its own; no stored data gives one.
pub fn call_args(ctx: &Rc<Context>, kind: &str) -> Vec<CallArg> {
    let point = ctx.point.borrow().clone();
    let reqmatch = ctx.reqmatch.borrow().clone();
    let reqdata = ctx.reqdata.borrow().clone();
    let mut out = Vec::new();
    for ad in declared_args(&point, kind) {
        let Some(name) = arg_text(&ad, "name") else {
            continue;
        };
        let wire = arg_text(&ad, "orig").unwrap_or_else(|| name.clone());
        let mut val = getp(&reqmatch, &name);
        if val.is_nullish() {
            val = getp(&reqdata, &name);
        }
        let own = !val.is_nullish();
        if !own {
            val = held_arg(ctx, &point, &ad);
        }
        let held = !own && !val.is_nullish();
        out.push(CallArg { name, wire, val, held });
    }
    out
}

pub fn declared_args(point: &Value, kind: &str) -> Vec<Value> {
    match getp(&getp(point, "args"), kind) {
        Value::List(al) => al.borrow().clone(),
        _ => Vec::new(),
    }
}

fn arg_text(arg: &Value, key: &str) -> Option<String> {
    get_str(arg, key).filter(|text| !text.is_empty())
}

// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
fn held_arg(ctx: &Rc<Context>, point: &Value, arg: &Value) -> Value {
    if ctx.transfer().is_none() {
        return Value::Noval;
    }
    let mtch = ctx.mtch.borrow().clone();
    let val = getp(&mtch, &arg_text(arg, "name").unwrap_or_default());
    let orig = match arg_text(arg, "orig") {
        Some(orig) if val.is_nullish() => orig,
        _ => return val,
    };
    let other = ["params", "query", "header", "cookie"]
        .iter()
        .any(|kind| declared_args(point, kind).iter().any(|one| arg_text(one, "name").as_ref() == Some(&orig)));
    if other {
        return Value::Noval;
    }
    getp(&mtch, &orig)
}

// That or, for a query argument, what the client's params option gives.
pub fn handle_arg(ctx: &Rc<Context>, point: &Value, kind: &str, arg: &Value) -> Value {
    let held = held_arg(ctx, point, arg);
    if held.is_nullish() && "query" == kind && ctx.transfer().is_some() {
        let text = |key: &str| arg_text(arg, key).unwrap_or_default();
        return param_default(ctx, &text("name"), &text("orig"));
    }
    held
}

// The name a call gives an argument: the model's, unless only the other is given.
fn given_name(ctx: &Context, name: &str, other: &str) -> String {
    let given = |key: &&str| {
        !key.is_empty()
            && [&ctx.reqmatch, &ctx.reqdata, &ctx.mtch, &ctx.data]
                .iter()
                .any(|held| !getp(&held.borrow(), key).is_nullish())
    };
    [name, other].into_iter().find(given).unwrap_or(name).to_string()
}

// The model's name for the query argument that travels under this one.
fn query_name(point: &Value, wire: &str) -> String {
    declared_args(point, "query")
        .iter()
        .filter_map(|arg| arg_text(arg, "name").map(|name| (arg_text(arg, "orig").unwrap_or_else(|| name.clone()), name)))
        .find_map(|(sent, name)| (wire == sent).then_some(name))
        .unwrap_or_else(|| wire.to_string())
}

/// An argument of the call that holds itself has no text: it is refused by name.
pub fn circular_arg(ctx: &Rc<Context>) -> Result<(), ProjectNameError> {
    let refuse = |name: &str, at: &str| {
        let dot = if at.is_empty() { "" } else { "." };
        Err(ctx.make_error(
            "request_param_encode",
            &format!("the value of \"{name}{dot}{at}\" has no text (a circular reference)"),
        ))
    };
    let first = |held: &Value| match held {
        Value::Map(map) => map.borrow().iter().find_map(|(key, val)| ring_at(val).map(|at| (key.clone(), at))),
        _ => None,
    };
    let point = ctx.point.borrow().clone();
    let spec = ctx.spec.borrow().clone();

    if let Some(spec) = spec.as_ref().filter(|_| Value::str("graphql") != getp(&point, "kind")) {
        if let Some((key, at)) = first(&spec.borrow().params) {
            return refuse(&given_name(ctx, &key, &param_alias(&point, &key)), &at);
        }
        if let Some((key, at)) = first(&spec.borrow().query) {
            return refuse(&given_name(ctx, &query_name(&point, &key), &key), &at);
        }
    }
    for kind in ["header", "cookie"].iter().filter(|_| ctx.circular) {
        for arg in call_args(ctx, kind) {
            if let Some(at) = ring_at(&arg.val) {
                return refuse(&arg.name, &at);
            }
        }
    }
    let sent = spec.map_or(Value::Noval, |spec| spec.borrow().headers.clone());
    for held in [&ctx.ctrl.borrow().borrow().headers, &sent] {
        if let Some((key, at)) = first(held) {
            return refuse(&key, &at);
        }
    }
    Ok(())
}
