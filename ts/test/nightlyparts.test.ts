/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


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

  test('run in rest each command npm test runs beside the test files', () => {
    const pkg = JSON.parse(Fs.readFileSync(Path.join(TS, 'package.json'), 'utf8'))
    const rest = stepArgs(NIGHTLY.REST)
    for (const command of pkg.scripts.test.split(' && ')) {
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

  test('are each named by no target of another part', () => {
    for (const [part, targets] of Object.entries(PARTS)) {
      const named = part.split('-').filter((w) => TARGETS.includes(w))
      deepStrictEqual(named.filter((t) => !targets.includes(t)), [], part)
    }
  })
})


describe('nightly.yml', () => {

  // The parts are the toolchains job's; the windows job runs the whole suite.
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
})
