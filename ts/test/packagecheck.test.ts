
import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { checkPackage } from '../dist/action/check.js'
import { needsModel } from '../dist/action/dispatch.js'


const SCAFFOLD = Path.resolve(__dirname, '..', 'project', '.sdk')


function silentLog(): any {
  const noop = () => { }
  const log: any = {
    info: noop, debug: noop, warn: noop, error: noop, trace: noop, fatal: noop,
  }
  log.child = () => log
  return log
}


function actx(folder: string = '.'): any {
  return {
    fs: () => Fs,
    log: silentLog(),
    folder,
    model: { main: {} },
    url: '',
    opts: {},
    jostraca: null,
  }
}


// A package that is CORRECT, so that each test can break one thing.
//
// The target is the bundled `go` renamed — a real target, model, components
// and templates — because a hand-written stub would pass checks the real
// thing fails and vice versa.
function makePackage(edit?: (dir: string) => void): string {
  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-check-'))
  const sdk = Path.join(dir, '.sdk')

  Fs.mkdirSync(Path.join(sdk, 'model', 'target'), { recursive: true })
  Fs.mkdirSync(Path.join(sdk, 'model', 'feature'), { recursive: true })

  Fs.cpSync(Path.join(SCAFFOLD, 'src', 'cmp', 'go'),
    Path.join(sdk, 'src', 'cmp', 'iotgo'), { recursive: true })
  Fs.cpSync(Path.join(SCAFFOLD, 'tm', 'go'),
    Path.join(sdk, 'tm', 'iotgo'), { recursive: true })

  Fs.writeFileSync(Path.join(sdk, 'model', 'target', 'iotgo.aontu'),
    Fs.readFileSync(Path.join(SCAFFOLD, 'model', 'target', 'go.aontu'), 'utf8')
      .replace(/target: go:/g, 'target: iotgo:'))

  Fs.cpSync(Path.join(SCAFFOLD, 'model', 'feature', 'retry.aontu'),
    Path.join(sdk, 'model', 'feature', 'retry.aontu'))

  Fs.writeFileSync(Path.join(dir, 'sdkgen-package.json'),
    JSON.stringify({
      sdkgen: { package: 1 },
      name: '@acme/sdkgen-iot',
      version: '1.4.0',
      provides: { target: ['iotgo'], feature: ['retry'] },
    }, null, 2))

  if (null != edit) {
    edit(dir)
  }

  return dir
}


function check(edit?: (dir: string) => void): any {
  const dir = makePackage(edit)
  try {
    return checkPackage(dir, actx())
  }
  finally {
    Fs.rmSync(dir, { recursive: true, force: true })
  }
}


function points(report: any, level?: string): string[] {
  return report.findings
    .filter((f: any) => null == level || level === f.level)
    .map((f: any) => f.point)
}


function noted(report: any, point: string): string {
  return report.findings
    .filter((f: any) => point === f.point)
    .map((f: any) => f.note).join('\n')
}


function modelFile(dir: string, kind: string, name: string): string {
  return Path.join(dir, '.sdk', 'model', kind, name + '.aontu')
}


function editModel(
  dir: string, kind: string, name: string, edit: (src: string) => string,
) {
  const file = modelFile(dir, kind, name)
  const src = String(Fs.readFileSync(file, 'utf8'))
  const edited = edit(src)
  ok(src !== edited, 'the edit found nothing to change in ' + name + '.aontu')
  Fs.writeFileSync(file, edited)
}


function writeManifest(dir: string, manifest: any) {
  Fs.writeFileSync(Path.join(dir, 'sdkgen-package.json'),
    JSON.stringify(manifest, null, 2))
}


describe('package check — the shipped scaffold', () => {

  test('the bundled package passes its own battery', () => {
    // ts/project IS an sdkgen package, which is what keeps the bundled and
    // external paths on the same code. If the battery cannot pass it, either
    // the scaffold is broken or a check is over-strict — and an over-strict
    // check would fire on every author's package too.
    const report = checkPackage('project', actx())

    deepStrictEqual(
      report.findings.filter((f: any) => 'error' === f.level).map(
        (f: any) => f.point + ': ' + f.note),
      [],
      'the bundled scaffold fails package check')

    strictEqual(report.ok, true)
  })


  test('no warning either, over 27 targets and 18 features', () => {
    // Warnings are the false-positive surface: `feature-source-unrecognised`
    // walks every feature directory of every target, where the shared
    // machinery lives (`feature_options.go`, `mod.rs`, `support.rs`,
    // `BaseFeature.cs`). One noisy rule and the battery gets ignored.
    const report = checkPackage('project', actx())

    deepStrictEqual(
      report.findings.map((f: any) => f.level + ' ' + f.point + ': ' + f.note),
      [])
  })

})


