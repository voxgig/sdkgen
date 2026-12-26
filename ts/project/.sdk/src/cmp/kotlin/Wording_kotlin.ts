
import type { ErrorsWording, ExplanationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_kotlin'


const errors: ErrorsWording = {
  feature: true,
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
  explanation,
}


export {
  WORDING,
}
