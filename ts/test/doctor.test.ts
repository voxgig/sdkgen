
import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import {
  action_doctor, doctor, copyCheck, COPY_FLOOR, MODEL_FLOOR,
} from '../dist/action/doctor.js'
import { COPY_LOG, fingerprint, readCopies } from '../dist/action/copies.js'
import { applyFacts } from '../dist/helpers/facts.js'
import {
  SCAFFOLD, SCAFFOLD_BASE, ROOT, KIT, makeProject, recordLog, targetRef, target_add,
  feature_add,
} from './actionharness'


async function addedProject(feature: Record<string, any> = {}) {
  const project = makeProject({ copies: 'overwrite', feature })

  await target_add([targetRef('go')], project.actx)

  // `base` is what `target add` writes into the target's own model, and what
  // doctor uses to find the scaffold a target came from.
  project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }

  return project
}


async function check(project: any): Promise<any> {
  const res: any = await doctor(project.actx)
  return res.report
}


function write(project: any, rel: string, content: string) {
  const path = Path.join(ROOT, rel)
  project.fs.mkdirSync(Path.dirname(path), { recursive: true })
  project.fs.writeFileSync(path, content)
}


function read(project: any, rel: string): string {
  return project.fs.readFileSync(Path.join(ROOT, rel), 'utf8')
}


