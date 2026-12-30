
import type { ErrorsWording, ExplanationWording, GraphqlWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_rust'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.not_found()', message: 'err.msg',
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const ok = 'list' === x.op ? `    Ok(${vs}) => {
        for ${v} in &${vs} {
            println!("{:?}", ${v}.data(None));
        }
    }` : `    Ok(${v}) => println!("{:?}", ${v}.data(None)),`
    return `Entity operations return a \`Result\`, so match on \`Ok\` and \`Err\`:

\`\`\`rust
match ${factory}.${x.op}(${arg}, Value::Noval) {
${ok}
    Err(err) => eprintln!("${x.op} failed: {}", err),
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct()', 'return `Err` for an error response', '`Ok` with the result map') +
    `\`\`\`rust
match client.direct(jo(vec![
    ("path", Value::str(${stringLiteral(LANG, r.path)})),
    ("method", Value::str("${r.method}")),
    ("params", jo(vec![(${stringLiteral(LANG, r.param)}, Value::str("example_id"))])),
])) {
    Ok(result) => {
        if getp(&result, "ok") != Value::Bool(true) {
            eprintln!("request failed: {:?} {:?}", getp(&result, "status"), getp(&result, "err"));
        }
    }
    Err(err) => eprintln!("request failed: {}", err),
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: (Name) => `graphql(query: &str, variables: Value, ctrl: Value) -> Result<Value, ${Name}Error>`,
  types: ['&str', 'Value', 'Value'],
  row: (Name) => ['graphql', `(query: &str, variables: Value, ctrl: Value) -> Result<Value, ${Name}Error>`],
  err: 'the message of the first error',
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `(${stringLiteral(LANG, name)}, Value::str(${stringLiteral(LANG, value)}))`)
    return `\`\`\`rust
let result = client.graphql(
    ${stringLiteral(LANG, x.text)},
    ${0 === vars.length ? 'Value::Noval' : `jo(vec![${vars.join(', ')}])`}, Value::Noval,
).unwrap();

if getp(&result, "ok") == Value::Bool(true) {
    println!("{:?}", getp(&result, "data"));
} else {
    println!("request failed: {:?} {:?}", getp(&result, "status"), getp(&result, "err"));
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature implements the \`Feature\`
trait, which has a method per pipeline stage (e.g. \`pre_point\`,
\`pre_spec\`). Each method receives the context.

`,
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'rust', `let ${v} = ${factory};
let _ = ${v}.${x.op}(${arg}, Value::Noval);

// ${v}.data(None) now returns the ${v} data from the last ${x.op}
// ${v}.matchv(None) returns the last match criteria`, 'make()')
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
