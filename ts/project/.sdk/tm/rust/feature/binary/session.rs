// An upload session's driver: a loop that reads the offset and appends from
// it in chunks, whichever way the session is reached. send() reaches it by the
// entity's own operations, each one run of the pipeline.

use std::cell::RefCell;
use std::io::Read;
use std::rc::Rc;

use ring::digest::{Context as Hash, SHA256};

use super::{denied, whole, BinaryCore, SessionAnswer, SessionPlugin};
use crate::core::context::Context;
use crate::core::control::{tick, BinaryCtrl, SessionCell, SessionRun, SessionState, SessionToken, Transfer};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, getpath, jo, now_ms};
use crate::core::response::header_value;
use crate::core::types::OpWith;
use crate::utility::binary::{
    aborted, io_error, item_text, plugin_inactive, sdk_error, stream_failed, BinarySource, SessionCall, SourceContent,
};
use crate::utility::clean::{base64_encode, clean_add};
use crate::utility::media::{retry_after_ms, RAW_BODY};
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

// The refusals that say how long to wait before another request.
const WAITED: [i64; 2] = [429, 503];

fn err(code: &str, msg: &str) -> ProjectNameError {
    ProjectNameError::new(code, msg)
}

// `sent` says that the file's last bytes went to the session before.
fn gone(status: i64, sent: bool) -> ProjectNameError {
    let arrived = if sent {
        " The last bytes of the file had been sent to it, so the file may have arrived."
    } else {
        ""
    };
    let mut e = err(
        "binary_session_expired",
        &format!(
            "The upload session is gone (HTTP {}): it expired or was abandoned; open a new one.{}",
            status, arrived
        ),
    );
    e.status = status;
    e
}

pub(super) fn conflict(why: &str) -> ProjectNameError {
    let mut e = err("binary_session_conflict", &format!("The session {}.", why));
    e.status = 409;
    e
}

