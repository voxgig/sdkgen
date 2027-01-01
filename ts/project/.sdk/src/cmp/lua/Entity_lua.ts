
import * as Path from 'node:path'

import {
  cmp, each, camelify, names,
  File, Content, Folder, Fragment, Line, FeatureHook, Slot,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_lua'
import { formatLuaTable, luaPackage, ownModules } from './utility_lua'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, disambiguated when it would clash with another entity's
  // data-type name. The class is a module-local table (snake-cased file name),
  // so this is used only for the local identifier — kept uniform with the other
  // languages.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
    ...ownModules(model),
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/lua/fragment/')

  // The entity's binary slots, by name; '' is its own bytes, reached with no name.
  const slotOptions = linkedSlotOptions(model, target)
  const slots = entitySlots(entity, slotOptions)
  const q = (v: string) => JSON.stringify(v)
  const slotDefs = Object.fromEntries(slots.map(({ name, ...def }: any) => [name, def]))
  const named = slots.filter((slot: any) => '' !== slot.name).map((slot: any) => slot.name)

  const binaryImport = 0 === slots.length ? '' :
    `local BinaryHandle = require("${luaPackage(model)}.utility.codec.handle")

local BINARY_SLOTS = ${formatLuaTable(slotDefs)}
`

  const binarySlot = 0 === slots.length ? '' :
    `-- An entity's bytes never enter its data: they are reached by slot` +
    (0 === named.length ? '.' : ', one of ' + named.map(q).join(', ') +
      (named.length < slots.length ? ', or none for its own' : '') + '.') + `
---@return table
function ${cls}:binary(slot)
  return BinaryHandle.new(self, BINARY_SLOTS, slot)
end
`

  const session = entitySession(entity, slotOptions)
  const parts = 'parts' === session?.dialect
  // The record that completes an upload in parts, which send() answers.
  const answers = null != session && 'complete' in session ? session.complete?.accessor : undefined

  const sessionDriver = null == session ? '' : ('' === binarySlot ? '' : '\n') +
    `local BINARY_SESSION = ${formatLuaTable(parts ? { dialect: 'parts' } : session)}

${parts ?
      `-- An upload in parts: send() moves a whole source in numbered parts, each by an
-- operation of the API, completes the upload where an operation does, and returns
-- the ${answers ?? entity.Name} entity that holds the answer.
---@return table?` :
      `-- An upload session: send() moves a whole source through the entity's own
-- operations, from the offset the server holds, and returns the entity.
---@return ${cls}?`}
---@return table? err
function ${cls}:send(source, opts, ctrl)
  return self:_binary_session("send", source, opts, ctrl)
end

-- What resumes this session in another process: plain data, and a capability.
---@return table?
---@return table? err
function ${cls}:token()
  return self:_binary_session("token")
end

-- A new instance of this entity, ready to send() the rest.
---@return ${cls}?
---@return table? err
function ${cls}:resume(token)
  return self:_binary_session("resume", token)
end

-- The binary feature's session driver; a refusal is answered as \`nil, err\`.
function ${cls}:_binary_session(method, ...)
  local feature = type(self._client) == "table" and rawget(self._client, "_binary") or nil
  if feature == nil then
    return nil, self._entctx:make_error("binary_feature_inactive", 'Entity "${entity.name}" is an ' ..
      "upload session: send(), token() and resume() need the binary feature.")
  end
  local driver = feature:session(self, BINARY_SESSION)
  local ok, out = pcall(driver[method], ...)
  if not ok then
    return nil, out
  end
  return out, nil
end
`

  Folder({ name: luaPackage(model) + '/entity' }, () => {

    File({ name: entity.name + '_entity.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['-- #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ? '' : ({ indent }: any) => {
              EntityOperation({ ff, opname, indent, entity, entrep, cls })
            }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.lua',
        replace: {
          ...entrep,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          EntyClass: cls,

          '-- #BinaryImport\n': binaryImport,
          '-- #BinarySlot\n': binarySlot,
          '-- #SessionDriver\n': sessionDriver,

          '/(?<indent>[ \\t]*)-- #(?<name>[A-Za-z0-9]+)-Hook[ \\t]*\\n?/':
            ({ name, indent }: any) =>
              `${indent}utility.feature_hook(ctx, "${name}")\n`,

          ...opfrags,
        }
      })

    })
  })
})



export {
  Entity
}
