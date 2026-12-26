import { test, describe, before, after } from 'node:test'
import assert from 'node:assert/strict'

import Fs from 'node:fs'
import Http from 'node:http'
import Os from 'node:os'
import Path from 'node:path'

import { configDefinition } from '../dist/sdkgen'

import {
  CLEAN_DEFAULTS, jsSchema, loadBase, optionUtility, sandboxLoad, schema, struct,
} from './featureharness'
import { PAYCONEX_FORMAT, PAYCONEX_SCHEME } from './hmacvectors'
import { API_MODEL, generateLoadable, makeModel } from './generateharness'


// The API's origins are the client's base, the servers a point declares, for
// that point, and the origins a link declares, for that link. A request to any
// other origin is built bare and sent bare. The second listener records every
// request it is sent; 127.0.0.1 and localhost differ as hosts, so as origins.

const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')

type Lang = 'ts' | 'js'
const LANGS: Lang[] = ['ts', 'js']

jsSchema()

const KEY = 'APIKEY-canary-k4f8w2'
const BEARER = 'BEARER-canary-b7d2x5'
const REFRESH = 'REFRESH-canary-r3n6y8'
const BOUGHT = 'BOUGHT-canary-t9q1z4'
const OPT = 'OPTION-canary-o5h3j7'
const COOKIE = 'COOKIE-canary-c2m8l6'
const HSECRET = 'HMAC-secret-s6v4p9'
const STATED = 'STATED-canary-l1k5m3'

const HMAC_SCHEME = { ...PAYCONEX_SCHEME, hmac: { ...PAYCONEX_FORMAT, header: 'x-hmac' } }

// The scheme a bought token goes to, beside the one that signs.
const BEARER_TOKEN = {
  name: 'bearer', kind: 'bearer', slot: { token: 'token' }, credential: ['token'],
  auth: { in: 'header', name: 'Authorization', prefix: 'Bearer' },
}

function credentialSet(...schemes: any[]): any {
  return { name: schemes.map((s) => s.name).join('+'), scheme: schemes, option: [], credential: [] }
}

const CREDENTIAL_NAMES = ['authorization', 'cookie', 'x-api-key', 'x-hmac']


type Arrival = { where: string, origin: string, method: string, url: string, headers: any, body: string }

const arrivals: Arrival[] = []
const signatures: string[] = []
let tokens = 0

let apibase = ''
let declared = ''
let otherhost = ''


function utilityFile(lang: Lang, name: string): string {
  return Path.join(TM, lang, 'src', 'utility', name + '.' + lang)
}


function utilityModule(lang: Lang, name: string): any {
  const file = utilityFile(lang, name)
  return 'ts' === lang ? sandboxLoad(file, {
    '../types': {},
    '../Schema': schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } }),
  }) : require(file)
}


// The transport, and the origin rule beside it.
function core(lang: Lang): any {
  return { ...utilityModule(lang, 'FetcherUtility'), ...utilityModule(lang, 'OriginUtility') }
}


// The provider chain the feature builds from the options, asked in order.
const envkey = (name: string) => String(name).toUpperCase().replace(/[^A-Z0-9]/g, '_')

class MemorySekreto {
  providers: any[]
  constructor(options?: any) {
    this.providers = options?.providers || []
  }
  async try(name: string): Promise<any> {
    for (const provider of this.providers) {
      const value = 'function' === typeof provider?.lookup ? provider.lookup(name) : undefined
      if (undefined !== value) {
        return value
      }
    }
    return undefined
  }
}


function featureClass(lang: Lang, name: string): any {
  const cls = name.charAt(0).toUpperCase() + name.slice(1) + 'Feature'
  return sandboxLoad(Path.join(TM, lang, 'src', 'feature', name, cls + '.' + lang), {
    '../base/BaseFeature': { BaseFeature: loadBase() },
    '../../types': {},
    '../../ProjectNameSDK': {},
    '../../Config': { FEATURE_PLUGINS: {} },
    '../Schema': schema({ OPTSPEC: {}, ENTITYSPEC: {} }),
    './StructUtility': struct,
    './sekreto': { Sekreto: MemorySekreto, envkey },
  })[cls]
}


