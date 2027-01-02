// The binary feature: an entity's bytes moved through its binary handle,
// with ranges, conditional requests, verified downloads into memory or a
// plugin's sink, uploads from any source, progress and cancellation. Each
// call is one run of the entity's own operation. Its plugins reach it only
// through the generated table in `plugin`, so a trimmed one leaves nothing.

pub mod plugin;
mod session;

use std::cell::{Cell, RefCell};
use std::collections::BTreeMap;
use std::io::Read;
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

use crate::core::context::Context;
use crate::core::control::{
    tick, BinaryCtrl, ByteRange, DigestInfo, Progress, RangeInfo, ResumeToken, SessionState, SessionToken,
    Transfer, TransferInfo,
};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, now_ms, setp};
use crate::core::response::{header_value, Response};
use crate::core::types::{Feature, OpWith, OutVal};
use crate::feature::support::{fopt_bool, fres_status};
use crate::utility::binary::{
    aborted, cut_utf8, io_error, max_buffer, plugin_inactive, sdk_error, stream_failed, BinaryCall,
    BinaryExt, BinaryReadStream, BinarySource, SessionCall, Sink, SlotInfos,
};
use crate::utility::clean::clean_str;
use crate::utility::media::{body_bytes, retry_after_ms, RAW_BODY};
use crate::utility::option::{feature_path, path};
use crate::utility::transfer::{
    answered_file, body_failure, call_cancelled, content_coding, content_range, header_integer,
    length_failure, numeric_option, range_answered, transfer_limits, HeaderInt, SAFE_MAX,
};
use crate::utility::voxgigstruct::Value;

const PROGRESS_INTERVAL: Duration = Duration::from_millis(100);

const DIGESTS: [&str; 2] = ["sha-512", "sha-256"];

const DEFAULT_MAX_BYTES: u64 = 1073741824;

const ATTEMPTS: u64 = 5;

const POLL: Duration = Duration::from_millis(10);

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
    // The partial a token names, checked before any request, as a sink
    // that writes on from its end.
    fn resume(&self, file: &str, overwrite: bool, token: &ResumeToken) -> Res<Box<dyn ChunkSink>>;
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
    // A sink that can keep its partial for a later resume answers true, and
    // the rest of these with it.
    fn keeps(&self) -> bool {
        false
    }
    fn part(&self) -> String {
        String::new()
    }
    // The bytes the partial holds.
    fn size(&self) -> u64 {
        0
    }
    fn truncate(&mut self) -> Res<()> {
        Ok(())
    }
    // The partial's bytes so far.
    fn read(&mut self, _each: &mut dyn FnMut(&[u8])) -> Res<()> {
        Ok(())
    }
    fn keep(&mut self) {}
    fn sha256(&self) -> String {
        String::new()
    }
}

#[doc(hidden)]
pub type FileWrite = dyn Fn(&mut dyn std::io::Write, &[u8]) -> std::io::Result<usize>;
#[doc(hidden)]
pub type FileTruncate = dyn Fn(&dyn Fn(u64) -> std::io::Result<()>, u64) -> std::io::Result<()>;

thread_local! {
    // The calls the fs plugin's sink writes and cuts its partial through:
    // the platform's own, replaced only by this SDK's suite. They take the
    // plugin's file as a writer and its truncation, so only the plugin names
    // the file system.
    #[doc(hidden)]
    pub static FILE_WRITE: RefCell<Rc<FileWrite>> =
        RefCell::new(Rc::new(|file: &mut dyn std::io::Write, buf: &[u8]| std::io::Write::write(file, buf)));
    #[doc(hidden)]
    pub static FILE_TRUNCATE: RefCell<Rc<FileTruncate>> =
        RefCell::new(Rc::new(|cut: &dyn Fn(u64) -> std::io::Result<()>, len: u64| cut(len)));
}

// The loop that resumes a broken save(), and the check of a caller's token.
pub trait ResumePlugin {
    fn check(
        &self,
        token: &ResumeToken,
        owner: &Owner,
        cleaned: &BTreeMap<String, String>,
        slot: &str,
    ) -> Res<ResumeToken>;
    fn receive(
        &self,
        env: &ResumeEnv,
        ctx: &Rc<Context>,
        response: &Rc<RefCell<Response>>,
        transfer: &Rc<RefCell<Transfer>>,
        expect: Expect,
        out: Box<dyn ChunkSink>,
    ) -> Res<()>;
}

// The entity a save belongs to: where its tokens are kept, and what a
// token must name.
pub struct Owner {
    pub infos: SlotInfos,
    pub entity: String,
    pub matched: BTreeMap<String, String>,
}

