// What a file transfer is held to beyond a record request: its own rule for
// a redirect to another origin, connect and idle limits instead of a
// deadline, a retry that never replays a spent stream, and the count of bytes
// it moved.

use std::cell::{Cell, RefCell};
use std::collections::BTreeMap;
use std::io::Read;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::core::context::Context;
use crate::core::control::{ByteRange, Transfer};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{cancelled, get_str, getp, jo};
use crate::core::response::header_value;
use crate::utility::binary::{aborted, io_error, sdk_error};
use crate::utility::clean::{clean_add_call, clean_key};
use crate::utility::option::{feature_option, feature_options};
use crate::utility::voxgigstruct::Value;

pub const TRANSFER_CONNECT: u64 = 10000;
pub const TRANSFER_IDLE: u64 = 30000;

const LOOPBACK: [&str; 3] = ["127.0.0.1", "[::1]", "localhost"];

// The shortest text in a URL's query that is taken for a secret by its length.
const SECRET_LENGTH: usize = 16;
const STATED_LENGTH: usize = 8;

const MEDIA_TYPE: [&str; 9] = [
    "application/", "audio/", "font/", "image/", "message/", "model/", "multipart/", "text/", "video/",
];

const IDEMPOTENT: [&str; 6] = ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"];

/// The transfer record a request carries: that of an upload session's request
/// on its way, else the call's own. A call by a link also sends the request that
/// asks for the link, which carries none.
pub fn transfer_of(ctx: &Context) -> Option<Rc<RefCell<Transfer>>> {
    let at = ctx.leg.borrow().clone();
    at.or_else(|| {
        ctx.transfer().filter(|own| {
            let own = own.borrow();
            !own.linked || own.leg
        })
    })
}

/// Whether the call is given up on, by its signal or by its transfer's flag.
pub fn call_cancelled(ctx: &Context) -> bool {
    let signalled = ctx.ctrl.borrow().borrow().cancelled();
    signalled || ctx.transfer().map_or(false, |transfer| transfer.borrow().cancelled())
}

fn binary_options(ctx: &Rc<Context>) -> Value {
    feature_options(ctx, "binary")
}

pub const SAFE_MAX: u64 = 9007199254740991;

pub const ERROR_BODY_MAX: u64 = 65536;

// A numeric option: a whole number within a safe integer, at least `min`;
// anything else takes the default and never "no limit".
pub fn numeric_option(value: &Value, fallback: u64, min: u64) -> u64 {
    match value {
        Value::Num(n) if n.is_finite() && 0.0 == n.fract() && 0.0 <= *n && *n <= SAFE_MAX as f64 => {
            let n = *n as u64;
            if min <= n {
                n
            } else {
                fallback
            }
        }
        _ => fallback,
    }
}

// Zero switches a limit off.
pub fn transfer_limits(ctx: &Rc<Context>) -> (u64, u64) {
    let opts = binary_options(ctx);
    (
        numeric_option(&getp(&opts, "connect"), TRANSFER_CONNECT, 0),
        numeric_option(&getp(&opts, "idle"), TRANSFER_IDLE, 0),
    )
}

pub enum HeaderInt {
    Absent,
    Value(u64),
    Unfit,
}

// A numeric header, digits only: absent when missing or not all digits,
// unfit when it does not fit the integer.
pub fn header_integer(headers: &Value, name: &str) -> HeaderInt {
    integer_text(&header_value(headers, name))
}

pub fn integer_text(text: &str) -> HeaderInt {
    let text = text.trim();
    if text.is_empty() || !text.bytes().all(|b| b.is_ascii_digit()) {
        return HeaderInt::Absent;
    }
    match text.parse::<u64>() {
        Ok(n) => HeaderInt::Value(n),
        Err(_) => HeaderInt::Unfit,
    }
}

fn digits(text: &str) -> Option<u64> {
    if text.is_empty() || !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    text.parse::<u64>().ok().filter(|n| *n <= SAFE_MAX)
}

// `bytes <first>-<last>/<total or *>`, digits only and within a safe integer,
// first <= last < total; None for anything else.
pub fn content_range(header: &str) -> Option<(u64, u64, Option<u64>)> {
    let rest = header.trim().strip_prefix("bytes ")?;
    let (span, total) = rest.split_once('/')?;
    let (first, last) = span.split_once('-')?;
    let (first, last) = (digits(first)?, digits(last)?);
    let total = if "*" == total { None } else { Some(digits(total)?) };
    if last < first || total.map_or(false, |t| t <= last) {
        return None;
    }
    Some((first, last, total))
}

