
// Behavioural tests for the enterprise feature templates, run offline
// against a simulated network via the feature harness. Each test loads the
// real shipped template source (see featureharness.ts) so a regression in
// project/.sdk/tm/ts/src/feature/** is caught here.

import { test, describe } from 'node:test'
import { strictEqual, ok, deepStrictEqual, rejects } from 'node:assert'
import { getEventListeners } from 'node:events'

import Path from 'node:path'
import Fs from 'node:fs'
import Crypto from 'node:crypto'

import * as struct from '@voxgig/struct'

import {
  jsSchema, makeClient, makeClock, makeResponse, loadBase, loadFeature, loadFeatureModule,
  sandboxLoad, struct as vstruct, UTILITY_DIR,
} from './featureharness'

import {
  PAYCONEX_FORMAT, PAYCONEX_SCHEME, PAYCONEX_GET, PAYCONEX_POST, RFC4231_2,
} from './hmacvectors'

import { PAGING_CASES, PAGING_WALKS, pagingPoint } from './pagingcases'


jsSchema()


// A transport that records every request and replies from a scripted queue
// or a default. Lets tests assert on call count and captured fetchdefs.
function recordingServer(reply?: (n: number, fetchdef: any) => any) {
  const calls: any[] = []
  const server = (_ctx: any, url: string, fetchdef: any) => {
    calls.push({ url, fetchdef })
    if (reply) {
      return reply(calls.length, fetchdef)
    }
    return makeResponse(200, { ok: true, n: calls.length })
  }
  return { server, calls }
}


// Names a default `clean.keys` word is part of; clean masks a value by the
// name of its field, and an operation or an actor is no field.
const SENSITIVE_NAMES = ['api_key_scope', 'api_key', 'token', 'client_secret']


// Each feature that lists what it did on the client, driven to n records: what
// it kept, and how many the counter beside the list, or the callback, was told.
type Kept = { kept: any[], told: number }
const RECORDERS: Record<string, (lang: 'ts' | 'js', n: number, options: any) => Promise<Kept>> = {
  retry: async (lang, n, options) => {
    const rec = recordingServer((at) => makeResponse(at <= n ? 503 : 200, { ok: true }))
    const h = makeClient({ lang, server: rec.server, features: [{ name: 'retry', options: {
      retries: n, minDelay: 1, factor: 1, jitter: false, sleep: () => undefined, ...options } }] })
    strictEqual((await h.op({ op: 'load' })).ok, true)
    return { kept: h.client._retry.retries.map((r: any) => r.attempt), told: h.client._retry.attempts }
  },
  telemetry: async (lang, n, options) => {
    let told = 0
    const h = makeClient({ lang, features: [{ name: 'telemetry', options: {
      exporter: () => { told++ }, ...options } }] })
    for (let at = 1; at <= n; at++) {
      await h.op({ op: 'load', entity: String(at) })
    }
    strictEqual(h.client._telemetry.active, 0)
    return { kept: h.client._telemetry.spans.map((s: any) => parseInt(s.name)), told }
  },
  netsim: async (lang, n, options) => {
    const h = makeClient({ lang, features: [{ name: 'netsim', options: {
      sleep: () => undefined, ...options } }] })
    for (let at = 1; at <= n; at++) {
      h.client._options.feature.netsim.latency = at
      await h.op({ op: 'load' })
    }
    return { kept: h.client._netsim.applied.map((a: any) => a.latency), told: h.client._netsim.calls }
  },
}


describe('feature:max', () => {
  for (const name of Object.keys(RECORDERS)) {
    for (const lang of ['ts', 'js'] as const) {
      test(name + ', ' + lang + ': the list keeps the last max records', async () => {
        deepStrictEqual(await RECORDERS[name](lang, 3, { max: 2 }), { kept: [2, 3], told: 3 })
        deepStrictEqual(await RECORDERS[name](lang, 3, { max: 0 }), { kept: [], told: 3 })
      })

      test(name + ', ' + lang + ': with no max the last thousand stay', async () => {
        const { kept, told } = await RECORDERS[name](lang, 1001, {})
        strictEqual(told, 1001)
        strictEqual(kept.length, 1000)
        deepStrictEqual([kept[0], kept[999]], [2, 1001])
      })
    }
  }
})


describe('feature:netsim', () => {

  test('injects fixed latency then delegates to the transport', async () => {
    const clock = makeClock()
    const h = makeClient({
      features: [{ name: 'netsim', options: { latency: 250, sleep: clock.sleep } }],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
    strictEqual(clock.time, 250, 'latency advanced the (virtual) clock')
    strictEqual(h.client._netsim.calls, 1)
    strictEqual(h.client._netsim.applied[0].latency, 250)
  })

  test('failTimes returns a retryable status for the first N calls', async () => {
    const h = makeClient({
      features: [{ name: 'netsim', options: { failTimes: 2, failStatus: 503 } }],
    })
    const a = await h.op({ op: 'load' })
    const b = await h.op({ op: 'load' })
    const c = await h.op({ op: 'load' })
    strictEqual(a.ok, false)
    strictEqual(a.result.status, 503)
    strictEqual(b.ok, false)
    strictEqual(c.ok, true, 'third call succeeds once the failure budget is spent')
  })

  test('errorTimes throws a connection-level error', async () => {
    const h = makeClient({
      features: [{ name: 'netsim', options: { errorTimes: 1 } }],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'netsim_conn')
  })

  test('offline fails every call', async () => {
    const h = makeClient({
      features: [{ name: 'netsim', options: { offline: true } }],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'netsim_offline')
  })

  test('rateLimitTimes returns 429 with Retry-After', async () => {
    const h = makeClient({
      features: [{ name: 'netsim', options: { rateLimitTimes: 1, retryAfter: 3 } }],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.result.status, 429)
    strictEqual(res.result.headers['retry-after'], '3')
  })
})


describe('feature:retry', () => {

  test('retries transient failures then succeeds', async () => {
    const clock = makeClock()
    // retry wraps netsim (init order): retry re-calls the simulated transport.
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failTimes: 2, failStatus: 503 } },
        { name: 'retry', options: { retries: 3, minDelay: 10, jitter: false, sleep: clock.sleep } },
      ],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
    strictEqual(h.client._netsim.calls, 3, 'two failures + one success')
    strictEqual(h.client._retry.attempts, 2)
  })

  test('gives up after the retry budget and returns the failure', async () => {
    const clock = makeClock()
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failTimes: 9, failStatus: 500 } },
        { name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, false)
    strictEqual(res.result.status, 500)
    strictEqual(h.client._netsim.calls, 3, '1 initial + 2 retries')
  })

  test('honours a server Retry-After over computed backoff', async () => {
    const clock = makeClock()
    const h = makeClient({
      features: [
        { name: 'netsim', options: { rateLimitTimes: 1, retryAfter: 2 } },
        { name: 'retry', options: { retries: 2, minDelay: 10, maxDelay: 60000, jitter: false, sleep: clock.sleep } },
      ],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
    strictEqual(clock.time, 2000, 'waited the Retry-After of 2 seconds')
  })

  test('an empty statuses list retries no status', async () => {
    const { server, calls } = recordingServer(() => makeResponse(503, {}))
    const clock = makeClock()
    const h = makeClient({
      features: [{ name: 'retry', options: { retries: 2, minDelay: 1, statuses: [], sleep: clock.sleep } }],
      server,
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, false)
    strictEqual(calls.length, 1, 'one request, no retry')
    strictEqual(h.client._retry, undefined)
  })

  // RFC 9110: delay-seconds or an HTTP-date; anything else is the backoff (7).
  const RETRY_AFTER: [string, number][] = [
    ['', 7], ['-5', 7], ['0x10', 7], ['1e3', 7], ['nan', 7], ['1.5', 7], ['+1', 7],
    ['0', 0], ['1', 30], [' 1 ', 30], ['007', 30],
    ['Wed, 21 Oct 2015 07:28:00 GMT', 0],
    ['Fri, 01 Jan 2100 00:00:00 GMT', 30],
    ['Friday, 01-Jan-2100 00:00:00 GMT', 7],
    ['Fri, 01 Jan 2100 00:00:00 UTC', 7],
    ['Fri, 41 Jan 2100 00:00:00 GMT', 7],
  ]

  for (const [value, wait] of RETRY_AFTER) {
    test('Retry-After ' + JSON.stringify(value) + ' waits ' + wait + ' ms', async () => {
      const clock = makeClock()
      const { server } = recordingServer((n) =>
        1 === n ? makeResponse(503, {}, { 'Retry-After': value }) : makeResponse(200, {}))
      const h = makeClient({
        features: [{ name: 'retry', options:
          { retries: 1, minDelay: 7, maxDelay: 30, jitter: false, sleep: clock.sleep } }],
        server,
      })
      const res = await h.op({ op: 'load' })
      strictEqual(res.ok, true)
      strictEqual(h.client._retry.retries[0].wait, wait)
    })
  }

  test('a Retry-After date in the future waits until that date', async () => {
    const clock = makeClock()
    const date = new Date(Date.now() + 5000).toUTCString()
    const { server } = recordingServer((n) =>
      1 === n ? makeResponse(503, {}, { 'Retry-After': date }) : makeResponse(200, {}))
    const h = makeClient({
      features: [{ name: 'retry', options:
        { retries: 1, minDelay: 7, maxDelay: 60000, jitter: false, sleep: clock.sleep } }],
      server,
    })
    await h.op({ op: 'load' })
    const wait = h.client._retry.retries[0].wait
    ok(3000 < wait && wait <= 5000, 'waited until the date: ' + wait)
  })
})


describe('feature:timeout', () => {

  test('a slow request resolves to a timeout error', async () => {
    // Real timers with an 8x margin: transport takes ~80ms, deadline 10ms.
    const h = makeClient({
      features: [
        { name: 'netsim', options: { latency: 80 } },
        { name: 'timeout', options: { ms: 10 } },
      ],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'timeout')
    strictEqual(h.client._timeout.count, 1)
  })

  test('a fast request passes through untouched', async () => {
    const h = makeClient({
      features: [{ name: 'timeout', options: { ms: 1000 } }],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
  })
})


describe('feature:ratelimit', () => {

  test('throttles once the burst is exhausted', async () => {
    const clock = makeClock()
    const h = makeClient({
      features: [{
        name: 'ratelimit',
        options: { rate: 1, burst: 2, now: clock.now, sleep: clock.sleep },
      }],
    })
    await h.op({ op: 'load' }) // token 1
    await h.op({ op: 'load' }) // token 2
    await h.op({ op: 'load' }) // must wait for refill
    strictEqual(h.client._ratelimit.throttled, 1)
    ok(clock.time > 0, 'the third call waited for a token')
  })

  test('overlapping calls each reserve their own token', async () => {
    const waits: number[] = []
    const h = makeClient({
      features: [{
        name: 'ratelimit',
        options: { rate: 4, burst: 1, now: () => 0, sleep: (ms: number) => { waits.push(ms) } },
      }],
    })
    await Promise.all([1, 2, 3, 4].map(() => h.op({ op: 'load' })))
    deepStrictEqual(waits, [250, 500, 750])
    strictEqual(h.client._ratelimit.throttled, 3)
    strictEqual(h.client._ratelimit.waitMs, 1500)
  })

  test('overlapping calls go out at the rate, on the real clock', async () => {
    const sent: number[] = []
    const { server } = recordingServer(() => {
      sent.push(Date.now())
      return makeResponse(200, {})
    })
    const h = makeClient({ features: [{ name: 'ratelimit', options: { rate: 20, burst: 1 } }], server })
    await Promise.all([1, 2, 3, 4, 5, 6].map(() => h.op({ op: 'load' })))
    strictEqual(sent.length, 6)
    ok(240 <= sent[5] - sent[0], 'six calls at 20 a second span 250 ms: ' + (sent[5] - sent[0]))
  })
})


// A transport that answers after `ms` unless the request's signal aborts first,
// when it rejects with the signal's reason, as fetch does.
function slowServer(ms: number) {
  const calls: any[] = []
  const server = (_ctx: any, url: string, fetchdef: any) => {
    calls.push({ url, fetchdef })
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => resolve(makeResponse(200, { ok: true })), ms)
      const signal = fetchdef.signal
      if (null == signal) return
      const abort = () => {
        clearTimeout(timer)
        reject(signal.reason)
      }
      if (signal.aborted) return abort()
      signal.addEventListener('abort', abort, { once: true })
    })
  }
  return { server, calls }
}


// Each wait below is far longer than the abort, so a request that ignored the
// signal would take seconds where these take milliseconds.
describe('feature:abort', () => {

  test('a caller abort cancels a request the timeout feature wraps', async () => {
    const { server } = slowServer(2000)
    const h = makeClient({ features: [{ name: 'timeout', options: { ms: 5000 } }], server })
    const ac = new AbortController()
    const reason = new Error('stop')
    setTimeout(() => ac.abort(reason), 20)
    const start = Date.now()
    const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
    ok(Date.now() - start < 1000, 'the request ended at the abort')
    strictEqual(res.ok, false)
    strictEqual(res.error, reason)
    strictEqual(h.client._timeout, undefined, 'an abort is not a timeout')
  })

  test('the deadline still fires while the caller signal stays live', async () => {
    const { server } = slowServer(2000)
    const h = makeClient({ features: [{ name: 'timeout', options: { ms: 20 } }], server })
    const ac = new AbortController()
    const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
    strictEqual(res.error.code, 'timeout')
    strictEqual(getEventListeners(ac.signal, 'abort').length, 0,
      'the timeout leaves no listener on the caller signal')
  })

  test('an aborted request is not retried', async () => {
    const ac = new AbortController()
    const { server, calls } = recordingServer(() => {
      ac.abort()
      return makeResponse(503)
    })
    const clock = makeClock()
    const h = makeClient({
      features: [{ name: 'retry', options: { retries: 3, minDelay: 10, jitter: false, sleep: clock.sleep } }],
      server,
    })
    const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
    strictEqual(calls.length, 1)
    strictEqual(res.error, ac.signal.reason)
    strictEqual(h.client._retry, undefined, 'no retry was scheduled')
  })

  test('an abort whose reason is not an Error is not retried either', async () => {
    // fetch rejects with the reason itself, so a string or a number reaches
    // retry as a non-Error: it must still end the request, not become a response.
    const { server, calls } = slowServer(2000)
    const h = makeClient({
      features: [{ name: 'retry', options: { retries: 3, minDelay: 10, jitter: false } }],
      server,
    })
    const ac = new AbortController()
    setTimeout(() => ac.abort('user cancelled'), 20)
    const start = Date.now()
    const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
    ok(Date.now() - start < 1000, 'the request ended at the abort')
    strictEqual(res.ok, false)
    strictEqual(res.error, 'user cancelled')
    strictEqual(calls.length, 1)
    strictEqual(h.client._retry, undefined, 'no retry was scheduled')
  })

  test('an abort during the retry backoff ends it', async () => {
    const ac = new AbortController()
    const { server, calls } = recordingServer(() => makeResponse(503))
    const h = makeClient({
      features: [{ name: 'retry', options: { retries: 3, minDelay: 2000, jitter: false } }],
      server,
    })
    setTimeout(() => ac.abort(), 20)
    const start = Date.now()
    const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
    ok(Date.now() - start < 1000, 'the backoff ended at the abort')
    strictEqual(calls.length, 1)
    strictEqual(res.error, ac.signal.reason)
  })

  test('an abort during simulated latency ends the request before the transport', async () => {
    const ac = new AbortController()
    const { server, calls } = recordingServer()
    const h = makeClient({ features: [{ name: 'netsim', options: { latency: 2000 } }], server })
    setTimeout(() => ac.abort(), 20)
    const start = Date.now()
    const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
    ok(Date.now() - start < 1000, 'the latency ended at the abort')
    strictEqual(calls.length, 0)
    strictEqual(res.error, ac.signal.reason)
  })

  test('an abort while waiting for a rate-limit token ends the wait', async () => {
    const ac = new AbortController()
    const { server, calls } = recordingServer()
    const h = makeClient({ features: [{ name: 'ratelimit', options: { rate: 0.5, burst: 1 } }], server })
    await h.op({ op: 'load' })
    setTimeout(() => ac.abort(), 20)
    const start = Date.now()
    const res = await h.op({ op: 'load', ctrl: { signal: ac.signal } })
    ok(Date.now() - start < 1000, 'the wait ended at the abort')
    strictEqual(calls.length, 1)
    strictEqual(res.error, ac.signal.reason)
  })
})


describe('feature:cache', () => {

  test('serves a repeated read from cache (one transport call)', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 10000 } }],
      server: rec.server,
    })
    const a = await h.op({ op: 'load', path: '/widget/1' })
    const b = await h.op({ op: 'load', path: '/widget/1' })
    strictEqual(rec.calls.length, 1, 'second read hit the cache')
    deepStrictEqual(a.data, b.data)
    strictEqual(h.client._cache.hit, 1)
    strictEqual(h.client._cache.miss, 1)
  })

  test('does not cache non-GET methods', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cache' }],
      server: rec.server,
    })
    await h.op({ op: 'create', path: '/widget' })
    await h.op({ op: 'create', path: '/widget' })
    strictEqual(rec.calls.length, 2)
  })

  for (const lang of ['ts', 'js'] as const) {
    const cached = (options: any, answer: (path: string, n: number) => any) => {
      const rec = recordingServer()
      const server = (ctx: any, url: string, fetchdef: any) => {
        rec.server(ctx, url, fetchdef)
        return answer(url.slice('http://api.test'.length), rec.calls.length)
      }
      const h = makeClient({ lang, server, features: [{ name: 'cache', options: { ttl: 10000, ...options } }] })
      return {
        h, calls: rec.calls,
        load: async (path: string) => (await h.op({ op: 'load', path })).data,
        total: () => h.feature('cache')._size,
        entries: () => [...h.feature('cache')._store.values()],
      }
    }

    // As the platform's fetch answers: its body offered as text.
    const texted = (text: string) => ({ ...makeResponse(200), text: async () => text,
      json: async () => JSON.parse(text) })

    test(lang + ': the answer of a point that hands out a link to a file is asked for each time', async () => {
      const c = cached({}, (_path, n) => texted('{"url":"https://files.example.test/e1?sig=' + n + '"}'))
      const load = async (point: any) => (await c.h.op({ op: 'load', path: '/episode/e1/audio-link', point })).data.url
      const links = [{ url: 'url', slot: 'audio', dir: 'read' }]
      strictEqual(await load({ links }), 'https://files.example.test/e1?sig=1')
      strictEqual(await load({ links }), 'https://files.example.test/e1?sig=2', 'a stored link was handed out')
      deepStrictEqual(c.entries(), [])
      strictEqual(c.h.client._cache.bypass, 2)

      // Another point's answer is stored as before.
      strictEqual(await load({}), 'https://files.example.test/e1?sig=3')
      strictEqual(await load({}), 'https://files.example.test/e1?sig=3')
    })

    test(lang + ': each answer has a body of its own, and the entry holds only the text', async () => {
      const text = '{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"b":1,"a":2}'
      const c = cached({}, () => texted(text))
      const miss = await c.load('/w/1')
      const hit = await c.load('/w/1')
      deepStrictEqual(miss, JSON.parse(text))
      deepStrictEqual(hit, miss)
      strictEqual(JSON.stringify(hit), JSON.stringify(miss), 'the order of the keys')

      for (const seen of [miss, hit]) {
        seen.list[1].deep = 'changed'
        seen.id = 'changed'
        deepStrictEqual(await c.load('/w/1'), JSON.parse(text), 'a change to one answer reached a later one')
      }
      strictEqual(c.calls.length, 1)

      const { snapshot, size } = c.entries()[0]
      strictEqual(snapshot.text, text)
      strictEqual(snapshot.data, undefined, 'the entry holds a parsed body beside the text')
      strictEqual(size, text.length)
    })

    test(lang + ': a transport of parsed values alone gets back what it gave', async () => {
      const when = new Date(0)
      class Unit { constructor(public of: number) { } }
      const unit = new Unit(3)
      const given: any = { id: 'w1', none: undefined, nan: NaN, when, unit }
      const seed: any = { ...given, list: [1, { deep: true }] }
      const c = cached({}, () => makeResponse(200, seed))
      const miss = await c.load('/w/1')
      const hit = await c.load('/w/1')
      for (const seen of [miss, hit]) {
        deepStrictEqual(seen, { ...given, list: [1, { deep: true }] })
        ok(seen !== seed && seen.unit === unit)
        seen.list[1].deep = 'changed'
        seen.id = 'changed'
      }
      strictEqual(seed.id, 'w1', 'a change to an answer reached the transport\'s own value')
      seed.id = 'theirs'
      const later = await c.load('/w/1')
      deepStrictEqual([later.id, later.list[1].deep], ['w1', true])
      strictEqual(c.calls.length, 1)
      const res = (await c.h.op({ op: 'load', path: '/w/1' })).ctx.response
      strictEqual(res.text, undefined, 'a replay offers text the transport did not')
      strictEqual(await res.json(), await res.json(), 'two reads of one answer give two bodies')
    })

    test(lang + ': size.max bounds the text of the whole store, oldest out first', async () => {
      const sizes: Record<string, number> = { '/a': 40, '/b': 40, '/c': 40, '/large': 90, '/over': 101 }
      const c = cached({ size: { max: 100 } }, (path) => texted(JSON.stringify('x'.repeat(sizes[path] - 2))))
      await c.load('/a')
      await c.load('/b')
      strictEqual(c.total(), 80)
      await c.load('/c')
      strictEqual(c.total(), 80, 'the oldest gave its text back')
      await c.load('/b')
      await c.load('/c')
      strictEqual(c.calls.length, 3, 'the two newest stayed')

      strictEqual((await c.load('/over')).length, 99, 'the answer itself is whole')
      strictEqual(c.h.client._cache.bypass, 1)
      strictEqual(c.total(), 80, 'an answer over the bound evicted something')
      await c.load('/b')
      strictEqual(c.calls.length, 4)

      await c.load('/large')
      strictEqual(c.total(), 90)
      strictEqual(c.entries().length, 1, 'the large answer evicted the older ones')
      await c.load('/large')
      strictEqual(c.calls.length, 5)
      await c.load('/a')
      strictEqual(c.calls.length, 6)
    })

    test(lang + ': values are counted by the length of their text', async () => {
      const c = cached({ size: { max: 20 } }, (path) => makeResponse(200, { v: '/over' === path ? 'x'.repeat(13) : 'x' }))
      await c.load('/w')
      strictEqual(c.total(), '{"v":"x"}'.length)
      await c.load('/over')
      strictEqual(c.h.client._cache.bypass, 1)
    })

    test(lang + ': the store holds 33554432 characters where the option or its map is missing', async () => {
      for (const options of [{}, { size: {} }]) {
        const c = cached(options, (path) => texted(JSON.stringify('x'.repeat('/over' === path ? 33554431 : 33554430))))
        await c.load('/most')
        await c.load('/over')
        deepStrictEqual([c.total(), c.h.client._cache.miss, c.h.client._cache.bypass], [33554432, 1, 1])
      }
    })

    test(lang + ': an entry replaced, expired, evicted or dropped by a write gives its text back', async () => {
      const clock = makeClock()
      const c = cached({ max: 2, now: clock.now }, (_path, n) => 9 === n ? makeResponse(500) : texted('"' + n + '"'))
      await c.load('/a')
      strictEqual(c.total(), 3)
      clock.advance(20000)
      await c.load('/a')
      strictEqual(c.total(), 3, 'the expired entry was counted beside its replacement')
      await c.load('/b')
      await c.load('/c')
      strictEqual(c.total(), 6, 'the evicted entry stayed counted')
      await c.h.op({ op: 'update', path: '/b' })
      strictEqual(c.total(), 3)
      await c.h.op({ op: 'update', path: '/c' })
      strictEqual(c.total(), 0, 'the store is empty and its total is not')

      await c.load('/d')
      strictEqual(c.calls.length, 7)
      strictEqual(c.total(), 3)
      clock.advance(20000)
      await c.load('/e')
      strictEqual(c.total(), 6)
      strictEqual((await c.h.op({ op: 'load', path: '/d' })).ok, false)
      strictEqual(c.total(), 3, 'the entry of a read that then failed stayed counted')
    })
  }

  test('re-fetches after the ttl expires', async () => {
    const clock = makeClock()
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 1000, now: clock.now } }],
      server: rec.server,
    })
    await h.op({ op: 'load', path: '/w' })
    clock.advance(1500)
    await h.op({ op: 'load', path: '/w' })
    strictEqual(rec.calls.length, 2, 'stale entry triggered a refetch')
  })

  // A file is not the cache's to read: it decides by the declared type.
  test('a body that declares another type than JSON passes by, unread', async () => {
    const sent: any[] = []
    const rec = recordingServer(() => {
      const res = makeResponse(200, undefined, { 'content-type': 'audio/wav' })
      res.text = async () => 'RIFF'
      sent.push(res)
      return res
    })
    const h = makeClient({ features: [{ name: 'cache' }], server: rec.server })
    const a = await h.op({ op: 'load', path: '/widget/1/audio' })
    const b = await h.op({ op: 'load', path: '/widget/1/audio' })
    strictEqual(rec.calls.length, 2, 'the body was stored')
    strictEqual(a.ctx.response, sent[0], 'the cache handed on a copy it had read')
    strictEqual(b.ctx.response, sent[1])
    strictEqual(h.client._cache.bypass, 2)
  })

  test('a request header selects its own entry, and no header value is in the key', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 10000 } }],
      server: rec.server,
    })
    await h.op({ op: 'load', path: '/w/1', headers: { 'x-tenant': 'tenant-a' } })
    await h.op({ op: 'load', path: '/w/1', headers: { 'X-Tenant': 'tenant-b' } })
    strictEqual(rec.calls.length, 2, 'a second tenant was served the first tenant\'s entry')
    await h.op({ op: 'load', path: '/w/1', headers: { 'x-tenant': 'tenant-b' } })
    strictEqual(rec.calls.length, 2, 'the same headers, whatever their case, share an entry')
    for (const last of ['b', 'c', 'c']) {
      await h.op({ op: 'load', path: '/w/1', headers: { 'x-tenant': { a: last } } })
    }
    strictEqual(rec.calls.length, 4, 'a map of tenants was not told from another')
    await h.op({ op: 'load', path: '/w/1', headers: { authorization: 'Bearer one' } })
    await h.op({ op: 'load', path: '/w/1', headers: { authorization: 'Bearer two' } })
    strictEqual(rec.calls.length, 6, 'a second credential was served the first one\'s entry')

    const keys = [...h.feature('cache')._store.keys()].join('\n')
    for (const secret of ['tenant-a', 'tenant-b', 'Bearer', 'x-tenant', 'authorization']) {
      ok(!keys.includes(secret), 'the key holds ' + secret + ':\n' + keys)
    }
  })

  test('the header digest is keyed per client', async () => {
    const one = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }] })
    const two = makeClient({ features: [{ name: 'cache', options: { ttl: 10000 } }] })
    await one.op({ op: 'load', path: '/w', headers: { 'x-tenant': 'a' } })
    await two.op({ op: 'load', path: '/w', headers: { 'x-tenant': 'a' } })
    const [a] = [...one.feature('cache')._store.keys()]
    const [b] = [...two.feature('cache')._store.keys()]
    ok(a !== b, 'two clients digested the same headers to the same key: ' + a)
  })

  test('a write drops its own subtree and its parent listing, and nothing else', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 10000 } }],
      server: rec.server,
    })
    const paths = ['/w/1', '/w/1/part', '/w', '/w?page=2', '/w/2', '/other/1', '/']
    for (const path of paths) {
      await h.op({ op: 'load', path })
    }
    strictEqual(rec.calls.length, 7)
    await h.op({ op: 'update', method: 'PUT', path: '/w/1' })
    strictEqual(rec.calls.length, 8)
    for (const path of paths) {
      await h.op({ op: 'load', path })
    }
    strictEqual(rec.calls.length, 12, 'the item, its subtree and its list refetched; the sibling, ' +
      'the other collection and the root stayed cached')
    strictEqual(h.client._cache.hit, 3)
  })

  test('a write to a collection keeps a sibling collection and drops the root listing', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 10000 } }],
      server: rec.server,
    })
    const paths = ['/w', '/w?page=2', '/w/1', '/other', '/']
    for (const path of paths) {
      await h.op({ op: 'load', path })
    }
    await h.op({ op: 'create', path: '/w' })
    for (const path of paths) {
      await h.op({ op: 'load', path })
    }
    strictEqual(rec.calls.length, 5 + 1 + 4, 'only /other stayed cached')
    strictEqual(h.client._cache.hit, 1)
  })

  test('a failed write still drops the collection', async () => {
    const rec = recordingServer((n) => 2 === n ? makeResponse(500, {}) : makeResponse(200, { n }))
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 10000 } }],
      server: rec.server,
    })
    await h.op({ op: 'load', path: '/w/1' })
    await h.op({ op: 'remove', path: '/w/1' })
    await h.op({ op: 'load', path: '/w/1' })
    strictEqual(rec.calls.length, 3)
  })

  test('Cache-Control no-store, private and no-cache are not stored', async () => {
    for (const control of ['no-store', 'private', 'No-Cache', 'max-age=60, private']) {
      const rec = recordingServer(() => makeResponse(200, { ok: true }, { 'Cache-Control': control }))
      const h = makeClient({
        features: [{ name: 'cache', options: { ttl: 10000 } }],
        server: rec.server,
      })
      const a = await h.op({ op: 'load', path: '/w' })
      await h.op({ op: 'load', path: '/w' })
      strictEqual(a.ok, true)
      strictEqual(rec.calls.length, 2, control + ' was stored')
      strictEqual(h.client._cache.bypass, 2, control)
    }
  })

  test('an answer that says to ask again is not stored', async () => {
    for (const lang of ['ts', 'js'] as const) {
      const rec = recordingServer((n: number) =>
        makeResponse(202, { n }, 2 === n ? {} : { 'Retry-After': '1' }))
      const h = makeClient({ lang, features: [{ name: 'cache' }], server: rec.server })
      const seen: number[] = []
      for (let i = 0; i < 3; i++) {
        seen.push((await h.op({ op: 'load', path: '/w' })).data.n)
      }
      deepStrictEqual([lang, seen], [lang, [1, 2, 2]])
      deepStrictEqual(h.client._cache, { hit: 1, miss: 1, bypass: 1 })
    }
  })

  test('Cache-Control max-age caps the ttl, and never extends it', async () => {
    const clock = makeClock()
    const rec = recordingServer(() => makeResponse(200, { ok: true }, { 'cache-control': 'max-age=1' }))
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 10000, now: clock.now } }],
      server: rec.server,
    })
    await h.op({ op: 'load', path: '/w' })
    clock.advance(500)
    await h.op({ op: 'load', path: '/w' })
    strictEqual(rec.calls.length, 1, 'served inside max-age')
    clock.advance(600)
    await h.op({ op: 'load', path: '/w' })
    strictEqual(rec.calls.length, 2, 'max-age=1 expired before the ttl')

    const long = recordingServer(() => makeResponse(200, { ok: true }, { 'cache-control': 'max-age=3600' }))
    const l = makeClient({
      features: [{ name: 'cache', options: { ttl: 1000, now: clock.now } }],
      server: long.server,
    })
    await l.op({ op: 'load', path: '/w' })
    clock.advance(1500)
    await l.op({ op: 'load', path: '/w' })
    strictEqual(long.calls.length, 2, 'max-age extended the configured ttl')
  })

  test('a URL path naming an Object.prototype member is an ordinary entry', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cache', options: { ttl: 10000 } }],
      server: rec.server,
    })
    for (const path of ['/__proto__', '/constructor', '/__proto__', '/constructor']) {
      await h.op({ op: 'load', path })
    }
    strictEqual(rec.calls.length, 2)
    strictEqual(({} as any).expiry, undefined)
    strictEqual(({} as any).snapshot, undefined)
  })
})


