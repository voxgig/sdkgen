

import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { kotlinPackage } from './utility_kotlin'

import { LANG } from './Language_kotlin'


// Kotlin hard keywords, which a property takes backquoted.
const KOTLIN_KEYWORDS = new Set<string>([
  'as', 'break', 'class', 'continue', 'do', 'else', 'false', 'for', 'fun',
  'if', 'in', 'interface', 'is', 'null', 'object', 'package', 'return',
  'super', 'this', 'throw', 'true', 'try', 'typealias', 'typeof', 'val',
  'var', 'when', 'while',
])


function kotlinIdent(name: string): boolean {
  return /^[A-Za-z_][A-Za-z0-9_]*$/.test(name)
}


function kotlinProp(name: string): string {
  return KOTLIN_KEYWORDS.has(name) ? '`' + name + '`' : name
}


// A data class's copy$default takes the instance, each field, an int mask for
// every 32 of them and a marker, and the JVM caps a method's parameter slots at
// 255. Past that kotlinc still compiles the class, and the JVM refuses to load it.
const DATA_CLASS_MAX_FIELDS = 245


function usableItems(typeName: string, items: any[], log?: any): any[] {
  const seen = new Set<string>()
  return items.filter((it: any) => {
    if (!it || null == it.name) {
      return false
    }
    if (!kotlinIdent(it.name)) {
      if (log && log.warn) {
        log.warn({
          point: 'entity-types-skip-field', typeName, field: it.name,
          note: `kotlin: field "${it.name}" of ${typeName} has no legal ` +
            `Kotlin identifier form; omitted from the typed model (still ` +
            `reachable via the runtime map)`,
        })
      }
      return false
    }
    if (seen.has(it.name)) {
      return false
    }
    seen.add(it.name)
    return true
  })
}


function pastParameterLimit(usable: any[]): boolean {
  return DATA_CLASS_MAX_FIELDS < usable.length
}


// The names left out below, which the wire still carries as they are written.
function otherNames(items: any[]): string {
  const names = items.filter((it: any) => null != it?.name && !kotlinIdent(it.name))
    .map((it: any) => JSON.stringify(it.name) + (false === it.optional ? ' (required)' : ''))
  return 0 === names.length ? '' :
    `  // Also holds these, whose names are not identifiers: ${names.join(', ')}.\n`
}


function emitRecord(typeName: string, items: any[], log?: any): void {
  const usable = usableItems(typeName, items, log)
  Content(otherNames(items))

  if (0 === usable.length) {
    Content(`  class ${typeName}

`)
    return
  }

  if (pastParameterLimit(usable)) {
    const props = usable
      .map((it: any) => `    var ${kotlinProp(it.name)}: ${canonToType(it.type, LANG)} = null\n`)
      .join('')
    Content(`  // More fields than a data class holds: its copy method would take more
  // parameters than a JVM method can.
  class ${typeName} {
${props}  }

`)
    return
  }

  const params = usable
    .map((it: any) => `val ${kotlinProp(it.name)}: ${canonToType(it.type, LANG)}`)
    .join(', ')
  Content(`  data class ${typeName}(${params})

`)
}


function declaredTypes(model: any): { name: string, items: any[] }[] {
  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  // Every entity, active or not: a Root scaffolded before create-sdkgen
  // filtered on `active` still generates class files for inactive entities,
  // and a project keeps its Root until it re-scaffolds. Filter on `name`
  // (always present), not `active`.
  const entityList = deriveEntityNames(entity)
  // Derive the PascalCase Name up-front — it is set LAZILY by names(), so an
  // entity not yet named (e.g. a fieldless placeholder) would otherwise read
  // `Name = undefined` below. Parity with the go/py/csharp/java emitter's fix.

  const types: { name: string, items: any[] }[] = []
  entityList.forEach((ent: any) => {
    const Name = ent.Name
    const fields = (ent.fields ? each(ent.fields) : [])
      .filter((f: any) => f.a !== false)

    types.push({ name: Name, items: fields.map((f: any) => ({ name: f.n, type: f.t })) })

    const ops = ent.op || {}
    ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
      if (null == ops[opname]) {
        return
      }

      types.push({ name: opTypeName(Name, opname), items: opTypeShape(ent, opname).items })
    })
  })
  return types
}


// The types the module declares as a class of members, not a data class.
function plainClassTypes(model: any): string[] {
  return declaredTypes(model)
    .filter((type) => pastParameterLimit(usableItems(type.name, type.items)))
    .map((type) => type.name)
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$
  const target = props.target || {}
  const ext = target.ext || 'kt'

  const kotlinpackage = props.kotlinpackage || kotlinPackage(model)

  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  const types = declaredTypes(model)

  warnEntityTypeCollisions(entity, log, LANG)

  File({ name: model.const.Name + 'Types.' + ext }, () => {

    Content(`package ${kotlinpackage}.core

// Typed reference models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types come from the
// canonical type sentinels (source of truth: @voxgig/apidef VALID_CANON). Do
// not edit by hand.
//
// These types are documentation/DX reference shapes ONLY. The SDK ops take and
// return the loose object model (MutableMap<String, Any?> / Any?) at runtime,
// so these types are not wired into the op signatures — use them to describe a
// payload before converting it to a map. Every component is a nullable type, so
// an optional (req:false) key needs no distinct rendering.

@Suppress("unused")
object ${model.const.Name}Types {

`)

    types.forEach((type) => emitRecord(type.name, type.items, log))

    Content(`}
`)
  })
})


export {
  EntityTypes,
  plainClassTypes,
}
