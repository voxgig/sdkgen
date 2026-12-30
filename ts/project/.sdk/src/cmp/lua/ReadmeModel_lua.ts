
import {
  cmp, each, Content, isAuthActive, entityIdField, listMatchArg, matchExampleItems, litPair,
  litFor, entityClassName, entityCollection, fact, optionDocs, entityOps, entityPath, introOps,
  graphqlApi, graphqlRow, pathLabel,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG } from './Language_lua'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  const opUnion = new Set<string>(introOps(model))
  const sameOps = fact(model.main[KIT], 'sharedOps')
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `(reqmatch, ctrl) -> any, err` | Load a single entity by match criteria, and return it. |',
    list: '| `list` | `(reqmatch, ctrl) -> any, err` | List entities matching the criteria, one per record. |',
    create: '| `create` | `(reqdata, ctrl) -> any, err` | Create a new entity, and return it. |',
    update: '| `update` | `(reqdata, ctrl) -> any, err` | Update an existing entity, and return it. |',
    patch: '| `patch` | `(reqdata, ctrl) -> any, err` | Change part of an existing entity, and return it. |',
    remove: '| `remove` | `(reqmatch, ctrl) -> any, err` | Remove an entity, and return it marked as deleted. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')

  const recordOps = ['load', 'create', 'update', 'patch', 'remove'].filter((o) => opUnion.has(o))
    .map((o) => '`' + o + '`')
  const resultRows: string[] = []
  if (recordOps.length) resultRows.push('| ' + recordOps.join(' / ') + ' | the entity, whose `data_get()` reads its record (a `table`) |')
  if (opUnion.has('list')) resultRows.push('| `list` | an array (`table`) of entities, one per record |')
  const resultShapeRows = resultRows.join('\n')

  // The Result-shape illustration calls `load`, so the example entity must
  // actually HAVE load — entityList[0] need not. api-tools' first entity is
  // Cryptography (create-only), so the generated README demonstrated
  // `client:Cryptography():load()` and the readme_examples test died with
  // "attempt to call a nil value (method 'load')".
  const exEnt: any = entityList.find((e: any) => entityOps(e).includes('load')) ||
    entityList.find((e: any) => entityOps(e).includes('list')) || {}
  const eName = exEnt.Name
  const eLower = String(exEnt.name).toLowerCase()
  const hasLoad = null != exEnt.name && entityOps(exEnt).includes('load')
  const idF = entityIdField(exEnt)
  const loadItems = hasLoad ? matchExampleItems(exEnt, 'load', idF)
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1)) : []
  const loadArg = 0 < loadItems.length ? `{ ${loadItems.map((it: any) =>
    litPair(LANG, it.name, it.name === idF ? '"example_id"' : litFor(LANG, it.type))).join(', ')} }` : ''

  const optionRows = optionDocs(model, [], target)
    .map((o: any) => '| `' + o.name + '` | ' + o.typeCell + ' | ' + o.desc + ' |\n').join('')

  Content(`### ${model.const.Name}SDK

\`\`\`lua
local sdk = require("${model.name}_sdk")
local client = sdk.new(options)
\`\`\`

Creates a new SDK client.

| Option | Type | Description |
| --- | --- | --- |
${optionRows}
### test

\`\`\`lua
local client = sdk.test(testopts, sdkopts)
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be \`nil\`.

### ${model.const.Name}SDK methods

| Method | Signature | Description |
| --- | --- | --- |
| \`options\` | \`() -> table\` | Deep copy of current SDK options. |
| \`get_utility\` | \`() -> Utility\` | Copy of the SDK utility object. |
| \`prepare\` | \`(fetchargs) -> table, err\` | Build an HTTP request definition without sending. |
| \`direct\` | \`(fetchargs) -> table, err\` | Build and send an HTTP request. |${graphqlRow(model, target)}
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${ent.Name}\` | \`(data) -> ${entityClassName(ent, entityCollection(model))}\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`
### Entity interface

${0 === entityList.length ? '' : (sameOps ? 'All entities share the same interface.' :
  'Each entity has only the operations its model declares; see its section below.') + '\n\n'}| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`data_get\` | \`() -> table\` | Get entity data. |
| \`data_set\` | \`(data)\` | Set entity data. |
| \`match_get\` | \`() -> table\` | Get entity match criteria. |
| \`match_set\` | \`(match)\` | Set entity match criteria. |
| \`make\` | \`() -> Entity\` | Create a new instance with the same options. |
| \`get_name\` | \`() -> string\` | Return the entity name. |

### Result shape

Entity operations return \`(value, err)\`. The \`value\` is the entity
itself — there is no wrapper${'' === resultShapeRows ? '.' : `:

| Operation | \`value\` |
| --- | --- |
${resultShapeRows}`}

${null == exEnt.name ? '' : `Check \`err\` first (it is non-\`nil\` on failure), then use \`value\`:

    local ${eLower}, err = client:${eName}():${hasLoad ? 'load' : 'list'}(${
      hasLoad ? loadArg : listMatchArg(LANG, exEnt)})
    if err then error(err) end
    -- ${eLower} is ${hasLoad ? 'the loaded entity' : 'an array of entities, one per record'}

`}Only ${graphqlApi(model) ? '`direct()` and `graphql()` return' : '`direct()` returns'} a response envelope — a \`table\` with \`ok\`,
\`status\`, \`headers\`, \`data\`, and \`text\` keys. \`text\` is the response
body as received, before parsing: empty when the response has no body, and
absent when the body is bytes rather than text or the client is in test mode.

`)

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

`}${'' === path ? '' : `${pathLabel(model)}: \`${path}\`

`}`)
  })

})


export {
  ReadmeModel
}
