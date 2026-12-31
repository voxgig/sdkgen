
mod common;

use std::cell::RefCell;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use common::*;

use RUSTCRATE::core::helpers::{getp, ja, jo, setp, vfn};
use RUSTCRATE::core::schema::OPTION;
use RUSTCRATE::utility::binary::{item_text, BodyPlan, PlanPart};
use RUSTCRATE::utility::clean::{clean_add_sensitive, clean_util};
use RUSTCRATE::utility::graphql::graphql_error_code;
use RUSTCRATE::utility::media::{body_bytes, is_unread_text};
use RUSTCRATE::utility::option::{feature_option, feature_path, option, path, DERIVED};
use RUSTCRATE::utility::voxgigstruct as vs;
use RUSTCRATE::{
    test_sdk, BaseFeature, Context, CtxSpec, Entity, FeatureRef, FetcherFn, Operation,
    ProjectNameError, ProjectNameSDK, Response, SdkResult, Spec, Utility, Value,
};

// plClient builds a client + isolated utility for pipeline utility tests.
fn pl_client(sdkopts: Value) -> (Rc<ProjectNameSDK>, Rc<Utility>) {
    let client = test_sdk(Value::Noval, at_path(&sdkopts));
    let utility = client.get_utility();
    (client, utility)
}

fn pl_ctx(
    client: &Rc<ProjectNameSDK>,
    utility: &Rc<Utility>,
    ctrl: Option<Value>,
) -> Rc<Context> {
    utility.make_context(
        CtxSpec {
            opname: Some("load".to_string()),
            client: Some(client.clone()),
            utility: Some(utility.clone()),
            ctrl,
            ..Default::default()
        },
        Some(&client.get_root_ctx()),
    )
}

// plEntity: a minimal fake entity for the list-wrap test.
struct PlEntity {
    name: String,
    made: Rc<RefCell<Vec<Value>>>,
}

impl Entity for PlEntity {
    fn get_name(&self) -> String {
        self.name.clone()
    }
    fn make(&self) -> Rc<dyn Entity> {
        Rc::new(PlEntity {
            name: self.name.clone(),
            made: self.made.clone(),
        })
    }
    fn data(&self, args: Option<&Value>) -> Value {
        if let Some(arg) = args {
            if !arg.is_noval() && !arg.is_null() {
                self.made.borrow_mut().push(arg.clone());
                return arg.clone();
            }
        }
        Value::Noval
    }
    // Every operation resolves to the entity; `remove` marks it. The fake
    // has to satisfy the same trait the real entities do.
    fn mark_deleted(&self) {}
    fn deleted(&self) -> bool {
        false
    }
    fn matchv(&self, _args: Option<&Value>) -> Value {
        Value::Noval
    }
}

#[test]
fn pipeline_make_response_guards_missing_spec_response_result() {
    let (client, utility) = pl_client(Value::Noval);

    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = None;
    *ctx.response.borrow_mut() = Some(Rc::new(RefCell::new(Response::new(
        &Value::empty_map(),
    ))));
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(
        &Value::empty_map(),
    ))));
    let err = utility.make_response(&ctx).err();
    assert_eq!(err.map(|e| e.code), Some("response_no_spec".to_string()));

    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.response.borrow_mut() = None;
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(
        &Value::empty_map(),
    ))));
    let err = utility.make_response(&ctx).err();
    assert_eq!(
        err.map(|e| e.code),
        Some("response_no_response".to_string())
    );

    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.response.borrow_mut() = Some(Rc::new(RefCell::new(Response::new(
        &Value::empty_map(),
    ))));
    *ctx.result.borrow_mut() = None;
    let err = utility.make_response(&ctx).err();
    assert_eq!(err.map(|e| e.code), Some("response_no_result".to_string()));
}

#[test]
fn pipeline_make_response_4xx_sets_result_err_and_copies_headers() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.response.borrow_mut() = Some(Rc::new(RefCell::new(Response::new(&fh_response(
        404,
        Value::Noval,
        jo(vec![("x-a", Value::str("1"))]),
    )))));
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(
        &Value::empty_map(),
    ))));
    utility.make_response(&ctx).expect("no error");
    let result = ctx.result.borrow().clone().unwrap();
    assert!(result.borrow().err.is_some(), "expected result.err on 4xx");
    assert_eq!(result.borrow().status, 404);
    assert_eq!(getp(&result.borrow().headers, "x-a"), Value::str("1"));
}

#[test]
fn pipeline_make_response_2xx_parses_body_and_marks_ok() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.response.borrow_mut() = Some(Rc::new(RefCell::new(Response::new(&fh_response(
        200,
        jo(vec![("v", Value::Num(1.0))]),
        Value::Noval,
    )))));
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(
        &Value::empty_map(),
    ))));
    utility.make_response(&ctx).expect("no error");
    let result = ctx.result.borrow().clone().unwrap();
    assert!(result.borrow().ok, "expected ok result");
    assert_eq!(getp(&result.borrow().body, "v"), Value::Num(1.0));
}

#[test]
fn pipeline_make_response_records_to_ctrl_explain() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(
        &client,
        &utility,
        Some(jo(vec![("explain", Value::empty_map())])),
    );
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.response.borrow_mut() = Some(Rc::new(RefCell::new(Response::new(&fh_response(
        200,
        jo(vec![("v", Value::Num(2.0))]),
        Value::Noval,
    )))));
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(
        &Value::empty_map(),
    ))));
    utility.make_response(&ctx).expect("no error");
    let ctrl = ctx.ctrl.borrow().clone();
    let explain = ctrl.borrow().explain.clone();
    assert!(
        !getp(&explain, "result").is_noval(),
        "expected explain.result recorded"
    );
}

#[test]
fn pipeline_make_result_guards_missing_spec_result() {
    let (client, utility) = pl_client(Value::Noval);

    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = None;
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(
        &Value::empty_map(),
    ))));
    let err = utility.make_result(&ctx).err();
    assert_eq!(err.map(|e| e.code), Some("result_no_spec".to_string()));

    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.result.borrow_mut() = None;
    let err = utility.make_result(&ctx).err();
    assert_eq!(err.map(|e| e.code), Some("result_no_result".to_string()));
}

#[test]
fn pipeline_make_result_leaves_the_entities_of_a_list_to_the_operation() {
    let (client, utility) = pl_client(Value::Noval);
    let made: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));

    let ctx = pl_ctx(&client, &utility, None);
    *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
        ("entity", Value::str("x")),
        ("name", Value::str("list")),
    ])));
    let ent: Rc<dyn Entity> = Rc::new(PlEntity {
        name: "x".to_string(),
        made: made.clone(),
    });
    *ctx.entity.borrow_mut() = Some(Rc::downgrade(&ent));
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![(
        "resdata",
        Value::list(vec![
            jo(vec![("a", Value::Num(1.0))]),
            jo(vec![("a", Value::Num(2.0))]),
        ]),
    )])))));

    let result = utility.make_result(&ctx).expect("no error");
    let resdata = result.borrow().resdata.clone();
    assert_eq!(vs::size(&resdata), 2, "expected the 2 records");
    assert_eq!(made.borrow().len(), 0, "expected no data() call");
}

#[test]
fn pipeline_make_result_empty_list_yields_empty_resdata() {
    let (client, utility) = pl_client(Value::Noval);
    let made: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));

    let ctx = pl_ctx(&client, &utility, None);
    *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
        ("entity", Value::str("x")),
        ("name", Value::str("list")),
    ])));
    let ent: Rc<dyn Entity> = Rc::new(PlEntity {
        name: "x".to_string(),
        made,
    });
    *ctx.entity.borrow_mut() = Some(Rc::downgrade(&ent));
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![(
        "step",
        Value::str("s"),
    )])))));
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![(
        "resdata",
        Value::empty_list(),
    )])))));

    let result = utility.make_result(&ctx).expect("no error");
    let resdata = result.borrow().resdata.clone();
    assert!(matches!(resdata, Value::List(_)));
    assert_eq!(vs::size(&resdata), 0);
}

fn req_spec() -> Rc<RefCell<Spec>> {
    Rc::new(RefCell::new(Spec::new(&jo(vec![
        ("base", Value::str("http://h")),
        ("path", Value::str("a")),
        ("method", Value::str("GET")),
        ("headers", Value::empty_map()),
        ("step", Value::str("s")),
    ]))))
}

fn util_with(client: &Rc<ProjectNameSDK>, fetcher: FetcherFn) -> Rc<Utility> {
    let u = client.get_utility();
    *u.fetcher.borrow_mut() = fetcher;
    u
}

#[test]
fn pipeline_make_request_guards_missing_spec() {
    let (client, _) = pl_client(Value::Noval);
    let utility = util_with(
        &client,
        Rc::new(|_c, _u, _f| Ok(fh_response(200, Value::Noval, Value::Noval))),
    );
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = None;
    let err = utility.make_request(&ctx).err();
    assert_eq!(err.map(|e| e.code), Some("request_no_spec".to_string()));
}

#[test]
fn pipeline_make_request_transport_error_carried_on_response() {
    let (client, _) = pl_client(Value::Noval);
    let utility = util_with(
        &client,
        Rc::new(|ctx: &Rc<Context>, _u: &str, _f: &Value| {
            Err(ctx.make_error("boom", "boom"))
        }),
    );
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(req_spec());
    let resp = utility.make_request(&ctx).expect("no error");
    let code = resp.borrow().err.clone().map(|e| e.code);
    assert_eq!(code, Some("boom".to_string()));
}

#[test]
fn pipeline_make_request_nil_transport_result_becomes_response_error() {
    let (client, _) = pl_client(Value::Noval);
    let utility = util_with(&client, Rc::new(|_c, _u, _f| Ok(Value::Noval)));
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(req_spec());
    let resp = utility.make_request(&ctx).expect("no error");
    assert!(
        resp.borrow().err.is_some(),
        "expected response error for nil transport result"
    );
}

#[test]
fn pipeline_make_request_normal_transport_response_wrapped() {
    let (client, _) = pl_client(Value::Noval);
    let utility = util_with(
        &client,
        Rc::new(|_c, _u, _f| {
            Ok(fh_response(
                200,
                jo(vec![("a", Value::Num(1.0))]),
                Value::Noval,
            ))
        }),
    );
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(req_spec());
    let resp = utility.make_request(&ctx).expect("no error");
    assert_eq!(resp.borrow().status, 200);
}

#[test]
fn pipeline_make_request_records_fetchdef_to_ctrl_explain() {
    let (client, _) = pl_client(Value::Noval);
    let utility = util_with(
        &client,
        Rc::new(|_c, _u, _f| Ok(fh_response(200, Value::Noval, Value::Noval))),
    );
    let ctx = pl_ctx(
        &client,
        &utility,
        Some(jo(vec![("explain", Value::empty_map())])),
    );
    *ctx.spec.borrow_mut() = Some(req_spec());
    utility.make_request(&ctx).expect("no error");
    let ctrl = ctx.ctrl.borrow().clone();
    let explain = ctrl.borrow().explain.clone();
    assert!(
        !getp(&explain, "fetchdef").is_noval(),
        "expected explain.fetchdef recorded"
    );
}

// The point is what the generated config holds for an update whose definition
// declares no body.
fn undeclared_body_spec(data: Vec<(&str, Value)>, call: Option<Value>) -> Rc<RefCell<Spec>> {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    let arg = |kind: &str, name: &str, orig: &str| {
        ja(vec![jo(vec![
            ("name", Value::str(name)),
            ("orig", Value::str(orig)),
            ("kind", Value::str(kind)),
        ])])
    };
    let args = jo(vec![
        ("params", arg("param", "id", "id")),
        ("header", arg("header", "trace", "X-Trace")),
        ("query", arg("query", "full", "full")),
        ("path", ja(vec![jo(vec![("name", Value::str("id"))])])),
    ]);
    let transform = jo(vec![("req", Value::str("`reqdata`")), ("res", Value::str("`body`"))]);
    *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
        ("name", Value::str("update")),
        ("input", Value::str("data")),
    ])));
    *ctx.point.borrow_mut() = jo(vec![
        ("method", Value::str("PUT")),
        ("parts", ja(vec![Value::str("thing"), Value::str("{id}"), Value::str("seen")])),
        ("params", ja(vec![Value::str("id")])),
        ("args", args),
        ("transform", transform),
        ("body", jo(vec![("kind", Value::str("none"))])),
    ]);
    *ctx.reqdata.borrow_mut() = jo(data);
    let spec = req_spec();
    spec.borrow_mut().method = "PUT".to_string();
    spec.borrow_mut().headers = own_headers(&call);
    *ctx.spec.borrow_mut() = Some(spec.clone());
    let control = ctx.ctrl.borrow().clone();
    control.borrow_mut().headers = call.unwrap_or(Value::Noval);
    let params = utility.prepare_params(&ctx);
    let body = utility.prepare_body(&ctx).ok().expect("no refusal");
    spec.borrow_mut().params = params;
    spec.borrow_mut().body = body;
    utility.make_fetch_def(&ctx).ok().expect("a fetch definition");
    spec
}