// A 206's range is the one asked for: `{ start, length }` from its start to
// its end, or the file's end; `{ last }` the file's last bytes, all of them.
// A range was validated before the request, so its end fits.
pub fn range_answered(asked: &Option<ByteRange>, answered: Option<(u64, u64, Option<u64>)>) -> bool {
    let (Some(asked), Some((first, last, total))) = (asked, answered) else {
        return false;
    };
    match asked {
        ByteRange::Last(n) => match total {
            Some(total) => last == total - 1 && first == total.saturating_sub(*n),
            None => false,
        },
        ByteRange::Span { start, length } => {
            let end = start + length - 1;
            first == *start && last == total.map_or(end, |t| end.min(t - 1))
        }
    }
}

// A failure while a body was read, as the SDK's own: one it already coded
// stands; anything else is a truncated transfer, the cause kept unseen.
pub fn body_failure(e: std::io::Error, count: u64, total: Option<u64>) -> ProjectNameError {
    match sdk_error(&e) {
        Some(found) if stands(&found) => found,
        _ => truncated(Rc::new(e), count, total),
    }
}

// The same rule for a failure that is already an SDK error.
pub fn stopped(e: ProjectNameError, count: u64, total: Option<u64>) -> ProjectNameError {
    if stands(&e) {
        return e;
    }
    truncated(Rc::new(e), count, total)
}

fn stands(e: &ProjectNameError) -> bool {
    e.code.starts_with("binary_") || "timeout" == e.code || "request_aborted" == e.code
}

fn truncated(cause: Rc<dyn std::error::Error>, count: u64, total: Option<u64>) -> ProjectNameError {
    let mut failed = ProjectNameError::new(
        "binary_truncated",
        &format!(
            "The transfer stopped after {}{} bytes.",
            count,
            total.map(|t| format!(" of {}", t)).unwrap_or_default()
        ),
    );
    failed.cause = Some(cause);
    failed
}

pub fn essence(media: &str) -> String {
    media.split(';').next().unwrap_or("").trim().to_ascii_lowercase()
}

// The codings an answer lists, '' where it lists none but identity.
pub fn content_coding(headers: &Value) -> String {
    header_value(headers, "content-encoding")
        .split(',')
        .map(|c| c.trim().to_ascii_lowercase())
        .filter(|c| !c.is_empty() && "identity" != c)
        .collect::<Vec<_>>()
        .join(", ")
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
pub fn declared_type(point: &Value, answered: &str) -> bool {
    let res = getp(point, "response");
    let mut declared: Vec<String> = Vec::new();
    if let Some(m) = get_str(&res, "media") {
        declared.push(essence(&m));
    }
    if let Value::List(alts) = getp(&res, "alternatives") {
        for alt in alts.borrow().iter() {
            if let Some(m) = get_str(alt, "media") {
                declared.push(essence(&m));
            }
        }
    }
    !answered.is_empty()
        && declared.iter().filter(|m| !m.is_empty()).any(|m| {
            m == answered || "*/*" == m || (m.ends_with("/*") && answered.starts_with(&m[..m.len() - 1]))
        })
}

// What a file answer must be before a byte of it is taken: uncoded where
// `identity` holds, and of a type the operation, or its link, declares. A link
// that takes any type takes a file whose server states none. Its essence.
pub fn answered_file(
    ctx: &Context,
    headers: &Value,
    identity: bool,
    linked: Option<&str>,
) -> Result<String, ProjectNameError> {
    let coding = content_coding(headers);
    if !coding.is_empty() && identity {
        return Err(ctx.make_error(
            "binary_type_unexpected",
            &format!(
                "The server answered a file compressed (content-encoding {}), which a file transfer never decodes.",
                coding
            ),
        ));
    }
    let ty = essence(&header_value(headers, "content-type"));
    let point = match linked {
        Some(media) => jo(vec![("response", jo(vec![("media", Value::str(media))]))]),
        None => ctx.point.borrow().clone(),
    };
    if Some("*/*") != linked && !declared_type(&point, &ty) {
        return Err(ctx.make_error(
            "binary_type_unexpected",
            &format!(
                "The server answered {} where the {} declares {}.",
                if ty.is_empty() { "no media type" } else { ty.as_str() },
                if linked.is_some() { "link" } else { "operation" },
                essence(&get_str(&getp(&point, "response"), "media").unwrap_or_default())
            ),
        ));
    }
    Ok(ty)
}

// A body's count against its declared length: past it as it arrives, short
// of it at the end.
pub fn length_failure(count: u64, length: Option<u64>, ended: bool) -> Option<ProjectNameError> {
    let length = length?;
    if length < count {
        return Some(ProjectNameError::new(
            "binary_truncated",
            &format!("The server sent more than the {} bytes it declared.", length),
        ));
    }
    if ended && count != length {
        return Some(ProjectNameError::new(
            "binary_truncated",
            &format!("The server sent {} of the {} bytes it declared.", count, length),
        ));
    }
    None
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

fn host_listed(hosts: &[String], at: &Origin) -> bool {
    hosts.iter().any(|h| *h == at.hostname || *h == at.host)
}

// Why a file transfer may not go from one URL to another by its scheme.
fn scheme_refusal(from: Option<&Origin>, to: &Origin) -> Option<&'static str> {
    if "http" != to.scheme && "https" != to.scheme {
        return Some("it leaves http and https");
    }
    let secure = from.map_or(false, |from| "https" == from.scheme);
    (secure && "http" == to.scheme).then_some("it leaves https for http")
}

// Why a file transfer may not reach a URL on another origin.
fn host_refusal(from: Option<&Origin>, to: &Origin, hosts: &[String]) -> Option<&'static str> {
    let listed = host_listed(hosts, to);
    if !hosts.is_empty() && !listed {
        return Some("its host is not one the binary feature's hosts option names");
    }
    let local = from.map_or(false, loopback) && loopback(to);
    ("http" == to.scheme && !listed && !local).then_some("another origin is reached only over https")
}

