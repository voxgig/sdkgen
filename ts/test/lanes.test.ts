/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { createHash } from 'node:crypto'
import { spawnSync } from 'node:child_process'

import { keeps } from './lanepart'


const TS = Path.join(__dirname, '..')
const ROOT = Path.join(TS, '..')
const LANES = require(Path.join(TS, 'build', 'lanes.js'))

const TARGETS = Fs.readdirSync(Path.join(TS, 'project', '.sdk', 'model', 'target'))
  .filter((f) => f.endsWith('.aontu')).map((f) => f.slice(0, -'.aontu'.length)).sort()

const CONFIG = LANES.readConfig()


function workflow(name: string): string {
  return Fs.readFileSync(Path.join(ROOT, '.github', 'workflows', name), 'utf8').replace(/\r\n/g, '\n')
}


function job(text: string, name: string): string {
  const block = text.split(/^(?=  \S)/m).find((b) => b.startsWith('  ' + name + ':')) ?? ''
  return block.split('\n').filter((l) => !/^\s*#/.test(l)).join('\n')
}


type File = { path: string, text: string }

const OWNED_FILES = (t: string): File[] => [
  { path: 'project/.sdk/model/target/' + t + '.aontu', text: 'target ' + t },
  { path: 'project/.sdk/tm/' + t + '/Main.' + t, text: 'template ' + t },
  { path: 'project/.sdk/src/cmp/' + t + '/Main_' + t + '.ts', text: 'component ' + t },
]

const FILES: File[] = [
  { path: 'package.json', text: JSON.stringify({ name: 'p', version: '1.0.0', dependencies: { a: '1' } }) },
  {
    path: 'package-lock.json',
    text: JSON.stringify({ name: 'p', version: '1.0.0', packages: { '': { name: 'p', version: '1.0.0' } } }),
  },
  { path: 'project/sdkgen-package.json', text: JSON.stringify({ name: 'p', version: '1.0.0' }) },
  { path: 'bin/voxgig-sdkgen', text: "const VERSION = '1.0.0'\nmain()\n" },
  { path: 'src/sdkgen.ts', text: 'export {}' },
  { path: 'dist/sdkgen.js', text: '' },
  { path: 'project/.sdk/tm/edition/page.md', text: 'edition' },
  { path: '.github/workflows/lanes.yml', text: 'name: lanes' },
  ...['go', 'go-cli', 'go-mcp', 'py', 'py-data', 'ts'].flatMap(OWNED_FILES),
]

const ALL = ['go', 'go-cli', 'go-mcp', 'py', 'py-data', 'ts']


function fingerprints(files: File[], config: any = {}): Record<string, string> {
  return LANES.fingerprintsOf(
    files.map((f) => ({ ...f, oid: createHash('sha1').update(f.text).digest('hex') })),
    (f: File) => f.text, config)
}


function moved(edit: (files: File[]) => File[], config: any = {}, after: any = config): string[] {
  const before = fingerprints(FILES, config)
  const now = fingerprints(edit(structuredClone(FILES)), after)
  return Object.keys(before).filter((t) => before[t] !== now[t]).sort()
}


function retext(path: string, change: (text: string) => string) {
  return (files: File[]) => files.map((f) => f.path === path ? { ...f, text: change(f.text) } : f)
}


function json(path: string, change: (j: any) => void) {
  return retext(path, (text) => {
    const j = JSON.parse(text)
    change(j)
    return JSON.stringify(j)
  })
}


describe('lane fingerprints', () => {

  test('move with a target\'s own templates, components and model alone', () => {
    for (const f of OWNED_FILES('ts')) {
      deepStrictEqual(moved(retext(f.path, (t) => t + '!')), ['ts'], f.path)
    }
  })

  test('move a consumer target with the target it wraps', () => {
    deepStrictEqual(moved(retext('project/.sdk/tm/go/Main.go', (t) => t + '!')), ['go', 'go-cli', 'go-mcp'])
    deepStrictEqual(moved(retext('project/.sdk/tm/py/Main.py', (t) => t + '!')), ['py', 'py-data'])
    deepStrictEqual(moved(retext('project/.sdk/tm/go-cli/Main.go-cli', (t) => t + '!')), ['go-cli'])
  })

  test('all move with shared code, the harness, or a tree no target owns', () => {
    for (const path of ['src/sdkgen.ts', 'dist/sdkgen.js', '.github/workflows/lanes.yml',
      'project/.sdk/tm/edition/page.md']) {
      deepStrictEqual(moved(retext(path, (t) => t + '!')), ALL, path)
    }
    deepStrictEqual(moved(json('package.json', (p) => { p.dependencies.a = '2' })), ALL)
  })

  test('stay put across a version bump', () => {
    deepStrictEqual(moved((files) => [
      json('package.json', (p) => { p.version = '1.1.0' }),
      json('package-lock.json', (l) => { l.version = '1.1.0'; l.packages[''].version = '1.1.0' }),
      json('project/sdkgen-package.json', (p) => { p.version = '1.1.0' }),
      retext('bin/voxgig-sdkgen', (t) => t.replace("'1.0.0'", "'1.1.0'")),
    ].reduce((fs, edit) => edit(fs), files)), [])
  })

  test('move with a target\'s shard plan alone', () => {
    deepStrictEqual(moved((fs) => fs, {}, { ts: { shards: 2, weights: {} } }), ['ts'])
  })

  test('read the package\'s files and the harness, and no test', () => {
    const paths: string[] = LANES.trackedFiles('HEAD').map((f: any) => f.path)
    for (const p of ['package.json', 'package-lock.json', 'bin/voxgig-sdkgen', ...LANES.HARNESS]) {
      ok(paths.includes(p), p)
    }
    ok(paths.some((p) => p.startsWith('src/')))
    ok(paths.some((p) => p.startsWith('project/.sdk/tm/ts/')))
    deepStrictEqual(paths.filter((p) => /^(test|build)\//.test(p)), [])
    deepStrictEqual(Object.keys(LANES.fingerprints('HEAD')).sort(), TARGETS)
  })
})


describe('lanes.json', () => {

  test('gives every target a shard count, and weighs units in whole seconds', () => {
    deepStrictEqual(Object.keys(CONFIG).sort(), TARGETS)
    for (const [target, c] of Object.entries<any>(CONFIG)) {
      ok(Number.isInteger(c.shards) && 1 <= c.shards, target)
      const names = Object.keys(c.weights)
      deepStrictEqual(names, [...names].sort(), target + ': weights in name order')
      for (const [name, s] of Object.entries<any>(c.weights)) {
        ok(Number.isInteger(s) && 10 <= s, target + ': ' + name)
      }
    }
  })

  test('puts each weighed unit in one shard, heaviest first into the lightest', () => {
    for (const target of TARGETS) {
      const n = CONFIG[target].shards
      const weights = CONFIG[target].weights
      const bins = LANES.assignment(target, n, CONFIG)
      const units = bins.flatMap((b: any) => b.units)
      deepStrictEqual([...units].sort(), Object.keys(weights).map((w) => target + ': ' + w).sort(), target)
      const loads = bins.map((b: any) => b.load)
      ok(Math.max(...loads) - Math.min(...loads) <= Math.max(0, ...Object.values<number>(weights)), target)
      deepStrictEqual(LANES.assignment(target, n, CONFIG), bins, target)
    }
  })
})


describe('lane shards', () => {

  test('keep each unit in exactly one shard', () => {
    const weights = { a: 30, b: 20, c: 20, d: 10 }
    const config = { t: { shards: 3, weights } }
    const names = ['t: a', 't: b', 't: c', 't: d', ...Array.from({ length: 40 }, (_, i) => 't: u' + i)]
    for (const n of [1, 2, 3, 5]) {
      const bins = LANES.assignment('t', n, config)
      const weighed = new Set<string>(bins.flatMap((b: any) => b.units))
      for (const name of names) {
        const holders = bins.map((b: any, i: number) => i + 1)
          .filter((k: number) => keeps({ k, n }, weighed, new Set(bins[k - 1].units), name))
        strictEqual(holders.length, 1, name + ' in ' + n)
      }
    }
  })

  test('run a whole target again when any shard of it is missing', () => {
    const fps = { a: 'fa', b: 'fb' }
    const config = { a: { shards: 2, weights: {} }, b: { shards: 3, weights: {} } }
    const shards = LANES.shardsOf(fps, config)
    deepStrictEqual(shards.map((s: any) => s.artifact), [
      'lane-a-fa-1of2', 'lane-a-fa-2of2', 'lane-b-fb-1of3', 'lane-b-fb-2of3', 'lane-b-fb-3of3',
    ])
    const passed = new Set(['lane-a-fa-1of2', 'lane-a-fa-2of2', 'lane-b-fb-1of3', 'lane-b-fb-3of3'])
    deepStrictEqual(LANES.toRun(shards, passed).map((s: any) => s.part), ['1/3', '2/3', '3/3'])
    deepStrictEqual(LANES.shardsOf(fps, config, { sample: true }).map((s: any) => s.part), ['1/2', '1/3'])
    deepStrictEqual(LANES.shardsOf({ 'go-cli': 'f' }, { 'go-cli': { shards: 1 } })[0].setup, 'go-cli go')
  })

  test('trust only an unexpired pass on main of this repository', () => {
    const run = { head_branch: 'main', repository_id: 7, head_repository_id: 7 }
    strictEqual(LANES.trusted({ expired: false, workflow_run: run }), true)
    strictEqual(LANES.trusted({ expired: true, workflow_run: run }), false)
    strictEqual(LANES.trusted({ expired: false, workflow_run: { ...run, head_branch: 'topic' } }), false)
    strictEqual(LANES.trusted({ expired: false, workflow_run: { ...run, head_repository_id: 8 } }), false)
    strictEqual(LANES.trusted({ expired: false }), false)
  })

  test('take a part as k of n', () => {
    deepStrictEqual(LANES.parsePart('2/3'), { k: 2, n: 3 })
    for (const bad of ['0/3', '4/3', '3', 'a/b', undefined]) strictEqual(LANES.parsePart(bad), null, String(bad))
  })
})


describe('a lane shard', () => {

  const kept = ['t: a', 't: b']
  const pass = (name: string) => ({ name, ms: 1, status: 'pass', reason: '' })

  test('passes only with every kept unit reported and no unexpected skip', () => {
    strictEqual(LANES.judge({ status: 0, kept, points: kept.map(pass) }).ok, true)
    strictEqual(LANES.judge({ status: 1, kept, points: kept.map(pass) }).ok, false)
    strictEqual(LANES.judge({ status: 0, kept: [], points: [] }).ok, false)
    deepStrictEqual(LANES.judge({ status: 0, kept, points: [pass('t: a')] }).missing, ['t: b'])
    const skip = (reason: string) => ({ name: 't: c', ms: 0, status: 'skip', reason })
    strictEqual(LANES.judge({ status: 0, kept, points: [...kept.map(pass), skip('mypy is not installed')] }).ok,
      true)
    strictEqual(LANES.judge({ status: 0, kept, points: [...kept.map(pass), skip('no usable t toolchain here')] })
      .ok, false)
  })

  test('takes a new weight from a report that covers every shard', () => {
    const config = { t: { shards: 2, weights: { gone: 50, kept: 40 } } }
    const report = (part: string, units: any[]) => ({ target: 't', part, units })
    const unit = (name: string, ms: number) => ({ name: 't: ' + name, ms, status: 'pass' })
    deepStrictEqual(LANES.reweigh(config, [report('1/2', [unit('kept', 12400), unit('quick', 900)])]).t.weights,
      { gone: 50, kept: 12 })
    deepStrictEqual(LANES.reweigh(config, [report('1/2', [unit('kept', 12400)]), report('2/2', [unit('new', 20000)])])
      .t.weights, { kept: 12, new: 20 })
  })

  // A real run of node's test runner, under each shard's plan: what each runs,
  // and what readTap and judge make of its TAP.
  test('registers each unit of its target in one shard, whole', () => {
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-lanes-'))
    const file = Path.join(dir, 'lane.test.js')
    Fs.writeFileSync(file, [
      'const { test, describe } = require(' + JSON.stringify(Path.join(__dirname, 'lanepart.js')) + ')',
      'describe("outer", () => {',
      '  test("t: weighed #1 \\\\ x", () => {})',
      '  test("t: plain", () => {})',
      '  test("u: other", () => {})',
      '  describe("t: suite", () => {',
      '    test("inner", () => {})',
      '    describe("deeper", () => { test("leaf", (c) => c.skip("mypy is not installed")) })',
      '  })',
      '})',
      'test("t: top", () => {})',
      'test("untargeted", () => { throw new Error("ran") })',
    ].join('\n'))
    const weighed = 't: weighed #1 \\ x'
    const counts: Record<string, number> = {}
    for (const k of [1, 2]) {
      const record = Path.join(dir, 'kept-' + k)
      const plan = Path.join(dir, 'plan-' + k + '.json')
      Fs.writeFileSync(record, '')
      Fs.writeFileSync(plan, JSON.stringify({ target: 't', k, n: 2, known: [weighed],
        mine: 2 === k ? [weighed] : [], record }))
      const env: NodeJS.ProcessEnv = { ...process.env, SDKGEN_LANE_PLAN: plan }
      delete env.NODE_TEST_CONTEXT
      const out = spawnSync(process.execPath, ['--test', '--test-reporter=tap', '--test-name-pattern=^(t): ',
        file], { encoding: 'utf8', env })
      const units = Fs.readFileSync(record, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l))
      const { points } = LANES.readTap(out.stdout)
      const verdict = LANES.judge({ status: out.status, kept: units, points })
      if (0 < units.length) ok(verdict.ok, JSON.stringify({ k, verdict, out: out.stdout + out.stderr }))
      for (const p of points) counts[p.name] = (counts[p.name] ?? 0) + 1
      if (2 === k) ok(units.includes(weighed))
    }
    for (const name of [weighed, 't: plain', 't: suite', 'inner', 'deeper', 'leaf', 't: top']) {
      strictEqual(counts[name], 1, name)
    }
    for (const name of ['u: other', 'untargeted']) strictEqual(counts[name], undefined, name)
  })
})


describe('lane workflows', () => {

  const lanes = workflow('lanes.yml')
  const publish = workflow('publish.yml')

  test('plan and run each shard through the script', () => {
    ok(/^ +run: node build\/lanes\.js plan \$MODE$/m.test(job(lanes, 'plan')))
    ok(/^ +run: node build\/lanes\.js run \$\{\{ matrix\.target \}\} \$\{\{ matrix\.part \}\} /m
      .test(job(lanes, 'lane')))
    ok(/^ +- uses: \.\/\.github\/actions\/toolchains$/m.test(job(lanes, 'lane')))
  })

  test('rerun on main when anything a fingerprint reads changes', () => {
    const push = /^  push:\n([\s\S]*?)^  \S/m.exec(lanes)?.[1] ?? ''
    ok(/^ +- 'ts\/\*\*'$/m.test(push))
    for (const h of LANES.HARNESS) {
      ok(push.includes("- '" + h + "'") || push.includes("- '" + Path.dirname(h) + "/**'"), h)
      ok(Fs.existsSync(Path.join(ROOT, h)), h)
    }
  })

  test('gate a release on the suite, the rest and the lanes', () => {
    ok(/^ +needs: \[guard, suite, rest, lanes\]$/m.test(job(publish, 'publish')))
    ok(/^ +uses: \.\/\.github\/workflows\/build\.yml$/m.test(job(publish, 'suite')))
    ok(/^ +uses: \.\/\.github\/workflows\/lanes\.yml$/m.test(job(publish, 'lanes')))
    ok(/^ +run: node build\/lanes\.js rest$/m.test(job(publish, 'rest')))
    ok(/^  workflow_call:/m.test(lanes))
    ok(/^  workflow_call:/m.test(workflow('build.yml')))
    ok(!/\bnpm (run )?test\b/.test(job(publish, 'publish')), 'the publish job runs a suite of its own')
  })

  // The lean defaults are for a small machine; a runner keeps each toolchain's own.
  test('run every lane with the lean defaults off', () => {
    for (const name of ['build.yml', 'lanes.yml', 'nightly.yml', 'publish.yml']) {
      const env = /^env:\n((?: .*\n|\n)*)/m.exec(workflow(name))?.[1] ?? ''
      ok(/^  SDKGEN_LANE_LEAN: '0'$/m.test(env), name + ' does not set SDKGEN_LANE_LEAN to 0 for every job')
    }
  })
})
