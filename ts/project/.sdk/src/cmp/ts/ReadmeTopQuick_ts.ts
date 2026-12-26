
import { cmp, Content, packageName, entityIdField, entityOps, opRequestShape, safeVarName, exampleVarName, listMatchArg, matchExampleItems, entityClassName, entityCollection, fact, entityListVar, entityItemsPhrase, hasParamAncestors, entityPrimaryOp, entityOpPhrase, primaryOpCall } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { exampleValue, quickClient } from './utility_ts'

import { LANG, jsKey } from './Language_ts'


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  const ctor = quickClient(model, target, showKey, showSecret)

  Content(`\`\`\`ts
import { ${model.const.Name}SDK } from '${packageName(model, target.name)}'

const client = ${ctor}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = exampleVarName(eName.toLowerCase(), LANG)
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (returns ${entityClassName(exampleEntity, entityCollection(model))}[], one entity per record)
const ${entityListVar(eVar, LANG)} = await client.${eName}().list(${listMatchArg(LANG, exampleEntity)})
for (const ${eVar} of ${entityListVar(eVar, LANG)}) {
  console.log(${eVar}.data())
}
`)
    }

    // Find a nested entity for a more interesting example: one with a parent
    // chain, an active load op of its OWN, and a required non-id load param
    // to demonstrate (the parent key, e.g. page_id).
    const nestedEntity = Object.values(entity).find((e: any) =>
      e.active !== false &&
      hasParamAncestors(e) &&
      entityOps(e).includes('load') &&
      opRequestShape(e, 'load').items.some((it: any) =>
        !it.optional && it.name !== entityIdField(e))
    ) as any

    if ('load' === primary && nestedEntity !== exampleEntity) {
      // The id and every required parameter: a load without them has no route.
      const idF = entityIdField(exampleEntity)
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 1 : 0) - (b.name === idF ? 1 : 0))
        .map((it: any) =>
          `  ${jsKey(it.name)}: ${exampleValue(exampleEntity, exampleEntity.op && exampleEntity.op.load, it.name,
            it.name === idF ? 'example_id' : 'example_' + it.name)},`)
      const loadArg = 0 < loadItems.length ? `{\n${loadItems.join('\n')}\n}` : ''
      Content(`// Load a specific ${eName.toLowerCase()} (returns the entity, ${/^[aeiou]/i.test(eName) ? 'an' : 'a'} ${entityClassName(exampleEntity, entityCollection(model))})
const ${eVar} = await client.${eName}().load(${loadArg})
console.log(${eVar}.data())
`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neVar = exampleVarName(neName.toLowerCase(), LANG)
      const loadOp = nestedEntity.op && nestedEntity.op.load

      const neIdF = entityIdField(nestedEntity)
      const neMatchLines = matchExampleItems(nestedEntity, 'load', neIdF)
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
        .map((it: any) =>
          `  ${jsKey(it.name)}: ${exampleValue(nestedEntity, loadOp, it.name,
            it.name === neIdF ? 'example_id' : 'example_' + it.name)},`)

      Content(`
// Load a specific ${neName.toLowerCase()} (returns the entity, ${/^[aeiou]/i.test(neName) ? 'an' : 'a'} ${entityClassName(nestedEntity, entityCollection(model))})
const ${neVar} = await client.${neName}().load({
${neMatchLines.join('\n')}
})
console.log(${neVar}.data())
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const call = primaryOpCall(LANG, eName, eVar, primary, entityIdField(exampleEntity), exampleEntity)
      Content(`// ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity, ${/^[aeiou]/i.test(eName) ? 'an' : 'a'} ${entityClassName(exampleEntity, entityCollection(model))})
const ${call.resultVar} = await ${call.expr}
console.log(${call.resultVar}.data())
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
