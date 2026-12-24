// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, an option at a former key or in a former form is refused,
// and only a generated feature can be switched on.

mod common;

use std::cell::RefCell;
use std::rc::Rc;

use common::{at_home, at_path, credential, path_of, place, schemes, slot_ids, PLACING};
use RUSTCRATE::core::helpers::{get_str, getp, ja, jo, vfn};
use RUSTCRATE::core::schema::OPTION;
use RUSTCRATE::utility::clean::base64_encode;
use RUSTCRATE::utility::option::walk;
use RUSTCRATE::utility::voxgigstruct as vs;
use RUSTCRATE::utility::voxgigstruct::get_elem;
use RUSTCRATE::{make_config, test_sdk, CtxSpec, ProjectNameError, ProjectNameSDK, Value};

// The options this SDK takes a credential at: those its first scheme binds,
// else each active secret option outside a feature; two at most.
fn probe_ids() -> Vec<String> {
    let mut ids = slot_ids(&schemes().first().cloned().unwrap_or(Value::Noval));
    if ids.is_empty() {
        ids = OPTION
            .iter()
            .filter(|entry| entry.active && entry.secret && entry.feature.is_none())
            .map(|entry| entry.id.to_string())
            .collect();
    }
    ids.truncate(2);
    ids
}

fn config() -> Value {
    config_with(
        "https://{region}.api.example.test",
        jo(vec![("region", Value::str("eu"))]),
        ja(vec![
            jo(vec![
                ("name", Value::str("production")),
                ("url", Value::str("https://{region}.api.example.test")),
                ("variables", jo(vec![("region", Value::str("eu"))])),
            ]),
            jo(vec![
                ("name", Value::str("sandbox")),
                ("url", Value::str("https://sandbox.example.test")),
            ]),
        ]),
    )
}

fn config_with(base: &str, variables: Value, servers: Value) -> Value {
    let creds = probe_ids().iter().map(|id| Value::str(path_of(id))).collect();
    jo(vec![
        ("main", jo(vec![("name", Value::str("Probe"))])),
        ("feature", jo(vec![("secrets", jo(vec![])), ("test", jo(vec![]))])),
        ("options", at_path(&jo(vec![
            ("base", Value::str(base)),
            ("server", jo(vec![("variable", variables)])),
        ]))),
        ("servers", servers),
        ("credential", ja(creds)),
    ])
}

fn construct(options: Value) -> Result<Value, ProjectNameError> {
    construct_in(config(), options)
}

fn construct_in(config: Value, options: Value) -> Result<Value, ProjectNameError> {
    let client = test_sdk(Value::Noval, Value::Noval);
    let utility = client.get_utility();
    let ctx = utility.make_context(
        CtxSpec {
            options: Some(at_path(&options)),
            config: Some(config),
            client: Some(client.clone()),
            utility: Some(utility.clone()),
            ..Default::default()
        },
        None,
    );
    utility.make_options(&ctx).map(|opts| at_home(&opts))
}

// Options holding a value at each of these ids, beside the others given.
fn holding(ids: &[String], values: &[&str], others: Vec<(&str, Value)>) -> Value {
    let opts = jo(others);
    for (id, value) in ids.iter().zip(values) {
        place(&opts, id, Value::str(*value), false);
    }
    opts
}

// How the refusal tells a caller to switch auth off.
fn auth_off() -> String {
    format!("set {} to false", path_of("auth.active"))
}

fn off() -> Value {
    jo(vec![("active", Value::Bool(false))])
}

fn refused(options: Value, code: &str, words: &[&str]) {
    refused_in(config(), options, code, words)
}

