
import { test, describe } from 'node:test'
import assert from 'node:assert'
import { createHash, createHmac } from 'node:crypto'
import { createServer } from 'node:http'
import { inspect, isDeepStrictEqual } from 'node:util'

import { SDK, config } from '../../..'
import { hmac } from '../../../dist/feature/hmac/HmacFeature'
import { atPath, credential } from '../../utility/index'


// The vendor's published example request, and the same request as a POST.
const VENDOR = {
  id: 'api_0c169931aa624727a6d7202ab1e9d320',
  secret: '6bf6b48e1794489598bbef89aab69948',
  nonce: '42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67',
  now: 1664932648,
  base: 'https://api.payconex.net',
  path: '/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1',
  header: 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ' +
    'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ' +
    'timestamp="1664932648", ' +
    'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"',
}

const POSTED = {
  body: '{"url":"https://example.test/hook","events":["payment.created"]}',
  header: 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ' +
    'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ' +
    'timestamp="1664932648", ' +
    'response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"',
}

// The vendor's format as the generator compiles it.
const VENDOR_FORMAT = {
  header: 'authorization',
  value: ['Hmac id="', 'id', '", nonce="', 'nonce', '", timestamp="', 'timestamp',
    '", response="', 'signature', '"'],
  sign: ['', 'method', ' ', 'path', '\n', 'nonce', '\n', 'timestamp', '\n\n', 'bodyhash', ''],
  digest: 'sha256', decode: 'utf8', output: 'hex',
  body: { digest: 'sha256', output: 'hex' },
  nonce: { bytes: 32, output: 'hex' },
  time: 'unix', path: 'path',
}

const RFC4231_2 = {
  key: 'Jefe',
  data: 'what do ya want for nothing?',
  sha256: '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843',
  sha512: '164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99' +
    '4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737',
}


const SCHEME = ((config as any).schemes || []).find((s: any) => 'hmac' === s.kind)

const NO_SCHEME = null == SCHEME ? "this SDK's API declares no hmac scheme" : false

const NO_VENDOR = NO_SCHEME ||
  (isDeepStrictEqual(SCHEME.hmac, VENDOR_FORMAT) ? false :
    "this SDK's hmac scheme does not sign as the vendor example does")

const HASHES = null != SCHEME && [...SCHEME.hmac.sign, ...SCHEME.hmac.value].includes('bodyhash')

// Whether the project requires the credential of the set the scheme is sent alone in.
const REQUIRED = 0 < (((config as any).sets || [])
  .find((s: any) => 1 === s.scheme.length && SCHEME?.name === s.scheme[0].name)?.credential ?? []).length


function without(name: string): string | false {
  return null == (config as any).feature?.[name] ?
    'this SDK was generated without the ' + name + ' feature' : false
}


// A client of the hmac scheme, in test mode unless told otherwise, whose
// transport records what it is sent and answers with the statuses given.
function client(over: { feature?: any, statuses?: number[], seam?: any, test?: boolean,
  id?: string, secret?: string } = {}) {
  const sent: any[] = []
  const statuses = over.statuses || [200]
  const fetch = async (url: string, init: any) => {
    sent.push({ url, method: init.method, headers: { ...init.headers }, body: init.body })
    const status = statuses[Math.min(sent.length, statuses.length) - 1]
    return new Response('{"id":"i1"}', { status, headers: { 'content-type': 'application/json' } })
  }
  const sdk: any = new (SDK as any)(atPath({
    test: { active: false !== over.test },
    ...credential(over.id ?? VENDOR.id, over.secret ?? VENDOR.secret, SCHEME),
    base: VENDOR.base, path: { prefix: '', suffix: '' },
    auth: { scheme: SCHEME?.name },
    system: { fetch, ...(over.seam ?? { now: VENDOR.now, nonce: VENDOR.nonce }) },
    feature: unmocked(over.feature ?? { hmac: { active: true } }),
  }))
  return { sdk, sent }
}


// Test mode answers from the mock unless the test feature is switched off,
// as these clients' own transport must answer.
function unmocked(feature: any): any {
  if (null == (config as any).feature?.test) {
    return feature
  }
  return Array.isArray(feature) ? [...feature, { name: 'test', active: false }] :
    { test: { active: false }, ...feature }
}


