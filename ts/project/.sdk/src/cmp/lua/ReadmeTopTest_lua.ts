
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { testExample } from './utility_lua'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`lua
${seeded ? '-- Seed fixture data so offline calls resolve without a live server.\n' : ''}local client = ${client}
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    // A list result is an array — name the variable accordingly.
    const rVar = 'list' === primaryOp ? 'results' : 'result'
    Content(`local ${rVar}, err = client:${eName}():${primaryOp}(${arg})
if err then error(err) end
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
