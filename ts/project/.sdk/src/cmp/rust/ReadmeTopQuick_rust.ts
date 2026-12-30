
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, exampleParts, graphqlApi } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { crateIdent, quickClient, rustVarName, rustMethodName, rustListMatch } from './utility_rust'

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

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret)

  Content(`\`\`\`rust
use ${rustcrate}::{${graphqlApi(model) ? 'getp, ' : ''}jo, ${model.const.Name}EntityBase, ${model.const.Name}SDK, Entity, Value};

let client = ${ctor};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = rustVarName(exampleEntity.name)
    const method = rustMethodName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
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

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const { v, factory, arg } = exampleParts(LANG, { model, ent: exampleEntity, op: primary, idF })
      Content(`// ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity, Err on failure)
let ${v} = ${factory}.${primary}(${arg}, Value::Noval).unwrap();
println!("{:?}", ${v}.data(None));
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