// The client signing with the format given in place of its API's.
function signingAs(sdk: any, format: any): any {
  sdk._features.find((f: any) => 'hmac' === f.name)._format = format
  return sdk
}


// What node:crypto signs for a request the transport received, in the vendor's format.
function verify(req: any, secret: string = VENDOR.secret): { nonce: string } {
  const [, nonce, timestamp, response] = req.headers.authorization
    .match(/nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"/)
  const bodyhash = createHash('sha256').update(req.body ?? '').digest('hex')
  const signed = req.method + ' ' + new URL(req.url).pathname + '\n' + nonce + '\n' +
    timestamp + '\n\n' + bodyhash
  assert.equal(response, createHmac('sha256', secret).update(signed).digest('hex'))
  return { nonce }
}


const OPS = ['create', 'list', 'load', 'patch', 'remove', 'update']


// The first operation, of those named, that completes against a plain 200:
// with no arguments, else with every path parameter its points declare. Where
// none does, an error not the SDK's own, or nothing tried, fails the search.
async function usableOp(only = OPS): Promise<((sdk: any) => Promise<any>) | undefined> {
  const probe = client({ feature: {} }).sdk
  const entities = probe._rootctx.config.entity || {}
  const failures: any[] = []
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(probe)).sort()) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof probe[m]) { continue }
    let inst: any
    try { inst = probe[m]() } catch (_e) { continue }
    const opdefs = entities[inst?.name]?.op || {}
    for (const op of only.filter((op) => null != opdefs[op])) {
      const filled: any = {}
      for (const point of opdefs[op].points || []) {
        for (const p of point?.args?.params || []) {
          if ('string' === typeof p?.name) filled[p.name] = 'p1'
        }
      }
      for (const match of [{}, filled]) {
        try {
          await client({ feature: {} }).sdk[m]()[op]({ ...match }, {})
          return (sdk: any) => sdk[m]()[op]({ ...match }, {})
        }
        catch (err) { failures.push(err) }
      }
    }
  }
  const broken = failures.find((err) => !err?.isProjectNameError)
  if (undefined !== broken) throw broken
  assert.ok(0 < failures.length ||
    !Object.values(entities).some((e: any) => only.some((op) => null != e?.op?.[op])),
    'the search tried none of the operations this SDK declares')
  return undefined
}


