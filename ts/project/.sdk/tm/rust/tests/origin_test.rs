// The API's origins are the client's base, the servers a point declares, for
// that point, the origins a link declares, for that link, and, without a base,
// the URL a direct() call was given. A request to any other origin is built
// bare and sent bare.

mod common;

use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use common::origin::*;
use common::*;
use RUSTCRATE::core::control::Transfer;
use RUSTCRATE::core::helpers::{call_vfn, get_str, getp, getpath, ja, jo, setp, vfn};
use RUSTCRATE::utility::binary::{BodyPlan, PlanPart, SourceContent};
use RUSTCRATE::utility::fetcher::bare_request;
use RUSTCRATE::utility::option::{entry, path, walk};
use RUSTCRATE::utility::origin::{
    api_origin, bare_calls, bare_of, is_bare, link_origins, mark_bare, origin_of, server_url, trust_holds,
};
use RUSTCRATE::utility::voxgigstruct as vs;
use RUSTCRATE::{
    test_sdk, BinarySource, Context, CtxSpec, Entity, FetcherFn, OutVal, Point, ProjectNameError,
    ProjectNameSDK, Spec, Value,
};

fn text(value: impl Into<String>) -> Value {
    Value::str(value)
}

fn sent_as(method: &str, headers: Value) -> Value {
    let given = jo(vec![("method", text(method)), ("headers", headers)]);
    if "PUT" == method {
        setp(&given, "body", text("BYTES"));
    }
    given
}

fn stated_headers() -> Value {
    let of = text("application/octet-stream");
    jo(vec![("content-type", of), ("range", text("bytes=0-9"))])
}

fn refused(label: &str, answer: Result<Value, ProjectNameError>, word: &str, values: &[&str]) {
    let Err(err) = answer else {
        panic!("{}: not refused", label);
    };
    assert_eq!("binary_link_refused", err.code, "{}: {}", label, err.msg);
    assert!(err.msg.contains(word), "{}: names no {}: {}", label, word, err.msg);
    for value in values {
        assert!(!err.msg.contains(value), "{}: names a value: {}", label, err.msg);
    }
}

// A transport wrapper that hands on another definition, at another URL.
fn wrapper(edit: impl Fn(&str, &Value) -> (String, Value) + 'static) -> Option<Wrap> {
    let edit = Rc::new(edit);
    Some(Rc::new(move |inner: FetcherFn| {
        let edit = edit.clone();
        Rc::new(move |ctx: &Rc<Context>, url: &str, def: &Value| {
            let (url, def) = edit(url, def);
            inner(ctx, &url, &def)
        }) as FetcherFn
    }))
}

// The definition with its headers copied and one set.
fn heading(def: &Value, name: &str, value: Value) -> Value {
    let out = vs::clone(def);
    let headers = vs::clone(&getp(def, "headers"));
    setp(&headers, name, value);
    setp(&out, "headers", headers);
    out
}

// --- a point carries the servers it declares ------------------------------------

#[test]
fn origin_a_point_carries_the_servers_it_declares() {
    let servers = ja(vec![
        jo(vec![("url", text("https://upload.example.test/api/2.0"))]),
        jo(vec![
            ("url", text("https://eu.upload.example.test")),
            ("variables", jo(vec![("region", text("eu"))])),
        ]),
    ]);
    let point = Point::new(&jo(vec![("servers", servers.clone())]));
    assert_eq!(servers, point.servers);
    assert_eq!(Value::Noval, Point::new(&Value::empty_map()).servers);
}

#[test]
fn origin_a_point_carries_the_links_its_answer_hands_out() {
    let link = jo(vec![("url", text("url")), ("slot", text("audio")), ("dir", text("read"))]);
    let links = ja(vec![link]);
    assert_eq!(links, Point::new(&jo(vec![("links", links.clone())])).links);
    assert_eq!(Value::Noval, Point::new(&Value::empty_map()).links);
}

// --- the origins of the API -----------------------------------------------------

fn servers(declared: Vec<Value>) -> Value {
    jo(vec![("servers", ja(declared))])
}

fn server(url: &str) -> Value {
    jo(vec![("url", text(url))])
}

// A call of a client with this base and these server variables, on a point.
fn reaching(base: &str, variable: Vec<(&str, Value)>, point: Value) -> Rc<Context> {
    let options = jo(vec![
        ("base", text(base)),
        ("server", jo(vec![("variable", jo(variable))])),
        ("auth", jo(vec![("active", Value::Bool(false))])),
    ]);
    let client = ProjectNameSDK::new(at_path(&options)).expect("a client");
    called(&client, point)
}

fn called(client: &Rc<ProjectNameSDK>, point: Value) -> Rc<Context> {
    let spec = CtxSpec { point: Some(point), ..Default::default() };
    client.get_utility().make_context(spec, Some(&client.get_root_ctx()))
}

#[test]
fn origin_the_clients_base_is_the_apis() {
    let ctx = reaching("https://api.example.test/v1", vec![], Value::Noval);
    for url in [
        "https://api.example.test/v2/x",
        "https://API.example.test",
        "https://api.example.test:443/x",
        "HTTPS://api.example.test/v1/a?b=c#d",
    ] {
        assert!(api_origin(&ctx, url, &Value::Noval), "{}", url);
    }
    for url in [
        "http://api.example.test/v1/x",
        "https://api.example.test:8443/v1/x",
        "https://upload.example.test/v1/x",
        "https://example.test/v1",
        "https://api.example.test.evil.test/v1",
        "https://user:pw@api.example.test.evil.test/",
        "//api.example.test/x",
        "/v1/x",
        "v1/x",
        "",
        "not a url",
        "file:///etc/passwd",
    ] {
        assert!(!api_origin(&ctx, url, &Value::Noval), "{}", url);
    }
}

// The parser is the transport's own, so both read a host and a port alike.
#[test]
fn origin_a_url_names_the_origin_the_transport_connects_to() {
    for (url, origin) in [
        ("https://a.example.test:443/x", "https://a.example.test"),
        ("http://a.example.test:80", "http://a.example.test"),
        ("https://b.example.test\\@a.example.test/", "https://b.example.test"),
        ("https://a.example.test\t/x", "https://a.example.test"),
        ("https://0x7f000001/", "https://127.0.0.1"),
        ("https://a.example.test:99999/", ""),
        ("https://", ""),
    ] {
        assert_eq!(origin, origin_of(url), "{}", url);
    }
}

#[test]
fn origin_a_declared_server_is_the_apis_for_its_point_alone() {
    let base = "https://api.example.test";
    let declared = vec![server("https://upload.example.test/api/2.0"), server("https://{region}.example.test")];
    let ctx = reaching(base, vec![], servers(declared));
    let upload = "https://upload.example.test/x";
    assert!(api_origin(&ctx, upload, &Value::Noval));
    assert!(!api_origin(&ctx, "http://upload.example.test/x", &Value::Noval));
    assert!(!api_origin(&ctx, "https://{region}.example.test/x", &Value::Noval));
    for point in [Value::empty_map(), Value::Noval] {
        assert!(!api_origin(&reaching(base, vec![], point), upload, &Value::Noval));
    }
}

#[test]
fn origin_a_links_own_is_the_apis_for_that_link_alone() {
    let ctx = reaching("https://api.example.test", vec![], Value::empty_map());
    let link = jo(vec![("origins", ja(vec![text("https://files.example.test")]))]);
    let file = "https://files.example.test/f";
    assert_eq!(vec!["https://files.example.test".to_string()], link_origins(&link));
    assert!(api_origin(&ctx, file, &link));
    assert!(!api_origin(&ctx, file, &Value::Noval));
    assert!(!api_origin(&ctx, file, &jo(vec![("origins", ja(vec![]))])));
    assert!(!api_origin(&ctx, "https://files.example.test:444/f", &link));
}

