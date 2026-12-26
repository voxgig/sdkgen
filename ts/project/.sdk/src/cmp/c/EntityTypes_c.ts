


import {
  cmp, each,
  File, Content, Folder, snakify,
} from '@voxgig/sdkgen'

import { canonToType, memberNames, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cVarName } from './utility_c'

import { LANG, cTypeName } from './Language_c'


// A member takes its name's words in snake case; one written so already stays.
function cMember(name: string): string {
  return cVarName(/^_*[a-z][a-z0-9_]*$/.test(name) ? name : snakify(name.replace(/\W/g, '_')) || 'f')
}


// One C struct member line. `optional` -> a trailing marker (C has no
// Option<T>), and the name on the wire where the member's is another.
function memberLine(member: string, it: any): string {
  const ct = canonToType(it.type, LANG)
  const sep = ct.endsWith('*') ? '' : ' '
  const by = null == it.requiredBy ? '' : '; required by ' + it.requiredBy.join(', ')
  const notes = [it.optional ? 'optional' + by : '', it.name === member ? '' : JSON.stringify(it.name)]
    .filter((note) => '' !== note).join('; ')
  return `  ${ct}${sep}${member};${'' === notes ? '' : '  // ' + notes}\n`
}


function emitStruct(comment: string, typeName: string, items: any[]): void {
  Content(`${comment}
typedef struct {
`)
  const named = items.filter((it: any) => null != it?.name)
  memberNames(named.map((it: any) => it.name), cMember)
    .forEach((member, i) => Content(memberLine(member, named[i])))
  if (0 === named.length) {
    Content(`  char _unused;  // placeholder: no modelled members
`)
  }
  Content(`} ${typeName};

`)
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$

  // only_active:false — a Root scaffolded before create-sdkgen filtered on
  // `active` still generates entity code for inactive entities, and a project
  // keeps its Root until it re-scaffolds; that code needs these typed names.
  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  // Emit for every entity that gets an entity file (filter on `name`, always
  // present; derive `Name` here so the struct set is deterministic — parity
  // with the go/rust emitters' fix).
  const entityList = deriveEntityNames(entity)

  warnEntityTypeCollisions(entity, log, LANG)

  const guard = String(model.const.Name).toUpperCase().replace(/[^A-Z0-9_]/g, '_') + '_ENTITY_TYPES_H'

  Folder({ name: 'entity' }, () => {

    File({ name: 'types.h' }, () => {

      Content(`// Typed models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types are mapped
// from the canonical type sentinels. Do not edit by hand.
//
// These are DOCUMENTARY: the SDK runtime is dynamic (ops take/return
// \`voxgig_value*\`), so nothing consumes these structs yet — they mirror the
// entity/op shapes for reference and IDE support. This header is standalone
// and is not #included by any generated .c.

#ifndef ${guard}
#define ${guard}

#include "sdk.h"

`)

      entityList.forEach((ent: any) => {
        const Name = ent.Name
        const TypeName = cTypeName(ent, entityCollection(model))
        const fields = (ent.fields ? each(ent.fields) : [])
          .filter((f: any) => f.a !== false)

        emitStruct(
          `// ${TypeName} is the typed data model for the ${ent.name} entity.`,
          TypeName,
          fields.map((f: any) => ({ name: f.n, type: f.t, optional: false === f.r }))
        )

        const owned = false !== ent.active
        const ops = ent.op || {}
        ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
          if (null == ops[opname]) {
            return
          }

          const typeName = opTypeName(Name, opname)
          const { items } = opTypeShape(ent, opname)
          const payloadOf = owned ? Name + '.' + opname : 'the ' + opname + ' operation'

          emitStruct(
            `// ${typeName} is the typed request payload for ${payloadOf}.`,
            typeName,
            items
          )
        })
      })

      Content(`#endif // ${guard}
`)
    })
  })
})


export {
  EntityTypes,
}