describe('feature:hmac', () => {

  test('a GET is signed as the vendor example is', { skip: NO_VENDOR }, async () => {
    const { sdk, sent } = client()
    const res = await sdk.direct({ method: 'GET', path: VENDOR.path })
    assert.ok(res.ok, String(res.err))
    assert.equal(sent[0].headers.authorization, VENDOR.header)
    assert.deepEqual(sdk._hmac, { signed: 1, refused: 0 })
  })


  test('a POST hashes its body exactly as sent', { skip: NO_VENDOR }, async () => {
    const { sdk, sent } = client()
    const res = await sdk.direct({ method: 'POST', path: VENDOR.path, body: POSTED.body })
    assert.ok(res.ok, String(res.err))
    assert.equal(sent[0].body, POSTED.body)
    assert.equal(sent[0].headers.authorization, POSTED.header)

    for (const body of [42, 2.5, true, false]) {
      const { sdk, sent } = client()
      const res = await sdk.direct({ method: 'POST', path: VENDOR.path, body })
      assert.ok(res.ok, String(res.err))
      assert.strictEqual(sent[0].body, String(body))
      verify(sent[0])
    }
  })


  test('an untyped body is signed with the type it is sent with', { skip: NO_SCHEME }, async () => {
    const { sdk, sent } = client()
    signingAs(sdk, { ...VENDOR_FORMAT,
      sign: ['', 'method', ' ', 'path', '\n', 'contenttype', '\n', 'nonce', '\n', 'timestamp', ''] })
    // The request reaches the signer untyped, whatever this SDK's default headers say.
    const signing = sdk._utility.fetcher
    sdk._utility.fetcher = (ctx: any, url: string, def: any) => signing(ctx, url, { ...def,
      headers: Object.fromEntries(Object.entries(def.headers).filter(([k]) => !/^content-type$/i.test(k))) })
    const body = new Blob(['{"a":1}'], { type: 'application/vnd.test+json' })
    const res = await sdk.direct({ method: 'POST', path: VENDOR.path, body })
    assert.ok(res.ok, String(res.err))
    const type = sent[0].headers['content-type']
    assert.equal(type, body.type)
    const signed = 'POST ' + VENDOR.path + '\n' + type + '\n' + VENDOR.nonce + '\n' + VENDOR.now
    assert.equal(sent[0].headers.authorization.match(/response="([^"]*)"/)[1],
      createHmac('sha256', VENDOR.secret).update(signed).digest('hex'))
  })


  test('the signing primitive meets RFC 4231 test case 2', async () => {
    const utf8 = (text: string) => new TextEncoder().encode(text)
    for (const digest of ['sha256', 'sha512'] as const) {
      const mac = await hmac(digest, utf8(RFC4231_2.key), utf8(RFC4231_2.data))
      assert.equal(Buffer.from(mac).toString('hex'), RFC4231_2[digest], digest)
    }
  })


  test('a hex key signs as the bytes it spells', { skip: NO_SCHEME }, async () => {
    const headers: string[] = []
    for (const [secret, decode] of [[RFC4231_2.key, 'utf8'], ['4a656665', 'hex']]) {
      const { sdk, sent } = client({ secret })
      signingAs(sdk, { ...VENDOR_FORMAT, decode })
      const res = await sdk.direct({ method: 'GET', path: VENDOR.path })
      assert.ok(res.ok, String(res.err))
      assert.deepEqual(sdk._hmac, { signed: 1, refused: 0 }, decode)
      verify(sent[0], RFC4231_2.key)
      headers.push(sent[0].headers.authorization)
    }
    assert.equal(headers[0], headers[1])
  })


  test('a retry is signed afresh, wherever hmac is activated', { skip: NO_SCHEME || without('retry') },
    async () => {
      const retry = { name: 'retry', active: true, delay: { min: 1 }, jitter: false }
      for (const feature of [[{ name: 'hmac', active: true }, retry], [retry, { name: 'hmac', active: true }]]) {
        const { sdk, sent } = client({ feature, statuses: [503, 200], seam: { now: VENDOR.now } })
        const res = await sdk.direct({ method: 'GET', path: VENDOR.path })
        assert.ok(res.ok, String(res.err))
        assert.equal(sent.length, 2)
        const header = SCHEME.hmac.header
        assert.notEqual(sent[0].headers[header], sent[1].headers[header], 'one signature per attempt')
        if (!NO_VENDOR) {
          assert.notEqual(verify(sent[0]).nonce, verify(sent[1]).nonce)
        }
        assert.deepEqual(sdk._hmac, { signed: 2, refused: 0 })
      }
    })


  test('a redirect on the same origin is signed afresh for its own path', { skip: NO_SCHEME },
    async () => {
      const seen: any[] = []
      const server = createServer((req, res) => {
        seen.push({ url: 'http://' + req.headers.host + req.url, method: req.method, headers: req.headers })
        if ('/first' === req.url) {
          res.writeHead(307, { location: '/second' }).end()
        }
        else {
          res.writeHead(200, { 'content-type': 'application/json' }).end('{"id":"i1"}')
        }
      })
      await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
      try {
        const sdk: any = signingAs(new (SDK as any)(atPath({
          test: { active: false },
          ...credential(VENDOR.id, VENDOR.secret, SCHEME),
          base: 'http://127.0.0.1:' + (server.address() as any).port, path: { prefix: '', suffix: '' },
          auth: { scheme: SCHEME.name },
          feature: { hmac: { active: true } },
        })), VENDOR_FORMAT)
        const res = await sdk.direct({ method: 'GET', path: '/first' })
        assert.ok(res.ok, String(res.err))
        assert.deepEqual(seen.map((req) => new URL(req.url).pathname), ['/first', '/second'])
        assert.notEqual(verify(seen[0]).nonce, verify(seen[1]).nonce)
        assert.deepEqual(sdk._hmac, { signed: 2, refused: 0 })
      }
      finally {
        server.close()
        server.closeAllConnections()
      }
    })


  test("a redirect chain that has left the API's origins is never signed again", { skip: NO_SCHEME },
    async () => {
      const seen: any[] = []
      const listener = (name: string) => createServer((req, res) => {
        seen.push({ name, url: 'http://' + req.headers.host + req.url, method: req.method, headers: req.headers })
        const hop = hops[name + ' ' + req.url]
        if (null != hop) {
          res.writeHead(307, { location: hop() }).end()
        }
        else {
          res.writeHead(200, { 'content-type': 'application/json' }).end('{"id":"i1"}')
        }
      })
      const home = listener('home')
      const away = listener('away')
      const origin = (server: any) => 'http://127.0.0.1:' + server.address().port
      const hops: Record<string, () => string> = {
        'home /first': () => origin(away) + '/second',
        'away /second': () => '/third',
        'away /third': () => origin(home) + '/fourth',
      }
      for (const server of [home, away]) {
        await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
      }
      try {
        const sdk: any = signingAs(new (SDK as any)(atPath({
          test: { active: false },
          ...credential(VENDOR.id, VENDOR.secret, SCHEME),
          base: origin(home), path: { prefix: '', suffix: '' },
          auth: { scheme: SCHEME.name },
          feature: { hmac: { active: true } },
        })), VENDOR_FORMAT)
        const res = await sdk.direct({ method: 'GET', path: '/first' })
        assert.ok(res.ok, String(res.err))
        const route = (req: any) => req.name + ' ' + new URL(req.url).pathname
        assert.deepEqual(seen.map(route), ['home /first', 'away /second', 'away /third', 'home /fourth'])
        verify(seen[0])
        for (const req of seen.slice(1)) {
          assert.equal(req.headers.authorization, undefined, 'signed: ' + route(req))
        }
        assert.deepEqual(sdk._hmac, { signed: 1, refused: 0 })
      }
      finally {
        for (const server of [home, away]) {
          server.close()
          server.closeAllConnections()
        }
      }
    })


  test('a retried write keeps its idempotency key and is signed afresh',
    { skip: NO_SCHEME || without('retry') || without('idempotency') }, async (t) => {
      const write = await usableOp(['create', 'update', 'remove'])
      if (null == write) {
        return t.skip('no write of this SDK completes against a plain 200')
      }
      const { sdk, sent } = client({
        statuses: [503, 200], seam: { now: VENDOR.now },
        feature: [
          { name: 'idempotency', active: true },
          { name: 'retry', active: true, delay: { min: 1 }, jitter: false },
          { name: 'hmac', active: true },
        ],
      })
      await write(sdk)
      assert.equal(sent.length, 2)
      const key = (req: any) => req.headers['Idempotency-Key']
      assert.ok('string' === typeof key(sent[0]) && key(sent[0]) === key(sent[1]), 'one key for both')
      const header = SCHEME.hmac.header
      assert.notEqual(sent[0].headers[header], sent[1].headers[header], 'one signature per attempt')
    })


  test('a response served from the cache is never signed', { skip: NO_SCHEME || without('cache') },
    async () => {
      const { sdk, sent } = client({
        feature: [{ name: 'cache', active: true, ttl: 10000 }, { name: 'hmac', active: true }],
      })
      await sdk.direct({ method: 'GET', path: VENDOR.path })
      await sdk.direct({ method: 'GET', path: VENDOR.path })
      assert.equal(sent.length, 1)
      assert.deepEqual(sdk._hmac, { signed: 1, refused: 0 })
    })


  test('a stream body is refused, naming it, before it is sent', { skip: NO_SCHEME }, async (t) => {
    if (!HASHES) {
      return t.skip("this SDK's hmac scheme does not hash the body")
    }
    const { sdk, sent } = client()
    const body = new Blob([new Uint8Array([1, 2, 3])]).stream()
    const res = await sdk.direct({ method: 'POST', path: VENDOR.path, body })
    assert.equal(res.ok, false)
    assert.equal(res.err.code, 'hmac_body')
    assert.match(res.err.message, /a stream body/)
    assert.equal(sent.length, 0)
    assert.deepEqual(sdk._hmac, { signed: 0, refused: 1 })
  })


  test('the time and nonce options are read in test mode only', { skip: NO_SCHEME }, async () => {
    const first = client()
    const second = client()
    await first.sdk.direct({ method: 'GET', path: VENDOR.path })
    await second.sdk.direct({ method: 'GET', path: VENDOR.path })
    const header = SCHEME.hmac.header
    assert.equal(first.sent[0].headers[header], second.sent[0].headers[header])

    const live = client({ test: false })
    await live.sdk.direct({ method: 'GET', path: VENDOR.path })
    assert.notEqual(live.sent[0].headers[header], first.sent[0].headers[header])
    assert.ok(!live.sent[0].headers[header].includes(VENDOR.nonce))
  })


  test('a test client without its credentials is sent unsigned', { skip: NO_SCHEME }, async () => {
    const { sdk, sent } = client({ id: '', secret: '' })
    assert.ok((await sdk.direct({ method: 'GET', path: VENDOR.path })).ok)
    assert.equal(sent[0].headers[SCHEME.hmac.header], undefined)
    assert.deepEqual(sdk._hmac, { signed: 0, refused: 0 })
  })


  // Switched off by name: an empty map keeps a model default that turns it on.
  // Where the project requires the credential the client is refused; else it
  // sends the request unsigned, and the refusal names the feature.
  test('a live client of the scheme without the feature is refused only where its credential is required',
    { skip: NO_SCHEME }, async () => {
      if (REQUIRED) {
        assert.throws(() => client({ test: false, feature: { hmac: { active: false } } }),
          /hmac_inactive|signs every request/)
        return
      }
      const { sdk, sent } = client({ test: false, feature: { hmac: { active: false } }, statuses: [401] })
      const utility = sdk.utility()
      const point = { parts: [], args: { params: [] }, params: [], alias: {}, transform: {} }
      const ctx = utility.makeContext({ opname: 'list', point }, sdk._rootctx)
      for (const step of [utility.makeSpec, utility.makeRequest, utility.makeResponse]) {
        const out = await step(ctx)
        if (out instanceof Error) throw out
      }
      assert.equal(sent.length, 1)
      assert.equal(sent[0].headers[SCHEME.hmac.header], undefined)
      assert.equal(ctx.result?.status, 401)
      assert.match(String(ctx.result?.err?.message), /: the hmac feature is not active$/)
      console.log('hmac: a client without the feature constructed and its 401 named the feature')
    })


  test('neither a credential nor a signature reaches a diagnostic', { skip: NO_SCHEME }, async () => {
    const CANARY = { id: 'CANARY-ID-r4t7y1u3i9', secret: 'CANARY-SECRET-o2p5a8s1d4' }
    const forms = Object.values(CANARY).flatMap((v) =>
      [v, Buffer.from(v).toString('base64'), encodeURIComponent(v)])
    const records: any[] = []
    const sink = (rec: any) => { records.push(rec) }
    const feature: any = { hmac: { active: true } }
    if (!without('log')) {
      feature.log = { active: true, logger: Object.fromEntries(
        ['trace', 'debug', 'info', 'warn', 'error', 'fatal'].map((level) => [level, sink])) }
    }
    if (!without('debug')) feature.debug = { active: true, trace: true, sink }
    if (!without('audit')) feature.audit = { active: true, sink }
    if (!without('telemetry')) feature.telemetry = { active: true, exporter: sink }

    // Each call is answered once with success and once with a failure.
    const op = await usableOp()
    const { sdk, sent } = client({ ...CANARY, feature, statuses: [200, 401, 200, 401] })
    const results: any[] = []
    for (const call of null == op ? [] : [op, op]) {
      try { results.push(await call(sdk)) } catch (err) { results.push(err) }
    }
    for (const body of [undefined, POSTED.body]) {
      const res = await sdk.direct({ method: null == body ? 'GET' : 'POST', path: VENDOR.path, body })
      results.push(res, res.err)
    }
    console.log('hmac: swept ' + (null == op ? 0 : 2) + ' operation call(s), 2 direct call(s)')

    const header = SCHEME.hmac.header
    assert.ok(0 < sent.length && sent.every((req) => 'string' === typeof req.headers[header]))
    if (null != op && 1 < Object.keys(feature).length) {
      assert.ok(0 < records.length, 'the diagnostics recorded the calls they are swept for')
    }
    const text = (v: any) => inspect(v, { depth: 8 }) + ' ' + JSON.stringify(v ?? null)
    const swept = text([records, results, { ...sdk }])
    for (const value of [...forms, ...sent.map((req) => req.headers[header])]) {
      assert.ok(!swept.includes(value), 'emitted: ' + value)
    }
  })
})