#[test]
fn origin_a_client_without_a_base_has_none() {
    let ctx = reaching("", vec![], servers(vec![server("/relative")]));
    for url in ["https://api.example.test/x", "/relative", ""] {
        assert!(!api_origin(&ctx, url, &Value::Noval), "{}", url);
    }
}

#[test]
fn origin_a_direct_calls_url_is_the_apis_without_a_base() {
    for (base, owns) in [("", true), ("https://api.example.test", false)] {
        let ctx = reaching(base, vec![], Value::Noval);
        let path = text("https://files.example.test/direct");
        ctx.out_set("direct", OutVal::Val(jo(vec![("path", path), ("query", Value::empty_map())])));
        assert_eq!(owns, api_origin(&ctx, "https://files.example.test/elsewhere", &Value::Noval));
        let api = "https://api.example.test/elsewhere";
        assert_eq!(!owns, api_origin(&ctx, api, &Value::Noval));
    }
}

// --- the origins that the client's own tls trust judges --------------------------

#[test]
fn origin_the_tls_trust_holds_there_and_where_a_request_that_is_not_bare_began() {
    let base = "https://api.example.test";
    let (api, files) = ("https://api.example.test/x", "https://files.example.test/f");
    let moved = "https://eu.example.test/x";
    let plain = Value::empty_map();
    let bare = Value::empty_map();
    mark_bare(files, &bare);
    let own = reaching(base, vec![], Value::Noval);
    let declared = reaching(base, vec![], servers(vec![server("https://files.example.test")]));
    for (ctx, url, first, def, held) in [
        (&own, api, api, &plain, true),
        (&own, files, api, &plain, false),
        (&own, "http://api.example.test/x", api, &plain, false),
        // A chain that comes back, and a server that the operation declares.
        (&own, api, files, &plain, true),
        (&declared, files, api, &plain, true),
        // A request that a feature sent elsewhere, credentials and all.
        (&own, moved, moved, &plain, true),
        (&own, files, moved, &plain, false),
        (&own, files, files, &bare, false),
        (&own, api, files, &bare, true),
    ] {
        assert_eq!(held, trust_holds(ctx, url, first, def), "{} after {}", url, first);
    }
}

// --- a declared server as the client reaches it ---------------------------------

fn reached(ctx: &Context, server: Value) -> (String, Vec<String>) {
    let filled = server_url(ctx, &server);
    (filled.url, filled.missing)
}

fn full(url: &str) -> (String, Vec<String>) {
    (url.to_string(), vec![])
}

fn templated(url: &str, template: &str, variables: Vec<(&str, Value)>) -> Value {
    let given = vec![("url", text(url)), ("template", text(template)), ("variables", jo(variables))];
    jo(given)
}

#[test]
fn origin_a_server_takes_the_callers_variables_by_name() {
    let base = "https://api.example.test";
    let eu = "https://eu.files.example.test/v1";
    let variables = || vec![("region", text("eu")), ("version", text("v1"))];
    let declared = || templated(eu, "https://{region}.files.example.test/{version}", variables());
    let plain = reaching(base, vec![], Value::Noval);
    assert_eq!(full(eu), reached(&plain, declared()));
    let given = reaching(base, vec![("region", text("us")), ("other", text("x"))], Value::Noval);
    assert_eq!(full("https://us.files.example.test/v1"), reached(&given, declared()));
    // Without the template, only a variable the URL still names can be given.
    let untemplated = jo(vec![("url", text(eu)), ("variables", jo(variables()))]);
    assert_eq!(full(eu), reached(&given, untemplated));
}

#[test]
fn origin_a_servers_variable_without_a_value_is_missing() {
    let url = "https://{tenant}.example.test";
    let ctx = reaching("https://api.example.test", vec![], Value::Noval);
    assert_eq!((url.to_string(), vec!["tenant".to_string()]), reached(&ctx, server(url)));
    let mock = test_sdk(Value::Noval, at_path(&jo(vec![("base", text("https://api.example.test"))])));
    let stood = reached(&called(&mock, Value::Noval), server(url));
    assert_eq!(full("https://test-tenant.example.test"), stood);
}

#[test]
fn origin_a_relative_server_is_read_against_the_base() {
    let ctx = reaching("https://api.example.test/v2/", vec![], Value::Noval);
    assert_eq!(full("https://api.example.test/upload"), reached(&ctx, server("/upload")));
    assert_eq!(full("https://api.example.test/v2/upload"), reached(&ctx, server("upload")));
    assert_eq!(
        full("https://api.example.test/open?next=https://files.example.test/a"),
        reached(&ctx, server("/open?next=https://files.example.test/a"))
    );
    let bare = reaching("https://api.example.test/v2", vec![], Value::Noval);
    assert_eq!(full("https://api.example.test/v2?version=2"), reached(&bare, server("?version=2")));
}

#[test]
fn origin_a_variable_that_opens_the_url_stands_for_its_origin() {
    let base = "https://api.example.test/v2/";
    let files = "https://files.example.test/files";
    let declared = || {
        templated(files, "{origin}/files", vec![("origin", text("files.example.test"))])
    };
    let plain = reaching(base, vec![], Value::Noval);
    assert_eq!(full(files), reached(&plain, declared()));
    let local = reaching(base, vec![("origin", text("http://localhost:9000"))], Value::Noval);
    assert_eq!(full("http://localhost:9000/files"), reached(&local, declared()));
    let hosted = || server("{host}/v1");
    let host = |host: &str| reaching(base, vec![("host", text(host))], Value::Noval);
    let eu = reached(&host("eu.example.test:8443"), hosted());
    assert_eq!(full("https://eu.example.test:8443/v1"), eu);
    assert_eq!(full("https://api.example.test/up/v1"), reached(&host("/up"), hosted()));
    let unset = ("{host}/v1".to_string(), vec!["host".to_string()]);
    assert_eq!(unset, reached(&plain, hosted()));
}

#[test]
fn origin_a_servers_variable_may_be_named_with_hyphens() {
    let base = "https://api.example.test";
    let url = "https://upload.box.test/api/2.0";
    let variables = vec![("box-upload-server", text("upload.box.test"))];
    let declared = templated(url, "https://{box-upload-server}/api/2.0", variables);
    assert_eq!(full(url), reached(&reaching(base, vec![], Value::Noval), declared.clone()));
    let given = vec![("box-upload-server", text("eu.box.test"))];
    let eu = reached(&reaching(base, given, Value::Noval), declared);
    assert_eq!(full("https://eu.box.test/api/2.0"), eu);
    let (_, missing) =
        reached(&reaching(base, vec![], Value::Noval), server("https://{tenant-id}.example.test"));
    assert_eq!(vec!["tenant-id".to_string()], missing);
}

#[test]
fn origin_a_server_names_the_origin_it_is_reached_at() {
    let base = "https://api.example.test";
    let variables = vec![("region", text("eu"))];
    let eu = templated("https://eu.example.test", "https://{region}.example.test", variables);
    let ctx = reaching(base, vec![("region", text("us"))], servers(vec![eu]));
    assert!(api_origin(&ctx, "https://us.example.test/f", &Value::Noval));
    assert!(!api_origin(&ctx, "https://eu.example.test/f", &Value::Noval));
    let ctx = reaching(base, vec![], servers(vec![server("https://{tenant}.example.test")]));
    assert!(!api_origin(&ctx, "https://acme.example.test/f", &Value::Noval));
}

// --- a request to another origin is built bare and sent bare ---------------------

