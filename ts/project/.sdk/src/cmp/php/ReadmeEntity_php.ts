
import { cmp, each, Content, canonToType, canonKey, canonScalarKey, entityIdField, entityOps, listMatchArg, matchExampleItems, litString, requestExampleItems, fact, entityListVar, entitySlots, fileMethods, ReadmeEntityActions, ReadmeEntityFiles } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { fileLang } from './fileexample_php'

import { LANG, phpEntityAccessor } from './Language_php'


// A type-correct, executable PHP literal for a param: numeric/boolean/array
// params render a typed literal; strings render the quoted placeholder (the
// doc test EXECUTES runnable blocks, so a comment placeholder would not
// parse).
function phpLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k || 'OBJECT' === k) return '[]'
  return litString(LANG, placeholder)
}


// Operation method spelling differs between Go and other languages — Go
// uses PascalCase methods with explicit ctrl arg, others use lowercase
// methods with optional ctrl. The op descriptions are language-agnostic.
const OP_DESC: Record<string, { method: string, desc: string }> = {
  load:   { method: 'load(match)',   desc: 'Load a single entity by match criteria.' },
  list:   { method: 'list(match)',   desc: 'List entities matching the criteria.' },
  create: { method: 'create(data)',  desc: 'Create a new entity with the given data.' },
  update: { method: 'update(data)',  desc: 'Update an existing entity.' },
  patch:  { method: 'patch(data)',   desc: 'Change part of an existing entity.' },
  remove: { method: 'remove(match)', desc: 'Remove the matching entity.' },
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

    Content(`
### ${entity.Name}

`)

    if (fact(entity, 'desc').inline) {
      Content(`${fact(entity, 'desc').inline}

`)
    }

    Content(`Create an instance: \`$${entity.name} = $client->${phpEntityAccessor(entity.Name)}();\`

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
      const loadItems = matchExampleItems(entity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `[${loadItems.map((it: any) =>
          `${litString(LANG, it.name)} => ${phpLit(it.type,
            it.name === idF ? entity.name + '_id' : it.name)}`).join(', ')}]`
        : ''
      Content(`#### Example: Load

\`\`\`php
// load() returns the ENTITY — call data_get() for the ${entity.Name} record (throws on error).
$${entity.name} = $client->${phpEntityAccessor(entity.Name)}()->load(${loadArg});
\`\`\`

`)
    }

    if (opnames.includes('list')) {
      Content(`#### Example: List

\`\`\`php
// list() returns an array of ${entity.Name} entities, one per record (throws on error).
$${entityListVar(entity.name, LANG)} = $client->${phpEntityAccessor(entity.Name)}()->list(${listMatchArg(LANG, entity)});
\`\`\`

`)
    }

    if (opnames.includes('create')) {
      // Members come from the SAME shape the runtime validates
      // (opRequestShape): every required member must appear — including a
      // required id and parent keys like page_id.
      const createItems = requestExampleItems(entity, 'create')
        .filter((it: any) => !it.optional)
      Content(`#### Example: Create

\`\`\`php
$${entity.name} = $client->${phpEntityAccessor(entity.Name)}()->create([
`)
      createItems.map((it: any) => {
        Content(`    ${litString(LANG, it.name)} => ${phpLit(it.type, 'example_' + it.name)}, // ${canonToType(it.type, LANG)}
`)
      })
      Content(`]);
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
