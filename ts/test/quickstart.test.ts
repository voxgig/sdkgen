import { test, describe, before } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { applyFacts, fact } from '../dist/sdkgen'

import {
  BASIC_TEMPLATED, CRUD_MODEL, DOC_MODELS, SCAFFOLD, docsRoot, generateFiles, makeModel,
} from './generateharness'


// What a quick start shows of the credential, in the shapes the real
// definitions of test/authshape.test.ts do not have: a scheme that sends a
// secret beside the key, and calls that differ between the root README's
// quick start and a target README's.
const KIT = 'kit'
const TARGETS = Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp'))
  .filter((t: string) => Fs.existsSync(Path.join(SCAFFOLD, 'src', 'cmp', t, `ReadmeQuick_${t}.ts`))).sort()

// Planet first, with a satellite nested in it.
const NESTED = DOC_MODELS.find(([name]: [string, string | undefined]) => 'nested' === name)![1]!
const KEY_HEADER = "main: kit: config: auth: { active: true, prefix: '', in: 'header', name: 'X-Key' }\n"
const REQUIRED = 'main: kit: config: auth: required: true\n'
const SAID = /need no credential|does not say which calls need it/g
const COOKIE = "main: kit: config: auth: { active: true, prefix: '', in: 'cookie', name: 'sid' }\n"
const OAUTH = "main: kit: config: auth: active: true\nmain: kit: info: security: { type: 'oauth2' }\n"
const OWN_WORDS = "main: kit: quickdoc: optional: 'No call here needs {credential}.'\n"


// Sets what each point's definition says of its credential, then the facts again.
function saying(model: any, cr: (entity: string, op: string) => string): any {
  for (const [ename, entity] of Object.entries(model.main[KIT].entity) as [string, any][]) {
    for (const [opname, op] of Object.entries(entity.op ?? {}) as [string, any][]) {
      for (const pt of Object.values(op?.points ?? {}) as any[]) {
        pt.cr = cr(ename, opname)
      }
    }
  }
  return applyFacts(model)
}

function section(doc: string, heading: string): string {
  const at = doc.indexOf('\n' + heading + '\n')
  ok(-1 < at, 'no "' + heading + '"')
  const rest = doc.slice(at + 1)
  const next = rest.indexOf('\n## ', heading.length)
  return -1 === next ? rest : rest.slice(0, next)
}

// The root README's quick starts and each target README's tutorial.
function quickStarts(files: Record<string, string>): { top: string, readme: Record<string, string> } {
  const root = files['README.md']
  return {
    top: section(root, '## Quickstart') + section(root, '## Quickstart in other languages') +
      section(root, '## Entities, not endpoints'),
    readme: Object.fromEntries(TARGETS.map((t: string) =>
      [t, section(files[t + '/README.md'], '## Tutorial: your first API call')])),
  }
}

const READS = ['list', 'load']


