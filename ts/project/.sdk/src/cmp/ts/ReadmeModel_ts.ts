
import {
  canonToType, cmp, each, Content, entityClassName, entityCollection, fact, credentialIds,
  optionDocs, entityOps, entityPath, introOps, optionPairs, requiredOptions, graphqlApi, graphqlRow,
  pathLabel,
} from '@voxgig/sdkgen'
import type { OptionPairs } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG, jsKey } from './Language_ts'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity interface: emit a
  // load/list/create/update/patch/remove row only for operations at least one active
  // entity actually exposes (a read-only entity has just list+load) — never
  // document an operation no entity has.
  const opUnion = new Set<string>(introOps(model))
  const graphql = graphqlApi(model)
  const sameOps = fact(model.main[KIT], 'sharedOps')
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `load(reqmatch?, ctrl?): Promise<Entity>` | Load a single entity by match criteria, and return it. |',
    list: '| `list` | `list(reqmatch?, ctrl?): Promise<Entity[]>` | List entities matching the criteria, one per record. |',
    create: '| `create` | `create(reqdata?, ctrl?): Promise<Entity>` | Create a new entity, and return it. |',
    update: '| `update` | `update(reqdata?, ctrl?): Promise<Entity>` | Update an existing entity, and return it. |',
    patch: '| `patch` | `patch(reqdata?, ctrl?): Promise<Entity>` | Change part of an existing entity, and return it. |',
    remove: '| `remove` | `remove(reqmatch?, ctrl?): Promise<Entity>` | Remove an entity, and return it marked as deleted. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')

  const singleOps = ['load', 'create', 'update', 'patch'].filter((o) => opUnion.has(o))
    .map((o) => '`' + o + '`')
  const retBullets: string[] = []
  if (singleOps.length) {
    const joined = singleOps.length > 1
      ? singleOps.slice(0, -1).join(', ') + ' and ' + singleOps[singleOps.length - 1]
      : singleOps[0]
    retBullets.push(`- ${joined} ${singleOps.length > 1 ? 'resolve' : 'resolves'} to a single entity object.`)
  }
  if (opUnion.has('list')) {
    retBullets.push('- `list` resolves to an **array** of entity objects (iterate it directly;\n  there is no `.data` and no `.ok`).')
  }
  if (opUnion.has('remove')) {
    retBullets.push('- `remove` resolves to the entity, marked as deleted.')
  }
  const returnBullets = retBullets.join('\n')

  const options = optionDocs(model, [], target)
  const listed = options.map((o: any) => o.id)
  const svars = fact(model.main[KIT], 'server')

  const optionRows = options
    .map((o: any) => '| `' + o.name + '` | ' + o.typeCell + ' | ' + o.desc + ' |\n').join('')

  Content(`### ${model.const.Name}SDK

#### Constructor

`)

  ReadmeModelSignature({ target, listed, svars })

  Content(`
| Option | Type | Description |
| --- | --- | --- |
${optionRows}
#### Methods

| Method | Returns | Description |
| --- | --- | --- |
| \`options()\` | \`object\` | Deep copy of current SDK options. |
| \`utility()\` | \`Utility\` | Deep copy of the SDK utility object. |
| \`prepare(fetchargs?)\` | \`Promise<FetchDef>\` | Build an HTTP request definition without sending it. |
| \`direct(fetchargs?)\` | \`Promise<DirectResult>\` | Build and send an HTTP request. |${graphqlRow(model, target)}
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${ent.Name}(data?)\` | \`${entityClassName(ent, entityCollection(model))}\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`| \`tester(testopts?, sdkopts?)\` | \`${model.const.Name}SDK\` | Create a test-mode client instance. |

#### Static methods

| Method | Returns | Description |
| --- | --- | --- |
| \`${model.const.Name}SDK.test(testopts?, sdkopts?)\` | \`${model.const.Name}SDK\` | Create a test-mode client. |

### Entity interface

${0 === entityList.length ? '' : (sameOps ? 'All entities share the same interface.' :
  'Each entity has only the operations its model declares; see its section below.') + '\n\n'}#### Methods

| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`data\` | \`data(data?: Partial<Entity>): Entity\` | Get or set entity data. |
| \`match\` | \`match(match?: EntityMatch): EntityMatch\` | Get or set entity match criteria. Its type, \`<Name>Match\`, takes any field of the record and any path parameter of the entity's routes. |
| \`make\` | \`make(): Entity\` | Create a new instance with the same options. |
| \`client\` | \`client(): ${model.const.Name}SDK\` | Return the parent SDK client. |
| \`entopts\` | \`entopts(): object\` | Return a copy of the entity options. |

#### Return values

Entity operations resolve to the entity itself — there is no result
envelope, and an entity's \`data()\` reads its record${'' === returnBullets ? '.' : `:

${returnBullets}`}

On a failed request these methods **throw**, so wrap calls in
\`try\`/\`catch\` to handle errors. Only ${graphql ? '`direct()` and `graphql()` return' : '`direct()` returns'} the result
envelope described below.

### DirectResult shape

${graphql ? '`direct()` and `graphql()` return' : 'The `direct()` method returns'}:

\`\`\`ts
{
  ok: boolean
  status: number
  headers: object
  data: any
  text?: string
}
\`\`\`

\`text\` is the response body as it arrived, before parsing: empty when the
response has no body, and absent when the body is bytes rather than text or
the client is in test mode.
On error, \`ok\` is \`false\` and an \`err\` property contains the error.

### FetchDef shape

The \`prepare()\` method returns:

\`\`\`ts
{
  url: string
  method: string
  headers: Record<string, string>
  body?: any
}
\`\`\`

${0 < entityList.length ? '### Entities\n\n' : ''}`)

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



