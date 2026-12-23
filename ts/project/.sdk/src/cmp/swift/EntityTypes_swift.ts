

import {
  cmp, each,
  File, Content, Folder,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { swiftVarName , swiftTargetDir, swiftTestDir } from './utility_swift'

import { LANG, swiftTypeName } from './Language_swift'


// One Swift struct property line. `optional` -> `T?`. Property names are
// keyword-safe + lowerCamelCase via swiftVarName; duplicates are dropped by the
// caller so a struct never declares the same property twice.
function propLine(name: string, sentinel: any, optional: boolean): string {
  const st = canonToType(sentinel, LANG)
  const typ = optional ? `${st}?` : st
  const sent = /^\w+$/.test(name) ? '' : '  // ' + JSON.stringify(name)
  return `  public var ${swiftVarName(name)}: ${typ}${sent}\n`
}


function emitStruct(comment: string, typeName: string, items: any[]): void {
  Content(`${comment}
public struct ${typeName} {
`)
  const seen = new Set<string>()
  items.forEach((it: any) => {
    if (null == it || null == it.name) return
    const ident = swiftVarName(it.name)
    if ('' === ident || seen.has(ident)) return
    seen.add(ident)
    Content(propLine(it.name, it.type, !!it.optional))
  })
  Content(`}

`)
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { target } = props
  const { model, log } = props.ctx$

  // only_active:false — a Root scaffolded before create-sdkgen filtered on
  // `active` still generates entity code for inactive entities, and a project
  // keeps its Root until it re-scaffolds; that code needs these typed names.
  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  const entityList = deriveEntityNames(entity)

  warnEntityTypeCollisions(entity, log, LANG)

  Folder({ name: 'Sources' }, () => {
    Folder({ name: swiftTargetDir(model) }, () => {
      Folder({ name: 'entity' }, () => {

        File({ name: model.const.Name + 'Types.' + target.ext }, () => {

          Content(`// Typed models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types are mapped
// from the canonical type sentinels. Do not edit by hand.
//
// These are DOCUMENTARY: the SDK runtime is dynamic (ops take/return the
// \`Value\` enum), so nothing consumes these structs yet — they mirror the
// entity/op shapes for reference and IDE support.

import Foundation

`)

          entityList.forEach((ent: any) => {
            const Name = ent.Name
            const fields = (ent.fields ? each(ent.fields) : [])
              .filter((f: any) => f.a !== false)

            const TypeName = swiftTypeName(ent, entityCollection(model))
            emitStruct(
              `/// ${TypeName} is the typed data model for the ${ent.name} entity.`,
              TypeName,
              fields.map((f: any) => ({ name: f.n, type: f.t, optional: false === f.r }))
            )

            const ops = ent.op || {}
              ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
                if (null == ops[opname]) {
                  return
                }

                const typeName = opTypeName(Name, opname)
                const { items } = opTypeShape(ent, opname)

                emitStruct(
                  `/// ${typeName} is the typed request payload for ${Name}.${opname}.`,
                  typeName,
                  items
                )
              })
          })
        })
      })
    })
  })
})


export {
  EntityTypes,
}
