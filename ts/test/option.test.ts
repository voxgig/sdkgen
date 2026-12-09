import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { optionSpec, featureOptionSpec } from '../dist/helpers/optspec'
import { fact } from '../dist/helpers/facts'
import { warnAdoptedOptions } from '../dist/helpers/option'
import { sentinel } from '../dist/helpers/canonSpec'

import { KIT, SCAFFOLD, API_MODEL, AUTH_REQUIRED, makeModel, BASIC_TEMPLATED } from './generateharness'
import { PAYCONEX_MODEL } from './hmacvectors'


const BT = String.fromCharCode(96)
const S = (name: string) => `'${BT}$${name}${BT}'`

const FEATURES = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((f: string) => f.endsWith('.aontu') && !f.includes('-index'))
  .map((f: string) => f.replace(/\.aontu$/, '')).sort()


function records(model: any): Record<string, any> {
  return fact(model.main[KIT], 'option')
}


describe('option records: the shipped set', () => {

  test('a canonical name that is new keeps the key it replaces as its path', () => {
    const rec = records(makeModel(['ts']))
    const at = (id: string) => [rec[id].active, rec[id].path]
    deepStrictEqual(at('apikey'), [true, 'apikey'])
    deepStrictEqual(at('password'), [true, 'secret'])
    deepStrictEqual(at('path.prefix'), [true, 'prefix'])
    deepStrictEqual(at('limit.buffer'), [true, 'maxBuffer'])
    deepStrictEqual(at('server.name'), [true, 'server'])
    deepStrictEqual(at('server.variable'), [false, 'server'])
    deepStrictEqual(at('token'), [false, 'apikey'])
    deepStrictEqual(at('auth.scheme'), [true, 'auth.scheme'])
    deepStrictEqual(at('system.now'), [true, 'system.now'])
    deepStrictEqual(at('system.nonce'), [true, 'system.nonce'])
  })

  test('the binary feature\'s two camel-case options take their canonical names', () => {
    const rec = records(makeModel(['ts'], undefined, '', ['binary']))
    const at = (id: string) => [rec[id].path, rec[id].default]
    deepStrictEqual(at('feature.binary.size.max'), ['feature.binary.maxBytes', 1073741824])
    deepStrictEqual(at('feature.binary.digest.required'), ['feature.binary.requireDigest', false])
    ok(!('feature.binary.maxBytes' in rec) && !('feature.binary.requireDigest' in rec))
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
        ok(declared.has(key), name + ': option block names `' + key + '`')
      }
    }
  })

  test('a feature option is a record under its canonical name, set at its own key', () => {
    const rec = records(makeModel(['ts'], undefined, '', ['retry']))
    const retry = Object.values(rec).filter((r: any) => 'retry' === r.feature)
    deepStrictEqual(retry.map((r: any) => [r.name, r.path]), [
      ['feature.retry.active', 'feature.retry.active'],
      ['feature.retry.factor', 'feature.retry.factor'],
      ['feature.retry.delay.max', 'feature.retry.maxDelay'],
      ['feature.retry.delay.min', 'feature.retry.minDelay'],
      ['feature.retry.count', 'feature.retry.retries'],
      ['feature.retry.statuses', 'feature.retry.statuses'],
      ['feature.retry.jitter', 'feature.retry.jitter'],
      ['feature.retry.sleep', 'feature.retry.sleep'],
    ])
    deepStrictEqual([rec['feature.retry.count'].default, rec['feature.retry.count'].key], [2, 'retries'])
    strictEqual(rec['feature.retry.sleep'].type, sentinel('FUNCTION'))
  })

  test('a feature spec assembled from its records is the one its config declares', () => {
    const model = makeModel(['ts'], undefined, '', ['retry', 'netsim', 'secrets'])
    const spec: any = optionSpec(model, 'ts')
    for (const name of ['retry', 'netsim', 'secrets']) {
      deepStrictEqual(spec.feature[name][2], featureOptionSpec(model.main[KIT].feature[name]), name)
    }
  })

  test('the spec is a fact, and the same for a target with every feature', () => {
    const model = makeModel(['ts'], undefined, '', ['retry'])
    deepStrictEqual(optionSpec(model, 'ts'), fact(model.main[KIT], 'optspec'))
  })
})


