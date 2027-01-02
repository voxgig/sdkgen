
use std::cell::RefCell;
use std::rc::Rc;

use RUSTCRATE::core::context::{Context, CtxSpec};
use RUSTCRATE::core::helpers::{
    call_vfn, get_str, getp, getpath, ja, jo, json_thunk, to_int, vfn,
};
use RUSTCRATE::core::spec::Spec;
use RUSTCRATE::utility::binary::{BinarySource, BodyPlan, PlanPart, SourceContent};
use RUSTCRATE::{ProjectNameError, ProjectNameSDK, Value};

#[path = "../../common/mod.rs"]
mod common;
use common::{
    at_home, at_path, credential as bound, fh_has_feature, keyed, path_of, place, scheme_of, schemes, set_ids,
    set_of, sets, slot_ids, PLACING, UNKEYED,
};
use RUSTCRATE::utility::option::walk;

const BASE: &str = "http://secrets.test/api";

// Read from the config, never from a probe: an SDK whose config declares no
// auth places no credential, and these tests assert on the one it places.
// The test harness has no skip of its own at run time, so the skip is a
// printed reason.
fn skipped_without_auth() -> bool {
    if declares_auth() && keyed(&Value::empty_map(), &PLACING).is_none() {
        println!("SKIP secrets: {}", UNKEYED);
        return true;
    }
    if declares_auth() {
        return false;
    }
    println!("SKIP secrets: this SDK's config declares no auth, so it places no credential");
    true
}

fn declares_auth() -> bool {
    matches!(getp(&at_home(&getp(&RUSTCRATE::make_config(), "options")), "auth"), Value::Map(_))
}

// Where the API's scheme signs, each client is pinned to one placing a key,
// and the options go where this SDK's model sets them.
fn keyed_or(opts: Value) -> Value {
    let opts = at_path(&opts);
    keyed(&opts, &PLACING).unwrap_or(opts)
}

// The scheme these clients use, the option it reads its credential from, and
// the name a memory provider holds it under.
fn scheme() -> Value {
    thread_local! {
        static SCHEME: Value = keyed(&Value::empty_map(), &PLACING).map_or(Value::Noval, |opts| scheme_of(&opts));
    }
    SCHEME.with(|scheme| scheme.clone())
}

fn cred_id() -> String {
    slot_ids(&scheme()).into_iter().next().unwrap_or_else(|| "apikey".to_string())
}

fn cred_env() -> String {
    cred_id().split('.').collect::<Vec<&str>>().join("_").to_uppercase()
}

// The credential at its option, for the scheme these clients use.
fn cred(value: Value, second: Value) -> Value {
    bound(value, second, Some(&scheme()))
}

// Client options: the credential at the options its scheme binds, and the rest.
fn with_cred(cred: Value, rest: Value) -> Value {
    if let Value::Map(m) = &rest {
        for (k, v) in m.borrow().iter() {
            place(&cred, k, v.clone(), false);
        }
    }
    cred
}

fn ops(names: &[&str]) -> Value {
    Value::list(names.iter().map(|name| Value::str(*name)).collect())
}

// ---- the counted transport ---------------------------------------------

#[derive(Clone)]
struct Call {
    url: String,
    // The headers as sent, by lower-cased name: a retry rewrites the request's own map.
    headers: Vec<(String, String)>,
    auth: Option<String>,
    values: String,
    body: Option<String>,
    redirect: Option<String>,
    ctype: Option<String>,
    authz: Option<String>,
}

/// A `system.fetch` that records every call it is handed, so "sent" is a
/// fact about the wire rather than about a mock somewhere up the chain.
#[derive(Clone)]
struct Wire {
    calls: Rc<RefCell<Vec<Call>>>,
    /// One status per API call, the last repeating - so a case can say
    /// "401 then 200" without counting calls itself.
    apistatus: Rc<Vec<i64>>,
    /// The access tokens the token endpoint issues, in order.
    tokens: Rc<Vec<String>>,
    /// The token endpoint path, relative to base.
    tokenpath: String,
    /// The JSON field the token endpoint answers in.
    tokenfield: String,
    /// Statuses for the token endpoint itself (the last repeating).
    tokenstatus: Rc<Vec<i64>>,
    /// The expires_in each token states, when set.
    expires: Option<f64>,
    /// What the token endpoint answers beside the access token, by the body it
    /// is sent, or None where it refuses that one.
    beside: Rc<dyn Fn(&Value) -> Option<Value>>,
    issued: Rc<RefCell<usize>>,
    apicalls: Rc<RefCell<usize>>,
}

impl Wire {
    fn new() -> Wire {
        Wire {
            calls: Rc::new(RefCell::new(Vec::new())),
            apistatus: Rc::new(vec![200]),
            tokens: Rc::new(vec![
                "ACCESS01".to_string(),
                "ACCESS02".to_string(),
                "ACCESS03".to_string(),
            ]),
            tokenpath: "auth/token".to_string(),
            tokenfield: "access_token".to_string(),
            tokenstatus: Rc::new(vec![200]),
            expires: None,
            beside: Rc::new(|_| Some(Value::empty_map())),
            issued: Rc::new(RefCell::new(0)),
            apicalls: Rc::new(RefCell::new(0)),
        }
    }

    fn expires(mut self, seconds: f64) -> Wire {
        self.expires = Some(seconds);
        self
    }

    fn beside<F>(mut self, beside: F) -> Wire
    where
        F: Fn(&Value) -> Option<Value> + 'static,
    {
        self.beside = Rc::new(beside);
        self
    }

    fn apistatus(mut self, statuses: &[i64]) -> Wire {
        self.apistatus = Rc::new(statuses.to_vec());
        self
    }

    fn tokenstatus(mut self, statuses: &[i64]) -> Wire {
        self.tokenstatus = Rc::new(statuses.to_vec());
        self
    }

    fn tokenpath(mut self, path: &str, field: &str) -> Wire {
        self.tokenpath = path.to_string();
        self.tokenfield = field.to_string();
        self
    }

    fn istoken(&self, url: &str) -> bool {
        url.ends_with(&format!("/{}", self.tokenpath))
    }

    /// The Value::Func that goes into `system.fetch`.
    fn fetch(&self) -> Value {
        let w = self.clone();
        vfn(move |arg| {
            let url = match getp(arg, "0") {
                Value::Str(s) => s,
                _ => String::new(),
            };
            let fetchdef = getp(arg, "1");
            let values = match getp(&fetchdef, "headers") {
                Value::Map(m) => m
                    .borrow()
                    .values()
                    .map(|v| match v {
                        Value::Str(s) => s.clone(),
                        _ => String::new(),
                    })
                    .collect::<Vec<String>>()
                    .join("\n"),
                _ => String::new(),
            };
            let headers = match getp(&fetchdef, "headers") {
                Value::Map(m) => m
                    .borrow()
                    .iter()
                    .map(|(k, v)| (k.to_lowercase(), v.as_str().unwrap_or_default().to_string()))
                    .collect(),
                _ => Vec::new(),
            };
            w.calls.borrow_mut().push(Call {
                url: url.clone(),
                headers,
                auth: placed(&url, &getp(&fetchdef, "headers")),
                values,
                body: get_str(&fetchdef, "body"),
                redirect: get_str(&fetchdef, "redirect"),
                ctype: get_str(&getp(&fetchdef, "headers"), "content-type"),
                authz: get_str(&getp(&fetchdef, "headers"), "authorization"),
            });

            if w.istoken(&url) {
                let n = *w.issued.borrow();
                *w.issued.borrow_mut() = n + 1;
                let asked = get_str(&fetchdef, "body").and_then(|raw| RUSTCRATE::json_parse(&raw).ok());
                let beside = (w.beside)(&asked.unwrap_or(Value::Noval));
                let status = if beside.is_some() { pick(&w.tokenstatus, n) } else { 401 };
                let body = if (200..300).contains(&status) {
                    let body = jo(vec![(
                        w.tokenfield.as_str(),
                        Value::str(pickstr(&w.tokens, n)),
                    )]);
                    if let Some(seconds) = w.expires {
                        RUSTCRATE::core::helpers::setp(&body, "expires_in", Value::Num(seconds));
                    }
                    if let Some(Value::Map(beside)) = &beside {
                        for (k, v) in beside.borrow().iter() {
                            RUSTCRATE::core::helpers::setp(&body, k, v.clone());
                        }
                    }
                    body
                } else {
                    jo(vec![("error", Value::str("nope"))])
                };
                return response(status, body);
            }

            let n = *w.apicalls.borrow();
            *w.apicalls.borrow_mut() = n + 1;
            let status = pick(&w.apistatus, n);
            response(status, jo(vec![("ok", Value::Bool(status < 400))]))
        })
    }

    fn api(&self) -> Vec<Call> {
        self.calls
            .borrow()
            .iter()
            .filter(|c| !self.istoken(&c.url))
            .cloned()
            .collect()
    }

    fn token(&self) -> Vec<Call> {
        self.calls
            .borrow()
            .iter()
            .filter(|c| self.istoken(&c.url))
            .cloned()
            .collect()
    }

    fn sent(&self) -> usize {
        self.calls.borrow().len()
    }

    /// What went out, for a failure message that names the leak rather
    /// than just its count.
    fn trace(&self) -> String {
        self.calls
            .borrow()
            .iter()
            .map(|c| format!("{} auth={:?}", c.url, c.auth))
            .collect::<Vec<String>>()
            .join(", ")
    }
}

fn pick(list: &Rc<Vec<i64>>, n: usize) -> i64 {
    list[n.min(list.len() - 1)]
}

fn pickstr(list: &Rc<Vec<String>>, n: usize) -> String {
    list[n.min(list.len() - 1)].clone()
}

fn response(status: i64, body: Value) -> Value {
    jo(vec![
        ("status", Value::Num(status as f64)),
        ("headers", Value::empty_map()),
        ("json", json_thunk(body)),
    ])
}

// Where the credential travels, as the config says prepare_auth places it,
// and under the DEFAULT client's auth.name, a header's lower-cased. Read from
// a default client because a test's auth switched off leaves no name to read.
fn cred_in() -> &'static str {
    static IN: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    IN.get_or_init(|| {
        match get_str(&getp(&scheme(), "auth"), "in") {
            Some(s) if "query" == s || "cookie" == s => s,
            _ => "header".to_string(),
        }
    })
}

fn cred_name() -> &'static str {
    static NAME: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    NAME.get_or_init(|| {
        let client = RUSTCRATE::test_sdk(Value::Noval, keyed_or(Value::Noval));
        match getpath(&["auth", "name"], &at_home(&client.options())) {
            Value::Str(s) if !s.is_empty() && "header" == cred_in() => s.to_ascii_lowercase(),
            Value::Str(s) if !s.is_empty() => s,
            _ => "authorization".to_string(),
        }
    })
}

fn pct_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out: Vec<u8> = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        let hex = text
            .get(i + 1..i + 3)
            .filter(|h| b'%' == bytes[i] && h.bytes().all(|c| c.is_ascii_hexdigit()));
        match hex {
            Some(h) => {
                out.push(u8::from_str_radix(h, 16).unwrap_or(0));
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

// The credential a request carries where the scheme places it. A request
// carrying it more than once reads as every copy, joined, so one still
// holding the refused credential fails.
fn placed(url: &str, headers: &Value) -> Option<String> {
    let mut found: Vec<String> = Vec::new();
    if "query" == cred_in() {
        let query = url.split_once('?').map_or("", |(_, query)| query);
        for pair in query.split('&') {
            let (key, val) = pair.split_once('=').unwrap_or((pair, ""));
            if cred_name() == pct_decode(key) {
                found.push(pct_decode(val));
            }
        }
    } else if "cookie" == cred_in() {
        for piece in get_str(headers, "cookie").unwrap_or_default().split(';') {
            let (key, val) = piece.trim().split_once('=').unwrap_or((piece.trim(), ""));
            if cred_name() == key {
                found.push(val.to_string());
            }
        }
    } else if let Some(value) = get_str(headers, cred_name()) {
        found.push(value);
    }
    if found.is_empty() {
        None
    } else {
        Some(found.join(", "))
    }
}

fn authof(fetchdef: &Value) -> Option<String> {
    placed(&get_str(fetchdef, "url").unwrap_or_default(), &getp(fetchdef, "headers"))
}

// The form prepare_auth writes, from the DEFAULT client's auth: under Basic
// the token is the key half of the encoded pair, and a prefix is
// space-joined. The query and the cookie take the key as it is.
fn cred_form() -> &'static (String, bool) {
    static FORM: std::sync::OnceLock<(String, bool)> = std::sync::OnceLock::new();
    FORM.get_or_init(|| {
        if "header" != cred_in() {
            return (String::new(), false);
        }
        let auth = getp(&at_home(&RUSTCRATE::test_sdk(Value::Noval, keyed_or(Value::Noval)).options()), "auth");
        let prefix = match getp(&auth, "prefix") {
            Value::Str(s) => s,
            _ => String::new(),
        };
        (prefix, Some("basic") == get_str(&scheme(), "kind").as_deref())
    })
}

// The header value prepare_auth writes for a token.
fn credential(token: &str, secret: &str) -> String {
    let (prefix, basic) = cred_form();
    let value = if *basic {
        RUSTCRATE::utility::clean::base64_encode(format!("{}:{}", token, secret).as_bytes())
    } else {
        token.to_string()
    };
    if prefix.is_empty() {
        value
    } else {
        format!("{} {}", prefix, value)
    }
}

fn credential_is(header: Option<String>, token: &str) {
    paired_is(header, token, "");
}

fn paired_is(header: Option<String>, token: &str, secret: &str) {
    assert_eq!(
        header,
        Some(credential(token, secret)),
        "expected the {} {} to carry {}",
        cred_in(),
        cred_name(),
        token
    );
}

fn call_auth(calls: &[Call], i: usize) -> Option<String> {
    calls.get(i).and_then(|c| c.auth.clone())
}

// ---- clients ------------------------------------------------------------

fn sdk(wire: &Wire, secrets: Vec<(&str, Value)>) -> Rc<ProjectNameSDK> {
    sdk_with(wire, secrets, vec![])
}

// `extra` is client options beside the feature's own.
fn sdk_with(wire: &Wire, secrets: Vec<(&str, Value)>, extra: Vec<(&str, Value)>) -> Rc<ProjectNameSDK> {
    try_sdk_with(wire, secrets, extra).unwrap()
}

fn try_sdk_with(
    wire: &Wire,
    secrets: Vec<(&str, Value)>,
    extra: Vec<(&str, Value)>,
) -> Result<Rc<ProjectNameSDK>, RUSTCRATE::ProjectNameError> {
    try_sdk_opts(wire, secrets, jo(extra))
}

// `given` is client options at their ids, the credential's among them.
fn sdk_opts(wire: &Wire, secrets: Vec<(&str, Value)>, given: Value) -> Rc<ProjectNameSDK> {
    try_sdk_opts(wire, secrets, given).unwrap()
}

fn try_sdk_opts(
    wire: &Wire,
    secrets: Vec<(&str, Value)>,
    given: Value,
) -> Result<Rc<ProjectNameSDK>, RUSTCRATE::ProjectNameError> {
    let fopts = jo(vec![("active", Value::Bool(true))]);
    for (k, v) in secrets {
        RUSTCRATE::core::helpers::setp(&fopts, k, v);
    }

    let opts = jo(vec![
        ("base", Value::str(BASE)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        ("feature", jo(vec![("secrets", fopts)])),
    ]);
    ProjectNameSDK::new(keyed_or(with_cred(given, opts)))
}

fn providers(list: Vec<Value>) -> (&'static str, Value) {
    ("providers", Value::list(list))
}

/// A `memory` provider spec: the chain, with no process-wide state, so
/// tests running in parallel cannot see each other's credentials.
fn memory(key: &str, value: &str) -> Value {
    jo(vec![
        ("kind", Value::str("memory")),
        ("values", jo(vec![(key, Value::str(value))])),
    ])
}

/// A `memory` provider holding each record by its id.
fn memory_of(records: &[(String, String)]) -> Value {
    let values = Value::empty_map();
    for (id, value) in records {
        RUSTCRATE::core::helpers::setp(&values, &env_of(id), Value::str(value));
    }
    jo(vec![("kind", Value::str("memory")), ("values", values)])
}

// The name a record is held under in an environment-keyed store.
fn env_of(id: &str) -> String {
    id.split('.').collect::<Vec<&str>>().join("_").to_uppercase()
}

/// A provider written as a plain callable - the Value-shaped half of the
/// custom-provider seam.
fn callable<F>(f: F) -> Value
where
    F: Fn(&str) -> Value + 'static,
{
    vfn(move |arg| match arg {
        Value::Str(name) => f(name),
        _ => Value::Noval,
    })
}

fn working() -> Value {
    callable(|name| {
        if cred_id() == name {
            Value::str("RAWKEY01")
        } else {
            Value::Noval
        }
    })
}

const BROKEN_MSG: &str = "vault unreachable";

fn broken() -> Value {
    callable(|_name| jo(vec![("__err__", Value::str(BROKEN_MSG))]))
}

/// The feature's public accessor, published on the client's shared map.
fn secrets_call(client: &Rc<ProjectNameSDK>, args: Vec<Value>) -> Value {
    let shared = client.get_root_ctx().shared.borrow().clone();
    let f = getp(&shared, "secrets");
    assert!(
        matches!(f, Value::Func(_)),
        "the secrets accessor is not published: the feature never initialised"
    );
    call_vfn(&f, &Value::list(args))
}

// ---- the ENTITY path ----------------------------------------------------

fn entity_request(client: &Rc<ProjectNameSDK>, path: &str) -> Option<String> {
    let rootctx = client.get_root_ctx();
    let utility = rootctx.util();

    let ctx = utility.make_context(
        CtxSpec {
            opname: Some("list".to_string()),
            ..Default::default()
        },
        Some(&rootctx),
    );

    let spec = Rc::new(RefCell::new(Spec::new(&jo(vec![
        ("base", Value::str(BASE)),
        ("path", Value::str(path)),
        ("method", Value::str("GET")),
        ("headers", Value::empty_map()),
        ("step", Value::str("start")),
    ]))));
    *ctx.spec.borrow_mut() = Some(spec);

    utility.feature_hook(&ctx, "PreSpec");
    utility.prepare_auth(&ctx).expect("prepare_auth");

    match utility.make_request(&ctx) {
        Ok(response) => response.borrow().err.as_ref().map(|e| e.msg.clone()),
        Err(err) => Some(err.msg),
    }
}

// ---- the chain ----------------------------------------------------------

#[test]
fn inactive_leaves_the_apikey_option_exactly_as_it_was() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();

    // Not `sdk()`: the point is a client with the feature OFF.
    let client = ProjectNameSDK::new(keyed_or(with_cred(cred(Value::str("OPTKEY01"), Value::str("PASS01")), jo(vec![
        ("base", Value::str(BASE)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(false)),
                    providers(vec![memory(&cred_env(), "CHAINKEY01")]),
                ]),
            )]),
        ),
    ])))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.sent(), 1);
    paired_is(call_auth(&wire.api(), 0), "OPTKEY01", "PASS01");

    // No feature, no accessor.
    let shared = client.get_root_ctx().shared.borrow().clone();
    assert!(
        !matches!(getp(&shared, "secrets"), Value::Func(_)),
        "an inactive feature must publish nothing"
    );
}

