
use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::control::Transfer;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_bool, get_str, getp};
use crate::core::response::Response;
use crate::core::result::SdkResult;
use crate::core::spec::Spec;
use crate::utility::binary::Sources;
use crate::utility::origin::BareRecord;
use crate::utility::voxgigstruct::Value;

/// Feature: every pipeline hook, with no-op defaults. Features are trait
/// objects (`FeatureRef`); `add_options` mirrors go's AddOptions so
/// featureAdd `__before__` / `__after__` / `__replace__` ordering works.
pub trait Feature {
    fn version(&self) -> String {
        "0.0.1".to_string()
    }
    fn name(&self) -> String;
    fn active(&self) -> bool;

    fn add_options(&self) -> Option<Value> {
        None
    }

    fn init(&mut self, _ctx: &Rc<Context>, _options: &Value) {}

    fn post_construct(&mut self, _ctx: &Rc<Context>) {}
    fn post_construct_entity(&mut self, _ctx: &Rc<Context>) {}
    fn set_data(&mut self, _ctx: &Rc<Context>) {}
    fn get_data(&mut self, _ctx: &Rc<Context>) {}
    fn get_match(&mut self, _ctx: &Rc<Context>) {}
    fn set_match(&mut self, _ctx: &Rc<Context>) {}

    fn pre_point(&mut self, _ctx: &Rc<Context>) {}
    fn pre_spec(&mut self, _ctx: &Rc<Context>) {}
    fn pre_request(&mut self, _ctx: &Rc<Context>) {}
    fn pre_response(&mut self, _ctx: &Rc<Context>) {}
    fn pre_result(&mut self, _ctx: &Rc<Context>) {}
    fn pre_done(&mut self, _ctx: &Rc<Context>) {}
    fn pre_unexpected(&mut self, _ctx: &Rc<Context>) {}

    fn custom_hook(&mut self, _name: &str, _ctx: &Rc<Context>) {}

    fn dispatch(&mut self, name: &str, ctx: &Rc<Context>) {
        match name {
            "PostConstruct" => self.post_construct(ctx),
            "PostConstructEntity" => self.post_construct_entity(ctx),
            "SetData" => self.set_data(ctx),
            "GetData" => self.get_data(ctx),
            "GetMatch" => self.get_match(ctx),
            "SetMatch" => self.set_match(ctx),
            "PrePoint" => self.pre_point(ctx),
            "PreSpec" => self.pre_spec(ctx),
            "PreRequest" => self.pre_request(ctx),
            "PreResponse" => self.pre_response(ctx),
            "PreResult" => self.pre_result(ctx),
            "PreDone" => self.pre_done(ctx),
            "PreUnexpected" => self.pre_unexpected(ctx),
            _ => self.custom_hook(name, ctx),
        }
    }
}

pub type FeatureRef = Rc<RefCell<dyn Feature>>;

/// Entity: the dynamic entity contract (mirrors go core Entity interface).
/// `matchv` is go's Match (— `match` is a rust keyword).
pub trait Entity {
    fn get_name(&self) -> String;
    fn make(&self) -> Rc<dyn Entity>;
    fn data(&self, args: Option<&Value>) -> Value;
    fn matchv(&self, args: Option<&Value>) -> Value;

    fn mark_deleted(&self);
    fn deleted(&self) -> bool;

    // The record as the entity holds it, for the SDK's own use: `data` copies
    // it, and runs a hook that can clean in its turn.
    fn held_data(&self) -> Option<Value> {
        None
    }

    // The context that each of its calls begins from.
    fn context(&self) -> Option<Rc<Context>> {
        None
    }

    // The client's active binary feature, which a binary handle delegates to.
    fn binary_ext(&self) -> Option<Rc<dyn crate::utility::binary::BinaryExt>> {
        None
    }

    fn binary_info(&self) -> Option<crate::utility::binary::SlotInfos> {
        None
    }

    // An upload session entity's record of its session.
    fn binary_session(&self) -> Option<crate::core::control::SessionCell> {
        None
    }
}

