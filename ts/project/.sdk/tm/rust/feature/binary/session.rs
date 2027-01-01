// An upload session's driver: send() is a loop over the entity's own
// operations, reading the offset and appending from it in chunks, each one
// run of the pipeline; the dialect's plugin says what goes on the wire.

use std::cell::RefCell;
use std::io::Read;
use std::rc::Rc;
use std::time::Instant;

use ring::digest::{Context as Hash, SHA256};

use super::{denied, whole, BinaryCore, SessionAnswer, SessionPlugin, PROGRESS_INTERVAL};
use crate::core::context::Context;
use crate::core::control::{BinaryCtrl, Progress, SessionRun, SessionState, SessionToken, Transfer};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, getpath, jo};
use crate::core::response::header_value;
use crate::core::types::OpWith;
use crate::utility::binary::{
    io_error, item_text, plugin_inactive, sdk_error, stream_failed, BinarySource, SessionCall, SourceContent,
};
use crate::utility::clean::{base64_encode, clean_add};
use crate::utility::media::RAW_BODY;
use crate::utility::origin::{api_origin, server_url};
use crate::utility::param::list_items;
use crate::utility::transfer::{
    capability_forms, cross_origin, join_url, numeric_option, transfer_hosts, url_parts, HeaderInt,
};
use crate::utility::voxgigstruct::Value;

type Res<T> = Result<T, ProjectNameError>;

const CHUNK: u64 = 8388608;

const ATTEMPTS: u64 = 5;

// The least a server may hold an append to while more than that is left.
const APPEND_FLOOR: u64 = 1024;

fn err(code: &str, msg: &str) -> ProjectNameError {
    ProjectNameError::new(code, msg)
}

fn gone(status: i64) -> ProjectNameError {
    let mut e = err(
        "binary_session_expired",
        &format!("The upload session is gone (HTTP {}): it expired or was abandoned; open a new one.", status),
    );
    e.status = status;
    e
}

fn conflict(why: &str) -> ProjectNameError {
    let mut e = err("binary_session_conflict", &format!("The session {}.", why));
    e.status = 409;
    e
}

// A length or offset beyond the integer the transfer record counts in.
fn unfit() -> ProjectNameError {
    conflict("answered an offset or a length that does not fit a safe integer")
}

fn spent() -> ProjectNameError {
    err(
        "binary_source_spent",
        "A stream source is read once: an append that failed after its bytes left cannot be sent again. \
         Send a source that can be read again (bytes or a file) to resume.",
    )
}

fn invalid(why: &str) -> ProjectNameError {
    err("binary_resume_invalid", &format!("The resume token {}.", why))
}

fn plugin_name(dialect: &str) -> Option<&'static str> {
    match dialect {
        "tus" => Some("session-tus"),
        "ietf" => Some("session-rufh"),
        _ => None,
    }
}

// The URL is on an origin the entity's operations go to: the client's base, or
// a server that one of them declares.
fn own_origin(ctx: &Rc<Context>, entity: &str, url: &str) -> bool {
    let ops: Vec<Value> = match getpath(&["entity", entity, "op"], &ctx.config.borrow()) {
        Value::Map(ops) => ops.borrow().iter().map(|(_, op)| op.clone()).collect(),
        _ => Vec::new(),
    };
    let points = ops.iter().flat_map(|op| list_items(&getp(op, "points")));
    let servers = points.flat_map(|point| list_items(&getp(&point, "servers")));
    let origins = servers.map(|server| Value::Str(server_url(ctx, &server).url)).collect();
    api_origin(ctx, url, &jo(vec![("origins", Value::list(origins))]))
}

// The API's own origin, or a host the hosts option names.
fn reachable(ctx: &Rc<Context>, own: bool, url: &str) -> bool {
    let hosts = transfer_hosts(ctx);
    own || url_parts(url)
        .map_or(false, |parts| hosts.contains(&parts.hostname) || hosts.contains(&parts.host))
}

