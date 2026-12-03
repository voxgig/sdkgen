/* Copyright (c) 2026 Voxgig Ltd, MIT License */

import { test, describe } from 'node:test'
import { deepStrictEqual, match, ok, rejects, strictEqual, throws } from 'node:assert'

import { execFileSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs'
import Fs from 'node:fs'
import { tmpdir } from 'node:os'
import Path from 'node:path'

import { npmCommand } from '../dist/helpers/npm'
import type { NpmHost } from '../dist/helpers/npm'
import {
  npmFetchArgs, npmFetchCommand, npmViewArgs, npmFetch, fetchPackage,
} from '../dist/action/package'

import { recordLog } from './actionharness'


const NODE = 'C:\\Program Files\\nodejs\\node.exe'
const BUNDLED = 'C:\\Program Files\\nodejs\\node_modules\\npm\\bin\\npm-cli.js'
const LAUNCHER = 'C:\\Users\\dev\\AppData\\Roaming\\npm\\node_modules\\npm\\bin\\npm-cli.js'


function windows(env: Record<string, string>, present: string[]): NpmHost {
  return { platform: 'win32', env, execPath: NODE, exists: (p) => present.includes(p) }
}


describe('npm command', () => {

  test('elsewhere npm is spawned by name, with the arguments untouched', () => {
    const host: NpmHost = {
      platform: 'linux', env: {}, execPath: '/usr/bin/node', exists: () => false,
    }
    deepStrictEqual(npmCommand('npm', ['install', 'a@latest'], host),
      { file: 'npm', args: ['install', 'a@latest'] })
    deepStrictEqual(npmCommand('npx', ['--yes', 'npm@latest'], { ...host, platform: 'darwin' }),
      { file: 'npx', args: ['--yes', 'npm@latest'] })
  })


  test('on windows the fetch runs npm-cli.js under node, with no batch file', () => {
    deepStrictEqual(npmFetchCommand('@voxgig/sdkgen', windows({}, [BUNDLED])), {
      file: NODE,
      args: [BUNDLED, ...npmFetchArgs('@voxgig/sdkgen')],
    })
  })


  test('on windows the npm that launched the process is preferred', () => {
    deepStrictEqual(
      npmCommand('npm', ['install'], windows({ npm_execpath: LAUNCHER }, [LAUNCHER, BUNDLED])),
      { file: NODE, args: [LAUNCHER, 'install'] })
    deepStrictEqual(
      npmCommand('npx', ['--yes', 'npm@latest'], windows({ npm_execpath: LAUNCHER }, [LAUNCHER])),
      {
        file: NODE,
        args: ['C:\\Users\\dev\\AppData\\Roaming\\npm\\node_modules\\npm\\bin\\npx-cli.js',
          '--yes', 'npm@latest'],
      })
  })


  test('on windows a launcher that is not npm is passed over', () => {
    for (const other of [
      'C:\\Users\\dev\\AppData\\Roaming\\npm\\node_modules\\yarn\\bin\\yarn.js',
      'C:\\Users\\dev\\AppData\\Local\\pnpm\\pnpm.cjs',
      'C:\\Users\\dev\\AppData\\Roaming\\npm\\node_modules\\npm\\bin\\npx-cli.js',
    ]) {
      deepStrictEqual(
        npmCommand('npm', ['install'], windows({ npm_execpath: other }, [other, BUNDLED])),
        { file: NODE, args: [BUNDLED, 'install'] }, other)
    }
  })


  test('on windows a missing npm-cli.js is an error naming where it looked', () => {
    throws(() => npmCommand('npm', ['install'], windows({ npm_execpath: LAUNCHER }, [])),
      (err: any) => {
        match(err.message, /npm-cli\.js was not found/)
        strictEqual(err.message.includes(LAUNCHER) && err.message.includes(BUNDLED), true)
        return true
      })
  })


  // A real spawn of what is built: a stand-in npm-cli.js reports the argv it
  // was given, so the package spec is seen arriving as one argument.
  test('the package spec reaches npm as one argument, shell characters and all', () => {
    const dir = mkdtempSync(Path.join(tmpdir(), 'sdkgen-npm-'))
    try {
      const cli = Path.join(dir, 'npm-cli.js')
      writeFileSync(cli, 'console.log(JSON.stringify(process.argv.slice(2)))\n')
      const host: NpmHost = {
        platform: 'win32', env: { npm_execpath: cli }, execPath: process.execPath,
        exists: existsSync,
      }
      for (const spec of ['@acme/x', 'x & echo injected', 'x | y > %TEMP%\\z ^ "q"']) {
        const npm = npmFetchCommand(spec, host)
        strictEqual(npm.file, process.execPath)
        const argv = JSON.parse(execFileSync(npm.file, npm.args, { encoding: 'utf8' }))
        deepStrictEqual(argv, npmFetchArgs(spec), spec)
      }
    }
    finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })


  // The command built for THIS machine, run: on a windows runner this is
  // the path that fails with spawn EINVAL when npm.cmd is spawned directly.
  test('the command built for this machine runs npm', () => {
    for (const env of [process.env, { ...process.env, npm_execpath: '' }]) {
      const npm = npmCommand('npm', ['--version'],
        { platform: process.platform, env, execPath: process.execPath, exists: existsSync })
      const version = execFileSync(npm.file, npm.args, { encoding: 'utf8' }).trim()
      match(version, /^\d+\.\d+\.\d+/)
    }
  })
})


// A project as `package update` finds it, and an npm that records each call and
// answers `npm view` with `view`, or fails it when `view` is null.
function npmProject(files: Record<string, any>, view: any) {
  const dir = mkdtempSync(Path.join(tmpdir(), 'sdkgen-npmfetch-'))
  for (const [rel, json] of Object.entries(files)) {
    mkdirSync(Path.dirname(Path.join(dir, rel)), { recursive: true })
    writeFileSync(Path.join(dir, rel), JSON.stringify(json))
  }

  const npm = Path.join(dir, 'npm')
  mkdirSync(npm)
  writeFileSync(Path.join(npm, 'view.json'), JSON.stringify(view))
  writeFileSync(Path.join(npm, 'npm-cli.js'), [
    "const fs = require('fs'), path = require('path')",
    'const args = process.argv.slice(2)',
    "fs.appendFileSync(path.join(__dirname, 'calls.jsonl'), JSON.stringify(args) + '\\n')",
    "const view = JSON.parse(fs.readFileSync(path.join(__dirname, 'view.json'), 'utf8'))",
    "if ('view' === args[0] && null == view) { console.error('npm error code E404'); process.exit(1) }",
    "if ('view' === args[0]) console.log(JSON.stringify(view, null, 2))",
  ].join('\n'))

  const log = recordLog()
  const actx: any = {
    folder: dir, fs: () => Fs, log, opts: {},
    npmHost: {
      platform: 'win32', env: { npm_execpath: Path.join(npm, 'npm-cli.js') },
      execPath: process.execPath, exists: existsSync,
    },
  }
  const calls = (): string[][] => existsSync(Path.join(npm, 'calls.jsonl')) ?
    readFileSync(Path.join(npm, 'calls.jsonl'), 'utf8').trim().split('\n')
      .map((line: string) => JSON.parse(line)) : []

  return { dir, actx, log, calls }
}


// The dependencies of a project scaffolded before the peer floors rose, with
// aontu installed, apidef only in the lockfile, and shape there for another
// package's sake.
const HELD = {
  'package.json': {
    name: 'demo-sdk', devDependencies: {
      '@voxgig/sdkgen': '~4.34.3', aontu: '>=0.75.0', jostraca: '>=0.39.0',
      '@voxgig/apidef': '^8.0.0', '@voxgig/struct': '0.1.4',
    },
  },
  'node_modules/aontu/package.json': { name: 'aontu', version: '0.76.0' },
  'node_modules/jostraca/package.json': { name: 'jostraca', version: '0.43.1' },
  'node_modules/shape/package.json': { name: 'shape', version: '11.4.1' },
  'package-lock.json': {
    lockfileVersion: 3, packages: { 'node_modules/@voxgig/apidef': { version: '8.20.0' } },
  },
}

const RELEASE = {
  version: '4.57.0',
  peerDependencies: {
    aontu: '>=0.76.3', jostraca: '>=0.43.0', shape: '>=12', '@voxgig/apidef': '>=8.25.0',
    '@voxgig/struct': '>=0.2', '@tabnas/parser': '>=0.8.0 <0.11.0 || >=0.11.1',
  },
}

const INSTALL = ['install', '--save-dev', '--save-exact=false', '--save-prefix=~']


describe('package update through npm', () => {

  test('it installs the release it read, raising each peer the project holds below its range', async () => {
    const { dir, actx, log, calls } = npmProject(HELD, RELEASE)
    try {
      await npmFetch('@voxgig/sdkgen', actx)

      deepStrictEqual(calls(), [
        npmViewArgs('@voxgig/sdkgen'),
        [...INSTALL, '@voxgig/sdkgen@4.57.0',
          '@voxgig/apidef@>=8.25.0', '@voxgig/struct@>=0.2', 'aontu@>=0.76.3'],
      ])
      deepStrictEqual(log.lines.filter((l: any) => 'package-update-peer' === l.point)
        .map((l: any) => [l.peer, l.had]),
        [['@voxgig/apidef', '8.20.0'], ['@voxgig/struct', '0.1.4'], ['aontu', '0.76.0']])
    }
    finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })


  test('a release that asks for no peers is installed alone, at the version read', async () => {
    const { dir, actx, calls } = npmProject(HELD, '4.57.0')
    try {
      await npmFetch('@voxgig/sdkgen', actx)
      deepStrictEqual(calls()[1], [...INSTALL, '@voxgig/sdkgen@4.57.0'])
    }
    finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })


  test('a failed read stops before the install, and says nothing was overwritten', async () => {
    const { dir, actx, calls } = npmProject(HELD, null)
    try {
      await rejects(() => npmFetch('@voxgig/sdkgen', actx),
        /@voxgig\/sdkgen: fetch failed[\s\S]*nothing has been overwritten[\s\S]*E404/)
      deepStrictEqual(calls(), [npmViewArgs('@voxgig/sdkgen')])
    }
    finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })


  test('a dry run installs nothing, and says what a real run would install', async () => {
    const { dir, actx, log, calls } = npmProject(HELD, RELEASE)
    try {
      actx.opts = { dryrun: true }
      const before = readFileSync(Path.join(dir, 'package.json'), 'utf8')

      await fetchPackage('@voxgig/sdkgen', [{
        kind: 'target', name: 'go', origname: 'go', aliased: false,
        base: 'node_modules/@voxgig/sdkgen/project/.sdk',
      }], actx)

      deepStrictEqual(calls(), [npmViewArgs('@voxgig/sdkgen')])
      strictEqual(readFileSync(Path.join(dir, 'package.json'), 'utf8'), before)
      const said = log.lines.find((l: any) => 'package-update-dryrun-fetch' === l.point)
      ok(said?.note.includes('a real run would run npm ' + [...INSTALL, '@voxgig/sdkgen@4.57.0',
        '@voxgig/apidef@>=8.25.0', '@voxgig/struct@>=0.2', 'aontu@>=0.76.3'].join(' ')), said?.note)

      writeFileSync(Path.join(dir, 'npm', 'view.json'), 'null')
      await fetchPackage('@voxgig/sdkgen', [], actx)
      ok(log.lines.filter((l: any) => 'package-update-dryrun-fetch' === l.point)[1]
        .note.includes('what a real run would install is unknown'), JSON.stringify(log.lines))
    }
    finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })
})
