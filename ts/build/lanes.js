#!/usr/bin/env node
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

// The toolchain lanes of test/generatedcompile.test.ts, run per target in
// shards and remembered by fingerprint: a shard that passes on main uploads an
// artifact named for its target's fingerprint, so a later run, a release among
// them, runs only the targets with no complete set. build/lanes.json holds
// each target's shard count and the unit weights that balance them.

//   node build/lanes.js fingerprint | weights <report.json>...
//   node build/lanes.js plan [--force | --sample] [--offline]
//   node build/lanes.js run <target> [<k>/<n> [<report.json>]]   (1/1 by default)
//   node build/lanes.js rest

const Fs = require('node:fs')
const Os = require('node:os')
const Path = require('node:path')
const Crypto = require('node:crypto')
const { execFileSync, spawnSync } = require('node:child_process')

const { PARTS, namePattern } = require('./nightly-parts')

const TS = Path.join(__dirname, '..')
const ROOT = Path.join(TS, '..')
const LANES = 'dist-test/generatedcompile.test.js'
const CONFIG_FILE = Path.join(__dirname, 'lanes.json')
const SCHEMA = 'lanes-v1'
const TRUSTED_BRANCH = 'main'
const WEIGHT_FLOOR_MS = 10000

// How the lanes' toolchains are installed and run is part of what they prove.
const HARNESS = ['.github/actions/toolchains/action.yml', '.github/actions/toolchains/ubuntu-source.sh',
  '.github/workflows/lanes.yml']

// A consumer target generates beside the SDK it wraps.
const SIBLINGS = { 'go-cli': ['go'], 'go-mcp': ['go'], 'py-data': ['py'] }

const OWNED = [
  /^project\/\.sdk\/tm\/([^/]+)\//,
  /^project\/\.sdk\/src\/cmp\/([^/]+)\//,
  /^project\/\.sdk\/model\/target\/([^/]+)\.aontu$/,
]

// What a release changes, blanked so that a version bump moves no fingerprint.
const VERSIONED = {
  'package.json': (text) => withoutVersion(text, (pkg) => { delete pkg.version }),
  'package-lock.json': (text) => withoutVersion(text, (lock) => {
    delete lock.version
    if (null != lock.packages?.['']) delete lock.packages[''].version
  }),
  'project/sdkgen-package.json': (text) => withoutVersion(text, (pkg) => { delete pkg.version }),
  'bin/voxgig-sdkgen': (text) => text.replace(/const VERSION = '[^']*'/, "const VERSION = ''"),
}

// Skips a fully provisioned ubuntu runner gives too. Any other skip in a shard
// fails it, so a lane that lost its toolchain is never remembered as passed.
const EXPECTED_SKIPS = [
  /^set SDKGEN_SHAPES=1 to run every shape/,
  /: no typed cause chain to probe$/,
  /: no proxied tls probe for this target$/,
  /: the probe has no live transport here$/,
  /: no built-in transport here$/,
  /^mypy is not installed$/,
  /^needs a project corpus: SDKGEN_PROJECT_CORPUS=/,
  /^the example app's dependencies are not installed \(npm ci in /,
  /^HTTP::Tiny needs IO::Socket::SSL for https, and it is not installed here$/,
]


function withoutVersion(text, drop) {
  const json = JSON.parse(text)
  drop(json)
  return JSON.stringify(json)
}


function sha256(text) {
  return Crypto.createHash('sha256').update(text).digest('hex')
}


function git(args) {
  return execFileSync('git', args, { cwd: ROOT, encoding: 'utf8', maxBuffer: 1 << 28 })
}


function readConfig() {
  return JSON.parse(Fs.readFileSync(CONFIG_FILE, 'utf8'))
}


// What a fingerprint reads at a revision: the package's files, relative to
// ts/, and the harness files, each with its blob id.
function trackedFiles(rev = 'HEAD') {
  const pkg = JSON.parse(git(['show', rev + ':ts/package.json']))
  const roots = [...pkg.files, 'package.json', 'package-lock.json']
  const out = git(['ls-tree', '-r', '-z', '--full-tree', rev, '--', 'ts', ...HARNESS])
  return out.split('\0').filter(Boolean).map((line) => {
    const [meta, path] = line.split('\t')
    return { path: path.startsWith('ts/') ? path.slice('ts/'.length) : path, oid: meta.split(' ')[2] }
  }).filter((f) => HARNESS.includes(f.path) ||
    roots.some((r) => f.path === r || f.path.startsWith(r + '/')))
}


