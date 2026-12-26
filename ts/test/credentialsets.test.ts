import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import { names } from 'jostraca'

import { configDefinition, fact } from '../dist/sdkgen.js'
import { warnDroppedSets, warnSetFeatures } from '../dist/helpers/facts'
import { KIT } from './generateharness'
import { shapeModel } from './credentialshapes'


const REQUIRED = 'main: kit: config: auth: required: true\n'

// apidef's `two-scheme-first-entry` row of its security table.
const TWO = {
  scheme: {
    api_email: { type: 'apiKey', in: 'header', name: 'X-Auth-Email', prefix: '' },
    api_key: { type: 'apiKey', in: 'header', name: 'X-Auth-Key', prefix: '' },
    api_token: { type: 'http', http: 'bearer', in: 'header', name: 'Authorization', prefix: 'Bearer' },
    user_service_key: { type: 'apiKey', in: 'header', name: 'X-Auth-User-Service-Key', prefix: '' },
  },
  requirement: [['api_token'], ['api_email', 'api_key'], ['user_service_key']],
}

const CC_EXCHANGE = {
  grant: 'client_credentials', method: 'POST', response: 'access_token', scope: 'widgets:read',
  url: 'https://vault.example.com/oauth/token',
}

const oauth = (exchange: any) =>
  ({ type: 'oauth2', in: 'header', name: 'Authorization', prefix: 'Bearer', exchange })

const KEY = { type: 'apiKey', in: 'header', name: 'X-Key' }

const HMAC = (header: string) => ({ type: 'hmac', hmac: {
  header, value: '{signature}', sign: '{method} {path}', digest: 'sha256', key: 'utf8', output: 'hex',
} })

function model(info: any, extra = '', features?: string[]) {
  return shapeModel({ name: 'sets', info, extra, features })
}

function config(m: any): any {
  m.const = { name: m.name, year: 2026 }
  names(m.const, m.name)
  return configDefinition(m, 'ts').def
}

function warned(warn: (model: any, log: any) => any, m: any): { out: any, notes: any[] } {
  const notes: any[] = []
  const out = warn(m, { warn: (e: any) => notes.push(e) })
  return { out, notes }
}


