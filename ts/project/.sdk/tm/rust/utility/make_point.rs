use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, to_map};
use crate::core::types::OutVal;
use crate::utility::binary::{bytes_refused, lift_sources};
use crate::utility::make_url::placeholders;
use crate::utility::op_key::{op_keys_of, ops_held};
use crate::utility::option::{allow_text, allows, entry, option, path, DERIVED};
use crate::utility::param::{declared_args, handle_arg, list_items, param_alias, param_value};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

// How many path segments a point has.
fn parts_len(point: &Value) -> usize {
    match getp(point, "parts") {
        Value::List(l) => l.borrow().len(),
        _ => 0,
    }
}

fn terminal_param(point: &Value) -> bool {
    match getp(point, "parts") {
        Value::List(l) => {
            let parts = l.borrow();
            match parts.last() {
                Some(Value::Str(s)) => s.starts_with('{'),
                _ => false,
            }
        }
        _ => false,
    }
}

fn own_point(points: &[Value]) -> Value {
    let mut best = points[0].clone();
    for cand in points {
        let cand_term = terminal_param(cand);
        let best_term = terminal_param(&best);
        if cand_term != best_term {
            if cand_term {
                best = cand.clone();
            }
        } else if parts_len(cand) < parts_len(&best) {
            best = cand.clone();
        }
    }
    best
}

// The path parameters of a point that neither the call nor the entity gives a
// value for, looked up as prepare_params_util looks them up.
fn unfilled(ctx: &Rc<Context>, point: &Value) -> Vec<String> {
    let mut missing = Vec::new();
    if let Value::List(pl) = getp(point, "parts") {
        for part in pl.borrow().iter() {
            let text = match part {
                Value::Str(s) => s,
                _ => continue,
            };
            let found = placeholders(text);
            if 1 != found.len() || found[0] != *text {
                continue;
            }
            let name = &text[1..text.len() - 1];
            let val = param_value(ctx, point, name);
            if val.is_noval() || val.is_null() {
                missing.push(name.to_string());
            }
        }
    }
    missing
}

fn path_params(point: &Value) -> Vec<String> {
    match getp(&getp(point, "args"), "params") {
        Value::List(pl) => pl.borrow().iter().filter_map(|pd| get_str(pd, "name")).collect(),
        _ => Vec::new(),
    }
}

fn given(val: &Value) -> bool {
    !val.is_noval() && !val.is_null()
}

// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever param_util would find it, any other key
// in the call's argument, the entity's selector or what a handle's call takes.
fn present(ctx: &Rc<Context>, reqselector: &Value, selector: &Value, point: &Value, key: &str) -> bool {
    if path_params(point).iter().any(|name| name == key) {
        return given(&param_value(ctx, point, key));
    }
    !getp(reqselector, key).is_noval()
        || !getp(selector, key).is_noval()
        || ["query", "header", "cookie"].iter().any(|kind| {
            declared_args(point, kind).iter().any(|arg| {
                get_str(arg, "name").as_deref() == Some(key) && given(&handle_arg(ctx, point, kind, arg))
            })
        })
}

// Whether the call gives what another point asks for beyond all this one does.
fn outdone(ctx: &Rc<Context>, reqselector: &Value, point: &Value) -> bool {
    let given = |name: &Value| {
        matches!(name, Value::Str(key) if present(ctx, reqselector, &Value::Noval, point, key))
    };
    match getp(&getp(point, "select"), "unless") {
        Value::List(others) => others
            .borrow()
            .iter()
            .any(|names| matches!(names, Value::List(names) if names.borrow().iter().all(given))),
        _ => false,
    }
}

// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
fn named(reqselector: &Value, point: &Value) -> usize {
    path_params(point)
        .iter()
        .filter(|name| {
            let akey = param_alias(point, name);
            given(&getp(reqselector, name)) || (!akey.is_empty() && given(&getp(reqselector, &akey)))
        })
        .count()
}

// A call without an action falls back to a point without one, as generation
// does, and only to a route the call can fill.
fn plain_point(
    ctx: &Rc<Context>,
    opname: &str,
    points: &Value,
    held: bool,
) -> Result<Value, ProjectNameError> {
    let plain: Vec<Value> = list_items(points)
        .into_iter()
        .filter(|cand| getp(&to_map(&getp(cand, "select")), "$action").is_noval())
        .collect();
    if plain.is_empty() {
        return Err(ctx.make_error(
            "point_action_required",
            &format!("Operation \"{}\" has only action endpoints; pass $action to choose one.", opname),
        ));
    }
    let fillable: Vec<Value> =
        plain.iter().filter(|cand| held || unfilled(ctx, cand).is_empty()).cloned().collect();
    if fillable.is_empty() {
        return Err(ctx.make_error(
            "point_no_match",
            &format!(
                "Operation \"{}\" has no endpoint whose path parameters are all given (missing: {}).",
                opname,
                unfilled(ctx, &own_point(&plain)).join(", ")
            ),
        ));
    }
    Ok(own_point(&fillable))
}

// Once the point is known, a body of bytes it answers is refused and the
// sources its binary fields carry are lifted out of the data.
pub fn make_point_util(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    let point = select_point(ctx)?;
    bytes_refused(ctx)?;
    lift_sources(ctx)?;
    Ok(point)
}

