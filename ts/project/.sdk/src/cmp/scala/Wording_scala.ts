
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_scala'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.notFound', message: 'err.getMessage',
    reach: `The error is an \`SdkError\`, so catch that type to read what failed:`,
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const body = 'list' === x.op ? `    val ${vs} = ${factory}.list(${arg}, null).asInstanceOf[java.util.List[SdkEntity]]
    ${vs}.forEach(item => println(item.data()))` :
      `    val ${v} = ${factory}.${x.op}(${arg}, null).asInstanceOf[SdkEntity]
    println(${v}.data())`
    return `Entity operations throw a \`RuntimeException\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`scala
try {
${body}
}
catch {
    case err: RuntimeException => println("${x.op} failed: " + err.getMessage)
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct()', 'throw', 'the result map') +
    `\`\`\`scala
val result = client.direct(java.util.Map.of(
    "path", ${stringLiteral(LANG, r.path)},
    "method", "${r.method}",
    "params", java.util.Map.of(${stringLiteral(LANG, r.param)}, "example_id")))

if (java.lang.Boolean.TRUE != result.get("ok")) {
    println("request failed: " + result.get("status") + " " + result.get("err"))
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(query, variables = null, ctrl = null) -> Map',
  types: ['String', 'java.util.Map[String, Object]', 'java.util.Map[String, Object]'],
  row: () => ['graphql', '(query, variables = null, ctrl = null) -> Map'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)}, ${stringLiteral(LANG, value)}`)
    return `\`\`\`scala
val result = client.graphql(
    ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `,
    java.util.Map.of(${vars.join(', ')})`})

if (java.lang.Boolean.TRUE == result.get("ok")) {
    println(result.get("data"))
}
else {
    println("request failed: " + result.get("status") + " " + result.get("err"))
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: explainFeatureClass('Scala', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'scala', `val ${v} = ${factory}
${v}.${x.op}(${arg}, null)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.matchArgs() returns the last match criteria`, 'make()')
  },
  direct: explainDirect('direct()', 'prepare()'),
}


const station: StationWording = {
  port: false,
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
