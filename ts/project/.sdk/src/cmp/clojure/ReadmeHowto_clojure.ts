
import { cmp, Content, canonKey, canonScalarKey, entityIdField, pickExampleEntity, requiredItems, matchExampleItems, requestExampleItems, cdTarget, directRoute, entityListVar, fact, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cljOptions, cljString } from './utility_clojure'

import { LANG } from './Language_clojure'

const lit = (text: any): string => stringLiteral(LANG, String(text))



// A type-correct Clojure literal for a field's canonical type.
function cljLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '(vs/jt)'
  if ('OBJECT' === k) return '(vs/jm)'
  return '"example"'
}


const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  // The options a required credential needs, read as the quick start reads them.
  const ENVVAR = fact(model.main[KIT], 'env')
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const [credId, secretId] = credentialIds(model)
  const credential: [string, any][] = [[credId, ENVVAR.apikey], [secretId, ENVVAR.secret]]
    .filter(([id]) => null != id && required.includes(optionPath(model, id) as string))
    .map(([id, env]) => [id, `(System/getenv "${env}")`])
  const fetchOptions = cljOptions(optionPairs(model, [['base', '"http://localhost:8080"'], ...credential,
    ['system.fetch', 'mock-fetch']]), '           ')

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eLow = exampleEntity ? exampleEntity.name : 'entity'
  // Model-driven id key: null when the entity has no id-like field.
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = 'nil'
  if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = 0 < items.length
      ? `(vs/jm ${items.map((it: any) => `${cljString(it.name)} ${it.name === idF ? '"test01"' : cljLit(it.type)}`).join(' ')})`
      : 'nil'
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = requiredItems(exampleEntity, 'list')
    testArg = `(vs/jm ${chosen.map((it: any) => `${cljString(it.name)} ${cljLit(it.type)}`).join(' ')})`
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = 0 === chosen.length ? '(vs/jm)' :
      `(vs/jm ${chosen.map((it: any) => `${cljString(it.name)} ${cljLit(it.type)}`).join(' ')})`
  }

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  const testModeExample = 'list' === primaryOp
    ? `;; list returns a vector of entities, one per mock record; it raises on error.
(def ${entityListVar(eLow, LANG)} (e-${eLow}/list (api/${eLow} client nil) ${testArg} nil))
(doseq [item ${entityListVar(eLow, LANG)}]
  (println ((:data-get item))))`
    : primaryOp
    ? `;; Entity ops return the entity; they raise on error.
(def ${eLow} (e-${eLow}/${primaryOp} (api/${eLow} client nil) ${testArg} nil))
;; ((:data-get ${eLow})) reads the entity's mock record
(println ((:data-get ${eLow})))`
    : `(def result (api/direct client (vs/jm "path" "/api/resource" "method" "GET")))
(println result)`

  const testModeRequire = primaryOp
    ? `\n         '[sdk.entity.${eLow} :as e-${eLow}]`
    : ''

  Content(`### Make a direct HTTP request

For endpoints not covered by entity operations:

\`\`\`clojure
(def result
  (api/direct client
    (vs/jm "path" ${lit(dx.path)}
           "method" "${dx.method}"
           "params" (vs/jm ${lit(dx.param)} "example"))))

(if (vs/getprop result "ok")
  (do
    (println (vs/getprop result "status"))  ;; 200
    (println (vs/getprop result "data")))   ;; response body
  ;; A non-2xx response carries status + data (the error body); a
  ;; transport-level failure carries err instead. Only one is present.
  (println (vs/getprop result "status") (vs/getprop result "err")))
\`\`\`

### Prepare a request without sending it

\`\`\`clojure
;; prepare returns the fetch definition and raises on error.
(def fetchdef
  (api/prepare client
    (vs/jm "path" ${lit(dx.path)}
           "method" "${dx.method}"
           "params" (vs/jm ${lit(dx.param)} "example"))))

(println (vs/getprop fetchdef "url"))
(println (vs/getprop fetchdef "method"))
(println (vs/getprop fetchdef "headers"))
\`\`\`

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`clojure
(require '[sdk.api :as api]${testModeRequire}
         '[voxgig.struct :as vs])

(def client (api/test-sdk nil nil))

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own function. A fetch fn takes the
URL and fetch definition and returns a \`[response err]\` pair; \`response\`
is a struct map carrying \`status\`, \`headers\`, and a \`json\` thunk:

\`\`\`clojure
(defn mock-fetch [url fetchdef]
  [(vs/jm "status" 200
          "statusText" "OK"
          "headers" (vs/jm)
          "json" (fn [] (vs/jm "id" "mock01")))
   nil])

(def client
  (api/make-sdk
    ${fetchOptions}))
\`\`\`

### Run the test suite

The generated suite (pipeline, features, netsim, primary utility and the
vendored struct corpus) runs offline through a single \`tools.deps\` entry
point:

\`\`\`bash
${cdTarget(target)}make test
\`\`\`

To exercise the SDK against the live API, construct a client with real
credentials and call its operations directly.

`)

})


export {
  ReadmeHowto
}
