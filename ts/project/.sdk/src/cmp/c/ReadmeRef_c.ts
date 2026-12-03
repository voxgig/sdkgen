
import { cmp, each, Content, codecTier, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, matchExampleItems, requestExampleItems, featureDocs, fact, clientOptions, requiredItems } from '@voxgig/sdkgen'
import { ReadmeRefFeatures, ReadmeRefOptions, ReadmeRefServers } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cIdent, cVarName, cListMatch, cString } from './utility_c'


// Canonical type sentinel -> a C type name for the field/param tables.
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


// A type-correct C expression constructing a voxgig struct Value.
function cLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'v_null()'
  if ('INTEGER' === k || 'NUMBER' === k) return 'v_num(1)'
  if ('BOOLEAN' === k) return 'v_bool(true)'
  if ('ARRAY' === k) return 'v_list()'
  if ('OBJECT' === k) return 'v_map()'
  return `v_str(${cString(placeholder)})`
}


// cmap(...) for a set of pairs, or NULL when empty.
function cmapExpr(pairs: string[]): string {
  return pairs.length ? `cmap(${pairs.length}, ${pairs.join(', ')})` : 'NULL'
}



const LIST_ALL = ' The match is optional — pass `NULL` to list all records.'

const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const ident = cIdent(model)
  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)

  const OP_SIGNATURES: Record<string, { sig: string, desc: string }> = {
    load: {
      sig: 'Entity* vt->load(Entity* e, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err)',
      desc: 'Load a single entity matching the given criteria. Returns the entity, whose record `vt->data` reads, or `NULL` with `*err` set on failure.',
    },
    list: {
      sig: 'Entity** vt->list(Entity* e, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err)',
      desc: 'List entities matching the given criteria.' + LIST_ALL + ' Returns a `NULL`-terminated array of entities, one per record, or `NULL` with `*err` set on failure.',
    },
    create: {
      sig: 'Entity* vt->create(Entity* e, voxgig_value* reqdata, voxgig_value* ctrl, PNError** err)',
      desc: 'Create a new entity with the given data. Returns the created entity, or `NULL` with `*err` set on failure.',
    },
    update: {
      sig: 'Entity* vt->update(Entity* e, voxgig_value* reqdata, voxgig_value* ctrl, PNError** err)',
      desc: 'Update an existing entity. The data must include the entity id. Returns the updated entity, or `NULL` with `*err` set on failure.',
    },
    patch: {
      sig: 'Entity* vt->patch(Entity* e, voxgig_value* reqdata, voxgig_value* ctrl, PNError** err)',
      desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity id. Returns the patched entity, or `NULL` with `*err` set on failure.',
    },
    remove: {
      sig: 'Entity* vt->remove(Entity* e, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err)',
      desc: 'Remove the entity matching the given criteria. Returns the entity, marked as deleted, or `NULL` with `*err` set on failure.',
    },
  }


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## ${Name}SDK

### Constructor

`)

    // A closed value union holds no feature instance, so there is no `extend`.
    const OPTION_KIND: Record<string, string> = { string: 'string', map: 'map', list: '' }
    const optionRows = clientOptions(model).filter((o: any) => 'extend' !== o.name)
      .map((o: any) => '| `' + o.name + '` | `' + OPTION_KIND[o.kind] + '` | ' + o.desc + ' |\n').join('')
    const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
      .map((v: any) => '`' + v.name + '`')
    const refusal = 0 === required.length ? '' : `
