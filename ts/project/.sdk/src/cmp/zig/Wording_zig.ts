
import type { ErrorsWording, ExplanationWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_zig'


const errors: ErrorsWording = {
  feature: true,
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const ok = 'list' === x.op ? `    .ok => |${vs}| {
        for (${vs}) |${v}| {
            std.debug.print("{s}\\n", .{h.stringify(${v}.asEntity().data(null))});
        }
    },` : ('remove' === x.op ? `    .ok => std.debug.print("removed\\n", .{}),` :
      `    .ok => |${v}| std.debug.print("{s}\\n", .{h.stringify(${v}.asEntity().data(null))}),`)
    return `Entity operations return a union of \`.ok\` and \`.err\`, so \`switch\` on the result:

\`\`\`zig
switch (${factory}.${x.op}(${arg}, h.vnull())) {
${ok}
    .err => |e| std.debug.print("${x.op} failed: {s}\\n", .{e.msg}),
}
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('direct()', 'fail on an error response', 'the result map') +
    `\`\`\`zig
const result = client.direct(h.jo(&.{
    .{ "path", h.vstr(${stringLiteral(LANG, r.path)}) },
    .{ "method", h.vstr("${r.method}") },
    .{ "params", h.jo(&.{.{ ${stringLiteral(LANG, r.param)}, h.vstr("example_id") }}) },
}));

if (!(h.get_bool(result, "ok") orelse false)) {
    std.debug.print("request failed: {d} {s}\\n", .{
        h.to_int(h.getp(result, "status")), h.stringify(h.getp(result, "err")),
    });
}
\`\`\`

`,
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a \`Feature\` whose
\`dispatch\` function receives each pipeline stage's name and the context.

`,
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'zig', `const ${v} = ${factory};
switch (${v}.${x.op}(${arg}, h.vnull())) {
    .ok => {},
    .err => |e| std.debug.print("${x.op} failed: {s}\\n", .{e.msg}),
}

// ${v}.asEntity().data(null) now returns the ${v} data from the last ${x.op}
// ${v}.asEntity().matchv(null) returns the last match criteria`, 'asEntity().makeEnt()')
  },
  direct: explainDirect('direct()', 'prepare()'),
}


const station: StationWording = {
  port: false,
}


const WORDING: Wording = {
  errors,
  explanation,
  station,
}


export {
  WORDING,
}
