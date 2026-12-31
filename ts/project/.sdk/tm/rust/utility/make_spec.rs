use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, setp};
use crate::core::spec::Spec;
use crate::core::types::OutVal;
use crate::utility::option::{allow_text, allows, entry, option, path, DERIVED};
use crate::utility::origin::server_url;
use crate::utility::param::{circular_arg, list_items};
use crate::utility::prepare_headers::{config_sets, credential_names, placed};
use crate::utility::voxgigstruct::Value;

pub fn make_spec_util(ctx: &Rc<Context>) -> Result<Rc<RefCell<Spec>>, ProjectNameError> {
    match ctx.out_get("spec") {
        // A PreSpec feature hook (e.g. validate) may short-circuit the
        // operation by storing an error here; surface it before the request
        // is built, the same way make_point surfaces out["point"].
        Some(OutVal::Err(err)) => return Err(err),
        Some(OutVal::Spec(sp)) => {
            *ctx.spec.borrow_mut() = Some(sp.clone());
            return Ok(sp);
        }
        _ => {}
    }

    let point = ctx.point.borrow().clone();

    let specmap = Value::empty_map();
    setp(&specmap, "base", spec_base(ctx)?);
    setp(&specmap, "prefix", option(ctx, entry("path.prefix")));
    setp(&specmap, "suffix", option(ctx, entry("path.suffix")));
    setp(&specmap, "parts", getp(&point, "parts"));
    setp(&specmap, "step", Value::str("start"));

    let spec = Rc::new(RefCell::new(Spec::new(&specmap)));
    *ctx.spec.borrow_mut() = Some(spec.clone());

    let method = crate::utility::prepare_method::prepare_method_util(ctx);
    spec.borrow_mut().method = method.clone();

    if !allows(&option(ctx, &DERIVED.allowmethod), &method) {
        let allow_method = allow_text(&option(ctx, entry("allow.method")));
        return Err(ctx.make_error(
            "spec_method_allow",
            &format!(
                "Method \"{}\" not allowed by SDK option {} value: \"{}\"",
                method, path("allow.method"), allow_method
            ),
        ));
    }

    let params = crate::utility::prepare_params::prepare_params_util(ctx);
    spec.borrow_mut().params = params;
    let query = crate::utility::prepare_query::prepare_query_util(ctx);
    spec.borrow_mut().query = query;
    circular_arg(ctx)?;
    let headers = crate::utility::prepare_headers::prepare_headers_util(ctx);

    // A call's accept names one declared response type, and wins over the client's.
    let want = ctx.ctrl.borrow().borrow().accept.clone();
    if let Some(want) = want {
        match crate::utility::media::chosen_media(&point, &want) {
            Some(accept) => {
                for key in crate::utility::voxgigstruct::keysof_vec(&headers) {
                    if "accept" == key.to_lowercase() {
                        crate::utility::voxgigstruct::del_prop(headers.clone(), &Value::str(key));
                    }
                }
                setp(&headers, "accept", Value::str(accept));
            }
            None => {
                let declared = crate::utility::media::declared_media(&point).join(", ");
                return Err(ctx.make_error(
                    "spec_accept_undeclared",
                    &format!(
                        "Accept \"{}\" is not a response type operation \"{}\" declares (declared: {}).",
                        want,
                        ctx.op.borrow().name,
                        if declared.is_empty() { "none" } else { &declared }
                    ),
                ));
            }
        }
    }
    spec.borrow_mut().headers = headers;

    let point = ctx.point.borrow().clone();
    let kind = match getp(&point, "kind") {
        Value::Str(s) => s,
        _ => String::new(),
    };

    if "graphql" == kind {
        let body = crate::utility::graphql::graphql_body_util(ctx);
        spec.borrow_mut().body = body;
        spec.borrow_mut().path = String::new();
        // prepare_query already copied the op's match arguments into the
        // query string. Those same values are bound as operation
        // variables, so leaving them would send /graphql?id=i1.
        spec.borrow_mut().query = Value::empty_map();
        let headers = spec.borrow().headers.clone();
        setp(
            &headers,
            "content-type",
            Value::Str(crate::utility::graphql::GRAPHQL_CONTENT_TYPE.to_string()),
        );
        spec.borrow_mut().headers = headers;
    } else {
        let body = crate::utility::prepare_body::prepare_body_util(ctx)?;
        spec.borrow_mut().body = body;
        let path = crate::utility::prepare_path::prepare_path_util(ctx);
        spec.borrow_mut().path = path;
    }

    {
        let ctrl = ctx.ctrl.borrow().clone();
        let c = ctrl.borrow();
        if c.has_explain() {
            setp(&c.explain, "spec", spec.borrow().to_value());
        }
    }

    // Whatever prepare_auth sets in the query, under whichever name, is a
    // credential, and so is what the caller sends under a scheme's name.
    let query: Vec<(String, Value)> = match &spec.borrow().query {
        Value::Map(qm) => qm.borrow().iter().map(|(k, v)| (k.clone(), v.clone())).collect(),
        _ => Vec::new(),
    };

    let spec = crate::utility::prepare_auth::prepare_auth_util(ctx)?;

    let names = credential_names(ctx, &config_sets(ctx));
    let authquery: Vec<String> = match &spec.borrow().query {
        Value::Map(qm) => qm
            .borrow()
            .iter()
            .filter(|(k, v)| {
                !query.iter().any(|(qk, qv)| qk == *k && qv == *v) || names.contains(&placed("query", k))
            })
            .map(|(k, _)| k.clone())
            .collect(),
        _ => Vec::new(),
    };
    spec.borrow_mut().authquery = authquery;

    *ctx.spec.borrow_mut() = Some(spec.clone());
    Ok(spec)
}

// An operation that declares servers goes to the first, unless the caller
// gave a base; any other goes to the client's base.
fn spec_base(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    let servers = list_items(&getp(&ctx.point.borrow(), "servers"));
    let first = servers.into_iter().next().filter(|server| !server.is_nullish());
    let given = Value::Bool(false) != getp(&option(ctx, &DERIVED.server), "base");
    let server = match first {
        Some(server) if !given => server,
        _ => return Ok(option(ctx, entry("base"))),
    };
    let filled = server_url(ctx, &server);
    if let Some(name) = filled.missing.first() {
        let declared = ["template", "url"]
            .iter()
            .find_map(|key| get_str(&server, key).filter(|text| !text.is_empty()));
        return Err(ctx.make_error(
            "server_var_required",
            &format!(
                "The server variable '{}' is required: operation \"{}\" is sent to {}, which has \
                 no default for it. Pass it in the SDK option {}.",
                name,
                ctx.op.borrow().name,
                declared.unwrap_or_default(),
                path("server.variable")
            ),
        ));
    }
    Ok(Value::str(filled.url))
}
