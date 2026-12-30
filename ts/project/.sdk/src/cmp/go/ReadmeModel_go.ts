
import {
  cmp, each, Content, isAuthActive, entityIdField, entityPrimaryOp, listMatchArg,
  matchExampleItems, litPair, litFor, fact, optionDocs, optionPath, serverVariableOption,
  entityOps, entityPath, introOps, opRequestShape, graphqlApi, graphqlRow, pathLabel,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { goOptionRef, goVarName } from './utility_go'

import { LANG, goModule, goAccessor } from './Language_go'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity interface: emit a
  // Load/List/Create/Update/Remove row only for operations at least one active
  // entity actually exposes (a read-only entity has just List+Load) — never
  // document an operation no entity has. Model op keys are lowercase; Go
  // method names are capitalised.
  const opUnion = new Set<string>(introOps(model))
  const opRowDefs: Record<string, string> = {
    load: '| `Load` | `(reqmatch, ctrl map[string]any) (any, error)` | Load a single entity by match criteria, and return it. |',
    list: '| `List` | `(reqmatch, ctrl map[string]any) (any, error)` | List entities matching the criteria, one per record. |',
    create: '| `Create` | `(reqdata, ctrl map[string]any) (any, error)` | Create a new entity, and return it. |',
    update: '| `Update` | `(reqdata, ctrl map[string]any) (any, error)` | Update an existing entity, and return it. |',
    patch: '| `Patch` | `(reqdata, ctrl map[string]any) (any, error)` | Change part of an existing entity, and return it. |',
    remove: '| `Remove` | `(reqmatch, ctrl map[string]any) (any, error)` | Remove an entity, and return it marked as deleted. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')

  const recordOps = ['load', 'create', 'update', 'patch', 'remove'].filter((o) => opUnion.has(o))
    .map((o) => '`' + o.charAt(0).toUpperCase() + o.slice(1) + '`')
  const resultRows: string[] = []
  if (recordOps.length) resultRows.push('| ' + recordOps.join(' / ') + ' | the entity, whose `Data()` reads its record (`map[string]any`) |')
  if (opUnion.has('list')) resultRows.push('| `List` | a `[]any` of entities, one per record |')
  const resultShapeRows = resultRows.join('\n')

  const gomodule = goModule(model, target.name)


  // Illustrate the Result shape with the first entity that ACTUALLY exposes an
  // op — never fabricate a `Load` on an op-less first entity (e.g. Cloudsmith's
  // `Abort`). firstPrimaryOp is null only when NO active entity has any op (a
  // direct()-only SDK), in which case the call illustration is omitted.
  const firstWithOp = entityList.find((e: any) => entityPrimaryOp(e) != null)
  const firstPrimaryOp = firstWithOp ? entityPrimaryOp(firstWithOp) : null
  const firstEntityName = firstWithOp ? ((firstWithOp as any).Name || 'Entity') : 'Entity'
  const firstEntityVar = goVarName((firstWithOp as any)?.name || 'entity')
  const firstIdF = firstWithOp ? entityIdField(firstWithOp) : null
  const firstPrimaryMethod = firstPrimaryOp
    ? firstPrimaryOp.charAt(0).toUpperCase() + firstPrimaryOp.slice(1)
    : ''
  const firstIsMatchOp = 'load' === firstPrimaryOp || 'remove' === firstPrimaryOp
  const firstMatch = firstIsMatchOp
    ? matchExampleItems(firstWithOp, firstPrimaryOp!, firstIdF)
      .sort((a: any, b: any) => (a.name === firstIdF ? 0 : 1) - (b.name === firstIdF ? 0 : 1))
    : []
  const firstOpArg = firstIsMatchOp
    ? (0 < firstMatch.length ? `map[string]any{${firstMatch.map((it: any) =>
      litPair(LANG, it.name, it.name === firstIdF ? '"example_id"' : litFor(LANG, it.type))).join(', ')}}` : 'nil')
    : 'list' === firstPrimaryOp ? listMatchArg(LANG, firstWithOp)
      : null == firstPrimaryOp || 0 < opRequestShape(firstWithOp, firstPrimaryOp).items.length
        ? 'map[string]any{/* fields */}' : 'map[string]any{}'

  const resultCallExample = firstPrimaryOp
    ? `Check \`err\` first, then use the value directly (or the typed
\`...Typed\` variants, which return the entity's model struct and a typed
slice):

    ${firstEntityVar}, err := client.${goAccessor(firstEntityName)}(nil).${firstPrimaryMethod}(${firstOpArg}, nil)
    if err != nil { /* handle */ }
    // ${'list' === firstPrimaryOp
    ? `${firstEntityVar} is a []any of entities, one per record`
    : `${firstEntityVar} is the entity; ${firstEntityVar}.(sdk.Entity).Data() reads its record`}

`
    : ''

  const optionRows = optionDocs(model, [], target)
    .map((o: any) => '| `' + o.name + '` | ' + o.typeCell + ' | ' + o.desc + ' |\n').join('')
  const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
    .map((v: any) => '`' + v.name + '`')
  const server = optionPath(model, serverVariableOption(model))
  const refusal = 0 === required.length || null == server ? '' : `
Construction refuses \`${goOptionRef(server)}\` without a value for ${required.join(' or ')}:
it returns a nil client and an error whose code is \`server_var_required\`
and whose message names the variable.
`

  Content(`### New${model.const.Name}SDK

\`\`\`go
func New${model.const.Name}SDK(options map[string]any) (*${model.const.Name}SDK, error)
\`\`\`

Creates a new SDK client.
${refusal}
| Option | Type | Description |
| --- | --- | --- |
${optionRows}
### TestSDK

\`\`\`go
func TestSDK(testopts map[string]any, sdkopts map[string]any) *${model.const.Name}SDK
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be \`nil\`.

### ${model.const.Name}SDK methods

| Method | Signature | Description |
| --- | --- | --- |
| \`Options\` | \`() map[string]any\` | Deep copy of current SDK options. |
| \`GetUtility\` | \`() *Utility\` | Copy of the SDK utility object. |
| \`Prepare\` | \`(fetchargs map[string]any) (map[string]any, error)\` | Build an HTTP request definition without sending. |
| \`Direct\` | \`(fetchargs map[string]any) (map[string]any, error)\` | Build and send an HTTP request. |${graphqlRow(model, target)}
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${ent.Name}\` | \`(data map[string]any) ${model.const.Name}EntityBase\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`
### Entity interface (${model.const.Name}EntityBase)

All entities implement the \`${model.const.Name}EntityBase\` interface.

| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`Data\` | \`(args ...any) any\` | Get or set entity data. |
| \`Match\` | \`(args ...any) any\` | Get or set entity match criteria. |
| \`Make\` | \`() Entity\` | Create a new instance with the same options. |
| \`GetName\` | \`() string\` | Return the entity name. |

### Result shape

Entity operations return \`(value, error)\`. The \`value\` is the entity
itself — there is no wrapper${'' === resultShapeRows ? '.' : `:

| Operation | \`value\` |
| --- | --- |
${resultShapeRows}`}

${resultCallExample}Only ${graphqlApi(model) ? '`Direct()` and `Graphql()` return' : '`Direct()` returns'} a response envelope — a \`map[string]any\` with
\`"ok"\`, \`"status"\`, \`"headers"\`, \`"data"\`, and \`"text"\` keys. \`"text"\` is the
response body as received, before parsing: empty when the response has no
body, and absent when the body is bytes rather than text or the client is in
test mode.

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
      Content(`| \`"${field.n}"\` | ${fact(model.main[KIT], 'field')[ent.name]?.[field.n]?.desc.cell ?? ''} |
`)
    })

    // Go spells each operation's method capitalised.
    Content(`
${0 === opnames.length ? '' : `Operations: ${opnames.map((n: string) => n.charAt(0).toUpperCase() + n.slice(1)).join(', ')}.

`}${'' === path ? '' : `${pathLabel(model)}: \`${path}\`

`}`)
  })

})


export {
  ReadmeModel
}