describe('package check — a well-formed package', () => {

  test('a correct package has nothing to report', () => {
    const report = check()

    deepStrictEqual(report.findings.map((f: any) => f.point + ': ' + f.note), [])
    strictEqual(report.ok, true)
  })


  test('an unresolvable ref says where it looked', () => {
    throws(() => checkPackage('@acme/nope', actx()),
      /Package not found[\s\S]*node_modules[\s\S]*nope/)
  })


  test('`package check` is the one verb that runs without a project model', () => {
    strictEqual(needsModel(['package', 'check']), false)
    strictEqual(needsModel(['package', 'add', '@acme/sdkgen-iot']), true)
    strictEqual(needsModel(['target', 'add', 'go']), true)
    strictEqual(needsModel(['doctor']), true)
  })

})


describe('package check — the model rules', () => {

  test('a slash comment is reported by LINE, once', () => {
    const report = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        src.replace('main: kit: target: iotgo: {',
          '// a consumer cannot parse this\nmain: kit: target: iotgo: {')))

    ok(points(report).includes('model-slash-comment'), points(report).join(','))
    ok(/: \d+: `\/\/ a consumer cannot parse this`/.test(
      noted(report, 'model-slash-comment')), noted(report, 'model-slash-comment'))

    ok(!points(report).includes('model-parse'), points(report).join(','))
    strictEqual(report.ok, false)
  })


  test('a line-comment token declared as a STRING is not a comment', () => {
    // The false positive that makes this check unshippable if got wrong:
    // every C-family target declares its own line-comment token, and the
    // shipped models use both quoting styles (`"//"` in go).
    const report = check()

    ok(/comment: line: ["']\/\/["']/.test(String(Fs.readFileSync(
      Path.join(SCAFFOLD, 'model', 'target', 'go.aontu'), 'utf8'))),
      'fixture assumption: go declares a // line-comment token')

    ok(!points(report).includes('model-slash-comment'))
  })


  test('a missing provenance anchor is an error', () => {
    const report = check((dir) =>
      editModel(dir, 'feature', 'retry', (src) =>
        src.replace("base: 'BASE'", '')))

    ok(points(report).includes('model-anchor-missing'), points(report).join(','))
    ok(/package update/.test(noted(report, 'model-anchor-missing')))
  })


  test('the anchor must be a LINE, not a substring somewhere', () => {
    // `database: 'BASE'` contains the anchor text. A substring test passes,
    // the stamp then rewrites THAT line, and the installed item records no
    // usable `base` — with the check having called the file fine. The same
    // exact-line rule doctor already enforces.
    for (const decoy of ["database: 'BASE'", "  # keep base: 'BASE' here"]) {
      const report = check((dir) =>
        editModel(dir, 'feature', 'retry', (src) =>
          src.replace("base: 'BASE'", decoy)))

      ok(points(report).includes('model-anchor-missing'),
        decoy + ' satisfied the anchor check: ' + points(report).join(','))
    }
  })


  test('a key the base schema requires and the file omits', () => {
    const report = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        src.replace(/^\s*ext:.*$/m, '')))

    ok(points(report).includes('model-schema'), points(report).join(','))
    ok(/ext/.test(noted(report, 'model-schema')), noted(report, 'model-schema'))
  })


  test('a feature missing its schema-required title', () => {
    const report = check((dir) =>
      editModel(dir, 'feature', 'retry', (src) =>
        src.replace(/^\s*title:.*$/m, '')))

    ok(points(report).includes('model-schema'), points(report).join(','))
    ok(/title/.test(noted(report, 'model-schema')), noted(report, 'model-schema'))
  })


  test('a definition declaring a name other than its own', () => {
    // The mistake an author makes copying a bundled target: the file is
    // renamed, the key inside it is not. It compiles, it unifies, and it
    // installs an item the consumer's model never sees.
    const report = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        src.replace(/target: iotgo:/g, 'target: go:')))

    ok(points(report).includes('model-key-missing'), points(report).join(','))
    ok(/main: kit: target: iotgo:/.test(noted(report, 'model-key-missing')))
  })


  test('a target that pins a publication value the project owns', () => {
    const report = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        src.replace('main: kit: target: iotgo: {',
          "main: kit: target: iotgo: {\n  publish: registry: package: '@acme/pinned-by-the-package'")))

    ok(points(report).includes('target-publish-pinned'), points(report).join(','))
    ok(/cannot override/.test(noted(report, 'target-publish-pinned')))
  })


  test('a pin that EQUALS the probe value is still caught', () => {
    for (const [key, value] of [
      ['publish: tag: active', 'false'],
      ['publish: tag: active', 'true'],
      ['publish: registry: package', "'@acme/pinned'"],
    ]) {
      const report = check((dir) =>
        editModel(dir, 'target', 'iotgo', (src) =>
          src.replace('main: kit: target: iotgo: {',
            'main: kit: target: iotgo: {\n  ' + key + ': ' + value)))

      ok(points(report).includes('target-publish-pinned'),
        key + ': ' + value + ' passed: ' + points(report).join(','))
    }
  })


  test('a valid `#` comment that MENTIONS a slash comment is fine', () => {
    const report = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        '# some generated languages use // and /* */ comments\n' + src))

    ok(!points(report).includes('model-slash-comment'),
      noted(report, 'model-slash-comment'))
    ok(!points(report).includes('model-parse'), noted(report, 'model-parse'))
    strictEqual(report.ok, true)
  })


  test('a `#` inside a STRING does not hide a real slash comment', () => {
    const report = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        src.replace('main: kit: target: iotgo: {',
          "main: kit: target: iotgo: {\n  title: 'a # in a string' // real")))

    ok(points(report).includes('model-slash-comment'), points(report).join(','))
  })


  test('per-target deps under the slot nothing reads', () => {
    // `feature.<f>.target.<t>.deps` is schema-legal — every target model
    // declares that slot — so aontu reports nothing and the dependency simply
    // never reaches the generated manifest.
    const report = check((dir) =>
      editModel(dir, 'feature', 'retry', (src) =>
        src.replace('main: kit: feature: retry: {',
          "main: kit: feature: retry: {\n  target: iotgo: deps: 'gobreaker': " +
          "{ active: true, version: 'v1' }")))

    ok(points(report).includes('feature-deps-misplaced'), points(report).join(','))
    ok(/deps: iotgo:/.test(noted(report, 'feature-deps-misplaced')),
      noted(report, 'feature-deps-misplaced'))

    strictEqual(report.ok, true)
  })


  test('a target with no title warns, and the check still passes', () => {
    const report = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) => src.replace(/^\s*title:.*$/m, '')))
    ok(points(report, 'warn').includes('target-title-missing'), points(report).join(','))
    ok(!points(report, 'error').includes('target-title-missing'), points(report).join(','))
    ok(/`iotgo`/.test(noted(report, 'target-title-missing')), noted(report, 'target-title-missing'))
  })


  const MANIFEST_BASE = {
    sdkgen: { package: 1 },
    name: '@acme/sdkgen-iot',
    version: '1.4.0',
    provides: { target: ['iotgo'], feature: ['retry'] },
  }

  const TERM = "\n  term: { word: 'Seneca provider', noun: 'Seneca provider' }"

  const surfaced = (word: string, manifest: any = MANIFEST_BASE, term: string = '') => check((dir) => {
    editModel(dir, 'target', 'iotgo', (src) =>
      src.replace('main: kit: target: iotgo: {',
        "main: kit: target: iotgo: {\n  surface: '" + word + "'" + term))
    writeManifest(dir, manifest)
  })


  // Generation reads a word neither it nor the target words as unknown, so the
  // check warns instead of failing the pack.
  test('a surface outside the word list warns, naming this release, and fails nothing', () => {
    const odd = surfaced('banana')
    ok(points(odd, 'warn').includes('target-surface-unknown'), points(odd).join(','))
    ok(/`banana`, which sdkgen \d+\.\d+\.\d+ does not word itself \(sdk, cli, mcp\)/
      .test(noted(odd, 'target-surface-unknown')),
      noted(odd, 'target-surface-unknown'))
    ok(!points(odd).includes('target-facts'), noted(odd, 'target-facts'))
    strictEqual(odd.ok, true)

    ok(points(surfaced('seneca-provider'), 'warn').includes('target-surface-unknown'))
    ok(!points(surfaced('seneca-provider', MANIFEST_BASE, TERM)).includes('target-surface-unknown'))
  })


  test('a target\'s own term names the release that reads it, while the floor admits older ones', () => {
    const floor = (range: string) =>
      surfaced('seneca-provider', { ...MANIFEST_BASE, engines: { sdkgen: range } }, TERM)

    const low = floor('>=4.41.1')
    ok(points(low, 'info').includes('target-term-since'), points(low).join(','))
    ok(/`seneca-provider` with its own `term`, which sdkgen reads from 4\.80\.0; `engines.sdkgen` `>=4\.41\.1` admits older releases/
      .test(noted(low, 'target-term-since')), noted(low, 'target-term-since'))
    strictEqual(low.ok, true)

    ok(!points(floor('>=4.80.0')).includes('target-term-since'))
    ok(!points(floor('>=4.41.1')).includes('target-surface-since'))
  })


  test('a term on a surface sdkgen words itself warns that it is ignored', () => {
    const cli = surfaced('cli', { ...MANIFEST_BASE, engines: { sdkgen: '>=4.80.0' } }, TERM)
    ok(points(cli, 'warn').includes('target-term-ignored'), points(cli).join(','))
    ok(/`cli`, which sdkgen words itself, so its `term` is ignored/.test(noted(cli, 'target-term-ignored')),
      noted(cli, 'target-term-ignored'))
    strictEqual(cli.ok, true)
    ok(!points(surfaced('cli')).includes('target-term-ignored'))
  })


  test('a known surface word names the release that reads it, while the floor admits older ones', () => {
    const floor = (range: string) =>
      surfaced('cli', { ...MANIFEST_BASE, engines: { sdkgen: range } })

    const low = floor('>=4.40.0')
    ok(points(low, 'info').includes('target-surface-since'), points(low).join(','))
    ok(/`cli`, which sdkgen reads from 4\.47\.0; `engines.sdkgen` `>=4\.40\.0` admits older releases/
      .test(noted(low, 'target-surface-since')), noted(low, 'target-surface-since'))
    strictEqual(low.ok, true)

    ok(!points(floor('>=4.47.0')).includes('target-surface-since'))
    ok(!points(floor('^4.47.0')).includes('target-surface-since'))
    ok(points(floor('>=3.0.0 <4.10.0')).includes('target-surface-since'))
    ok(points(surfaced('cli')).includes('target-surface-since'), 'no floor admits every release')
  })


  // The corpus tiers grade an SDK; a consumer runs no corpus.
  test('parity is CONSUMER exactly when the target is not an SDK', () => {
    const graded = (tier: string, word: string = '') => check((dir) => {
      if ('' !== word) {
        editModel(dir, 'target', 'iotgo', (src) =>
          src.replace('main: kit: target: iotgo: {',
            "main: kit: target: iotgo: {\n  surface: '" + word + "'"))
      }
      writeManifest(dir, { ...MANIFEST_BASE, parity: { iotgo: tier } })
    })

    const sdkConsumer = graded('CONSUMER')
    ok(points(sdkConsumer, 'error').includes('manifest-parity-surface'), points(sdkConsumer).join(','))
    ok(/CONSUMER grades a target that is not an SDK/.test(noted(sdkConsumer, 'manifest-parity-surface')),
      noted(sdkConsumer, 'manifest-parity-surface'))
    strictEqual(sdkConsumer.ok, false)

    const cliFull = graded('FULL', 'cli')
    ok(points(cliFull, 'error').includes('manifest-parity-surface'), points(cliFull).join(','))
    ok(/surface `cli`/.test(noted(cliFull, 'manifest-parity-surface')), noted(cliFull, 'manifest-parity-surface'))

    for (const [tier, word] of [['FULL', ''], ['UNCOVERED', 'sdk'], ['CONSUMER', 'cli'], ['CONSUMER', 'seneca-provider']]) {
      ok(!points(graded(tier, word)).includes('manifest-parity-surface'), tier + ' on ' + (word || 'sdk'))
    }
  })


  // Its main module imports the entity classes the phase writes.
  test('an SDK target with its entity phase off is an error', () => {
    const off = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        src.replace('main: kit: target: iotgo: {',
          "main: kit: target: iotgo: {\n  surface: 'sdk'\n  phase: entity: active: false")))
    ok(points(off, 'error').includes('target-entity-off'), points(off).join(','))
    ok(/Target "iotgo" is an SDK with its entity phase off/.test(noted(off, 'target-entity-off')),
      noted(off, 'target-entity-off'))

    const consumer = check((dir) =>
      editModel(dir, 'target', 'iotgo', (src) =>
        src.replace('main: kit: target: iotgo: {',
          "main: kit: target: iotgo: {\n  surface: 'cli'\n  phase: entity: active: false")))
    ok(!points(consumer).includes('target-entity-off'), points(consumer).join(','))
  })


  test('a hook the base schema does not list is an error', () => {
    const report = check((dir) =>
      editModel(dir, 'feature', 'retry', (src) =>
        src.replace('main: kit: feature: retry: {',
          'main: kit: feature: retry: {\n  hook: PreRequst: active: true')))

    ok(points(report, 'error').includes('feature-hook-unknown'), points(report).join(','))
    ok(/PreRequst/.test(noted(report, 'feature-hook-unknown')),
      noted(report, 'feature-hook-unknown'))
    strictEqual(report.ok, false)
  })


  test('the deps SLOT every target model declares is not a finding', () => {
    const report = check()

    ok(!points(report).includes('feature-deps-misplaced'))
  })

})


