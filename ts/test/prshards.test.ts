/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'


const TS = Path.join(__dirname, '..')
const PR = require(Path.join(TS, 'build', 'pr-shards.js'))
const WORKFLOW = Fs.readFileSync(Path.join(TS, '..', '.github', 'workflows', 'build.yml'), 'utf8')
  .replace(/\r\n/g, '\n')

const SHARDS: number[] = Array.from({ length: PR.SHARDS }, (_, i) => i + 1)


function source(file: string): string {
  return Fs.readFileSync(Path.join(TS, 'test', Path.basename(file, '.js') + '.ts'), 'utf8')
    .replace(/\r\n/g, '\n')
}


// The names of the tests a fixture file registers under SDKGEN_TEST_PART.
function partNames(part: string): { names: string[], status: number | null, output: string } {
  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-testpart-'))
  try {
    const file = Path.join(dir, 'seven.test.js')
    Fs.writeFileSync(file, 'const { test } = require(' +
      JSON.stringify(Path.join(__dirname, 'testpart.js')) + ')\n' +
      "for (const name of 'abcdefg') test(name, () => {})\n")
    const env: Record<string, string | undefined> = { ...process.env, SDKGEN_TEST_PART: part }
    delete env.NODE_TEST_CONTEXT
    const run = spawnSync(process.execPath, ['--test', '--test-reporter=tap', file],
      { env, encoding: 'utf8' })
    const names = [...run.stdout.matchAll(/^ok \d+ - (\w+)$/gm)].map((m) => m[1])
    return { names, status: run.status, output: run.stdout + run.stderr }
  }
  finally {
    Fs.rmSync(dir, { recursive: true, force: true })
  }
}


describe('pull-request shards', () => {

  test('run each test file once, each part of a divided one once, and no skipped one', () => {
    const ran = SHARDS.flatMap((s) => PR.shardUnits(s))
      .map((u: any) => u.file + (null == u.part ? '' : '#' + u.part)).sort()
    const expected = PR.testFiles().filter((f: string) => !Object.keys(PR.SKIP).includes(f))
      .flatMap((f: string) => Object.keys(PR.PARTS).includes(f) ?
        Array.from({ length: PR.PARTS[f] }, (_, i) => f + '#' + (i + 1) + '/' + PR.PARTS[f]) : [f])
      .sort()
    deepStrictEqual(ran, expected)
  })

  test('skip only test files that exist, each for a reason', () => {
    for (const [file, reason] of Object.entries(PR.SKIP)) {
      ok(PR.testFiles().includes(file), file)
      ok('' !== reason, file)
    }
  })

  test('divide only files whose tests come from testpart', () => {
    for (const [file, parts] of Object.entries(PR.PARTS)) {
      ok(PR.testFiles().includes(file) && !Object.keys(PR.SKIP).includes(file), file)
      ok(Number.isInteger(parts) && (parts as number) >= 2, file)
      const src = source(file)
      ok(/^import \{ test \} from '\.\/testpart'$/m.test(src), file + ' does not take test from testpart')
      ok(!/^import \{[^}]*\btest\b[^}]*\} from 'node:test'$/m.test(src), file + ' takes test from node:test')
    }
  })

  test('run in the first shard each command the whole suite runs beside the test files', () => {
    const pkg = JSON.parse(Fs.readFileSync(Path.join(TS, 'package.json'), 'utf8'))
    const run = (s: number) => PR.steps(s, 'parts').map((step: any) => step.args)
    for (const command of pkg.scripts['test-whole'].split(' && ')) {
      const [node, ...args] = command.split(' ')
      strictEqual(node, 'node', command)
      if (args.includes(PR.TESTS)) {
        const flags = args.filter((a: string) => PR.TESTS !== a && !a.startsWith('--test-reporter'))
        for (const s of SHARDS) {
          const files = run(s).filter((step: string[]) => step.some((a) => a.endsWith('.test.js')))
          strictEqual(files.length, 1, 'shard ' + s)
          deepStrictEqual(files[0].slice(0, flags.length), flags, 'shard ' + s)
        }
      }
      else {
        ok(run(1).some((step: string[]) => step.join(' ') === args.join(' ')), command)
        for (const s of SHARDS.slice(1)) {
          ok(!run(s).some((step: string[]) => step.join(' ') === args.join(' ')), command + ' in shard ' + s)
        }
      }
    }
  })

  test('pass no concurrency of their own, so a runner keeps its default', () => {
    for (const s of SHARDS) {
      deepStrictEqual(PR.steps(s, 'parts', { [PR.JOBS]: '3' }).flatMap((step: any) => step.args)
        .filter((a: string) => a.startsWith('--test-concurrency')), [], 'shard ' + s)
    }
  })

  test('take every nth test of a file from the kth, and all of them between the parts', () => {
    deepStrictEqual(partNames('1/1').names, ['a', 'b', 'c', 'd', 'e', 'f', 'g'])
    deepStrictEqual(partNames('1/3').names, ['a', 'd', 'g'])
    deepStrictEqual(partNames('2/3').names, ['b', 'e'])
    deepStrictEqual(partNames('3/3').names, ['c', 'f'])
    for (const bad of ['0/3', '4/3', '3', 'a/b']) {
      const run = partNames(bad)
      ok(0 !== run.status && run.output.includes('SDKGEN_TEST_PART must be k/n'), bad)
      deepStrictEqual(run.names, [], bad)
    }
  })
})


