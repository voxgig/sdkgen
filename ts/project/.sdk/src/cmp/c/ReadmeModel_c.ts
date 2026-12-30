
import {
  cmp, each, Content, isAuthActive, fact, optionDocs, entityOps, entityPath, introOps,
  optionPath, serverVariableOption, graphqlRow, pathLabel,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cIdent } from './utility_c'
import { cEntityName } from './Language_c'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  const ident = cIdent(model)
  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity vtable: emit a row only for
  // operations at least one active entity actually exposes.
  const opUnion = new Set<string>(introOps(model))
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `(Entity*, reqmatch, ctrl, PNError**) -> Entity*` | Load a single entity by match criteria. |',
    list: '| `list` | `(Entity*, reqmatch, ctrl, PNError**) -> Entity**` | List entities matching the criteria: a `NULL`-terminated array, one per record. |',
    create: '| `create` | `(Entity*, reqdata, ctrl, PNError**) -> Entity*` | Create a new entity. |',
    update: '| `update` | `(Entity*, reqdata, ctrl, PNError**) -> Entity*` | Update an existing entity. |',
    patch: '| `patch` | `(Entity*, reqdata, ctrl, PNError**) -> Entity*` | Change part of an existing entity. |',
    remove: '| `remove` | `(Entity*, reqmatch, ctrl, PNError**) -> Entity*` | Remove an entity, which is returned marked as deleted. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')
  const listResult = opUnion.has('list') ? ', and `list` a `NULL`-terminated array\nof entities, one per record' : ''

  // A closed value union holds no feature instance or function: no `extend` or `utility`.
  const optionRows = optionDocs(model, ['extend', 'utility'], target)
    .map((o: any) => '| `' + o.name + '` | ' + o.typeCell + ' | ' + o.desc + ' |\n').join('')
  const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
    .map((v: any) => '`' + v.name + '`')
  const server = optionPath(model, serverVariableOption(model))
  const refusal = 0 === required.length || null == server ? '' : `
Construction refuses \`options\` without a \`${server}\` value for ${required.join(' or ')}:
\`${ident}_sdk_new\` returns \`NULL\` and sets \`*err\` to a \`PNError\` whose
\`code\` is \`server_var_required\` and whose message names the variable.
`

  Content(`### ${Name}SDK

\`\`\`c
#include "core/api.h"

PNError* err = NULL;
${Name}SDK* client = ${ident}_sdk_new(options, &err);
\`\`\`

Creates a new SDK client. \`options\` is a \`voxgig_value*\` map (\`NULL\` for
none) carrying any of the following keys:

| Option | Value type | Description |
| --- | --- | --- |
${optionRows}${refusal}
### test_sdk

\`\`\`c
${Name}SDK* client = test_sdk(testopts, sdkopts);
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be
\`NULL\`.

### ${Name}SDK functions

| Function | Signature | Description |
| --- | --- | --- |
| \`sdk_prepare\` | \`(${Name}SDK*, fetchargs, PNError**) -> voxgig_value*\` | Build an HTTP request definition without sending. |
| \`sdk_direct\` | \`(${Name}SDK*, fetchargs, PNError**) -> voxgig_value*\` | Build and send an HTTP request. Returns a result map (branch on \`ok\`). |${graphqlRow(model, target)}
`)

  each(entityList, (ent: any) => {
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${ident}_${cEntityName(ent.name)}\` | \`(${Name}SDK*, entopts) -> Entity*\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`
### Entity interface (vtable)

All entities share the same \`EntityVT\` vtable, reached via \`e->vt->...\`.

| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`data\` | \`(Entity*, args) -> voxgig_value*\` | Get entity data (pass a map to set). |
| \`matchv\` | \`(Entity*, args) -> voxgig_value*\` | Get entity match criteria (pass a map to set). |
| \`make\` | \`(Entity*) -> Entity*\` | Create a new instance with the same options. |
| \`get_name\` | \`(Entity*) -> const char*\` | Return the entity name. |

### Result shape

Entity operations return the entity${listResult}; \`vt->data\` reads an entity's record. On
failure they return \`NULL\` and set \`*err\` to a \`PNError*\`. Always
initialise \`PNError* err = NULL;\` and check it after the call.

The \`sdk_direct()\` escape hatch never sets \`*err\` for a non-2xx response —
it returns a result map you branch on via \`getp(result, "ok")\`:

| Key | Type | Description |
| --- | --- | --- |
| \`ok\` | \`bool\` | \`true\` if the HTTP status is 2xx. |
| \`status\` | \`number\` | HTTP status code. |
| \`headers\` | \`map\` | Response headers. |
| \`data\` | \`any\` | Parsed JSON response body. |
| \`text\` | \`string\` | Response body as received, before parsing. |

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

`}${'' === path ? '' : `${pathLabel(model)}: \`${path}\`

`}`)
  })

})


export {
  ReadmeModel
}
