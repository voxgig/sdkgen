


import {
  cmp, each, names,
  File, Content,
  canonToType, memberNames, opTypeName, opTypeShape, warnEntityTypeCollisions,
  deriveEntityNames,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { CPP_RESERVED, ownNames } from './utility_cpp'

import { LANG } from './Language_cpp'


function cppIdent(name: string): boolean {
  return /^[A-Za-z_][A-Za-z0-9_]*$/.test(name)
}


// A keyword takes a trailing underscore, as cppVarName gives it.
function cppMember(name: string): string {
  return CPP_RESERVED.has(name) ? name + '_' : name
}


// The names left out below, which the wire still carries as they are written.
function otherNames(items: any[]): string {
  const names = items.filter((it: any) => null != it?.name && !cppIdent(it.name))
    .map((it: any) => JSON.stringify(it.name) + (false === it.optional ? ' (required)' : ''))
  return 0 === names.length ? '' :
    `// Also holds these, whose names are not identifiers: ${names.join(', ')}.\n`
}


function emitStruct(typeName: string, items: any[], log?: any): void {
  const usable = items.filter((it: any) => null != it?.name && cppIdent(it.name))
  const members = memberNames(usable.map((it: any) => it.name), cppMember)

  items.forEach((it: any) => {
    if (it && null != it.name && !cppIdent(it.name) && log && log.warn) {
      log.warn({
        point: 'entity-types-skip-field', typeName, field: it.name,
        note: `cpp: field "${it.name}" of ${typeName} has no legal C++ ` +
          `identifier form; omitted from the typed model (still reachable ` +
          `via the runtime Value map)`,
      })
    }
  })

  Content(otherNames(items))

  if (0 === usable.length) {
    Content(`struct ${typeName} {};

`)
    return
  }

  Content(`struct ${typeName} {
`)
  usable.forEach((it: any, i: number) => {
    const by = null == it.requiredBy ? '' : '; required by ' + it.requiredBy.join(', ')
    const notes = [it.optional ? 'optional' + by : '',
      it.name === members[i] ? '' : JSON.stringify(it.name)].filter((note) => '' !== note).join('; ')
    Content(`  ${canonToType(it.type, LANG)} ${members[i]};${'' === notes ? '' : '  // ' + notes}
`)
  })
  Content(`};

`)
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$
  const target = props.target || {}
  const ext = target.ext || 'hpp'

  // only_active:false — a Root scaffolded before create-sdkgen filtered on
  // `active` still generates entity code for inactive entities, and a project
  // keeps its Root until it re-scaffolds; that code needs these typed names.
  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  // Filter on `name` (always present), not `active`.
  const entityList = deriveEntityNames(entity)

  warnEntityTypeCollisions(entity, log, LANG)

  const guard = 'SDK_' + model.const.Name.toUpperCase().replace(/[^A-Z0-9]/g, '_') + '_TYPES_HPP'
  const own = { replace: ownNames(model) }

  File({ name: model.const.Name.toLowerCase() + '_types.' + ext }, () => {

    Content(`// Typed reference models for the ${model.const.Name} SDK (C++).
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params. The C++ SDK runtime is Value-based, so these structs are
// DOCUMENTATION / convenience types only — the SDK neither includes nor
// requires this header. Array fields surface as std::vector<Value>, object
// fields as std::map<std::string, Value>, and any/null fields as sdk::Value.
// Optional (req:false) members are flagged with a trailing "// optional"
// comment. Do not edit by hand.

#ifndef ${guard}
#define ${guard}

#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "core/types.hpp"
`)

    Content(own, `
namespace sdk {
namespace types {

`)

    entityList.forEach((ent: any) => {
      const Name = ent.Name
      const fields = (ent.fields ? each(ent.fields) : [])
        .filter((f: any) => f.a !== false)

      emitStruct(Name, fields.map((f: any) => ({
        name: f.n, type: f.t, optional: false === f.r,
      })), log)

      const ops = ent.op || {}
      ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
        if (null == ops[opname]) {
          return
        }
        const typeName = opTypeName(Name, opname)
        const { items } = opTypeShape(ent, opname)
        emitStruct(typeName, items, log)
      })
    })

    Content(own, `} // namespace types
} // namespace sdk
`)

    Content(`
#endif // ${guard}
`)
  })
})


export {
  EntityTypes,
}
