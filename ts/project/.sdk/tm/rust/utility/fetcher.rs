use std::collections::HashMap;
use std::rc::Rc;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{call_vfn, get_str, getp, ja, jo, json_thunk, setp};
use crate::core::response::header_value;
use crate::core::types::OutVal;
use crate::utility::binary::{aborted, io_error, BodyPlan};
use crate::utility::option::{entry, feature_option, option, path};
use crate::utility::origin::{
    api_origin, bare_calls, bare_checked, bared_calls, is_bare, link_of, mark_bare, trust_holds,
};
use crate::utility::prepare_headers::header_text;
use crate::utility::transfer::{call_cancelled, next_hop, redirect_refused, transfer_of, Hop, HopAsk};
use crate::utility::voxgigstruct::Value;

// One agent per `proxy` annotation (set by the proxy feature), TLS trust
// and a transfer's limits: ureq pools keep-alive connections per agent, and
// cloning shares the pool. None follows a redirect: ureq offers no hook on a
// hop, so the hops are made in default_http_fetch.
fn agent_for(
    fetchdef: &Value,
    trust: Option<&TlsTrust>,
    limits: Option<(u64, u64)>,
) -> Result<ureq::Agent, ProjectNameError> {
    let proxy = get_str(fetchdef, "proxy").filter(|p| !p.is_empty());

    type Key = (Option<String>, Option<(Option<Vec<u8>>, String)>, Option<(u64, u64)>);
    static AGENTS: OnceLock<Mutex<HashMap<Key, ureq::Agent>>> = OnceLock::new();
    let mut agents = AGENTS
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let key = (proxy.clone(), trust.map(|t| (t.pin.clone(), t.ca.clone())), limits);
    if let Some(agent) = agents.get(&key) {
        return Ok(agent.clone());
    }
    let mut builder = ureq::AgentBuilder::new().redirects(0);
    if let Some(p) = proxy.as_deref().and_then(|p| ureq::Proxy::new(p).ok()) {
        builder = builder.proxy(p);
    }
    if let Some(trust) = trust {
        builder = builder.tls_config(tls_config(trust)?);
    }
    // ureq sees the connection, so connect is the real connect phase and
    // idle bounds each read and write from there on.
    if let Some((connect, idle)) = limits {
        if 0 < connect {
            builder = builder.timeout_connect(std::time::Duration::from_millis(connect));
        }
        if 0 < idle {
            builder = builder
                .timeout_read(std::time::Duration::from_millis(idle))
                .timeout_write(std::time::Duration::from_millis(idle));
        }
    }
    let agent = builder.build();
    agents.insert(key, agent.clone());
    Ok(agent)
}

// The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
// the authority. Empty is unset; None for neither.
struct TlsTrust {
    pin: Option<Vec<u8>>,
    ca: String,
}

fn tls_trust(ctx: &Context) -> Result<Option<TlsTrust>, ProjectNameError> {
    let text = |id: &str| match option(ctx, entry(id)) {
        Value::Str(s) => s.trim().to_string(),
        _ => String::new(),
    };
    let fingerprint = text("tls.fingerprint");
    let ca = text("tls.ca");
    if fingerprint.is_empty() && ca.is_empty() {
        return Ok(None);
    }
    let lower = fingerprint.to_lowercase();
    let hex: String = lower.strip_prefix("sha256:").unwrap_or(&lower).replace(':', "");
    let pin = if fingerprint.is_empty() {
        None
    } else if hex.len() == 64 && hex.chars().all(|c| c.is_ascii_hexdigit()) {
        Some((0..32).map(|i| u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).unwrap_or(0)).collect())
    } else {
        return Err(ProjectNameError::new(
            "fetch_tls",
            &format!("{} is not a SHA-256 fingerprint of 64 hex digits", path("tls.fingerprint")),
        ));
    };
    Ok(Some(TlsTrust { pin, ca }))
}

