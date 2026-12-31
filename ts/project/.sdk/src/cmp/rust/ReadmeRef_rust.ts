
import { cmp, each, Content, codecTier, canonToType, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, matchExampleItems, requestExampleItems, entityClassName, entityCollection, featureDocs, fact, optionDocs, optionPath, requiredItems, serverVariableOption, activationNote } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { THREADS_TEXT, crateIdent, rustVarName, rustMethodName, rustListMatch, rustOptions, quickOptions } from './utility_rust'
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



const LIST_ALL = ' The match is optional — pass `Value::Noval` to list all records.'

const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const rustcrate = crateIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)

  const errType = `${model.const.Name}Error`
  const OP_SIGNATURES: Record<string, { sig: string, desc: string }> = {
    load: {
      sig: `load(reqmatch: Value, ctrl: Value) -> Result<Rc<Self>, ${errType}>`,
      desc: 'Load a single entity matching the given criteria. `Ok` is the entity, whose record `data(None)` reads, and `Err` a failure.',
    },
    list: {
      sig: `list(reqmatch: Value, ctrl: Value) -> Result<Vec<Rc<Self>>, ${errType}>`,
      desc: 'List entities matching the given criteria.' + LIST_ALL + ' `Ok` is a `Vec` of entities, one per record.',
    },
    create: {
      sig: `create(reqdata: Value, ctrl: Value) -> Result<Rc<Self>, ${errType}>`,
      desc: 'Create a new entity with the given data. `Ok` is the created entity, and `Err` a failure.',
    },
    update: {
      sig: `update(reqdata: Value, ctrl: Value) -> Result<Rc<Self>, ${errType}>`,
      desc: 'Update an existing entity. The data must include the entity id. `Ok` is the updated entity.',
    },
    patch: {
      sig: `patch(reqdata: Value, ctrl: Value) -> Result<Rc<Self>, ${errType}>`,
      desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity id. `Ok` is the patched entity.',
    },
    remove: {
      sig: `remove(reqmatch: Value, ctrl: Value) -> Result<Rc<Self>, ${errType}>`,
      desc: 'Remove the entity matching the given criteria. `Ok` is the entity, marked as deleted, and `Err` a failure.',
    },
  }


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## ${model.Name}SDK

### Constructor

`)

    const optionKeys = 0 === optionDocs(model, ['extend', 'utility'], target).length ? '' :
      'The keys `options` takes are listed under [Client options](#client-options).\n'
    const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
      .map((v: any) => '`' + v.name + '`')
    const refusal = 0 === required.length ? '' : `
