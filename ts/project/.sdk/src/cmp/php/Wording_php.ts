
import type { ErrorsWording, ExplanationWording, GraphqlWording, IntroWording, StationWording, Wording } from '@voxgig/sdkgen'

import { introCall, optionMap, stringLiteral } from '@voxgig/sdkgen'

import { LANG, phpEntityAccessor } from './Language_php'


const quoted = (v: string) => JSON.stringify(v)


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: '$err->sdk_code', status: '$err->status',
    missing: '$err->notFound()', message: '$err->getMessage()',
  }),
  entity: ({ call, op }) => `Entity operations throw a \`\\Throwable\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`php
try {
    $${call.resultVar} = ${call.expr};
} catch (\\Throwable $err) {
    echo "Error: " . $err->getMessage();
}
\`\`\`

`,
  direct: (r) => `\`direct()\` does **not** throw — it returns the result array. Branch on
\`ok\`; on failure \`status\` holds the HTTP status (for error responses) and
\`err\` holds a transport error, so read both defensively:

\`\`\`php
$result = $client->direct([
    "path" => ${stringLiteral(LANG, r.path)},
    "method" => "${r.method}",
    "params" => [${stringLiteral(LANG, r.param)} => "example_id"],
]);

if (! $result["ok"]) {
    $err = $result["err"] ?? null;
    echo "request failed: " . ($err ? $err->getMessage() : "HTTP " . $result["status"]);
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'graphql()',
  direct: 'direct()',
  signature: () => 'graphql(string $query, ?array $variables = null, ?array $ctrl = null): mixed',
  types: ['string', 'array', 'array'],
  row: () => ['graphql', '(string $query, ?array $variables = null, ?array $ctrl = null): array'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)} => ${stringLiteral(LANG, value)}`)
    return `\`\`\`php
$result = $client->graphql(
    ${stringLiteral(LANG, x.text)},${0 === vars.length ? '' : `
    [${vars.join(', ')}],`}
);

if ($result["ok"]) {
    print_r($result["data"]);
} else {
    $err = $result["err"] ?? null;
    echo "request failed: " . ($err ? $err->getMessage() : "HTTP " . $result["status"]);
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a PHP class
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
  entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`php
$${eLower} = $client->${phpEntityAccessor(eName)}();
$${eLower}->${op}(${arg});

// $${eLower}->data_get() now returns the ${eLower} data from the last ${op}
// $${eLower}->match_get() returns the last match criteria
\`\`\`

Call \`make()\` to create a fresh instance with the same configuration
but no stored state.

`,
  direct: `\`direct()\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`prepare()\` builds the request without sending it — useful
for debugging or custom transport.

`,
}


const station: StationWording = {
  connect: true,
  registers: true,
  checkout: 'php',
  // Composer's autoloader loads the SDK first.
  loader: null,
  bootstrap: () => `Loading this package is the whole bootstrap: Composer's autoloader
loads its entry file, which registers its own factory (constructor plus
embedded config) with the station library, whether that file runs before
the library's own or after it. So \`station.sdk()\` needs no SDK import
in application code, and \`station.json\` needs no \`package\` key.`,
}


const intro: IntroWording = {
  rank: 50,
  example: (x) => {
    const call = introCall(LANG, x)
    const args = optionMap(x.needs, { open: '[', close: ']', sep: ' => ', key: quoted, str: quoted })
    return `$client = new ${x.Name}SDK(${args});` +
      (call ? `\n$${call.resultVar} = ${call.expr};` : '')
  },
}


const WORDING: Wording = {
  errors,
  graphql,
  explanation,
  station,
  intro,
}


export {
  WORDING,
}