describe('credential sets', () => {

  test('sets: the requirement in declared order, with the records each sends', () => {
    for (const required of [false, true]) {
      const kit = model(TWO, required ? REQUIRED : '').main[KIT]
      const sets = [
        { name: 'api_token', scheme: ['api_token'], option: ['token'], feature: [] },
        { name: 'api_email+api_key', scheme: ['api_email', 'api_key'], option: ['apiemail', 'apikey'],
          feature: [] },
        { name: 'user_service_key', scheme: ['user_service_key'], option: ['userservicekey'],
          feature: [] },
      ]
      deepStrictEqual(fact(kit, 'sets'),
        sets.map((s) => ({ ...s, credential: required ? s.option : [] })), String(required))
    }
  })

  test('schemes: every scheme a set names, the primary first, each placed by its own entry', () => {
    const kit = model(TWO).main[KIT]
    deepStrictEqual(fact(kit, 'schemes').map((s: any) =>
      [s.scheme, s.primary, s.kind, s.in, s.name, s.prefix, s.slot, s.needs]), [
      ['api_token', true, 'bearer', 'header', 'Authorization', 'Bearer', { token: 'token' }, ['token']],
      ['user_service_key', false, 'apikey', 'header', 'X-Auth-User-Service-Key', '',
        { key: 'userservicekey' }, ['userservicekey']],
      ['api_email', false, 'apikey', 'header', 'X-Auth-Email', '', { key: 'apiemail' }, ['apiemail']],
      ['api_key', false, 'apikey', 'header', 'X-Auth-Key', '', { key: 'apikey' }, ['apikey']],
    ])
  })

  test('config: sets carry each scheme\'s placement; schemes stay those a set sends alone', () => {
    const def = config(model(TWO))
    deepStrictEqual(def.schemes.map((s: any) => s.name), ['api_token', 'user_service_key'])
    deepStrictEqual(def.sets.map((s: any) => [s.name, s.option]), [
      ['api_token', ['token']], ['api_email+api_key', ['apiemail', 'apikey']],
      ['user_service_key', ['userservicekey']]])
    deepStrictEqual(def.sets[1].scheme, [
      { name: 'api_email', kind: 'apikey', slot: { key: 'apiemail' },
        auth: { prefix: '', in: 'header', name: 'X-Auth-Email' } },
      { name: 'api_key', kind: 'apikey', slot: { key: 'apikey' },
        auth: { prefix: '', in: 'header', name: 'X-Auth-Key' } },
    ])
  })

  test('placement: the 4.x keys correct the first set where it has one scheme, and no other', () => {
    const fix = "main: kit: config: auth: { name: 'X-Fixed' }\n"
    const lone = model(TWO, fix).main[KIT]
    deepStrictEqual(fact(lone, 'schemes').map((s: any) => s.name),
      ['X-Fixed', 'X-Auth-User-Service-Key', 'X-Auth-Email', 'X-Auth-Key'])
    const paired = model({ scheme: TWO.scheme, requirement: [['api_email', 'api_key']] }, fix).main[KIT]
    deepStrictEqual(fact(paired, 'schemes').map((s: any) => [s.scheme, s.name]),
      [['api_email', 'X-Auth-Email'], ['api_key', 'X-Auth-Key']])
  })

  test('kind: a client-credentials exchange is client; it binds the client records and keeps token', () => {
    const m = model({ scheme: { oauth: oauth(CC_EXCHANGE) }, requirement: [['oauth']] })
    const kit = m.main[KIT]
    const [scheme] = fact(kit, 'schemes')
    strictEqual(scheme.kind, 'client')
    deepStrictEqual(scheme.slot,
      { token: 'token', id: 'client.id', secret: 'client.secret', scope: 'client.scope' })
    deepStrictEqual(scheme.exchange, CC_EXCHANGE)
    deepStrictEqual(fact(kit, 'sets'), [
      { name: 'oauth', scheme: ['oauth'], option: ['token'], credential: [], feature: ['secrets'] }])
    for (const id of ['token', 'client.id', 'client.secret', 'client.scope']) {
      strictEqual(fact(kit, 'option')[id].active, true, id)
    }
    strictEqual(fact(kit, 'option')['client.scope'].secret, false)
    strictEqual(fact(kit, 'option')['client.secret'].secret, true)

    // A client that reads no sets sends it as the bearer token 5.x sent.
    const def = config(m)
    deepStrictEqual(def.schemes.map((s: any) => [s.name, s.kind, s.slot]),
      [['oauth', 'bearer', { token: 'token' }]])
    deepStrictEqual(def.sets[0].scheme, [{
      name: 'oauth', kind: 'client', slot: scheme.slot,
      auth: { prefix: 'Bearer', in: 'header', name: 'Authorization' },
      exchange: CC_EXCHANGE, feature: 'secrets',
    }])
  })

  test('kind: a refresh grant is refresh, met by a token or by the refresh record', () => {
    const exchange = { grant: 'refresh_token', method: 'POST', response: 'access_token',
      url: 'https://auth.example.com/token' }
    const kit = model({ scheme: { r: oauth(exchange) }, requirement: [['r']] }, REQUIRED).main[KIT]
    const [scheme] = fact(kit, 'schemes')
    strictEqual(scheme.kind, 'refresh')
    deepStrictEqual(scheme.slot, { token: 'token', refresh: 'refresh' })
    deepStrictEqual(fact(kit, 'sets'), [{ name: 'r', scheme: ['r'], option: ['token'],
      credential: ['token'], feature: ['secrets'] }])
  })

  test('kind: an exchange without a declared grant, and OAuth 2 without one, stay bearer', () => {
    const { grant: _grant, ...heuristic } = CC_EXCHANGE
    for (const exchange of [heuristic, undefined]) {
      const kit = model({ scheme: { o: oauth(exchange) }, requirement: [['o']] }).main[KIT]
      deepStrictEqual(fact(kit, 'schemes').map((s: any) => [s.kind, s.slot, s.needs]),
        [['bearer', { token: 'token' }, []]], JSON.stringify(exchange))
      deepStrictEqual(fact(kit, 'sets')[0].feature, [])
    }
  })

  test('kind: mutual TLS and HTTP digest keep the kind 5.1.0 gave them, and no set is left out', () => {
    const DIGEST = { type: 'http', http: 'digest', in: 'header', name: 'Authorization', prefix: 'Bearer' }
    const cases: [any, string[][]][] = [
      [{ scheme: { m: { type: 'mutualTLS' }, k: KEY }, requirement: [['m'], ['k']] },
        [['m', 'apikey'], ['k', 'apikey']]],
      [{ scheme: { d: DIGEST, k: KEY }, requirement: [['d'], ['k']] }, [['d', 'bearer'], ['k', 'apikey']]],
    ]
    for (const [info, kinds] of cases) {
      const m = model(info)
      deepStrictEqual(fact(m.main[KIT], 'schemes').map((s: any) => [s.scheme, s.kind]), kinds)
      deepStrictEqual(fact(m.main[KIT], 'sets').map((s: any) => s.name), kinds.map(([name]) => name))
      deepStrictEqual(warned(warnDroppedSets, m).notes, [])
    }
  })

  test('a scheme whose name holds + is sent, where no other set has its name', () => {
    const m = model({ scheme: { 'a+b': KEY, k: KEY }, requirement: [['a+b'], ['k']] })
    deepStrictEqual(fact(m.main[KIT], 'sets').map((s: any) => [s.name, s.scheme]), [['a+b', ['a+b']], ['k', ['k']]])
    deepStrictEqual(fact(m.main[KIT], 'schemes').map((s: any) => [s.scheme, s.primary]),
      [['a+b', true], ['k', false]])
    deepStrictEqual(warned(warnDroppedSets, m).notes, [])
  })

  test('drop: a set no client sends is left out with a warning, and the rest are kept', () => {
    const cases: [string, any, string, string[], any[][]][] = [
      ['a name holding + that another set has', {
        scheme: { 'a+b': KEY, a: KEY, b: KEY, k: KEY }, requirement: [['a+b'], ['a', 'b'], ['k']],
      }, 'the security set `a+b` is left out: the name of its scheme `a+b` holds `+`',
      ['a+b', 'k'], [['a', true], ['k', false], ['b', false]]],
      ['two exchanges', {
        scheme: { o1: oauth(CC_EXCHANGE), o2: oauth(CC_EXCHANGE), k: KEY },
        requirement: [['o1', 'o2'], ['k']],
      }, 'the security set `o1+o2` is left out: its schemes `o1` and `o2` each exchange', ['k'], [['k', true]]],
      ['two signing schemes', {
        scheme: { h1: HMAC('x-sig-a'), h2: HMAC('x-sig-b'), k: KEY },
        requirement: [['h1', 'h2'], ['k']],
      }, 'the security set `h1+h2` is left out: its schemes `h1` and `h2` each sign', ['k'], [['k', true]]],
    ]
    for (const [label, info, note, sets, schemes] of cases) {
      const m = model(info)
      const kit = m.main[KIT]
      deepStrictEqual(fact(kit, 'sets').map((s: any) => s.name), sets, label)
      deepStrictEqual(fact(kit, 'schemes').map((s: any) => [s.scheme, s.primary]), schemes, label)
      const { out, notes } = warned(warnDroppedSets, m)
      strictEqual(out.length, 1, label)
      strictEqual(notes.length, 1, label)
      strictEqual(notes[0].point, 'security-set-dropped')
      ok(notes[0].note.startsWith(note), notes[0].note)
      ok(!notes[0].note.includes('declares no security'), notes[0].note)
    }
  })

  test('drop: with no set left, the SDK declares no security, and the warning says so', () => {
    const m = model({ scheme: { o1: oauth(CC_EXCHANGE), o2: oauth(CC_EXCHANGE) },
      requirement: [['o1', 'o2']] }, REQUIRED)
    const kit = m.main[KIT]
    deepStrictEqual(fact(kit, 'sets'), [])
    deepStrictEqual(fact(kit, 'schemes'), [])
    strictEqual(kit.info.security, undefined)
    deepStrictEqual(fact(kit, 'auth').credential, [])
    const { notes } = warned(warnDroppedSets, m)
    strictEqual(notes.length, 1)
    ok(notes[0].note.includes('its schemes `o1` and `o2` each exchange'), notes[0].note)
    ok(notes[0].note.endsWith('No set is left, so the SDK declares no security'), notes[0].note)
    deepStrictEqual(warned(warnDroppedSets, model(TWO)).notes, [])
  })

  test('feature: generation reports a first set needing a feature the model leaves off', () => {
    const cc = { scheme: { oauth: oauth(CC_EXCHANGE) }, requirement: [['oauth']] }
    const absent = warned(warnSetFeatures, model(cc))
    deepStrictEqual(absent.out, ['secrets'])
    strictEqual(absent.notes[0].point, 'security-set-feature')
    ok(absent.notes[0].note.includes('secrets is not in the model'), absent.notes[0].note)

    const off = warned(warnSetFeatures, model(cc, '', ['test', 'secrets']))
    deepStrictEqual(off.out, ['secrets'])
    ok(off.notes[0].note.includes('secrets is off unless a client switches it on'), off.notes[0].note)

    const on = warned(warnSetFeatures, model(cc,
      'main: kit: feature: secrets: config: options: active: true\n', ['test', 'secrets']))
    deepStrictEqual(on, { out: [], notes: [] })

    // A later set's feature is the caller's to switch on.
    const later = { scheme: { k: KEY, oauth: oauth(CC_EXCHANGE) }, requirement: [['k'], ['oauth']] }
    deepStrictEqual(warned(warnSetFeatures, model(later)), { out: [], notes: [] })
  })
})
