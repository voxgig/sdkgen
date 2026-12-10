import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { configDefinition, fact } from '../dist/sdkgen'
import { optionSpec } from '../dist/helpers/optspec'

import { API_MODEL, generateLoadable, makeModel } from './generateharness'
import { CLEAN_DEFAULTS, sandboxLoad, struct, schema } from './featureharness'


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

// The one line a project writes to refuse a client without its credential.
const REQUIRED = 'main: kit: config: auth: required: true\n'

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
    ['HTTP Basic', SECURED, BASIC, ['apikey', 'secret']],
    ['HTTP bearer', SECURED, BEARER, ['apikey']],
    ['Swagger basic, whose secret no PrepareAuth composes', SECURED,
      scheme("type: 'basic', prefix: 'Basic'"), ['apikey']],
    ['an API key in a header', SECURED, HEADER_KEY, ['apikey']],
    ['an API key in the query', SECURED, QUERY_KEY, ['apikey']],
    ['an API key in a cookie', SECURED, scheme("type: 'apiKey', in: 'cookie', name: 'session'"), []],
    ['OAuth 2', SECURED, scheme("type: 'oauth2', prefix: 'Bearer'"), []],
    ['OpenID Connect', SECURED, scheme("type: 'openIdConnect', prefix: 'Bearer'"), []],
    ['no security', API_MODEL, '', []],
    ['auth unstated, with no scheme', UNSTATED, '', []],
    ['a project that declares auth', API_MODEL, "main: kit: config: auth: { active: true, prefix: 'Bearer' }\n",
      ['apikey']],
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
      scheme: '',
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


// makeOptions as each reference target ships it, over a hand-built config.
function shipped(lang: 'ts' | 'js'): any {
  const dir = Path.join(TM, lang, 'src', 'utility')
  const ext = 'ts' === lang ? '.ts' : '.js'
  const OPTSPEC = optionSpec(makeModel(['ts'], undefined, '', ['test']))
  const media = sandboxLoad(Path.join(dir, 'MediaUtility' + ext), {})
  const clean = sandboxLoad(Path.join(dir, 'CleanUtility' + ext), {
    '../types': {}, '../Schema': schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } }), './MediaUtility': media,
  })
  return sandboxLoad(Path.join(dir, 'MakeOptionsUtility' + ext), {
    '../types': {}, '../Schema': schema({ OPTSPEC }), './CleanUtility': clean,
  }).makeOptions
}


const CONFIG = {
  main: { name: 'Demo' },
  feature: { secrets: {}, test: {} },
  options: { base: 'https://{region}.api.example.test', server: { region: 'eu' }, auth: { prefix: 'Basic', basic: true } },
  servers: [
    { name: 'production', url: 'https://{region}.api.example.test', variables: { region: 'eu' } },
    { name: 'sandbox', url: 'https://sandbox.example.test' },
    { name: 'edge', url: 'https://{zone}.edge.example.test', variables: { zone: '' } },
  ],
  credential: ['apikey', 'secret'],
}

const ctxerror = (code: string, msg: string) => Object.assign(new Error(msg), { code })

