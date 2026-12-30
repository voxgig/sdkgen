// A client the caller lets go is freed, with its root context, its utility and
// its features, after a call that failed too; a context kept past its client
// sends nothing.

mod common;

use std::cell::{Cell, RefCell};
use std::rc::Rc;

use common::at_path;
use RUSTCRATE::core::helpers::{getp, jo, setp, vfn};
use RUSTCRATE::{make_config, test_sdk, CtxSpec, ProjectNameSDK, Spec, Value};

fn present(name: &str) -> bool {
    !getp(&getp(&make_config(), "feature"), name).is_noval()
}

fn every_feature() -> Value {
    let on = Value::empty_map();
    if let Value::Map(features) = getp(&make_config(), "feature") {
        for name in features.borrow().keys() {
            setp(&on, name, jo(vec![("active", Value::Bool(true))]));
        }
    }
    jo(vec![("feature", on)])
}

#[test]
fn client_freed_with_every_feature() {
    let (client, root, utility, features) = {
        let client = test_sdk(Value::Noval, at_path(&every_feature()));
        let _ = client.direct(jo(vec![("path", Value::str("/thing"))]));
        let root = client.get_root_ctx();
        let utility = root.utility.borrow().clone().expect("the root context has the utility");
        let failed = utility.make_context(CtxSpec { opname: Some("load".to_string()), ..Default::default() }, Some(&root));
        assert!(utility.make_error(&failed, Some(failed.make_error("thing_failed", "failed"))).is_err());
        let features: Vec<_> = client.features.borrow().iter().map(Rc::downgrade).collect();
        assert!(!features.is_empty(), "the client has no feature");
        (Rc::downgrade(&client), Rc::downgrade(&root), Rc::downgrade(&utility), features)
    };
    assert!(client.upgrade().is_none(), "a client the caller let go outlived its scope");
    assert!(root.upgrade().is_none(), "a freed client's root context outlived it");
    assert!(utility.upgrade().is_none(), "a freed client's utility outlived it");
    assert!(features.iter().all(|f| f.upgrade().is_none()), "a freed client's feature outlived it");
}

#[test]
fn client_freed_context_sends_nothing() {
    let sent = Rc::new(Cell::new(0));
    let seen = sent.clone();
    let fetch = vfn(move |_| {
        seen.set(seen.get() + 1);
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("body", Value::str("{}")),
            ("json", vfn(|_| Value::empty_map())),
        ])
    });
    let opts = jo(vec![
        ("base", Value::str("http://127.0.0.1:1")),
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("system", jo(vec![("fetch", fetch)])),
    ]);
    // With cache off: it would answer the second request.
    let feature = jo(vec![("cache", jo(vec![("active", Value::Bool(false))]))]);
    if present("retry") {
        setp(&feature, "retry", jo(vec![
            ("active", Value::Bool(true)),
            ("count", Value::Num(1.0)),
            ("delay", jo(vec![("min", Value::Num(0.0)), ("max", Value::Num(0.0))])),
        ]));
    }
    setp(&opts, "feature", feature);
    let client = ProjectNameSDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
    let root = client.get_root_ctx();
    let utility = client.get_utility();
    let call = || utility.make_context(CtxSpec { opname: Some("direct".to_string()), ..Default::default() }, Some(&root));
    let fetchdef = jo(vec![("method", Value::str("GET"))]);

    let before = utility.fetch(&call(), "http://127.0.0.1:1/thing", &fetchdef);
    assert!(before.is_ok(), "the request failed while its client lived");
    assert_eq!(sent.get(), 1, "one request while the client lived");

    let gone = Rc::downgrade(&client);
    drop(client);
    assert!(gone.upgrade().is_none(), "the client outlived its last handle");

    match utility.fetch(&call(), "http://127.0.0.1:1/thing", &fetchdef) {
        Ok(_) => panic!("a context kept past its client sent a request"),
        Err(err) => {
            assert_eq!(err.code, "client_freed", "{}", err.msg);
            assert!(err.msg.contains("ProjectNameSDK"), "the error does not name the client: {}", err.msg);
        }
    }
    assert_eq!(sent.get(), 1, "a context kept past its client sent a request");

    // The steps before the transport read the context's own options.
    let ctx = call();
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&Value::empty_map()))));
    let _ = utility.prepare_headers(&ctx);
    if let Err(err) = utility.prepare_auth(&ctx) {
        panic!("auth failed past its client: {}", err.msg);
    }
    println!("client: a context kept past its client sent nothing{}",
        if present("retry") { ", through retry" } else { "" });
}
