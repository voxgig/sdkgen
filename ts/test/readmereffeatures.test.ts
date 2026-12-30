
import { before, test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import { Jostraca, Project, Folder, File } from 'jostraca'
import { memfs } from 'memfs'

import { ReadmeRefFeatures } from '../dist/cmp/ReadmeRefFeatures'
import { applyFacts } from '../dist/helpers/facts'

import { bundledTargets, docsRoot, featureOptionRows, generateFiles, makeModel } from './generateharness'


// The slice of each feature model the REFERENCE notes read: transport and hooks.
const FEATURES: Record<string, any> = {
  test: { transport: 'base', hook: { PreRequest: { active: true } } },
  retry: { transport: 'wrap' },
  cache: { transport: 'wrap' },
  cost: { transport: 'wrap', hook: { PrePoint: { active: true }, PreDone: { active: true } } },
  log: { hook: { PrePoint: { active: true } } },
  audit: { hook: { PreDone: { active: true } } },
}

async function render(names: string[]): Promise<string> {
  const feature: any = {}
  for (const n of names) {
    feature[n] = {
      name: n, title: n + ' feature', active: true, config: { options: { active: false } },
      ...FEATURES[n],
    }
  }
  const model = applyFacts({ name: 'demo', main: { kit: { feature, target: { ts: { name: 'ts' } } } } })
  const quiet: any = { info() {}, debug() {}, warn() {}, error() {}, trace() {}, fatal() {} }
  quiet.child = () => quiet
  const { fs, vol } = memfs({})
  await Jostraca().generate({ fs: () => fs, folder: '/x', model, log: quiet }, () => {
    Project({ folder: 'p' }, () => Folder({ name: 'd' }, () => File({ name: 'out.md' }, () => {
      ReadmeRefFeatures({ target: { name: 'ts' } })
    })))
  })
  const json: any = vol.toJSON()
  return json[Object.keys(json).find((k) => k.endsWith('out.md'))!]
}

function section(out: string, name: string): string {
  const at = out.indexOf('#### `' + name + '`')
  const next = out.indexOf('\n#### ', at + 1)
  return out.slice(at, next < 0 ? undefined : next)
}


describe('REFERENCE feature notes', () => {

  test('the base transport is in no hooked list, and never said to skip the transport', async () => {
    const out = await render(['test', 'retry', 'cache', 'log', 'audit'])
    ok(out.includes('`log`, `audit` attach to pipeline hooks') ||
      out.includes('`audit`, `log` attach to pipeline hooks'), out)
    ok(!/`test`[^\n]*attach/.test(out), 'test listed as hooked')
    ok(!section(out, 'test').includes('not the transport'), section(out, 'test'))
    ok(section(out, 'test').includes('Installs the BASE transport'))
  })

  test('one wrapping feature makes no nesting claim', async () => {
    const out = await render(['retry', 'log'])
    ok(!out.includes('#### Ordering'))
    ok(!out.includes('order they nest'))
    ok(section(out, 'retry').includes('- Wraps the transport.\n'))
  })

  test('with no hooked feature there is no hooked sentence', async () => {
    const out = await render(['retry', 'cache'])
    ok(!/^ ?attach/m.test(out), out)
    ok(!out.includes('attach to pipeline hooks\nrather'))
  })

  test('the short-circuit example names a cache only where there is one', async () => {
    ok(!(await render(['retry', 'cost'])).includes('such as a cache'))
    ok((await render(['retry', 'cache'])).includes('such as a cache serving a hit'))
  })

  test('two wrapping features nest: the order sentence, in a code span, and the note', async () => {
    const out = await render(['retry', 'cache', 'log'])
    ok(out.includes('The array form of `feature` is significant'), out)
    ok(!out.includes('\\`'), 'an escaped backtick')
    ok(out.includes('#### Ordering'))
    ok(out.includes('`log` attaches to pipeline hooks'))
  })

  test('a wrapping feature that also hooks says so', async () => {
    const out = await render(['cost', 'retry'])
    ok(section(out, 'cost').includes('- Also attaches to pipeline hooks.'))
    ok(!section(out, 'retry').includes('Also attaches'))
  })
})


function documentedTargets(): string[] {
  const all: Record<string, any> = makeModel(bundledTargets(), undefined, '', []).main.kit.target
  return Object.keys(all).filter((t: string) => '' === all[t].consumes).sort()
}


describe('the feature option tables of each target', () => {

  // The config starts retry.count at 2, and gives jitter no value.
  test('print the type a project\'s record gives, and the default a client starts from', async () => {
    const targets = documentedTargets()
    const cells = async (extra: string) => {
      const files = await generateFiles(makeModel(targets, undefined, extra, ['test', 'log', 'retry']),
        docsRoot({ nodes: [] }))
      return targets.flatMap((target) => ['README.md', 'REFERENCE.md'].map((file) => {
        const rows = featureOptionRows(files[target + '/' + file], ['retry'])
        return [target + '/' + file, ...['jitter', 'count'].map((name) => rows.find((r) => name === r.name)?.cell)]
      }))
    }
    const each = (...said: string[]) => targets.flatMap((target) =>
      ['README.md', 'REFERENCE.md'].map((file) => [target + '/' + file, ...said]))
    deepStrictEqual(await cells(''), each('boolean', '`2`'))
    deepStrictEqual(await cells(`main: kit: option: {
  'feature.retry.jitter': type: '\`$STRING\`'
  'feature.retry.count': default: 5
}`), each('string', '`2`'))
    deepStrictEqual(await cells('main: kit: feature: retry: config: options: retries: 5'), each('boolean', '`5`'))
  })
})


describe('the activation example of each REFERENCE', () => {

  const FEATURES_IN = ['log', 'retry', 'test']
  let targets: string[] = []

  before(() => { targets = documentedTargets() })

  const documents = (extra: string) =>
    generateFiles(makeModel(targets, undefined, extra, FEATURES_IN), docsRoot({ nodes: [] }))

  // The text between the features table and what each feature does, by target.
  const examples = async (on: string[]): Promise<[string, string][]> => textIn(await documents(
    on.map((name) => `main: kit: feature: ${name}: config: options: active: true\n`).join('')))

  const textIn = (files: Record<string, string>): [string, string][] =>
    targets.map((target: string) => {
      const features = files[target + '/REFERENCE.md'].split('\n## Features\n')[1]
        .split('\n### Configuring features\n')[0]
      for (const name of FEATURES_IN) ok(features.includes('| `' + name + '` |'), target + ': no row for ' + name)
      return [target, features.slice(features.lastIndexOf(' |\n') + 3)]
    })

  test('switches on the features that start off, and no other', async () => {
    for (const [on, off] of [[[], FEATURES_IN], [['log'], ['retry', 'test']], [['retry', 'test'], ['log']]]) {
      for (const [target, text] of await examples(on)) {
        const code = /^\n\nFeatures are activated via the `feature` option:\n\n```\w+\n([^]*)\n```\n+$/.exec(text)?.[1]
        ok(null != code, target + ', ' + on + ' on: no example in: ' + text)
        deepStrictEqual(FEATURES_IN.filter((name) => new RegExp('\\b' + name + '\\b').test(code)), off, target + ':\n' + code)
        const counted = /"feature", cmap\((\d+),/.exec(code)?.[1]
        ok(null == counted ? 'c' !== target : off.length === Number(counted), target + ':\n' + code)
      }
    }
  })

  test('is left out where every feature starts on', async () => {
    deepStrictEqual((await examples(FEATURES_IN)).filter(([, text]) => '' !== text.trim()), [])
  })

  test('sets each switch where the project moved it, as every other text does', async () => {
    const files = await documents(`main: kit: option: {
  'feature.log.active': path: 'turn.log'
  'feature.retry.active': path: 'repeat'
}
`)
    for (const [target, text] of textIn(files)) {
      const code = /^\n\nFeatures are activated in the client options:\n\n```\w+\n([^]*)\n```\n+$/.exec(text)?.[1]
      ok(null != code, target + ': no example in: ' + text)
      deepStrictEqual(['feature', 'log', 'repeat', 'retry', 'test', 'turn']
        .filter((name) => new RegExp('\\b' + name + '\\b').test(code)),
        ['feature', 'log', 'repeat', 'test', 'turn'], target + ':\n' + code)
      for (const file of ['README.md', 'REFERENCE.md']) {
        const said = files[target + '/' + file]
        deepStrictEqual(['`feature.log.active`', '`feature.retry.active`', '`feature.test.active`',
          'Set `turn.log` to', 'Set `repeat` to', 'Set `feature.test.active` to'].filter((name) => said.includes(name)),
          ['`feature.test.active`', 'Set `turn.log` to', 'Set `repeat` to', 'Set `feature.test.active` to'],
          target + '/' + file)
        ok(!said.includes('via the `feature` option') && !said.includes('in the `feature` client option'),
          target + '/' + file)
      }
    }
  })

  test('gives a feature what the project requires of it', async () => {
    const files = await documents(`main: kit: option: 'feature.log.level': { required: true, example: 'warn' }\n`)
    for (const [target, text] of textIn(files)) {
      ok(/\blevel\b.*\bwarn\b/.test(text), target + ':\n' + text)
    }
  })
})
