
import { cmp, each, Content, codecTier, canonToType, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, listMatchArg, matchExampleItems, litString, requestExampleItems, entityClassName, entityCollection, featureDocs, fact, optionDocs, requiredItems, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { phpOptionArray, quickOptions } from './utility_php'
import { fileLang } from './fileexample_php'

import { LANG, phpEntityAccessor } from './Language_php'


// A type-correct, executable PHP literal for a param: numeric/boolean/array
// params render a typed literal; strings render the quoted placeholder (the
// doc test EXECUTES runnable blocks, so a comment placeholder would not
// parse).
function phpLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k || 'OBJECT' === k) return '[]'
  return litString(LANG, placeholder)
}


const LIST_ALL = ' (call with no argument to list all).'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load(array|object $reqmatch, ?array $ctrl = null): mixed',
    returns: 'mixed — the entity; throws on error',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data_get()` reads, and throws on error.',
  },
  list: {
    sig: 'list(array|object|null $reqmatch = null, ?array $ctrl = null): mixed',
    returns: 'array — the entities, one per record; throws on error',
    desc: 'List entities matching the given criteria' + LIST_ALL + ' Returns an array of entities, one per record, and throws on error.',
  },
  create: {
    sig: 'create(array|object $reqdata, ?array $ctrl = null): mixed',
    returns: 'mixed — the created entity; throws on error',
    desc: 'Create a new entity with the given data. Returns the created entity and throws on error.',
  },
  update: {
    sig: 'update(array|object $reqdata, ?array $ctrl = null): mixed',
    returns: 'mixed — the updated entity; throws on error',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and throws on error.',
  },
  patch: {
    sig: 'patch(array|object $reqdata, ?array $ctrl = null): mixed',
    returns: 'mixed — the patched entity; throws on error',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and throws on error.',
  },
  remove: {
    sig: 'remove(array|object $reqmatch, ?array $ctrl = null): mixed',
    returns: 'mixed — the entity, marked as deleted; throws on error',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, and throws on error.',
  },
}



const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  // PHP class names ignore case, so Entity_php folds case when it names one.
  const className = (ent: any): string => entityClassName(ent, entityCollection(model), true)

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

    Content(`\`\`\`php
require_once __DIR__ . '/${model.const.Name.toLowerCase()}_sdk.php';

$client = new ${model.const.Name}SDK($options);
\`\`\`

Create a new SDK client instance.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`$options\` | \`array\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${model.const.Name}SDK::test($testopts = null, $sdkopts = null)\`

Create a test client with mock features active. Both arguments may be \`null\`.

\`\`\`php
$client = ${model.const.Name}SDK::test();
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${ent.Name}($data = null)\`

Create a new \`${className(ent)}\` instance. Pass \`null\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options: array\`

A readonly property: a copy of the SDK options as construction validated them.

#### \`get_utility(): ${model.const.Name}Utility\`

Return a copy of the SDK utility object.

#### \`direct(array $fetchargs = []): array\`

Make a direct HTTP request to any API endpoint. This is the raw-HTTP escape
hatch: it does **not** throw. It returns a result array
\`["ok" => bool, "status" => int, "headers" => array, "data" => mixed, "text" => string]\`, or
\`["ok" => false, "err" => \\Exception]\` on failure. Branch on \`$result["ok"]\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`$fetchargs["path"]\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`$fetchargs["method"]\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`$fetchargs["params"]\` | \`array\` | Path parameter values for \`{param}\` substitution. |
| \`$fetchargs["query"]\` | \`array\` | Query string parameters, added after a query in the path. |
| \`$fetchargs["headers"]\` | \`array\` | Request headers (merged with defaults). |
| \`$fetchargs["body"]\` | \`mixed\` | Request body (arrays are JSON-serialized). |
| \`$fetchargs["ctrl"]\` | \`array\` | Control options. |

**Returns:** \`array\` — the result dict (see above); never throws.

#### \`prepare(array $fetchargs = []): mixed\`

Prepare a fetch definition without sending the request. Returns the
\`$fetchdef\` array. Throws on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data_get()`', direct: '`direct()`' })

    ReadmeRefValues({
      target,
      forms: [
        ['a `DateTimeInterface`', 'its ISO 8601 text'],
        ['a backed enum', 'its value'],
        ['another enum', 'its name'],
        ['a generator, an `ArrayObject` or another `Traversable` with keys that count up from 0', 'a list'],
        ['any other `Traversable`', 'an object'],
        ['a `JsonSerializable`', 'what its `jsonSerialize()` returns'],
        ['an object with public properties', 'an object that holds them'],
        ['an object with a `__toString()` and no public properties', 'its text'],
        ['any object with a `__toString()`, in a path, a header or a cookie', 'its text'],
      ],
      map: 'an array with names',
      formless: 'a closure, a resource or text that is not UTF-8',
      direct: '`direct()`',
      names: 'an array with names, an object that holds them or a list of pairs',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field, in
      // which case load/remove match on no argument and update omits the id.
      const idF = entityIdField(ent)

      Content(`
---

## ${className(ent)}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`php
$${ent.name} = $client->${phpEntityAccessor(ent.Name)}();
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
        values: 'a string or a stream resource',
        once: 'a stream resource',
        source: "a source made by `$client->binary()->bytes($data, ['name' => $name, 'type' => $type])`",
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) =>
          `$${'list' === op ? 'results' : 'result'} = $client->${phpEntityAccessor(ent.Name)}()->${op}([
${args.map((it) => `  ${litString(LANG, it.name)} => ${phpLit(it.type, it.text)},\n`).join('')}]);`,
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
              ? `[${matchItems.map((it: any) =>
                `${litString(LANG, it.name)} => ${phpLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(', ')}]`
              : ''
            Content(`\`\`\`php
$result = $client->${phpEntityAccessor(ent.Name)}()->${opname}(${arg});
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`php
$results = $client->${phpEntityAccessor(ent.Name)}()->list(${listMatchArg(LANG, ent)});
\`\`\`

`)
          }
          else if ('create' === opname) {
            // Members come from the SAME shape the runtime validates
            // (opRequestShape): every required member must appear — including
            // a required id and parent keys like page_id.
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`php
$result = $client->${phpEntityAccessor(ent.Name)}()->create([
`)
            createItems.map((it: any) => {
              Content(`  ${litString(LANG, it.name)} => ${phpLit(it.type, 'example_' + it.name)}, // ${canonToType(it.type, LANG)}
`)
            })
            Content(`]);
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
              `  ${litString(LANG, it.name)} => ${phpLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '  // ')

            Content(`\`\`\`php
$result = $client->${phpEntityAccessor(ent.Name)}()->${opname}([
${updateLines}]);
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

#### \`data_get(): array\`

Get the entity data. Returns a copy of the current data.

#### \`data_set($data): void\`

Set the entity data.

#### \`match_get(): array\`

Get the entity match criteria.

#### \`match_set($match): void\`

Set the entity match criteria.

#### \`make(): ${className(ent)}\`

Create a new \`${className(ent)}\` instance with the same client and
options.

#### \`get_name(): string\`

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
        const options = optionLines(quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'true']),
          off.map((f: any) => f.name)), phpOptionArray)
        Content(`

${activationNote(off)}

\`\`\`php
$client = new ${model.const.Name}SDK(${phpOptionArray(options, '', '  ')});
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
