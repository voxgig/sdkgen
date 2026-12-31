// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, an option at a former key or in a former form is refused,
// and only a generated feature can be switched on.

mod common;

use std::cell::RefCell;
use std::rc::Rc;

use common::{
    as_given, at_home, at_path, bound, credential, fh_has_feature, filled, path_of, place, schemes, set_ids, sets,
    slot_ids, PLACING,
};
use RUSTCRATE::core::helpers::{get_str, getp, ja, jo, setp, vfn};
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

// The first of the servers the tests declare, by the name this SDK's own has
// where it requires one.
fn probe_server() -> String {
    let example = OPTION.iter().find(|entry| "server.name" == entry.id).and_then(|entry| entry.example);
    example.map_or("production".to_string(), |text| text.trim_matches('"').to_string())
}

fn config() -> Value {
    config_with(
        "https://{region}.api.example.test",
        jo(vec![("region", Value::str("eu"))]),
        ja(vec![
            jo(vec![
                ("name", Value::str(probe_server())),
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

// A base or a scheme filled in here would replace the config's.
fn construct_in(config: Value, options: Value) -> Result<Value, ProjectNameError> {
    let options = filled(&as_given(&options), &[path_of("base"), path_of("auth.scheme")]);
    let client = test_sdk(Value::Noval, Value::Noval);
    let utility = client.get_utility();
    let ctx = utility.make_context(
        CtxSpec {
            options: Some(options),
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

// The active feature that resolves the credential, in these options.
fn resolver(options: &Value) -> Option<&'static str> {
    ["secrets", "station"]
        .into_iter()
        .find(|name| walk(options, &path_of(&format!("feature.{}.active", name))) == Value::Bool(true))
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
    assert_eq!(resolver(&at_path(&on())), Some("station"));
    assert_eq!(resolver(&at_path(&jo(vec![("feature", jo(vec![("station", active(false))]))]))), None);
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
    assert_eq!(base(vec![("server", server(&probe_server()))]), "https://eu.api.example.test");
    assert_eq!(
        base(vec![("server", server("sandbox")), ("base", Value::str("http://localhost:9000"))]),
        "http://localhost:9000"
    );
    assert_eq!(base(vec![]), "https://eu.api.example.test");
    let variable = |region: &str| jo(vec![("variable", jo(vec![("region", Value::str(region))]))]);
    assert_eq!(base(vec![("server", variable("us"))]), "https://us.api.example.test");
    let named = construct(jo(vec![("auth", off()), ("server", server(&probe_server()))])).expect("a client");
    assert_eq!(
        walk(&named, "server.variable"),
        jo(vec![("region", Value::str("eu"))]),
        "the named server's variables are the client's"
    );
    refused(jo(vec![("auth", off()), ("server", server("prod"))]),
        "server_unknown", &["'prod'", &format!("{}, sandbox", probe_server())]);
    refused(jo(vec![("auth", off()), ("server", server("prod")), ("test", active(true))]),
        "server_unknown", &[]);
}

// A server whose URL names a variable the default leaves empty.
fn tenanted() -> Value {
    let url = "https://{tenant}.example.test/{region}";
    let variables = || jo(vec![("tenant", Value::str("")), ("region", Value::str("eu"))]);
    config_with(url, variables(), ja(vec![jo(vec![
        ("name", Value::str(probe_server())),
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
        let client = ProjectNameSDK::new(filled(&given, &[])).unwrap_or_else(|err| panic!("an empty {}: {}", path, err.msg));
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

// What a request carried: its URL, and its headers as spelled.
type Wire = (String, Vec<(String, String)>);
type Sent = Rc<RefCell<Vec<Wire>>>;

fn recording() -> (Value, Sent) {
    answering(200.0, "OK")
}

// A transport answering each request with a status, keeping what it carried.
fn answering(status: f64, text: &'static str) -> (Value, Sent) {
    let sent: Sent = Rc::new(RefCell::new(Vec::new()));
    let seen = sent.clone();
    let fetch = vfn(move |args| {
        let url = get_elem(args, &Value::Num(0.0), Value::Noval).as_str().unwrap_or_default().to_string();
        let mut headers = Vec::new();
        if let Value::Map(given) = getp(&get_elem(args, &Value::Num(1.0), Value::Noval), "headers") {
            for (name, value) in given.borrow().iter() {
                headers.push((name.clone(), value.as_str().unwrap_or_default().to_string()));
            }
        }
        seen.borrow_mut().push((url, headers));
        jo(vec![
            ("status", Value::Num(status)),
            ("statusText", Value::str(text)),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("body", Value::str("{}")),
            ("json", vfn(|_| Value::empty_map())),
        ])
    });
    (fetch, sent)
}

// A header name in lower case, and with its first letter upper case.
fn spellings(name: &str) -> [String; 2] {
    let lower = name.to_lowercase();
    [lower.clone(), lower[..1].to_uppercase() + &lower[1..]]
}

fn header(name: &str, value: &str) -> Value {
    jo(vec![(name, Value::str(value))])
}

// The values a request carries under a header name, however it is spelled.
fn values_of(wire: &Wire, name: &str) -> Vec<String> {
    wire.1.iter().filter(|(key, _)| key.eq_ignore_ascii_case(name)).map(|(_, value)| value.clone()).collect()
}

// Where a scheme sends its credential, and under what name, a header's in lower case.
fn sent_at(scheme: &Value) -> (String, String) {
    let auth = getp(scheme, "auth");
    let place = get_str(&auth, "in").filter(|place| !place.is_empty()).unwrap_or_else(|| "header".to_string());
    let name = get_str(&auth, "name").filter(|name| !name.is_empty()).unwrap_or_else(|| "Authorization".to_string());
    if "header" == place {
        return (place, name.to_lowercase());
    }
    (place, name)
}

// The option that sets a value under a scheme's name for every call: a header
// or a cookie, in each spelling of the header, or a parameter's default.
fn ways(scheme: &Value, value: &str) -> Vec<(&'static str, Value)> {
    let (place, name) = sent_at(scheme);
    let (key, text) = match place.as_str() {
        "query" => return vec![("params", header(&name, value))],
        "cookie" => ("cookie".to_string(), format!("theme=dark; {}={}", name, value)),
        _ => (name, value.to_string()),
    };
    spellings(&key).iter().map(|own| ("headers", header(own, &text))).collect()
}

fn scheme_at(place: &str, name: &str) -> Value {
    jo(vec![("auth", jo(vec![("in", Value::str(place)), ("name", Value::str(name))]))])
}

// The schemes of the first set that place a credential, where a signer signs.
fn first_placers() -> Vec<Value> {
    let first = sets().first().map(|set| items(set, "scheme")).unwrap_or_default();
    first.into_iter().filter(|scheme| !kind_is(scheme, "hmac")).collect()
}

// A key for the first set, which may need no option.
fn first_keys(value: &str) -> Value {
    let needs = first_named("needs");
    if needs.is_empty() {
        return at_path(&credential(Value::str(value), Value::Noval, None));
    }
    let opts = Value::empty_map();
    for path in needs {
        place(&opts, &path, Value::str(value), false);
    }
    opts
}

// A value that went out as a credential is one the cleaned copies mask.
fn registered(client: &Rc<ProjectNameSDK>, value: &str) -> bool {
    let cleaned = client.get_utility().clean(&client.get_root_ctx(), &header("probe", value));
    !format!("{:?}", cleaned).contains(value)
}

// What the last request carried: its URL and every header.
fn wire_text(sent: &Sent) -> String {
    sent.borrow().last().map_or_else(String::new, |(url, headers)| format!("{} {:?}", url, headers))
}

// Each scheme a set sends alone, placing a credential, reads it from the
// options its slots bind: a key or a token as given, HTTP Basic the user and
// password joined and base64-encoded. With auth off nothing goes out.
#[test]
fn construction_sends_each_scheme_credential_through_its_binding() {
    let placing: Vec<Value> = sets()
        .iter()
        .filter_map(|set| {
            let held = items(set, "scheme");
            (1 == held.len()).then(|| held[0].clone())
        })
        .filter(|scheme| get_str(scheme, "kind").is_some_and(|kind| PLACING.contains(&kind.as_str())))
        .collect();
    if placing.is_empty() {
        println!("credential: skipped, this SDK declares no scheme placing a credential that a set sends alone");
        return;
    }
    let pair = base64_encode(b"ZZKEY01:ZZPASS01");
    for scheme in placing {
        let kind = get_str(&scheme, "kind").unwrap_or_default();
        let (fetch, sent) = recording();
        let opts = credential(Value::str("ZZKEY01"), Value::str("ZZPASS01"), Some(&scheme));
        assert!(matches!(&opts, Value::Map(m) if !m.borrow().is_empty()), "{:?}", scheme);
        if let Some(name) = get_str(&scheme, "name").filter(|name| !name.is_empty()) {
            place_all(&opts, vec![("auth.scheme", Value::str(name))]);
        }
        place_all(&opts, vec![("base", Value::str(KEYLESS_BASE)), ("system.fetch", fetch)]);
        let client = ProjectNameSDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
        client.direct(jo(vec![("path", Value::str("/probe")), ("method", Value::str("GET"))]))
            .unwrap_or_else(|err| panic!("{}", err.msg));
        let wire = wire_text(&sent);
        assert!(wire.contains(if "basic" == kind { pair.as_str() } else { "ZZKEY01" }), "{}: {}", kind, wire);

        place_all(&opts, vec![("auth.active", Value::Bool(false))]);
        let client = ProjectNameSDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
        client.direct(jo(vec![("path", Value::str("/off")), ("method", Value::str("GET"))]))
            .unwrap_or_else(|err| panic!("{}", err.msg));
        let off = wire_text(&sent);
        assert!(!off.contains("ZZKEY01") && !off.contains("ZZPASS01") && !off.contains(&pair), "{}: {}", kind, off);
        println!("credential: {} through {}, none with auth off", kind, slot_ids(&scheme).join(", "));
    }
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
    let required = first_named("credential");
    let placing: Vec<Value> = match sets().first() {
        Some(set) => items(set, "scheme").into_iter().filter(|scheme| !kind_is(scheme, "hmac")).collect(),
        None => vec![jo(vec![("auth", getp(&options, "auth"))])],
    };
    if first_signs() {
        println!("keyless: skipped, the first scheme signs, which the hmac feature does");
        return;
    }
    if resolved_config() {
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
    for scheme in &placing {
        let auth = getp(scheme, "auth");
        let name = get_str(&auth, "name").unwrap_or_default();
        let place = get_str(&auth, "in").filter(|w| !w.is_empty()).unwrap_or_else(|| "header".to_string());
        let mut absent = vec!["authorization".to_string(), "cookie".to_string()];
        if "header" == place && !name.is_empty() {
            absent.push(name.to_lowercase());
        }
        for header in &absent {
            assert!(values_of(&sent[0], header).is_empty(), "{} was sent: {}", header, seen);
        }
        if "query" == place && !name.is_empty() {
            let query = url.split_once('?').map(|(_, q)| q).unwrap_or_default();
            assert!(!query.split('&').any(|pair| pair.split('=').next() == Some(name.as_str())),
                "the credential parameter was sent: {}", seen);
        }
    }
    for (_, value) in headers {
        let word = value.to_lowercase();
        let word = word.split(|c: char| !c.is_alphanumeric() && '_' != c).next().unwrap_or_default();
        assert!("basic" != word && "bearer" != word, "a credential header was sent: {}", seen);
    }
    println!("keyless: sent 1 request, no credential");
}

// Whether the config itself sets a credential the first set reads.
fn keyed_config(options: &Value) -> bool {
    bound().iter().any(|id| matches!(walk(options, id), Value::Str(v) if !v.is_empty()))
}

// What the first set is refused without, or the options that set it, by path.
fn first_named(key: &str) -> Vec<String> {
    let config = make_config();
    if let Some(set) = sets().first() {
        let ids = strings(&getp(set, if "needs" == key { "option" } else { "credential" }));
        return ids.iter().map(|id| path_of(id)).collect();
    }
    let scheme = get_elem(&getp(&config, "schemes"), &Value::Num(0.0), Value::Noval);
    match getp(&scheme, key) {
        Value::List(_) => strings(&getp(&scheme, key)),
        _ => strings(&getp(&config, key)),
    }
}

// Whether the first set signs, which the hmac feature does.
fn first_signs() -> bool {
    match sets().first() {
        Some(set) => signing(set),
        None => schemes().first().is_some_and(|scheme| kind_is(scheme, "hmac")),
    }
}

// Whether the config starts a feature that resolves the credential, which
// leaves the keyless tests nothing to prove.
fn resolved_config() -> bool {
    let opts = at_path(&jo(vec![("base", Value::str(KEYLESS_BASE)), ("auth", off())]));
    let client = match ProjectNameSDK::new(opts) {
        Ok(client) => client,
        Err(err) => panic!("no client with auth switched off: {}", err.msg),
    };
    let name = resolver(&client.options());
    if let Some(name) = name {
        println!("keyless: skipped, the {} feature resolves the credential", name);
    }
    name.is_some()
}

// What an unauthorized answer says where the first set lacks these options, and
// the feature that would place a credential for one of its schemes.
fn unset(names: &[String]) -> String {
    let (listed, are, and) = match names {
        [rest @ .., last] if !rest.is_empty() => (format!("{} and {}", rest.join(", "), last), "options are", ", and"),
        _ => (names.concat(), "option is", " and"),
    };
    let first = sets().first().map(|set| items(set, "scheme")).unwrap_or_default();
    let feature = first
        .iter()
        .filter(|scheme| slot_ids(scheme).iter().any(|id| names.contains(&path_of(id))))
        .find_map(|scheme| get_str(scheme, "feature"));
    let off = feature.map_or(String::new(), |name| format!("{} the {} feature is not active", and, name));
    format!(": the {} {} not set{}", listed, are, off)
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
#[test]
fn construction_keyless_401() {
    let config = make_config();
    let options = at_home(&getp(&config, "options"));
    let required = first_named("credential");
    let needs = first_named("needs");
    if first_signs() {
        println!("keyless: skipped, the first scheme signs, which the hmac feature does");
        return;
    }
    if resolved_config() {
        return;
    }
    if keyed_config(&options) {
        println!("keyless: skipped, this SDK's config sets a credential");
        return;
    }

    let answer = |options: Value| answer_401(options, None, Value::Noval).said;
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
    let keyed = answer(first_keys("k1"));
    assert_eq!(keyed, bare);
    println!("keyless: 401 with a credential reads {}", keyed);
    if !required.is_empty() {
        return;
    }

    // What the caller sets under the scheme's name goes out where the client
    // places no credential and gives way to the one it places, once either way,
    // and the refusal names no option. A set of several schemes has no one name.
    let first = sets().first().map(|set| items(set, "scheme")).unwrap_or_default();
    let scheme = first.first().cloned().unwrap_or_else(|| jo(vec![("auth", getp(&options, "auth"))]));
    if 1 < first.len() || (needs.is_empty() && get_str(&getp(&scheme, "auth"), "name").is_none()) {
        println!("keyless: 401 with the caller's own credential: none, the first set has no one name");
        return;
    }
    let (mut sent, mut replaced, mut read) = (0, 0, 0);
    for way in ways(&scheme, "OWN01") {
        for set in ["no key", "auth off", "a key"] {
            let given = if "a key" == set { first_keys("k1") } else { Value::empty_map() };
            if "auth off" == set {
                place_all(&given, vec![("auth", off())]);
            }
            place_all(&given, vec![way.clone()]);
            let got = answer_401(given, Some(&scheme), Value::Noval);
            let value = carried(&got.wire, &scheme).unwrap_or_default();
            if "a key" == set {
                assert!(!value.is_empty() && !value.contains("OWN01") && !value.contains(", "),
                    "{:?} with {}: {:?}", way, set, got.wire);
                replaced += 1;
            } else {
                assert_eq!(value, "OWN01", "{:?} with {}: {:?}", way, set, got.wire);
                sent += 1;
            }
            assert_eq!(got.said, bare, "{:?} with {}", way, set);
            read += 1;
        }
    }
    println!("keyless: 401 with the caller's own {}: sent {}, replaced {}, bare {}",
        sent_at(&scheme).0, sent, replaced, read);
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

// Each option the model moved, retyped or retired: set where it was, set as it
// was, or set at all, construction is refused, naming where it is set now or
// what to pass.
#[test]
fn construction_refuses_an_option_where_it_was() {
    let off = || at_path(&jo(vec![("auth", off())]));
    let (mut moved, mut earlier, mut retired, mut unused) = (0, 0, 0, 0);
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
    println!("options: refused {} moved, {} in an earlier form, {} retired, {} unused",
        moved, earlier, retired, unused);
}

fn active_path(name: &str) -> String {
    path_of(&format!("feature.{}.active", name))
}

// Options for a live client that turns each of these features on.
fn turning_on(names: &[&str], testmode: bool) -> Value {
    let opts = as_given(&jo(vec![("base", Value::str("https://required.example.test")), ("auth", off())]));
    for name in names {
        place(&opts, &active_path(name), Value::Bool(true), false);
    }
    if testmode {
        place(&opts, &path_of("test.active"), Value::Bool(true), false);
    }
    opts
}

// The config as a model that turns the feature on leaves it.
fn switched_on(name: &str) -> Value {
    let config = make_config();
    let path = active_path(name);
    let at = match path.strip_prefix(&format!("{}.{}.", path_of("feature"), name)) {
        Some(inside) => format!("feature.{}.options.{}", name, inside),
        None => format!("options.{}", path),
    };
    place(&config, &at, Value::Bool(true), false);
    config
}

// A client outside test mode has to set a required option, and one of a
// feature's only where it turns the feature on, however it does.
#[test]
fn construction_a_required_option() {
    let required: Vec<_> = OPTION.iter().filter(|entry| entry.required).collect();
    if required.is_empty() {
        println!("required: skipped, this SDK requires no option");
        return;
    }

    // A test client is refused for none, and shows which start with no value.
    let mut names: Vec<&str> = vec![];
    for name in required.iter().filter_map(|entry| entry.feature) {
        if "test" != name && !names.contains(&name) {
            names.push(name);
        }
    }
    let held = made_raw(make_config(), turning_on(&names, true)).unwrap_or_else(|err| panic!("{}", err.msg));
    let starts = made_raw(make_config(), turning_on(&[], true)).unwrap_or_else(|err| panic!("{}", err.msg));
    let unset: Vec<_> = required.into_iter().filter(|entry| match walk(&held, entry.path) {
        Value::Noval | Value::Null => true,
        Value::Str(s) => s.is_empty(),
        _ => false,
    }).collect();
    let own: Vec<&str> =
        names.iter().copied().filter(|name| Value::Bool(true) == walk(&starts, &active_path(name))).collect();

    let (mut refused, mut created) = (0, 0);
    let mut judge = |config: Value, options: Value, on: &[&str]| {
        let want = unset.iter().find(|entry| entry.feature.map_or(true, |name| on.contains(&name)));
        match (made_raw(config, options), want) {
            (Ok(_), None) => created += 1,
            (Err(err), None) => panic!("a client that needs none of them was refused: {}", err.msg),
            (Ok(_), Some(entry)) => panic!("a client without {} was created", entry.path),
            (Err(err), Some(entry)) => {
                assert_eq!(err.code, "option_required", "{}", err.msg);
                assert!(err.msg.ends_with(&format!(": the {} option is required", entry.path)), "{}", err.msg);
                refused += 1;
            }
        }
    };

    judge(make_config(), turning_on(&[], false), &own);
    for name in &names {
        let others: Vec<&str> = own.iter().copied().filter(|one| one != name).collect();
        let with = [others.as_slice(), &[*name]].concat();
        let off = || {
            let opts = turning_on(&[], false);
            place(&opts, &active_path(name), Value::Bool(false), false);
            opts
        };
        judge(make_config(), turning_on(&[*name], false), &with);
        judge(switched_on(name), turning_on(&[], false), &with);
        judge(make_config(), off(), &others);
        judge(switched_on(name), off(), &others);
        if active_path(name) == format!("{}.{}.active", path_of("feature"), name) {
            let listed = turning_on(&[], false);
            place(&listed, &path_of("feature"),
                ja(vec![jo(vec![("name", Value::str(*name)), ("active", Value::Bool(true))])]), true);
            judge(make_config(), listed, &with);
        }
    }
    println!("required: refused {} client(s), created {} with its feature off", refused, created);
}

// A feature that starts has the settings the model gives it, whether its
// switch alone is given or the model starts it, and wherever this SDK sets the
// switch.
#[test]
fn construction_a_feature_that_starts_has_the_models_settings() {
    let features = getp(&make_config(), "feature");
    let names = vs::keysof_vec(&features);
    let mut switches: Vec<Vec<&str>> = vec![vec![]];
    switches.extend(names.iter().map(|name| vec![name.as_str()]));
    let mut held = 0;
    for on in &switches {
        let options = filled(&turning_on(on, false), &[]);
        let made = made_raw(make_config(), options.clone()).unwrap_or_else(|err| panic!("{}", err.msg));
        for name in &names {
            if Value::Bool(true) != walk(&made, &active_path(name)) {
                continue;
            }
            let own = getp(&getp(&features, name), "options");
            for key in vs::keysof_vec(&own) {
                let path = format!("{}.{}.{}", path_of("feature"), name, key);
                if "active" == key || !matches!(walk(&options, &path), Value::Noval | Value::Null) {
                    continue;
                }
                assert_eq!(walk(&made, &path), getp(&own, &key), "{}", path);
                held += 1;
            }
        }
    }
    println!("features: a client held {} setting(s) of the model", held);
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
    made_raw(config(), options)
}

fn made_raw(config: Value, options: Value) -> Result<Value, ProjectNameError> {
    let client = test_sdk(Value::Noval, Value::Noval);
    let utility = client.get_utility();
    let ctx = utility.make_context(
        CtxSpec {
            options: Some(options),
            config: Some(config),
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
            ("path", jo(vec![("prefix", Value::str("")), ("suffix", Value::str(""))])),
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

// ---- sets -----------------------------------------------------------------

fn items(node: &Value, key: &str) -> Vec<Value> {
    match getp(node, key) {
        Value::List(list) => list.borrow().clone(),
        _ => Vec::new(),
    }
}

fn named_of(node: &Value) -> String {
    get_str(node, "name").unwrap_or_default()
}

fn kind_is(scheme: &Value, kind: &str) -> bool {
    get_str(scheme, "kind").as_deref() == Some(kind)
}

fn signing(set: &Value) -> bool {
    items(set, "scheme").iter().any(|scheme| kind_is(scheme, "hmac"))
}

fn required_of(set: &Value) -> Vec<String> {
    strings(&getp(set, "credential"))
}

// Options holding a value at the path of each of these options.
fn holding_paths(ids: &[String], value: &str) -> Value {
    let opts = Value::empty_map();
    for id in ids {
        place(&opts, &path_of(id), Value::str(value), false);
    }
    opts
}

// The options with auth naming a set, its other auth options gone.
fn naming(options: Value, set: &str) -> Value {
    place(&options, "auth", jo(vec![("scheme", Value::str(set))]), true);
    options
}

// The options with a base of their own, which leaves the set to the caller
// and the values.
fn with_base(options: Value) -> Value {
    let given = jo(vec![("base", Value::str(KEYLESS_BASE))]);
    if let Value::Map(map) = &options {
        for (key, val) in map.borrow().iter() {
            setp(&given, key, val.clone());
        }
    }
    given
}

// The options a client of this SDK's own config makes, where the generator
// sets each.
fn chose(options: Value) -> Result<Value, ProjectNameError> {
    construct_in(make_config(), with_base(options))
}

fn chosen(options: Value) -> String {
    match chose(options) {
        Ok(opts) => get_str(&walk(&opts, "auth"), "scheme").unwrap_or_default(),
        Err(err) => panic!("no client: {}: {}", err.code, err.msg),
    }
}

fn refused_by(options: Value, code: &str, words: &[&str]) {
    refused_in(make_config(), with_base(options), code, words)
}

// A value for each option a set's schemes read, and the signer on where the
// set signs and this SDK carries it.
fn keys_of(set: &Value) -> Value {
    let keys = holding_paths(&set_ids(set), "v1");
    if signing(set) && fh_has_feature("hmac") {
        place(&keys, &path_of("feature.hmac.active"), Value::Bool(true), false);
    }
    keys
}

// The options with the secrets and station features off, where this SDK carries
// them: a model that switches one on exempts every client from the refusal.
fn quietly(options: Value) -> Value {
    for name in ["secrets", "station"].into_iter().filter(|name| fh_has_feature(name)) {
        place(&options, &path_of(&format!("feature.{}.active", name)), Value::Bool(false), false);
    }
    options
}

// Whether a client of a set can be built outside test mode.
fn buildable(set: &Value) -> bool {
    !signing(set) || fh_has_feature("hmac") || required_of(set).is_empty()
}

struct Refused {
    client: Rc<ProjectNameSDK>,
    wire: Wire,
    said: String,
}

// A request the server refuses as unauthorized, for a client of these options:
// what it sent, and the message. Its operation declares the scheme's name as an
// argument, which the match gives or not.
fn answer_401(options: Value, scheme: Option<&Value>, reqmatch: Value) -> Refused {
    refused_call(options, scheme, CtxSpec { reqmatch: Some(reqmatch), ..Default::default() })
}

fn refused_call(options: Value, scheme: Option<&Value>, call: CtxSpec) -> Refused {
    let (fetch, sent) = answering(401.0, "Unauthorized");
    let given = jo(vec![("base", Value::str(KEYLESS_BASE)), ("system", jo(vec![("fetch", fetch)]))]);
    if let Value::Map(map) = &options {
        for (key, val) in map.borrow().iter() {
            setp(&given, key, val.clone());
        }
    }
    let client = ProjectNameSDK::new(at_path(&given)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
    let utility = client.get_utility();
    let args = jo(vec![("params", ja(vec![]))]);
    if let Some((place, name)) = scheme.map(sent_at) {
        let arg = jo(vec![("name", Value::str(&name)), ("orig", Value::str(&name)), ("kind", Value::str(&place))]);
        setp(&args, &place, ja(vec![arg]));
    }
    let point = jo(vec![
        ("parts", ja(vec![])),
        ("args", args),
        ("params", ja(vec![])),
        ("alias", jo(vec![])),
        ("transform", jo(vec![])),
    ]);
    let ctx = utility.make_context(
        CtxSpec { opname: Some("list".to_string()), point: Some(point), ..call },
        Some(&client.get_root_ctx()),
    );
    utility.make_spec(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    utility.make_request(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    utility.make_response(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    let result = ctx.result.borrow().clone().expect("a result");
    let result = result.borrow();
    let err = result.err.clone().expect("an error");
    assert_eq!(err.code, "request_status", "{}", err.msg);
    assert_eq!(result.status, 401, "{}", err.msg);
    let wire = sent.borrow().last().cloned().unwrap_or_default();
    Refused { client, wire, said: err.msg }
}

// A set is named by its schemes' declared names joined by +, in any order; a
// set of one scheme by that name, or by a kind no other scheme has. A name no
// set sends alone, an unknown name and a shared kind are refused, listing the sets.
#[test]
fn construction_auth_scheme_names_a_set() {
    let all = sets();
    let named: Vec<Value> = all.iter().filter(|set| !named_of(set).is_empty() && buildable(set)).cloned().collect();
    if named.is_empty() {
        println!("sets: skipped, this SDK declares no named set");
        return;
    }
    let mut declared: Vec<Value> = Vec::new();
    for scheme in all.iter().flat_map(|set| items(set, "scheme")) {
        match declared.iter().position(|held| named_of(held) == named_of(&scheme)) {
            Some(at) => declared[at] = scheme,
            None => declared.push(scheme),
        }
    }
    let kinds: Vec<String> = declared.iter().map(|scheme| get_str(scheme, "kind").unwrap_or_default()).collect();
    let is_name = |kind: &str| declared.iter().any(|scheme| named_of(scheme) == kind);
    let mut bykind = 0;
    for set in &named {
        let names: Vec<String> = items(set, "scheme").iter().map(named_of).collect();
        let reversed: Vec<String> = names.iter().rev().cloned().collect();
        for name in [named_of(set), reversed.join("+")] {
            assert_eq!(chosen(naming(keys_of(set), &name)), named_of(set), "{}", name);
        }
        let kind = get_str(&items(set, "scheme")[0], "kind").unwrap_or_default();
        if 1 == names.len() && 1 == kinds.iter().filter(|held| **held == kind).count() && !is_name(&kind) {
            assert_eq!(chosen(naming(keys_of(set), &kind)), named_of(set), "{}", kind);
            bykind += 1;
        }
    }
    let listed = all.iter().map(named_of).collect::<Vec<String>>().join(", ");
    refused_by(naming(Value::empty_map(), "zznoset"), "scheme_unknown", &["'zznoset'", listed.as_str()]);
    let alone: Vec<String> = all
        .iter()
        .filter_map(|set| {
            let held = items(set, "scheme");
            (1 == held.len()).then(|| named_of(&held[0]))
        })
        .collect();
    let inner = declared.iter().find(|scheme| !alone.contains(&named_of(scheme)));
    if let Some(inner) = inner {
        let holder = all
            .iter()
            .find(|set| items(set, "scheme").iter().any(|held| named_of(held) == named_of(inner)))
            .map(named_of)
            .unwrap_or_default();
        let quoted = format!("'{}'", named_of(inner));
        refused_by(naming(Value::empty_map(), &named_of(inner)), "scheme_unknown", &[quoted.as_str(), holder.as_str()]);
    }
    let shared = kinds.iter().find(|kind| 1 < kinds.iter().filter(|held| held == kind).count() && !is_name(kind));
    if let Some(shared) = shared {
        let quoted = format!("'{}'", shared);
        refused_by(naming(Value::empty_map(), shared), "scheme_ambiguous", &[quoted.as_str()]);
    }
    println!("sets: named {} set(s), {} by kind, refused {} name(s)", named.len(), bykind,
        1 + usize::from(inner.is_some()) + usize::from(shared.is_some()));
}

// With none named, the server in use names the set; else the first set whose
// every option has a value; else the first, sent with what it has.
#[test]
fn construction_with_no_set_named_the_first_whose_every_option_has_a_value() {
    let all = sets();
    let usable: Vec<Value> = all.iter().filter(|set| buildable(set)).cloned().collect();
    if all.len() < 2 || usable.len() < 2 {
        println!("sets: skipped, this SDK declares one set");
        return;
    }
    let mut met = 0;
    for set in &usable {
        let given = set_ids(set);
        let expected = all
            .iter()
            .find(|held| set_ids(held).iter().all(|id| given.contains(id)))
            .map(named_of)
            .unwrap_or_default();
        assert_eq!(chosen(keys_of(set)), expected, "{}", named_of(set));
        if expected == named_of(set) {
            met += 1;
        }
    }
    assert_eq!(chosen(jo(vec![("test", active(true))])), named_of(&all[0]));
    let mut byserver = 0;
    for server in items(&make_config(), "servers") {
        let Value::Str(setname) = getp(&server, "set") else {
            continue;
        };
        let Some(set) = all.iter().find(|set| named_of(set) == setname) else {
            continue;
        };
        if !buildable(set) {
            continue;
        }
        let opts = keys_of(set);
        place(&opts, "server", jo(vec![("name", getp(&server, "name"))]), true);
        assert_eq!(chosen(opts), named_of(set), "{}", named_of(&server));
        byserver += 1;
    }
    println!("sets: chose {} of {} set(s) by their values, {} by the server", met, usable.len(), byserver);
}

// Where the project requires its credential, a client no set of which it can
// send is refused, naming every set that needs one, sets by or and options by
// and; a set the caller names is refused without its own options, by path.
#[test]
fn construction_refuses_a_client_that_can_send_no_set_naming_each() {
    let all = sets();
    let required: Vec<Value> = all.iter().filter(|set| !required_of(set).is_empty()).cloned().collect();
    if required.is_empty() || required_of(&all[0]).is_empty() {
        println!("sets: skipped, this SDK's project requires no credential of its first set");
        return;
    }
    let paths = |set: &Value| required_of(set).iter().map(|id| path_of(id)).collect::<Vec<String>>();
    let words = if 1 < required.len() {
        let each: Vec<String> = required
            .iter()
            .map(|set| paths(set).iter().map(|path| format!("`{}`", path)).collect::<Vec<String>>().join(" and "))
            .collect();
        format!("set {}", each.join(", or "))
    } else {
        format!("set the {} option", paths(&all[0]).join(" and "))
    };
    refused_by(quietly(Value::empty_map()), "auth_required", &[words.as_str(), auth_off().as_str()]);
    let mut named = 0;
    for set in required.iter().filter(|set| !named_of(set).is_empty() && buildable(set)) {
        let own = format!("set the {} option", paths(set).join(" and "));
        refused_by(naming(quietly(Value::empty_map()), &named_of(set)), "auth_required", &[own.as_str()]);
        if let Err(err) = chose(naming(quietly(keys_of(set)), &named_of(set))) {
            panic!("{}: no client: {}", named_of(set), err.msg);
        }
        named += 1;
    }
    println!("sets: refused naming {} set(s), and {} named set(s) without their own options", required.len(), named);
}

// auth.name and auth.prefix place the credential of a set of one scheme; a
// set of several places each where the API declares it, and refuses either.
#[test]
fn construction_a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix() {
    let several: Vec<Value> =
        sets().into_iter().filter(|set| 1 < items(set, "scheme").len() && buildable(set)).collect();
    if several.is_empty() {
        println!("sets: skipped, every set of this SDK holds one scheme");
        return;
    }
    for set in &several {
        for key in ["name", "prefix"] {
            let opts = keys_of(set);
            place(&opts, "auth", jo(vec![("scheme", Value::str(named_of(set))), (key, Value::str("zz"))]), true);
            let quoted = format!("'{}'", named_of(set));
            let path = path_of(&format!("auth.{}", key));
            refused_by(opts, "set_placement", &[quoted.as_str(), path.as_str()]);
        }
    }
    println!("sets: refused auth.name and auth.prefix for {} set(s) of several schemes", several.len());
}

// A client of these options, and what one direct call of it carried.
fn sent_with(options: Value, call: Vec<(&str, Value)>) -> (Rc<ProjectNameSDK>, Wire) {
    let (fetch, sent) = recording();
    let opts = vs::clone(&options);
    place_all(&opts, vec![("base", Value::str(KEYLESS_BASE)), ("system.fetch", fetch)]);
    let client = ProjectNameSDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
    let mut args = vec![("path", Value::str("/probe")), ("method", Value::str("GET"))];
    args.extend(call);
    let res = client.direct(jo(args)).unwrap_or_else(|err| panic!("{}", err.msg));
    assert!(matches!(getp(&res, "ok"), Value::Bool(true)), "the request failed: {:?}", get_str(&res, "err"));
    assert_eq!(sent.borrow().len(), 1, "one request");
    let wire = sent.borrow()[0].clone();
    (client, wire)
}

fn pct_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out: Vec<u8> = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        match text.get(i + 1..i + 3).filter(|hex| b'%' == bytes[i] && hex.bytes().all(|c| c.is_ascii_hexdigit())) {
            Some(hex) => {
                out.push(u8::from_str_radix(hex, 16).unwrap_or(0));
                i += 3;
            }
            None => {
                out.push(bytes[i]);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

// What one request carries under a scheme, where that scheme places it.
fn carried(wire: &Wire, scheme: &Value) -> Option<String> {
    let (place, name) = sent_at(scheme);
    let url = &wire.0;
    let mut found: Vec<String> = Vec::new();
    match place.as_str() {
        "query" => {
            if let Some((_, query)) = url.split_once('?') {
                for pair in query.split('&') {
                    let (key, val) = pair.split_once('=').unwrap_or((pair, ""));
                    if name == pct_decode(key) {
                        found.push(pct_decode(val));
                    }
                }
            }
        }
        "cookie" => {
            for piece in values_of(wire, "cookie").join(", ").split(';') {
                let (key, val) = piece.trim().split_once('=').unwrap_or((piece.trim(), ""));
                if name == key {
                    found.push(val.to_string());
                }
            }
        }
        _ => found.extend(values_of(wire, &name)),
    }
    (!found.is_empty()).then(|| found.join(", "))
}

fn formed(scheme: &Value, value: &str) -> String {
    let auth = getp(scheme, "auth");
    let prefix = match (get_str(&auth, "in").as_deref().unwrap_or("header"), getp(&auth, "prefix")) {
        ("header", Value::Str(prefix)) => prefix,
        _ => String::new(),
    };
    if prefix.is_empty() {
        value.to_string()
    } else {
        format!("{} {}", prefix, value)
    }
}

fn placing(set: &Value) -> bool {
    items(set, "scheme")
        .iter()
        .all(|scheme| get_str(scheme, "kind").is_some_and(|kind| PLACING.contains(&kind.as_str())))
}

// Where among the schemes of a set those are whose credential goes out: of
// those that send under one name in one place, the last.
fn sending(held: &[Value]) -> Vec<usize> {
    (0..held.len()).filter(|&i| held[i + 1..].iter().all(|other| sent_at(other) != sent_at(&held[i]))).collect()
}

// Where among the schemes of a set those are that share their place with none.
fn unshared(held: &[Value]) -> Vec<usize> {
    sending(held).into_iter().filter(|&i| held[..i].iter().all(|other| sent_at(other) != sent_at(&held[i]))).collect()
}

// With no feature placing it, each scheme of a set of several sends its own
// options where the API declares it, whether the set is named or chosen by
// its values. Of schemes that share a place the last one's credential is there.
#[test]
fn construction_a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it() {
    let several: Vec<Value> =
        sets().into_iter().filter(|set| 1 < items(set, "scheme").len() && placing(set)).collect();
    if several.is_empty() {
        println!("sets: skipped, this SDK declares no set of several schemes that each place a credential");
        return;
    }
    let mut count = 0;
    for set in &several {
        let held = items(set, "scheme");
        let own: Vec<(String, String)> =
            (0..held.len()).map(|i| (format!("ZZSET{}A", i), format!("ZZSET{}B", i))).collect();
        let keys = Value::empty_map();
        for (scheme, (value, second)) in held.iter().zip(&own) {
            let second = if kind_is(scheme, "basic") { Value::str(second) } else { Value::Noval };
            if let Value::Map(given) = credential(Value::str(value), second, Some(scheme)) {
                for (key, val) in given.borrow().iter() {
                    setp(&keys, key, val.clone());
                }
            }
        }
        let mut ways = vec![naming(vs::clone(&keys), &named_of(set))];
        if named_of(set) == chosen(vs::clone(&keys)) {
            ways.push(keys);
        }
        for options in ways {
            let (_, wire) = sent_with(quietly(options), vec![]);
            for i in sending(&held) {
                let (scheme, (value, second)) = (&held[i], &own[i]);
                let value = if kind_is(scheme, "basic") {
                    base64_encode(format!("{}:{}", value, second).as_bytes())
                } else {
                    value.clone()
                };
                assert_eq!(carried(&wire, scheme), Some(formed(scheme, &value)), "{}: {}: {:?}",
                    named_of(set), named_of(scheme), wire);
                count += 1;
            }
        }
    }
    println!("sets: placed {} credential(s) of {} set(s) of several schemes, each where its scheme declares it",
        count, several.len());
}

// auth.name moves the credential of a set of one scheme. What the caller sets
// under either name goes out where the client places none, and is a value to
// clean; both names give way to a credential the client places.
#[test]
fn construction_what_a_caller_sets_under_a_renamed_credential() {
    let lone = sets().first().is_some_and(|set| 1 == items(set, "scheme").len());
    let declared = first_placers().first().cloned().filter(|_| lone);
    let (Some(declared), false) = (declared, keyed_config(&at_home(&getp(&make_config(), "options")))) else {
        println!("renamed: skipped, the first set of this SDK places no one credential a client could rename");
        return;
    };
    if resolved_config() {
        return;
    }
    let renamed = "X-App-Id";
    let place = sent_at(&declared).0;
    let moved = scheme_at(&place, renamed);
    let mut without = vec![vec![("auth.active", Value::Bool(false))]];
    if first_named("credential").is_empty() {
        without.push(vec![]);
    }
    let (mut sent, mut replaced) = (0, 0);
    for scheme in [&declared, &moved] {
        for way in ways(scheme, "RENAMED01") {
            let answer = |opts: Value| {
                place_all(&opts, vec![("auth.name", Value::str(renamed)), way.clone()]);
                answer_401(opts, Some(scheme), Value::Noval)
            };
            for more in &without {
                let opts = Value::empty_map();
                place_all(&opts, more.clone());
                let got = answer(opts);
                assert_eq!(carried(&got.wire, scheme).as_deref(), Some("RENAMED01"),
                    "{:?} with {:?}: {:?}", way, more, got.wire);
                assert!(registered(&got.client, "RENAMED01"), "{:?} went out unregistered", way);
                sent += 1;
            }
            let wire = answer(first_keys("KEYED01")).wire;
            let value = carried(&wire, &moved).unwrap_or_default();
            assert!(!value.is_empty() && !value.contains(", ") && !format!("{:?}", wire).contains("RENAMED01"),
                "{:?} went out beside the credential: {:?}", way, wire);
            replaced += 1;
        }
    }
    println!("renamed: the caller's {} went out {} time(s) and gave way {} time(s)", place, sent, replaced);
}

// A client's header replaces the default of the same name, so one goes out.
#[test]
fn construction_a_clients_header_replaces_a_default_whatever_its_case() {
    let Value::Map(defaults) = getp(&at_home(&getp(&make_config(), "options")), "headers") else {
        println!("headers: skipped, this SDK sends no header by default");
        return;
    };
    let names: Vec<String> = defaults.borrow().keys().cloned().collect();
    for name in names {
        for own in spellings(&name) {
            let options = Value::empty_map();
            place_all(&options, vec![("auth", off()), ("headers", header(&own, "CLIENT01"))]);
            let (_, wire) = sent_with(options, vec![]);
            assert_eq!(values_of(&wire, &name), ["CLIENT01"], "{}: {:?}", own, wire);
        }
    }
}

// What a call passes under a name, itself or as its operation's argument, goes
// out in place of the client's and of the credential, and the call is not
// changed. A query argument gives way to the credential, and is then no secret.
#[test]
fn construction_what_a_call_passes_replaces_the_clients_whatever_a_headers_case() {
    let lone = sets().first().is_some_and(|set| 1 == items(set, "scheme").len());
    let mut cases = vec![(scheme_at("header", "x-probe-a"), false)];
    for declared in first_placers().into_iter().take(1) {
        cases.push((declared.clone(), false));
        if lone {
            cases.push((declared, true));
        }
    }
    let mut sent = 0;
    for (i, (scheme, keyed)) in cases.iter().enumerate() {
        let (place, name) = sent_at(scheme);
        let calls = if "query" == place {
            vec![("query", header(&name, "CALL01")), ("path", Value::Str(format!("/probe?{}=CALL01", name)))]
        } else {
            ways(scheme, "CALL01").into_iter().rev().collect()
        };
        let clients = ways(scheme, "CLIENT01");
        for (j, call) in calls.iter().enumerate() {
            let options = || {
                let opts = if *keyed { first_keys("KEYED01") } else { Value::empty_map() };
                if !keyed {
                    place_all(&opts, vec![("auth", off())]);
                }
                place_all(&opts, vec![clients[j % clients.len()].clone()]);
                opts
            };
            let passed = format!("{:?}", call);
            let (client, wire) = sent_with(options(), vec![call.clone()]);
            assert_eq!(carried(&wire, scheme).as_deref(), Some("CALL01"), "{}: {:?}", passed, wire);
            assert_eq!(format!("{:?}", call), passed, "the call was changed");
            assert!(0 == i || registered(&client, "CALL01"), "{} went out unregistered", passed);
            let argued = answer_401(options(), Some(scheme), header(&name, "CALL01"));
            let yields = "query" == place && *keyed;
            let want = if yields { "KEYED01" } else { "CALL01" };
            assert_eq!(carried(&argued.wire, scheme).as_deref(), Some(want), "an argument: {:?}", argued.wire);
            assert!(!yields || !registered(&argued.client, "CALL01"), "what gave way was registered");
            // Through a binary handle, what the entity's match holds is the call's own.
            let transfer = jo(vec![("slot", Value::str("")), ("direction", Value::str("write"))]);
            let filed = refused_call(options(), Some(scheme), CtxSpec {
                mtch: Some(header(&name, "HELD01")),
                ctrl: Some(jo(vec![("transfer", transfer)])),
                ..Default::default()
            });
            let want = if yields { "KEYED01" } else { "HELD01" };
            assert_eq!(carried(&filed.wire, scheme).as_deref(), Some(want), "a handle: {:?}", filed.wire);
            sent += if yields { 1 } else { 2 };
        }
    }
    println!("call: what a call passed went out {} time(s)", sent);
}

// In a set of several, what the caller sets stands in for the one scheme it names
// and goes out beside the credentials of the others. Under the first set's
// name it gives way to another set, and goes out where that one sends nothing.
#[test]
fn construction_what_a_caller_sets_beside_a_set() {
    let first = first_placers();
    let shares =
        |set: &Value| items(set, "scheme").iter().any(|scheme| first.iter().any(|one| sent_at(one) == sent_at(scheme)));
    let raw: Vec<Value> =
        sets().into_iter().filter(|set| required_of(set).is_empty() && placing(set)).collect();
    let alone = |set: &Value| !unshared(&items(set, "scheme")).is_empty();
    let several: Vec<&Value> = raw.iter().filter(|set| 1 < items(set, "scheme").len() && alone(set)).collect();
    let others: Vec<&Value> = raw.iter().filter(|set| !first.is_empty() && !shares(set)).collect();
    if several.is_empty() && others.is_empty() {
        println!("sets: skipped, no set of this SDK leaves a name for the caller to set");
        return;
    }
    if resolved_config() {
        return;
    }
    let send = |set: &Value, scheme: &Value, way: &(&'static str, Value), keys: Value| {
        place_all(&keys, vec![way.clone()]);
        answer_401(naming(keys, &named_of(set)), Some(scheme), Value::Noval)
    };

    let (mut beside, mut dropped, mut kept) = (0, 0, 0);
    for set in several {
        let held = items(set, "scheme");
        for i in unshared(&held) {
            let scheme = &held[i];
            let rest = || held.iter().enumerate().filter(|(j, _)| i != *j).map(|(_, other)| other);
            for way in ways(scheme, "CALLER01") {
                let keys = Value::empty_map();
                for other in rest() {
                    for id in slot_ids(other) {
                        place(&keys, &path_of(&id), Value::str("SETKEY01"), false);
                    }
                }
                let got = send(set, scheme, &way, keys);
                assert_eq!(carried(&got.wire, scheme).as_deref(), Some("CALLER01"), "{}: {:?}", named_of(set), got.wire);
                for other in rest() {
                    let value = carried(&got.wire, other).unwrap_or_default();
                    assert!(!value.is_empty() && !value.contains(", "),
                        "{}: {} beside {:?}: {:?}", named_of(set), named_of(other), way, got.wire);
                }
                assert_eq!(got.said, "request: 401: Unauthorized", "{}: {:?}", named_of(set), way);
                beside += 1;
            }
        }
    }
    for set in others {
        for scheme in &first {
            for way in ways(scheme, "CALLER01") {
                let gave = send(set, scheme, &way, keys_of(set)).wire;
                assert_eq!(carried(&gave, scheme), None, "{}: beside the set: {:?}", named_of(set), gave);
                dropped += 1;
                let wire = send(set, scheme, &way, Value::empty_map()).wire;
                assert_eq!(carried(&wire, scheme).as_deref(), Some("CALLER01"), "{}: {:?}", named_of(set), wire);
                kept += 1;
            }
        }
    }
    println!(
        "sets: the caller's credential went out beside {} credential(s), gave way to {} other set(s), and went out for {} that sent none",
        beside, dropped, kept
    );
}

// A set whose scheme needs a feature that is off, the signer or the secrets
// feature that refreshes a token the caller does not hold, constructs where the
// project does not require its credential, and an unauthorized answer names it.
// What the caller sets under the scheme's name goes out in its place.
#[test]
fn construction_a_401_names_the_feature_a_set_needs_that_is_off() {
    let needing: Vec<Value> = sets()
        .into_iter()
        .filter(|set| {
            items(set, "scheme").iter().any(|scheme| get_str(scheme, "feature").is_some()) && !named_of(set).is_empty()
        })
        .collect();
    if needing.is_empty() {
        println!("features: skipped, no set of this SDK needs a feature");
        return;
    }
    let (mut named, mut refused, mut stood) = (0, 0, 0);
    for set in &needing {
        let signs = signing(set);
        let options = if signs { holding_paths(&set_ids(set), "v1") } else { Value::empty_map() };
        let needed: Vec<String> = items(set, "scheme").iter().filter_map(|scheme| get_str(scheme, "feature")).collect();
        for feature in needed.iter().filter(|feature| fh_has_feature(feature)) {
            place(&options, &path_of(&format!("feature.{}.active", feature)), Value::Bool(false), false);
        }
        let options = naming(options, &named_of(set));
        if !required_of(set).is_empty() {
            refused_by(options, if signs { "hmac_inactive" } else { "auth_required" }, &[]);
            refused += 1;
            continue;
        }
        let said = answer_401(vs::clone(&options), None, Value::Noval).said;
        for feature in &needed {
            assert!(said.contains(&format!("the {} feature is not active", feature)), "{}", said);
        }
        named += 1;
        let held = items(set, "scheme");
        let scheme = if signs {
            get_str(&getp(&held[0], "hmac"), "header").map(|name| scheme_at("header", &name))
        } else {
            Some(held[0].clone())
        };
        let Some(scheme) = scheme.filter(|_| 1 == held.len()) else {
            continue;
        };
        for way in ways(&scheme, "CALLER01") {
            let opts = vs::clone(&options);
            place_all(&opts, vec![way.clone()]);
            let got = answer_401(opts, Some(&scheme), Value::Noval);
            assert_eq!(got.said, "request: 401: Unauthorized", "{}: {:?}", named_of(set), way);
            assert_eq!(carried(&got.wire, &scheme).as_deref(), Some("CALLER01"), "{}: {:?}", named_of(set), got.wire);
            stood += 1;
        }
    }
    println!(
        "features: {} set(s) constructed with a feature off and a 401 named it, {} refused, the caller's credential sent for one on {} request(s)",
        named, refused, stood
    );
}
