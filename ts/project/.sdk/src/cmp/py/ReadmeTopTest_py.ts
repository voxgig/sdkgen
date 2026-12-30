
import { cmp, Content, pickExampleEntity, exampleVarName, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { testExample } from './utility_py'

import { LANG, pyAccessor } from './Language_py'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`python
${seeded ? '# Seed fixture data so offline calls resolve without a live server.\n' : ''}client = ${client}
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    // A list() result is a list — name the variable accordingly (the root
    // README doc gate concatenates blocks, so reusing the singular name for
    // a different type is a mypy assignment error).
    const one = exampleVarName(eName.toLowerCase(), LANG)
    const eVar = 'list' === primaryOp ? entityListVar(one, LANG) : one
    Content(`${eVar} = client.${pyAccessor(eName)}().${primaryOp}(${arg})
print(${'list' === primaryOp ? '[item.data_get() for item in ' + eVar + ']' : eVar + '.data_get()'})
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
