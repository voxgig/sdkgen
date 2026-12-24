
import { test, describe } from 'node:test'
import Fs from 'node:fs'
import Path from 'node:path'
import Os from 'node:os'
import { strictEqual, deepStrictEqual, ok, match } from 'node:assert'

import { Jostraca, Project, Folder, File } from 'jostraca'
import { memfs } from 'memfs'
import { Aontu } from 'aontu'

import { ReadmeExplanation, ReadmeErrors, applyFacts } from '../dist/sdkgen.js'
import { ReadmeStation } from '../dist/cmp/ReadmeStation.js'
import { PIPELINE_STAGES, pipelineLength } from '../dist/cmp/FeatureHook'
import { generateDocs, TARGETS, SDK_TARGETS } from './textguard'
import { bindBundled } from './generateharness'


// A logger stub keeps the optional-component warning out of the test
// output (the per-language ReadmeExplanation_<lang> file
// does not exist under the in-memory folder, which is expected).
const noop = () => {}
const log: any = {
  info: noop, debug: noop, warn: noop, error: noop, trace: noop, fatal: noop,
  child() { return log },
}

// The shipped option records: the auth facts name each credential by its record.
let _option: any
function shippedOptions(): any {
  if (null == _option) {
    const path = Path.resolve(__dirname, '..', 'model', 'sdkgen.aontu')
    const errs: any[] = []
    const base: any = new Aontu().generate(Fs.readFileSync(path, 'utf8'), { path, errs })
    strictEqual(errs.length, 0, 'model errors: ' + errs.map((e: any) => e.msg).join(' | '))
    _option = base.main.kit.option
  }
  return JSON.parse(JSON.stringify(_option))
}

const HMAC = {
  header: 'authorization', value: 'Hmac id="{id}", response="{signature}"', sign: '{method} {path}',
  digest: 'sha256', key: 'utf8', output: 'hex', body: { digest: 'sha256', output: 'hex' },
  nonce: { bytes: 32, output: 'hex' }, time: 'unix', path: 'path',
}

function makeModel(config?: any, features: any = {}, info?: any) {
  return applyFacts({
    name: 'demo',
    const: { name: 'demo', Name: 'Demo' },
    main: { kit: {
      option: shippedOptions(),
      ...(null == config ? {} : { config }),
      ...(null == info ? {} : { info }),
      entity: {
        moon: {
          active: true, name: 'moon', fields: { id: { n: 'id' } },
          op: { load: { active: true, points: [{ g: { params: [{ n: 'id', t: '$INTEGER' }] } }] } },
        },
      },
      feature: {
        test: { active: true, name: 'test', title: 'Test mode (offline)', config: { options: { active: false } } },
        log: { active: true, name: 'log', title: 'Structured logging', config: { options: { active: true } } },
        retry: { active: false, name: 'retry', title: 'Retry', config: { options: { active: false } } },
        ...features,
      },
    } },
  })
}

async function render(comp: any, langName: string, model: any = makeModel()): Promise<string> {
  const { fs, vol } = memfs({})
  const jostraca = Jostraca()

  await jostraca.generate(
    { fs: () => fs, folder: '/x', model, log },
    () => {
      Project({ folder: 'p' }, () => {
        Folder({ name: 'd' }, () => {
          File({ name: 'out.md' }, () => {
            comp({ target: { name: langName } })
          })
        })
      })
    },
  )

  const json: any = vol.toJSON()
  const key = Object.keys(json).find((k) => k.endsWith('out.md'))!
  return json[key]
}

const renderExplanation = (langName: string) => render(ReadmeExplanation, langName)
const renderErrors = (langName: string) => render(ReadmeErrors, langName)

// The bundled languages outside EXAMPLE_LANGS, with their fence tags.
const FENCE: Record<string, string> = {
  c: 'c', clojure: 'clojure', cpp: 'cpp', csharp: 'csharp', elixir: 'elixir', java: 'java',
  kotlin: 'kotlin', ocaml: 'ocaml', perl: 'perl', rust: 'rust', scala: 'scala', swift: 'swift',
  zig: 'zig',
}