#[test]
fn apikey_option_still_wins_over_the_chain() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();

    // The explicit credential is a CLIENT option, not a feature option -
    // that is the whole point: `apikey` keeps its old meaning and the
    // feature seats it first in the chain.
    let client = ProjectNameSDK::new(keyed_or(with_cred(cred(Value::str("OPTKEY01"), Value::Noval), jo(vec![
        ("base", Value::str(BASE)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    providers(vec![memory(&cred_env(), "CHAINKEY01")]),
                ]),
            )]),
        ),
    ])))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    credential_is(call_auth(&wire.api(), 0), "OPTKEY01");

    // The explicit option is a real store, not a special case: a directed
    // read names it like any other.
    let got = secrets_call(
        &client,
        vec![
            Value::str("getfrom"),
            Value::str("options"),
            Value::str(cred_id()),
        ],
    );
    assert_eq!(
        got,
        Value::str("OPTKEY01"),
        "the explicit credential is not seated as the `options` memory store"
    );
}

#[test]
fn an_omitted_apikey_defers_to_the_chain() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = sdk(&wire, vec![providers(vec![memory(&cred_env(), "CHAINKEY01")])]);

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    credential_is(call_auth(&wire.api(), 0), "CHAINKEY01");

    // The options map is FROZEN: the credential lives in feature state, and
    // a feature that wrote the shared options would be visible everywhere.
    let held = walk(&client.options(), &path_of(&cred_id()));
    assert!(
        matches!(&held, Value::Noval | Value::Null) || Value::str("") == held,
        "the feature must not write the shared options map: {:?}",
        held
    );
    assert_eq!(
        secrets_call(&client, vec![Value::str("credential")]),
        Value::str("CHAINKEY01")
    );
}

#[test]
fn a_resolved_key_is_placed_as_prepare_auth_places_it_the_secret_kept() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = sdk_opts(
        &wire,
        vec![providers(vec![memory(&cred_env(), "CHAINKEY05")])],
        cred(Value::Noval, Value::str("PASS01")),
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    paired_is(call_auth(&wire.api(), 0), "CHAINKEY05", "PASS01");
}

#[test]
fn an_explicitly_empty_apikey_also_defers_to_the_chain() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = ProjectNameSDK::new(keyed_or(with_cred(cred(Value::str(""), Value::Noval), jo(vec![
        ("base", Value::str(BASE)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    providers(vec![memory(&cred_env(), "CHAINKEY01")]),
                ]),
            )]),
        ),
    ])))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    credential_is(call_auth(&wire.api(), 0), "CHAINKEY01");
}

// Auth switched off, which prepare_auth honours before it ever reads the
// credential, and which the transport injection must honour too.
#[test]
fn auth_switched_off_suppresses_the_credential_chain_or_no_chain() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = ProjectNameSDK::new(keyed_or(jo(vec![
        ("base", Value::str(BASE)),
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    providers(vec![memory(&cred_env(), "CHAINKEY01")]),
                ]),
            )]),
        ),
    ]))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.sent(), 1, "the request must still go out");
    assert_eq!(
        call_auth(&wire.api(), 0),
        None,
        "nothing may be sent when auth is suppressed, but the wire carried: {}",
        wire.trace()
    );

    // The switch survives option validation.
    assert_eq!(walk(&client.options(), &path_of("auth.active")), Value::Bool(false));
}

#[test]
fn auth_switched_off_suppresses_an_explicit_credential_too() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = ProjectNameSDK::new(keyed_or(with_cred(cred(Value::str("OPTKEY01"), Value::Noval), jo(vec![
        ("base", Value::str(BASE)),
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    providers(vec![memory(&cred_env(), "CHAINKEY01")]),
                ]),
            )]),
        ),
    ])))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(call_auth(&wire.api(), 0), None, "wire: {}", wire.trace());
}

#[test]
fn a_miss_everywhere_leaves_the_header_off() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = sdk(
        &wire,
        vec![providers(vec![callable(|_name| Value::Noval)])],
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    // A MISS falls through: the request still goes out, unauthenticated.
    assert_eq!(wire.sent(), 1, "a miss must not refuse the request");
    assert_eq!(call_auth(&wire.api(), 0), None);
}

// A MISS is not an ERROR: the chain CONTINUES past a provider that simply
// does not have the secret. The other half of sekreto's invariant, and the
// half that must not be "fixed" by making every miss fail.
#[test]
fn a_miss_falls_through_to_the_next_provider() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let asked: Rc<RefCell<i64>> = Rc::new(RefCell::new(0));
    let n = asked.clone();

    let client = sdk(
        &wire,
        vec![providers(vec![
            callable(move |name| {
                if cred_id() == name {
                    *n.borrow_mut() += 1;
                }
                Value::Noval
            }),
            memory(&cred_env(), "SECOND01"),
        ])],
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(*asked.borrow(), 1, "the first provider was never asked");
    credential_is(call_auth(&wire.api(), 0), "SECOND01");
}


#[test]
fn a_callable_provider_is_accepted_verbatim() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let asked: Rc<RefCell<Vec<String>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = asked.clone();

    let client = sdk(
        &wire,
        vec![providers(vec![callable(move |name| {
            seen.borrow_mut().push(name.to_string());
            if cred_id() == name {
                Value::str("CUSTOM01")
            } else {
                Value::Noval
            }
        })])],
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    credential_is(call_auth(&wire.api(), 0), "CUSTOM01");
    assert_eq!(asked.borrow().clone(), slot_ids(&scheme()));
}

// ---- FAIL-CLOSED: a provider ERROR is not a miss -------------------------
//
// sekreto's miss-vs-error invariant: a MISS falls through to the next
// provider, an ERROR does not. A broken vault must never degrade into an
// unauthenticated request.

#[test]
fn a_provider_error_fails_direct_rather_than_sending() {
    if skipped_without_auth() {
        return;
    }
    // THE RULE, asserted first so a regression reports the leak itself.
    let wire = Wire::new();
    let res = sdk(&wire, vec![providers(vec![broken()])])
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct itself should not error");

    assert_eq!(
        wire.sent(),
        0,
        "a request must not go out unauthenticated because a provider broke, \
         but one reached system.fetch: {}",
        wire.trace()
    );
    assert_eq!(getp(&res, "ok"), Value::Bool(false));
    let err = get_str(&res, "err").unwrap_or_default();
    assert!(
        err.contains(BROKEN_MSG),
        "expected the provider's own message, got: {}",
        err
    );

    // CONTROL, which makes that zero mean REFUSED rather than UNWIRED: the
    // same construction with a WORKING provider must reach the same
    // transport, once, carrying the credential.
    let control = Wire::new();
    let ok = sdk(&control, vec![providers(vec![working()])])
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(
        getp(&ok, "ok"),
        Value::Bool(true),
        "the control request failed: {:?}",
        get_str(&ok, "err")
    );
    assert_eq!(
        control.sent(),
        1,
        "the control request never reached system.fetch, so this test cannot \
         observe a request going out at all"
    );
    credential_is(call_auth(&control.api(), 0), "RAWKEY01");
}

#[test]
fn a_provider_error_fails_graphql_rather_than_sending() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let res = sdk(&wire, vec![providers(vec![broken()])])
        .graphql("{ thing }", Value::empty_map(), Value::empty_map())
        .expect("graphql itself should not error");

    assert_eq!(
        wire.sent(),
        0,
        "a graphql request must not go out unauthenticated, but one reached \
         system.fetch: {}",
        wire.trace()
    );
    assert_eq!(getp(&res, "ok"), Value::Bool(false));
    let err = get_str(&res, "err").unwrap_or_default();
    assert!(
        err.contains(BROKEN_MSG),
        "expected the provider's own message, got: {}",
        err
    );

    let control = Wire::new();
    let ok = sdk(&control, vec![providers(vec![working()])])
        .graphql("{ thing }", Value::empty_map(), Value::empty_map())
        .expect("graphql");

    assert_eq!(
        getp(&ok, "ok"),
        Value::Bool(true),
        "the control request failed: {:?}",
        get_str(&ok, "err")
    );
    assert_eq!(
        control.sent(),
        1,
        "the control request never reached system.fetch, so this test cannot \
         observe a request going out at all"
    );
    credential_is(call_auth(&control.api(), 0), "RAWKEY01");
}

#[test]
fn a_provider_error_fails_the_entity_path_rather_than_sending() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let err = entity_request(&sdk(&wire, vec![providers(vec![broken()])]), "/thing");

    assert_eq!(
        wire.sent(),
        0,
        "an entity request must not go out unauthenticated, but one reached \
         system.fetch: {}",
        wire.trace()
    );
    let err = err.unwrap_or_default();
    assert!(
        err.contains(BROKEN_MSG),
        "expected the provider's own message, got: {}",
        err
    );

    let control = Wire::new();
    let ok = entity_request(&sdk(&control, vec![providers(vec![working()])]), "/thing");

    assert_eq!(ok, None, "the control request failed: {:?}", ok);
    assert_eq!(
        control.sent(),
        1,
        "the control request never reached system.fetch, so this test cannot \
         observe a request going out at all"
    );
    credential_is(call_auth(&control.api(), 0), "RAWKEY01");
}

// A CHAIN that cannot be BUILT is the same rule one step earlier: an
// unknown provider kind (a typo in a project's model) must refuse the
// request rather than send it without a credential.
#[test]
fn an_unknown_provider_kind_refuses_rather_than_sending() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let res = sdk(
        &wire,
        vec![providers(vec![jo(vec![(
            "kind",
            Value::str("nosuchkind"),
        )])])],
    )
    .direct(jo(vec![("path", Value::str("/thing"))]))
    .expect("direct");

    assert_eq!(
        wire.sent(),
        0,
        "a chain that could not be built must not send: {}",
        wire.trace()
    );
    assert_eq!(getp(&res, "ok"), Value::Bool(false));
    let err = get_str(&res, "err").unwrap_or_default();
    assert!(
        err.contains("unknown provider kind"),
        "expected sekreto's own refusal, got: {}",
        err
    );

    let control = Wire::new();
    sdk(&control, vec![providers(vec![working()])])
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");
    assert_eq!(control.sent(), 1, "the control request never reached the wire");
}

const MALFORMED_MSG: &str = "sekreto: not a provider or a provider spec";

#[test]
fn a_malformed_provider_entry_refuses_rather_than_being_dropped() {
    if skipped_without_auth() {
        return;
    }
    // CONTROL first: the same construction with a WORKING provider reaches
    // the transport exactly once, carrying its credential. Without this a
    // zero below could mean UNWIRED rather than REFUSED.
    let control = Wire::new();
    let ok = sdk(&control, vec![providers(vec![working()])])
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");
    assert_eq!(
        getp(&ok, "ok"),
        Value::Bool(true),
        "the control request failed: {:?}",
        get_str(&ok, "err")
    );
    assert_eq!(
        control.sent(),
        1,
        "the control request never reached system.fetch, so this test cannot \
         observe a request going out at all"
    );
    credential_is(call_auth(&control.api(), 0), "RAWKEY01");

    let malformed = || providers(vec![Value::str("hashicorp")]);
    let refused = |what: &str, err: String, wire: &Wire| {
        assert_eq!(
            wire.sent(),
            0,
            "{}: a malformed provider entry must refuse, not be dropped, but a \
             request reached system.fetch: {}",
            what,
            wire.trace()
        );
        assert!(
            err.contains(MALFORMED_MSG) && err.contains("hashicorp"),
            "{}: expected sekreto's own refusal naming the entry, got: {}",
            what,
            err
        );
    };

    // The raw paths. This port runs no feature hooks on direct()/graphql()
    // (Main.fragment.rs raw_request calls utility.fetch directly), so the
    // refusal is the TRANSPORT gate's, the same seam the tests above use.
    let wire = Wire::new();
    let res = sdk(&wire, vec![malformed()])
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct itself should not error");
    refused("direct", get_str(&res, "err").unwrap_or_default(), &wire);
    assert_eq!(getp(&res, "ok"), Value::Bool(false));

    let wire = Wire::new();
    let res = sdk(&wire, vec![malformed()])
        .graphql("{ thing }", Value::empty_map(), Value::empty_map())
        .expect("graphql itself should not error");
    refused("graphql", get_str(&res, "err").unwrap_or_default(), &wire);
    assert_eq!(getp(&res, "ok"), Value::Bool(false));

    // The entity path.
    let wire = Wire::new();
    let err = entity_request(&sdk(&wire, vec![malformed()]), "/thing");
    refused("entity", err.unwrap_or_default(), &wire);
}

// The provider VOCABULARY. The generated plugins.rs index IS the set of
// kinds this SDK can build (upstream sekreto's contract since its registry
// was retired), so every definition it declares must carry a usable name -
// an empty or duplicated one is a kind nothing can name.
#[test]
fn the_selected_plugin_kinds_have_distinct_names() {
    if skipped_without_auth() {
        return;
    }
    let defs = RUSTCRATE::feature::secrets::plugins::definitions();
    let mut names: Vec<String> = defs.iter().map(|d| d.name.clone()).collect();
    let count = names.len();
    names.sort();
    names.dedup();

    assert_eq!(names.len(), count, "duplicate plugin kind: {:?}", names);
    assert!(
        names.iter().all(|n| !n.is_empty()),
        "a plugin definition with no name is a kind nothing can select"
    );
}

