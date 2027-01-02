use std::cell::RefCell;
use std::io::{Read, Write};
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::control::{tick, BinaryCtrl, Transfer, TransferInfo};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, jo, setp};
use crate::utility::clean::node_ptr;
use crate::utility::media::{body_bytes, RAW_BODY};
use crate::utility::option::{entry, option, path, walk};
use crate::utility::transfer::{call_cancelled, transfer_of};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub const DEFAULT_MAX_BUFFER: usize = 16777216;

// What a source beyond bytes answers: its size when known, whether it can
// be read again for another attempt, and a fresh reader for one attempt. Only
// a plugin of the binary feature makes one.
pub trait SourceContent {
    fn kind(&self) -> &'static str;
    fn size(&self) -> Option<u64>;
    fn replayable(&self) -> bool;
    fn spent(&self) -> bool {
        false
    }
    fn open(&self, ctx: &Context) -> Result<Box<dyn Read>, ProjectNameError>;
    // A reader from `offset`, for one attempt. A source that cannot seek
    // reads the bytes before it and drops them, and is read once either way.
    fn open_at(&self, ctx: &Context, offset: u64) -> Result<Box<dyn Read>, ProjectNameError> {
        let mut reader = self.open(ctx)?;
        let skipped = std::io::copy(&mut (&mut reader).take(offset), &mut std::io::sink())
            .map_err(|e| sdk_error(&e).unwrap_or_else(|| stream_failed(&e)))?;
        if skipped < offset {
            return Err(ProjectNameError::new(
                "binary_source_refused",
                &format!("The source ended {} bytes before the offset it was opened at.", offset - skipped),
            ));
        }
        Ok(reader)
    }
    // Lets go of what the source holds once its request has ended, read or not.
    fn release(&self) {}
}

// File content a caller hands the SDK, held as given. A string is content,
// sent as its UTF-8: nothing here reads a path. `content` is a plugin's
// stream or file, read only as it is sent.
#[derive(Clone)]
pub struct BinarySource {
    pub data: Vec<u8>,
    pub name: Option<String>,
    pub ty: Option<String>,
    pub content: Option<Rc<dyn SourceContent>>,
}

impl PartialEq for BinarySource {
    fn eq(&self, other: &BinarySource) -> bool {
        self.data == other.data
            && self.name == other.name
            && self.ty == other.ty
            && match (&self.content, &other.content) {
                (None, None) => true,
                (Some(a), Some(b)) => Rc::ptr_eq(a, b),
                _ => false,
            }
    }
}

impl BinarySource {
    pub fn bytes(data: impl Into<Vec<u8>>, name: Option<&str>, ty: Option<&str>) -> BinarySource {
        BinarySource {
            data: data.into(),
            name: name.map(String::from),
            ty: ty.filter(|t| !t.is_empty()).map(String::from),
            content: None,
        }
    }

    pub fn from_content(
        content: Rc<dyn SourceContent>,
        name: Option<&str>,
        ty: Option<&str>,
    ) -> BinarySource {
        BinarySource { content: Some(content), ..BinarySource::bytes(Vec::new(), name, ty) }
    }

    pub fn size(&self) -> usize {
        self.data.len()
    }