// Verification is replaced, never dropped: a pinned certificate stands
// in place of the trust store, and its name is still checked; webpki
// anchors no chain at a leaf, so its dates are not. A ca is the only
// authority; webpki refuses one that is the server's own self-signed
// certificate, which is then trusted as itself, as under a pin.
#[derive(Debug)]
struct PinnedVerifier {
    pin: Option<Vec<u8>>,
    authority: Option<Arc<rustls::client::WebPkiServerVerifier>>,
    anchors: Vec<Vec<u8>>,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

fn sha256(data: &[u8]) -> Vec<u8> {
    rustls::crypto::ring::cipher_suite::TLS13_AES_128_GCM_SHA256
        .tls13()
        .map(|suite| suite.common.hash_provider.hash(data).as_ref().to_vec())
        .unwrap_or_default()
}

impl ServerCertVerifier for PinnedVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        let mut named = false;
        if let Some(authority) = &self.authority {
            let verified = authority.verify_server_cert(end_entity, intermediates, server_name, ocsp, now);
            named = verified.is_ok();
            if !named && !self.anchors.iter().any(|a| a.as_slice() == end_entity.as_ref()) {
                verified?;
            }
        }
        if let Some(pin) = &self.pin {
            if sha256(end_entity.as_ref()) != *pin {
                return Err(rustls::Error::General(format!(
                    "the server's certificate is not the one {} names",
                    path("tls.fingerprint")
                )));
            }
        }
        if !named {
            let parsed = rustls::server::ParsedCertificate::try_from(end_entity)?;
            rustls::client::verify_server_name(&parsed, server_name)?;
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }
}

fn tls_config(trust: &TlsTrust) -> Result<Arc<rustls::ClientConfig>, ProjectNameError> {
    let fail = |e: String| ProjectNameError::new("fetch_tls", &format!("tls: {}", e));
    // ring is the provider ureq uses; the one rustls prefers to it needs a C compiler.
    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let mut anchors = Vec::new();
    let authority = if trust.ca.is_empty() {
        None
    } else {
        let mut roots = rustls::RootCertStore::empty();
        for cert in CertificateDer::pem_slice_iter(trust.ca.as_bytes()) {
            let cert = cert.map_err(|e| fail(format!("{:?}", e)))?;
            anchors.push(cert.as_ref().to_vec());
            roots.add(cert).map_err(|e| fail(e.to_string()))?;
        }
        Some(
            rustls::client::WebPkiServerVerifier::builder_with_provider(Arc::new(roots), provider.clone())
                .build()
                .map_err(|e| fail(e.to_string()))?,
        )
    };
    let verifier = PinnedVerifier { pin: trust.pin.clone(), authority, anchors, provider: provider.clone() };
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| fail(e.to_string()))?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    Ok(Arc::new(config))
}

// A send that lapsed: the connect phase, or a read or write within idle.
fn lapse_of(ctx: &Context, err: &ureq::Error, limits: Option<(u64, u64)>) -> Option<ProjectNameError> {
    let (connect, idle) = limits?;
    let transport = match err {
        ureq::Error::Transport(t) => t,
        _ => return None,
    };
    let mut source = std::error::Error::source(transport);
    let mut timed = false;
    while let Some(e) = source {
        if let Some(io) = e.downcast_ref::<std::io::Error>() {
            timed = timed || crate::utility::transfer::lapsed(io);
        }
        source = e.source();
    }
    if !timed {
        return None;
    }
    Some(if ureq::ErrorKind::ConnectionFailed == transport.kind() {
        crate::utility::transfer::timeout_error(ctx, "connect", connect)
    } else {
        crate::utility::transfer::timeout_error(ctx, "idle", idle)
    })
}

const GETONLY_ENV: &str = "VOXGIG_GETONLY_GUARD";

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
pub(crate) fn getonly_refusal(fullurl: &str, method: &str) -> Option<ProjectNameError> {
    let method = method.to_uppercase();
    if std::env::var(GETONLY_ENV).ok().as_deref() != Some("TRUE") || method == "GET" {
        return None;
    }
    let rest = match fullurl.find("://") {
        Some(i) => {
            let auth = &fullurl[i + 3..];
            &auth[auth.find(|c| matches!(c, '/' | '?' | '#')).unwrap_or(auth.len())..]
        }
        None => fullurl,
    };
    let path = &rest[..rest.find(|c| matches!(c, '?' | '#')).unwrap_or(rest.len())];
    let path = if path.is_empty() { "/" } else { path };
    Some(ProjectNameError::new(
        "fetch_getonly_block",
        &format!("[GET-ONLY GUARD] blocked {} {}", method, path),
    ))
}

const REDIRECT_MAX: usize = 5;
const CREDENTIAL_HEADERS: [&str; 3] = ["authorization", "cookie", "proxy-authorization"];

// What another origin is not sent: the names every client drops, and
// whatever the SDK holds as a secret, by its name or by its value.
fn is_credential(ctx: &Rc<Context>, name: &str, value: &str) -> bool {
    CREDENTIAL_HEADERS.iter().any(|known| name.eq_ignore_ascii_case(known))
        || crate::utility::clean::clean_secret(ctx, name, value)
}

// A credential crosses origins only between two of the API's own.
fn leaves_api(ctx: &Rc<Context>, url: &str, next: &str) -> bool {
    let link = link_of(ctx);
    !(api_origin(ctx, url, &link) && api_origin(ctx, next, &link))
}

