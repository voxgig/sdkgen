#!/usr/bin/env node
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

// Runs one part of the nightly suite: `node build/nightly-parts.js <part>`.
// A target's lanes run in the part that lists it; REST skips their union and
// runs everything else. test/nightlyparts.test.ts guards the partition and
// the workflow's matrix.

const Fs = require('node:fs')
const Path = require('node:path')
const { spawnSync } = require('node:child_process')

const PARTS = {
  cpp: ['cpp'],
  'c-ocaml-swift': ['c', 'ocaml', 'swift'],
  'jvm-dotnet-beam': ['clojure', 'csharp', 'elixir', 'java', 'kotlin', 'scala'],
  'go-rust-zig-scripting': [
    'go', 'go-cli', 'go-mcp', 'js', 'lua', 'perl', 'php', 'py', 'py-data', 'rb', 'rust', 'ts', 'zig',
  ],
}

const REST = 'rest'

const TS = Path.join(__dirname, '..')
const TESTS = 'dist-test/**/*.test.js'
const LANES = 'dist-test/generatedcompile.test.js'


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
      {
        args: ['--enable-source-maps', '--test', ...testFiles().filter((f) => LANES !== f)],
        show: '--enable-source-maps --test <' + TESTS + ' but ' + LANES + '>',
      },
      {
        args: ['--enable-source-maps', '--test',
          '--test-skip-pattern=' + namePattern(Object.values(PARTS).flat()), LANES],
      },
    ]
  }
  if (!Object.hasOwn(PARTS, part)) {
    return null
  }
  return [{
    args: ['--enable-source-maps', '--test', '--test-name-pattern=' + namePattern(PARTS[part]), LANES],
  }]
}


// Flushed before each spawnSync, which blocks the loop an async pipe write needs.
function say(line) {
  return new Promise((resolve) => process.stdout.write(line + '\n', resolve))
}


function shell(args) {
  return args.map((a) => /^[\w@%+=:,./-]+$/.test(a) ? a : "'" + a.replace(/'/g, "'\\''") + "'").join(' ')
}


async function main(part) {
  const run = steps(part)
  if (null == run) {
    console.error('usage: node build/nightly-parts.js <part>, where <part> is one of: ' +
      [...Object.keys(PARTS), REST].join(', '))
    process.exitCode = 2
    return
  }

  await say('nightly part ' + part + ': ' +
    (REST === part ? 'everything no other part runs' : PARTS[part].join(' ')))

  let failed = 0
  for (const step of run) {
    await say('$ node ' + (step.show ?? shell(step.args)))
    const done = spawnSync(process.execPath, step.args, { cwd: TS, stdio: 'inherit' })
    if (0 !== done.status) {
      failed++
    }
  }
  process.exitCode = 0 === failed ? 0 : 1
}


if (require.main === module) {
  main(process.argv[2])
}

module.exports = { PARTS, REST, TESTS, LANES, namePattern, testFiles, steps }
