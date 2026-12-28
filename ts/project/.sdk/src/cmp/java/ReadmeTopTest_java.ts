
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { javaVarName, testExample } from './utility_java'
import { javaAccessor } from './Language_java'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`java
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}${model.const.Name}SDK client = ${client};
`)

  if (exampleEntity && primaryOp) {
    const eVar = javaVarName(exampleEntity.name)
    const accessor = javaAccessor(exampleEntity.name)
    Content('list' === primaryOp
      ? `List<?> ${eVar}List = (List<?>) client.${accessor}(null).list(${arg}, null);
for (Object ${eVar}Item : ${eVar}List) {
    System.out.println(((SdkEntity) ${eVar}Item).data());
}
`
      : `SdkEntity ${eVar} = (SdkEntity) client.${accessor}(null).${primaryOp}(${arg}, null);
System.out.println(${eVar}.data());
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
