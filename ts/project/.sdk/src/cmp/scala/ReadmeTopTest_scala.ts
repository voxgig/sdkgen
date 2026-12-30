
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { scalaVarName, testExample } from './utility_scala'
import { scalaAccessor } from './Language_scala'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`scala
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}val client = ${client}
`)

  if (exampleEntity && primaryOp) {
    const eVar = scalaVarName(exampleEntity.name)
    const accessor = scalaAccessor(exampleEntity.name)
    Content('list' === primaryOp
      ? `val ${eVar}List = client.${accessor}(null).list(${arg}, null).asInstanceOf[java.util.List[SdkEntity]]
${eVar}List.forEach(${eVar}Item => println(${eVar}Item.data()))
`
      : `val ${eVar} = client.${accessor}(null).${primaryOp}(${arg}, null).asInstanceOf[SdkEntity]
println(${eVar}.data())
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
