use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::{Rc, Weak};
use std::time::Instant;

use crate::core::control::{Control, Transfer};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_bool, get_str, getp, getpath, jo, rand_int, to_map};
use crate::core::operation::Operation;
use crate::core::response::Response;
use crate::core::result::SdkResult;
use crate::core::sdk::ProjectNameSDK;
use crate::core::spec::Spec;
use crate::core::types::{Entity, OutVal};
use crate::core::utility_type::Utility;
use crate::utility::binary::{BodyPlan, Lifted, Sources};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub type OpMap = Rc<RefCell<HashMap<String, Rc<Operation>>>>;

/// How a context holds its client. The client holds its own root context, so
/// that context holds it weakly (`Owner`); a context made from it holds the
/// client for as long as the context lives (`Held`).
#[derive(Clone, Default)]
pub enum ClientRef {
    #[default]
    None,
    Held(Rc<ProjectNameSDK>),
    Owner(Weak<ProjectNameSDK>),
}

impl ClientRef {
    pub fn get(&self) -> Option<Rc<ProjectNameSDK>> {
        match self {
            ClientRef::None => None,
            ClientRef::Held(client) => Some(client.clone()),
            ClientRef::Owner(client) => client.upgrade(),
        }
    }

    // A freed owner stays as it is, so the derived context can say so.
    fn derive(&self) -> ClientRef {
        match self.get() {
            Some(client) => ClientRef::Held(client),
            None => self.clone(),
        }
    }
}

/// Construction spec for a Context (go passes an untyped ctxmap; rust uses
/// this typed builder with `..Default::default()` at call sites).
#[derive(Default)]
pub struct CtxSpec {
    pub opname: Option<String>,
    pub client: Option<Rc<ProjectNameSDK>>,
    /// The client that owns this context, held weakly.
    pub owner: Option<Weak<ProjectNameSDK>>,
    pub utility: Option<Rc<Utility>>,
    /// ctrl as a caller-supplied Value map ({throw, explain, actor, paging}).
    pub ctrl: Option<Value>,
    /// ctrl as an existing Control object.
    pub ctrl_obj: Option<Rc<RefCell<Control>>>,
    pub meta: Option<Value>,
    pub config: Option<Value>,
    pub entopts: Option<Value>,
    pub options: Option<Value>,
    pub cleancfg: Option<Value>,
    pub entity: Option<Rc<dyn Entity>>,
    pub shared: Option<Value>,
    pub opmap: Option<OpMap>,
    pub data: Option<Value>,
    pub reqdata: Option<Value>,
    pub mtch: Option<Value>,
    pub reqmatch: Option<Value>,
    pub point: Option<Value>,
    pub spec: Option<Rc<RefCell<Spec>>>,
    pub result: Option<Rc<RefCell<SdkResult>>>,
    pub response: Option<Rc<RefCell<Response>>>,
    /// The sources the call passes beside its data, by field name.
    pub sources: Option<Sources>,
    /// The transfer record of a binary handle's call.
    pub transfer: Option<Rc<RefCell<Transfer>>>,
}

pub struct Context {
    pub id: String,
    pub out: RefCell<HashMap<String, OutVal>>,
    pub ctrl: RefCell<Rc<RefCell<Control>>>,
    pub meta: RefCell<Value>,
    pub client: RefCell<ClientRef>,
    pub utility: RefCell<Option<Rc<Utility>>>,
    pub op: RefCell<Rc<Operation>>,
    pub point: RefCell<Value>,
    pub config: RefCell<Value>,
    pub entopts: RefCell<Value>,
    // The validated options, which options() copies out. A context built by
    // hand takes its own in CtxSpec.
    pub(crate) options: RefCell<Value>,
    // Each option read once by make_options, shared by every context of the client.
    pub(crate) optable: RefCell<Option<Rc<Vec<Value>>>>,
    /// The clean registry, beside the options rather than in them.
    pub cleancfg: RefCell<Value>,
    pub opmap: RefCell<OpMap>,
    pub response: RefCell<Option<Rc<RefCell<Response>>>>,
    pub result: RefCell<Option<Rc<RefCell<SdkResult>>>>,
    pub spec: RefCell<Option<Rc<RefCell<Spec>>>>,
    pub data: RefCell<Value>,
    pub reqdata: RefCell<Value>,
    pub mtch: RefCell<Value>,
    pub reqmatch: RefCell<Value>,
    pub entity: RefCell<Option<Weak<dyn Entity>>>,
    pub shared: RefCell<Value>,
    // The sources the call passed, until the lift takes them.
    pub passed: RefCell<Sources>,
    // The values of the point's binary fields, lifted out of reqdata.
    pub sources: RefCell<Option<Vec<(String, Lifted)>>>,
    // A body that streams from its sources, which spec.body describes.
    pub plan: RefCell<Option<Rc<BodyPlan>>>,
    // A response body a transport hands over unread, as the transport
    // contract's `stream`: the closed value union cannot carry a reader.
    pub stream_in: RefCell<Option<Box<dyn std::io::Read>>>,
    // The record of an upload session's request while it is on its way: the
    // call's own is that of the whole upload.
    pub leg: RefCell<Option<Rc<RefCell<Transfer>>>>,
    // When the SDK's own transport must have read the answer, body included.
    pub until: Cell<Option<Instant>>,
}

