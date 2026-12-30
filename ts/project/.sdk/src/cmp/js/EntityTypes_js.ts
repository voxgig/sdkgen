


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG } from './Language_js'


const IDENT = /^[A-Za-z_$][A-Za-z0-9_$]*$/


// A raw body may be a stream as well, which a part of a multipart body may not.
function memberType(m: { name: string, type: unknown }): string {
  return '$body' !== m.name ? canonToType(m.type, LANG) :
    canonToType('`$BINARY`', LANG) + '|ReadableStream|AsyncIterable<Uint8Array>'
}


// A @property takes an identifier alone. A star on an object type's line joins a quoted name.
function typedef(typeName: string, members: { name: string, type: unknown, optional: boolean }[],
  others?: 'any' | 'never'): string {
  if (null == others && members.every((m) => IDENT.test(m.name))) {
    return `/**\n * @typedef {Object} ${typeName}\n` + members.map((m) =>
      ` * @property {${memberType(m)}} ${m.optional ? '[' + m.name + ']' : m.name}\n`).join('') +
      ' */\n\n'
  }
  return `/**\n * @typedef ${typeName}\n * @type {{\n` + members.map((m) =>
    '     ' + (IDENT.test(m.name) ? m.name : JSON.stringify(m.name)) + (m.optional ? '?' : '') + ': ' +
    memberType(m) + ',\n').join('') + (null == others ? '' : `     [name: string]: ${others},\n`) + '   }}\n */\n\n'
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

      Content(typedef(Name, fields.map((f: any) => ({ name: f.n, type: f.t, optional: false === f.r }))))

      const ops = ent.op || {}
      ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
        if (null == ops[opname]) {
          return
        }

        const { items, open, closed } = opTypeShape(ent, opname)
        Content(typedef(opTypeName(Name, opname), items, open ? 'any' : closed ? 'never' : undefined))
      })
    })
  })
})


export {
  EntityTypes,
}