// The method a hop is made with, by ureq's own rule. After a 301, 302 or
// 303: a GET, unless the request was a GET or HEAD. After a 307 or 308: the
// same method, and only one that sends no body is followed.
fn redirect_method(status: u16, method: &str) -> Option<String> {
    let among = |names: &[&str]| names.iter().any(|name| method.eq_ignore_ascii_case(name));
    match status {
        301 | 302 | 303 if among(&["GET", "HEAD"]) => Some(method.to_string()),
        301 | 302 | 303 => Some("GET".to_string()),
        307 | 308 if among(&["GET", "HEAD", "OPTIONS", "TRACE"]) => Some(method.to_string()),
        _ => None,
    }
}

// Where a Location leads from the URL that answered with it, and whether
// that is another origin.
fn redirect_target(agent: &ureq::Agent, url: &str, location: &str) -> Option<(String, bool)> {
    let from = agent.request("GET", url).request_url().ok()?;
    let to = from.as_url().join(location).ok()?;
    let cross = to.origin() != from.as_url().origin();
    Some((to.to_string(), cross))
}

// The hop as a fetch definition, signed by the client's signer where a
// signing feature installed one, and the headers it is then sent with.
fn sign_hop(
    ctx: &Rc<Context>,
    fetchdef: &Value,
    with_body: bool,
    next: &str,
    method: &str,
    headers: Vec<(String, String)>,
) -> Result<Vec<(String, String)>, ProjectNameError> {
    let signer = ctx.client().and_then(|c| c.signer.borrow().clone());
    let Some(signer) = signer else {
        return Ok(headers);
    };
    let nextdef = Value::empty_map();
    if let Value::Map(m) = fetchdef {
        for (k, v) in m.borrow().iter().filter(|(k, _)| with_body || "body" != k.as_str()) {
            setp(&nextdef, k, v.clone());
        }
    }
    let sent = Value::empty_map();
    for (name, value) in &headers {
        setp(&sent, name, Value::str(value));
    }
    setp(&nextdef, "method", Value::str(method));
    setp(&nextdef, "headers", sent);
    Ok(match getp(&signer(ctx, next, &nextdef)?, "headers") {
        Value::Map(m) => m.borrow().iter().filter_map(|(k, v)| match v {
            Value::Str(s) => Some((k.clone(), s.clone())),
            _ => None,
        }).collect(),
        _ => headers,
    })
}


// A file held in memory goes as it is read, so that the call's signal ends it
// on its way.
struct Pieces<'a> {
    ctx: &'a Context,
    left: &'a [u8],
}

impl std::io::Read for Pieces<'_> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if call_cancelled(self.ctx) {
            return Err(io_error(aborted()));
        }
        self.left.read(buf)
    }
}

fn send_pieces(ctx: &Context, req: ureq::Request, bytes: &[u8]) -> Result<ureq::Response, ureq::Error> {
    let req = match req.header("content-length") {
        Some(_) => req,
        None => req.set("content-length", &bytes.len().to_string()),
    };
    req.send(Pieces { ctx, left: bytes })
}