// Why a file transfer may not take a redirect hop from `from` to `to`.
pub fn hop_refusal(from: &str, to: &str, upload: bool, hosts: &[String]) -> Option<&'static str> {
    let (Some(from), Some(to)) = (origin(from), origin(to)) else {
        return Some("it leaves http and https");
    };
    let scheme = scheme_refusal(Some(&from), &to);
    if scheme.is_some() || same_origin(&from, &to) {
        return scheme;
    }
    if upload && !host_listed(hosts, &to) {
        return Some("an upload never follows a redirect to another origin");
    }
    host_refusal(Some(&from), &to, hosts)
}

// Why a file transfer may not go to the URL a link states. `from` is the request
// that answered the link, where its URL can be read. An upload may go to another
// origin: the API's own answer names it.
pub fn link_refusal(ctx: &Rc<Context>, from: Option<&str>, to: &str) -> Option<&'static str> {
    let Some(at) = origin(to) else {
        return Some("it leaves http and https");
    };
    let from = from.and_then(origin);
    scheme_refusal(from.as_ref(), &at).or_else(|| {
        if url_parts(to).map_or(false, |parts| parts.credentials) {
            return Some("it holds a user name or a password");
        }
        if from.as_ref().map_or(false, |from| same_origin(from, &at)) {
            return None;
        }
        host_refusal(from.as_ref(), &at, &transfer_hosts(ctx))
    })
}

// Whether a token's match is the call's. The token that an error carries is a
// cleaned copy, its match too.
pub fn same_match(
    ctx: &Rc<Context>,
    held: &BTreeMap<String, String>,
    matched: &BTreeMap<String, String>,
) -> bool {
    let cleaned = || {
        let given = Value::map_of(matched.iter().map(|(name, value)| (name.clone(), Value::str(value))));
        crate::utility::binary::match_text(&ctx.util().clean(ctx, &given))
    };
    held == matched || *held == cleaned()
}

pub fn cross_origin(from: &str, to: &str) -> bool {
    match (origin(from), origin(to)) {
        (Some(f), Some(t)) => !same_origin(&f, &t),
        _ => true,
    }
}

pub const REDIRECT_MAX: usize = 5;
const REDIRECT_STATUS: [u16; 5] = [301, 302, 303, 307, 308];
const FILE_REDIRECT: [u16; 4] = [301, 302, 307, 308];

// A request that lifted a value under a binary name: a source, or data, null included.
pub fn carries_file(ctx: &Context) -> bool {
    ctx.sources.borrow().as_ref().map_or(false, |s| !s.is_empty())
}

// A transfer, or a request that carries a file: held to the hop rule
// whatever transport sends it.
pub fn governed(ctx: &Context) -> bool {
    transfer_of(ctx).is_some() || carries_file(ctx)
}

// One answer of a governed request, as the hop rule reads it.
pub struct HopAsk<'a> {
    pub url: &'a str,
    pub method: &'a str,
    pub status: u16,
    pub location: Option<&'a str>,
    pub hops: usize,
    pub body: bool,
    pub replayable: bool,
    // Set where the transport says it followed a redirect itself.
    pub redirected: bool,
    pub final_url: Option<&'a str>,
}

