use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{call_vfn, get_str, getp, getpath, ja, jo, now_ms, setp};
use crate::core::types::{Feature, FetcherFn};
use crate::feature::support::*;
use crate::utility::clean;
use crate::utility::make_options::{digest_refusal, uncarried_digest};
use crate::utility::option::{auth_scheme, entry, held, option, path, slot_id, slot_option, DERIVED};
use crate::utility::voxgigstruct::Value;

pub mod crypto;

// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.
pub struct HmacFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,
}

impl HmacFeature {
    pub fn new() -> HmacFeature {
        HmacFeature {
            name: "hmac".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
        }
    }
}

impl Default for HmacFeature {
    fn default() -> HmacFeature {
        HmacFeature::new()
    }
}

impl Feature for HmacFeature {
    fn name(&self) -> String {
        self.name.clone()
    }
    fn active(&self) -> bool {
        self.active
    }
    fn add_options(&self) -> Option<Value> {
        self.add_opts.clone()
    }

    fn init(&mut self, ctx: &Rc<Context>, options: &Value) {
        self.options = options.clone();
        self.active = fopt_bool(options, "active", false);

        if !self.active {
            return;
        }

        // The client's `_hmac` record, on the context every call shares.
        let shared = ctx.shared.borrow().clone();
        if !matches!(getp(&shared, "hmac"), Value::Map(_)) {
            setp(&shared, "hmac", jo(vec![("signed", Value::Num(0.0)), ("refused", Value::Num(0.0))]));
        }
        let record = getp(&shared, "hmac");

        let format = match signing_format(ctx) {
            Some(format) => format,
            None => return,
        };

        // The signature's header is masked by its name, as a credential header is.
        let header = text(&format, "header");
        if !clean::clean_secret(ctx, &header, "") {
            if let Value::List(keys) = getp(&ctx.cleancfg.borrow(), "keys") {
                keys.borrow_mut().push(Value::str(header.replace(['-', '_'], "")));
            }
        }

        // The base transport asks it to sign each redirect hop it follows itself.
        if let Some(client) = ctx.client() {
            let (record, format) = (record.clone(), format.clone());
            *client.signer.borrow_mut() =
                Some(Rc::new(move |ctx2, url, fetchdef| sign(&record, &format, ctx2, url, fetchdef)));
        }

        let util = ctx.util();
        let inner: FetcherFn = util.fetcher.borrow().clone();

        *util.fetcher.borrow_mut() = Rc::new(move |ctx2, url, fetchdef| {
            let signed = sign(&record, &format, ctx2, url, fetchdef)?;
            inner(ctx2, url, &signed)
        });
    }
}

/// The chosen scheme's format, as the signer holds it; none where the client
/// authenticates some other way.
pub fn signing_format(ctx: &Context) -> Option<Value> {
    let scheme = match held(ctx, &DERIVED.scheme) {
        scheme @ Value::Map(_) if Value::Bool(false) != option(ctx, entry("auth.active")) => scheme,
        _ => auth_scheme(ctx),
    };
    if Some("hmac".to_string()) != get_str(&scheme, "kind") {
        return None;
    }
    Some(getp(&scheme, "hmac"))
}

// Where a caller sets the option a slot of the scheme reads.
fn slot_path(scheme: &Value, slot: &str) -> String {
    path(&slot_id(scheme, Some(slot)).unwrap_or_else(|| slot.to_string()))
}