// Default live transport: ureq (blocking, minimal). A redirect is followed
// here: another origin is sent no credential, no hop carries the body, each
// hop passes the GET-only guard, and past REDIRECT_MAX hops the 3xx is the
// answer.
fn default_http_fetch(
    ctx: &Rc<Context>,
    fullurl: &str,
    fetchdef: &Value,
) -> Result<Value, ProjectNameError> {
    let mut method = get_str(fetchdef, "method")
        .filter(|m| !m.is_empty())
        .unwrap_or_else(|| "GET".to_string());
    if let Some(refused) = getonly_refusal(fullurl, &method) {
        return Err(refused);
    }

    let trust = tls_trust(ctx)?;
    let transfer = transfer_of(ctx);
    let limits = transfer.as_ref().map(|_| crate::utility::transfer::transfer_limits(ctx));
    let manual = get_str(fetchdef, "redirect").as_deref() == Some("manual");
    let governed = crate::utility::transfer::governed(ctx);

    let mut headers: Vec<(String, String)> = Vec::new();
    let sent_headers = getp(fetchdef, "headers");
    if let Value::Map(m) = &sent_headers {
        for (k, v) in m.borrow().iter() {
            if !v.is_noval() && !v.is_null() {
                headers.push((k.clone(), header_text(k, v)));
            }
        }
    }
    // Default User-Agent — some CDNs block library defaults. Use the project's
    // agent (main.kit.http.useragent, browser-shaped by default) unless the
    // caller already set one, and record it with the headers the request sent.
    let bare = is_bare(fetchdef);
    if !bare && !headers.iter().any(|(k, _)| k.eq_ignore_ascii_case("user-agent")) {
        let agent = "PROJECTUSERAGENT";
        headers.push(("User-Agent".to_string(), agent.to_string()));
        if let Value::Map(_) = &sent_headers {
            setp(&sent_headers, "user-agent", Value::str(agent));
        }
    }

    let mut url = fullurl.to_string();
    // A streamed body is read as it is sent; a hop never carries a body, so
    // it is sent at most once.
    let mut plan = ctx.plan.borrow().clone();
    let mut body = if plan.is_some() {
        None
    } else {
        Some(crate::utility::media::sent_bytes(&getp(fetchdef, "body"))).filter(|b| !b.is_empty())
    };
    let mut hops = 0;
    let mut left = false;

    // One deadline for every hop and the body: the timeout feature's, or a bound
    // in milliseconds, for a caller beneath that feature.
    let until = ctx.until.get().or_else(|| match getp(fetchdef, "timeout") {
        Value::Num(ms) if 0.0 < ms => Some(Instant::now() + Duration::from_millis(ms as u64)),
        _ => None,
    });

    let resp = loop {
        let held = trust.as_ref().filter(|_| trust_holds(ctx, &url, fullurl, fetchdef));
        let agent = agent_for(fetchdef, held, limits)?;
        let mut req = agent.request(&method, &url);
        if let Some(until) = until {
            req = req.timeout(until.saturating_duration_since(Instant::now()));
        }
        for (name, value) in &headers {
            req = req.set(name, value);
        }
        // Every attempt and every hop: a file can have grown since the last one.
        if let Some(plan) = &plan {
            plan.check_empty(ctx)?;
        }
        let sent = match (&body, plan.take()) {
            (_, Some(plan)) => req.send(plan.open(ctx)),
            (Some(bytes), None) if transfer.is_some() => send_pieces(ctx, req, bytes),
            (Some(bytes), None) => req.send_bytes(bytes),
            // A server may refuse a write that does not state its body's length.
            (None, None) if matches!(method.as_str(), "POST" | "PUT" | "PATCH") => {
                req.send_bytes(&[])
            }
            (None, None) => req.call(),
        };

        // ureq reports non-2xx as Err(Status) — unwrap those back into normal
        // responses so the result pipeline classifies them.
        let resp = match sent {
            Ok(r) => r,
            Err(ureq::Error::Status(_code, r)) => r,
            Err(_) if call_cancelled(ctx) => return Err(aborted()),
            Err(e) => {
                if let Some(lapse) = lapse_of(ctx, &e, limits) {
                    return Err(lapse);
                }
                return Err(ProjectNameError::new("fetch_transport", &format!("{}", e)));
            }
        };

        // A file transfer, or a request that carries a file, decides each
        // hop by the rule every transport shares.
        if governed && !manual {
            let status = resp.status();
            let location = resp.header("location").map(|l| l.to_string());
            let streamed = ctx.plan.borrow().clone();
            let ask = HopAsk {
                url: &url,
                method: &method,
                status,
                location: location.as_deref(),
                hops,
                body: body.is_some() || streamed.is_some(),
                replayable: streamed.as_ref().map_or(true, |p| p.replayable()),
                redirected: false,
                final_url: None,
            };
            match next_hop(ctx, &ask) {
                Hop::Answer => break resp,
                Hop::Refuse(why) => return Err(redirect_refused(ctx, status, why)),
                Hop::Follow { next, method: next_method, toget, cross } => {
                    if toget {
                        headers.retain(|(name, _)| !name.to_ascii_lowercase().starts_with("content-"));
                        body = None;
                    } else {
                        // A replayable plan opens afresh for the hop; bytes go again as they are.
                        plan = streamed;
                    }
                    let leaves = cross && leaves_api(ctx, &url, &next);
                    if leaves {
                        headers.retain(|(name, value)| !is_credential(ctx, name, value));
                    }
                    if let Some(refused) = getonly_refusal(&next, &next_method) {
                        return Err(refused);
                    }
                    left = left || leaves;
                    if !left && !bare {
                        headers = sign_hop(ctx, fetchdef, !toget, &next, &next_method, headers)?;
                    }
                    url = next;
                    method = next_method;
                    hops += 1;
                    continue;
                }
            }
        }
        if governed {
            break resp;
        }

        let hop = if manual || REDIRECT_MAX <= hops {
            None
        } else {
            resp.header("location").and_then(|location| {
                let next_method = redirect_method(resp.status(), &method)?;
                let (next, cross) = redirect_target(&agent, &url, location)?;
                Some((next_method, next, cross))
            })
        };
        let (next_method, next, cross) = match hop {
            Some(hop) => hop,
            None => break resp,
        };

        // No hop carries a body, so the headers that describe one go too.
        if body.is_some() || ctx.plan.borrow().is_some() || !next_method.eq_ignore_ascii_case(&method) {
            headers.retain(|(name, _)| !name.to_ascii_lowercase().starts_with("content-"));
        }
        let leaves = cross && leaves_api(ctx, &url, &next);
        if leaves {
            headers.retain(|(name, value)| !is_credential(ctx, name, value));
        }
        if let Some(refused) = getonly_refusal(&next, &next_method) {
            return Err(refused);
        }

        // A signature covers one request, so a hop is signed afresh while the
        // chain stays on the API's origins; once it has left them, no hop is
        // signed, and a bare request never is.
        left = left || leaves;
        if !left && !bare {
            headers = sign_hop(ctx, fetchdef, false, &next, &next_method, headers)?;
        }

        url = next;
        method = next_method;
        body = None;
        hops += 1;
    };

    let status = resp.status() as i64;
    let status_text = resp.status_text().to_string();

    let headers = Value::empty_map();
    for name in resp.headers_names() {
        if let Some(val) = resp.header(&name) {
            setp(&headers, &name.to_lowercase(), Value::str(val));
        }
    }

    // A file the binary feature reads, and whatever a link's URL answers, is
    // handed over unread, encoding and all, with its headers: the transport
    // contract's response stream.
    let streamed = transfer.as_ref().map_or(false, |transfer| {
        let transfer = transfer.borrow();
        transfer.linked || (transfer.receive.is_some() && "read" == transfer.direction)
    });
    if streamed {
        let reader = resp.into_reader();
        let reader: Box<dyn std::io::Read> = match limits {
            Some((_, idle)) if 0 < idle => Box::new(crate::utility::transfer::IdleReader::new(ctx, reader, idle)),
            _ => reader,
        };
        *ctx.stream_in.borrow_mut() = Some(reader);
        return Ok(jo(vec![
            ("url", Value::str(url)),
            ("status", Value::Num(status as f64)),
            ("statusText", Value::str(status_text)),
            ("headers", headers),
        ]));
    }

    let events = !ctx.point.borrow().is_noval()
        && crate::utility::result_body::is_event_answer(ctx, status, &headers);
    if events || crate::utility::media::is_raw_response(&ctx.point.borrow()) {
        let answer = raw_response(ctx, resp, status, status_text, headers, limits)?;
        setp(&answer, "url", Value::str(url));
        return Ok(answer);
    }

    // ureq decodes nothing here (its gzip feature is off, so the binary
    // feature sees a file's own encoding): gzip and deflate are read below,
    // whatever the request asked for.
    let encoding = resp.header("content-encoding").map(|v| v.trim().to_ascii_lowercase());
    let body_txt = match encoding.as_deref() {
        Some("deflate") => read_deflate(resp.into_reader())?,
        Some("gzip") | Some("x-gzip") => read_gzip(resp.into_reader())?,
        _ => resp
            .into_string()
            .map_err(|e| ProjectNameError::new("fetch_body", &format!("{}", e)))?,
    };

    let text = crate::utility::media::json_text(&body_txt);
    let parsed = if text.trim().is_empty() {
        Ok(Value::Noval)
    } else {
        crate::utility::jsonparse::json_parse(text)
    };
    let unreadable = parsed.is_err();
    let json_body = parsed.unwrap_or(Value::Noval);

    let answer = jo(vec![
        ("url", Value::str(url)),
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str(status_text)),
        ("headers", headers),
    ]);
    crate::utility::media::set_text(&answer, body_txt, json_body);
    setp(&answer, "unreadable", Value::Bool(unreadable));
    Ok(answer)
}

