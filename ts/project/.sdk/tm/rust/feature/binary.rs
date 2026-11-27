// The binary feature: an entity's bytes moved through its binary handle,
// with ranges, conditional requests, verified downloads into memory or a
// plugin's sink, uploads from any source, progress and cancellation. Each
// call is one run of the entity's own operation. Its plugins reach it only
// through the generated table in `plugin`, so a trimmed one leaves nothing.

pub mod plugin;

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::io::Read;
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

use crate::core::context::Context;
use crate::core::control::{
    tick, BinaryCtrl, ByteRange, DigestInfo, Progress, RangeInfo, Transfer, TransferInfo,
};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, setp};
use crate::core::response::{header_value, Response};
use crate::core::types::{Feature, OpWith, OutVal};
use crate::feature::support::{fopt_bool, fopt_num};
use crate::utility::binary::{
    aborted, io_error, max_buffer, plugin_inactive, sdk_error, BinaryCall, BinaryExt,
    BinaryReadStream, BinarySource, Sink,
};
use crate::utility::media::{body_bytes, RAW_BODY};
use crate::utility::voxgigstruct::Value;

const PROGRESS_INTERVAL: Duration = Duration::from_millis(100);

const DIGESTS: [&str; 2] = ["sha-512", "sha-256"];

const DEFAULT_MAX_BYTES: f64 = 1073741824.0;

type Res<T> = Result<T, ProjectNameError>;

fn err(code: &str, msg: &str) -> ProjectNameError {
    ProjectNameError::new(code, msg)
}

pub trait StreamPlugin {
    fn source(&self, reader: Box<dyn Read>, size: Option<u64>, name: Option<&str>, ty: Option<&str>)
        -> Res<BinarySource>;
}

pub trait FsPlugin {
    fn source(&self, path: &str, name: Option<&str>, ty: Option<&str>) -> Res<BinarySource>;
    // The caller's destination, checked before any request.
    fn target(&self, path: &str, overwrite: bool) -> Res<String>;
    fn directory(&self, dir: &str) -> Res<String>;
    fn inside(&self, dir: &str, name: &str) -> Res<String>;
    fn sink(&self, file: &str, overwrite: bool) -> Res<Box<dyn ChunkSink>>;
}

pub trait DigestPlugin {
    fn hasher(&self, algorithm: &str) -> Box<dyn Hasher>;
}

pub trait Hasher {
    fn update(&mut self, chunk: &[u8]);
    // The digest, base64.
    fn digest(&mut self) -> String;
}

pub trait ChunkSink {
    fn write(&mut self, chunk: &[u8]) -> Res<()>;
    fn commit(&mut self) -> Res<()>;
    fn abort(&mut self);
}

#[derive(Clone, Default)]
pub struct Plugins {
    pub stream: Option<Rc<dyn StreamPlugin>>,
    pub fs: Option<Rc<dyn FsPlugin>>,
    pub digest: Option<Rc<dyn DigestPlugin>>,
}

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never `.` or `..`.
pub fn safe_name(name: &str) -> Option<String> {
    let last = name.rsplit(['/', '\\']).next().unwrap_or("");
    let cleaned: String = last
        .chars()
        .filter(|c| !(c.is_control() || matches!(c, ':' | '*' | '?' | '"' | '<' | '>' | '|')))
        .collect();
    let mut base = cleaned.trim_end_matches(['.', ' ']).to_string();
    if base.replace('.', "").trim().is_empty() {
        return None;
    }
    let stem = base.split('.').next().unwrap_or("").to_ascii_lowercase();
    let reserved = matches!(stem.as_str(), "con" | "prn" | "aux" | "nul")
        || (4 == stem.len()
            && (stem.starts_with("com") || stem.starts_with("lpt"))
            && stem.as_bytes()[3].is_ascii_digit());
    if reserved {
        base = format!("_{}", base);
    }
    while 255 < base.len() {
        base.pop();
    }
    Some(base)
}

