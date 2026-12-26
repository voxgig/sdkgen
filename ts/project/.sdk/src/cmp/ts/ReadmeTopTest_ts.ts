
import { cmp, Content, pickExampleEntity, exampleVarName, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { testExample } from './utility_ts'

import { LANG } from './Language_ts'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`ts
${seeded ? `// The offline mock starts EMPTY — seed it with the records the test needs.
// Shape: { entity: { <entity-name>: { <id>: <record> } } }
` : ''}const client = ${client}
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    const one = exampleVarName(eName.toLowerCase(), LANG)
    const eVar = 'list' === primaryOp ? entityListVar(one, LANG) : one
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