// A raw body, or an event stream's, as its bytes, read no further than one byte
// past limit.buffer, and not at all when its declared length is already past it:
// the bounded reader refuses either. Text stays a string; other bytes are a list
// of byte values.
fn raw_response(
    ctx: &Rc<Context>,
    resp: ureq::Response,
    status: i64,
    status_text: String,
    headers: Value,
    limits: Option<(u64, u64)>,
) -> Result<Value, ProjectNameError> {
    use std::io::Read;
    let max = crate::utility::binary::max_buffer(ctx);
    let declared = resp.header("content-length").and_then(|v| v.trim().parse::<usize>().ok());
    let encoding = resp.header("content-encoding").unwrap_or("").trim().to_ascii_lowercase();
    let mut bytes: Vec<u8> = Vec::new();
    if declared.map_or(true, |n| n <= max) {
        let reader: Box<dyn Read> = match limits {
            Some((_, idle)) if 0 < idle => {
                Box::new(crate::utility::transfer::IdleReader::new(ctx, resp.into_reader(), idle))
            }
            _ => resp.into_reader(),
        };
        let file = transfer_of(ctx).is_some()
            && getp(&getp(&ctx.point.borrow(), "response"), "binary") == Value::Bool(true);
        let read = decoded(reader, &encoding).and_then(|r| r.take(max as u64 + 1).read_to_end(&mut bytes));
        if let Err(e) = read {
            let declared = declared.map(|n| n as u64);
            return Err(match crate::utility::binary::sdk_error(&e) {
                Some(found) => found,
                None if file => crate::utility::transfer::body_failure(e, bytes.len() as u64, declared),
                None => ProjectNameError::new("fetch_body", &format!("{}", e)),
            });
        }
    }
    // A failure is read as any other: as JSON, else as unreadable.
    let (body, parsed) = match String::from_utf8(bytes) {
        Ok(text) => {
            let json = crate::utility::media::json_text(&text);
            let parsed = if json.trim().is_empty() {
                Ok(Value::Noval)
            } else {
                crate::utility::jsonparse::json_parse(json)
            };
            (Value::str(text), parsed)
        }
        Err(e) => (crate::utility::media::bytes_value(e.as_bytes()), Ok(Value::Noval)),
    };
    let unreadable = parsed.is_err();
    Ok(jo(vec![
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str(status_text)),
        ("headers", headers),
        ("json", json_thunk(parsed.unwrap_or(Value::Noval))),
        ("body", body),
        ("unreadable", Value::Bool(unreadable)),
    ]))
}

