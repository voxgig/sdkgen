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


function makeMock(entity: any, restf?: any, config: any = CONFIG, lang = 'ts') {
  const client: any = { _mode: 'live' }
  const utility: any = {
    struct,
    fetcher: undefined,
    param: (ctx: any, name: string) =>
      null != ctx.reqdata?.[name] ? ctx.reqdata[name] : ctx.reqmatch?.[name],
  }
  const rootctx: any = { client, utility, config }

  const TestFeature = loadFeature('test', lang)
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
      point: { ...config.entity.widget.op[opname]?.points[0], transform: null == restf ? {} : { res: restf } },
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


  test('a list that an update gives takes the place of the stored one', async () => {
    const tags = [{ id: 1, name: 'a' }, { id: 2, name: 'b' }]
    const call = makeMock({ widget: { w1: { codes: ['a', 'b'], tags, nested: { sizes: [1, 2], x: 1 } } } })

    const hit = await call('update', {
      reqdata: { id: 'w1', codes: ['c'], tags: [{ name: 'd' }], nested: { sizes: [] } }
    })
    deepStrictEqual(hit.data, { id: 'w1', codes: ['c'], tags: [{ name: 'd' }], nested: { sizes: [], x: 1 } })

    const loaded = await call('load', { reqmatch: { id: 'w1' } })
    deepStrictEqual(loaded.data, hit.data, 'the update was not stored')

    const grown = await call('patch', { reqdata: { id: 'w1', nested: { sizes: [3, 4, 5] } } })
    deepStrictEqual(grown.data.nested, { sizes: [3, 4, 5], x: 1 })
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


for (const lang of ['ts', 'js']) describe(lang + ': feature:test what a call is matched by', () => {
  const widget = (op: any) => ({ entity: { widget: { name: 'widget', op } } })
  const route = (...names: string[]) => ({ points: [{
    parts: names.flatMap((name) => [name, '{' + name + '}']),
    args: { params: names.map((name) => ({ name, reqd: true })), query: [] },
  }] })

  // A seed's keys are text, whatever type the route gives the id.
  test('a number finds the record its text names', async () => {
    const call = makeMock({ widget: { 7: { name: 'seven' }, 8: { name: 'eight' } } }, undefined, CONFIG, lang)

    for (const id of [8, '8']) {
      const load = await call('load', { reqmatch: { id } })
      strictEqual(load.status, 200)
      strictEqual(load.data.name, 'eight')
      strictEqual(load.data.id, '8')
    }
    strictEqual((await call('load', { reqmatch: { id: 9 } })).status, 404)

    const changed = await call('update', { reqdata: { id: 7, name: 'sept' } })
    strictEqual(changed.status, 200)
    strictEqual((await call('load', { reqmatch: { id: 7 } })).data.name, 'sept')

    strictEqual((await call('remove', { reqmatch: { id: 7 } })).status, 200)
    strictEqual((await call('load', { reqmatch: { id: 7 } })).status, 404)
  })


  // Such are the numbers of other libraries, whose JSON may be hex or a map.
  test('an object finds the record its own text names, and creates one under it', async () => {
    const config = widget({ ...CONFIG.entity.widget.op, create: route('id') })
    const own = (id: string, json: any) => ({ toString: () => id, toJSON: () => json })
    const call = makeMock({ widget: { 77: { name: 'one' }, w77: { name: 'one' } } }, undefined, config, lang)

    for (const [old, made] of [['77', '78'], ['w77', 'w78']]) {
      for (const json of ['4d', { hex: '4d' }]) {
        const id = own(old, json)
        strictEqual((await call('load', { reqmatch: { id } })).data.id, old)
        strictEqual((await call('update', { reqdata: { id, name: 'uno' } })).data.id, old)

        strictEqual((await call('create', { reqdata: { id: own(made, json), size: own('9', json) } })).data.id, made)
        deepStrictEqual((await call('load', { reqmatch: { id: made } })).data.size, json)

        strictEqual((await call('remove', { reqmatch: { id: own(made, json) } })).status, 200)
        strictEqual((await call('load', { reqmatch: { id: made } })).status, 404)
      }
    }
  })


  test('a whole number and its text find the same records', async () => {
    const list = { points: [{ parts: ['widget'], args: { params: [], query: [{ name: 'size', reqd: true }] } }] }
    const call = makeMock({ widget: {
      a: { size: 2 }, b: { size: '2' }, c: { size: 3 }, d: { size: 2.5 }, e: { size: '2.5' },
    } }, undefined, widget({ ...CONFIG.entity.widget.op, list }), lang)

    const ids = async (size: any) => (await call('list', { reqmatch: { size } })).data.map((r: any) => r.id).sort()
    deepStrictEqual(await ids(2), ['a', 'b'])
    deepStrictEqual(await ids('2'), ['a', 'b'])
    deepStrictEqual(await ids(4), [])
    deepStrictEqual(await ids(2.5), ['d', 'e'])
    deepStrictEqual(await ids('2.5'), ['e'])
  })


  // The action stands first, as in a GraphQL API whose fields it is read from.
  test('a call that names an action acts on the record its id names', async () => {
    const lend = {
      parts: ['widget', '{id}', 'lend'], select: { $action: 'lend' },
      args: { params: [{ name: 'id', reqd: true }, { name: 'reader', reqd: true }], query: [] },
    }
    const both = { points: [lend, point()] }
    const call = makeMock({ widget: { w1: { name: 'one' }, w2: { name: 'two' } } }, undefined,
      widget({ load: both, list: both, create: both, update: both, patch: both, remove: both }), lang)
    const sent = { id: 'w1', reader: 'ann', $action: 'lend' }

    strictEqual((await call('load', { reqmatch: sent })).data.name, 'one')
    deepStrictEqual((await call('list', { reqmatch: sent })).data.map((r: any) => r.id), ['w1'])

    deepStrictEqual((await call('update', { reqdata: sent })).data, { name: 'one', id: 'w1', reader: 'ann' })
    deepStrictEqual((await call('patch', { reqdata: { ...sent, reader: 'bo' } })).data,
      { name: 'one', id: 'w1', reader: 'bo' })
    deepStrictEqual((await call('create', { reqdata: { ...sent, page: 7 } })).data,
      { name: 'one', id: 'w1', reader: 'ann', page: 7 })
    strictEqual((await call('update', { reqdata: { ...sent, id: 'w9' } })).status, 404)

    strictEqual((await call('remove', { reqmatch: sent })).status, 200)
    strictEqual((await call('load', { reqmatch: sent })).data.page, 7)
  })


  // A key stands for one parameter. Where the route takes `{id}` and another
  // after it, the seed says what the other holds.
  test('a parameter beside {id} keeps the value its seed gives', async () => {
    const config = widget({ load: route('id', 'secret', 'filename') })
    const call = makeMock({ widget: {
      w1: { secret: 's1', filename: 'one.txt', name: 'one' }, w2: { secret: 's2', name: 'two' },
    } }, undefined, config, lang)

    const given = await call('load', { reqmatch: { id: 'w1', secret: 's1', filename: 'one.txt' } })
    strictEqual(given.status, 200)
    strictEqual(given.data.name, 'one')
    strictEqual((await call('load', { reqmatch: { id: 'w1', secret: 's1', filename: 'w1' } })).status, 404)

    const filled = await call('load', { reqmatch: { id: 'w2', secret: 's2', filename: 'w2' } })
    strictEqual(filled.status, 200, 'a seed that leaves the parameter out no longer takes its key')
  })


  test('without {id} in its route, the last parameter is the record\'s key, or what its seed gives', async () => {
    const call = makeMock({ widget: {
      w1: { box: 'b1', name: 'one' }, w2: { box: 'b1', page: 'other', name: 'two' },
    } }, undefined, widget({ load: route('box', 'page') }), lang)

    strictEqual((await call('load', { reqmatch: { box: 'b1', page: 'w1' } })).data.name, 'one')
    strictEqual((await call('load', { reqmatch: { box: 'b1', page: 'other' } })).data.name, 'two')
    strictEqual((await call('load', { reqmatch: { box: 'b1', page: 'w2' } })).status, 404)
  })


  test('a record made is found by the name its own route gives it, where the part goes on', async () => {
    const named = { points: [{ parts: ['widget', '{code}.json'],
      args: { params: [{ name: 'code', reqd: true }], query: [] } }] }
    const call = makeMock({ widget: { w1: { name: 'one' }, w2: { code: 'c2', name: 'two' } } }, undefined,
      widget({ load: named, remove: named, create: route() }), lang)
    const loaded = (code: string) => call('load', { reqmatch: { code } })

    strictEqual((await loaded('w1')).data.name, 'one')
    strictEqual((await loaded('c2')).data.name, 'two')
    strictEqual((await loaded('w9')).status, 404)

    const made = (await call('create', { reqdata: { name: 'three' } })).data
    deepStrictEqual(Object.keys(made).sort(), ['code', 'id', 'name'])
    strictEqual((await loaded(made.code)).data.name, 'three')
    strictEqual((await call('remove', { reqmatch: { code: made.code } })).status, 200)
    strictEqual((await loaded(made.code)).status, 404)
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
          response: { kind: 'raw', media: 'image/png', binary: true,
            alternatives: [{ kind: 'raw', media: 'Image/WebP; q=1', binary: true }] } }] },
        update: { points: [{ parts: ['banner'], args: { params: [], query: [] },
          body: { kind: 'raw', media: 'image/png', binary: true } }] },
      },
    },
  },
}

