// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

mod common;

use std::cell::RefCell;
use std::rc::Rc;

use common::{at_home, at_path, home_of, path_of};
use RUSTCRATE::core::helpers::{get_str, getp, ja, jo, vfn};
use RUSTCRATE::core::schema::OPTION;
use RUSTCRATE::utility::option::walk;
use RUSTCRATE::utility::voxgigstruct as vs;
use RUSTCRATE::utility::voxgigstruct::get_elem;
use RUSTCRATE::{make_config, test_sdk, CtxSpec, ProjectNameError, ProjectNameSDK, Value};

fn config() -> Value {
    jo(vec![
        ("main", jo(vec![("name", Value::str("Probe"))])),
        ("feature", jo(vec![("secrets", jo(vec![])), ("test", jo(vec![]))])),
        ("options", at_path(&jo(vec![
            ("base", Value::str("https://{region}.api.example.test")),
            ("server", jo(vec![("region", Value::str("eu"))])),
        ]))),
        ("servers", ja(vec![
            jo(vec![
                ("name", Value::str("production")),
                ("url", Value::str("https://{region}.api.example.test")),
                ("variables", jo(vec![("region", Value::str("eu"))])),
            ]),
            jo(vec![
                ("name", Value::str("sandbox")),
                ("url", Value::str("https://sandbox.example.test")),
            ]),
        ])),
        ("credential", ja(vec![Value::str(path_of("apikey")), Value::str(path_of("secret"))])),
    ])
}

fn construct(options: Value) -> Result<Value, ProjectNameError> {
    let client = test_sdk(Value::Noval, Value::Noval);
    let utility = client.get_utility();
    let ctx = utility.make_context(
        CtxSpec {
            options: Some(at_path(&options)),
            config: Some(config()),
            client: Some(client.clone()),
            utility: Some(utility.clone()),
            ..Default::default()
        },
        None,
    );
    utility.make_options(&ctx).map(|opts| at_home(&opts))
}

// How the refusal tells a caller to switch auth off.
fn auth_off() -> String {
    format!("\"{}\": Value::Null", path_of("auth"))
}

fn refused(options: Value, code: &str, words: &[&str]) {
    match construct(options) {
        Ok(_) => panic!("expected a {} error", code),
        Err(err) => {
            assert_eq!(err.code, code, "{}", err.msg);
            for word in words {
                assert!(err.msg.contains(word), "{}: {}", word, err.msg);
            }
        }
    }
}

fn active(on: bool) -> Value {
    jo(vec![("active", Value::Bool(on))])
}

#[test]
fn construction_refuses_a_client_with_no_credential() {
    let (key, secret) = (path_of("apikey"), path_of("secret"));
    refused(jo(vec![]), "auth_required",
        &[format!("{} and {} options", key, secret).as_str(), auth_off().as_str()]);
    refused(jo(vec![("apikey", Value::str("k1"))]), "auth_required",
        &[format!("the {} option", secret).as_str()]);
    refused(jo(vec![("apikey", Value::str("k1")), ("secret", Value::str(""))]),
        "auth_required", &[format!("the {} option", secret).as_str()]);
    refused(jo(vec![("feature", jo(vec![("secrets", active(false))]))]), "auth_required", &[]);
}

#[test]
fn construction_exemptions() {
    for options in [
        jo(vec![("apikey", Value::str("k1")), ("secret", Value::str("s1"))]),
        jo(vec![("auth", Value::Null)]),
        jo(vec![("test", active(true))]),
        jo(vec![("feature", jo(vec![("test", active(true))]))]),
        jo(vec![("feature", jo(vec![("secrets", active(true))]))]),
    ] {
        if let Err(err) = construct(options) {
            panic!("expected a client, got {}", err.msg);
        }
    }
}

#[test]
fn construction_names_a_server() {
    let base = |options: Vec<(&str, Value)>| -> String {
        let mut all = vec![("auth", Value::Null)];
        all.extend(options);
        get_str(&construct(jo(all)).expect("a client"), "base").unwrap_or_default()
    };
    assert_eq!(base(vec![("server", Value::str("sandbox"))]), "https://sandbox.example.test");
    assert_eq!(base(vec![("server", Value::str("production"))]), "https://eu.api.example.test");
    assert_eq!(
        base(vec![("server", Value::str("sandbox")), ("base", Value::str("http://localhost:9000"))]),
        "http://localhost:9000"
    );
    assert_eq!(base(vec![]), "https://eu.api.example.test");
    assert_eq!(
        base(vec![("server", jo(vec![("region", Value::str("us"))]))]),
        "https://us.api.example.test"
    );
    refused(jo(vec![("auth", Value::Null), ("server", Value::str("prod"))]),
        "server_unknown", &["'prod'", "production, sandbox"]);
    refused(jo(vec![("auth", Value::Null), ("server", Value::str("prod")), ("test", active(true))]),
        "server_unknown", &[]);
}

