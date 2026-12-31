
import { cmp, each, Content, codecTier, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, matchExampleItems, requestExampleItems, featureDocs, fact, optionDocs, requiredItems, activationNote } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { ocamlListMatch, ocamlString, ocamlOptions, quickOptions } from './utility_ocaml'
import { fileLang } from './fileexample_ocaml'
import { ocamlAccessor } from './Language_ocaml'


// A type-correct OCaml `value` literal. Strings render the quoted placeholder.
function ocamlLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Null'
  if ('INTEGER' === k || 'NUMBER' === k) return '(Num 1.)'
  if ('BOOLEAN' === k) return '(Bool true)'
  if ('ARRAY' === k) return '(empty_list ())'
  if ('OBJECT' === k) return '(empty_map ())'
  return `(Str "${ocamlString(placeholder)}")`
}


// The logical OCaml type of a field's canonical type (every field is carried
// inside the dynamic `value` variant).
function ocamlType(type: any): string {
  const k = canonKey(type)
  if ('INTEGER' === k) return 'int'
  if ('NUMBER' === k) return 'float'
  if ('BOOLEAN' === k) return 'bool'
  if ('STRING' === k) return 'string'
  if ('ARRAY' === k) return 'value list'
  if ('OBJECT' === k) return 'value map'
  return 'value'
}


const LIST_ALL = ' The match is optional \u2014 pass `(empty_map ())` to list all records.'

const OP_SIGNATURES: Record<string, { sig: string, returns: string, desc: string }> = {
  load: {
    sig: 'e_load reqmatch ctrl : entity_obj',
    returns: 'the entity',
    desc: 'Load a single entity matching the given criteria. Resolves to the entity, whose record `e_data_get` reads, and raises on error.',
  },
  list: {
    sig: 'e_list reqmatch ctrl : entity_obj list',
    returns: 'one entity per record',
    desc: 'List entities matching the given criteria.' + LIST_ALL + ' Resolves to one entity per record and raises on error.',
  },
  create: {
    sig: 'e_create reqdata ctrl : entity_obj',
    returns: 'the created entity',
    desc: 'Create a new entity with the given data. Resolves to the created entity and raises on error.',
  },
  update: {
    sig: 'e_update reqdata ctrl : entity_obj',
    returns: 'the updated entity',
    desc: 'Update an existing entity. The data must include the entity `id`. Resolves to the updated entity and raises on error.',
  },
  patch: {
    sig: 'e_patch reqdata ctrl : entity_obj',
    returns: 'the patched entity',
    desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity `id`. Resolves to the patched entity and raises on error.',
  },
  remove: {
    sig: 'e_remove reqmatch ctrl : entity_obj',
    returns: 'the removed entity',
    desc: 'Remove the entity matching the given criteria. Resolves to the entity, marked as deleted (`e_deleted`); it keeps the data it held. Raises on error.',
  },
}



const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## Sdk_client

### Constructor

