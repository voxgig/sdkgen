

import { test, describe } from 'node:test'
import { strictEqual, ok, deepStrictEqual, rejects } from 'node:assert'
import { createServer } from 'node:net'

import { ProjectNameSDK, config, stdutil } from '..'
import { DERIVED, OPTION, featureOption, featurePath, option } from '../dist/utility/OptionUtility'
import { binary, itemText } from '../dist/utility/BinaryUtility'
import { plain } from '../dist/utility/PlainUtility'
import { hasFeature } from './feature/harness'
import { atHome, atPath, credential, pathOf, place, walk } from './utility/index'


const struct: any = (stdutil as any).struct

// The project takes no headers or no parameters from its caller.
const SETTLED = ['headers', 'params'].some((id) => true !== (OPTION as any)[id]?.active)


function err(code: string, msg: string): any {
  const e: any = new Error(msg)
  e.sdk = 'ProjectName'
  e.code = code
  return e
}

// Transport-shaped response with a re-readable body + header iterator.
function resp(status: number, data?: any, headers?: Record<string, any>): any {
  const h: Record<string, any> = {}
  for (const k of Object.keys(headers || {})) { h[k.toLowerCase()] = (headers as any)[k] }
  return {
    status,
    statusText: status < 400 ? 'OK' : 'ERR',
    body: 'body',
    json: async () => data,
    headers: {
      get: (k: string) => h[String(k).toLowerCase()],
      forEach: (cb: any) => Object.keys(h).forEach((k) => cb(h[k], k)),
    },
  }
}

function base(over?: any): any {
  return {
    utility: stdutil,
    error: err,
    ctrl: {},
    out: {},
    op: { name: 'load', entity: 'x' },
    ...over,
    ...(undefined === over?.options ? {} : { options: atPath(over.options) }),
  }
}

// A utility view whose fetcher is overridden (for makeRequest tests).
function utilWith(fetcher: any): any {
  return Object.assign(Object.create(stdutil), { fetcher })
}

// An answer whose body counts the times it is let go, offering no reader of it.
function held(status: number): any {
  return {
    status,
    statusText: status < 400 ? 'OK' : 'ERR',
    headers: {},
    body: { released: 0, cancel() { this.released++; return Promise.resolve() } },
  }
}


describe('pipeline:makePoint + makeSpec', () => {

  const allow = { op: ['load', 'list', 'create', 'update', 'remove'],
    method: ['GET', 'PUT', 'POST', 'PATCH', 'DELETE'] }

  test('makePoint rejects a disallowed operation', () => {
    const ctx = base({ op: { name: 'nope', points: [] }, options: { allow: { op: ['load'] } } })
    strictEqual((stdutil as any).makePoint(ctx).code, 'point_op_allow')
  })

  test('makePoint rejects an operation with no endpoints', () => {
    const ctx = base({ op: { name: 'load', points: [] }, options: { allow } })
    strictEqual((stdutil as any).makePoint(ctx).code, 'point_no_points')
  })

  test('makePoint returns the single point', () => {
    const point = { method: 'GET', parts: ['a'] }
    const ctx = base({ op: { name: 'load', points: [point] }, options: { allow } })
    strictEqual((stdutil as any).makePoint(ctx), point)
  })

  test('makePoint short-circuits a feature-supplied point', () => {
    const preset = { method: 'GET' }
    strictEqual((stdutil as any).makePoint(base({ out: { point: preset } })), preset)
  })

  test('an allow list names whole operations, in any case', () => {
    const point = { method: 'GET', parts: ['a'] }
    const op = { name: 'load', points: [point] }
    strictEqual((stdutil as any).makePoint(base({ op, options: { allow: { op: ['reload', 'unload'] } } })).code,
      'point_op_allow')
    strictEqual((stdutil as any).makePoint(base({ op, options: { allow: { op: ['list', ' LOAD'] } } })), point)
  })

  test('an allow list entry may name an action: <entity>.<op>:<action>', () => {
    const plain = { method: 'GET', parts: ['episode', '{id}'], select: { exist: ['id'] } }
    const audio = { method: 'GET', parts: ['episode', '{id}', 'audio'],
      select: { exist: ['id'], $action: 'audio' } }
    const point = (allow: string, reqmatch: any) => (stdutil as any).makePoint(base({
      op: { name: 'load', entity: 'episode', input: 'match', points: [plain, audio] },
      options: { allow: { op: [allow] } },
      reqmatch, match: {},
    }))
    const AUDIO = { $action: 'audio', id: 'e1' }
    strictEqual(point('episode.load:audio', AUDIO), audio)
    strictEqual(point('episode.load:audio', { id: 'e1' }).code, 'point_op_allow')
    strictEqual(point('episode.load:video', AUDIO).code, 'point_op_allow')
    strictEqual(point('episode.load', AUDIO), audio)
    strictEqual(point('load', { id: 'e1' }), plain)
  })

  test('an allow list names whole methods', () => {
    const ctx = base({
      op: { name: 'update', points: [] },
      point: { method: 'pu', parts: ['a'] },
      options: { allow: { method: ['GET', 'PUT'] }, base: 'http://x' },
    })
    strictEqual((stdutil as any).makeSpec(ctx).code, 'spec_method_allow')
  })

  test('makeSpec short-circuits a feature-supplied spec', () => {
    const preset = { method: 'GET' }
    strictEqual((stdutil as any).makeSpec(base({ out: { spec: preset } })), preset)
  })
})


describe('pipeline:direct', () => {

  test('direct and graphql answer a method allow.method refuses with a result map', async () => {
    const sdk = ProjectNameSDK.test({}, atPath({ allow: { method: ['GET'] } }))
    const direct: any = await sdk.direct({ path: '/a', method: 'POST' })
    strictEqual(direct.ok, false)
    strictEqual(direct.err.code, 'spec_method_allow')
    const graphql: any = await sdk.graphql('{ a }')
    strictEqual(graphql.ok, false)
    strictEqual(graphql.err.code, 'spec_method_allow')
  })

  test('an answer whose body direct() does not read is let go once', async () => {
    const shapes: Record<string, number> = {}
    for (const shape of ['no content', 'no reader', 'a null body', 'read']) {
      const answer = held('no content' === shape ? 204 : 200)
      const reader = answer.body
      if ('no content' === shape || 'a null body' === shape) {
        answer.json = async () => ({})
      }
      if ('a null body' === shape) {
        Object.assign(answer, { stream: reader, body: null })
      }
      if ('read' === shape) {
        answer.text = async () => '{}'
      }
      const fetch = async () => answer
      const sdk = new ProjectNameSDK(atPath({
        auth: { active: false }, base: 'http://direct.test/api', system: { fetch },
        // A cache would read the answer itself.
        feature: { cache: { active: false } },
      }))
      const res: any = await sdk.direct({ path: '/thing' })
      strictEqual(res.ok, true, shape + ': ' + res.err?.message)
      shapes[shape] = reader.released
    }
    deepStrictEqual(shapes, { 'no content': 1, 'no reader': 1, 'a null body': 1, read: 0 },
      'the answers were let go ' + JSON.stringify(shapes) + ' time(s)')
  })
})


describe('pipeline:makeResponse', () => {

  test('guards missing spec / response / result', async () => {
    const u = stdutil as any
    strictEqual((await u.makeResponse(base({ spec: null, response: {}, result: {} }))).code, 'response_no_spec')
    strictEqual((await u.makeResponse(base({ spec: {}, response: null, result: {} }))).code, 'response_no_response')
    strictEqual((await u.makeResponse(base({ spec: {}, response: {}, result: null }))).code, 'response_no_result')
  })

  test('a 4xx response sets result.err and copies headers', async () => {
    const ctx = base({ spec: { step: 's' }, response: resp(404, undefined, { 'x-a': '1' }), result: { ok: false } })
    await (stdutil as any).makeResponse(ctx)
    ok(null != ctx.result.err)
    strictEqual(ctx.result.status, 404)
    strictEqual(ctx.result.headers['x-a'], '1')
  })

  test('a 2xx response parses the body and marks ok', async () => {
    const ctx = base({ spec: { step: 's' }, response: resp(200, { v: 1 }), result: { ok: false } })
    await (stdutil as any).makeResponse(ctx)
    strictEqual(ctx.result.ok, true)
    deepStrictEqual(ctx.result.body, { v: 1 })
  })

  test('records to ctrl.explain when explain is on', async () => {
    const ctx = base({ ctrl: { explain: {} }, spec: { step: 's' }, response: resp(200, { v: 2 }), result: { ok: false } })
    await (stdutil as any).makeResponse(ctx)
    ok(null != ctx.ctrl.explain.result)
  })

  test('a body-parse exception is captured on result.err', async () => {
    const throwing = resp(200, undefined)
    throwing.json = async () => { throw new Error('bad json') }
    const ctx = base({ spec: { step: 's' }, response: throwing, result: { ok: false } })
    await (stdutil as any).makeResponse(ctx)
    ok(null != ctx.result.err)
  })

  test('short-circuits when a feature already supplied the response', async () => {
    const preset = resp(299)
    const ctx = base({ out: { response: preset }, spec: {}, response: {}, result: {} })
    strictEqual(await (stdutil as any).makeResponse(ctx), preset)
  })

  // A failed call's answer that offers no reader of its body: no step reads it.
  test('an unread answer to a failed call is let go once', async () => {
    const shapes: Record<string, number> = {}
    for (const shape of ['its own error', 'a failed status', 'read by its json']) {
      const answer = held('its own error' === shape ? 200 : 503)
      if ('its own error' === shape) {
        answer.err = err('own', 'own')
      }
      if ('read by its json' === shape) {
        answer.json = async () => ({})
      }
      const ctx = base({
        utility: utilWith(async () => answer),
        spec: { step: 's', method: 'GET', headers: {} },
        point: { response: { kind: 'its own error' === shape ? 'raw' : 'json' } },
      })
      await (stdutil as any).makeRequest(ctx)
      await (stdutil as any).makeResponse(ctx)
      ok(null != ctx.result.err, shape + ': the call did not fail')
      shapes[shape] = answer.body.released
    }
    deepStrictEqual(shapes, { 'its own error': 1, 'a failed status': 1, 'read by its json': 0 },
      'the answers were let go ' + JSON.stringify(shapes) + ' time(s)')
  })
})


describe('pipeline:makeResult', () => {

  test('guards missing spec / result', () => {
    const u = stdutil as any
    strictEqual(u.makeResult(base({ spec: null, result: {} })).code, 'result_no_spec')
    strictEqual(u.makeResult(base({ spec: {}, result: null })).code, 'result_no_result')
  })

  test('list op wraps resdata into entity instances', () => {
    const made: any[] = []
    const entity = { make: () => ({ _absorb: (d: any) => made.push(d) }) }
    const ctx = base({
      op: { name: 'list', entity: 'x' }, entity,
      spec: { step: 's' }, result: { resdata: [{ a: 1 }, { a: 2 }] },
    })
    const r = (stdutil as any).makeResult(ctx)
    strictEqual(r.resdata.length, 2)
    strictEqual(made.length, 2)
  })

  test('an empty list yields an empty resdata array', () => {
    const ctx = base({ op: { name: 'list', entity: 'x' }, entity: { make: () => ({ _absorb: () => { } }) }, spec: { step: 's' }, result: { resdata: [] } })
    const r = (stdutil as any).makeResult(ctx)
    deepStrictEqual(r.resdata, [])
  })

  test('short-circuits on a preset result', () => {
    const preset = { ok: true }
    strictEqual((stdutil as any).makeResult(base({ out: { result: preset }, spec: {}, result: {} })), preset)
  })
})


// The first entity the client makes that has an operation, whatever this API names it.
function anEntity(client: any, op = 'make'): any {
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client)).sort()) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) { continue }
    try {
      const ent = client[m]()
      if (null != ent && 'function' === typeof ent[op]) { return ent }
    }
    catch (_e) { }
  }
  return null
}

// These records as a list operation's result, shaped by makeResult.
function listed(client: any, ent: any, records: any[]): any[] {
  const utility = client._rootctx.utility
  const ctx = utility.makeContext({ opname: 'list' }, ent._entctx)
  ctx.spec = { step: '' }
  ctx.result = { ok: false, resdata: records }
  return utility.makeResult(ctx).resdata
}

const ITEMS = [{ id: 'item0' }, { id: 'item1' }, { id: 'item2' }]
const isItem = (v: any) => null != v && 'object' === typeof v && /^item\d$/.test(v.id)


