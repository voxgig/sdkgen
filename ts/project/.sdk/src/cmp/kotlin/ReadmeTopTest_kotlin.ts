
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { kotlinVarName, testExample } from './utility_kotlin'
import { kotlinAccessor } from './Language_kotlin'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`kotlin
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}val client = ${client}
`)

  if (exampleEntity && primaryOp) {
    const eVar = kotlinVarName(exampleEntity.name)
    const accessor = kotlinAccessor(exampleEntity.name)
    Content('list' === primaryOp
      ? `val ${eVar}List = client.${accessor}(null).list(${arg}, null) as List<*>
for (${eVar}Item in ${eVar}List) {
    println((${eVar}Item as SdkEntity).data())
}
`
      : `val ${eVar} = client.${accessor}(null).${primaryOp}(${arg}, null) as SdkEntity
println(${eVar}.data())
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
