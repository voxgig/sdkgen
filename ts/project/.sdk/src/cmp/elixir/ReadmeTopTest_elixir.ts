
import { cmp, Content, pickExampleEntity, entityCollection, exampleVarName, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { testExample } from './utility_elixir'

import { LANG, elixirAccessor } from './Language_elixir'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`elixir
alias ${Name}.Helpers, as: H

${seeded ? '# Seed fixture data so offline calls resolve without a live server.\n' : ''}sdk = ${client}
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = exampleVarName(exampleEntity.name, LANG)
    const eCall = elixirAccessor(exampleEntity, entityCollection(model))
    Content(`${eVar} = ${Name}.${eCall}(sdk)
${'list' === primaryOp
  ? `${entityListVar(eVar, LANG)} = ${Name}.Entity.${eName}.list(${eVar}, ${arg})
for i <- 0..(Voxgig.Struct.size(${entityListVar(eVar, LANG)}) - 1)//1 do
  IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(Voxgig.Struct.getelem(${entityListVar(eVar, LANG)}, i))))
end`
  : `${eVar} = ${Name}.Entity.${eName}.${primaryOp}(${eVar}, ${arg})
IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(${eVar})))`}
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