fn cancelled(ctrl: &BinaryCtrl) -> bool {
    ctrl.cancel.as_ref().map_or(false, |c| c.load(std::sync::atomic::Ordering::SeqCst))
        || crate::core::helpers::cancelled(&getp(&ctrl.ctrl, "signal"))
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
struct Prefix {
    base: Hash,
    run: Hash,
    at: u64,
    run_at: u64,
}

impl Prefix {
    fn new() -> Prefix {
        Prefix { base: Hash::new(&SHA256), run: Hash::new(&SHA256), at: 0, run_at: 0 }
    }

    fn feed(&mut self, at: u64, chunk: &[u8]) {
        let end = at + chunk.len() as u64;
        if at <= self.run_at && self.run_at < end {
            self.run.update(&chunk[(self.run_at - at) as usize..]);
            self.run_at = end;
        }
    }

    fn digest(&self) -> String {
        base64_encode(self.base.clone().finish().as_ref())
    }
}

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails.
struct Cursor {
    source: BinarySource,
    reader: Option<Box<dyn Read>>,
    at: u64,
    failed: bool,
    prefix: Option<Prefix>,
}

type CursorRef = Rc<RefCell<Cursor>>;

impl Cursor {
    fn replayable(&self) -> bool {
        self.source.replayable()
    }

    // The digest moves to a stated offset; false when the bytes up to it
    // cannot be read again.
    fn settle(&mut self, ctx: &Context, offset: u64) -> Res<bool> {
        let replayable = self.replayable();
        let Some(prefix) = self.prefix.as_mut() else {
            return Ok(false);
        };
        if offset != prefix.run_at {
            if !replayable {
                return Ok(false);
            }
            let from = if offset < prefix.at { 0 } else { prefix.at };
            prefix.run = if 0 == from { Hash::new(&SHA256) } else { prefix.base.clone() };
            prefix.run_at = from;
            let mut reader = self.source.open_at(ctx, from)?.take(offset - from);
            let mut buf = vec![0u8; 65536];
            loop {
                let n = reader.read(&mut buf).map_err(|e| sdk_error(&e).unwrap_or_else(|| stream_failed(&e)))?;
                if 0 == n {
                    break;
                }
                prefix.run.update(&buf[..n]);
                prefix.run_at += n as u64;
            }
            if offset != prefix.run_at {
                return Ok(false);
            }
        }
        prefix.base = prefix.run.clone();
        prefix.at = offset;
        Ok(true)
    }

    // No append reads a source that declares no bytes: what it gives is seen here.
    fn check_empty(&mut self, ctx: &Context) -> Res<()> {
        if Some(0) == self.source.known_size() {
            let mut reader = self.source.open_at(ctx, 0)?;
            reader.read(&mut [0u8]).map_err(|e| sdk_error(&e).unwrap_or_else(|| stream_failed(&e)))?;
            if !self.replayable() {
                self.reader = Some(reader);
            }
        }
        Ok(())
    }

    // The caller's source is let go: a stream dropped.
    fn release(&mut self) {
        self.reader = None;
        self.failed = true;
        if let Some(content) = &self.source.content {
            content.release();
        }
    }
}

// One append's share of a source. It has no release of its own: the request
// that sends it never lets the caller's stream go between appends.
struct SliceContent {
    cursor: CursorRef,
    start: u64,
    length: u64,
}

impl SourceContent for SliceContent {
    fn kind(&self) -> &'static str {
        "bytes"
    }

    fn size(&self) -> Option<u64> {
        Some(self.length)
    }

    fn replayable(&self) -> bool {
        self.cursor.borrow().replayable()
    }

    fn open(&self, ctx: &Context) -> Res<Box<dyn Read>> {
        let mut c = self.cursor.borrow_mut();
        let inner = if c.replayable() {
            Some(c.source.open_at(ctx, self.start)?)
        } else {
            if c.reader.is_none() && !c.failed {
                c.reader = Some(c.source.open_at(ctx, self.start)?);
                c.at = self.start;
            }
            if c.failed || self.start != c.at {
                return Err(spent());
            }
            None
        };
        Ok(Box::new(SliceReader { cursor: self.cursor.clone(), inner, start: self.start, left: self.length }))
    }
}