// The body with its coding undone as it is read. An empty one is empty.
pub(crate) fn decoded(
    mut reader: Box<dyn std::io::Read>,
    encoding: &str,
) -> std::io::Result<Box<dyn std::io::Read>> {
    use std::io::Read;
    let gzip = matches!(encoding, "gzip" | "x-gzip");
    if !gzip && "deflate" != encoding {
        return Ok(reader);
    }
    let mut head: Vec<u8> = Vec::new();
    reader.by_ref().take(2).read_to_end(&mut head)?;
    let (empty, zlib) = (head.is_empty(), zlib_wrapped(&head));
    let whole = std::io::Cursor::new(head).chain(reader);
    Ok(if empty {
        Box::new(whole)
    } else if gzip {
        Box::new(flate2::read::GzDecoder::new(whole))
    } else if zlib {
        Box::new(flate2::read::ZlibDecoder::new(whole))
    } else {
        Box::new(flate2::read::DeflateDecoder::new(whole))
    })
}

// Deflate is zlib-wrapped, or raw as some servers send it.
fn zlib_wrapped(head: &[u8]) -> bool {
    head.len() > 1
        && head[0] & 0x0f == 8
        && ((u16::from(head[0]) << 8) | u16::from(head[1])) % 31 == 0
}

// A gzip body as text, bounded as ureq's into_string bounds one.
fn read_gzip(reader: impl std::io::Read) -> Result<String, ProjectNameError> {
    use std::io::Read;
    const LIMIT: usize = 10 * 1_024 * 1_024;
    let mut out: Vec<u8> = Vec::new();
    flate2::read::GzDecoder::new(reader)
        .take((LIMIT + 1) as u64)
        .read_to_end(&mut out)
        .map_err(|e| ProjectNameError::new("fetch_body", &format!("response body is not valid gzip data: {}", e)))?;
    if out.len() > LIMIT {
        return Err(ProjectNameError::new("fetch_body", "response too big for into_string"));
    }
    Ok(String::from_utf8_lossy(&out).to_string())
}

// A deflate body as text, bounded as ureq's into_string bounds one.
fn read_deflate(reader: impl std::io::Read) -> Result<String, ProjectNameError> {
    use std::io::Read;
    const LIMIT: usize = 10 * 1_024 * 1_024;
    let fail = |e: std::io::Error| {
        ProjectNameError::new("fetch_body", &format!("response body is not valid deflate data: {}", e))
    };
    let mut raw: Vec<u8> = Vec::new();
    reader.take((LIMIT + 1) as u64).read_to_end(&mut raw).map_err(fail)?;
    let mut out: Vec<u8> = Vec::new();
    if zlib_wrapped(&raw) {
        flate2::read::ZlibDecoder::new(&raw[..])
            .take((LIMIT + 1) as u64)
            .read_to_end(&mut out)
            .map_err(fail)?;
    } else {
        flate2::read::DeflateDecoder::new(&raw[..])
            .take((LIMIT + 1) as u64)
            .read_to_end(&mut out)
            .map_err(fail)?;
    }
    if out.len() > LIMIT {
        return Err(ProjectNameError::new("fetch_body", "response too big for into_string"));
    }
    Ok(String::from_utf8_lossy(&out).to_string())
}

