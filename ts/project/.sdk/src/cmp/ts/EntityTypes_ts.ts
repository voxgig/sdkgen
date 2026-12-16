


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames, opActions, opRawBody, entityMatchItems, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG, tsMatchTypeName, tsTypeName } from './Language_ts'


function propKey(name: string): string {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) ? name : JSON.stringify(name)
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

`)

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

// What match() holds: a field of the record or a path parameter of a route.
export interface ${tsMatchTypeName(ent, entityCollection(model))} {
`)
      entityMatchItems(ent).forEach((it: any) => {
        const types = [...new Set(it.types.map((t: any) => canonToType(t, LANG)))]
        Content(`  ${propKey(it.name)}?: ${types.join(' | ')}
`)
      })
      Content(`}

`)

      const ops = ent.op || {}
      ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
        if (null == ops[opname]) {
          return
        }

        const typeName = opTypeName(Name, opname)
        const { items } = opTypeShape(ent, opname)

        Content(`export interface ${typeName} {
`)
        items.forEach((it: any) => {
          const opt = it.optional ? '?' : ''
          Content(`  ${propKey(it.name)}${opt}: ${canonToType(it.type, LANG)}
`)
        })

        if (('create' === opname || 'update' === opname || 'patch' === opname) &&
          null != opRawBody(ops[opname])) {
          Content(`  $body?: Uint8Array | ArrayBuffer | Blob | ReadableStream | AsyncIterable<Uint8Array> | string
`)
        }

        const actions = opActions(ops[opname])
        if (0 < actions.length) {
          Content(`
  // Selects a custom action instead of the plain ${opname}:
  //   ${actions.map((a: any) => `'` + a.action + `'`).join(' | ')}
  // The remaining keys are that action's own payload.
  $action?: string
  [action: string]: any
`)
        }

        Content(`}

`)
      })
    })
  })
})


export {
  EntityTypes,
}
