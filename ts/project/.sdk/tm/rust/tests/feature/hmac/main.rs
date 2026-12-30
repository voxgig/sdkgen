#[path = "../../common/mod.rs"]
mod common;

use std::cell::RefCell;
use std::rc::Rc;

use common::{at_path, credential, place};
use RUSTCRATE::core::helpers::{get_str, getp, ja, jo, json_thunk, setp, vfn};
use RUSTCRATE::core::types::FetcherFn;
use RUSTCRATE::feature::hmac::{crypto, hmac, signing_format};
use RUSTCRATE::utility::jsonparse::json_parse;
use RUSTCRATE::utility::make_options::{digest_refusal, uncarried_digest};
use RUSTCRATE::utility::voxgigstruct::jsonify;
use RUSTCRATE::utility::binary::{BodyPlan, PlanPart, SourceContent};
use RUSTCRATE::{bytes_value, BinarySource, Context, CtxSpec, ProjectNameError, ProjectNameSDK, Value};

// The vendor's published example request, and the same request as a POST.
const APIKEY: &str = "api_0c169931aa624727a6d7202ab1e9d320";
const SECRET: &str = "6bf6b48e1794489598bbef89aab69948";
const NONCE: &str = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67";
const NOW: f64 = 1664932648.0;
const BASE: &str = "https://api.payconex.net";
const PATH: &str = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1";
const GET_HEADER: &str = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", \
    nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", \
    timestamp=\"1664932648\", \
    response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\"";

const POSTED_BODY: &str = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}";
const POSTED_HEADER: &str = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", \
    nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", \
    timestamp=\"1664932648\", \
    response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\"";

// The vendor's format as the generator compiles it.
const VENDOR_FORMAT: &str = "{\"body\":{\"digest\":\"sha256\",\"output\":\"hex\"},\
    \"decode\":\"utf8\",\"digest\":\"sha256\",\"header\":\"authorization\",\
    \"nonce\":{\"bytes\":32,\"output\":\"hex\"},\"output\":\"hex\",\"path\":\"path\",\
    \"sign\":[\"\",\"method\",\" \",\"path\",\"\\n\",\"nonce\",\"\\n\",\"timestamp\",\"\\n\\n\",\"bodyhash\",\"\"],\
    \"time\":\"unix\",\
    \"value\":[\"Hmac id=\\\"\",\"id\",\"\\\", nonce=\\\"\",\"nonce\",\"\\\", timestamp=\\\"\",\"timestamp\",\
    \"\\\", response=\\\"\",\"signature\",\"\\\"\"]}";

fn config() -> Value {
    RUSTCRATE::make_config()
}

fn scheme() -> Value {
    match getp(&config(), "schemes") {
        Value::List(l) => l
            .borrow()
            .iter()
            .find(|s| Some("hmac".to_string()) == get_str(s, "kind"))
            .cloned()
            .unwrap_or(Value::Noval),
        _ => Value::Noval,
    }
}

// The harness has no run-time skip of its own, so a skip is a printed reason.
fn skipped(reason: Option<String>) -> bool {
    match reason {
        Some(why) => {
            println!("SKIP hmac: {}", why);
            true
        }
        None => false,
    }
}

fn no_scheme() -> Option<String> {
    match scheme() {
        Value::Map(_) => None,
        _ => Some("this SDK's API declares no hmac scheme".to_string()),
    }
}

fn no_vendor() -> Option<String> {
    no_scheme().or_else(|| {
        let vendor = json_parse(VENDOR_FORMAT).expect("the vendor format");
        if jsonify(&vendor, None) == jsonify(&getp(&scheme(), "hmac"), None) {
            None
        } else {
            Some("this SDK's hmac scheme does not sign as the vendor example does".to_string())
        }
    })
}

fn without(name: &str) -> Option<String> {
    match getp(&getp(&config(), "feature"), name) {
        Value::Map(_) => None,
        _ => Some(format!("this SDK was generated without the {} feature", name)),
    }
}

fn header() -> String {
    get_str(&getp(&scheme(), "hmac"), "header").unwrap_or_default()
}

#[derive(Clone)]
struct Sent {
    method: String,
    headers: Value,
    body: Option<String>,
}

impl Sent {
    fn header(&self, name: &str) -> Option<String> {
        get_str(&self.headers, name)
    }
}

