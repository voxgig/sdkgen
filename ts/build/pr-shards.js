#!/usr/bin/env node
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

// Runs one shard of the pull-request suite: `node build/pr-shards.js <shard>`.
// Every test file runs but those SKIP names; each file in PARTS runs in that
// many processes, which test/testpart.ts divides its tests between. Units are
// dealt round the shards in order, as `node --test --test-shard` deals files.
// test/prshards.test.ts guards the partition and the workflow's matrix.
//
// `node build/pr-shards.js all` is `npm test`: the gates, then every unit of
// every shard, SDKGEN_TEST_JOBS of them at once (one when it is unset), so a
// run fits a small machine and the jobs are raised only where memory allows.

const Fs = require('node:fs')
const Os = require('node:os')
const Path = require('node:path')
const { spawnSync } = require('node:child_process')

const SHARDS = 4
const ALL = 'all'
const JOBS = 'SDKGEN_TEST_JOBS'

const SKIP = {
  'dist-test/generatedcompile.test.js': 'the toolchain lanes run in the nightly',
  'dist-test/textguard.test.js': 'the textguard job runs its whole matrix',
}

const PARTS = {
  'dist-test/generate.test.js': 8,
}

const TS = Path.join(__dirname, '..')
const TESTS = 'dist-test/**/*.test.js'
const GATES = [
  ['../tools/comment-gate.cjs'],
  ['../tools/dep-gate.cjs'],
  ['--test', '../tools/dep-gate.test.cjs'],
  ['--test', '../tools/auth-shapes.test.cjs'],
  ['--test', '../tools/transfer-shapes.test.cjs'],
]


function testFiles() {
  return Fs.globSync(TESTS, { cwd: TS }).map((f) => f.split(Path.sep).join('/')).sort()
}


function units() {
  return testFiles().filter((f) => !Object.hasOwn(SKIP, f)).flatMap((file) =>
    Object.hasOwn(PARTS, file) ?
      Array.from({ length: PARTS[file] }, (_, i) => ({ file, part: (i + 1) + '/' + PARTS[file] })) :
      [{ file }])
}


function shardUnits(shard) {
  return ALL === shard ? units() : units().filter((_, i) => shard - 1 === i % SHARDS)
}


// The number of test files `all` runs at once: a positive integer, else null.
function jobs(env) {
  const text = env[JOBS] || '1'
  return /^[1-9]\d*$/.test(text) ? Number(text) : null
}


// A part runs as a file of its own, so that one `node --test` reports it.
function partFile(dir, unit) {
  return Path.join(dir, Path.basename(unit.file, '.test.js') + '.part' +
    unit.part.replace('/', 'of') + '.test.js')
}


function writeParts(shard, dir) {
  for (const unit of shardUnits(shard).filter((u) => null != u.part)) {
    Fs.writeFileSync(partFile(dir, unit), 'process.env.SDKGEN_TEST_PART = ' +
      JSON.stringify(unit.part) + '\nrequire(' + JSON.stringify(Path.join(TS, unit.file)) + ')\n')
  }
}


function steps(shard, dir, env = process.env) {
  const files = shardUnits(shard).map((u) => null == u.part ? u.file : partFile(dir, u))
  return [
    ...(1 === shard || ALL === shard ? GATES.map((args) => ({ args })) : []),
    { args: ['--enable-source-maps', '--test',
      ...(ALL === shard ? ['--test-concurrency=' + jobs(env)] : []), ...files] },
  ]
}


// Flushed before each spawnSync, which blocks the loop an async pipe write needs.
function say(line) {
  return new Promise((resolve) => process.stdout.write(line + '\n', resolve))
}


async function main(arg, env = process.env) {
  const shard = ALL === arg ? ALL : Number(arg)
  if (!(ALL === shard || (Number.isInteger(shard) && 1 <= shard && shard <= SHARDS))) {
    console.error('usage: node build/pr-shards.js <shard>, where <shard> is 1 to ' + SHARDS +
      ', or ' + ALL)
    process.exitCode = 2
    return
  }
  if (ALL === shard && null == jobs(env)) {
    console.error(JOBS + ' must be a whole number of test files to run at once, 1 or more: ' +
      JSON.stringify(env[JOBS]))
    process.exitCode = 2
    return
  }

  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-pr-shard-'))
  let failed = 0
  try {
    writeParts(shard, dir)
    for (const step of steps(shard, dir)) {
      await say('$ node ' + step.args.map((a) => a.startsWith(dir) ? Path.basename(a) : a).join(' '))
      const done = spawnSync(process.execPath, step.args, { cwd: TS, stdio: 'inherit' })
      if (0 !== done.status) {
        failed++
      }
    }
  }
  finally {
    Fs.rmSync(dir, { recursive: true, force: true })
  }
  process.exitCode = 0 === failed ? 0 : 1
}


if (require.main === module) {
  main(process.argv[2])
}

module.exports = {
  SHARDS, ALL, JOBS, SKIP, PARTS, TESTS, GATES, testFiles, units, shardUnits, jobs, steps, main,
}
