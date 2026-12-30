import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { configDefinition, fact } from '../dist/sdkgen'
import { optionSpec, optionTable } from '../dist/helpers/optspec'

import {
  API_MODEL, BASIC_TEMPLATED, featureOptionRows, generateLoadable, makeModel,
} from './generateharness'
import { sandboxLoad, struct } from './featureharness'


const KIT = 'kit'
const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')


// The API's security as apidef records it, and an API that says nothing of auth.
const SECURED = API_MODEL.replace('auth: false', 'auth: true')
const UNSTATED = API_MODEL.replace(', auth: false', '')
// As the Root prepares the model before a target's config reads it.
function defOf(model: any): any {
  model.const = { name: model.name, Name: 'Demo' }
  return configDefinition(model, 'ts').def
}

const scheme = (fields: string) => `main: kit: info: security: { ${fields} }\n`
const BASIC = scheme("scheme: 'basicAuth', type: 'http', in: 'header', name: 'Authorization', prefix: 'Basic'")
const BEARER = scheme("type: 'http', prefix: 'Bearer'")
const HEADER_KEY = scheme("type: 'apiKey', in: 'header', name: 'X-Api-Key'")
const QUERY_KEY = scheme("type: 'apiKey', in: 'query', name: 'api_key'")
const SIGNING = scheme("scheme: 'sig', type: 'hmac', hmac: { header: 'authorization', " +
  "value: 'Hmac id=\"{id}\", response=\"{signature}\"', sign: '{method} {path}' }") +
  'main: kit: feature: hmac: config: options: active: true\n'

// The one line a project writes to refuse a client without its credential.
const REQUIRED = 'main: kit: config: auth: required: true\n'

// The station feature as its package declares it: a transport wrap, off by default.
const STATION = `
main: kit: feature: station: {
  name: key()
  title: 'Station control surface binding'
  active: true
  transport: 'wrap'
  config: options: { active: false }
}
`

// What station's adopt path passes where the SDK does not generate station.
const stationCarried = (active: boolean) => ({ feature: { station: { active } },
  extend: [{ name: 'station', version: '0.0.0', active: true, init() { } }] })

// The first server is templated, one has no description, two share one, and
// one is described as the name the shared one would take next.
const SERVERS = `main: kit: info: servers: [
  { url: 'https://{region}.api.example.test', description: 'Production server',
    variables: { region: { default: 'eu' } } },
  { url: 'https://sandbox.example.test', description: 'Sandbox (test) environment!' },
  { url: 'https://{zone}.edge.example.test', variables: { zone: { default: 'z1' } } },
  { url: 'https://backup.example.test', description: 'Production server' },
  { url: 'https://other.example.test', description: 'production_server_2' },
]
`


// A declared scheme is not a required credential: by default no scheme lists
// one, and a project that requires its credential lists what the scheme needs.
describe('construction facts: the credential a static scheme needs', () => {

  const CASES: [string, string, string, string[]][] = [
    ['HTTP Basic', SECURED, BASIC, ['username', 'password']],
    ['HTTP bearer', SECURED, BEARER, ['token']],
    ['Swagger basic, which is HTTP Basic', SECURED,
      scheme("type: 'basic', prefix: 'Basic'"), ['username', 'password']],
    ['an API key in a header', SECURED, HEADER_KEY, ['apikey']],
    ['an API key in the query', SECURED, QUERY_KEY, ['apikey']],
    ['an API key in a cookie', SECURED, scheme("type: 'apiKey', in: 'cookie', name: 'session'"), []],
    ['OAuth 2', SECURED, scheme("type: 'oauth2', prefix: 'Bearer'"), []],
    ['OpenID Connect', SECURED, scheme("type: 'openIdConnect', prefix: 'Bearer'"), []],
    ['no security', API_MODEL, '', []],
    ['auth unstated, with no scheme', UNSTATED, '', []],
    ['a project that declares auth', API_MODEL, "main: kit: config: auth: { active: true, prefix: 'Bearer' }\n",
      ['token']],
    ['a project that switches the scheme off', SECURED, BASIC + 'main: kit: config: auth: active: false\n', []],
  ]

  for (const [label, api, extra, needs] of CASES) {
    test(label + ': none by default', () => {
      const model = makeModel(['ts'], undefined, extra, ['test'], undefined, api)
      deepStrictEqual(fact(model.main[KIT], 'auth').needs, needs)
      deepStrictEqual(fact(model.main[KIT], 'auth').credential, [])
      strictEqual(defOf(model).credential, undefined)
      deepStrictEqual(defOf(model).needs, 0 === needs.length ? undefined : needs)
      for (const s of fact(model.main[KIT], 'schemes')) {
        deepStrictEqual(s.credential, [], s.scheme)
      }
    })

    test(label + ': where the project requires it', () => {
      const model = makeModel(['ts'], undefined, extra + REQUIRED, ['test'], undefined, api)
      deepStrictEqual(fact(model.main[KIT], 'auth').credential, needs)
      deepStrictEqual(defOf(model).credential,
        0 === needs.length ? undefined : needs)
    })
  }
})


describe('construction facts: each server is named once', () => {

  test('by description, else index, and a shared name is suffixed', () => {
    const model = makeModel(['ts'], undefined, SERVERS, ['test'])
    deepStrictEqual(fact(model.main[KIT], 'servers').map((s: any) => s.name), [
      'production_server', 'sandbox_test_environment', '2', 'production_server_3', 'production_server_2'])
    deepStrictEqual(fact(model.main[KIT], 'servers')[2], {
      name: '2', url: 'https://{zone}.edge.example.test', description: '', variables: { zone: 'z1' },
      scheme: '', set: '',
    })
  })

  test('a project renames a server in its own model', () => {
    const model = makeModel(['ts'], undefined, SERVERS +
      "main: kit: info: servers: [{ name: 'live' }, {}, { name: 'edge' }]\n", ['test'])
    deepStrictEqual(fact(model.main[KIT], 'servers').map((s: any) => s.name), [
      'live', 'sandbox_test_environment', 'edge', 'production_server', 'production_server_2'])
  })

  test('the config lists every server, with the variables it declares', () => {
    const def = defOf(makeModel(['ts'], undefined, SERVERS, ['test']))
    deepStrictEqual(def.servers.slice(0, 3), [
      { name: 'production_server', url: 'https://{region}.api.example.test', variables: { region: 'eu' } },
      { name: 'sandbox_test_environment', url: 'https://sandbox.example.test' },
      { name: '2', url: 'https://{zone}.edge.example.test', variables: { zone: 'z1' } },
    ])
    strictEqual(def.options.base, def.servers[0].url)
  })

  test('a model with no server lists none', () => {
    const model = makeModel(['ts'], undefined, '', ['test'])
    deepStrictEqual(fact(model.main[KIT], 'servers'), [])
    strictEqual(defOf(model).servers, undefined)
  })
})