#[test]
fn a_selected_plugin_kind_is_in_the_sdk_vocabulary() {
    if skipped_without_auth() {
        return;
    }
    let defs = RUSTCRATE::feature::secrets::plugins::definitions();
    if !defs.iter().any(|d| "hashicorp" == d.name) {
        // No vault group in this project's model: nothing to assert.
        return;
    }

    // The memory store comes FIRST and holds every record the set asks for, so
    // sekreto's first-hit rule answers from it and the vault is never contacted.
    let ids = slot_ids(&scheme());
    let held: Vec<(String, String)> =
        ids.iter().enumerate().map(|(i, id)| (id.clone(), format!("VOCAB0{}", i + 1))).collect();
    let wire = Wire::new();
    let client = sdk(
        &wire,
        vec![providers(vec![
            memory_of(&held),
            jo(vec![
                ("kind", Value::str("hashicorp")),
                ("addr", Value::str("https://vault.test")),
                ("token", Value::str("x")),
            ]),
        ])],
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.api().len(), 1, "the chain was refused: {}", wire.trace());
    paired_is(call_auth(&wire.api(), 0), "VOCAB01", if 1 < ids.len() { "VOCAB02" } else { "" });
}


// A settled failure must not be held forever: a transient vault outage
// would otherwise poison the client permanently, every later operation
// failing with the original error long after the vault recovered.
#[test]
fn a_provider_recovers_after_a_transient_failure() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let calls = Rc::new(RefCell::new(0i64));
    let n = calls.clone();

    let client = sdk(
        &wire,
        vec![providers(vec![callable(move |name| {
            *n.borrow_mut() += 1;
            if 1 == *n.borrow() {
                jo(vec![("__err__", Value::str(BROKEN_MSG))])
            } else if cred_id() == name {
                Value::str("RECOVERED01")
            } else {
                Value::Noval
            }
        })])],
    );

    let first = client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");
    assert_eq!(getp(&first, "ok"), Value::Bool(false));
    assert_eq!(wire.sent(), 0);

    let second = client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");
    assert_eq!(
        getp(&second, "ok"),
        Value::Bool(true),
        "the second attempt should recover: {:?}",
        get_str(&second, "err")
    );
    credential_is(call_auth(&wire.api(), 0), "RECOVERED01");
}

// `cache: false` is documented as "every resolve asks the chain again".
#[test]
fn cache_false_asks_the_chain_on_every_request() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let calls = Rc::new(RefCell::new(0i64));
    let n = calls.clone();

    let client = sdk(
        &wire,
        vec![
            ("cache", Value::Bool(false)),
            providers(vec![callable(move |name| {
                if cred_id() != name {
                    return Value::Noval;
                }
                *n.borrow_mut() += 1;
                Value::str(format!("KEY{}", n.borrow()))
            })]),
        ],
    );

    for _ in 0..2 {
        client
            .direct(jo(vec![("path", Value::str("/thing"))]))
            .expect("direct");
    }

    assert!(
        1 < *calls.borrow(),
        "the chain was asked once and cached, despite cache: false"
    );
    credential_is(call_auth(&wire.api(), 0), "KEY1");
    credential_is(call_auth(&wire.api(), 1), "KEY2");
}

// A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this feature
//
// DEFAULT caching here, which is the whole point: `cache: true` is about
// holding a HIT (the test below pins that half), and keeping the settled
// resolution after a miss meant the chain was never asked again for the life
#[test]
fn cache_true_re_asks_after_a_miss() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let calls = Rc::new(RefCell::new(0i64));
    let present = Rc::new(RefCell::new(false));
    let n = calls.clone();
    let p = present.clone();

    let client = sdk(
        &wire,
        vec![providers(vec![callable(move |name| {
            if cred_id() != name {
                return Value::Noval;
            }
            *n.borrow_mut() += 1;
            if *p.borrow() {
                Value::str("LATEKEY01")
            } else {
                Value::Noval
            }
        })])],
    );

    client
        .direct(jo(vec![("path", Value::str("/one"))]))
        .expect("direct");
    assert_eq!(
        call_auth(&wire.api(), 0),
        None,
        "the chain has nothing yet, so no credential should go out: {}",
        wire.trace()
    );

    let asked = *calls.borrow();
    assert!(0 < asked, "the chain was never asked");

    // The secret is provisioned while the client is live.
    *present.borrow_mut() = true;

    client
        .direct(jo(vec![("path", Value::str("/two"))]))
        .expect("direct");

    assert!(
        asked < *calls.borrow(),
        "the MISS was cached: a secret that appears later can never be picked up"
    );
    credential_is(call_auth(&wire.api(), 1), "LATEKEY01");
}

// The other half of the same rule: a HIT is still cached by default, so the
// fix above must not turn every request into a chain walk.
#[test]
fn cache_true_keeps_a_hit() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let calls = Rc::new(RefCell::new(0i64));
    let n = calls.clone();

    let client = sdk(
        &wire,
        vec![providers(vec![callable(move |name| {
            if cred_id() != name {
                return Value::Noval;
            }
            *n.borrow_mut() += 1;
            Value::str("STABLEKEY01")
        })])],
    );

    for _ in 0..2 {
        client
            .direct(jo(vec![("path", Value::str("/thing"))]))
            .expect("direct");
    }

    assert_eq!(
        *calls.borrow(),
        1,
        "a hit must be cached under the default cache: true"
    );
}

// An UNCACHED miss after a hit is a revocation: the resolved value must
// stop going out.
#[test]
fn an_uncached_miss_retracts_the_credential() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let calls = Rc::new(RefCell::new(0i64));
    let n = calls.clone();

    let client = sdk(
        &wire,
        vec![
            ("cache", Value::Bool(false)),
            providers(vec![callable(move |name| {
                if cred_id() != name {
                    return Value::Noval;
                }
                *n.borrow_mut() += 1;
                if 1 == *n.borrow() {
                    Value::str("ONCE01")
                } else {
                    Value::Noval
                }
            })]),
        ],
    );

    for _ in 0..2 {
        client
            .direct(jo(vec![("path", Value::str("/thing"))]))
            .expect("direct");
    }

    credential_is(call_auth(&wire.api(), 0), "ONCE01");
    assert_eq!(
        call_auth(&wire.api(), 1),
        None,
        "a revoked credential kept going out: {}",
        wire.trace()
    );
}

#[test]
fn the_secret_name_is_configurable() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = sdk(
        &wire,
        vec![
            ("name", Value::str("api.token")),
            providers(vec![memory("API_TOKEN", "TOKKEY01")]),
        ],
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    credential_is(call_auth(&wire.api(), 0), "TOKKEY01");
}

#[test]
fn sekreto_is_live_for_arbitrary_secrets_and_redaction() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = sdk(
        &wire,
        vec![providers(vec![memory("DB_PASSWORD", "dbpass01")])],
    );

    assert_eq!(
        secrets_call(&client, vec![Value::str("get"), Value::str("db.password")]),
        Value::str("dbpass01")
    );
    assert_eq!(
        secrets_call(
            &client,
            vec![
                Value::str("redact"),
                Value::str("the password is dbpass01, keep it safe")
            ]
        ),
        Value::str("the password is [redacted], keep it safe")
    );
}


const REFRESH: &str = "REFRESH01";

fn exchange(extra: Vec<(&str, Value)>) -> (&'static str, Value) {
    let x = jo(vec![("active", Value::Bool(true))]);
    for (k, v) in extra {
        RUSTCRATE::core::helpers::setp(&x, k, v);
    }
    ("exchange", x)
}

fn exchange_sdk(wire: &Wire, extra: Vec<(&str, Value)>) -> Rc<ProjectNameSDK> {
    exchange_sdk_with(wire, extra, Value::empty_map())
}

// `sdkopts` is client options beside the feature's own.
fn exchange_sdk_with(wire: &Wire, extra: Vec<(&str, Value)>, sdkopts: Value) -> Rc<ProjectNameSDK> {
    let mut opts: Vec<(&str, Value)> = vec![
        ("name", Value::str("refresh_token")),
        providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
    ];
    opts.extend(extra);
    sdk_opts(wire, opts, sdkopts)
}

fn bodyof(call: &Call) -> Value {
    let raw = call.body.clone().unwrap_or_default();
    RUSTCRATE::json_parse(&raw).unwrap_or(Value::Noval)
}

#[test]
fn the_refresh_token_refreshes_an_access_token_and_the_request_carries_it() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.token().len(), 1, "expected exactly one token refresh");
    assert_eq!(
        getp(&bodyof(&wire.token()[0]), "refresh_token"),
        Value::str(REFRESH),
        "the refresh token is sent in the request field"
    );
    assert_eq!(
        wire.token()[0].redirect.as_deref(),
        Some("manual"),
        "the exchange must ask system.fetch to follow no redirect"
    );
    assert_eq!(wire.api().len(), 1);
    credential_is(call_auth(&wire.api(), 0), "ACCESS01");
}

#[test]
fn an_explicit_refresh_option_wins_over_the_chain() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    let client = exchange_sdk_with(
        &wire,
        vec![exchange(vec![("url", Value::str(format!("{}/auth/token", BASE)))])],
        jo(vec![("refresh", Value::str("EXPLICIT01"))]),
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(
        getp(&bodyof(&wire.token()[0]), "refresh_token"),
        Value::str("EXPLICIT01")
    );
}

#[test]
fn one_refresh_serves_many_requests() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);

    for path in ["/one", "/two", "/three"] {
        client
            .direct(jo(vec![("path", Value::str(path))]))
            .expect("direct");
    }

    assert_eq!(
        wire.token().len(),
        1,
        "a token still working must not be refreshed"
    );
    assert_eq!(wire.api().len(), 3);
}

#[test]
fn an_expiry_refreshes_another_token_and_retries_the_same_request() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new().apistatus(&[401, 200]);
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);

    let res = client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.token().len(), 2, "expected a second token refresh");
    assert_eq!(wire.api().len(), 2, "expected the request to be retried");
    credential_is(call_auth(&wire.api(), 0), "ACCESS01");
    credential_is(call_auth(&wire.api(), 1), "ACCESS02");
    assert_eq!(
        getp(&res, "ok"),
        Value::Bool(true),
        "the caller sees the successful retry"
    );
}

// A body that is read once goes out again only from a fresh copy; the calls
// after it carry the renewed token either way.
#[test]
fn a_refused_stream_goes_out_again_from_a_fresh_copy_or_not_at_all() {
    if skipped_without_auth() {
        return;
    }

    struct Stream {
        replays: bool,
        opened: std::cell::Cell<bool>,
    }
    impl SourceContent for Stream {
        fn kind(&self) -> &'static str {
            "stream"
        }
        fn size(&self) -> Option<u64> {
            None
        }
        fn replayable(&self) -> bool {
            self.replays
        }
        fn open(&self, _ctx: &Context) -> Result<Box<dyn std::io::Read>, ProjectNameError> {
            let read = self.opened.replace(true) && !self.replays;
            Ok(Box::new(std::io::Cursor::new(if read { "" } else { "FILE" })))
        }
    }

    // A PUT refused once: of a stream that can be read again or not, or of no body.
    let sent = |replays: Option<bool>| {
        let wire = Wire::new().apistatus(&[401, 200]);
        let client = exchange_sdk(&wire, vec![exchange(vec![])]);
        let utility = client.get_utility();
        let ctx = utility.make_context(
            CtxSpec { opname: Some("direct".to_string()), ..Default::default() },
            Some(&client.get_root_ctx()),
        );
        *ctx.plan.borrow_mut() = replays.map(|replays| {
            let stream = Stream { replays, opened: std::cell::Cell::new(false) };
            let source = BinarySource::from_content(Rc::new(stream), None, None);
            Rc::new(BodyPlan::new(vec![PlanPart::Source(source)], None))
        });
        let fetchdef = client.prepare(jo(vec![("path", Value::str("/thing"))])).expect("prepare");
        RUSTCRATE::core::helpers::setp(&fetchdef, "method", Value::str("PUT"));
        let out = utility.fetch(&ctx, &get_str(&fetchdef, "url").expect("a url"), &fetchdef);
        let bodies: Vec<String> =
            wire.api().into_iter().map(|call| call.body.unwrap_or("none".to_string())).collect();
        let (came, failed) = match out {
            Ok(res) => (to_int(&getp(&res, "status")).to_string(), String::new()),
            Err(e) => (e.code.clone(), e.msg),
        };
        (format!("{} {} {}", came, bodies.join(","), wire.token().len()), wire, client, failed)
    };

    let (whole, wire, _, _) = sent(Some(true));
    assert_eq!(whole, "200 FILE,FILE 2");
    credential_is(call_auth(&wire.api(), 1), "ACCESS02");

    let (once, wire, client, failed) = sent(Some(false));
    assert_eq!(once, "binary_source_spent FILE 2");
    assert!(failed.contains("(status 401)"), "{}", failed);
    client.direct(jo(vec![("path", Value::str("/thing"))])).expect("direct");
    assert_eq!(wire.token().len(), 2, "the next call refreshes no token");
    credential_is(call_auth(&wire.api(), 1), "ACCESS02");

    assert_eq!(sent(None).0, "200 none,none 2");
}

#[test]
fn a_token_refreshed_on_a_refusal_is_placed_as_prepare_auth_places_it() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new().apistatus(&[401, 200]);
    let client = sdk_opts(
        &wire,
        vec![
            ("name", Value::str("refresh_token")),
            providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
            exchange(vec![]),
        ],
        cred(Value::Noval, Value::str("PASS01")),
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.api().len(), 2, "expected the request to be retried");
    paired_is(call_auth(&wire.api(), 0), "ACCESS01", "PASS01");
    paired_is(call_auth(&wire.api(), 1), "ACCESS02", "PASS01");

    // Under Basic the secret's own encoded form masks the pair's tail and
    // leaves the token's half in view, so half the pair is a leak.
    let basic_on = cred_form().1;
    let held = if basic_on { basic("ACCESS02:PASS01") } else { "ACCESS02".to_string() };
    let pieces: Vec<&str> = if basic_on {
        vec![&held[..held.len() / 2], &held[held.len() / 2..]]
    } else {
        vec![held.as_str()]
    };
    let rootctx = client.get_root_ctx();
    let cleaned = client
        .get_utility()
        .clean(&rootctx, &Value::str(format!("credential {}", held)));
    let surfaces = [
        RUSTCRATE::utility::voxgigstruct::stringify(&client.options(), None, false),
        RUSTCRATE::utility::voxgigstruct::stringify(&cleaned, None, false),
    ];
    let leaks = surfaces
        .iter()
        .filter(|s| pieces.iter().any(|piece| s.contains(piece)))
        .count();
    println!(
        "secrets: the token refreshed on a refusal was placed {}, {} leak(s)",
        if basic_on { "as a Basic pair" } else { "bare" },
        leaks
    );
    assert_eq!(leaks, 0, "the placed credential was carried out: {:?}", surfaces);
}

// Whichever scheme the client chose, the re-placed token is what
// prepare_auth places with it as the credential.
#[test]
fn a_token_refreshed_on_a_refusal_is_re_placed_as_prepare_auth_places_it_for_the_same_options() {
    if skipped_without_auth() {
        return;
    }
    let all = schemes();
    let place_of = |s: &Value| {
        get_str(&getp(s, "auth"), "in").filter(|at| !at.is_empty()).unwrap_or_else(|| "header".to_string())
    };
    let primary = all.first().map_or_else(|| "header".to_string(), place_of);
    let ours = get_str(&scheme(), "name");
    let mut auths = vec![Value::empty_map()];
    for s in &all {
        let name = get_str(s, "name").unwrap_or_default();
        let placing = get_str(s, "kind").is_some_and(|kind| PLACING.contains(&kind.as_str()));
        if !name.is_empty() && Some(&name) != ours.as_ref() && placing && place_of(s) == primary {
            auths.push(jo(vec![("scheme", Value::str(name))]));
        }
    }
    let count = auths.len();
    for auth in auths {
        let shown = RUSTCRATE::utility::voxgigstruct::stringify(&auth, None, false);
        let chosen = get_str(&auth, "scheme")
            .and_then(|name| all.iter().find(|s| get_str(s, "name").as_deref() == Some(name.as_str())).cloned())
            .unwrap_or_else(scheme);
        let sdkopts = || with_cred(
            bound(Value::Noval, Value::str("PASS01"), Some(&chosen)),
            jo(vec![("auth", RUSTCRATE::utility::voxgigstruct::clone(&auth))]),
        );
        let wire = Wire::new().apistatus(&[401, 200]);
        let client = sdk_opts(
            &wire,
            vec![
                ("name", Value::str("refresh_token")),
                providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                exchange(vec![]),
            ],
            sdkopts(),
        );
        client.direct(jo(vec![("path", Value::str("/thing"))])).expect("direct");

        let fetchdef = RUSTCRATE::test_sdk(
            Value::Noval,
            keyed_or(with_cred(bound(Value::str("ACCESS02"), Value::str("PASS01"), Some(&chosen)), sdkopts())),
        )
        .prepare(jo(vec![("path", Value::str("/"))]))
        .expect("prepare");

        assert_eq!(wire.api().len(), 2, "auth {}: expected the request to be retried", shown);
        assert_eq!(
            call_auth(&wire.api(), 1),
            authof(&fetchdef),
            "auth {}: the re-placed token differs from prepare_auth's",
            shown
        );
    }
    println!(
        "secrets: re-placed {} refreshed token(s) in the {} as prepareAuth places one",
        count,
        cred_in()
    );
}

