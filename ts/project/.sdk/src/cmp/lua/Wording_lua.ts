
import type { ErrorsWording, ExplanationWording, GraphqlWording, IntroWording, StationWording, Wording } from '@voxgig/sdkgen'

import { introCall, optionMap, stringLiteral } from '@voxgig/sdkgen'

import { LANG, luaKey } from './Language_lua'


const quoted = (v: string) => JSON.stringify(v)


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err:not_found()', message: 'err.msg',
  }),
  entity: ({ call, op }) => `Entity operations return \`(value, err)\`. Check \`err\` before using
the value:

\`\`\`lua
local ${call.resultVar}, err = ${call.expr}
if err then error(err) end
\`\`\`

`,
  direct: (r) => `\`direct\` gives a failure in its result, and the \`err\` beside it is
always \`nil\`. Branch on \`ok\`; on failure \`status\` holds the HTTP status
(for error responses) and \`err\` holds the error:

\`\`\`lua
local result = client:direct({
  path = ${stringLiteral(LANG, r.path)},
  method = "${r.method}",
  params = { ${luaKey(r.param)} = "example_id" },
})
if not result.ok then
  print("request failed: " .. tostring(result.status) .. " " .. tostring(result.err))
end
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql',
  direct: 'direct',
  signature: () => 'graphql(query, variables, ctrl) -> table, err',
  types: ['string', 'table', 'table'],
  row: () => ['graphql', '(query, variables, ctrl) -> table, err'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${luaKey(name)} = ${stringLiteral(LANG, value)}`)
    return `\`\`\`lua
local result = client:graphql(
  ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `,
  { ${vars.join(', ')} }`}
)

if result.ok then
  print(result.data)
else
  print("request failed: " .. tostring(result.status) .. " " .. tostring(result.err))
end
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a Lua table
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
  entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`lua
local ${eLower} = client:${eName}()
${eLower}:${op}(${arg})

-- ${eLower}:data_get() now returns the ${eLower} data from the last ${op}
-- ${eLower}:match_get() returns the last match criteria
\`\`\`

Call \`make()\` to create a fresh instance with the same configuration
but no stored state.

`,
  direct: `\`direct()\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`prepare()\` builds the request without sending it — useful
for debugging or custom transport.

`,
}


const station: StationWording = {
  connect: true,
  frontDoor: false,
  tagged: false,
  envSecret: true,
  vendored: true,
}


const intro: IntroWording = {
  rank: 70,
  example: (x) => {
    const call = introCall(LANG, x)
    const args = optionMap(x.needs,
      { open: '{', close: '}', sep: ' = ', key: (k) => '[' + quoted(k) + ']', str: quoted })
    return `local client = sdk.new(${args})` +
      (call ? `\nlocal ${call.resultVar}, err = ${call.expr}` : '')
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
