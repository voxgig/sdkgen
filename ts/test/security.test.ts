import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'
import Fs from 'node:fs'
import Path from 'node:path'

import { deriveSecurity, infoSecurity } from '../dist/sdkgen.js'


const BEARER = { type: 'http', http: 'bearer', in: 'header', name: 'Authorization', prefix: 'Bearer' }
const BASIC = { type: 'http', http: 'basic', in: 'header', name: 'Authorization', prefix: 'Basic' }
const HEADER_KEY = { type: 'apiKey', in: 'header', name: 'X-Api-Key', prefix: '' }
const QUERY_KEY = { type: 'apiKey', in: 'query', name: 'key', prefix: '' }
const COOKIE_KEY = { type: 'apiKey', in: 'cookie', name: 'sid', prefix: '' }
const OAUTH = { type: 'oauth2', in: 'header', name: 'Authorization', prefix: 'Bearer' }
const EXCHANGE = { grant: 'client_credentials', method: 'POST', response: 'access_token',
  scope: 'read', path: 'oauth/token' }
const HMAC = { type: 'hmac', hmac: { header: 'authorization', value: 'Hmac {signature}',
  sign: '{method} {path}', digest: 'sha256' } }

const as8 = (scheme: string, s: any) => {
  const { http: _http, exchange: _exchange, ...rest } = s
  return { scheme, ...rest }
}

const model = (info: any) => ({ main: { kit: { info } } })


describe('security: info.security from info.scheme and info.requirement', () => {

  test('each scheme kind alone gives the shape apidef 8 wrote', () => {
    for (const [name, s] of Object.entries({
      bearer: BEARER, basic: BASIC, key: HEADER_KEY, q: QUERY_KEY, c: COOKIE_KEY, oauth: OAUTH,
    })) {
      deepStrictEqual(infoSecurity({ scheme: { [name]: s }, requirement: [[name]] }), as8(name, s), name)
    }
  })

  test('an exchange stays on the scheme a client sends alone, and on no alternative', () => {
    deepStrictEqual(infoSecurity({
      scheme: { oauth: { ...OAUTH, exchange: EXCHANGE }, key: { ...HEADER_KEY, exchange: EXCHANGE } },
      requirement: [['oauth'], ['key']],
    }), { ...as8('oauth', OAUTH), alternatives: [[as8('key', HEADER_KEY)]], exchange: EXCHANGE })
    deepStrictEqual(infoSecurity({ scheme: { oauth: OAUTH }, requirement: [['oauth']] }),
      as8('oauth', OAUTH))
  })

  test('a signing scheme carries its hmac block and no placement', () => {
    deepStrictEqual(infoSecurity({ scheme: { hmac: HMAC, basicAuth: BASIC },
      requirement: [['hmac'], ['basicAuth']] }), {
      scheme: 'hmac', type: 'hmac', hmac: HMAC.hmac, alternatives: [[as8('basicAuth', BASIC)]],
    })
  })

  test('every other set is an alternative, in order, a set of two included', () => {
    deepStrictEqual(infoSecurity({
      scheme: { bearer: BEARER, email: HEADER_KEY, key: QUERY_KEY },
      requirement: [['bearer'], ['email', 'key'], ['key']],
    }), {
      ...as8('bearer', BEARER),
      alternatives: [[as8('email', HEADER_KEY), as8('key', QUERY_KEY)], [as8('key', QUERY_KEY)]],
    })
  })

  test('a first set of two names its first, and stays among the alternatives', () => {
    deepStrictEqual(infoSecurity({ scheme: { a: HEADER_KEY, b: QUERY_KEY },
      requirement: [['a', 'b']] }), {
      ...as8('a', HEADER_KEY), alternatives: [[as8('a', HEADER_KEY), as8('b', QUERY_KEY)]],
    })
  })

  test('no security, an empty requirement or an undescribed name derives nothing', () => {
    for (const info of [undefined, {}, { auth: false }, { scheme: { a: BEARER }, requirement: [] },
      { scheme: { a: BEARER } }, { requirement: [['a']] }, { scheme: {}, requirement: [['a']] }]) {
      strictEqual(infoSecurity(info), undefined, JSON.stringify(info))
    }
    const before = { security: as8('a', BEARER) }
    deepStrictEqual(deriveSecurity(model(before)), model({ security: as8('a', BEARER) }))
  })

  test('keys a model already holds under info.security win, and a second pass changes nothing', () => {
    const info: any = { scheme: { a: HEADER_KEY, b: BASIC }, requirement: [['a'], ['b']],
      security: { prefix: 'Token' } }
    deriveSecurity(model(info))
    const once = structuredClone(info.security)
    deepStrictEqual(once, { ...as8('a', HEADER_KEY), prefix: 'Token', alternatives: [[as8('b', BASIC)]] })
    deriveSecurity(model(info))
    deepStrictEqual(info.security, once)
  })
})


// Each pair is the info block apidef 8.40.0 and 9.0.0 build from one definition.
const PAIRS = JSON.parse(Fs.readFileSync(
  Path.join(__dirname, '..', 'test', 'security-pairs.json'), 'utf8'))

describe('security: real definitions built by both apidef majors', () => {
  for (const pair of PAIRS.pairs) {
    test(pair.name, () => {
      const derived = infoSecurity(pair.v9)
      const expected = null == pair.differs ? pair.v840.security :
        pair.expected
      deepStrictEqual(derived, expected, pair.differs ?? '')
    })
  }

  test('the table covers each kind', () => {
    const kinds = new Set<string>()
    for (const pair of PAIRS.pairs) {
      for (const s of Object.values(pair.v9.scheme ?? {}) as any[]) {
        kinds.add(String(s.type).toLowerCase() + ('apikey' === String(s.type).toLowerCase() ?
          ':' + s.in : 'http' === s.type ? ':' + s.http : '') + (s.exchange ? '+exchange' : ''))
      }
      if (null == pair.v9.scheme) kinds.add('none')
    }
    for (const kind of ['apikey:header', 'apikey:query', 'http:bearer', 'http:basic', 'oauth2',
      'oauth2+exchange', 'hmac', 'none']) {
      strictEqual(kinds.has(kind), true, kind + ' in ' + [...kinds].join(', '))
    }
  })
})