describe('feature:cost', () => {

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': an actor and an operation named with a sensitive word reach the sink', async () => {
      const sink: any[] = []
      const h = makeClient({ lang, features: [
        { name: 'cost', options: { unit: 1, sink: (r: any) => sink.push(r) } },
      ] })
      for (const entity of SENSITIVE_NAMES) {
        await h.op({ entity, op: 'list', ctrl: { actor: entity + '-bot' } })
      }
      deepStrictEqual(sink.map((r: any) => [r.entity, r.actor, r.amount]),
        SENSITIVE_NAMES.map((e) => [e, e + '-bot', 1]))
      for (const entity of SENSITIVE_NAMES) {
        deepStrictEqual({ ...h.client._cost.ops[entity + '.list'] }, { calls: 1, amount: 1 })
        deepStrictEqual({ ...h.client._cost.actors[entity + '-bot'] }, { calls: 1, amount: 1 })
      }
    })
  }

  test('prices each call from the rate table and attributes it to the op', async () => {
    const h = makeClient({
      features: [{ name: 'cost', options: { rates: { 'widget.load': 0.25, '*': 0.01 } } }],
    })
    await h.op({ op: 'load' })
    await h.op({ op: 'load' })
    await h.op({ op: 'list' })

    const cost = h.client._cost
    strictEqual(cost.total.calls, 3)
    strictEqual(Math.round(cost.total.amount * 100) / 100, 0.51)
    strictEqual(cost.ops['widget.load'].amount, 0.5)
    strictEqual(cost.ops['widget.list'].amount, 0.01)
    strictEqual(cost.currency, 'USD')
  })

  test('falls back to the flat unit when no rate matches', async () => {
    const h = makeClient({ features: [{ name: 'cost', options: { unit: 0.002 } }] })
    await h.op({ op: 'load' })
    strictEqual(h.client._cost.total.amount, 0.002)
    strictEqual(h.client._cost.last.source, 'unit')
  })

  test('reads a reported cost header and counts it as reported, not estimated', async () => {
    const rec = recordingServer(() => makeResponse(200, { ok: true }, { 'x-request-cost': '4' }))
    const h = makeClient({
      features: [{ name: 'cost', options: { header: 'x-request-cost', perUnit: 0.5, unit: 99 } }],
      server: rec.server,
    })
    await h.op({ op: 'load' })
    const cost = h.client._cost
    strictEqual(cost.total.amount, 2, 'header figure x perUnit wins over unit')
    strictEqual(cost.total.reported, 2)
    strictEqual(cost.total.estimated, 0)
    strictEqual(cost.last.source, 'header')
  })

  test('a body usage figure prices the whole call, replacing the per-attempt estimate', async () => {
    const rec = recordingServer(() => makeResponse(200, { usage: { total_tokens: 1000 } }))
    const h = makeClient({
      features: [{ name: 'cost', options: { path: 'usage.total_tokens', perUnit: 0.00001, unit: 5 } }],
      server: rec.server,
    })
    await h.op({ op: 'load' })
    const cost = h.client._cost
    strictEqual(cost.total.amount, 0.01, 'body figure replaced the 5.0 unit estimate')
    strictEqual(cost.last.source, 'body')
    strictEqual(cost.total.reported, 0.01)
  })

  test('charges every retry attempt, and reports the multiplier', async () => {
    const clock = makeClock()
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failTimes: 2, failStatus: 503 } },
        { name: 'cost', options: { unit: 1 } },
        { name: 'retry', options: { retries: 3, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
    const cost = h.client._cost
    strictEqual(cost.total.attempts, 3, 'two failures plus the success')
    strictEqual(cost.total.amount, 3, 'a retried call is charged per attempt')
    strictEqual(cost.total.calls, 1, 'but attributed as one operation')
    strictEqual(cost.last.attempts, 3)
  })

  test('ordered inside the cache, a cache hit costs nothing', async () => {
    const rec = recordingServer()
    // cost first => cost is INNER, so a hit served by cache never reaches it.
    const h = makeClient({
      features: [
        { name: 'cost', options: { unit: 2 } },
        { name: 'cache', options: { ttl: 10000 } },
      ],
      server: rec.server,
    })
    await h.op({ op: 'load', path: '/widget/1' })
    await h.op({ op: 'load', path: '/widget/1' })

    strictEqual(rec.calls.length, 1, 'second read served from cache')
    strictEqual(h.client._cost.total.amount, 2, 'only the real call was charged')
    strictEqual(h.client._cost.total.attempts, 1)
  })

  test('attributes spend to the per-call actor', async () => {
    const h = makeClient({ features: [{ name: 'cost', options: { unit: 1 } }] })
    await h.op({ op: 'load', ctrl: { actor: 'user:42' } })
    await h.op({ op: 'load', ctrl: { actor: 'user:42' } })
    await h.op({ op: 'load', ctrl: { actor: 'svc:sync' } })

    const actors = h.client._cost.actors
    strictEqual(actors['user:42'].amount, 2)
    strictEqual(actors['user:42'].calls, 2)
    strictEqual(actors['svc:sync'].amount, 1)
  })

  test('an actor named like a prototype member gets its own entry and touches nothing else', async () => {
    const h = makeClient({ features: [{ name: 'cost', options: { unit: 1 } }] })
    await h.op({ op: 'load', ctrl: { actor: '__proto__' } })
    await h.op({ op: 'load', ctrl: { actor: 'constructor' } })
    await h.op({ op: 'load', ctrl: { actor: 'toString' } })

    const actors = h.client._cost.actors
    deepStrictEqual(Object.keys(actors).sort(), ['__proto__', 'constructor', 'toString'])
    strictEqual(actors['__proto__'].calls, 1)
    strictEqual(actors['constructor'].amount, 1)
    strictEqual(actors['toString'].calls, 1)
    const fresh: any = {}
    strictEqual(fresh.calls, undefined)
    strictEqual(fresh.amount, undefined)
    strictEqual((Object as any).calls, undefined)
    strictEqual(JSON.parse(JSON.stringify(h.client._cost)).actors['__proto__'].calls, 1)
  })

  test('warns but continues once the budget is spent', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cost', options: { unit: 1, budget: 2 } }],
      server: rec.server,
    })
    await h.op({ op: 'load' })
    await h.op({ op: 'load' })
    const third = await h.op({ op: 'load' })

    strictEqual(third.ok, true, 'warn does not block')
    strictEqual(rec.calls.length, 3)
    strictEqual(h.client._cost.budget.exceeded, true)
    strictEqual(h.client._cost.budget.remaining, 0)
  })

  test('denies a call once the budget is spent, before it reaches the network', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'cost', options: { unit: 1, budget: 2, onBudget: 'deny' } }],
      server: rec.server,
    })
    await h.op({ op: 'load' })
    await h.op({ op: 'load' })
    const third = await h.op({ op: 'load' })

    strictEqual(third.ok, false)
    strictEqual(third.error.code, 'cost_budget')
    strictEqual(rec.calls.length, 2, 'the denied call never reached the transport')
  })

  test('a budget of zero means no ceiling', async () => {
    const h = makeClient({ features: [{ name: 'cost', options: { unit: 1, onBudget: 'deny' } }] })
    for (let i = 0; i < 5; i++) {
      strictEqual((await h.op({ op: 'load' })).ok, true)
    }
    strictEqual(h.client._cost.total.amount, 5)
  })


  test('charges attempts when the transport throws, so retry cannot spend free', async () => {
    const clock = makeClock()
    let calls = 0
    const server = () => { calls++; throw new Error('ECONNRESET') }
    const h = makeClient({
      features: [
        { name: 'cost', options: { unit: 1 } },
        { name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ],
      server,
    })
    await h.op({ op: 'load' })

    strictEqual(calls, 3, 'the transport rejected three times')
    strictEqual(h.client._cost.total.attempts, 3, 'every rejected attempt is charged')
    strictEqual(h.client._cost.total.amount, 3, 'and a failed operation still commits')
    strictEqual(h.client._cost.total.calls, 1, 'committed once, via PreUnexpected')
  })

  test('a denied budget stops a run of connection failures', async () => {
    const clock = makeClock()
    let calls = 0
    const server = () => { calls++; throw new Error('ECONNRESET') }
    const h = makeClient({
      features: [
        { name: 'cost', options: { unit: 1, budget: 2, onBudget: 'deny' } },
        { name: 'retry', options: { retries: 5, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ],
      server,
    })
    await h.op({ op: 'load' })
    const after = await h.op({ op: 'load' })

    strictEqual(after.ok, false)
    strictEqual(after.error.code, 'cost_budget', 'the ceiling held against thrown failures')
  })

  test('keeps reported and estimated apart per attempt, not per operation', async () => {
    const clock = makeClock()
    // Attempt 1: 503 with no cost header -> priced from the table (estimated).
    // Attempt 2: 200 carrying the header  -> reported.
    const rec = recordingServer((n) =>
      1 === n ? makeResponse(503) : makeResponse(200, { ok: true }, { 'x-cost': '2' }))
    const h = makeClient({
      features: [
        { name: 'cost', options: { header: 'x-cost', perUnit: 1, rates: { '*': 5 } } },
        { name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ],
      server: rec.server,
    })
    await h.op({ op: 'load' })

    const total = h.client._cost.total
    strictEqual(total.amount, 7, '5 from the table plus 2 from the header')
    strictEqual(total.estimated, 5, 'the table-priced attempt stays estimated')
    strictEqual(total.reported, 2, 'the header-priced attempt stays reported')
  })

  test('matches a plain response header map case-insensitively', async () => {
    // A custom system.fetch may return conventional casing; HTTP header
    // names are case-insensitive.
    const rec = recordingServer(() => ({
      status: 200,
      statusText: 'OK',
      body: 'not-used',
      json: async () => ({ ok: true }),
      headers: { 'X-Request-Cost': '4' },
    }))
    const h = makeClient({
      features: [{ name: 'cost', options: { header: 'x-request-cost', perUnit: 0.5, unit: 99 } }],
      server: rec.server,
    })
    await h.op({ op: 'load' })

    strictEqual(h.client._cost.total.amount, 2, 'the mixed-case header was found')
    strictEqual(h.client._cost.last.source, 'header')
  })

  test('sink receives one record per operation', async () => {
    const seen: any[] = []
    const h = makeClient({
      features: [{ name: 'cost', options: { unit: 0.5, sink: (r: any) => seen.push(r) } }],
    })
    await h.op({ op: 'load' })
    await h.op({ op: 'list' })
    strictEqual(seen.length, 2)
    strictEqual(seen[0].op, 'load')
    strictEqual(seen[0].amount, 0.5)
    strictEqual(seen[1].op, 'list')
    strictEqual(seen[0].currency, 'USD')
  })
})


describe('feature:idempotency', () => {

  test('adds an Idempotency-Key to mutating requests', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'idempotency' }],
      server: rec.server,
    })
    await h.op({ op: 'create', path: '/widget' })
    const sent = rec.calls[0].fetchdef.headers
    ok(null != sent['Idempotency-Key'], 'key header present')
  })

  test('leaves read requests untouched', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'idempotency' }],
      server: rec.server,
    })
    await h.op({ op: 'load', path: '/widget/1' })
    strictEqual(rec.calls[0].fetchdef.headers['Idempotency-Key'], undefined)
  })

  test('does not overwrite a caller-provided key', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'idempotency' }],
      server: rec.server,
    })
    await h.op({ op: 'create', path: '/widget', headers: { 'Idempotency-Key': 'caller-123' } })
    strictEqual(rec.calls[0].fetchdef.headers['Idempotency-Key'], 'caller-123')
  })
})


