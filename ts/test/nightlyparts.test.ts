/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'


const TS = Path.join(__dirname, '..')
const NIGHTLY = require(Path.join(TS, 'build', 'nightly-parts.js'))
const WORKFLOW = Fs.readFileSync(Path.join(TS, '..', '.github', 'workflows', 'nightly.yml'), 'utf8')
  .replace(/\r\n/g, '\n')

const TARGETS = Fs.readdirSync(Path.join(TS, 'project', '.sdk', 'model', 'target'))
  .filter((f) => f.endsWith('.aontu')).map((f) => f.slice(0, -'.aontu'.length)).sort()

const PARTS: Record<string, string[]> = NIGHTLY.PARTS
const LISTED = Object.values(PARTS).flat()


function stepArgs(part: string): string[][] {
  return NIGHTLY.steps(part).map((s: any) => s.args)
}


function patterns(part: string, flag: string): string[] {
  return stepArgs(part).flat()
    .filter((a) => a.startsWith(flag + '=')).map((a) => a.slice(flag.length + 1))
}


function alternatives(pattern: string): string[] {
  const m = /^\^\(([^()]*)\): $/.exec(pattern)
  ok(null != m, 'not a target prefix pattern: ' + pattern)
  return m[1].split('|').sort()
}


describe('nightly parts', () => {

  test('name only targets of this repository', () => {
    deepStrictEqual(LISTED.filter((t) => !TARGETS.includes(t)), [])
  })

  test('select each target in one part only', () => {
    deepStrictEqual(LISTED.filter((t, i) => LISTED.indexOf(t) !== i), [])
  })

  test('list every target that has lanes', () => {
    deepStrictEqual(TARGETS.filter((t) => !LISTED.includes(t)), [])
  })

  test('select the lanes of their own targets and no others', () => {
    ok(!Object.keys(PARTS).includes(NIGHTLY.REST) && !TARGETS.includes(NIGHTLY.REST))
    for (const [part, targets] of Object.entries(PARTS)) {
      ok(0 < targets.length, part)
      const selected = patterns(part, '--test-name-pattern')
      strictEqual(selected.length, 1, part)
      deepStrictEqual(alternatives(selected[0]), [...targets].sort(), part)
      const re = new RegExp(selected[0])
      for (const t of TARGETS) {
        strictEqual(re.test(t + ': a lane'), targets.includes(t), part + ' against ' + t)
      }
      deepStrictEqual(patterns(part, '--test-skip-pattern'), [], part)
    }
  })

  test('leave to rest exactly the lanes no part selects', () => {
    const skipped = patterns(NIGHTLY.REST, '--test-skip-pattern')
    strictEqual(skipped.length, 1)
    deepStrictEqual(alternatives(skipped[0]), [...LISTED].sort())
    const re = new RegExp(skipped[0])
    for (const t of TARGETS) {
      strictEqual(re.test(t + ': a lane'), LISTED.includes(t), t)
    }
    ok(!re.test('a lane no target names'))
    deepStrictEqual(patterns(NIGHTLY.REST, '--test-name-pattern'), [])
  })

  test('run each test file in one part, the lanes alone in every other', () => {
    const files = (part: string) => stepArgs(part).flat().filter((a) => a.endsWith('.test.js'))
    deepStrictEqual(files(NIGHTLY.REST).sort(), NIGHTLY.testFiles())
    ok(NIGHTLY.testFiles().includes(NIGHTLY.LANES))
    for (const part of Object.keys(PARTS)) {
      deepStrictEqual(files(part), [NIGHTLY.LANES], part)
    }
  })

  test('run in rest each command the whole suite runs beside the test files', () => {
    const pkg = JSON.parse(Fs.readFileSync(Path.join(TS, 'package.json'), 'utf8'))
    const rest = stepArgs(NIGHTLY.REST)
    for (const command of pkg.scripts['test-whole'].split(' && ')) {
      const [node, ...args] = command.split(' ')
      strictEqual(node, 'node', command)
      if (args.includes(NIGHTLY.TESTS)) {
        const flags = args.filter((a: string) => NIGHTLY.TESTS !== a)
        for (const step of rest.filter((s) => s.some((a) => a.endsWith('.test.js')))) {
          deepStrictEqual(step.slice(0, flags.length), flags, command)
        }
      }
      else {
        ok(rest.some((s) => s.join(' ') === args.join(' ')), command)
      }
    }
  })

  test('write each failure when it happens, for a job that a time limit ends', () => {
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'failed-now-'))
    try {
      const file = Path.join(dir, 'one.test.js')
      Fs.writeFileSync(file, `const { test, describe } = require('node:test')
describe('a suite', () => {
  test('passes', () => {})
  test('fails', () => { require('node:assert').ok(false, 'what the lane said') })
  test('throws', async () => { throw new Error('and why') })
})
`)
      const flags = NIGHTLY.steps(NIGHTLY.REST).at(-1).args.filter((a: string) => /^--test-reporter/.test(a))
      const ran = spawnSync(process.execPath, ['--test', ...flags, file],
        { cwd: TS, encoding: 'utf8', env: { ...process.env, NODE_TEST_CONTEXT: undefined } })
      strictEqual(ran.status, 1)
      deepStrictEqual(ran.stderr.split('\n').filter((line) => '' !== line),
        ['FAILED NOW: fails', 'what the lane said', 'FAILED NOW: throws', 'and why'])
      ok(/✖ failing tests/.test(ran.stdout), ran.stdout)
    }
    finally {
      Fs.rmSync(dir, { recursive: true, force: true })
    }
  })

  test('run in the order named, and refuse a name that is unknown or repeated', () => {
    const names = [...Object.keys(PARTS), NIGHTLY.REST]
    deepStrictEqual(NIGHTLY.plan(names).map((r: any) => r.part), names)
    for (const run of NIGHTLY.plan(names)) {
      deepStrictEqual(run.steps, NIGHTLY.steps(run.part), run.part)
    }
    const reversed = [...names].reverse()
    deepStrictEqual(NIGHTLY.plan(reversed).map((r: any) => r.part), reversed)
    strictEqual(NIGHTLY.plan([]), null)
    strictEqual(NIGHTLY.plan(['nope']), null)
    strictEqual(NIGHTLY.plan([names[0], 'nope']), null)
    strictEqual(NIGHTLY.plan([names[0], names[0]]), null)
  })

  test('are each named by no target of another part', () => {
    for (const [part, targets] of Object.entries(PARTS)) {
      const named = part.split('-').filter((w) => TARGETS.includes(w))
      deepStrictEqual(named.filter((t) => !targets.includes(t)), [], part)
    }
  })
})