struct Over {
    feature: Value,
    statuses: Vec<i64>,
    seam: Value,
    test: bool,
    id: String,
    secret: String,
}

impl Default for Over {
    fn default() -> Over {
        Over {
            feature: jo(vec![("hmac", jo(vec![("active", Value::Bool(true))]))]),
            statuses: vec![200],
            seam: jo(vec![("now", Value::Num(NOW)), ("nonce", Value::str(NONCE))]),
            test: true,
            id: APIKEY.to_string(),
            secret: SECRET.to_string(),
        }
    }
}

// A client of the hmac scheme, in test mode unless told otherwise, whose
// transport records what it is sent and answers with the statuses given.
fn client(over: Over) -> (Result<Rc<ProjectNameSDK>, String>, Rc<RefCell<Vec<Sent>>>) {
    let sent: Rc<RefCell<Vec<Sent>>> = Rc::new(RefCell::new(Vec::new()));
    let log = sent.clone();
    let statuses = over.statuses.clone();
    let fetch = vfn(move |arg| {
        let fetchdef = getp(arg, "1");
        log.borrow_mut().push(Sent {
            method: get_str(&fetchdef, "method").unwrap_or_default(),
            headers: getp(&fetchdef, "headers"),
            body: get_str(&fetchdef, "body"),
        });
        let n = log.borrow().len();
        let status = statuses[n.min(statuses.len()) - 1];
        jo(vec![
            ("status", Value::Num(status as f64)),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("json", json_thunk(jo(vec![("id", Value::str("i1"))]))),
        ])
    });
    let system = over.seam.clone();
    let system = if let Value::Map(_) = system { system } else { Value::empty_map() };
    setp(&system, "fetch", fetch);
    let opts = signer(over.test, &over.id, &over.secret, BASE);
    place(&opts, "system", system, false);
    place(&opts, "feature", unmocked(over.feature), false);
    (ProjectNameSDK::new(at_path(&opts)).map_err(|e| e.msg.clone()), sent)
}

// Test mode answers from the mock unless the test feature is switched off,
// as these clients' own transport must answer.
fn unmocked(feature: Value) -> Value {
    if getp(&getp(&config(), "feature"), "test").is_noval() {
        return feature;
    }
    let off = || jo(vec![("active", Value::Bool(false))]);
    match &feature {
        Value::List(items) => {
            let mut items = items.borrow().clone();
            let test = off();
            setp(&test, "name", Value::str("test"));
            items.push(test);
            Value::list(items)
        }
        Value::Map(given) => {
            let out = jo(vec![("test", off())]);
            for (key, val) in given.borrow().iter() {
                setp(&out, key, val.clone());
            }
            out
        }
        _ => feature,
    }
}

// The options of a client of the hmac scheme: its key id and secret at the
// options the scheme binds, and no path around the request's own.
fn signer(test: bool, id: &str, secret: &str, base: &str) -> Value {
    let opts = credential(Value::str(id), Value::str(secret), Some(&scheme()));
    for (path, val) in [
        ("test", jo(vec![("active", Value::Bool(test))])),
        ("base", Value::str(base)),
        ("path", jo(vec![("prefix", Value::str("")), ("suffix", Value::str(""))])),
        ("auth", jo(vec![("scheme", getp(&scheme(), "name"))])),
    ] {
        place(&opts, path, val, false);
    }
    opts
}

// The client signing with the format given in place of its API's.
fn signing_as(sdk: &Rc<ProjectNameSDK>, format: &Value) {
    let held = signing_format(&sdk.get_root_ctx()).unwrap_or(Value::Noval);
    if let Value::Map(m) = format {
        for (k, v) in m.borrow().iter() {
            setp(&held, k, v.clone());
        }
    }
}

fn vendor_format() -> Value {
    json_parse(VENDOR_FORMAT).expect("the vendor format")
}

// What the vendor's format signs for a request the transport received, keyed
// by the secret given; the nonce it was signed with.
fn verify(method: &str, path: &str, authorization: &str, body: impl AsRef<[u8]>, secret: &str) -> String {
    let field = |name: &str| {
        let from = authorization.find(&format!("{}=\"", name)).expect(name) + name.len() + 2;
        authorization[from..from + authorization[from..].find('"').expect(name)].to_string()
    };
    let (nonce, timestamp) = (field("nonce"), field("timestamp"));
    let signed = format!("{} {}\n{}\n{}\n\n{}", method, path, nonce, timestamp,
        crypto::hex(&crypto::sha256(body.as_ref())));
    assert_eq!(field("response"), crypto::hex(&hmac(secret.as_bytes(), signed.as_bytes())));
    nonce
}

