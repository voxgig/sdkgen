// A scratch run of the lanes workflow: the jobs of diag.json in place of the
// lanes, each a list of shell lines whose output is shown as it comes.
const { spawnSync } = require('node:child_process')
const Fs = require('node:fs')
const Path = require('node:path')

const ROOT = Path.join(__dirname, '..')
const JOBS = JSON.parse(Fs.readFileSync(Path.join(__dirname, 'diag.json'), 'utf8'))

const [command, target, part] = process.argv.slice(2)

if ('plan' === command) {
  const run = JOBS.map((job, i) => ({
    target: job.target, part: String(i + 1) + ' ' + job.name, setup: job.setup ?? job.target,
    artifact: 'diag-' + (i + 1),
  }))
  Fs.appendFileSync(process.env.GITHUB_OUTPUT,
    'matrix=' + JSON.stringify(run) + '\ncount=' + run.length + '\n')
  console.log(JSON.stringify(run, null, 1))
}
else {
  const index = Number(part) - 1
  const job = JOBS[index]
  let failed = 0
  for (const line of job.lines) {
    console.log('::group::' + line.slice(0, 120))
    console.log('$ ' + line)
    const at = Date.now()
    const res = spawnSync('bash', ['-c', line], { cwd: ROOT, stdio: 'inherit' })
    console.log('::endgroup::')
    console.log('exit ' + res.status + ' after ' + Math.round((Date.now() - at) / 1000) + 's: ' +
      line.slice(0, 160))
    if (0 !== res.status) failed++
  }
  Fs.writeFileSync(process.argv.at(-1), JSON.stringify({ target, part, failed }))
  Fs.appendFileSync(process.env.GITHUB_OUTPUT, 'artifact=diag-' + (index + 1) + '\n')
  process.exitCode = 0 === failed ? 0 : 1
}