describe('pipeline:makeResult holds each listed record once', () => {

  test('each record is one entity on the client utility, with each hook once', (t) => {
    const client: any = ProjectNameSDK.test()
    const ent = anEntity(client)
    if (null == ent) { return t.skip('this SDK has no entity') }

    const utility = client._rootctx.utility
    const fired: string[] = []
    const hook = utility.featureHook
    utility.featureHook = (ctx: any, name: string) => (fired.push(name), hook(ctx, name))
    let copies = 0
    const struct = utility.struct
    utility.struct = { ...struct, clone: (v: any) => (copies += isItem(v) ? 1 : 0, struct.clone(v)) }

    const out = listed(client, ent, ITEMS.map((item) => ({ ...item })))
    const count = (name: string) => fired.filter((f) => name === f).length
    deepStrictEqual([count('PostConstructEntity'), count('SetData'), count('GetData')], [3, 3, 3])
    strictEqual(copies, 3, 'a listed record was copied ' + copies + ' times for 3 records')
    for (const e of out) {
      strictEqual(e._utility, utility)
    }
    deepStrictEqual(out.map((e: any) => e.data()), ITEMS)
  })

  test("an entity's context makes its maps when first read", (t) => {
    const ent = anEntity(ProjectNameSDK.test())
    if (null == ent) { return t.skip('this SDK has no entity') }
    const ctx = ent._entctx
    const own = Object.getOwnPropertyNames(ctx)
    deepStrictEqual(['out', 'data', 'reqdata', 'match', 'reqmatch', 'current']
      .filter((name) => own.includes(name)), [])
    for (const name of ['out', 'data', 'reqdata', 'match', 'reqmatch']) {
      const made = ctx[name]
      deepStrictEqual(made, {})
      strictEqual(ctx[name], made, name + ' is made once')
    }
  })

  test('an entity sees a utility member the client sets after the entity was made', (t) => {
    const client: any = ProjectNameSDK.test()
    const ent = anEntity(client)
    if (null == ent) { return t.skip('this SDK has no entity') }
    const seen: string[] = []
    const utility = client._rootctx.utility
    const hook = utility.featureHook
    utility.featureHook = (ctx: any, name: string) => (seen.push(name), hook(ctx, name))
    ent.data({ id: 'item0' })
    deepStrictEqual(seen, ['SetData', 'GetData'])
  })
})

const SINGLE: Record<string, string> =
  { load: 'GET', create: 'POST', update: 'PUT', patch: 'PATCH', remove: 'DELETE' }

// A client whose every operation takes the test's point and answer. Its hooks
// are the test's alone, so that no feature of the project takes a part.
function driven(text: string, point: any, opts: any = {}): any {
  const sent: any[] = []
  const fetch = async (url: string, fetchdef: any) => {
    out.asked = [url, fetchdef]
    sent.push(fetchdef.body)
    return { status: 200, statusText: 'OK', headers: {}, text: async () => text }
  }
  const client: any = new ProjectNameSDK(atPath({
    base: 'http://h', auth: { active: false }, system: { fetch }, ...opts,
    feature: { retry: { active: false }, cache: { active: false }, ...opts.feature },
  }))
  const out: any = { client, sent, hooks: {}, transforms: 0 }
  let last: any
  const utility = client._rootctx.utility
  const { transform } = utility.struct
  utility.struct = { ...utility.struct, transform: (...args: any[]) => (out.transforms++, transform(...args)) }
  utility.featureHook = (ctx: any, name: string) => {
    if ('PrePoint' === name) {
      last = ctx
      ctx.out.point = { method: SINGLE[ctx.op.name], parts: ['a'], params: [], args: {}, ...point }
    }
    return out.hooks[name]?.(ctx)
  }
  out.ops = Object.keys(SINGLE).filter((op) => null != anEntity(client, op))
  out.run = async (op: string, arg?: any, ctrl?: any) => {
    const ent = anEntity(client, op)
    await ent[op](arg, ctrl)
    return { ent, ctx: last }
  }
  return out
}


describe('pipeline:a transform that is one path', () => {

  // Spaced, so that no copy of the body is this text again.
  const TEXT = '{ "items": { "id": "item0", "b": [1, { "x": null }], "a": 2.5 } }'
  const RECORD = JSON.parse(TEXT).items
  const PATHS = { transform: { req: '`reqdata`', res: '`body.items`' } }
  const NONE = 'this SDK has no such operation'

  test('an entity holds the value itself, and hands out copies', async (t) => {
    const sdk = driven(TEXT, PATHS)
    if (0 === sdk.ops.length) { return t.skip(NONE) }
    for (const op of sdk.ops) {
      const { ent, ctx } = await sdk.run(op, {})
      deepStrictEqual(ctx.result.resdata, RECORD, op)
      strictEqual(ent._data, ctx.result.body.items, op + ' copied the record')
      const given = ent.data()
      given.b[1].x = given.id = 'changed'
      deepStrictEqual(ent.data(), RECORD, op + ': a change to data() reached the entity')
    }
    strictEqual(sdk.transforms, 0)
  })

  test('a path that leads nowhere gives nothing, and a map is shaped', async (t) => {
    const cases: any[] = [
      ['`body.nope`', undefined], ['`body.items.b.1.x`', undefined], ['`body.items.id`', 'item0'],
      [{ id: '`body.items.id`', none: '`body.nope`' }, { id: 'item0' }],
    ]
    for (const [res, want] of cases) {
      const sdk = driven(TEXT, { transform: { req: '`reqdata`', res } })
      if (0 === sdk.ops.length) { return t.skip(NONE) }
      const { ctx } = await sdk.run(sdk.ops[0], {})
      deepStrictEqual(ctx.result.resdata, want)
      strictEqual(0 < sdk.transforms, 'string' !== typeof res, JSON.stringify(res))
    }
  })

  test("a body is a copy of the caller's data, which a hook may write into", async (t) => {
    const sdk = driven(TEXT, PATHS)
    const ops = sdk.ops.filter((op: string) => !['load', 'remove'].includes(op))
    if (0 === ops.length) { return t.skip(NONE) }
    const make = () => ({ name: 'n', list: [{ n: 1.5 }], none: null })
    const data: any = make()
    for (const op of ops) {
      delete sdk.hooks.PreRequest
      await sdk.run(op, data)
      strictEqual(sdk.sent.pop(), '{"name":"n","list":[{"n":1.5}],"none":null}', op)
      sdk.hooks.PreRequest = ({ spec }: any) => { spec.body.list[0].n = spec.body.name = 'hook' }
      await sdk.run(op, data)
      strictEqual(sdk.sent.pop(), '{"name":"hook","list":[{"n":"hook"}],"none":null}', op)
      deepStrictEqual(data, make(), op + ': a hook changed the data of the caller')
    }
    strictEqual(sdk.transforms, 0)
  })

  test('an explain record holds data of its own, with clean off too', async (t) => {
    for (const active of [true, false]) {
      const sdk = driven(TEXT, PATHS, { clean: { active } })
      if (0 === sdk.ops.length) { return t.skip(NONE) }
      const ctrl: any = { explain: {} }
      const { ent } = await sdk.run(sdk.ops[0], {}, ctrl)
      const { body, resdata } = ctrl.explain.result
      deepStrictEqual([body.items, resdata], [RECORD, RECORD])
      body.items.b[1].x = body.items.id = resdata.b[1].x = resdata.id = 'changed'
      deepStrictEqual(ent.data(), RECORD, 'clean ' + active + ': a change to the record reached the entity')
    }
  })

  test('an explain record holds the entities a list gave, with clean off', async (t) => {
    const { client } = driven('{ "items": [{ "id": "item0" }] }', PATHS, { clean: { active: false } })
    const ent = anEntity(client, 'list')
    if (null == ent) { return t.skip(NONE) }
    const ctrl: any = { explain: {} }
    const listed = await ent.list({}, ctrl)
    const { resdata } = ctrl.explain.result
    ok(listed !== resdata && 1 === resdata.length)
    strictEqual(resdata[0], listed[0])
  })

  test('an answer is parsed once: from the server, as a miss and as a hit', async (t) => {
    const parse = t.mock.method(JSON, 'parse')
    const parsed = async (read: () => Promise<any>): Promise<number> => {
      parse.mock.resetCalls()
      const record = await read()
      const count = parse.mock.calls.filter((call) => TEXT === call.arguments[0]).length
      deepStrictEqual(record, RECORD, 'a change made to an answer before it is here')
      record.b[1].x = record.id = 'changed'
      return count
    }
    for (const wrapped of ['', 'cache', 'timeout'].filter((name) => '' === name || hasFeature(name))) {
      const cached = '' !== wrapped && hasFeature('cache')
      const feature = { timeout: { active: 'timeout' === wrapped }, cache: { active: cached, ttl: 10000 } }
      const sdk = driven(TEXT, PATHS, { feature })
      const reads = [async () => (await sdk.client.direct({ path: 'b' })).data.items]
      if (sdk.ops.includes('load')) { reads.push(async () => (await sdk.run('load')).ent._data) }
      for (const read of reads) {
        deepStrictEqual([await parsed(read), await parsed(read), await parsed(read)], [1, 1, 1], wrapped)
      }
      strictEqual(sdk.sent.length, reads.length * (cached ? 1 : 3))
    }
  })
})


describe('pipeline:makeContext', () => {

  test("contexts that share an opmap keep each entity's operation", () => {
    const client: any = ProjectNameSDK.test()
    const opmap = {}
    const resolve = (name: string) => client._rootctx.utility
      .makeContext({ opname: 'list', entity: { name }, opmap }, client._rootctx).op
    const alpha = resolve('alpha')
    deepStrictEqual([alpha.entity, resolve('beta').entity], ['alpha', 'beta'])
    strictEqual(resolve('alpha'), alpha)
  })
})


describe('pipeline:makeRequest', () => {

  test('guards a missing spec', async () => {
    strictEqual((await (stdutil as any).makeRequest(base({ spec: null }))).code, 'request_no_spec')
  })

  test('a null transport result becomes a response error', async () => {
    const ctx = base({ utility: utilWith(async () => null), spec: { step: 's', method: 'GET', headers: {} } })
    const r = await (stdutil as any).makeRequest(ctx)
    ok(null != r.err)
  })

  test('an Error transport result is carried on the response', async () => {
    const boom = err('boom', 'boom')
    const ctx = base({ utility: utilWith(async () => boom), spec: { step: 's', method: 'GET', headers: {} } })
    const r = await (stdutil as any).makeRequest(ctx)
    strictEqual(r.err, boom)
  })

  test('a normal transport response is wrapped', async () => {
    const ctx = base({ utility: utilWith(async () => resp(200, { a: 1 })), spec: { step: 's', method: 'GET', headers: {} } })
    const r = await (stdutil as any).makeRequest(ctx)
    strictEqual(r.status, 200)
  })

  test('records the fetchdef to ctrl.explain', async () => {
    const ctx = base({
      ctrl: { explain: {} },
      utility: utilWith(async () => resp(200, {})),
      spec: { step: 's', method: 'GET', headers: {} },
    })
    await (stdutil as any).makeRequest(ctx)
    ok(null != ctx.ctrl.explain.fetchdef)
  })

  test('the cleaned explain record keeps the body size, never a sensitive field', async () => {
    const FIELD = 'CANARY-PW-j4k8m2n6p0'
    let sent: any = null
    const ctx = base({
      ctrl: { explain: {} },
      utility: utilWith(async (_ctx: any, _url: string, fetchdef: any) => {
        sent = fetchdef.body
        return resp(200, {})
      }),
      spec: { step: 's', method: 'POST', headers: {}, base: 'http://h', prefix: '', suffix: '',
        parts: ['a'], body: { password: FIELD, title: 't' } },
    })
    await (stdutil as any).makeRequest(ctx)
    ctx.ctrl.explain.spec = ctx.spec
    ctx.result.ok = true
    ;(stdutil as any).done(ctx)
    const fetchdef = ctx.ctrl.explain.fetchdef
    ok('string' === typeof sent && sent.includes(FIELD), 'the transport was not handed the field')
    ok(!JSON.stringify(ctx.ctrl.explain).includes(FIELD), 'the explain record carries the field')
    strictEqual(fetchdef.bodySize, sent.length)
    ok(!('body' in fetchdef), 'the explain record keeps the body')
    strictEqual(fetchdef.method, 'POST')
  })

  test('a fetchdef error surfaces as a response error', async () => {
    const u = Object.assign(Object.create(stdutil), {
      makeFetchDef: () => err('fetchdef_boom', 'boom'),
    })
    const ctx = base({ utility: u, spec: { step: 's', method: 'GET', headers: {} } })
    const r = await (stdutil as any).makeRequest(ctx)
    ok(null != r.err)
  })

  test('short-circuits a feature-supplied request', async () => {
    const preset = resp(201)
    strictEqual(await (stdutil as any).makeRequest(base({ out: { request: preset }, spec: {} })), preset)
  })
})


