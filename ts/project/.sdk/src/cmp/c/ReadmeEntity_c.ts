
import { cmp, each, Content, canonKey, entityIdField, entityOps, matchExampleItems, requestExampleItems, fact, entityListVar, entitySlots, fileMethods, ReadmeEntityActions, ReadmeEntityFiles } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cIdent, cListMatch, cString, cLit } from './utility_c'
import { fileLang } from './fileexample_c'

import { LANG, cEntityName } from './Language_c'


// Canonical type sentinel -> a C type name for the field/param tables. The
// runtime is dynamic (every value is a voxgig_value*), so these are the
// documentary C primitive types the field carries.
function cType(type: any): string {
  const k = canonKey(type)
  if ('STRING' === k) return 'char*'
  if ('INTEGER' === k) return 'int64_t'
  if ('NUMBER' === k) return 'double'
  if ('BOOLEAN' === k) return 'bool'
  if ('ARRAY' === k) return 'voxgig_value* (list)'
  if ('OBJECT' === k) return 'voxgig_value* (map)'
  return 'voxgig_value*'
}


// cmap(...) for a set of pairs, or NULL when empty.
function cmapExpr(pairs: string[]): string {
  return pairs.length ? `cmap(${pairs.length}, ${pairs.join(', ')})` : 'NULL'
}


// Operation vtable descriptions (language-agnostic wording, C signatures).
const OP_DESC: Record<string, { method: string, desc: string }> = {
  load:   { method: 'Entity* vt->load(e, reqmatch, ctrl, &err)',   desc: 'Load a single entity by match criteria.' },
  list:   { method: 'Entity** vt->list(e, reqmatch, ctrl, &err)',  desc: 'List entities, optionally matching the given criteria: a `NULL`-terminated array, one per record.' },
  create: { method: 'Entity* vt->create(e, reqdata, ctrl, &err)',  desc: 'Create a new entity with the given data.' },
  update: { method: 'Entity* vt->update(e, reqdata, ctrl, &err)',  desc: 'Update an existing entity.' },
  patch:  { method: 'Entity* vt->patch(e, reqdata, ctrl, &err)',  desc: 'Change part of an existing entity.' },
  remove: { method: 'Entity* vt->remove(e, reqmatch, ctrl, &err)', desc: 'Remove the matching entity, which is returned marked as deleted.' },
}


const ReadmeEntity = cmp(function ReadmeEntity(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const ident = cIdent(model)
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
    const evar = cEntityName(entity.name)
    const acc = `${ident}_${evar}`

    Content(`
### ${entity.Name}

`)

    if (fact(entity, 'desc').inline) {
      Content(`${fact(entity, 'desc').inline}

`)
    }

    Content(`Create an instance: \`Entity* ${evar} = ${acc}(client, NULL);\`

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
        Content(`| \`${field.n}\` | \`${cType(field.t)}\` | ${desc} |
`)
      })

      Content(`
`)
    }

    if (opnames.includes('load')) {
      const loadItems = matchExampleItems(entity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = cmapExpr(loadItems.map((it: any) =>
        `${cString(it.name)}, ${cLit(it.type,
          it.name === idF ? entity.name + '_id' : it.name)}`))
      Content(`#### Example: Load

\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
Entity* loaded = ${evar}->vt->load(${evar}, ${loadArg}, NULL, &err);
if (loaded) {
    printf("%s\\n", voxgig_to_json(loaded->vt->data(loaded, NULL)));
}
\`\`\`

`)
    }

    if (opnames.includes('list')) {
      Content(`#### Example: List

\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
Entity** ${entityListVar(evar, LANG)} = ${evar}->vt->list(${evar}, ${cListMatch(entity)}, NULL, &err);
for (size_t i = 0; ${entityListVar(evar, LANG)} && ${entityListVar(evar, LANG)}[i]; i++) {
    printf("%s\\n", voxgig_to_json(${entityListVar(evar, LANG)}[i]->vt->data(${entityListVar(evar, LANG)}[i], NULL)));
}
\`\`\`

`)
    }

    if (opnames.includes('create')) {
      const createItems = requestExampleItems(entity, 'create')
        .filter((it: any) => !it.optional)
      Content(`#### Example: Create

\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
`)
      if (0 === createItems.length) {
        Content(`Entity* created = ${evar}->vt->create(${evar}, NULL, NULL, &err);
`)
      } else {
        Content(`Entity* created = ${evar}->vt->create(${evar}, cmap(${createItems.length},
`)
        createItems.map((it: any, i: number) => {
          const comma = i < createItems.length - 1 ? ',' : ')'
          Content(`    ${cString(it.name)}, ${cLit(it.type, 'example_' + it.name)}${comma}  // ${cType(it.type)}
`)
        })
        Content(`, NULL, &err);
`)
      }
      Content(`\`\`\`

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
