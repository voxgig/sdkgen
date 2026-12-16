
import { test, describe, before, after } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { Aontu } from 'aontu'
import { cmp, Project, Folder, File, Content } from 'jostraca'

import {
  stageConsumer, generateInto, manifestParity, PLACEHOLDERS, volumeKey, textGuard,
} from '../dist/testkit.js'

import { checkPackage } from '../dist/action/check.js'
import { languageFor } from '../dist/helpers/targetLanguage.js'


const FIXTURE = Path.resolve(__dirname, '..', 'test', 'fixture', 'acme-widgets')
const PKGNAME = '@acme/sdkgen-widgets'

const SDKGEN = Path.resolve(__dirname, '..')


const API = `
main: kit: info: { title: 'Demo', version: '1.0.0', auth: false }
main: kit: config: headers: { 'content-type': 'application/json' }

main: kit: entity: planet: {
  alias: field: {}
  name: "planet"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    title: { name: "title", kind: "field", type: "\`$STRING\`", required: true }
  }
  fields: {
    "id": { h: 'Id', n: "id",    r: true, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: true, t: "\`$STRING\`" }
  }
  op: { list: { name: "list", points: [ {
    g: {}, m: "GET", o: "/planet", s: [{ lit: "planet" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] } }
}

main: kit: entity: hidden: {
  alias: field: {}
  name: "hidden"
  active: false
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: { list: { name: "list", points: [ {
    g: {}, m: "GET", o: "/hidden", s: [{ lit: "hidden" }]
    t: { req: "\`reqdata\`", res: "\`body\`" } } ] } }
}
`


function consumerModel(sdk: string, extra = ''): any {
  const src = [
    '@"@voxgig/apidef/model/apidef.aontu"',
    '@"@voxgig/sdkgen/model/sdkgen.aontu"',
    '@"./target/target-index.aontu"',
    '@"./feature/feature-index.aontu"',
    "name: 'demo'",
    API,
    extra,
  ].join('\n')

  const path = Path.join(sdk, 'model', 'generate-test.aontu')
  Fs.writeFileSync(path, src)

  const errs: any[] = []
  const model = new Aontu().generate(src, { path, errs })

  strictEqual(errs.length, 0,
    'consumer model did not compile: ' +
    errs.map((e: any) => `[${e.why}] ${e.msg}`).join(' | '))

  return model
}