struct SliceReader {
    cursor: CursorRef,
    // A source read again has its own reader; a stream's is the cursor's.
    inner: Option<Box<dyn Read>>,
    start: u64,
    left: u64,
}

impl Read for SliceReader {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if 0 == self.left || buf.is_empty() {
            return Ok(0);
        }
        let want = buf.len().min(self.left.min(65536) as usize);
        let mut c = self.cursor.borrow_mut();
        let n = match self.inner.as_mut() {
            Some(inner) => inner.read(&mut buf[..want])?,
            None => match c.reader.as_mut() {
                Some(reader) => reader.read(&mut buf[..want])?,
                None => return Err(io_error(spent())),
            },
        };
        if 0 == n {
            return Err(io_error(err(
                "binary_source_refused",
                &format!("The source ended {} bytes before the size the session was given.", self.left),
            )));
        }
        let at = if self.inner.is_some() {
            self.start
        } else {
            let at = c.at;
            c.at += n as u64;
            at
        };
        if let Some(prefix) = c.prefix.as_mut() {
            prefix.feed(at, &buf[..n]);
        }
        if self.inner.is_some() {
            self.start += n as u64;
        }
        self.left -= n as u64;
        Ok(n)
    }
}

struct Offset {
    offset: u64,
    size: Option<u64>,
    limit: Option<u64>,
    complete: Option<bool>,
}

fn transfer(dialect: &Rc<dyn SessionPlugin>, phase: &str, headers: Vec<(String, String)>, ctrl: &BinaryCtrl)
    -> Rc<RefCell<Transfer>> {
    let mut t = Transfer::new("", "write");
    t.cancel = ctrl.cancel.clone();
    t.signal = Some(getp(&ctrl.ctrl, "signal"));
    // The feature's own transfer, which reports to no caller.
    t.tick = Some(Rc::new(|_| {}));
    t.session = Some(SessionRun {
        dialect: dialect.dialect().to_string(),
        phase: phase.to_string(),
        headers,
        answer: None,
    });
    Rc::new(RefCell::new(t))
}

fn answered(transfer: &Rc<RefCell<Transfer>>) -> SessionAnswer {
    transfer.borrow().session.as_ref().and_then(|s| s.answer.clone()).unwrap_or_default()
}

fn offset_read(call: &SessionCall, dialect: &Rc<dyn SessionPlugin>, ctrl: &BinaryCtrl) -> Res<Offset> {
    let t = transfer(dialect, "offset", dialect.offset_headers(), ctrl);
    let opwith = OpWith { sources: Vec::new(), transfer: Some(t.clone()) };
    if let Err(e) = (call.run)(call.def.offset, Value::empty_map(), ctrl.ctrl.clone(), opwith) {
        return Err(if 404 == e.status || 410 == e.status { gone(e.status) } else { e });
    }
    let answer = answered(&t);
    let record = (call.data)();
    let (told, stated) = (dialect.offset_of(&answer), dialect.size_of(&answer));
    if matches!(told, HeaderInt::Unfit) || matches!(stated, HeaderInt::Unfit) {
        return Err(unfit());
    }
    Ok(Offset {
        offset: match told {
            HeaderInt::Value(n) => n,
            _ => whole(&getp(&record, "offset"), 0.0).unwrap_or(0),
        },
        size: match stated {
            HeaderInt::Value(n) => Some(n),
            _ => whole(&getp(&record, "size"), 0.0),
        },
        limit: dialect.limit_of(&answer),
        complete: dialect.complete_of(&answer),
    })
}

