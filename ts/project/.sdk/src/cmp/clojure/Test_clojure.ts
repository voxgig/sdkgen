
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, File, Content, Folder, entityCollection, entitySlots } from '@voxgig/sdkgen'

import { TestEntity, fileFlowOf } from './TestEntity_clojure'
import { TestDirect } from './TestDirect_clojure'
import { TestClean } from './TestClean_clojure'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_clojure'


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
            (entity.some((e: any) => 0 < entitySlots(e).length) ? `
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

(defn run [rec]
`)

        // Per-entity accessor / create+list smoke / stream checks
        // (sorted-key order via each() keeps output byte-stable).
        each(entity, (e: any) => {
          TestEntity({ target, entity: e })
        })

        // Per-entity direct()/prepare() escape-hatch checks.
        each(entity, (e: any) => {
          TestDirect({ target, entity: e })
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
      })
    })
  })
})


export {
  Test
}
