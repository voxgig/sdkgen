
const envlocal = __dirname + '/../../../SDKREL/.env.local'
require('../../utility').loadEnvLocal(envlocal)

const Path = require('node:path')
const Fs = require('node:fs')
const { createHash } = require('node:crypto')

const { test, describe, afterEach } = require('node:test')
const assert = require('node:assert')
const { createLiveTransport } = require('../../live-runner')
const { runLiveEntity } = require('../../live-entity')


const { ProjectNameSDK, BaseFeature, stdutil, config } = require('../../..')

const {
  envOverride,
  fileContent,
  liveClientOptions,
  liveDelay,
  makeCtrl,
  makeMatch,
  makeReqdata,
  makeStepData,
  makeValid,
} = require('../../utility')
const { atPath, credential, extendedClient } = require('../../utility/index')


describe('EntityNameEntity', async () => {

  // Per-test live pacing. Delay is read from sdk-test-control.json's
  // `test.live.delayMs`; only sleeps when PROJECTENV_TEST_LIVE=TRUE.
  afterEach(liveDelay('PROJECTENV_TEST_LIVE'))

  test('instance', async () => {
    const testsdk = ProjectNameSDK.test()
    const ent = testsdk.EntityName()
    assert(null != ent)
  })

  // <[SLOT:failure]>


  test('basic', async (t) => {
    // <[SLOT:basic]>
  })

  // <[SLOT:file]>
})


// <[SLOT:basicSetup]>
