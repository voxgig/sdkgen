import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import * as struct from '@voxgig/struct'

import { loadFeature } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')


// The point table the mock reads: one route per op, the record keyed by
// `{id}`, so the match built for every op is the record's own key.
const CONFIG = {
  entity: {
    widget: {
      name: 'widget',
      op: {
        load: { points: [point()] },
        update: { points: [point()] },
        patch: { points: [point()] },
        remove: { points: [point()] },
        list: { points: [{ parts: ['widget'], args: { params: [], query: [] } }] },
      },
    },
  },
}

function point() {
  return { parts: ['widget', '{id}'], args: { params: [{ name: 'id', reqd: true }], query: [] } }
}


function makeMock(entity: any, restf?: any, config: any = CONFIG) {
  const client: any = { _mode: 'live' }
  const utility: any = {
    struct,
    fetcher: undefined,
    param: (ctx: any, name: string) =>
      null != ctx.reqdata?.[name] ? ctx.reqdata[name] : ctx.reqmatch?.[name],
  }
  const rootctx: any = { client, utility, config }

  const TestFeature = loadFeature('test')
  const f = new TestFeature()
  f.init(rootctx, { active: true, entity })

  return async function call(opname: string, args: { reqdata?: any, reqmatch?: any } = {}) {
    const ctx: any = {
      client, utility, config, ctrl: {},
      op: { name: opname, entity: 'widget', alias: {} },
      entity: { name: 'widget' },
      reqdata: args.reqdata || {},
      reqmatch: args.reqmatch || {},
      match: {},
      data: {},
      point: { transform: null == restf ? {} : { res: restf } },
    }
    const res = await utility.fetcher(ctx, 'http://api.test/widget', {})
    return { status: res.status, statusText: res.statusText, data: await res.json() }
  }
}


describe('feature:test mock semantics', () => {

  test('an update that matches nothing is a 404, and touches no record', async () => {
    const seed = { widget: { w1: { name: 'one', nested: { x: 1, y: 2 } } } }
    const call = makeMock(seed)

    const miss = await call('update', { reqdata: { id: 'nope', name: 'changed' } })
    strictEqual(miss.status, 404)
    strictEqual(miss.statusText, 'Not found')

    const load = await call('load', { reqmatch: { id: 'w1' } })
    strictEqual(load.status, 200)
    strictEqual(load.data.name, 'one', 'the miss rewrote an unrelated record')
  })


  test('a raw body is not a record field', async () => {
    const call = makeMock({ widget: { w1: { name: 'one' } } })
    const bytes = Buffer.from([1, 2, 3])

    const made = await call('create', { reqdata: { name: 'two', $body: bytes } })
    strictEqual(made.status, 200)
    strictEqual(made.data.name, 'two')
    strictEqual('$body' in made.data, false, 'create stored the raw body')

    const loaded = await call('load', { reqmatch: { id: made.data.id } })
    strictEqual(loaded.data.name, 'two')
    strictEqual('$body' in loaded.data, false)

    const changed = await call('update', { reqdata: { id: 'w1', name: 'uno', $body: bytes } })
    strictEqual(changed.status, 200)
    strictEqual(changed.data.name, 'uno')
    strictEqual('$body' in changed.data, false, 'update merged the raw body')
  })


  test('an update merges deeply', async () => {
    const call = makeMock({ widget: { w1: { name: 'one', nested: { x: 1, y: 2 } } } })

    const hit = await call('update', { reqdata: { id: 'w1', nested: { y: 3 } } })
    strictEqual(hit.status, 200)
    deepStrictEqual(hit.data.nested, { x: 1, y: 3 })
    strictEqual(hit.data.name, 'one')
  })


  // A patch changes the fields it sends and keeps the rest; one that matches
  // nothing is a 404, as an update is.
  test('a patch merges the fields it sends, and a miss is a 404', async () => {
    const call = makeMock({ widget: { w1: { name: 'one', size: 2, nested: { x: 1, y: 2 } } } })

    const hit = await call('patch', { reqdata: { id: 'w1', size: 3, nested: { y: 4 } } })
    strictEqual(hit.status, 200)
    strictEqual(hit.data.name, 'one')
    strictEqual(hit.data.size, 3)
    deepStrictEqual(hit.data.nested, { x: 1, y: 4 })

    const loaded = await call('load', { reqmatch: { id: 'w1' } })
    strictEqual(loaded.data.size, 3, 'the patch was not stored')

    const miss = await call('patch', { reqdata: { id: 'nope', size: 9 } })
    strictEqual(miss.status, 404)
  })


  test('a remove that matches nothing is a 200 no-op', async () => {
    const call = makeMock({ widget: { w1: { name: 'one' } } })

    const miss = await call('remove', { reqmatch: { id: 'nope' } })
    strictEqual(miss.status, 200)

    const load = await call('load', { reqmatch: { id: 'w1' } })
    strictEqual(load.status, 200, 'the miss removed an unrelated record')
  })


  test('an operation the mock does not know is a 404', async () => {
    const call = makeMock({ widget: {} })

    const res = await call('archive', { reqmatch: { id: 'w1' } })
    strictEqual(res.status, 404)
    strictEqual(res.statusText, 'Unknown operation')
  })


  test('a list whose items each wrap the record answers the wrappers', async () => {
    const res = ['`$EACH`', 'body', { '`$MERGE`': '`.widget`' }]
    const call = makeMock({ widget: { w1: { name: 'one' } } }, res)

    const list = await call('list')
    strictEqual(list.status, 200)
    deepStrictEqual(list.data, [{ widget: { id: 'w1', name: 'one' } }])
    deepStrictEqual(struct.transform({ body: list.data }, res), [{ id: 'w1', name: 'one' }])
  })


  test('a seed record takes its id from its map key', async () => {
    const call = makeMock({ widget: { w1: { name: 'one' } } })

    const load = await call('load', { reqmatch: { id: 'w1' } })
    strictEqual(load.status, 200)
    strictEqual(load.data.id, 'w1')
  })


  // A record keyed by `_id` whose route parameter is renamed `id`: what a
  // caller reads back as the identity must be there, seeded or created.
  test('a record carries its declared identity field', async () => {
    const config = { entity: { widget: { ...CONFIG.entity.widget, id: { field: '_id', name: 'id' } } } }
    const call = makeMock({ widget: { w1: { name: 'one' } } }, undefined, config)

    const seeded = await call('load', { reqmatch: { id: 'w1' } })
    strictEqual(seeded.data._id, 'w1')

    const created = await call('create', { reqdata: { name: 'two' } })
    strictEqual(created.status, 200)
    strictEqual(created.data._id, created.data.id)

    const updated = await call('update', { reqdata: { id: created.data._id, name: 'three' } })
    strictEqual(updated.status, 200)
    strictEqual(updated.data.name, 'three')

    const given = await call('create', { reqdata: { _id: 'mine', name: 'four' } })
    strictEqual(given.data._id, 'mine')
  })
})