// The call's own headers, or else the client's.
fn own_headers(call: &Option<Value>) -> Value {
    match call {
        Some(given) => vs::clone(given),
        None => jo(vec![("content-type", Value::str("application/json"))]),
    }
}

fn sent_headers(method: &str, body: Value, plan: Option<BodyPlan>, call: Option<Value>) -> Value {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    let spec = req_spec();
    spec.borrow_mut().method = method.to_string();
    spec.borrow_mut().body = body;
    spec.borrow_mut().headers = own_headers(&call);
    *ctx.spec.borrow_mut() = Some(spec);
    *ctx.plan.borrow_mut() = plan.map(Rc::new);
    let control = ctx.ctrl.borrow().clone();
    control.borrow_mut().headers = call.unwrap_or(Value::Noval);
    getp(&utility.make_fetch_def(&ctx).ok().expect("a fetch definition"), "headers")
}

#[test]
fn pipeline_make_fetch_def_a_write_or_a_delete_without_a_body_states_no_content_type() {
    for method in ["POST", "PUT", "PATCH", "DELETE"] {
        assert_eq!(sent_headers(method, Value::Noval, None, None), jo(vec![]), "{method}");
    }
}

#[test]
fn pipeline_make_fetch_def_a_delete_without_a_body_keeps_the_content_type_its_call_passes() {
    let own = || jo(vec![("Content-Type", Value::str("text/plain"))]);
    assert_eq!(sent_headers("DELETE", Value::Noval, None, Some(own())), own());
}

#[test]
fn pipeline_make_fetch_def_a_delete_with_a_body_keeps_that_of_the_client_as_a_get_or_a_head_does() {
    let body = jo(vec![("x", Value::Num(1.0))]);
    assert_eq!(sent_headers("DELETE", body, None, None), own_headers(&None));
    let plan = BodyPlan::new(vec![PlanPart::Bytes(b"x".to_vec())], None);
    let streamed = sent_headers("DELETE", Value::Noval, Some(plan), None);
    assert_eq!(getp(&streamed, "content-type"), Value::str("application/json"));
    assert_eq!(sent_headers("GET", Value::Noval, None, None), own_headers(&None));
    assert_eq!(sent_headers("HEAD", Value::Noval, None, None), own_headers(&None));
}

#[test]
fn pipeline_prepare_body_undeclared_sends_the_arguments_without_one() {
    let data = vec![
        ("id", Value::str("t1")),
        ("trace", Value::str("a1")),
        ("full", Value::Bool(true)),
    ];
    let spec = undeclared_body_spec(data, None);
    assert!(spec.borrow().body.is_noval());
    assert_eq!(spec.borrow().headers, jo(vec![]));
    assert_eq!(spec.borrow().params, jo(vec![("id", Value::str("t1"))]));
}

#[test]
fn pipeline_prepare_body_without_one_the_content_type_a_call_passes_itself_stays() {
    let own = || jo(vec![("Content-Type", Value::str("text/plain"))]);
    let spec = undeclared_body_spec(vec![("id", Value::str("t1"))], Some(own()));
    assert!(spec.borrow().body.is_noval());
    assert_eq!(spec.borrow().headers, own());
}

#[test]
fn pipeline_prepare_body_undeclared_is_sent_for_a_name_beyond_the_arguments() {
    let data = vec![
        ("id", Value::str("t1")),
        ("trace", Value::str("a1")),
        ("note", Value::str("n")),
    ];
    let spec = undeclared_body_spec(data, None);
    assert_eq!(spec.borrow().body, jo(vec![("note", Value::str("n"))]));
    assert_eq!(spec.borrow().headers, jo(vec![("content-type", Value::str("application/json"))]));
}

// With no origin in the base, a path that starts with // names a host.
#[test]
fn pipeline_make_url_followed_link_is_sent_as_written_and_names_no_host() {
    let (client, utility) = pl_client(Value::Noval);
    for (base, path, url) in [
        ("http://h", "/v1//a", "http://h/v1//a"),
        ("http://h", "//other.test/a", "http://h//other.test/a"),
        ("", "//other.test/a", "/other.test/a"),
    ] {
        let ctx = pl_ctx(&client, &utility, None);
        let mut spec = Spec::new(&jo(vec![("base", Value::str(base)), ("path", Value::str(path))]));
        spec.followed = true;
        *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(spec)));
        *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![])))));
        assert_eq!(utility.make_url(&ctx).ok().as_deref(), Some(url));
    }
}

// The parameters follow the query a path holds, and its fragment ends the URL.
#[test]
fn pipeline_make_url_the_parameters_follow_the_query_a_path_holds() {
    let (client, utility) = pl_client(Value::Noval);
    let asked = |path: &str, query: Vec<(&str, Value)>| -> String {
        let ctx = pl_ctx(&client, &utility, None);
        let mut spec = Spec::new(&jo(vec![
            ("base", Value::str("http://h")),
            ("path", Value::str(path)),
            ("params", jo(vec![("id", Value::str("u1"))])),
            ("query", jo(query)),
        ]));
        spec.authquery.push("api_key".to_string());
        *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(spec)));
        let result = Rc::new(RefCell::new(SdkResult::new(&jo(vec![]))));
        *ctx.result.borrow_mut() = Some(result.clone());
        let url = utility.make_url(&ctx).unwrap_or_else(|e| e.code);
        assert!(getp(&result.borrow().resmatch, "api_key").is_noval());
        url
    };
    let size = || vec![("size", Value::Num(5.0))];
    assert_eq!(asked("/x?page=2", vec![]), "http://h/x?page=2");
    assert_eq!(asked("/x?page=2", size()), "http://h/x?page=2&size=5");
    assert_eq!(
        asked("/x?page=2", vec![("api_key", Value::str("KEY01"))]),
        "http://h/x?page=2&api_key=KEY01"
    );
    assert_eq!(asked("/x?page=2#top", size()), "http://h/x?page=2&size=5#top");
    assert_eq!(asked("/x?", size()), "http://h/x?size=5");
    assert_eq!(asked("/x/?next=https://a/b", vec![]), "http://h/x/?next=https://a/b");
    assert_eq!(asked("/x/{id}?user={id}", vec![]), "http://h/x/u1?user=u1");
    assert_eq!(asked("/x?user={name}", vec![]), "url_param_missing");
    let nulls = vec![
        ("m", jo(vec![("a", Value::Num(1.0)), ("b", Value::Null)])),
        ("q", ja(vec![Value::str("a"), Value::Null, Value::str("b")])),
    ];
    assert_eq!(asked("/x", nulls), "http://h/x?a=1&b=&q=a&q=&q=b");
}

#[test]
fn pipeline_make_url_a_list_or_a_map_in_a_path_goes_out_in_the_simple_style_and_an_empty_one_fills_nothing() {
    let (client, utility) = pl_client(Value::Noval);
    let asked = |id: Value| -> String {
        let ctx = pl_ctx(&client, &utility, None);
        *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![
            ("base", Value::str("http://h")),
            ("path", Value::str("/x/{id}")),
            ("params", jo(vec![("id", id)])),
        ])))));
        *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![])))));
        utility.make_url(&ctx).unwrap_or_else(|e| e.code)
    };
    let map = jo(vec![("r", Value::Num(1.0)), ("g", Value::Bool(true)), ("n", Value::Null)]);
    assert_eq!(asked(ja(vec![Value::str("a"), Value::str("b c")])), "http://h/x/a,b%20c");
    assert_eq!(asked(map), "http://h/x/g,true,r,1");
    assert_eq!(asked(Value::str("a,b")), "http://h/x/a%2Cb");
    assert_eq!(asked(ja(vec![])), "url_param_missing");
}

fn pl_json(text: &str) -> Value {
    RUSTCRATE::json_parse(text).expect("a JSON text")
}

// The one argument a point declares, named q.
fn pl_point(kind: &str, more: Vec<(&str, Value)>) -> Value {
    let own = jo(vec![("name", Value::str("q")), ("orig", Value::str("q"))]);
    for (key, val) in more {
        setp(&own, key, val);
    }
    jo(vec![("args", jo(vec![(kind, ja(vec![own]))]))])
}

// The path and the query of a request that sends a value in both.
fn pl_asked(val: &Value, point: Value) -> String {
    pl_url(val, val, point)
}

fn pl_url(id: &Value, val: &Value, point: Value) -> String {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.point.borrow_mut() = point;
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![
        ("base", Value::str("http://h")),
        ("path", Value::str("/x/{id}")),
        ("params", jo(vec![("id", id.clone())])),
        ("query", jo(vec![("q", val.clone())])),
    ])))));
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![])))));
    let url = utility.make_url(&ctx).unwrap_or_else(|e| e.code);
    url.strip_prefix("http://h/x/").unwrap_or(&url).to_string()
}

fn pl_query(val: &Value, style: &str, explode: Value) -> String {
    let point = pl_point("query", vec![("style", Value::str(style)), ("explode", explode)]);
    let sent = pl_url(&Value::Num(1.0), val, point);
    sent.strip_prefix('1').unwrap_or(&sent).trim_start_matches('?').to_string()
}

#[test]
fn pipeline_a_list_or_a_map_inside_another_goes_out_as_its_json_text() {
    let (client, utility) = pl_client(Value::Noval);
    let one = "{\"t\":\"a\\\"b, c\",\"n\":null,\"d\":[1,2.5]}";
    for (val, items, names) in [
        ("{\"a\":{\"b\":1}}", vec!["a", "{\"b\":1}"], vec!["a"]),
        ("[{\"a\":1},2]", vec!["{\"a\":1}", "2"], vec!["q", "q"]),
        ("[[1,2],[3]]", vec!["[1,2]", "[3]"], vec!["q", "q"]),
        ("{\"a\":[1,2]}", vec!["a", "[1,2]"], vec!["a"]),
        ("[[],{}]", vec!["[]", "{}"], vec!["q", "q"]),
        (format!("[{one}]").as_str(), vec![one], vec!["q"]),
    ] {
        let val = pl_json(val);
        let esc = |text: &str| vs::esc_url(&Value::str(text));
        let path: Vec<String> = items.iter().map(|text| esc(text)).collect();
        // The names of a map stand beside its values.
        let texts = &items[items.len() - names.len()..];
        let pairs: Vec<String> = names.iter().zip(texts).map(|(name, text)| format!("{name}={}", esc(text))).collect();
        assert_eq!(pl_asked(&val, Value::Noval), format!("{}?{}", path.join(","), pairs.join("&")));

        let ctx = pl_ctx(&client, &utility, None);
        *ctx.point.borrow_mut() = pl_point("cookie", vec![]);
        *ctx.reqmatch.borrow_mut() = jo(vec![("q", val.clone())]);
        let control = ctx.ctrl.borrow().clone();
        control.borrow_mut().headers = jo(vec![("x-a", val)]);
        let headers = utility.prepare_headers(&ctx);
        assert_eq!(getp(&headers, "x-a").as_str(), Some(items.join(",").as_str()));
        assert_eq!(getp(&headers, "cookie").as_str(), Some(pairs.join("; ").as_str()));
    }
}

