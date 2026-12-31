
import { cmp, each, Content, codecTier, canonToType, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, listMatchArg, matchExampleItems, litString, requestExampleItems, entityClassName, entityCollection, featureDocs, fact, optionDocs, optionPath, requiredItems, serverVariableOption, activationNote, optionLines } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers, ReadmeRefValues,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { exampleLiteral, exampleValue, goOptionRef, goVarName, goObject, quickOptions } from './utility_go'
import { fileLang } from './fileexample_go'

import { LANG, goModule, goAccessor } from './Language_go'


const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'Load(reqmatch, ctrl map[string]any) (any, error)',
    returns: '(any, error)',
    desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `Data()` reads; `err` is non-nil on failure.',
  },
  list: {
    sig: 'List(reqmatch, ctrl map[string]any) (any, error)',
    returns: '(any, error)',
    desc: 'List entities matching the given criteria. Returns a `[]any` of entities, one per record; `err` is non-nil on failure.',
  },
  create: {
    sig: 'Create(reqdata, ctrl map[string]any) (any, error)',
    returns: '(any, error)',
    desc: 'Create a new entity with the given data. Returns the created entity; `err` is non-nil on failure.',
  },
  update: {
    sig: 'Update(reqdata, ctrl map[string]any) (any, error)',
    returns: '(any, error)',
    desc: 'Update an existing entity. The data must include the entity `id`. Returns the updated entity; `err` is non-nil on failure.',
  },
  patch: {
    sig: 'Patch(reqdata, ctrl map[string]any) (any, error)',
    returns: '(any, error)',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Returns the patched entity; `err` is non-nil on failure.',
  },
  remove: {
    sig: 'Remove(reqmatch, ctrl map[string]any) (any, error)',
    returns: '(any, error)',
    desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted; `err` is non-nil on failure.',
  },
}


const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)
  const prints = 0 < publishedEntities.length


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.

An example on this page that shows no import of its own uses ${prints ? 'one or both of these' : 'this one'}:

\`\`\`go
import (
${prints ? '    "fmt"\n' : ''}    sdk "${goModule(model, target.name)}"
)
\`\`\`


## ${model.Name}SDK

### Constructor

`)

    const listed = 0 === optionDocs(model, [], target).length ? '' :
      ', listed under [Client options](#client-options)'
    const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
      .map((v: any) => '`' + v.name + '`')
    const server = optionPath(model, serverVariableOption(model))
    const refusal = 0 === required.length || null == server ? '' : `
Construction refuses \`${goOptionRef(server)}\` without a value for ${required.join(' or ')}:
it returns a nil client and an error whose code is \`server_var_required\`
and whose message names the variable.
`

    Content(`\`\`\`go
func New${model.const.Name}SDK(options map[string]any) (*${model.const.Name}SDK, error)
\`\`\`

Create a new SDK client instance.
${refusal}
**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`map[string]any\` | SDK configuration options${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static Methods

`)

    Content(`#### \`Test() *${model.const.Name}SDK\`

No-arg convenience constructor for the common no-options test case.

\`\`\`go
client := sdk.Test()
\`\`\`

#### \`TestSDK(testopts, sdkopts map[string]any) *${model.const.Name}SDK\`

Test client with options. Both arguments may be \`nil\`.

\`\`\`go
client := sdk.TestSDK(testopts, sdkopts)
\`\`\`

`)


    Content(`
### Instance Methods

`)


    publishedEntities.map((ent: any) => {
      Content(`#### \`${goAccessor(ent.Name)}(data map[string]any) ${model.const.Name}EntityBase\`

Create a new \`${ent.Name}\` entity instance. Pass \`nil\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`Options() map[string]any\`

Return a deep copy of the current SDK options.

#### \`GetUtility() *Utility\`

Return a copy of the SDK utility object.

#### \`Direct(fetchargs map[string]any) (map[string]any, error)\`

Make a direct HTTP request to any API endpoint.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`fetchargs["path"]\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`fetchargs["method"]\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`fetchargs["params"]\` | \`map[string]any\` | Path parameter values for \`{param}\` substitution. |
| \`fetchargs["query"]\` | \`map[string]any\` | Query string parameters, added after a query in the path. |
| \`fetchargs["headers"]\` | \`map[string]any\` | Request headers (merged with defaults). |
| \`fetchargs["body"]\` | \`any\` | Request body (maps are JSON-serialized). |
| \`fetchargs["ctrl"]\` | \`map[string]any\` | Control options (e.g. \`map[string]any{"explain": true}\`). |

**Returns:** \`(map[string]any, error)\`

#### \`Prepare(fetchargs map[string]any) (map[string]any, error)\`

Prepare a fetch definition without sending the request. Accepts the
same parameters as \`Direct()\`.

**Returns:** \`(map[string]any, error)\`

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({
      target,
      data: '`Data()`, since the model\nstruct that a `...Typed` variant returns need not name the key',
      direct: '`Direct()`',
    })


    ReadmeRefValues({
      target,
      forms: [
        ['a `time.Time`', 'its ISO 8601 text'],
        ['a value of a named type, such as `type Status string`', 'the text, number or boolean it holds'],
        ['a `url.URL`', 'its text'],
        ['a slice or an array of any type but bytes', 'a list'],
        ['a `[]byte` in a record', 'its base64 text'],
        ['a map of any type', 'an object, with each key as text'],
        ['a struct', 'an object, as `encoding/json` writes it'],
        ['a type with a `MarshalJSON` or a `MarshalText` method', 'what the method returns'],
        ['a struct or an array with a `String` method of its own, in a path, a header or a cookie', 'its text'],
        ['a pointer', 'the value it points to, or null'],
      ],
      formless: 'a function, a channel or an `io.Reader`',
      direct: '`Direct()`',
      names: 'a map, a struct, an `http.Header` or a `url.Values`',
    })


    publishedEntities.map((ent: any) => {
      // ACTIVE ops only — an inactive op generates no method, so an example
      // calling it would not compile.
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      // Model-driven id key: null when this entity has no id-like field, in
      // which case load/remove pass a nil match and update omits the id.
      const idF = entityIdField(ent)
      const eVar = goVarName(ent.name)

      Content(`
---

## ${entityClassName(ent, entityCollection(model))}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`go
${eVar} := client.${goAccessor(ent.Name)}(nil)
fmt.Println(${eVar}.GetName()) // "${ent.name}"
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
        values: 'a `[]byte`, a `string` or an `io.Reader`',
        once: 'an `io.Reader`',
        source: 'a source made by `client.Binary.Bytes(data, map[string]any{"name": name, "type": mediaType})`',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const list = 'list' === op
          return `${list ? 'results' : 'result'}, err := client.${goAccessor(ent.Name)}(nil).${op.charAt(0).toUpperCase() + op.slice(1)}(map[string]any{
${args.map((it) => `    ${litString(LANG, it.name)}: ${exampleLiteral(it.type, it.text)},\n`).join('')}}, nil)
if err != nil {
    panic(err)
}
${list ? `for _, item := range results.([]any) {
    fmt.Println(item.(sdk.Entity).Data())
}` : 'fmt.Println(result.(sdk.Entity).Data())'}`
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

          Content(`#### \`${info.sig}\`

${desc}

`)

          // Show example. Every compiled example is self-consuming — check
          // `err` and print the result — so the doc gate builds it without
          // unused-variable repairs, and readers see the idiomatic pattern.
          if ('load' === opname || 'remove' === opname) {
            const goOpName = opname.charAt(0).toUpperCase() + opname.slice(1)
            // The id key plus every REQUIRED match key (parent path params
            // like page_id) — the same shape that generates the op's request
            // match, so the example always carries the keys the route needs.
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `map[string]any{${matchItems.map((it: any) =>
                `${litString(LANG, it.name)}: ${exampleValue(ent, ent.op && ent.op[opname], it.name,
                  it.name === idF ? ent.name + '_id' : it.name)}`).join(', ')}}`
              : 'nil'
            Content(`\`\`\`go
result, err := client.${goAccessor(ent.Name)}(nil).${goOpName}(${arg}, nil)
if err != nil {
    panic(err)
}
fmt.Println(result.(sdk.Entity).Data())
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`go
results, err := client.${goAccessor(ent.Name)}(nil).List(${listMatchArg(LANG, ent)}, nil)
if err != nil {
    panic(err)
}
for _, item := range results.([]any) {
    fmt.Println(item.(sdk.Entity).Data())
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            // Members come from the SAME shape that generates the op's
            // request data (every required member appears, including a
            // required id), each with a type-correct example VALUE via
            // exampleValue — a `"name": /* type */` comment is not a value
            // and yields uncompilable Go.
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`go
result, err := client.${goAccessor(ent.Name)}(nil).Create(map[string]any{
`)
            createItems.map((it: any) => {
              Content(`    ${litString(LANG, it.name)}: ${exampleValue(ent, ent.op && ent.op.create, it.name, 'example_' + it.name)},
`)
            })
            Content(`}, nil)
if err != nil {
    panic(err)
}
fmt.Println(result.(sdk.Entity).Data())
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            // The id key plus every REQUIRED data member — the same shape
            // that generates the op's request data — then the patch-fields
            // note.
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `    ${litString(LANG, it.name)}: ${exampleValue(ent, ent.op && ent.op[opname], it.name,
                it.name === idF ? ent.name + '_id' : it.name)},\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    // ')

            Content(`\`\`\`go
result, err := client.${goAccessor(ent.Name)}(nil).${'patch' === opname ? 'Patch' : 'Update'}(map[string]any{
${updateLines}}, nil)
if err != nil {
    panic(err)
}
fmt.Println(result.(sdk.Entity).Data())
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

#### \`Data(args ...any) any\`

Get or set the entity data. When called with data, sets the entity's
internal data and returns the current data. When called without
arguments, returns a copy of the current data.

#### \`Match(args ...any) any\`

Get or set the entity match criteria. Works the same as \`Data()\`.

#### \`Make() Entity\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance with the same client and
options.

#### \`Stream(action string, args map[string]any, callopts map[string]any) <-chan StreamItem\`

Run an operation through the pipeline and send its result items on the
returned channel, which closes when the stream ends. A \`StreamItem\` holds
one item in \`Item\`, or in \`Err\` the error that ended the stream: the
error the operation itself would return, sent as the last value. Under
\`throw: false\` in \`callopts["ctrl"]\`, no error is sent.

#### \`GetName() string\`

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
        const imports = auth.refuses ?
          `import (\n    "os"\n\n    sdk "${goModule(model, target.name)}"\n)\n\n` : ''
        const options = optionLines(quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'true']),
          off.map((f: any) => f.name)), goObject)
        Content(`

${activationNote(off)}

\`\`\`go
${imports}client, err := sdk.New${model.const.Name}SDK(${goObject(options, '')})
if err != nil {
    panic(err)
}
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
