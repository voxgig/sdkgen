
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_c'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'err->code', status: 'err->status',
    missing: 'pn_error_not_found(err)', message: 'err->msg',
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const call = `${v}->vt->${x.op}(${v}, ${arg}, NULL, &err)`
    const ok = 'list' === x.op ? `    for (size_t i = 0; ${vs}[i]; i++) {
        printf("%s\\n", voxgig_to_json(${vs}[i]->vt->data(${vs}[i], NULL)));
    }` : `    printf("%s\\n", voxgig_to_json(${v}->vt->data(${v}, NULL)));`
    return `Entity operations set \`*err\` on failure, so check \`err\` after each call:

\`\`\`c
Entity* ${v} = ${factory};
PNError* err = NULL;
${'list' === x.op ? `Entity** ${vs} = ${call};` : `${call};`}
if (err) {
    fprintf(stderr, "${x.op} failed: %s\\n", err->msg);
} else {
${ok}
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('sdk_direct()', 'set `*err` for an error response', 'the result map') +
    `\`\`\`c
PNError* err = NULL;
voxgig_value* result = sdk_direct(client, cmap(3,
    "path", v_str(${stringLiteral(LANG, r.path)}),
    "method", v_str("${r.method}"),
    "params", cmap(1, ${stringLiteral(LANG, r.param)}, v_str("example_id"))), &err);

if (!voxgig_as_bool(getp(result, "ok"))) {
    fprintf(stderr, "request failed: %lld %s\\n",
        (long long)to_int(getp(result, "status")), voxgig_to_json(getp(result, "err")));
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'sdk_graphql()',
  direct: 'sdk_direct()',
  signature: (Name) => `voxgig_value* sdk_graphql(${Name}SDK* client, const char* query, voxgig_value* variables, voxgig_value* ctrl, PNError** err)`,
  types: ['const char*', 'voxgig_value*', 'voxgig_value*'],
  row: (Name) => ['sdk_graphql', `(${Name}SDK*, query, variables, ctrl, PNError**) -> voxgig_value*`],
  err: 'the message of the first error',
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)}, v_str(${stringLiteral(LANG, value)})`)
    return `\`\`\`c
PNError* err = NULL;
voxgig_value* result = sdk_graphql(client,
    ${stringLiteral(LANG, x.text)},
    ${0 === vars.length ? 'NULL' : `cmap(${vars.length}, ${vars.join(', ')})`}, NULL, &err);

if (voxgig_as_bool(getp(result, "ok"))) {
    printf("%s\\n", voxgig_to_json(getp(result, "data")));
} else {
    fprintf(stderr, "request failed: %lld %s\\n",
        (long long)to_int(getp(result, "status")), voxgig_to_json(getp(result, "err")));
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a struct whose first
member is a \`Feature\` holding its vtable. The vtable's \`hook\` function
receives each pipeline stage's name and the context.

`,
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'c', `Entity* ${v} = ${factory};
PNError* err = NULL;
${v}->vt->${x.op}(${v}, ${arg}, NULL, &err);

// ${v}->vt->data(${v}, NULL) now returns the ${v} data from the last ${x.op}
// ${v}->vt->matchv(${v}, NULL) returns the last match criteria`, 'vt->make')
  },
  direct: explainDirect('sdk_direct()', 'sdk_prepare()'),
}


const station: StationWording = {
  envSecret: true,
  file: false,
  vendored: true,
  options: 'sdk_options()',
  prepare: 'sdk_prepare()',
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
