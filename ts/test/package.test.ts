
import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual, rejects } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import {
  package_add, package_update, action_package, npmFetchArgs,
} from '../dist/action/package.js'
import { ACTION_MAP, actionNames } from '../dist/action/dispatch.js'
import { COPY_LOG, fingerprint } from '../dist/action/copies.js'
import { doctor, copyCheck } from '../dist/action/doctor.js'
import { Jostraca } from 'jostraca'
import {
  SCAFFOLD, SCAFFOLD_BASE, ROOT, makeProject, recordLog, targetRef,
  target_add, feature_add,
} from './actionharness'


// A package providing one target (the bundled `go`, renamed) and one feature
// (the bundled `retry`). That is the shape of a real language package: it
// implements the standard feature set rather than redefining it, and here it
// also ships one feature of its own so both kinds are exercised.
function makePackage(manifest?: any): string {
  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-pkg-'))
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

  // Components are dispatched by convention, so their names follow the target.
  const cmpdir = Path.join(sdk, 'src', 'cmp', 'iotgo')
  for (const f of Fs.readdirSync(cmpdir)) {
    if (f.endsWith('_go.ts')) {
      Fs.renameSync(Path.join(cmpdir, f),
        Path.join(cmpdir, f.replace(/_go\.ts$/, '_iotgo.ts')))
    }
  }

  Fs.writeFileSync(Path.join(dir, 'sdkgen-package.json'),
    JSON.stringify(manifest ?? {
      sdkgen: { package: 1 },
      name: '@acme/sdkgen-iot',
      version: '1.4.0',
      provides: { target: ['iotgo'], feature: ['retry'] },
    }, null, 2))

  return dir
}


async function addPackage(
  pkg: string, flags: any = {}, opts: any = {},
): Promise<any> {
  const project = makeProject(opts)
  project.actx.flags = flags
  await package_add([pkg], project.actx)
  return project
}


