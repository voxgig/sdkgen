use std::cell::RefCell;
use std::rc::Rc;

use crate::core::control::{BinaryCtrl, ResumeToken, Transfer, TransferInfo};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, jo};
use crate::core::types::{OpWith, ProjectNameEntityBase};
use crate::utility::binary::{BinaryCall, BinaryExt, BinaryReadStream, BinarySource, Sink};
use crate::utility::media::RAW_BODY;
use crate::utility::voxgigstruct::Value;

// A slot the entity component derived from the model: the action whose
// points move its bytes ('' for the entity's own), and the operations that
// read and write them.
pub struct BinarySlot {
    pub name: &'static str,
    pub action: &'static str,
    pub read: Option<&'static str>,
    pub write: Option<&'static str>,
}

// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's, given the slot,
// its direction and selection, and a run of the operation.
pub struct BinaryHandle<E: ProjectNameEntityBase> {
    entity: Rc<E>,
    slot: String,
    def: Option<&'static BinarySlot>,
}

impl<E: ProjectNameEntityBase + 'static> BinaryHandle<E> {
    pub fn new(entity: Rc<E>, slots: &'static [BinarySlot], slot: &str) -> BinaryHandle<E> {
        BinaryHandle {
            entity,
            slot: slot.to_string(),
            def: slots.iter().find(|s| s.name == slot),
        }
    }

    pub fn name(&self) -> &str {
        &self.slot
    }

    // The whole body, or one range of it, within limit.buffer.
    pub fn bytes(&self, opts: Value, ctrl: impl Into<BinaryCtrl>) -> Result<Vec<u8>, ProjectNameError> {
        let ctrl = ctrl.into();
        let ext = self.entity.binary_ext();
        if ext.is_none() && !getp(&opts, "range").is_nullish() {
            return Err(self.inactive("read a range"));
        }
        let def = self.direction("read")?;
        if let Some(ext) = ext {
            return self.call(def, "read", |call| ext.bytes(call, &opts, ctrl.clone()));
        }
        let transfer = self.transfer("read");
        self.entity.load_with(
            self.select(def),
            ctrl.ctrl,
            OpWith { sources: Vec::new(), transfer: Some(transfer.clone()) },
        )?;
        let bytes = transfer.borrow_mut().bytes.take();
        Ok(bytes.unwrap_or_default())
    }

    // Sends a source as the slot's body; resolves to the entity.
    pub fn put(
        &self,
        source: BinarySource,
        opts: Value,
        ctrl: impl Into<BinaryCtrl>,
    ) -> Result<Rc<E>, ProjectNameError> {
        let ctrl = ctrl.into();
        let def = self.direction("write")?;
        if let Some(ext) = self.entity.binary_ext() {
            self.call(def, "write", |call| ext.put(call, source.clone(), &opts, ctrl.clone()))?;
            return Ok(self.entity.clone());
        }
        let opwith = OpWith {
            sources: vec![(RAW_BODY.to_string(), source)],
            transfer: Some(self.transfer("write")),
        };
        self.run(def, "write", self.select(def), ctrl.ctrl, opwith)?;
        Ok(self.entity.clone())
    }

    // The body as it arrives, at constant memory.
    pub fn stream(&self, opts: Value, ctrl: impl Into<BinaryCtrl>) -> Result<BinaryReadStream, ProjectNameError> {
        let ctrl = ctrl.into();
        let ext = self.feature("stream")?;
        let def = self.direction("read")?;
        self.call(def, "read", |call| ext.stream(call, &opts, ctrl.clone()))
    }

    // The body as a reader, as stream() gives it.
    pub fn open(&self, opts: Value, ctrl: impl Into<BinaryCtrl>) -> Result<BinaryReadStream, ProjectNameError> {
        let ctrl = ctrl.into();
        let ext = self.feature("open")?;
        let def = self.direction("read")?;
        self.call(def, "read", |call| ext.stream(call, &opts, ctrl.clone()))
    }

    // The body copied into a writer or a callback; resolves to the entity.
    pub fn pipe(&self, sink: Sink, opts: Value, ctrl: impl Into<BinaryCtrl>) -> Result<Rc<E>, ProjectNameError> {
        let ctrl = ctrl.into();
        let ext = self.feature("pipe")?;
        let def = self.direction("read")?;
        let mut sink = Some(sink);
        self.call(def, "read", |call| match sink.take() {
            Some(sink) => ext.pipe(call, sink, &opts, ctrl.clone()),
            None => Ok(()),
        })?;
        Ok(self.entity.clone())
    }

    // The body written to the caller's path; resolves to the entity.
    pub fn save(&self, path: &str, opts: Value, ctrl: impl Into<BinaryCtrl>) -> Result<Rc<E>, ProjectNameError> {
        let ctrl = ctrl.into();
        let ext = self.feature("save")?;
        let def = self.direction("read")?;
        self.call(def, "read", |call| ext.save(call, path, None, &opts, ctrl.clone()))?;
        Ok(self.entity.clone())
    }

    // A save that continues the partial a token names, from its offset;
    // resolves to the entity.
    pub fn save_resume(
        &self,
        path: &str,
        token: &ResumeToken,
        opts: Value,
        ctrl: impl Into<BinaryCtrl>,
    ) -> Result<Rc<E>, ProjectNameError> {
        let ctrl = ctrl.into();
        let ext = self.feature("save")?;
        let def = self.direction("read")?;
        self.call(def, "read", |call| ext.save(call, path, Some(token), &opts, ctrl.clone()))?;
        Ok(self.entity.clone())
    }

    // Under the server's name, once made safe; resolves to the entity.
    pub fn save_into(&self, dir: &str, opts: Value, ctrl: impl Into<BinaryCtrl>) -> Result<Rc<E>, ProjectNameError> {
        let ctrl = ctrl.into();
        let ext = self.feature("saveInto")?;
        let def = self.direction("read")?;
        self.call(def, "read", |call| ext.save_into(call, dir, &opts, ctrl.clone()))?;
        Ok(self.entity.clone())
    }

    // What the server said of the last completed transfer of this slot.
    pub fn info(&self) -> Result<Option<TransferInfo>, ProjectNameError> {
        self.known()?;
        Ok(self.entity.binary_info().and_then(|infos| infos.borrow().infos.get(&self.slot).cloned()))
    }

    // The resume token of this slot's last kept partial, if any.
    pub fn token(&self) -> Result<Option<ResumeToken>, ProjectNameError> {
        self.known()?;
        Ok(self.entity.binary_info().and_then(|infos| infos.borrow().tokens.get(&self.slot).cloned()))
    }

    fn known(&self) -> Result<&'static BinarySlot, ProjectNameError> {
        self.def.ok_or_else(|| {
            ProjectNameError::new(
                "binary_slot_unknown",
                &format!("Entity \"{}\" has no binary slot \"{}\".", self.entity.get_name(), self.slot),
            )
        })
    }

    fn feature(&self, what: &str) -> Result<Rc<dyn BinaryExt>, ProjectNameError> {
        self.entity.binary_ext().ok_or_else(|| self.inactive(what))
    }

    fn run(
        &self,
        def: &BinarySlot,
        way: &str,
        select: Value,
        ctrl: Value,
        opwith: OpWith,
    ) -> Result<(), ProjectNameError> {
        let op = if "read" == way { def.read } else { def.write };
        match op {
            Some("load") => self.entity.load_with(select, ctrl, opwith).map(|_| ()),
            Some("create") => self.entity.create_with(select, ctrl, opwith).map(|_| ()),
            Some("patch") => self.entity.patch_with(select, ctrl, opwith).map(|_| ()),
            _ => self.entity.update_with(select, ctrl, opwith).map(|_| ()),
        }
    }

    fn call<T>(
        &self,
        def: &'static BinarySlot,
        way: &'static str,
        then: impl FnOnce(&BinaryCall) -> Result<T, ProjectNameError>,
    ) -> Result<T, ProjectNameError> {
        let run = |select: Value, ctrl: Value, opwith: OpWith| self.run(def, way, select, ctrl, opwith);
        let matched = || crate::utility::binary::match_text(&self.entity.matchv(None));
        let call = BinaryCall {
            ctx: self.entity.context(),
            infos: self.entity.binary_info().unwrap_or_default(),
            entity_name: self.entity.get_name(),
            matched: &matched,
            slot: self.slot.clone(),
            direction: way,
            select: self.select(def),
            run: &run,
        };
        then(&call)
    }

    fn transfer(&self, direction: &str) -> Rc<RefCell<Transfer>> {
        Rc::new(RefCell::new(Transfer::new(&self.slot, direction)))
    }

    fn select(&self, def: &BinarySlot) -> Value {
        if def.action.is_empty() {
            Value::empty_map()
        } else {
            jo(vec![("$action", Value::str(def.action))])
        }
    }

    fn direction(&self, way: &str) -> Result<&'static BinarySlot, ProjectNameError> {
        let def = self.known()?;
        let op = if "read" == way { def.read } else { def.write };
        if op.is_none() {
            return Err(ProjectNameError::new(
                "binary_slot_direction",
                &format!(
                    "The binary slot \"{}\" of entity \"{}\" cannot be {}.",
                    self.slot,
                    self.entity.get_name(),
                    if "read" == way { "read" } else { "written" }
                ),
            ));
        }
        Ok(def)
    }

    fn inactive(&self, what: &str) -> ProjectNameError {
        ProjectNameError::new(
            "binary_feature_inactive",
            &format!(
                "The binary slot \"{}\" of entity \"{}\" cannot {} without the binary \
                 feature; in core it answers bytes() and put().",
                self.slot,
                self.entity.get_name(),
                what
            ),
        )
    }
}