describe('package check — a feature option with no default', () => {

  const withOption = (decl: string) => (dir: string) =>
    editModel(dir, 'feature', 'retry', (src: string) =>
      src.replace('      retries: *2 | number\n', (line: string) => line + '      ' + decl + '\n'))

  test('is reported as required, not as a parse failure', () => {
    const report = check(withOption('product: string'))

    deepStrictEqual(points(report, 'error'), [], noted(report, 'model-parse'))
    deepStrictEqual(points(report).filter((p: string) => 'feature-option-required' === p),
      ['feature-option-required'])
    ok(/option `product` is declared with no default, so it is required/
      .test(noted(report, 'feature-option-required')), noted(report, 'feature-option-required'))
    strictEqual(report.ok, true)
  })

  test('names each one, whatever its type', () => {
    const report = check(withOption('product: string, count: number, mode: string | number, ' +
      'limits: { max: integer }'))

    deepStrictEqual(points(report, 'error'), [], noted(report, 'model-parse'))
    const named = noted(report, 'feature-option-required')
    for (const option of ['count', 'limits', 'mode', 'product']) {
      ok(named.includes('option `' + option + '`'), option + ': ' + named)
    }
  })

  test('the rest of the battery still reads the file', () => {
    const report = check((dir: string) => {
      withOption('product: string')(dir)
      editModel(dir, 'feature', 'retry', (src: string) =>
        src.replace("  title: \"Retry\"\n", ''))
    })

    ok(points(report, 'error').includes('model-schema'), points(report).join(', '))
    ok(!points(report).includes('model-parse'), points(report).join(', '))
  })

  test('a value that conflicts is still a parse failure', () => {
    const report = check(withOption('retries: "two"'))
    ok(points(report, 'error').includes('model-parse'), points(report).join(', '))
    ok(!points(report).includes('feature-option-required'))
  })
})