impl Context {
    pub fn new(ctxspec: CtxSpec, basectx: Option<&Rc<Context>>) -> Rc<Context> {
        let id = format!("C{}", rand_int(90000000) + 10000000);

        // Client
        let client = match (ctxspec.client, ctxspec.owner) {
            (Some(client), _) => ClientRef::Held(client),
            (None, Some(owner)) => ClientRef::Owner(owner),
            (None, None) => basectx.map(|b| b.client.borrow().derive()).unwrap_or_default(),
        };

        // Utility
        let utility = ctxspec
            .utility
            .or_else(|| basectx.and_then(|b| b.utility.borrow().clone()));

        // Ctrl
        let ctrl: Rc<RefCell<Control>> = if let Some(cm) = &ctxspec.ctrl {
            let mut c = Control::new();
            if let Some(t) = get_bool(cm, "throw") {
                c.throw = Some(t);
            }
            if let Value::Map(_) = getp(cm, "explain") {
                c.explain = getp(cm, "explain");
            }
            if let Some(a) = get_str(cm, "actor") {
                c.actor = a;
            }
            if let Value::Map(_) = getp(cm, "paging") {
                c.paging = getp(cm, "paging");
            }
            let transfer = getp(cm, "transfer");
            if let Value::Map(_) = transfer {
                c.transfer = Some(Rc::new(RefCell::new(Transfer::new(
                    &get_str(&transfer, "slot").unwrap_or_default(),
                    &get_str(&transfer, "direction").unwrap_or_default(),
                ))));
            }
            if let Value::Func(_) = getp(cm, "signal") {
                c.signal = getp(cm, "signal");
            }
            if let Some(a) = get_str(cm, "accept") {
                c.accept = Some(a);
            }
            if let Value::Map(_) = getp(cm, "headers") {
                c.headers = getp(cm, "headers");
            }
            Rc::new(RefCell::new(c))
        } else if let Some(co) = ctxspec.ctrl_obj {
            co
        } else if let Some(b) = basectx.filter(|_| ctxspec.opname.is_none()) {
            b.ctrl.borrow().clone()
        } else {
            Rc::new(RefCell::new(Control::new()))
        };

        // Meta
        let meta = ctxspec
            .meta
            .or_else(|| {
                basectx.and_then(|b| {
                    let m = b.meta.borrow();
                    if matches!(&*m, Value::Map(_)) {
                        Some(m.clone())
                    } else {
                        None
                    }
                })
            })
            .unwrap_or_else(Value::empty_map);

        // Config / Entopts / Options / Entity / Shared: fall back to base.
        let config = ctxspec
            .config
            .or_else(|| basectx.map(|b| b.config.borrow().clone()))
            .unwrap_or(Value::Noval);
        let entopts = ctxspec
            .entopts
            .or_else(|| basectx.map(|b| b.entopts.borrow().clone()))
            .unwrap_or(Value::Noval);
        let options = ctxspec
            .options
            .or_else(|| basectx.map(|b| b.options.borrow().clone()))
            .unwrap_or(Value::Noval);
        let optable = basectx.and_then(|b| b.optable.borrow().clone());
        let cleancfg = ctxspec
            .cleancfg
            .or_else(|| basectx.map(|b| b.cleancfg.borrow().clone()))
            .unwrap_or(Value::Noval);
        let entity = ctxspec
            .entity
            .map(|e| Rc::downgrade(&e))
            .or_else(|| basectx.and_then(|b| b.entity.borrow().clone()));
        let shared = ctxspec
            .shared
            .or_else(|| {
                basectx.and_then(|b| {
                    let s = b.shared.borrow();
                    if matches!(&*s, Value::Map(_)) {
                        Some(s.clone())
                    } else {
                        None
                    }
                })
            })
            .unwrap_or(Value::Noval);

        // Opmap (shared with the base context, like go).
        let opmap: OpMap = ctxspec
            .opmap
            .or_else(|| basectx.map(|b| b.opmap.borrow().clone()))
            .unwrap_or_else(|| Rc::new(RefCell::new(HashMap::new())));

        // Data maps (never inherited).
        let data = match ctxspec.data.map(|d| to_map(&d)) {
            Some(Value::Map(m)) => Value::Map(m),
            _ => Value::empty_map(),
        };
        let reqdata = match ctxspec.reqdata.map(|d| to_map(&d)) {
            Some(Value::Map(m)) => Value::Map(m),
            _ => Value::empty_map(),
        };
        let mtch = match ctxspec.mtch.map(|d| to_map(&d)) {
            Some(Value::Map(m)) => Value::Map(m),
            _ => Value::empty_map(),
        };
        let reqmatch = match ctxspec.reqmatch.map(|d| to_map(&d)) {
            Some(Value::Map(m)) => Value::Map(m),
            _ => Value::empty_map(),
        };

        // Point / Spec / Result / Response: fall back to base.
        let point = ctxspec
            .point
            .or_else(|| {
                basectx.and_then(|b| {
                    let p = b.point.borrow();
                    if matches!(&*p, Value::Map(_)) {
                        Some(p.clone())
                    } else {
                        None
                    }
                })
            })
            .unwrap_or(Value::Noval);
        let spec = ctxspec
            .spec
            .or_else(|| basectx.and_then(|b| b.spec.borrow().clone()));
        let result = ctxspec
            .result
            .or_else(|| basectx.and_then(|b| b.result.borrow().clone()));
        let response = ctxspec
            .response
            .or_else(|| basectx.and_then(|b| b.response.borrow().clone()));

        let ctx = Rc::new(Context {
            id,
            out: RefCell::new(HashMap::new()),
            ctrl: RefCell::new(ctrl),
            meta: RefCell::new(meta),
            client: RefCell::new(client),
            utility: RefCell::new(utility),
            op: RefCell::new(Rc::new(Operation::new(&Value::empty_map()))),
            point: RefCell::new(point),
            config: RefCell::new(config),
            entopts: RefCell::new(entopts),
            options: RefCell::new(options),
            optable: RefCell::new(optable),
            cleancfg: RefCell::new(cleancfg),
            opmap: RefCell::new(opmap),
            response: RefCell::new(response),
            result: RefCell::new(result),
            spec: RefCell::new(spec),
            data: RefCell::new(data),
            reqdata: RefCell::new(reqdata),
            mtch: RefCell::new(mtch),
            reqmatch: RefCell::new(reqmatch),
            entity: RefCell::new(entity),
            shared: RefCell::new(shared),
            passed: RefCell::new(ctxspec.sources.unwrap_or_default()),
            sources: RefCell::new(None),
            plan: RefCell::new(None),
            stream_in: RefCell::new(None),
            leg: RefCell::new(None),
            until: Cell::new(None),
        });

        if let Some(transfer) = ctxspec.transfer {
            ctx.ctrl.borrow().borrow_mut().transfer = Some(transfer);
        }

        // Resolve operation.
        let opname = ctxspec.opname.unwrap_or_default();
        let op = ctx.resolve_op(&opname);
        *ctx.op.borrow_mut() = op;

        ctx
    }