    pub fn kind(&self) -> &'static str {
        self.content.as_ref().map_or("bytes", |c| c.kind())
    }

    pub fn known_size(&self) -> Option<u64> {
        match &self.content {
            Some(c) => c.size(),
            None => Some(self.data.len() as u64),
        }
    }

    pub fn replayable(&self) -> bool {
        self.content.as_ref().map_or(true, |c| c.replayable())
    }

    pub fn spent(&self) -> bool {
        self.content.as_ref().map_or(false, |c| c.spent())
    }

    // Read as it is sent, never held whole: a plugin's stream or file.
    pub fn streams(&self) -> bool {
        self.content.is_some()
    }

    pub fn open(&self, ctx: &Context) -> Result<Box<dyn Read>, ProjectNameError> {
        match &self.content {
            Some(c) => c.open(ctx),
            None => Ok(Box::new(std::io::Cursor::new(self.data.clone()))),
        }
    }

    pub fn open_at(&self, ctx: &Context, offset: u64) -> Result<Box<dyn Read>, ProjectNameError> {
        match &self.content {
            Some(c) => c.open_at(ctx, offset),
            None => {
                let from = (offset as usize).min(self.data.len());
                Ok(Box::new(std::io::Cursor::new(self.data[from..].to_vec())))
            }
        }
    }

    // A source serialised anywhere is described, never copied, and never
    // names a path.
    pub fn to_value(&self) -> Value {
        let desc = jo(vec![("binary$", Value::str(self.kind()))]);
        if let Some(size) = self.known_size() {
            setp(&desc, "size", Value::Num(size as f64));
        }
        if let Some(ty) = &self.ty {
            setp(&desc, "type", Value::str(ty.clone()));
        }
        desc
    }
}

impl std::fmt::Debug for BinarySource {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&vs::jsonify(&self.to_value(), Some(&vs::JsonFlags { indent: 0, offset: 0 })))
    }
}

// A client's source constructors, `client.binary()`. Those beyond bytes
// belong to a plugin of the binary feature, reached while it is active.
pub struct Binary {
    pub ext: Option<Rc<dyn BinaryExt>>,
}

impl Binary {
    pub fn bytes(&self, data: impl Into<Vec<u8>>, name: Option<&str>, ty: Option<&str>) -> BinarySource {
        BinarySource::bytes(data, name, ty)
    }

    pub fn stream(
        &self,
        reader: impl Read + 'static,
        size: Option<u64>,
        name: Option<&str>,
        ty: Option<&str>,
    ) -> Result<BinarySource, ProjectNameError> {
        match &self.ext {
            Some(ext) => ext.stream_source(Box::new(reader), size, name, ty),
            None => Err(plugin_inactive("client.binary.stream()", "stream")),
        }
    }

    pub fn path(&self, path: &str, name: Option<&str>, ty: Option<&str>) -> Result<BinarySource, ProjectNameError> {
        match &self.ext {
            Some(ext) => ext.path_source(path, name, ty),
            None => Err(plugin_inactive("client.binary.path()", "fs")),
        }
    }
}

pub fn plugin_inactive(what: &str, plugin: &str) -> ProjectNameError {
    ProjectNameError::new(
        "binary_feature_inactive",
        &format!(
            "{} needs the binary feature's {} plugin, which this SDK does not have active.",
            what, plugin
        ),
    )
}

// A source's or a sink's own error, carried through the io traits a reader
// and a writer speak, and taken back out where the pipeline reports it.
#[derive(Debug)]
struct SdkIo {
    code: String,
    msg: String,
    // A lapsed limit's kind and its ms, which the value union cannot carry
    // across threads.
    timeout: Option<(String, f64)>,
}

impl std::fmt::Display for SdkIo {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.msg)
    }
}

impl std::error::Error for SdkIo {}

pub fn io_error(err: ProjectNameError) -> std::io::Error {
    let timeout = get_str(&err.timeout, "kind").map(|kind| {
        let ms = match getp(&err.timeout, "ms") {
            Value::Num(n) => n,
            _ => 0.0,
        };
        (kind, ms)
    });
    std::io::Error::other(SdkIo { code: err.code, msg: err.msg, timeout })
}

pub fn sdk_error(err: &std::io::Error) -> Option<ProjectNameError> {
    err.get_ref().and_then(|e| e.downcast_ref::<SdkIo>()).map(|e| {
        let mut out = ProjectNameError::new(&e.code, &e.msg);
        if let Some((kind, ms)) = &e.timeout {
            out.timeout = jo(vec![("kind", Value::str(kind.clone())), ("ms", Value::Num(*ms))]);
        }
        out
    })
}

pub enum PlanPart {
    Bytes(Vec<u8>),
    Source(BinarySource),
}

// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
pub struct BodyPlan {
    pub parts: Vec<PlanPart>,
    pub ty: Option<String>,
    // What a source threw while the transport read it, which the transport
    // reports as its own failure.
    pub failure: RefCell<Option<ProjectNameError>>,
    // Read to its end before its request: an attempt has nothing to open.
    seen: std::cell::Cell<bool>,
}

impl BodyPlan {
    pub fn new(parts: Vec<PlanPart>, ty: Option<String>) -> BodyPlan {
        BodyPlan { parts, ty, failure: RefCell::new(None), seen: std::cell::Cell::new(false) }
    }

    // A request that declares no bytes is whole with its headers, so what its
    // sources give is seen before they go.
    pub fn check_empty(self: &Rc<Self>, ctx: &Rc<Context>) -> Result<(), ProjectNameError> {
        if Some(0) == self.size() {
            let mut body = PlanReader { plan: self.clone(), ctx: ctx.clone(), at: 0, cur: None, source: false, transfer: None };
            body.read(&mut [0u8]).map_err(|e| sdk_error(&e).unwrap_or_else(|| stream_failed(&e)))?;
            self.seen.set(true);
        }
        Ok(())
    }

    pub fn size(&self) -> Option<u64> {
        let mut size = 0;
        for part in &self.parts {
            size += match part {
                PlanPart::Bytes(b) => b.len() as u64,
                PlanPart::Source(s) => s.known_size()?,
            };
        }
        Some(size)
    }

    pub fn replayable(&self) -> bool {
        self.parts.iter().all(|p| match p {
            PlanPart::Source(s) => s.replayable(),
            PlanPart::Bytes(_) => true,
        })
    }

    pub fn spent(&self) -> bool {
        self.parts.iter().any(|p| matches!(p, PlanPart::Source(s) if s.spent()))
    }

    // Each source lets go of what it holds: a caller's reader never read is
    // dropped, not kept until the caller drops the source.
    pub fn release(&self) {
        for part in &self.parts {
            if let PlanPart::Source(BinarySource { content: Some(c), .. }) = part {
                c.release();
            }
        }
    }

    // One attempt's body, at constant memory. It counts the bytes of its
    // sources, not those of a form around them.
    pub fn open(self: &Rc<Self>, ctx: &Rc<Context>) -> PlanReader {
        let transfer = transfer_of(ctx);
        if let Some(t) = &transfer {
            let mut t = t.borrow_mut();
            t.attempt += 1;
            t.count = 0;
        }
        let at = if self.seen.get() { self.parts.len() } else { 0 };
        PlanReader { plan: self.clone(), ctx: ctx.clone(), at, cur: None, source: false, transfer }
    }

    pub fn to_value(&self) -> Value {
        let desc = jo(vec![("binary$", Value::str("stream"))]);
        if let Some(size) = self.size() {
            setp(&desc, "size", Value::Num(size as f64));
        }
        if let Some(ty) = &self.ty {
            setp(&desc, "type", Value::str(ty.clone()));
        }
        desc
    }
}

pub struct PlanReader {
    plan: Rc<BodyPlan>,
    ctx: Rc<Context>,
    at: usize,
    cur: Option<Box<dyn Read>>,
    // Whether `cur` is a source's reader.
    source: bool,
    transfer: Option<Rc<RefCell<Transfer>>>,
}

impl PlanReader {
    fn fail(&self, err: ProjectNameError) -> std::io::Error {
        *self.plan.failure.borrow_mut() = Some(err.clone());
        io_error(err)
    }
}

impl Read for PlanReader {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        loop {
            if self.transfer.is_some() && call_cancelled(&self.ctx) {
                return Err(self.fail(aborted()));
            }
            if let Some(cur) = self.cur.as_mut() {
                let n = match cur.read(buf) {
                    Ok(n) => n,
                    Err(e) => {
                        let err = sdk_error(&e).unwrap_or_else(|| stream_failed(&e));
                        return Err(self.fail(err));
                    }
                };
                if 0 < n {
                    if let Some(t) = self.transfer.as_ref().filter(|_| self.source) {
                        t.borrow_mut().count += n as u64;
                        tick(t, false);
                    }
                    return Ok(n);
                }
                self.cur = None;
            }
            let Some(part) = self.plan.parts.get(self.at) else {
                return Ok(0);
            };
            self.at += 1;
            self.source = matches!(part, PlanPart::Source(_));
            self.cur = Some(match part {
                PlanPart::Bytes(b) => Box::new(std::io::Cursor::new(b.clone())),
                PlanPart::Source(s) => match s.open(&self.ctx) {
                    Ok(r) => r,
                    Err(err) => return Err(self.fail(err)),
                },
            });
        }
    }
}

