
import { test, describe } from 'node:test'
import { equal, ok } from 'node:assert'


import { ProjectNameSDK } from '..'
import { atPath } from './utility/index'


// A project may start retry for every client, whose next attempt would succeed.
const once = () => atPath({ feature: { retry: { active: false } } })


// Network-behaviour simulation over the offline mock transport. The `test`
// feature accepts an optional `net` config so unit tests can exercise slow,
// failing and offline conditions without a live server. These checks drive
// the transport through `direct()`, which needs no entity, so they run for
// every generated SDK regardless of its API shape.
describe('netsim', () => {

  test('offline simulation fails the request', async () => {
    const sdk = ProjectNameSDK.test({ net: { offline: true } })
    const res: any = await sdk.direct({ path: '/ping' })
    equal(res.ok, false, 'offline network must fail the call')
  })

  test('a simulated failure surfaces its status', async () => {
    const sdk = ProjectNameSDK.test({ net: { fail: { times: 1, status: 503 } } }, once())
    const res: any = await sdk.direct({ path: '/ping' })
    equal(res.ok, false)
    equal(res.status, 503, 'simulated failure status is surfaced')
  })

  test('the mock offers no text', async () => {
    const plain: any = await ProjectNameSDK.test().direct({ path: '/ping' })
    equal(plain.text, undefined, 'a test-mode result has no text')
    const failed: any = await ProjectNameSDK.test({ net: { fail: { times: 1, status: 503 } } }, once())
      .direct({ path: '/ping' })
    equal(failed.text, undefined, 'a simulated failure has no text')
  })

  test('latency simulation delays the request', async () => {
    const delay = 60
    const sdk = ProjectNameSDK.test({ net: { latency: { min: delay, max: delay } } })
    const start = Date.now()
    await sdk.direct({ path: '/ping' })
    const elapsed = Date.now() - start
    // Generous lower bound to stay robust on slow CI.
    ok(elapsed >= delay - 25, `expected >= ${delay - 25}ms latency, got ${elapsed}ms`)
  })

  test('a plain test SDK still works with no net simulation', async () => {
    const sdk = ProjectNameSDK.test()
    equal(null !== sdk, true)
  })
})
