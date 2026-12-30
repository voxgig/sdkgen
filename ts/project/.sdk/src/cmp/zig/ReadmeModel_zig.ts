
import {
  cmp, each, Content, isAuthActive, entityClassName, entityCollection, fact, optionDocs,
  entityOps, entityPath, introOps, optionPath, serverVariableOption, graphqlRow, pathLabel,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { zigAccessor } from './Language_zig'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity interface: emit a row only for
  // operations at least one active entity actually exposes.
  const opUnion = new Set<string>(introOps(model))
  const sameOps = fact(model.main[KIT], 'sharedOps')
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `(reqmatch: Value, ctrl: Value) EntResult` | Load a single entity by match criteria. |',
    list: '| `list` | `(reqmatch: Value, ctrl: Value) EntListResult` | List entities matching the criteria (`.ok` is a slice of entities, one per record). |',
    create: '| `create` | `(reqdata: Value, ctrl: Value) EntResult` | Create a new entity. |',
    update: '| `update` | `(reqdata: Value, ctrl: Value) EntResult` | Update an existing entity. |',
    patch: '| `patch` | `(reqdata: Value, ctrl: Value) EntResult` | Change part of an existing entity. |',
    remove: '| `remove` | `(reqmatch: Value, ctrl: Value) EntResult` | Remove an entity, which is returned marked as deleted. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')
  const listResult = opUnion.has('list') ? ', or for `list` a slice of entities, one per record\n(`EntListResult`)' : ''

  // A closed value union holds no feature instance or function: no `extend` or `utility`.
  const optionRows = optionDocs(model, ['extend', 'utility'], target)
    .map((o: any) => '| `' + o.name + '` | ' + o.typeCell + ' | ' + o.desc + ' |\n').join('')

  const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
    .map((v: any) => '`' + v.name + '`')
  const server = optionPath(model, serverVariableOption(model))
  const refusal = 0 === required.length || null == server ? '' : `
Construction refuses \`options\` without a \`${server}\` value for ${required.join(' or ')}:
\`new\` returns \`.err\`, a \`*${model.const.Name}Error\` whose \`code\` is
\`server_var_required\` and whose message names the variable.
`

  Content(`### ${model.const.Name}SDK

\`\`\`zig
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;

const client = switch (sdk.${model.const.Name}SDK.new(options)) {
    .ok => |c| c,
    .err => |e| std.debug.panic("{s}", .{e.msg}),
};
\`\`\`

Creates a new SDK client. \`options\` is a \`Value\` map (\`h.vnull()\` for
none) carrying any of the following keys:

| Option | Value type | Description |
| --- | --- | --- |
${optionRows}${refusal}
### test_sdk

\`\`\`zig
const client = sdk.test_sdk(testopts, sdkopts);
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be
\`h.vnull()\`.

### ${model.const.Name}SDK methods

| Method | Signature | Description |
| --- | --- | --- |
| \`options\` | \`() Value\` | Deep copy of the current SDK options. |
| \`get_utility\` | \`() *Utility\` | Copy of the SDK utility object. |
| \`prepare\` | \`(fetchargs: Value) E!Value\` | Build an HTTP request definition without sending. |
| \`direct\` | \`(fetchargs: Value) Value\` | Build and send an HTTP request. Returns a result map (branch on \`ok\`). |${graphqlRow(model, target)}
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${zigAccessor(ent.name)}\` | \`(entopts: Value) *${entityClassName(ent, entityCollection(model))}\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`
### Entity interface

${0 === entityList.length ? '' : (sameOps ? 'All entities share the same interface.' :
  'Each entity has only the operations its model declares; see its section below.') + '\n\n'}| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`stream\` | \`(action: []const u8, args: Value, callopts: Value) StreamResult\` | Run an op through the pipeline: \`.ok\` with its result items, or \`.err\` with the error that failed it. |
| \`data\` | \`(args: ?Value) Value\` | Get entity data (pass a map to set). |
| \`matchv\` | \`(args: ?Value) Value\` | Get entity match criteria (pass a map to set). |
| \`get_name\` | \`() []const u8\` | Return the entity name. |

### Result shape

Entity operations return a result union — \`switch\` on it: \`.ok\` carries
the entity (\`EntResult\`)${listResult}, and \`asEntity().data(null)\` reads an entity's record;
\`.err\` carries the branded error pointer.

The \`direct()\` escape hatch returns a result \`Value\` map directly (no
error union) — even on a non-2xx response — that you branch on via
\`h.get_bool(result, "ok")\`:

| Key | Type | Description |
| --- | --- | --- |
| \`ok\` | \`bool\` | \`true\` if the HTTP status is 2xx. |
| \`status\` | \`number\` | HTTP status code. |
| \`headers\` | \`map\` | Response headers. |
| \`data\` | \`any\` | Parsed JSON response body. |
| \`text\` | \`string\` | Response body as received, before parsing. |

\`text\` is empty when the response has no body, and absent when the body is
bytes rather than text or the client is in test mode.
On error, \`ok\` is \`false\` and \`err\` carries the error message.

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

`}${'' === path ? '' : `${pathLabel(model)}: \`${path}\`

`}`)
  })

})


export {
  ReadmeModel
}
