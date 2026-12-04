
import { test, describe, before, after } from 'node:test'
import { ok, match, doesNotMatch, strictEqual, deepStrictEqual } from 'node:assert'

import { spawnSync } from 'node:child_process'
import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { SdkGen } from '../dist/sdkgen.js'


let dir = ''
let cwd = ''

before(() => {
  cwd = process.cwd()
  dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-cli-'))
  Fs.mkdirSync(Path.join(dir, 'model', 'target'), { recursive: true })
  Fs.mkdirSync(Path.join(dir, 'model', 'feature'), { recursive: true })
  Fs.writeFileSync(Path.join(dir, 'model', 'sdk.aontu'),
    "name: 'demo'\nmain: kit: { target: {}, feature: {}, entity: {} }\n")
  Fs.writeFileSync(
    Path.join(dir, 'model', 'target', 'target-index.aontu'), '# Targets\n')
  Fs.writeFileSync(
    Path.join(dir, 'model', 'feature', 'feature-index.aontu'), '# Features\n')
  process.chdir(dir)
})

after(() => {
  process.chdir(cwd)
  Fs.rmSync(dir, { recursive: true, force: true })
})


async function actionError(args: string[]): Promise<string> {
  try {
    await SdkGen({ folder: dir, fs: Fs } as any).action(args)
  }
  catch (err: any) {
    return String(err?.message || err)
  }
  return ''
}


describe('cli dispatch', () => {

  test('a ref reaches the action as a RAW STRING', async () => {
    const msg = await actionError(['target', 'add', 'C:\\pkg\\go'])

    ok('' !== msg, 'a nonexistent target ref was accepted')
    doesNotMatch(msg, /is not a function|undefined/,
      'the ref was parsed into a non-string before reaching the resolver')
    match(msg, /Target folder not found/,
      'expected a resolution failure naming the folders searched, got: ' + msg)
  })


  test('comma-separated refs still split', async () => {
    // The one behaviour Jsonic incidentally provided (`'ts,py'` -> an array).
    // parseAddNames splits on commas itself, so nothing was lost — but if it
    // ever stops, this fails rather than silently adding a target literally
    // named `ts,py`.
    const msg = await actionError(['target', 'add', '/no/such/place/ts,/no/such/place/py'])

    ok('' !== msg, 'a nonexistent target ref was accepted')
    match(msg, /Target folder not found/, 'unexpected failure: ' + msg)
    doesNotMatch(msg, /ts,/, 'the comma-joined ref was treated as ONE name: ' + msg)
  })


  test('an INHERITED property is not a dispatchable action', async () => {
    // Regression: ACTION_MAP was a plain object literal, so it inherited
    // Object.prototype — `voxgig-sdkgen toString` (or `constructor`,
    // `valueOf`, `hasOwnProperty`) resolved to an inherited function, passed
    // the `null == actionFunc` guard, and was CALLED with the action
    // arguments instead of being reported as unknown.
    for (const name of ['toString', 'constructor', 'valueOf', 'hasOwnProperty']) {
      const msg = await actionError([name])
      match(msg, new RegExp('Unknown action: ' + name),
        'dispatched into Object.prototype for `' + name + '`: ' + msg)
    }
  })


  test('a genuinely unknown action still reports itself', async () => {
    const msg = await actionError(['nosuchaction'])
    match(msg, /Unknown action: nosuchaction/)
  })
})