// What the resume plugin needs of this module, as values, so the feature
// compiles without it.
pub struct ResumeEnv {
    pub options: Value,
    pub digest: Option<Rc<dyn DigestPlugin>>,
    // An answer checked as a first answer is, into a sink.
    pub expect: Box<dyn Fn(&Rc<Context>, &Response, &Rc<RefCell<Transfer>>) -> Res<Expect>>,
    pub body: fn(&mut Response) -> Box<dyn Read>,
    pub offered_digest: fn(&str) -> Option<Offered>,
    pub owner: Rc<Owner>,
}

impl ResumeEnv {
    // The slot's last kept partial, a convenience: the call that kept it
    // also has it on its error.
    pub fn keep_token(&self, token: ResumeToken) {
        self.owner.infos.borrow_mut().tokens.insert(token.slot.clone(), token);
    }

    // A call forgets the slot's token only when it is that call's own partial.
    pub fn drop_token(&self, slot: &str, part: &str) {
        let mut records = self.owner.infos.borrow_mut();
        if records.tokens.get(slot).map_or(false, |t| t.part == part) {
            records.tokens.remove(slot);
        }
    }
}

// An upload session's dialect, over an answer's headers by lowercased name.
pub trait SessionPlugin {
    fn name(&self) -> &'static str;
    fn dialect(&self) -> &'static str;
    fn revision(&self) -> &'static str;
    fn offset_headers(&self) -> Vec<(String, String)>;
    fn append_headers(&self, offset: u64, length: u64, last: bool) -> Vec<(String, String)>;
    fn offset_of(&self, headers: &SessionAnswer) -> HeaderInt;
    fn size_of(&self, headers: &SessionAnswer) -> HeaderInt;
    fn limit_of(&self, _headers: &SessionAnswer) -> Option<u64> {
        None
    }
    // Whether the dialect says when an upload is complete, and what it says.
    fn signals(&self) -> bool {
        false
    }
    fn complete_of(&self, _headers: &SessionAnswer) -> Option<bool> {
        None
    }
}

pub type SessionAnswer = BTreeMap<String, String>;

#[derive(Clone, Default)]
pub struct Plugins {
    pub stream: Option<Rc<dyn StreamPlugin>>,
    pub fs: Option<Rc<dyn FsPlugin>>,
    pub digest: Option<Rc<dyn DigestPlugin>>,
    pub resume: Option<Rc<dyn ResumePlugin>>,
    pub session_tus: Option<Rc<dyn SessionPlugin>>,
    pub session_rufh: Option<Rc<dyn SessionPlugin>>,
}

// Unicode's format characters (category Cf), the bidirectional and
// zero-width ones among them; std has no category table.
const FORMAT_CHARS: [(u32, u32); 21] = [
    (0x00AD, 0x00AD), (0x0600, 0x0605), (0x061C, 0x061C), (0x06DD, 0x06DD), (0x070F, 0x070F),
    (0x0890, 0x0891), (0x08E2, 0x08E2), (0x180E, 0x180E), (0x200B, 0x200F), (0x202A, 0x202E),
    (0x2060, 0x2064), (0x2066, 0x206F), (0xFEFF, 0xFEFF), (0xFFF9, 0xFFFB), (0x110BD, 0x110BD),
    (0x110CD, 0x110CD), (0x13430, 0x1343F), (0x1BCA0, 0x1BCA3), (0x1D173, 0x1D17A),
    (0xE0001, 0xE0001), (0xE0020, 0xE007F),
];

