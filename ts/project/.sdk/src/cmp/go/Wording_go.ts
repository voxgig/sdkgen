
import type { ErrorsWording, ExplanationWording, IntroWording, StationWording, Wording } from '@voxgig/sdkgen'

import { introCall, optionMap, stringLiteral } from '@voxgig/sdkgen'

import { LANG, goAccessor } from './Language_go'


function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


const quoted = (v: string) => JSON.stringify(v)


const errors: ErrorsWording = {
  feature: true,
  entity: ({ call, op }) => `Every entity operation returns \`(value, error)\`. Check \`err\` before
using the value — there is no exception to catch:

\`\`\`go
${call.resultVar}, err := ${call.expr}
if err != nil {
    // handle err
    return
}
_ = ${call.resultVar}
\`\`\`

`,
  direct: (r) => `\`Direct\` follows the same \`(value, error)\` convention:

\`\`\`go
result, err := client.Direct(map[string]any{
    "path":   ${stringLiteral(LANG, r.path)},
    "method": "${r.method}",
    "params": map[string]any{${stringLiteral(LANG, r.param)}: "example_id"},
})
if err != nil {
    // handle err
}
_ = result
\`\`\`

`,
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature implements the
\`Feature\` interface and provides hooks — functions keyed by pipeline
stage names.

`,
  entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${cap(op)}\`, the entity
stores the returned data and match criteria internally.

\`\`\`go
${eLower} := client.${goAccessor(eName)}(nil)
${eLower}.${cap(op)}(${arg}, nil)

// ${eLower}.Data() now returns the ${eLower} data from the last ${op}
// ${eLower}.Match() returns the last match criteria
\`\`\`

Call \`Make()\` to create a fresh instance with the same configuration
but no stored state.

`,
  direct: `\`Direct()\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`Prepare()\` builds the request without sending it — useful
for debugging or custom transport.

`,
}


const station: StationWording = {
  registers: true,
  // Go links what it imports.
  loader: null,
  bootstrap: (pkg) => `Importing this package is the whole bootstrap: its \`init()\` registers
its own factory (constructor plus embedded config) with the station
library. Go cannot import a package by name at run time, so the station
library ignores a \`package\` key, with a warning. The import that names
this SDK's types is the bootstrap, and an application that reaches the
SDK only through station imports it blank:
\`import _ "${pkg}"\`.`,
  options: 'Options()',
  prepare: 'Prepare()',
}


const intro: IntroWording = {
  rank: 40,
  example: (x) => {
    const call = introCall(LANG, x)
    const args = optionMap(x.needs,
      { open: 'map[string]any{', close: '}', sep: ': ', key: quoted, str: quoted })
    return `client, err := sdk.New${x.Name}SDK(${'' === args ? 'nil' : args})` +
      (call ? `\n${call.resultVar}, err := ${call.expr}` : '')
  },
}


const WORDING: Wording = {
  errors,
  explanation,
  station,
  intro,
}


export {
  WORDING,
}
