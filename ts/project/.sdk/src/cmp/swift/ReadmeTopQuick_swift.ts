
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, exampleParts } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { swiftVarName, swiftListMatch, swiftString, quickClient, quickOptions } from './utility_swift'

import { LANG, swiftAccessor } from './Language_swift'


// A type-correct Swift `Value` literal for a param: a typed literal for a
// number, boolean, array or object, else the quoted placeholder.
function swiftLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return '.null'
  if ('INTEGER' === k) return '.int(1)'
  if ('NUMBER' === k) return '.double(1.0)'
  if ('BOOLEAN' === k) return '.bool(true)'
  if ('ARRAY' === k) return '.list([])'
  if ('OBJECT' === k) return '.map(VMap())'
  return `.string(${swiftString(placeholder)})`
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const MODULE = model.const.Name + 'Sdk'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  // ProcessInfo, which reads the credential, is Foundation's.
  Content(`\`\`\`swift
import ${MODULE}
${showKey ? 'import Foundation\n' : ''}
`)

  const ctor = quickClient(model, quickOptions(model, target, showKey, showSecret))

  Content(`${ctor}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = swiftVarName(exampleEntity.name)
    const eNameLower = eName.toLowerCase()
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes an empty match.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (a Value list of entities, one per record; throws on error)
let ${eVar}List = try client.${swiftAccessor(eName)}().list(${swiftListMatch(exampleEntity)}, nil)
for ${eVar}Item in ${eVar}List.asList?.items ?? [] {
    if let ${eVar}Entity = ${eVar}Item.asNative as? Entity {
        print(${eVar}Entity.data())
    }
}
`)
    }

    if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params like
      // page_id) — the same shape the runtime resolves path params from, so
      // the example always works.
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `VMap([${loadItems.map((it: any) =>
          `(${swiftString(it.name)}, ${swiftLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)})`).join(', ')}])`
        : 'nil'
      Content(`
// Load a specific ${eNameLower} (returns the entity, throws on error)
let ${eVar} = try client.${swiftAccessor(eName)}().load(${loadArg}, nil)
if let ${eVar}Entity = ${eVar}.asNative as? Entity {
    print(${eVar}Entity.data())
}
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const { v, factory, arg } = exampleParts(LANG, { model, ent: exampleEntity, op: primary, idF })
      Content(`// ${entityOpPhrase(primary, eNameLower)} (returns the entity, throws on error)
let ${v} = try ${factory}.${primary}(${arg}, nil)
if let ${v}Entity = ${v}.asNative as? Entity {
    print(${v}Entity.data())
}
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