#[test]
fn pipeline_a_list_or_a_map_inside_another_goes_out_so_under_each_style_of_a_query() {
    let (one, two) = ("%7B%22b%22%3A1%7D", "%5B1%2C2%5D");
    let names = pl_json("{\"a\":{\"b\":1},\"c\":[1,2]}");
    let items = pl_json("[{\"b\":1},[1,2],3]");
    for (val, style, explode, want) in [
        (&names, "form", Value::Null, format!("a={one}&c={two}")),
        (&names, "form", Value::Bool(false), format!("q=a,{one},c,{two}")),
        (&items, "form", Value::Bool(false), format!("q={one},{two},3")),
        (&items, "spaceDelimited", Value::Bool(false), format!("q={one}%20{two}%203")),
        (&items, "pipeDelimited", Value::Bool(false), format!("q={one}%7C{two}%7C3")),
        (&items, "tabDelimited", Value::Bool(false), format!("q={one}%09{two}%093")),
    ] {
        assert_eq!(pl_query(val, style, explode), want, "{}", style);
    }
}

#[test]
fn pipeline_under_deep_object_a_list_of_plain_values_in_a_map_is_its_items() {
    for (val, want) in [
        ("[500,1000]", "500,1000"),
        ("[\"Brand\",\"a, b\"]", "Brand,a, b"),
        ("[1,null,true]", "1,true"),
        ("null", ""),
    ] {
        let sent = pl_query(&pl_json(&format!("{{\"a\":{val},\"z\":1}}")), "deepObject", Value::Noval);
        assert_eq!(sent, format!("q%5Ba%5D={}&q%5Bz%5D=1", vs::esc_url(&Value::str(want))));
    }
    for none in ["[]", "[null]"] {
        let sent = pl_query(&pl_json(&format!("{{\"a\":{none},\"z\":1}}")), "deepObject", Value::Noval);
        assert_eq!(sent, "q%5Bz%5D=1");
    }
}

// The body that sends one field under deepObject; none where the SDK has no such encoder.
fn pl_body(kind: &str, val: &Value) -> Option<String> {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    let op = jo(vec![("name", Value::str("create")), ("input", Value::str("data"))]);
    *ctx.op.borrow_mut() = Rc::new(Operation::new(&op));
    let field = jo(vec![("name", Value::str("q")), ("style", Value::str("deepObject"))]);
    *ctx.point.borrow_mut() = jo(vec![
        ("transform", jo(vec![("req", Value::str("`reqdata`")), ("res", Value::str("`body`"))])),
        ("body", jo(vec![("kind", Value::str(kind)), ("fields", ja(vec![field]))])),
    ]);
    *ctx.reqdata.borrow_mut() = jo(vec![("q", val.clone())]);
    match utility.prepare_body(&ctx) {
        Ok(Value::Str(text)) => Some(text),
        Ok(bytes) => String::from_utf8(body_bytes(&bytes).expect("a body of bytes")).ok(),
        Err(err) => {
            assert_eq!(err.code, "body_codec_missing");
            None
        }
    }
}

#[test]
fn pipeline_under_deep_object_a_list_or_a_map_goes_out_in_brackets() {
    let escaped = |pairs: &str| -> String {
        let pair = |pair: &str| pair.split('=').map(|text| vs::esc_url(&Value::str(text))).collect::<Vec<_>>().join("=");
        pairs.split('&').map(pair).collect::<Vec<_>>().join("&")
    };
    // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
    for (val, sent, asked) in [
        (r#""x y""#, "q=x y", None),
        (r#"{"b":1,"c d":"x y"}"#, "q[b]=1&q[c d]=x y", None),
        (r#"{"b":{"d":{"e":true},"c":2}}"#, "q[b][d][e]=true&q[b][c]=2", None),
        (r#"["x y",2,false]"#, "q[]=x y&q[]=2&q[]=false", None),
        (r#"[{"b":"p","c":2},{"b":"r"}]"#, "q[0][b]=p&q[0][c]=2&q[1][b]=r", None),
        (r#"[1,{"b":2},"c"]"#, "q[0]=1&q[1][b]=2&q[2]=c", None),
        (r#"[[1,2],[3]]"#, "q[0][]=1&q[0][]=2&q[1][]=3", None),
        (r#"{"b":[1,"x y"]}"#, "q[b][]=1&q[b][]=x y", Some("q[b]=1,x y")),
        (r#"{"b":{"c":[1,2]}}"#, "q[b][c][]=1&q[b][c][]=2", None),
        (r#"{"b":[{"c":1,"d":[2,3]},4]}"#, "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4", None),
        (r#"{"b":[[1],2]}"#, "q[b][0][]=1&q[b][1]=2", None),
        (r#"[null,1]"#, "q[]=1", None),
        (r#"[null,{"b":1,"c":null}]"#, "q[1][b]=1", None),
        (r#"{"b":null,"c":{"d":null},"e":[null]}"#, "", Some("q[b]=")),
        (r#"{}"#, "", None),
        (r#"[]"#, "", None),
        (r#"{"b":{},"c":[],"d":[{}]}"#, "", None),
        (r#"{"b":"","c":[""]}"#, "q[b]=&q[c][]=", Some("q[b]=&q[c]=")),
        (r#"{"b":2.50,"c":[{"d":9007199254740992}]}"#, "q[b]=2.5&q[c][0][d]=9007199254740992", None),
    ] {
        let given = pl_json(val);
        for explode in [Value::Noval, Value::Bool(false)] {
            assert_eq!(pl_query(&given, "deepObject", explode), escaped(asked.unwrap_or(sent)), "{val}");
        }
        if let Some(body) = pl_body("form", &given) {
            assert_eq!(body, escaped(sent).replace("%20", "+"), "{val}");
        }
        if let Some(body) = pl_body("multipart", &given) {
            let edge = body.lines().next().unwrap_or("").trim_end_matches("--").to_string();
            let parts = sent.split_once('=').map_or(Vec::new(), |_| sent.split('&').collect());
            let mut want: String = parts.iter().filter_map(|pair| pair.split_once('=')).map(|(name, text)| {
                format!("{edge}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{text}\r\n")
            }).collect();
            want.push_str(&format!("{edge}--\r\n"));
            assert_eq!(body, want, "{val}");
        }
    }
}

// It would end the program in the JSON writer.
#[test]
fn pipeline_a_list_that_holds_itself_still_goes_out_in_a_url() {
    let ring = ja(vec![Value::Num(1.0)]);
    if let Value::List(list) = &ring {
        list.borrow_mut().push(ring.clone());
    }
    assert!(pl_asked(&ring, Value::Noval).starts_with("1,"));
    assert!(pl_query(&ring, "deepObject", Value::Noval).starts_with("q="));
    assert!(pl_query(&jo(vec![("a", ring.clone())]), "deepObject", Value::Noval).starts_with("q%5Ba%5D="));
    if let Value::List(list) = &ring {
        list.borrow_mut().clear();
    }
}

#[test]
fn pipeline_prepare_headers_a_header_goes_out_as_text_whatever_the_call_gives() {
    let (client, utility) = pl_client(Value::Noval);
    let sent = |call: Value| -> Value {
        let ctx = pl_ctx(&client, &utility, None);
        let tags = jo(vec![
            ("name", Value::str("tags")),
            ("orig", Value::str("X-Tags")),
            ("kind", Value::str("header")),
        ]);
        *ctx.point.borrow_mut() = jo(vec![("args", jo(vec![("header", ja(vec![tags]))]))]);
        *ctx.reqmatch.borrow_mut() = jo(vec![("tags", ja(vec![Value::str("a"), Value::Num(1.0)]))]);
        let control = ctx.ctrl.borrow().clone();
        control.borrow_mut().headers = call;
        utility.prepare_headers(&ctx)
    };
    for (given, text) in [
        (Value::Num(5.0), "5"),
        (Value::Num(2.5), "2.5"),
        (Value::Bool(false), "false"),
        (ja(vec![Value::str("a"), Value::Num(1.0)]), "a,1"),
        (jo(vec![("a", Value::Num(1.0))]), "a,1"),
    ] {
        assert_eq!(getp(&sent(jo(vec![("X-A", given)])), "X-A").as_str(), Some(text));
    }
    let out = sent(jo(vec![("Cookie", ja(vec![Value::str("a=1"), Value::str("b=2")]))]));
    assert_eq!(getp(&out, "Cookie").as_str(), Some("a=1; b=2"));
    assert_eq!(getp(&out, "x-tags").as_str(), Some("a,1"));
}

#[test]
fn pipeline_a_number_goes_out_as_javascript_writes_it() {
    let (client, utility) = pl_client(Value::Noval);
    for (given, text) in [
        (12345678.9, "12345678.9"),
        (0.0005, "0.0005"),
        (0.00005, "0.00005"),
        (0.000001, "0.000001"),
        (0.0000005, "5e-7"),
        (-0.0000000015, "-1.5e-9"),
        (2.98023223876953125e-8, "2.9802322387695312e-8"),
        (1260624424579808.25, "1260624424579808.2"),
        (1767225600.123456, "1767225600.123456"),
        (0.1 + 0.2, "0.30000000000000004"),
        (2.0, "2"),
        (-0.0, "0"),
        (1e20, "100000000000000000000"),
        (123456789012345683968.0, "123456789012345680000"),
        (1e21, "1e+21"),
        (1.5e300, "1.5e+300"),
    ] {
        let num = || Value::Num(given);
        let sent = text.replace('+', "%2B");
        let ctx = pl_ctx(&client, &utility, None);
        *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![
            ("base", Value::str("http://h")),
            ("path", Value::str("/x/{id}")),
            ("params", jo(vec![("id", num())])),
            ("query", jo(vec![("q", ja(vec![num(), Value::Num(1.0)]))])),
        ])))));
        *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![])))));
        let url = utility.make_url(&ctx).unwrap_or_else(|e| e.code);
        assert_eq!(url, format!("http://h/x/{sent}?q={sent}&q=1"));

        let ctx = pl_ctx(&client, &utility, None);
        let sid = jo(vec![
            ("name", Value::str("sid")),
            ("orig", Value::str("sid")),
            ("kind", Value::str("cookie")),
        ]);
        *ctx.point.borrow_mut() = jo(vec![("args", jo(vec![("cookie", ja(vec![sid]))]))]);
        *ctx.reqmatch.borrow_mut() = jo(vec![("sid", num())]);
        let control = ctx.ctrl.borrow().clone();
        control.borrow_mut().headers = jo(vec![("x-a", num())]);
        let headers = utility.prepare_headers(&ctx);
        assert_eq!(getp(&headers, "x-a").as_str(), Some(text));
        assert_eq!(getp(&headers, "cookie").as_str(), Some(format!("sid={sent}").as_str()));
        assert_eq!(item_text(&num()), text);
    }
}

#[test]
fn pipeline_a_number_that_is_a_credential_is_a_secret_in_the_text_it_goes_out_in() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    clean_add_sensitive(&ctx, &jo(vec![("apikey", Value::Num(0.0000005))]));
    assert_eq!(clean_util(&ctx, &Value::str("q=5e-7")).as_str(), Some("q=[redacted]"));
}

#[test]
fn pipeline_done_cleaned_explain_keeps_the_body_size_never_a_sensitive_field() {
    let field = "CANARY-PW-j4k8m2n6p0";
    let (client, _) = pl_client(Value::Noval);
    let sent = Rc::new(RefCell::new(Value::Noval));
    let seen = sent.clone();
    let utility = util_with(
        &client,
        Rc::new(move |_c, _u, f| {
            *seen.borrow_mut() = getp(f, "body");
            Ok(fh_response(200, Value::Noval, Value::Noval))
        }),
    );
    let ctx = pl_ctx(
        &client,
        &utility,
        Some(jo(vec![("explain", Value::empty_map())])),
    );
    let spec = req_spec();
    spec.borrow_mut().method = "POST".to_string();
    spec.borrow_mut().body = jo(vec![
        ("password", Value::str(field)),
        ("title", Value::str("t")),
    ]);
    *ctx.spec.borrow_mut() = Some(spec.clone());
    utility.make_request(&ctx).expect("no error");
    let ctrl = ctx.ctrl.borrow().clone();
    let explain = ctrl.borrow().explain.clone();
    setp(&explain, "spec", spec.borrow().to_value());
    if let Some(res) = ctx.result.borrow().clone() {
        res.borrow_mut().ok = true;
    }
    utility.done(&ctx).expect("no error");
    let Value::Str(text) = sent.borrow().clone() else {
        panic!("the transport was not handed a serialised body");
    };
    assert!(text.contains(field), "the transport was not handed the field");
    let record = format!("{:?}", explain);
    assert!(
        !record.contains(field),
        "the explain record carries the field: {}",
        record
    );
    let fetchdef = getp(&explain, "fetchdef");
    assert!(
        getp(&fetchdef, "body").is_noval(),
        "the explain record keeps the body"
    );
    assert_eq!(getp(&fetchdef, "bodySize"), Value::Num(text.len() as f64));
    assert_eq!(getp(&fetchdef, "method"), Value::str("POST"));
}

#[test]
fn pipeline_done_returns_resdata_on_success() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![
        ("ok", Value::Bool(true)),
        ("resdata", jo(vec![("id", Value::str("i1"))])),
    ])))));
    let out = utility.done(&ctx).expect("no error");
    assert_eq!(getp(&out, "id"), Value::str("i1"));
}

#[test]
fn pipeline_done_errors_when_not_ok() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![(
        "ok",
        Value::Bool(false),
    )])))));
    assert!(
        utility.done(&ctx).is_err(),
        "expected an error when result not ok"
    );
}

