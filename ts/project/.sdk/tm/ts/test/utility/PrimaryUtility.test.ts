
import { test, describe, before } from 'node:test'
import { equal, deepStrictEqual, ok } from 'node:assert'
import assert from 'node:assert'
import Http from 'node:http'

import {
  makeRunner,
} from '../omni'

import {
  SDK,
  TEST_JSON_FILE,
  atHome,
  atPath,
  keyed,
  pathOf,
  place,
  RAW,
  renamedText,
  translated,
  UNKEYED,
  UNRAW,
} from './index'

import { config } from '../..'
import { OPTSPEC } from '../../dist/Schema'


describe('PrimaryUtility', async () => {

  let spec: any
  let runset: any
  let runsetflags: any
  let client: any
  let utility: any
  let struct: any


  // Ensure ctx has options derived from client when needed.
  function fixctx(ctx: any) {
    if (ctx && ctx.client && null == ctx.options) {
      ctx.options = ctx.client.options()
    }
  }


  const PENDING = new Set([
    'fetcher', 'makeFetchDef', 'makeResult',
    'featureAdd', 'featureHook', 'featureInit',
  ])

  async function runsection(name: string, subject: Function) {
    const section = spec[name]
    ok(null != section,
      `test corpus section '${name}' missing — check the name against .sdk/test/primary/`)
    ok(null != section.basic && Array.isArray(section.basic.set),
      `test corpus section '${name}' has no basic.set list`)
    if (0 === section.basic.set.length && !PENDING.has(name)) {
      throw new Error(
        `test corpus section '${name}' is EMPTY — zero cases would run; ` +
        `add cases, or mark the fixture PENDING in .sdk/test/primary/`)
    }
    return runset(section.basic, subject)
  }


  // What a case that gives no option expects: this SDK's own defaults, which
  // its project may set.
  function defaults(out: any, spec: any): any {
    return Object.fromEntries(Object.entries(out).map(([key, value]) =>
      [key, null != value && 'object' === typeof value ? defaults(value, spec[key]) : spec[key]]))
  }


  // The options a case gives, by id or by a former path, where this SDK sets
  // them, with what makeOptions returns; an error naming an option by a former
  // name names it by today's.
  function translatedCorpus(spec: any) {
    const at = (node: any, keys: string[]) => keys.reduce((n: any, k: string) => n?.[k], node)
    for (const [name, section] of Object.entries<any>(spec)) {
      for (const [key, opts] of Object.entries<any>(section?.DEF?.setup || {})) {
        section.DEF.setup[key] = translated(opts)
      }
      for (const group of Object.values<any>(section || {})) {
        for (const kase of Array.isArray(group?.set) ? group.set : []) {
          for (const keys of [['ctx'], ['in'], ['in', 'config']]) {
            const holder = at(kase, keys)
            if (null != holder?.options && 'object' === typeof holder.options) {
              holder.options = translated(holder.options)
            }
          }
          if ('makeOptions' === name && null != kase.match?.out) {
            const out = translated(kase.match.out)
            const given = { ...kase.in?.config?.options, ...kase.in?.options }
            kase.match.out = 0 === Object.keys(given).length ? defaults(out, OPTSPEC) : out
          }
          if ('string' === typeof kase.err) {
            kase.err = renamedText(kase.err)
          }
        }
      }
    }
  }


  before(async () => {
    const runner = await makeRunner(TEST_JSON_FILE, await SDK.test())
    const run = await runner('primary')

    spec = run.spec
    translatedCorpus(spec)
    runset = run.runset
    runsetflags = run.runsetflags
    client = (run.client as any).sdk
    utility = client.utility()
    struct = utility.struct
  })


  test('exists', () => {
    const fns = [
      'clean', 'done', 'makeError', 'featureAdd', 'featureHook', 'featureInit',
      'fetcher', 'makeFetchDef', 'makeContext', 'makeOptions', 'makeRequest',
      'makeResponse', 'makeResult', 'makePoint', 'makeSpec', 'makeUrl',
      'param', 'prepareAuth', 'prepareBody', 'prepareHeaders', 'prepareMethod',
      'prepareParams', 'preparePath', 'prepareQuery', 'resultBasic',
      'resultBody', 'resultHeaders', 'transformRequest', 'transformResponse',
    ]

    for (const fn of fns) {
      equal('function', typeof utility[fn], fn + ' should be a function')
    }
  })


  test('context-basic', async () => {
    await runsection('makeContext', utility.makeContext)
  })


  test('method-basic', async () => {
    await runsection('prepareMethod', utility.prepareMethod)
  })


  test('headers-basic', async () => {
    await runsection('prepareHeaders', utility.prepareHeaders)
  })


  // Where a client's credential goes, as prepareAuth places it on a blank spec.
  function credential(authClient: any) {
    const ctx: any = {
      utility,
      client: authClient,
      spec: { headers: {}, query: {} },
      error: (code: string, msg: string) => Object.assign(new Error(msg), { code, sdk: 'ProjectName' }),
    }
    try { utility.prepareAuth(ctx) } catch (e) { return null }
    for (const where of ['headers', 'query']) {
      const name = Object.keys(ctx.spec[where] || {})[0]
      if (null != name) return { where, name }
    }
    return null
  }

  // Rename the corpus's `headers` bag to the real container, and the
  // `authorization` key inside it to the real credential name. Applied only
  // to the prepareAuth section, so real header assertions elsewhere are
  // untouched.
  function retarget(node: any, cred: { where: string, name: string }): any {
    if (null == node || 'object' !== typeof node) return node
    if (Array.isArray(node)) return node.map((n) => retarget(n, cred))
    const out: any = {}
    for (const key of Object.keys(node)) {
      if ('headers' === key) {
        const bag: any = {}
        for (const bk of Object.keys(node[key] || {})) {
          bag['authorization' === bk ? cred.name : bk] = retarget(node[key][bk], cred)
        }
        out[cred.where] = bag
      }
      else out[key] = retarget(node[key], cred)
    }
    return out
  }

  // Read from the config, never from a probe: a probe that finds no
  // credential is the regression this section exists to catch.
  test('auth-basic', async (t) => {
    if (null == atHome((config as any).options)?.auth) {
      return t.skip("this SDK's config declares no auth, so it places no credential")
    }

    // The case sends its key as given: a scheme that encodes or signs it cannot.
    const setup = spec.prepareAuth?.DEF?.setup?.a || {}
    const sdkopts = keyed(setup, RAW)
    if (null == sdkopts) {
      return t.skip(undefined === keyed(setup) ? UNKEYED : UNRAW)
    }
    const authClient = SDK.test({}, sdkopts)

    const cred = credential(authClient)
    ok(null != cred, 'prepareAuth placed no credential in headers or query')

    const section = spec.prepareAuth
    const original = section.basic
    if ('headers' !== cred!.where || 'authorization' !== cred!.name) {
      section.basic = retarget(original, cred!)
    }

    try {
      // The client's own option table, scheme and all.
      await runsection('prepareAuth', (ctx: any) => {
        ctx.client = authClient
        return utility.prepareAuth(ctx)
      })
    }
    finally {
      section.basic = original
    }
  })


  test('params-basic', async () => {
    await runsection('prepareParams', utility.prepareParams)
  })


  test('query-basic', async () => {
    await runsection('prepareQuery', utility.prepareQuery)
  })


  test('body-basic', async () => {
    await runsection('prepareBody', (ctx: any) => {
      fixctx(ctx)
      return utility.prepareBody(ctx)
    })
  })


  test('findparam-basic', async () => {
    // The corpus names the parameter; param takes its record.
    await runsection('param', (ctx: any, name: any) => {
      const paramdef = 'string' === typeof name ? { name } : name
      return utility.param(ctx, paramdef)
    })
  })


  test('fullurl-basic', async () => {
    await runsection('makeUrl', utility.makeUrl)
  })


  test('operator-basic', async () => {
    await runsection('operator', (opmap: any) => ({
      entity: opmap.entity || '_',
      name: opmap.name || '_',
      input: opmap.input || '_',
      points: opmap.points || [],
    }))
  })


  test('options-basic', async () => {
    await runsection('makeOptions', (vin: any) => {
      // Test mode, so a case may leave out an option this SDK requires.
      const options = { ...vin.options }
      place(options, pathOf('test.active'), true)
      const ctx = utility.makeContext({ options, config: vin.config })
      ctx.client = client
      ctx.utility = utility
      return utility.makeOptions(ctx)
    })
  })


  test('spec-basic', async () => {
    const sdkopts = spec.makeSpec?.DEF?.setup?.a || {}
    const specClient = SDK.test({}, sdkopts)
    await runsection('makeSpec', (ctx: any) => {
      ctx.client = specClient
      ctx.options = specClient.options()
      return utility.makeSpec(ctx)
    })
  })


  test('reqform-basic', async () => {
    await runsection('transformRequest', utility.transformRequest)
  })


  test('resform-basic', async () => {
    await runsection('transformResponse', utility.transformResponse)
  })


  test('resbasic-basic', async () => {
    await runsection('resultBasic', (ctx: any) => {
      fixctx(ctx)
      return utility.resultBasic(ctx)
    })
  })


  test('resheaders-basic', async () => {
    await runsection('resultHeaders', (ctx: any) => {
      // Convert plain headers map to forEach-based (browser Response API)
      if (ctx.response?.headers && !ctx.response.headers.forEach) {
        const h = ctx.response.headers
        ctx.response.headers = {
          forEach: (cb: any) => Object.entries(h).forEach(([k, v]) => cb(v, k.toLowerCase()))
        }
      }
      return utility.resultHeaders(ctx)
    })
  })


  test('resbody-basic', async () => {
    await runsection('resultBody', async (ctx: any) => {
      if (ctx.response && !ctx.response.json) {
        const body = ctx.response.body
        ctx.response.json = async () => body
      }
      return utility.resultBody(ctx)
    })
  })


  // A codec section a project's corpus has not pulled yet is skipped, as is one
  // for a codec this SDK was generated without: its model has no such point.
  async function runcodec(t: any, name: string, kind: string, codec: string | null,
    subject: Function) {
    const section = spec[name]?.[kind]
    if (null == section) {
      return t.skip(`this project's test.json has no ${name}.${kind} section`)
    }
    if (null != codec && 'function' !== typeof utility.codec?.[codec]) {
      return t.skip(`this SDK was generated without a ${codec} codec`)
    }
    ok(Array.isArray(section.set) && 0 < section.set.length,
      `test corpus section '${name}.${kind}' is EMPTY`)
    return runset(section, subject)
  }


  // `source$` is a source built by binary.bytes, `bytes$` bytes; both latin1.
  function sourced(val: any): any {
    if (null == val || 'object' !== typeof val) return val
    if (Array.isArray(val)) return val.map(sourced)
    if ('string' === typeof val.source$) {
      const data = Buffer.from(val.source$, 'latin1')
      return client.binary.bytes(true === val.blob ?
        new Blob([data], { type: val.type || '' }) : new Uint8Array(data),
      { name: val.name, type: val.type })
    }
    if ('string' === typeof val.bytes$) return new Uint8Array(Buffer.from(val.bytes$, 'latin1'))
    return Object.fromEntries(Object.keys(val).map((k) => [k, sourced(val[k])]))
  }


  async function latin1(body: any): Promise<any> {
    return null == body || 'string' === typeof body ? body : body instanceof Blob ?
      Buffer.from(await body.arrayBuffer()).toString('latin1') :
      Buffer.from(body).toString('latin1')
  }


  for (const kind of ['form', 'multipart', 'raw']) {
    test('body-' + kind, async (t) => {
      const boundary = utility.multipartBoundary
      utility.multipartBoundary = () => 'BOUNDARY'
      try {
        await runcodec(t, 'prepareBody', kind, 'raw' === kind ? null : kind, async (ctx: any) => {
          fixctx(ctx)
          ctx.reqdata = sourced(ctx.reqdata)
          ctx.reqmatch = sourced(ctx.reqmatch)
          ctx.spec = { headers: {} }
          const body = await latin1(utility.prepareBody(ctx))
          const type = ctx.spec.headers['content-type']
          return null == type ? { body } : { type, body }
        })
      }
      finally {
        utility.multipartBoundary = boundary
      }
    })
  }


  test('resbody-raw', async (t) => {
    await runcodec(t, 'resultBody', 'raw', 'raw', async (ctx: any) => {
      ctx.response.body = sourced(ctx.response.body)
      await utility.resultBody(ctx)
      const transfer = ctx.ctrl?.transfer
      if (null != transfer?.bytes) transfer.bytes = await latin1(transfer.bytes)
      return ctx.result
    })
  })


  test('fetchdef-encoded', async (t) => {
    await runcodec(t, 'makeFetchDef', 'encoded', null, async (ctx: any) => {
      ctx.spec.body = sourced(ctx.spec.body)
      ctx.utility = Object.assign(Object.create(utility), { makeUrl: () => ctx.spec.url })
      const fetchdef = utility.makeFetchDef(ctx)
      return { ...fetchdef, body: await latin1(fetchdef.body) }
    })
  })


  test('clean-binary', async (t) => {
    await runcodec(t, 'clean', 'binary', null, (cctx: any, val: any) => {
      const ctx = sourced(cctx)
      return utility.clean(ctx, 'spec$' === val ? ctx.spec : sourced(val))
    })
  })


  // The clean settings a case is written for, whatever this project sets.
  const CLEANING = {
    active: true,
    hint: 0,
    keys: ['key', 'secret', 'token', 'refresh', 'password', 'passwd', 'authorization', 'cookie',
      'credential', 'signature'],
    mask: '[redacted]',
    min: 4,
  }


  // A call that holds what a case says it does: its client's clean settings,
  // the places of its entity's links, the entity's data, and the answer.
  function holding({ clean, links, data, reqdata, result, response }: any): any {
    const { cleancfg } = (SDK as any).test({}, translated({ clean: { ...CLEANING, ...clean } }))._rootctx
    return {
      cleancfg, reqdata, result, response,
      out: {},
      config: { entity: { file: { links } } },
      entity: { name: 'file', _data: data },
    }
  }


  for (const kind of ['text', 'link']) {
    test('clean-' + kind, async (t) => {
      await runcodec(t, 'clean', kind, null, (held: any) => utility.clean(holding(held), held.value))
    })
  }


  // An accepted delete answers 202 with an empty body, which is no body.
  test('resbody-empty', async () => {
    const read = async (res: any) => {
      const reqClient = new (SDK as any)(atPath({
        auth: { active: false },
        base: 'http://localhost:8080',
        system: { fetch: async () => res },
      }))
      const reqUtility = reqClient.utility()
      const ctx = reqUtility.makeContext({
        opname: 'remove',
        spec: {
          alias: {}, base: 'http://localhost/', headers: {}, method: 'DELETE',
          params: {}, path: '/p0', prefix: '', query: {}, suffix: '',
        },
      }, reqClient._rootctx)
      ctx.client = reqClient
      await reqUtility.makeRequest(ctx)
      return reqUtility.resultBody(ctx)
    }

    equal((await read(new Response('', { status: 202 }))).body, undefined)
    deepStrictEqual((await read(new Response('{"a":1}', { status: 200 }))).body, { a: 1 })
  })


  test('request-basic', async () => {
    const mockFetch = async (url: string, init: any) => ({
      status: 200,
      statusText: 'OK',
      headers: { forEach: (cb: any) => { cb('application/json', 'content-type', {}) } },
      json: async () => ({ id: 'res01' }),
      body: 'present',
    })
    const reqClient = new (SDK as any)(atPath({
      auth: { active: false },
      base: 'http://localhost:8080',
      system: { fetch: mockFetch }
    }))
    const reqUtility = reqClient.utility()
    await runsection('makeRequest', async (ctx: any) => {
      ctx.client = reqClient
      ctx.utility = reqUtility
      ctx.options = reqClient.options()
      return reqUtility.makeRequest(ctx)
    })
  })


  test('response-basic', async () => {
    await runsection('makeResponse', async (ctx: any) => {
      fixctx(ctx)
      // Add json() and forEach to response for proper TS handling
      if (ctx.response && !ctx.response.json) {
        const body = ctx.response.body
        ctx.response.json = async () => body
      }
      if (ctx.response?.headers && !ctx.response.headers.forEach) {
        const h = ctx.response.headers
        ctx.response.headers = {
          forEach: (cb: any) => Object.entries(h).forEach(([k, v]) => cb(v, k.toLowerCase()))
        }
      }
      return utility.makeResponse(ctx)
    })
  })


  test('done-basic', async () => {
    await runsection('done', (ctx: any) => {
      fixctx(ctx)
      return utility.done(ctx)
    })
  })


  test('error-basic', async () => {
    await runsection('makeError', (...args: any[]) => {
      const ctx = args[0]
      fixctx(ctx)
      return utility.makeError(...args)
    })
  })


  test('makePoint-basic', async () => {
    await runsection('makePoint', (ctx: any) => utility.makePoint(ctx))
  })


  test('makeFetchDef', () => {
    const ctx = makeFullCtx()
    ctx.spec = {
      base: 'http://localhost:8080',
      prefix: '/api',
      path: 'items/{id}',
      suffix: '',
      params: { id: 'item01' },
      query: {},
      headers: { 'content-type': 'application/json' },
      method: 'GET',
      step: 'start',
      body: undefined,
    } as any

    const fetchdef = utility.makeFetchDef(ctx)
    ok(!(fetchdef instanceof Error), 'should not be error')
    equal(fetchdef.method, 'GET')
    ok(fetchdef.url.includes('/api/items/item01'))
    equal(fetchdef.headers['content-type'], 'application/json')
    ok(null == fetchdef.body)
  })


  test('makeFetchDef-with-body', () => {
    const ctx = makeFullCtx()
    ctx.spec = {
      base: 'http://localhost:8080',
      prefix: '',
      path: 'items',
      suffix: '',
      params: {},
      query: {},
      headers: {},
      method: 'POST',
      step: 'start',
      body: { name: 'test' },
    } as any

    const fetchdef = utility.makeFetchDef(ctx)
    ok(!(fetchdef instanceof Error))
    equal(fetchdef.method, 'POST')
    equal(fetchdef.body, '{"name":"test"}')
  })


  test('makeFetchDef-compact-body', () => {
    const ctx = makeFullCtx()
    const body = { thing: { items: [1, true, { box: 'a  b' }] } }
    ctx.spec = {
      base: 'http://localhost:8080', prefix: '', path: 'items', suffix: '',
      params: {}, query: {}, headers: {}, method: 'POST', step: 'start', body,
    } as any

    const fetchdef = utility.makeFetchDef(ctx)
    ok(!(fetchdef instanceof Error))
    equal(fetchdef.body, '{"thing":{"items":[1,true,{"box":"a  b"}]}}')
    deepStrictEqual(JSON.parse(fetchdef.body), body)

    // A string or bytes on a point that declares no JSON body go as given.
    for (const given of ['{\n  "box": 1\n}', new Uint8Array([123, 10, 32, 32, 125])]) {
      ctx.spec.body = given
      const raw = utility.makeFetchDef(ctx)
      ok(!(raw instanceof Error))
      equal(raw.body, given)
    }
  })


  test('makeFetchDef-number-digits', () => {
    const ctx = makeFullCtx()
    const body = { n: [1234567.89, 0.1234567890123456] }
    ctx.spec = {
      base: 'http://localhost:8080', prefix: '', path: 'items', suffix: '',
      params: {}, query: {}, headers: {}, method: 'POST', step: 'start', body,
    } as any

    const fetchdef = utility.makeFetchDef(ctx)
    ok(!(fetchdef instanceof Error))
    equal(fetchdef.body, '{"n":[1234567.89,0.1234567890123456]}')
    deepStrictEqual(JSON.parse(fetchdef.body), body)
  })


  test('featureAdd', () => {
    const ctx = makeCtx()
    const startLen = client._features.length

    const feature = {
      version: '0.0.1',
      name: 'testfeat',
      active: true,
      init: () => { },
    }

    utility.featureAdd(ctx, feature)
    equal(client._features.length, startLen + 1)
    equal(client._features[client._features.length - 1].name, 'testfeat')
  })


  test('featureHook', () => {
    const ctx = makeCtx()

    let called = false
    client._features = [{
      name: 'hookfeat',
      TestHook: () => { called = true },
    }]

    utility.featureHook(ctx, 'TestHook')
    equal(called, true)
  })


  test('featureInit', () => {
    const ctx = makeCtx()

    let initCalled = false
    const feature: any = {
      name: 'initfeat',
      active: true,
      init: () => { initCalled = true },
    }

    ctx.options.feature.initfeat = { active: true }

    utility.featureInit(ctx, feature)
    equal(initCalled, true)
  })


  test('featureInit-inactive', () => {
    const ctx = makeCtx()

    let initCalled = false
    const feature: any = {
      name: 'nofeat',
      active: false,
      init: () => { initCalled = true },
    }

    ctx.options.feature.nofeat = { active: false }

    utility.featureInit(ctx, feature)
    equal(initCalled, false)
  })


  test('fetcher-live', async () => {
    const calls: any[] = []
    const liveClient = new (SDK as any)(atPath({
      auth: { active: false },
      base: 'http://localhost:8080',
      system: {
        fetch: async (url: string, init: any) => {
          calls.push({ url, init })
          return { status: 200, statusText: 'OK' }
        }
      }
    }))
    const liveUtility = liveClient.utility()
    const ctx = liveUtility.makeContext({ opname: 'load' }, liveClient._rootctx)
    ctx.client = liveClient

    const fetchdef = { method: 'GET', headers: {} }
    const response = await liveUtility.fetcher(ctx, 'http://example.com/test', fetchdef)
    ok(!(response instanceof Error))
    equal(calls.length, 1)
    equal(calls[0].url, 'http://example.com/test')
  })


  test('fetcher-blocked-test-mode', async () => {
    const blockedClient = new (SDK as any)(atPath({
      auth: { active: false },
      base: 'http://localhost:8080',
      system: { fetch: async () => ({}) }
    }))
    blockedClient._mode = 'test'

    const blockedUtility = blockedClient.utility()
    const ctx = blockedUtility.makeContext({ opname: 'load' }, blockedClient._rootctx)
    ctx.client = blockedClient
    const fetchdef = { method: 'GET', headers: {} }

    const result = await blockedUtility.fetcher(ctx, 'http://example.com/test', fetchdef)
    ok(result instanceof Error)
    ok((result as Error).message.includes('mode'))
  })


  // Nothing listens on port 9: a request the guard let through fails there.
  test('fetcher-getonly-guard', async () => {
    const liveClient = new (SDK as any)(atPath({ base: 'http://127.0.0.1:9', auth: { active: false } }))
    const liveUtility = liveClient.utility()
    const ctx = liveUtility.makeContext({ opname: 'create' }, liveClient._rootctx)
    ctx.client = liveClient
    const url = 'http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01'

    const prior = process.env.VOXGIG_GETONLY_GUARD
    process.env.VOXGIG_GETONLY_GUARD = 'TRUE'
    try {
      const refused = await liveUtility.fetcher(ctx, url, { method: 'POST', headers: {} })
      equal(refused?.code, 'fetch_getonly_block')
      ok(refused.message.includes('[GET-ONLY GUARD] blocked POST /planet/p1'), refused.message)
      ok(!refused.message.includes('GUARDKEY01'))

      await assert.rejects(liveUtility.fetcher(ctx, url, { method: 'GET', headers: {} }))
    }
    finally {
      if (undefined === prior) delete process.env.VOXGIG_GETONLY_GUARD
      else process.env.VOXGIG_GETONLY_GUARD = prior
    }
  })


  // A Django route answers its slashless form with a relative Location. The
  // transport follows each hop, and answers a "manual" fetch with the 3xx.
  test('fetcher-redirect', async () => {
    const seen: string[] = []
    const moved: Record<string, [number, string]> = {
      '/redirect/r1': [301, '/redirect/r1/'],
      '/redirect/r1/': [308, 'done'],
    }
    const server = Http.createServer((req: any, res: any) => {
      seen.push(req.url)
      const to = moved[req.url]
      const done = '/redirect/r1/done' === req.url
      res.writeHead(to ? to[0] : done ? 200 : 404, to ? { location: to[1], connection: 'close' } :
        { 'content-type': 'application/json', connection: 'close' })
      res.end(done ? '{"id":"r1"}' : '')
    })
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()))
    const base = 'http://127.0.0.1:' + (server.address() as any).port
    try {
      // A project may start cache for every client, which would answer the second.
      const liveClient = new (SDK as any)(atPath({ base, auth: { active: false }, feature: { cache: { active: false } } }))
      const liveUtility = liveClient.utility()
      const ctx = liveUtility.makeContext({ opname: 'load' }, liveClient._rootctx)
      ctx.client = liveClient

      const res = await liveUtility.fetcher(ctx, base + '/redirect/r1', { method: 'GET', headers: {} })
      equal(res.status, 200)
      deepStrictEqual(await res.json(), { id: 'r1' })
      deepStrictEqual(seen, ['/redirect/r1', '/redirect/r1/', '/redirect/r1/done'])

      const manual = await liveUtility.fetcher(ctx, base + '/redirect/r1',
        { method: 'GET', headers: {}, redirect: 'manual' })
      equal(manual.status, 301)
    }
    finally {
      server.close()
    }
  })


  test('makeError-no-throw', () => {
    const ctx = makeFullCtx()
    ctx.ctrl.throw = false
    ctx.result = { ok: false, resdata: { id: 'safe01' } } as any

    const out = utility.makeError(ctx, ctx.error('test_code', 'test message'))
    deepStrictEqual(out, { id: 'safe01' })
  })


  test('path-basic', async () => {
    // preparePath shipped as an empty `set: []` — every port "passed" it while
    // running zero cases. Now corpus-driven like every other section.
    await runsection('preparePath', (ctx: any) => utility.preparePath(ctx))
  })


  test('clean-corpus', async () => {
    await runsection('clean', (...args: any[]) => utility.clean(args[0], args[1]))
  })


  test('clean', () => {
    const ctx = makeFullCtx()
    const val = { key: 'secret123', name: 'test' }
    const cleaned = utility.clean(ctx, val)
    ok(null != cleaned)
  })


  // Helper functions for manual tests
  function makeCtx(overrides?: any) {
    return utility.makeContext({
      opname: 'load',
      ...overrides,
    }, client._rootctx)
  }


  function makeFullCtx(overrides?: any) {
    const ctx = makeCtx(overrides)
    ctx.point = {
      parts: ['items', '{id}'],
      args: { params: [{ name: 'id', reqd: true }] },
      params: ['id'],
      alias: {},
      select: {},
      active: true,
      relations: [],
      transform: { req: undefined, res: undefined },
    }
    ctx.match = { id: 'item01' }
    ctx.reqmatch = { id: 'item01' }
    return ctx
  }

})
