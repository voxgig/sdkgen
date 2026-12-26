
import { cmp, Content, pickExampleEntity, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { testExample } from './utility_perl'

import { LANG } from './Language_perl'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`perl
use lib '${target.name}/lib';
use ${model.const.Name}SDK;

${seeded ? '# Seed fixture data so offline calls resolve without a live server.\n' : ''}my $client = ${client};
`)

  if (exampleEntity && primaryOp) {
    const eName = nom(exampleEntity, 'Name')
    // A list() result is an arrayref — name the variable accordingly.
    const eVar = 'list' === primaryOp ? entityListVar(eName.toLowerCase(), LANG) : eName.toLowerCase()
    Content(`my $${eVar} = $client->${eName}->${primaryOp}(${arg});
`)
    if ('list' === primaryOp) {
      Content(`print $_->data_get->{id}, "\\n" for @$${eVar};
`)
    } else {
      Content(`print $${eVar}->data_get->{id}, "\\n";
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
