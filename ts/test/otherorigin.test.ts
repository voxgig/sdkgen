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
const REFRESHED = 'REFRESHED-canary-t9q1z4'
const OPT = 'OPTION-canary-o5h3j7'
const COOKIE = 'COOKIE-canary-c2m8l6'
const HSECRET = 'HMAC-secret-s6v4p9'
const STATED = 'STATED-canary-l1k5m3'

const HMAC_SCHEME = { ...PAYCONEX_SCHEME, hmac: { ...PAYCONEX_FORMAT, header: 'x-hmac' } }

// The scheme a refreshed token goes to, beside the one that signs.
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
  options?: any, set?: any, given?: { base: boolean, variable?: any }, testmode?: boolean,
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
    featureorder: [], testmode: true === spec.testmode, set: spec.set ?? credentialSet(HMAC_SCHEME),
    allowmethod: optmod.allowSet('GET,HEAD,PUT,POST,PATCH,DELETE'), allowop: optmod.allowSet(''),
    server: spec.given ?? { base: true, variable: options.server?.variable },
  })
  // The constructor's check of a bare request sits in front of the transport.
  const utility: any = {
    struct, fetcher: mods.bareGuard(spec.base || mods.fetcher),
    clean: cleanmod.clean, cleanAdd: cleanmod.cleanAdd, cleanAddCall: cleanmod.cleanAddCall,
    cleanSecret: cleanmod.cleanSecret,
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
  return [KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET, ...signatures]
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
      return [200, json, JSON.stringify({ access_token: REFRESHED })]
    }
    if ('/guarded' === url) {
      return 'Bearer ' + REFRESHED === headers.authorization ? [200, json, '{"ok":true}'] : [403, json, '{}']
    }
    if ('/up' === url) {
      return [307, { location: declared + '/landed' }, '']
    }
    if ('/up-other' === url) {
      return [307, { location: otherhost + '/landed' }, '']
    }
    if ('/away-back' === url) {
      return [307, { location: otherhost + '/back' }, '']
    }
    if ('/planet/denied' === url) {
      return [403, json, '{"title":"Denied"}']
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
    if (url.startsWith('/voice/')) {
      return voiceRoute(url)
    }
    return [200, json, '{"ok":true}']
  }
  if (url.startsWith('/voice/')) {
    return voiceRoute(url)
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
  if ('/back' === url) {
    return [307, { location: apibase + '/home' }, '']
  }
  if ('/planet-list' === url) {
    return [200, json, '[]']
  }
  return [200, { ...json, 'x-cost': '5' }, '{"id":"landed","title":"Landed"}']
}