// The refresh grant renews a token past its expires_in before it is sent, as
// the client grant does, and keeps one still in its life.
#[test]
fn a_token_past_its_expires_in_is_renewed_before_it_is_sent() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new().expires(3600.0);
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);
    client.direct(jo(vec![("path", Value::str("/one"))])).expect("direct");
    client.direct(jo(vec![("path", Value::str("/two"))])).expect("direct");
    assert_eq!(wire.token().len(), 1, "a token still in its life was refreshed");

    let wire = Wire::new().expires(1.0);
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);
    client.direct(jo(vec![("path", Value::str("/one"))])).expect("direct");
    let before = wire.token().len();
    std::thread::sleep(std::time::Duration::from_millis(1100));
    client.direct(jo(vec![("path", Value::str("/two"))])).expect("direct");
    let renewed = wire.token().len() - before;
    assert!(renewed > 0, "an expired token went out instead of a new one");
    for call in wire.token() {
        assert_eq!(getp(&bodyof(&call), "refresh_token"), Value::str(REFRESH));
    }
    assert_eq!(wire.api().len(), 2, "the renewal waited for a refusal");
    credential_is(call_auth(&wire.api(), 1), &format!("ACCESS0{}", wire.token().len()));
    println!("secrets: refresh grant renewed {} token(s) on expiry", renewed);
}

// An endpoint that takes each refresh token once, and answers with the next.
fn rotating(takes: &Rc<RefCell<String>>, sent: &Rc<RefCell<Vec<String>>>) -> Wire {
    let (takes, sent) = (takes.clone(), sent.clone());
    Wire::new().apistatus(&[401, 200, 401, 200, 401, 200]).beside(move |asked| {
        let token = get_str(asked, "refresh_token").unwrap_or_default();
        sent.borrow_mut().push(token.clone());
        if *takes.borrow() != token {
            return None;
        }
        let next = format!("ROTATED0{}", sent.borrow().len());
        *takes.borrow_mut() = next.clone();
        Some(jo(vec![("refresh_token", Value::str(next))]))
    })
}

#[test]
fn a_new_refresh_token_is_the_one_sent_next_until_the_store_changes_its_own() {
    if skipped_without_auth() {
        return;
    }
    let ok = |client: &Rc<ProjectNameSDK>, path: &str| {
        let res = client.direct(jo(vec![("path", Value::str(path))])).expect("direct");
        Value::Bool(true) == getp(&res, "ok")
    };
    let (mut held, mut uncached, mut changed, mut kept) = (0, 0, 0, 0);

    for cache in [true, false] {
        let stored = Rc::new(RefCell::new(REFRESH.to_string()));
        let takes = Rc::new(RefCell::new(REFRESH.to_string()));
        let sent = Rc::new(RefCell::new(Vec::new()));
        let wire = rotating(&takes, &sent);
        let store = stored.clone();
        let chain = callable(move |name| match name {
            "refresh_token" => Value::str(store.borrow().as_str()),
            _ => Value::Noval,
        });
        let client = exchange_sdk(
            &wire,
            vec![("cache", Value::Bool(cache)), providers(vec![chain]), exchange(vec![])],
        );

        for path in ["/one", "/two"] {
            assert!(ok(&client, path), "{}, cache {}: sent {:?}", path, cache, sent.borrow());
        }
        assert_eq!(*sent.borrow(), [REFRESH, "ROTATED01", "ROTATED02"], "cache {}", cache);
        *(if cache { &mut held } else { &mut uncached }) += 2;

        for token in ["ROTATED01", "ROTATED02"] {
            assert!(registered(&client, token), "the clean registry lacks a new refresh token: {}", token);
        }

        if !cache {
            *stored.borrow_mut() = "REFRESH02".to_string();
            *takes.borrow_mut() = "REFRESH02".to_string();
            assert!(ok(&client, "/three"), "a changed store: sent {:?}", sent.borrow());
            assert_eq!(sent.borrow()[3], "REFRESH02");
            changed += 1;
        }
    }

    // What each kind of request sends next, by what the answer holds.
    for (request, answer, next) in [
        ("refresh", vec![("refresh", "NEXT01")], "NEXT01"),
        ("refreshToken", vec![("refreshToken", "NEXT01"), ("refresh_token", "OTHER01")], "NEXT01"),
        ("refreshToken", vec![("refresh_token", "NEXT01")], "NEXT01"),
        ("refresh_token", vec![("refresh_token", "")], REFRESH),
        ("api_key", vec![("api_key", "OTHER01"), ("refresh_token", "OTHER01")], REFRESH),
    ] {
        let beside = jo(answer.iter().map(|(name, value)| (*name, Value::str(*value))).collect());
        let wire = Wire::new().apistatus(&[401, 200]).beside(move |_| Some(beside.clone()));
        let client = exchange_sdk(&wire, vec![exchange(vec![("request", Value::str(request))])]);
        assert!(ok(&client, "/thing"), "{} answered {:?}", request, answer);

        let sent: Vec<String> = wire.token().iter().map(|call| call.body.clone().unwrap_or_default()).collect();
        let body = |token: &str| format!("{{\"{}\":\"{}\"}}", request, token);
        assert_eq!(sent, [body(REFRESH), body(next)], "{} answered {:?}", request, answer);
        if REFRESH == next {
            kept += 1;
        }
    }

    println!(
        "secrets: rotated refresh tokens: sent next {} of 2, with cache off {} of 2, a changed store's {} of 1, \
         another kind's kept {} of 2",
        held, uncached, changed, kept
    );
}

// exchange.url is the token endpoint and path is not read, and a client cannot
// be built with a url that is not absolute http(s).
#[test]
fn the_exchange_url_is_the_token_endpoint_and_one_not_absolute_http_is_refused() {
    if skipped_without_auth() {
        return;
    }
    let url = "https://auth.example.com/auth/token";
    let wire = Wire::new();
    let client = exchange_sdk(
        &wire,
        vec![exchange(vec![("url", Value::str(url)), ("path", Value::str("not/here"))])],
    );
    client.direct(jo(vec![("path", Value::str("/thing"))])).expect("direct");

    let refreshed: Vec<String> = wire.token().iter().map(|c| c.url.clone()).collect();
    assert_eq!(refreshed, vec![url.to_string()], "the refresh did not go to exchange.url");
    assert_eq!(wire.api().len(), 1, "expected one API call");
    assert!(
        wire.api()[0].url.starts_with(&format!("{}/", BASE)),
        "the API left the base: {}",
        wire.api()[0].url
    );
    credential_is(call_auth(&wire.api(), 0), "ACCESS01");

    let mut refused = 0;
    for bad in [
        "auth/token",
        "/auth/token",
        "ftp://auth.example.com/token",
        "https://",
        "auth.example.com/token",
        "http://?x",
    ] {
        let built = try_sdk_with(
            &Wire::new(),
            vec![
                ("name", Value::str("refresh_token")),
                providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                exchange(vec![("url", Value::str(bad))]),
            ],
            vec![],
        );
        let message = match built {
            Ok(_) => String::new(),
            Err(err) => err.to_string(),
        };
        assert!(
            message.contains("feature.secrets") && message.contains(&format!("url:{}", bad)),
            "exchange.url {} was not refused at construction: {}",
            bad,
            message
        );
        refused += 1;
    }
    println!(
        "secrets: exchange.url refreshed {} token(s) at its endpoint, and construction refused {} url(s)",
        wire.token().len(),
        refused
    );
}

#[test]
fn the_retry_happens_once_not_in_a_loop() {
    if skipped_without_auth() {
        return;
    }
    // Every API call is refused: a second refusal on a token refreshed moments
    // ago is a real failure, and spinning on it would hang instead.
    let wire = Wire::new().apistatus(&[401]);
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.api().len(), 2, "exactly one retry");
    assert_eq!(wire.token().len(), 2);
}

#[test]
fn a_status_outside_exchange_statuses_is_not_an_expiry() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new().apistatus(&[403]);
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.api().len(), 1, "403 is not in the default statuses");
    assert_eq!(wire.token().len(), 1);
}

#[test]
fn exchange_statuses_are_configurable() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new().apistatus(&[403, 200]);
    let client = exchange_sdk(
        &wire,
        vec![exchange(vec![(
            "statuses",
            Value::list(vec![Value::Num(403.0)]),
        )])],
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.api().len(), 2, "403 was declared an expiry");
}

#[test]
fn the_endpoint_and_field_names_are_configurable_and_the_body_is_serialised() {
    if skipped_without_auth() {
        return;
    }
    // A JSON-HOSTILE refresh token: it must arrive as this literal value,
    // which only holds if the body is serialised rather than concatenated.
    const NASTY: &str = "re\"fresh\\01\nline";

    let wire = Wire::new().tokenpath("oauth/grant", "token");
    let client = sdk(
        &wire,
        vec![
            ("name", Value::str("refresh_token")),
            providers(vec![memory("REFRESH_TOKEN", NASTY)]),
            exchange(vec![
                ("path", Value::str("oauth/grant")),
                ("request", Value::str("grant")),
                ("response", Value::str("token")),
            ]),
        ],
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.token().len(), 1);
    assert!(
        wire.token()[0].url.ends_with("/oauth/grant"),
        "the token endpoint is relative to base: {}",
        wire.token()[0].url
    );
    assert_eq!(
        getp(&bodyof(&wire.token()[0]), "grant"),
        Value::str(NASTY),
        "the refresh token must survive serialisation intact"
    );
    credential_is(call_auth(&wire.api(), 0), "ACCESS01");
}

#[test]
fn an_explicit_apikey_is_spent_before_anything_is_refreshed() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = ProjectNameSDK::new(keyed_or(with_cred(cred(Value::str("HELDTOKEN01"), Value::Noval), jo(vec![
        ("base", Value::str(BASE)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    ("name", Value::str("refresh_token")),
                    providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                    exchange(vec![]),
                ]),
            )]),
        ),
    ])))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.token().len(), 0, "nothing needed refreshing");
    credential_is(call_auth(&wire.api(), 0), "HELDTOKEN01");
}

#[test]
fn a_held_apikey_that_has_expired_falls_through_to_the_exchange() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new().apistatus(&[401, 200]);
    let client = ProjectNameSDK::new(keyed_or(with_cred(cred(Value::str("STALETOKEN01"), Value::Noval), jo(vec![
        ("base", Value::str(BASE)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    ("name", Value::str("refresh_token")),
                    providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                    exchange(vec![]),
                ]),
            )]),
        ),
    ])))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    credential_is(call_auth(&wire.api(), 0), "STALETOKEN01");
    credential_is(call_auth(&wire.api(), 1), "ACCESS01");
}

#[test]
fn no_refresh_token_anywhere_is_an_error_not_an_unauthenticated_call() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = sdk(
        &wire,
        vec![
            ("name", Value::str("refresh_token")),
            providers(vec![]),
            exchange(vec![]),
        ],
    );

    let res = client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(getp(&res, "ok"), Value::Bool(false));
    assert_eq!(
        wire.api().len(),
        0,
        "a request must not go out unauthenticated because the chain was empty: {}",
        wire.trace()
    );
    let err = get_str(&res, "err").unwrap_or_default();
    assert!(
        err.contains("no refresh token"),
        "expected the exchange's own message, got: {}",
        err
    );
}

#[test]
fn a_failing_token_endpoint_surfaces_the_api_refusal_not_a_spin() {
    if skipped_without_auth() {
        return;
    }
    // The first refresh succeeds; the second (after the 401) does not.
    let wire = Wire::new().apistatus(&[401]).tokenstatus(&[200, 500]);
    let client = exchange_sdk(&wire, vec![exchange(vec![])]);

    let res = client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("the caller got an answer rather than a hang");

    assert_eq!(getp(&res, "status"), Value::Num(401.0));
    assert_eq!(wire.api().len(), 1, "no retry after a failed refresh");
}

// A body the transport leaves on the call's context, counting the times it
// is let go.
struct LetGo(Rc<RefCell<Vec<usize>>>, usize);

impl std::io::Read for LetGo {
    fn read(&mut self, _buf: &mut [u8]) -> std::io::Result<usize> {
        Ok(0)
    }
}

impl Drop for LetGo {
    fn drop(&mut self) {
        self.0.borrow_mut()[self.1] += 1;
    }
}

// Each API answer leaves a body on the call's context, as the transport does
// for a file it reads. Each answer is named with the times its body was let
// go by the next request, or by the end of the call for the last.
fn let_go_by_the_retry(wire: &Wire) -> String {
    let held: Rc<RefCell<Option<Rc<RUSTCRATE::Context>>>> = Rc::new(RefCell::new(None));
    let released = Rc::new(RefCell::new(Vec::new()));
    let asked = Rc::new(RefCell::new(Vec::<(String, Vec<usize>)>::new()));
    let fetch = {
        let (w, held, released, asked) = (wire.clone(), held.clone(), released.clone(), asked.clone());
        let inner = wire.fetch();
        vfn(move |arg| {
            let url = get_str(arg, "0").unwrap_or_default();
            if w.istoken(&url) {
                return call_vfn(&inner, arg);
            }
            let path = url.trim_start_matches(BASE);
            let path = path.split('?').next().unwrap_or(path).to_string();
            asked.borrow_mut().push((path, released.borrow().clone()));
            let out = call_vfn(&inner, arg);
            let n = released.borrow().len();
            released.borrow_mut().push(0);
            let ctx = held.borrow().clone().expect("the call's context");
            *ctx.stream_in.borrow_mut() = Some(Box::new(LetGo(released.clone(), n)));
            out
        })
    };
    let client = ProjectNameSDK::new(keyed_or(jo(vec![
        ("base", Value::str(BASE)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", fetch)])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    ("name", Value::str("refresh_token")),
                    providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                    exchange(vec![]),
                ]),
            )]),
        ),
    ])))
    .unwrap();
    let rootctx = client.get_root_ctx();
    let utility = rootctx.util();
    let ctx = utility.make_context(
        CtxSpec {
            opname: Some("load".to_string()),
            ..Default::default()
        },
        Some(&rootctx),
    );
    *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&jo(vec![
        ("base", Value::str(BASE)),
        ("path", Value::str("/thing")),
        ("method", Value::str("GET")),
        ("headers", Value::empty_map()),
        ("step", Value::str("start")),
    ])))));
    *held.borrow_mut() = Some(ctx.clone());
    utility.feature_hook(&ctx, "PreSpec");
    utility.prepare_auth(&ctx).expect("prepare_auth");
    let response = utility.make_request(&ctx).expect("make_request");
    *held.borrow_mut() = None;

    let statuses = wire.api().len();
    let asked = asked.borrow();
    let line = (0..statuses)
        .map(|i| {
            let by = asked.get(i + 1).map(|a| a.1[i]).unwrap_or_else(|| released.borrow()[i]);
            format!("{} {}: {}", pick(&wire.apistatus, i), asked[i].0, by)
        })
        .collect::<Vec<String>>()
        .join(", ");
    drop(response);
    line
}

