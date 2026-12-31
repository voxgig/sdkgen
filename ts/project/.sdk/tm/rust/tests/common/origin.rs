// A server for the API, one beside it, and a client whose features and
// transport a test chooses. 127.0.0.1 and localhost differ as hosts, so as
// origins.

use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex, MutexGuard};

use RUSTCRATE::core::helpers::{ja, vfn};
use RUSTCRATE::utility::clean::clean_values;
use RUSTCRATE::utility::fetcher::fetcher_util;
use RUSTCRATE::utility::origin::bare_guard;

use super::*;

pub const KEY: &str = "APIKEY-canary-k4f8w2";
pub const BEARER: &str = "BEARER-canary-b7d2x5";
pub const REFRESH: &str = "REFRESH-canary-r3n6y8";
pub const REFRESHED: &str = "REFRESHED-canary-t9q1z4";
pub const OPT: &str = "OPTION-canary-o5h3j7";
pub const COOKIE: &str = "COOKIE-canary-c2m8l6";
pub const HSECRET: &str = "HMAC-secret-s6v4p9";
pub const STATED: &str = "STATED-canary-l1k5m3";
pub const CAPSIG: &str = "CAPSIG-p9o8i7u6y5";
pub const CAPKEY: &str = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request";
pub const CAPTOKEN: &str = "captok-7";

/// As a store signs a download, plain values beside the secret ones.
pub const SIGNED: &str = "/file?X-Amz-Algorithm=HMAC-SHA256\
    &X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600\
    &X-Amz-SignedHeaders=host&X-Amz-Security-Token=captok-7&X-Amz-Signature=CAPSIG-p9o8i7u6y5\
    &response-content-type=application%2Foctet-stream\
    &response-content-disposition=attachment%3B%20filename%3Dtalk.wav";

const CREDENTIAL_NAMES: [&str; 4] = ["authorization", "cookie", "x-api-key", "x-hmac"];

/// PayConex's format, signing into a header of its own.
pub fn hmac_scheme() -> Value {
    json_parse(
        r#"{"name":"hmac","kind":"hmac","slot":{"id":"key.id","secret":"key.secret"},
        "credential":["key.id","key.secret"],"hmac":{"header":"x-hmac",
        "value":["Hmac id=\"","id","\", nonce=\"","nonce","\", timestamp=\"","timestamp",
        "\", response=\"","signature","\""],
        "sign":["","method"," ","path","\n","nonce","\n","timestamp","\n\n","bodyhash",""],
        "digest":"sha256","decode":"utf8","output":"hex",
        "body":{"digest":"sha256","output":"hex"},"nonce":{"bytes":32,"output":"hex"},
        "time":"unix","path":"path"}}"#,
    )
    .expect("a scheme")
}

/// The scheme a refreshed token goes to, beside the one that signs.
pub fn bearer_scheme() -> Value {
    json_parse(
        r#"{"name":"bearer","kind":"bearer","slot":{"token":"token"},"credential":["token"],
        "auth":{"in":"header","name":"Authorization","prefix":"Bearer"}}"#,
    )
    .expect("a scheme")
}

/// One request as a server received it, its header names in lower case.
#[derive(Clone, Debug, Default)]
pub struct Arrival {
    pub at: &'static str,
    pub origin: String,
    pub method: String,
    pub url: String,
    pub headers: BTreeMap<String, String>,
    pub body: String,
}

impl Arrival {
    pub fn header(&self, name: &str) -> &str {
        self.headers.get(name).map_or("", String::as_str)
    }

    pub fn holds(&self, text: &str) -> bool {
        self.url.contains(text) || self.headers.values().any(|value| value.contains(text))
    }
}

#[derive(Default)]
struct Seen {
    arrivals: Vec<Arrival>,
    signatures: Vec<String>,
    refreshes: usize,
    spent: bool,
    moved: String,
}

struct Reply {
    status: u16,
    headers: Vec<(&'static str, String)>,
    body: String,
}

impl Reply {
    fn json(status: u16, body: &str) -> Reply {
        let headers = vec![("Content-Type", "application/json".to_string())];
        Reply { status, headers, body: body.to_string() }
    }