Construction refuses \`options\` without a \`${optionPath(model, serverVariableOption(model))}\` value for ${required.join(' or ')}:
\`new\` returns an \`Err\` holding a \`${model.const.Name}Error\` whose \`code\` is
\`server_var_required\` and whose message names the variable.
`

    Content(`\`\`\`rust
use ${rustcrate}::{jo, ${model.const.Name}EntityBase, ${model.const.Name}SDK, Entity, Value};

let client = ${model.const.Name}SDK::new(options).expect("valid client options");
\`\`\`

Create a new SDK client instance. \`options\` is a \`Value\` map
(\`Value::Noval\` for none).
${refusal}
${optionKeys}`)

    ReadmeRefServers({ target })


    Content(`
### Threads

${THREADS_TEXT}`)


    Content(`
### Static Functions

`)

    Content(`#### \`test_sdk(testopts: Value, sdkopts: Value) -> Rc<${model.const.Name}SDK>\`

Create a test client with mock features active. Both arguments may be
\`Value::Noval\`.

\`\`\`rust
use ${rustcrate}::{test_sdk, Value};

let client = test_sdk(Value::Noval, Value::Noval);
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${rustMethodName(ent.name)}(entopts: Value) -> Rc<${entityClassName(ent, entityCollection(model))}>\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance. Pass \`Value::Noval\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options() -> Value\`

Return a deep copy of the current SDK options.

#### \`get_utility() -> Rc<Utility>\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs: Value) -> Result<Value, ${errType}>\`

Make a direct HTTP request to any API endpoint. \`Ok\` is a result \`Value::Map\`
with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This
escape hatch resolves to \`Ok\` even on a non-2xx response — branch on
\`getp(&result, "ok")\`.

**Parameters (\`fetchargs\` map keys):**

| Key | Value type | Description |
| --- | --- | --- |
| \`path\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`method\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`params\` | \`map\` | Path parameter values. |
| \`query\` | \`map\` | Query string parameters, added after a query in the path. |
| \`headers\` | \`map\` | Request headers (merged with defaults). |
| \`body\` | \`any\` | Request body (maps are JSON-serialized). |

#### \`prepare(fetchargs: Value) -> Result<Value, ${errType}>\`

Prepare a fetch definition without sending. Returns the fetchdef on \`Ok\`.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data(None)`', direct: '`direct()`' })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      const idF = entityIdField(ent)
      const eVar = rustVarName(ent.name)
      const method = rustMethodName(ent.name)

      Content(`
---

## ${entityClassName(ent, entityCollection(model))}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`rust
let ${eVar} = client.${method}(Value::Noval);
\`\`\`

`)


      // Field schema
      if (fields.length > 0) {
        Content(`### Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
`)
        each(fields, (field: any) => {
          const req = field.r ? 'Yes' : 'No'
          const desc = fact(model.main[KIT], 'field')[ent.name]?.[field.n]?.desc.cell ?? ''
          Content(`| \`${field.n}\` | \`${canonToType(field.t, LANG).replace(/\|/g, '\\|')}\` | ${req} | ${desc} |
`)
        })

        Content(`
`)

        ReadmeRefFieldUse({ entity: ent })
      }


      const bodyWords = () => ({
        tier: codecTier(target),
        values: 'a string, or bytes as `bytes_value(&[u8])`',
        source: 'a source made by `client.binary().bytes(data, name, type)`, beside the ' +
          'data in `OpWith::sources` to the operation\'s `_with` form',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const arg = `jo(vec![
${args.map((it) => `    (${JSON.stringify(it.name)}, ${rustLit(it.type, it.text)}),\n`).join('')}])`
          return 'list' === op ? `let results = client.${method}(Value::Noval).list(${arg}, Value::Noval).unwrap();
for ${eVar} in &results {
    println!("{:?}", ${eVar}.data(None));
}` : `let result = client.${method}(Value::Noval).${op}(${arg}, Value::Noval).unwrap();
println!("{:?}", result.data(None));`
        },
      })


      // Operation details
      if (opnames.length > 0) {
        Content(`### Operations

`)

        opnames.map((opname: string) => {
          const info = OP_SIGNATURES[opname]
          if (!info) return
          const needs = requiredItems(ent, opname).map((it: any) => it.name)
          const desc = info.desc.replace(' The data must include the entity id.',
            null != idF && needs.includes(idF) ? ' The data must include the entity `' + idF + '`.' : '')
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `jo(vec![${matchItems.map((it: any) =>
                `(${JSON.stringify(it.name)}, ${rustLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)})`).join(', ')}])`
              : 'Value::Noval'
            Content(`\`\`\`rust
let result = client.${method}(Value::Noval).${opname}(${arg}, Value::Noval).unwrap();
println!("{:?}", result.data(None));
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`rust
let results = client.${method}(Value::Noval).list(${rustListMatch(ent)}, Value::Noval).unwrap();
for ${eVar} in &results {
    println!("{:?}", ${eVar}.data(None));
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`rust
let result = client.${method}(Value::Noval).create(jo(vec![
`)
            createItems.map((it: any) => {
              Content(`    (${JSON.stringify(it.name)}, ${rustLit(it.type, 'example_' + it.name)}),  // ${canonToType(it.type, LANG)}
`)
            })
            Content(`]), Value::Noval).unwrap();
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `    (${JSON.stringify(it.name)}, ${rustLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)}),\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    // ')

            Content(`\`\`\`rust
let result = client.${method}(Value::Noval).${opname}(jo(vec![
${updateLines}]), Value::Noval).unwrap();
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], bodyWords())
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })

      // Common methods
      Content(`### Common Methods

#### \`data(args: Option<&Value>) -> Value\`

Get the entity data. Pass \`Some(&map)\` to set it.

#### \`matchv(args: Option<&Value>) -> Value\`

Get the entity match criteria. Pass \`Some(&map)\` to set it.

#### \`make() -> Rc<dyn Entity>\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance with the same options.

#### \`get_name() -> String\`

Return the entity name.

`)
    })


    // A closed value union holds no feature instance or function, so `extend`
    // and `utility` change nothing here.
    ReadmeRefOptions({ target, omit: ['extend', 'utility'] })


    // Features section
    const activeFeatures = featureDocs(model, target)
    if (activeFeatures.length > 0) {
      Content(`
---

## Features

| Feature | Version | Description |
| --- | --- | --- |
`)

      activeFeatures.map((f: any) => {
        Content(`| \`${f.name}\` | ${f.version} | ${f.titleCell} |
`)
      })

      const off = activeFeatures.filter((f: any) => !f.on)
      if (0 < off.length) {
        const auth = fact(model.main[KIT], 'auth')
        const options = quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'Value::Bool(true)']),
          off.map((f: any) => f.name))
        Content(`

${activationNote(off)}

\`\`\`rust
let client = ${model.const.Name}SDK::new(${rustOptions(options, '', 2)})
.expect("valid client options");
\`\`\`

`)
      }
      ReadmeRefFeatures({ target })
    }

  })
})


export {
  ReadmeRef
}