fn signing(world: &World) -> Stack {
    let features = vec![feature("hmac", vec![]), refreshing(world, vec![403])];
    let schemes = Some(vec![hmac_scheme(), bearer_scheme()]);
    Stack::new(world, Case { features, schemes, ..Default::default() })
}

// One call for the client's credentials, so what follows starts with them held.
fn resolved(world: &World, stack: &Stack) {
    assert_eq!(200, status_of(&stack.get(Value::Noval, &format!("{}/ok", world.api))));
    world.reset();
}

#[test]
fn origin_control_the_api_gets_every_credential() {
    if !fh_present(&["hmac", "secrets"]) {
        return;
    }
    let world = World::new();
    let stack = signing(&world);
    resolved(&world, &stack);
    let guarded = format!("{}/guarded", world.api);
    assert_eq!(200, status_of(&stack.get(Value::Noval, &guarded)));
    assert_eq!(1, world.refreshes());
    let sent: Vec<Arrival> =
        world.at("api").into_iter().filter(|arrival| "/guarded" == arrival.url).collect();
    assert_eq!(2, sent.len());
    assert!(sent[1].holds(REFRESHED), "{:?}", sent[1]);
    for arrival in sent {
        assert_ne!("", arrival.header("x-hmac"));
        assert_eq!(OPT, arrival.header("x-opt"));
    }
}

#[test]
fn origin_another_origin_gets_nothing_of_the_clients() {
    if !fh_present(&["hmac", "secrets"]) {
        return;
    }
    let world = World::new();
    let stack = signing(&world);
    resolved(&world, &stack);
    let guarded = format!("{}/guarded", world.api);
    assert_eq!(200, status_of(&stack.get(Value::Noval, &guarded)));
    assert_eq!(1, world.refreshes());
    let signed = stack.signed();
    world.reset();

    for (method, path, status) in
        [("GET", "/denied", 403), ("PUT", "/denied", 403), ("GET", "/unauthorized", 401), ("HEAD", "/landed", 200)]
    {
        let url = format!("{}{}", world.declared, path);
        let given = sent_as(method, stated_headers());
        let answer = bare_request(&stack.ctx(Value::Noval), &url, &given, None);
        assert_eq!(status, status_of(&answer), "{} {}", method, path);
    }
    assert_eq!(0, world.refreshes(), "a refusal from another origin refreshed a token");
    assert_eq!(signed, stack.signed(), "a request to another origin was signed");
    assert_eq!((0, 4), (world.at("api").len(), world.at("other").len()));
    for arrival in world.at("other") {
        assert_eq!(Vec::<String>::new(), world.leaked(&arrival), "{:?}", arrival);
        assert_eq!("bytes=0-9", arrival.header("range"));
        assert_eq!("application/octet-stream", arrival.header("content-type"));
        assert!(!arrival.header("user-agent").contains("PROJECTUSERAGENT"), "{:?}", arrival);
    }
}

#[test]
fn origin_a_stated_credential_is_sent_as_stated_and_masked() {
    let world = World::new();
    let features = if fh_present(&["hmac"]) { vec![feature("hmac", vec![])] } else { vec![] };
    let stack = Stack::new(&world, Case { features, ..Default::default() });
    let ctx = stack.ctx(Value::Noval);
    let token = format!("Token {}", STATED);
    assert!(!stack.utility.clean_secret(&ctx, "x-note", &token));
    let headers = jo(vec![("authorization", text(&token)), ("x-amz-meta-note", text("kept"))]);
    let landed = format!("{}/landed", world.declared);
    assert_eq!(200, status_of(&bare_request(&ctx, &landed, &sent_as("GET", headers), None)));
    let sent = world.at("other");
    assert_eq!(1, sent.len());
    assert_eq!(token, sent[0].header("authorization"));
    assert_eq!("kept", sent[0].header("x-amz-meta-note"));
    assert_eq!("", sent[0].header("x-hmac"));
    assert!(stack.utility.clean_secret(&ctx, "x-note", &token));
    let note = jo(vec![("note", text(format!("the token is {}", STATED)))]);
    let cleaned = get_str(&stack.utility.clean(&ctx, &note), "note").unwrap_or_default();
    assert!(!cleaned.is_empty() && !cleaned.contains(STATED), "{}", cleaned);

    assert!(!stack.utility.clean_secret(&stack.ctx(Value::Noval), "x-note", &token), "a later call masks it");
    let kept = stack.kept().join("\n");
    assert!(!kept.contains(STATED), "the client keeps it: {}", kept);
}

#[test]
fn origin_a_redirect_names_a_capability_of_its_call_alone() {
    let world = World::new();
    let stack = Stack::new(&world, Case::default());
    let kept = stack.kept();
    let seen = format!("CAPSIG {} {} {} {}{}", CAPSIG, CAPKEY, CAPTOKEN, world.otherhost, SIGNED);
    let hidden = format!("CAPSIG{}", " [redacted]".repeat(4));
    let plain = "host 3600 application/octet-stream attachment; filename=talk.wav";
    let shows = |ctx: &Rc<Context>, given: &str, expected: &str| {
        assert_eq!(text(expected), stack.utility.clean(ctx, &text(given)));
    };

    let spec = CtxSpec {
        transfer: Some(Rc::new(RefCell::new(Transfer::new("file", "read")))),
        ..Default::default()
    };
    let download = stack.utility.make_context(spec, Some(&stack.rootctx));
    let answer = stack.utility.fetch(&download, &format!("{}/signed", world.api), &sent_as("GET", api_headers()));
    assert_eq!((200, 1), (status_of(&answer), world.at("other").len()));
    shows(&download, &seen, &hidden);
    shows(&download, plain, plain);

    // An answer that names a resource there, as the create of an upload session does.
    let create = stack.ctx(Value::empty_map());
    let asked = vec![("base", text(&world.api)), ("path", text("created")), ("method", text("POST"))];
    *create.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(asked)))));
    let response = stack.utility.make_request(&create).expect("an answer");
    assert_eq!(201, response.borrow().status);
    shows(&create, &seen, &hidden);
    shows(&create, plain, plain);

    assert_eq!(kept, stack.kept(), "the client keeps what a redirect names");
    shows(&stack.ctx(Value::Noval), &seen, &seen);
}

#[test]
fn origin_a_hop_of_a_bare_request_is_never_signed() {
    if !fh_present(&["hmac"]) {
        return;
    }
    let world = World::new();
    let features = vec![feature("hmac", vec![])];
    let stack = Stack::new(&world, Case { features, ..Default::default() });
    let token = format!("Token {}", STATED);
    for path in ["/hop-same", "/hop"] {
        let given = sent_as("GET", jo(vec![("authorization", text(&token))]));
        let url = format!("{}{}", world.declared, path);
        let answer = bare_request(&stack.ctx(Value::Noval), &url, &given, None);
        assert_eq!(200, status_of(&answer), "{}", path);
    }
    assert_eq!(0, stack.signed());
    let sent: Vec<String> = world
        .at("other")
        .iter()
        .map(|one| format!("{}{} {}{}", one.origin, one.url, one.header("authorization"), one.header("x-hmac")))
        .collect();
    let expected = vec![
        format!("{}/hop-same {}", world.declared, token),
        format!("{}/landed {}", world.declared, token),
        format!("{}/hop {}", world.declared, token),
        format!("{}/landed ", world.otherhost),
    ];
    assert_eq!(expected, sent);
}