describe('feature:hmac', () => {

  // A client that chose PayConex's scheme, in test mode, its time and nonce pinned.
  function signer(over: {
    features?: any[], server?: any, options?: any, derived?: any, lang?: 'ts' | 'js'
  } = {}) {
    const rec = recordingServer()
    const h = makeClient({
      lang: over.lang,
      base: PAYCONEX_GET.base,
      server: over.server || rec.server,
      features: over.features || [{ name: 'hmac' }],
      options: {
        key: { id: PAYCONEX_GET.apikey, secret: PAYCONEX_GET.secret },
        auth: { scheme: 'hmac' },
        system: { now: PAYCONEX_GET.now, nonce: PAYCONEX_GET.nonce },
        ...(over.options || {}),
      },
      derived: over.derived || { testmode: true, scheme: PAYCONEX_SCHEME },
    })
    return { h, rec }
  }

  // The signature node:crypto computes for what the transport received.
  function verify(call: any, secret = PAYCONEX_GET.secret) {
    const header = call.fetchdef.headers.authorization
    const [, nonce, timestamp, response] =
      header.match(/nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"/)
    const url = new URL(call.url)
    const bodyhash = Crypto.createHash('sha256').update(call.fetchdef.body ?? '').digest('hex')
    const signed = call.fetchdef.method + ' ' + url.pathname + '\n' + nonce + '\n' +
      timestamp + '\n\n' + bodyhash
    strictEqual(response, Crypto.createHmac('sha256', secret).update(signed).digest('hex'))
    return { nonce, timestamp }
  }

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': a GET is signed as the vendor example is', async () => {
      const { h, rec } = signer({ lang })
      const res = await h.op({ op: 'load', path: PAYCONEX_GET.path })
      strictEqual(res.ok, true)
      strictEqual(rec.calls[0].fetchdef.headers.authorization, PAYCONEX_GET.header)
      deepStrictEqual(h.client._hmac, { signed: 1, refused: 0 })
    })

    test(lang + ': a POST hashes its body exactly as sent', async () => {
      const { h, rec } = signer({ lang })
      const res = await h.op({ op: 'create', path: PAYCONEX_GET.path, body: PAYCONEX_POST.body })
      strictEqual(res.ok, true)
      strictEqual(rec.calls[0].fetchdef.body, PAYCONEX_POST.body)
      strictEqual(rec.calls[0].fetchdef.headers.authorization, PAYCONEX_POST.header)
    })

    test(lang + ': the primitive meets RFC 4231 test case 2', async () => {
      const { hmac } = loadFeatureModule('hmac', lang)
      const utf8 = (text: string) => new TextEncoder().encode(text)
      for (const digest of ['sha256', 'sha512'] as const) {
        const mac = await hmac(digest, utf8(RFC4231_2.key), utf8(RFC4231_2.data))
        strictEqual(Buffer.from(mac).toString('hex'), RFC4231_2[digest])
      }
    })
  }

  test('a retry is signed afresh, with a new nonce', async () => {
    const clock = makeClock()
    const rec = recordingServer((n) => makeResponse(n < 2 ? 503 : 200, { ok: true }))
    const { h } = signer({
      server: rec.server,
      options: { system: { now: PAYCONEX_GET.now } },
      features: [
        { name: 'hmac' },
        { name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ],
    })
    const res = await h.op({ op: 'load', path: PAYCONEX_GET.path })
    strictEqual(res.ok, true)
    strictEqual(rec.calls.length, 2)
    const [first, second] = rec.calls.map((call) => verify(call))
    ok(first.nonce !== second.nonce, 'each attempt carries its own nonce')
    strictEqual(first.nonce.length, 64)
    deepStrictEqual(h.client._hmac, { signed: 2, refused: 0 })
  })

  test('a retried write keeps its idempotency key and is signed afresh', async () => {
    const clock = makeClock()
    const rec = recordingServer((n) => makeResponse(n < 2 ? 503 : 200, { ok: true }))
    const { h } = signer({
      server: rec.server,
      options: { system: { now: PAYCONEX_GET.now } },
      features: [
        { name: 'idempotency' },
        { name: 'hmac' },
        { name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } },
      ],
    })
    const res = await h.op({ op: 'create', path: PAYCONEX_GET.path, body: PAYCONEX_POST.body })
    strictEqual(res.ok, true)
    const keys = rec.calls.map((call) => call.fetchdef.headers['Idempotency-Key'])
    ok('string' === typeof keys[0] && keys[0] === keys[1], 'one key for both attempts')
    const [first, second] = rec.calls.map((call) => verify(call))
    ok(first.nonce !== second.nonce, 'one signature per attempt')
  })

  test('a response served from the cache is never signed', async () => {
    const { h, rec } = signer({
      features: [{ name: 'hmac' }, { name: 'cache', options: { ttl: 10000 } }],
    })
    await h.op({ op: 'load', path: PAYCONEX_GET.path })
    await h.op({ op: 'load', path: PAYCONEX_GET.path })
    strictEqual(rec.calls.length, 1)
    deepStrictEqual(h.client._hmac, { signed: 1, refused: 0 })
  })

  test('a stream body is refused, naming it, before it reaches the transport', async () => {
    const { h, rec } = signer()
    const body = new ReadableStream({ start(c) { c.enqueue(new Uint8Array([1])); c.close() } })
    const res = await h.op({ op: 'create', path: PAYCONEX_GET.path, body })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'hmac_body')
    ok(/a stream body/.test(res.error.message), res.error.message)
    strictEqual(rec.calls.length, 0)
    deepStrictEqual(h.client._hmac, { signed: 0, refused: 1 })
  })

  test('a multipart body is refused, naming it', async () => {
    const { h, rec } = signer()
    const res = await h.op({
      op: 'create', path: PAYCONEX_GET.path, body: { name: 'w' },
      point: { body: { kind: 'multipart' } },
    })
    strictEqual(res.error.code, 'hmac_body')
    ok(/a multipart body/.test(res.error.message), res.error.message)
    strictEqual(rec.calls.length, 0)
  })

  test('the time and nonce options are read in test mode only', async () => {
    const { h, rec } = signer({ derived: { testmode: false, scheme: PAYCONEX_SCHEME } })
    const before = Math.floor(Date.now() / 1000)
    await h.op({ op: 'load', path: PAYCONEX_GET.path })
    const { nonce, timestamp } = verify(rec.calls[0])
    ok(nonce !== PAYCONEX_GET.nonce)
    ok(Number(timestamp) >= before && Number(timestamp) <= before + 60, timestamp)
  })

  test('a live client without its secret is refused; a test client is sent unsigned', async () => {
    const live = signer({
      options: { key: { id: PAYCONEX_GET.apikey } }, derived: { testmode: false, scheme: PAYCONEX_SCHEME },
    })
    const refused = await live.h.op({ op: 'load', path: PAYCONEX_GET.path })
    strictEqual(refused.error.code, 'hmac_credential')
    ok(/key\.secret is not set/.test(refused.error.message), refused.error.message)
    strictEqual(live.rec.calls.length, 0)

    const mock = signer({ options: { key: undefined } })
    strictEqual((await mock.h.op({ op: 'load', path: PAYCONEX_GET.path })).ok, true)
    strictEqual(mock.rec.calls[0].fetchdef.headers.authorization, undefined)
    deepStrictEqual(mock.h.client._hmac, { signed: 0, refused: 0 })
  })

  test('a secret that is not in the declared encoding is refused', async () => {
    const scheme = { ...PAYCONEX_SCHEME, hmac: { ...PAYCONEX_FORMAT, decode: 'hex' } }
    const { h, rec } = signer({
      options: { key: { id: PAYCONEX_GET.apikey, secret: 'not-hex' } }, derived: { testmode: true, scheme } })
    strictEqual((await h.op({ op: 'load', path: PAYCONEX_GET.path })).error.code, 'hmac_secret')
    strictEqual(rec.calls.length, 0)
  })

  test('another scheme, or auth off, leaves the request as it is', async () => {
    const basic = { testmode: true, scheme: { name: 'basicAuth', kind: 'basic' } }
    for (const over of [{ options: { auth: { active: false } } }, { derived: basic }]) {
      const { h, rec } = signer(over)
      strictEqual((await h.op({ op: 'load', path: PAYCONEX_GET.path })).ok, true)
      strictEqual(rec.calls[0].fetchdef.headers.authorization, undefined)
      deepStrictEqual(h.client._hmac, { signed: 0, refused: 0 })
    }
  })

  test('a signature header the clean keys do not name is masked by its name', async () => {
    const scheme = { ...PAYCONEX_SCHEME, hmac: { ...PAYCONEX_FORMAT, header: 'x-hmac' } }
    const { h, rec } = signer({ derived: { testmode: true, scheme } })
    await h.op({ op: 'load', path: PAYCONEX_GET.path })
    strictEqual(rec.calls[0].fetchdef.headers['x-hmac'], PAYCONEX_GET.header)
    strictEqual(h.utility.cleanSecret(h.rootctx, 'X-Hmac', 'plain'), true)
    strictEqual(h.utility.cleanSecret(h.rootctx, 'X-Other', 'plain'), false)
  })
})


describe('feature:rbac', () => {

  test('denies an operation lacking the required permission, before any call', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'rbac', options: { rules: { 'widget.remove': 'admin' }, permissions: [] } }],
      server: rec.server,
    })
    const res = await h.op({ op: 'remove', path: '/widget/1' })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'rbac_denied')
    strictEqual(rec.calls.length, 0, 'no network call for a denied op')
    strictEqual(h.client._rbac.denied, 1)
  })

  test('allows an operation when the permission is held', async () => {
    const h = makeClient({
      features: [{ name: 'rbac', options: { rules: { 'widget.remove': 'admin' }, permissions: ['admin'] } }],
    })
    const res = await h.op({ op: 'remove', path: '/widget/1' })
    strictEqual(res.ok, true)
    strictEqual(h.client._rbac.allowed, 1)
  })

  test('a wildcard permission grants everything', async () => {
    const h = makeClient({
      features: [{ name: 'rbac', options: { rules: { '*': 'anything' }, permissions: ['*'] } }],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
  })

  test('default-deny blocks ops without a matching rule', async () => {
    const h = makeClient({
      features: [{ name: 'rbac', options: { deny: true, permissions: [] } }],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'rbac_denied')
  })

  test('a required permission named like a prototype member is not held by default', async () => {
    for (const perm of ['constructor', 'toString', '__proto__']) {
      const h = makeClient({
        features: [{ name: 'rbac', options: { rules: { load: perm }, permissions: ['reader'] } }],
      })
      const res = await h.op({ op: 'load' })
      strictEqual(res.ok, false, perm + ' was granted without being held')
      strictEqual(res.error.code, 'rbac_denied')
    }
  })
})


describe('feature:metrics', () => {

  test('counts successes and failures per operation', async () => {
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 500 } },
        { name: 'metrics', options: {} },
      ],
    })
    await h.op({ op: 'load' })   // fails (500)
    await h.op({ op: 'load' })   // ok
    await h.op({ op: 'list' })   // ok
    const m = h.client._metrics
    strictEqual(m.total.count, 3)
    strictEqual(m.total.ok, 2)
    strictEqual(m.total.err, 1)
    strictEqual(m.ops['widget.load'].count, 2)
    strictEqual(m.ops['widget.list'].count, 1)
  })

  test('the sink gets a copy of the counters once per operation', async () => {
    const seen: any[] = []
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 500 } },
        { name: 'metrics', options: { sink: (m: any) => seen.push(m) } },
      ],
    })
    await h.op({ op: 'load' })   // fails (500): PreDone, then PreUnexpected
    await h.op({ op: 'list' })
    strictEqual(seen.length, 2)
    deepStrictEqual(seen.map((m) => m.total.count), [1, 2])
    strictEqual(seen[0].total.err, 1)
    strictEqual(seen[1].ops['widget.list'].ok, 1)
    seen[1].total.count = 99
    strictEqual(h.client._metrics.total.count, 2)
  })

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': the sink gets the counters of an operation named with a sensitive word', async () => {
      const seen: any[] = []
      const h = makeClient({ lang, features: [
        { name: 'metrics', options: { sink: (m: any) => seen.push(m) } },
      ] })
      for (const entity of SENSITIVE_NAMES) {
        await h.op({ entity, op: 'list' })
      }
      const last = seen[seen.length - 1]
      deepStrictEqual(Object.keys(last.ops), SENSITIVE_NAMES.map((e) => e + '.list'))
      for (const entity of SENSITIVE_NAMES) {
        strictEqual(last.ops[entity + '.list'].count, 1, JSON.stringify(last))
        strictEqual(last.ops[entity + '.list'].ok, 1, JSON.stringify(last))
      }
      strictEqual(last.total.count, SENSITIVE_NAMES.length)
    })
  }
})


describe('feature:telemetry', () => {

  test('opens a span per op and propagates trace headers', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'telemetry' }],
      server: rec.server,
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
    strictEqual(h.client._telemetry.spans.length, 1)
    const span = h.client._telemetry.spans[0]
    strictEqual(span.ok, true)
    ok(null != span.traceId && null != span.spanId)
    const sent = rec.calls[0].fetchdef.headers
    strictEqual(sent['X-Trace-Id'], span.traceId)
    ok(/^00-.+-.+-01$/.test(sent['traceparent']))
  })

  // The patterns OpenTelemetry's W3C propagator accepts in a traceparent.
  test('default ids are W3C trace context: random hex, never all zeros', async () => {
    const h = makeClient({ features: [{ name: 'telemetry' }] })
    for (let i = 0; i < 20; i++) await h.op({ op: 'load' })
    const spans = h.client._telemetry.spans
    for (const span of spans) {
      ok(/^[0-9a-f]{32}$/.test(span.traceId) && !/^0+$/.test(span.traceId), span.traceId)
      ok(/^[0-9a-f]{16}$/.test(span.spanId) && !/^0+$/.test(span.spanId), span.spanId)
    }
    strictEqual(new Set(spans.map((s: any) => s.traceId)).size, spans.length)
  })

  test('idgen still supplies the ids', async () => {
    const h = makeClient({
      features: [{ name: 'telemetry', options: { idgen: (kind: string) => kind + '-X' } }],
    })
    await h.op({ op: 'load' })
    const span = h.client._telemetry.spans[0]
    deepStrictEqual([span.traceId, span.spanId], ['trace-X', 'span-X'])
  })
})


describe('feature:debug', () => {

  test('captures a redacted request/response trace', async () => {
    const h = makeClient({
      features: [{ name: 'debug' }],
    })
    await h.op({ op: 'load', headers: { authorization: 'Bearer secret' } })
    const entry = h.client._debug.entries[0]
    strictEqual(entry.status, 200)
    strictEqual(entry.headers.authorization, '[redacted]')
    strictEqual(entry.op, 'widget.load')
    ok(entry.durationMs >= 0)
  })
})


// With `trace` on, an entry also holds what the call built: the context at
// PrePoint, the spec at PreRequest, and at PreResponse the fetch definition
// the transport was handed.
describe('feature:debug-trace', () => {

  test('is off by default, with the feature on', async () => {
    const h = makeClient({ features: [{ name: 'debug' }] })
    await h.op({ op: 'load' })
    const entry = h.client._debug.entries[0]
    strictEqual(entry.op, 'widget.load')
    ok(!('trace' in entry), JSON.stringify(entry))
  })

  test('records the context, the spec and the fetch definition', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'debug', options: { trace: true } }],
      headers: { 'x-client': 'c1' },
      server: rec.server,
    })
    await h.op({
      op: 'create', path: '/account/A1/widget',
      match: { account_id: 'A1' },
      reqdata: { size: 2, name: 'w1' },
      query: { verbose: 'yes' },
      body: { name: 'w1', size: 2 },
    })
    const entry = h.client._debug.entries[0]
    strictEqual(entry.method, 'POST')
    deepStrictEqual(entry.trace.context, {
      op: 'create', entity: 'widget',
      match: ['account_id'], data: [], reqmatch: [], reqdata: ['name', 'size'],
    })
    deepStrictEqual(entry.trace.spec, {
      method: 'POST', path: '/account/A1/widget', params: {},
      query: { verbose: 'yes' }, headers: { 'x-client': 'c1' },
      body: { name: 'w1', size: 2 },
    })
    const sent = rec.calls[0].fetchdef.body
    strictEqual(typeof sent, 'string')
    deepStrictEqual(entry.trace.fetchdef, {
      url: 'http://api.test/account/A1/widget?verbose=yes', method: 'POST',
      headers: { 'x-client': 'c1' }, bodySize: sent.length,
    })
  })

  test('each part is taken at its own step', async () => {
    const h = makeClient({
      features: [
        { name: 'debug', options: { trace: true } },
        { name: 'clienttrack', options: { clientName: 'Acme' } },
      ],
    })
    await h.ready()
    await h.op({ op: 'load' })
    const trace = h.client._debug.entries[0].trace
    strictEqual(trace.spec.headers['X-Request-Id'], undefined,
      'the spec is taken before a later PreRequest hook adds to it')
    strictEqual(typeof trace.fetchdef.headers['X-Request-Id'], 'string',
      'the fetch definition is what the transport was handed')
  })

  test('a call refused before its request still leaves an entry, with its context', async () => {
    const refuse = (trace: boolean) => makeClient({
      features: [
        { name: 'debug', options: { trace } },
        { name: 'rbac', options: { deny: true, permissions: [] } },
      ],
    })

    const off = refuse(false)
    strictEqual((await off.op({ op: 'load', reqmatch: { id: 'w1' } })).ok, false)
    deepStrictEqual(off.client._debug.entries, [], 'without trace an entry opens at PreRequest')

    const on = refuse(true)
    strictEqual((await on.op({ op: 'load', reqmatch: { id: 'w1' } })).ok, false)
    const entry = on.client._debug.entries[0]
    strictEqual(entry.ok, false)
    strictEqual(entry.method, undefined)
    deepStrictEqual(entry.trace.context.reqmatch, ['id'])
    deepStrictEqual(Object.keys(entry.trace), ['context'])
  })

  test('the redact list masks the headers of the trace too', async () => {
    const h = makeClient({
      features: [{ name: 'debug', options: { trace: true, redact: ['x-trace'] } }],
    })
    await h.op({ op: 'load', headers: { 'x-trace': 'abc', 'x-plain': 'kept' } })
    const trace = h.client._debug.entries[0].trace
    strictEqual(trace.spec.headers['x-trace'], '[redacted]')
    strictEqual(trace.fetchdef.headers['x-trace'], '[redacted]')
    strictEqual(trace.fetchdef.headers['x-plain'], 'kept')
  })
})


