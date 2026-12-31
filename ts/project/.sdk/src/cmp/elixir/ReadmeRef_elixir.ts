
import { cmp, each, Content, codecTier, canonToType, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, entityCollection, exampleVarName, matchExampleItems, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, entityListVar, activationNote } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

// Type names come from the shared canonToType 'elixir' column (single source of truth).
import { elixirLit, elixirListArgs, elixirString, elixirOptions, quickOptions } from './utility_elixir'
import { fileLang } from './fileexample_elixir'

import { LANG, elixirAccessor } from './Language_elixir'


const LIST_ALL = ' The match is optional — call `list(entity)` to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, desc: string }> = {
  load: {
    sig: 'load(entity, reqmatch, ctrl \\\\ nil) :: entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data_get/1` reads, and raises on error.',
  },
  list: {
    sig: 'list(entity, reqmatch \\\\ nil, ctrl \\\\ nil) :: list()',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns a list of entities, one per record, and raises on error.',
  },
  create: {
    sig: 'create(entity, reqdata, ctrl \\\\ nil) :: entity',
    desc: 'Create a new entity with the given data. Returns the created entity and raises on error.',
  },
  update: {
    sig: 'update(entity, reqdata, ctrl \\\\ nil) :: entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and raises on error.',
  },
  patch: {
    sig: 'patch(entity, reqdata, ctrl \\\\ nil) :: entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and raises on error.',
  },
  remove: {
    sig: 'remove(entity, reqmatch, ctrl \\\\ nil) :: entity',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, and raises on error.',
  },
}



const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)


  File({ name: 'REFERENCE.md' }, () => {

    const optionKeys = 0 === optionDocs(model, [], target).length ? '' :
      'The keys `options` takes are listed under [Client options](#client-options).\n'

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## ${Name}

### Constructor

\`\`\`elixir
sdk = ${Name}.new(options)
\`\`\`

Create a new SDK client. \`options\` is a map, a keyword list or a struct value
node.

${optionKeys}`)

    ReadmeRefServers({ target })

    Content(`
### Constructors

#### \`${Name}.test(testopts \\\\ nil, sdkopts \\\\ nil)\`

Create a test client with mock features active. Both arguments may be \`nil\`.

\`\`\`elixir
sdk = ${Name}.test()
\`\`\`


### Functions

`)


    // Entity factory functions
    publishedEntities.map((ent: any) => {
      Content(`#### \`${Name}.${elixirAccessor(ent, entityCollection(model))}(client, entopts \\\\ nil)\`

Create a \`${Name}.Entity.${ent.Name}\` handle.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options(client) :: map()\`

Return a deep copy of the current SDK options.

#### \`get_utility(client) :: map()\`

Return the SDK utility node.

#### \`direct(client, fetchargs) :: map()\`

Make a direct HTTP request to any API endpoint. Returns a result node with
\`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This escape
hatch never raises — branch on \`Voxgig.Struct.getprop(result, "ok")\`.

**fetchargs keys:**

| Key | Type | Description |
| --- | --- | --- |
| \`path\` | \`String.t()\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`method\` | \`String.t()\` | HTTP method (default: \`"GET"\`). |
| \`params\` | \`map()\` | Path parameter values. |
| \`query\` | \`map()\` | Query string parameters, added after a query in the path. |
| \`headers\` | \`map()\` | Request headers (merged with defaults). |
| \`body\` | \`any()\` | Request body (maps are JSON-serialized). |

#### \`prepare(client, fetchargs) :: map()\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and raises
on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data_get/1`', direct: '`direct/2`' })

    ReadmeRefValues({
      target,
      forms: [
        ['an atom other than `nil`, `true` and `false`', 'its text'],
        ['a `Date`, a `Time`, a `NaiveDateTime`, a `DateTime` or a `Duration`', 'its ISO 8601 text'],
        ['another struct with a text form of its own, such as a `URI`', 'its text'],
        ['a tuple, a `MapSet` or a range', 'a list'],
        ['a map or a keyword list', 'an object, with each key as text'],
      ],
      formless: 'a function or a pid',
      direct: '`direct/2`',
      names: 'a map, a keyword list or a list of pairs',
      body: '`fetchargs` itself can be a keyword list. A list of binaries as its `body` is\n' +
        'iodata, so the text they form goes out.',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const EName = ent.Name
      const eVar = exampleVarName(ent.name, LANG)
      const eCall = elixirAccessor(ent, entityCollection(model))
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      const idF = entityIdField(ent)

      Content(`
---

## ${Name}.Entity.${EName}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`elixir
${eVar} = ${Name}.${eCall}(sdk)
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
        values: 'a binary',
        source: 'a source made by `' + Name + '.Binary.bytes(data, name: name, type: type)`',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) =>
          `${'list' === op ? entityListVar(eVar, LANG) : eVar} = ${Name}.Entity.${EName}.${op}(${eVar}, ${Name}.Helpers.deep(%{
${args.map((it) => `  ${elixirString(it.name)} => ${elixirLit(it.type, it.text)},\n`).join('')}}))`,
      })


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
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `${Name}.Helpers.deep(%{${matchItems.map((it: any) =>
                `${elixirString(it.name)} => ${elixirLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(', ')}})`
              : `${Name}.Helpers.deep(%{})`
            Content(`\`\`\`elixir
${eVar} = ${Name}.Entity.${EName}.${opname}(${eVar}, ${arg})
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`elixir
${entityListVar(eVar, LANG)} = ${Name}.Entity.${EName}.list(${eVar}${elixirListArgs(ent, Name)})
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`elixir
${eVar} = ${Name}.Entity.${EName}.create(${eVar}, ${Name}.Helpers.deep(%{
`)
            createItems.map((it: any) => {
              Content(`  ${elixirString(it.name)} => ${elixirLit(it.type, 'example_' + it.name)},  # ${canonToType(it.type, LANG)}
`)
            })
            Content(`}))
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `  ${elixirString(it.name)} => ${elixirLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '  # ')

            Content(`\`\`\`elixir
${eVar} = ${Name}.Entity.${EName}.${opname}(${eVar}, ${Name}.Helpers.deep(%{
${updateLines}}))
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


      // Common functions
      Content(`### Common Functions

#### \`data_get(entity) :: map()\`

Get the entity data.

#### \`data_set(entity, data)\`

Set the entity data.

#### \`match_get(entity) :: map()\`

Get the entity match criteria.

#### \`match_set(entity, match)\`

Set the entity match criteria.

#### \`make(entity) :: entity\`

Create a new \`${Name}.Entity.${EName}\` handle with the same options.

#### \`get_name(entity) :: String.t()\`

Return the entity name.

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
        const options = quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'true']),
          off.map((f: any) => f.name))
        Content(`

${activationNote(off)}

\`\`\`elixir
sdk = ${Name}.new(${Name}.Helpers.deep(${elixirOptions(options, '', 2)}))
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