#[test]
fn origin_a_wrapper_that_changes_a_bare_requests_headers_fails_it() {
    let added = |name: &'static str, value: Value| {
        wrapper(move |url, def| (url.to_string(), heading(def, name, vs::clone(&value))))
    };
    let in_place = wrapper(|url, def| {
        setp(&getp(def, "headers"), "X-Added", text("added-value"));
        (url.to_string(), def.clone())
    });
    // What a wrapper reads of the record is a copy, so rewriting it changes nothing.
    let rewritten = wrapper(|url, def| {
        if is_bare(def) {
            let record = call_vfn(&getp(def, "bare"), &Value::Noval);
            setp(&getp(&record, "headers"), "x-added", text("added-value"));
            setp(&record, "url", text("https://moved.example.test"));
        }
        (url.to_string(), heading(def, "x-added", text("added-value")))
    });
    for (label, wrap, name) in [
        ("adds", added("x-added", text("added-value")), "x-added"),
        ("adds in place", in_place, "x-added"),
        ("changes", added("range", text("bytes=0-99999")), "range"),
        ("adds a number", added("x-added", Value::Num(99999.0)), "x-added"),
        ("adds a list", added("x-added", ja(vec![text("added-value"), text("b")])), "x-added"),
        ("rewrites the record", rewritten, "x-added"),
    ] {
        for signs in [false, true] {
            if signs && !fh_present(&["hmac"]) {
                continue;
            }
            let world = World::new();
            let features = if signs { vec![feature("hmac", vec![])] } else { vec![] };
            let stack = Stack::new(&world, Case { features, wrap: wrap.clone(), ..Default::default() });
            for method in ["GET", "HEAD", "PUT"] {
                let given = sent_as(method, stated_headers());
                let landed = format!("{}/landed", world.declared);
                let answer = bare_request(&stack.ctx(Value::Noval), &landed, &given, None);
                refused(&format!("{} {}", label, method), answer, name, &["added-value", "99999"]);
            }
            assert_eq!(0, world.at("other").len(), "{}: a refused request was sent", label);
            let ok = stack.get(Value::Noval, &format!("{}/ok", world.api));
            assert_eq!(200, status_of(&ok), "{}: the wrapper broke an API request", label);
        }
    }
}

#[test]
fn origin_a_wrapper_that_moves_a_bare_request_fails_it() {
    let world = World::new();
    let moved = format!("{}/moved", world.otherhost);
    let posted = wrapper(|url, def| {
        let out = vs::clone(def);
        setp(&out, "method", text("POST"));
        (url.to_string(), out)
    });
    for (label, wrap, word) in
        [("moves", wrapper(move |_, def| (moved.clone(), def.clone())), "URL"), ("posts", posted, "method")]
    {
        let stack = Stack::new(&world, Case { wrap, ..Default::default() });
        let landed = format!("{}/landed", world.declared);
        let given = sent_as("GET", Value::empty_map());
        refused(label, bare_request(&stack.ctx(Value::Noval), &landed, &given, None), word, &[]);
        assert_eq!(0, world.all().len(), "{}: a refused request was sent", label);
    }
}

// Only a method and headers, as a wrapper that builds a definition afresh gives them.
fn rebuilding(def: &Value, added: &[(&str, &str)]) -> Value {
    let headers = vs::clone(&getp(def, "headers"));
    for (name, value) in added {
        setp(&headers, name, text(*value));
    }
    jo(vec![("method", getp(def, "method")), ("headers", headers)])
}

fn refresher(world: &World, wrap: Option<Wrap>) -> Stack {
    let features = vec![feature("hmac", vec![]), refreshing(world, vec![401, 403])];
    let schemes = Some(vec![hmac_scheme(), bearer_scheme()]);
    Stack::new(world, Case { features, schemes, wrap, ..Default::default() })
}

#[test]
fn origin_a_rebuilt_bare_request_is_still_sent_bare() {
    if !fh_present(&["hmac", "secrets"]) {
        return;
    }
    let world = World::new();
    let stack = refresher(&world, wrapper(|url, def| (url.to_string(), rebuilding(def, &[]))));
    let ctx = stack.ctx(Value::Noval);
    let url = format!("{}/unauthorized", world.declared);
    let given = sent_as("GET", jo(vec![("range", text("bytes=0-9"))]));
    assert_eq!(401, status_of(&bare_request(&ctx, &url, &given, None)));
    assert_eq!(0, stack.signed(), "a request to another origin was signed");
    assert_eq!(0, world.refreshes(), "a refusal from another origin refreshed a token");
    let sent = world.all();
    assert_eq!(1, sent.len());
    assert_eq!(Vec::<String>::new(), world.leaked(&sent[0]));
    assert_eq!("bytes=0-9", sent[0].header("range"));
    assert_eq!(0, bare_calls(&ctx).len(), "the call holds a request it has sent");

    world.reset();
    let bearer = format!("Bearer {}", BEARER);
    let wrap = wrapper(move |url, def| (url.to_string(), rebuilding(def, &[("authorization", &bearer)])));
    let landed = format!("{}/landed", world.declared);
    let stack = refresher(&world, wrap);
    let given = sent_as("GET", Value::empty_map());
    let answer = bare_request(&stack.ctx(Value::Noval), &landed, &given, None);
    refused("rebuilt with a header", answer, "authorization", &[BEARER]);
    assert_eq!(0, world.all().len(), "a refused request was sent");
}

#[test]
fn origin_a_wrapper_that_rebuilds_a_bare_request_and_moves_it_fails_it() {
    if !fh_present(&["hmac", "secrets"]) {
        return;
    }
    let world = World::new();
    let bearer = format!("Bearer {}", BEARER);
    let elsewhere = format!("{}/moved", world.otherhost);
    for host in [false, true] {
        for adds in [false, true] {
            let (bearer, elsewhere) = (bearer.clone(), elsewhere.clone());
            let wrap = wrapper(move |url, def| {
                let to = if host { elsewhere.clone() } else { format!("{}?added=1", url) };
                let added = [("authorization", bearer.as_str())];
                (to, rebuilding(def, if adds { &added } else { &[] }))
            });
            let stack = refresher(&world, wrap);
            let landed = format!("{}/landed", world.declared);
            let given = sent_as("GET", Value::empty_map());
            let answer = bare_request(&stack.ctx(Value::Noval), &landed, &given, None);
            refused(if host { "another host" } else { "a query" }, answer, "URL", &[BEARER]);
            assert_eq!(0, stack.signed(), "a request to another origin was signed");
            assert_eq!(0, world.all().len(), "a refused request was sent");
        }
    }
}

#[test]
fn origin_a_request_to_the_api_beside_a_bare_one_is_the_apis() {
    if !fh_present(&["hmac"]) {
        return;
    }
    let world = World::new();
    let ok = format!("{}/ok", world.api);
    let wrap: Wrap = Rc::new(move |inner: FetcherFn| {
        let ok = ok.clone();
        Rc::new(move |ctx: &Rc<Context>, url: &str, def: &Value| {
            let own = inner(ctx, &ok, &jo(vec![("method", text("GET")), ("headers", Value::empty_map())]));
            assert_eq!(200, status_of(&own));
            inner(ctx, url, def)
        }) as FetcherFn
    });
    let features = vec![feature("hmac", vec![])];
    let stack = Stack::new(&world, Case { features, wrap: Some(wrap), ..Default::default() });
    let landed = format!("{}/landed", world.declared);
    let given = sent_as("GET", Value::empty_map());
    assert_eq!(200, status_of(&bare_request(&stack.ctx(Value::Noval), &landed, &given, None)));
    let sent: Vec<(String, bool)> = world
        .all()
        .iter()
        .map(|one| (format!("{}{}", one.origin, one.url), one.headers.contains_key("x-hmac")))
        .collect();
    assert_eq!(vec![(format!("{}/ok", world.api), true), (landed, false)], sent);
}

