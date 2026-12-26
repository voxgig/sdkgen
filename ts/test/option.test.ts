import { test, describe } from 'node:test'
import { deepStrictEqual, match, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { Aontu } from 'aontu'
import { getModelPath } from '@voxgig/apidef'

import {
  optionSpec, optionTable, featureOptionSpec, requiredOptions, warnFeatureDefaults, warnIdleRequired,
} from '../dist/helpers/optspec'
import { clientPairs, optionMap, optionPairs, optionPath } from '../dist/helpers/optionkey'
import { configDefinition, configPlaced } from '../dist/utility'
import { applyFacts, fact, warnCredentialNames, warnUnusedCredentials } from '../dist/helpers/facts'
import { sentinel } from '../dist/helpers/canonSpec'
import { refuseBrokenTargets } from '../dist/helpers/targetguard'

import {
  KIT, SCAFFOLD, API_MODEL, AUTH_REQUIRED, makeModel, BASIC_TEMPLATED, REQUIRED_OPTIONS, bundledModule, OWNED_TARGET,
} from './generateharness'
import { PAYCONEX_MODEL } from './hmacvectors'
import { sandboxLoad } from './featureharness'

const { jsObject } = bundledModule('ts')
// The struct port a client validates its options with, as the fact pass does.
const { validate } = require(Path.join(SCAFFOLD, 'tm', 'js', 'src', 'utility', 'StructUtility.js'))


const BT = String.fromCharCode(96)
const S = (name: string) => `'${BT}$${name}${BT}'`

const FEATURES = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((f: string) => f.endsWith('.aontu') && !f.includes('-index'))
  .map((f: string) => f.replace(/\.aontu$/, '')).sort()


function records(model: any): Record<string, any> {
  return fact(model.main[KIT], 'option')
}


describe('option records: the shipped set', () => {

  test('each option is set at its id, and the keys it replaced are its `was`', () => {
    const rec = records(makeModel(['ts']))
    const at = (id: string) => [rec[id].active, rec[id].path, rec[id].was]
    deepStrictEqual(at('path.prefix'), [true, 'path.prefix', ['prefix']])
    deepStrictEqual(at('path.suffix'), [true, 'path.suffix', ['suffix']])
    deepStrictEqual(at('limit.buffer'), [true, 'limit.buffer', ['maxBuffer']])
    deepStrictEqual(at('server.name'), [true, 'server.name', ['server']])
    deepStrictEqual(at('server.variable'), [true, 'server.variable', ['server']])
    deepStrictEqual(at('auth.active'), [true, 'auth.active', []])
    deepStrictEqual(at('auth.scheme'), [true, 'auth.scheme', []])
    deepStrictEqual(at('system.now'), [true, 'system.now', []])
    for (const id of Object.keys(rec)) {
      strictEqual(rec[id].path, id, id + ' is set somewhere other than its id')
    }
  })

  test('each credential is named for its role, and one no scheme reads is off', () => {
    const rec = records(makeModel(['ts']))
    const at = (id: string) => [rec[id].active, rec[id].was, rec[id].secret]
    deepStrictEqual(at('apikey'), [false, [], true])
    deepStrictEqual(at('token'), [false, ['apikey'], true])
    deepStrictEqual(at('username'), [false, ['apikey'], true])
    deepStrictEqual(at('password'), [false, ['secret'], true])
    deepStrictEqual(at('key.id'), [false, ['apikey'], true])
    deepStrictEqual(at('key.secret'), [false, ['secret'], true])
    deepStrictEqual(at('client.id'), [false, ['feature.secrets.exchange.clientid'], true])
    deepStrictEqual(at('client.secret'), [false, ['feature.secrets.exchange.clientsecret'], true])
    deepStrictEqual(at('client.scope'), [false, ['feature.secrets.exchange.scope'], false])
    deepStrictEqual(at('refresh'), [false, ['feature.secrets.exchange.refresh'], true])
    ok(!('secret' in rec), 'secret is an option')
  })

  test('an option no client reads is retired, with its reason', () => {
    const rec = records(makeModel(['ts']))
    for (const id of ['auth.basic', 'auth.in', 'entity', 'test.entity']) {
      deepStrictEqual([rec[id].active, '' !== rec[id].reason], [false, true], id)
    }
  })

  test('the binary feature\'s options take their canonical names', () => {
    const rec = records(makeModel(['ts'], undefined, '', ['binary']))
    const at = (id: string) => [rec[id].path, rec[id].key, rec[id].was, rec[id].default]
    deepStrictEqual(at('feature.binary.size.max'),
      ['feature.binary.size.max', 'maxBytes', ['feature.binary.maxBytes'], 1073741824])
    deepStrictEqual(at('feature.binary.digest.required'),
      ['feature.binary.digest.required', 'requireDigest', ['feature.binary.requireDigest'], false])
    deepStrictEqual(at('feature.binary.session.chunk'),
      ['feature.binary.session.chunk', 'session.chunk', [], 8388608])
    deepStrictEqual(at('feature.binary.session.attempts'),
      ['feature.binary.session.attempts', 'session.attempts', [], 5])
    ok(!('feature.binary.maxBytes' in rec) && !('feature.binary.session' in rec))
  })

  test('netsim\'s latency is two numbers, and the test feature\'s net takes netsim\'s names', () => {
    const rec = records(makeModel(['ts'], undefined, '', ['test', 'log', 'netsim']))
    const at = (id: string) => [rec[id].key, rec[id].was]
    deepStrictEqual(at('feature.netsim.latency.min'), ['latency.min', []])
    deepStrictEqual(at('feature.netsim.latency.max'), ['latency.max', []])
    deepStrictEqual(at('feature.test.net.fail.times'), ['net.failTimes', ['feature.test.net.failTimes']])
    deepStrictEqual(at('feature.test.net.fail.status'), ['net.failStatus', ['feature.test.net.failStatus']])
    deepStrictEqual(at('feature.test.net.error.times'), ['net.errorTimes', ['feature.test.net.errorTimes']])
    deepStrictEqual(at('feature.test.net.latency.min'), ['net.latency.min', []])
    ok(!('feature.netsim.latency' in rec) && !('feature.test.net' in rec))
  })

  test('the secrets exchange is a record per setting, and its credentials are client options', () => {
    const rec = records(makeModel(['ts'], undefined, '', ['test', 'log', 'secrets']))
    const exchange = Object.keys(rec).filter((id) => id.startsWith('feature.secrets.exchange.')).sort()
    deepStrictEqual(exchange, ['active', 'grant', 'method', 'path', 'redirect', 'request', 'response',
      'retries', 'statuses', 'url'].map((key) => 'feature.secrets.exchange.' + key))
    deepStrictEqual(['client.id', 'client.secret', 'client.scope', 'refresh']
      .map((id) => [rec[id].active, rec[id].serves]), [
      [true, { feature: 'secrets', key: 'exchange.clientid' }],
      [true, { feature: 'secrets', key: 'exchange.clientsecret' }],
      [true, { feature: 'secrets', key: 'exchange.scope' }],
      [true, { feature: 'secrets', key: 'exchange.refresh' }],
    ])
    strictEqual(model0Secrets().name, '', 'the chain is asked by option id')
  })

  test('every record has a group and a description, every feature\'s included', () => {
    const all = Object.values(records(makeModel(['ts'], undefined, '', FEATURES))) as any[]
    deepStrictEqual([...new Set(all.map((r) => r.feature).filter((f) => null != f))].sort(),
      FEATURES)
    for (const r of all) {
      ok('' !== r.group && '' !== r.desc, r.name)
    }
  })

  test('a feature\'s option block names only options its config declares', () => {
    const kit = makeModel(['ts'], undefined, '', FEATURES).main[KIT]
    for (const name of FEATURES) {
      const feat = kit.feature[name]
      const declared = new Set(['active', ...Object.keys(feat.config.options || {}),
        ...Object.keys(feat.config.optspec || {})])
      for (const key of Object.keys(feat.option || {})) {
        ok(declared.has(key.split('.')[0]), name + ': option block names `' + key + '`')
      }
    }
  })

  test('a feature option is a record under its canonical name, set at it, read at its key', () => {
    const rec = records(makeModel(['ts'], undefined, '', ['retry']))
    const retry = Object.values(rec).filter((r: any) => 'retry' === r.feature)
    deepStrictEqual(retry.map((r: any) => [r.name, r.path, r.key]), [
      ['feature.retry.active', 'feature.retry.active', 'active'],
      ['feature.retry.factor', 'feature.retry.factor', 'factor'],
      ['feature.retry.max', 'feature.retry.max', 'max'],
      ['feature.retry.delay.max', 'feature.retry.delay.max', 'maxDelay'],
      ['feature.retry.delay.min', 'feature.retry.delay.min', 'minDelay'],
      ['feature.retry.count', 'feature.retry.count', 'retries'],
      ['feature.retry.statuses', 'feature.retry.statuses', 'statuses'],
      ['feature.retry.jitter', 'feature.retry.jitter', 'jitter'],
      ['feature.retry.sleep', 'feature.retry.sleep', 'sleep'],
    ])
    deepStrictEqual([rec['feature.retry.count'].default, rec['feature.retry.count'].was],
      [2, ['feature.retry.retries']])
    strictEqual(rec['feature.retry.sleep'].type, sentinel('FUNCTION'))
  })

  test('a feature\'s spec types each option at its path, the maps above it optional', () => {
    const model = makeModel(['ts'], undefined, '', ['retry', 'netsim', 'secrets'])
    const own: any = (optionSpec(model, 'ts') as any).feature.retry[2]
    deepStrictEqual(Object.keys(own).sort(),
      ['active', 'count', 'delay', 'factor', 'jitter', 'max', 'sleep', 'statuses'])
    const optional = (spec: any) => [sentinel('NOF'), { min: 1 }, spec, sentinel('NIL')]
    deepStrictEqual(own.delay, optional({
      max: optional(sentinel('NUMBER')), min: optional(sentinel('NUMBER')),
    }))
    const spec = { feature: (optionSpec(model, 'ts') as any).feature }
    for (const ok_ of [{}, { retry: { delay: {} } }, { retry: { delay: { min: 5 } } },
      { netsim: { latency: { min: 10, max: 20 } } }]) {
      deepStrictEqual(Object.keys(validate({ feature: ok_ }, spec).feature).sort(),
        Object.keys(ok_).sort(), JSON.stringify(ok_))
    }
    throws(() => validate({ feature: { retry: { delay: { min: 'soon' } } } }, spec),
      /field feature\.retry .* but found map: \{delay:\{min:soon\}\}/)
    throws(() => validate({ feature: { retry: { retries: 3 } } }, spec), /retries/)
    throws(() => validate({ feature: { netsim: { latency: 20 } } }, spec), /latency:20/)
  })

  // A project moving a feature's option deeper inside the feature: the maps
  // between are optional, and the leaf keeps the type.
  test('a feature option moved beneath a map of its own is typed at its leaf', () => {
    const model = makeModel(['ts'], undefined,
      `main: kit: option: 'feature.retry.sleep': path: 'feature.retry.hook.sleep'`, ['retry'])
    const spec = { feature: (optionSpec(model, 'ts') as any).feature }
    for (const given of [{}, { hook: {} }, { hook: { sleep: () => undefined } }]) {
      ok(validate({ feature: { retry: given } }, spec), JSON.stringify(given))
    }
    throws(() => validate({ feature: { retry: { hook: { sleep: 'x' } } } }, spec),
      /field feature\.retry .*hook:\[nof,\{min:1\},\{sleep:\[nof,\{min:1\},function,nil\]\},nil\].* but found map: \{hook:\{sleep:x\}\}/)
    throws(() => validate({ feature: { retry: { sleep: () => undefined } } }, spec), /sleep/)
  })

  test('the spec is a fact, and the same for a target with every feature', () => {
    const model = makeModel(['ts'], undefined, '', ['retry'])
    deepStrictEqual(optionSpec(model, 'ts'), fact(model.main[KIT], 'optspec'))
  })
})


function model0Secrets(): any {
  return makeModel(['ts'], undefined, '', ['test', 'log', 'secrets']).main[KIT].feature.secrets
    .config.options
}


describe('option records: a project changes them', () => {

  test('a client option moves, takes a new default, retires, or is added', () => {
    const model = makeModel(['ts'], undefined, `
main: kit: option: {
  base: default: 'https://api.example.test'
  'path.suffix': active: false
  region: { type: ${S('STRING')}, desc: 'The region.' }
  'path.prefix': path: 'route.prefix'
}`)
    const spec: any = optionSpec(model, 'ts')
    strictEqual(spec.base, 'https://api.example.test')
    deepStrictEqual(spec.path, undefined)
    strictEqual(spec.region, sentinel('STRING'))
    deepStrictEqual(spec.route, { prefix: '' })
  })

  test('validation takes a required option left out, whatever its type', () => {
    const model = makeModel(['ts'], undefined, `main: kit: option: {
  zone: type: ${S('STRING')}
  region: { type: ${S('STRING')}, required: true }
  tags: { type: { mode: ${S('STRING')} }, required: true }
  'tags.level': { default: 1 }
  sites: { type: ${S('LIST')}, required: true }
  label: { type: { ${S('CHILD')}: ${S('STRING')} }, required: true }
  shard: { type: ${S('INTEGER')}, default: 4, required: true }
}`)
    const absent = (spec: any) => [sentinel('NOF'), { min: 1 }, spec, sentinel('NIL')]
    const spec: any = optionSpec(model, 'ts')
    deepStrictEqual([spec.zone, spec.region, spec.sites], [sentinel('STRING'), absent(sentinel('STRING')),
      absent(sentinel('LIST'))])
    deepStrictEqual(spec.tags, absent({ level: 1, mode: sentinel('STRING') }))
    deepStrictEqual([spec.label, spec.shard], [{ [sentinel('CHILD')]: sentinel('STRING') }, sentinel('INTEGER')])

    const row = (id: string) => fact(model.main[KIT], 'optdoc')[id].type.raw
    deepStrictEqual(['zone', 'region', 'sites', 'limit.buffer'].map(row),
      ['string', 'string', 'list', 'number | nil'])
  })

  test('a feature option moves or retires by its id', () => {
    const model = makeModel(['ts'], undefined, `
main: kit: option: 'feature.retry.count': path: 'feature.retry.attempts'
main: kit: option: 'feature.retry.jitter': active: false`, ['retry'])
    const own = (optionSpec(model, 'ts') as any).feature.retry[2]
    ok('attempts' in own && !('count' in own) && !('retries' in own) && !('jitter' in own),
      Object.keys(own).join())
    strictEqual(records(model)['feature.retry.count'].desc, 'Attempts after the first.')
  })

  const warnings = (warn: (model: any, log: any) => void, model: any): any[] => {
    const warned: any[] = []
    warn(model, { warn: (w: any) => warned.push(w) })
    return warned
  }

  test('a default on a feature option\'s record changes nothing, and is warned of with what does', () => {
    const features = ['retry', 'test', 'secrets']
    const model = makeModel(['ts'], undefined, `main: kit: option: {
  'feature.retry.count': default: 5
  'feature.retry.delay.min': { default: 10, path: 'retry.wait' }
  'feature.retry.factor': default: 2
  'feature.test.net.fail.times': default: 3
  'feature.secrets.exchange.path': { default: '/token', secret: true }
  'limit.buffer': default: 7
}`, features)
    const warned = warnings(warnFeatureDefaults, model)
    deepStrictEqual(warned.map((w: any) => [w.point, w.option, w.write]), [
      ['option-default', 'feature.retry.delay.min',
        'main: kit: feature: retry: config: options: minDelay: 10'],
      ['option-default', 'feature.retry.count', 'main: kit: feature: retry: config: options: retries: 5'],
      ['option-default', 'feature.secrets.exchange.path',
        'main: kit: feature: secrets: config: options: exchange: path: ...'],
      ['option-default', 'feature.test.net.fail.times',
        'main: kit: feature: test: config: options: net: failTimes: 3'],
    ])
    match(warned[1].note, /the default of option `feature\.retry\.count` changes nothing: .* retries: 5$/)
    ok(!JSON.stringify(warned).includes('/token'), 'a secret was printed')

    const rec = records(model)
    deepStrictEqual([rec['feature.retry.count'].default, rec['feature.retry.delay.min'].default,
      rec['limit.buffer'].default], [2, 50, 7])
    const plain = makeModel(['ts'], undefined, `main: kit: option: {
  'feature.retry.delay.min': path: 'retry.wait'
  'limit.buffer': default: 7
}`, features)
    deepStrictEqual(configDefinition(withConst(model), 'ts').def, configDefinition(withConst(plain), 'ts').def)
    deepStrictEqual(optionSpec(model, 'ts'), optionSpec(plain, 'ts'))
    deepStrictEqual(warnings(warnFeatureDefaults, plain), [])
    deepStrictEqual(warnings(warnFeatureDefaults, applyFacts(model)), warned, 'a second fact pass')
  })

  test('each place that warning names is where a client starts the option from', () => {
    const start = (extra: string) => configDefinition(withConst(makeModel(['ts'], undefined, extra,
      ['retry', 'test'])), 'ts').def.feature
    const written = warnings(warnFeatureDefaults, makeModel(['ts'], undefined, `main: kit: option: {
  'feature.retry.count': default: 5
  'feature.test.net.fail.times': default: 3
}`, ['retry', 'test'])).map((w: any) => w.write).join('\n')
    deepStrictEqual([start('').retry.options.count, start('').test.options.net?.fail?.times], [2, undefined])
    deepStrictEqual([start(written).retry.options.count, start(written).test.options.net.fail.times], [5, 3])
    deepStrictEqual(warnings(warnFeatureDefaults, makeModel(['ts'], undefined, written, ['retry', 'test'])), [])
  })

  test('a required option every client starts with a value of is warned of, and no other', () => {
    const warned = (extra: string, api?: string) => warnings(warnIdleRequired,
      makeModel(['ts'], undefined, extra, ['test', 'log', 'retry'], undefined, api))
    const idle = warned(`main: kit: option: {
  headers: required: true
  'feature.retry.count': required: true
  'feature.retry.jitter': required: true
  'clean.keys': required: true
  'limit.buffer': required: true
  'path.prefix': required: true
  base: required: true
  region: { default: '', required: true }
  zone: { default: 'eu', required: true, secret: true }
  shard: { type: ${S('INTEGER')}, default: 4, required: true }
}`)
    deepStrictEqual(idle.map((w: any) => [w.point, w.option]), [
      ['option-required', 'clean.keys'], ['option-required', 'headers'], ['option-required', 'shard'],
      ['option-required', 'zone'], ['option-required', 'feature.retry.count'],
    ])
    match(idle[1].note, /each starts from \{"content-type":"application\/json"\}\.$/)
    match(idle[3].note, /each starts from a default\.$/)
    match(idle[4].note,
      /option `feature\.retry\.count` is marked required, which refuses no client .*: each starts from 2\.$/)

    const required = 'main: kit: option: base: required: true\n'
    const served = API_MODEL.replace(/^main: kit: info: \{/m,
      "main: kit: info: { servers: [{ url: 'https://api.example.test' }],")
    deepStrictEqual(warned(required, served).map((w: any) => w.option), ['base'])
    deepStrictEqual(warned(required), [])
  })

  test('a record\'s description where the project requires the credential is its `when`', () => {
    const region = `main: kit: option: region: { default: 'eu', desc: 'The region.', ` +
      `when: required: desc: 'The region the key was issued in.' }\n`
    const desc = (extra: string) =>
      fact(makeModel(['ts'], undefined, BASIC_TEMPLATED + region + extra).main[KIT], 'optdoc').region.desc.cell
    deepStrictEqual([desc(''), desc(AUTH_REQUIRED)], ['The region.', 'The region the key was issued in.'])
  })

  test('a record only some targets carry is in their spec alone', () => {
    const model = makeModel(['ts', 'go'], undefined,
      `main: kit: option: region: { default: 'eu', target: ['ts'] }`)
    deepStrictEqual(['region' in optionSpec(model, 'ts'), 'region' in optionSpec(model, 'go')],
      [true, false])
  })

  // A record typed apart from its default: the spec holds the type, and the
  // table the default a client fills in before it validates.
  test('a client option may carry a type and a default, and the default must pass the type', () => {
    const model = makeModel(['ts'], undefined,
      `main: kit: option: region: { type: ${S('INTEGER')}, default: 4 }`)
    strictEqual((optionSpec(model, 'ts') as any).region, sentinel('INTEGER'))
    strictEqual(optionTable(withConst(model), 'ts').find((e: any) => 'region' === e.id)?.default, 4)
    throws(() => makeModel(['ts'], undefined,
      `main: kit: option: region: { type: ${S('INTEGER')}, default: 'eu' }`),
    /option `region`: the default "eu" does not validate against the type/)
  })

  test('the options a scheme needs, and those a project requires, are named by the records\' paths', () => {
    const auth = (extra: string) =>
      fact(makeModel(['ts'], undefined, BASIC_TEMPLATED + extra).main[KIT], 'auth')
    const moved = `main: kit: option: password: path: 'pass'\n`
    const none = `main: kit: option: password: active: false\n`
    deepStrictEqual([auth('').needs, auth('').credential], [['username', 'password'], []])
    deepStrictEqual(auth(AUTH_REQUIRED).credential, ['username', 'password'])
    deepStrictEqual([auth(moved).needs, auth(AUTH_REQUIRED + moved).credential],
      [['username', 'pass'], ['username', 'pass']])
    deepStrictEqual([auth(none).needs, auth(AUTH_REQUIRED + none).credential],
      [['username'], ['username']])
  })

  test('each scheme names the options it needs by the records\' paths', () => {
    const schemes = (extra: string) => fact(makeModel(['ts'], undefined, PAYCONEX_MODEL + extra,
      ['test', 'log', 'hmac'], undefined, API_MODEL.replace('auth: false', 'auth: true')).main[KIT],
    'schemes').map((s: any) => [s.scheme, s.needs, s.credential])
    deepStrictEqual(schemes(''),
      [['hmac', ['key.id', 'key.secret'], []], ['basicAuth', ['username', 'password'], []]])
    deepStrictEqual(schemes(AUTH_REQUIRED + `main: kit: option: 'key.id': path: 'signing.id'\n`), [
      ['hmac', ['signing.id', 'key.secret'], ['signing.id', 'key.secret']],
      ['basicAuth', ['username', 'password'], ['username', 'password']],
    ])
  })

  test('a row listed only where a scheme needs it follows its record to a new path', () => {
    const optdoc = (extra: string, api = API_MODEL.replace('auth: false', 'auth: true')) =>
      fact(makeModel(['ts'], undefined, extra, ['test', 'log', 'hmac'], undefined, api).main[KIT], 'optdoc')
    const signed = optdoc(PAYCONEX_MODEL + `main: kit: option: 'key.secret': path: 'signing.secret'\n`)
    deepStrictEqual([signed['signing.secret'].listed, 'key.secret' in signed, signed['system.now'].listed],
      [true, false, true])
    const plain = optdoc('', API_MODEL)
    deepStrictEqual(['password' in plain, plain['system.now'].listed], [false, false])
  })
})


describe('option records: the credentials a scheme binds', () => {

  const secured = (security: string, extra = '') => makeModel(['ts'], undefined,
    `main: kit: info: security: ${security}\n` + extra, ['test', 'log'], 'target',
    API_MODEL.replace('auth: false', 'auth: true'))
  const bound = (model: any) => {
    const kit = model.main[KIT]
    return [fact(kit, 'auth').kind, fact(kit, 'auth').slot, fact(kit, 'auth').needs]
  }

  test('a scheme takes the records of its kind', () => {
    deepStrictEqual(bound(secured(`{ scheme: 'key', type: 'apiKey', in: 'header', name: 'X-Key' }`)),
      ['apikey', { key: 'apikey' }, ['apikey']])
    deepStrictEqual(bound(secured(`{ scheme: 'bearer', type: 'http', in: 'header', ` +
      `name: 'Authorization', prefix: 'Bearer' }`)), ['bearer', { token: 'token' }, ['token']])
    deepStrictEqual(bound(secured(`{ scheme: 'basic', type: 'http', in: 'header', ` +
      `name: 'Authorization', prefix: 'Basic' }`)),
    ['basic', { user: 'username', pass: 'password' }, ['username', 'password']])
  })

  test('with no scheme declared, the configuration is sent as the kind its shape is', () => {
    const configured = (auth: string) => bound(makeModel(['ts'], undefined,
      `main: kit: config: auth: ${auth}`))
    deepStrictEqual(configured(`{ active: true, prefix: 'Bearer' }`), ['bearer', { token: 'token' }, ['token']])
    deepStrictEqual(configured(`{ active: true, prefix: 'Bearer', name: 'X-Api-Key' }`),
      ['apikey', { key: 'apikey' }, ['apikey']])
    deepStrictEqual(configured(`{ active: true, prefix: 'Basic', basic: true }`),
      ['basic', { user: 'username', pass: 'password' }, ['username', 'password']])
    deepStrictEqual(configured(`{ active: true, prefix: 'Basic', basic: true, in: 'query', name: 'k' }`),
      ['apikey', { key: 'apikey' }, ['apikey']])
    deepStrictEqual(bound(makeModel(['ts'])), ['', {}, []])
  })

  // Schemes of one kind cannot all read `apikey`: each takes its name.
  test('schemes sharing a kind each take an option named for the scheme', () => {
    const model = secured(`{ scheme: 'ClientId', type: 'apiKey', in: 'header', name: 'X-Client-Id',
  alternatives: [[{ scheme: 'Client-Token', type: 'apiKey', in: 'header', name: 'X-Client-Token' }]] }`)
    deepStrictEqual(fact(model.main[KIT], 'schemes').map((s: any) => [s.scheme, s.slot, s.needs]), [
      ['ClientId', { key: 'clientid' }, ['clientid']],
      ['Client-Token', { key: 'clienttoken' }, ['clienttoken']],
    ])
    const rec = records(model)
    deepStrictEqual([rec.clientid.was, rec.clientid.secret, rec.clienttoken.desc],
      [['apikey'], true, 'The API key the `Client-Token` security scheme sends.'])
    strictEqual(rec.apikey.active, false)
  })

  test('a derived name another option holds takes the next number, with a warning', () => {
    const model = secured(`{ scheme: 'base', type: 'apiKey', in: 'header', name: 'X-A',
  alternatives: [[{ scheme: 'other', type: 'apiKey', in: 'query', name: 'k' }]] }`)
    deepStrictEqual(fact(model.main[KIT], 'schemes').map((s: any) => s.slot), [{ key: 'base2' }, { key: 'other' }])
    const warned: any[] = []
    warnCredentialNames(model, { warn: (w: any) => warned.push(w) })
    deepStrictEqual(warned.map((w: any) => [w.point, w.renamed]),
      [['credential-name', [{ scheme: 'base', from: 'base', to: 'base2' }]]])
  })

  test('a path a project gives a credential no scheme reads is warned of', () => {
    const moved = "main: kit: option: { password: path: 'login.pass', username: path: 'login.user' }\n"
    const warnings = (model: any) => {
      const warned: any[] = []
      warnUnusedCredentials(model, { warn: (w: any) => warned.push(w) })
      return warned.map((w: any) => [w.point, w.unused])
    }
    const key = "this API's credential is set with the apikey option"
    deepStrictEqual(warnings(secured("{ scheme: 'key', type: 'apiKey', in: 'header', name: 'X-Key' }",
      moved)), [['credential-unused', [
      { option: 'password', path: 'login.pass', reason: key },
      { option: 'username', path: 'login.user', reason: key },
    ]]])
    deepStrictEqual(warnings(secured("{ scheme: 'basic', type: 'http', in: 'header', " +
      "name: 'Authorization', prefix: 'Basic' }", moved)), [])
    deepStrictEqual(warnings(secured("{ scheme: 'key', type: 'apiKey', in: 'header', name: 'X-Key' }")),
      [])
    deepStrictEqual(warnings(makeModel(['ts'], undefined, moved)), [['credential-unused', [
      { option: 'password', path: 'login.pass', reason: 'this API declares no credential' },
      { option: 'username', path: 'login.user', reason: 'this API declares no credential' },
    ]]])
  })

  test('a project binds a scheme\'s slot to an option of its choice', () => {
    const model = makeModel(['ts'], undefined, PAYCONEX_MODEL +
      `main: kit: config: auth: bind: basicAuth: { user: 'key.id', pass: 'key.secret' }\n`,
    ['test', 'log', 'hmac'], undefined, API_MODEL.replace('auth: false', 'auth: true'))
    deepStrictEqual(fact(model.main[KIT], 'schemes').map((s: any) => [s.scheme, s.slot, s.needs]), [
      ['hmac', { id: 'key.id', secret: 'key.secret' }, ['key.id', 'key.secret']],
      ['basicAuth', { user: 'key.id', pass: 'key.secret' }, ['key.id', 'key.secret']],
    ])
    deepStrictEqual(['username', 'password'].map((id) => records(model)[id].active), [false, false])
  })

  test('a binding that names no scheme, slot or option is refused', () => {
    const bind = (b: string) => () => makeModel(['ts'], undefined, PAYCONEX_MODEL +
      `main: kit: config: auth: bind: ${b}\n`, ['test', 'log', 'hmac'], undefined,
    API_MODEL.replace('auth: false', 'auth: true'))
    throws(bind(`nope: { user: 'key.id' }`),
      /main\.kit\.config\.auth\.bind names the security scheme `nope`, which the API does not declare: it declares hmac, basicAuth\./)
    throws(bind(`basicAuth: { key: 'key.id' }`),
      /names the slot `key`, which a basic scheme does not have: its slots are user, pass\./)
    throws(bind(`basicAuth: { user: 'no.such' }`),
      /main\.kit\.config\.auth\.bind\.basicAuth\.user names "no\.such", which is not an active string option/)
  })

  test('a credential a scheme reads is required by the auth switch, never by its record', () => {
    throws(() => makeModel(['ts'], undefined, BASIC_TEMPLATED + 'main: kit: option: password: required: true\n'),
      /option `password` is marked required, and the client authenticates with it\. A credential is required by one switch, main\.kit\.config\.auth\.required: true/)
    throws(() => secured(`{ scheme: 'basic', type: 'http', in: 'header', name: 'Authorization', prefix: 'Basic' }`,
      'main: kit: option: username: required: true\n'),
    /option `username` is marked required, and the security scheme `basic` reads it\./)
    const table = optionTable(withConst(makeModel(['ts'], undefined, 'main: kit: option: base: required: true\n')), 'ts')
    strictEqual(table.find((e: any) => 'base' === e.id)?.required, true)
  })
})


describe('option records: what the fact pass refuses', () => {

  const refused = (extra: string, re: RegExp, features?: string[]) =>
    throws(() => makeModel(['ts'], undefined, extra, features), re)

  test('two active options at one path', () => {
    refused(`main: kit: option: region: { path: 'base', default: '' }`,
      /options `base` and `region` are both set at `base`/)
  })

  test('a path through an option that is not a map, or under one a caller keys', () => {
    refused(`main: kit: option: region: { path: 'base.region', default: '' }`,
      /`region` is set at `base.region`, through option `base`/)
    refused(`main: kit: option: trace: { path: 'headers.trace', default: '' }`,
      /`trace` is set at `headers.trace`, under option `headers` at `headers`, whose keys a caller chooses/)
  })

  test('a path through a part of an option\'s type that is not a map, or that a caller keys', () => {
    refused(`
main: kit: option: connection: type: { endpoint: 'https://api.test' }
main: kit: option: region: { path: 'connection.endpoint.region', default: 'eu' }`,
    /`region` is set at `connection.endpoint.region`, through `connection.endpoint` in the type of option `connection`, which is not a map/)
    refused(`
main: kit: option: connection: type: { headers: { ${S('CHILD')}: ${S('STRING')} } }
main: kit: option: trace: { path: 'connection.headers.trace', default: '' }`,
    /`trace` is set at `connection.headers.trace`, under `connection.headers` in the type of option `connection`, whose keys a caller chooses/)
  })

  test('a record set inside an option\'s type takes that part of it over', () => {
    const model = makeModel(['ts'], undefined, `
main: kit: option: connection: type: { endpoint: 'https://api.test' }
main: kit: option: endpoint: { path: 'connection.endpoint', type: {} }
main: kit: option: region: { path: 'connection.endpoint.region', default: 'eu' }`)
    deepStrictEqual((optionSpec(model, 'ts') as any).connection, { endpoint: { region: 'eu' } })
  })

  test('a path segment that is not a word', () => {
    refused(`main: kit: option: region: { path: 'the-region', default: '' }`,
      /`the-region` is not a word/)
    refused(`main: kit: feature: retry: config: options: { max_wait: 100 }`,
      /`max_wait` is not a word/, ['retry'])
  })

  test('a type naming `$ONE`, and a default its type refuses', () => {
    refused(`main: kit: option: region: type: [${S('ONE')}, ${S('STRING')}, ${S('NUMBER')}]`,
      /option `region`: the struct spec names .* at region\.0/)
    refused(`main: kit: option: 'feature.retry.count': { type: ${S('NUMBER')}, default: 'eu' }`,
      /option `feature.retry.count`: the default "eu" does not validate against the type/, ['retry'])
    refused(`main: kit: feature: retry: config: optspec: { retries: ${S('STRING')} }`,
      /option `feature.retry.count`: the default 2 does not validate against the type/, ['retry'])
    for (const required of [false, true]) {
      refused(`main: kit: option: region: { type: ${S('STRING')}, default: null, required: ${required} }`,
        /option `region`: the default null does not validate against the type/)
    }
  })

  test('an example its type refuses, whether or not the option is required', () => {
    refused(`main: kit: option: region: { type: ${S('INTEGER')}, example: 'eu' }`,
      /option `region`: the example "eu" does not validate against the type/)
    refused(`main: kit: option: 'feature.retry.count': { required: true, example: 'eu' }`,
      /option `feature.retry.count`: the example "eu" does not validate against the type/, ['retry'])
  })

  // The struct package installed beside the generator refuses the first and
  // admits the second; the ts and js ports at the targets' tag do the opposite.
  test('a feature option\'s default is judged by the struct port the targets vendor', () => {
    makeModel(['ts'], undefined,
      `main: kit: option: 'feature.retry.count': { type: ${S('NIL')}, default: null }`, ['retry'])
    refused(`main: kit: option: 'feature.retry.count': { type: ${S('SCALAR')}, default: 'eu' }`,
      /the default "eu" does not validate against the type: Unknown validator \$SCALAR/, ['retry'])
  })

  test('a record with neither a type nor a default', () => {
    for (const extra of [`main: kit: option: region: desc: 'The region.'`,
      'main: kit: option: region: active: false']) {
      refused(extra, /option `region` has neither a type nor a default; give it one\./)
    }
  })

  test('client options declared under main.kit.optspec or main.kit.optdoc, naming the records to write', () => {
    refused(`main: kit: optspec: { region: 'eu', tls: { pin: ${S('STRING')} } }`,
      /main\.kit\.optspec or main\.kit\.optdoc, which 5\.0\.0 no longer reads\. Write each as a record in its place: main: kit: option: region: \{ default: "eu" \} \(for main\.kit\.optspec\.region\)/)
    refused(`main: kit: optdoc: region: { desc: 'The region.' }`, /main\.kit\.optdoc\.region/)
    refused(`main: kit: optspec: { ${S('OPEN')}: true }`, /main\.kit\.optspec/)
  })
})


describe('option records: a packaged target reads the client spec at main.kit.optspec', () => {

  // With every feature: the secrets feature's credentials are client options.
  const CLIENT = ['allow', 'auth', 'base', 'clean', 'client', 'extend', 'headers', 'limit', 'params',
    'path', 'refresh', 'server', 'system', 'test', 'tls', 'utility']

  const read = (model: any) => JSON.parse(JSON.stringify(
    getModelPath(model, `main.${KIT}.optspec`, { required: false, only_active: false }) || {}))

  const client = (model: any) => {
    const { feature, ...rest } = fact(model.main[KIT], 'optspec')
    ok(undefined !== feature)
    return rest
  }

  test('the fact pass places the assembled spec there, without its feature map', () => {
    const model = makeModel(['ts'], undefined, '', FEATURES)
    deepStrictEqual(read(model), client(model))
    deepStrictEqual(Object.keys(read(model)).sort(), CLIENT)
  })

  test('a second fact pass reads the spec the first placed as its own', () => {
    for (const extra of ['', BASIC_TEMPLATED]) {
      const model = makeModel(['ts'], undefined, extra)
      const spec = JSON.parse(JSON.stringify(fact(model.main[KIT], 'optspec')))
      const ids = Object.keys(records(model))
      applyFacts(model)
      deepStrictEqual(fact(model.main[KIT], 'optspec'), spec)
      deepStrictEqual(Object.keys(records(model)), ids)
      deepStrictEqual(read(model), client(model))
    }
  })

  test('a model without the base model\'s records places nothing there', () => {
    const aontu = new Aontu()
    const bare = aontu.generate('main: kit: js: {}')
    applyFacts(bare)
    deepStrictEqual(Object.keys(bare.main[KIT]).sort(), ['fact', 'js'])
  })
})


describe('option records: a target declares the option table it reads', () => {

  const contract = (provides: string, extra = '') => () => {
    const model = makeModel(['ts'], undefined, OWNED_TARGET.replace(
      "module: name: 'demo' }", "module: name: 'demo', " + provides + ' }') + extra)
    refuseBrokenTargets(model)
  }

  test('a target that reads the table of this release generates', () => {
    contract('provides: { option: 5 }')()
    refuseBrokenTargets(makeModel(['ts', 'js', 'go']))
  })

  test('a target that reads another release\'s table, or declares none, is refused, naming the fix', () => {
    throws(contract('provides: { option: true }'),
      /Target "bash" reads the option table of sdkgen 4 \(`provides: \{ option: true \}`\), and this release generates the table of sdkgen 5\. To generate it, port it to the table and declare `provides: \{ option: 5 \}`: the 5\.0\.0 section of the upgrade guide/)
    throws(contract('provides: { option: 6 }'),
      /Target "bash" declares the option table of sdkgen 6 \(`provides: \{ option: 6 \}`\), which this release does not generate/)
    throws(contract('provides: { cli: true }'),
      /Target "bash" does not declare that it reads its options through the option table \(`provides: \{ option: 5 \}`\)/)
    throws(contract('provides: { option: true }', `main: kit: target: bash: {
  base: '/p/node_modules/@acme/sdkgen-bash/.sdk', package: '@acme/sdkgen-bash' }\n`),
      /To generate it, resync it from a release of `@acme\/sdkgen-bash` written for sdkgen 5 \(`voxgig-sdkgen package update @acme\/sdkgen-bash`\), or port it/)
    throws(contract('provides: { option: 6 }', `main: kit: target: bash: active: true\n`), /"bash"/)
    contract('provides: { option: true }', `main: kit: target: bash: active: false\n`)()
  })

  test('a bundled target copied from a release before this one is told to resync', () => {
    const model = makeModel(['ts'])
    model.main[KIT].target.ts.provides.option = true
    throws(() => refuseBrokenTargets(model),
      /Target "ts" reads the option table of sdkgen 4 .* To generate it, resync it from this release \(`voxgig-sdkgen target add ts`\), or port it/)
  })
})


function withConst(model: any): any {
  model.const = { name: model.name, Name: 'Demo' }
  return model
}


describe('option records: the table a target reads them through', () => {

  // As the Root prepares the model before a target's config reads it.
  const model = (extra: string, targets = ['ts'], features = ['test', 'log', 'retry']) =>
    withConst(makeModel(targets, undefined, extra, features))
  const entry = (table: any[], id: string) => table.find((e: any) => id === e.id)

  test('one entry per record the target carries, active or not, in id order', () => {
    const table = optionTable(model(''), 'ts')
    const ids = table.map((e: any) => e.id)
    deepStrictEqual([ids, table.map((e: any) => e.slot)], [[...ids].sort(), ids.map((_: any, i: number) => i)])
    deepStrictEqual(entry(table, 'feature.retry.count'),
      { id: 'feature.retry.count', slot: entry(table, 'feature.retry.count').slot,
        path: 'feature.retry.count', was: ['feature.retry.retries'], active: true, required: false,
        secret: false, feature: 'retry', key: 'retries' })
    deepStrictEqual([entry(table, 'token').active, 'retired' in entry(table, 'token')], [false, false])
    deepStrictEqual(entry(table, 'path.prefix').was, ['prefix'])
  })

  test('an option a project adds to a feature\'s entry is that feature\'s', () => {
    const table = optionTable(model(`main: kit: option: {
  'feature.retry.budget': { default: 3, required: true }
  'feature.meter.rate.max': { default: 1, required: true }
  region: { default: '', required: true }
}`), 'ts')
    const of = (id: string) => [entry(table, id).required, entry(table, id).feature, entry(table, id).key]
    deepStrictEqual(['feature.retry.budget', 'feature.meter.rate.max', 'region', 'feature.retry.jitter'].map(of), [
      [true, 'retry', 'budget'], [true, 'meter', 'rate.max'], [true, undefined, undefined],
      [false, 'retry', 'jitter'],
    ])
  })

  test('an earlier path is refused only where no active option is set at, under or over it', () => {
    const table = optionTable(model(BASIC_TEMPLATED + `main: kit: option: {
  username: { path: 'credential.user', was: ['apikey', 'base', 'headers.trace', 'credential'] }
  region: { default: '', required: true }
}`), 'ts')
    deepStrictEqual([entry(table, 'username').was, entry(table, 'username').required], [['apikey'], false])
    strictEqual(entry(table, 'region').required, true)
  })

  test('an option that is off holds its default, and is retired only where the generator has it on', () => {
    const table = optionTable(model(`main: kit: option: {
  'path.suffix': { active: false, reason: 'not in this SDK' }
  headers: active: false
}`), 'ts')
    deepStrictEqual([entry(table, 'path.suffix').retired, entry(table, 'path.suffix').default],
      ['not in this SDK', ''])
    deepStrictEqual([entry(table, 'headers').retired, entry(table, 'headers').default],
      ['', { 'content-type': 'application/json' }])
  })

  test('an option the generator retires is refused with its reason', () => {
    const table = optionTable(model(''), 'ts')
    deepStrictEqual(['auth.basic', 'auth.in', 'entity', 'test.entity'].map((id) => entry(table, id).retired), [
      'the API definition decides whether a scheme is HTTP Basic',
      'the API definition decides where the credential is sent',
      'no client reads it',
      'no client reads it, and the test feature reads its own entity option',
    ])
    strictEqual('retired' in entry(table, 'apikey'), false, 'a credential no scheme reads is no retirement')
  })

  // What a caller who sets one is told, and the former paths it is told at.
  test('a credential no scheme reads is refused at its path and its former paths, saying why', () => {
    const declared = (extra: string, features = ['test', 'log']) => withConst(makeModel(['ts'],
      undefined, extra, features, 'target', API_MODEL.replace('auth: false', 'auth: true')))
    const unused = (m: any) => Object.fromEntries(optionTable(m, 'ts')
      .filter((e: any) => 'unused' in e).map((e: any) => [e.id, [e.unused, e.was]]))
    const basicScheme = "main: kit: info: security: { scheme: 'basic', type: 'http', in: 'header', " +
      "name: 'Authorization', prefix: 'Basic' }\n"

    const none = 'this API declares no credential'
    deepStrictEqual(unused(model('')), {
      apikey: [none, []], 'key.id': [none, ['apikey']], 'key.secret': [none, ['secret']],
      password: [none, ['secret']], token: [none, ['apikey']], username: [none, ['apikey']],
    })
    const key = "this API's credential is set with the apikey option"
    deepStrictEqual(unused(declared("main: kit: info: security: { scheme: 'key', type: 'apiKey', " +
      "in: 'header', name: 'X-Key' }\n")), {
      'key.id': [key, []], 'key.secret': [key, ['secret']], password: [key, ['secret']],
      token: [key, []], username: [key, []],
    })
    const basic = "this API's credential is set with the password and username options"
    deepStrictEqual(unused(model(BASIC_TEMPLATED)), {
      apikey: [basic, []], 'key.id': [basic, ['apikey']], 'key.secret': [basic, ['secret']],
      token: [basic, ['apikey']],
    })
    const signed = "this API's credential is set with the key.id, key.secret, password and username options"
    deepStrictEqual(unused(declared(PAYCONEX_MODEL, ['test', 'log', 'hmac'])),
      { apikey: [signed, []], token: [signed, ['apikey']] })
    const bound = "this API's credential is set with the key.id and key.secret options"
    deepStrictEqual(unused(declared(PAYCONEX_MODEL +
      "main: kit: config: auth: bind: basicAuth: { user: 'key.id', pass: 'key.secret' }\n",
    ['test', 'log', 'hmac'])), {
      apikey: [bound, []], password: [bound, ['secret']], token: [bound, ['apikey']],
      username: [bound, ['apikey']],
    })

    // The project switches auth off, so the scheme's own records send nothing either.
    const off = 'this SDK sends no credential'
    deepStrictEqual(unused(declared(basicScheme + 'main: kit: config: auth: active: false\n')), {
      apikey: [off, []], 'key.id': [off, ['apikey']], 'key.secret': [off, ['secret']],
      token: [off, ['apikey']],
    })

    // A credential the secrets feature reads is no scheme's to explain.
    const table = optionTable(model(''), 'ts')
    deepStrictEqual(['client.id', 'client.secret', 'client.scope', 'refresh']
      .map((id) => ['unused' in entry(table, id), 'retired' in entry(table, id), entry(table, id).was]),
    [[false, false, []], [false, false, []], [false, false, []], [false, false, []]])
  })

  // One former path, a form per kind of value: the value's kind says which it was.
  test('an earlier form is told apart by the kind of value a caller gives', () => {
    const table = optionTable(model(''), 'ts')
    const earlier = (id: string) => entry(table, id).earlier
    deepStrictEqual(earlier('server.name'),
      { at: 'server', from: 'string', code: 'option_moved', text: 'has moved: set server.name instead' })
    deepStrictEqual(earlier('server.variable'),
      { at: 'server', from: 'map', code: 'option_moved', text: 'has moved: set server.variable instead' })
    deepStrictEqual(earlier('auth'), { at: 'auth', from: 'null', code: 'option_retyped',
      text: 'is a map now: pass { active: false } in place of null' })
    deepStrictEqual(earlier('allow.method'), { at: 'allow.method', from: 'string', code: 'option_retyped',
      text: "is a list now: pass ['GET', 'POST'] in place of 'GET,POST'" })
    deepStrictEqual(earlier('clean.hint'), { at: 'clean.hint', from: 'string', code: 'option_retyped',
      text: "is an integer now: pass 2 in place of '2'" })
    deepStrictEqual(['server.name', 'server.variable'].map((id) => entry(table, id).was), [[], []])
  })

  test('an option typed apart from its default carries the default in its entry', () => {
    const table = optionTable(model(''), 'ts')
    deepStrictEqual(['allow.method', 'clean.keys', 'clean.values', 'clean.hint', 'clean.min']
      .map((id) => entry(table, id).default), [
      ['GET', 'PUT', 'POST', 'PATCH', 'DELETE', 'OPTIONS'],
      ['key', 'secret', 'token', 'refresh', 'password', 'passwd', 'authorization', 'cookie',
        'credential', 'signature'],
      [], 0, 4,
    ])
    deepStrictEqual(['base', 'path.prefix', 'feature.retry.count'].map((id) => 'default' in entry(table, id)),
      [false, false, false])
  })

  test('a feature option\'s earlier type is refused by its feature\'s entry', () => {
    const table = optionTable(model('', ['ts'], ['test', 'log', 'netsim', 'proxy']), 'ts')
    deepStrictEqual(entry(table, 'feature.netsim.latency.min').earlier, { at: 'feature.netsim.latency',
      from: 'number', code: 'option_retyped', text: 'is a map now: pass { min: 20, max: 20 } in place of 20' })
    deepStrictEqual(entry(table, 'feature.proxy.bypass').earlier, { at: 'feature.proxy.bypass',
      from: 'string', code: 'option_retyped',
      text: "is a list now: pass ['localhost', '.internal'] in place of 'localhost,.internal'" })
    deepStrictEqual(entry(table, 'feature.test.net.latency.min').earlier.at, 'feature.test.net.latency')
  })

  test('a feature option the project moves keeps its feature\'s type, and stays optional', () => {
    const home = (optionSpec(model(''), 'ts') as any).feature.retry[2].delay[2].min
    const moved: any = optionSpec(model(`main: kit: option: 'feature.retry.delay.min': path: 'retry.delay.min'`), 'ts')
    deepStrictEqual(moved.retry.delay.min, home)
    const spec = { retry: { delay: { min: moved.retry.delay.min } } }
    deepStrictEqual(validate({ retry: { delay: { min: 1.5 } } }, spec), { retry: { delay: { min: 1.5 } } })
    deepStrictEqual(validate({}, spec).retry.delay.min, undefined)
    throws(() => validate({ retry: { delay: { min: 'soon' } } }, spec), /retry\.delay\.min/)
  })

  test('a moved feature option of a map type keeps its fields when an option is placed beneath it', () => {
    const moved: any = optionSpec(model(`
main: kit: feature: custom: {
  name: 'custom'
  title: "Custom"
  description: "A project's own feature"
  version: '0.0.1'
  active: true
  config: options: active: *false | boolean
  config: optspec: settings: { enabled: '${BT}$BOOLEAN${BT}' }
}
main: kit: option: {
  'feature.custom.settings': path: 'customSettings'
  'customSettings.label': { default: 'none', desc: 'A label.' }
}`), 'ts')
    const spec = { customSettings: moved.customSettings }
    deepStrictEqual(validate({ customSettings: { enabled: true, label: 'x' } }, spec),
      { customSettings: { enabled: true, label: 'x' } })
    deepStrictEqual(validate({}, spec).customSettings, undefined)
    throws(() => validate({ customSettings: { enabled: 'yes' } }, spec), /field customSettings .*enabled:boolean/)
  })

  test('the config holds each default where the project sets its option, and the model keeps its own', () => {
    const moved = model(`main: kit: option: {
  base: path: 'endpoint.base'
  'feature.retry.count': path: 'feature.retry.attempts'
  'feature.retry.delay.min': path: 'retry.delay.min'
}`)
    const def = configDefinition(moved, 'ts').def
    deepStrictEqual([def.options.endpoint, 'base' in def.options, def.options.retry],
      [{ base: '' }, false, { delay: { min: 50 } }])
    const retry = def.feature.retry.options
    deepStrictEqual([retry.attempts, retry.delay, 'retries' in retry, 'count' in retry, 'minDelay' in retry],
      [2, { max: 2000 }, false, false, false])
    const own = moved.main[KIT].feature.retry.config.options
    deepStrictEqual([own.retries, own.minDelay, 'attempts' in own], [2, 50, false])

    const plain = configDefinition(model(''), 'ts').def.feature.retry.options
    deepStrictEqual([plain.count, plain.delay, 'retries' in plain], [2, { max: 2000, min: 50 }, false])
    deepStrictEqual([configPlaced(moved, 'ts'), configPlaced(model('', ['ts'], ['test', 'log']), 'ts')],
      [true, false])
  })

  test('an entry the model moves holds the generator\'s path as its home, and no other does', () => {
    const table = optionTable(model(`main: kit: option: {
  'path.prefix': path: 'route.prefix'
  'feature.retry.count': path: 'feature.retry.attempts'
  base: path: 'base'
  'path.suffix': { active: false, reason: 'not in this SDK' }
}`), 'ts')
    deepStrictEqual(['path.prefix', 'feature.retry.count', 'base', 'path.suffix', 'headers']
      .map((id) => entry(table, id).home), ['path.prefix', 'feature.retry.count', undefined, undefined, undefined])
    deepStrictEqual(optionTable(model(''), 'ts').filter((e: any) => 'home' in e), [])
  })

  test('an example writes each option where the model sets it, and leaves out one it retires', () => {
    const moves = `main: kit: option: {
  username: path: 'credential.user'
  password: path: 'credential.pass'
  'server.variable': path: 'endpoint.vars'
  extend: { active: false, reason: 'not in this SDK' }
}\n`
    const moved = model(BASIC_TEMPLATED + moves)
    const plain = model(BASIC_TEMPLATED)
    deepStrictEqual(['username', 'password', 'server.variable', 'extend', 'base', 'feature', 'feature.retry.count']
      .map((id) => optionPath(moved, id)),
    ['credential.user', 'credential.pass', 'endpoint.vars', null, 'base', 'feature', 'feature.retry.count'])
    deepStrictEqual([optionPath(plain, 'extend'), optionPath(plain, 'no.such.option')], ['extend', null])

    const pairs = (m: any) => optionPairs(m, [['username', "'u'"], ['password', "'p'"],
      ['server.variable', [['tenant', "'t'"]], 'Required: templated.'], ['extend', '[x]']])
    strictEqual(jsObject(pairs(plain)),
      "{ username: 'u', password: 'p', server: { variable: { tenant: 't' } }, extend: [x] }")
    strictEqual(jsObject(pairs(plain), ''),
      "{\n  username: 'u',\n  password: 'p',\n  server: {\n    // Required: templated.\n    variable: {\n" +
      "      tenant: 't',\n    },\n  },\n  extend: [x],\n}")
    strictEqual(jsObject(pairs(moved)), "{ credential: { user: 'u', pass: 'p' }, endpoint: { vars: { tenant: 't' } } }")
    strictEqual(jsObject(optionPairs(plain, [])), '{}')
  })
})


describe('option records: what an example gives a required option', () => {

  const LANG = bundledModule('ts').LANG

  const built = (extra: string, features = ['test', 'log', 'retry'], api?: string) =>
    withConst(makeModel(['ts', 'go'], undefined, extra, features, undefined, api))
  const examples = (model: any) => Object.fromEntries(Object.entries<any>(records(model))
    .filter(([, rec]) => 'example' in rec).map(([id, rec]) => [id, rec.example]))
  const asked = (model: any) => fact(model.main[KIT], 'required')

  test('the record\'s own, its default where that says something, else the plainest value of its type', () => {
    const model = built(`main: kit: option: {
  'limit.buffer': required: true
  'path.prefix': required: true
  'system.fetch': required: true
  a: { type: ${S('STRING')}, required: true, example: 'eu-west-1' }
  b: { type: ${S('STRING')}, required: true }
  c: { default: '', required: true }
  d: { type: ${S('INTEGER')}, required: true }
  e: { type: ${S('BOOLEAN')}, required: true }
  f: { type: ${S('LIST')}, required: true }
  g: { type: ${S('MAP')}, required: true }
  h: { type: { from: ${S('STRING')}, at: { count: ${S('NUMBER')} } }, required: true }
  i: { type: [${S('EXACT')}, 'fast', 'slow'], required: true }
  j: { type: [${S('NOF')}, { min: 1 }, ${S('NIL')}, ${S('INTEGER')}], required: true }
  k: { type: ${S('FUNCTION')}, required: true }
  l: { type: ${S('STRING')}, required: true, example: null }
  m: { type: ${S('STRING')}, example: 'unasked' }
  n: { default: '', required: true, example: '' }
}`)
    deepStrictEqual(examples(model), {
      'limit.buffer': 16777216, 'path.prefix': '/', a: 'eu-west-1', b: '<b>', c: '<c>', d: 1, e: false, f: [],
      g: {}, h: { from: '<h.from>', at: { count: 1 } }, i: 'fast', j: 1, n: '<n>',
    })
    deepStrictEqual([...asked(model)].sort(), ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l',
      'limit.buffer', 'n', 'path.prefix', 'system.fetch'])
  })

  test('the name the API declares first, for a server and for the schemes a client sends', () => {
    const required = `main: kit: option: {
  'server.name': required: true
  'auth.scheme': required: true
}
main: kit: info: servers: [
  { url: 'https://eu.example.test', description: 'Europe' }
  { url: 'https://us.example.test', description: 'America' }
]
main: kit: config: auth: active: true
`
    const named = (extra: string) => {
      const model = built(required + extra)
      return [examples(model), [...asked(model)].sort()]
    }
    deepStrictEqual(named("main: kit: config: auth: { prefix: '', in: 'header', name: 'X-Key' }\n"),
      [{ 'auth.scheme': 'apikey', 'server.name': 'europe' }, ['auth.scheme', 'server.name']])
    deepStrictEqual(named(`main: kit: info: {
  scheme: {
    mail: { type: 'apiKey', in: 'header', name: 'X-Mail', prefix: '' }
    pass: { type: 'apiKey', in: 'header', name: 'X-Pass', prefix: '' }
    token: { type: 'http', http: 'bearer', in: 'header', name: 'Authorization', prefix: 'Bearer' }
  }
  requirement: [['mail', 'pass'], ['token']]
}`), [{ 'auth.scheme': 'mail+pass', 'server.name': 'europe' }, ['auth.scheme', 'server.name']])
  })

  test('one every client starts with a value of holds that value, and no document sets it', () => {
    const model = built(`main: kit: option: {
  headers: required: true
  region: { default: 'eu', required: true, example: 'us' }
  'feature.retry.count': required: true
  'feature.retry.jitter': { required: true }
}`)
    deepStrictEqual(examples(model), {
      headers: { 'content-type': 'application/json' }, region: 'eu', 'feature.retry.count': 2,
      'feature.retry.jitter': false,
    })
    deepStrictEqual(asked(model), ['feature.retry.jitter'])
  })

  // Any of these would replace what a test or the API chose for its client.
  test('a base the API gives, the test switch and the test feature\'s own options get none', () => {
    const served = API_MODEL.replace(/^main: kit: info: \{/m,
      "main: kit: info: { servers: [{ url: 'https://api.example.test' }],")
    const required = `main: kit: option: {
  base: required: true
  'test.active': required: true
  'feature.test.net.offline': required: true
}`
    const model = built(required, undefined, served)
    deepStrictEqual([examples(model), asked(model)], [{}, []])
    const open = built(required)
    deepStrictEqual([examples(open), asked(open)], [{ base: 'http://localhost:8000' }, ['base']])
  })

  test('a second fact pass gives each option what the first gave it', () => {
    const model = built(REQUIRED_OPTIONS + "main: kit: option: 'feature.log.level': required: true\n")
    const first = structuredClone([examples(model), asked(model)])
    applyFacts(model)
    deepStrictEqual([examples(model), asked(model)], first)
    strictEqual(first[0]['feature.log.level'], 'info')
  })

  test('the table holds it for a required option alone', () => {
    const table = optionTable(built(`main: kit: option: {
  region: { type: ${S('STRING')}, required: true }
  zone: { type: ${S('STRING')}, example: 'west' }
  'system.fetch': required: true
}`), 'ts')
    const held = table.filter((e: any) => e.required || 'example' in e)
    deepStrictEqual(held.map((e: any) => [e.id, e.required, e.example]),
      [['region', true, '<region>'], ['system.fetch', true, undefined]])
    deepStrictEqual(table.filter((e: any) => 'example' in e).map((e: any) => e.id), ['region'])
  })

  const ASKING = REQUIRED_OPTIONS + `main: kit: option: {
  'feature.log.level': required: true
  'feature.retry.jitter': required: true
  'system.fetch': required: true
  apart: { type: ${S('STRING')}, required: true, target: ['go'] }
}\n`
  const RETRY_ON = 'main: kit: feature: retry: config: options: active: true\n'

  test('a live client is asked for each option its target carries, a feature\'s only where the feature is on', () => {
    const ids = (model: any, target: string, on?: string[]) =>
      requiredOptions(model, target, on).map(([id]: [string, any]) => id)
    const always = ['limit.buffer', 'ratio', 'region', 'sandbox', 'shard', 'span', 'tags', 'zones']
    const off = built(ASKING)
    deepStrictEqual(ids(off, 'ts'), always)
    deepStrictEqual(ids(off, 'go'), ['apart', ...always])
    deepStrictEqual(ids(off, 'ts', ['log']), ['feature.log.level', ...always])
    deepStrictEqual(ids(built(ASKING + RETRY_ON), 'ts'), ['feature.retry.jitter', ...always])
    deepStrictEqual(requiredOptions(off, off.main[KIT].target.ts, ['retry'])
      .filter(([id]: [string, any]) => /jitter|region/.test(id)),
    [['feature.retry.jitter', false], ['region', 'eu-west-1']])
  })

  test('a client passes what its document gives it, then each of these at its path', () => {
    const extra = BASIC_TEMPLATED + ASKING + `main: kit: option: {
  region: path: 'place.region'
  'server.variable': path: 'place.vars'
}\n`
    const model = built(extra)
    const values: [string, any][] = [['server.variable', [['tenant', "'t'"]]], ['shard', '7']]
    strictEqual(jsObject(clientPairs(model, 'ts', LANG, values, ['log'])),
      "{ place: { vars: { tenant: 't' }, region: 'eu-west-1' }, shard: 7, " +
      "feature: { log: { level: 'info' } }, limit: { buffer: 16777216 }, ratio: 0.5, sandbox: false, " +
      "span: { count: 1, from: '<span.from>' }, tags: {}, zones: ['west', { name: 'east', weight: 2 }] }")
    strictEqual(jsObject(clientPairs(built(BASIC_TEMPLATED), 'ts', LANG, values.slice(0, 1))),
      "{ server: { variable: { tenant: 't' } } }")
  })

  test('a map spells a text as its language does, and prints a `{ code }` as it is', () => {
    const model = built(`main: kit: option: {
  shard: { type: ${S('INTEGER')}, required: true }
  span: { type: { from: ${S('STRING')} }, required: true }
}`)
    const spell = { open: '<', close: '>', sep: '=', key: (k: string) => k, str: (v: string) => '"' + v + '"' }
    const pairs = clientPairs(model, 'ts', LANG, [['base', 'u']], [], (code: string) => ({ code }))
    strictEqual(optionMap(pairs, spell), `<base="u", shard=1, span=<from='<span.from>'>>`)
    strictEqual(optionMap([], spell), '')
  })
})


describe('option records: a feature reads its options where the model moved them', () => {

  // Options that swap paths: each holds the other's key in the caller's map.
  const swapped = () => {
    const out = makeModel(['ts'], undefined, `main: kit: option: {
  'feature.retry.count': path: 'feature.retry.minDelay'
  'feature.retry.delay.min': path: 'feature.retry.retries'
}`, ['test', 'retry'])
    out.const = { name: out.name, Name: 'Demo' }
    return out
  }

  for (const lang of ['ts', 'js']) {
    test(lang + ': each key is the value at its option\'s path, though the paths swap', () => {
      const OPTION = Object.fromEntries(optionTable(swapped(), 'ts')
        .map(({ id, ...entry }: any) => [id, entry]))
      const { featureOptions, makeOptionTable } = sandboxLoad(
        Path.join(SCAFFOLD, 'tm', lang, 'src', 'utility', 'OptionUtility.' + lang),
        { '../types': {}, '../Schema': { OPTION } })
      const opts = { feature: { retry: { active: true, minDelay: 1, retries: 0 } } }
      const ctx: any = { optable: makeOptionTable(opts, { featureorder: [], testmode: false,
        scheme: undefined, allowmethod: new Set(), allowop: new Set() }) }
      deepStrictEqual(featureOptions(ctx, 'retry'), { active: true, retries: 1, minDelay: 0 })
    })
  }
})