pub enum Hop {
    Answer,
    Refuse(&'static str),
    Follow { next: String, method: String, toget: bool, cross: bool },
}

// What a governed request does with an answer: takes it, refuses it, or
// asks again where it points. Every transport's hop loop asks this.
pub fn next_hop(ctx: &Rc<Context>, ask: &HopAsk) -> Hop {
    let followed = ask.final_url.map_or(false, |u| !u.is_empty() && cross_origin(ask.url, u));
    if ask.redirected || followed {
        return Hop::Refuse("the transport followed a redirect itself");
    }
    let transfer = transfer_of(ctx);
    let file = carries_file(ctx);
    let filed = transfer.is_none() && file && FILE_REDIRECT.contains(&ask.status);
    let unfollowed = |why: &'static str| if filed { Hop::Refuse(why) } else { Hop::Answer };

    let Some(location) = ask.location.filter(|l| !l.is_empty()) else {
        return unfollowed("it names no location");
    };
    if !REDIRECT_STATUS.contains(&ask.status) {
        return Hop::Answer;
    }
    if REDIRECT_MAX <= ask.hops {
        return unfollowed("it is past the redirect limit");
    }
    let joined = ureq::request("GET", ask.url)
        .request_url()
        .ok()
        .and_then(|from| from.as_url().join(location).ok());
    let Some(next) = joined.map(|u| u.to_string()) else {
        return unfollowed("its location is not a URL");
    };

    // As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
    let among = |names: &[&str]| names.iter().any(|m| ask.method.eq_ignore_ascii_case(m));
    let toget = if 303 == ask.status {
        !among(&["GET", "HEAD"])
    } else {
        among(&["POST"]) && 307 != ask.status && 308 != ask.status
    };
    let direction = match &transfer {
        Some(t) => Some(t.borrow().direction.clone()),
        None if ask.body && file => Some("write".to_string()),
        None => None,
    };
    // The body is a file, its operation's or one written by a link.
    let sends = file || (ask.body && Some("write") == direction.as_deref());
    if toget && 303 != ask.status && sends {
        return Hop::Refuse("it would send the request again without its file");
    }

    let cross = cross_origin(ask.url, &next);
    match direction {
        Some(direction) => {
            if cross {
                register_capability(ctx, &next);
            }
            let upload = "write" == direction || ask.body;
            let spent = ask.body && !toget && !ask.replayable;
            let why = hop_refusal(ask.url, &next, upload, &transfer_hosts(ctx))
                .or(if spent { Some("its body, a stream, cannot be sent again") } else { None });
            if let Some(why) = why {
                return Hop::Refuse(why);
            }
        }
        None if ask.body && cross => return Hop::Answer,
        None => {}
    }
    let method = if toget { "GET".to_string() } else { ask.method.to_string() };
    Hop::Follow { next, method, toget, cross }
}

pub fn redirect_refused(ctx: &Context, status: u16, why: &str) -> ProjectNameError {
    ctx.make_error(
        "binary_redirect_refused",
        &format!("The file transfer was answered by a redirect ({}) that it does not follow: {}.", status, why),
    )
}

// What a capability URL holds that is a secret: the whole of it, its query, and
// each value there that may be one.
pub fn capability_forms(ctx: &Rc<Context>, url: &str) -> Vec<String> {
    let rest = url.split_once("://").map_or(url, |(_, rest)| rest);
    let rest = &rest[..rest.find('#').unwrap_or(rest.len())];
    let host = rest[..rest.find(['/', '?']).unwrap_or(rest.len())].rfind('@').map_or(0, |at| at + 1);
    let mut forms = vec![url.to_string(), rest[host..].to_string()];
    if let Some((_, query)) = rest.split_once('?') {
        forms.push(query.to_string());
        for pair in query.split('&') {
            let (name, value) = pair.split_once('=').unwrap_or((pair, ""));
            let value = percent_decode(value);
            if secret_value(ctx, &percent_decode(name), &value, SECRET_LENGTH) {
                forms.push(value);
            }
        }
    }
    forms
}

// A capability URL on another origin is a secret of this call from the moment
// it is seen.
pub fn register_capability(ctx: &Rc<Context>, url: &str) {
    for form in capability_forms(ctx, url) {
        clean_add_call(ctx, &form);
    }
}

// What a link states as a header or a form field is a secret of its call too,
// but for a media type, a short word, or a number whose name does not say so.
pub fn register_stated(ctx: &Rc<Context>, stated: &[(String, String)]) {
    for (name, value) in stated {
        let held = value.split_whitespace().filter(|part| {
            let shortest = if is_number(part) { usize::MAX } else { STATED_LENGTH };
            secret_value(ctx, name, part, shortest)
        });
        let held: Vec<&str> = held.collect();
        if !held.is_empty() {
            clean_add_call(ctx, value);
            held.iter().for_each(|part| clean_add_call(ctx, part));
        }
    }
}

// Digits, with or without a fraction.
pub fn is_number(text: &str) -> bool {
    let (whole, part) = text.split_once('.').unwrap_or((text, "0"));
    [whole, part].iter().all(|run| !run.is_empty() && run.bytes().all(|b| b.is_ascii_digit()))
}

// By its name, or as text too long for a word. A signed URL states plain values
// too, such as `host` and `3600`, which a mask would hide wherever they occur.
fn secret_value(ctx: &Rc<Context>, name: &str, value: &str, shortest: usize) -> bool {
    clean_key(ctx, name)
        || (shortest <= value.chars().count()
            && !value.contains(char::is_whitespace)
            && !MEDIA_TYPE.iter().any(|kind| value.starts_with(kind)))
}

// A URL as its parts: what an origin check reads.
pub struct UrlParts {
    pub href: String,
    pub scheme: String,
    pub hostname: String,
    pub host: String,
    pub credentials: bool,
}

impl UrlParts {
    pub fn origin(&self) -> String {
        format!("{}://{}", self.scheme, self.host)
    }
}

pub fn url_parts(text: &str) -> Option<UrlParts> {
    let parsed = ureq::request("GET", text).request_url().ok()?;
    let url = parsed.as_url();
    let hostname = url.host_str()?.to_ascii_lowercase();
    let host = match url.port() {
        Some(port) => format!("{}:{}", hostname, port),
        None => hostname.clone(),
    };
    Some(UrlParts {
        href: url.to_string(),
        scheme: url.scheme().to_string(),
        hostname,
        host,
        credentials: !url.username().is_empty() || url.password().is_some(),
    })
}

// Where a Location leads from the URL that answered with it.
pub fn join_url(base: &str, location: &str) -> Option<String> {
    let from = ureq::request("GET", base).request_url().ok()?;
    from.as_url().join(location).ok().map(|u| u.to_string())
}

// A Location an answer gives on another origin than the request's names a
// resource there, such as an upload session: a capability from the moment
// the answer arrives.
pub fn register_location(ctx: &Rc<Context>, requested: &str, headers: &Value) {
    let location = header_value(headers, "location");
    if location.is_empty() {
        return;
    }
    if let Some(to) = join_url(requested, &location) {
        if cross_origin(requested, &to) {
            register_capability(ctx, &to);
        }
    }
}

pub fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if b'%' == bytes[i] {
            if let Some(b) = text.get(i + 1..i + 3).and_then(|hex| u8::from_str_radix(hex, 16).ok()) {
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
    let name = feature_option(ctx, "idempotency", "header")
        .as_str()
        .filter(|s| !s.is_empty())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_else(|| "idempotency-key".to_string());
    match getp(fetchdef, "headers") {
        Value::Map(m) => m.borrow().keys().any(|k| k.eq_ignore_ascii_case(&name)),
        _ => false,
    }
}

/// The error of a request that failed and cannot go again, with its failure as
/// the cause.
pub fn body_spent(ctx: &Context, out: &Result<Value, ProjectNameError>, again: &str) -> ProjectNameError {
    let (failed, cause) = match out {
        Err(e) => (e.msg.clone(), e.clone()),
        Ok(res) => {
            let status = match getp(res, "status") {
                Value::Num(n) => n as i64,
                _ => -1,
            };
            let mut failure = ProjectNameError::new("request_status", &format!("status {}", status));
            failure.status = status;
            (format!("status {}", status), failure)
        }
    };
    let mut err = ctx.make_error(
        "binary_source_spent",
        &format!(
            "The request failed ({}) and is not {}: its body is a stream, which cannot be sent again.",
            failed, again
        ),
    );
    err.cause = Some(Rc::new(cause));
    err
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

const PIECE: usize = 65536;
// How often a wait looks at a signal, which nothing else can tell of.
const WATCH: Duration = Duration::from_millis(20);

/// An answer whose body is still to be read.
pub struct Answer {
    pub status: u16,
    pub status_text: String,
    pub headers: Vec<(String, String)>,
    pub body: Box<dyn Read>,
}

impl Answer {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter().find(|(known, _)| known.eq_ignore_ascii_case(name)).map(|(_, value)| value.as_str())
    }
}

impl From<ureq::Response> for Answer {
    fn from(resp: ureq::Response) -> Answer {
        let Head { status, status_text, headers } = Head::of(&resp);
        Answer { status, status_text, headers, body: resp.into_reader() }
    }
}

struct Head {
    status: u16,
    status_text: String,
    headers: Vec<(String, String)>,
}

impl Head {
    fn of(resp: &ureq::Response) -> Head {
        let text = |name: String| resp.header(&name).map(|value| (name.clone(), value.to_string()));
        Head {
            status: resp.status(),
            status_text: resp.status_text().to_string(),
            headers: resp.headers_names().into_iter().filter_map(text).collect(),
        }
    }
}

/// A server may refuse a write that does not state its body's length.
pub fn send_bare(req: ureq::Request) -> Result<ureq::Response, ureq::Error> {
    if matches!(req.method(), "POST" | "PUT" | "PATCH") {
        req.send_bytes(&[])
    } else {
        req.call()
    }
}

// What the thread of an exchange tells that of its call.
enum Told {
    Moved,
    Want,
    Head(Head),
    Lost(String),
    Piece(std::io::Result<Vec<u8>>),
}

enum Silence {
    Lapsed,
    Stopped,
    Gone,
}

struct Watch {
    signals: Vec<Value>,
    cancel: Option<Arc<AtomicBool>>,
    over: Option<Rc<Cell<bool>>>,
}

impl Watch {
    fn of(ctx: &Context) -> Watch {
        let own = ctx.transfer();
        let mut signals = vec![ctx.ctrl.borrow().borrow().signal.clone()];
        signals.extend(own.as_ref().and_then(|own| own.borrow().signal.clone()));
        signals.retain(|signal| matches!(signal, Value::Func(_)));
        Watch {
            signals,
            cancel: own.and_then(|own| own.borrow().cancel.clone()),
            over: transfer_of(ctx).and_then(|transfer| transfer.borrow().over.clone()),
        }
    }

    fn stopped(&self) -> bool {
        self.cancel.as_ref().map_or(false, |flag| flag.load(Ordering::SeqCst)) || self.signals.iter().any(cancelled)
    }

    // The thread's next word, for which there are `ms` from `since`, or all the time where 0.
    fn hear(&self, told: &Receiver<Told>, ms: u64, since: Instant) -> Result<Told, Silence> {
        let asleep = self.cancel.is_none() && self.signals.is_empty();
        loop {
            if self.stopped() {
                return Err(Silence::Stopped);
            }
            let left = if 0 < ms {
                Duration::from_millis(ms).saturating_sub(since.elapsed())
            } else {
                Duration::MAX
            };
            match told.recv_timeout(if asleep { left } else { left.min(WATCH) }) {
                Ok(told) => return Ok(told),
                Err(RecvTimeoutError::Disconnected) => return Err(Silence::Gone),
                Err(RecvTimeoutError::Timeout) if asleep || left <= WATCH => {
                    self.over.iter().for_each(|over| over.set(true));
                    return Err(Silence::Lapsed);
                }
                Err(RecvTimeoutError::Timeout) => {}
            }
        }
    }
}

// Runs one exchange of a file transfer under its connect and idle limits:
// connect until the first byte moves either way, then idle from each byte to
// the next. ureq has one limit for all that a connection reads, and none on one
// of its pool, so the exchange has a thread of its own, which takes the body
// from the call's and gives it the answer's as it is asked for.
pub fn timed_transfer(
    ctx: &Context,
    req: ureq::Request,
    mut body: Option<&mut dyn Read>,
    (connect, idle): (u64, u64),
) -> Result<Answer, ProjectNameError> {
    let lost = |why: String| ProjectNameError::new("fetch_transport", &why);
    let (give, given) = channel();
    let (tell, told) = channel();
    let bodied = body.is_some();
    std::thread::Builder::new()
        .spawn(move || exchange(req, bodied, &tell, &given))
        .map_err(|e| lost(e.to_string()))?;

    let watch = Watch::of(ctx);
    let (mut kind, mut ms, mut since) = ("connect", connect, Instant::now());
    loop {
        match watch.hear(&told, ms, since) {
            Ok(Told::Want) => {
                let mut piece = vec![0; PIECE];
                let read = body.as_mut().map_or(Ok(0), |body| body.read(&mut piece));
                let n = read.map_err(|e| sdk_error(&e).unwrap_or_else(|| lost(e.to_string())))?;
                piece.truncate(n);
                if 0 < n {
                    (kind, ms) = ("idle", idle);
                }
                // A thread that has ended says so itself.
                let _ = give.send(piece);
            }
            Ok(Told::Head(Head { status, status_text, headers })) => {
                let lapse = timeout_error(ctx, "idle", idle);
                let body = TickingReader { give, told, watch, idle, lapse, over: None, piece: Vec::new(), at: 0, ended: false };
                return Ok(Answer { status, status_text, headers, body: Box::new(body) });
            }
            Ok(Told::Lost(why)) => return Err(lost(why)),
            Ok(Told::Moved) | Ok(Told::Piece(_)) => {}
            Err(Silence::Lapsed) => return Err(timeout_error(ctx, kind, ms)),
            Err(Silence::Stopped) => return Err(aborted()),
            Err(Silence::Gone) => return Err(lost("the request ended without an answer".to_string())),
        }
        if "idle" == kind {
            since = Instant::now();
        }
    }
}

fn exchange(req: ureq::Request, bodied: bool, tell: &Sender<Told>, given: &Receiver<Vec<u8>>) {
    let sent = if bodied {
        req.send(Given { tell, given, piece: Vec::new(), at: 0 })
    } else {
        send_bare(req)
    };
    let resp = match sent {
        Ok(resp) | Err(ureq::Error::Status(_, resp)) => resp,
        Err(e) => {
            let _ = tell.send(Told::Lost(e.to_string()));
            return;
        }
    };
    if tell.send(Told::Head(Head::of(&resp))).is_err() {
        return;
    }
    let mut body = resp.into_reader();
    while let Ok(mut piece) = given.recv() {
        piece.resize(PIECE, 0);
        let read = loop {
            match body.read(&mut piece) {
                Err(e) if std::io::ErrorKind::Interrupted == e.kind() => {}
                read => break read,
            }
        };
        let last = !matches!(read, Ok(n) if 0 < n);
        let piece = read.map(|n| {
            piece.truncate(n);
            piece
        });
        if tell.send(Told::Piece(piece)).is_err() || last {
            return;
        }
    }
}

// A request's body as the call's thread gives it. ureq reads on once it has
// written what it read before.
struct Given<'a> {
    tell: &'a Sender<Told>,
    given: &'a Receiver<Vec<u8>>,
    piece: Vec<u8>,
    at: usize,
}

impl Read for Given<'_> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let gone = || std::io::Error::from(std::io::ErrorKind::BrokenPipe);
        if self.at < self.piece.len() {
            self.tell.send(Told::Moved).map_err(|_| gone())?;
        } else {
            self.tell.send(Told::Want).map_err(|_| gone())?;
            self.piece = self.given.recv().map_err(|_| gone())?;
            self.at = 0;
        }
        let n = (&self.piece[self.at..]).read(buf)?;
        self.at += n;
        Ok(n)
    }
}

