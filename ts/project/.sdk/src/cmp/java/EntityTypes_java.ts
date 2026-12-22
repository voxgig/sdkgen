


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { javaPackage } from './utility_java'

import { LANG } from './Language_java'


// Java keywords and reserved literals, which a record component takes with a
// trailing underscore: Java has no escaped form.
const JAVA_KEYWORDS = new Set<string>([
  'abstract', 'assert', 'boolean', 'break', 'byte', 'case', 'catch', 'char',
  'class', 'const', 'continue', 'default', 'do', 'double', 'else', 'enum',
  'extends', 'final', 'finally', 'float', 'for', 'goto', 'if', 'implements',
  'import', 'instanceof', 'int', 'interface', 'long', 'native', 'new',
  'package', 'private', 'protected', 'public', 'return', 'short', 'static',
  'strictfp', 'super', 'switch', 'synchronized', 'this', 'throw', 'throws',
  'transient', 'try', 'void', 'volatile', 'while',
  'true', 'false', 'null', 'var', 'record', 'yield',
])


function javaIdent(name: string): boolean {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name)
}


// javac refuses a record component named after a method of Object that takes
// no parameter, as its accessor would.
const OBJECT_METHODS = new Set<string>([
  'clone', 'finalize', 'getClass', 'hashCode', 'notify', 'notifyAll', 'toString', 'wait',
])


function javaComponent(name: string): string {
  return JAVA_KEYWORDS.has(name) || OBJECT_METHODS.has(name) ? name + '_' : name
}


// A record's canonical constructor takes the instance and each component, and
// the JVM caps a method's parameter slots at 255.
const RECORD_MAX_COMPONENTS = 254


function usableItems(typeName: string, items: any[], log?: any): any[] {
  const seen = new Set<string>()
  return items.filter((it: any) => {
    if (!it || null == it.name) {
      return false
    }
    if (!javaIdent(it.name)) {
      if (log && log.warn) {
        log.warn({
          point: 'entity-types-skip-field', typeName, field: it.name,
          note: `java: field "${it.name}" of ${typeName} has no legal Java ` +
            `identifier form; omitted from the typed model (still reachable ` +
            `via the runtime map)`,
        })
      }
      return false
    }
    if (seen.has(javaComponent(it.name))) {
      return false
    }
    seen.add(javaComponent(it.name))
    return true
  })
}


function pastParameterLimit(usable: any[]): boolean {
  return RECORD_MAX_COMPONENTS < usable.length
}


function emitRecord(typeName: string, items: any[], log?: any): void {
  const usable = usableItems(typeName, items, log)

  if (0 === usable.length) {
    Content(`  public record ${typeName}() {}

`)
    return
  }

  if (pastParameterLimit(usable)) {
    const fields = usable
      .map((it: any) => `    public ${canonToType(it.type, LANG)} ${javaComponent(it.name)};\n`)
      .join('')
    Content(`  // More components than a record holds: its constructor would take more
  // parameters than a JVM method can.
  public static final class ${typeName} {
${fields}  }

`)
    return
  }

  const params = usable
    .map((it: any) => `${canonToType(it.type, LANG)} ${javaComponent(it.name)}`)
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
