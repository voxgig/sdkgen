
import { test, describe } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { memfs } from 'memfs'

import { SdkGen } from '../dist/sdkgen.js'
import {
  STAGE, SCAFFOLD, makeModel, makeRoot, layeredFs, makeLog as quietLog, namedEntity,
} from './generateharness'

import { fingerprint } from '../dist/action/copies.js'

import {
  makeProject, targetRef, recordLog, target_add, feature_add, ROOT,
} from './actionharness'


// Paths the run reported it would change, from the dry-run report lines.
function reported(log: any): string[] {
  return log.lines
    .filter((l: any) => 'string' === typeof l.file)
    .map((l: any) => String(l.file))
}


describe('dry run', () => {

  test('target add writes nothing', async () => {
    const log = recordLog()
    const project = makeProject({ dryrun: true, log })
    const before = project.files()

    await target_add([targetRef('go')], project.actx)

    deepStrictEqual(project.files(), before,
      'a dry run wrote files to the project')
  })


  test('target add reports what it would change', async () => {
    const log = recordLog()
    const project = makeProject({ dryrun: true, log })

    await target_add([targetRef('go')], project.actx)

    const files = reported(log)
    ok(0 < files.length, 'a dry run reported no files at all')

    for (const want of ['model/target/go.aontu', 'src/cmp/go/', 'tm/go/']) {
      ok(files.some((f: string) => f.includes(want)),
        'dry run did not report ' + want + ' (reported ' + files.length + ' files)')
    }

    // And it says so in words, not just by listing.
    ok(log.lines.some((l: any) => String(l.note || '').includes('nothing was written')),
      'dry run never stated that nothing was written')
  })


  test('target add DELETES nothing', async () => {
    const project = makeProject({ dryrun: true, log: recordLog() })
    const stale = 'tm/lua/STALE_MARKER.lua'

    project.fs.mkdirSync(ROOT + '/tm/lua', { recursive: true })
    project.fs.writeFileSync(ROOT + '/' + stale, '-- stale\n')

    await target_add([targetRef('lua')], project.actx)

    ok(project.fs.existsSync(ROOT + '/' + stale),
      'a dry run deleted a stale template')
  })


  test('target add reports the deletions it would make', async () => {
    const log = recordLog()
    const project = makeProject({ dryrun: true, log })
    const stale = 'tm/lua/STALE_MARKER.lua'

    project.fs.mkdirSync(ROOT + '/tm/lua', { recursive: true })
    project.fs.writeFileSync(ROOT + '/' + stale, '-- stale\n')

    await target_add([targetRef('lua')], project.actx)

    // A preview that silently omits the removals is as misleading as one that
    // omits the writes.
    ok(log.lines.some((l: any) =>
      String(l.note || '').includes('would remove') &&
      String(l.note || '').includes('STALE_MARKER.lua')),
      'dry run never reported the stale template it would remove')
  })


  // The control: with the flag off, the prune really does remove it.
  test('without the flag, target add prunes the stale template', async () => {
    const project = makeProject({})
    const stale = 'tm/lua/STALE_MARKER.lua'

    project.fs.mkdirSync(ROOT + '/tm/lua', { recursive: true })
    project.fs.writeFileSync(ROOT + '/' + stale, '-- stale\n')
    project.fs.mkdirSync(ROOT + '/log', { recursive: true })
    project.fs.appendFileSync(ROOT + '/log/copies.jsonl', JSON.stringify({
      op: 'add', files: { [stale]: fingerprint('-- stale\n') },
    }) + '\n')

    await target_add([targetRef('lua')], project.actx)

    ok(!project.fs.existsSync(ROOT + '/' + stale),
      'the prune stopped removing stale templates')
  })


  // A port writes its LICENSE and VERSION at generate, so recorded copies of
  // their templates go with the next add.
  test('target add prunes the LICENSE and VERSION templates a port now writes', async () => {
    const project = makeProject({})
    const kept: Record<string, string> = { 'tm/go/VERSION': '0.0.1\n', 'tm/go/LICENSE': 'MIT License\n' }
    project.fs.mkdirSync(ROOT + '/tm/go', { recursive: true })
    project.fs.mkdirSync(ROOT + '/log', { recursive: true })
    for (const [rel, text] of Object.entries(kept)) {
      project.fs.writeFileSync(ROOT + '/' + rel, text)
      project.fs.appendFileSync(ROOT + '/log/copies.jsonl', JSON.stringify({
        op: 'add', files: { [rel]: fingerprint(text) },
      }) + '\n')
    }

    await target_add([targetRef('go')], project.actx)

    deepStrictEqual(Object.keys(kept).filter((rel) => project.fs.existsSync(ROOT + '/' + rel)), [],
      'a retired template survived the add')
  })


  test('feature add writes nothing', async () => {
    // A target must exist for `feature add` to have anywhere to put source.
    const project = makeProject({ target: { go: { name: 'go' } } })
    await target_add([targetRef('go')], project.actx)
    const before = project.files()

    project.actx.opts.dryrun = true
    await feature_add(['retry'], project.actx)

    deepStrictEqual(project.files(), before,
      'a dry-run feature add changed the project')
  })


  // The control: with the flag off, the same call DOES write. Without this,
  // a harness that silently generated nothing would pass the tests above.
  test('without the flag, target add writes', async () => {
    const project = makeProject({})

    await target_add([targetRef('go')], project.actx)

    const files = project.files()
    ok(10 < files.length, 'target add wrote almost nothing: ' + files.length)
    ok(files.includes('model/target/go.aontu'), 'target add wrote no target model')
  })
})


