
import { cmp, each, Content, codecTier, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, matchExampleItems, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, activationNote } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cljListMatch, cljString, cljOptions, quickOptions } from './utility_clojure'
import { fileLang } from './fileexample_clojure'
import { clojureAccessor } from './Language_clojure'


// A type-correct Clojure literal for a field's canonical type.
function cljLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '(vs/jt)'
  if ('OBJECT' === k) return '(vs/jm)'
  return cljString(placeholder)
}


// A descriptive Clojure-ish type name (documentation hint, not a static type).
function cljType(type: any): string {
  const k = canonKey(type)
  if ('STRING' === k) return 'string'
  if ('INTEGER' === k) return 'long'
  if ('NUMBER' === k) return 'double'
  if ('BOOLEAN' === k) return 'boolean'
  if ('ARRAY' === k) return 'vector'
  if ('OBJECT' === k) return 'map'
  return 'any'
}


const LIST_ALL = ' The match is optional — call with `nil` to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: '(load ent reqmatch ctrl) -> entity',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `((:data-get ent))` reads, and raises on error.',
  },
  list: {
    sig: '(list ent reqmatch ctrl) -> vector',
    returns: 'a vector of entities, one per record',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns a vector of entities, one per record, and raises on error.',
  },
  create: {
    sig: '(create ent reqdata ctrl) -> entity',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Returns the created entity and raises on error.',
  },
  update: {
    sig: '(update ent reqdata ctrl) -> entity',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity and raises on error.',
  },
  patch: {
    sig: '(patch ent reqdata ctrl) -> entity',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity and raises on error.',
  },
  remove: {
    sig: '(remove ent reqmatch ctrl) -> entity',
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


## Client

### make-sdk

`)

    const optionKeys = 0 === optionDocs(model, [], target).length ? '' :
      'The keys `options` takes are listed under [Client options](#client-options).\n'

    Content(`\`\`\`clojure
(require '[sdk.api :as api]
         '[voxgig.struct :as vs])

(def client (api/make-sdk options))
\`\`\`

Create a new SDK client instance. \`options\` is a \`voxgig.struct\` map.

${optionKeys}`)

    ReadmeRefServers({ target })


    Content(`
### Test client

`)

    Content(`#### \`(api/test-sdk testopts sdkopts)\`

Create a test client with mock features active. Both arguments may be \`nil\`.

\`\`\`clojure
(def client (api/test-sdk nil nil))
\`\`\`

`)


    Content(`
### Client functions

`)


    // Entity factory functions
    publishedEntities.map((ent: any) => {
      Content(`#### \`(api/${clojureAccessor(ent.name)} client data)\`

Create a new \`${ent.Name}\` entity instance. Pass \`nil\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`(api/options client) -> map\`

Return a deep copy of the current SDK options.

#### \`(api/get-utility client) -> utility\`

Return a copy of the SDK utility object.

#### \`(api/direct client fetchargs) -> map\`

Make a direct HTTP request to any API endpoint. Returns a result \`map\` with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This escape hatch never raises — branch on \`(vs/getprop result "ok")\`.

**Fetch args:**

| Key | Type | Description |
| --- | --- | --- |
| \`path\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`method\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`params\` | \`map\` | Path parameter values. |
| \`query\` | \`map\` | Query string parameters, added after a query in the path. |
| \`headers\` | \`map\` | Request headers (merged with defaults). |
| \`body\` | \`any\` | Request body (maps are JSON-serialized). |

**Returns:** a result \`map\`.

#### \`(api/prepare client fetchargs) -> map\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and raises on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`((:data-get ent))`', direct: '`api/direct`' })

    ReadmeRefValues({
      target,
      forms: [
        ['a keyword or a symbol', 'its name as text, with its namespace and a `/` before it where it has one'],
        ['a date, a time or a duration of `java.time`, or a `java.util.Date`, as `#inst` reads', 'its ISO 8601 text'],
        ['a UUID, a `URI`, an enum or a character', 'its text'],
        ['a set, an array, a sequence or another collection', 'a list'],
        ['a record, or a map whose keys are keywords', 'an object, with each key as text'],
        ['a ratio', 'a number'],
        ['another object whose class has a `toString` of its own, in a path, a query, a header or a cookie', 'its text'],
      ],
      formless: 'a function or an atom',
      direct: '`api/direct`',
      names: 'a map, an `HttpHeaders` or a sequence of pairs',
      body: 'The keys of `fetchargs` itself can be keywords.',
    })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field.
      const idF = entityIdField(ent)
      const eLow = ent.name

      Content(`
---

## ${ent.Name}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`clojure
(require '[sdk.entity.${eLow} :as e-${eLow}])

(def ${eLow} (api/${clojureAccessor(eLow)} client nil))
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
          Content(`| \`${field.n}\` | \`${cljType(field.t)}\` | ${req} | ${desc} |
`)
        })

        Content(`
`)

        ReadmeRefFieldUse({ entity: ent })
      }


      const bodyWords = () => ({
        tier: codecTier(target),
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
        values: 'a byte array, a `String` or an `InputStream`',
        source: 'a source made by `(api/binary-bytes data {:name name :type type})`',
        once: 'an `InputStream`',
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const list = 'list' === op
          return `(def ${list ? 'results' : 'result'}
  (e-${eLow}/${op} (api/${clojureAccessor(eLow)} client nil)
    (vs/jm
${args.map((it) => `      ${cljString(it.name)} ${cljLit(it.type, it.text)}`).join('\n')})
    nil))${list ? `
(doseq [${eLow} results]
  (println ((:data-get ${eLow}))))` : ''}`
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
              ? `(vs/jm ${matchItems.map((it: any) =>
                `${cljString(it.name)} ${cljLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(' ')})`
              : 'nil'
            Content(`\`\`\`clojure
(def result (e-${eLow}/${opname} (api/${clojureAccessor(eLow)} client nil) ${arg} nil))
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`clojure
(doseq [${eLow} (e-${eLow}/list (api/${clojureAccessor(eLow)} client nil) ${cljListMatch(ent)} nil)]
  (println ((:data-get ${eLow}))))
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`clojure
(def result
  (e-${eLow}/create (api/${clojureAccessor(eLow)} client nil)
    (vs/jm
`)
            createItems.map((it: any) => {
              Content(`      ${cljString(it.name)} ${cljLit(it.type, 'example_' + it.name)}  ;; ${cljType(it.type)}
`)
            })
            Content(`      )
    nil))
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `      ${cljString(it.name)} ${cljLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)}\n`).join('') +
              fieldsComment(ent.op[opname], opname, '      ;; ')

            Content(`\`\`\`clojure
(def result
  (e-${eLow}/${opname} (api/${clojureAccessor(eLow)} client nil)
    (vs/jm
${updateLines}      )
    nil))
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
      Content(`### Common Members

State accessors are stored on the entity map and called via keyword lookup.

#### \`((:data-get ent)) -> map\`

Get the entity data.

#### \`((:data-set ent) data)\`

Set the entity data.

#### \`((:match-get ent)) -> map\`

Get the entity match criteria.

#### \`((:match-set ent) match)\`

Set the entity match criteria.

#### \`((:make ent)) -> entity\`

Create a new \`${ent.Name}\` entity instance with the same options.

#### \`((:get-name ent)) -> string\`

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

\`\`\`clojure
(def client
  (api/make-sdk
    ${cljOptions(options, '           ', 2)}))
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