// makeOptions as each reference target ships it, with the option table, spec
// and config a model of that shape generates.
function shipped(lang: 'ts' | 'js', extra: string, api: string = SECURED,
  features: string[] = ['test', 'secrets']): { makeOptions: any, config: any } {
  const model = makeModel(['ts'], undefined, extra, features, undefined, api)
  const config = defOf(model)
  const OPTION = Object.fromEntries(optionTable(model, 'ts').map(({ id, ...entry }) => [id, entry]))
  const sch = { OPTION, OPTSPEC: optionSpec(model, 'ts'), ENTITYSPEC: {} }
  const dir = Path.join(TM, lang, 'src', 'utility')
  const ext = 'ts' === lang ? '.ts' : '.js'
  const media = sandboxLoad(Path.join(dir, 'MediaUtility' + ext), {})
  const clean = sandboxLoad(Path.join(dir, 'CleanUtility' + ext),
    { '../types': {}, '../Schema': sch, './MediaUtility': media })
  const option = sandboxLoad(Path.join(dir, 'OptionUtility' + ext),
    { '../types': {}, '../Schema': sch, './StructUtility': struct })
  const makeOptions = sandboxLoad(Path.join(dir, 'MakeOptionsUtility' + ext),
    { '../types': {}, '../Schema': sch, './CleanUtility': clean, './OptionUtility': option }).makeOptions
  return { makeOptions, config }
}


const ctxerror = (code: string, msg: string) => Object.assign(new Error(msg), { code })

function construct(makeOptions: any, options: any, config: any): any {
  return makeOptions({ utility: { struct }, config: struct.clone(config), options, error: ctxerror })
}

function refused(run: () => any, code: string, ...words: string[]): void {
  throws(run, (err: any) => {
    strictEqual(err.code, code, err.message)
    for (const word of words) {
      ok(err.message.includes(word), 'the message names ' + word + ': ' + err.message)
    }
    return true
  })
}


// Each scheme alone, the first the primary; one sends its key in the query.
const SCHEMES = `
main: kit: info: scheme: {
  basicAuth: { type: 'http', http: 'basic', in: 'header', name: 'Authorization', prefix: 'Basic' }
  keyA: { type: 'apiKey', in: 'header', name: 'X-Key-A' }
  keyB: { type: 'apiKey', in: 'header', name: 'X-Key-B' }
  keyQ: { type: 'apiKey', in: 'query', name: 'key' }
}
main: kit: info: requirement: [ [ 'basicAuth' ], [ 'keyA' ], [ 'keyB' ], [ 'keyQ' ] ]
`

const SIGNED = `
main: kit: info: scheme: hmac: {
  type: 'hmac'
  hmac: {
    header: 'authorization'
    value: 'Hmac id="{id}", signature="{signature}"'
    sign: '{method} {path}'
    digest: 'sha256', key: 'utf8', output: 'hex'
  }
}
main: kit: info: requirement: [ [ 'hmac' ] ]
`


