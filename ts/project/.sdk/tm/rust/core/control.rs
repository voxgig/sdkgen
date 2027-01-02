use std::cell::{Cell, RefCell};
use std::io::Read;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::response::Response;
use crate::utility::binary::BinarySource;
use crate::utility::voxgigstruct::Value;

pub struct Control {
    pub throw: Option<bool>,
    pub err: Option<ProjectNameError>,
    // explain / paging are Value maps when supplied (Noval otherwise). They
    // are the caller's own maps (reference-shared), so recorded entries are
    // visible to the caller after the operation completes.
    pub explain: Value,
    pub actor: String,
    pub paging: Value,
    // Set by an entity's binary handle: the slot and the direction its bytes move.
    pub transfer: Option<Rc<RefCell<Transfer>>>,
    // Cancels the request: a Value::Func answering true once cancelled, such
    // as one reading an Arc<AtomicBool> another thread sets.
    pub signal: Value,
    // One of the point's declared response types, sent as Accept.
    pub accept: Option<String>,
    // Over the client's headers for this call alone; a null removes one.
    pub headers: Value,
}

// The record of one move of an entity's bytes, made by its binary handle and
// shared by the context, the transport and the feature that moves them.
#[derive(Default)]
pub struct Transfer {
    pub slot: String,
    pub direction: String,
    pub bytes: Option<Vec<u8>>,
    pub count: u64,
    pub total: Option<u64>,
    pub attempt: u32,
    pub status: Option<i64>,
    pub range: Option<ByteRange>,
    pub if_match: Option<String>,
    pub if_none_match: Option<String>,
    pub accept_whole: bool,
    pub repr_digest: Option<String>,
    pub info: Option<TransferInfo>,
    // Set by the binary feature: its copy of a response body, and the
    // progress counter the body plan and the copy call.
    pub receive: Option<ReceiveFn>,
    pub tick: Option<Rc<dyn Fn(bool)>>,
    // Polled between chunks, beside the call's signal.
    pub cancel: Option<Arc<AtomicBool>>,
    pub signal: Option<Value>,
    // Set once a limit has ended the transfer.
    pub over: Option<Rc<Cell<bool>>>,
    pub chunks: Option<Box<dyn Read>>,
    pub streamed: bool,
    // A save's resume: the validator its range is conditional on, whether a
    // final failure keeps the partial, whether the last answer restarted the
    // file, and the token it continues.
    pub if_range: Option<String>,
    pub keep_partial: bool,
    pub restarted: Option<bool>,
    pub resume_from: Option<ResumeToken>,
    // An upload session's run: the dialect's headers, and the answer's.
    pub session: Option<SessionRun>,
    // A move by a link: the operation that its slot has, whether the entity's
    // record holds the link already, and the points that state one.
    pub linked: bool,
    pub filed: Option<Filed>,
    pub held: bool,
    pub linking: Option<Rc<dyn Fn(&Value) -> bool>>,
    // A request by the link on its way: the model's link fact, the names of the
    // headers that are the call's own, whether it adds to an upload session.
    pub leg: bool,
    pub link: Option<Value>,
    pub names: Option<Vec<String>>,
    pub append: bool,
    // What the link states of its file: the type, and the digest in base64.
    pub media: Option<String>,
    pub digest: Option<(String, String)>,
    pub source: Option<BinarySource>,
    pub before: Option<StepFn>,
    pub answered: Option<StepFn>,
    pub ready: Option<ReadyFn>,
    pub waits: u64,
}

// The operation, and its action, that a call by a link counts as.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Filed {
    pub op: String,
    pub action: Option<String>,
}

pub type StepFn = Rc<dyn Fn(&Rc<Context>) -> Result<(), ProjectNameError>>;

// Sends a request by its method, again while its answer is not ready.
pub type ReadyFn = Rc<
    dyn Fn(
        &Rc<Context>,
        &str,
        &dyn Fn() -> Result<Value, ProjectNameError>,
    ) -> Result<Value, ProjectNameError>,
>;

// The headers ride here as strings: the request data is a closed value union.
#[derive(Clone, Debug, Default)]
pub struct SessionRun {
    pub dialect: String,
    pub phase: String,
    pub headers: Vec<(String, String)>,
    // The answer's headers, lowercased.
    pub answer: Option<std::collections::BTreeMap<String, String>>,
}

// What the SDK knows of one upload session, kept on its entity instance:
// where the create said it is, and how far it has gone.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SessionState {
    pub location: Option<String>,
    pub origin: Option<String>,
    pub size: Option<u64>,
    pub offset: Option<u64>,
    pub sha256: Option<String>,
    pub resumed: bool,
    pub refused: Option<i64>,
}

pub type SessionCell = Rc<RefCell<SessionState>>;