describe('option records: a project changes them', () => {

  test('a client option moves, takes a new default, retires, or is added', () => {
    const model = makeModel(['ts'], undefined, `
main: kit: option: {
  base: default: 'https://api.example.test'
  'path.suffix': active: false
  region: { type: ${S('STRING')}, desc: 'The region.' }
  apikey: path: 'credential.key'
}`)
    const spec: any = optionSpec(model, 'ts')
    strictEqual(spec.base, 'https://api.example.test')
    ok(!('suffix' in spec))
    strictEqual(spec.region, sentinel('STRING'))
    deepStrictEqual([spec.credential, 'apikey' in spec], [{ key: '' }, false])
  })

  test('a feature option moves or retires by its id', () => {
    const model = makeModel(['ts'], undefined, `
main: kit: option: 'feature.retry.count': path: 'feature.retry.count'
main: kit: option: 'feature.retry.jitter': active: false`, ['retry'])
    const own = optionSpec(model, 'ts').feature.retry[2]
    ok('count' in own && !('retries' in own) && !('jitter' in own), Object.keys(own).join())
    strictEqual(records(model)['feature.retry.count'].desc, 'Attempts after the first.')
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

  test('the options a scheme needs, and those a project requires, are named by the records\' paths', () => {
    const auth = (extra: string) =>
      fact(makeModel(['ts'], undefined, BASIC_TEMPLATED + extra).main[KIT], 'auth')
    const moved = `main: kit: option: password: path: 'key'\n`
    const none = `main: kit: option: password: active: false\n`
    deepStrictEqual([auth('').needs, auth('').credential], [['apikey', 'secret'], []])
    deepStrictEqual(auth(AUTH_REQUIRED).credential, ['apikey', 'secret'])
    deepStrictEqual([auth(moved).needs, auth(AUTH_REQUIRED + moved).credential],
      [['apikey', 'key'], ['apikey', 'key']])
    deepStrictEqual([auth(none).needs, auth(AUTH_REQUIRED + none).credential], [['apikey'], ['apikey']])
  })

  test('each scheme names the options it needs by the records\' paths', () => {
    const schemes = (extra: string) => fact(makeModel(['ts'], undefined, PAYCONEX_MODEL + extra,
      ['test', 'log', 'hmac'], undefined, API_MODEL.replace('auth: false', 'auth: true')).main[KIT],
    'schemes').map((s: any) => [s.scheme, s.needs, s.credential])
    deepStrictEqual(schemes(`main: kit: option: password: path: 'key'\n`),
      [['hmac', ['apikey', 'key'], []], ['basicAuth', ['apikey', 'key'], []]])
    deepStrictEqual(schemes(AUTH_REQUIRED + `main: kit: option: apikey: path: 'id'\n`),
      [['hmac', ['id', 'secret'], ['id', 'secret']], ['basicAuth', ['id', 'secret'], ['id', 'secret']]])
  })

  test('a row listed only where a scheme needs it follows its record to a new path', () => {
    const optdoc = (extra: string, api = API_MODEL.replace('auth: false', 'auth: true')) =>
      fact(makeModel(['ts'], undefined, extra, ['test', 'log', 'hmac'], undefined, api).main[KIT], 'optdoc')
    const signed = optdoc(PAYCONEX_MODEL + `main: kit: option: password: path: 'key'\n`)
    deepStrictEqual([signed.key.listed, 'secret' in signed, signed['system.now'].listed], [true, false, true])
    const plain = optdoc('', API_MODEL)
    deepStrictEqual([plain.secret.listed, plain['system.now'].listed], [false, false])
  })
})


describe('option records: what the fact pass refuses', () => {

  const refused = (extra: string, re: RegExp, features?: string[]) =>
    throws(() => makeModel(['ts'], undefined, extra, features), re)

  test('two active options at one path', () => {
    refused(`main: kit: option: token: active: true`,
      /options `apikey` and `token` are both set at `apikey`/)
  })

  test('a path through an option that is not a map, or under one a caller keys', () => {
    refused(`main: kit: option: region: { path: 'base.region', default: '' }`,
      /`region` is set at `base.region`, through option `base`/)
    refused(`main: kit: option: trace: { path: 'headers.trace', default: '' }`,
      /`trace` is set at `headers.trace`, under option `headers` at `headers`, whose keys a caller chooses/)
  })

  test('a path segment that is not a word', () => {
    refused(`main: kit: option: region: { path: 'the-region', default: '' }`,
      /`the-region` is not a word/)
  })

  test('a record with neither a type nor a default', () => {
    refused(`main: kit: option: region: desc: 'The region.'`,
      /option `region` has neither a type nor a default/)
  })

  test('a type naming `$ONE`, and a default the type refuses', () => {
    refused(`main: kit: option: region: type: [${S('ONE')}, ${S('STRING')}, ${S('NUMBER')}]`,
      /option `region`: the struct spec names .* at region\.0/)
    refused(`main: kit: option: region: { type: ${S('NUMBER')}, default: 'eu' }`,
      /option `region`: the default "eu" does not validate against the type/)
  })
})


describe('option records: optspec and optdoc are read as records', () => {

  const LEGACY = `
main: kit: optspec: { region: 'eu', tls: { pin: ${S('STRING')} } }
main: kit: optdoc: region: { desc: 'The region.', credential: true }
`

  test('each declaration becomes a record, and generation names the record to write', () => {
    const model = makeModel(['ts'], undefined, LEGACY)
    const rec = records(model)
    deepStrictEqual([rec.region.default, rec.region.desc, rec.region.secret], ['eu', 'The region.', true])
    const spec: any = optionSpec(model, 'ts')
    deepStrictEqual([spec.region, spec.tls.pin], ['eu', sentinel('STRING')])

    const warned: any[] = []
    warnAdoptedOptions(model, { warn: (w: any) => warned.push(w) })
    strictEqual(warned.length, 1)
    deepStrictEqual(warned[0].adopted.map((a: any) => a.write), [
      'main: kit: option: region: { default: "eu" }',
      `main: kit: option: 'tls.pin': { type: "${BT}$STRING${BT}" }`,
      'main: kit: option: region: { desc: "The region.", secret: true }',
    ])
  })

  test('an optdoc text for a project that requires the credential becomes the record\'s `when`', () => {
    const model = makeModel(['ts'], undefined, BASIC_TEMPLATED + AUTH_REQUIRED + `
main: kit: optspec: region: 'eu'
main: kit: optdoc: region: { desc: 'The region.', required: 'The region the key was issued in.' }
`)
    deepStrictEqual(records(model).region.when, { required: { desc: 'The region the key was issued in.' } })
    strictEqual(fact(model.main[KIT], 'optdoc').region.desc.cell, 'The region the key was issued in.')

    const warned: any[] = []
    warnAdoptedOptions(model, { warn: (w: any) => warned.push(w) })
    strictEqual(warned[0].adopted[1].write, 'main: kit: option: region: { desc: "The region.", ' +
      'when: {"required":{"desc":"The region the key was issued in."}} }')
  })

  test('a key naming a record set elsewhere is refused, not guessed at', () => {
    throws(() => makeModel(['ts'], undefined, `main: kit: optspec: limit: buffer: 5`),
      /`main.kit.optspec.limit.buffer` names option `limit.buffer`, which is set at `maxBuffer`;/)
    throws(() => makeModel(['ts'], undefined, `main: kit: optspec: token: 'abc'`),
      /names option `token`, which is set at `apikey` and is not active;/)
  })

  test('a model that declares none warns of nothing', () => {
    const warned: any[] = []
    warnAdoptedOptions(makeModel(['ts']), { warn: (w: any) => warned.push(w) })
    strictEqual(warned.length, 0)
  })
})
