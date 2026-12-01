// What a file transfer is held to beyond a record request: its own rule for
// a redirect to another origin, connect and idle limits instead of a
// deadline, a retry that never replays a spent stream, and the count of bytes
// it moved.

use std::io::Read;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, getpath, jo};
use crate::utility::binary::io_error;
use crate::utility::voxgigstruct::Value;

pub const TRANSFER_CONNECT: u64 = 10000;
pub const TRANSFER_IDLE: u64 = 30000;

const LOOPBACK: [&str; 3] = ["127.0.0.1", "[::1]", "localhost"];

const IDEMPOTENT: [&str; 6] = ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"];

fn binary_options(ctx: &Rc<Context>) -> Value {
    let options = match ctx.client.borrow().clone() {
        Some(client) => client.options_map(),
        None => ctx.options.borrow().clone(),
    };
    getpath(&["feature", "binary"], &options)
}

fn limit(value: &Value, fallback: u64) -> u64 {
    match value {
        Value::Num(n) if n.is_finite() && 0.0 <= *n => *n as u64,
        _ => fallback,
    }
}

// Zero switches a limit off.
pub fn transfer_limits(ctx: &Rc<Context>) -> (u64, u64) {
    let opts = binary_options(ctx);
    (
        limit(&getp(&opts, "connect"), TRANSFER_CONNECT),
        limit(&getp(&opts, "idle"), TRANSFER_IDLE),
    )
}

pub fn transfer_hosts(ctx: &Rc<Context>) -> Vec<String> {
    match getp(&binary_options(ctx), "hosts") {
        Value::List(l) => l
            .borrow()
            .iter()
            .filter_map(|h| h.as_str().map(|s| s.trim().to_ascii_lowercase()))
            .filter(|h| !h.is_empty())
            .collect(),
        _ => Vec::new(),
    }
}

// The scheme, the host as a URL writes it, and its port when named.
struct Origin {
    scheme: String,
    hostname: String,
    host: String,
}

fn origin(url: &str) -> Option<Origin> {
    let (scheme, rest) = url.split_once("://")?;
    let authority = &rest[..rest.find(|c| matches!(c, '/' | '?' | '#')).unwrap_or(rest.len())];
    let authority = authority.rsplit('@').next().unwrap_or(authority).to_ascii_lowercase();
    let hostname = if authority.starts_with('[') {
        authority[..authority.find(']').map(|i| i + 1).unwrap_or(authority.len())].to_string()
    } else {
        authority.split(':').next().unwrap_or("").to_string()
    };
    let scheme = scheme.to_ascii_lowercase();
    let default = match scheme.as_str() {
        "http" => Some(":80"),
        "https" => Some(":443"),
        _ => None,
    };
    let host = match default {
        Some(port) if authority.ends_with(port) && authority.len() > hostname.len() => hostname.clone(),
        _ => authority,
    };
    Some(Origin { scheme, hostname, host })
}

fn same_origin(a: &Origin, b: &Origin) -> bool {
    a.scheme == b.scheme && a.host == b.host
}

fn loopback(o: &Origin) -> bool {
    LOOPBACK.contains(&o.hostname.as_str())
}

// Why a file transfer may not take a redirect hop from `from` to `to`.
pub fn hop_refusal(from: &str, to: &str, upload: bool, hosts: &[String]) -> Option<&'static str> {
    let (from, to) = match (origin(from), origin(to)) {
        (Some(f), Some(t)) => (f, t),
        _ => return Some("it leaves http and https"),
    };
    if "http" != to.scheme && "https" != to.scheme {
        return Some("it leaves http and https");
    }
    if "https" == from.scheme && "http" == to.scheme {
        return Some("it leaves https for http");
    }
    if same_origin(&from, &to) {
        return None;
    }
    let listed = hosts.iter().any(|h| *h == to.hostname || *h == to.host);
    if upload && !listed {
        return Some("an upload never follows a redirect to another origin");
    }
    if !hosts.is_empty() && !listed {
        return Some("its host is not one the binary feature's hosts option names");
    }
    if "http" == to.scheme && !listed && !(loopback(&from) && loopback(&to)) {
        return Some("another origin is reached only over https");
    }
    None
}

pub fn cross_origin(from: &str, to: &str) -> bool {
    match (origin(from), origin(to)) {
        (Some(f), Some(t)) => !same_origin(&f, &t),
        _ => true,
    }
}

