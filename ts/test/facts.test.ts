import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'
import Fs from 'node:fs'
import Path from 'node:path'

import { memfs } from 'memfs'
import { Jostraca, Project, names } from 'jostraca'

import {
  SdkGen, applyFacts, configDefinition, fact, envName, envToken, isAuthActive, isAuthSuppressed,
  isHttpBasicAuth, resolveAuthIn, resolveAuthName, resolveAuthPrefix, serverVarEnv, serverVariables,
  warnUnsignedDigests,
} from '../dist/sdkgen.js'
import { warnServerSets } from '../dist/helpers/facts'
import { DEEP_MODEL } from './codeccases'
import { API_MODEL, BASIC_QUERY, BASIC_TEMPLATED, STAGE, makeModel } from './generateharness'
import { PAYCONEX_FORMAT, PAYCONEX_MODEL, PAYCONEX_MODEL_9, PAYCONEX_SCHEME } from './hmacvectors'
import { surfaceOf, surfaceName } from '../dist/helpers/surface'
import { SURFACE_TERM } from '../dist/helpers/term'


const KIT = 'kit'

const TARGETS = Fs.readdirSync(Path.join(__dirname, '..', 'project', '.sdk', 'model', 'target'))
  .filter((f: string) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
  .map((f: string) => f.replace(/\.aontu$/, ''))
  .sort()

const FEATURES = Fs.readdirSync(Path.join(__dirname, '..', 'project', '.sdk', 'model', 'feature'))
  .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
  .map((f: string) => f.replace(/\.aontu$/, ''))
  .sort()


describe('facts', () => {

  test('every bundled feature: on equals its default active option', () => {
    const model = makeModel(['ts'], undefined, undefined, FEATURES)
    const features = model.main[KIT].feature
    deepStrictEqual(Object.keys(features).sort(), FEATURES)
    for (const name of FEATURES) {
      const f = features[name]
      strictEqual(fact(f, 'on'), true === f.config?.options?.active, name)
    }
  })

  test('place: folder by default, root, or external', () => {
    const model = makeModel(['ts', 'go', 'py'], undefined, [
      'main: kit: target: ts: output: root: true',
      "main: kit: target: py: output: path: '../py-sdk'",
    ].join('\n'))
    const target = model.main[KIT].target
    deepStrictEqual(
      Object.fromEntries(['ts', 'go', 'py'].map((t) => [t, fact(target[t], 'place')])),
      { ts: 'root', go: 'folder', py: 'external' })
  })

  test('link: a target links the root documents from its own folder, when they are written', () => {
    const model = makeModel(['ts', 'go', 'py'], undefined, [
      'main: kit: target: go: phase: agentguide: active: false',
      "main: kit: target: py: output: path: '../py-sdk'",
    ].join('\n'))
    const target = model.main[KIT].target
    const facts = (t: string) => [fact(target[t], 'link'), fact(target[t], 'docs')]
    deepStrictEqual(facts('ts'), [{ readme: '../README.md', agents: '../AGENTS.md' }, { readme: true, agents: true }])
    deepStrictEqual(facts('go'), [{ readme: '../README.md', agents: '../AGENTS.md' }, { readme: true, agents: false }])
    deepStrictEqual(facts('py'), [{ readme: '', agents: '' }, { readme: false, agents: false }])

    const off = makeModel(['ts'], undefined, 'main: kit: phase: top: active: false').main[KIT].target.ts
    deepStrictEqual([fact(off, 'link'), fact(off, 'docs')], [{ readme: '', agents: '' }, { readme: true, agents: true }])

    const root = makeModel(['ts'], undefined,
      'main: kit: phase: top: active: false\nmain: kit: target: ts: output: root: true').main[KIT].target.ts
    deepStrictEqual([fact(root, 'link'), fact(root, 'docs')], [{ readme: '', agents: '' }, { readme: false, agents: false }])
  })

  test('active: the active targets, in key order', () => {
    const model = makeModel(['ts', 'go', 'py'], undefined, 'main: kit: target: go: active: false')
    deepStrictEqual(fact(model.main[KIT], 'active'), ['py', 'ts'])
    deepStrictEqual(fact(applyFacts({ main: { [KIT]: { target: {} } } }).main[KIT], 'active'), [])
  })

  test('a fact whose input is missing is absent, and reading it fails', () => {
    const model = applyFacts({
      main: { [KIT]: {
        feature: { bare: { name: 'bare' } },
        target: { bare: { name: 'bare' } },
      } },
    })
    throws(() => fact(model.main[KIT].feature.bare, 'on'), /has no fact 'on'/)
    throws(() => fact(model.main[KIT].target.bare, 'place'), /has no fact 'place'/)
    throws(() => fact({ name: 'raw' }, 'on'), /did not pass through applyFacts/)
  })

  // An older copy or an alias of a bundled consumer, made before the slots,
  // falls back to the legacy table, which must say what the files say.
  test('surface: the bundled targets that generate nothing declare the legacy table\'s rows', () => {
    const target = makeModel(TARGETS).main[KIT].target
    const phases = ['entity', 'feature', 'readme', 'agentguide', 'test']
    const consumers = TARGETS.filter((t) =>
      phases.every((p) => false === target[t].phase?.[p]?.active))
    deepStrictEqual(TARGETS.filter((t) => 'slot' === fact(target[t], 'surfaceFrom')), consumers)
    deepStrictEqual(Object.fromEntries(consumers.map((t) =>
      [t, [fact(target[t], 'surface'), fact(target[t], 'consumes')]])),
    { 'go-cli': ['cli', 'go'], 'go-mcp': ['mcp', 'go'], 'py-data': ['data', 'py'] })

    for (const t of consumers) {
      const wraps = target[t].consumes
      const legacy = applyFacts({ main: { [KIT]: { target: {
        [t]: { name: t }, [wraps]: { name: wraps },
      } } } }).main[KIT].target[t]
      deepStrictEqual([fact(legacy, 'surfaceFrom'), fact(legacy, 'surface'), fact(legacy, 'consumes'),
        fact(legacy, 'term')], ['legacy', target[t].surface, wraps, fact(target[t], 'term')],
      t + ': the legacy table disagrees with its model file')
    }

    ok(TARGETS.filter((t) => !consumers.includes(t))
      .every((t) => 'sdk' === fact(target[t], 'surface')), 'every other bundled target is an SDK')
  })

  test('surface: a project overlay cannot reclassify a bundled consumer', () => {
    throws(() => makeModel(['go', 'go-cli'], undefined, "main: kit: target: 'go-cli': surface: 'mcp'"),
      /main\.kit\.target\.go-cli\.surface/)
  })

  test('surface: an alias and an older four-flag copy are classed by their origin', () => {
    const off = { active: false }
    const target = applyFacts({ main: { [KIT]: { target: {
      go: { name: 'go' },
      cli2: { name: 'cli2', origname: 'go-cli',
        phase: { entity: off, feature: off, readme: off, test: off } },
    } } } }).main[KIT].target
    deepStrictEqual([fact(target.cli2, 'surface'), fact(target.cli2, 'surfaceFrom'),
      fact(target.cli2, 'consumes')], ['cli', 'legacy', 'go'])
    deepStrictEqual(fact(target.go, 'consumers'), ['cli2'])
  })

  test('surface: a declared word wins, and a word the generator and the target leave unworded reads as unknown', () => {
    const off = { entity: { active: false } }
    const target = applyFacts({ main: { [KIT]: { target: {
      sp: { name: 'sp', title: 'Seneca Provider', surface: 'seneca-provider', phase: off,
        term: { word: 'Seneca provider', noun: 'Seneca provider' } },
      half: { name: 'half', surface: 'seneca-provider', phase: off, term: { word: 'Seneca provider' } },
      odd: { name: 'odd', surface: 'banana' },
      bare: { name: 'bare', phase: off },
    } } } }).main[KIT].target
    deepStrictEqual([...SURFACE_TERM.keys()], ['sdk', 'cli', 'mcp'])
    deepStrictEqual([surfaceOf(target.sp), fact(target.sp, 'surfaceFrom'), surfaceName(target.sp)],
      ['seneca-provider', 'slot', 'Seneca Provider'])
    deepStrictEqual(fact(target.sp, 'term'), { word: 'Seneca provider', noun: 'Seneca provider' })
    deepStrictEqual([surfaceOf(target.half), fact(target.half, 'term')], ['', { word: '', noun: '' }])
    deepStrictEqual([fact(target.odd, 'surface'), surfaceOf(target.odd)], ['banana', ''])
    deepStrictEqual([surfaceOf(target.bare), fact(target.bare, 'surfaceFrom')], ['', 'unknown'])
  })

  test('term: a bundled target words a surface the generator does not branch on', () => {
    const target = makeModel(TARGETS).main[KIT].target
    const own = TARGETS.filter((t) => !SURFACE_TERM.has(fact(target[t], 'surface')))
    deepStrictEqual(Object.fromEntries(own.map((t) => [t, fact(target[t], 'term')])),
      { 'py-data': { word: 'data', noun: 'data package' } })
  })

  // A copy made before the definition declared `term` has none of its own.
  test('term: an older copy of a bundled consumer keeps its words while it declares that surface', () => {
    const off = { entity: { active: false } }
    const target = applyFacts({ main: { [KIT]: { target: {
      py: { name: 'py' },
      'py-data': { name: 'py-data', surface: 'data', consumes: 'py', phase: off },
      frame: { name: 'frame', origname: 'py-data', surface: 'frame', consumes: 'py', phase: off },
      other: { name: 'other', origname: 'py-data', surface: 'data', consumes: 'py', phase: off,
        base: 'node_modules/@acme/sdkgen-data/.sdk' },
    } } } }).main[KIT].target
    deepStrictEqual([fact(target['py-data'], 'term'), surfaceOf(target['py-data']),
      surfaceName(target['py-data'])],
    [{ word: 'data', noun: 'data package' }, 'data', 'Python Data package'])
    deepStrictEqual([fact(target.frame, 'term'), surfaceOf(target.frame)],
      [{ word: '', noun: '' }, ''])
    deepStrictEqual([fact(target.other, 'term'), surfaceOf(target.other)],
      [{ word: '', noun: '' }, ''])
  })

  test('term: the generator words its own surfaces, whatever the target declares', () => {
    const target = applyFacts({ main: { [KIT]: { target: {
      cli: { name: 'cli', title: 'Go CLI', surface: 'cli', phase: { entity: { active: false } },
        term: { word: 'command line', noun: 'command line' } },
      ts: { name: 'ts', title: 'TypeScript' },
    } } } }).main[KIT].target
    deepStrictEqual([fact(target.cli, 'term'), surfaceName(target.cli)],
      [{ word: 'CLI', noun: 'CLI' }, 'Go CLI'])
    deepStrictEqual([fact(target.ts, 'term'), surfaceName(target.ts)],
      [{ word: 'SDK', noun: 'SDK' }, 'TypeScript SDK'])
  })

  test('consumes: an alias of the wrapped target answers, and two of them name both', () => {
    const cli = { name: 'go-cli', phase: { entity: { active: false } } }
    const one = applyFacts({ main: { [KIT]: { target: {
      go2: { name: 'go2', origname: 'go' }, 'go-cli': { ...cli },
    } } } }).main[KIT].target
    deepStrictEqual([fact(one['go-cli'], 'consumes'), fact(one.go2, 'consumers')], ['go2', ['go-cli']])
    deepStrictEqual([fact(one['go-cli'], 'wraps'), fact(one.go2, 'wraps')], ['go', ''])

    throws(() => applyFacts({ main: { [KIT]: { target: {
      go2: { name: 'go2', origname: 'go' }, go3: { name: 'go3', origname: 'go' }, 'go-cli': { ...cli },
    } } } }), /builds on go, and 2 installed targets come from it: go2, go3/)
  })

  test('applying the facts twice changes nothing', () => {
    const once = makeModel(['ts', 'go'])
    const twice = applyFacts(JSON.parse(JSON.stringify(once)))
    deepStrictEqual(twice, JSON.parse(JSON.stringify(once)))
  })

  test('generate applies the facts before Root runs', async () => {
    const model = makeModel(['ts'], undefined, undefined, ['test', 'log'])
    for (const f of Object.values(model.main[KIT].feature) as any[]) {
      delete f.fact
    }
    let seen: any
    const root = (props: any) => {
      seen = props.model.main[KIT].feature.test.fact
      Project({ folder: 'p' }, () => {})
    }
    const { fs } = memfs({})
    const res = await SdkGen({ fs, folder: '/top', root: '' }).generate({ model, root })
    strictEqual(res.ok, true)
    strictEqual(seen.on, false)
    strictEqual(seen.title.raw, model.main[KIT].feature.test.title)
  })
})


// The summary slot, from the spec's info or, over it, the project's text.
function summary(raw: string, own = false): any {
  const model = applyFacts({ main: { [KIT]: own ? { text: { summary: raw } } : { info: { summary: raw } } } })
  return fact(model.main[KIT], 'text').summary
}


describe('escaped text', () => {

  test('a table cell escapes pipes and line breaks', () => {
    strictEqual(summary('a | b\nc\r\nd').cell, 'a \\| b<br>c<br>d')
    strictEqual(summary('a | b').inline, 'a | b')
  })

  test('inline text joins its lines', () => {
    strictEqual(summary('one  \n  two\r\nthree').inline, 'one two three')
    strictEqual(summary('one\ntwo').text, 'one\ntwo')
  })

  test('$$ is hidden from the template pass, and $& and $1 stay as written', () => {
    const s = summary('cost $$x$$ and $& and $1 and $')
    strictEqual(s.text, 'cost $&#36;x$&#36; and $& and $1 and $')
    strictEqual(s.cell, s.text)
    strictEqual(s.inline, s.text)
    strictEqual(summary('a $& b').code, '`a $& b`')
  })

  test('a relative link in spec text becomes its label; any other link stays', () => {
    const raw = 'see [guide](guide.md), [root](/docs/x), ![pic](a.png), ' +
      '[site](https://x.io/a), [top](#top) and [cdn](//cdn.x/y)'
    strictEqual(summary(raw).inline,
      'see guide, root, pic, [site](https://x.io/a), [top](#top) and [cdn](//cdn.x/y)')
    strictEqual(summary(raw, true).inline, raw)
    strictEqual(summary(raw).vendor, true)
    strictEqual(summary(raw, true).vendor, false)
  })

  test('three backticks open no fence, except in the project\'s own text', () => {
    const s = summary('a ``` b\n```py\nx\n```')
    strictEqual(s.inline, 'a &#96;&#96;&#96; b &#96;&#96;&#96;py x &#96;&#96;&#96;')
    strictEqual(s.cell, 'a &#96;&#96;&#96; b<br>&#96;&#96;&#96;py<br>x<br>&#96;&#96;&#96;')
    strictEqual(s.text, 'a &#96;&#96;&#96; b\n&#96;&#96;&#96;py\nx\n&#96;&#96;&#96;')
    strictEqual(summary('a\n```py\nx\n```', true).text, 'a\n```py\nx\n```')
  })

  test('a code span fences past every backtick it holds', () => {
    strictEqual(summary('a|b').code, '`a|b`')
    strictEqual(summary('a|b').codecell, '`a\\|b`')
    strictEqual(summary('a`b').code, '`` a`b ``')
    strictEqual(summary('a``b').code, '``` a``b ```')
    strictEqual(summary('a```b').code, '```` a```b ````')
    strictEqual(summary('one\ntwo').code, '`one two`')
    strictEqual(summary('').code, '')
  })

  test('a link target encodes what would end it, and a label drops the scheme', () => {
    const s = summary('https://x.io/a (b)/')
    strictEqual(s.link, 'https://x.io/a%20%28b%29/')
    strictEqual(s.label, 'x.io/a (b)')
  })

  test('each text is escaped beside what it describes', () => {
    const model = makeModel(['ts'], undefined, [
      "main: kit: text: title: 'A | B'",
      "main: kit: text: entity_desc: planet: 'P | Q'",
      "main: kit: entity: moon: short: 'M | N'",
    ].join('\n'), ['test', 'netsim'])
    const kit = model.main[KIT]
    strictEqual(fact(kit, 'text').title.cell, 'A \\| B')
    strictEqual(fact(kit.entity.planet, 'desc').cell, 'P \\| Q')
    strictEqual(fact(kit.entity.planet, 'desc').vendor, false)
    strictEqual(fact(kit.entity.moon, 'desc').raw, 'M | N')
    strictEqual(fact(kit.entity.moon, 'desc').vendor, true)
    strictEqual(fact(kit.feature.netsim, 'title').raw, kit.feature.netsim.title)
    const own = Object.values(fact(kit, 'option'))
      .filter((rec: any) => 'netsim' === rec.feature && undefined !== rec.default) as any[]
    ok(0 < own.length)
    for (const rec of own) {
      ok(null != fact(kit.feature.netsim, 'option')[rec.path.slice('feature.netsim.'.length)].value, rec.path)
    }
  })

  test('a field description escapes beside the kit, keyed by entity and field', () => {
    const kit = applyFacts({ main: { [KIT]: { entity: { moon: { name: 'moon', fields: {
      size: { n: 'size', sh: 'In km | miles, $$name$$\nor [see](guide.md)' },
      mass: { n: 'mass' },
    } } } } } }).main[KIT]
    const field = fact(kit, 'field')
    deepStrictEqual(Object.keys(field.moon), ['size'])
    strictEqual(field.moon.size.desc.cell, 'In km \\| miles, $&#36;name$&#36;<br>or see')
    strictEqual(field.moon.size.desc.inline, 'In km | miles, $&#36;name$&#36; or see')
    strictEqual(kit.entity.moon.fields.size.fact, undefined, 'the field itself carries no fact')
    deepStrictEqual(fact(applyFacts({ main: { [KIT]: {} } }).main[KIT], 'field'), {})
  })

  test('a feature option escapes its default and its type', () => {
    const f = applyFacts({ main: { [KIT]: { feature: { f: { name: 'f', title: 'F', config: {
      options: { sep: '|', tick: 'a`b' },
      optspec: { sep: '`$STRING`', cb: ['`$NOF`', { min: 1 }, '`$NUMBER`', '`$MAP`'] },
    } } } } } }).main[KIT].feature.f
    const option = fact(f, 'option')
    deepStrictEqual(Object.keys(option).sort(), ['cb', 'sep', 'tick'])
    strictEqual(option.sep.value.codecell, "`'\\|'`")
    strictEqual(option.tick.value.codecell, "`` 'a`b' ``")
    strictEqual(option.cb.type.cell, 'number \\| map')
    strictEqual(option.sep.type, undefined)
  })

  test('a feature option goes by the name a caller sets, and a secret one shows its type alone', () => {
    const kit = applyFacts({ main: { [KIT]: {
      feature: { f: { name: 'f', title: 'F', config: { options: { maxSize: 5, key: 'not-printed-1', old: 1 } },
        option: { maxSize: { name: 'size.max' } } } },
      option: { 'feature.f.key': { secret: true }, 'feature.f.old': { active: false } },
    } } }).main[KIT]
    const option = fact(kit.feature.f, 'option')
    deepStrictEqual(Object.keys(option).sort(), ['key', 'size.max'])
    strictEqual(option['size.max'].value.raw, '5')
    deepStrictEqual(Object.keys(option.key), ['type'])
    strictEqual(option.key.type.raw, 'string')
  })
})


// The spec's auth alone, the project's config over it, Basic in and out of the
// header, and a project that suppresses auth outright.
const API_AUTH = API_MODEL.replace('auth: false', 'auth: true')

const AUTH_STATES: [string, string, string?][] = [
  ['public', ''],
  ['bearer, renamed, no prefix',
    "main: kit: config: auth: { active: true, prefix: '', in: 'HEADER', name: 'X-Api-Key' }"],
  ['basic in the header', BASIC_TEMPLATED],
  ['basic in the query', BASIC_QUERY],
  ['basic, suppressed', "main: kit: config: auth: { active: false, basic: true, prefix: 'Basic' }"],
  ['spec http basic', "main: kit: info: security: { type: 'http', prefix: 'Basic' }", API_AUTH],
  ['spec cookie key', "main: kit: info: security: { type: 'apiKey', in: 'cookie', name: 'session' }", API_AUTH],
  ['basic while the spec declares no auth', "main: kit: config: auth: { basic: true, in: 'header' }"],
]

// The options each state's scheme authenticates with: what construction is
// refused without, in a project that requires its credential.
const NEEDS: Record<string, string[]> = {
  'public': [],
  'bearer, renamed, no prefix': ['apikey'],
  'basic in the header': ['username', 'password'],
  'basic in the query': ['apikey'],
  'basic, suppressed': [],
  'spec http basic': ['username', 'password'],
  'spec cookie key': [],
  'basic while the spec declares no auth': [],
}

// Each state's kind, and the record each of its slots reads. Basic joins user
// and password in the header, so Basic placed elsewhere sends a key.
const KEY = { kind: 'apikey', slot: { key: 'apikey' } }
const BASIC = { kind: 'basic', slot: { user: 'username', pass: 'password' } }
const NONE = { kind: '', slot: {} }
const KINDS: Record<string, { kind: string, slot: Record<string, string> }> = {
  'public': NONE,
  'bearer, renamed, no prefix': KEY,
  'basic in the header': BASIC,
  'basic in the query': KEY,
  'basic, suppressed': NONE,
  'spec http basic': BASIC,
  'spec cookie key': KEY,
  'basic while the spec declares no auth': NONE,
}


describe('auth, server and environment facts', () => {

  test('auth: each part equals the code it is computed for, in every auth state', () => {
    for (const [label, extra, api] of AUTH_STATES) {
      for (const required of [false, true]) {
        const model = makeModel(['ts'], undefined,
          extra + (required ? '\nmain: kit: config: auth: required: true\n' : ''), undefined, undefined, api)
        const auth = fact(model.main[KIT], 'auth')
        const basic = isHttpBasicAuth(model)
        const where = resolveAuthIn(model)
        const suppressed = isAuthSuppressed(model)
        deepStrictEqual(auth, {
          apikey: isAuthActive(model),
          suppressed,
          basic,
          in: where,
          name: resolveAuthName(model),
          prefix: resolveAuthPrefix(model),
          secret: basic && 'header' === where && !suppressed,
          required: required && !suppressed,
          takes: 0 < NEEDS[label].length,
          ...KINDS[label],
          needs: NEEDS[label],
          credential: required ? NEEDS[label] : [],
          refuses: required && 0 < NEEDS[label].length,
          renamed: [],
          dropped: [],
          unchosen: [],
        }, label + (required ? ', required' : ''))
      }
    }
  })

  test('auth: every PrepareAuth composes a Basic secret exactly when the fact says so', async () => {
    const langs = Fs.readdirSync(Path.join(STAGE, '.sdk', 'dist', 'cmp')).filter((lang: string) =>
      Fs.existsSync(Path.join(STAGE, '.sdk', 'dist', 'cmp', lang, `PrepareAuth_${lang}.js`))).sort()
    strictEqual(langs.length, 20, 'every SDK target has a PrepareAuth')

    const out: Record<string, Set<string>>[] = []
    const secrets: boolean[] = []
    for (const [, extra, api] of AUTH_STATES) {
      const model = makeModel(langs, undefined, extra, undefined, undefined, api)
      model.const = { name: model.name, year: 2026 }
      names(model.const, model.name)
      names(model, model.name)
      secrets.push(fact(model.main[KIT], 'auth').secret)

      const texts: Record<string, Set<string>> = {}
      for (const lang of langs) {
        const { PrepareAuth } = require(Path.join(STAGE, '.sdk', 'dist', 'cmp', lang, `PrepareAuth_${lang}.js`))
        const { fs, vol } = memfs({})
        await Jostraca().generate({ fs: () => fs, folder: '/x', model }, () => {
          Project({ folder: 'p' }, () => PrepareAuth({ target: model.main[KIT].target[lang] }))
        })
        texts[lang] = new Set(Object.values(vol.toJSON()).join('\n').match(/[A-Za-z_][A-Za-z0-9_]*/g))
      }
      out.push(texts)
    }
    deepStrictEqual(secrets.slice(0, 3), [false, false, true], 'public, bearer and Basic are the references')

    // The Basic branch's own words: what the Basic render writes and neither the
    // public nor the bearer one does. A comment's mention of base64 is not one.
    for (const lang of langs) {
      const marks = [...out[2][lang]].filter((w: string) => /64|secret/i.test(w) &&
        !out[0][lang].has(w) && !out[1][lang].has(w))
      ok(0 < marks.length, lang + ' has a Basic branch of its own')
      AUTH_STATES.forEach(([label], i) => strictEqual(marks.every((w: string) => out[i][lang].has(w)),
        secrets[i], `${lang}, ${label}`))
    }
  })

  test('server: equals serverVariables, in its order, over templated URLs', () => {
    const urls = [
      BASIC_TEMPLATED,
      "main: kit: info: servers: [{ url: 'https://api.test/{v}/{w}/{v}', variables: { w: { default: 'x', description: 'W' } } }]",
      "main: kit: info: servers: [{ url: '{base}', variables: { base: { description: 'The base URL.' } } }]",
      "main: kit: info: servers: [{ url: 'https://api.test', variables: { spare: { default: '' }, 'a.b': { default: '' } } }]",
      "main: kit: info: servers: [{ url: 'https://{edge-zone}.{a+b}.test/{c}', variables: { 'edge-zone': { default: '' }, 'a+b': {}, c: {} } }]",
      "main: kit: info: servers: [{ url: 'https://{a.b}.test/{c}' }]",
      '',
    ]
    for (const extra of urls) {
      const model = makeModel(['ts'], undefined, extra)
      deepStrictEqual(fact(model.main[KIT], 'server'), serverVariables(model), extra)
    }
  })

  test('env: the names equal envToken\'s and serverVarEnv\'s', () => {
    for (const name of ['demo', 'voxgig-solardemo', 'api.v2-x', 'user2fa', '9lives']) {
      const model = makeModel(['ts'], name, BASIC_TEMPLATED +
        'main: kit: entity: { pre_2fa: { name: "pre_2fa" }, "x-y": { name: "x-y" } }')
      const env = fact(model.main[KIT], 'env')
      const prefix = envName(model)
      deepStrictEqual(env, {
        prefix,
        apikey: prefix + '_APIKEY',
        secret: prefix + '_SECRET',
        base: prefix + '_BASE',
        live: prefix + '_TEST_LIVE',
        server: Object.fromEntries(serverVariables(model).map((v: any) => [v.name, serverVarEnv(prefix, v.name)])),
        entid: Object.fromEntries(Object.keys(model.main[KIT].entity).map((e: string) =>
          [e, `${prefix}_TEST_${envToken(e)}_ENTID`])),
      }, name)
    }
  })
})


// Every scheme a client can choose: the primary, and each alternative one
// credential meets, as apidef records them.
describe('security scheme facts', () => {

  // PayConex asked for the refusal, so its project requires the credential.
  const REQUIRED = '\nmain: kit: config: auth: required: true\n'

  function payconex(extra = REQUIRED) {
    const model = makeModel(['ts', 'go'], undefined, PAYCONEX_MODEL + extra, ['test', 'log', 'hmac'],
      undefined, API_AUTH)
    model.const = { name: model.name, year: 2026 }
    names(model.const, model.name)
    return model
  }

  const BASIC_ALTERNATIVE = {
    scheme: 'basicAuth', primary: false, kind: 'basic', in: 'header', name: 'Authorization',
    prefix: 'Basic', slot: { user: 'username', pass: 'password' }, needs: ['username', 'password'],
    credential: ['username', 'password'],
  }

  test('schemes: an hmac primary compiles its format once, beside its Basic alternative', () => {
    const kit = payconex().main[KIT]
    deepStrictEqual(fact(kit, 'schemes'), [{
      scheme: 'hmac', primary: true, kind: 'hmac', in: 'header', name: 'Authorization',
      prefix: 'Bearer', slot: { id: 'key.id', secret: 'key.secret' }, needs: ['key.id', 'key.secret'],
      credential: ['key.id', 'key.secret'], hmac: PAYCONEX_FORMAT,
    }, BASIC_ALTERNATIVE])
    deepStrictEqual(fact(kit, 'servers').map((s: any) => [s.name, s.scheme]),
      [['prod', 'hmac'], ['cert', 'basicAuth']])
    strictEqual(fact(kit, 'auth').secret, true)
    strictEqual(fact(kit, 'auth').required, true)
    deepStrictEqual(fact(kit, 'auth').credential, ['key.id', 'key.secret'])
  })

  test('schemes: a project that does not require its credential is refused without none', () => {
    const kit = payconex('').main[KIT]
    strictEqual(fact(kit, 'auth').required, false)
    deepStrictEqual(fact(kit, 'auth').needs, ['key.id', 'key.secret'])
    deepStrictEqual(fact(kit, 'auth').credential, [])
    deepStrictEqual(fact(kit, 'schemes').map((s: any) => [s.scheme, s.needs, s.credential]), [
      ['hmac', ['key.id', 'key.secret'], []], ['basicAuth', ['username', 'password'], []]])

    const off = payconex(REQUIRED + 'main: kit: config: auth: active: false\n').main[KIT]
    strictEqual(fact(off, 'auth').required, false)
    deepStrictEqual(fact(off, 'auth').credential, [])
  })

  test('config: every target carries the schemes a client chooses between', () => {
    const needs = ['key.id', 'key.secret']
    const pair = ['username', 'password']
    const basic = (required: boolean) => ({
      name: 'basicAuth', kind: 'basic', slot: { user: 'username', pass: 'password' },
      credential: required ? pair : [], needs: pair,
      auth: { prefix: 'Basic', in: 'header', name: 'Authorization' },
    })
    for (const [extra, credential] of [[REQUIRED, needs], ['', []]] as [string, string[]][]) {
      const model = payconex(extra)
      for (const target of ['ts', 'go']) {
        const def = configDefinition(model, target).def
        deepStrictEqual(def.schemes, [{ ...PAYCONEX_SCHEME, credential, needs },
          basic(0 < credential.length)], target)
        deepStrictEqual(def.credential, 0 === credential.length ? undefined : credential, target)
        deepStrictEqual(def.needs, needs, target)
        deepStrictEqual(def.servers.map((s: any) => s.scheme), ['hmac', 'basicAuth'], target)
        strictEqual(def.feature.hmac.transport, 'sign', target)
      }
    }
  })

  test('optdoc: the scheme option is listed where there is a choice, the seam where a scheme signs', () => {
    const listed = (model: any, ids: string[]) => Object.fromEntries(
      ['auth.scheme', ...ids, 'system.now', 'system.nonce']
        .map((name) => [name, fact(model.main[KIT], 'optdoc')[name]?.listed ?? null]))
    for (const extra of [REQUIRED, '']) {
      deepStrictEqual(listed(payconex(extra), ['key.secret', 'password']), {
        'auth.scheme': true, 'key.secret': true, password: true, 'system.now': true, 'system.nonce': true,
      })
    }
    deepStrictEqual(listed(makeModel(['ts'], undefined,
      "main: kit: info: security: { scheme: 'bearerAuth', type: 'http', prefix: 'Bearer' }",
      undefined, undefined, API_AUTH), ['token', 'password']), {
      'auth.scheme': false, token: true, password: null, 'system.now': false, 'system.nonce': false,
    })
    // The password a Basic alternative takes is listed whether or not construction needs it.
    deepStrictEqual(listed(makeModel(['ts'], undefined,
      "main: kit: info: security: { scheme: 'bearerAuth', type: 'http', prefix: 'Bearer', alternatives: " +
      "[[ { scheme: 'basicAuth', type: 'http', in: 'header', name: 'Authorization', prefix: 'Basic' } ]] }",
      undefined, undefined, API_AUTH), ['token', 'password']), {
      'auth.scheme': true, token: true, password: true, 'system.now': false, 'system.nonce': false,
    })
  })

  test('a signer lacking a scheme\'s digest is warned about once per run, naming each target', () => {
    const warns: any[] = []
    const log = { warn: (e: any) => warns.push(e) }
    const model = makeModel(['ts', 'rust', 'c'], undefined, PAYCONEX_MODEL, ['test', 'log', 'hmac'],
      undefined, API_AUTH)
    deepStrictEqual(warnUnsignedDigests(model, log), [])
    strictEqual(warns.length, 0)

    model.main[KIT].info.security.hmac.body.digest = 'sha512'
    applyFacts(model)
    deepStrictEqual(warnUnsignedDigests(model, log), [
      { target: 'c', scheme: 'hmac', digest: 'sha512' },
      { target: 'rust', scheme: 'hmac', digest: 'sha512' },
    ])
    strictEqual(warns.length, 1)
    strictEqual(warns[0].point, 'hmac-digest-unsigned')
    for (const part of ['c lacks sha512', 'rust lacks sha512', 'refuses that scheme at construction']) {
      ok(warns[0].note.includes(part), warns[0].note)
    }
    ok(!/\bts lacks\b/.test(warns[0].note), 'ts carries both digests: ' + warns[0].note)
  })

  // Each case edits the compiled model and runs the pass again, as the pass
  // meets a model no apidef schema checked.
  function refused(edit: (info: any) => void, why: RegExp) {
    const model = payconex()
    edit(model.main[KIT].info)
    throws(() => applyFacts(model), why)
  }

  function payconex9(extra = REQUIRED) {
    const model = makeModel(['ts', 'go'], undefined, PAYCONEX_MODEL_9 + extra, ['test', 'log', 'hmac'],
      undefined, API_AUTH)
    model.const = { name: model.name, year: 2026 }
    names(model.const, model.name)
    return model
  }

  test('a model in apidef 9\'s shape gives the facts and config of its apidef 8 twin', () => {
    for (const extra of [REQUIRED, '']) {
      const eight = payconex(extra)
      const nine = payconex9(extra)
      for (const name of ['schemes', 'servers', 'auth', 'optdoc']) {
        deepStrictEqual(fact(nine.main[KIT], name), fact(eight.main[KIT], name), name)
      }
      for (const target of ['ts', 'go']) {
        deepStrictEqual(configDefinition(nine, target).def, configDefinition(eight, target).def, target)
      }
    }
  })

  test('a server naming a set sends it, and is warned about for a client that sends one scheme', () => {
    const model = payconex9()
    model.main[KIT].info.requirement.push(['basicAuth', 'hmac'])
    model.main[KIT].info.servers[0].scheme = 'hmac+basicAuth'
    applyFacts(model)
    deepStrictEqual(fact(model.main[KIT], 'servers').map((s: any) => [s.name, s.scheme, s.set]),
      [['prod', '', 'basicAuth+hmac'], ['cert', 'basicAuth', 'basicAuth']])
    deepStrictEqual(configDefinition(model, 'ts').def.servers.map((s: any) => [s.scheme, s.set]),
      [[undefined, 'basicAuth+hmac'], ['basicAuth', 'basicAuth']])
    const warns: any[] = []
    deepStrictEqual(warnServerSets(model, { warn: (e: any) => warns.push(e) }),
      ['server "prod" defaults to the set "basicAuth+hmac"'])
    strictEqual(warns.length, 1)
    strictEqual(warns[0].point, 'server-scheme-set')
    ok(warns[0].note.includes('one scheme per server'), warns[0].note)
    deepStrictEqual(warnServerSets(payconex9(), { warn: (e: any) => warns.push(e) }), [])
    strictEqual(warns.length, 1)
  })

  // 5.1.0 took each of these: a join of declared schemes, the primary where
  // it opens a set of several, and a scheme a dropped set holds alone.
  test('a server naming what 5.1.0 took and no set holds chooses none, and is warned of', () => {
    const warned = (edit: (info: any) => void, servers: string[][], unchosen: any[]) => {
      const model = payconex9()
      edit(model.main[KIT].info)
      applyFacts(model)
      deepStrictEqual(fact(model.main[KIT], 'servers').map((s: any) => [s.name, s.scheme, s.set]), servers)
      deepStrictEqual(fact(model.main[KIT], 'auth').unchosen, unchosen)
      const warns: any[] = []
      warnServerSets(model, { warn: (e: any) => warns.push(e) })
      deepStrictEqual(warns.map((w) => w.point), ['server-scheme-unchosen'])
      ok(warns[0].note.includes('server "' + unchosen[0].server + '" defaults to "' +
        unchosen[0].scheme + '"'), warns[0].note)
    }
    warned((info) => { info.servers[0].scheme = 'hmac+basicAuth' },
      [['prod', '', ''], ['cert', 'basicAuth', 'basicAuth']], [{ server: 'prod', scheme: 'hmac+basicAuth' }])
    warned((info) => {
      info.requirement = [['hmac', 'basicAuth']]
      info.servers[1].scheme = ''
    }, [['prod', 'hmac', ''], ['cert', '', '']], [{ server: 'prod', scheme: 'hmac' }])
    // `x+y` is also the pair's name, so its own set is dropped, and the
    // server that names the scheme does not choose the pair.
    warned((info) => {
      const key = (name: string) => ({ type: 'apiKey', in: 'header', name, prefix: '' })
      Object.assign(info.scheme, { 'x+y': key('X-XY'), x: key('X-X'), y: key('X-Y') })
      info.requirement.push(['x+y'], ['x', 'y'])
      info.servers[1].scheme = 'x+y'
    }, [['prod', 'hmac', 'hmac'], ['cert', '', '']], [{ server: 'cert', scheme: 'x+y' }])
  })

  test('a server naming the scheme 5.1.0 took as primary, in a set now dropped, chooses none', () => {
    const model = payconex9()
    const kit = model.main[KIT]
    const oauth = { type: 'oauth2', in: 'header', name: 'Authorization', prefix: 'Bearer',
      exchange: { grant: 'client_credentials', url: 'https://vault.example.com/oauth/token' } }
    Object.assign(kit.info.scheme, { o1: oauth, o2: oauth })
    kit.info.requirement.unshift(['o1', 'o2'])
    kit.info.servers[1].scheme = 'o1'
    applyFacts(model)
    deepStrictEqual(fact(kit, 'servers').map((s: any) => [s.name, s.scheme, s.set]),
      [['prod', 'hmac', 'hmac'], ['cert', '', '']])
    deepStrictEqual(fact(kit, 'auth').unchosen, [{ server: 'cert', scheme: 'o1' }])
  })

  test('a server naming a scheme whose name holds + chooses the set that holds it alone', () => {
    const model = payconex9()
    model.main[KIT].info.scheme['x+y'] = { type: 'apiKey', in: 'header', name: 'X-XY', prefix: '' }
    model.main[KIT].info.requirement.push(['x+y'])
    model.main[KIT].info.servers[1].scheme = 'x+y'
    applyFacts(model)
    deepStrictEqual(fact(model.main[KIT], 'servers').map((s: any) => [s.name, s.scheme, s.set]),
      [['prod', 'hmac', 'hmac'], ['cert', 'x+y', 'x+y']])
    deepStrictEqual(fact(model.main[KIT], 'auth').unchosen, [])
  })

  test('a server naming a scheme no set holds alone fails, naming the sets', () => {
    const model = payconex9()
    model.main[KIT].info.requirement = [['hmac'], ['basicAuth', 'hmac']]
    model.main[KIT].info.servers[1].scheme = 'basicAuth'
    throws(() => applyFacts(model),
      /Server "cert" uses the security scheme "basicAuth", which no set of the API holds alone: its sets are hmac, basicAuth\+hmac\./)
  })

  test('a server naming a set that holds an undeclared scheme fails', () => {
    refused((info) => { info.servers[0].scheme = 'hmac+oauth' },
      /Server "prod" uses the security scheme "hmac\+oauth", which the API does not declare/)
  })

  test('a server naming a scheme the API does not declare fails, naming both', () => {
    refused((info) => { info.servers[0].scheme = 'oauth' },
      /Server "prod" uses the security scheme "oauth", which the API does not declare: it declares hmac, basicAuth/)
  })

  test('an hmac format no target could sign with fails, saying why', () => {
    const cases: [(hmac: any) => void, RegExp][] = [
      [(h) => { h.value = 'Hmac {id} {sig}' }, /names \{sig\} in its `value` template; the tokens are \{method\}/],
      [(h) => { h.value = 'Hmac {id}' }, /must send \{signature\} in its `value` template and cannot sign it/],
      [(h) => { h.sign = '{method} {signature}' }, /must send \{signature\} in its `value` template/],
      [(h) => { h.sign = '{method {path}' }, /whose braces do not pair/],
      [(h) => { h.digest = 'md5' }, /declares "md5" where it takes one of sha256, sha512/],
      [(h) => { h.nonce = { bytes: 0, output: 'hex' } }, /declares a nonce of 0 bytes/],
      [(h) => { delete h.header }, /declares no `header` to send its signature in/],
    ]
    for (const [edit, why] of cases) {
      refused((info) => edit(info.security.hmac), why)
    }
  })
})


describe('target, entity and project facts', () => {

  test('dir and sdkrel follow the place', () => {
    const target = makeModel(['ts', 'go', 'py'], undefined, [
      'main: kit: phase: top: active: false',
      'main: kit: target: ts: output: root: true',
      "main: kit: target: py: output: { path: '../py-sdk', sdkrel: '../sdk' }",
    ].join('\n')).main[KIT].target
    deepStrictEqual(Object.fromEntries(['ts', 'go', 'py'].map((t) =>
      [t, [fact(target[t], 'dir'), fact(target[t], 'sdkrel')]])),
    { ts: ['.', '.'], go: ['go', '..'], py: ['../py-sdk', '../sdk'] })
  })

  test('external: each active target placed in another repository, with that repository', () => {
    const kit = makeModel(['ts', 'go', 'go-cli', 'py', 'rb'], undefined, [
      "main: kit: target: 'go-cli': output: { path: '../acme-cli', repo: 'acme/demo-cli' }",
      "main: kit: target: py: output: path: '../acme-py'",
      "main: kit: target: rb: output: { path: '../acme-rb', repo: 'acme/demo-rb' }",
      'main: kit: target: rb: active: false',
      'main: kit: target: go: output: root: true',
    ].join('\n')).main[KIT]
    deepStrictEqual(fact(kit, 'external'), [
      { name: 'go-cli', title: 'Go CLI', surface: 'cli', term: { word: 'CLI', noun: 'CLI' },
        dir: '../acme-cli', url: 'https://github.com/acme/demo-cli' },
      { name: 'py', title: 'Python', surface: 'sdk', term: { word: 'SDK', noun: 'SDK' },
        dir: '../acme-py', url: '' },
    ])

    const hosted = makeModel(['ts'], undefined, [
      "main: kit: repo: host: 'gitlab.com'",
      "main: kit: target: ts: output: { path: '../acme-ts', repo: 'acme/demo-ts' }",
    ].join('\n')).main[KIT]
    deepStrictEqual(fact(hosted, 'external').map((t: any) => t.url), ['https://gitlab.com/acme/demo-ts'])

    deepStrictEqual(fact(makeModel(['ts', 'go']).main[KIT], 'external'), [])
  })

  test('tag: the one npm package, or the ts one, is tagged v; every other target by name', () => {
    const tags = (targets: string[], extra: string) => {
      const target = makeModel(targets, undefined, extra).main[KIT].target
      return Object.fromEntries(targets.map((t) => [t, fact(target[t], 'tag')]))
    }
    deepStrictEqual(tags(['ts', 'js', 'go'], ''), { ts: 'v', js: 'js/v', go: 'go/v' })
    deepStrictEqual(tags(['js', 'go'], ''), { js: 'v', go: 'go/v' })
    deepStrictEqual(tags(['ts', 'js'], "main: kit: target: ts: publish: registry: state: 'inactive'"),
      { ts: 'ts/v', js: 'v' })
  })

  test('ops: an entity\'s canonical operations, in canonical order, none to fall back on', () => {
    const ops = fact(makeModel(['ts'], undefined, [
      'main: kit: entity: planet: op: update: active: false',
      'main: kit: entity: bare: { name: "bare" }',
    ].join('\n')).main[KIT], 'ops')
    deepStrictEqual(ops.planet, ['list', 'load', 'create', 'patch', 'remove'])
    deepStrictEqual(ops.bare, [])
  })

  test('sharedOps: every active entity has the same operations', () => {
    const shared = (extra: string) => fact(makeModel(['ts'], undefined, extra).main[KIT], 'sharedOps')
    const entities = Object.keys(makeModel([]).main[KIT].entity)
    const only = (...keep: string[]) => entities.filter((e: string) => !keep.includes(e))
      .map((e: string) => `main: kit: entity: ${e}: active: false`).join('\n')
    strictEqual(shared(''), false)
    strictEqual(shared(only('planet')), true)
    strictEqual(shared(only('history', 'record', 'utility')), true)
    strictEqual(shared(only('history', 'ambient')), false)
    strictEqual(shared(only()), false)
  })

  test('deepObject: where an active call declares the style', () => {
    const styled = (extra: string) => fact(makeModel(['ts'], undefined, extra).main[KIT], 'deepObject')
    deepStrictEqual(styled(''), { query: false, field: false })
    deepStrictEqual(styled(DEEP_MODEL), { query: false, field: true })
    const off = (at: string) => '\nmain: kit: entity: parcel: ' + at
    deepStrictEqual(styled(DEEP_MODEL + off('active: false')), { query: false, field: false })
    deepStrictEqual(styled(DEEP_MODEL + off('op: create: active: false')), { query: false, field: true })
    deepStrictEqual(styled(DEEP_MODEL + off('op: create: active: false') + off('op: update: active: false')),
      { query: false, field: false })
    const query = 'main: kit: entity: planet: op: list: points: [{ g: query: ' +
      '[{ k: "query", n: "range", or: "range", r: false, t: "`$MAP`", style: "deepObject" }] }]'
    deepStrictEqual(styled(query), { query: true, field: false })
    deepStrictEqual(styled(query.replace('style:', 'a: false, style:')), { query: false, field: false })
  })

  test('package: the JVM and Python package names of the project', () => {
    for (const [name, origin, jvm, py] of [
      ['demo', '', 'voxgig.demosdk', 'demo_sdk'],
      ['voxgig-solardemo', 'acme-sdk', 'acme.voxgigsolardemosdk', 'voxgigsolardemo_sdk'],
    ]) {
      const model = makeModel(['java', 'py'], name, '' === origin ? '' : `origin: '${origin}'`)
      deepStrictEqual(fact(model.main[KIT], 'package'), { jvm, py }, name)
    }
  })

  test('option: a resolved record per option, keyed by id, and the spec they assemble', () => {
    const model = makeModel(['ts'], undefined, BASIC_TEMPLATED)
    const records = fact(model.main[KIT], 'option')
    const paths = Object.fromEntries(Object.values(records)
      .filter((r: any) => r.active && null == r.feature).map((r: any) => [r.name, r.path]))
    deepStrictEqual(
      [paths.password, paths['path.prefix'], paths['limit.buffer'], paths['server.name']],
      ['password', 'path.prefix', 'limit.buffer', 'server.name'])
    deepStrictEqual(Object.keys(fact(model.main[KIT], 'optspec')),
      [...new Set(Object.values(paths).map((p: any) => p.split('.')[0]))]
        .filter((p) => 'feature' !== p).sort().concat('feature'))
  })

  test('the pass over 500 entities stays within seconds', () => {
    const model = makeModel(['ts', 'go', 'py', 'java', 'rb'])
    const planet = model.main[KIT].entity.planet
    for (let i = 0; i < 500; i++) {
      model.main[KIT].entity['planet' + i] = { ...JSON.parse(JSON.stringify(planet)), name: 'planet' + i }
    }
    const start = Date.now()
    applyFacts(model)
    const took = Date.now() - start
    ok(took < 20000, `took ${took} ms`)
    strictEqual(Object.keys(fact(model.main[KIT], 'env').entid).length, 507)
  })
})