// A local listener answering every request 200, which keeps each one's
// method, path, authorization and body.
fn listen() -> (String, std::sync::Arc<std::sync::Mutex<Vec<(String, String, String, Vec<u8>)>>>) {
    use std::io::{BufRead, BufReader, Read, Write};
    use std::sync::{Arc, Mutex};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let base = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let log = seen.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let mut reader = BufReader::new(stream.try_clone().expect("a connection"));
            let mut line = String::new();
            let _ = reader.read_line(&mut line);
            let mut words = line.split(' ');
            let (method, path) = (words.next().unwrap_or("").to_string(), words.next().unwrap_or("").to_string());
            let (mut authorization, mut length) = (String::new(), 0);
            loop {
                let mut head = String::new();
                if 0 == reader.read_line(&mut head).unwrap_or(0) || head.trim().is_empty() {
                    break;
                }
                if let Some((k, v)) = head.split_once(':') {
                    if k.eq_ignore_ascii_case("authorization") {
                        authorization = v.trim().to_string();
                    } else if k.eq_ignore_ascii_case("content-length") {
                        length = v.trim().parse().unwrap_or(0);
                    }
                }
            }
            let mut body = vec![0u8; length];
            let _ = reader.read_exact(&mut body);
            log.lock().unwrap().push((method, path, authorization, body));
            let mut out = stream;
            let _ = out.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\
                Content-Length: 11\r\nConnection: close\r\n\r\n{\"id\":\"i1\"}");
        }
    });
    (base, seen)
}

fn direct(sdk: &Rc<ProjectNameSDK>, method: &str, body: Option<&str>, headers: Value) -> Value {
    let args = jo(vec![("method", Value::str(method)), ("path", Value::str(PATH))]);
    if let Some(body) = body {
        setp(&args, "body", Value::str(body));
    }
    if let Value::Map(_) = headers {
        setp(&args, "headers", headers);
    }
    sdk.direct(args).expect("direct")
}

fn ok(res: &Value) -> bool {
    matches!(getp(res, "ok"), Value::Bool(true))
}

fn record(sdk: &Rc<ProjectNameSDK>) -> (i64, i64) {
    let rec = getp(&sdk.get_root_ctx().shared.borrow(), "hmac");
    let n = |k: &str| match getp(&rec, k) {
        Value::Num(n) => n as i64,
        _ => -1,
    };
    (n("signed"), n("refused"))
}

fn retry() -> Value {
    jo(vec![
        ("active", Value::Bool(true)),
        ("delay", jo(vec![("min", Value::Num(1.0)), ("max", Value::Num(1.0))])),
        ("jitter", Value::Bool(false)),
    ])
}

fn active() -> Value {
    jo(vec![("active", Value::Bool(true))])
}

#[test]
fn a_get_is_signed_as_the_vendor_example_is() {
    if skipped(no_vendor()) {
        return;
    }
    let (sdk, sent) = client(Over::default());
    let sdk = sdk.unwrap();
    let res = direct(&sdk, "GET", None, Value::Noval);
    assert!(ok(&res), "{}", jsonify(&res, None));
    assert_eq!(sent.borrow()[0].header("authorization").as_deref(), Some(GET_HEADER));
    assert_eq!(record(&sdk), (1, 0));
}