describe('testkit over the fixture package', () => {

  let consumer: any
  let files: Record<string, string> = {}
  let leaks: string[] = []

  before(async () => {
    consumer = stageConsumer({ recordLog: true })
    await consumer.addPackage(FIXTURE)
    consumer.compile()

    const out = await generateInto(consumer, { model: consumerModel(consumer.sdk) })
    files = out.files
    leaks = out.leaks
  })

  after(() => {
    if (null != consumer) consumer.cleanup()
  })


  test('package add installs every kind the manifest provides', () => {
    const installed = consumer.files()

    for (const path of [
      'model/target/wtest.aontu',
      'model/feature/wfeat.aontu',
      'model/edition/wcat.aontu',
      'src/cmp/wtest/Main_wtest.ts',
      'src/cmp/wtest/Language_wtest.ts',
      'src/cmp/edition/wcat/Main_wcat.ts',
      'tm/wtest/README.md',
    ]) {
      ok(installed.includes(path), 'not installed: ' + path +
        '\ngot:\n  ' + installed.join('\n  '))
    }
  })


  test('a kind the project predates gets its index created', () => {
    ok(consumer.files().includes('model/edition/edition-index.aontu'),
      'no edition index was created')

    const index = Fs.readFileSync(
      Path.join(consumer.sdk, 'model', 'edition', 'edition-index.aontu'), 'utf8')
    ok(index.includes('@"./wcat.aontu"'), 'edition index: ' + index)
  })


  test('every installed item records the package as provenance', () => {
    for (const rel of [
      'model/target/wtest.aontu',
      'model/feature/wfeat.aontu',
      'model/edition/wcat.aontu',
    ]) {
      const src = Fs.readFileSync(Path.join(consumer.sdk, rel), 'utf8')
      ok(src.includes("package: '" + PKGNAME + "'"),
        rel + ' carries no package provenance:\n' + src)
    }
  })


  // The package's own components RAN — the half a memfs project cannot reach.
  // Asserted on content, not on existence: a component that emitted a
  // constant would pass an existence check while proving nothing about
  // whether it saw the model.
  test('the package\'s components run and see the model', () => {
    const client = files['wtest/src/client.wt']
    ok(null != client,
      'no client file generated; got:\n  ' + Object.keys(files).join('\n  '))

    ok(client.includes('sdk demo'), 'the API name did not reach it: ' + client)
    ok(client.includes('entities planet'), 'the entity did not reach it: ' + client)
    ok(client.includes('wfeat'), 'the feature did not reach it: ' + client)

    ok(null != files['wtest/entity/planet.wt'], 'no per-entity file')
    ok(files['wtest/entity/planet.wt'].includes('fields id title'),
      'the entity file did not describe the entity: ' +
      files['wtest/entity/planet.wt'])
  })


  // The placement the standard Root gives the same declaration, which it
  // takes only with the root documents switched off.
  test('a target declaring `output: root` is generated at the project root',
    async () => {
      const out = await generateInto(consumer, {
        model: consumerModel(consumer.sdk,
          'main: kit: target: wtest: output: root: true\n' +
          'main: kit: phase: top: active: false'),
      })

      ok(null != out.files['src/client.wt'],
        'not generated at the root; got:\n  ' + Object.keys(out.files).join('\n  '))
      deepStrictEqual(
        Object.keys(out.files).filter((p) => p.startsWith('wtest/')), [],
        'still generated under wtest/')
    })


  test('the root documents are written only on request, and follow the top phase',
    async () => {
      ok(null == files['README.md'], 'the default call wrote a root README')

      const asked = await generateInto(consumer, {
        model: consumerModel(consumer.sdk), top: true })
      ok(null != asked.files['README.md'], 'no root README with `top: true`')

      const off = await generateInto(consumer, {
        model: consumerModel(consumer.sdk, 'main: kit: phase: top: active: false'),
        top: true,
      })
      ok(null == off.files['README.md'], 'a root README with the top phase off')
    })


  // The run override reaches generation as the build option, scoped to this
  // call: no process-wide SDKGEN_EXTERNAL for a parallel runner to share.
  test('the run override relocates a target for one call', async () => {
    const out = await generateInto(consumer, {
      model: consumerModel(consumer.sdk),
      external: { wtest: { path: '../wtest-out' } },
      outside: ['../wtest-out'],
    })

    ok(null != out.outside['../wtest-out']['src/client.wt'],
      'not generated at the override; got:\n  ' +
      Object.keys(out.outside['../wtest-out']).join('\n  '))
    deepStrictEqual(
      Object.keys(out.files).filter((p) => p.startsWith('wtest/')), [],
      'still generated under wtest/')
  })


  // The same property the bundled targets are now held to, for an EXTERNAL
  // one. A package author reading the authoring guide has to end up here by
  // default, so the fixture models the correct access and this pins it.
  test('an inactive entity reaches no external target either', () => {
    const named = Object.keys(files).filter((p) => /hidden/i.test(p))
    deepStrictEqual(named, [],
      'the inactive entity generated files: ' + named.join(', '))
  })


  test('no placeholder survives into generated output', () => {
    deepStrictEqual(leaks, [],
      'placeholder leak — a replace map did not reach these files.\n' +
      'tokens scanned: ' + PLACEHOLDERS.join(', '))
  })


  test('a token the target\'s own language module declares is scanned for too', async () => {
    const model = consumerModel(consumer.sdk)
    const out = await generateInto(consumer, {
      model,
      root: cmp(function Root() {
        Project({}, () => {
          Folder({ name: 'wtest' }, () => {
            File({ name: 'leak.wt' }, () => Content('ns WIDGETNS\nmod GOMODULE\n'))
          })
        })
      }),
    })

    deepStrictEqual(languageFor(model, 'wtest').placeholders, { WIDGETNS: 'widget namespace' },
      'the package\'s module did not answer for its target')
    deepStrictEqual(out.leaks, ['wtest/leak.wt: WIDGETNS'],
      'only the tokens every target takes and those this target declares are scanned for')
  })


  // `package check` is what a package author runs before publishing, so the
  // fixture has to pass it — otherwise the fixture is teaching a shape the
  // checker rejects.
  test('package check reports no errors on the fixture', () => {
    const report: any = checkPackage(FIXTURE, {
      fs: () => Fs,
      log: consumer.log,
      folder: consumer.sdk,
    } as any)

    const errors = report.findings.filter((f: any) => 'error' === f.level)
    deepStrictEqual(errors.map((f: any) => f.point + ': ' + f.note), [],
      'the fixture package does not pass its own checker')
  })


  // The guard as a package author runs it: over a generation of a package
  // that is not the bundled scaffold, with nothing of sdkgen's own suite.
  test('the exported text guard reads a package\'s documents', async () => {
    const out = await generateInto(consumer, { model: consumerModel(consumer.sdk), top: true })
    const opts = { fences: { wtest: 'wtest' } }

    strictEqual(textGuard.length, 1, 'textGuard(files, opts?)')
    deepStrictEqual(textGuard(out.files, opts), [], 'the fixture\'s documents')

    const control = 'See [the missing page](missing.md).\n' +
      'An unfired $$model.nothing$$ marker.\n' +
      '```ts\nconst x = 1\n```\n' +
      'The wfeat feature is on.\n'
    const found = textGuard({ ...out.files, 'wtest/GUARD.md': control },
      { ...opts, absent: ['wfeat'] }).filter((f: any) => 'wtest/GUARD.md' === f.doc)
    deepStrictEqual(found.map((f: any) => [f.relation, f.cause]), [
      ['link', 'wtest/missing.md'],
      ['marker', 'unfired'],
      ['fence', 'ts'],
      ['off', 'wfeat'],
    ])
    deepStrictEqual(Object.keys(found[0]).sort(), ['cause', 'doc', 'line', 'relation'])

    ok(0 < textGuard(out.files, { ...opts, absent: ['wfeat'] }).length,
      'no document names the feature the run carries')
    const left = consumerModel(consumer.sdk)
    delete left.main.kit.feature.wfeat
    const without = await generateInto(consumer, { model: left, top: true })
    deepStrictEqual(textGuard(without.files, { ...opts, absent: ['wfeat'] }), [],
      'a document still names the feature the run left out')
  })


  test('the manifest\'s declared parity tier is readable', () => {
    deepStrictEqual(manifestParity(FIXTURE), { wtest: 'UNCOVERED' })
  })
})


