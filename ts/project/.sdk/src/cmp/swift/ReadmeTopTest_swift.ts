
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { swiftVarName, testExample } from './utility_swift'
import { swiftAccessor } from './Language_swift'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`swift
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}let client = try ${client}
`)

  if (exampleEntity && primaryOp) {
    const eName = exampleEntity.Name
    const eVar = swiftVarName(exampleEntity.name)
    Content('list' === primaryOp
      ? `let ${eVar}List = try client.${swiftAccessor(eName)}().list(${arg}, nil)
for ${eVar}Item in ${eVar}List.asList?.items ?? [] {
    if let ${eVar}Entity = ${eVar}Item.asNative as? Entity {
        print(${eVar}Entity.data())
    }
}
`
      : `let ${eVar} = try client.${swiftAccessor(eName)}().${primaryOp}(${arg}, nil)
if let ${eVar}Entity = ${eVar}.asNative as? Entity {
    print(${eVar}Entity.data())
}
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
