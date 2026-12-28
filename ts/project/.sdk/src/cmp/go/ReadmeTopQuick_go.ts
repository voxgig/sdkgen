
import { cmp, Content, entityIdField, entityOps, opRequestShape, listMatchArg, matchExampleItems, requiredItems, litString, fact, entityListVar, entityItemsPhrase, hasParamAncestors, entityPrimaryOp, entityOpPhrase, primaryOpCall } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { exampleValue, goVarName, quickClient } from './utility_go'

import { LANG, goModule, goAccessor } from './Language_go'


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const gomodule = goModule(model, target.name)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret, '')

  const primary = entityPrimaryOp(exampleEntity)
  // Only what the block uses, since go refuses any other.
  const imports = [
    ...(null == primary ? [] : ['"fmt"']),
    ...(ctor.includes('os.Getenv(') ? ['"os"'] : []),
    `sdk "${gomodule}"`,
  ]

  Content(`\`\`\`go
import (
${imports.map((spec: string) => '    ' + spec).join('\n')}
)

client, err := ${ctor}
if err != nil {
    panic(err)
}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = goVarName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (one entity per record; err is non-nil on failure)
${entityListVar(eVar, LANG)}, err := client.${goAccessor(eName)}(nil).List(${listMatchArg(LANG, exampleEntity)}, nil)
if err != nil {
    panic(err)
}
for _, ${eVar} := range ${entityListVar(eVar, LANG)}.([]any) {
    fmt.Println(${eVar}.(sdk.Entity).Data())
}
`)
    }

    const nestedEntity = Object.values(entity).find((e: any) =>
      e.active !== false &&
      hasParamAncestors(e) &&
      entityOps(e).includes('load') &&
      opRequestShape(e, 'load').items.some((it: any) =>
        !it.optional && it.name !== entityIdField(e))
    ) as any

    if ('load' === primary && nestedEntity !== exampleEntity) {
      const idF = entityIdField(exampleEntity)
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `map[string]any{${loadItems.map((it: any) =>
          `${litString(LANG, it.name)}: ${exampleValue(exampleEntity, exampleEntity.op && exampleEntity.op.load, it.name,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')}}`
        : 'nil'
      Content(`// Load a specific ${eName.toLowerCase()} (returns the entity; err is non-nil on failure)
${eVar}, err := client.${goAccessor(eName)}(nil).Load(${loadArg}, nil)
if err != nil {
    panic(err)
}
fmt.Println(${eVar}.(sdk.Entity).Data())
`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neVar = goVarName(nestedEntity.name)
      // Model-driven match: every REQUIRED load-match key — the same shape
      // that generates the op's request match, so the example always carries
      // the keys the route needs. Parent keys (e.g. page_id) first, the
      // entity's own id last, each value a type-correct Go literal.
      const neIdF = entityIdField(nestedEntity)
      const neLoadOp = nestedEntity.op && nestedEntity.op.load
      const neMatchPairs = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
        .map((it: any) =>
          `${litString(LANG, it.name)}: ${exampleValue(nestedEntity, neLoadOp, it.name,
            it.name === neIdF ? 'example_id' : 'example_' + it.name)}`)

      Content(`
// Load a specific ${neName.toLowerCase()} (returns the entity; err is non-nil on failure)
${neVar}, err := client.${goAccessor(neName)}(nil).Load(
    map[string]any{${neMatchPairs.join(', ')}}, nil,
)
if err != nil {
    panic(err)
}
fmt.Println(${neVar}.(sdk.Entity).Data())
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const call = primaryOpCall(LANG, eName, eVar, primary, entityIdField(exampleEntity), exampleEntity)
      Content(`// ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity; err is non-nil on failure)
${call.resultVar}, err := ${call.expr}
if err != nil {
    panic(err)
}
fmt.Println(${call.resultVar}.(sdk.Entity).Data())
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
