
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { testExample, testCall } from './utility_go'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`go
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}client := ${client}
${exampleEntity && primaryOp ? testCall(exampleEntity, primaryOp, arg) + '\n' : ''}\`\`\`
`)

})


export {
  ReadmeTopTest
}