#[test]
fn the_401_a_token_is_refreshed_for_is_let_go_before_the_retry() {
    if skipped_without_auth() {
        return;
    }
    let retried = let_go_by_the_retry(&Wire::new().apistatus(&[401, 200]));
    let refused = let_go_by_the_retry(&Wire::new().apistatus(&[401]).tokenstatus(&[200, 500]));
    assert_eq!(
        format!("retried: {}\nrefused: {}", retried, refused),
        "retried: 401 /thing: 1, 200 /thing: 0\nrefused: 401 /thing: 0",
        "the body of the 401 a token is refreshed for goes before the request is sent again"
    );
}

#[test]
fn exchange_auth_switched_off_suppresses_and_is_never_retried() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new().apistatus(&[401]);
    let client = ProjectNameSDK::new(keyed_or(jo(vec![
        ("base", Value::str(BASE)),
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    ("name", Value::str("refresh_token")),
                    providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                    exchange(vec![]),
                ]),
            )]),
        ),
    ]))).unwrap();

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(
        wire.api().len(),
        1,
        "a suppressed request must not be retried"
    );
    assert_eq!(
        call_auth(&wire.api(), 0),
        None,
        "no credential may be sent when auth is suppressed: {}",
        wire.trace()
    );

    // AND NO REFRESH. resolve() runs before with_refresh's suppression
    // request body even here. Stopping the retry does not unsend it, and
    // only the token endpoint can see this.
    assert_eq!(
        wire.token().len(),
        0,
        "auth null suppressed the credential but the refresh token was still \
         POSTed to the exchange endpoint: {}",
        wire.trace()
    );
}

#[test]
fn the_exchange_goes_through_the_sdk_transport_when_no_system_fetch_is_given() {
    if skipped_without_auth() {
        return;
    }
    let _env = GETONLY_ENV.lock().unwrap_or_else(|held| held.into_inner());
    // Port 1 is reserved and never listening, so the connection is refused
    // immediately rather than hanging on a timeout.
    let client = ProjectNameSDK::new(keyed_or(jo(vec![
        ("base", Value::str("http://127.0.0.1:1/api")),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        (
            "feature",
            jo(vec![(
                "secrets",
                jo(vec![
                    ("active", Value::Bool(true)),
                    ("name", Value::str("refresh_token")),
                    providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                    exchange(vec![]),
                ]),
            )]),
        ),
    ]))).unwrap();

    let res = client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(getp(&res, "ok"), Value::Bool(false));
    let err = get_str(&res, "err").unwrap_or_default();
    assert!(
        err.contains("/api/auth/token"),
        "expected the SDK transport's failure for the token endpoint, got: {}",
        err
    );
}

type Seen = std::sync::Arc<std::sync::Mutex<Vec<String>>>;

// A listener that records each request, answering it with `answer`; it stops,
// closing the socket, once `stop` is set and one more connection wakes it.
fn listener(
    answer: std::sync::Arc<dyn Fn(&str) -> Option<String> + Send + Sync>,
    seen: Seen,
    stop: std::sync::Arc<std::sync::atomic::AtomicBool>,
) -> (u16, std::thread::JoinHandle<()>) {
    use std::io::{BufRead, BufReader, Read, Write};
    let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = server.local_addr().unwrap().port();
    let handle = std::thread::spawn(move || {
        for stream in server.incoming() {
            if stop.load(std::sync::atomic::Ordering::SeqCst) {
                break;
            }
            let mut stream = match stream {
                Ok(stream) => stream,
                Err(_) => continue,
            };
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut line = String::new();
            reader.read_line(&mut line).unwrap_or(0);
            let mut words = line.split(' ');
            let method = words.next().unwrap_or("").trim().to_string();
            let path = words.next().unwrap_or("").to_string();
            let mut size = 0;
            loop {
                let mut header = String::new();
                if 0 == reader.read_line(&mut header).unwrap_or(0) || header.trim().is_empty() {
                    break;
                }
                if let Some((name, value)) = header.split_once(':') {
                    if name.trim().eq_ignore_ascii_case("content-length") {
                        size = value.trim().parse::<usize>().unwrap_or(0);
                    }
                }
            }
            let mut body = vec![0u8; size];
            let _ = reader.read_exact(&mut body);
            let reply = match answer(&path) {
                Some(head) => format!("HTTP/1.1 {}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", head),
                None => {
                    seen.lock().unwrap().push(format!(
                        "{} {} {}",
                        method,
                        path,
                        String::from_utf8_lossy(&body)
                    ));
                    let json = "{\"access_token\":\"ELSEWHERE01\"}";
                    format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\
                         Content-Length: {}\r\nConnection: close\r\n\r\n{}",
                        json.len(),
                        json
                    )
                }
            };
            let _ = stream.write_all(reply.as_bytes());
        }
    });
    (port, handle)
}

// The origin answers the exchange as `case` says, counting it, and records
// what else it gets; the other origin records everything.
struct Origins {
    case: std::sync::Arc<std::sync::Mutex<(i64, String)>>,
    exchanged: std::sync::Arc<std::sync::atomic::AtomicUsize>,
    elsewhere: Seen,
    followed: Seen,
    origin: String,
    base: String,
    away: String,
    ports: Vec<u16>,
    stop: std::sync::Arc<std::sync::atomic::AtomicBool>,
    threads: Vec<std::thread::JoinHandle<()>>,
}

impl Origins {
    fn start() -> Origins {
        use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
        use std::sync::{Arc, Mutex};

        let stop = Arc::new(AtomicBool::new(false));
        let case: Arc<Mutex<(i64, String)>> = Arc::new(Mutex::new((307, String::new())));
        let exchanged = Arc::new(AtomicUsize::new(0));
        let elsewhere = Seen::default();
        let followed = Seen::default();

        let (otherport, otherthread) =
            listener(Arc::new(|_path: &str| None), elsewhere.clone(), stop.clone());
        let answering = case.clone();
        let counting = exchanged.clone();
        let (originport, originthread) = listener(
            Arc::new(move |path: &str| {
                if "/api/auth/token" != path {
                    return None;
                }
                counting.fetch_add(1, Ordering::SeqCst);
                let (status, location) = answering.lock().unwrap().clone();
                Some(format!("{} Moved\r\nLocation: {}", status, location))
            }),
            followed.clone(),
            stop.clone(),
        );

        let origin = format!("http://127.0.0.1:{}", originport);
        Origins {
            case,
            exchanged,
            elsewhere,
            followed,
            base: format!("{}/api", origin),
            origin,
            away: format!("http://127.0.0.1:{}/api/auth/token", otherport),
            ports: vec![otherport, originport],
            stop,
            threads: vec![otherthread, originthread],
        }
    }

    fn client(&self, extra: Vec<(&str, Value)>) -> Rc<ProjectNameSDK> {
        // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
        let url = format!("{}/auth/token", self.base);
        let mut xopts: Vec<(&str, Value)> = vec![("url", Value::str(url))];
        xopts.extend(extra);
        ProjectNameSDK::new(keyed_or(jo(vec![
            ("base", Value::str(self.base.clone())),
            ("refresh", Value::str(REFRESH)),
            ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
            (
                "feature",
                jo(vec![(
                    "secrets",
                    jo(vec![
                        ("active", Value::Bool(true)),
                        ("name", Value::str("refresh_token")),
                        exchange(xopts),
                    ]),
                )]),
            ),
        ])))
        .unwrap()
    }

    fn close(self) {
        self.stop.store(true, std::sync::atomic::Ordering::SeqCst);
        for port in &self.ports {
            let _ = std::net::TcpStream::connect(("127.0.0.1", *port));
        }
        for thread in self.threads {
            thread.join().unwrap();
        }
    }
}

fn direct_message(res: Result<Value, RUSTCRATE::core::error::ProjectNameError>) -> String {
    match res {
        Ok(res) => get_str(&res, "err").unwrap_or_else(|| format!("{:?}", res)),
        Err(err) => err.msg,
    }
}

#[test]
fn a_redirect_answering_the_exchange_is_a_failure_and_nothing_follows_it() {
    if skipped_without_auth() {
        return;
    }
    let _env = GETONLY_ENV.lock().unwrap_or_else(|held| held.into_inner());
    let o = Origins::start();
    let cases: Vec<(i64, String)> = vec![
        (307, o.away.clone()),
        (308, o.away.clone()),
        (302, o.away.clone()),
        (307, "/api/moved/token".to_string()),
    ];

    let mut refused = 0;
    let mut allowed: Vec<String> = Vec::new();

    for (status, location) in cases.iter() {
        *o.case.lock().unwrap() = (*status, location.clone());

        let message =
            direct_message(o.client(vec![]).direct(jo(vec![("path", Value::str("/thing"))])));

        if message.contains(&format!(
            "token exchange failed: {} from {}/auth/token",
            status, o.base
        )) {
            refused += 1;
        } else {
            allowed.push(format!("{} to {}: {}", status, location, message));
        }
    }

    let elsewhere = o.elsewhere.lock().unwrap().clone();
    let followed = o.followed.lock().unwrap().clone();
    o.close();
    println!(
        "secrets: exchange refused {} redirect(s), {} followed",
        refused,
        elsewhere.len() + followed.len()
    );

    assert!(elsewhere.is_empty(), "the exchange reached another origin: {:?}", elsewhere);
    assert!(followed.is_empty(), "a request followed a refused exchange: {:?}", followed);
    assert!(allowed.is_empty(), "a redirect was not a failed exchange: {:?}", allowed);
    assert_eq!(refused, cases.len());
}

#[test]
fn with_the_option_a_redirect_on_the_exchanges_own_origin_is_followed_and_no_other() {
    if skipped_without_auth() {
        return;
    }
    let _env = GETONLY_ENV.lock().unwrap_or_else(|held| held.into_inner());
    use std::sync::atomic::Ordering;

    let o = Origins::start();
    // The target the exchange is asked again at, if followed; a Location of a
    // query alone keeps the path that answered.
    let cases: Vec<(i64, String, Option<&str>)> = vec![
        (307, "/api/moved/token".to_string(), Some("/api/moved/token")),
        (308, format!("{}/api/moved/token", o.origin), Some("/api/moved/token")),
        (307, "?step=2".to_string(), Some("/api/auth/token?step=2")),
        (307, o.away.clone(), None),
        (302, "/api/moved/token".to_string(), None),
        (307, "/api/auth/token".to_string(), None),
    ];

    let mut wrong: Vec<String> = Vec::new();
    let mut followed = 0;
    let mut refused = 0;
    let mut looped = 0;

    for (status, location, next) in cases.iter() {
        *o.case.lock().unwrap() = (*status, location.clone());
        o.followed.lock().unwrap().clear();
        o.exchanged.store(0, Ordering::SeqCst);

        let res = o
            .client(vec![("redirect", Value::str("same-origin"))])
            .direct(jo(vec![("path", Value::str("/thing"))]));
        let ok = matches!(&res, Ok(r) if getp(r, "ok") == Value::Bool(true));
        let message = direct_message(res);
        let seen: Vec<String> =
            o.followed.lock().unwrap().iter().map(|s| s.trim().to_string()).collect();
        let report = format!("{} to {}: {} {:?}", status, location, message, seen);

        if let Some(next) = next {
            let asked = format!("POST {} {{\"refresh_token\":\"{}\"}}", next, REFRESH);
            if ok && 2 == seen.len() && asked == seen[0] {
                followed += 1;
            } else {
                wrong.push(report);
            }
        } else if seen.is_empty()
            && message.contains(&format!(
                "token exchange failed: {} from {}/auth/token",
                status, o.base
            ))
        {
            refused += 1;
        } else {
            wrong.push(report);
        }

        if "/api/auth/token" == location {
            looped = o.exchanged.load(Ordering::SeqCst);
        }
    }

    let elsewhere = o.elsewhere.lock().unwrap().clone();
    o.close();
    println!(
        "secrets: exchange opt-in followed {} redirect(s) on its own origin, refused {}, {} elsewhere",
        followed,
        refused,
        elsewhere.len()
    );

    assert!(elsewhere.is_empty(), "the exchange reached another origin: {:?}", elsewhere);
    assert!(wrong.is_empty(), "{:?}", wrong);
    assert_eq!(followed, 3);
    assert_eq!(refused, 3);
    // A redirect to itself stops at the hop limit.
    assert_eq!(looped, 6);
}


// TEST MODE REFRESHES NOTHING: the test feature replaces the transport so no
// request leaves the process, and an exchange would be the one call it
// could not stop.
#[test]
fn test_mode_refreshes_nothing_and_needs_no_token_endpoint() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = RUSTCRATE::test_sdk(
        Value::Noval,
        keyed_or(jo(vec![
            ("base", Value::str(BASE)),
            ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
            ("system", jo(vec![("fetch", wire.fetch())])),
            (
                "feature",
                jo(vec![(
                    "secrets",
                    jo(vec![
                        ("active", Value::Bool(true)),
                        ("name", Value::str("refresh_token")),
                        providers(vec![memory("REFRESH_TOKEN", REFRESH)]),
                        exchange(vec![]),
                    ]),
                )]),
            ),
        ])),
    );

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.sent(), 0, "test mode must not do IO");
    // A deterministic placeholder, so offline suites need no configuration.
    assert_eq!(
        secrets_call(&client, vec![Value::str("credential")]),
        Value::str("test-access_token")
    );
}

// The exchange OFF leaves the feature exactly as it was.
#[test]
fn exchange_off_leaves_the_feature_exactly_as_it_was() {
    if skipped_without_auth() {
        return;
    }
    let wire = Wire::new();
    let client = sdk(&wire, vec![providers(vec![memory(&cred_env(), "PLAINKEY01")])]);

    client
        .direct(jo(vec![("path", Value::str("/thing"))]))
        .expect("direct");

    assert_eq!(wire.token().len(), 0, "nothing may be refreshed");
    credential_is(call_auth(&wire.api(), 0), "PLAINKEY01");
}

// Keep `to_int`/`ja` referenced: they belong to the seam this file
// documents (transport-shaped responses, the system.fetch argument list),
// and an unused import would be a warning in a template that ships.
#[test]
fn helpers_are_the_ones_the_seam_uses() {
    if skipped_without_auth() {
        return;
    }
    assert_eq!(to_int(&Value::Num(401.0)), 401);
    assert!(matches!(ja(vec![Value::Noval]), Value::List(_)));
}

// The GET-only guard is read from the environment, which every test thread
// shares: held by the test that sets it and by each sending a POST over the
// SDK's own transport.
static GETONLY_ENV: std::sync::Mutex<()> = std::sync::Mutex::new(());

const CLIENTID: &str = "CLIENT01";
// Each half is form-encoded before the pair is joined: the colon, the slash
// and the space must not reach the Basic value as they are.
const CLIENTSECRET: &str = "S3CR:ET/01 x";
const GRANT: &str = "grant_type=client_credentials";

fn basic(pair: &str) -> String {
    RUSTCRATE::utility::clean::base64_encode(pair.as_bytes())
}

// A callable store, so the options the caller set do not carry the pair.
fn client_store() -> Value {
    callable(|name| match name {
        "client.id" => Value::str(CLIENTID),
        "client.secret" => Value::str(CLIENTSECRET),
        _ => Value::Noval,
    })
}

fn grant(extra: Vec<(&str, Value)>) -> Vec<(&'static str, Value)> {
    let mut x: Vec<(&str, Value)> = vec![("grant", Value::str("client_credentials"))];
    x.extend(extra);
    let (key, value) = exchange(x);
    vec![providers(vec![client_store()]), (key, value)]
}

// The form codec's serialisation of one value, as the grant body carries it.
fn form_part(value: &str) -> String {
    value
        .bytes()
        .map(|b| match b {
            b'0'..=b'9' | b'A'..=b'Z' | b'a'..=b'z' | b'*' | b'-' | b'.' | b'_' => (b as char).to_string(),
            b' ' => "+".to_string(),
            _ => format!("%{:02X}", b),
        })
        .collect()
}

// Every refresh was the grant: this form body, and the client's own Basic
// credentials.
fn granted(wire: &Wire, body: &str, pair: &str) -> usize {
    for call in wire.token() {
        assert_eq!(call.ctype.as_deref(), Some("application/x-www-form-urlencoded"));
        assert_eq!(call.authz, Some(format!("Basic {}", pair)));
        assert_eq!(call.body.as_deref(), Some(body));
        assert_eq!(call.redirect.as_deref(), Some("manual"));
    }
    wire.token().len()
}