/// ProjectNameEntityBase: the full CRUD contract every generated entity
/// implements. Ops the API spec doesn't define are runtime-error stubs.
/// The with-forms take what the closed `Value` union cannot carry: the
/// sources of the call's binary fields, and a binary handle's transfer.
pub trait ProjectNameEntityBase: Entity + Sized {
    fn load_with(self: &Rc<Self>, reqmatch: Value, ctrl: Value, opwith: OpWith) -> Result<Rc<Self>, ProjectNameError>;
    fn list(self: &Rc<Self>, reqmatch: Value, ctrl: Value) -> Result<Vec<Rc<Self>>, ProjectNameError>;
    fn create_with(self: &Rc<Self>, reqdata: Value, ctrl: Value, opwith: OpWith) -> Result<Rc<Self>, ProjectNameError>;
    fn update_with(self: &Rc<Self>, reqdata: Value, ctrl: Value, opwith: OpWith) -> Result<Rc<Self>, ProjectNameError>;
    fn patch_with(self: &Rc<Self>, reqdata: Value, ctrl: Value, opwith: OpWith) -> Result<Rc<Self>, ProjectNameError>;
    fn remove(self: &Rc<Self>, reqmatch: Value, ctrl: Value) -> Result<Rc<Self>, ProjectNameError>;

    fn load(self: &Rc<Self>, reqmatch: Value, ctrl: Value) -> Result<Rc<Self>, ProjectNameError> {
        self.load_with(reqmatch, ctrl, OpWith::default())
    }
    fn create(self: &Rc<Self>, reqdata: Value, ctrl: Value) -> Result<Rc<Self>, ProjectNameError> {
        self.create_with(reqdata, ctrl, OpWith::default())
    }
    fn update(self: &Rc<Self>, reqdata: Value, ctrl: Value) -> Result<Rc<Self>, ProjectNameError> {
        self.update_with(reqdata, ctrl, OpWith::default())
    }
    fn patch(self: &Rc<Self>, reqdata: Value, ctrl: Value) -> Result<Rc<Self>, ProjectNameError> {
        self.patch_with(reqdata, ctrl, OpWith::default())
    }
}

// One entry of a point's `args.params`, as the model declares it.
#[derive(Default, Clone)]
pub struct ParamDef {
    pub name: String,
    pub orig: String,
    pub r#type: String,
    pub kind: String,
    pub reqd: bool,
    pub example: Option<Value>,
}

impl ParamDef {
    pub fn from_value(pd: &Value) -> ParamDef {
        let example = getp(pd, "example");
        ParamDef {
            name: get_str(pd, "name").unwrap_or_default(),
            orig: get_str(pd, "orig").unwrap_or_default(),
            r#type: get_str(pd, "type").unwrap_or_default(),
            kind: get_str(pd, "kind").unwrap_or_default(),
            reqd: get_bool(pd, "reqd").unwrap_or(false),
            example: if example.is_noval() { None } else { Some(example) },
        }
    }
}

#[derive(Default, Clone)]
pub struct OpWith {
    pub sources: Sources,
    pub transfer: Option<Rc<RefCell<Transfer>>>,
}

impl OpWith {
    pub fn sources(sources: Sources) -> OpWith {
        OpWith { sources, transfer: None }
    }
}

/// Transport: `(ctx, url, fetchdef) -> transport-shaped response map`.
/// An Ok(Value::Noval) mirrors go's (nil, nil) transport result.
pub type FetcherFn =
    Rc<dyn Fn(&Rc<Context>, &str, &Value) -> Result<Value, ProjectNameError>>;

#[derive(Clone)]
pub enum OutVal {
    Val(Value),
    Err(ProjectNameError),
    Spec(Rc<RefCell<Spec>>),
    Response(Rc<RefCell<Response>>),
    Result(Rc<RefCell<SdkResult>>),
    Bare(Vec<Rc<BareRecord>>),
}
