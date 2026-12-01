use std::cell::RefCell;
use std::io::Read;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::response::Response;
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
    pub chunks: Option<Box<dyn Read>>,
    pub streamed: bool,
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
