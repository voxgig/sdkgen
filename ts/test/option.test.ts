import { test, describe } from 'node:test'
import { deepStrictEqual, match, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { optionSpec, optionTable, featureOptionSpec } from '../dist/helpers/optspec'
import { configDefinition, configPlaced } from '../dist/utility'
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
    const region = 'main: kit: option: region: { default: "eu", desc: "The region.", secret: true }'
    deepStrictEqual(warned[0].adopted.map((a: any) => a.write), [
      region, `main: kit: option: 'tls.pin': { type: "${BT}$STRING${BT}" }`, region,
    ])
    ok(warned[0].note.includes(region + ' (for main.kit.optspec.region, main.kit.optdoc.region);'))
  })

  test('a declaration that repeats what the generator defines is one to remove', () => {
    const model = makeModel(['ts'], undefined, `main: kit: optspec: { apikey: '', base: 'http://localhost:8000' }`)
    const warned: any[] = []
    warnAdoptedOptions(model, { warn: (w: any) => warned.push(w) })
    deepStrictEqual(warned[0].adopted.map((a: any) => a.write), ['', ''])
    match(warned[0].note, /Remove main\.kit\.optspec\.apikey, main\.kit\.optspec\.base, which change nothing\.$/)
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
    strictEqual(warned[0].adopted[1].write, 'main: kit: option: region: { default: "eu", desc: "The region.", ' +
      'when: {"required":{"desc":"The region the key was issued in."}} }')
  })

  test('a key that is the id of an option set elsewhere is an option of its own, as before', () => {
    const model = makeModel(['ts'], undefined, `main: kit: optspec: { token: ${S('STRING')}, limit: { buffer: 5 } }`)
    const spec: any = optionSpec(model, 'ts')
    deepStrictEqual([spec.token, spec.limit.buffer, spec.apikey], [sentinel('STRING'), 5, ''])
    ok(undefined !== spec.maxBuffer)
    deepStrictEqual([records(model).token.path, records(model).token.active], ['apikey', false])

    const warned: any[] = []
    warnAdoptedOptions(model, { warn: (w: any) => warned.push(w) })
    deepStrictEqual(warned[0].adopted.map((a: any) => a.write), [
      'main: kit: option: <id>: { path: "limit.buffer", default: 5 }',
      `main: kit: option: <id>: { path: "token", type: "${BT}$STRING${BT}" }`,
    ])
    match(warned[0].note, /\. Each <id> is a different id of your own, for a key that is the id of an option the generator defines\.$/)
  })

  test('a description of nothing the spec holds, and a feature key in the spec, change nothing', () => {
    const plain = makeModel(['ts'])
    const model = makeModel(['ts'], undefined, `
main: kit: optdoc: nothere: { desc: 'Not an option.' }
main: kit: optspec: feature: { retry: { foo: 1 } }
`)
    deepStrictEqual(Object.keys(records(model)), Object.keys(records(plain)))
    deepStrictEqual(optionSpec(model, 'ts'), optionSpec(plain, 'ts'))

    const warned: any[] = []
    warnAdoptedOptions(model, { warn: (w: any) => warned.push(w) })
    deepStrictEqual(warned[0].adopted, [
      { from: 'main.kit.optspec.feature', write: '' },
      { from: 'main.kit.optdoc.nothere', write: '' },
    ])
    match(warned[0].note, /Remove main\.kit\.optspec\.feature, main\.kit\.optdoc\.nothere, which change nothing\.$/)
  })

  test('a model that declares none warns of nothing', () => {
    const warned: any[] = []
    warnAdoptedOptions(makeModel(['ts']), { warn: (w: any) => warned.push(w) })
    strictEqual(warned.length, 0)
  })
})