fn refused_in(config: Value, options: Value, code: &str, words: &[&str]) {
    match construct_in(config, options) {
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
    let ids = probe_ids();
    if ids.is_empty() {
        println!("credential: skipped, this SDK takes no credential");
        return;
    }
    let paths: Vec<String> = ids.iter().map(|id| path_of(id)).collect();
    let all = format!("{} option{}", paths.join(" and "), if 1 < paths.len() { "s" } else { "" });
    refused(jo(vec![]), "auth_required", &[all.as_str(), auth_off().as_str()]);
    if 1 < ids.len() {
        let rest = format!("the {} option,", paths[1]);
        refused(holding(&ids[..1], &["k1"], vec![]), "auth_required", &[rest.as_str()]);
        refused(holding(&ids, &["k1", ""], vec![]), "auth_required", &[rest.as_str()]);
    }
    refused(jo(vec![("feature", jo(vec![("secrets", active(false))]))]), "auth_required", &[]);
    refused(jo(vec![("feature", jo(vec![("station", active(false))]))]), "auth_required", &[]);
}

#[test]
fn construction_exemptions() {
    for options in [
        holding(&probe_ids(), &["k1", "s1"], vec![]),
        jo(vec![("auth", off())]),
        jo(vec![("test", active(true))]),
        jo(vec![("feature", jo(vec![("test", active(true))]))]),
        jo(vec![("feature", jo(vec![("secrets", active(true))]))]),
    ] {
        if let Err(err) = construct(options) {
            panic!("expected a client, got {}", err.msg);
        }
    }
}

// Station places the credential at the transport, as secrets does. This port
// has no extend option, so only a generated station can be active.
#[test]
fn construction_an_active_station_exempts_it() {
    if probe_ids().is_empty() {
        println!("station: skipped, this SDK takes no credential");
        return;
    }
    let stationed = || {
        let config = config();
        place(&config, "feature.station", jo(vec![]), true);
        config
    };
    let on = || jo(vec![("feature", jo(vec![("station", active(true))]))]);
    if let Err(err) = construct_in(stationed(), on()) {
        panic!("expected a client, got {}", err.msg);
    }
    refused_in(stationed(), jo(vec![("feature", jo(vec![("station", active(false))]))]), "auth_required", &[]);
    refused(on(), "feature_unknown", &["no feature is named 'station'"]);
}

fn server(name: &str) -> Value {
    jo(vec![("name", Value::str(name))])
}

#[test]
fn construction_names_a_server() {
    let base = |options: Vec<(&str, Value)>| -> String {
        let mut all = vec![("auth", off())];
        all.extend(options);
        get_str(&construct(jo(all)).expect("a client"), "base").unwrap_or_default()
    };
    assert_eq!(base(vec![("server", server("sandbox"))]), "https://sandbox.example.test");
    assert_eq!(base(vec![("server", server("production"))]), "https://eu.api.example.test");
    assert_eq!(
        base(vec![("server", server("sandbox")), ("base", Value::str("http://localhost:9000"))]),
        "http://localhost:9000"
    );
    assert_eq!(base(vec![]), "https://eu.api.example.test");
    let variable = |region: &str| jo(vec![("variable", jo(vec![("region", Value::str(region))]))]);
    assert_eq!(base(vec![("server", variable("us"))]), "https://us.api.example.test");
    let named = construct(jo(vec![("auth", off()), ("server", server("production"))])).expect("a client");
    assert_eq!(
        walk(&named, "server.variable"),
        jo(vec![("region", Value::str("eu"))]),
        "the named server's variables are the client's"
    );
    refused(jo(vec![("auth", off()), ("server", server("prod"))]),
        "server_unknown", &["'prod'", "production, sandbox"]);
    refused(jo(vec![("auth", off()), ("server", server("prod")), ("test", active(true))]),
        "server_unknown", &[]);
}

// A server whose URL names a variable the default leaves empty.
fn tenanted() -> Value {
    let url = "https://{tenant}.example.test/{region}";
    let variables = || jo(vec![("tenant", Value::str("")), ("region", Value::str("eu"))]);
    config_with(url, variables(), ja(vec![jo(vec![
        ("name", Value::str("tenanted")),
        ("url", Value::str(url)),
        ("variables", variables()),
    ])]))
}

#[test]
fn construction_fills_a_server_variable_or_refuses() {
    let base = |options: Vec<(&str, Value)>| -> String {
        let mut all = vec![("auth", off())];
        all.extend(options);
        get_str(&construct_in(tenanted(), jo(all)).expect("a client"), "base").unwrap_or_default()
    };
    let variable = |pairs: Vec<(&str, Value)>| jo(vec![("variable", jo(pairs))]);
    for test in [
        ("test", active(true)),
        ("feature", jo(vec![("test", active(true))])),
    ] {
        assert_eq!(base(vec![test.clone()]), "https://test-tenant.example.test/eu");
        assert_eq!(base(vec![test, ("server", variable(vec![("tenant", Value::str(""))]))]),
            "https://test-tenant.example.test/eu");
    }
    assert_eq!(base(vec![("server", variable(vec![("tenant", Value::str("acme"))]))]),
        "https://acme.example.test/eu");
    assert_eq!(base(vec![("server", variable(vec![
            ("tenant", Value::str("acme")), ("region", Value::str("us"))]))]),
        "https://acme.example.test/us");

    let words = "Probe: the server variable 'tenant' is required: the API base URL is \
        'https://{tenant}.example.test/{region}' \u{2014} pass { server: { variable: { tenant: '...' } } } \
        in the SDK options";
    for server in [
        None,
        Some(variable(vec![("tenant", Value::str(""))])),
        Some(variable(vec![("region", Value::str("us"))])),
    ] {
        let mut options = vec![("auth", off())];
        if let Some(server) = server {
            options.push(("server", server));
        }
        match construct_in(tenanted(), jo(options)) {
            Ok(_) => panic!("a client was made with no tenant"),
            Err(err) => {
                assert_eq!(err.code, "server_var_required", "{}", err.msg);
                assert_eq!(err.msg, words);
            }
        }
    }

    // The URL it quotes is the caller's, which can carry a credential.
    let canary = "Url5ecretCanary";
    let given = format!("https://probe:{}@{{tenant}}.example.test", canary);
    let mut said = Vec::new();
    for mark in [
        jo(vec![("clean", jo(vec![("values", ja(vec![Value::str(canary)]))]))]),
        holding(&probe_ids(), &[canary], vec![]),
    ] {
        if !matches!(&mark, Value::Map(m) if !m.borrow().is_empty()) {
            continue;
        }
        place(&mark, "auth", off(), false);
        place(&mark, "base", Value::str(given.clone()), false);
        match construct_in(tenanted(), mark) {
            Ok(_) => panic!("a client was made with no tenant"),
            Err(err) => {
                assert_eq!(err.code, "server_var_required", "{}", err.msg);
                assert!(!err.msg.contains(canary), "the refusal quotes the credential: {}", err.msg);
                assert!(err.msg.contains("https://probe:[redacted]@{tenant}.example.test"), "{}", err.msg);
                said.push(err.msg);
            }
        }
    }
    println!("server: {} refusal(s) quoting a base URL with a credential, each cleaned", said.len());
}

// An option the spec does not admit is refused with the struct port's own
// message, which quotes the value, cleaned of each value to clean.
#[test]
fn construction_refuses_an_invalid_option() {
    let says = format!("Expected field {} to be map, but found string", path_of("headers"));
    match construct(jo(vec![("auth", off()), ("headers", Value::str("none"))])) {
        Ok(_) => panic!("a client was made with an invalid option"),
        Err(err) => {
            assert_eq!(err.code, "options_invalid", "{}", err.msg);
            assert!(err.msg.starts_with(&says), "{}: {}", says, err.msg);
        }
    }
    let canary = "Inval1dSecretCanary";
    let mut said = 0;
    for mark in [
        jo(vec![("clean", jo(vec![("values", ja(vec![Value::str(canary)]))]))]),
        holding(&probe_ids(), &[canary], vec![]),
    ] {
        if !matches!(&mark, Value::Map(m) if !m.borrow().is_empty()) {
            continue;
        }
        place(&mark, "headers", Value::str(canary), false);
        match construct(mark) {
            Ok(_) => panic!("a client was made with an invalid option"),
            Err(err) => {
                assert_eq!(err.code, "options_invalid", "{}", err.msg);
                assert!(!err.msg.contains(canary), "the refusal quotes the value: {}", err.msg);
                assert!(err.msg.contains("[redacted]"), "{}", err.msg);
                said += 1;
            }
        }
    }
    println!("options: {} invalid option(s) quoting a value to clean, each cleaned", said);
}

#[test]
fn construction_refuses_a_feature_the_sdk_does_not_generate() {
    let nosuch = || jo(vec![("nosuch", active(true))]);
    refused(jo(vec![("auth", off()), ("feature", nosuch())]), "feature_unknown",
        &["no feature is named 'nosuch'", "the SDK generates secrets, test"]);
    let listed = ja(vec![jo(vec![("name", Value::str("nosuch")), ("active", Value::Bool(true))])]);
    refused(jo(vec![("auth", off()), ("feature", listed)]), "feature_unknown", &["'nosuch'"]);
    refused(jo(vec![("feature", jo(vec![("nosuch", active(true)), ("secrets", active(true))]))]),
        "feature_unknown", &["'nosuch'"]);
    refused(jo(vec![
            ("auth", off()),
            ("clean", jo(vec![("values", ja(vec![Value::str("nosuch")]))])),
            ("feature", nosuch()),
        ]),
        "feature_unknown", &["no feature is named '[redacted]'"]);
    for feature in [jo(vec![("nosuch", active(false))]), jo(vec![("nosuch", jo(vec![]))])] {
        if let Err(err) = construct(jo(vec![("auth", off()), ("feature", feature)])) {
            panic!("expected a client, got {}", err.msg);
        }
    }
}

// Either test switch puts a client in test mode: the mock answers, and the
// caller's transport is never asked.
#[test]
fn construction_takes_test_active_as_test_mode() {
    let made = construct(jo(vec![("test", active(true))])).expect("a client");
    assert_eq!(walk(&made, "feature.test.active"), Value::Bool(true), "the mock is on");
    let quiet = construct(jo(vec![("test", active(true)), ("feature", jo(vec![("test", active(false))]))]))
        .expect("a client");
    assert_eq!(walk(&quiet, "feature.test.active"), Value::Bool(false),
        "the caller's own switch for the mock is kept");

    let asked = Rc::new(RefCell::new(0));
    let count = asked.clone();
    let fetch = vfn(move |_| {
        *count.borrow_mut() += 1;
        jo(vec![("status", Value::Num(200.0)), ("statusText", Value::str("OK")),
            ("headers", jo(vec![])), ("body", Value::str("{}")), ("json", vfn(|_| Value::empty_map()))])
    });
    let client = ProjectNameSDK::new(at_path(&jo(vec![
        ("test", active(true)),
        ("base", Value::str(KEYLESS_BASE)),
        ("system", jo(vec![("fetch", fetch)])),
    ])))
    .unwrap_or_else(|err| panic!("no client: {}", err.msg));
    let _ = client.direct(jo(vec![("path", Value::str("/probe")), ("method", Value::str("GET"))]));
    assert_eq!(*asked.borrow(), 0, "a client in test mode asked the caller's transport");
    println!("test.active: the mock is on, and the caller's transport was not asked");
}

// A list replaces the list beneath it whole, the config's and the default alike.
#[test]
fn construction_replaces_a_list_whole() {
    let methods = |list: &[&str]| ja(list.iter().map(|m| Value::str(*m)).collect());
    let made = construct(jo(vec![("auth", off()), ("allow", jo(vec![("method", methods(&["GET"]))]))]))
        .expect("a client");
    assert_eq!(walk(&made, "allow.method"), methods(&["GET"]));

    let cfg = config();
    place(&getp(&cfg, "options"), &path_of("allow.method"), methods(&["GET", "PUT", "POST"]), false);
    let made = construct_in(cfg, jo(vec![("auth", off()), ("allow", jo(vec![("method", methods(&["DELETE"]))]))]))
        .expect("a client");
    assert_eq!(walk(&made, "allow.method"), methods(&["DELETE"]));

    let made = construct(jo(vec![("auth", off()), ("clean", jo(vec![("keys", methods(&["zz"]))]))]))
        .expect("a client");
    assert_eq!(walk(&made, "clean.keys"), methods(&["zz"]));

    let made = construct(jo(vec![("auth", off())])).expect("a client");
    let dflt = OPTION.iter().find(|entry| "allow.method" == entry.id).map(|entry| entry.default_value());
    assert_eq!(Some(walk(&made, "allow.method")), dflt, "the default where none is given");
}

// Each map an option with a default sits in: an empty one is filled, and a
// value of another kind is refused, never replaced by the defaults. So is one
// in place of the feature map that test mode switches the mock on in.
#[test]
fn construction_refuses_a_value_given_where_an_option_takes_a_map() {
    let typed: Vec<_> = OPTION.iter().filter(|entry| entry.active && entry.default.is_some()).collect();
    let mut maps: Vec<String> = typed
        .iter()
        .flat_map(|entry| {
            let keys: Vec<&str> = entry.path.split('.').collect();
            (1..keys.len()).map(move |n| keys[..n].join("."))
        })
        .collect();
    maps.sort();
    maps.dedup();
    assert!(!maps.is_empty(), "this SDK's table has no option with a default inside a map");

    for path in &maps {
        let given = jo(vec![]);
        place(&given, &path_of("base"), Value::str(KEYLESS_BASE), false);
        place(&given, path, jo(vec![]), false);
        place(&given, &path_of("auth.active"), Value::Bool(false), false);
        let client = ProjectNameSDK::new(given).unwrap_or_else(|err| panic!("an empty {}: {}", path, err.msg));
        for entry in typed.iter().filter(|entry| entry.path.starts_with(&format!("{}.", path))) {
            assert_eq!(walk(&client.options(), entry.path), entry.default_value(), "{}", entry.path);
        }
    }

    let option_path = |id: &str| OPTION.iter().find(|entry| id == entry.id).map(|entry| entry.path).unwrap();
    let mut cases: Vec<Value> = Vec::new();
    for path in &maps {
        for value in [Value::Num(123.0), Value::str("x")] {
            let given = jo(vec![]);
            place(&given, path, value, false);
            cases.push(given);
        }
    }
    for path in [option_path("feature").to_string(), path_of("feature.test")] {
        let given = jo(vec![]);
        place(&given, &path, Value::Num(5.0), false);
        place(&given, option_path("test.active"), Value::Bool(true), false);
        cases.push(given);
    }
    for given in &cases {
        match ProjectNameSDK::new(given.clone()) {
            Ok(_) => panic!("{}: a client was built", vs::stringify(given, None, false)),
            Err(err) => assert_eq!(err.code, "options_invalid", "{}: {}", vs::stringify(given, None, false), err.msg),
        }
    }
    println!("construction: refused {} value(s) given where a map is expected", cases.len());
}

// A base of its own, so the client takes the first scheme, not a server's.
const KEYLESS_BASE: &str = "https://keyless.example.test";

fn strings(list: &Value) -> Vec<String> {
    match list {
        Value::List(items) => items.borrow().iter().filter_map(|v| v.as_str().map(String::from)).collect(),
        _ => Vec::new(),
    }
}

type Sent = Rc<RefCell<Vec<(String, Vec<(String, String)>)>>>;

// A transport answering 200 to each request, keeping its URL and headers.
fn recording() -> (Value, Sent) {
    let sent: Sent = Rc::new(RefCell::new(Vec::new()));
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
    (fetch, sent)
}

// Where the client's scheme places a credential: header or query, and the name.
fn placement() -> (String, String) {
    let config = make_config();
    let first = schemes().first().cloned().unwrap_or(Value::Noval);
    let auth = match getp(&first, "auth") {
        Value::Map(_) => getp(&first, "auth"),
        _ => getp(&at_home(&getp(&config, "options")), "auth"),
    };
    let place = get_str(&auth, "in").filter(|w| !w.is_empty()).unwrap_or_else(|| "header".to_string());
    let name = get_str(&auth, "name").unwrap_or_else(|| "authorization".to_string());
    (place, name)
}

// What went out under the scheme's name: a header's value, its name in any
// case, or a query parameter's, its name exactly.
fn credential_sent(sent: &Sent, place: &str, name: &str) -> Option<String> {
    let sent = sent.borrow();
    let (url, headers) = sent.last()?;
    if "query" == place {
        let query = url.split_once('?').map(|(_, q)| q).unwrap_or_default();
        return query.split('&').find_map(|pair| {
            pair.split_once('=').filter(|(key, _)| *key == name).map(|(_, value)| value.to_string())
        });
    }
    headers.iter().find(|(header, _)| header.eq_ignore_ascii_case(name)).map(|(_, value)| value.clone())
}

// Each scheme that places a credential where the primary does reads it from
// the options its slots bind: a key or a token as given, HTTP Basic the user
// and password joined and base64-encoded. With auth off nothing goes out.
#[test]
fn construction_sends_each_scheme_credential_through_its_binding() {
    let (place, name) = placement();
    if "cookie" == place {
        println!("binding: skipped, this SDK places its credential in a cookie");
        return;
    }
    let primary = |scheme: &Value| {
        get_str(&getp(scheme, "auth"), "in").filter(|w| !w.is_empty()).unwrap_or_else(|| "header".to_string())
    };
    let mut kinds = Vec::new();
    for scheme in schemes() {
        let kind = get_str(&scheme, "kind").unwrap_or_default();
        if !PLACING.contains(&kind.as_str()) || primary(&scheme) != place {
            continue;
        }
        let (fetch, sent) = recording();
        let opts = credential(Value::str("K1"), Value::str("S1"), Some(&scheme));
        place_all(&opts, vec![
            ("auth.scheme", getp(&scheme, "name")),
            ("base", Value::str(KEYLESS_BASE)),
            ("system.fetch", fetch),
        ]);
        let client = ProjectNameSDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
        client.direct(jo(vec![("path", Value::str("/bound")), ("method", Value::str("GET"))]))
            .unwrap_or_else(|err| panic!("{}", err.msg));
        let value = credential_sent(&sent, &place, &name)
            .unwrap_or_else(|| panic!("{}: no credential went out: {:?}", kind, sent.borrow()));
        let expected = if "basic" == kind { base64_encode(b"K1:S1") } else { "K1".to_string() };
        assert!(value == expected || value.ends_with(&format!(" {}", expected)),
            "{}: sent {}, wanted {}", kind, value, expected);

        place_all(&opts, vec![("auth.active", Value::Bool(false))]);
        let client = ProjectNameSDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
        client.direct(jo(vec![("path", Value::str("/off")), ("method", Value::str("GET"))]))
            .unwrap_or_else(|err| panic!("{}", err.msg));
        assert_eq!(credential_sent(&sent, &place, &name), None, "{}: a credential went out with auth off", kind);
        kinds.push(kind);
    }
    println!("binding: {} scheme(s) sent their credential, none with auth off: {}", kinds.len(), kinds.join(", "));
}

fn place_all(opts: &Value, pairs: Vec<(&str, Value)>) {
    for (id, value) in pairs {
        place(opts, &path_of(id), value, false);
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
    let required = match getp(&scheme, "credential") {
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
    if keyed_config(&options) {
        println!("keyless: skipped, this SDK's config sets a credential");
        return;
    }

    let (fetch, sent) = recording();
    let opts = jo(vec![("base", Value::str(KEYLESS_BASE)), ("system", jo(vec![("fetch", fetch)]))]);

    if !required.is_empty() {
        match ProjectNameSDK::new(at_path(&opts)) {
            Ok(_) => panic!("a client built without {} was created", required.join(", ")),
            Err(err) => {
                assert_eq!(err.code, "auth_required", "{}", err.msg);
                let off = auth_off();
                for name in required.iter().map(String::as_str).chain([off.as_str()]) {
                    assert!(err.msg.contains(name), "{}: {}", name, err.msg);
                }
            }
        }
        assert_eq!(sent.borrow().len(), 0, "a refused client sent a request");
        println!("keyless: refused without {}", required.join(", "));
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

// Whether the config itself sets a credential the first scheme reads.
fn keyed_config(options: &Value) -> bool {
    let ids = slot_ids(&schemes().first().cloned().unwrap_or(Value::Noval));
    ids.iter().any(|id| matches!(walk(options, id), Value::Str(v) if !v.is_empty()))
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
    let required = named("credential");
    let needs = named("needs");
    if get_str(&scheme, "kind").as_deref() == Some("hmac") {
        println!("keyless: skipped, the first scheme signs, which the hmac feature does");
        return;
    }
    if keyed_config(&options) {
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

    // The extra options sit at the paths this SDK sets them.
    let answer = |extra: Value| -> String {
        let opts = at_path(&jo(vec![("base", Value::str(KEYLESS_BASE)), ("system", jo(vec![("fetch", fetch.clone())]))]));
        if let Value::Map(extra) = extra {
            for (key, val) in extra.borrow().iter() {
                place(&opts, key, val.clone(), false);
            }
        }
        let client = ProjectNameSDK::new(opts).unwrap_or_else(|err| panic!("no client: {}", err.msg));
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
    // Options holding a value at each of these paths.
    let paths_holding = |paths: &[String], value: &str| {
        let opts = Value::empty_map();
        for path in paths {
            place(&opts, path, Value::str(value), false);
        }
        opts
    };

    let bare = "request: 401: Unauthorized";
    let joined = needs.join(" and ");
    let unset = |names: &[String]| {
        format!(": the {} {} not set", names.join(" and "), if 1 < names.len() { "options are" } else { "option is" })
    };
    if required.is_empty() {
        let expected = if needs.is_empty() { bare.to_string() } else { format!("{}{}", bare, unset(&needs)) };
        assert_eq!(answer(Value::Noval), expected);
        println!("keyless: 401 names {}", if needs.is_empty() { "no option" } else { joined.as_str() });
        if 1 < needs.len() {
            let others = &needs[1..];
            assert_eq!(answer(paths_holding(others, "k1")), format!("{}{}", bare, unset(&needs[..1])));
            println!("keyless: 401 with {} set names {}", others.join(" and "), needs[0]);
        }
    }
    if !needs.is_empty() {
        assert_eq!(answer(jo(vec![(path_of("auth").as_str(), off())])),
            format!("{}: auth is switched off for this client", bare));
        println!("keyless: 401 with auth off says so");
    }
    let keyed = answer(if needs.is_empty() {
        at_path(&credential(Value::str("k1"), Value::Noval, None))
    } else {
        paths_holding(&needs, "k1")
    });
    assert_eq!(keyed, bare);
    println!("keyless: 401 with a credential reads {}", keyed);
    if !required.is_empty() {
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
    let place_at = get_str(&auth, "in").filter(|w| !w.is_empty()).unwrap_or_else(|| "header".to_string());
    if "header" != place_at || lower.is_empty() {
        println!("keyless: 401 with the caller's own header: none, the scheme places no header");
        return;
    }
    let own = lower[..1].to_uppercase() + &lower[1..];
    let (mut sent, mut read, mut removed) = (0, 0, 0);
    for auth_off in [false, true] {
        let extra = jo(vec![(path_of("headers").as_str(), jo(vec![(own.as_str(), Value::str("OWN01"))]))]);
        if auth_off {
            place(&extra, &path_of("auth"), off(), false);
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

// A value of the kind an option's earlier form took, beneath a path no option has.
fn earlier_value(from: &str) -> Value {
    match from {
        "null" => Value::Null,
        "map" => jo(vec![("earlier", Value::str("x"))]),
        "list" => ja(vec![Value::str("x")]),
        "number" => Value::Num(2.0),
        "boolean" => Value::Bool(true),
        _ => Value::str("2"),
    }
}

// Each option the model moved, retyped, retired or requires: set where it
// was, set as it was, set at all, or left unset, construction is refused,
// naming where it is set now or what to pass.
#[test]
fn construction_refuses_an_option_where_it_was() {
    let off = || at_path(&jo(vec![("auth", off())]));
    let (mut moved, mut earlier, mut retired, mut unused, mut required) = (0, 0, 0, 0, 0);
    for entry in OPTION.iter() {
        for was in entry.was.iter().filter(|_| entry.active) {
            let given = off();
            vs::set_path(&given, &Value::str(*was), Value::str("x"), None);
            let err = match construct_raw(given) {
                Ok(_) => panic!("the {} option was taken where it was", was),
                Err(err) => err,
            };
            // The deepest key set is the one refused, though a map beneath
            // another moved option sets that option too.
            let said = format!(": the {} option has moved: set {} instead", was, moved_to(was));
            assert_eq!(err.code, "option_moved", "{}", err.msg);
            assert!(err.msg.ends_with(&said), "{}: {}", said, err.msg);
            moved += 1;
        }
        if let Some(form) = &entry.earlier {
            let given = off();
            vs::set_path(&given, &Value::str(form.at), earlier_value(form.from), None);
            let said = format!(": the {} option {}", form.at, form.text);
            match construct_raw(given) {
                Ok(_) => panic!("the {} option was taken as {}", form.at, form.from),
                Err(err) => {
                    assert_eq!(err.code, form.code, "{}", err.msg);
                    assert!(err.msg.ends_with(&said), "{}: {}", said, err.msg);
                }
            }
            earlier += 1;
        }
        if let Some(reason) = entry.retired {
            let given = off();
            vs::set_path(&given, &Value::str(entry.path), Value::str("x"), None);
            let said = format!("the {} option is retired{}", entry.path,
                if reason.is_empty() { String::new() } else { format!(": {}", reason) });
            refused_raw(given, "option_retired", &[said.as_str()]);
            retired += 1;
        }
        if entry.unused.is_some() {
            for at in std::iter::once(&entry.path).chain(entry.was.iter()) {
                if !moved_to(at).is_empty() {
                    continue;
                }
                let given = off();
                vs::set_path(&given, &Value::str(*at), Value::str("x"), None);
                let said = format!(": the {} option is not used: {}", at, unused_at(at).unwrap_or_default());
                refused_raw(given, "option_unused", &[said.as_str()]);
                unused += 1;
            }
        }
    }
    if let Some(first) = OPTION.iter().find(|entry| entry.required) {
        let said = format!("the {} option is required", first.path);
        refused_raw(off(), "option_required", &[said.as_str()]);
        required += OPTION.iter().filter(|entry| entry.required).count();
    }
    println!("options: refused {} moved, {} in an earlier form, {} retired, {} unused, {} required",
        moved, earlier, retired, unused, required);
}

// Where an option set at a former path is set now: each option that names it.
fn moved_to(at: &str) -> String {
    let mut paths: Vec<&str> =
        OPTION.iter().filter(|entry| entry.active && entry.was.contains(&at)).map(|entry| entry.path).collect();
    paths.sort();
    paths.join(" or ")
}

// Why a caller who sets a path no scheme reads is refused: the first option in
// the table that no scheme reads and that sits there.
fn unused_at(at: &str) -> Option<&'static str> {
    OPTION.iter().filter(|entry| entry.unused.is_some())
        .find(|entry| entry.path == at || entry.was.contains(&at)).and_then(|entry| entry.unused)
}

// Whether this SDK's table refuses a key as given: set at a former path, in a
// former form, or retired.
fn refuses(at: &str, value: &Value, code: &str) -> bool {
    OPTION.iter().any(|entry| match code {
        "option_moved" => entry.active && entry.was.contains(&at)
            || entry.earlier.as_ref().is_some_and(|e| e.at == at && e.code == code),
        "option_retired" => entry.retired.is_some() && entry.path == at,
        _ => entry.earlier.as_ref().is_some_and(|e| e.at == at && e.code == code
            && (e.from == "null") == matches!(value, Value::Null)),
    })
}

// Each former form of an option is refused word for word.
#[test]
fn construction_refuses_the_earlier_forms_by_name() {
    let cases: Vec<(&str, Value, &str, String)> = vec![
        ("prefix", Value::str("/v1"), "option_moved", format!("has moved: set {} instead", path_of("path.prefix"))),
        ("suffix", Value::str(".json"), "option_moved", format!("has moved: set {} instead", path_of("path.suffix"))),
        ("maxBuffer", Value::Num(10.0), "option_moved", format!("has moved: set {} instead", path_of("limit.buffer"))),
        ("server", Value::str("sandbox"), "option_moved", format!("has moved: set {} instead", path_of("server.name"))),
        ("server", jo(vec![("region", Value::str("us"))]), "option_moved",
            format!("has moved: set {} instead", path_of("server.variable"))),
        ("auth", Value::Null, "option_retyped", "is a map now: pass { active: false } in place of null".to_string()),
        ("allow.op", Value::str("load,list"), "option_retyped",
            "is a list now: pass ['load', 'list'] in place of 'load,list'".to_string()),
        ("allow.method", Value::str("GET,POST"), "option_retyped",
            "is a list now: pass ['GET', 'POST'] in place of 'GET,POST'".to_string()),
        ("clean.keys", Value::str("key,secret"), "option_retyped",
            "is a list now: pass ['key', 'secret'] in place of 'key,secret'".to_string()),
        ("clean.hint", Value::str("2"), "option_retyped", "is an integer now: pass 2 in place of '2'".to_string()),
        ("entity", jo(vec![]), "option_retired", "is retired: no client reads it".to_string()),
    ];
    let mut pinned = Vec::new();
    for (at, value, code, words) in cases {
        if !refuses(at, &value, code) {
            println!("options: {} is not refused as {} in this SDK", at, code);
            continue;
        }
        let given = jo(vec![]);
        vs::set_path(&given, &Value::str(at), value, None);
        let said = format!("Probe: the {} option {}", at, words);
        match construct_raw(given) {
            Ok(_) => panic!("the {} option was taken as an earlier release took it", at),
            Err(err) => {
                assert_eq!(err.code, code, "{}", err.msg);
                assert_eq!(err.msg, said);
            }
        }
        pinned.push(at);
    }
    println!("options: {} earlier form(s) refused word for word", pinned.len());
}

// Given several keys it refuses, a constructor names the deepest, and of keys
// as deep, the first in its option table: test.entity before entity, though
// entity comes first.
#[test]
fn construction_refuses_the_deepest_key_given() {
    let empty = || jo(vec![]);
    if !refuses("entity", &empty(), "option_retired") || !refuses("test.entity", &empty(), "option_retired") {
        println!("options: deepest skipped, entity and test.entity are not both retired here");
        return;
    }
    let reason = |at: &str| OPTION.iter().find(|entry| at == entry.path).and_then(|entry| entry.retired)
        .unwrap_or_default();
    // Each pair is given in both orders: the table decides, not the caller.
    let ordered = |mut pairs: Vec<(&'static str, Value)>, reverse: bool| {
        if reverse {
            pairs.reverse();
        }
        jo(pairs)
    };
    let said = format!("Probe: the test.entity option is retired: {}", reason("test.entity"));
    for reverse in [false, true] {
        match construct_raw(ordered(vec![("entity", empty()), ("test", jo(vec![("entity", empty())]))], reverse)) {
            Ok(_) => panic!("a client was made with entity and test.entity set"),
            Err(err) => {
                assert_eq!(err.code, "option_retired", "{}", err.msg);
                assert_eq!(err.msg, said);
            }
        }
    }
    let first = OPTION.iter().find_map(|entry| {
        let at = if entry.retired.is_some() { Some(entry.path) } else { None };
        at.filter(|at| ["entity"].contains(at)).or_else(|| {
            entry.was.iter().copied().filter(|_| entry.active).find(|at| ["prefix", "maxBuffer"].contains(at))
        })
    });
    for reverse in [false, true] {
        let given = ordered(
            vec![("entity", empty()), ("prefix", Value::str("/v1")), ("maxBuffer", Value::Num(1.0))], reverse);
        match (construct_raw(given), first) {
            (Err(err), Some(first)) => {
                assert!(err.msg.contains(&format!(": the {} option ", first)), "{}: {}", first, err.msg);
            }
            (made, _) => panic!("expected a refusal: {:?}", made.err().map(|err| err.msg)),
        }
    }
    println!("options: the deepest key refused, then the first in the table");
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
// the client's options() return, at any depth. None of it reaches a
// request or a later read; the field itself is the crate's own.
#[test]
fn a_write_into_the_options_changes_no_request() {
    let (fetch, sent) = recording();
    let (before, after) = ("http://before.example.test", "http://after.example.test");
    let hpath = path_of("headers") + ".x-written";
    let bpath = path_of("base");
    let cases = [
        ("a header added inside the root context's headers", hpath.as_str(), "written"),
        ("base replaced in the root context's options", bpath.as_str(), after),
        ("base replaced in options()", bpath.as_str(), after),
    ];
    for (i, (label, path, value)) in cases.into_iter().enumerate() {
        let client = ProjectNameSDK::new(at_path(&jo(vec![
            ("auth", off()),
            ("base", Value::str(before)),
            ("headers", jo(vec![("x-kept", Value::str("kept"))])),
            ("system", jo(vec![("fetch", fetch.clone())])),
        ])))
        .unwrap_or_else(|err| panic!("no client: {}", err.msg));
        let root = client.get_root_ctx();
        let copy = if 2 == i { client.options() } else { root.options() };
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

        let read = at_home(&client.options());
        assert_eq!(getp(&read, "base"), Value::str(before), "{}: options() reads the base built with", label);
        assert!(getp(&getp(&read, "headers"), "x-written").is_noval(),
            "{}: options() reads a header written in", label);
    }
    println!("options: 3 writes into the copies the client hands out, no request changed");
}