// What resumes an upload session in another process: plain data, and a
// capability. A record of its own, as the request data is a closed value
// union; its JSON form a helper.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SessionToken {
    pub entity: String,
    pub dialect: String,
    // The record's scalars as text, as a resume token holds its match.
    pub matched: std::collections::BTreeMap<String, String>,
    pub offset: u64,
    pub size: Option<u64>,
    pub url: Option<String>,
    pub sha256: Option<String>,
    // The status its target refused the finished upload with.
    pub refused: Option<i64>,
}

impl SessionToken {
    pub fn match_value(&self) -> Value {
        let matched = Value::empty_map();
        for (k, v) in &self.matched {
            crate::core::helpers::setp(&matched, k, Value::str(v.clone()));
        }
        matched
    }

    pub fn to_value(&self) -> Value {
        let out = crate::core::helpers::jo(vec![
            ("binary$", Value::str("session")),
            ("entity", Value::str(self.entity.clone())),
            ("dialect", Value::str(self.dialect.clone())),
            ("match", self.match_value()),
            ("offset", Value::Num(self.offset as f64)),
        ]);
        let set = |k: &str, v: Value| crate::core::helpers::setp(&out, k, v);
        if let Some(size) = self.size {
            set("size", Value::Num(size as f64));
        }
        if let Some(url) = &self.url {
            set("url", Value::str(url.clone()));
        }
        if let Some(sha) = &self.sha256 {
            set("sha256", Value::str(sha.clone()));
        }
        if let Some(status) = self.refused {
            set("refused", Value::Num(status as f64));
        }
        out
    }

    pub fn to_json(&self) -> String {
        crate::utility::voxgigstruct::jsonify(
            &self.to_value(),
            Some(&crate::utility::voxgigstruct::JsonFlags { indent: 0, offset: 0 }),
        )
    }

    // A token read back from its JSON form; anything else is refused as
    // resume() refuses it.
    pub fn from_json(text: &str) -> Result<SessionToken, ProjectNameError> {
        use crate::core::helpers::{get_str, getp};
        let invalid = |why: &str| {
            ProjectNameError::new("binary_resume_invalid", &format!("The resume token {}.", why))
        };
        let v = crate::utility::jsonparse::json_parse(text).unwrap_or(Value::Noval);
        if get_str(&v, "binary$").as_deref() != Some("session") {
            return Err(invalid("is not an upload session's"));
        }
        let mut matched = std::collections::BTreeMap::new();
        match getp(&v, "match") {
            Value::Map(m) => {
                for (k, val) in m.borrow().iter() {
                    match val {
                        Value::Map(_) | Value::List(_) | Value::Func(_) => return Err(invalid("names no record")),
                        Value::Noval | Value::Null => {}
                        other => {
                            matched.insert(k.clone(), crate::utility::binary::item_text(other));
                        }
                    }
                }
            }
            _ => return Err(invalid("names no record")),
        }
        let whole = |k: &str| match getp(&v, k) {
            Value::Num(n) if n.is_finite() && 0.0 == n.fract() && 0.0 <= n && n < 18446744073709551616.0 => {
                Some(Some(n as u64))
            }
            Value::Noval | Value::Null => Some(None),
            _ => None,
        };
        let (Some(Some(offset)), Some(size)) = (whole("offset"), whole("size")) else {
            return Err(invalid("holds no whole offset and size"));
        };
        let text_of = |k: &str, why: &str| match getp(&v, k) {
            Value::Noval | Value::Null => Ok(None),
            Value::Str(s) => Ok(Some(s)),
            _ => Err(invalid(why)),
        };
        Ok(SessionToken {
            entity: get_str(&v, "entity").unwrap_or_default(),
            dialect: get_str(&v, "dialect").unwrap_or_default(),
            matched,
            offset,
            size,
            url: text_of("url", "holds a session URL that is not http or https")?,
            sha256: text_of("sha256", "holds a digest that is not a SHA-256 value")?,
            refused: match getp(&v, "refused") {
                Value::Noval | Value::Null => None,
                Value::Num(n) => Some(n as i64),
                _ => return Err(invalid("is of an upload that was refused: open a new one")),
            },
        })
    }
}

// The token of a kept partial download: plain data, never bytes or a path.
// `part` is the partial's base name beside the destination; `sha256` binds
// its content. The request data is a closed value union, so the token is a
// record of its own, and its JSON form a helper.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ResumeToken {
    pub entity: String,
    pub matched: std::collections::BTreeMap<String, String>,
    pub slot: String,
    pub part: String,
    pub offset: u64,
    pub size: u64,
    pub etag: String,
    pub sha256: String,
}

impl ResumeToken {
    pub fn to_value(&self) -> Value {
        let matched = Value::empty_map();
        for (k, v) in &self.matched {
            crate::core::helpers::setp(&matched, k, Value::str(v.clone()));
        }
        crate::core::helpers::jo(vec![
            ("binary$", Value::str("resume")),
            ("entity", Value::str(self.entity.clone())),
            ("match", matched),
            ("slot", Value::str(self.slot.clone())),
            ("part", Value::str(self.part.clone())),
            ("offset", Value::Num(self.offset as f64)),
            ("size", Value::Num(self.size as f64)),
            ("etag", Value::str(self.etag.clone())),
            ("sha256", Value::str(self.sha256.clone())),
        ])
    }

