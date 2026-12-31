// node sweep.js <target> <outdir> <names file> [from] [count]: an SDK with one entity per name.
const Fs = require('node:fs'), Path = require('node:path')
const [, , target, out, names, from, count] = process.argv
const PKG = Path.resolve(__dirname, '..', '..')
const req = require('node:module').createRequire(Path.join(PKG, 'dist-test', 'x.js'))
const { memfs } = req('memfs')
const { SdkGen } = req('../dist/sdkgen.js')
const { makeModel, makeRoot, layeredFs, makeLog, namedEntity } = req('./generateharness')
const STAGE = Path.join(PKG, 'dist-test-scaffold'), SCAFFOLD = Path.join(PKG, 'project', '.sdk')
const all = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((n) => n.endsWith('.aontu') && 'feature-index.aontu' !== n).map((n) => n.replace(/\.aontu$/, ''))
const features = 'all' === process.env.SWEEP_FEATURES ? all : undefined
const at = Number(from ?? 0)
const list = Fs.readFileSync(names, 'utf8').trim().split(/\s+/).slice(at, at + Number(count ?? 1e6))
;(async () => {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const model = makeModel([target], undefined, list.map((n) => namedEntity(n)).join('\n'), features, undefined, undefined)
  const full = Path.resolve(out)
  process.chdir(SCAFFOLD)
  const res = await sdkgen.generate({ model, root: makeRoot() })
  if (true !== res.ok) throw new Error('not ok')
  let n = 0
  for (const [path, content] of Object.entries(vol.toJSON())) {
    const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
    if (!rel.startsWith(target + '/') || rel.includes('/.jostraca/')) continue
    const to = Path.join(full, rel.slice(target.length + 1))
    Fs.mkdirSync(Path.dirname(to), { recursive: true }); Fs.writeFileSync(to, content); n++
  }
  if ('ts' === target || 'js' === target) Fs.symlinkSync(Path.join(PKG, 'node_modules'), Path.join(full, 'node_modules'), 'dir')
  console.log(target + ': ' + n + ' files, ' + list.length + ' names')
})().catch((e) => { console.error(String(e.message).replace(/\x1b\[[0-9;]*m/g, '').slice(0, 1500)); process.exit(1) })
