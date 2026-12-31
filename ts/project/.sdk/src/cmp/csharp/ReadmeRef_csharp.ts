
import { cmp, each, Content, codecTier, canonToType, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, matchExampleItems, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { csVarName, csListMatch, csLit, csStringLiteral, csOptionMap, quickClient, quickOptions } from './utility_csharp'
import { fileLang } from './fileexample_csharp'

import { LANG, csharpAccessor } from './Language_csharp'


// Type names come from the shared canonToType 'csharp' column (single source of truth).

const LIST_ALL = ' The match is optional — call `List(null)` to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'Load(reqmatch, ctrl = null) -> object?',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `Data()` reads, and raises on error.',
  },
  list: {
    sig: 'List(reqmatch, ctrl = null) -> object?',
    returns: 'a list of entities, one per record',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns a list of entities, one per record, and raises on error.',
  },
  create: {
    sig: 'Create(reqdata, ctrl = null) -> object?',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and raises on error.',
  },
  update: {
    sig: 'Update(reqdata, ctrl = null) -> object?',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and raises on error.',
  },
  patch: {
    sig: 'Patch(reqdata, ctrl = null) -> object?',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and raises on error.',
  },
  remove: {
    sig: 'Remove(reqmatch, ctrl = null) -> object?',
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


## ${model.const.Name}SDK

### Constructor

`)

    const listed = 0 === optionDocs(model, [], target).length ? '' :
      ', listed under [Client options](#client-options)'

    Content(`\`\`\`csharp
using ${model.const.Name}Sdk;
using Voxgig.Struct;

var client = new ${model.const.Name}SDK(options);
\`\`\`

Create a new SDK client instance. \`options\` is a
\`Dictionary<string, object?>\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`Dictionary\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${model.const.Name}SDK.TestSDK(testopts = null, sdkopts = null)\`

Create a test client with mock features active. Both arguments may be \`null\`.

\`\`\`csharp
var client = ${model.const.Name}SDK.TestSDK(null, null);
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${ent.Name}(entopts = null)\`

Create a new \`${ent.Name}\` entity instance (returns
\`${model.const.Name}EntityBase\`). Pass \`null\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`Options() -> Dictionary\`

Return a deep copy of the current SDK options.

#### \`GetUtility() -> Utility\`

Return a copy of the SDK utility object.

#### \`Direct(fetchargs = null) -> Dictionary\`

Make a direct HTTP request to any API endpoint. Returns a result
\`Dictionary<string, object?>\` with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\`
(or \`err\` on failure). This escape hatch never raises — branch on
\`result["ok"]\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`fetchargs["method"]\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`Dictionary\` | Path parameter values. |
| \`fetchargs["query"]\` | \`Dictionary\` | Query string parameters, added after a query in the path. |
| \`fetchargs["headers"]\` | \`Dictionary\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`object?\` | Request body (dictionaries are JSON-serialized). |

**Returns:** \`Dictionary<string, object?>\`

#### \`Prepare(fetchargs = null) -> Dictionary\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and raises on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`Data()`', direct: '`Direct()`' })

    ReadmeRefValues({
      target,
      forms: [
        ['a `DateTime`, a `DateTimeOffset`, a `DateOnly` or a `TimeOnly`', 'its ISO 8601 text'],
        ['a `TimeSpan`, a `Guid`, a `Uri`, an `IPAddress` or a `char`', 'its text'],
        ['a `BigInteger`', 'a number, with every digit'],
        ['an enum', 'its number, or its name where the enum has a `JsonStringEnumConverter`'],
        ['an array, a `HashSet`, a tuple or another collection', 'a list'],
        ['a dictionary of any types, or a `NameValueCollection`', 'an object, with each key as text'],
        ['a record, an anonymous object or an object of another class', 'an object that holds its public properties'],
        ['an object whose type writes a `ToString` of its own, in a path, a header or a cookie', 'its text'],
      ],
      map: 'a dictionary',
      formless: 'a delegate or a stream',
      direct: '`Direct()`',
      names: 'a dictionary, an object, an `HttpRequestHeaders` or a list of pairs',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field.
      const idF = entityIdField(ent)
      // Sanitise the local variable name — csVarName guards C# keywords.
      const eVar = csVarName(ent.name)

      Content(`
---

## ${ent.Name}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`csharp
var ${eVar} = client.${csharpAccessor(ent.Name)}();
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
        values: 'a `byte[]`, a `string` or a `Stream`',
        once: 'a `Stream`',
        source: 'a source made by `BinarySource.Bytes(data, name, type)`',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const call = `client.${csharpAccessor(ent.Name)}().${op.charAt(0).toUpperCase() + op.slice(1)}(new Dictionary<string, object?>
{
${args.map((it) => `    [${csStringLiteral(it.name)}] = ${csLit(it.type, it.text)},\n`).join('')}})`
          return 'list' === op ? `var results = (List<object?>)${call}!;
foreach (var item in results)
{
    Console.WriteLine(StructUtils.Jsonify(((IEntity)item!).Data()));
}` : `var result = ${call};`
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
              ? `new Dictionary<string, object?> {${matchItems.map((it: any) =>
                ` [${csStringLiteral(it.name)}] = ${csLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(',')} }`
              : 'null'
            Content(`\`\`\`csharp
var result = client.${csharpAccessor(ent.Name)}().${opname.charAt(0).toUpperCase() + opname.slice(1)}(${arg});
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`csharp
var results = (List<object?>)client.${csharpAccessor(ent.Name)}().List(${csListMatch(ent)})!;
foreach (var item in results)
{
    Console.WriteLine(StructUtils.Jsonify(((IEntity)item!).Data()));
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`csharp
var result = client.${csharpAccessor(ent.Name)}().Create(new Dictionary<string, object?>
{
`)
            createItems.map((it: any) => {
              Content(`    [${csStringLiteral(it.name)}] = ${csLit(it.type, 'example_' + it.name)},  // ${canonToType(it.type, LANG)}
`)
            })
            Content(`});
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `    [${csStringLiteral(it.name)}] = ${csLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    // ')

            Content(`\`\`\`csharp
var result = client.${csharpAccessor(ent.Name)}().${'patch' === opname ? 'Patch' : 'Update'}(new Dictionary<string, object?>
{
${updateLines}});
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

#### \`Data(newdata = null) -> object?\`

Get or set the entity data.

#### \`Match(newmatch = null) -> object?\`

Get or set the entity match criteria.

#### \`Make() -> IEntity\`

Create a new \`${ent.Name}\` entity instance with the same options.

#### \`GetName() -> string\`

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
          off.map((f: any) => f.name)), (own) => csOptionMap(own, 0, () => true))
        Content(`

${activationNote(off)}

\`\`\`csharp
var client = ${quickClient(model, options)};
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