// An io failure named by its errno, else its kind: never its text, which
// can carry a path.
pub fn io_name(e: &std::io::Error) -> String {
    use std::io::ErrorKind as K;
    let known = match e.kind() {
        K::NotFound => "ENOENT",
        K::PermissionDenied => "EACCES",
        K::AlreadyExists => "EEXIST",
        K::NotADirectory => "ENOTDIR",
        K::IsADirectory => "EISDIR",
        K::InvalidFilename => "ENAMETOOLONG",
        K::StorageFull => "ENOSPC",
        K::ReadOnlyFilesystem => "EROFS",
        K::CrossesDevices => "EXDEV",
        K::ResourceBusy => "EBUSY",
        _ => "",
    };
    if known.is_empty() {
        format!("{:?}", e.kind())
    } else {
        known.to_string()
    }
}

// A caller's own source that failed mid-send, its message not repeated.
pub fn stream_failed(e: &std::io::Error) -> ProjectNameError {
    ProjectNameError::new(
        "binary_source_refused",
        &format!("The stream source failed while it was sent ({}).", io_name(e)),
    )
}

// At most `max` bytes of UTF-8, never cut inside a character.
pub fn cut_utf8(text: &str, max: usize) -> String {
    let mut end = text.len().min(max);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_string()
}

pub fn aborted() -> ProjectNameError {
    ProjectNameError::new("request_aborted", "The request was aborted.")
}

// The call a binary handle hands the feature: the slot, its direction and
// point selection, and one run of the entity's own operation.
// What the last transfer of each slot recorded, and the token of its last
// kept partial, by slot.
#[derive(Default)]
pub struct SlotRecords {
    pub infos: std::collections::HashMap<String, TransferInfo>,
    pub tokens: std::collections::HashMap<String, crate::core::control::ResumeToken>,
}

pub type SlotInfos = Rc<RefCell<SlotRecords>>;

pub struct BinaryCall<'a> {
    pub ctx: Option<Rc<Context>>,
    pub infos: SlotInfos,
    pub entity_name: String,
    // The entity's match, which a resume token names, read only when asked.
    pub matched: &'a dyn Fn() -> std::collections::BTreeMap<String, String>,
    pub slot: String,
    pub direction: &'static str,
    pub select: Value,
    pub run: &'a dyn Fn(Value, Value, crate::core::types::OpWith) -> Result<(), ProjectNameError>,
}

// Where pipe() writes: a writer, or a callback per chunk.
pub enum Sink<'a> {
    Writer(&'a mut dyn Write),
    Callback(&'a mut dyn FnMut(&[u8]) -> std::io::Result<()>),
}

// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
pub struct BinaryReadStream {
    inner: Option<Box<dyn Read>>,
    transfer: Rc<RefCell<Transfer>>,
}

impl BinaryReadStream {
    pub fn new(inner: Box<dyn Read>, transfer: Rc<RefCell<Transfer>>) -> BinaryReadStream {
        BinaryReadStream { inner: Some(inner), transfer }
    }

    pub fn info(&self) -> Option<TransferInfo> {
        self.transfer.borrow().info.clone()
    }

    pub fn cancel(&mut self) {
        self.inner = None;
    }
}

impl Read for BinaryReadStream {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let Some(inner) = self.inner.as_mut() else {
            return Ok(0);
        };
        let n = inner.read(buf)?;
        if 0 == n {
            self.inner = None;
            tick(&self.transfer, true);
        }
        Ok(n)
    }
}

