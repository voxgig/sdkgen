#!/usr/bin/env node
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

// Runs parts of the nightly suite, one after another:
// `node build/nightly-parts.js <part>...`. A target's lanes run in the part
// that lists it; REST skips their union and runs everything else.
// test/nightlyparts.test.ts guards the partition and the workflow's matrices.

const Fs = require('node:fs')
const Path = require('node:path')
const { spawnSync } = require('node:child_process')

const PARTS = {
  cpp: ['cpp'],
  'c-ocaml-swift': ['c', 'ocaml', 'swift'],
  kotlin: ['kotlin'],
  'jvm-dotnet-beam': ['clojure', 'csharp', 'elixir', 'java', 'scala'],
  'go-rust-zig-scripting': [
    'go', 'go-cli', 'go-mcp', 'js', 'lua', 'perl', 'php', 'py', 'py-data', 'rb', 'rust', 'ts', 'zig',
  ],
}

const REST = 'rest'

const TS = Path.join(__dirname, '..')
const TESTS = 'dist-test/**/*.test.js'
const LANES = 'dist-test/generatedcompile.test.js'

const FLAGS = ['--enable-source-maps', '--test',
  '--test-reporter=spec', '--test-reporter-destination=stdout',
  '--test-reporter=./build/failed-now.js', '--test-reporter-destination=stderr']


function namePattern(targets) {
  return '^(' + targets.map((t) => t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|') + '): '
}


function testFiles() {
  return Fs.globSync(TESTS, { cwd: TS }).map((f) => f.split(Path.sep).join('/')).sort()
}


function steps(part) {
  if (REST === part) {
    return [
      { args: ['../tools/comment-gate.cjs'] },
      { args: ['../tools/dep-gate.cjs'] },
      { args: ['--test', '../tools/dep-gate.test.cjs'] },
      { args: ['--test', '../tools/auth-shapes.test.cjs'] },
      { args: ['--test', '../tools/transfer-shapes.test.cjs'] },
      {
        args: [...FLAGS, ...testFiles().filter((f) => LANES !== f)],
        show: FLAGS.join(' ') + ' <' + TESTS + ' but ' + LANES + '>',
      },
      {
        args: [...FLAGS, '--test-skip-pattern=' + namePattern(Object.values(PARTS).flat()), LANES],
      },
    ]
  }
  if (!Object.hasOwn(PARTS, part)) {
    return null
  }
  return [{
    args: [...FLAGS, '--test-name-pattern=' + namePattern(PARTS[part]), LANES],
  }]
}


// Flushed before each spawnSync, which blocks the loop an async pipe write needs.
function say(line) {
  return new Promise((resolve) => process.stdout.write(line + '\n', resolve))
}


function shell(args) {
  return args.map((a) => /^[\w@%+=:,./-]+$/.test(a) ? a : "'" + a.replace(/'/g, "'\\''") + "'").join(' ')
}


// Each named part with its steps, in the order given; null unless every name
// is a part and none is named twice.
function plan(parts) {
  const known = [...Object.keys(PARTS), REST]
  if (0 === parts.length || parts.some((p) => !known.includes(p)) ||
    new Set(parts).size !== parts.length) {
    return null
  }
  return parts.map((part) => ({ part, steps: steps(part) }))
}


async function main(parts) {
  const runs = plan(parts)
  if (null == runs) {
    console.error('usage: node build/nightly-parts.js <part>..., each <part> once, one of: ' +
      [...Object.keys(PARTS), REST].join(', '))
    process.exitCode = 2
    return
  }

  let failed = 0
  for (const run of runs) {
    await say('nightly part ' + run.part + ': ' +
      (REST === run.part ? 'everything no other part runs' : PARTS[run.part].join(' ')))

    for (const step of run.steps) {
      await say('$ node ' + (step.show ?? shell(step.args)))
      const done = spawnSync(process.execPath, step.args, { cwd: TS, stdio: 'inherit' })
      if (0 !== done.status) {
        failed++
      }
    }
  }
  process.exitCode = 0 === failed ? 0 : 1
}


if (require.main === module) {
  main(process.argv.slice(2))
}

module.exports = { PARTS, REST, TESTS, LANES, namePattern, testFiles, steps, plan }
