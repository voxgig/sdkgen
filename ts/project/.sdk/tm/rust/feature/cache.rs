
use std::cell::RefCell;
use std::collections::hash_map::RandomState;
use std::collections::HashMap;
use std::hash::{BuildHasher, Hash, Hasher};
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{call_json, get_str, getp, jo, json_thunk, setp};
use crate::core::response::has_body;
use crate::core::types::{Feature, FetcherFn};
use crate::feature::support::*;
use crate::utility::jsonparse::json_parse;
use crate::utility::media::{bytes_value, is_json_media, is_unread_text, json_text};
use crate::utility::origin::bare_of;
use crate::utility::prepare_headers::header_text;
use crate::utility::transfer::STAND_IN;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::{JsonFlags, Value};

pub struct CacheSnapshot {
    url: String,
    status: i64,
    status_text: String,
    headers: Value,
    text: Option<String>,
    empty: bool,
    // The body, where it is these values rather than the text.
    data: Option<Value>,
}

pub struct CacheEntry {
    expiry: i64,
    scope: String,
    size: usize,
    snapshot: Rc<CacheSnapshot>,
}

#[derive(Default)]
pub struct CacheTrack {
    store: HashMap<String, CacheEntry>,
    order: Vec<String>,
    // The sizes of the store's entries together.
    pub size: usize,
    // No HMAC in std: SipHash under this client's random keys separates
    // header sets within one store without holding a header value. It is not
    // a cryptographic commitment.
    secret: RandomState,

    // Activity tracking (mirrors the ts client._cache record).
    pub hit: i64,
    pub miss: i64,
    pub bypass: i64,
}

pub struct CacheFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,
    pub track: Rc<RefCell<CacheTrack>>,
}

impl CacheFeature {
    pub fn new() -> CacheFeature {
        CacheFeature {
            name: "cache".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            track: Rc::new(RefCell::new(CacheTrack::default())),
        }
    }
}

impl Feature for CacheFeature {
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

        let util = ctx.util();
        let inner: FetcherFn = util.fetcher.borrow().clone();
        let track = self.track.clone();
        let options = options.clone();

        // A request to another origin is not the API's to keep.
        *util.fetcher.borrow_mut() = Rc::new(move |ctx2, url, fetchdef| {
            if bare_of(ctx2, url, fetchdef).is_some() {
                return inner(ctx2, url, fetchdef);
            }
            through(&track, &options, ctx2, url, fetchdef, &inner)
        });
    }
}

fn through(
    track: &Rc<RefCell<CacheTrack>>,
    options: &Value,
    ctx: &Rc<Context>,
    url: &str,
    fetchdef: &Value,
    inner: &FetcherFn,
) -> Result<Value, ProjectNameError> {
    let method = get_str(fetchdef, "method")
        .filter(|m| !m.is_empty())
        .unwrap_or_else(|| "GET".to_string())
        .to_uppercase();

    let methods = fopt_str_list(options, "methods").unwrap_or_else(|| vec!["GET".to_string()]);
    let cacheable = methods.iter().any(|m| m.to_uppercase() == method);
    if !cacheable {
        let out = inner(ctx, url, fetchdef);
        if method != "GET" && method != "HEAD" {
            invalidate(&mut track.borrow_mut(), url);
        }
        return out;
    }

    // A link to a file is good for a while, and may be good once: a stored one
    // would answer the call that asks for a fresh one.
    if !getp(&ctx.point.borrow(), "links").is_nullish() {
        track.borrow_mut().bypass += 1;
        return inner(ctx, url, fetchdef);
    }

    let key = format!(
        "{} {} {}",
        method,
        url,
        digest(&track.borrow().secret, ctx, &getp(fetchdef, "headers"))
    );
    let now = fopt_now(options)();

    let hit = {
        let mut t = track.borrow_mut();
        let found = t.store.get(&key).map(|e| (e.expiry, e.snapshot.clone()));
        match found {
            Some((expiry, snap)) if expiry > now => {
                t.hit += 1;
                Some(snap)
            }
            Some(_) => {
                drop_entry(&mut t, &key);
                None
            }
            None => None,
        }
    };
    if let Some(snap) = hit {
        return Ok(replay(&snap, body(&snap)));
    }

    let out = inner(ctx, url, fetchdef);

    if let Ok(res) = &out {
        // No text where the store may hold no entry.
        let size_max = if fopt_int(options, "max", 256) < 1 {
            -1.0
        } else {
            fopt_num(&fopt_map(options, "size"), "max", 33554432.0)
        };
        let ttl = if storable(res, size_max) {
            lifetime(&getp(res, "headers"), fopt_int(options, "ttl", 5000))
        } else {
            0
        };
        if ttl > 0 {
            let (snap, data) = snapshot(res);
            let snap = Rc::new(snap);
            let size = size_of(&snap);
            let mut t = track.borrow_mut();
            if size_max < size as f64 {
                t.bypass += 1;
            } else {
                let entry = CacheEntry {
                    expiry: now + ttl,
                    scope: url_scope(url),
                    size,
                    snapshot: snap.clone(),
                };
                put(&mut t, options, key, entry, size_max);
                t.miss += 1;
            }
            return Ok(replay(&snap, data));
        }
    }

    track.borrow_mut().bypass += 1;
    out
}