#[test]
fn a_post_hashes_its_body_exactly_as_sent() {
    if skipped(no_vendor()) {
        return;
    }
    let (sdk, sent) = client(Over::default());
    let res = direct(&sdk.unwrap(), "POST", Some(POSTED_BODY), Value::Noval);
    assert!(ok(&res), "{}", jsonify(&res, None));
    assert_eq!(sent.borrow()[0].method, "POST");
    assert_eq!(sent.borrow()[0].body.as_deref(), Some(POSTED_BODY));
    assert_eq!(sent.borrow()[0].header("authorization").as_deref(), Some(POSTED_HEADER));

    for (body, text) in [(Value::Num(42.0), "42"), (Value::Num(2.5), "2.5"), (Value::Bool(true), "true"),
        (Value::Bool(false), "false")] {
        let (sdk, sent) = client(Over::default());
        let args = jo(vec![("method", Value::str("POST")), ("path", Value::str(PATH)), ("body", body)]);
        let res = sdk.unwrap().direct(args).expect("direct");
        assert!(ok(&res), "{}", jsonify(&res, None));
        assert_eq!(sent.borrow()[0].body.as_deref(), Some(text));
        let authorization = sent.borrow()[0].header("authorization").unwrap_or_default();
        verify("POST", PATH, &authorization, text, SECRET);
    }

    // A body that is no text in the definition is hashed as it is sent: byte
    // values as those bytes, and any other value as its JSON.
    let (base, seen) = listen();
    let opts = signer(false, APIKEY, SECRET, &base);
    place(&opts, "feature", jo(vec![("hmac", active())]), false);
    let sdk = ProjectNameSDK::new(at_path(&opts)).map_err(|e| e.msg.clone()).unwrap();
    signing_as(&sdk, &vendor_format());
    let bytes = vec![0u8, 0xFF, b'\r', b'\n'];
    for (body, arrives) in [
        (bytes_value(&bytes), bytes.clone()),
        (Value::list(vec![Value::Num(1.0), Value::Num(256.0)]), b"[1,256]".to_vec()),
        (Value::Num(42.0), b"42".to_vec()),
        (jo(vec![("a", Value::Bool(true))]), b"{\"a\":true}".to_vec()),
    ] {
        let ctx = sdk.get_utility().make_context(
            CtxSpec { point: Some(Value::empty_map()), ..Default::default() },
            Some(&sdk.get_root_ctx()),
        );
        let fetchdef = jo(vec![("method", Value::str("POST")), ("headers", Value::empty_map()), ("body", body)]);
        sdk.get_utility().fetch(&ctx, &format!("{}{}", base, PATH), &fetchdef).expect("the listener answers");
        let (method, path, authorization, got) = seen.lock().unwrap().pop().expect("a request arrived");
        assert_eq!(got, arrives);
        verify(&method, &path, &authorization, &got, SECRET);
    }
    assert_eq!(record(&sdk), (4, 0));
}