    fn resolve_op(&self, opname: &str) -> Rc<Operation> {
        let entname = self.entity().map(|e| e.get_name()).unwrap_or_default();
        let cache_key = format!("{}:{}", entname, opname);

        if let Some(op) = self.opmap.borrow().borrow().get(&cache_key) {
            return op.clone();
        }

        if opname.is_empty() {
            return Rc::new(Operation::new(&Value::empty_map()));
        }

        let opcfg = getpath(&["entity", &entname, "op", opname], &self.config.borrow());

        let input = if opname == "update" || opname == "create" || opname == "patch" {
            "data"
        } else {
            "match"
        };

        let targets = match getp(&opcfg, "points") {
            Value::List(l) => Value::List(l),
            _ => Value::empty_list(),
        };

        let op = Rc::new(Operation::new(&jo(vec![
            ("entity", Value::str(entname)),
            ("name", Value::str(opname)),
            ("input", Value::str(input)),
            ("points", targets),
        ])));

        self.opmap
            .borrow()
            .borrow_mut()
            .insert(cache_key, op.clone());
        op
    }

    pub fn make_error(&self, code: &str, msg: &str) -> ProjectNameError {
        ProjectNameError::new(code, msg)
    }

    /// The context as a record, CLEANED: it leaves the pipeline (a logger, an
    /// error dump), while the live fields stay raw for the pipeline's own use.
    pub fn to_value(&self) -> Value {
        let op = self.op.borrow();
        let spec = match self.spec.borrow().clone() {
            Some(s) => s.borrow().to_value(),
            None => Value::Noval,
        };
        let result = match self.result.borrow().clone() {
            Some(r) => r.borrow().to_value(),
            None => Value::Noval,
        };
        let response = match self.response.borrow().clone() {
            Some(r) => {
                let r = r.borrow();
                jo(vec![
                    ("status", Value::Num(r.status as f64)),
                    ("statusText", Value::str(r.status_text.clone())),
                    ("headers", r.headers.clone()),
                ])
            }
            None => Value::Noval,
        };
        let record = jo(vec![
            ("id", Value::str(self.id.clone())),
            (
                "op",
                jo(vec![
                    ("entity", Value::str(op.entity.clone())),
                    ("name", Value::str(op.name.clone())),
                ]),
            ),
            ("spec", spec),
            ("result", result),
            ("response", response),
            ("meta", self.meta.borrow().clone()),
        ]);
        crate::utility::clean::clean_value(self, &record)
    }

