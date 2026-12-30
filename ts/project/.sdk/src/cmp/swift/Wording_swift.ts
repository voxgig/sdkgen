
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_swift'


const errors: ErrorsWording = {
  feature: true,
  error: (Name) => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.notFound', message: 'err.message',
    reach: `The error is a \`${Name}Error\`, so \`if let err = error as? ${Name}Error\` gives what
failed:`,
  }),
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


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(query, variables, ctrl) -> VMap',
  types: ['String', 'VMap', 'VMap'],
  row: () => ['graphql', '(query, variables, ctrl) -> VMap'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `(${stringLiteral(LANG, name)}, .string(${stringLiteral(LANG, value)}))`)
    return `\`\`\`swift
let result = client.graphql(
    ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `,
    VMap([${vars.join(', ')}])`})

if result.entries["ok"] == .bool(true) {
    print(result.entries["data"] ?? .noval)
}
else {
    print("request failed:", result.entries["status"] ?? .noval, result.entries["err"] ?? .noval)
}
\`\`\`

`
  },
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
  graphql,
  explanation,
  station,
}


export {
  WORDING,
}
