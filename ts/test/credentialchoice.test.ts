import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'

import { KIT } from './generateharness'
import { PAYCONEX_MODEL_9 } from './hmacvectors'
import { construct, refused, shipped } from './optionsharness'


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

const SETS = 'api_token, api_email+api_key, user_service_key'

const CC_EXCHANGE = {
  grant: 'client_credentials', method: 'POST', response: 'access_token', scope: 'widgets:read',
  url: 'https://vault.example.com/oauth/token',
}

// A key, then an OAuth scheme that refreshes its token with the client's credentials.
const CLIENT = {
  scheme: {
    key: { type: 'apiKey', in: 'query', name: 'key' },
    oauth: { type: 'oauth2', in: 'header', name: 'Authorization', prefix: 'Bearer', exchange: CC_EXCHANGE },
  },
  requirement: [['key'], ['oauth']],
}


function info(security: any) {
  return (model: any) => {
    const at = model.main[KIT].info
    delete at.security
    at.scheme = structuredClone(security.scheme)
    at.requirement = structuredClone(security.requirement)
  }
}


for (const lang of ['ts', 'js'] as const) {
  describe(lang + ' makeOptions: the set a client sends', () => {
    const two = shipped(lang, '', undefined, undefined, info(TWO))
    const make = (options: any) => construct(two.makeOptions, options, two.config)
    const chosen = (options: any) => make(options).auth.scheme

    test('a set is named by its schemes\' names joined by +, in any order', () => {
      strictEqual(chosen({ auth: { scheme: 'api_key+api_email' } }), 'api_email+api_key')
      strictEqual(chosen({ auth: { scheme: 'api_email+api_key' } }), 'api_email+api_key')
    })

    test('a declared name names the set that holds it alone, and a kind its one scheme', () => {
      strictEqual(chosen({ auth: { scheme: 'user_service_key' } }), 'user_service_key')
      strictEqual(chosen({ auth: { scheme: 'bearer' } }), 'api_token')
    })

    test('a name no set holds alone, a shared kind and an unknown name are refused, listing the sets', () => {
      refused(() => make({ auth: { scheme: 'api_email' } }), 'scheme_unknown', "'api_email'",
        "'api_email+api_key'")
      refused(() => make({ auth: { scheme: 'apikey' } }), 'scheme_ambiguous', "3 'apikey'",
        'name one of api_email+api_key, user_service_key')
      refused(() => make({ auth: { scheme: 'nope' } }), 'scheme_unknown', "'nope'", SETS)
    })

    test('with none named, the first set whose every record has a value, else the first', () => {
      strictEqual(chosen({ apiemail: 'e1', apikey: 'k1' }), 'api_email+api_key')
      strictEqual(chosen({ userservicekey: 'u1', apiemail: 'e1' }), 'user_service_key')
      strictEqual(chosen({ token: 't1', apiemail: 'e1', apikey: 'k1' }), 'api_token')
      strictEqual(chosen({ apiemail: 'e1' }), 'api_token')
      strictEqual(chosen({}), 'api_token')
    })

    test('auth.name and auth.prefix apply to a set of one scheme, and are refused with several', () => {
      for (const auth of [{ name: 'X-Other' }, { prefix: 'Token' }]) {
        refused(() => make({ auth: { scheme: 'api_email+api_key', ...auth } }), 'set_placement',
          "'api_email+api_key'")
        refused(() => make({ apiemail: 'e1', apikey: 'k1', auth }), 'set_placement',
          "'api_email+api_key'")
        strictEqual(chosen({ auth: { scheme: 'user_service_key', ...auth } }), 'user_service_key')
      }
    })
  })


  describe(lang + ' makeOptions: a project that requires its credential, across sets', () => {
    const two = shipped(lang, REQUIRED, undefined, undefined, info(TWO))
    const make = (options: any) => construct(two.makeOptions, options, two.config)

    test('with no set chosen, the refusal names every set, sets by or and options by and', () => {
      refused(() => make({}), 'auth_required',
        'set `token`, or `apiemail` and `apikey`, or `userservicekey`',
        'set auth.active to false')
      refused(() => make({ apiemail: 'e1' }), 'auth_required', 'set `token`, or `apiemail` and')
    })

    test('a set the caller names is refused without its own options, by path', () => {
      refused(() => make({ apikey: 'k1', auth: { scheme: 'api_email+api_key' } }), 'auth_required',
        'set the apiemail option,')
    })

    test('a set every record of which has a value constructs, and the exemptions stand', () => {
      strictEqual(make({ apiemail: 'e1', apikey: 'k1' }).auth.scheme, 'api_email+api_key')
      make({ auth: { active: false } })
      make({ test: { active: true } })
      make({ feature: { secrets: { active: true } } })
    })
  })


  describe(lang + ' makeOptions: a scheme placed anywhere is chosen, and a server names a set', () => {
    test('a scheme that places its credential elsewhere than the first constructs', () => {
      const client = shipped(lang, '', undefined, undefined, info(CLIENT))
      strictEqual(construct(client.makeOptions, { auth: { scheme: 'key' } }, client.config).auth.scheme,
        'key')
      const keyed = {
        scheme: { ...CLIENT.scheme, keyH: { type: 'apiKey', in: 'header', name: 'X-Key' } },
        requirement: [['keyH'], ['key']],
      }
      const placed = shipped(lang, '', undefined, undefined, info(keyed))
      strictEqual(construct(placed.makeOptions, { auth: { scheme: 'key' } }, placed.config).auth.scheme,
        'key')
    })

    test('the server in use names its set where the caller names none', () => {
      const pay = shipped(lang, PAYCONEX_MODEL_9, undefined, ['test', 'log', 'hmac'])
      const make = (options: any) => construct(pay.makeOptions, options, pay.config)
      strictEqual(make({ server: { name: 'cert' } }).auth.scheme, 'basicAuth')
      strictEqual(make({ test: { active: true } }).auth.scheme, 'hmac')
    })
  })


  describe(lang + ' makeOptions: a signing set whose feature is off', () => {
    const pay = (extra: string) => shipped(lang, PAYCONEX_MODEL_9 + extra, undefined, ['test', 'log', 'hmac'])
    const keys = { key: { id: 'i1', secret: 's1' } }

    test('constructs where the project does not require its credential', () => {
      const open = pay('')
      strictEqual(construct(open.makeOptions, keys, open.config).auth.scheme, 'hmac')
    })

    test('is refused where the project requires its credential', () => {
      const closed = pay(REQUIRED)
      refused(() => construct(closed.makeOptions, keys, closed.config), 'hmac_inactive', "'hmac'",
        'is not active')
    })
  })


  describe(lang + ' makeOptions: a chosen exchange sits beneath the caller\'s', () => {
    const client = shipped(lang, '', undefined, ['test', 'secrets'], info(CLIENT))
    const make = (options: any) => construct(client.makeOptions, options, client.config)
    const exchange = (options: any) => make(options).feature.secrets.exchange

    test('the scheme\'s declared exchange is the default of the feature\'s', () => {
      const opts = make({ auth: { scheme: 'oauth' }, feature: { secrets: { active: true } } })
      const x = opts.feature.secrets.exchange
      deepStrictEqual([x.grant, x.url, x.active], ['client_credentials', CC_EXCHANGE.url, false])
      // The scope has an option of its own, so it defaults there.
      strictEqual(opts.client?.scope, CC_EXCHANGE.scope)
      strictEqual(make({ auth: { scheme: 'oauth' }, client: { scope: 'own' } }).client.scope, 'own')
      strictEqual(make({ auth: { scheme: 'key' } }).client.scope, '')
    })

    test('the caller\'s own exchange options win', () => {
      const x = exchange({ auth: { scheme: 'oauth' },
        feature: { secrets: { active: true, exchange: { active: true, url: 'https://own.test/t' } } } })
      deepStrictEqual([x.grant, x.url, x.active], ['client_credentials', 'https://own.test/t', true])
    })

    test('another set leaves the feature\'s defaults as the model has them', () => {
      const x = exchange({ auth: { scheme: 'key' }, feature: { secrets: { active: true } } })
      strictEqual(x.grant, 'refresh_token')
    })
  })
}
