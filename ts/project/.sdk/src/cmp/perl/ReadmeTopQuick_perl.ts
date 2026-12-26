
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, exampleParts } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { perlListArgs, perlStringLiteral, quickClient } from './utility_perl'

import { LANG } from './Language_perl'


// A type-correct, executable Perl literal for a param: numeric/boolean/
// array/hash params render a typed literal; strings render the quoted
// placeholder (the doc test EXECUTES this block, so a comment placeholder
// would break it).
function perlLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'undef'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return '1'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return perlStringLiteral(placeholder)
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret)

  Content(`\`\`\`perl
use lib '${target.name}/lib';
use ${model.const.Name}SDK;

my $client = ${ctor};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = eName.toLowerCase()
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`# List all ${entityItemsPhrase(eName)} (an arrayref of entities, one per record; dies on error)
my $${entityListVar(eVar, LANG)} = $client->${eName}->list${perlListArgs(exampleEntity)};
for my $${eVar} (@$${entityListVar(eVar, LANG)}) {
    print $${eVar}->data_get->{id}, "\\n";
}
`)
    }

    if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params like
      // page_id) — the same shape the runtime resolves path params from, so
      // the example always works.
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `{ ${loadItems.map((it: any) =>
          `${perlStringLiteral(it.name)} => ${perlLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')} }`
        : ''
      Content(`
# Load a specific ${eName.toLowerCase()} (returns the entity; data_get reads its record; dies on error)
my $${eVar} = $client->${eName}->load(${loadArg});
print $${eVar}->data_get->{id}, "\\n";
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const { v, factory, arg } = exampleParts(LANG, { model, ent: exampleEntity, op: primary, idF })
      Content(`# ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity; data_get reads its record; dies on error)
my $${v} = ${factory}->${primary}(${arg});
print $${v}->data_get->{id}, "\\n";
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
