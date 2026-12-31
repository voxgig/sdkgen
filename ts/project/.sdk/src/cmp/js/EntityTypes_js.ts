


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import {
  canonToType, deriveEntityNames, entityCollection, opActions, opTypeName, opTypeShape, warnEntityTypeCollisions,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG, jsActionTypeName, jsQuote } from './Language_js'


const IDENT = /^[A-Za-z_$][A-Za-z0-9_$]*$/


type Member = { name: string, type?: unknown, optional: boolean }


// A raw body may be a stream as well, which a part of a multipart body may not.
function memberType(m: Member): string {
  return '$body' !== m.name ? canonToType(m.type, LANG) :
    canonToType('`$BINARY`', LANG) + '|ReadableStream|AsyncIterable<Uint8Array>'
}


// A star on an object type's line would join a quoted name.
function objectType(members: Member[], first = '', last = ''): string {
  return '{\n' + [
    first,
    ...members.map((m) => (IDENT.test(m.name) ? m.name : JSON.stringify(m.name)) +
      (m.optional ? '?' : '') + ': ' + memberType(m)),
    last,
  ].filter((line) => '' !== line).map((line) => '     ' + line + ',\n').join('') + '   }'
}


function typedef(typeName: string, type: string, note = ''): string {
  return `/**\n${note} * @typedef ${typeName}\n * @type {${type}}\n */\n\n`
}


// A @property takes an identifier alone.
function closedTypedef(typeName: string, members: Member[]): string {
  return members.every((m) => IDENT.test(m.name)) ?
    `/**\n * @typedef {Object} ${typeName}\n` + members.map((m) =>
      ` * @property {${memberType(m)}} ${m.optional ? '[' + m.name + ']' : m.name}\n`).join('') + ' */\n\n' :
    typedef(typeName, objectType(members))
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  // Every entity, active or not: an older Root generates class files for both,
  // and a project keeps its Root until it re-scaffolds.
  const entityList = deriveEntityNames(entity)

  warnEntityTypeCollisions(entity, log, LANG)

  File({ name: model.const.Name + 'Types.' + LANG.name }, () => {

    Content(`// Typed models for the ${model.const.Name} SDK (JSDoc typedefs).
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types come from the
// canonical type sentinels via @voxgig/sdkgen canonToType (source of truth:
// @voxgig/apidef VALID_CANON). Annotations only — no runtime effect. Do not
// edit by hand.
//
// A module, so that no type here meets a global of the same name. Another file
// names one by its import: import('./${model.const.Name}Types').<Type>

module.exports = {}

`)

    entityList.forEach((ent: any) => {
      const Name = ent.Name
      const fields = (ent.fields ? each(ent.fields) : [])
        .filter((f: any) => f.a !== false)

      Content(closedTypedef(Name, fields.map((f: any) => ({ name: f.n, type: f.t, optional: false === f.r }))))

      const ops = ent.op || {}
      ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
        if (null == ops[opname]) {
          return
        }

        const typeName = opTypeName(Name, opname)
        const { items, open, closed, actions: own } = opTypeShape(ent, opname)
        const actions = opActions(ops[opname]).map((a: any) => jsQuote(a.action))

        if (0 === actions.length) {
          Content(open || closed ?
            typedef(typeName, objectType(items, '', `[name: string]: ${open ? 'any' : 'never'}`)) :
            closedTypedef(typeName, items))
          return
        }

        const ownName = jsActionTypeName(ent, opname, entityCollection(model))
        Content(typedef(typeName, objectType(items, '', '$action?: string,\n     [action: string]: any'),
          ` * The plain ${opname}, or, by \`$action\`, a custom one: ${actions.join(', ')}.\n` +
          (0 === own.length ? '' : ` * A call may take ${ownName} in place of this.\n`)))
        if (0 === own.length) {
          return
        }

        const unnamed = items.filter((it: any) => null == it.wire || it.optional)
        const named = own.map((shape: any) => objectType(
          [...shape.items, ...(shape.raw ? [{ name: '$body', optional: true }] : [])],
          `$action: ${jsQuote(shape.action)}`, '[key: string]: any'))
        Content(typedef(ownName, named.concat(unnamed.length === items.length ? [] :
          [objectType(unnamed, '$action: string', '[key: string]: any')]).join(' | '),
          ` * What a call that selects an action of ${opname} takes: what that action's own\n` +
          ` * route requires, and not what the plain ${opname} does.\n`))
      })
    })
  })
})


export {
  EntityTypes,
}
