
import { cmp, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityDataIdField, entityOps, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList, entityListVar, hasParamAncestors } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { crateIdent, rustVarName, rustMethodName, rustListMatch } from './utility_rust'

import { LANG } from './Language_rust'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const rustcrate = crateIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  // Find a nested entity if available: one with a parent chain
  // (relations.ancestors), an active load op, and a required non-id load
  // param to demonstrate (the parent key, e.g. page_id).
  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    hasParamAncestors(e) &&
    entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) =>
      !it.optional && it.name !== entityIdField(e))
  ) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  // The constructor refuses a templated URL it has no value for, so the quick
  // start passes each variable the URL uses with no default.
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

  // A type-correct rust expression constructing a voxgig struct Value.
  const rustLit = (type: any, placeholder: string = 'example'): string => {
    const k = canonScalarKey(type)
    if ('NULL' === k) return 'Value::Null'
    if ('INTEGER' === k || 'NUMBER' === k) return 'Value::Num(1.0)'
    if ('BOOLEAN' === k) return 'Value::Bool(true)'
    if ('ARRAY' === k) return 'Value::empty_list()'
    if ('OBJECT' === k) return 'Value::empty_map()'
    return `Value::str(${JSON.stringify(placeholder)})`
  }

  Content(`### ${++step}. Create a client

\`\`\`rust
use ${rustcrate}::{getp, jo, ${model.const.Name}EntityBase, ${model.const.Name}SDK, Entity, Value};

let client = ${ctor};
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    const eVar = rustVarName(exampleEntity.name)
    const method = rustMethodName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: `idF` is the entity's id-like MATCH field name, or
    // null. `dataIdF` is the id on the RETURNED record's data type.
    const idF = entityIdField(exampleEntity)
    const dataIdF = entityDataIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list()\` returns one entity per record, and \`Err\` on failure — match on
the \`Result\`. \`data(None)\` reads an entity's record.

\`\`\`rust
match client.${method}(Value::Noval).list(${rustListMatch(exampleEntity)}, Value::Noval) {
    Ok(${entityListVar(eVar, LANG)}) => {
        for ${eVar} in &${entityListVar(eVar, LANG)} {
            println!("{:?}", ${eVar}.data(None));
        }
    }
    Err(err) => eprintln!("list failed: {}", err),
}
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = rustVarName(nestedEntity.name)
      const neMethod = rustMethodName(nestedEntity.name)

      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = neRequired.map((it: any) =>
        `(${JSON.stringify(it.name)}, ${rustLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)})`)

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load()\` returns the entity, and \`Err\` on failure; \`data(None)\` reads its
record.

\`\`\`rust
match client.${neMethod}(Value::Noval).load(jo(vec![${neMatch.join(', ')}]), Value::Noval) {
    Ok(${neVar}) => println!("{:?}", ${neVar}.data(None)),
    Err(err) => eprintln!("load failed: {}", err),
}
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadRequired.length
        ? `jo(vec![${loadRequired.map((it: any) =>
          `(${JSON.stringify(it.name)}, ${rustLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)})`).join(', ')}])`
        : 'Value::Noval'

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load()\` returns the entity, and \`Err\` on failure; \`data(None)\` reads its
record.

\`\`\`rust
match client.${method}(Value::Noval).load(${loadArg}, Value::Noval) {
    Ok(${eVar}) => println!("{:?}", ${eVar}.data(None)),
    Err(err) => eprintln!("load failed: {}", err),
}
\`\`\`

`)
    }

    // Model-driven example fields: derive the create/update body from the op
    // shape so the docs reference REAL writable fields.
    const examplePairs = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) => `(${JSON.stringify(it.name)}, ${rustLit(it.type, 'example_' + it.name)})`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }
    // The id VALUE for an update/remove match: read it off the created
    // entity's record with getp when its data type carries the id AND a create
    // ran; otherwise a type-correct literal.
    const idValueFor = (opname: string): string => (null != dataIdF && opnames.includes('create'))
      ? `getp(&created.data(None), ${JSON.stringify(dataIdF)})`
      : rustLit(idParamType(opname), 'example_id')

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`rust
`)
      if (opnames.includes('create')) {
        Content(`// Create — returns the created entity
let created = client.${method}(Value::Noval).create(jo(vec![${examplePairs('create').join(', ')}]), Value::Noval).unwrap();

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`(${JSON.stringify(idF)}, ${idValueFor('update')})`] : []).concat(examplePairs('update'))
        Content(`// Update
client.${method}(Value::Noval).update(jo(vec![${updatePairs.join(', ')}]), Value::Noval).unwrap();

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`(${JSON.stringify(idF)}, ${idValueFor('patch')})`] : []).concat(examplePairs('patch'))
        Content(`// Patch — sends only the fields given
client.${method}(Value::Noval).patch(jo(vec![${patchPairs.join(', ')}]), Value::Noval).unwrap();

`)
      }
      if (opnames.includes('remove')) {
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `(${JSON.stringify(it.name)}, ${idValueFor('remove')})`
            : `(${JSON.stringify(it.name)}, ${rustLit(it.type, 'example_' + it.name)})`)
        Content(`// Remove
client.${method}(Value::Noval).remove(${removePairs.length ? `jo(vec![${removePairs.join(', ')}])` : 'Value::Noval'}, Value::Noval).unwrap();
`)
      }
      Content(`\`\`\`

`)
    }
  }
})


export {
  ReadmeQuick
}