// The transport is handed the body serialised, where clean can mask a
// registered value but not a field by its name: the trace keeps its size.
describe('feature:debug-trace-body', () => {

  const FIELD = 'CANARY-PW-j4k8m2n6p0'

  async function sendField(lang: 'ts' | 'js', clean?: any) {
    const seen: any[] = []
    const rec = recordingServer()
    const h = makeClient({
      lang,
      options: null == clean ? {} : { clean },
      features: [{ name: 'debug', options: { trace: true, onEntry: (e: any) => seen.push(e) } }],
      server: rec.server,
    })
    const data = { name: 'w1', password: FIELD }
    await h.op({ op: 'create', reqdata: data, body: data })
    return { entries: h.client._debug.entries, seen, sent: rec.calls[0].fetchdef.body }
  }

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': a field under a sensitive name never leaves through the trace', async () => {
      const { entries, seen, sent } = await sendField(lang)
      ok('string' === typeof sent && sent.includes(FIELD), 'the transport was not handed the field')
      strictEqual(seen.length, 1)
      for (const out of [entries, ...seen]) {
        ok(!JSON.stringify(out).includes(FIELD), 'the field left: ' + JSON.stringify(out))
      }
      const trace = entries[0].trace
      strictEqual(trace.spec.body.password, '[redacted]')
      strictEqual(trace.fetchdef.bodySize, sent.length)
      ok(!('body' in trace.fetchdef), JSON.stringify(trace.fetchdef))
    })

    test(lang + ': with clean off the field shows in the spec, so the check above is not vacuous',
      async () => {
        const { entries } = await sendField(lang, { active: false })
        strictEqual(entries[0].trace.spec.body.password, FIELD)
      })

    test(lang + ': a body of bytes is sized in bytes, and a call without a body has no size',
      async () => {
        const h = makeClient({ lang, features: [{ name: 'debug', options: { trace: true } }] })
        await h.op({ op: 'create', body: new Uint8Array([1, 2, 3, 4]) })
        await h.op({ op: 'load' })
        const [bytes, none] = h.client._debug.entries.map((e: any) => e.trace.fetchdef)
        strictEqual(bytes.bodySize, 4)
        ok(!('bodySize' in none) && !('body' in none), JSON.stringify(none))
      })
  }
})


describe('feature:audit', () => {

  test('records one outcome per operation', async () => {
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 500 } },
        { name: 'audit', options: { actor: 'svc-account' } },
      ],
    })
    await h.op({ op: 'remove', path: '/widget/1' }) // fails
    await h.op({ op: 'load' })                       // ok
    const recs = h.client._audit.records
    strictEqual(recs.length, 2, 'exactly one record per op (no double-log on failure)')
    strictEqual(recs[0].outcome, 'error')
    strictEqual(recs[0].actor, 'svc-account')
    strictEqual(recs[1].outcome, 'ok')
  })
})



describe('feature:telemetry+debug+audit', () => {

  test("one operation's span, debug entry and audit record carry its context id", async () => {
    const h = makeClient({ features: [{ name: 'telemetry' }, { name: 'debug' }, { name: 'audit' }] })
    await h.op({ op: 'load' })
    await h.op({ op: 'list' })
    const ids = (recs: any[]) => recs.map((rec: any) => rec.correlationId)
    const calls = ids(h.client._audit.records)
    deepStrictEqual(calls.length, 2)
    ok(calls.every((id: any) => 'string' === typeof id && '' !== id), JSON.stringify(calls))
    ok(calls[0] !== calls[1], 'each operation has its own id')
    deepStrictEqual(ids(h.client._telemetry.spans), calls)
    deepStrictEqual(ids(h.client._debug.entries), calls)
  })
})


describe('feature:clienttrack', () => {

  test('stamps stable client id and unique request ids', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'clienttrack', options: { clientName: 'Acme', clientVersion: '2.0.0' } }],
      server: rec.server,
    })
    await h.ready()
    await h.op({ op: 'load' })
    await h.op({ op: 'load' })
    const h0 = rec.calls[0].fetchdef.headers
    const h1 = rec.calls[1].fetchdef.headers
    strictEqual(h0['User-Agent'], 'Acme/2.0.0')
    strictEqual(h0['X-Client-Id'], h1['X-Client-Id'], 'same session across calls')
    ok(h0['X-Request-Id'] !== h1['X-Request-Id'], 'unique request id per call')
    strictEqual(h.client._clienttrack.requests, 2)
  })
})


describe('feature:paging', () => {

  test('stamps page params and reads pagination signals', async () => {
    const rec = recordingServer((_n, _fd) =>
      makeResponse(200, { items: [1, 2], hasMore: true, next: '/widget?page=2' },
        { 'x-next-page': '2', 'x-total-count': '5' }))
    const h = makeClient({
      features: [{ name: 'paging', options: { limit: 2 } }],
      server: rec.server,
    })
    const res = await h.op({ op: 'list', path: '/widget', point: { args: { query: [{ name: 'page' }] } } })
    strictEqual(res.ok, true)
    // outbound page/limit query
    const url = rec.calls[0].url
    ok(/[?&]page=1(&|$)/.test(url), 'page param stamped: ' + url)
    ok(/[?&]limit=2(&|$)/.test(url), 'limit param stamped: ' + url)
    // inbound pagination signals
    strictEqual(res.result.paging.hasMore, true)
    strictEqual(res.result.paging.nextPage, 2)
    strictEqual(res.result.paging.totalCount, 5)
  })

  test('reads snake_case body signals and writes the record back into ctrl', async () => {
    let calls = 0
    const rec = recordingServer(() => 1 === ++calls ?
      makeResponse(200, { items: [1], has_more: true, next_cursor: 'c2' }) :
      makeResponse(200, { items: [2], has_more: false }))
    const h = makeClient({ features: [{ name: 'paging' }], server: rec.server })
    const ctrl: any = {}
    const res = await h.op({ op: 'list', path: '/widget', ctrl })
    strictEqual(res.result.paging.hasMore, true)
    strictEqual(res.result.paging.cursor, 'c2')
    strictEqual(ctrl.paging.hasMore, true, 'record written back into ctrl')
    strictEqual(ctrl.paging.cursor, 'c2')
    strictEqual(h.client._paging.last, res.result.paging)

    // Reusing the ctrl continues from the cursor.
    await h.op({ op: 'list', path: '/widget', ctrl })
    ok(/[?&]cursor=c2(&|$)/.test(rec.calls[1].url), 'cursor sent: ' + rec.calls[1].url)
    strictEqual(ctrl.paging.hasMore, false)
    strictEqual(ctrl.paging.cursor, undefined)
  })

  test('continues from the written-back next page when there is no cursor', async () => {
    let calls = 0
    const rec = recordingServer(() => 1 === ++calls ?
      makeResponse(200, { items: [1], next_page: 2 }, { 'x-page': '1' }) :
      makeResponse(200, { items: [2] }, { 'x-page': '2' }))
    const h = makeClient({ features: [{ name: 'paging' }], server: rec.server })
    const ctrl: any = {}
    await h.op({ op: 'list', path: '/widget', ctrl })
    strictEqual(ctrl.paging.page, 1)
    strictEqual(ctrl.paging.nextPage, 2)
    strictEqual(ctrl.paging.hasMore, true, 'inferred from next_page')
    await h.op({ op: 'list', path: '/widget', ctrl })
    ok(/[?&]page=2(&|$)/.test(rec.calls[1].url), 'next page sent: ' + rec.calls[1].url)
    strictEqual(ctrl.paging.hasMore, false)
  })

  // The documented `while (ctrl.paging.hasMore)` loop, one request per page.
  async function walk(reply: (n: number) => any, options?: any) {
    let calls = 0
    const rec = recordingServer(() => reply(++calls))
    const h = makeClient({ features: [{ name: 'paging', options }], server: rec.server })
    const ctrl: any = {}
    await h.op({ op: 'list', path: '/widget', ctrl })
    while (ctrl.paging.hasMore && rec.calls.length < 4) {
      await h.op({ op: 'list', path: '/widget', ctrl })
    }
    return { urls: rec.calls.map((c: any) => c.url), ctrl }
  }

  test('a body next that is not a URL is sent back as the cursor', async () => {
    const pages = ['c3', 'c6', null]
    const { urls, ctrl } = await walk((n) => makeResponse(200, { items: [n], next: pages[n - 1] }))
    deepStrictEqual(urls, [
      'http://api.test/widget',
      'http://api.test/widget?cursor=c3',
      'http://api.test/widget?cursor=c6',
    ])
    strictEqual(ctrl.paging.hasMore, false)
  })

  test('a body next URL on the SDK origin builds the next request', async () => {
    const pages = [
      'HTTP://api.test/v2/widget?cursor=c%2F3&limit=3',
      '/v2/widget?cursor=c6&limit=3',
      null,
    ]
    const { urls, ctrl } = await walk((n) => makeResponse(200, { items: [n], next: pages[n - 1] }))
    deepStrictEqual(urls, [
      'http://api.test/widget',
      'http://api.test/v2/widget?cursor=c%2F3&limit=3',
      'http://api.test/v2/widget?cursor=c6&limit=3',
    ])
    strictEqual(ctrl.paging.hasMore, false)
  })

  test('a Link rel="next" URL builds the next request', async () => {
    const links = ['<http://api.test/widget?after=b3>; rel="next"', '</widget?after=b6>; rel="next"']
    const { urls, ctrl } = await walk((n) => makeResponse(200, [n],
      null == links[n - 1] ? {} : { link: links[n - 1] }))
    deepStrictEqual(urls, [
      'http://api.test/widget',
      'http://api.test/widget?after=b3',
      'http://api.test/widget?after=b6',
    ])
    strictEqual(ctrl.paging.hasMore, false)
  })

  test('a link to another origin ends the walk and is recorded', async () => {
    const { urls, ctrl } = await walk(() => makeResponse(200, [1],
      { link: '<https://elsewhere.test/widget?after=b3>; rel="next"' }))
    deepStrictEqual(urls, ['http://api.test/widget'])
    strictEqual(ctrl.paging.hasMore, false)
    strictEqual(ctrl.paging.next, undefined)
    strictEqual(ctrl.paging.foreign, 'https://elsewhere.test/widget?after=b3')
  })

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': a link to a server the operation declares is followed there', async () => {
      const point = { servers: [{ url: 'https://files.api.test/v1' }] }
      let calls = 0
      const rec = recordingServer(() => 1 === ++calls ?
        makeResponse(200, [1], { link: '<https://files.api.test/v1/widget?after=b3>; rel="next"' }) :
        makeResponse(200, [2]))
      const h = makeClient({ features: [{ name: 'paging' }], server: rec.server, lang })
      const ctrl: any = {}
      await h.op({ op: 'list', path: '/widget', ctrl, point })
      strictEqual(ctrl.paging.foreign, undefined)
      strictEqual(ctrl.paging.hasMore, true)
      await h.op({ op: 'list', path: '/widget', ctrl, point })
      deepStrictEqual(rec.calls.map((c: any) => c.url),
        ['http://api.test/widget', 'https://files.api.test/v1/widget?after=b3'])
      strictEqual(ctrl.paging.hasMore, false)

      const other = recordingServer(() => makeResponse(200, [1],
        { link: '<https://files.api.test/v1/widget?after=b3>; rel="next"' }))
      const without = makeClient({ features: [{ name: 'paging' }], server: other.server, lang })
      const alone: any = {}
      await without.op({ op: 'list', path: '/widget', ctrl: alone })
      strictEqual(alone.paging.foreign, 'https://files.api.test/v1/widget?after=b3')
      strictEqual(alone.paging.hasMore, false)
    })

    test(lang + ': one path on two of the servers is two requests', async () => {
      const point = { servers: [{ url: 'https://files.api.test' }], args: { query: [{ name: 'page' }] } }
      const rec = recordingServer(() => makeResponse(200, [1],
        { link: '<https://files.api.test/widget?page=1>; rel="next"' }))
      const h = makeClient({ features: [{ name: 'paging' }], server: rec.server, lang })
      const ctrl: any = {}
      await h.op({ op: 'list', path: '/widget', ctrl, point })
      strictEqual(ctrl.paging.hasMore, true)
      await h.op({ op: 'list', path: '/widget', ctrl, point })
      deepStrictEqual(rec.calls.map((c: any) => c.url),
        ['http://api.test/widget?page=1', 'https://files.api.test/widget?page=1'])
      strictEqual(ctrl.paging.hasMore, false)
      strictEqual(ctrl.paging.unreachable, true)
    })

    test(lang + ': a path in a link from a declared server it followed stays on that server', async () => {
      const point = { servers: [{ url: 'https://files.api.test/v1' }] }
      const links = ['<https://files.api.test/v1/widget?after=b3>; rel="next"', '</v1/widget?after=c4>; rel="next"']
      let calls = 0
      const rec = recordingServer(() => {
        const link = links[calls++]
        return makeResponse(200, [calls], null == link ? {} : { link })
      })
      const h = makeClient({ features: [{ name: 'paging' }], server: rec.server, lang })
      const ctrl: any = {}
      await h.op({ op: 'list', path: '/widget', ctrl, point })
      await h.op({ op: 'list', path: '/widget', ctrl, point })
      strictEqual(ctrl.paging.next, 'https://files.api.test/v1/widget?after=c4')
      await h.op({ op: 'list', path: '/widget', ctrl, point })
      deepStrictEqual(rec.calls.map((c: any) => c.url), ['http://api.test/widget',
        'https://files.api.test/v1/widget?after=b3', 'https://files.api.test/v1/widget?after=c4'])
      strictEqual(ctrl.paging.hasMore, false)
    })
  }

  test('next: cursor sends a value starting with / as the cursor', async () => {
    const pages = ['/c3+x', null]
    const { urls, ctrl } = await walk((n) => makeResponse(200, { items: [n], next: pages[n - 1] }),
      { next: 'cursor' })
    deepStrictEqual(urls, ['http://api.test/widget', 'http://api.test/widget?cursor=%2Fc3%2Bx'])
    strictEqual(ctrl.paging.hasMore, false)
  })

  test('camelCase wins when both spellings are present', async () => {
    const rec = recordingServer(() =>
      makeResponse(200, { has_more: true, hasMore: false, next_cursor: 's', nextCursor: 'c' }))
    const h = makeClient({ features: [{ name: 'paging' }], server: rec.server })
    const res = await h.op({ op: 'list', path: '/widget' })
    strictEqual(res.result.paging.hasMore, false)
    strictEqual(res.result.paging.cursor, 'c')
  })

  for (const c of [...PAGING_CASES, ...PAGING_WALKS]) {
    test('follows what the config says: ' + c.name, async () => {
      const answers = c.answers || [c]
      const rec = recordingServer((n) => {
        const answer = answers[Math.min(n, answers.length) - 1]
        return makeResponse(200, answer.res, answer.headers)
      })
      const h = makeClient({ features: [{ name: 'paging', options: c.options }], server: rec.server })
      const ctrl: any = { paging: {} }
      for (let n = 1; n <= c.urls.length; n++) {
        const point = pagingPoint(c)
        await h.op({ op: 'list', path: '/w', method: point.method, point, body: c.body && { ...c.body }, ctrl })
        if (n < answers.length) { strictEqual(ctrl.paging.hasMore, true, 'more after request ' + n) }
        for (const part of n === answers.length ? Object.keys(c.paging) : []) {
          strictEqual(ctrl.paging[part] ?? null, c.paging[part], part)
        }
      }
      deepStrictEqual(rec.calls.map((call: any) => call.url), c.urls.map((url: string) => 'http://api.test' + url))
      if (c.bodies) {
        deepStrictEqual(rec.calls.map((call: any) => JSON.parse(call.fetchdef.body)), c.bodies)
      }
    })
  }

  test('inactive feature leaves the request and ctrl untouched', async () => {
    const rec = recordingServer(() => makeResponse(200, { items: [], has_more: true }))
    const h = makeClient({
      features: [{ name: 'paging', options: { active: false } }],
      server: rec.server,
    })
    const ctrl: any = {}
    const res = await h.op({ op: 'list', path: '/widget', ctrl })
    ok(!/[?&]page=/.test(rec.calls[0].url), 'no page param: ' + rec.calls[0].url)
    strictEqual(res.result.paging, undefined)
    deepStrictEqual(ctrl, {})
    strictEqual(h.client._paging, undefined)
  })
})


describe('feature:streaming', () => {

  test('exposes a result stream() async-iterator over list items', async () => {
    const clock = makeClock()
    const rec = recordingServer((_n) => makeResponse(200, ['a', 'b', 'c']))
    const h = makeClient({
      features: [{ name: 'streaming', options: { chunkDelay: 5, sleep: clock.sleep } }],
      server: rec.server,
    })
    const res = await h.op({ op: 'list', path: '/widget' })
    strictEqual(res.result.streaming, true)
    const seen: any[] = []
    for await (const item of res.result.stream()) {
      seen.push(item)
    }
    deepStrictEqual(seen, ['a', 'b', 'c'])
    strictEqual(clock.time, 15, 'three chunk delays of 5ms')
  })

  test('a result carrying an error gets no stream, so the failure is raised', async () => {
    const cut: any = new TypeError('terminated')
    const rec = recordingServer(() => ({ ...makeResponse(200, []), err: cut }))
    const h = makeClient({ features: [{ name: 'streaming' }], server: rec.server })
    const res = await h.op({ op: 'list', path: '/widget' })
    strictEqual(res.ok, false)
    strictEqual(res.result.stream, undefined)
    strictEqual(res.result.streaming, undefined)
    strictEqual(h.client._streaming, undefined)
  })

  test('an empty list still streams, yielding nothing', async () => {
    const rec = recordingServer(() => makeResponse(200, []))
    const h = makeClient({ features: [{ name: 'streaming' }], server: rec.server })
    const res = await h.op({ op: 'list', path: '/widget' })
    const seen: any[] = []
    for await (const item of res.result.stream()) { seen.push(item) }
    deepStrictEqual(seen, [])
    strictEqual(h.client._streaming.opened, 1)
  })
})


describe('feature:proxy', () => {

  test('routes requests through the configured proxy', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'proxy', options: { url: 'http://proxy.internal:8080' } }],
      server: rec.server,
    })
    await h.op({ op: 'load' })
    strictEqual(rec.calls[0].fetchdef.proxy, 'http://proxy.internal:8080')
    strictEqual(h.client._proxy.routed, 1)
  })

  test('bypasses hosts in noProxy', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{ name: 'proxy', options: { url: 'http://proxy:8080', noProxy: ['api.test'] } }],
      server: rec.server,
      base: 'http://api.test',
    })
    await h.op({ op: 'load' })
    strictEqual(rec.calls[0].fetchdef.proxy, undefined, 'bypassed for noProxy host')
  })
})


