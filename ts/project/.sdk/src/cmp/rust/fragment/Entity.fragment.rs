// EntityName entity client (generated — mirrors the go Entity fragment).

// Ops present vary per entity, so some shared imports may go unused.
#![allow(unused_imports)]

use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::{Context, CtxSpec};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_bool, getp, setp, to_map};
use crate::core::sdk::ProjectNameSDK;
use crate::core::types::{Entity, OpWith, ProjectNameEntityBase};
use crate::core::utility_type::Utility;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub struct EntyClass {
    name: String,
    #[allow(dead_code)]
    client: Rc<ProjectNameSDK>,
    utility: Rc<Utility>,
    entopts: Value,
    data: RefCell<Value>,
    mtch: RefCell<Value>,
    entctx: RefCell<Option<Rc<Context>>>,
    // Set when a remove marks this instance deleted.
    deleted: RefCell<bool>,
    binary_info: crate::utility::binary::SlotInfos,
    // #SessionField
}

impl EntyClass {
    // `active` is the one entity option; any other member of the accessor's
    // argument starts the match, so `client.Moon(planet_id_map)` names the parent.
    pub fn new(client: &Rc<ProjectNameSDK>, entarg: Value) -> Rc<EntyClass> {
        let entopts = Value::empty_map();
        let start = Value::empty_map();
        if let Value::Map(m) = &entarg {
            for (k, v) in m.borrow().iter() {
                setp(if k.as_str() == "active" { &entopts } else { &start }, k, v.clone());
            }
        }
        if get_bool(&entopts, "active").is_none() {
            setp(&entopts, "active", Value::Bool(true));
        } else if get_bool(&entopts, "active") != Some(false) {
            setp(&entopts, "active", Value::Bool(true));
        }

        let e = Rc::new(EntyClass {
            name: "entityname".to_string(),
            client: client.clone(),
            utility: client.get_utility(),
            entopts: entopts.clone(),
            data: RefCell::new(Value::empty_map()),
            mtch: RefCell::new(vs::clone(&start)),
            entctx: RefCell::new(None),
            deleted: RefCell::new(false),
            binary_info: Default::default(),
            // #SessionInit
        });

        let entctx = e.utility.make_context(
            CtxSpec {
                entity: Some(e.clone() as Rc<dyn Entity>),
                entopts: Some(entopts),
                ..Default::default()
            },
            Some(&client.get_root_ctx()),
        );

        e.utility.feature_hook(&entctx, "PostConstructEntity");

        *e.entctx.borrow_mut() = Some(entctx);

        e
    }

    fn ent_ctx(&self) -> Rc<Context> {
        self.entctx
            .borrow()
            .clone()
            .expect("entity context not initialised")
    }

    // Runs the pipeline and returns the terminal result VALUE. The entity
    // contract lives one level up, in the op methods below: they call this,
    // then hand back the entity. It is split that way because
    // `Value` is a closed data union that cannot carry an entity.
    fn run_op(
        &self,
        ctx: &Rc<Context>,
        post_done: &dyn Fn(&Rc<Context>),
    ) -> Result<Value, ProjectNameError> {
        let predone = std::cell::Cell::new(false);
        let out = self.run_steps(ctx, post_done, &predone);
        // A refusal or a failed step left before PreDone.
        if !predone.get() {
            self.utility.feature_hook(ctx, "PreDone");
        }
        out
    }

    fn run_steps(
        &self,
        ctx: &Rc<Context>,
        post_done: &dyn Fn(&Rc<Context>),
        predone: &std::cell::Cell<bool>,
    ) -> Result<Value, ProjectNameError> {
        let utility = &self.utility;

        // #PrePoint-Hook

        let point = match utility.make_point(ctx) {
            Ok(p) => p,
            Err(err) => return utility.make_error(ctx, Some(err)),
        };
        ctx.out_set("point", crate::core::types::OutVal::Val(point));

        // #PreSpec-Hook

        let spec = match utility.make_spec(ctx) {
            Ok(s) => s,
            Err(err) => return utility.make_error(ctx, Some(err)),
        };
        ctx.out_set("spec", crate::core::types::OutVal::Spec(spec));

        // #PreRequest-Hook

        let resp = match utility.make_request(ctx) {
            Ok(r) => r,
            Err(err) => return utility.make_error(ctx, Some(err)),
        };
        ctx.out_set("request", crate::core::types::OutVal::Response(resp));

        // #PreResponse-Hook

        let resp2 = match utility.make_response(ctx) {
            Ok(r) => r,
            Err(err) => return utility.make_error(ctx, Some(err)),
        };
        ctx.out_set("response", crate::core::types::OutVal::Response(resp2));

        // #PreResult-Hook

        let result = match utility.make_result(ctx) {
            Ok(r) => r,
            Err(err) => return utility.make_error(ctx, Some(err)),
        };
        ctx.out_set("result", crate::core::types::OutVal::Result(result));

        predone.set(true);
        // #PreDone-Hook

        post_done(ctx);

        utility.done(ctx)
    }

