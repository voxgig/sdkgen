
import { cmp, Content, pickExampleEntity, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cIdent, testExample } from './utility_c'

import { LANG, cEntityName } from './Language_c'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const ident = cIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`c
#include "core/api.h"

${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}${model.const.Name}SDK* client = ${client};
PNError* err = NULL;
`)

  if (exampleEntity && primaryOp) {
    const evar = cEntityName(exampleEntity.name)
    const acc = `${ident}_${evar}`
    Content(`Entity* ${evar} = ${acc}(client, NULL);
`)
    if ('list' === primaryOp) {
      Content(`Entity** ${entityListVar(evar, LANG)} = ${evar}->vt->list(${evar}, ${arg}, NULL, &err);
for (size_t i = 0; ${entityListVar(evar, LANG)} && ${entityListVar(evar, LANG)}[i]; i++) {
    printf("%s\\n", voxgig_to_json(${entityListVar(evar, LANG)}[i]->vt->data(${entityListVar(evar, LANG)}[i], NULL)));
}
`)
    }
    else {
      Content(`Entity* result = ${evar}->vt->${primaryOp}(${evar}, ${arg}, NULL, &err);
if (result) {
    printf("%s\\n", voxgig_to_json(result->vt->data(result, NULL)));
}
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
