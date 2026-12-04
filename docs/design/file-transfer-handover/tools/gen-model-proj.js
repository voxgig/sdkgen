// Generates several targets of one project from a model fragment, onto disk.
//   node gen-model-proj.js <worktree>/ts <targets csv> <projectdir> <features csv> '<expression>'
// In scope: CLEAN_BINARY, CODEC_MODEL, SESSION_MODEL, PLUGINS([names]), FILE(path) (a file's text).
const Path = require('node:path')
const Fs = require('node:fs')
const tsdir = Path.resolve(process.argv[2])
const targets = process.argv[3].split(',')
const project = Path.resolve(process.argv[4])
const features = process.argv[5].split(',')
const { memfs } = require(Path.join(tsdir, 'node_modules', 'memfs'))
const { SdkGen } = require(Path.join(tsdir, 'dist', 'sdkgen.js'))
const H = require(Path.join(tsdir, 'dist-test', 'generateharness.js'))
const { CODEC_MODEL, SESSION_MODEL } = require(Path.join(tsdir, 'dist-test', 'codeccases.js'))
const lanes = Fs.readFileSync(Path.join(tsdir, 'dist-test', 'generatedcompile.test.js'), 'utf8')
const m = /const CLEAN_BINARY = (`[\s\S]*?[^\\]`);/.exec(lanes)
const CLEAN_BINARY = eval(m[1])
const PLUGINS = (names) => names.map((p) => `main: kit: feature: binary: plugin: '${p}': active: true`).join('\n')
const FILE = (p) => Fs.readFileSync(p, 'utf8')
const extra = eval(process.argv[6])
;(async () => {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: H.layeredFs(fs), folder: H.STAGE, root: '', pino: H.makeLog() })
  const cwd = process.cwd()
  process.chdir(H.SCAFFOLD)
  const res = await sdkgen.generate({ model: H.makeModel(targets, undefined, extra, features), root: H.makeRoot() })
  process.chdir(cwd)
  if (true !== res.ok) throw new Error('generation did not report ok')
  Fs.rmSync(project, { recursive: true, force: true })
  let n = 0
  for (const [path, content] of Object.entries(vol.toJSON())) {
    const rel = Path.relative(H.STAGE, path).split(Path.sep).join('/')
    if (rel.includes('.jostraca/')) continue
    if (!targets.some((t) => rel.startsWith(t + '/'))) continue
    const out = Path.join(project, rel)
    Fs.mkdirSync(Path.dirname(out), { recursive: true })
    Fs.writeFileSync(out, content)
    n++
  }
  console.log('generated ' + n + ' file(s) into ' + project)
})().catch((err) => { console.error(String(err && err.stack || err).slice(0, 1500)); process.exit(1) })