    fn moved(status: u16, to: String) -> Reply {
        Reply { status, headers: vec![("Location", to)], body: String::new() }
    }
}

/// The API, and another server: `declared` is the address an operation may
/// declare, `otherhost` the same server under a name that nothing declares.
pub struct World {
    pub api: String,
    pub declared: String,
    pub otherhost: String,
    seen: Arc<Mutex<Seen>>,
}

impl World {
    pub fn new() -> World {
        let listener = || TcpListener::bind("127.0.0.1:0").expect("a listener");
        let port = |one: &TcpListener| one.local_addr().expect("a bound address").port();
        let (api, other) = (listener(), listener());
        let world = World {
            api: format!("http://127.0.0.1:{}", port(&api)),
            declared: format!("http://127.0.0.1:{}", port(&other)),
            otherhost: format!("http://localhost:{}", port(&other)),
            seen: Default::default(),
        };
        world.serve("api", api);
        world.serve("other", other);
        world
    }

    fn serve(&self, at: &'static str, listener: TcpListener) {
        let (api, declared) = (self.api.clone(), self.declared.clone());
        let (otherhost, seen) = (self.otherhost.clone(), self.seen.clone());
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let Some(arrival) = received(at, &stream) else {
                    continue;
                };
                let reply = {
                    let mut seen = seen.lock().expect("the record");
                    let reply = match at {
                        "api" => api_reply(&mut seen, &arrival, &declared, &otherhost),
                        _ => other_reply(&arrival, &api, &otherhost),
                    };
                    if "api" == at && !arrival.header("x-hmac").is_empty() {
                        seen.signatures.push(arrival.header("x-hmac").to_string());
                    }
                    seen.arrivals.push(arrival.clone());
                    reply
                };
                respond(stream, "HEAD" == arrival.method, &reply);
            }
        });
    }

    fn seen(&self) -> MutexGuard<'_, Seen> {
        self.seen.lock().expect("the record")
    }

    pub fn reset(&self) {
        let mut seen = self.seen();
        seen.arrivals.clear();
        seen.refreshes = 0;
    }

    /// Where the API redirects a request for any other path of its own.
    pub fn move_to(&self, to: String) {
        self.seen().moved = to;
    }

    pub fn refreshes(&self) -> usize {
        self.seen().refreshes
    }

    pub fn all(&self) -> Vec<Arrival> {
        self.seen().arrivals.clone()
    }

    pub fn at(&self, at: &str) -> Vec<Arrival> {
        self.all().into_iter().filter(|arrival| at == arrival.at).collect()
    }

    /// Every canary a request to another origin must not carry, wherever it hides.
    pub fn leaked(&self, arrival: &Arrival) -> Vec<String> {
        let canaries = [KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET].map(String::from);
        let signatures = self.seen().signatures.clone();
        let mut found: Vec<String> = canaries
            .into_iter()
            .chain(signatures)
            .filter(|canary| arrival.holds(canary) || arrival.body.contains(canary.as_str()))
            .collect();
        let named = CREDENTIAL_NAMES.iter().filter(|name| arrival.headers.contains_key(**name));
        found.extend(named.map(|name| name.to_string()));
        found
    }
}

fn received(at: &'static str, stream: &TcpStream) -> Option<Arrival> {
    let mut reader = BufReader::new(stream.try_clone().ok()?);
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    let mut words = line.split_whitespace();
    let mut arrival = Arrival {
        at,
        method: words.next()?.to_string(),
        url: words.next()?.to_string(),
        ..Default::default()
    };
    loop {
        let mut line = String::new();
        reader.read_line(&mut line).ok()?;
        let Some((name, value)) = line.trim_end().split_once(':') else {
            break;
        };
        let value = value.trim();
        arrival
            .headers
            .entry(name.to_ascii_lowercase())
            .and_modify(|sent| *sent = format!("{}, {}", sent, value))
            .or_insert(value.to_string());
    }
    arrival.origin = format!("http://{}", arrival.header("host"));
    let mut body = Vec::new();
    if "chunked" == arrival.header("transfer-encoding") {
        loop {
            let mut line = String::new();
            reader.read_line(&mut line).ok()?;
            let size = usize::from_str_radix(line.trim(), 16).ok()?;
            let mut chunk = vec![0; size + 2];
            reader.read_exact(&mut chunk).ok()?;
            if 0 == size {
                break;
            }
            body.extend_from_slice(&chunk[..size]);
        }
    } else if let Ok(length) = arrival.header("content-length").parse() {
        body.resize(length, 0);
        reader.read_exact(&mut body).ok()?;
    }
    arrival.body = String::from_utf8_lossy(&body).to_string();
    Some(arrival)
}