type Stack = { client: any, utility: any, rootctx: any, core: any, clean: any,
  ctx: (point?: any) => any, feature: (name: string) => any }

// A client as the generated constructor leaves it: the options table, the
// clean registry, and the features' wrappers over the base transport.
function stack(lang: Lang, spec: {
  features?: { name: string, options?: any }[], base?: any, wrap?: (inner: any) => any,
  options?: any, set?: any,
} = {}): Stack {
  const mods = core(lang)
  const cleanmod = utilityModule(lang, 'CleanUtility')
  const options: any = {
    base: apibase,
    key: { id: KEY, secret: HSECRET },
    headers: { 'x-opt': OPT, cookie: 'sid=' + COOKIE },
    auth: { prefix: 'Bearer' },
    system: { fetch: globalThis.fetch },
    feature: {},
    ...(spec.options || {}),
  }
  const optmod = optionUtility(lang)
  const optable = optmod.makeOptionTable(options, {
    featureorder: [], testmode: false, set: spec.set ?? credentialSet(HMAC_SCHEME),
    allowmethod: optmod.allowSet('GET,HEAD,PUT,POST,PATCH,DELETE'), allowop: optmod.allowSet(''),
  })
  const utility: any = {
    struct, fetcher: spec.base || mods.fetcher,
    clean: cleanmod.clean, cleanAdd: cleanmod.cleanAdd, cleanSecret: cleanmod.cleanSecret,
  }
  const cleancfg = cleanmod.makeCleanConfig({ ...CLEAN_DEFAULTS })
  const client: any = {
    _mode: 'live', _features: [], _options: options,
    options: () => options, utility: () => utility,
  }
  const error = (code: string, msg: string) => Object.assign(new Error(msg), { code })
  let seq = 0
  const make = (over: any = {}) => ({
    id: 'C' + (seq++), client, utility, options, optable, cleancfg,
    config: { options: { auth: { prefix: 'Bearer' } } },
    out: {}, ctrl: {}, meta: {}, error, ...over,
  })
  const rootctx = make()
  client._rootctx = rootctx
  for (const value of [KEY, HSECRET, 'sid=' + COOKIE]) {
    cleanmod.cleanAdd(rootctx, value)
  }
  for (const fspec of spec.features || []) {
    const F = featureClass(lang, fspec.name)
    const feature = new F()
    const fopts = { active: true, ...(fspec.options || {}) }
    options.feature[fspec.name] = fopts
    feature.init(rootctx, fopts)
    client._features.push(feature)
  }
  if (null != spec.wrap) {
    utility.fetcher = spec.wrap(utility.fetcher)
  }
  return {
    client, utility, rootctx, core: mods, clean: cleanmod,
    ctx: (point?: any) => make({ point }),
    feature: (name: string) => client._features.find((f: any) => name === f.name),
  }
}


// What the pipeline gives an API request before the transport.
function apiHeaders(): Record<string, string> {
  return {
    authorization: 'Bearer ' + BEARER,
    'x-api-key': KEY,
    'x-opt': OPT,
    cookie: 'sid=' + COOKIE,
  }
}


function at(where: string): Arrival[] {
  return arrivals.filter((a) => where === a.where)
}


// Every canary a request to another origin must not carry, wherever it hides.
function canaries(): string[] {
  return [KEY, BEARER, REFRESH, BOUGHT, OPT, COOKIE, HSECRET, ...signatures]
}

function leaked(arrival: Arrival): string[] {
  const text = arrival.url + ' ' + JSON.stringify(arrival.headers) + ' ' + arrival.body
  return [...canaries().filter((c) => text.includes(c)),
    ...CREDENTIAL_NAMES.filter((name) => null != arrival.headers[name])]
}