// An entity that is its bytes, answered and taken at a route with no path
// parameter: every slot call names the entity's one record.
const SINGLE = {
  entity: {
    banner: {
      name: 'banner',
      op: {
        load: { points: [{ parts: ['banner'], args: { params: [], query: [] },
          response: { kind: 'raw', media: 'image/png', binary: true } }] },
        update: { points: [{ parts: ['banner'], args: { params: [], query: [] },
          body: { kind: 'raw', media: 'image/png', binary: true } }] },
      },
    },
  },
}

function makeSlotMock(lang: string, options: any) {
  const client: any = { _mode: 'live' }
  const utility: any = { struct, fetcher: undefined, param: () => undefined }
  const config = SINGLE
  const TestFeature = loadFeature('test', lang)
  const f = new TestFeature()
  f.init({ client, utility, config }, { active: true, ...options })

  return async function call(opname: string, body?: string) {
    const point = config.entity.banner.op[opname as 'load' | 'update'].points[0]
    const ctx: any = {
      client, utility, config, ctrl: {}, point,
      op: { name: opname, entity: 'banner', alias: {} },
      entity: { name: 'banner' },
      reqdata: {}, reqmatch: {}, match: {}, data: {},
    }
    const fetchdef = null == body ? {} : { body, headers: { 'content-type': 'image/png' } }
    const res = await utility.fetcher(ctx, 'http://api.test/banner', fetchdef)
    const bytes = null == res.body || 'string' === typeof res.body ? undefined :
      Buffer.from(await new Response(res.body).arrayBuffer()).toString()
    return { status: res.status, bytes, slots: f.slots() }
  }
}


