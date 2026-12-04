import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'

import { memfs } from 'memfs'

import { SdkGen, configDefinition, fact } from '../dist/sdkgen'
import { optionSpec } from '../dist/helpers/optspec'

import { API_MODEL, STAGE, SCAFFOLD, makeLog, layeredFs, makeModel, makeRoot } from './generateharness'
import { CLEAN_DEFAULTS, sandboxLoad, struct } from './featureharness'


const KIT = 'kit'
const PKG = Path.resolve(__dirname, '..')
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


describe('construction facts: the credential a static scheme needs', () => {

  const CASES: [string, string, string, string[]][] = [
    ['HTTP Basic', SECURED, BASIC, ['apikey', 'secret']],
    ['HTTP bearer', SECURED, scheme("type: 'http', prefix: 'Bearer'"), ['apikey']],
    ['Swagger basic, whose secret no PrepareAuth composes', SECURED,
      scheme("type: 'basic', prefix: 'Basic'"), ['apikey']],
    ['an API key in a header', SECURED, scheme("type: 'apiKey', in: 'header', name: 'X-Api-Key'"), ['apikey']],
    ['an API key in the query', SECURED, scheme("type: 'apiKey', in: 'query', name: 'api_key'"), ['apikey']],
    ['an API key in a cookie', SECURED, scheme("type: 'apiKey', in: 'cookie', name: 'session'"), []],
    ['OAuth 2', SECURED, scheme("type: 'oauth2', prefix: 'Bearer'"), []],
    ['OpenID Connect', SECURED, scheme("type: 'openIdConnect', prefix: 'Bearer'"), []],
    ['no security', API_MODEL, '', []],
    ['auth unstated, with no scheme', UNSTATED, '', []],
    ['a project that declares auth', API_MODEL, "main: kit: config: auth: { active: true, prefix: 'Bearer' }\n",
      ['apikey']],
    ['a project that switches the scheme off', SECURED, BASIC + 'main: kit: config: auth: active: false\n', []],
  ]

  for (const [label, api, extra, credential] of CASES) {
    test(label, () => {
      const model = makeModel(['ts'], undefined, extra, ['test'], undefined, api)
      deepStrictEqual(fact(model.main[KIT], 'auth').credential, credential)
      deepStrictEqual(defOf(model).credential,
        0 === credential.length ? undefined : credential)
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
    '../types': {}, '../Schema': { OPTSPEC: { clean: CLEAN_DEFAULTS } }, './MediaUtility': media,
  })
  return sandboxLoad(Path.join(dir, 'MakeOptionsUtility' + ext), {
    '../types': {}, '../Schema': { OPTSPEC }, './CleanUtility': clean,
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
  describe(lang + ' makeOptions: a secured API refuses a client with no credential', () => {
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

    test('an API whose scheme needs nothing at construction constructs', () => {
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


// A secured API with several servers, generated and loaded as a consumer would.
describe('a generated client: the refusal and the named server', () => {
  let tmp = ''
  const mods: Record<string, any> = {}
  const sent: string[] = []

  async function fetch(url: string) {
    sent.push(String(url))
    return new Response('{"ok":true}', { status: 200, headers: { 'content-type': 'application/json' } })
  }

  async function generateTo(target: string, extra: string, api: string): Promise<string> {
    const model = makeModel([target], undefined, extra, ['test'], undefined, api)
    const { fs, vol } = memfs({})
    const generator = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
    const cwd = process.cwd()
    try {
      process.chdir(SCAFFOLD)
      await generator.generate({ model, root: makeRoot() })
    }
    finally { process.chdir(cwd) }
    const root = Path.join(tmp, target + '-' + Object.keys(mods).length)
    for (const [file, content] of Object.entries(vol.toJSON())) {
      const rel = Path.relative(STAGE, file).split(Path.sep).join('/')
      if (!rel.startsWith(target + '/') || null == content) continue
      const dest = Path.join(root, rel.slice(target.length + 1))
      Fs.mkdirSync(Path.dirname(dest), { recursive: true })
      Fs.writeFileSync(dest, content)
    }
    Fs.symlinkSync(Path.join(PKG, 'node_modules'), Path.join(root, 'node_modules'), 'dir')
    if ('ts' === target) {
      const compiled = spawnSync(process.execPath,
        [Path.join(PKG, 'node_modules/typescript/bin/tsc'), '--build', 'src'],
        { cwd: root, encoding: 'utf8', timeout: 120000 })
      strictEqual(compiled.status, 0, compiled.stdout + compiled.stderr)
    }
    return root
  }

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-construct-'))
    for (const target of ['ts', 'js']) {
      mods[target] = require(await generateTo(target, BASIC + SERVERS, SECURED))
    }
    mods.oauth = require(await generateTo('js', scheme("type: 'oauth2', prefix: 'Bearer'"), SECURED))
    mods.cookie = require(await generateTo('js',
      scheme("type: 'apiKey', in: 'cookie', name: 'session'"), SECURED))
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const target of ['ts', 'js']) {
    test(target + ': a client with no credential is refused with the SDK\'s own error', () => {
      for (const options of [{}, { apikey: 'k1' }, { apikey: 'k1', secret: '' }]) {
        throws(() => new mods[target].DemoSDK(options), (err: any) => {
          strictEqual(err.code, 'auth_required')
          strictEqual(err.isDemoError, true)
          ok(err.message.includes('auth: null'), err.message)
          return true
        })
      }
    })

    test(target + ': the exemptions construct', () => {
      new mods[target].DemoSDK({ apikey: 'k1', secret: 's1' })
      new mods[target].DemoSDK({ auth: null })
      mods[target].DemoSDK.test()
      new mods[target].DemoSDK({ test: { active: true } })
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
