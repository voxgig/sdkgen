
import { cmp, each, Content, codecTier, canonToType, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, matchExampleItems, requestExampleItems, featureDocs, fact, clientOptions, requiredItems, entityClassName, entityCollection } from '@voxgig/sdkgen'
import { ReadmeRefFeatures, ReadmeRefFiles, ReadmeRefOptions, ReadmeRefServers } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { swiftVarName, swiftListMatch, swiftString } from './utility_swift'
import { fileLang } from './fileexample_swift'


// Type names come from the shared canonToType 'swift' column (single source of truth).

// A type-correct Swift `Value` literal for a field's canonical type.
function swiftLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return '.null'
  if ('INTEGER' === k) return '.int(1)'
  if ('NUMBER' === k) return '.double(1.0)'
  if ('BOOLEAN' === k) return '.bool(true)'
  if ('ARRAY' === k) return '.list([])'
  if ('OBJECT' === k) return '.map(VMap())'
  return `.string(${swiftString(placeholder)})`
}


const LIST_ALL = ' The match is optional — call `list(nil, nil)` to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load(reqmatch, ctrl) throws -> Value',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data()` reads, as a native `Value` that `asNative as? Entity` unwraps, and throws on error.',
  },
  list: {
    sig: 'list(reqmatch, ctrl) throws -> Value',
    returns: 'a `Value` list of entities, one per record',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns a `Value` list of entities, one per record, and throws on error.',
  },
  create: {
    sig: 'create(reqdata, ctrl) throws -> Value',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and throws on error.',
  },
  update: {
    sig: 'update(reqdata, ctrl) throws -> Value',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and throws on error.',
  },
  patch: {
    sig: 'patch(reqdata, ctrl) throws -> Value',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and throws on error.',
  },
  remove: {
    sig: 'remove(reqmatch, ctrl) throws -> Value',
    returns: 'the removed entity',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, and throws on error.',
  },
}



const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const SDK = model.const.Name + 'SDK'
  const MODULE = model.const.Name + 'Sdk'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## ${SDK}

### Constructor

`)

    const OPTION_KIND: Record<string, string> = { string: 'String', map: 'VMap', list: 'VList' }
    const optionRows = clientOptions(model)
      .map((o: any) => '| `options["' + o.name + '"]` | `' + OPTION_KIND[o.kind] + '` | ' + o.desc + ' |\n').join('')

    Content(`\`\`\`swift
import ${MODULE}

let client = ${SDK}(options)
\`\`\`

Create a new SDK client instance. \`options\` is a \`VMap\` of \`Value\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`VMap\` | SDK configuration options. |
${optionRows}
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${SDK}.testSDK(testopts, sdkopts)\`

Create a test client with mock features active. Both arguments may be \`nil\`.

\`\`\`swift
let client = ${SDK}.testSDK(nil, nil)
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${ent.Name}(entopts)\`

Create a new \`${ent.Name}\` entity instance, typed as \`${model.const.Name}EntityBase\`; a cast to
\`${entityClassName(ent, entityCollection(model))}\` reaches the methods only that class declares.
Pass \`nil\` for none. Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`optionsMap() -> VMap\`

Return a deep copy of the current SDK options.

#### \`getUtility() -> Utility\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs) -> VMap\`

Make a direct HTTP request to any API endpoint. Returns a result \`VMap\`
with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure).
This escape hatch never throws — branch on \`result.entries["ok"]\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`String\` | URL path with optional \`{param}\` placeholders. |
| \`fetchargs["method"]\` | \`String\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`VMap\` | Path parameter values. |
| \`fetchargs["query"]\` | \`VMap\` | Query string parameters. |
| \`fetchargs["headers"]\` | \`VMap\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`Value\` | Request body (maps are JSON-serialized). |

**Returns:** \`VMap\`

#### \`prepare(fetchargs) throws -> VMap\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and throws on error.

`)


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field.
      const idF = entityIdField(ent)
      // Sanitise the local variable name — swiftVarName guards Swift keywords.
      const eVar = swiftVarName(ent.name)
      const accessor = ent.Name

      Content(`
---

## ${ent.Name}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`swift
let ${eVar} = client.${accessor}()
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
          Content(`| \`${field.n}\` | \`${canonToType(field.t, 'swift').replace(/\|/g, '\\|')}\` | ${req} | ${desc} |
`)
        })

        Content(`
`)

        // Field operations breakdown
        const hasFieldOps = fields.some((f: any) => f.op && Object.keys(f.op).length > 0)
        if (hasFieldOps) {
          const opcols = ['load', 'list', 'create', 'update', 'patch', 'remove']
            .filter((op: string) => opnames.includes(op))
          Content(`### Field Usage by Operation

| Field | ${opcols.join(' | ')} |
| --- | ${opcols.map(() => '---').join(' | ')} |
`)
          each(fields, (field: any) => {
            const fops = field.op || {}
            const cols = opcols.map((op: string) => {
              const fop = fops[op]
              if (null == fop) return '-'
              if (fop.active === false) return '-'
              return 'Yes'
            })
            Content(`| \`${field.n}\` | ${cols.join(' | ')} |
`)
          })

          Content(`
`)
        }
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
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `VMap([${matchItems.map((it: any) =>
                `(${swiftString(it.name)}, ${swiftLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)})`).join(', ')}])`
              : 'nil'
            Content(`\`\`\`swift
let result = try client.${accessor}().${opname}(${arg}, nil)
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`swift
let results = try client.${accessor}().list(${swiftListMatch(ent)}, nil)
for item in results.asList?.items ?? [] {
    if let entity = item.asNative as? Entity {
        print(entity.data())
    }
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`swift
let result = try client.${accessor}().create(VMap([
`)
            createItems.map((it: any, i: number) => {
              const comma = i < createItems.length - 1 ? ',' : ''
              Content(`    (${swiftString(it.name)}, ${swiftLit(it.type, 'example_' + it.name)})${comma}  // ${canonToType(it.type, 'swift')}
`)
            })
            Content(`]), nil)
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any, i: number) => {
              const comma = i < updateItems.length - 1 ? ',' : ''
              return `    (${swiftString(it.name)}, ${swiftLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)})${comma}\n`
            }).join('')

            Content(`\`\`\`swift
let result = try client.${accessor}().${opname}(VMap([
${updateLines}]), nil)
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], {
              tier: codecTier(target),
              values: 'a `String`, or `Data` or `[UInt8]` as a `.nat` value',
              source: 'a source made by `BinarySource.bytes(data, name: name, type: type)`, as a `.nat` value',
              feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
            })
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })


      // Common methods
      Content(`### Common Methods

#### \`data(newdata?) -> Value\`

Get or set the entity data.

#### \`matchv(newmatch?) -> Value\`

Get or set the entity match criteria.

#### \`make() -> Entity\`

Create a new \`${ent.Name}\` entity instance with the same options.

#### \`getName() -> String\`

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

      Content(`

Features are activated via the \`feature\` option:

`)

      Content(`\`\`\`swift
let feature = VMap()
`)
      activeFeatures.map((f: any) => {
        Content(`feature.entries["${f.name}"] = .map([("active", .bool(true))])
`)
      })
      Content(`let options = VMap()
options.entries["feature"] = .map(feature)
let client = ${SDK}(options)
\`\`\`

`)
      ReadmeRefFeatures({ target })
    }

  })
})


export {
  ReadmeRef
}