fn percent_decode(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if b'%' == bytes[i] {
            let hex = std::str::from_utf8(bytes.get(i + 1..i + 3)?).ok()?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

// RFC 6266: an extended `filename*` wins over a plain `filename`.
pub fn disposition_name(header: &str) -> Option<String> {
    let lower = header.to_ascii_lowercase();
    if let Some(at) = lower.find("filename*") {
        let rest = &header[at + 9..];
        if let Some(eq) = rest.find('=') {
            let value = rest[eq + 1..].split(';').next().unwrap_or("").trim();
            let mut quotes = value.splitn(3, '\'');
            if let (Some(_), Some(_), Some(encoded)) = (quotes.next(), quotes.next(), quotes.next()) {
                if let Some(decoded) = percent_decode(encoded.trim()) {
                    return safe_name(&decoded);
                }
            }
        }
    }
    let mut search = 0;
    while let Some(found) = lower[search..].find("filename") {
        let at = search + found + 8;
        search = at;
        let rest = header[at..].trim_start();
        let Some(rest) = rest.strip_prefix('=') else {
            continue;
        };
        let rest = rest.trim_start();
        if let Some(quoted) = rest.strip_prefix('"') {
            let mut out = String::new();
            let mut chars = quoted.chars();
            while let Some(c) = chars.next() {
                match c {
                    '\\' => {
                        if let Some(n) = chars.next() {
                            out.push(n);
                        }
                    }
                    '"' => break,
                    _ => out.push(c),
                }
            }
            return safe_name(&out);
        }
        return safe_name(rest.split(';').next().unwrap_or("").trim());
    }
    None
}

// Digest fields: the strongest SHA-2 digest offered, if any.
pub fn offered_digest(header: &str) -> Option<(String, String)> {
    let mut found: Vec<(String, String)> = Vec::new();
    for item in header.split(',') {
        let Some((alg, value)) = item.split_once('=') else {
            continue;
        };
        let value = value.trim();
        if 2 <= value.len() && value.starts_with(':') && value.ends_with(':') {
            found.push((alg.trim().to_ascii_lowercase(), value[1..value.len() - 1].to_string()));
        }
    }
    DIGESTS.iter().find_map(|alg| {
        found.iter().find(|(a, _)| a == alg).map(|(a, v)| (a.clone(), v.clone()))
    })
}

fn essence(media: &str) -> String {
    media.split(';').next().unwrap_or("").trim().to_ascii_lowercase()
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
fn declared_type(point: &Value, answered: &str) -> bool {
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

fn range_header(range: &ByteRange) -> String {
    match range {
        ByteRange::Last(n) => format!("bytes=-{}", n),
        ByteRange::Span { start, length } => format!("bytes={}-{}", start, start + length - 1),
    }
}

fn whole(v: &Value, min: f64) -> Option<u64> {
    match v {
        Value::Num(n) if n.is_finite() && 0.0 == n.fract() && min <= *n && *n < 9007199254740992.0 => {
            Some(*n as u64)
        }
        _ => None,
    }
}

// `{ start, length }` or `{ last }`, in whole bytes; anything else is refused.
fn parse_range(opts: &Value) -> Res<Option<ByteRange>> {
    let range = getp(opts, "range");
    if range.is_nullish() {
        return Ok(None);
    }
    let (start, length, last) = (getp(&range, "start"), getp(&range, "length"), getp(&range, "last"));
    let parsed = if !last.is_nullish() && start.is_nullish() && length.is_nullish() {
        whole(&last, 1.0).map(ByteRange::Last)
    } else if last.is_nullish() {
        match (whole(&start, 0.0), whole(&length, 1.0)) {
            (Some(start), Some(length)) => Some(ByteRange::Span { start, length }),
            _ => None,
        }
    } else {
        None
    };
    parsed.map(Some).ok_or_else(|| {
        err(
            "binary_range_invalid",
            "A range is { start, length } or { last }, in whole bytes, with length and last at least 1.",
        )
    })
}

fn set_header(headers: &Value, name: &str, value: &str) {
    if let Value::Map(m) = headers {
        let named: Vec<String> = m.borrow().keys().filter(|k| k.eq_ignore_ascii_case(name)).cloned().collect();
        for k in named {
            m.borrow_mut().shift_remove(&k);
        }
    }
    setp(headers, name, Value::str(value));
}

pub struct BinaryFeature {
    pub name: String,
    pub active: bool,
    core: Rc<BinaryCore>,
}

impl BinaryFeature {
    pub fn new() -> BinaryFeature {
        BinaryFeature {
            name: "binary".to_string(),
            active: true,
            core: Rc::new(BinaryCore {
                options: RefCell::new(Value::Noval),
                plugins: plugin::plugins(),
                info: RefCell::new(HashMap::new()),
            }),
        }
    }
}

impl Default for BinaryFeature {
    fn default() -> BinaryFeature {
        BinaryFeature::new()
    }
}

impl Feature for BinaryFeature {
    fn name(&self) -> String {
        self.name.clone()
    }

    fn active(&self) -> bool {
        self.active
    }

    fn init(&mut self, ctx: &Rc<Context>, options: &Value) {
        *self.core.options.borrow_mut() = options.clone();
        self.active = fopt_bool(options, "active", false);
        if self.active {
            if let Some(client) = ctx.client.borrow().clone() {
                client.set_binary_ext(self.core.clone());
            }
        }
    }

    // A plain operation that moves bytes is held to the switches too; a
    // transfer of this feature's also gets its headers.
    fn pre_request(&mut self, ctx: &Rc<Context>) {
        if let Some(way) = moves(ctx) {
            if !self.core.allows(way) {
                ctx.out_set("request", OutVal::Err(denied(way)));
                return;
            }
        }

        let Some(transfer) = ctx.transfer() else {
            return;
        };
        let Some(spec) = ctx.spec.borrow().clone() else {
            return;
        };
        let t = transfer.borrow();
        if t.tick.is_none() {
            return;
        }
        let headers = spec.borrow().headers.clone();
        if "read" == t.direction {
            if let Some(range) = &t.range {
                set_header(&headers, "range", &range_header(range));
            }
            if self.core.identity() {
                set_header(&headers, "accept-encoding", "identity");
            }
        } else if let Some(digest) = &t.repr_digest {
            set_header(&headers, "repr-digest", digest);
        }
        if let Some(v) = &t.if_match {
            set_header(&headers, "if-match", v);
        }
        if let Some(v) = &t.if_none_match {
            set_header(&headers, "if-none-match", v);
        }
    }

    // What an upload's answer says of the stored version.
    fn pre_done(&mut self, ctx: &Rc<Context>) {
        let Some(transfer) = ctx.transfer() else {
            return;
        };
        if transfer.borrow().tick.is_none() || "write" != transfer.borrow().direction {
            return;
        }
        let (status, headers) = match ctx.result.borrow().as_ref() {
            Some(r) => (r.borrow().status, r.borrow().headers.clone()),
            None => (0, Value::Noval),
        };
        let mut t = transfer.borrow_mut();
        let etag = header_value(&headers, "etag");
        let info = TransferInfo {
            status,
            size: Some(t.count),
            etag: Some(etag).filter(|e| !e.is_empty()),
            ..Default::default()
        };
        t.status = Some(status);
        t.info = Some(info);
    }
}

// Which way a plain operation moves bytes, if it does.
fn moves(ctx: &Rc<Context>) -> Option<&'static str> {
    let point = ctx.point.borrow().clone();
    let res = getp(&point, "response");
    if get_str(&res, "kind").as_deref() == Some("raw")
        && getp(&res, "binary") == Value::Bool(true)
        && ctx.transfer().is_some()
    {
        return Some("read");
    }
    let body = getp(&point, "body");
    let lifted = ctx.sources.borrow().as_ref().map_or(false, |s| !s.is_empty());
    if (get_str(&body, "kind").as_deref() == Some("raw") && getp(&body, "binary") == Value::Bool(true))
        || lifted
    {
        return Some("write");
    }
    None
}

fn denied(way: &str) -> ProjectNameError {
    err(
        "binary_denied",
        &format!(
            "This SDK's binary feature is set not to {} bytes (option {}: false).",
            if "read" == way { "download" } else { "upload" },
            way
        ),
    )
}

enum Mode {
    Memory,
    Defer,
    Sink(RefCell<Option<SinkFactory>>),
}

type SinkFactory = Box<dyn FnOnce(&Rc<Context>, &TransferInfo) -> Res<Box<dyn ChunkSink>>>;

// What a download's body must add up to, once its headers pass.
struct Expect {
    length: Option<u64>,
    cap: Option<u64>,
    cap_name: &'static str,
    digest: Option<(String, String)>,
}

pub struct BinaryCore {
    options: RefCell<Value>,
    plugins: Plugins,
    info: RefCell<HashMap<(usize, String), TransferInfo>>,
}

impl BinaryCore {
    fn allows(&self, way: &str) -> bool {
        fopt_bool(&self.options.borrow(), way, true)
    }

    fn identity(&self) -> bool {
        fopt_bool(&self.options.borrow(), "identity", true)
    }

    fn allowed(&self, call: &BinaryCall) -> Res<()> {
        if self.allows(call.direction) {
            Ok(())
        } else {
            Err(denied(call.direction))
        }
    }

    fn transfer(&self, call: &BinaryCall, opts: &Value, ctrl: &BinaryCtrl) -> Rc<RefCell<Transfer>> {
        let transfer = Rc::new(RefCell::new(Transfer::new(&call.slot, call.direction)));
        {
            let mut t = transfer.borrow_mut();
            t.if_match = get_str(opts, "ifMatch");
            t.if_none_match = get_str(opts, "ifNoneMatch");
            t.cancel = ctrl.cancel.clone();
        }
        let weak: Weak<RefCell<Transfer>> = Rc::downgrade(&transfer);
        let progress = ctrl.progress.clone();
        let last: Cell<Option<Instant>> = Cell::new(None);
        transfer.borrow_mut().tick = Some(Rc::new(move |last_call: bool| {
            let (Some(progress), Some(t)) = (&progress, weak.upgrade()) else {
                return;
            };
            let now = Instant::now();
            if last_call || last.get().map_or(true, |l| PROGRESS_INTERVAL <= now - l) {
                last.set(Some(now));
                let p = {
                    let t = t.borrow();
                    Progress {
                        slot: t.slot.clone(),
                        direction: t.direction.clone(),
                        count: t.count,
                        total: t.total,
                        attempt: t.attempt,
                        restarted: 1 < t.attempt,
                    }
                };
                progress(&p);
            }
        }));
        transfer
    }

    fn plugin_missing(&self, what: &str, name: &str) -> ProjectNameError {
        plugin_inactive(what, name)
    }

    fn read(self: &Rc<Self>, call: &BinaryCall, opts: &Value, ctrl: &BinaryCtrl, mode: Mode) -> Res<Rc<RefCell<Transfer>>> {
        self.allowed(call)?;
        let range = parse_range(opts)?;
        let transfer = self.transfer(call, opts, ctrl);
        {
            let mut t = transfer.borrow_mut();
            t.range = range;
            t.accept_whole = getp(opts, "acceptWhole") == Value::Bool(true);
        }
        let defer = matches!(mode, Mode::Defer);
        let core = self.clone();
        let weak = Rc::downgrade(&transfer);
        transfer.borrow_mut().receive = Some(Rc::new(move |ctx: &Rc<Context>, response: &Rc<RefCell<Response>>| {
            match weak.upgrade() {
                Some(t) => core.receive(ctx, response, &t, &mode),
                None => Ok(()),
            }
        }));

        (call.run)(call.select.clone(), ctrl.ctrl.clone(), OpWith { sources: Vec::new(), transfer: Some(transfer.clone()) })?;

        if !defer {
            self.finish(call, &transfer);
        }
        Ok(transfer)
    }

    fn finish(&self, call: &BinaryCall, transfer: &Rc<RefCell<Transfer>>) {
        tick(transfer, true);
        self.record(call, transfer);
    }

    fn record(&self, call: &BinaryCall, transfer: &Rc<RefCell<Transfer>>) {
        if let Some(info) = transfer.borrow().info.clone() {
            self.info.borrow_mut().insert((call.entity, call.slot.clone()), info);
        }
    }

    fn receive(
        &self,
        ctx: &Rc<Context>,
        response: &Rc<RefCell<Response>>,
        transfer: &Rc<RefCell<Transfer>>,
        mode: &Mode,
    ) -> Res<()> {
        let memory = matches!(mode, Mode::Memory);
        let expect = self.expect(ctx, &response.borrow(), transfer, memory)?;
        let inner: Box<dyn Read> = match response.borrow_mut().stream.take() {
            Some(stream) => stream,
            None => {
                let body = response.borrow().body.clone();
                let bytes = match &body {
                    Value::Noval | Value::Null => Vec::new(),
                    Value::Str(s) => s.as_bytes().to_vec(),
                    other => body_bytes(other).unwrap_or_default(),
                };
                Box::new(std::io::Cursor::new(bytes))
            }
        };
        let hasher = match (&expect.digest, &self.plugins.digest) {
            (Some((alg, _)), Some(plugin)) => Some(plugin.hasher(alg)),
            _ => None,
        };
        {
            let mut t = transfer.borrow_mut();
            t.attempt += 1;
            t.count = 0;
        }
        let mut chunks = Verified { inner, transfer: transfer.clone(), expect, hasher, done: false };

        match mode {
            Mode::Defer => {
                transfer.borrow_mut().chunks = Some(Box::new(chunks));
                Ok(())
            }
            Mode::Memory => {
                let mut out = Vec::new();
                read_all(&mut chunks, |chunk| {
                    out.extend_from_slice(chunk);
                    Ok(())
                })?;
                transfer.borrow_mut().bytes = Some(out);
                Ok(())
            }
            Mode::Sink(factory) => {
                let Some(factory) = factory.borrow_mut().take() else {
                    return Ok(());
                };
                let info = transfer.borrow().info.clone().unwrap_or_default();
                let mut sink = factory(ctx, &info)?;
                match read_all(&mut chunks, |chunk| sink.write(chunk)) {
                    Ok(()) => match sink.commit() {
                        Ok(()) => Ok(()),
                        Err(e) => {
                            sink.abort();
                            Err(e)
                        }
                    },
                    Err(e) => {
                        sink.abort();
                        Err(e)
                    }
                }
            }
        }
    }

    // The checks an answer must pass before a byte of it is taken, and what
    // its body must then add up to.
    fn expect(&self, ctx: &Rc<Context>, response: &Response, transfer: &Rc<RefCell<Transfer>>, memory: bool) -> Res<Expect> {
        let headers = &response.headers;
        let status = response.status;
        let mut info = TransferInfo { status, ..Default::default() };
        let (range, accept_whole) = {
            let t = transfer.borrow();
            (t.range.clone(), t.accept_whole)
        };
        transfer.borrow_mut().status = Some(status);

        let encoding = essence(&header_value(headers, "content-encoding"));
        let encoded = !encoding.is_empty() && "identity" != encoding;
        if encoded && self.identity() {
            transfer.borrow_mut().info = Some(info);
            return Err(err(
                "binary_type_unexpected",
                &format!(
                    "The server answered a file compressed (content-encoding {}), which a file transfer never decodes.",
                    encoding
                ),
            ));
        }

        let ty = essence(&header_value(headers, "content-type"));
        let point = ctx.point.borrow().clone();
        if !declared_type(&point, &ty) {
            transfer.borrow_mut().info = Some(info);
            return Err(err(
                "binary_type_unexpected",
                &format!(
                    "The server answered {} where the operation declares {}.",
                    if ty.is_empty() { "no media type".to_string() } else { ty.clone() },
                    essence(&get_str(&getp(&point, "response"), "media").unwrap_or_default())
                ),
            ));
        }
        info.ty = Some(ty);

        let etag = header_value(headers, "etag");
        if !etag.is_empty() {
            info.etag = Some(etag);
        }
        info.name = disposition_name(&header_value(headers, "content-disposition"));

        let length_text = header_value(headers, "content-length");
        let length_text = length_text.trim();
        let declared = if !encoded && !length_text.is_empty() && length_text.bytes().all(|b| b.is_ascii_digit()) {
            length_text.parse::<u64>().ok()
        } else {
            None
        };
        let mut length = declared;

        if 206 == status {
            let cr = header_value(headers, "content-range");
            let parsed = parse_content_range(cr.trim());
            let asked = match (&range, parsed) {
                (None, _) | (_, None) => false,
                (Some(ByteRange::Last(last)), Some((first, lastbyte, total))) => match total {
                    None => lastbyte - first + 1 <= *last,
                    Some(total) => lastbyte + 1 == total && lastbyte - first + 1 == (*last).min(total),
                },
                (Some(ByteRange::Span { start, length }), Some((first, lastbyte, total))) => {
                    first == *start
                        && first <= lastbyte
                        && (lastbyte == start + length - 1
                            || (total.map_or(false, |t| lastbyte + 1 == t) && lastbyte < start + length - 1))
                }
            };
            let Some((first, lastbyte, total)) = parsed.filter(|_| asked) else {
                transfer.borrow_mut().info = Some(info);
                return Err(err(
                    "binary_truncated",
                    &match &range {
                        None => "The server answered part of a file where the whole was asked for.".to_string(),
                        Some(r) => format!(
                            "The server answered a range other than the one asked for ({}).",
                            range_header(r).replace("bytes=", "")
                        ),
                    },
                ));
            };
            length = Some(lastbyte - first + 1);
            info.range = Some(RangeInfo { start: first, end: lastbyte, total });
            if total.is_some() {
                info.size = total;
            }
        } else if range.is_some() && !accept_whole {
            transfer.borrow_mut().info = Some(info);
            return Err(err(
                "binary_range_ignored",
                "The server answered the whole file where a range was asked for; pass acceptWhole: true to take it.",
            ));
        } else if declared.is_some() {
            info.size = declared;
        }

        transfer.borrow_mut().total = length;

        let max = max_buffer(ctx) as u64;
        if memory {
            if let Some(length) = length {
                if length > max {
                    transfer.borrow_mut().info = Some(info);
                    return Err(err(
                        "binary_too_large",
                        &format!("response: body of {} bytes exceeds maxBuffer ({} bytes)", length, max),
                    ));
                }
            }
        }

        let repr = if 206 == status { String::new() } else { header_value(headers, "repr-digest") };
        let digest = offered_digest(&header_value(headers, "content-digest")).or_else(|| offered_digest(&repr));
        let require = fopt_bool(&self.options.borrow(), "requireDigest", false);
        if digest.is_none() && require {
            transfer.borrow_mut().info = Some(info);
            return Err(err(
                "binary_digest_required",
                "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option requireDigest).",
            ));
        }
        if let Some((alg, _)) = &digest {
            if self.plugins.digest.is_none() && require {
                transfer.borrow_mut().info = Some(info);
                return Err(err(
                    "binary_feature_inactive",
                    "A digest cannot be verified without the binary feature's digest plugin, which this SDK does not have active.",
                ));
            }
            info.digest = Some(DigestInfo { algorithm: alg.clone(), verified: false });
        }
        transfer.borrow_mut().info = Some(info);

        let max_bytes = fopt_num(&self.options.borrow(), "maxBytes", DEFAULT_MAX_BYTES) as u64;
        Ok(Expect {
            length,
            cap: if memory { Some(max) } else if length.is_none() { Some(max_bytes) } else { None },
            cap_name: if memory { "maxBuffer" } else { "maxBytes" },
            digest: if self.plugins.digest.is_some() { digest } else { None },
        })
    }

    fn upload_digest(&self, ctx: &Rc<Context>, source: &BinarySource, algorithm: &str) -> Res<String> {
        let Some(plugin) = &self.plugins.digest else {
            return Err(self.plugin_missing("put() with a digest", "digest"));
        };
        if !DIGESTS.contains(&algorithm) {
            return Err(err("binary_source_refused", "A digest is sha-256 or sha-512."));
        }
        if !source.replayable() {
            return Err(err(
                "binary_source_refused",
                "A digest is sent only for a source that can be read twice: bytes or a file.",
            ));
        }
        let mut hasher = plugin.hasher(algorithm);
        let mut reader = source.open(ctx)?;
        let mut buf = vec![0u8; 65536];
        loop {
            let n = reader
                .read(&mut buf)
                .map_err(|e| sdk_error(&e).unwrap_or_else(|| err("binary_source_refused", &e.to_string())))?;
            if 0 == n {
                break;
            }
            hasher.update(&buf[..n]);
        }
        Ok(format!("{}=:{}:", algorithm, hasher.digest()))
    }

    fn deferred(&self, call: &BinaryCall, transfer: &Rc<RefCell<Transfer>>) -> Res<Box<dyn Read>> {
        self.record(call, transfer);
        transfer
            .borrow_mut()
            .chunks
            .take()
            .ok_or_else(|| err("binary_truncated", "The server answered no body."))
    }
}

fn parse_content_range(text: &str) -> Option<(u64, u64, Option<u64>)> {
    let rest = text.strip_prefix("bytes")?.trim_start();
    let (span, total) = rest.split_once('/')?;
    let (a, b) = span.split_once('-')?;
    let total = if "*" == total.trim() { None } else { Some(total.trim().parse().ok()?) };
    Some((a.trim().parse().ok()?, b.trim().parse().ok()?, total))
}

fn read_all(reader: &mut Verified, mut each: impl FnMut(&[u8]) -> Res<()>) -> Res<()> {
    let mut buf = vec![0u8; 65536];
    loop {
        let n = reader.read(&mut buf).map_err(|e| reader.failure(&e))?;
        if 0 == n {
            return Ok(());
        }
        each(&buf[..n])?;
    }
}

// A body's bytes, counted and hashed as they pass; the last read fails when
// the count or the digest is not what the answer declared.
struct Verified {
    inner: Box<dyn Read>,
    transfer: Rc<RefCell<Transfer>>,
    expect: Expect,
    hasher: Option<Box<dyn Hasher>>,
    done: bool,
}

impl Verified {
    fn failure(&self, e: &std::io::Error) -> ProjectNameError {
        if let Some(found) = sdk_error(e) {
            return found;
        }
        let count = self.transfer.borrow().count;
        match (e.kind(), self.expect.length) {
            (std::io::ErrorKind::UnexpectedEof, Some(length)) => err(
                "binary_truncated",
                &format!("The server sent {} of the {} bytes it declared.", count, length),
            ),
            _ => err("response_body_read", &format!("response: body could not be read ({:?})", e.kind())),
        }
    }

    fn check_end(&mut self) -> Res<()> {
        let count = self.transfer.borrow().count;
        if let Some(length) = self.expect.length {
            if count != length {
                return Err(err(
                    "binary_truncated",
                    &format!("The server sent {} of the {} bytes it declared.", count, length),
                ));
            }
        }
        if let (Some(hasher), Some((alg, value))) = (self.hasher.as_mut(), &self.expect.digest) {
            if &hasher.digest() != value {
                return Err(err("binary_digest_mismatch", &format!("The file does not match its {} digest.", alg)));
            }
            if let Some(info) = self.transfer.borrow_mut().info.as_mut() {
                if let Some(d) = info.digest.as_mut() {
                    d.verified = true;
                }
            }
        }
        Ok(())
    }

    fn step(&mut self, buf: &mut [u8]) -> Res<usize> {
        if self.done {
            return Ok(0);
        }
        if self.transfer.borrow().cancelled() {
            return Err(aborted());
        }
        let n = match self.inner.read(buf) {
            Ok(n) => n,
            Err(e) => return Err(self.failure(&e)),
        };
        if 0 == n {
            self.done = true;
            self.check_end()?;
            return Ok(0);
        }
        let count = {
            let mut t = self.transfer.borrow_mut();
            t.count += n as u64;
            t.count
        };
        if let Some(length) = self.expect.length {
            if length < count {
                return Err(err(
                    "binary_truncated",
                    &format!("The server sent more than the {} bytes it declared.", length),
                ));
            }
        }
        if let Some(cap) = self.expect.cap {
            if cap < count {
                return Err(err(
                    "binary_too_large",
                    &format!("response: body is longer than {} ({} bytes)", self.expect.cap_name, cap),
                ));
            }
        }
        if let Some(h) = self.hasher.as_mut() {
            h.update(&buf[..n]);
        }
        tick(&self.transfer, false);
        Ok(n)
    }
}

impl Read for Verified {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        self.step(buf).map_err(io_error)
    }
}

impl BinaryExt for BinaryCore {
    fn stream_source(
        &self,
        reader: Box<dyn Read>,
        size: Option<u64>,
        name: Option<&str>,
        ty: Option<&str>,
    ) -> Res<BinarySource> {
        match &self.plugins.stream {
            Some(p) => p.source(reader, size, name, ty),
            None => Err(self.plugin_missing("client.binary.stream()", "stream")),
        }
    }

    fn path_source(&self, path: &str, name: Option<&str>, ty: Option<&str>) -> Res<BinarySource> {
        match &self.plugins.fs {
            Some(p) => p.source(path, name, ty),
            None => Err(self.plugin_missing("client.binary.path()", "fs")),
        }
    }

    fn bytes(self: Rc<Self>, call: &BinaryCall, opts: &Value, ctrl: BinaryCtrl) -> Res<Vec<u8>> {
        let transfer = self.read(call, opts, &ctrl, Mode::Memory)?;
        let bytes = transfer.borrow_mut().bytes.take();
        Ok(bytes.unwrap_or_default())
    }

    fn stream(self: Rc<Self>, call: &BinaryCall, opts: &Value, ctrl: BinaryCtrl) -> Res<BinaryReadStream> {
        if self.plugins.stream.is_none() {
            return Err(self.plugin_missing("stream()", "stream"));
        }
        let transfer = self.read(call, opts, &ctrl, Mode::Defer)?;
        let chunks = self.deferred(call, &transfer)?;
        Ok(BinaryReadStream::new(chunks, transfer))
    }

    // A caller's writer is borrowed, so its copy runs once the operation is done.
    fn pipe(self: Rc<Self>, call: &BinaryCall, sink: Sink, opts: &Value, ctrl: BinaryCtrl) -> Res<()> {
        if self.plugins.stream.is_none() {
            return Err(self.plugin_missing("pipe()", "stream"));
        }
        let transfer = self.read(call, opts, &ctrl, Mode::Defer)?;
        let mut chunks = self.deferred(call, &transfer)?;
        let mut buf = vec![0u8; 65536];
        let mut sink = sink;
        loop {
            let n = chunks.read(&mut buf).map_err(|e| sdk_error(&e).unwrap_or_else(|| err("response_body_read", &e.to_string())))?;
            if 0 == n {
                break;
            }
            let wrote = match &mut sink {
                Sink::Writer(w) => w.write_all(&buf[..n]),
                Sink::Callback(f) => f(&buf[..n]),
            };
            wrote.map_err(|e| err("binary_sink_failed", &format!("pipe() could not write: {}", e)))?;
        }
        if let Sink::Writer(w) = &mut sink {
            w.flush().map_err(|e| err("binary_sink_failed", &format!("pipe() could not write: {}", e)))?;
        }
        self.finish(call, &transfer);
        Ok(())
    }

    fn save(self: Rc<Self>, call: &BinaryCall, path: &str, opts: &Value, ctrl: BinaryCtrl) -> Res<()> {
        let Some(fs) = self.plugins.fs.clone() else {
            return Err(self.plugin_missing("save()", "fs"));
        };
        self.allowed(call)?;
        let overwrite = getp(opts, "overwrite") == Value::Bool(true);
        let file = fs.target(path, overwrite)?;
        let factory: SinkFactory = Box::new(move |_ctx, _info| fs.sink(&file, overwrite));
        self.read(call, opts, &ctrl, Mode::Sink(RefCell::new(Some(factory))))?;
        Ok(())
    }

    fn save_into(self: Rc<Self>, call: &BinaryCall, dir: &str, opts: &Value, ctrl: BinaryCtrl) -> Res<()> {
        let Some(fs) = self.plugins.fs.clone() else {
            return Err(self.plugin_missing("saveInto()", "fs"));
        };
        self.allowed(call)?;
        let overwrite = getp(opts, "overwrite") == Value::Bool(true);
        let into = fs.directory(dir)?;
        let fallback = get_str(opts, "name").and_then(|n| safe_name(&n));
        let factory: SinkFactory = Box::new(move |_ctx, info| {
            let name = info.name.clone().or(fallback).ok_or_else(|| {
                err(
                    "binary_path_refused",
                    "The server gave no usable file name, and saveInto() was given none in its name option.",
                )
            })?;
            let file = fs.target(&fs.inside(&into, &name)?, overwrite)?;
            fs.sink(&file, overwrite)
        });
        self.read(call, opts, &ctrl, Mode::Sink(RefCell::new(Some(factory))))?;
        Ok(())
    }

    fn put(self: Rc<Self>, call: &BinaryCall, source: BinarySource, opts: &Value, ctrl: BinaryCtrl) -> Res<()> {
        self.allowed(call)?;
        let transfer = self.transfer(call, opts, &ctrl);
        transfer.borrow_mut().total = source.known_size();
        if let Some(alg) = get_str(opts, "digest") {
            let rootctx = self.ctx_for(call)?;
            let digest = self.upload_digest(&rootctx, &source, &alg)?;
            transfer.borrow_mut().repr_digest = Some(digest);
        }
        (call.run)(
            call.select.clone(),
            ctrl.ctrl.clone(),
            OpWith { sources: vec![(RAW_BODY.to_string(), source)], transfer: Some(transfer.clone()) },
        )?;
        {
            let mut t = transfer.borrow_mut();
            if 0 == t.attempt {
                t.attempt = 1;
                t.count = t.total.unwrap_or(0);
            }
        }
        self.finish(call, &transfer);
        Ok(())
    }

    fn info(&self, entity: usize, slot: &str) -> Option<TransferInfo> {
        self.info.borrow().get(&(entity, slot.to_string())).cloned()
    }
}

impl BinaryCore {
    // A context for a source read outside an operation: an upload's digest.
    fn ctx_for(&self, _call: &BinaryCall) -> Res<Rc<Context>> {
        Ok(Context::new(Default::default(), None))
    }
}