function route(where: string, full: string, headers: any): [number, Record<string, string>, string] {
  const url = full.split('?')[0]
  const json = { 'content-type': 'application/json' }
  if ('api' === where) {
    if ('/token' === url) {
      tokens++
      return [200, json, JSON.stringify({ access_token: BOUGHT })]
    }
    if ('/guarded' === url) {
      return 'Bearer ' + BOUGHT === headers.authorization ? [200, json, '{"ok":true}'] : [403, json, '{}']
    }
    if ('/up' === url) {
      return [307, { location: declared + '/landed' }, '']
    }
    if ('/up-other' === url) {
      return [307, { location: otherhost + '/landed' }, '']
    }
    if ('/planet/declared' === url) {
      return [307, { location: declared + '/planet/landed' }, '']
    }
    if ('/planet/elsewhere' === url) {
      return [307, { location: otherhost + '/planet/landed' }, '']
    }
    if ('/planet' === url) {
      return [307, { location: declared + '/planet-list' }, '']
    }
    return [200, json, '{"ok":true}']
  }
  if ('/denied' === url || '/unauthorized' === url) {
    return ['/denied' === url ? 403 : 401, json, '{}']
  }
  if ('/hop' === url) {
    return [302, { location: otherhost + '/landed' }, '']
  }
  if ('/hop-same' === url) {
    return [302, { location: '/landed' }, '']
  }
  if ('/planet-list' === url) {
    return [200, json, '[]']
  }
  return [200, { ...json, 'x-cost': '5' }, '{"id":"landed","title":"Landed"}']
}


function listener(where: string): Http.Server {
  return Http.createServer((req, res) => {
    let body = ''
    req.on('data', (chunk) => { body += chunk })
    req.on('end', () => {
      const url = String(req.url)
      arrivals.push({ where, origin: 'http://' + req.headers.host, method: String(req.method), url,
        headers: req.headers, body })
      if ('api' === where && 'string' === typeof req.headers['x-hmac']) {
        signatures.push(req.headers['x-hmac'])
      }
      const [status, headers, out] = route(where, url, req.headers)
      res.writeHead(status, { ...headers, connection: 'close' })
      res.end(out)
    })
  })
}


let api: Http.Server
let other: Http.Server

before(async () => {
  api = listener('api')
  other = listener('other')
  await new Promise<void>((resolve) => api.listen(0, '127.0.0.1', () => resolve()))
  await new Promise<void>((resolve) => other.listen(0, '127.0.0.1', () => resolve()))
  apibase = 'http://127.0.0.1:' + (api.address() as any).port
  declared = 'http://127.0.0.1:' + (other.address() as any).port
  otherhost = 'http://localhost:' + (other.address() as any).port
})

after(() => {
  api.close()
  other.close()
})


// apidef records an operation's own servers on its point as `sv`.
function serverModel(sv?: any): any {
  return {
    const: { Name: 'Box' },
    main: {
      kit: {
        config: { headers: {} },
        info: { servers: [{ url: 'https://api.example.test/2.0' }] },
        entity: {
          file: {
            name: 'file',
            fields: { id: { n: 'id' } },
            op: {
              create: {
                name: 'create', points: [{
                  m: 'POST', o: '/files/content', s: [{ lit: 'files' }, { lit: 'content' }],
                  g: {}, t: { req: '`reqdata`', res: '`body`' },
                  ...(null == sv ? {} : { sv }),
                }],
              },
            },
          },
        },
      },
    },
  }
}


describe('otherorigin: a point carries the servers it declares into the config', () => {

  test('each declared server, at its defaults, is on the point', () => {
    const point = configDefinition(serverModel([
      { url: 'https://upload.example.test/api/2.0', description: 'Uploads' },
      { url: 'https://eu.upload.example.test', variables: { region: { default: 'eu', enum: ['eu', 'us'] } } },
    ])).def.entity.file.op.create.points[0]
    assert.deepEqual(point.servers, [
      { url: 'https://upload.example.test/api/2.0' },
      { url: 'https://eu.upload.example.test', variables: { region: 'eu' } },
    ])
  })

  test('a point that declares no server holds no servers key', () => {
    for (const sv of [undefined, []]) {
      const point = configDefinition(serverModel(sv)).def.entity.file.op.create.points[0]
      assert.equal('servers' in point, false, JSON.stringify(sv))
    }
  })
})


