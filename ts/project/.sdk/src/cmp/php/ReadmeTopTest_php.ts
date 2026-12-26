
import { cmp, Content, pickExampleEntity, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { testExample } from './utility_php'

import { LANG, phpEntityAccessor } from './Language_php'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`php
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}$client = ${client};
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    const ename = eName.toLowerCase()
    // A list result is an array — name the variable accordingly.
    const eVar = 'list' === primaryOp ? entityListVar(ename, LANG) : ename
    Content(`$${eVar} = $client->${phpEntityAccessor(eName)}()->${primaryOp}(${arg});
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