function targetsOf(files) {
  return files.map((f) => /^project\/\.sdk\/model\/target\/([^/]+)\.aontu$/.exec(f.path)?.[1])
    .filter(Boolean).sort()
}


function ownerOf(path, targets) {
  for (const re of OWNED) {
    const m = re.exec(path)
    if (null != m) return targets.includes(m[1]) ? m[1] : null
  }
  return null
}


function fingerprintsOf(files, read, config) {
  const targets = targetsOf(files)
  const lines = { '': [] }
  for (const t of targets) lines[t] = []
  for (const f of files) {
    const blank = VERSIONED[f.path]
    const id = null == blank ? f.oid : sha256(blank(read(f)))
    lines[ownerOf(f.path, targets) ?? ''].push(id + ' ' + f.path)
  }
  const fps = {}
  for (const t of targets) {
    const own = [t, ...(SIBLINGS[t] ?? [])].flatMap((o) => lines[o] ?? [])
    fps[t] = sha256([SCHEMA, 'config ' + JSON.stringify(config[t] ?? null),
      ...[...lines[''], ...own].sort()].join('\n')).slice(0, 16)
  }
  return fps
}


function fingerprints(rev = 'HEAD', config = readConfig()) {
  return fingerprintsOf(trackedFiles(rev), (f) => git(['cat-file', 'blob', f.oid]), config)
}


// The weighed units of a target in n bins, heaviest first into the lightest.
function assignment(target, n, config = readConfig()) {
  const weights = config[target]?.weights ?? {}
  const bins = Array.from({ length: n }, () => ({ load: 0, units: [] }))
  const names = Object.keys(weights)
    .sort((a, b) => weights[b] - weights[a] || (a < b ? -1 : a > b ? 1 : 0))
  for (const name of names) {
    let at = 0
    for (let i = 1; i < n; i++) if (bins[i].load < bins[at].load) at = i
    bins[at].load += weights[name]
    bins[at].units.push(target + ': ' + name)
  }
  return bins
}


function shardCount(target, config) {
  const n = config[target]?.shards
  if (!Number.isInteger(n) || n < 1) {
    throw new Error(target + ' has no shard count in build/lanes.json')
  }
  return n
}


function artifactName(target, fp, k, n) {
  return 'lane-' + target + '-' + fp + '-' + k + 'of' + n
}


function parsePart(part) {
  const m = /^(\d+)\/(\d+)$/.exec(part ?? '')
  const [k, n] = null == m ? [] : [Number(m[1]), Number(m[2])]
  return null != m && 1 <= k && k <= n ? { k, n } : null
}


function shardsOf(fps, config, { sample = false } = {}) {
  return Object.keys(fps).flatMap((target) => {
    const n = shardCount(target, config)
    return Array.from({ length: sample ? 1 : n }, (_, i) => ({
      target, part: (i + 1) + '/' + n,
      setup: [target, ...(SIBLINGS[target] ?? [])].join(' '),
      artifact: artifactName(target, fps[target], i + 1, n),
    }))
  })
}


// A target counts as passed only with every shard: after a change to the lane
// file, a shard run again could miss a unit that moved into one kept.
function toRun(shards, passed) {
  const partial = new Set(shards.filter((s) => !passed.has(s.artifact)).map((s) => s.target))
  return shards.filter((s) => partial.has(s.target))
}


// Only a run on main of this repository counts; a fork's runs carry its id.
function trusted(artifact) {
  const run = artifact.workflow_run ?? {}
  return !artifact.expired && TRUSTED_BRANCH === run.head_branch &&
    null != run.repository_id && run.repository_id === run.head_repository_id
}