function makeSlotMock(lang: string, options: any, config: any = SINGLE) {
  const client: any = { _mode: 'live' }
  const utility: any = { struct, fetcher: undefined, param: () => undefined }
  const TestFeature = loadFeature('test', lang)
  const f = new TestFeature()
  f.init({ client, utility, config }, { active: true, ...options })

  return async function call(opname: string, body?: string, reqmatch: any = {}) {
    const point = config.entity.banner.op[opname].points[0]
    const ctx: any = {
      client, utility, config, ctrl: {}, point,
      op: { name: opname, entity: 'banner', alias: {} },
      entity: { name: 'banner' },
      reqdata: {}, reqmatch, match: {}, data: {},
    }
    const fetchdef = null == body ? {} : { body, headers: { 'content-type': 'image/png' } }
    const res = await utility.fetcher(ctx, 'http://api.test/banner', fetchdef)
    const bytes = null == res.body || 'string' === typeof res.body ? undefined :
      Buffer.from(await new Response(res.body).arrayBuffer()).toString()
    return { status: res.status, headers: res.headers, bytes, slots: f.slots() }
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

  test('a type that the read does not declare, or none, is answered as the one it does', async () => {
    for (const [type, answered] of [[undefined, 'image/png'], ['audio/mp3', 'image/png'],
      ['', 'image/png'], ['image/png; v=2', 'image/png; v=2'], ['image/webp', 'image/webp']]) {
      const call = makeSlotMock(lang, { entity: { banner: { p1: {} } },
        binary: { banner: { p1: { $body: { data: 'seed', type } } } } })
      const read = await call('load')
      strictEqual(read.bytes, 'seed', String(type))
      strictEqual(read.headers.get('content-type'), answered, String(type))
    }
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


for (const lang of ['ts', 'js']) describe(lang + ': feature:test a slot point that names its record', () => {

  test('wherever in the path the name stands, each record answers its own file', async () => {
    const response = { kind: 'raw', media: 'image/png', binary: true }
    for (const parts of [['banner', '{id}'], ['banner', '{id}.png'], ['banner', 'at-{id}'], ['banner', 'png?of={id}']]) {
      const call = makeSlotMock(lang, { entity: { banner: { p1: {}, p2: {} } },
        binary: { banner: { p1: { $body: 'one' }, p2: { $body: 'two' } } } },
      { entity: { banner: { name: 'banner', op: { load: { points: [
        { parts, args: { params: [{ name: 'id', reqd: true }], query: [] }, response }] } } } } })
      const said = parts.join('/')

      strictEqual((await call('load', undefined, { id: 'p1' })).bytes, 'one', said)
      strictEqual((await call('load', undefined, { id: 'p2' })).bytes, 'two', said)
      strictEqual((await call('load', undefined, { id: 'p9' })).status, 404, said)
    }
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
  const TEXT = /\bis compared as text\b/
  const SELECTED = /select\W{1,3}(?:h\.A\(\), )?&?\(?\$?reqd/i
  const ACTION_MARK = 'An action has an endpoint of its own, which leaves the record'
  // The store of files, where it is a file of its own.
  const STORE: Record<string, string> = { rust: 'feature/test/store.rs', zig: 'feature/test/store.zig' }
  const CHECKED = /untyped\b[^;]{0,60}?(?:!|\bnot\b)[^;]{0,40}?declared[-_]?type\b/i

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

    test(target + ': a record carries the parameter its own route names', () => {
      const src = Fs.readFileSync(Path.join(TM, target, rel), 'utf8')
      const read = (src.match(/own[-_]?id[-_]?fields/gi) || []).length
      ok(3 <= read && /route[-_]?id[-_]?field/i.test(src), target + ': a seed and a create no longer ' +
        'both read the route\'s own parameter (' + rel + ', ' + read + ' mentions)')
    })

    test(target + ': a number and its text find the same record', () => {
      ok(TEXT.test(Fs.readFileSync(Path.join(TM, target, rel), 'utf8')),
        target + ': the mock no longer finds a record by a numeric id (' + rel + ')')
    })

    // What a call must fill and what the mock finds a record by cannot part.
    test(target + ': the mock reads the names of a path through the target\'s own reader', () => {
      const src = [rel, STORE[target]].filter((file) => null != file)
        .map((file) => Fs.readFileSync(Path.join(TM, target, file), 'utf8')).join('\n')
      const read = (src.match(/path[-_]?names\b/gi) || []).length
      const lead = (src.match(/lead[-_]?params\b/gi) || []).length
      ok(2 <= read && 2 <= lead, target + ': a file route or a record route reads its names another way (' +
        read + ' and ' + lead + ' mentions)')
    })

    // The check a transport refuses an answer's type by, so the two cannot part.
    test(target + ': a stored type that the read does not declare gives way to one that it does', () => {
      const file = STORE[target] || rel
      ok(CHECKED.test(Fs.readFileSync(Path.join(TM, target, file), 'utf8')),
        target + ': the mock no longer asks the transport\'s own check for a stored type (' + file + ')')
    })

    // The struct library's `select` lets a text with a `$` through, so it finds
    // `$action` in any list of names.
    test(target + ': a call that names an action finds its record, and a remove leaves it', () => {
      const src = Fs.readFileSync(Path.join(TM, target, rel), 'utf8')
      ok(!SELECTED.test(src), target + ': a name is looked for among the required ones by select (' + rel + ')')
      ok(src.replace(/\s*\n\s*(?:\/\/|#|--|;;|\*)?\s*/g, ' ').includes(ACTION_MARK),
        target + ': a remove no longer says that an action leaves the record (' + rel + ')')
    })
  }
})
