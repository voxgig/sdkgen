use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{getp, setp};
use crate::utility::voxgigstruct::Value;


pub const GRAPHQL_CONTENT_TYPE: &str = "application/json";

fn as_str(v: &Value) -> String {
    match v {
        Value::Str(s) => s.clone(),
        _ => String::new(),
    }
}

/// What a server calls an error's kind, less its separators, by the SDK's code.
const GRAPHQL_KINDS: [(&str, &[&str]); 4] = [
    ("request_notfound", &["NOTFOUND"]),
    ("request_auth", &["AUTH", "FORBIDDEN", "ACCESSDENIED", "INSUFFICIENTSCOPES"]),
    ("request_ratelimit", &["RATELIMIT", "TOOMANY", "THROTTLED"]),
    ("request_invalid", &["BADUSERINPUT", "VALIDATION", "INVALID"]),
];

/// The SDK's code for a GraphQL error. A server names its kind in
/// `extensions.code`, in `extensions.type` or beside the message in `type`;
/// the first of them that says one listed above decides.
pub fn graphql_error_code(gqlerr: &Value) -> &'static str {
    let ext = getp(gqlerr, "extensions");
    for kind in [getp(&ext, "code"), getp(&ext, "type"), getp(gqlerr, "type")] {
        let said: String = as_str(&kind).chars().filter(char::is_ascii_alphanumeric)
            .map(|c| c.to_ascii_uppercase()).collect();
        let known = GRAPHQL_KINDS.iter().find(|(_, words)| words.iter().any(|word| said.contains(*word)));
        if let Some((code, _)) = known {
            return code;
        }
    }

    "request_graphql"
}

pub fn graphql_body_util(ctx: &Rc<Context>) -> Value {
    let point = ctx.point.borrow().clone();
    let gql = getp(&point, "graphql");

    if !matches!(gql, Value::Map(_)) {
        return Value::Noval;
    }

    // reqmatch/reqdata hold the caller's arguments for THIS call; data/match
    // hold the entity's current state. Which pair depends on whether the op
    // takes match or data input. A named variable falls back to the current
    // state, so updating a loaded entity with just {title} still binds the
    // stored id the mutation requires.
    let op = ctx.op.borrow().clone();
    let (reqsrc, datasrc) = if op.input == "data" {
        (ctx.reqdata.borrow().clone(), ctx.data.borrow().clone())
    } else {
        (ctx.reqmatch.borrow().clone(), ctx.mtch.borrow().clone())
    };
    let reqsrc = match reqsrc {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };
    let datasrc = match datasrc {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };

    let variables = Value::empty_map();

    if let Value::List(varlist) = getp(&gql, "vars") {
        let specs: Vec<Value> = varlist.borrow().iter().cloned().collect();
        let taken: Vec<String> = specs.iter().map(|spec| as_str(&getp(spec, "from"))).collect();

        for spec in specs {
            let name = as_str(&getp(&spec, "name"));
            let from = as_str(&getp(&spec, "from"));

            if from.is_empty() {
                // The input object IS the request body, less the action
                // selector, an SDK-side point discriminator, and each name
                // another variable takes.
                let body = Value::empty_map();
                if let Value::Map(src) = &reqsrc {
                    let entries: Vec<(String, Value)> = src
                        .borrow()
                        .iter()
                        .map(|(k, v)| (k.clone(), v.clone()))
                        .collect();
                    for (k, v) in entries {
                        if "$action" != k && !taken.contains(&k) {
                            setp(&body, &k, v);
                        }
                    }
                }
                setp(&variables, &name, body);
                continue;
            }

            // Only send variables the caller actually supplied: sending an
            // explicit null would clear a field on many APIs.
            let mut val = getp(&reqsrc, &from);
            if val.is_noval() || val.is_null() {
                val = getp(&datasrc, &from);
            }
            if !val.is_noval() && !val.is_null() {
                setp(&variables, &name, val);
            }
        }
    }

    let out = Value::empty_map();
    setp(&out, "query", getp(&gql, "doc"));
    setp(&out, "variables", variables);

    out
}

pub fn graphql_errors_util(ctx: &Rc<Context>) -> bool {
    let point = ctx.point.borrow().clone();

    if as_str(&getp(&point, "kind")) != "graphql" {
        return false;
    }

    let result = match ctx.result.borrow().clone() {
        Some(r) => r,
        None => return false,
    };

    let body = result.borrow().body.clone();
    let errors: Vec<Value> = match getp(&body, "errors") {
        Value::List(l) => l.borrow().iter().cloned().collect(),
        _ => return false,
    };

    if errors.is_empty() {
        return false;
    }

    let first = errors[0].clone();
    let mut msg = as_str(&getp(&first, "message"));
    if msg.is_empty() {
        msg = "graphql error".to_string();
    }
    if 1 < errors.len() {
        msg = format!("{} (+{} more)", msg, errors.len() - 1);
    }

    let err = ctx.make_error(graphql_error_code(&first), &format!("graphql: {}", msg));

    let mut r = result.borrow_mut();
    r.err = Some(err);
    r.ok = false;

    true
}