describe('doctor', () => {

  // THE test. Substitution artefacts must not read as drift.
  test('a freshly added target reports no drift', async () => {
    const report = await check(await addedProject())

    deepStrictEqual(report.forked, [], 'fresh project reports forked components')
    deepStrictEqual(report.edited, [], 'fresh project reports edited masters')
    deepStrictEqual(report.stale, [], 'fresh project reports stale files')
    deepStrictEqual(report.missing, [], 'fresh project reports missing files')
    strictEqual(report.ok, true, 'fresh project is not ok')
  })


  // Generate refuses the same model, so doctor says so before a run does.
  test('an SDK target without the test feature is an error, with the repair', async () => {
    const log = recordLog()
    const project = await addedProject()
    project.actx.log = log
    applyFacts(project.actx.model)

    const report = await check(project)
    deepStrictEqual(report.untested, ['go'])
    strictEqual(report.ok, false)
    ok(log.lines.some((l: any) => 'untested' === l.kind &&
      /`voxgig-sdkgen target add go`/.test(l.note)), JSON.stringify(log.lines.map((l: any) => l.note)))

    const tested = await addedProject({ test: { name: 'test', active: true } })
    applyFacts(tested.actx.model)
    deepStrictEqual((await check(tested)).untested, [])
  })


  // The version is the model's at every generate, so no copy holds it.
  test('a version bump leaves every copy current', async () => {
    const project = await addedProject()
    project.actx.model.main[KIT].target.go.publish = { version: '9.9.9' }

    const report = await check(project)
    deepStrictEqual([...report.edited, ...report.forked, ...report.outdated], [])
    strictEqual(report.ok, true)
  })


  test('superseded output is a finding, and prune deletes exactly it', async () => {
    const project = await addedProject()

    // The target model declares one retired file; the project still has
    // it, in the target OUTPUT directory (a sibling of .sdk/).
    project.actx.model.main[KIT].target.go.superseded = ['test/old_runner.go']
    write(project, '../go/test/old_runner.go', '// stale generated runner\n')
    write(project, '../go/test/keep_test.go', '// current\n')

    const report = await check(project)
    strictEqual(report.ok, false, 'a superseded leftover must fail the check')
    deepStrictEqual(report.superseded.map((p: string) => p.split(/[\\/]/).pop()),
      ['old_runner.go'])

    await action_doctor(['doctor', 'prune'], project.actx)
    strictEqual(project.fs.existsSync(Path.join(ROOT, '../go/test/old_runner.go')), false,
      'prune must delete the declared superseded file')
    strictEqual(project.fs.existsSync(Path.join(ROOT, '../go/test/keep_test.go')), true,
      'prune must not touch anything the model does not name')

    const after = await check(project)
    deepStrictEqual(after.superseded, [], 'after prune the finding clears')
  })


  test('a superseded path naming {entity} stands for one per entity of the model', async () => {
    const project = await addedProject()
    project.actx.model.main[KIT].entity = {
      moon: { name: 'moon', active: false },
      planet: { name: 'planet' },
    }
    project.actx.model.main[KIT].target.go.superseded = ['test/{entity}_old_test.go']
    for (const name of ['moon', 'planet', 'star']) {
      write(project, '../go/test/' + name + '_old_test.go', '// ' + name + '\n')
    }

    const report = await check(project)
    strictEqual(report.ok, false, 'a superseded leftover must fail the check')
    deepStrictEqual(report.superseded.map((p: string) => p.split(/[\\/]/).pop()),
      ['moon_old_test.go', 'planet_old_test.go'])

    await action_doctor(['doctor', 'prune'], project.actx)
    deepStrictEqual(['moon', 'planet', 'star']
      .filter((name) => project.fs.existsSync(Path.join(ROOT, '../go/test/' + name + '_old_test.go'))),
    ['star'], 'prune must delete the file of each entity and no other')
  })


  test('a model file nothing includes is a finding', async () => {
    const project = await addedProject()

    write(project, 'model/orphan.aontu', 'main: kit: name: "ignored"\n')
    const stray = await check(project)
    strictEqual(stray.ok, false, 'an unincluded model file must fail the check')
    deepStrictEqual(stray.orphanModel, ['orphan.aontu'])

    // REACHABILITY, not a mention scan: including it from another orphan
    // leaves both unreachable, and both must still be reported.
    write(project, 'model/alsoorphan.aontu', '@"./orphan.aontu"\n')
    const pair = await check(project)
    deepStrictEqual(pair.orphanModel.sort(), ['alsoorphan.aontu', 'orphan.aontu'])

    // Included from the entry point, it is model input like any other.
    const sdk = read(project, 'model/sdk.aontu')
    write(project, 'model/sdk.aontu', '@"./orphan.aontu"\n' + sdk)
    const wired = await check(project)
    strictEqual(wired.orphanModel.includes('orphan.aontu'), false,
      'a file the entry point includes is not an orphan')
  })


  test('prune leaves orphan models alone, and honours dry run', async () => {
    const project = await addedProject()
    write(project, 'model/orphan.aontu', 'main: kit: name: "ignored"\n')
    project.actx.model.main[KIT].target.go.superseded = ['test/old_runner.go']
    write(project, '../go/test/old_runner.go', '// stale generated runner\n')

    project.actx.opts.dryrun = true
    const dry: any = await action_doctor(['doctor', 'prune'], project.actx)
    deepStrictEqual(dry.report.pruned, [])
    strictEqual(dry.report.superseded.length, 1)
    ok(project.fs.existsSync(Path.join(ROOT, '../go/test/old_runner.go')),
      'a dry run pruned superseded output')

    project.actx.opts.dryrun = false
    await action_doctor(['doctor', 'prune'], project.actx)
    deepStrictEqual((await check(project)).orphanModel, ['orphan.aontu'],
      'ordinary prune deleted an orphan model')
  })


  describe('prune --orphans', () => {

    async function orphaned() {
      const project = await addedProject()
      write(project, 'model/orphan.aontu', 'main: kit: name: "ignored"\n')
      write(project, 'model/sub/stray.aontu', 'main: kit: name: "also"\n')
      write(project, 'model/kept.aontu', 'main: kit: name: "wired"\n')
      const sdk = read(project, 'model/sdk.aontu')
      write(project, 'model/sdk.aontu', '@"./kept.aontu"\n' + sdk)
      return project
    }

    async function prune(project: any, flags: Record<string, any>) {
      project.actx.flags = { orphans: true, ...flags }
      return ((await action_doctor(['doctor', 'prune'], project.actx)) as any).report
    }

    test('without --select it previews and deletes nothing', async () => {
      const project = await orphaned()
      const report = await prune(project, {})
      deepStrictEqual(report.orphanModel, ['orphan.aontu', 'sub/stray.aontu'])
      deepStrictEqual(report.removed, [])
      deepStrictEqual((await check(project)).orphanModel, ['orphan.aontu', 'sub/stray.aontu'])
    })

    test('it deletes exactly the selection', async () => {
      const project = await orphaned()
      const report = await prune(project, { select: 'sub/stray.aontu' })
      deepStrictEqual(report.removed, ['sub/stray.aontu'])
      deepStrictEqual(report.remaining, ['orphan.aontu'])

      strictEqual(project.fs.existsSync(Path.join(ROOT, 'model/sub/stray.aontu')), false)
      ok(project.fs.existsSync(Path.join(ROOT, 'model/orphan.aontu')), 'an unselected orphan went')
      ok(project.fs.existsSync(Path.join(ROOT, 'model/kept.aontu')), 'a referenced model went')
      deepStrictEqual((await check(project)).orphanModel, ['orphan.aontu'])

      await prune(project, { select: 'orphan.aontu' })
      deepStrictEqual((await check(project)).orphanModel, [])
    })

    test('a dry run deletes nothing', async () => {
      const project = await orphaned()
      project.actx.opts.dryrun = true
      const report = await prune(project, { select: 'orphan.aontu,sub/stray.aontu' })
      deepStrictEqual(report.selected, ['orphan.aontu', 'sub/stray.aontu'])
      deepStrictEqual(report.removed, [])
      strictEqual(report.dryrun, true)
      deepStrictEqual((await check(project)).orphanModel, ['orphan.aontu', 'sub/stray.aontu'])
    })

    test('it refuses anything that is not one of doctor\'s orphans', async () => {
      const project = await orphaned()

      for (const [select, why] of [
        ['kept.aontu', /not an orphan/],
        ['sdk.aontu', /not an orphan/],
        ['../src/x.ts', /outside \.sdk\/model/],
        ['/etc/passwd', /outside \.sdk\/model/],
        ['orphan.aontu,../sdk.aontu', /outside \.sdk\/model/],
      ] as [string, RegExp][]) {
        let msg = ''
        try {
          await prune(project, { select })
        }
        catch (err: any) {
          msg = err.message
        }
        ok(why.test(msg), select + ': ' + msg)
      }

      ok(project.fs.existsSync(Path.join(ROOT, 'model/orphan.aontu')),
        'a refused selection deleted its valid half')
      ok(project.fs.existsSync(Path.join(ROOT, 'model/kept.aontu')))
    })

    test('it refuses an orphan reached through a symlink out of the tree', async () => {
      const project = await orphaned()
      project.fs.mkdirSync('/elsewhere', { recursive: true })
      project.fs.writeFileSync('/elsewhere/outside.aontu', 'main: kit: name: "out"\n')
      project.fs.symlinkSync('/elsewhere', Path.join(ROOT, 'model/link'))

      ok((await check(project)).orphanModel.includes('link/outside.aontu'))

      let msg = ''
      try {
        await prune(project, { select: 'link/outside.aontu' })
      }
      catch (err: any) {
        msg = err.message
      }
      ok(/outside \.sdk\/model/.test(msg), msg)
      ok(project.fs.existsSync('/elsewhere/outside.aontu'), 'deleted outside the model tree')
    })

    test('an include in either quote, with a gap, keeps its file out of the orphans', async () => {
      const project = await orphaned()
      write(project, 'model/single.aontu', 'main: kit: name: "single"\n')
      write(project, 'model/gapped.aontu', 'main: kit: name: "gapped"\n')
      write(project, 'model/noted.aontu', 'main: kit: name: "noted"\n')
      const sdk = read(project, 'model/sdk.aontu')
      write(project, 'model/sdk.aontu',
        "@'./single.aontu'\n@ \"./gapped.aontu\"\n# @\"./noted.aontu\"\n" + sdk)

      deepStrictEqual((await check(project)).orphanModel,
        ['noted.aontu', 'orphan.aontu', 'sub/stray.aontu'],
        'an include in single quotes or after a gap read as an orphan, or a commented one as an include')

      for (const select of ['single.aontu', 'gapped.aontu']) {
        let msg = ''
        try {
          await prune(project, { select })
        }
        catch (err: any) {
          msg = err.message
        }
        ok(/not an orphan/.test(msg), select + ': ' + msg)
        ok(project.fs.existsSync(Path.join(ROOT, 'model/' + select)), select + ' was deleted')
      }
    })

    test('an included file reached through a directory symlink is not an orphan', async () => {
      const project = await orphaned()
      write(project, 'model/live/config.aontu', 'main: kit: name: "live"\n')
      const sdk = read(project, 'model/sdk.aontu')
      write(project, 'model/sdk.aontu', '@"./live/config.aontu"\n' + sdk)
      project.fs.symlinkSync(Path.join(ROOT, 'model/live'), Path.join(ROOT, 'model/alias'))

      const orphans = (await check(project)).orphanModel
      ok(!orphans.includes('alias/config.aontu'),
        'the included file under its alias is an orphan: ' + orphans.join(', '))

      let msg = ''
      try {
        await prune(project, { select: 'alias/config.aontu' })
      }
      catch (err: any) {
        msg = err.message
      }
      ok(/not an orphan/.test(msg), msg)
      ok(project.fs.existsSync(Path.join(ROOT, 'model/live/config.aontu')),
        'the included file was deleted through its alias')
    })

    test('an orphaned item definition names the remove command', async () => {
      const log = recordLog()
      const project = await orphaned()
      project.actx.log = log
      write(project, 'model/feature/gone.aontu', 'main: kit: feature: gone: {}\n')

      await prune(project, {})
      ok(log.lines.some((l: any) => 'feature/gone.aontu' === l.file &&
        /`voxgig-sdkgen feature remove gone`/.test(l.note) &&
        /feature-index\.aontu/.test(l.note)),
      JSON.stringify(log.lines.map((l: any) => l.note)))
    })

    test('--select without --orphans is refused', async () => {
      const project = await orphaned()
      project.actx.flags = { select: 'orphan.aontu' }
      let msg = ''
      try {
        await action_doctor(['doctor', 'prune'], project.actx)
      }
      catch (err: any) {
        msg = err.message
      }
      ok(/needs --orphans/.test(msg), msg)
      ok(project.fs.existsSync(Path.join(ROOT, 'model/orphan.aontu')))
    })
  })


  test('a pre-rename entry left beside the .aontu one is an orphan', async () => {
    const project = await addedProject()

    write(project, 'model/sdk.aon', '@"./target/old-index.aon"\n')
    write(project, 'model/target/old-index.aon', '@"./go.aon"\n')

    const report = await check(project)
    strictEqual(report.ok, false, 'nothing reads a .aon entry any more')
    deepStrictEqual(report.orphanModel.sort(), ['sdk.aon', 'target/old-index.aon'])
  })


  test('it actually compared the trees', async () => {
    const project = await addedProject()

    // Break one file in each owned tree and confirm both are seen.
    write(project, 'src/cmp/go/Main_go.ts', '// forked\n')
    write(project, 'tm/go/core/error.go', '// edited\n')

    const report = await check(project)

    deepStrictEqual(report.forked, ['src/cmp/go/Main_go.ts'])
    deepStrictEqual(report.edited, ['tm/go/core/error.go'])
    strictEqual(report.ok, false)
  })


  // The copy record shows an add wrote it.
  test('it finds a file the scaffold no longer ships', async () => {
    const project = await addedProject()

    write(project, 'tm/go/utility/make_target.go', 'package utility\n')
    project.fs.appendFileSync(ROOT + '/' + COPY_LOG, JSON.stringify({
      op: 'add', files: { 'tm/go/utility/make_target.go': fingerprint('package utility\n') },
    }) + '\n')

    const report = await check(project)

    deepStrictEqual(report.stale, ['tm/go/utility/make_target.go'])
    strictEqual(report.ok, false)
  })


  test('it finds a file target add would write', async () => {
    const project = await addedProject()

    project.fs.unlinkSync(Path.join(ROOT, 'tm/go/Makefile'))

    const report = await check(project)

    deepStrictEqual(report.missing, ['tm/go/Makefile'])
    strictEqual(report.ok, false)
  })


  // Project-owned components are the SUPPORTED way to extend a target
  // (see registerComponent). They must be reported as what they are, and
  // must not fail the check — otherwise the extension point is unusable in CI.
  test('a project-owned component is additive, not drift', async () => {
    const project = await addedProject()

    write(project, 'src/cmp/go/Agents_go.ts', 'export const Agents = 1\n')

    const report = await check(project)

    deepStrictEqual(report.additive, ['src/cmp/go/Agents_go.ts'])
    deepStrictEqual(report.forked, [])
    deepStrictEqual(report.stale, [])
    strictEqual(report.ok, true, 'an additive component failed the check')
  })


  // Copied by every add of these targets up to 4.34.0, some before the copy
  // record existed, and named by no component since.
  const RETIRED_FRAGMENTS: [string, string][] = [
    ['go', 'go'], ['lua', 'lua'], ['perl', 'pm'], ['php', 'php'], ['py', 'py'], ['rb', 'rb'],
  ]


  test('an SdkError fragment the scaffold stopped shipping is stale, not the project\'s own', async () => {
    for (const [target, ext] of RETIRED_FRAGMENTS) {
      const rel = 'src/cmp/' + target + '/fragment/SdkError.fragment.' + ext
      strictEqual(Fs.existsSync(Path.join(SCAFFOLD, ...rel.split('/'))), false,
        rel + ' ships again, so it is not retired')

      const project = makeProject({ copies: 'overwrite' })
      await target_add([targetRef(target)], project.actx)
      project.actx.model.main[KIT].target[target] = { name: target, base: SCAFFOLD_BASE }
      write(project, rel, '// an add from before the copy record wrote this\n')
      write(project, 'src/cmp/' + target + '/fragment/Mine.fragment.' + ext, '// the project\'s\n')

      const report = await check(project)
      deepStrictEqual(report.stale, [rel], target)
      deepStrictEqual(report.additive, ['src/cmp/' + target + '/fragment/Mine.fragment.' + ext], target)
      strictEqual(report.ok, false, target)
    }
  })


  test('a stale copy nothing records stays through an add, and the summary says to delete it', async () => {
    const project = await addedProject()
    const rel = 'src/cmp/go/fragment/SdkError.fragment.go'
    write(project, rel, '// an add from before the copy record wrote this\n')

    const before = await check(project)
    strictEqual(before.summary, '.sdk has drifted from the scaffold: 1 stale. An add removes ' +
      'a stale template, and a stale component the copy record shows unchanged since an add ' +
      'wrote it; delete any other stale file by hand.')

    await target_add([targetRef('go')], project.actx)
    project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }

    ok(project.fs.existsSync(Path.join(ROOT, rel)), 'nothing records it untouched, yet it went')
    deepStrictEqual((await check(project)).stale, [rel])

    project.fs.unlinkSync(Path.join(ROOT, rel))
    strictEqual((await check(project)).ok, true)
  })


  test('the summary counts only the drift found, and names the step for each kind', async () => {
    const project = await addedProject()
    write(project, 'model/orphan.aontu', 'main: kit: name: "ignored"\n')

    const orphan = (await check(project)).summary
    strictEqual(orphan, '.sdk has drifted from the scaffold: 1 orphan model file. ' +
      '`voxgig-sdkgen doctor prune --orphans` lists the orphan model files: restore the include ' +
      'of one that holds configuration, and delete the rest with ' +
      '`voxgig-sdkgen doctor prune --orphans --select <files>`.')

    write(project, 'model/second.aontu', 'main: kit: name: "ignored"\n')
    write(project, 'src/cmp/go/Main_go.ts', read(project, 'src/cmp/go/Main_go.ts') + '\n// forked\n')
    project.actx.model.main[KIT].target.go.superseded = ['old.go']
    write(project, '../go/old.go', '// superseded\n')

    const mixed = (await check(project)).summary
    ok(mixed.startsWith('.sdk has drifted from the scaffold: 1 forked, 1 superseded, ' +
      '2 orphan model files. Run `voxgig-sdkgen target add <lang>` to resync'), mixed)
    ok(mixed.includes('`voxgig-sdkgen doctor prune` deletes the superseded output.'), mixed)
    ok(mixed.includes('`voxgig-sdkgen doctor prune --orphans`'), mixed)
    ok(!/\b0 /.test(mixed), mixed)

    strictEqual((await check(await addedProject())).summary,
      '.sdk matches the scaffold (0 additive, 0 customized)')
  })


  // A template no add wrote is the project's own, as a component is.
  test('a project-owned template is additive, not drift', async () => {
    const project = await addedProject()

    write(project, 'tm/go/SKILL.extra.md', '# notes the project adds\n')

    const report = await check(project)

    deepStrictEqual(report.additive, ['tm/go/SKILL.extra.md'])
    deepStrictEqual(report.stale, [])
    deepStrictEqual(report.edited, [])
    strictEqual(report.ok, true, 'an additive template failed the check')
  })


  // Gap 9: a project's root wiring (Root.ts / Top.ts) comes from
  // create-sdkgen at init and is then frozen — `target add` never touches
  // it — so a capability sdkgen adds later is invisible. solardemo's Top.ts,
  // written before `ReadmeTop` existed, hand-rolled a 9-line stub root README
  // for months and nothing ever said so.
  test('it names root capabilities the project never wired in', async () => {
    const project = await addedProject()

    write(project, 'src/Top.ts', `
import { ReadmeTop, License } from '@voxgig/sdkgen'

const Top = () => {
  ReadmeTop({})
  License({})
}
`)

    const report = await check(project)

    ok(report.unwired.some((u: string) => u.startsWith('Deploy ')),
      'Deploy is not wired in and was not reported: ' + report.unwired.join(' | '))
    ok(report.unwired.some((u: string) => u.startsWith('Changelog ')),
      'Changelog is not wired in and was not reported')

    ok(!report.unwired.some((u: string) => u.startsWith('ReadmeTop ')),
      'ReadmeTop IS wired in but was reported unwired')
    ok(!report.unwired.some((u: string) => u.startsWith('License ')),
      'License IS wired in but was reported unwired')

    // Opting out of a root component is legitimate — it must not fail CI.
    strictEqual(report.ok, true, 'an unwired root capability failed the check')
  })


  test('unmodelled feature source reads as stale', async () => {
    const project = await addedProject()

    write(project, 'tm/go/feature/retry_feature.go', 'package feature\n')

    const report = await check(project)

    ok(report.stale.includes('tm/go/feature/retry_feature.go'),
      'feature source the model never selected was not reported stale')
  })


  test('modelled feature source is expected', async () => {
    const project = await addedProject({ retry: { name: 'retry', active: true } })

    const report = await check(project)

    ok(!report.stale.some((f: string) => f.includes('retry')),
      'declared feature source reported stale: ' + report.stale.join(', '))
    ok(!report.missing.some((f: string) => f.includes('retry')),
      'declared feature source reported missing: ' + report.missing.join(', '))
  })


  test('a hand-edited target model reads as forked', async () => {
    const project = await addedProject()

    write(project, 'model/target/go.aontu',
      'main: kit: target: go: publish: registry: package: "pinned"\n')

    const report = await check(project)

    ok(report.forked.includes('model/target/go.aontu'),
      'edited target model not reported forked: ' + report.forked.join(', '))
    strictEqual(report.ok, false)
  })


  test('a deleted target model reads as missing', async () => {
    const project = await addedProject()

    project.fs.unlinkSync(Path.join(ROOT, 'model/target/go.aontu'))

    const report = await check(project)

    ok(report.missing.includes('model/target/go.aontu'),
      'deleted target model not reported missing: ' + report.missing.join(', '))
    strictEqual(report.ok, false)
  })


  test('a freshly added ts target reports no drift either', async () => {
    const project = makeProject({ copies: 'overwrite' })

    await target_add([targetRef('ts')], project.actx)
    project.actx.model.main[KIT].target.ts = { name: 'ts', base: SCAFFOLD_BASE }

    const report = await check(project)

    deepStrictEqual(report.forked, [], 'fresh ts project reports forked components')
    deepStrictEqual(report.edited, [], 'fresh ts project reports edited masters')
    strictEqual(report.ok, true, 'fresh ts project is not ok')
  })

  test('an aliased target is CHECKED, against the tree it came from', async () => {
    const project = makeProject({ copies: 'overwrite' })

    await target_add([targetRef('go') + '~go2'], project.actx)
    project.actx.model.main[KIT].target.go2 =
      { name: 'go2', base: SCAFFOLD_BASE, origname: 'go' }

    const report = await check(project)

    deepStrictEqual(report.stale, [], 'aliased target reports stale templates')
    deepStrictEqual(report.forked, [], 'aliased target reports forked components')
    deepStrictEqual(report.edited, [], 'aliased target reports edited masters')
    strictEqual(report.ok, true, 'a freshly aliased project is not ok')

    // And it is really comparing, not skipping: a hand-edit is still caught.
    write(project, 'tm/go2/Makefile', '# clobbered\n')
    const after = await check(project)
    ok(after.edited.includes('tm/go2/Makefile'),
      'an edit to an aliased template was not detected: ' +
      JSON.stringify(after.edited))
  })


  // An add keeps an alias's own model file, so a slot its origin gains later
  // never reaches it.
  test('an aliased model file lacking a slot its origin declares is behind', async () => {
    const project = makeProject({ copies: 'overwrite' })
    await target_add([targetRef('go') + '~go2'], project.actx)
    project.actx.model.main[KIT].target.go2 = { name: 'go2', base: SCAFFOLD_BASE, origname: 'go' }

    deepStrictEqual((await check(project)).aliasedBehind, [])

    const file = 'model/target/go2.aontu'
    const before = read(project, file)
    ok(/^\s*provides:/m.test(before), 'the go model declares no provides')
    write(project, file, before.replace(/^\s*provides:.*\n/m, ''))

    const report = await check(project)
    deepStrictEqual(report.aliasedBehind, [{ file, slots: ['provides'] }])
    ok(report.aliasedDiff.includes(file), JSON.stringify(report.aliasedDiff))
    strictEqual(report.ok, true, 'a slot behind failed doctor')
  })


  // A project whose copies predate the provenance rollout differs from the
  // scaffold by exactly the anchor line. The project changed nothing, so
  // calling that a fork would turn every existing consumer's CI red at once.
  test('a pre-provenance copy is resync-pending, not forked', async () => {
    const project = makeProject({ copies: 'overwrite' })

    await target_add([targetRef('go')], project.actx)
    project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }

    // Roll the model file back to what an older sdkgen wrote: NO provenance
    // at all. Stripping only `base:` does not model that — a copy left
    // carrying `package:` is stamped, just inconsistently, and doctor is
    // right to call that a fork rather than a pending resync.
    const path = Path.join(ROOT, 'model/target/go.aontu')
    const old = String(project.fs.readFileSync(path, 'utf8'))
      .split('\n')
      .filter((l: string) => !/^\s*(base|origname|package):/.test(l))
      .join('\n')
    project.fs.writeFileSync(path, old)

    const report = await check(project)

    deepStrictEqual(report.forked, [],
      'a copy predating provenance was reported as a fork')
    ok(report.resyncPending.includes('model/target/go.aontu'),
      'no resync-pending finding: ' + JSON.stringify(report.resyncPending))
    strictEqual(report.ok, true, 'resync-pending must not fail the check')
  })


  // ...but the tolerance is narrow: a real edit alongside the missing anchor
  // is still a fork.
  test('a real edit is still forked, anchor or not', async () => {
    const project = makeProject({ copies: 'overwrite' })

    await target_add([targetRef('go')], project.actx)
    project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }

    const path = Path.join(ROOT, 'model/target/go.aontu')
    project.fs.writeFileSync(path,
      String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

    const report = await check(project)

    ok(report.forked.includes('model/target/go.aontu'),
      'a hand-edited target model was not reported as forked')
    strictEqual(report.ok, false)
  })


  test('a copy missing only a LATER provenance key is resync-pending', async () => {
    const project = makeProject({ copies: 'overwrite' })
    await target_add([targetRef('go')], project.actx)
    project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }

    const path = Path.join(ROOT, 'model/target/go.aontu')
    project.fs.writeFileSync(path,
      String(project.fs.readFileSync(path, 'utf8'))
        .split('\n').filter((l: string) => !/^\s*package:/.test(l)).join('\n'))

    const report = await check(project)

    deepStrictEqual(report.forked, [],
      'a copy predating the `package` stamp was reported as a fork')
    ok(report.resyncPending.includes('model/target/go.aontu'))
    strictEqual(report.ok, true)
  })


  test('a CHANGED provenance value is still a fork', async () => {
    const project = makeProject({ copies: 'overwrite' })
    await target_add([targetRef('go')], project.actx)
    project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }

    const path = Path.join(ROOT, 'model/target/go.aontu')
    project.fs.writeFileSync(path,
      String(project.fs.readFileSync(path, 'utf8'))
        .replace(/package: '[^']*'/, "package: '@evil/other'"))

    const report = await check(project)

    ok(report.forked.includes('model/target/go.aontu'),
      'a rewritten `package:` value was not reported as forked')
    strictEqual(report.ok, false)
  })
})