// A header that a feature writes anew for each call is no part of the request.
fn digest(secret: &RandomState, ctx: &Rc<Context>, headers: &Value) -> String {
    let percall = percall(ctx);
    let mut pairs: Vec<(String, String)> = Vec::new();
    if let Value::Map(hm) = headers {
        for (k, v) in hm.borrow().iter() {
            if percall.iter().any(|name| name.as_str() == Some(k.as_str())) {
                continue;
            }
            if !v.is_nullish() {
                pairs.push((k.to_lowercase(), header_text(k, v)));
            }
        }
    }
    pairs.sort();
    let mut hasher = secret.build_hasher();
    for (k, v) in &pairs {
        format!("{}:{}\n", k, v).hash(&mut hasher);
    }
    format!("{:016x}", hasher.finish())
}

fn invalidate(t: &mut CacheTrack, url: &str) {
    let path = url_scope(url);
    let collection = url_parent(&path);
    let dropped: Vec<String> = t
        .store
        .iter()
        .filter(|(_, e)| scope_under(&e.scope, &path) || e.scope == collection)
        .map(|(k, _)| k.clone())
        .collect();
    for key in dropped {
        drop_entry(t, &key);
    }
}

// The oldest entries go first.
fn put(t: &mut CacheTrack, options: &Value, key: String, entry: CacheEntry, size_max: f64) {
    drop_entry(t, &key);
    let max = fopt_int(options, "max", 256) as usize;
    while !t.order.is_empty()
        && (t.store.len() >= max || size_max < (t.size + entry.size) as f64)
    {
        let oldest = t.order[0].clone();
        drop_entry(t, &oldest);
    }
    t.size += entry.size;
    t.order.push(key.clone());
    t.store.insert(key, entry);
}

fn drop_entry(t: &mut CacheTrack, key: &str) {
    if let Some(entry) = t.store.remove(key) {
        t.size -= entry.size;
        t.order.retain(|k| k != key);
    }
}

// The configured ttl capped by the response's Cache-Control; zero when the
// response may not be stored.
fn lifetime(headers: &Value, ttl: i64) -> i64 {
    let mut control = String::new();
    if let Value::Map(hm) = headers {
        for (k, v) in hm.borrow().iter() {
            if k.to_lowercase() == "cache-control" {
                control = header_text(k, v).to_lowercase();
            }
        }
    }
    let mut life = ttl;
    for part in control.split(',') {
        let directive = part.trim();
        if ["no-store", "private", "no-cache"].contains(&directive) {
            return 0;
        }
        if let Some(rest) = directive.strip_prefix("max-age") {
            if let Some(value) = rest.trim_start().strip_prefix('=') {
                let digits = value.trim().trim_matches('"');
                if !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()) {
                    if let Ok(secs) = digits.parse::<i64>() {
                        life = life.min(secs.saturating_mul(1000));
                    }
                }
            }
        }
    }
    life
}

fn url_scope(url: &str) -> String {
    let base = url.split(|c| c == '?' || c == '#').next().unwrap_or("");
    base.trim_end_matches('/').to_string()
}

fn url_parent(scope: &str) -> String {
    let root = match scope.find("://") {
        None => 0,
        Some(scheme) => match scope[scheme + 3..].find('/') {
            None => return scope.to_string(),
            Some(slash) => scheme + 3 + slash,
        },
    };
    let cut = scope.rfind('/').unwrap_or(0);
    scope[..cut.max(root)].to_string()
}

fn scope_under(scope: &str, prefix: &str) -> bool {
    scope == prefix || scope.starts_with(&format!("{}/", prefix))
}

