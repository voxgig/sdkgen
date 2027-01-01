
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, File, Content, Folder, entityCollection, entitySlots, linkedSlotOptions,
  routeParams } from '@voxgig/sdkgen'

import { TestEntity, fileFlowOf } from './TestEntity_clojure'
import { TestDirect } from './TestDirect_clojure'
import { TestClean } from './TestClean_clojure'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_clojure'
import { clojureAccessor } from './Language_clojure'


const Test = cmp(function Test(props: any) {
  const { model } = props.ctx$
  const { target } = props

  const entity: ModelEntity[] = each(entityCollection(model))
    .filter((e: any) => false !== e.active)

  Folder({ name: 'test' }, () => {
    Folder({ name: 'sdk' }, () => {
      File({ name: 'gentest.' + target.ext }, () => {

        let requires = ''
        each(entity, (e: any) => {
          requires += `\n            [sdk.entity.${e.name} :as e-${e.name}]`
        })
        // What an entity's file flow check calls.
        // The handle codec ships only where an entity has a slot.
        if (entity.some((e: any) => null != fileFlowOf(model, e))) {
          requires += `\n            [sdk.core :as core]
            [sdk.binary :as binary]` +
            (entity.some((e: any) => 0 < entitySlots(e, linkedSlotOptions(model, target)).length) ? `
            [sdk.codec.handle :as handle]` : '') + `
            [sdk.filecontent :as fc]`
        }

        Content(`;; ${model.const.Name} SDK generated API tests.
(ns sdk.gentest
  (:require [sdk.api :as api]
            [sdk.config :as config]
            [sdk.testutil :as t]
            [clojure.string]
            [voxgig.struct :as vs]${requires}))
`)

        // A function is one JVM method, whose code has a fixed limit, so each
        // entity's checks sit in a function of their own that run calls.
        each(entity, (e: any) => {
          Content(`
(defn- run-${e.name} [rec]
`)
          TestEntity({ target, entity: e })
          TestDirect({ target, entity: e })
          Content(`  nil)
`)
        })

        Content(`
(defn run [rec]
`)
        each(entity, (e: any) => {
          Content(`  (run-${e.name} rec)
`)
        })

        // The content rule's own rows, where a file flow reads it.
        if (entity.some((e: any) => null != fileFlowOf(model, e))) {
          Content(`  (fc/run-rows rec)
`)
        }

        // Documentation clojure-examples syntax gate.
        ReadmeExamplesTest({ target })

        Content(`  nil)
`)
      })

      // The canary sweep, required by test_runner.clj as sdk.test.clean.
      Folder({ name: 'test' }, () => {
        TestClean({ target, entity })
        TestModeRequests({ model, entity })
      })
    })
  })
})


// Loads at once on one test-mode client, through a route whose path
// parameter the mock selects from config; run by sdk.test.concurrency.
function TestModeRequests({ model, entity }: { model: any, entity: any[] }) {
  const found = entity.find((e: any) => 0 < routeParams(e.op?.load).length)
  if (null == found) {
    return
  }
  const params = routeParams(found.op.load)
  const record = '(vs/jm ' + params.map((p) =>
    JSON.stringify(p.name) + ' ' + JSON.stringify(p.value)).join(' ') + ')'
  const recordId = params.find((p) => 'id' === p.name) ?? params[params.length - 1]
  const key = JSON.stringify(String(recordId.value))

  File({ name: 'concurrency_testmode.clj' }, () => {
    Content(`;; ${model.const.Name} SDK concurrency test in test mode.
(ns sdk.test.concurrency-testmode
  (:require [sdk.api :as api]
            [sdk.entity.${found.name} :as e-${found.name}]
            [sdk.testutil :as t]
            [voxgig.struct :as vs]))

;; Eight threads load one seeded record from one test-mode client: the mock
;; reads and writes the records every request of the client shares. A lost
;; race shows only once the loads overlap warm, hence their number.
(defn test-mode-requests []
  (let [client (api/test-sdk (vs/jm "entity" (vs/jm ${JSON.stringify(found.name)} (vs/jm ${key} ${record})))
                             nil)
        start (java.util.concurrent.CyclicBarrier. 8)
        loads (mapv (fn [_]
                      (future
                        (.await start)
                        (dotimes [_ 500]
                          (e-${found.name}/load (api/${clojureAccessor(found.name)} client nil) ${record} nil))))
                    (range 8))
        raised (keep (fn [f] (try @f nil (catch Throwable e e))) loads)]
    (t/is-true (empty? raised) (str "a load raised: " (pr-str (vec raised))))))
`)
  })
}


export {
  Test
}
