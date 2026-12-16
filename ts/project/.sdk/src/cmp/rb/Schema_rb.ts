import {
  Content,
  File,
  cmp,
  fact,
  entitySpecMap,
  optionSpec,
  optionTable,
  rawStringLiteral,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = Object.fromEntries(optionTable(model, target.name)
    .map(({ id, ...entry }: any) => [id, entry]))

  File({ name: 'schema.' + target.ext }, () => {
    Content(`# ${model.const.Name} ${fact(target, 'title')} SDK: generated schemas. Do not edit.
#
# Generated from the model: \`main.kit.optspec\` and each feature's
# \`config.options\` for OPTSPEC; the option records for OPTION; entity
# \`fields{}.type\` for ENTITYSPEC.

require 'json'

module ${model.const.Name}Schema

  OPTSPEC_DATA = ${rawStringLiteral(JSON.stringify(optspec))}.freeze

  ENTITYSPEC_DATA = ${rawStringLiteral(JSON.stringify(entityspec))}.freeze

  OPTION_DATA = ${rawStringLiteral(JSON.stringify(option))}.freeze

  # Parsed ONCE, at load. The spec is read on every client construction and
  # never mutated, so a per-call parse would be pure waste — and sharing the
  # hash is safe for the same reason: make_options validates AGAINST it and
  # writes into the options, never into the spec.
  OPTSPEC = JSON.parse(OPTSPEC_DATA).freeze

  ENTITYSPEC = JSON.parse(ENTITYSPEC_DATA).freeze

  # Each option by id: its slot in the table make_options builds, the path a
  # caller sets it at, the earlier paths a caller is refused at, and its flags.
  OPTION = JSON.parse(OPTION_DATA).freeze

end
`)
  })
})


export {
  Schema
}