describe('doctor: feature model files', () => {

  async function withFeature() {
    const project = makeProject({ copies: 'overwrite',
      feature: { retry: { name: 'retry', active: true } },
    })

    await target_add([targetRef('go')], project.actx)

    project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }
    project.actx.model.main[KIT].feature.retry = {
      name: 'retry', active: true, base: SCAFFOLD_BASE,
    }

    return project
  }


  test('a freshly added feature reports no drift', async () => {
    // The clean case first: if this is noisy, nothing else here is usable.
    const report = await check(await withFeature())

    deepStrictEqual(report.forked, [])
    deepStrictEqual(report.missing, [])
    strictEqual(report.ok, true)
  })


  test('a hand-edited feature model reads as FORKED', async () => {
    // It carries the feature's version, `active` default, config defaults and
    // hook wiring — and the next `target add` silently reverts an edit to any
    // of them.
    const project = await withFeature()

    const path = Path.join(ROOT, 'model/feature/retry.aontu')
    project.fs.writeFileSync(path,
      String(project.fs.readFileSync(path, 'utf8')) + '\n# hand edit\n')

    const report = await check(project)

    ok(report.forked.includes('model/feature/retry.aontu'),
      'an edited feature model was not reported: ' +
      JSON.stringify(report.forked))
    strictEqual(report.ok, false)
  })


  test('a deleted feature model reads as MISSING', async () => {
    const project = await withFeature()

    project.fs.unlinkSync(Path.join(ROOT, 'model/feature/retry.aontu'))

    const report = await check(project)

    ok(report.missing.includes('model/feature/retry.aontu'))
    strictEqual(report.ok, false)
  })


  test('the resync tolerance applies to features too', async () => {
    // Feature models carry provenance as of the manifest work, so a copy
    // predating a key must not read as a fork here either — same rule, and it
    // comes along free because the comparison is kind-neutral.
    const project = await withFeature()

    const path = Path.join(ROOT, 'model/feature/retry.aontu')
    project.fs.writeFileSync(path,
      String(project.fs.readFileSync(path, 'utf8'))
        .split('\n').filter((l: string) => !/^\s*package:/.test(l)).join('\n'))

    const report = await check(project)

    deepStrictEqual(report.forked, [])
    ok(report.resyncPending.includes('model/feature/retry.aontu'))
    strictEqual(report.ok, true)
  })
})


