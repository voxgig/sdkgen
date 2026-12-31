use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{jo, setp};
use crate::core::result::SdkResult;
use crate::core::spec::Spec;
use crate::utility::param::circular_arg;
use crate::utility::prepare_body::circular_body;
use crate::utility::prepare_headers::{drop_headers, own_names, placed};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub fn make_fetch_def_util(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    let spec = ctx.spec.borrow().clone().ok_or_else(|| {
        ctx.make_error("fetchdef_no_spec", "Expected context spec property to be defined.")
    })?;

    if ctx.result.borrow().is_none() {
        *ctx.result.borrow_mut() =
            Some(Rc::new(RefCell::new(SdkResult::new(&Value::empty_map()))));
    }

    spec.borrow_mut().step = "prepare".to_string();
    circular_arg(ctx)?;
    circular_body(ctx, &spec.borrow().body)?;

    let url = crate::utility::make_url::make_url_util(ctx)?;

    spec.borrow_mut().url = url.clone();
    drop_unused_type(ctx, &spec);

    let fetchdef = Value::empty_map();
    setp(&fetchdef, "url", Value::str(url));
    setp(&fetchdef, "method", Value::str(spec.borrow().method.clone()));
    setp(&fetchdef, "headers", spec.borrow().headers.clone());
    {
        let ctrl = ctx.ctrl.borrow().clone();
        let signal = ctrl.borrow().signal.clone();
        if let Value::Func(_) = signal {
            setp(&fetchdef, "signal", signal);
        }
    }

    // A transport wrapper reads the record itself from ctx.transfer(); the
    // fetch definition names it, as a description.
    if let Some(t) = ctx.transfer() {
        let t = t.borrow();
        setp(&fetchdef, "transfer", jo(vec![
            ("slot", Value::str(t.slot.clone())),
            ("direction", Value::str(t.direction.clone())),
        ]));
        // A file read in core asks for the bytes as stored; the feature asks for itself.
        if "read" == t.direction && t.receive.is_none() {
            let headers = spec.borrow().headers.clone();
            if let Value::Map(m) = &headers {
                let named: Vec<String> =
                    m.borrow().keys().filter(|k| k.eq_ignore_ascii_case("accept-encoding")).cloned().collect();
                for k in named {
                    m.borrow_mut().shift_remove(&k);
                }
                setp(&headers, "accept-encoding", Value::str("identity"));
            }
        }
    }

    // A body that streams stays beside the definition, in ctx.plan, as the
    // closed value union cannot carry a reader: the transport opens it there,
    // and opens it again for another attempt only when it is replayable.
    let plan = ctx.plan.borrow().clone();
    if let Some(plan) = plan {
        if plan.spent() {
            return Err(ctx.make_error(
                "binary_source_spent",
                "A stream source is read once, and this one has been: build a new one to send it again.",
            ));
        }
        let headers = spec.borrow().headers.clone();
        if let Value::Map(m) = &headers {
            let named: Vec<String> =
                m.borrow().keys().filter(|k| k.eq_ignore_ascii_case("content-length")).cloned().collect();
            for k in named {
                m.borrow_mut().shift_remove(&k);
            }
            if let Some(size) = plan.size() {
                setp(&headers, "content-length", Value::str(size.to_string()));
            }
        }
        setp(&fetchdef, "headers", headers);
        setp(&fetchdef, "body", plan.to_value());
        // A fresh body for another attempt, only where every source can be
        // read again. Values hold no reader, so it answers the body read
        // whole, which only a supplied fetch needs.
        if plan.replayable() {
            let weak = Rc::downgrade(ctx);
            let again = plan.clone();
            setp(&fetchdef, "reopen", crate::core::helpers::vfn(move |_| {
                use std::io::Read;
                let ctx = match weak.upgrade() {
                    Some(c) => c,
                    None => return Value::Noval,
                };
                let mut bytes = Vec::new();
                match again.open(&ctx).read_to_end(&mut bytes) {
                    Ok(_) => match String::from_utf8(bytes) {
                        Ok(text) => Value::str(text),
                        Err(e) => crate::utility::media::bytes_value(e.as_bytes()),
                    },
                    Err(_) => Value::Noval,
                }
            }));
        }
        return Ok(fetchdef);
    }

    // A list is a raw or encoded body's bytes, and a text goes as given unless the
    // point declares a JSON body. Any other value is JSON, a number's own text.
    let body = spec.borrow().body.clone();
    if !body.is_noval() {
        let point = ctx.point.borrow();
        let encode = match body {
            Value::Map(_) | Value::Bool(_) | Value::Num(_) => true,
            Value::List(_) => {
                !crate::utility::media::is_raw_request(&point)
                    && !crate::utility::media::is_encoded_request(&point)
            }
            Value::Str(_) => crate::utility::media::is_json_request(&point),
            _ => false,
        };
        if encode {
            let compact = vs::JsonFlags { indent: 0, offset: 0 };
            setp(&fetchdef, "body", Value::str(vs::jsonify(&body, Some(&compact))));
        } else {
            setp(&fetchdef, "body", body);
        }
    }

    Ok(fetchdef)
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
fn drop_unused_type(ctx: &Rc<Context>, spec: &Rc<RefCell<Spec>>) {
    let spec = spec.borrow();
    let bare = ctx.plan.borrow().is_none()
        && spec.body.is_nullish()
        && !["GET", "HEAD"].contains(&spec.method.as_str());
    if bare && !own_names(ctx).contains(&placed("header", "content-type")) {
        drop_headers(&spec.headers, &["content-type".to_string()]);
    }
}
