
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { errorsDirectLead, exampleParts, explainDirect, explainFeatureClass, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_csharp'


function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


const errors: ErrorsWording = {
  feature: true,
  error: (Name) => ({
    code: 'err.Code', status: 'err.Status',
    missing: 'err.NotFound', message: 'err.Message',
    reach: `The error is a \`${Name}Error\`, so catch that type to read what failed:`,
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const method = x.op.charAt(0).toUpperCase() + x.op.slice(1)
    const body = 'list' === x.op ? `    var ${v}List = (List<object?>)${factory}.List(${arg})!;
    foreach (var ${v}Item in ${v}List)
    {
        Console.WriteLine(StructUtils.Jsonify(((IEntity)${v}Item!).Data()));
    }` : `    var ${v} = (IEntity)${factory}.${method}(${arg})!;
    Console.WriteLine(StructUtils.Jsonify(${v}.Data()));`
    return `Entity operations throw on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`csharp
try
{
${body}
}
catch (Exception err)
{
    Console.WriteLine($"${x.op} failed: {err.Message}");
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('Direct()', 'throw', 'the result dictionary') +
    `\`\`\`csharp
var result = client.Direct(new Dictionary<string, object?>
{
    ["path"] = ${stringLiteral(LANG, r.path)},
    ["method"] = "${r.method}",
    ["params"] = new Dictionary<string, object?> { [${stringLiteral(LANG, r.param)}] = "example_id" },
});

if (!Equals(result["ok"], true))
{
    result.TryGetValue("status", out var status);
    result.TryGetValue("err", out var err);
    Console.WriteLine($"request failed: {status} {err}");
}
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'Graphql()',
  direct: 'Direct()',
  signature: () => 'Graphql(query, variables = null, ctrl = null) -> Dictionary',
  types: ['string', 'Dictionary<string, object?>', 'Dictionary<string, object?>'],
  row: () => ['Graphql', '(query, variables = null, ctrl = null) -> Dictionary'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `[${stringLiteral(LANG, name)}] = ${stringLiteral(LANG, value)}`)
    return `\`\`\`csharp
var result = client.Graphql(
    ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `,
    new Dictionary<string, object?> { ${vars.join(', ')} }`});

if (Equals(result["ok"], true))
{
    Console.WriteLine(result["data"]);
}
else
{
    result.TryGetValue("status", out var status);
    result.TryGetValue("err", out var err);
    Console.WriteLine($"request failed: {status} {err}");
}
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: explainFeatureClass('C#', 'PrePoint', 'PreSpec', ' extending `BaseFeature`'),
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'csharp', `var ${v} = ${factory};
${v}.${cap(x.op)}(${arg});

// ${v}.Data() now returns the ${v} data from the last ${cap(x.op)}
// ${v}.Match() returns the last match criteria`, 'Make()')
  },
  direct: explainDirect('Direct()', 'Prepare()'),
}


const station: StationWording = {
  frontDoor: false,
  options: 'Options()',
  prepare: 'Prepare()',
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