fn select_point(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    match ctx.out_get("point") {
        // A PrePoint feature hook (e.g. rbac) may short-circuit the
        // operation by storing an error here; surface it before any
        // endpoint resolution or network activity.
        Some(OutVal::Err(err)) => return Err(err),
        Some(OutVal::Val(v)) => {
            if let Value::Map(_) = v {
                *ctx.point.borrow_mut() = v.clone();
                return Ok(v);
            }
        }
        _ => {}
    }

    let op = ctx.op.borrow().clone();

    let allowop = option(ctx, &DERIVED.allowop);
    let allowed = |keys: Vec<String>| keys.iter().any(|key| allows(&allowop, key));
    let barred = ops_held(ctx).into_iter().find(|held| !allowed(op_keys_of(ctx, held)));
    if let Some(barred) = barred {
        let opname = match barred.action {
            Some(action) => format!("{}:{}", barred.op, action),
            None => barred.op,
        };
        let allow_op = allow_text(&option(ctx, entry("allow.op")));
        return Err(ctx.make_error(
            "point_op_allow",
            &format!(
                "Operation \"{}\" not allowed by SDK option {} value: \"{}\"",
                opname, path("allow.op"), allow_op
            ),
        ));
    }

    if 0 == vs::size(&op.points) {
        return Err(ctx.make_error(
            "point_no_points",
            &format!("Operation \"{}\" has no endpoint definitions.", op.name),
        ));
    }

    let (linking, held) = match ctx.transfer() {
        Some(transfer) => (transfer.borrow().linking.clone(), transfer.borrow().held),
        None => (None, false),
    };
    let points = match (linking, &op.points) {
        (Some(linking), Value::List(all)) => {
            Value::list(all.borrow().iter().filter(|point| linking(point)).cloned().collect())
        }
        _ => op.points.clone(),
    };
    let plen = vs::size(&points);

    let (reqselector, selector) = if op.input == "data" {
        (ctx.reqdata.borrow().clone(), ctx.data.borrow().clone())
    } else {
        (ctx.reqmatch.borrow().clone(), ctx.mtch.borrow().clone())
    };

    // A lone point still needs the call's action to agree with its own; the
    // selection below refuses a mismatch either way.
    let lone = vs::get_elem(&points, &Value::Num(0.0), Value::Noval);
    if plen == 1
        && getp(&reqselector, "$action") == getp(&to_map(&getp(&lone, "select")), "$action")
    {
        *ctx.point.borrow_mut() = lone;
    } else {
        // Of the points the call satisfies, the one whose path it names most
        // closely; the first of equals.
        let mut point = Value::Noval;
        let mut best: Option<usize> = None;
        for i in 0..plen {
            let cand = vs::get_elem(&points, &Value::Num(i as f64), Value::Noval);
            let select_def = to_map(&getp(&cand, "select"));
            let mut found = true;

            if !selector.is_noval() && !select_def.is_noval() {
                if let Value::List(el) = getp(&select_def, "exist") {
                    for ek in el.borrow().iter() {
                        if let Value::Str(existkey) = ek {
                            if !present(ctx, &reqselector, &selector, &cand, existkey) {
                                found = false;
                                break;
                            }
                        }
                    }
                }
            }

            if found {
                let req_action = getp(&reqselector, "$action");
                let select_action = getp(&select_def, "$action");
                if req_action != select_action {
                    found = false;
                }
            }

            if found && !outdone(ctx, &reqselector, &cand) {
                let score = named(&reqselector, &cand);
                if best < Some(score) {
                    point = cand;
                    best = Some(score);
                }
            }
        }
        let matched = best.is_some();

        // select.exist can list more than the params needed to pick a point,
        // so nothing matches — fall back to the entity's own route rather
        // than whichever point came last.
        if !matched {
            let unmatched_action = getp(&reqselector, "$action");
            let mut acting = Vec::new();
            for i in 0..plen {
                let cand = vs::get_elem(&points, &Value::Num(i as f64), Value::Noval);
                if !unmatched_action.is_noval()
                    && unmatched_action == getp(&to_map(&getp(&cand, "select")), "$action")
                {
                    acting.push(cand);
                }
            }
            // A link that a record or a token holds needs no request, so no route.
            if !acting.is_empty() && !held {
                let mut missing: Vec<String> = Vec::new();
                for cand in &acting {
                    if let Value::List(el) = getp(&to_map(&getp(cand, "select")), "exist") {
                        for ek in el.borrow().iter() {
                            let key = match ek {
                                Value::Str(s) => s.to_string(),
                                other => vs::stringify(other, None, false),
                            };
                            if !present(ctx, &reqselector, &selector, cand, &key)
                                && !missing.contains(&key)
                            {
                                missing.push(key);
                            }
                        }
                    }
                }
                return Err(ctx.make_error(
                    "point_no_match",
                    &format!(
                        "Operation \"{}\" action \"{}\" has no endpoint whose required fields are all given (missing: {}).",
                        op.name,
                        vs::stringify(&unmatched_action, None, false),
                        missing.join(", ")
                    ),
                ));
            }
            if !unmatched_action.is_noval() && acting.is_empty() {
                return Err(ctx.make_error(
                    "point_action_invalid",
                    &format!(
                        "Operation \"{}\" action \"{}\" is not valid.",
                        op.name,
                        vs::stringify(&unmatched_action, None, false)
                    ),
                ));
            }

            point = match acting.into_iter().next() {
                Some(acting) => acting,
                None => plain_point(ctx, &op.name, &points, held)?,
            };
        }

        let req_action = getp(&reqselector, "$action");
        if !req_action.is_noval() && !point.is_noval() {
            let point_select = to_map(&getp(&point, "select"));
            let point_action = getp(&point_select, "$action");
            if req_action != point_action {
                return Err(ctx.make_error(
                    "point_action_invalid",
                    &format!(
                        "Operation \"{}\" action \"{}\" is not valid.",
                        op.name,
                        vs::stringify(&req_action, None, false)
                    ),
                ));
            }
        }

        *ctx.point.borrow_mut() = point;
    }

    Ok(ctx.point.borrow().clone())
}
