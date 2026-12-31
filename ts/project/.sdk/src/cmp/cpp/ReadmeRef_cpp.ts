
import { cmp, each, Content, codecTier, canonToType, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, matchExampleItems, requestExampleItems, entityCollection, featureDocs, fact, optionDocs, requiredItems, activationNote } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cppListMatch, cppEscape, quickClient, quickOptions } from './utility_cpp'
import { fileLang } from './fileexample_cpp'

import { LANG, cppAccessor, cppClassName } from './Language_cpp'


// Type names come from the shared canonToType 'cpp' column (single source of truth).

// A type-correct C++ literal for a field's canonical type.
function cppLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value(nullptr)'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value(1)'
  if ('BOOLEAN' === k) return 'Value(true)'
  if ('ARRAY' === k) return 'vlist()'
  if ('OBJECT' === k) return 'vmap()'
  return `Value("${cppEscape(placeholder)}")`
}


const LIST_ALL = ' The match is optional — pass `Value::undef()` to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load(reqmatch, ctrl) -> SdkEntityPtr',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data()` reads, and throws on error.',
  },
  list: {
    sig: 'list(reqmatch, ctrl) -> std::vector<SdkEntityPtr>',
    returns: 'a list of entities',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns one entity per record and throws on error.',
  },
  create: {
    sig: 'create(reqdata, ctrl) -> SdkEntityPtr',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and throws on error.',
  },
  update: {
    sig: 'update(reqdata, ctrl) -> SdkEntityPtr',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and throws on error.',
  },
  patch: {
    sig: 'patch(reqdata, ctrl) -> SdkEntityPtr',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and throws on error.',
  },
  remove: {
    sig: 'remove(reqmatch, ctrl) -> SdkEntityPtr',
    returns: 'the removed entity',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, and throws on error.',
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

    const listed = 0 === optionDocs(model, ['extend', 'utility'], target).length ? '' :
      ', listed under [Client options](#client-options)'

    Content(`\`\`\`cpp
#include "core/sdk.hpp"

using namespace sdk;

auto client = std::make_shared<${model.const.Name}SDK>(options);
\`\`\`

Create a new SDK client instance. \`options\` is an \`sdk::Value\` map.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`Value\` | SDK configuration options (a map)${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${model.const.Name}SDK::testSDK(testopts, sdkopts)\`

Create a test client with mock features active. Both arguments may be
\`Value::undef()\`; a no-arg overload is also provided.

\`\`\`cpp
auto client = ${model.const.Name}SDK::testSDK();
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      const acc = cppAccessor(ent.name)
      Content(`#### \`${acc}(entopts = Value::undef()) -> std::shared_ptr<${cppClassName(ent, entityCollection(model))}>\`

Create a new \`${cppClassName(ent, entityCollection(model))}\` instance bound to this client.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options() -> Value\`

Return a deep copy of the current SDK options.

#### \`getUtility() -> UtilityPtr\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs) -> Value\`

Make a direct HTTP request to any API endpoint. Returns a result \`Value\` with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This escape hatch never throws — branch on \`getp(result, "ok")\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`std::string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`fetchargs["method"]\` | \`std::string\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`Value\` | Path parameter values. |
| \`fetchargs["query"]\` | \`Value\` | Query string parameters, added after a query in the path. |
| \`fetchargs["headers"]\` | \`Value\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`Value\` | Request body (maps are JSON-serialized). |

**Returns:** \`Value\` (result map)

#### \`prepare(fetchargs) -> Value\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and throws on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data()`', direct: '`direct()`' })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field.
      const idF = entityIdField(ent)
      const acc = cppAccessor(ent.name)

      Content(`
---

## ${cppClassName(ent, entityCollection(model))}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`cpp
auto ${acc} = client->${acc}();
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


      const bodyWords = (opname: string) => ({
        tier: codecTier(target),
        values: 'a `std::string` holding the bytes',
        source: 'a source made by `binary::bytes(data, name, type)` beside the data, ' +
          'through `' + opname + 'With(data, sources, ctrl)`',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const arg = `vmap({
${args.map((it) => `    {"${cppEscape(it.name)}", ${cppLit(it.type, it.text)}},\n`).join('')}})`
          return 'list' === op ? `std::vector<SdkEntityPtr> results = client->${acc}()->list(${arg}, Value::undef());
for (const auto& ${acc} : results) {
  std::cout << Struct::jsonify(${acc}->data()) << std::endl;
}` : `SdkEntityPtr result = client->${acc}()->${op}(${arg}, Value::undef());
std::cout << Struct::jsonify(result->data()) << std::endl;`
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
              ? `vmap({${matchItems.map((it: any) =>
                `{"${cppEscape(it.name)}", ${cppLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}}`).join(', ')}})`
              : 'Value::undef()'
            Content(`\`\`\`cpp
SdkEntityPtr result = client->${acc}()->${opname}(${arg}, Value::undef());
std::cout << Struct::jsonify(result->data()) << std::endl;
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`cpp
std::vector<SdkEntityPtr> results = client->${acc}()->list(${cppListMatch(ent)}, Value::undef());
for (const auto& ${acc} : results) {
  std::cout << Struct::jsonify(${acc}->data()) << std::endl;
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`cpp
SdkEntityPtr result = client->${acc}()->create(vmap({
`)
            createItems.map((it: any) => {
              Content(`    {"${cppEscape(it.name)}", ${cppLit(it.type, 'example_' + it.name)}},  // ${canonToType(it.type, LANG)}
`)
            })
            Content(`}), Value::undef());
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `    {"${cppEscape(it.name)}", ${cppLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)}},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    // ')

            Content(`\`\`\`cpp
SdkEntityPtr result = client->${acc}()->${opname}(vmap({
${updateLines}}), Value::undef());
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], bodyWords(opname))
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })

      // Common methods
      Content(`### Common Methods

#### \`data(arg = Value::undef()) -> Value\`

Get the entity data (no argument) or set it (with a map argument).

#### \`match(arg = Value::undef()) -> Value\`

Get the entity match criteria (no argument) or set it (with a map argument).

#### \`make() -> EntityPtr\`

Create a new \`${cppClassName(ent, entityCollection(model))}\` instance with the same options.

#### \`getName() -> std::string\`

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
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'Value(true)']),
          off.map((f: any) => f.name))
        Content(`

${activationNote(off)}

\`\`\`cpp
${quickClient(model, options, auth.refuses, auth.refuses && auth.secret, true)}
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
