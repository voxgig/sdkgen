
import type { ErrorsWording, ExplanationWording, GraphqlWording, StationWording, Wording } from '@voxgig/sdkgen'

import { errorsDirectLead, exampleParts, explainDirect, explainState, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_clojure'


const errors: ErrorsWording = {
  feature: true,
  error: () => ({
    code: '(core/err-code e)', status: '(core/err-status e)',
    missing: '(core/not-found? e)', message: '(core/err-msg e)',
    reach: `\`(core/ex->sdk err)\` gives the SDK's error, with \`core\` as the namespace
\`sdk.core\`. As \`e\`, it says what failed:`,
  }),
  entity: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const ns = 'e-' + x.ent.name
    const body = 'list' === x.op ? `  (doseq [${v} (${ns}/list ${factory} ${arg} nil)]
    (println ((:data-get ${v}))))` : `  (let [${v} (${ns}/${x.op} ${factory} ${arg} nil)]
    (println ((:data-get ${v}))))`
    return `Entity operations throw on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`clojure
(require '[sdk.api :as api]
         '[sdk.entity.${x.ent.name} :as ${ns}]
         '[voxgig.struct :as vs])

(try
${body}
  (catch Exception err
    (println "${x.op} failed:" (.getMessage err))))
\`\`\`

`
  },
  direct: (r) => errorsDirectLead('api/direct', 'throw', 'the result map') +
    `\`\`\`clojure
(def result
  (api/direct client
    (vs/jm "path" ${stringLiteral(LANG, r.path)}
           "method" "${r.method}"
           "params" (vs/jm ${stringLiteral(LANG, r.param)} "example_id"))))

(when-not (vs/getprop result "ok")
  (println "request failed:" (vs/getprop result "status") (vs/getprop result "err")))
\`\`\`

`,
}


const graphql: GraphqlWording = {
  method: 'api/graphql',
  direct: 'api/direct',
  signature: () => '(api/graphql client query variables ctrl) -> map',
  types: ['string', 'map', 'map'],
  row: () => ['graphql', '(client query variables ctrl) -> map'],
  example: (x) => {
    const vars = Object.entries(x.vars)
      .map(([name, value]) => `${stringLiteral(LANG, name)} ${stringLiteral(LANG, value)}`)
    return `\`\`\`clojure
(def result
  (api/graphql client
    ${stringLiteral(LANG, x.text)}${0 === vars.length ? '' : `
    (vs/jm ${vars.join(' ')})`}))

(if (vs/getprop result "ok")
  (println (vs/getprop result "data"))
  (println "request failed:" (vs/getprop result "status") (vs/getprop result "err")))
\`\`\`

`
  },
}


const explanation: ExplanationWording = {
  featureKind: `Features are the extension mechanism. A feature is an atom wrapping a
map, with a function under the name of each pipeline stage it implements
(e.g. \`"PrePoint"\`). Each function receives the context.

`,
  entityState: (x) => {
    const { v, factory, arg } = exampleParts(LANG, x)
    const ns = 'e-' + x.ent.name
    return explainState(x.op, 'clojure', `(require '[sdk.api :as api]
         '[sdk.entity.${x.ent.name} :as ${ns}]
         '[voxgig.struct :as vs])

(def ${v} ${factory})
(${ns}/${x.op} ${v} ${arg} nil)

;; ((:data-get ${v})) now returns the ${v} data from the last ${x.op}
;; ((:match-get ${v})) returns the last match criteria`, `((:make ${v}))`)
  },
  direct: explainDirect('api/direct', 'api/prepare'),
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
