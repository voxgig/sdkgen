
import { cmp, Content, pickExampleEntity } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { ocamlOpField, testExample } from './utility_ocaml'
import { ocamlAccessor } from './Language_ocaml'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`ocaml
let () =
${seeded ? '  (* Seed fixture data so offline calls resolve without a live server. *)\n' : ''}  let client = ${client} in
`)

  if (exampleEntity && primaryOp) {
    const fn = ocamlAccessor(exampleEntity.name)
    const field = ocamlOpField(primaryOp)
    // The op resolves to the ENTITY (list: one per record); the record is
    // reached with e_data_get.
    Content('list' === primaryOp
      ? `  let results = (Sdk_client.${fn} client Noval).${field} ${arg} Noval in
  List.iter (fun e -> print_endline (stringify (e.e_data_get ()))) results
`
      : `  let result = (Sdk_client.${fn} client Noval).${field} ${arg} Noval in
  print_endline (stringify (result.e_data_get ()))
`)
  }
  else {
    // `let ... in` needs an expression after it.
    Content(`  ignore client
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
