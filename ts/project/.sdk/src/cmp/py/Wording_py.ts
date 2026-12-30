
import type { ErrorsWording, ExplanationWording, GraphqlWording, IntroWording, StationWording, Wording } from '@voxgig/sdkgen'

import { introCall, optionMap, stringLiteral } from '@voxgig/sdkgen'

import { LANG, pyAccessor } from './Language_py'


const quoted = (v: string) => JSON.stringify(v)


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.not_found', message: 'str(err)',
  }),
  entity: ({ call, op }) => `Entity operations raise on failure, so wrap them in \`try\` / \`except\`:

\`\`\`python
try:
    ${call.resultVar} = ${call.expr}
    print(${'list' === op ? '[item.data_get() for item in ' + call.resultVar + ']' : call.resultVar + '.data_get()'})
except Exception as err:
    print(f"${op} failed: {err}")
\`\`\`

`,
  direct: (r) => `\`direct()\` does **not** raise — it returns the result envelope. Branch
on \`ok\`; on failure \`status\` holds the HTTP status (for error responses)
and \`err\` holds a transport error, so read both defensively:

\`\`\`python
result = client.direct({
    "path": ${stringLiteral(LANG, r.path)},
    "method": "${r.method}",
    "params": {${stringLiteral(LANG, r.param)}: "example_id"},
})

if not result["ok"]:
    print("request failed:", result.get("status"), result.get("err"))
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(query, variables=None, ctrl=None) -> dict',
  types: ['str', 'dict', 'dict'],
  row: () => ['graphql', '(query, variables=None, ctrl=None) -> dict'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)}: ${stringLiteral(LANG, value)}`)
    return `\`\`\`python
result = client.graphql(
    ${stringLiteral(LANG, x.text)},${0 === vars.length ? '' : `
    {${vars.join(', ')}},`}
)

if result["ok"]:
    print(result["data"])
else:
    print("request failed:", result.get("status"), result.get("err"))
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a Python class
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
  entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`python
${eLower} = client.${pyAccessor(eName)}()
${eLower}.${op}(${arg})

# ${eLower}.data_get() now returns the ${eLower} data from the last ${op}
# ${eLower}.match_get() returns the last match criteria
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
  registers: true,
  checkout: 'python',
  loader: (Name) => Name.toLowerCase() + '_sdk',
}


const intro: IntroWording = {
  rank: 30,
  example: (x) => {
    const call = introCall(LANG, x)
    const args = optionMap(x.needs, { open: '{', close: '}', sep: ': ', key: quoted, str: quoted })
    return `client = ${x.Name}SDK(${args})` +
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
