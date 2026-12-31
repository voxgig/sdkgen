


import {
  cmp, each, names,
  File, Content, Folder,
} from '@voxgig/sdkgen'

import {
  canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions, deriveEntityNames, entityCollection,
  omittedMembers,
} from '@voxgig/sdkgen'
import type { OmittedMembers } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG, phpTypeName } from './Language_php'
import { phpNamespace } from './utility_php'


function validName(name: string): boolean {
  return /^[A-Za-z_\x80-\xff][A-Za-z0-9_\x80-\xff]*$/.test(name)
}


// The names left out below, which the wire still carries as they are written.
function otherNames(typeName: string, items: any[], omitted: OmittedMembers): string {
  const other = items.filter((it: any) => null != it?.name && !validName(it.name))
  other.forEach((it: any) => omitted.skip(typeName, it.name))
  const names = other
    .map((it: any) => JSON.stringify(it.name) + (false === it.optional ? ' (required)' : ''))
  return 0 === names.length ? '' :
    `// Also holds these, whose names are not identifiers: ${names.join(', ')}.\n`
}


function propLine(name: string, sentinel: unknown, optional: boolean): string {
  const type = canonToType(sentinel, LANG)
  if ('mixed' === type || 'null' === type) {
    return optional
      ? `    public mixed $${name} = null;\n`
      : `    public mixed $${name};\n`
  }
  return optional
    ? `    public ?${type} $${name} = null;\n`
    : `    public ${type} $${name};\n`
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
  const omitted = omittedMembers(log, LANG.name, 'their names are no PHP property names')

  Folder({ name: 'types' }, () => {

    File({ name: model.const.Name + 'Types.' + LANG.name }, () => {

      Content(`<?php
declare(strict_types=1);

// Typed models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types come from the
// canonical type sentinels via @voxgig/sdkgen canonToType (source of truth:
// @voxgig/apidef VALID_CANON). Do not edit by hand.
//
// These are documentation-grade value objects (PHP 8 typed properties),
// registered on the composer classmap autoload. The SDK boundary exchanges
// assoc-arrays; these classes name the shapes for tooling and typed callers.
// An operation takes an object of one too, and leaves out its null members.

namespace ${phpNamespace(model)};

`)

      entityList.forEach((ent: any) => {
        const Name = ent.Name
        const fields = (ent.fields ? each(ent.fields) : [])
          .filter((f: any) => f.a !== false)
          .map((f: any) => ({ name: f.n, type: f.t, optional: false === f.r }))

        const TypeName = phpTypeName(ent, entityCollection(model))

        Content(otherNames(TypeName, fields, omitted) + `/** ${Name} entity data model. */
class ${TypeName}
{
`)
        fields.filter((f: any) => validName(f.name)).forEach((f: any) => {
          Content(propLine(f.name, f.type, f.optional))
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

          Content(otherNames(typeName, items, omitted) + `/** Request payload for ${Name}#${opname}. */
class ${typeName}
{
`)
          items.forEach((it: any) => {
            if (validName(it.name)) {
              Content(propLine(it.name, it.type, it.optional))
            }
          })
          Content(`}

`)
        })
      })
    })
  })

  omitted.report()
})


export {
  EntityTypes,
}
