
import { cmp, Content, envName, canonKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { scalaVarName, scalaPackage, scalaListMatch, scalaLit } from './utility_scala'

import { javaMapItems, javaMapOf } from './Language_scala'


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  const shown = null != exampleEntity &&
    ['list', 'load'].some((op: string) => entityOps(exampleEntity).includes(op))

  Content(`\`\`\`scala
import ${scalaPackage(model)}.core.${SDK}
${shown ? `import ${scalaPackage(model)}.core.SdkEntity\n` : ''}
`)

  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorLines = [
    ...(showKey ? [`options.put("apikey", System.getenv("${envName(model)}_APIKEY"))`] : []),
    ...(showSecret ? [`options.put("secret", System.getenv("${envName(model)}_SECRET"))`] : []),
    ...(0 === svars.length ? [] : ['val server = new java.util.LinkedHashMap[String, Object]()',
      ...svars.map((v: any) => `server.put("${v.name}", "<${v.name}>")`), 'options.put("server", server)']),
  ]
  const ctor = 0 === ctorLines.length
    ? `val client = new ${SDK}()`
    : ['val options = new java.util.LinkedHashMap[String, Object]()', ...ctorLines,
      `val client = new ${SDK}(options)`].join('\n')

  Content(`${ctor}

`)

  if (exampleEntity) {
    const eVar = scalaVarName(exampleEntity.name)
    const accessor = scalaVarName(exampleEntity.name)
    const eNameLower = nom(exampleEntity, 'Name').toLowerCase()
    const opnames = entityOps(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(nom(exampleEntity, 'Name'))} (a list of entities, one per record; raises on error)
val ${eVar}List = client.${accessor}(null).list(${scalaListMatch(exampleEntity)}, null).asInstanceOf[java.util.List[SdkEntity]]
${eVar}List.forEach(${eVar}Item => println(${eVar}Item.data()))
`)
    }

    if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params like
      // page_id) — the same shape the runtime resolves path params from, so
      // the example always works.
      const loadItems = javaMapItems(matchExampleItems(exampleEntity, 'load', idF))
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? javaMapOf(loadItems.map((it: any) =>
          `${JSON.stringify(it.name)}, ${scalaLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`), 'java.util.')
        : 'null'
      Content(`
// Load a specific ${eNameLower} (returns the entity, raises on error)
val ${eVar} = client.${accessor}(null).load(${loadArg}, null).asInstanceOf[SdkEntity]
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