pub(super) fn unfit() -> ProjectNameError {
    conflict("answered no offset that can be read, or an offset or a length that does not fit a safe integer")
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

// What a read of a session says. An offset is `own` where the SDK counted it,
// which says nothing of a lost answer.
#[derive(Default)]
pub(super) struct SessionRead {
    pub offset: u64,
    pub size: Option<u64>,
    pub limit: Option<u64>,
    pub complete: Option<bool>,
    pub own: bool,
}

// What an append's answer says of the session: its refusal as `err`, and as
// `after` the time that the refusal asks to wait.
pub(super) struct SessionSaid {
    pub offset: HeaderInt,
    pub complete: Option<bool>,
    pub err: Option<ProjectNameError>,
    pub after: String,
}

// How the loop reaches a session.
pub(super) trait SessionWay {
    fn ctx(&self) -> Rc<Context>;
    // The call that the loop runs for, as its messages name it.
    fn call(&self) -> &'static str;
    // Whether the dialect says when an upload is complete.
    fn signals(&self) -> bool;
    // Each append but the last is a multiple of `grain`, and none is over `most`.
    fn grain(&self) -> u64 {
        1
    }
    fn most(&self) -> Option<u64> {
        None
    }
    // False where the dialect has no empty append.
    fn empty(&self) -> bool {
        true
    }
    // The size of each append but the last, where the way has a say in it.
    fn cut(&self, _size: u64, _chunk: u64) -> Option<u64> {
        None
    }
    fn offset(&self) -> Res<SessionRead>;
    fn append(&self, cursor: &CursorRef, offset: u64, length: u64, last: bool) -> Res<SessionSaid>;
    // Told of each offset that the loop goes on from.
    fn keep(&self, _state: &SessionState) {}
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
pub(super) struct Cursor {
    pub source: BinarySource,
    reader: Option<Box<dyn Read>>,
    at: u64,
    failed: bool,
    prefix: Option<Prefix>,
}

pub(super) type CursorRef = Rc<RefCell<Cursor>>;

impl Cursor {
    fn new(source: BinarySource) -> Cursor {
        Cursor { source, reader: None, at: 0, failed: false, prefix: None }
    }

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
        if offset == prefix.at {
            prefix.run = prefix.base.clone();
            prefix.run_at = offset;
            return Ok(true);
        }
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

    // The digest of the bytes before an offset, for as long as one can be kept.
    fn settled(&mut self, ctx: &Context, at: u64) -> Res<Option<String>> {
        if !self.settle(ctx, at)? {
            self.prefix = None;
        }
        Ok(self.prefix.as_ref().map(Prefix::digest))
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

pub(super) fn slice(cursor: &CursorRef, start: u64, length: u64) -> BinarySource {
    let (name, ty) = {
        let held = cursor.borrow();
        (held.source.name.clone(), held.source.ty.clone())
    };
    let content = SliceContent { cursor: cursor.clone(), start, length };
    BinarySource::from_content(Rc::new(content), name.as_deref(), ty.as_deref())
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

// A session reached by its entity's own operations, each request one run of the
// pipeline; the dialect's plugin says what goes on the wire.
struct EntityWay<'a> {
    call: &'a SessionCall<'a>,
    dialect: Rc<dyn SessionPlugin>,
    ctrl: &'a BinaryCtrl,
}

impl EntityWay<'_> {
    fn transfer(&self, phase: &str, headers: Vec<(String, String)>) -> Rc<RefCell<Transfer>> {
        let mut t = Transfer::new("", "write");
        t.cancel = self.ctrl.cancel.clone();
        t.signal = Some(getp(&self.ctrl.ctrl, "signal"));
        // The feature's own transfer, which reports to no caller.
        t.tick = Some(Rc::new(|_| {}));
        t.session = Some(SessionRun {
            dialect: self.dialect.dialect().to_string(),
            phase: phase.to_string(),
            headers,
            answer: None,
        });
        Rc::new(RefCell::new(t))
    }

    fn run(&self, op: &str, sources: Vec<(String, BinarySource)>, t: &Rc<RefCell<Transfer>>) -> Res<()> {
        let opwith = OpWith { sources, transfer: Some(t.clone()) };
        (self.call.run)(op, Value::empty_map(), self.ctrl.ctrl.clone(), opwith)
    }
}

fn answered(transfer: &Rc<RefCell<Transfer>>) -> SessionAnswer {
    transfer.borrow().session.as_ref().and_then(|s| s.answer.clone()).unwrap_or_default()
}

impl SessionWay for EntityWay<'_> {
    fn ctx(&self) -> Rc<Context> {
        self.call.ctx.clone()
    }

    fn call(&self) -> &'static str {
        "send()"
    }

    fn signals(&self) -> bool {
        self.dialect.signals()
    }

    fn offset(&self) -> Res<SessionRead> {
        let t = self.transfer("offset", self.dialect.offset_headers());
        self.run(self.call.def.offset, Vec::new(), &t)?;
        let answer = answered(&t);
        let record = (self.call.data)();
        let (told, stated) = (self.dialect.offset_of(&answer), self.dialect.size_of(&answer));
        if matches!(told, HeaderInt::Unfit) || matches!(stated, HeaderInt::Unfit) {
            return Err(unfit());
        }
        Ok(SessionRead {
            offset: match told {
                HeaderInt::Value(n) => n,
                _ => whole(&getp(&record, "offset"), 0.0).unwrap_or(0),
            },
            size: match stated {
                HeaderInt::Value(n) => Some(n),
                _ => whole(&getp(&record, "size"), 0.0),
            },
            limit: self.dialect.limit_of(&answer),
            complete: self.dialect.complete_of(&answer),
            own: false,
        })
    }

    fn append(&self, cursor: &CursorRef, offset: u64, length: u64, last: bool) -> Res<SessionSaid> {
        let t = self.transfer("append", self.dialect.append_headers(offset, length, last));
        t.borrow_mut().total = Some(length);
        let body = vec![(RAW_BODY.to_string(), slice(cursor, offset, length))];
        let err = self.run(self.call.def.append, body, &t).err();
        let answer = answered(&t);
        Ok(SessionSaid {
            offset: self.dialect.offset_of(&answer),
            complete: self.dialect.complete_of(&answer),
            err,
            after: answer.get("retry-after").cloned().unwrap_or_default(),
        })
    }
}

fn spoken(core: &Rc<BinaryCore>, dialect: &str, what: &str) -> Res<Rc<dyn SessionPlugin>> {
    let name = plugin_name(dialect);
    let plugin = match name {
        Some("session-tus") => core.plugins.session_tus.clone(),
        Some(_) => core.plugins.session_rufh.clone(),
        None => None,
    };
    plugin.ok_or_else(|| plugin_inactive(what, name.unwrap_or("session")))
}

pub(super) fn send(
    core: &Rc<BinaryCore>,
    call: &SessionCall,
    source: BinarySource,
    opts: &Value,
    ctrl: BinaryCtrl,
) -> Res<()> {
    let dialect = spoken(core, call.def.dialect, "send()")?;
    if !core.allows("write") {
        return Err(denied("write"));
    }
    origins(call)?;
    let transfer = core.transfer("", "write", &Value::Noval, &ctrl);
    let way = EntityWay { call, dialect, ctrl: &ctrl };
    drive(core, &way, &call.state, source, &transfer, opts)?;
    tick(&transfer, true);
    Ok(())
}

// A session URL is a capability and no request follows it. One on another
// origin refuses the session unless the hosts option names its host.
fn origins(call: &SessionCall) -> Res<()> {
    let state = call.state.borrow();
    let Some(location) = &state.location else {
        return Ok(());
    };
    let own = url_parts(location).map_or(false, |parts| Some(parts.origin()) == state.origin);
    if reachable(&call.ctx, own, location) {
        return Ok(());
    }
    Err(err(
        "binary_redirect_refused",
        "The upload session is on another origin, which no append reaches unless the binary \
         feature's hosts option names it.",
    ))
}

// Sends a source to a session, however it is reached, and lets the source go.
// The transfer is the whole upload's: what it has moved is what was acknowledged.
pub(super) fn drive(
    core: &Rc<BinaryCore>,
    way: &dyn SessionWay,
    state: &SessionCell,
    source: BinarySource,
    transfer: &Rc<RefCell<Transfer>>,
    opts: &Value,
) -> Res<()> {
    let cursor = Rc::new(RefCell::new(Cursor::new(source)));
    let out = send_loop(core, way, state, &cursor, transfer, opts);
    cursor.borrow_mut().release();
    out
}

// Where an upload stands: what was sent, and what the server acknowledged.
struct Course<'a> {
    way: &'a dyn SessionWay,
    ctx: Rc<Context>,
    state: &'a SessionCell,
    cursor: &'a CursorRef,
    size: u64,
    attempts: u64,
    offset: u64,
    acked: u64,
    sent: u64,
    rewinds: u64,
    // Whether the session may hold the file's last bytes: they were sent to it.
    tail: bool,
    complete: bool,
}