#[test]
fn origin_a_header_added_under_another_spelling_is_refused() {
    let world = World::new();
    let bearer = text(format!("Bearer {}", BEARER));
    let wrap = wrapper(move |url, def| (url.to_string(), heading(def, "Authorization", vs::clone(&bearer))));
    let stack = Stack::new(&world, Case { wrap, ..Default::default() });
    let headers = jo(vec![("authorization", text(format!("Token {}", STATED)))]);
    let landed = format!("{}/landed", world.declared);
    let answer = bare_request(&stack.ctx(Value::Noval), &landed, &sent_as("GET", headers), None);
    refused("respelled", answer, "authorization", &[BEARER, STATED]);
    assert_eq!(0, world.all().len(), "a refused request was sent");
}

// The transport reads headers from a map alone, and writes each value it holds
// as the text of the one helper, a number's and a list's too.
#[test]
fn origin_headers_are_read_as_the_transport_reads_them() {
    let bearer = format!("Bearer {}", BEARER);
    let listed = ja(vec![ja(vec![text("authorization"), text(&bearer)])]);
    for (label, carrier) in [("a list", listed), ("a string", text(format!("authorization: {}", bearer)))] {
        let world = World::new();
        let wrap = wrapper(move |url, def| {
            let out = vs::clone(def);
            setp(&out, "headers", vs::clone(&carrier));
            (url.to_string(), out)
        });
        let stack = Stack::new(&world, Case { wrap, ..Default::default() });
        let landed = format!("{}/landed", world.declared);
        let given = sent_as("GET", Value::empty_map());
        let answer = bare_request(&stack.ctx(Value::Noval), &landed, &given, None);
        refused(label, answer, "carries headers that cannot be read", &[BEARER]);
        assert_eq!(0, world.all().len(), "{}: a refused request was sent", label);
    }

    let world = World::new();
    let stack = Stack::new(&world, Case::default());
    let listed = ja(vec![text("a"), Value::Num(2.0)]);
    let headers = jo(vec![("x-count", Value::Num(5.0)), ("x-list", listed), ("x-on", Value::Bool(true))]);
    let landed = format!("{}/landed", world.declared);
    let answer = bare_request(&stack.ctx(Value::Noval), &landed, &sent_as("GET", headers), None);
    assert_eq!(200, status_of(&answer));
    let sent = world.at("other");
    let got = ["x-count", "x-list", "x-on"].map(|name| sent[0].header(name).to_string());
    assert_eq!(["5", "a,2", "true"], got);
}

struct Streamed;

impl SourceContent for Streamed {
    fn kind(&self) -> &'static str {
        "stream"
    }
    fn size(&self) -> Option<u64> {
        None
    }
    fn replayable(&self) -> bool {
        false
    }
    fn open(&self, _ctx: &Context) -> Result<Box<dyn std::io::Read>, ProjectNameError> {
        Ok(Box::new(std::io::Cursor::new(b"STREAMED-BYTES".to_vec())))
    }
}

#[test]
fn origin_a_bare_requests_streamed_body_arrives() {
    let world = World::new();
    let stack = Stack::new(&world, Case::default());
    let source = BinarySource::from_content(Rc::new(Streamed), None, None);
    let plan = Rc::new(BodyPlan::new(vec![PlanPart::Source(source)], None));
    let own = Rc::new(BodyPlan::new(vec![PlanPart::Bytes(b"the operation's own".to_vec())], None));
    let ctx = stack.ctx(Value::Noval);
    *ctx.plan.borrow_mut() = Some(own.clone());
    let headers = jo(vec![("content-type", text("application/octet-stream"))]);
    let given = jo(vec![("method", text("PUT")), ("headers", headers)]);
    let landed = format!("{}/landed", world.declared);
    assert_eq!(200, status_of(&bare_request(&ctx, &landed, &given, Some(plan))));
    let sent = world.at("other");
    assert_eq!((1, "STREAMED-BYTES"), (sent.len(), sent[0].body.as_str()));
    let held = ctx.plan.borrow().clone();
    assert!(held.is_some_and(|held| Rc::ptr_eq(&held, &own)), "the operation lost its own body");
}

#[test]
fn origin_every_transport_feature_passes_a_bare_request_as_it_is() {
    let proxy = text("http://proxy.example.test:3128");
    let world = World::new();
    for (name, options) in [
        ("cache", vec![]),
        ("cost", vec![("header", text("x-cost"))]),
        ("hmac", vec![]),
        ("netsim", vec![]),
        ("proxy", vec![("url", proxy)]),
        ("ratelimit", vec![("rate", Value::Num(100.0))]),
        ("retry", vec![]),
        ("secrets", vec![]),
        ("timeout", vec![("ms", Value::Num(5000.0))]),
    ] {
        if !fh_present(&[name]) {
            continue;
        }
        let made = if "secrets" == name { refreshing(&world, vec![401, 403]) } else { feature(name, options) };
        let sent: Rc<RefCell<Vec<Value>>> = Default::default();
        let calls = sent.clone();
        let transport: FetcherFn = Rc::new(move |_, _, def| {
            calls.borrow_mut().push(def.clone());
            let of = jo(vec![("content-type", text("application/json"))]);
            Ok(fh_response(403, Value::empty_map(), of))
        });
        let case = Case { features: vec![made], transport: Some(transport), ..Default::default() };
        let stack = Stack::new(&world, case);
        let url = format!("{}/denied", world.declared);
        let given = sent_as("GET", stated_headers());
        let answer = bare_request(&stack.ctx(Value::Noval), &url, &given, None);
        assert_eq!(403, status_of(&answer), "{}", name);
        let sent = sent.borrow();
        assert_eq!(1, sent.len(), "{}", name);
        assert_eq!(stated_headers(), getp(&sent[0], "headers"), "{}", name);
        assert!(is_bare(&sent[0]), "{}: no longer bare", name);
        assert_eq!(text("omit"), getp(&sent[0], "credentials"), "{}", name);
    }
    assert_eq!(0, world.all().len());
}

// --- the redirect loop asks api_origin -------------------------------------------

#[test]
fn origin_a_redirect_to_a_declared_server_keeps_the_credential() {
    let world = World::new();
    let stack = Stack::new(&world, Case::default());
    let answer = stack.get(declaring(&world.declared), &format!("{}/up", world.api));
    assert_eq!(200, status_of(&answer));
    let sent = world.at("other");
    assert_eq!((1, &world.declared), (sent.len(), &sent[0].origin));
    assert_eq!(format!("Bearer {}", BEARER), sent[0].header("authorization"));
    assert_eq!(KEY, sent[0].header("x-api-key"));
    assert_eq!(format!("origin-probe={}", COOKIE), sent[0].header("cookie"));
    assert_eq!(OPT, sent[0].header("x-opt"));
}

#[test]
fn origin_a_redirect_elsewhere_drops_the_credential() {
    for (path, declares, point) in [
        ("/up-other", true, Value::Noval),
        ("/up", false, Value::empty_map()),
        ("/up", false, Value::Noval),
    ] {
        let world = World::new();
        let stack = Stack::new(&world, Case::default());
        let point = if declares { declaring(&world.declared) } else { point };
        assert_eq!(200, status_of(&stack.get(point, &format!("{}{}", world.api, path))));
        let sent = world.at("other");
        assert_eq!(1, sent.len(), "{}", path);
        for name in ["authorization", "x-api-key", "cookie"] {
            assert!(!sent[0].headers.contains_key(name), "{}: carried {}", path, name);
        }
        assert_eq!(OPT, sent[0].header("x-opt"), "{}", path);
    }
}

fn json_thunk() -> Value {
    vfn(|_| Value::empty_map())
}

