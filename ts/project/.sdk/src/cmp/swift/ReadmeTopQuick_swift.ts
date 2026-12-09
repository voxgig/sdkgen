
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { swiftVarName, swiftListMatch, swiftString } from './utility_swift'


// A type-correct Swift `Value` literal for a param: numeric/boolean/array/
// object params render a typed literal; strings render the quoted placeholder.
// The SDK's loose object model means every value is a `Value` inside a `VMap`.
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

  const SDK = model.const.Name + 'SDK'
  const MODULE = model.const.Name + 'Sdk'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  // ProcessInfo, which reads the credential, is Foundation's.
  Content(`\`\`\`swift
import ${MODULE}
${showKey ? 'import Foundation\n' : ''}
`)

  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorLines = [
    ...(showKey ? [`options.entries["apikey"] = .string(\n    ProcessInfo.processInfo.environment["${envName(model)}_APIKEY"] ?? "")`] : []),
    ...(showSecret ? [`options.entries["secret"] = .string(\n    ProcessInfo.processInfo.environment["${envName(model)}_SECRET"] ?? "")`] : []),
    ...(0 === svars.length ? [] : ['let server = VMap()',
      ...svars.map((v: any) => `server.entries["${v.name}"] = .string("<${v.name}>")`),
      'options.entries["server"] = .map(server)']),
  ]
  const ctor = 0 === ctorLines.length
    ? `let client = ${SDK}()`
    : ['let options = VMap()', ...ctorLines, `let client = ${SDK}(options)`].join('\n')

  Content(`${ctor}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = swiftVarName(exampleEntity.name)
    const eNameLower = eName.toLowerCase()
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes an empty match.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (a Value list of entities, one per record; throws on error)
let ${eVar}List = try client.${eName}().list(${swiftListMatch(exampleEntity)}, nil)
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
let ${eVar} = try client.${eName}().load(${loadArg}, nil)
if let ${eVar}Entity = ${eVar}.asNative as? Entity {
    print(${eVar}Entity.data())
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