// SHA-512 is not carried: the client refuses a scheme that needs it instead.
#[test]
fn the_signing_primitive_meets_rfc_4231_test_case_2() {
    let mac = hmac(b"Jefe", b"what do ya want for nothing?");
    let hex: String = mac.iter().map(|b| format!("{:02x}", b)).collect();
    assert_eq!(hex, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
}

#[test]
fn a_scheme_signing_with_a_digest_this_sdk_lacks_is_refused_naming_it() {
    let scheme = jo(vec![
        ("name", Value::str("hmac")),
        ("hmac", jo(vec![
            ("digest", Value::str("sha256")),
            ("body", jo(vec![("digest", Value::str("sha512"))])),
        ])),
    ]);
    assert_eq!(uncarried_digest(&scheme).as_deref(), Some("sha512"));
    let why = digest_refusal("SDK", "hmac", "sha512");
    assert!(why.contains("'hmac' signs with sha512"), "{}", why);
    setp(&getp(&scheme, "hmac"), "body", jo(vec![("digest", Value::str("sha256"))]));
    assert_eq!(uncarried_digest(&scheme), None);
}

#[test]
fn an_untyped_body_is_signed_with_the_type_it_is_sent_with() {
    if skipped(no_scheme()) {
        return;
    }
    let (sdk, sent) = client(Over::default());
    let sdk = sdk.unwrap();
    let format = vendor_format();
    setp(&format, "sign", ja(["", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n",
        "timestamp", ""].iter().map(|p| Value::str(*p)).collect()));
    signing_as(&sdk, &format);
    // The request reaches the signer untyped, whatever this SDK's default headers say.
    let util = sdk.get_root_ctx().util();
    let signing: FetcherFn = util.fetcher.borrow().clone();
    *util.fetcher.borrow_mut() = Rc::new(move |ctx, url, def| {
        let untyped = Value::empty_map();
        if let Value::Map(m) = def {
            for (k, v) in m.borrow().iter() {
                setp(&untyped, k, v.clone());
            }
        }
        let headers = Value::empty_map();
        if let Value::Map(m) = getp(def, "headers") {
            for (k, v) in m.borrow().iter().filter(|(k, _)| !k.eq_ignore_ascii_case("content-type")) {
                setp(&headers, k, v.clone());
            }
        }
        setp(&untyped, "headers", headers);
        signing(ctx, url, &untyped)
    });
    let res = direct(&sdk, "POST", Some(POSTED_BODY), Value::Noval);
    assert!(ok(&res), "{}", jsonify(&res, None));
    // ureq's send_bytes adds no type of its own, so none is signed or sent.
    let sent = sent.borrow();
    assert_eq!(sent[0].header("content-type"), None);
    let signed = format!("POST {}\n\n{}\n{}", PATH, NONCE, NOW as i64);
    let expected = format!("response=\"{}\"", crypto::hex(&hmac(SECRET.as_bytes(), signed.as_bytes())));
    assert!(sent[0].header("authorization").unwrap_or_default().contains(&expected));
}

#[test]
fn a_hex_key_signs_as_the_bytes_it_spells() {
    if skipped(no_scheme()) {
        return;
    }
    let mut headers = Vec::new();
    for (secret, decode) in [("Jefe", "utf8"), ("4a656665", "hex")] {
        let (sdk, sent) = client(Over { secret: secret.to_string(), ..Over::default() });
        let sdk = sdk.unwrap();
        let format = vendor_format();
        setp(&format, "decode", Value::str(decode));
        signing_as(&sdk, &format);
        let res = direct(&sdk, "GET", None, Value::Noval);
        assert!(ok(&res), "{}", jsonify(&res, None));
        assert_eq!(record(&sdk), (1, 0), "{}", decode);
        let authorization = sent.borrow()[0].header("authorization").unwrap_or_default();
        verify("GET", PATH, &authorization, "", "Jefe");
        headers.push(authorization);
    }
    assert_eq!(headers[0], headers[1]);
}

#[test]
fn a_redirect_on_the_same_origin_is_signed_afresh_for_its_own_path() {
    use std::io::{Read, Write};
    use std::sync::{Arc, Mutex};
    if skipped(no_scheme()) {
        return;
    }
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let port = listener.local_addr().unwrap().port();
    let seen: Arc<Mutex<Vec<(String, String, String)>>> = Arc::new(Mutex::new(Vec::new()));
    let log = seen.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().take(2) {
            let mut stream = stream.expect("a connection");
            let mut raw = Vec::new();
            let mut buf = [0u8; 4096];
            while !raw.windows(4).any(|w| w == b"\r\n\r\n") {
                let n = stream.read(&mut buf).unwrap_or(0);
                if 0 == n {
                    break;
                }
                raw.extend_from_slice(&buf[..n]);
            }
            let head = String::from_utf8_lossy(&raw).to_string();
            let mut line = head.lines().next().unwrap_or("").split(' ');
            let (method, path) = (line.next().unwrap_or("").to_string(), line.next().unwrap_or("").to_string());
            let authorization = head.lines()
                .find_map(|l| l.split_once(':').filter(|(k, _)| k.eq_ignore_ascii_case("authorization")))
                .map(|(_, v)| v.trim().to_string())
                .unwrap_or_default();
            let reply = if "/first" == path {
                "HTTP/1.1 307 Temporary Redirect\r\nLocation: /second\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    .to_string()
            } else {
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"id\":\"i1\"}"
                    .to_string()
            };
            log.lock().unwrap().push((method, path, authorization));
            let _ = stream.write_all(reply.as_bytes());
        }
    });

    let opts = signer(false, APIKEY, SECRET, &format!("http://127.0.0.1:{}", port));
    place(&opts, "feature", jo(vec![("hmac", active())]), false);
    let sdk = ProjectNameSDK::new(at_path(&opts)).map_err(|e| e.msg.clone()).unwrap();
    signing_as(&sdk, &vendor_format());
    let res = sdk.direct(jo(vec![("method", Value::str("GET")), ("path", Value::str("/first"))]))
        .expect("direct");
    assert!(ok(&res), "{}", jsonify(&res, None));
    let seen = seen.lock().unwrap().clone();
    assert_eq!(seen.iter().map(|s| s.1.as_str()).collect::<Vec<_>>(), vec!["/first", "/second"]);
    let nonces: Vec<String> = seen.iter().map(|(m, p, a)| verify(m, p, a, "", SECRET)).collect();
    assert_ne!(nonces[0], nonces[1]);
    assert_eq!(record(&sdk), (2, 0));
}