Construction refuses \`options\` without a \`server\` value for ${required.join(' or ')}:
\`${ident}_sdk_new\` returns \`NULL\` and sets \`*err\` to a \`PNError\` whose
\`code\` is \`server_var_required\` and whose message names the variable.
`

    Content(`\`\`\`c
#include "core/api.h"

PNError* err = NULL;
${Name}SDK* client = ${ident}_sdk_new(options, &err);
\`\`\`

Create a new SDK client instance. \`options\` is a \`voxgig_value*\` map
(\`NULL\` for none).
${refusal}
**Parameters (\`options\` map keys):**

| Key | Value type | Description |
| --- | --- | --- |
${optionRows}
`)

    ReadmeRefServers({ target })


    Content(`
### Test Constructor

`)

    Content(`#### \`${Name}SDK* test_sdk(voxgig_value* testopts, voxgig_value* sdkopts)\`

Create a test client with mock features active. Both arguments may be
\`NULL\`.

\`\`\`c
${Name}SDK* client = test_sdk(NULL, NULL);
\`\`\`

`)


    Content(`
### Entity Accessors

`)


    // Entity accessor functions
    publishedEntities.map((ent: any) => {
      Content(`#### \`Entity* ${ident}_${cVarName(ent.name)}(${Name}SDK* client, voxgig_value* entopts)\`

Create a new \`${ent.Name}\` entity instance. Pass \`NULL\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`voxgig_value* sdk_direct(${Name}SDK* client, voxgig_value* fetchargs, PNError** err)\`

Make a direct HTTP request to any API endpoint. Returns a result map with
\`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This escape
hatch never sets \`*err\` for a non-2xx response — branch on
\`getp(result, "ok")\`.

**Parameters (\`fetchargs\` map keys):**

| Key | Value type | Description |
| --- | --- | --- |
| \`path\` | \`string\` | URL path with optional \`{param}\` placeholders. |
| \`method\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`params\` | \`map\` | Path parameter values. |
| \`query\` | \`map\` | Query string parameters. |
| \`headers\` | \`map\` | Request headers (merged with defaults). |
| \`body\` | \`any\` | Request body (maps are JSON-serialized). |

#### \`voxgig_value* sdk_prepare(${Name}SDK* client, voxgig_value* fetchargs, PNError** err)\`

Prepare a fetch definition without sending. Returns the fetchdef and sets
\`*err\` on failure.

`)


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      const idF = entityIdField(ent)
      const evar = cVarName(ent.name)
      const acc = `${ident}_${evar}`

      Content(`
---

## ${ent.Name}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
\`\`\`

`)


      // Field schema
      if (fields.length > 0) {
        Content(`### Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
`)
        each(fields, (field: any) => {
          const req = field.r ? 'Yes' : 'No'
          const desc = fact(model.main[KIT], 'field')[ent.name]?.[field.n]?.desc.cell ?? ''
          Content(`| \`${field.n}\` | \`${cType(field.t)}\` | ${req} | ${desc} |
`)
        })

        Content(`
`)

        // Field operations breakdown
        const hasFieldOps = fields.some((f: any) => f.op && Object.keys(f.op).length > 0)
        if (hasFieldOps) {
          const opcols = ['load', 'list', 'create', 'update', 'patch', 'remove']
            .filter((op: string) => opnames.includes(op))
          Content(`### Field Usage by Operation

| Field | ${opcols.join(' | ')} |
| --- | ${opcols.map(() => '---').join(' | ')} |
`)
          each(fields, (field: any) => {
            const fops = field.op || {}
            const cols = opcols.map((op: string) => {
              const fop = fops[op]
              if (null == fop) return '-'
              if (fop.active === false) return '-'
              return 'Yes'
            })
            Content(`| \`${field.n}\` | ${cols.join(' | ')} |
`)
          })

          Content(`
`)
        }
      }


      // Operation details
      if (opnames.length > 0) {
        Content(`### Operations

`)

        opnames.map((opname: string) => {
          const info = OP_SIGNATURES[opname]
          if (!info) return
          const needs = requiredItems(ent, opname).map((it: any) => it.name)
          const desc = info.desc.replace(' The data must include the entity id.',
            null != idF && needs.includes(idF) ? ' The data must include the entity `' + idF + '`.' : '')
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = cmapExpr(matchItems.map((it: any) =>
              `${cString(it.name)}, ${cLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)}`))
            Content(`\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
Entity* result = ${evar}->vt->${opname}(${evar}, ${arg}, NULL, &err);
if (result) {
    printf("%s\\n", voxgig_to_json(result->vt->data(result, NULL)));
}
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
Entity** results = ${evar}->vt->list(${evar}, ${cListMatch(ent)}, NULL, &err);
for (size_t i = 0; results && results[i]; i++) {
    printf("%s\\n", voxgig_to_json(results[i]->vt->data(results[i], NULL)));
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
`)
            if (0 === createItems.length) {
              Content(`Entity* result = ${evar}->vt->create(${evar}, NULL, NULL, &err);
`)
            } else {
              Content(`Entity* result = ${evar}->vt->create(${evar}, cmap(${createItems.length},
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
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updatePairs = updateItems.map((it: any) =>
              `${cString(it.name)}, ${cLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)}`)
            Content(`\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
Entity* result = ${evar}->vt->${opname}(${evar}, ${cmapExpr(updatePairs)}, NULL, &err);
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], {
              tier: codecTier(target),
              values: 'a string value holding the bytes, such as `voxgig_new_string_n`',
              source: 'a `BinaryField` beside the data, through `entity_' + opname +
                '_with(e, data, sources, n, ctrl, &err)`, its source made by ' +
                '`binary_bytes(data, len, name, type)`',
            })
            if ('' !== note) Content(note)
          }
        })
      }


      // Common methods
      Content(`### Common Methods

#### \`voxgig_value* vt->data(Entity* e, voxgig_value* args)\`

Get the entity data. Pass a map to set it.

#### \`voxgig_value* vt->matchv(Entity* e, voxgig_value* args)\`

Get the entity match criteria. Pass a map to set it.

#### \`Entity* vt->make(Entity* e)\`

Create a new \`${ent.Name}\` entity instance with the same options.

#### \`const char* vt->get_name(Entity* e)\`

Return the entity name.

`)
    })


    // A closed value union holds no feature instance or function, so `extend`
    // and `utility` change nothing here.
    ReadmeRefOptions({ target, omit: ['extend', 'utility'] })


    // Features section
    const activeFeatures = featureDocs(model, target)
    if (activeFeatures.length > 0) {
      Content(`
---

## Features

| Feature | Version | Description |
| --- | --- | --- |
`)

      activeFeatures.map((f: any) => {
        Content(`| \`${f.name}\` | ${f.version} | ${f.titleCell} |
`)
      })

      Content(`

Features are activated via the \`feature\` option:

`)

      Content(`\`\`\`c
PNError* err = NULL;
${Name}SDK* client = ${ident}_sdk_new(cmap(1,
    "feature", cmap(${activeFeatures.length},
`)
      activeFeatures.map((f: any, i: number) => {
        const comma = i < activeFeatures.length - 1 ? ',' : ')'
        Content(`        "${f.name}", cmap(1, "active", v_bool(true))${comma}
`)
      })
      Content(`), &err);
\`\`\`

`)
      ReadmeRefFeatures({ target })
    }

  })
})


export {
  ReadmeRef
}
