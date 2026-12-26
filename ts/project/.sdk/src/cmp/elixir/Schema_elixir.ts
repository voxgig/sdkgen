import {
  Content,
  File,
  Folder,
  cmp,
  fact,
  entitySpecMap,
  optionSpec,
  optionTable,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


import {
  elixirString,
  formatElixir,
} from './utility_elixir'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model
  const Name = model.const.Name

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = Object.fromEntries(optionTable(model, target.name)
    .map(({ id, ...entry }: any) => [id, entry]))

  Folder({ name: 'lib' }, () => {

  File({ name: 'schema.ex' }, () => {
    Content(`# ${Name} ${fact(target, 'title')} SDK: generated schemas. Do not edit.
#
# Generated from the model: \`main.kit.optspec\` and each feature's
# \`config.options\` for OPTSPEC; the option records for OPTION; entity
# \`fields{}.type\` for ENTITYSPEC.

defmodule ${Name}.Schema do
  @optspec_data ${elixirString(JSON.stringify(optspec))}

  @entityspec_data ${elixirString(JSON.stringify(entityspec))}

  # Each option by id: its slot in the table make_options builds, the path a
  # caller sets it at, the earlier paths a caller is refused at, and its flags.
  # Plain terms, so a module may read them as it compiles.
  @option ${formatElixir(option, 1)}

  # Parsed once per VM and held in :persistent_term. The parse yields struct
  # nodes, which are handles into this VM's heap, so a compile-time literal
  # would point into the heap of whichever VM compiled the module.
  def optspec, do: memo(:optspec, @optspec_data)

  def entityspec, do: memo(:entityspec, @entityspec_data)

  def option, do: @option

  defp memo(name, data) do
    key = {__MODULE__, name}

    case :persistent_term.get(key, nil) do
      nil ->
        # Kept: parsed inside a caller's struct scope, it would be freed with it.
        spec = Voxgig.Struct.keep(${Name}.Json.parse(data))
        :persistent_term.put(key, spec)
        spec

      spec ->
        spec
    end
  end
end
`)
  })

  })
})


export {
  Schema
}