// Only ts types its options, so only its signature reads the slots the scheme binds.
const ReadmeModelSignature = cmp(function ReadmeModelSignature(props: any) {
  const { target, listed, svars, ctx$: { model } } = props

  const svarsRequired = svars.some((v: any) => v.required)
  const asked = requiredOptions(model, target)
  const member = (id: string, type: string, required?: boolean): [string, any] =>
    [id, { type, required: true === required || asked.some(([name]) => id === name) }]
  const signature = optionPairs(model, [
    ...credentialIds(model).filter((id) => listed.includes(id)).map((id) => member(id, 'string')),
    ...(0 === svars.length ? [] : [member('server.variable', `{ ${svars.map((v: any) =>
      `${v.name}${optional(v.required)}: string`).join(', ')} }`, svarsRequired)]),
    member('base', 'string'),
    member('path.prefix', 'string'),
    member('path.suffix', 'string'),
    member('feature', 'Record<string, { active: boolean }>', asked.some(([id]) => id.startsWith('feature.'))),
    member('extend', 'Feature[]'),
    ...asked.filter(([id]) => !SIGNED.includes(id) && !id.startsWith('feature.'))
      .map(([id, value]) => member(id, valueType(value))),
  ])

  Content(`\`\`\`ts
new ${model.const.Name}SDK(options${optional(anyRequired(signature))}: {${typeMembers(signature, '  ')}
})
\`\`\`
`)
})


// The options the signature types by hand.
const SIGNED = ['server.variable', 'base', 'path.prefix', 'path.suffix', 'feature', 'extend']


function valueType(value: any): string {
  return null == value ? 'any' : canonToType(Array.isArray(value) ? '`$ARRAY`' :
    'object' === typeof value ? '`$OBJECT`' : '`$' + (typeof value).toUpperCase() + '`', LANG)
}


function optional(required: boolean): string {
  return required ? '' : '?'
}


// Whether a member of an options type, or one nested in it, is required.
function anyRequired(pairs: OptionPairs): boolean {
  return pairs.some(([, v]) => Array.isArray(v) ? anyRequired(v) : v.required)
}


// The members of an options type, one per line, a block nested a step deeper.
function typeMembers(pairs: OptionPairs, indent: string): string {
  return pairs.map(([key, v]) => '\n' + indent + jsKey(key) +
    ((Array.isArray(v) ? anyRequired(v) : v.required) ? '' : '?') + ': ' +
    (Array.isArray(v) ? '{' + typeMembers(v, indent + '  ') + '\n' + indent + '}' : v.type)).join('')
}

export {
  ReadmeModel
}
