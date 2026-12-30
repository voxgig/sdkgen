
import type { ErrorsWording, ExplanationWording, GraphqlWording, IntroWording, StationWording, Wording } from '@voxgig/sdkgen'

import { canonScalarKey, exampleVarName, featureDocs, idLiteral, listMatchArg, matchArg, optionMap, optionPath, requestExampleItems, stringLiteral } from '@voxgig/sdkgen'

import { LANG, jsKey } from './Language_ts'


const JS_MAP = {
  open: '{ ', close: ' }', sep: ': ', key: jsKey, str: (v: string) => "'" + v + "'",
}


function tsExampleLiteral(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return `'example'`
}


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.notFound', message: 'err.message',
  }),
  entity: ({ call, op }) => `Entity operations reject on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`ts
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

\`\`\`ts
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
    return `\`\`\`ts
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

\`\`\`ts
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
  rank: 10,
  example: (x) => {
    const ex = x.entity.Name
    const v = exampleVarName(ex.toLowerCase(), LANG)
    let call = ''
    if ('list' === x.op) {
      call = `const items = await client.${ex}().list(${listMatchArg(LANG, x.entity)})`
    }
    else if ('load' === x.op) {
      const arg = matchArg(LANG, x.entity, 'load', x.idF, idLiteral(x.entity, 'load', x.idF))
      call = `const ${v} = await client.${ex}().load(${arg})`
    }
    else if ('create' === x.op || 'update' === x.op || 'patch' === x.op) {
      // The id is left out only where the request shape says it is
      // optional: one that comes from a path parameter is required.
      const items = requestExampleItems(x.entity, x.op)
        .filter((it: any) => (it.name !== x.idF && it.name !== 'id') || !it.optional)
      const required = items.filter((it: any) => !it.optional)
      const lines = (required.length ? required : items.slice(0, 3))
        .map((it: any) => `  ${jsKey(it.name)}: ${tsExampleLiteral(it.type)},`)
      const body = lines.length ? `\n${lines.join('\n')}\n` : ''
      call = `const ${v} = await client.${ex}().${x.op}({${body}})`
    }
    return `const client = new ${x.Name}SDK(${optionMap(x.needs, JS_MAP)})${call ? '\n' + call : ''}`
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