describe('nightly.yml', () => {

  // The toolchains job runs one part per job.
  const job = WORKFLOW.split(/^(?=  \S)/m).find((b) => b.startsWith('  toolchains:')) ?? ''
  const steps = job.split('\n').filter((l) => !/^\s*#/.test(l)).join('\n')

  test('runs every part once, by its name', () => {
    const m = /^ +part: \[([^\]]*)\]$/m.exec(steps)
    ok(null != m, 'no part list in the matrix')
    deepStrictEqual(m[1].split(',').map((p) => p.trim()).sort(),
      [...Object.keys(PARTS), NIGHTLY.REST].sort())
  })

  test('runs the suite only through the part its job names', () => {
    ok(/^ +name: .*\$\{\{ matrix\.part \}\}/m.test(steps), 'the job name does not say its part')
    ok(/^ +- run: node build\/nightly-parts\.js \$\{\{ matrix\.part \}\}$/m.test(steps))
    ok(!/\bnpm (run )?test\b|\bnode\b[^\n]* --test\b/.test(steps), 'a step runs a suite of its own')
  })

  // One windows job runs the whole suite; several run every part between them.
  test('runs the whole suite on windows, in one job or every part once across several', () => {
    const win = (WORKFLOW.split(/^(?=  \S)/m).find((b) => b.startsWith('  windows:')) ?? '')
      .split('\n').filter((l) => !/^\s*#/.test(l)).join('\n')
    ok(/^ +runs-on: windows-latest$/m.test(win), 'no windows job')

    const whole = /^ +- run: npm run test-whole$/m.test(win)
    const split = /^ +- run: node build\/nightly-parts\.js \$\{\{ matrix\.parts \}\}$/m.test(win)
    ok(whole !== split, 'the windows job runs the whole suite, or the parts its matrix names, and not both')

    if (split) {
      const m = /^( +)parts:\n((?:\1  - .+\n)+)/m.exec(win)
      ok(null != m, 'no parts list in the windows matrix')
      const jobs = m[2].trim().split('\n').map((l) => l.trim().replace(/^- /, '').split(/\s+/))
      ok(1 < jobs.length, 'a split that is one job')
      deepStrictEqual(jobs.flat().sort(), [...Object.keys(PARTS), NIGHTLY.REST].sort())
      for (const parts of jobs) {
        ok(null != NIGHTLY.plan(parts), parts.join(' '))
      }
      ok(/^ +name: .*\$\{\{ matrix\.parts \}\}/m.test(win), 'the job name does not say its parts')
      ok(!/\bnpm (run )?test\b|\bnode\b[^\n]* --test\b/.test(win), 'a step runs a suite of its own')
    }
  })
})