for (const lang of ['ts', 'js']) describe(lang + ': feature:test a slot point with no path parameter', () => {

  test('a seeded slot answers its bytes, and one never written 404', async () => {
    const seeded = makeSlotMock(lang, { entity: { banner: { p1: {} } },
      binary: { banner: { p1: { $body: { data: 'seed', type: 'image/png' } } } } })
    const read = await seeded('load')
    strictEqual(read.status, 200)
    strictEqual(read.bytes, 'seed')

    const empty = makeSlotMock(lang, { entity: { banner: { p1: {} } } })
    strictEqual((await empty('load')).status, 404)
  })

  test('a write is kept under the record and read back', async () => {
    const call = makeSlotMock(lang, { entity: { banner: { p1: {} } } })
    strictEqual((await call('update', 'written')).status, 200)
    const read = await call('load')
    strictEqual(read.bytes, 'written')
    deepStrictEqual(Object.keys(read.slots.banner), ['p1'])
  })

  test('with no record held, a read and a write each answer 404', async () => {
    const call = makeSlotMock(lang, { binary: { banner: { p1: { $body: 'orphan' } } } })
    strictEqual((await call('load')).status, 404)
    strictEqual((await call('update', 'lost')).status, 404)
  })

  test('with more than one record held, the first by key is the one', async () => {
    const call = makeSlotMock(lang, { entity: { banner: { p2: {}, p10: {}, p1: {} } },
      binary: { banner: { p1: { $body: 'one' }, p2: { $body: 'two' } } } })
    strictEqual((await call('load')).bytes, 'one')
    strictEqual((await call('update', 'again')).status, 200)
    strictEqual((await call('load')).bytes, 'again')
    deepStrictEqual(Object.keys((await call('load')).slots.banner).sort(), ['p1', 'p2'])
  })
})


// The same mock in every target. Each port carries the marker on its
// update-miss branch and reads required QUERY params into the match; a
// port that regains the fall-through to "any record" loses the marker.
describe('feature:test parity', () => {

  const SITES: [string, string][] = [
    ['c', 'feature/test.c'],
    ['clojure', 'src/sdk/features.clj'],
    ['cpp', 'feature/test.hpp'],
    ['csharp', 'feature/TestFeature.cs'],
    ['elixir', 'lib/projectname/feature/test.ex'],
    ['go', 'feature/test_feature.go'],
    ['java', 'feature/TestFeature.java'],
    ['js', 'src/feature/test/TestFeature.js'],
    ['kotlin', 'feature/TestFeature.kt'],
    ['lua', 'feature/test_feature.lua'],
    ['ocaml', 'sdk_features.ml'],
    ['perl', 'feature/test_feature.pm'],
    ['php', 'feature/TestFeature.php'],
    ['py', 'pkg/feature/test_feature.py'],
    ['rb', 'feature/test_feature.rb'],
    ['rust', 'feature/test.rs'],
    ['scala', 'feature/TestFeature.scala'],
    ['swift', 'Sources/ProjectNameSDK/feature/TestFeature.swift'],
    ['ts', 'src/feature/test/TestFeature.ts'],
    ['zig', 'feature/test.zig'],
  ]

  const MARK = 'update miss: 404, never another record'
  const SINGLE_MARK = "names the entity's one record: the first by key"
  const QUERY = /args\.query|["']query["']/
  const DECLARED = /\bid["']?(?:\s*,\s*|\s+|\.)["']?field\b/

  test('the site table covers every SDK target', () => {
    const NON_SDK = ['go-cli', 'go-mcp', 'py-data']
    const shipped = Fs.readdirSync(TM)
      .filter((n) => Fs.statSync(Path.join(TM, n)).isDirectory())
      .filter((n) => !NON_SDK.includes(n))
      .sort()
    deepStrictEqual(SITES.map(([t]) => t).sort(), shipped)
  })

  for (const [target, rel] of SITES) {
    test(target + ': update miss is a 404 and query params are matched', () => {
      const src = Fs.readFileSync(Path.join(TM, target, rel), 'utf8')
      ok(src.includes(MARK), target + ': the update-miss branch lost its marker (' + rel + ')')
      ok(QUERY.test(src), target + ': required query params are no longer read (' + rel + ')')
    })

    test(target + ': a slot point with no path parameter names the first record by key', () => {
      const src = Fs.readFileSync(Path.join(TM, target, rel), 'utf8')
      ok(src.includes(SINGLE_MARK), target + ': the slot record has no answer for a point ' +
        'with no path parameter (' + rel + ')')
    })

    test(target + ': a record carries its declared identity field', () => {
      const src = Fs.readFileSync(Path.join(TM, target, rel), 'utf8')
      ok(src.includes('declared identity field') && DECLARED.test(src),
        target + ': the mock no longer reads entity.id.field (' + rel + ')')
    })
  }
})
