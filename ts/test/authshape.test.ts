import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { fact } from '../dist/sdkgen'

import {
  AUTH_REQUIRED, AUTH_SHAPES, SCAFFOLD, apiKit, apiSource, docsRoot, generateFiles, generateLoadable,
  kitSource, makeModel,
} from './generateharness'


// Real definitions, one per way an API treats its credential, taken through
// apidef, the facts and generation as a project's build takes them.
const KIT = 'kit'


function sdkClass(dir: string): any {
  const mod = require(dir)
  const name = Object.keys(mod).find((key: string) => /SDK$/.test(key) && 'function' === typeof mod[key])
  ok(null != name, 'no SDK class exported from ' + dir + ': ' + Object.keys(mod).join(', '))
  return mod[name!]
}


describe('a real definition, generated: a client without its credential', () => {
  let tmp = ''
  const model: Record<string, any> = {}
  const roots: Record<string, Record<string, string>> = {}

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-authshape-'))
    for (const shape of AUTH_SHAPES) {
      const api = await apiSource(Path.join(tmp, shape.slug, 'project'), shape)
      for (const mode of ['default', 'required']) {
        const key = shape.slug + ':' + mode
        model[key] = makeModel(['ts', 'js'], undefined, 'required' === mode ? AUTH_REQUIRED : '',
          ['test'], undefined, api)
        roots[key] = await generateLoadable(model[key], Path.join(tmp, shape.slug, mode))
      }
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const shape of AUTH_SHAPES) {
    test(shape.slug + ': the facts list no credential, and as many as the scheme needs where required', () => {
      const auth = fact(model[shape.slug + ':default'].main[KIT], 'auth')
      deepStrictEqual(auth.credential, [])
      strictEqual(auth.required, false)
      deepStrictEqual(auth.needs, shape.needs)
      for (const s of fact(model[shape.slug + ':default'].main[KIT], 'schemes')) {
        deepStrictEqual(s.credential, [], s.scheme)
      }
      deepStrictEqual(fact(model[shape.slug + ':required'].main[KIT], 'auth').credential, shape.needs)
    })

    for (const target of ['ts', 'js']) {
      test(shape.slug + ', ' + target + ': outside test mode it constructs with no options, ' +
        'and its call carries no credential', async () => {
        const SDK = sdkClass(roots[shape.slug + ':default'][target])
        new SDK()

        const seen: { url: string, headers: Record<string, string> }[] = []
        const fetch = async (url: any, init: any) => {
          const headers: Record<string, string> = {}
          for (const [name, value] of Object.entries(init?.headers ?? {})) {
            headers[name.toLowerCase()] = String(value)
          }
          seen.push({ url: String(url), headers })
          return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
        }
        const res = await new SDK({ system: { fetch } }).direct(shape.call)
        ok(res.ok, shape.slug + ': the call failed: ' + res.err?.message)

        strictEqual(seen.length, 1, 'one request')
        const url = new URL(seen[0].url)
        const sent = JSON.stringify(seen[0])
        if (null != shape.absent.query) {
          strictEqual(url.searchParams.has(shape.absent.query), false, 'the credential parameter was sent: ' + sent)
        }
        for (const name of ['authorization', shape.absent.header ?? 'authorization', 'cookie']) {
          strictEqual(seen[0].headers[name], undefined, name + ' was sent: ' + sent)
        }
        ok(!Object.values(seen[0].headers).some((v) => /^(Basic|Bearer)\b/.test(v)),
          'a credential header was sent: ' + sent)
      })

      test(shape.slug + ', ' + target + ': where the project requires the credential, ' +
        (0 === shape.needs.length ? 'there is none to require' : 'construction is refused'), () => {
        const SDK = sdkClass(roots[shape.slug + ':required'][target])
        if (0 === shape.needs.length) {
          new SDK()
          return
        }
        throws(() => new SDK(), (err: any) => {
          strictEqual(err.code, 'auth_required', err.message)
          for (const name of null == shape.either ? shape.needs : []) {
            ok(err.message.includes('the ' + name + ' option'), err.message)
          }
          ok(err.message.includes(shape.either ?? 'auth.active'), err.message)
          ok(err.message.includes('auth.active'), err.message)
          return true
        })
      })
    }
  }
})


