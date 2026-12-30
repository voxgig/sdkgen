
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, entityName, errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_elixir'


const errors: ErrorsWording = {
  feature: true,
  error: (Name) => ({
    code: 'err.code', status: `${Name}.Error.status(err)`,
    missing: `${Name}.Error.not_found?(err)`, message: 'Exception.message(err)',
  }),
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


const graphql: GraphqlWording = {
  method: 'graphql/3',
  direct: 'direct/2',
  signature: () => 'graphql(client, query, variables \\\\ nil, ctrl \\\\ nil) :: map()',
  types: ['String.t()', 'map()', 'map()'],
  row: () => ['graphql', '(client, query, variables) :: map()'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)} => ${stringLiteral(LANG, value)}`)
    return `\`\`\`elixir
result = ${x.Name}.graphql(sdk,
  ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `,
  ${x.Name}.Helpers.deep(%{${vars.join(', ')}})`})

if Voxgig.Struct.getprop(result, "ok") do
  IO.inspect(Voxgig.Struct.getprop(result, "data"))
else
  IO.puts("request failed: " <> inspect(Voxgig.Struct.getprop(result, "status")) <>
    " " <> inspect(Voxgig.Struct.getprop(result, "err")))
end
\`\`\`

`
  },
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
  graphql,
  explanation,
  station,
}


export {
  WORDING,
}
