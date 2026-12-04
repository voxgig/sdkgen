
import { cmp, each, Content, isAuthActive, fact, clientOptions, entityOps, entityPath, introOps } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  const SDK = model.const.Name + 'SDK'
  const EntityBase = model.const.Name + 'EntityBase'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity interface: emit a
  // load/list/create/update/remove row only for operations at least one active
  // entity actually exposes — never document an operation no entity has.
  const opUnion = new Set<string>(introOps(model))
  const sameOps = fact(model.main[KIT], 'sharedOps')
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `(reqmatch, ctrl) throws -> Value` | Load a single entity by match criteria, and return it. Throws on error. |',
    list: '| `list` | `(reqmatch, ctrl) throws -> Value` | List entities matching the criteria, one per record. Throws on error. |',
    create: '| `create` | `(reqdata, ctrl) throws -> Value` | Create a new entity, and return it. Throws on error. |',
    update: '| `update` | `(reqdata, ctrl) throws -> Value` | Update an existing entity, and return it. Throws on error. |',
    patch: '| `patch` | `(reqdata, ctrl) throws -> Value` | Change part of an existing entity, and return it. Throws on error. |',
    remove: '| `remove` | `(reqmatch, ctrl) throws -> Value` | Remove an entity, and return it marked as deleted. Throws on error. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')
  const listResult = opUnion.has('list') ? ', and `list` a `Value` list of entities,\none per record' : ''

  const OPTION_KIND: Record<string, string> = { string: 'String', map: 'VMap', list: 'VList' }
  const optionRows = clientOptions(model)
    .map((o: any) => '| `' + o.name + '` | `' + OPTION_KIND[o.kind] + '` | ' + o.desc + ' |\n').join('')

  Content(`### ${SDK}

\`\`\`swift
let client = ${SDK}(options)
\`\`\`

Creates a new SDK client. \`options\` is a \`VMap\` of \`Value\`.

| Option | Type | Description |
| --- | --- | --- |
${optionRows}
### testSDK

\`\`\`swift
let client = ${SDK}.testSDK(testopts, sdkopts)
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be \`nil\`.

### ${SDK} methods

| Method | Signature | Description |
| --- | --- | --- |
| \`optionsMap\` | \`() -> VMap\` | Deep copy of current SDK options. |
| \`getUtility\` | \`() -> Utility\` | Copy of the SDK utility object. |
| \`prepare\` | \`(fetchargs) throws -> VMap\` | Build an HTTP request definition without sending. Throws on error. |
| \`direct\` | \`(fetchargs) -> VMap\` | Build and send an HTTP request. Returns a result map (branch on \`ok\`). |
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${ent.Name}\` | \`(entopts) -> ${EntityBase}\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`
### Entity interface

${0 === entityList.length ? '' : (sameOps ? 'All entities share the same interface.' :
  'Each entity has only the operations its model declares; see its section below.') + '\n\n'}| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`data\` | \`(newdata?) -> Value\` | Get or set entity data. |
| \`matchv\` | \`(newmatch?) -> Value\` | Get or set entity match criteria. |
| \`make\` | \`() -> Entity\` | Create a new instance with the same options. |
| \`getName\` | \`() -> String\` | Return the entity name. |

### Result shape

Entity operations return the entity${listResult}; each entity comes wrapped in a native \`Value\`, which
\`asNative as? Entity\` unwraps, and its \`data()\` reads the record. They
throw on error, so wrap calls in \`do\`/\`catch\` to handle failures.

The \`direct()\` escape hatch never throws — it returns a result \`VMap\` you
branch on via \`result.entries["ok"]\`:

| Key | Type | Description |
| --- | --- | --- |
| \`ok\` | \`Bool\` | \`true\` if the HTTP status is 2xx. |
| \`status\` | \`Int\` | HTTP status code. |
| \`headers\` | \`VMap\` | Response headers. |
| \`data\` | \`Value\` | Parsed JSON response body. |
| \`text\` | \`String\` | Response body as received, before parsing. |

\`text\` is empty when the response has no body, and absent when the body is
bytes rather than text or the client is in test mode.
On error, \`ok\` is \`false\` and \`err\` contains the error value.

`)

  // Entities summary
  if (0 < entityList.length) {
    Content(`### Entities

`)
  }
  each(entityList, (ent: any) => {
    const fields = Object.values(ent.fields || {})
    const opnames = entityOps(ent)
    const path = entityPath(ent)

    Content(`#### ${ent.Name}

${0 === fields.length ? '' : `| Field | Description |
| --- | --- |
`}`)
    each(fields, (field: any) => {
      Content(`| \`${field.n}\` | ${fact(model.main[KIT], 'field')[ent.name]?.[field.n]?.desc.cell ?? ''} |
`)
    })

    Content(`
${0 === opnames.length ? '' : `Operations: ${opnames.join(', ')}.

`}${'' === path ? '' : `API path: \`${path}\`

`}`)
  })

})


export {
  ReadmeModel
}