describe('the binary', () => {

  const BIN = Path.resolve(__dirname, '..', 'bin', 'voxgig-sdkgen')
  const PACKAGE_ROOT = Path.resolve(__dirname, '..')

  function run(args: string[], cwd: string) {
    return spawnSync(process.execPath, [BIN, ...args], {
      cwd, encoding: 'utf8',
    })
  }

  test('runs with no flags at all', () => {
    const res = run(['package', 'check', 'project'], PACKAGE_ROOT)

    doesNotMatch(String(res.stderr), /Validation failed/,
      'the CLI rejected its own options: ' + res.stderr)
    strictEqual(res.status, 0,
      'exit ' + res.status + '\n' + res.stdout + '\n' + res.stderr)
  })


  test('exits non-zero on an error finding, and says why', () => {
    // The CI gate: a checking verb has to fail the process, and print the
    // verb's own summary rather than doctor's drift wording.
    const pkg = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-bin-'))
    try {
      Fs.mkdirSync(Path.join(pkg, '.sdk', 'model', 'feature'), { recursive: true })
      Fs.writeFileSync(
        Path.join(pkg, '.sdk', 'model', 'feature', 'broken.aontu'),
        '// a consumer cannot parse this\nmain: kit: feature: broken: {}\n')

      const res = run(['package', 'check', pkg], PACKAGE_ROOT)

      strictEqual(res.status, 1, 'expected a non-zero exit: ' + res.stdout)
      match(String(res.stdout), /error\(s\)/,
        'no summary printed: ' + res.stdout)
      doesNotMatch(String(res.stdout), /drifted from the scaffold/,
        "printed doctor's summary for a check: " + res.stdout)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  function project(files: Record<string, string>): string {
    const proj = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-json-'))
    const all: Record<string, string> = {
      'model/sdk.aontu': "name: 'demo'\n" +
        '@"./target/target-index.aontu"\n@"./feature/feature-index.aontu"\n' +
        'main: kit: { feature: {}, entity: {} }\n',
      'model/target/target-index.aontu': '# Targets\n',
      'model/feature/feature-index.aontu': '# Features\n',
      ...files,
    }
    for (const [rel, text] of Object.entries(all)) {
      Fs.mkdirSync(Path.dirname(Path.join(proj, rel)), { recursive: true })
      Fs.writeFileSync(Path.join(proj, rel), text)
    }
    return proj
  }

  function json(res: any): any {
    try {
      return JSON.parse(String(res.stdout))
    }
    catch (err: any) {
      throw new Error('stdout is not one JSON document: ' + err.message +
        '\n' + res.stdout + '\n' + res.stderr)
    }
  }


  describe('--json', () => {

    const PACKED = 'main: kit: target: go: ' +
      '{ name: "go", package: "@acme/pack", origname: "go" }\n'

    test('doctor: the report on stdout, the log on stderr', () => {
      const proj = project({})
      try {
        const res = run(['doctor', '--json'], proj)
        const report = json(res)
        strictEqual(res.status, 0, res.stderr)
        strictEqual(report.ok, true)
        deepStrictEqual(report.orphanModel, [])
        match(String(res.stderr), /doctor-end/, 'the log did not reach stderr')
      }
      finally {
        Fs.rmSync(proj, { recursive: true, force: true })
      }
    })

    test('doctor: a failing report is still emitted, and still exits 1', () => {
      const proj = project({ 'model/orphan.aontu': 'main: kit: name: "x"\n' })
      try {
        const res = run(['doctor', '--json'], proj)
        const report = json(res)
        strictEqual(res.status, 1, res.stderr)
        strictEqual(report.ok, false)
        deepStrictEqual(report.orphanModel, ['orphan.aontu'])
        match(String(res.stderr), /drifted/, 'the summary did not reach stderr')
        ok(String(res.stderr).includes('\n' + report.summary + '\n'), res.stderr)
        match(report.summary, /: 1 orphan model file\. `voxgig-sdkgen doctor prune --orphans`/)
      }
      finally {
        Fs.rmSync(proj, { recursive: true, force: true })
      }
    })

    test('package list: the listing, empty and grouped, with versions', () => {
      const empty = project({})
      const packed = project({
        'model/target/target-index.aontu': PACKED,
        'model/feature/feature-index.aontu': 'main: kit: feature: log: ' +
          '{ name: "log", package: "@acme/logs", origname: "log", base: "pack/.sdk" }\n',
        'pack/sdkgen-package.json': JSON.stringify({
          sdkgen: { package: 1 }, name: '@acme/logs', version: '1.2.3',
        }),
      })
      try {
        const none = run(['package', 'list', '--json'], empty)
        strictEqual(none.status, 0, none.stderr)
        deepStrictEqual(json(none), { packages: [], groups: {}, versions: {} })

        const some = run(['package', 'list', '--json'], packed)
        strictEqual(some.status, 0, some.stderr)
        deepStrictEqual(json(some), {
          packages: ['@acme/logs', '@acme/pack'],
          groups: {
            '@acme/logs': [{ kind: 'feature', name: 'log', origname: 'log', base: 'pack/.sdk' }],
            '@acme/pack': [{ kind: 'target', name: 'go', origname: 'go', base: '' }],
          },
          versions: { '@acme/logs': '1.2.3', '@acme/pack': null },
        })
      }
      finally {
        Fs.rmSync(empty, { recursive: true, force: true })
        Fs.rmSync(packed, { recursive: true, force: true })
      }
    })

    test('package check: findings in the document, exit codes unchanged', () => {
      const clean = run(['package', 'check', 'project', '--json'], PACKAGE_ROOT)
      strictEqual(clean.status, 0, clean.stderr)
      strictEqual(json(clean).ok, true)
      deepStrictEqual(json(clean).packages[0].findings, [])

      const pkg = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-bin-'))
      try {
        Fs.mkdirSync(Path.join(pkg, '.sdk', 'model', 'feature'), { recursive: true })
        Fs.writeFileSync(Path.join(pkg, '.sdk', 'model', 'feature', 'broken.aontu'),
          '// a consumer cannot parse this\nmain: kit: feature: broken: {}\n')

        const res = run(['package', 'check', pkg, '--json'], PACKAGE_ROOT)
        const report = json(res)
        strictEqual(res.status, 1, res.stderr)
        strictEqual(report.ok, false)
        ok(0 < report.packages[0].errors, JSON.stringify(report))
        ok(0 < report.packages[0].findings.length, JSON.stringify(report))
      }
      finally {
        Fs.rmSync(pkg, { recursive: true, force: true })
      }
    })

    test('an error before any report is a JSON error document', () => {
      const proj = project({ 'model/sdk.aontu': 'main: kit: {\n  broken\n' })
      try {
        const broken = run(['doctor', '--json'], proj)
        strictEqual(broken.status, 1)
        const doc = json(broken)
        strictEqual(doc.ok, false)
        strictEqual(doc.error.name, 'SdkGenError')
        match(doc.error.message, /Model Error/)

        const unknown = json(run(['doctor', '--json', '--bogus'], proj))
        strictEqual(unknown.error.code, 'ERR_PARSE_ARGS_UNKNOWN_OPTION')

        const other = run(['target', 'add', 'go', '--json'], proj)
        strictEqual(other.status, 1)
        match(json(other).error.message, /--json reports for doctor/)
      }
      finally {
        Fs.rmSync(proj, { recursive: true, force: true })
      }
    })

    test('without --json, stdout is the log, not a document', () => {
      const proj = project({})
      try {
        const res = run(['doctor'], proj)
        strictEqual(res.status, 0, res.stderr)
        match(String(res.stdout), /doctor-end/)
        doesNotMatch(String(res.stdout), /^\{/m)
      }
      finally {
        Fs.rmSync(proj, { recursive: true, force: true })
      }
    })

    test('doctor prune --orphans: preview, then delete the selection', () => {
      const proj = project({
        'model/orphan.aontu': 'main: kit: name: "x"\n',
        'model/kept.aontu': 'main: kit: name: "y"\n',
      })
      try {
        const preview = json(run(['doctor', 'prune', '--orphans', '--json'], proj))
        deepStrictEqual(preview.orphanModel, ['kept.aontu', 'orphan.aontu'])
        deepStrictEqual(preview.removed, [])
        ok(Fs.existsSync(Path.join(proj, 'model', 'orphan.aontu')))

        const res = run(['doctor', 'prune', '--orphans', '--select', 'orphan.aontu', '--json'], proj)
        strictEqual(res.status, 0, res.stderr)
        deepStrictEqual(json(res).removed, ['orphan.aontu'])
        deepStrictEqual(json(res).remaining, ['kept.aontu'])
        strictEqual(Fs.existsSync(Path.join(proj, 'model', 'orphan.aontu')), false)
        ok(Fs.existsSync(Path.join(proj, 'model', 'kept.aontu')))
      }
      finally {
        Fs.rmSync(proj, { recursive: true, force: true })
      }
    })
  })


  describe('a broken project model', () => {

    const BROKEN: [string, string, RegExp][] = [
      ['a syntax error', 'main: kit: {\n  broken\n', /unexpected character/],
      ['an unresolved path', 'main: x: $.nope.missing\n', /Cannot resolve value/],
      ['a unify conflict', 'main: a: string\nmain: a: 1\n', /Cannot unify/],
    ]

    for (const [label, model, detail] of BROKEN) {

      test(label + ' is reported, not dumped', () => {
        const proj = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-badmodel-'))
        try {
          Fs.mkdirSync(Path.join(proj, 'model'), { recursive: true })
          Fs.writeFileSync(Path.join(proj, 'model', 'sdk.aontu'), model)

          const res = run(['doctor'], proj)
          const out = String(res.stdout) + String(res.stderr)

          strictEqual(res.status, 1, 'expected a non-zero exit: ' + out)

          match(out, /Model Error: \.\/model\/sdk\.aontu/, out)

          // aontu's own diagnostic is the useful half and is passed through
          // untouched — wrapping it must not swallow it.
          match(out, detail, out)

          // The regression itself: no stack, no error-object dump.
          doesNotMatch(out, /at resolveModel/, 'printed a stack trace: ' + out)
          doesNotMatch(out, /AontuError/, 'leaked the raw error: ' + out)
        }
        finally {
          Fs.rmSync(proj, { recursive: true, force: true })
        }
      })
    }

  })

})
