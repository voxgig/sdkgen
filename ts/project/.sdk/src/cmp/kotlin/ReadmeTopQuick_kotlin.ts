
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { kotlinVarName, kotlinPackage, kotlinListMatch, kotlinString } from './utility_kotlin'


// A type-correct Kotlin literal for a param: numeric/boolean/array/object
// params render a typed literal; strings render the quoted placeholder. The
// SDK's loose object model means all values live in MutableMap<String, Any?>.
function kotlinLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k) return '1L'
  if ('NUMBER' === k) return '1.0'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return 'listOf<Any?>()'
  if ('OBJECT' === k) return 'mapOf<String, Any?>()'
  return kotlinString(placeholder)
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  const shown = null != exampleEntity &&
    ['list', 'load'].some((op: string) => entityOps(exampleEntity).includes(op))

  Content(`\`\`\`kotlin
import ${kotlinPackage(model)}.core.${SDK}
${shown ? `import ${kotlinPackage(model)}.core.SdkEntity\n` : ''}
`)

  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`"apikey" to System.getenv("${envName(model)}_APIKEY"),`] : []),
    ...(showSecret ? [`"secret" to System.getenv("${envName(model)}_SECRET"),`] : []),
    ...(0 === svars.length ? [] : [`"server" to mutableMapOf<String, Any?>(` +
      svars.map((v: any) => `"${v.name}" to "<${v.name}>"`).join(', ') + `),`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `${SDK}()`
    : `${SDK}(mutableMapOf<String, Any?>(${ctorFields.map((f: string) => '\n    ' + f).join('')}\n))`

  Content(`val client = ${ctor}

`)

  if (exampleEntity) {
    const eVar = kotlinVarName(exampleEntity.name)
    const accessor = kotlinVarName(exampleEntity.name)
    const eNameLower = nom(exampleEntity, 'Name').toLowerCase()
    const opnames = entityOps(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(nom(exampleEntity, 'Name'))} (a list of entities, one per record; raises on error)
val ${eVar}List = client.${accessor}(null).list(${kotlinListMatch(exampleEntity)}, null) as List<*>
for (${eVar}Item in ${eVar}List) {
    println((${eVar}Item as SdkEntity).data())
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
        ? `mutableMapOf<String, Any?>(${loadItems.map((it: any) =>
          `${kotlinString(it.name)} to ${kotlinLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')})`
        : 'null'
      Content(`
// Load a specific ${eNameLower} (returns the entity, raises on error)
val ${eVar} = client.${accessor}(null).load(${loadArg}, null) as SdkEntity
println(${eVar}.data())
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