pub fn fetcher_util(
    ctx: &Rc<Context>,
    fullurl: &str,
    fetchdef: &Value,
) -> Result<Value, ProjectNameError> {
    let fetchdef = &bare_checked(ctx, fullurl, fetchdef)?;
    let client = ctx.live_client(fullurl)?;

    let mode = client.mode.borrow().clone();
    if mode != "live" {
        return Err(ctx.make_error(
            "fetch_mode_block",
            &format!(
                "Request blocked by mode: \"{}\" (URL was: \"{}\")",
                mode, fullurl
            ),
        ));
    }

    if feature_option(ctx, "test", "active") == Value::Bool(true) {
        return Err(ctx.make_error(
            "fetch_test_block",
            &format!(
                "Request blocked as test feature is active (URL was: \"{}\")",
                fullurl
            ),
        ));
    }

    let sys_fetch = option(ctx, entry("system.fetch"));

    if sys_fetch.is_noval() || sys_fetch.is_null() {
        return default_http_fetch(ctx, fullurl, fetchdef);
    }

    if let Value::Func(_) = sys_fetch {
        // Caller-supplied transport: called with [url, fetchdef]; returns a
        // transport-shaped response map (an "__err__" entry signals failure).
        // It is a function of values, which hold no reader: a body that
        // streams reaches it read whole, within limit.buffer, as a Phase 1 body.
        let plan = ctx.plan.borrow().clone();
        if let Some(plan) = plan {
            use std::io::Read;
            let max = crate::utility::binary::max_buffer(ctx);
            let mut bytes = Vec::new();
            plan.open(ctx)
                .take(max as u64 + 1)
                .read_to_end(&mut bytes)
                .map_err(|e| crate::utility::binary::sdk_error(&e)
                    .unwrap_or_else(|| ctx.make_error("fetch_body", &e.to_string())))?;
            if max < bytes.len() {
                return Err(ctx.make_error(
                    "binary_too_large",
                    &format!("request: body is longer than {} ({} bytes)", path("limit.buffer"), max),
                ));
            }
            let body = match String::from_utf8(bytes) {
                Ok(text) => Value::str(text),
                Err(e) => crate::utility::media::bytes_value(e.as_bytes()),
            };
            setp(fetchdef, "body", body);
        }
        if !crate::utility::transfer::governed(ctx) {
            let out = call_vfn(&sys_fetch, &ja(vec![Value::str(fullurl), fetchdef.clone()]));
            if let Some(msg) = get_str(&out, "__err__") {
                return Err(ctx.make_error("fetch_system", &msg));
            }
            return Ok(out);
        }
        return supplied_hops(ctx, &sys_fetch, fullurl, fetchdef);
    }

    Err(ctx.make_error("fetch_invalid", &format!("{} is not a valid function", path("system.fetch"))))
}

fn copy_map(map: &Value) -> Value {
    let out = Value::empty_map();
    if let Value::Map(m) = map {
        for (k, v) in m.borrow().iter() {
            setp(&out, k, v.clone());
        }
    }
    out
}