describe('pipeline:makeFetchDef', () => {

  test('guards a missing spec', () => {
    strictEqual((stdutil as any).makeFetchDef(base({ spec: null })).code, 'fetchdef_no_spec')
  })

  test('serialises an object body to JSON and inits a missing result', () => {
    const ctx = base({
      result: null,
      spec: { step: 's', method: 'POST', headers: {}, base: 'http://h', prefix: '', suffix: '', parts: ['a'], body: { x: 1 } },
    })
    const fd = (stdutil as any).makeFetchDef(ctx)
    strictEqual(typeof fd.body, 'string')
    ok(fd.url.includes('http://h'))
    ok(null != ctx.result) // result was lazily created
  })

  // The headers a request goes out with: the call's own, or else the client's.
  const sent = (method: string, body?: any, call?: any) => {
    const ctx = base({
      ctrl: { headers: call },
      spec: { base: 'http://h', path: 'a', method, body, headers: { ...(call || { 'content-type': 'application/json' }) } },
    })
    return (stdutil as any).makeFetchDef(ctx).headers
  }

  test('a write or a DELETE without a body states no content type', () => {
    for (const method of ['POST', 'PUT', 'PATCH', 'DELETE']) {
      deepStrictEqual(sent(method), {}, method)
    }
  })

  test('a DELETE without a body keeps the content type its call passes', () => {
    deepStrictEqual(sent('DELETE', undefined, { 'Content-Type': 'text/plain' }), { 'Content-Type': 'text/plain' })
  })

  test('a DELETE with a body keeps the content type of the client, as a GET or a HEAD does without one', () => {
    deepStrictEqual(sent('DELETE', { x: 1 }), { 'content-type': 'application/json' })
    deepStrictEqual(sent('GET'), { 'content-type': 'application/json' })
    deepStrictEqual(sent('HEAD'), { 'content-type': 'application/json' })
  })
})


describe('pipeline:makeUrl', () => {

  // With no origin in the base, a path that starts with // names a host.
  test('a followed link is sent as written, and names no host', () => {
    for (const [at, path, url] of [
      ['http://h', '/v1//a', 'http://h/v1//a'],
      ['http://h', '//other.test/a', 'http://h//other.test/a'],
      ['', '//other.test/a', '/other.test/a'],
    ]) {
      const spec = { base: at, path, params: {}, query: {}, followed: true }
      strictEqual((stdutil as any).makeUrl(base({ result: {}, spec })), url)
    }
  })

  test('the parameters follow the query a path holds, and its fragment ends the URL', () => {
    const asked = (path: string, query?: any): any => {
      const result: any = {}
      const spec = { base: 'http://h', path, params: { id: 'u1' }, query: query || {}, authquery: ['api_key'] }
      const url = (stdutil as any).makeUrl(base({ result, spec }))
      ok(!('api_key' in (result.resmatch || {})))
      return url
    }
    strictEqual(asked('/x?page=2'), 'http://h/x?page=2')
    strictEqual(asked('/x?page=2', { size: 5 }), 'http://h/x?page=2&size=5')
    strictEqual(asked('/x?page=2', { api_key: 'KEY01' }), 'http://h/x?page=2&api_key=KEY01')
    strictEqual(asked('/x?page=2#top', { size: 5 }), 'http://h/x?page=2&size=5#top')
    strictEqual(asked('/x?', { size: 5 }), 'http://h/x?size=5')
    strictEqual(asked('/x/?next=https://a/b'), 'http://h/x/?next=https://a/b')
    strictEqual(asked('/x/{id}?user={id}'), 'http://h/x/u1?user=u1')
    strictEqual(asked('/x?user={name}').code, 'url_param_missing')
  })
})


describe('pipeline:makeError + done', () => {

  test('done returns resdata on success', () => {
    strictEqual((stdutil as any).done(base({ result: { ok: true, resdata: 42 } })), 42)
  })

  test('done throws the error when not ok', () => {
    let threw = false
    try { (stdutil as any).done(base({ result: { ok: false } })) }
    catch (e: any) { threw = true }
    strictEqual(threw, true)
  })

  test('done cleans ctrl.explain on success', () => {
    const ctx = base({ ctrl: { explain: { result: { err: 'x' } } }, result: { ok: true, resdata: 7 } })
    strictEqual((stdutil as any).done(ctx), 7)
  })

  test('makeError returns resdata instead of throwing when ctrl.throw is false', () => {
    const ctx = base({ ctrl: { throw: false }, result: { ok: false, resdata: 'fallback' } })
    strictEqual((stdutil as any).makeError(ctx), 'fallback')
  })

  test('makeError records to ctrl.explain', () => {
    const ctx = base({ ctrl: { throw: false, explain: {} }, result: { ok: false } })
    ;(stdutil as any).makeError(ctx)
    ok(null != ctx.ctrl.explain.err)
  })
})


describe('pipeline:featureAdd ordering', () => {

  function client() { return { _features: [{ name: 'a' }, { name: 'b' }] } as any }

  test('appends by default', () => {
    const c = client()
    ;(stdutil as any).featureAdd({ client: c, utility: stdutil }, { name: 'z', _options: {} })
    strictEqual(c._features.map((f: any) => f.name).join(','), 'a,b,z')
  })

  test('__before__ inserts ahead of the named feature', () => {
    const c = client()
    ;(stdutil as any).featureAdd({ client: c, utility: stdutil }, { name: 'z', _options: { __before__: 'b' } })
    strictEqual(c._features.map((f: any) => f.name).join(','), 'a,z,b')
  })

  test('__after__ inserts behind the named feature', () => {
    const c = client()
    ;(stdutil as any).featureAdd({ client: c, utility: stdutil }, { name: 'z', _options: { __after__: 'a' } })
    strictEqual(c._features.map((f: any) => f.name).join(','), 'a,z,b')
  })

  test('__replace__ swaps the named feature', () => {
    const c = client()
    ;(stdutil as any).featureAdd({ client: c, utility: stdutil }, { name: 'z', _options: { __replace__: 'a' } })
    strictEqual(c._features.map((f: any) => f.name).join(','), 'z,b')
  })
})


describe('pipeline:feature order', () => {

  // The config declares each feature named here, and the server the options
  // name: makeOptions refuses any other. The order is of the active ones, as
  // the constructor reads it: an option filled in names its feature too.
  function resolve(feature: any) {
    const options = atPath({ feature })
    const servers = [{ name: walk(options, pathOf('server.name')), url: 'https://order.example.test' }]
    const config = { options: {}, servers, feature: { cache: {}, metrics: {}, retry: {}, test: {} } }
    const ctx = { utility: stdutil, options, config } as any
    const o = atHome((stdutil as any).makeOptions(ctx))
    const order = option(ctx, DERIVED.featureorder)
      .filter((name: string) => true === featureOption(ctx, name, 'active'))
    return { o, order: order.join(',') }
  }

  test('map form is ordered test-first (test is the base transport)', () => {
    const { order } = resolve({ metrics: { active: true }, test: { active: true } })
    strictEqual(order, 'test,metrics')
  })

  test('array form preserves the explicit developer-specified order', () => {
    const { o, order } = resolve([{ name: 'metrics', active: true }, { name: 'test', active: true }])
    strictEqual(order, 'metrics,test')
    // the array is normalized to a map for merge/init, opts preserved
    strictEqual(o.feature.metrics.active, true)
    strictEqual(o.feature.test.active, true)
  })

  test('map form with no test orders names deterministically', () => {
    const { order } = resolve({ retry: { active: true }, cache: { active: true } })
    strictEqual(order, 'cache,retry')
  })
})


describe('pipeline:makeOptions', () => {

  test('clients built from one options object keep its maps and see its edits', () => {
    const probe = { x: 1 }
    const testopts = { entity: { probe } }
    const at = pathOf('feature.test')
    const options: any = {}
    place(options, at, testopts)
    place(options, pathOf('feature.test.active'), true)

    const first = new ProjectNameSDK(options)
    strictEqual(walk(options, at), testopts)
    strictEqual(testopts.entity.probe, probe)

    probe.x = 2
    const second = new ProjectNameSDK(options)
    strictEqual(walk(second.options(), at).entity.probe.x, 2)
    strictEqual(walk(first.options(), at).entity.probe.x, 1)
  })

  test('a config option does not reach the caller\'s maps', () => {
    const given = { headers: { a: '1' }, test: { active: true } }
    const options: any = atPath(given)
    const ctx = { utility: stdutil, options,
      config: { options: atPath({ headers: { b: '5' } }) } } as any
    const o = atHome((stdutil as any).makeOptions(ctx))
    strictEqual(o.headers.a, '1')
    strictEqual(o.headers.b, '5')
    deepStrictEqual(options, atPath(given))
  })
})


// A cookie credential as prepareAuth writes it: `<scheme>=K` for the probe
// key, with no scheme prefix and nothing else in the bag.
const COOKIE_PAIR = /^[^=;]+=K$/


// A first set of several schemes places each where the API declares it, and
// takes no auth.prefix.
const SEVERAL = 1 < (((config as any).sets || [])[0]?.scheme?.length ?? 1) ?
  'the first set of this SDK sends several schemes, each placed where the API declares it' : false


describe('pipeline:prepareAuth', { skip: SEVERAL }, () => {

  // The first scheme decides what goes out: a key or a token as it is, HTTP
  // Basic the user and password joined and base64-encoded (RFC 7617).
  const BASIC = 'basic' === ((config as any).schemes || [])[0]?.kind
  const b64 = (s: string) => Buffer.from(s).toString('base64')
  const sent = (key: string, pass?: string) => BASIC ? b64(key + ':' + (pass ?? '')) : key

  function authCtx(options: any, spec: any) {
    return base({ client: { options: () => atPath(options) }, spec, config })
  }

  function bags(): any {
    return { headers: {} as any, query: {} as any }
  }

  // Run prepareAuth with both containers present and see which one the
  // generated utility writes to, and under what name. Null means this SDK
  // places no credential at all — a public API — which the cases below then
  // assert instead.

  // `pair` is the `<scheme>=` lead-in of a COOKIE credential, which rides the
  // header bag under the key `cookie` rather than taking a header of its own.
  function probe(options: any) {
    const ctx = authCtx(options, bags())
    ;(stdutil as any).prepareAuth(ctx)
    for (const where of ['headers', 'query'] as const) {
      const name = Object.keys(ctx.spec[where] as any)[0]
      if (null == name) continue
      const value = ctx.spec[where][name]
      const pair = COOKIE_PAIR.test(String(value)) && 'cookie' === name && 'headers' === where
        ? String(value).slice(0, -1)
        : ''
      return { where, name, value, pair }
    }
    return null
  }

  const CRED = probe({ ...credential('K'), auth: { prefix: 'Bearer' } })

  // Every credential this SDK could place: each slot its scheme binds set, so
  // something lands unless the API is public.
  const ANY = probe({ ...credential('K', 'S'), auth: { prefix: 'Bearer' } })

  function placed(options: any, seed?: any) {
    const spec: any = bags()
    // Seed what prepareAuth would have written: CRED.pair is the `<scheme>=`
    // lead-in for a cookie and '' for a header or query credential.
    if (null != CRED && null != seed) spec[CRED.where][CRED.name] = CRED.pair + seed
    const ctx = authCtx(options, spec)
    ;(stdutil as any).prepareAuth(ctx)
    return null == CRED ? undefined : ctx.spec[CRED.where][CRED.name]
  }

  test('guards a missing spec', () => {
    strictEqual((stdutil as any).prepareAuth(authCtx({ auth: { prefix: '' }, ...credential('K') }, null)).code,
      'auth_no_spec')
  })

  // Without this the cases below cannot fail for an SDK whose credential the
  // probe misses: every one of them takes the public-API path instead.
  test('the probe finds the credential this SDK places', () => {
    strictEqual(null != CRED, null != ANY)
    // A primary scheme that takes options and does not sign places a credential.
    const first = ((config as any).schemes || [])[0]
    if (null != first && 'hmac' !== first.kind && 0 < (first.needs || []).length) {
      ok(null != CRED, 'the probe found no credential the ' + first.kind + ' scheme places')
    }
  })

  test('the credential is placed where this API puts it', () => {
    if (null == CRED) {
      // A public API places nothing, and that is the whole assertion.
      strictEqual(placed({ ...credential('K'), auth: { prefix: 'Bearer' } }), undefined)
      return
    }
    ok('headers' === CRED.where || 'query' === CRED.where)
    if ('' !== CRED.pair) {
      // A cookie credential is a `<scheme>=<key>` pair, and the scheme name
      // leaves no room for the option's prefix.
      ok(COOKIE_PAIR.test(String(CRED.value)), String(CRED.value))
      return
    }
    // A header credential is prefix-joined; a query credential is the raw
    // key, because a query parameter has nowhere to put a scheme name.
    strictEqual(CRED.value, 'headers' === CRED.where ? 'Bearer ' + sent('K') : 'K')
  })

  test('a raw credential (empty prefix) goes in as-is', () => {
    const raw = null == CRED ? undefined : CRED.pair + sent('K')
    strictEqual(placed({ ...credential('K'), auth: { prefix: '' } }), raw)
  })

  // Where no credential is placed, what holds the scheme's name is the caller's and goes out.
  const left = null == CRED ? undefined : CRED.pair + 'stale'

  test('an empty credential places none', () => {
    strictEqual(placed({ ...credential(''), auth: { prefix: 'Bearer' } }, 'stale'), left)
  })

  test('auth switched off places no credential', () => {
    strictEqual(placed({ ...credential('K'), auth: { active: false } }, 'stale'), left)
  })

  test('a missing credential option places no credential', () => {
    strictEqual(placed({ auth: { prefix: 'Bearer' } }, 'stale'), left)
  })

  // A header's name has no case, the header that holds the cookies included; a
  // cookie's and a query parameter's name has one. A query argument gives way.
  test('a credential replaces the caller\'s under its name, and what a call passes stays', () => {
    if (null == CRED) return
    const cookie = '' !== CRED.pair
    const name = cookie ? CRED.pair.slice(0, -1) : CRED.name
    const upper = name.toUpperCase() === name ? name.toLowerCase() : name.toUpperCase()
    const kind = cookie ? 'cookie' : 'query' === CRED.where ? 'query' : 'header'
    const raw = { ...credential('K'), auth: { prefix: '' } }
    const seeded: any = {
      header: { 'x-other': '1', [upper]: 'stale' },
      cookie: { Cookie: 'other=1; ' + upper + '=2; ' + name + '=stale' },
      query: { other: '1', [upper]: '2', [name]: 'stale' },
    }[kind]
    const wanted: any = {
      header: { 'x-other': '1', [name]: sent('K') },
      cookie: { cookie: 'other=1; ' + upper + '=2; ' + name + '=K' },
      query: { other: '1', [upper]: '2', [name]: 'K' },
    }[kind]
    const point = { args: { [kind]: [{ name: 'own', orig: name }] } }
    for (const [given, want] of [[{}, wanted], [{ own: 'stale' }, 'query' === kind ? wanted : seeded]]) {
      const ctx = authCtx(raw, { ...bags(), [CRED.where]: { ...seeded } })
      ;(stdutil as any).prepareAuth(Object.assign(ctx, { point, reqmatch: given }))
      deepStrictEqual(ctx.spec[CRED.where], want)
    }
  })

  // HTTP Basic joins the user with a password, which may be empty (RFC 7617):
  // Lob documents its key as the user with a blank password.
  test('HTTP Basic sends the user with a blank password', () => {
    if (!BASIC) return
    ok(null != CRED, 'the probe found no credential this SDK\'s HTTP Basic scheme places')
    if ('headers' !== CRED.where || '' !== CRED.pair) return
    const basic = { prefix: 'Basic' }
    strictEqual(placed({ ...credential('K', 'S'), auth: basic }), 'Basic ' + b64('K:S'))
    strictEqual(placed({ ...credential('K'), auth: basic }), 'Basic ' + b64('K:'))
    strictEqual(placed({ ...credential('K', ''), auth: basic }), 'Basic ' + b64('K:'))
    strictEqual(placed({ ...credential('', 'S'), auth: basic }, 'stale'), 'stale')
  })
})