function fences(text: string): string[] {
  const tags = [...text.matchAll(/^```(\S*)$/gm)].map((m) => m[1]).filter((t) => '' !== t)
  return [...new Set(tags)]
}


describe('ReadmeExplanation', () => {

  test('renders the shared scaffolding for every language', async () => {
    for (const lang of ['py', 'php', 'rb', 'lua', 'go', 'ts', 'js', 'java']) {
      const out = await renderExplanation(lang)
      ok(out.includes('## Advanced'), `${lang}: advanced heading`)
      ok(!out.includes('## Explanation'), `${lang}: no explanation heading`)
      ok(out.includes('### The operation pipeline'), `${lang}: pipeline heading`)
      ok(
        out.includes('PrePoint → PreSpec → PreRequest → PreResponse → PreResult → PreDone'),
        `${lang}: pipeline diagram`,
      )
      ok(out.includes('### Features and hooks'), `${lang}: features heading`)
      ok(out.includes('### Entity state'), `${lang}: entity state heading`)
      ok(out.includes('### Direct vs entity access'), `${lang}: direct heading`)
      // Error-handling detail now lives in its own section; the pipeline
      // only cross-links to it.
      ok(out.includes('[Error handling](#error-handling)'), `${lang}: error cross-ref`)
    }
  })

  test('lists active features (sorted) and omits inactive ones', async () => {
    const out = await renderExplanation('ts')
    // Sorted by key: log before test. 'retry' is inactive → excluded.
    match(out, /- \*\*LogFeature\*\*: Structured logging\n- \*\*TestFeature\*\*: Test mode \(offline\)/)
    ok(!out.includes('RetryFeature'), 'inactive feature excluded')
  })

  test('python variant', async () => {
    const out = await renderExplanation('py')
    ok(out.includes('```python'))
    ok(out.includes('A feature is a Python class'))
    ok(out.includes('moon.data_get()'))
  })

  test('php variant', async () => {
    const out = await renderExplanation('php')
    ok(out.includes('```php'))
    ok(out.includes('A feature is a PHP class'))
    ok(out.includes('$moon->data_get()')) // snake_case matches generated PHP
  })

  test('ruby variant (no-paren accessors)', async () => {
    const out = await renderExplanation('rb')
    ok(out.includes('```ruby'))
    ok(out.includes('A feature is a Ruby class'))
    ok(out.includes('# moon.data_get now returns')) // no-paren accessor
    ok(out.includes('Call `make` to create')) // no parens
  })

  test('lua variant', async () => {
    const out = await renderExplanation('lua')
    ok(out.includes('```lua'))
    ok(out.includes('A feature is a Lua table'))
    ok(out.includes('client:Moon()')) // capitalised entity accessor
  })

  test('go variant', async () => {
    const out = await renderExplanation('go')
    ok(out.includes('```go'))
    ok(out.includes('map[string]any'))
    ok(out.includes('`Feature` interface'))
    ok(out.includes('moon.Data()'))
    ok(out.includes('`Direct()` gives full control'))
  })

  test('ts and js share one row in their own fences; an unknown origin writes no code', async () => {
    const ts = await renderExplanation('ts')
    ok(ts.includes('```ts'))
    ok(ts.includes('moon.data()'))
    ok(ts.includes('A feature is an object with a'))
    ok(ts.includes('The `direct` method gives full control'))

    strictEqual(await renderExplanation('js'), ts.replace(/```ts\n/g, '```js\n'))
    const cobol = await renderExplanation('cobol')
    deepStrictEqual(fences(cobol), [], 'an unknown origin borrows no code')
    ok(!cobol.includes('### Entity state'), 'an unknown origin has no entity objects to describe')
    ok(cobol.includes('The `direct` method gives full control'))
  })

  // lean has no entity object: its ops are free functions over the client.
  test('a lean origin says nothing of entity state', async () => {
    const lean = await renderExplanation('lean')
    ok(!lean.includes('Entity instances are stateful'))
    deepStrictEqual(fences(lean), [])
  })

  // A package's target supplies ReadmeErrors_<t>; it replaces the bundled row.
  test('a target with its own ReadmeErrors component writes the section itself', async () => {
    const folder = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-errors-'))
    try {
      const dir = Path.join(folder, '.sdk', 'dist', 'cmp', 'zz')
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, 'ReadmeErrors_zz.js'),
        'const { Content } = require(' + JSON.stringify(require.resolve('jostraca')) + ')\n' +
        'module.exports = { ReadmeErrors: (p) => Content("```zz\\n" + ' +
        'p.entity.name + " " + p.op + " " + p.route.path + "\\n```\\n") }\n')
      const { fs, vol } = memfs({})
      await Jostraca().generate({ fs: () => fs, folder, model: makeModel(), log }, () => {
        Project({ folder: 'p' }, () => File({ name: 'out.md' }, () => ReadmeErrors({ target: { name: 'zz' } })))
      })
      const json: any = vol.toJSON()
      const out = json[Object.keys(json).find((k) => k.endsWith('out.md'))!]
      ok(out.includes('## Error handling'), out)
      deepStrictEqual(fences(out), ['zz'], out)
      ok(/^moon load \S+$/m.test(out), out)
    }
    finally {
      Fs.rmSync(folder, { recursive: true, force: true })
    }
  })

  test('every bundled language writes its own row, in its own fence', async () => {
    for (const [lang, own] of Object.entries(FENCE)) {
      const out = await renderExplanation(lang)
      deepStrictEqual(fences(out), [own], lang + ': fences')
      ok(out.includes('Entity instances are stateful'), lang + ': entity state')
      ok(!out.includes('A feature is an object with a'), lang + ': the ts feature prose')
    }
  })
})


