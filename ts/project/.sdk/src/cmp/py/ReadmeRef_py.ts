
import { cmp, each, Content, codecTier, canonToType, canonKey, canonScalarKey, File, isAuthActive, entityIdField, safeVarName, exampleVarName, entityOps, bodyNote, fieldsComment, listMatchArg, entityClassName, entityCollection, matchExampleItems, litString, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { pyObject, quickOptions } from './utility_py'
import { fileLang } from './fileexample_py'

import { LANG, pyAccessor } from './Language_py'


// A type-correct, JSON-serialisable Python literal — never an Ellipsis (`...`),
// which is not JSON-serialisable when a create body is executed by the doc
// test. Strings render the quoted placeholder.
function pyLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'None'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'True'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return litString(LANG, placeholder)
}


const LIST_ALL = ' The match is optional — call `list()` with no argument to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load(reqmatch, ctrl=None) -> EntyClass',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data_get()` reads, and raises on error.',
  },
  list: {
    sig: 'list(reqmatch=None, ctrl=None) -> list[EntyClass]',
    returns: 'a list of entities, one per record',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns a list of entities, one per record, and raises on error.',
  },
  create: {
    sig: 'create(reqdata, ctrl=None) -> EntyClass',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and raises on error.',
  },
  update: {
    sig: 'update(reqdata, ctrl=None) -> EntyClass',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and raises on error.',
  },
  patch: {
    sig: 'patch(reqdata, ctrl=None) -> EntyClass',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and raises on error.',
  },
  remove: {
    sig: 'remove(reqmatch, ctrl=None) -> EntyClass',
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

    Content(`\`\`\`python
from ${model.const.Name.toLowerCase()}_sdk import ${model.const.Name}SDK

client = ${model.const.Name}SDK(options)
\`\`\`

Create a new SDK client instance.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`dict\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${model.const.Name}SDK.test(testopts=None, sdkopts=None)\`

Create a test client with mock features active. Both arguments may be \`None\`.

\`\`\`python
client = ${model.const.Name}SDK.test()
\`\`\`

`)


    Content(`
### Instance Methods

`)


    publishedEntities.map((ent: any) => {
      Content(`#### \`${ent.Name}(data=None)\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance. Pass \`None\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options -> dict\`

A property: a deep copy of the current SDK options, made on each read.

#### \`get_utility() -> Utility\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs=None) -> dict\`

Make a direct HTTP request to any API endpoint. Returns a result \`dict\` with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This escape hatch never raises — branch on \`result["ok"]\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`str\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`fetchargs["method"]\` | \`str\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`dict\` | Path parameter values. |
| \`fetchargs["query"]\` | \`dict\` | Query string parameters, added after a query in the path. |
| \`fetchargs["headers"]\` | \`dict\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`any\` | Request body (dicts are JSON-serialized). |

**Returns:** \`result_dict\`

#### \`prepare(fetchargs=None) -> dict\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and raises on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data_get()`', direct: '`direct()`' })

    ReadmeRefValues({
      target,
      forms: [
        ['a `date`, a `datetime` or a `time`', 'its ISO 8601 text'],
        ['an `Enum`', 'its value'],
        ['a `UUID`, an address of `ipaddress` or a URL that `urlsplit` gives', 'its text'],
        ['a tuple, a `set`, a `range` or another iterable', 'a list'],
        ['a mapping of another type, or a dict whose keys are not text', 'an object, with each key as text'],
        ['a dataclass, or a model of `pydantic` or `attrs`', 'an object that holds its fields'],
        ['an object with a `__str__` method of its own, in a path, a query, a header or a cookie', 'its text'],
        ['a `Decimal`, in a body', 'a number, where one holds the same value'],
      ],
      map: 'a dict',
      formless: '`bytes`, a `Path` or a `Decimal` with more digits than a number holds',
      direct: '`direct()`',
      names: 'a dict, any other mapping or a list of pairs',
    })


    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field, in
      // which case load/remove match on no argument and update omits the id.
      const idF = entityIdField(ent)
      // Sanitise the local variable name — an entity whose lowercased name is
      // a Python keyword (e.g. `class`) would otherwise emit uncompilable code.
      const eVar = exampleVarName(ent.name, LANG)

      Content(`
---

## ${entityClassName(ent, entityCollection(model))}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`python
${eVar} = client.${pyAccessor(ent.Name)}()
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
        values: '`bytes`, `bytearray`, `memoryview`, a `str` or a file object',
        once: 'a file object',
        source: 'a source made by `client.binary.bytes(data, {"name": name, "type": media_type})`',
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const arg = `{
${args.map((it) => `    ${litString(LANG, it.name)}: ${pyLit(it.type, it.text)},\n`).join('')}}`
          return 'list' === op ? `results = client.${pyAccessor(ent.Name)}().list(${arg})
for ${eVar} in results:
    print(${eVar}.data_get())` :
            `result = client.${pyAccessor(ent.Name)}().${op}(${arg})`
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
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig.replace('EntyClass', entityClassName(ent, entityCollection(model)))}\`

${desc}

`)

          // Show example. Entity ops return the ENTITY and raise on
          // error; direct() is the only method that returns a result dict.
          if ('load' === opname || 'remove' === opname) {
            // The id key plus every REQUIRED match key (parent path params
            // like page_id) — the same shape the runtime resolves path
            // params from, so the example always works.
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `{${matchItems.map((it: any) =>
                `${litString(LANG, it.name)}: ${pyLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(', ')}}`
              : ''
            Content(`\`\`\`python
result = client.${pyAccessor(ent.Name)}().${opname}(${arg})
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`python
results = client.${pyAccessor(ent.Name)}().list(${listMatchArg(LANG, ent)})
for ${eVar} in results:
    print(${eVar}.data_get())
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
            Content(`\`\`\`python
result = client.${pyAccessor(ent.Name)}().create({
`)
            createItems.map((it: any) => {
              Content(`    ${litString(LANG, it.name)}: ${pyLit(it.type, 'example_' + it.name)},  # ${canonToType(it.type, LANG)}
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
              `    ${litString(LANG, it.name)}: ${pyLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    # ')

            Content(`\`\`\`python
result = client.${pyAccessor(ent.Name)}().${opname}({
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

#### \`data_get() -> dict\`

Get the entity data.

#### \`data_set(data)\`

Set the entity data.

#### \`match_get() -> dict\`

Get the entity match criteria.

#### \`match_set(match)\`

Set the entity match criteria.

#### \`make() -> Entity\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance with the same options.

#### \`get_name() -> str\`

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
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'True']),
          off.map((f: any) => f.name)), pyObject)
        Content(`

${activationNote(off)}

\`\`\`python
client = ${model.const.Name}SDK(${pyObject(options, '')})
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
