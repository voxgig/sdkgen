
import type { ErrorsWording, ExplanationWording, GraphqlWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_kotlin'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.notFound', message: 'err.message',
    reach: `The error is an \`SdkError\`, so catch that type to read what failed:`,
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const body = 'list' === x.op ? `    val ${vs} = ${factory}.list(${arg}, null) as List<*>
    for (item in ${vs}) {
        println((item as SdkEntity).data())
    }` : `    val ${v} = ${factory}.${x.op}(${arg}, null) as SdkEntity
    println(${v}.data())`
    return `Entity operations throw a \`RuntimeException\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`kotlin
try {
${body}
}
catch (err: RuntimeException) {
    println("${x.op} failed: " + err.message)
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct()', 'throw', 'the result map') +
    `\`\`\`kotlin
val result = client.direct(mutableMapOf<String, Any?>(
    "path" to ${stringLiteral(LANG, r.path)},
    "method" to "${r.method}",
    "params" to mapOf(${stringLiteral(LANG, r.param)} to "example_id")))

if (result["ok"] != true) {
    println("request failed: " + result["status"] + " " + result["err"])
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(query, variables = null, ctrl = null) -> MutableMap',
  types: ['String', 'MutableMap<String, Any?>', 'MutableMap<String, Any?>'],
  row: () => ['graphql', '(query, variables = null, ctrl = null) -> MutableMap'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)} to ${stringLiteral(LANG, value)}`)
    return `\`\`\`kotlin
val result = client.graphql(
    ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `,
    mutableMapOf<String, Any?>(${vars.join(', ')})`})

if (result["ok"] == true) {
    println(result["data"])
}
else {
    println("request failed: " + result["status"] + " " + result["err"])
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: explainFeatureClass('Kotlin', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'kotlin', `val ${v} = ${factory}
${v}.${x.op}(${arg}, null)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.match() returns the last match criteria`, 'make()')
  },
  direct: explainDirect('direct()', 'prepare()'),
}


const WORDING: Wording = {
  errors,
  graphql,
  explanation,
}


export {
  WORDING,
}