fn sign(
    record: &Value,
    format: &Value,
    ctx: &Rc<Context>,
    url: &str,
    fetchdef: &Value,
) -> Result<Value, ProjectNameError> {
    let testmode = Value::Bool(true) == option(ctx, &DERIVED.testmode);

    let held = match getp(&ctx.shared.borrow(), "secrets") {
        f @ Value::Func(_) => call_vfn(&f, &ja(vec![Value::str("credential")])),
        _ => Value::Noval,
    };
    let scheme = auth_scheme(ctx);
    let secret = slot_option(ctx, &scheme, Some("secret"));
    let id = if filled(&held) { held } else { slot_option(ctx, &scheme, Some("id")) };
    if !filled(&id) || !filled(&secret) {
        if testmode {
            return Ok(fetchdef.clone());
        }
        return Err(refuse(record, ctx, "hmac_credential", &format!(
            "the hmac scheme signs with the {} and {} options, and {} is not set",
            slot_path(&scheme, "id"), slot_path(&scheme, "secret"),
            slot_path(&scheme, if filled(&id) { "secret" } else { "id" }))));
    }

    if let Some(digest) = uncarried_digest(&scheme) {
        let sdkname = get_str(&getp(&ctx.config.borrow(), "main"), "name").unwrap_or_else(|| "SDK".to_string());
        return Err(refuse(record, ctx, "hmac_digest", &digest_refusal(&sdkname, &text(&scheme, "name"), &digest)));
    }

    let decode = text(format, "decode");
    let key = match key_bytes(&secret, &decode) {
        Some(key) => key,
        None => {
            return Err(refuse(record, ctx, "hmac_secret", &format!("the {} option is not {}",
                slot_path(&scheme, "secret"), decode)))
        }
    };

    let sign_parts = parts(format, "sign");
    let value_parts = parts(format, "value");
    let hashed = sign_parts.iter().chain(value_parts.iter()).any(|p| "bodyhash" == p);
    let body = if hashed { body_bytes(ctx, fetchdef) } else { Ok(Vec::new()) };
    let body = match body {
        Ok(body) => body,
        Err(kind) => {
            return Err(refuse(record, ctx, "hmac_body", &format!(
                "the hmac scheme hashes the body it signs, and a {} body cannot be hashed without buffering it",
                kind)));
        }
    };

    // The seams pin a signature in test mode alone.
    let (now, nonce) = if testmode {
        (option(ctx, entry("system.now")), option(ctx, entry("system.nonce")))
    } else {
        (Value::Noval, Value::Noval)
    };
    let (host, path, search) = split_url(url);
    let nonce = match nonce {
        Value::Str(s) => s,
        _ => {
            let mut bytes = vec![0u8; nonce_size(&getpath(&["nonce", "bytes"], format))];
            getrandom::getrandom(&mut bytes).expect("no source of random bytes for an hmac nonce");
            encode(&bytes, &text(&getp(format, "nonce"), "output"))
        }
    };
    let ms = match now {
        Value::Num(n) => (n * 1000.0) as i64,
        _ => now_ms(),
    };

    let mut values: Vec<(&str, String)> = vec![
        ("method", text(fetchdef, "method").to_uppercase()),
        ("path", if "path+query" == text(format, "path") { path.clone() + &search } else { path.clone() }),
        ("query", search.trim_start_matches('?').to_string()),
        ("host", host),
        // ureq's send_bytes adds no type, so the header given is the type sent.
        ("contenttype", header_value(&getp(fetchdef, "headers"), "content-type")),
        ("nonce", nonce),
        ("timestamp", stamp(ms, &text(format, "time"))),
        ("bodyhash", if hashed {
            encode(&digest(&body), &text(&getp(format, "body"), "output"))
        } else {
            String::new()
        }),
        ("id", match id { Value::Str(s) => s, _ => String::new() }),
    ];
    let signature = encode(&hmac(&key, fill(&sign_parts, &values).as_bytes()), &text(format, "output"));
    values.push(("signature", signature));

    track(record, "signed");
    Ok(with_header(fetchdef, &text(format, "header"), &fill(&value_parts, &values)))
}

fn refuse(record: &Value, ctx: &Rc<Context>, code: &str, why: &str) -> ProjectNameError {
    track(record, "refused");
    clean::clean_error(ctx, ctx.make_error(code, why))
}

fn track(record: &Value, outcome: &str) {
    let n = match getp(record, outcome) {
        Value::Num(n) => n,
        _ => 0.0,
    };
    setp(record, outcome, Value::Num(n + 1.0));
}

fn text(val: &Value, key: &str) -> String {
    get_str(val, key).unwrap_or_default()
}

fn filled(value: &Value) -> bool {
    matches!(value, Value::Str(s) if !s.is_empty())
}

fn parts(format: &Value, key: &str) -> Vec<String> {
    match getp(format, key) {
        Value::List(l) => l.borrow().iter().map(|p| match p {
            Value::Str(s) => s.clone(),
            _ => String::new(),
        }).collect(),
        _ => Vec::new(),
    }
}

fn fill(parts: &[String], values: &[(&str, String)]) -> String {
    parts.iter().enumerate().map(|(i, part)| {
        if 0 == i % 2 {
            part.clone()
        } else {
            values.iter().find(|(k, _)| k == part).map(|(_, v)| v.clone()).unwrap_or_default()
        }
    }).collect()
}

fn nonce_size(bytes: &Value) -> usize {
    match bytes {
        Value::Num(n) if *n >= 1.0 => *n as usize,
        _ => 16,
    }
}

fn header_value(headers: &Value, name: &str) -> String {
    match headers {
        Value::Map(m) => m.borrow().iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| match v {
                Value::Str(s) => s.clone(),
                _ => String::new(),
            })
            .unwrap_or_default(),
        _ => String::new(),
    }
}