// A supplied fetch is asked not to follow, and the hop rule runs around it:
// a 3xx it returns is decided here, and an answer that shows it followed a
// redirect itself is refused. Values hold no body to release. An answer after
// a hop names the URL that gave it, where the fetch did not.
fn supplied_hops(
    ctx: &Rc<Context>,
    fetch: &Value,
    fullurl: &str,
    fetchdef: &Value,
) -> Result<Value, ProjectNameError> {
    let mut url = fullurl.to_string();
    let mut def = copy_map(fetchdef);
    setp(&def, "redirect", Value::str("manual"));
    let plan = ctx.plan.borrow().clone();
    let mut hops = 0;
    let mut left = false;
    loop {
        let out = call_vfn(fetch, &ja(vec![Value::str(url.clone()), def.clone()]));
        if let Some(msg) = get_str(&out, "__err__") {
            return Err(ctx.make_error("fetch_system", &msg));
        }
        let status = match getp(&out, "status") {
            Value::Num(n) if (0.0..=999.0).contains(&n) => n as u16,
            _ => 0,
        };
        let location = header_value(&getp(&out, "headers"), "location");
        let method = get_str(&def, "method").unwrap_or_else(|| "GET".to_string());
        let final_url = get_str(&out, "url");
        let ask = HopAsk {
            url: &url,
            method: &method,
            status,
            location: Some(location.as_str()),
            hops,
            body: !getp(&def, "body").is_nullish(),
            replayable: plan.as_ref().map_or(true, |p| p.replayable()),
            redirected: getp(&out, "redirected") == Value::Bool(true),
            final_url: final_url.as_deref(),
        };
        match next_hop(ctx, &ask) {
            Hop::Answer => {
                let named = 0 == hops || final_url.is_some_and(|url| !url.is_empty());
                if named || !matches!(out, Value::Map(_)) {
                    return Ok(out);
                }
                let answer = copy_map(&out);
                setp(&answer, "url", Value::str(url));
                return Ok(answer);
            }
            Hop::Refuse(why) => return Err(redirect_refused(ctx, status, why)),
            Hop::Follow { next, method: next_method, toget, cross } => {
                let leaves = cross && leaves_api(ctx, &url, &next);
                let headers = Value::empty_map();
                if let Value::Map(m) = getp(&def, "headers") {
                    for (name, value) in m.borrow().iter() {
                        let text = header_text(name, value);
                        let dropped = (toget && name.to_ascii_lowercase().starts_with("content-"))
                            || (leaves && is_credential(ctx, name, &text));
                        if !dropped {
                            setp(&headers, name, value.clone());
                        }
                    }
                }
                let nextdef = copy_map(&def);
                setp(&nextdef, "method", Value::str(next_method.clone()));
                setp(&nextdef, "headers", headers);
                if toget {
                    if let Value::Map(m) = &nextdef {
                        m.borrow_mut().shift_remove("body");
                        m.borrow_mut().shift_remove("reopen");
                    }
                }
                if let Some(refused) = getonly_refusal(&next, &next_method) {
                    return Err(refused);
                }
                // A signature covers one request, so a hop is signed afresh while the
                // chain stays on the API's origins; once it has left them, no hop is
                // signed, and a bare request never is.
                left = left || leaves;
                let signer = ctx.client().and_then(|c| c.signer.borrow().clone());
                let signer = signer.filter(|_| !is_bare(&def));
                let nextdef = match (left, signer) {
                    (false, Some(signer)) => signer(ctx, &next, &nextdef)?,
                    _ => nextdef,
                };
                url = next;
                def = nextdef;
                hops += 1;
            }
        }
    }
}

/// The one way to send a request to another origin: bare, with the headers
/// given and nothing of the client's. A credential among them is the link's
/// own, sent as stated and masked for its call. A body that streams is `plan`,
/// since the closed value union holds no reader.
pub fn bare_request(
    ctx: &Rc<Context>,
    url: &str,
    spec: &Value,
    plan: Option<Rc<BodyPlan>>,
) -> Result<Value, ProjectNameError> {
    let headers = Value::empty_map();
    if let Value::Map(given) = getp(spec, "headers") {
        for (name, value) in given.borrow().iter() {
            let text =
                if value.is_nullish() { "null".to_string() } else { header_text(name, value) };
            if is_credential(ctx, name, &text) {
                stated(ctx, &text);
            }
            setp(&headers, &name.to_lowercase(), Value::Str(text));
        }
    }
    let method = get_str(spec, "method").filter(|m| !m.is_empty());
    let fetchdef = jo(vec![
        ("method", Value::str(method.map_or("GET".to_string(), |m| m.to_uppercase()))),
        ("headers", headers),
        ("credentials", Value::str("omit")),
    ]);
    for key in ["body", "signal", "transfer", "reopen"] {
        let given = getp(spec, key);
        if !given.is_nullish() {
            setp(&fetchdef, key, given);
        }
    }
    let record = mark_bare(url, &fetchdef);
    let mut calls = bare_calls(ctx);
    calls.push(record.clone());
    ctx.out_set("bare", OutVal::Bare(calls));
    // What bare_of asks once this has returned: the last request to each URL.
    let mut sent = bared_calls(ctx);
    sent.retain(|one| url != one.url);
    sent.push(record.clone());
    ctx.out_set("bared", OutVal::Bare(sent));
    // The operation's own streamed body is no part of it.
    let held = ctx.plan.replace(plan);
    let answer = ctx.util().fetch(ctx, url, &fetchdef);
    ctx.plan.replace(held);
    let calls = bare_calls(ctx).into_iter().filter(|one| !Rc::ptr_eq(one, &record)).collect();
    ctx.out_set("bare", OutVal::Bare(calls));
    answer
}

// The whole value, and the token after a scheme word.
fn stated(ctx: &Rc<Context>, value: &str) {
    ctx.util().clean_add_call(ctx, value);
    if let [scheme, token] = value.split_whitespace().collect::<Vec<&str>>()[..] {
        let word = |b: u8| b.is_ascii_alphanumeric() || b"_.+-".contains(&b);
        if scheme.as_bytes()[0].is_ascii_alphabetic() && scheme.bytes().all(word) {
            ctx.util().clean_add_call(ctx, token);
        }
    }
}
