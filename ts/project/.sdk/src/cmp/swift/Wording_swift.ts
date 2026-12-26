
import type { ErrorsWording, ExplanationWording, StationWording, Wording } from '@voxgig/sdkgen'

import { errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_swift'


const errors: ErrorsWording = {
  feature: true,
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const body = 'list' === x.op ? `    let ${v}List = try ${factory}.list(${arg}, nil)
    for ${v}Item in ${v}List.asList?.items ?? [] {
        if let ${v}Entity = ${v}Item.asNative as? Entity {
            print(${v}Entity.data())
        }
    }` : `    let ${v} = try ${factory}.${x.op}(${arg}, nil)
    if let ${v}Entity = ${v}.asNative as? Entity {
        print(${v}Entity.data())
    }`
    return `Entity operations throw on failure, so call them with \`try\` inside \`do\` / \`catch\`:

\`\`\`swift
do {
${body}
}
catch {
    print("${x.op} failed: \\(error)")
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct()', 'throw', 'the result map') +
    `\`\`\`swift
let result = client.direct(VMap([
    ("path", .string(${stringLiteral(LANG, r.path)})),
    ("method", .string("${r.method}")),
    ("params", .map([(${stringLiteral(LANG, r.param)}, .string("example_id"))])),
]))

if result.entries["ok"] != .bool(true) {
    print("request failed:", result.entries["status"] ?? .noval, result.entries["err"] ?? .noval)
}
\`\`\`

`,
}


const explanation: ExplanationWording = {
  featureKind: explainFeatureClass('Swift', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'swift', `let ${v} = ${factory}
_ = try ${v}.${x.op}(${arg}, nil)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.matchv() returns the last match criteria`, 'make()')
  },
  direct: explainDirect('direct()', 'prepare()'),
}


const station: StationWording = {
  frontDoor: false,
  envSecret: true,
}


const WORDING: Wording = {
  errors,
  explanation,
  station,
}


export {
  WORDING,
}