fn append(
    call: &SessionCall,
    t: &Rc<RefCell<Transfer>>,
    cursor: &CursorRef,
    offset: u64,
    length: u64,
    ctrl: &BinaryCtrl,
) -> Res<()> {
    let ty = cursor.borrow().source.ty.clone();
    let slice = SliceContent { cursor: cursor.clone(), start: offset, length };
    let body = BinarySource::from_content(Rc::new(slice), None, ty.as_deref());
    t.borrow_mut().total = Some(length);
    let opwith = OpWith { sources: vec![(RAW_BODY.to_string(), body)], transfer: Some(t.clone()) };
    (call.run)(call.def.append, Value::empty_map(), ctrl.ctrl.clone(), opwith)?;
    Ok(())
}

// Every offset the server states after the first read: within what was sent
// and the size; one behind what it acknowledged is a rewind, which no later
// success forgives.
struct Judge {
    size: u64,
    attempts: u64,
    sent: u64,
    acked: u64,
    rewinds: u64,
}

impl Judge {
    fn stated(&mut self, told: u64) -> Res<u64> {
        if self.size < told || self.sent.max(self.acked) < told {
            return Err(conflict("answered an offset past the bytes sent or the size of the upload"));
        }
        if told < self.acked {
            self.rewinds += 1;
            if self.attempts <= self.rewinds {
                return Err(conflict(
                    "moved its offset back behind bytes it had acknowledged, more often than the attempts option allows",
                ));
            }
        }
        self.acked = self.acked.max(told);
        Ok(told)
    }

    // The server's word completes an upload at its last byte, and refuses one before it.
    fn completes(&self, at: u64, said: Option<bool>, signals: bool) -> Res<bool> {
        if Some(true) == said && at < self.size {
            return Err(conflict("marked the upload complete before its last byte"));
        }
        Ok(at == self.size && (!signals || Some(true) == said))
    }
}

pub(super) fn send(
    core: &Rc<BinaryCore>,
    call: &SessionCall,
    source: BinarySource,
    opts: &Value,
    ctrl: BinaryCtrl,
) -> Res<()> {
    let name = plugin_name(call.def.dialect);
    let dialect = match name {
        Some("session-tus") => core.plugins.session_tus.clone(),
        Some(_) => core.plugins.session_rufh.clone(),
        None => None,
    };
    let Some(dialect) = dialect else {
        return Err(plugin_inactive("send()", name.unwrap_or("session")));
    };
    if !core.allows("write") {
        return Err(denied("write"));
    }
    {
        let state = call.state.borrow();
        if let Some(location) = &state.location {
            let own = url_parts(location).map_or(false, |parts| Some(parts.origin()) == state.origin);
            if !reachable(&call.ctx, own, location) {
                return Err(err(
                    "binary_redirect_refused",
                    "The upload session is on another origin, which no append reaches unless the binary \
                     feature's hosts option names it.",
                ));
            }
        }
    }
    let cursor = Rc::new(RefCell::new(Cursor { source, reader: None, at: 0, failed: false, prefix: None }));
    let out = send_loop(core, call, &dialect, &cursor, opts, &ctrl);
    cursor.borrow_mut().release();
    out
}