#[test]
fn pipeline_make_error_returns_resdata_when_throw_false() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    {
        let ctrl = ctx.ctrl.borrow().clone();
        ctrl.borrow_mut().throw = Some(false);
    }
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![
        ("ok", Value::Bool(false)),
        ("resdata", Value::str("fallback")),
    ])))));
    let out = utility
        .make_error(&ctx, Some(ctx.make_error("test_code", "test message")))
        .expect("expected no error with throw=false");
    assert_eq!(out, Value::str("fallback"));
}

#[test]
fn pipeline_make_error_records_to_ctrl_explain() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(
        &client,
        &utility,
        Some(jo(vec![("explain", Value::empty_map())])),
    );
    {
        let ctrl = ctx.ctrl.borrow().clone();
        ctrl.borrow_mut().throw = Some(false);
    }
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&jo(vec![(
        "ok",
        Value::Bool(false),
    )])))));
    utility
        .make_error(&ctx, Some(ctx.make_error("x", "x")))
        .expect("no error");
    let ctrl = ctx.ctrl.borrow().clone();
    let explain = ctrl.borrow().explain.clone();
    assert!(
        !getp(&explain, "err").is_noval(),
        "expected explain.err recorded"
    );
}

#[test]
fn pipeline_feature_add_appends_by_default() {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    let start = client.features.borrow().len();
    let f: FeatureRef = Rc::new(RefCell::new(BaseFeature::new()));
    utility.feature_add(&ctx, f);
    assert_eq!(client.features.borrow().len(), start + 1);
    let last = client.features.borrow().last().unwrap().borrow().name();
    assert_eq!(last, "base");
}

#[test]
fn pipeline_feature_add_ordering_before_after_replace() {
    fn named(name: &str) -> Rc<RefCell<BaseFeature>> {
        let mut f = BaseFeature::new();
        f.name = name.to_string();
        Rc::new(RefCell::new(f))
    }

    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    client.features.borrow_mut().clear();

    let names = |client: &Rc<ProjectNameSDK>| -> String {
        client
            .features
            .borrow()
            .iter()
            .map(|f| f.borrow().name())
            .collect::<Vec<_>>()
            .join(",")
    };

    utility.feature_add(&ctx, named("a"));
    utility.feature_add(&ctx, named("b"));
    assert_eq!(names(&client), "a,b", "setup");

    let before = named("z1");
    before.borrow_mut().add_opts = Some(jo(vec![("__before__", Value::str("b"))]));
    utility.feature_add(&ctx, before);
    assert_eq!(names(&client), "a,z1,b", "__before__");

    let after = named("z2");
    after.borrow_mut().add_opts = Some(jo(vec![("__after__", Value::str("a"))]));
    utility.feature_add(&ctx, after);
    assert_eq!(names(&client), "a,z2,z1,b", "__after__");

    let repl = named("z3");
    repl.borrow_mut().add_opts = Some(jo(vec![("__replace__", Value::str("z1"))]));
    utility.feature_add(&ctx, repl);
    assert_eq!(names(&client), "a,z2,z3,b", "__replace__");

    // An ordering option naming no existing feature falls back to append.
    let miss = named("z4");
    miss.borrow_mut().add_opts = Some(jo(vec![("__before__", Value::str("missing"))]));
    utility.feature_add(&ctx, miss);
    assert_eq!(names(&client), "a,z2,z3,b,z4", "fallback append");
}

// --- feature order (array form + test-first default) --------------------

// The config declares each feature named here, and the server the options
// name: make_options refuses any other.
fn make_opts_with_feature(utility: &Rc<Utility>, feature: Value) -> Rc<Context> {
    let options = at_path(&jo(vec![("feature", feature)]));
    let server = jo(vec![
        ("name", walk(&options, &path_of("server.name"))),
        ("url", Value::str("https://order.example.test")),
    ]);
    let generated = ["cache", "metrics", "retry", "test"]
        .iter()
        .map(|name| (*name, Value::empty_map()))
        .collect();
    let ctx = utility.make_context(
        CtxSpec {
            utility: Some(utility.clone()),
            options: Some(options),
            config: Some(jo(vec![
                ("options", Value::empty_map()),
                ("servers", ja(vec![server])),
                ("feature", jo(generated)),
            ])),
            ..Default::default()
        },
        None,
    );
    utility.make_options(&ctx).unwrap();
    ctx
}

// Of the active ones, as the constructor reads it: an option filled in names
// its feature too.
fn feature_order_str(ctx: &Context) -> String {
    match option(ctx, &DERIVED.featureorder) {
        Value::List(l) => l
            .borrow()
            .iter()
            .filter_map(|v| match v {
                Value::Str(s) if Value::Bool(true) == feature_option(ctx, s, "active") => Some(s.clone()),
                _ => None,
            })
            .collect::<Vec<_>>()
            .join(","),
        _ => String::new(),
    }
}

#[test]
fn pipeline_feature_order_map_is_test_first() {
    let (_c, utility) = pl_client(Value::Noval);
    let opts = make_opts_with_feature(
        &utility,
        jo(vec![
            ("metrics", jo(vec![("active", Value::Bool(true))])),
            ("test", jo(vec![("active", Value::Bool(true))])),
        ]),
    );
    assert_eq!(feature_order_str(&opts), "test,metrics");
}

#[test]
fn pipeline_feature_order_array_is_explicit() {
    let (_c, utility) = pl_client(Value::Noval);
    let opts = make_opts_with_feature(
        &utility,
        ja(vec![
            jo(vec![("name", Value::str("metrics")), ("active", Value::Bool(true))]),
            jo(vec![("name", Value::str("test")), ("active", Value::Bool(true))]),
        ]),
    );
    assert_eq!(feature_order_str(&opts), "metrics,test");
    // the List is normalized to a map for merge/init, opts preserved.
    assert_eq!(feature_option(&opts, "metrics", "active"), Value::Bool(true));
    assert_eq!(feature_option(&opts, "test", "active"), Value::Bool(true));
}

#[test]
fn pipeline_feature_order_map_no_test_is_sorted() {
    let (_c, utility) = pl_client(Value::Noval);
    let opts = make_opts_with_feature(
        &utility,
        jo(vec![
            ("retry", jo(vec![("active", Value::Bool(true))])),
            ("cache", jo(vec![("active", Value::Bool(true))])),
        ]),
    );
    assert_eq!(feature_order_str(&opts), "cache,retry");
}

fn auth_spec(headers: Value) -> Rc<RefCell<Spec>> {
    let headers = match headers {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };
    Rc::new(RefCell::new(Spec::new(&jo(vec![
        ("headers", headers),
        ("step", Value::str("s")),
    ]))))
}

// The scheme the cases run on: the client's own, the first where its options
// name none, or where it signs, the one keyed pins in its place.
fn pl_scheme() -> Value {
    keyed(&Value::empty_map(), &PLACING).map_or(Value::Noval, |opts| match scheme_of(&opts) {
        Value::Noval => schemes().first().cloned().unwrap_or(Value::Noval),
        scheme => scheme,
    })
}

// The scheme the cases run on decides what goes out: a key or a token as it
// is, HTTP Basic the user and password joined and base64-encoded (RFC 7617).
fn pl_basic() -> bool {
    get_str(&pl_scheme(), "kind").as_deref() == Some("basic")
}

fn pl_sent(key: &str, pass: &str) -> String {
    if pl_basic() {
        base64_encode(format!("{}:{}", key, pass).as_bytes())
    } else {
        key.to_string()
    }
}

// Options giving the first scheme's slots `key` and `pass`, beside these auth options.
fn pl_opts(key: Option<&str>, pass: Option<&str>, auth: Value) -> Value {
    let opts = credential(key.map_or(Value::Noval, Value::str), pass.map_or(Value::Noval, Value::str), None);
    if !auth.is_noval() {
        place(&opts, "auth", auth, false);
    }
    opts
}

fn pl_auth(prefix: &str) -> Value {
    jo(vec![("prefix", Value::str(prefix))])
}

// A first set of several schemes places each where the API declares it, and
// takes no auth.prefix.
fn pl_several() -> bool {
    let several = sets().first().is_some_and(|set| matches!(getp(set, "scheme"), Value::List(l) if 1 < l.borrow().len()));
    if several {
        println!("SKIP prepare_auth: the first set of this SDK sends several schemes, each placed where the API declares it");
    }
    several
}

#[test]
fn pipeline_prepare_auth_guards_missing_spec() {
    if pl_several() {
        return;
    }
    let (client, utility) = pl_client(pl_opts(Some("K"), None, pl_auth("")));
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = None;
    let err = utility.prepare_auth(&ctx).err();
    assert_eq!(err.map(|e| e.code), Some("auth_no_spec".to_string()));
}

// Where this SDK's prepare_auth puts the credential. The API's own scheme
// decides the container and the name, so the cases read them from a probe
// run instead of assuming the authorization header. `pair` is the
// `<scheme>=` lead-in of a cookie credential, which rides the header bag
// under "cookie"; it is empty for a header or query credential.
struct PlCred {
    query: bool,
    name: String,
    value: Value,
    pair: String,
}

// A cookie credential as prepare_auth writes it for the probe key: one
// `<scheme>=K` pair and nothing else.
fn pl_cookie_pair(text: &str) -> bool {
    match text.split_once('=') {
        Some((scheme, key)) => !scheme.is_empty() && !scheme.contains(';') && "K" == key,
        None => false,
    }
}

fn pl_bag(spec: &Rc<RefCell<Spec>>, query: bool) -> Value {
    let spec = spec.borrow();
    if query {
        spec.query.clone()
    } else {
        spec.headers.clone()
    }
}

// Runs prepare_auth once over empty headers and query, and reports which it
// wrote to, and under what name. None is a public API, a legitimate shape.
fn pl_auth_probe(sdkopts: Value) -> Option<PlCred> {
    let (client, utility) = pl_client(sdkopts);
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.spec.borrow_mut() = Some(auth_spec(Value::Noval));
    if utility.prepare_auth(&ctx).is_err() {
        return None;
    }
    let spec = ctx.spec.borrow().clone().unwrap();
    for query in [false, true] {
        let bag = pl_bag(&spec, query);
        let first = vs::keysof_vec(&bag).into_iter().next()
            .map(|k| { let v = vs::lookup(&bag, &vs::Value::str(k.clone())); (k, v) });
        if let Some((name, value)) = first {
            let mut pair = String::new();
            if let Some(text) = value.as_str() {
                if !query && "cookie" == name && pl_cookie_pair(text) {
                    pair = text[..text.len() - 1].to_string();
                }
            }
            return Some(PlCred { query, name, value, pair });
        }
    }
    None
}

// A client that signs leaves the credential to the hmac feature, so these
// cases run on the scheme keyed pins, and skip where the API declares none.
fn pl_auth_keyed() -> bool {
    if pl_several() {
        return false;
    }
    let found = keyed(&Value::empty_map(), &PLACING).is_some();
    if !found {
        println!("SKIP prepare_auth: {}", UNKEYED);
    }
    found
}

fn pl_auth_credential() -> Option<PlCred> {
    pl_auth_probe(keyed(&pl_opts(Some("K"), None, pl_auth("Bearer")), &PLACING)?)
}

// Every credential this SDK could place: each slot its scheme binds set, so
// something lands unless the API is public.
fn pl_auth_any_credential() -> Option<PlCred> {
    pl_auth_probe(keyed(&pl_opts(Some("K"), Some("S"), pl_auth("Bearer")), &PLACING)?)
}