describe('package add', () => {

  test('installs everything the manifest provides', async () => {
    const pkg = makePackage()
    try {
      const project = await addPackage(pkg)
      const files = project.files()

      ok(files.includes('model/target/iotgo.aontu'), 'the target is missing')
      ok(files.includes('model/feature/retry.aontu'), 'the feature is missing')
      ok(files.some((f: string) => f.startsWith('src/cmp/iotgo/')),
        'no components were copied')
      ok(files.some((f: string) => f.startsWith('tm/iotgo/')),
        'no templates were copied')

      const tindex = String(project.fs.readFileSync(
        ROOT + '/model/target/target-index.aontu', 'utf8'))
      ok(tindex.includes('@"./iotgo.aontu"'), 'target index: ' + tindex)

      const findex = String(project.fs.readFileSync(
        ROOT + '/model/feature/feature-index.aontu', 'utf8'))
      ok(findex.includes('@"./retry.aontu"'), 'feature index: ' + findex)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('records the package as provenance', async () => {
    // The point of the whole manifest: an installed item says which package
    // supplied it, so `package update` has something to act on.
    const pkg = makePackage()
    try {
      const project = await addPackage(pkg)

      const src = String(project.fs.readFileSync(
        ROOT + '/model/target/iotgo.aontu', 'utf8'))

      ok(src.includes("package: '@acme/sdkgen-iot'"),
        'no package provenance recorded:\n' + src.split('\n').slice(0, 12).join('\n'))
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('is EQUIVALENT to adding the items by hand', async () => {
    // The design's central claim: `package add` is not a second pipeline. If
    // the two ever produce different trees, one of them is wrong and nobody
    // would know which.
    const pkg = makePackage()
    try {
      const viaPackage = await addPackage(pkg)

      const byHand = makeProject({})
      await target_add([Path.join(pkg, 'iotgo')], byHand.actx)
      byHand.actx.model.main.kit.target = {
        iotgo: { name: 'iotgo', base: Path.join(pkg, '.sdk') },
      }
      await feature_add([Path.join(pkg, 'retry')], byHand.actx)

      deepStrictEqual(viaPackage.files(), byHand.files(),
        '`package add` and the equivalent hand-typed adds wrote ' +
        'different trees')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('TARGETS before features', async () => {
    // `feature add` fans a feature's source out across the targets already in
    // the model, so a feature installed first would find none of the
    // package's own targets and silently ship no source for them.
    const pkg = makePackage()
    try {
      const log = recordLog()
      const project = await addPackage(pkg, {}, { log })

      ok(project.files().some(
        (f: string) => f.includes('tm/iotgo/') && f.includes('retry')),
        'no retry source landed in the package\'s own target: ' +
        project.files().filter((f: string) => f.includes('retry')).join(', '))

      ok(!log.lines.some((l: any) => 'feature-source-missing' === l.point &&
        'iotgo' === l.target),
        'the feature was installed before the target it needed')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })
})


describe('package add: refusing before writing', () => {

  test('a manifest that LIES fails, having written nothing', async () => {
    const pkg = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
      provides: { target: ['iotgo', 'ghost'] },
    })
    try {
      const project = makeProject({})
      project.actx.flags = {}

      await rejects(() => package_add([pkg], project.actx),
        /does not match the package/)

      // THE point of validating first: `iotgo` is listed before `ghost` and
      // is perfectly installable, so a loop that validated per item would
      // have written it and then thrown.
      deepStrictEqual(
        project.files().filter((f: string) => f.includes('iotgo')), [],
        'a partial install was left behind')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('no manifest says which command to use instead', async () => {
    const pkg = makePackage()
    try {
      Fs.rmSync(Path.join(pkg, 'sdkgen-package.json'))

      const project = makeProject({})
      project.actx.flags = {}

      await rejects(() => package_add([pkg], project.actx),
        /No package manifest[\s\S]*target add/,
        'the error did not point at the direct-ref alternative')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('an unresolvable package lists where it looked', async () => {
    const project = makeProject({})
    project.actx.flags = {}

    await rejects(() => package_add(['@acme/nope'], project.actx),
      /Package not found[\s\S]*node_modules/,
      'the error did not say where it looked')
  })


  test('an incompatible engine range is refused, naming both', async () => {
    const pkg = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
      engines: { sdkgen: '>=99' },
      provides: { target: ['iotgo'] },
    })
    try {
      const project = makeProject({})
      project.actx.flags = {}

      await rejects(() => package_add([pkg], project.actx),
        /needs @voxgig\/sdkgen >=99, this is \d+\.\d+\.\d+/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('an UNPARSEABLE engine range warns and proceeds', async () => {
    // The failure direction that matters: refusing on a range nobody could
    // parse would block a package that works.
    const pkg = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
      engines: { sdkgen: 'latest-ish' },
      provides: { target: ['iotgo'] },
    })
    try {
      const log = recordLog()
      const project = await addPackage(pkg, {}, { log })

      ok(project.files().includes('model/target/iotgo.aontu'),
        'an unparseable range blocked the install')
      ok(log.lines.some((l: any) => 'package-engine-unparsed' === l.point),
        'it proceeded SILENTLY')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('incompatible spaced engine ranges fail without changing project files', async () => {
    for (const range of ['>= 99', '< 0.0.0', '>= 0.0.0 < 0.0.0']) {
      const pkg = makePackage({
        sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
        engines: { sdkgen: range },
        provides: { target: ['iotgo'], feature: ['retry'] },
      })
      try {
        const log = recordLog()
        const project = makeProject({ log })
        project.actx.flags = {}
        const before = project.vol.toJSON()

        await rejects(() => package_add([pkg], project.actx), (err: any) => {
          ok(err.message.includes('needs @voxgig/sdkgen ' + range + ', this is '))
          return true
        })
        deepStrictEqual(project.vol.toJSON(), before, range)
        ok(!log.lines.some((l: any) => 'package-engine-unparsed' === l.point), range)
      }
      finally {
        Fs.rmSync(pkg, { recursive: true, force: true })
      }
    }
  })


  test('a compatible spaced engine range installs without an unparsed warning', async () => {
    const pkg = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
      engines: { sdkgen: '>=\t1 < 99' },
      provides: { target: ['iotgo'] },
    })
    try {
      const log = recordLog()
      const project = await addPackage(pkg, {}, { log })

      ok(project.files().includes('model/target/iotgo.aontu'))
      ok(!log.lines.some((l: any) => 'package-engine-unparsed' === l.point))
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('unsupported spaced engine ranges still warn and proceed', async () => {
    for (const range of ['> = 1', '~> 1']) {
      const pkg = makePackage({
        sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
        engines: { sdkgen: range },
        provides: { target: ['iotgo'] },
      })
      try {
        const log = recordLog()
        const project = await addPackage(pkg, {}, { log })

        ok(project.files().includes('model/target/iotgo.aontu'), range)
        ok(log.lines.some((l: any) => 'package-engine-unparsed' === l.point), range)
      }
      finally {
        Fs.rmSync(pkg, { recursive: true, force: true })
      }
    }
  })


  test('a satisfied engine range installs quietly', async () => {
    const pkg = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
      engines: { sdkgen: '>=1' },
      provides: { target: ['iotgo'] },
    })
    try {
      const log = recordLog()
      const project = await addPackage(pkg, {}, { log })

      ok(project.files().includes('model/target/iotgo.aontu'))
      ok(!log.lines.some((l: any) => 'package-engine-unparsed' === l.point),
        'a range it understands was reported as unparseable')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })
})


describe('package add --only / --alias', () => {

  test('--only installs a subset', async () => {
    const pkg = makePackage()
    try {
      const project = await addPackage(pkg, { only: 'target:iotgo' })
      const files = project.files()

      ok(files.includes('model/target/iotgo.aontu'))
      ok(!files.includes('model/feature/retry.aontu'),
        '--only installed something it was not asked for')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a typo in --only is an ERROR naming what is provided', async () => {
    // Not a silent no-op. `--only target:iot-goo` installing nothing and
    // reporting success is exactly the failure this verb exists to remove.
    const pkg = makePackage()
    try {
      const project = makeProject({})
      project.actx.flags = { only: 'target:iotgoo' }

      await rejects(() => package_add([pkg], project.actx),
        /does not provide target:iotgoo[\s\S]*it provides: [\s\S]*iotgo/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('--only wants <kind>:<name>, and says so', async () => {
    const pkg = makePackage()
    try {
      const project = makeProject({})
      project.actx.flags = { only: 'iotgo' }

      await rejects(() => package_add([pkg], project.actx),
        /--only expects <kind>:<name>/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('--alias installs a target under a different name', async () => {
    const pkg = makePackage()
    try {
      const project = await addPackage(pkg,
        { only: 'target:iotgo', alias: 'iotgo=acmego' })
      const files = project.files()

      ok(files.includes('model/target/acmego.aontu'),
        'the alias was not installed: ' +
        files.filter((f: string) => f.startsWith('model/target/')).join(', '))
      ok(files.some((f: string) => f.startsWith('src/cmp/acmego/')),
        'components did not follow the alias')

      const src = String(project.fs.readFileSync(
        ROOT + '/model/target/acmego.aontu', 'utf8'))
      ok(src.includes("origname: 'iotgo'"),
        'the alias did not record where it came from')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('aliasing a FEATURE is refused with the reason', async () => {
    const pkg = makePackage()
    try {
      const project = makeProject({})
      project.actx.flags = { alias: 'retry=breaker' }

      await rejects(() => package_add([pkg], project.actx),
        /Feature aliasing is not supported/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('--alias for something not being installed is an error', async () => {
    const pkg = makePackage()
    try {
      const project = makeProject({})
      project.actx.flags = { only: 'target:iotgo', alias: 'retry=breaker' }

      await rejects(() => package_add([pkg], project.actx),
        /not among the items being installed/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('item flags are refused for several packages at once', async () => {
    // They name items, so applying them to each of several would install the
    // same alias twice.
    const project = makeProject({})
    project.actx.flags = { alias: 'iotgo=acmego' }

    await rejects(() => package_add(['a', 'b'], project.actx),
      /apply to a single package/)
  })
})


describe('package list', () => {

  test('groups installed items by the package that supplied them', async () => {
    const pkg = makePackage()
    try {
      const project = await addPackage(pkg)

      // What a reloaded project's model would carry, read back from the
      // provenance just written.
      const declared: any = {}
      for (const [kind, name] of [
        ['target', 'iotgo'], ['feature', 'retry'],
      ] as [string, string][]) {
        const src = String(project.fs.readFileSync(
          ROOT + '/model/' + kind + '/' + name + '.aontu', 'utf8'))
        declared[kind] = declared[kind] ?? {}
        declared[kind][name] = {
          name,
          base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
          package: (src.match(/^\s*package:\s*'([^']*)'/m) || [])[1],
        }
      }
      Object.assign(project.actx.model.main.kit, declared)

      const log = recordLog()
      project.actx.log = log

      const res: any = await action_package(['package', 'list'], project.actx)

      deepStrictEqual(res.report.packages, ['@acme/sdkgen-iot'])

      const entry = log.lines.find(
        (l: any) => 'package-list-entry' === l.point)
      ok(null != entry, 'nothing was reported')
      strictEqual(entry.version, '1.4.0',
        'the version was not read from the source on disk')
      deepStrictEqual(entry.items.map((i: any) => i.kind + ':' + i.name).sort(),
        ['feature:retry', 'target:iotgo'])
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('an item with no recorded package is still listed', async () => {
    // Omitting it would make `package list` quietly under-report a project
    // that predates provenance. "(unrecorded)" is more use than silence.
    const project = makeProject({})
    await target_add([targetRef('go')], project.actx)
    project.actx.model.main.kit.target = { go: { name: 'go' } }

    const log = recordLog()
    project.actx.log = log

    const res: any = await action_package(['package', 'list'], project.actx)

    deepStrictEqual(res.report.packages, ['(unrecorded)'])
  })


  test('an empty project says so rather than nothing', async () => {
    const project = makeProject({})
    const log = recordLog()
    project.actx.log = log

    await action_package(['package', 'list'], project.actx)

    ok(log.lines.some((l: any) => 'package-list-end' === l.point &&
      l.note.includes('nothing installed')))
  })
})


describe('package add: collisions and hostile inputs', () => {

  test('it REFUSES to overwrite a name from another source', async () => {
    // `add` is overwrite — that is how a resync works — but overwriting one
    // package's target with a different package's target of the same name is
    // not a resync. Done silently it replaces a working target's model,
    // components and templates with another's.
    const a = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
      provides: { target: ['iotgo'] },
    })
    const b = makePackage({
      sdkgen: { package: 1 }, name: '@other/sdkgen-b',
      provides: { target: ['iotgo'] },
    })
    try {
      const project = await addPackage(a)
      project.actx.flags = {}

      const before = project.files().length

      await rejects(() => package_add([b], project.actx),
        /Name collision, nothing installed[\s\S]*@acme\/sdkgen-a[\s\S]*--alias/,
        'the collision was not reported with both sources and a way out')

      strictEqual(project.files().length, before,
        'files were written despite the refusal')
    }
    finally {
      Fs.rmSync(a, { recursive: true, force: true })
      Fs.rmSync(b, { recursive: true, force: true })
    }
  })


  test('a RESYNC from the same source is not a collision', async () => {
    // The other half. If this failed, no project could ever update.
    const pkg = makePackage()
    try {
      const project = await addPackage(pkg)
      project.actx.flags = {}

      await package_add([pkg], project.actx)

      ok(project.files().includes('model/target/iotgo.aontu'))
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a package that STOPPED providing the name does not block the move',
    async () => {
      const a = makePackage({
        sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
        provides: { target: ['iotgo'] },
      })
      const b = makePackage({
        sdkgen: { package: 1 }, name: '@other/sdkgen-b',
        provides: { target: ['iotgo'] },
      })
      try {
        const project = await addPackage(a)
        project.actx.flags = {}

        Fs.writeFileSync(Path.join(a, 'sdkgen-package.json'),
          JSON.stringify({
            sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
            provides: { target: [] },
          }, null, 2))

        await package_add([b], project.actx)

        ok(project.files().includes('model/target/iotgo.aontu'),
          'the target was not installed from its new owner')
        strictEqual(
          project.actx.model.main.kit.target.iotgo.package, '@other/sdkgen-b',
          'provenance still names the package that dropped it')
      }
      finally {
        Fs.rmSync(a, { recursive: true, force: true })
        Fs.rmSync(b, { recursive: true, force: true })
      }
    })


  test('a record pointing at a source that is GONE does not block the move',
    async () => {
      const a = makePackage({
        sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
        provides: { target: ['iotgo'] },
      })
      const b = makePackage({
        sdkgen: { package: 1 }, name: '@other/sdkgen-b',
        provides: { target: ['iotgo'] },
      })
      try {
        const project = await addPackage(a)
        project.actx.flags = {}

        Fs.rmSync(a, { recursive: true, force: true })

        await package_add([b], project.actx)

        ok(project.files().includes('model/target/iotgo.aontu'),
          'the target was not installed after its old source vanished')
      }
      finally {
        Fs.rmSync(a, { recursive: true, force: true })
        Fs.rmSync(b, { recursive: true, force: true })
      }
    })


  test('an unaliased item whose model was RELOADED still collides', async () => {
    const a = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
      provides: { target: ['iotgo'] },
    })
    const b = makePackage({
      sdkgen: { package: 1 }, name: '@other/sdkgen-b',
      provides: { target: ['iotgo'] },
    })
    try {
      const project = await addPackage(a)
      project.actx.flags = {}

      // What a reload yields: the schema default, not the resolved name.
      project.actx.model.main.kit.target.iotgo.origname = ''

      await rejects(() => package_add([b], project.actx),
        /Name collision, nothing installed[\s\S]*@acme\/sdkgen-a/,
        'a live target was treated as stale because origname was empty')
    }
    finally {
      Fs.rmSync(a, { recursive: true, force: true })
      Fs.rmSync(b, { recursive: true, force: true })
    }
  })


  test('a MALFORMED incumbent manifest does not read as providing nothing',
    async () => {
      const a = makePackage({
        sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
        provides: { target: ['iotgo'] },
      })
      const b = makePackage({
        sdkgen: { package: 1 }, name: '@other/sdkgen-b',
        provides: { target: ['iotgo'] },
      })
      try {
        const project = await addPackage(a)
        project.actx.flags = {}

        // Parseable, shape-invalid: a string where a list belongs.
        Fs.writeFileSync(Path.join(a, 'sdkgen-package.json'),
          JSON.stringify({
            sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
            provides: { target: 'iotgo' },
          }, null, 2))

        await rejects(() => package_add([b], project.actx),
          /Name collision, nothing installed/,
          'a malformed manifest was read as providing nothing')
      }
      finally {
        Fs.rmSync(a, { recursive: true, force: true })
        Fs.rmSync(b, { recursive: true, force: true })
      }
    })


  test('two packages claiming one name in ONE command are caught', async () => {
    // Neither is installed yet, so each would conflict with nothing.
    const a = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-a',
      provides: { target: ['iotgo'] },
    })
    const b = makePackage({
      sdkgen: { package: 1 }, name: '@other/sdkgen-b',
      provides: { target: ['iotgo'] },
    })
    try {
      const project = makeProject({})
      project.actx.flags = {}

      await rejects(() => package_add([a, b], project.actx),
        /both @acme\/sdkgen-a and @other\/sdkgen-b provide it/)
    }
    finally {
      Fs.rmSync(a, { recursive: true, force: true })
      Fs.rmSync(b, { recursive: true, force: true })
    }
  })


  test('a LATER bad package stops the earlier good one', async () => {
    // The verb's guarantee is validation before writing. Applied per ref, it
    // would install the good package and then fail — the half-completed
    // command it exists to prevent.
    const good = makePackage()
    const bad = makePackage({
      sdkgen: { package: 1 }, name: '@other/sdkgen-bad',
      provides: { target: ['ghost'] },
    })
    try {
      const project = makeProject({})
      project.actx.flags = {}

      await rejects(() => package_add([good, bad], project.actx),
        /does not match the package/)

      deepStrictEqual(
        project.files().filter((f: string) => f.includes('iotgo')), [],
        'the first package was installed before the second was checked')
    }
    finally {
      Fs.rmSync(good, { recursive: true, force: true })
      Fs.rmSync(bad, { recursive: true, force: true })
    }
  })


  test('an alias that is not a NAME is refused', async () => {
    // The alias becomes a destination — `src/cmp/<alias>`, `tm/<alias>` —
    // and add overwrites what it writes, so `..` redirects the copy out of
    // the target's own directory and over unrelated scaffold.
    const pkg = makePackage()
    try {
      for (const bad of ['..', '../../elsewhere', 'a/b', '']) {
        const project = makeProject({})
        project.actx.flags = { only: 'target:iotgo', alias: 'iotgo=' + bad }

        await rejects(() => package_add([pkg], project.actx),
          /Invalid (target )?alias|--alias expects/,
          JSON.stringify(bad) + ' was accepted as an alias')
      }
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a path-like alias is refused on the DIRECT path too', async () => {
    const project = makeProject({})

    await rejects(
      () => target_add([targetRef('go') + '~..'], project.actx),
      /Invalid target alias/)
  })


  test('an item named like an Object property gets no phantom alias', async () => {
    // The name grammar admits `constructor`. On a plain object
    // `aliases['constructor']` is Object.prototype.constructor — truthy — so
    // an unaliased item had `~function Object() { … }` appended to its ref.
    const pkg = makePackage({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
      provides: { target: ['iotgo'] },
    })
    try {
      const project = makeProject({})
      project.actx.flags = { alias: 'iotgo=acmego' }
      await package_add([pkg], project.actx)

      const stray = project.files().filter((f: string) => f.includes('function'))
      deepStrictEqual(stray, [], 'an inherited property leaked into a path')
      ok(project.files().includes('model/target/acmego.aontu'))
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('an explicitly EMPTY --only is refused, not read as "everything"', async () => {
    // What a script gets from `--only=$ITEMS` with an empty variable.
    // Installing the whole package there is the opposite of what was asked,
    // at the one moment nobody is watching.
    const pkg = makePackage()
    try {
      for (const only of ['', '  ', ',', ' , ']) {
        const project = makeProject({})
        project.actx.flags = { only }

        await rejects(() => package_add([pkg], project.actx),
          /--only was given but selects nothing/,
          JSON.stringify(only) + ' installed everything')
      }
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })
})


describe('package update', () => {

  // A project with the fixture package installed, and its model carrying the
  // provenance a reloaded project would have.
  async function installed(pkg: string) {
    const project = await addPackage(pkg)

    const kit: any = project.actx.model.main.kit
    for (const [kind, name] of [
      ['target', 'iotgo'], ['feature', 'retry'],
    ] as [string, string][]) {
      const src = String(project.fs.readFileSync(
        ROOT + '/model/' + kind + '/' + name + '.aontu', 'utf8'))
      kit[kind] = kit[kind] ?? {}
      kit[kind][name] = {
        name, active: true,
        base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
        package: (src.match(/^\s*package:\s*'([^']*)'/m) || [])[1],
      }
    }

    return project
  }


  test('checks BEFORE it fetches', async () => {
    // The ordering, asserted directly rather than inferred from behaviour.
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      project.actx.model.main.kit.copies = 'overwrite'
      const order: string[] = []

      project.actx.fetchPackage = async () => { order.push('fetch') }

      // A local edit, so the pre-check has something to find.
      const path = Path.join(ROOT, 'model/target/iotgo.aontu')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

      project.actx.flags = {}

      await rejects(() => package_update(['@acme/sdkgen-iot'], project.actx),
        /differ from the installed source/)

      deepStrictEqual(order, [],
        'it fetched before checking — every item would then differ from the ' +
        'new source and the gate would fire on all of them')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('the refusal states BOTH readings, with an out for each', async () => {
    // A project from before the copy record: nothing distinguishes a local
    // edit from a copy that is merely stale because the source was updated
    // out of band. Asserting a fork it cannot diagnose would be worse than
    // saying so.
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      project.actx.model.main.kit.copies = 'overwrite'
      project.actx.fetchPackage = async () => { }
      project.actx.flags = {}
      project.fs.unlinkSync(Path.join(ROOT, COPY_LOG))

      const path = Path.join(ROOT, 'model/target/iotgo.aontu')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

      await rejects(() => package_update(['@acme/sdkgen-iot'], project.actx),
        /LOCAL EDITS[\s\S]*out of band[\s\S]*STALE[\s\S]*--force/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('with the copy record, a local edit is named as one', async () => {
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      project.actx.model.main.kit.copies = 'overwrite'
      project.actx.fetchPackage = async () => { }
      project.actx.flags = {}

      const path = Path.join(ROOT, 'model/target/iotgo.aontu')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

      await rejects(() => package_update(['@acme/sdkgen-iot'], project.actx),
        (err: any) => /changed in this project after an add wrote them/
          .test(err.message) && !/out of band/.test(err.message))
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('--force overwrites, and says what it discarded', async () => {
    const pkg = makePackage()
    try {
      const log = recordLog()
      const project = await installed(pkg)
      project.actx.log = log
      project.actx.fetchPackage = async () => { }
      project.actx.flags = { force: true }

      const path = Path.join(ROOT, 'model/target/iotgo.aontu')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

      await package_update(['@acme/sdkgen-iot'], project.actx)

      ok(!String(project.fs.readFileSync(path, 'utf8')).includes('# hand edit'),
        '--force did not actually re-add')
      ok(log.lines.some((l: any) => 'package-update-forced' === l.point),
        'it discarded a local edit SILENTLY')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a clean project updates with no --force needed', async () => {
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      let fetched = 0
      project.actx.fetchPackage = async () => { fetched++ }
      project.actx.flags = {}

      await package_update(['@acme/sdkgen-iot'], project.actx)

      strictEqual(fetched, 1, 'it did not fetch')
      ok(project.files().includes('model/target/iotgo.aontu'))
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('--no-fetch skips the fetch and still re-adds', async () => {
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      let fetched = 0
      project.actx.fetchPackage = async () => { fetched++ }
      project.actx.flags = { nofetch: true }

      await package_update(['@acme/sdkgen-iot'], project.actx)

      strictEqual(fetched, 0)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a FAILED fetch leaves the project untouched', async () => {
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      const before = project.files().length

      project.actx.fetchPackage = async () => {
        throw new Error('network is down')
      }
      project.actx.flags = {}

      await rejects(() => package_update(['@acme/sdkgen-iot'], project.actx),
        /network is down/)

      strictEqual(project.files().length, before,
        'a failed fetch left a partial re-add behind')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('it updates what the PROJECT installed, not what the package lists',
    async () => {
      // A project may hold a subset (`--only`) or an alias the package never
      // mentions. Asking the package would refresh things the project does
      // not have and miss the ones it renamed.
      const pkg = makePackage()
      try {
        const project = makeProject({})
        project.actx.flags = { only: 'target:iotgo' }
        await package_add([pkg], project.actx)

        const src = String(project.fs.readFileSync(
          ROOT + '/model/target/iotgo.aontu', 'utf8'))
        project.actx.model.main.kit.target = {
          iotgo: {
            name: 'iotgo',
            base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
            package: '@acme/sdkgen-iot',
          },
        }

        project.actx.fetchPackage = async () => { }
        project.actx.flags = {}

        await package_update(['@acme/sdkgen-iot'], project.actx)

        ok(!project.files().includes('model/feature/retry.aontu'),
          'update installed a feature the project had chosen not to have')
      }
      finally {
        Fs.rmSync(pkg, { recursive: true, force: true })
      }
    })


  test("an ALIASED item's model file is kept, and the skip is reported",
    async () => {
      // That file is the one a project is MEANT to edit — it is how an alias
      // is differentiated — so an update must not rewrite it. Saying so is
      // what stops upstream model changes being silently never applied.
      const pkg = makePackage()
      try {
        const project = makeProject({})
        project.actx.flags = { only: 'target:iotgo', alias: 'iotgo=acmego' }
        await package_add([pkg], project.actx)

        const path = Path.join(ROOT, 'model/target/acmego.aontu')
        project.fs.writeFileSync(path,
          String(project.fs.readFileSync(path, 'utf8')) +
          '\n# my differentiation\n')

        const src = String(project.fs.readFileSync(path, 'utf8'))
        project.actx.model.main.kit.target = {
          acmego: {
            name: 'acmego', origname: 'iotgo',
            base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
            package: '@acme/sdkgen-iot',
          },
        }

        const log = recordLog()
        project.actx.log = log
        project.actx.fetchPackage = async () => { }
        project.actx.flags = {}

        await package_update(['@acme/sdkgen-iot'], project.actx)

        ok(String(project.fs.readFileSync(path, 'utf8'))
          .includes('# my differentiation'),
          "the alias's own model file was overwritten")
        ok(log.lines.some(
          (l: any) => 'package-update-alias-model-kept' === l.point),
          'the skip was not reported, so upstream model changes would be ' +
          'silently never applied')
      }
      finally {
        Fs.rmSync(pkg, { recursive: true, force: true })
      }
    })


  test('a package this project does not have says so', async () => {
    const project = makeProject({})
    project.actx.flags = {}

    await rejects(() => package_update(['@acme/nope'], project.actx),
      /Nothing installed from @acme\/nope[\s\S]*package list/)
  })


  test('a DRY RUN does not fetch', async () => {
    // The adders honour dryrun and write nothing, but an unconditional
    // `npm install --save-dev` rewrites package.json, the lockfile and
    // node_modules — mutating dependency state in the one mode whose whole
    // promise is that nothing changes, and reaching outside the project to
    // do it.
    const pkg = makePackage()
    try {
      const log = recordLog()
      const project = await installed(pkg)
      project.actx.log = log
      project.actx.opts = { dryrun: true }

      let fetched = 0
      project.actx.fetchPackage = async () => { fetched++ }
      project.actx.flags = {}

      await package_update(['@acme/sdkgen-iot'], project.actx)

      strictEqual(fetched, 0, 'a dry run fetched')
      ok(log.lines.some(
        (l: any) => 'package-update-dryrun-fetch' === l.point),
        'it skipped the fetch silently')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('the FETCHED version is validated before it is installed', async () => {
    const pkg = makePackage()
    try {
      const project = await installed(pkg)

      // The fetch "brings in" an incompatible release.
      project.actx.fetchPackage = async () => {
        Fs.writeFileSync(Path.join(pkg, 'sdkgen-package.json'),
          JSON.stringify({
            sdkgen: { package: 1 }, name: '@acme/sdkgen-iot',
            version: '9.0.0', engines: { sdkgen: '>=99' },
            provides: { target: ['iotgo'], feature: ['retry'] },
          }))
      }
      project.actx.flags = {}

      await rejects(() => package_update(['@acme/sdkgen-iot'], project.actx),
        /needs @voxgig\/sdkgen >=99/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a fetch saves the tilde range the scaffold writes', () => {
    deepStrictEqual(npmFetchArgs('@voxgig/sdkgen'), [
      'install', '--save-dev', '--save-exact=false', '--save-prefix=~', '@voxgig/sdkgen@latest',
    ])
  })


  test('a LOCAL source is not fetched with npm', async () => {
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      project.actx.flags = {}
      // No injected fetcher: this is the real default path's decision.
      delete (project.actx as any).fetchPackage

      await rejects(() => package_update(['@acme/sdkgen-iot'], project.actx),
        /which npm does not manage[\s\S]*--no-fetch/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a feature the TARGET fan-out will rewrite is in the gate', async () => {
    // `target_add` re-runs `feature_add` for every active feature, whoever
    // supplied it. So updating a TARGET package rewrites the model file of a
    // feature that came from somewhere else — and a scope of "this package's
    // items" never looked at it, so a local edit there was overwritten
    // without --force, by the command whose whole promise is that it asks.
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      project.actx.model.main.kit.copies = 'overwrite'

      // The feature now belongs to a DIFFERENT package, so it is outside the
      // updated package's own item set.
      project.actx.model.main.kit.feature.retry.package = '@other/sdkgen-feat'

      const path = Path.join(ROOT, 'model/feature/retry.aontu')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

      project.actx.fetchPackage = async () => { }
      project.actx.flags = {}

      await rejects(() => package_update(['@acme/sdkgen-iot'], project.actx),
        /model\/feature\/retry\.aontu/,
        'a feature the re-add will rewrite was outside the gate')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a feature package cannot overwrite its own overlay unasked', async () => {
    const pkg = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-cbpkg-'))
    try {
      const sdk = Path.join(pkg, '.sdk')
      Fs.mkdirSync(Path.join(sdk, 'model', 'feature'), { recursive: true })
      Fs.cpSync(Path.join(SCAFFOLD, 'model', 'feature', 'retry.aontu'),
        Path.join(sdk, 'model', 'feature', 'retry.aontu'))
      Fs.mkdirSync(Path.join(sdk, 'tm', 'go', 'feature'), { recursive: true })
      Fs.writeFileSync(
        Path.join(sdk, 'tm', 'go', 'feature', 'retry_feature.go'),
        'package feature\n')
      Fs.writeFileSync(Path.join(pkg, 'sdkgen-package.json'), JSON.stringify({
        sdkgen: { package: 1 }, name: '@acme/sdkgen-cb', version: '1.0.0',
        provides: { feature: ['retry'] },
      }))

      const project = makeProject({
        feature: { retry: { name: 'retry', active: true } },
        copies: 'overwrite',
      })
      project.actx.flags = {}
      await target_add([targetRef('go')], project.actx)
      project.actx.model.main.kit.target.go = { name: 'go', base: SCAFFOLD_BASE }

      await package_add([pkg], project.actx)

      const src = String(project.fs.readFileSync(
        ROOT + '/model/feature/retry.aontu', 'utf8'))
      project.actx.model.main.kit.feature.retry = {
        name: 'retry', active: true,
        base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
        package: '@acme/sdkgen-cb',
      }

      const path = Path.join(ROOT, 'tm/go/feature/retry_feature.go')
      project.fs.writeFileSync(path, '// MY EDIT\npackage feature\n')

      project.actx.fetchPackage = async () => { }

      await rejects(() => package_update(['@acme/sdkgen-cb'], project.actx),
        /differ from the installed source/,
        'a feature package overwrote its own overlay without asking')

      ok(String(project.fs.readFileSync(path, 'utf8')).includes('MY EDIT'),
        'the edit was destroyed')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('every package is checked before ANY is fetched', async () => {
    // `package update A,B` that finished A and then refused B would exit as
    // failed having already changed A's dependencies and .sdk.
    const pkg = makePackage()
    try {
      const project = await installed(pkg)
      project.actx.model.main.kit.copies = 'overwrite'

      project.actx.model.main.kit.feature.retry.package = '@acme/sdkgen-a'
      project.actx.model.main.kit.target.iotgo.package = '@other/sdkgen-b'

      // B's item is the edited one.
      const path = Path.join(ROOT, 'model/target/iotgo.aontu')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

      let fetched = 0
      project.actx.fetchPackage = async () => { fetched++ }
      project.actx.flags = {}

      await rejects(
        () => package_update(
          ['@acme/sdkgen-a', '@other/sdkgen-b'], project.actx),
        /differ from the installed source/)

      strictEqual(fetched, 0,
        'the first package was fetched before the second was checked')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })
})


describe('a declared package that is not installed', () => {

  const STATION = 'tm/go/feature/station_feature.go'

  // The bundled go target plus a `station` feature from its own package,
  // whose checkout is then removed: a fresh clone without the package.
  async function uninstalled() {
    const pkg = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-station-'))
    const sdk = Path.join(pkg, '.sdk')
    Fs.mkdirSync(Path.join(sdk, 'model', 'feature'), { recursive: true })
    Fs.writeFileSync(Path.join(sdk, 'model', 'feature', 'station.aontu'),
      Fs.readFileSync(Path.join(SCAFFOLD, 'model', 'feature', 'retry.aontu'),
        'utf8').replace(/\bretry\b/g, 'station'))
    Fs.mkdirSync(Path.join(sdk, 'tm', 'go', 'feature'), { recursive: true })
    Fs.writeFileSync(Path.join(sdk, 'tm', 'go', 'feature', 'station_feature.go'),
      'package feature\n')
    Fs.writeFileSync(Path.join(pkg, 'sdkgen-package.json'), JSON.stringify({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-station', version: '1.0.0',
      provides: { feature: ['station'] },
    }))

    const log = recordLog()
    const project = makeProject({ log })
    project.actx.flags = {}
    await target_add([targetRef('go')], project.actx)
    project.actx.model.main.kit.target.go = {
      name: 'go', base: SCAFFOLD_BASE, package: '@voxgig/sdkgen',
    }

    try {
      await package_add([pkg], project.actx)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }

    const src = String(project.fs.readFileSync(
      ROOT + '/model/feature/station.aontu', 'utf8'))
    project.actx.model.main.kit.feature.station = {
      name: 'station', active: true,
      base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
      package: '@acme/sdkgen-station',
    }

    ok(project.files().includes(STATION), 'the fixture did not install station')
    log.lines.length = 0

    return { project, log }
  }


  test('doctor reports the package unresolved, and its files not stale', async () => {
    const { project, log } = await uninstalled()

    const report: any = (await doctor(project.actx)).report

    deepStrictEqual(report.unresolved, ['feature/station'])
    deepStrictEqual(report.stale, [], 'its files were read as stale')
    strictEqual(report.ok, false, 'an item doctor cannot check passed')

    const note = log.lines.find((l: any) => 'doctor-unresolved' === l.point)
    ok(/@acme\/sdkgen-station[\s\S]*Install it/.test(note?.note), note?.note)

    const lines = await copyCheck(project.actx)
    ok(lines.some((l: string) => l.startsWith('feature station: declared from ' +
      '@acme/sdkgen-station')), lines.join('\n'))
    ok(!lines.some((l: string) => l.includes('package update @voxgig/sdkgen')),
      'generate recommended the update that deletes them: ' + lines.join('\n'))
  })


  test('updating another package keeps its files, and says so', async () => {
    const { project, log } = await uninstalled()
    project.actx.flags = { nofetch: true }

    await package_update(['@voxgig/sdkgen'], project.actx)

    ok(project.files().includes(STATION), 'the update deleted ' + STATION)

    const kept = log.lines.find((l: any) => 'target-template-kept' === l.point)
    ok(kept?.files.includes('feature/station_feature.go'), JSON.stringify(kept))
    strictEqual(kept.level, 'warn')
  })


  test('a prune still removes a stale file, one line per file', async () => {
    const { project, log } = await uninstalled()
    project.fs.writeFileSync(ROOT + '/tm/go/gone.go', 'package gone\n')
    project.fs.appendFileSync(ROOT + '/log/copies.jsonl', JSON.stringify({
      op: 'add', files: { 'tm/go/gone.go': fingerprint('package gone\n') },
    }) + '\n')
    project.actx.flags = { nofetch: true }

    await package_update(['@voxgig/sdkgen'], project.actx)

    ok(!project.files().includes('tm/go/gone.go'), 'the stale file survived')
    deepStrictEqual(log.lines
      .filter((l: any) => 'target-template-prune-file' === l.point)
      .map((l: any) => l.file), ['tm/go/gone.go'])
  })
})


describe('a package added by a RELATIVE path', () => {

  const TINY_MODEL = [
    'main: kit: feature: tiny: {',
    '  name: key()',
    "  title: 'Tiny'",
    "  description: 'Does nothing'",
    "  version: '1.0.0'",
    '  active: true',
    "  base: 'BASE'",
    "  transport: 'none'",
    '  config: options: active: *true | boolean',
    '}',
    '',
  ].join('\n')

  // On disk, as the CLI runs: from the project's `.sdk`, with the package
  // named relative to it, while generate checks from the absolute folder.
  function layout() {
    const dir = Fs.realpathSync(Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-relpkg-')))
    const tiny = Path.join(dir, 'tiny')
    Fs.mkdirSync(Path.join(tiny, '.sdk', 'model', 'feature'), { recursive: true })
    Fs.writeFileSync(Path.join(tiny, 'sdkgen-package.json'), JSON.stringify({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-tiny', version: '1.0.0',
      provides: { feature: ['tiny'] },
    }))
    Fs.writeFileSync(Path.join(tiny, '.sdk', 'model', 'feature', 'tiny.aontu'), TINY_MODEL)

    const sdk = Path.join(dir, 'bookshelf-sdk', '.sdk')
    Fs.mkdirSync(Path.join(sdk, 'model', 'feature'), { recursive: true })
    Fs.mkdirSync(Path.join(sdk, 'model', 'target'), { recursive: true })
    Fs.writeFileSync(Path.join(sdk, 'model', 'feature', 'feature-index.aontu'), '# Features\n')
    Fs.writeFileSync(Path.join(sdk, 'model', 'target', 'target-index.aontu'), '# Targets\n')
    Fs.writeFileSync(Path.join(sdk, 'model', 'sdk.aontu'), "name: 'demo'\n")
    return { dir, sdk }
  }

  function actx(folder: string, model: any): any {
    return {
      fs: () => Fs, log: recordLog(), folder, model, flags: {},
      url: Path.join(folder, 'model', 'sdk.aontu'),
      jostraca: Jostraca({ existing: { txt: { write: true, merge: false } } }),
      opts: { dryrun: false },
    }
  }

  test('reads as up to date to generate, before and after an update', async () => {
    const { dir, sdk } = layout()
    const cwd = process.cwd()
    try {
      process.chdir(sdk)
      const model: any = {
        name: 'demo', const: { Name: 'Demo', name: 'demo' },
        main: { kit: { feature: {}, target: {}, entity: {} } },
      }

      await package_add(['../../tiny'], actx('.', model))

      const copied = Fs.readFileSync(Path.join(sdk, 'model', 'feature', 'tiny.aontu'), 'utf8')
      ok(copied.includes("base: '../../tiny/.sdk'"), copied)
      strictEqual(model.main.kit.feature.tiny.base, '../../tiny/.sdk')

      deepStrictEqual(await copyCheck(actx(sdk, model)), [],
        'generate read an unchanged package as outdated')

      const update = actx('.', model)
      update.flags = { nofetch: true }
      await package_update(['@acme/sdkgen-tiny'], update)

      strictEqual(Fs.readFileSync(Path.join(sdk, 'model', 'feature', 'tiny.aontu'), 'utf8'),
        copied, 'the update rewrote the recorded base')
      deepStrictEqual(await copyCheck(actx(sdk, model)), [])
      deepStrictEqual(await copyCheck(actx('.', model)), [])
    }
    finally {
      process.chdir(cwd)
      Fs.rmSync(dir, { recursive: true, force: true })
    }
  })
})


describe('the action map', () => {

  test('is built from the kind registry, plus package and doctor', () => {
    deepStrictEqual(actionNames(),
      ['doctor', 'edition', 'feature', 'package', 'target'],
      'a verb appeared or vanished — a new KIND should add one here with no ' +
      'dispatch code, but anything else is a deliberate change')
  })


  test('inherited Object properties are NOT actions', () => {
    for (const name of ['toString', 'constructor', 'valueOf', 'hasOwnProperty']) {
      strictEqual((ACTION_MAP as any)[name], undefined,
        name + ' resolved to an inherited function')
    }
  })


  test('an unknown action names the ones that exist', async () => {
    const pkg = makePackage()
    try {
      const project = makeProject({})
      await rejects(
        () => action_package(['package', 'frobnicate'], project.actx),
        /Unknown package cmd: frobnicate \(expected: add, check, list, update\)/)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })
})
