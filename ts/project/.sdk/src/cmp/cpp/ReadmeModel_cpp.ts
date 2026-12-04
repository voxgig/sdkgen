
import { cmp, each, Content, isAuthActive, entityClassName, entityCollection, fact, clientOptions, entityOps, entityPath, introOps } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cppVarName } from './utility_cpp'


const ReadmeModel = cmp(function ReadmeModel(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const entityList = each(entity).filter((e: any) => e.active !== false)

  // Model-driven op rows for the shared entity interface: emit a
  // load/list/create/update/remove row only for operations at least one active
  // entity actually exposes — never document an operation no entity has.
  const opUnion = new Set<string>(introOps(model))
  const sameOps = fact(model.main[KIT], 'sharedOps')
  const opRowDefs: Record<string, string> = {
    load: '| `load` | `(reqmatch, ctrl) -> SdkEntityPtr` | Load a single entity by match criteria. Throws on error. |',
    list: '| `list` | `(reqmatch, ctrl) -> std::vector<SdkEntityPtr>` | List entities matching the criteria, one per record. Throws on error. |',
    create: '| `create` | `(reqdata, ctrl) -> SdkEntityPtr` | Create a new entity. Throws on error. |',
    update: '| `update` | `(reqdata, ctrl) -> SdkEntityPtr` | Update an existing entity. Throws on error. |',
    patch: '| `patch` | `(reqdata, ctrl) -> SdkEntityPtr` | Change part of an existing entity. Throws on error. |',
    remove: '| `remove` | `(reqmatch, ctrl) -> SdkEntityPtr` | Remove an entity, which is returned marked as deleted. Throws on error. |',
  }
  const opRows = ['load', 'list', 'create', 'update', 'patch', 'remove']
    .filter((o) => opUnion.has(o)).map((o) => opRowDefs[o] + '\n').join('')
  const listResult = opUnion.has('list') ? ', and `list` a `std::vector` of\nentities, one per record' : ''

  // A closed value union holds no feature instance, so there is no `extend`.
  const OPTION_KIND: Record<string, string> = { string: 'std::string', map: 'Value', list: '' }
  const optionRows = clientOptions(model).filter((o: any) => 'extend' !== o.name)
    .map((o: any) => '| `' + o.name + '` | `' + OPTION_KIND[o.kind] + '` | ' + o.desc + ' |\n').join('')

  Content(`### ${model.const.Name}SDK

\`\`\`cpp
#include "core/sdk.hpp"

using namespace sdk;

auto client = std::make_shared<${model.const.Name}SDK>(options);
\`\`\`

Creates a new SDK client. \`options\` is an \`sdk::Value\` map.

| Option | Type | Description |
| --- | --- | --- |
${optionRows}
### testSDK

\`\`\`cpp
auto client = ${model.const.Name}SDK::testSDK(testopts, sdkopts);
\`\`\`

Creates a test-mode client with mock transport. Both arguments may be
\`Value::undef()\`; a no-arg \`${model.const.Name}SDK::testSDK()\` overload is
also provided.

### ${model.const.Name}SDK methods

| Method | Signature | Description |
| --- | --- | --- |
| \`optionsMap\` | \`() -> Value\` | Deep copy of current SDK options. |
| \`getUtility\` | \`() -> UtilityPtr\` | Copy of the SDK utility object. |
| \`prepare\` | \`(fetchargs) -> Value\` | Build an HTTP request definition without sending. Throws on error. |
| \`direct\` | \`(fetchargs) -> Value\` | Build and send an HTTP request. Returns a result Value (branch on \`ok\`). |
`)

  each(entityList, (ent: any) => {
    const acc = cppVarName(ent.name)
    const article = /^[aeiou]/i.test(ent.Name) ? 'an' : 'a'
    Content(`| \`${acc}\` | \`(entopts) -> std::shared_ptr<${entityClassName(ent, entityCollection(model))}>\` | Create ${article} ${ent.Name} entity instance. |
`)
  })

  Content(`
### Entity interface

${0 === entityList.length ? '' : (sameOps ? 'All entities share the same interface.' :
  'Each entity has only the operations its model declares; see its section below.') + '\n\n'}| Method | Signature | Description |
| --- | --- | --- |
${opRows}| \`data\` | \`(arg) -> Value\` | Get (no arg) or set (with arg) entity data. |
| \`match\` | \`(arg) -> Value\` | Get (no arg) or set (with arg) entity match criteria. |
| \`make\` | \`() -> EntityPtr\` | Create a new instance with the same options. |
| \`getName\` | \`() -> std::string\` | Return the entity name. |

### Result shape

Entity operations return the entity${listResult}; \`data()\` reads an entity's record. They throw
\`sdk::SdkErrorPtr\` on error, so wrap calls in \`try\`/\`catch\` to handle
failures.

The \`direct()\` escape hatch never throws — it returns a result \`Value\`
you branch on via \`getp(result, "ok")\`:

| Key | Type | Description |
| --- | --- | --- |
| \`ok\` | \`bool\` | \`true\` if the HTTP status is 2xx. |
| \`status\` | \`int\` | HTTP status code. |
| \`headers\` | \`Value\` | Response headers. |
| \`data\` | \`Value\` | Parsed JSON response body. |
| \`text\` | \`string\` | Response body as received, before parsing. |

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