async function passedOnMain(names, { token, repo, api = 'https://api.github.com' }) {
  const found = new Set()
  const queue = [...names]
  async function worker() {
    while (0 < queue.length) {
      const name = queue.shift()
      const res = await fetch(api + '/repos/' + repo + '/actions/artifacts?per_page=100&name=' +
        encodeURIComponent(name), { headers: {
        accept: 'application/vnd.github+json',
        authorization: 'Bearer ' + token,
        'x-github-api-version': '2022-11-28',
      } })
      if (!res.ok) {
        throw new Error('listing artifact ' + name + ': HTTP ' + res.status + ' ' + await res.text())
      }
      if ((await res.json()).artifacts.some(trusted)) found.add(name)
    }
  }
  await Promise.all(Array.from({ length: 8 }, worker))
  return found
}


async function plan(argv) {
  const force = argv.includes('--force')
  const sample = argv.includes('--sample')
  const offline = argv.includes('--offline') || force || sample
  const config = readConfig()
  const fps = fingerprints('HEAD', config)
  const shards = shardsOf(fps, config, { sample })

  let passed = new Set()
  if (!offline) {
    const token = process.env.GH_TOKEN ?? process.env.GITHUB_TOKEN
    const repo = process.env.GITHUB_REPOSITORY
    if (null == token || null == repo) {
      throw new Error('plan reads artifacts from GitHub: set GH_TOKEN and GITHUB_REPOSITORY, ' +
        'or pass --offline')
    }
    passed = await passedOnMain(shards.map((s) => s.artifact),
      { token, repo, api: process.env.GITHUB_API_URL })
  }
  const run = toRun(shards, passed)

  const rows = Object.keys(fps).map((t) => {
    const all = shards.filter((s) => s.target === t)
    const todo = run.filter((s) => s.target === t).length
    return '| ' + t + ' | `' + fps[t] + '` | ' + all.filter((s) => passed.has(s.artifact)).length +
      ' of ' + all.length + ' | ' + todo + ' |'
  })
  const summary = [
    '### Lanes: ' + run.length + ' of ' + shards.length + ' shard(s) to run' +
      (force ? ', forced' : sample ? ', the first shard of each target' : ''),
    '',
    '| target | fingerprint | passed on ' + TRUSTED_BRANCH + ' | to run |',
    '| --- | --- | --- | --- |',
    ...rows,
  ].join('\n')

  console.log(summary)
  if (null != process.env.GITHUB_STEP_SUMMARY) {
    Fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, summary + '\n')
  }
  if (null != process.env.GITHUB_OUTPUT) {
    Fs.appendFileSync(process.env.GITHUB_OUTPUT,
      'matrix=' + JSON.stringify(run) + '\ncount=' + run.length + '\n')
  }
}