describe('otherorigin: apiOrigin', () => {
  for (const lang of LANGS) {
    test(lang + ': the client\'s base origin, by scheme, host and port exactly', () => {
      const s = stack(lang, { options: { base: 'https://api.example.test/v1' } })
      const ctx = s.ctx()
      for (const url of ['https://api.example.test/v2/x', 'https://API.example.test', 'https://api.example.test:443/x',
        'HTTPS://api.example.test/v1/a?b=c#d']) {
        assert.equal(s.core.apiOrigin(ctx, url), true, url)
      }
      for (const url of ['http://api.example.test/v1/x', 'https://api.example.test:8443/v1/x',
        'https://upload.example.test/v1/x', 'https://example.test/v1', 'https://api.example.test.evil.test/v1',
        'https://user:pw@api.example.test.evil.test/', '//api.example.test/x', '/v1/x', 'v1/x', '', 'not a url',
        'file:///etc/passwd', undefined, null, 42]) {
        assert.equal(s.core.apiOrigin(ctx, url as any), false, String(url))
      }
    })

    test(lang + ': a server the point declares, for that point only', () => {
      const s = stack(lang, { options: { base: 'https://api.example.test' } })
      const point = { servers: [{ url: 'https://upload.example.test/api/2.0' }, { url: 'https://{region}.example.test' }] }
      assert.equal(s.core.apiOrigin(s.ctx(point), 'https://upload.example.test/x'), true)
      assert.equal(s.core.apiOrigin(s.ctx({}), 'https://upload.example.test/x'), false)
      assert.equal(s.core.apiOrigin(s.ctx(), 'https://upload.example.test/x'), false)
      assert.equal(s.core.apiOrigin(s.ctx(point), 'http://upload.example.test/x'), false)
      // A server whose URL still names a variable names no origin.
      assert.equal(s.core.apiOrigin(s.ctx(point), 'https://{region}.example.test/x'), false)
    })

    test(lang + ': an origin a link declares, for that link only', () => {
      const s = stack(lang, { options: { base: 'https://api.example.test' } })
      const link = { origins: ['https://files.example.test'] }
      assert.equal(s.core.apiOrigin(s.ctx(), 'https://files.example.test/f/1', link), true)
      assert.equal(s.core.apiOrigin(s.ctx(), 'https://files.example.test/f/1'), false)
      assert.equal(s.core.apiOrigin(s.ctx(), 'https://files.example.test/f/1', { origins: [] }), false)
      assert.equal(s.core.apiOrigin(s.ctx(), 'https://files.example.test:444/f/1', link), false)
    })

    test(lang + ': without a base, neither the base nor a relative server names an origin', () => {
      const s = stack(lang, { options: { base: '' } })
      assert.equal(s.core.apiOrigin(s.ctx(), apibase + '/x'), false)
      assert.equal(s.core.apiOrigin(s.ctx({ servers: [{ url: '/relative' }] }), apibase + '/x'), false)
    })
  }
})