// Controls (C0, C1), line and paragraph separators, format characters, and
// the characters a file system reserves.
fn unsafe_char(c: char) -> bool {
    let n = c as u32;
    n <= 0x1f
        || (0x7f..=0x9f).contains(&n)
        || 0x2028 == n
        || 0x2029 == n
        || FORMAT_CHARS.iter().any(|(a, b)| (*a..=*b).contains(&n))
        || matches!(c, ':' | '*' | '?' | '"' | '<' | '>' | '|')
}

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never a dotfile, `.` or `..`.
pub fn safe_name(name: &str) -> Option<String> {
    let last = name.rsplit(['/', '\\']).next().unwrap_or("");
    let cleaned: String = last.chars().filter(|c| !unsafe_char(*c)).collect();
    let mut base = cleaned.trim_start_matches('.').trim_end_matches(['.', ' ']).to_string();
    if base.chars().all(|c| '.' == c || c.is_whitespace()) {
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
    Some(cut_utf8(&base, 255))
}

fn percent_decode(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if b'%' == bytes[i] {
            let hex = bytes.get(i + 1..i + 3)?;
            if !hex.iter().all(|b| b.is_ascii_hexdigit()) {
                return None;
            }
            out.push(u8::from_str_radix(std::str::from_utf8(hex).ok()?, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

// The parameters after a Content-Disposition type, by lowercased name: each
// value a token or a quoted string, so a quoted value never holds a
// parameter. The first of a repeated name counts.
pub fn disposition_params(header: &str) -> Vec<(String, String)> {
    let chars: Vec<char> = header.chars().collect();
    let find = |c: char, from: usize| (from..chars.len()).find(|i| chars[*i] == c);
    let mut params: Vec<(String, String)> = Vec::new();
    let mut at = find(';', 0);
    while let Some(semi_at) = at {
        let Some(eq) = find('=', semi_at + 1) else {
            break;
        };
        if let Some(semi) = find(';', semi_at + 1).filter(|s| *s < eq) {
            at = Some(semi);
            continue;
        }
        let name: String = chars[semi_at + 1..eq].iter().collect::<String>().trim().to_ascii_lowercase();
        let mut i = eq + 1;
        while i < chars.len() && (' ' == chars[i] || '\t' == chars[i]) {
            i += 1;
        }
        let mut value = String::new();
        if i < chars.len() && '"' == chars[i] {
            i += 1;
            while i < chars.len() && '"' != chars[i] {
                if '\\' == chars[i] && i + 1 < chars.len() {
                    i += 1;
                }
                value.push(chars[i]);
                i += 1;
            }
            at = find(';', i);
        } else {
            at = find(';', i);
            value = chars[i.min(chars.len())..at.unwrap_or(chars.len())].iter().collect::<String>().trim().to_string();
        }
        if !params.iter().any(|(n, _)| *n == name) {
            params.push((name, value));
        }
    }
    params
}

// An extended `filename*` wins over a plain `filename`, which stands in
// when the extended one does not decode as UTF-8.
pub fn disposition_name(header: &str) -> Option<String> {
    let params = disposition_params(header);
    let param = |name: &str| params.iter().find(|(n, _)| n == name).map(|(_, v)| v.clone());
    if let Some(ext) = param("filename*") {
        if 6 <= ext.len() && ext.is_char_boundary(6) && ext[..6].eq_ignore_ascii_case("utf-8'") {
            if let Some((_, encoded)) = ext[6..].split_once('\'') {
                if let Some(decoded) = percent_decode(encoded) {
                    return safe_name(&decoded);
                }
            }
        }
    }
    safe_name(&param("filename")?)
}

// A digest a server offers. A SHA-2 value that is not `:<base64>:` is
// invalid, never no digest.
#[derive(Clone, Debug, PartialEq)]
pub struct Offered {
    pub algorithm: String,
    pub value: String,
    pub invalid: bool,
}

fn digest_value(text: &str) -> bool {
    let Some(inner) = text.strip_prefix(':').and_then(|t| t.strip_suffix(':')) else {
        return false;
    };
    let b = inner.as_bytes();
    let alpha = |c: &u8| c.is_ascii_alphanumeric() || b'+' == *c || b'/' == *c;
    if b.is_empty() || 0 != b.len() % 4 {
        return false;
    }
    let pad = b.iter().rev().take_while(|c| b'=' == **c).count();
    pad <= 2 && b[..b.len() - pad].iter().all(alpha)
}

// Digest fields: the strongest SHA-2 digest offered, if any. The last of a
// repeated algorithm counts.
pub fn offered_digest(header: &str) -> Option<Offered> {
    let mut found: Vec<(String, String)> = Vec::new();
    for item in header.split(',') {
        let Some((alg, value)) = item.split_once('=') else {
            continue;
        };
        let alg = alg.trim().to_ascii_lowercase();
        if alg.is_empty() || !alg.bytes().all(|b| b.is_ascii_alphanumeric() || b'-' == b) {
            continue;
        }
        found.retain(|(a, _)| *a != alg);
        found.push((alg, value.trim().to_string()));
    }
    let offered: Vec<&(String, String)> =
        DIGESTS.iter().filter_map(|alg| found.iter().find(|(a, _)| a == alg)).collect();
    if let Some((alg, _)) = offered.iter().find(|(_, v)| !digest_value(v)) {
        return Some(Offered { algorithm: alg.clone(), value: String::new(), invalid: true });
    }
    offered.first().map(|(a, v)| Offered { algorithm: a.clone(), value: v[1..v.len() - 1].to_string(), invalid: false })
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
            (Some(start), Some(length)) if start <= SAFE_MAX - length + 1 => Some(ByteRange::Span { start, length }),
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
            if let Some(client) = ctx.client() {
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
        if let Some(run) = &t.session {
            for (name, value) in &run.headers {
                set_header(&headers, name, value);
            }
        }
        if "read" == t.direction {
            for (name, value) in self.core.file_headers(&t) {
                set_header(&headers, name, &value);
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

    fn pre_done(&mut self, ctx: &Rc<Context>) {
        session::done(ctx);
        let Some(transfer) = ctx.transfer() else {
            return;
        };
        session::answer(ctx, &transfer);
        if transfer.borrow().tick.is_none() || "write" != transfer.borrow().direction {
            return;
        }
        sent(&mut transfer.borrow_mut());
        let (status, headers) = match ctx.result.borrow().as_ref() {
            Some(r) => (r.borrow().status, r.borrow().headers.clone()),
            None => (0, Value::Noval),
        };
        stored(&transfer, status, &headers);
    }
}

// What an upload's answer says of the stored version.
fn stored(transfer: &Rc<RefCell<Transfer>>, status: i64, headers: &Value) {
    let mut t = transfer.borrow_mut();
    let etag = header_value(headers, "etag");
    let info = TransferInfo {
        status,
        size: Some(t.count),
        etag: Some(etag).filter(|e| !e.is_empty()),
        ..Default::default()
    };
    t.status = Some(status);
    t.info = Some(info);
}

// A body from memory went whole in one attempt; a streamed one counted itself.
fn sent(t: &mut Transfer) {
    if 0 == t.attempt {
        t.attempt = 1;
        t.count = t.total.unwrap_or(0);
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
pub struct Expect {
    pub length: Option<u64>,
    pub cap: Option<u64>,
    pub cap_name: String,
    pub digest: Option<(String, String)>,
    pub coded: bool,
}

pub struct BinaryCore {
    options: RefCell<Value>,
    plugins: Plugins,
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

    // What a request for a file asks of it: a part, unchanged, uncoded.
    fn file_headers(&self, t: &Transfer) -> Vec<(&'static str, String)> {
        let mut out = Vec::new();
        if let Some(range) = &t.range {
            out.push(("range", range_header(range)));
        }
        if self.identity() {
            out.push(("accept-encoding", "identity".to_string()));
        }
        if let Some(v) = &t.if_range {
            out.push(("if-range", v.clone()));
        }
        out
    }

    // The API answers for a file that is still to be made with status 202 and a
    // time to wait. A GET is then sent again, after `idle` at the latest, and in
    // one call fewer times than `attempts`.
    fn ready(
        &self,
        ctx: &Rc<Context>,
        transfer: &Rc<RefCell<Transfer>>,
        method: &str,
        ask: &dyn Fn() -> Res<Value>,
    ) -> Res<Value> {
        let attempts = numeric_option(&getp(&self.options.borrow(), "attempts"), ATTEMPTS, 1);
        loop {
            let response = ask()?;
            let asked = Some(202) == fres_status(&response) && method.eq_ignore_ascii_case("GET");
            let wait = retry_after_ms(&header_value(&getp(&response, "headers"), "retry-after"), now_ms());
            let waits = 1 + transfer.borrow().waits;
            let Some(wait) = wait.filter(|_| asked && waits < attempts) else {
                return Ok(response);
            };
            transfer.borrow_mut().waits = waits;
            *ctx.stream_in.borrow_mut() = None;
            self.pause(ctx, wait, &|| call_cancelled(ctx))?;
        }
    }

    // Waits as long as an answer asks, after `idle` at the latest.
    fn pause(&self, ctx: &Rc<Context>, wait: i64, stop: &dyn Fn() -> bool) -> Res<()> {
        let (_, idle) = transfer_limits(ctx);
        let wait = u64::try_from(wait).unwrap_or(0);
        let end = Instant::now() + Duration::from_millis(if 0 < idle { wait.min(idle) } else { wait });
        loop {
            if stop() {
                return Err(aborted());
            }
            let left = end.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Ok(());
            }
            std::thread::sleep(left.min(POLL));
        }
    }

    fn transfer(
        self: &Rc<Self>,
        slot: &str,
        direction: &str,
        opts: &Value,
        ctrl: &BinaryCtrl,
    ) -> Rc<RefCell<Transfer>> {
        let transfer = Rc::new(RefCell::new(Transfer::new(slot, direction)));
        {
            let mut t = transfer.borrow_mut();
            t.if_match = get_str(opts, "ifMatch");
            t.if_none_match = get_str(opts, "ifNoneMatch");
            t.cancel = ctrl.cancel.clone();
            t.signal = Some(getp(&ctrl.ctrl, "signal"));
        }
        let weak: Weak<RefCell<Transfer>> = Rc::downgrade(&transfer);
        if "read" == direction {
            let (core, own) = (self.clone(), weak.clone());
            transfer.borrow_mut().ready = Some(Rc::new(move |ctx, method, ask| match own.upgrade() {
                Some(transfer) => core.ready(ctx, &transfer, method, ask),
                None => ask(),
            }));
        }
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
                        restarted: t.restarted.unwrap_or(1 < t.attempt),
                    }
                };
                // A report never changes the transfer it reports on: a
                // callback that panics is dropped here. No borrow of the
                // record is held across the call, so an unwind leaves it
                // whole; a panic set to abort ends the process regardless.
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| progress(&p)));
            }
        }));
        transfer
    }

    fn plugin_missing(&self, what: &str, name: &str) -> ProjectNameError {
        plugin_inactive(what, name)
    }

    // A stream handed to its caller is recorded as handed over, uncounted.
    fn read(
        self: &Rc<Self>,
        call: &BinaryCall,
        opts: &Value,
        ctrl: &BinaryCtrl,
        mode: Mode,
        streamed: bool,
        owner: Option<Rc<Owner>>,
        from: Option<ResumeToken>,
    ) -> Res<Rc<RefCell<Transfer>>> {
        self.allowed(call)?;
        let range = if from.is_some() { None } else { parse_range(opts)? };
        let transfer = self.transfer(&call.slot, call.direction, opts, ctrl);
        {
            let mut t = transfer.borrow_mut();
            t.range = range;
            t.accept_whole = getp(opts, "acceptWhole") == Value::Bool(true);
            t.streamed = streamed;
            t.keep_partial = getp(opts, "keepPartial") == Value::Bool(true);
            // A token's request: the rest of its file, only if unchanged.
            if let Some(token) = from {
                t.range = Some(ByteRange::Span { start: token.offset, length: token.size - token.offset });
                t.accept_whole = true;
                t.if_range = Some(token.etag.clone());
                t.resume_from = Some(token);
            }
        }
        let defer = matches!(mode, Mode::Defer);
        let core = self.clone();
        let weak = Rc::downgrade(&transfer);
        transfer.borrow_mut().receive = Some(Rc::new(move |ctx: &Rc<Context>, response: &Rc<RefCell<Response>>| {
            match weak.upgrade() {
                Some(t) => core.receive(ctx, response, &t, &mode, owner.clone()),
                None => Ok(()),
            }
        }));

        (call.run)(call.select.clone(), ctrl.ctrl.clone(), OpWith { sources: Vec::new(), transfer: Some(transfer.clone()) })?;

        if !defer {
            self.finish(call, &transfer);
        }
        Ok(transfer)
    }

    // The record first, so the last report sees info().
    fn finish(&self, call: &BinaryCall, transfer: &Rc<RefCell<Transfer>>) {
        self.record(call, transfer);
        tick(transfer, true);
    }

    fn record(&self, call: &BinaryCall, transfer: &Rc<RefCell<Transfer>>) {
        if let Some(info) = transfer.borrow().info.clone() {
            call.infos.borrow_mut().infos.insert(call.slot.clone(), info);
        }
    }

    fn receive(
        self: &Rc<Self>,
        ctx: &Rc<Context>,
        response: &Rc<RefCell<Response>>,
        transfer: &Rc<RefCell<Transfer>>,
        mode: &Mode,
        owner: Option<Rc<Owner>>,
    ) -> Res<()> {
        let memory = matches!(mode, Mode::Memory);
        let checked = self.expect(ctx, &response.borrow(), transfer, memory);
        let expect = match checked {
            Ok(expect) => expect,
            Err(e) => {
                // A refused answer lets its connection go.
                response.borrow_mut().stream = None;
                return Err(e);
            }
        };

        if let Mode::Sink(factory) = mode {
            let Some(factory) = factory.borrow_mut().take() else {
                return Ok(());
            };
            let info = transfer.borrow().info.clone().unwrap_or_default();
            let mut sink = match factory(ctx, &info) {
                Ok(sink) => sink,
                Err(e) => {
                    response.borrow_mut().stream = None;
                    return Err(e);
                }
            };
            // A sink that can be kept is resumed through, where the plugin is.
            if let (Some(resume), Some(owner), true) = (&self.plugins.resume, owner, sink.keeps()) {
                let env = self.resume_env(owner);
                return resume.receive(&env, ctx, response, transfer, expect, sink);
            }
            let mut chunks = self.verified(response, transfer, expect);
            return match read_all(&mut chunks, |chunk| sink.write(chunk)) {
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
            };
        }

        let mut chunks = self.verified(response, transfer, expect);
        if memory {
            let mut out = Vec::new();
            read_all(&mut chunks, |chunk| {
                out.extend_from_slice(chunk);
                Ok(())
            })?;
            transfer.borrow_mut().bytes = Some(out);
            return Ok(());
        }
        let op = ctx.op.borrow().name.clone();
        let prefix = format!("ProjectNameSDK: {}: ", if op.is_empty() { "unknown operation" } else { op.as_str() });
        transfer.borrow_mut().chunks = Some(Box::new(Reported { inner: Box::new(chunks), prefix }));
        Ok(())
    }

    // One attempt's body, counted and checked as it is read.
    fn verified(&self, response: &Rc<RefCell<Response>>, transfer: &Rc<RefCell<Transfer>>, expect: Expect) -> Verified {
        let inner = body_reader(&mut response.borrow_mut());
        let hasher = match (&expect.digest, &self.plugins.digest) {
            (Some((alg, _)), Some(plugin)) => Some(plugin.hasher(alg)),
            _ => None,
        };
        {
            let mut t = transfer.borrow_mut();
            t.attempt += 1;
            t.count = 0;
        }
        Verified { inner, transfer: transfer.clone(), expect, hasher, done: false }
    }

    fn resume_env(self: &Rc<Self>, owner: Rc<Owner>) -> ResumeEnv {
        let core = self.clone();
        ResumeEnv {
            options: self.options.borrow().clone(),
            digest: self.plugins.digest.clone(),
            expect: Box::new(move |ctx, response, transfer| core.expect(ctx, response, transfer, false)),
            body: body_reader,
            offered_digest,
            owner,
        }
    }

    // A save's entity, where the resume plugin is there to keep its tokens.
    fn owner(&self, call: &BinaryCall) -> Option<Rc<Owner>> {
        self.plugins.resume.as_ref()?;
        Some(Rc::new(Owner {
            infos: call.infos.clone(),
            entity: call.entity_name.clone(),
            matched: (call.matched)(),
        }))
    }

    // The checks an answer must pass before a byte of it is taken, and what
    // its body must then add up to.
    fn expect(&self, ctx: &Rc<Context>, response: &Response, transfer: &Rc<RefCell<Transfer>>, memory: bool) -> Res<Expect> {
        let headers = &response.headers;
        let status = response.status;
        let mut info = TransferInfo { status, ..Default::default() };
        let (range, accept_whole, resuming) = {
            let mut t = transfer.borrow_mut();
            t.status = Some(status);
            t.info = Some(info.clone());
            (t.range.clone(), t.accept_whole, t.resume_from.is_some())
        };
        let refuse = |info: TransferInfo, e: ProjectNameError| -> Res<Expect> {
            transfer.borrow_mut().info = Some(info);
            Err(e)
        };

        // Only a 200, or a 206 to a range, carries the file; any other answer
        // is its status's error, before a sink exists.
        if 200 != status && 206 != status {
            let mut e = err("request_status", &format!("request: {}: {}", status, response.status_text));
            e.status = status;
            return refuse(info, e);
        }

        let linked = transfer.borrow().media.clone();
        let ty = match answered_file(ctx, headers, self.identity(), linked.as_deref()) {
            Ok(ty) => ty,
            Err(e) => return refuse(info, e),
        };
        let encoded = !content_coding(headers).is_empty();
        info.ty = Some(ty);

        let etag = header_value(headers, "etag");
        if !etag.is_empty() {
            info.etag = Some(etag);
        }
        info.name = disposition_name(&header_value(headers, "content-disposition"));

        let declared = match if encoded { HeaderInt::Absent } else { header_integer(headers, "content-length") } {
            HeaderInt::Unfit => {
                return refuse(info, err("binary_too_large", "response: body declares a length that does not fit a safe integer"))
            }
            HeaderInt::Value(n) => Some(n),
            HeaderInt::Absent => None,
        };
        let mut length = declared;

        if 206 == status {
            let answered = content_range(&header_value(headers, "content-range"));
            let Some((first, lastbyte, total)) = answered.filter(|_| range_answered(&range, answered)) else {
                if resuming {
                    return refuse(info, err(
                        "binary_resume_invalid",
                        "The resume token does not fit this download: the server answered a range other than the rest of the file.",
                    ));
                }
                return refuse(info, err(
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
            return refuse(info, err(
                "binary_range_ignored",
                "The server answered the whole file where a range was asked for; pass acceptWhole: true to take it.",
            ));
        } else if declared.is_some() {
            info.size = declared;
        }

        transfer.borrow_mut().total = length;

        let max = max_buffer(ctx) as u64;
        if let (true, Some(length)) = (memory, length) {
            if length > max {
                return refuse(info, err(
                    "binary_too_large",
                    &format!("response: body of {} bytes exceeds {} ({} bytes)", length, path("limit.buffer"), max),
                ));
            }
        }

        let repr = if 206 == status { String::new() } else { header_value(headers, "repr-digest") };
        let named = offered_digest(&header_value(headers, "content-digest")).or_else(|| offered_digest(&repr));
        // Both digest fields cover the coded bytes, and a coded answer reaches
        // the SDK decoded: neither can be compared.
        let digest = if encoded { None } else { named.clone() };
        if let Some(d) = digest.as_ref().filter(|d| d.invalid) {
            return refuse(info, err(
                "binary_digest_mismatch",
                &format!("The server's {} digest is not a base64 value.", d.algorithm),
            ));
        }
        let require = fopt_bool(&self.options.borrow(), "requireDigest", false);
        // A token's partial answer: the plugin asks for a digest of the whole file.
        if digest.is_none() && require && !(206 == status && resuming) {
            return refuse(info, err(
                "binary_digest_required",
                &if encoded {
                    format!("The server answered a coded file, whose digest cannot be verified, and this SDK \
                        requires one (option {}).", feature_path("binary", "requireDigest"))
                } else {
                    format!("The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option {}).",
                        feature_path("binary", "requireDigest"))
                },
            ));
        }
        if let Some(n) = named.as_ref().filter(|n| encoded && !n.invalid) {
            info.digest = Some(DigestInfo { algorithm: n.algorithm.clone(), verified: false, reason: Some("coded".to_string()) });
        }
        if let Some(d) = &digest {
            if self.plugins.digest.is_none() && require {
                return refuse(info, err(
                    "binary_feature_inactive",
                    "A digest cannot be verified without the binary feature's digest plugin, which this SDK does not have active.",
                ));
            }
            info.digest = Some(DigestInfo { algorithm: d.algorithm.clone(), verified: false, reason: None });
        }
        transfer.borrow_mut().info = Some(info);

        let max_bytes = numeric_option(&getp(&self.options.borrow(), "maxBytes"), DEFAULT_MAX_BYTES, 0);
        Ok(Expect {
            length,
            cap: if memory { Some(max) } else if length.is_none() { Some(max_bytes) } else { None },
            cap_name: if memory { path("limit.buffer") } else { feature_path("binary", "maxBytes") },
            digest: if self.plugins.digest.is_some() { digest.map(|d| (d.algorithm, d.value)) } else { None },
            coded: encoded,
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
                .map_err(|e| sdk_error(&e).unwrap_or_else(|| stream_failed(&e)))?;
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

// A response's body as a reader: the transport's stream, else its bytes.
fn body_reader(response: &mut Response) -> Box<dyn Read> {
    if let Some(stream) = response.stream.take() {
        return stream;
    }
    let bytes = match &response.body {
        Value::Noval | Value::Null => Vec::new(),
        Value::Str(s) => s.as_bytes().to_vec(),
        other => body_bytes(other).unwrap_or_default(),
    };
    Box::new(std::io::Cursor::new(bytes))
}

fn read_all(reader: &mut Verified, mut each: impl FnMut(&[u8]) -> Res<()>) -> Res<()> {
    let mut buf = vec![0u8; 65536];
    loop {
        let n = reader.step(&mut buf)?;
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
    fn check_end(&mut self) -> Res<()> {
        let count = self.transfer.borrow().count;
        if let Some(e) = length_failure(count, self.expect.length, true) {
            return Err(e);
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

    // A read blocked on the network is not interrupted: ureq exposes no
    // socket to shut down. A cancel is seen at the next chunk, or when the
    // idle limit ends the read.
    fn step(&mut self, buf: &mut [u8]) -> Res<usize> {
        if self.done {
            return Ok(0);
        }
        if self.transfer.borrow().cancelled() {
            return Err(aborted());
        }
        let n = match self.inner.read(buf) {
            Ok(n) => n,
            Err(_) if self.transfer.borrow().cancelled() => return Err(aborted()),
            Err(e) => {
                let count = self.transfer.borrow().count;
                return Err(body_failure(e, count, self.expect.length));
            }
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
        if let Some(e) = length_failure(count, self.expect.length, false) {
            return Err(e);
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

// A body read after its operation: a failure there reaches no hook, so it
// carries the prefix the operation's own errors carry, once.
struct Reported {
    inner: Box<dyn Read>,
    prefix: String,
}

impl Read for Reported {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        self.inner.read(buf).map_err(|e| match sdk_error(&e) {
            Some(mut found) => {
                if !found.msg.starts_with(&self.prefix) {
                    found.msg = format!("{}{}", self.prefix, found.msg);
                }
                io_error(found)
            }
            None => e,
        })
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
        let transfer = self.read(call, opts, &ctrl, Mode::Memory, false, None, None)?;
        let bytes = transfer.borrow_mut().bytes.take();
        Ok(bytes.unwrap_or_default())
    }

    fn stream(self: Rc<Self>, call: &BinaryCall, opts: &Value, ctrl: BinaryCtrl) -> Res<BinaryReadStream> {
        if self.plugins.stream.is_none() {
            return Err(self.plugin_missing("stream()", "stream"));
        }
        let transfer = self.read(call, opts, &ctrl, Mode::Defer, true, None, None)?;
        let chunks = self.deferred(call, &transfer)?;
        Ok(BinaryReadStream::new(chunks, transfer))
    }

    // A caller's writer is borrowed, so its copy runs once the operation is done.
    fn pipe(self: Rc<Self>, call: &BinaryCall, sink: Sink, opts: &Value, ctrl: BinaryCtrl) -> Res<()> {
        if self.plugins.stream.is_none() {
            return Err(self.plugin_missing("pipe()", "stream"));
        }
        let transfer = self.read(call, opts, &ctrl, Mode::Defer, false, None, None)?;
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

    fn save(
        self: Rc<Self>,
        call: &BinaryCall,
        path: &str,
        resume: Option<&ResumeToken>,
        opts: &Value,
        ctrl: BinaryCtrl,
    ) -> Res<()> {
        let Some(fs) = self.plugins.fs.clone() else {
            return Err(self.plugin_missing("save()", "fs"));
        };
        self.allowed(call)?;
        let owner = self.owner(call);
        let from = match (resume, &self.plugins.resume, &owner) {
            (None, _, _) => None,
            (Some(token), Some(plugin), Some(owner)) => {
                // The token an error carries is a cleaned copy, its match too.
                let clean = |text: &String| match &call.ctx {
                    Some(ctx) => clean_str(ctx, text),
                    None => text.clone(),
                };
                let cleaned = owner.matched.iter().map(|(k, v)| (clean(k), clean(v))).collect();
                Some(plugin.check(token, owner, &cleaned, &call.slot)?)
            }
            _ => return Err(self.plugin_missing("save() with a resume token", "resume")),
        };
        let overwrite = getp(opts, "overwrite") == Value::Bool(true);
        let file = fs.target(path, overwrite)?;
        let kept = match &from {
            Some(token) => Some(fs.resume(&file, overwrite, token)?),
            None => None,
        };
        let factory: SinkFactory = Box::new(move |_ctx, _info| match kept {
            Some(sink) => Ok(sink),
            None => fs.sink(&file, overwrite),
        });
        self.read(call, opts, &ctrl, Mode::Sink(RefCell::new(Some(factory))), false, owner, from)?;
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
            let given = info.name.clone();
            let name = given.clone().or(fallback).ok_or_else(|| {
                err(
                    "binary_path_refused",
                    "The server gave no usable file name, and saveInto() was given none in its name option.",
                )
            })?;
            // overwrite is the caller's say over the caller's own name only.
            let own = given.is_none() && overwrite;
            let file = fs.target(&fs.inside(&into, &name)?, own).map_err(|e| match &given {
                Some(_) if "binary_exists" == e.code => err(
                    "binary_exists",
                    &format!(
                        "The server named the file \"{}\", and a file of that name exists: a name the server gives never replaces a file.",
                        name
                    ),
                ),
                _ => e,
            })?;
            fs.sink(&file, own)
        });
        let owner = self.owner(call);
        self.read(call, opts, &ctrl, Mode::Sink(RefCell::new(Some(factory))), false, owner, None)?;
        Ok(())
    }

    fn put(self: Rc<Self>, call: &BinaryCall, source: BinarySource, opts: &Value, ctrl: BinaryCtrl) -> Res<()> {
        self.allowed(call)?;
        let transfer = self.transfer(&call.slot, call.direction, opts, &ctrl);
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
        sent(&mut transfer.borrow_mut());
        self.finish(call, &transfer);
        Ok(())
    }

    fn session_send(
        self: Rc<Self>,
        call: &SessionCall,
        source: BinarySource,
        opts: &Value,
        ctrl: BinaryCtrl,
    ) -> Res<()> {
        session::send(&self, call, source, opts, ctrl)
    }

    fn session_token(&self, call: &SessionCall) -> Res<SessionToken> {
        Ok(session::token(call))
    }

    fn session_resume(&self, call: &SessionCall, token: &SessionToken) -> Res<SessionState> {
        session::resume(call, token)
    }
}

impl BinaryCore {
    // A context for a source read outside an operation: an upload's digest.
    fn ctx_for(&self, _call: &BinaryCall) -> Res<Rc<Context>> {
        Ok(Context::new(Default::default(), None))
    }
}