describe('doctor: a feature package\'s overlay for someone else\'s target', () => {

  const FEATURE = `
main: kit: feature: circuitbreaker: {
  name: key()
  title: "cb"
  version: '0.0.1'
  active: true
  base: 'BASE'
  config: options: active: false
  hook: {}
}
`

  // Provides `circuitbreaker` plus an overlay for `go` — a target this
  // project got from the bundled scaffold, not from here.
  function featurePackage(): string {
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-foreign-'))
    const sdk = Path.join(dir, '.sdk')

    Fs.mkdirSync(Path.join(sdk, 'model', 'feature'), { recursive: true })
    Fs.writeFileSync(
      Path.join(sdk, 'model', 'feature', 'circuitbreaker.aontu'), FEATURE)

    Fs.mkdirSync(Path.join(sdk, 'tm', 'go', 'feature'), { recursive: true })
    Fs.writeFileSync(
      Path.join(sdk, 'tm', 'go', 'feature', 'circuitbreaker_feature.go'),
      'package feature\n')

    return dir
  }


  async function withForeignFeature(pkg: string) {
    const project = makeProject({ copies: 'overwrite',
      feature: { circuitbreaker: { name: 'circuitbreaker', active: true } },
    })

    await target_add([targetRef('go')], project.actx)
    project.actx.model.main[KIT].target.go = { name: 'go', base: SCAFFOLD_BASE }

    await feature_add([Path.join(pkg, 'circuitbreaker')], project.actx)

    const src = String(project.fs.readFileSync(
      ROOT + '/model/feature/circuitbreaker.aontu', 'utf8'))

    project.actx.model.main[KIT].feature.circuitbreaker = {
      name: 'circuitbreaker', active: true,
      base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
    }

    return project
  }


  test('its source is EXPECTED, not stale', async () => {
    const pkg = featurePackage()
    try {
      const project = await withForeignFeature(pkg)

      ok(project.files().includes('tm/go/feature/circuitbreaker_feature.go'),
        'the overlay was never installed — this test measures nothing')

      const report = await check(project)

      deepStrictEqual(report.stale, [],
        'a foreign feature\'s source was reported as stale, so doctor goes ' +
        'red for any project using an external feature')
      strictEqual(report.ok, true)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('...but it is still COMPARED, so an edit is caught', async () => {
    // Expected is not the same as ignored. Suppressing these would have
    // fixed the false stale and left a hole: `feature add` overwrites the
    // file, and `package update`'s gate needs to know before it does.
    const pkg = featurePackage()
    try {
      const project = await withForeignFeature(pkg)

      const path = Path.join(ROOT, 'tm/go/feature/circuitbreaker_feature.go')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n// hand edit\n')

      const report = await check(project)

      ok(report.edited.includes('tm/go/feature/circuitbreaker_feature.go'),
        'an edit to a foreign feature\'s source was invisible: ' +
        JSON.stringify(report))
      strictEqual(report.ok, false)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('it is compared when SCOPED to the feature alone', async () => {
    // The case the whole thing is for. `package update` on a FEATURE package
    // scopes doctor to that feature — no target is walked — and `feature add`
    // is about to rewrite exactly these files. Leaving the comparison in the
    // target walk left the gate open in the one scenario it was built for.
    const pkg = featurePackage()
    try {
      const project = await withForeignFeature(pkg)

      const path = Path.join(ROOT, 'tm/go/feature/circuitbreaker_feature.go')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n// hand edit\n')

      const res: any = await doctor(project.actx,
        (kind: string, name: string) =>
          'feature' === kind && 'circuitbreaker' === name)

      ok(res.report.edited.includes('tm/go/feature/circuitbreaker_feature.go'),
        'scoped to the feature, its own source was not compared: ' +
        JSON.stringify(res.report))
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('it is compared ONCE, not once per side', async () => {
    // The target walk marks these expected; the feature check compares them.
    // If both compared, a full run would report the same file twice.
    const pkg = featurePackage()
    try {
      const project = await withForeignFeature(pkg)

      const path = Path.join(ROOT, 'tm/go/feature/circuitbreaker_feature.go')
      project.fs.writeFileSync(path,
        String(project.fs.readFileSync(path, 'utf8')) + '\n// hand edit\n')

      const report = await check(project)
      const hits = report.edited.filter(
        (f: string) => f === 'tm/go/feature/circuitbreaker_feature.go')

      strictEqual(hits.length, 1, 'reported ' + hits.length + ' times')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })


  test('a DEACTIVATED feature\'s source is stale again', async () => {
    // `feature add` copies only active features, so what a switched-off
    // feature leaves behind really is orphaned output — which is the
    // category this whole check exists for.
    const pkg = featurePackage()
    try {
      const project = await withForeignFeature(pkg)

      project.actx.model.main[KIT].feature.circuitbreaker.active = false

      const report = await check(project)

      ok(report.stale.includes('tm/go/feature/circuitbreaker_feature.go'),
        'source for a switched-off feature was still treated as expected')
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  })
})


describe('doctor: a model key that merely LOOKS like provenance', () => {

  const MODEL = `
main: kit: target: 'acme-go': {

  title: 'Acme Go'
  ext: go
  comment: line: "//"
  module: {
    name: '$$name$$'
    package: 'acmesdk'
  }
  base: 'BASE'
  srcfeature: false

  deps: &: {
    kind: *'prod' | string
  }
  deps: {}
}
`

  function acmePackage(): string {
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-acme-'))
    const sdk = Path.join(dir, '.sdk')

    Fs.mkdirSync(Path.join(sdk, 'model', 'target'), { recursive: true })
    Fs.writeFileSync(
      Path.join(sdk, 'model', 'target', 'acme-go.aontu'), MODEL)
    Fs.mkdirSync(Path.join(sdk, 'src', 'cmp', 'acme-go'), { recursive: true })
    Fs.writeFileSync(
      Path.join(sdk, 'src', 'cmp', 'acme-go', 'Main_acme-go.ts'), 'export {}\n')
    Fs.mkdirSync(Path.join(sdk, 'tm', 'acme-go'), { recursive: true })
    Fs.writeFileSync(Path.join(sdk, 'tm', 'acme-go', 'x.txt'), 'x\n')
    Fs.writeFileSync(Path.join(dir, 'sdkgen-package.json'), JSON.stringify({
      sdkgen: { package: 1 }, name: '@acme/sdkgen-go', version: '1.0.0',
      provides: { target: ['acme-go'] },
    }))

    return dir
  }


  async function acmeReport(mutate: (src: string) => string) {
    const pkg = acmePackage()
    try {
      const project = makeProject({ copies: 'overwrite',
        target: { 'acme-go': { name: 'acme-go' } },
      })
      await target_add([Path.join(pkg, 'acme-go')], project.actx)

      const path = Path.join(ROOT, 'model/target/acme-go.aontu')
      const src = mutate(String(project.fs.readFileSync(path, 'utf8')))
      project.fs.writeFileSync(path, src)

      project.actx.model.main[KIT].target['acme-go'] = {
        name: 'acme-go',
        base: (src.match(/^\s*base:\s*'([^']*)'/m) || [])[1],
      }

      return await check(project)
    }
    finally {
      Fs.rmSync(pkg, { recursive: true, force: true })
    }
  }


  const dropProvenancePackage = (src: string) =>
    src.split('\n')
      .filter((l: string) => !/^ {2}package: '@acme/.test(l))
      .join('\n')


  test('the lookalike is not mistaken for a stamp', async () => {
    // The copy predates the `package` stamp and is otherwise untouched. Read
    // by a key-only match, its `module: package:` line said "already
    // stamped", the tolerance did not apply, and doctor reported a fork on a
    // file nobody had edited — the exact false-red the tolerance exists to
    // prevent.
    const report = await acmeReport(dropProvenancePackage)

    deepStrictEqual(report.forked, [],
      "a target model's own `module: package:` line was read as provenance")
    ok(report.resyncPending.includes('model/target/acme-go.aontu'),
      'no resync-pending finding: ' + JSON.stringify(report.resyncPending))
    strictEqual(report.ok, true)
  })


  test('the lookalike is still COMPARED, so deleting it is a fork', async () => {
    const report = await acmeReport((src: string) =>
      dropProvenancePackage(src)
        .split('\n')
        .filter((l: string) => !/^\s*package: 'acmesdk'/.test(l))
        .join('\n'))

    ok(report.forked.includes('model/target/acme-go.aontu'),
      'deleting a real `module: package:` line was not reported as a fork: ' +
      JSON.stringify(report))
    strictEqual(report.ok, false)
  })
})


describe('doctor: the copy floor', () => {

  async function addedTs(log?: any): Promise<any> {
    const project = makeProject({ log })
    await target_add([targetRef('ts')], project.actx)
    return project
  }


  // An untouched copy an add from `version` recorded, which the installed
  // source now writes differently.
  function agedFrom(project: any, version: string): string {
    const rel = Object.keys(readCopies(project.actx.fs(), ROOT).files)
      .find((rel: string) => rel.startsWith('tm/ts/') && rel.endsWith('.ts')) as string
    const older = read(project, rel) + '\n// written by an older generator\n'
    write(project, rel, older)
    project.fs.appendFileSync(ROOT + '/' + COPY_LOG, JSON.stringify({
      op: 'add', items: { 'target/ts': { package: '@voxgig/sdkgen', version } },
      files: { [rel]: fingerprint(older) },
    }) + '\n')
    return rel
  }


  test('copies recorded from below the floor name the forced re-add', async () => {
    const log = recordLog()
    const project = await addedTs(log)
    agedFrom(project, '4.22.0')

    const start = log.lines.length
    const report = await check(project)
    const said = log.lines.slice(start)

    deepStrictEqual(report.belowFloor, ['target/ts'])
    strictEqual(report.ok, false)

    const below = said.find((l: any) => 'doctor-below-floor' === l.point)
    ok(below.note.includes('copied from @voxgig/sdkgen 4.22.0, older than ' + COPY_FLOOR),
      below.note)
    ok(below.note.includes('Commit, then run `voxgig-sdkgen target add ts --force`'), below.note)
    ok(!said.some((l: any) => 'doctor-outdated' === l.point),
      'a refresh that merges into a tree this generator cannot build is no remedy')

    const lines = await copyCheck(project.actx)
    strictEqual(lines.length, 1, lines.join('\n'))
    ok(lines[0].includes('`npx voxgig-sdkgen target add ts --force`'), lines[0])
  })


  test('copies recorded at the floor are outdated, as before', async () => {
    const project = await addedTs()
    const rel = agedFrom(project, COPY_FLOOR)

    const report = await check(project)

    deepStrictEqual(report.belowFloor, [])
    deepStrictEqual(report.outdated, [rel])
  })


  // A kept copy that walks back to the project by a literal path differs from
  // the template, which takes SDKREL from the run.
  test('a template kept with the in-tree path back is outdated', async () => {
    const project = await addedTs()
    const rel = 'tm/ts/test/utility/index.ts'
    const older = read(project, rel)
      .replace("'../SDKREL/.sdk/test/test.json'", "'../../.sdk/test/test.json'")
    ok(older !== read(project, rel), 'the copy does not read the path back from the run')
    write(project, rel, older)
    project.fs.appendFileSync(ROOT + '/' + COPY_LOG, JSON.stringify({
      op: 'add', items: { 'target/ts': { package: '@voxgig/sdkgen', version: COPY_FLOOR } },
      files: { [rel]: fingerprint(older) },
    }) + '\n')

    deepStrictEqual((await check(project)).outdated, [rel])
  })


  test('an included model file that does not compile is named', async () => {
    const project = await addedTs()
    write(project, 'model/target/ts.aontu',
      '// a comment an older release wrote\n' + read(project, 'model/target/ts.aontu'))

    // What compiling the project's model does with it: no error, no item.
    delete project.actx.model.main[KIT].target.ts

    const report = await check(project)

    deepStrictEqual(report.unreadable.map((u: any) => [u.file, u.item, u.oldSyntax]),
      [['model/target/ts.aontu', 'target/ts', true]])
    strictEqual(report.ok, false)

    const lines = await copyCheck(project.actx)
    ok(lines.some((line: string) => line.startsWith('model/target/ts.aontu does not compile') &&
      line.includes(MODEL_FLOOR) && line.includes('`npx voxgig-sdkgen target add ts --force`')),
      lines.join('\n'))
  })


  test('the pages state the floors doctor holds', () => {
    for (const page of ['explanation/copies-merge.md', 'reference/model.md']) {
      const text = Fs.readFileSync(Path.join(__dirname, '..', '..', 'docs', page), 'utf8')
      ok(text.includes(COPY_FLOOR) && text.includes(MODEL_FLOOR), page)
    }
  })
})
