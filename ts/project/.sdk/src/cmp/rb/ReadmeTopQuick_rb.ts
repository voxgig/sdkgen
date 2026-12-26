
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, safeVarName, exampleVarName, matchExampleItems, litString, entityOps, fact, entityListVar, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, primaryOpCall } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { quickClient, rbListArgs } from './utility_rb'

import { LANG } from './Language_rb'


// A type-correct, executable Ruby literal for a param: numeric/boolean/
// array/hash params render a typed literal; strings render the quoted
// placeholder (the doc test EXECUTES this block, so a comment placeholder
// would break it).
function rbLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return litString(LANG, placeholder)
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret)

  Content(`\`\`\`ruby
require_relative "${model.const.Name}_sdk"

client = ${ctor}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    // Sanitise the local variable name — an entity whose lowercased name is a
    // Ruby keyword (e.g. `self`) would otherwise emit uncompilable code.
    const eVar = exampleVarName(eName.toLowerCase(), LANG)
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`# List all ${entityItemsPhrase(eName)} (an Array of entities, one per record; raises on error)
${entityListVar(eVar, LANG)} = client.${eName}.list${rbListArgs(exampleEntity)}
${entityListVar(eVar, LANG)}.each { |item| puts item.data_get }
`)
    }

    if (opnames.includes('load')) {
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `{ ${loadItems.map((it: any) =>
          `${litString(LANG, it.name)} => ${rbLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')} }`
        : ''
      Content(`
# Load a specific ${eName.toLowerCase()} (returns the entity; data_get reads its record; raises on error)
${eVar} = client.${eName}.load(${loadArg})
puts ${eVar}.data_get
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const call = primaryOpCall(LANG, eName, eVar, primary, idF, exampleEntity)
      Content(`# ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity; data_get reads its record; raises on error)
${call.resultVar} = ${call.expr}
puts ${call.resultVar}.data_get
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