// The client-credentials grant: a form body, the client's own Basic
// credentials, and the token renewed on a refusal or once its life is spent.
#[test]
fn the_client_credentials_grant() {
    if skipped_without_auth() {
        return;
    }
    let pair = basic("CLIENT01:S3CR%3AET%2F01+x");
    let thing = || jo(vec![("path", Value::str("/thing"))]);
    let (mut refreshed, mut refusal, mut expiry, mut getonly) = (0, 0, 0, 0);

    // The grant posts a form body with Basic client authentication, and the
    // request carries the token.
    let wire = Wire::new();
    sdk_opts(&wire, grant(vec![]), jo(vec![("client", jo(vec![("scope", Value::str("payments:read accounts"))]))]))
        .direct(thing())
        .expect("direct");
    assert_eq!(wire.token().len(), 1);
    refreshed += granted(&wire, &format!("{}&scope=payments%3Aread+accounts", GRANT), &pair);
    assert_eq!(wire.api().len(), 1);
    credential_is(call_auth(&wire.api(), 0), "ACCESS01");

    // Without a scope the body is the grant alone, and a token with a life
    // serves the next request.
    let wire = Wire::new().expires(3600.0);
    let client = sdk(&wire, grant(vec![]));
    client.direct(jo(vec![("path", Value::str("/one"))])).expect("direct");
    client.direct(jo(vec![("path", Value::str("/two"))])).expect("direct");
    assert_eq!(wire.token().len(), 1, "a token still in its life was refreshed");
    refreshed += granted(&wire, GRANT, &pair);
    credential_is(call_auth(&wire.api(), 1), "ACCESS01");

    // An explicit client.id and client.secret win over the chain.
    let explicit = || {
        jo(vec![("client", jo(vec![
            ("id", Value::str("EXPLICITID01")),
            ("secret", Value::str("EXPLICITSECRET01")),
        ]))])
    };
    // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
    let given = with_cred(explicit(), jo(vec![("base", Value::str(BASE))]));
    let declared = items(&set_of(&at_path(&given)), "scheme")
        .iter()
        .map(|scheme| getp(scheme, "exchange"))
        .find(|x| matches!(x, Value::Map(_)))
        .unwrap_or(Value::Noval);
    let wire = Wire::new().tokenpath(&token_path(&declared), "access_token");
    let client = sdk_opts(&wire, grant(vec![]), explicit());
    let res = client.direct(thing()).expect("direct");
    assert_eq!(getp(&res, "ok"), Value::Bool(true), "the request failed: {:?}", get_str(&res, "err"));
    assert_eq!(wire.token().len(), 1, "expected one refresh");
    if let Some(url) = get_str(&declared, "url") {
        assert_eq!(wire.token()[0].url, url);
    }
    let scope = get_str(&declared, "scope").map_or(String::new(), |scope| format!("&scope={}", form_part(&scope)));
    refreshed += granted(&wire, &format!("{}{}", GRANT, scope), &basic("EXPLICITID01:EXPLICITSECRET01"));
    assert_eq!(
        secrets_call(
            &client,
            vec![Value::str("getfrom"), Value::str("options"), Value::str("client.id")]
        ),
        Value::str("EXPLICITID01")
    );

    // A refusal refreshes the token with the grant, and the request is retried.
    let wire = Wire::new().apistatus(&[401, 200]);
    let res = sdk(&wire, grant(vec![])).direct(thing()).expect("direct");
    assert_eq!(wire.token().len(), 2, "expected a second refresh");
    refreshed += granted(&wire, GRANT, &pair);
    assert_eq!(wire.api().len(), 2, "expected the request to be retried");
    credential_is(call_auth(&wire.api(), 1), "ACCESS02");
    assert_eq!(getp(&res, "ok"), Value::Bool(true));
    refusal += 1;

    // A token past its expires_in is renewed before it is sent.
    let wire = Wire::new().expires(1.0);
    let client = sdk(&wire, grant(vec![]));
    client.direct(jo(vec![("path", Value::str("/one"))])).expect("direct");
    let before = wire.token().len();
    std::thread::sleep(std::time::Duration::from_millis(1100));
    client.direct(jo(vec![("path", Value::str("/two"))])).expect("direct");
    assert!(wire.token().len() > before, "an expired token went out instead of a new one");
    refreshed += granted(&wire, GRANT, &pair);
    assert_eq!(wire.api().len(), 2, "the renewal waited for a refusal");
    credential_is(call_auth(&wire.api(), 1), &format!("ACCESS0{}", wire.token().len()));
    expiry += 1;

    // No client credentials anywhere is an error, not an unauthenticated call.
    let wire = Wire::new();
    let res = sdk(
        &wire,
        vec![providers(vec![]), exchange(vec![("grant", Value::str("client_credentials"))])],
    )
    .direct(thing())
    .expect("direct");
    assert_eq!(getp(&res, "ok"), Value::Bool(false));
    let err = get_str(&res, "err").unwrap_or_default();
    assert!(
        err.contains("no client credentials: the provider chain has no 'client.id'"),
        "expected the missing client id as the failure, got: {}",
        err
    );
    assert_eq!(wire.sent(), 0, "a request went out without the client credentials");

    // A GET-only run refuses the refresh before anything is sent. No
    // system.fetch: a supplied one is the caller's, and is not guarded.
    // Nothing listens on port 9, so a refresh the guard let through fails there.
    {
        let _env = GETONLY_ENV.lock().unwrap_or_else(|held| held.into_inner());
        let fopts = jo(vec![("active", Value::Bool(true))]);
        for (k, v) in grant(vec![]) {
            RUSTCRATE::core::helpers::setp(&fopts, k, v);
        }
        let client = ProjectNameSDK::new(keyed_or(jo(vec![
            ("base", Value::str("http://127.0.0.1:9/api")),
            ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
            ("feature", jo(vec![("secrets", fopts)])),
        ])))
        .unwrap();
        let prior = std::env::var("VOXGIG_GETONLY_GUARD").ok();
        std::env::set_var("VOXGIG_GETONLY_GUARD", "TRUE");
        let res = client.direct(thing());
        match prior {
            Some(v) => std::env::set_var("VOXGIG_GETONLY_GUARD", v),
            None => std::env::remove_var("VOXGIG_GETONLY_GUARD"),
        }
        let res = res.expect("direct");
        assert_eq!(getp(&res, "ok"), Value::Bool(false));
        let err = get_str(&res, "err").unwrap_or_default();
        assert!(
            err.contains("[GET-ONLY GUARD] blocked POST /api/auth/token"),
            "expected the GET-only refusal of the refresh, got: {}",
            err
        );
        getonly += 1;
    }

    // The client credentials stay in the feature: options() and an error
    // hold none of them. Refreshed, refused, and the second refresh fails: the
    // refusal is the answer. Then the first refresh fails.
    let wire = Wire::new().apistatus(&[401]).tokenstatus(&[200, 500]);
    let client = sdk(&wire, grant(vec![]));
    let failed = client.direct(thing()).expect("direct");
    assert_eq!(wire.token().len(), 2);
    assert_eq!(getp(&failed, "ok"), Value::Bool(false));

    let brokenwire = Wire::new().tokenstatus(&[500]);
    let broken = sdk(&brokenwire, grant(vec![])).direct(thing()).expect("direct");
    assert_eq!(getp(&broken, "ok"), Value::Bool(false));
    let brokenerr = get_str(&broken, "err").unwrap_or_default();
    assert!(brokenerr.contains("token exchange failed: 500"), "{}", brokenerr);

    let rootctx = client.get_root_ctx();
    let cleaned = client.get_utility().clean(
        &rootctx,
        &Value::str(format!("id {}, secret {}, basic {}", CLIENTID, CLIENTSECRET, pair)),
    );
    let surfaces = vec![
        RUSTCRATE::utility::voxgigstruct::stringify(&client.options(), None, false),
        RUSTCRATE::utility::voxgigstruct::stringify(&failed, None, false),
        RUSTCRATE::utility::voxgigstruct::stringify(&broken, None, false),
        brokenerr,
        RUSTCRATE::utility::voxgigstruct::stringify(&cleaned, None, false),
    ];
    let leaked: Vec<&String> = surfaces
        .iter()
        .filter(|s| [CLIENTID, CLIENTSECRET, pair.as_str()].iter().any(|held| s.contains(held)))
        .collect();
    let leaks = leaked.len();
    assert!(leaked.is_empty(), "a client credential was carried out: {:?}", leaked);

    println!(
        "secrets: client credentials grant refreshed {} token(s), renewed {} on a refusal and {} \
         on expiry, refused {} under GET-only, {} leak(s)",
        refreshed, refusal, expiry, getonly, leaks
    );
}

// Off by the config where it declares no auth, else by switching auth off: either
// way the feature places no credential, refreshes no token and retries nothing.
#[test]
fn auth_off_places_no_credential_and_refreshes_no_token() {
    let declared = declares_auth();
    let secrets = ["OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"];
    // The credential prepare_auth places, or a header or URL holding a secret.
    let carries = |call: &Call| {
        call.auth.is_some() || secrets.iter().any(|s| call.values.contains(s) || call.url.contains(s))
    };
    let mut sent: Vec<Call> = Vec::new();
    let mut refreshed = 0;
    let mut unnamed = 0;

    // An unnamed exchange names its secret as with auth on, by the scheme's
    // credential option, or not at all where the API declares no scheme.
    let scenarios: Vec<(&str, Vec<(&str, Value)>, Value, i64)> = vec![
        ("a key the chain resolves", vec![providers(vec![memory(&cred_env(), "OFFKEY01")])], Value::empty_map(), 200),
        ("an explicit credential", vec![], cred(Value::str("OFFKEY02"), Value::Noval), 200),
        (
            "a refusal",
            vec![
                ("name", Value::str("refresh_token")),
                providers(vec![memory("REFRESH_TOKEN", "OFFREFRESH01")]),
                exchange(vec![]),
            ],
            Value::empty_map(),
            401,
        ),
        (
            "an unnamed refresh exchange",
            vec![exchange(vec![])],
            jo(vec![("refresh", Value::str("OFFREFRESH01"))]),
            401,
        ),
        (
            "an unnamed client credentials exchange",
            vec![exchange(vec![("grant", Value::str("client_credentials"))])],
            jo(vec![("client", jo(vec![("id", Value::str("OFFKEY01")), ("secret", Value::str("OFFKEY02"))]))]),
            401,
        ),
    ];

    for (what, fopts, extra, status) in scenarios {
        if declared {
            place(&extra, "auth.active", Value::Bool(false), false);
        }
        let wire = Wire::new().apistatus(&[status]);
        let client = sdk_opts(&wire, fopts, extra);

        let _ = client.direct(jo(vec![("path", Value::str("/thing"))]));

        assert_eq!(wire.api().len(), 1, "{}: a request was retried with auth off: {}", what, wire.trace());
        assert_eq!(wire.token().len(), 0, "{}: a token was refreshed with auth off: {}", what, wire.trace());
        assert!(!carries(&wire.api()[0]), "{}: a credential was sent with auth off: {}", what, wire.trace());
        assert_eq!(
            secrets_call(&client, vec![Value::str("credential")]),
            Value::str(""),
            "{}: the feature resolved a credential with auth off",
            what
        );

        sent.extend(wire.api());
        refreshed += wire.token().len();
        if what.starts_with("an unnamed") {
            unnamed += 1;
        }
    }

    println!(
        "secrets: auth off by {}: {} request(s), {} credential(s), {} token(s)",
        if declared { "option" } else { "config" },
        sent.len(),
        sent.iter().filter(|c| carries(c)).count(),
        refreshed
    );
    println!("secrets: auth off with an unnamed exchange: {} client(s) built", unnamed);
}

