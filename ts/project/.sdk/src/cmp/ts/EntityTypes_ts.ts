


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames, opActions, entityMatchItems, entityMatchOpen, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG, jsQuote, tsActionTypeName, tsMatchTypeName, tsTypeName } from './Language_ts'


const SOURCE = 'BinarySourceBase'

// A raw body may be a stream as well, which a part of a multipart body may not.
const RAW = canonToType('`$BINARY`', LANG) + ' | ReadableStream | AsyncIterable<Uint8Array>'


function propKey(name: string): string {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) ? name : JSON.stringify(name)
}


function valueType(name: string, type: any): string {
  return '$body' === name ? RAW : canonToType(type, LANG)
}


function member(it: any): string {
  return `${propKey(it.name)}${it.optional ? '?' : ''}: ${valueType(it.name, it.type)}
`
}


// A text is one of the types of a file's content.
function matchType(it: any): string {
  const types: string[] = [...new Set<string>(it.types.map((t: any) => valueType(it.name, t)))]
  const file = types.find((t) => t.includes(SOURCE))
  return types.filter((t) => t === file || !file?.split(' | ').includes(t)).join(' | ')
}


// Whether a type of the entity's names the SDK's own class of file content.
function namesSource(ent: any): boolean {
  return entityMatchItems(ent).some((it: any) => matchType(it).includes(SOURCE)) ||
    ['create', 'update', 'patch'].some((opname: string) => {
      const { items, actions } = opTypeShape(ent, opname)
      return actions.some((shape: any) => shape.raw) ||
        items.some((it: any) => member(it).includes(SOURCE))
    })
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  // Every entity, active or not: a Root scaffolded before create-sdkgen
  // filtered on `active` still generates class files for inactive entities,
  // and a project keeps its Root until it re-scaffolds. Filter on `name`
  // (always present), not `active`.
  const entityList = deriveEntityNames(entity)
  // Derive the PascalCase Name up-front — it is set LAZILY by names(), so an
  // entity not yet named (e.g. a fieldless placeholder) would otherwise read
  // `Name = undefined` below. Parity with the go emitter's fix.

  warnEntityTypeCollisions(entity, log, LANG)

  File({ name: model.const.Name + 'Types.' + LANG.name }, () => {

    Content(`// Typed models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types come from the
// canonical type sentinels via @voxgig/sdkgen canonToType (source of truth:
// @voxgig/apidef VALID_CANON). Do not edit by hand.

${entityList.some(namesSource) ? `import type { ${SOURCE} } from './utility/BinaryUtility'

` : ''}`)

    entityList.forEach((ent: any) => {
      const Name = ent.Name
      const TypeName = tsTypeName(ent, entityCollection(model))
      const fields = (ent.fields ? each(ent.fields) : [])
        .filter((f: any) => f.a !== false)

      Content(`export interface ${TypeName} {
`)
      fields.forEach((f: any) => {
        const opt = false === f.r ? '?' : ''
        Content(`  ${propKey(f.n)}${opt}: ${canonToType(f.t, LANG)}
`)
      })
      Content(`}

// What match() holds: a field of the record, a path parameter of a route, or
// another argument of a route that a binary handle calls.
export interface ${tsMatchTypeName(ent, entityCollection(model))} {
`)
      entityMatchItems(ent, { links: ['read', 'write'] }).forEach((it: any) =>
        Content(`  ${propKey(it.name)}?: ${matchType(it)}
`))
      Content(`${entityMatchOpen(ent) ? `  // The API's definition names no field of a body that a binary handle sends.
  [name: string]: any
` : ''}}

`)

      const ops = ent.op || {}
      ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
        if (null == ops[opname]) {
          return
        }

        const typeName = opTypeName(Name, opname)
        const { items, actions: own, open, closed } = opTypeShape(ent, opname)
        const ownName = tsActionTypeName(ent, opname, entityCollection(model))

        Content(`export interface ${typeName} {
`)
        items.forEach((it: any) => Content('  ' + member(it)))

        const actions = opActions(ops[opname])
        if (0 < actions.length) {
          Content(`
  // Selects a custom action instead of the plain ${opname}:
  //   ${actions.map((a: any) => `'` + a.action + `'`).join(' | ')}
  // The remaining keys are that action's own payload.${0 === own.length ? '' : `
  // A call may take ${ownName} in place of this.`}
  $action?: string
  [action: string]: any
`)
        }
        else if (open) {
          Content(`  // The API's definition names no field of the body.
  [name: string]: any
`)
        }
        else if (closed) {
          Content(`  // The operation takes no argument.
  [name: string]: never
`)
        }

        Content(`}

`)

        if (0 < own.length) {
          const unnamed = items.filter((it: any) => null == it.wire || it.optional)
          Content(`// What a call that selects an action of ${opname} takes: what that action's own
// route requires, and not what the plain ${opname} does.
export type ${ownName} =
${own.map((shape: any) => `  | {
    $action: ${jsQuote(shape.action)}
${shape.items.map((it: any) => '    ' + member(it)).join('')}${shape.raw ? `    $body?: ${RAW}
` : ''}    [key: string]: any
  }
`).join('')}${unnamed.length === items.length ? '' : `  | {
    // Named by a variable: what the plain ${opname} takes, less the headers it requires.
    $action: string
${unnamed.map((it: any) => '    ' + member(it)).join('')}    [key: string]: any
  }
`}
`)
        }
      })
    })
  })
})


export {
  EntityTypes,
}