// Runs prepare_auth over a fresh spec, seeding the credential's slot first
// when there is a seed, and returns what is left there.
fn pl_auth_placed(sdkopts: Value, seed: Option<&str>) -> Option<Value> {
    let cred = pl_auth_credential()?;
    let (client, utility) = pl_client(keyed(&sdkopts, &PLACING)?);
    let ctx = pl_ctx(&client, &utility, None);
    let spec = auth_spec(Value::Noval);
    if let Some(seed) = seed {
        // cred.pair keeps a cookie seed from reading as a stranger's cookie.
        setp(&pl_bag(&spec, cred.query), &cred.name, Value::str(format!("{}{}", cred.pair, seed)));
    }
    *ctx.spec.borrow_mut() = Some(spec.clone());
    utility.prepare_auth(&ctx).expect("no error");
    let value = getp(&pl_bag(&spec, cred.query), &cred.name);
    if value.is_noval() {
        None
    } else {
        Some(value)
    }
}

// Without this the cases below cannot fail for an SDK whose credential the
// probe misses: every one of them takes the public-API path instead.
#[test]
fn pipeline_prepare_auth_probe_finds_the_credential_this_sdk_places() {
    if !pl_auth_keyed() {
        return;
    }
    assert_eq!(
        pl_auth_credential().is_none(),
        pl_auth_any_credential().is_none(),
        "the probe missed a credential this SDK places"
    );
    // A static scheme that does not sign places a credential, so the probe finds one.
    let placing = get_str(&pl_scheme(), "kind").is_some_and(|kind| PLACING.contains(&kind.as_str()));
    assert!(
        !placing || pl_auth_credential().is_some(),
        "the probe found no credential, where the scheme the cases run on places one"
    );
}

#[test]
fn pipeline_prepare_auth_credential_placed_where_this_api_puts_it() {
    if !pl_auth_keyed() {
        return;
    }
    let Some(cred) = pl_auth_credential() else {
        // A public API places nothing, and that is the whole assertion.
        let placed = pl_auth_placed(pl_opts(Some("K"), None, pl_auth("Bearer")), None);
        assert!(placed.is_none(), "expected no credential placed");
        return;
    };
    if !cred.pair.is_empty() {
        // A cookie credential is a `<scheme>=<key>` pair, with no room for a prefix.
        assert!(
            cred.value.as_str().map(pl_cookie_pair).unwrap_or(false),
            "expected a cookie pair, got {:?}",
            cred.value
        );
        return;
    }
    // A header credential is prefix-joined; a query credential is the raw key.
    let want = if cred.query { "K".to_string() } else { format!("Bearer {}", pl_sent("K", "")) };
    assert_eq!(cred.value, Value::str(want), "the credential under {:?}", cred.name);
}

#[test]
fn pipeline_prepare_auth_raw_credential_empty_prefix_as_is() {
    if !pl_auth_keyed() {
        return;
    }
    let placed = pl_auth_placed(pl_opts(Some("K"), None, pl_auth("")), None);
    match pl_auth_credential() {
        Some(cred) => assert_eq!(placed, Some(Value::str(format!("{}{}", cred.pair, pl_sent("K", ""))))),
        None => assert!(placed.is_none(), "expected no credential placed"),
    }
}

// Where no credential is placed, what holds the scheme's name is the caller's and goes out.
fn pl_auth_left() -> Option<Value> {
    pl_auth_credential().map(|cred| Value::str(format!("{}stale", cred.pair)))
}

#[test]
fn pipeline_prepare_auth_empty_credential_places_none() {
    if !pl_auth_keyed() {
        return;
    }
    let placed = pl_auth_placed(pl_opts(Some(""), None, pl_auth("Bearer")), Some("stale"));
    assert_eq!(placed, pl_auth_left());
}

#[test]
fn pipeline_prepare_auth_switched_off_places_no_credential() {
    if !pl_auth_keyed() {
        return;
    }
    let off = jo(vec![("active", Value::Bool(false))]);
    let placed = pl_auth_placed(pl_opts(Some("K"), None, off), Some("stale"));
    assert_eq!(placed, pl_auth_left());
}

#[test]
fn pipeline_prepare_auth_missing_credential_places_none() {
    if !pl_auth_keyed() {
        return;
    }
    let sdkopts = pl_opts(None, None, pl_auth("Bearer"));
    let (client, _) = pl_client(keyed(&sdkopts, &PLACING).unwrap_or(Value::Noval));
    let options = client.options();
    let held = slot_ids(&pl_scheme()).into_iter()
        .any(|id| matches!(walk(&options, &path_of(&id)), Value::Str(v) if !v.is_empty()));
    if held {
        eprintln!("skip: this SDK's config sets a credential");
        return;
    }
    let placed = pl_auth_placed(sdkopts, Some("stale"));
    assert_eq!(placed, pl_auth_left());
}

// A header's name has no case, the header that holds the cookies included; a
// cookie's and a query parameter's name has one. A query argument gives way.
#[test]
fn pipeline_prepare_auth_credential_replaces_the_callers_and_what_a_call_passes_stays() {
    if !pl_auth_keyed() {
        return;
    }
    let Some(cred) = pl_auth_credential() else {
        return;
    };
    let name = if cred.pair.is_empty() { cred.name.as_str() } else { &cred.pair[..cred.pair.len() - 1] };
    let upper = if name == name.to_uppercase() { name.to_lowercase() } else { name.to_uppercase() };
    let text = |value: String| Value::Str(value);
    let (place, seeded, wanted) = if cred.query {
        let bag = |own: &str| jo(vec![("other", Value::str("1")), (&upper, Value::str("2")), (name, Value::str(own))]);
        ("query", bag("stale"), bag("K"))
    } else if cred.pair.is_empty() {
        let bag = |key: &str, own: String| jo(vec![("x-other", Value::str("1")), (key, text(own))]);
        ("header", bag(&upper, "stale".to_string()), bag(name, pl_sent("K", "")))
    } else {
        let bag = |key: &str, own: &str| jo(vec![(key, text(format!("other=1; {}=2; {}{}", upper, cred.pair, own)))]);
        ("cookie", bag("Cookie", "stale"), bag("cookie", "K"))
    };
    let passed = vs::clone(if cred.query { &wanted } else { &seeded });
    for (given, want) in [(Value::empty_map(), wanted), (jo(vec![("own", Value::str("stale"))]), passed)] {
        let sdkopts = keyed(&pl_opts(Some("K"), None, pl_auth("")), &PLACING).unwrap_or(Value::Noval);
        let (client, utility) = pl_client(sdkopts);
        let ctx = pl_ctx(&client, &utility, None);
        let spec = auth_spec(Value::Noval);
        if cred.query {
            spec.borrow_mut().query = vs::clone(&seeded);
        } else {
            spec.borrow_mut().headers = vs::clone(&seeded);
        }
        *ctx.spec.borrow_mut() = Some(spec.clone());
        let arg = jo(vec![("name", Value::str("own")), ("orig", Value::str(name))]);
        *ctx.point.borrow_mut() = jo(vec![("args", jo(vec![(place, ja(vec![arg]))]))]);
        *ctx.reqmatch.borrow_mut() = given;
        utility.prepare_auth(&ctx).expect("no error");
        assert_eq!(pl_bag(&spec, cred.query), want);
    }
}

// HTTP Basic joins the user with a password, which may be empty (RFC 7617).
#[test]
fn pipeline_prepare_auth_basic_sends_the_user_with_a_blank_password() {
    if !pl_auth_keyed() {
        return;
    }
    let found = pl_auth_credential();
    assert!(
        !pl_basic() || found.is_some(),
        "the scheme the cases run on is HTTP Basic, and the probe found no credential"
    );
    let cred = match found {
        Some(cred) if pl_basic() && !cred.query && cred.pair.is_empty() => cred,
        _ => {
            println!("SKIP HTTP Basic: the scheme the cases run on is not HTTP Basic in a header");
            return;
        }
    };
    let basic = || jo(vec![("prefix", Value::str("Basic"))]);
    let encoded = |text: &str| Some(Value::str(format!("Basic {}", base64_encode(text.as_bytes()))));
    assert_eq!(pl_auth_placed(pl_opts(Some("K"), Some("S"), basic()), None), encoded("K:S"), "{}", cred.name);
    assert_eq!(pl_auth_placed(pl_opts(Some("K"), None, basic()), None), encoded("K:"));
    assert_eq!(pl_auth_placed(pl_opts(Some("K"), Some(""), basic()), None), encoded("K:"));
    assert_eq!(pl_auth_placed(pl_opts(Some(""), Some("S"), basic()), Some("stale")), pl_auth_left());
}

// (get_str used by the auth guards above)
use RUSTCRATE::core::helpers::get_str;
use RUSTCRATE::utility::clean::base64_encode;
use RUSTCRATE::utility::option::walk;

#[test]
fn pipeline_make_point_allow_entry_may_name_an_action() {
    let (client, utility) = pl_client(Value::Noval);
    let exist = || jo(vec![("exist", ja(vec![Value::str("id")]))]);
    let plain = jo(vec![
        ("method", Value::str("GET")),
        ("parts", ja(vec![Value::str("episode"), Value::str("{id}")])),
        ("select", exist()),
    ]);
    let audio_select = exist();
    setp(&audio_select, "$action", Value::str("audio"));
    let audio = jo(vec![
        ("method", Value::str("GET")),
        (
            "parts",
            ja(vec![Value::str("episode"), Value::str("{id}"), Value::str("audio")]),
        ),
        ("select", audio_select),
    ]);
    let point = |allow: &str, reqmatch: Value| -> Result<Value, String> {
        // A context built by hand reads its own options, not its client's table.
        let ctx = utility.make_context(
            CtxSpec {
                opname: Some("load".to_string()),
                client: Some(client.clone()),
                utility: Some(utility.clone()),
                options: Some(at_path(&jo(vec![(
                    "allow",
                    jo(vec![("op", ja(vec![Value::str(allow.to_string())]))]),
                )]))),
                ..Default::default()
            },
            None,
        );
        *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
            ("entity", Value::str("episode")),
            ("name", Value::str("load")),
            ("input", Value::str("match")),
            ("points", ja(vec![plain.clone(), audio.clone()])),
        ])));
        *ctx.reqmatch.borrow_mut() = reqmatch;
        *ctx.mtch.borrow_mut() = Value::empty_map();
        utility.make_point(&ctx).map_err(|e| e.code)
    };
    let a = || jo(vec![("$action", Value::str("audio")), ("id", Value::str("e1"))]);
    let r = || jo(vec![("id", Value::str("e1"))]);
    let denied = Err("point_op_allow".to_string());
    assert_eq!(point("episode.load:audio", a()), Ok(audio.clone()));
    assert_eq!(point("episode.load:audio", r()), denied);
    assert_eq!(point("Episode.Load:AUDIO", a()), Ok(audio.clone()));
    assert_eq!(point("episode.load:video", a()), denied);
    assert_eq!(point("episode.load", a()), Ok(audio.clone()));
    assert_eq!(point("load", a()), Ok(audio.clone()));
    assert_eq!(point("load", r()), Ok(plain.clone()));
    assert_eq!(point("list", r()), denied);
}

// An allow list names whole operations and methods, in any case: an entry is
// never split, and never matches part of a name.
#[test]
fn pipeline_allow_lists_name_whole_operations_and_methods() {
    let (client, utility) = pl_client(Value::Noval);
    let names = |list: &[&str]| ja(list.iter().map(|name| Value::str(*name)).collect());
    let single = jo(vec![("method", Value::str("GET")), ("parts", ja(vec![Value::str("a")]))]);
    let point = |ops: &[&str]| -> Result<Value, String> {
        let ctx = utility.make_context(
            CtxSpec {
                opname: Some("load".to_string()),
                client: Some(client.clone()),
                utility: Some(utility.clone()),
                options: Some(at_path(&jo(vec![("allow", jo(vec![("op", names(ops))]))]))),
                ..Default::default()
            },
            None,
        );
        *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
            ("name", Value::str("load")),
            ("points", ja(vec![single.clone()])),
        ])));
        utility.make_point(&ctx).map_err(|e| e.code)
    };
    let denied = Err("point_op_allow".to_string());
    assert_eq!(point(&["reload", "unload"]), denied);
    assert_eq!(point(&["load,list"]), denied);
    assert_eq!(point(&["list", " LOAD"]), Ok(single.clone()));

    let ctx = utility.make_context(
        CtxSpec {
            opname: Some("update".to_string()),
            client: Some(client.clone()),
            utility: Some(utility.clone()),
            options: Some(at_path(&jo(vec![
                ("allow", jo(vec![("method", names(&["GET", "PUT"]))])),
                ("base", Value::str("http://x")),
            ]))),
            ..Default::default()
        },
        None,
    );
    *ctx.point.borrow_mut() = jo(vec![("method", Value::str("pu")), ("parts", ja(vec![Value::str("a")]))]);
    assert_eq!(utility.make_spec(&ctx).err().map(|e| e.code), Some("spec_method_allow".to_string()));
}

