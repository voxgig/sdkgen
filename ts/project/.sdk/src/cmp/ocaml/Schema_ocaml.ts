import {
  Content,
  File,
  cmp,
  entitySpecMap,
  optionSpec,
  optionTable,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


import {
  ocamlString,
} from './utility_ocaml'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = optionTable(model, target.name).map(optionEntry).join('')

  File({ name: 'sdk_schema.' + target.ext }, () => {

    Content(`(* ${model.const.Name} SDK: generated schemas. Do not edit.
 *
 * Built from the model: main.kit.optspec and each feature's config.options
 * for the option spec; the option records for option_table; entity
 * fields{}.type for the entity specs.
 *
 * opt_spec_value () - the option spec make_options validates client options
 * against. entity_spec_value () - per-entity data and request specs, keyed by
 * entity name. Both parse once and memoise: the spec is read on every client
 * construction and never mutated, so a per-call parse would be pure waste.
 *
 * The returned values are SHARED: treat them as read-only. make_options
 * validates AGAINST the spec and writes into the options, never into it. *)

open Voxgig_struct
open Sdk_types

let optspec_data = "${ocamlString(JSON.stringify(optspec))}"

let entityspec_data = "${ocamlString(JSON.stringify(entityspec))}"

(* Each option in slot order: the path a caller sets it at, the earlier paths
 * and forms a caller is refused at, and its flags. *)
let option_table : option_entry array = [|
${option}|]

let optspec_memo : value option ref = ref None

let entityspec_memo : value option ref = ref None

let opt_spec_value () : value =
  match !optspec_memo with
  | Some v -> v
  | None ->
    let v = Sdk_json.json_read optspec_data in
    optspec_memo := Some v;
    v

let entity_spec_value () : value =
  match !entityspec_memo with
  | Some v -> v
  | None ->
    let v = Sdk_json.json_read entityspec_data in
    entityspec_memo := Some v;
    v
`)
  })
})


// Only what differs from a blank entry is written.
function optionEntry(entry: any): string {
  const text = (val: any) => '"' + ocamlString(String(val)) + '"'
  const list = (vals: string[]) => '[' + vals.map(text).join('; ') + ']'
  const some = (val: any) => 'Some ' + text(val)
  const fields = ['oe_id = ' + text(entry.id), 'oe_slot = ' + entry.slot,
    'oe_path = ' + text(entry.path), 'oe_keys = ' + list(String(entry.path).split('.'))]
  if (null != entry.home) fields.push('oe_home = ' + some(entry.home))
  if (0 < entry.was.length) fields.push('oe_was = ' + list(entry.was))
  for (const flag of ['active', 'required', 'secret']) {
    if (true === entry[flag]) fields.push('oe_' + flag + ' = true')
  }
  if (null != entry.retired) fields.push('oe_retired = ' + some(entry.retired))
  if (null != entry.unused) fields.push('oe_unused = ' + some(entry.unused))
  for (const held of ['default', 'example']) {
    if (undefined !== entry[held]) {
      fields.push('oe_' + held + ' = Sdk_json.json_read ' + text(JSON.stringify(entry[held])))
    }
  }
  if (null != entry.earlier) {
    const earlier = entry.earlier
    fields.push('oe_earlier = Some { ' + ['at', 'from', 'code', 'text']
      .map((k) => 'oee_' + k + ' = ' + text(earlier[k])).join('; ') + ' }')
  }
  if (null != entry.feature) fields.push('oe_feature = ' + some(entry.feature))
  if (null != entry.key) fields.push('oe_key = ' + some(entry.key))
  return '  { blank_option with ' + fields.join('; ') + ' };\n'
}


export {
  Schema
}
