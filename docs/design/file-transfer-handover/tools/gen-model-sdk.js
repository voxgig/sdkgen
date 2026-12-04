// Generates one target's SDK from a model fragment given as a JavaScript expression, onto disk.
//   node gen-model-sdk.js <worktree>/ts <target> <projectdir> <features csv> '<expression>'
// In scope for the expression: CLEAN_BINARY (the clean lanes' scan entity), CODEC_MODEL,
// SESSION_MODEL, AUTH_HEADER (the first clean model's auth line), PLUGINS([names]).
// Run `npm run build` in <worktree>/ts first. The SDK lands in <projectdir>/<target>.
const Path = require('node:path')
const Fs = require('node:fs')
const tsdir = Path.resolve(process.argv[2])
const target = process.argv[3]
const project = Path.resolve(process.argv[4])
const features = process.argv[5].split(',')
const root = Path.join(project, target)
const { memfs } = require(Path.join(tsdir, 'node_modules', 'memfs'))
const { SdkGen } = require(Path.join(tsdir, 'dist', 'sdkgen.js'))
const H = require(Path.join(tsdir, 'dist-test', 'generateharness.js'))
const { CODEC_MODEL, SESSION_MODEL } = require(Path.join(tsdir, 'dist-test', 'codeccases.js'))
const lanes = Fs.readFileSync(Path.join(tsdir, 'dist-test', 'generatedcompile.test.js'), 'utf8')
const m = /const CLEAN_BINARY = (`[\s\S]*?[^\\]`);/.exec(lanes)
if (null == m) throw new Error('CLEAN_BINARY not found')
const CLEAN_BINARY = eval(m[1])
const AUTH_HEADER = "\nmain: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }\n"
const PLUGINS = (names) => names.map((p) => `main: kit: feature: binary: plugin: '${p}': active: true`).join('\n')
const extra = eval(process.argv[6])
;(async () => {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: H.layeredFs(fs), folder: H.STAGE, root: '', pino: H.makeLog() })
  const cwd = process.cwd()
  process.chdir(H.SCAFFOLD)
  const res = await sdkgen.generate({ model: H.makeModel([target], undefined, extra, features), root: H.makeRoot() })
  process.chdir(cwd)
  if (true !== res.ok) throw new Error('generation did not report ok')
  Fs.rmSync(root, { recursive: true, force: true })
  let n = 0
  for (const [path, content] of Object.entries(vol.toJSON())) {
    const rel = Path.relative(H.STAGE, path).split(Path.sep).join('/')
    if (rel.includes('.jostraca/')) continue
    if (!rel.startsWith(target + '/')) continue
    const out = Path.join(root, rel.slice(target.length + 1))
    Fs.mkdirSync(Path.dirname(out), { recursive: true })
    Fs.writeFileSync(out, content)
    n++
  }
  console.log('generated ' + n + ' file(s) into ' + root)
})().catch((err) => { console.error(err); process.exit(1) })
