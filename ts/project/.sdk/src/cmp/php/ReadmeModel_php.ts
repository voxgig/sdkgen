
import { cmp, each, Content, isAuthActive, entityClassName, entityCollection, fact, clientOptions, entityOps, entityPath, introOps, requiredItems } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  // PHP class names ignore case, so Entity_php folds case when it names one.
  const className = (ent: any): string => entityClassName(ent, entityCollection(model), true)

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity interface: emit a
  // load/list/create/update/remove row only for operations at least one active
  // entity actually exposes (a read-only entity has just list+load) — never
  // document an operation no entity has.
  const opUnion = new Set<string>(introOps(model))
  const sameOps = fact(model.main[KIT], 'sharedOps')
  const listAll = !entityList.some((e: any) =>
    entityOps(e).includes('list') && 0 < requiredItems(e, 'list').length)
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `($reqmatch, $ctrl): mixed` | Load a single entity by match criteria, and return it. |',
    list: '| `list` | `(?array $reqmatch = null, $ctrl): mixed` | List entities matching the criteria' + (listAll ? ' (call with no argument to list all)' : '') + ', one per record. |',
    create: '| `create` | `($reqdata, $ctrl): mixed` | Create a new entity, and return it. |',
    update: '| `update` | `($reqdata, $ctrl): mixed` | Update an existing entity, and return it. |',
    patch: '| `patch` | `($reqdata, $ctrl): mixed` | Change part of an existing entity, and return it. |',
    remove: '| `remove` | `($reqmatch, $ctrl): mixed` | Remove an entity, and return it marked as deleted. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')
  const listResult = opUnion.has('list') ? ', and `list` an `array` of entities, one\nper record' : ''

  const OPTION_KIND: Record<string, string> = { string: 'string', map: 'array', list: 'array' }
  const optionRows = clientOptions(model)
    .map((o: any) => '| `' + o.name + '` | `' + OPTION_KIND[o.kind] + '` | ' + o.desc + ' |\n').join('')

  Content(`### ${model.const.Name}SDK

\`\`\`php
require_once '${model.const.Name.toLowerCase()}_sdk.php';
$client = new ${model.const.Name}SDK($options);
\`\`\`

Creates a new SDK client.

| Option | Type | Description |
| --- | --- | --- |
${optionRows}
### test

\`\`\`php
$client = ${model.const.Name}SDK::test($testopts, $sdkopts);
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be \`null\`.

### ${model.const.Name}SDK methods

| Method | Signature | Description |
| --- | --- | --- |
| \`options_map\` | \`(): array\` | Deep copy of current SDK options. |
| \`get_utility\` | \`(): Utility\` | Copy of the SDK utility object. |
| \`prepare\` | \`(array $fetchargs): array\` | Build an HTTP request definition without sending. |
| \`direct\` | \`(array $fetchargs): array\` | Build and send an HTTP request. |
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${ent.Name}\` | \`($data): ${className(ent)}\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`
### Entity interface

${0 === entityList.length ? '' : (sameOps ? 'All entities share the same interface.' :
  'Each entity has only the operations its model declares; see its section below.') + '\n\n'}| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`data_get\` | \`(): array\` | Get entity data. |
| \`data_set\` | \`($data): void\` | Set entity data. |
| \`match_get\` | \`(): array\` | Get entity match criteria. |
| \`match_set\` | \`($match): void\` | Set entity match criteria. |
| \`make\` | \`(): Entity\` | Create a new instance with the same options. |
| \`get_name\` | \`(): string\` | Return the entity name. |

### Result shape

Entity operations return the entity${listResult}; an entity's \`data_get()\` reads its record (an \`array\`). They
throw on error, so wrap calls in \`try\`/\`catch\` to handle failures.

The \`direct()\` escape hatch never throws — it returns a result \`array\`
you branch on via \`$result["ok"]\`:

| Key | Type | Description |
| --- | --- | --- |
| \`ok\` | \`bool\` | \`true\` if the HTTP status is 2xx. |
| \`status\` | \`int\` | HTTP status code. |
| \`headers\` | \`array\` | Response headers. |
| \`data\` | \`mixed\` | Parsed JSON response body. |
| \`text\` | \`string\` | Response body as received, before parsing. |

\`text\` is empty when the response has no body, and absent when the body is
bytes rather than text or the client is in test mode.
On error, \`ok\` is \`false\` and \`$err\` contains the error value.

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
