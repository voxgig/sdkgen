
import { cmp, Content, envName, canonKey, entityIdField, opRequestShape, javaMapOf, matchExampleItems, javaMapItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { javaVarName, javaPackage, javaListMatch, javaLit } from './utility_java'


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  // Server variables (a templated server URL) are REQUIRED at construction
  // - the SDK throws rather than request a URL with a literal
  // {account_id} in it - so a quickstart that omits them is a quickstart
  // that fails on its first line.
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const javaServerLines = 0 === svars.length ? '' :
    'Map<String, Object> server = new java.util.LinkedHashMap<>();\n' +
    svars.map((v: any) =>
      `server.put("${v.name}", "<${v.name}>");\n`).join('') +
    'options.put("server", server);\n'


  const shown = null == exampleEntity ? [] :
    ['list', 'load'].filter((op: string) => entityOps(exampleEntity).includes(op))
  const imports = [
    ...(shown.includes('list') ? ['java.util.List'] : []),
    ...(showKey || '' !== javaServerLines || shown.includes('load') ? ['java.util.Map'] : []),
    `${javaPackage(model)}.core.${SDK}`,
    ...(0 < shown.length ? [`${javaPackage(model)}.core.SdkEntity`] : []),
  ]

  Content(`\`\`\`java
${imports.map((i: string) => 'import ' + i + ';').join('\n')}

`)

  if (showKey) {
    Content(`Map<String, Object> options = new java.util.LinkedHashMap<>();
options.put("apikey", System.getenv("${envName(model)}_APIKEY"));
${showSecret ? `options.put("secret", System.getenv("${envName(model)}_SECRET"));\n` : ''}${javaServerLines}${SDK} client = new ${SDK}(options);

`)
  }
  else {
    Content(`${'' === javaServerLines
      ? `${SDK} client = new ${SDK}();`
      : `Map<String, Object> options = new java.util.LinkedHashMap<>();\n${javaServerLines}${SDK} client = new ${SDK}(options);`}

`)
  }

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