// Every target whose README has a quick start, and the consumers that set the
// credential before a first call.
const QUICK_TARGETS = Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp'))
  .filter((t: string) => Fs.existsSync(Path.join(SCAFFOLD, 'src', 'cmp', t, `ReadmeQuick_${t}.ts`))).sort()
const SURFACE_TARGETS = ['go-cli', 'go-mcp']

// The base model's wording, naming the credential as the target reads it.
const SAY: Record<string, (named: string) => string> = {
  '': () => '',
  optional: (named) =>
    `The calls shown here need no credential, though the API also accepts one, as ${named}.`,
  unspecified: (named) => 'The API takes a credential, but its definition does not record which ' +
    `calls need it, so the example sets ${named}; without it, the client sends none.`,
}
const SAID = /need no credential|does not record which calls need it/

// What goes above the steps where construction refuses a client without its
// credential: only where the project requires one the scheme takes.
const REFUSED = 'making a client without its credential fails with the code `auth_required`'
const sayBefore = (shape: { needs: string[] }, mode: string, env: string): string =>
  'required' === mode && 0 < shape.needs.length ?
    `Set the \`${env}\` environment variable first: ${REFUSED}.` : ''

type Shows = { key: boolean, note: '' | 'optional' | 'unspecified' }

// Worked out by hand from each definition. `sdk` is what the quick starts of
// the SDK READMEs call: the first entity's one load. `surface` is every call a
// consumer can make, ip-intelligence's required usage load among them.
// `option` is the credential option the scheme binds: where API key schemes
// share the kind, each takes its own name.
const QUICK: Record<string, { name: string, option: string, sdk: Shows, surface: Shows, placement: string }> = {
  'random-fox': {
    name: 'RandomFoxSDK', option: '', placement: '',
    sdk: { key: false, note: '' }, surface: { key: false, note: '' },
  },
  agifyio: {
    name: 'AgifyioSDK', option: 'apikey', placement: 'The client sends the API key as the `apikey` query parameter.',
    sdk: { key: true, note: 'unspecified' }, surface: { key: true, note: 'unspecified' },
  },
  'ip-intelligence': {
    name: 'IpIntelligenceSDK', option: 'apikeyauth', placement: 'The client sends the API key in the `X-API-Key` header.',
    sdk: { key: false, note: 'optional' }, surface: { key: true, note: '' },
  },
  'hq-live-sports': {
    name: 'HqLiveSportsSDK', option: 'token', placement: '',
    sdk: { key: true, note: '' }, surface: { key: true, note: '' },
  },
}

// A model the project requires the credential in, or one built by an apidef
// that recorded nothing per operation, shows the key wherever the scheme
// takes one, and says nothing of what the calls need.
function expected(shape: { slug: string, needs: string[] }, mode: string, scope: 'sdk' | 'surface'): Shows {
  return 'default' === mode ? QUICK[shape.slug][scope] : { key: 0 < shape.needs.length, note: '' }
}

// The kit as apidef 8.38 built it: no `cr` on any point, no `info.credential`.
function unrecorded(kit: any): any {
  const out = structuredClone(kit)
  delete out.info.credential
  for (const entity of Object.values(out.entity ?? {}) as any[]) {
    for (const op of Object.values(entity.op ?? {}) as any[]) {
      for (const pt of Object.values(op?.points ?? {}) as any[]) {
        delete pt.cr
      }
    }
  }
  return out
}

function section(doc: string, heading: string): string {
  const at = doc.indexOf('\n' + heading + '\n')
  ok(-1 < at, 'no "' + heading + '" in:\n' + doc.slice(0, 600))
  const rest = doc.slice(at + 1)
  const next = rest.indexOf('\n## ', heading.length)
  return -1 === next ? rest : rest.slice(0, next)
}