// A transport may answer with its json alone, as one that parses by itself does.
fn pl_answer(more: &Value, cached: bool) -> (Vec<Value>, usize) {
    let calls = Rc::new(RefCell::new(0));
    let (seen, more) = (calls.clone(), more.clone());
    let fetch = vfn(move |_| {
        let seen = seen.clone();
        let res = jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", Value::empty_map()),
            ("json", vfn(move |_| {
                *seen.borrow_mut() += 1;
                jo(vec![("id", Value::str("mock01"))])
            })),
        ]);
        if let Value::Map(m) = &more {
            for (k, v) in m.borrow().iter() {
                setp(&res, k, v.clone());
            }
        }
        res
    });
    // A project may start retry or the cache for every client.
    let feature = jo(vec![
        ("retry", jo(vec![("active", Value::Bool(false))])),
        ("cache", jo(vec![("active", Value::Bool(cached)), ("ttl", Value::Num(10000.0))])),
    ]);
    let off = jo(vec![("active", Value::Bool(false))]);
    let opts = jo(vec![
        ("base", Value::str("http://h")),
        ("auth", off),
        ("feature", feature),
        ("system", jo(vec![("fetch", fetch)])),
    ]);
    let client = ProjectNameSDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
    let utility = client.get_utility();
    let mut out = vec![];
    for _ in 0..2 {
        let ctx = pl_ctx(&client, &utility, None);
        *ctx.spec.borrow_mut() = Some(req_spec());
        utility.make_request(&ctx).unwrap_or_else(|err| panic!("no request: {}", err.msg));
        utility.make_response(&ctx).unwrap_or_else(|err| panic!("no response: {}", err.msg));
        let result = ctx.result.borrow().clone().expect("a result");
        let result = result.borrow();
        out.push(ja(vec![Value::Bool(result.ok), result.body.clone(), Value::str(fh_err_code(&result.err))]));
        let res = client.direct(jo(vec![("path", Value::str("b"))])).unwrap_or_else(|err| panic!("{}", err.msg));
        out.push(ja(vec![getp(&res, "ok"), getp(&res, "data"), Value::str("")]));
    }
    let calls = *calls.borrow();
    (out, calls)
}

#[test]
fn pipeline_answer_is_read_by_its_json_unless_it_says_it_has_no_body() {
    let record = || jo(vec![("id", Value::str("mock01"))]);
    // What an operation and a raw request make of an answer, and the calls of
    // its json in two of each, without the cache and with it.
    for (name, more, ok, body, code, calls, cached) in [
        ("names no body", jo(vec![]), true, record(), "", 4, 2),
        ("a null body", jo(vec![("body", Value::Null)]), true, Value::Noval, "", 0, 0),
        ("a 204", jo(vec![("status", Value::Num(204.0))]), true, Value::Noval, "", 0, 0),
        ("no length", jo(vec![("headers", jo(vec![("Content-Length", Value::str("0"))]))]),
            true, Value::Noval, "", 0, 0),
        ("an HTTP failure", jo(vec![("status", Value::Num(500.0))]), false, record(), "request_status", 4, 4),
    ] {
        let operation = ja(vec![Value::Bool(ok), body.clone(), Value::str(code)]);
        let direct = ja(vec![Value::Bool(ok), body.clone(), Value::str("")]);
        let want = vec![operation.clone(), direct.clone(), operation, direct];
        assert_eq!(pl_answer(&more, false), (want.clone(), calls), "{}", name);
        if fh_has_feature("cache") {
            assert_eq!(pl_answer(&more, true), (want, cached), "{}, through the cache", name);
        }
    }
}

// --- a transform that is one path ---

fn pl_record() -> Value {
    jo(vec![
        ("id", Value::str("item0")),
        ("b", ja(vec![Value::Num(1.0), jo(vec![("x", Value::Null)])])),
        ("a", Value::Num(2.5)),
    ])
}

fn pl_change(record: &Value) {
    setp(record, "id", Value::str("changed"));
    if let Value::List(list) = getp(record, "b") {
        setp(&list.borrow()[1], "x", Value::str("changed"));
    }
}

// A result of this body, shaped by a response transform of `res`.
fn pl_shaped(res: Value, body: Value) -> Rc<Context> {
    let (client, utility) = pl_client(Value::Noval);
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.point.borrow_mut() = jo(vec![("transform", jo(vec![("res", res)]))]);
    *ctx.spec.borrow_mut() = Some(req_spec());
    let result = jo(vec![("ok", Value::Bool(true)), ("body", body)]);
    *ctx.result.borrow_mut() = Some(Rc::new(RefCell::new(SdkResult::new(&result))));
    utility.make_result(&ctx).expect("a result");
    ctx
}

#[test]
fn pipeline_one_path_the_record_is_the_value_at_that_path_itself() {
    let record = pl_record();
    let ctx = pl_shaped(Value::str("`body.items`"), jo(vec![("items", record.clone())]));
    match (&record, &record_of(&ctx)) {
        (Value::Map(at), Value::Map(held)) => assert!(Rc::ptr_eq(at, held), "the record was copied"),
        (_, held) => panic!("no record: {:?}", held),
    }
}

#[test]
fn pipeline_one_path_that_leads_nowhere_gives_nothing_and_a_map_is_shaped() {
    let shape = jo(vec![("id", Value::str("`body.items.id`")), ("none", Value::str("`body.nope`"))]);
    for (res, want) in [
        (Value::str("`body.nope`"), Value::Noval),
        (Value::str("`body.items.b.1.x`"), Value::Noval),
        (Value::str("`body.items.id`"), Value::str("item0")),
        (shape, jo(vec![("id", Value::str("item0"))])),
    ] {
        let ctx = pl_shaped(res.clone(), jo(vec![("items", pl_record())]));
        assert_eq!(want, record_of(&ctx), "{:?}", res);
    }
}

#[test]
fn pipeline_one_path_a_body_is_a_copy_of_the_callers_data() {
    let (client, utility) = pl_client(Value::Noval);
    let data = pl_record();
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.point.borrow_mut() = jo(vec![("transform", jo(vec![("req", Value::str("`reqdata`"))]))]);
    *ctx.reqdata.borrow_mut() = data.clone();
    let body = utility.transform_request(&ctx);
    assert_eq!(pl_record(), body);
    pl_change(&body);
    assert_eq!(pl_record(), data, "a change to the body reached the data of the caller");
}

// --- a value that holds itself ---

#[test]
fn pipeline_a_value_that_holds_itself_a_raw_request_that_would_send_it_is_refused_by_name() {
    let sent = Rc::new(RefCell::new(0));
    let seen = sent.clone();
    let fetch = vfn(move |_| {
        *seen.borrow_mut() += 1;
        fh_response(200, Value::Noval, Value::Noval)
    });
    let client = live(vec![("system", jo(vec![("fetch", fetch)]))]);
    let told = |res: Result<Value, ProjectNameError>| {
        let err = getp(&res.unwrap_or_else(|err| panic!("no envelope: {}", err.msg)), "err");
        err.as_str().map(String::from).unwrap_or_else(|| panic!("no error: {:?}", err))
    };
    let refused = |more: Vec<(&str, Value)>, code: &str, said: String| {
        let args = || {
            let args = jo(vec![("path", Value::str("x"))]);
            more.iter().for_each(|(key, val)| setp(&args, key, val.clone()));
            args
        };
        let err = client.prepare(args()).err().unwrap_or_else(|| panic!("no error: {}", said));
        assert_eq!((code, &said), (err.code.as_str(), &err.msg), "prepare");
        assert_eq!(said, told(client.direct(args())), "direct");
    };
    let held = || jo(vec![("h", ring_value())]);
    let arg = "request_param_encode";
    refused(vec![("method", Value::str("POST")), ("body", ring_value())], "request_body_encode", no_form("self"));
    refused(vec![("query", held())], arg, no_text("h.self"));
    refused(vec![("path", Value::str("x/{h}")), ("params", held())], arg, no_text("h.self"));
    refused(vec![("headers", held())], arg, no_text("h.self"));
    refused(vec![("ctrl", jo(vec![("headers", held())]))], arg, no_text("h.self"));

    let vars = jo(vec![("v", ring_value())]);
    assert_eq!(no_form("variables.v.self"), told(client.graphql("query($v: V) { a(v: $v) }", vars, Value::Noval)));
    assert_eq!(0, *sent.borrow(), "a refused request went out");
}

#[test]
fn pipeline_a_value_that_holds_itself_an_option_is_refused_by_name() {
    let refused = |at: &str, held: Value, within: &str| {
        let given = Value::empty_map();
        place(&given, at, held, false);
        let err = ProjectNameSDK::new(given).err().unwrap_or_else(|| panic!("{}: no error", at));
        let said = format!(": the {}{}.self option is a circular reference", at, within);
        assert!("options_invalid" == err.code && err.msg.ends_with(&said), "{}: {} {}", at, err.code, err.msg);
    };
    for entry in OPTION {
        refused(entry.path, ring_value(), "");
    }
    let feature = path("feature");
    let mine = jo(vec![("held", ring_value())]);
    refused(&feature, jo(vec![("mine", mine)]), ".mine.held");
    let listed = jo(vec![("name", Value::str("mine")), ("held", ring_value())]);
    refused(&feature, ja(vec![listed]), ".0.held");
}

// Nothing there answers an error, so the refusal is a panic's text.
#[test]
fn pipeline_a_value_that_holds_itself_a_seed_is_refused_by_name() {
    let seed = jo(vec![("entity", jo(vec![("thing", jo(vec![("a", ring_value())]))]))]);
    let refused = |testopts: Value, sdkopts: Value, at: String| {
        let made = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| test_sdk(testopts, sdkopts)));
        let panic = made.err().unwrap_or_else(|| panic!("{}: no error", at));
        let text = panic.downcast_ref::<String>().cloned().unwrap_or_default();
        let said = format!(": the {} option is a circular reference", at);
        assert!(text.contains("options_invalid") && text.contains(&said), "{}: {}", at, text);
    };
    refused(seed, Value::Noval, feature_path("test", "entity") + ".thing.a.self");
    let given = Value::empty_map();
    place(&given, &path("base"), ring_value(), false);
    refused(Value::Noval, given, path("base") + ".self");
}

// The cache then needs no reading of its own for a miss.
#[test]
fn pipeline_answer_of_the_sdks_own_transport_holds_what_it_read_of_its_text() {
    let read = |text: &str| {
        let off = jo(vec![("cache", jo(vec![("active", Value::Bool(false))]))]);
        let client = live(vec![("feature", off)]);
        let utility = client.get_utility();
        let base = reply(200, "application/json", text);
        utility
            .fetch(&pl_ctx(&client, &utility, None), &base, &jo(vec![("method", Value::str("GET"))]))
            .unwrap_or_else(|err| panic!("no answer: {}", err.msg))
    };
    let json = |answer: &Value| RUSTCRATE::core::helpers::call_json(&getp(answer, "json"));
    for (text, want) in [("{\"id\":\"item0\"}", jo(vec![("id", Value::str("item0"))])), ("", Value::Noval)] {
        let answer = read(text);
        assert!(is_unread_text(&answer), "the text is to be read again");
        assert_eq!(want, json(&answer));
        assert!(!is_unread_text(&answer), "a value that was taken may have changed");
    }
    for (key, value) in [("body", Value::str("{\"id\":\"item1\"}")), ("json", vfn(|_| Value::Noval))] {
        let answer = read("{\"id\":\"item0\"}");
        setp(&answer, key, value);
        assert!(!is_unread_text(&answer), "a {} of a wrapper's own is not what was read", key);
    }
}

