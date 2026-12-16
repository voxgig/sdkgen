
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { perlListArgs, perlStringLiteral } from './utility_perl'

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

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`'apikey' => $ENV{'${envName(model)}_APIKEY'},`] : []),
    ...(showSecret ? [`'secret' => $ENV{'${envName(model)}_SECRET'},`] : []),
    ...(0 === svars.length ? [] : [`'server' => {` +
      svars.map((v: any) => `\n        '${v.name}' => '<${v.name}>',`).join('') + `\n    },`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `${model.const.Name}SDK->new`
    : `${model.const.Name}SDK->new({${ctorFields.map((f: string) => '\n    ' + f).join('')}\n})`

  Content(`\`\`\`perl
use lib '${target.name}/lib';
use ${model.const.Name}SDK;

my $client = ${ctor};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = eName.toLowerCase()
    const opnames = entityOps(exampleEntity)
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
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
