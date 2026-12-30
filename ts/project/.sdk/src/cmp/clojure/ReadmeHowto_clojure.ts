
import {
  cmp, Content, pickExampleEntity, cdTarget, directRoute, entityListVar, fact, stringLiteral,
  credentialIds, clientPairs, optionPath, ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cljOptions, testExample } from './utility_clojure'

import { LANG, clojureAccessor } from './Language_clojure'

const lit = (text: any): string => stringLiteral(LANG, String(text))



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
  const fetchOptions = cljOptions(clientPairs(model, target, LANG, [['base', '"http://localhost:8080"'], ...credential,
    ['system.fetch', 'mock-fetch']]), '           ')

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eLow = exampleEntity ? exampleEntity.name : 'entity'
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  const testModeExample = 'list' === primaryOp
    ? `;; list returns a vector of entities, one per mock record; it raises on error.
(def ${entityListVar(eLow, LANG)} (e-${eLow}/list (api/${clojureAccessor(eLow)} client nil) ${test.arg} nil))
(doseq [item ${entityListVar(eLow, LANG)}]
  (println ((:data-get item))))`
    : primaryOp
    ? `;; Entity ops return the entity; they raise on error.
(def ${eLow} (e-${eLow}/${primaryOp} (api/${clojureAccessor(eLow)} client nil) ${test.arg} nil))
;; ((:data-get ${eLow})) reads the entity's mock record
(println ((:data-get ${eLow})))`
    : `(def result (api/direct client (vs/jm "path" "/api/resource" "method" "GET")))
(println result)`

  const testModeRequire = primaryOp
    ? `\n         '[sdk.entity.${eLow} :as e-${eLow}]`
    : ''

  if (graphqlApi(model)) {
    ReadmeHowtoGraphql({ target })
  }
  else {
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
  ;; A non-2xx response carries its status and its data, the error body. A
  ;; request that got no answer carries err.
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

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`clojure
(require '[sdk.api :as api]${testModeRequire}
         '[voxgig.struct :as vs])

(def client
  ${test.client})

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
