
import type { ErrorsWording, ExplanationWording, GraphqlWording, IntroWording, StationWording, Wording } from '@voxgig/sdkgen'

import { introCall, optionMap, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_rb'


const quoted = (v: string) => JSON.stringify(v)


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.not_found?', message: 'err.message',
  }),
  entity: ({ call, op }) => `Entity operations raise on failure, so rescue them:

\`\`\`ruby
begin
  ${call.resultVar} = ${call.expr}
rescue => err
  warn "${op} failed: #{err}"
end
\`\`\`

`,
  direct: (r) => `\`direct\` does **not** raise — it returns the result hash. Branch on
\`ok\`; on failure \`status\` holds the HTTP status (for error responses) and
\`err\` holds a transport error, so read both defensively:

\`\`\`ruby
result = client.direct({
  "path" => ${stringLiteral(LANG, r.path)},
  "method" => "${r.method}",
  "params" => { ${stringLiteral(LANG, r.param)} => "example_id" },
})

warn "request failed: #{result["err"] || "HTTP #{result["status"]}"}" unless result["ok"]
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql',
  direct: 'direct',
  signature: () => 'graphql(query, variables = nil, ctrl = nil) -> Hash',
  types: ['String', 'Hash', 'Hash'],
  row: () => ['graphql', '(query, variables = nil, ctrl = nil) -> Hash'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)} => ${stringLiteral(LANG, value)}`)
    return `\`\`\`ruby
result = client.graphql(
  ${stringLiteral(LANG, x.text)},${0 === vars.length ? '' : `
  { ${vars.join(', ')} },`}
)

if result["ok"]
  puts result["data"]
else
  warn "request failed: #{result["status"]} #{result["err"]}"
end
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a Ruby class
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
  entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`ruby
${eLower} = client.${eName}
${eLower}.${op}(${arg})

# ${eLower}.data_get now returns the ${eLower} data from the last ${op}
# ${eLower}.match_get returns the last match criteria
\`\`\`

Call \`make\` to create a fresh instance with the same configuration
but no stored state.

`,
  direct: `\`direct\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`prepare\` builds the request without sending it — useful
for debugging or custom transport.

`,
}


const station: StationWording = {
  connect: true,
  registers: true,
  checkout: 'ruby',
  loader: (Name) => Name + '_sdk',
  options: 'options',
  prepare: 'prepare',
}


const intro: IntroWording = {
  rank: 60,
  example: (x) => {
    const call = introCall(LANG, x)
    const args = optionMap(x.needs, { open: '{', close: '}', sep: ' => ', key: quoted, str: quoted })
    return `client = ${x.Name}SDK.new${'' === args ? '' : '(' + args + ')'}` +
      (call ? `\n${call.resultVar} = ${call.expr}` : '')
  },
}


const WORDING: Wording = {
  errors,
  graphql,
  explanation,
  station,
  intro,
}


export {
  WORDING,
}
