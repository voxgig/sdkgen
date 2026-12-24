
import { cmp, Content, canonKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, exampleParts } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { javaVarName, javaPackage, javaListMatch, javaLit, quickClient, quickOptions } from './utility_java'

import { LANG, javaMapItems, javaMapOf } from './Language_java'


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  const options = quickOptions(model, showKey, showSecret)

  const primary = entityPrimaryOp(exampleEntity)
  const written = null == primary || 'list' === primary || 'load' === primary ? null : {
    op: primary,
    ...exampleParts(LANG, { model, ent: exampleEntity, op: primary, idF: entityIdField(exampleEntity) }),
  }

  const shown = null == exampleEntity ? [] :
    ['list', 'load'].filter((op: string) => entityOps(exampleEntity).includes(op))
  const imports = [
    ...(shown.includes('list') || written?.arg.includes('List.of(') ? ['java.util.List'] : []),
    ...(0 < options.length || shown.includes('load') || written?.arg.startsWith('Map.') ? ['java.util.Map'] : []),
    `${javaPackage(model)}.core.${SDK}`,
    ...(null == primary ? [] : [`${javaPackage(model)}.core.SdkEntity`]),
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

    if (null != written) {
      const { op, v, factory, arg } = written
      Content(`// ${entityOpPhrase(op, eNameLower)} (returns the entity, raises on error)
SdkEntity ${v} = (SdkEntity) ${factory}.${op}(${arg}, null);
System.out.println(${v}.data());
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
