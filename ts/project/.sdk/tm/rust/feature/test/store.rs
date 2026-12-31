// The test feature's byte store: a slot's bytes per (entity, record id,
// slot), kept beside the records and never inside one. A read answers a
// reader of the bytes, as the transport hands a body over, never a Value.

use std::cell::RefCell;
use std::collections::BTreeMap;
use std::io::{Cursor, Read};
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, jo, json_thunk, setp};
use crate::core::response::header_value;
use crate::utility::clean::base64_encode;
use crate::utility::make_url::path_names;
use crate::utility::media::{body_bytes, RAW_BODY};
use crate::utility::transfer::{declared_type, essence};
use crate::utility::voxgigstruct::Value;

#[derive(Clone)]
pub struct StoredSlot {
    pub data: Vec<u8>,
    pub ty: String,
    pub etag: Option<String>,
    pub digest: Option<String>,
    // Seeded with no type: a read answers the operation's declared media.
    pub untyped: bool,
}

pub type SlotKey = (String, String, String);

#[derive(Clone, Default)]
pub struct ByteStore {
    slots: Rc<RefCell<BTreeMap<SlotKey, StoredSlot>>>,
}

#[derive(PartialEq)]
pub enum SlotKind {
    Read,
    Write,
    Parts,
}

const OCTET: &str = "application/octet-stream";

fn is_true(v: &Value) -> bool {
    *v == Value::Bool(true)
}

fn kind_of(v: &Value) -> String {
    get_str(v, "kind").unwrap_or_default()
}

// What a point moves: bytes out of a slot, bytes into one, or a multipart
// body whose binary fields each fill a slot.
// An unnamed raw write is a slot only where the entity reads an unnamed one
// (its load points, `loads`); elsewhere its bytes are a plain body, not kept.
pub fn slot_kind(point: &Value, opname: &str, loads: &Value) -> Option<SlotKind> {
    let writes = matches!(opname, "create" | "update" | "patch");
    let res = getp(point, "response");
    let body = getp(point, "body");
    if "load" == opname && "raw" == kind_of(&res) && is_true(&getp(&res, "binary")) {
        return Some(SlotKind::Read);
    }
    let named = |p: &Value| get_str(&getp(p, "select"), "$action").is_some();
    let unnamed_read = || match loads {
        Value::List(l) => l.borrow().iter().any(|p| {
            let rs = getp(p, "response");
            !named(p) && "raw" == kind_of(&rs) && is_true(&getp(&rs, "binary"))
        }),
        _ => false,
    };
    if writes && "raw" == kind_of(&body) && is_true(&getp(&body, "binary")) && (named(point) || unnamed_read()) {
        return Some(SlotKind::Write);
    }
    if writes && "multipart" == kind_of(&body) && binary_fields(point).len() > 0 {
        return Some(SlotKind::Parts);
    }
    None
}

pub fn binary_fields(point: &Value) -> Vec<String> {
    match getp(&getp(point, "body"), "fields") {
        Value::List(l) => l
            .borrow()
            .iter()
            .filter(|f| is_true(&getp(f, "binary")))
            .filter_map(|f| get_str(f, "name"))
            .collect(),
        _ => Vec::new(),
    }
}

