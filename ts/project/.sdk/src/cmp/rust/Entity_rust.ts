
import * as Path from 'node:path'

import {
  cmp, camelify,
  File, Content, Folder, Fragment,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_rust'
import { rustModuleName } from './Language_rust'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, but disambiguated when it would clash with another
  // entity's data-type name.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const session = entitySession(entity)

  const entrep = {
    ...stdrep,
  }

  const ff = Path.normalize(__dirname + '/../../../src/cmp/rust/fragment/')

  Folder({ name: 'entity' }, () => {

    File({ name: rustModuleName(entity.name) + '.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['#' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ?
              ({ indent }: any) => {
                const arg = ('create' === opname || 'update' === opname || 'patch' === opname) ?
                  'reqdata' : 'reqmatch'
                // The stub mirrors the real signature: ops resolve to the
                // ENTITY (`list` to a vector of them), so an unsupported op
                // has to declare the same return type to satisfy the trait.
                const ret = 'list' === opname ? 'Vec<Rc<Self>>' : 'Rc<Self>'
                const sig = 'list' === opname || 'remove' === opname ?
                  `fn ${opname}(self: &Rc<Self>, _${arg}: Value, _ctrl: Value)` :
                  `fn ${opname}_with(self: &Rc<Self>, _${arg}: Value, _ctrl: Value, _opwith: OpWith)`
                Content({ indent }, `${sig} -> Result<${ret}, ${model.const.Name}Error> {
    Err(crate::core::helpers::unsupported_op("${opname}", &self.name))
}
`)
              } :
              ({ indent }: any) => {
                EntityOperation({ ff, opname, indent, entity, entrep, cls })
              }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.rs',
        replace: {
          ...entrep,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          EntyClass: cls,

          // For a project's own copy of the fragment that still holds the runner.
          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `self.utility.feature_hook(ctx, "${name}");`),

          // An upload session's record lives on its instance, and goes with it.
          '#SessionField': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `session: crate::core::control::SessionCell,
`),
          '#SessionInit': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `session: Default::default(),
`),
          '#SessionEntity': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `fn binary_session(&self) -> Option<crate::core::control::SessionCell> {
    Some(self.session.clone())
}
`),

          ...opfrags,
        }
      })

      BinarySlots({ target, entity, cls })

      SessionDriver({ entity, cls, session, Name: model.const.Name })

    })
  })
})



// Rust has no optional argument: a lone unnamed slot takes none, else `binary("")`.
const BinarySlots = cmp(function BinarySlots(props: any) {
  const { model } = props.ctx$
  const { target, entity, cls } = props
  const slots = entitySlots(entity, linkedSlotOptions(model, target))
  if (0 === slots.length) {
    return
  }

  const opt = (v?: string) => null == v ? 'None' : 'Some("' + v + '")'
  const rows = slots.map((s: any) =>
    `    BinarySlot { name: ${JSON.stringify(s.name)}, action: ${JSON.stringify(s.action)}, ` +
    `read: ${opt(s.read)}, write: ${opt(s.write)} },`).join('\n')
  const only = 1 === slots.length && '' === slots[0].name

  Content(`

use crate::utility::codec::handle::{BinaryHandle, BinarySlot};

pub const BINARY_SLOTS: &[BinarySlot] = &[
${rows}
];

impl ${cls} {
    pub fn binary(self: &Rc<Self>${only ? '' : ', slot: &str'}) -> BinaryHandle<Self> {
        BinaryHandle::new(self.clone(), BINARY_SLOTS, ${only ? '""' : 'slot'})
    }
}
`)
})


// An upload session: send() moves a whole source through the entity's own
// operations, from the offset the server holds.
const SessionDriver = cmp(function SessionDriver(props: any) {
  const { entity, cls, session, Name } = props
  if (null == session) {
    return
  }

  Content(`

use crate::core::control::{BinaryCtrl, SessionToken};
use crate::utility::binary::{BinaryExt, BinarySource, SessionCall, SessionDef};

pub const SESSION: SessionDef = SessionDef {
    dialect: ${JSON.stringify(session.dialect)},
    append: ${JSON.stringify(session.append)},
    offset: ${JSON.stringify(session.offset)},
};

impl ${cls} {
    // The whole source, from the offset the server holds; resolves to the entity.
    pub fn send(
        self: &Rc<Self>,
        source: BinarySource,
        opts: Value,
        ctrl: impl Into<BinaryCtrl>,
    ) -> Result<Rc<Self>, ${Name}Error> {
        let ext = self.session_ext()?;
        let ctrl = ctrl.into();
        self.session_call(|call| ext.session_send(call, source, &opts, ctrl))?;
        Ok(self.clone())
    }

    // What resumes this session in another process: plain data, and a capability.
    pub fn token(self: &Rc<Self>) -> Result<SessionToken, ${Name}Error> {
        let ext = self.session_ext()?;
        self.session_call(|call| ext.session_token(call))
    }

    // A new instance of this entity, ready to send.
    pub fn resume(self: &Rc<Self>, token: &SessionToken) -> Result<Rc<Self>, ${Name}Error> {
        let ext = self.session_ext()?;
        let state = self.session_call(|call| ext.session_resume(call, token))?;
        let opts = Value::empty_map();
        if let Value::Map(m) = &self.entopts {
            for (k, v) in m.borrow().iter() {
                setp(&opts, k, v.clone());
            }
        }
        let next = ${cls}::new(&self.client, opts);
        let matched = token.match_value();
        next.matchv(Some(&matched));
        next.data(Some(&matched));
        *next.session.borrow_mut() = state;
        Ok(next)
    }

    fn session_ext(&self) -> Result<Rc<dyn BinaryExt>, ${Name}Error> {
        self.client.binary_ext().ok_or_else(|| {
            ${Name}Error::new(
                "binary_feature_inactive",
                "Entity \\"${entity.name}\\" is an upload session: send(), token() and resume() need the binary feature.",
            )
        })
    }

    fn session_call<T>(
        self: &Rc<Self>,
        then: impl FnOnce(&SessionCall) -> Result<T, ${Name}Error>,
    ) -> Result<T, ${Name}Error> {
        let run = |op: &str, args: Value, ctrl: Value, opwith: OpWith| match op {
            "load" => self.load_with(args, ctrl, opwith).map(|_| ()),
            "create" => self.create_with(args, ctrl, opwith).map(|_| ()),
            "patch" => self.patch_with(args, ctrl, opwith).map(|_| ()),
            _ => self.update_with(args, ctrl, opwith).map(|_| ()),
        };
        let data = || self.data(None);
        let matched = || self.matchv(None);
        let call = SessionCall {
            entity_name: self.name.clone(),
            def: &SESSION,
            state: self.session.clone(),
            ctx: self.ent_ctx(),
            data: &data,
            matched: &matched,
            run: &run,
        };
        then(&call)
    }
}
`)
})


export {
  Entity
}
