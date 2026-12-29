
import * as Path from 'node:path'

import {
  cmp, camelify,
  File, Content, Folder, Fragment,
  entityClassName, entityCollection, entitySlots, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_zig'
import { zigIndent, zigVarName } from './utility_zig'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  const ff = Path.normalize(__dirname + '/../../../src/cmp/zig/fragment/')

  // An upload session's fact, as the generator reads it; none when the
  // entity is not one.
  const session = entitySession(entity)

  Folder({ name: 'entity' }, () => {

    File({ name: zigVarName(entity.name) + '.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      // For each CRUD op: if the spec defines it, splice in the real
      // implementation. Otherwise emit a stub returning the unsupported_op
      // error. Tag-form keys (`#LoadOp`) replace the whole `// #LoadOp` line.
      // Each section opens with its own blank line, so one left out leaves none.
      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['#' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ?
              ({ indent }: any) => {
                const arg = ('create' === opname || 'update' === opname || 'patch' === opname) ?
                  'reqdata' : 'reqmatch'
                // The stub mirrors the real signature: ops resolve to the
                // ENTITY (`list` to a slice of them), so an unsupported op
                // declares the same per-entity result union.
                const ret = 'list' === opname ? 'EntListResult' : 'EntResult'
                Content(zigIndent(`
pub fn ${opname}(self: *${cls}, _${arg}: Value, _ctrl: Value) ${ret} {
    _ = _${arg};
    _ = _ctrl;
    return .{ .err = h.unsupported_op("${opname}", self.name) };
}
`, indent))
                if ('list' !== opname && 'remove' !== opname) {
                  Content(zigIndent(`
pub fn ${opname}_with(self: *${cls}, _${arg}: Value, _ctrl: Value, _opwith: binmod.OpWith) ${ret} {
    _ = _${arg};
    _ = _ctrl;
    _ = _opwith;
    return .{ .err = h.unsupported_op("${opname}", self.name) };
}
`, indent))
                }
              } :
              () => {
                EntityOperation({ ff, opname, entity, entrep, cls })
              }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.zig',
        replace: {
          ...entrep,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          EntyClass: cls,

          // For a project's own copy of the fragment that still holds the runner.
          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `self.utility.feature_hook(ctx, "${name}");`),

          ...opfrags,

          '#BinarySlot': ({ indent }: any) => BinarySlots({ entity, cls, indent }),

          '#SessionField': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `// What the binary feature knows of this upload session.
binary_session: binmod.SessionState = .{},
`),

          '#SessionVtable': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `.session = v_session,
`),

          '#SessionDriver': ({ indent }: any) => null == session ? undefined :
            SessionDriver({ session, cls, indent }),
        }
      })

    })
  })
})



// Zig has no optional argument: the unnamed slot is `binary("")`.
const BinarySlots = cmp(function BinarySlots(props: any) {
  const { entity, cls, indent } = props
  const slots = entitySlots(entity)
  if (0 === slots.length) {
    return
  }

  const opt = (v?: string) => null == v ? 'null' : '"' + v + '"'
  const rows = slots.map((s: any) =>
    `    .{ .name = ${JSON.stringify(s.name)}, .action = ${JSON.stringify(s.action)}, ` +
    `.read = ${opt(s.read)}, .write = ${opt(s.write)} },`).join('\n')

  Content(zigIndent(`
const handle = @import("../utility/codec/handle.zig");

pub const BINARY_SLOTS = [_]handle.BinarySlot{
${rows}
};

pub fn binary(self: *${cls}, slot: []const u8) handle.BinaryHandle(${cls}) {
    return handle.BinaryHandle(${cls}).make(self, &BINARY_SLOTS, slot);
}
`, indent))
})


// An upload session entity's send(), token() and resume().
const SessionDriver = cmp(function SessionDriver(props: any) {
  const { session, cls, indent } = props
  Content(zigIndent(`
const session_handle = @import("../utility/session.zig");
const session_control = @import("../core/control.zig");

// The upload session this entity is, as its model fact says.
pub const BINARY_SESSION = binmod.SessionDef{ .dialect = ${JSON.stringify(session.dialect)}, ` +
    `.append = ${JSON.stringify(session.append)}, .offset = ${JSON.stringify(session.offset)} };

fn v_session(p: *anyopaque) *binmod.SessionState {
    return &e_of(p).binary_session;
}

// Moves a whole source through the entity's own operations, from the offset
// the server holds; it takes what binary("").put() takes, and resolves to the
// entity once the server holds every byte.
pub fn send(self: *${cls}, source: binmod.BinarySource, opts: Value, ctrl: session_control.BinaryCtrl) EntResult {
    return session_handle.Session(${cls}).send(self, &BINARY_SESSION, source, opts, ctrl);
}

// What resumes this session in another process: plain data, and a
// capability. A copy owned by \`a\`: free it with deinit.
pub fn token(self: *${cls}, a: std.mem.Allocator) session_handle.SessionTokenResult {
    return session_handle.Session(${cls}).token(self, &BINARY_SESSION, a);
}

// A new instance of this entity, ready to send, from a token. \`resume\` is a
// zig keyword: the name is written \`@"resume"\` to keep it the one every
// target gives this call.
pub fn @"resume"(self: *${cls}, from: *const session_control.SessionToken) EntResult {
    return session_handle.Session(${cls}).@"resume"(self, &BINARY_SESSION, from);
}
`, indent))
})


export {
  Entity
}