// The active binary feature, as the client holds it: the seam the handle and
// the client's source constructors delegate to.
pub trait BinaryExt {
    fn stream_source(
        &self,
        reader: Box<dyn Read>,
        size: Option<u64>,
        name: Option<&str>,
        ty: Option<&str>,
    ) -> Result<BinarySource, ProjectNameError>;
    fn path_source(&self, path: &str, name: Option<&str>, ty: Option<&str>) -> Result<BinarySource, ProjectNameError>;
    fn bytes(self: Rc<Self>, call: &BinaryCall, opts: &Value, ctrl: BinaryCtrl) -> Result<Vec<u8>, ProjectNameError>;
    fn stream(self: Rc<Self>, call: &BinaryCall, opts: &Value, ctrl: BinaryCtrl) -> Result<BinaryReadStream, ProjectNameError>;
    fn pipe(self: Rc<Self>, call: &BinaryCall, sink: Sink, opts: &Value, ctrl: BinaryCtrl) -> Result<(), ProjectNameError>;
    fn save(
        self: Rc<Self>,
        call: &BinaryCall,
        path: &str,
        resume: Option<&crate::core::control::ResumeToken>,
        opts: &Value,
        ctrl: BinaryCtrl,
    ) -> Result<(), ProjectNameError>;
    fn save_into(self: Rc<Self>, call: &BinaryCall, dir: &str, opts: &Value, ctrl: BinaryCtrl) -> Result<(), ProjectNameError>;
    fn put(self: Rc<Self>, call: &BinaryCall, source: BinarySource, opts: &Value, ctrl: BinaryCtrl) -> Result<(), ProjectNameError>;
    fn session_send(
        self: Rc<Self>,
        call: &SessionCall,
        source: BinarySource,
        opts: &Value,
        ctrl: BinaryCtrl,
    ) -> Result<(), ProjectNameError>;
    fn session_token(&self, call: &SessionCall) -> Result<crate::core::control::SessionToken, ProjectNameError>;
    fn session_resume(
        &self,
        call: &SessionCall,
        token: &crate::core::control::SessionToken,
    ) -> Result<crate::core::control::SessionState, ProjectNameError>;
}

// An upload session's entity, as the generator read its session: the
// dialect, and the operations that append and read the offset.
pub struct SessionDef {
    pub dialect: &'static str,
    pub append: &'static str,
    pub offset: &'static str,
}

// What a session entity hands the feature: its record of the session, its
// context, its data and match, and one run of one of its own operations.
pub struct SessionCall<'a> {
    pub entity_name: String,
    pub def: &'static SessionDef,
    pub state: crate::core::control::SessionCell,
    pub ctx: Rc<Context>,
    pub data: &'a dyn Fn() -> Value,
    pub matched: &'a dyn Fn() -> Value,
    pub run: &'a dyn Fn(&str, Value, Value, crate::core::types::OpWith) -> Result<(), ProjectNameError>,
}

// The request data is a closed value union with no variant for a source, so
// sources travel beside it, by field name; a repeated name is a list.
pub type Sources = Vec<(String, BinarySource)>;

// A value moved out of the request data: a source the caller passed, or the
// data's own value under a binary name, which is content.
#[derive(Clone)]
pub enum Lifted {
    Source(BinarySource),
    Data(Value),
}

pub struct Encoded {
    pub ty: String,
    pub body: Value,
    pub plan: Option<BodyPlan>,
}

pub type Encoder =
    fn(&Rc<Context>, &Value, &[(String, Lifted)]) -> Result<Encoded, ProjectNameError>;

pub fn max_buffer(ctx: &Context) -> usize {
    let spec = crate::utility::transfer::numeric_option(
        &walk(&crate::core::schema::optspec(), &path("limit.buffer")),
        DEFAULT_MAX_BUFFER as u64,
        0,
    );
    crate::utility::transfer::numeric_option(&option(ctx, entry("limit.buffer")), spec, 0) as usize
}

