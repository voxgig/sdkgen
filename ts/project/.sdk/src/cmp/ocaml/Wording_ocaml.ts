
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { entityListVar, errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_ocaml'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: 'Sdk_error.code err', status: 'Sdk_error.status err',
    missing: 'Sdk_error.not_found err', message: 'Sdk_error.message err',
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const vs = entityListVar(v, LANG)
    const body = 'list' === x.op ? `   let ${vs} = ${factory}.e_list ${arg} Noval in
   List.iter (fun e -> print_endline (stringify (e.e_data_get ()))) ${vs}` :
      `   let ${v} = ${factory}.e_${x.op} ${arg} Noval in
   print_endline (stringify (${v}.e_data_get ()))`
    return `Entity operations raise \`Sdk_error.E\` on failure, so wrap them in \`try\` ... \`with\`:

\`\`\`ocaml
(try
${body}
 with Sdk_error.E err -> Printf.eprintf "${x.op} failed: %s\\n" (Sdk_error.message err))
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('Sdk_client.direct', 'raise', 'the result map') +
    `\`\`\`ocaml
let result = Sdk_client.direct client (jo [
    ("path", Str ${stringLiteral(LANG, r.path)});
    ("method", Str "${r.method}");
    ("params", jo [(${stringLiteral(LANG, r.param)}, Str "example_id")]);
]) in
(match getp result "ok" with
 | Bool true -> ()
 | _ ->
   Printf.eprintf "request failed: %s %s\\n"
     (stringify (getp result "status")) (stringify (getp result "err")))
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'Sdk_client.graphql',
  direct: 'Sdk_client.direct',
  signature: () => 'Sdk_client.graphql client query variables ctrl : value',
  types: ['string', 'value', 'value'],
  row: () => ['graphql', 'sdk_client -> string -> value -> value -> value'],
  err: `a map of the first one's \`code\` and \`message\`, with the \`status\``,
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `(${stringLiteral(LANG, name)}, Str ${stringLiteral(LANG, value)})`)
    return `\`\`\`ocaml
let result = Sdk_client.graphql client
    ${stringLiteral(LANG, x.text)}
    ${0 === vars.length ? 'Noval' : `(jo [${vars.join('; ')}])`} Noval in
(match getp result "ok" with
 | Bool true -> print_endline (stringify (getp result "data"))
 | _ ->
   Printf.eprintf "request failed: %s %s\\n"
     (stringify (getp result "status")) (stringify (getp result "err")))
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is a \`feature\` record
whose \`f_hook\` function receives each pipeline stage's name and the context.

`,
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    return explainState(x.op, 'ocaml', `let ${v} = ${factory} in
ignore (${v}.e_${x.op} ${arg} Noval)
(* ${v}.e_data_get () now returns the ${v} data from the last e_${x.op} *)
(* ${v}.e_match_get () returns the last match criteria *)`, 'e_make')
  },
  direct: explainDirect('Sdk_client.direct', 'Sdk_client.prepare'),
}


const station: StationWording = {
  port: false,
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