describe('feature:test-envelope', () => {

  test('every target rebuilds a multi-segment response envelope', () => {
    // A GraphQL op unwraps `body.data.<field>`, so a mock that wraps only one
    // level answers with a payload the response transform cannot reach, and
    // offline test mode is unusable for the whole SDK.
    const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')
    const sites: [string, string, string][] = [
      ['c', 'feature/test.c', String.raw`'.' != inner[start - 1]`],
      ['clojure', 'src/sdk/features.clj', String.raw`(str/split (second m) #"\." -1)`],
      ['cpp', 'feature/test.hpp', String.raw`inner.find('.', at)`],
      ['csharp', 'feature/TestFeature.cs', String.raw`inner.Split('.')`],
      ['elixir', 'lib/projectname/feature/test.ex', String.raw`String.split(".")`],
      ['go', 'feature/test_feature.go', String.raw`strings.Split(m[1], ".")`],
      ['java', 'feature/TestFeature.java', String.raw`inner.split("\\.", -1)`],
      ['js', 'src/feature/test/TestFeature.js', String.raw`m[1].split('.')`],
      ['kotlin', 'feature/TestFeature.kt', String.raw`inner.split(".").reversed()`],
      ['lua', 'feature/test_feature.lua', String.raw`string.gmatch(path, "[^.]+")`],
      ['ocaml', 'sdk_features.ml', String.raw`String.split_on_char '.' inner`],
      ['perl', 'feature/test_feature.pm', String.raw`split /\./, $1, -1`],
      ['php', 'feature/TestFeature.php', String.raw`array_reverse(explode('.', $m[1]))`],
      ['py', 'pkg/feature/test_feature.py', String.raw`reversed(m.group(1).split("."))`],
      ['rb', 'feature/test_feature.rb', String.raw`m[1].split('.', -1)`],
      ['rust', 'feature/test.rs', String.raw`inner.split('.').rev()`],
      ['scala', 'feature/TestFeature.scala', String.raw`inner.split("\\.", -1).reverse`],
      ['swift', 'Sources/ProjectNameSDK/feature/TestFeature.swift',
        String.raw`inner.split(separator: ".", omittingEmptySubsequences: false)`],
      ['ts', 'src/feature/test/TestFeature.ts', String.raw`m[1].split('.')`],
      ['zig', 'feature/test.zig', String.raw`lastIndexOfScalar(u8, inner[0..end], '.')`],
    ]

    for (const [target, rel, form] of sites) {
      const file = Path.join(TM, target, rel)
      ok(Fs.existsSync(file), target + ': ' + rel + ' is gone — repoint this guard')
      ok(Fs.readFileSync(file, 'utf8').includes(form),
        target + ' no longer splits the envelope path on "." (' + rel + ')')
    }

    const NON_SDK = ['go-cli', 'go-mcp', 'py-data']
    const shipped = Fs.readdirSync(TM)
      .filter((n) => Fs.statSync(Path.join(TM, n)).isDirectory())
      .filter((n) => !NON_SDK.includes(n))
      .sort()
    deepStrictEqual(sites.map(([t]) => t).sort(), shipped,
      'every SDK target synthesises the envelope: add the new one to this guard')
  })

  test('every target wraps each listed record under the key its transform reads', () => {
    // A list read by ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] expects
    // items of the form {<key>: record}; bare records give it nothing to read.
    const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')
    const sites: [string, string, string][] = [
      ['c', 'feature/test.c', String.raw`cmap(1, key, items->items[i])`],
      ['clojure', 'src/sdk/features.clj', String.raw`(map (fn [item] (vs/jm ikey item)) data)`],
      ['cpp', 'feature/test.hpp', String.raw`map_put(wrapped, key, item)`],
      ['csharp', 'feature/TestFeature.cs', String.raw`new Dictionary<string, object?> { [key] = item }`],
      ['elixir', 'lib/projectname/feature/test.ex', String.raw`S.jm([key, item])`],
      ['go', 'feature/test_feature.go', String.raw`map[string]any{key: item}`],
      ['java', 'feature/TestFeature.java', String.raw`wrapped.put(key, item)`],
      ['js', 'src/feature/test/TestFeature.js', String.raw`data.map((item) => ({ [itemkey]: item }))`],
      ['kotlin', 'feature/TestFeature.kt', String.raw`linkedMapOf<String, Any?>(key to it)`],
      ['lua', 'feature/test_feature.lua', String.raw`out[i] = { [key] = item }`],
      ['ocaml', 'sdk_features.ml', String.raw`jo [(key, item)]`],
      ['perl', 'feature/test_feature.pm', String.raw`map { +{ $key => $_ } } @$data`],
      ['php', 'feature/TestFeature.php', String.raw`fn($item) => [$key => $item]`],
      ['py', 'pkg/feature/test_feature.py', String.raw`[{key: item} for item in data]`],
      ['rb', 'feature/test_feature.rb', String.raw`data.map { |item| { key => item } }`],
      ['rust', 'feature/test.rs', String.raw`jo(vec![(key.as_str(), item.clone())])`],
      ['scala', 'feature/TestFeature.scala', String.raw`wrapped.put(key, item)`],
      ['swift', 'Sources/ProjectNameSDK/feature/TestFeature.swift', String.raw`wrapped.entries[key] = item`],
      ['ts', 'src/feature/test/TestFeature.ts', String.raw`data.map((item: any) => ({ [itemkey]: item }))`],
      ['zig', 'feature/test.zig', String.raw`h.jo(&.{.{ key, item }})`],
    ]

    for (const [target, rel, form] of sites) {
      const file = Path.join(TM, target, rel)
      ok(Fs.existsSync(file), target + ': ' + rel + ' is gone — repoint this guard')
      ok(Fs.readFileSync(file, 'utf8').includes(form),
        target + ' no longer wraps each listed record under its key (' + rel + ')')
    }

    const NON_SDK = ['go-cli', 'go-mcp', 'py-data']
    const shipped = Fs.readdirSync(TM)
      .filter((n) => Fs.statSync(Path.join(TM, n)).isDirectory())
      .filter((n) => !NON_SDK.includes(n))
      .sort()
    deepStrictEqual(sites.map(([t]) => t).sort(), shipped,
      'every SDK target wraps listed records: add the new one to this guard')
  })

})


describe('feature:test-mintid', () => {

  const SAMPLES = 2000

  test('a minted id is sixteen lowercase hex digits, always', () => {
    const { mintId } = loadFeatureModule('test')
    for (let i = 0; i < SAMPLES; i++) {
      const id = mintId()
      ok(/^[0-9a-f]{16}$/.test(id),
        'minted id is not sixteen lowercase hex digits: ' + JSON.stringify(id))
    }
  })

  // The character class alone does not separate the forms; `padEnd` yields it
  // too. Under `%04x` every position is uniform, so a trailing '0' is rare,
  // where end-padding makes it the common case.
  test('a minted id is not zero-padded at the end', () => {
    const { mintId } = loadFeatureModule('test')

    let trailingZero = 0
    for (let i = 0; i < SAMPLES; i++) {
      if ('0' === mintId()[15]) trailingZero++
    }

    const rate = trailingZero / SAMPLES
    ok(rate < 0.25,
      'the final character is "0" in ' + (100 * rate).toFixed(1) + '% of ' +
      'minted ids, where a uniform draw gives about 6%. The id is being ' +
      'padded at the END rather than per group, so its digits do not line up ' +
      'with the %04x%04x%04x%04x the other targets emit.')
  })

  test('every target mints the id in the same form', () => {
    // One id form across the fleet, each target expressing it in its own syntax.
    const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')
    const HEX4X4 = /%04x%04x%04x%04x/
    const PADSTART = /0x10000[\s\S]{0,80}padStart\(4, '0'\)/
    const sites: [string, string, RegExp][] = [
      ['c', 'feature/test.c', HEX4X4],
      ['clojure', 'src/sdk/features.clj', HEX4X4],
      ['cpp', 'feature/test.hpp', HEX4X4],
      ['csharp', 'feature/TestFeature.cs', /\{0:x4\}\{1:x4\}\{2:x4\}\{3:x4\}/],
      ['elixir', 'lib/projectname/feature/test.ex',
        /strong_rand_bytes\(8\)[\s\S]{0,40}encode16\(case: :lower\)/],
      ['go', 'feature/test_feature.go', HEX4X4],
      ['java', 'feature/TestFeature.java', HEX4X4],
      ['js', 'src/feature/test/TestFeature.js', PADSTART],
      ['kotlin', 'feature/TestFeature.kt', HEX4X4],
      ['lua', 'feature/test_feature.lua', HEX4X4],
      ['ocaml', 'sdk_helpers.ml',
        /random_hex4 \(\) = Printf\.sprintf "%04x"[\s\S]{0,120}(random_hex4 \(\)\s*\^?\s*){4}/],
      ['perl', 'feature/test_feature.pm', HEX4X4],
      ['php', 'feature/TestFeature.php', HEX4X4],
      ['py', 'pkg/feature/test_feature.py', HEX4X4],
      ['rb', 'feature/test_feature.rb', HEX4X4],
      ['rust', 'feature/test.rs', /\{:04x\}\{:04x\}\{:04x\}\{:04x\}/],
      ['scala', 'feature/TestFeature.scala', HEX4X4],
      ['swift', 'Sources/ProjectNameSDK/feature/TestFeature.swift', HEX4X4],
      ['ts', 'src/feature/test/TestFeature.ts', PADSTART],
      ['zig', 'feature/test.zig', /\{x:0>4\}\{x:0>4\}\{x:0>4\}\{x:0>4\}/],
    ]

    for (const [target, rel, form] of sites) {
      const file = Path.join(TM, target, rel)
      // A moved file fails here rather than quietly dropping that target.
      ok(Fs.existsSync(file), target + ': ' + rel + ' is gone — repoint this guard')
      ok(form.test(Fs.readFileSync(file, 'utf8')),
        target + ' no longer mints sixteen lowercase hex digits (' + rel + ')')
    }

    const NON_SDK = ['go-cli', 'go-mcp', 'py-data']
    const shipped = Fs.readdirSync(TM)
      .filter((n) => Fs.statSync(Path.join(TM, n)).isDirectory())
      .filter((n) => !NON_SDK.includes(n))
      .sort()
    deepStrictEqual(sites.map(([t]) => t).sort(), shipped,
      'every SDK target mints a create id: add the new one to this guard')
  })

})


describe('feature:test-netsim', () => {

  // Exercises the real TestFeature.makeNetsim source (the `net` simulation
  // that ships into every generated SDK's offline test transport).
  const errCtx = { error: (c: string, m: string) => { const e: any = new Error(m); e.code = c; return e } }

  test('offline simulation returns a connection error', async () => {
    const inst: any = new (loadFeature('test'))()
    const f = inst.makeNetsim({ offline: true }, async () => makeResponse(200, {}))
    const r = await f(errCtx, 'http://x', {})
    strictEqual(r.code, 'netsim_offline')
  })

  test('failTimes budget then success', async () => {
    const inst: any = new (loadFeature('test'))()
    const f = inst.makeNetsim({ failTimes: 1, failStatus: 503 },
      async () => makeResponse(200, { ok: true }))
    strictEqual((await f(errCtx, 'u', {})).status, 503)
    strictEqual((await f(errCtx, 'u', {})).status, 200)
  })

  test('errorTimes throws a connection error', async () => {
    const inst: any = new (loadFeature('test'))()
    const f = inst.makeNetsim({ errorTimes: 1 }, async () => makeResponse(200, {}))
    strictEqual((await f(errCtx, 'u', {})).code, 'netsim_conn')
  })

  test('an abort during the simulated latency ends the request', async () => {
    const inst: any = new (loadFeature('test'))()
    let called = 0
    const f = inst.makeNetsim({ latency: 2000 }, async () => {
      called++
      return makeResponse(200, {})
    })
    const ac = new AbortController()
    setTimeout(() => ac.abort(), 20)
    const start = Date.now()
    await rejects(f(errCtx, 'u', { signal: ac.signal }), (err: any) => err === ac.signal.reason)
    ok(Date.now() - start < 1000, 'the latency ended at the abort')
    strictEqual(called, 0)
  })

  test('latency delays via the injectable sleep', async () => {
    const inst: any = new (loadFeature('test'))()
    let slept = 0
    const f = inst.makeNetsim({ latency: 120, sleep: (ms: number) => { slept += ms } },
      async () => makeResponse(200, { ok: true }))
    const r = await f(errCtx, 'u', {})
    strictEqual(slept, 120)
    strictEqual(r.status, 200)
  })
})


describe('feature:test-seed', () => {

  // GET /active/?permanent= : the point has no path param, and its only
  // argument is optional, so the seed key is the id and nothing else.
  test('a record seeded for a route keyed by no required argument comes back as seeded', () => {
    const inst: any = new (loadFeature('test'))()
    const client: any = {}
    const entity = { active: { k1: { content: 'x' } } }
    const config = {
      entity: {
        active: {
          op: { load: { points: [{ parts: ['active'], args: { query: [{ name: 'permanent' }] } }] } },
        },
      },
    }

    inst.init({ client, config, utility: { struct } }, { entity })

    deepStrictEqual(entity.active.k1, { content: 'x', id: 'k1' })
  })

})


// The test feature's byte store, at the mock transport itself: a slot per
// entity, record and slot name, answered with ranges and validators.
describe('feature:test-bytes', () => {

  const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')

  const FILE_POINT = {
    parts: ['doc', '{id}', 'file'], select: { $action: 'file', exist: ['id'] },
    args: { params: [{ name: 'id', reqd: true }] }, alias: {},
  }
  const CONFIG = {
    entity: {
      doc: {
        op: {
          load: { points: [{ parts: ['doc', '{id}'], args: { params: [{ name: 'id', reqd: true }] } },
            { ...FILE_POINT, response: { kind: 'raw', media: 'text/plain', binary: true } }] },
          update: { points: [{ ...FILE_POINT, body: { kind: 'raw', media: 'text/plain', binary: true } }] },
          create: { points: [{ parts: ['doc'], args: {}, alias: {},
            body: { kind: 'multipart', media: 'multipart/form-data',
              fields: [{ name: 'file', binary: true }, { name: 'title' }] } }] },
        },
      },
    },
  }

  const LOADERS: Record<string, () => any> = {
    ts: () => loadFeature('test'),
    js: () => require(Path.join(TM, 'js', 'src', 'feature', 'test', 'TestFeature.js')).TestFeature,
  }

  const param = sandboxLoad(Path.join(UTILITY_DIR, 'ParamUtility.ts'), { '../types': {} }).param

  function mock(lang: string, seeds: any) {
    const inst: any = new (LOADERS[lang]())()
    const utility: any = { struct: vstruct, param }
    inst.init({ client: {}, config: CONFIG, utility }, seeds)
    return { inst, fetcher: utility.fetcher }
  }

  function call(fetcher: any, opname: string, point: any, headers: any = {}, body?: any, explain?: any) {
    const ctx: any = {
      op: { name: opname, entity: 'doc', alias: {} }, entity: { name: 'doc' }, config: CONFIG,
      point, utility: { struct: vstruct, param }, reqmatch: { id: 'd1', $action: 'file' },
      reqdata: { $action: 'file' }, match: {}, data: {}, ctrl: { explain },
    }
    return fetcher(ctx, 'doc/d1/file', { method: 'GET', headers, body })
  }

  async function bodyOf(res: any): Promise<string> {
    if (null == res.body) return ''
    const chunks: Buffer[] = []
    for await (const chunk of res.body) chunks.push(Buffer.from(chunk))
    return Buffer.concat(chunks).toString('latin1')
  }

  const read = CONFIG.entity.doc.op.load.points[1]
  const write = CONFIG.entity.doc.op.update.points[0]
  const SEED = { entity: { doc: { d1: { title: 't' } } },
    binary: { doc: { d1: { file: { data: '0123456789', type: 'text/plain' } } } } }

  for (const lang of Object.keys(LOADERS)) {
    test(lang + ': a read answers the bytes with their validators', async () => {
      const { fetcher } = mock(lang, structuredClone(SEED))
      const res = await call(fetcher, 'load', read)
      strictEqual(res.status, 200)
      strictEqual(await bodyOf(res), '0123456789')
      strictEqual(res.headers.get('content-type'), 'text/plain')
      strictEqual(res.headers.get('content-length'), '10')
      strictEqual(res.headers.get('accept-ranges'), 'bytes')
      ok(/^"[0-9a-f]{32}"$/.test(res.headers.get('etag')))
      strictEqual(res.headers.get('repr-digest'), 'sha-256=:' +
        require('node:crypto').createHash('sha256').update('0123456789').digest('base64') + ':')
    })

    test(lang + ': one range answers 206, and an unsatisfiable one 416', async () => {
      const { fetcher } = mock(lang, structuredClone(SEED))
      const cases: [string, number, string, string][] = [
        ['bytes=2-4', 206, '234', 'bytes 2-4/10'],
        ['bytes=7-', 206, '789', 'bytes 7-9/10'],
        ['bytes=-3', 206, '789', 'bytes 7-9/10'],
        ['bytes=8-20', 206, '89', 'bytes 8-9/10'],
        ['bytes=-20', 206, '0123456789', 'bytes 0-9/10'],
        ['bytes=10-', 416, '', 'bytes */10'],
        ['bytes=-0', 416, '', 'bytes */10'],
        ['bytes=4-2', 200, '0123456789', ''],
        ['bytes=0-1,4-5', 200, '0123456789', ''],
      ]
      for (const [range, status, body, crange] of cases) {
        const res = await call(fetcher, 'load', read, { Range: range })
        strictEqual(res.status, status, range)
        strictEqual(await bodyOf(res), body, range)
        strictEqual(res.headers.get('content-range') ?? '', crange, range)
        if (206 === status) strictEqual(res.headers.get('content-length'), String(body.length))
      }
    })

    test(lang + ': If-None-Match answers 304, If-Match 412, a stale If-Range the whole', async () => {
      const { fetcher } = mock(lang, structuredClone(SEED))
      const etag = (await call(fetcher, 'load', read)).headers.get('etag')
      strictEqual((await call(fetcher, 'load', read, { 'if-none-match': etag })).status, 304)
      strictEqual((await call(fetcher, 'load', read, { 'if-none-match': '"other", W/' + etag })).status, 304)
      strictEqual((await call(fetcher, 'load', read, { 'if-none-match': '"other"' })).status, 200)
      strictEqual((await call(fetcher, 'load', read, { 'if-match': '"other"' })).status, 412)
      strictEqual((await call(fetcher, 'load', read, { 'if-match': etag })).status, 200)
      strictEqual((await call(fetcher, 'load', read, { 'if-match': 'W/' + etag })).status, 412)
      const stale = await call(fetcher, 'load', read, { range: 'bytes=0-0', 'if-range': '"other"' })
      strictEqual(stale.status, 200)
      strictEqual((await call(fetcher, 'load', read, { range: 'bytes=0-0', 'if-range': etag })).status, 206)
    })

    test(lang + ': a write stores the bytes, honours its conditions and a digest', async () => {
      const { inst, fetcher } = mock(lang, structuredClone(SEED))
      const before = (await call(fetcher, 'load', read)).headers.get('etag')

      strictEqual((await call(fetcher, 'update', write, { 'if-match': '"other"' }, 'x')).status, 412)
      strictEqual((await call(fetcher, 'update', write, { 'if-none-match': '*' }, 'x')).status, 412)
      strictEqual((await call(fetcher, 'update', write,
        { 'repr-digest': 'sha-256=:AAAA:' }, 'x')).status, 400)

      const put = await call(fetcher, 'update', write,
        { 'content-type': 'image/png', 'if-match': before }, new Uint8Array([0, 255, 1]))
      strictEqual(put.status, 200)
      deepStrictEqual(await put.json(), { title: 't', id: 'd1' })
      const res = await call(fetcher, 'load', read)
      strictEqual(await bodyOf(res), '\u0000ÿ\u0001')
      strictEqual(res.headers.get('content-type'), 'image/png')
      ok(before !== res.headers.get('etag'), 'the etag did not follow the content')

      const sum = require('node:crypto').createHash('sha256').update('abc').digest('base64')
      strictEqual((await call(fetcher, 'update', write,
        { 'repr-digest': 'sha-256=:' + sum + ':' },
        new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode('abc')); c.close() } })))
        .status, 200)
      strictEqual(await bodyOf(await call(fetcher, 'load', read)), 'abc')
      deepStrictEqual(Object.keys(inst.slots().doc.d1.file).sort(), ['etag', 'size', 'type'])
    })

    test(lang + ': a slot never written, or of a missing record, answers 404', async () => {
      const { fetcher } = mock(lang, { entity: { doc: { d1: {} } } })
      strictEqual((await call(fetcher, 'load', read)).status, 404)
      strictEqual((await call(fetcher, 'load', read, { 'if-match': '*' })).status, 404)
      const { fetcher: none } = mock(lang, { entity: { doc: {} } })
      strictEqual((await call(none, 'update', write, {}, 'x')).status, 404)
    })

    test(lang + ': bytes never enter a record, the explain output or the debug view', async () => {
      const { inst, fetcher } = mock(lang, structuredClone(SEED))
      const explain: any = {}
      await bodyOf(await call(fetcher, 'load', read, {}, undefined, explain))
      deepStrictEqual(explain.test.slot, inst.slots().doc.d1.file)
      strictEqual(explain.test.slot.size, 10)
      const leaked = JSON.stringify({ explain, slots: inst.slots(), seeds: inst._options.entity })
      ok(!leaked.includes('0123456789'), leaked)
    })

    test(lang + ': a multipart create fills the slot of its binary field', async () => {
      const { fetcher } = mock(lang, { entity: { doc: {} } })
      const body = '--B\r\nContent-Disposition: form-data; name="file"; filename="a.bin"\r\n' +
        'Content-Type: image/png\r\n\r\n\u0000PART\r\n--B\r\nContent-Disposition: form-data; ' +
        'name="title"\r\n\r\nT\r\n--B--\r\n'
      const ctx: any = {
        op: { name: 'create', entity: 'doc', alias: {} }, entity: { name: 'doc' }, config: CONFIG,
        point: CONFIG.entity.doc.op.create.points[0], utility: { struct: vstruct, param },
        reqmatch: {}, reqdata: { title: 'T', id: 'd9' }, match: {}, data: {}, ctrl: {},
      }
      const made = await fetcher(ctx, 'doc', { method: 'POST', body: Buffer.from(body, 'latin1'),
        headers: { 'content-type': 'multipart/form-data; boundary=B' } })
      deepStrictEqual(await made.json(), { title: 'T', id: 'd9' })
      const res = await fetcher({ ...ctx, op: { name: 'load', entity: 'doc', alias: {} }, point: read,
        reqmatch: { id: 'd9', $action: 'file' } }, 'doc/d9/file', { headers: {} })
      strictEqual(await bodyOf(res), '\u0000PART')
      strictEqual(res.headers.get('content-type'), 'image/png')
    })
  }
})