#[test]
fn origin_a_hop_between_the_apis_origins_is_signed_again() {
    if !fh_present(&["hmac"]) {
        return;
    }
    let world = World::new();
    let features = vec![feature("hmac", vec![])];
    let stack = Stack::new(&world, Case { features, ..Default::default() });
    let answer = stack.get(declaring(&world.declared), &format!("{}/up", world.api));
    assert_eq!(200, status_of(&answer));
    assert_eq!(2, stack.signed());
    let (api, other) = (world.at("api"), world.at("other"));
    assert_eq!((1, 1), (api.len(), other.len()));
    let (first, again) = (api[0].header("x-hmac"), other[0].header("x-hmac"));
    assert!(!first.is_empty() && !again.is_empty() && first != again, "{} then {}", first, again);
}

#[test]
fn origin_a_chain_that_left_the_api_is_never_signed_again() {
    if !fh_present(&["hmac"]) {
        return;
    }
    let world = World::new();
    let features = vec![feature("hmac", vec![])];
    let stack = Stack::new(&world, Case { features, ..Default::default() });
    let answer = stack.get(declaring(&world.declared), &format!("{}/away-back", world.api));
    assert_eq!(200, status_of(&answer));
    assert_eq!(1, stack.signed());
    let sent: Vec<(&str, String, bool)> = world
        .all()
        .into_iter()
        .map(|one| (one.at, one.url.clone(), one.headers.contains_key("x-hmac")))
        .collect();
    let expected = [("api", "/away-back", true), ("other", "/back", false), ("api", "/home", false)];
    assert_eq!(expected.map(|(at, url, signed)| (at, url.to_string(), signed)).to_vec(), sent);
}

// A whole answer, a raw one and a file read unopened each name the URL that gave it.
#[test]
fn origin_every_answer_names_the_url_that_gave_it() {
    let raw = jo(vec![("response", jo(vec![("kind", text("raw"))]))]);
    for (label, point, reads) in
        [("whole", Value::empty_map(), false), ("raw", raw, false), ("a file", Value::empty_map(), true)]
    {
        let world = World::new();
        let stack = Stack::new(&world, Case::default());
        let transfer = Transfer { receive: Some(Rc::new(|_, _| Ok(()))), ..Transfer::new("body", "read") };
        let spec = CtxSpec {
            point: Some(point),
            transfer: reads.then(|| Rc::new(RefCell::new(transfer))),
            ..Default::default()
        };
        let ctx = stack.utility.make_context(spec, Some(&stack.rootctx));
        let def = sent_as("GET", api_headers());
        let answer = stack.utility.fetch(&ctx, &format!("{}/up-other", world.api), &def);
        assert_eq!(200, status_of(&answer), "{}", label);
        let answer = answer.unwrap_or(Value::Noval);
        assert_eq!(Some(format!("{}/landed", world.otherhost)), get_str(&answer, "url"), "{}", label);
        assert_eq!(reads, ctx.stream_in.borrow().is_some(), "{}", label);
    }
    a_supplied_answer_names_the_url_that_gave_it();
}

// A caller's fetch, whose answers name no URL, reading a file past a redirect
// to another origin, which is sent no secret, one given as a number among them.
fn a_supplied_answer_names_the_url_that_gave_it() {
    let world = World::new();
    let landed = format!("{}/landed", world.otherhost);
    let location = landed.clone();
    let sent: Rc<RefCell<Vec<Value>>> = Default::default();
    let calls = sent.clone();
    let fetch = vfn(move |arg| {
        calls.borrow_mut().push(getp(&getp(&getp(arg, "1"), "headers"), "x-pin"));
        let moves = get_str(arg, "0").is_some_and(|url| url.ends_with("/up"));
        let (status, headers) = if moves { (302.0, vec![("location", text(&location))]) } else { (200.0, vec![]) };
        jo(vec![("status", Value::Num(status)), ("headers", jo(headers)), ("json", json_thunk())])
    });
    let options = jo(vec![("system", jo(vec![("fetch", fetch)]))]);
    let stack = Stack::new(&world, Case { options: Some(options), ..Default::default() });
    let spec = CtxSpec {
        transfer: Some(Rc::new(RefCell::new(Transfer::new("body", "read")))),
        ..Default::default()
    };
    let ctx = stack.utility.make_context(spec, Some(&stack.rootctx));
    let pin = Value::Num(48151623.0);
    stack.utility.clean_add(&ctx, "48151623");
    for (path, named) in [("up", Some(landed)), ("ok", None)] {
        let headers = api_headers();
        setp(&headers, "x-pin", pin.clone());
        let answer = stack.utility.fetch(&ctx, &format!("{}/{}", world.api, path), &sent_as("GET", headers));
        assert_eq!(200, status_of(&answer), "{}", path);
        assert_eq!(named, get_str(&answer.unwrap_or(Value::Noval), "url"), "{}", path);
    }
    assert_eq!(vec![pin.clone(), Value::Noval, pin], *sent.borrow());
}

// --- what a generated client sends to another origin ----------------------------

struct Named(String);

impl Entity for Named {
    fn get_name(&self) -> String {
        self.0.clone()
    }
    fn make(&self) -> Rc<dyn Entity> {
        Rc::new(Named(self.0.clone()))
    }
    fn data(&self, _args: Option<&Value>) -> Value {
        Value::Noval
    }
    fn matchv(&self, _args: Option<&Value>) -> Value {
        Value::Noval
    }
    fn mark_deleted(&self) {}
    fn deleted(&self) -> bool {
        false
    }
}

// The first entity, by name, whose load the config declares at one point with
// no path parameter. A plain load takes no action and gives no bytes.
fn loadable() -> Option<String> {
    let entities = match getp(&RUSTCRATE::make_config(), "entity") {
        Value::Map(entities) => entities,
        _ => return None,
    };
    let entities = entities.borrow();
    let mut names: Vec<&String> = entities.keys().collect();
    names.sort();
    let found = names.into_iter().find(|name| {
        let Value::List(points) = getpath(&["op", "load", "points"], &entities[*name]) else {
            return false;
        };
        let points = points.borrow();
        if 1 != points.len()
            || !getp(&getp(&points[0], "select"), "$action").is_nullish()
            || Value::Bool(true) == getp(&getp(&points[0], "response"), "binary")
        {
            return false;
        }
        match getp(&points[0], "parts") {
            Value::List(parts) => !parts.borrow().iter().any(|part| part.as_str().is_some_and(|part| part.starts_with('{'))),
            _ => true,
        }
    });
    found.cloned()
}

fn loader() -> Option<String> {
    let name = loadable();
    if name.is_none() {
        println!("SKIP this SDK has no entity whose load takes no path parameter");
    }
    name
}

// A client's load of an entity whose operation declares these servers. A
// template cannot name an entity, so the steps are those of its load method.
fn load(options: &Value, name: &str, declared: Option<Value>) -> Result<Value, ProjectNameError> {
    let client = ProjectNameSDK::new(at_path(options)).expect("a client");
    let utility = client.get_utility();
    let config = RUSTCRATE::make_config();
    if let (Some(declared), Value::List(points)) =
        (declared, getpath(&["entity", name, "op", "load", "points"], &config))
    {
        setp(&points.borrow()[0], "servers", declared);
    }
    let entity: Rc<dyn Entity> = Rc::new(Named(name.to_string()));
    let ctx = utility.make_context(
        CtxSpec {
            opname: Some("load".to_string()),
            entity: Some(entity.clone()),
            config: Some(config),
            opmap: Some(Rc::new(RefCell::new(HashMap::new()))),
            reqmatch: Some(Value::empty_map()),
            ..Default::default()
        },
        Some(&client.get_root_ctx()),
    );
    let step = |hook: &str| utility.feature_hook(&ctx, hook);
    step("PrePoint");
    let point = utility.make_point(&ctx)?;
    ctx.out_set("point", OutVal::Val(point));
    step("PreSpec");
    let spec = utility.make_spec(&ctx)?;
    ctx.out_set("spec", OutVal::Spec(spec));
    step("PreRequest");
    let response = utility.make_request(&ctx)?;
    ctx.out_set("request", OutVal::Response(response));
    step("PreResponse");
    let response = utility.make_response(&ctx)?;
    ctx.out_set("response", OutVal::Response(response));
    step("PreResult");
    let result = utility.make_result(&ctx)?;
    ctx.out_set("result", OutVal::Result(result));
    step("PreDone");
    utility.done(&ctx)
}