impl Course<'_> {
    fn read(&self) -> Res<SessionRead> {
        self.way.offset().map_err(|e| match e.status {
            404 | 410 => gone(e.status, self.tail),
            _ => e,
        })
    }

    // An offset the server states: whole, within what was sent and the size;
    // one behind what it acknowledged is a rewind, which no later success
    // forgives.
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
    fn judge(&mut self, said: Option<bool>) -> Res<()> {
        if Some(true) == said && self.offset < self.size {
            return Err(conflict("marked the upload complete before its last byte"));
        }
        self.complete = self.offset == self.size && (!self.way.signals() || Some(true) == said);
        Ok(())
    }

    fn settle(&mut self, at: u64) -> Res<()> {
        let digest = self.cursor.borrow_mut().settled(&self.ctx, at)?;
        self.offset = at;
        {
            let mut state = self.state.borrow_mut();
            state.offset = Some(at);
            state.sha256 = digest;
        }
        self.kept();
        Ok(())
    }

    fn kept(&self) {
        let state = self.state.borrow().clone();
        self.way.keep(&state);
    }

    fn reread(&mut self) -> Res<()> {
        let again = self.read()?;
        let at = self.stated(again.offset)?;
        self.settle(at)?;
        self.judge(again.complete)?;
        self.tail = self.offset == self.size || (again.own && self.tail);
        Ok(())
    }
}