// The data keys whose values are file content: a multipart or form body's
// binary fields, and the whole of a raw body.
pub fn binary_names(point: &Value) -> Vec<String> {
    let body = getp(point, "body");
    match get_str(&body, "kind").as_deref() {
        Some("raw") => vec![RAW_BODY.to_string()],
        Some("multipart") | Some("form") => match getp(&body, "fields") {
            Value::List(l) => l
                .borrow()
                .iter()
                .filter(|f| getp(f, "binary") == Value::Bool(true))
                .filter_map(|f| get_str(f, "name"))
                .collect(),
            _ => Vec::new(),
        },
        _ => Vec::new(),
    }
}

// Moves the values of binary fields out of the request data, before a hook,
// a transform, validation or clean reads it. A source passed under any other
// name is refused. A source cannot sit deeper in the data, which holds none,
// so the ts walk of the data and the match has nothing to find here.
pub fn lift_sources(ctx: &Rc<Context>) -> Result<(), ProjectNameError> {
    if ctx.sources.borrow().is_some() {
        return Ok(());
    }

    let names = binary_names(&ctx.point.borrow());
    let passed = std::mem::take(&mut *ctx.passed.borrow_mut());

    if let Some((stray, _)) = passed.iter().find(|(name, _)| !names.contains(name)) {
        return Err(ctx.make_error(
            "binary_source_refused",
            &format!(
                "A binary source was passed in \"{}\", which is not a field the operation \
                 declares binary.",
                stray
            ),
        ));
    }

    let mut lifted: Vec<(String, Lifted)> = Vec::new();
    let reqdata = ctx.reqdata.borrow().clone();
    if let Value::Map(m) = &reqdata {
        if names.iter().any(|name| m.borrow().contains_key(name)) {
            let copy = Value::empty_map();
            for (k, v) in m.borrow().iter() {
                if names.contains(k) {
                    lifted.push((k.clone(), Lifted::Data(v.clone())));
                } else {
                    setp(&copy, k, v.clone());
                }
            }
            *ctx.reqdata.borrow_mut() = copy;
        }
    }

    lifted.extend(passed.into_iter().map(|(name, src)| (name, Lifted::Source(src))));
    *ctx.sources.borrow_mut() = Some(lifted);
    Ok(())
}

// A response the model declares to be bytes is read only through the entity's
// binary handle, never into its data.
pub fn bytes_refused(ctx: &Rc<Context>) -> Result<(), ProjectNameError> {
    let response = getp(&ctx.point.borrow(), "response");
    if get_str(&response, "kind").as_deref() != Some("raw")
        || getp(&response, "binary") != Value::Bool(true)
        || ctx.ctrl.borrow().borrow().transfer.is_some()
    {
        return Ok(());
    }
    let action = get_str(&getp(&ctx.point.borrow(), "select"), "$action");
    let call = match action {
        Some(a) => format!("binary(\"{}\")", a),
        None => "binary()".to_string(),
    };
    let op = ctx.op.borrow().clone();
    Err(ctx.make_error(
        "binary_sink_required",
        &format!(
            "Operation \"{}\" on entity \"{}\" answers bytes, which never enter the entity's \
             data: read them with entity.{}.bytes().",
            op.name, op.entity, call
        ),
    ))
}

// A number as JavaScript writes it: an exponent only below 0.000001 and from
// 1e21 on, and an even last digit where its shortest texts lie equally near.
fn number_text(n: f64) -> String {
    let plain = !n.is_finite() || 0.0 == n || (1e-6..1e21).contains(&n.abs());
    let short = if plain { (n + 0.0).to_string() } else { format!("{n:e}") };
    let places = short.split('e').next().and_then(|text| text.split_once('.')).map_or(0, |(_, part)| part.len());
    let near = if plain { format!("{n:.places$}") } else { format!("{n:.places$e}") };
    let text = if 0 < places && near.parse() == Ok(n) { near } else { short };
    if plain { text } else { text.replace('e', "e+").replace("+-", "-") }
}