    pub fn stream(
        &self,
        action: &str,
        args: Value,
        callopts: Value,
    ) -> Result<std::vec::IntoIter<Value>, ProjectNameError> {
        let stream_opts = match &callopts {
            Value::Map(_) => callopts.clone(),
            _ => Value::empty_map(),
        };

        // A copy: the caller's ctrl gains no key, and explain stays its own record.
        let ctrl = Value::empty_map();
        if let Value::Map(m) = to_map(&getp(&stream_opts, "ctrl")) {
            for (k, v) in m.borrow().iter() {
                setp(&ctrl, k, v.clone());
            }
        }
        setp(&ctrl, "stream", stream_opts.clone());

        // `args` carries the op's request match (list/load); pass it through
        // as reqmatch so the same pipeline the op methods run is exercised.
        let reqmatch = match to_map(&args) {
            Value::Map(m) => Value::Map(m),
            _ => Value::empty_map(),
        };

        let ctx = self.utility.make_context(
            CtxSpec {
                opname: Some(action.to_string()),
                ctrl: Some(ctrl),
                mtch: Some(self.mtch.borrow().clone()),
                data: Some(self.data.borrow().clone()),
                reqmatch: Some(reqmatch),
                ..Default::default()
            },
            Some(&self.ent_ctx()),
        );

        // Run the same pipeline as run_op. A failed step leaves through
        // make_error, then PreDone, as an operation's does.
        let fail = |e: ProjectNameError| {
            let out = self.utility.make_error(&ctx, Some(e)).map(stream_items);
            self.utility.feature_hook(&ctx, "PreDone");
            out
        };
        self.utility.feature_hook(&ctx, "PrePoint");
        let point = match self.utility.make_point(&ctx) {
            Ok(p) => p,
            Err(e) => return fail(e),
        };
        ctx.out_set("point", crate::core::types::OutVal::Val(point));

        self.utility.feature_hook(&ctx, "PreSpec");
        let spec = match self.utility.make_spec(&ctx) {
            Ok(s) => s,
            Err(e) => return fail(e),
        };
        ctx.out_set("spec", crate::core::types::OutVal::Spec(spec));

        self.utility.feature_hook(&ctx, "PreRequest");
        let resp = match self.utility.make_request(&ctx) {
            Ok(r) => r,
            Err(e) => return fail(e),
        };
        ctx.out_set("request", crate::core::types::OutVal::Response(resp));

        self.utility.feature_hook(&ctx, "PreResponse");
        let resp2 = match self.utility.make_response(&ctx) {
            Ok(r) => r,
            Err(e) => return fail(e),
        };
        ctx.out_set("response", crate::core::types::OutVal::Response(resp2));

        self.utility.feature_hook(&ctx, "PreResult");
        let result = match self.utility.make_result(&ctx) {
            Ok(r) => r,
            Err(e) => return fail(e),
        };
        ctx.out_set("result", crate::core::types::OutVal::Result(result));

        self.utility.feature_hook(&ctx, "PreDone");

        // Inbound: prefer the streaming feature's incremental producer; else
        // fall back to the materialised items so `stream` always yields.
        let cur = ctx.result.borrow().clone();
        if let Some(res) = &cur {
            let streamfn = res.borrow().stream.clone();
            if let Some(sf) = streamfn {
                // done() does not run on this path, so its record is cleaned here.
                self.utility.clean_explain(&ctx);
                return Ok(sf().into_iter());
            }
        }

        self.utility.done(&ctx).map(stream_items)
    }
}

// The items of what done or make_error hands back: under `throw: false` a
// failure hands back the data there is.
fn stream_items(data: Value) -> std::vec::IntoIter<Value> {
    let items: Vec<Value> = match data {
        Value::List(l) => l.borrow().iter().cloned().collect(),
        Value::Noval | Value::Null => Vec::new(),
        other => vec![other],
    };
    items.into_iter()
}

impl Entity for EntyClass {
    fn binary_ext(&self) -> Option<Rc<dyn crate::utility::binary::BinaryExt>> {
        self.client.binary_ext()
    }

    fn binary_info(&self) -> Option<crate::utility::binary::SlotInfos> {
        Some(self.binary_info.clone())
    }

    // #SessionEntity

    fn get_name(&self) -> String {
        self.name.clone()
    }

    fn mark_deleted(&self) {
        *self.deleted.borrow_mut() = true;
    }

    fn deleted(&self) -> bool {
        *self.deleted.borrow()
    }

    fn make(&self) -> Rc<dyn Entity> {
        let opts = Value::empty_map();
        if let Value::Map(m) = &self.entopts {
            for (k, v) in m.borrow().iter() {
                setp(&opts, k, v.clone());
            }
        }
        EntyClass::new(&self.client, opts) as Rc<dyn Entity>
    }

    fn data(&self, args: Option<&Value>) -> Value {
        if let Some(arg) = args {
            if !arg.is_noval() && !arg.is_null() {
                *self.data.borrow_mut() = vs::clone(arg);
                self.utility.feature_hook(&self.ent_ctx(), "SetData");
            }
        }

        self.utility.feature_hook(&self.ent_ctx(), "GetData");
        vs::clone(&self.data.borrow())
    }

    fn matchv(&self, args: Option<&Value>) -> Value {
        if let Some(arg) = args {
            if !arg.is_noval() && !arg.is_null() {
                let cloned = to_map(&vs::clone(arg));
                *self.mtch.borrow_mut() = match cloned {
                    Value::Map(m) => Value::Map(m),
                    _ => Value::empty_map(),
                };
                self.utility.feature_hook(&self.ent_ctx(), "SetMatch");
            }
        }

        self.utility.feature_hook(&self.ent_ctx(), "GetMatch");
        vs::clone(&self.mtch.borrow())
    }
}

impl ProjectNameEntityBase for EntyClass {
    // #LoadOp

    // #ListOp

    // #CreateOp

    // #UpdateOp

    // #PatchOp

    // #RemoveOp
}