function construct(makeOptions: any, options: any, config: any = CONFIG): any {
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


for (const lang of ['ts', 'js'] as const) {
  // A hand-built config that lists the credential, as a project requiring it generates.
  describe(lang + ' makeOptions: a config that lists a credential refuses a client without it', () => {
    const makeOptions = shipped(lang)

    test('no credential at all is refused, naming both options and the opt-out', () => {
      refused(() => construct(makeOptions, {}), 'auth_required', 'apikey', 'secret', 'auth: null',
        'only endpoints needing no credential')
    })

    test('HTTP Basic with an empty secret is refused, naming the secret', () => {
      for (const secret of [undefined, '']) {
        refused(() => construct(makeOptions, { apikey: 'k1', secret }), 'auth_required', 'secret option')
      }
      refused(() => construct(makeOptions, { secret: 's1' }), 'auth_required', 'apikey option')
    })

    test('both given, it constructs', () => {
      const opts = construct(makeOptions, { apikey: 'k1', secret: 's1' })
      strictEqual(opts.apikey, 'k1')
    })

    test('auth null, the test option, the test feature and the secrets feature exempt it', () => {
      strictEqual(construct(makeOptions, { auth: null }).auth, null)
      construct(makeOptions, { test: { active: true } })
      construct(makeOptions, { feature: { test: { active: true } } })
      construct(makeOptions, { feature: { secrets: { active: true } } })
      refused(() => construct(makeOptions, { feature: { secrets: { active: false } } }), 'auth_required')
    })

    test('a config that lists no credential constructs', () => {
      for (const credential of [[], undefined]) {
        construct(makeOptions, {}, { ...CONFIG, credential })
      }
    })

    test('the refusal is cleaned like any error', () => {
      refused(() => construct(makeOptions, { apikey: 'k1', clean: { values: 'credential' } }),
        'auth_required', 'requires a [redacted]')
    })
  })


  describe(lang + ' makeOptions: only a feature the SDK generates can be switched on', () => {
    const makeOptions = shipped(lang)
    const make = (options: any, config: any = CONFIG) =>
      construct(makeOptions, { auth: null, ...options }, config)

    test('an unknown active feature is refused, naming it and the features generated', () => {
      refused(() => make({ feature: { nosuch: { active: true } } }), 'feature_unknown',
        "no feature is named 'nosuch'", 'the SDK generates secrets, test')
      refused(() => make({ feature: [{ name: 'nosuch', active: true }] }), 'feature_unknown', "'nosuch'")
      refused(() => make({ feature: { nosuch: { active: true } } }, { ...CONFIG, feature: undefined }),
        'feature_unknown', 'the SDK generates none')
    })

    test('the secrets exemption on an SDK without secrets is refused, not a crash', () => {
      refused(() => construct(makeOptions, { feature: { secrets: { active: true } } },
        { ...CONFIG, feature: { test: {} } }), 'feature_unknown', "'secrets'", 'the SDK generates test')
    })

    test('an unknown feature that is not active constructs', () => {
      make({ feature: { nosuch: { active: false } } })
      make({ feature: { nosuch: {} } })
    })

    test('a name an extend instance carries constructs', () => {
      make({ feature: { nosuch: { active: true } }, extend: [{ name: 'nosuch' }] })
    })

    test('the refusal is cleaned like any error', () => {
      refused(() => make({ clean: { values: 'nosuch' }, feature: { nosuch: { active: true } } }),
        'feature_unknown', "no feature is named '[redacted]'")
    })
  })


  describe(lang + ' makeOptions: a server named by the caller', () => {
    const makeOptions = shipped(lang)
    const make = (options: any) => construct(makeOptions, { auth: null, ...options })

    test('a name gives that server\'s URL, and the option keeps the name', () => {
      const opts = make({ server: 'sandbox' })
      strictEqual(opts.base, 'https://sandbox.example.test')
      strictEqual(opts.server, 'sandbox')
    })

    test('a named server\'s own variables fill its URL', () => {
      strictEqual(make({ server: 'production' }).base, 'https://eu.api.example.test')
      strictEqual(make({ server: 'edge', test: { active: true } }).base, 'https://test-zone.edge.example.test')
      refused(() => make({ server: 'edge' }), undefined as any, "server variable 'zone'")
    })

    test('a literal base wins over a named server', () => {
      strictEqual(make({ server: 'sandbox', base: 'http://localhost:9000' }).base, 'http://localhost:9000')
    })

    test('the map form is unchanged', () => {
      strictEqual(make({}).base, 'https://eu.api.example.test')
      strictEqual(make({ server: { region: 'us' } }).base, 'https://us.api.example.test')
      deepStrictEqual(make({ server: { region: 'us' } }).server, { region: 'us' })
    })

    test('an unknown name fails, listing the names, in test mode too', () => {
      for (const extra of [{}, { test: { active: true } }]) {
        refused(() => make({ server: 'prod', ...extra }), 'server_unknown',
          "'prod'", 'production, sandbox, edge')
      }
      refused(() => construct(makeOptions, { auth: null, server: 'x' }, { ...CONFIG, servers: undefined }),
        'server_unknown', 'declares none')
    })

    test('a value that is neither a name nor a map is refused', () => {
      throws(() => make({ server: 5 }), /server/)
    })
  })


  describe(lang + ' makeOptions: the scheme the caller names', () => {
    const makeOptions = shipped(lang)
    const header = (prefix: string, name: string) => ({ prefix, in: 'header', name })
    const config = {
      ...CONFIG,
      schemes: [
        { name: 'basicAuth', kind: 'basic', credential: ['apikey', 'secret'],
          auth: { ...header('Basic', 'Authorization'), basic: true } },
        { name: 'keyA', kind: 'key', credential: ['apikey'], auth: header('Bearer', 'Authorization') },
        { name: 'keyB', kind: 'key', credential: ['apikey'], auth: header('Token', 'X-Key') },
      ],
    }
    const make = (scheme: string) =>
      construct(makeOptions, { apikey: 'k1', secret: 's1', auth: { scheme } }, config)

    test('a declared name chooses that scheme', () => {
      strictEqual(make('keyB').auth.scheme, 'keyB')
    })

    test('a kind exactly one scheme has chooses that scheme', () => {
      strictEqual(make('basic').auth.scheme, 'basicAuth')
    })

    test('a kind several schemes share is refused, naming them', () => {
      refused(() => make('key'), 'scheme_ambiguous', "'key'", 'keyA, keyB')
    })

    test('a name the API does not declare is refused, listing the names', () => {
      refused(() => make('hmac'), 'scheme_unknown', "'hmac'", 'basicAuth, keyA, keyB')
    })
  })


  describe(lang + ' makeOptions: a signing scheme needs the hmac feature', () => {
    const makeOptions = shipped(lang)
    const schemes = [{ name: 'sig', kind: 'hmac', credential: ['apikey', 'secret'],
      auth: { prefix: '', in: 'header', name: 'Authorization' } }]
    const make = (feature: any) => construct(makeOptions,
      { apikey: 'k1', secret: 's1', auth: { scheme: 'sig' } }, { ...CONFIG, schemes, feature })

    test('with the feature generated and off, the refusal says to switch it on', () => {
      refused(() => make({ hmac: {} }), 'hmac_inactive', "'sig'", 'is not active', 'feature.hmac.active')
    })

    test('with the feature not generated, the refusal says the SDK lacks it', () => {
      refused(() => make({}), 'hmac_inactive', "'sig'", 'is not in this SDK')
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

  async function generateTo(target: string, extra: string, api: string): Promise<string> {
    const model = makeModel([target], undefined, extra, ['test'], undefined, api)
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
        for (const options of [undefined, {}, { apikey: 'k1' }, { apikey: 'k1', secret: '' }]) {
          throws(() => new mods[target + ':required'].DemoSDK(options), (err: any) => {
            strictEqual(err.code, 'auth_required')
            strictEqual(err.isDemoError, true)
            ok(err.message.includes('auth: null'), err.message)
            return true
          })
        }
      })

    test(target + ': where the project requires it, the exemptions construct', () => {
      const SDK = mods[target + ':required'].DemoSDK
      new SDK({ apikey: 'k1', secret: 's1' })
      new SDK({ auth: null })
      SDK.test()
      new SDK({ test: { active: true } })
    })

    // The server's answer is the error it always was; a request the auth step
    // sent with no credential names the options the client has not set.
    test(target + ': a 401 or 403 to an operation sent without a credential names the options not set', async () => {
      const shapes: [string, string | null][] = 'ts' === target ? [['HTTP Basic', 'apikey and secret']] : [
        ['HTTP Basic', 'apikey and secret'], ['HTTP bearer', 'apikey'], ['an API key in a header', 'apikey'],
        ['an API key in the query', 'apikey'], ['OAuth 2', null], ['an API key in a cookie', null]]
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
            strictEqual((await answered(SDK, { secret: 's1' }, status, text)).message,
              bare + ': the apikey option is not set', label)
          }
          strictEqual((await answered(SDK, { auth: null }, status, text)).message, null == names ? bare :
            bare + ': auth is switched off for this client', label)
          strictEqual((await answered(SDK, { apikey: 'k1', secret: 's1' }, status, text)).message, bare, label)
        }
        const missing = await answered(SDK, {}, 404, 'Not Found')
        strictEqual(missing.message, 'DemoSDK: list: request: 404: Not Found', label)
        strictEqual(missing.notFound, true, label)
      }

      const required = mods[target + ':required'].DemoSDK
      strictEqual((await answered(required, { auth: null }, 401, 'Unauthorized')).message,
        'DemoSDK: list: request: 401: Unauthorized: auth is switched off for this client')
      strictEqual((await answered(required, { apikey: 'k1', secret: 's1' }, 401, 'Unauthorized')).message,
        'DemoSDK: list: request: 401: Unauthorized')
    })

    test(target + ': a request goes to the server the caller names', async () => {
      const client = new mods[target].DemoSDK({ apikey: 'k1', secret: 's1', server: 'sandbox_test_environment',
        system: { fetch } })
      sent.length = 0
      await client.direct({ path: 'ping', method: 'GET' })
      deepStrictEqual(sent, ['https://sandbox.example.test/ping'])

      const based = new mods[target].DemoSDK({ auth: null, server: 'production_server_2',
        base: 'http://localhost:9000', system: { fetch } })
      sent.length = 0
      await based.direct({ path: 'ping', method: 'GET' })
      deepStrictEqual(sent, ['http://localhost:9000/ping'])

      strictEqual(new mods[target].DemoSDK({ auth: null, server: { region: 'us' } }).options().base,
        'https://us.api.example.test')
      strictEqual(new mods[target].DemoSDK({ auth: null, server: '2' }).options().base,
        'https://z1.edge.example.test')
    })

    test(target + ': an active feature the SDK does not generate fails at construction', () => {
      for (const feature of [{ secrets: { active: true } }, [{ name: 'nosuch', active: true }]]) {
        throws(() => new mods[target].DemoSDK({ apikey: 'k1', secret: 's1', feature }), (err: any) => {
          strictEqual(err.code, 'feature_unknown')
          strictEqual(err.isDemoError, true)
          ok(err.message.includes('the SDK generates test'), err.message)
          return true
        })
      }
      new mods[target].DemoSDK({ apikey: 'k1', secret: 's1', feature: { secrets: { active: false } } })
    })

    test(target + ': an unknown server name fails at construction, listing the names', () => {
      throws(() => new mods[target].DemoSDK({ auth: null, server: 'production' }), (err: any) => {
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