/// The text a value goes out as in a URL, a header or a cookie: its own, or the
/// JSON text of a list or a map.
pub fn wire_text(value: &Value) -> String {
    match value {
        Value::Num(n) if n.is_finite() => number_text(*n),
        // The text stringify gives for one, which it reaches by going too deep.
        Value::List(_) | Value::Map(_) if is_endless(value, &mut Vec::new()) => "__STRINGIFY_FAILED__".to_string(),
        Value::List(_) | Value::Map(_) => item_text(value),
        other => vs::stringify(other, None, false),
    }
}

// Whether a value holds itself, which the JSON writer would never end.
fn is_endless(value: &Value, within: &mut Vec<usize>) -> bool {
    let Some(ptr) = node_ptr(value) else {
        return false;
    };
    if within.contains(&ptr) {
        return true;
    }
    within.push(ptr);
    let endless = match value {
        Value::List(list) => list.borrow().iter().any(|item| is_endless(item, within)),
        Value::Map(map) => map.borrow().values().any(|item| is_endless(item, within)),
        _ => false,
    };
    within.pop();
    endless
}

// A plain value as the text of a form pair or a multipart part.
pub fn item_text(value: &Value) -> String {
    match value {
        Value::Str(s) => s.clone(),
        Value::Bool(b) => b.to_string(),
        Value::Num(n) => number_text(*n),
        other => vs::jsonify(other, Some(&vs::JsonFlags { indent: 0, offset: 0 })),
    }
}

// One value a form or multipart body carries for a field.
pub enum ItemValue {
    Source(BinarySource),
    Data(Value),
}

pub struct BodyItem {
    pub name: String,
    pub field: Value,
    pub value: ItemValue,
    pub binary: bool,
}

// Whether a value is a list that holds no list or map.
pub(crate) fn is_flat(val: &Value) -> bool {
    matches!(val, Value::List(list) if !list.borrow().iter().any(vs::is_node))
}

// A map's values by their names, in its order, or a list's items by their positions.
pub(crate) fn entries(value: &Value) -> Vec<(String, Value)> {
    match value {
        Value::Map(map) => map.borrow().iter().map(|(name, item)| (name.clone(), item.clone())).collect(),
        Value::List(list) => list.borrow().iter().enumerate().map(|(at, item)| (at.to_string(), item.clone())).collect(),
        _ => Vec::new(),
    }
}

// A value as the pairs that brackets send: a map's under each name, a list's
// under [] where every item is plain, else under its position. A null sends
// nothing, nor does a function, and a value that holds itself stays one.
pub(crate) fn deep_pairs(name: &str, value: &Value) -> Vec<(String, Value)> {
    if value.is_nullish() || matches!(value, Value::Func(_)) {
        return Vec::new();
    }
    if !vs::is_node(value) || is_endless(value, &mut Vec::new()) {
        return vec![(name.to_string(), value.clone())];
    }
    let flat = is_flat(value);
    let inner = |at: &str| if flat { format!("{name}[]") } else { format!("{name}[{at}]") };
    entries(value).iter().flat_map(|(at, item)| deep_pairs(&inner(at), item)).collect()
}

