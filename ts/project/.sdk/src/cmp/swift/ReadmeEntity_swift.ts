
import { cmp, each, Content, canonToType, canonKey, canonScalarKey, entityIdField, entityOps, matchExampleItems, requestExampleItems, fact, entitySlots, fileMethods, ReadmeEntityActions, ReadmeEntityFiles } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { swiftVarName, swiftListMatch, swiftString } from './utility_swift'
import { fileLang } from './fileexample_swift'

import { LANG, swiftAccessor } from './Language_swift'


// Type names come from the shared canonToType 'swift' column (single source of truth).

function swiftLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return '.null'
  if ('INTEGER' === k) return '.int(1)'
  if ('NUMBER' === k) return '.double(1.0)'
  if ('BOOLEAN' === k) return '.bool(true)'
  if ('ARRAY' === k) return '.list([])'
  if ('OBJECT' === k) return '.map(VMap())'
  return `.string(${swiftString(placeholder)})`
}


// Operation method spelling for Swift: methods over the loose object model,
// taking optional (reqmatch/reqdata, ctrl) and throwing on error. The op
// descriptions are language-agnostic.
const OP_DESC: Record<string, { method: string, desc: string }> = {
  load:   { method: 'load(match, nil)',   desc: 'Load a single entity by match criteria.' },
  list:   { method: 'list(nil, nil)',     desc: 'List entities, optionally matching the given criteria.' },
  create: { method: 'create(data, nil)',  desc: 'Create a new entity with the given data.' },
  update: { method: 'update(data, nil)',  desc: 'Update an existing entity.' },
  patch:  { method: 'patch(data, nil)',   desc: 'Change part of an existing entity.' },
  remove: { method: 'remove(match, nil)', desc: 'Remove the matching entity.' },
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

  // The README shows one entity's files: the first that has a slot.
  const { links, sessions } = fileMethods(model, target)
  const filer = publishedEntities.find((e: any) => 0 < entitySlots(e, { links, sessions }).length)

  Content(`

## Entities

`)

  publishedEntities.map((entity: any) => {
    const opnames = entityOps(entity)
    const fields = Object.values(entity.fields || {})
    const idF = entityIdField(entity)
    // Sanitise the local variable name — a camelCased Swift keyword gets a
    // trailing underscore (swiftVarName) so the snippet compiles.
    const eVar = swiftVarName(entity.name)
    const accessor = swiftAccessor(entity.Name)

    Content(`
### ${entity.Name}

`)

    if (fact(entity, 'desc').inline) {
      Content(`${fact(entity, 'desc').inline}

`)
    }

    Content(`Create an instance: \`let ${eVar} = client.${accessor}()\`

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
      // page_id) — the same shape the runtime resolves path params from, so
      // the example always works.
      const loadItems = matchExampleItems(entity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `VMap([${loadItems.map((it: any) =>
          `(${swiftString(it.name)}, ${swiftLit(it.type,
            it.name === idF ? entity.name + '_id' : it.name)})`).join(', ')}])`
        : 'nil'
      Content(`#### Example: Load

\`\`\`swift
let ${eVar} = try client.${accessor}().load(${loadArg}, nil)
\`\`\`

`)
    }

    if (opnames.includes('list')) {
      Content(`#### Example: List

\`\`\`swift
let ${eVar}List = try client.${accessor}().list(${swiftListMatch(entity)}, nil)
\`\`\`

`)
    }

    if (opnames.includes('create')) {
      // Members come from the SAME shape the runtime validates
      // (opRequestShape): every required member must appear — including a
      // required id and parent keys like page_id — with a real literal.
      const createItems = requestExampleItems(entity, 'create')
        .filter((it: any) => !it.optional)
      Content(`#### Example: Create

\`\`\`swift
let ${eVar} = try client.${accessor}().create(VMap([
`)
      createItems.map((it: any, i: number) => {
        const comma = i < createItems.length - 1 ? ',' : ''
        Content(`    (${swiftString(it.name)}, ${swiftLit(it.type, 'example_' + it.name)})${comma}  // ${canonToType(it.type, LANG)}
`)
      })
      Content(`]), nil)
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
