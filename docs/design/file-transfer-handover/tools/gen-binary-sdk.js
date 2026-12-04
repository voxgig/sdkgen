// Generates one target's SDK from the binary lane's model (CODEC_MODEL plus the binary
// feature) onto disk, so its shipped binary suite can be run by hand.
//   node gen-binary-sdk.js <worktree>/ts <target> <projectdir> <features csv> [plugins csv|-]
// The lane generates with features test,log,binary and plugins digest,fs,stream (and resume,
// session-tus,session-rufh where the target has them; a session plugin adds the session model).
// Run `npm run build` in <worktree>/ts first. The SDK lands in <projectdir>/<target>.
const Path = require('node:path')
const Fs = require('node:fs')
const tsdir = Path.resolve(process.argv[2])
const target = process.argv[3]
const project = Path.resolve(process.argv[4])
const features = process.argv[5].split(',')
const plugins = (process.argv[6] && '-' !== process.argv[6]) ? process.argv[6].split(',') : []
const root = Path.join(project, target)
const { memfs } = require(Path.join(tsdir, 'node_modules', 'memfs'))
const { SdkGen } = require(Path.join(tsdir, 'dist', 'sdkgen.js'))
const H = require(Path.join(tsdir, 'dist-test', 'generateharness.js'))
const { CODEC_MODEL, SESSION_MODEL } = require(Path.join(tsdir, 'dist-test', 'codeccases.js'))
// A session dialect among the plugins adds the lane's session entities, as the lanes do.
const sessions = plugins.some((p) => p.startsWith('session-'))
const extra = CODEC_MODEL + (sessions ? '\n' + SESSION_MODEL : '') + '\n' + plugins.map((p) => `main: kit: feature: binary: plugin: '${p}': active: true`).join('\n')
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
