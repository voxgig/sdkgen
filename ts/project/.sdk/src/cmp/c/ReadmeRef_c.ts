
import { cmp, each, Content, codecTier, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, matchExampleItems, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, optionPath, serverVariableOption, activationNote } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cIdent, cListMatch, cString, cLit, cOptions, quickOptions } from './utility_c'
import { fileLang } from './fileexample_c'
import { cEntityName } from './Language_c'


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

    const optionKeys = 0 === optionDocs(model, ['extend', 'utility'], target).length ? '' :
      'The keys `options` takes are listed under [Client options](#client-options).\n'
    const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
      .map((v: any) => '`' + v.name + '`')
    const server = optionPath(model, serverVariableOption(model))
    const refusal = 0 === required.length || null == server ? '' : `
Construction refuses \`options\` without a \`${server}\` value for ${required.join(' or ')}:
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
${optionKeys}`)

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
      Content(`#### \`Entity* ${ident}_${cEntityName(ent.name)}(${Name}SDK* client, voxgig_value* entopts)\`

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
| \`path\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`method\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`params\` | \`map\` | Path parameter values. |
| \`query\` | \`map\` | Query string parameters, added after a query in the path. |
| \`headers\` | \`map\` | Request headers (merged with defaults). |
| \`body\` | \`any\` | Request body (maps are JSON-serialized). |

#### \`voxgig_value* sdk_prepare(${Name}SDK* client, voxgig_value* fetchargs, PNError** err)\`

Prepare a fetch definition without sending. Returns the fetchdef and sets
\`*err\` on failure.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`vt->data`', direct: '`sdk_direct()`' })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      const idF = entityIdField(ent)
      const evar = cEntityName(ent.name)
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

        ReadmeRefFieldUse({ entity: ent })
      }


      const bodyWords = (opname: string) => ({
        tier: codecTier(target),
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
        values: 'a string value holding the bytes, such as `voxgig_new_string_n`',
        source: 'a `BinaryField` beside the data, through `entity_' + opname +
          '_with(e, data, sources, n, ctrl, &err)`, its source made by ' +
          '`binary_bytes(data, len, name, type)`',
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const list = 'list' === op
          return `Entity* ${evar} = ${acc}(client, NULL);
${list ? 'Entity** results' : 'Entity* result'} = ${evar}->vt->${op}(${evar}, cmap(${args.length},
${args.map((it) => `    ${cString(it.name)}, ${cLit(it.type, it.text)}`).join(',\n')}
), NULL, &err);
${list ? `for (size_t i = 0; results && results[i]; i++) {
    printf("%s\\n", voxgig_to_json(results[i]->vt->data(results[i], NULL)));
}` : `if (result) {
    printf("%s\\n", voxgig_to_json(result->vt->data(result, NULL)));
}`}`
        },
      })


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
            const note = bodyNote(ent.op[opname], bodyWords(opname))
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })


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

      const off = activeFeatures.filter((f: any) => !f.on)
      if (0 < off.length) {
        const auth = fact(model.main[KIT], 'auth')
        // getenv(), which reads the credential, is in <stdlib.h>.
        const includes = auth.refuses ? '#include <stdlib.h>\n#include "core/api.h"\n\n' : ''
        const options = quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'v_bool(true)']),
          off.map((f: any) => f.name))
        Content(`

${activationNote(off)}

\`\`\`c
${includes}PNError* err = NULL;
${Name}SDK* client = ${ident}_sdk_new(${cOptions(options, 2)}, &err);
\`\`\`

`)
      }
      ReadmeRefFeatures({ target })
    }

  })
})


export {
  ReadmeRef
}
