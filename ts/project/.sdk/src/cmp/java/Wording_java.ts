
import type { ErrorsWording, ExplanationWording, GraphqlWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_java'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err.code', status: 'err.status',
    missing: 'err.notFound()', message: 'err.getMessage()',
    reach: `The error is an \`SdkError\`, so catch that type to read what failed:`,
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const body = 'list' === x.op ? `    List<?> ${vs} = (List<?>) ${factory}.list(${arg}, null);
    for (Object item : ${vs}) {
        System.out.println(((SdkEntity) item).data());
    }` : `    SdkEntity ${v} = (SdkEntity) ${factory}.${x.op}(${arg}, null);
    System.out.println(${v}.data());`
    return `Entity operations throw a \`RuntimeException\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`java
try {
${body}
}
catch (RuntimeException err) {
    System.out.println("${x.op} failed: " + err.getMessage());
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct()', 'throw', 'the result map') +
    `\`\`\`java
Map<String, Object> result = client.direct(Map.of(
    "path", ${stringLiteral(LANG, r.path)},
    "method", "${r.method}",
    "params", Map.of(${stringLiteral(LANG, r.param)}, "example_id")));

if (!Boolean.TRUE.equals(result.get("ok"))) {
    System.out.println("request failed: " + result.get("status") + " " + result.get("err"));
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(query, variables, ctrl) -> Map',
  types: ['String', 'Map<String, Object>', 'Map<String, Object>'],
  row: () => ['graphql', '(query, variables, ctrl) -> Map'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)}, ${stringLiteral(LANG, value)}`)
    return `\`\`\`java
Map<String, Object> result = client.graphql(
    ${stringLiteral(LANG, x.text)},
    ${0 === vars.length ? 'null' : `Map.of(${vars.join(', ')})`}, null);

if (Boolean.TRUE.equals(result.get("ok"))) {
    System.out.println(result.get("data"));
}
else {
    System.out.println("request failed: " + result.get("status") + " " + result.get("err"));
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: explainFeatureClass('Java', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'java', `SdkEntity ${v} = ${factory};
${v}.${x.op}(${arg}, null);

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