// The model build hands its own fs and dry-run flag to the sdkgen step, as
// @voxgig/model does; nothing in the project may change under it.
describe('a dry generate through makeBuild', () => {

  async function built(fs: any, dryrun: boolean, extra?: string, own: { dryrun?: boolean } = {}) {
    const rootfile = Path.join(Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-dryroot-')), 'Root.js')
    ;(globalThis as any).__sdkgenDryRoot = makeRoot()
    Fs.writeFileSync(rootfile, 'module.exports = { Root: globalThis.__sdkgenDryRoot }\n')

    const cwd = process.cwd()
    process.chdir(SCAFFOLD)
    try {
      const build = await SdkGen.makeBuild({ folder: STAGE, root: rootfile, ...own } as any)
      const res = await build(makeModel(['ts', 'go'], undefined, extra),
        { fs: layeredFs(fs), dryrun, log: quietLog(), spec: {} }, {})
      ok(res.ok)
    }
    finally {
      process.chdir(cwd)
      Fs.rmSync(Path.dirname(rootfile), { recursive: true, force: true })
    }
  }

  test('leaves the tree byte-identical: no write, no restore, no prune', async () => {
    const { fs, vol } = memfs({})
    await built(fs, false, namedEntity('comet'))

    const out = (rel: string) => Path.join(STAGE, ...rel.split('/'))
    // memfs keys its tree with forward slashes and no drive, whatever the
    // platform joins with.
    const posix = (p: string) => p.split('\\').join('/').replace(/^[A-Za-z]:/, '')
    const generated = Object.keys(vol.toJSON())
    const gone = generated.find((p) => p.endsWith('.ts') && posix(p).includes(posix(Path.join(STAGE, 'ts', 'src'))))
    ok(null != gone, 'the fixture generated no ts source')
    fs.unlinkSync(gone)
    fs.appendFileSync(out('ts/package.json'), '\n// local edit\n')
    ok(Object.keys(vol.toJSON()).some((p) => /comet/i.test(p)), 'nothing to prune')

    const before = vol.toJSON()
    await built(fs, true)

    deepStrictEqual(vol.toJSON(), before, 'a dry generate changed the project')
  })

  // The control: the same call without the flag restores, rewrites and prunes.
  test('without the flag, the same run changes the tree', async () => {
    const { fs, vol } = memfs({})
    await built(fs, false, namedEntity('comet'))
    const before = vol.toJSON()
    await built(fs, false)
    ok(Object.keys(before).some((p) => /comet/i.test(p)))
    ok(!Object.keys(vol.toJSON()).some((p) => /comet/i.test(p) && p.includes(Path.join(STAGE, 'ts'))),
      'the control run pruned nothing')
  })

  // A dryrun given to makeBuild wins over the model build's, false included.
  test('an explicit dryrun: false on makeBuild generates under a dry model build', async () => {
    const { fs, vol } = memfs({})
    await built(fs, false, namedEntity('comet'))
    const before = vol.toJSON()
    await built(fs, true, undefined, { dryrun: false })
    ok(Object.keys(before).some((p) => /comet/i.test(p)))
    ok(!Object.keys(vol.toJSON()).some((p) => /comet/i.test(p) && p.includes(Path.join(STAGE, 'ts'))),
      'makeBuild({ dryrun: false }) wrote nothing under a dry model build')
  })

  test('an explicit dryrun: true on makeBuild writes nothing under a live model build', async () => {
    const { fs, vol } = memfs({})
    await built(fs, false, namedEntity('comet'))
    const before = vol.toJSON()
    await built(fs, false, undefined, { dryrun: true })
    deepStrictEqual(vol.toJSON(), before, 'makeBuild({ dryrun: true }) changed the project')
  })
})