// An answer's body, whose idle limit runs only while a read of it waits on
// the network. Nothing is read after a limit or the signal has ended it.
struct TickingReader {
    give: Sender<Vec<u8>>,
    told: Receiver<Told>,
    watch: Watch,
    idle: u64,
    lapse: ProjectNameError,
    over: Option<ProjectNameError>,
    piece: Vec<u8>,
    at: usize,
    ended: bool,
}

impl Read for TickingReader {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if let Some(over) = &self.over {
            return Err(io_error(over.clone()));
        }
        if self.at == self.piece.len() && !self.ended {
            let _ = self.give.send(std::mem::take(&mut self.piece));
            self.at = 0;
            self.piece = match self.watch.hear(&self.told, self.idle, Instant::now()) {
                Ok(Told::Piece(piece)) => piece?,
                Err(Silence::Lapsed) => return Err(io_error(self.over.insert(self.lapse.clone()).clone())),
                Err(Silence::Stopped) => return Err(io_error(self.over.insert(aborted()).clone())),
                _ => return Err(std::io::ErrorKind::BrokenPipe.into()),
            };
            self.ended = self.piece.is_empty();
        }
        let n = (&self.piece[self.at..]).read(buf)?;
        self.at += n;
        Ok(n)
    }
}

// What a transfer moved, for a record of it; never the bytes themselves. A
// stream handed to the caller is read after the record: it has no count.
pub struct Moved {
    pub slot: String,
    pub direction: String,
    pub bytes: Option<u64>,
    pub linked: bool,
}