describe('package check — the manifest', () => {

  test('a claim with nothing behind it', () => {
    const report = check((dir) => writeManifest(dir, {
      sdkgen: { package: 1 },
      name: '@acme/sdkgen-iot',
      provides: { target: ['iotgo', 'ghost'], feature: ['retry'] },
    }))

    ok(points(report, 'error').includes('manifest-item-missing'),
      points(report).join(','))
    strictEqual(report.ok, false)
  })


  test('something on disk nobody claims is a warning, not an error', () => {
    const report = check((dir) => writeManifest(dir, {
      sdkgen: { package: 1 },
      name: '@acme/sdkgen-iot',
      provides: { target: ['iotgo'] },
    }))

    ok(points(report, 'warn').includes('manifest-item-unclaimed'),
      points(report).join(','))
    strictEqual(report.ok, true)
  })


  test('no manifest is a warning, and the battery still runs', () => {
    const report = check((dir) => {
      Fs.rmSync(Path.join(dir, 'sdkgen-package.json'))
      editModel(dir, 'feature', 'retry', (src) => src.replace("base: 'BASE'", ''))
    })

    ok(points(report, 'warn').includes('manifest-absent'), points(report).join(','))
    ok(points(report, 'error').includes('model-anchor-missing'),
      points(report).join(','))
  })


  test('a manifest that is not JSON', () => {
    const report = check((dir) =>
      Fs.writeFileSync(Path.join(dir, 'sdkgen-package.json'), '{ nope'))

    deepStrictEqual(points(report), ['manifest-unreadable'])
    strictEqual(report.ok, false)
  })


  test('a malformed `provides` REPORTS, and does not throw', () => {
    // The manifest is the one input here nobody validated first, and
    // `provides: { target: 42 }` is a manifest a person can write. Spreading
    // it threw `claimed is not iterable` — a stack trace out of the verb
    // whose whole job is actionable findings.
    for (const provides of [
      { target: 42 },
      { target: 'iotgo' },
      { target: null },
      { target: [1, 2] },
    ]) {
      const report = check((dir) => writeManifest(dir, {
        sdkgen: { package: 1 }, name: '@acme/sdkgen-iot', provides,
      }))

      ok(points(report, 'error').some((p: string) => p.startsWith('manifest-')),
        JSON.stringify(provides) + ' produced ' + points(report).join(','))
      strictEqual(report.ok, false)
    }
  })


  test('a malformed `targetsSupported` does not throw either', () => {
    const report = check((dir) => writeManifest(dir, {
      sdkgen: { package: 1 },
      name: '@acme/sdkgen-iot',
      provides: { target: ['iotgo'], feature: ['retry'] },
      targetsSupported: { retry: 'iotgo' },
    }))

    ok(!points(report).includes('feature-source-undelivered'),
      points(report).join(','))
  })

})