describe('testkit: volume keys', () => {

  test('drops the drive letter and normalises separators', () => {
    strictEqual(
      volumeKey('C:\\Users\\RUNNER~1\\AppData\\Local\\Temp\\sdkgen-consumer-x'),
      '/Users/RUNNER~1/AppData/Local/Temp/sdkgen-consumer-x')

    strictEqual(volumeKey('D:\\a\\b'), '/a/b')
    strictEqual(volumeKey('d:/a/b'), '/a/b')
  })

  test('leaves a POSIX path untouched', () => {
    strictEqual(volumeKey('/tmp/sdkgen-consumer-x'), '/tmp/sdkgen-consumer-x')
    strictEqual(volumeKey('/var/folders/ab/cd/T/x'), '/var/folders/ab/cd/T/x')
  })

  test('a root and a volume key for the same place now agree', () => {
    const root = 'C:\\Users\\RUNNER~1\\AppData\\Local\\Temp\\sdkgen-consumer-UsnHPV'
    const path = '/Users/RUNNER~1/AppData/Local/Temp/sdkgen-consumer-UsnHPV/wtest/entity/planet.wt'

    ok(volumeKey(path).startsWith(volumeKey(root) + '/'),
      'the volume key is not under the root key:\n  ' +
      volumeKey(root) + '\n  ' + volumeKey(path))

    strictEqual(volumeKey(path).slice(volumeKey(root).length + 1),
      'wtest/entity/planet.wt')
  })
})


describe('testkit: staging teardown', () => {

  test('removes the staged tree and leaves the checkout untouched', () => {
    const canary = Path.join(SDKGEN, 'package.json')
    const before = {
      entries: Fs.readdirSync(SDKGEN).length,
      canary: Fs.statSync(canary).size,
      trees: Fs.readdirSync(Path.join(SDKGEN, 'project', '.sdk', 'tm')).length,
    }

    const staged = stageConsumer()
    const link = Path.join(
      staged.sdk, 'node_modules', '@voxgig', 'sdkgen')

    ok(Fs.lstatSync(link).isSymbolicLink(),
      'the sdkgen entry is not a link, so this proves nothing about following one')
    strictEqual(Fs.realpathSync(link), Fs.realpathSync(SDKGEN),
      'the link does not point at this checkout')

    staged.cleanup()

    ok(!Fs.existsSync(staged.root), 'the staged tree was not removed')

    strictEqual(Fs.readdirSync(SDKGEN).length, before.entries,
      'entries disappeared from the package root — cleanup followed a link')
    strictEqual(Fs.statSync(canary).size, before.canary,
      'package.json changed size — cleanup reached into the checkout')
    strictEqual(
      Fs.readdirSync(Path.join(SDKGEN, 'project', '.sdk', 'tm')).length,
      before.trees,
      'template trees disappeared — cleanup followed a link')
  })
})


// THE OVERLAY BRANCH, which needs a bundled target present to overlay onto.
//
// Kept in its own consumer because installing `ts` pulls the whole bundled
// scaffold's feature set into the fan-out, and the suite above wants a
// project containing nothing but the package under test.
describe('testkit: a package feature overlaying a bundled target', () => {

  let consumer: any

  before(async () => {
    consumer = stageConsumer({ recordLog: true })
    await consumer.add('target', consumer.bundledRef('target', 'ts'))
    await consumer.addPackage(FIXTURE)
  })

  after(() => {
    if (null != consumer) consumer.cleanup()
  })


  // `wfeat` reaches `ts` through the package's OWN `tm/ts` overlay, because
  // the bundled ts target's tree knows nothing about it and an external
  // package cannot edit the scaffold.
  test('the feature\'s source lands in the bundled target\'s tree', () => {
    const installed = consumer.files()
    ok(installed.includes('tm/ts/src/feature/wfeat/wfeat.ts'),
      'the overlay did not reach ts:\n  ' +
      installed.filter((f: string) => f.startsWith('tm/ts/src/feature')).join('\n  '))
  })


  test('and in its own target\'s tree, by the other branch', () => {
    ok(consumer.files().includes('tm/wtest/feature/wfeat.wt'),
      'the feature source is missing from its own target')
  })


  test('and neither is reported as shadowing the other', () => {
    const shadowed = consumer.log.lines
      .filter((l: any) => 'feature-source-shadowed' === l.point)
      .filter((l: any) => 'wfeat' === l.feature)

    deepStrictEqual(shadowed, [],
      'wfeat was reported as shadowed by its own package')
  })
})