// The bytes the transport sends, or the kind of a body it would have to buffer.
fn body_bytes(ctx: &Rc<Context>, fetchdef: &Value) -> Result<Vec<u8>, &'static str> {
    let body = getp(fetchdef, "body");
    // A plan is sent as the transport reads it; the fetch definition holds only its description.
    if ctx.plan.borrow().is_some() {
        return Err("stream");
    }
    if let Value::Func(_) = body {
        return Err("stream");
    }
    let kind = getpath(&["body", "kind"], &ctx.point.borrow());
    if matches!(kind, Value::Str(ref k) if k.as_str() == "multipart")
        || header_value(&getp(fetchdef, "headers"), "content-type").to_ascii_lowercase().starts_with("multipart/")
    {
        return Err("multipart");
    }
    match body {
        Value::Noval | Value::Null => Ok(Vec::new()),
        Value::Str(s) => Ok(s.into_bytes()),
        other => Ok(crate::utility::media::body_bytes(&other)
            .unwrap_or_else(|| {
                let compact = crate::utility::voxgigstruct::JsonFlags { indent: 0, offset: 0 };
                crate::utility::voxgigstruct::jsonify(&other, Some(&compact)).into_bytes()
            })),
    }
}

fn key_bytes(secret: &Value, decode: &str) -> Option<Vec<u8>> {
    let secret = match secret {
        Value::Str(s) => s.as_str(),
        _ => return None,
    };
    match decode {
        "hex" => {
            if secret.is_empty() || 0 != secret.len() % 2 || !secret.bytes().all(|b| b.is_ascii_hexdigit()) {
                return None;
            }
            (0..secret.len()).step_by(2).map(|i| u8::from_str_radix(&secret[i..i + 2], 16).ok()).collect()
        }
        "base64" => unbase64(secret),
        _ => Some(secret.as_bytes().to_vec()),
    }
}

const B64: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

fn unbase64(text: &str) -> Option<Vec<u8>> {
    // As lenient as atob: padding may be left off, never misplaced.
    let raw = text.trim_end_matches('=').as_bytes();
    if 1 == raw.len() % 4 || 2 < text.len() - raw.len() {
        return None;
    }
    let mut out = Vec::with_capacity(raw.len() * 3 / 4);
    let (mut acc, mut bits) = (0u32, 0u32);
    for b in raw {
        acc = (acc << 6) | B64.iter().position(|c| c == b)? as u32;
        bits += 6;
        if 8 <= bits {
            bits -= 8;
            out.push((acc >> bits) as u8);
        }
    }
    Some(out)
}

fn encode(bytes: &[u8], output: &str) -> String {
    if "hex" == output {
        return crypto::hex(bytes);
    }
    let b64 = clean::base64_encode(bytes);
    if "base64url" == output {
        b64.replace('+', "-").replace('/', "_").trim_end_matches('=').to_string()
    } else {
        b64
    }
}

fn stamp(ms: i64, time: &str) -> String {
    match time {
        "unixms" => ms.to_string(),
        "iso" => iso(ms),
        _ => ms.div_euclid(1000).to_string(),
    }
}

// The instant as JavaScript's toISOString writes it, in UTC.
fn iso(ms: i64) -> String {
    let days = ms.div_euclid(86_400_000);
    let rem = ms.rem_euclid(86_400_000);
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + if month <= 2 { 1 } else { 0 };
    format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z", year, month, day,
        rem / 3_600_000, rem / 60_000 % 60, rem / 1000 % 60, rem % 1000)
}

// The request's host, path and query, the query with its `?`; a bare path has no host.
fn split_url(url: &str) -> (String, String, String) {
    let url = url.split('#').next().unwrap_or("");
    let (host, rest) = match url.find("://") {
        Some(at) => {
            let after = &url[at + 3..];
            let end = after.find(['/', '?']).unwrap_or(after.len());
            (after[..end].to_string(), &after[end..])
        }
        None => (String::new(), url),
    };
    let (path, query) = match rest.find('?') {
        Some(q) => (&rest[..q], &rest[q..]),
        None => (rest, ""),
    };
    let path = if path.is_empty() { "/" } else { path };
    (host, path.to_string(), if "?" == query { String::new() } else { query.to_string() })
}

fn digest(data: &[u8]) -> Vec<u8> {
    crypto::sha256(data).to_vec()
}

/// HMAC-SHA256: the one digest the vendored crypto carries.
pub fn hmac(key: &[u8], data: &[u8]) -> Vec<u8> {
    crypto::hmac(key, data).to_vec()
}

// A copy, so the signature never lands in the spec a later attempt starts from.
fn with_header(fetchdef: &Value, name: &str, value: &str) -> Value {
    let out = Value::empty_map();
    if let Value::Map(m) = fetchdef {
        for (k, v) in m.borrow().iter() {
            setp(&out, k, v.clone());
        }
    }
    let headers = Value::empty_map();
    if let Value::Map(m) = getp(fetchdef, "headers") {
        for (k, v) in m.borrow().iter() {
            if !k.eq_ignore_ascii_case(name) {
                setp(&headers, k, v.clone());
            }
        }
    }
    setp(&headers, name, Value::str(value));
    setp(&out, "headers", headers);
    out
}
