// node full.js <worktree> <projectdir> <target> <extra-model-file|-> [features csv|all]
// Writes a whole project: the SDK under <projectdir>/<target>, the root files, and .sdk/test.
const Fs = require('node:fs')
const Path = require('node:path')
const [, , wt, outdir, target, extraFile, featureList] = process.argv
const out = require('node:path').resolve(outdir)
const PKG = Path.resolve(wt, 'ts')
const req = require('node:module').createRequire(Path.join(PKG, 'dist-test', 'x.js'))
const { memfs } = req('memfs')
const { SdkGen } = req('../dist/sdkgen.js')
const harness = req('./generateharness')
const { makeModel, makeRoot, layeredFs, makeLog } = harness
const STAGE = Path.join(PKG, 'dist-test-scaffold')
const SCAFFOLD = Path.join(PKG, 'project', '.sdk')
const all = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((n) => n.endsWith('.aontu') && 'feature-index.aontu' !== n).map((n) => n.replace(/\.aontu$/, ''))
const src = Fs.readFileSync(Path.join(PKG, 'dist-test', 'generatedcompile.test.js'), 'utf8')
const cut = (name) => { const a = src.indexOf('\nfunction ' + name + '('); return src.slice(a, src.indexOf('\n}\n', a) + 3) }
const entityTestData = harness.entityTestData ||
  new Function('require', cut('entityTestData') + '; return entityTestData')(req)
const write = (to, content) => { Fs.mkdirSync(Path.dirname(to), { recursive: true }); Fs.writeFileSync(to, content) }
;(async () => {
  if (Fs.existsSync(out)) throw new Error('exists: ' + out)
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const extra = extraFile && '-' !== extraFile ? Fs.readFileSync(extraFile, 'utf8') : ''
  const base = 'main: kit: feature: secrets: { active: true plugin: vault: active: true }\n' +
    'main: kit: config: auth: active: true\n'
  const features = undefined === featureList || 'all' === featureList ? all : featureList.split(',')
  // An entity of the extra model takes the place of the fixture's own that would meet it.
  const drop = extra.includes('entity: graphql: {') ? ['graph_ql'] : []
  const make = () => {
    const model = makeModel([target], undefined, base + extra, features, undefined, undefined)
    for (const name of drop) {
      delete model.main.kit.entity[name]
      for (const [key, flow] of Object.entries(model.main.kit.flow || {})) if (name === flow.entity) delete model.main.kit.flow[key]
    }
    return model
  }
  process.chdir(SCAFFOLD)
  const model = make()
  const res = await sdkgen.generate({ model, root: makeRoot() })
  if (true !== res.ok) throw new Error('not ok')
  let n = 0
  for (const [path, content] of Object.entries(vol.toJSON())) {
    const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
    if (rel.startsWith('.jostraca/') || rel.includes('/.jostraca/')) continue
    if (rel.includes('/') && !rel.startsWith(target + '/')) continue
    write(Path.join(out, rel), content); n++
  }
  const named = make()
  if (req('../dist/helpers/modelNames.js').guardModelNames) req('../dist/helpers/modelNames.js').guardModelNames(named)
  for (const entity of Object.values(named.main.kit.entity || {})) {
    const Name = entity.name.split('_').map((w) => '' === w ? w : w[0].toUpperCase() + w.slice(1)).join('')
    write(Path.join(out, '.sdk/test/entity', entity.name, Name + 'TestData.json'), JSON.stringify(entityTestData(entity), null, 2))
  }
  Fs.copyFileSync(process.env.SDKGEN_CORPUS ?? '/home/user/create-sdkgen/project/standard/.sdk/test/test.json', Path.join(out, '.sdk/test/test.json'))
  if ('ts' === target || 'js' === target) {
    Fs.symlinkSync(Path.join(PKG, 'node_modules'), Path.join(out, target, 'node_modules'), 'dir')
  }
  console.log(target + ': ' + n + ' files in ' + out)
})().catch((e) => { console.error(e); process.exit(1) })