// The values a form or multipart body carries, in wire order: the fields the
// model declares, in its order, then any other key of the data, in code point
// order. An array repeats its field per item, or is one value joined by the
// field's `join`; an absent or null value sends nothing.
pub fn body_items(body: &Value, data: &Value, lifted: &[(String, Lifted)]) -> Vec<BodyItem> {
    let fields: Vec<Value> = match getp(body, "fields") {
        Value::List(l) => l.borrow().iter().filter(|f| get_str(f, "name").is_some()).cloned().collect(),
        _ => Vec::new(),
    };
    let declared: Vec<String> = fields.iter().filter_map(|f| get_str(f, "name")).collect();
    let plain: Vec<(String, Value)> = match data {
        Value::Map(m) => m.borrow().iter().map(|(k, v)| (k.clone(), v.clone())).collect(),
        _ => Vec::new(),
    };
    let in_plain = |name: &str| plain.iter().any(|(k, _)| k == name);
    let in_lifted = |name: &str| lifted.iter().any(|(k, _)| k == name);

    let mut names: Vec<String> =
        declared.iter().filter(|n| in_plain(n) || in_lifted(n)).cloned().collect();
    let mut rest: Vec<String> =
        plain.iter().map(|(k, _)| k.clone()).filter(|k| !declared.contains(k)).collect();
    rest.sort();
    names.extend(rest);

    let mut items = Vec::new();
    for name in names {
        let field = fields
            .iter()
            .find(|f| get_str(f, "name").as_deref() == Some(name.as_str()))
            .cloned()
            .unwrap_or_else(|| jo(vec![("name", Value::str(name.clone()))]));
        let binary = getp(&field, "binary") == Value::Bool(true);
        let deep = get_str(&field, "style").as_deref() == Some("deepObject");
        let named = |name: &str, value| BodyItem { name: name.to_string(), field: field.clone(), value, binary };
        let item = |value| named(&name, value);
        // ts has a byte type, so an array there always repeats its field. Here
        // bytes are a list of byte values, which a file field sends as one file.
        let content = |v: Value| {
            let bytes = if binary && matches!(v, Value::List(_)) { body_bytes(&v) } else { None };
            match bytes {
                Some(bytes) => ItemValue::Source(BinarySource::bytes(bytes, None, None)),
                None => ItemValue::Data(v),
            }
        };

        let sources: Vec<&BinarySource> = lifted
            .iter()
            .filter(|(k, _)| *k == name)
            .filter_map(|(_, v)| match v {
                Lifted::Source(s) => Some(s),
                Lifted::Data(_) => None,
            })
            .collect();
        if !sources.is_empty() {
            let many = 1 < sources.len() || getp(&field, "list") == Value::Bool(true);
            let at = if deep && many { format!("{name}[]") } else { name.clone() };
            items.extend(sources.into_iter().map(|s| named(&at, ItemValue::Source(s.clone()))));
            continue;
        }

        let value = lifted
            .iter()
            .find_map(|(k, v)| match v {
                Lifted::Data(d) if *k == name => Some(d.clone()),
                _ => None,
            })
            .or_else(|| plain.iter().find(|(k, _)| *k == name).map(|(_, v)| v.clone()))
            .unwrap_or(Value::Noval);

        match content(value) {
            ItemValue::Data(Value::Noval | Value::Null) => {}
            ItemValue::Data(value) if deep => {
                items.extend(deep_pairs(&name, &value).into_iter().map(|(at, v)| named(&at, content(v))));
            }
            ItemValue::Data(Value::List(l)) => {
                let present: Vec<Value> =
                    l.borrow().iter().filter(|v| !v.is_nullish()).cloned().collect();
                match get_str(&field, "join") {
                    Some(join) if !binary => items.push(item(ItemValue::Data(Value::str(
                        present.iter().map(item_text).collect::<Vec<_>>().join(&join),
                    )))),
                    _ => items.extend(present.into_iter().map(|v| item(content(v)))),
                }
            }
            one => items.push(item(one)),
        }
    }
    items
}

// The bytes a value sends: a string's UTF-8, else its text.
pub fn value_bytes(value: &Value) -> Vec<u8> {
    item_text(value).into_bytes()
}

// A latin1 string holds any bytes in a struct string, one char per byte.
pub fn latin1(bytes: &[u8]) -> String {
    bytes.iter().map(|b| *b as char).collect()
}

// Bytes as the pipeline carries them: a list of byte values, as a struct
// string must be UTF-8.
pub fn bytes_body(bytes: &[u8]) -> Value {
    crate::utility::media::bytes_value(bytes)
}

// A match as a token holds it: each value's text, by key.
pub fn match_text(matched: &Value) -> std::collections::BTreeMap<String, String> {
    let mut out = std::collections::BTreeMap::new();
    if let Value::Map(m) = matched {
        for (k, v) in m.borrow().iter() {
            if !v.is_nullish() {
                out.insert(k.clone(), item_text(v));
            }
        }
    }
    out
}