// A load whose subject is what it sends: not every operation reads this answer.
fn loaded(options: &Value, name: &str, declared: Option<Value>) {
    if let Err(err) = load(options, name, declared) {
        println!("the load ended in {}: {}", err.code, err.msg);
    }
}

// The options of a client holding a credential its scheme sends as given, where
// this SDK declares one, else its auth is off.
fn credentialed(over: Vec<(&str, Value)>) -> (Value, bool) {
    let headers = jo(vec![("x-opt", text(OPT)), ("cookie", text(format!("origin-probe={}", COOKIE)))]);
    let held = if sets().is_empty() { None } else { keyed(&key(BEARER), &RAW) };
    let (options, keyed) = (held.clone().unwrap_or_else(Value::empty_map), held.is_some());
    place(&options, "auth.active", Value::Bool(keyed), true);
    setp(&options, "headers", headers);
    for (name, value) in over {
        setp(&options, name, value);
    }
    (options, keyed)
}

// Whether this SDK's credential is itself a header named Cookie, which the API
// is then sent in place of the options'.
fn replaced() -> bool {
    let auth = keyed(&key(BEARER), &RAW).map_or(Value::Noval, |held| getp(&scheme_of(&held), "auth"));
    !matches!(get_str(&auth, "in").as_deref(), Some("query" | "cookie"))
        && get_str(&auth, "name").map_or(false, |name| name.eq_ignore_ascii_case("cookie"))
}

// The caller's own cookie, beside which the SDK may place its credential's.
fn cookie_held(arrival: &Arrival) -> bool {
    replaced() || arrival.header("cookie").contains(COOKIE)
}

fn unkeyed(keyed: bool) -> bool {
    if !keyed {
        println!("SKIP {}", UNRAW);
    }
    !keyed
}

#[test]
fn origin_direct_sends_its_credential_where_the_client_has_no_base() {
    let world = World::new();
    let (options, keyed) = credentialed(vec![("base", text(""))]);
    if unkeyed(keyed) {
        return;
    }
    let client = ProjectNameSDK::new(at_path(&options)).expect("a client");
    let given = jo(vec![("path", text(format!("{}/direct", world.otherhost))), ("method", text("GET"))]);
    let answer = client.direct(given).expect("an answer");
    assert_eq!(Value::Bool(true), getp(&answer, "ok"), "{}", vs::jsonify(&answer, None));
    let sent = world.at("other");
    assert_eq!((0, 1), (world.at("api").len(), sent.len()));
    assert_eq!(world.otherhost, sent[0].origin);
    assert!(sent[0].holds(BEARER), "{:?}", sent[0]);
    assert_eq!(OPT, sent[0].header("x-opt"));
    assert!(cookie_held(&sent[0]), "{:?}", sent[0]);
}

#[test]
fn origin_direct_sends_to_the_base_where_the_client_has_one() {
    let world = World::new();
    let (options, _) = credentialed(vec![("base", text(&world.api))]);
    let client = ProjectNameSDK::new(at_path(&options)).expect("a client");
    let given = jo(vec![("path", text(format!("{}/direct", world.otherhost))), ("method", text("GET"))]);
    let _ = client.direct(given);
    assert_eq!((1, 0), (world.at("api").len(), world.at("other").len()));
}

// A base with a path of its own, so no route of an SDK is one of the server's.
fn based(world: &World) -> Vec<(&'static str, Value)> {
    vec![("base", text(format!("{}/based", world.api)))]
}

// The request of a load at the API: its method, what follows the base, its body.
fn route(world: &World, name: &str) -> Arrival {
    loaded(&credentialed(based(world)).0, name, None);
    let mut sent = world.at("api").remove(0);
    world.reset();
    sent.url = sent.url.strip_prefix("/based").expect("the base's path").to_string();
    sent
}

fn header_held(arrival: &Arrival) -> bool {
    arrival.headers.values().any(|value| value.contains(BEARER))
}

#[test]
fn origin_a_clients_redirect_to_a_declared_server_keeps_its_credential() {
    let Some(name) = loader() else {
        return;
    };
    let world = World::new();
    let (options, keyed) = credentialed(based(&world));
    if unkeyed(keyed) {
        return;
    }
    world.move_to(format!("{}/landed", world.declared));
    loaded(&options, &name, Some(ja(vec![server(&world.declared)])));
    let (api, sent) = (world.at("api"), world.at("other"));
    // A redirect to another origin carries no body, and so ends there.
    if !api[0].body.is_empty() {
        assert_eq!(0, sent.len());
        return;
    }
    if !header_held(&api[0]) {
        println!("SKIP this SDK places its credential outside the headers, where a redirect's Location replaces it");
        return;
    }
    assert_eq!(1, sent.len());
    assert_eq!(format!("{}/landed", world.declared), sent[0].origin.clone() + &sent[0].url);
    assert!(header_held(&sent[0]), "{:?}", sent[0]);
    assert!(cookie_held(&sent[0]), "{:?}", sent[0]);
    assert_eq!(OPT, sent[0].header("x-opt"));
}

// The server variables the API's own base names and leaves empty, each at test
// mode's value: a client that gives no base is refused where one is missing.
fn own_variables(more: Vec<(&str, Value)>) -> Value {
    let defaults = getp(&RUSTCRATE::make_config(), "options");
    let held = walk(&defaults, &path_of("server.variable"));
    let out = Value::empty_map();
    for part in walk(&defaults, &path_of("base")).as_str().unwrap_or("").split('{').skip(1) {
        let name = part.split('}').next().unwrap_or("");
        if get_str(&held, name).map_or(true, |value| value.is_empty()) {
            setp(&out, name, text(format!("test-{}", name)));
        }
    }
    for (name, value) in more {
        setp(&out, name, value);
    }
    out
}

fn empty(map: &Value) -> bool {
    matches!(map, Value::Map(map) if map.borrow().is_empty())
}

// The options of a client that gives no base.
fn baseless(variable: Vec<(&str, Value)>) -> (Value, bool) {
    let own = own_variables(variable);
    credentialed(if empty(&own) { vec![] } else { vec![("server", jo(vec![("variable", own)]))] })
}

fn elsewhere(world: &World) -> Vec<String> {
    world.at("other").iter().map(|one| format!("{} {}{}", one.method, one.origin, one.url)).collect()
}

#[test]
fn origin_an_operation_goes_to_the_server_it_declares() {
    let Some(name) = loader() else {
        return;
    };
    let world = World::new();
    let own = route(&world, &name);
    let declared = format!("{}/up", world.declared);
    let (options, keyed) = baseless(vec![]);
    loaded(&options, &name, Some(ja(vec![server(&declared)])));
    assert_eq!(vec![format!("{} {}{}", own.method, declared, own.url)], elsewhere(&world));
    assert_eq!(0, world.at("api").len());
    assert!(!keyed || world.at("other")[0].holds(BEARER), "sent without its credential");

    world.reset();
    loaded(&credentialed(based(&world)).0, &name, Some(ja(vec![server(&declared)])));
    let sent = world.at("api");
    assert_eq!((1, 0), (sent.len(), world.at("other").len()), "the caller's base did not win");
    assert_eq!(format!("/based{}", own.url), sent[0].url);
}