fn send_loop(
    core: &Rc<BinaryCore>,
    call: &SessionCall,
    dialect: &Rc<dyn SessionPlugin>,
    cursor: &CursorRef,
    opts: &Value,
    ctrl: &BinaryCtrl,
) -> Res<()> {
    let ctx = &call.ctx;
    if let Some(status) = call.state.borrow().refused {
        return Err(conflict(&format!("ended with HTTP {} and takes no more bytes: open a new one", status)));
    }
    let options = getp(&core.options.borrow(), "session");
    let attempts = numeric_option(&getp(&options, "attempts"), ATTEMPTS, 1);
    let mut chunk = numeric_option(&getp(opts, "chunk"), numeric_option(&getp(&options, "chunk"), CHUNK, 1), 1);
    let signals = dialect.signals();

    let progress = ctrl.progress.clone();
    let last: RefCell<Option<Instant>> = RefCell::new(None);
    let attempt = std::cell::Cell::new(1u32);
    // A report never changes the send it reports on: a callback that panics
    // is dropped here, outside any append.
    let report = |offset: u64, size: u64, last_call: bool| {
        let Some(progress) = &progress else {
            return;
        };
        let now = Instant::now();
        let due = last.borrow().map_or(true, |l| PROGRESS_INTERVAL <= now - l);
        if last_call || due {
            *last.borrow_mut() = Some(now);
            let p = Progress {
                slot: String::new(),
                direction: "write".to_string(),
                count: offset,
                total: Some(size),
                attempt: attempt.get(),
                restarted: 1 < attempt.get(),
            };
            let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| progress(&p)));
        }
    };

    let first = offset_read(call, dialect, ctrl)?;
    let state = call.state.clone();
    let known: Vec<u64> = [
        whole(&getp(opts, "size"), 0.0),
        cursor.borrow().source.known_size(),
        state.borrow().size,
        first.size,
    ]
    .into_iter()
    .flatten()
    .collect();
    let Some(&size) = known.first() else {
        return Err(err(
            "binary_source_refused",
            "send() needs the size of what it sends: give a source that knows it, or the size option.",
        ));
    };
    if known.iter().any(|n| *n != size) {
        return Err(if state.borrow().resumed {
            err("binary_resume_invalid", "The source is not the file the session holds: their sizes differ.")
        } else {
            err("binary_source_refused", "The source's size, the size option and the session's size do not agree.")
        });
    }
    if size < first.offset {
        return Err(conflict("answered an offset past the size of the upload"));
    }
    if let Some(limit) = first.limit {
        if limit < APPEND_FLOOR && limit < size - first.offset {
            return Err(conflict(&format!(
                "limits an append to {} bytes, below the least this SDK sends ({})",
                limit, APPEND_FLOOR
            )));
        }
        chunk = chunk.min(limit);
    }
    state.borrow_mut().size = Some(size);

    verify(ctx, &state, cursor, first.offset)?;
    cursor.borrow_mut().check_empty(ctx)?;

    let mut offset = first.offset;
    let mut judge = Judge { size, attempts, sent: offset, acked: offset, rewinds: 0 };
    let mut failures = 0u64;
    let mut complete = judge.completes(offset, first.complete, signals)?;

    let settle = |at: u64| -> Res<()> {
        let mut c = cursor.borrow_mut();
        let digest = if c.settle(ctx, at)? { c.prefix.as_ref().map(|p| p.digest()) } else { None };
        if digest.is_none() {
            c.prefix = None;
        }
        let mut s = state.borrow_mut();
        s.offset = Some(at);
        s.sha256 = digest;
        Ok(())
    };

    while !complete {
        let length = chunk.min(size - offset);
        let end = offset + length;
        let last_append = end == size;
        judge.sent = judge.sent.max(end);

        let t = transfer(dialect, "append", dialect.append_headers(offset, length, last_append), ctrl);
        if let Err(e) = append(call, &t, cursor, offset, length, ctrl) {
            if "request_aborted" == e.code || cancelled(ctrl) {
                return Err(e);
            }
            // The upload is whole, and what it was for refused it: no append changes that.
            if 400 <= e.status && signals && Some(true) == dialect.complete_of(&answered(&t)) {
                state.borrow_mut().refused = Some(e.status);
                return Err(e);
            }
            if 404 == e.status || 410 == e.status {
                return Err(gone(e.status));
            }
            if !cursor.borrow().replayable() {
                cursor.borrow_mut().failed = true;
                return Err(if "binary_source_spent" == e.code { e } else { spent() });
            }
            failures += 1;
            attempt.set(attempt.get() + 1);
            if attempts <= failures {
                return Err(e);
            }
            let read = offset_read(call, dialect, ctrl)?;
            settle(judge.stated(read.offset)?)?;
            offset = read.offset;
            complete = judge.completes(offset, read.complete, signals)?;
            continue;
        }

        let answer = answered(&t);
        let confirms = if signals { dialect.complete_of(&answer) } else { None };
        let moved = match dialect.offset_of(&answer) {
            HeaderInt::Unfit => return Err(unfit()),
            HeaderInt::Value(n) => n,
            // An answer that says only whether the upload is complete took the whole append.
            HeaderInt::Absent if !last_append && confirms.is_some() => end,
            HeaderInt::Absent => {
                if !(signals && last_append) {
                    return Err(conflict("answered an append without the offset it reached"));
                }
                if Some(true) != confirms {
                    let read = offset_read(call, dialect, ctrl)?;
                    settle(judge.stated(read.offset)?)?;
                    offset = read.offset;
                    if !judge.completes(offset, read.complete, signals)? {
                        return Err(conflict("did not confirm the upload complete"));
                    }
                    break;
                }
                size
            }
        };
        let was = offset;
        offset = judge.stated(moved)?;
        settle(offset)?;
        if Some(true) == confirms {
            complete = judge.completes(offset, confirms, signals)?;
        }
        if last_append && offset == size {
            if last_confirms(signals, confirms) {
                complete = true;
            } else {
                let read = offset_read(call, dialect, ctrl)?;
                settle(judge.stated(read.offset)?)?;
                offset = read.offset;
                complete = judge.completes(offset, read.complete, signals)?;
                if !complete {
                    return Err(conflict("did not confirm the upload complete"));
                }
            }
        } else if offset <= was {
            failures += 1;
            attempt.set(attempt.get() + 1);
            if attempts <= failures {
                return Err(conflict("took no bytes of an append, more often than the attempts option allows"));
            }
            continue;
        } else {
            failures = 0;
        }
        report(offset, size, false);
    }

    report(offset, size, true);
    Ok(())
}