    pub fn to_json(&self) -> String {
        crate::utility::voxgigstruct::jsonify(
            &self.to_value(),
            Some(&crate::utility::voxgigstruct::JsonFlags { indent: 0, offset: 0 }),
        )
    }

    // A token read back from its JSON form; anything else is no token.
    pub fn from_json(text: &str) -> Result<ResumeToken, ProjectNameError> {
        let invalid = |why: &str| {
            ProjectNameError::new(
                "binary_resume_invalid",
                &format!("The resume token does not fit this download: {}.", why),
            )
        };
        let v = crate::utility::jsonparse::json_parse(text).map_err(|_| invalid("it is not a resume token"))?;
        let text_of = |k: &str| crate::core::helpers::get_str(&v, k);
        if text_of("binary$").as_deref() != Some("resume") {
            return Err(invalid("it is not a resume token"));
        }
        let whole = |k: &str| match crate::core::helpers::getp(&v, k) {
            Value::Num(n) if n.is_finite() && 0.0 == n.fract() && 0.0 <= n && n < 18446744073709551616.0 => Some(n as u64),
            _ => None,
        };
        let (Some(offset), Some(size)) = (whole("offset"), whole("size")) else {
            return Err(invalid("its offset is not within its size"));
        };
        let mut matched = std::collections::BTreeMap::new();
        if let Value::Map(m) = crate::core::helpers::getp(&v, "match") {
            for (k, val) in m.borrow().iter() {
                matched.insert(k.clone(), match val {
                    Value::Str(s) => s.clone(),
                    other => crate::utility::voxgigstruct::stringify(other, None, false),
                });
            }
        }
        Ok(ResumeToken {
            entity: text_of("entity").unwrap_or_default(),
            matched,
            slot: text_of("slot").unwrap_or_default(),
            part: text_of("part").unwrap_or_default(),
            offset,
            size,
            etag: text_of("etag").unwrap_or_default(),
            sha256: text_of("sha256").unwrap_or_default(),
        })
    }
}

pub type ReceiveFn = Rc<dyn Fn(&Rc<Context>, &Rc<RefCell<Response>>) -> Result<(), ProjectNameError>>;

impl Transfer {
    pub fn new(slot: &str, direction: &str) -> Transfer {
        Transfer { slot: slot.to_string(), direction: direction.to_string(), ..Default::default() }
    }

    pub fn cancelled(&self) -> bool {
        self.cancel.as_ref().map_or(false, |c| c.load(Ordering::SeqCst))
            || self.signal.as_ref().map_or(false, crate::core::helpers::cancelled)
    }
}

// Calls the transfer's progress counter, outside any borrow of the record.
pub fn tick(transfer: &Rc<RefCell<Transfer>>, last: bool) {
    let tick = transfer.borrow().tick.clone();
    if let Some(tick) = tick {
        tick(last);
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum ByteRange {
    Span { start: u64, length: u64 },
    Last(u64),
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct DigestInfo {
    pub algorithm: String,
    pub verified: bool,
    pub reason: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct RangeInfo {
    pub start: u64,
    pub end: u64,
    pub total: Option<u64>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct TransferInfo {
    pub status: i64,
    pub name: Option<String>,
    pub size: Option<u64>,
    pub ty: Option<String>,
    pub etag: Option<String>,
    pub digest: Option<DigestInfo>,
    pub range: Option<RangeInfo>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Progress {
    pub slot: String,
    pub direction: String,
    pub count: u64,
    pub total: Option<u64>,
    pub attempt: u32,
    pub restarted: bool,
}

// A binary handle's control: the operation's own control map, a progress
// callback, and the cancellation flag, polled between chunks.
#[derive(Clone)]
pub struct BinaryCtrl {
    pub ctrl: Value,
    pub progress: Option<Rc<dyn Fn(&Progress)>>,
    pub cancel: Option<Arc<AtomicBool>>,
}

impl Default for BinaryCtrl {
    fn default() -> BinaryCtrl {
        BinaryCtrl { ctrl: Value::Noval, progress: None, cancel: None }
    }
}

impl From<Value> for BinaryCtrl {
    fn from(ctrl: Value) -> BinaryCtrl {
        BinaryCtrl { ctrl, ..Default::default() }
    }
}

impl Control {
    pub fn new() -> Control {
        Control {
            throw: None,
            err: None,
            explain: Value::Noval,
            actor: String::new(),
            paging: Value::Noval,
            transfer: None,
            signal: Value::Noval,
            accept: None,
            headers: Value::Noval,
        }
    }

    pub fn cancelled(&self) -> bool {
        crate::core::helpers::cancelled(&self.signal)
    }

    pub fn has_explain(&self) -> bool {
        matches!(self.explain, Value::Map(_))
    }
}

impl Default for Control {
    fn default() -> Control {
        Control::new()
    }
}
