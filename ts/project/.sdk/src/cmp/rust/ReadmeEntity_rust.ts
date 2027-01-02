
import { cmp, each, Content, canonToType, canonKey, canonScalarKey, entityIdField, entityOps, matchExampleItems, requestExampleItems, fact, entityListVar, entitySlots, fileMethods, ReadmeEntityActions, ReadmeEntityFiles } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { rustVarName, rustMethodName, rustListMatch } from './utility_rust'
import { fileLang } from './fileexample_rust'

import { LANG } from './Language_rust'


// Type names come from the shared canonToType 'rust' column (single source of truth).

// A type-correct rust expression constructing a voxgig struct Value.
function rustLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value::Null'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value::Num(1.0)'
  if ('BOOLEAN' === k) return 'Value::Bool(true)'
  if ('ARRAY' === k) return 'Value::empty_list()'
  if ('OBJECT' === k) return 'Value::empty_map()'
  return `Value::str(${JSON.stringify(placeholder)})`
}


// Operation method descriptions (language-agnostic wording, rust signatures).
const OP_DESC: Record<string, { method: string, desc: string }> = {
  load:   { method: 'load(reqmatch, ctrl)',   desc: 'Load a single entity by match criteria. `Ok` is the entity.' },
  list:   { method: 'list(reqmatch, ctrl)',   desc: 'List entities, optionally matching the given criteria. `Ok` is a `Vec` of entities, one per record.' },
  create: { method: 'create(reqdata, ctrl)',  desc: 'Create a new entity with the given data. `Ok` is the entity.' },
  update: { method: 'update(reqdata, ctrl)',  desc: 'Update an existing entity. `Ok` is the entity.' },
  patch:  { method: 'patch(reqdata, ctrl)',  desc: 'Change part of an existing entity. `Ok` is the entity.' },
  remove: { method: 'remove(reqmatch, ctrl)', desc: 'Remove the matching entity. `Ok` is the entity, marked as deleted.' },
}


const ReadmeEntity = cmp(function ReadmeEntity(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const publishedEntities = each(entity)
    .filter((entity: any) => entity.active !== false)

  if (0 === publishedEntities.length) {
    return
  }

  const { links, sessions } = fileMethods(model, target)
  const filer = publishedEntities.find((e: any) => 0 < entitySlots(e, { links, sessions }).length)

  Content(`

## Entities

`)

  publishedEntities.map((entity: any) => {
    const opnames = entityOps(entity)
    const fields = Object.values(entity.fields || {})
    const idF = entityIdField(entity)
    const eVar = rustVarName(entity.name)
    const method = rustMethodName(entity.name)

    Content(`
### ${entity.Name}

`)

    if (fact(entity, 'desc').inline) {
      Content(`${fact(entity, 'desc').inline}

`)
    }

    Content(`Create an instance: \`let ${eVar} = client.${method}(Value::Noval);\`

`)

    if (opnames.length > 0) {
      Content(`#### Operations

| Method | Description |
| --- | --- |
`)
      opnames.map((opname: string) => {
        const info = OP_DESC[opname]
        if (info) {
          Content(`| \`${info.method}\` | ${info.desc} |
`)
        }
      })

      Content(`
`)
    }

    ReadmeEntityActions({ entity })

    if (fields.length > 0) {
      Content(`#### Fields

| Field | Type | Description |
| --- | --- | --- |
`)

      each(fields, (field: any) => {
        const desc = fact(model.main[KIT], 'field')[entity.name]?.[field.n]?.desc.cell ?? ''
        Content(`| \`${field.n}\` | \`${canonToType(field.t, LANG).replace(/\|/g, '\\|')}\` | ${desc} |
`)
      })

      Content(`
`)
    }

    if (opnames.includes('load')) {
      const loadItems = matchExampleItems(entity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `jo(vec![${loadItems.map((it: any) =>
          `(${JSON.stringify(it.name)}, ${rustLit(it.type,
            it.name === idF ? entity.name + '_id' : it.name)})`).join(', ')}])`
        : 'Value::Noval'
      Content(`#### Example: Load

\`\`\`rust
let ${eVar} = client.${method}(Value::Noval).load(${loadArg}, Value::Noval).unwrap();
println!("{:?}", ${eVar}.data(None));
\`\`\`

`)
    }

    if (opnames.includes('list')) {
      Content(`#### Example: List

\`\`\`rust
let ${entityListVar(eVar, LANG)} = client.${method}(Value::Noval).list(${rustListMatch(entity)}, Value::Noval).unwrap();
for ${eVar} in &${entityListVar(eVar, LANG)} {
    println!("{:?}", ${eVar}.data(None));
}
\`\`\`

`)
    }

    if (opnames.includes('create')) {
      const createItems = requestExampleItems(entity, 'create')
        .filter((it: any) => !it.optional)
      Content(`#### Example: Create

\`\`\`rust
let ${eVar} = client.${method}(Value::Noval).create(jo(vec![
`)
      createItems.map((it: any) => {
        Content(`    (${JSON.stringify(it.name)}, ${rustLit(it.type, 'example_' + it.name)}),  // ${canonToType(it.type, LANG)}
`)
      })
      Content(`]), Value::Noval).unwrap();
\`\`\`

`)
    }

    if (entity === filer) {
      ReadmeEntityFiles({ target, entity, lang: fileLang(model, entity, target) })
    }
  })
})


export {
  ReadmeEntity
}