function unescapeTap(text) {
  return text.replace(/\\([\\#])/g, '$1')
}


// The test points of a TAP stream, with durations and skip reasons.
function readTap(text) {
  const points = []
  const counts = {}
  const lines = text.split('\n')
  for (let i = 0; i < lines.length; i++) {
    const total = /^# (tests|suites|pass|fail|cancelled|skipped|todo|duration_ms) (\S+)$/.exec(lines[i])
    if (null != total) {
      counts[total[1]] = Number(total[2])
      continue
    }
    const m = /^(\s*)(not ok|ok) \d+ - (.*?)(?: # (SKIP|TODO)\b ?(.*))?$/.exec(lines[i])
    if (null == m) continue
    let ms = null
    for (let j = i + 1; j < lines.length && j < i + 4; j++) {
      const d = /^\s*duration_ms: ([\d.]+)/.exec(lines[j])
      if (null != d) { ms = Number(d[1]); break }
    }
    points.push({
      name: unescapeTap(m[3]), ms,
      status: 'not ok' === m[2] ? 'fail' : null != m[4] ? m[4].toLowerCase() : 'pass',
      reason: unescapeTap(m[5] ?? ''),
    })
  }
  return { points, counts }
}


// A shard passes when its run did, every unit it kept reported, and nothing
// skipped for a reason a provisioned runner does not give.
function judge({ status, kept, points }) {
  const reported = new Set(points.map((p) => p.name))
  const missing = kept.filter((u) => !reported.has(u))
  const unexpected = points.filter((p) => 'skip' === p.status &&
    !EXPECTED_SKIPS.some((re) => re.test(p.reason)))
  const ok = 0 === status && 0 < kept.length && 0 === missing.length && 0 === unexpected.length
  return { ok, missing, unexpected }
}


// Flushed before each spawnSync, which blocks the loop an async pipe write needs.
function say(line) {
  return new Promise((resolve) => process.stdout.write(line + '\n', resolve))
}


// One shard's units of a lane file, under the plan that says which are its own:
// how the run ended, what it kept and what it reported.
function runPlan(plan, file, { tmp = Os.tmpdir(), env = process.env, stdio = 'inherit' } = {}) {
  const dir = Fs.mkdtempSync(Path.join(tmp, 'sdkgen-lane-'))
  try {
    const planFile = Path.join(dir, 'plan.json')
    const record = Path.join(dir, 'kept.jsonl')
    const tap = Path.join(dir, 'lanes.tap')
    Fs.writeFileSync(record, '')
    Fs.writeFileSync(planFile, JSON.stringify({ ...plan, record }))
    const done = spawnSync(process.execPath, ['--enable-source-maps', '--test',
      '--test-name-pattern=' + namePattern([plan.target]),
      '--test-reporter=spec', '--test-reporter-destination=stdout',
      '--test-reporter=tap', '--test-reporter-destination=' + tap,
      file], { cwd: TS, stdio, encoding: 'utf8', env: { ...env, SDKGEN_LANE_PLAN: planFile } })
    const kept = Fs.readFileSync(record, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l))
    return { done, kept, ...readTap(Fs.existsSync(tap) ? Fs.readFileSync(tap, 'utf8') : '') }
  }
  finally {
    Fs.rmSync(dir, { recursive: true, force: true })
  }
}


async function run(argv) {
  const [target, part = '1/1', reportPath] = argv
  const config = readConfig()
  const shard = parsePart(part)
  if (!Object.hasOwn(config, target) || null == shard) {
    console.error('usage: node build/lanes.js run <target> [<k>/<n> [<report.json>]], ' +
      'where <target> is one of: ' + Object.keys(config).join(', '))
    process.exitCode = 2
    return
  }

  const { k, n } = shard
  const fp = fingerprints('HEAD', config)[target]
  const artifact = artifactName(target, fp, k, n)
  const bins = assignment(target, n, config)

  await say('lane ' + target + ' ' + part + ': fingerprint ' + fp + ', ' +
    bins[k - 1].units.length + ' weighed unit(s) of about ' + Math.round(bins[k - 1].load / 60) +
    ' min, and the unweighed units its hash takes')
  // GitHub's image has Xdebug on, which triples the time of php's lanes. The nightly keeps it.
  const { done, kept, points, counts } = runPlan({
    target, k, n, known: bins.flatMap((b) => b.units), mine: bins[k - 1].units,
  }, LANES, { env: { XDEBUG_MODE: 'off', ...process.env } })
  const verdict = judge({ status: done.status, kept, points })
  const gone = bins[k - 1].units.filter((u) => !kept.includes(u))

  if (0 === kept.length) {
    console.error('lane ' + target + ' ' + part + ': no unit fell in this shard; ' +
      'lower its shard count in build/lanes.json')
  }
  for (const u of verdict.missing) {
    console.error('lane ' + target + ' ' + part + ': registered but never reported: ' + u)
  }
  for (const p of verdict.unexpected) {
    console.error('lane ' + target + ' ' + part + ': skipped where a provisioned runner runs it: ' +
      p.name + ' (' + p.reason + ')')
  }
  for (const u of gone) {
    console.log('lane ' + target + ' ' + part + ': weighed but not in the lane file: ' + u)
  }
  await say('lane ' + target + ' ' + part + ': ' + (verdict.ok ? 'passed' : 'FAILED') + ', ' +
    kept.length + ' unit(s); ' + (counts.pass ?? 0) + ' passed, ' + (counts.fail ?? 0) +
    ' failed, ' + (counts.skipped ?? 0) + ' skipped of ' + (counts.tests ?? 0) + ' test(s)')

  const byName = new Map(points.map((p) => [p.name, p]))
  if (null != reportPath) {
    Fs.writeFileSync(reportPath, JSON.stringify({
      schema: SCHEMA, target, part, fingerprint: fp, artifact, ok: verdict.ok,
      sha: git(['rev-parse', 'HEAD']).trim(), node: process.version,
      platform: process.platform + '-' + process.arch,
      whole: process.env.SDKGEN_WHOLE_SUITES ?? '', counts,
      units: kept.map((name) => ({ name, ms: byName.get(name)?.ms ?? null,
        status: byName.get(name)?.status ?? 'missing' })),
      skips: points.filter((p) => 'skip' === p.status).map(({ name, reason }) => ({ name, reason })),
    }, null, 2) + '\n')
  }
  if (verdict.ok && null != process.env.GITHUB_OUTPUT) {
    Fs.appendFileSync(process.env.GITHUB_OUTPUT, 'artifact=' + artifact + '\n')
  }
  process.exitCode = verdict.ok ? 0 : 1
}


// Everything in the lane file but the target lanes, as the nightly's rest
// part runs it.
async function rest() {
  const pattern = namePattern(Object.values(PARTS).flat())
  await say('$ node --enable-source-maps --test --test-skip-pattern=' + pattern + ' ' + LANES)
  const done = spawnSync(process.execPath, ['--enable-source-maps', '--test',
    '--test-skip-pattern=' + pattern, LANES], { cwd: TS, stdio: 'inherit' })
  process.exitCode = 0 === done.status ? 0 : 1
}


// Weights from shard reports: a target whose reports cover every shard takes
// theirs alone, and any other keeps the weights they do not mention.
function reweigh(config, reports) {
  const next = structuredClone(config)
  const byTarget = {}
  for (const r of reports) (byTarget[r.target] ??= []).push(r)
  for (const [target, rs] of Object.entries(byTarget)) {
    if (!Object.hasOwn(next, target)) continue
    const n = next[target].shards
    const parts = new Set(rs.map((r) => r.part))
    const whole = Array.from({ length: n }, (_, i) => (i + 1) + '/' + n).every((p) => parts.has(p))
    const weights = whole ? {} : { ...next[target].weights }
    for (const u of rs.flatMap((r) => r.units)) {
      const name = u.name.slice(target.length + 2)
      if (null != u.ms && WEIGHT_FLOOR_MS <= u.ms) weights[name] = Math.round(u.ms / 1000)
      else delete weights[name]
    }
    next[target].weights = Object.fromEntries(Object.keys(weights).sort().map((w) => [w, weights[w]]))
  }
  return next
}


function weights(files) {
  if (0 === files.length) {
    console.error('usage: node build/lanes.js weights <report.json>...')
    process.exitCode = 2
    return
  }
  const reports = files.map((f) => JSON.parse(Fs.readFileSync(f, 'utf8')))
  Fs.writeFileSync(CONFIG_FILE, JSON.stringify(reweigh(readConfig(), reports), null, 2) + '\n')
  console.log('reweighed ' + [...new Set(reports.map((r) => r.target))].sort().join(' ') +
    ' in build/lanes.json from ' + reports.length + ' report(s)')
}


async function main(argv) {
  const [command, ...args] = argv
  if ('fingerprint' === command) {
    console.log(JSON.stringify(fingerprints(), null, 2))
  }
  else if ('plan' === command) {
    await plan(args)
  }
  else if ('run' === command) {
    await run(args)
  }
  else if ('rest' === command) {
    await rest()
  }
  else if ('weights' === command) {
    weights(args)
  }
  else {
    console.error('usage: node build/lanes.js fingerprint | plan [--force | --sample] [--offline] | ' +
      'run <target> [<k>/<n> [<report.json>]] | rest | weights <report.json>...')
    process.exitCode = 2
  }
}


if (require.main === module) {
  main(process.argv.slice(2)).catch((err) => {
    console.error(err.message)
    process.exitCode = 1
  })
}

module.exports = {
  CONFIG_FILE, EXPECTED_SKIPS, HARNESS, OWNED, SCHEMA, SIBLINGS, TRUSTED_BRANCH, VERSIONED,
  artifactName, assignment, fingerprints, fingerprintsOf, judge, ownerOf, parsePart, readConfig,
  readTap, reweigh, runPlan, shardsOf, targetsOf, toRun, trackedFiles, trusted,
}
