
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_perl'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: '$err->code', status: '$err->status',
    missing: '$err->not_found', message: '$err->msg',
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    return `Entity operations die on failure, so wrap them in \`eval\` and check \`$@\`:

\`\`\`perl
my $${'list' === x.op ? vs : v} = eval { ${factory}->${x.op}(${arg}) };
if (my $err = $@) {
    warn "${x.op} failed: $err";
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct', 'die', 'the result hashref') +
    `\`\`\`perl
my $result = $client->direct({
    'path' => ${stringLiteral(LANG, r.path)},
    'method' => '${r.method}',
    'params' => { ${stringLiteral(LANG, r.param)} => 'example_id' },
});

unless ($result->{ok}) {
    warn 'request failed: ', ($result->{status} // ''), ' ', ($result->{err} // ''), "\\n";
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql',
  direct: 'direct',
  signature: () => 'graphql($query, $variables, $ctrl) -> hashref',
  types: ['string', 'hashref', 'hashref'],
  row: () => ['graphql', '($query, $variables, $ctrl) -> hashref'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)} => ${stringLiteral(LANG, value)}`)
    return `\`\`\`perl
my $result = $client->graphql(
    ${stringLiteral(LANG, x.text)},${0 === vars.length ? '' : `
    { ${vars.join(', ')} },`}
);

if ($result->{ok}) {
    print $result->{data}, "\\n";
}
else {
    warn 'request failed: ', ($result->{status} // ''), ' ', ($result->{err} // ''), "\\n";
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: explainFeatureClass('Perl', 'PrePoint', 'PreSpec'),
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'perl', `my $${v} = ${factory};
$${v}->${x.op}(${arg});

# $${v}->data_get now returns the ${v} data from the last ${x.op}
# $${v}->match_get returns the last match criteria`, 'make')
  },
  direct: explainDirect('direct', 'prepare'),
}


const station: StationWording = {
  connect: true,
  registers: true,
  vendored: true,
  options: 'options',
  prepare: 'prepare',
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