describe('pipeline:prepareQuery', () => {

  // The generated config lists path parameters as args.params. A match field
  // that fills the path must not be sent again as a query parameter, which a
  // strict server rejects.
  test('a path parameter stays out of the query', () => {
    const point = { args: { params: [{ name: 'id', kind: 'param' }] } }
    const ctx = base({ point, reqmatch: { id: 'i1', q: 'x' } })
    deepStrictEqual((stdutil as any).prepareQuery(ctx), { q: 'x' })
  })

  test('an action is never a query parameter', () => {
    const ctx = base({ point: { args: { params: [] } }, reqmatch: { $action: 'go', q: 'x' } })
    deepStrictEqual((stdutil as any).prepareQuery(ctx), { q: 'x' })
  })

  // A query argument's orig is the name the API definition gives it, which
  // the model may have renamed for the caller.
  test('a query argument goes out under its orig', () => {
    const point = { args: { query: [{ name: 'item_id', orig: 'itemIds', kind: 'query' }] } }
    const ctx = base({ point, reqmatch: { item_id: ['i1'], q: 'x' } })
    deepStrictEqual((stdutil as any).prepareQuery(ctx), { itemIds: ['i1'], q: 'x' })
  })
})


describe('pipeline:prepareBody', () => {

  // What the generated config holds for an update whose definition declares no body.
  const POINT = {
    method: 'PUT', parts: ['thing', '{id}', 'seen'], params: ['id'],
    args: {
      params: [{ name: 'id', orig: 'id', kind: 'param' }],
      header: [{ name: 'trace', orig: 'X-Trace', kind: 'header' }],
      query: [{ name: 'full', orig: 'full', kind: 'query' }],
      path: [{ name: 'id' }],
    },
    transform: { req: '`reqdata`', res: '`body`' },
    body: { kind: 'none' },
  }

  const spec = (data: any, call?: any) => {
    const ctx = base({
      op: { name: 'update', entity: 'x', input: 'data' }, point: POINT, reqdata: data,
      ctrl: { headers: call },
      spec: { base: 'http://h', path: 'a', method: 'PUT', headers: { ...(call || { 'content-type': 'application/json' }) } },
    })
    const params = (stdutil as any).prepareParams(ctx)
    const body = ctx.spec.body = (stdutil as any).prepareBody(ctx)
    return { params, body, headers: (stdutil as any).makeFetchDef(ctx).headers }
  }

  test('an operation that declares no body sends its arguments without one', () => {
    deepStrictEqual(spec({ id: 't1', trace: 'a1', full: true }),
      { params: { id: 't1' }, body: undefined, headers: {} })
  })

  test('without a body, the content type a call passes itself stays', () => {
    deepStrictEqual(spec({ id: 't1' }, { 'Content-Type': 'text/plain' }),
      { params: { id: 't1' }, body: undefined, headers: { 'Content-Type': 'text/plain' } })
  })

  test('a name beyond the arguments is sent as the body', () => {
    deepStrictEqual(spec({ id: 't1', trace: 'a1', note: 'n' }),
      { params: { id: 't1' }, body: { note: 'n' }, headers: { 'content-type': 'application/json' } })
  })
})


describe('pipeline:result helpers', () => {

  test('resultHeaders with no forEach yields an empty map', () => {
    const ctx = base({ response: { headers: {} }, result: {} })
    ;(stdutil as any).resultHeaders(ctx)
    deepStrictEqual(ctx.result.headers, {})
  })

  test('resultBody skips parsing when the body is null', async () => {
    const ctx = base({ response: { json: async () => ({ a: 1 }), body: null }, result: {} })
    await (stdutil as any).resultBody(ctx)
    strictEqual(ctx.result.body, undefined)
  })

  test("resultBody reads a file point's JSON error past a byte-order mark", async () => {
    const ctx = base({
      point: { response: { kind: 'raw', binary: true } },
      response: { body: '\uFEFF{"id":"e1"}' },
      result: { status: 422 },
    })
    await (stdutil as any).resultBody(ctx)
    deepStrictEqual(ctx.result.body, { id: 'e1' })
  })

  // The agent and the body preview may carry a registered value; the body is
  // cleaned before the bound so a split value cannot leave its prefix.
  test('resultBody masks a registered value in the agent and across the preview bound', async () => {
    const secret = 'PIPELINE-SECRET-a1b2c3d4e5f6'
    const text = 'x'.repeat(150) + secret + 'y'.repeat(100)
    const ctx = base({
      cleancfg: { active: true, keys: [], values: [], mask: '[redacted]', hint: 0, min: 4 },
      spec: { headers: { 'user-agent': 'Probe ' + secret } },
      response: { body: 'body', json: async () => { throw Object.assign(new SyntaxError('bad json'), { text }) } },
      result: { status: 200, headers: { 'content-type': 'text/html' } },
    })
    ;(stdutil as any).cleanAdd(ctx, secret)
    await (stdutil as any).resultBody(ctx)
    const message = String(ctx.result.err.message)
    strictEqual(ctx.result.err.code, 'response_content_type')
    ok(message.includes('user-agent Probe [redacted]'), message)
    ok(message.includes('body: ' + 'x'.repeat(150) + '[redacted]'), message)
    ok(!message.includes(secret.slice(0, 8)), message)
  })
})


// A transport may answer with its `json` alone, as the README's does.
describe('pipeline:an answer and its body', () => {

  const ITEM = { id: 'mock01' }
  const NONE = [true, undefined, undefined]
  const EMPTY = { headers: { get: () => '0', forEach: (each: any) => each('0', 'content-length') } }
  const bad = () => { throw new SyntaxError('no json') }
  const cut = () => { throw new TypeError('terminated') }

  // What operations and then raw requests make of an answer, and how often its
  // json was called.
  const read = async (more: any, json: () => any, feature?: any): Promise<any[]> => {
    let calls = 0
    const fetch = async () => ({
      status: 200, statusText: 'OK', headers: {}, json: async () => { calls++; return json() }, ...more,
    })
    // A project may start retry or the cache for every client.
    const client: any = new ProjectNameSDK(atPath({
      base: 'http://h', auth: { active: false }, system: { fetch },
      feature: { retry: { active: false }, cache: { active: false }, ...feature },
    }))
    const utility = client._utility
    const seen: any[] = []
    for (let n = 0; n < 2; n++) {
      const ctx = utility.makeContext({ opname: 'load' }, client._rootctx)
      ctx.spec = { step: 's', method: 'GET', headers: {}, base: 'http://h', prefix: '', suffix: '', parts: ['a'] }
      await utility.makeRequest(ctx)
      await utility.makeResponse(ctx)
      seen.push([ctx.result.ok, ctx.result.body, ctx.result.err?.code])
    }
    for (let n = 0; n < 2; n++) {
      const res = await client.direct({ path: 'b' })
      strictEqual(res.status, more.status ?? 200)
      seen.push([res.ok, res.data, res.err?.code])
    }
    return [seen, calls]
  }

  // Each answer, its json, what a request makes of it, and the calls of json
  // without the cache and with it.
  const cases: [string, any, () => any, any[], number, number][] = [
    ['one that names no body is read by its json', {}, () => ITEM, [true, ITEM, undefined], 4, 2],
    ['a text of its own is read past a byte-order mark', { text: async () => '\uFEFF{"id":"mock01"}' }, bad,
      [true, ITEM, undefined], 0, 0],
    ['a null body is no content', { body: null }, () => ITEM, NONE, 0, 0],
    ['a 204 that names no body has no content', { status: 204 }, () => ITEM, NONE, 0, 0],
    ['nor has an answer of no length', EMPTY, () => ITEM, NONE, 0, 0],
    ['a json that fails is an error', {}, bad, [false, undefined, 'response_json_invalid'], 4, 4],
    ['a json that fails to read its body', {}, cut, [false, undefined, 'response_body_read'], 4, 4],
    ['an HTTP failure stays the error', { status: 500 }, bad, [false, undefined, 'request_status'], 4, 4],
    ['an HTTP failure whose body is cut off', { status: 500 }, cut, [false, undefined, 'request_status'], 4, 4],
    ['an HTTP failure that names a body', { status: 500, body: 'x' }, bad, [false, undefined, 'request_status'], 4, 4],
  ]

  for (const [name, more, json, want, calls, cached] of cases) {
    test(name, async () => {
      deepStrictEqual(await read(more, json), [[want, want, want, want], calls])
    })
    test(name + ', with the cache', { skip: !hasFeature('cache') }, async () => {
      deepStrictEqual(await read(more, json, { cache: { active: true, ttl: 10000 } }),
        [[want, want, want, want], cached])
    })
  }
})