fn respond(mut stream: TcpStream, head: bool, reply: &Reply) {
    let mut text = format!(
        "HTTP/1.1 {} Reply\r\nConnection: close\r\nContent-Length: {}\r\n",
        reply.status,
        reply.body.len()
    );
    for (name, value) in &reply.headers {
        text += &format!("{}: {}\r\n", name, value);
    }
    text += "\r\n";
    if !head {
        text += &reply.body;
    }
    let _ = stream.write_all(text.as_bytes());
}

fn path_only(arrival: &Arrival) -> &str {
    arrival.url.split('?').next().unwrap_or("")
}

fn api_reply(seen: &mut Seen, arrival: &Arrival, declared: &str, otherhost: &str) -> Reply {
    let ok = || Reply::json(200, r#"{"ok":true}"#);
    match path_only(arrival) {
        "/token" => {
            seen.refreshes += 1;
            Reply::json(200, &format!(r#"{{"access_token":"{}"}}"#, REFRESHED))
        }
        // The token a client holds before its first call there is spent.
        "/guarded" => {
            let spent = std::mem::replace(&mut seen.spent, true);
            if spent && arrival.holds(REFRESHED) {
                ok()
            } else {
                Reply::json(403, "{}")
            }
        }
        "/up" => Reply::moved(307, format!("{}/landed", declared)),
        "/up-other" => Reply::moved(307, format!("{}/landed", otherhost)),
        "/away-back" => Reply::moved(307, format!("{}/back", otherhost)),
        "/signed" => Reply::moved(302, format!("{}{}", otherhost, SIGNED)),
        "/created" => {
            let mut reply = Reply::json(201, r#"{"id":"c1"}"#);
            reply.headers.push(("Location", format!("{}{}", otherhost, SIGNED)));
            reply
        }
        "/home" | "/ok" => ok(),
        _ if !seen.moved.is_empty() => Reply::moved(307, seen.moved.clone()),
        _ => ok(),
    }
}

fn other_reply(arrival: &Arrival, api: &str, otherhost: &str) -> Reply {
    match path_only(arrival) {
        "/denied" => Reply::json(403, "{}"),
        "/unauthorized" => Reply::json(401, "{}"),
        "/hop" => Reply::moved(302, format!("{}/landed", otherhost)),
        "/hop-same" => Reply::moved(302, "/landed".to_string()),
        "/back" => Reply::moved(307, format!("{}/home", api)),
        _ => {
            let mut reply = Reply::json(200, r#"{"id":"landed","title":"Landed"}"#);
            reply.headers.push(("X-Cost", "5".to_string()));
            reply
        }
    }
}

pub type Wrap = Rc<dyn Fn(FetcherFn) -> FetcherFn>;

/// What a case gives its client beside the world's API as its base.
#[derive(Default)]
pub struct Case {
    pub features: Vec<(FeatureRef, Value)>,
    pub transport: Option<FetcherFn>,
    pub wrap: Option<Wrap>,
    pub options: Option<Value>,
    pub schemes: Option<Vec<Value>>,
}

pub struct Stack {
    pub client: Rc<ProjectNameSDK>,
    pub utility: Rc<Utility>,
    pub rootctx: Rc<Context>,
}

impl Stack {
    /// A client as the generated constructor leaves it: the options, the clean
    /// registry, the check of a bare request in front of the transport, and the
    /// features' wrappers over it, in the order given. Its schemes are the
    /// case's, which this SDK need not declare.
    pub fn new(world: &World, case: Case) -> Stack {
        let cookie = format!("origin-probe={}", COOKIE);
        let options = jo(vec![
            ("base", Value::str(&world.api)),
            ("headers", jo(vec![("x-opt", Value::str(OPT)), ("cookie", Value::str(&cookie))])),
            ("auth", jo(vec![("active", Value::Bool(false))])),
        ]);
        merge(&options, &case.options.unwrap_or(Value::Noval));
        let client = ProjectNameSDK::new(at_path(&options)).expect("a client");
        place(&options, "auth.active", Value::Bool(true), true);
        let utility = client.get_utility();
        let transport = case.transport.unwrap_or_else(|| Rc::new(fetcher_util));
        *utility.fetcher.borrow_mut() = bare_guard(transport);

        let set = jo(vec![
            ("name", Value::str("origin")),
            ("scheme", ja(case.schemes.unwrap_or_else(|| vec![hmac_scheme()]))),
        ]);
        let config = RUSTCRATE::make_config();
        setp(&config, "sets", ja(vec![set]));
        if !matches!(getp(&config, "options"), Value::Map(_)) {
            setp(&config, "options", Value::empty_map());
        }
        let auth = jo(vec![("active", Value::Bool(true))]);
        place(&getp(&config, "options"), &path_of("auth"), auth, true);

        let shared = jo(vec![(
            "secrets",
            vfn(move |asked| match asked {
                Value::List(asked) => asked.borrow().get(1).map_or(Value::Noval, held),
                _ => Value::Noval,
            }),
        )]);
        let rootctx = utility.make_context(
            CtxSpec {
                client: Some(client.clone()),
                utility: Some(utility.clone()),
                config: Some(config),
                options: Some(at_path(&options)),
                shared: Some(shared),
                cleancfg: Some(client.get_root_ctx().cleancfg.borrow().clone()),
                ..Default::default()
            },
            None,
        );
        for value in [KEY, HSECRET, &cookie] {
            utility.clean_add(&rootctx, value);
        }
        for (feature, options) in case.features {
            let given = jo(vec![("active", Value::Bool(true))]);
            merge(&given, &options);
            feature.borrow_mut().init(&rootctx, &given);
            client.features.borrow_mut().push(feature);
        }
        if let Some(wrap) = case.wrap {
            let inner = utility.fetcher.borrow().clone();
            *utility.fetcher.borrow_mut() = wrap(inner);
        }
        Stack { client, utility, rootctx }
    }

    pub fn ctx(&self, point: Value) -> Rc<Context> {
        let spec = CtxSpec { point: Some(point), ..Default::default() };
        self.utility.make_context(spec, Some(&self.rootctx))
    }

    /// An API request, as the pipeline hands one to the transport.
    pub fn get(&self, point: Value, url: &str) -> Result<Value, ProjectNameError> {
        let def = jo(vec![("method", Value::str("GET")), ("headers", api_headers())]);
        self.utility.fetch(&self.ctx(point), url, &def)
    }

    /// What the client masks in every call.
    pub fn kept(&self) -> Vec<String> {
        clean_values(&getp(&self.rootctx.cleancfg.borrow(), "values"))
    }

    pub fn signed(&self) -> i64 {
        match getp(&getp(&self.rootctx.shared.borrow(), "hmac"), "signed") {
            Value::Num(signed) => signed as i64,
            _ => 0,
        }
    }
}

// The credential of the scheme that signs, by its option's id.
fn held(id: &Value) -> Value {
    match id.as_str() {
        Some("key.id") => Value::str(KEY),
        Some("key.secret") => Value::str(HSECRET),
        _ => Value::Noval,
    }
}

/// The secrets feature with a chain that holds the signing key, exchanging
/// its refresh token on these statuses.
pub fn refreshing(world: &World, statuses: Vec<i64>) -> (FeatureRef, Value) {
    let statuses = statuses.into_iter().map(|status| Value::Num(status as f64)).collect();
    let exchange = jo(vec![
        ("active", Value::Bool(true)),
        ("url", Value::str(format!("{}/token", world.api))),
        ("statuses", ja(statuses)),
        ("refresh", Value::str(REFRESH)),
    ]);
    let options = vec![("providers", ja(vec![vfn(held)])), ("exchange", exchange)];
    (RUSTCRATE::make_feature("secrets"), jo(options))
}

pub fn feature(name: &str, options: Vec<(&str, Value)>) -> (FeatureRef, Value) {
    (RUSTCRATE::make_feature(name), jo(options))
}

fn merge(options: &Value, more: &Value) {
    if let Value::Map(more) = more {
        for (key, value) in more.borrow().iter() {
            setp(options, key, value.clone());
        }
    }
}

/// What the pipeline gives an API request before the transport.
pub fn api_headers() -> Value {
    jo(vec![
        ("authorization", Value::str(format!("Bearer {}", BEARER))),
        ("x-api-key", Value::str(KEY)),
        ("x-opt", Value::str(OPT)),
        ("cookie", Value::str(format!("origin-probe={}", COOKIE))),
    ])
}

/// A point that declares a server on an origin of its own.
pub fn declaring(server: &str) -> Value {
    let url = Value::str(format!("{}/api/2.0", server));
    jo(vec![("servers", ja(vec![jo(vec![("url", url)])]))])
}

/// An answer that prices itself, from no origin.
pub fn priced() -> Value {
    let headers = jo(vec![
        ("content-type", Value::str("application/json")),
        ("x-cost", Value::str("5")),
    ]);
    fh_response(200, Value::empty_map(), headers)
}

pub fn status_of(answer: &Result<Value, ProjectNameError>) -> i64 {
    match answer.as_ref().map(|answer| getp(answer, "status")) {
        Ok(Value::Num(status)) => status as i64,
        _ => -1,
    }
}
