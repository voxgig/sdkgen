import {
  cmp, each, Folder, File, Content,
  codecSuite, entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession, targetFeatures,
} from '@voxgig/sdkgen'

import { rustMethodName } from './utility_rust'


const CODEC_OPS = ['load', 'create', 'update', 'patch']


function codecPoints(entity: any): boolean {
  return Object.values(entity.op || {}).some((op: any) =>
    each(op?.points || []).some((pt: any) => false !== pt?.a &&
      (['form', 'multipart', 'raw'].includes(pt?.rb?.kind) || 'raw' === pt?.rs?.kind)))
}


// The entities the shipped codec suite drives, by name. A template cannot
// name an entity in rust, which dispatches statically, so this table is
// generated beside it and only where the codec suite ships.
const TestCodec = cmp(function TestCodec(props: any) {
  const { model } = props.ctx$
  const { target, rustcrate } = props

  const binary = null != targetFeatures(model, target).binary
  if (!binary && !codecSuite(model)) {
    return
  }

  const coll = entityCollection(model)
  const entities = each(coll).filter((e: any) => false !== e.active && codecPoints(e))
  const Name = model.const.Name

  const arms = entities.map((e: any) => {
    const cls = entityClassName(e, coll)
    const slots = entitySlots(e, linkedSlotOptions(model, target))
    const only = 1 === slots.length && '' === slots[0].name
    const bin = only ? 'e.binary()' : 'e.binary(slot)'
    const slotrows = slots.map((s: any) =>
      `(${JSON.stringify(s.name)}, ${null != s.read}, ${null != s.write})`).join(', ')
    const handle = `            slots: vec![${slotrows}],
            named: ${!only && 0 < slots.length},
` + (0 === slots.length ? `            bytes: None,
            put: None,
            inactive: None,` : `            bytes: Some(Box::new({
                let e = e.clone();
                move |slot, opts, ctrl| { let _ = slot; ${bin}.bytes(opts, ctrl) }
            })),
            put: Some(Box::new({
                let e = e.clone();
                move |slot, src, ctrl| { let _ = slot; ${bin}.put(src, Value::Noval, ctrl).map(|got| Rc::ptr_eq(&got, &e)) }
            })),
            inactive: Some(Box::new({
                let e = e.clone();
                move |slot| {
                    let _ = slot;
                    vec![
                        ${bin}.save("x", Value::Noval, Value::Noval).map(|_| ()),
                        ${bin}.stream(Value::Noval, Value::Noval).map(|_| ()),
                        ${bin}.open(Value::Noval, Value::Noval).map(|_| ()),
                    ]
                }
            })),`)
    const adapter = 0 === slots.length ? '            handle: None,' : `            handle: Some(Box::new({
                let e = e.clone();
                move |slot: &str| Box::new(H${cls}(e.clone(), slot.to_string())) as Box<dyn Handle>
            })),`
    return `        "${e.name}" => {
            let e: Rc<${rustcrate}::entity::${cls}> = client.${rustMethodName(e.name)}(Value::Noval);
            Some(CodecEntity {
            op: Box::new({
                let e = e.clone();
                move |opname, args, ctrl, opwith| {
                    let got = match opname {
${CODEC_OPS.map((op) => `                        "${op}" => e.${op}_with(args, ctrl, opwith),`).join('\n')}
                        _ => return Err(${Name}Error::new("unsupported_op", opname)),
                    }?;
                    Ok(got.data(None))
                }
            }),
            set: Box::new({
                let e = e.clone();
                move |val| {
                    e.data(Some(&val));
                    e.matchv(Some(&val));
                }
            }),
            matchv: Box::new({
                let e = e.clone();
                move |val| e.matchv(val.as_ref())
            }),
${handle}
${adapter}
            session: ${null == entitySession(e) ? 'None' : `Some(Box::new(S${cls}(e.clone())))`},
        })
        }`
  })

  const adapters = entities.filter((e: any) => 0 < entitySlots(e, linkedSlotOptions(model, target)).length).map((e: any) => {
    const cls = entityClassName(e, coll)
    const slots = entitySlots(e, linkedSlotOptions(model, target))
    const only = 1 === slots.length && '' === slots[0].name
    const bin = only ? 'self.0.binary()' : 'self.0.binary(&self.1)'
    return `struct H${cls}(Rc<${rustcrate}::entity::${cls}>, String);

impl Handle for H${cls} {
    fn bytes(&self, opts: Value, ctrl: BinaryCtrl) -> R<Vec<u8>> {
        ${bin}.bytes(opts, ctrl)
    }
    fn put(&self, src: BinarySource, opts: Value, ctrl: BinaryCtrl) -> R<bool> {
        ${bin}.put(src, opts, ctrl).map(|got| Rc::ptr_eq(&got, &self.0))
    }
    fn stream(&self, opts: Value, ctrl: BinaryCtrl) -> R<BinaryReadStream> {
        ${bin}.stream(opts, ctrl)
    }
    fn pipe(&self, sink: Sink, opts: Value, ctrl: BinaryCtrl) -> R<bool> {
        ${bin}.pipe(sink, opts, ctrl).map(|got| Rc::ptr_eq(&got, &self.0))
    }
    fn save(&self, path: &str, opts: Value, ctrl: BinaryCtrl) -> R<bool> {
        ${bin}.save(path, opts, ctrl).map(|got| Rc::ptr_eq(&got, &self.0))
    }
    fn save_into(&self, dir: &str, opts: Value, ctrl: BinaryCtrl) -> R<bool> {
        ${bin}.save_into(dir, opts, ctrl).map(|got| Rc::ptr_eq(&got, &self.0))
    }
    fn info(&self) -> Option<TransferInfo> {
        ${bin}.info().ok().flatten()
    }
    fn info_checked(&self) -> R<Option<TransferInfo>> {
        ${bin}.info()
    }
    fn save_resume(&self, path: &str, token: &ResumeToken, opts: Value, ctrl: BinaryCtrl) -> R<bool> {
        ${bin}.save_resume(path, token, opts, ctrl).map(|got| Rc::ptr_eq(&got, &self.0))
    }
    fn token(&self) -> R<Option<ResumeToken>> {
        ${bin}.token()
    }
}
`
  })

  const sessions = entities.filter((e: any) => null != entitySession(e)).map((e: any) => {
    const cls = entityClassName(e, coll)
    return `struct S${cls}(Rc<${rustcrate}::entity::${cls}>);

impl Session for S${cls} {
    fn dialect(&self) -> &'static str {
        ${JSON.stringify(entitySession(e)!.dialect)}
    }
    fn create(&self, data: Value, opwith: OpWith) -> R<Value> {
        self.0.create_with(data, Value::Noval, opwith).map(|got| got.data(None))
    }
    fn send(&self, src: BinarySource, opts: Value, ctrl: BinaryCtrl) -> R<bool> {
        self.0.send(src, opts, ctrl).map(|got| Rc::ptr_eq(&got, &self.0))
    }
    fn token(&self) -> R<SessionToken> {
        self.0.token()
    }
    fn resume(&self, token: &SessionToken) -> R<Box<dyn Session>> {
        self.0.resume(token).map(|next| Box::new(S${cls}(next)) as Box<dyn Session>)
    }
    fn data(&self) -> Value {
        self.0.data(None)
    }
}
`
  })

  Folder({ name: 'codec_entities' }, () => {
    File({ name: 'mod.' + target.ext }, () => {
      Content(`// The entities the codec suite drives, generated per model (see TestCodec_rust).

#![allow(dead_code, unused_imports, unused_variables)]

use std::rc::Rc;

use ${rustcrate}::{BinarySource, Entity, OpWith, ${Name}EntityBase, ${Name}Error, ${Name}SDK, Value};
use ${rustcrate}::core::control::{BinaryCtrl, ResumeToken, SessionToken, TransferInfo};
use ${rustcrate}::utility::binary::{BinaryReadStream, Sink};

type R<T> = Result<T, ${Name}Error>;

// A binary handle of any entity, for a suite that cannot name one.
pub trait Handle {
    fn bytes(&self, opts: Value, ctrl: BinaryCtrl) -> R<Vec<u8>>;
    fn put(&self, src: BinarySource, opts: Value, ctrl: BinaryCtrl) -> R<bool>;
    fn stream(&self, opts: Value, ctrl: BinaryCtrl) -> R<BinaryReadStream>;
    fn pipe(&self, sink: Sink, opts: Value, ctrl: BinaryCtrl) -> R<bool>;
    fn save(&self, path: &str, opts: Value, ctrl: BinaryCtrl) -> R<bool>;
    fn save_into(&self, dir: &str, opts: Value, ctrl: BinaryCtrl) -> R<bool>;
    fn info(&self) -> Option<TransferInfo>;
    // info() as it answers: an unknown slot is refused.
    fn info_checked(&self) -> R<Option<TransferInfo>>;
    fn save_resume(&self, path: &str, token: &ResumeToken, opts: Value, ctrl: BinaryCtrl) -> R<bool>;
    // The slot's last kept partial's token; an unknown slot is refused.
    fn token(&self) -> R<Option<ResumeToken>>;
}

// An upload session entity, for a suite that cannot name one.
pub trait Session {
    fn dialect(&self) -> &'static str;
    fn create(&self, data: Value, opwith: OpWith) -> R<Value>;
    fn send(&self, src: BinarySource, opts: Value, ctrl: BinaryCtrl) -> R<bool>;
    fn token(&self) -> R<SessionToken>;
    fn resume(&self, token: &SessionToken) -> R<Box<dyn Session>>;
    fn data(&self) -> Value;
}

pub type OpFn = Box<dyn Fn(&str, Value, Value, OpWith) -> Result<Value, ${Name}Error>>;
pub type BytesFn = Box<dyn Fn(&str, Value, Value) -> Result<Vec<u8>, ${Name}Error>>;
pub type PutFn = Box<dyn Fn(&str, BinarySource, Value) -> Result<bool, ${Name}Error>>;
pub type InactiveFn = Box<dyn Fn(&str) -> Vec<Result<(), ${Name}Error>>>;

pub struct CodecEntity {
    pub op: OpFn,
    // Each binary slot: its name, and whether it reads and writes.
    pub slots: Vec<(&'static str, bool, bool)>,
    // Whether binary() takes a slot name.
    pub named: bool,
    pub set: Box<dyn Fn(Value)>,
    // The entity's match, replaced by a value given.
    pub matchv: Box<dyn Fn(Option<Value>) -> Value>,
    pub bytes: Option<BytesFn>,
    pub put: Option<PutFn>,
    pub inactive: Option<InactiveFn>,
    pub handle: Option<Box<dyn Fn(&str) -> Box<dyn Handle>>>,
    // An upload session's send(), token() and resume(); its append is no slot.
    pub session: Option<Box<dyn Session>>,
}

pub type Client = Rc<${Name}SDK>;

pub fn new_client(options: Value) -> Client {
    ${Name}SDK::new(crate::common::at_path(&options)).expect("the codec suite's client")
}

${adapters.join('\n')}
${sessions.join('\n')}
pub fn entity(client: &Client, name: &str) -> Option<CodecEntity> {
    match name {
${arms.join('\n')}
        _ => None,
    }
}
`)
    })
  })
})


export {
  TestCodec
}
