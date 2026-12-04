
import { cmp, each, Content, isAuthActive, elixirAccessor, entityCollection, fact, clientOptions, entityOps, entityPath, introOps } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { ctx$: { model } } = props

  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity interface: emit a
  // load/list/create/update/remove row only for operations at least one active
  // entity actually exposes.
  const opUnion = new Set<string>(introOps(model))
  const sameOps = fact(model.main[KIT], 'sharedOps')
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `(entity, reqmatch, ctrl \\\\ nil) :: entity` | Load a single entity by match criteria, and return it. Raises on error. |',
    list: '| `list` | `(entity, reqmatch \\\\ nil, ctrl \\\\ nil) :: list()` | List entities matching the criteria, one per record. Raises on error. |',
    create: '| `create` | `(entity, reqdata, ctrl \\\\ nil) :: entity` | Create a new entity, and return it. Raises on error. |',
    update: '| `update` | `(entity, reqdata, ctrl \\\\ nil) :: entity` | Update an existing entity, and return it. Raises on error. |',
    patch: '| `patch` | `(entity, reqdata, ctrl \\\\ nil) :: entity` | Change part of an existing entity, and return it. Raises on error. |',
    remove: '| `remove` | `(entity, reqmatch \\\\ nil, ctrl \\\\ nil) :: entity` | Remove an entity, and return it marked as deleted. Raises on error. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')
  const listResult = opUnion.has('list') ? ', and `list` a list of entities, one per\nrecord' : ''

  const OPTION_KIND: Record<string, string> = { string: 'String.t()', map: 'map()', list: 'list()' }
  const optionRows = clientOptions(model)
    .map((o: any) => '| `' + o.name + '` | `' + OPTION_KIND[o.kind] + '` | ' + o.desc + ' |\n').join('')

  Content(`### ${Name}

\`\`\`elixir
sdk = ${Name}.new(options)
\`\`\`

Creates a new SDK client. \`options\` is a struct value node — build one from a
native map with \`${Name}.Helpers.deep/1\`.

| Option | Type | Description |
| --- | --- | --- |
${optionRows}
### test

\`\`\`elixir
sdk = ${Name}.test(testopts, sdkopts)
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be \`nil\`.

### ${Name} functions

| Function | Signature | Description |
| --- | --- | --- |
| \`options_map\` | \`(client) :: map()\` | Deep copy of current SDK options. |
| \`get_utility\` | \`(client) :: map()\` | The SDK utility node. |
| \`prepare\` | \`(client, fetchargs) :: map()\` | Build an HTTP request definition without sending. Raises on error. |
| \`direct\` | \`(client, fetchargs) :: map()\` | Build and send an HTTP request. Returns a result node (branch on \`ok\`). |
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${elixirAccessor(ent, entityCollection(model))}\` | \`(client, entopts \\\\ nil) :: entity\` | Create ${article} ${ent.Name} entity handle. |
`)
  })

  Content(`
### Entity interface

${0 === entityList.length ? '' : (sameOps ? `Every entity's \`${Name}.Entity.<Name>\` module shares the same interface.` :
  'Each entity has only the operations its model declares; see its section below.') + '\n\n'}| Function | Signature | Description |
| --- | --- | --- |
${opRows}| \`data_get\` | \`(entity) :: map()\` | Get entity data. |
| \`data_set\` | \`(entity, data)\` | Set entity data. |
| \`match_get\` | \`(entity) :: map()\` | Get entity match criteria. |
| \`match_set\` | \`(entity, match)\` | Set entity match criteria. |
| \`make\` | \`(entity) :: entity\` | Create a new handle with the same options. |
| \`get_name\` | \`(entity) :: String.t()\` | Return the entity name. |

### Result shape

Entity operations return the entity${listResult}; an entity module's \`data_get/1\` reads an entity's record. They raise
a \`${Name}.Error\` on failure, so wrap calls in \`try\`/\`rescue\` to handle
errors.

The \`direct/2\` escape hatch never raises — it returns a result node you
branch on via \`Voxgig.Struct.getprop(result, "ok")\`:

| Key | Type | Description |
| --- | --- | --- |
| \`ok\` | \`boolean()\` | \`true\` if the HTTP status is 2xx. |
| \`status\` | \`integer()\` | HTTP status code. |
| \`headers\` | \`map()\` | Response headers. |
| \`data\` | \`any()\` | Parsed JSON response body. |
| \`text\` | \`String.t()\` | Response body as received, before parsing. |

\`text\` is empty when the response has no body, and absent when the body is
bytes rather than text or the client is in test mode.
On error, \`ok\` is \`false\` and \`err\` carries the error value.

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
