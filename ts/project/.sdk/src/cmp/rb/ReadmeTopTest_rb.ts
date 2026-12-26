
import { cmp, Content, pickExampleEntity, exampleVarName, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { testExample } from './utility_rb'

import { LANG } from './Language_rb'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`ruby
${seeded ? '# Seed fixture data so offline calls resolve without a live server.\n' : ''}client = ${client}
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    // A list result is an Array — name the variable accordingly. Sanitise the
    // base name — an entity whose lowercased name is a Ruby keyword (e.g.
    // `self`) would otherwise emit uncompilable code.
    const one = exampleVarName(eName.toLowerCase(), LANG)
    const eVar = 'list' === primaryOp ? entityListVar(one, LANG) : one
    Content(`${eVar} = client.${eName}.${primaryOp}(${arg})
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
