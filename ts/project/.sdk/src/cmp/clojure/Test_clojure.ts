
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
      })
    })
  })
})


export {
  Test
}