// A connection that ends in the middle of an answer.
describe('pipeline:an answer that breaks off', () => {

  const LINES = 'data: one\n\n'.repeat(40)
  const RECORD = { id: 'mock01', title: 'x'.repeat(300) }
  const KINDS: Record<string, [string, string, any, any]> = {
    'a JSON answer': ['application/json', JSON.stringify(RECORD), undefined, RECORD],
    'an event stream': ['text/event-stream', LINES, undefined, { $body: LINES }],
    // Only an SDK with an operation that answers a text carries its reader.
    ...('function' !== typeof (stdutil as any).codec?.raw ? {} :
      { 'a declared text': ['text/csv', LINES, { kind: 'raw', media: 'text/csv' }, { $body: LINES }] }),
  }

  const half = (data: Buffer) => data.subarray(0, data.length >> 1)
  const chunk = (data: Buffer) =>
    Buffer.concat([Buffer.from(data.length.toString(16) + '\r\n'), data, Buffer.from('\r\n')])

  // The header that says where a body ends, and what is sent of it.
  const FORMS: Record<string, (data: Buffer) => [string, Buffer]> = {
    'at its end': (data) => ['Content-Length: ' + data.length, data],
    'short of its length': (data) => ['Content-Length: ' + data.length, half(data)],
    'between two chunks': (data) => ['Transfer-Encoding: chunked', chunk(half(data))],
    'inside a chunk': (data) => ['Transfer-Encoding: chunked', half(chunk(data))],
  }

  for (const [kind, [type, text, response, body]] of Object.entries(KINDS)) {
    for (const [form, sent] of Object.entries(FORMS)) {
      test(kind + ' that ends ' + form, async () => {
        const [end, data] = sent(Buffer.from(text))
        const server = createServer((socket) => {
          socket.on('error', () => { })
          socket.once('data', () => {
            socket.write('HTTP/1.1 200 OK\r\nContent-Type: ' + type + '\r\n' + end + '\r\n\r\n')
            socket.end(data)
          })
        })
        await new Promise<void>((resolve) => { server.listen(0, '127.0.0.1', resolve) })
        try {
          const at = 'http://127.0.0.1:' + (server.address() as any).port
          // A project may start retry or the cache for every client.
          const client: any = new ProjectNameSDK(atPath({
            base: at, auth: { active: false }, feature: { retry: { active: false }, cache: { active: false } },
          }))
          const utility = client._utility
          const ctx = utility.makeContext({ opname: 'load' }, client._rootctx)
          ctx.point = { response: response ?? { kind: 'json' } }
          ctx.spec = { step: 's', method: 'GET', headers: {}, base: at, prefix: '', suffix: '', parts: ['a'] }
          await utility.makeRequest(ctx)
          await utility.makeResponse(ctx)
          const whole = 'at its end' === form
          deepStrictEqual([ctx.result.ok, ctx.result.err?.code, whole ? ctx.result.body : undefined],
            [whole, whole ? undefined : 'response_body_read', whole ? body : undefined])
          if (!whole) {
            const res = await client.direct({ path: 'a' })
            deepStrictEqual([res.ok, res.err?.code], [false, 'response_body_read'])
          }
        }
        finally {
          server.close()
        }
      })
    }
  }
})


// A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
describe('pipeline:the method of a direct request', () => {

  const METHODS = ['HEAD', 'OPTIONS', 'PURGE']

  const asked = async (method: string): Promise<any> => {
    const server = createServer((socket) => {
      socket.on('error', () => { })
      socket.once('data', (data) => {
        const heard = String(data).split(' ')[0]
        socket.end('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nX-Asked: ' +
          heard + '\r\n\r\n' + ('HEAD' === heard ? '' : '{"id":"e1"}'))
      })
    })
    await new Promise<void>((resolve) => { server.listen(0, '127.0.0.1', resolve) })
    try {
      const client: any = new ProjectNameSDK(atPath({
        base: 'http://127.0.0.1:' + (server.address() as any).port, auth: { active: false }, allow: { method: METHODS },
        feature: { retry: { active: false }, cache: { active: false } },
      }))
      return await client.direct({ path: 'a', method })
    }
    finally {
      server.close()
    }
  }

  for (const method of METHODS) {
    test(method + ' goes out as it is', async () => {
      const res = await asked(method)
      deepStrictEqual([res.ok, res.status, res.headers.get('x-asked'), res.data],
        [true, 200, method, 'HEAD' === method ? undefined : { id: 'e1' }])
    })
  }

  test('one the client does not allow is refused, by the names it does', async () => {
    const res = await asked('TRACE')
    deepStrictEqual([res.ok, res.err.code, res.err.message.includes('"HEAD,OPTIONS,PURGE"')],
      [false, 'spec_method_allow', true])
  })
})


// The code of a refused call, and what it says of the value.
const refusal = (err: any): [any, string] =>
  [err?.code, String(err?.message).replace(/^.*(?=the value of )/s, '')]

// Values that all hold one another, along more ways than a walk could take.
const linked = (): any => {
  const all = Array.from({ length: 40 }, (): any => ({}))
  all.forEach((one) => { one.near = all.slice() })
  return all[0]
}