// A list call through the whole pipeline: the auth step, the secrets transport
// and the result step. Returns the message the call fails with.
fn refusal(client: &Rc<ProjectNameSDK>) -> String {
    let utility = client.get_utility();
    let point = jo(vec![
        ("parts", ja(vec![])),
        ("args", jo(vec![("params", ja(vec![]))])),
        ("params", ja(vec![])),
        ("alias", jo(vec![])),
        ("transform", jo(vec![])),
    ]);
    let ctx = utility.make_context(
        CtxSpec { opname: Some("list".to_string()), point: Some(point), ..Default::default() },
        Some(&client.get_root_ctx()),
    );
    utility.make_spec(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    if let Err(err) = utility.make_request(&ctx) {
        return err.msg;
    }
    if let Err(err) = utility.make_response(&ctx) {
        return err.msg;
    }
    let result = ctx.result.borrow().clone().expect("a result");
    let msg = result.borrow().err.as_ref().map(|e| e.msg.clone()).unwrap_or_default();
    msg
}

fn bare(msg: &str) -> bool {
    let at = "request: 401: ";
    msg.find(at).is_some_and(|i| !msg[i + at.len()..].contains(':'))
}

// With the feature active the auth step leaves no mark, since the
// credential is placed later, at the transport: a refusal reads as the
// server sent it.
#[test]
fn a_refusal_reads_bare_with_the_feature_active() {
    if skipped_without_auth() {
        return;
    }
    let allow = || vec![("allow", jo(vec![("op", ops(&["direct", "graphql", "list"]))]))];
    let mut seen = [0, 0, 0];

    let wire = Wire::new().apistatus(&[401]);
    let msg = refusal(&sdk_with(&wire, vec![providers(vec![memory(&cred_env(), "BAREKEY01")])], allow()));
    assert!(bare(&msg), "expected a bare message, got: {}", msg);
    credential_is(call_auth(&wire.api(), 0), "BAREKEY01");
    seen[0] += 1;

    let wire = Wire::new().apistatus(&[401, 401]);
    let msg = refusal(&sdk_with(&wire, vec![
        ("name", Value::str("refresh_token")),
        providers(vec![memory("REFRESH_TOKEN", "BAREREFRESH01")]),
        exchange(vec![]),
    ], allow()));
    assert!(bare(&msg), "expected a bare message, got: {}", msg);
    assert_eq!(wire.token().len(), 2, "expected the first refresh and one on the refusal");
    assert_eq!(wire.api().len(), 2, "expected the request to be retried once");
    credential_is(call_auth(&wire.api(), 1), "ACCESS02");
    seen[1] += 1;

    let wire = Wire::new().apistatus(&[401]);
    let msg = refusal(&sdk_with(&wire, vec![providers(vec![callable(|_name| Value::Noval)])], allow()));
    assert!(bare(&msg), "expected a bare message, got: {}", msg);
    assert_eq!(call_auth(&wire.api(), 0), None, "nothing resolved, yet a credential went out");
    seen[2] += 1;

    println!("secrets: 401 bare with a resolved credential: {}, after a refresh: {}, with none: {}",
        seen[0], seen[1], seen[2]);
}

// ---- beside a credential the caller set -----------------------------------

// A header name in lower case, and with its first letter upper case.
fn spellings(name: &str) -> Vec<String> {
    let lower = name.to_lowercase();
    vec![lower.clone(), lower[..1].to_uppercase() + &lower[1..]]
}

fn header(name: &str, value: &str) -> Value {
    jo(vec![(name, Value::str(value))])
}

// The values a request carries under a header name, however it was spelled.
fn values_of(call: &Call, name: &str) -> Vec<String> {
    call.headers.iter().filter(|(key, _)| key.eq_ignore_ascii_case(name)).map(|(_, value)| value.clone()).collect()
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

// Where the credential goes, as a scheme declares it.
fn owned() -> Value {
    jo(vec![("auth", jo(vec![("in", Value::str(cred_in())), ("name", Value::str(cred_name()))]))])
}

const STATES: [&str; 4] = ["option", "empty", "key", "token"];

// A client: the key as its option with the feature off, or the feature on with
// a chain that resolves nothing, the key, or a refresh token that gets one.
fn sdk_in(wire: &Wire, state: &str, given: Value) -> Rc<ProjectNameSDK> {
    match state {
        "option" => {
            let given = with_cred(cred(Value::str("HELDKEY01"), Value::str("PASS01")), given);
            sdk_opts(wire, vec![("active", Value::Bool(false))], given)
        }
        "key" => sdk_opts(wire, vec![providers(vec![memory(&cred_env(), "HELDKEY01")])], given),
        "token" => exchange_sdk_with(wire, vec![exchange(vec![])], given),
        _ => sdk_opts(wire, vec![providers(vec![])], given),
    }
}

// A value that went out as a credential is one the cleaned copies mask.
fn registered(client: &Rc<ProjectNameSDK>, value: &str) -> bool {
    let cleaned = client.get_utility().clean(&client.get_root_ctx(), &header("probe", value));
    !format!("{:?}", cleaned).contains(value)
}

// An operation that declares the scheme's name as an argument, which its match
// gives or not, through the steps it takes to its response.
fn operate(client: &Rc<ProjectNameSDK>, scheme: &Value, reqmatch: Value) {
    let (place, name) = sent_at(scheme);
    let arg = jo(vec![("name", Value::str(&name)), ("orig", Value::str(&name)), ("kind", Value::str(&place))]);
    let point = jo(vec![
        ("parts", ja(vec![Value::str("thing")])),
        ("args", jo(vec![("params", ja(vec![])), (&place, ja(vec![arg]))])),
        ("params", ja(vec![])),
        ("alias", jo(vec![])),
        ("transform", jo(vec![])),
    ]);
    let utility = client.get_utility();
    let ctx = utility.make_context(
        CtxSpec {
            opname: Some("load".to_string()),
            point: Some(point),
            reqmatch: Some(reqmatch),
            ..Default::default()
        },
        Some(&client.get_root_ctx()),
    );
    utility.make_spec(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    utility.make_request(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
}

#[test]
fn what_a_call_passes_itself_goes_out_as_passed_and_its_refusal_refreshes_nothing() {
    if skipped_without_auth() {
        return;
    }
    let (mut own, mut kept) = (0, 0);
    let scheme = owned();
    for state in STATES {
        for way in ways(&scheme, "OWN01") {
            let wire = Wire::new().apistatus(&[401]);
            let client = sdk_in(&wire, state, Value::empty_map());
            let calls = if "query" == cred_in() {
                vec![("query", header(cred_name(), "OWN01")), ("path", Value::Str(format!("/thing?{}=OWN01", cred_name())))]
            } else {
                vec![("ctrl", jo(vec![way.clone()])), way.clone()]
            };
            for call in calls {
                client.direct(jo(vec![("path", Value::str("/thing")), call])).expect("direct answers");
            }
            // A query argument is not the call's own.
            let argued = "query" != cred_in();
            if argued {
                operate(&client, &scheme, header(cred_name(), "OWN01"));
            }

            assert_eq!(wire.token().len(), 0, "{}: a token was refreshed", state);
            assert_eq!(wire.api().len(), if argued { 3 } else { 2 }, "{}: a refusal was retried", state);
            for call in wire.api() {
                own += 1;
                assert_eq!(carried(&call, &scheme).as_deref(), Some("OWN01"),
                    "{}: {:?}: {} {:?}", state, way, call.url, call.headers);
                kept += 1;
            }
        }
    }
    println!("secrets: the call's own {} kept on {} of {} request(s)", cred_in(), kept, own);
}

#[test]
fn what_the_client_sets_gives_way_to_a_credential_the_client_holds_and_to_nothing_else() {
    if skipped_without_auth() {
        return;
    }
    let (mut sent, mut replaced) = (0, 0);
    let scheme = owned();
    let mut cases: Vec<(Vec<(&str, Value)>, Value)> =
        ways(&scheme, "OWN01").into_iter().map(|way| (vec![way], Value::Noval)).collect();
    // A query argument does as the client's own parameter.
    if "query" == cred_in() {
        cases.push((vec![], header(cred_name(), "OWN01")));
    }
    for on in [true, false] {
        for state in STATES {
            for way in &cases {
                let given = jo(way.0.clone());
                if !on {
                    place(&given, "auth", jo(vec![("active", Value::Bool(false))]), false);
                }
                let wire = Wire::new().apistatus(&[401]);
                let client = sdk_in(&wire, state, given);
                operate(&client, &scheme, way.1.clone());

                let which = format!("auth {}, {}: {:?}", on, state, way);
                let refreshed = on && "token" == state;
                let held = on && "empty" != state;
                assert_eq!(wire.token().len(), if refreshed { 2 } else { 0 }, "{}", which);
                assert_eq!(wire.api().len(), if refreshed { 2 } else { 1 }, "{}", which);
                for (i, call) in wire.api().iter().enumerate() {
                    let value = carried(call, &scheme);
                    if held {
                        let token = if refreshed { format!("ACCESS0{}", 1 + i) } else { "HELDKEY01".to_string() };
                        paired_is(value, &token, if "option" == state { "PASS01" } else { "" });
                        replaced += 1;
                    } else {
                        assert_eq!(value.as_deref(), Some("OWN01"), "{}: {} {:?}", which, call.url, call.headers);
                        sent += 1;
                    }
                }
                if way.0.is_empty() {
                    assert_eq!(registered(&client, "OWN01"), !held, "{}", which);
                }
            }
        }
    }
    println!("secrets: the client's {} sent on {} request(s), replaced on {}", cred_in(), sent, replaced);
}


// ---- sets -----------------------------------------------------------------
//
// These cases send real requests through the Wire, not prepare(): this port
// resolves the chain at the transport, where it places each scheme of the set.

fn items(node: &Value, key: &str) -> Vec<Value> {
    match getp(node, key) {
        Value::List(list) => list.borrow().clone(),
        _ => Vec::new(),
    }
}

fn kind_is(scheme: &Value, kind: &str) -> bool {
    get_str(scheme, "kind").as_deref() == Some(kind)
}

// The kinds of scheme that send a key as given, and those that refresh a token.
const RAWKINDS: [&str; 2] = ["apikey", "bearer"];
const REFRESHING: [&str; 2] = ["client", "refresh"];

fn kind_in(scheme: &Value, kinds: &[&str]) -> bool {
    kinds.iter().any(|kind| kind_is(scheme, kind))
}

// Whether each record of a set has an environment name of its own.
fn env_apart(set: &Value) -> bool {
    let ids = set_ids(set);
    ids.iter().map(|id| env_of(id)).collect::<std::collections::BTreeSet<String>>().len() == ids.len()
}

// A set of several schemes that each place a key as given.
fn raw_set(check: &dyn Fn(&Value) -> bool) -> Option<Value> {
    sets().into_iter().find(|set| {
        let held = items(set, "scheme");
        1 < held.len() && held.iter().all(|scheme| kind_in(scheme, &RAWKINDS)) && check(set)
    })
}

// The set of one scheme of this kind, where it passes the check.
fn lone_set(kind: &str, check: &dyn Fn(&Value) -> bool) -> Option<Value> {
    sets().into_iter().find(|set| {
        let held = items(set, "scheme");
        1 == held.len() && kind_is(&held[0], kind) && check(&held[0])
    })
}

// What a request carries under one scheme of a set, where that scheme places it.
fn carried(call: &Call, scheme: &Value) -> Option<String> {
    let (place, name) = sent_at(scheme);
    let mut found: Vec<String> = Vec::new();
    if "query" == place {
        let query = call.url.split_once('?').map_or("", |(_, query)| query);
        for pair in query.split('&') {
            let (key, val) = pair.split_once('=').unwrap_or((pair, ""));
            if name == pct_decode(key) {
                found.push(pct_decode(val));
            }
        }
    } else if "cookie" == place {
        for piece in values_of(call, "cookie").join(", ").split(';') {
            let (key, val) = piece.trim().split_once('=').unwrap_or((piece.trim(), ""));
            if name == key {
                found.push(val.to_string());
            }
        }
    } else {
        found.extend(values_of(call, &name));
    }
    if found.is_empty() {
        None
    } else {
        Some(found.join(", "))
    }
}

fn formed(scheme: &Value, value: &str) -> String {
    let auth = getp(scheme, "auth");
    let header = "header" == get_str(&auth, "in").unwrap_or_else(|| "header".to_string());
    let prefix = if header { get_str(&auth, "prefix").unwrap_or_default() } else { String::new() };
    if prefix.is_empty() {
        value.to_string()
    } else {
        format!("{} {}", prefix, value)
    }
}

// Options holding each value at the path of its option.
fn holding(records: &[(String, &str)]) -> Value {
    let opts = Value::empty_map();
    for (id, value) in records {
        place(&opts, &path_of(id), Value::str(*value), false);
    }
    opts
}

// A client naming a set, not pinned to a key, its options at the paths this
// SDK sets them, the secrets feature's own beside them.
fn set_sdk(wire: &Wire, base: &str, set: &Value, given: Value, fopts: Value)
    -> Result<Rc<ProjectNameSDK>, RUSTCRATE::ProjectNameError> {
    let opts = jo(vec![
        ("base", Value::str(base)),
        ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
        ("system", jo(vec![("fetch", wire.fetch())])),
        ("auth", jo(vec![("scheme", getp(set, "name"))])),
        ("feature", jo(vec![("secrets", fopts)])),
    ]);
    ProjectNameSDK::new(at_path(&with_cred(given, opts)))
}

fn chained(records: &[(String, String)], extra: Vec<(&str, Value)>) -> Value {
    let fopts = jo(vec![("active", Value::Bool(true)), ("providers", Value::list(vec![memory_of(records)]))]);
    for (key, val) in extra {
        RUSTCRATE::core::helpers::setp(&fopts, key, val);
    }
    fopts
}

fn sent_ok(client: &Rc<ProjectNameSDK>, path: &str) {
    let res = client.direct(jo(vec![("path", Value::str(path))])).expect("direct");
    assert_eq!(getp(&res, "ok"), Value::Bool(true), "the request failed: {:?}", get_str(&res, "err"));
}

#[derive(Default)]
struct SetsSeen {
    records: usize,
    several: usize,
    basic: usize,
    signing: usize,
    first: usize,
    refresh: usize,
    credname: usize,
    given: usize,
    scope: usize,
    again: usize,
    beside: usize,
    gave: usize,
    alone: usize,
}

// Each record of a set of several schemes is asked of the chain by its own id.
fn sets_several(seen: &mut SetsSeen) {
    // Records that meet as environment names are one variable there.
    let Some(set) = raw_set(&env_apart) else {
        println!("SKIP secrets: no set of this SDK sends several schemes that each place a key");
        return;
    };
    let ids = set_ids(&set);
    let records: Vec<(String, String)> = ids.iter().enumerate().map(|(i, id)| (id.clone(), format!("CHAINED0{}", i))).collect();
    let wire = Wire::new();
    let client = set_sdk(&wire, BASE, &set, Value::empty_map(), chained(&records, vec![]))
        .unwrap_or_else(|err| panic!("no client: {}", err.msg));
    sent_ok(&client, "/");
    for scheme in items(&set, "scheme") {
        let id = slot_ids(&scheme).into_iter().next().unwrap_or_default();
        let at = ids.iter().position(|held| *held == id).unwrap_or(0);
        assert_eq!(carried(&wire.api()[0], &scheme), Some(formed(&scheme, &format!("CHAINED0{}", at))),
            "{}: {}", get_str(&scheme, "name").unwrap_or_default(), wire.trace());
    }
    seen.records += ids.len();
    seen.several += 1;
}

// feature.secrets.name is refused where the chosen set asks for several records.
fn sets_name_refused() {
    let Some(set) = sets().into_iter().find(|set| 1 < items(set, "scheme").len()) else {
        println!("SKIP secrets: every set of this SDK holds one scheme");
        return;
    };
    let wire = Wire::new();
    let fopts = chained(&[], vec![("name", Value::str("zzname"))]);
    match set_sdk(&wire, BASE, &set, Value::empty_map(), fopts) {
        Ok(_) => panic!("a client naming one secret for a set of several schemes was made"),
        Err(err) => {
            assert_eq!(err.code, "secrets_name", "{}", err.msg);
            let quoted = format!("'{}'", get_str(&set, "name").unwrap_or_default());
            assert!(err.msg.contains(&quoted), "{}", err.msg);
        }
    }
}

// A Basic set asks the chain for its user and its password by their ids.
fn sets_basic(seen: &mut SetsSeen) {
    let Some(set) = lone_set("basic", &|_| true) else {
        println!("SKIP secrets: no set of this SDK sends HTTP Basic alone");
        return;
    };
    let scheme = items(&set, "scheme")[0].clone();
    let ids = slot_ids(&scheme);
    let records = vec![(ids[0].clone(), "CHAINUSER01".to_string()), (ids[1].clone(), "CHAINPASS01".to_string())];
    let wire = Wire::new();
    let client = set_sdk(&wire, BASE, &set, Value::empty_map(), chained(&records, vec![]))
        .unwrap_or_else(|err| panic!("no client: {}", err.msg));
    sent_ok(&client, "/");
    let pair = RUSTCRATE::utility::clean::base64_encode(b"CHAINUSER01:CHAINPASS01");
    assert_eq!(carried(&wire.api()[0], &scheme), Some(formed(&scheme, &pair)), "{}", wire.trace());
    seen.records += 2;
    seen.basic += 1;
}

// The signer asks the chain for its key by each record's id.
fn sets_signing(seen: &mut SetsSeen) {
    let found = lone_set("hmac", &|_| true);
    let Some(set) = found.filter(|_| fh_has_feature("hmac")) else {
        println!("SKIP secrets: no set of this SDK signs alone with the hmac feature generated");
        return;
    };
    let scheme = items(&set, "scheme")[0].clone();
    let ids = slot_ids(&scheme);
    let header = get_str(&getp(&scheme, "hmac"), "header").unwrap_or_else(|| "authorization".to_string()).to_lowercase();
    let sent: RefCell<Vec<Call>> = RefCell::new(Vec::new());
    let signed_by = |given: Value, fopts: Value| -> Option<String> {
        let wire = Wire::new();
        let feature = jo(vec![("hmac", jo(vec![("active", Value::Bool(true))])), ("secrets", fopts)]);
        if fh_has_feature("test") {
            RUSTCRATE::core::helpers::setp(&feature, "test", jo(vec![("active", Value::Bool(false))]));
        }
        let opts = jo(vec![
            ("test", jo(vec![("active", Value::Bool(true))])),
            ("base", Value::str("http://sign.test")),
            ("path", jo(vec![("prefix", Value::str("")), ("suffix", Value::str(""))])),
            ("allow", jo(vec![("op", ops(&["direct", "graphql"]))])),
            ("auth", jo(vec![("scheme", getp(&set, "name"))])),
            ("system", jo(vec![
                ("fetch", wire.fetch()),
                ("now", Value::Num(1664932648.0)),
                ("nonce", Value::str("n0")),
            ])),
            ("feature", feature),
        ]);
        let client = ProjectNameSDK::new(at_path(&with_cred(given, opts)))
            .unwrap_or_else(|err| panic!("no client: {}", err.msg));
        let _ = client.direct(jo(vec![("method", Value::str("GET")), ("path", Value::str("/thing"))]));
        sent.borrow_mut().extend(wire.api());
        let calls = wire.calls.borrow();
        calls.first().and_then(|call| call.headers.iter().find(|(key, _)| *key == header).map(|(_, v)| v.clone()))
    };
    let given = signed_by(holding(&[(ids[0].clone(), "SIGNID01"), (ids[1].clone(), "SIGNSECRET01")]),
        jo(vec![("active", Value::Bool(false))]));
    let records = vec![(ids[0].clone(), "SIGNID01".to_string()), (ids[1].clone(), "SIGNSECRET01".to_string())];
    let from_chain = signed_by(Value::empty_map(), chained(&records, vec![]));
    // With the exchange on, the set has no scheme to place a refreshed token:
    // it refreshes none, and its request goes out signed as before.
    let keyed = holding(&[(ids[0].clone(), "SIGNID01"), (ids[1].clone(), "SIGNSECRET01")]);
    RUSTCRATE::core::helpers::setp(&keyed, "refresh", Value::str("REFRESH01"));
    let exchanged = signed_by(keyed, jo(vec![
        ("active", Value::Bool(true)),
        ("exchange", jo(vec![("active", Value::Bool(true))])),
    ]));
    assert!(given.as_deref().is_some_and(|v| !v.is_empty()), "the signer signed nothing with its key given");
    assert_eq!(from_chain, given);
    assert_eq!(exchanged, given, "with the exchange on, the signing set did not sign as without it");
    let signed = sent.borrow();
    let beside: Vec<&String> = signed
        .iter()
        .flat_map(|call| &call.headers)
        .filter(|(name, value)| {
            *name != header
                && ("authorization" == name
                    || ["SIGNID01", "SIGNSECRET01", "ACCESS"].iter().any(|held| value.contains(held)))
        })
        .map(|(name, _)| name)
        .collect();
    assert_eq!(signed.len(), 3, "expected one request of each client");
    assert!(beside.is_empty(), "a header beside the signature carried a credential: {:?}", beside);
    println!("secrets: signed {} request(s) in {}, {} credential header(s) beside it", signed.len(), header, beside.len());
    seen.records += 2;
    seen.signing += 1;
}

// As the auth step has it for the options' own credentials: what the caller
// sets stands in for the scheme it names, and under the first set's name
// gives way to another set the chain resolves.
fn sets_beside(seen: &mut SetsSeen) {
    let mut first = sets().first().map(|set| items(set, "scheme")).unwrap_or_default();
    first.retain(|scheme| !kind_is(scheme, "hmac"));
    let shares =
        |set: &Value| items(set, "scheme").iter().any(|scheme| first.iter().any(|one| sent_at(one) == sent_at(scheme)));
    let raw: Vec<Value> = sets()
        .into_iter()
        .filter(|set| items(set, "scheme").iter().all(|scheme| kind_in(scheme, &RAWKINDS)) && env_apart(set))
        .collect();
    let several: Vec<&Value> = raw.iter().filter(|set| 1 < items(set, "scheme").len()).collect();
    let others: Vec<&Value> = raw.iter().filter(|set| !first.is_empty() && !shares(set)).collect();
    if several.is_empty() && others.is_empty() {
        println!("SKIP secrets: no set of this SDK leaves a name for the caller to set");
        return;
    }
    // The one request of a client of a set, with what the caller set and a chain
    // that holds these options.
    let called = |set: &Value, scheme: &Value, way: &(&'static str, Value), ids: Vec<String>| -> Call {
        let records: Vec<(String, String)> = ids.into_iter().map(|id| (id, "CHAINED01".to_string())).collect();
        let wire = Wire::new();
        let client = set_sdk(&wire, BASE, set, jo(vec![way.clone()]), chained(&records, vec![]))
            .unwrap_or_else(|err| panic!("no client: {}", err.msg));
        operate(&client, scheme, Value::Noval);
        assert_eq!(wire.api().len(), 1, "expected one request: {}", wire.trace());
        wire.api().remove(0)
    };

    for set in several {
        let held = items(set, "scheme");
        for (i, scheme) in held.iter().enumerate() {
            let rest: Vec<&Value> = held.iter().enumerate().filter(|(j, _)| i != *j).map(|(_, other)| other).collect();
            for way in ways(scheme, "CALLER01") {
                let call = called(set, scheme, &way, rest.iter().flat_map(|other| slot_ids(other)).collect());
                assert_eq!(carried(&call, scheme).as_deref(), Some("CALLER01"), "{} {:?}", call.url, call.headers);
                for other in &rest {
                    assert_eq!(carried(&call, other), Some(formed(other, "CHAINED01")), "{:?}: {} {:?}", way, call.url, call.headers);
                }
                seen.beside += 1;
            }
        }
    }
    for set in others {
        for scheme in &first {
            for way in ways(scheme, "CALLER01") {
                let call = called(set, scheme, &way, set_ids(set));
                assert_eq!(carried(&call, scheme), None, "{:?} beside the set: {} {:?}", way, call.url, call.headers);
                seen.gave += 1;
                let call = called(set, scheme, &way, vec![]);
                assert_eq!(carried(&call, scheme).as_deref(), Some("CALLER01"), "{} {:?}", call.url, call.headers);
                seen.alone += 1;
            }
        }
    }
}

// The path of a declared exchange's endpoint, or the default.
fn token_path(exchange: &Value) -> String {
    match get_str(exchange, "url") {
        Some(url) => {
            let rest = url.split_once("://").map_or(url.as_str(), |(_, rest)| rest);
            let path = rest.find('/').map_or("", |at| &rest[at..]);
            path.split(['?', '#']).next().unwrap_or_default().trim_start_matches('/').to_string()
        }
        None => "auth/token".to_string(),
    }
}

// A client scheme spends the caller's token first, then refreshes with its declared exchange.
fn sets_client(seen: &mut SetsSeen) {
    let Some(set) = lone_set("client", &|scheme| matches!(getp(scheme, "exchange"), Value::Map(_))) else {
        println!("SKIP secrets: no set of this SDK sends a client credentials scheme with a declared exchange");
        return;
    };
    let scheme = items(&set, "scheme")[0].clone();
    let exchange = getp(&scheme, "exchange");
    let slot = getp(&scheme, "slot");
    let slotted = |key: &str| get_str(&slot, key).unwrap_or_default();
    let wire = Wire::new().apistatus(&[401, 200]).tokenpath(&token_path(&exchange), "access_token");
    let given = holding(&[(slotted("token"), "CALLER01"), (slotted("id"), "CLIENT01"), (slotted("secret"), "SECRET01")]);
    let fopts = jo(vec![
        ("active", Value::Bool(true)),
        ("providers", Value::list(vec![])),
        ("exchange", jo(vec![("active", Value::Bool(true))])),
    ]);
    let client = set_sdk(&wire, "http://grant.test/api", &set, given, fopts)
        .unwrap_or_else(|err| panic!("no client: {}", err.msg));
    sent_ok(&client, "/thing");
    let api = wire.api();
    assert_eq!(api.len(), 2, "expected the refused request and its retry: {}", wire.trace());
    assert_eq!(carried(&api[0], &scheme), Some(formed(&scheme, "CALLER01")));
    assert_eq!(carried(&api[1], &scheme), Some(formed(&scheme, "ACCESS01")));
    let refreshed = wire.token();
    assert_eq!(refreshed.len(), 1, "expected one refresh, on the refusal");
    if let Some(url) = get_str(&exchange, "url") {
        assert_eq!(refreshed[0].url, url);
    }
    let body = refreshed[0].body.clone().unwrap_or_default();
    assert!(body.starts_with("grant_type=client_credentials"), "{}", body);
    let pair = RUSTCRATE::utility::clean::base64_encode(b"CLIENT01:SECRET01");
    assert_eq!(refreshed[0].authz, Some(format!("Basic {}", pair)));
    seen.first += 1;
}

// A refresh scheme asks the chain for its refresh token by that record's id,
// and where the chain holds it under the credential's name alone, as 5.1.0
// asked for it, the exchange still finds it.
fn sets_refresh(seen: &mut SetsSeen) {
    let Some(set) = lone_set("refresh", &|scheme| {
        matches!(getp(scheme, "exchange"), Value::Map(_)) && get_str(&getp(scheme, "slot"), "refresh").is_some()
    }) else {
        println!("SKIP secrets: no set of this SDK sends a refresh scheme with a declared exchange");
        return;
    };
    let scheme = items(&set, "scheme")[0].clone();
    let exchange = getp(&scheme, "exchange");
    let slot = getp(&scheme, "slot");
    let (token, refresh) = (get_str(&slot, "token").unwrap_or_default(), get_str(&slot, "refresh").unwrap_or_default());
    let field = get_str(&exchange, "request").unwrap_or_else(|| "refresh_token".to_string());
    let refreshed_with = |records: Vec<(String, String)>| -> String {
        let wire = Wire::new().apistatus(&[401, 200]).tokenpath(&token_path(&exchange), "access_token");
        let fopts = chained(&records, vec![("exchange", jo(vec![("active", Value::Bool(true))]))]);
        let client = set_sdk(&wire, "http://grant.test/api", &set, holding(&[(token.clone(), "CALLER01")]), fopts)
            .unwrap_or_else(|err| panic!("no client: {}", err.msg));
        sent_ok(&client, "/thing");
        let api = wire.api();
        assert_eq!(api.len(), 2, "expected the refused request and its retry: {}", wire.trace());
        assert_eq!(carried(&api[0], &scheme), Some(formed(&scheme, "CALLER01")));
        assert_eq!(carried(&api[1], &scheme), Some(formed(&scheme, "ACCESS01")));
        let refreshed = wire.token();
        assert_eq!(refreshed.len(), 1, "expected one refresh, on the refusal");
        match getp(&bodyof(&refreshed[0]), &field) {
            Value::Str(sent) => sent,
            other => panic!("the exchange sent no {}: {:?}", field, other),
        }
    };
    let sent = refreshed_with(vec![(refresh.clone(), "CHAINREFRESH01".to_string()), (token.clone(), "WRONGREFRESH01".to_string())]);
    assert_eq!(sent, "CHAINREFRESH01");
    seen.refresh += 1;
    let sent = refreshed_with(vec![(token.clone(), "OLDREFRESH01".to_string())]);
    assert_eq!(sent, "OLDREFRESH01");
    seen.credname += 1;
}

// Each value given in code reaches its own scheme where records meet as
// environment names.
fn sets_given(seen: &mut SetsSeen) {
    let Some(set) = raw_set(&|set| !env_apart(set)) else {
        println!("SKIP secrets: no set of this SDK sends two keys whose records meet as environment names");
        return;
    };
    let ids = set_ids(&set);
    let values: Vec<String> = (0..ids.len()).map(|i| format!("GIVEN0{}", i)).collect();
    let records: Vec<(String, &str)> = ids.iter().cloned().zip(values.iter().map(String::as_str)).collect();
    let wire = Wire::new();
    let fopts = jo(vec![("active", Value::Bool(true)), ("providers", Value::list(vec![]))]);
    let client = set_sdk(&wire, BASE, &set, holding(&records), fopts)
        .unwrap_or_else(|err| panic!("no client: {}", err.msg));
    sent_ok(&client, "/");
    for scheme in items(&set, "scheme") {
        let id = slot_ids(&scheme).into_iter().next().unwrap_or_default();
        let at = ids.iter().position(|held| *held == id).unwrap_or(0);
        assert_eq!(carried(&wire.api()[0], &scheme), Some(formed(&scheme, &values[at])),
            "{}: {}", get_str(&scheme, "name").unwrap_or_default(), wire.trace());
    }
    seen.given += ids.len();
}

// One field of a form body, decoded.
fn form_value(body: &str, key: &str) -> Option<String> {
    let decode = |text: &str| pct_decode(&text.replace('+', " "));
    body.split('&').find_map(|pair| {
        let (name, value) = pair.split_once('=').unwrap_or((pair, ""));
        (key == decode(name)).then(|| decode(value))
    })
}

// Each client scheme asks for its token with the scope its own exchange declares.
fn sets_scope(seen: &mut SetsSeen) {
    let found: Vec<Value> = sets().into_iter().filter(|set| {
        let held = items(set, "scheme");
        1 == held.len() && kind_is(&held[0], "client")
            && get_str(&getp(&held[0], "exchange"), "scope").is_some_and(|scope| !scope.is_empty())
    }).collect();
    if found.is_empty() {
        println!("SKIP secrets: no set of this SDK sends a client scheme whose exchange declares a scope");
        return;
    }
    for set in found {
        let name = get_str(&set, "name").unwrap_or_default();
        let scheme = items(&set, "scheme")[0].clone();
        let exchange = getp(&scheme, "exchange");
        let slot = getp(&scheme, "slot");
        let slotted = |key: &str| get_str(&slot, key).unwrap_or_default();
        let wire = Wire::new().tokenpath(&token_path(&exchange), "access_token");
        let given = holding(&[(slotted("id"), "CLIENT01"), (slotted("secret"), "SECRET01")]);
        let fopts = jo(vec![
            ("active", Value::Bool(true)),
            ("providers", Value::list(vec![])),
            ("exchange", jo(vec![("active", Value::Bool(true))])),
        ]);
        let client = set_sdk(&wire, "http://grant.test/api", &set, given, fopts)
            .unwrap_or_else(|err| panic!("{}: no client: {}", name, err.msg));
        sent_ok(&client, "/thing");
        let refreshed = wire.token();
        assert_eq!(refreshed.len(), 1, "{}: expected one refresh: {}", name, wire.trace());
        let body = refreshed[0].body.clone().unwrap_or_default();
        assert_eq!(form_value(&body, "scope"), get_str(&exchange, "scope"), "{}: {}", name, body);
        seen.scope += 1;
    }
}

// A set the chain resolves in part is asked again on the next request.
fn sets_again(seen: &mut SetsSeen) {
    let found: Vec<Value> = sets().into_iter().filter(|set| {
        let held = items(set, "scheme");
        2 == held.len()
            && held.iter().any(|scheme| kind_in(scheme, &REFRESHING) && matches!(getp(scheme, "exchange"), Value::Map(_)))
            && held.iter().any(|scheme| kind_in(scheme, &RAWKINDS))
    }).collect();
    if found.is_empty() {
        println!("SKIP secrets: no set of this SDK sends a key beside a scheme that refreshes its token");
        return;
    }
    for set in found {
        let name = get_str(&set, "name").unwrap_or_default();
        let held = items(&set, "scheme");
        let refresher = held.iter().find(|scheme| kind_in(scheme, &REFRESHING)).cloned().unwrap_or(Value::Noval);
        let key = held.iter().find(|scheme| kind_in(scheme, &RAWKINDS)).cloned().unwrap_or(Value::Noval);
        let keyid = slot_ids(&key).into_iter().next().unwrap_or_default();
        let slot = getp(&refresher, "slot");
        let slotted = |key: &str| get_str(&slot, key).unwrap_or_default();
        let given = if kind_is(&refresher, "client") {
            holding(&[(slotted("id"), "CLIENT01"), (slotted("secret"), "SECRET01")])
        } else {
            holding(&[(slotted("refresh"), "REFRESH01")])
        };
        // The environment is the whole process's and these tests run at once,
        // so a provider over a cell stands in for it.
        let late: Rc<RefCell<Option<String>>> = Rc::new(RefCell::new(None));
        let chain = {
            let late = late.clone();
            callable(move |asked| match late.borrow().as_ref() {
                Some(value) if asked == keyid => Value::str(value),
                _ => Value::Noval,
            })
        };
        let wire = Wire::new().tokenpath(&token_path(&getp(&refresher, "exchange")), "access_token");
        let fopts = jo(vec![
            ("active", Value::Bool(true)),
            ("providers", Value::list(vec![chain])),
            ("exchange", jo(vec![("active", Value::Bool(true))])),
        ]);
        let client = set_sdk(&wire, "http://grant.test/api", &set, given, fopts)
            .unwrap_or_else(|err| panic!("{}: no client: {}", name, err.msg));
        sent_ok(&client, "/one");
        *late.borrow_mut() = Some("LATEKEY01".to_string());
        sent_ok(&client, "/two");
        let api = wire.api();
        assert_eq!(api.len(), 2, "{}: expected two requests: {}", name, wire.trace());
        assert_eq!(carried(&api[0], &key), None, "{}", name);
        assert_eq!(carried(&api[1], &key), Some(formed(&key, "LATEKEY01")), "{}: the second request", name);
        assert_eq!(carried(&api[1], &refresher), Some(formed(&refresher, "ACCESS01")), "{}", name);
        seen.again += 1;
    }
}

// libtest has no hook after a group of tests, so one test runs the cases of
// the sets in turn and prints what they saw.
#[test]
fn secrets_sets() {
    if skipped_without_auth() {
        return;
    }
    let mut seen = SetsSeen::default();
    sets_several(&mut seen);
    sets_name_refused();
    sets_basic(&mut seen);
    sets_signing(&mut seen);
    sets_beside(&mut seen);
    sets_client(&mut seen);
    sets_refresh(&mut seen);
    sets_given(&mut seen);
    sets_scope(&mut seen);
    sets_again(&mut seen);
    println!(
        "secrets: sets asked the chain for {} record(s) of {} set(s) of several schemes, {} Basic set(s) and \
         {} signing set(s), and spent the caller's token first in {} client set(s)",
        seen.records, seen.several, seen.basic, seen.signing, seen.first
    );
    println!(
        "secrets: refresh sets asked the chain for the refresh token by its own id in {} set(s), and by the \
         credential's name where that held none in {}",
        seen.refresh, seen.credname
    );
    println!(
        "secrets: {} value(s) given in code reached their own scheme, {} token request(s) carried their \
         scheme's scope, and {} set(s) resolved in part were asked again",
        seen.given, seen.scope, seen.again
    );
    println!(
        "secrets: the caller's credential went out beside {} set(s) resolved in part, gave way to {} other set(s), \
         and went out for {} that resolved none",
        seen.beside, seen.gave, seen.alone
    );
}