fn send_loop(
    core: &Rc<BinaryCore>,
    way: &dyn SessionWay,
    state: &SessionCell,
    cursor: &CursorRef,
    transfer: &Rc<RefCell<Transfer>>,
    opts: &Value,
) -> Res<()> {
    let ctx = way.ctx();
    let signals = way.signals();
    if let Some(status) = state.borrow().refused {
        return Err(conflict(&format!("ended with HTTP {} and takes no more bytes: open a new one", status)));
    }
    let options = getp(&core.options.borrow(), "session");
    let attempts = numeric_option(&getp(&options, "attempts"), ATTEMPTS, 1);
    let mut chunk = numeric_option(&getp(opts, "chunk"), numeric_option(&getp(&options, "chunk"), CHUNK, 1), 1);

    let (held, holds) = (state.borrow().size, state.borrow().offset);
    let mut course = Course {
        way,
        ctx: ctx.clone(),
        state,
        cursor,
        size: 0,
        attempts,
        offset: 0,
        acked: 0,
        sent: 0,
        rewinds: 0,
        tail: held.map_or(false, |size| 1 <= size) && held == holds,
        complete: false,
    };

    let first = course.read()?;
    let known: Vec<u64> = [
        whole(&getp(opts, "size"), 0.0),
        cursor.borrow().source.known_size(),
        held,
        first.size,
    ]
    .into_iter()
    .flatten()
    .collect();
    let Some(&size) = known.first() else {
        return Err(err(
            "binary_source_refused",
            &format!(
                "{} needs the size of what it sends: give a source that knows it, or the size option.",
                way.call()
            ),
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
    let grain = way.grain();
    chunk = chunk.min(way.most().unwrap_or(chunk));
    chunk = way.cut(size, chunk).unwrap_or_else(|| grain.max(chunk - chunk % grain));
    state.borrow_mut().size = Some(size);

    verify(&ctx, state, cursor, first.offset)?;
    let empty = cursor.borrow_mut().check_empty(&ctx);
    if transfer.borrow().cancelled() {
        return Err(aborted());
    }
    empty?;
    course.kept();

    course.size = size;
    course.offset = first.offset;
    course.acked = first.offset;
    course.sent = first.offset;
    let mut attempt = 1u32;
    let mut failures = 0u64;
    let mut refusal: Option<ProjectNameError> = None;
    let counted = |offset: u64, attempt: u32| {
        let mut t = transfer.borrow_mut();
        t.count = offset;
        t.total = Some(size);
        t.attempt = attempt;
    };
    course.judge(first.complete)?;

    while !course.complete {
        let offset = course.offset;
        let length = chunk.min(size - offset);
        if 0 == length && !way.empty() {
            return Err(refusal.unwrap_or_else(|| conflict("holds the whole file and has not completed it")));
        }
        let end = offset + length;
        let last = end == size;
        let before = course.tail;
        course.tail = before || last;
        course.sent = course.sent.max(end);
        let said = way.append(cursor, offset, length, last)?;
        let confirms = said.complete;
        if let Some(e) = said.err {
            if "request_aborted" == e.code || transfer.borrow().cancelled() {
                return Err(e);
            }
            // The upload is whole, and what it was for refused it: no append changes that.
            if 400 <= e.status && Some(true) == confirms {
                state.borrow_mut().refused = Some(e.status);
                return Err(e);
            }
            if 404 == e.status || 410 == e.status {
                return Err(gone(e.status, before));
            }
            if !cursor.borrow().replayable() {
                cursor.borrow_mut().failed = true;
                return Err(if "binary_source_spent" == e.code { e } else { spent() });
            }
            failures += 1;
            attempt += 1;
            if attempts <= failures {
                return Err(e);
            }
            wait(core, &ctx, e.status, &said.after, transfer);
            refusal = Some(e).filter(|e| 400 <= e.status);
            course.reread()?;
            continue;
        }

        let moved = match said.offset {
            HeaderInt::Unfit => return Err(unfit()),
            HeaderInt::Value(n) => n,
            // An answer that says only whether the upload is complete took the whole append.
            HeaderInt::Absent if !last && confirms.is_some() => end,
            HeaderInt::Absent => {
                if !(signals && last) {
                    return Err(conflict("answered an append without the offset it reached"));
                }
                if Some(true) != confirms {
                    course.reread()?;
                    if !course.complete {
                        return Err(conflict("did not confirm the upload complete"));
                    }
                    break;
                }
                size
            }
        };
        let at = course.stated(moved)?;
        course.settle(at)?;
        if Some(true) == confirms {
            course.judge(confirms)?;
        }
        if last && course.offset == size {
            // An IETF answer without Upload-Complete is taken as complete, as
            // the reference takes it (an open point).
            if !signals || Some(false) != confirms {
                course.complete = true;
            } else {
                course.reread()?;
                if !course.complete {
                    return Err(conflict("did not confirm the upload complete"));
                }
            }
        } else if course.offset <= offset {
            failures += 1;
            attempt += 1;
            if attempts <= failures {
                return Err(conflict("took no bytes of an append, more often than the attempts option allows"));
            }
            continue;
        } else {
            failures = 0;
        }
        counted(course.offset, attempt);
        tick(transfer, false);
    }
    counted(course.offset, attempt);
    Ok(())
}

// The time that a refusal names passes before the session is asked again, by a
// request that fails at once where the call was given up on.
fn wait(core: &BinaryCore, ctx: &Rc<Context>, status: i64, after: &str, transfer: &Rc<RefCell<Transfer>>) {
    if let (true, Some(ms)) = (WAITED.contains(&status), retry_after_ms(after, now_ms())) {
        let _ = core.pause(ctx, ms, &|| transfer.borrow().cancelled());
    }
}

// A source that can be read from its start must begin with the bytes the
// session already holds, as far as a digest of them was kept.
fn verify(ctx: &Rc<Context>, state: &SessionCell, cursor: &CursorRef, offset: u64) -> Res<()> {
    let mut c = cursor.borrow_mut();
    c.prefix = Some(Prefix::new());
    let (held, at) = {
        let s = state.borrow();
        (s.sha256.clone(), s.offset)
    };
    if let (Some(held), Some(at), true) = (held, at, c.replayable()) {
        if !c.settle(ctx, at)? || Some(held) != c.prefix.as_ref().map(Prefix::digest) {
            return Err(err(
                "binary_resume_invalid",
                &format!("The source is not the file the session holds: its first {} bytes differ.", at),
            ));
        }
    }
    let digest = c.settled(ctx, offset)?;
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
