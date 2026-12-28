
import {
  Content,
  cmp,
} from '@voxgig/sdkgen'
import { clojureAccessor } from './Language_clojure'


const TestDirect = cmp(function TestDirect(props: any) {
  const entity = props.entity

  const opnames = Object.keys(entity.op || {})
  const hasLoad = opnames.includes('load')
  const hasList = opnames.includes('list')
  if (!hasLoad && !hasList) {
    return
  }

  const ename = entity.name

  // prepare(): pure request-definition build, no transport.
  Content(`  (t/run-check rec "gen-prepare-${ename}"
    (fn [] (let [client (api/make-sdk (t/at-path (vs/jm "auth" (vs/jm "active" false) "base" "http://example.test")))
                 fetchdef (api/prepare client (vs/jm "path" "/api/${clojureAccessor(ename)}" "method" "GET"))]
             (t/is-true (vs/ismap fetchdef) "prepare returns a fetchdef map")
             (t/is-some (vs/getprop fetchdef "url") "fetchdef carries a url")
             (t/is-eq (vs/getprop fetchdef "method") "GET" "fetchdef preserves the method"))))
`)

  // direct(): live-mode client wired to a recording mock system.fetch. The
  // mock returns a 200 JSON response, so direct() reports ok=true.
  Content(`  (t/run-check rec "gen-direct-${ename}"
    (fn [] (let [body "{\\"id\\":\\"d1\\"}"
                 fetch (fn [_url _fetchdef]
                         [(vs/jm "status" 200 "statusText" "OK" "headers" (vs/jm)
                                 "json" (fn [] (vs/jm "id" "d1")) "body" body) nil])
                 client (api/make-sdk (t/at-path (vs/jm "auth" (vs/jm "active" false) "base" "http://example.test"
                                                        "system" (vs/jm "fetch" fetch))))
                 result (api/direct client (vs/jm "path" "/api/${clojureAccessor(ename)}" "method" "GET"))]
             (t/is-true (vs/ismap result) "direct returns a result map")
             (t/is-true (vs/getprop result "ok") "direct 200 => ok true")
             (t/is-eq (vs/getprop result "status") 200 "direct surfaces the status")
             (t/is-eq (vs/getprop result "text") body "direct keeps the body as text"))))
`)
})


export {
  TestDirect
}
