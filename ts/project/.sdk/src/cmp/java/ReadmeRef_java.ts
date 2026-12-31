
import { cmp, each, Content, codecTier, canonToType, canonKey, File, isAuthActive, entityIdField, entityOps, bodyNote, matchExampleItems, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { javaVarName, javaPackage, javaListMatch, javaLit, javaOptionMap, quickClient, quickOptions } from './utility_java'
import { fileLang } from './fileexample_java'

import { LANG, javaMap, javaMapItems, javaMapOf, javaAccessor } from './Language_java'


// Type names come from the shared canonToType 'java' column (single source of truth).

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

    const listed = 0 === optionDocs(model, [], target).length ? '' :
      ', listed under [Client options](#client-options)'

    Content(`\`\`\`java
import java.util.List;
import java.util.Map;
import ${javaPackage(model)}.core.${SDK};
import ${javaPackage(model)}.core.SdkEntity;

${SDK} client = new ${SDK}(options);
\`\`\`

Create a new SDK client instance. \`options\` is a \`Map<String, Object>\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`Map\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`${SDK}.testSDK(testopts, sdkopts)\`

Create a test client with mock features active. Both arguments may be \`null\`.

\`\`\`java
${SDK} client = ${SDK}.testSDK(null, null);
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${javaAccessor(ent.name)}(entopts)\`

Create a new \`${ent.Name}\` entity instance (returns \`SdkEntity\`). Pass
\`null\` for none. Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options() -> Map\`

Return a deep copy of the current SDK options.

#### \`getUtility() -> Utility\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs) -> Map\`

Make a direct HTTP request to any API endpoint. Returns a result
\`Map<String, Object>\` with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or
\`err\` on failure). This escape hatch never raises — branch on
\`result.get("ok")\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`String\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`fetchargs["method"]\` | \`String\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`Map\` | Path parameter values. |
| \`fetchargs["query"]\` | \`Map\` | Query string parameters, added after a query in the path. |
| \`fetchargs["headers"]\` | \`Map\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`Object\` | Request body (maps are JSON-serialized). |

**Returns:** \`Map<String, Object>\`

#### \`prepare(fetchargs) -> Map\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and raises on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data()`', direct: '`direct()`' })

    ReadmeRefValues({
      target,
      forms: [
        ['a date, a time or a duration of `java.time`, a `Date` or a `Calendar`', 'its ISO 8601 text'],
        ['an enum, a `UUID`, a `URI` or a `Character`', 'its text'],
        ['an array, a `Set` or another collection', 'a list'],
        ['a map whose keys are not text', 'an object, with each key as text'],
        ['a record', 'an object that holds its components by name'],
        ['an object with a `toString` method of its own, in a path, a query, a header or a cookie', 'its text'],
        ['an `Optional`', 'its value, or null'],
      ],
      formless: 'an object of a class of your own',
      direct: '`direct()`',
      names: 'a map, an `HttpHeaders` or a list of pairs',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field.
      const idF = entityIdField(ent)
      // Sanitise the local variable name — javaVarName guards Java keywords.
      const eVar = javaVarName(ent.name)
      const accessor = javaAccessor(ent.name)

      Content(`
---

## ${ent.Name}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`java
SdkEntity ${eVar} = client.${accessor}(null);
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
        values: 'a `byte[]`, a `String` or an `InputStream`',
        once: 'an `InputStream`',
        source: 'a source made by `client.binary.bytes(data, name, type)`',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const items = javaMapItems(args)
          const map = javaMap(items.length)
          const arg = `${map.open}
${items.map((it: any) => '    ' + map.pair(`${JSON.stringify(it.name)}, ${javaLit(it.type, it.text)}`)).join(',\n')}
)`
          return 'list' === op ? `List<?> results = (List<?>) client.${accessor}(null).list(${arg}, null);
for (Object item : results) {
    System.out.println(((SdkEntity) item).data());
}` : `Object result = client.${accessor}(null).${op}(${arg}, null);`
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
            const matchItems = javaMapItems(matchExampleItems(ent, opname, idF))
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? javaMapOf(matchItems.map((it: any) =>
                `${JSON.stringify(it.name)}, ${javaLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`))
              : 'null'
            Content(`\`\`\`java
Object result = client.${accessor}(null).${opname}(${arg}, null);
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`java
List<?> results = (List<?>) client.${accessor}(null).list(${javaListMatch(ent)}, null);
for (Object item : results) {
    System.out.println(((SdkEntity) item).data());
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = javaMapItems(requestExampleItems(ent, 'create'))
              .filter((it: any) => !it.optional)
            const createMap = javaMap(createItems.length)
            Content(`\`\`\`java
Object result = client.${accessor}(null).create(${createMap.open}
`)
            createItems.map((it: any, i: number) => {
              const comma = i < createItems.length - 1 ? ',' : ''
              Content(`    ${createMap.pair(`${JSON.stringify(it.name)}, ${javaLit(it.type, 'example_' + it.name)}`)}${comma}  // ${canonToType(it.type, LANG)}
`)
            })
            Content(`), null);
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = javaMapItems(requestExampleItems(ent, opname))
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateMap = javaMap(updateItems.length)
            const updateLines = updateItems.map((it: any, i: number) => {
              const comma = i < updateItems.length - 1 ? ',' : ''
              return `    ${updateMap.pair(`${JSON.stringify(it.name)}, ${javaLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)}`)}${comma}\n`
            }).join('')

            Content(`\`\`\`java
Object result = client.${accessor}(null).${opname}(${updateMap.open}
${updateLines}), null);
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

#### \`data(newdata...) -> Object\`

Get or set the entity data.

#### \`match(newmatch...) -> Object\`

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

      const off = activeFeatures.filter((f: any) => !f.on)
      if (0 < off.length) {
        const auth = fact(model.main[KIT], 'auth')
        const options = optionLines(quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'true']),
          off.map((f: any) => f.name)), javaOptionMap)
        Content(`

${activationNote(off)}

\`\`\`java
${quickClient(model, options).trimEnd()}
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