    /// The context utility (set on every pipeline context).
    // The transfer record, the same object as ctrl.transfer.
    pub fn transfer(&self) -> Option<Rc<RefCell<Transfer>>> {
        self.ctrl.borrow().borrow().transfer.clone()
    }

    pub fn util(&self) -> Rc<Utility> {
        self.utility
            .borrow()
            .clone()
            .expect("context utility not set")
    }

    // The entity owns its context, so the context holds it weakly.
    pub fn entity(&self) -> Option<Rc<dyn Entity>> {
        self.entity.borrow().as_ref().and_then(Weak::upgrade)
    }

    pub fn client(&self) -> Option<Rc<ProjectNameSDK>> {
        self.client.borrow().get()
    }

    /// The validated options, as a hook sees them: a copy, so a write into it
    /// reaches no request.
    pub fn options(&self) -> Value {
        vs::clone(&self.options.borrow())
    }

    // The client, or the error a request through this context ends with.
    pub fn live_client(&self, url: &str) -> Result<Rc<ProjectNameSDK>, ProjectNameError> {
        match (&*self.client.borrow(), self.client()) {
            (_, Some(client)) => Ok(client),
            (ClientRef::Owner(_), None) => Err(self.make_error(
                "client_freed",
                &format!(
                    "Client freed: the ProjectNameSDK client of this context has been dropped (URL was: \"{}\")",
                    url
                ),
            )),
            _ => Err(self.make_error("fetch_no_client", "Expected context client.")),
        }
    }

    // --- ctx.out staging helpers -----------------------------------------

    pub fn out_get(&self, key: &str) -> Option<OutVal> {
        self.out.borrow().get(key).cloned()
    }

    pub fn out_set(&self, key: &str, val: OutVal) {
        self.out.borrow_mut().insert(key.to_string(), val);
    }

    pub fn out_take(&self, key: &str) -> Option<OutVal> {
        self.out.borrow_mut().remove(key)
    }

    /// A ctx.out entry as a Value (Noval when absent or not a Value).
    pub fn out_val(&self, key: &str) -> Value {
        match self.out_get(key) {
            Some(OutVal::Val(v)) => v,
            _ => Value::Noval,
        }
    }
}

// Both prints are the cleaned record: a context is what a hook author hands
// to a logger.
impl std::fmt::Debug for Context {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Context({})", vs::jsonify(&self.to_value(), Some(&vs::JsonFlags { indent: 0, offset: 0 })))
    }
}

impl std::fmt::Display for Context {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&vs::jsonify(&self.to_value(), Some(&vs::JsonFlags { indent: 0, offset: 0 })))
    }
}