describe('ReadmeErrors', () => {

  test('renders an Error handling section for every language', async () => {
    for (const lang of ['py', 'php', 'rb', 'lua', 'go', 'ts', 'js', 'java']) {
      const out = await renderErrors(lang)
      ok(out.includes('## Error handling'), `${lang}: error handling heading`)
      // The example uses the real model entity, never a phantom one.
      ok(/[Mm]oon/.test(out), `${lang}: references the example entity`)
    }
  })

  test('throwing languages show try/catch on the entity op', async () => {
    ok((await renderErrors('ts')).includes('} catch (err) {'))
    ok((await renderErrors('py')).includes('except Exception as err:'))
    ok((await renderErrors('php')).includes('} catch (\\Throwable $err) {'))
    ok((await renderErrors('rb')).includes('rescue => err'))
  })

  test('value-return languages check err instead of throwing', async () => {
    const go = await renderErrors('go')
    ok(go.includes('(value, error)'))
    ok(go.includes('if err != nil {'))
    ok(go.includes('client.Moon(nil).Load'))

    const lua = await renderErrors('lua')
    ok(lua.includes('(value, err)'))
    ok(lua.includes('if err then error(err) end'))
    ok(lua.includes('client:Moon():load'))
  })

  test('direct() convention is documented per language', async () => {
    // direct() returns the result envelope in every language: branch on `ok`,
    // read `err` on failure (never index a failure-only key on the success
    // shape).
    ok((await renderErrors('ts')).includes('if (!result.ok) {'))
    ok(!(await renderErrors('ts')).includes('instanceof Error'))
    ok((await renderErrors('py')).includes('if not result["ok"]'))
    ok((await renderErrors('py')).includes('result.get("err")'))
    strictEqual(await renderErrors('js'), (await renderErrors('ts')).replace(/```ts\n/g, '```js\n'))
    const cobol = await renderErrors('cobol')
    ok(cobol.includes('## Error handling'))
    deepStrictEqual(fences(cobol), [], 'an unknown origin borrows no code')
  })

  test('a 401 or 403 to a request without a credential names the options not set', async () => {
    const said = (out: string) => out.match(/Unauthorized: the [a-z ]+ not set/)?.[0]
    const key = { auth: { active: true, prefix: '', in: 'header', name: 'X-Api-Key' } }
    const basic = { auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'X-Api-Key' } }
    for (const lang of ['ts', 'go', 'c']) {
      strictEqual(said(await render(ReadmeErrors, lang, makeModel(key))),
        'Unauthorized: the apikey option is not set', lang)
      strictEqual(said(await render(ReadmeErrors, lang, makeModel(basic))),
        'Unauthorized: the username and password options are not set', lang + ': Basic')
      const none = await render(ReadmeErrors, lang, makeModel({ auth: { active: false } }))
      ok(!/not set|switched off/.test(none), lang + ': no scheme, no option to name')
    }
  })

  // The hmac feature writes the signature after the auth step, so a signed
  // request is never marked.
  test('a signed request gets no ending, and only auth switched off gets one where the primary signs', async () => {
    const hmac = HMAC
    const key = { scheme: 'apiKey', type: 'apiKey', in: 'header', name: 'X-Api-Key' }
    const signs = makeModel({ auth: { active: true } }, {}, { security: { scheme: 'hmac', type: 'hmac', hmac } })
    deepStrictEqual(signs.main.kit.fact.auth.needs, ['key.id', 'key.secret'], 'the signing scheme takes both options')
    const either = makeModel({ auth: { active: true } }, {},
      { security: { ...key, alternatives: [[{ scheme: 'hmac', type: 'hmac', hmac }]] } })
    const required = makeModel({ auth: { active: true, required: true } }, {},
      { security: { scheme: 'hmac', type: 'hmac', hmac } })
    const plain = makeModel({ auth: { active: true } }, {}, { security: key })
    const line = /A signed request gets neither ending\./
    const answered = (out: string) => out.match(/An operation answered[^]*?\n\n/)?.[0]
    for (const lang of ['ts', 'go', 'c']) {
      const tail = `\`request: 401: Unauthorized: auth is switched off for this client\`.
The ending states a fact about the client's options, not about what
reached the server, so a credential added another way, such as another
header, a cookie, a hook or the caller's own transport, does not change
it. A request gets no ending where the caller set the
\`Authorization\` header in the \`headers\` option.
A signed request gets no ending.

`
      strictEqual(answered(await render(ReadmeErrors, lang, signs)),
        `An operation answered \`401\` or \`403\` fails with the code
\`request_status\` and that status. Where the client has auth
switched off, the message ends by saying so:
` + tail, lang + ': the primary scheme signs')
      strictEqual(answered(await render(ReadmeErrors, lang, required)),
        `An operation answered \`401\` or \`403\` fails with the code
\`request_status\` and that status. A client made with its
\`key.id\` or \`key.secret\` option unset is refused, so outside test mode the one ending the message can gain
is for a client with auth switched off:
` + tail, lang + ': the primary scheme signs, and the project requires its credential')
      const chosen = await render(ReadmeErrors, lang, either)
      ok(chosen.includes('An operation answered'), lang + ': a key scheme is the primary')
      ok(line.test(chosen), lang + ': a scheme the caller may choose signs')
      strictEqual(answered(await render(ReadmeErrors, lang, plain)), `An operation answered \`401\` or \`403\` fails with the code
\`request_status\` and that status. Where the client put no credential on
the request and its \`apikey\` option is not set, the message ends by saying
so:
\`request: 401: Unauthorized: the apikey option is not set\`.
With auth switched off, it ends \`auth is switched off for this client\`
instead. The ending states a fact about the client's options, not about
what reached the server, so a credential added another way, such as
another header, a cookie, a hook or the caller's own transport, does not
change it. A request gets neither ending where the client put a credential
on it, from its options or from a header the call passed, or where it
carries a header the caller set in the \`headers\` option under the
scheme's own header name.

`, lang + ': no scheme signs')
    }
  })

  // A client whose set needs a feature it has off is built, in a target that
  // answers the wording question, and an unauthorized answer names the feature.
  // Every bundled target answers it; a target that supplies no wording module,
  // as a pack's does before its own release, reads as 5.3.0 did.
  test('a set whose feature is off gets an ending naming it, where the target builds the client', async () => {
    const hmac = {
      header: 'authorization', value: 'Hmac id="{id}", response="{signature}"', sign: '{method} {path}',
      digest: 'sha256', key: 'utf8', output: 'hex', body: { digest: 'sha256', output: 'hex' },
      nonce: { bytes: 32, output: 'hex' }, time: 'unix', path: 'path',
    }
    const feature = (name: string) => ({ [name]: { active: true, name, title: name,
      config: { options: { active: false } } } })
    const signs = { security: { scheme: 'hmac', type: 'hmac', hmac } }
    const ending = '`request: 401: Unauthorized: the hmac feature is not active`'
    const bound = (config: any, features: any) => {
      const model = makeModel(config, features, signs)
      return bindBundled({ ...model, main: { ...model.main, kit: { ...model.main.kit,
        target: { ts: { name: 'ts' }, js: { name: 'js' }, go: { name: 'go' }, packed: { name: 'packed' } } } } })
    }
    for (const [lang, built] of [['ts', true], ['js', true], ['go', true], ['packed', false]] as [string, boolean][]) {
      const out = await render(ReadmeErrors, lang, bound({ auth: { active: true } }, feature('hmac')))
      strictEqual(out.includes(ending), built, lang + ': ' + out)
      ok(!built || out.includes('Where the `hmac` feature is not active, a request of a set that signs'),
        lang + ': the SDK carries no secrets feature')
      const both = await render(ReadmeErrors, lang, bound({ auth: { active: true } },
        { ...feature('hmac'), ...feature('secrets') }))
      ok(!built || both.includes('Where neither the `hmac` nor the `secrets` feature is active'), lang)
      const without = await render(ReadmeErrors, lang, bound({ auth: { active: true } }, {}))
      ok(!without.includes(ending), lang + ': the SDK carries no hmac feature')
      const required = await render(ReadmeErrors, lang,
        bound({ auth: { active: true, required: true } }, feature('hmac')))
      ok(!required.includes(ending), lang + ': construction refuses where the credential is required')
    }
  })

  // A project that requires its credential refuses a client without it, so
  // only the ending for auth switched off can reach a reader.
  test('where the project requires its credential, only the auth-off ending is promised', async () => {
    const key = { auth: { active: true, prefix: '', in: 'header', name: 'X-Api-Key', required: true } }
    const basic = { auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'X-Api-Key',
      required: true } }
    const secrets = { secrets: { active: true, name: 'secrets', title: 'Secrets', config: { options: { active: false } } } }
    for (const lang of ['ts', 'go', 'c']) {
      const one = await render(ReadmeErrors, lang, makeModel(key))
      ok(one.includes('A client made with its\n`apikey` option unset is refused, so outside test mode'), lang + ': ' + one)
      ok(one.includes('`request: 401: Unauthorized: auth is switched off for this client`'), lang)
      ok(!/not set|neither ending/.test(one), lang + ': an ending the client cannot reach')
      const two = await render(ReadmeErrors, lang, makeModel(basic))
      ok(two.includes('`username` or `password` option unset is refused'), lang + ': Basic')
      ok(!/not set/.test(two), lang + ': Basic, an ending the client cannot reach')
      const kept = await render(ReadmeErrors, lang, makeModel(key, secrets))
      ok(kept.includes('option unset is refused unless its `secrets` feature\nis active'), lang + ': secrets')
      ok(/Nor does a client whose `secrets` feature is active/.test(kept), lang + ': secrets')
    }
  })

  test('an SDK with the secrets feature says an active one leaves that message bare', async () => {
    const key = { auth: { active: true, prefix: '', in: 'header', name: 'X-Api-Key' } }
    const secrets = (active: boolean) => ({ secrets: {
      active, name: 'secrets', title: 'Secrets', config: { options: { active: false } } } })
    const line = /Nor does a client whose `secrets` feature is active/
    for (const lang of ['ts', 'go', 'c']) {
      ok(line.test(await render(ReadmeErrors, lang, makeModel(key, secrets(true)))), lang)
      ok(!line.test(await render(ReadmeErrors, lang, makeModel(key))), lang + ': no secrets feature')
      ok(!line.test(await render(ReadmeErrors, lang, makeModel(key, secrets(false)))), lang + ': secrets off')
    }
  })

  // Station places the credential after the auth step too, so it is named
  // beside secrets wherever the SDK carries it.
  test('an SDK with the station feature names it beside secrets', async () => {
    const key = { auth: { active: true, prefix: '', in: 'header', name: 'X-Api-Key' } }
    const required = { auth: { ...key.auth, required: true } }
    const feature = (name: string, active: boolean = true) => ({ [name]: {
      active, name, title: name, config: { options: { active: false } } } })
    const both = { ...feature('secrets'), ...feature('station') }
    for (const lang of ['ts', 'go', 'c']) {
      const alone = await render(ReadmeErrors, lang, makeModel(key, feature('station')))
      ok(/Nor does a client whose `station` feature is active, since the feature\nplaces/.test(alone),
        lang + ': ' + alone)
      const two = await render(ReadmeErrors, lang, makeModel(key, both))
      ok(two.includes('Nor does a client whose `secrets` or `station` feature is active,\nsince either ' +
        'feature places its credential'), lang + ': ' + two)
      const off = await render(ReadmeErrors, lang, makeModel(key, feature('station', false)))
      ok(!/station/.test(off), lang + ': station off')
      ok(!/station/.test(await render(ReadmeErrors, lang, makeModel(key))), lang + ': no station feature')
      const refused = await render(ReadmeErrors, lang, makeModel(required, feature('station')))
      ok(refused.includes('option unset is refused unless its `station` feature\nis active'), lang)
      const either = await render(ReadmeErrors, lang, makeModel(required, both))
      ok(either.includes('option unset is refused unless its `secrets` or `station` feature\nis active'),
        lang + ': ' + either)
      const signs = (features: any) => render(ReadmeErrors, lang,
        makeModel({ auth: { active: true } }, features, { security: { scheme: 'hmac', type: 'hmac', hmac: HMAC } }))
      for (const [label, features, says] of [
        ['station', feature('station'), 'Nor does a client whose `station` feature is active.\n'],
        ['both', both, 'Nor does a client whose `secrets` or `station` feature is active.\n'],
        ['secrets', feature('secrets'), 'Nor does a client whose `secrets` feature is active, since the feature\nplaces'],
      ] as [string, any, string][]) {
        const out = await signs(features)
        ok(out.includes(says), lang + ', signing, ' + label + ': ' + out)
        strictEqual(out.includes('places its credential'), 'secrets' === label, lang + ', signing, ' + label)
      }
    }
  })

  test('the c Error handling section shows c, never ts', async () => {
    const c = await renderErrors('c')
    ok(!c.includes('```ts'))
    ok(c.includes('```c\n'))
    ok(c.includes('moon->vt->load(moon, cmap(1, "id", v_num(1)), NULL, &err);'))
  })

  test('every bundled language writes its own row, in its own fence', async () => {
    for (const [lang, own] of Object.entries(FENCE)) {
      const out = await renderErrors(lang)
      deepStrictEqual(fences(out), [own], lang + ': fences')
      ok(/[Mm]oon/.test(out), lang + ': references the example entity')
      ok(out.includes('example_id'), lang + ': the direct() example')
    }
  })
})


