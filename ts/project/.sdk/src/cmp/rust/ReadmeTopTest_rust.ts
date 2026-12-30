
import { cmp, Content, graphqlApi, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { crateIdent, rustVarName, rustMethodName, testExample } from './utility_rust'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const rustcrate = crateIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`rust
use ${rustcrate}::{${graphqlApi(model) ? 'getp, ' : ''}jo, test_sdk, ${model.const.Name}EntityBase, Entity, Value};

${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}let client = ${client};
`)

  if (exampleEntity && primaryOp) {
    const method = rustMethodName(exampleEntity.name)
    const eVar = rustVarName(exampleEntity.name)
    if ('list' === primaryOp) {
      Content(`for ${eVar} in client.${method}(Value::Noval).list(${arg}, Value::Noval).unwrap() {
    println!("{:?}", ${eVar}.data(None));
}
`)
    }
    else {
      Content(`let ${eVar} = client.${method}(Value::Noval).${primaryOp}(${arg}, Value::Noval).unwrap();
println!("{:?}", ${eVar}.data(None));
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
