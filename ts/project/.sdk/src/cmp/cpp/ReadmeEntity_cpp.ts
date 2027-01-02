
import { cmp, each, Content, canonToType, canonKey, canonScalarKey, entityIdField, entityOps, matchExampleItems, requestExampleItems, fact, entityListVar, entitySlots, fileMethods, ReadmeEntityActions, ReadmeEntityFiles } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cppListMatch, cppEscape } from './utility_cpp'
import { fileLang } from './fileexample_cpp'

import { LANG, cppAccessor } from './Language_cpp'


// Type names come from the shared canonToType 'cpp' column (single source of truth).

// A type-correct C++ literal for a field's canonical type.
function cppLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value(nullptr)'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value(1)'
  if ('BOOLEAN' === k) return 'Value(true)'
  if ('ARRAY' === k) return 'vlist()'
  if ('OBJECT' === k) return 'vmap()'
  return `Value("${cppEscape(placeholder)}")`
}


// Operation method spellings for the C++ target: lowercase methods that take a
// request Value plus the ctrl Value, returning sdk::Value.
const OP_DESC: Record<string, { method: string, desc: string }> = {
  load:   { method: 'load(match, ctrl) -> SdkEntityPtr',   desc: 'Load a single entity by match criteria.' },
  list:   { method: 'list(match, ctrl) -> std::vector<SdkEntityPtr>', desc: 'List entities, optionally matching the given criteria: one entity per record.' },
  create: { method: 'create(data, ctrl) -> SdkEntityPtr',  desc: 'Create a new entity with the given data.' },
  update: { method: 'update(data, ctrl) -> SdkEntityPtr',  desc: 'Update an existing entity.' },
  patch:  { method: 'patch(data, ctrl) -> SdkEntityPtr',  desc: 'Change part of an existing entity.' },
  remove: { method: 'remove(match, ctrl) -> SdkEntityPtr', desc: 'Remove the matching entity, which is returned marked as deleted.' },
}


const ReadmeEntity = cmp(function ReadmeEntity(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const publishedEntities = each(entity)
    .filter((entity: any) => entity.active !== false)

  if (0 === publishedEntities.length) {
    return
  }

  const { links, sessions } = fileMethods(model, target)
  const filer = publishedEntities.find((e: any) => 0 < entitySlots(e, { links, sessions }).length)

  Content(`

## Entities

`)

  publishedEntities.map((entity: any) => {
    const opnames = entityOps(entity)
    const fields = Object.values(entity.fields || {})
    // Model-driven id key: null when this entity has no id-like field.
    const idF = entityIdField(entity)
    // The client accessor is the entity's snake_case name (client->planet()).
    const acc = cppAccessor(entity.name)
    const eVar = acc

    Content(`
### ${entity.Name}

`)

    if (fact(entity, 'desc').inline) {
      Content(`${fact(entity, 'desc').inline}

`)
    }

    Content(`Create an instance: \`auto ${eVar} = client->${acc}();\`

`)

    if (opnames.length > 0) {
      Content(`#### Operations

| Method | Description |
| --- | --- |
`)
      opnames.map((opname: string) => {
        const info = OP_DESC[opname]
        if (info) {
          Content(`| \`${info.method}\` | ${info.desc} |
`)
        }
      })

      Content(`
`)
    }

    ReadmeEntityActions({ entity })

    if (fields.length > 0) {
      Content(`#### Fields

| Field | Type | Description |
| --- | --- | --- |
`)

      each(fields, (field: any) => {
        const desc = fact(model.main[KIT], 'field')[entity.name]?.[field.n]?.desc.cell ?? ''
        Content(`| \`${field.n}\` | \`${canonToType(field.t, LANG).replace(/\|/g, '\\|')}\` | ${desc} |
`)
      })

      Content(`
`)
    }

    if (opnames.includes('load')) {
      // The id key plus every REQUIRED match key (parent path params like
      // page_id) — the same shape the runtime resolves path params from.
      const loadItems = matchExampleItems(entity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `vmap({${loadItems.map((it: any) =>
          `{"${cppEscape(it.name)}", ${cppLit(it.type,
            it.name === idF ? entity.name + '_id' : it.name)}}`).join(', ')}})`
        : 'Value::undef()'
      Content(`#### Example: Load

\`\`\`cpp
SdkEntityPtr ${eVar} = client->${acc}()->load(${loadArg}, Value::undef());
std::cout << Struct::jsonify(${eVar}->data()) << std::endl;
\`\`\`

`)
    }

    if (opnames.includes('list')) {
      Content(`#### Example: List

\`\`\`cpp
std::vector<SdkEntityPtr> ${entityListVar(eVar, LANG)} = client->${acc}()->list(${cppListMatch(entity)}, Value::undef());
for (const auto& ${eVar} : ${entityListVar(eVar, LANG)}) {
  std::cout << Struct::jsonify(${eVar}->data()) << std::endl;
}
\`\`\`

`)
    }

    if (opnames.includes('create')) {
      // Members come from the SAME shape the runtime validates
      // (opRequestShape): every required member must appear.
      const createItems = requestExampleItems(entity, 'create')
        .filter((it: any) => !it.optional)
      Content(`#### Example: Create

\`\`\`cpp
SdkEntityPtr ${eVar} = client->${acc}()->create(vmap({
`)
      createItems.map((it: any) => {
        Content(`    {"${cppEscape(it.name)}", ${cppLit(it.type, 'example_' + it.name)}},  // ${canonToType(it.type, LANG)}
`)
      })
      Content(`}), Value::undef());
\`\`\`

`)
    }

    if (entity === filer) {
      ReadmeEntityFiles({ target, entity, lang: fileLang(model, entity, target) })
    }
  })
})


export {
  ReadmeEntity
}