fn part_texts(point: &Value) -> Vec<String> {
    match getp(point, "parts") {
        Value::List(l) => l
            .borrow()
            .iter()
            .filter_map(|p| match p {
                Value::Str(s) => Some(s.to_string()),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    }
}

// The names of a point's path parameters.
pub fn path_params(point: &Value) -> Vec<String> {
    part_texts(point).iter().flat_map(|part| path_names(part)).collect()
}

// The parameter each part of a path starts with, where it starts with one.
pub fn lead_params(point: &Value) -> Vec<String> {
    part_texts(point)
        .iter()
        .filter(|part| part.starts_with('{'))
        .filter_map(|part| path_names(part).into_iter().next())
        .collect()
}

fn sha(algo: &'static ring::digest::Algorithm, data: &[u8]) -> Vec<u8> {
    ring::digest::digest(algo, data).as_ref().to_vec()
}

fn tagged(mut stored: StoredSlot) -> StoredSlot {
    if stored.etag.is_none() {
        let sum = sha(&ring::digest::SHA256, &stored.data);
        if stored.digest.is_none() {
            stored.digest = Some(format!("sha-256=:{}:", base64_encode(&sum)));
        }
        let hex: String = sum[..16].iter().map(|b| format!("{:02x}", b)).collect();
        stored.etag = Some(format!("\"{}\"", hex));
    }
    stored
}

fn describe(stored: &StoredSlot) -> Value {
    let out = jo(vec![
        ("size", Value::Num(stored.data.len() as f64)),
        ("type", Value::str(stored.ty.clone())),
    ]);
    if let Some(etag) = &stored.etag {
        setp(&out, "etag", Value::str(etag.clone()));
    }
    out
}

fn seed_bytes(seed: &Value) -> Vec<u8> {
    body_bytes(seed).unwrap_or_default()
}

fn etag_list(header: &str) -> Vec<String> {
    header.split(',').map(|t| t.trim().to_string()).filter(|t| !t.is_empty()).collect()
}

fn weak_eq(a: &str, b: &str) -> bool {
    a.trim_start_matches("W/") == b.trim_start_matches("W/")
}

// The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
fn precondition(stored: Option<&StoredSlot>, headers: &Value, read: bool) -> Option<i64> {
    let if_match = header_value(headers, "if-match");
    let if_match = if_match.trim();
    if !if_match.is_empty() {
        let held = match stored {
            None => false,
            Some(s) => "*" == if_match || etag_list(if_match).iter().any(|t| Some(t) == s.etag.as_ref()),
        };
        if !held {
            return Some(412);
        }
    }
    let if_none = header_value(headers, "if-none-match");
    let if_none = if_none.trim();
    if let Some(s) = stored {
        let etag = s.etag.clone().unwrap_or_default();
        if !if_none.is_empty() && ("*" == if_none || etag_list(if_none).iter().any(|t| weak_eq(t, &etag))) {
            return Some(if read { 304 } else { 412 });
        }
    }
    None
}

enum Range {
    Span(usize, usize),
    Unsatisfiable,
}

// One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`. Anything else is
// ignored, as a server may: the whole answers.
fn range_of(header: &str, size: usize) -> Option<Range> {
    let spec = header.trim();
    let lower = spec.to_ascii_lowercase();
    let rest = lower.strip_prefix("bytes")?.trim_start().strip_prefix('=')?.trim();
    let (a, b) = rest.split_once('-')?;
    let (a, b) = (a.trim(), b.trim());
    let digits = |s: &str| s.bytes().all(|c| c.is_ascii_digit());
    if !digits(a) || !digits(b) || (a.is_empty() && b.is_empty()) {
        return None;
    }
    if a.is_empty() {
        let last: usize = b.parse().ok()?;
        if 0 == last || 0 == size {
            return Some(Range::Unsatisfiable);
        }
        return Some(Range::Span(size.saturating_sub(last), size - 1));
    }
    let start: usize = a.parse().ok()?;
    let end: usize = if b.is_empty() { size.saturating_sub(1) } else { b.parse().ok()? };
    if size <= start {
        return Some(Range::Unsatisfiable);
    }
    if end < start {
        return None;
    }
    Some(Range::Span(start, end.min(size - 1)))
}

// An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
// match what arrived.
fn digest_holds(header: &str, data: &[u8]) -> bool {
    for item in header.split(',') {
        let (label, value) = match item.split_once('=') {
            Some(pair) => pair,
            None => continue,
        };
        let algo = match label.trim().to_ascii_lowercase().as_str() {
            "sha-256" => &ring::digest::SHA256,
            "sha-512" => &ring::digest::SHA512,
            _ => continue,
        };
        let value = value.trim();
        let inner = value.strip_prefix(':').and_then(|v| v.strip_suffix(':')).unwrap_or("");
        return inner == base64_encode(&sha(algo, data));
    }
    true
}

// The whole wire body of a write: a streamed body from its plan, else the
// bytes the definition carries.
pub fn wire_body(ctx: &Rc<Context>, fetchdef: &Value) -> Result<Vec<u8>, ProjectNameError> {
    let plan = ctx.plan.borrow().clone();
    if let Some(plan) = plan {
        let mut out = Vec::new();
        plan.open(ctx).read_to_end(&mut out).map_err(|e| {
            crate::utility::binary::sdk_error(&e).unwrap_or_else(|| ctx.make_error("fetch_body", &e.to_string()))
        })?;
        return Ok(out);
    }
    Ok(body_bytes(&getp(fetchdef, "body")).unwrap_or_default())
}

pub struct Part {
    pub name: String,
    pub ty: Option<String>,
    pub data: Vec<u8>,
}

fn find(hay: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    if needle.is_empty() || hay.len() < needle.len() {
        return None;
    }
    (from..=hay.len() - needle.len()).find(|&i| &hay[i..i + needle.len()] == needle)
}

// The parts of a multipart body, by the boundary its content type names.
pub fn multipart_parts(body: &[u8], content_type: &str) -> Option<Vec<Part>> {
    let at = content_type.find("boundary=")?;
    let boundary = content_type[at + 9..].split(';').next()?.trim().trim_matches('"');
    let delim = format!("--{}", boundary).into_bytes();
    let mut parts = Vec::new();
    let mut pos = find(body, &delim, 0)?;
    loop {
        let start = pos + delim.len();
        if body[start..].starts_with(b"--") {
            return Some(parts);
        }
        let next = find(body, &delim, start)?;
        let chunk = body.get(start + 2..next.checked_sub(2)?)?;
        let split = find(chunk, b"\r\n\r\n", 0)?;
        let head = String::from_utf8_lossy(&chunk[..split]).to_string();
        let mut name = None;
        let mut ty = None;
        for line in head.split("\r\n") {
            let lower = line.to_ascii_lowercase();
            if lower.starts_with("content-disposition:") {
                for p in line.split(';') {
                    let p = p.trim();
                    if let Some(v) = p.strip_prefix("name=") {
                        name = Some(v.trim_matches('"').to_string());
                    }
                }
            } else if lower.starts_with("content-type:") {
                ty = Some(line[13..].trim().to_string());
            }
        }
        if let Some(name) = name {
            parts.push(Part { name, ty, data: chunk[split + 4..].to_vec() });
        }
        pos = next;
    }
}

fn answer(status: i64, text: &str, headers: Vec<(&str, String)>) -> Value {
    let h = Value::empty_map();
    for (k, v) in headers {
        setp(&h, k, Value::str(v));
    }
    jo(vec![
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str(text)),
        ("headers", h),
        ("json", json_thunk(Value::Noval)),
    ])
}

impl ByteStore {
    fn key(entity: &str, id: &Value, slot: &str) -> SlotKey {
        let id = match id {
            Value::Str(s) => s.clone(),
            other => crate::utility::voxgigstruct::stringify(other, None, false),
        };
        (entity.to_string(), id, slot.to_string())
    }

    // `{ <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`,
    // where content is a string (its UTF-8) or a list of byte values. The
    // unnamed slot is seeded as `$body`; a seeded digest is answered as given.
    pub fn seed(&self, seeds: &Value) {
        let each = |v: &Value| -> Vec<(String, Value)> {
            match v {
                Value::Map(m) => m.borrow().iter().map(|(k, v)| (k.clone(), v.clone())).collect(),
                _ => Vec::new(),
            }
        };
        for (entity, ids) in each(seeds) {
            for (id, slots) in each(&ids) {
                for (slot, seed) in each(&slots) {
                    let plain = matches!(seed, Value::Map(_));
                    let data = seed_bytes(&if plain { getp(&seed, "data") } else { seed.clone() });
                    let ty = if plain { get_str(&seed, "type") } else { None };
                    let digest = if plain { get_str(&seed, "digest") } else { None };
                    let slot = if RAW_BODY == slot { String::new() } else { slot };
                    self.slots.borrow_mut().insert(
                        Self::key(&entity, &Value::str(id.clone()), &slot),
                        StoredSlot {
                            data,
                            untyped: ty.is_none(),
                            ty: ty.unwrap_or_else(|| OCTET.to_string()),
                            etag: None,
                            digest,
                        },
                    );
                }
            }
        }
    }

    // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
    pub fn describe(&self) -> Value {
        let out = Value::empty_map();
        let mut slots = self.slots.borrow_mut();
        for ((entity, id, slot), stored) in slots.iter_mut() {
            *stored = tagged(stored.clone());
            if getp(&out, entity).is_noval() {
                setp(&out, entity, Value::empty_map());
            }
            let ents = getp(&out, entity);
            if getp(&ents, id).is_noval() {
                setp(&ents, id, Value::empty_map());
            }
            if let Value::Map(m) = getp(&ents, id) {
                m.borrow_mut().insert(slot.clone(), describe(stored));
            }
        }
        out
    }

    fn explain(ctx: &Rc<Context>, stored: &StoredSlot) {
        let ctrl = ctx.ctrl.borrow().clone();
        let c = ctrl.borrow();
        if c.has_explain() {
            let test = match getp(&c.explain, "test") {
                Value::Map(m) => Value::Map(m),
                _ => Value::empty_map(),
            };
            setp(&test, "slot", describe(stored));
            setp(&c.explain, "test", test);
        }
    }

    // A slot read or write, on the record `ent` the point's path names.
    pub fn answer(
        &self,
        ctx: &Rc<Context>,
        entity: &str,
        ent: &Value,
        fetchdef: &Value,
        kind: SlotKind,
    ) -> Result<Value, ProjectNameError> {
        let slot = crate::core::helpers::getpath(&["select", "$action"], &ctx.point.borrow());
        let slot = match slot {
            Value::Str(s) => s,
            _ => String::new(),
        };
        let key = Self::key(entity, &getp(ent, "id"), &slot);
        let headers = getp(fetchdef, "headers");
        let stored = self.slots.borrow().get(&key).cloned().map(tagged);
        if let Some(s) = &stored {
            self.slots.borrow_mut().insert(key.clone(), s.clone());
        }

        if SlotKind::Write == kind {
            let data = wire_body(ctx, fetchdef)?;
            if precondition(stored.as_ref(), &headers, false).is_some() {
                return Ok(answer(412, "Precondition Failed", vec![("content-type", "application/json".into())]));
            }
            if !digest_holds(&header_value(&headers, "repr-digest"), &data) {
                return Ok(answer(400, "Digest Mismatch", vec![("content-type", "application/json".into())]));
            }
            let ty = header_value(&headers, "content-type");
            let ty = if ty.trim().is_empty() { OCTET.to_string() } else { ty.trim().to_string() };
            let stored = tagged(StoredSlot { data, ty, etag: None, digest: None, untyped: false });
            self.slots.borrow_mut().insert(key, stored.clone());
            Self::explain(ctx, &stored);
            let out = answer(200, "OK", vec![
                ("content-type", "application/json".into()),
                ("etag", stored.etag.clone().unwrap_or_default()),
            ]);
            let record = crate::utility::voxgigstruct::clone(ent);
            setp(&out, "json", json_thunk(record));
            return Ok(out);
        }

        let stored = match stored {
            Some(s) => s,
            None => return Ok(answer(404, "Not found", vec![("content-type", "application/json".into())])),
        };
        Self::explain(ctx, &stored);

        let size = stored.data.len();
        let etag = stored.etag.clone().unwrap_or_default();
        // A type that the read does not declare gives way to the one that it does.
        let declared = crate::core::helpers::getpath(&["response", "media"], &ctx.point.borrow());
        let undeclared = stored.untyped || !declared_type(&ctx.point.borrow(), &essence(&stored.ty));
        let ty = match declared {
            Value::Str(media) if undeclared => media,
            _ => stored.ty.clone(),
        };
        let tags = |extra: Vec<(&'static str, String)>| -> Vec<(&'static str, String)> {
            let mut out = vec![
                ("etag", etag.clone()),
                ("accept-ranges", "bytes".to_string()),
                ("repr-digest", stored.digest.clone().unwrap_or_default()),
                ("content-type", ty.clone()),
            ];
            out.extend(extra);
            out
        };

        match precondition(Some(&stored), &headers, true) {
            Some(412) => return Ok(answer(412, "Precondition Failed", vec![])),
            Some(_) => return Ok(answer(304, "Not Modified", vec![("etag", etag.clone())])),
            None => {}
        }

        let if_range = header_value(&headers, "if-range");
        let if_range = if_range.trim();
        let range = if if_range.is_empty() || if_range == etag {
            range_of(&header_value(&headers, "range"), size)
        } else {
            None
        };
        let (status, text, headers, body) = match range {
            Some(Range::Unsatisfiable) => {
                return Ok(answer(416, "Range Not Satisfiable", vec![("content-range", format!("bytes */{}", size))]))
            }
            Some(Range::Span(start, end)) => (
                206,
                "Partial Content",
                tags(vec![
                    ("content-length", (end - start + 1).to_string()),
                    ("content-range", format!("bytes {}-{}/{}", start, end, size)),
                ]),
                stored.data[start..=end].to_vec(),
            ),
            None => (200, "OK", tags(vec![("content-length", size.to_string())]), stored.data.clone()),
        };
        *ctx.stream_in.borrow_mut() = Some(Box::new(Cursor::new(body)));
        Ok(answer(status, text, headers))
    }

    // A multipart write fills a slot per binary field, named for the field.
    pub fn parts(
        &self,
        ctx: &Rc<Context>,
        entity: &str,
        id: &Value,
        fetchdef: &Value,
    ) -> Result<bool, ProjectNameError> {
        let fields = binary_fields(&ctx.point.borrow());
        let body = wire_body(ctx, fetchdef)?;
        let ty = header_value(&getp(fetchdef, "headers"), "content-type");
        let parts = match multipart_parts(&body, &ty) {
            Some(p) => p,
            None => return Ok(false),
        };
        for part in parts {
            if fields.contains(&part.name) {
                let stored = tagged(StoredSlot {
                    data: part.data,
                    ty: part.ty.unwrap_or_else(|| OCTET.to_string()),
                    etag: None,
                    digest: None,
                    untyped: false,
                });
                self.slots.borrow_mut().insert(Self::key(entity, id, &part.name), stored);
            }
        }
        Ok(true)
    }
}

pub fn bad_request() -> Value {
    answer(400, "Bad Request", vec![])
}
