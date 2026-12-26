
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, listMatchArg, matchExampleItems, litString, entityOps, fact, entityListVar, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, primaryOpCall } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { quickClient } from './utility_php'
import { LANG, phpEntityAccessor } from './Language_php'


// A type-correct, executable PHP literal for a param: numeric/boolean/array
// params render a typed literal; strings render the quoted placeholder (the
// doc test EXECUTES this block, so a comment placeholder would break it).
function phpLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k || 'OBJECT' === k) return '[]'
  return litString(LANG, placeholder)
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret)

  Content(`\`\`\`php
<?php
require_once '${model.const.Name.toLowerCase()}_sdk.php';

$client = ${ctor};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes no match argument.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (an array of entities, one per record; throws on error)
$${entityListVar(eName.toLowerCase(), LANG)} = $client->${phpEntityAccessor(eName)}()->list(${listMatchArg(LANG, exampleEntity)});
print_r(array_map(fn($item) => $item->data_get(), $${entityListVar(eName.toLowerCase(), LANG)}));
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
        ? `[${loadItems.map((it: any) =>
          `${litString(LANG, it.name)} => ${phpLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')}]`
        : ''
      Content(`
// Load a specific ${eName.toLowerCase()} (returns the entity; data_get() reads its record; throws on error)
$${eName.toLowerCase()} = $client->${phpEntityAccessor(eName)}()->load(${loadArg});
print_r($${eName.toLowerCase()}->data_get());
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const call = primaryOpCall(LANG, eName, eName.toLowerCase(), primary, idF, exampleEntity)
      Content(`// ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity; data_get() reads its record; throws on error)
$${call.resultVar} = ${call.expr};
print_r($${call.resultVar}->data_get());
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