// A file that is asked for with data: '/voice/<status>-<where>' answers with that redirect.
function voiceRoute(url: string): [number, Record<string, string>, string] {
  const [status, to] = url.slice('/voice/'.length).split('-')
  const origins: Record<string, string> = { declared, elsewhere: otherhost, base: apibase }
  return null == origins[to] ? [200, { 'content-type': 'audio/mpeg' }, 'VOICE'] :
    [Number(status), { location: origins[to] + '/voice/landed' }, '']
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


// apidef records the links to a file that an answer hands out in a point's `bn`.
describe('otherorigin: a point carries the links its answer hands out into the config', () => {
  const audio = { url: 'url', slot: 'audio', dir: 'read', expires: 'expires_at', origins: ['https://files.example.test'] }
  const upload = { url: 'upload.url', slot: 'audio', dir: 'write', fields: 'upload.fields', digest: 'upload.sha256' }

  const linkModel = (...links: any[]): any => {
    const model = serverModel()
    const file = model.main.kit.entity.file
    const [point] = file.op.create.points
    file.op.create.points = links.map((link) => ({ ...point, ...(undefined === link ? {} : { bn: { max: 9, link } }) }))
    file.op.load = { name: 'load', points: [{ ...point, m: 'GET', a: false, bn: { link: [{ ...audio, url: 'off' }] } }] }
    return model
  }

  test('each link, as the model states it, and the entity names where its answers hold one', () => {
    const def = configDefinition(linkModel([audio, upload], [{ ...audio, url: 'header:location' }, audio])).def.entity.file
    assert.deepEqual(def.op.create.points.map((point: any) => point.links),
      [[audio, upload], [{ ...audio, url: 'header:location' }, audio]])
    assert.deepEqual(def.links, ['header:location', 'upload.url', 'url'])
  })

  test('a point and an entity without a link hold no links key', () => {
    for (const link of [undefined, [], [{ slot: 'audio', dir: 'read' }], 'url']) {
      const def = configDefinition(linkModel(link)).def.entity.file
      assert.equal('links' in def.op.create.points[0], false, JSON.stringify(link))
      assert.equal('links' in def, false, JSON.stringify(link))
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

    test(lang + ': without a base, the URL a direct() call was given names one', () => {
      const bare = stack(lang, { options: { base: '' } })
      const ctx = bare.ctx()
      ctx.out.direct = { path: otherhost + '/direct', query: {} }
      assert.equal(bare.core.apiOrigin(ctx, otherhost + '/elsewhere'), true)
      assert.equal(bare.core.apiOrigin(ctx, apibase + '/elsewhere'), false)
      const based = stack(lang, { options: { base: apibase } })
      const bctx = based.ctx()
      bctx.out.direct = { path: otherhost + '/direct', query: {} }
      assert.equal(based.core.apiOrigin(bctx, otherhost + '/elsewhere'), false)
    })

    test(lang + ': the tls trust holds at the API\'s origins, and where a request that is not bare began', () => {
      const s = stack(lang, { options: { base: 'https://api.example.test' } })
      const [api, files, moved] = ['https://api.example.test/x', 'https://files.example.test/f',
        'https://eu.example.test/x']
      const bare = s.core.markBare(files, { headers: {} })
      const link = { transfer: { link: { origins: ['https://files.example.test'] } } }
      const holds = (url: string, first: string, def: any = {}, point?: any) =>
        s.core.trustHolds(s.ctx(point), url, first, def)
      assert.deepEqual([
        holds(api, api), holds(files, api), holds('http://api.example.test/x', api),
        // A chain that comes back, and a server that the operation declares.
        holds(api, files), holds(files, api, {}, { servers: [{ url: 'https://files.example.test' }] }),
        // A request that a feature sent elsewhere, credentials and all.
        holds(moved, moved), holds(files, moved),
        holds(files, files, bare), holds(api, files, bare), holds(files, files, { ...bare, ...link }),
      ], [true, false, false, true, true, true, false, false, true, true])
    })
  }
})


describe('otherorigin: a server a point declares, as the client reaches it', () => {
  const server = {
    url: 'https://eu.files.example.test/v1',
    template: 'https://{region}.files.example.test/{version}',
    variables: { region: 'eu', version: 'v1' },
  }

  for (const lang of LANGS) {
    test(lang + ': each variable takes the server option\'s value by its name, else its default', () => {
      const plain = stack(lang)
      assert.deepEqual(plain.core.serverUrl(plain.ctx(), server),
        { url: 'https://eu.files.example.test/v1', missing: [] })
      const given = stack(lang, { options: { server: { variable: { region: 'us', other: 'x' } } } })
      assert.deepEqual(given.core.serverUrl(given.ctx(), server),
        { url: 'https://us.files.example.test/v1', missing: [] })
      // Without the template, only a variable the URL still names can be given.
      assert.deepEqual(given.core.serverUrl(given.ctx(), { url: server.url, variables: server.variables }),
        { url: 'https://eu.files.example.test/v1', missing: [] })
    })

    test(lang + ': a variable with neither is missing, and a stand-in in test mode', () => {
      const open = { url: 'https://{tenant}.example.test', variables: {} }
      const live = stack(lang)
      assert.deepEqual(live.core.serverUrl(live.ctx(), open),
        { url: 'https://{tenant}.example.test', missing: ['tenant'] })
      const mock = stack(lang, { testmode: true })
      assert.deepEqual(mock.core.serverUrl(mock.ctx(), open), { url: 'https://test-tenant.example.test', missing: [] })
      const inherited = stack(lang, { options: { server: { variable: Object.create({ tenant: 'acme' }) } } })
      assert.deepEqual(inherited.core.serverUrl(inherited.ctx(), open).missing, ['tenant'])
    })

    test(lang + ': a relative server resolves against the base', () => {
      const s = stack(lang, { options: { base: 'https://api.example.test/v2/' } })
      assert.equal(s.core.serverUrl(s.ctx(), { url: '/upload' }).url, 'https://api.example.test/upload')
      assert.equal(s.core.serverUrl(s.ctx(), { url: 'upload' }).url, 'https://api.example.test/v2/upload')
      assert.equal(s.core.serverUrl(s.ctx(), { url: '/open?next=https://files.example.test/a' }).url,
        'https://api.example.test/open?next=https://files.example.test/a')
      const bare = stack(lang, { options: { base: 'https://api.example.test/v2' } })
      assert.equal(bare.core.serverUrl(bare.ctx(), { url: '?version=2' }).url, 'https://api.example.test/v2?version=2')
    })

    test(lang + ': a variable that opens the URL is its origin, given https:// where its value names no scheme', () => {
      const lead = { url: 'https://files.example.test/files', template: '{origin}/files',
        variables: { origin: 'files.example.test' } }
      const plain = stack(lang)
      assert.deepEqual(plain.core.serverUrl(plain.ctx(), lead), { url: 'https://files.example.test/files', missing: [] })
      const local = stack(lang, { options: { server: { variable: { origin: 'http://localhost:9000' } } } })
      assert.equal(local.core.serverUrl(local.ctx(), lead).url, 'http://localhost:9000/files')
      const host = stack(lang, {
        options: { base: 'https://api.example.test/v2/', server: { variable: { host: 'eu.example.test:8443' } } } })
      assert.equal(host.core.serverUrl(host.ctx(), { url: '{host}/v1' }).url, 'https://eu.example.test:8443/v1')
      const path = stack(lang, { options: { base: 'https://api.example.test/v2/', server: { variable: { host: '/up' } } } })
      assert.equal(path.core.serverUrl(path.ctx(), { url: '{host}/v1' }).url, 'https://api.example.test/up/v1')
      const open = stack(lang)
      assert.deepEqual(open.core.serverUrl(open.ctx(), { url: '{host}/v1' }), { url: '{host}/v1', missing: ['host'] })
    })

    test(lang + ': a variable whose name apidef fills, such as one with a hyphen, is filled too', () => {
      const box = { url: 'https://upload.box.test/api/2.0', template: 'https://{box-upload-server}/api/2.0',
        variables: { 'box-upload-server': 'upload.box.test' } }
      const plain = stack(lang)
      assert.deepEqual(plain.core.serverUrl(plain.ctx(), box), { url: 'https://upload.box.test/api/2.0', missing: [] })
      const given = stack(lang, { options: { server: { variable: { 'box-upload-server': 'eu.box.test' } } } })
      assert.equal(given.core.serverUrl(given.ctx(), box).url, 'https://eu.box.test/api/2.0')
      assert.deepEqual(plain.core.serverUrl(plain.ctx(), { url: 'https://{tenant-id}.example.test' }).missing, ['tenant-id'])
    })

    test(lang + ': a server is an origin of the API as filled, and none while a variable is missing', () => {
      const given = stack(lang, { options: { base: 'https://api.example.test', server: { variable: { region: 'us' } } } })
      const point = { servers: [server] }
      assert.equal(given.core.apiOrigin(given.ctx(point), 'https://us.files.example.test/f'), true)
      assert.equal(given.core.apiOrigin(given.ctx(point), 'https://eu.files.example.test/f'), false)
      const open = stack(lang, { options: { base: 'https://api.example.test' } })
      assert.equal(open.core.apiOrigin(open.ctx({ servers: [{ url: 'https://{tenant}.example.test' }] }),
        'https://acme.example.test/f'), false)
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

    test(lang + ': the API itself is sent every credential, and a 403 there refreshes a token', async () => {
      arrivals.length = 0
      const s = signed()
      // The chain refreshes the scheme's first token as it resolves.
      await s.feature('secrets').resolve()
      tokens = 0
      const res = await s.utility.fetcher(s.ctx(), apibase + '/guarded', { method: 'GET', headers: apiHeaders() })
      assert.equal(res.status, 200)
      assert.equal(tokens, 1)
      const guarded = at('api').filter((a) => '/guarded' === a.url)
      assert.equal(guarded.length, 2)
      assert.equal(guarded[1].headers.authorization, 'Bearer ' + REFRESHED)
      for (const a of guarded) {
        assert.ok(null != a.headers['x-hmac'], 'the API was not sent a signature')
        assert.equal(a.headers['x-opt'], OPT)
      }
    })

    test(lang + ': another origin is sent no credential, and its 403 refreshes nothing', async () => {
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
      assert.equal(tokens, 0, 'a refusal from another origin refreshed a token')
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

    test(lang + ': a credential the link states is sent as stated, and masked for its call alone', async () => {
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
      assert.equal(s.clean.cleanSecret(s.ctx(), 'x-note', 'Token ' + STATED), false)
      assert.deepEqual(ctx.cleancfg.values.filter((v: string) => v.includes(STATED)), [])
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

    test(lang + ': a wrapper that moves a bare request to another URL or method fails it', async () => {
      const moved = (inner: any) => async (ctx: any, _url: string, def: any) => inner(ctx, otherhost + '/moved', def)
      const posted = (inner: any) => async (ctx: any, url: string, def: any) => inner(ctx, url, { ...def, method: 'POST' })
      for (const [label, wrap, word] of [['moves', moved, 'URL'], ['posts', posted, 'method']] as [string, any, string][]) {
        arrivals.length = 0
        const s = stack(lang, { wrap })
        const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed', { method: 'GET' })
        assert.equal(res instanceof Error, true, label + ': not refused')
        assert.equal(res.code, 'binary_link_refused', label)
        assert.ok(res.message.includes(word), res.message)
        assert.equal(arrivals.length, 0, label + ': a refused request was sent')
      }
    })

    test(lang + ': a wrapper that rebuilds a bare request without its mark leaves it bare', async () => {
      const rebuilt = (inner: any) => async (ctx: any, url: string, def: any) =>
        inner(ctx, url, { method: def.method, headers: { ...def.headers } })
      const added = (inner: any) => async (ctx: any, url: string, def: any) =>
        inner(ctx, url, { method: def.method, headers: { ...def.headers, authorization: 'Bearer ' + BEARER } })
      const features = [
        { name: 'hmac' },
        { name: 'secrets', options: { exchange: { active: true, url: apibase + '/token', statuses: [401, 403] } } },
      ]

      arrivals.length = 0
      tokens = 0
      const s = stack(lang, { features, wrap: rebuilt, set: credentialSet(HMAC_SCHEME, BEARER_TOKEN) })
      const ctx = s.ctx()
      const res: any = await s.core.bareRequest(ctx, declared + '/unauthorized',
        { method: 'GET', headers: { range: 'bytes=0-9' } })
      assert.equal(res.status, 401)
      assert.equal(s.client._hmac.signed, 0, 'a request to another origin was signed')
      assert.equal(tokens, 0, 'a refusal from another origin refreshed a token')
      assert.equal(at('other').length, 1)
      assert.deepEqual(leaked(at('other')[0]), [])
      assert.equal(at('other')[0].headers.range, 'bytes=0-9')
      assert.deepEqual(ctx.out.bare, [], 'the call still holds the record of a finished request')

      arrivals.length = 0
      const t = stack(lang, { features, wrap: added, set: credentialSet(HMAC_SCHEME, BEARER_TOKEN) })
      const refused: any = await t.core.bareRequest(t.ctx(), declared + '/landed', { method: 'GET' })
      assert.equal(refused instanceof Error, true, 'not refused')
      assert.equal(refused.code, 'binary_link_refused')
      assert.ok(refused.message.includes('authorization') && !refused.message.includes(BEARER), refused.message)
      assert.equal(arrivals.length, 0, 'a refused request was sent')
    })

    test(lang + ': a wrapper that rebuilds a bare request and moves it fails it', async () => {
      const moves: [string, (url: string) => string][] = [
        ['adds a query', (url) => url + '?added=1'],
        ['another host', () => otherhost + '/moved'],
      ]
      const features = [
        { name: 'hmac' },
        { name: 'secrets', options: { exchange: { active: true, url: apibase + '/token', statuses: [401, 403] } } },
      ]
      for (const [label, move] of moves) {
        for (const added of [{}, { authorization: 'Bearer ' + BEARER }] as Record<string, string>[]) {
          arrivals.length = 0
          tokens = 0
          const wrap = (inner: any) => async (ctx: any, url: string, def: any) =>
            inner(ctx, move(url), { method: def.method, headers: { ...def.headers, ...added } })
          const s = stack(lang, { features, wrap, set: credentialSet(HMAC_SCHEME, BEARER_TOKEN) })
          const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed', { method: 'GET' })
          assert.equal(res instanceof Error, true, label + ': not refused')
          assert.equal(res.code, 'binary_link_refused', label)
          assert.ok(res.message.includes('URL') && !res.message.includes(BEARER), res.message)
          assert.equal(s.client._hmac.signed, 0, label + ': a request to another origin was signed')
          assert.equal(arrivals.length, 0, label + ': a refused request was sent')
        }
      }
    })

    test(lang + ': a request to the API beside a bare one of the same call is the API\'s', async () => {
      arrivals.length = 0
      const wrap = (inner: any) => async (ctx: any, url: string, def: any) => {
        const own = await inner(ctx, apibase + '/ok', { method: 'GET', headers: {} })
        assert.equal(own.status, 200, own?.message)
        return inner(ctx, url, def)
      }
      const s = stack(lang, { features: [{ name: 'hmac' }], wrap })
      const res: any = await s.core.bareRequest(s.ctx(), declared + '/landed', { method: 'GET' })
      assert.equal(res.status, 200, res?.message)
      assert.deepEqual(arrivals.map((a) => a.origin + a.url + (null == a.headers['x-hmac'] ? '' : ' signed')),
        [apibase + '/ok signed', declared + '/landed'])
    })

    test(lang + ': cost, ratelimit and cache leave a bare request out of what they count', async () => {
      const sent: string[] = []
      const answer = async (_ctx: any, url: string, def: any) => {
        sent.push((def.bare ? 'bare ' : 'api ') + url)
        return new Response('{}', { status: 200, headers: { 'content-type': 'application/json', 'x-cost': '5' } })
      }
      const s = stack(lang, {
        base: answer,
        features: [
          { name: 'cost', options: { header: 'x-cost' } },
          { name: 'ratelimit', options: { rate: 100, burst: 3 } },
          { name: 'cache', options: { ttl: 10000 } },
        ],
      })
      for (let i = 0; i < 2; i++) {
        const res: any = await s.core.bareRequest(s.ctx(), declared + '/file', { method: 'GET' })
        assert.equal(res.status, 200)
      }
      assert.deepEqual(sent, ['bare ' + declared + '/file', 'bare ' + declared + '/file'])
      assert.equal(s.client._cost.total.attempts, 0)
      assert.equal(s.client._cost.last, undefined)
      assert.equal(s.feature('ratelimit')._tokens, 3)
      assert.equal(s.feature('cache')._store.size, 0)

      for (let i = 0; i < 2; i++) {
        await s.utility.fetcher(s.ctx(), apibase + '/ok', { method: 'GET', headers: apiHeaders() })
      }
      assert.deepEqual(sent.slice(2), ['api ' + apibase + '/ok'])
      assert.equal(s.client._cost.total.attempts, 1)
      assert.equal(s.client._cost.last.source, 'header')
      assert.ok(s.feature('ratelimit')._tokens < 3)
      assert.equal(s.feature('cache')._store.size, 1)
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

    test(lang + ': a hop to the declared server is signed again', async () => {
      arrivals.length = 0
      const s = stack(lang, { features: [{ name: 'hmac' }] })
      const res = await s.utility.fetcher(s.ctx(point()), apibase + '/up', { method: 'GET', headers: apiHeaders() })
      assert.equal(res.status, 200)
      assert.equal(s.client._hmac.signed, 2)
      const first = at('api')[0].headers['x-hmac']
      const again = at('other')[0].headers['x-hmac']
      assert.equal('string' === typeof first && 'string' === typeof again, true)
      assert.notEqual(again, first)
    })

    test(lang + ': once a chain leaves the API\'s origins, no later hop is signed, back on the API included',
      async () => {
        arrivals.length = 0
        const s = stack(lang, { features: [{ name: 'hmac' }] })
        const res = await s.utility.fetcher(s.ctx(point()), apibase + '/away-back',
          { method: 'GET', headers: apiHeaders() })
        assert.equal(res.status, 200)
        assert.equal(s.client._hmac.signed, 1)
        assert.deepEqual(arrivals.map((a) => a.where + ' ' + a.url + ' ' + (null == a.headers['x-hmac'] ? '-' : 'signed')),
          ['api /away-back signed', 'other /back -', 'api /home -'])
      })

    test(lang + ': cost reads a price only from an answer on the API\'s origins', async () => {
      for (const [path, pt, source] of [['/up', point(), 'header'], ['/up-other', point(), 'unit'],
        ['/up', {}, 'unit']] as [string, any, string][]) {
        const s = stack(lang, { features: [{ name: 'cost', options: { header: 'x-cost', unit: 1 } }] })
        const res = await s.utility.fetcher(s.ctx(pt), apibase + path, { method: 'GET', headers: apiHeaders() })
        assert.equal(res.status, 200, path)
        assert.equal(s.client._cost.last.source, source, path + ' ' + JSON.stringify(pt))
      }
    })

    test(lang + ': cost reads a price from an answer that names no origin, as one to a relative URL does', async () => {
      const answer = async () => new Response('{}',
        { status: 200, headers: { 'content-type': 'application/json', 'x-cost': '5' } })
      for (const base of ['', apibase]) {
        const s = stack(lang, { base: answer, options: { base },
          features: [{ name: 'cost', options: { header: 'x-cost', unit: 1 } }] })
        const res = await s.utility.fetcher(s.ctx(), '/planet/p01', { method: 'GET', headers: {} })
        assert.equal(res.status, 200)
        assert.equal(s.client._cost.last.source, 'header', JSON.stringify(base))
      }
    })

    test(lang + ': behind the cache, cost still reads no price from an answer another origin gave', async () => {
      const s = stack(lang, { features: [
        { name: 'cache', options: { ttl: 10000 } },
        { name: 'cost', options: { header: 'x-cost', unit: 1 } },
      ] })
      for (const round of ['stored', 'replayed']) {
        const res = await s.utility.fetcher(s.ctx(point()), apibase + '/up-other',
          { method: 'GET', headers: apiHeaders() })
        assert.equal(res.status, 200, round)
        assert.equal(res.url, otherhost + '/landed', round)
        assert.equal(s.client._cost.last.source, 'unit', round)
      }
      assert.equal(s.feature('cache')._store.size, 1)
    })
  }
})


// A handle call by a link sends the request that asks for the link and, within
// the same call, the request at the link's URL, the leg.
describe('otherorigin: the requests of a call by a link', () => {
  const DAY = 86400000

  for (const lang of LANGS) {
    const linked = (s: Stack, link: any, over: any = {}): any => {
      const ctx = s.ctx()
      ctx.ctrl.transfer = { via: 'link', leg: true, direction: 'read', link, ...over }
      return ctx
    }

    test(lang + ': an attempt the timeout gave up on is still bare when a wrapper rebuilds it late', async () => {
      arrivals.length = 0
      const s = stack(lang, { features: [{ name: 'hmac' }] })
      const signer = s.utility.fetcher
      const late: Promise<any>[] = []
      s.utility.fetcher = (ctx: any, url: string, def: any) => {
        const sent = new Promise((resolve) => setTimeout(resolve, 60))
          .then(() => signer(ctx, url, { method: def.method, headers: { ...def.headers } }))
        late.push(sent)
        return sent
      }
      const timeout = new (featureClass(lang, 'timeout'))()
      timeout.init(s.rootctx, { active: true, ms: 5 })
      const ctx = s.ctx()
      const res: any = await s.core.bareRequest(ctx, declared + '/landed', { method: 'GET', headers: { range: 'bytes=0-9' } })
      assert.equal(res.code, 'timeout')
      assert.deepEqual(ctx.out.bare, [])
      assert.equal(at('other').length, 0)
      await Promise.all(late)
      assert.equal(at('other').length, 1)
      assert.deepEqual(leaked(at('other')[0]), [])
      assert.equal(s.client._hmac.signed, 0, 'a request to another origin was signed')
      assert.equal(at('other')[0].headers.range, 'bytes=0-9')
    })

    test(lang + ': a rebuilt request is held to the latest bare one for its URL', async () => {
      const wrap = (inner: any) => async (ctx: any, url: string, def: any) =>
        inner(ctx, url, { method: def.method, headers: { ...def.headers } })
      arrivals.length = 0
      const s = stack(lang, { wrap })
      const ctx = s.ctx()
      for (const headers of [{}, { range: 'bytes=4-', 'if-range': '"v1"' }]) {
        const res: any = await s.core.bareRequest(ctx, declared + '/landed', { method: 'GET', headers })
        assert.equal(res.status, 200, res?.message)
      }
      assert.deepEqual(at('other').map((a) => a.headers.range), [undefined, 'bytes=4-'])
    })

    test(lang + ': after a bare leg, one to an origin only the link declares is the API\'s', async () => {
      const send = async (s: Stack, ctx: any): Promise<any> =>
        s.utility.fetcher(ctx, declared + '/landed', { method: 'GET', headers: apiHeaders(), transfer: ctx.ctrl.transfer })
      arrivals.length = 0
      const s = stack(lang, { features: [{ name: 'hmac' }] })
      const ctx = linked(s, { origins: [declared] })
      const first: any = await s.core.bareRequest(ctx, otherhost + '/denied', { method: 'GET' })
      assert.equal(first.status, 403)
      const second = await send(s, ctx)
      assert.equal(second.status, 200, second?.message)
      assert.deepEqual(at('other').map((a) => a.origin + ' ' + (null == a.headers['x-hmac'] ? '-' : 'signed')),
        [otherhost + ' -', declared + ' signed'])

      arrivals.length = 0
      const t = stack(lang, { features: [{ name: 'hmac' }] })
      const undeclared = linked(t, {})
      await t.core.bareRequest(undeclared, otherhost + '/denied', { method: 'GET' })
      const refused = await send(t, undeclared)
      assert.equal(refused.code, 'binary_link_refused')
      assert.deepEqual(at('other').map((a) => a.origin), [otherhost])
    })

    test(lang + ': a redirect of a leg keeps the credential between the API\'s origins and the link\'s', async () => {
      const cases: [any, string | undefined][] = [
        [{ origins: [declared] }, 'Bearer ' + BEARER], [{ origins: [otherhost] }, undefined], [{}, undefined]]
      for (const [link, sent] of cases) {
        arrivals.length = 0
        const s = stack(lang)
        const ctx = linked(s, link)
        const res: any = await s.core.fetcher(ctx, declared + '/back',
          { method: 'GET', headers: apiHeaders(), transfer: ctx.ctrl.transfer })
        assert.equal(res.status, 200, res?.message)
        assert.deepEqual(at('api').map((a) => a.url), ['/home'])
        assert.equal(at('api')[0].headers.authorization, sent, JSON.stringify(link))
      }
    })

    test(lang + ': the request for a link is no file transfer, also once a wrapper has rebuilt it', async () => {
      const { transferOf, transferMoved } = utilityModule(lang, 'TransferUtility')
      const s = stack(lang)
      const asking = linked(s, undefined, { leg: false, slot: 'audio', count: 4 })
      assert.equal(transferOf(asking), undefined)
      assert.equal(transferOf(asking, { method: 'POST' }), undefined)
      assert.deepEqual(transferMoved(asking), { slot: 'audio', direction: 'read', via: 'link', bytes: 4 })
      const leg = linked(s, {}, { slot: 'audio' })
      assert.equal(transferOf(leg, { method: 'GET' }), leg.ctrl.transfer)
      const direct = s.ctx()
      direct.ctrl.transfer = { direction: 'read', slot: 'audio', count: 4 }
      assert.equal(transferOf(direct), direct.ctrl.transfer)
      assert.deepEqual(transferMoved(direct), { slot: 'audio', direction: 'read', bytes: 4 })

      // Without a transfer the deadline of the timeout feature holds the request.
      const slow = async () => new Promise((resolve) => setTimeout(() => resolve(new Response('{}')), DAY).unref())
      const t = stack(lang, { base: slow, features: [{ name: 'timeout', options: { ms: 10 } }] })
      const res: any = await t.utility.fetcher(linked(t, undefined, { leg: false }), apibase + '/ok', { method: 'GET' })
      assert.equal(res.code, 'timeout')
    })

    test(lang + ': where a link may lead a file transfer', () => {
      const { linkRefusal } = utilityModule(lang, 'TransferUtility')
      const why = (hosts: string[], from: string | undefined, to: string): string | undefined =>
        linkRefusal(stack(lang, { options: { feature: { binary: { hosts } } } }).ctx(),
          null == from ? undefined : new URL(from), new URL(to))
      const API = 'https://api.example.test/v1/link'
      const LOCAL = 'http://127.0.0.1:8080/link'
      const passes: [string[], string | undefined, string][] = [
        [[], API, 'https://api.example.test/file'], [[], API, 'https://files.example.test/f?sig=1'],
        [[], LOCAL, 'http://127.0.0.1:8080/file'], [[], LOCAL, 'http://localhost:9000/file'],
        [[], undefined, 'https://files.example.test/f'], [['files.example.test'], API, 'https://files.example.test/f'],
        [['files.example.test'], API, 'https://api.example.test/file'],
        [['minio.example.test'], 'http://api.example.test/link', 'http://minio.example.test/f'],
        [['minio.example.test:9000'], 'http://api.example.test/link', 'http://minio.example.test:9000/f'],
      ]
      for (const [hosts, from, to] of passes) {
        assert.equal(why(hosts, from, to), undefined, from + ' -> ' + to + ' ' + hosts)
      }
      const refused: [string[], string | undefined, string, RegExp][] = [
        [[], API, 'ftp://files.example.test/f', /leaves http and https/],
        [[], API, 'file:///etc/passwd', /leaves http and https/],
        [[], API, 'http://api.example.test/file', /leaves https for http/],
        [['files.example.test'], API, 'http://files.example.test/f', /leaves https for http/],
        [[], 'http://api.example.test/link', 'http://files.example.test/f', /only over https/],
        [[], LOCAL, 'http://files.example.test/f', /only over https/],
        [[], undefined, 'http://127.0.0.1/f', /only over https/],
        [[], API, 'https://user@files.example.test/f', /user name or a password/],
        [[], API, 'https://user:pw@api.example.test/f', /user name or a password/],
        [['files.example.test'], API, 'https://other.example.test/f', /hosts option/],
      ]
      for (const [hosts, from, to, reason] of refused) {
        assert.match(String(why(hosts, from, to)), reason, from + ' -> ' + to + ' ' + hosts)
      }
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
    const sv = `main: kit: entity: planet: op: load: points: [ { sv: [ { url: '${declared}' } ] } ]\n` +
      `main: kit: entity: planet: op: update: points: [ { sv: [ { url: '${declared}/{ver}', variables: { ver: {} } } ] } ]\n` +
      `main: kit: entity: planet: op: patch: points: [ { sv: [ { url: '${declared}/{zone}', variables: { zone: {} } } ] } ]\n` +
      `main: kit: option: 'server.variable': default: { zone: 'z1' }\n` +
      `main: kit: entity: voice: ${JSON.stringify({
        alias: { field: {} }, name: 'voice',
        fields: { text: { h: 'text', n: 'text', r: false, t: '`$STRING`' } },
        op: { create: { name: 'create', points: [{
          g: { params: [{ k: 'param', n: 'way', or: 'way', r: true, t: '`$STRING`' }] }, m: 'POST', o: '/voice/{way}',
          s: [{ lit: 'voice' }, { var: 'way' }], q: { exist: ['way'] }, t: { req: '`reqdata`', res: '`body`' },
          bf: ['text'], br: ['text'], rs: { kind: 'raw', media: 'audio/mpeg', binary: true }, sv: [{ url: declared }],
        }] } },
      })}\n` + `main: kit: flow: BasicVoiceFlow: { entity: 'voice', kind: 'basic', name: 'BasicVoiceFlow', step: [] }\n`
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

    test(lang + ': a call goes on from its answer where its transfer says how, and fails with what that reports',
      async () => {
        const client = new SDK[lang]({ token: BEARER, base: apibase, headers: headers() })
        const seen: any[] = []
        const load = (id: string, then: (ctx: any) => any) => client.Planet().load({ id }, { transfer: {
          via: 'link', answered: async (ctx: any) => {
            await new Promise((resolve) => setTimeout(resolve, 5))
            seen.push([id, ctx.result.status, ctx.result.ok, ctx.result.body])
            await then(ctx)
          } } })
        const planet = await load('plain', () => undefined)
        assert.equal(planet.data().ok, true)
        assert.deepEqual(seen, [['plain', 200, false, { ok: true }]])
        await assert.rejects(load('reported', (ctx) => {
          ctx.result.err = ctx.error('leg_failed', 'the leg failed')
        }), (err: any) => 'leg_failed' === err.code)
        await assert.rejects(load('thrown', () => { throw new Error('the leg threw') }), /the leg threw/)
        await assert.rejects(load('denied', () => undefined), (err: any) => 403 === err.status)
        assert.deepEqual(seen.map(([id]) => id), ['plain', 'reported', 'thrown'])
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

    test(lang + ': an operation that declares a server goes to it, unless the caller gives a base', async () => {
      arrivals.length = 0
      await new SDK[lang]({ token: BEARER, headers: headers() }).Planet().load({ id: 'p01' })
      const got = at('other')
      assert.deepEqual(got.map((a) => a.origin + a.url), [declared + '/planet/p01'])
      assert.equal(got[0].headers.authorization, 'Bearer ' + BEARER)
      assert.equal(at('api').length, 0)

      arrivals.length = 0
      await new SDK[lang]({ token: BEARER, base: apibase, headers: headers() }).Planet().load({ id: 'p01' })
      assert.deepEqual(at('api').map((a) => a.url), ['/planet/p01'])
      assert.equal(at('other').length, 0)
    })

    test(lang + ': a server variable takes the server option, and a call fails where it has no value', async () => {
      arrivals.length = 0
      const given = new SDK[lang]({ token: BEARER, headers: headers(), server: { variable: { ver: 'v9' } } })
      await given.Planet().update({ id: 'p01', title: 'Moved' })
      assert.deepEqual(at('other').map((a) => a.method + ' ' + a.origin + a.url), ['PUT ' + declared + '/v9/planet/p01'])

      arrivals.length = 0
      const unset = new SDK[lang]({ token: BEARER, headers: headers() })
      await assert.rejects(unset.Planet().update({ id: 'p01', title: 'Moved' }), (err: any) =>
        'server_var_required' === err.code && err.message.includes('\'ver\'') && err.message.includes('server.variable'))
      assert.equal(arrivals.length, 0)
    })

    test(lang + ': the server variable option\'s own default fills a server, unless the caller sets the option', async () => {
      const sent = () => at('other').map((a) => a.method + ' ' + a.origin + a.url)
      arrivals.length = 0
      await new SDK[lang]({ token: BEARER, headers: headers() }).Planet().patch({ id: 'p01', title: 'Moved' })
      assert.deepEqual(sent(), ['PATCH ' + declared + '/z1/planet/p01'])

      arrivals.length = 0
      const zoned = new SDK[lang]({ token: BEARER, headers: headers(), server: { variable: { zone: 'z2' } } })
      await zoned.Planet().patch({ id: 'p01', title: 'Moved' })
      assert.deepEqual(sent(), ['PATCH ' + declared + '/z2/planet/p01'])

      arrivals.length = 0
      const versioned = new SDK[lang]({ token: BEARER, headers: headers(), server: { variable: { ver: 'v9' } } })
      await assert.rejects(versioned.Planet().patch({ id: 'p01', title: 'Moved' }), (err: any) =>
        'server_var_required' === err.code && err.message.includes('\'zone\''))
      assert.equal(arrivals.length, 0)
    })

    test(lang + ': the data a file is asked for with goes to the server its operation declares, or to the base', async () => {
      for (const [base, origin] of [[undefined, declared], [apibase, apibase]] as [string | undefined, string][]) {
        arrivals.length = 0
        const client = new SDK[lang]({ token: BEARER, ...(null == base ? {} : { base }), headers: headers() })
        const got = await client.Voice({ way: 'own', text: 'Hello' }).binary().bytes()
        assert.equal(Buffer.from(got).toString(), 'VOICE')
        assert.deepEqual(arrivals.map((a) => [a.method + ' ' + a.origin + a.url, a.body, a.headers.authorization]),
          [['POST ' + origin + '/voice/own', '{"text":"Hello"}', 'Bearer ' + BEARER]])
      }
    })

    // A hop that keeps the data is an upload's, and stays on its origin; one that drops it is a download's.
    test(lang + ': that data follows no redirect to another origin, a server of the API\'s included', async () => {
      const own = [undefined, apibase] as (string | undefined)[]
      for (const base of own) {
        const away = null == base ? 'base' : 'declared'
        for (const way of ['307-elsewhere', '308-elsewhere', '307-' + away, '308-' + away]) {
          arrivals.length = 0
          const client = new SDK[lang]({ token: BEARER, ...(null == base ? {} : { base }), headers: headers() })
          await assert.rejects(client.Voice({ way, text: 'Hello' }).binary().bytes(),
            (err: any) => 'binary_redirect_refused' === err.code, way)
          assert.deepEqual(arrivals.map((a) => a.origin + a.url), [(base ?? declared) + '/voice/' + way])
        }
      }
      for (const way of ['301-elsewhere', '302-elsewhere', '303-elsewhere']) {
        arrivals.length = 0
        const client = new SDK[lang]({ token: BEARER, headers: headers() })
        const got = await client.Voice({ way, text: 'Hello' }).binary().bytes()
        assert.equal(Buffer.from(got).toString(), 'VOICE')
        const [first, landed] = arrivals
        assert.deepEqual([first.body, first.headers.authorization], ['{"text":"Hello"}', 'Bearer ' + BEARER])
        assert.deepEqual([landed.method, landed.origin + landed.url, landed.body],
          ['GET', otherhost + '/voice/landed', ''])
        assert.deepEqual(['authorization', 'cookie', 'content-type'].map((name) => landed.headers[name]),
          [undefined, undefined, undefined])
      }
    })

    test(lang + ': the check of a request to another origin sits in front of a caller\'s transport and the mock',
      async () => {
        const sent: string[] = []
        const mine = async (_ctx: any, url: string, def: any) => {
          sent.push(def.credentials + ' ' + url + ' ' + JSON.stringify(def.headers))
          return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
        }
        const built = (): any => ({
          method: 'GET', headers: { range: 'bytes=0-9' },
          bare: Object.freeze({ url: declared + '/file', method: 'GET', headers: Object.freeze({ range: 'bytes=0-9' }) }),
        })
        const clients = [new SDK[lang]({ token: BEARER, base: apibase, utility: { fetcher: mine } }), SDK[lang].test()]
        for (const client of clients) {
          const ctx = client._utility.makeContext({ opname: 'direct' }, client._rootctx)
          const added = built()
          added.headers.authorization = 'Bearer ' + BEARER
          for (const [url, def] of [[declared + '/file', added], [otherhost + '/file', built()]] as [string, any][]) {
            const res = await client._utility.fetcher(ctx, url, def)
            assert.equal(res instanceof Error, true, url + ': not refused')
            assert.equal(res.code, 'binary_link_refused', url)
          }
        }
        assert.deepEqual(sent, [])
        const ctx = clients[0]._utility.makeContext({ opname: 'direct' }, clients[0]._rootctx)
        const res = await clients[0]._utility.fetcher(ctx, declared + '/file', built())
        assert.equal(res.status, 200)
        assert.deepEqual(sent, ['omit ' + declared + '/file {"range":"bytes=0-9"}'])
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