for (const lang of ['ts', 'js'] as const) {
  describe(lang + ' makeOptions: a project that requires its credential refuses a client without it', () => {
    const { makeOptions, config } = shipped(lang, BASIC + SERVERS + REQUIRED)
    const make = (options: any) => construct(makeOptions, options, config)

    test('no credential at all is refused, naming both options and the opt-out', () => {
      refused(() => make({}), 'auth_required', 'set the username and password options',
        'only endpoints needing no credential, set auth.active to false')
    })

    test('HTTP Basic with an empty password is refused, naming the password', () => {
      for (const password of [undefined, '']) {
        refused(() => make({ username: 'u1', password }), 'auth_required', 'set the password option,')
      }
      refused(() => make({ password: 'p1' }), 'auth_required', 'set the username option,')
    })

    test('both given, it constructs', () => {
      strictEqual(make({ username: 'u1', password: 'p1' }).username, 'u1')
    })

    test('auth switched off, the test option, the test feature and the secrets feature exempt it', () => {
      strictEqual(make({ auth: { active: false } }).auth.active, false)
      make({ test: { active: true } })
      make({ feature: { test: { active: true } } })
      make({ feature: { secrets: { active: true } } })
      refused(() => make({ feature: { secrets: { active: false } } }), 'auth_required')
    })

    test('a config that lists no credential constructs', () => {
      for (const credential of [[], undefined]) {
        const schemes = config.schemes.map((s: any) => ({ ...s, credential: [] }))
        const sets = config.sets.map((s: any) => ({ ...s, credential }))
        construct(makeOptions, {}, { ...config, credential, schemes, sets })
      }
    })

    test('the refusal is cleaned like any error', () => {
      refused(() => make({ username: 'u1', clean: { values: ['credential'] } }),
        'auth_required', 'requires a [redacted]')
    })
  })


  describe(lang + ' makeOptions: an active station exempts it, as secrets does', () => {
    const generated = shipped(lang, BASIC + SERVERS + REQUIRED + STATION)
    const plain = shipped(lang, BASIC + SERVERS + REQUIRED)
    const make = (sdk: any, options: any) => construct(sdk.makeOptions, options, sdk.config)

    test('a generated station constructs while active, and is no exemption off', () => {
      make(generated, { feature: { station: { active: true } } })
      refused(() => make(generated, {}), 'auth_required')
      refused(() => make(generated, { feature: { station: { active: false } } }), 'auth_required')
    })

    test('a station an extend instance carries constructs while its option is on', () => {
      make(plain, stationCarried(true))
      refused(() => make(plain, stationCarried(false)), 'auth_required')
      refused(() => make(plain, { extend: stationCarried(true).extend }), 'auth_required')
    })

    test('a station neither generated nor carried is refused as unknown first', () => {
      refused(() => make(plain, { feature: { station: { active: true } } }), 'feature_unknown',
        "no feature is named 'station'")
    })
  })


  describe(lang + ' makeOptions: only a feature the SDK generates can be switched on', () => {
    const { makeOptions, config } = shipped(lang, BASIC + SERVERS)
    const make = (options: any, cfg: any = config) =>
      construct(makeOptions, { auth: { active: false }, ...options }, cfg)

    test('an unknown active feature is refused, naming it and the features generated', () => {
      refused(() => make({ feature: { nosuch: { active: true } } }), 'feature_unknown',
        "no feature is named 'nosuch'", 'the SDK generates secrets, test')
      refused(() => make({ feature: [{ name: 'nosuch', active: true }] }), 'feature_unknown', "'nosuch'")
      refused(() => make({ feature: { nosuch: { active: true } } }, { ...config, feature: undefined }),
        'feature_unknown', 'the SDK generates none')
    })

    test('the secrets exemption on an SDK without secrets is refused, not a crash', () => {
      refused(() => construct(makeOptions, { feature: { secrets: { active: true } } },
        { ...config, feature: { test: {} } }), 'feature_unknown', "'secrets'", 'the SDK generates test')
    })

    test('an unknown feature that is not active constructs', () => {
      make({ feature: { nosuch: { active: false } } })
      make({ feature: { nosuch: {} } })
    })

    test('a name an extend instance carries constructs', () => {
      make({ feature: { nosuch: { active: true } }, extend: [{ name: 'nosuch' }] })
    })

    test('the refusal is cleaned like any error', () => {
      refused(() => make({ clean: { values: ['nosuch'] }, feature: { nosuch: { active: true } } }),
        'feature_unknown', "no feature is named '[redacted]'")
    })
  })


  describe(lang + ' makeOptions: a server named by the caller', () => {
    const { makeOptions, config } = shipped(lang, BASIC + SERVERS)
    const make = (options: any, cfg: any = config) =>
      construct(makeOptions, { auth: { active: false }, ...options }, cfg)

    test('a name gives that server\'s URL, and the option keeps the name', () => {
      const opts = make({ server: { name: 'sandbox_test_environment' } })
      strictEqual(opts.base, 'https://sandbox.example.test')
      strictEqual(opts.server.name, 'sandbox_test_environment')
    })

    test('a named server\'s own variables fill its URL, beneath the caller\'s', () => {
      strictEqual(make({ server: { name: 'production_server' } }).base, 'https://eu.api.example.test')
      strictEqual(make({ server: { name: '2' } }).base, 'https://z1.edge.example.test')
      strictEqual(make({ server: { name: '2', variable: { zone: 'z9' } } }).base,
        'https://z9.edge.example.test')
    })

    test('a variable no one fills is refused, naming where to set it', () => {
      const servers = config.servers.map((s: any) => '2' === s.name ? { ...s, variables: { zone: '' } } : s)
      const cfg = { ...config, servers }
      strictEqual(make({ server: { name: '2' }, test: { active: true } }, cfg).base,
        'https://test-zone.edge.example.test')
      refused(() => make({ server: { name: '2' } }, cfg), 'server_var_required',
        "Demo: the server variable 'zone' is required: the API base URL is " +
        "'https://{zone}.edge.example.test' — pass { server: { variable: { zone: '...' } } } " +
        'in the SDK options')
    })

    test('a literal base wins over a named server', () => {
      strictEqual(make({ server: { name: 'sandbox_test_environment' }, base: 'http://localhost:9000' }).base,
        'http://localhost:9000')
    })

    test('the variables alone fill the default server\'s URL', () => {
      strictEqual(make({}).base, 'https://eu.api.example.test')
      const opts = make({ server: { variable: { region: 'us' } } })
      strictEqual(opts.base, 'https://us.api.example.test')
      deepStrictEqual(opts.server, { variable: { region: 'us' } })
    })

    test('an unknown name fails, listing the names, in test mode too', () => {
      for (const extra of [{}, { test: { active: true } }]) {
        refused(() => make({ server: { name: 'prod' }, ...extra }), 'server_unknown',
          "'prod'", 'production_server, sandbox_test_environment, 2, production_server_3, production_server_2')
      }
      refused(() => make({ server: { name: 'x' } }, { ...config, servers: undefined }),
        'server_unknown', 'declares none')
    })

    test('a value of another type is refused as invalid', () => {
      refused(() => make({ server: 5 }), 'options_invalid', 'server')
      refused(() => make({ server: { name: 5 } }), 'options_invalid', 'server.name')
      refused(() => make({ server: { variable: { region: 5 } } }), 'options_invalid',
        'server.variable.region')
    })

    test('the options hold the variables the base was filled from', () => {
      deepStrictEqual(make({ server: { name: '2' } }).server, { name: '2', variable: { zone: 'z1' } })
      deepStrictEqual(make({ server: { name: '2', variable: { zone: 'z9' } } }).server.variable,
        { zone: 'z9' })
      deepStrictEqual(make({ server: { name: 'production_server' } }).server.variable,
        { region: 'eu' })
    })
  })


  // The first server's URL names a variable with an empty default.
  describe(lang + ' makeOptions: a variable the default server leaves empty', () => {
    const { makeOptions, config } = shipped(lang, BASIC_TEMPLATED)
    const make = (options: any) => construct(makeOptions, { auth: { active: false }, ...options }, config)
    const BASE = 'https://{tenant}.example.test/{region}'

    test('the config keeps the empty default beside the others', () => {
      deepStrictEqual(config.options.server, { variable: { tenant: '', region: 'eu' } })
      deepStrictEqual(config.servers[0].variables, { tenant: '', region: 'eu' })
    })

    test('test mode fills it, by either switch', () => {
      for (const test of [{ test: { active: true } }, { feature: { test: { active: true } } }]) {
        strictEqual(make(test).base, 'https://test-tenant.example.test/eu')
        strictEqual(make({ ...test, server: { variable: { tenant: '' } } }).base,
          'https://test-tenant.example.test/eu')
      }
    })

    test('a live client is refused without it, naming where to set it', () => {
      for (const server of [undefined, { variable: { tenant: '' } }, { variable: { region: 'us' } }]) {
        refused(() => make({ server }), 'server_var_required',
          "Demo: the server variable 'tenant' is required: the API base URL is '" + BASE +
          "' — pass { server: { variable: { tenant: '...' } } } in the SDK options")
      }
    })

    test('the caller\'s value fills it, beside the defaults', () => {
      strictEqual(make({ server: { variable: { tenant: 'acme' } } }).base, 'https://acme.example.test/eu')
      strictEqual(make({ server: { variable: { tenant: 'acme', region: 'us' } } }).base,
        'https://acme.example.test/us')
    })
  })


  describe(lang + ' makeOptions: the scheme the caller names', () => {
    const { makeOptions, config } = shipped(lang, SCHEMES)
    const make = (scheme: string) => construct(makeOptions,
      { username: 'u1', password: 'p1', keya: 'a1', keyb: 'b1', keyq: 'q1', auth: { scheme } }, config)

    test('each scheme reads its own credential option', () => {
      deepStrictEqual(config.schemes.map((s: any) => [s.name, s.kind, s.slot]), [
        ['basicAuth', 'basic', { user: 'username', pass: 'password' }],
        ['keyA', 'apikey', { key: 'keya' }],
        ['keyB', 'apikey', { key: 'keyb' }],
        ['keyQ', 'apikey', { key: 'keyq' }],
      ])
    })

    test('a declared name chooses that scheme', () => {
      strictEqual(make('keyB').auth.scheme, 'keyB')
    })

    test('a kind exactly one scheme has chooses that scheme', () => {
      strictEqual(make('basic').auth.scheme, 'basicAuth')
    })

    test('a kind several schemes share is refused, naming them', () => {
      refused(() => make('apikey'), 'scheme_ambiguous', "3 'apikey' schemes", 'keyA, keyB, keyQ')
    })

    test('a name the API does not declare is refused, listing the names', () => {
      for (const name of ['hmac', 'key']) {
        refused(() => make(name), 'scheme_unknown', "'" + name + "'", 'basicAuth, keyA, keyB, keyQ')
      }
    })

    test('a scheme that places its credential elsewhere than the primary constructs', () => {
      const opts = make('keyQ')
      const entry = config.sets.find((s: any) => 'keyQ' === s.name).scheme[0].auth
      strictEqual(entry.in, 'query')
      deepStrictEqual([opts.auth.scheme, opts.auth.name, opts.auth.prefix], ['keyQ', 'key', entry.prefix])
    })

    test('a moved credential names every option it moved to', () => {
      refused(() => construct(makeOptions, { apikey: 'k1' }, config), 'option_moved',
        'Demo: the apikey option has moved: set keya or keyb or keyq or username instead')
    })
  })


  describe(lang + ' makeOptions: a signing scheme needs the hmac feature where the project requires it', () => {
    const make = (features: string[], extra = REQUIRED) => {
      const { makeOptions, config } = shipped(lang, SIGNED + extra, SECURED, features)
      return construct(makeOptions, { key: { id: 'i1', secret: 's1' } }, config)
    }

    test('with the feature generated and off, the refusal says to switch it on', () => {
      refused(() => make(['test', 'hmac']), 'hmac_inactive', "'hmac'", 'is not active',
        'set feature.hmac.active, or choose another scheme with auth.scheme')
    })

    test('with the feature not generated, the refusal says the SDK lacks it', () => {
      refused(() => make(['test']), 'hmac_inactive', "'hmac'", 'is not in this SDK')
    })

    test('without the requirement, a client of the scheme constructs with the feature off', () => {
      strictEqual(make(['test', 'hmac'], '').auth.scheme, 'hmac')
      strictEqual(make(['test'], '').auth.scheme, 'hmac')
    })
  })


  // Every option a caller set as sdkgen 4 set it is refused before validation,
  // naming what to set now.
  describe(lang + ' makeOptions: an option in its sdkgen 4 form is refused, naming the form now', () => {
    const { makeOptions, config } = shipped(lang, BASIC + SERVERS, SECURED,
      ['test', 'secrets', 'retry', 'netsim', 'proxy', 'binary'])
    const make = (options: any) => construct(makeOptions, options, config)
    const says = (options: any, code: string, text: string) =>
      refused(() => make(options), code, 'Demo: the ' + text)

    test('a moved option names its path now', () => {
      says({ apikey: 'k1' }, 'option_moved', 'apikey option has moved: set username instead')
      says({ secret: 's1' }, 'option_moved', 'secret option has moved: set password instead')
      says({ prefix: '/v1' }, 'option_moved', 'prefix option has moved: set path.prefix instead')
      says({ suffix: '.json' }, 'option_moved', 'suffix option has moved: set path.suffix instead')
      says({ maxBuffer: 10 }, 'option_moved', 'maxBuffer option has moved: set limit.buffer instead')
      says({ server: 'sandbox' }, 'option_moved', 'server option has moved: set server.name instead')
      says({ server: { region: 'us' } }, 'option_moved',
        'server option has moved: set server.variable instead')
    })

    test('a feature option at its source key names its path now, in either form of feature', () => {
      for (const feature of [{ retry: { active: true, retries: 3 } }, [{ name: 'retry', active: true, retries: 3 }]]) {
        says({ feature }, 'option_moved',
          'feature.retry.retries option has moved: set feature.retry.count instead')
      }
      says({ feature: { retry: { maxDelay: 9 } } }, 'option_moved',
        'feature.retry.maxDelay option has moved: set feature.retry.delay.max instead')
      says({ feature: { proxy: { noProxy: ['x'] } } }, 'option_moved',
        'feature.proxy.noProxy option has moved: set feature.proxy.bypass instead')
      says({ feature: { binary: { maxBytes: 9 } } }, 'option_moved',
        'feature.binary.maxBytes option has moved: set feature.binary.size.max instead')
      says({ feature: { test: { net: { failTimes: 1 } } } }, 'option_moved',
        'feature.test.net.failTimes option has moved: set feature.test.net.fail.times instead')
    })

    test('a secrets credential moved to the client options names it', () => {
      says({ feature: { secrets: { exchange: { refresh: 'r1' } } } }, 'option_moved',
        'feature.secrets.exchange.refresh option has moved: set refresh instead')
      says({ feature: { secrets: { exchange: { clientid: 'c1' } } } }, 'option_moved',
        'feature.secrets.exchange.clientid option has moved: set client.id instead')
      says({ feature: { secrets: { exchange: { clientsecret: 'c1' } } } }, 'option_moved',
        'feature.secrets.exchange.clientsecret option has moved: set client.secret instead')
      says({ feature: { secrets: { exchange: { scope: 's' } } } }, 'option_moved',
        'feature.secrets.exchange.scope option has moved: set client.scope instead')
    })

    test('a retired option is refused with its reason', () => {
      says({ entity: {} }, 'option_retired', 'entity option is retired: no client reads it')
      says({ test: { entity: {} } }, 'option_retired', 'test.entity option is retired: no client reads ' +
        'it, and the test feature reads its own entity option')
      says({ auth: { basic: true } }, 'option_retired', 'auth.basic option is retired: the API ' +
        'definition decides whether a scheme is HTTP Basic')
      says({ auth: { in: 'query' } }, 'option_retired', 'auth.in option is retired: the API ' +
        'definition decides where the credential is sent')
    })

    test('an option of its former type is refused, showing the type now', () => {
      says({ auth: null }, 'option_retyped', 'auth option is a map now: pass { active: false } in place of null')
      says({ allow: { method: 'GET,POST' } }, 'option_retyped',
        "allow.method option is a list now: pass ['GET', 'POST'] in place of 'GET,POST'")
      says({ allow: { op: 'load,list' } }, 'option_retyped',
        "allow.op option is a list now: pass ['load', 'list'] in place of 'load,list'")
      says({ clean: { keys: 'key,secret' } }, 'option_retyped',
        "clean.keys option is a list now: pass ['key', 'secret'] in place of 'key,secret'")
      says({ clean: { values: 'one,two' } }, 'option_retyped',
        "clean.values option is a list now: pass ['one', 'two'] in place of 'one,two'")
      says({ clean: { hint: '2' } }, 'option_retyped', "clean.hint option is an integer now: pass 2 in place of '2'")
      says({ clean: { min: '4' } }, 'option_retyped', "clean.min option is an integer now: pass 4 in place of '4'")
      says({ feature: { netsim: { latency: 20 } } }, 'option_retyped',
        'feature.netsim.latency option is a map now: pass { min: 20, max: 20 } in place of 20')
      says({ feature: { test: { net: { latency: 20 } } } }, 'option_retyped',
        'feature.test.net.latency option is a map now: pass { min: 20, max: 20 } in place of 20')
      says({ feature: { proxy: { bypass: 'localhost' } } }, 'option_retyped',
        "feature.proxy.bypass option is a list now: pass ['localhost', '.internal'] in place of " +
        "'localhost,.internal'")
    })

    test('the form now constructs, and a feature reads it at its source key', () => {
      const opts = make({ username: 'u1', password: 'p1', path: { prefix: '/v1' }, limit: { buffer: 10 },
        allow: { method: ['get'] }, clean: { keys: ['key'], hint: 2, min: 4 },
        feature: { retry: { active: true, count: 3, delay: { max: 9 } },
          netsim: { latency: { min: 1, max: 2 } }, proxy: { bypass: ['localhost'] } } })
      strictEqual(opts.path.prefix, '/v1')
      deepStrictEqual(opts.allow.method, ['get'])
      deepStrictEqual(opts.feature.netsim.latency, { min: 1, max: 2 })
    })

    test('a value the spec does not admit is invalid, in the validator\'s words', () => {
      refused(() => make({ extend: 'x' }), 'options_invalid',
        'Expected field extend to be at least 1 of list, nil, but found string: x.')
      refused(() => make({ tokens: 't1' }), 'options_invalid', 'Unexpected keys at field <root>: tokens')
    })

    test('test.active switches the test feature on', () => {
      strictEqual(make({ test: { active: true } }).feature.test.active, true)
    })
  })


  // A credential option no scheme of the SDK reads is refused before
  // validation, saying why; a key a scheme's option took over is still moved.
  describe(lang + ' makeOptions: a credential no scheme reads is refused, saying why', () => {
    const maker = (extra: string, api: string) => {
      const { makeOptions, config } = shipped(lang, extra, api, ['test'])
      return (options: any) => construct(makeOptions, options, config)
    }
    const says = (make: (options: any) => any, options: any, at: string, reason: string) =>
      refused(() => make(options), 'option_unused', 'Demo: the ' + at + ' option is not used: ' + reason)

    test('where the API declares no scheme, every credential key, 4.x or 5.0.0', () => {
      const make = maker('', API_MODEL)
      const none = 'this API declares no credential'
      says(make, { apikey: 'k1' }, 'apikey', none)
      says(make, { secret: 's1' }, 'secret', none)
      says(make, { token: 't1' }, 'token', none)
      says(make, { username: 'u1', password: 'p1' }, 'password', none)
      says(make, { key: { id: 'i1' } }, 'key.id', none)
      says(make, { apikey: 'k1', key: { secret: 's1' } }, 'key.secret', none)
      says(make, { apikey: null }, 'apikey', none)
      ok(make({}))
      ok(maker('', UNSTATED)({}))
      says(maker('', UNSTATED), { apikey: 'k1' }, 'apikey', none)
    })

    test('where the scheme reads other options, naming them', () => {
      const basic = maker(BASIC, SECURED)
      const pair = "this API's credential is set with the password and username options"
      says(basic, { token: 't1' }, 'token', pair)
      says(basic, { key: { id: 'i1', secret: 's1' } }, 'key.id', pair)
      ok(basic({ username: 'u1', password: 'p1' }))

      const key = maker(HEADER_KEY, SECURED)
      const one = "this API's credential is set with the apikey option"
      says(key, { secret: 's1' }, 'secret', one)
      says(key, { token: 't1' }, 'token', one)
      says(key, { apikey: 'k1', username: 'u1' }, 'username', one)
      ok(key({ apikey: 'k1' }))
    })

    test('a key a scheme\'s option took over is refused as moved', () => {
      const basic = maker(BASIC, SECURED)
      refused(() => basic({ apikey: 'k1' }), 'option_moved',
        'Demo: the apikey option has moved: set username instead')
      refused(() => basic({ secret: 's1' }), 'option_moved',
        'Demo: the secret option has moved: set password instead')
      refused(() => maker(BEARER, SECURED)({ apikey: 'k1' }), 'option_moved',
        'Demo: the apikey option has moved: set token instead')
      says(maker(BEARER, SECURED), { secret: 's1' }, 'secret',
        "this API's credential is set with the token option")
    })

    test('where the project switches auth off, the SDK sends none', () => {
      says(maker(BASIC + 'main: kit: config: auth: active: false\n', SECURED), { token: 't1' }, 'token',
        'this SDK sends no credential')
    })

    test('the refusal names the key and never its value', () => {
      throws(() => maker('', API_MODEL)({ apikey: 'k1-canary-value' }), (err: any) =>
        'option_unused' === err.code && !JSON.stringify([err.message, err.stack]).includes('k1-canary'))
    })
  })


  // A list option replaces the default whole: a merge by index would keep the
  // default's tail.
  describe(lang + ' makeOptions: a list replaces its default', () => {
    const { makeOptions, config } = shipped(lang, BASIC + SERVERS, SECURED, ['test', 'retry'])
    const make = (options: any, cfg: any = config) =>
      construct(makeOptions, { auth: { active: false }, ...options }, cfg)

    test('a client option list', () => {
      deepStrictEqual(make({ allow: { method: ['get'] } }).allow.method, ['get'])
      deepStrictEqual(make({ clean: { keys: ['k'] } }).clean.keys, ['k'])
      deepStrictEqual(make({}).allow.method, ['GET', 'PUT', 'POST', 'PATCH', 'DELETE', 'OPTIONS'])
    })

    test('a feature option list', () => {
      deepStrictEqual(make({ feature: { retry: { active: true, statuses: [503] } } }).feature.retry.statuses,
        [503])
    })

    test('a list in the project\'s own config options', () => {
      const cfg = { ...config, options: { ...config.options, allow: { method: ['GET', 'POST', 'PUT'] } } }
      deepStrictEqual(make({ allow: { method: ['DELETE'] } }, cfg).allow.method, ['DELETE'])
      deepStrictEqual(make({}, cfg).allow.method, ['GET', 'POST', 'PUT'])
    })
  })


  // A value of another kind where an option takes a map stays the caller's,
  // for validation to refuse: the defaults fill a map, or no value at all.
  describe(lang + ' makeOptions: a value given where a map is expected', () => {
    const { makeOptions, config } = shipped(lang, BASIC + SERVERS, SECURED, ['test', 'retry'])
    const make = (options: any) =>
      construct(makeOptions, { auth: { active: false }, ...options }, config)
    const methods = make({}).allow.method

    test('is refused, not replaced by the defaults', () => {
      const testmode = { test: { active: true } }
      for (const opts of [{ allow: 123 }, { allow: 'x' }, { clean: 7 }, { clean: 'x' },
        { ...testmode, feature: 5 }, { ...testmode, feature: 'x' },
        { ...testmode, feature: { test: 5 } }]) {
        refused(() => make(opts), 'options_invalid')
      }
    })

    test('no value, null and a map take the defaults', () => {
      for (const allow of [undefined, null, {}]) {
        deepStrictEqual(make({ allow }).allow.method, methods)
      }
      strictEqual(make({ test: { active: true } }).feature.test.active, true)
      strictEqual(make({ test: { active: true }, feature: {} }).feature.test.active, true)
    })
  })
}