describe('npm test', () => {

  const pkg = JSON.parse(Fs.readFileSync(Path.join(TS, 'package.json'), 'utf8'))
  const last = (steps: any[]) => steps[steps.length - 1].args

  test('runs the gates, then every unit of every shard', () => {
    strictEqual(pkg.scripts.test, 'node build/pr-shards.js ' + PR.ALL)
    const steps = PR.steps(PR.ALL, 'parts', {})
    deepStrictEqual(steps.slice(0, -1).map((step: any) => step.args), PR.GATES)
    const files = last(steps).filter((a: string) => a.endsWith('.test.js')).sort()
    const shards = SHARDS.flatMap((s) => last(PR.steps(s, 'parts')))
      .filter((a: string) => a.endsWith('.test.js')).sort()
    strictEqual(files.length, PR.units().length)
    deepStrictEqual(files, shards)
  })

  test('runs one test file at a time unless SDKGEN_TEST_JOBS says how many', () => {
    const concurrency = (env: Record<string, string>) =>
      last(PR.steps(PR.ALL, 'parts', env)).filter((a: string) => a.startsWith('--test-concurrency'))
    deepStrictEqual(concurrency({}), ['--test-concurrency=1'])
    deepStrictEqual(concurrency({ [PR.JOBS]: '' }), ['--test-concurrency=1'])
    deepStrictEqual(concurrency({ [PR.JOBS]: '3' }), ['--test-concurrency=3'])
  })

  test('refuses a count of test files that is not a whole number above zero', () => {
    for (const bad of ['0', '-1', '1.5', 'two', ' 2']) {
      strictEqual(PR.jobs({ [PR.JOBS]: bad }), null, bad)
      const env: Record<string, string | undefined> = { ...process.env, [PR.JOBS]: bad }
      delete env.NODE_TEST_CONTEXT
      const run = spawnSync(process.execPath, [Path.join(TS, 'build', 'pr-shards.js'), PR.ALL],
        { env, encoding: 'utf8' })
      strictEqual(run.status, 2, bad + ': ' + run.stdout + run.stderr)
      ok(run.stderr.includes(PR.JOBS + ' must be a whole number'), bad + ': ' + run.stderr)
      strictEqual(run.stdout, '', bad + ': it ran something')
    }
  })
})


describe('build.yml', () => {

  const steps = WORKFLOW.split('\n').filter((l) => !/^\s*#/.test(l)).join('\n')

  test('runs every pull-request shard once', () => {
    const m = /^ +shard: \[([^\]]*)\]$/m.exec(steps)
    ok(null != m, 'no shard list in the matrix')
    deepStrictEqual(m[1].split(',').map((s) => Number(s.trim())), SHARDS)
  })

  test('runs each shard through the script', () => {
    ok(/^ +- run: node build\/pr-shards\.js \$\{\{ matrix\.shard \}\}$/m.test(steps))
  })

  // A lane in neither half runs on ubuntu alone.
  test('runs each recipe lane in one Windows half', () => {
    const block = /^const RECIPE_LANES\b.*\n([\s\S]*?)^\]$/m.exec(source('generatedcompile.test.js'))
    ok(null != block, 'no RECIPE_LANES in generatedcompile.test.ts')
    const lanes = [...block[1].matchAll(/\{ target: '(\w+)'/g)].map((m) => m[1]).sort()
    const halves = [...steps.matchAll(/^ +- \{ os: windows-latest, lanes: '([\w|]+)' \}$/gm)]
      .flatMap((m) => m[1].split('|')).sort()
    ok(0 < lanes.length, 'no lanes in RECIPE_LANES')
    deepStrictEqual(halves, lanes)
  })
})
