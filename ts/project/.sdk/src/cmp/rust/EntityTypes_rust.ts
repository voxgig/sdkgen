


import {
  cmp, each,
  File, Content, Folder, snakify,
} from '@voxgig/sdkgen'

import { canonToType, memberNames, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { rustVarName } from './utility_rust'

import { LANG, rustTypeName } from './Language_rust'


// A field takes its name's words in snake case; one written so already stays.
function rustField(name: string): string {
  return rustVarName(/^_*[a-z][a-z0-9_]*$/.test(name) ? name : snakify(name.replace(/\W/g, '_')) || 'f')
}


// One rust struct field line. `optional` -> Option<T>, and the name on the
// wire where the field's is another.
function fieldLine(field: string, it: any): string {
  const rt = canonToType(it.type, LANG)
  const typ = it.optional ? `Option<${rt}>` : rt
  const sent = it.name === field ? '' : '  // ' + JSON.stringify(it.name)
  return `    pub ${field}: ${typ},${sent}\n`
}


function emitStruct(comment: string, typeName: string, items: any[]): void {
  Content(`${comment}
#[derive(Debug, Clone)]
pub struct ${typeName} {
`)
  const named = items.filter((it: any) => null != it?.name)
  memberNames(named.map((it: any) => it.name), rustField)
    .forEach((field, i) => Content(fieldLine(field, named[i])))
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

  Folder({ name: 'entity' }, () => {

    File({ name: 'types.' + target.ext }, () => {

      Content(`// Typed models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types are mapped
// from the canonical type sentinels. Do not edit by hand.
//
// These are DOCUMENTARY: the SDK runtime is dynamic (ops take/return the
// \`Value\` enum), so nothing consumes these structs yet — they mirror the
// entity/op shapes for reference and IDE support.
#![allow(dead_code, non_snake_case, unused_imports)]

use crate::utility::voxgigstruct::Value;

`)

      entityList.forEach((ent: any) => {
        const Name = ent.Name
        const TypeName = rustTypeName(ent, entityCollection(model))
        const fields = (ent.fields ? each(ent.fields) : [])
          .filter((f: any) => f.a !== false)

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


export {
  EntityTypes,
}
