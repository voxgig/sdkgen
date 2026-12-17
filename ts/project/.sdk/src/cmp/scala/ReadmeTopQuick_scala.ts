
import { cmp, Content, canonKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { scalaVarName, scalaPackage, scalaListMatch, scalaLit, quickClient, quickOptions } from './utility_scala'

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

  const ctor = quickClient(model, quickOptions(model, showKey, showSecret))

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