// A secured API with several servers, generated and loaded as a consumer would:
// as its model declares it, and with the project requiring its credential.
describe('a generated client: the credential and the named server', () => {
  let tmp = ''
  const mods: Record<string, any> = {}
  const sent: string[] = []

  async function fetch(url: string) {
    sent.push(String(url))
    return new Response('{"ok":true}', { status: 200, headers: { 'content-type': 'application/json' } })
  }

  async function generateTo(target: string, extra: string, api: string, features = ['test']): Promise<string> {
    const model = makeModel([target], undefined, extra, features, undefined, api)
    const roots = await generateLoadable(model, Path.join(tmp, String(Object.keys(mods).length)))
    return roots[target]
  }

  // The client is built with no options at all, so the request goes through
  // the default transport, global fetch, which is scripted for the call.
  async function keyless(SDK: any): Promise<{ url: string, headers: Record<string, string> }[]> {
    const seen: { url: string, headers: Record<string, string> }[] = []
    const original = globalThis.fetch
    globalThis.fetch = (async (url: any, init: any) => {
      const headers: Record<string, string> = {}
      for (const [name, value] of Object.entries(init?.headers ?? {})) {
        headers[name.toLowerCase()] = String(value)
      }
      seen.push({ url: String(url), headers })
      return new Response('{"ok":true}', { status: 200, headers: { 'content-type': 'application/json' } })
    }) as any
    try {
      const client = new SDK()
      await client.direct({ path: 'ping', method: 'GET' })
    }
    finally {
      globalThis.fetch = original
    }
    return seen
  }

  // One operation, answered with the status given, and the error it raised.
  async function answered(SDK: any, options: any, status: number, statusText: string): Promise<any> {
    const answer = async () => new Response('{}',
      { status, statusText, headers: { 'content-type': 'application/json' } })
    const client = new SDK({ ...options, system: { fetch: answer } })
    try {
      await client.Planet().list()
    }
    catch (err: any) {
      return err
    }
    throw new Error('a ' + status + ' did not fail the operation')
  }

  const SHAPES: [string, string][] = [
    ['HTTP Basic', BASIC + SERVERS],
    ['HTTP bearer', BEARER + SERVERS],
    ['an API key in a header', HEADER_KEY + SERVERS],
    ['an API key in the query', QUERY_KEY + SERVERS],
  ]

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-construct-'))
    for (const target of ['ts', 'js']) {
      mods[target] = require(await generateTo(target, BASIC + SERVERS, SECURED))
      mods[target + ':required'] = require(await generateTo(target, BASIC + SERVERS + REQUIRED, SECURED))
      mods[target + ':signing'] = require(await generateTo(target, SIGNING + SERVERS, SECURED, ['test', 'hmac']))
    }
    for (const [label, extra] of SHAPES.slice(1)) {
      mods['js:' + label] = require(await generateTo('js', extra, SECURED))
    }
    mods.oauth = require(await generateTo('js', scheme("type: 'oauth2', prefix: 'Bearer'"), SECURED))
    mods.cookie = require(await generateTo('js',
      scheme("type: 'apiKey', in: 'cookie', name: 'session'"), SECURED))
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  const shaped = (target: string, label: string) => 'HTTP Basic' === label ? mods[target] : mods[target + ':' + label]

  for (const target of ['ts', 'js']) {
    for (const [label] of SHAPES) {
      if ('ts' === target && 'HTTP Basic' !== label) continue

      test(target + ': ' + label + ', no options outside test mode: it constructs and sends no credential',
        async () => {
          const seen = await keyless(shaped(target, label).DemoSDK)
          strictEqual(seen.length, 1, 'one request')
          const url = new URL(seen[0].url)
          strictEqual(url.origin + url.pathname, 'https://eu.api.example.test/ping', seen[0].url)
          deepStrictEqual([...url.searchParams.keys()], [], 'a query parameter was sent: ' + seen[0].url)
          for (const name of ['authorization', 'x-api-key', 'cookie']) {
            strictEqual(seen[0].headers[name], undefined, name + ' was sent: ' + JSON.stringify(seen[0].headers))
          }
          ok(!Object.values(seen[0].headers).some((v) => /^(Basic|Bearer)\b/.test(v)),
            'a credential header was sent: ' + JSON.stringify(seen[0].headers))
        })
    }

    test(target + ': where the project requires it, a client with no credential is refused with the SDK\'s own error',
      () => {
        for (const options of [undefined, {}, { username: 'k1' }, { username: 'k1', password: '' }]) {
          throws(() => new mods[target + ':required'].DemoSDK(options), (err: any) => {
            strictEqual(err.code, 'auth_required')
            strictEqual(err.isDemoError, true)
            ok(err.message.includes('set auth.active to false'), err.message)
            return true
          })
        }
      })

    test(target + ': where the project requires it, the exemptions construct', () => {
      const SDK = mods[target + ':required'].DemoSDK
      new SDK({ username: 'k1', password: 's1' })
      new SDK({ auth: { active: false } })
      SDK.test()
      new SDK({ test: { active: true } })
      new SDK(stationCarried(true))
      throws(() => new SDK(stationCarried(false)), (err: any) => 'auth_required' === err.code)
    })

    // Station places the credential at the transport, after the auth step.
    test(target + ': a 401 to a client whose station is active reads bare', async () => {
      const bare = 'DemoSDK: list: request: 401: Unauthorized'
      strictEqual((await answered(mods[target].DemoSDK, stationCarried(true), 401, 'Unauthorized')).message,
        bare)
      strictEqual((await answered(mods[target].DemoSDK, stationCarried(false), 401, 'Unauthorized')).message,
        bare + ': the username and password options are not set')
    })

    // The server's answer is the error it always was; a request the auth step
    // sent with no credential names the options the client has not set.
    test(target + ': a 401 or 403 to an operation sent without a credential names the options not set', async () => {
      const shapes: [string, string | null][] = 'ts' === target ? [['HTTP Basic', 'username and password']] : [
        ['HTTP Basic', 'username and password'], ['HTTP bearer', 'token'], ['an API key in a header', 'apikey'],
        ['an API key in the query', 'apikey'], ['OAuth 2', null], ['an API key in a cookie', null]]
      const CREDS: Record<string, any> = { 'HTTP Basic': { username: 'k1', password: 's1' },
        'HTTP bearer': { token: 'k1' }, 'an API key in a header': { apikey: 'k1' },
        'an API key in the query': { apikey: 'k1' } }
      const SHAPED: Record<string, any> = { 'OAuth 2': mods.oauth, 'an API key in a cookie': mods.cookie }
      for (const [label, names] of shapes) {
        const SDK = (SHAPED[label] ?? shaped(target, label)).DemoSDK
        for (const [status, text] of [[401, 'Unauthorized'], [403, 'Forbidden']] as [number, string][]) {
          const bare = 'DemoSDK: list: request: ' + status + ': ' + text
          const keyless = await answered(SDK, {}, status, text)
          strictEqual(keyless.code, 'request_status', label)
          strictEqual(keyless.status, status, label)
          strictEqual(keyless.notFound, false, label)
          strictEqual(keyless.message, null == names ? bare :
            bare + ': the ' + names + (names.includes(' and ') ? ' options are' : ' option is') + ' not set', label)
          if (null != names && names.includes(' and ')) {
            strictEqual((await answered(SDK, { password: 's1' }, status, text)).message,
              bare + ': the username option is not set', label)
          }
          strictEqual((await answered(SDK, { auth: { active: false } }, status, text)).message,
            null == names ? bare : bare + ': auth is switched off for this client', label)
          if (null != CREDS[label]) {
            strictEqual((await answered(SDK, CREDS[label], status, text)).message, bare, label)
          }
        }
        const missing = await answered(SDK, {}, 404, 'Not Found')
        strictEqual(missing.message, 'DemoSDK: list: request: 404: Not Found', label)
        strictEqual(missing.notFound, true, label)
      }

      const required = mods[target + ':required'].DemoSDK
      strictEqual((await answered(required, { auth: { active: false } }, 401, 'Unauthorized')).message,
        'DemoSDK: list: request: 401: Unauthorized: auth is switched off for this client')
      strictEqual((await answered(required, { username: 'k1', password: 's1' }, 401, 'Unauthorized')).message,
        'DemoSDK: list: request: 401: Unauthorized')
    })

    // The auth step leaves no mark for a signature, which the hmac feature writes later.
    test(target + ': under a scheme that signs, only a client with auth switched off gets an ending', async () => {
      const SDK = mods[target + ':signing'].DemoSDK
      const bare = 'DemoSDK: list: request: 401: Unauthorized'
      const said = async (options: any) => (await answered(SDK, options, 401, 'Unauthorized')).message
      const off = { auth: { active: false } }
      strictEqual(await said(off), bare + ': auth is switched off for this client')
      strictEqual(await said({ ...off, headers: { Authorization: 'own' } }), bare)
      strictEqual(await said({ key: { id: 'k1', secret: 's1' } }), bare)
    })

    test(target + ': a request goes to the server the caller names', async () => {
      const client = new mods[target].DemoSDK({ username: 'k1', password: 's1',
        server: { name: 'sandbox_test_environment' }, system: { fetch } })
      sent.length = 0
      await client.direct({ path: 'ping', method: 'GET' })
      deepStrictEqual(sent, ['https://sandbox.example.test/ping'])

      const based = new mods[target].DemoSDK({ auth: { active: false },
        server: { name: 'production_server_2' }, base: 'http://localhost:9000', system: { fetch } })
      sent.length = 0
      await based.direct({ path: 'ping', method: 'GET' })
      deepStrictEqual(sent, ['http://localhost:9000/ping'])

      strictEqual(new mods[target].DemoSDK({ auth: { active: false },
        server: { variable: { region: 'us' } } }).options().base, 'https://us.api.example.test')
      strictEqual(new mods[target].DemoSDK({ auth: { active: false }, server: { name: '2' } }).options().base,
        'https://z1.edge.example.test')
    })

    test(target + ': an active feature the SDK does not generate fails at construction', () => {
      for (const feature of [{ secrets: { active: true } }, [{ name: 'nosuch', active: true }]]) {
        throws(() => new mods[target].DemoSDK({ username: 'k1', password: 's1', feature }), (err: any) => {
          strictEqual(err.code, 'feature_unknown')
          strictEqual(err.isDemoError, true)
          ok(err.message.includes('the SDK generates test'), err.message)
          return true
        })
      }
      new mods[target].DemoSDK({ username: 'k1', password: 's1', feature: { secrets: { active: false } } })
    })

    test(target + ': an unknown server name fails at construction, listing the names', () => {
      throws(() => new mods[target].DemoSDK({ auth: { active: false }, server: { name: 'production' } }),
        (err: any) => {
        strictEqual(err.code, 'server_unknown')
        strictEqual(err.isDemoError, true)
        ok(err.message.includes('production_server, sandbox_test_environment, 2, ' +
          'production_server_3, production_server_2'), err.message)
        return true
      })
    })
  }

  test('js: an OAuth or cookie API constructs with no credential, as before', () => {
    new mods.oauth.DemoSDK({})
    new mods.cookie.DemoSDK({})
  })
})