// The last append's answer, at the whole size, completes the upload unless
// the dialect says it does not: an IETF answer without Upload-Complete is
// taken as complete, as the reference takes it (an open point).
fn last_confirms(signals: bool, confirms: Option<bool>) -> bool {
    !signals || Some(false) != confirms
}

// A source that can be read from its start must begin with the bytes the
// session already holds, as far as a digest of them was kept.
fn verify(ctx: &Rc<Context>, state: &Rc<RefCell<SessionState>>, cursor: &CursorRef, offset: u64) -> Res<()> {
    let mut c = cursor.borrow_mut();
    c.prefix = Some(Prefix::new());
    let (held, at) = {
        let s = state.borrow();
        (s.sha256.clone(), s.offset)
    };
    if let (Some(held), Some(at), true) = (held, at, c.replayable()) {
        if !c.settle(ctx, at)? || Some(held) != c.prefix.as_ref().map(|p| p.digest()) {
            return Err(err(
                "binary_resume_invalid",
                &format!("The source is not the file the session holds: its first {} bytes differ.", at),
            ));
        }
    }
    let digest = if c.settle(ctx, offset)? { c.prefix.as_ref().map(|p| p.digest()) } else { None };
    if digest.is_none() {
        c.prefix = None;
    }
    let mut s = state.borrow_mut();
    s.offset = Some(offset);
    s.sha256 = digest;
    Ok(())
}

fn capability(ctx: &Rc<Context>, token: &SessionToken) {
    if let Some(url) = &token.url {
        session_capability(ctx, url);
    }
    for value in token.matched.values() {
        clean_add(ctx, value);
    }
}

// The session keeps its URL, so the URL's mask outlives the call that met it.
fn session_capability(ctx: &Rc<Context>, url: &str) {
    for form in capability_forms(ctx, url) {
        clean_add(ctx, &form);
    }
}