pub fn redirect_refused(ctx: &Context, status: u16, why: &str) -> ProjectNameError {
    ctx.make_error(
        "binary_redirect_refused",
        &format!("The file transfer was answered by a redirect ({}) that it does not follow: {}.", status, why),
    )
}

// A capability URL on another origin is a secret from the moment it is
// seen: the whole of it, and what its query carries.
pub fn register_capability(ctx: &Rc<Context>, url: &str) {
    let add = |v: &str| {
        if !v.is_empty() {
            crate::utility::clean::clean_add(ctx, v)
        }
    };
    add(url);
    let rest = url.split_once("://").map(|(_, r)| r).unwrap_or(url);
    let rest = &rest[..rest.find('#').unwrap_or(rest.len())];
    add(rest);
    if let Some((_, query)) = rest.split_once('?') {
        add(query);
        for pair in query.split('&') {
            let value = pair.split_once('=').map(|(_, v)| v).unwrap_or("");
            add(value);
            add(&percent_decode(value));
        }
    }
}

fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if b'%' == bytes[i] && i + 3 <= bytes.len() {
            if let Ok(b) = u8::from_str_radix(&text[i + 1..i + 3], 16) {
                out.push(b);
                i += 3;
                continue;
            }
        }
        out.push(if b'+' == bytes[i] { b' ' } else { bytes[i] });
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

// A method whose request may be sent again with the same effect, or one the
// idempotency feature keyed.
pub fn idempotent(ctx: &Rc<Context>, fetchdef: &Value) -> bool {
    let method = crate::core::helpers::get_str(fetchdef, "method").unwrap_or_else(|| "GET".to_string());
    if IDEMPOTENT.iter().any(|m| m.eq_ignore_ascii_case(&method)) {
        return true;
    }
    let options = match ctx.client.borrow().clone() {
        Some(client) => client.options_map(),
        None => Value::Noval,
    };
    let name = getpath(&["feature", "idempotency", "header"], &options)
        .as_str()
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_else(|| "idempotency-key".to_string());
    match getp(fetchdef, "headers") {
        Value::Map(m) => m.borrow().keys().any(|k| k.eq_ignore_ascii_case(&name)),
        _ => false,
    }
}

pub fn timeout_error(ctx: &Context, kind: &str, ms: u64) -> ProjectNameError {
    let what = if "connect" == kind {
        "did not start within its connect timeout"
    } else {
        "moved no byte within its idle timeout"
    };
    let mut err = ctx.make_error("timeout", &format!("File transfer {} of {}ms", what, ms));
    err.timeout = jo(vec![("kind", Value::str(kind)), ("ms", Value::Num(ms as f64))]);
    err
}

pub fn lapsed(e: &std::io::Error) -> bool {
    matches!(e.kind(), std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock)
}

// A response body under the idle limit: a socket read that lapses fails as
// the transfer's own timeout, and nothing is read after it.
pub struct IdleReader {
    inner: Box<dyn Read>,
    lapse: ProjectNameError,
    lapsed: bool,
}

impl IdleReader {
    pub fn new(ctx: &Context, inner: Box<dyn Read>, idle: u64) -> IdleReader {
        IdleReader { inner, lapse: timeout_error(ctx, "idle", idle), lapsed: false }
    }
}

impl Read for IdleReader {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if self.lapsed {
            return Err(io_error(self.lapse.clone()));
        }
        match self.inner.read(buf) {
            Err(e) if lapsed(&e) => {
                self.lapsed = true;
                Err(io_error(self.lapse.clone()))
            }
            other => other,
        }
    }
}

// The bytes a transfer moved, for a record of it; never the bytes themselves.
pub fn transfer_moved(ctx: &Rc<Context>) -> Option<(String, String, u64)> {
    let transfer = ctx.transfer()?;
    let t = transfer.borrow();
    let bytes = if 0 < t.attempt || 0 < t.count {
        t.count
    } else if "read" == t.direction {
        t.bytes.as_ref().map(|b| b.len() as u64).unwrap_or(0)
    } else {
        let spec = ctx.spec.borrow().clone();
        spec.map(|s| crate::utility::media::body_bytes(&s.borrow().body).map(|b| b.len() as u64).unwrap_or(0))
            .unwrap_or(0)
    };
    Some((t.slot.clone(), t.direction.clone(), bytes))
}
