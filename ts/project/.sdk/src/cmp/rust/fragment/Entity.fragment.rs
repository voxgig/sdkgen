// EntityName entity client (generated — mirrors the go Entity fragment).

// Ops present vary per entity, so some shared imports may go unused.
#![allow(unused_imports)]

use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::{Context, CtxSpec};
use crate::core::entity_base::EntityBase;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_bool, getp, setp, to_map};
use crate::core::sdk::ProjectNameSDK;
use crate::core::types::{Entity, OpWith, ProjectNameEntityBase};
use crate::core::utility_type::Utility;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub struct EntyClass {
    base: EntityBase,
    // #SessionField
}

// What the entities share reads as this one's own: self.data, self.run_op().
impl std::ops::Deref for EntyClass {
    type Target = EntityBase;

    fn deref(&self) -> &EntityBase {
        &self.base
    }
}

impl EntyClass {
    pub fn new(client: &Rc<ProjectNameSDK>, entarg: Value) -> Rc<EntyClass> {
        let e = Rc::new(EntyClass {
            base: EntityBase::new("entityname", client, entarg),
            // #SessionInit
        });
        e.construct(e.clone());
        e
    }

    pub fn stream(
        &self,
        action: &str,
        args: Value,
        callopts: Value,
    ) -> Result<std::vec::IntoIter<Value>, ProjectNameError> {
        self.base.stream(action, args, callopts)
    }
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

    fn held_data(&self) -> Option<Value> {
        Some(self.data.borrow().clone())
    }

    fn context(&self) -> Option<Rc<Context>> {
        Some(self.ent_ctx())
    }

    fn make(&self) -> Rc<dyn Entity> {
        EntyClass::new(&self.client, self.clone_opts()) as Rc<dyn Entity>
    }

    fn data(&self, args: Option<&Value>) -> Value {
        self.base.data(args)
    }

    fn matchv(&self, args: Option<&Value>) -> Value {
        self.base.matchv(args)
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