#[test]
fn a_redirect_chain_that_has_left_its_first_origin_is_never_signed_again() {
    use std::io::{Read, Write};
    use std::sync::{Arc, Mutex};
    if skipped(no_scheme()) {
        return;
    }
    let home = std::net::TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let away = std::net::TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let (home_port, away_port) = (home.local_addr().unwrap().port(), away.local_addr().unwrap().port());
    let seen: Arc<Mutex<Vec<(&'static str, String, String, Option<String>)>>> = Arc::new(Mutex::new(Vec::new()));
    for (origin, listener) in [("home", home), ("away", away)] {
        let log = seen.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming().take(2) {
                let mut stream = stream.expect("a connection");
                let mut raw = Vec::new();
                let mut buf = [0u8; 4096];
                while !raw.windows(4).any(|w| w == b"\r\n\r\n") {
                    let n = stream.read(&mut buf).unwrap_or(0);
                    if 0 == n {
                        break;
                    }
                    raw.extend_from_slice(&buf[..n]);
                }
                let head = String::from_utf8_lossy(&raw).to_string();
                let mut line = head.lines().next().unwrap_or("").split(' ');
                let (method, path) = (line.next().unwrap_or("").to_string(), line.next().unwrap_or("").to_string());
                let authorization = head.lines()
                    .find_map(|l| l.split_once(':').filter(|(k, _)| k.eq_ignore_ascii_case("authorization")))
                    .map(|(_, v)| v.trim().to_string());
                let moved = |location: String| format!(
                    "HTTP/1.1 307 Temporary Redirect\r\nLocation: {}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                    location);
                let reply = match path.as_str() {
                    "/first" => moved(format!("http://127.0.0.1:{}/second", away_port)),
                    "/second" => moved("/third".to_string()),
                    "/third" => moved(format!("http://127.0.0.1:{}/fourth", home_port)),
                    _ => "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"id\":\"i1\"}"
                        .to_string(),
                };
                log.lock().unwrap().push((origin, method, path, authorization));
                let _ = stream.write_all(reply.as_bytes());
            }
        });
    }

    let opts = signer(false, APIKEY, SECRET, &format!("http://127.0.0.1:{}", home_port));
    place(&opts, "feature", jo(vec![("hmac", active())]), false);
    let sdk = ProjectNameSDK::new(at_path(&opts)).map_err(|e| e.msg.clone()).unwrap();
    signing_as(&sdk, &vendor_format());
    let res = sdk.direct(jo(vec![("method", Value::str("GET")), ("path", Value::str("/first"))]))
        .expect("direct");
    assert!(ok(&res), "{}", jsonify(&res, None));
    let seen = seen.lock().unwrap().clone();
    assert_eq!(
        seen.iter().map(|s| (s.0, s.2.as_str())).collect::<Vec<_>>(),
        vec![("home", "/first"), ("away", "/second"), ("away", "/third"), ("home", "/fourth")],
    );
    verify(&seen[0].1, &seen[0].2, seen[0].3.as_deref().expect("the first request is signed"), "", SECRET);
    for (origin, _, path, authorization) in &seen[1..] {
        assert_eq!(authorization.as_deref(), None, "{} {} carries a signature", origin, path);
    }
    assert_eq!(record(&sdk), (1, 0));
}

#[test]
fn a_retry_is_signed_afresh_wherever_hmac_is_activated() {
    if skipped(no_scheme().or_else(|| without("retry"))) {
        return;
    }
    for feature in [
        ja(vec![
            jo(vec![("name", Value::str("hmac")), ("active", Value::Bool(true))]),
            { let r = retry(); setp(&r, "name", Value::str("retry")); r },
        ]),
        ja(vec![
            { let r = retry(); setp(&r, "name", Value::str("retry")); r },
            jo(vec![("name", Value::str("hmac")), ("active", Value::Bool(true))]),
        ]),
        jo(vec![("hmac", active()), ("retry", retry())]),
    ] {
        let (sdk, sent) = client(Over {
            feature,
            statuses: vec![503, 200],
            seam: jo(vec![("now", Value::Num(NOW))]),
            ..Over::default()
        });
        let sdk = sdk.unwrap();
        let res = direct(&sdk, "GET", None, Value::Noval);
        assert!(ok(&res), "{}", jsonify(&res, None));
        let sent = sent.borrow();
        assert_eq!(sent.len(), 2);
        assert_ne!(sent[0].header(&header()), sent[1].header(&header()), "one signature per attempt");
        assert_eq!(record(&sdk), (2, 0));
    }
}