// An answer that says when to ask again is none for the request that does.
// A body the transport could not read as JSON passes through, for the operation to report.
// A body that declares another type than JSON, or is too long, passes by unread.
fn storable(res: &Value, size_max: f64) -> bool {
    matches!(fres_status(res), Some(status) if (200..300).contains(&status)
        && !(202 == status && fres_header(res, "retry-after").is_some()))
        && !matches!(getp(res, "unreadable"), Value::Bool(true))
        && json(res)
        && !matches!(getp(res, "body"), Value::Str(text) if size_max < text.len() as f64)
}

fn json(res: &Value) -> bool {
    let mut declared = String::new();
    if let Value::Map(hm) = getp(res, "headers") {
        for (k, v) in hm.borrow().iter() {
            if let (true, Value::Str(t)) = (k.eq_ignore_ascii_case("content-type"), v) {
                declared = t.clone();
            }
        }
    }
    declared.trim().is_empty() || is_json_media(&declared)
}

// The answer as an entry keeps it, and the body of this one. The entry keeps
// the text where reading it gives what the answer's json gave, else a copy of
// those values.
fn snapshot(res: &Value) -> (CacheSnapshot, Value) {
    let headers = Value::empty_map();
    if let Value::Map(hm) = getp(res, "headers") {
        for (k, v) in hm.borrow().iter() {
            setp(&headers, &k.to_lowercase(), v.clone());
        }
    }

    let mut snap = CacheSnapshot {
        url: get_str(res, "url").unwrap_or_default(),
        status: fres_status(res).unwrap_or(0),
        status_text: get_str(res, "statusText").unwrap_or_default(),
        headers,
        text: match getp(res, "body") {
            Value::Str(text) => Some(text),
            _ => None,
        },
        empty: !has_body(res),
        data: None,
    };

    let unread = is_unread_text(res);
    let given = if snap.empty { Value::Noval } else { call_json(&getp(res, "json")) };
    if unread {
        return (snap, given);
    }
    if snap.text.is_some() {
        let data = body(&snap);
        if same(&data, &given) {
            return (snap, data);
        }
    }
    snap.data = Some(vs::clone(&given));
    let data = body(&snap);
    (snap, data)
}

// A body of one answer's own.
fn body(snap: &CacheSnapshot) -> Value {
    match (&snap.data, &snap.text) {
        (Some(data), _) => vs::clone(data),
        (None, Some(text)) => json_parse(json_text(text)).unwrap_or(Value::Noval),
        (None, None) => Value::Noval,
    }
}

// Whether a body is the same as another in value and in order, which a Value's
// own equality does not read. A function is the same as nothing.
fn same(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::List(x), Value::List(y)) => {
            let (x, y) = (x.borrow(), y.borrow());
            x.len() == y.len() && x.iter().zip(y.iter()).all(|(v, w)| same(v, w))
        }
        (Value::Map(x), Value::Map(y)) => {
            let (x, y) = (x.borrow(), y.borrow());
            x.len() == y.len()
                && x.iter().zip(y.iter()).all(|((k, v), (l, w))| k == l && same(v, w))
        }
        (Value::Num(x), Value::Num(y)) => x.to_bits() == y.to_bits(),
        _ => a == b,
    }
}

fn size_of(snap: &CacheSnapshot) -> usize {
    let text = snap.text.as_ref().map_or(0, String::len);
    let compact = JsonFlags { indent: 0, offset: 0 };
    text + snap.data.as_ref().map_or(0, |data| vs::jsonify(data, Some(&compact)).len())
}

// replay builds a fresh transport-shaped response. Its body is the text the
// transport read, or bytes when it read none, so a replay offers no text the
// original did not.
fn replay(snap: &CacheSnapshot, data: Value) -> Value {
    let headers = Value::empty_map();
    if let Value::Map(hm) = &snap.headers {
        for (k, v) in hm.borrow().iter() {
            setp(&headers, k, v.clone());
        }
    }
    let answer = jo(vec![
        ("status", Value::Num(snap.status as f64)),
        ("statusText", Value::str(snap.status_text.clone())),
        (
            "body",
            match &snap.text {
                Some(text) => Value::str(text.clone()),
                None if snap.empty => Value::Null,
                None => bytes_value(STAND_IN),
            },
        ),
        ("json", json_thunk(data)),
        ("headers", headers),
    ]);
    if !snap.url.is_empty() {
        setp(&answer, "url", Value::str(&snap.url));
    }
    answer
}