#[test]
fn construction_refuses_a_feature_the_sdk_does_not_generate() {
    let nosuch = || jo(vec![("nosuch", active(true))]);
    refused(jo(vec![("auth", Value::Null), ("feature", nosuch())]), "feature_unknown",
        &["no feature is named 'nosuch'", "the SDK generates secrets, test"]);
    let listed = ja(vec![jo(vec![("name", Value::str("nosuch")), ("active", Value::Bool(true))])]);
    refused(jo(vec![("auth", Value::Null), ("feature", listed)]), "feature_unknown", &["'nosuch'"]);
    refused(jo(vec![("feature", jo(vec![("nosuch", active(true)), ("secrets", active(true))]))]),
        "feature_unknown", &["'nosuch'"]);
    refused(jo(vec![
            ("auth", Value::Null),
            ("clean", jo(vec![("values", Value::str("nosuch"))])),
            ("feature", nosuch()),
        ]),
        "feature_unknown", &["no feature is named '[redacted]'"]);
    for feature in [jo(vec![("nosuch", active(false))]), jo(vec![("nosuch", jo(vec![]))])] {
        if let Err(err) = construct(jo(vec![("auth", Value::Null), ("feature", feature)])) {
            panic!("expected a client, got {}", err.msg);
        }
    }
}

// A base of its own, so the client takes the first scheme, not a server's.
const KEYLESS_BASE: &str = "https://keyless.example.test";