// What retry, metrics, audit and validate learn about a file transfer, in the
// ts and js templates alike.
describe('feature:file-transfer', () => {

  const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')
  const LANGS = ['ts', 'js']
  const OPEN = '`$OPEN`'

  function featureClass(lang: string, name: string): any {
    const cls = name.charAt(0).toUpperCase() + name.slice(1) + 'Feature'
    return 'ts' === lang ? loadFeature(name) :
      require(Path.join(TM, 'js', 'src', 'feature', name, cls + '.js'))[cls]
  }

  function binaryUtility(lang: string): any {
    return 'ts' === lang ? sandboxLoad(Path.join(UTILITY_DIR, 'BinaryUtility.ts'), { '../types': {} }) :
      require(Path.join(TM, 'js', 'src', 'utility', 'BinaryUtility.js'))
  }

  function bareCtx(extra: any = {}): any {
    return {
      client: {}, options: { feature: {} }, ctrl: {},
      utility: { struct: vstruct, clean: (_ctx: any, v: any) => JSON.parse(JSON.stringify(v)) },
      error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
      ...extra,
    }
  }

  // A retry wrapped round a scripted transport.
  function retrying(lang: string, reply: (n: number, def: any) => any, options: any = {}) {
    const calls: any[] = []
    const ctx = bareCtx()
    ctx.utility.fetcher = async (_ctx: any, _url: string, def: any) => {
      calls.push(def)
      return reply(calls.length, def)
    }
    new (featureClass(lang, 'retry'))().init(ctx, { active: true, minDelay: 0, jitter: false, ...options })
    return { ctx, calls, fetch: (def: any) => ctx.utility.fetcher(ctx, 'http://api.test/x', def) }
  }

  function stream(text: string) {
    return new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(text)); c.close() } })
  }

  async function text(body: any): Promise<string> {
    let out = ''
    for await (const chunk of body) out += Buffer.from(chunk).toString()
    return out
  }

  for (const lang of LANGS) {
    test(lang + ': retry sends a stream body again only from its reopen', async () => {
      const bodies: string[] = []
      let opened = 0
      const r = retrying(lang, async (n, def) => {
        bodies.push(await text(def.body))
        return makeResponse(n < 3 ? 503 : 200, {})
      })
      const res = await r.fetch({ method: 'PUT', headers: {}, body: stream('B'),
        reopen: () => { opened++; return stream('B') } })
      strictEqual(res.status, 200)
      strictEqual(opened, 2)
      deepStrictEqual(bodies, ['B', 'B', 'B'])
      ok(r.calls[0].body !== r.calls[1].body, 'the same stream was sent twice')
    })

    test(lang + ': without a reopen the first failure is final: the source is spent', async () => {
      const r = retrying(lang, () => makeResponse(503, {}))
      const res = await r.fetch({ method: 'PUT', headers: {}, body: stream('B') })
      strictEqual(r.calls.length, 1)
      strictEqual(res.code, 'binary_source_spent')
      ok(/status 503/.test(res.message) && /cannot be sent again/.test(res.message), res.message)
      strictEqual(res.cause.status, 503)
    })

    test(lang + ': a stream body is retried only on a method that may be repeated', async () => {
      const post = retrying(lang, () => makeResponse(503, {}))
      const res = await post.fetch({ method: 'POST', headers: {}, body: stream('B'),
        reopen: () => stream('B') })
      strictEqual(post.calls.length, 1)
      strictEqual(res.status, 503)

      const keyed = retrying(lang, (n) => makeResponse(n < 2 ? 503 : 200, {}))
      strictEqual((await keyed.fetch({ method: 'POST', headers: { 'Idempotency-Key': 'k1' },
        body: stream('B'), reopen: () => stream('B') })).status, 200)
      strictEqual(keyed.calls.length, 2)

      const bytes = retrying(lang, (n) => makeResponse(n < 3 ? 503 : 200, {}))
      strictEqual((await bytes.fetch({ method: 'POST', headers: {}, body: new Uint8Array([1]) }))
        .status, 200)
      strictEqual(bytes.calls.length, 3)
    })

    test(lang + ': retry never re-requests a download that failed inside its body', async () => {
      const r = retrying(lang, () => ({
        ...makeResponse(200, {}),
        body: new ReadableStream({
          start(c) { c.enqueue(new TextEncoder().encode('half')); c.error(new Error('cut')) },
        }),
      }))
      const res = await r.fetch({ method: 'GET', headers: {}, transfer: { slot: 'a', direction: 'read' } })
      strictEqual(res.status, 200)
      await rejects(text(res.body), /cut/)
      strictEqual(r.calls.length, 1)
    })

    test(lang + ': metrics and audit count the bytes a transfer moved, and only that', () => {
      const ctx = bareCtx()
      const metrics: any = new (featureClass(lang, 'metrics'))()
      const audit: any = new (featureClass(lang, 'audit'))()
      metrics.init(ctx, { active: true })
      audit.init(ctx, { active: true })
      const op = (opname: string, ctrl: any, spec: any = {}) => {
        const octx = bareCtx({
          op: { name: opname, entity: 'episode', input: 'load' === opname ? 'match' : 'data' },
          ctrl, spec, result: { ok: true, status: 200 }, id: 'c' + opname,
          ...(null == ctrl.transfer ? {} : { reqmatch: { $action: 'audio' }, reqdata: { $action: 'audio' } }),
        })
        metrics.PrePoint(octx)
        metrics.PreDone(octx)
        audit.PreDone(octx)
      }
      op('load', { transfer: { slot: 'audio', direction: 'read', count: 5 } })
      op('load', { transfer: { slot: 'audio', direction: 'read', bytes: new Uint8Array([9, 9, 9]) } })
      op('update', { transfer: { slot: 'audio', direction: 'write' } }, { body: new Uint8Array(4) })
      op('list', {})
      const m = ctx.client._metrics
      deepStrictEqual(m.total.bytes, { read: 8, written: 4 })
      deepStrictEqual(m.ops['episode.load:audio'].bytes, { read: 8, written: 0 })
      strictEqual(m.ops['episode.list'].bytes, undefined)
      const recs = ctx.client._audit.records
      deepStrictEqual(recs.map((r: any) => [r.op, r.slot, r.bytes]),
        [['load', 'audio', 5], ['load', 'audio', 3], ['update', 'audio', 4], ['list', undefined, undefined]])
      ok(!('slot' in recs[3]) && !('bytes' in recs[3]))
      ok(!JSON.stringify({ m, recs }).includes('9,9,9'))
    })

    test(lang + ': a streamed transfer is recorded as handed over, with no byte count', () => {
      const ctx = bareCtx()
      const metrics: any = new (featureClass(lang, 'metrics'))()
      const audit: any = new (featureClass(lang, 'audit'))()
      metrics.init(ctx, { active: true })
      audit.init(ctx, { active: true })
      const op = (transfer: any) => {
        const octx = bareCtx({
          op: { name: 'load', entity: 'episode', input: 'match' },
          ctrl: { transfer }, spec: {}, result: { ok: true, status: 200 }, id: 'c' + transfer.count,
          reqmatch: { $action: 'audio' },
        })
        metrics.PrePoint(octx)
        metrics.PreDone(octx)
        audit.PreDone(octx)
      }
      op({ slot: 'audio', direction: 'read', count: 0, streamed: true })
      const m = ctx.client._metrics
      strictEqual(m.total.bytes, undefined)
      strictEqual(m.ops['episode.load:audio'].bytes, undefined)
      const recs = ctx.client._audit.records
      strictEqual(recs[0].slot, 'audio')
      strictEqual(recs[0].streamed, true)
      ok(!('bytes' in recs[0]))
      op({ slot: 'audio', direction: 'read', count: 6 })
      deepStrictEqual(m.total.bytes, { read: 6, written: 0 })
      strictEqual(recs[1].bytes, 6)
      ok(!('streamed' in recs[1]))
    })

    test(lang + ': validate checks a lifted binary field as file content', () => {
      const ENTITYSPEC = { episode: { op: { create: {
        [OPEN]: true, title: '`$STRING`', audio: '`$STRING`',
      } } } }
      let Validate: any
      const B = binaryUtility(lang)
      if ('ts' === lang) {
        Validate = sandboxLoad(Path.join(TM, 'ts', 'src', 'feature', 'validate', 'ValidateFeature.ts'), {
          '../base/BaseFeature': { BaseFeature: loadBase() },
          '../../types': {}, '../../ProjectNameSDK': {}, '../../Schema': { OPTSPEC: {}, ENTITYSPEC },
          '../../utility/BinaryUtility': B,
        }).ValidateFeature
      }
      else {
        // The generated Schema module exists only in an SDK: resolved here to a stand-in.
        const Module: any = require('node:module')
        const schema = Path.join(TM, 'js', 'src', 'Schema.js')
        const vfile = require.resolve(Path.join(TM, 'js', 'src', 'feature', 'validate', 'ValidateFeature.js'))
        const resolve = Module._resolveFilename
        Module._resolveFilename = function (req: string, parent: any, ...rest: any[]) {
          return '../../Schema' === req ? schema : resolve.call(this, req, parent, ...rest)
        }
        require.cache[schema] = { id: schema, filename: schema, loaded: true, exports: { ENTITYSPEC } } as any
        delete require.cache[vfile]
        try { Validate = require(vfile).ValidateFeature }
        finally {
          Module._resolveFilename = resolve
          delete require.cache[schema]
          delete require.cache[vfile]
        }
      }
      const seen: any[] = []
      const run = (sources: any, options: any = {}, reqdata: any = { title: 't' }) => {
        const v: any = new Validate()
        v.init({ client: {} }, { active: true, onInvalid: (x: any) => seen.push(x), ...options })
        const ctx: any = bareCtx({
          op: { name: 'create', entity: 'episode' }, entity: { name: 'episode' }, out: {},
          data: {}, reqdata, sources,
        })
        return v.PreSpec(ctx)
      }
      const src = B.binary.bytes('RIFF-CONTENT', { type: 'audio/wav' })
      strictEqual(run({ audio: src }), undefined)
      strictEqual(run({ audio: src }, { strict: true }), undefined)
      strictEqual(run({ audio: [src, new Uint8Array(2), 'text'] }), undefined)
      const bad = run({ audio: 7 })
      strictEqual(bad.code, 'validate_failed')
      ok(/audio to be file content/.test(bad.message), bad.message)
      ok(/audio/.test(run({}).message), 'a required binary field may be left out')
      ok(!JSON.stringify(seen).includes('RIFF-CONTENT'))

      for (const mode of ['throw', 'report']) {
        for (const [title, count] of [['t', 1], [5, 2]]) {
          seen.length = 0
          const out = run({ audio: 7 }, { mode }, { title })
          strictEqual(out?.code, 'throw' === mode ? 'validate_failed' : undefined)
          deepStrictEqual(seen.map((r) => r.errs.length), [count], mode)
          ok(/audio to be file content/.test(seen[0].errs[0]), seen[0].errs[0])
        }
      }

      // A source anywhere else never reaches validate: the lift refuses it.
      const refused = B.liftSources({
        point: { body: { kind: 'multipart', fields: [{ name: 'audio', binary: true }, { name: 'title' }] } },
        reqdata: { title: src }, reqmatch: {},
        error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
      })
      strictEqual(refused.code, 'binary_source_refused')
    })
  }
})


// Where the binary feature and what the other features learn about files
// meet: the options the transport reads, the mock's records.
describe('feature:file-transfer-joins', () => {

  const SDK = Path.join(__dirname, '..', 'project', '.sdk')
  const TM = Path.join(SDK, 'tm')
  const DOCS = Path.join(__dirname, '..', '..', 'docs', 'reference', 'features.md')

  test('the binary feature declares the transfer options the transport reads, at its defaults', () => {
    const model = Fs.readFileSync(Path.join(SDK, 'model', 'feature', 'binary.aontu'), 'utf8')
    const options = model.slice(model.indexOf('options:'), model.indexOf('plugin:'))
    for (const lang of ['ts', 'js']) {
      const mod = 'ts' === lang ?
        sandboxLoad(Path.join(UTILITY_DIR, 'TransferUtility.ts'), {}) :
        require(Path.join(TM, 'js', 'src', 'utility', 'TransferUtility.js'))
      ok(new RegExp('\\n\\s*connect: \\*' + mod.TRANSFER_CONNECT + ' \\| number\\n').test(options),
        lang + ': connect is not declared at ' + mod.TRANSFER_CONNECT)
      ok(new RegExp('\\n\\s*idle: \\*' + mod.TRANSFER_IDLE + ' \\| number\\n').test(options),
        lang + ': idle is not declared at ' + mod.TRANSFER_IDLE)
    }
    ok(/\n\s*hosts: \[\]\n/.test(options), 'hosts is not declared empty')

    const docs = Fs.readFileSync(DOCS, 'utf8')
    const section = docs.slice(docs.indexOf('## `binary`'))
    const table = section.slice(section.indexOf('| Option |'), section.indexOf('\n\n', section.indexOf('| Option |')))
    // An option that is a map is documented by its leaves, dotted.
    const names: string[] = []
    const open: { indent: number, name: string }[] = []
    for (const line of options.split('\n')) {
      const m = /^(\s*)([a-zA-Z]+):\s*(.*)$/.exec(line)
      if (null == m || 'options' === m[2]) continue
      while (0 < open.length && m[1].length <= open[open.length - 1].indent) open.pop()
      if ('{' === m[3].trim()) open.push({ indent: m[1].length, name: m[2] })
      else names.push([...open.map((o) => o.name), m[2]].join('.'))
    }
    ok(names.includes('session.chunk') && names.includes('connect'), 'the option names were not read: ' + names)
    // The table names an option by the canonical name its option record gives.
    const records = model.slice(model.indexOf('main: kit: feature: binary: option:'))
    for (const source of names) {
      const name = new RegExp('\\n\\s*' + source + ": \\{ name: '([^']+)'").exec(records)?.[1] ?? source
      ok(table.includes('| `' + name + '` |'), 'the binary option table lacks ' + name)
    }
  })

  for (const lang of ['ts', 'js']) {
    test(lang + ': the mock keeps a record created where nothing was seeded', async () => {
      const Test = 'ts' === lang ? loadFeature('test') :
        require(Path.join(TM, 'js', 'src', 'feature', 'test', 'TestFeature.js')).TestFeature
      const param = sandboxLoad(Path.join(UTILITY_DIR, 'ParamUtility.ts'), { '../types': {} }).param
      const config = { entity: { note: { op: {
        create: { points: [{ parts: ['note'], args: {}, alias: {} }] },
        load: { points: [{ parts: ['note', '{id}'], args: { params: [{ name: 'id', reqd: true }] } }] },
      } } } }
      for (const seeds of [{}, { entity: {} }]) {
        const utility: any = { struct: vstruct, param }
        new Test().init({ client: {}, config, utility }, seeds)
        const ctx = (opname: string, over: any) => ({
          op: { name: opname, entity: 'note', alias: {} }, entity: { name: 'note' }, config,
          point: config.entity.note.op[opname as 'load'].points[0], utility, match: {}, data: {},
          reqmatch: {}, reqdata: {}, ctrl: {}, ...over,
        })
        const made = await (await utility.fetcher(ctx('create', { reqdata: { text: 'kept' } }),
          'note', { method: 'POST' })).json()
        const got = await utility.fetcher(ctx('load', { reqmatch: { id: made.id } }), 'note/x', {})
        strictEqual(got.status, 200, JSON.stringify(seeds))
        deepStrictEqual(await got.json(), { text: 'kept', id: made.id })
      }
    })
  }
})


// Faults inside a response body, in netsim and in the test feature's own
// network simulation: one shape, applied to a transfer's answer that has a body.
describe('feature:body-faults', () => {

  const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')
  const errCtx: any = {
    error: (c: string, m: string) => Object.assign(new Error(m), { code: c }),
    utility: { struct: vstruct },
  }

  function load(lang: string, name: string): any {
    const cls = name.charAt(0).toUpperCase() + name.slice(1) + 'Feature'
    return 'ts' === lang ? loadFeature(name) :
      require(Path.join(TM, 'js', 'src', 'feature', name, cls + '.js'))[cls]
  }

  function answer(text = 'abcdefghij', status = 200): any {
    const body = new ReadableStream({
      start(c) {
        const bytes = new TextEncoder().encode(text)
        c.enqueue(bytes.subarray(0, 5))
        c.enqueue(bytes.subarray(5))
        c.close()
      },
    })
    return { ...makeResponse(status, {}), body, stream: body }
  }

  async function read(res: any): Promise<string> {
    let out = ''
    for await (const chunk of (res.stream ?? res.body)) out += Buffer.from(chunk).toString('latin1')
    return out
  }

  // The wrappers that carry the faults: netsim's, and the test feature's.
  function wrappers(lang: string, opts: any): Record<string, (inner: any) => any> {
    return {
      netsim: (inner: any) => {
        const ctx: any = { client: {}, utility: { fetcher: inner, struct: vstruct } }
        new (load(lang, 'netsim'))().init(ctx, { active: true, ...opts })
        return ctx.utility.fetcher
      },
      test: (inner: any) => new (load(lang, 'test'))().makeNetsim(opts, inner),
    }
  }

  // Faults apply to a file transfer alone.
  const moving = { transfer: { slot: '', direction: 'read' } }

  for (const lang of ['ts', 'js']) {
    for (const via of ['netsim', 'test']) {
      test(lang + ' ' + via + ': a cut ends the body with an error after N bytes, K times', async () => {
        const f = wrappers(lang, { body: { cut: { after: 4, times: 1 } } })[via](async () => answer())
        const first = await f(errCtx, 'u', moving)
        strictEqual(first.status, 200)
        let got = ''
        let failed: any
        try { for await (const c of (first.stream ?? first.body)) got += Buffer.from(c).toString() }
        catch (err) { failed = err }
        strictEqual(got, 'abcd')
        strictEqual(failed?.code, 'netsim_cut')
        strictEqual(await read(await f(errCtx, 'u', moving)), 'abcdefghij')
      })

      test(lang + ' ' + via + ': corrupt flips the byte at an offset', async () => {
        const f = wrappers(lang, { body: { corrupt: { at: 6, times: 2 } } })[via](async () => answer())
        const flipped = String.fromCharCode('g'.charCodeAt(0) ^ 0xff)
        strictEqual(await read(await f(errCtx, 'u', moving)), 'abcdef' + flipped + 'hij')
        strictEqual(await read(await f(errCtx, 'u', moving)), 'abcdef' + flipped + 'hij')
        strictEqual(await read(await f(errCtx, 'u', moving)), 'abcdefghij')
      })

      test(lang + ' ' + via + ': a stall waits after N bytes, through the injected sleep', async () => {
        const slept: number[] = []
        const f = wrappers(lang, { sleep: (ms: number) => { slept.push(ms) },
          body: { stall: { after: 3, ms: 250 } } })[via](async () => answer())
        strictEqual(await read(await f(errCtx, 'u', moving)), 'abcdefghij')
        deepStrictEqual(slept, [250])
      })

      test(lang + ' ' + via + ': an answer without a body, or not 2xx, takes no fault', async () => {
        const f = wrappers(lang, { body: { cut: { after: 1 } } })[via](async (_c: any, url: string) =>
          'u404' === url ? answer('nope', 404) : makeResponse(200, { ok: true }))
        strictEqual(await read(await f(errCtx, 'u404', {})), 'nope')
        deepStrictEqual(await (await f(errCtx, 'ujson', {})).json(), { ok: true })
        const cut = await f(errCtx, 'u', {})
        strictEqual(cut.status, 200)
      })
    }
  }
})