// --- event stream ---

const STREAM: &str = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n";
const EVENTS: &str = "text/event-stream";

type Rest = Box<dyn FnOnce(&mut TcpStream) + Send>;

// The base URL of a server that gives each request the next of its answers: a head and what `Rest` adds to it.
fn served_each(answers: Vec<(String, Rest)>) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let base = format!("http://{}", listener.local_addr().expect("its address"));
    std::thread::spawn(move || {
        for (head, write) in answers {
            let (mut socket, _) = listener.accept().expect("a request");
            std::thread::spawn(move || {
                let mut reader = BufReader::new(socket.try_clone().expect("its reader"));
                let (mut asked, mut line, mut size) = (String::new(), String::from("-"), 0);
                reader.read_line(&mut asked).expect("a request line");
                while !line.trim().is_empty() {
                    line.clear();
                    reader.read_line(&mut line).expect("a header");
                    if let Some(length) = line.to_lowercase().strip_prefix("content-length:") {
                        size = length.trim().parse().expect("a length");
                    }
                }
                reader.read_exact(&mut vec![0u8; size]).expect("the body");
                let asked = format!("\r\nx-asked: {}\r\n", asked.split(' ').next().unwrap_or(""));
                let _ = socket.write_all(head.replacen("\r\n", &asked, 1).as_bytes());
                write(&mut socket);
            });
        }
    });
    base
}

fn served(head: String, write: impl FnOnce(&mut TcpStream) + Send + 'static) -> String {
    served_each(vec![(head, Box::new(write))])
}

fn reply(status: u16, media: &str, text: &str) -> String {
    let head = format!(
        "HTTP/1.1 {} Said\r\ncontent-type: {}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}",
        status, media, text.len(), text
    );
    served(head, |_| {})
}

fn live(sdkopts: Vec<(&str, Value)>) -> Rc<ProjectNameSDK> {
    let mut opts = vec![("base", Value::str("http://h")), ("auth", jo(vec![("active", Value::Bool(false))]))];
    opts.extend(sdkopts);
    ProjectNameSDK::new(at_path(&jo(opts))).expect("a live client")
}

// One operation through the pipeline's own steps and the SDK's own transport.
fn answered(opname: &str, sdkopts: Vec<(&str, Value)>, base: String) -> Rc<Context> {
    answered_as("json", opname, sdkopts, base)
}

fn answered_as(kind: &str, opname: &str, sdkopts: Vec<(&str, Value)>, base: String) -> Rc<Context> {
    let client = live(sdkopts);
    let utility = client.get_utility();
    let ctx = pl_ctx(&client, &utility, None);
    *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![("name", Value::str(opname))])));
    *ctx.point.borrow_mut() = jo(vec![
        ("response", jo(vec![("kind", Value::str(kind)), ("media", Value::str("application/json"))])),
        ("transform", jo(vec![("res", Value::str(if "raw" == kind { "`body`" } else { "`body.item`" }))])),
    ]);
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![
        ("base", Value::str(base)),
        ("path", Value::str("thing")),
        ("method", Value::str("POST")),
        ("headers", Value::empty_map()),
        ("step", Value::str("s")),
    ])))));
    utility.make_request(&ctx).expect("a request");
    utility.make_response(&ctx).expect("a response");
    utility.make_result(&ctx).expect("a result");
    ctx
}

fn result_of(ctx: &Rc<Context>) -> Rc<RefCell<SdkResult>> {
    ctx.result.borrow().clone().expect("a result")
}

fn record_of(ctx: &Rc<Context>) -> Value {
    result_of(ctx).borrow().resdata.clone()
}

fn text_record(text: &str) -> Value {
    jo(vec![("$body", Value::str(text))])
}

#[test]
fn pipeline_event_stream_its_text_is_the_record_which_no_response_transform_reads() {
    for opname in ["load", "create", "update", "patch", "remove"] {
        let ctx = answered(opname, vec![], reply(200, EVENTS, STREAM));
        let result = result_of(&ctx);
        let result = result.borrow();
        assert!(result.ok, "{}: {:?}", opname, result.err);
        assert_eq!((&result.text, &result.resdata), (&Value::str(STREAM), &text_record(STREAM)), "{}", opname);
    }
}

#[test]
fn pipeline_event_stream_its_type_counts_in_any_case_and_with_parameters() {
    for media in ["text/event-stream; charset=utf-8", "TEXT/Event-Stream", "text/event-stream;x=y"] {
        let ctx = answered("create", vec![], reply(200, media, STREAM));
        assert_eq!(record_of(&ctx), text_record(STREAM), "{}", media);
    }
}

#[test]
fn pipeline_event_stream_an_empty_one_is_an_empty_text_and_a_204_has_none() {
    let ctx = answered("load", vec![], reply(200, EVENTS, ""));
    assert!(result_of(&ctx).borrow().ok);
    assert_eq!(record_of(&ctx), text_record(""));
    let ctx = answered("load", vec![], reply(204, EVENTS, ""));
    assert!(result_of(&ctx).borrow().ok);
    assert_eq!(record_of(&ctx), Value::Noval);
}

// A server may send plain JSON under this type, which has always given its record.
#[test]
fn pipeline_event_stream_a_body_that_is_one_json_value_is_its_record_not_a_text() {
    let ctx = answered("load", vec![], reply(200, EVENTS, "{\"item\": {\"id\": \"e1\"}}"));
    assert_eq!(record_of(&ctx), jo(vec![("id", Value::str("e1"))]));
}

#[test]
fn pipeline_event_stream_a_list_another_type_and_a_failed_status_keep_their_errors() {
    for (opname, status, media, code) in [
        ("list", 200, EVENTS, "response_content_type"),
        ("load", 200, "text/html", "response_content_type"),
        ("load", 200, "text/plain", "response_content_type"),
        ("load", 401, EVENTS, "request_status"),
    ] {
        let ctx = answered(opname, vec![], reply(status, media, STREAM));
        let result = result_of(&ctx);
        let result = result.borrow();
        let err = result.err.clone().expect("an error");
        assert_eq!((result.ok, err.code.as_str()), (false, code), "{} {}", opname, media);
        assert!(err.msg.contains("body: event: ping"), "{}", err.msg);
    }
}

