
import { cmp, each, Content, codecTier, canonToType, canonKey, canonScalarKey, File, isAuthActive, entityIdField, safeVarName, exampleVarName, entityOps, bodyNote, fieldsComment, matchExampleItems, litString, requestExampleItems, entityClassName, entityCollection, featureDocs, fact, optionDocs, requiredItems, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { rbListArgs, rbObject, quickOptions } from './utility_rb'
import { fileLang } from './fileexample_rb'

import { LANG } from './Language_rb'


// A type-correct Ruby literal for a field's canonical type — the create body
// is EXECUTED by the doc test, so it must carry a real value per field.
// Strings render the quoted placeholder.
function rbLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return litString(LANG, placeholder)
}


const LIST_ALL = ' (call with no argument to list all).'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load(reqmatch, ctrl = nil) -> result',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data_get` reads, and raises on error.',
  },
  list: {
    sig: 'list(reqmatch = nil, ctrl = nil) -> Array',
    returns: 'Array of entities, one per record',
    desc: 'List entities matching the given criteria' + LIST_ALL + ' Returns an array of entities, one per record; `data_get` reads each record. Raises on error.',
  },
  create: {
    sig: 'create(reqdata, ctrl = nil) -> result',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and raises on error.',
  },
  update: {
    sig: 'update(reqdata, ctrl = nil) -> result',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and raises on error.',
  },
  patch: {
    sig: 'patch(reqdata, ctrl = nil) -> result',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and raises on error.',
  },
  remove: {
    sig: 'remove(reqmatch, ctrl = nil) -> result',
    returns: 'the removed entity',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, and raises on error.',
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


## ${model.Name}SDK

### Constructor

`)

    const listed = 0 === optionDocs(model, [], target).length ? '' :
      ', listed under [Client options](#client-options)'

    Content(`\`\`\`ruby
require_relative '${model.const.Name}_sdk'

client = ${model.const.Name}SDK.new(options)
\`\`\`

Create a new SDK client instance.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`Hash\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${model.const.Name}SDK.test(testopts = nil, sdkopts = nil)\`

Create a test client with mock features active. Both arguments may be \`nil\`.

\`\`\`ruby
client = ${model.const.Name}SDK.test
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${ent.Name}(data = nil)\`

Create a new \`${ent.Name}\` entity instance. Pass \`nil\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options -> Hash\`

Return a deep copy of the current SDK options, made on each call.

#### \`get_utility -> Utility\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs = {}) -> Hash\`

Make a direct HTTP request to any API endpoint. Returns a result hash
(\`{ "ok" => ..., "status" => ..., "data" => ..., "text" => ..., "err" => ... }\`); it
does not raise — inspect \`result["ok"]\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`String\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`fetchargs["method"]\` | \`String\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`Hash\` | Path parameter values for \`{param}\` substitution. |
| \`fetchargs["query"]\` | \`Hash\` | Query string parameters, added after a query in the path. |
| \`fetchargs["headers"]\` | \`Hash\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`any\` | Request body (hashes are JSON-serialized). |
| \`fetchargs["ctrl"]\` | \`Hash\` | Control options (e.g. \`{ "explain" => true }\`). |

**Returns:** \`Hash\`

#### \`prepare(fetchargs = {}) -> Hash\`

Prepare a fetch definition without sending the request. Accepts the
same parameters as \`direct()\`. Raises on error.

**Returns:** \`Hash\` (the fetch definition; raises on error)

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data_get`', direct: '`direct`' })

    ReadmeRefValues({
      target,
      forms: [
        ['a `Symbol` or a `URI`', 'its text'],
        ['a `Date`, a `DateTime` or a `Time`', 'its ISO 8601 text'],
        ['a `Set`, an `Enumerator` or another `Enumerable`', 'a list'],
        ['a `Range`, in a body', 'a list'],
        ['a hash whose keys are not text', 'an object, with each key as text'],
        ['a `Struct`, a `Data` or another object with a `to_hash` or a `to_h`', 'an object that holds its members'],
        ['an object with an `as_json` or a `to_json` of its own', 'what that gives'],
        ['an object with a `to_s` of its own, in a path, a query, a header or a cookie', 'its text'],
      ],
      map: 'a hash',
      formless: 'a `Pathname`, a `Rational` or a `Proc`',
      direct: '`direct`',
      names: 'a hash with text or symbol keys, another map or a list of pairs',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field, in
      // which case load/remove match on no argument and update omits the id.
      const idF = entityIdField(ent)
      // Sanitise the local variable name — an entity whose lowercased name is
      // a Ruby keyword (e.g. `self`) would otherwise emit uncompilable code.
      const eVar = exampleVarName(ent.name, LANG)

      Content(`
---

## ${entityClassName(ent, entityCollection(model))}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`ruby
${eVar} = client.${ent.Name}
\`\`\`

`)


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
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
        values: 'a `String`, or an IO that responds to `read`',
        once: 'an IO',
        source: 'a source made by `client.binary.bytes(data, { "name" => name, "type" => type })`',
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const arg = `{
${args.map((it) => `  ${litString(LANG, it.name)} => ${rbLit(it.type, it.text)},\n`).join('')}}`
          return 'list' === op ? `results = client.${ent.Name}.list(${arg})
results.each { |item| puts item.data_get }` :
            `result = client.${ent.Name}.${op}(${arg})`
        },
      })


      if (opnames.length > 0) {
        Content(`### Operations

`)

        opnames.map((opname: string) => {
          const info = OP_SIGNATURES[opname]
          if (!info) return
          const needs = requiredItems(ent, opname).map((it: any) => it.name)
          const desc = info.desc.replace(' The data must include the entity `id`.',
            null != idF && needs.includes(idF) ? ' The data must include the entity `' + idF + '`.' : '')
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : '.' + ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            // The id key plus every REQUIRED match key (parent path params
            // like page_id) — the same shape the runtime resolves path
            // params from, so the example always works.
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `{ ${matchItems.map((it: any) =>
                `${litString(LANG, it.name)} => ${rbLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(', ')} }`
              : ''
            Content(`\`\`\`ruby
result = client.${ent.Name}.${opname}(${arg})
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`ruby
results = client.${ent.Name}.list${rbListArgs(ent)}
results.each { |item| puts item.data_get }
\`\`\`

`)
          }
          else if ('create' === opname) {
            // Members come from the SAME shape the runtime validates
            // (opRequestShape): every required member must appear — including
            // a required id and parent keys like page_id — with a real,
            // executable literal (the doc test RUNS this block, so a comment
            // placeholder would break it).
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`ruby
result = client.${ent.Name}.create({
`)
            createItems.map((it: any) => {
              Content(`  ${litString(LANG, it.name)} => ${rbLit(it.type, 'example_' + it.name)}, # ${canonToType(it.type, LANG)}
`)
            })
            Content(`})
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            // The id key plus every REQUIRED data member — the same shape the
            // runtime validates — then the patch-fields note.
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `  ${litString(LANG, it.name)} => ${rbLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '  # ')

            Content(`\`\`\`ruby
result = client.${ent.Name}.${opname}({
${updateLines}})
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

      Content(`### Common Methods

#### \`data_get -> Hash\`

Get the entity data. Returns a copy of the current data.

#### \`data_set(data)\`

Set the entity data.

#### \`match_get -> Hash\`

Get the entity match criteria.

#### \`match_set(match)\`

Set the entity match criteria.

#### \`make -> Entity\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance with the same client and
options.

#### \`get_name -> String\`

Return the entity name.

`)
    })


    ReadmeRefOptions({ target })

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
          off.map((f: any) => f.name)), rbObject)
        Content(`

${activationNote(off)}

\`\`\`ruby
client = ${model.const.Name}SDK.new(${rbObject(options, '')})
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
