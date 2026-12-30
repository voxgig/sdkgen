
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { testExample } from './utility_cpp'
import { cppAccessor } from './Language_cpp'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`cpp
${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}auto client = ${client};
`)

  if (exampleEntity && primaryOp) {
    const acc = cppAccessor(exampleEntity.name)
    if ('list' === primaryOp) {
      Content(`for (const auto& ${acc} : client->${acc}()->list(${arg}, Value::undef())) {
  std::cout << Struct::jsonify(${acc}->data()) << std::endl;
}
`)
    }
    else {
      Content(`SdkEntityPtr ${acc} = client->${acc}()->${primaryOp}(${arg}, Value::undef());
std::cout << Struct::jsonify(${acc}->data()) << std::endl;
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
