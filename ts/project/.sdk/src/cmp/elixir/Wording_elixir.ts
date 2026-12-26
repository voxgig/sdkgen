
import type { ErrorsWording, ExplanationWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, entityName, errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_elixir'


const errors: ErrorsWording = {
  feature: true,
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const mod = `${x.model.const.Name}.Entity.${entityName(x.ent)}`
    const args = '' === arg ? v : `${v}, ${arg}`
    const body = 'list' === x.op ? `  ${vs} = ${mod}.list(${args})
  for i <- 0..(Voxgig.Struct.size(${vs}) - 1)//1 do
    IO.puts(Voxgig.Struct.jsonify(${mod}.data_get(Voxgig.Struct.getelem(${vs}, i))))
  end` : `  ${v} = ${mod}.${x.op}(${args})
  IO.puts(Voxgig.Struct.jsonify(${mod}.data_get(${v})))`
    return `Entity operations raise on failure, so wrap them in \`try\` / \`rescue\`:

\`\`\`elixir
try do
  ${v} = ${factory}
${body}
rescue
  err -> IO.puts("${x.op} failed: " <> inspect(err))
end
\`\`\`

`
  },
  direct: (r, model) => errorsDirectLead('direct/2', 'raise', 'a result node') +
    `\`\`\`elixir
result = ${model.const.Name}.direct(sdk, ${model.const.Name}.Helpers.deep(%{
  "path" => ${stringLiteral(LANG, r.path)},
  "method" => "${r.method}",
  "params" => %{${stringLiteral(LANG, r.param)} => "example_id"}
}))

unless Voxgig.Struct.getprop(result, "ok") do
  IO.puts("request failed: " <> inspect(Voxgig.Struct.getprop(result, "status")) <>
    " " <> inspect(Voxgig.Struct.getprop(result, "err")))
end
\`\`\`

`,
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a struct value node
carrying a closure for each hook it implements, keyed by pipeline stage
name (e.g. \`PrePoint\`). Each closure receives the context.

`,
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const mod = `${x.model.const.Name}.Entity.${entityName(x.ent)}`
    return explainState(x.op, 'elixir', `${v} = ${factory}
${mod}.${x.op}(${'' === arg ? v : v + ', ' + arg})

# ${mod}.data_get(${v}) now returns the ${v} data from the last ${x.op}
# ${mod}.match_get(${v}) returns the last match criteria`, 'make/1')
  },
  direct: explainDirect('direct/2', 'prepare/2'),
}


const station: StationWording = {
  frontDoor: false,
  tagged: false,
  envSecret: true,
  checkout: 'elixir',
  options: 'options/1',
  prepare: 'prepare/2',
}


const WORDING: Wording = {
  errors,
  explanation,
  station,
}


export {
  WORDING,
}