describe('otherorigin: a bare request', () => {
  const STATED_HEADERS = () => ({ 'content-type': 'application/octet-stream', range: 'bytes=0-9' })

  for (const lang of LANGS) {

    function signed(): any {
      return stack(lang, {
        features: [
          { name: 'hmac' },
          { name: 'secrets', options: {
            exchange: { active: true, url: apibase + '/token', statuses: [403], refresh: REFRESH } } },
        ],
        set: credentialSet(HMAC_SCHEME, BEARER_TOKEN),
      })
    }

    test(lang + ': the API itself is sent every credential, and a 403 there buys a token', async () => {
      arrivals.length = 0
      const s = signed()
      // The chain buys the scheme's first token as it resolves.
      await s.feature('secrets').resolve()
      tokens = 0
      const res = await s.utility.fetcher(s.ctx(), apibase + '/guarded', { method: 'GET', headers: apiHeaders() })
      assert.equal(res.status, 200)
      assert.equal(tokens, 1)
      const guarded = at('api').filter((a) => '/guarded' === a.url)
      assert.equal(guarded.length, 2)
      assert.equal(guarded[1].headers.authorization, 'Bearer ' + BOUGHT)
      for (const a of guarded) {
        assert.ok(null != a.headers['x-hmac'], 'the API was not sent a signature')
        assert.equal(a.headers['x-opt'], OPT)
      }
    })

    test(lang + ': another origin is sent no credential, and its 403 buys nothing', async () => {
      arrivals.length = 0
      const s = signed()
      await s.feature('secrets').resolve()
      tokens = 0
      await s.utility.fetcher(s.ctx(), apibase + '/guarded', { method: 'GET', headers: apiHeaders() })
      assert.equal(tokens, 1)
      const count = s.client._hmac.signed
      arrivals.length = 0
      tokens = 0

      for (const [method, path, status] of [['GET', '/denied', 403], ['PUT', '/denied', 403],
        ['GET', '/unauthorized', 401], ['HEAD', '/landed', 200]] as [string, string, number][]) {
        const res = await s.core.bareRequest(s.ctx(), declared + path,
          { method, headers: STATED_HEADERS(), ...('PUT' === method ? { body: 'BYTES' } : {}) })
        assert.equal(res.status, status, method + ' ' + path)
      }
      assert.equal(tokens, 0, 'a refusal from another origin bought a token')
      assert.equal(s.client._hmac.signed, count, 'a request to another origin was signed')
      assert.equal(at('api').length, 0)
      assert.equal(at('other').length, 4)
      for (const a of at('other')) {
        assert.deepEqual(leaked(a), [], a.method + ' ' + a.url)
        assert.equal(a.headers.range, 'bytes=0-9')
        assert.equal(a.headers['content-type'], 'application/octet-stream')
        assert.ok(!String(a.headers['user-agent'] || '').includes('PROJECTUSERAGENT'))
      }
    })

    test(lang + ': a credential the link states is sent as stated, and masked from then on', async () => {
      arrivals.length = 0
      const s = stack(lang, { features: [{ name: 'hmac' }] })
      const ctx = s.ctx()
      assert.equal(s.clean.cleanSecret(ctx, 'x-note', 'Token ' + STATED), false)
      const res = await s.core.bareRequest(ctx, declared + '/landed',
        { method: 'GET', headers: { authorization: 'Token ' + STATED, 'x-amz-meta-note': 'kept' } })
      assert.equal(res.status, 200)
      assert.equal(at('other').length, 1)
      assert.equal(at('other')[0].headers.authorization, 'Token ' + STATED)
      assert.equal(at('other')[0].headers['x-amz-meta-note'], 'kept')
      assert.equal(at('other')[0].headers['x-hmac'], undefined)
      assert.equal(s.clean.cleanSecret(ctx, 'x-note', 'Token ' + STATED), true)
      assert.ok(!JSON.stringify(s.clean.clean(ctx, { note: 'the token is ' + STATED })).includes(STATED))
    })

    test(lang + ': a bare request that is redirected is never signed, and its credential stays on its origin',
      async () => {
        arrivals.length = 0
        const s = stack(lang, { features: [{ name: 'hmac' }] })
        const count = s.client._hmac.signed
        const same = await s.core.bareRequest(s.ctx(), declared + '/hop-same',
          { method: 'GET', headers: { authorization: 'Token ' + STATED } })
        assert.equal(same.status, 200)
        const away = await s.core.bareRequest(s.ctx(), declared + '/hop',
          { method: 'GET', headers: { authorization: 'Token ' + STATED } })
        assert.equal(away.status, 200)
        assert.equal(s.client._hmac.signed, count)
        assert.deepEqual(at('other').map((a) => a.origin + a.url + ' ' + (a.headers.authorization || '-')), [
          declared + '/hop-same Token ' + STATED,
          declared + '/landed Token ' + STATED,
          declared + '/hop Token ' + STATED,
          otherhost + '/landed -',
        ])
        for (const a of at('other')) {
          assert.equal(a.headers['x-hmac'], undefined)
        }
      })

    test(lang + ': a wrapper that adds or changes a header fails every bare request', async () => {
      const added = (inner: any) => async (ctx: any, url: string, def: any) =>
        inner(ctx, url, { ...def, headers: { ...def.headers, 'x-added': 'added-value' } })
      const inplace = (inner: any) => async (ctx: any, url: string, def: any) => {
        def.headers['X-Added'] = 'added-value'
        return inner(ctx, url, def)
      }
      const changed = (inner: any) => async (ctx: any, url: string, def: any) =>
        inner(ctx, url, { ...def, headers: { ...def.headers, range: 'bytes=0-99999' } })

      for (const [label, wrap, name] of [['adds', added, 'x-added'], ['adds in place', inplace, 'x-added'],
        ['changes', changed, 'range']] as [string, any, string][]) {
        for (const features of [[], [{ name: 'hmac' }]] as { name: string }[][]) {
          arrivals.length = 0
          const s = stack(lang, { features, wrap })
          for (const method of ['GET', 'HEAD', 'PUT']) {
            const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed',
              { method, headers: STATED_HEADERS(), ...('PUT' === method ? { body: 'BYTES' } : {}) })
            assert.equal(res instanceof Error, true, label + ' ' + method + ': not refused')
            assert.equal(res.code, 'binary_link_refused', label + ' ' + method)
            assert.ok(res.message.includes(name), res.message)
            assert.ok(!res.message.includes('added-value') && !res.message.includes('99999'), res.message)
          }
          assert.equal(at('other').length, 0, label + ': a refused request was sent')

          const ok = await s.utility.fetcher(s.ctx(), apibase + '/ok', { method: 'GET', headers: apiHeaders() })
          assert.equal(ok.status, 200, label + ': the wrapper broke an API request')
          assert.equal(at('api').length, 1)
        }
      }
    })

    test(lang + ': a wrapper that spells a header the request carries another way fails it', async () => {
      const respelled = (inner: any) => async (ctx: any, url: string, def: any) =>
        inner(ctx, url, { ...def, headers: { Authorization: 'Bearer ' + BEARER, ...def.headers } })
      arrivals.length = 0
      const s = stack(lang, { wrap: respelled })
      const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed',
        { method: 'GET', headers: { authorization: 'Token ' + STATED } })
      assert.equal(res instanceof Error, true, 'not refused')
      assert.equal(res.code, 'binary_link_refused')
      assert.ok(res.message.includes('authorization'), res.message)
      assert.ok(!res.message.includes(BEARER) && !res.message.includes(STATED), res.message)
      assert.equal(at('other').length, 0, 'a refused request was sent')
    })

    test(lang + ': a wrapper that hands on headers fetch reads another way fails a bare request', async () => {
      const added = ['authorization', 'Bearer ' + BEARER]
      const carriers: [string, (headers: any) => any][] = [
        ['a Headers instance', (headers) => {
          const set = new Headers(headers)
          set.set(added[0], added[1])
          return set
        }],
        ['a list of pairs', (headers) => [...Object.entries(headers || {}), added]],
        ['an iterable', (headers) => new Map([...Object.entries(headers || {}), added] as [string, string][])],
      ]
      for (const [label, carry] of carriers) {
        arrivals.length = 0
        const wrap = (inner: any) => async (ctx: any, url: string, def: any) => {
          def.headers = carry(def.headers)
          return inner(ctx, url, def)
        }
        const s = stack(lang, { wrap })
        const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed', { method: 'GET' })
        assert.equal(res instanceof Error, true, label + ': not refused')
        assert.equal(res.code, 'binary_link_refused', label)
        assert.ok(res.message.includes('authorization'), label + ': ' + res.message)
        assert.ok(!res.message.includes(BEARER), res.message)
        assert.equal(at('other').length, 0, label + ': a refused request was sent')
      }
    })

    test(lang + ': a wrapper that hands on headers fetch cannot read fails a bare request', async () => {
      arrivals.length = 0
      const unreadable = { *[Symbol.iterator]() { yield ['authorization'] } }
      const wrap = (inner: any) => async (ctx: any, url: string, def: any) =>
        inner(ctx, url, { ...def, headers: unreadable })
      const s = stack(lang, { wrap })
      const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed', { method: 'GET' })
      assert.equal(res instanceof Error, true, 'not refused')
      assert.equal(res.code, 'binary_link_refused')
      assert.equal(at('other').length, 0, 'a refused request was sent')
    })

    test(lang + ': a stream body reaches another origin with its bytes', async () => {
      const bytes = () => new TextEncoder().encode('STREAMED-BYTES')
      const bodies: [string, () => any][] = [
        ['a ReadableStream', () => new ReadableStream({ start(c) { c.enqueue(bytes()); c.close() } })],
        ['an async iterable', () => (async function* () { yield bytes() })()],
      ]
      for (const [label, body] of bodies) {
        arrivals.length = 0
        const s = stack(lang)
        const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed',
          { method: 'PUT', headers: { 'content-type': 'application/octet-stream' }, body: body() })
        assert.equal(res instanceof Error, false, label + ': ' + res?.message)
        assert.equal(res.status, 200, label)
        assert.equal(at('other').length, 1, label)
        assert.equal(at('other')[0].body, 'STREAMED-BYTES', label)
      }
    })

    test(lang + ': every feature that wraps the transport passes a bare request on untouched', async () => {
      const FEATURES: { name: string, options?: any }[] = [
        { name: 'cache' },
        { name: 'cost', options: { header: 'x-cost' } },
        { name: 'hmac' },
        { name: 'netsim' },
        { name: 'proxy', options: { url: 'http://proxy.example.test:3128' } },
        { name: 'ratelimit', options: { rate: 100 } },
        { name: 'retry' },
        { name: 'secrets', options: { exchange: { active: true, url: apibase + '/token', statuses: [401, 403] } } },
        { name: 'timeout', options: { ms: 5000 } },
      ]
      for (const feature of FEATURES) {
        const sent: any[] = []
        const recorder = async (_ctx: any, url: string, def: any) => {
          sent.push({ url, def })
          return new Response('{}', { status: 403, headers: { 'content-type': 'application/json' } })
        }
        const s = stack(lang, { features: [feature], base: recorder })
        const res = await s.core.bareRequest(s.ctx(), declared + '/denied',
          { method: 'GET', headers: STATED_HEADERS() })
        assert.equal(res.status, 403, feature.name)
        assert.equal(sent.length, 1, feature.name + ': sent ' + sent.length + ' times')
        assert.deepEqual(sent[0].def.headers, STATED_HEADERS(), feature.name)
        assert.equal(s.core.isBare(sent[0].def), true, feature.name)
        assert.equal(sent[0].def.credentials, 'omit', feature.name)
      }
    })
  }
})