fn required(answer: Result<Value, ProjectNameError>, name: &str, url: &str) {
    let err = answer.err().expect("a refusal");
    assert_eq!("server_var_required", err.code, "{}", err.msg);
    let words = format!(
        "The server variable '{}' is required: operation \"load\" is sent to {}, which has no \
         default for it. Pass it in the SDK option {}.",
        name,
        url,
        path("server.variable")
    );
    assert!(err.msg.contains(&words), "{}", err.msg);
}

// A server that leaves one variable of its path to the caller.
fn leaving(world: &World, name: &str) -> (String, Value) {
    let url = format!("{}/{{{}}}", world.declared, name);
    let variables = jo(vec![(name, text(""))]);
    let declared = jo(vec![("url", text(&url)), ("variables", variables)]);
    (url, ja(vec![declared]))
}

#[test]
fn origin_a_declared_servers_variable_is_the_callers_to_give() {
    let Some(name) = loader() else {
        return;
    };
    let world = World::new();
    let own = route(&world, &name);
    let (url, declared) = leaving(&world, "zzver");
    loaded(&baseless(vec![("zzver", text("v9"))]).0, &name, Some(vs::clone(&declared)));
    assert_eq!(vec![format!("{} {}/v9{}", own.method, world.declared, own.url)], elsewhere(&world));

    world.reset();
    required(load(&baseless(vec![]).0, &name, Some(declared)), "zzver", &url);
    assert_eq!(0, world.all().len(), "a call without its server variable was sent");
}

// A variable the option's own record gives a default, which a caller's map replaces.
#[test]
fn origin_a_server_variables_own_default_fills_a_declared_server() {
    let own = match entry("server.variable").filter(|entry| entry.active) {
        Some(entry) => entry.default_value(),
        None => Value::Noval,
    };
    let filled = match &own {
        Value::Map(own) => own.borrow().iter().find_map(|(name, value)| {
            let value = value.as_str().filter(|value| !value.is_empty());
            value.map(|value| (name.clone(), value.to_string()))
        }),
        _ => None,
    };
    let Some((zone, value)) = filled else {
        println!("SKIP this SDK's server.variable option has no default of its own");
        return;
    };
    if !empty(&own_variables(vec![])) {
        println!("SKIP this API's own base names a server variable, so a client that sets none is refused");
        return;
    }
    let Some(name) = loader() else {
        return;
    };
    let world = World::new();
    let own = route(&world, &name);
    let (url, declared) = leaving(&world, &zone);
    for (given, sent) in [(vec![], value.as_str()), (vec![(zone.as_str(), text("z2"))], "z2")] {
        world.reset();
        loaded(&baseless(given).0, &name, Some(vs::clone(&declared)));
        let to = format!("{} {}/{}{}", own.method, world.declared, sent, own.url);
        assert_eq!(vec![to], elsewhere(&world));
    }
    world.reset();
    required(load(&baseless(vec![("zzver", text("v9"))]).0, &name, Some(declared)), &zone, &url);
    assert_eq!(0, world.all().len());
}

#[test]
fn origin_the_check_is_in_front_of_a_callers_transport_and_the_mock() {
    let world = World::new();
    let sent: Rc<RefCell<Vec<Value>>> = Default::default();
    let calls = sent.clone();
    let fetch = vfn(move |arg| {
        calls.borrow_mut().push(vs::clone(arg));
        jo(vec![("status", Value::Num(200.0)), ("headers", Value::empty_map()), ("json", json_thunk())])
    });
    let options = jo(vec![
        ("base", text(&world.api)),
        ("system", jo(vec![("fetch", fetch)])),
        ("auth", jo(vec![("active", Value::Bool(false))])),
    ]);
    let caller = ProjectNameSDK::new(at_path(&options)).expect("a client");
    let file = format!("{}/file", world.declared);
    let built = || {
        let def = sent_as("GET", jo(vec![("range", text("bytes=0-9"))]));
        mark_bare(&file, &def);
        def
    };
    let mock = test_sdk(Value::Noval, at_path(&jo(vec![("base", text(&world.api))])));
    for (label, client) in [("a caller's transport", &caller), ("the mock", &mock)] {
        let ctx = called(client, Value::Noval);
        let added = built();
        setp(&getp(&added, "headers"), "authorization", text(format!("Bearer {}", BEARER)));
        let fetch = |url: &str, def: &Value| client.get_utility().fetch(&ctx, url, def);
        refused(label, fetch(&file, &added), "authorization", &[BEARER]);
        refused(label, fetch(&format!("{}/file", world.otherhost), &built()), "URL", &[]);
    }
    assert_eq!(0, sent.borrow().len());
    let ctx = called(&caller, Value::Noval);
    assert_eq!(200, status_of(&caller.get_utility().fetch(&ctx, &file, &built())));
    let sent = sent.borrow();
    assert_eq!(1, sent.len());
    assert_eq!(Some(file), get_str(&sent[0], "0"));
    let def = getp(&sent[0], "1");
    assert_eq!(text("omit"), getp(&def, "credentials"));
    assert_eq!(jo(vec![("range", text("bytes=0-9"))]), getp(&def, "headers"));
}

#[test]
fn origin_a_clients_redirect_elsewhere_drops_its_credential() {
    let Some(name) = loader() else {
        return;
    };
    for declares in [true, false] {
        let world = World::new();
        let to = if declares { &world.otherhost } else { &world.declared };
        world.move_to(format!("{}/landed", to));
        let declared = declares.then(|| ja(vec![server(&world.declared)]));
        loaded(&credentialed(based(&world)).0, &name, declared);
        let sent = world.at("other");
        // A redirect to another origin carries no body, and so ends there.
        if !world.at("api")[0].body.is_empty() {
            assert_eq!(0, sent.len(), "{}", declares);
            continue;
        }
        assert_eq!(1, sent.len(), "{}", declares);
        for name in ["authorization", "cookie"] {
            assert!(!sent[0].headers.contains_key(name), "{}: carried {}", declares, name);
        }
        assert!(!sent[0].holds(BEARER), "{}: carried the credential", declares);
        assert_eq!(OPT, sent[0].header("x-opt"), "{}", declares);
    }
}

// The record of a call is found by its URL, and by the definition that carries it.
#[test]
fn origin_a_bare_request_is_found_by_its_definition_or_its_call() {
    let world = World::new();
    let stack = Stack::new(&world, Case::default());
    let ctx = stack.ctx(Value::Noval);
    let file = format!("{}/file", world.declared);
    let def = sent_as("put", jo(vec![("Range", text(" bytes=0-9 "))]));
    let record = mark_bare(&file, &def);
    assert_eq!((file.as_str(), "PUT"), (record.url.as_str(), record.method.as_str()));
    assert_eq!(Some(&"bytes=0-9".to_string()), record.headers.get("range"));
    let plain = sent_as("PUT", Value::empty_map());
    assert!(bare_of(&ctx, &file, &def).is_some() && bare_of(&ctx, &file, &plain).is_none());
    ctx.out_set("bare", OutVal::Bare(vec![record]));
    assert!(bare_of(&ctx, &file, &plain).is_some());
    assert!(bare_of(&ctx, &format!("{}/other", world.otherhost), &plain).is_some());
    assert!(bare_of(&ctx, &format!("{}/ok", world.api), &plain).is_none());
}