function subsection(text: string, heading: string): string {
  const at = text.indexOf('\n' + heading + '\n')
  ok(-1 < at, 'no "' + heading + '" in:\n' + text.slice(0, 600))
  const rest = text.slice(at + heading.length + 1)
  const next = rest.search(/\n### /)
  return -1 === next ? rest : rest.slice(0, next)
}


describe('a real definition, generated: the quick start shows the key its calls need', () => {
  let tmp = ''
  const model: Record<string, any> = {}
  const docs: Record<string, Record<string, string>> = {}

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-authquick-'))
    for (const shape of AUTH_SHAPES) {
      const kit = await apiKit(Path.join(tmp, shape.slug), shape)
      for (const mode of ['default', 'required', 'unrecorded']) {
        const key = shape.slug + ':' + mode
        const api = kitSource(shape.slug, 'unrecorded' === mode ? unrecorded(kit) : kit)
        model[key] = makeModel([...QUICK_TARGETS, ...SURFACE_TARGETS], undefined,
          'required' === mode ? AUTH_REQUIRED : '', ['test'], undefined, api)
        docs[key] = await generateFiles(model[key], docsRoot({ nodes: [] }))
      }
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  test('every SDK target has a quick start here', () => {
    strictEqual(QUICK_TARGETS.length, 20, QUICK_TARGETS.join(' '))
  })

  for (const shape of AUTH_SHAPES) {
    for (const mode of ['default', 'required', 'unrecorded']) {
      const key = shape.slug + ':' + mode
      const label = shape.slug + ', ' + mode + ': '

      test(label + 'the facts judge the calls each quick start makes', () => {
        const quick = fact(model[key].main[KIT], 'quick')
        const want = { top: expected(shape, mode, 'sdk'), readme: expected(shape, mode, 'sdk'),
          surface: expected(shape, mode, 'surface') }
        for (const scope of ['top', 'readme', 'surface'] as const) {
          strictEqual(quick[scope].key, want[scope].key, scope + ' key')
          strictEqual(quick[scope].note, want[scope].note, scope + ' note')
          strictEqual(quick[scope].before.text, sayBefore(shape, mode, fact(model[key].main[KIT], 'env').apikey),
            scope + ' before')
          ok(0 < quick[scope].calls.length, scope + ': no call judged')
          if ('unrecorded' === mode) {
            deepStrictEqual(quick[scope].calls.map((c: any) => c.credential),
              quick[scope].calls.map(() => 'unspecified'), scope)
          }
        }
      })

      test(label + 'the ts quick start, exactly', () => {
        const want = expected(shape, mode, 'sdk')
        const env = fact(model[key].main[KIT], 'env').apikey
        const lead = section(docs[key]['README.md'], '## Quickstart')
        const ctor = want.key ?
          `const client = new ${QUICK[shape.slug].name}({\n  ${QUICK[shape.slug].option}: process.env.${env},\n})\n` :
          `const client = new ${QUICK[shape.slug].name}()\n`
        const first = sayBefore(shape, mode, env)
        ok(lead.startsWith('## Quickstart\n\n' + ('' === first ? '' : first + '\n\n') + '### TypeScript\n'), lead)
        ok(lead.includes(ctor), 'expected ' + JSON.stringify(ctor) + ' in:\n' + lead)

        const said = [want.key ? QUICK[shape.slug].placement : '',
          SAY[want.note]('the `' + QUICK[shape.slug].option + '` option')]
          .filter((part: string) => '' !== part).join(' ')
        const after = lead.slice(lead.indexOf('```\n', lead.indexOf('```ts')) + 4).trim()
        strictEqual(after.startsWith('See the [TypeScript README]') ? '' :
          after.slice(0, after.indexOf('\n\n')), said)
      })

      test(label + 'every target\'s quick starts show the key exactly where expected', () => {
        const want = expected(shape, mode, 'sdk')
        const kit = model[key].main[KIT]
        const env = fact(kit, 'env').apikey
        const root = docs[key]['README.md']
        const others = section(root, '## Quickstart in other languages')
        const said = SAY[want.note]('the `' + QUICK[shape.slug].option + '` option')
        const first = sayBefore(shape, mode, env)
        const intro = 'This tutorial walks through creating a client and loading a specific record.' +
          [want.key ? QUICK[shape.slug].placement : '', said, first]
            .filter((p) => '' !== p).map((p) => ' ' + p).join('')
        ok(others.startsWith('## Quickstart in other languages\n\n' + ('' === first ? '' : first + '\n\n') + '### '),
          others)

        for (const t of QUICK_TARGETS) {
          const title = fact(kit.target[t], 'title')
          const top = 'ts' === t ? section(root, '## Quickstart') : subsection(others, '### ' + title)
          strictEqual(top.includes(env), want.key, t + ' root quick start:\n' + top)

          const readme = docs[key][t + '/README.md']
          ok(null != readme, t + ': no README')
          const tutorial = section(readme, '## Tutorial: your first API call')
          strictEqual(tutorial.split('\n')[2], intro, t)
          strictEqual(tutorial.includes(env), want.key, t + ' README quick start:\n' + tutorial)
          strictEqual((readme.match(new RegExp(SAID, 'g')) ?? []).length, '' === said ? 0 : 1, t)
          strictEqual(readme.split(REFUSED).length, '' === first ? 1 : 2, t)
        }

        const option = QUICK[shape.slug].option
        strictEqual('' !== option && new RegExp('\\b' + option + '\\b')
          .test(section(root, '## Entities, not endpoints')), want.key)
        strictEqual((root.match(new RegExp(SAID, 'g')) ?? []).length, '' === said ? 0 : 1, 'root README')
        strictEqual(root.split(REFUSED).length, '' === first ? 1 : 3, 'root README')
      })

      test(label + 'the consumers set the key before a first call exactly where expected', () => {
        const want = expected(shape, mode, 'surface')
        const env = fact(model[key].main[KIT], 'env').apikey
        const said = SAY[want.note]('the `' + env + '` environment variable')
        for (const t of SURFACE_TARGETS) {
          const readme = docs[key][t + '/README.md']
          ok(null != readme, t + ': no README')
          const examples = section(readme, '## Examples')
          strictEqual(examples.includes('export ' + env), want.key, t + ':\n' + examples)
          strictEqual(section(readme, readme.match(/\n(## Tutorial[^\n]*)\n/)![1])
            .includes('export ' + env), want.key, t)
          ok('' === said ? !SAID.test(readme) : examples.includes('\n' + said + '\n'), t + ':\n' + examples)
        }
      })
    }
  }
})


// The definition with no scheme, under a scheme the project's guide declares:
// apidef records every operation `unspecified`, as it does agifyio's, whose
// definition declares the scheme, and the sentence must hold for both.
const GUIDE_SCHEME = 'guide: security: bearer: { type: \'http\', scheme: \'bearer\' }\n'

describe('a scheme only the guide declares, generated: the quick start says what is true', () => {
  const shape = AUTH_SHAPES.find((s) => 'random-fox' === s.slug)!
  let tmp = ''
  let model: any
  let docs: Record<string, string> = {}

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-authguide-'))
    const kit = await apiKit(Path.join(tmp, shape.slug), shape, GUIDE_SCHEME)
    model = makeModel([...QUICK_TARGETS, ...SURFACE_TARGETS], undefined, '', ['test'], undefined,
      kitSource(shape.slug, kit))
    docs = await generateFiles(model, docsRoot({ nodes: [] }))
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  test('the definition declares no security, and apidef records nothing per operation', () => {
    const def = JSON.parse(Fs.readFileSync(Path.join(__dirname, '..', 'test', 'fixture', 'authshape',
      shape.file), 'utf8'))
    strictEqual(def.components?.securitySchemes, undefined)
    strictEqual(def.security, undefined)
    const counts = model.main[KIT].info.credential
    ok(0 < counts.unspecified, JSON.stringify(counts))
    deepStrictEqual([counts.required, counts.optional, counts.none], [0, 0, 0])
  })

  test('every quick start sets the key and says the sentence the definition\'s own scheme gets', () => {
    const kit = model.main[KIT]
    const quick = fact(kit, 'quick')
    for (const scope of ['top', 'readme', 'surface'] as const) {
      strictEqual(quick[scope].key, true, scope)
      strictEqual(quick[scope].note, 'unspecified', scope)
    }

    const env = fact(kit, 'env').apikey
    const said = SAY.unspecified('the `token` option')
    const root = docs['README.md']
    ok(section(root, '## Quickstart').includes(said), 'root README:\n' + section(root, '## Quickstart'))
    strictEqual((root.match(new RegExp(SAID, 'g')) ?? []).length, 1, 'root README')
    for (const t of QUICK_TARGETS) {
      const tutorial = section(docs[t + '/README.md'], '## Tutorial: your first API call')
      ok(tutorial.split('\n')[2].endsWith(' ' + said), t + ':\n' + tutorial.split('\n')[2])
      ok(tutorial.includes(env), t + ' README quick start:\n' + tutorial)
    }
    for (const t of SURFACE_TARGETS) {
      const examples = section(docs[t + '/README.md'], '## Examples')
      ok(examples.includes('\n' + SAY.unspecified('the `' + env + '` environment variable') + '\n'),
        t + ':\n' + examples)
    }
  })
})