#[test]
fn a_response_served_from_the_cache_is_never_signed() {
    if skipped(no_scheme().or_else(|| without("cache"))) {
        return;
    }
    let (sdk, sent) = client(Over {
        feature: jo(vec![
            ("cache", jo(vec![("active", Value::Bool(true)), ("ttl", Value::Num(10000.0))])),
            ("hmac", active()),
        ]),
        ..Over::default()
    });
    let sdk = sdk.unwrap();
    direct(&sdk, "GET", None, Value::Noval);
    direct(&sdk, "GET", None, Value::Noval);
    assert_eq!(sent.borrow().len(), 1);
    assert_eq!(record(&sdk), (1, 0));
}

// direct() carries no stream, so the body it can show unhashable is a
// multipart one; a streamed body reaches the fetcher as the context's plan.
#[test]
fn a_multipart_body_is_refused_naming_it_before_it_is_sent() {
    if skipped(no_scheme()) {
        return;
    }
    let sign = jsonify(&getp(&getp(&scheme(), "hmac"), "sign"), None);
    let value = jsonify(&getp(&getp(&scheme(), "hmac"), "value"), None);
    if !sign.contains("\"bodyhash\"") && !value.contains("\"bodyhash\"") {
        println!("SKIP hmac: this SDK's hmac scheme does not hash the body");
        return;
    }
    let (sdk, sent) = client(Over::default());
    let sdk = sdk.unwrap();
    let res = direct(&sdk, "POST", Some("--x--"),
        jo(vec![("content-type", Value::str("multipart/form-data; boundary=x"))]));
    assert!(!ok(&res));
    let err = get_str(&res, "err").unwrap_or_default();
    assert!(err.contains("a multipart body"), "{}", err);
    assert_eq!(sent.borrow().len(), 0);
    assert_eq!(record(&sdk), (0, 1));

    let opened = Rc::new(RefCell::new(0));
    let src = BinarySource::from_content(Rc::new(Unread(opened.clone())), None, None);
    let plan = Rc::new(BodyPlan::new(vec![PlanPart::Source(src)], None));
    let ctx = sdk.get_utility().make_context(
        CtxSpec { point: Some(Value::empty_map()), ..Default::default() },
        Some(&sdk.get_root_ctx()),
    );
    *ctx.plan.borrow_mut() = Some(plan.clone());
    let fetchdef = jo(vec![
        ("method", Value::str("PUT")),
        ("headers", Value::empty_map()),
        ("body", plan.to_value()),
    ]);
    let err = sdk.get_utility().fetch(&ctx, &format!("{}{}", BASE, PATH), &fetchdef).err().expect("refused");
    assert_eq!(err.code, "hmac_body");
    assert!(err.msg.contains("a stream body"), "{}", err.msg);
    assert_eq!(sent.borrow().len(), 0);
    assert_eq!(*opened.borrow(), 0);
    assert_eq!(record(&sdk), (0, 2));
}

struct Unread(Rc<RefCell<usize>>);

impl SourceContent for Unread {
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
        *self.0.borrow_mut() += 1;
        Ok(Box::new(std::io::Cursor::new(b"file".to_vec())))
    }
}

#[test]
fn the_time_and_nonce_options_are_read_in_test_mode_only() {
    if skipped(no_scheme()) {
        return;
    }
    let (first, fsent) = client(Over::default());
    let (second, ssent) = client(Over::default());
    direct(&first.unwrap(), "GET", None, Value::Noval);
    direct(&second.unwrap(), "GET", None, Value::Noval);
    let h = header();
    assert_eq!(fsent.borrow()[0].header(&h), ssent.borrow()[0].header(&h));

    let (live, lsent) = client(Over { test: false, ..Over::default() });
    direct(&live.unwrap(), "GET", None, Value::Noval);
    let signed = lsent.borrow()[0].header(&h).unwrap_or_default();
    assert_ne!(Some(signed.clone()), fsent.borrow()[0].header(&h));
    assert!(!signed.contains(NONCE));
}

