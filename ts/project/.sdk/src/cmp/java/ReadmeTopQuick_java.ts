
import { cmp, Content, canonKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { javaVarName, javaPackage, javaListMatch, javaLit, quickClient, quickOptions } from './utility_java'

import { javaMapItems, javaMapOf } from './Language_java'


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  const options = quickOptions(model, showKey, showSecret)

  const shown = null == exampleEntity ? [] :
    ['list', 'load'].filter((op: string) => entityOps(exampleEntity).includes(op))
  const imports = [
    ...(shown.includes('list') ? ['java.util.List'] : []),
    ...(0 < options.length || shown.includes('load') ? ['java.util.Map'] : []),
    `${javaPackage(model)}.core.${SDK}`,
    ...(0 < shown.length ? [`${javaPackage(model)}.core.SdkEntity`] : []),
  ]

  Content(`\`\`\`java
${imports.map((i: string) => 'import ' + i + ';').join('\n')}

`)

  Content(`${quickClient(model, options)}
`)

  if (exampleEntity) {
    const eVar = javaVarName(exampleEntity.name)
    const accessor = javaVarName(exampleEntity.name)
    const eNameLower = nom(exampleEntity, 'Name').toLowerCase()
    const opnames = entityOps(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(nom(exampleEntity, 'Name'))} (a list of entities, one per record; raises on error)
List<?> ${eVar}List = (List<?>) client.${accessor}(null).list(${javaListMatch(exampleEntity)}, null);
for (Object ${eVar}Item : ${eVar}List) {
    System.out.println(((SdkEntity) ${eVar}Item).data());
}
`)
    }

    if (opnames.includes('load')) {
      const loadItems = javaMapItems(matchExampleItems(exampleEntity, 'load', idF))
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? javaMapOf(loadItems.map((it: any) =>
          `${JSON.stringify(it.name)}, ${javaLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`))
        : 'null'
      Content(`
// Load a specific ${eNameLower} (returns the entity, raises on error)
SdkEntity ${eVar} = (SdkEntity) client.${accessor}(null).load(${loadArg}, null);
System.out.println(${eVar}.data());
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