pub fn transfer_moved(ctx: &Rc<Context>) -> Option<Moved> {
    let transfer = ctx.transfer()?;
    let t = transfer.borrow();
    let moved = |bytes| {
        Some(Moved { slot: t.slot.clone(), direction: t.direction.clone(), bytes, linked: t.linked })
    };
    if t.streamed {
        return moved(None);
    }
    let bytes = if 0 < t.attempt || 0 < t.count {
        t.count
    } else if "read" == t.direction {
        t.bytes.as_ref().map(|b| b.len() as u64).unwrap_or(0)
    } else {
        let spec = ctx.spec.borrow().clone();
        spec.map(|s| crate::utility::media::body_bytes(&s.borrow().body).map(|b| b.len() as u64).unwrap_or(0))
            .unwrap_or(0)
    };
    moved(Some(bytes))
}

// What a simulated answer holds where it has no body of its own. It is no
// file, so no fault strikes it.
pub const STAND_IN: &[u8] = b"not-used";

// Faults inside an answer's body, for a simulated network: the body fails
// after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
// applies to the next `times` answers (default 1) to a file transfer that
// have a 2xx status and a body of bytes or a stream; any other answer passes
// untouched and leaves the count as it was.
pub struct BodyFaults {
    spec: Value,
    left: std::cell::RefCell<Vec<(&'static str, u64)>>,
    sleep: Rc<dyn Fn(u64)>,
}

pub fn body_faults(spec: &Value, sleep: Rc<dyn Fn(u64)>) -> Rc<BodyFaults> {
    let left = ["cut", "stall", "corrupt"]
        .iter()
        .map(|kind| {
            let fault = getp(spec, kind);
            (*kind, if fault.is_nullish() { 0 } else { numeric_option(&getp(&fault, "times"), 1, 0) })
        })
        .collect();
    Rc::new(BodyFaults { spec: spec.clone(), left: std::cell::RefCell::new(left), sleep })
}

impl BodyFaults {
    pub fn apply(
        &self,
        ctx: &Rc<Context>,
        fetchdef: &Value,
        got: Result<Value, ProjectNameError>,
    ) -> Result<Value, ProjectNameError> {
        let res = got?;
        let transfer = transfer_of(ctx).is_some() || !getp(fetchdef, "transfer").is_nullish();
        let status = match getp(&res, "status") {
            Value::Num(n) => n,
            _ => 0.0,
        };
        let listed = crate::utility::media::body_bytes(&getp(&res, "body"))
            .filter(|bytes| matches!(getp(&res, "body"), Value::List(_)) && STAND_IN != bytes.as_slice());
        let bodied = ctx.stream_in.borrow().is_some() || listed.is_some();
        if !matches!(self.spec, Value::Map(_)) || !transfer || !bodied || !(200.0..300.0).contains(&status) {
            return Ok(res);
        }
        let mut apply: Vec<&'static str> = Vec::new();
        for (kind, n) in self.left.borrow_mut().iter_mut() {
            if 0 < *n {
                *n -= 1;
                apply.push(kind);
            }
        }
        if apply.is_empty() {
            return Ok(res);
        }
        let inner: Box<dyn Read> = match ctx.stream_in.borrow_mut().take() {
            Some(stream) => stream,
            None => Box::new(std::io::Cursor::new(listed.unwrap_or_default())),
        };
        let mark = |kind: &str, key: &str| {
            apply.contains(&kind).then(|| numeric_option(&getp(&getp(&self.spec, kind), key), 0, 0))
        };
        let stall = mark("stall", "after").map(|after| (after, mark("stall", "ms").unwrap_or(0)));
        *ctx.stream_in.borrow_mut() = Some(Box::new(Faulty {
            inner,
            at: 0,
            cut: mark("cut", "after"),
            stall,
            stalled: false,
            corrupt: mark("corrupt", "at"),
            sleep: self.sleep.clone(),
        }));
        Ok(res)
    }
}

// Each read stops at the next mark, so a cut or a stall falls on its byte
// whatever the chunking.
struct Faulty {
    inner: Box<dyn Read>,
    at: u64,
    cut: Option<u64>,
    stall: Option<(u64, u64)>,
    stalled: bool,
    corrupt: Option<u64>,
    sleep: Rc<dyn Fn(u64)>,
}

impl Read for Faulty {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if let Some(cut) = self.cut.filter(|c| *c <= self.at) {
            return Err(io_error(ProjectNameError::new(
                "netsim_cut",
                &format!("Simulated connection cut after {} bytes", cut),
            )));
        }
        let mut limit = buf.len() as u64;
        if let Some(cut) = self.cut {
            limit = limit.min(cut - self.at);
        }
        if let Some((after, ms)) = self.stall.filter(|_| !self.stalled) {
            if after <= self.at {
                self.stalled = true;
                (self.sleep)(ms);
            } else {
                limit = limit.min(after - self.at);
            }
        }
        let n = self.inner.read(&mut buf[..limit as usize])?;
        if let Some(c) = self.corrupt.filter(|c| self.at <= *c && *c < self.at + n as u64) {
            buf[(c - self.at) as usize] ^= 0xff;
        }
        self.at += n as u64;
        Ok(n)
    }
}
