// node gen.js <worktree> <outdir> <target> [extra-model-file|-] [features csv|all]
const Fs = require('node:fs')
const Path = require('node:path')
const [, , wt, out, target, extraFile, featureList] = process.argv
const PKG = Path.resolve(wt, 'ts')
const req = require('node:module').createRequire(Path.join(PKG, 'dist-test', 'x.js'))
const { memfs } = req('memfs')
const { SdkGen } = req('../dist/sdkgen.js')
const { makeModel, makeRoot, layeredFs, makeLog, BASIC_TEMPLATED } = req('./generateharness')
const STAGE = Path.join(PKG, 'dist-test-scaffold')
const SCAFFOLD = Path.join(PKG, 'project', '.sdk')
const all = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((n) => n.endsWith('.aontu') && 'feature-index.aontu' !== n).map((n) => n.replace(/\.aontu$/, ''))
;(async () => {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const extra = extraFile && '-' !== extraFile ? Fs.readFileSync(extraFile, 'utf8') : undefined
  const features = undefined === featureList ? undefined : 'all' === featureList ? all : featureList.split(',')
  const model = makeModel([target], undefined, extra, features, undefined, undefined)
  process.chdir(SCAFFOLD)
  const res = await sdkgen.generate({ model, root: makeRoot() })
  if (true !== res.ok) throw new Error('not ok')
  let n = 0
  Fs.rmSync(out, { recursive: true, force: true })
  for (const [path, content] of Object.entries(vol.toJSON())) {
    const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
    if (!rel.startsWith(target + '/') || rel.includes('/.jostraca/')) continue
    const to = Path.join(out, rel.slice(target.length + 1))
    Fs.mkdirSync(Path.dirname(to), { recursive: true })
    Fs.writeFileSync(to, content)
    n++
  }
  if ('ts' === target || 'js' === target) {
    Fs.symlinkSync(Path.join(PKG, 'node_modules'), Path.join(out, 'node_modules'), 'dir')
  }
  console.log(target + ': ' + n + ' files in ' + out)
})().catch((e) => { console.error(e); process.exit(1) })
