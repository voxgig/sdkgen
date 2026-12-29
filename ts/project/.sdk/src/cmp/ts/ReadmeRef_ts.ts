
import { cmp, each, Content, codecTier, canonToType, File, isAuthActive, entityIdField, entityActions, safeVarName, exampleVarName, entityOps, bodyNote, fieldsComment, listMatchArg, matchExampleItems, requestExampleItems, entityClassName, entityCollection, featureDocs, fact, optionDocs, packageName, requiredItems, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles, ReadmeRefOptions, ReadmeRefServers,
  ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { exampleValue, quickOptions } from './utility_ts'
import { fileLang } from './fileexample_ts'

import { LANG, jsKey, jsObject } from './Language_ts'


const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load(match: object, ctrl?: object)',
    returns: 'Promise<Entity>',
    desc: 'Load a single entity matching the given criteria. Resolves to the entity, whose record `data()` reads.',
  },
  list: {
    sig: 'list(match: object, ctrl?: object)',
    returns: 'Promise<Entity[]>',
    desc: 'List entities matching the given criteria. Resolves to an array of entities, one per record.',
  },
  create: {
    sig: 'create(data: object, ctrl?: object)',
    returns: 'Promise<Entity>',
    desc: 'Create a new entity with the given data. Resolves to the created entity.',
  },
  update: {
    sig: 'update(data: object, ctrl?: object)',
    returns: 'Promise<Entity>',
    desc: 'Update an existing entity. The data must include the entity `id`. Resolves to the updated entity.',
  },
  patch: {
    sig: 'patch(data: object, ctrl?: object)',
    returns: 'Promise<Entity>',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Resolves to the patched entity.',
  },
  remove: {
    sig: 'remove(match: object, ctrl?: object)',
    returns: 'Promise<Entity>',
    desc: 'Remove the entity matching the given criteria. Resolves to the entity, marked as deleted.',
  },
}


const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.

The examples on this page use this import:

\`\`\`ts
import { ${model.const.Name}SDK } from '${packageName(model, target.name)}'
\`\`\`


## ${model.Name}SDK

### Constructor

`)

    const listed = 0 === optionDocs(model, [], target).length ? '' :
      ', listed under [Client options](#client-options)'

    Content(`\`\`\`ts
new ${model.Name}SDK(options?: object)
\`\`\`

Create a new SDK client instance.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`object\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${model.Name}SDK.test(testopts?, sdkopts?)\`

Create a test client with mock features active.

\`\`\`ts
const client = ${model.Name}SDK.test()
\`\`\`

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`testopts\` | \`object\` | Test feature options. |
| \`sdkopts\` | \`object\` | Additional SDK options merged with test defaults. |

**Returns:** \`${model.Name}SDK\` instance in test mode.

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${ent.Name}(data?: object)\`

Create a new \`${ent.Name}\` entity instance.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`data\` | \`object\` | Entity option \`active\`; any other member starts the entity's match, such as a parent path parameter. |

**Returns:** \`${entityClassName(ent, entityCollection(model))}\` instance.

`)
    })


    Content(`#### \`options()\`

Return a deep copy of the current SDK options.

**Returns:** \`object\`

#### \`utility()\`

Return a copy of the SDK utility object.

**Returns:** \`object\`

#### \`direct(fetchargs?: object)\`

Make a direct HTTP request to any API endpoint.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs.path\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`fetchargs.method\` | \`string\` | HTTP method (default: \`GET\`). |
| \`fetchargs.params\` | \`object\` | Path parameter values for \`{param}\` substitution. |
| \`fetchargs.query\` | \`object\` | Query string parameters, added after a query in the path. |
| \`fetchargs.headers\` | \`object\` | Request headers (merged with defaults). |
| \`fetchargs.body\` | \`any\` | Request body (objects are JSON-serialized). |
| \`fetchargs.ctrl\` | \`object\` | Control options (e.g. \`{ explain: true }\`). |
| \`fetchargs.ctrl.signal\` | \`AbortSignal\` | Aborts the request in flight: \`ok\` is then \`false\` and \`err.code\` is \`request_aborted\`. |

**Returns:** \`Promise<{ ok, status, headers, data, text }>\`. On a failure
\`ok\` is \`false\` and \`err\` holds the error.

#### \`prepare(fetchargs?: object)\`

Prepare a fetch definition without sending the request. Accepts the
same parameters as \`direct()\`.

**Returns:** \`Promise<{ url, method, headers, body } | Error>\`

#### \`tester(testopts?, sdkopts?)\`

Alias for \`${model.Name}SDK.test()\`.

**Returns:** \`${model.Name}SDK\` instance in test mode.

#### Cancelling a call

Every entity operation takes an optional \`ctrl\` object after its match or
data, and an \`AbortSignal\` in \`ctrl.signal\` cancels the request in flight.
The operation then rejects with an error whose \`code\` is
\`request_aborted\` and whose \`cause\` is the signal's reason. A request
whose signal has already aborted is not sent. \`stream()\` takes the signal
as \`callopts.signal\`, and ends when it aborts.

`)


    ReadmeRefEvents({
      target,
      data: "`data()` as a\n`Record<string, any>`, since the entity's type need not name the key",
      direct: '`direct()`',
    })

    ReadmeRefValues({
      target,
      forms: [
        ['a `Date`', 'its ISO 8601 text'],
        ['a `Map` or a `URLSearchParams`', 'an object'],
        ['a `Set` or another iterable', 'a list'],
        ['a `Float32Array` or another array of numbers, in a body', 'a list'],
        ['a `bigint`', 'a number'],
        ['an object with a `toJSON` method', 'what the method returns'],
        ['an object with a `toString` method of its own, in a path or a header', 'its text'],
      ],
      map: 'an object',
      formless: 'an object that holds itself',
      direct: '`direct()`',
      names: 'an object, a `Map`, a `Headers`, a `URLSearchParams` or a list of pairs',
      body: 'A\n`FormData` or a `URLSearchParams` as its body goes out as a form, not as JSON.',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field, in
      // which case load/remove match on no argument and update omits the id.
      const idF = entityIdField(ent)
      const eVar = exampleVarName(ent.name, LANG)

      Content(`
---

## ${entityClassName(ent, entityCollection(model))}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`ts
const ${eVar} = client.${ent.Name}()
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


      const actions = entityActions(ent)
      if (0 < actions.length) {
        Content(`### Actions

This entity exposes custom API actions in addition to the standard
operations. Select one with \`$action\` in the call's argument; the
remaining keys are sent as that action's payload.

| Action | Route | Call |
| --- | --- | --- |
`)
        actions.forEach((a: any) => {
          Content(`| \`${a.action}\` | \`${a.path}\` | \`client.${ent.Name}().${a.op}({ $action: '${a.action}', ... })\` |
`)
        })

        Content(`
An action returns that action's OWN response, which is not necessarily a
${ent.Name} record — check the API definition for its shape.

\`\`\`ts
const result = await client.${ent.Name}().${actions[0].op}({
  $action: '${actions[0].action}',
  /* ...the action's own arguments */
})
\`\`\`

`)
      }

      // Operation details
      if (opnames.length > 0) {
        Content(`### Operations

`)

        opnames.map((opname: string) => {
          const info = OP_SIGNATURES[opname]
          if (!info) return
          const needs = requiredItems(ent, opname).map((it: any) => it.name)
          const desc = info.desc.replace(' The data must include the entity `id`.',
            null != idF && needs.includes(idF) ? ' The data must include the entity `' + idF + '`.' : '')

          Content(`#### \`${info.sig}\`

${desc}

`)

          // Show example
          if ('load' === opname || 'remove' === opname) {
            // The id key plus every REQUIRED match key (parent path params
            // like page_id) — the same shape that generates <Name><Op>Match,
            // so the example always type-checks.
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `{ ${matchItems.map((it: any) =>
                `${jsKey(it.name)}: ${exampleValue(ent, ent.op && ent.op[opname], it.name,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(', ')} }`
              : ''
            Content(`\`\`\`ts
const result = await client.${ent.Name}().${opname}(${arg})
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`ts
const results = await client.${ent.Name}().${opname}(${listMatchArg(LANG, ent)})
\`\`\`

`)
          }
          else if ('create' === opname) {
            // Members come from the SAME shape that generates
            // <Name>CreateData (every required member appears), each with a
            // type-correct example VALUE via exampleValue — a `name: /* type */`
            // comment is not a value and yields invalid TS (TS1109).
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`ts
const result = await client.${ent.Name}().create({
`)
            createItems.map((it: any) => {
              Content(`  ${jsKey(it.name)}: ${exampleValue(ent, ent.op && ent.op.create, it.name, 'example_' + it.name)},
`)
            })
            Content(`})
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            // The id key plus every REQUIRED data member — the same shape
            // that generates <Name>UpdateData — then the patch-fields note.
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `  ${jsKey(it.name)}: ${exampleValue(ent, ent.op && ent.op[opname], it.name,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '  // ')

            Content(`\`\`\`ts
const result = await client.${ent.Name}().${opname}({
${updateLines}})
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], {
              tier: codecTier(target),
              feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
              values: 'a `Buffer`, `Uint8Array`, `ArrayBuffer`, `Blob`, stream or string',
              once: 'a stream',
              source: 'a source made by `client.binary.bytes(data, { name, type })`, a `Blob` or a `File`',
            })
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })

      // Common methods
      Content(`### Common Methods

#### \`data(data?: object)\`

Get or set the entity data. When called with data, sets the entity's
internal data and returns the current data. When called without
arguments, returns a copy of the current data.

#### \`match(match?: object)\`

Get or set the entity match criteria. Works the same as \`data()\`.

#### \`make()\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance with the same client and
options.

#### \`client()\`

Return the parent \`${model.Name}SDK\` instance.

#### \`entopts()\`

Return a copy of the entity options.

`)
    })


    ReadmeRefOptions({ target })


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
        const options = optionLines(quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'true']),
          off.map((f: any) => f.name)), jsObject)
        Content(`

${activationNote(off)}

\`\`\`ts
const client = new ${model.Name}SDK(${jsObject(options, '')})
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