// A call's arguments may come in the types JavaScript has beyond JSON's own.
describe('pipeline:what a call passes', () => {

  const DAY = '2026-01-02T03:04:05.000Z'
  const FORMS = 'function' === typeof Headers && 'function' === typeof URLSearchParams

  test('a value is read as the one JSON has for it', () => {
    const given: any = {
      day: new Date(DAY), url: new URL('http://h/x'), tags: new Set(['a', 'b']), many: 7n,
      rates: new Map<any, any>([['EUR', 1], [2, new Set([3])]]), deep: [{ at: new Date(DAY) }],
      text: Object('t'), record: { toJSON: () => ({ id: new Set([1]) }) },
      entity: { toJSON: () => ({ id: 'e1', 'voxgig$entity': 'Planet' }) },
    }
    deepStrictEqual(plain(given), {
      day: DAY, url: 'http://h/x', tags: ['a', 'b'], many: 7, rates: { EUR: 1, 2: [3] },
      deep: [{ at: DAY }], text: 't', record: { id: [1] }, entity: { id: 'e1' },
    })
  })

  test('a toJSON is given the name its value stands under', () => {
    const own = { toJSON: (name: string) => 'at ' + name }
    const given = { a: own, b: [own, own], c: { a: own } }
    deepStrictEqual(plain(given), JSON.parse(JSON.stringify(given)))
  })

  test('a value that needs no change, bytes and a stream stay the same object', () => {
    const bytes = new Uint8Array([1])
    const stream = new ReadableStream()
    const given = { a: 1, b: [{ c: null }], bytes, stream, none: undefined }
    strictEqual(plain(given), given)
    const changed = plain({ bytes, stream, at: new Date(DAY) })
    deepStrictEqual([changed.bytes === bytes, changed.stream === stream, changed.at], [true, true, DAY])
  })

  test('a key of __proto__ stays a key', () => {
    const out = plain(new Map<string, any>([['__proto__', { x: 1 }], ['a', new Set([1])]]))
    deepStrictEqual([Object.keys(out), ({} as any).x], [['__proto__', 'a'], undefined])
  })

  test('an operation reads its match and its data so', () => {
    const ctx = (stdutil as any).makeContext({
      opname: 'update', reqdata: { due: new Date(DAY) }, reqmatch: { id: new Set(['a']) },
    }, base())
    deepStrictEqual([ctx.reqdata, ctx.reqmatch], [{ due: DAY }, { id: ['a'] }])
  })

  const sent = (body: any) => (stdutil as any).makeFetchDef(base({
    spec: { base: 'http://h', path: 'a', method: 'POST', body, headers: { 'content-type': 'application/json' } },
  }))

  test('a body of them is written as JSON, numbers as a list and every digit of a bigint', () => {
    strictEqual(sent({ rates: new Map([['a', 1]]), nums: new Float32Array([1, 0.5]) }).body,
      '{"rates":{"a":1},"nums":[1,0.5]}')
    if ('function' === typeof (JSON as any).rawJSON) {
      strictEqual(sent({ id: 1234567890123456789n }).body, '{"id":1234567890123456789}')
    }
  })

  test('a body with a value JSON has no form for is refused, and the error names the place', () => {
    const loop: any = { n: 1 }
    loop.self = loop
    const file = binary.bytes('hi')
    for (const [body, want] of [
      [{ items: [{ v: loop }] }, 'the value of "items.0.v.self" has no JSON form (a circular reference)'],
      [{ list: [file] }, 'the value of "list.0" has no JSON form (BinarySource)'],
      [{ file: new Blob(['hi']) }, 'the value of "file" has no JSON form (Blob)'],
      [file, 'the value has no JSON form (BinarySource)'],
      [() => 1, 'the value has no JSON form (Function)'],
      [Symbol('x'), 'the value has no JSON form (Symbol)'],
      [{ name: Promise.resolve('hi') }, 'the value of "name" has no JSON form (Promise)'],
      [{ list: [new globalThis.Response('hi')] }, 'the value of "list.0" has no JSON form (Response)'],
      [{ s: new Blob(['hi']).stream() }, 'the value of "s" has no JSON form (ReadableStream)'],
      [{ b: new ArrayBuffer(1) }, 'the value of "b" has no JSON form (ArrayBuffer)'],
      [new globalThis.Response('hi'), 'the value has no JSON form (Response)'],
    ] as [any, string][]) {
      const refused = sent(body)
      deepStrictEqual([refused.code, refused.message.includes(want)], ['request_body_encode', true], want)
    }
  })

  test('each of many objects that hold each other is read once', async () => {
    const want = 'the value of "near.0" has no JSON form (a circular reference)'
    const start = Date.now()
    ok(sent(linked()).message.includes(want))
    const sdk = driven('{}', { transform: { req: '`reqdata`' } })
    // A hook can set such a body as well.
    let set = false
    sdk.hooks.PreRequest = (ctx: any) => { if (set) { ctx.spec.body = linked() } }
    for (const op of sdk.ops.filter((name: string) => ['create', 'update', 'patch'].includes(name))) {
      for (set of [false, true]) {
        await rejects(sdk.run(op, set ? {} : linked()), (err: any) => {
          deepStrictEqual([err.code, err.message.includes(want)], ['request_body_encode', true], op)
          return true
        })
      }
    }
    ok(Date.now() - start < 5000)
  })

  test('what a hook sets is read as what a call passes', async (t) => {
    const at = new Date(DAY)
    const text = encodeURIComponent(DAY)
    const places: [string, string, (ctx: any, val: any) => void, string][] = [
      ['create', 'PreSpec', (ctx, val) => { ctx.reqdata = val }, `{"v":"${DAY}","w":[1,2]}`],
      ['load', 'PreSpec', (ctx, val) => { ctx.reqmatch = val }, `?v=${text}&w=1&w=2`],
      ['load', 'PreRequest', (ctx, val) => { ctx.spec.query = val }, `?v=${text}&w=1&w=2`],
      ['load', 'PreRequest', (ctx, val) => { ctx.spec.params = val; ctx.spec.path += '/{v}/{w}' }, `/${text}/1,2`],
      ['load', 'PreSpec', (ctx, val) => { ctx.ctrl.headers = val }, ` ${DAY} 1,2`],
      ['load', 'PreRequest', (ctx, val) => { ctx.spec.headers = val }, ` ${DAY} 1,2`],
      ['load', 'PreSpec', (ctx, val) => {
        ctx.point.args = { header: [{ name: 'v' }], cookie: [{ name: 'w' }] }
        ctx.reqmatch = val
      }, ` ${DAY} undefined w=1; w=2`],
    ]
    const sdk = driven('{}', { transform: { req: '`reqdata`' } })
    const known = places.filter(([op]) => sdk.ops.includes(op))
    if (0 === known.length) { return t.skip('this SDK has no such operation') }
    for (const [op, stage, set, want] of known) {
      let val: any = { v: at, w: new Set([1, 2]) }
      sdk.hooks = { [stage]: (ctx: any) => set(ctx, val) }
      await sdk.run(op, {})
      const [url, { body, headers }] = sdk.asked
      const sent = `${url} ${body} ${headers.v} ${headers.w} ${headers.cookie}`
      ok(sent.includes(want), sent)

      val = { v: linked(), w: 1 }
      const start = Date.now()
      await rejects(sdk.run(op, {}, { explain: { on: true } }), 'create' === op ?
        /"v\.near\.0" has no JSON form \(a circular reference\)/ :
        /the value of "v\.near\.0" has no text \(a circular reference\)/)
      ok(Date.now() - start < 5000, `${op} ${set}`)
    }
  })

  test('a form goes to the transport as it is, under the type the transport states', { skip: !FORMS }, () => {
    const form = new URLSearchParams('a=1')
    const def = sent(form)
    deepStrictEqual([def.body === form, def.headers], [true, {}])
  })

  // What a direct call sends: the URL, a header and the error's code.
  const asked = async (args: any, opts?: any): Promise<any> => {
    let out: any = undefined
    const client: any = new ProjectNameSDK(atPath({
      base: 'http://direct.test', auth: { active: false },
      system: { fetch: async (url: any, def: any) => { out = [url, def.headers['x-a']]; return resp(200, {}) } },
      feature: { cache: { active: false } }, ...opts,
    }))
    const res = await client.direct(args)
    return res.err?.code ?? out
  }

  test('a direct call takes its headers, query and parameters in any form that holds names', { skip: !FORMS }, async () => {
    const wanted = await asked({ path: 'x/{id}', headers: { 'x-a': 'one' }, query: { q: [1, 2] }, params: { id: 7 } })
    deepStrictEqual([wanted[0].endsWith('x/7?q=1&q=2'), wanted[1]], [true, 'one'])
    for (const [headers, query, params] of [
      [new Headers({ 'X-A': 'one' }), new URLSearchParams('q=1&q=2'), new Map([['id', 7]])],
      [new Map([['x-a', 'one']]), [['q', 1], ['q', 2]], [['id', 7]]],
      [[['x-a', 'one']], 'q=1&q=2', new Map([['id', 7n]])],
      [{ 'x-a': 'one' }, '?q=1&q=2', { id: 7 }],
    ]) {
      deepStrictEqual(await asked({ path: 'x/{id}', headers, query, params }), wanted)
      deepStrictEqual(await asked({ path: 'x/{id}', ctrl: { headers }, query, params }), wanted)
    }
  })

  test('a null in a list or a map of the query goes out empty, and a null alone is not sent', async () => {
    const [url] = await asked({ path: 'x', query: { m: { a: 1, b: null }, q: ['a', null, 'b'], z: null } })
    ok(url.endsWith('x?a=1&b=&q=a&q=&q=b'), url)
  })

  test('a list or a map in a path goes out in the simple style, and an empty one fills nothing', async () => {
    const routes: [any, string][] = [[['a', 'b c'], 'a,b%20c'], [new Set([1, 2]), '1,2'],
      [{ r: 1, g: true, n: null }, 'g,true,r,1'], ['a,b', 'a%2Cb']]
    for (const [id, route] of routes) {
      const [url] = await asked({ path: 'x/{id}', params: { id } })
      ok(url.endsWith('x/' + route), url)
    }
    strictEqual(await asked({ path: 'x/{id}', params: { id: [] } }), 'url_param_missing')
  })

  // A double holds 2 ** 53 and the number after it as one.
  test('a number goes out as JavaScript writes it', async () => {
    const texts: [any, string][] = [[12345678.9, '12345678.9'], [0.0005, '0.0005'], [0.00005, '0.00005'],
      [0.000001, '0.000001'], [0.0000005, '5e-7'], [-0.0000000015, '-1.5e-9'],
      [1767225600.123456, '1767225600.123456'], [0.1 + 0.2, '0.30000000000000004'], [2.0, '2'], [-0, '0'],
      [1e20, '100000000000000000000'], [123456789012345680000, '123456789012345680000'], [1e21, '1e+21'],
      [1.5e300, '1.5e+300'], [BigInt('9007199254740993'), '9007199254740993']]
    for (const [given, text] of texts) {
      const sent = encodeURIComponent(text)
      const [url, header] = await asked({ path: 'x/{id}', params: { id: given }, query: { q: [given, 1] }, headers: { 'x-a': given } })
      const { cookie } = (stdutil as any).prepareHeaders(base({
        reqmatch: { sid: given }, point: { args: { cookie: [{ name: 'sid', orig: 'sid', kind: 'cookie' }] } },
      }))
      deepStrictEqual([url.slice(url.indexOf('x/')), header, cookie, itemText(given)],
        [`x/${sent}?q=${sent}&q=1`, text, `sid=${sent}`, text])
    }
  })

  const cookies = (val: any) => (stdutil as any).prepareHeaders(base({
    reqmatch: { q: val }, point: { args: { cookie: [{ name: 'q', orig: 'q', kind: 'cookie' }] } },
  })).cookie

  // Such are the numbers of other libraries, whose JSON may be hex or a map.
  class Own { constructor(readonly low: number | bigint) { } toString() { return String(this.low) } }
  class Hidden { #low: number; constructor(low: number) { this.#low = low } toString() { return String(this.#low) } }
  class Handle { readFile() { return 1 } }
  class Hexed extends Own { toJSON() { return this.low.toString(16) } }
  class Typed extends Own { toJSON() { return { hex: this.low.toString(16) } } }
  class Digits extends Array { toString() { return [...this].join('') } }
  class Day { toISOString() { return DAY } toJSON() { return DAY } toString() { return 'the day' } }

  test('an object with a text of its own is that text in a path, a header and a cookie, not in a body', async () => {
    const forms: [any, string, string, string][] = [
      [new Own(123), '123', 'low=123', '{"low":123}'], [new Hexed(123), '123', 'q=123', '"7b"'],
      [new Typed(123), '123', 'hex=7b', '{"hex":"7b"}'], [Digits.from([1, 2, 3]), '123', 'q=1&q=2&q=3', '[1,2,3]'],
      [new Own(7n), '7', 'low=7', '{"low":7}'], [new Hidden(7), '7', 'q=7', '{}'],
      [new Day(), DAY, 'q=' + encodeURIComponent(DAY), '"' + DAY + '"'],
      [Buffer.from('ab'), 'ab', '0=97&1=98', '{"type":"Buffer","data":[97,98]}'],
      [new URLSearchParams('a=1&b=2'), 'a=1&b=2', 'a=1&b=2', '{"a":"1","b":"2"}'],
    ]
    for (const [given, text, query, body] of forms) {
      const [url, header] = await asked({
        path: 'x/{id}', params: { id: given }, query: { q: given }, headers: { 'x-a': [given, 1] },
      })
      deepStrictEqual([url.slice(url.indexOf('x/')), header, cookies(given), sent({ v: given }).body],
        [`x/${encodeURIComponent(text)}?${query}`, text + ',1', 'q=' + encodeURIComponent(text), `{"v":${body}}`])
    }
    const query = async (val: any) => [await asked({ path: 'x', query: { q: val } })].flat()[0]
    strictEqual(await query({ low: 5, toString() { return 'five' } }), 'http://direct.test/x?low=5')
    strictEqual(await query(Object.assign(new Own(5), { call: () => 1 })), 'request_param_encode')
  })

  test('an operation puts that text in its path, and what such an object holds in its body', async (t) => {
    const point = {
      parts: ['a', '{id}'], args: { params: [{ name: 'id', orig: 'id', reqd: true }] }, transform: { req: '`reqdata`' },
    }
    const sdk = driven('{}', point, { params: { id: new Own(9) } })
    if (0 === sdk.ops.length) { return t.skip('this SDK has no such operation') }
    for (const op of sdk.ops) {
      const writes = ['create', 'update', 'patch'].includes(op)
      await sdk.run(op, { id: new Hexed(123), n: new Hexed(10) })
      deepStrictEqual([sdk.asked[0], sdk.asked[1].body],
        writes ? ['http://h/a/123', '{"id":"7b","n":"a"}'] : ['http://h/a/123?n=10', undefined], op)
      await sdk.run(op, {})
      strictEqual(sdk.asked[0], 'http://h/a/9', op)
      const ent = anEntity(sdk.client, op)
      ent.match({ id: new Hexed(5) })
      await ent[op]({})
      strictEqual(sdk.asked[0], 'http://h/a/5', op + ' with an entity\'s own match')
    }
  })

  test('a GraphQL argument is that text, and an input object holds what such an object does', async (t) => {
    const point = {
      kind: 'graphql', method: 'POST', parts: [],
      args: { params: [{ name: 'id', orig: 'id', reqd: true }, { name: 'line', orig: 'line' }] },
      transform: { req: '`reqdata`' },
      graphql: {
        doc: 'doc', vars: [
          { name: 'noteId', from: 'id' }, { name: 'line', from: 'line', json: true }, { name: 'input', from: '' }],
      },
    }
    const sdk = driven('{"data":{}}', point)
    if (0 === sdk.ops.length) { return t.skip('this SDK has no such operation') }
    for (const op of sdk.ops) {
      await sdk.run(op, { id: new Typed(9), line: new Own(1), n: new Hexed(10) })
      deepStrictEqual(JSON.parse(sdk.asked[1].body),
        { query: 'doc', variables: { noteId: '9', line: { low: 1 }, input: { n: 'a' } } }, op)
    }
  })

  test('a GraphQL variable is the call\'s, else the entity\'s own, and else it is left out', () => {
    const vars = ['id', 'after', ''].map((from) => ({ name: from || 'input', from }))
    const ctx = base({
      op: { name: 'update', entity: 'x', input: 'data' }, reqdata: { title: 'T' }, data: { id: 'i1', title: 'S' },
      point: { args: { params: [{ name: 'id' }, { name: 'after' }] }, graphql: { doc: 'doc', vars } },
    })
    deepStrictEqual((stdutil as any).graphqlBody(ctx), { query: 'doc', variables: { id: 'i1', input: { title: 'T' } } })
  })

  test('a header goes out as text, whatever the call gives', async () => {
    const texts: [any, string][] = [[5, '5'], [2.5, '2.5'], [false, 'false'], [['a', 1], 'a,1'],
      [{ a: 1 }, 'a,1'], [new Date(DAY), DAY]]
    for (const [given, text] of texts) {
      strictEqual((await asked({ path: 'x', headers: { 'x-a': given } }))[1], text)
    }
    const headers = (stdutil as any).prepareHeaders(base({
      ctrl: { headers: { Cookie: ['a=1', 'b=2'] } }, reqmatch: { tags: ['a', 'b'] },
      point: { args: { header: [{ name: 'tags', orig: 'X-Tags', kind: 'header' }] } },
    }))
    deepStrictEqual([headers.Cookie, headers['x-tags']], ['a=1; b=2', 'a,b'])
  })

  // What has no text, with where in it that is and what the error calls it.
  const textless = (): [any, string, string][] => {
    const ring: any = { n: 1 }
    ring.self = ring
    const list: any[] = []
    list.push(list)
    return [
      [() => 1, '', 'Function'], [async () => 1, '', 'AsyncFunction'], [Symbol('s'), '', 'Symbol'],
      [binary.bytes('hi'), '', 'BinarySource'], [new Blob(['hi']), '', 'Blob'],
      [ring, '.self', 'a circular reference'], [list, '.0', 'a circular reference'],
      [[1, () => 1], '.1', 'Function'], [{ a: Symbol('s') }, '.a', 'Symbol'], [[ring], '.0.self', 'a circular reference'],
      [{ a: [{ b: () => 1 }] }, '.a.0.b', 'Function'], [new Set([new Map([['k', binary.bytes('hi')]])]), '.0.k', 'BinarySource'],
      [Promise.resolve(1), '', 'Promise'], [{ a: [new globalThis.Response('hi')] }, '.a.0', 'Response'],
    ]
  }

  test('a raw request refuses a value that has no text, and names its place', async () => {
    let calls = 0
    const client: any = new ProjectNameSDK(atPath({
      base: 'http://direct.test', auth: { active: false },
      system: { fetch: async () => { calls++; return resp(200, {}) } }, feature: { cache: { active: false } },
    }))
    for (const [val, at, kind] of textless()) {
      for (const args of [{ path: 'x/{v}', params: { v: val } }, { query: { q: 1, v: val } },
        { headers: { v: val } }, { ctrl: { headers: { v: val } } }]) {
        const want = ['request_param_encode', `the value of "v${at}" has no text (${kind})`]
        const res = await client.direct({ path: 'x', ...args })
        deepStrictEqual([res.ok, ...refusal(res.err)], [false, ...want])
        deepStrictEqual(refusal(await client.prepare({ path: 'x', ...args })), want)
      }
    }
    strictEqual(calls, 0)
  })

  test('so does an operation, under the name the call gives the argument', async (t) => {
    const arg = (name: string) => [{ name, orig: 'X-' + name, reqd: false }]
    const point = {
      parts: ['a', '{id}'], transform: { req: '`reqdata`' }, args: {
        params: [{ name: 'id', orig: 'id' }], query: arg('filter'), header: arg('trace'), cookie: arg('sid'),
      },
    }
    const sdk = driven('{}', point)
    if (0 === sdk.ops.length) { return t.skip('this SDK has no such operation') }
    for (const op of sdk.ops) {
      for (const [val, at, kind] of textless()) {
        const refused = (name: string) => (err: any) => {
          deepStrictEqual(refusal(err), ['request_param_encode', `the value of "${name}${at}" has no text (${kind})`], op)
          return true
        }
        for (const name of ['id', 'filter', 'trace', 'sid']) {
          // A file source given as an argument is refused earlier, as one in any field that is not binary.
          await rejects(sdk.run(op, { id: 'i1', [name]: val }),
            ['BinarySource', 'Blob'].includes(kind) ? { code: 'binary_source_refused' } : refused(name))
        }
        await rejects(sdk.run(op, { id: 'i1' }, { headers: { 'x-a': val } }), refused('x-a'))
        // An entity keeps a copy of its match, which holds no symbol.
        if ('Symbol' !== kind) {
          const ent = anEntity(sdk.client, op)
          ent.match({ id: val })
          await rejects(ent[op]({}), refused('id'))
        }
        for (const kind of ['params', 'query', 'headers']) {
          sdk.hooks = { PreRequest: (ctx: any) => { ctx.spec[kind] = { ...ctx.spec[kind], v: val } } }
          await rejects(sdk.run(op, { id: 'i1' }), refused('v'))
        }
        sdk.hooks = {}
      }
    }
    deepStrictEqual(sdk.sent, [])
  })

  test('a whole argument given without its await is refused by name', async (t) => {
    const sdk = driven('{}', { transform: { req: '`reqdata`' } })
    if (0 === sdk.ops.length) { return t.skip('this SDK has no such operation') }
    for (const op of sdk.ops) {
      const whole = ['create', 'update', 'patch'].includes(op) ? 'data' : 'match'
      for (const [name, args] of [[whole, [Promise.resolve({ id: 'i1' })]],
        ['headers', [{ id: 'i1' }, { headers: Promise.resolve({ 'x-a': 'one' }) }]]] as [string, any[]][]) {
        await rejects(sdk.run(op, ...args), (err) => {
          deepStrictEqual(refusal(err), ['request_param_encode', `the value of "${name}" has no text (Promise)`], op)
          return true
        })
      }
    }
    deepStrictEqual(sdk.sent, [])
  })

  test('test mode refuses it too, and retry does not repeat it', async (t) => {
    const waits: number[] = []
    const feature = {
      test: { active: true }, cache: { active: hasFeature('cache') },
      retry: { active: hasFeature('retry'), sleep: (ms: number) => { waits.push(ms) } },
    }
    const sdk = driven('{}', { transform: { req: '`reqdata`' } }, { feature })
    const ops = sdk.ops.filter((op: string) => ['load', 'remove'].includes(op))
    if (0 === ops.length) { return t.skip('this SDK has no such operation') }
    for (const op of ops) {
      await rejects(sdk.run(op, { q: () => 1 }), (err: any) => {
        deepStrictEqual(refusal(err), ['request_param_encode', 'the value of "q" has no text (Function)'], op)
        return true
      })
      deepStrictEqual([waits, sdk.client._retry, sdk.client._cache], [[], undefined, undefined])
    }
  })

  test('a list or a map inside another goes out as its JSON text', async () => {
    const own = new Own(5)
    const texts: [any, string[], string][] = [
      [{ a: { b: 1 } }, ['a', '{"b":1}'], 'a={"b":1}'],
      [[{ a: 1 }, 2], ['{"a":1}', '2'], 'q={"a":1}&q=2'],
      [[[1, 2], [3]], ['[1,2]', '[3]'], 'q=[1,2]&q=[3]'],
      [{ a: [1, 2] }, ['a', '[1,2]'], 'a=[1,2]'],
      [[[], {}], ['[]', '{}'], 'q=[]&q={}'],
      [[{ t: 'a"b, c', n: null, d: new Date(DAY) }], [`{"t":"a\\"b, c","n":null,"d":"${DAY}"}`],
        `q={"t":"a\\"b, c","n":null,"d":"${DAY}"}`],
      [new Map([['a', new Set([own])]]), ['a', '[{"low":5}]'], 'a=[{"low":5}]'],
      [[own, 2], ['5', '2'], 'q=5&q=2'], [{ a: new Typed(5) }, ['a', '5'], 'a=5'],
    ]
    for (const [given, items, query] of texts) {
      const [url, header] = await asked({ path: 'x/{id}', params: { id: given }, query: { q: given }, headers: { 'x-a': given } })
      const pairs = query.split('&').map((pair) => pair.split('=').map(encodeURIComponent).join('='))
      deepStrictEqual([url.slice(url.indexOf('x/')), header, cookies(given)],
        [`x/${items.map(encodeURIComponent).join(',')}?${pairs.join('&')}`, items.join(','), pairs.join('; ')])
    }
  })

  // The query of a request whose one argument is declared so, or the error's message.
  const queryOf = (arg: any, val: any) => {
    const point = { args: { query: [{ name: 'q', orig: 'q', ...arg }] } }
    const made = (stdutil as any).makeFetchDef(base({
      point, spec: { base: 'http://h', path: 'a', params: {}, headers: {}, query: { q: val } },
    }))
    return made.message ?? made.url.replace(/^[^?]*./, '')
  }

  test('it does so under every style of a query', () => {
    const [map, list] = ['{"b":1}', '[1,2]'].map(encodeURIComponent)
    const given = { a: { b: 1 }, c: [1, 2] }
    strictEqual(queryOf({ style: 'form', explode: false }, given), `q=a,${map},c,${list}`)
    strictEqual(queryOf({}, given), `a=${map}&c=${list}`)
    for (const [style, sep] of [['form', ','], ['spaceDelimited', '%20'], ['pipeDelimited', '%7C'], ['tabDelimited', '%09']]) {
      strictEqual(queryOf({ style, explode: false }, [{ b: 1 }, [1, 2], 3]), `q=${[map, list, 3].join(sep)}`)
    }
  })

  test('under deepObject a list of plain values in a map is its items, with commas between them', () => {
    const texts: [any, string][] = [[[500, 1000], '500,1000'], [['Brand', 'a, b'], 'Brand,a, b'], [[1, null, true], '1,true'],
      [[new Own(5), new Day()], '5,' + DAY], [null, '']]
    for (const [val, text] of texts) {
      strictEqual(queryOf({ style: 'deepObject' }, { a: val, z: 1 }), `q%5Ba%5D=${encodeURIComponent(text)}&q%5Bz%5D=1`)
    }
    for (const none of [[], [null]]) {
      strictEqual(queryOf({ style: 'deepObject' }, { a: none, z: 1 }), 'q%5Bz%5D=1')
    }
    strictEqual(queryOf({ style: 'deepObject' }, { a: [1, () => 1] }), 'the value of "q.a.1" has no text (Function)')
  })

  // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
  const BRACKETS: [any, string, string?][] = [
    ['x y', 'q=x y'], [{ b: 1, 'c d': 'x y' }, 'q[b]=1&q[c d]=x y'], [{ b: { d: { e: true }, c: 2 } }, 'q[b][d][e]=true&q[b][c]=2'],
    [['x y', 2, true], 'q[]=x y&q[]=2&q[]=true'], [[{ b: 'p', c: 2 }, { b: 'r' }], 'q[0][b]=p&q[0][c]=2&q[1][b]=r'],
    [[1, { b: 2 }, 'c'], 'q[0]=1&q[1][b]=2&q[2]=c'], [[[1, 2], [3]], 'q[0][]=1&q[0][]=2&q[1][]=3'],
    [{ b: [1, 'x y'] }, 'q[b][]=1&q[b][]=x y', 'q[b]=1,x y'], [{ b: { c: [1, 2] } }, 'q[b][c][]=1&q[b][c][]=2'],
    [{ b: [{ c: 1, d: [2, 3] }, 4] }, 'q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4'],
    [{ b: [[1], 2] }, 'q[b][0][]=1&q[b][1]=2'], [[null, 1], 'q[]=1'], [[null, { b: 1, c: null }], 'q[1][b]=1'],
    [{ b: null, c: { d: null }, e: [null] }, '', 'q[b]='], [{}, ''], [[], ''], [{ b: {}, c: [], d: [{}] }, ''],
    [{ b: '', c: [''] }, 'q[b]=&q[c][]=', 'q[b]=&q[c]='], [{ b: new Date(DAY), c: [{ d: 2 ** 53 }] },
      `q[b]=${DAY}&q[c][0][d]=9007199254740992`],
    [{ b: new Own(5), c: [new Own(6), { d: new Own(7) }] }, 'q[b][low]=5&q[c][0][low]=6&q[c][1][d][low]=7',
      'q[b]=5&q[c][0]=6&q[c][1][d]=7'],
  ]
  const pairsOf = (text: string): string[][] => text.split('&').filter((pair) => '' !== pair).map((pair) => pair.split('='))

  test('under deepObject a list or a map goes out in brackets, in a query', () => {
    for (const [val, sent, query] of BRACKETS) {
      const want = pairsOf(query ?? sent).map((pair) => pair.map(encodeURIComponent).join('=')).join('&')
      strictEqual(queryOf({ style: 'deepObject' }, val), want)
      strictEqual(queryOf({ style: 'deepObject', explode: false }, val), want)
    }
    strictEqual(queryOf({ style: 'deepObject' }, { a: [{ b: () => 1 }] }), 'the value of "q.a.0.b" has no text (Function)')
  })

  test('so it does in a form and in a multipart body, each pair a part of its own', async (t) => {
    const own = (client: any): any => client._rootctx.utility
    const kinds: [string, (pairs: string[][]) => string][] = [
      ['form', (pairs) => pairs.map((pair) => pair.map((text) => encodeURIComponent(text).replaceAll('%20', '+')).join('=')).join('&')],
      ['multipart', (pairs) => pairs.map(([name, val]) =>
        `--B\r\nContent-Disposition: form-data; name="${name}"\r\n\r\n${val}\r\n`).join('') + '--B--\r\n'],
    ]
    let ran = 0
    for (const [kind, wire] of kinds) {
      const sdk = driven('{}', { body: { kind, fields: [{ name: 'q', style: 'deepObject' }, { name: 'file', binary: true, style: 'deepObject' }] },
        transform: { req: '`reqdata`' } })
      const ops = sdk.ops.filter((name: string) => ['create', 'update', 'patch'].includes(name) && null != own(sdk.client).codec[kind])
      own(sdk.client).multipartBoundary = () => 'B'
      for (const op of ops) {
        for (const [val, sent] of BRACKETS) {
          await sdk.run(op, { q: val })
          strictEqual(Buffer.from(sdk.asked[1].body).toString(), wire(pairsOf(sent)), op)
        }
        for (const [name, val, at, what = 'a circular reference'] of [['q', [{ b: textless()[5][0] }], '.0.b.self'],
          ['file', { b: binary.bytes('x') }, '.b', 'BinarySource']] as any[][]) {
          await rejects(sdk.run(op, { [name as string]: val }), (err: any) => {
            deepStrictEqual([err.code, err.message.replace(/^.*(?=the value)/s, '')],
              ['request_body_encode', `the value of "${name}${at}" has no JSON form (${what})`], op)
            return true
          })
        }
        ran++
      }
    }
    if (0 === ran) { return t.skip('this SDK sends no form and no multipart body') }
  })

  test('a field of a form takes a list or a map as JSON text, and refuses one JSON has no form for', async (t) => {
    const sdk = driven('{}', { body: { kind: 'form', fields: [{ name: 'file', binary: true }] }, transform: { req: '`reqdata`' } })
    const ops = sdk.ops.filter((name: string) => ['create', 'update', 'patch'].includes(name))
    if (0 === ops.length) { return t.skip('this SDK has no such operation') }
    let fields: any, files: any
    sdk.client._rootctx.utility.codec = {
      form: (_ctx: any, data: any, lifted: any) => ([fields, files] = [data, lifted], { type: 'a/form', body: '' })
    }
    const loop: any = { n: 1 }
    loop.self = loop
    const bytes = new Uint8Array([1])
    for (const op of ops) {
      await sdk.run(op, { m: { a: [new Own(7n)] }, l: [{ b: new Date(DAY) }, [3], 'c', null, 4], f: () => 1, g: [() => 1],
        file: [{ a: 1 }, 'c', bytes] })
      strictEqual(JSON.stringify(fields), JSON.stringify(
        { m: '{"a":[{"low":7}]}', l: [`{"b":"${DAY}"}`, '[3]', 'c', null, 4], g: [null] }), op)
      deepStrictEqual([files.file.slice(0, 2), files.file[2] === bytes], [['{"a":1}', 'c'], true], op)
      for (const [name, val, at, kind = 'a circular reference'] of [['m', loop, '.self'], ['l', [1, loop], '.1.self'],
        ['l', [[loop]], '.0.0.self'], ['file', loop, '.self'], ['file', () => 1, '', 'Function'],
        ['file', ['c', Symbol('x')], '.1', 'Symbol'], ['m', { a: Promise.resolve(1) }, '.a', 'Promise'],
        ['file', new globalThis.Response('hi'), '', 'Response'], ['file', new Handle(), '', 'Handle'],
        ['file', new Hidden(1), '', 'Hidden']] as any[][]) {
        await rejects(sdk.run(op, { [name as string]: val }), (err: any) => {
          deepStrictEqual([err.code, err.message.replace(/^.*(?=the value)/s, '')],
            ['request_body_encode', `the value of "${name}${at}" has no JSON form (${kind})`], op)
          return true
        })
      }
    }
  })

  test('a query given as text follows the one in the path', async () => {
    const [url] = await asked({ path: 'x?z=0#end', query: 'q=1' })
    strictEqual(url.slice(url.indexOf('?')), '?z=0&q=1#end')
  })

  test('a direct call reads a null argument as one not given', async () => {
    deepStrictEqual(await asked({ path: null, method: null, headers: null, query: null, params: null, body: null }),
      await asked({}))
  })

  test('a direct call refuses an argument that holds no names', async () => {
    for (const args of ['x', [1], { path: 'x', headers: 'X-A: 1' }, { path: 'x', query: 5 },
      { path: 'x', params: ['id'] }, Promise.resolve({ path: 'x' }), { path: 'x', headers: Promise.resolve({ 'x-a': 'one' }) }]) {
      strictEqual(await asked(args), 'request_args_invalid')
    }
  })

  test('the headers and params options take the same forms', { skip: !FORMS || SETTLED }, async () => {
    const wanted = await asked({ path: 'x/{id}' }, { headers: { 'x-a': 'one' }, params: { id: 7 } })
    deepStrictEqual([wanted[0].endsWith('x/7'), wanted[1]], [true, 'one'])
    deepStrictEqual(await asked({ path: 'x/{id}' },
      { headers: new Headers({ 'x-a': 'one' }), params: new Map([['id', 7]]) }), wanted)
    deepStrictEqual(await asked({ path: 'x/{id}' }, { headers: [['x-a', 'one']], params: [['id', 7]] }), wanted)
  })
})


describe('pipeline:a value that holds itself', () => {

  const NONE = 'this SDK has no such operation'
  const POINT = {
    parts: ['a', '{id}'], args: { params: [{ name: 'id', orig: 'id' }] }, transform: { req: '`reqdata`' },
  }

  const ring = () => {
    const one: any = { list: [1] }
    one.self = one
    return one
  }

  // A value a number of levels deep, and how deep one is.
  const nested = (levels: number): any =>
    Array.from({ length: levels }).reduce((held) => ({ in: held }), 'end')
  const levels = (val: any): number => 'object' === typeof val ? 1 + levels(val.in) : 0

  const noText = (at: string) =>
    ['request_param_encode', `the value of "${at}.self" has no text (a circular reference)`]
  const noForm = (at: string) =>
    ['request_body_encode', `the value of "${at}" has no JSON form (a circular reference)`]

  // What a client says of an option it refuses.
  const refusedOption = (make: () => any) => {
    try { make() }
    catch (err: any) { return [err.code, err.message] }
  }
  const circular = (path: string) =>
    ['options_invalid', config.main.name + ': the ' + path + '.self option is a circular reference']
  const seeded = (record: any) => refusedOption(() => ProjectNameSDK.test({ entity: { thing: { a: record } } }))

  // Every entity the client makes of one argument.
  const entities = (client: any, arg: any) => Object.getOwnPropertyNames(Object.getPrototypeOf(client))
    .filter((name) => /^[A-Z]/.test(name)).map((name) => client[name](arg))

  test('an entity keeps it', (t) => {
    const client: any = ProjectNameSDK.test()
    const ent = anEntity(client)
    if (null == ent) { return t.skip('this SDK has no entity') }
    const given = ring()
    for (const name of ['data', 'match']) {
      const handed = ent[name](given)
      given.late = handed.mine = true
      const again = ent[name]()
      delete given.late
      deepStrictEqual([handed.self === handed, again.self === again, Object.keys(again)],
        [true, true, ['list', 'self']], name)
    }
    for (const made of entities(client, given)) {
      const held = made.match()
      strictEqual(held.self, held, made.name)
    }
  })

  test('a call that would send it is refused by name', async (t) => {
    const sdk = driven('{}', POINT)
    if (0 === sdk.ops.length) { return t.skip(NONE) }
    for (const op of sdk.ops) {
      const given = ['create', 'update', 'patch'].includes(op) ? noForm('more.self') : noText('more')
      const cases: [string, string[], any[], ((ent: any) => any)?][] = [
        ['the call', given, [{ id: 'i1', more: ring() }]],
        ['the path', noText('id'), [{ id: ring() }]],
        ['ctrl', noText('x-a'), [{ id: 'i1' }, { headers: { 'x-a': ring() } }]],
        ["the entity's data", noText('id'), [{}], (ent) => ent.data({ id: ring() })],
        ["the entity's match", noText('id'), [{}], (ent) => ent.match({ id: ring() })],
      ]
      for (const [name, want, args, set] of cases) {
        const ent = anEntity(sdk.client, op)
        set?.(ent)
        await rejects(ent[op](...args), (err) => {
          deepStrictEqual(refusal(err), want, op + ': ' + name)
          return true
        })
      }
    }
    deepStrictEqual(sdk.sent, [])
  })

  test('a call that does not send it succeeds', async (t) => {
    const sdk = driven('{}', POINT)
    if (0 === sdk.ops.length) { return t.skip(NONE) }
    for (const op of sdk.ops) {
      const ent = anEntity(sdk.client, op)
      ent.data(ring())
      ent.match(ring())
      await ent[op]({ id: 'i1' })
    }
    strictEqual(sdk.sent.length, sdk.ops.length)
  })

  // An instance is kept as it is, and JSON writes what it holds.
  class Own { self = this }

  test('what is written of it ends', async (t) => {
    const sdk = driven('{}', POINT)
    if (0 === sdk.ops.length) { return t.skip(NONE) }
    let ctx: any
    sdk.hooks.PreSpec = (at: any) => { ctx = at }
    for (const op of sdk.ops) {
      const ent = anEntity(sdk.client, op)
      const explain = { mine: ring(), all: linked() }
      const failed = await ent[op]({ id: 'i1', more: linked() }, { explain }).catch((err: any) => err)
      for (const [name, written] of Object.entries({ failed, explain, ctx })) {
        ok(JSON.stringify(written).includes('circular'), op + ': ' + name)
      }
      for (const held of [ring(), { own: new Own() }]) {
        ent.data(held)
        ok(JSON.stringify(ent).includes('[circular]'), JSON.stringify(ent))
        ok(String(ent).includes('[circular]'), String(ent))
      }
    }
  })

  test('a raw request that would send it is refused by name', async () => {
    const { client, sent } = driven('{}', POINT)
    const cases: [string[], any][] = [
      [noForm('self'), { method: 'POST', body: ring() }],
      [noText('q'), { query: { q: ring() } }],
      [noText('v'), { path: 'x/{v}', params: { v: ring() } }],
      [noText('h'), { headers: { h: ring() } }],
      [noText('h'), { ctrl: { headers: { h: ring() } } }],
    ]
    for (const [want, args] of cases) {
      deepStrictEqual(refusal((await client.direct({ path: 'x', ...args })).err), want)
      deepStrictEqual(refusal(await client.prepare({ path: 'x', ...args })), want)
    }
    const { err: refused } = await client.graphql('query($v: V) { a(v: $v) }', { v: ring() })
    deepStrictEqual(refusal(refused), noForm('variables.v.self'))
    deepStrictEqual(sent, [])
  })

  test('an option is refused by name', () => {
    const feature = OPTION.feature.path
    for (const [at, path, val] of [
      ...Object.values(OPTION).map((entry) => [entry.path, entry.path, ring()]),
      [feature + '.mine.held', feature, { mine: { held: ring() } }],
      [feature + '.0.held', feature, [{ name: 'mine', held: ring() }]],
    ]) {
      const opts = {}
      place(opts, path, val)
      deepStrictEqual(refusedOption(() => new ProjectNameSDK(opts)), circular(at))
    }
  })

  test('a seed is refused by name', () => {
    deepStrictEqual(seeded(ring()), circular(featurePath('test', 'entity') + '.thing.a'))
  })

  test('200 levels work everywhere', async (t) => {
    const given = { id: 'i1', deep: nested(200) }
    strictEqual(seeded(given), undefined)
    const sdk = driven('{}', { transform: { req: '`reqdata`' } })
    for (const ent of entities(sdk.client, given)) {
      deepStrictEqual([ent.match(), ent.match(given), ent.data(given)].map((held) => levels(held.deep)),
        [200, 200, 200], ent.name)
    }
    if (!sdk.ops.includes('create')) { return t.skip(NONE) }
    await sdk.run('create', given)
    strictEqual(sdk.sent[0].split('{"in":').length, 201)
  })
})


// A server that answers with an event stream where the model gives JSON: its text is the record.
describe('pipeline:event stream', () => {

  const TYPE = 'text/event-stream'
  const TEXT = 'event: ping\ndata: {"id": "e1"}\n\ndata: [DONE]\n\n'
  const reply = (body: any, type = TYPE, status = 200) =>
    new globalThis.Response(body, { status, headers: { 'content-type': type } })

  // One operation through the pipeline's own steps, over a web Response.
  const ran = async (opname: string, res: any, over?: any): Promise<any> => {
    const ctx = base({
      op: { name: opname, entity: 'x' },
      utility: utilWith(async () => res),
      spec: { method: 'POST', headers: {}, base: 'http://h', path: 'thing' },
      point: { response: { kind: 'json', media: 'application/json' }, transform: { res: '`body.item`' } },
      ...over,
    })
    await (stdutil as any).makeRequest(ctx)
    await (stdutil as any).makeResponse(ctx)
    ;(stdutil as any).makeResult(ctx)
    return ctx
  }

  test('its text is the record, which no response transform reads', async () => {
    for (const opname of ['load', 'create', 'update', 'patch', 'remove']) {
      const { result } = await ran(opname, reply(TEXT))
      deepStrictEqual([result.err, result.ok, result.resdata, result.text],
        [undefined, true, { $body: TEXT }, TEXT], opname)
    }
  })

  test('its type counts in any case, and with parameters', async () => {
    for (const type of ['text/event-stream; charset=utf-8', 'TEXT/Event-Stream', 'text/event-stream;x=y']) {
      deepStrictEqual((await ran('create', reply(TEXT, type))).result.resdata, { $body: TEXT }, type)
    }
  })

  test('an empty one is an empty text, and a 204 has none', async () => {
    deepStrictEqual((await ran('load', reply(''))).result.resdata, { $body: '' })
    const none = (await ran('load', reply(null, TYPE, 204))).result
    deepStrictEqual([none.err, none.ok, none.resdata], [undefined, true, undefined])
  })

  // A server may send plain JSON under this type, which has always given its record.
  test('a body that is one JSON value is its record, not a text', async () => {
    deepStrictEqual((await ran('load', reply('{"item": {"id": "e1"}}'))).result.resdata, { id: 'e1' })
  })

  test('a list, another type and a failed status keep their errors', async () => {
    const code = async (opname: string, res: any) => (await ran(opname, res)).result.err?.code
    strictEqual(await code('list', reply(TEXT)), 'response_content_type')
    strictEqual(await code('load', reply(TEXT, 'text/html')), 'response_content_type')
    strictEqual(await code('load', reply(TEXT, 'text/plain')), 'response_content_type')
    const { err: refused } = (await ran('load', reply(TEXT, TYPE, 401))).result
    strictEqual(refused.code, 'request_status')
    ok(refused.message.includes('body: event: ping'), refused.message)
  })

  test('it is held to limit.buffer, and a long one is let go', async () => {
    const options = { limit: { buffer: 64 } }
    strictEqual((await ran('load', reply('x'.repeat(64)), { options })).result.resdata.$body.length, 64)
    let sent = 0
    let released = false
    const long = new ReadableStream({
      pull: (c: any) => 1000 < ++sent ? c.close() : c.enqueue(new TextEncoder().encode(TEXT)),
      cancel: () => { released = true },
    })
    const { result } = await ran('load', reply(long), { options })
    strictEqual(result.err?.code, 'response_too_large')
    ok(released && sent < 10, 'the stream was read on to chunk ' + sent)
  })

  test('a cleaned copy masks a secret in it, and calls it no file', async () => {
    const secret = 'PIPELINE-STREAM-a1b2c3d4e5f6'
    const ctx = await ran('load', reply('data: ' + secret + '\n\n'), {
      cleancfg: { active: true, keys: [], values: [], mask: '[redacted]', hint: 0, min: 4 },
    })
    ;(stdutil as any).cleanAdd(ctx, secret)
    strictEqual((stdutil as any).clean(ctx, ctx.result).body.$body, 'data: [redacted]\n\n')
  })

  test('direct answers its text as the data', async () => {
    const direct = async (res: any): Promise<any> => (new ProjectNameSDK(atPath({
      base: 'http://h', auth: { active: false }, system: { fetch: async () => res },
    })) as any).direct({ method: 'POST', path: 'thing', body: { stream: true } })
    for (const text of [TEXT, '']) {
      const { ok: fine, data, text: whole, err: failed } = await direct(reply(text, TYPE + '; charset=utf-8'))
      deepStrictEqual([failed, fine, data, whole], [undefined, true, text, text])
    }
    deepStrictEqual((await direct(reply('{"id": "e1"}'))).data, { id: 'e1' })
    const page = await direct(reply(TEXT, 'text/html'))
    deepStrictEqual([page.err.code, page.err.status], ['response_content_type', 200])
    const refused = await direct(reply(TEXT, TYPE, 401))
    deepStrictEqual([refused.ok, refused.err.code, refused.err.status], [false, 'request_status', 401])
  })

  test('a raw GraphQL request that fails gives the code, by the kind its server names, and the status', async () => {
    const kinds: [any, string, boolean][] = [
      [{ type: 'NOT_FOUND', message: 'No such thing' }, 'request_notfound', true],
      [{ extensions: { code: 'THROTTLED' }, message: 'Too fast' }, 'request_ratelimit', false],
      [{ message: 'No kind' }, 'request_graphql', false],
    ]
    for (const [first, code, missing] of kinds) {
      const answer = JSON.stringify({ data: null, errors: [first] })
      const client: any = new ProjectNameSDK(atPath({
        base: 'http://h', auth: { active: false },
        system: { fetch: async () => reply(answer, 'application/json') },
      }))
      const { ok: fine, err: failed, graphql } = await client.graphql('query { a }')
      deepStrictEqual([fine, failed.code, failed.status, failed.notFound, failed.message],
        [false, code, 200, missing, 'ProjectNameSDK: graphql: ' + first.message])
      deepStrictEqual([graphql, failed.graphql], [[first], [first]])
    }
  })
})
