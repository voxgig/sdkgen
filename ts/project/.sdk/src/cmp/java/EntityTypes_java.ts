


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, memberNames, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { javaPackage } from './utility_java'

import { LANG, javaComponent } from './Language_java'


function javaIdent(name: string): boolean {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name)
}


// A record's canonical constructor takes the instance and each component, and
// the JVM caps a method's parameter slots at 255.
const RECORD_MAX_COMPONENTS = 254


function usableItems(typeName: string, items: any[], log?: any): any[] {
  const usable = items.filter((it: any) => {
    if (!it || null == it.name) {
      return false
    }
    if (!javaIdent(it.name) && log && log.warn) {
      log.warn({
        point: 'entity-types-skip-field', typeName, field: it.name,
        note: `java: field "${it.name}" of ${typeName} has no legal Java ` +
          `identifier form; omitted from the typed model (still reachable ` +
          `via the runtime map)`,
      })
    }
    return javaIdent(it.name)
  })
  const components = memberNames(usable.map((it: any) => it.name), javaComponent)
  return usable.map((it: any, i: number) => ({ ...it, component: components[i] }))
}


function pastParameterLimit(usable: any[]): boolean {
  return RECORD_MAX_COMPONENTS < usable.length
}


// The names left out below, which the wire still carries as they are written,
// and the ones a component has another form of.
function otherNames(items: any[], usable: any[]): string {
  const names = items.filter((it: any) => null != it?.name && !javaIdent(it.name))
    .map((it: any) => JSON.stringify(it.name) + (false === it.optional ? ' (required)' : ''))
  const forms = usable.filter((it: any) => it.name !== it.component)
    .map((it: any) => `${it.component} is ${JSON.stringify(it.name)}`)
  return (0 === names.length ? '' :
    `  // Also holds these, whose names are not identifiers: ${names.join(', ')}.\n`) +
    (0 === forms.length ? '' : `  // On the wire, ${forms.join(', ')}.\n`)
}


function emitRecord(typeName: string, items: any[], log?: any): void {
  const usable = usableItems(typeName, items, log)
  Content(otherNames(items, usable))

  if (0 === usable.length) {
    Content(`  public record ${typeName}() {}

`)
    return
  }

  if (pastParameterLimit(usable)) {
    const fields = usable
      .map((it: any) => `    public ${canonToType(it.type, LANG)} ${it.component};\n`)
      .join('')
    Content(`  // More components than a record holds: its constructor would take more
  // parameters than a JVM method can.
  public static final class ${typeName} {
${fields}  }

`)
    return
  }

  const params = usable
    .map((it: any) => `${canonToType(it.type, LANG)} ${it.component}`)
    .join(', ')
  Content(`  public record ${typeName}(${params}) {}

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
  // `Name = undefined` below. Parity with the go/py/csharp emitter's fix.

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


// The types the module declares as a class of members, not a record.
function plainClassTypes(model: any): string[] {
  return declaredTypes(model)
    .filter((type) => pastParameterLimit(usableItems(type.name, type.items)))
    .map((type) => type.name)
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$
  const target = props.target || {}
  const ext = target.ext || 'java'

  const javapackage = props.javapackage || javaPackage(model)

  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  const types = declaredTypes(model)

  warnEntityTypeCollisions(entity, log, LANG)

  File({ name: model.const.Name + 'Types.' + ext }, () => {

    Content(`package ${javapackage}.core;

// Typed reference models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types come from the
// canonical type sentinels (source of truth: @voxgig/apidef VALID_CANON). Do
// not edit by hand.
//
// These records are documentation/DX reference shapes ONLY. The SDK ops take
// and return the loose object model (Map<String, Object> / Object) at runtime,
// so these types are not wired into the op signatures — use them to describe a
// payload before converting it to a map. Every component is a boxed (nullable)
// type, so an optional (req:false) key needs no distinct rendering.

import java.util.List;
import java.util.Map;

public final class ${model.const.Name}Types {

  private ${model.const.Name}Types() {}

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