// The helpers every hardening rule reads through, and the code paths a
// shipped suite cannot reach: the session dialects' numbers, the proxy.
describe('feature:hardening', () => {

  const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')
  const LANGS = ['ts', 'js']

  const util = (lang: string, name: string): any => 'ts' === lang ?
    sandboxLoad(Path.join(UTILITY_DIR, name + '.ts'), { '../types': {} }) :
    require(Path.join(TM, 'js', 'src', 'utility', name + '.js'))

  const plugin = (lang: string, dir: string, file: string): any => 'ts' === lang ?
    sandboxLoad(Path.join(TM, 'ts', 'src', 'feature', 'binary', 'plugin', dir, file + '.ts'), {}) :
    require(Path.join(TM, 'js', 'src', 'feature', 'binary', 'plugin', dir, file + '.js'))

  for (const lang of LANGS) {
    test(lang + ': H3 one function reads a numeric header', () => {
      const { headerInteger } = util(lang, 'MediaUtility')
      const h = (v: string) => headerInteger({ 'content-length': v }, 'content-length')
      strictEqual(h('42'), 42)
      strictEqual(h(' 7 '), 7)
      for (const v of ['0x10', '-1', '1e3', '+5', '1_000', '', '4.2']) strictEqual(h(v), undefined, v)
      strictEqual(h('99999999999999999999'), null)
      strictEqual(h('9007199254740992'), null)
    })

    test(lang + ': H5 one function reads a numeric option', () => {
      const { numericOption } = util(lang, 'TransferUtility')
      strictEqual(numericOption(10, 5), 10)
      strictEqual(numericOption(0, 5), 0)
      for (const v of [-1, NaN, Infinity, 1.5, '10', null, undefined, 2 ** 53]) {
        strictEqual(numericOption(v, 5), 5, String(v))
      }
      strictEqual(numericOption(0, 5, 1), 5)
    })

    test(lang + ': H2 a Content-Range parses whole, and answers the range asked', () => {
      const { contentRange, rangeAnswered } = util(lang, 'TransferUtility')
      deepStrictEqual(contentRange('bytes 0-9/10'), { first: 0, last: 9, total: 10 })
      deepStrictEqual(contentRange('bytes 3-4/*'), { first: 3, last: 4 })
      for (const v of ['bytes 5-2/*', 'bytes 0-9/5', 'bytes 0-9/9', 'bytes +0-9/10', 'bytes 0x0-9/10',
        'bytes 0-9/99999999999999999999', 'bytes 0-9', 'Bytes 0-9/10', 'bytes  0-9/10']) {
        strictEqual(contentRange(v), undefined, v)
      }
      ok(rangeAnswered({ start: 0, length: 10 }, contentRange('bytes 0-9/*')))
      ok(rangeAnswered({ start: 5, length: 10 }, contentRange('bytes 5-7/8')))
      ok(!rangeAnswered({ start: 5, length: 10 }, contentRange('bytes 5-7/*')))
      ok(rangeAnswered({ last: 4 }, contentRange('bytes 6-9/10')))
      ok(!rangeAnswered({ last: 10 }, contentRange('bytes 0-9/*')))
      ok(!rangeAnswered({ last: 3 }, contentRange('bytes 6-9/10')))
      ok(!rangeAnswered({ last: 100 }, contentRange('bytes 998-999/1000')))
      ok(rangeAnswered({ last: 100 }, contentRange('bytes 0-69/70')))
    })

    test(lang + ': H38 a simulated body fault touches only a transfer, counted fail-closed', async () => {
      const { bodyFaults } = util(lang, 'TransferUtility')
      const ctx: any = { error: (code: string, msg: string) => Object.assign(new Error(msg), { code }) }
      const faults = bodyFaults({ cut: { after: 2, times: -1 } }, async () => undefined)
      const answer = () => ({ status: 200, headers: {}, body: new Uint8Array([1, 2, 3, 4]) })
      const plain = answer()
      strictEqual(faults(ctx, plain, { method: 'POST', headers: {} }), plain)
      const moved = faults(ctx, answer(), { transfer: { slot: '', direction: 'read' } })
      const reader = moved.body.getReader()
      deepStrictEqual(Array.from((await reader.read()).value), [1, 2])
      let cut: any
      try { await reader.read() } catch (err) { cut = err }
      strictEqual(cut?.code, 'netsim_cut')
      const again = answer()
      strictEqual(faults(ctx, again, { transfer: { slot: '', direction: 'read' } }), again)
    })

    test(lang + ': B9 a header copy keeps a header named __proto__ a header', () => {
      const { defineHeader } = util(lang, 'MediaUtility')
      const out: Record<string, any> = {}
      defineHeader(out, '__proto__', { polluted: 'yes' })
      strictEqual(Object.getPrototypeOf(out), Object.prototype)
      strictEqual((out as any).polluted, undefined)
      deepStrictEqual(Object.keys(out), ['__proto__'])
    })

    test(lang + ': H3 the session dialects read their numbers by the same rule', () => {
      const { binarySessionTus: tus } = plugin(lang, 'session-tus', 'TusPlugin')
      const { binarySessionRufh: rufh } = plugin(lang, 'session-rufh', 'RufhPlugin')
      for (const dialect of [tus, rufh]) {
        strictEqual(dialect.offsetOf({ 'upload-offset': '42' }), 42)
        strictEqual(dialect.offsetOf({ 'upload-offset': '0x10' }), undefined)
        strictEqual(dialect.offsetOf({ 'upload-offset': '9'.repeat(20) }), null)
        strictEqual(dialect.sizeOf({ 'upload-length': '9'.repeat(20) }), null)
      }
      strictEqual(rufh.limitOf({ 'upload-limit': 'max-append-size=' + '9'.repeat(20) }), undefined)
      strictEqual(rufh.limitOf({ 'upload-limit': 'max-age=5, max-append-size=1024' }), 1024)
    })

    test(lang + ': H18 the proxy sends a transfer through the same transport', async () => {
      const Proxy = 'ts' === lang ? loadFeature('proxy') :
        require(Path.join(TM, 'js', 'src', 'feature', 'proxy', 'ProxyFeature.js')).ProxyFeature
      const seen: any[] = []
      const ctx: any = { client: {}, utility: { fetcher: async (_c: any, _u: string, def: any) => {
        seen.push(def)
        return makeResponse(200, {})
      }, clean: (_c: any, v: any) => v }, options: {} }
      new Proxy().init(ctx, { active: true, url: 'http://proxy.test:3128' })
      const transfer = { slot: 'audio', direction: 'read' }
      await ctx.utility.fetcher(ctx, 'http://api.test/f', { method: 'GET', headers: {}, transfer })
      strictEqual(seen[0].transfer, transfer)
      strictEqual(seen[0].proxy, 'http://proxy.test:3128')
    })
  }
})


describe('feature:composition', () => {

  test('cache + netsim: a hit skips the simulated failure', async () => {
    // First call fills the cache; netsim would fail the second call, but
    // the cache serves it, so the op still succeeds.
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failEvery: 2 } }, // 2nd transport call fails
        { name: 'cache', options: { ttl: 10000 } },     // wraps netsim (outer)
      ],
    })
    const a = await h.op({ op: 'load', path: '/w' })
    const b = await h.op({ op: 'load', path: '/w' })
    strictEqual(a.ok, true)
    strictEqual(b.ok, true, 'served from cache, netsim never saw a 2nd call')
    strictEqual(h.client._netsim.calls, 1)
  })

  test('retry + metrics: a recovered call counts as a single success', async () => {
    const clock = makeClock()
    const h = makeClient({
      features: [
        { name: 'netsim', options: { failTimes: 1, failStatus: 503 } },
        { name: 'retry', options: { retries: 2, minDelay: 1, jitter: false, sleep: clock.sleep } },
        { name: 'metrics', options: {} },
      ],
    })
    const res = await h.op({ op: 'load' })
    strictEqual(res.ok, true)
    strictEqual(h.client._metrics.total.count, 1)
    strictEqual(h.client._metrics.total.ok, 1)
    strictEqual(h.client._metrics.total.err, 0)
  })
})


describe('feature:validate', () => {

  // What the generator emits into `Schema.ENTITYSPEC` for a widget whose
  // model declares `id` (required string) and `size` (optional integer).
  // The harness shims the generated module as empty — every SDK has its own
  // — so each case installs the specs it is about.
  const B = String.fromCharCode(96)
  const T = (n: string) => B + '$' + n + B
  const OPTSTR = [T('NOF'), { min: 1 }, T('STRING'), [T('EXACT'), ''], T('NIL')]

  const WIDGET = {
    data: {
      [T('OPEN')]: true,
      id: [T('NOF'), { min: 1 }, T('STRING'), [T('EXACT'), '']],
      size: [T('NOF'), { min: 1 }, T('INTEGER'), T('NIL')],
    },
    op: {
      create: {
        [T('OPEN')]: true,
        id: [T('NOF'), { min: 1 }, T('STRING'), [T('EXACT'), '']],
        size: [T('NOF'), { min: 1 }, T('INTEGER'), T('NIL')],
      },
      load: {
        [T('OPEN')]: true,
        id: [T('NOF'), { min: 1 }, T('STRING'), [T('EXACT'), '']],
      },
    },
  }

  // Install the specs the generator would have emitted, then re-run init so
  // `strict` is applied to them the way it is in a real client.
  function withSpec(h: any, spec: any = { widget: WIDGET }) {
    const f = h.feature('validate')
    f._spec = true === f._options.strict ? closeSpec(spec) : spec
    return h
  }

  function closeSpec(node: any): any {
    if (Array.isArray(node)) { return node.map(closeSpec) }
    if (null == node || 'object' !== typeof node) { return node }
    const out: any = {}
    for (const k of Object.keys(node)) {
      if (T('OPEN') === k) { continue }
      out[k] = closeSpec(node[k])
    }
    return out
  }


  test('a valid request reaches the network', async () => {
    const rec = recordingServer()
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: {} }],
      server: rec.server,
    }))
    const res = await h.op({ op: 'create', data: { id: 'w1', size: 2 } })
    strictEqual(res.ok, true)
    strictEqual(rec.calls.length, 1)
  })

  test('a mistyped field rejects the operation before any call', async () => {
    const rec = recordingServer()
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: {} }],
      server: rec.server,
    }))
    const res = await h.op({ op: 'create', data: { id: 'w1', size: 'two' } })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'validate_failed')
    strictEqual(rec.calls.length, 0, 'an invalid payload never reaches the network')
    ok(/size/.test(res.error.message), 'the message names the field: ' + res.error.message)
  })

  test('a missing required field is caught', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    const res = await h.op({ op: 'create', data: { size: 2 } })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'validate_failed')
  })

  test('an optional field may be omitted', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    strictEqual((await h.op({ op: 'create', data: { id: 'w1' } })).ok, true)
  })

  test('reqdata overrides the entity data, as the request builder reads it', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    const res = await h.op({ op: 'create', data: { id: 'w1', size: 'two' }, reqdata: { size: 3 } })
    strictEqual(res.ok, true, 'the value actually sent is the one checked')
  })

  test('a match op is checked against match, not data', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    strictEqual((await h.op({ op: 'load', match: { id: 'w1' } })).ok, true)
    strictEqual((await h.op({ op: 'load', match: { id: 7 } })).ok, false)
  })

  test('a match op reads its call argument from reqmatch, not reqdata', async () => {
    // How a real `load({ id })` arrives: the Entity*Op fragments pass a
    // match op's argument as `reqmatch` and only a body op's as `reqdata`.
    // Overlaying `reqdata` for every op checked the entity's STALE stored
    // match instead, so an ordinary load failed for the very id it was given.
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))

    strictEqual((await h.op({ op: 'load', match: {}, reqmatch: { id: 'w1' } })).ok, true,
      'the supplied id satisfies the required field')

    strictEqual((await h.op({ op: 'load', match: { id: 'stale' }, reqmatch: { id: 7 } })).ok, false,
      'and a bad supplied id is not waved through by a good stored one')
  })

  test('$action is stripped: a custom action survives strict mode', async () => {
    // `$action` selects a custom endpoint (makePoint reads it off the same
    // argument) and the request transformer drops it before the body. It is
    // not a field of the record, so no spec names it — and under strict
    // every custom-action call would be rejected for it.
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { strict: true } }],
    }))
    const res = await h.op({ op: 'create', data: { id: 'w1' }, reqdata: { $action: 'publish' } })
    strictEqual(res.ok, true)
  })

  test('an action is held to what its own route takes', async () => {
    const own = {
      size: [T('NOF'), { min: 1 }, T('INTEGER'), T('NIL')],
      reason: T('ANY'),
      id: [T('NOF'), { min: 1 }, T('STRING'), [T('EXACT'), ''], T('NIL')],
      shelf: [T('NOF'), { min: 1 }, T('STRING'), [T('EXACT'), '']],
    }
    const spec = { widget: { ...WIDGET, action: { create: { publish: own } } } }
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { strict: true } }],
    }), spec)
    const publish = async (data: any) => (await h.op({
      op: 'create', reqdata: { $action: 'publish', ...data }, point: { select: { $action: 'publish' } },
    }))

    strictEqual((await publish({ shelf: 's1', reason: 'ready' })).ok, true, 'the plain id is not asked for')
    const missing = await publish({ reason: 'ready' })
    strictEqual(missing.error.code, 'validate_failed')
    ok(/shelf/.test(missing.error.message), missing.error.message)
    strictEqual((await publish({ shelf: 's1', size: 'two' })).ok, false, 'a field of the record keeps its type')
    strictEqual((await publish({ shelf: 's1', other: 1 })).ok, false, 'strict still refuses an unknown key')

    // The plain call, and an action that takes what the plain one does.
    strictEqual((await h.op({ op: 'create', data: { size: 2 } })).ok, false)
    strictEqual((await h.op({
      op: 'create', data: { id: 'w1' }, reqdata: { $action: 'copy' }, point: { select: { $action: 'copy' } },
    })).ok, true)
  })

  test('an undeclared key passes, because the record spec is open', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    const res = await h.op({ op: 'create', data: { id: 'w1', notInTheSpec: true } })
    strictEqual(res.ok, true)
  })

  test('strict closes the spec and rejects the undeclared key', async () => {
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { strict: true } }],
    }))
    const res = await h.op({ op: 'create', data: { id: 'w1', notInTheSpec: true } })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'validate_failed')
  })

  test('report mode collects the failure and lets the call proceed', async () => {
    const seen: any[] = []
    const rec = recordingServer()
    const h = withSpec(makeClient({
      features: [{
        name: 'validate',
        options: { mode: 'report', onInvalid: (r: any) => seen.push(r) },
      }],
      server: rec.server,
    }))
    const res = await h.op({ op: 'create', data: { id: 'w1', size: 'two' } })
    strictEqual(res.ok, true, 'report does not reject')
    strictEqual(rec.calls.length, 1)
    strictEqual(seen.length, 1)
    strictEqual(seen[0].entity, 'widget')
    strictEqual(seen[0].op, 'create')
    strictEqual(seen[0].direction, 'request')
    ok(0 < seen[0].errs.length)
  })

  test('the record a sink gets is masked, and the request is not', async () => {
    const seen: any[] = []
    const rec = recordingServer()
    const h = withSpec(makeClient({
      features: [{
        name: 'validate',
        options: { mode: 'report', onInvalid: (r: any) => seen.push(r) },
      }],
      server: rec.server,
    }))
    const data = { id: 'w1', size: 'two', password: 'hunter22' }
    strictEqual((await h.op({ op: 'create', data })).ok, true)
    deepStrictEqual(seen.map((r) => r.data), [{ id: 'w1', size: 'two', password: '[redacted]' }])
    strictEqual(data.password, 'hunter22')
  })

  test('onInvalid fires in throw mode too', async () => {
    const seen: any[] = []
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { onInvalid: (r: any) => seen.push(r) } }],
    }))
    await h.op({ op: 'create', data: { id: 'w1', size: 'two' } })
    strictEqual(seen.length, 1)
  })

  test('request checking can be turned off', async () => {
    const rec = recordingServer()
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { request: false } }],
      server: rec.server,
    }))
    strictEqual((await h.op({ op: 'create', data: { id: 'w1', size: 'two' } })).ok, true)
    strictEqual(rec.calls.length, 1)
  })

  test('an op with no spec is not checked', async () => {
    // `remove` is not in WIDGET.op: an operation the model says nothing about
    // must pass, not fail closed.
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    strictEqual((await h.op({ op: 'remove', match: { id: 'w1' } })).ok, true)
  })

  test('an entity with no spec is not checked', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    strictEqual((await h.op({ entity: 'other', op: 'create', data: { junk: 1 } })).ok, true)
  })

  test('response checking is off by default', async () => {
    const rec = recordingServer(() => makeResponse(200, { id: 7 }))
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: {} }],
      server: rec.server,
    }))
    strictEqual((await h.op({ op: 'load', match: { id: 'w1' } })).ok, true)
  })

  test('response checking, once on, catches a record that breaks its type', async () => {
    const rec = recordingServer(() => makeResponse(200, { id: 7 }))
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { response: true } }],
      server: rec.server,
    }))
    const res = await h.op({ op: 'load', match: { id: 'w1' } })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'validate_failed')
    ok(/response/.test(res.error.message), res.error.message)
  })

  test('a list response is checked record by record', async () => {
    const rec = recordingServer(() => makeResponse(200, [{ id: 'a' }, { id: 2 }]))
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { response: true } }],
      server: rec.server,
    }))
    const res = await h.op({ op: 'list', match: {} })
    strictEqual(res.ok, false, 'the second record breaks the spec')
  })

  // What `makeResult` actually leaves for a list: one entity INSTANCE per
  // record, whose fields are behind `.data()`. Checked against a field spec
  // the wrapper fails every required field while its real data goes
  // unexamined — a validator that rejects valid lists and passes invalid
  // ones at the same time.
  function entityLike(data: any) {
    return { data: () => data, _entity$: true }
  }

  test('a list of entity instances is unwrapped before checking', async () => {
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { response: true } }],
    }))
    const res = await h.op({
      op: 'list',
      match: {},
      resdata: [entityLike({ id: 'a', size: 1 }), entityLike({ id: 'b' })],
    })
    strictEqual(res.ok, true, 'valid records behind the wrapper must pass')
  })

  test('and an invalid record behind the wrapper is still caught', async () => {
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { response: true } }],
    }))
    const res = await h.op({
      op: 'list',
      match: {},
      resdata: [entityLike({ id: 'a' }), entityLike({ id: 2 })],
    })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'validate_failed')
  })

  test('a scalar where a record belongs is rejected, not skipped', async () => {
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { response: true } }],
    }))
    const res = await h.op({ op: 'load', match: { id: 'w1' }, resdata: 42 })
    strictEqual(res.ok, false, 'the one outcome a validator must never produce')
    strictEqual(res.error.code, 'validate_failed')
  })

  test('a rejected response leaves no records for the entity to absorb', async () => {
    // The load/update fragments copy `result.resdata` into the entity's own
    // state on any non-null value, BEFORE `done` raises — so the caller was
    // left holding an entity populated from a payload just declared invalid.
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { response: true } }],
    }))
    const res = await h.op({ op: 'load', match: { id: 'w1' }, resdata: { id: 7 } })
    strictEqual(res.ok, false)
    strictEqual(res.result.resdata, undefined)
  })

  test('an unrecognised mode fails CLOSED', async () => {
    // A typo must not silently turn enforcement off. (The option spec
    // rejects it at construction too — see optspec.test.ts.)
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { mode: 'repot' } }],
    }))
    const res = await h.op({ op: 'create', data: { id: 'w1', size: 'two' } })
    strictEqual(res.ok, false, 'still rejecting')
    strictEqual(res.error.code, 'validate_failed')
  })

  test('a good response passes', async () => {
    const rec = recordingServer(() => makeResponse(200, { id: 'w1', size: 3 }))
    const h = withSpec(makeClient({
      features: [{ name: 'validate', options: { response: true } }],
      server: rec.server,
    }))
    const res = await h.op({ op: 'load', match: { id: 'w1' } })
    strictEqual(res.ok, true)
    deepStrictEqual(res.data, { id: 'w1', size: 3 })
  })

  test('an inactive feature checks nothing', async () => {
    const h = makeClient({ features: [] })
    const f = new (loadFeature('validate'))()
    f.init(h.rootctx, { active: false })
    strictEqual(f.active, false)
  })

  // A point whose request transform sends `id` and `size` under the API's
  // own names, so a body field may come under either spelling.
  const SPELT = { transform: { req: { Id: B + 'reqdata.id' + B, Size: B + 'reqdata.size' + B } } }

  test('a required field given under its original name satisfies the check', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    strictEqual((await h.op({ op: 'create', data: { Id: 'w1' }, point: SPELT })).ok, true)
    strictEqual((await h.op({ op: 'create', data: { Size: 2 }, point: SPELT })).ok, false,
      'and one given under neither name is still missing')
  })

  test('a field given under its original name is type-checked', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    const res = await h.op({ op: 'create', data: { Id: 'w1', Size: 'two' }, point: SPELT })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'validate_failed')
    ok(/size/.test(res.error.message), res.error.message)
  })

  test('the canonical spelling wins when both are given', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    strictEqual((await h.op({ op: 'create', data: { id: 'w1', Id: 7 }, point: SPELT })).ok, true)
    strictEqual((await h.op({ op: 'create', data: { id: 7, Id: 'w1' }, point: SPELT })).ok, false)
  })

  test('strict accepts an original spelling and still refuses an unknown key', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: { strict: true } }] }))
    strictEqual((await h.op({ op: 'create', data: { Id: 'w1', Size: 2 }, point: SPELT })).ok, true)
    const res = await h.op({ op: 'create', data: { Id: 'w1', notInTheSpec: 1 }, point: SPELT })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'validate_failed')
  })

  test('the check reads a copy: the caller\'s data is unchanged', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    const data = { Id: 'w1', Size: 2 }
    const reqdata = { Size: 3 }
    strictEqual((await h.op({ op: 'create', data, reqdata, point: SPELT })).ok, true)
    deepStrictEqual(data, { Id: 'w1', Size: 2 })
    deepStrictEqual(reqdata, { Size: 3 })
  })

  test('a transform of another shape is not read for spellings', async () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }))
    for (const req of [() => ({}), { Id: B + 'reqdata.id' + B, Meta: { Size: B + 'reqdata.size' + B } }]) {
      const res = await h.op({ op: 'create', data: { Id: 'w1' }, point: { transform: { req } } })
      strictEqual(res.ok, false, 'id stays missing')
    }
  })

  // `OPTSTR` documents the optional-string encoding the generator emits;
  // referenced here so the shape is stated once and stays visible.
  test('the optional-string encoding admits absent, empty and set', () => {
    const h = withSpec(makeClient({ features: [{ name: 'validate', options: {} }] }),
      { widget: { data: WIDGET.data, op: { create: { [T('OPEN')]: true, label: OPTSTR } } } })
    return Promise.all([
      h.op({ op: 'create', data: {} }),
      h.op({ op: 'create', data: { label: '' } }),
      h.op({ op: 'create', data: { label: 'set' } }),
    ]).then((rs) => rs.forEach((r) => strictEqual(r.ok, true)))
  })
})