// Each name the documents print for a feature's option, given to a client with
// the default beside it, or a value of the type.
describe('a generated client takes each feature option its documents name', () => {

  const FEATURES = Fs.readdirSync(Path.join(TM, '..', 'model', 'feature'))
    .filter((file) => file.endsWith('.aontu') && !file.includes('-index'))
    .map((file) => file.replace(/\.aontu$/, '')).filter((name) => 'base' !== name).sort()

  // An option renamed, one set outside the feature's entry, one retired, one
  // another target alone takes, and a feature's switch.
  const MOVED = `main: kit: option: {
  'feature.retry.count': { path: 'feature.retry.attempts', was: ['feature.retry.retries', 'feature.retry.count'] }
  'feature.retry.delay.min': { path: 'backoff.min', was: ['feature.retry.minDelay', 'feature.retry.delay.min'] }
  'feature.retry.delay.max': active: false
  'feature.retry.jitter': target: ['ts']
  'feature.audit.active': { path: 'turn.audit' }
}
`
  const DOCS = ['README.md', 'REFERENCE.md']
  const OF_TYPE: Record<string, any> = {
    any: 'x', boolean: true, function: () => null, list: [], map: {}, number: 1, string: 'x',
  }

  let tmp = ''
  const made: Record<string, { SDK: any, docs: Record<string, string> }> = {}

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-optname-'))
    for (const [name, extra] of [['shipped', ''], ['moved', MOVED]]) {
      const model = makeModel(['js'], undefined, extra, FEATURES)
      const root = (await generateLoadable(model, Path.join(tmp, name))).js
      made[name] = { SDK: require(root).DemoSDK, docs: Object.fromEntries(DOCS
        .map((file) => [file, Fs.readFileSync(Path.join(root, file), 'utf8')])) }
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  function valueOf(cell: string): any {
    const text = cell.replace(/\\\|/g, '|')
    const code = /^(`+) ?(.*?) ?\1$/.exec(text)?.[2]
    if (undefined !== code) {
      return new Function('return (' + code + ')')()
    }
    const kind = text.split(' | ')[0]
    ok(kind in OF_TYPE, 'a type the test has no value of: ' + cell)
    return OF_TYPE[kind]
  }

  const nest = (path: string, value: any): any =>
    path.split('.').reduceRight((at: any, key: string) => ({ [key]: at }), value)

  // What the client refuses of the names both documents print.
  function refusals(name: string, outside: string[] = []): string[] {
    const { SDK, docs } = made[name]
    const found = new Set<string>()
    for (const row of DOCS.flatMap((file) => featureOptionRows(docs[file], FEATURES))) {
      const path = outside.includes(row.name) ? row.name : 'feature.' + row.feature + '.' + row.name
      try {
        new SDK(nest(path, valueOf(row.cell)))
      }
      catch (err: any) {
        found.add(path + ': ' + err.message)
      }
    }
    return [...found].sort()
  }

  test('as the generator ships them', () => {
    const { SDK, docs } = made.shipped
    for (const file of DOCS) {
      deepStrictEqual([...new Set(featureOptionRows(docs[file], FEATURES).map((row) => row.feature))].sort(),
        FEATURES, file)
    }
    deepStrictEqual(refusals('shipped'), [])
    throws(() => new SDK({ feature: { retry: { unlisted: 1 } } }), /unlisted/)
  })

  test('as a project moves them', () => {
    const { SDK, docs } = made.moved
    for (const file of DOCS) {
      deepStrictEqual(featureOptionRows(docs[file], ['retry']).map((row) => row.name),
        ['active', 'attempts', 'backoff.min', 'factor', 'max', 'statuses', 'sleep'], file)
      ok(docs[file].includes(
        'Set `backoff.min` at the top of the client options, not in the `retry` entry.'), file)
    }
    deepStrictEqual(refusals('moved', ['backoff.min', 'turn.audit']), [])
    throws(() => new SDK({ feature: { retry: { backoff: { min: 1 } } } }), /backoff/)
  })

  test('and has each feature on that the example of its REFERENCE switches on', () => {
    for (const [name, { SDK, docs }] of Object.entries(made)) {
      const code = /\nFeatures are activated [^\n]*\n\n```js\n([^]*?)\n```\n/.exec(docs['REFERENCE.md'])?.[1]
      ok(null != code, name)
      const names = (client: any) => client._features.map((f: any) => f.name).sort()
      deepStrictEqual(names(new Function('DemoSDK', code + '\nreturn client')(SDK)), FEATURES, name)
      deepStrictEqual(names(new SDK()), [], name)
    }
  })
})
