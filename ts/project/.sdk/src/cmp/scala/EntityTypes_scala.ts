


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { scalaPackage } from './utility_scala'

import { LANG } from './Language_scala'


// A case class's constructor takes the instance and each field, and the JVM
// caps a method's parameter slots at 255.
const CASE_CLASS_MAX_FIELDS = 254


// Scala reserved words, which a case-class parameter takes backquoted.
const SCALA_KEYWORDS = new Set<string>([
  'abstract', 'case', 'catch', 'class', 'def', 'do', 'else', 'enum', 'export',
  'extends', 'false', 'final', 'finally', 'for', 'forSome', 'given', 'if',
  'implicit', 'import', 'lazy', 'match', 'new', 'null', 'object', 'override',
  'package', 'private', 'protected', 'return', 'sealed', 'super', 'then',
  'this', 'throw', 'trait', 'true', 'try', 'type', 'val', 'var', 'while',
  'with', 'yield',
])


// A bare `_` is the wildcard, backquoted or not.
function scalaIdent(name: string): boolean {
  return /^[A-Za-z_][A-Za-z0-9_]*$/.test(name) && '_' !== name
}


// scalac refuses a field that would override one of these members of Any,
// AnyRef or Product, backquoted or not.
const INHERITED_MEMBERS = new Set<string>([
  'clone', 'finalize', 'hashCode', 'notify', 'notifyAll', 'toString', 'wait',
  'productArity', 'productElementNames', 'productIterator', 'productPrefix',
])


function scalaName(name: string): string {
  return INHERITED_MEMBERS.has(name) ? name + '_' : name
}


// A name ending in `_` lexes with the colon after it as one identifier.
function scalaParam(name: string): string {
  const field = scalaName(name)
  return SCALA_KEYWORDS.has(field) || field.endsWith('_') ? '`' + field + '`' : field
}


function usableItems(typeName: string, items: any[], log?: any): any[] {
  const seen = new Set<string>()
  return items.filter((it: any) => {
    if (!it || null == it.name) {
      return false
    }
    if (!scalaIdent(it.name)) {
      if (log && log.warn) {
        log.warn({
          point: 'entity-types-skip-field', typeName, field: it.name,
          note: `scala: field "${it.name}" of ${typeName} has no legal ` +
            `Scala identifier form; omitted from the typed model (still ` +
            `reachable via the runtime map)`,
        })
      }
      return false
    }
    if (seen.has(scalaName(it.name))) {
      return false
    }
    seen.add(scalaName(it.name))
    return true
  })
}


function pastParameterLimit(usable: any[]): boolean {
  return CASE_CLASS_MAX_FIELDS < usable.length
}


function emitCaseClass(typeName: string, items: any[], log?: any): void {
  const usable = usableItems(typeName, items, log)

  if (0 === usable.length) {
    Content(`  final case class ${typeName}()

`)
    return
  }

  if (pastParameterLimit(usable)) {
    const vars = usable
      .map((it: any) => `    var ${scalaParam(it.name)}: ${canonToType(it.type, LANG)} = null\n`)
      .join('')
    Content(`  // More fields than a case class holds: its constructor would take more
  // parameters than a JVM method can.
  final class ${typeName} {
${vars}  }

`)
    return
  }

  const params = usable
    .map((it: any) => `${scalaParam(it.name)}: ${canonToType(it.type, LANG)}`)
    .join(', ')
  Content(`  final case class ${typeName}(${params})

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
  // `Name = undefined` below. Parity with the go/py/java/csharp emitter's fix.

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


// The types the module declares as a class of members, not a case class.
function plainClassTypes(model: any): string[] {
  return declaredTypes(model)
    .filter((type) => pastParameterLimit(usableItems(type.name, type.items)))
    .map((type) => type.name)
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$
  const target = props.target || {}
  const ext = target.ext || 'scala'

  const scalapackage = props.scalapackage || scalaPackage(model)

  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  const types = declaredTypes(model)

  warnEntityTypeCollisions(entity, log, LANG)

  File({ name: model.const.Name + 'Types.' + ext }, () => {

    Content(`package ${scalapackage}.core

// Typed reference models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types come from the
// canonical type sentinels (source of truth: @voxgig/apidef VALID_CANON). Do
// not edit by hand.
//
// These case classes are documentation/DX reference shapes ONLY. The SDK ops
// take and return the loose object model (java.util.Map[String, Object] /
// Object) at runtime, so these types are not wired into the op signatures —
// use them to describe a payload before converting it to a map. Every
// component is a boxed (nullable) type, so an optional (req:false) key needs
// no distinct rendering.

object ${model.const.Name}Types {

`)

    types.forEach((type) => emitCaseClass(type.name, type.items, log))

    Content(`}
`)
  })
})


export {
  EntityTypes,
  plainClassTypes,
}