// The egress contract (ADR-003), driven through the REAL feature source: a
// canary credential goes in, every sink is captured, and nothing that any
// diagnostic feature emits carries the canary or its encoded forms.
describe('feature:clean', () => {

  const CANARY = 'CANARY-SECRET-k9x2m7q4p1'
  const FORMS = [CANARY, Buffer.from(CANARY).toString('base64'), encodeURIComponent(CANARY)]

  function leaks(val: any): string[] {
    let text = require('node:util').inspect(val, { depth: 8 })
    try { text += ' ' + JSON.stringify(val) } catch (_e) { }
    return FORMS.filter((f) => text.includes(f))
  }

  test('log, debug, audit, telemetry and cost emit nothing carrying the credential', async () => {
    const sinks: any[] = []
    const logger: any = {}
    for (const level of ['trace', 'debug', 'info', 'warn', 'error', 'fatal']) {
      logger[level] = (rec: any) => sinks.push(rec)
    }
    const h = makeClient({
      options: { apikey: CANARY, headers: { 'X-Custom-Token': CANARY } },
      features: [
        { name: 'log', options: { logger } },
        { name: 'debug', options: { onEntry: (e: any) => sinks.push(e) } },
        { name: 'audit', options: { sink: (r: any) => sinks.push(r) } },
        { name: 'telemetry', options: { exporter: (s: any) => sinks.push(s) } },
        { name: 'cost', options: { sink: (r: any) => sinks.push(r) } },
      ],
    })
    await h.op({ op: 'load', headers: { authorization: 'Bearer ' + CANARY }, query: { api_key: CANARY } })
    await h.op({ op: 'load', path: '/widget/' + CANARY, headers: { authorization: 'Bearer ' + CANARY } })

    ok(0 < sinks.length, 'nothing was emitted, so nothing was proved')
    sinks.push(h.client._debug.entries, h.client._audit.records, h.client._telemetry.spans, h.client._cost)
    const leaked = sinks.map((s, i) => ({ i, found: leaks(s) })).filter((s) => 0 < s.found.length)
    deepStrictEqual(leaked, [], 'a feature emitted the credential')
  })

  test('the debug redact list adds names on top of the core rules', async () => {
    const h = makeClient({
      options: { apikey: CANARY },
      features: [{ name: 'debug', options: { redact: ['x-trace'] } }],
    })
    await h.op({ op: 'load', headers: { authorization: 'Bearer ' + CANARY, 'x-trace': 'abc', 'x-plain': 'kept' } })
    const entry = h.client._debug.entries[0]
    strictEqual(entry.headers.authorization, '[redacted]')
    strictEqual(entry.headers['x-trace'], '[redacted]')
    strictEqual(entry.headers['x-plain'], 'kept')
  })

  // A trace copies the spec and the fetch definition, which hold the
  // credential wherever a call put it: a header, the query, the url, the body.
  async function traced(clean?: any) {
    const sinks: any[] = []
    const h = makeClient({
      options: { apikey: CANARY, ...(null == clean ? {} : { clean }) },
      features: [{ name: 'debug', options: { trace: true, onEntry: (e: any) => sinks.push(e) } }],
    })
    await h.op({
      op: 'create',
      headers: { authorization: 'Bearer ' + CANARY, 'x-plain': CANARY },
      query: { api_key: CANARY, q: CANARY },
      reqdata: { note: CANARY },
      body: { note: CANARY },
    })
    const entry = h.client._debug.entries[0]
    ok(null != entry.trace.spec && null != entry.trace.fetchdef,
      'the trace recorded nothing, so nothing was proved')
    return { entry, sinks }
  }

  test('a trace entry never carries the credential', async () => {
    const { entry, sinks } = await traced()
    deepStrictEqual(leaks(entry), [], 'the buffered trace carried the credential')
    deepStrictEqual(leaks(sinks), [], 'onEntry was handed the credential')
  })

  test('with clean off the trace carries the credential, so the check above is not vacuous', async () => {
    const { entry } = await traced({ active: false })
    ok(0 < leaks(entry.trace.spec).length, 'clean off should show the canary in the spec')
    ok(0 < leaks(entry.trace.fetchdef).length, 'clean off should show the canary in the fetch definition')
  })

  test('with clean off the log line carries the credential, so the check above is not vacuous', async () => {
    const sinks: any[] = []
    const logger: any = { info: (rec: any) => sinks.push(rec) }
    for (const level of ['trace', 'debug', 'warn', 'error', 'fatal']) logger[level] = logger.info
    const h = makeClient({
      options: { apikey: CANARY, clean: { active: false } },
      features: [{ name: 'log', options: { logger } }],
    })
    await h.op({ op: 'load', headers: { authorization: 'Bearer ' + CANARY } })
    ok(sinks.some((s) => 0 < leaks(s).length), 'clean off should show the canary')
  })
})


// A custom action is `$action` in the request argument, and its keys name it:
// `<entity>.<op>:<action>`, most specific first.
describe('feature:action-keys', () => {

  const AUDIO = { $action: 'audio', id: 'e1' }

  test('rbac: the record is granted and the action refused', async () => {
    const rec = recordingServer()
    const h = makeClient({
      features: [{
        name: 'rbac', options: {
          rules: { 'episode.load': 'read', 'episode.load:audio': 'audio' },
          permissions: ['read'],
        }
      }],
      server: rec.server,
    })
    strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: { id: 'e1' } })).ok, true)
    const res = await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
    strictEqual(res.ok, false)
    strictEqual(res.error.code, 'rbac_denied')
    ok(res.error.message.includes('operation "load:audio"'), res.error.message)
    strictEqual(rec.calls.length, 1, 'the refused action sent nothing')
    strictEqual(h.client._rbac.last.action, 'audio')
  })

  test('rbac: the action is granted and the record refused', async () => {
    const h = makeClient({
      features: [{
        name: 'rbac', options: {
          rules: { 'episode.load': 'read', 'episode.load:audio': 'audio' },
          permissions: ['audio'],
        }
      }],
    })
    strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: { id: 'e1' } }))
      .error.code, 'rbac_denied')
    strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })).ok, true)
  })

  test('rbac: with no action rule an action falls back to its operation', async () => {
    const h = makeClient({
      features: [{ name: 'rbac', options: { rules: { 'episode.load': 'read' }, permissions: [] } }],
    })
    strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO }))
      .error.code, 'rbac_denied')
  })

  test('rbac: a data operation reads its action from reqdata', async () => {
    const h = makeClient({
      features: [{
        name: 'rbac',
        options: { rules: { 'episode.create:upload': 'write' }, permissions: [], deny: false },
      }],
    })
    strictEqual((await h.op({ entity: 'episode', op: 'create', reqdata: { $action: 'upload' } }))
      .error.code, 'rbac_denied')
    strictEqual((await h.op({ entity: 'episode', op: 'create', reqmatch: { $action: 'upload' } }))
      .ok, true, 'a match argument does not carry a data operation\'s action')
  })

  test('metrics: an action is counted apart from its operation', async () => {
    const h = makeClient({ features: [{ name: 'metrics' }] })
    await h.op({ entity: 'episode', op: 'load', reqmatch: { id: 'e1' } })
    await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
    await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
    const m = h.client._metrics
    strictEqual(m.total.count, 3)
    strictEqual(m.ops['episode.load'].count, 1)
    strictEqual(m.ops['episode.load:audio'].count, 2)
  })

  test('audit: a record names its action, and a plain one has none', async () => {
    const h = makeClient({ features: [{ name: 'audit' }] })
    await h.op({ entity: 'episode', op: 'load', reqmatch: { id: 'e1' } })
    await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
    const recs = h.client._audit.records
    strictEqual(recs[0].op, 'load')
    ok(!('action' in recs[0]), 'a plain operation\'s record is unchanged')
    strictEqual(recs[1].op, 'load')
    strictEqual(recs[1].action, 'audio')
  })

  test('cost: an action is priced and attributed apart from its operation', async () => {
    const records: any[] = []
    const h = makeClient({
      features: [{
        name: 'cost', options: {
          rates: { 'episode.load': 1, 'episode.load:audio': 5 },
          sink: (r: any) => records.push(r),
        }
      }],
    })
    await h.op({ entity: 'episode', op: 'load', reqmatch: { id: 'e1' } })
    await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
    const cost = h.client._cost
    strictEqual(cost.total.amount, 6)
    deepStrictEqual(cost.ops['episode.load'], { calls: 1, amount: 1 })
    deepStrictEqual(cost.ops['episode.load:audio'], { calls: 1, amount: 5 })
    ok(!('action' in records[0]))
    strictEqual(records[1].action, 'audio')
  })

  test('cost: an action with no rate of its own takes its operation\'s', async () => {
    const h = makeClient({
      features: [{ name: 'cost', options: { rates: { 'episode.load': 2, '*': 9 } } }],
    })
    await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })
    deepStrictEqual(h.client._cost.ops['episode.load:audio'], { calls: 1, amount: 2 })
  })

  // The real makePoint, over an episode whose load has a plain point and an
  // `audio` action point.
  function pointFor(allow: string, reqmatch: any): any {
    const shims: Record<string, any> = { '../types': {} }
    for (const name of ['ParamUtility', 'PrepareMethodUtility', 'OpKeyUtility', 'MediaUtility', 'BinaryUtility']) {
      shims['./' + name] = sandboxLoad(Path.join(UTILITY_DIR, name + '.ts'), shims)
    }
    const { makePoint } = sandboxLoad(Path.join(UTILITY_DIR, 'MakePointUtility.ts'), shims)
    const plain = { parts: ['episode', '{id}'], select: { exist: ['id'] } }
    const audio = { parts: ['episode', '{id}', 'audio'], select: { exist: ['id'], $action: 'audio' } }
    const ctx: any = {
      op: { name: 'load', entity: 'episode', input: 'match', points: [plain, audio] },
      entity: { name: 'episode' },
      options: { allow: { op: [allow] } },
      utility: { struct: vstruct },
      out: {}, data: {}, reqdata: {}, match: {}, reqmatch,
      error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
    }
    const res = makePoint(ctx)
    return res instanceof Error ? (res as any).code : res === audio ? 'audio' : 'plain'
  }

  test('allow: an entry may name an action alone', () => {
    strictEqual(pointFor('episode.load:audio', AUDIO), 'audio')
    strictEqual(pointFor('episode.load:audio', { id: 'e1' }), 'point_op_allow')
    strictEqual(pointFor('Episode.Load:AUDIO', AUDIO), 'audio', 'in any case, as before')
  })

  test('allow: an operation entry still admits its actions', () => {
    strictEqual(pointFor('load', AUDIO), 'audio')
    strictEqual(pointFor('load', { id: 'e1' }), 'plain')
    strictEqual(pointFor('episode.load', AUDIO), 'audio')
    strictEqual(pointFor('episode.load:video', AUDIO), 'point_op_allow')
    strictEqual(pointFor('list', { id: 'e1' }), 'point_op_allow')
  })

  // A registered secret as the action: what a consumer reads carries it
  // cleaned, and a rule naming the raw action still decides.
  const SECRET = 'act10n-s3cret-canary'
  const SECRET_CALL = { $action: SECRET, id: 'e1' }
  const withSecret = (h: any) => {
    h.utility.cleanAdd(h.rootctx, SECRET)
    return h
  }
  const leaks = (bucket: any) => Object.keys(bucket).filter((k) => k.includes(SECRET))

  test('rbac: the record carries the action cleaned', async () => {
    const h = withSecret(makeClient({
      features: [{ name: 'rbac', options: { rules: { ['episode.load:' + SECRET]: 'never' }, permissions: [] } }],
    }))
    strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })).error.code,
      'rbac_denied')
    strictEqual(h.client._rbac.last.action, '[redacted]')
    ok(!JSON.stringify(h.client._rbac.last).includes(SECRET))
    strictEqual(h.client._rbac.denied, 1)
  })

  test('metrics: a bucket name carries the action cleaned', async () => {
    const h = withSecret(makeClient({ features: [{ name: 'metrics' }] }))
    await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })
    deepStrictEqual(leaks(h.client._metrics.ops), [])
    strictEqual(h.client._metrics.ops['episode.load:[redacted]'].count, 1)
  })

  test('cost: a bucket name carries the action cleaned, priced by the raw action', async () => {
    const h = withSecret(makeClient({
      features: [{ name: 'cost', options: { rates: { ['episode.load:' + SECRET]: 7, 'episode.load': 1 } } }],
    }))
    await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })
    deepStrictEqual(leaks(h.client._cost.ops), [])
    deepStrictEqual(h.client._cost.ops['episode.load:[redacted]'], { calls: 1, amount: 7 })
  })

  test('an action under a sensitive key name is filed and recorded under the mask', async () => {
    const h = makeClient({
      options: { clean: { keys: ['action'] } },
      features: [
        { name: 'metrics' },
        { name: 'cost', options: { rates: { 'episode.load:audio': 5, 'episode.load': 1 } } },
        { name: 'rbac', options: { rules: { 'episode.load:audio': 'audio' }, permissions: ['audio'] } },
      ],
    })
    strictEqual((await h.op({ entity: 'episode', op: 'load', reqmatch: AUDIO })).ok, true)
    strictEqual(h.client._rbac.last.required, 'audio')
    strictEqual(h.client._rbac.last.action, '[redacted]')
    deepStrictEqual(Object.keys(h.client._metrics.ops), ['episode.load:[redacted]'])
    deepStrictEqual(h.client._cost.ops['episode.load:[redacted]'], { calls: 1, amount: 5 })
    ok(null == h.client._cost.ops['episode.load:audio'])
  })

  test('with clean off the action is kept as given', async () => {
    const h = withSecret(makeClient({
      features: [{ name: 'metrics' }, { name: 'rbac', options: { permissions: ['*'], rules: { '*': 'x' } } }],
      options: { clean: { active: false } },
    }))
    await h.op({ entity: 'episode', op: 'load', reqmatch: SECRET_CALL })
    strictEqual(h.client._metrics.ops['episode.load:' + SECRET].count, 1)
    strictEqual(h.client._rbac.last.action, SECRET)
  })
})


// The binary feature's rules that are functions: the server's file name made
// safe (S2), and which digest fields count (S11).
describe('binary: a server file name and a digest field', () => {
  const mod = loadFeatureModule('binary')

  test('a file name is its base name, without what would escape or hide', () => {
    const cases: [string, string | undefined][] = [
      ['attachment; filename="take.wav"', 'take.wav'],
      ['attachment; filename="../../etc/passwd"', 'passwd'],
      ['attachment; filename="/abs/x.wav"', 'x.wav'],
      ['attachment; filename="C:\\\\dir\\\\y.wav"', 'y.wav'],
      ['attachment; filename="CON.wav"', '_CON.wav'],
      ['attachment; filename="lpt1"', '_lpt1'],
      ['attachment; filename*=UTF-8\'\'a%01b%0D%0A.wav', 'ab.wav'],
      ['attachment; filename*=UTF-8\'\'caf%C3%A9.wav; filename="x.wav"', 'café.wav'],
      ['attachment; filename="..."', undefined],
      ['attachment; filename=".."', undefined],
      ['attachment; filename="name. . "', 'name'],
      ['attachment', undefined],
    ]
    for (const [header, name] of cases) {
      strictEqual(mod.dispositionName(header), name, header)
    }
  })

  test('only SHA-256 and SHA-512 are digests, the stronger first', () => {
    deepStrictEqual(mod.offeredDigest('sha-256=:YQ==:, sha-512=:Yg==:'),
      { algorithm: 'sha-512', value: 'Yg==' })
    deepStrictEqual(mod.offeredDigest('md5=:YQ==:'), undefined)
    deepStrictEqual(mod.offeredDigest('"abc"'), undefined)
    deepStrictEqual(mod.offeredDigest('SHA-256=:YQ==:'), { algorithm: 'sha-256', value: 'YQ==' })
  })
})
