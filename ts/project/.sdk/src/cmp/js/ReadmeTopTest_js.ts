
import { cmp, Content, entityIdField, pickExampleEntity, safeVarName, exampleVarName, requiredItems, matchExampleItems, requestExampleItems, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { exampleValue } from './utility_js'

import { LANG, jsKey } from './Language_js'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)

  Content(`\`\`\`js
const client = ${model.const.Name}SDK.test()
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = 'list' === primaryOp
      ? entityListVar(exampleVarName(eName.toLowerCase(), LANG), LANG)
      : exampleVarName(eName.toLowerCase(), LANG)
    const primaryOpDef = exampleEntity.op && exampleEntity.op[primaryOp]
    const idF = entityIdField(exampleEntity)
    let arg = ''
    const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
    if (isMatchOp || 'list' === primaryOp) {
      // Every REQUIRED match key (id first, then parent path params like
      // page_id) — the same shape the runtime resolves path params from.
      const items = (isMatchOp ? matchExampleItems(exampleEntity, primaryOp, idF) : requiredItems(exampleEntity, 'list'))
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      arg = 0 < items.length
        ? `{ ${items.map((it: any) =>
          `${jsKey(it.name)}: ${exampleValue(exampleEntity, primaryOpDef, it.name,
            it.name === idF ? 'test01' : 'example_' + it.name)}`).join(', ')} }`
        : ''
    } else if ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp) {
      const items = requestExampleItems(exampleEntity, primaryOp)
        .filter((it: any) => it.name !== idF && it.name !== 'id')
      const required = items.filter((it: any) => !it.optional)
      const chosen = required.length ? required : items.slice(0, 3)
      arg = 0 === chosen.length ? '{}' : `{ ${chosen.map((it: any) =>
        `${jsKey(it.name)}: ${exampleValue(exampleEntity, primaryOpDef, it.name, 'example_' + it.name)}`).join(', ')} }`
    }
    const one = exampleVarName(eName.toLowerCase(), LANG)
    Content(`const ${eVar} = await client.${eName}().${primaryOp}(${arg})
${'list' === primaryOp
    ? `// ${eVar} is an array of ${eName} entities, one per mock record
console.log(${eVar}.map((${one}) => ${one}.data()))`
    : `// ${eVar} is the ${eName} entity; .data() reads its mock record
console.log(${eVar}.data())`}
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