describe('option records: a rule a release before records did not have is deferred', () => {

  const deferred = (model: any) => {
    const warned: any[] = []
    warnAdoptedOptions(model, { warn: (w: any) => warned.push(w) })
    return warned.find((w: any) => 'option-deferred' === w.point)?.deferred ?? []
  }

  test('a declared key that is not a word, or under a map a caller keys, is generated as before', () => {
    const model = makeModel(['ts'], undefined,
      `main: kit: optspec: { api_version: ${S('STRING')}, headers: { trace: ${S('STRING')} } }`)
    const spec: any = optionSpec(model, 'ts')
    deepStrictEqual([spec.api_version, spec.headers.trace], [sentinel('STRING'), sentinel('STRING')])

    const found = deferred(model)
    deepStrictEqual(found.map((d: any) => d.from),
      ['main.kit.optspec.api_version', 'main.kit.optspec.headers.trace'])
    match(found[0].rule, /`api_version` is not a word/)
    match(found[1].rule, /under option `headers` at `headers`, whose keys a caller chooses/)
  })

  test('a feature option whose key is not a word, or whose default its type refuses, is generated as before', () => {
    const model = makeModel(['ts'], undefined, `
main: kit: feature: retry: config: options: { max_wait: 100 }
main: kit: feature: retry: config: optspec: { retries: ${S('STRING')} }
`, ['retry'])
    const retry = model.main[KIT].feature.retry
    deepStrictEqual((optionSpec(model, 'ts') as any).feature.retry[2], featureOptionSpec(retry))

    deepStrictEqual(deferred(model).map((d: any) => d.from), [
      'main.kit.feature.retry.config.options.retries',
      'main.kit.feature.retry.config.options.max_wait',
    ])
  })

  test('the same rules refuse a record the model writes under `main.kit.option`', () => {
    throws(() => makeModel(['ts'], undefined, `
main: kit: feature: retry: config: options: { max_wait: 100 }
main: kit: option: 'feature.retry.max_wait': desc: 'The longest wait.'
`, ['retry']), /`max_wait` is not a word/)
  })
})


describe('option records: the table a target reads them through', () => {

  // As the Root prepares the model before a target's config reads it.
  const model = (extra: string, targets = ['ts'], features = ['test', 'log', 'retry']) => {
    const out = makeModel(targets, undefined, extra, features)
    out.const = { name: out.name, Name: 'Demo' }
    return out
  }
  const entry = (table: any[], id: string) => table.find((e: any) => id === e.id)

  test('one entry per record the target carries, active or not, in id order', () => {
    const table = optionTable(model(''), 'ts')
    const ids = table.map((e: any) => e.id)
    deepStrictEqual([ids, table.map((e: any) => e.slot)], [[...ids].sort(), ids.map((_: any, i: number) => i)])
    deepStrictEqual(entry(table, 'feature.retry.count'),
      { id: 'feature.retry.count', slot: entry(table, 'feature.retry.count').slot,
        path: 'feature.retry.retries', was: [], active: true, required: false, secret: false,
        feature: 'retry', key: 'retries' })
    deepStrictEqual([entry(table, 'token').active, 'retired' in entry(table, 'token')], [false, false])
  })

  test('an earlier path is refused only where no active option is set at, under or over it', () => {
    const table = optionTable(model(`main: kit: option: {
  apikey: { path: 'credential.key', was: ['apikey', 'base', 'headers.trace', 'credential'], required: true }
  token: required: true
}`), 'ts')
    deepStrictEqual([entry(table, 'apikey').was, entry(table, 'apikey').required], [['apikey'], true])
    strictEqual(entry(table, 'token').required, false)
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
    deepStrictEqual([retry.attempts, 'retries' in retry, 'minDelay' in retry], [2, false, false])
    const own = moved.main[KIT].feature.retry.config.options
    deepStrictEqual([own.retries, own.minDelay, 'attempts' in own], [2, 50, false])
    deepStrictEqual([configPlaced(moved, 'ts'), configPlaced(model(''), 'ts')], [true, false])
  })

  test('a move is refused while an active target does not read options through the table', () => {
    const move = `main: kit: option: base: path: 'endpoint.base'\n`
    throws(() => model(move, ['ts', 'go']),
      /moves option `base` to `endpoint.base`, and target `go` does not read options through the table/)
    model(move + `main: kit: target: go: active: false\n`, ['ts', 'go'])
    model(`main: kit: option: 'path.suffix': active: false\n`, ['ts', 'go'])
  })
})