fn strings(list: &Value) -> Vec<String> {
    match list {
        Value::List(items) => items.borrow().iter().filter_map(|v| v.as_str().map(String::from)).collect(),
        _ => Vec::new(),
    }
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
#[test]
fn construction_keyless() {
    let config = make_config();
    let options = at_home(&getp(&config, "options"));
    let scheme = get_elem(&getp(&config, "schemes"), &Value::Num(0.0), Value::Noval);
    let credential = match getp(&scheme, "credential") {
        Value::List(_) => strings(&getp(&scheme, "credential")),
        _ => strings(&getp(&config, "credential")),
    };
    let auth = match getp(&scheme, "auth") {
        Value::Map(_) => getp(&scheme, "auth"),
        _ => getp(&options, "auth"),
    };
    if get_str(&scheme, "kind").as_deref() == Some("hmac") {
        println!("keyless: skipped, the first scheme signs, which the hmac feature does");
        return;
    }
    if ["apikey", "secret"].iter().any(|name| get_str(&options, name).is_some_and(|v| !v.is_empty())) {
        println!("keyless: skipped, this SDK's config sets a credential");
        return;
    }

    let sent: Rc<RefCell<Vec<(String, Vec<(String, String)>)>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = sent.clone();
    let fetch = vfn(move |args| {
        let url = get_elem(args, &Value::Num(0.0), Value::Noval).as_str().unwrap_or_default().to_string();
        let mut headers = Vec::new();
        if let Value::Map(given) = getp(&get_elem(args, &Value::Num(1.0), Value::Noval), "headers") {
            for (name, value) in given.borrow().iter() {
                headers.push((name.to_lowercase(), value.as_str().unwrap_or_default().to_string()));
            }
        }
        seen.borrow_mut().push((url, headers));
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("body", Value::str("{}")),
            ("json", vfn(|_| Value::empty_map())),
        ])
    });
    let opts = jo(vec![("base", Value::str(KEYLESS_BASE)), ("system", jo(vec![("fetch", fetch)]))]);

    if !credential.is_empty() {
        match ProjectNameSDK::new(at_path(&opts)) {
            Ok(_) => panic!("a client built without {} was created", credential.join(", ")),
            Err(err) => {
                assert_eq!(err.code, "auth_required", "{}", err.msg);
                let off = auth_off();
                for name in credential.iter().map(String::as_str).chain([off.as_str()]) {
                    assert!(err.msg.contains(name), "{}: {}", name, err.msg);
                }
            }
        }
        assert_eq!(sent.borrow().len(), 0, "a refused client sent a request");
        println!("keyless: refused without {}", credential.join(", "));
        return;
    }

    let client = match ProjectNameSDK::new(at_path(&opts)) {
        Ok(client) => client,
        Err(err) => panic!("a client built without a credential was refused: {}", err.msg),
    };
    let res = client
        .direct(jo(vec![("path", Value::str("/keyless")), ("method", Value::str("GET"))]))
        .expect("direct answers");
    assert_eq!(getp(&res, "ok"), Value::Bool(true), "the request failed: {:?}", get_str(&res, "err"));
    let sent = sent.borrow();
    assert_eq!(sent.len(), 1, "one request");

    let (url, headers) = &sent[0];
    let seen = format!("{} {:?}", url, headers);
    let name = get_str(&auth, "name").unwrap_or_default();
    let place = get_str(&auth, "in").filter(|w| !w.is_empty()).unwrap_or_else(|| "header".to_string());
    let mut absent = vec!["authorization".to_string(), "cookie".to_string()];
    if "header" == place && !name.is_empty() {
        absent.push(name.to_lowercase());
    }
    for header in &absent {
        assert!(!headers.iter().any(|(sent, _)| sent == header), "{} was sent: {}", header, seen);
    }
    for (_, value) in headers {
        let word = value.to_lowercase();
        let word = word.split(|c: char| !c.is_alphanumeric() && '_' != c).next().unwrap_or_default();
        assert!("basic" != word && "bearer" != word, "a credential header was sent: {}", seen);
    }
    if "query" == place && !name.is_empty() {
        let query = url.split_once('?').map(|(_, q)| q).unwrap_or_default();
        assert!(!query.split('&').any(|pair| pair.split('=').next() == Some(name.as_str())),
            "the credential parameter was sent: {}", seen);
    }
    println!("keyless: sent 1 request, no credential");
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
#[test]
fn construction_keyless_401() {
    let config = make_config();
    let options = at_home(&getp(&config, "options"));
    let scheme = get_elem(&getp(&config, "schemes"), &Value::Num(0.0), Value::Noval);
    let named = |key: &str| match getp(&scheme, key) {
        Value::List(_) => strings(&getp(&scheme, key)),
        _ => strings(&getp(&config, key)),
    };
    let credential = named("credential");
    let needs = named("needs");
    if get_str(&scheme, "kind").as_deref() == Some("hmac") {
        println!("keyless: skipped, the first scheme signs, which the hmac feature does");
        return;
    }
    if ["apikey", "secret"].iter().any(|name| get_str(&options, name).is_some_and(|v| !v.is_empty())) {
        println!("keyless: skipped, this SDK's config sets a credential");
        return;
    }

    // What the transport was given last, by lower-cased name.
    let given: Rc<RefCell<Vec<(String, String)>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = given.clone();
    let fetch = vfn(move |args| {
        let mut headers = Vec::new();
        if let Value::Map(sent) = getp(&get_elem(args, &Value::Num(1.0), Value::Noval), "headers") {
            for (name, value) in sent.borrow().iter() {
                headers.push((name.to_lowercase(), value.as_str().unwrap_or_default().to_string()));
            }
        }
        *seen.borrow_mut() = headers;
        jo(vec![
            ("status", Value::Num(401.0)),
            ("statusText", Value::str("Unauthorized")),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("body", Value::str("{}")),
            ("json", vfn(|_| Value::empty_map())),
        ])
    });
    let point = || jo(vec![
        ("parts", ja(vec![])),
        ("args", jo(vec![("params", ja(vec![]))])),
        ("params", ja(vec![])),
        ("alias", jo(vec![])),
        ("transform", jo(vec![])),
    ]);

    let answer = |extra: Vec<(&str, Value)>| -> String {
        let mut all = vec![("base", Value::str(KEYLESS_BASE)), ("system", jo(vec![("fetch", fetch.clone())]))];
        all.extend(extra);
        let client = ProjectNameSDK::new(at_path(&jo(all))).unwrap_or_else(|err| panic!("no client: {}", err.msg));
        let utility = client.get_utility();
        let ctx = utility.make_context(
            CtxSpec { opname: Some("list".to_string()), point: Some(point()), ..Default::default() },
            Some(&client.get_root_ctx()),
        );
        utility.make_spec(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
        utility.make_request(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
        utility.make_response(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
        let result = ctx.result.borrow().clone().expect("a result");
        let result = result.borrow();
        let err = result.err.clone().expect("an error");
        assert_eq!(err.code, "request_status", "{}", err.msg);
        assert_eq!(result.status, 401);
        err.msg
    };

    let bare = "request: 401: Unauthorized";
    let joined = needs.join(" and ");
    let unset = |names: &[String]| {
        format!(": the {} {} not set", names.join(" and "), if 1 < names.len() { "options are" } else { "option is" })
    };
    if credential.is_empty() {
        let expected = if needs.is_empty() { bare.to_string() } else { format!("{}{}", bare, unset(&needs)) };
        assert_eq!(answer(vec![]), expected);
        println!("keyless: 401 names {}", if needs.is_empty() { "no option" } else { joined.as_str() });
        if 1 < needs.len() {
            let others = &needs[1..];
            let homes: Vec<String> = others.iter().map(|name| home_of(name)).collect();
            assert_eq!(answer(homes.iter().map(|name| (name.as_str(), Value::str("k1"))).collect()),
                format!("{}{}", bare, unset(&needs[..1])));
            println!("keyless: 401 with {} set names {}", others.join(" and "), needs[0]);
        }
    }
    if !needs.is_empty() {
        assert_eq!(answer(vec![("auth", Value::Null)]),
            format!("{}: auth is switched off for this client", bare));
        println!("keyless: 401 with auth off says so");
    }
    let names: Vec<String> = if needs.is_empty() { vec!["apikey".to_string()] } else { needs.iter().map(|name| home_of(name)).collect() };
    let keyed = answer(names.iter().map(|name| (name.as_str(), Value::str("k1"))).collect());
    assert_eq!(keyed, bare);
    println!("keyless: 401 with a credential reads {}", keyed);
    if !credential.is_empty() {
        return;
    }

    // The caller's own header under the scheme's name, its first letter upper
    // case: where it went out, the refusal names no option.
    let auth = match getp(&scheme, "auth") {
        Value::Map(_) => getp(&scheme, "auth"),
        _ => getp(&options, "auth"),
    };
    // The config omits the name where it is the default.
    let lower = get_str(&auth, "name")
        .unwrap_or_else(|| if needs.is_empty() { String::new() } else { "authorization".to_string() })
        .to_lowercase();
    let place = get_str(&auth, "in").filter(|w| !w.is_empty()).unwrap_or_else(|| "header".to_string());
    if "header" != place || lower.is_empty() {
        println!("keyless: 401 with the caller's own header: none, the scheme places no header");
        return;
    }
    let own = lower[..1].to_uppercase() + &lower[1..];
    let (mut sent, mut read, mut removed) = (0, 0, 0);
    for off in [false, true] {
        let mut extra = vec![("headers", jo(vec![(own.as_str(), Value::str("OWN01"))]))];
        if off {
            extra.push(("auth", Value::Null));
        }
        let said = answer(extra);
        let went = given.borrow().iter().any(|(name, value)| *name == lower && "OWN01" == value);
        if went {
            sent += 1;
            assert_eq!(said, bare, "{} went out, yet the refusal reads: {}", own, said);
            read += 1;
        } else {
            removed += 1;
            assert!(needs.is_empty() || said.starts_with(&format!("{}: ", bare)), "{}", said);
        }
    }
    println!("keyless: 401 with the caller's own header: sent {}, bare {}{}", sent, read,
        if 0 < removed { format!(", removed {}", removed) } else { String::new() });
}

// Each option the model moved, retired or requires: set where it was, set at
// all, or left unset, construction is refused, naming where it is set now.
#[test]
fn construction_refuses_an_option_where_it_was() {
    let off = || at_path(&jo(vec![("auth", Value::Null)]));
    let (mut moved, mut retired, mut required) = (0, 0, 0);
    for entry in OPTION.iter() {
        for was in entry.was {
            let given = off();
            vs::set_path(&given, &Value::str(*was), Value::str("x"), None);
            let err = match construct_raw(given) {
                Ok(_) => panic!("the {} option was taken where it was", was),
                Err(err) => err,
            };
            assert_eq!(err.code, "option_moved", "{}", err.msg);
            // A path beneath another moved option is refused at the outer one.
            let named = OPTION.iter()
                .flat_map(|other| other.was.iter().map(move |at| (*at, other.path)))
                .find(|(at, now)| err.msg.contains(&format!("the {} option has moved: set {} instead", at, now)));
            match named {
                Some((at, _)) => assert!(*was == at || was.starts_with(&format!("{}.", at)), "{}: {}", was, err.msg),
                None => panic!("{}: {}", was, err.msg),
            }
            moved += 1;
        }
        if let Some(reason) = entry.retired {
            let given = off();
            vs::set_path(&given, &Value::str(entry.path), Value::str("x"), None);
            let said = format!("the {} option is retired{}", entry.path,
                if reason.is_empty() { String::new() } else { format!(": {}", reason) });
            refused_raw(given, "option_retired", &[said.as_str()]);
            retired += 1;
        }
    }
    if let Some(first) = OPTION.iter().find(|entry| entry.required) {
        let said = format!("the {} option is required", first.path);
        refused_raw(off(), "option_required", &[said.as_str()]);
        required += OPTION.iter().filter(|entry| entry.required).count();
    }
    println!("options: refused {} moved, {} retired, {} required", moved, retired, required);
}

// As construct, with the options as given, wherever the model sets them.
fn construct_raw(options: Value) -> Result<Value, ProjectNameError> {
    let client = test_sdk(Value::Noval, Value::Noval);
    let utility = client.get_utility();
    let ctx = utility.make_context(
        CtxSpec {
            options: Some(options),
            config: Some(config()),
            client: Some(client.clone()),
            utility: Some(utility.clone()),
            ..Default::default()
        },
        None,
    );
    utility.make_options(&ctx)
}

fn refused_raw(options: Value, code: &str, words: &[&str]) {
    match construct_raw(options) {
        Ok(_) => panic!("expected a {} error", code),
        Err(err) => {
            assert_eq!(err.code, code, "{}", err.msg);
            for word in words {
                assert!(err.msg.contains(word), "{}: {}", word, err.msg);
            }
        }
    }
}

// What a caller can write into: the copies the root context's options() and
// the client's options_map() return, at any depth. None of it reaches a
// request or a later read; the field itself is the crate's own.
#[test]
fn a_write_into_the_options_changes_no_request() {
    let sent: Rc<RefCell<Vec<(String, Vec<(String, String)>)>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = sent.clone();
    let fetch = vfn(move |args| {
        let url = get_elem(args, &Value::Num(0.0), Value::Noval).as_str().unwrap_or_default().to_string();
        let mut headers = Vec::new();
        if let Value::Map(given) = getp(&get_elem(args, &Value::Num(1.0), Value::Noval), "headers") {
            for (name, value) in given.borrow().iter() {
                headers.push((name.to_lowercase(), value.as_str().unwrap_or_default().to_string()));
            }
        }
        seen.borrow_mut().push((url, headers));
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("body", Value::str("{}")),
            ("json", vfn(|_| Value::empty_map())),
        ])
    });
    let (before, after) = ("http://before.example.test", "http://after.example.test");
    let hpath = path_of("headers") + ".x-written";
    let bpath = path_of("base");
    let cases = [
        ("a header added inside the root context's headers", hpath.as_str(), "written"),
        ("base replaced in the root context's options", bpath.as_str(), after),
        ("base replaced in options_map", bpath.as_str(), after),
    ];
    for (i, (label, path, value)) in cases.into_iter().enumerate() {
        let client = ProjectNameSDK::new(at_path(&jo(vec![
            ("auth", Value::Null),
            ("base", Value::str(before)),
            ("headers", jo(vec![("x-kept", Value::str("kept"))])),
            ("system", jo(vec![("fetch", fetch.clone())])),
        ])))
        .unwrap_or_else(|err| panic!("no client: {}", err.msg));
        let root = client.get_root_ctx();
        let copy = if 2 == i { client.options_map() } else { root.options() };
        vs::set_path(&copy, &Value::str(path), Value::str(value), None);
        assert_eq!(walk(&copy, path), Value::str(value), "{}: written in the copy", label);
        assert_ne!(walk(&root.options(), path), Value::str(value), "{}: read again", label);

        sent.borrow_mut().clear();
        let res = client
            .direct(jo(vec![("path", Value::str("/written")), ("method", Value::str("GET"))]))
            .unwrap_or_else(|err| panic!("{}: {}", label, err.msg));
        assert_eq!(getp(&res, "ok"), Value::Bool(true), "{}: the request failed", label);
        let (url, headers) = sent.borrow().first().cloned().unwrap_or_default();
        assert_eq!(url, format!("{}/written", before), "{}: the request goes to the base built with", label);
        assert!(headers.iter().any(|(name, v)| "x-kept" == name && "kept" == v),
            "{}: the header built with is sent: {:?}", label, headers);
        assert!(!headers.iter().any(|(name, _)| "x-written" == name),
            "{}: a header written in is sent: {:?}", label, headers);

        let read = at_home(&client.options_map());
        assert_eq!(getp(&read, "base"), Value::str(before), "{}: options_map reads the base built with", label);
        assert!(getp(&getp(&read, "headers"), "x-written").is_noval(),
            "{}: options_map reads a header written in", label);
    }
    println!("options: 3 writes into the copies the client hands out, no request changed");
}
