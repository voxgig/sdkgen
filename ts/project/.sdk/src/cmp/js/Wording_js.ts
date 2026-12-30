
import type { ErrorsWording, ExplanationWording, GraphqlWording, IntroWording, StationWording, Wording } from '@voxgig/sdkgen'

import { featureDocs, introCall, optionMap, optionPath, stringLiteral } from '@voxgig/sdkgen'

import { LANG, jsKey } from './Language_js'


const JS_MAP = {
  open: '{ ', close: ' }', sep: ': ', key: jsKey, str: (v: string) => "'" + v + "'",
}


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.notFound', message: 'err.message',
  }),
  entity: ({ call, op }) => `Entity operations reject on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`js
try {
  const ${call.resultVar} = await ${call.expr}
  console.log(${'list' === op ? call.resultVar + '.map((item) => item.data())' : call.resultVar + '.data()'})
} catch (err) {
  console.error('${op} failed:', err)
}
\`\`\`

`,
  direct: (r) => `The low-level \`direct()\` method does **not** throw — it returns the
result envelope. Branch on \`ok\`; on failure \`status\` holds the HTTP status
(for error responses) and \`err\` holds the error:

\`\`\`js
const result = await client.direct({
  path: ${stringLiteral(LANG, r.path)},
  method: '${r.method}',
  params: { ${jsKey(r.param)}: 'example_id' },
})

if (!result.ok) {
  console.error('request failed:', result.status, result.err)
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(query: string, variables?: object, ctrl?: object)',
  types: ['string', 'object', 'object'],
  row: () => ['graphql(query, variables?)', 'Promise<DirectResult>'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${jsKey(name)}: ${stringLiteral(LANG, value)}`)
    return `\`\`\`js
const result = await client.graphql(
  ${stringLiteral(LANG, x.text)},${0 === vars.length ? '' : `
  { ${vars.join(', ')} },`}
)

if (result.ok) {
  console.log(result.data)
}
else {
  console.error('request failed:', result.status, result.err)
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: (model: any) => {
    const extend = optionPath(model, 'extend')
    const fmap = optionPath(model, 'feature')
    // Without `extend` the sentence speaks of the SDK's own features alone.
    const switches = null != fmap && (null != extend ||
      featureDocs(model).every((f) => f.at === `${fmap}.${f.name}.active`))
    return `Features are the extension mechanism. A feature is an object with a
\`name\`, an \`init\` method, and a method named after each pipeline stage
it hooks; each method receives the context. A feature${null == extend ? '' :
  ` passed in \`${extend}\``}
is installed, and its hooks fire, only while it is active:
${switches ? `\`${fmap}.<name>.active\` decides` : 'its options decide'}, and where the options do not set it, the
feature's own \`active\` flag does.

`
  },
  entityState: ({ eName, eLower, op, arg, matchHeld }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally. Subsequent
calls on the same instance can rely on this state.

\`\`\`js
const ${eLower} = client.${eName}()
await ${eLower}.${op}(${arg})

// ${eLower}.data() now returns the ${eLower} data from the last \`${op}\`
// ${eLower}.match() returns ${matchHeld ?? 'the last match criteria'}
\`\`\`

Call \`make()\` to create a fresh instance with the same configuration
but no stored state.

`,
}


const station: StationWording = {
  connect: true,
  registers: true,
  peerInstall: (lib) => `npm install ${lib}`,
}


const intro: IntroWording = {
  rank: 20,
  example: (x) => {
    const call = introCall(LANG, x)
    return `const client = new ${x.Name}SDK(${optionMap(x.needs, JS_MAP)})` +
      (call ? `\nconst ${call.resultVar} = await ${call.expr}` : '')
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
