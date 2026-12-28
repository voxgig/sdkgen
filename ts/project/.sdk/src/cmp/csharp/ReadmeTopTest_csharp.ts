
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { csVarName, testExample } from './utility_csharp'
import { csharpAccessor } from './Language_csharp'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`csharp
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}var client = ${client};
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    const opMethod = primaryOp.charAt(0).toUpperCase() + primaryOp.slice(1)
    const eVar = csVarName(exampleEntity.name)
    Content('list' === primaryOp
      ? `var ${eVar}List = (List<object?>)client.${csharpAccessor(eName)}().List(${arg})!;
foreach (var ${eVar}Item in ${eVar}List)
{
    Console.WriteLine(StructUtils.Jsonify(((IEntity)${eVar}Item!).Data()));
}
`
      : `var ${eVar} = (IEntity)client.${csharpAccessor(eName)}().${opMethod}(${arg})!;
Console.WriteLine(StructUtils.Jsonify(${eVar}.Data()));
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
