
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, listMatchArg, matchExampleItems, litString, entityOps, fact, entityListVar, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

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

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`"apikey" => getenv("${envName(model)}_APIKEY"),`] : []),
    ...(showSecret ? [`"secret" => getenv("${envName(model)}_SECRET"),`] : []),
    ...(0 === svars.length ? [] : [`"server" => [` +
      svars.map((v: any) => `\n        "${v.name}" => "<${v.name}>",`).join('') + `\n    ],`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `new ${model.const.Name}SDK()`
    : `new ${model.const.Name}SDK([${ctorFields.map((f: string) => '\n    ' + f).join('')}\n])`

  Content(`\`\`\`php
<?php
require_once '${model.const.Name.toLowerCase()}_sdk.php';

$client = ${ctor};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes no match argument.
    const idF = entityIdField(exampleEntity)

    let hasCall = false

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (an array of entities, one per record; throws on error)
$${entityListVar(eName.toLowerCase(), LANG)} = $client->${phpEntityAccessor(eName)}()->list(${listMatchArg(LANG, exampleEntity)});
print_r(array_map(fn($item) => $item->data_get(), $${entityListVar(eName.toLowerCase(), LANG)}));
`)
      hasCall = true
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
      hasCall = true
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