describe('otherorigin: the redirect loop asks apiOrigin', () => {
  for (const lang of LANGS) {
    const point = () => ({ servers: [{ url: declared + '/api/2.0' }] })

    test(lang + ': a hop to the server the point declares keeps the credential', async () => {
      arrivals.length = 0
      const s = stack(lang)
      const res = await s.core.fetcher(s.ctx(point()), apibase + '/up', { method: 'GET', headers: apiHeaders() })
      assert.equal(res.status, 200)
      const landed = at('other')
      assert.equal(landed.length, 1)
      assert.equal(landed[0].origin, declared)
      assert.equal(landed[0].headers.authorization, 'Bearer ' + BEARER)
      assert.equal(landed[0].headers['x-api-key'], KEY)
      assert.equal(landed[0].headers.cookie, 'sid=' + COOKIE)
      assert.equal(landed[0].headers['x-opt'], OPT)
    })

    test(lang + ': the same path at another host, or from a point that declares no server, carries none',
      async () => {
        for (const [path, pt] of [['/up-other', point()], ['/up', {}], ['/up', undefined]] as [string, any][]) {
          arrivals.length = 0
          const s = stack(lang)
          const res = await s.core.fetcher(s.ctx(pt), apibase + path, { method: 'GET', headers: apiHeaders() })
          assert.equal(res.status, 200)
          const landed = at('other')
          assert.equal(landed.length, 1, path)
          for (const name of ['authorization', 'x-api-key', 'cookie']) {
            assert.equal(landed[0].headers[name], undefined, path + ': ' + name)
          }
          assert.equal(landed[0].headers['x-opt'], OPT, path)
        }
      })

    test(lang + ': a hop to the declared server is not signed again', async () => {
      arrivals.length = 0
      const s = stack(lang, { features: [{ name: 'hmac' }] })
      const res = await s.utility.fetcher(s.ctx(point()), apibase + '/up', { method: 'GET', headers: apiHeaders() })
      assert.equal(res.status, 200)
      assert.equal(s.client._hmac.signed, 1)
      assert.equal(at('api')[0].headers['x-hmac'], at('other')[0].headers['x-hmac'])
    })
  }
})


