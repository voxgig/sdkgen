
import { cmp, each, Content, codecTier, canonToType, canonKey, File, isAuthActive, entityIdField, entityOps, bodyNote, javaMap, javaMapOf, matchExampleItems, javaMapItems, requestExampleItems, featureDocs, fact, clientOptions, requiredItems } from '@voxgig/sdkgen'
import { ReadmeRefFeatures, ReadmeRefFiles, ReadmeRefOptions, ReadmeRefServers } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { scalaVarName, scalaPackage, scalaListMatch, scalaLit } from './utility_scala'
import { fileLang } from './fileexample_scala'


// Type names come from the shared canonToType 'scala' column (single source of truth).

const LIST_ALL = ' The match is optional — call `list(null, null)` to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'load(reqmatch, ctrl) -> Object',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `data()` reads, and raises on error.',
  },
  list: {
    sig: 'list(reqmatch, ctrl) -> Object',
    returns: 'a list of entities, one per record',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns a list of entities, one per record, and raises on error.',
  },
  create: {
    sig: 'create(reqdata, ctrl) -> Object',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and raises on error.',
  },
  update: {
    sig: 'update(reqdata, ctrl) -> Object',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and raises on error.',
  },
  patch: {
    sig: 'patch(reqdata, ctrl) -> Object',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and raises on error.',
  },
  remove: {
    sig: 'remove(reqmatch, ctrl) -> Object',
    returns: 'the removed entity',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, and raises on error.',
  },
}



const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## ${SDK}

### Constructor

`)

    const OPTION_KIND: Record<string, string> = { string: 'String', map: 'Map', list: 'List' }
    const optionRows = clientOptions(model)
      .map((o: any) => '| `options["' + o.name + '"]` | `' + OPTION_KIND[o.kind] + '` | ' + o.desc + ' |\n').join('')

    Content(`\`\`\`scala
import ${scalaPackage(model)}.core.${SDK}
import ${scalaPackage(model)}.core.SdkEntity

val client = new ${SDK}(options)
\`\`\`

Create a new SDK client instance. \`options\` is a \`java.util.Map[String, Object]\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`Map\` | SDK configuration options. |
${optionRows}
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${SDK}.testSDK(testopts, sdkopts)\`

Create a test client with mock features active. Both arguments may be \`null\`.

\`\`\`scala
val client = ${SDK}.testSDK(null, null)
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${scalaVarName(ent.name)}(entopts)\`

Create a new \`${ent.Name}\` entity instance (returns \`SdkEntity\`). Pass
\`null\` for none. Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`optionsMap() -> Map\`

Return a deep copy of the current SDK options.

#### \`getUtility() -> Utility\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs) -> Map\`

Make a direct HTTP request to any API endpoint. Returns a result
\`java.util.Map[String, Object]\` with \`ok\`, \`status\`, \`headers\`,
\`data\`, and \`text\` (or \`err\` on failure). This escape hatch never raises — branch on
\`result.get("ok")\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`String\` | URL path with optional \`{param}\` placeholders. |
| \`fetchargs["method"]\` | \`String\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`Map\` | Path parameter values. |
| \`fetchargs["query"]\` | \`Map\` | Query string parameters. |
| \`fetchargs["headers"]\` | \`Map\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`Object\` | Request body (maps are JSON-serialized). |

**Returns:** \`java.util.Map[String, Object]\`

#### \`prepare(fetchargs) -> Map\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and raises on error.

`)


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field.
      const idF = entityIdField(ent)
      // Sanitise the local variable name — scalaVarName guards Scala keywords.
      const eVar = scalaVarName(ent.name)
      const accessor = scalaVarName(ent.name)

      Content(`
---

## ${ent.Name}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`scala
val ${eVar} = client.${accessor}(null)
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
          Content(`| \`${field.n}\` | \`${canonToType(field.t, 'scala').replace(/\|/g, '\\|')}\` | ${req} | ${desc} |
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
            const matchItems = javaMapItems(matchExampleItems(ent, opname, idF))
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? javaMapOf(matchItems.map((it: any) =>
                `${JSON.stringify(it.name)}, ${scalaLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`), 'java.util.')
              : 'null'
            Content(`\`\`\`scala
val result = client.${accessor}(null).${opname}(${arg}, null)
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`scala
val results = client.${accessor}(null).list(${scalaListMatch(ent)}, null).asInstanceOf[java.util.List[SdkEntity]]
results.forEach(item => println(item.data()))
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = javaMapItems(requestExampleItems(ent, 'create'))
              .filter((it: any) => !it.optional)
            const createMap = javaMap(createItems.length, 'java.util.')
            Content(`\`\`\`scala
val result = client.${accessor}(null).create(${createMap.open}
`)
            createItems.map((it: any, i: number) => {
              const comma = i < createItems.length - 1 ? ',' : ''
              Content(`    ${createMap.pair(`${JSON.stringify(it.name)}, ${scalaLit(it.type, 'example_' + it.name)}`)}${comma}  // ${canonToType(it.type, 'scala')}
`)
            })
            Content(`), null)
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = javaMapItems(requestExampleItems(ent, opname))
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateMap = javaMap(updateItems.length, 'java.util.')
            const updateLines = updateItems.map((it: any, i: number) => {
              const comma = i < updateItems.length - 1 ? ',' : ''
              return `    ${updateMap.pair(`${JSON.stringify(it.name)}, ${scalaLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)}`)}${comma}\n`
            }).join('')

            Content(`\`\`\`scala
val result = client.${accessor}(null).${opname}(${updateMap.open}
${updateLines}), null)
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], {
              tier: codecTier(target),
              feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
              values: 'an `Array[Byte]`, a `String` or an `InputStream`',
              once: 'an `InputStream`',
              source: 'a source made by `BinarySource.bytes(data, name, mediaType)`',
            })
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })

      // Common methods
      Content(`### Common Methods

#### \`data(newdata*) -> Object\`

Get or set the entity data.

#### \`matchArgs(newmatch*) -> Object\`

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

      Content(`\`\`\`scala
val feature = new java.util.LinkedHashMap[String, Object]()
`)
      activeFeatures.map((f: any) => {
        Content(`feature.put("${f.name}", java.util.Map.of("active", true))
`)
      })
      Content(`val options = new java.util.LinkedHashMap[String, Object]()
options.put("feature", feature)
val client = new ${SDK}(options)
\`\`\`

`)
      ReadmeRefFeatures({ target })
    }

  })
})


export {
  ReadmeRef
}