describe('a quick start shows the key its calls need: hand-built models', () => {
  const files: Record<string, Record<string, string>> = {}
  const model: Record<string, any> = {}

  before(async () => {
    const make = (extra: string, cr: (entity: string, op: string) => string) =>
      saying(makeModel(TARGETS, undefined, extra, ['test']), cr)
    model.basic = make(BASIC_TEMPLATED, () => 'optional')
    model.basicRequired = make(BASIC_TEMPLATED + REQUIRED, () => 'optional')
    model.worded = make(BASIC_TEMPLATED + OWN_WORDS, () => 'optional')
    model.cookie = make(COOKIE, () => 'none')
    model.oauth = make(OAUTH, () => 'none')
    model.writes = make(CRUD_MODEL + KEY_HEADER, (_e, op) => READS.includes(op) ? 'none' : 'required')
    model.nested = make(NESTED + KEY_HEADER,
      (entity) => 'satellite' === entity ? 'required' : 'none')
    for (const name of Object.keys(model)) {
      files[name] = await generateFiles(model[name], docsRoot({ nodes: [] }))
    }
  })

  test('every SDK target has a quick start here', () => {
    strictEqual(TARGETS.length, 20, TARGETS.join(' '))
  })

  test('Basic whose calls need no credential: neither the key nor the secret, and the ' +
    'sentence names both options', () => {
    const quick = fact(model.basic.main[KIT], 'quick')
    deepStrictEqual([quick.top.key, quick.top.note, quick.readme.key, quick.readme.note],
      [false, 'optional', false, 'optional'])
    const env = fact(model.basic.main[KIT], 'env')
    const shown = quickStarts(files.basic)
    const said = 'The calls shown here need no credential, though the API also accepts one, ' +
      'as the `apikey` and `secret` options.'
    for (const text of [shown.top, ...Object.values(shown.readme)]) {
      ok(!text.includes(env.apikey) && !text.includes(env.secret), text)
    }
    ok(!shown.top.includes('apikey:') && !shown.top.includes('secret:'), shown.top)
    ok(section(files.basic['README.md'], '## Quickstart').includes('\n' + said + '\n'))
    for (const t of TARGETS) {
      ok(shown.readme[t].includes(' ' + said + '\n'), t + ':\n' + shown.readme[t])
    }
  })

  test('a project\'s own sentence replaces the base wording', () => {
    const said = 'No call here needs the `apikey` and `secret` options.'
    ok(section(files.worded['README.md'], '## Quickstart').includes('\n' + said + '\n'))
    for (const t of TARGETS) {
      ok(quickStarts(files.worded).readme[t].includes(' ' + said + '\n'), t)
    }
    strictEqual((files.worded['README.md'].match(SAID) ?? []).length, 0)
  })

  test('Basic where the project requires the credential: the key and the secret, and no sentence', () => {
    const env = fact(model.basicRequired.main[KIT], 'env')
    const shown = quickStarts(files.basicRequired)
    for (const [t, text] of Object.entries(shown.readme)) {
      ok(text.includes(env.apikey) && text.includes(env.secret), t + ':\n' + text)
      strictEqual((text.match(SAID) ?? []).length, 0, t)
    }
    ok(shown.top.includes(env.apikey) && shown.top.includes(env.secret))
    strictEqual((files.basicRequired['README.md'].match(SAID) ?? []).length, 0)
  })

  test('open reads and keyed writes: the root quick start reads without the key, and a ' +
    'target README, whose client also writes, shows it', () => {
    const quick = fact(model.writes.main[KIT], 'quick')
    deepStrictEqual(quick.top.calls.map((c: any) => c.op + ':' + c.credential), ['list:none', 'load:none'])
    deepStrictEqual([quick.top.key, quick.top.note, quick.readme.key, quick.readme.note],
      [false, '', true, ''])
    const env = fact(model.writes.main[KIT], 'env').apikey
    const shown = quickStarts(files.writes)
    ok(!shown.top.includes(env), shown.top)
    const placement = 'The client sends the API key in the `X-Key` header.'
    ok(!files.writes['README.md'].includes(placement))
    for (const t of TARGETS) {
      ok(shown.readme[t].includes(env), t + ':\n' + shown.readme[t])
      ok(shown.readme[t].includes(' ' + placement + '\n'), t)
    }
    strictEqual((files.writes['README.md'].match(SAID) ?? []).length, 0)
  })

  for (const shape of ['cookie', 'oauth']) {
    test(shape + ', whose credential the client does not take at construction: the key shows ' +
      'as before, though no call needs it, and no sentence', () => {
      const quick = fact(model[shape].main[KIT], 'quick')
      deepStrictEqual([quick.top.credential, quick.top.key, quick.top.note, quick.readme.key],
        ['none', true, '', true])
      const env = fact(model[shape].main[KIT], 'env').apikey
      const shown = quickStarts(files[shape])
      ok(shown.top.includes(env), shown.top)
      for (const t of TARGETS) {
        ok(shown.readme[t].includes(env), t + ':\n' + shown.readme[t])
      }
      strictEqual((files[shape]['README.md'].match(SAID) ?? []).length, 0)
    })
  }

  test('a nested load the root quick start makes needs the key: the root quick start shows it', () => {
    const quick = fact(model.nested.main[KIT], 'quick')
    deepStrictEqual(quick.top.calls.map((c: any) => c.entity + '.' + c.op + ':' + c.credential),
      ['planet.list:none', 'planet.load:none', 'satellite.load:required'])
    strictEqual(quick.top.key, true)
    ok(quickStarts(files.nested).top.includes(fact(model.nested.main[KIT], 'env').apikey))
  })
})