// The second goes on for seconds, so a client that reads it whole waits for its end.
#[test]
fn pipeline_event_stream_it_is_held_to_limit_buffer_and_one_past_it_is_let_go() {
    let bound = || vec![("limit", jo(vec![("buffer", Value::Num(64.0))]))];
    let full = "x".repeat(64);
    let ctx = answered("load", bound(), reply(200, EVENTS, &full));
    assert_eq!(record_of(&ctx), text_record(&full));

    let whole = Arc::new(AtomicBool::new(false));
    let sent = whole.clone();
    let head = format!("HTTP/1.1 200 OK\r\ncontent-type: {}\r\nconnection: close\r\n\r\n", EVENTS);
    let ctx = answered("load", bound(), served(head, move |socket| {
        for _ in 0..500 {
            if socket.write_all(STREAM.as_bytes()).is_err() {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        sent.store(true, Ordering::SeqCst);
    }));
    assert_eq!(result_of(&ctx).borrow().err.clone().map(|e| e.code), Some("response_too_large".to_string()));
    assert!(!whole.load(Ordering::SeqCst), "the stream was read whole");
}

#[test]
fn pipeline_event_stream_a_cleaned_copy_masks_a_secret_in_it_and_calls_it_no_file() {
    let secret = "PIPELINE-STREAM-a1b2c3d4e5f6";
    let clean = jo(vec![("values", ja(vec![Value::str(secret)])), ("mask", Value::str("[redacted]"))]);
    let base = reply(200, EVENTS, &format!("data: {}\n\n", secret));
    let ctx = answered("load", vec![("clean", clean)], base);
    let body = result_of(&ctx).borrow().body.clone();
    let utility = ctx.util();
    assert_eq!(utility.clean(&ctx, &body), text_record("data: [redacted]\n\n"));
}

#[test]
fn pipeline_event_stream_direct_answers_its_text_as_the_data() {
    let direct = |base: String| {
        let asked = jo(vec![
            ("method", Value::str("POST")),
            ("path", Value::str("thing")),
            ("body", jo(vec![("stream", Value::Bool(true))])),
        ]);
        live(vec![("base", Value::str(base))]).direct(asked).expect("an envelope")
    };
    for text in [STREAM, ""] {
        let res = direct(reply(200, "text/event-stream; charset=utf-8", text));
        assert_eq!((getp(&res, "ok"), getp(&res, "err")), (Value::Bool(true), Value::Noval));
        assert_eq!((getp(&res, "data"), getp(&res, "text")), (Value::str(text), Value::str(text)));
    }
    let res = direct(reply(200, EVENTS, "{\"id\": \"e1\"}"));
    assert_eq!(getp(&res, "data"), jo(vec![("id", Value::str("e1"))]));
    for (status, media, said) in [(200, "text/html", "expected JSON, got text/html"), (401, EVENTS, "request: 401: Said")] {
        let res = direct(reply(status, media, STREAM));
        assert_eq!(getp(&res, "ok"), Value::Bool(false));
        assert!(vs::stringify(&getp(&res, "err"), None, false).contains(said), "{:?}", getp(&res, "err"));
    }
}

#[test]
fn pipeline_a_failed_graphql_request_gives_the_code_of_the_kind_its_server_names() {
    for (first, code, missing) in [
        (jo(vec![("type", Value::str("NOT_FOUND"))]), "request_notfound", true),
        (jo(vec![("extensions", jo(vec![("code", Value::str("THROTTLED"))]))]), "request_ratelimit", false),
        (jo(vec![("message", Value::str("No kind"))]), "request_graphql", false),
    ] {
        assert_eq!(graphql_error_code(&first), code);
        assert_eq!(ProjectNameError::new(code, "x").not_found(), missing, "{}", code);
    }
    let base = reply(200, "application/json", "{\"errors\": [{\"message\": \"No such thing\"}]}");
    let res = live(vec![("base", Value::str(base))]).graphql("query { a }", Value::Noval, Value::Noval)
        .expect("an envelope");
    assert_eq!((getp(&res, "ok"), getp(&res, "err")),
        (Value::Bool(false), Value::str("ProjectNameSDK: graphql: No such thing")));
}

// --- an answer that breaks off ---

fn chunk_of(data: &[u8]) -> Vec<u8> {
    [format!("{:x}\r\n", data.len()).as_bytes(), data, b"\r\n"].concat()
}

fn half_of(data: Vec<u8>) -> Vec<u8> {
    data[..data.len() / 2].to_vec()
}

fn packed(text: &str, gzip: bool) -> Vec<u8> {
    use flate2::{write::GzEncoder, write::ZlibEncoder, Compression};
    if gzip {
        let mut out = GzEncoder::new(Vec::new(), Compression::default());
        out.write_all(text.as_bytes()).expect("gzip data");
        out.finish().expect("its end")
    } else {
        let mut out = ZlibEncoder::new(Vec::new(), Compression::default());
        out.write_all(text.as_bytes()).expect("deflate data");
        out.finish().expect("its end")
    }
}

// How a connection ends: the headers that say where the body ends, what is
// sent of it, and whether that is all. The HTTP client reports no body that
// ends inside a chunk, and takes what came for the whole.
fn endings(text: &str) -> Vec<(&'static str, String, Vec<u8>, bool)> {
    let data = text.as_bytes().to_vec();
    let chunked = "transfer-encoding: chunked".to_string();
    let length = format!("content-length: {}", data.len());
    let coded = |coding: &str| format!("content-encoding: {}", coding);
    vec![
        ("at its length", length.clone(), data.clone(), true),
        ("at its last chunk", chunked.clone(), [&chunk_of(&data)[..], b"0\r\n\r\n"].concat(), true),
        ("with its gzip data", coded("gzip"), packed(text, true), true),
        ("with its deflate data", coded("deflate"), packed(text, false), true),
        ("short of its length", length, half_of(data.clone()), false),
        ("between two chunks", chunked, chunk_of(&data), false),
        ("inside its gzip data", coded("gzip"), half_of(packed(text, true)), false),
        ("inside its deflate data", coded("deflate"), half_of(packed(text, false)), false),
    ]
}

#[test]
fn pipeline_an_answer_that_breaks_off_is_an_error() {
    let lines = "data: one\n\n".repeat(40);
    let title = "one ".repeat(100);
    let json = format!("{{\"id\": \"mock01\", \"title\": \"{}\"}}", title);
    let mut kinds = vec![
        ("application/json", json, "json", jo(vec![("id", Value::str("mock01")), ("title", Value::str(title))])),
        (EVENTS, lines.clone(), "json", text_record(&lines)),
    ];
    // Only an SDK with an operation that answers a text carries its reader.
    if RUSTCRATE::utility::codec::reader().is_some() {
        kinds.push(("text/csv", lines.clone(), "raw", text_record(&lines)));
    }
    for (media, text, kind, body) in kinds {
        for (form, more, sent, whole) in endings(&text) {
            let head = format!("HTTP/1.1 200 OK\r\ncontent-type: {}\r\n{}\r\nconnection: close\r\n\r\n", media, more);
            let server = || {
                let sent = sent.clone();
                served(head.clone(), move |socket| {
                    let _ = socket.write_all(&sent);
                })
            };
            let off = || jo(vec![("active", Value::Bool(false))]);
            let options = || vec![("feature", jo(vec![("retry", off()), ("cache", off())]))];
            let ctx = answered_as(kind, "load", options(), server());
            let result = result_of(&ctx);
            let result = result.borrow();
            assert_eq!((result.ok, result.err.is_none()), (whole, whole), "{} that ends {}: {:?}", media, form, result.err);
            if whole {
                assert_eq!(result.body, body, "{} that ends {}", media, form);
                continue;
            }
            let mut options = options();
            options.push(("base", Value::str(server())));
            let res = live(options).direct(jo(vec![("path", Value::str("a"))])).expect("an envelope");
            assert_eq!((getp(&res, "ok"), getp(&res, "err").is_noval()), (Value::Bool(false), false), "{} that ends {}", media, form);
        }
    }
}

#[test]
fn pipeline_a_raw_request_takes_a_query_as_text_and_refuses_an_argument_without_names() {
    let client = live(vec![]);
    let asked = |name: &str, val: Value| match client.prepare(jo(vec![("path", Value::str("x?z=0#end")), (name, val)])) {
        Ok(def) => match getp(&def, "url") {
            Value::Str(url) => url[url.find('?').unwrap_or(0)..].to_string(),
            _ => String::new(),
        },
        Err(err) => err.code,
    };
    for (text, url) in [("q=1", "?z=0&q=1#end"), ("?q=1", "?z=0&q=1#end"), ("", "?z=0#end")] {
        assert_eq!(asked("query", Value::str(text)), url, "{}", text);
    }
    for name in ["headers", "query", "params"] {
        assert_eq!(asked(name, Value::Null), "?z=0#end", "{}", name);
        for val in [ja(vec![Value::str("a")]), Value::Num(5.0)] {
            assert_eq!(asked(name, val), "request_args_invalid", "{}", name);
        }
    }
    assert_eq!(client.prepare(Value::str("x")).err().map(|err| err.code), Some("request_args_invalid".to_string()));
    let res = client.direct(jo(vec![("path", Value::str("x")), ("headers", Value::str("X-A: 1"))])).expect("an envelope");
    let told = format!("{:?}", getp(&res, "err"));
    assert!(told.contains("takes names with their values, got string"), "{}", told);
}

// A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
#[test]
fn pipeline_a_direct_request_goes_out_under_its_own_method() {
    let methods = ["HEAD", "OPTIONS", "PURGE"];
    let ask = |base: String, method: &str| {
        let off = || jo(vec![("active", Value::Bool(false))]);
        live(vec![
            ("base", Value::str(base)),
            ("allow", jo(vec![("method", Value::list(methods.iter().map(|m| Value::str(*m)).collect()))])),
            ("feature", jo(vec![("retry", off()), ("cache", off())])),
        ])
        .direct(jo(vec![("path", Value::str("a")), ("method", Value::str(method))]))
        .expect("an envelope")
    };
    for method in methods {
        let (text, data) = match method {
            "HEAD" => ("", Value::Noval),
            _ => ("{\"id\":\"e1\"}", jo(vec![("id", Value::str("e1"))])),
        };
        let head = "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: 11\r\nconnection: close\r\n\r\n";
        let res = ask(served(format!("{}{}", head, text), |_| {}), method);
        assert_eq!(getp(&res, "ok"), Value::Bool(true), "{}: {:?}", method, getp(&res, "err"));
        assert_eq!(getp(&getp(&res, "headers"), "x-asked"), Value::str(method));
        assert_eq!(getp(&res, "data"), data, "{}", method);
    }
    let res = ask("http://127.0.0.1".to_string(), "TRACE");
    let told = format!("{:?}", getp(&res, "err"));
    assert!(told.contains("HEAD,OPTIONS,PURGE"), "{}", told);
}

// As a supplied transport's body may.
#[test]
fn pipeline_a_text_whose_read_fails_is_a_failed_read_or_a_cancelled_call() {
    struct Cut(Rc<std::cell::Cell<bool>>, bool);
    impl std::io::Read for Cut {
        fn read(&mut self, _: &mut [u8]) -> std::io::Result<usize> {
            self.0.set(self.1);
            Err(std::io::Error::new(std::io::ErrorKind::Other, "the connection is gone"))
        }
    }
    for (code, cancel) in [("response_body_read", false), ("request_aborted", true)] {
        let client = live(vec![]);
        let ctx = pl_ctx(&client, &client.get_utility(), None);
        let cancelled = Rc::new(std::cell::Cell::new(false));
        let signal = cancelled.clone();
        ctx.ctrl.borrow().borrow_mut().signal = vfn(move |_| Value::Bool(signal.get()));
        let mut response = Response::new(&jo(vec![("status", Value::Num(200.0))]));
        response.stream = Some(Box::new(Cut(cancelled, cancel)));
        let err = RUSTCRATE::utility::result_body::read_text(&ctx, &mut response).expect_err("the cut");
        assert_eq!((err.code.as_str(), err.cause.is_none()), (code, cancel), "{:?}", err);
    }
}

// --- a slow body under the timeout feature ---

// The answers a deadline covers: status, media type, body, and what the point declares.
fn slow_kinds() -> Vec<(u16, &'static str, String, &'static str)> {
    let json = format!("{{\"item\": {{\"id\": \"e1\"}}, \"pad\": \"{}\"}}", "x".repeat(400));
    let mut kinds = vec![
        (200, "application/json", json.clone(), "json"),
        (500, "application/json", json, "json"),
        (200, EVENTS, STREAM.repeat(20), "json"),
    ];
    if RUSTCRATE::utility::codec::reader().is_some() {
        kinds.push((200, "text/plain", "line\n".repeat(200), "raw"));
    }
    kinds
}

// The body in parts, with a pause before each part but the first.
fn slowly(status: u16, media: &str, text: &str, parts: usize, pause: u64) -> (String, Rest) {
    let head = format!(
        "HTTP/1.1 {} Said\r\ncontent-type: {}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n",
        status, media, text.len()
    );
    let text = text.to_string();
    (head, Box::new(move |socket| {
        for (at, part) in text.as_bytes().chunks(text.len() / parts + 1).enumerate() {
            if 0 < at {
                std::thread::sleep(Duration::from_millis(pause));
            }
            if socket.write_all(part).is_err() {
                return;
            }
        }
    }))
}

fn limited(ms: f64) -> Vec<(&'static str, Value)> {
    let timeout = jo(vec![("active", Value::Bool(true)), ("ms", Value::Num(ms))]);
    vec![("feature", jo(vec![("timeout", timeout), ("retry", jo(vec![("active", Value::Bool(false))]))]))]
}

fn code_of(ctx: &Rc<Context>) -> Option<String> {
    result_of(ctx).borrow().err.clone().map(|e| e.code)
}

#[test]
fn pipeline_slow_body_is_read_where_it_ends_before_the_deadline() {
    if !fh_present(&["timeout"]) {
        return;
    }
    for (status, media, text, kind) in slow_kinds() {
        let base = served_each(vec![slowly(status, media, &text, 5, 30)]);
        let ctx = answered_as(kind, "load", limited(20000.0), base);
        let want = match (status, kind) {
            (500, _) => (Some("request_status".to_string()), Value::Noval),
            (_, "json") if EVENTS != media => (None, jo(vec![("id", Value::str("e1"))])),
            _ => (None, text_record(&text)),
        };
        let got = if 500 == status { Value::Noval } else { record_of(&ctx) };
        assert_eq!((code_of(&ctx), got), want, "{} {}", status, media);
    }
}

// The server goes on for longer than the test allows, so a client that reads to the end fails it.
#[test]
fn pipeline_slow_body_that_stalls_or_trickles_ends_at_the_deadline() {
    if !fh_present(&["timeout"]) {
        return;
    }
    for (status, media, text, kind) in slow_kinds() {
        for (parts, pause) in [(2, 3000), (10, 330)] {
            let base = served_each(vec![slowly(status, media, &text, parts, pause)]);
            let start = Instant::now();
            let ctx = answered_as(kind, "load", limited(400.0), base);
            let took = start.elapsed().as_millis();
            assert_eq!(code_of(&ctx), Some("timeout".to_string()), "{} {} {}", status, media, parts);
            assert!((400..2000).contains(&took), "{} {} {}: {} ms", status, media, parts, took);
        }
    }
}

#[test]
fn pipeline_slow_body_of_a_raw_request_ends_at_the_deadline() {
    if !fh_present(&["timeout"]) {
        return;
    }
    for (_, media, text, _) in slow_kinds().into_iter().filter(|kind| "json" == kind.3 && 200 == kind.0) {
        let base = served_each(vec![slowly(200, media, &text, 2, 3000)]);
        let mut sdkopts = limited(400.0);
        sdkopts.push(("base", Value::str(base)));
        let start = Instant::now();
        let res = live(sdkopts).direct(jo(vec![("path", Value::str("thing"))])).expect("an envelope");
        let took = start.elapsed().as_millis();
        assert_eq!(getp(&res, "ok"), Value::Bool(false));
        let err = vs::stringify(&getp(&res, "err"), None, false);
        assert!(err.contains("exceeded timeout of 400ms"), "{}: {}", media, err);
        assert!((400..2000).contains(&took), "{}: {} ms", media, took);
    }
}

// The first hop takes most of the time there is, and the last answer has only what is left.
#[test]
fn pipeline_slow_body_after_a_redirect_has_the_time_that_is_left() {
    if !fh_present(&["timeout"]) {
        return;
    }
    let (_, media, text, _) = slow_kinds().remove(0);
    let moved = "HTTP/1.1 303 Said\r\nlocation: /next\r\ncontent-length: 0\r\nconnection: close\r\n";
    let base = served_each(vec![
        (moved.to_string(), Box::new(|socket| {
            std::thread::sleep(Duration::from_millis(900));
            let _ = socket.write_all(b"\r\n");
        })),
        slowly(200, media, &text, 2, 3000),
    ]);
    let start = Instant::now();
    let ctx = answered("load", limited(1200.0), base);
    let took = start.elapsed().as_millis();
    assert_eq!(code_of(&ctx), Some("timeout".to_string()));
    assert!((1200..2000).contains(&took), "{} ms", took);
}

#[test]
fn pipeline_slow_body_is_tried_again_by_a_retry_around_the_deadline() {
    if !fh_present(&["timeout", "retry"]) {
        return;
    }
    let (status, media, text, _) = slow_kinds().remove(0);
    let base = served_each(vec![
        slowly(status, media, &text, 2, 3000),
        slowly(status, media, &text, 1, 0),
    ]);
    let feature = |name: &str, extra: Vec<(&str, Value)>| {
        let own = jo(vec![("name", Value::str(name)), ("active", Value::Bool(true))]);
        extra.into_iter().for_each(|(key, value)| setp(&own, key, value));
        own
    };
    let start = Instant::now();
    let ctx = answered("load", vec![("feature", ja(vec![
        feature("timeout", vec![("ms", Value::Num(400.0))]),
        feature("retry", vec![("count", Value::Num(1.0)), ("delay", jo(vec![("min", Value::Num(1.0))]))]),
    ]))], base);
    assert_eq!((code_of(&ctx), record_of(&ctx)), (None, jo(vec![("id", Value::str("e1"))])));
    assert!(start.elapsed() < Duration::from_millis(2000), "{:?}", start.elapsed());
}
