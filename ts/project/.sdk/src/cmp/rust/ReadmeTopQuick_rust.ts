
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { crateIdent, rustVarName, rustMethodName, rustListMatch } from './utility_rust'

import { LANG } from './Language_rust'


// A type-correct rust expression constructing a voxgig struct Value for a
// param. Strings render the quoted placeholder; numeric/boolean/array/object
// render a typed literal.
function rustLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value::Null'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value::Num(1.0)'
  if ('BOOLEAN' === k) return 'Value::Bool(true)'
  if ('ARRAY' === k) return 'Value::empty_list()'
  if ('OBJECT' === k) return 'Value::empty_map()'
  return `Value::str(${JSON.stringify(placeholder)})`
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const rustcrate = crateIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`("apikey", Value::str(std::env::var("${envName(model)}_APIKEY").unwrap_or_default())),`] : []),
    ...(showSecret ? [`("secret", Value::str(std::env::var("${envName(model)}_SECRET").unwrap_or_default())),`] : []),
    ...(0 === svars.length ? [] : [`("server", jo(vec![` +
      svars.map((v: any) => `("${v.name}", Value::str("<${v.name}>"))`).join(', ') + `])),`]),
  ]
  const ctor = (0 === ctorFields.length
    ? `${model.const.Name}SDK::new(Value::Noval)`
    : `${model.const.Name}SDK::new(jo(vec![${ctorFields.map((f: string) => '\n    ' + f).join('')}\n]))`) +
    '.expect("valid client options")'

  Content(`\`\`\`rust
use ${rustcrate}::{jo, ${model.const.Name}EntityBase, ${model.const.Name}SDK, Entity, Value};

let client = ${ctor};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = rustVarName(exampleEntity.name)
    const method = rustMethodName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes no match argument.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (one entity per record, Err on failure)
let ${entityListVar(eVar, LANG)} = client.${method}(Value::Noval).list(${rustListMatch(exampleEntity)}, Value::Noval).unwrap();
for ${eVar} in &${entityListVar(eVar, LANG)} {
    println!("{:?}", ${eVar}.data(None));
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
        ? `jo(vec![${loadItems.map((it: any) =>
          `(${JSON.stringify(it.name)}, ${rustLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)})`).join(', ')}])`
        : 'Value::Noval'
      Content(`
// Load a specific ${eName.toLowerCase()} (returns the entity, Err on failure)
let ${eVar} = client.${method}(Value::Noval).load(${loadArg}, Value::Noval).unwrap();
println!("{:?}", ${eVar}.data(None));
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