pub(super) fn token(call: &SessionCall) -> SessionToken {
    let state = call.state.borrow().clone();
    let record = (call.data)();
    let mut matched = std::collections::BTreeMap::new();
    let id = getp(&record, "id");
    if !id.is_nullish() {
        matched.insert("id".to_string(), item_text(&id));
    }
    if let Value::Map(m) = (call.matched)() {
        for (k, v) in m.borrow().iter() {
            // from_json() takes no list and no map in a token's match.
            if !v.is_nullish() && !matches!(v, Value::List(_) | Value::Map(_)) {
                matched.insert(k.clone(), item_text(v));
            }
        }
    }
    let token = SessionToken {
        entity: call.entity_name.clone(),
        dialect: call.def.dialect.to_string(),
        matched,
        offset: state.offset.unwrap_or(0),
        size: state.size.or_else(|| whole(&getp(&record, "size"), 0.0)),
        url: state.location.clone(),
        sha256: state.sha256.clone().filter(|_| state.offset.is_some()),
        refused: state.refused,
    };
    capability(&call.ctx, &token);
    token
}

fn digest_form(text: &str) -> bool {
    let b = text.as_bytes();
    44 == b.len() && b'=' == b[43] && b[..43].iter().all(|c| c.is_ascii_alphanumeric() || b'+' == *c || b'/' == *c)
}

pub(super) fn resume(call: &SessionCall, token: &SessionToken) -> Res<SessionState> {
    let ctx = &call.ctx;
    if call.entity_name != token.entity || call.def.dialect != token.dialect {
        return Err(invalid("is for another entity or dialect"));
    }
    if token.size.map_or(false, |size| size < token.offset) {
        return Err(invalid("holds an offset past its size"));
    }
    if token.sha256.as_deref().map_or(false, |d| !digest_form(d)) {
        return Err(invalid("holds a digest that is not a SHA-256 value"));
    }
    if token.refused.is_some() {
        return Err(invalid("is of an upload that was refused: open a new one"));
    }
    let (mut location, mut origin) = (None, None);
    if let Some(url) = &token.url {
        let parts = url_parts(url).filter(|p| "http" == p.scheme || "https" == p.scheme);
        let Some(parts) = parts else {
            return Err(invalid("holds a session URL that is not http or https"));
        };
        if parts.credentials {
            return Err(invalid("holds a session URL with credentials in it"));
        }
        if !reachable(ctx, own_origin(ctx, &call.entity_name, url), url) {
            return Err(invalid("holds a session URL on an origin this client does not reach"));
        }
        origin = Some(parts.origin());
        location = Some(parts.href);
    }
    capability(ctx, token);
    Ok(SessionState {
        location,
        origin,
        size: token.size,
        offset: Some(token.offset),
        sha256: token.sha256.clone(),
        resumed: true,
        refused: None,
    })
}

// A create of a session entity says where the session is.
pub(super) fn done(ctx: &Rc<Context>) {
    if "create" != ctx.op.borrow().name {
        return;
    }
    let Some(cell) = ctx.entity().and_then(|e| e.binary_session()) else {
        return;
    };
    let Some(result) = ctx.result.borrow().clone() else {
        return;
    };
    if !result.borrow().ok {
        return;
    }
    let Some(url) = ctx.spec.borrow().as_ref().map(|s| s.borrow().url.clone()) else {
        return;
    };
    let Some(from) = url_parts(&url) else {
        return;
    };
    let location = header_value(&result.borrow().headers, "location");
    let mut state = cell.borrow_mut();
    state.origin = Some(from.origin());
    if !location.is_empty() {
        state.location = join_url(&url, &location);
        if let Some(at) = state.location.as_ref().filter(|at| cross_origin(&url, at)) {
            session_capability(ctx, at);
        }
    }
}

// The record a session run's answer leaves for the driver.
pub(super) fn answer(ctx: &Rc<Context>, transfer: &Rc<RefCell<Transfer>>) {
    if transfer.borrow().session.is_none() {
        return;
    }
    let mut out = SessionAnswer::new();
    if let Some(result) = ctx.result.borrow().as_ref() {
        if let Value::Map(m) = &result.borrow().headers {
            for (k, v) in m.borrow().iter() {
                out.insert(k.to_ascii_lowercase(), item_text(v));
            }
        }
    }
    if let Some(run) = transfer.borrow_mut().session.as_mut() {
        run.answer = Some(out);
    }
}
