
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_cpp'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err->code', status: 'err->status',
    missing: 'err->notFound()', message: 'err->msg',
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const call = `${factory}->${x.op}(${arg}, Value::undef())`
    const body = 'list' === x.op ? `  std::vector<SdkEntityPtr> ${vs} = ${call};
  for (const auto& ${v} : ${vs}) {
    std::cout << Struct::jsonify(${v}->data()) << std::endl;
  }` : `  SdkEntityPtr ${v} = ${call};
  std::cout << Struct::jsonify(${v}->data()) << std::endl;`
    return `Entity operations throw \`SdkErrorPtr\` on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`cpp
try {
${body}
} catch (const SdkErrorPtr& err) {
  std::cerr << "${x.op} failed: " << err->msg << std::endl;
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct()', 'throw', 'the result `Value`') +
    `\`\`\`cpp
Value result = client->direct(vmap({
    {"path", Value(${stringLiteral(LANG, r.path)})},
    {"method", Value("${r.method}")},
    {"params", vmap({{${stringLiteral(LANG, r.param)}, Value("example_id")}})},
}));

if (!(getp(result, "ok") == Value(true))) {
  std::cerr << "request failed: " << Helpers::toInt(getp(result, "status")) << " "
            << Struct::jsonify(getp(result, "err")) << std::endl;
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(query, variables, ctrl) -> Value',
  types: ['std::string', 'Value', 'Value'],
  row: () => ['graphql', '(query, variables, ctrl) -> Value'],
  err: `a map of the first one's \`code\` and \`message\`, with the \`status\``,
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `{${stringLiteral(LANG, name)}, Value(${stringLiteral(LANG, value)})}`)
    return `\`\`\`cpp
Value result = client->graphql(
    ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `,
    vmap({${vars.join(', ')}})`});

if (getp(result, "ok") == Value(true)) {
  std::cout << Struct::jsonify(getp(result, "data")) << std::endl;
} else {
  std::cerr << "request failed: " << Helpers::toInt(getp(result, "status")) << " "
            << Struct::jsonify(getp(result, "err")) << std::endl;
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a class derived from
\`Feature\` that overrides a method per pipeline stage (e.g. \`prePoint\`,
\`preSpec\`). Each method receives the context.

`,
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'cpp', `auto ${v} = ${factory};
${v}->${x.op}(${arg}, Value::undef());

// ${v}->data() now returns the ${v} data from the last ${x.op}
// ${v}->match() returns the last match criteria`, 'make()')
  },
  direct: explainDirect('direct()', 'prepare()'),
}


const station: StationWording = {
  envSecret: true,
  vendored: true,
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