`)

    const listed = 0 === optionDocs(model, ['extend', 'utility'], target).length ? '' :
      ', listed under [Client options](#client-options)'

    Content(`\`\`\`ocaml
open Voxgig_struct
open Sdk_helpers
open Sdk_types

let client = Sdk_client.make options
\`\`\`

Create a new SDK client instance from a \`value\` options map. Use
\`Sdk_client.make0 ()\` for defaults.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`options\` | \`value\` | SDK configuration options (a Map)${listed}. |
`)

    ReadmeRefServers({ target })


    Content(`
### Static constructors

`)

    Content(`#### \`Sdk_client.test testopts sdkopts\`

Create a test client with mock features active. Both arguments may be \`Noval\`
(\`Sdk_client.test ()\` uses defaults, \`Sdk_client.test_with\` takes explicit
options).

\`\`\`ocaml
let client = Sdk_client.test ()
\`\`\`

`)


    Content(`
### Instance functions

`)


    // Entity accessor functions
    publishedEntities.map((ent: any) => {
      const fn = ocamlAccessor(ent.name)
      Content(`#### \`Sdk_client.${fn} client entopts : entity_obj\`

Create a new \`${ent.Name}\` entity accessor. Pass \`Noval\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`Sdk_client.direct client fetchargs : value\`

Make a direct HTTP request to any API endpoint. Returns a result \`value\` map
with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure). This
escape hatch never raises — branch on \`getp result "ok"\`.

**Parameters:**

| Name | Type | Description |
| --- | --- | --- |
| \`path\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`method\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`params\` | \`map\` | Path parameter values. |
| \`query\` | \`map\` | Query string parameters, added after a query in the path. |
| \`headers\` | \`map\` | Request headers (merged with defaults). |
| \`body\` | \`value\` | Request body (Maps are JSON-serialized). |

**Returns:** a result \`value\` map.

#### \`Sdk_client.prepare client fetchargs : value\`

Prepare a fetch definition without sending. Returns the \`fetchdef\` and raises
on error.

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`e_data_get`', direct: '`Sdk_client.direct`' })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      const idF = entityIdField(ent)
      const fn = ocamlAccessor(ent.name)

      Content(`
---

## ${ent.Name}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`ocaml
let ${fn} = Sdk_client.${fn} client Noval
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
          Content(`| \`${field.n}\` | \`${ocamlType(field.t)}\` | ${req} | ${desc} |
`)
        })

        Content(`
`)

        ReadmeRefFieldUse({ entity: ent })
      }


      const bodyWords = () => ({
        tier: codecTier(target),
        values: 'a `Str` holding the bytes',
        source: 'a source made by `Sdk_binary.bytes ?name ?type_ data`, beside the data in `~sources`',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const call = `(Sdk_client.${fn} client Noval).e_${op} (jo [
${args.map((it) => `    ("${ocamlString(it.name)}", ${ocamlLit(it.type, it.text)});\n`).join('')}]) Noval`
          return 'list' === op ? `let results = ${call} in
List.iter (fun e -> print_endline (stringify (e.e_data_get ()))) results` :
            `let result = ${call}
let result_data = result.e_data_get ()`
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
          const desc = info.desc.replace(' The data must include the entity `id`.',
            null != idF && needs.includes(idF) ? ' The data must include the entity `' + idF + '`.' : '')
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `jo [${matchItems.map((it: any) =>
                `("${ocamlString(it.name)}", ${ocamlLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)})`).join('; ')}]`
              : 'Noval'
            Content(`\`\`\`ocaml
let result = (Sdk_client.${fn} client Noval).${'load' === opname ? 'e_load' : 'e_remove'} (${arg}) Noval
let result_data = result.e_data_get ()
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`ocaml
(* One ENTITY per record; the record is reached with e_data_get. *)
let results = (Sdk_client.${fn} client Noval).e_list ${ocamlListMatch(ent)} Noval in
List.iter (fun e -> print_endline (stringify (e.e_data_get ()))) results
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`ocaml
let result = (Sdk_client.${fn} client Noval).e_create (jo [
`)
            createItems.map((it: any) => {
              Content(`    ("${ocamlString(it.name)}", ${ocamlLit(it.type, 'example_' + it.name)});  (* ${ocamlType(it.type)} *)
`)
            })
            Content(`]) Noval
let result_data = result.e_data_get ()
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `    ("${ocamlString(it.name)}", ${ocamlLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)});\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    (* ', ' *)')

            Content(`\`\`\`ocaml
let result = (Sdk_client.${fn} client Noval).e_${opname} (jo [
${updateLines}]) Noval
let result_data = result.e_data_get ()
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], bodyWords())
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })


      // Common fields
      Content(`### Common Fields

#### \`e_data_get : unit -> value\`

Get the entity data.

#### \`e_data_set : value -> unit\`

Set the entity data.

#### \`e_match_get : unit -> value\`

Get the entity match criteria.

#### \`e_match_set : value -> unit\`

Set the entity match criteria.

#### \`e_make : unit -> entity_obj\`

Create a new \`${ent.Name}\` entity accessor with the same options.

#### \`e_name : string\`

The entity name.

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
        const options = quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'Bool true']),
          off.map((f: any) => f.name))
        Content(`

${activationNote(off)}

\`\`\`ocaml
let client = Sdk_client.make (${ocamlOptions(options, '', 2)})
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