#[test]
fn a_test_client_without_its_credentials_is_sent_unsigned() {
    if skipped(no_scheme()) {
        return;
    }
    let (sdk, sent) = client(Over { id: String::new(), secret: String::new(), ..Over::default() });
    let sdk = sdk.unwrap();
    assert!(ok(&direct(&sdk, "GET", None, Value::Noval)));
    assert_eq!(sent.borrow()[0].header(&header()), None);
    assert_eq!(record(&sdk), (0, 0));
}

// Whether the project requires the credential of the set the scheme is sent alone in.
fn required() -> bool {
    let name = get_str(&scheme(), "name");
    let alone = |set: &Value| match getp(set, "scheme") {
        Value::List(held) => 1 == held.borrow().len() && get_str(&held.borrow()[0], "name") == name,
        _ => false,
    };
    match getp(&config(), "sets") {
        Value::List(sets) => sets
            .borrow()
            .iter()
            .find(|set| alone(set))
            .is_some_and(|set| matches!(getp(set, "credential"), Value::List(ids) if !ids.borrow().is_empty())),
        _ => false,
    }
}

// Switched off by name: an empty map keeps a model default that turns it on.
// Where the project requires the credential the client is refused; else it
// sends the request unsigned, and the refusal names the feature.
#[test]
fn a_live_client_of_the_scheme_without_the_feature_is_refused_only_where_its_credential_is_required() {
    if skipped(no_scheme()) {
        return;
    }
    let off = || jo(vec![("hmac", jo(vec![("active", Value::Bool(false))]))]);
    if required() {
        let (sdk, _) = client(Over { test: false, feature: off(), ..Over::default() });
        let err = sdk.err().expect("refused");
        assert!(err.contains("signs every request"), "{}", err);
        return;
    }
    let (sdk, sent) = client(Over { test: false, feature: off(), statuses: vec![401], ..Over::default() });
    let sdk = sdk.unwrap_or_else(|err| panic!("no client: {}", err));
    let utility = sdk.get_utility();
    let point = jo(vec![
        ("parts", ja(vec![])),
        ("args", jo(vec![("params", ja(vec![]))])),
        ("params", ja(vec![])),
        ("alias", jo(vec![])),
        ("transform", jo(vec![])),
    ]);
    let ctx = utility.make_context(
        CtxSpec { opname: Some("list".to_string()), point: Some(point), ..Default::default() },
        Some(&sdk.get_root_ctx()),
    );
    utility.make_spec(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    utility.make_request(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    utility.make_response(&ctx).unwrap_or_else(|err| panic!("{}", err.msg));
    assert_eq!(sent.borrow().len(), 1);
    assert_eq!(sent.borrow()[0].header(&header()), None);
    let result = ctx.result.borrow().clone().expect("a result");
    let result = result.borrow();
    assert_eq!(result.status, 401);
    let said = result.err.as_ref().map(|err| err.msg.clone()).unwrap_or_default();
    assert!(said.ends_with(": the hmac feature is not active"), "{}", said);
    println!("hmac: a client without the feature constructed and its 401 named the feature");
}

#[test]
fn neither_a_credential_nor_a_signature_reaches_a_diagnostic() {
    if skipped(no_scheme()) {
        return;
    }
    let canary = ["CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4"];
    let (sdk, sent) = client(Over {
        id: canary[0].to_string(),
        secret: canary[1].to_string(),
        statuses: vec![200, 401, 200, 401],
        ..Over::default()
    });
    let sdk = sdk.unwrap();
    let mut results = Vec::new();
    for body in [None, Some(POSTED_BODY), None, Some(POSTED_BODY)] {
        results.push(direct(&sdk, if body.is_none() { "GET" } else { "POST" }, body, Value::Noval));
    }
    let sent = sent.borrow();
    assert!(!sent.is_empty() && sent.iter().all(|s| s.header(&header()).is_some()));
    let swept = jsonify(&Value::list(results), None)
        + &jsonify(&sdk.get_root_ctx().shared.borrow(), None);
    let b64 = |v: &str| RUSTCRATE::utility::clean::base64_encode(v.as_bytes());
    let mut forms: Vec<String> = canary.iter().flat_map(|v| [v.to_string(), b64(v)]).collect();
    forms.extend(sent.iter().filter_map(|s| s.header(&header())));
    for value in forms {
        assert!(!swept.contains(&value), "emitted: {}", value);
    }
}