// The existing paths to another origin, through a client generated and
// loaded as a consumer's is: an absolute URL given to direct(), and a
// redirect an operation is answered with.
describe('otherorigin: what a generated client sends to another origin', () => {
  let tmp = ''
  const SDK: Record<string, any> = {}
  const BEARER_SCHEME = "main: kit: info: security: { type: 'http', prefix: 'Bearer' }\n"

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-otherorigin-'))
    const sv = `main: kit: entity: planet: op: load: points: [ { sv: [ { url: '${declared}' } ] } ]\n`
    const model = makeModel(['ts', 'js'], undefined, BEARER_SCHEME + sv, ['test'], undefined,
      API_MODEL.replace('auth: false', 'auth: true'))
    const roots = await generateLoadable(model, tmp)
    for (const lang of LANGS) {
      SDK[lang] = require(roots[lang]).DemoSDK
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  const headers = () => ({ 'x-opt': OPT, cookie: 'sid=' + COOKIE })

  for (const lang of LANGS) {
    test(lang + ': direct() with an absolute URL and no base sends the credential to that origin', async () => {
      arrivals.length = 0
      const client = new SDK[lang]({ token: BEARER, headers: headers() })
      const res = await client.direct({ path: otherhost + '/direct', method: 'GET' })
      assert.equal(res.ok, true)
      assert.equal(at('api').length, 0)
      const got = at('other')
      assert.equal(got.length, 1)
      assert.equal(got[0].origin, otherhost)
      assert.equal(got[0].headers.authorization, 'Bearer ' + BEARER)
      assert.equal(got[0].headers['x-opt'], OPT)
      assert.equal(got[0].headers.cookie, 'sid=' + COOKIE)
    })

    test(lang + ': direct() with an absolute URL and a base stays on the base origin', async () => {
      arrivals.length = 0
      const client = new SDK[lang]({ token: BEARER, base: apibase, headers: headers() })
      await client.direct({ path: otherhost + '/direct', method: 'GET' })
      assert.equal(at('other').length, 0)
      assert.deepEqual(at('api').map((a) => a.url), ['/' + otherhost.replace('//', '/') + '/direct'])
    })

    test(lang + ': an operation redirected to its point\'s declared server carries the credential', async () => {
      arrivals.length = 0
      const client = new SDK[lang]({ token: BEARER, base: apibase, headers: headers() })
      await client.Planet().load({ id: 'declared' })
      const got = at('other')
      assert.deepEqual(got.map((a) => a.origin + a.url), [declared + '/planet/landed'])
      assert.equal(got[0].headers.authorization, 'Bearer ' + BEARER)
      assert.equal(got[0].headers.cookie, 'sid=' + COOKIE)
      assert.equal(got[0].headers['x-opt'], OPT)
    })

    test(lang + ': redirected elsewhere, or from a point that declares no server, it carries none but the headers option',
      async () => {
        for (const call of [(c: any) => c.Planet().load({ id: 'elsewhere' }), (c: any) => c.Planet().list()]) {
          arrivals.length = 0
          const client = new SDK[lang]({ token: BEARER, base: apibase, headers: headers() })
          await call(client)
          const got = at('other')
          assert.equal(got.length, 1)
          assert.equal(got[0].headers.authorization, undefined)
          assert.equal(got[0].headers.cookie, undefined)
          assert.equal(got[0].headers['x-opt'], OPT)
        }
      })
  }
})