describe('package check — feature source', () => {

  test('declared coverage with nothing behind it', () => {
    const report = check((dir) => writeManifest(dir, {
      sdkgen: { package: 1 },
      name: '@acme/sdkgen-iot',
      provides: { target: ['iotgo'], feature: ['retry'] },
      targetsSupported: { retry: ['iotgo', 'rb'] },
    }))

    const note = noted(report, 'feature-source-undelivered')
    ok(/rb/.test(note), note)
    ok(!/iotgo/.test(note), note)
  })


  test('a feature-shaped file no catalogue knows', () => {
    const report = check((dir) =>
      Fs.writeFileSync(
        Path.join(dir, '.sdk', 'tm', 'iotgo', 'feature', 'mystery_feature.go'),
        'package feature\n'))

    ok(points(report).includes('feature-source-unrecognised'),
      points(report).join(','))
    ok(/mystery/.test(noted(report, 'feature-source-unrecognised')))
  })


  test('`base` is never a stray, and neither is shared machinery', () => {
    // `base` is the foundation every feature extends and has no model file,
    // so it is in no catalogue — and `feature_options.go` is machinery whose
    // derived name is a feature nobody declares either. Both live in the
    // bundled go tree this fixture copies.
    const report = check()

    ok(Fs.existsSync(Path.join(SCAFFOLD, 'tm', 'go', 'feature', 'base_feature.go')),
      'fixture assumption: go ships base_feature.go')

    ok(!points(report).includes('feature-source-unrecognised'),
      noted(report, 'feature-source-unrecognised'))
  })


  test('source for a feature the package does NOT provide is not a stray', () => {
    // A package shipping a copy of a bundled target ships source for every
    // bundled feature. Those are known to the CONSUMER's catalogue, not to
    // the package's own — reading only the package's would fire on all of
    // them.
    const dir = makePackage()
    try {
      ok(!Fs.existsSync(Path.join(dir, '.sdk', 'model', 'feature', 'log.aontu')),
        'fixture assumption: the package does not provide log')

      ok(Fs.existsSync(
        Path.join(SCAFFOLD, 'tm', 'go', 'feature', 'log_feature.go')),
        'fixture assumption: go ships log source')

      const report = checkPackage(dir, actx())

      ok(!points(report).includes('feature-source-unrecognised'),
        noted(report, 'feature-source-unrecognised'))
    }
    finally {
      Fs.rmSync(dir, { recursive: true, force: true })
    }
  })

})


describe('package check — the features a target carries', () => {

  const carrying = (map: string) => (dir: string) => editModel(dir, 'target', 'iotgo',
    (src: string) => src + '\nmain: kit: target: iotgo: feature: carries: ' + map + '\n')

  test('a name no feature has is a warning', () => {
    const report = check(carrying('{ retyr: true, log: true }'))
    deepStrictEqual(points(report).filter((p: string) => 'target-carries-unknown' === p),
      ['target-carries-unknown'])
    ok(/defines: retyr \(/.test(noted(report, 'target-carries-unknown')),
      noted(report, 'target-carries-unknown'))
    strictEqual(report.findings.find((f: any) => 'target-carries-unknown' === f.point).level, 'warn')
  })

  test('the package\'s own features and sdkgen\'s pass', () => {
    const report = check(carrying('{ retry: true, log: true, secrets: false }'))
    ok(!points(report).includes('target-carries-unknown'), noted(report, 'target-carries-unknown'))
  })
})