describe('ReadmeStation', () => {

  const stationModel = (station: any, auth: boolean, target: any) => applyFacts({
    name: 'demo', const: { Name: 'Demo', name: 'demo' },
    main: { kit: {
      entity: {},
      config: { auth: { active: auth } },
      target,
      feature: {
        station: { name: 'station', config: { options: { active: false } }, ...station },
      },
    } },
  })

  async function renderStation(model: any, target: any): Promise<string> {
    const { fs, vol } = memfs({})
    await Jostraca().generate({ fs: () => fs, folder: '/x', model, log }, () => {
      Project({ folder: 'p' }, () => Folder({ name: 'd' }, () => File({ name: 'out.md' }, () => {
        ReadmeStation({ target })
      })))
    })
    const json: any = vol.toJSON()
    return json[Object.keys(json).find((k) => k.endsWith('out.md'))!] ?? ''
  }

  const ts = { ts: { name: 'ts' } }

  test('an inactive station feature writes no section', async () => {
    const out = await renderStation(stationModel({ active: false }, true, ts), ts.ts)
    ok(!/Use with Station/.test(out), out)
  })

  test('an active station feature writes the section', async () => {
    const out = await renderStation(stationModel({ active: true }, true, ts), ts.ts)
    match(out, /## Use with Station/)
    match(out, /### The secret name derives from the instance/)
  })

  test('a station on by default says so', async () => {
    const on = { active: true, config: { options: { active: true } } }
    const out = await renderStation(stationModel(on, true, ts), ts.ts)
    match(out, /present and \*\*on by default\*\*\./)
    ok(!/off by default/.test(out), out)
  })

  test('an API with no credential gets no secret-name paragraph', async () => {
    const out = await renderStation(stationModel({ active: true }, false, ts), ts.ts)
    match(out, /## Use with Station/)
    ok(!/secret name|APIKEY/.test(out), out)
  })

  // Over the shipped option records, so the auth facts name the options a
  // scheme reads, and with the target's own modules bound.
  const stationOver = (config: any, name: string, info?: any) => {
    const model = makeModel(config,
      { station: { active: true, name: 'station', config: { options: { active: false } } } }, info)
    model.main.kit.target = { [name]: { name } }
    return renderStation(bindBundled(model), { name })
  }
  const flat = (text: string) => text.replace(/\s+/g, ' ')
  const KEY = { auth: { active: true, prefix: '', in: 'header', name: 'X-Api-Key' } }
  const BASIC = { auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'Authorization' } }

  // Station takes the key out of the options it builds, before construction.
  test('the README says which paths keep the key out, by the client\'s own methods', async () => {
    const PATHS: Record<string, [string, string, string]> = {
      ts: ['`station.sdk()` and `station.connect()`', 'options()', 'prepare()'],
      go: ['`station.sdk()` and `station.options()`', 'Options()', 'Prepare()'],
      rb: ['`station.sdk()` and `station.connect()`', 'options', 'prepare'],
      c: ['`station.sdk()` and `station.options()`', 'sdk_options()', 'sdk_prepare()'],
      csharp: ['`station.options()`', 'Options()', 'Prepare()'],
      lua: ['`station.connect()`', 'options()', 'prepare()'],
      elixir: ['`station.options()`', 'options/1', 'prepare/2'],
    }
    for (const [name, [paths, options, prepare]] of Object.entries(PATHS)) {
      ok(flat(await stationOver(KEY, name)).includes('through ' + paths + ', before the constructor ' +
        'runs, so `' + options + '` and `' + prepare + '` output never carry it'), name)
    }
    for (const name of SDK_TARGETS.filter((t) => !PORTLESS.includes(t))) {
      const out = flat(await stationOver(KEY, name))
      ok(out.includes('A key passed to the constructor in options station did not build, or added to ' +
        'them afterwards, stays in them.'), name + ': ' + out)
      ok(!/stays out of|\.secret|_SECRET/.test(out), name + ': ' + out)
    }
  })

  test('under HTTP Basic the README names the second secret beside the first', async () => {
    for (const name of ['ts', 'c', 'lua']) {
      const out = flat(await stationOver(BASIC, name))
      ok(out.includes('`demo.apikey` for the `username` option and `demo.secret` for `password`'),
        name + ': ' + out)
      ok(out.includes('the `DEMO_APIKEY` and `DEMO_SECRET` environment variables'), name)
      ok(out.includes('it names the first, and the second keeps its derived name'), name)
    }
    for (const name of ['ts', 'c']) {
      const out = flat(await stationOver(BASIC, name))
      ok(out.includes('plus `.apikey`, and `.secret` for the second of its two values.'), name)
      ok(out.includes('`demo$test` → `demo_test.apikey` and `demo_test.secret` → `DEMO_TEST_APIKEY` ' +
        'and `DEMO_TEST_SECRET`'), name + ': ' + out)
    }
  })

  // An unnamed construction takes out only the names every sdkgen SDK has used.
  test('a credential named after its scheme comes out only where the instance is named', async () => {
    const two = { security: { scheme: 'partner', type: 'apiKey', in: 'header', name: 'X-Partner',
      alternatives: [[{ scheme: 'admin', type: 'apiKey', in: 'header', name: 'X-Admin' }]] } }
    const model = makeModel({ auth: { active: true } }, {}, two)
    deepStrictEqual(model.main.kit.fact.auth.needs, ['partner'], 'the primary takes its scheme\'s name')
    const NAMED: Record<string, string> = {
      ts: '`station.sdk(\'demo\')`, or options that name it, `{ instance: \'demo\' }`',
      csharp: '`station.options(\'demo\')`',
      lua: 'options that name it, `{ instance: \'demo\' }`',
    }
    for (const [name, named] of Object.entries(NAMED)) {
      const out = flat(await stationOver({ auth: { active: true } }, name, two))
      ok(out.includes('`partner` comes out only where station knows the instance before construction: ' +
        named + '. Otherwise it stays in the client, and station warns.'), name + ': ' + out)
    }
    ok(!/comes out only/.test(await stationOver(KEY, 'ts')), 'a key every SDK names')
  })

  // A signing scheme's key is the SDK's: station resolves no secret for it.
  test('under a signing scheme the README keeps the key with the SDK', async () => {
    const hmac = { security: { scheme: 'hmac', type: 'hmac', hmac: HMAC } }
    for (const [name, options] of [['ts', 'options()'], ['go', 'Options()']]) {
      const out = flat(await stationOver({ auth: { active: true } }, name, hmac))
      ok(out.includes('### The signing key stays with the SDK'), name + ': ' + out)
      ok(out.includes('station holds no key for it and places none: construction leaves the signing ' +
        'key in the options, where the SDK reads it, and `' + options + '` shows it.'), name + ': ' + out)
      ok(!/\.apikey|secret name|never carry it/.test(out), name + ': ' + out)
    }
  })

  // What each station port offers, read from the ports. clojure, ocaml, scala
  // and zig have none; the rest differ in the declarative front door (sdk(),
  // provide(), check()), tagged instances, where secrets come from, and
  // whether open() looks up station.json itself.
  const PORTLESS = ['clojure', 'ocaml', 'scala', 'zig']
  const NO_FRONT_DOOR = ['csharp', 'elixir', 'lua', 'swift']
  const UNTAGGED = ['elixir', 'lua']
  const ENV_SECRETS = ['c', 'cpp', 'elixir', 'lua', 'swift']
  const NO_FILE = ['c']

  // A target says loading registers it only where its Main emits the registration.
  // Go links what it imports, so its station has no loader to read `package`,
  // and Composer loads a php SDK's entry file before any station opens.
  test('the README claims what the Main and the station port do', async () => {
    const cmpdir = Path.resolve(__dirname, '..', 'project', '.sdk', 'src', 'cmp')
    const registering: string[] = []
    for (const name of SDK_TARGETS) {
      const target = { [name]: { name } }
      const out = await renderStation(stationModel({ active: true }, true, target), target[name])
      const fragment = Fs.existsSync(Path.join(cmpdir, name, 'fragment'))
        && Fs.readdirSync(Path.join(cmpdir, name, 'fragment')).some((f) => f.startsWith('MainStation.'))
      if (fragment) registering.push(name)
      if (PORTLESS.includes(name)) {
        ok(!fragment, name + ': a registration with no station port to take it')
        strictEqual(out, '', name + ': a station section with no station port')
        continue
      }
      strictEqual(/whole bootstrap/.test(out), fragment, name + ': the README claims a registration ' +
        (fragment ? 'it lacks' : 'its Main does not emit'))
      strictEqual(/"package":/.test(out), fragment && !['go', 'php'].includes(name),
        name + ': the station.json example')
      strictEqual(/import _ "/.test(out), fragment && 'go' === name, name + ': the blank import')
      strictEqual(/Composer's autoloader/.test(out), fragment && 'php' === name, name + ': the autoloader')

      const frontdoor = !NO_FRONT_DOOR.includes(name)
      const tagged = !UNTAGGED.includes(name)
      const env = ENV_SECRETS.includes(name)
      const nofile = NO_FILE.includes(name)
      strictEqual(/has no declarative front door/.test(out), !frontdoor, name + ': the front door')
      strictEqual(/client = station\.sdk\(/.test(out), frontdoor, name + ': station.sdk()')
      strictEqual(/register the factory once/.test(out), !fragment && frontdoor, name + ': Station.provide()')
      strictEqual(/the retrofit path/.test(out), frontdoor, name + ': the retrofit label')
      strictEqual(/\$test|as: 'test'/.test(out), tagged, name + ': a tagged instance')
      strictEqual(/one\s+client binds per API/.test(out), !tagged, name + ': one client per API')
      strictEqual(/documentation covers the stores/.test(out), !env, name + ': the secret stores')
      strictEqual(/reads the\s+environment\s+alone/.test(out), env, name + ': env-only secrets')
      strictEqual(/does not use\s+\[sekreto\]/.test(out), env, name + ': no sekreto behind the secrets')
      ok(!/has no\s+\[sekreto\]/.test(out), name + ': reads as if sekreto had no port for it')
      strictEqual(/reads and validates `station\.json`/.test(out), frontdoor && !nofile,
        name + ': open() reads the file')
      strictEqual(/looks up\s+no file/.test(out), nofile, name + ': the config passed in code')
    }
    deepStrictEqual(registering.sort(), ['go', 'js', 'perl', 'php', 'py', 'rb', 'ts'])
  })

  // The packaged targets' READMEs come from this component too: dart's
  // station port only binds, and haskell and lean have none.
  test('a packaged target gets the section its station port supports', async () => {
    const render = async (name: string) => {
      const target = { [name]: { name } }
      return renderStation(stationModel({ active: true }, true, target), target[name])
    }
    const dart = await render('dart')
    match(dart, /has no declarative front door/)
    match(dart, /reads the\s+environment\s+alone/)
    match(dart, /does not use\s+\[sekreto\]/)
    ok(!/client = station\.sdk\(|\$test/.test(dart), dart)
    for (const name of ['haskell', 'lean']) {
      strictEqual(await render(name), '', name + ': a station section with no station port')
    }
  })

  // The `package` value is what each station loader imports.
  test('the station.json package names the module the loader imports', async () => {
    const loads: Record<string, string> = {
      ts: '@voxgig-sdk/demo-sdk', js: '@voxgig-sdk/demo-sdk-js', py: 'demo_sdk',
      rb: 'Demo_sdk', perl: 'DemoSDK',
    }
    for (const [name, pkg] of Object.entries(loads)) {
      const target = { [name]: { name } }
      const out = await renderStation(stationModel({ active: true }, true, target), target[name])
      ok(out.includes('"package": "' + pkg + '"'), name + ': ' + out)
    }
  })

  test('an alias binds the way its origin does', async () => {
    const target = { ts2: { name: 'ts2', origname: 'ts' } }
    const out = await renderStation(stationModel({ active: true }, true, target), target.ts2)
    match(out, /### Imperative: `connect\(\)`/)
  })

  // Whether installing the SDK brings the station library, and where an
  // application gets it when it does not.
  test('the README says how the station library is installed', async () => {
    const LIB: Record<string, string> = {
      ts: '@voxgig/station', js: '@voxgig/station-js', go: 'github.com/voxgig/station/go',
      py: 'voxgig-station', rb: 'voxgig_station', php: 'voxgig/station',
      elixir: 'voxgig_station', csharp: 'Voxgig.Station',
    }
    const render = async (name: string, optional: boolean, deps: boolean = true) => {
      const target = { [name]: { name } }
      const dep = { active: true, version: '0.5.0', kind: 'prod', optional }
      const station = { active: true, deps: deps ? { [name]: { [LIB[name]]: dep } } : {} }
      return renderStation(stationModel(station, true, target), target[name])
    }
    const COPY = /carries its own copy of the station library/
    const REQUIRED = /The station library is a dependency of this SDK: `([^`]+)`\./
    const NPM = /optional peer dependency, so an application that binds the SDK installs\s+it too, with `npm install ([^`]+)`\./
    const CHECKOUT = /installs it from a checkout of\s+\[voxgig\/station\]\(https:\/\/github\.com\/voxgig\/station\), whose `(\w+)\/`/

    for (const name of ['ts', 'js']) {
      strictEqual((await render(name, true)).match(NPM)?.[1], LIB[name], name)
      strictEqual((await render(name, false)).match(REQUIRED)?.[1], LIB[name], name)
    }
    const DIR: Record<string, string> = { py: 'python', rb: 'ruby', php: 'php', elixir: 'elixir' }
    for (const [name, dir] of Object.entries(DIR)) {
      const out = await render(name, true)
      strictEqual(out.match(CHECKOUT)?.[1], dir, name)
      ok(!REQUIRED.test(out) && !NPM.test(out), name)
      strictEqual((await render(name, false)).match(REQUIRED)?.[1], LIB[name], name)
    }
    for (const name of ['go', 'csharp']) {
      strictEqual((await render(name, false)).match(REQUIRED)?.[1], LIB[name], name)
    }
    const OTHER = /Installing this SDK does not install the station library,\s+`([^`]+)`: an application/
    const go = await render('go', true)
    strictEqual(go.match(OTHER)?.[1], LIB.go)
    ok(![REQUIRED, NPM, CHECKOUT].some((re) => re.test(go)), go)
    for (const name of ['perl', 'lua', 'c', 'cpp']) {
      const out = await render(name, false, false)
      match(out, COPY, name)
      ok(!REQUIRED.test(out), name)
    }

    const none = await render('csharp', false, false)
    match(none, /## Use with Station/)
    ok(![COPY, REQUIRED, NPM, CHECKOUT].some((re) => re.test(none)), none)
  })
})


describe('the pipeline in both READMEs', () => {

  test('the root and target READMEs count the same stages, from one constant', async () => {
    const run = await generateDocs({
      id: 'stages', family: 'stages', targets: ['ts', 'go'], features: ['test', 'log'], extra: '',
    })
    for (const doc of ['README.md', 'ts/README.md', 'go/README.md']) {
      const counts = [...run.files[doc].matchAll(/(\w+)-stage pipeline/g)].map((m) => m[1])
      deepStrictEqual([...new Set(counts)], [pipelineLength()], doc)
    }
    for (const s of PIPELINE_STAGES) {
      ok(run.files['README.md'].includes('**' + s.name + '** — ' + s.purpose), 'root: ' + s.name)
      ok(run.files['ts/README.md'].includes('- **' + s.hook + '**: ' + s.purpose), 'ts: ' + s.hook)
    }
  })
})


// lean, from the language pack, has no direct() or prepare(): every call is an
// entity operation.
describe('a target with no direct method', () => {

  test('lean: the README offers entity access alone', async () => {
    const explain = await renderExplanation('lean')
    match(explain, /### Entity access\n/)
    match(explain, /has no `direct` or `prepare` method: every call is an\s+entity operation/)
    ok(!/Direct vs entity access|gives full control|shows exactly what/.test(explain), explain)

    const errors = await renderErrors('lean')
    match(errors, /has no low-level `direct` method, so every failure comes from\s+an entity operation/)
    ok(!/does not fail on an error response|result envelope/.test(errors), errors)
  })

  test('every other target keeps its direct and prepare text', async () => {
    for (const lang of ['ts', 'go', 'clojure', 'dart', 'haskell', 'cobol']) {
      const explain = await renderExplanation(lang)
      ok(explain.includes('### Direct vs entity access'), lang)
      ok(!explain.includes('has no `direct`'), lang)
      ok(!(await renderErrors(lang)).includes('has no low-level `direct`'), lang)
    }
  })
})


describe('feature lead-ins', () => {

  const noFeatures = () => {
    const model: any = makeModel()
    for (const f of Object.values<any>(model.main.kit.feature)) f.active = false
    return model
  }

  test('no feature list, and no lead-in or order claim, without an active feature', async () => {
    const out = await render(ReadmeExplanation, 'ts', noFeatures())
    ok(out.includes('### Features and hooks'))
    ok(!out.includes('The SDK ships with built-in features:'))
    ok(!out.includes('Features are initialized'))
  })

  test('a fixed-order origin makes no claim about activation order', async () => {
    const lean = await render(ReadmeExplanation, 'lean')
    ok(!lean.includes('later features can override earlier ones'))
    ok(lean.includes('fixed catalog order'))
    ok((await renderExplanation('ts')).includes('later features can override earlier ones'))
  })

  // An SDK always carries the test feature, so only a project of consumers
  // has no feature at all.
  test('the root README writes no features table without a feature', async () => {
    const consumer = 'main: kit: target: ts: phase: { entity: active: false, feature: active: false, ' +
      'readme: active: false, agentguide: active: false, test: active: false }'
    const run = await generateDocs({ id: 'nofeat', family: 'nofeat', targets: ['ts'], features: [], extra: consumer })
    ok(!run.files['README.md'].includes('| Feature | Purpose |'))
    ok(run.files['README.md'].includes('Pass custom features via the `extend` option'))
  })

  test('entity access names no operation set', async () => {
    ok(!(await renderExplanation('ts')).includes('CRUD'))
  })
})


describe('server variables', () => {

  // `tenant` has no default, so a client must pass it; `region` defaults to `eu`.
  const MIXED = "main: kit: info: servers: [{ url: 'https://{tenant}.example.test/{region}', " +
    "variables: { tenant: { default: '' }, region: { default: 'eu' } } }]"
  const DEFAULTED = MIXED.replace("tenant: { default: '' }", "tenant: { default: 'acme' }")

  const docs = async (id: string, extra: string): Promise<[string, string][]> =>
    Object.entries((await generateDocs({ id, family: id, targets: TARGETS, features: ['test'], extra })).files)
      .filter(([p]: [string, string]) => p.endsWith('.md'))

  // A code line names a defaulted variable only as an optional member of a type.
  const passed = (text: string, name: string): string[] =>
    (text.match(/```[a-z]*\n[\s\S]*?```/g) ?? []).flatMap((b) => b.split('\n'))
      .filter((l) => new RegExp('\\b' + name + '\\b(?!\\?:)').test(l))

  test('a defaulted variable is never called required', async () => {
    const all = await docs('svars-mixed', MIXED)
    for (const [doc, text] of all) {
      for (const line of text.split('\n').filter((l) => /\bregion\b/.test(l) && /required/i.test(l))) {
        ok(line.includes('`region` (default `eu`)'), doc + ': ' + line)
      }
      deepStrictEqual(passed(text, 'region'), [], doc)
    }
    const row = (text: string): boolean => text.split('\n').some((l: string) =>
      l.includes('**Required.**') && l.includes("The base URL's variables: `tenant`, `region` (default `eu`)."))
    deepStrictEqual(SDK_TARGETS.filter((t) => !all.some(([doc, text]) =>
      t + '/README.md' === doc && row(text))), [])
  })

  test('with every variable defaulted, none is required and no example passes one', async () => {
    for (const [doc, text] of await docs('svars-defaulted', DEFAULTED)) {
      ok(!text.includes('**Required.**'), doc)
      deepStrictEqual([...passed(text, 'tenant'), ...passed(text, 'region')], [], doc)
    }
  })
})
