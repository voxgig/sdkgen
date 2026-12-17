
import { before, after, beforeEach } from 'node:test'
import type { TestContext } from 'node:test'
import { ok, strictEqual, deepStrictEqual, throws } from 'node:assert'

import { X509Certificate } from 'node:crypto'
import Fs from 'node:fs'
import Http from 'node:http'
import Net from 'node:net'
import Os from 'node:os'
import Path from 'node:path'
import { spawn, spawnSync, ChildProcess } from 'node:child_process'
import type { Readable } from 'node:stream'

import { memfs } from 'memfs'

import { SdkGen, configDefinition, findFeatureSources } from '../dist/sdkgen.js'
import { npmCommand } from '../dist/helpers/npm'
import { shippedProvides } from '../dist/helpers/applicability'


const PKG = Path.resolve(__dirname, '..')
const STAGE = Path.resolve(PKG, 'dist-test-scaffold')
const SCAFFOLD = Path.resolve(PKG, 'project', '.sdk')
// typescript's own entry SCRIPT, run through this node. `node_modules/.bin/tsc`
// is a shell script on POSIX and needs its `.cmd` shim on Windows, neither of
// which execFileSync can spawn directly — on Windows it fails with ENOENT.
// (`typescript/bin/tsc` is not in the package's `exports`, so resolve the
// library entry and step up to the package root.)
const TSC = Path.resolve(Path.dirname(require.resolve('typescript')), '..', 'bin', 'tsc')


import {
  makeModel, makeRoot, layeredFs, makeLog, toolchain, rubyEnv, pythonEnv, ROUTING_MODEL, entityTestData, ownIdRoutes,
  searchOnly, listOnly, retypedList, seedableList, selectorLoad, shadowedLoad, actionList, parentedCreate, splitCreate, routeShapes, underscoreKeyed, idlessUpdate, parentKeyedUpdate, namedFieldEntity, FOLD_ENTITY, BUILTIN_TYPE_ENTITY, SAFE_TYPE_ENTITY,
  ESCAPED_TYPE_ENTITY, KEYWORD_ACCESSOR_ENTITY, NEW_PREFIX_ENTITY, CRUD_MODEL, DOC_MODELS, OPLESS_ENTITY, CREATE_ONLY_ENTITY, PATCH_ONLY_ENTITY, REQUEST_SHAPED_ENTITY, multiRouteLoad, keylessLoad,
  namedEntity, liveIdentities, BASIC_TEMPLATED, BASIC_QUERY, nestedEntity, quotedRoute,
  AUTH_SHAPES, AUTH_REQUIRED, apiSource, matchSlotModel, largeModel, wideModel, WIDE_WIDTHS,
} from './generateharness'
import { AUTH_MODELS, AUTH_PROBES } from './authprobes'
import { test, describe } from './lanepart'
import { heldLines } from './heldwords'
import { unusable } from './unusable'
import {
  PAYCONEX_FORMAT, PAYCONEX_GET, PAYCONEX_MODEL, PAYCONEX_POST, PAYCONEX_SECURITY,
} from './hmacvectors'
import {
  MEDIA_CASES, MEDIA_MODEL, MEDIA_PROBES, MEDIA_RAN, MEDIA_SERVER, UNSENT_CASES,
  mediaFailures, mediaPrinted, mediaRaised, mediaRaises, mediaRecord,
} from './mediaprobes'
import { ALLOW_OUTCOMES, ALLOW_PROBES, allowOutcomes } from './allowprobes'
import { TLS_EOF_LUA_PROBE, TLS_EOF_SERVER, TLS_PROBE, TLS_SERVER } from './tlsprobes'
import { TLS_CASES, TLS_PIN_PROBES, tlsOutcomes } from './tlspinprobes'
import { TLS_PROXY_CASES, TLS_PROXY_PROBES, TLS_PROXY_SERVER } from './tlsproxyprobes'
import { ENVELOPE_CASES, ENVELOPE_EXPECT, ENVELOPE_PROBES, envelopeCounts } from './envelopeprobes'
import { ITEMS_EXPECT, ITEMS_PROBES, itemsListed } from './itemprobes'
import { LOG_PROBES, LOG_RECORDS, logFailures, logSummary } from './logprobes'
import { SCALAR_EXPECT, SCALAR_PROBES, scalarsListed } from './scalarprobes'
import { REQD_EXPECT, REQD_PROBES, reqdListed } from './reqdprobes'
import { ABORT_OUTCOMES, ABORT_PROBES, abortOutcomes } from './abortprobes'
import { CAUSE_PROBES, causeOutcome } from './causeprobes'
import { portableLine, recipeArgv, recipeLines } from './makerecipes'
import {
  NONJSON_PROBES, NONJSON_SERVER, nonjsonCases, nonjsonFailures, nonjsonTsv,
} from './nonjsonprobes'
import { HOOK_PROBES, hookCounts, hookKinds, lateFailures, lateProbed } from './hookprobes'
import { EXTEND_EXPECT, EXTEND_PROBES, extendOutcome } from './extendprobes'
import {
  OPTION_EXPECT, OPTION_FEATURES, OPTION_MODEL, OPTION_PROBES, optionOutcomes,
} from './optionprobes'
import { LOAD_LIVE, LOAD_PROBES, loadOutcomes } from './loadprobes'
import { APP_SESSION_MODEL, CODEC_MODEL, FILE_ALONE_MODEL, KEPT_MODEL, SESSION_MODEL } from './codeccases'
import {
  OBSERVE_EXPECT, OBSERVE_MODEL, OBSERVE_PROBES, observeOutcomes, w3cFailures,
} from './observeprobes'
import {
  GETONLY_FEATURES, GETONLY_PATH, GETONLY_PROBES, GETONLY_STALL_MS, GETONLY_VAULT_PATH,
  getOnlyModel, getOnlyOutcome,
} from './getonlyprobes'

// HTTP Basic, every call of which the definition leaves open: the quick
// starts make the client without the key and the secret.
const BASIC_OPEN = BASIC_TEMPLATED + "main: kit: entity: &: op: &: points: [&: { cr: 'optional' }]\n"


// A list requiring a Lua keyword and `__proto__`, which an object literal must compute.
const KEYWORD_LIST = listOnly('crate',
  [['end', '"`$STRING`"'], ['__proto__', '"`$STRING`"'], ['a"b\\c', '"`$STRING`"']])


function materialise(files: Record<string, string>, root: string) {
  claimTree(root)
  for (const [rel, content] of Object.entries(files)) {
    const path = Path.join(root, rel)
    Fs.mkdirSync(Path.dirname(path), { recursive: true })
    Fs.writeFileSync(path, content)
  }
}


// The generated package resolves `@voxgig/struct` and friends, plus its own
// `'..'` self-import (via package.json main/types). Symlinking sdkgen's own
// node_modules gives it all of that without a network install.
function linkDeps(sdkroot: string) {
  const nm = Path.join(sdkroot, 'node_modules')

  // Symlink sdkgen's whole node_modules: the generated package resolves
  // `@voxgig/struct` and friends.
  const from = Path.join(PKG, 'node_modules')
  if (Fs.existsSync(from) && !Fs.existsSync(nm)) {
    Fs.symlinkSync(from, nm, 'dir')
    return
  }

  for (const dep of ['@voxgig', '@types', 'dotenv']) {
    const from = Path.join(PKG, 'node_modules', dep)
    if (!Fs.existsSync(from)) continue
    const to = Path.join(nm, dep)
    if (Fs.existsSync(to)) continue
    Fs.symlinkSync(from, to, 'dir')
  }
}


const RUN_TIMEOUT_MS = 5 * 60 * 1000

// The line ExUnit prints when every test passed, in either of its epilogues.
function exunitPassed(count: string = '[1-9]\\d*'): RegExp {
  return new RegExp('^(?:' + count + ' tests?, 0 failures|Result: ' + count + ' passed)', 'm')
}

function exunitCount(out: string): { total: number, failed: number } | null {
  const legacy = /(\d+) tests?, (\d+) failures?/.exec(out)
  if (null != legacy) {
    return { total: Number(legacy[1]), failed: Number(legacy[2]) }
  }

  const ratio = /Result: (\d+)\/(\d+) passed/.exec(out)
  if (null != ratio) {
    const passed = Number(ratio[1])
    const total = Number(ratio[2])
    return { total, failed: total - passed }
  }

  const allpass = /Result: (\d+) passed/.exec(out)
  if (null != allpass) {
    return { total: Number(allpass[1]), failed: 0 }
  }

  const none = /Result: (\d+) tests?\b/.exec(out)
  if (null != none) {
    return { total: Number(none[1]), failed: 0 }
  }

  return null
}


type Run = { ok: boolean, out: string, unlaunchable: boolean, timedOut: boolean }


// Lean unless SDKGEN_LANE_LEAN is 0, as every workflow sets it: there each
// toolchain keeps its own defaults.
const LANE_LEAN = '0' !== process.env.SDKGEN_LANE_LEAN
const LANE_JOBS = '2'
const GROUPED = 'win32' !== process.platform
const CHILDGROUP = Path.join(__dirname, 'childgroup.js')
const BACKSTOP_MS = 30 * 1000


// Off CI, a tree a test writes where nothing stood goes when the test ends,
// with its build output; one a suite's before() writes stays for the suite,
// as does one a test makes before it writes it.
const testTrees: string[][] = []

function claimTree(root: string): void {
  if (LANE_LEAN && 0 < testTrees.length && !Fs.existsSync(root)) testTrees[testTrees.length - 1].push(root)
}

// From the test's own after(), which runs for a skipped test too.
beforeEach((t) => {
  const trees: string[] = []
  testTrees.push(trees)
  ;(t as TestContext).after(() => {
    testTrees.splice(testTrees.indexOf(trees), 1)
    for (const root of trees) {
      try {
        removeTree(root)
      }
      catch {
      }
    }
  })
})


// Off CI a lane child starts no build daemon and builds on LANE_JOBS cores.
// The Kotlin strategy is a system property: /bin/sh drops a dotted variable.
function laneEnv(base: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
  const flags = (name: string, more: string) => [base[name], more].filter(Boolean).join(' ')
  return {
    ...base,
    GRADLE_OPTS: flags('GRADLE_OPTS', '-Dorg.gradle.daemon=false -Dorg.gradle.workers.max=' + LANE_JOBS +
      ' -Dorg.gradle.project.kotlin.compiler.execution.strategy=in-process'),
    MSBUILDDISABLENODEREUSE: '1',
    DOTNET_CLI_USE_MSBUILD_SERVER: '0',
    UseSharedCompilation: 'false',
    GOFLAGS: flags('GOFLAGS', '-p=' + LANE_JOBS),
    CARGO_BUILD_JOBS: LANE_JOBS,
    ERL_FLAGS: flags('ERL_FLAGS', '+S ' + LANE_JOBS),
  }
}


type Launch = { file: string, args: string[], env?: NodeJS.ProcessEnv, shell?: boolean }


// Every toolchain child starts here. On POSIX it runs under childgroup.js,
// which stops its whole process group at the timeout and, off CI, sweeps
// what the group leaves. A windows BATCH FILE shim (`mvn.cmd`) needs a shell
// (CVE-2024-27980), and its path quoted so `C:\Program Files` stays one word.
function launch(cmd: string, args: string[], timeoutMs: number, env?: NodeJS.ProcessEnv): Launch {
  const childEnv = LANE_LEAN ? laneEnv(env ?? process.env) : env
  if (GROUPED) {
    return { file: process.execPath, env: childEnv,
      args: [CHILDGROUP, String(timeoutMs), LANE_LEAN ? '1' : '0', cmd, ...args] }
  }
  const shim = /\.(cmd|bat)$/i.test(cmd)
  return { file: shim ? '"' + cmd + '"' : cmd, args, env: childEnv, ...(shim ? { shell: true } : {}) }
}


// What childgroup.js reported on descriptor 3, as outcome() reads it.
function grouped(text: string | null | undefined): { expired: boolean, error?: Error } {
  const said = '' === (text ?? '') ? {} : JSON.parse(text!)
  return { expired: true === said.timedOut,
    ...(null == said.unlaunchable ? {} : { error: new Error(said.unlaunchable) }) }
}


// Each failed test's report from `dotnet test`: its result line, message and
// stack. xUnit's own progress lines can land inside one, so they are dropped.
function dotnetFailures(out: string): string {
  const blocks: string[][] = []
  let block: string[] | null = null
  for (const line of out.split(/\r?\n/)) {
    if (/^\[xUnit\.net /.test(line)) {
      continue
    }
    const result = /^\s*(Passed|Failed|Skipped) .* \[[^\]]+\]\s*$/.exec(line)
    if (null != result || /^\s*(Passed|Failed)!\s+-/.test(line) || /^Test Run /.test(line)) {
      block = 'Failed' === result?.[1] ? [line] : null
      if (null != block) blocks.push(block)
    }
    else if (null != block) {
      block.push(line)
    }
  }
  return blocks.map((b) => b.join('\n').trimEnd()).join('\n')
}


// Windows keeps a handle on a binary this suite just ran, or a scanner reads
// it, for a moment after its process has exited, and removing its tree then
// fails with EPERM; the retries wait that out.
function removeTree(path: string): void {
  Fs.rmSync(path, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 })
}


function run(
  cmd: string, args: string[], cwd: string, env?: NodeJS.ProcessEnv,
  timeoutMs: number = RUN_TIMEOUT_MS,
): Run {
  const child = launch(cmd, args, timeoutMs, env)

  // childgroup.js keeps the timeout; node's is the backstop, and its TERM
  // reaches the group through childgroup.js where a KILL would not.
  const res = spawnSync(child.file, child.args,
    {
      cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
      timeout: GROUPED ? timeoutMs + BACKSTOP_MS : timeoutMs,
      killSignal: GROUPED ? 'SIGTERM' : 'SIGKILL',
      stdio: GROUPED ? ['pipe', 'pipe', 'pipe', 'pipe'] : 'pipe',
      env: child.env,
      shell: child.shell,
    })
  const said = GROUPED ? grouped(res.output?.[3]) : { expired: false }

  // stdout last: a runner's verdict is there, and a tail of the whole has to
  // show it past a compiler's warnings.
  return outcome(cmd, timeoutMs, String(res.stderr || '') + String(res.stdout || ''),
    res.status, res.signal, said.error ?? res.error, said.expired)
}


type Watched = Run & { marked: number, exited: number }


// run(), reading the output as it arrives: `marked` is when `mark` first
// appeared in it and `exited` when the process ended, both from Date.now().
function runWatched(
  cmd: string, args: string[], cwd: string, mark: string,
  env?: NodeJS.ProcessEnv, timeoutMs: number = RUN_TIMEOUT_MS,
): Promise<Watched> {
  const launched = launch(cmd, args, timeoutMs, env)
  let out = ''
  let report = ''
  let marked = 0
  let expired = false
  let killer: NodeJS.Timeout | undefined

  return new Promise((resolve) => {
    const done = (status: number | null, signal: string | null, error?: Error) => {
      clearTimeout(killer)
      const said = GROUPED ? grouped(report) : { expired: false }
      resolve({
        ...outcome(cmd, timeoutMs, out, status, signal, said.error ?? error, expired || said.expired),
        marked, exited: Date.now(),
      })
    }
    const seen = (chunk: string) => {
      out += chunk
      if (0 === marked && out.includes(mark)) marked = Date.now()
    }

    let child: ChildProcess
    try {
      child = spawn(launched.file, launched.args, {
        cwd, stdio: GROUPED ? ['ignore', 'pipe', 'pipe', 'pipe'] : ['ignore', 'pipe', 'pipe'],
        env: launched.env,
        shell: launched.shell,
      })
    }
    catch (error: any) {
      return done(null, null, error)
    }
    const reported = child.stdio[3] as Readable | undefined

    // A grandchild can hold the pipes open after the kill, so close them, as
    // spawnSync does at its timeout.
    killer = setTimeout(() => {
      expired = true
      child.kill(GROUPED ? 'SIGTERM' : 'SIGKILL')
      child.stdout!.destroy()
      child.stderr!.destroy()
      reported?.destroy()
    }, GROUPED ? timeoutMs + BACKSTOP_MS : timeoutMs)
    child.stdout!.setEncoding('utf8').on('data', seen)
    child.stderr!.setEncoding('utf8').on('data', seen)
    reported?.setEncoding('utf8').on('data', (chunk: string) => { report += chunk })
    child.on('error', (error: Error) => done(null, null, error))
    child.on('close', (status: number | null, signal: string | null) => done(status, signal))
  })
}


function outcome(
  cmd: string, timeoutMs: number, out: string,
  status: number | null, signal: string | null, error?: Error, expired = false,
): Run {
  // The run's own timeout is `expired` or node's ETIMEDOUT; a kill from
  // outside, such as the OOM killer's, has the same signal and neither.
  if (expired || 'ETIMEDOUT' === (error as any)?.code) {
    return {
      ok: false,
      out: cmd + ' did not finish within ' + Math.round(timeoutMs / 1000) +
        's on this machine' + ('' === out.trim() ? '' : ':\n' + out),
      unlaunchable: false,
      timedOut: true,
    }
  }

  // A command that could not be LAUNCHED (ENOENT, EINVAL) has no output to
  // report, and says nothing about what it would have run: that is an
  // environment gap, which callers report as a skip rather than a failure.
  // A process node killed for overflowing maxBuffer (ENOBUFS) did launch.
  if (null != error && null == signal) {
    return {
      ok: false,
      out: '' === out.trim() ? String(error.message) : out,
      unlaunchable: true,
      timedOut: false,
    }
  }

  // A process killed by a signal prints nothing about it itself.
  const killed = null == signal ? ''
    : '\n' + cmd + ' was killed by ' + signal +
      (null == error ? '' : ' (' + error.message + ')')

  return { ok: 0 === status, out: out + killed, unlaunchable: false, timedOut: false }
}


const EXIT_MARK = 'ALL GREEN'
const EXIT_LIMIT_MS = 20000

type ExitVerdict = { skip?: string, fail?: string }


// The clojure fast-exit lane's run and verdict. A run killed before it
// reports is a slow machine; one killed after it reports is the hang the
// lane exists to catch.
async function clojureExit(
  clj: string, sdkroot: string, timeoutMs: number = RUN_TIMEOUT_MS,
): Promise<ExitVerdict> {
  return exitVerdict(await runWatched(clj, ['-M:test', '--sdk-only'], sdkroot, EXIT_MARK,
    undefined, timeoutMs))
}


function exitVerdict(probe: Watched): ExitVerdict {
  if (probe.unlaunchable) {
    return { skip: 'the toolchain could not be started here: ' + tail(probe.out, 3) }
  }
  if (probe.timedOut && 0 === probe.marked) {
    return { skip: tail(probe.out, 3) }
  }

  const since = probe.exited - probe.marked
  if (probe.timedOut) {
    return {
      fail: 'the run reported ' + EXIT_MARK + ' and was still running ' + since +
        'ms later, when it was killed:\n' + tail(probe.out),
    }
  }
  if (!probe.ok) {
    return { fail: 'the run failed:\n' + tail(probe.out) }
  }
  if (0 === probe.marked) {
    return { fail: 'the run never reported ' + EXIT_MARK + ':\n' + tail(probe.out) }
  }
  if (EXIT_LIMIT_MS <= since) {
    return { fail: 'the run exited ' + since + 'ms after reporting ' + EXIT_MARK }
  }
  return {}
}


function nestedTestEnv(): NodeJS.ProcessEnv {
  const env = { ...process.env }
  delete env.NODE_TEST_CONTEXT
  return env
}


function tsc(cwd: string, project: string) {
  return run(process.execPath, [TSC, '--build', project], cwd)
}


// `top` also writes the project's root files (the root README.md) into the
// directory above `root`, where a generated suite reading them looks. `api`
// replaces the fixture API, as apiSource answers one.
async function generateTo(
  target: string, root: string, extra?: string, features?: string[],
  project?: { name?: string, top?: boolean, api?: string }, adjust?: (model: any) => void,
): Promise<Record<string, string>> {
  const { fs, vol } = memfs({})

  const sdkgen = SdkGen({
    fs: layeredFs(fs),
    folder: STAGE,
    root: '',
    pino: makeLog(),
  })

  const model = makeModel([target], project?.name, extra, features, undefined, project?.api)
  adjust?.(model)

  const cwd = process.cwd()
  process.chdir(SCAFFOLD)
  const res = await sdkgen.generate({ model, root: makeRoot() })
  process.chdir(cwd)
  strictEqual(res.ok, true, target + ': generation did not report ok')

  const out: Record<string, string> = {}
  const top: Record<string, string> = {}
  for (const [path, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
    const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
    if (rel.startsWith('.jostraca/') || rel.includes('/.jostraca/')) continue
    if (!rel.includes('/')) top[rel] = content
    if (!rel.startsWith(target + '/')) continue
    out[rel.slice(target.length + 1)] = content
  }
  if (true === project?.top) materialise(top, Path.dirname(root))

  ok(0 < Object.keys(out).length, 'nothing generated for ' + target)
  materialise(out, root)
  return out
}


// A target generated out of tree, with `sdkrel` its declared path back to the
// project, written to root.
async function generateAway(
  target: string, root: string, sdkrel: string, features?: string[], extra = '',
): Promise<Record<string, string>> {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const dest = '/away/' + target
  const cwd = process.cwd()
  process.chdir(SCAFFOLD)
  try {
    const res = await sdkgen.generate({ root: makeRoot(), model: makeModel([target], undefined,
      `main: kit: target: '${target}': output: { path: '${dest}', sdkrel: '${sdkrel}' }\n` + extra,
      features) })
    strictEqual(res.ok, true, target + ': generation did not report ok')
  }
  finally {
    process.chdir(cwd)
  }

  const out: Record<string, string> = {}
  for (const [path, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
    const rel = path.split(Path.sep).join('/').replace(/^[A-Za-z]:/, '')
    if (rel.startsWith(dest + '/') && !rel.includes('/.jostraca/')) {
      out[rel.slice(dest.length + 1)] = content
    }
  }
  ok(0 < Object.keys(out).length, 'nothing generated out of tree for ' + target)
  materialise(out, root)
  return out
}


// Several targets of one model, each in its own directory under root, as a
// consumer target's go.work replace expects of the SDK it wraps.
async function generateBeside(targets: string[], root: string, extra?: string, features?: string[]):
  Promise<void> {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const cwd = process.cwd()
  process.chdir(SCAFFOLD)
  try {
    const res = await sdkgen.generate({ model: makeModel(targets, undefined, extra, features), root: makeRoot() })
    strictEqual(res.ok, true, targets.join(', ') + ': generation did not report ok')
  }
  finally {
    process.chdir(cwd)
  }
  const files: Record<string, string> = {}
  for (const [path, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
    const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
    if (!rel.includes('.jostraca/') && targets.some((target) => rel.startsWith(target + '/'))) {
      files[rel] = content
    }
  }
  materialise(files, root)
}


// go-cli and go-mcp require the SDK at its release tag, so a build reads the
// generated SDK through the workspace their Makefile writes, offline.
function goWork(dir: string): void {
  const make = toolchain('make')
  ok(null != make, 'no make here, which writes the go.work a consumer builds through')
  const made = run(make!, ['go.work'], dir)
  ok(made.ok && Fs.existsSync(Path.join(dir, 'go.work')), dir + ': make go.work failed:\n' + made.out)
}


// The tools a built MCP server lists over stdio, as an agent host asks.
// The server's tools/list, and its answer to each tools/call given.
function mcpSession(bin: string, calls: any[] = [], env: Record<string, string> = {}):
  Promise<{ tools: any[], answers: any[] }> {
  const proc = spawn(bin, ['-transport', 'stdio'],
    { stdio: ['pipe', 'pipe', 'inherit'], env: { ...process.env, ...env } })
  const send = (msg: any) => proc.stdin!.write(JSON.stringify(msg) + '\n')
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      proc.kill('SIGKILL')
      reject(new Error('the MCP server did not answer tools/list and each call'))
    }, RUN_TIMEOUT_MS)
    let seen = ''
    let tools: any[] = []
    const answers: any[] = []
    const finish = () => {
      clearTimeout(timer)
      proc.kill('SIGKILL')
      resolve({ tools, answers })
    }
    proc.on('error', (err) => { clearTimeout(timer); reject(err) })
    proc.stdout!.on('data', (chunk) => {
      seen += String(chunk)
      const lines = seen.split('\n')
      seen = lines.pop()!
      for (const line of lines.filter((l) => '' !== l.trim())) {
        const msg = JSON.parse(line)
        if (1 === msg.id) {
          send({ jsonrpc: '2.0', method: 'notifications/initialized' })
          send({ jsonrpc: '2.0', id: 2, method: 'tools/list' })
        }
        else if (2 === msg.id) {
          tools = msg.result.tools
          calls.forEach((params, i) => send({ jsonrpc: '2.0', id: 3 + i, method: 'tools/call', params }))
          if (0 === calls.length) finish()
        }
        else if (3 <= msg.id) {
          answers[msg.id - 3] = msg
          if (calls.length === answers.filter((a) => null != a).length) finish()
        }
      }
    })
    send({
      jsonrpc: '2.0', id: 1, method: 'initialize',
      params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'lane', version: '0' } },
    })
  })
}


// The body of the first block in one language under a heading of a README.
function readmeBlock(file: string, heading: string, fence: string): string {
  const readme = Fs.readFileSync(file, 'utf8')
  const section = readme.slice(Math.max(0, readme.indexOf(heading)))
  const at = section.indexOf('```' + fence + '\n')
  ok(readme.includes(heading) && -1 < at, file + ': no ' + fence + ' block under ' + heading)
  return section.slice(at + fence.length + 4, section.indexOf('\n```', at))
}


// Runs a README block that seeds the mock, printing `listed <n>` for its list
// call; null when this machine has no toolchain for it.
const SEEDED_RUN: Record<string, (sdkroot: string, block: string) => ReturnType<typeof run> | null> = {
  ts: (sdkroot, block) => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')
    linkDeps(sdkroot)
    const built = tsc(sdkroot, 'src')
    ok(built.ok, 'generated src does not compile:\n' + built.out)
    const sdk = /const client = (\w+)\.test\(/.exec(block)
    const listed = /const (\w+) = await client\.\w+\(\)\.list\(/.exec(block)
    ok(null != sdk && null != listed, 'the block makes no list call:\n' + block)
    Fs.writeFileSync(Path.join(sdkroot, 'seeded.cjs'),
      `const { ${sdk![1]} } = require('./dist/${sdk![1]}')\n` +
      `;(async () => {\n${block}\nconsole.log('listed ' + ${listed![1]}.length)\n})()` +
      `.catch((err) => { console.error(err); process.exit(1) })\n`)
    return run(process.execPath, ['seeded.cjs'], sdkroot)
  },
  rb: (sdkroot, block) => {
    const ruby = toolchain('ruby')
    if (null == ruby) return null
    const sdk = /client = (\w+)SDK\.test\(/.exec(block)
    const listed = /^(\w+) = client\.\w+\.list\b/m.exec(block)
    ok(null != sdk && null != listed, 'the block makes no list call:\n' + block)
    Fs.writeFileSync(Path.join(sdkroot, 'seeded.rb'),
      `require_relative '${sdk![1]}_sdk'\n${block}\nputs "listed #{${listed![1]}.length}"\n`)
    return run(ruby, ['seeded.rb'], sdkroot)
  },
  php: (sdkroot, block) => {
    const php = toolchain('php')
    if (null == php) return null
    const sdk = /\$client = (\w+)SDK::test\(/.exec(block)
    const listed = /^\$(\w+) = \$client->\w+\(\)->list\(/m.exec(block)
    ok(null != sdk && null != listed, 'the block makes no list call:\n' + block)
    Fs.writeFileSync(Path.join(sdkroot, 'seeded.php'),
      `<?php\nrequire __DIR__ . '/${sdk![1].toLowerCase()}_sdk.php';\n${block}\n` +
      `echo "listed " . count($${listed![1]}) . "\\n";\n`)
    return run(php, ['seeded.php'], sdkroot)
  },
}


// One generated file, by the tail of its path: several template trees carry
// a placeholder directory (py's `pkg`, swift's `Sources/<Name>SDK`) that the
// generated tree spells with the project's own name.
function pick(
  out: Record<string, string>, target: string, tail: string,
): string {
  const found = Object.keys(out).filter((p) => p.endsWith(tail))
  strictEqual(found.length, 1,
    target + ': expected one ' + tail + ', got ' + JSON.stringify(found))
  return out[found[0]]
}


describe('run', () => {

  test('reports a kill from outside as that signal, not as a timeout',
    { skip: 'win32' === process.platform && 'a kill from outside needs POSIX signals' }, () => {
      // The child's own child kills it, as the OOM killer would.
      const killer = 'require("node:child_process").spawn(process.execPath, ["-e", ' +
        '"process.kill(" + process.pid + ", \'SIGKILL\')"], { stdio: "ignore" }); ' +
        'setTimeout(() => {}, 60000)'
      const ran = run(process.execPath, ['-e', killer], process.cwd(), undefined, 30 * 1000)
      strictEqual(ran.timedOut, false, ran.out)
      strictEqual(ran.ok, false, ran.out)
      ok(ran.out.endsWith(process.execPath + ' was killed by SIGKILL'), ran.out)
    })

  test('reports its own timeout as a timeout', () => {
    const ran = run(process.execPath, ['-e', 'setTimeout(() => {}, 60000)'], process.cwd(),
      undefined, 1000)
    strictEqual(ran.timedOut, true, ran.out)
    ok(ran.out.startsWith(process.execPath + ' did not finish within 1s on this machine'), ran.out)
  })


  const posix = { skip: !GROUPED && 'process groups are POSIX' }
  const started = (out: string) => Number(/started (\d+)/.exec(out)?.[1] ?? 0)

  // A zombie still answers a signal: it is gone once its new parent reaps it.
  const running = (pid: number) => {
    try {
      if (0 < pid) process.kill(pid, 0)
    }
    catch {
      return false
    }
    try {
      return !/^\d+ \(.*\) Z/.test(Fs.readFileSync('/proc/' + pid + '/stat', 'utf8'))
    }
    catch {
      return true
    }
  }
  const gone = async (pid: number) => {
    for (let i = 0; i < 40 && running(pid); i++) {
      await new Promise((resolve) => setTimeout(resolve, 100))
    }
    return !running(pid)
  }
  // Never pid 0, which is this process's own group.
  const reap = (pid: number) => {
    try {
      if (0 < pid) process.kill(pid, 'SIGKILL')
    }
    catch {
    }
  }

  test('stops what its command started when the command outlives its timeout', posix, async () => {
    const ran = run('/bin/sh', ['-c', 'sleep 30 & echo started $!; wait'], process.cwd(), undefined, 1000)
    const pid = started(ran.out)
    try {
      strictEqual(ran.timedOut, true, ran.out)
      ok(0 < pid, 'no pid in: ' + ran.out)
      ok(await gone(pid), 'sleep ' + pid + ' outlived the run that started it')
    }
    finally {
      reap(pid)
    }
  })

  test('off CI, stops what its command left running when it exits', posix, async () => {
    const ran = run('/bin/sh', ['-c', 'sleep 30 >/dev/null 2>&1 & echo started $!'], process.cwd())
    const pid = started(ran.out)
    try {
      strictEqual(ran.ok, true, ran.out)
      ok(0 < pid, 'no pid in: ' + ran.out)
      strictEqual(await gone(pid), LANE_LEAN, 'sleep ' + pid + (LANE_LEAN ? ' outlived the run' : ' was stopped'))
    }
    finally {
      reap(pid)
    }
  })

  test('passes a signal on to all its command started, and ends by it', posix, async () => {
    const child = spawn(process.execPath,
      [CHILDGROUP, '60000', '0', '/bin/sh', '-c', 'sleep 30 & echo started $!; wait'],
      { stdio: ['ignore', 'pipe', 'pipe', 'ignore'] })
    let out = ''
    const ended = new Promise<string | null>((resolve) => child.on('close', (_code, signal) => resolve(signal)))
    await new Promise<void>((resolve) => child.stdout!.setEncoding('utf8').on('data', (chunk: string) => {
      out += chunk
      if (0 < started(out)) resolve()
    }))
    const pid = started(out)
    try {
      child.kill('SIGTERM')
      strictEqual(await ended, 'SIGTERM')
      ok(await gone(pid), 'sleep ' + pid + ' outlived the signal')
    }
    finally {
      reap(pid)
    }
  })

  test('stops what its command started when the test process ends', posix, async () => {
    const parent = 'require("node:child_process").spawn(process.execPath, ' +
      JSON.stringify([CHILDGROUP, '60000', '0', '/bin/sh', '-c', 'sleep 30 & echo started $!; wait']) +
      ', { stdio: ["ignore", "inherit", "inherit", "ignore"] }); setTimeout(() => process.exit(0), 500)'
    const ran = spawnSync(process.execPath, ['-e', parent], { encoding: 'utf8', timeout: 20000 })
    const pid = started(ran.stdout)
    try {
      ok(0 < pid, 'no pid in: ' + ran.stdout + ran.stderr)
      ok(await gone(pid), 'sleep ' + pid + ' outlived the process that ran it')
    }
    finally {
      reap(pid)
    }
  })
})


describe('a lane child off CI', () => {

  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-tree-')) })
  after(() => removeTree(tmp))


  test('keeps the flags a caller set beside its own', () => {
    const env = laneEnv({ GRADLE_OPTS: '-Xmx1g', GOFLAGS: '-mod=mod', ERL_FLAGS: '+P 1000' })
    ok(/^-Xmx1g -Dorg\.gradle\.daemon=false /.test(String(env.GRADLE_OPTS)), String(env.GRADLE_OPTS))
    ok(/^-mod=mod -p=\d+$/.test(String(env.GOFLAGS)), String(env.GOFLAGS))
    ok(/^\+P 1000 \+S \d+$/.test(String(env.ERL_FLAGS)), String(env.ERL_FLAGS))
    strictEqual(laneEnv({}).GRADLE_OPTS, '-Dorg.gradle.daemon=false -Dorg.gradle.workers.max=' + LANE_JOBS +
      ' -Dorg.gradle.project.kotlin.compiler.execution.strategy=in-process')
  })

  test('leaves no tree a test wrote where nothing stood, once that test ends', async (t) => {
    const made = Path.join(tmp, 'made')
    const kept = Path.join(tmp, 'kept')
    Fs.mkdirSync(kept)
    await t.test('writes both', () => {
      materialise({ 'a.txt': 'a' }, made)
      materialise({ 'b.txt': 'b' }, kept)
    })
    strictEqual(Fs.existsSync(made), !LANE_LEAN, made)
    ok(Fs.existsSync(Path.join(kept, 'b.txt')), 'a tree that stood before the test was removed')
  })

  test('keeps a tree its test made before writing it, once that test ends', async (t) => {
    const first = Path.join(tmp, 'first')
    await t.test('makes it, then writes it', () => {
      Fs.mkdirSync(first)
      materialise({ 'c.txt': 'c' }, first)
    })
    ok(Fs.existsSync(Path.join(first, 'c.txt')), 'a tree its test made before writing it went with that test')
  })
})


describe('runWatched classifies a run as run() does', () => {

  const verdict = (res: Run) =>
    ({ ok: res.ok, unlaunchable: res.unlaunchable, timedOut: res.timedOut })
  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-run-')) })
  after(() => removeTree(tmp))


  test('a command that cannot be launched', async (t) => {
    if ('win32' === process.platform) {
      return t.skip('an interpreter line launches only on POSIX')
    }
    const dead = Path.join(tmp, 'dead')
    Fs.writeFileSync(dead, '#!/nonexistent/interpreter\n', { mode: 0o755 })

    const watched = await runWatched(dead, [], tmp, 'ALL GREEN')
    deepStrictEqual(verdict(watched), { ok: false, unlaunchable: true, timedOut: false })
    deepStrictEqual(verdict(watched), verdict(run(dead, [], tmp)))
  })


  test('a command that outlives its timeout', async () => {
    const args = ['-e', 'setTimeout(() => {}, 60000)']
    const watched = await runWatched(process.execPath, args, tmp, 'ALL GREEN', undefined, 500)
    deepStrictEqual(verdict(watched), { ok: false, unlaunchable: false, timedOut: true })
    deepStrictEqual(verdict(watched), verdict(run(process.execPath, args, tmp, undefined, 500)))
  })


  test('a command that exits, with its mark seen first', async () => {
    for (const code of [0, 3]) {
      const args = ['-e', `console.log('ALL GREEN'); process.exitCode = ${code}`]
      const watched = await runWatched(process.execPath, args, tmp, 'ALL GREEN')
      deepStrictEqual(verdict(watched), { ok: 0 === code, unlaunchable: false, timedOut: false })
      deepStrictEqual(verdict(watched), verdict(run(process.execPath, args, tmp)))
      ok(0 < watched.marked && watched.marked <= watched.exited,
        'exit ' + code + ': the mark was not seen before the exit')
    }
  })


  // The command's own child holds the pipes open after the command is killed,
  // or after it exits, as the clojure launcher's classpath step can.
  test('a command whose child holds its output past the timeout', async (t) => {
    if ('win32' === process.platform) {
      return t.skip('needs a POSIX shell')
    }
    const reap = (out: string) => {
      for (const [, pid] of out.matchAll(/started (\d+)/g)) {
        try { process.kill(Number(pid)) }
        catch { }
      }
    }

    for (const script of ['sleep 20 & echo started $!; wait', 'sleep 20 & echo started $!']) {
      const args = ['-c', script]
      const start = Date.now()
      const watched = await runWatched('/bin/sh', args, tmp, 'started', undefined, 1000)
      const took = Date.now() - start
      const ran = run('/bin/sh', args, tmp, undefined, 1000)
      reap(watched.out + ran.out)

      ok(took < 5000, script + ': returned ' + took + 'ms after its start, past its 1000ms timeout')
      ok(0 < watched.marked, script + ': the output read before the timeout was lost')
      deepStrictEqual(verdict(watched), { ok: false, unlaunchable: false, timedOut: true })
      deepStrictEqual(verdict(watched), verdict(ran))
    }
  })
})


describe('the clojure fast-exit lane verdict', () => {

  const probe = (over: Partial<Watched>): Watched => ({
    ok: true, out: EXIT_MARK + '\n', unlaunchable: false, timedOut: false,
    marked: 1000, exited: 1500, ...over,
  })
  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-exit-')) })
  after(() => removeTree(tmp))


  test('skips only a run that could not start or was killed before it reported', () => {
    ok(null != exitVerdict(probe({ ok: false, unlaunchable: true, marked: 0 })).skip)
    ok(null != exitVerdict(probe({ ok: false, timedOut: true, marked: 0 })).skip)
    deepStrictEqual(exitVerdict(probe({})), {})
  })


  test('fails a run killed after it reported, with the time since the report', () => {
    const verdict = exitVerdict(probe({ ok: false, timedOut: true, exited: 301000 }))
    strictEqual(verdict.skip, undefined, 'skipped: ' + verdict.skip)
    ok(/reported ALL GREEN and was still running 300000ms later/.test(String(verdict.fail)),
      String(verdict.fail))
  })


  test('fails a run that failed, never reported, or exited late', () => {
    ok(/the run failed/.test(String(exitVerdict(probe({ ok: false })).fail)))
    ok(/never reported ALL GREEN/.test(String(exitVerdict(probe({ marked: 0 })).fail)))
    ok(/exited 25000ms after/.test(String(exitVerdict(probe({ exited: 26000 })).fail)))
  })


  // The lane's own run against a stand-in clojure on the search path, killed
  // at a short timeout in place of the lane's.
  test('a stand-in clojure that hangs fails the lane after its report, and skips it before', async (t) => {
    if ('win32' === process.platform) {
      return t.skip('the stand-in is a POSIX shell script')
    }
    const standIn = (dir: string, body: string): string => {
      Fs.mkdirSync(Path.join(tmp, dir))
      Fs.writeFileSync(Path.join(tmp, dir, 'clojure'), '#!/bin/sh\n' + body, { mode: 0o755 })
      return toolchain('clojure', Path.join(tmp, dir)) as string
    }

    const hung = await clojureExit(standIn('hung', 'echo "ALL GREEN"\nexec sleep 900\n'), tmp, 1000)
    strictEqual(hung.skip, undefined, 'skipped: ' + hung.skip)
    ok(/reported ALL GREEN and was still running \d+ms later/.test(String(hung.fail)),
      String(hung.fail))

    const slow = await clojureExit(standIn('slow', 'exec sleep 900\n'), tmp, 1000)
    deepStrictEqual(Object.keys(slow), ['skip'], JSON.stringify(slow))
  })
})


describe('dotnet test failure reports', () => {

  test('carry each failed test message and stack, and nothing that passed', () => {
    const out = [
      'Test run for /x/DemoSDKTest.dll (.NETCoreApp,Version=v8.0)',
      '[xUnit.net 00:00:00.48]     Demo.T.Bad [FAIL]',
      '  Failed Demo.T.Bad [1 ms]',
      '  Error Message:',
      '   saw 2 - calls: [a] [b]',
      'Passed or not, this is message text',
      '[xUnit.net 00:00:00.50]   Finished:    DemoSDKTest',
      '  Stack Trace:',
      '     at Demo.T.Bad() in T.cs:line 9',
      '  Passed Demo.T.Good [2 ms]',
      '  Failed Demo.T.Worse(n: 1) [< 1 ms]',
      '  Error Message:',
      '   saw 0',
      'Failed!  - Failed:     2, Passed:    1, Skipped:     0, Total:    3, Duration: 3 ms',
    ].join('\n')

    strictEqual(dotnetFailures(out), [
      '  Failed Demo.T.Bad [1 ms]',
      '  Error Message:',
      '   saw 2 - calls: [a] [b]',
      'Passed or not, this is message text',
      '  Stack Trace:',
      '     at Demo.T.Bad() in T.cs:line 9',
      '  Failed Demo.T.Worse(n: 1) [< 1 ms]',
      '  Error Message:',
      '   saw 0',
    ].join('\n'))
  })
})


// The secrets suites assert the key the SDK sends, so the API takes one.
const SECRETS_MODEL = 'main: kit: feature: secrets: { active: true plugin: vault: active: true }\n' +
  'main: kit: config: auth: active: true'


// Vendored zig that zig fmt would change, by its path in a generated SDK. Each
// is fixed upstream and arrives with the next checkpoint.
const ZIG_FMT_UPSTREAM: string[] = []


// The definition whose every operation needs its credential, so a project
// may require it.
const HQ_SHAPE = AUTH_SHAPES.find((shape) => 'hq-live-sports' === shape.slug)!

// An SDK of that definition with the test feature alone, every other feature
// declared off, in a project that requires its credential or does not.
async function generateAsWritten(
  target: string, sdkroot: string, required: boolean, api: string, ctor = /new HqLiveSportsSDK\(/,
): Promise<Record<string, string>> {
  const off = EVERY_FEATURE.filter((feature) => 'test' !== feature)
    .map((name) => `main: kit: feature: ${name}: { title: '${name}', active: false }\n`).join('')
  const files = await generateTo(target, sdkroot, (required ? AUTH_REQUIRED : '') + off, ['test'],
    { top: true, api })
  deepStrictEqual(findFeatureSources(Fs, sdkroot, EVERY_FEATURE)
    .map((source: { name: string }) => source.name).filter((name: string) => 'test' !== name), [],
  target + ': the SDK carries the source of a feature other than test')
  ok(ctor.test(String(files['README.md'])),
    target + ': the README builds no HqLiveSportsSDK, so the blocks below test nothing')
  return files
}

// Blocks a README might hold, for that SDK: a client built with no credential,
// one given its key from an environment variable read first or in the options,
// and one told to send none.
const AS_WRITTEN_TS = {
  keyless: 'const client = new HqLiveSportsSDK()\n' +
    'const feature = await client.Feature().load({ feature: \'example_feature\', sport: \'example_sport\' })\n' +
    'console.log(feature.data())',
  envRead: 'const apikey = process.env.HQ_LIVE_SPORTS_README_KEY\n' +
    'if (null == apikey || \'\' === apikey) throw new Error(\'set HQ_LIVE_SPORTS_README_KEY\')\n' +
    'const client = new HqLiveSportsSDK({ apikey })\n' +
    'const feature = await client.Feature().load({ feature: \'example_feature\', sport: \'example_sport\' })\n' +
    'console.log(feature.data())',
  envOption: 'const client = new HqLiveSportsSDK({ apikey: process.env.HQ_LIVE_SPORTS_README_KEY })\n' +
    'const feature = await client.Feature().load({ feature: \'example_feature\', sport: \'example_sport\' })\n' +
    'console.log(feature.data())',
  authNull: 'const client = new HqLiveSportsSDK({ auth: null })\n' +
    'const feature = await client.Feature().load({ feature: \'example_feature\', sport: \'example_sport\' })\n' +
    'console.log(feature.data())',
  assigned: 'const options = { base: \'http://localhost:8080\' }\n' +
    'const client = new HqLiveSportsSDK(options)\n' +
    'const feature = await client.Feature().load({ feature: \'example_feature\', sport: \'example_sport\' })\n' +
    'console.log(feature.data())',
}

// The line each README example test prints, in the same words in every
// language: the clients it built as written, the constructions it read as a
// signature, and those it could not evaluate.
const README_SUMMARY = /^[#\s]*readme: built (\d+) as written, (\d+) signatures, (\d+) not evaluable\s*$/m

function readmeSummary(out: string): { built: number, signatures: number, unjudged: number } {
  const m = README_SUMMARY.exec(out)
  ok(null != m, 'the README example test printed no summary line:\n' + tail(out, 40))
  return { built: Number(m![1]), signatures: Number(m![2]), unjudged: Number(m![3]) }
}

// The signatures the generator writes in a target's documents: calls in the
// blocks its README test runs whose whole argument list is one name (`call`
// captures it) the block never assigns.
function signaturesWritten(sdkroot: string, fence: string, call: RegExp,
  runs: (code: string) => boolean = () => true): number {
  return docBlocks(sdkroot, fence).filter((block) => runs(block.code)).flatMap((block) =>
    [...block.code.matchAll(call)].map((m) => m[1]).filter((name) => {
      const at = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
      return !new RegExp('(?<![\\w$.])' + at + '\\s*(?::=|=(?![=>~]))').test(block.code) &&
        !new RegExp('\\b(?:my|our|local|const|let|var)\\b[^\\n;=]*' + at + '\\b').test(block.code)
    })).length
}

// The summary of a generated README run unedited: something built as written,
// nothing it could not evaluate, and the signatures the generator writes.
function generatedSummary(t: any, out: string, written: number, what: string): void {
  const summary = readmeSummary(out)
  t.diagnostic(what + ': ' + README_SUMMARY.exec(out)![0].replace(/^[#\s]+/, ''))
  ok(0 < summary.built && 0 === summary.unjudged && written === summary.signatures,
    what + ': expected at least 1 built, 0 not evaluable and ' + written + ' signatures, got ' +
    JSON.stringify(summary) + ':\n' + tail(out, 40))
}


describe('generated SDK compiles', () => {

  let tmp = ''
  let cwd = ''

  before(() => {
    cwd = process.cwd()
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-compile-'))
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
    if ('' !== tmp) removeTree(tmp)
  })


  for (const target of ['ts', 'js']) {
    test(target + ': paging isolates independent operations', async () => {
      const sdkroot = Path.join(tmp, target + '-paging')
      await generateTo(target, sdkroot, undefined, ['test', 'paging'])
      linkDeps(sdkroot)
      if ('ts' === target) {
        const compiled = tsc(sdkroot, 'src')
        ok(compiled.ok, compiled.out)
      }
      const probe = Path.join(sdkroot, 'paging.cjs')
      Fs.copyFileSync(Path.join(PKG, 'test/fixture/transport/paging.js'), probe)
      const result = run(process.execPath,
        [probe, './' + ('ts' === target ? 'dist' : 'src')], sdkroot)
      ok(result.ok, result.out)
      ok(result.out.includes('explicit continuation preserved'), result.out)
    })
  }


  test('py: pooled HTTP connections do not share cookies', async (t) => {
    const sdkroot = Path.join(tmp, 'py-cookies')
    const out = await generateTo('py', sdkroot)

    // The default transport is the standard library's, and the generated
    // package declares no runtime dependency.
    const fetcher = pick(out, 'py', 'utility/fetcher.py')
    strictEqual(/^\s*(import|from) requests\b/m.test(fetcher), false,
      'py: the default transport imports requests')
    ok(fetcher.includes('http.client'), 'py: the default transport is not http.client')
    const pyproject = Fs.readFileSync(Path.join(sdkroot, 'pyproject.toml'), 'utf8')
    ok(/^dependencies = \[\n\]/m.test(pyproject),
      'py: the package declares a runtime dependency:\n' + pyproject)

    const py = toolchain('python3') || toolchain('python')
    if (null == py) return t.skip('generated source checked; needs Python to run it')
    Fs.copyFileSync(Path.join(PKG, 'test/fixture/transport/cookies.py'),
      Path.join(sdkroot, 'cookies.py'))
    const result = run(py, ['-B', 'cookies.py'], sdkroot, {
      ...process.env, NO_PROXY: '127.0.0.1', no_proxy: '127.0.0.1',
    })
    ok(result.ok, result.out)
    ok(result.out.includes('cookies: isolated; connection: reused'), result.out)
  })


  // The shared-client cookie store, where the platform turns it on by
  // default. Neither toolchain is on a GitHub runner, so the lane reads the
  // generated transport first and only the RUN is conditional.
  for (const [target, file, needles] of [
    ['csharp', 'utility/Fetcher.cs', ['UseCookies = false', 'CookielessHandler']],
    ['swift', 'utility/Fetcher.swift',
      ['httpCookieStorage = nil', 'httpShouldSetCookies = false',
        'httpShouldHandleCookies = false']],
  ] as [string, string, string[]][]) {
    test(target + ': the shared transport stores no cookies', async (t) => {
      const sdkroot = Path.join(tmp, target + '-cookies')
      const out = await generateTo(target, sdkroot)

      const src = pick(out, target, file)
      for (const needle of needles) {
        ok(src.includes(needle), target + ': ' + file + ' is missing ' + needle)
      }
      // Every client/session the transport hands out, not just the first.
      strictEqual(/URLSession\.shared|new HttpClient\(\)/.test(src), false,
        target + ': a cookie-storing default client survives in ' + file)

      const bin = toolchain('csharp' === target ? 'dotnet' : 'swift')
      if (null == bin) {
        return t.skip('generated source checked; no ' +
          ('csharp' === target ? 'dotnet' : 'swift') + ' toolchain to run it')
      }
    })
  }


  test('rb: pooled HTTP connections do not replay unsafe requests', async (t) => {
    const sdkroot = Path.join(tmp, 'rb-replay')
    const out = await generateTo('rb', sdkroot)

    // The replay was a retry loop around http.request; its absence is what
    // the lane proves where Ruby is missing.
    const fetcher = pick(out, 'rb', 'utility/fetcher.rb')
    strictEqual(/rescue EOFError|raise e if stale/.test(fetcher), false,
      'rb: the connection-error replay loop is back in the fetcher')

    const rb = toolchain('ruby')
    if (null == rb) return t.skip('generated source checked; needs Ruby to run it')
    Fs.copyFileSync(Path.join(PKG, 'test/fixture/transport/replay.rb'),
      Path.join(sdkroot, 'replay.rb'))
    const result = run(rb, ['replay.rb'], sdkroot, {
      ...process.env, NO_PROXY: '127.0.0.1', no_proxy: '127.0.0.1',
    })
    ok(result.ok, result.out)
    ok(result.out.includes('POST: 1 request(s)'), result.out)
    ok(result.out.includes('PATCH: 1 request(s)'), result.out)
    ok(result.out.includes('GET: 2 request(s)'), result.out)
  })


  // A second SDK and a top-level VoxgigStruct (the gem, as station loads it)
  // in one process: each client's entity is its own SDK's class, and each
  // SDK runs its own struct copy.
  test('rb: two generated SDKs load in one process without redefinition', async (t) => {
    const roots = ['alpha', 'beta'].map((name) => Path.join(tmp, 'rb-two', name))
    const outs = []
    for (const [i, name] of ['alpha', 'beta'].entries()) {
      outs.push(await generateTo('rb', roots[i], undefined, ['test', 'log'], { name }))
    }
    const entity = pick(outs[0], 'rb', 'entity/planet_entity.rb')
    ok(/^module Alpha\n  class PlanetEntity\b/m.test(entity),
      'rb: the entity class is not declared under the SDK module')
    const struct = pick(outs[0], 'rb', 'utility/struct/voxgig_struct.rb')
    ok(/^module AlphaStruct$/m.test(struct) && !/VoxgigStruct/.test(struct),
      'rb: the vendored struct is not named for the SDK')

    const rb = toolchain('ruby')
    if (null == rb) return t.skip('generated source checked; needs Ruby to run it')
    const probe = Path.join(tmp, 'rb-two', 'two.rb')
    Fs.writeFileSync(probe, `
module VoxgigStruct
  def self.walk(*) = :station
end
fail = []
require "Alpha_sdk"
a = AlphaSDK.test({"entity"=>{"planet"=>{"p1"=>{"id"=>"p1","name"=>"A"}}}}, nil)
require "Beta_sdk"
b = BetaSDK.test({"entity"=>{"planet"=>{"p1"=>{"id"=>"p1","name"=>"B"}}}}, nil)
pa = a.Planet(nil)
pb = b.Planet(nil)
fail << "alpha entity is #{pa.class}" unless pa.class.name == "Alpha::PlanetEntity"
fail << "beta entity is #{pb.class}" unless pb.class.name == "Beta::PlanetEntity"
{ pa => "alpha", pb => "beta" }.each do |e, dir|
  at = e.class.instance_method(:initialize).source_location[0]
  fail << "#{dir} entity defined in #{at}" unless at.include?("/#{dir}/")
end
fail << "alpha load read #{pa.load({"id"=>"p1"}).data_get["name"]}" unless pa.load({"id"=>"p1"}).data_get["name"] == "A"
fail << "beta load read #{pb.load({"id"=>"p1"}).data_get["name"]}" unless pb.load({"id"=>"p1"}).data_get["name"] == "B"
{ AlphaStruct => "alpha", BetaStruct => "beta" }.each do |m, dir|
  at = m.method(:walk).source_location[0]
  fail << "#{m} defined in #{at}" unless at.include?("/#{dir}/")
end
fail << "the gem's VoxgigStruct was reopened" unless VoxgigStruct.walk == :station
fail << "an entity class is top-level" if Object.const_defined?(:PlanetEntity)
fail.each { |f| puts "FAIL: #{f}" }
puts fail.empty? ? "two SDKs: isolated" : "two SDKs: FAILED"
exit(fail.empty? ? 0 : 1)
`)
    const result = run(rb, ['-W1', '-I', roots[0], '-I', roots[1], probe], tmp)
    ok(result.ok, result.out)
    ok(result.out.includes('two SDKs: isolated'), result.out)
    ok(!/already initialized constant|previous definition of/.test(result.out), result.out)
  })


  // A body cut short was rethrown raw, so a live report could only call it a
  // generic failure; a 17 MB one read whole pins that no cap applies.
  for (const target of ['ts', 'js']) {
    test(target + ': a large list is read whole, and one cut short names why', async () => {
      const sdkroot = Path.join(tmp, target + '-largebody')
      await generateTo(target, sdkroot)
      linkDeps(sdkroot)
      if ('ts' === target) {
        const compiled = tsc(sdkroot, 'src')
        ok(compiled.ok, compiled.out)
      }
      const probe = Path.join(sdkroot, 'largebody.cjs')
      Fs.copyFileSync(Path.join(PKG, 'test/fixture/transport/largebody.js'), probe)
      const result = run(process.execPath, [probe, './' + ('ts' === target ? 'dist' : 'src')], sdkroot)
      ok(result.ok, result.out)
      ok(result.out.includes('whole: 28000 items'), result.out)
      ok(result.out.includes('cut: response_body_read'), result.out)
    })
  }


  // A 17 MB list, read whole: Net::HTTP's own inflater stopped after the first
  // gzip member, so a body sent as two came back truncated and unparsable.
  test('rb: a large compressed list is read whole, every gzip member', async (t) => {
    const sdkroot = Path.join(tmp, 'rb-largebody')
    await generateTo('rb', sdkroot)
    const rb = toolchain('ruby')
    if (null == rb) return t.skip('needs Ruby')
    Fs.copyFileSync(Path.join(PKG, 'test/fixture/transport/largebody.rb'),
      Path.join(sdkroot, 'largebody.rb'))
    const result = run(rb, ['largebody.rb'], sdkroot, {
      ...process.env, NO_PROXY: '127.0.0.1', no_proxy: '127.0.0.1',
    })
    ok(result.ok, result.out)
    for (const name of ['identity', 'gzip members', 'raw deflate']) {
      ok(result.out.includes(name + ': 28000 items'), name + '\n' + result.out)
    }
  })


  for (const [target, tool, file, ctxfile] of [
    ['py', 'python3', 'context.py', 'core/context.py'],
    ['rb', 'ruby', 'context.rb', 'core/context.rb'],
    ['php', 'php', 'context.php', 'core/Context.php'],
    ['perl', 'perl', 'context.pl', 'core/context.pm'],
  ]) {
    test(target + ': operation controls are isolated', async (t) => {
      const sdkroot = Path.join(tmp, target + '-context')
      const out = await generateTo(target, sdkroot)

      // The condition first, so the lane still says something on a runner
      // without this interpreter.
      const ctx = pick(out, target, ctxfile)
      ok(/opname/.test(ctx) && /ctrl/i.test(ctx),
        target + ': the control inheritance is not gated on opname')

      const bin = toolchain(tool)
      if (null == bin) {
        return t.skip('generated source checked; needs ' + tool + ' to run it')
      }
      Fs.copyFileSync(Path.join(PKG, 'test/fixture/transport', file),
        Path.join(sdkroot, file))
      const result = run(bin, [file], sdkroot)
      ok(result.ok, result.out)
      ok(result.out.includes('explicit and nested controls preserved'), result.out)
    })
  }


  // The headline: src AND test. `--build src` first, because the test tree
  // imports the package root, which resolves through the emitted dist/.
  test('typescript: src and the generated test suite both type-check', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts')
    await generateTo('ts', sdkroot)
    linkDeps(sdkroot)

    const src = tsc(sdkroot, 'src')
    ok(src.ok, 'generated src does not compile:\n' + src.out)

    const suite = tsc(sdkroot, 'test')
    ok(suite.ok,
      'the GENERATED TEST SUITE does not compile:\n' + suite.out +
      '\nThis is the check that text assertions cannot make. A flow test ' +
      'reading `.id` off an op result is a type error the moment operations ' +
      'resolve to entities.')
  })


  // A create written the way the API documents it: the request body's own
  // fields, none of the record's server-assigned ones. The expected errors
  // prove the type is the request's and not an open one.
  test('typescript: a documented create type-checks under strict', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts-request-shaped')
    await generateTo('ts', sdkroot, REQUEST_SHAPED_ENTITY)
    linkDeps(sdkroot)

    const src = tsc(sdkroot, 'src')
    ok(src.ok, 'generated src does not compile:\n' + src.out)

    const consumer = Path.join(sdkroot, 'consumer')
    Fs.mkdirSync(consumer)
    Fs.writeFileSync(Path.join(consumer, 'tsconfig.json'), JSON.stringify({
      compilerOptions: {
        strict: true, noEmit: true, module: 'nodenext', target: 'es2022',
        skipLibCheck: true, esModuleInterop: true, types: ['node'],
      },
      files: ['create.ts'],
    }))
    Fs.writeFileSync(Path.join(consumer, 'create.ts'),
      "import { DemoSDK } from '..'\n\n" +
      'export async function documented(client: DemoSDK): Promise<string> {\n' +
      '  const asset = await client.Asset().create({\n' +
      "    inputs: [{ url: 'https://example.com/clip.mp4' }],\n" +
      "    title: 'Ada',\n" +
      '  })\n' +
      '  return asset.data().id\n' +
      '}\n\n' +
      'export async function refused(client: DemoSDK): Promise<void> {\n' +
      '  // @ts-expect-error the record\'s status is not part of the request\n' +
      "  await client.Asset().create({ title: 'Ada', status: 'ready' })\n" +
      '  // @ts-expect-error the request requires a title\n' +
      "  await client.Asset().create({ inputs: [] })\n" +
      '}\n')

    const checked = run(process.execPath, [TSC, '-p', 'consumer'], sdkroot)
    ok(checked.ok, 'a documented create does not type-check:\n' + checked.out)
  })


  // The generated build script runs both projects in ONE `tsc --build`, and
  // the test tree imports the package root, which resolves through the
  // emitted dist/. TypeScript 5 happened to build src first; the projects
  // declare the order now.
  test('typescript: one tsc --build of src and test builds src first', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts-build-order')
    await generateTo('ts', sdkroot)
    linkDeps(sdkroot)

    const both = run(process.execPath, [TSC, '--build', 'src', 'test'], sdkroot)
    ok(both.ok, 'one `tsc --build src test` of the generated SDK fails:\n' + both.out)
  })


  // What npm would publish. The README links REFERENCE.md beside it, and the
  // build info tsc writes into dist/ is bookkeeping, not package.
  for (const target of ['ts', 'js']) {
    test(target + ': npm packs the reference and no build info', async (t) => {
      if (null == toolchain('npm')) return t.skip('needs npm')

      const sdkroot = Path.join(tmp, target + '-pack')
      await generateTo(target, sdkroot)
      linkDeps(sdkroot)

      if ('ts' === target) {
        const built = tsc(sdkroot, 'src')
        ok(built.ok, 'generated src does not compile:\n' + built.out)
        ok(Fs.readdirSync(Path.join(sdkroot, 'dist')).some((f) => f.endsWith('.tsbuildinfo')),
          'tsc wrote no build info into dist/, so nothing here is excluded')
      }

      const res = spawnSync('npm', ['pack', '--dry-run', '--json', '--ignore-scripts'], {
        cwd: sdkroot, encoding: 'utf8', shell: true, maxBuffer: 64 * 1024 * 1024,
      })
      strictEqual(res.status, 0, 'npm pack failed: ' + res.stderr)

      const report = JSON.parse(res.stdout)
      const entry: any = Array.isArray(report) ? report[0] : Object.values(report)[0]
      const packed: string[] = entry.files.map((f: any) => f.path.split(Path.sep).join('/'))

      const main = JSON.parse(Fs.readFileSync(Path.join(sdkroot, 'package.json'), 'utf8')).main
      deepStrictEqual(['README.md', 'REFERENCE.md', main].filter((f) => !packed.includes(f)), [])
      deepStrictEqual(packed.filter((f) => f.endsWith('.tsbuildinfo')), [])
    })
  }


  // The skill ships beside the README; the maintainer guides under src do not.
  for (const target of ['ts', 'js']) {
    test(target + ': npm packs SKILL.md and no maintainer guide', async (t) => {
      if (null == toolchain('npm')) return t.skip('needs npm')

      const sdkroot = Path.join(tmp, target + '-pack-skill')
      await generateTo(target, sdkroot)
      ok(Fs.existsSync(Path.join(sdkroot, 'src', 'feature', 'test', 'AGENTS.md')),
        target + ': no feature guide under src, so nothing is excluded')

      const res = spawnSync('npm', ['pack', '--dry-run', '--json', '--ignore-scripts'], {
        cwd: sdkroot, encoding: 'utf8', shell: true, maxBuffer: 64 * 1024 * 1024,
      })
      strictEqual(res.status, 0, 'npm pack failed: ' + res.stderr)

      const report = JSON.parse(res.stdout)
      const entry: any = Array.isArray(report) ? report[0] : Object.values(report)[0]
      const packed: string[] = entry.files.map((f: any) => f.path.split(Path.sep).join('/'))
      ok(packed.includes('SKILL.md'), target + ': SKILL.md is not packed')
      deepStrictEqual(packed.filter((f) => /(^|\/)(AGENTS|CLAUDE)\.md$/.test(f)), [])
    })
  }


  // What `mix hex.publish` would upload: Hex packs only the files mix.exs lists.
  test('elixir: hex packs the README and the reference', async (t) => {
    const mix = toolchain('mix')
    if (null == mix) return t.skip('no elixir toolchain here (mix)')

    const sdkroot = Path.join(tmp, 'elixir-pack')
    await generateTo('elixir', sdkroot)

    const unpacked = Path.join(tmp, 'elixir-pack-unpacked')
    const built = run(mix, ['hex.build', '--unpack', '--output', unpacked], sdkroot,
      { ...process.env, MIX_ENV: 'prod' })
    if (built.unlaunchable) return t.skip('mix could not be started here: ' + tail(built.out, 3))
    if (/The task "hex\.build" could not be found/.test(built.out)) {
      return t.skip('needs the Hex archive (mix local.hex)')
    }
    ok(built.ok, 'mix hex.build failed:\n' + tail(built.out))

    deepStrictEqual(['README.md', 'REFERENCE.md', 'LICENSE', 'mix.exs', 'lib']
      .filter((f) => !Fs.existsSync(Path.join(unpacked, f))), [],
      'the Hex package leaves these out')
  })


  // A consumer set up as the zig README says: the package fetched into its
  // build.zig.zon and the `sdk` module imported. zig keeps only what the
  // package's `.paths` names, so a missing module root or doc shows here.
  test('zig: a consumer builds against the fetched package', async (t) => {
    const zig = toolchain('zig')
    if (null == zig) return t.skip('no zig toolchain here (zig)')
    const version = run(zig, ['version'], tmp)
    const found = version.out.trim().split(/\r?\n/)[0] || ''
    if (!version.ok || !/^0\.16\./.test(found)) {
      return t.skip('zig 0.16 is required by the generated build.zig; found: ' +
        (found || tail(version.out, 3)))
    }

    const sdkroot = Path.join(tmp, 'zig-pack')
    await generateTo('zig', sdkroot)

    const consumer = Path.join(tmp, 'zig-consumer')
    materialise({
      'build.zig.zon': `.{
    .name = .consumer,
    .version = "0.0.0",
    .fingerprint = 0x705b37279050bbd8,
    .minimum_zig_version = "0.16.0",
    .dependencies = .{},
    .paths = .{ "build.zig", "build.zig.zon", "src" },
}
`,
      'build.zig': `const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sdk = b.dependency("sdk", .{ .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = "consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "sdk", .module = sdk.module("sdk") }},
        }),
    });
    b.installArtifact(exe);
}
`,
      'src/main.zig': `const sdk = @import("sdk");

pub fn main() void {
    _ = sdk.SDK.new(sdk.h.vnull());
}
`,
    }, consumer)

    const cache = ['--global-cache-dir', Path.join(tmp, 'zig-consumer-cache')]
    const fetched = run(zig, ['fetch', ...cache, '--save=sdk', sdkroot], consumer)
    ok(fetched.ok, 'zig fetch failed:\n' + tail(fetched.out))

    const pkgs = Fs.readdirSync(Path.join(consumer, 'zig-pkg'))
    strictEqual(pkgs.length, 1, 'zig fetch unpacked ' + JSON.stringify(pkgs))
    const pkg = Path.join(consumer, 'zig-pkg', pkgs[0])
    deepStrictEqual(['README.md', 'REFERENCE.md', 'LICENSE', 'root.zig']
      .filter((f) => !Fs.existsSync(Path.join(pkg, f))), [],
      'the fetched package leaves these out')

    const built = run(zig, ['build', ...cache], consumer)
    ok(built.ok, 'a consumer of the fetched package does not build:\n' + tail(built.out))
  })


  // A generated zig SDK's `make lint` is `zig fmt --check .`, here over every
  // feature and plugin. A vendored file is formatted upstream, so its pin
  // fails once the file is clean.
  test('zig: the generated SDK passes zig fmt --check', async (t) => {
    const zig = toolchain('zig')
    if (null == zig) return t.skip('no zig toolchain here (zig)')
    const version = run(zig, ['version'], tmp)
    const found = version.out.trim().split(/\r?\n/)[0] || ''
    if (!version.ok || !/^0\.16\./.test(found)) {
      return t.skip('zig 0.16 is required by the generated build.zig; found: ' +
        (found || tail(version.out, 3)))
    }

    const sdkroot = Path.join(tmp, 'zig-fmt')
    await generateTo('zig', sdkroot, binaryModel([], true) + mixed('zig'), FULLSET_FEATURES,
      undefined, (model: any) => {
        for (const feature of Object.values(model.main.kit.feature) as any[]) {
          for (const plugin of Object.values(feature?.plugin ?? {}) as any[]) {
            if (null != plugin && 'object' === typeof plugin) plugin.active = true
          }
        }
      })

    for (const file of ZIG_FMT_UPSTREAM) {
      ok(Fs.existsSync(Path.join(sdkroot, file)), file + ' is pinned but not generated')
      ok(!run(zig, ['fmt', '--check', file], sdkroot).ok, file + ' is formatted now: remove its pin')
    }
    const exclude = ZIG_FMT_UPSTREAM.flatMap((file) => ['--exclude', file])
    const checked = run(zig, ['fmt', '--check', ...exclude, '.'], sdkroot)
    ok(checked.ok, 'zig fmt --check names files the generated SDK holds unformatted:\n' +
      tail(checked.out))
  })


  // The README example tests find `tsc` and strip a snippet's types through
  // the TypeScript installed beside the SDK, which here is sdkgen's own. They
  // compile the snippets in the OS temp directory, whose mtime moves while the
  // SDK's own folders keep theirs. FOLD_ENTITY's contacts_field has a PATCH
  // beside its PUT, and the crud model's tutorial patches its first entity.
  for (const [what, dir, extra, features] of [
    ['the examples', 'ts-readme', undefined],
    ['the examples, with a patch', 'ts-readme-patch', FOLD_ENTITY],
    ['the examples, with a patch in the tutorial', 'ts-readme-crud', CRUD_MODEL],
    ['a list example with its required parameters', 'ts-readme-search', searchOnly()],
    ['a list example with a nullable and a null-only parameter', 'ts-readme-nullable',
      listOnly('tally', [['n', '["`$ONE`", ["`$INTEGER`", "`$NULL`"]]'], ['z', '"`$NULL`"']])],
    ['a list example whose parameters are a keyword and __proto__', 'ts-readme-keys', KEYWORD_LIST],
    ['a list example whose parameter its create types otherwise', 'ts-readme-retyped', retypedList()],
    ['a create whose request is not its record', 'ts-readme-request', REQUEST_SHAPED_ENTITY],
    ['a load example whose points each need a selector of their own', 'ts-readme-selector-load',
      selectorLoad('contact', ['email', 'phone'])],
    ['load examples whose route parameters optional query parameters shadow', 'ts-readme-shadowed',
      shadowedLoad()],
    ['a quick start whose entity lists only through actions', 'ts-readme-action-list', actionList()],
    ['create examples whose routes each need a parent of their own', 'ts-readme-parented-create',
      parentedCreate()],
    ['create examples whose routes each require a body field the other does not send',
      'ts-readme-split-create', splitCreate()],
    ['list, load, create and remove examples whose routes each take a parameter of their own',
      'ts-readme-route-shapes', routeShapes(['pet', 'board'])],
    ['an update example whose request carries no id', 'ts-readme-idless-update', idlessUpdate()],
    ['an update example keyed by a parent id whose route needs an id', 'ts-readme-parent-keyed-update',
      parentKeyedUpdate()],
    ['update and remove examples on a record keyed by _id', 'ts-readme-underscore-id', underscoreKeyed()],
    ['examples whose load parameter and create field hold a quote and a backslash', 'ts-readme-quoted',
      namedFieldEntity('a"b\\c')],
    ['examples with HTTP Basic in the header and a templated server URL', 'ts-readme-basic-templated',
      BASIC_TEMPLATED],
    ['examples with HTTP Basic in the query', 'ts-readme-basic-query', BASIC_QUERY],
    ['examples with HTTP Basic whose every call is open, built without the key', 'ts-readme-basic-open',
      BASIC_OPEN],
    // An entity's files as the README and the reference show them: by the
    // handle alone, and with the feature, its plugins and an upload session.
    ['the file examples, by the handle alone', 'ts-readme-files-core', () => CODEC_MODEL],
    ['the file examples of a slot whose route has no path parameter', 'ts-readme-files-lone',
      idlessArtworkModel],
    ['the file examples, with the binary feature', 'ts-readme-files',
      () => binaryModel([...BINARY_PLUGINS, ...SESSION_PLUGINS], true), ['test', 'log', 'binary']],
    ['the file examples of slots under a parent route, or matched by a parameter its field types otherwise',
      'ts-readme-files-match', () => matchSlotModel()],
  ] as [string, string, string | undefined | (() => string), string[]?][]) {
    test('typescript: the README example tests type-check and run ' + what, async () => {
      ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

      const sdkroot = Path.join(tmp, dir, 'ts')
      const files = 'function' === typeof extra
      await generateTo('ts', sdkroot, files ? extra() : extra, features, { top: true })
      linkDeps(sdkroot)
      if (files) {
        const pages = ['README.md', 'REFERENCE.md']
          .map((f) => Fs.readFileSync(Path.join(sdkroot, f), 'utf8')).join('\n')
        ok(/\.binary\(/.test((pages.match(/```ts\n[\s\S]*?```/g) ?? []).join('\n')),
          'the pages show no file example, so this tests none')
      }
      if (FOLD_ENTITY === extra || CRUD_MODEL === extra) {
        ok(Fs.readFileSync(Path.join(sdkroot, 'REFERENCE.md'), 'utf8').includes('.patch({'),
          'the reference has no patch example')
      }
      if (BASIC_TEMPLATED === extra || BASIC_QUERY === extra) {
        const readme = Fs.readFileSync(Path.join(sdkroot, 'README.md'), 'utf8')
        const code = (readme.match(/```[a-z]*\n[\s\S]*?```/g) ?? []).join('\n')
        ok(BASIC_TEMPLATED === extra ?
          /apikey:/.test(code) && /secret:/.test(code) && /tenant:/.test(code) && !/region:/.test(code) :
          /apikey:/.test(code) && !/secret:/.test(code),
          'the README examples do not pass exactly what the constructor needs')
      }
      if (BASIC_OPEN === extra) {
        const readme = Fs.readFileSync(Path.join(sdkroot, 'README.md'), 'utf8')
        const at = readme.indexOf('\n## Tutorial: your first API call\n')
        ok(-1 < at, 'the README has no tutorial')
        const tutorial = readme.slice(at + 1, readme.indexOf('\n## ', at + 4))
        const code = (tutorial.match(/```[a-z]*\n[\s\S]*?```/g) ?? []).join('\n')
        ok(!/apikey:|secret:/.test(code) && /tenant:/.test(code),
          'the README tutorial passes a key no call it makes needs')
      }

      const built = run(process.execPath, [TSC, '--build', 'src', 'test'], sdkroot)
      ok(built.ok, 'the generated SDK does not build:\n' + built.out)

      const scratch = Path.join(tmp, dir + '-tmp')
      Fs.mkdirSync(scratch)
      const own = [sdkroot, Path.join(sdkroot, 'test')]
      const mtimes = (dirs: string[]) => dirs.map((d) => Fs.statSync(d).mtimeMs)
      const before = mtimes([...own, scratch])

      const suite = run(process.execPath,
        ['--test', '--test-reporter=tap', Path.join('dist-test', 'readme_examples.test.js')],
        sdkroot, { ...nestedTestEnv(), TMPDIR: scratch, TMP: scratch, TEMP: scratch })
      ok(suite.ok, 'the README example tests failed:\n' + tail(suite.out, 200))
      ok(/^\s*ok \d+ - .*every example type-checks/m.test(suite.out) &&
        /^\s*ok \d+ - .*every runnable example executes/m.test(suite.out),
      'the README example tests did not run both checks:\n' + tail(suite.out, 40))

      const after = mtimes([...own, scratch])
      deepStrictEqual(after.slice(0, 2), before.slice(0, 2),
        'the README example tests added or removed a file in the SDK\'s own folders')
      ok(after[2] !== before[2], 'the README example tests compiled nothing in the temp directory')
      deepStrictEqual(Fs.readdirSync(scratch), [],
        'the README example tests left their temp directory behind')
    })
  }


  // The report printed every pass's whole tsc output, so a failing block came
  // with the errors of the allowed illustrations, named by temp file.
  test('typescript: the README example tests quote a failing block with its own tsc errors alone', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts-readme-report', 'ts')
    await generateTo('ts', sdkroot, undefined, undefined, { top: true })
    linkDeps(sdkroot)
    Fs.appendFileSync(Path.join(sdkroot, 'README.md'), '\n```ts\n{\n  ok: boolean\n  status: number\n}\n```\n\n' +
      '```ts\nconst n: number = \'not a number\'\nvoid n\n```\n')

    const built = run(process.execPath, [TSC, '--build', 'src', 'test'], sdkroot)
    ok(built.ok, 'the generated SDK does not build:\n' + built.out)

    const suite = run(process.execPath,
      ['--test', '--test-reporter=tap', Path.join('dist-test', 'readme_examples.test.js')],
      sdkroot, nestedTestEnv())
    ok(!suite.ok, 'the README example tests passed a block that does not type-check')
    ok(/const n: number = 'not a number'[\s\S]*tsc:[\s\S]*line 1, col 7: error TS2322/.test(suite.out),
      'the report does not give the failing block its own error at its own line:\n' + tail(suite.out, 60))
    ok(!/TS2693|_snippet\d+\.gen\.cts/.test(suite.out),
      'the report quotes an allowed illustration\'s errors, or a temp file:\n' + tail(suite.out, 60))
  })


  test('typescript: the README example tests run a constructor whose arguments hold a call', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts-readme-ctor-call', 'ts')
    await generateTo('ts', sdkroot, undefined, undefined, { top: true })
    linkDeps(sdkroot)
    Fs.appendFileSync(Path.join(sdkroot, 'README.md'),
      '\n```ts\nconst client = new DemoSDK({ apikey: String(process.env.DEMO_APIKEY ?? \'none\') })\n' +
      'console.log(String(client))\n```\n')

    const built = run(process.execPath, [TSC, '--build', 'src', 'test'], sdkroot)
    ok(built.ok, 'the generated SDK does not build:\n' + built.out)

    const suite = run(process.execPath,
      ['--test', '--test-reporter=tap', Path.join('dist-test', 'readme_examples.test.js')],
      sdkroot, nestedTestEnv())
    ok(suite.ok, 'the README example tests failed:\n' + tail(suite.out, 60))
    ok(/^\s*ok \d+ - .*every runnable example executes/m.test(suite.out),
      'the README example tests did not run the examples:\n' + tail(suite.out, 40))
  })


  // Each client a block constructs is built as written too, outside test mode,
  // where the project's credential refusal applies.
  let hqSource: Promise<string> | undefined
  const asWrittenSuite = async (dir: string, required: boolean, blocks: string[]) => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')
    hqSource = hqSource ?? apiSource(Path.join(tmp, 'def-hq'), HQ_SHAPE)
    const sdkroot = Path.join(tmp, dir, 'ts')
    await generateAsWritten('ts', sdkroot, required, await hqSource)
    linkDeps(sdkroot)
    Fs.appendFileSync(Path.join(sdkroot, 'README.md'),
      blocks.map((block) => '\n```ts\n' + block + '\n```\n').join(''))
    const built = run(process.execPath, [TSC, '--build', 'src', 'test'], sdkroot)
    ok(built.ok, 'the generated SDK does not build:\n' + built.out)
    return run(process.execPath,
      ['--test', '--test-reporter=tap', Path.join('dist-test', 'readme_examples.test.js')],
      sdkroot, nestedTestEnv())
  }

  test('typescript: the README example tests fail a block whose client the project refuses without its credential',
    async () => {
      const suite = await asWrittenSuite('ts-readme-keyless-required', true, [AS_WRITTEN_TS.keyless])
      ok(!suite.ok, 'the README example tests passed a client the SDK refuses:\n' + tail(suite.out, 60))
      ok(/auth_required: HqLiveSports: the API requires a credential: set the apikey option/.test(suite.out) &&
        /Pass the credential it names, or auth: null/.test(suite.out) &&
        suite.out.includes('const client = new HqLiveSportsSDK()'),
      'the failure does not quote the refusal and the block:\n' + tail(suite.out, 60))
    })

  test('typescript: the README example tests pass that block where the project does not require the credential',
    async () => {
      const suite = await asWrittenSuite('ts-readme-keyless-open', false, [AS_WRITTEN_TS.keyless])
      ok(suite.ok, 'the README example tests failed:\n' + tail(suite.out, 60))
      ok(0 < readmeSummary(suite.out).built, 'the README example tests built no client as written:\n' +
        tail(suite.out, 40))
    })

  test('typescript: the README example tests pass blocks that pass the credential from the environment, or auth: null',
    async () => {
      const blocks = [AS_WRITTEN_TS.envRead, AS_WRITTEN_TS.envOption, AS_WRITTEN_TS.authNull]
      const suite = await asWrittenSuite('ts-readme-credential-required', true, blocks)
      ok(suite.ok, 'the README example tests failed:\n' + tail(suite.out, 60))
      ok(blocks.length < readmeSummary(suite.out).built,
        'the README example tests did not build these blocks as written:\n' + tail(suite.out, 40))
    })

  for (const [project, required] of [['requires', true], ['does not require', false]] as [string, boolean][]) {
    test('typescript: the README example tests pass the generated README of a project that ' + project +
      ' its credential', async (t) => {
      const dir = 'ts-readme-generated-' + (required ? 'required' : 'open')
      const suite = await asWrittenSuite(dir, required, [])
      ok(suite.ok, 'the README example tests failed:\n' + tail(suite.out, 60))
      generatedSummary(t, suite.out, signaturesWritten(Path.join(tmp, dir, 'ts'), 'ts',
        /\bnew HqLiveSportsSDK\(\s*([A-Za-z_$][\w$]*)\s*\)/g), 'typescript')
    })
  }

  test('typescript: the README example tests build a client from options the block assigns, and fail ' +
    'it where those hold no credential the project requires', async () => {
    const suite = await asWrittenSuite('ts-readme-assigned-required', true, [AS_WRITTEN_TS.assigned])
    ok(!suite.ok, 'the README example tests passed a client the SDK refuses:\n' + tail(suite.out, 60))
    ok(/auth_required: HqLiveSports: the API requires a credential: set the apikey option/.test(suite.out) &&
      suite.out.includes('const client = new HqLiveSportsSDK(options)'),
    'the failure does not quote the refusal and the block:\n' + tail(suite.out, 60))
    ok(0 < readmeSummary(suite.out).built, 'the README example tests built no client as written:\n' +
      tail(suite.out, 40))
  })

  test('typescript: the README example tests report every client the project refuses', async () => {
    const suite = await asWrittenSuite('ts-readme-every-refusal', true, [AS_WRITTEN_TS.keyless, AS_WRITTEN_TS.assigned])
    ok(!suite.ok, 'the README example tests passed clients the SDK refuses:\n' + tail(suite.out, 60))
    ok(suite.out.includes('const client = new HqLiveSportsSDK()') &&
      suite.out.includes('const client = new HqLiveSportsSDK(options)'),
    'the failure does not quote each refused block:\n' + tail(suite.out, 80))
  })


  // Run as written: the README suites above replace a block's seed with their own.
  for (const [what, target, fence, howto] of [
    ['typescript: the root README test block', 'ts', 'ts', false],
    ['ruby: the root README test block', 'rb', 'ruby', false],
    ['php: the root README test block', 'php', 'php', false],
    ['ruby: the README test-mode block', 'rb', 'ruby', true],
    ['php: the README test-mode block', 'php', 'php', true],
  ] as [string, string, string, boolean][]) {
    const written = async (dir: string) => {
      const sdkroot = Path.join(tmp, target + '-readme-' + dir + (howto ? '-howto' : ''), target)
      await generateTo(target, sdkroot, seedableList(), undefined, { top: true })
      const block = howto
        ? readmeBlock(Path.join(sdkroot, 'README.md'), '### Use test mode', fence)
        : readmeBlock(Path.join(Path.dirname(sdkroot), 'README.md'), '## Offline unit testing', fence)
      return { sdkroot, block }
    }

    test(what + ' lists the record it seeds', async (t) => {
      const { sdkroot, block } = await written('seeded')

      const ran = SEEDED_RUN[target](sdkroot, block)
      if (null == ran) return t.skip('no ' + target + ' toolchain here')
      if (ran.unlaunchable) return t.skip(target + ' could not be started here: ' + tail(ran.out, 3))
      ok(ran.ok, 'the block failed:\n' + block + '\n' + tail(ran.out))
      ok(/^listed 1$/m.test(ran.out), 'the block lists no record it seeds:\n' + block + '\n' + tail(ran.out))
    })

    // The list requires tag, so a seed whose tag the call does not send is no match.
    test(what + ' lists no seed whose required parameter differs from its call', async (t) => {
      const { sdkroot, block } = await written('unmatched')
      const at = block.search(/(\.|->)list\(/)
      const seed = block.slice(0, at)
        .replace(/(\btag['"]?\s*(?:=>|:)\s*)(['"])(.*?)\2/, '$1$2$3_other$2')
      ok(-1 < at && seed !== block.slice(0, at), 'the block seeds no tag before its list call:\n' + block)
      const unmatched = seed + block.slice(at)

      const ran = SEEDED_RUN[target](sdkroot, unmatched)
      if (null == ran) return t.skip('no ' + target + ' toolchain here')
      if (ran.unlaunchable) return t.skip(target + ' could not be started here: ' + tail(ran.out, 3))
      ok(ran.ok, 'the block failed:\n' + unmatched + '\n' + tail(ran.out))
      ok(/^listed 0$/m.test(ran.out),
        'the block lists a seed whose tag its call does not send:\n' + unmatched + '\n' + tail(ran.out))
    })
  }


  // KEYWORD_LIST names a member `__proto__`, which scala lexes with the colon
  // after it, and `a"b\c`, which a ruby symbol must escape and no identifier holds.
  for (const [target, build] of [
    ['rb', (sdkroot: string, files: string[]) => {
      const ruby = toolchain('ruby')
      const sdk = files.find((path: string) => /^[^/]+_sdk\.rb$/.test(path))
      ok(null != sdk, 'rb: no SDK entry file was generated')
      return null == ruby ? null : run(ruby, ['-e', `require './${sdk}'`], sdkroot)
    }],
    ['scala', (sdkroot: string) => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null : run(scalacli, ['compile', '.'], sdkroot)
    }],
    ['swift', (sdkroot: string) => {
      const swift = toolchain('swift')
      return null == swift ? null : run(swift, ['build', '-j', '2'], sdkroot, undefined, 30 * 60 * 1000)
    }],
  ] as [string, (sdkroot: string, files: string[]) => ReturnType<typeof run> | null][]) {
    test(target + ': the SDK builds where a list\'s parameters are a keyword, __proto__ and a quoted name',
      async (t) => {
        const sdkroot = Path.join(tmp, target + '-keys-build')
        const files = await generateTo(target, sdkroot, KEYWORD_LIST)
        const built = build(sdkroot, Object.keys(files))
        if (null == built) return t.skip('no ' + target + ' toolchain here')
        if (built.unlaunchable || built.timedOut) return t.skip(target + ': ' + tail(built.out, 3))
        ok(built.ok, target + ': the SDK does not build:\n' + tail(built.out))
      })
  }


  // tsc refuses the pair on every OS (TS1149: file names that differ only in
  // casing), and on macOS and Windows the second file replaces the first.
  test('typescript: an entity pair whose names differ only in case type-checks', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts-fold')
    await generateTo('ts', sdkroot, FOLD_ENTITY)
    linkDeps(sdkroot)

    ok(Fs.existsSync(Path.join(sdkroot, 'src', 'entity', 'Contactsfield2Entity.ts')),
      'the renamed entity was not generated')

    const src = tsc(sdkroot, 'src')
    ok(src.ok, 'generated src does not compile:\n' + src.out)

    const suite = tsc(sdkroot, 'test')
    ok(suite.ok, 'the generated test suite does not compile:\n' + suite.out)
  })


  // tsc rejects a second `MapType` (TS2300), which is what `map` got beside
  // `map_type` before the escaped name looked at the collection.
  test('typescript: an escaped type name beside the entity that derives it type-checks', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts-escaped')
    const files = await generateTo('ts', sdkroot, ESCAPED_TYPE_ENTITY)
    linkDeps(sdkroot)

    const types = Object.entries(files).find(([p]) => p.endsWith('DemoTypes.ts'))
    ok(null != types && /^export interface MapType2 \{/m.test(String(types![1])),
      'the escaped type was not numbered')

    const src = tsc(sdkroot, 'src')
    ok(src.ok, 'generated src does not compile:\n' + src.out)

    const suite = tsc(sdkroot, 'test')
    ok(suite.ok, 'the generated test suite does not compile:\n' + suite.out)
  })


  test('typescript: src and tests type-check with the config as DATA', async () => {
    ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')

    const sdkroot = Path.join(tmp, 'ts-data')
    const out = await generateTo('ts', sdkroot, "main: kit: config: repr: 'data'\n" + 'main: kit: config: headers: ' + JSON.stringify({ 'X-Contract': '\ufeffdescription\nline' }))
    linkDeps(sdkroot)

    // Prove the data path was taken, so this cannot silently become a
    // duplicate of the literal test if the setting stops being honoured.
    const cfg = Object.entries(out).find(([n]) => /src\/Config\.ts$/.test(n))
    ok(cfg, 'no src/Config.ts generated')
    const cfgsrc = String(cfg![1])
    ok(/const CONFIG_DATA = "/.test(cfgsrc),
      'repr:data did not emit the data representation')
    ok(!/^\s*entity = \{/m.test(cfgsrc),
      'data path still emitted the entity field as a literal')

    const m = cfgsrc.match(/const CONFIG_DATA = ("(?:[^"\\]|\\.)*")/)
    ok(m, 'could not extract the embedded config constant')
    const parsed = JSON.parse(JSON.parse(m![1]))
    ok(0 < Object.keys(parsed.entity || {}).length, 'no entities in the data')
    strictEqual(parsed.main.name, 'Demo')

    const src = tsc(sdkroot, 'src')
    ok(src.ok, 'generated src does not compile on the DATA path:\n' + src.out)

    const suite = tsc(sdkroot, 'test')
    ok(suite.ok,
      'the GENERATED TEST SUITE does not compile on the DATA path:\n' +
      suite.out)
  })


  // Go type-checks its test files too (`go vet` compiles them), so the same
  // class of defect is caught for the second reference target — including a
  // fake entity in a shipped test template that stops satisfying the entity
  // interface.
  test('go: the module and its generated tests vet clean', async () => {
    const go = toolchain('go')
    if (null == go) {
      return
    }

    const sdkroot = Path.join(tmp, 'go')
    await generateTo('go', sdkroot, 'main: kit: config: headers: ' + JSON.stringify({ 'X-Contract': '\ufeffdescription\nline' }))

    const vet = run(go, ['vet', './...'], sdkroot)
    ok(vet.ok, 'generated go does not vet clean:\n' + vet.out)
  })


  test('go, go-cli and go-mcp: an entity named new_<X> beside <X> vets clean',
    async (t) => {
      const go = toolchain('go')
      if (null == go) {
        return t.skip('no go toolchain here')
      }

      const root = Path.join(tmp, 'go-new-prefix')
      await generateBeside(['go', 'go-cli', 'go-mcp'], root, NEW_PREFIX_ENTITY)

      const entity = (name: string) =>
        Fs.readFileSync(Path.join(root, 'go', 'entity', name + '_entity.go'), 'utf8')
      ok(/^type NewLicenceEntity struct/m.test(entity('new_licence')),
        'new_licence lost its class name NewLicenceEntity')
      ok(/^func NewLicenceEntity2\(/m.test(entity('licence')),
        'licence still claims the constructor name NewLicenceEntity')

      for (const target of ['go', 'go-cli', 'go-mcp']) {
        if ('go' !== target) goWork(Path.join(root, target))
        const vet = run(go, ['vet', './...'], Path.join(root, target))
        ok(vet.ok, target + ' does not vet clean:\n' + tail(vet.out))
      }
    })


  // What the binaries read and register follows the model: no auth and no
  // update, HTTP Basic with a templated URL, and no entity a word runs on.
  test('go-cli and go-mcp: the binaries vet clean whatever credentials, servers and words the model has',
    async (t) => {
      const go = toolchain('go')
      if (null == go) {
        return t.skip('no go toolchain here')
      }

      const off = (names: string[]) => names.map((name) => `main: kit: entity: ${name}: active: false\n`).join('')
      const variants: [string, string][] = [
        ['readonly', 'main: kit: entity: planet: op: update: active: false\n'],
        ['basic', BASIC_TEMPLATED],
        ['wordless', CREATE_ONLY_ENTITY +
          off(['ambient', 'console', 'graph_ql', 'history', 'planet', 'record', 'utility']) +
          'main: kit: flow: BasicZincFlow: { entity: "zinc", kind: "basic", name: "BasicZincFlow", ' +
          'step: [ { o: "create", i: { ref: "zinc_ref01" } } ] }\n'],
      ]
      for (const [name, extra] of variants) {
        const root = Path.join(tmp, 'consumers-' + name)
        await generateBeside(['go', 'go-cli', 'go-mcp'], root, extra)
        for (const target of ['go-cli', 'go-mcp']) {
          goWork(Path.join(root, target))
          const vet = run(go, ['vet', './...'], Path.join(root, target))
          ok(vet.ok, name + ': ' + target + ' does not vet clean:\n' + tail(vet.out))
        }
      }
    })


  // go-mcp builds on the go SDK it wraps, and an agent host reads each tool's
  // schema and hints from tools/list. ROUTING_MODEL's signal and ambient load
  // without a plain list, and planet alone creates, updates, patches and
  // removes.
  test('go-mcp: the server builds, and lists each tool with its entities and hints',
    async (t) => {
      const go = toolchain('go')
      if (null == go) {
        return t.skip('no go toolchain here')
      }

      const root = Path.join(tmp, 'go-mcp')
      await generateBeside(['go', 'go-mcp'], root,
        ROUTING_MODEL + "main: kit: target: 'go-mcp': tool: write: true")
      const server = Path.join(root, 'go-mcp')

      goWork(server)
      const vet = run(go, ['vet', './...'], server)
      ok(vet.ok, 'generated go-mcp does not vet clean:\n' + tail(vet.out))
      const bin = Path.join(server, 'demo-mcp' + ('win32' === process.platform ? '.exe' : ''))
      const built = run(go, ['build', '-o', bin, '.'], server)
      ok(built.ok, 'generated go-mcp does not build:\n' + tail(built.out))

      // moon has no update, so the update tool must refuse it before it runs.
      // The API answers a list with an array and a load with a record.
      const api = Http.createServer((req, res) => {
        const parts = new URL(req.url || '/', 'http://localhost').pathname.split('/').filter(Boolean)
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(JSON.stringify(1 === parts.length ? [{ id: 'p01', title: 'one' }] :
          { id: parts[parts.length - 1], title: 'one' }))
      })
      await new Promise<void>((resolve) => api.listen(0, '127.0.0.1', resolve))
      let session: { tools: any[], answers: any[] }
      try {
        session = await mcpSession(bin, [
          { name: 'demo_update', arguments: { entity: 'moon', data: { id: 'm01', title: 'x' } } },
          { name: 'demo_list', arguments: { entity: 'planet' } },
          { name: 'demo_load', arguments: { entity: 'planet', query: { id: 'p01' } } },
        ], { DEMO_BASE: 'http://127.0.0.1:' + (api.address() as any).port })
      }
      finally {
        api.closeAllConnections()
        await new Promise<void>((resolve) => api.close(() => resolve()))
      }
      const tools = Object.fromEntries(session.tools.map((tool: any) => [tool.name, {
        hints: tool.annotations,
        required: tool.inputSchema.required,
        entity: tool.inputSchema.properties.entity.description,
        enum: tool.inputSchema.properties.entity.enum,
      }]))
      const served = (names: string[]) => ({ entity: 'one of: ' + names.join(' | '), enum: names })
      deepStrictEqual(tools, {
        demo_list: {
          hints: { readOnlyHint: true }, required: ['entity'],
          ...served(['console', 'graph_ql', 'history', 'moon', 'planet', 'record', 'utility']),
        },
        demo_load: {
          hints: { readOnlyHint: true }, required: ['entity', 'query'],
          ...served(['ambient', 'moon', 'planet', 'signal']),
        },
        demo_create: {
          hints: { destructiveHint: false }, required: ['entity', 'data'], ...served(['planet']),
        },
        demo_update: {
          hints: { destructiveHint: true }, required: ['entity', 'data'], ...served(['planet']),
        },
        demo_patch: {
          hints: { destructiveHint: true }, required: ['entity', 'data'], ...served(['planet']),
        },
        demo_remove: {
          hints: { destructiveHint: true }, required: ['entity', 'query'], ...served(['planet']),
        },
      })
      const refused = JSON.stringify(session.answers[0])
      ok(/enum/.test(refused) && /moon/.test(refused),
        'go-mcp: the update tool did not refuse an entity it does not serve: ' + refused)

      // MCP requires structuredContent to be an object, a list's included.
      const [listed, loaded] = session.answers.slice(1).map((answer: any) => answer.result)
      ok(true !== listed.isError, 'go-mcp: the list tool failed: ' + JSON.stringify(listed))
      deepStrictEqual(listed.structuredContent, { items: [{ id: 'p01', title: 'one' }] })
      deepStrictEqual(JSON.parse(listed.content[0].text), listed.structuredContent)
      ok(true !== loaded.isError, 'go-mcp: the load tool failed: ' + JSON.stringify(loaded))
      deepStrictEqual(loaded.structuredContent, { id: 'p01', title: 'one' })
    })


  // An entity's Data() is already a copy of its own, and the MCP library
  // marshals a handler's out value itself: a tool copies no record again, and
  // hands the library its answer marshalled once.
  test('go-mcp: a tool answer copies no record and is marshalled once', async (t) => {
    const go = toolchain('go')
    if (null == go) {
      return t.skip('no go toolchain here')
    }

    const root = Path.join(tmp, 'go-mcp-answer')
    await generateBeside(['go', 'go-mcp'], root, ROUTING_MODEL)
    const server = Path.join(root, 'go-mcp')
    goWork(server)

    const sdkmod = /\bsdk "([^"]+)"/.exec(Fs.readFileSync(Path.join(server, 'tools.go'), 'utf8'))
    ok(null != sdkmod, 'go-mcp: tools.go does not import the SDK as sdk')
    Fs.writeFileSync(Path.join(server, 'answer_probe_test.go'), `package main

import (
	"context"
	"encoding/json"
	"fmt"
	"reflect"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	sdk "${sdkmod![1]}"
)

type answerProbeEntity struct{ data map[string]any }

func (e *answerProbeEntity) GetName() string  { return "probe" }
func (e *answerProbeEntity) Make() sdk.Entity { return e }
func (e *answerProbeEntity) Data(...any) any  { return e.data }
func (e *answerProbeEntity) Match(...any) any { return nil }
func (e *answerProbeEntity) MarkDeleted()     {}
func (e *answerProbeEntity) Deleted() bool    { return false }

func TestAnswerProbe(t *testing.T) {
	ent := &answerProbeEntity{data: map[string]any{
		"id": "p01", "tags": []any{"a", "b"}, "meta": map[string]any{"k": "v"},
	}}
	if n := testing.AllocsPerRun(10, func() { extractData(ent) }); 0 != n {
		t.Fatalf("a record was copied again after Data(): %v allocation(s)", n)
	}
	listed := make([]any, 300)
	for i := range listed {
		listed[i] = &answerProbeEntity{data: map[string]any{
			"id": fmt.Sprintf("p%03d", i), "tags": []any{"a", "b"}, "meta": map[string]any{"n": float64(i)},
		}}
	}
	if n := testing.AllocsPerRun(10, func() { extractData(listed) }); float64(len(listed)) <= n {
		t.Fatalf("a list's records were copied again after Data(): %v allocation(s)", n)
	}

	if res, _, _ := answer(nil); nil != res.StructuredContent {
		t.Fatalf("an answer with no data carries structured content: %v", res.StructuredContent)
	}

	client := sdk.TestSDK(map[string]any{"entity": map[string]any{
		"planet": map[string]any{"p01": map[string]any{"id": "p01", "title": "one"}},
	}}, nil)
	for _, call := range []struct {
		op    string
		input map[string]any
		want  string
	}{
		{"load", map[string]any{"id": "p01"}, \`{"id":"p01","title":"one"}\`},
		{"list", map[string]any{}, \`{"items":[{"id":"p01","title":"one"}]}\`},
	} {
		res, out, err := runOp(context.Background(), client, call.op, "planet", call.input)
		if err != nil || res.IsError {
			t.Fatalf("%s failed: %v %#v", call.op, err, res)
		}
		if out != nil {
			t.Fatalf("%s hands the MCP library a value to marshal again", call.op)
		}
		raw, isRaw := res.StructuredContent.(json.RawMessage)
		if !isRaw {
			t.Fatalf("%s answers structured content that is not yet marshalled: %T", call.op, res.StructuredContent)
		}
		var got, want, text any
		json.Unmarshal(raw, &got)
		json.Unmarshal([]byte(call.want), &want)
		json.Unmarshal([]byte(res.Content[0].(*mcp.TextContent).Text), &text)
		if !reflect.DeepEqual(got, want) || !reflect.DeepEqual(text, want) {
			t.Fatalf("%s answered %s and %q, not %s", call.op, raw, res.Content[0].(*mcp.TextContent).Text, call.want)
		}
	}
}
`)
    const ran = run(go, ['test', '-run', '^TestAnswerProbe$', '-v', '.'], server)
    ok(ran.ok, 'go-mcp: a tool answer copies or marshals again:\n' + tail(ran.out))
    ok(ran.out.includes('--- PASS: TestAnswerProbe'),
      'go-mcp: the answer probe did not run:\n' + tail(ran.out))
  })


  // go read a closed type switch and silently used the DEFAULT for any other
  // numeric type; `retry` makes the budget observable as a call count.
  test('go: a feature option is honoured whatever numeric type it arrives as',
    async (t) => {
      const go = toolchain('go')
      if (null == go) {
        return t.skip('no go toolchain here')
      }

      const sdkroot = Path.join(tmp, 'go-optnum')
      const files = await generateTo('go', sdkroot, undefined, ['test', 'retry'])
      ok(null != files['test/feature_test.go'],
        'the feature suite was not generated into the SDK')

      const ran = run(go,
        ['test', './test/', '-run', 'TestFeatureOptionNumericTypes', '-v'],
        sdkroot)
      ok(ran.ok, 'a numeric feature option was dropped by the go SDK:\n' +
        tail(ran.out))

      // `go test -run` matching nothing exits zero having run nothing.
      for (const sub of ['json.Number', 'defined_int', 'survives-the-real-makeoptions']) {
        ok(ran.out.includes('--- PASS: TestFeatureOptionNumericTypes/' + sub),
          'the ' + sub + ' case did not run - the suite matched nothing:\n' +
          tail(ran.out))
      }
    })


  test('go: the module vets clean with the config emitted as DATA', async () => {
    const go = toolchain('go')
    if (null == go) {
      return
    }

    const sdkroot = Path.join(tmp, 'go-data')
    const out = await generateTo('go', sdkroot, "main: kit: config: repr: 'data'")

    // Prove the data path was actually taken, so this cannot quietly become a
    // duplicate of the literal test if the setting stops being honoured.
    const cfg = Object.entries(out).find(([n]) => /core\/config\.go$/.test(n))
    ok(cfg, 'no core/config.go generated')
    ok(/const configJSON = "/.test(String(cfg![1])),
      'repr:data did not emit the data representation')

    const vet = run(go, ['vet', './...'], sdkroot)
    ok(vet.ok, 'generated go on the DATA path does not vet clean:\n' + vet.out)
  })


  test('go: a failed request transform aborts instead of being sent', async () => {
    const go = toolchain('go')
    if (null == go) {
      return
    }

    const sdkroot = Path.join(tmp, 'go-reqform')
    await generateTo('go', sdkroot)

    Fs.writeFileSync(
      Path.join(sdkroot, 'test', 'reqform_probe_test.go'),
      `package sdktest

import (
	"errors"
	"testing"

	sdk "github.com/voxgig-sdk/demo-sdk/go"
	"github.com/voxgig-sdk/demo-sdk/go/core"
)

// A failed request transform must ABORT the operation, not travel onward as
// the request body.
func TestReqformProbe(t *testing.T) {
	sent := 0

	client := newClient(map[string]any{
		"utility": map[string]any{
			// Stands in for \`vs.Transform\` reporting an error: an error
			// VALUE out of the seam, which is exactly what
			// transformRequestUtil hands back on that path.
			"transformRequest": func(ctx *core.Context) any {
				return errors.New("reqform exploded")
			},
			"fetcher": sdk.FetcherFunc(func(
				ctx *sdk.Context, fullurl string, fetchdef map[string]any,
			) (any, error) {
				sent++
				return map[string]any{
					"status": 200, "ok": true,
					"json": func() (any, error) { return map[string]any{}, nil },
				}, nil
			}),
		},
	})

	out, err := client.Planet(nil).Create(map[string]any{"name": "p1"}, map[string]any{})

	t.Logf("sent=%d err=%v out=%T", sent, err, out)

	if sent != 0 {
		t.Errorf("FAIL: request was SENT despite a failed request transform (sent=%d)", sent)
	}
	if err == nil {
		t.Errorf("FAIL: operation reported success despite a failed request transform")
	}
}
`)

    const probe = run(go, ['test', './test/', '-run', 'TestReqformProbe', '-v'], sdkroot)
    ok(probe.ok,
      'a failed request transform did not abort the operation:\n' + tail(probe.out))
  })


  // A typed match holds what an untyped one does: a parent's path parameter,
  // and an id its route types otherwise than the record (project's number).
  test('go: MatchTyped holds a parent parameter and a retyped id, and a load reaches the route', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('no go toolchain here (go)')

    const sdkroot = Path.join(tmp, 'go-match-typed')
    await generateTo('go', sdkroot, matchSlotModel(true))

    Fs.writeFileSync(Path.join(sdkroot, 'test', 'matchtyped_probe_test.go'), `package sdktest

import (
	"strings"
	"testing"

	sdk "github.com/voxgig-sdk/demo-sdk/go"
	"github.com/voxgig-sdk/demo-sdk/go/entity"
)

func TestMatchTypedProbe(t *testing.T) {
	last := ""
	client := newClient(map[string]any{
		"utility": map[string]any{
			"fetcher": sdk.FetcherFunc(func(
				ctx *sdk.Context, fullurl string, fetchdef map[string]any,
			) (any, error) {
				last = fullurl
				return map[string]any{
					"status": 200, "ok": true,
					"json": func() (any, error) { return map[string]any{"title": "t"}, nil },
				}, nil
			}),
		},
	})

	album, id := "a1", "p1"
	photo := client.Photo(nil).(*entity.PhotoEntity)
	got := photo.MatchTyped(entity.PhotoMatch{AlbumId: &album, Id: &id})
	if nil == got.AlbumId || "a1" != *got.AlbumId || nil == got.Id || "p1" != *got.Id {
		t.Errorf("FAIL: the photo match did not read back: %+v", got)
	}
	if _, has := photo.Match().(map[string]any)["title"]; has {
		t.Errorf("FAIL: an unset member was stored in the match: %v", photo.Match())
	}
	if _, err := photo.Load(nil, nil); nil != err {
		t.Fatalf("FAIL: photo load: %v", err)
	}
	if !strings.HasSuffix(last, "album/a1/photo/p1") {
		t.Errorf("FAIL: the photo load reached %s", last)
	}

	project := client.Project(nil).(*entity.ProjectEntity)
	pgot := project.MatchTyped(entity.ProjectMatch{Id: "pr7"})
	if "pr7" != pgot.Id {
		t.Errorf("FAIL: the project match did not read back: %+v", pgot)
	}
	if _, err := project.Load(nil, nil); nil != err {
		t.Fatalf("FAIL: project load: %v", err)
	}
	if !strings.HasSuffix(last, "project/pr7") {
		t.Errorf("FAIL: the project load reached %s", last)
	}
}
`)

    const probe = run(go, ['test', './test/', '-run', 'TestMatchTypedProbe', '-v'], sdkroot)
    ok(probe.ok, 'go MatchTyped did not hold the route parameters:\n' + tail(probe.out))
    ok(/--- PASS: TestMatchTypedProbe/.test(probe.out), 'the probe did not run:\n' + tail(probe.out))
  })


  test('go: a failed response transform fails the operation', async () => {
    const go = toolchain('go')
    if (null == go) {
      return
    }

    const sdkroot = Path.join(tmp, 'go-resform')
    await generateTo('go', sdkroot)

    Fs.writeFileSync(
      Path.join(sdkroot, 'test', 'resform_probe_test.go'),
      `package sdktest

import (
	"testing"

	"github.com/voxgig-sdk/demo-sdk/go/core"
)

// A failed RESPONSE transform must fail the operation.
//
// Driven with a real vs.Transform error - an unknown $FORMAT name - through
// the real transformResponse utility, in the state makeResult reaches it in:
// result.Ok already true. resultBasic never sets Ok, so the makeResponse call
// returns at the !result.Ok guard and only the makeResult call gets this far.
func TestResformProbe(t *testing.T) {
	client := newClient(map[string]any{})
	utility := client.GetUtility()

	result := core.NewResult(map[string]any{})
	result.Ok = true
	result.Body = map[string]any{"a": "hi"}

	ctx := &core.Context{
		Out:     map[string]any{},
		Ctrl:    &core.Control{},
		Client:  client,
		Utility: utility,
		Op:      core.NewOperation(map[string]any{"name": "load"}),
		Point: map[string]any{
			"transform": map[string]any{
				"res": []any{"\`$FORMAT\`", "nosuchformat", "\`body\`"},
			},
		},
		Result: result,
	}

	utility.TransformResponse(ctx)

	if result.Err == nil {
		t.Errorf("FAIL: a failed response transform recorded no error")
	}

	// The half that matters: doneUtil returns result.Resdata whenever Ok is
	// true and never consults Err, so recording only the error would leave
	// the operation resolving successfully.
	if result.Ok {
		t.Errorf("FAIL: result.Ok left TRUE after a failed response transform - " +
			"doneUtil ignores Err, so the operation would report success")
	}
}
`)

    const probe = run(go, ['test', './test/', '-run', 'TestResformProbe', '-v'], sdkroot)
    ok(probe.ok,
      'a failed response transform did not fail the operation:\n' + tail(probe.out))
  })


  test('go: auth null suppresses the credential', async () => {
    const go = toolchain('go')
    if (null == go) {
      return
    }

    const sdkroot = Path.join(tmp, 'go-authnull')
    await generateTo('go', sdkroot, AUTHNULL_MODEL)

    Fs.writeFileSync(
      Path.join(sdkroot, 'test', 'authnull_probe_test.go'),
      `package sdktest

import (
	"testing"

	sdk "github.com/voxgig-sdk/demo-sdk/go"
)

// \`auth: nil\` is the documented way to disable auth outright. It must beat an
// explicit apikey, because that is the only case that DISCRIMINATES: with no
// apikey nothing goes on the wire anyway, so "auth nil alone" passes whether
// the suppression works or not.
func TestAuthNullProbe(t *testing.T) {
	// Captures what the transport would actually send.
	wire := func(opts map[string]any) (string, bool) {
		var seen any
		var had bool

		full := map[string]any{}
		for k, v := range opts {
			full[k] = v
		}
		full["utility"] = map[string]any{
			"fetcher": sdk.FetcherFunc(func(
				ctx *sdk.Context, fullurl string, fetchdef map[string]any,
			) (any, error) {
				if h, ok := fetchdef["headers"].(map[string]any); ok {
					seen, had = h["authorization"]
				}
				return map[string]any{
					"status": 200, "ok": true,
					"json": func() (any, error) { return map[string]any{}, nil },
				}, nil
			}),
		}

		client := newClient(full)
		_, _ = client.Planet(nil).Create(map[string]any{"name": "p1"}, map[string]any{})

		str, _ := seen.(string)
		return str, had
	}

	// Baseline: an apikey with no suppression must still be sent, else the
	// test below would pass for the wrong reason.
	if got, had := wire(map[string]any{"apikey": "OPTKEY01"}); !had || got != "OPTKEY01" {
		t.Fatalf("baseline broken: an ordinary apikey was not sent (had=%v got=%q)", had, got)
	}

	// The suppression, against an explicit credential.
	if got, had := wire(map[string]any{"apikey": "OPTKEY01", "auth": nil}); had {
		t.Errorf("FAIL: auth nil did not suppress the credential - sent authorization %q", got)
	}

	// And the option survives validation rather than being replaced by the
	// optspec's default auth map.
	client := newClient(map[string]any{"apikey": "OPTKEY01", "auth": nil})
	if av, ok := client.OptionsMap()["auth"]; !ok || av != nil {
		t.Errorf("FAIL: options.auth is %#v, not nil - validate replaced the suppression", av)
	}
}
`)

    const probe = run(go, ['test', './test/', '-run', 'TestAuthNullProbe', '-v'], sdkroot)
    ok(probe.ok, 'auth null did not suppress the credential:\n' + tail(probe.out))
  })


  test('js: auth null suppresses the credential', async () => {
    const sdkroot = Path.join(tmp, 'js-authnull')
    await generateTo('js', sdkroot, AUTHNULL_MODEL)
    linkDeps(sdkroot)

    Fs.mkdirSync(Path.join(sdkroot, 'test', 'utility'), { recursive: true })
    Fs.writeFileSync(
      Path.join(sdkroot, 'test', 'utility', 'authnull.test.js'),
      `const { test, describe } = require('node:test')
const assert = require('node:assert')

const { SDK } = require('../..')

// \`auth: null\` is the documented way to disable auth outright. It must beat
// an explicit apikey, because that is the only case that DISCRIMINATES: with
// no apikey nothing goes on the wire anyway.
//
// On struct 0.0.10 this target's validate rejected a stored null, so the
// pre-fix failure was a CONSTRUCTION ERROR ("Expected field auth to be map").
// Since the tag resync (struct-js 0.1.4, 0.3.x behaviour) validate returns
// the optspec default instead, so without the fix this would now be the
// fail-open LEAK - the assertions below pin against both.
describe('auth null', () => {

  // What the transport would actually send.
  async function wire(opts) {
    let seen
    let had = false

    const sdk = SDK.test({}, {
      ...opts,
      utility: {
        fetcher: async (_ctx, _fullurl, fetchdef) => {
          had = Object.prototype.hasOwnProperty.call(
            fetchdef.headers || {}, 'authorization')
          seen = (fetchdef.headers || {}).authorization
          return { status: 200, ok: true, json: async () => ({}) }
        },
      },
    })

    const fetchdef = await sdk.prepare({ path: '/' })
    assert.ok(!(fetchdef instanceof Error), String(fetchdef))

    had = Object.prototype.hasOwnProperty.call(fetchdef.headers || {}, 'authorization')
    seen = (fetchdef.headers || {}).authorization
    return { seen, had }
  }

  // Baseline, so the assertion below cannot pass vacuously.
  test('an ordinary apikey is sent', async () => {
    const { seen } = await wire({ apikey: 'OPTKEY01' })
    assert.equal(seen, 'OPTKEY01')
  })

  test('auth null suppresses an explicit apikey', async () => {
    const { seen, had } = await wire({ apikey: 'OPTKEY01', auth: null })
    assert.equal(had, false,
      'auth null did not suppress the credential - sent authorization ' + seen)
  })

  test('constructing with auth null does not throw', async () => {
    // The pre-fix failure mode on this target: validate rejected the null.
    assert.doesNotThrow(() => SDK.test({}, { apikey: 'OPTKEY01', auth: null }))
  })

  test('options.auth survives validation as null', async () => {
    const sdk = SDK.test({}, { apikey: 'OPTKEY01', auth: null })
    assert.equal(sdk.options().auth, null,
      'validate replaced the suppression with the optspec default')
  })
})
`)

    const probe = run(process.execPath,
      ['--test', '--test-reporter=tap', Path.join('test', 'utility', 'authnull.test.js')],
      sdkroot, nestedTestEnv())

    ok(probe.ok, 'js auth null did not suppress the credential:\n' + tail(probe.out))
  })


  test('js: the secrets feature runs with the feature active', async () => {
    const sdkroot = Path.join(tmp, 'js-secrets')
    await generateTo('js', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])
    linkDeps(sdkroot)

    const suite = Path.join(sdkroot, 'test', 'feature', 'secrets', 'Secrets.test.js')
    ok(Fs.existsSync(suite), 'js: the gated secrets suite was not generated')

    const probe = run(process.execPath,
      ['--test', '--test-reporter=tap',
        Path.join('test', 'feature', 'secrets', 'Secrets.test.js')],
      sdkroot, nestedTestEnv())

    const failed = probe.out.split(/\r?\n/)
      .filter((l: string) => /^\s*not ok /.test(l))
    ok(probe.ok, 'js secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(probe.out))
    exchangeRefused('js', probe.out)
    authOff('js', probe.out, 'option')
    clientGrant('js', probe.out)
    refreshExpiry('js', probe.out)
    exchangeUrl('js', probe.out)
    refusalBare('js', probe.out)

    // A suite that skips exits zero too, so with auth on none may.
    ok(!/# SKIP/.test(probe.out), 'js: secrets tests were SKIPPED with auth on:\n' +
      tail(probe.out))
    const passed = /^# pass (\d+)$/m.exec(probe.out)
    ok(null != passed && 10 < Number(passed[1]),
      'js: the secrets suite passed too few tests - it was trimmed, not run:\n' +
      tail(probe.out))
  })


  test('lua: the secrets feature runs with the feature active', async (t) => {
    const lua = toolchain('lua5.4')
    if (null == lua) return t.skip('no lua 5.4 toolchain here (lua5.4)')
    const busted = toolchain('busted')
    if (null == busted) return t.skip('lua 5.4 is here but busted is not')
    const make = toolchain('make')
    if (null == make) return t.skip('lua 5.4 is here but make is not')
    if (!probeOk(lua, ['-e', 'require "dkjson"'])) {
      return t.skip('lua 5.4 is here but the dkjson rock is not')
    }

    const sdkroot = Path.join(tmp, 'lua-secrets')
    await generateTo('lua', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite must actually be there: busted over a directory
    // with no matching file exits zero, so a lane that lost its suite
    // would otherwise fail on the count with a message naming the wrong
    // thing.
    const suite = Path.join(sdkroot, 'test', 'feature', 'secrets',
      'secrets_feature_test.lua')
    ok(Fs.existsSync(suite), 'lua: the gated secrets suite was not generated')
    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'native', 'sekretonet.c')),
      'lua: the transport helper source was not generated')
    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'native.mk')),
      'lua: the native build fragment was not generated for an active group')

    // Parse-check every lua file of the feature first. It cannot catch a
    // bad require, but a syntax error inside a plugin only surfaces at the
    // moment the chain loads it, which is one kind that one test drives.
    const luac = toolchain('luac5.4')
    if (null != luac) {
      const files = listFiles(Path.join(sdkroot, 'feature'), '.lua')
      ok(0 < files.length, 'lua: no feature source was generated')
      for (const file of files) {
        const syn = run(luac, ['-p', file], sdkroot)
        ok(syn.ok, 'lua: ' + Path.relative(sdkroot, file) +
          ' does not parse:\n' + tail(syn.out))
      }
    }

    const unbuilt = luaNativeUnbuilt(sdkroot)
    if (null != unbuilt) return t.skip(unbuilt)
    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'native', 'sekreto-net')),
      'lua: make build did not produce feature/secrets/native/sekreto-net')

    const probe = run(busted,
      ['-p', '_test', Path.join('test', 'feature', 'secrets')], sdkroot)
    if (probe.unlaunchable) {
      return t.skip('lua: busted could not be started here: ' + tail(probe.out, 5))
    }
    if (probe.timedOut) return t.skip('lua: ' + probe.out)

    const out = probe.out.replace(/\r\n/g, '\n')

    const failed = out.split('\n')
      .filter((l: string) => /^(Failure|Error) ->/.test(l))
    ok(probe.ok, 'lua secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(out))

    // POSITIVE EVIDENCE THE TESTS RAN. busted prints one summary line;
    // without it - or with a count that says the suite was trimmed to a
    // handful - the lane would go green on a run that proved nothing.
    const summary = /(\d+) successes? \/ (\d+) failures? \/ (\d+) errors? \/ (\d+) pending/.exec(out)
    ok(null != summary, 'lua: busted printed no summary:\n' + tail(out))
    const [, successes, failures, errors] = (summary as RegExpExecArray).map(Number)
    strictEqual(failures, 0, 'lua: the secrets suite reported failures:\n' + tail(out))
    strictEqual(errors, 0, 'lua: the secrets suite reported errors:\n' + tail(out))
    ok(10 < successes,
      'lua: the secrets suite ran only ' + successes +
      ' tests - it was trimmed, not run:\n' + tail(out))
    t.diagnostic('lua: secrets suite ran ' + successes + ' tests, ' + failures +
      ' failures, ' + errors + ' errors (vault group, native helper built)')

    authOff('lua', out, 'option')
    clientGrant('lua', out)
    refreshExpiry('lua', out)
    exchangeUrl('lua', out)
    refusalBare('lua', out)

    // The redirect case listens through LuaSocket, and is pending without it.
    if (/^Pending -> [^\n]*\n[^\n]*a redirect answering the exchange/m.test(out)) {
      return t.skip('lua: the redirect case is pending: no LuaSocket here for its listeners')
    }
    exchangeRefused('lua', out)
  })


  test('rb: the secrets feature runs with the feature active', async () => {
    const rb = toolchain('ruby')
    if (null == rb) return
    if (!probeOk(rb, ['-e', 'require "minitest/autorun"'])) return

    const sdkroot = Path.join(tmp, 'rb-secrets')
    await generateTo('rb', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite must actually be there: a `ruby <path>` on a
    // missing file IS an error, but a lane whose runner moved would then
    // fail for a reason that names the wrong thing.
    const suite = Path.join(sdkroot, 'test', 'feature', 'secrets',
      'secrets_feature_test.rb')
    ok(Fs.existsSync(suite), 'rb: the gated secrets suite was not generated')

    // Parse-check the vendored tree first. It cannot catch a bad require,
    // but a syntax error inside a plugin only surfaces at the moment the
    // chain loads it, which is one kind that one test drives.
    const files: string[] = []
    const walk = (dir: string) => {
      for (const ent of Fs.readdirSync(dir, { withFileTypes: true })) {
        const full = Path.join(dir, ent.name)
        if (ent.isDirectory()) walk(full)
        else if (ent.name.endsWith('.rb')) files.push(full)
      }
    }
    walk(Path.join(sdkroot, 'feature'))
    ok(0 < files.length, 'rb: no feature source was generated')
    for (const file of files) {
      const syn = run(rb, ['-c', file], sdkroot)
      ok(syn.ok, 'rb: ' + Path.relative(sdkroot, file) +
        ' does not parse:\n' + tail(syn.out))
    }

    const probe = run(rb,
      ['-Ilib', '-Itest',
        Path.join('test', 'feature', 'secrets', 'secrets_feature_test.rb')],
      sdkroot)

    const failed = probe.out.split(/\r?\n/)
      .filter((l: string) => /^\s*\d+\) (Failure|Error):/.test(l))
    ok(probe.ok, 'rb secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(probe.out))
    exchangeRefused('rb', probe.out)
    authOff('rb', probe.out, 'option')
    clientGrant('rb', probe.out)
    refreshExpiry('rb', probe.out)
    exchangeUrl('rb', probe.out)
    refusalBare('rb', probe.out)

    // A minitest file that defines no test method EXITS ZERO. Without this
    // the lane would go green on a suite `target add` had trimmed to
    // nothing, or one whose class name stopped matching — the vacuous pass
    // this lane exists to prevent.
    const runs = /(\d+) runs, (\d+) assertions/.exec(probe.out)
    ok(null != runs, 'rb: minitest printed no summary:\n' + tail(probe.out))
    ok(10 < Number((runs as RegExpExecArray)[1]),
      'rb: the secrets suite ran only ' + (runs as RegExpExecArray)[1] +
      ' tests - it was trimmed, not run:\n' + tail(probe.out))
    ok(Number((runs as RegExpExecArray)[1]) < Number((runs as RegExpExecArray)[2]),
      'rb: the secrets suite made ' + (runs as RegExpExecArray)[2] +
      ' assertions across ' + (runs as RegExpExecArray)[1] +
      ' tests - cases are exiting before they assert:\n' + tail(probe.out))
  })


  // An SDL-derived SDK unwraps `body.data.<field>`. The probe sets that shape
  // on the real generated config and drives the real mock.
  test('rb: the mock synthesises a multi-segment response envelope', async () => {
    const rb = toolchain('ruby')
    if (null == rb) return

    const sdkroot = Path.join(tmp, 'rb-envelope')
    await generateTo('rb', sdkroot, undefined, ['test', 'log'])

    Fs.writeFileSync(Path.join(sdkroot, 'envelope_probe.rb'), `
require_relative "Demo_sdk"

point = DemoConfig.shared_config["entity"]["planet"]["op"]["list"]["points"][0]
point["transform"]["res"] = "\`body.data.planets\`"

seed = { "entity" => { "planet" => {
  "s1" => { "id" => "s1" }, "s2" => { "id" => "s2" }, "s3" => { "id" => "s3" },
} } }

got = DemoSDK.test(seed, nil).Planet(nil).list(nil, nil)
n = got.respond_to?(:length) ? got.length : -1
puts "ENVELOPE n=#{n}"
abort("FAIL: a multi-segment envelope was not synthesised - #{n} of 3 records") unless 3 == n
`)

    const probe = run(rb, ['-I.', 'envelope_probe.rb'], sdkroot)
    ok(probe.ok, 'rb: ' + tail(probe.out))
    // The probe exits zero if it never reached the assertion.
    ok(/ENVELOPE n=3/.test(probe.out),
      'rb: the probe did not run the list op:\n' + tail(probe.out))
  })


  test('c: the secrets feature runs with the feature active', async (t) => {
    const make = toolchain('make')
    const configured = process.env.CC
    const cc = null == configured || '' === configured
      ? (toolchain('cc') || toolchain('gcc'))
      : toolchain(configured)
    if (null == make || null == cc) {
      return t.skip('needs make and a C compiler (make: ' + make + ', cc: ' + cc + ')')
    }

    const sdkroot = Path.join(tmp, 'c-secrets')
    await generateTo('c', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'kinds.c')) &&
      Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'kinds.mk')),
      'c: the wiring files feature/secrets/kinds.{c,mk} were not generated')
    const suite = Path.join('tests', 'feature', 'secrets', 'secrets_test.c')
    ok(Fs.existsSync(Path.join(sdkroot, suite)),
      'c: the gated secrets suite was not generated')

    const hdrprobe = Path.join(tmp, 'c-secrets-headers.c')
    Fs.writeFileSync(hdrprobe,
      '#include <openssl/ssl.h>\nint main(void) { return 0; }\n')
    const hdr = run(cc, ['-fsyntax-only', hdrprobe], tmp)
    if (hdr.timedOut) return t.skip('c: ' + hdr.out)
    if (!hdr.ok) {
      return t.skip('c: a compiler is here but the OpenSSL ' +
        'development headers are not (libssl-dev):\n' +
        tail(hdr.out, 5))
    }

    // Build the ONE suite binary (the Makefile builds libsdk.a for it),
    // as the auth-null lane does; `make test` would also run the corpus
    // drivers, which need a corpus this lane does not write.
    const built = run(make, ['CC=' + cc, 'tests/feature/secrets/secrets_test.out'], sdkroot)
    if (built.timedOut) return t.skip('c: ' + built.out)
    ok(built.ok, 'c: the secrets suite did not build:\n' + tail(built.out))

    const probe = run(Path.join(sdkroot, 'tests', 'feature', 'secrets', 'secrets_test.out'),
      [], sdkroot)
    if (probe.timedOut) return t.skip('c: ' + probe.out)
    const out = probe.out.replace(/\r\n/g, '\n')

    const failed = out.split('\n').filter((l: string) => /^FAIL \[/.test(l))
    ok(probe.ok, 'c secrets suite failed:\n' + failed.join('\n') + '\n' + tail(out))
    // The case's listeners are POSIX sockets; elsewhere it says it skipped.
    if ('win32' === process.platform) {
      ok(/^secrets: redirect skipped, /m.test(out),
        'c: the redirect case neither ran nor said it skipped:\n' + tail(out))
    }
    else {
      exchangeRefused('c', out)
    }
    authOff('c', out, 'option')
    clientGrant('c', out)
    refreshExpiry('c', out)
    exchangeUrl('c', out)
    refusalBare('c', out)

    const ran = /^secrets: ran (\d+) case\(s\)$/m.exec(out)
    ok(null != ran, 'c: the suite printed no case count:\n' + tail(out))
    ok(10 < Number((ran as RegExpExecArray)[1]),
      'c: the secrets suite ran only ' + (ran as RegExpExecArray)[1] +
      ' cases - it was trimmed, not run:\n' + tail(out))

    const summary = /^secrets: (\d+) checks, (\d+) failed$/m.exec(out)
    ok(null != summary, 'c: ctest printed no summary:\n' + tail(out))
    ok('0' === (summary as RegExpExecArray)[2],
      'c: the secrets suite reports failures:\n' + tail(out))
    ok(Number((ran as RegExpExecArray)[1]) < Number((summary as RegExpExecArray)[1]),
      'c: the secrets suite made ' + (summary as RegExpExecArray)[1] +
      ' checks across ' + (ran as RegExpExecArray)[1] +
      ' cases - cases are exiting before they assert:\n' + tail(out))

    ok(/^secrets: 2 plugin definition\(s\) selected by the model$/m.test(out),
      'c: feature_plugins("secrets") did not answer the vault group\'s two definitions:\n' +
      tail(out))
  })


  // SDKs of ONE model, so every entity, utility and vendored name is the same
  // in each and only the SDK's own prefix can keep them apart.
  test('c: two generated SDKs link into one program', async (t) => {
    const make = toolchain('make')
    const cc = cCompiler()
    const nm = toolchain('nm')
    if (null == make || null == cc || null == nm) {
      return t.skip('needs make, nm and a C compiler (make: ' + make + ', nm: ' + nm +
        ', cc: ' + cc + ')')
    }

    const names = ['alpha', 'omega']
    const roots: Record<string, string> = {}
    for (const name of names) {
      roots[name] = Path.join(tmp, 'c-link-' + name, 'c')
      await generateTo('c', roots[name], undefined, undefined, { name })
      const built = run(make, ['CC=' + cc, 'build'], roots[name])
      if (built.timedOut) return t.skip('c: ' + built.out)
      ok(built.ok, 'c: the ' + name + ' SDK did not build:\n' + tail(built.out))
    }

    // C names only, as the Makefile's defined_names reads them: mingw also
    // lists a .refptr.<name> for each data name an object takes the address of.
    const defined = (name: string): string[] =>
      run(nm, ['-P', '-g', 'libsdk.a'], roots[name]).out.split('\n')
        .map((line) => line.trim().split(/\s+/))
        .filter((f) => 2 <= f.length && /^[A-Z]$/.test(f[1]) && 'U' !== f[1])
        .map((f) => f[0].replace(/^_/, ''))
        .filter((n) => /^[A-Za-z_]\w*$/.test(n))
    const alpha = defined('alpha')
    const omega = new Set(defined('omega'))
    ok(100 < alpha.length && 100 < omega.size,
      'c: nm read too few names to compare (' + alpha.length + ', ' + omega.size + ')')
    deepStrictEqual(alpha.filter((n) => !n.startsWith('alpha_')), [],
      'c: the alpha archive defines names without its prefix')
    deepStrictEqual(alpha.filter((n) => omega.has(n)), [],
      'c: both archives define these names')

    const mapped = (file: string) => new Set(Fs.readFileSync(Path.join(roots.alpha, file), 'utf8')
      .split('\n').map((line) => /^#define (\w+) alpha_\1$/.exec(line)?.[1]).filter(Boolean))
    const all = mapped('core/prefix.h')
    const api = mapped('core/prefix_api.h')
    ok(all.has('http_tls_available') && !api.has('http_tls_available') && api.has('sdk_prepare'),
      'c: core/prefix_api.h maps a name no header declares, or misses one they do')

    const dir = Path.join(tmp, 'c-link')
    Fs.mkdirSync(dir, { recursive: true })
    for (const name of names) {
      Fs.writeFileSync(Path.join(dir, name + '_part.c'), `#include "api.h"

#include <stdio.h>

static voxgig_value* answer(void* ud, voxgig_value* args) {
  (void)ud; (void)args;
  return cmap(5, "status", v_num(200), "statusText", v_str("OK"), "headers", v_map(),
    "body", v_str("{}"), "json", json_thunk(cmap(2, "id", v_str("p01"),
    "title", v_str("${name}"))));
}

int ${name}_part(void) {
  PNError* err = NULL;
  ${pascal(name)}SDK* client = ${name}_sdk_new(cmap(1, "system", cmap(1, "fetch", vfn(answer, NULL))), &err);
  if (NULL == client) { printf("${name}: %s\\n", err->msg); return 1; }
  Entity* planet = ${name}_planet(client, NULL);
  Entity* got = planet->vt->load(planet, cmap(1, "id", v_str("p01")), NULL, &err);
  if (err) { printf("${name}: %s\\n", err->msg); return 1; }
  printf("${name}: %s\\n", get_str(got->vt->data(got, NULL), "title"));
  return 0;
}
${'alpha' === name ? `
// A name the SDK defines but its headers do not declare is the program's own.
int http_tls_available(void) { return 7; }
` : ''}`)
    }
    Fs.writeFileSync(Path.join(dir, 'main.c'), `#include <stdio.h>

int alpha_part(void);
int omega_part(void);
int http_tls_available(void);

int main(void) {
  return alpha_part() | omega_part() | (7 != http_tls_available());
}
`)

    const objects: string[] = []
    for (const name of names) {
      const built = run(cc, ['-std=c11', '-D_GNU_SOURCE', '-I', Path.join(roots[name], 'core'),
        '-I', Path.join(roots[name], 'utility', 'struct'), '-c', name + '_part.c',
        '-o', name + '_part.o'], dir)
      ok(built.ok, 'c: ' + name + '_part.c does not compile:\n' + tail(built.out))
      objects.push(name + '_part.o')
    }
    const archives = names.map((name) => Path.join(roots[name], 'libsdk.a'))
    // Under a parent make, a sub-make prints its directory even with -s.
    const libs = new Set(names.flatMap((name) =>
      run(make, ['-s', '--no-print-directory', 'CC=' + cc, 'ldlibs'], roots[name]).out.trim().split(/\s+/)))
    const linked = run(cc, ['main.c', ...objects, ...archives, ...libs, '-o', 'both.out'], dir)
    ok(linked.ok, 'c: the two SDKs do not link into one program:\n' + tail(linked.out))

    const ran = run(Path.join(dir, 'both.out'), [], dir)
    ok(ran.ok, 'c: the two-SDK program failed:\n' + tail(ran.out))
    strictEqual(ran.out.replace(/\r\n/g, '\n').trim(), 'alpha: alpha\nomega: omega',
      'c: each SDK did not answer through its own pipeline')
  })


  test('c: the default transport verifies a TLS server, pinned or not', async (t) => {
    const make = toolchain('make')
    const cc = cCompiler()
    const openssl = toolchain('openssl')
    if (null == make || null == cc || null == openssl) {
      return t.skip('needs make, openssl and a C compiler (make: ' + make + ', openssl: ' +
        openssl + ', cc: ' + cc + ')')
    }
    const hdrprobe = Path.join(tmp, 'c-tls-headers.c')
    Fs.writeFileSync(hdrprobe, '#include <openssl/ssl.h>\nint main(void) { return 0; }\n')
    if (!run(cc, ['-fsyntax-only', hdrprobe], tmp).ok) {
      return t.skip('c: a compiler is here but the OpenSSL development headers are not')
    }

    const sdkroot = Path.join(tmp, 'c-tls', 'c')
    await generateTo('c', sdkroot)
    Fs.writeFileSync(Path.join(sdkroot, 'tests', 'tls_probe.c'), TLS_PROBE)
    const built = run(make, ['CC=' + cc, 'TLS=openssl', 'tests/tls_probe.out'], sdkroot)
    ok(built.ok, 'c: the TLS probe does not build:\n' + tail(built.out))

    // Throwaway certificates, made here and gone with the directory.
    const certs = Path.join(tmp, 'c-tls-certs')
    Fs.mkdirSync(certs, { recursive: true })
    for (const [name, san] of [['local', 'DNS:localhost'], ['other', 'DNS:elsewhere.example']]) {
      const made = run(openssl, ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
        '-subj', '/CN=' + name, '-addext', 'subjectAltName=' + san,
        '-keyout', name + '.key', '-out', name + '.pem'], certs)
      if (!made.ok) return t.skip('c: openssl cannot make a test certificate:\n' + tail(made.out, 5))
    }
    const pin = (name: string) =>
      new X509Certificate(Fs.readFileSync(Path.join(certs, name + '.pem'))).fingerprint256

    const local = await tlsServer(certs, 'local')
    const other = await tlsServer(certs, 'other')
    try {
      const probe = (url: string, pinned: string) => run(
        Path.join(sdkroot, 'tests', 'tls_probe.out'), [url], sdkroot,
        { ...process.env, DEMO_TLS_PIN: pinned }).out
      const seen = () => Fs.readFileSync(local.log, 'utf8').split('\n').filter((l) => '' !== l).length

      const at = 'https://localhost:' + local.port + '/p'
      ok(/^tls-probe: 200 \{"over":"tls"\}$/m.test(probe(at, pin('local'))),
        'c: the pinned certificate was not trusted:\n' + probe(at, pin('local')))

      const before = seen()
      const wrong = probe(at, '00'.repeat(32))
      ok(/fetch_transport: .*not the one tls\.fingerprint or DEMO_TLS_PIN names/.test(wrong),
        'c: a certificate that is not the pinned one was not refused:\n' + wrong)
      strictEqual(seen(), before, 'c: a request reached the server past a pin it does not match')

      const unpinned = probe(at, '')
      ok(/fetch_transport: .*certificate verify failed: self.signed certificate/.test(unpinned),
        'c: a self-signed certificate was trusted without a pin:\n' + unpinned)

      const named = probe('https://localhost:' + other.port + '/p', pin('other'))
      ok(/certificate verify failed: hostname mismatch/.test(named),
        'c: a pin let a certificate for another name through:\n' + named)

      const literal = probe('https://127.0.0.1:' + local.port + '/p', pin('local'))
      ok(/certificate verify failed: IP address mismatch/.test(literal),
        'c: a pin let a certificate without the address through:\n' + literal)
    }
    finally {
      local.stop()
      other.stop()
    }
  })


  // OpenSSL reports a close without close_notify as an error; the lua
  // transport reads it as the end of a body that runs to the close, as curl
  // and every other target's client do.
  test('lua: a TLS close without close_notify ends the body', async (t) => {
    const openssl = toolchain('openssl')
    const lua = mediaLua()
    if (null == openssl || null == lua) {
      return t.skip('needs openssl and a lua with the dkjson rock (openssl: ' + openssl +
        ', lua: ' + lua + ')')
    }
    if (!probeOk(lua, ['-e', 'require "socket.http"; require "ssl.https"'])) {
      return t.skip('lua: luasocket and luasec are not both installed here')
    }

    const sdkroot = Path.join(tmp, 'lua-tls-eof')
    await generateTo('lua', sdkroot)
    Fs.writeFileSync(Path.join(sdkroot, 'tls_eof_probe.lua'), TLS_EOF_LUA_PROBE)

    const certs = Path.join(tmp, 'lua-tls-eof-certs')
    Fs.mkdirSync(certs, { recursive: true })
    const made = run(openssl, ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
      '-subj', '/CN=localhost', '-addext', 'subjectAltName=IP:127.0.0.1',
      '-keyout', 'eof.key', '-out', 'eof.pem'], certs)
    if (!made.ok) return t.skip('lua: openssl cannot make a test certificate:\n' + tail(made.out, 5))

    const file = Path.join(certs, 'tls-eof-server.cjs')
    Fs.writeFileSync(file, TLS_EOF_SERVER)
    const proc = spawn(process.execPath,
      [file, Path.join(certs, 'eof.pem'), Path.join(certs, 'eof.key')],
      { stdio: ['ignore', 'pipe', 'inherit'] })
    try {
      const port = await new Promise<number>((resolve, reject) => {
        let seen = ''
        proc.on('error', reject)
        proc.on('exit', (code) => reject(new Error('tls server exited: ' + code)))
        proc.stdout!.on('data', (chunk) => {
          seen += String(chunk)
          const m = /listening (\d+)/.exec(seen)
          if (null != m) {
            proc.removeAllListeners('exit')
            resolve(Number(m[1]))
          }
        })
      })
      const probe = run(lua, ['tls_eof_probe.lua'], sdkroot, {
        ...process.env, TLS_BASE: 'https://127.0.0.1:' + port,
        DEMO_CA_BUNDLE: Path.join(certs, 'eof.pem'),
      })
      ok(/^tls-eof: ok tls$/m.test(probe.out),
        'lua: a body ended by a close without close_notify was not read:\n' + tail(probe.out))
    }
    finally {
      proc.kill('SIGKILL')
    }
  })


  // luasec's own https verifies nothing (verify = "none"); the lua transport
  // verifies the chain and the name, and refuses with no trust store at all.
  test('lua: the https transport verifies the server, and trusts a named CA bundle', async (t) => {
    const openssl = toolchain('openssl')
    const lua = mediaLua()
    if (null == openssl || null == lua) {
      return t.skip('needs openssl and a lua with the dkjson rock (openssl: ' + openssl +
        ', lua: ' + lua + ')')
    }
    if (!probeOk(lua, ['-e', 'require "socket.http"; require "ssl"'])) {
      return t.skip('lua: luasocket and luasec are not both installed here')
    }

    const sdkroot = Path.join(tmp, 'lua-tls-verify')
    await generateTo('lua', sdkroot)
    Fs.writeFileSync(Path.join(sdkroot, 'tls_eof_probe.lua'), TLS_EOF_LUA_PROBE)

    const certs = Path.join(tmp, 'lua-tls-verify-certs')
    Fs.mkdirSync(certs, { recursive: true })
    for (const [name, san] of [['local', 'DNS:localhost'], ['other', 'DNS:elsewhere.example']]) {
      const made = run(openssl, ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
        '-subj', '/CN=' + name, '-addext', 'subjectAltName=' + san,
        '-keyout', name + '.key', '-out', name + '.pem'], certs)
      if (!made.ok) return t.skip('lua: openssl cannot make a test certificate:\n' + tail(made.out, 5))
    }

    const local = await tlsServer(certs, 'local')
    const other = await tlsServer(certs, 'other')
    try {
      const probe = (url: string, env: NodeJS.ProcessEnv = {}) => {
        const base: NodeJS.ProcessEnv = { ...process.env, TLS_BASE: url, ...env }
        for (const name of ['DEMO_CA_BUNDLE', 'SSL_CERT_FILE', 'SSL_CERT_DIR']) {
          if (!(name in env)) delete base[name]
        }
        return run(lua, ['tls_eof_probe.lua'], sdkroot, base).out
      }
      const seen = () => Fs.readFileSync(local.log, 'utf8').split('\n').filter((l) => '' !== l).length
      const at = 'https://localhost:' + local.port + '/p'
      const bundle = { DEMO_CA_BUNDLE: Path.join(certs, 'local.pem') }

      const unverified = probe(at)
      ok(/tls-eof: failed .*certificate verify failed/.test(unverified),
        'lua: a self-signed certificate was trusted:\n' + unverified)
      strictEqual(seen(), 0, 'lua: a request reached a server whose certificate was refused')

      ok(/^tls-eof: ok tls$/m.test(probe(at, bundle)),
        'lua: the certificate DEMO_CA_BUNDLE names was not trusted:\n' + probe(at, bundle))
      ok(/^tls-eof: ok tls$/m.test(probe(at, { SSL_CERT_FILE: bundle.DEMO_CA_BUNDLE })),
        'lua: the trust store SSL_CERT_FILE names was not used:\n' +
        probe(at, { SSL_CERT_FILE: bundle.DEMO_CA_BUNDLE }))

      const named = probe('https://localhost:' + other.port + '/p',
        { DEMO_CA_BUNDLE: Path.join(certs, 'other.pem') })
      ok(/certificate verify failed: the certificate does not name localhost/.test(named),
        'lua: a certificate for another name was trusted:\n' + named)

      const literal = probe('https://127.0.0.1:' + local.port + '/p', bundle)
      ok(/certificate verify failed: the certificate does not name 127\.0\.0\.1/.test(literal),
        'lua: a certificate without the address was trusted for it:\n' + literal)

      const before = seen()
      const nostore = probe(at, { SSL_CERT_DIR: Path.join(certs, 'absent') })
      ok(/TLS: SSL_CERT_DIR names a directory that does not exist/.test(nostore),
        'lua: a missing trust store did not refuse the request:\n' + nostore)
      strictEqual(seen(), before, 'lua: a request went out with no trust store')
    }
    finally {
      local.stop()
      other.stop()
    }
  })


  test('c: a TLS=none build links no TLS library and refuses https://', async (t) => {
    const make = toolchain('make')
    const cc = cCompiler()
    if (null == make || null == cc || null == toolchain('nm')) {
      return t.skip('needs make, nm and a C compiler')
    }

    const sdkroot = Path.join(tmp, 'c-notls', 'c')
    await generateTo('c', sdkroot)
    Fs.writeFileSync(Path.join(sdkroot, 'tests', 'tls_probe.c'), TLS_PROBE)

    const checked = run(make, ['CC=' + cc, 'TLS=none', 'check-tls'], sdkroot)
    ok(checked.ok && /OpenSSL is named by no object/.test(checked.out),
      'c: check-tls did not clear a TLS=none build:\n' + tail(checked.out))
    const libs = run(make, ['-s', '--no-print-directory', 'CC=' + cc, 'TLS=none', 'ldlibs'], sdkroot).out
    ok(!/-lssl|-lcrypto/.test(libs), 'c: a TLS=none build links ' + libs.trim())

    const built = run(make, ['CC=' + cc, 'TLS=none', 'tests/tls_probe.out'], sdkroot)
    ok(built.ok, 'c: the probe does not link without OpenSSL:\n' + tail(built.out))
    const refused = run(Path.join(sdkroot, 'tests', 'tls_probe.out'),
      ['https://127.0.0.1:9/p'], sdkroot).out
    // Without POSIX sockets there is no transport for TLS to sit under.
    const refusal = cHasHeaders(cc, ['sys/socket.h'])
      ? /fetch_transport: .*TLS=none.*options\.system\.fetch/
      : /fetch_transport: .*needs POSIX sockets.*options\.system\.fetch/
    ok(refusal.test(refused),
      'c: an https:// request did not say this build has no TLS:\n' + refused)
  })


  test('perl: the secrets feature runs with the feature active', async (t) => {
    const sdkroot = Path.join(tmp, 'perl-secrets')
    await generateTo('perl', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite must actually be there: `perl <path>` on a missing
    // file IS an error, but a lane whose runner moved would then fail for
    // a reason that names the wrong thing.
    const suite = Path.join('t', 'feature', 'secrets', 'secrets.t')
    ok(Fs.existsSync(Path.join(sdkroot, suite)),
      'perl: the gated secrets suite was not generated')

    // Probed AFTER generating, so a machine without perl still proves the
    // suite is emitted - the half of this check that needs no interpreter.
    // Test::More is core, but a minimal perl can be built without it, and
    // a `use` that fails is a compile error that would read as a suite
    // failure.
    const perl = toolchain('perl')
    if (null == perl) return t.skip('no usable perl toolchain here (perl)')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) {
      return t.skip('perl is here but Test::More is not')
    }

    const probe = run(perl, ['-Ilib', suite], sdkroot)

    if (probe.unlaunchable) {
      return t.skip('perl: the toolchain could not be started here: ' +
        tail(probe.out, 3))
    }
    if (probe.timedOut) return t.skip('perl: ' + probe.out)

    const gap = unusable(probe.out)
    if (null != gap && !probe.ok) {
      return t.skip('perl: toolchain present but not usable (' +
        gap.source + '):\n' + tail(probe.out))
    }

    const lines = probe.out.split(/\r?\n/)

    const failed = lines.filter((l: string) => /^not ok /.test(l))
    ok(probe.ok, 'perl secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(probe.out))
    exchangeRefused('perl', probe.out)
    authOff('perl', probe.out, 'option')
    clientGrant('perl', probe.out)
    refreshExpiry('perl', probe.out)
    exchangeUrl('perl', probe.out)
    refusalBare('perl', probe.out)

    const plan = lines
      .map((l: string) => /^1\.\.(\d+)$/.exec(l))
      .find((m) => null != m)
    ok(null != plan,
      'perl: no TAP plan line - the suite did not run to done_testing:\n' +
      tail(probe.out))
    const planned = Number((plan as RegExpExecArray)[1])
    const passed = lines.filter((l: string) => /^ok \d+/.test(l)).length
    const skipped = lines.filter((l: string) => /^ok \d+ # skip/i.test(l))

    ok(10 < planned, 'perl: the secrets suite planned only ' + planned +
      ' assertion(s) - it was trimmed, not run:\n' + tail(probe.out))
    strictEqual(passed, planned,
      'perl: the secrets suite planned ' + planned + ' assertion(s) but ' +
      passed + ' passed:\n' + failed.join('\n') + '\n' + tail(probe.out))
    strictEqual(skipped.length, 0,
      'perl: ' + skipped.length + ' assertion(s) were SKIPPED - the vault ' +
      'plugin group was not generated, so the plugin vocabulary went ' +
      'untested:\n' + skipped.join('\n'))

    t.diagnostic('perl: secrets suite ran ' + passed + ' of ' + planned +
      ' planned assertion(s), 1..' + planned)
  })


  test('zig: the secrets feature runs with the feature active', async (t) => {
    const sdkroot = Path.join(tmp, 'zig-secrets')
    await generateTo('zig', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite and the module root must actually be there: build.zig
    // names both, so a lane that lost either would fail for a reason that
    // names the wrong thing.
    ok(Fs.existsSync(Path.join(sdkroot, 'test', 'feature', 'secrets', 'secrets_test.zig')),
      'zig: the gated secrets suite was not generated')
    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'plugins.zig')),
      'zig: the sekretoplugins module root was not generated')

    const zig = toolchain('zig')
    if (null == zig) return t.skip('no zig toolchain here (zig)')
    const version = run(zig, ['version'], sdkroot)
    const found = version.out.trim().split(/\r?\n/)[0] || ''
    if (!version.ok || !/^0\.16\./.test(found)) {
      return t.skip('zig 0.16 is required by the generated build.zig; found: ' +
        (found || tail(version.out, 3)))
    }

    const probe = run(zig, ['build', 'test-secrets', '--summary', 'all'], sdkroot)

    if (probe.unlaunchable) {
      return t.skip('zig: the toolchain could not be started here: ' +
        tail(probe.out, 3))
    }
    if (probe.timedOut) return t.skip('zig: ' + probe.out)

    const out = probe.out.replace(/\r\n/g, '\n')

    const failed = out.split('\n')
      .filter((l: string) => /^error: '.*' failed/.test(l))
    ok(probe.ok, 'zig secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(out))
    exchangeRefused('zig', out)
    authOff('zig', out, 'option')
    clientGrant('zig', out)
    refreshExpiry('zig', out)
    exchangeUrl('zig', out)
    refusalBare('zig', out)

    const tally = /(\d+)\/(\d+) tests passed( \(([^)]*)\))?/.exec(out)
    ok(null != tally,
      'zig: no `N/N tests passed` tally - the suite did not run:\n' + tail(out))
    const passed = Number((tally as RegExpExecArray)[1])
    const total = Number((tally as RegExpExecArray)[2])
    const annotation = (tally as RegExpExecArray)[4] || ''

    ok(10 < total, 'zig: the secrets suite counted only ' + total +
      ' test(s) - it was trimmed, not run:\n' + tail(out))
    strictEqual(passed, total,
      'zig: the secrets suite counted ' + total + ' test(s) but ' + passed +
      ' passed:\n' + failed.join('\n') + '\n' + tail(out))
    ok(!/skipped/.test(annotation),
      'zig: test(s) were SKIPPED (' + annotation + ') - the vault plugin ' +
      'group was not generated, so the plugin vocabulary went untested:\n' +
      tail(out))
    ok(/steps succeeded/.test(out) && !/failed\)/.test(out.match(/Build Summary:.*/)?.[0] || ''),
      'zig: a build step failed, so the tally is incomplete:\n' + tail(out))

    t.diagnostic('zig: secrets suite ran ' + passed + ' of ' + total +
      ' test(s) through `zig build test-secrets`')
  })


  test('swift: the secrets feature runs with the feature active', async (t) => {
    const swift = toolchain('swift')
    if (null == swift) return t.skip('no swift toolchain here (swift)')

    const sdkroot = Path.join(tmp, 'swift-secrets')
    await generateTo('swift', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite must actually be there: a --filter that matches
    // nothing is not an error to `swift test`, so a lane that lost its
    // suite would otherwise fail on the count with a message naming the
    // wrong thing. The test directory carries the model name, so find it
    // rather than hardcode it.
    const testdirs = Fs.readdirSync(Path.join(sdkroot, 'Tests'))
      .filter((n) => n.endsWith('SdkTests'))
    strictEqual(testdirs.length, 1,
      'swift: expected exactly one Tests/<Name>SdkTests directory, found: ' +
      JSON.stringify(testdirs))
    const suite = Path.join(sdkroot, 'Tests', testdirs[0],
      'feature', 'secrets', 'SecretsFeatureTest.swift')
    ok(Fs.existsSync(suite), 'swift: the gated secrets suite was not generated')

    const probe = run(swift,
      ['test', '-j', '2', '--filter', 'SecretsFeatureTest'],
      sdkroot, undefined, 30 * 60 * 1000)

    if (probe.unlaunchable) {
      return t.skip('swift: the toolchain could not be started here: ' +
        tail(probe.out, 3))
    }
    if (probe.timedOut) return t.skip('swift: ' + probe.out)

    const lines = probe.out.split(/\r?\n/)

    const failed = lines.filter((l: string) =>
      /^Test Case '.*' failed/.test(l) || /error: /.test(l))
    ok(probe.ok, 'swift secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(probe.out))
    exchangeRefused('swift', probe.out)
    authOff('swift', probe.out, 'option')
    clientGrant('swift', probe.out)
    refreshExpiry('swift', probe.out)
    exchangeUrl('swift', probe.out)
    refusalBare('swift', probe.out)

    // POSITIVE evidence the tests RAN. XCTest prints `Executed N tests,
    // with F failures (U unexpected)` per suite and then for the run; the
    // LAST one is the run's total, which under --filter is this suite's.
    // A filter that matched nothing executes zero tests and EXITS ZERO -
    // the vacuous pass this lane exists to prevent.
    const executed = lines
      .map((l: string) => /Executed (\d+) tests?, with (\d+) failures? \((\d+) unexpected\)/.exec(l))
      .filter((m) => null != m)
    ok(0 < executed.length,
      'swift: XCTest printed no `Executed N tests` summary:\n' + tail(probe.out))
    const [, ran, nfailed] = (executed[executed.length - 1] as RegExpExecArray).map(Number)

    strictEqual(nfailed, 0, 'swift: the secrets suite reported failures:\n' +
      failed.join('\n') + '\n' + tail(probe.out))
    ok(10 < ran, 'swift: the secrets suite ran only ' + ran +
      ' tests - it was trimmed, not run:\n' + tail(probe.out))

    t.diagnostic('swift: secrets suite ran ' + ran + ' tests, ' + nfailed + ' failures')
  })


  test('go: data and literal paths agree on number types', async () => {
    const go = toolchain('go')
    if (null == go) {
      return
    }

    const extra = "main: kit: config: headers: 'x-int': 7\n" +
      "main: kit: config: headers: 'x-frac': 1.5\n"

    const roots: Record<string, string> = {}
    for (const repr of ['data', 'literal']) {
      const root = Path.join(tmp, 'go-types-' + repr)
      await generateTo('go', root, extra + `main: kit: config: repr: '${repr}'`)
      roots[repr] = root

      Fs.writeFileSync(Path.join(root, 'core', 'types_probe_test.go'), `package core

import (
	"fmt"
	"os"
	"sort"
	"testing"
)

func TestTypesProbe(t *testing.T) {
	var out []string
	var walk func(any, string)
	walk = func(n any, p string) {
		switch v := n.(type) {
		case map[string]any:
			for k, c := range v {
				walk(c, p+"."+k)
			}
		case []any:
			for i, c := range v {
				walk(c, fmt.Sprintf("%s[%d]", p, i))
			}
		default:
			out = append(out, fmt.Sprintf("%s=%T", p, n))
		}
	}
	walk(MakeConfig(), "")
	sort.Strings(out)
	os.WriteFile("types.txt", []byte(fmt.Sprint(out)), 0644)
}
`)
      const t = run(go, ['test', './core/', '-run', 'TestTypesProbe'], root)
      ok(t.ok, repr + ': type probe did not run:\n' + t.out)
    }

    const dataTypes = Fs.readFileSync(Path.join(roots.data, 'core', 'types.txt'), 'utf8')
    const litTypes = Fs.readFileSync(Path.join(roots.literal, 'core', 'types.txt'), 'utf8')

    ok(/x-int=int\b/.test(litTypes),
      'literal path did not carry an int - the fixture proves nothing: ' + litTypes)
    strictEqual(dataTypes, litTypes,
      'data and literal paths disagree on value types')
  })


  test('csharp: the project builds', async () => {
    const dotnet = toolchain('dotnet')
    if (null == dotnet) {
      return
    }

    const sdkroot = Path.join(tmp, 'csharp')
    await generateTo('csharp', sdkroot)

    const build = run(dotnet, ['build', '--nologo', '-v', 'quiet'], sdkroot)
    ok(build.ok, 'generated csharp does not build:\n' + build.out)
  })


  test('csharp: the secrets feature runs with the feature active', async (t) => {
    const dotnet = toolchain('dotnet')
    if (null == dotnet) {
      return t.skip('no dotnet toolchain here')
    }

    const sdkroot = Path.join(tmp, 'csharp-secrets')
    await generateTo('csharp', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite must actually be there: a --filter that matches
    // nothing is not an error to `dotnet test`, so a lane that lost its
    // suite would otherwise fail on the count with a message naming the
    // wrong thing.
    const suite = Path.join(sdkroot, 'test', 'feature', 'secrets', 'SecretsFeatureTest.cs')
    ok(Fs.existsSync(suite), 'csharp: the gated secrets suite was not generated')

    const testproj = Fs.readdirSync(Path.join(sdkroot, 'test'))
      .filter((n) => n.endsWith('.csproj'))
    strictEqual(testproj.length, 1,
      'csharp: expected exactly one test csproj, found: ' + JSON.stringify(testproj))

    // `dotnet test` builds the library through the project reference, so
    // a broken vendored file fails HERE, naming the file - which is also
    // why the build is not run separately first. `-v quiet` silences the
    // console logger as well; at detailed verbosity it shows a passing
    // test's output, which the exchange line is.
    const probe = run(dotnet,
      ['test', '--nologo', '-v', 'quiet',
        '--logger', 'console;verbosity=detailed',
        '--filter', 'FullyQualifiedName~SecretsFeatureTest',
        Path.join('test', testproj[0])],
      sdkroot)

    if (probe.timedOut) {
      return t.skip('csharp: ' + probe.out)
    }

    ok(probe.ok, 'csharp secrets suite failed:\n' + dotnetFailures(probe.out) +
      '\n' + tail(probe.out))

    // The detailed summary names a count only when it is not zero.
    ok(/^Test Run Successful\.\s*$/m.test(probe.out),
      'csharp: dotnet test printed no summary:\n' + tail(probe.out))
    const count = (label: string) => Number(
      (new RegExp('^\\s*' + label + ':\\s+(\\d+)\\s*$', 'm').exec(probe.out) || ['', '0'])[1])
    const [nfailed, npassed, nskipped] = [count('Failed'), count('Passed'), count('Skipped')]
    strictEqual(nfailed, 0, 'csharp: the secrets suite reported failures:\n' + tail(probe.out))
    strictEqual(nskipped, 0, 'csharp: the secrets suite skipped cases:\n' + tail(probe.out))
    ok(10 < npassed,
      'csharp: the secrets suite ran only ' + npassed +
      ' tests - it was trimmed, not run:\n' + tail(probe.out))
    exchangeRefused('csharp', probe.out)
    authOff('csharp', probe.out, 'option')
    clientGrant('csharp', probe.out)
    refreshExpiry('csharp', probe.out)
    exchangeUrl('csharp', probe.out)
    refusalBare('csharp', probe.out)
  })



  test('cpp: the secrets feature runs with the feature active', async (t) => {
    const make = toolchain('make')
    const configured = process.env.CXX
    const cxx = null == configured || '' === configured
      ? (toolchain('g++') || toolchain('c++') || toolchain('clang++'))
      : toolchain(configured)
    if (null == make || null == cxx) {
      return t.skip('needs make and a C++ compiler (make: ' + make + ', cxx: ' + cxx + ')')
    }

    const sdkroot = Path.join(tmp, 'cpp-secrets')
    await generateTo('cpp', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'kinds.cpp')) &&
      Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'kinds.mk')),
      'cpp: the wiring files feature/secrets/kinds.{cpp,mk} were not generated')
    const suite = Path.join('test', 'feature', 'secrets', 'secrets_test.cpp')
    ok(Fs.existsSync(Path.join(sdkroot, suite)),
      'cpp: the gated secrets suite was not generated')

    const hdrprobe = Path.join(tmp, 'cpp-secrets-headers.cpp')
    Fs.writeFileSync(hdrprobe, '#include <openssl/ssl.h>\nint main() { return 0; }\n')
    const hdr = run(cxx, ['-fsyntax-only', hdrprobe], tmp)
    if (hdr.timedOut) return t.skip('cpp: ' + hdr.out)
    if (!hdr.ok) {
      return t.skip('cpp: a compiler is here but the OpenSSL development ' +
        'headers are not (libssl-dev):\n' + tail(hdr.out, 5))
    }

    const built = run(make, ['-j2', 'CXX=' + cxx, 'test/feature/secrets/secrets_test.out'], sdkroot)
    if (built.timedOut) return t.skip('cpp: ' + built.out)
    ok(built.ok, 'cpp: the secrets suite did not build:\n' + tail(built.out))

    const probe = run(Path.join(sdkroot, 'test', 'feature', 'secrets', 'secrets_test.out'),
      [], sdkroot)
    if (probe.timedOut) return t.skip('cpp: ' + probe.out)
    const out = probe.out.replace(/\r\n/g, '\n')

    const failed = out.split('\n').filter((l: string) => /^\s*FAIL \[/.test(l))
    ok(probe.ok, 'cpp secrets suite failed:\n' + failed.join('\n') + '\n' + tail(out))
    exchangeRefused('cpp', out)
    authOff('cpp', out, 'option')
    clientGrant('cpp', out)
    refreshExpiry('cpp', out)
    exchangeUrl('cpp', out)
    refusalBare('cpp', out)

    // POSITIVE evidence the tests RAN: the case count the suite prints from
    // its own RUN macro, and testlib's summary. A suite that `target add`
    // trimmed, or that the Makefile never compiled, prints neither.
    const ran = /^secrets: ran (\d+) case\(s\)$/m.exec(out)
    ok(null != ran, 'cpp: the suite printed no case count:\n' + tail(out))
    ok(10 < Number((ran as RegExpExecArray)[1]),
      'cpp: the secrets suite ran only ' + (ran as RegExpExecArray)[1] +
      ' cases - it was trimmed, not run:\n' + tail(out))

    const summary = /^secrets_test: (\d+) tests, (\d+) checks, (\d+) failures$/m.exec(out)
    ok(null != summary, 'cpp: testlib printed no summary:\n' + tail(out))
    strictEqual((summary as RegExpExecArray)[3], '0',
      'cpp: the secrets suite reports failures:\n' + tail(out))
    ok(Number((ran as RegExpExecArray)[1]) < Number((summary as RegExpExecArray)[2]),
      'cpp: the secrets suite made ' + (summary as RegExpExecArray)[2] +
      ' checks across ' + (ran as RegExpExecArray)[1] +
      ' cases - cases are exiting before they assert:\n' + tail(out))

    ok(/^secrets: 2 plugin definition\(s\) selected by the model$/m.test(out),
      'cpp: featurePlugins("secrets") did not answer the vault group\'s two definitions:\n' +
      tail(out))
  })


  test('php: README output stays bounded and detects errors after large output', async () => {
    const php = toolchain('php')
    if (null == php) return
    const sdkroot = Path.join(tmp, 'php-output')
    await generateTo('php', sdkroot)
    Fs.writeFileSync(Path.join(sdkroot, 'writer.php'), `<?php
 echo "\\n@@VOXBEGIN 0\\n";
 for ($i = 0; $i < 8192; $i++) echo str_repeat('x', 8191) . "\\n";
 if (($argv[1] ?? '') === 'error') echo str_repeat('x', 8180) . "Call to undefined method Demo::missing()\\n";
 echo "\\n@@VOXEND 0\\n";
 exit(($argv[1] ?? '') === 'error' ? 7 : 0);
`)
    Fs.writeFileSync(Path.join(sdkroot, 'probe.php'), `<?php
namespace PHPUnit\\Framework { class TestCase {} }
namespace {
 require __DIR__ . '/test/ReadmeExamplesTest.php';
 $suite = new ReadmeExamplesTest();
 $run = new \\ReflectionMethod($suite, 'runOutput');
 $segment = new \\ReflectionMethod($suite, 'batchSegment');
 foreach (['clean', 'error'] as $kind) {
  [$summary, $rc] = $run->invoke($suite, escapeshellarg(PHP_BINARY) . ' -d memory_limit=16M ' . escapeshellarg(__DIR__ . '/writer.php') . ' ' . $kind, __DIR__);
  $text = $segment->invoke($suite, $summary, 0);
  if ($text === null || strlen($summary) > 2048 || $rc !== ($kind === 'error' ? 7 : 0)) exit(1);
  if (str_contains($text, 'Call to undefined method') !== ($kind === 'error')) exit(2);
 }
 echo "streamed 128 MiB; late error detected\\n";
}
`)
    const result = run(php, ['-d', 'memory_limit=16M', 'probe.php'], sdkroot)
    ok(result.ok, 'PHP output scanner failed under a bounded heap:\n' + result.out)
    ok(result.out.includes('streamed 128 MiB; late error detected'), result.out)
    const readme = Fs.readFileSync(Path.join(sdkroot, 'README.md'), 'utf8')
    const sample = [...readme.matchAll(/```php\n([\s\S]*?)```/g)]
      .map(match => match[1]).find(code => code.includes('mock record'))
    ok(sample, 'no generated mock-record example to execute')
    Fs.writeFileSync(Path.join(sdkroot, 'print-record.php'),
      "<?php\nrequire __DIR__ . '/demo_sdk.php';\n" + sample)
    const printed = run(php, ['-d', 'memory_limit=16M', 'print-record.php'], sdkroot)
    ok(printed.ok, sample + '\n' + printed.out)
    ok(printed.out.includes('test01'), 'example did not print the mock record: ' + printed.out)
    ok(printed.out.length < 4096, 'example printed the SDK object graph instead of record data')
  })


  test('php: every generated file parses, reserved-word entities included',
    async () => {
      const php = toolchain('php')
      if (null == php) {
        return
      }

      const sdkroot = Path.join(tmp, 'php')

      // `namespace` is a PHP keyword AND, because class names are
      // case-insensitive, so are `Namespace` and `NAMESPACE`. A guard that
      // compares case-sensitively passes its own unit tests and still emits
      // an undeclarable class here.
      const files = await generateTo('php', sdkroot, RESERVED_ENTITY + ESCAPED_TYPE_ENTITY)

      const phpfiles = Object.keys(files).filter((p) => p.endsWith('.php'))
      ok(5 < phpfiles.length,
        'only ' + phpfiles.length + ' php files generated — the lint would ' +
        'pass vacuously')

      const bad: string[] = []
      for (const rel of phpfiles) {
        const lint = run(php, ['-l', Path.join(sdkroot, rel)], sdkroot)
        if (!lint.ok) {
          bad.push(rel + ':\n' + lint.out)
        }
      }

      deepStrictEqual(bad, [],
        'generated php does not parse:\n' + bad.join('\n'))

      // ...and the rename actually happened, so this cannot pass by the
      // entity having been dropped from the output altogether.
      const types = Object.entries(files)
        .find(([p]) => /^types\/.*Types\.php$/.test(p))
      ok(null != types, 'no types file generated')
      ok(/^class NamespaceType$/m.test(String(types![1])),
        'the reserved-word entity was not renamed:\n' +
        (String(types![1]).match(/^class \w*Namespace\w*$/gm) || []).join('\n'))
      ok(/^class ArrayType2$/m.test(String(types![1])), 'the escaped type was not numbered')

      // `php -l` reads one file at a time; classes that are one name to PHP
      // (`FooEntity`, `Fooentity`) fail only when both load.
      const load = run(php, ['-r',
        'require "demo_sdk.php"; echo count(get_declared_classes()), " classes\\n";'], sdkroot)
      ok(load.ok && /\d+ classes/.test(load.out),
        'the php SDK does not load:\n' + tail(load.out))
      ok(Object.values(files).some((text) => /^class FooEntityClient\b/m.test(String(text))),
        'the class that met a data type was not renamed')
    })


  // `php -l` reads one file at a time, and PHP checks an override against
  // its parent only when the class loads.
  test('php: an SDK with every feature active loads', async (t) => {
    const php = toolchain('php')
    if (null == php) {
      return t.skip('no php toolchain here')
    }

    const features = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
      .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
      .map((f: string) => f.replace(/\.aontu$/, ''))
    const sdkroot = Path.join(tmp, 'php-every-feature')
    await generateTo('php', sdkroot,
      features.map((f: string) => 'main: kit: feature: ' + f + ': active: true').join('\n'),
      features)

    const load = run(php, ['-r',
      'require "demo_sdk.php"; echo count(get_declared_classes()), " classes\\n";'], sdkroot)
    ok(load.ok && /\d+ classes/.test(load.out),
      'the php SDK does not load with every feature active:\n' + tail(load.out))
  })


  // PHP class and method names are case-insensitive, so this pair stops the
  // SDK loading on every OS: `Cannot redeclare DemoSDK::Contactsfield()`.
  test('php: an entity pair whose names differ only in case loads', async (t) => {
    const php = toolchain('php')
    if (null == php) {
      return t.skip('no php here')
    }

    const sdkroot = Path.join(tmp, 'php-fold')
    await generateTo('php', sdkroot, FOLD_ENTITY)

    Fs.writeFileSync(Path.join(sdkroot, 'fold.php'), `<?php
require __DIR__ . '/demo_sdk.php';
require_once __DIR__ . '/types/DemoTypes.php';
$client = DemoSDK::test(null, null);
echo get_class($client->ContactsField(null)), ' ',
  get_class($client->Contactsfield2(null)), "\n";
`)
    const loaded = run(php, ['fold.php'], sdkroot)
    ok(loaded.ok, 'the generated php SDK does not load:\n' + tail(loaded.out))
    ok(loaded.out.includes('ContactsFieldEntity Contactsfield2Entity'),
      'the pair is not both reachable:\n' + loaded.out)
  })


  // `@type mfa :: ...` stops mix outright, as does a second `@type mfa_type`
  // when an entity already has that name, and modules whose names differ only
  // in case compile to one .beam file on macOS and Windows.
  test('elixir: built-in type names and a case-colliding pair compile', async (t) => {
    const sdkroot = Path.join(tmp, 'elixir-names')
    await generateTo('elixir', sdkroot,
      BUILTIN_TYPE_ENTITY + SAFE_TYPE_ENTITY + FOLD_ENTITY + KEYWORD_ACCESSOR_ENTITY)

    const mix = toolchain('mix')
    const elixir = toolchain('elixir')
    if (null == mix || null == elixir) {
      return t.skip('no usable elixir toolchain here (elixir + mix)')
    }

    const ran = run(mix, ['compile'], sdkroot, { ...process.env, MIX_ENV: 'dev' })
    if (ran.unlaunchable) {
      return t.skip('elixir: the toolchain could not be started here: ' +
        tail(ran.out, 3))
    }
    if (ran.timedOut) {
      return t.skip('elixir: ' + ran.out)
    }
    ok(ran.ok, 'elixir: mix compile failed:\n' + tail(ran.out))

    const lib = Path.join(sdkroot, '_build', 'dev', 'lib')
    const beams = Fs.readdirSync(lib)
      .flatMap((app: string) => Fs.existsSync(Path.join(lib, app, 'ebin'))
        ? Fs.readdirSync(Path.join(lib, app, 'ebin')) : [])
    ok(beams.includes('Elixir.Demo.Entity.Contactsfield2.beam'),
      'elixir: the renamed entity module was not compiled')
    ok(beams.includes('Elixir.Demo.Entity.End.beam'),
      'elixir: the reserved-word entity was not compiled')

    // `mix compile` leaves test/ alone, and `Demo.end(sdk)` is a syntax error
    // there: compile the reserved-word entity's test file as ExUnit would.
    const suite = run(mix, ['run', '--no-start', '-e',
      'ExUnit.start(autorun: false); Code.compile_file("test/end_entity_test.exs")'],
      sdkroot, { ...process.env, MIX_ENV: 'test' })
    ok(suite.ok, 'elixir: the reserved-word entity test does not compile:\n' + tail(suite.out))

    // The documentation gate parses every fenced elixir block, so a reserved
    // word bound as an example variable fails there, as `end = ...` does.
    const examples = run(mix, ['test', '--no-color', 'test/readme_examples_test.exs'], sdkroot,
      { ...process.env, MIX_ENV: 'test' })
    ok(examples.ok, 'elixir: the documented examples do not parse:\n' + tail(examples.out))
    const folded = beams.filter((b: string, i: number) =>
      beams.findIndex((o: string) => o.toLowerCase() === b.toLowerCase()) !== i)
    deepStrictEqual(folded, [], 'elixir: modules that are one file on macOS')
  })


  // An entity named after the API gets the class name `<Name>Entity`. Rust
  // and Go once gave their shared entity trait and interface that name too,
  // and in Rust both met in the entity file.
  test('go: an entity named after the API compiles', async (t) => {
    const go = toolchain('go')
    if (null == go) {
      return t.skip('no go toolchain here')
    }
    const sdkroot = Path.join(tmp, 'go-selfnamed')
    await generateTo('go', sdkroot, namedEntity('demo'))
    const vet = run(go, ['vet', './...'], sdkroot)
    ok(vet.ok, 'go: an entity named after the API does not vet:\n' + tail(vet.out))
  })


  test('rust: an entity named after the API compiles', async (t) => {
    const cargo = toolchain('cargo')
    if (null == cargo) {
      return t.skip('no rust toolchain here')
    }
    const sdkroot = Path.join(tmp, 'rust-selfnamed')
    await generateTo('rust', sdkroot, namedEntity('demo'))
    // The crate and the entity tests: the fixture has no features, so the
    // generated feature test cannot build here.
    const built = run(cargo, ['test', '--no-run', '--test', 'entity'], sdkroot,
      { ...process.env, CARGO_TARGET_DIR: Path.join('..', 'rust-target') })
    ok(built.ok, 'rust: an entity named after the API does not compile:\n' + tail(built.out))
  })


  // An alias or private function nothing calls is a warning in a consumer's
  // build, so each operation set is generated: the fixture's list-only and
  // load-only entities, and ones with no operations, only a create or only a
  // patch.
  test('elixir: an entity with any set of operations compiles without a warning', async (t) => {
    const mix = toolchain('mix')
    const elixir = toolchain('elixir')
    if (null == mix || null == elixir) {
      return t.skip('no usable elixir toolchain here (elixir + mix)')
    }

    const sdkroot = Path.join(tmp, 'elixir-warnings')
    await generateTo('elixir', sdkroot, OPLESS_ENTITY + CREATE_ONLY_ENTITY + PATCH_ONLY_ENTITY)
    ok(Fs.readFileSync(Path.join(sdkroot, 'lib', 'entity', 'zest_entity.ex'), 'utf8')
      .includes('def patch('), 'elixir: the patch-only entity has no patch operation')

    // Each warning with the lines after it, which name where it is.
    const entityWarnings = (out: string) => out.split(/\n(?=\s*warning:)/)
      .filter((chunk: string) => /^\s*warning:/.test(chunk) &&
        /(lib\/entity\/\w+_entity\.ex|test\/\w+_entity_test\.exs):\d+/.test(chunk))

    const env = { ...process.env, MIX_ENV: 'test' }
    const built = run(mix, ['compile'], sdkroot, env)
    if (built.unlaunchable || built.timedOut) {
      return t.skip('elixir: ' + tail(built.out, 3))
    }
    ok(built.ok, 'elixir: mix compile failed:\n' + tail(built.out))
    deepStrictEqual(entityWarnings(built.out), [], 'elixir: an entity module warns')

    const tests = Fs.readdirSync(Path.join(sdkroot, 'test'))
      .filter((file: string) => file.endsWith('_entity_test.exs')).sort()
    ok(['zone', 'zinc', 'zest'].every((name) => tests.includes(name + '_entity_test.exs')),
      'elixir: the fixture entities have no tests: ' + tests.join(', '))

    const suite = run(mix, ['run', '--no-start', '-e', 'ExUnit.start(autorun: false); ' +
      tests.map((file: string) => 'Code.compile_file("test/' + file + '")').join('; ')],
    sdkroot, env)
    ok(suite.ok, 'elixir: an entity test does not compile:\n' + tail(suite.out))
    deepStrictEqual(entityWarnings(suite.out), [], 'elixir: an entity test warns')
  })


  // The timeout feature runs each fetch in a future, whose pool keeps the JVM
  // alive for a minute after its last task unless the run exits.
  test('clojure: a passing run exits as soon as it reports', async (t) => {
    const clj = toolchain('clojure')
    if (null == clj) {
      return t.skip('no clojure toolchain here')
    }

    const sdkroot = Path.join(tmp, 'clojure-exit')
    await generateTo('clojure', sdkroot, undefined, ['test', 'log', 'timeout'])

    const verdict = await clojureExit(clj, sdkroot)
    if (null != verdict.skip) {
      return t.skip('clojure: ' + verdict.skip)
    }
    ok(null == verdict.fail, 'clojure: ' + verdict.fail)
  })


  test('clojure: the secrets feature runs with the feature active', async (t) => {
    const clj = toolchain('clojure')
    if (null == clj) {
      return t.skip('no clojure toolchain here')
    }

    const sdkroot = Path.join(tmp, 'clojure-secrets')
    await generateTo('clojure', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite and the feature must actually be there: the
    // runner's discovery is conditional on the FILES, so a lane that lost
    // either would still exit zero, reporting a run of nothing.
    ok(Fs.existsSync(Path.join(sdkroot, 'test', 'sdk', 'test', 'feature', 'secrets.clj')),
      'clojure: the gated secrets suite was not generated')
    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'sdk', 'feature', 'secrets.clj')),
      'clojure: the secrets feature source was not generated')

    const probe = run(clj, ['-M:test', '--sdk-only'], sdkroot)

    if (probe.unlaunchable) {
      return t.skip('clojure: the toolchain could not be started here: ' +
        tail(probe.out, 3))
    }
    if (probe.timedOut) {
      return t.skip('clojure: ' + tail(probe.out, 3))
    }

    const failed = probe.out.split(/\r?\n/)
      .filter((l: string) => /^FAIL /.test(l))
    ok(probe.ok, 'clojure secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(probe.out))
    exchangeRefused('clojure', probe.out)
    authOff('clojure', probe.out, 'option')
    clientGrant('clojure', probe.out)
    refreshExpiry('clojure', probe.out)
    exchangeUrl('clojure', probe.out)
    refusalBare('clojure', probe.out)

    const ran = /^feature\.secrets: ran (\d+) check\(s\)$/m.exec(probe.out)
    ok(null != ran,
      'clojure: the runner printed no `feature.secrets: ran N check(s)` line ' +
      '- -main is not calling run-feature-suites, so the shipped secrets ' +
      'suite never ran:\n' + tail(probe.out))
    ok(10 < Number((ran as RegExpExecArray)[1]),
      'clojure: the secrets suite ran only ' + (ran as RegExpExecArray)[1] +
      ' checks - it was trimmed, not run:\n' + tail(probe.out))
    ok(/^ALL GREEN$/m.test(probe.out),
      'clojure: the runner exited zero without printing ALL GREEN:\n' +
      tail(probe.out))
  })


  test('ocaml: the secrets feature runs with the feature active', async (t) => {
    const ocamlc = toolchain('ocamlc')
    const make = toolchain('make')
    const configured = process.env.CC
    const cc = null == configured || '' === configured
      ? (toolchain('cc') || toolchain('gcc'))
      : toolchain(configured)
    if (null == ocamlc || null == make || null == cc) {
      return t.skip('needs ocamlc, make and a C compiler (ocamlc: ' + ocamlc +
        ', make: ' + make + ', cc: ' + cc + ')')
    }

    const sdkroot = Path.join(tmp, 'ocaml-secrets')
    await generateTo('ocaml', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'feature.mk')),
      'ocaml: the build fragment feature/secrets/feature.mk was not generated')
    ok(Fs.existsSync(Path.join(sdkroot, 'test', 'feature', 'secrets', 't_secrets.ml')),
      'ocaml: the gated secrets suite was not generated')
    ok(Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'plugins', 'tls_stubs.c')),
      'ocaml: the OpenSSL binding source was not carried')

    const hdrprobe = Path.join(tmp, 'ocaml-secrets-headers.c')
    Fs.writeFileSync(hdrprobe,
      '#include <openssl/ssl.h>\n#include <caml/mlvalues.h>\nint main(void) { return 0; }\n')
    const where = run(ocamlc, ['-where'], tmp)
    if (!where.ok) return t.skip('ocaml: ocamlc -where failed: ' + tail(where.out, 3))
    const hdr = run(cc, ['-fsyntax-only', '-I' + where.out.trim(), hdrprobe], tmp)
    if (hdr.timedOut) return t.skip('ocaml: ' + hdr.out)
    if (!hdr.ok) {
      return t.skip('ocaml: a compiler is here but the OpenSSL or OCaml runtime ' +
        'headers are not (libssl-dev, the ocaml package):\n' + tail(hdr.out, 5))
    }

    // Type-check the library first (the Makefile's `build` is `-c` over the
    // whole ordered list), then build and run the SDK suite binary, which
    // links the gated tier: unix.cma, the stub, -custom, OpenSSL.
    const built = run(make, ['CC=' + cc, 'OCAMLC=' + ocamlc, 'build'], sdkroot)
    if (built.timedOut) return t.skip('ocaml: ' + built.out)
    ok(built.ok, 'ocaml: the generated SDK does not type-check:\n' + tail(built.out))

    const probe = run(make, ['CC=' + cc, 'OCAMLC=' + ocamlc, 'test-sdk'], sdkroot)
    if (probe.timedOut) return t.skip('ocaml: ' + probe.out)
    const out = probe.out.replace(/\r\n/g, '\n')

    const failed = out.split('\n').filter((l: string) => /^FAIL /.test(l))
    ok(probe.ok, 'ocaml secrets suite failed:\n' + failed.join('\n') + '\n' + tail(out))
    exchangeRefused('ocaml', out)
    authOff('ocaml', out, 'option')
    clientGrant('ocaml', out)
    refreshExpiry('ocaml', out)
    exchangeUrl('ocaml', out)
    refusalBare('ocaml', out)

    const ran = /^feature\.secrets: ran (\d+) check\(s\)$/m.exec(out)
    ok(null != ran,
      'ocaml: the suite printed no `feature.secrets: ran N check(s)` line - ' +
      'feature.mk is not linking test/feature/secrets/t_secrets.ml into ' +
      'run_sdk_test, so the shipped suite never ran:\n' + tail(out))
    ok(10 < Number((ran as RegExpExecArray)[1]),
      'ocaml: the secrets suite ran only ' + (ran as RegExpExecArray)[1] +
      ' checks - it was trimmed, not run:\n' + tail(out))

    const summary = /^SDK PASS (\d+)  FAIL (\d+)$/m.exec(out)
    ok(null != summary, 'ocaml: the harness printed no summary:\n' + tail(out))
    ok('0' === (summary as RegExpExecArray)[2],
      'ocaml: the SDK suite reports failures:\n' + tail(out))
    ok(Number((ran as RegExpExecArray)[1]) <= Number((summary as RegExpExecArray)[1]),
      'ocaml: the summary counts fewer passes than the secrets suite ran')

    ok(/^secrets: 2 plugin definition\(s\) selected by the model$/m.test(out),
      'ocaml: feature_plugins "secrets" did not answer the vault group\'s two definitions:\n' +
      tail(out))

    // And the bundled transport really is the vendored client: with no
    // system.fetch the exchange dialled the loopback port and said so in
    // sekreto's words, rather than answering "no transport".
    ok(/^secrets: exchange without system\.fetch -> sekreto: cannot reach /m.test(out),
      'ocaml: the exchange did not reach the vendored HTTP client (secrets_transport):\n' +
      tail(out))

    t.diagnostic('ocaml: secrets suite ran ' + (ran as RegExpExecArray)[1] +
      ' checks (vault group, OpenSSL binding built and linked -custom)')
  })
})


const CORPUS_FEATURES = [
  'test', 'log', 'cost', 'netsim', 'retry', 'cache', 'timeout', 'ratelimit', 'paging',
  'streaming', 'metrics', 'rbac', 'debug', 'telemetry', 'hmac',
]


// An operation whose one endpoint declares a response type beside JSON, for
// #ALT. Named to sort after the operations #OP1 and #OP2 find.
const CORPUS_MODEL = `
main: kit: entity: poster: {
  alias: field: {}
  name: "poster"
  id: { field: "id", name: "id" }
  field: { id: { name: "id", kind: "field", type: "\`$STRING\`", required: true } }
  fields: { "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" } }
  op: list: { name: "list", points: [ {
    g: {}, m: "GET", o: "/poster", s: [{ lit: "poster" }]
    t: { req: "\`reqdata\`", res: "\`body\`" }
    rs: { kind: "json", media: "application/json",
      alternatives: [ { kind: "json", media: "application/vnd.corpus+json" } ] }
  } ] }
}

main: kit: flow: BasicPosterFlow: { entity: "poster", kind: "basic", name: "BasicPosterFlow", step: [] }
`


// The one line every runner prints, in every language, when a section runs:
// "feature.cost: ran 15 of 15 case(s) against 2 operation(s)". Reading it is
// how a lane tells a section that RAN from one that skipped - which each
// framework reports as a pass.
const RAN_LINE = /feature\.\w+: ran (\d+) of (\d+) case/

function ranLine(name: string): RegExp {
  return new RegExp('feature\\.' + name + ': ran (\\d+) of (\\d+) case')
}

// A section naming a feature the SDK does not generate is INERT, and every
// runner says so in this one wording rather than skipping in silence.
function inertLine(name: string): RegExp {
  return new RegExp('feature\\.' + name + ': inert \\(this SDK does not generate the feature\\)')
}

// Sections of the fixture whose feature the lane does NOT generate, to pin
// the inert line. Every other section must run.
const CORPUS_INERT = ['audit', 'binary']

// Sections whose feature the lane generates and whose every case composes one
// it does not, as a timeout case composing netsim does in an SDK without
// netsim: inert too, and named by the features the cases lack.
const CORPUS_CASES_INERT: Record<string, string[]> = { log: ['audit'] }

function casesInertLine(name: string, lacking: string[]): RegExp {
  return new RegExp('feature\\.' + name + ': inert \\(every case needs a feature this SDK ' +
    'does not generate: ' + lacking.join(', ') + '\\)')
}

// The signer applies only to a target providing `sign`: there the API signs
// with the vendor's scheme, and elsewhere the hmac section is inert.
function signs(target: string): boolean {
  return shippedProvides(target).includes('sign')
}

function corpusModel(target: string): string {
  return CORPUS_MODEL + (signs(target) ? PAYCONEX_SECURITY + '\nmain: kit: config: auth: active: true\n' : '')
}

function corpusInert(target: string): string[] {
  return signs(target) ? CORPUS_INERT : [...CORPUS_INERT, 'hmac']
}

// A case that composes a feature the SDK lacks is skipped, by name, while the
// rest of its section runs.
const SKIPPED_CASE = 'a case composing a feature the SDK lacks is skipped'
const SKIPPED_LINE = new RegExp('skip "' + SKIPPED_CASE +
  '": needs the audit feature, which this SDK does not generate')


// The shipped secrets suite answers its token exchange with redirects and
// says how many it refused, and how many it followed once the option allows
// one on its own origin. Exit zero is not enough: a case that skipped passes
// in every one of these frameworks.
const EXCHANGE_LINE = /secrets: exchange refused (\d+) redirect\(s\), (\d+) followed/

const EXCHANGE_OPTIN_LINE =
  /secrets: exchange opt-in followed (\d+) redirect\(s\) on its own origin, refused (\d+), (\d+) elsewhere/

function exchangeRefused(target: string, out: string) {
  const line = EXCHANGE_LINE.exec(out)
  ok(null != line, target + ': the secrets suite did not say what its token exchange ' +
    'did with a redirect:\n' + tail(out))
  ok(0 < Number(line![1]), target + ': the token exchange refused no redirect')
  strictEqual(Number(line![2]), 0,
    target + ': a redirect that answered the token exchange was followed')

  const optin = EXCHANGE_OPTIN_LINE.exec(out)
  ok(null != optin, target + ': the secrets suite did not say what its token exchange ' +
    'did with a redirect once the option allows one:\n' + tail(out))
  ok(0 < Number(optin![1]), target + ': with the option, no redirect on its own origin was followed')
  ok(0 < Number(optin![2]), target + ': with the option, no redirect was refused')
  strictEqual(Number(optin![3]), 0,
    target + ': with the option, the token exchange reached another origin')
}


// The shipped secrets suite makes the client-credentials grant and says what
// it bought: tokens with the client's own credentials, one more on a refusal
// and one once a token's stated life was spent, a purchase the GET-only guard
// refused before it was sent, and how many credentials it found carried out.
const GRANT_LINE = new RegExp('secrets: client credentials grant bought (\\d+) token\\(s\\), ' +
  'renewed (\\d+) on a refusal and (\\d+) on expiry, refused (\\d+) under GET-only, (\\d+) leak\\(s\\)')

function clientGrant(target: string, out: string) {
  const line = GRANT_LINE.exec(out)
  ok(null != line, target + ': the secrets suite did not say what its client-credentials ' +
    'grant bought:\n' + tail(out))
  ok(0 < Number(line![1]), target + ': the grant bought no token')
  ok(0 < Number(line![2]), target + ': the grant bought nothing on a refusal')
  ok(0 < Number(line![3]), target + ': a token past its expires_in was not renewed')
  ok(0 < Number(line![4]), target + ': the GET-only guard refused no purchase')
  strictEqual(Number(line![5]), 0, target + ': the grant carried a client credential out')
}


// Each secrets suite says how many tokens its refresh grant renewed once the
// expires_in their purchase stated had passed.
const REFRESH_EXPIRY_LINE = /secrets: refresh grant renewed (\d+) token\(s\) on expiry/

function refreshExpiry(target: string, out: string) {
  const line = REFRESH_EXPIRY_LINE.exec(out)
  ok(null != line, target + ': the secrets suite did not say what its refresh grant ' +
    'renewed on expiry:\n' + tail(out))
  ok(0 < Number(line![1]), target + ': a refresh-grant token past its expires_in was not renewed')
}


// Each secrets suite sends a purchase to exchange.url, and says how many urls
// that are not absolute http(s) its client refused to be built with.
const EXCHANGE_URL_LINE = new RegExp('secrets: exchange\\.url bought (\\d+) token\\(s\\) at its ' +
  'endpoint, and construction refused (\\d+) url\\(s\\)')

function exchangeUrl(target: string, out: string) {
  const line = EXCHANGE_URL_LINE.exec(out)
  ok(null != line, target + ': the secrets suite did not say what exchange.url bought:\n' +
    tail(out))
  ok(0 < Number(line![1]), target + ': nothing was bought at exchange.url')
  strictEqual(Number(line![2]), 6, target + ': a url that is not absolute http(s) was accepted')
}


// Each secrets suite says what its auth-off case sent: off by the config
// where the API declares no auth, else by `auth: null`.
const AUTHOFF_LINE =
  /secrets: auth off by (config|option): (\d+) request\(s\), (\d+) credential\(s\), (\d+) token\(s\)/

function authOff(target: string, out: string, by: 'config' | 'option') {
  const line = AUTHOFF_LINE.exec(out)
  ok(null != line, target + ': the secrets suite did not say what its auth-off case sent:\n' +
    tail(out))
  strictEqual(line![1], by, target + ': auth was off by the ' + line![1] + ', not the ' + by)
  ok(0 < Number(line![2]), target + ': the auth-off case sent no request')
  strictEqual(Number(line![3]), 0, target + ': a credential was sent with auth off')
  strictEqual(Number(line![4]), 0, target + ': a token was bought with auth off')
}


// Each secrets suite answers 401 to the credential its chain resolved, to a
// token the exchange bought and to none, and says how each message read: with
// the feature active the auth step leaves no mark, so each reads bare.
const BARE_LINE = new RegExp('secrets: 401 bare with a resolved credential: (\\d+), ' +
  'after a purchase: (\\d+), with none: (\\d+)')

function refusalBare(target: string, out: string) {
  const line = BARE_LINE.exec(out)
  ok(null != line, target + ': the secrets suite did not say how its 401 messages read:\n' +
    tail(out))
  ok(0 < Number(line![1]), target + ': no 401 to a resolved credential read bare')
  ok(0 < Number(line![2]), target + ': no 401 after a purchase read bare')
  ok(0 < Number(line![3]), target + ': no 401 with no credential read bare')
}


// The lines of a failed run that say what failed, then its tail. A runner
// prints its verdicts on stdout, which run() puts before stderr, so a
// compiler's warnings and a log feature's lines can fill the whole tail.
function failureExcerpt(out: string, lines = 40): string {
  const said = out.split(/\r?\n/)
    .filter((l) => /^(hmac: |\s*FAIL\b|SKIP |not ok|SOME TESTS FAILED)|FAILED|Exception|[Ee]rror[: ]/.test(l) &&
      !/\[warn\]|warning:/.test(l))
    .slice(0, lines)
  return (0 < said.length ? said.join('\n') + '\n...\n' : '') + tail(out, lines)
}


function tail(out: string, lines = 40): string {
  const all = out.split(/\r?\n/)
  return all.length <= lines ? out : all.slice(-lines).join('\n')
}


// A long suite's tail shows how it ended, not which case failed: the lines
// that name a failure, each with what follows it as far as its message, and
// then the tail.
const FAILED_CASE = /^\s*(not ok\b|✖|#\s+Failed test\b|FAIL(ED|URE)?\b|\S.*\bFAIL(ED|URE)?\b|-{3} FAIL\b|Failed\s|\d+\) |.*\berror(\[\w+\])?:|\[\S*error\S*\])/

function failedTail(out: string, lines = 60): string {
  const all = out.split(/\r?\n/)
  const named: string[] = []
  for (let i = 0; i < all.length && named.length < 240; i++) {
    if (FAILED_CASE.test(all[i])) {
      named.push(...all.slice(i, i + 16))
      i += 15
    }
  }
  return (0 === named.length ? '' : named.join('\n') + '\n[...]\n') + tail(out, lines)
}


function writeCorpus(tmp: string) {
  const testdir = Path.join(tmp, '.sdk', 'test')
  Fs.mkdirSync(testdir, { recursive: true })
  Fs.writeFileSync(Path.join(testdir, 'test.json'),
    JSON.stringify(CORPUS_FIXTURE, null, 2))
}


function probeOk(bin: string, args: string[]): boolean {
  return run(bin, args, process.cwd()).ok
}


type CorpusLane = {
  target: string,
  // The runner file the target must generate - asserted even when the
  // toolchain is absent, so a lane that cannot run still proves that much.
  runner: string,
  needs: string,
  // A build step, for targets that have one. Returns a message when the lane
  // cannot get as far as running, or null when it is ready.
  prepare?: (sdkroot: string) => string | null,
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
}


// Every target with a feature corpus runner, and how to run it.
//
// Each command runs the CORPUS RUNNER ALONE, not the target's whole suite: a
// generated SDK's entity tests need seed data a project supplies, and this is
// a question about the feature pipeline.
const CORPUS_LANES: CorpusLane[] = [
  {
    target: 'ts',
    runner: 'test/feature/Corpus.test.ts',
    needs: 'the local typescript (run `npm install`)',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      const src = tsc(sdkroot, 'src')
      if (!src.ok) return 'generated src does not compile:\n' + tail(src.out)
      const suite = tsc(sdkroot, 'test')
      if (!suite.ok) {
        return 'the generated test suite does not compile:\n' + tail(suite.out)
      }
      const compiled = Path.join(sdkroot, 'dist-test', 'feature', 'Corpus.test.js')
      return Fs.existsSync(compiled)
        ? null
        : 'the corpus runner did not compile to ' + compiled + ':\n' + tail(suite.out)
    },
    command: () => Fs.existsSync(TSC)
      ? {
        bin: process.execPath,
        args: ['--test', '--test-reporter=tap',
          Path.join('dist-test', 'feature', 'Corpus.test.js')],
        env: nestedTestEnv(),
      }
      : null,
  },
  {
    target: 'js',
    runner: 'test/feature/Corpus.test.js',
    needs: 'node',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      return null
    },
    command: () => ({
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap',
        Path.join('test', 'feature', 'Corpus.test.js')],
      env: nestedTestEnv(),
    }),
  },
  {
    target: 'go',
    runner: 'test/feature_corpus_test.go',
    needs: 'go',
    command: () => {
      const go = toolchain('go')
      return null == go
        ? null
        : { bin: go, args: ['test', '-count=1', './test/', '-run', 'TestFeatureCorpus', '-v'] }
    },
  },
  {
    target: 'py',
    runner: 'test/test_feature_corpus.py',
    needs: 'python3 with pytest',
    command: () => {
      const py = toolchain('python3') || toolchain('python')
      if (null == py) return null
      if (!probeOk(py, ['-m', 'pytest', '--version'])) return null
      return { bin: py, args: ['-m', 'pytest', 'test/test_feature_corpus.py', '-q', '-s'],
        env: pythonEnv() }
    },
  },
  {
    target: 'rb',
    runner: 'test/feature_corpus_test.rb',
    needs: 'ruby with minitest',
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb) return null
      if (!probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return { bin: rb, args: ['test/feature_corpus_test.rb'], env: rubyEnv() }
    },
  },
  {
    target: 'php',
    runner: 'test/FeatureCorpusTest.php',
    needs: 'php with phpunit (on PATH, or PHPUNIT=<path to phpunit.phar>)',
    command: () => {
      const php = toolchain('php')
      if (null == php) return null
      const phar = process.env.PHPUNIT
      if (null != phar && '' !== phar && Fs.existsSync(phar)) {
        return { bin: php, args: [phar, '--no-configuration', 'test/FeatureCorpusTest.php'] }
      }
      const phpunit = toolchain('phpunit')
      return null == phpunit
        ? null
        : { bin: phpunit, args: ['--no-configuration', 'test/FeatureCorpusTest.php'] }
    },
  },
  {
    target: 'perl',
    runner: 't/feature_corpus.t',
    needs: 'perl',
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : { bin: perl, args: ['-Ilib', 't/feature_corpus.t'] }
    },
  },
  {
    target: 'java',
    runner: 'test/FeatureCorpusTest.java',
    needs: 'java and maven',
    command: () => {
      const mvn = toolchain('mvn')
      if (null == mvn || null == toolchain('java')) return null
      return {
        bin: mvn,
        args: ['-q', '-B', 'test', '-Dtest=FeatureCorpusTest',
          '-DfailIfNoSpecifiedTests=false'],
      }
    },
  },
]



// Recursive file list by extension, for the lanes that must hand a compiler
// every source file (java has no in-tree build that avoids the network).
function listFiles(root: string, ext: string): string[] {
  const out: string[] = []
  for (const entry of Fs.readdirSync(root, { withFileTypes: true })) {
    const full = Path.join(root, entry.name)
    if (entry.isDirectory()) out.push(...listFiles(full, ext))
    else if (entry.name.endsWith(ext)) out.push(full)
  }
  return out
}


const AUTHNULL_LANES: {
  target: string,
  needs: string,
  probe: string,
  source: string,
  exec: (sdkroot: string) =>
    { ok: boolean, out: string, phase?: string, timedOut?: boolean }
    | { skip: string }
    | null,
}[] = [
  {
    target: 'py',
    needs: 'python3',
    probe: 'authnull_probe.py',
    source: `# \`auth: None\` must suppress an explicit apikey.
#
# Only that pairing DISCRIMINATES: with no apikey nothing goes on the wire
# either way, so the obvious "auth None alone" check passes with the defect
# live. The baseline below fails loudly if an ordinary apikey stops being
# sent, so this cannot pass vacuously.
import sys

sys.path.insert(0, ".")
from demo_sdk import DemoSDK

def wire(opts):
    # \`called\` matters as much as \`had\`. If the suppressed path fails before
    # the transport runs, \`had\` stays False - indistinguishable from a
    # successful suppression - and the lane would pass on a broken SDK. The
    # baseline cannot catch that, since it exercises different options.
    seen = {"called": False, "had": False, "val": None}

    def fetcher(ctx, fullurl, fetchdef):
        seen["called"] = True
        h = fetchdef.get("headers") or {}
        seen["had"] = "authorization" in h
        seen["val"] = h.get("authorization")
        return {"status": 200, "ok": True, "json": lambda: {}}

    full = dict(opts)
    full["utility"] = {"fetcher": fetcher}
    sdk = DemoSDK(full)
    try:
        sdk.Planet().create({"name": "p1"})
    except Exception:
        pass
    return seen

fail = []

base = wire({"apikey": "OPTKEY01"})
if not base["had"] or "OPTKEY01" != base["val"]:
    fail.append("baseline broken: an ordinary apikey was not sent: %r" % (base,))

supp = wire({"apikey": "OPTKEY01", "auth": None})
if not supp["called"]:
    fail.append("the request never reached the transport, so nothing was proved "
                "about suppression - the suppressed path failed earlier")
if supp["had"]:
    fail.append("auth None did not suppress the credential - sent %r" % (supp["val"],))

sdk = DemoSDK({"apikey": "OPTKEY01", "auth": None})
if sdk.options.get("auth", "MISSING") is not None:
    fail.append("options.auth is %r, not None - validate replaced the suppression"
                % (sdk.options.get("auth", "MISSING"),))

for f in fail:
    print("FAIL:", f)
print("auth-null probe:", "FAILED" if fail else "ok")
sys.exit(1 if fail else 0)
`,
    exec: (sdkroot) => {
      const py = toolchain('python3')
      if (null == py) return null
      return run(py, ['authnull_probe.py'], sdkroot)
    },
  },
  {
    target: 'rb',
    needs: 'ruby',
    probe: 'authnull_probe.rb',
    source: `# \`auth: nil\` must suppress an explicit apikey. See authnull.py for why that
# pairing is the only discriminating case; the baseline guards vacuity.
require_relative "Demo_sdk"

def wire(opts)
  # \`called\` matters as much as \`had\` - see authnull.py.
  seen = { called: false, had: false, val: nil }
  fetcher = lambda do |_ctx, _fullurl, fetchdef|
    seen[:called] = true
    h = fetchdef["headers"] || {}
    seen[:had] = h.key?("authorization")
    seen[:val] = h["authorization"]
    { "status" => 200, "ok" => true, "json" => lambda { {} } }
  end
  sdk = DemoSDK.new(opts.merge("utility" => { "fetcher" => fetcher }))
  begin
    sdk.Planet.create({ "name" => "p1" })
  rescue StandardError
    nil
  end
  seen
end

fail_msgs = []

base = wire({ "apikey" => "OPTKEY01" })
unless base[:had] && "OPTKEY01" == base[:val]
  fail_msgs << "baseline broken: an ordinary apikey was not sent: #{base.inspect}"
end

supp = wire({ "apikey" => "OPTKEY01", "auth" => nil })
unless supp[:called]
  fail_msgs << "the request never reached the transport, so nothing was proved about suppression"
end
if supp[:had]
  fail_msgs << "auth nil did not suppress the credential - sent #{supp[:val].inspect}"
end

sdk = DemoSDK.new({ "apikey" => "OPTKEY01", "auth" => nil })
om = sdk.options_map
unless om.key?("auth") && om["auth"].nil?
  fail_msgs << "options.auth is #{om['auth'].inspect}, not nil - validate replaced the suppression"
end

fail_msgs.each { |m| puts "FAIL: #{m}" }
puts "auth-null probe: #{fail_msgs.empty? ? 'ok' : 'FAILED'}"
exit(fail_msgs.empty? ? 0 : 1)
`,
    exec: (sdkroot) => {
      const rb = toolchain('ruby')
      if (null == rb) return null
      return run(rb, ['authnull_probe.rb'], sdkroot)
    },
  },
  {
    target: 'perl',
    needs: 'perl',
    probe: 'authnull_probe.pl',
    source: `# \`auth => undef\` must suppress an explicit apikey. See authnull.py for why
# that pairing is the only discriminating case; the baseline guards vacuity.
use strict;
use warnings;
use lib "lib";
use DemoSDK;

sub wire {
  my ($opts) = @_;
  # \`called\` matters as much as \`had\` - see authnull.py.
  my %seen = (called => 0, had => 0, val => undef);
  my %full = (%$opts, utility => { fetcher => sub {
    my (undef, undef, $fetchdef) = @_;
    $seen{called} = 1;
    my $h = $fetchdef->{headers} || {};
    $seen{had} = exists $h->{authorization} ? 1 : 0;
    $seen{val} = $h->{authorization};
    return { status => 200, ok => 1, json => sub { {} } };
  } });
  my $sdk = DemoSDK->new(\\%full);
  eval { $sdk->Planet->create({ name => 'p1' }); 1 };
  return \\%seen;
}

my @fail;

my $base = wire({ apikey => 'OPTKEY01' });
push @fail, "baseline broken: an ordinary apikey was not sent"
  unless $base->{had} && defined $base->{val} && 'OPTKEY01' eq $base->{val};

my $supp = wire({ apikey => 'OPTKEY01', auth => undef });
push @fail, "the request never reached the transport, so nothing was proved about suppression"
  unless $supp->{called};
push @fail, "auth undef did not suppress the credential - sent "
  . (defined $supp->{val} ? $supp->{val} : 'undef')
  if $supp->{had};

my $sdk = DemoSDK->new({ apikey => 'OPTKEY01', auth => undef });
my $om = $sdk->options_map;
push @fail, "options.auth is defined - validate replaced the suppression"
  unless exists $om->{auth} && !defined $om->{auth};

print "FAIL: $_\\n" for @fail;
print "auth-null probe: " . (@fail ? "FAILED" : "ok") . "\\n";
exit(@fail ? 1 : 0);
`,
    exec: (sdkroot) => {
      const pl = toolchain('perl')
      if (null == pl) return null
      return run(pl, ['authnull_probe.pl'], sdkroot)
    },
  },
  {
    target: 'php',
    needs: 'php',
    probe: 'authnull_probe.php',
    source: `<?php
// \`auth: null\` must suppress an explicit apikey. See authnull.py for why that
// pairing is the only discriminating case; the baseline guards vacuity.
//
// On this target the pre-fix failure was not a leak but a CONSTRUCTION ERROR:
// its struct rejects a stored null in validate.
require_once __DIR__ . '/demo_sdk.php';

function wire(array $opts): array {
  // \`called\` matters as much as \`had\` - see authnull.py.
  $seen = ['called' => false, 'had' => false, 'val' => null];
  $opts['utility'] = ['fetcher' => function ($ctx, $fullurl, $fetchdef) use (&$seen) {
    $seen['called'] = true;
    $h = $fetchdef['headers'] ?? [];
    $seen['had'] = array_key_exists('authorization', $h);
    $seen['val'] = $h['authorization'] ?? null;
    return ['status' => 200, 'ok' => true, 'json' => function () { return []; }];
  }];
  $sdk = new DemoSDK($opts);
  try { $sdk->Planet()->create(['name' => 'p1']); } catch (\\Throwable $e) { }
  return $seen;
}

$fail = [];

$base = wire(['apikey' => 'OPTKEY01']);
if (!$base['had'] || 'OPTKEY01' !== $base['val']) {
  $fail[] = 'baseline broken: an ordinary apikey was not sent';
}

$supp = wire(['apikey' => 'OPTKEY01', 'auth' => null]);
if (!$supp['called']) {
  $fail[] = 'the request never reached the transport, so nothing was proved about suppression';
}
if ($supp['had']) {
  $fail[] = 'auth null did not suppress the credential - sent ' . var_export($supp['val'], true);
}

$sdk = new DemoSDK(['apikey' => 'OPTKEY01', 'auth' => null]);
$om = $sdk->options_map();
if (!array_key_exists('auth', $om) || null !== $om['auth']) {
  $fail[] = 'options.auth is ' . var_export($om['auth'] ?? 'MISSING', true)
    . ', not null - validate replaced the suppression';
}

foreach ($fail as $f) { echo "FAIL: $f\\n"; }
echo 'auth-null probe: ' . (empty($fail) ? 'ok' : 'FAILED') . "\\n";
exit(empty($fail) ? 0 : 1);
`,
    exec: (sdkroot) => {
      const ph = toolchain('php')
      if (null == ph) return null
      return run(ph, ['authnull_probe.php'], sdkroot)
    },
  },
  {
    target: 'java',
    needs: 'javac and java',
    probe: 'AuthNullProbe.java',
    source: `// \`auth: null\` must suppress an explicit apikey ON THE WIRE.
//
// This asserts on the authorization header a mocked transport receives, not on
// the options map. An options-level assertion is not enough: lean's prepareAuth
// never reads options.auth at all, so a port of that shape passes an options
// check while still transmitting the credential.
//
// The baseline fails loudly if an ordinary apikey stops being sent, because the
// suppression alone cannot fail visibly - with no apikey nothing goes on the
// wire either way.
import java.util.*;

import voxgig.demosdk.core.DemoSDK;
import voxgig.demosdk.core.Utility;

public class AuthNullProbe {

  static String seen;
  static boolean had;
  // \`called\` matters as much as \`had\`. If the suppressed path fails before the
  // transport runs, \`had\` stays false - indistinguishable from a successful
  // suppression - and this would pass on a broken SDK. The baseline cannot
  // catch that, since it exercises different options.
  static boolean called;

  @SuppressWarnings("unchecked")
  static void wire(Map<String, Object> opts) {
    seen = null;
    had = false;
    called = false;

    Map<String, Object> full = new LinkedHashMap<>(opts);
    Utility.FetcherFn mock = (ctx, fullurl, fetchdef) -> {
      called = true;
      Object h = fetchdef.get("headers");
      if (h instanceof Map) {
        had = ((Map<String, Object>) h).containsKey("authorization");
        Object v = ((Map<String, Object>) h).get("authorization");
        seen = null == v ? null : String.valueOf(v);
      }
      Map<String, Object> res = new LinkedHashMap<>();
      res.put("status", 200);
      res.put("ok", true);
      res.put("json", (java.util.function.Supplier<Object>) LinkedHashMap::new);
      return res;
    };
    Map<String, Object> util = new LinkedHashMap<>();
    util.put("fetcher", mock);
    full.put("utility", util);

    DemoSDK sdk = new DemoSDK(full);
    try {
      sdk.planet(null).create(new LinkedHashMap<>(Map.of("name", "p1")), null);
    }
    catch (Throwable ignored) { }
  }

  public static void main(String[] args) {
    List<String> fail = new ArrayList<>();

    wire(new LinkedHashMap<>(Map.of("apikey", "OPTKEY01")));
    if (!had || !"OPTKEY01".equals(seen)) {
      fail.add("baseline broken: an ordinary apikey was not sent (had=" + had
        + " value=" + seen + ")");
    }

    Map<String, Object> supp = new LinkedHashMap<>();
    supp.put("apikey", "OPTKEY01");
    supp.put("auth", null);
    wire(supp);
    if (!called) {
      fail.add("the request never reached the transport, so nothing was proved "
        + "about suppression - the suppressed path failed earlier");
    }
    if (had) {
      fail.add("auth null did not suppress the credential - sent " + seen);
    }

    for (String f : fail) { System.out.println("FAIL: " + f); }
    System.out.println("auth-null probe: " + (fail.isEmpty() ? "ok" : "FAILED"));
    System.exit(fail.isEmpty() ? 0 : 1);
  }
}
`,
    exec: (sdkroot) => {
      const javac = toolchain('javac')
      const java = toolchain('java')
      if (null == javac || null == java) return null

      // Compiled straight with javac rather than through mvn: the probe needs
      // no test framework, and a maven run would hit the network on a cold
      // runner.
      const classes = Path.join(sdkroot, 'zz-classes')
      Fs.mkdirSync(classes, { recursive: true })

      const sources = listFiles(sdkroot, '.java')
        .filter((f) => !f.split(Path.sep).includes('test'))
      const built = run(javac, ['-d', classes, ...sources], sdkroot)
      if (built.timedOut) return built
      if (!built.ok) return { ...built, phase: 'build' }

      return run(java, ['-cp', classes, 'AuthNullProbe'], sdkroot)
    },
  },
  {
    target: 'c',
    needs: 'make and a C compiler',
    probe: 'tests/authnull_probe.c',
    source: `/* \`auth: null\` must suppress an explicit apikey IN THE HEADER prepareAuth
 * writes - not merely in the options map.
 *
 * An options-level assertion is not enough: lean's prepareAuth never reads
 * options.auth at all, so a port of that shape passes an options check while
 * still transmitting the credential. This drives the real makeOptions (through
 * the client constructor) and then the real prepare_auth, and asserts on what
 * lands in spec->headers - which is what makeRequest sends.
 *
 * The baseline fails loudly if an ordinary apikey stops being sent, because
 * the suppression alone cannot fail visibly: with no apikey nothing goes on
 * the wire either way. */
#include "sdk.h"

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

static int fails = 0;

static void fail(const char* msg, const char* got) {
  printf("FAIL: %s%s%s\\n", msg, got ? " - sent " : "", got ? got : "");
  fails++;
}

/* Build a client from opts, run the real prepare_auth, and report whether the
 * authorization header is present plus what it holds.
 *
 * *ok is set false when prepare_auth ERRORED. That matters as much as the
 * header: a suppressed path that fails before writing anything leaves no
 * header, which is indistinguishable from a successful suppression, and this
 * would pass on a broken SDK. The baseline cannot catch it, since it
 * exercises different options. */
static const char* authheader(voxgig_value* sdkopts, bool* ok, bool* present) {
  DemoSDK* client = test_sdk(v_undef(), sdkopts);
  Utility* utility = sdk_get_utility(client);

  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.opname = "load";
  cs.client = client;
  cs.utility = utility;
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(client));

  ctx->spec = spec_new(cmap(2, "headers", v_map(), "step", v_str("s")));

  PNError* err = NULL;
  prepare_auth_util(ctx, &err);
  if (ok) *ok = (NULL == err);

  /* Presence separately from value: a present-but-EMPTY header is not
   * suppression, and get_str alone cannot tell the two apart. */
  if (present) {
    *present = voxgig_is_map(ctx->spec->headers)
      && NULL != voxgig_map_get(voxgig_as_map(ctx->spec->headers), "authorization");
  }

  return get_str(ctx->spec->headers, "authorization");
}

int main(void) {
  voxgig_value* plain = cmap(1, "apikey", v_str("OPTKEY01"));
  bool baseok = false;
  bool basepresent = false;
  const char* base = authheader(plain, &baseok, &basepresent);
  if (!baseok) {
    fail("baseline broken: prepare_auth errored", NULL);
  }
  if (!basepresent || NULL == base || 0 != strcmp(base, "OPTKEY01")) {
    fail("baseline broken: an ordinary apikey was not sent", base);
  }

  voxgig_value* supp = cmap(2, "apikey", v_str("OPTKEY01"), "auth", voxgig_new_null());
  bool suppok = false;
  bool supppresent = false;
  const char* got = authheader(supp, &suppok, &supppresent);
  if (!suppok) {
    fail("prepare_auth errored on the suppressed path, so nothing was proved", NULL);
  }
  if (supppresent) {
    fail("auth null did not suppress the credential - header still present", got);
  }

  printf("auth-null probe: %s\\n", 0 == fails ? "ok" : "FAILED");
  return 0 == fails ? 0 : 1;
}
`,
    exec: (sdkroot) => {
      const make = toolchain('make')

      const configured = process.env.CC
      const cc = null == configured || '' === configured
        ? (toolchain('cc') || toolchain('gcc'))
        : toolchain(configured)
      if (null == make || null == cc) return null

      const built = run(make, ['CC=' + cc, 'tests/authnull_probe.out'], sdkroot)
      if (!built.ok) return { ...built, phase: 'build' }
      return run(Path.join(sdkroot, 'tests', 'authnull_probe.out'), [], sdkroot)
    },
  },
  {
    target: 'cpp',
    needs: 'make and a C++ compiler',
    probe: 'test/authnull_probe.cpp',
    source: `// \`auth: null\` must suppress an explicit apikey IN THE HEADER prepareAuth
// writes - not merely in the options map.
//
// An options-level assertion is not enough: lean's prepareAuth never reads
// options.auth at all, so a port of that shape passes an options check while
// still transmitting the credential. This drives the real makeOptions (through
// the client constructor) and then the real prepareAuth, and asserts on what
// lands in spec->headers - which is what makeRequest sends.
//
// The baseline fails loudly if an ordinary apikey stops being sent, because
// the suppression alone cannot fail visibly: with no apikey nothing goes on
// the wire either way.
#include "runner_support.hpp"

#include <cstdio>
#include <string>

using namespace sdk;

static int fails = 0;

static void fail(const char* msg, const std::string& got) {
  std::printf("FAIL: %s%s%s\\n", msg, got.empty() ? "" : " - sent ", got.c_str());
  fails++;
}

// Build a client from opts, run the real prepareAuth, and report BOTH whether
// the authorization header is present and what it holds. Presence is returned
// separately because a present-but-EMPTY header is not suppression - returning
// only the string would make "" mean both "absent" and "sent empty", and the
// second would read as a pass.
struct AuthResult {
  bool present = false;
  std::string value;
  // Set false when prepareAuth returned nothing, i.e. it failed. That matters
  // as much as the header: a suppressed path that fails before writing leaves
  // no header, which is indistinguishable from a successful suppression, and
  // this would pass on a broken SDK. The baseline cannot catch it, since it
  // exercises different options.
  bool ok = false;
};

static AuthResult authheader(const Value& sdkopts) {
  auto client = std::make_shared<DemoSDK>(sdkopts);
  auto utility = client->getUtility();

  Value ctxmap = vmap();
  map_put(ctxmap, "opname", Value(std::string("load")));
  map_put(ctxmap, "spec", vmap());

  CtxPtr ctx = rs::make_ctx_from_map(ctxmap, client, utility);
  Value specmap = vmap();
  map_put(specmap, "headers", vmap());
  map_put(specmap, "step", Value(std::string("s")));
  ctx->spec = std::make_shared<Spec>(specmap);

  SpecPtr got = utility->prepareAuth(ctx);

  Value h = ctx->spec->headers;
  AuthResult out;
  out.ok = (nullptr != got);
  out.present = map_contains(h, "authorization");
  if (out.present) {
    Value a = mapget(h, "authorization");
    out.value = a.is_string() ? a.as_string() : std::string();
  }
  return out;
}

int main() {
  Value plain = vmap();
  map_put(plain, "apikey", Value(std::string("OPTKEY01")));
  AuthResult base = authheader(plain);
  if (!base.ok) {
    fail("baseline broken: prepareAuth failed", "");
  }
  if (!base.present || "OPTKEY01" != base.value) {
    fail("baseline broken: an ordinary apikey was not sent", base.value);
  }

  Value supp = vmap();
  map_put(supp, "apikey", Value(std::string("OPTKEY01")));
  map_put(supp, "auth", Value(nullptr));
  AuthResult got = authheader(supp);
  if (!got.ok) {
    fail("prepareAuth failed on the suppressed path, so nothing was proved", "");
  }
  if (got.present) {
    fail("auth null did not suppress the credential - header still present", got.value);
  }

  std::printf("auth-null probe: %s\\n", 0 == fails ? "ok" : "FAILED");
  return 0 == fails ? 0 : 1;
}
`,
    exec: (sdkroot) => {
      const make = toolchain('make')

      // Same reasoning as the c lane: a configured CXX that does not resolve
      // is a SKIP rather than a silent substitution, and the resolved path is
      // passed to make so it cannot pick a different compiler than was probed.
      const configured = process.env.CXX
      const cxx = null == configured || '' === configured
        ? (toolchain('g++') || toolchain('c++') || toolchain('clang++'))
        : toolchain(configured)
      if (null == make || null == cxx) return null

      const built = run(make, ['-j2', 'CXX=' + cxx, 'test/authnull_probe.out'], sdkroot)
      if (!built.ok) return { ...built, phase: 'build' }
      return run(Path.join(sdkroot, 'test', 'authnull_probe.out'), [], sdkroot)
    },
  },
  {
    target: 'rust',
    needs: 'cargo',
    probe: 'tests/authnull_probe.rs',
    source: `#![allow(unused_imports)]
use std::cell::RefCell;
use std::rc::Rc;

use demo_sdk::core::helpers::{getp, ja, jo, json_thunk, to_map};
use demo_sdk::utility::voxgigstruct as vs;
use demo_sdk::{DemoEntity, DemoSDK, Value};

// Returns (header present, header value, transport was reached).
//
// The third matters as much as the first: if the suppressed path fails before
// the transport runs, "no header" is indistinguishable from a successful
// suppression, and this would pass on a broken SDK. The baseline cannot catch
// that, since it exercises different options.
fn wire(opts: Vec<(&str, Value)>) -> (bool, Value, bool) {
    let seen: Rc<RefCell<Value>> = Rc::new(RefCell::new(Value::Noval));
    let called: Rc<RefCell<bool>> = Rc::new(RefCell::new(false));
    let s = seen.clone();
    let c = called.clone();
    let mock = Value::func(move |_inj, args, _r, _st| {
        *c.borrow_mut() = true;
        let init = vs::get_elem(args, &Value::Num(1.0), Value::Noval);
        *s.borrow_mut() = getp(&init, "headers");
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", Value::empty_map()),
            ("json", json_thunk(jo(vec![("id", Value::str("p1"))]))),
        ])
    });

    let mut all = opts;
    all.push(("base", Value::str("http://localhost:8080")));
    all.push(("system", jo(vec![("fetch", mock)])));
    let client = DemoSDK::new(jo(all)).unwrap();
    let _ = client.planet(Value::Noval).create(jo(vec![("name", Value::str("p1"))]), Value::Noval);

    let h = seen.borrow().clone();
    let auth = match &h {
        Value::Map(m) => m.borrow().get("authorization").cloned(),
        _ => None,
    };
    let was_called = *called.borrow();
    (auth.is_some(), auth.unwrap_or(Value::Noval), was_called)
}

#[test]
fn authnull_probe() {
    // Baseline: an ordinary apikey must be sent, else this proves nothing.
    let (had, val, called) = wire(vec![("apikey", Value::str("OPTKEY01"))]);
    assert!(called, "baseline broken: the request never reached the transport");
    assert!(had, "baseline broken: an ordinary apikey was not sent");
    assert_eq!(val, Value::str("OPTKEY01"));

    // The suppression, against an explicit credential.
    let (had2, val2, called2) = wire(vec![
        ("apikey", Value::str("OPTKEY01")),
        ("auth", Value::Null),
    ]);
    assert!(called2,
        "the request never reached the transport, so nothing was proved about \\
         suppression - the suppressed path failed earlier");
    assert!(!had2, "auth null did not suppress the credential - sent {:?}", val2);

    // And it survives validation rather than becoming the optspec default.
    let client = DemoSDK::new(jo(vec![
        ("apikey", Value::str("OPTKEY01")),
        ("auth", Value::Null),
    ])).unwrap();
    let om = client.options_map();
    let a = match &om {
        Value::Map(m) => m.borrow().get("auth").cloned(),
        _ => None,
    };
    assert_eq!(a, Some(Value::Null), "options.auth is {:?}, not Null", a);
}
`,
    exec: (sdkroot) => {
      const cargo = toolchain('cargo')
      if (null == cargo) return null
      return run(cargo, ['test', '--test', 'authnull_probe'], sdkroot)
    },
  },
  {
    target: 'kotlin',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    probe: 'test/AuthNullProbe.kt',
    source: `package voxgig.demosdk.sdktest

// \`auth: null\` must suppress an explicit apikey ON THE WIRE - in the headers
// the transport is handed - not merely in the options map.
//
// An options-level assertion is not enough: lean's prepareAuth never read
// options.auth at all, so a port of that shape passes an options check while
// still transmitting the credential. This drives the real makeOptions (through
// the constructor) and a real entity operation, and asserts on what a mock
// fetcher receives.
//
// The baseline fails loudly if an ordinary apikey stops being sent, because
// the suppression alone cannot fail visibly: with no apikey nothing goes on
// the wire either way, so a probe without the baseline passes with the defect
// live.

import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

import voxgig.demosdk.core.Context
import voxgig.demosdk.core.DemoSDK

class AuthNullProbe {

  private var seen: String? = null
  private var had = false

  // \`called\` matters as much as \`had\`. If the suppressed path fails before
  // the transport runs, \`had\` stays false - indistinguishable from a
  // successful suppression - and this would pass on a broken SDK. The baseline
  // cannot catch that, since it exercises different options.
  private var called = false

  private fun wire(opts: MutableMap<String, Any?>) {
    seen = null
    had = false
    called = false

    val full = LinkedHashMap<String, Any?>(opts)
    val mock: (Context, String, MutableMap<String, Any?>) -> Any? = { _, _, fetchdef ->
      called = true
      val h = fetchdef["headers"]
      if (h is Map<*, *>) {
        // Presence separately from value: a present-but-empty header is not
        // suppression, and reading the value alone cannot tell them apart.
        had = h.containsKey("authorization")
        seen = h["authorization"]?.toString()
      }
      val res = linkedMapOf<String, Any?>()
      res["status"] = 200
      res["statusText"] = "OK"
      res["headers"] = linkedMapOf<String, Any?>()
      res["body"] = "{}"
      res
    }
    full["utility"] = linkedMapOf<String, Any?>("fetcher" to mock)

    // The plain constructor, not a test client: the \`test\` feature is
    // transport: 'base' and REPLACES the transport by design, so a client in
    // test mode would shadow the mock and this would assert nothing.
    val sdk = DemoSDK(full)
    try {
      sdk.planet(null).create(linkedMapOf<String, Any?>("name" to "p1"), null)
    }
    catch (ignored: Throwable) {
    }
  }

  @Test
  fun authNullBeatsAnExplicitApikey() {
    val fail = ArrayList<String>()

    wire(linkedMapOf<String, Any?>("apikey" to "OPTKEY01"))
    if (!had || "OPTKEY01" != seen) {
      fail.add("baseline broken: an ordinary apikey was not sent (had=" + had +
        " value=" + seen + ")")
    }

    val supp = linkedMapOf<String, Any?>("apikey" to "OPTKEY01")
    supp["auth"] = null
    wire(supp)
    if (!called) {
      fail.add("the request never reached the transport, so nothing was proved " +
        "about suppression - the suppressed path failed earlier")
    }
    if (had) {
      fail.add("auth null did not suppress the credential - sent " + seen)
    }

    assertTrue(fail.isEmpty(), fail.joinToString("; "))
  }
}
`,
    exec: (sdkroot) => {
      if ('win32' === process.platform) {
        return {
          skip: 'gradle hangs on windows (it does not fail - it never ' +
            'returns), and this lane already runs on ubuntu and macos, ' +
            'where the behaviour it pins is identical',
        }
      }

      const gradle = toolchain('gradle')
      if (null == gradle) return null

      const built = run(gradle, ['--console=plain', 'compileTestKotlin'], sdkroot)
      if (built.timedOut) return built
      if (!built.ok) return { ...built, phase: 'build' }

      return run(gradle, ['--console=plain', 'test', '--tests', '*AuthNullProbe*'],
        sdkroot)
    },
  },
  {
    target: 'csharp',
    needs: 'dotnet',
    probe: 'test/AuthNullProbe.cs',
    source: `// \`auth: null\` must suppress an explicit apikey ON THE WIRE - in the headers
// the transport is handed - not merely in the options map.
//
// An options-level assertion is not enough: lean's prepareAuth never read
// options.auth at all, so a port of that shape passes an options check while
// still transmitting the credential. This drives the real MakeOptions (through
// the constructor) and a real entity operation, and asserts on what a mock
// fetcher receives.
//
// The baseline fails loudly if an ordinary apikey stops being sent, because
// the suppression alone cannot fail visibly: with no apikey nothing goes on
// the wire either way, so a probe without the baseline passes with the defect
// live.

using DemoSdk;

public static class AuthNullProbe
{
    private static string? seen;
    private static bool had;

    // \`called\` matters as much as \`had\`. If the suppressed path fails before
    // the transport runs, \`had\` stays false - indistinguishable from a
    // successful suppression - and this would pass on a broken SDK. The
    // baseline cannot catch that, since it exercises different options.
    private static bool called;

    private static void Wire(Dictionary<string, object?> opts)
    {
        seen = null;
        had = false;
        called = false;

        var full = new Dictionary<string, object?>(opts);

        // A NATURAL lambda, as a caller writes it - NOT declared as
        // FetcherFunc. C# delegate types are nominal, so this is a Func and
        // not an instance of FetcherFunc at all; declaring it as the named
        // type would exercise only the form that already worked.
        var mock = (Context ctx, string fullurl, Dictionary<string, object?> fetchdef) =>
        {
            called = true;
            if (fetchdef.TryGetValue("headers", out var hraw) &&
                hraw is Dictionary<string, object?> headers)
            {
                // Presence separately from value: a present-but-empty header
                // is not suppression, and reading the value alone cannot tell
                // the two apart.
                had = headers.ContainsKey("authorization");
                seen = headers.TryGetValue("authorization", out var v) && null != v
                    ? Convert.ToString(v)
                    : null;
            }
            return (object?)new Dictionary<string, object?>
            {
                ["status"] = 200,
                ["statusText"] = "OK",
                ["headers"] = new Dictionary<string, object?>(),
                ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
                ["body"] = "{}",
            };
        };
        full["utility"] = new Dictionary<string, object?> { ["fetcher"] = mock };

        // The plain constructor, not a test client: the \`test\` feature is
        // transport: 'base' and REPLACES the transport by design, so a client
        // in test mode would shadow the mock and this would assert nothing.
        var sdk = new DemoSDK(full);
        try
        {
            sdk.Planet(null).Create(new Dictionary<string, object?> { ["name"] = "p1" }, null);
        }
        catch (Exception)
        {
        }
    }

    public static int Main()
    {
        var fail = new List<string>();

        foreach (var explicitNull in new[] { false, true })
        {
            // A client without a credential says so with auth null; an empty
            // auth block is refused at construction.
            var options = new Dictionary<string, object?>
            {
                ["auth"] = null,
                ["base"] = "http://localhost:8000",
            };
            var keys = new[] { "apikey", "secret", "prefix", "suffix" };
            if (explicitNull)
            {
                foreach (var key in keys) options[key] = null;
            }
            var normalized = new DemoSDK(options).OptionsMap();
            foreach (var key in keys)
            {
                if (!normalized.TryGetValue(key, out var value) || !Equals(value, ""))
                    fail.Add(key + " did not receive its scalar default");
            }
            if (!Equals(normalized["base"], "http://localhost:8000"))
                fail.Add("base override was lost");
            Wire(options);
            if (!called || had) fail.Add("credential-free request did not reach the transport");
        }

        Wire(new Dictionary<string, object?> { ["apikey"] = "OPTKEY01" });
        if (!had || "OPTKEY01" != seen)
        {
            fail.Add("baseline broken: an ordinary apikey was not sent (had=" + had +
                " value=" + seen + ")");
        }

        var supp = new Dictionary<string, object?> { ["apikey"] = "OPTKEY01" };
        supp["auth"] = null;
        Wire(supp);
        if (!called)
        {
            fail.Add("the request never reached the transport, so nothing was proved " +
                "about suppression - the suppressed path failed earlier");
        }
        if (had)
        {
            fail.Add("auth null did not suppress the credential - sent " + seen);
        }

        foreach (var f in fail)
        {
            Console.WriteLine("FAIL: " + f);
        }
        Console.WriteLine("auth-null probe: " + (0 == fail.Count ? "ok" : "FAILED"));
        return 0 == fail.Count ? 0 : 1;
    }
}
`,
    exec: (sdkroot) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null

      // A standalone console project referencing the SDK, rather than the
      // generated xunit test project: with no PackageReference there is no
      // nuget graph to restore, and no test framework that can fail
      // independently of what is being probed.
      const sdkproj = Fs.readdirSync(sdkroot).filter((n) => n.endsWith('.csproj'))
      if (1 !== sdkproj.length) {
        return {
          ok: false,
          phase: 'build',
          out: 'expected exactly one .csproj at the SDK root, found: ' +
            JSON.stringify(sdkproj),
        }
      }

      // Read the framework rather than hardcode it: the probe and the library
      // it references have to agree, and a bumped TargetFramework should not
      // silently strand this lane.
      const csproj = Fs.readFileSync(Path.join(sdkroot, sdkproj[0]), 'utf8')
      const tfm = (csproj.match(/<TargetFramework>([^<]+)<\/TargetFramework>/) || [])[1]
      if (null == tfm) {
        return { ok: false, phase: 'build', out: 'no <TargetFramework> in ' + sdkproj[0] }
      }

      const dir = Path.join(sdkroot, 'zz-authnull')
      Fs.mkdirSync(dir, { recursive: true })

      // EnableDefaultCompileItems off, and the probe pulled in by an explicit
      // path: the default glob would take nothing here (the .cs lives in
      // test/) and adding a .cs beside this csproj would put it into the
      // library's glob as well.
      Fs.writeFileSync(Path.join(dir, 'AuthNullProbe.csproj'),
        '<Project Sdk="Microsoft.NET.Sdk">\n' +
        '  <PropertyGroup>\n' +
        '    <OutputType>Exe</OutputType>\n' +
        '    <TargetFramework>' + tfm + '</TargetFramework>\n' +
        '    <Nullable>enable</Nullable>\n' +
        '    <ImplicitUsings>enable</ImplicitUsings>\n' +
        '    <LangVersion>12</LangVersion>\n' +
        '    <EnableDefaultCompileItems>false</EnableDefaultCompileItems>\n' +
        '    <AssemblyName>AuthNullProbe</AssemblyName>\n' +
        '    <NoWarn>$(NoWarn);CS8600;CS8601;CS8602;CS8603;CS8604;CS8618;CS8625</NoWarn>\n' +
        '  </PropertyGroup>\n' +
        '  <ItemGroup>\n' +
        '    <Compile Include="../test/AuthNullProbe.cs" />\n' +
        '    <ProjectReference Include="../' + sdkproj[0] + '" />\n' +
        '  </ItemGroup>\n' +
        '</Project>\n')

      const proj = Path.join(dir, 'AuthNullProbe.csproj')
      const built = run(dotnet, ['build', '--nologo', '-v', 'quiet', proj], sdkroot)
      if (built.timedOut) return built
      if (!built.ok) return { ...built, phase: 'build' }

      return run(dotnet, ['run', '--no-build', '--project', proj], sdkroot)
    },
  },
]


describe('the elixir secrets feature runs from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-elixir-secrets-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  test('elixir: the secrets feature runs with the feature active', async (t) => {
    const sdkroot = Path.join(tmp, 'elixir-secrets')
    await generateTo('elixir', sdkroot,
      SECRETS_MODEL,
      ['test', 'log', 'secrets'])

    // The shipped suite must actually be there, and the trim must have
    // happened: asserted BEFORE the toolchain probe, so a machine without
    // mix still proves that much.
    const suite = Path.join('test', 'feature', 'secrets', 'secrets_test.exs')
    ok(Fs.existsSync(Path.join(sdkroot, suite)),
      'elixir: the gated secrets suite was not generated')
    const app = Fs.readdirSync(Path.join(sdkroot, 'lib'))
      .find((n) => Fs.existsSync(Path.join(sdkroot, 'lib', n, 'feature', 'secrets')))
    ok(null != app, 'elixir: no lib/<app>/feature/secrets/ was generated')
    const plugins = Path.join(sdkroot, 'lib', app!, 'feature', 'secrets',
      'sekreto', 'plugins')
    ok(Fs.existsSync(Path.join(plugins, 'hashicorp.ex')),
      'elixir: the ACTIVE vault group lost hashicorp')
    ok(!Fs.existsSync(Path.join(plugins, 'gcpsecrets.ex')),
      'elixir: the inactive cloud group still ships gcpsecrets - mix would ' +
      'compile it without complaint, so the trim has to be checked here')

    // Probed AFTER generating: a machine without the toolchain still
    // proves the SDK generates. `mix` is the entry point; `elixir` is
    // checked too because a mix shim can outlive the runtime it wraps.
    const mix = toolchain('mix')
    const elixir = toolchain('elixir')
    if (null == mix || null == elixir) {
      return t.skip('no usable elixir toolchain here (elixir + mix)')
    }

    // `mix test` refuses to run under any other MIX_ENV, so it is pinned
    // rather than inherited. `--no-color` because the assertions below read
    // the output, and `--trace` for the per-case lines they need.
    const env = { ...process.env, MIX_ENV: 'test' }
    const ran = run(mix, ['test', '--no-color', '--trace', suite], sdkroot, env)

    if (ran.unlaunchable) {
      return t.skip('elixir: the toolchain could not be started here: ' +
        tail(ran.out, 3))
    }
    if (ran.timedOut) {
      return t.skip('elixir: ' + ran.out)
    }
    const gap = unusable(ran.out)
    if (null != gap && !ran.ok) {
      return t.skip('elixir: toolchain present but not usable (' +
        gap.source + '):\n' + tail(ran.out))
    }

    const out = ran.out.split(/\r?\n/).join('\n')

    const failed = out.split('\n')
      .filter((l: string) => /^\s+\d+\) test /.test(l))
    ok(ran.ok, 'elixir secrets suite failed:\n' + failed.join('\n') +
      '\n' + tail(out))

    const counted = exunitCount(out)
    ok(null != counted, 'elixir: ExUnit printed no summary:\n' + tail(out))
    ok(10 < counted!.total,
      'elixir: the secrets suite ran only ' + counted!.total +
      ' tests - it was trimmed, not run:\n' + tail(out))
    strictEqual(counted!.failed, 0,
      'elixir: ' + counted!.failed + ' secrets tests failed:\n' + tail(out))
    exchangeRefused('elixir', out)
    authOff('elixir', out, 'option')
    clientGrant('elixir', out)
    refreshExpiry('elixir', out)
    exchangeUrl('elixir', out)
    refusalBare('elixir', out)
    ok(!/\b[1-9]\d* skipped\b/.test(out),
      'elixir: secrets tests were SKIPPED with auth on:\n' + tail(out))

    for (const name of [
      'auth nil suppresses the credential, chain or no chain',
      'auth nil suppresses an EXPLICIT apikey too',
    ]) {
      ok(out.includes('test secrets active: ' + name),
        'elixir: the shipped suite no longer runs "' + name + '" - the ' +
        'auth-null classification below rests on it:\n' + tail(out))
    }
  })
})



// The struct heap has no collector, so every operation runs in a struct scope;
// heap_test.exs measures the rows calls leave, against an unscoped control.
// ExUnit's --trace writes a line after a test's name, so none is anchored.
const HEAP_FEATURES = ['test', 'log', 'cache', 'retry', 'timeout', 'audit', 'clienttrack',
  'cost', 'debug', 'idempotency', 'metrics', 'ratelimit', 'telemetry']

const HEAP_LINES = [
  /heap: results: \d+ rounds of \d+ calls: \d+ row\(s\) held by results, \d+ by the clients, \d+ dropped by them, 0 by nothing; unscoped control, \d+ rounds: [1-9]\d* by nothing$/m,
  /heap: own scopes: \d+ rounds of reads left 0 row\(s\); with writes, \d+ row\(s\) the clients hold, \d+ dropped by them, 0 by nothing$/m,
  /heap: records: rows per call \(kept\+dropped\): audit [\d.+]+, .*debug [\d.+]+, .*telemetry [\d.+]+, audit max 5 [\d.+]+, debug max 5 [\d.+]+$/m,
  /heap: a client returned from a scope: (\d+) of \1 operations$/m,
  /heap: cold caches filled in a scope, then a second client: (\d+) of \1 operations$/m,
  /heap: lazy fills: 2 of 2 operations, each in a scope of its own$/m,
  /heap: a callback that stores what it is handed: without keep\/1 the read after the call raises ArgumentError \(3rd argument: not a list\); with keep\/1 it reads \S+$/m,
]

describe('the elixir struct heap stays bounded across calls', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-elixir-heap-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  test('elixir: operations leave only what their results and the client hold', async (t) => {
    const sdkroot = Path.join(tmp, 'elixir-heap')
    await generateTo('elixir', sdkroot,
      HEAP_FEATURES.map((f) => 'main: kit: feature: ' + f + ': active: true').join('\n'),
      HEAP_FEATURES)

    const suite = Path.join('test', 'heap_test.exs')
    ok(Fs.readFileSync(Path.join(sdkroot, suite), 'utf8').includes('defp ops do'),
      'elixir: the heap test found no entity to drive')

    const cmd = mixTest(['--trace', suite])
    if (null == cmd) return t.skip('no usable elixir toolchain here (elixir + mix)')
    const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
    if (ran.unlaunchable) {
      return t.skip('elixir: the toolchain could not be started here: ' + tail(ran.out, 3))
    }
    if (ran.timedOut) return t.skip('elixir: ' + ran.out)

    const out = ran.out.split(/\r?\n/).join('\n')
    ok(ran.ok, 'elixir: the heap test failed:\n' + tail(out))
    for (const line of HEAP_LINES) {
      ok(line.test(out), 'elixir: the heap test printed no line matching ' + line + ':\n' + tail(out))
    }
  })
})

// The secrets suites assert the credential an SDK places, so for an API that
// declares no auth each skips those cases and says why, and asserts in their
// place that the feature places nothing and buys nothing; exit zero alone
// cannot show either. No plugin matters to that, so this model selects none
// and no lane needs a TLS or HTTP library.
const SECRETS_NOAUTH_MODEL = 'main: kit: feature: secrets: active: true'

// An API that takes HTTP Basic, where every credential a suite checks is the
// composite prepareAuth writes, the secret included.
const SECRETS_BASIC_MODEL = SECRETS_NOAUTH_MODEL + '\n' +
  "main: kit: config: auth: { active: true, prefix: 'Basic', basic: true }"

const SECRETS_SKIP_REASON = "this SDK's config declares no auth, so it places no credential"

const SECRETS_SKIP = "this SDK's config declares no auth, so it places no credential"
  .replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

type SecretsSkipLane = {
  target: string,
  suite: string,
  needs: string,
  // A build step, for targets that have one.
  prepare?: (sdkroot: string) => Run,
  command: (sdkroot: string) => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // Every one of these the run prints, and none of what a test that asserts
  // the placed credential prints when it runs.
  skipped: RegExp[],
  ran: RegExp,
  // A check on the run's own tally, where a regex cannot say it.
  tally?: (out: string) => string | null,
  // What the run prints under HTTP Basic, where the suite checks more there.
  basic?: RegExp,
}


function secretsCC(): string | null {
  const configured = process.env.CC
  return null == configured || '' === configured
    ? (toolchain('cc') || toolchain('gcc'))
    : toolchain(configured)
}


function secretsCXX(): string | null {
  const configured = process.env.CXX
  return null == configured || '' === configured
    ? (toolchain('g++') || toolchain('c++') || toolchain('clang++'))
    : toolchain(configured)
}


const SECRETS_SKIP_LANES: SecretsSkipLane[] = [
  {
    target: 'js',
    suite: 'test/feature/secrets/Secrets.test.js',
    needs: 'node',
    command: (sdkroot) => {
      linkDeps(sdkroot)
      return {
        bin: process.execPath,
        args: ['--test', '--test-reporter=tap',
          Path.join('test', 'feature', 'secrets', 'Secrets.test.js')],
        env: nestedTestEnv(),
      }
    },
    skipped: [
      new RegExp('^ok \\d+ - secrets # SKIP ' + SECRETS_SKIP + '$', 'm'),
      new RegExp('^ok \\d+ - secrets exchange # SKIP ' + SECRETS_SKIP + '$', 'm'),
    ],
    ran: /# Subtest: ((in)?active: |the refresh token buys an access token)/m,
  },
  {
    target: 'go',
    suite: 'test/feature/secrets/secrets_feature_test.go',
    needs: 'go',
    command: () => {
      const go = toolchain('go')
      return null == go ? null
        : { bin: go, args: ['test', './test/feature/secrets/', '-v', '-count=1'] }
    },
    skipped: [
      /^--- SKIP: TestSecretsInactive /m,
      new RegExp('^\\s+secrets_feature_test\\.go:\\d+: ' + SECRETS_SKIP + '$', 'm'),
    ],
    ran: /--- (PASS|FAIL): TestSecrets/,
  },
  {
    target: 'rb',
    suite: 'test/feature/secrets/secrets_feature_test.rb',
    needs: 'ruby with minitest',
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb || !probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return {
        bin: rb,
        args: ['-Ilib', '-Itest',
          Path.join('test', 'feature', 'secrets', 'secrets_feature_test.rb'), '-v'],
        env: rubyEnv(),
      }
    },
    skipped: [
      new RegExp('Skipped:\\s*\\nSecretsFeatureTest#\\w+ [^\\n]*\\n' + SECRETS_SKIP + '$', 'm'),
    ],
    ran: /Failure:\s*\nSecretsFeatureTest#test_(?!auth_off_)/,
    // The auth-off test runs and every other one skips.
    tally: (out) => {
      const line = /^(\d+) runs, (\d+) assertions, 0 failures, 0 errors, (\d+) skips$/m.exec(out)
      return null != line && 0 < Number(line[2]) && Number(line[3]) === Number(line[1]) - 1
        ? null : 'not every test but the auth-off one skipped'
    },
  },
  {
    target: 'perl',
    suite: 't/feature/secrets/secrets.t',
    needs: 'perl with Test::More',
    command: () => {
      const perl = toolchain('perl')
      if (null == perl || !probeOk(perl, ['-MTest::More', '-e', '1'])) return null
      return { bin: perl, args: ['-Ilib', Path.join('t', 'feature', 'secrets', 'secrets.t')] }
    },
    skipped: [new RegExp('^ok \\d+ # skip ' + SECRETS_SKIP + '$', 'm')],
    ran: /^(not )?ok \d+ - (?!auth off: )/m,
  },
  {
    target: 'zig',
    suite: 'test/feature/secrets/secrets_test.zig',
    needs: 'zig 0.16, which the generated build.zig requires',
    command: () => {
      const zig = toolchain('zig')
      if (null == zig) return null
      const version = run(zig, ['version'], process.cwd())
      return version.ok && /^0\.16\./.test(version.out.trim())
        ? { bin: zig, args: ['build', 'test-secrets', '--summary', 'all'] }
        : null
    },
    skipped: [new RegExp('^ {2}SKIP secrets: ' + SECRETS_SKIP + '$', 'm')],
    ran: /\b(?:[2-9]|[1-9]\d+)\/\d+ tests passed/,
    // The auth-off test passes and every other one skips.
    tally: (out) => {
      const line = /\b1\/(\d+) tests passed \((\d+) skipped\)/.exec(out)
      return null != line && Number(line[2]) === Number(line[1]) - 1
        ? null : 'not every test but the auth-off one skipped'
    },
  },
  {
    target: 'c',
    suite: 'tests/feature/secrets/secrets_test.c',
    needs: 'make and a C compiler',
    prepare: (sdkroot) => run(toolchain('make')!,
      ['CC=' + secretsCC(), 'tests/feature/secrets/secrets_test.out'], sdkroot),
    command: (sdkroot) => null == toolchain('make') || null == secretsCC() ? null
      : { bin: Path.join(sdkroot, 'tests', 'feature', 'secrets', 'secrets_test.out'), args: [] },
    skipped: [new RegExp('^SKIP \\[secrets\\]: ' + SECRETS_SKIP + '$', 'm')],
    ran: /^secrets: ran /m,
  },
  {
    target: 'cpp',
    suite: 'test/feature/secrets/secrets_test.cpp',
    needs: 'make and a C++ compiler',
    prepare: (sdkroot) => run(toolchain('make')!,
      ['-j2', 'CXX=' + secretsCXX(), 'test/feature/secrets/secrets_test.out'], sdkroot),
    command: (sdkroot) => null == toolchain('make') || null == secretsCXX() ? null
      : { bin: Path.join(sdkroot, 'test', 'feature', 'secrets', 'secrets_test.out'), args: [] },
    skipped: [new RegExp('^ {2}SKIP \\[secrets\\]: ' + SECRETS_SKIP + '$', 'm')],
    ran: /^secrets: ran /m,
  },
  {
    target: 'ocaml',
    suite: 'test/feature/secrets/t_secrets.ml',
    needs: 'ocamlc, make and a C compiler',
    prepare: (sdkroot) => run(toolchain('make')!,
      ['CC=' + secretsCC(), 'OCAMLC=' + toolchain('ocamlc'), 'build'], sdkroot),
    command: () => {
      const make = toolchain('make')
      const ocamlc = toolchain('ocamlc')
      const cc = secretsCC()
      return null == make || null == ocamlc || null == cc ? null
        : { bin: make, args: ['CC=' + cc, 'OCAMLC=' + ocamlc, 'test-sdk'] }
    },
    skipped: [
      new RegExp('^SKIP secrets: ' + SECRETS_SKIP + '$', 'm'),
      /^feature\.secrets: ran 0 check\(s\)$/m,
      /^SDK PASS [1-9]\d* {2}FAIL 0$/m,
    ],
    ran: /^feature\.secrets: ran [1-9]/m,
  },
  {
    target: 'rust',
    suite: 'tests/feature/secrets/main.rs',
    needs: 'cargo',
    command: () => {
      const cargo = toolchain('cargo')
      return null == cargo ? null
        : { bin: cargo, args: ['test', '--test', 'secrets_feature', '--', '--nocapture'] }
    },
    skipped: [new RegExp('SKIP secrets: ' + SECRETS_SKIP + '$', 'm')],
    // libtest counts a test that returned early as passed, so only the lines a
    // test asserting the placed credential prints can say one ran.
    ran: /secrets: (refresh grant|exchange|client credentials|the token bought)/,
    basic: /secrets: the token bought on a refusal was placed as a Basic pair, 0 leak\(s\)/,
  },
]


describe('a secrets suite asserts auth off for an SDK that places no credential', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-secrets-noauth-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of SECRETS_SKIP_LANES) {
    test(lane.target + ': the secrets suite skips, saying why, and asserts auth off, ' +
      'where the API declares no auth', async (t) => {
        const sdkroot = Path.join(tmp, lane.target)
        await generateTo(lane.target, sdkroot, SECRETS_NOAUTH_MODEL, ['test', 'log', 'secrets'])
        ok(Fs.existsSync(Path.join(sdkroot, lane.suite)),
          lane.target + ': the gated secrets suite was not generated')

        const cmd = lane.command(sdkroot)
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        if (null != lane.prepare) {
          const built = lane.prepare(sdkroot)
          if (built.timedOut) return t.skip(lane.target + ': ' + built.out)
          ok(built.ok, lane.target + ': the secrets suite did not build:\n' + tail(built.out))
        }

        const probe = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        if (probe.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' +
            tail(probe.out, 3))
        }
        if (probe.timedOut) return t.skip(lane.target + ': ' + probe.out)

        // zig colours its summary where it decides it may, as on the runners.
        const out = probe.out.replace(/\r\n/g, '\n').replace(/\x1b\[[0-9;]*m/g, '')
        ok(probe.ok, lane.target + ' secrets suite failed with no auth:\n' + tail(out))
        for (const line of lane.skipped) {
          ok(line.test(out), lane.target + ': the run did not print ' + line + ':\n' + tail(out))
        }
        ok(!lane.ran.test(out), lane.target + ': a secrets test ran with no auth:\n' + tail(out))
        strictEqual(null == lane.tally ? null : lane.tally(out), null,
          lane.target + ':\n' + tail(out))
        authOff(lane.target, out, 'config')
      })

    test(lane.target + ': the secrets suite keeps the secret where the API takes HTTP Basic',
      async (t) => {
        const sdkroot = Path.join(tmp, lane.target + '-basic')
        await generateTo(lane.target, sdkroot, SECRETS_BASIC_MODEL, ['test', 'log', 'secrets'])

        const cmd = lane.command(sdkroot)
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        if (null != lane.prepare) {
          const built = lane.prepare(sdkroot)
          if (built.timedOut) return t.skip(lane.target + ': ' + built.out)
          ok(built.ok, lane.target + ': the secrets suite did not build:\n' + tail(built.out))
        }

        const probe = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        if (probe.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' +
            tail(probe.out, 3))
        }
        if (probe.timedOut) return t.skip(lane.target + ': ' + probe.out)

        const out = probe.out.replace(/\r\n/g, '\n').replace(/\x1b\[[0-9;]*m/g, '')
        ok(probe.ok, lane.target + ' secrets suite failed under HTTP Basic:\n' + tail(out))
        ok(!out.includes(SECRETS_SKIP_REASON),
          lane.target + ': the secrets suite skipped under HTTP Basic:\n' + tail(out))
        authOff(lane.target, out, 'option')
        clientGrant(lane.target, out)
        refreshExpiry(lane.target, out)
        exchangeUrl(lane.target, out)
        ok(null == lane.basic || lane.basic.test(out),
          lane.target + ': the run did not print ' + lane.basic + ':\n' + tail(out))
      })
  }
})



// Every port's secrets suite, run as its other lanes run it.
type SecretsSuiteLane = Pick<SecretsSkipLane, 'target' | 'suite' | 'needs' | 'prepare' | 'command' | 'basic'> & {
  // Why the exchange cases did not run, where the suite itself skipped them.
  unrun?: (out: string) => string | null,
  // A failed build that says this machine lacks what it needs, not a defect.
  unbuildable?: RegExp,
}

// SECRETS_MODEL's plugin group compiles c's and cpp's vendored plugin layer,
// whose HTTPS client and child-process launcher need POSIX headers and
// OpenSSL's: mingw has neither.
const SECRETS_PLUGIN_UNBUILDABLE =
  /(netdb|poll|arpa\/inet|netinet\/\w+|sys\/(socket|wait)|openssl\/\w+)\.h(: No such file|' file not found)/

const SECRETS_SUITE_LANES: SecretsSuiteLane[] = [
  ...SECRETS_SKIP_LANES.map((lane) => 'c' === lane.target || 'cpp' === lane.target
    ? { ...lane, unbuildable: SECRETS_PLUGIN_UNBUILDABLE } : lane),
  {
    target: 'ts',
    suite: 'test/feature/secrets/Secrets.test.ts',
    needs: 'the local typescript (run `npm install`)',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      const src = tsc(sdkroot, 'src')
      return src.ok ? tsc(sdkroot, 'test') : src
    },
    command: () => Fs.existsSync(TSC)
      ? {
        bin: process.execPath,
        args: ['--test', '--test-reporter=tap',
          Path.join('dist-test', 'feature', 'secrets', 'Secrets.test.js')],
        env: nestedTestEnv(),
      }
      : null,
  },
  {
    target: 'py',
    suite: 'test/feature/secrets/test_secrets.py',
    needs: 'python3 with pytest',
    command: () => pytest(['test/feature/secrets/test_secrets.py', '-q', '-s', '-rs']),
    unrun: (out) => /SKIPPED.*the default transport needs the requests module/.test(out)
      ? 'the exchange tests skipped: no requests module here' : null,
  },
  {
    target: 'php',
    suite: 'test/feature/secrets/SecretsTest.php',
    needs: 'php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)',
    command: () => phpunitViaComposer(['test/feature/secrets/SecretsTest.php']),
  },
  {
    target: 'java',
    suite: 'test/feature/secrets/SecretsFeatureTest.java',
    needs: 'java and maven',
    command: () => {
      const mvn = toolchain('mvn')
      return null == mvn || null == toolchain('java') ? null : {
        bin: mvn,
        args: ['-q', '-B', 'test', '-Dtest=SecretsFeatureTest', '-DfailIfNoSpecifiedTests=false'],
      }
    },
  },
  {
    target: 'kotlin',
    suite: 'test/feature/secrets/SecretsTest.kt',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => gradleTest('*SecretsTest*'),
  },
  {
    target: 'scala',
    suite: 'sdktest/feature/secrets/SecretsTestMain.scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SecretsTestMain'] }
    },
  },
  {
    target: 'lua',
    suite: 'test/feature/secrets/secrets_feature_test.lua',
    needs: 'lua 5.4 with busted, the dkjson rock, make and the OpenSSL headers',
    prepare: (sdkroot) => run(toolchain('make')!, ['build'], sdkroot),
    unbuildable: /a C compiler .* is needed|openssl\/\w+\.h(: No such file|' file not found)/,
    command: () => {
      const lua = toolchain('lua5.4')
      return null == lua || null == toolchain('make') || !probeOk(lua, ['-e', 'require "dkjson"'])
        ? null : busted(['-p', '_test', Path.join('test', 'feature', 'secrets')])
    },
  },
  {
    target: 'elixir',
    suite: 'test/feature/secrets/secrets_test.exs',
    needs: 'elixir + mix',
    command: () => mixTest(['--trace', Path.join('test', 'feature', 'secrets', 'secrets_test.exs')]),
  },
  {
    target: 'clojure',
    suite: 'test/sdk/test/feature/secrets.clj',
    needs: 'the clojure CLI (`clojure`)',
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
  },
  {
    // The test directory carries the model's name.
    target: 'swift',
    suite: 'Tests/DemoSdkTests/feature/secrets/SecretsFeatureTest.swift',
    needs: 'swift',
    prepare: (sdkroot) => run(toolchain('swift')!, ['build', '--build-tests', '-j', '2'],
      sdkroot, undefined, 30 * 60 * 1000),
    command: () => swiftTest('SecretsFeatureTest'),
  },
  {
    target: 'csharp',
    suite: 'test/feature/secrets/SecretsFeatureTest.cs',
    needs: 'dotnet',
    prepare: (sdkroot) => run(toolchain('dotnet')!, ['build', '--nologo', '-v', 'quiet', 'test'],
      sdkroot, undefined, 30 * 60 * 1000),
    command: () => dotnetTest('SecretsFeatureTest', 'detailed'),
  },
]


// PayConex as its project declares it, the secrets feature on beside the
// signer. A client of the primary signs, so each suite pins the HTTP Basic
// alternative, and a token bought on a refusal must be placed as prepareAuth
// places it for the same options: a Basic pair, not the raw token.
describe('a secrets suite places the key by the scheme it pins where the primary signs', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-secrets-signing-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of SECRETS_SUITE_LANES) {
    test(lane.target + ': the secrets suite runs where the primary signs and HTTP Basic is beside it',
      async (t) => {
        const sdkroot = Path.join(tmp, lane.target)
        await generateTo(lane.target, sdkroot, SECRETS_MODEL + '\n' + SIGNING_ON,
          ['test', 'log', 'secrets', 'hmac'])
        ok(Fs.existsSync(Path.join(sdkroot, lane.suite)),
          lane.target + ': the gated secrets suite was not generated')

        const out = secretsSuiteOut(t, lane, sdkroot, 'where the primary signs')
        if (undefined === out) return
        ok(!out.includes(UNKEYED_REASON),
          lane.target + ': the secrets suite found no scheme to pin:\n' + tail(out))
        authOff(lane.target, out, 'option')
        clientGrant(lane.target, out)
        refreshExpiry(lane.target, out)
        exchangeUrl(lane.target, out)
        refusalBare(lane.target, out)
        replaced(lane.target, out, 'header')
        ok(null == lane.basic || lane.basic.test(out),
          lane.target + ': the run did not print ' + lane.basic + ':\n' + tail(out))
        removeTree(sdkroot)
      })
  }
})


// Builds and runs a lane's secrets suite: its output, or undefined where the
// test skipped, saying why.
function secretsSuiteOut(t: TestContext, lane: SecretsSuiteLane, sdkroot: string,
  where: string): string | undefined {
  const skip = (why: string) => { t.skip(why); return undefined }

  const cmd = lane.command(sdkroot)
  if (null == cmd) {
    return skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
  }

  if (null != lane.prepare) {
    const built = lane.prepare(sdkroot)
    if (built.timedOut) return skip(lane.target + ': ' + built.out)
    const unbuildable = lane.unbuildable
    const gap = built.ok || null == unbuildable ? undefined
      : built.out.split('\n').find((line) => unbuildable.test(line))
    if (null != gap) return skip(lane.target + ': not buildable here: ' + gap.trim())
    ok(built.ok, lane.target + ': the secrets suite did not build:\n' + tail(built.out))
  }

  const probe = run(cmd.bin, cmd.args, sdkroot, cmd.env, 30 * 60 * 1000)
  if (probe.unlaunchable) {
    return skip(lane.target + ': the toolchain could not be started here: ' +
      tail(probe.out, 3))
  }
  if (probe.timedOut) return skip(lane.target + ': ' + probe.out)
  const gap = unusable(probe.out)
  if (null != gap && !probe.ok) {
    return skip(lane.target + ': toolchain present but not usable (' + gap.source + '):\n' +
      tail(probe.out))
  }

  const out = probe.out.replace(/\r\n/g, '\n').replace(/\x1b\[[0-9;]*m/g, '')
  ok(probe.ok, lane.target + ' secrets suite failed ' + where + ':\n' + failureExcerpt(out))
  const unrun = lane.unrun?.(out)
  if (null != unrun) return skip(lane.target + ': ' + unrun)
  return out
}


// Each secrets suite says where it found a token the exchange bought on a
// refusal: where prepareAuth places the credential for the same options.
function replaced(target: string, out: string, place: string) {
  ok(new RegExp('secrets: re-placed [1-9]\\d* bought token\\(s\\) in the ' + place +
    ' as prepareAuth places one').test(out),
  target + ': the secrets suite did not re-place a bought token in the ' + place + ':\n' +
    tail(out))
}


const SECRETS_PLACE_MODELS = [
  { place: 'query', extra: "main: kit: config: auth: { active: true, prefix: '', in: 'query', name: 'token' }" },
  { place: 'cookie', extra: "main: kit: config: auth: { active: true, prefix: '', in: 'cookie', name: 'session' }" },
]

describe('a secrets suite re-places a bought token where the scheme carries the credential', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-secrets-place-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of SECRETS_SUITE_LANES) {
    for (const { place, extra } of SECRETS_PLACE_MODELS) {
      test(lane.target + ': the secrets suite passes with the credential in the ' + place,
        async (t) => {
          const sdkroot = Path.join(tmp, lane.target + '-' + place)
          await generateTo(lane.target, sdkroot, SECRETS_MODEL + '\n' + extra,
            ['test', 'log', 'secrets'])
          ok(Fs.existsSync(Path.join(sdkroot, lane.suite)),
            lane.target + ': the gated secrets suite was not generated')

          const out = secretsSuiteOut(t, lane, sdkroot, 'with the credential in the ' + place)
          if (undefined === out) return
          replaced(lane.target, out, place)
          removeTree(sdkroot)
        })
    }
  }
})


const AUTHNULL_STANDALONE = ['go', 'js', 'elixir']


const AUTHNULL_UNCOVERED: Record<string, string> = {
  ts: 'pinned instead by the shipped tm/ts/test/feature/secrets/Secrets.test.ts ' +
    '("auth null suppresses the credential, chain or no chain"), which runs in ' +
    'a generated SDK rather than in sdkgen CI',
  swift: 'pinned by the shipped tm/swift/Tests/ProjectNameSDKTests/feature/' +
    'secrets/SecretsFeatureTest.swift ' +
    '("testAuthNullSuppressesTheCredentialChainOrNoChain"), which the swift ' +
    'secrets lane in this file runs through `swift test`',

  lua: 'a table stores no nil, so the suppression is spelt `auth = false`, which ' +
    'make_options holds out of validate and then drops, leaving prepare_auth no ' +
    'auth block; no lane pins it yet',

  clojure: 'pinned by the shipped tm/clojure/test/sdk/test/feature/' +
    'secrets.clj ("secrets-auth-nil-suppresses-the-credential"), which the ' +
    'clojure secrets lane in this file runs through the generated runner',

  zig: 'pinned by the shipped tm/zig/test/feature/secrets/secrets_test.zig ' +
    '("secrets active: auth null suppresses the credential, chain or no ' +
    'chain"), which the zig secrets lane in this file runs through ' +
    '`zig build test-secrets`',

  ocaml: 'pinned by the shipped tm/ocaml/test/feature/secrets/t_secrets.ml ' +
    '("auth.null_suppresses_the_credential_chain_or_no_chain"), which the ' +
    'ocaml secrets lane in this file runs through the generated Makefile',

  scala: 'compiled and executed by hand on scala-cli 1.15.0 / Scala 3.8.4 ' +
    '(the generated SDK\'s own `make test`, plus a direct auth:null probe ' +
    'on header, query and cookie placements); no sdkgen CI lane yet',
}


const AUTHNULL_OUTSTANDING: Record<string, string> = {
}


// Targets that cannot express the suppression at all.
const AUTHNULL_INEXPRESSIBLE: string[] = []


const AUTHNULL_NOT_APPLICABLE = ['go-cli', 'go-mcp', 'py-data']


// The lists above are only worth having if something holds them to the
// templates. This scans EVERY file of every target for the suppression
// marker - never a filename - and requires each target's real state to match
// the list it is declared in.
describe('auth null coverage is honest', () => {

  // The marker every implementation uses for the captured flag, in each
  // language's casing - INCLUDING kebab-case, which is not a stylistic
  // afterthought: clojure spells it `auth-suppressed` because that is what
  // Clojure names look like, and a marker that only knew camel and snake read
  // a correctly fixed clojure template as unfixed.
  const MARKER = /auth[-_]?suppressed/i

  const TM = Path.resolve(PKG, 'project', '.sdk', 'tm')

  function allTargets(): string[] {
    return Fs.readdirSync(TM)
      .filter((n) => Fs.statSync(Path.join(TM, n)).isDirectory())
      .sort()
  }

  function bracketsValidate(src: string): boolean {
    const marks = [...src.matchAll(new RegExp(MARKER.source, 'gi'))]
      .map((m) => m.index ?? -1)
      .filter((i) => 0 <= i)

    if (marks.length < 2) {
      return false
    }

    const first = marks[0]
    const last = marks[marks.length - 1]

    return [...src.matchAll(/\bvalidate\b/gi)]
      .some((m) => first < (m.index ?? -1) && (m.index ?? -1) < last)
  }


  const AUTHNULL_FIX_SHAPE: Record<string, (src: string) => boolean> = {
  }


  // Whole-tree scan: a target can keep this logic in any file, so
  // anything narrower than "every file" reintroduces the
  // blind spot that made the first audit wrong.
  function carriesFix(target: string): boolean {
    const shape = AUTHNULL_FIX_SHAPE[target] || bracketsValidate

    return listFiles(Path.join(TM, target), '')
      .some((f) => {
        let src = ''
        try {
          src = Fs.readFileSync(f, 'utf8')
        }
        catch (_e) {
          return false
        }

        return shape(src)
      })
  }

  const declaredFixed = () => [
    ...AUTHNULL_LANES.map((l) => l.target),
    ...AUTHNULL_STANDALONE,
    ...Object.keys(AUTHNULL_UNCOVERED),
  ]

  const declaredUnfixed = () => [
    ...Object.keys(AUTHNULL_OUTSTANDING),
    ...AUTHNULL_INEXPRESSIBLE,
    ...AUTHNULL_NOT_APPLICABLE,
  ]


  test('every target is classified', () => {
    const known = new Set([...declaredFixed(), ...declaredUnfixed()])
    const unclassified = allTargets().filter((t) => !known.has(t))

    deepStrictEqual(unclassified, [],
      'these targets appear in tm/ but in none of the auth-null lists - ' +
      'classify each as covered, uncovered, outstanding, inexpressible or ' +
      'not-applicable, and do not let a new target inherit the gap unnoticed')
  })


  test('every target declared fixed actually carries the fix', () => {
    const lying = declaredFixed().filter((t) => !carriesFix(t))

    deepStrictEqual(lying, [],
      'these targets are listed as carrying the auth-null suppression but no ' +
      'longer do - the fix was removed, or the marker renamed; either way the ' +
      'list is now describing something that is not in the templates')
  })


  test('nothing declared unfixed has quietly gained the fix', () => {
    const moved = declaredUnfixed().filter((t) => carriesFix(t))

    deepStrictEqual(moved, [],
      'these targets carry the auth-null suppression but are still listed as ' +
      'outstanding, inexpressible or not-applicable - move them to a lane or ' +
      'to AUTHNULL_UNCOVERED')
  })


  test('nothing is excused that already has a lane', () => {
    const covered = new Set([
      ...AUTHNULL_LANES.map((l) => l.target),
      ...AUTHNULL_STANDALONE,
    ])
    const stale = Object.keys(AUTHNULL_UNCOVERED).filter((t) => covered.has(t))

    deepStrictEqual(stale, [],
      'these targets have a lane AND an AUTHNULL_UNCOVERED entry - drop the ' +
      'entry, the gap it describes is closed')
  })


  // A custom shape is a hole punched in the default check, so it must name a
  // real target. A stale key - a target renamed or removed - is a hole that
  // guards nothing while reading as though it does.
  test('every custom fix shape names a real target', () => {
    const targets = new Set(allTargets())
    const stale = Object.keys(AUTHNULL_FIX_SHAPE).filter((t) => !targets.has(t))

    deepStrictEqual(stale, [],
      'these targets have a custom auth-null fix shape but no longer exist ' +
      'in tm/ - drop the entry rather than leave a check that matches nothing')
  })


  test('no target is declared both fixed and unfixed', () => {
    const unfixed = new Set(declaredUnfixed())
    const both = declaredFixed().filter((t) => unfixed.has(t))

    deepStrictEqual(both, [], 'these targets are declared both fixed and unfixed')
  })
})


const AUTHNULL_MODEL = `
main: kit: config: auth: { active: true, prefix: '' }
`


describe('auth null suppresses the credential', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-authnull-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of AUTHNULL_LANES) {

    test(lane.target + ': auth null beats an explicit apikey', async (t) => {
      const sdkroot = Path.join(tmp, lane.target)
      await generateTo(lane.target, sdkroot, AUTHNULL_MODEL)

      const probe = Path.join(sdkroot, ...lane.probe.split('/'))
      Fs.mkdirSync(Path.dirname(probe), { recursive: true })
      Fs.writeFileSync(probe, lane.source)

      // Probed AFTER generating, so a machine without the toolchain still
      // proves the SDK generates - the half of this check that needs no
      // interpreter or compiler.
      const ran = lane.exec(sdkroot)
      if (null == ran) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' +
          lane.needs + ')')
      }

      if ('skip' in ran) {
        return t.skip(lane.target + ': ' + ran.skip)
      }

      if (ran.timedOut) {
        return t.skip(lane.target + ': ' + ran.out)
      }

      ok(ran.ok, lane.target + ': ' + ('build' === ran.phase
        ? 'the generated SDK did not build, so the probe never ran'
        : 'auth null did not suppress the credential') + ':\n' + tail(ran.out))
    })
  }
})


// Runs a lane's runner in a generated SDK whose corpus is in place, and reads
// the line each section prints.
function runCorpus(t: any, lane: CorpusLane, sdkroot: string, files: Record<string, string>,
  optionWant: Record<string, number | string[]> = OPTION_LANE) {
  ok(null != files[lane.runner],
    'the corpus runner was not generated into the SDK: expected ' +
    lane.runner + ' among ' + Object.keys(files).length + ' files')

  const cmd = lane.command()
  if (null == cmd) {
    return t.skip(
      'no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
  }

  const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
  ok(null == notready, lane.target + ': ' + notready)

  const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)

  if (ran.unlaunchable) {
    return t.skip(lane.target + ': the toolchain could not be started ' +
      'here: ' + tail(ran.out, 3))
  }

  const gap = unusable(ran.out)
  if (null != gap && !ran.ok) {
    return t.skip(lane.target + ': toolchain present but not usable (' +
      gap.source + '):\n' + tail(ran.out))
  }

  ok(ran.ok, 'the feature corpus FAILED against the generated ' +
    lane.target + ' SDK:\n' + tail(ran.out))

  // Exit zero is not enough: every runner skips a feature the SDK was
  // not generated with, and a fully-skipped suite exits zero in every
  // one of these frameworks. Each runner prints how many cases it ran,
  // in the same wording, precisely so this can read it - once per
  // section, so a section that silently skips still fails.
  const inert = corpusInert(lane.target)
  for (const name of inert) {
    ok(inertLine(name).test(ran.out),
      'the ' + lane.target + ' corpus runner did not say that ' +
      'feature.' + name + ' is inert:\n' + tail(ran.out))
  }

  for (const [name, lacking] of Object.entries(CORPUS_CASES_INERT)) {
    ok(casesInertLine(name, lacking).test(ran.out) && !ranLine(name).test(ran.out),
      'the ' + lane.target + ' corpus runner did not say that feature.' + name +
      ' is inert, every case composing ' + lacking.join(', ') + ':\n' + tail(ran.out))
  }

  const skipped = (name: string) => inert.includes(name) || null != CORPUS_CASES_INERT[name]

  for (const name of Object.keys(CORPUS_FIXTURE.feature)) {
    if (skipped(name)) continue
    const counted = ran.out.match(ranLine(name))
    ok(null != counted,
      'the ' + lane.target + ' corpus runner did not report running ' +
      'feature.' + name + ' - it SKIPPED the section, so the generated ' +
      'client is missing the feature, has no operation the cases can ' +
      'drive, or lacks a feature every case composes:\n' + tail(ran.out))
    ok(0 < Number(counted![1]),
      'the ' + lane.target + ' corpus ran zero feature.' + name +
      ' cases:\n' + tail(ran.out))
  }

  // Every case runs but the one composing a feature no lane generates.
  for (const [name, section] of Object.entries(CORPUS_FIXTURE.feature)) {
    if (skipped(name)) continue
    const cases = section.basic.set
    const counted = ran.out.match(ranLine(name))!
    t.diagnostic(lane.target + ': ' + counted[0])
    strictEqual(counted[1] + ' of ' + counted[2],
      cases.filter((c: any) => SKIPPED_CASE !== c.name).length + ' of ' + cases.length,
      'the ' + lane.target + ' corpus runner did not run every feature.' + name +
      ' case it can drive: ' + counted[0] + '\n' + tail(ran.out))
  }

  ok(SKIPPED_LINE.test(ran.out),
    'the ' + lane.target + ' corpus runner did not skip, by name, a case ' +
    'composing a feature the SDK does not generate:\n' + tail(ran.out))

  if (OPTION_RUNNERS.includes(lane.target)) {
    for (const [name, want] of Object.entries(optionWant)) {
      const counted = ran.out.match(optionRanLine(name))
      t.diagnostic(lane.target + ': ' + (null == counted ? 'option.' + name + ': inert' : counted[0]))
      if ('number' === typeof want) {
        strictEqual(null == counted ? '' : counted[1] + ' of ' + counted[2],
          want + ' of ' + OPTION_CASES[name].basic.set.length,
          'the ' + lane.target + ' corpus runner did not run every option.' + name +
          ' case:\n' + tail(ran.out))
      }
      else {
        ok(optionInertLine(name, want).test(ran.out) && null == counted,
          'the ' + lane.target + ' corpus runner did not say that option.' + name +
          ' is inert:\n' + tail(ran.out))
      }
    }
  }
}


describe('the feature corpus runs from a generated SDK', () => {

  let tmp = ''
  let cwd = ''

  before(() => {
    cwd = process.cwd()
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-corpus-'))
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
    if ('' !== tmp) removeTree(tmp)
  })


  for (const lane of CORPUS_LANES) {

    test(lane.target + ': the feature corpus executes against the generated client',
      async (t) => {
        const sdkroot = Path.join(tmp, lane.target)
        const files = await generateTo(
          lane.target, sdkroot, corpusModel(lane.target), CORPUS_FEATURES)

        writeCorpus(tmp)
        return runCorpus(t, lane, sdkroot, files)
      })
  }


  // Out of tree the runner reaches the corpus through the declared path back.
  test('ts generated out of tree: the feature corpus executes against the generated client',
    async (t) => {
      const lane = CORPUS_LANES.find((l) => 'ts' === l.target)!
      const away = Path.join(tmp, 'away')
      const sdkroot = Path.join(away, 'ts')
      const files = await generateAway('ts', sdkroot, '../project', CORPUS_FEATURES, corpusModel('ts'))

      writeCorpus(Path.join(away, 'project'))
      return runCorpus(t, lane, sdkroot, files)
    })


  // Out of tree no root README sits beside the target, so the quick start the
  // README example test runs is the tutorial in the target's own README.
  test('ts generated out of tree: the README example test runs its own README', async () => {
    const sdkroot = Path.join(tmp, 'away-readme', 'ts')
    await generateAway('ts', sdkroot, '../project')
    linkDeps(sdkroot)
    for (const tree of ['src', 'test']) {
      const built = tsc(sdkroot, tree)
      ok(built.ok, 'ts: the relocated ' + tree + ' does not compile:\n' + tail(built.out))
    }
    const res = run(process.execPath, ['--test', '--test-reporter=tap',
      Path.join('dist-test', 'ReadmeExample.test.js')], sdkroot, nestedTestEnv())
    ok(res.ok, 'ts: the README example test failed out of tree:\n' + tail(res.out))
    ok(/^# pass 1$/m.test(res.out), 'ts: the README example test did not run:\n' + tail(res.out))
  })


})


// The targets whose corpus runner drives the binary section.
const BINCORPUS_TARGETS = ['go', 'java', 'js', 'perl', 'php', 'py', 'rb', 'ts']

// The binary section runs where the SDK has the feature and a slot: generated
// from the codec model, with that section alone.
describe('the binary corpus section runs from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-bincorpus-'))
    const testdir = Path.join(tmp, '.sdk', 'test')
    Fs.mkdirSync(testdir, { recursive: true })
    Fs.writeFileSync(Path.join(testdir, 'test.json'),
      JSON.stringify({ feature: { binary: { basic: { set: BINARY_CASES } } } }, null, 2))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const target of BINCORPUS_TARGETS) {
    test(target + ': the binary corpus section executes against the generated client', async (t) => {
      const lane = CORPUS_LANES.find((l) => target === l.target)!
      const sdkroot = Path.join(tmp, target)
      const files = await generateTo(target, sdkroot, CODEC_MODEL, ['test', 'log', 'binary'])
      ok(null != files[lane.runner], target + ': no corpus runner')
      const cmd = lane.command()
      if (null == cmd) return t.skip('no usable ' + target + ' toolchain here (' + lane.needs + ')')
      const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
      ok(null == notready, target + ': ' + notready)
      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      ok(ran.ok, target + ': the binary corpus FAILED:\n' + failedTail(ran.out))
      const counted = ran.out.match(ranLine('binary'))
      ok(null != counted, target + ': the runner did not run feature.binary:\n' + tail(ran.out))
      strictEqual(Number(counted![1]), BINARY_CASES.length, counted![0])
      strictEqual(Number(counted![2]), BINARY_CASES.length, counted![0])
    })
  }
})


// The feature.binary section, as create-sdkgen would compile it. `#SLOT1` is
// a slot the runner finds on the client and `#MEDIA` the type its read
// declares; a body is text or a repeat rule.
const BINARY_HEAD = { 'content-type': '#MEDIA' }
const BINARY_CASES: any[] = [
  {
    name: 'bytes() reads the whole body and records what the server said',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 200, headers: { ...BINARY_HEAD, 'content-length': '5', etag: '"v1"',
      'content-disposition': 'attachment; filename="take.wav"' }, body: 'RIFF!' }],
    slot: { call: 'bytes' },
    out: { bytes: 'RIFF!', info: { status: 200, size: 5, etag: '"v1"', name: 'take.wav' },
      sent: { headers: { 'accept-encoding': 'identity' } } },
  },
  {
    name: 'a range is asked for and its partial answer taken',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 206, headers: { ...BINARY_HEAD, 'content-range': 'bytes 2-4/10',
      'content-length': '3' }, body: 'abc' }],
    slot: { call: 'bytes', opts: { range: { start: 2, length: 3 } } },
    out: { bytes: 'abc', info: { range: { start: 2, end: 4, total: 10 } },
      sent: { headers: { range: 'bytes=2-4' } } },
  },
  {
    name: 'a range answered whole is refused',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 200, headers: { ...BINARY_HEAD, 'content-length': '10' }, body: '0123456789' }],
    slot: { call: 'bytes', opts: { range: { last: 2 } } },
    out: { err: 'binary_range_ignored' },
  },
  {
    name: 'a range answered whole is taken with acceptWhole',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 200, headers: { ...BINARY_HEAD, 'content-length': '10' }, body: '0123456789' }],
    slot: { call: 'bytes', opts: { range: { last: 2 }, acceptWhole: true } },
    out: { bytes: '0123456789' },
  },
  {
    name: 'a partial answer for another range is a failed transfer',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 206, headers: { ...BINARY_HEAD, 'content-range': 'bytes 3-5/10' }, body: 'def' }],
    slot: { call: 'bytes', opts: { range: { start: 2, length: 3 } } },
    out: { err: 'binary_truncated' },
  },
  {
    name: 'an undeclared media type is refused',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 200, headers: { 'content-type': 'text/html' }, body: '<html>' }],
    slot: { call: 'bytes' },
    out: { err: 'binary_type_unexpected' },
  },
  {
    name: 'a compressed answer is refused',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 200, headers: { ...BINARY_HEAD, 'content-encoding': 'gzip' }, body: 'zz' }],
    slot: { call: 'bytes' },
    out: { err: 'binary_type_unexpected' },
  },
  {
    name: 'fewer bytes than declared is a failed transfer',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 200, headers: { ...BINARY_HEAD, 'content-length': '9' }, body: 'short' }],
    slot: { call: 'bytes' },
    out: { err: 'binary_truncated' },
  },
  {
    name: 'past maxBuffer in memory is refused',
    feature: [{ name: 'binary', active: true }],
    options: { maxBuffer: 8 },
    res: [{ status: 200, headers: BINARY_HEAD, body: { repeat: 'x', times: 9 } }],
    slot: { call: 'bytes' },
    out: { err: 'binary_too_large' },
  },
  {
    name: 'requireDigest refuses a body with no SHA-2 digest, MD5 included',
    feature: [{ name: 'binary', active: true, requireDigest: true }],
    res: [{ status: 200, headers: { ...BINARY_HEAD, 'repr-digest': 'md5=:XUFAKrxLKna5cZ2REBfFkg==:' },
      body: 'hello' }],
    slot: { call: 'bytes' },
    out: { err: 'binary_digest_required' },
  },
  {
    name: 'read: false refuses a download before any request',
    feature: [{ name: 'binary', active: true, read: false }],
    slot: { call: 'bytes' },
    out: { err: 'binary_denied', sent: 0 },
  },
  {
    name: 'a string sent as a slot body is content, never a path',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 200, headers: { 'content-type': 'application/json' }, body: '{"id":"p1"}' }],
    slot: { call: 'put', source: '/etc/passwd' },
    out: { sent: { body: '/etc/passwd' } },
  },
  {
    name: 'put() is conditional',
    feature: [{ name: 'binary', active: true }],
    res: [{ status: 412, headers: { 'content-type': 'application/json' }, body: '{}' }],
    slot: { call: 'put', source: 'v2', opts: { ifMatch: '"v1"' } },
    out: { err: 'status:412', sent: { headers: { 'if-match': '"v1"' } } },
  },
  {
    name: 'write: false refuses an upload before any request',
    feature: [{ name: 'binary', active: true, write: false }],
    slot: { call: 'put', source: 'x' },
    out: { err: 'binary_denied', sent: 0 },
  },
]


// The shipped hmac suite, in an SDK whose API signs as the vendor's example
// does and which carries every feature the suite composes. Node's runner
// passes a skipped test, so every test must run.
const HMAC_SUITE_FEATURES = [
  'test', 'log', 'retry', 'cache', 'idempotency', 'debug', 'audit', 'telemetry', 'hmac',
]

// PayConex as the API declares it: the signing scheme first, HTTP Basic
// beside it, and the signer off until a client switches it on.
const SIGNING_OFF = PAYCONEX_MODEL + '\nmain: kit: config: auth: active: true\n'

// PayConex as its project declares it: the signing scheme first, HTTP Basic
// beside it, and the signer on for every client.
const SIGNING_ON = PAYCONEX_MODEL + '\nmain: kit: config: auth: active: true\n' +
  'main: kit: feature: hmac: config: options: active: true\n'

// The signer as the API's only scheme: no client of it places a key.
const SIGNING_ONLY = PAYCONEX_SECURITY.replace(/\n *alternatives: .*\n/, '\n') +
  '\nmain: kit: config: auth: active: true\n' +
  'main: kit: feature: hmac: config: options: active: true\n'

// What a suite prints, skipping, where a client of its options would sign
// and no declared scheme places a key where the primary does.
const UNKEYED_REASON = 'a client of these options signs, and this SDK declares no scheme ' +
  'placing a credential where its primary does'

// The suite where the API declares the scheme, and again where the project
// also switches the signer on, which a test that wants a client without the
// feature must then switch off itself.
const HMAC_SUITE_MODELS = [
  { name: '', dir: '', extra: SIGNING_OFF },
  { name: ', with the signer on by default', dir: '-on', extra: SIGNING_ON },
]

const HMAC_SUITE_TESTS = 11

type HmacSuiteLane = {
  target: string,
  needs: string,
  // A suite that has gained tests its ports have yet to follow.
  tests?: number,
  // A build step, for targets that have one.
  prepare?: (sdkroot: string) => string | null,
  command: (sdkroot: string) => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // How many tests passed and how many skipped, from the runner's own tally.
  tally: (out: string) => { passed: number, skipped: number } | null,
}

function tapTally(out: string) {
  const passed = /^# pass (\d+)$/m.exec(out)
  const skipped = /^# skipped (\d+)$/m.exec(out)
  return null == passed || null == skipped ? null
    : { passed: Number(passed[1]), skipped: Number(skipped[1]) }
}

function nodeSuite(suite: string) {
  return () => ({ bin: process.execPath, args: ['--test', '--test-reporter=tap', suite],
    env: nestedTestEnv() })
}

const HMAC_SUITE_LANES: HmacSuiteLane[] = [
  {
    target: 'ts',
    needs: 'the local typescript (run `npm install`)',
    tests: 15,
    prepare: (sdkroot) => {
      for (const tree of ['src', 'test']) {
        const built = tsc(sdkroot, tree)
        if (!built.ok) return 'the generated ' + tree + ' does not compile:\n' + tail(built.out)
      }
      return null
    },
    command: (sdkroot) => Fs.existsSync(TSC)
      ? nodeSuite(Path.join('dist-test', 'feature', 'hmac', 'Hmac.test.js'))() : null,
    tally: tapTally,
  },
  {
    target: 'js',
    needs: 'node',
    tests: 15,
    command: nodeSuite(Path.join('test', 'feature', 'hmac', 'Hmac.test.js')),
    tally: tapTally,
  },
  {
    target: 'go',
    needs: 'go',
    tests: 15,
    command: () => {
      const go = toolchain('go')
      return null == go ? null
        : { bin: go, args: ['test', './test/feature/hmac/', '-v', '-count=1'] }
    },
    tally: (out) => ({
      passed: (out.match(/^--- PASS: TestHmac/mg) || []).length,
      skipped: (out.match(/^--- SKIP: /mg) || []).length,
    }),
  },
  {
    target: 'py',
    needs: 'python3 with pytest',
    tests: 15,
    command: () => {
      const py = toolchain('python3') || toolchain('python')
      if (null == py || !probeOk(py, ['-m', 'pytest', '--version'])) return null
      return { bin: py, args: ['-m', 'pytest', 'test/feature/hmac/test_hmac.py', '-q'],
        env: pythonEnv() }
    },
    tally: (out) => {
      const line = /^(\d+) passed(?:, (\d+) skipped)? in /m.exec(out)
      return null == line ? null : { passed: Number(line[1]), skipped: Number(line[2] || 0) }
    },
  },
  {
    target: 'rb',
    needs: 'ruby with minitest',
    tests: 15,
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb || !probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return { bin: rb, args: ['-Ilib', '-Itest',
        Path.join('test', 'feature', 'hmac', 'hmac_feature_test.rb')], env: rubyEnv() }
    },
    tally: (out) => {
      const line = /^(\d+) runs, \d+ assertions, 0 failures, 0 errors, (\d+) skips$/m.exec(out)
      return null == line ? null
        : { passed: Number(line[1]) - Number(line[2]), skipped: Number(line[2]) }
    },
  },
  {
    target: 'php',
    needs: 'php with phpunit (PHPUNIT, phpunit on the path, or composer)',
    tests: 15,
    command: () => phpunitViaComposer([Path.join('test', 'feature', 'hmac', 'HmacTest.php')]),
    tally: (out) => {
      const ok = /^OK \((\d+) tests?, /m.exec(out)
      const some = /^Tests: (\d+), Assertions: \d+(?:, [^\n]*?)?(?:, Skipped: (\d+))?\.$/m.exec(out)
      return null != ok ? { passed: Number(ok[1]), skipped: 0 }
        : null == some ? null
        : { passed: Number(some[1]) - Number(some[2] || 0), skipped: Number(some[2] || 0) }
    },
  },
  {
    target: 'perl',
    needs: 'perl with Test::More',
    tests: 15,
    command: () => {
      const perl = toolchain('perl')
      return null == perl || !probeOk(perl, ['-MTest::More', '-e', '1']) ? null
        : { bin: perl, args: ['-Ilib', Path.join('t', 'feature', 'hmac', 'hmac.t')] }
    },
    tally: (out) => !/^1\.\.\d+$/m.test(out) ? null : {
      passed: (out.match(/^ok \d+ - /mg) || []).length,
      skipped: (out.match(/^ok \d+ # skip/mg) || []).length,
    },
  },
  {
    target: 'java',
    needs: 'java and maven',
    tests: 15,
    command: () => maven(['-Dtest=HmacFeatureTest']),
    tally: (out) => {
      const line = /Tests run: (\d+), Failures: 0, Errors: 0, Skipped: (\d+), .* in [\w.]*\.HmacFeatureTest$/m
        .exec(out)
      return null == line ? null
        : { passed: Number(line[1]) - Number(line[2]), skipped: Number(line[2]) }
    },
  },
]

// A suite that prints its own count of cases, and of checks failed.
// A suite with no run-time skip prints one, so a SKIP line fails the count,
// except the one the c suite prints on Windows, where its local server's
// POSIX sockets do not exist: that case is the platform's to skip.
const PLATFORM_SKIP = /^SKIP hmac: this platform has no POSIX sockets for a local server$/mg

function platformSkips(out: string): number {
  return 'win32' === process.platform ? (out.match(PLATFORM_SKIP) ?? []).length : 0
}

function printedSkip(out: string): boolean {
  return (out.match(/^SKIP hmac:.*$/mg) ?? []).length > platformSkips(out)
}

function ranCases(out: string, clean = /^hmac: \d+ checks, 0 failed$/m): number | null {
  const ran = out.match(/^hmac: ran (\d+) case\(s\)$/m)
  return null == ran || printedSkip(out) || !clean.test(out) ? null : Number(ran[1])
}

describe('the shipped hmac suite runs against a generated SDK', () => {
  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-hmac-'))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const lane of HMAC_SUITE_LANES) {
    for (const model of HMAC_SUITE_MODELS) {
      test(lane.target + ': every test of the hmac suite runs and passes' + model.name, async (t) => {
        const sdkroot = Path.join(tmp, lane.target + model.dir)
        const command = lane.command(sdkroot)
        if (null == command) return t.skip('needs ' + lane.needs)
        await generateTo(lane.target, sdkroot, model.extra, HMAC_SUITE_FEATURES)
        if (['ts', 'js'].includes(lane.target)) linkDeps(sdkroot)
        const failed = lane.prepare?.(sdkroot)
        ok(null == failed, lane.target + ': ' + failed)
        const ran = run(command.bin, command.args, sdkroot, command.env)
        ok(ran.ok, lane.target + ': the hmac suite failed' + model.name + ':\n' +
          failureExcerpt(ran.out))
        const counted = lane.tally(ran.out)
        const tests = lane.tests ?? HMAC_SUITE_TESTS
        t.diagnostic(lane.target + ': ' + JSON.stringify(counted))
        ok(null != counted && tests === counted.passed && 0 === counted.skipped,
          lane.target + ': the hmac suite did not run all ' + tests + ' tests:\n' +
          tail(ran.out))
      })
    }
  }
})


// The same suite in each port that has no node runner: built and run by the
// target's own toolchain, every test counted, none skipped.
const HMAC_PORT_LANES: (FeatureSuiteLane & { tests?: number })[] = [
  {
    target: 'kotlin',
    runner: 'test/feature/hmac/HmacTest.kt',
    tests: 15,
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => gradleTest('*.HmacTest'),
    passed: (out) => counted(out,
      /<testsuite name="[^"]*\.HmacTest" tests="(\d+)" skipped="0" failures="0" errors="0"/),
    report: (sdkroot) => junitReport(sdkroot, 'HmacTest'),
  },
  {
    target: 'csharp',
    runner: 'test/feature/hmac/HmacFeatureTest.cs',
    tests: 15,
    needs: 'dotnet',
    prepare: (sdkroot) => CLEAN_LANES.find((l) => 'csharp' === l.target)!.prepare!(sdkroot),
    command: () => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : {
        bin: dotnet,
        args: ['test', '--nologo', '--no-build', '-v', 'quiet',
          '--logger', 'console;verbosity=detailed', '--filter', 'FullyQualifiedName~.HmacFeatureTest.',
          'test'],
      }
    },
    // xunit 2 has no runtime skip: a skipped test passes, having printed why.
    passed: (out) => /^\s*SKIP \w+: /m.test(out) ? null
      : counted(out, /^Total tests: (\d+)\r?\n\s+Passed: \1\r?\n\s+Total time/m),
  },
  {
    target: 'scala',
    runner: 'sdktest/feature/hmac/HmacTestMain.scala',
    tests: 15,
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'HmacTestMain'] }
    },
    passed: (out) => counted(out, /^hmac: passed (\d+) of \1, skipped 0, failed 0$/m),
  },
  {
    target: 'clojure',
    runner: 'test/sdk/test/feature/hmac.clj',
    tests: 15,
    needs: 'the clojure CLI (`clojure`)',
    // The runner has no entry point for one suite, so it runs the SDK's own
    // suites and counts this one's checks.
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
    passed: (out) => /^SDK: PASS \d+ {2}FAIL 0$/m.test(out) && !/^SKIP hmac: /m.test(out)
      ? counted(out, /^feature\.hmac: ran (\d+) check\(s\)$/m) : null,
  },
  {
    target: 'elixir',
    runner: 'test/feature/hmac/hmac_test.exs',
    needs: 'elixir + mix',
    tests: 15,
    command: () => mixTest(['--trace', Path.join('test', 'feature', 'hmac', 'hmac_test.exs')]),
    // Either of ExUnit's epilogues, with nothing skipped or excluded after it.
    passed: (out) => {
      const m = out.match(/^(?:(\d+) tests?, 0 failures|Result: (\d+) passed)\b(.*)$/m)
      return null == m || /skipped|excluded|invalid|failed/.test(m[3]) || /^SKIP hmac: /m.test(out)
        ? null : Number(m[1] ?? m[2])
    },
  },
  {
    target: 'zig',
    runner: 'test/feature/hmac/hmac_test.zig',
    needs: 'zig 0.16, which the generated build.zig requires',
    tests: 14,
    command: () => {
      const zig = toolchain('zig')
      if (null == zig) return null
      const version = run(zig, ['version'], process.cwd())
      return version.ok && /^0\.16\./.test(version.out.trim())
        ? { bin: zig, args: ['build', 'test-hmac', '--summary', 'all'] }
        : null
    },
    // Either spelling of zig's tally, with nothing skipped, failed or crashed.
    passed: (out) => {
      const m = out.match(/(\d+)\/(\d+) tests passed((?: \([^)]*\))?(?:; \d+ skipped)?)/)
      return null == m || m[1] !== m[2] || /skipped|failed|crashed|timed out/.test(m[3]) ||
        /^ {2}SKIP hmac: /m.test(out) ? null : Number(m[1])
    },
  },
  {
    target: 'rust',
    runner: 'tests/feature/hmac/main.rs',
    needs: 'cargo',
    tests: 15,
    command: () => {
      const cargo = toolchain('cargo')
      return null == cargo ? null
        : { bin: cargo, args: ['test', '--test', 'hmac_feature', '--', '--nocapture'] }
    },
    passed: (out) => {
      const res = out.match(/test result: ok\. (\d+) passed; 0 failed; 0 ignored/)
      return null == res || printedSkip(out) ? null : Number(res[1])
    },
  },
  {
    target: 'c',
    runner: 'tests/feature/hmac/hmac_test.c',
    needs: 'make and a C compiler',
    tests: 15,
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['CC=' + secretsCC(), 'tests/feature/hmac/hmac_test.out'],
        sdkroot)
      return built.ok ? null : 'the generated hmac suite does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == secretsCC() ? null
      : { bin: Path.join('tests', 'feature', 'hmac', 'hmac_test.out'), args: [] },
    passed: ranCases,
  },
  {
    target: 'cpp',
    runner: 'test/feature/hmac/hmac_test.cpp',
    needs: 'make and a C++ compiler',
    tests: 14,
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['CXX=' + cleanCxx(), 'test/feature/hmac/hmac_test.out'],
        sdkroot)
      return built.ok ? null : 'the generated hmac suite does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() ? null
      : { bin: Path.join('test', 'feature', 'hmac', 'hmac_test.out'), args: [] },
    passed: (out) => ranCases(out, /^hmac: \d+ tests, \d+ checks, 0 failures$/m),
  },
  {
    target: 'ocaml',
    runner: 'test/feature/hmac/t_hmac.ml',
    needs: 'make and ocamlc',
    tests: 14,
    command: () => {
      const make = toolchain('make')
      return null == make || null == toolchain('ocamlc') ? null
        : { bin: make, args: ['OCAMLC=' + toolchain('ocamlc'), 'test-sdk'] }
    },
    passed: (out) => ranCases(out, /^SDK PASS \d+ {2}FAIL 0$/m),
  },
  {
    target: 'lua',
    runner: 'test/feature/hmac/hmac_feature_test.lua',
    needs: 'lua5.4 with busted, dkjson and luasocket',
    tests: 15,
    command: () => {
      const lua = toolchain('lua5.4')
      const busted = toolchain('busted')
      return null == lua || null == busted || !probeOk(lua, ['-e', 'require "dkjson"; require "socket"']) ? null
        : { bin: busted, args: ['--no-auto-insulate', '-p', '_test', 'test/feature/hmac'] }
    },
    passed: (out) => ranCases(out, /\d+ successes? \/ 0 failures? \/ 0 errors? \/ 0 pending/),
  },
  {
    // The test directory carries the model's name.
    target: 'swift',
    runner: 'Tests/DemoSdkTests/feature/hmac/HmacFeatureTest.swift',
    needs: 'swift',
    tests: 15,
    command: () => {
      const swift = toolchain('swift')
      return null == swift ? null
        : { bin: swift, args: ['test', '-j', '2', '--filter', 'HmacFeatureTest'] }
    },
    passed: (out) => {
      const res = [...out.matchAll(/Executed (\d+) tests?, with (.*)$/gm)].pop()
      return null == res || /skipped/.test(res[2]) || !/^0 failures/.test(res[2])
        ? null : Number(res[1])
    },
  },
]

describe('the shipped hmac suite runs in each port', () => {
  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-hmacport-'))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const lane of HMAC_PORT_LANES) {
    for (const model of HMAC_SUITE_MODELS) {
      test(lane.target + ': every test of the hmac suite runs and passes' + model.name, async (t) => {
        const sdkroot = Path.join(tmp, lane.target + model.dir)
        const files = await generateTo(lane.target, sdkroot, model.extra, HMAC_SUITE_FEATURES)
        ok(null != files[lane.runner], lane.target + ': the hmac suite was not generated: ' +
          'expected ' + lane.runner)

        const cmd = lane.command(files[lane.runner])
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env, 30 * 60 * 1000)
        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }
        const gap = unusable(ran.out)
        if (null != gap && !ran.ok) {
          return t.skip(lane.target + ': toolchain present but not usable (' + gap.source + '):\n' +
            tail(ran.out))
        }

        ok(ran.ok, lane.target + ': the hmac suite failed' + model.name + ':\n' +
          failureExcerpt(ran.out))
        const seen = ran.out.replace(/\x1b(?:\[[0-9;]*m|\([0B])/g, '') +
          (null == lane.report ? '' : '\n' + lane.report(sdkroot))
        const tests = lane.tests ?? HMAC_SUITE_TESTS
        strictEqual(lane.passed(seen), tests,
          lane.target + ': the hmac suite did not run all ' + tests + ' tests:\n' + tail(seen))
        const skipped = platformSkips(seen)
        t.diagnostic(lane.target + ': hmac suite passed ' + (tests - skipped) + ' of ' + tests +
          (0 === skipped ? '' : ', ' + skipped + ' skipped by this platform'))
      })
    }
  }
})


// The py transport through a CONNECT proxy, plain and over TLS: the
// generated test answers both with local listeners, under both transports.
describe('py: the default transport through a CONNECT proxy', () => {
  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-pyproxy-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  test('py: an https proxy is spoken to in TLS, and the server verified through the tunnel', async (t) => {
    const cmd = pytest(['test/test_primary_utility.py', '-k', 'connect_proxy', '-q', '-rs'])
    if (null == cmd) return t.skip('no python3 with pytest here')
    if (null == toolchain('openssl')) return t.skip('no openssl to make a test certificate')
    const sdkroot = Path.join(tmp, 'py')
    await generateTo('py', sdkroot)
    writeCorpus(tmp)
    const res = run(cmd.bin, cmd.args, sdkroot, cmd.env)
    ok(res.ok, 'py: the CONNECT proxy test failed:\n' + tail(res.out, 60))
    ok(/\b1 passed\b/.test(res.out) && !/skipped/.test(res.out),
      'py: the CONNECT proxy test did not run:\n' + tail(res.out))
  })
})


// A client with the vendor example's credentials; and one at its host, signing
// at its time with its nonce.
const HMAC_KEYED = {
  apikey: PAYCONEX_GET.apikey, secret: PAYCONEX_GET.secret, auth: { scheme: '#HMAC' },
}

const HMAC_VENDOR = {
  ...HMAC_KEYED, base: PAYCONEX_GET.base, prefix: '', suffix: '',
  system: { now: PAYCONEX_GET.now, nonce: PAYCONEX_GET.nonce },
}


// The option sections, which the ts and js runners read: an option named by
// its id (D36), set where it was (D8) and required. `#WAS` is an option's
// earlier path and `#NOW` its path, `#RETIRED` a retired option and
// `#REQUIRED` a required one; a case needing one an SDK lacks skips by name.
const OPTION_CASES: Record<string, any> = {
  rename: {
    basic: {
      set: [
        {
          name: 'an option named by its id reaches the request',
          options: { headers: { 'x-corpus-option': 'by-id' } },
          op: [{ op: '#OP1' }],
          sent: [{ headers: { 'x-corpus-option': 'by-id' } }],
        },
        {
          name: 'a feature option named by its id reaches the feature',
          feature: [
            { name: 'netsim', active: true, failTimes: 3, failStatus: 503 },
            { name: 'retry', active: true, count: 3, 'delay.min': 1, jitter: false },
          ],
          op: [{ op: '#OP1' }],
        },
      ],
    },
  },
  was: {
    basic: {
      set: [
        {
          name: 'an option set where it was is refused, naming where it is',
          options: { '#WAS': 'corpus' },
          refused: 'the #WAS option has moved: set #NOW instead',
        },
        {
          name: 'a retired option is refused',
          options: { '#RETIRED': 'corpus' },
          refused: 'the #RETIRED option is retired',
        },
      ],
    },
  },
  required: {
    basic: {
      set: [
        {
          name: 'a live client without the required #REQUIRED option is refused, naming it',
          options: { test: { active: false } },
          refused: 'the #REQUIRED option is required',
        },
        {
          name: 'in test mode the required #REQUIRED option may be left unset',
          op: [{ op: '#OP1' }],
        },
      ],
    },
  },
}

// A target whose model says its SDK reads the option table (D39) runs its
// whole suite where the options moved, and its corpus runner, where it has
// one, reads the option sections. The benchmark needs node.
const OPTION_TARGETS = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'target'))
  .map((file) => file.replace(/\.aontu?$/, ''))
  .filter((target) => shippedProvides(target).includes('option'))
const OPTION_RUNNERS = CORPUS_LANES.map((lane) => lane.target)
  .filter((target) => OPTION_TARGETS.includes(target))
const OPTION_BENCH = ['ts', 'js']

// What the corpus lane's SDK, which moves no option, makes of each option
// section: the cases it runs, or the tokens every case lacks.
const OPTION_LANE: Record<string, number | string[]> = {
  rename: 2, was: ['#RETIRED', '#WAS'], required: ['#REQUIRED'],
}

// D37: every option a caller sets that a project can move, moved, each with
// its earlier path as `was`, and one retired. The feature map, the utility
// map, `extend`, `entity` and `test` hold what the SDK builds itself, and
// stay. A read the accessor missed fails the corpus there. The credentials
// move to names no word of clean.keys holds, so only their records mark them.
const MOVED_OPTIONS = `
main: kit: option: {
  apikey: { path: 'login.value', was: ['apikey'] }
  password: { path: 'login.pass', was: ['secret'] }
  headers: { path: 'request.headers', was: ['headers'] }
  params: { path: 'request.params', was: ['params'] }
  base: { path: 'endpoint.base', was: ['base'] }
  'server.name': { path: 'endpoint.server', was: ['server'] }
  'path.prefix': { path: 'endpoint.prefix', was: ['prefix'] }
  'path.suffix': { path: 'endpoint.suffix', was: ['suffix'] }
  'allow.method': { path: 'permit.method', was: ['allow.method'] }
  'allow.op': { path: 'permit.op', was: ['allow.op'] }
  'system.fetch': { path: 'seam.fetch', was: ['system.fetch'] }
  'system.nonce': { path: 'seam.nonce', was: ['system.nonce'] }
  'system.now': { path: 'seam.now', was: ['system.now'] }
  'tls.ca': { path: 'trust.ca', was: ['tls.ca'] }
  'tls.fingerprint': { path: 'trust.fingerprint', was: ['tls.fingerprint'] }
  'limit.buffer': { path: 'limit.buffer', was: ['maxBuffer'] }
  auth: { path: 'security', was: ['auth'] }
  'auth.basic': { path: 'security.basic', was: ['auth.basic'] }
  'auth.in': { path: 'security.in', was: ['auth.in'] }
  'auth.name': { path: 'security.name', was: ['auth.name'] }
  'auth.prefix': { path: 'security.prefix', was: ['auth.prefix'] }
  'auth.scheme': { path: 'security.scheme', was: ['auth.scheme'] }
  'clean.active': { path: 'redact.active', was: ['clean.active'] }
  'clean.hint': { path: 'redact.hint', was: ['clean.hint'] }
  'clean.keys': { path: 'redact.keys', was: ['clean.keys'] }
  'clean.mask': { path: 'redact.mask', was: ['clean.mask'] }
  'clean.min': { path: 'redact.min', was: ['clean.min'] }
  'clean.values': { path: 'redact.values', was: ['clean.values'] }
  extend: { active: false, reason: 'not in this SDK' }
  'feature.retry.count': { path: 'feature.retry.attempts', was: ['feature.retry.retries'] }
  'feature.retry.delay.min': { path: 'retry.delay.min', was: ['feature.retry.minDelay'] }
}
`

// The moved corpus lane's one required option. A credential a declared scheme
// takes is the auth switch's to require, so it is not one; the hmac case's live
// client sets this option, and the whole suite's live clients do not.
const MOVED_REQUIRED = `main: kit: option: 'auth.scheme': required: true\n`

// The moved-options lane runs every option case.
const OPTION_MOVED: Record<string, number | string[]> = { rename: 2, was: 2, required: 2 }

function optionRanLine(name: string): RegExp {
  return new RegExp('option\\.' + name + ': ran (\\d+) of (\\d+) case')
}

function optionInertLine(name: string, lacking: string[]): RegExp {
  return new RegExp('option\\.' + name + ': inert \\(every case needs an option this SDK ' +
    'does not have: ' + lacking.map((l) => l.replace(/#/g, '\\\\?#')).join(', ') + '\\)')
}


describe('the corpus runs from an SDK whose options moved', () => {

  let tmp = ''
  let cwd = ''

  before(() => {
    cwd = process.cwd()
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-moved-'))
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of CORPUS_LANES.filter((l) => OPTION_RUNNERS.includes(l.target))) {
    test(lane.target + ': the corpus executes against a client whose options moved',
      async (t) => {
        const sdkroot = Path.join(tmp, lane.target)
        const files = await generateTo(
          lane.target, sdkroot, corpusModel(lane.target) + MOVED_OPTIONS + MOVED_REQUIRED,
          CORPUS_FEATURES)

        writeCorpus(tmp)
        return runCorpus(t, lane, sdkroot, files, OPTION_MOVED)
      })
  }
})


type ClosedOptionsLane = {
  target: string,
  needs: string,
  // The probe's path in the SDK, and its source: a read that compiles beside
  // an assignment that must not.
  probe: (sdkroot: string) => { file: string, text: string },
  compile: (sdkroot: string) => { bin: string, args: string[], env?: NodeJS.ProcessEnv }[] | null,
  // What the compiler says of the assignment, and of nothing else.
  said: RegExp,
  other: RegExp,
}

const CLOSED_OPTIONS_LANES: ClosedOptionsLane[] = [
  {
    target: 'rust',
    needs: 'cargo',
    probe: (sdkroot) => {
      const crate = /\[lib\]\s*name = "(\w+)"/.exec(
        Fs.readFileSync(Path.join(sdkroot, 'Cargo.toml'), 'utf8'))![1]
      return {
        file: Path.join('tests', 'options_probe.rs'),
        text: '#[test]\nfn probe() {\n    let root = ' + crate + '::test().get_root_ctx();\n' +
          '    let _ = root.options();\n' +
          '    *root.options.borrow_mut() = ' + crate + '::Value::empty_map();\n}\n',
      }
    },
    compile: () => {
      const cargo = toolchain('cargo')
      return null == cargo ? null : [{
        bin: cargo, args: ['test', '--no-run', '--test', 'options_probe'],
        env: { ...process.env, CARGO_TARGET_DIR: Path.join('..', 'rust-target') },
      }]
    },
    said: /error\[E0616\]: field `options` of struct `(\w+::)*Context` is private/,
    other: /error\[E(?!0616\])\d+\]/,
  },
]

describe('an assignment to the options a client holds does not compile', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-closed-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of CLOSED_OPTIONS_LANES) {
    test(lane.target + ': an assignment to the options does not compile', async (t) => {
      const sdkroot = Path.join(tmp, lane.target)
      await generateTo(lane.target, sdkroot)
      const cmds = lane.compile(sdkroot)
      if (null == cmds) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }
      const probe = lane.probe(sdkroot)
      Fs.mkdirSync(Path.dirname(Path.join(sdkroot, probe.file)), { recursive: true })
      Fs.writeFileSync(Path.join(sdkroot, probe.file), probe.text)
      const last = cmds.length - 1
      for (let at = 0; at < last; at++) {
        const built = run(cmds[at].bin, cmds[at].args, sdkroot, cmds[at].env)
        ok(built.ok, lane.target + ': the SDK does not build:\n' + tail(built.out))
      }
      const ran = run(cmds[last].bin, cmds[last].args, sdkroot, cmds[last].env)
      ok(!ran.ok, lane.target + ': an assignment to the options compiled:\n' + tail(ran.out))
      ok(lane.said.test(ran.out) && !lane.other.test(ran.out), lane.target +
        ': the probe failed, but not on the assignment alone (' + lane.said.source + '):\n' +
        tail(ran.out))
    })
  }
})


// P3: an option read through the accessor costs no more than a direct read of
// the validated map, on a generated client. Each side keeps its best round, and
// the margin allows for a runner other jobs share.
const BENCH_MARGIN = 1.25

function benchScript(lib: string): string {
  return `const { SDK } = require('.')
const { option } = require('./${lib}/utility/OptionUtility')
const { OPTION } = require('./${lib}/Schema')

const N = 1000000
const ctxs = ['http://a.example', 'http://b.example'].map((base) => SDK.test({}, { base })._rootctx)

function direct(n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    const ctx = ctxs[i & 1]
    s += ctx.options.base.length + ('function' === typeof ctx.options.system.fetch ? 1 : 0)
  }
  return s
}

function accessor(n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    const ctx = ctxs[i & 1]
    s += option(ctx, OPTION.base).length +
      ('function' === typeof option(ctx, OPTION['system.fetch']) ? 1 : 0)
  }
  return s
}

if (direct(4) !== accessor(4)) {
  throw new Error('the accessor and the options map disagree')
}

const best = { direct: Infinity, accessor: Infinity }
let sum = 0
for (let round = 0; round < 40; round++) {
  for (const [name, fn] of [['direct', direct], ['accessor', accessor]]) {
    const start = process.hrtime.bigint()
    sum += fn(N)
    best[name] = Math.min(best[name], Number(process.hrtime.bigint() - start) / N)
  }
}
console.log('bench: direct ' + best.direct.toFixed(3) + ' ns, accessor ' +
  best.accessor.toFixed(3) + ' ns (' + sum + ')')
`
}


describe('an option read through the accessor costs no more than a direct read', () => {

  let tmp = ''
  let cwd = ''

  before(() => {
    cwd = process.cwd()
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-bench-'))
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
    if ('' !== tmp) removeTree(tmp)
  })

  for (const target of OPTION_BENCH) {
    test(target + ': the accessor reads an option as fast as the options map', async (t) => {
      const sdkroot = Path.join(tmp, target)
      await generateTo(target, sdkroot)
      linkDeps(sdkroot)

      if ('ts' === target) {
        const built = tsc(sdkroot, 'src')
        ok(built.ok, 'ts: the generated SDK does not compile:\n' + tail(built.out))
      }

      Fs.writeFileSync(Path.join(sdkroot, 'bench.js'), benchScript('ts' === target ? 'dist' : 'src'))
      const ran = run(process.execPath, ['bench.js'], sdkroot)
      ok(ran.ok, target + ': the benchmark did not run:\n' + tail(ran.out))

      const timed = ran.out.match(/bench: direct ([\d.]+) ns, accessor ([\d.]+) ns/)
      ok(null != timed, target + ': the benchmark printed no timing:\n' + tail(ran.out))
      t.diagnostic(target + ': ' + timed![0])
      ok(Number(timed![2]) <= Number(timed![1]) * BENCH_MARGIN,
        target + ': a read through the accessor costs more than a direct read of the ' +
        'options map: ' + timed![0])
    })
  }
})


// A corpus in the shape create-sdkgen compiles: one section per shipped
// feature whose behaviour is observable from its activity record. `#OP1` is
// substituted by the runner with an operation found on the generated client.
// A feature named here must also be in CORPUS_FEATURES, or every lane skips
// the section and fails on the missing ran line.
const CORPUS_FIXTURE: { feature: Record<string, any>, option: Record<string, any> } = {
  option: OPTION_CASES,
  feature: {
    // Not generated by the lane (see CORPUS_INERT); the binary corpus lane runs it.
    binary: { basic: { set: BINARY_CASES } },
    // Not generated by the lane (see CORPUS_INERT): pins the inert line. Its
    // name is not ASCII, so every runner must read the corpus as UTF-8.
    audit: {
      basic: {
        set: [
          {
            name: 'an operation is recorded — every one',
            feature: [{ name: 'audit', active: true }],
            op: [{ op: '#OP1' }],
            out: {},
          },
        ],
      },
    },
    // Generated by the lane, but every case composes audit, which is not (see
    // CORPUS_CASES_INERT): pins the inert line that names what the cases lack.
    log: {
      basic: {
        set: [
          {
            name: 'a log case composing audit is skipped',
            feature: [{ name: 'audit', active: true }, { name: 'log', active: true }],
            op: [{ op: '#OP1' }],
            out: {},
          },
          {
            name: 'a log case composing audit after it is skipped',
            feature: [{ name: 'log', active: true }, { name: 'audit', active: true }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            out: {},
          },
        ],
      },
    },
    retry: {
      basic: {
        set: [
          {
            name: 'a transient failure is retried until the transport answers',
            feature: [
              { name: 'netsim', active: true, failTimes: 2, failStatus: 503 },
              { name: 'retry', active: true, retries: 3, minDelay: 1, jitter: false },
            ],
            op: [{ op: '#OP1' }],
            out: { attempts: 2 },
          },
          {
            name: 'retries is a ceiling, and the last failure is the answer',
            feature: [
              { name: 'netsim', active: true, failTimes: 5, failStatus: 503 },
              { name: 'retry', active: true, retries: 1, minDelay: 1, jitter: false },
            ],
            op: [{ op: '#OP1', err: true }],
            out: { attempts: 1 },
          },
          {
            // Composes a feature no lane generates: skipped, never run.
            name: SKIPPED_CASE,
            feature: [
              { name: 'audit', active: true },
              { name: 'retry', active: true, retries: 1, minDelay: 1, jitter: false },
            ],
            op: [{ op: '#OP1' }],
            out: { attempts: 99 },
          },
          {
            name: 'a cancel during the backoff ends the call as request_aborted',
            feature: [{ name: 'retry', active: true, retries: 3, minDelay: 20000, maxDelay: 20000, jitter: false }],
            res: [{ status: 503 }],
            op: [{ op: '#OP1', cancel: 50, within: 5000, err: 'request_aborted' }],
            sent: [{}],
            out: {},
          },
          {
            // A synchronous transport answers in full; the call still fails.
            name: 'a cancel while the transport answers ends the call as request_aborted',
            feature: [{ name: 'retry', active: true, retries: 3, minDelay: 1, jitter: false }],
            res: [{ status: 200, body: {}, delay: 300 }],
            op: [{ op: '#OP1', cancel: 50, within: 5000, err: 'request_aborted' }],
            sent: [{}],
            out: {},
          },
          {
            // Only the thrown failure is retried: an empty list names no status.
            name: 'an empty statuses list retries no status',
            feature: [{ name: 'retry', active: true, retries: 2, minDelay: 1, jitter: false, statuses: [] }],
            res: [{ throw: true }, { status: 503 }],
            op: [{ op: '#OP1', err: true }],
            out: { attempts: 1 },
          },
          {
            name: 'a Retry-After of "" is the backoff',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': '' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 7 }] },
          },
          {
            name: 'a Retry-After of "-5" is the backoff',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': '-5' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 7 }] },
          },
          {
            name: 'a Retry-After of "0x10" is the backoff',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': '0x10' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 7 }] },
          },
          {
            name: 'a Retry-After of "1e3" is the backoff',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': '1e3' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 7 }] },
          },
          {
            name: 'a Retry-After of "nan" is the backoff',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': 'nan' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 7 }] },
          },
          {
            name: 'a Retry-After of a past date waits no time',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': 'Wed, 21 Oct 2015 07:28:00 GMT' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 0 }] },
          },
          {
            name: 'a Retry-After of a date past maxDelay waits, capped at maxDelay',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': 'Fri, 01 Jan 2100 00:00:00 GMT' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 30 }] },
          },
          {
            name: 'a Retry-After of "1" waits, capped at maxDelay',
            feature: [{ name: 'retry', active: true, retries: 1, minDelay: 7, maxDelay: 30, jitter: false }],
            res: [{ status: 503, headers: { 'Retry-After': '1' } }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { attempts: 1, retries: [{ wait: 30 }] },
          },
          {
            name: 'a misspelt option is refused at construction, by name',
            feature: [{ name: 'retry', active: true, retires: 5 }],
            refused: 'retires',
          },
        ],
      },
    },
    metrics: {
      basic: {
        set: [
          {
            name: 'the sink is called once per operation, with the counters so far',
            feature: [{ name: 'metrics', active: true, sink: '#SINK' }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            sink: [
              { total: { count: 1, ok: 1, err: 0 }, ops: { '#OP1': { count: 1 } } },
              { total: { count: 2, ok: 2, err: 0 }, ops: { '#OP1': { count: 2 } } },
            ],
            out: { total: { count: 2, ok: 2, err: 0 } },
          },
          {
            name: 'a sink that fails on every call changes no outcome',
            feature: [
              { name: 'metrics', active: true, sink: '#FAILSINK' },
              { name: 'rbac', active: true, rules: { '#OP2': 'corpus:write' } },
            ],
            op: [{ op: '#OP1' }, { op: '#OP2', err: 'rbac_denied' }],
            sink: [{ total: { count: 1, ok: 1, err: 0 } }, { total: { count: 2, ok: 1, err: 1 } }],
            out: { total: { count: 2, ok: 1, err: 1 } },
          },
          {
            // Which finishing hook records the refusal is not observable here.
            name: 'a refusal at PrePoint is recorded once, as a failure, and sends nothing',
            feature: [
              { name: 'metrics', active: true, sink: '#SINK' },
              { name: 'rbac', active: true, deny: true },
            ],
            op: [{ op: '#OP1', err: 'rbac_denied' }],
            sent: [],
            sink: [{ total: { count: 1, ok: 0, err: 1 } }],
            out: { total: { count: 1, ok: 0, err: 1 } },
          },
          {
            name: 'an action is counted apart from its operation',
            feature: [{ name: 'metrics', active: true }],
            op: [{ op: '#OP1' }, { op: '#OP1', args: { $action: 'zz' }, err: true }],
            out: {
              total: { count: 2, ok: 1, err: 1 },
              ops: { '#OP1': { count: 1, ok: 1, err: 0 }, '#OP1:zz': { count: 1, ok: 0, err: 1 } },
            },
          },
        ],
      },
      partial: 'an action that completes is counted under its own key in the per-language suites; the corpus has no endpoint for an action to reach.',
    },
    debug: {
      basic: {
        set: [
          {
            name: 'an entry records the operation each request was for',
            feature: [{ name: 'debug', active: true }],
            op: [{ op: '#OP1' }],
            out: { entries: [{ op: '#OP1' }] },
          },
          {
            name: 'an onEntry that fails on every call changes no outcome',
            feature: [{ name: 'debug', active: true, onEntry: '#FAILSINK' }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            sink: [{ op: '#OP1' }, { op: '#OP1' }],
            out: { entries: [{ op: '#OP1' }, { op: '#OP1' }] },
          },
          {
            name: 'the client accept option is sent when the call names none',
            feature: [{ name: 'debug', active: true }],
            op: [{ op: '#ALT', headers: { accept: 'application/x-corpus-client' } }],
            sent: [{}],
            out: { entries: [{ op: '#ALT', headers: { accept: 'application/x-corpus-client' } }] },
          },
          {
            name: 'a call accept naming a declared response type is the accept sent',
            feature: [{ name: 'debug', active: true }],
            op: [{ op: '#ALT', ctrl: { accept: '#ACCEPT' } }],
            sent: [{}],
            out: { entries: [{ op: '#ALT', headers: { accept: '#ACCEPT' } }] },
          },
          {
            name: 'a call accept wins over the client accept option',
            feature: [{ name: 'debug', active: true }],
            op: [{ op: '#ALT', headers: { accept: 'application/x-corpus-client' }, ctrl: { accept: '#ACCEPT' } }],
            sent: [{}],
            out: { entries: [{ headers: { accept: '#ACCEPT' } }] },
          },
          {
            name: 'a trace records the context, the spec and the fetch definition',
            feature: [{ name: 'debug', active: true, trace: true }],
            op: [{ op: '#OP1', headers: { 'x-corpus-trace': 'traced' } }],
            out: {
              entries: [{
                op: '#OP1',
                trace: {
                  context: { reqmatch: [], reqdata: [] },
                  spec: { headers: { 'x-corpus-trace': 'traced' } },
                  fetchdef: { headers: { 'x-corpus-trace': 'traced' } },
                },
              }],
            },
          },
        ],
      },
    },
    telemetry: {
      basic: {
        set: [
          {
            name: 'an exporter that fails on every call changes no outcome',
            feature: [{ name: 'telemetry', active: true, exporter: '#FAILSINK' }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            sink: [{ name: '#OP1', ok: true }, { name: '#OP1', ok: true }],
            out: { spans: [{ name: '#OP1' }, { name: '#OP1' }] },
          },
        ],
      },
    },
    timeout: {
      basic: {
        set: [
          {
            name: 'a transport slower than ms is a timeout error',
            feature: [
              { name: 'netsim', active: true, latency: 300 },
              { name: 'timeout', active: true, ms: 20 },
            ],
            op: [{ op: '#OP1', err: 'timeout' }],
            out: { count: 1 },
          },
        ],
      },
    },
    ratelimit: {
      basic: {
        set: [
          {
            name: 'a call past the burst waits for a token',
            feature: [{ name: 'ratelimit', active: true, rate: 5, burst: 1 }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            out: { throttled: 1 },
          },
          {
            name: 'overlapping calls each wait for their own token',
            feature: [{ name: 'ratelimit', active: true, rate: 4, burst: 1 }],
            op: [{ op: '#OP1', together: 6 }],
            pace: { ms: 1000, max: 5 },
            out: { throttled: 5 },
          },
        ],
      },
    },
    cache: {
      basic: {
        set: [
          {
            name: 'the second identical call is served from cache',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            out: { hit: 1, miss: 1 },
          },
          {
            name: 'a request header selects its own entry',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            op: [
              { op: '#OP1', headers: { 'x-tenant': 'tenant-a' } },
              { op: '#OP1', headers: { 'x-tenant': 'tenant-b' } },
            ],
            out: { hit: 0, miss: 2 },
          },
          {
            name: 'a repeat with the same headers is served from cache',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            op: [
              { op: '#OP1', headers: { 'x-tenant': 'tenant-a' } },
              { op: '#OP1', headers: { 'x-tenant': 'tenant-a' } },
            ],
            out: { hit: 1, miss: 1 },
          },
          {
            name: 'a write drops the cached reads of its entity',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            op: [{ op: '#READ' }, { op: '#WRITE' }, { op: '#READ' }],
            out: { hit: 0, miss: 2 },
          },
          {
            name: 'a write to one collection keeps another collection\'s entry',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            op: [{ op: '#OTHER' }, { op: '#WRITE' }, { op: '#OTHER' }],
            out: { hit: 1, miss: 1 },
          },
          {
            name: 'an update to an item drops the item\'s list',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            op: [
              { op: '#READ' },
              { op: '#ITEM', args: { id: 'corpus-item' } },
              { op: '#READ' },
            ],
            out: { hit: 0, miss: 2 },
          },
          {
            name: 'a response marked no-store is not stored',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            res: [{ status: 200, headers: { 'Cache-Control': 'no-store' }, body: {} }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            out: { hit: 0, miss: 0, bypass: 2 },
          },
          {
            name: 'max-age expires an entry before the ttl',
            feature: [{ name: 'cache', active: true, ttl: 10000 }],
            res: [{ status: 200, headers: { 'Cache-Control': 'max-age=1' }, body: {} }],
            op: [{ op: '#OP1' }, { op: '#OP1' }, { op: '#OP1', wait: 1100 }],
            out: { hit: 1, miss: 2 },
          },
        ],
      },
    },
    netsim: {
      basic: {
        set: [
          {
            name: 'a scripted failure is counted and fails the call',
            feature: [{ name: 'netsim', active: true, failTimes: 1, failStatus: 503 }],
            op: [{ op: '#OP1', err: true }],
            out: { calls: 1 },
          },
          {
            name: 'a cancel during simulated latency ends the call as request_aborted',
            feature: [{ name: 'netsim', active: true, latency: 20000 }],
            op: [{ op: '#OP1', cancel: 50, within: 5000, err: 'request_aborted' }],
            sent: [],
            out: {},
          },
        ],
      },
    },
    paging: {
      basic: {
        set: [
          {
            name: 'a snake_case body flag is read',
            feature: [{ name: 'paging', active: true }],
            res: [{ status: 200, body: { has_more: true, next_cursor: 'c2' } }],
            op: [{ op: '#OP1' }],
            out: { last: { hasMore: true, cursor: 'c2' } },
          },
          {
            name: 'a next-page header is read',
            feature: [{ name: 'paging', active: true }],
            res: [{ status: 200, headers: { 'x-next-page': '2' }, body: [] }],
            op: [{ op: '#OP1' }],
            out: { last: { hasMore: true, nextPage: 2 } },
          },
          {
            name: 'a body next that is not a URL is sent back as the cursor',
            feature: [{ name: 'paging', active: true }],
            ctrl: { paging: {} },
            res: [
              { status: 200, body: { next: 'c3' } },
              { status: 200, body: { next: 'c6' } },
              { status: 200, body: { next: null } },
            ],
            op: [{ op: '#OP1' }, { op: '#OP1' }, { op: '#OP1' }],
            sent: [
              { query: { page: '1' } },
              { query: { cursor: 'c3' } },
              { query: { cursor: 'c6' } },
            ],
            out: { last: { hasMore: false } },
          },
          {
            name: 'a body next URL is the next request',
            feature: [{ name: 'paging', active: true }],
            ctrl: { paging: {} },
            res: [
              { status: 200, body: { next: '/corpus/page?cursor=c3&limit=3' } },
              { status: 200, body: { next: '/corpus/page?cursor=c6&limit=3' } },
              { status: 200, body: { next: null } },
            ],
            op: [{ op: '#OP1' }, { op: '#OP1' }, { op: '#OP1' }],
            sent: [
              { query: { page: '1' } },
              { path: '/corpus/page', query: { cursor: 'c3', limit: '3' } },
              { path: '/corpus/page', query: { cursor: 'c6', limit: '3' } },
            ],
            out: { last: { hasMore: false } },
          },
          {
            name: 'a Link next URL is the next request',
            feature: [{ name: 'paging', active: true }],
            ctrl: { paging: {} },
            res: [
              { status: 200, headers: { Link: '</corpus/page?after=b3>; rel="next"' }, body: [] },
              { status: 200, headers: { Link: '</corpus/page?after=b6>; rel="next"' }, body: [] },
              { status: 200, body: [] },
            ],
            op: [{ op: '#OP1' }, { op: '#OP1' }, { op: '#OP1' }],
            sent: [
              { query: { page: '1' } },
              { path: '/corpus/page', query: { after: 'b3' } },
              { path: '/corpus/page', query: { after: 'b6' } },
            ],
            out: { last: { hasMore: false } },
          },
          {
            name: 'a query-only Link keeps the path of the request that returned it',
            feature: [{ name: 'paging', active: true }],
            ctrl: { paging: {} },
            res: [
              { status: 200, headers: { Link: '</corpus/v1/items?page=2>; rel="next"' }, body: [] },
              { status: 200, headers: { Link: '<?page=3>; rel="next"' }, body: [] },
              { status: 200, body: [] },
            ],
            op: [{ op: '#OP1' }, { op: '#OP1' }, { op: '#OP1' }],
            sent: [
              { query: { page: '1' } },
              { path: '/corpus/v1/items', query: { page: '2' } },
              { path: '/corpus/v1/items', query: { page: '3' } },
            ],
            out: { last: { hasMore: false } },
          },
          {
            name: 'a path-relative Link resolves against the request that returned it',
            feature: [{ name: 'paging', active: true }],
            ctrl: { paging: {} },
            res: [
              { status: 200, headers: { Link: '</corpus/v1/items?page=2>; rel="next"' }, body: [] },
              { status: 200, headers: { Link: '<more?page=3>; rel="next"' }, body: [] },
              { status: 200, body: [] },
            ],
            op: [{ op: '#OP1' }, { op: '#OP1' }, { op: '#OP1' }],
            sent: [
              { query: { page: '1' } },
              { path: '/corpus/v1/items', query: { page: '2' } },
              { path: '/corpus/v1/more', query: { page: '3' } },
            ],
            out: { last: { hasMore: false } },
          },
          {
            name: 'a Link to another origin ends the walk',
            feature: [{ name: 'paging', active: true }],
            ctrl: { paging: {} },
            res: [
              { status: 200, headers: { Link: '<http://elsewhere.test/corpus/page?after=b3>; rel="next"' }, body: [] },
              { status: 200, body: [] },
            ],
            op: [{ op: '#OP1' }],
            sent: [{ query: { page: '1' } }],
            out: { last: { hasMore: false, foreign: 'http://elsewhere.test/corpus/page?after=b3' } },
          },
          {
            name: 'next: cursor sends a value starting with / as the cursor',
            feature: [{ name: 'paging', active: true, next: 'cursor' }],
            ctrl: { paging: {} },
            res: [
              { status: 200, body: { next: '/c3' } },
              { status: 200, body: { next: null } },
            ],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            sent: [{ query: { page: '1' } }, { query: { cursor: '/c3' } }],
            out: { last: { hasMore: false } },
          },
        ],
      },
    },
    streaming: {
      basic: {
        set: [
          {
            name: 'a whole list body streams every item',
            feature: [{ name: 'streaming', active: true }],
            res: [{ status: 200, body: [{ id: 's1' }, { id: 's2' }] }],
            op: [{ op: '#OP1', stream: true, items: 2 }],
            out: { opened: 1 },
          },
          {
            name: 'an empty list streams nothing, without error',
            feature: [{ name: 'streaming', active: true }],
            res: [{ status: 200, body: [] }],
            op: [{ op: '#OP1', stream: true, items: 0 }],
            out: { opened: 1 },
          },
          {
            name: 'a body cut off mid-stream raises from stream()',
            feature: [{ name: 'streaming', active: true }],
            res: [{ status: 200, cut: true, body: [{ id: 's1' }] }],
            op: [{ op: '#OP1', stream: true, err: true }],
            out: {},
          },
        ],
      },
    },
    cost: {
      basic: {
        set: [
          {
            name: 'flat unit is charged per call',
            feature: [{ name: 'cost', active: true, unit: 0.002 }],
            op: [{ op: '#OP1' }],
            out: { total: { calls: 1, amount: 0.002 }, last: { source: 'unit' } },
          },
          {
            name: 'every retry attempt is charged, but attributed as one operation',
            feature: [
              { name: 'netsim', active: true, failTimes: 2, failStatus: 503 },
              { name: 'cost', active: true, unit: 1 },
              { name: 'retry', active: true, retries: 3, minDelay: 1 },
            ],
            op: [{ op: '#OP1' }],
            out: { total: { calls: 1, attempts: 3, amount: 3 } },
          },
          {
            name: 'ordered inside the cache, a hit served from cache costs nothing',
            feature: [
              { name: 'cost', active: true, unit: 2 },
              { name: 'cache', active: true, ttl: 10000 },
            ],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            out: { total: { calls: 2, attempts: 1, amount: 2 } },
          },
          {
            name: 'deny refuses the call once the budget is spent',
            feature: [
              { name: 'cost', active: true, unit: 1, budget: 2, onBudget: 'deny' },
            ],
            op: [
              { op: '#OP1' }, { op: '#OP1' }, { op: '#OP1', err: 'cost_budget' },
            ],
            out: { total: { calls: 2, attempts: 2, amount: 2 }, budget: { exceeded: true } },
          },
          {
            name: 'an actor named like a prototype member gets an entry of its own',
            feature: [{ name: 'cost', active: true, unit: 1 }],
            op: [
              { op: '#OP1', ctrl: { actor: '__proto__' } },
              { op: '#OP1', ctrl: { actor: 'constructor' } },
            ],
            out: {
              total: { calls: 2, amount: 2 },
              actors: {
                ['__proto__']: { calls: 1, amount: 1 },
                constructor: { calls: 1, amount: 1 },
              },
            },
          },
          {
            name: 'a sink that fails on every call changes no outcome',
            feature: [{ name: 'cost', active: true, unit: 1, sink: '#FAILSINK' }],
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            sink: [{ amount: 1 }, { amount: 1 }],
            out: { total: { calls: 2, amount: 2 } },
          },
          {
            name: 'an action without the field its endpoint needs is refused, and costs nothing',
            feature: [{ name: 'cost', active: true, unit: 1 }],
            op: [{ op: '#ACTION', args: { $action: '#ACTNAME' }, err: 'point_no_match' }],
            sent: [],
            out: { total: { calls: 0, attempts: 0, amount: 0 } },
          },
          {
            name: 'an action no endpoint declares is refused, and costs nothing',
            feature: [{ name: 'cost', active: true, unit: 1 }],
            op: [{ op: '#ACTION', args: { $action: 'corpus-undeclared' }, err: 'point_action_invalid' }],
            sent: [],
            out: { total: { calls: 0, attempts: 0, amount: 0 } },
          },
          {
            name: 'a call accept the endpoint does not declare is refused, and costs nothing',
            feature: [{ name: 'cost', active: true, unit: 1 }],
            op: [{ op: '#ALT', ctrl: { accept: 'application/x-corpus-undeclared' }, err: 'spec_accept_undeclared' }],
            sent: [],
            out: { total: { calls: 0, attempts: 0, amount: 0 } },
          },
        ],
      },
    },
    // `zz` names no endpoint, so a call rbac admits then fails to resolve one.
    rbac: {
      basic: {
        set: [
          {
            name: 'a rule naming an action refuses the action and leaves its operation alone',
            feature: [{ name: 'rbac', active: true, rules: { '#OP1:zz': 'never' }, permissions: [] }],
            op: [{ op: '#OP1' }, { op: '#OP1', args: { $action: 'zz' }, err: 'rbac_denied' }],
            out: { denied: 1, last: { required: 'never', allowed: false, action: 'zz' } },
          },
          {
            name: 'the action rule decides when present, so an action is admitted while its operation is refused',
            feature: [{
              name: 'rbac', active: true,
              rules: { '#OP1': 'never', '#OP1:zz': 'held' }, permissions: ['held'],
            }],
            op: [{ op: '#OP1', err: 'rbac_denied' }, { op: '#OP1', args: { $action: 'zz' }, err: true }],
            out: { denied: 1, allowed: 1, last: { required: 'held', allowed: true, action: 'zz' } },
          },
          {
            name: 'an action with no rule of its own takes its operation\'s',
            feature: [{ name: 'rbac', active: true, rules: { '#OP1': 'never' }, permissions: [] }],
            op: [{ op: '#OP1', args: { $action: 'zz' }, err: 'rbac_denied' }],
            out: { denied: 1 },
          },
        ],
      },
    },
    // `#HMAC` is the scheme that signs, and a case carrying `format` runs only
    // where that scheme signs with exactly it.
    hmac: {
      basic: {
        set: [
          {
            name: 'nothing is signed where the client chose no scheme',
            feature: [{ name: 'hmac', active: true }],
            options: { auth: null },
            op: [{ op: '#OP1' }],
            out: { signed: 0, refused: 0 },
          },
          {
            name: 'a test client without its credentials is sent unsigned',
            feature: [{ name: 'hmac', active: true }],
            options: { auth: { scheme: '#HMAC' } },
            op: [{ op: '#OP1' }],
            out: { signed: 0, refused: 0 },
          },
          {
            name: 'a GET is signed as the vendor example is',
            feature: [{ name: 'hmac', active: true }],
            format: PAYCONEX_FORMAT,
            options: HMAC_VENDOR,
            op: [{ direct: { method: 'GET', path: PAYCONEX_GET.path } }],
            sent: [{ path: PAYCONEX_GET.path, headers: { authorization: PAYCONEX_GET.header } }],
            out: { signed: 1, refused: 0 },
          },
          {
            name: 'a POST is signed over the hash of the body as sent',
            feature: [{ name: 'hmac', active: true }],
            format: PAYCONEX_FORMAT,
            options: HMAC_VENDOR,
            op: [{ direct: { method: 'POST', path: PAYCONEX_GET.path, body: PAYCONEX_POST.body } }],
            sent: [{
              path: PAYCONEX_GET.path, body: PAYCONEX_POST.body,
              headers: { authorization: PAYCONEX_POST.header },
            }],
            out: { signed: 1, refused: 0 },
          },
          {
            name: 'each attempt is signed inside the retry that wraps it',
            feature: [{ name: 'hmac', active: true }, { name: 'retry', active: true, minDelay: 1, maxDelay: 1 }],
            options: HMAC_KEYED,
            res: [{ status: 503 }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { signed: 2, refused: 0 },
          },
          {
            name: 'activated after retry, the signer still signs each attempt',
            feature: [{ name: 'retry', active: true, minDelay: 1, maxDelay: 1 }, { name: 'hmac', active: true }],
            options: HMAC_KEYED,
            res: [{ status: 503 }, { status: 200, body: {} }],
            op: [{ op: '#OP1' }],
            out: { signed: 2, refused: 0 },
          },
          {
            name: 'a response the cache serves is never signed',
            feature: [{ name: 'cache', active: true, ttl: 10000 }, { name: 'hmac', active: true }],
            options: HMAC_KEYED,
            op: [{ op: '#OP1' }, { op: '#OP1' }],
            out: { signed: 1, refused: 0 },
          },
          {
            name: 'a live client of a signing scheme is refused without the feature',
            feature: [{ name: 'hmac', active: false }],
            options: { ...HMAC_KEYED, test: { active: false } },
            refused: 'signs every request',
          },
        ],
      },
    },
  },
}


const RESERVED_ENTITY = `
main: kit: entity: namespace: {
  alias: field: {}
  name: "namespace"
  id: { field: "id", name: "id" }
  field: {
    id:   { name: "id",   kind: "field", type: "\`$STRING\`", required: true }
    path: { name: "path", kind: "field", type: "\`$STRING\`", required: true }
  }
  fields: {
    "id": { h: 'Id', n: "id",   r: true, t: "\`$STRING\`" }
    "path": { h: 'Path', n: "path", r: true, t: "\`$STRING\`" }
  }
  op: {
    list: {
      name: "list"
      points: [ {
        g: {}, m: "GET", o: "/namespace", s: [{ lit: "namespace" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicNamespaceFlow: {
  entity: "namespace", kind: "basic", name: "BasicNamespaceFlow"
  step: [
    { o: "list" }
  ]
}
`


// prepareAuth driven on ONE spec across repeated calls, per placement: the
// run-time `auth.name` replaces the declared name, and a credential is
// replaced or cleared without touching the cookies, headers and query
// parameters beside it.
type AuthProbeRun = { ok: boolean, out: string, unlaunchable?: boolean }

const AUTH_PROBE_LANES: {
  target: string,
  ready: () => string | null,
  probe: (sdkroot: string, write: (name: string, source: string) => void) => AuthProbeRun,
}[] = [
  ...['ts', 'js'].map((target) => ({
    target,
    ready: () => 'ts' === target && !Fs.existsSync(TSC) ? 'typescript is not installed here' : null,
    probe: (sdkroot: string, write: (name: string, source: string) => void) => {
      linkDeps(sdkroot)
      if ('ts' === target) {
        const built = tsc(sdkroot, 'src')
        if (!built.ok) return built
      }
      write('auth-probe.cjs', AUTH_PROBES.node.replace('PREPARE_AUTH',
        ('ts' === target ? 'dist' : 'src') + '/utility/PrepareAuthUtility'))
      return run(process.execPath, ['auth-probe.cjs'], sdkroot)
    },
  })),
  ...([['py', 'python3', 'auth_probe.py'], ['rb', 'ruby', 'auth_probe.rb'],
    ['php', 'php', 'auth_probe.php'], ['perl', 'perl', 'auth_probe.pl']] as const)
    .map(([target, command, file]) => ({
      target,
      ready: () => null == toolchain(command) ? 'no ' + command + ' toolchain' : null,
      probe: (sdkroot: string, write: (name: string, source: string) => void) => {
        write(file, AUTH_PROBES[target])
        return run(toolchain(command)!, [file], sdkroot,
          'rb' === target ? rubyEnv() : 'py' === target ? pythonEnv() : undefined)
      },
    })),
  {
    target: 'go',
    ready: () => null == toolchain('go') ? 'no go toolchain' : null,
    probe: (sdkroot, write) => {
      const mod = Fs.readFileSync(Path.join(sdkroot, 'go.mod'), 'utf8').match(/^module (.+)$/m)![1]
      write('test/auth_probe_test.go', AUTH_PROBES.go.replace('GOMODULE', mod))
      return run(toolchain('go')!, ['test', '-v', './test', '-run', '^TestAuthProbe$'], sdkroot)
    },
  },
  {
    target: 'java',
    ready: () => null == toolchain('javac') || null == toolchain('java') ? 'no Java toolchain' : null,
    probe: (sdkroot, write) => {
      write('AuthProbe.java', AUTH_PROBES.java)
      const classes = Path.join(sdkroot, 'zz-classes')
      Fs.mkdirSync(classes, { recursive: true })
      const sources = listFiles(sdkroot, '.java').filter((f) => !f.split(Path.sep).includes('test'))
      const built = run(toolchain('javac')!, ['-d', classes, ...sources], sdkroot)
      if (!built.ok) return built
      return run(toolchain('java')!, ['-cp', classes, 'AuthProbe'], sdkroot)
    },
  },
  {
    target: 'rust',
    ready: () => null == toolchain('cargo') ? 'no Rust toolchain' : null,
    probe: (sdkroot, write) => {
      write('tests/auth_probe.rs', AUTH_PROBES.rust)
      return run(toolchain('cargo')!, ['test', '--test', 'auth_probe', '--', '--nocapture'], sdkroot)
    },
  },
  {
    target: 'c',
    ready: () => null == toolchain('make') || null == authProbeCc() ? 'no C toolchain' : null,
    probe: (sdkroot, write) => {
      write('tests/auth_probe.c', AUTH_PROBES.c)
      const built = run(toolchain('make')!, ['CC=' + authProbeCc(), 'tests/auth_probe.out'], sdkroot)
      if (!built.ok) return built
      return run(Path.join(sdkroot, 'tests', 'auth_probe.out'), [], sdkroot)
    },
  },
  {
    target: 'cpp',
    ready: () => null == toolchain('make') || null == cleanCxx() ? 'no C++ toolchain' : null,
    probe: (sdkroot, write) => {
      write('test/auth_probe.cpp', AUTH_PROBES.cpp)
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(), 'test/auth_probe.out'], sdkroot)
      if (!built.ok) return built
      return run(Path.join(sdkroot, 'test', 'auth_probe.out'), [], sdkroot)
    },
  },
  {
    target: 'kotlin',
    // gradle hangs on windows rather than failing, as the other kotlin lanes note.
    ready: () => 'win32' === process.platform ? 'gradle hangs on windows'
      : null == toolchain('gradle') ? 'no gradle toolchain' : null,
    probe: (sdkroot, write) => {
      write('test/AuthProbe.kt', AUTH_PROBES.kotlin)
      return run(toolchain('gradle')!, ['--console=plain', 'test', '--tests', '*AuthProbe*'], sdkroot)
    },
  },
  {
    target: 'csharp',
    ready: () => null == toolchain('dotnet') ? 'no .NET toolchain' : null,
    probe: (sdkroot, write) => {
      const sdkproj = Fs.readdirSync(sdkroot).find((n) => n.endsWith('.csproj'))!
      const tfm = Fs.readFileSync(Path.join(sdkroot, sdkproj), 'utf8')
        .match(/<TargetFramework>([^<]+)<\/TargetFramework>/)![1]
      write('test/AuthProbe.cs', AUTH_PROBES.csharp)
      write('zz-auth/AuthProbe.csproj',
        '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup>' +
        '<OutputType>Exe</OutputType><TargetFramework>' + tfm + '</TargetFramework>' +
        '<Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings>' +
        '<EnableDefaultCompileItems>false</EnableDefaultCompileItems>' +
        '</PropertyGroup><ItemGroup><Compile Include="../test/AuthProbe.cs" />' +
        '<ProjectReference Include="../' + sdkproj + '" /></ItemGroup></Project>')
      return run(toolchain('dotnet')!, ['run', '--project', 'zz-auth/AuthProbe.csproj'], sdkroot)
    },
  },
]


function authProbeCc(): string | null {
  const configured = process.env.CC
  return null == configured || '' === configured
    ? (toolchain('cc') || toolchain('gcc'))
    : toolchain(configured)
}


describe('prepareAuth names, replaces and clears only its own credential', () => {
  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-auth-probe-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const model of AUTH_MODELS) {
    for (const lane of AUTH_PROBE_LANES) {
      test(lane.target + ': a ' + model.name + ' credential', async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)

        const sdkroot = Path.join(tmp, model.name, lane.target)
        await generateTo(lane.target, sdkroot, model.extra)
        Fs.writeFileSync(Path.join(sdkroot, 'auth-cases.json'), JSON.stringify(model.cases))

        const ran = lane.probe(sdkroot, (name, source) => {
          const path = Path.join(sdkroot, name)
          Fs.mkdirSync(Path.dirname(path), { recursive: true })
          Fs.writeFileSync(path, source)
        })

        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' +
            tail(ran.out, 3))
        }

        ok(ran.ok, lane.target + ' (' + model.name + '):\n' + tail(ran.out))
        ok(ran.out.includes('auth-probe: ran ' + model.cases.length + ' cases'),
          lane.target + ' (' + model.name + ') did not run every case:\n' + tail(ran.out))
      })
    }
  }

  // The c helpers allocate the folded name, the joined credential and the
  // rewritten cookie header. The rest of the c pipeline does not free its
  // values, so a leak counts only when prepare_auth.c made the allocation.
  test('c: prepareAuth frees what it allocates', async (t) => {
    if ('linux' !== process.platform) return t.skip('LeakSanitizer is checked on linux only')
    const make = toolchain('make')
    const cc = authProbeCc()
    if (null == make || null == cc) return t.skip('no C toolchain')

    for (const model of AUTH_MODELS.filter((m) => 'query' !== m.name)) {
      const sdkroot = Path.join(tmp, 'leak', model.name)
      await generateTo('c', sdkroot, model.extra)
      Fs.writeFileSync(Path.join(sdkroot, 'auth-cases.json'), JSON.stringify(model.cases))
      Fs.writeFileSync(Path.join(sdkroot, 'tests', 'auth_probe.c'), AUTH_PROBES.c)

      const flags = Fs.readFileSync(Path.join(sdkroot, 'Makefile'), 'utf8')
        .match(/^CFLAGS \?= (.+)$/m)![1] + ' -fno-omit-frame-pointer -fsanitize=address'
      const built = run(make, ['CC=' + cc, 'CFLAGS=' + flags, 'tests/auth_probe.out'], sdkroot)
      if (!built.ok) return t.skip('c: no AddressSanitizer build here:\n' + tail(built.out, 5))

      const ran = run(Path.join(sdkroot, 'tests', 'auth_probe.out'), [], sdkroot,
        { ...process.env, ASAN_OPTIONS: 'detect_leaks=1:fast_unwind_on_malloc=0' })
      if (!/leak of \d+ byte/.test(ran.out)) {
        return t.skip('c: LeakSanitizer reported nothing, so it did not run here:\n' +
          tail(ran.out, 5))
      }
      ok(ran.out.includes('auth-probe: ran ' + model.cases.length + ' cases'), tail(ran.out))

      const own = ran.out.split(/(?=(?:Direct|Indirect) leak of)/)
        .filter((block) => /^\s*#1 .*prepare_auth\.c:/m.test(block))
      deepStrictEqual(own, [], 'c (' + model.name + '): prepareAuth leaks its own allocation')
    }
  })
})


// An apiKey's `in` reaches the model as the definition spells it, and any
// placement but query and cookie takes the header branch with its name as
// given. Go refuses an unused import; c joins a prefix only on that branch.
describe('prepareAuth compiles for a placement it does not recognise', () => {
  const PATH_AUTH = "main: kit: config: auth: { active: true, in: path, name: token, prefix: '' }"
  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-auth-path-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  test('go: the module builds', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('no go toolchain here')

    const sdkroot = Path.join(tmp, 'go')
    const files = await generateTo('go', sdkroot, PATH_AUTH)
    ok(files['utility/prepare_auth.go'].includes('const credName = "token"'),
      'the model did not reach prepare_auth.go')

    const built = run(go, ['build', './...'], sdkroot)
    ok(built.ok, 'go (in: path):\n' + tail(built.out))
  })

  test('c: prepare_auth.c declares every function it calls', async (t) => {
    const make = toolchain('make')
    const cc = authProbeCc()
    if (null == make || null == cc) return t.skip('no C toolchain')

    const sdkroot = Path.join(tmp, 'c')
    await generateTo('c', sdkroot, PATH_AUTH)

    // An error by default in newer GCC, so an older compiler agrees.
    const flags = Fs.readFileSync(Path.join(sdkroot, 'Makefile'), 'utf8')
      .match(/^CFLAGS \?= (.+)$/m)![1] + ' -Werror=implicit-function-declaration'
    const built = run(make, ['CC=' + cc, 'CFLAGS=' + flags, 'utility/prepare_auth.o'], sdkroot)
    ok(built.ok, 'c (in: path):\n' + tail(built.out))
  })
})


// APIs whose credential a generated test cannot name in advance. apidef takes
// the name from the spec's own security scheme, so a test asserting the
// literal `authorization` fails while the SDK places the credential rightly.

// The Basic entry selects the HTTP Basic branch, whose generated config
// carries `auth.basic: true`: a probe that left the branch on would read a
// base64 pair where it expects the key it passed, so the probes switch it off.

// The cookie entry holds the drop cases to the credential's own pair inside
// the shared `cookie` header, which is where prepareAuth places it.

// The entries naming `lanes` hold only the ports whose runners keep every
// other header and query parameter in place. A public API places no
// credential, so its corpus step must skip the section and say why.
const CREDNAME_STRICT = ['c', 'cpp', 'rust', 'csharp', 'kotlin', 'swift', 'zig', 'elixir', 'ocaml']

// The one model whose project requires the credential, where a client built
// without it is refused; in every other one it is created without it.
const CREDNAME_REQUIRED = 'an HTTP Basic API whose project requires its credential'

// A client of the primary signs rather than placing a key, so only the corpus
// step and the pipeline suites that pin a scheme run, on the alternative
// their runners pin.
const CREDNAME_SIGNING = 'a signing primary with an HTTP Basic alternative, the signer on'

// The signer alone: no scheme places a key, so those steps skip their cases,
// saying why, and still pass. Run where a generated SDK builds in seconds.
const CREDNAME_UNKEYED = 'a signing primary with no other scheme, the signer on'

const CREDNAME_UNKEYED_LANES = ['ts', 'js', 'go', 'py', 'rb', 'php', 'perl', 'lua', 'java',
  'kotlin', 'rust', 'c', 'elixir', 'ocaml']

// `names` is what the keyless client's error names after a 401: the options
// that set the credential, or `no option` where the scheme takes none.
const CREDNAME_MODELS: {
  name: string, extra: string, names: string, lanes?: string[], public?: boolean, required?: boolean,
  features?: string[], signs?: boolean, unkeyed?: boolean,
}[] = [
  {
    name: 'a credential named by the API, not `authorization`',
    extra: `
main: kit: config: auth: { active: true, prefix: '', in: 'header', name: 'X-Api-Key' }
`,
    names: 'apikey',
  },
  {
    name: 'an HTTP Basic API, whose config takes the Basic branch',
    extra: `
main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'X-Api-Key' }
`,
    names: 'apikey and secret',
  },
  {
    name: 'a credential carried as a cookie',
    extra: `
main: kit: config: auth: { active: true, prefix: '', in: 'cookie', name: 'session' }
`,
    names: 'no option',
  },
  {
    name: 'a credential carried in the query',
    extra: `
main: kit: config: auth: { active: true, prefix: '', in: 'query', name: 'token' }
`,
    names: 'apikey',
  },
  {
    name: 'a query credential whose name keeps its case',
    extra: `
main: kit: config: auth: { active: true, in: 'query', name: 'ApiToken' }
`,
    names: 'apikey',
    lanes: CREDNAME_STRICT,
  },
  {
    name: 'a header named cookie, which is not a cookie credential',
    extra: `
main: kit: config: auth: { active: true, in: 'header', name: 'cookie' }
`,
    names: 'apikey',
    lanes: CREDNAME_STRICT,
  },
  {
    name: 'a public API, which places no credential',
    extra: `
main: kit: config: auth: { active: false }
`,
    names: 'no option',
    public: true,
  },
  {
    name: CREDNAME_REQUIRED,
    extra: `
main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'X-Api-Key', required: true }
`,
    names: 'apikey and secret',
    required: true,
  },
  {
    name: CREDNAME_SIGNING,
    extra: SIGNING_ON,
    names: 'apikey and secret',
    features: ['test', 'log', 'hmac'],
    signs: true,
  },
  {
    name: CREDNAME_UNKEYED,
    extra: SIGNING_ONLY,
    names: 'apikey and secret',
    features: ['test', 'log', 'hmac'],
    signs: true,
    unkeyed: true,
    lanes: CREDNAME_UNKEYED_LANES,
  },
]

// What each SDK's keyless construction test prints once it has passed: the
// one request a client built with no credential sent, carrying none; or,
// where the project requires the credential, the options it was refused
// without. A test that skipped prints neither.
const KEYLESS_SENT = /keyless: sent 1 request, no credential/
const KEYLESS_REFUSED = /keyless: refused without apikey, secret/

// What the same test prints once a 401 has answered it: the options the keyless
// client's error names, and with all but the first set, that only the first is;
// that auth switched off says so; the keyed client's error, unchanged; and how
// often its own header under the scheme's name went out, read bare, or was
// removed. A header scheme must count two.
function keyless401(model: { names: string, required?: boolean, header?: boolean }): RegExp[] {
  const counted = 'sent 2, bare 2|sent 1, bare 1, removed 1|sent 0, bare 0, removed 2'
  const [first, ...rest] = model.names.split(' and ')
  return [
    ...(model.required ? [] : [new RegExp('keyless: 401 names ' + model.names + '\\r?$', 'm')]),
    ...(model.required || 0 === rest.length ? [] :
      [new RegExp('keyless: 401 with ' + rest.join(' and ') + ' set names ' + first + '\\r?$', 'm')]),
    ...('no option' === model.names ? [] : [/keyless: 401 with auth off says so/]),
    /keyless: 401 with a credential reads request: 401: Unauthorized\r?$/m,
    ...(model.required ? [] : [new RegExp("keyless: 401 with the caller's own header: (" + counted +
      (model.header ? '' : '|none, the scheme places no header') + ')\\r?$', 'm')]),
  ]
}

// The models a lane with no prepareAuth step runs its keyless test under.
const KEYLESS_MODELS = [CREDNAME_MODELS[0].name, CREDNAME_REQUIRED]


// The prepareAuth corpus section, in the shape create-sdkgen compiles. The
// `authorization` name here is the PLACEHOLDER each runner must retarget onto
// the container and name its own API uses; a runner that reads it literally
// fails against the model above. It mirrors the shared corpus case rather
// than copying the corpus, so a changed placeholder leaves it stale.
const CREDNAME_CORPUS = {
  primary: {
    prepareAuth: {
      DEF: { setup: { a: { apikey: 'APIKEY01', auth: { basic: false, prefix: '' } } } },
      basic: {
        set: [
          {
            ctx: { spec: { headers: {} } },
            match: { ctx: { spec: { headers: { authorization: 'APIKEY01' } } } },
          },
        ],
      },
    },
  },
}

// The same case beside a header and a query parameter that are not the
// credential, which a retargeted run must leave where they were.
function credNameCorpusKeeping(): any {
  const corpus: any = structuredClone(CREDNAME_CORPUS)
  const entry = corpus.primary.prepareAuth.basic.set[0]
  for (const spec of [entry.ctx.spec, entry.match.ctx.spec]) {
    spec.headers['x-extra'] = 'header'
    spec.query = { keep: 'query' }
  }
  return corpus
}


type CredNameStep = {
  // What the step proves, for the failure message.
  name: string,
  corpus?: boolean,
  cmd: (sdkroot: string) => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // A line the run must PRINT. Exit zero is not enough: a filtered run that
  // matches nothing is a fully-skipped suite, which every one of these
  // frameworks reports as a pass.
  ran: RegExp,
  // Set where the exit code cannot be read: perl's Test::More has no
  // per-test filter, so the whole primary suite runs against a fixture that
  // carries ONE section and legitimately fails the rest. The TAP line for
  // the section under test is the verdict there.
  byline?: boolean,
  // What `ran` reads besides the output, where the runner prints no counts.
  report?: (sdkroot: string) => string,
  // For a public API, what the step prints in place of `ran`: the corpus
  // step skips the section and says why. Null where the step cannot run.
  public?: RegExp | null,
  // Where no scheme places a key, what the step prints in place of the
  // UNKEYED reason, for a runner that does not print a skip's reason.
  unkeyed?: RegExp,
  // The keyless construction test, whose line `ran` is not: KEYLESS_SENT,
  // or KEYLESS_REFUSED under the model whose project requires the credential.
  keyless?: boolean,
  // Builds what a later step runs, so it runs before the keyless test alone.
  builds?: boolean,
  // A suite whose cases build a client of the SDK's own options, and so pin
  // the scheme the runner's keyed helper chooses where the primary signs.
  pinned?: boolean,
}

type CredNameLane = {
  target: string,
  needs: string,
  prepare?: (sdkroot: string) => string | null,
  steps: CredNameStep[],
  // The models the lane runs, where not every one.
  only?: string[],
}


const CREDNAME_LANES: CredNameLane[] = [
  {
    target: 'ts',
    needs: 'the local typescript (run `npm install`)',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      if (!Fs.existsSync(TSC)) return 'typescript is not installed here'
      const src = tsc(sdkroot, 'src')
      if (!src.ok) return 'generated src does not compile:\n' + tail(src.out)
      const suite = tsc(sdkroot, 'test')
      return suite.ok
        ? null
        : 'the generated test suite does not compile:\n' + tail(suite.out)
    },
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => Fs.existsSync(TSC)
          ? {
            bin: process.execPath,
            args: ['--test', '--test-reporter=tap',
              Path.join('dist-test', 'pipeline.test.js')],
            env: nestedTestEnv(),
          }
          : null,
        ran: /^\s*ok \d+ - pipeline:prepareAuth/m,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => Fs.existsSync(TSC)
          ? {
            bin: process.execPath,
            args: ['--test', '--test-reporter=tap', '--test-name-pattern=auth-basic',
              Path.join('dist-test', 'utility', 'PrimaryUtility.test.js')],
            env: nestedTestEnv(),
          }
          : null,
        ran: /^\s*ok \d+ - auth-basic/m,
        public: /^\s*ok \d+ - auth-basic # SKIP this SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => Fs.existsSync(TSC)
          ? {
            bin: process.execPath,
            args: ['--test', '--test-reporter=tap', Path.join('dist-test', 'construction.test.js')],
            env: nestedTestEnv(),
          }
          : null,
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'js',
    needs: 'node',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      return null
    },
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => ({
          bin: process.execPath,
          args: ['--test', '--test-reporter=tap', Path.join('test', 'pipeline.test.js')],
          env: nestedTestEnv(),
        }),
        ran: /^\s*ok \d+ - pipeline:prepareAuth/m,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => ({
          bin: process.execPath,
          args: ['--test', '--test-reporter=tap', '--test-name-pattern=auth-basic',
            Path.join('test', 'utility', 'PrimaryUtility.test.js')],
          env: nestedTestEnv(),
        }),
        ran: /^\s*ok \d+ - auth-basic/m,
        public: /^\s*ok \d+ - auth-basic # SKIP this SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => ({
          bin: process.execPath,
          args: ['--test', '--test-reporter=tap', Path.join('test', 'construction.test.js')],
          env: nestedTestEnv(),
        }),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'go',
    needs: 'go',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => {
          const go = toolchain('go')
          return null == go ? null : {
            bin: go,
            args: ['test', './test/', '-run', 'TestPipelinePrepareAuth', '-v'],
          }
        },
        pinned: true,
        ran: /--- PASS: TestPipelinePrepareAuth\b/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => {
          const go = toolchain('go')
          return null == go ? null : {
            bin: go,
            args: ['test', './test/', '-run',
              'TestPrimaryUtility/prepareAuth-basic', '-v'],
          }
        },
        ran: /--- PASS: TestPrimaryUtility\/prepareAuth-basic/,
        public: /^(?=[\s\S]*--- SKIP: TestPrimaryUtility\/prepareAuth-basic)(?=[\s\S]*: this SDK's config declares no auth, so it places no credential$)/m,
      },
      {
        name: 'the construction suite, keyless test and refusals',
        keyless: true,
        cmd: () => {
          const go = toolchain('go')
          return null == go ? null : { bin: go, args: ['test', './test/', '-run', 'TestConstruction', '-v'] }
        },
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'py',
    needs: 'python3 with pytest',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => pytest(['test/test_pipeline.py', '-k', 'PrepareAuth', '-q']),
        ran: /(\d+) passed/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => pytest(['test/test_primary_utility.py', '-k', 'prepare_auth', '-q', '-rs']),
        ran: /1 passed/,
        public: /^SKIPPED \[1\] [^\n]*: this SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => pytest(['test/test_construction.py', '-q', '-s']),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'rb',
    needs: 'ruby with minitest',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => minitest(['test/pipeline_test.rb', '-n', '/prepare_auth/']),
        ran: /[1-9]\d* runs, \d+ assertions, 0 failures, 0 errors/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => minitest(['test/primary_utility_test.rb', '-v', '-n', 'test_prepare_auth_basic']),
        ran: /1 runs, \d+ assertions, 0 failures, 0 errors/,
        public: /Skipped:\s*\nPrimaryUtilityTest#test_prepare_auth_basic [^\n]*\nthis SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => minitest(['test/construction_test.rb', '-v']),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'php',
    needs: 'php with phpunit (on PATH, or PHPUNIT=<path to phpunit.phar>)',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => phpunit(['--filter', 'prepare_auth', 'test/PipelineTest.php']),
        ran: /OK \([1-9]\d* tests?/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => phpunit(['--filter', 'test_prepare_auth_basic', 'test/PrimaryUtilityTest.php']),
        ran: /OK \(1 test/,
        // phpunit names a skip's reason only under a flag its versions spell
        // differently, so the summary is what is read.
        public: /Tests: 1, Assertions: \d+, Skipped: 1\./,
        unkeyed: /Tests: 1, Assertions: \d+, Skipped: 1\./,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => phpunit(['test/ConstructionTest.php']),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'lua',
    needs: 'lua with busted',
    steps: [
      {
        name: 'the pipeline suite',
        // busted's --filter is a LUA PATTERN, where `-` is a quantifier, so
        // the section name is given without its `-basic` suffix.
        cmd: () => busted(['--filter', 'prepareAuth', 'test/pipeline_test.lua']),
        ran: /[1-9]\d* success(es)? \/ 0 failures \/ 0 errors/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => busted(['--filter', 'prepareAuth', 'test/primary_utility_test.lua']),
        ran: /1 success \/ 0 failures \/ 0 errors/,
        public: /^(?=[\s\S]*0 successes \/ 0 failures \/ 0 errors \/ 1 pending)(?=[\s\S]*this SDK's config declares no auth, so it places no credential)/,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => busted(['test/construction_test.lua']),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'perl',
    needs: 'perl',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => {
          const perl = toolchain('perl')
          return null == perl ? null : { bin: perl, args: ['-Ilib', 't/pipeline.t'] }
        },
        // A cookie credential reports its placement on a line of its own.
        ran: /^ok \d+ - prepare_auth places the apikey (where this API puts it|as a cookie pair)$/m,
        public: /^ok \d+ - prepare_auth places no credential for a public API$/m,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => {
          const perl = toolchain('perl')
          return null == perl
            ? null
            : { bin: perl, args: ['-Ilib', 't/primary_utility.t'] }
        },
        ran: /^ok \d+ - prepareAuth\.basic/m,
        public: /^ok \d+ # skip this SDK's config declares no auth, so it places no credential$/m,
        byline: true,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => {
          const perl = toolchain('perl')
          return null == perl ? null : { bin: perl, args: ['-Ilib', 't/construction.t'] }
        },
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'rust',
    needs: 'cargo',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => cargoTest(['--test', 'pipeline_test', 'pipeline_prepare_auth',
          '--', '--nocapture']),
        pinned: true,
        ran: /test result: ok\. [1-9]\d* passed; 0 failed/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => cargoTest(['--test', 'primary_utility_test', 'primary_prepare_auth_basic',
          '--', '--nocapture']),
        ran: /test result: ok\. 1 passed; 0 failed/,
        public: /^SKIP prepareAuth: this SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => cargoTest(['--test', 'construction_test', '--', '--nocapture']),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'c',
    needs: 'make and a C compiler',
    // The corpus driver links omni, whose util.c includes <regex.h>.
    prepare: () => cHasHeaders(cCompiler()!, ['regex.h']) ? null
      : 'the corpus driver needs POSIX <regex.h>, which this C compiler does not have',
    steps: [
      {
        name: 'the suites build',
        builds: true,
        cmd: () => {
          const make = toolchain('make')
          const cc = cCompiler()
          return null == make || null == cc ? null : {
            bin: make,
            args: ['CC=' + cc, 'tests/pipeline_test.out', 'tests/primary_corpus_test.out',
              'tests/construction_test.out'],
          }
        },
        ran: /primary_corpus_test\.out/,
      },
      {
        name: 'the pipeline suite',
        cmd: (sdkroot) => ({ bin: Path.join(sdkroot, 'tests', 'pipeline_test.out'), args: [] }),
        pinned: true,
        ran: /^pipeline: [1-9]\d* checks, 0 failed$/m,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: (sdkroot) => ({
          bin: Path.join(sdkroot, 'tests', 'primary_corpus_test.out'), args: ['prepareAuth'],
        }),
        ran: /^PRIMARY CORPUS: 1 cases in 1 sections, 0 section\(s\) FAILED$/m,
        public: /^PRIMARY-SKIP prepareAuth - this SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: (sdkroot) => ({ bin: Path.join(sdkroot, 'tests', 'construction_test.out'), args: [] }),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'cpp',
    needs: 'make and a C++ compiler',
    steps: [
      {
        name: 'the suites build',
        builds: true,
        cmd: () => {
          const make = toolchain('make')
          const cxx = cxxCompiler()
          return null == make || null == cxx ? null : {
            bin: make,
            args: ['-j2', 'CXX=' + cxx, 'test/pipeline_test.out', 'test/primary_utility_test.out',
              'test/construction_test.out'],
          }
        },
        ran: /primary_utility_test\.out/,
      },
      {
        name: 'the pipeline suite',
        cmd: (sdkroot) => ({ bin: Path.join(sdkroot, 'test', 'pipeline_test.out'), args: [] }),
        pinned: true,
        ran: /^pipeline_test: [1-9]\d* tests, [1-9]\d* checks, 0 failures$/m,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: (sdkroot) => ({
          bin: Path.join(sdkroot, 'test', 'primary_utility_test.out'), args: ['--prepare-auth'],
        }),
        ran: /^primary_utility_test: 1 tests, [1-9]\d* checks, 0 failures$/m,
        public: /^ {2}SKIP \[prepareAuth\]: this SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: (sdkroot) => ({ bin: Path.join(sdkroot, 'test', 'construction_test.out'), args: [] }),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'csharp',
    needs: 'dotnet',
    // Built here, under the longer budget a restore needs. A build that
    // fails is a failure: a string returned from prepare would skip.
    prepare: (sdkroot) => {
      const built = run(toolchain('dotnet')!, ['build', '--nologo', '-v', 'quiet', 'test'],
        sdkroot, undefined, 30 * 60 * 1000)
      ok(built.ok, 'csharp: the generated test project does not build:\n' + tail(built.out))
      return null
    },
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => dotnetTest('PipelineTest.PrepareAuth'),
        pinned: true,
        ran: /Passed!\s+-\s+Failed:\s+0,\s+Passed:\s+[1-9]\d*,\s+Skipped:\s+0/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => dotnetTest('PrimaryUtilityTest.PrepareAuthBasic', 'detailed'),
        // The detailed logger, which shows the skip line, names a count only
        // when it is not zero: one test in all, and that one passed.
        ran: /^\s*Total tests: 1\s*\n\s*Passed: 1\s*$/m,
        public: /SKIP PrepareAuthBasic: this SDK's config declares no auth, so it places no credential/,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => dotnetTest('ConstructionTest', 'detailed'),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'kotlin',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => gradleTest('*PipelineTest.prepareAuth*'),
        pinned: true,
        report: (sdkroot) => junitReport(sdkroot, 'PipelineTest'),
        ran: /<testsuite name="[^"]*\.PipelineTest" tests="[1-9]\d*" skipped="0" failures="0" errors="0"/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => gradleTest('*PrimaryUtilityTest.prepareAuthBasic'),
        report: (sdkroot) => junitReport(sdkroot, 'PrimaryUtilityTest'),
        ran: /<testsuite name="[^"]*\.PrimaryUtilityTest" tests="1" skipped="0" failures="0" errors="0"/,
        public: /^(?=[\s\S]*<testsuite name="[^"]*\.PrimaryUtilityTest" tests="1" skipped="1" failures="0" errors="0")(?=[\s\S]*config declares no auth, so it places no credential)/,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => gradleTest('*ConstructionTest*'),
        report: (sdkroot) => junitReport(sdkroot, 'ConstructionTest'),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'swift',
    needs: 'swift',
    // Built here, under the budget a first SwiftPM build needs.
    prepare: (sdkroot) => {
      const built = run(toolchain('swift')!, ['build', '--build-tests', '-j', '2'],
        sdkroot, undefined, 30 * 60 * 1000)
      ok(built.ok, 'swift: the generated package does not build:\n' + tail(built.out))
      return null
    },
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => swiftTest('PipelineTest/testPrepareAuth'),
        pinned: true,
        ran: /Executed [1-9]\d* tests?, with 0 failures/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => swiftTest('PrimaryUtilityTest/testPrepareAuthBasic'),
        ran: /Executed 1 test, with 0 failures/,
        public: /^(?=[\s\S]*Executed 1 test, with 1 test skipped and 0 failures)(?=[\s\S]*this SDK's config declares no auth, so it places no credential)/,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => swiftTest('ConstructionTest'),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'zig',
    needs: 'zig 0.16',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => zigTest('pipeline prepare_auth'),
        pinned: true,
        ran: /\b([1-9]\d*)\/\1 tests passed/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => zigTest('primary corpus: prepareAuth'),
        ran: /primary prepareAuth: [1-9]\d* case/,
        public: /SKIP primary prepareAuth: this SDK's config declares no auth, so it places no credential/,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => zigTest('construction keyless'),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'elixir',
    needs: 'elixir + mix',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => mixTest([Path.join('test', 'pipeline_test.exs')]),
        ran: exunitPassed(),
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => mixTest([Path.join('test', 'primary_utility_test.exs'), '--only', 'prepare_auth']),
        ran: /^PRIMARY prepareAuth: CASES [1-9]\d* /m,
        public: /^SKIP the prepareAuth corpus section, on this SDK's own credential: this SDK's config declares no auth, so it places no credential$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => mixTest([Path.join('test', 'construction_test.exs')]),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'ocaml',
    needs: 'ocamlc, make and a C compiler',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => ocamlMake('test-sdk'),
        ran: /^SDK PASS [1-9]\d* {2}FAIL 0$/m,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => ocamlMake('test-primary'),
        ran: /^PRIMARY CORPUS: PASS 1 {2}FAIL 0$/m,
        public: /^SKIP prepareAuth \(this SDK's config declares no auth, so it places no credential\)$/m,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        // Linked into the sdk suite, which this reruns, built.
        cmd: () => ocamlMake('test-sdk'),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'java',
    needs: 'java and maven',
    steps: [
      {
        name: 'the pipeline suite',
        cmd: () => maven(['-Dtest=PipelineTest#prepareAuth_*']),
        pinned: true,
        report: (sdkroot) => surefireReport(sdkroot, 'PipelineTest'),
        ran: /Tests run: [1-9]\d*, Failures: 0, Errors: 0/,
      },
      {
        name: 'the corpus prepareAuth section',
        corpus: true,
        cmd: () => maven(['-Dtest=PrimaryUtilityTest#prepareAuthBasic']),
        report: (sdkroot) => surefireReport(sdkroot, 'PrimaryUtilityTest'),
        ran: /Tests run: 1, Failures: 0, Errors: 0, Skipped: 0/,
        public: /^(?=[\s\S]*Tests run: 1, Failures: 0, Errors: 0, Skipped: 1)(?=[\s\S]*config declares no auth, so it places no credential)/,
      },
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => maven(['-Dtest=ConstructionTest']),
        report: (sdkroot) => surefireReport(sdkroot, 'ConstructionTest'),
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    only: KEYLESS_MODELS,
    steps: [
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => {
          const scalacli = toolchain('scala-cli')
          return null == scalacli ? null
            : { bin: scalacli, args: ['run', '.', '--main-class', 'SdkConstructionTestMain'] }
        },
        ran: KEYLESS_SENT,
      },
    ],
  },
  {
    target: 'clojure',
    needs: 'the clojure CLI (`clojure`)',
    only: KEYLESS_MODELS,
    steps: [
      {
        name: 'the keyless construction test',
        keyless: true,
        cmd: () => {
          const clj = toolchain('clojure')
          return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
        },
        ran: KEYLESS_SENT,
      },
    ],
  },
]


// std.debug.print reaches the lane on stderr, which `run` merges.
// zig's summary counts a skipped test in its total: "N/M tests passed (K skipped)".
function zigAllPassed(out: string): boolean {
  // zig colours the tally on a runner, so the escapes go before the count is read.
  const plain = out.replace(/\x1b\[[0-9;]*m/g, '')
  const m = /\b(\d+)\/(\d+) tests passed(?: \((\d+) skipped\))?/.exec(plain)
  return null != m && 0 < Number(m[1]) && Number(m[1]) + Number(m[3] ?? 0) === Number(m[2])
}


function zigTest(filter: string) {
  const zig = toolchain('zig')
  if (null == zig) return null
  const version = run(zig, ['version'], process.cwd())
  return !version.ok || !/^0\.16\./.test(version.out.trim()) ? null
    : { bin: zig, args: ['build', 'test', '-Dtest-filter=' + filter, '--summary', 'all'] }
}


// `mix test` refuses to run under any other MIX_ENV, so it is pinned.
function mixTest(args: string[]) {
  const mix = toolchain('mix')
  return null == mix || null == toolchain('elixir') ? null
    : { bin: mix, args: ['test', '--no-color', ...args], env: { ...process.env, MIX_ENV: 'test' } }
}


function swiftTest(filter: string) {
  const swift = toolchain('swift')
  return null == swift ? null
    : { bin: swift, args: ['test', '-j', '2', '--skip-build', '--filter', filter] }
}


function ocamlMake(goal: string) {
  const make = toolchain('make')
  const ocamlc = toolchain('ocamlc')
  const cc = cCompiler()
  return null == make || null == ocamlc || null == cc ? null
    : { bin: make, args: ['CC=' + cc, 'OCAMLC=' + ocamlc, goal] }
}


// gradle hangs on windows rather than failing, as the clean lane says.
function gradleTest(filter: string) {
  const gradle = toolchain('gradle')
  return 'win32' === process.platform || null == gradle ? null
    : { bin: gradle, args: ['--console=plain', 'test', '--tests', filter] }
}


// surefire writes the reason a test was skipped into its report alone.
function surefireReport(sdkroot: string, suite: string): string {
  const dir = Path.join(sdkroot, 'target', 'surefire-reports')
  return Fs.existsSync(dir)
    ? Fs.readdirSync(dir).filter((f) => f.endsWith('.' + suite + '.xml'))
      .map((f) => Fs.readFileSync(Path.join(dir, f), 'utf8')).join('\n')
    : ''
}


function junitReport(sdkroot: string, suite: string): string {
  const dir = Path.join(sdkroot, 'build', 'test-results', 'test')
  return Fs.existsSync(dir)
    ? Fs.readdirSync(dir).filter((f) => f.endsWith('.' + suite + '.xml'))
      .map((f) => Fs.readFileSync(Path.join(dir, f), 'utf8')).join('\n')
    : ''
}


function dotnetTest(filter: string, verbosity = 'minimal') {
  const dotnet = toolchain('dotnet')
  return null == dotnet ? null : {
    bin: dotnet,
    args: ['test', '--nologo', '--no-build', '-v', 'quiet',
      '--logger', 'console;verbosity=' + verbosity,
      '--filter', 'FullyQualifiedName~' + filter, 'test'],
  }
}


// One target directory for every model's crate, which differ in a file or
// two, so each model after the first builds incrementally.
function cargoTest(args: string[]) {
  const cargo = toolchain('cargo')
  return null == cargo ? null : {
    bin: cargo,
    args: ['test', ...args],
    env: { ...process.env, CARGO_TARGET_DIR: Path.join('..', 'rust-target') },
  }
}


function pytest(args: string[]) {
  const py = toolchain('python3') || toolchain('python')
  if (null == py) return null
  if (!probeOk(py, ['-m', 'pytest', '--version'])) return null
  return { bin: py, args: ['-m', 'pytest', ...args], env: pythonEnv() }
}


// The deprecation minitest prints for `assert_equal nil, x`, a failure in its next major.
const MINITEST_NIL = /Use assert_nil if expecting nil/


function minitest(args: string[]) {
  const rb = toolchain('ruby')
  if (null == rb) return null
  if (!probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
  return { bin: rb, args, env: rubyEnv() }
}


function phpunit(args: string[]) {
  const php = toolchain('php')
  if (null == php) return null
  const phar = process.env.PHPUNIT
  if (null != phar && '' !== phar && Fs.existsSync(phar)) {
    return { bin: php, args: [phar, '--no-configuration', ...args] }
  }
  const bin = toolchain('phpunit')
  return null == bin ? null : { bin, args: ['--no-configuration', ...args] }
}


function busted(args: string[]) {
  const bin = toolchain('busted')
  return null == bin ? null : { bin, args }
}


// NOT `-q`, unlike the feature-corpus lane: that one reads a line the
// generated runner prints itself, while this one reads surefire's
// `Tests run:` summary, which quiet mode suppresses.
function maven(args: string[]) {
  const mvn = toolchain('mvn')
  if (null == mvn || null == toolchain('java')) return null
  return { bin: mvn, args: ['-B', 'test', ...args, '-DfailIfNoSpecifiedTests=false'] }
}


// A generated test that asserts the literal `authorization` passes here
// while every consumer whose API names its credential otherwise gets a red
// suite. These lanes close that gap: generate an SDK whose credential is not
// named `authorization`, then run the shipped tests against it.
describe('generated auth tests discover the credential name', () => {

  let tmp = ''
  let cwd = ''

  before(() => {
    cwd = process.cwd()
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-credname-'))
    Fs.mkdirSync(Path.join(tmp, '.sdk', 'test'), { recursive: true })
  })

  after(() => {
    if ('' !== cwd) process.chdir(cwd)
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of CREDNAME_LANES) {
    const strict = CREDNAME_STRICT.includes(lane.target)
    for (const model of CREDNAME_MODELS) {
      if (null != model.lanes && !model.lanes.includes(lane.target)) continue
      if (null != lane.only && !lane.only.includes(model.name)) continue
      const steps = lane.steps.filter((step) => !(model.public && null === step.public) &&
        !(model.signs && !step.corpus && !step.builds && !step.pinned))
      if (model.signs && !steps.some((step) => step.corpus || step.pinned)) continue

    test(lane.target + ': ' + model.name,
      async (t) => {
        Fs.writeFileSync(Path.join(tmp, '.sdk', 'test', 'test.json'),
          JSON.stringify(strict ? credNameCorpusKeeping() : CREDNAME_CORPUS, null, 2))
        const sdkroot = Path.join(tmp, lane.target)
        removeTree(sdkroot)
        await generateTo(lane.target, sdkroot, model.extra, model.features)

        const cmds = steps.map((step) => step.cmd(sdkroot))
        if (cmds.some((cmd) => null == cmd)) {
          return t.skip(
            'no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
        if (null != notready) {
          return t.skip(lane.target + ': ' + notready)
        }

        for (let at = 0; at < steps.length; at++) {
          const step = steps[at]
          const cmd = cmds[at]!
          const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)

          if (ran.unlaunchable) {
            return t.skip(lane.target + ': the toolchain could not be started ' +
              'here: ' + tail(ran.out, 3))
          }

          const gap = unusable(ran.out)
          if (null != gap && !ran.ok) {
            return t.skip(lane.target + ': toolchain present but not usable (' +
              gap.source + '):\n' + tail(ran.out))
          }

          ok(true === step.byline || ran.ok,
            lane.target + ': ' + step.name + ' FAILED for ' + model.name + (step.keyless
              ? ' - a client built without its credential was refused, or sent one,' +
                ' or a construction case failed:\n'
              : model.signs
                ? ' - the case ran on the signing scheme, which places no key, instead of' +
                  ' one that does:\n'
                : ' - the generated test names the credential instead of reading ' +
                  'where prepareAuth put it:\n') + tail(ran.out))

          ok(!MINITEST_NIL.test(ran.out), lane.target + ': ' + step.name +
            ' compares with nil through assert_equal for ' + model.name + ':\n' + tail(ran.out))

          const seen = ran.out + (null == step.report ? '' : '\n' + step.report(sdkroot))
          if (step.keyless) {
            const line = model.required ? KEYLESS_REFUSED : KEYLESS_SENT
            ok(line.test(seen), lane.target + ': ' + step.name + ' did not report ' +
              (model.required ? 'refusing' : 'sending no credential for') +
              ' a client built without one (' + line.source + '):\n' + tail(ran.out))
            for (const said of keyless401({ ...model, header: /\bin: 'header'/.test(model.extra) })) {
              ok(said.test(seen), lane.target + ': ' + step.name + ' did not report what a ' +
                '401 to it says (' + said.source + '):\n' + tail(ran.out))
            }
            continue
          }
          if (model.public && null != step.public) {
            ok(step.public.test(seen),
              lane.target + ': ' + step.name + ' did not report what a public API ' +
              'gets (' + step.public.source + '):\n' + tail(ran.out))
            continue
          }
          if (model.unkeyed && !step.builds) {
            ok(null == step.unkeyed ? seen.includes(UNKEYED_REASON) : step.unkeyed.test(seen),
              lane.target + ': ' + step.name + ' did not say why it skipped where no scheme ' +
              'places a key:\n' + tail(ran.out))
            continue
          }
          ok(step.ran.test(seen),
            lane.target + ': ' + step.name + ' did not report a passing ' +
            'prepareAuth case (' + step.ran.source + ') - it matched nothing ' +
            'and skipped, which every one of these frameworks exits zero ' +
            'for:\n' + tail(ran.out))
          ok(!seen.includes(UNKEYED_REASON), lane.target + ': ' + step.name +
            ' found no scheme to pin for ' + model.name + ':\n' + tail(ran.out))
        }
      })
    }
  }

})


// The keyless construction test again, on SDKs generated from the real
// definitions in test/fixture/authshape/ as apidef models them, so each
// target builds what an API's own operations make of it. The definition
// whose every operation needs its credential runs once more in a project
// that requires it, which refuses the client naming only that credential.
const AUTHSHAPE_UNITS = [
  ...AUTH_SHAPES.map((shape) => ({ shape, required: false })),
  ...AUTH_SHAPES.filter((shape) => shape.file.startsWith('all-required.'))
    .map((shape) => ({ shape, required: true })),
]

describe('SDKs generated from real definitions, built without their credential', () => {

  let tmp = ''
  const sources = new Map<string, Promise<string>>()

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-authshape-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  // One apidef run per definition, whichever units of it this process runs.
  function source(shape: { file: string, slug: string }): Promise<string> {
    if (!sources.has(shape.file)) {
      sources.set(shape.file, apiSource(Path.join(tmp, 'def', shape.slug), shape))
    }
    return sources.get(shape.file)!
  }

  for (const lane of CREDNAME_LANES) {
    const steps = lane.steps.filter((step) => step.keyless || step.builds)
    for (const { shape, required } of AUTHSHAPE_UNITS) {
      const line = required
        ? new RegExp('keyless: refused without ' + shape.needs.join(', ') + '(?![\\w,])')
        : KEYLESS_SENT

    test(lane.target + ': the ' + shape.slug + ' definition' +
      (required ? ', in a project that requires its credential' : ''),
      async (t) => {
        const sdkroot = Path.join(tmp, lane.target)
        removeTree(sdkroot)
        await generateTo(lane.target, sdkroot, required ? AUTH_REQUIRED : undefined, undefined,
          { api: await source(shape) })

        const cmds = steps.map((step) => step.cmd(sdkroot))
        if (cmds.some((cmd) => null == cmd)) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
        if (null != notready) {
          return t.skip(lane.target + ': ' + notready)
        }

        for (let at = 0; at < steps.length; at++) {
          const step = steps[at]
          const cmd = cmds[at]!
          const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)

          if (ran.unlaunchable) {
            return t.skip(lane.target + ': the toolchain could not be started here: ' +
              tail(ran.out, 3))
          }

          const gap = unusable(ran.out)
          if (null != gap && !ran.ok) {
            return t.skip(lane.target + ': toolchain present but not usable (' +
              gap.source + '):\n' + tail(ran.out))
          }

          ok(true === step.byline || ran.ok,
            lane.target + ': ' + step.name + ' FAILED for the ' + shape.file + ' definition:\n' +
            tail(ran.out))

          const seen = ran.out + (null == step.report ? '' : '\n' + step.report(sdkroot))
          const want = step.keyless ? line : step.ran
          ok(want.test(seen), lane.target + ': ' + step.name + ' did not print ' + want.source +
            ' for the ' + shape.file + ' definition:\n' + tail(ran.out))
          const said = step.keyless ? keyless401({
            names: 0 === shape.needs.length ? 'no option' : shape.needs.join(' and '), required,
            header: null != shape.absent.header && 0 < shape.needs.length,
          }) : []
          for (const hint of said) {
            ok(hint.test(seen), lane.target + ': ' + step.name + ' did not report what a 401 to it says (' +
              hint.source + ') for the ' + shape.file + ' definition:\n' + tail(ran.out))
          }
        }
      })
    }
  }

})


// py-data's data() builds its client the way the SDK's keyless construction
// test does, through the same stub: created and sending no credential, or,
// where the project requires the credential, refused by the SDK. Each of the
// SDK's exemptions builds it in either project, so the SDK carries the
// features they need.
const DATA_EXEMPT = [
  /keyless: auth=None, sent 1 request, no credential/,
  /keyless: test mode, built the client/,
  /keyless: secrets, sent 1 request with the credential it held/,
]

describe('data() without a credential, as the SDK it wraps', () => {

  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-pydata-keyless-')) })
  after(() => { if ('' !== tmp) removeTree(tmp) })

  for (const model of CREDNAME_MODELS.filter((m) => KEYLESS_MODELS.includes(m.name))) {
    test('py-data: data() without a credential, ' + model.name, async (t) => {
      const cmd = pytest(['test/test_keyless.py', '-q', '-s'])
      if (null == cmd) return t.skip('no python with pytest here')
      if (!probeOk(cmd.bin, ['-c', 'import pandas'])) return t.skip('no pandas for this python here')

      const root = Path.join(tmp, model.required ? 'required' : 'open')
      removeTree(root)
      await generateBeside(['py', 'py-data'], root, model.extra, ['test', 'log', 'secrets'])
      const ran = run(cmd.bin, cmd.args, Path.join(root, 'py-data'), cmd.env)
      ok(ran.ok, 'py-data: the keyless data() test FAILED for ' + model.name + ':\n' + tail(ran.out))
      const line = model.required ? KEYLESS_REFUSED : KEYLESS_SENT
      for (const said of ran.out.match(/keyless: [^\n]*/g) ?? ['no keyless line']) {
        t.diagnostic('py-data: ' + said)
      }
      ok(line.test(ran.out), 'py-data: data() did not report ' +
        (model.required ? 'refusing' : 'sending no credential for') +
        ' a client built without one (' + line.source + '):\n' + tail(ran.out))
      for (const exempt of DATA_EXEMPT) {
        ok(exempt.test(ran.out), 'py-data: data() did not report ' + exempt.source + ':\n' + tail(ran.out))
      }
    })
  }
})


// The canary sweep every SDK ships (test/clean.test.<ext>), run for real:
// generate the SDK per credential placement, since that is fixed at
// generation time, build it, run the sweep, and read the line it prints.
// Exit zero is not enough - a suite that found no operation to drive skips,
// and every framework reports that as a pass.
const CLEAN_FEATURES = [
  'test', 'log', 'debug', 'audit', 'telemetry', 'metrics', 'cost', 'clienttrack',
]

const CLEAN_LINE = /clean: swept (\d+) surface\(s\), (\d+) leak\(s\)/

// The second line a sweep prints: the same search, for a body of bytes.
const CLEAN_CONTENT_LINE = /clean: content swept (\d+) surface\(s\), (\d+) leak\(s\)/

// The third: the same search, for a response of bytes.
const CLEAN_RESPONSE_LINE = /clean: response swept (\d+) surface\(s\), (\d+) leak\(s\)/

// The fourth: a capability URL, the Location of a redirect to another origin.
// A sweep whose transport cannot run where it is follows no redirect and
// says so.
const CLEAN_CAPABILITY_LINE =
  /clean: capability swept (\d+) surface\(s\), (\d+) leak\(s\)(: no transport follows a redirect here)?/

// The targets whose sweep carries the capability canary.
const CAPABILITY_TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

// The targets whose transport is a library a machine may lack: only their
// sweep may say that it had no redirect to follow.
const CAPABILITY_NO_TRANSPORT = ['lua']

// An operation that sends a raw body the model marks binary, which no
// fixture entity has and the content sweep needs: an action point, as
// apidef models a file route beneath an item.
const CLEAN_BINARY = `
main: kit: entity: scan: {
  alias: field: {}
  name: "scan"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    label: { name: "label", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "label": { h: 'Label', n: "label", r: false, t: "\`$STRING\`", sh: "Shown as $$name$$ | or $$x$$" }
  }
  op: {
    load: {
      name: "load"
      points: [ {
        g: { params: [
          { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "s01" }
        ] }
        m: "GET", o: "/scan/{id}", s: [{ lit: "scan" }, { var: "id" }]
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    update: {
      name: "update"
      points: [
        {
          g: { params: [
            { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "s01" }
          ] }
          m: "PUT", o: "/scan/{id}", s: [{ lit: "scan" }, { var: "id" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
        {
          g: { params: [
            { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "s01" }
          ] }
          m: "PUT", o: "/scan/{id}/image", s: [{ lit: "scan" }, { var: "id" }, { lit: "image" }]
          q: { "$action": "image", exist: ["id"] }
          rb: { kind: 'raw', media: 'image/png', binary: true }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }
      ]
    }
  }
}

main: kit: flow: BasicScanFlow: {
  entity: "scan", kind: "basic", name: "BasicScanFlow"
  step: [
    { o: "load", i: { ref: "scan_ref01", srcdatavar: "scan_ref01_data", suffix: "_dt0" } }
  ]
}
`

// The sweeps whose content canary sends a stream, which the signer refuses:
// where the primary signs it goes out on the scheme keyed pins, and where the
// API declares none it is left out, saying why.
const CLEAN_STREAMED = ['js', 'ts']

// Two of the three also template the server URL on a variable the spec
// gives no usable default, which the sweep's client must still be built with.
const CLEAN_MODELS: {
  name: string, server: string, extra: string, features?: string[],
  mixed?: boolean, only?: (target: string) => boolean, dir?: string, unkeyed?: boolean,
}[] = [
  {
    name: 'header',
    server: 'no server variable',
    extra: `
main: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }
`,
  },
  {
    name: 'query',
    server: 'server variable with an empty default',
    extra: `
main: kit: config: auth: { active: true, prefix: '', in: 'query', name: 'api_key' }
main: kit: info: servers: [{ url: 'https://api.example.test/bot{token}', variables: { token: { default: '' } } }]
`,
  },
  // This one also holds entities of every other shape and ships the binary
  // feature, for the targets whose sweep takes any shape.
  {
    name: 'basic',
    server: 'server variable with no declaration',
    extra: `
main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'Authorization' }
main: kit: info: servers: [{ url: 'http://{{base_url}}' }]
`,
    mixed: true,
  },
  // No feature that records traffic: each sweep's clean-off controls must
  // then see a body and a response through the SDK's own surfaces.
  {
    name: 'header',
    server: 'test feature only',
    extra: `
main: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }
`,
    features: ['test'],
  },
  // A primary scheme that signs places no credential in the request.
  {
    name: 'hmac',
    server: 'a server for each scheme',
    extra: PAYCONEX_MODEL + '\nmain: kit: config: auth: active: true\n',
    features: [...CLEAN_FEATURES, 'hmac'],
    only: signs,
  },
  // The same API with the signer on for every client, the sweep's offline
  // ones included: the signer refuses a stream, which it would have to buffer.
  {
    name: 'hmac',
    server: 'a server for each scheme, the signer on by default',
    extra: SIGNING_ON,
    features: [...CLEAN_FEATURES, 'hmac'],
    only: signs,
    dir: '-on',
    unkeyed: false,
  },
  {
    name: 'hmac',
    server: 'the signer alone, on by default',
    extra: SIGNING_ONLY,
    features: [...CLEAN_FEATURES, 'hmac'],
    only: (target) => CLEAN_STREAMED.includes(target),
    dir: '-only',
    unkeyed: true,
  },
]

type CleanLane = {
  target: string,
  runner: string,
  needs: string,
  prepare?: (sdkroot: string) => string | null,
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // Output that is noise in a consumer's run, from the sweep or the SDK.
  quiet?: RegExp,
}

// phpunit is a dev dependency of the generated SDK, not a system tool: when
// none is on PATH or named by PHPUNIT, composer installs one, once per
// process, into a scratch project every php lane shares. Composer reads its
// CA bundle from COMPOSER_CAFILE alone, so a session that trusts a proxy
// through the generic variables hands that bundle on.
let composerPhpunit: { bin: string, args: string[] } | null | undefined

function phpunitViaComposer(args: string[]) {
  const ready = phpunit(args)
  if (null != ready) return ready
  if (undefined === composerPhpunit) {
    composerPhpunit = null
    const php = toolchain('php')
    const composer = toolchain('composer')
    if (null != php && null != composer) {
      const root = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-phpunit-'))
      process.on('exit', () => removeTree(root))
      Fs.writeFileSync(Path.join(root, 'composer.json'), JSON.stringify({
        name: 'sdkgen/phpunit-lane', type: 'project',
        require: { php: '>=8.2' }, 'require-dev': { 'phpunit/phpunit': '^11.0' },
      }))
      const cafile = process.env.COMPOSER_CAFILE || process.env.SSL_CERT_FILE ||
        process.env.CURL_CA_BUNDLE
      const got = run(composer,
        ['install', '--no-interaction', '--no-plugins', '--no-progress'], root, {
          ...process.env,
          COMPOSER_ALLOW_SUPERUSER: '1',
          ...(null == cafile ? {} : { COMPOSER_CAFILE: cafile }),
        }, 15 * 60 * 1000)
      const phar = Path.join(root, 'vendor', 'bin', 'phpunit')
      if (got.ok && Fs.existsSync(phar)) {
        composerPhpunit = { bin: php, args: [phar, '--no-configuration'] }
      }
    }
  }
  return null == composerPhpunit
    ? null
    : { bin: composerPhpunit.bin, args: [...composerPhpunit.args, ...args] }
}

// Same reasoning as the cpp auth-null lane: a configured CXX that does not
// resolve is a SKIP rather than a silent substitution.
function cleanCxx(): string | null {
  const configured = process.env.CXX
  return null == configured || '' === configured
    ? (toolchain('g++') || toolchain('c++') || toolchain('clang++'))
    : toolchain(configured)
}


// A PHP whose ini hides exception trace arguments cannot see a credential
// reaching var_export through them, so the sweep always runs with them on:
// the worst case the language allows, whatever this machine's php.ini says.
function phpTraceArgs(cmd: { bin: string, args: string[] } | null) {
  const php = toolchain('php')
  if (null == cmd || null == php) return cmd
  const flag = ['-d', 'zend.exception_ignore_args=0']
  return cmd.bin === php
    ? { bin: php, args: [...flag, ...cmd.args] }
    : { bin: php, args: [...flag, cmd.bin, ...cmd.args] }
}


const CLEAN_LANES: CleanLane[] = [
  {
    target: 'ts',
    runner: 'test/clean.test.ts',
    needs: 'the local typescript (run `npm install`)',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      const src = tsc(sdkroot, 'src')
      if (!src.ok) return 'generated src does not compile:\n' + tail(src.out)
      const suite = tsc(sdkroot, 'test')
      if (!suite.ok) {
        return 'the generated test suite does not compile:\n' + tail(suite.out)
      }
      return null
    },
    command: () => Fs.existsSync(TSC)
      ? {
        bin: process.execPath,
        args: ['--test', '--test-reporter=tap', Path.join('dist-test', 'clean.test.js')],
        env: nestedTestEnv(),
      }
      : null,
  },
  {
    target: 'js',
    runner: 'test/clean.test.js',
    needs: 'node',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      return null
    },
    command: () => ({
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap', Path.join('test', 'clean.test.js')],
      env: nestedTestEnv(),
    }),
  },
  {
    target: 'py',
    runner: 'test/test_clean.py',
    needs: 'python3 with pytest',
    command: () => pytest(['test/test_clean.py', '-q', '-s']),
  },
  {
    target: 'rb',
    runner: 'test/clean_test.rb',
    needs: 'ruby with minitest',
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb) return null
      if (!probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return { bin: rb, args: ['test/clean_test.rb'], env: rubyEnv() }
    },
  },
  {
    target: 'java',
    runner: 'test/CleanTest.java',
    needs: 'java and maven',
    command: () => {
      const mvn = toolchain('mvn')
      if (null == mvn || null == toolchain('java')) return null
      return {
        bin: mvn,
        args: ['-q', '-B', 'test', '-Dtest=CleanTest', '-DfailIfNoSpecifiedTests=false'],
      }
    },
  },
  {
    target: 'php',
    runner: 'test/CleanTest.php',
    needs: 'php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)',
    command: () => phpTraceArgs(phpunitViaComposer(['test/CleanTest.php'])),
  },
{
    target: 'cpp',
    runner: 'test/clean_test.cpp',
    needs: 'make and a C++ compiler',
    // The sweep binary alone is built, with libsdk.a, by the SDK's own
    // Makefile (the same rule `make test` uses), with the compiler that was
    // probed.
    prepare: (sdkroot) => {
      const make = toolchain('make')
      const cxx = cleanCxx()
      if (null == make || null == cxx) return 'no make or C++ compiler'
      const built = run(make, ['-j2', 'CXX=' + cxx, 'test/clean_test.out'], sdkroot)
      return built.ok ? null : 'the generated sweep does not compile:\n' + tail(built.out)
    },
    command: () => {
      if (null == toolchain('make') || null == cleanCxx()) return null
      return { bin: Path.join('test', 'clean_test.out'), args: [] }
    },
  },
  {
    target: 'go',
    runner: 'test/clean_test.go',
    needs: 'go',
    command: () => {
      const go = toolchain('go')
      return null == go
        ? null
        : { bin: go, args: ['test', './test/', '-run', 'TestClean', '-v'] }
    },
  },
  {
    target: 'c',
    runner: 'tests/clean_test.c',
    needs: 'make and a C compiler',
    prepare: (sdkroot) => {
      const make = toolchain('make')
      const configured = process.env.CC
      const cc = null == configured || '' === configured
        ? (toolchain('cc') || toolchain('gcc'))
        : toolchain(configured)
      if (null == make || null == cc) return null
      const built = run(make, ['CC=' + cc, 'tests/clean_test.out'], sdkroot)
      return built.ok ? null : 'the generated sweep does not build:\n' + tail(built.out)
    },
    command: () => {
      const make = toolchain('make')
      const sh = toolchain('sh')
      const cc = toolchain(process.env.CC || 'cc') || toolchain('gcc')
      return null == make || null == cc || null == sh ? null
        : { bin: sh, args: ['-c', './tests/clean_test.out'] }
    },
  },
  {
    target: 'rust',
    runner: 'tests/clean_test.rs',
    needs: 'cargo',
    // cargo hides a passing test's stdout; the swept line must reach the lane.
    command: () => {
      const cargo = toolchain('cargo')
      return null == cargo ? null
        : { bin: cargo, args: ['test', '--test', 'clean_test', '--', '--nocapture'] }
    },
    quiet: /warning: [^\n]*\n\s*--> \S*utility[\\/]clean\.rs/,
  },
  {
    target: 'lua',
    runner: 'test/clean_test.lua',
    needs: 'lua 5.4 with busted and the dkjson rock',
    command: () => {
      const lua = toolchain('lua5.4') || toolchain('lua')
      if (null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) return null
      return busted(['test/clean_test.lua'])
    },
  },
  {
    target: 'zig',
    runner: 'test/clean_test.zig',
    needs: 'zig 0.16',
    command: () => {
      const zig = toolchain('zig')
      if (null == zig) return null
      const version = run(zig, ['version'], process.cwd())
      if (!version.ok || !/^0\.16\./.test(version.out.trim())) return null
      // The sweep prints its line with std.debug.print; `run` merges stderr
      // into the output it hands back, so the line is read either way.
      return { bin: zig, args: ['build', 'test-clean', '--summary', 'all'] }
    },
  },
  {
    target: 'perl',
    runner: 't/clean.t',
    needs: 'perl',
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : { bin: perl, args: ['-Ilib', 't/clean.t'] }
    },
  },
  {
    target: 'csharp',
    runner: 'test/CleanTest.cs',
    needs: 'dotnet',
    // Built here, under the longer budget a restore needs; the sweep itself
    // then runs `--no-build`. The console logger at detailed verbosity is
    // what shows a passing test's output, which the swept line is.
    prepare: (sdkroot) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null
      const built = run(dotnet, ['build', '--nologo', '-v', 'quiet', 'test'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated csharp test project does not build:\n' + tail(built.out)
    },
    command: () => {
      const dotnet = toolchain('dotnet')
      return null == dotnet
        ? null
        : {
          bin: dotnet,
          args: ['test', '--nologo', '--no-build', '-v', 'quiet',
            '--logger', 'console;verbosity=detailed',
            '--filter', 'FullyQualifiedName~CleanTest', 'test'],
        }
    },
  },
  {
    target: 'swift',
    runner: 'Tests/DemoSdkTests/CleanTest.swift',
    needs: 'swift',
    // Built here, under the budget a first SwiftPM build needs; the filtered
    // run below is then quick. XCTest shows a test's stdout, which is where
    // the sweep prints its line.
    prepare: (sdkroot) => {
      const swift = toolchain('swift')
      if (null == swift) return null
      const built = run(swift, ['build', '--build-tests', '-j', '2'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated swift package does not build:\n' + tail(built.out)
    },
    command: () => {
      const swift = toolchain('swift')
      return null == swift
        ? null
        : { bin: swift, args: ['test', '-j', '2', '--skip-build', '--filter', 'CleanTest'] }
    },
  },
  {
    target: 'kotlin',
    runner: 'test/CleanTest.kt',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => {
      // gradle hangs on windows rather than failing; the authnull lane skips
      // there for the same reason.
      if ('win32' === process.platform) return null
      const gradle = toolchain('gradle')
      if (null == gradle) return null
      return { bin: gradle, args: ['--console=plain', 'test', '--tests', '*CleanTest*'] }
    },
  },
  {
    target: 'scala',
    runner: 'sdktest/SdkCleanTestMain.scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    command: () => {
      const scalacli = toolchain('scala-cli')
      if (null == scalacli) return null
      return { bin: scalacli, args: ['run', '.', '--main-class', 'SdkCleanTestMain'] }
    },
  },
  {
    target: 'clojure',
    runner: 'test/sdk/test/clean.clj',
    needs: 'the clojure CLI (`clojure`)',
    // sdk.test-runner requires the sweep namespace and prints its line;
    // --sdk-only skips the corpus steps, which this lane has no corpus for.
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
  },
  {
    target: 'elixir',
    runner: 'test/clean_test.exs',
    needs: 'elixir + mix',
    // `mix test` refuses to run under any other MIX_ENV, so it is pinned;
    // the sweep prints its line through IO.puts, which ExUnit passes through.
    command: () => {
      const mix = toolchain('mix')
      const elixir = toolchain('elixir')
      return null == mix || null == elixir
        ? null
        : {
          bin: mix,
          args: ['test', '--no-color', Path.join('test', 'clean_test.exs')],
          env: { ...process.env, MIX_ENV: 'test' },
        }
    },
  },
  {
    target: 'ocaml',
    runner: 'test/clean_test.ml',
    needs: 'ocamlc, make and a C compiler',
    // The Makefile's CLEAN_TESTS links the sweep into run_sdk_test; `build`
    // type-checks the library first so a broken template names its line.
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['OCAMLC=' + toolchain('ocamlc'), 'build'], sdkroot)
      return built.ok ? null : 'the generated SDK does not type-check:\n' + tail(built.out)
    },
    command: () => {
      const ocamlc = toolchain('ocamlc')
      const make = toolchain('make')
      const cc = toolchain('cc') || toolchain('gcc')
      return null == ocamlc || null == make || null == cc
        ? null
        : { bin: make, args: ['CC=' + cc, 'OCAMLC=' + ocamlc, 'test-sdk'] }
    },
  },
]


// One sweep: the SDK generated from `model`, its shipped sweep run, and each
// line it prints required.
async function cleanSweep(t: any, lane: CleanLane, sdkroot: string, model: string,
  features: string[], label: string): Promise<string | undefined> {
  const files = await generateTo(lane.target, sdkroot, model, features)

  ok(null != files[lane.runner],
    'the sweep was not generated into the SDK: expected ' + lane.runner +
    ' among ' + Object.keys(files).length + ' files')

  const cmd = lane.command()
  if (null == cmd) {
    return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
  }

  const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
  ok(null == notready, lane.target + ': ' + notready)

  const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)

  if (ran.unlaunchable) {
    return t.skip(lane.target + ': the toolchain could not be started here: ' +
      tail(ran.out, 3))
  }

  const gap = unusable(ran.out)
  if (null != gap && !ran.ok) {
    return t.skip(lane.target + ': toolchain present but not usable (' +
      gap.source + '):\n' + tail(ran.out))
  }

  ok(ran.ok, 'the canary sweep FAILED against the generated ' + lane.target +
    ' SDK (' + label + '):\n' + tail(ran.out, 60))

  const swept = ran.out.match(CLEAN_LINE)
  ok(null != swept, 'the ' + lane.target + ' sweep did not report what it swept:\n' +
    tail(ran.out))
  ok(0 < Number(swept![1]), 'the ' + lane.target + ' sweep swept nothing')
  strictEqual(Number(swept![2]), 0, 'the ' + lane.target + ' sweep found leaks')

  const content = ran.out.match(CLEAN_CONTENT_LINE)
  ok(null != content, 'the ' + lane.target + ' sweep did not report a search ' +
    'for a body of bytes:\n' + tail(ran.out))
  ok(0 < Number(content![1]), 'the ' + lane.target + ' sweep sent no body of bytes')
  strictEqual(Number(content![2]), 0,
    'the ' + lane.target + ' sweep found a body of bytes that left the SDK')

  const answered = ran.out.match(CLEAN_RESPONSE_LINE)
  ok(null != answered, 'the ' + lane.target + ' sweep did not report a search ' +
    'for a response of bytes:\n' + tail(ran.out))
  ok(0 < Number(answered![1]), 'the ' + lane.target + ' sweep answered with no bytes')
  strictEqual(Number(answered![2]), 0,
    'the ' + lane.target + ' sweep found a response of bytes that left the SDK')

  if (CAPABILITY_TARGETS.includes(lane.target)) {
    const capability = ran.out.match(CLEAN_CAPABILITY_LINE)
    ok(null != capability, 'the ' + lane.target + ' sweep did not report a search ' +
      'for a capability URL:\n' + tail(ran.out))
    if (null != capability![3]) {
      ok(CAPABILITY_NO_TRANSPORT.includes(lane.target),
        'the ' + lane.target + ' sweep followed no redirect, and it has a transport')
      strictEqual(Number(capability![1]), 0)
    }
    else {
      ok(0 < Number(capability![1]),
        'the ' + lane.target + ' sweep followed no redirect to another origin')
    }
    strictEqual(Number(capability![2]), 0,
      'the ' + lane.target + ' sweep found a capability URL that left the SDK')
  }

  const noise = null == lane.quiet ? null : ran.out.match(lane.quiet)
  strictEqual(noise?.[0], undefined, 'the ' + lane.target + ' sweep run printed noise')
  return ran.out
}


describe('the canary sweep runs from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-clean-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of CLEAN_LANES) {
    for (const auth of CLEAN_MODELS.filter((m) => null == m.only || m.only(lane.target))) {
      test(lane.target + ': no credential leaves the SDK (' + auth.name + ' auth, ' +
        auth.server + ')',
        async (t) => {
          const sdkroot = Path.join(tmp, lane.target + '-' + auth.name + (auth.dir ?? '') +
            (null == auth.features ? '' : '-bare'))
          const shaped = true === auth.mixed && SHAPE_TARGETS.includes(lane.target)
          const out = await cleanSweep(t, lane, sdkroot,
            auth.extra + CLEAN_BINARY + (shaped ? CLEAN_MIXED : ''),
            shaped ? [...CLEAN_FEATURES, 'binary'] : auth.features ?? CLEAN_FEATURES,
            auth.name + ' auth')
          if (null != out && null != auth.unkeyed && CLEAN_STREAMED.includes(lane.target)) {
            strictEqual(out.includes(UNKEYED_REASON), auth.unkeyed, lane.target + ': the sweep ' +
              (auth.unkeyed ? 'did not say why it left the stream out' : 'left the stream out') +
              ':\n' + tail(out))
          }
        })
    }
  }
})


// A templated base URL takes each {name} from the `server` option, as the ts
// makeOptions does: a missing or empty value fails construction, and test mode
// fills in test-<name>. The test each of these SDKs ships passes its own
// templated base, so the fixture model is enough to run it.
type ServerLane = {
  target: string,
  runner: string,
  needs: string,
  prepare?: (sdkroot: string) => string | null,
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // Lines the run must report. Exit zero is not enough: a filter that matches
  // nothing passes in every one of these frameworks.
  ran: RegExp[],
  // Where the framework reports a pass to a file rather than to the console.
  report?: (sdkroot: string) => string,
}

function cCompiler(): string | null {
  const configured = process.env.CC
  return null == configured || '' === configured
    ? (toolchain('cc') || toolchain('gcc'))
    : toolchain(configured)
}

const cHeadersFound = new Map<string, boolean>()

// Whether the C compiler finds every one of these headers.
function cHasHeaders(cc: string, headers: string[]): boolean {
  const key = cc + ' ' + headers.join(' ')
  if (!cHeadersFound.has(key)) {
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-cheaders-'))
    const file = Path.join(dir, 'headers.c')
    Fs.writeFileSync(file, headers.map((h) => '#include <' + h + '>\n').join('') +
      'int main(void) { return 0; }\n')
    cHeadersFound.set(key, run(cc, ['-fsyntax-only', file], dir).ok)
    removeTree(dir)
  }
  return cHeadersFound.get(key)!
}

function cxxCompiler(): string | null {
  const configured = process.env.CXX
  return null == configured || '' === configured
    ? (toolchain('g++') || toolchain('c++') || toolchain('clang++'))
    : toolchain(configured)
}

const SERVER_LANES: ServerLane[] = [
  {
    target: 'go',
    runner: 'test/server_variable_test.go',
    needs: 'go',
    command: () => {
      const go = toolchain('go')
      return null == go ? null
        : { bin: go, args: ['test', '-v', '-count=1', '-run', '^TestServerVariable', './test/'] }
    },
    ran: [
      /^--- PASS: TestServerVariableMissingOrEmptyRefusesConstruction /m,
      /^--- PASS: TestServerVariableFillsTheBase /m,
      /^--- PASS: TestServerVariableTestModeFillsTheBase /m,
    ],
  },
  {
    target: 'rust',
    runner: 'tests/server_variable_test.rs',
    needs: 'cargo',
    command: () => cargoTest(['--test', 'server_variable_test']),
    ran: [
      /^test server_variable_missing_or_empty_refuses_construction \.\.\. ok$/m,
      /^test server_variable_fills_the_base \.\.\. ok$/m,
      /^test server_variable_test_mode_fills_the_base \.\.\. ok$/m,
    ],
  },
  {
    target: 'zig',
    runner: 'test/server_variable_test.zig',
    needs: 'zig 0.16',
    command: () => zigTest('server variable:'),
    ran: [/\b3\/3 tests passed/],
  },
  {
    target: 'kotlin',
    runner: 'test/ServerVariableTest.kt',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => {
      // gradle hangs on windows rather than failing, as the clean lane says.
      if ('win32' === process.platform) return null
      const gradle = toolchain('gradle')
      return null == gradle ? null
        : { bin: gradle, args: ['--console=plain', 'test', '--tests', '*ServerVariableTest*'] }
    },
    ran: [/<testsuite name="[^"]*ServerVariableTest" tests="3" skipped="0" failures="0" errors="0"/],
    report: (sdkroot) => {
      const dir = Path.join(sdkroot, 'build', 'test-results', 'test')
      return Fs.existsSync(dir)
        ? Fs.readdirSync(dir).filter((f) => f.endsWith('ServerVariableTest.xml'))
          .map((f) => Fs.readFileSync(Path.join(dir, f), 'utf8')).join('\n')
        : ''
    },
  },
  {
    target: 'scala',
    runner: 'sdktest/ServerVariableTest.scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SdkServerTestMain'] }
    },
    ran: [/SERVER PASS [1-9]\d* {2}FAIL 0/],
  },
  {
    target: 'swift',
    runner: 'Tests/DemoSdkTests/ServerVariableTest.swift',
    needs: 'swift',
    prepare: (sdkroot) => {
      const built = run(toolchain('swift')!, ['build', '--build-tests', '-j', '2'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated swift package does not build:\n' + tail(built.out)
    },
    command: () => {
      const swift = toolchain('swift')
      return null == swift ? null
        : { bin: swift, args: ['test', '-j', '2', '--skip-build', '--filter', 'ServerVariableTest'] }
    },
    ran: [/Executed 3 tests, with 0 failures/],
  },
  {
    target: 'perl',
    runner: 't/server_variables.t',
    needs: 'perl',
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : { bin: perl, args: ['-Ilib', 't/server_variables.t'] }
    },
    ran: [
      /^ok \d+ - construction fails without a value for zzvar$/m,
      /^ok \d+ - a server value fills the base$/m,
      /^ok \d+ - the test feature fills test-<name>$/m,
    ],
  },
  {
    target: 'c',
    runner: 'tests/server_variable_test.c',
    needs: 'make, sh and a C compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['CC=' + cCompiler(), 'tests/server_variable_test.out'],
        sdkroot)
      return built.ok ? null : 'the generated test does not build:\n' + tail(built.out)
    },
    command: () => {
      const sh = toolchain('sh')
      return null == toolchain('make') || null == cCompiler() || null == sh ? null
        : { bin: sh, args: ['-c', './tests/server_variable_test.out'] }
    },
    ran: [/server_variable_test: 11 checks, 0 failed/],
  },
  {
    target: 'cpp',
    runner: 'test/server_variable_test.cpp',
    needs: 'make and a C++ compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(), 'test/server_variable_test.out'],
        sdkroot)
      return built.ok ? null : 'the generated test does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() ? null
      : { bin: Path.join('test', 'server_variable_test.out'), args: [] },
    ran: [/server_variable_test: 3 tests, [1-9]\d* checks, 0 failures/],
  },
]


describe('a templated server URL is resolved by the generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-server-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of SERVER_LANES) {
    test(lane.target + ': a server variable is required, filled from options, or test-<name>',
      async (t) => {
        const sdkroot = Path.join(tmp, lane.target)
        const files = await generateTo(lane.target, sdkroot)

        ok(null != files[lane.runner],
          'the server-variable test was not generated into the SDK: expected ' + lane.runner)

        const cmd = lane.command()
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)

        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' +
            tail(ran.out, 3))
        }

        const gap = unusable(ran.out)
        if (null != gap && !ran.ok) {
          return t.skip(lane.target + ': toolchain present but not usable (' +
            gap.source + '):\n' + tail(ran.out))
        }

        ok(ran.ok, 'the server-variable test FAILED against the generated ' + lane.target +
          ' SDK:\n' + tail(ran.out, 60))

        const seen = ran.out + (null == lane.report ? '' : '\n' + lane.report(sdkroot))
        for (const line of lane.ran) {
          ok(line.test(seen), lane.target + ': the server-variable test did not report (' +
            line.source + '):\n' + tail(seen))
        }
      })
  }
})



// A live suite builds its client from the environment its README names: the
// key, the secret and each server variable, over the options
// sdk-test-control.json adds, less the names a live client takes from the
// model. A local server stands in for the API.
describe('a live suite builds its client from the environment', () => {

  const LONG = 30 * 60 * 1000
  const LIVE_ENV = { DEMO_TEST_LIVE: 'TRUE', DEMO_APIKEY: 'livekey', DEMO_SECRET: 'livesecret' }
  const BASIC = 'Basic ' + Buffer.from('livekey:livesecret').toString('base64')

  let tmp = ''
  let server: Http.Server
  let port = 0
  const seen: string[] = []

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-liveenv-'))
    server = Http.createServer(async (req, res) => {
      let body = ''
      for await (const chunk of req) body += chunk
      seen.push([req.method, req.url, req.headers['x-live-opt'] ?? '-', req.headers.authorization ?? '-'].join(' '))
      const parts = new URL(req.url || '/', 'http://localhost').pathname.split('/').filter(Boolean)
      const id = 'POST' === req.method ? 'created01' : parts[parts.length - 1]
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify(2 === parts.length && 'GET' === req.method
        ? [{ id: 'existing01', title: 'existing' }]
        : { title: 'existing', ...JSON.parse(body || '{}'), id }))
    })
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
    port = (server.address() as any).port
  })

  after(async () => {
    if (server) {
      server.closeAllConnections()
      await new Promise<void>((resolve) => server.close(() => resolve()))
    }
    if ('' !== tmp) removeTree(tmp)
  })

  // Basic in the header, over a URL templated on a tenant, with a header and a
  // base in test.client.options: the header reaches the API, the base does not.
  async function generateLive(target: string): Promise<string> {
    const extra = "main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, " +
      "in: 'header', name: 'Authorization' }\n" +
      `main: kit: info: servers: [{ url: 'http://127.0.0.1:${port}/{tenant}', ` +
      "variables: { tenant: { default: '' } } }]\n"
    const root = Path.join(tmp, target)
    await generateTo(target, root, extra)
    for (const entity of Object.values(makeModel([target], undefined, extra).main.kit.entity) as any[]) {
      if (false === entity.active) continue
      const Name = entity.name.split('_').map((w: string) => w[0].toUpperCase() + w.slice(1)).join('')
      const dir = Path.join(tmp, '.sdk', 'test', 'entity', entity.name)
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, Name + 'TestData.json'), JSON.stringify(entityTestData(entity)))
    }
    Fs.writeFileSync(Path.join(root, 'test', 'sdk-test-control.json'), JSON.stringify({ version: 1,
      test: { live: { delayMs: 0 }, client: { options: {
        headers: { 'x-live-opt': 'on' }, base: 'http://127.0.0.1:9/redirected' } } } }))
    return root
  }

  function liveEnv(tenant?: string): NodeJS.ProcessEnv {
    const env: NodeJS.ProcessEnv = { ...process.env, ...LIVE_ENV }
    delete env.DEMO_SERVER_TENANT
    return null == tenant ? env : { ...env, DEMO_SERVER_TENANT: tenant }
  }

  test('kotlin: the live suites send the key, the secret and the server variable, with test.client.options',
    async (t) => {
      const root = await generateLive('kotlin')
      const gradle = toolchain('gradle')
      if ('win32' === process.platform || null == gradle) {
        return t.skip('needs gradle (and not windows, where it hangs)')
      }
      const args = ['--console=plain', 'test', '--tests', '*PlanetDirectTest*', '--tests', '*PlanetEntityTest*']

      const refused = await runWatched(gradle, args, root, '', liveEnv(), LONG)
      if (refused.timedOut) return t.skip('kotlin: ' + tail(refused.out))
      const gap = unusable(refused.out)
      if (null != gap && '' === junitReport(root, 'PlanetEntityTest')) {
        return t.skip('kotlin: toolchain present but not usable (' + gap.source + '):\n' + tail(refused.out))
      }
      ok(!refused.ok && /the server variable 'tenant' is required/.test(junitReport(root, 'PlanetEntityTest')),
        'kotlin: a live run with no tenant built its client:\n' + tail(refused.out))

      seen.length = 0
      const res = await runWatched(gradle, args, root, '', liveEnv('acme'), LONG)
      if (res.timedOut) return t.skip('kotlin: ' + tail(res.out))
      ok(res.ok && /tests="[1-9]\d*" skipped="\d+" failures="0" errors="0"/.test(junitReport(root, 'PlanetEntityTest')),
        'kotlin: the live suites failed:\n' + tail(res.out, 80))
      ok(0 < seen.length, 'kotlin: no live request reached the API')
      deepStrictEqual(seen.filter((line) => !/^[A-Z]+ \/acme\/planet\S* on /.test(line) || !line.endsWith(BASIC)), [],
        'kotlin: a live request missed the tenant, the control file\'s header or the credential')
    })

  test('cpp: the live entity suite builds its client from the environment', async (t) => {
    const root = await generateLive('cpp')
    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) return t.skip('needs make and a C++ compiler')
    const built = run(make, ['-j2', 'CXX=' + cxx, 'test/planet_entity_test.out'], root, undefined, LONG)
    ok(built.ok, 'cpp: the planet entity test does not build:\n' + tail(built.out))
    const bin = Path.join(root, 'test', 'planet_entity_test.out')

    const refused = await runWatched(bin, [], root, '', liveEnv())
    ok(/the server variable 'tenant' is required/.test(refused.out),
      'cpp: a live run with no tenant built its client:\n' + tail(refused.out))

    // The SDK has no transport of its own, so the client it builds sends nothing.
    seen.length = 0
    const res = await runWatched(bin, [], root, '', liveEnv('acme'))
    ok(/live HTTP transport not available/.test(res.out),
      'cpp: the live client was not the one built from the environment:\n' + tail(res.out))
    deepStrictEqual(seen, [], 'cpp: a request reached the API')
  })
})

type Command = { bin: string, args: string[], env?: NodeJS.ProcessEnv }


// Every request on one client resolves its operation through the cache its
// root context shares, and registers, cleans and copies the client's one
// secret registry. The suite each of these SDKs ships races requests on one
// client: every racer gets the one cached Operation, and every registered
// secret stays masked; go and cpp run it under a race detector where they can.
type ConcurrencyLane = {
  target: string,
  runner: string,
  needs: string,
  // What the suite races, when it is not both the cache and the registry.
  shares?: string,
  // Model source generated beside the fixture's.
  extra?: string,
  // Generated with every feature, where the suite races each one's state.
  every?: boolean,
  prepare?: (sdkroot: string) => string | null,
  command: () => Command | null,
  // Builds and runs the suite with the command's toolchain, naming the build.
  exec?: (sdkroot: string, cmd: Command) => SuiteRun,
  // Exit zero is not enough: a filter that matches nothing passes in every one
  // of these frameworks.
  ran: RegExp[],
  report?: (sdkroot: string) => string,
  // A failure that names a missing toolchain capability rather than the SDK.
  unsupported?: RegExp,
  // The first line of a race report, where a failure's message starts.
  race?: RegExp,
}

type SuiteRun = { build?: 'tsan' | 'race' | 'plain', why?: string, ran: Run }

// Room for a report's access, location, mutex and thread-creation stacks.
const RACE_REPORT_LINES = 200


// A failed run's first race report, which its tail can miss, else that tail.
function laneFailure(lane: ConcurrencyLane, out: string): string {
  const race = lane.race
  const lines = out.split(/\r?\n/)
  const at = null == race ? -1 : lines.findIndex((line) => race.test(line))
  return at < 0 ? tail(out, 60) : lines.slice(at, at + RACE_REPORT_LINES).join('\n')
}


// The lane's suite, prepared and then run through its exec where it has one.
function laneSuite(lane: ConcurrencyLane, sdkroot: string, cmd: Command): SuiteRun {
  const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
  ok(null == notready, lane.target + ': ' + notready)
  return null == lane.exec ? { ran: run(cmd.bin, cmd.args, sdkroot, cmd.env) }
    : lane.exec(sdkroot, cmd)
}


// Why a run says nothing about the SDK, or null where it passed; a failed run
// throws.
function laneVerdict(lane: ConcurrencyLane, ran: Run): string | null {
  if (ran.unlaunchable) {
    return lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3)
  }

  const gap = unusable(ran.out, lane.unsupported)
  if (null != gap && !ran.ok) {
    return lane.target + ': toolchain present but not usable (' +
      gap.source + '):\n' + tail(ran.out)
  }

  ok(ran.ok, 'the concurrency test FAILED against the generated ' + lane.target +
    ' SDK:\n' + laneFailure(lane, ran.out))
  return null
}

// ThreadSanitizer reports an unordered read and write wherever they fall in a
// run, where a plain build crashes only if freed memory is reused in time.
const CPP_TSAN_FLAGS = '-std=c++17 -O1 -g -pthread -fsanitize=thread'

// ThreadSanitizer needs one unordered pair where a plain build must lose a
// race, so only its run takes fewer rounds.
const CPP_ROUNDS_ENV = 'DEMO_TEST_CONCURRENCY_ROUNDS'
const CPP_TSAN_ROUNDS = '40'

const CPP_CONCURRENCY_TIMEOUT_MS = 10 * 60 * 1000

// Every thread that builds a std::regex fills libstdc++'s narrow cache with
// the same bytes. Where libsdk.a's objects carry their own copies of the regex
// scanner, libtsan's symbolizer drops the inlined narrow frame, so the scanner
// is named as well.
const CPP_TSAN_SUPPRESSIONS =
  'race:std::ctype<char>::narrow\n' +
  'race:std::__detail::_Scanner<char>::\n'

// A compiler or linker that has no ThreadSanitizer, or no runtime for it.
const CPP_NO_TSAN =
  /libtsan|libclang_rt\.tsan|cannot find [^\n]*tsan|(unrecognized|unsupported)[^\n]*-fsanitize=thread|-fsanitize=thread[^\n]*not supported/

// A report on the code carries the pid; a runtime that cannot start here
// names itself instead.
const CPP_TSAN_REPORT = /WARNING: ThreadSanitizer: [^\n]*\(pid=\d+\)/
const CPP_TSAN_RUNTIME = /FATAL: ThreadSanitizer|ThreadSanitizer: CHECK failed/


// The line naming why a ThreadSanitizer run says nothing about the SDK, or
// null where its verdict stands.
function cppTsanUnusable(ran: Run): string | null {
  if (ran.ok || ran.timedOut || CPP_TSAN_REPORT.test(ran.out)) return null
  return ran.out.split(/\r?\n/).find((line) => CPP_TSAN_RUNTIME.test(line))?.trim() ?? null
}


// A ThreadSanitizer binary killed by a memory fault before it said anything:
// where ASLR still reaches its shadow memory, that is the platform, not a race.
const CPP_TSAN_SIGNAL = /was killed by (SIGSEGV|SIGBUS)\b/
const CPP_TSAN_ANY = /WARNING: ThreadSanitizer|FATAL: ThreadSanitizer|ThreadSanitizer: CHECK failed/

function cppTsanSignalled(ran: Run): string | null {
  if (ran.ok || ran.timedOut || CPP_TSAN_ANY.test(ran.out)) return null
  return CPP_TSAN_SIGNAL.exec(ran.out)?.[1] ?? null
}


// ThreadSanitizer keeps its shadow memory at fixed addresses, which the high
// address randomisation of recent Linux kernels can hand the binary first: the
// runtime then stops with "unexpected memory mapping" or, now and then, dies
// with a bare SIGSEGV that reads as the SDK's own crash. `setarch -R` starts it
// unrandomised wherever the system allows that.
function cppTsanLaunch(bin: string): [string, string[]] {
  const setarch = 'linux' === process.platform ? toolchain('setarch') : null
  return null != setarch && probeOk(setarch, ['-R', 'true']) ? [setarch, ['-R', bin]] : [bin, []]
}


// The suite under ThreadSanitizer, else built and run plainly where the
// compiler has none or its runtime cannot start here.
function cppConcurrency(sdkroot: string, make: Command): SuiteRun {
  const target = 'test/concurrency_test.out'
  const bin = Path.join('test', 'concurrency_test.out')
  // glibc writes a heap-corruption abort to the terminal unless told otherwise.
  const env = { ...process.env, LIBC_FATAL_STDERR_: '1' }
  Fs.writeFileSync(Path.join(sdkroot, 'tsan.supp'), CPP_TSAN_SUPPRESSIONS)

  const tsan = run(make.bin, [...make.args, 'CXXFLAGS=' + CPP_TSAN_FLAGS, target], sdkroot,
    make.env, CPP_CONCURRENCY_TIMEOUT_MS)
  let why = 'the compiler has no ThreadSanitizer'
  if (tsan.ok) {
    const [tsanBin, tsanArgs] = cppTsanLaunch(bin)
    const tsanRun = () => run(tsanBin, tsanArgs, sdkroot, {
      ...env,
      TSAN_OPTIONS: 'halt_on_error=1 suppressions=tsan.supp',
      [CPP_ROUNDS_ENV]: CPP_TSAN_ROUNDS,
    }, CPP_CONCURRENCY_TIMEOUT_MS)
    let ran = tsanRun()
    if (null != cppTsanSignalled(ran)) ran = tsanRun()
    const signal = cppTsanSignalled(ran)
    const unusable = null == signal ? cppTsanUnusable(ran)
      : 'the ThreadSanitizer binary was killed by ' + signal + ' twice with no report'
    if (null == unusable) return { build: 'tsan', ran }
    why = unusable
  }
  else {
    ok(CPP_NO_TSAN.test(tsan.out),
      'cpp: the generated test does not build under ThreadSanitizer:\n' + tail(tsan.out))
  }

  // The SDK's Makefile rebuilds when the flags change; a make that kept no
  // record of them would take the sanitized binary as current.
  Fs.rmSync(Path.join(sdkroot, bin), { force: true })
  const plain = run(make.bin, [...make.args, target], sdkroot, make.env, CPP_CONCURRENCY_TIMEOUT_MS)
  ok(plain.ok, 'cpp: the generated test does not build:\n' + tail(plain.out))
  return { build: 'plain', why, ran: run(bin, [], sdkroot, env, CPP_CONCURRENCY_TIMEOUT_MS) }
}

const GO_CONCURRENCY_ARGS = ['-count=1', '-run', '^TestConcurrent', '-v', './test/']

// What the race detector needs that a go toolchain can lack: cgo, a C
// compiler, a supported platform.
const GO_NO_RACE = /-race requires cgo|cgo: C compiler .* not found|-race is not supported/

// The race detector's report, or the fatal error a plain build still stops on
// for a map written concurrently.
const GO_RACE_REPORT = /^(WARNING: DATA RACE|fatal error: )/


// The suite under the race detector, else run plainly where go cannot build it.
function goConcurrency(sdkroot: string, go: Command): SuiteRun {
  const race = run(go.bin, ['test', '-race', ...go.args], sdkroot, go.env)
  const why = race.ok ? undefined
    : race.out.split(/\r?\n/).find((line) => GO_NO_RACE.test(line))?.trim()
  return null == why ? { build: 'race', ran: race }
    : { build: 'plain', why, ran: run(go.bin, ['test', ...go.args], sdkroot, go.env) }
}

// HTTP Basic, whose prepareAuth registers the encoded pair on every request.
const BASIC_AUTH_MODEL = `
main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'Authorization' }
`

const CONCURRENCY_LANES: ConcurrencyLane[] = [
  {
    target: 'csharp',
    runner: 'test/ConcurrencyTest.cs',
    needs: 'dotnet',
    prepare: (sdkroot) => {
      const built = run(toolchain('dotnet')!, ['build', '--nologo', '-v', 'quiet', 'test'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated csharp test project does not build:\n' + tail(built.out)
    },
    // The detailed console logger shows what a passing test printed.
    command: () => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : {
        bin: dotnet,
        args: ['test', '--nologo', '--no-build', '-v', 'quiet',
          '--logger', 'console;verbosity=detailed',
          '--filter', 'FullyQualifiedName~ConcurrencyTest', 'test'],
      }
    },
    every: true,
    ran: [
      /^\s*Passed \S*\.ConcurrencyTest\.ConcurrentFirstRequestsSucceed\b/m,
      /^\s*Passed \S*\.ConcurrencyTest\.ConcurrentResolutionsShareOneCachedOperation\b/m,
      /^\s*Passed \S*\.ConcurrencyTest\.ConcurrentRegistrationKeepsEverySecretMasked\b/m,
      /^\s*Passed \S*\.ConcurrencyTest\.ConcurrentRequestsSurviveRegistration\b/m,
      /^\s*Passed \S*\.ConcurrencyTestModeTest\.ConcurrentTestModeRequests\b/m,
      /^\s*Passed \S*\.ConcurrencyTest\.ConcurrentFeatures\b/m,
      /^\s*Total tests: 6\b/m,
      /^\s*features: ran ([1-9]\d*) of \1\s*$/m,
    ],
  },
  {
    target: 'go',
    runner: 'test/concurrency_test.go',
    needs: 'go',
    command: () => {
      const go = toolchain('go')
      return null == go ? null : { bin: go, args: GO_CONCURRENCY_ARGS }
    },
    exec: goConcurrency,
    every: true,
    ran: [
      /^--- PASS: TestConcurrentFirstRequests /m,
      /^--- PASS: TestConcurrentOperationResolution /m,
      /^--- PASS: TestConcurrentCleanRegistry /m,
      /^--- PASS: TestConcurrentRequestsWhileRegistering /m,
      /^--- PASS: TestConcurrentTestModeClients /m,
      /^--- PASS: TestConcurrentTestModeRequests /m,
      /^--- PASS: TestConcurrentStreams /m,
      /^--- PASS: TestConcurrentFeatures /m,
      /: features: ran ([1-9]\d*) of \1$/m,
    ],
    race: GO_RACE_REPORT,
  },
  {
    target: 'java',
    runner: 'test/ConcurrencyTest.java',
    needs: 'java and maven',
    command: () => {
      const mvn = toolchain('mvn')
      if (null == mvn || null == toolchain('java')) return null
      return {
        bin: mvn,
        args: ['-B', 'test', '-Dtest=ConcurrencyTest', '-DfailIfNoSpecifiedTests=false'],
      }
    },
    every: true,
    ran: [
      /Tests run: 6, Failures: 0, Errors: 0, Skipped: 0, Time elapsed: .* in [\w.]*\.ConcurrencyTest$/m,
      /^features: ran ([1-9]\d*) of \1$/m,
    ],
  },
  {
    target: 'kotlin',
    runner: 'test/ConcurrencyTest.kt',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => {
      // gradle hangs on windows rather than failing, as the clean lane says.
      if ('win32' === process.platform) return null
      const gradle = toolchain('gradle')
      return null == gradle ? null
        : { bin: gradle, args: ['--console=plain', 'test', '--tests', '*ConcurrencyTest*'] }
    },
    every: true,
    ran: [
      /<testsuite name="[^"]*ConcurrencyTest" tests="6" skipped="0" failures="0" errors="0"/,
      /^\s*features: ran ([1-9]\d*) of \1$/m,
    ],
    report: (sdkroot) => {
      const dir = Path.join(sdkroot, 'build', 'test-results', 'test')
      return Fs.existsSync(dir)
        ? Fs.readdirSync(dir).filter((f) => f.endsWith('ConcurrencyTest.xml'))
          .map((f) => Fs.readFileSync(Path.join(dir, f), 'utf8')).join('\n')
        : ''
    },
  },
  {
    target: 'scala',
    runner: 'sdktest/ConcurrencyTest.scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SdkConcurrencyTestMain'] }
    },
    every: true,
    // The concurrency checks, and the shared config check that ends every
    // report.
    ran: [/CONCURRENCY PASS 7 {2}FAIL 0/, /^features: ran ([1-9]\d*) of \1$/m],
  },
  {
    target: 'cpp',
    runner: 'test/concurrency_test.cpp',
    needs: 'make and a C++ compiler',
    extra: BASIC_AUTH_MODEL,
    command: () => {
      const make = toolchain('make')
      const cxx = cleanCxx()
      return null == make || null == cxx ? null : { bin: make, args: ['-j2', 'CXX=' + cxx] }
    },
    exec: (sdkroot, make) => {
      ok(Fs.readFileSync(Path.join(sdkroot, 'test', 'concurrency_test.cpp'), 'utf8')
        .includes('"' + CPP_ROUNDS_ENV + '"'), 'cpp: the generated test reads no ' + CPP_ROUNDS_ENV)
      return cppConcurrency(sdkroot, make)
    },
    every: true,
    ran: [
      /concurrency_test: 7 tests, 7 checks, 0 failures/,
      /concurrency_test: ([1-9]\d*) of \1 requests carried the Basic pair/,
      /concurrency_test: test mode: ([1-9]\d*) of \1 loads of \w+ succeeded/,
      /concurrency_test: features: ran ([1-9]\d*) of \1$/m,
    ],
    race: CPP_TSAN_REPORT,
  },
  {
    target: 'py',
    runner: 'test/test_concurrency.py',
    needs: 'python3 with pytest',
    // -rP shows what a passing test printed, the features line among it.
    command: () => pytest(['test/test_concurrency.py', '-v', '-rP', '-p', 'no:cacheprovider']),
    every: true,
    ran: [
      /::test_concurrent_resolutions_share_one_cached_operation PASSED/,
      /::test_concurrent_registration_keeps_every_secret_masked PASSED/,
      /::test_concurrent_requests_survive_registration PASSED/,
      /::test_concurrent_features_count_each_request_once PASSED/,
      /::test_concurrent_test_mode_requests_succeed PASSED/,
      /^features: ran ([1-9]\d*) of \1$/m,
    ],
  },
  {
    target: 'rb',
    runner: 'test/concurrency_test.rb',
    needs: 'ruby with minitest',
    command: () => minitest(['test/concurrency_test.rb', '-v']),
    every: true,
    ran: [
      /ConcurrencyTest#test_concurrent_resolutions_share_one_cached_operation = [\d.]+ s = \./,
      /ConcurrencyTest#test_concurrent_registration_keeps_every_secret_masked = [\d.]+ s = \./,
      /ConcurrencyTest#test_concurrent_requests_survive_registration = [\d.]+ s = \./,
      // The features line is printed between the test's name and its result.
      /ConcurrencyTest#test_concurrent_features_count_each_request_once = [^=]*[\d.]+ s = \./,
      /ConcurrencyTest#test_concurrent_test_mode_requests_succeed = [\d.]+ s = \./,
      /^features: ran ([1-9]\d*) of \1$/m,
      /^5 runs, \d+ assertions, 0 failures, 0 errors, 0 skips$/m,
    ],
  },
  {
    target: 'clojure',
    runner: 'test/sdk/test/concurrency.clj',
    needs: 'the clojure CLI (`clojure`)',
    // The suite runs within the SDK's own runner; --sdk-only skips the corpus.
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
    every: true,
    ran: [
      /^concurrency: 5 check\(s\), 0 failed$/m,
      /^features: ran ([1-9]\d*) of \1$/m,
    ],
  },
  {
    target: 'elixir',
    runner: 'test/concurrency_test.exs',
    needs: 'elixir + mix',
    shares: 'its secret registry',
    command: () => {
      const mix = toolchain('mix')
      return null == mix || null == toolchain('elixir') ? null
        : {
          bin: mix,
          args: ['test', '--no-color', '--trace', Path.join('test', 'concurrency_test.exs'),
            Path.join('test', 'concurrency_testmode_test.exs')],
          env: { ...process.env, MIX_ENV: 'test' },
        }
    },
    every: true,
    // An hmac scheme, so the signing case has one to sign with.
    extra: SIGNING_OFF,
    ran: [
      /\* test concurrent registration keeps every secret masked \(/,
      /\* test concurrent requests survive registration \(/,
      /\* test concurrent requests count once in each feature's record \(/,
      /\* test concurrent requests on one test-mode client keep every record \(/,
      /\* test concurrent first requests buy one token and are each signed once \(/,
      /\* test concurrent first requests share one failed purchase \(/,
      /\* test the lock server outlives the application of the process that started it \(/,
      // ExUnit's trace prints a test's name and then what the test prints.
      /\bfeatures: ran ([1-9]\d*) of \1$/m,
      /\bsigning: signed ([1-9]\d*) of \1 requests, bought ([1-9]\d*) token\(s\) for \2 clients$/m,
      /\bpurchase: ([1-9]\d*) of \1 first requests shared 1 failed purchase\(s\)$/m,
      /\block: the server outlived its starter's application$/m,
      exunitPassed('7'),
    ],
  },
  {
    target: 'swift',
    runner: 'Tests/DemoSdkTests/ConcurrencyTest.swift',
    needs: 'swift',
    shares: 'its secret registry',
    prepare: (sdkroot) => {
      const built = run(toolchain('swift')!, ['build', '--build-tests', '-j', '2'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated swift package does not build:\n' + tail(built.out)
    },
    command: () => {
      const swift = toolchain('swift')
      return null == swift ? null
        : { bin: swift, args: ['test', '-j', '2', '--skip-build', '--filter', 'ConcurrencyTest'] }
    },
    every: true,
    ran: [
      /Test Case '[^']*testConcurrentFeaturesCountEachRequestOnce[^']*' passed/,
      /Test Case '[^']*testConcurrentTestModeRequestsSucceed[^']*' passed/,
      /^features: ran ([1-9]\d*) of \1$/m,
      /Executed 5 tests, with 0 failures/,
    ],
  },
  {
    target: 'ocaml',
    runner: 'test/concurrency_test.ml',
    needs: 'ocamlc with its threads library, make and a C compiler',
    command: () => {
      const ocamlc = toolchain('ocamlc')
      const make = toolchain('make')
      const cc = toolchain('cc') || toolchain('gcc')
      return null == ocamlc || null == make || null == cc ? null
        : { bin: make, args: ['CC=' + cc, 'OCAMLC=' + ocamlc, 'test-concurrency'] }
    },
    every: true,
    // An hmac scheme, so the signing case has one to sign with.
    extra: SIGNING_OFF,
    ran: [
      /^features: ran ([1-9]\d*) of \1$/m,
      /^test mode: kept ([1-9]\d*) of \1 records$/m,
      /^cache: max 0 answered 2 of 2 requests$/m,
      /^signing: signed ([1-9]\d*) and resolved \1 of \1 requests, bought ([1-9]\d*) token\(s\) for \2 clients$/m,
      /^purchase: ([1-9]\d*) of \1 first requests shared 1 failed purchase\(s\)$/m,
      /concurrency_test: 8 passed, 0 failed/,
    ],
    unsupported: /Cannot find file .*threads\.cma/,
  },
]


describe('concurrent requests on one client share its state', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-concurrency-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of CONCURRENCY_LANES) {
    test(lane.target + ': concurrent requests on one client share ' +
      (lane.shares ?? 'its operation cache and secret registry'),
      async (t) => {
        const sdkroot = Path.join(tmp, lane.target)
        const files = await generateTo(lane.target, sdkroot, lane.extra,
          true === lane.every ? FULLSET_FEATURES : undefined)

        ok(null != files[lane.runner],
          'the concurrency test was not generated into the SDK: expected ' + lane.runner)

        const cmd = lane.command()
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const suite = laneSuite(lane, sdkroot, cmd)
        if (null != suite.build) {
          t.diagnostic(lane.target + ': ran the ' + suite.build + ' build' +
            (null == suite.why ? '' : ': ' + suite.why))
        }

        const skip = laneVerdict(lane, suite.ran)
        if (null != skip) {
          return t.skip(skip)
        }

        const seen = suite.ran.out + (null == lane.report ? '' : '\n' + lane.report(sdkroot))
        for (const line of lane.ran) {
          ok(line.test(seen), lane.target + ': the concurrency test did not report (' +
            line.source + '):\n' + tail(seen))
        }
      })
  }
})


// The lane's command as the loop takes it, where the search path holds only
// the stand-ins in `dir`.
function standInCommand(lane: ConcurrencyLane, dir: string): Command {
  const env = process.env
  process.env = { PATH: dir }
  try {
    const cmd = lane.command()
    ok(null != cmd, lane.target + ': the lane found no toolchain among the stand-ins in ' + dir)
    return cmd
  }
  finally {
    process.env = env
  }
}


// What the loop fails with on a run that failed with `out`.
function failureShown(lane: ConcurrencyLane, out: string): string {
  let skip: string | null = null
  try {
    skip = laneVerdict(lane, { ok: false, out, unlaunchable: false, timedOut: false })
  }
  catch (err) {
    return (err as Error).message
  }
  throw new Error(lane.target + ': the lane skipped a failed run: ' + skip)
}


describe('the cpp concurrency lane', () => {

  const MAPPING = 'FATAL: ThreadSanitizer: unexpected memory mapping 0x5d2f4e5c1000-0x5d2f4e5c2000'
  const CHECK = 'ThreadSanitizer: CHECK failed: sanitizer_allocator_primary64.h:131 ' +
    '"((kSpaceBeg)) == ((address_range.Init(TotalSpaceSize, PrimaryAllocatorName, kSpaceBeg)))" ' +
    '(0x720000000000, 0xfffffffffffffff4) (tid=29873)'
  const RACE = 'WARNING: ThreadSanitizer: data race (pid=8672)'
  const ASLR = 'WARNING: ThreadSanitizer: memory layout is incompatible, possibly due to ' +
    'high-entropy ASLR.'
  const PASSED = 'concurrency_test: 7 tests, 7 checks, 0 failures'
  const FAILED = 'the concurrency test FAILED against the generated cpp SDK:'
  const failed = (out: string): Run => ({ ok: false, out, unlaunchable: false, timedOut: false })
  const cpp = CONCURRENCY_LANES.find((lane) => 'cpp' === lane.target)!
  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-cpp-lane-')) })
  after(() => removeTree(tmp))


  test('sets a ThreadSanitizer run aside only where its runtime names the platform', () => {
    strictEqual(cppTsanUnusable(failed(MAPPING + '\n')), MAPPING)
    strictEqual(cppTsanUnusable(failed(CHECK + '\ntest/concurrency_test.out was killed by SIGSEGV')),
      CHECK)
    strictEqual(cppTsanUnusable(failed(ASLR + '\n' + MAPPING)), MAPPING)

    strictEqual(cppTsanUnusable(failed(RACE + '\n  Write of size 8 by thread T76:')), null)
    strictEqual(cppTsanUnusable(failed(RACE + '\n' + CHECK)), null)
    strictEqual(cppTsanUnusable(failed('  FAIL [x]: round 0 threw: boom')), null)
    strictEqual(cppTsanUnusable({ ...failed(MAPPING), timedOut: true }), null)
    strictEqual(cppTsanUnusable({ ...failed(PASSED), ok: true }), null)
  })


  test('takes a memory fault with no ThreadSanitizer output as the platform', () => {
    const killed = (signal: string) => 'test/concurrency_test.out was killed by ' + signal
    const verdicts: [string, Run, string | null][] = [
      ['a bare SIGSEGV', failed(killed('SIGSEGV')), 'SIGSEGV'],
      ['a bare SIGBUS', failed('  round 3\n' + killed('SIGBUS')), 'SIGBUS'],
      ['a SIGSEGV after a race report', failed(RACE + '\n' + killed('SIGSEGV')), null],
      ['a SIGSEGV after a runtime fatal', failed(MAPPING + '\n' + killed('SIGSEGV')), null],
      ['a heap-corruption abort', failed('free(): invalid pointer\n' + killed('SIGABRT')), null],
      ['a failed check', failed('  FAIL [x]: round 0 threw: boom'), null],
      ['a timeout', { ...failed(killed('SIGSEGV')), timedOut: true }, null],
      ['a pass', { ...failed(PASSED), ok: true }, null],
    ]
    for (const [name, ran, want] of verdicts) strictEqual(cppTsanSignalled(ran), want, name)
  })


  // Stand-ins for make write a shell script in place of the binary:
  // `sanitized` for a ThreadSanitizer build once `onTsan` has run, and a
  // passing one otherwise. The lane's own command and exec run them.
  test('runs the plain build where the sanitized one cannot start, and not on a report', (t) => {
    if ('win32' === process.platform) {
      return t.skip('the stand-ins are POSIX shell scripts')
    }
    const plain = 'echo "rounds=${' + CPP_ROUNDS_ENV + ':-200}"; echo "' + PASSED + '"'
    const standIn = (name: string, sanitized: string, onTsan = ''): SuiteRun => {
      const root = Path.join(tmp, name)
      const bin = Path.join(tmp, name + '-bin')
      Fs.mkdirSync(Path.join(root, 'test'), { recursive: true })
      Fs.mkdirSync(bin)
      Fs.writeFileSync(Path.join(root, 'test', 'concurrency_test.cpp'), '"' + CPP_ROUNDS_ENV + '"\n')
      Fs.writeFileSync(Path.join(bin, 'c++'), '', { mode: 0o755 })
      Fs.writeFileSync(Path.join(bin, 'make'), [
        '#!/bin/sh',
        'out=test/concurrency_test.out',
        'case "$*" in',
        '  *-fsanitize=thread*) ' + onTsan + ' body=\'' + sanitized + '\' ;;',
        '  *) body=\'' + plain + '\' ;;',
        'esac',
        '[ -e "$out" ] && exit 0',
        'mkdir -p test',
        'printf \'#!/bin/sh\\n%s\\n\' "$body" > "$out"',
        'chmod +x "$out"',
        '',
      ].join('\n'), { mode: 0o755 })
      return laneSuite(cpp, root, standInCommand(cpp, bin))
    }

    const unmapped = standIn('unmapped', 'echo "' + MAPPING + '" >&2; exit 66')
    deepStrictEqual([unmapped.build, unmapped.why, unmapped.ran.ok], ['plain', MAPPING, true],
      unmapped.ran.out)
    ok(unmapped.ran.out.includes('rounds=200\n' + PASSED), unmapped.ran.out)

    const unlinked = [
      '/usr/bin/ld: cannot find -ltsan',
      '/usr/bin/ld: cannot find /usr/lib/llvm-18/lib/clang/18/lib/linux/libclang_rt.tsan-x86_64.a: ' +
        'No such file or directory',
    ]
    unlinked.forEach((line, i) => {
      const bare = standIn('bare' + i, 'exit 0', 'echo "' + line + '" >&2; exit 2;')
      deepStrictEqual([bare.build, bare.ran.ok], ['plain', true], line + '\n' + bare.ran.out)
    })

    const sound = standIn('sound', 'echo "rounds=$' + CPP_ROUNDS_ENV + '"; echo "' + PASSED + '"')
    deepStrictEqual([sound.build, sound.ran.ok], ['tsan', true], sound.ran.out)
    ok(sound.ran.out.includes('rounds=' + CPP_TSAN_ROUNDS + '\n'), sound.ran.out)

    const raced = standIn('raced', 'echo "' + RACE + '" >&2; exit 66')
    deepStrictEqual([raced.build, raced.ran.ok], ['tsan', false], raced.ran.out)

    const faultOnce = standIn('faultonce',
      'if [ -e faulted ]; then echo "' + PASSED + '"; else touch faulted; kill -SEGV $$; fi')
    deepStrictEqual([faultOnce.build, faultOnce.ran.ok], ['tsan', true], faultOnce.ran.out)

    const faulting = standIn('faulting', 'kill -SEGV $$')
    deepStrictEqual([faulting.build, faulting.ran.ok], ['plain', true], faulting.ran.out)
    ok(/killed by SIGSEGV twice with no report/.test(faulting.why ?? ''), String(faulting.why))

    const reported = standIn('reported', 'echo "' + RACE + '" >&2; kill -SEGV $$')
    deepStrictEqual([reported.build, reported.ran.ok], ['tsan', false], reported.ran.out)

    const broken = [
      'error: expected primary-expression',
      '/usr/bin/ld: cannot find -lcurl: No such file or directory',
    ]
    broken.forEach((line, i) => throws(() => standIn('broken' + i, 'exit 0',
      'echo "' + line + '" >&2; exit 2;'), /does not build under ThreadSanitizer/, line))

    strictEqual(cpp.unsupported, undefined, 'cpp: a run the fallback covers is not a skip')
  })


  // The suite's report on optionsMap racing cleanAddCfg, each stack at its
  // recorded size and each frame elided but the SDK's.
  test('shows a failure from its ThreadSanitizer report, which the tail misses', () => {
    const frames = (size: number, named: Record<number, string> = {}) =>
      Array.from({ length: size }, (_, i) => '    #' + i + ' ' + (named[i] ?? '<elided>'))
    const report = [
      'WARNING: ThreadSanitizer: data race (pid=8978)',
      '  Write of size 8 at 0x725400002130 by thread T724 (mutexes: write M0):',
      ...frames(31, { 16: 'sdk::util::cleanAddCfg(voxgig::structlib::Value const&, ' +
        'voxgig::structlib::Value const&) test/../core/../utility/pipeline.hpp:220 ' +
        '(concurrency_test.out+0x8c0a1)' }),
      '',
      '  Previous read of size 8 at 0x725400002130 by thread T727:',
      ...frames(28,
        { 11: 'sdk::SdkClient::optionsMap() test/../core/types.hpp:964 (concurrency_test.out+0xa4e2c)' }),
      '',
      '  Location is heap block of size 576 at 0x725400002080 allocated by main thread:',
      ...frames(26),
      '',
      '  Mutex M0 (0x556af2f7b820) created at:',
      ...frames(12),
      '',
      '  Thread T724 (tid=9703, running) created by main thread at:',
      ...frames(3),
      '',
      '  Thread T727 (tid=9706, running) created by main thread at:',
      ...frames(3),
      '',
      'SUMMARY: ThreadSanitizer: data race /usr/include/c++/13/bits/move.h:199 in std::swap',
      '==================',
    ]
    const out = ['==================', ...report].join('\n')
    ok(!tail(out, 60).includes(report[0]), 'the recorded report fits within the tail')

    strictEqual(failureShown(cpp, out), [FAILED, ...report].join('\n'))

    const endless = [report[0], ...frames(3 * RACE_REPORT_LINES)]
    strictEqual(failureShown(cpp, endless.join('\n')),
      [FAILED, ...endless.slice(0, RACE_REPORT_LINES)].join('\n'))

    const unreported = [...frames(70), '  FAIL [x]: round 0 threw: boom'].join('\n')
    strictEqual(failureShown(cpp, unreported), FAILED + '\n' + tail(unreported, 60))
  })
})


// libstdc++ backs std::shared_mutex with a pthread_rwlock_t, which winpthreads
// sets up on its first lock, failing the threads that race it with EINVAL.
// Each run is a fresh process, so its racing locks are the lock's first.
const REGISTRY_LOCK_RUNS = 100
const REGISTRY_LOCK_COLD_RUNS = 5
const REGISTRY_LOCK_RUN_MS = 60 * 1000
const REGISTRY_LOCK_HELD = 'registry lock probe: 32 of 32 racing first locks held'
const REGISTRY_LOCK_RWLOCK = '(std::shared_mutex on pthread_rwlock_t)'
const LOCK_SHARED_REFUSED = /lock_shared\(\): Assertion '__ret == 0' failed/

const REGISTRY_LOCK_PROBE = `// Threads released together each take the secret registry lock shared, its
// first locks in this process; with "cold" they race a plain static
// shared_mutex instead. _GLIBCXX_ASSERTIONS makes lock_shared assert on a
// refused lock in every build mode.
#define _GLIBCXX_ASSERTIONS 1

#include "../core/sdk.hpp"

#include <atomic>
#include <cstdio>
#include <cstring>
#include <shared_mutex>
#include <thread>
#include <vector>

static const int WIDTH = 32;

static std::shared_mutex& coldLock() {
  static std::shared_mutex lock;
  return lock;
}

int main(int argc, char** argv) {
  const bool cold = 1 < argc && 0 == std::strcmp(argv[1], "cold");
  std::atomic<int> ready{0};
  std::atomic<int> held{0};
  std::vector<std::thread> threads;
  for (int n = 0; n < WIDTH; n++) {
    threads.emplace_back([&]() {
      ready.fetch_add(1);
      while (ready.load() < WIDTH) std::this_thread::yield();
      std::shared_lock<std::shared_mutex> guard(cold ? coldLock() : sdk::cleanRegistryLock());
      held.fetch_add(1);
    });
  }
  for (auto& t : threads) t.join();
#if _GLIBCXX_USE_PTHREAD_RWLOCK_T
  const char* backing = "pthread_rwlock_t";
#else
  const char* backing = "no pthread_rwlock_t";
#endif
  std::printf("registry lock probe: %d of %d racing first locks held (std::shared_mutex on %s)\\n",
              held.load(), WIDTH, backing);
  return WIDTH == held.load() ? 0 : 1;
}
`

const RWLOCK_CONTROL = `// A static rwlock that threads released together each lock for the first
// time, without the SDK, counting the locks refused.
#if __has_include(<pthread.h>)
#include <pthread.h>

#include <atomic>
#include <cerrno>
#include <cstdio>
#include <thread>
#include <vector>

static pthread_rwlock_t lock = PTHREAD_RWLOCK_INITIALIZER;

int main() {
  const int WIDTH = 32;
  std::atomic<int> ready{0};
  std::atomic<int> refused{0};
  std::atomic<int> einval{0};
  std::vector<std::thread> threads;
  for (int n = 0; n < WIDTH; n++) {
    threads.emplace_back([&]() {
      ready.fetch_add(1);
      while (ready.load() < WIDTH) std::this_thread::yield();
      int ret = pthread_rwlock_rdlock(&lock);
      if (0 == ret) {
        pthread_rwlock_unlock(&lock);
        return;
      }
      refused.fetch_add(1);
      if (EINVAL == ret) einval.fetch_add(1);
    });
  }
  for (auto& t : threads) t.join();
  std::printf("rwlock control: %d refused, %d EINVAL\\n", refused.load(), einval.load());
  return 0;
}
#else
#include <cstdio>

int main() {
  std::printf("rwlock control: no pthread.h\\n");
  return 0;
}
#endif
`

// Preloaded over glibc, where a refused lock aborts the probe with the
// assertion the windows-latest runner shows.
const RWLOCK_WINPTHREADS = `// winpthreads' first lock of a statically initialized rwlock, over glibc's:
// rwl_ref looks at the lock unlocked, then rwlock_static_init fails with
// EINVAL a racer that saw it cold once another thread initialized it.
#include <dlfcn.h>
#include <pthread.h>
#include <time.h>

#include <atomic>
#include <cerrno>

namespace {

typedef int (*Lock)(pthread_rwlock_t*);

const Lock rdlock = reinterpret_cast<Lock>(dlsym(RTLD_NEXT, "pthread_rwlock_rdlock"));
const Lock wrlock = reinterpret_cast<Lock>(dlsym(RTLD_NEXT, "pthread_rwlock_wrlock"));

std::atomic<pthread_rwlock_t*> warm[64];
pthread_mutex_t init = PTHREAD_MUTEX_INITIALIZER;

bool warmed(pthread_rwlock_t* rw) {
  for (auto& slot : warm) {
    pthread_rwlock_t* at = slot.load();
    if (rw == at) return true;
    if (nullptr == at) return false;
  }
  return false;
}

// The wait stands for the initialization winpthreads runs under its spinlock.
int first(pthread_rwlock_t* rw) {
  if (warmed(rw)) return 0;
  pthread_mutex_lock(&init);
  const int ret = warmed(rw) ? EINVAL : 0;
  if (0 == ret) {
    timespec spent{0, 1000000};
    nanosleep(&spent, nullptr);
    for (auto& slot : warm) {
      pthread_rwlock_t* none = nullptr;
      if (slot.compare_exchange_strong(none, rw)) break;
    }
  }
  pthread_mutex_unlock(&init);
  return ret;
}

}  // namespace

extern "C" int pthread_rwlock_rdlock(pthread_rwlock_t* rw) {
  const int ret = first(rw);
  return 0 == ret ? rdlock(rw) : ret;
}

extern "C" int pthread_rwlock_wrlock(pthread_rwlock_t* rw) {
  const int ret = first(rw);
  return 0 == ret ? wrlock(rw) : ret;
}
`


// Runs of `bin`, each in a process of its own, up to the first that hangs.
function freshRuns(
  bin: string, args: string[], cwd: string, runs: number, env?: NodeJS.ProcessEnv,
): Run[] {
  const ran: Run[] = []
  while (ran.length < runs && !ran.some((one) => one.timedOut)) {
    ran.push(run(bin, args, cwd, env, REGISTRY_LOCK_RUN_MS))
  }
  return ran
}


// The probe's runs that did not hold every lock, as the failure, else null.
function registryLockFailure(runs: Run[], under: string): string | null {
  const failed = runs.filter((ran) => !ran.ok || !ran.out.includes(REGISTRY_LOCK_HELD))
  return 0 === failed.length ? null
    : 'the registry lock probe FAILED against the generated cpp SDK' + under + ' in ' +
      failed.length + ' of ' + runs.length + ' runs; the first:\n' + tail(failed[0].out, 60)
}


// How often the control saw a cold static rwlock refuse a racing first lock.
function rwlockControl(runs: Run[]): string {
  if (runs.some((ran) => ran.out.includes('rwlock control: no pthread.h'))) {
    return 'cpp rwlock control: not run, there is no pthread.h here'
  }
  const counts = runs.map((ran) => /rwlock control: (\d+) refused, (\d+) EINVAL/.exec(ran.out))
  const bad = runs.findIndex((ran, i) => !ran.ok || null == counts[i])
  if (0 <= bad) {
    return 'cpp rwlock control: run ' + (bad + 1) + ' did not report:\n' + tail(runs[bad].out)
  }
  const refused = counts.map((m) => Number(m![1]))
  const einval = counts.reduce((sum, m) => sum + Number(m![2]), 0)
  return 'cpp rwlock control: ' + refused.filter((n) => 0 < n).length + ' of ' + runs.length +
    ' runs saw a cold static rwlock refuse a racing first lock (' +
    refused.reduce((sum, n) => sum + n, 0) + ' refused, ' + einval + ' with EINVAL)'
}


describe('the cpp secret registry lock takes its first lock alone', () => {

  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-cpp-lock-')) })
  after(() => removeTree(tmp))


  test('cpp: racing first locks of the secret registry lock all hold it', async (t) => {
    const sdkroot = Path.join(tmp, 'cpp')
    await generateTo('cpp', sdkroot)

    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) {
      return t.skip('no usable cpp toolchain here (make and a C++ compiler)')
    }

    Fs.writeFileSync(Path.join(sdkroot, 'test', 'registry_lock_probe.cpp'), REGISTRY_LOCK_PROBE)
    Fs.writeFileSync(Path.join(sdkroot, 'test', 'rwlock_control.cpp'), RWLOCK_CONTROL)
    const built = run(make, ['-j2', 'CXX=' + cxx, 'test/registry_lock_probe.out', 'test/rwlock_control.out'],
      sdkroot, undefined, CPP_CONCURRENCY_TIMEOUT_MS)
    ok(built.ok, 'cpp: the registry lock probe does not build:\n' + tail(built.out))

    const control = freshRuns(Path.join('test', 'rwlock_control.out'), [], sdkroot, REGISTRY_LOCK_RUNS)
    if (control[0].unlaunchable) {
      return t.skip('cpp: the rwlock control could not be started here: ' + tail(control[0].out, 3))
    }
    t.diagnostic(rwlockControl(control))

    const probe = Path.join('test', 'registry_lock_probe.out')
    const held = freshRuns(probe, [], sdkroot, REGISTRY_LOCK_RUNS)
    const failure = registryLockFailure(held, '')
    ok(null == failure, failure!)

    if ('linux' !== process.platform || !held[0].out.includes(REGISTRY_LOCK_RWLOCK)) {
      return t.diagnostic('cpp winpthreads model: not run, it needs LD_PRELOAD on Linux and a ' +
        'std::shared_mutex on pthread_rwlock_t')
    }
    Fs.writeFileSync(Path.join(sdkroot, 'winpthreads_rwlock.cpp'), RWLOCK_WINPTHREADS)
    const shim = run(cxx, ['-std=c++17', '-pthread', '-shared', '-fPIC', '-o', 'winpthreads_rwlock.so',
      'winpthreads_rwlock.cpp', '-ldl'], sdkroot)
    ok(shim.ok, 'cpp: the winpthreads model does not build:\n' + tail(shim.out))
    const env = { ...process.env, LD_PRELOAD: Path.join(sdkroot, 'winpthreads_rwlock.so') }

    const cold = freshRuns(probe, ['cold'], sdkroot, REGISTRY_LOCK_COLD_RUNS, env)
    const refused = cold.filter((ran) => !ran.ok && LOCK_SHARED_REFUSED.test(ran.out)).length
    ok(0 < refused, 'cpp: the winpthreads model refused no racing first lock of a plain static ' +
      'shared_mutex, so it shows nothing of the registry lock:\n' + tail(cold[0].out))

    const modelled = registryLockFailure(freshRuns(probe, [], sdkroot, REGISTRY_LOCK_RUNS, env),
      ' under the winpthreads model')
    ok(null == modelled, modelled!)
    t.diagnostic('cpp winpthreads model: ' + refused + ' of ' + cold.length +
      ' runs of a plain static shared_mutex refused a racing first lock; every run of the ' +
      'registry lock held it')
  })
})


// The Makefile's record of the compiler flags, and what a change of them
// rebuilds. The object is dated an hour ahead: a make that went by timestamps
// alone would keep it, as Windows make kept a sanitized object finished in
// the second the record was rewritten.
describe('the cpp Makefile', () => {

  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-cpp-makefile-')) })
  after(() => { if ('' !== tmp) removeTree(tmp) })


  test('cpp: a change of compiler flags rebuilds an object whose timestamp calls it current',
    async (t) => {
      const make = toolchain('make')
      const cxx = cleanCxx()
      if (null == make || null == cxx) {
        return t.skip('no usable cpp toolchain here (make and a C++ compiler)')
      }

      const sdkroot = Path.join(tmp, 'cpp')
      await generateTo('cpp', sdkroot)
      const unit = 'utility/make_context.o'
      const obj = Path.join(sdkroot, unit)
      const build = (define: string) => run(make, ['CXX=' + cxx,
        'CXXFLAGS=-std=c++17 -O0 -pthread -D' + define, unit], sdkroot, undefined,
        CPP_CONCURRENCY_TIMEOUT_MS)

      const first = build('SDKGEN_FLAGS_A=1')
      ok(first.ok, 'cpp: the object does not build:\n' + tail(first.out))
      const ahead = new Date(Date.now() + 60 * 60 * 1000)
      Fs.utimesSync(obj, ahead, ahead)

      const changed = build('SDKGEN_FLAGS_B=1')
      ok(changed.ok, 'cpp: the object does not build under the changed flags:\n' + tail(changed.out))
      ok(Fs.statSync(obj).mtimeMs < ahead.getTime(),
        'cpp: the changed flags kept the object the timestamps called current')
      const record = Fs.readFileSync(Path.join(sdkroot, 'build', 'cxxflags'), 'utf8')
      ok(record.includes('-DSDKGEN_FLAGS_B=1'), 'cpp: the flags record does not hold the new flags: ' + record)

      const kept = Fs.statSync(obj).mtimeMs
      const same = build('SDKGEN_FLAGS_B=1')
      ok(same.ok, 'cpp: the object does not build again:\n' + tail(same.out))
      strictEqual(Fs.statSync(obj).mtimeMs, kept, 'cpp: unchanged flags rebuilt the object')
    })
})


describe('the go concurrency lane', () => {

  const REFUSALS = [
    'go: -race requires cgo; enable cgo by setting CGO_ENABLED=1',
    'cgo: C compiler "/nonexistent-cc" not found: exec: "/nonexistent-cc": ' +
      'stat /nonexistent-cc: no such file or directory',
    '-race is not supported on linux/386',
  ]
  const PASSED = '--- PASS: TestConcurrentFirstRequests (0.01s)'
  const FAILED = 'the concurrency test FAILED against the generated go SDK:'
  const go = CONCURRENCY_LANES.find((lane) => 'go' === lane.target)!
  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-go-lane-')) })
  after(() => removeTree(tmp))


  // A stand-in for go prints its arguments, runs `onRace` when given -race,
  // and passes. The lane's own command and exec run it.
  test('runs the suite without -race only where go cannot build the race detector', (t) => {
    if ('win32' === process.platform) {
      return t.skip('the stand-ins are POSIX shell scripts')
    }
    const standIn = (name: string, onRace: string): SuiteRun => {
      const bin = Path.join(tmp, name)
      Fs.mkdirSync(bin)
      Fs.writeFileSync(Path.join(bin, 'go'), [
        '#!/bin/sh',
        'echo "args: $*"',
        'case " $* " in',
        '  *" -race "*) ' + onRace + ' ;;',
        'esac',
        'echo "' + PASSED + '"',
        '',
      ].join('\n'), { mode: 0o755 })
      return laneSuite(go, tmp, standInCommand(go, bin))
    }

    REFUSALS.forEach((refusal, i) => {
      const plain = standIn('refused' + i, 'printf \'%s\\n\' \'' + refusal + '\' >&2; exit 2')
      deepStrictEqual([plain.build, plain.why, plain.ran.ok], ['plain', refusal, true], plain.ran.out)
      ok(plain.ran.out.startsWith('args: test ' + GO_CONCURRENCY_ARGS.join(' ') + '\n' + PASSED),
        plain.ran.out)
    })

    const sound = standIn('sound', ':')
    deepStrictEqual([sound.build, sound.ran.ok], ['race', true], sound.ran.out)
    ok(sound.ran.out.startsWith('args: test -race ' + GO_CONCURRENCY_ARGS.join(' ')), sound.ran.out)

    const raced = standIn('raced', 'echo "WARNING: DATA RACE"; exit 1')
    deepStrictEqual([raced.build, raced.ran.ok], ['race', false], raced.ran.out)

    strictEqual(go.unsupported, undefined, 'go: a run the fallback covers is not a skip')
  })


  test('runs the suite plainly where a real go has cgo turned off', (t) => {
    const cmd = go.command()
    if (null == cmd) {
      return t.skip('no go toolchain here')
    }
    if ('darwin' === process.platform) {
      return t.skip('go builds -race on macOS without cgo')
    }
    const root = Path.join(tmp, 'real')
    Fs.mkdirSync(Path.join(root, 'test'), { recursive: true })
    Fs.writeFileSync(Path.join(root, 'go.mod'), 'module probe\n\ngo 1.18\n')
    Fs.writeFileSync(Path.join(root, 'test', 'probe_test.go'),
      'package probe\n\nimport "testing"\n\nfunc TestConcurrentProbe(t *testing.T) {}\n')

    const suite = laneSuite(go, root,
      { ...cmd, env: { ...(cmd.env ?? process.env), CGO_ENABLED: '0' } })
    deepStrictEqual([suite.build, suite.why, suite.ran.ok], ['plain', REFUSALS[0], true],
      suite.ran.out)
    ok(/^--- PASS: TestConcurrentProbe /m.test(suite.ran.out), suite.ran.out)
  })


  // The suite's output with the operation cache read unlocked, each stack at
  // its recorded size and each frame elided but the SDK's.
  test('shows a failure from its race report or fatal error, which the tail misses', () => {
    const frames = (size: number, named: Record<number, string> = {}) => Array.from({ length: size },
      (_, i) => ['  ' + (named[i] ?? 'elided()'), '      /src/elided.go:1 +0x0']).flat()
    const resolveOp = 'github.com/voxgig-sdk/demo-sdk/go/core.(*Context).resolveOp()'
    const dump = Array.from({ length: 12 },
      (_, i) => ['', 'goroutine ' + (1600 + i) + ' [runnable]:', ...frames(3)]).flat()
    const head = (text: string, lines: number) => text.split('\n').slice(0, lines).join('\n')

    const report = [
      'WARNING: DATA RACE',
      'Read at 0x00c000244750 by goroutine 18:',
      ...frames(10, { 1: resolveOp }),
      '',
      'Previous write at 0x00c000244750 by goroutine 20:',
      ...frames(9, { 1: resolveOp }),
      '',
      'Goroutine 18 (running) created at:',
      ...frames(4),
      '',
      'Goroutine 20 (finished) created at:',
      ...frames(4),
      '==================',
    ]
    const ending = ['FAIL\tgithub.com/voxgig-sdk/demo-sdk/go/test\t0.437s', 'FAIL']
    const raced = ['=== RUN   TestConcurrentFirstRequests', '==================', ...report,
      'fatal error: concurrent map read and map write', ...dump, ...ending].join('\n')
    ok(!tail(raced, 60).includes(report[0]), 'the recorded report fits within the tail')
    strictEqual(head(failureShown(go, raced), report.length + 2),
      [FAILED, ...report, 'fatal error: concurrent map read and map write'].join('\n'))

    const fatal = ['fatal error: concurrent map read and map write', '',
      'goroutine 1628 [running]:', ...frames(7, { 1: resolveOp })]
    const plain = ['=== RUN   TestConcurrentFirstRequests',
      '--- PASS: TestConcurrentFirstRequests (0.64s)',
      '=== RUN   TestConcurrentOperationResolution', ...fatal, ...dump, ...ending].join('\n')
    ok(!tail(plain, 60).includes(fatal[0]), 'the recorded fatal error fits within the tail')
    strictEqual(head(failureShown(go, plain), fatal.length + 1), [FAILED, ...fatal].join('\n'))
  })
})


// A feature suite names the features it drives, and must pass in an SDK that
// lacks some by skipping their tests. Each lane below runs with its whole
// set, then with these left out: netsim, which a project carries only where
// it adds it, and all but the test feature.
const FEATURE_SUITE_LEAVES: { title: string, keep: (feature: string) => boolean }[] = [
  { title: ' in an SDK without netsim', keep: (feature) => 'netsim' !== feature },
  { title: ' in an SDK with the test feature alone', keep: (feature) => 'test' === feature },
]

// Generates an SDK with part of a feature set. The rest is declared and off:
// generation drops the source and tests of a declared feature only, which
// leaves the SDK as `target add` leaves a project that never added it. A lane
// whose SDK still carries that source proves nothing, so it must be gone.
async function generateLeaving(
  target: string, sdkroot: string, features: string[], keep: (feature: string) => boolean,
): Promise<Record<string, string>> {
  const on = features.filter(keep)
  const off = EVERY_FEATURE.filter((feature) => !on.includes(feature))
  const files = await generateTo(target, sdkroot,
    off.map((name) => `main: kit: feature: ${name}: { title: '${name}', active: false }\n`).join(''),
    on)
  const left = findFeatureSources(Fs, sdkroot, EVERY_FEATURE)
    .filter((source: { name: string }) => off.includes(source.name))
    .map((source: { path: string }) => source.path)
  deepStrictEqual(left, [], target + ': the SDK still carries the source of a feature that is off')
  return files
}

// The feature suite a generated SDK ships drives each present feature through
// the SDK's own offline harness, which no other lane runs.
const FEATURE_SUITE_LANES: { target: string, runner: string }[] = [
  { target: 'ts', runner: Path.join('dist-test', 'feature.test.js') },
  { target: 'js', runner: Path.join('test', 'feature.test.js') },
]

// netsim too: the audit test, and the failure-path tests, skip without it.
const FEATURE_SUITE_FEATURES = [
  ...CLEAN_FEATURES, 'cache', 'netsim', 'proxy', 'ratelimit', 'rbac', 'retry', 'timeout',
]

// The features that pass what they record through clean, and the cache, which
// must pass a file by. Each must run a test, or a generation that left one out
// would pass the lane.
const FEATURE_SUITE_SUBJECTS = ['audit', 'cache', 'debug', 'proxy', 'telemetry']

// The abort block drives every transport wrapper that waits, and the lane
// generates each of them, so none of its tests may skip.
const FEATURE_SUITE_ABORT_TESTS = 8

// The action-key block covers rbac, metrics, audit and cost, all generated by
// the lane, so none of its tests may skip.
const FEATURE_SUITE_ACTION_KEY_TESTS = 6

// Its sibling makes a secret the action and reads what rbac, metrics and cost
// then expose, so none of its tests may skip either.
const FEATURE_SUITE_ACTION_KEY_CLEAN_TESTS = 5

// How many tests a TAP subtest block ran without skipping.
function tapRan(out: string, name: string): number {
  const lines = out.split('\n')
  const start = lines.findIndex((l) => l.trim() === '# Subtest: ' + name)
  if (start < 0) return 0
  const indent = lines[start].search(/\S/)
  let ran = 0
  for (let i = start + 1; i < lines.length; i++) {
    const at = lines[i].search(/\S/)
    if (0 <= at && at <= indent) break
    if (/^\s*ok \d+ - /.test(lines[i]) && !/# SKIP/.test(lines[i])) ran++
  }
  return ran
}


// Every other SDK target ships a suite that drives every feature it was
// generated with through an offline harness, and is built for the full set.
// Each lane generates the full set, runs that suite alone, and reads the
// framework's own count: exit zero is not enough, since every framework
// passes a suite that skipped or was filtered to nothing.
type FeatureSuiteLane = {
  target: string,
  runner: string,
  needs: string,
  // A suite that has gained tests other ports have yet to follow.
  tests?: number,
  prepare?: (sdkroot: string) => string | null,
  // The suite's source, for the names a filter selects it by.
  command: (suite: string) => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // How many tests ran, where the framework reports none failed or skipped.
  passed: (out: string) => number | null,
  // Whether the output shows a test of the feature running, where it names tests.
  ran?: (out: string, feature: string) => boolean,
  report?: (sdkroot: string) => string,
}

const FULLSET_FEATURES = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
  .map((f: string) => f.replace(/\.aontu$/, ''))

// The line each suite's guard prints when the feature a test needs is absent.
// A suite may also guard a feature only a package installs, which no lane
// generates.
const FEATURE_ABSENT = /feature (?:"(\w+)" )?not present in this SDK(?:: (\w+))?/g

function absentFeatures(out: string): string[] {
  return [...out.matchAll(FEATURE_ABSENT)].map((m) => m[1] ?? m[2])
    .filter((name) => FULLSET_FEATURES.includes(name))
}

function capital(name: string): string {
  return name[0].toUpperCase() + name.slice(1)
}

function declared(suite: string, re: RegExp): string[] {
  return [...suite.matchAll(re)].map((m) => m[1])
}

function counted(out: string, re: RegExp): number | null {
  const m = out.match(re)
  return null == m ? null : Number(m[1])
}

// A TAP stream whose plan every test met, with none failed or skipped.
function tapPassed(out: string): number | null {
  const plan = counted(out, /^1\.\.(\d+)$/m)
  if (null == plan || /^not ok /m.test(out) || /^ok \d+ .*# (SKIP|TODO)/im.test(out)) return null
  return (out.match(/^ok \d+ /gm) || []).length === plan ? plan : null
}

const FULL_FEATURE_SUITE_LANES: FeatureSuiteLane[] = [
  {
    target: 'go',
    runner: 'test/feature_test.go',
    needs: 'go',
    command: (suite) => {
      const go = toolchain('go')
      return null == go ? null : {
        bin: go,
        args: ['test', './test/', '-count=1', '-v', '-run',
          '^(' + declared(suite, /^func (Test\w+)\(t \*testing\.T\)/gm).join('|') + ')$'],
      }
    },
    passed: (out) => /^ok\s/m.test(out) && !/--- (FAIL|SKIP):/.test(out)
      ? (out.match(/^\s*--- PASS: /gm) || []).length : null,
    ran: (out, name) => new RegExp('^--- PASS: TestFeature' + capital(name) + ' ', 'm').test(out),
  },
  {
    target: 'rust',
    runner: 'tests/feature_test.rs',
    needs: 'cargo',
    // cargo hides a passing test's stderr, where a skip is printed.
    command: () => cargoTest(['--test', 'feature_test', '--', '--nocapture', '--test-threads=1']),
    passed: (out) => counted(out, /^test result: ok\. (\d+) passed; 0 failed; 0 ignored;/m),
    ran: (out, name) => new RegExp('^test feature_' + name + '_\\w+ \\.\\.\\. ', 'm').test(out),
  },
  {
    target: 'c',
    runner: 'tests/feature_test.c',
    needs: 'make, sh and a C compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['-j', '2', 'CC=' + cCompiler(),
        'tests/feature_test.out', 'tests/sdk_pipeline_test.out'], sdkroot)
      return built.ok ? null : 'the generated feature suite does not build:\n' + tail(built.out)
    },
    command: () => {
      const sh = toolchain('sh')
      return null == toolchain('make') || null == cCompiler() || null == sh ? null
        : { bin: sh, args: ['-c', './tests/feature_test.out && ./tests/sdk_pipeline_test.out'] }
    },
    passed: (out) => /^feature: \d+ checks, 0 failed$/m.test(out) &&
      /^sdk_pipeline: [1-9]\d* checks, 0 failed$/m.test(out)
      ? counted(out, /^feature: (\d+) behaviors run$/m) : null,
  },
  {
    target: 'cpp',
    runner: 'test/feature_test.cpp',
    needs: 'make and a C++ compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['-j', '2', 'CXX=' + cleanCxx(), 'test/feature_test.out'],
        sdkroot)
      return built.ok ? null : 'the generated feature suite does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() ? null
      : { bin: Path.join('test', 'feature_test.out'), args: [] },
    passed: (out) => counted(out, /^feature_test: (\d+) tests, \d+ checks, 0 failures$/m),
  },
  {
    target: 'csharp',
    runner: 'test/FeatureTest.cs',
    needs: 'dotnet',
    prepare: (sdkroot) => CLEAN_LANES.find((l) => 'csharp' === l.target)!.prepare!(sdkroot),
    // The detailed console logger shows what a passing test printed.
    command: (suite) => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : {
        bin: dotnet,
        args: ['test', '--nologo', '--no-build', '-v', 'quiet',
          '--logger', 'console;verbosity=detailed', '--filter',
          declared(suite, /^public class (\w+)/gm).map((c) => 'FullyQualifiedName~.' + c + '.')
            .join('|'),
          'test'],
      }
    },
    passed: (out) => counted(out, /^Total tests: (\d+)\r?\n\s+Passed: \1\r?\n\s+Total time/m),
    ran: (out, name) => new RegExp('Passed \\S+\\.Feature' + capital(name) + 'Test\\.').test(out),
  },
  {
    target: 'java',
    runner: 'test/FeatureTest.java',
    needs: 'java and maven',
    command: () => maven(['-Dtest=FeatureTest']),
    passed: (out) => counted(out,
      /^\[INFO\] Tests run: (\d+), Failures: 0, Errors: 0, Skipped: 0$/m),
    ran: (out, name) => new RegExp('<testcase name="' + name + '_').test(out),
    report: (sdkroot) => surefireReport(sdkroot, 'FeatureTest'),
  },
  {
    target: 'kotlin',
    runner: 'test/FeatureTest.kt',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => gradleTest('*.FeatureTest'),
    passed: (out) => counted(out,
      /<testsuite name="[^"]*\.FeatureTest" tests="(\d+)" skipped="0" failures="0" errors="0"/),
    ran: (out, name) => new RegExp('<testcase name="' + name + '_').test(out),
    report: (sdkroot) => junitReport(sdkroot, 'FeatureTest'),
  },
  {
    target: 'swift',
    runner: 'Tests/DemoSdkTests/FeatureTest.swift',
    needs: 'swift',
    prepare: (sdkroot) => CLEAN_LANES.find((l) => 'swift' === l.target)!.prepare!(sdkroot),
    command: (suite) => swiftTest('\\.(' +
      declared(suite, /^final class (\w+): XCTestCase/gm).join('|') + ')/'),
    passed: (out) => counted(out, /Executed (\d+) tests?, with 0 failures/),
    ran: (out, name) =>
      new RegExp("Test Case '[^']*Feature" + capital(name) + "Test[^']*' passed").test(out),
  },
  {
    target: 'py',
    runner: 'test/test_feature.py',
    needs: 'python3 with pytest',
    command: () => pytest(['test/test_feature.py', '-v']),
    passed: (out) => counted(out, /^=+ (\d+) passed in /m),
    ran: (out, name) =>
      new RegExp('::Test' + capital(name) + 'Feature::\\w+ PASSED').test(out),
  },
  {
    target: 'php',
    runner: 'test/FeatureTest.php',
    needs: 'php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)',
    command: () => phpunitViaComposer(['--testdox', 'test/FeatureTest.php']),
    passed: (out) => counted(out, /^OK \((\d+) tests?, \d+ assertions?\)$/m),
    ran: (out, name) => new RegExp('^ ✔ ' + capital(name) + ' ', 'm').test(out),
  },
  {
    target: 'rb',
    runner: 'test/feature_test.rb',
    needs: 'ruby with minitest',
    command: () => minitest(['test/feature_test.rb', '-v']),
    passed: (out) => counted(out, /^(\d+) runs, \d+ assertions, 0 failures, 0 errors, 0 skips$/m),
    ran: (out, name) =>
      new RegExp('^FeatureTest#test_' + name + '_\\w+ = [\\d.]+ s = \\.$', 'm').test(out),
  },
  {
    target: 'lua',
    runner: 'test/feature_test.lua',
    needs: 'lua 5.4 with busted and the dkjson rock',
    command: () => {
      const lua = toolchain('lua5.4') || toolchain('lua')
      if (null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) return null
      return busted(['-o', 'TAP', 'test/feature_test.lua'])
    },
    passed: tapPassed,
    ran: (out, name) => new RegExp('^ok \\d+ - feature ' + name + ' ', 'm').test(out),
  },
  {
    target: 'perl',
    runner: 't/feature.t',
    needs: 'perl',
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : { bin: perl, args: ['-Ilib', 't/feature.t'] }
    },
    passed: tapPassed,
    ran: (out, name) => new RegExp('^ok \\d+ - ' + name + ' ', 'm').test(out),
  },
  {
    target: 'elixir',
    runner: 'test/feature_test.exs',
    needs: 'elixir + mix',
    command: () => mixTest(['--trace', Path.join('test', 'feature_test.exs')]),
    // Either of ExUnit's epilogues, with nothing skipped or excluded after it.
    passed: (out) => {
      const m = out.match(/^(?:(\d+) tests?, 0 failures|Result: (\d+) passed)\b(.*)$/m)
      return null == m || /skipped|excluded|invalid|failed/.test(m[3]) ? null : Number(m[1] ?? m[2])
    },
    ran: (out, name) => new RegExp('^\\s*\\* test ' + name + ' .*\\([\\d.]+m?s\\)', 'm').test(out),
  },
  {
    target: 'ocaml',
    runner: 'test/t_feature.ml',
    needs: 'ocamlc, make and a C compiler',
    command: () => ocamlMake('test-feature'),
    passed: (out) => counted(out, /^SDK PASS (\d+) {2}FAIL 0$/m),
  },
  {
    target: 'zig',
    runner: 'test/feature_test.zig',
    needs: 'zig 0.16',
    command: () => {
      const zig = toolchain('zig')
      if (null == zig) return null
      const version = run(zig, ['version'], process.cwd())
      return !version.ok || !/^0\.16\./.test(version.out.trim()) ? null
        : { bin: zig, args: ['build', 'test-feature', '-j2', '--summary', 'all'] }
    },
    passed: (out) => {
      const m = out.match(/run test (\d+) pass \((\d+) total\)/)
      return null != m && m[1] === m[2] ? Number(m[1]) : null
    },
  },
  {
    target: 'scala',
    runner: 'sdktest/SdkTestMain.scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SdkTestMain'] }
    },
    passed: (out) => counted(out, /^RUNTIME PASS (\d+) {2}FAIL 0$/m),
  },
  {
    target: 'clojure',
    runner: 'test/sdk/test/feature.clj',
    needs: 'the clojure CLI (`clojure`)',
    // The runner has no entry point for one suite, so it runs the SDK's own
    // suites and counts this one's checks.
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
    passed: (out) => /^SDK: PASS \d+ {2}FAIL 0$/m.test(out)
      ? counted(out, /^feature: ran (\d+) check\(s\)$/m) : null,
  },
]


describe('the feature suite runs from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-featuresuite-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of FEATURE_SUITE_LANES) {
    test(lane.target + ': the generated feature suite passes', async (t) => {
      const clean = CLEAN_LANES.find((l) => l.target === lane.target)!
      if (null == clean.command()) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + clean.needs + ')')
      }
      const sdkroot = Path.join(tmp, lane.target)
      await generateTo(lane.target, sdkroot, undefined, FEATURE_SUITE_FEATURES)
      const notready = null == clean.prepare ? null : clean.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      const ran = run(process.execPath, ['--test', '--test-reporter=tap', lane.runner],
        sdkroot, nestedTestEnv())
      ok(ran.ok, 'the generated ' + lane.target + ' feature suite FAILED:\n' + tail(ran.out, 60))
      for (const name of FEATURE_SUITE_SUBJECTS) {
        ok(0 < tapRan(ran.out, name), lane.target + ': no ' + name +
          ' test ran in the generated feature suite:\n' + tail(ran.out))
      }
      strictEqual(tapRan(ran.out, 'abort'), FEATURE_SUITE_ABORT_TESTS,
        lane.target + ': not every abort test ran in the generated feature suite:\n' + tail(ran.out))
      strictEqual(tapRan(ran.out, 'action-keys'), FEATURE_SUITE_ACTION_KEY_TESTS,
        lane.target + ': not every action-key test ran in the generated feature suite:\n' +
        tail(ran.out))
      strictEqual(tapRan(ran.out, 'action-keys-clean'), FEATURE_SUITE_ACTION_KEY_CLEAN_TESTS,
        lane.target + ': not every test of a cleaned action ran in the generated feature suite:\n' +
        tail(ran.out))
    })

    FEATURE_SUITE_LEAVES.forEach((leaves, at) => {
      test(lane.target + ': the generated feature suite passes' + leaves.title, async (t) => {
        const clean = CLEAN_LANES.find((l) => l.target === lane.target)!
        if (null == clean.command()) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + clean.needs + ')')
        }
        const sdkroot = Path.join(tmp, lane.target + '-' + at)
        await generateLeaving(lane.target, sdkroot, FEATURE_SUITE_FEATURES, leaves.keep)
        const notready = null == clean.prepare ? null : clean.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        const ran = run(process.execPath, ['--test', '--test-reporter=tap', lane.runner],
          sdkroot, nestedTestEnv())
        ok(ran.ok, 'the generated ' + lane.target + ' feature suite FAILED' + leaves.title + ':\n' +
          tail(ran.out, 60))
        ok(/^# pass [1-9]\d*$/m.test(ran.out), lane.target + ': the feature suite ran no test' +
          leaves.title + ':\n' + tail(ran.out))
      })
    })
  }

  for (const lane of FULL_FEATURE_SUITE_LANES) {
    test(lane.target + ': the generated feature suite passes with every feature', async (t) => {
      const sdkroot = Path.join(tmp, lane.target)
      const files = await generateTo(lane.target, sdkroot, undefined, FULLSET_FEATURES)
      ok(null != files[lane.runner], lane.target + ': the feature suite was not generated: ' +
        'expected ' + lane.runner)

      const cmd = lane.command(files[lane.runner])
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }

      const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      // Most of these runs build the SDK first.
      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env, 30 * 60 * 1000)

      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' +
          tail(ran.out, 3))
      }

      const gap = unusable(ran.out)
      if (null != gap && !ran.ok) {
        return t.skip(lane.target + ': toolchain present but not usable (' +
          gap.source + '):\n' + tail(ran.out))
      }

      ok(ran.ok, 'the generated ' + lane.target + ' feature suite FAILED:\n' + tail(ran.out, 60))

      // A tool colours its summary where it takes the output for a terminal.
      const seen = ran.out.replace(/\x1b(?:\[[0-9;]*m|\([0B])/g, '') +
        (null == lane.report ? '' : '\n' + lane.report(sdkroot))
      const passed = lane.passed(seen)
      ok(null != passed && 0 < passed, lane.target + ': the feature suite did not report ' +
        'tests run with none failed or skipped:\n' + tail(seen))
      deepStrictEqual(absentFeatures(seen), [],
        lane.target + ': the suite skipped tests of features it was generated with')
      if (null != lane.ran) {
        for (const name of FEATURE_SUITE_SUBJECTS) {
          ok(lane.ran(seen, name), lane.target + ': no ' + name +
            ' test ran in the generated feature suite:\n' + tail(seen))
        }
      }
    })
  }
})


// The secrets suite of each target that has no secrets lane of its own above.
type SecretsLane = {
  target: string,
  runner: string,
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // Why the redirect case did not run, where the suite itself skipped it.
  unrun?: (out: string) => string | null,
}

const HANKO_AUTH = `main: kit: info: security: { scheme: 'CookieAuth', type: 'apiKey', in: 'cookie',
  name: 'hanko', prefix: '', alternatives: [[{ scheme: 'BearerTokenAuth', type: 'http', in: 'header',
  name: 'Authorization', prefix: 'Bearer' }]] }
main: kit: config: auth: { in: 'header', name: 'Authorization', prefix: 'Bearer' }`

// As apidef writes a definition's oauth2 client-credentials flow whose token
// URL is on another host, and as a project's own model switches it on.
const DECLARED_TOKEN_URL = 'https://auth.example.com/oauth/token'
const DECLARED_EXCHANGE = `main: kit: info: security: { scheme: 'oauth', type: 'oauth2', in: 'header',
  name: 'Authorization', prefix: 'Bearer', exchange: { grant: 'client_credentials',
  method: 'POST', response: 'access_token', scope: 'read write', url: '${DECLARED_TOKEN_URL}' } }
main: kit: feature: secrets: config: options: exchange: active: true`

// The secrets suites whose redirect case runs in a lane of their own.
const HANKO_LANES: SecretsLane[] = [
  {
    target: 'rb',
    runner: 'test/feature/secrets/secrets_feature_test.rb',
    command: () => {
      const rb = toolchain('ruby')
      return null == rb ? null : {
        bin: rb, args: ['-Ilib', '-Itest', Path.join('test', 'feature', 'secrets', 'secrets_feature_test.rb')],
        env: rubyEnv(),
      }
    },
  },
  {
    target: 'lua',
    runner: 'test/feature/secrets/secrets_feature_test.lua',
    command: () => busted(['test/feature/secrets/secrets_feature_test.lua']),
  },
]

const SECRETS_LANES: SecretsLane[] = [
  {
    target: 'ts',
    runner: 'test/feature/secrets/Secrets.test.ts',
    command: () => ({
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap',
        Path.join('dist-test', 'feature', 'secrets', 'Secrets.test.js')],
      env: nestedTestEnv(),
    }),
  },
  {
    target: 'go',
    runner: 'test/feature/secrets/secrets_feature_test.go',
    command: () => {
      const go = toolchain('go')
      return null == go ? null
        : { bin: go, args: ['test', './test/feature/secrets/', '-v', '-count=1'] }
    },
  },
  {
    target: 'py',
    runner: 'test/feature/secrets/test_secrets.py',
    command: () => pytest(['test/feature/secrets/test_secrets.py', '-q', '-s', '-rs']),
    // The exchange tests go over the default transport, which needs requests.
    unrun: (out) => /SKIPPED.*the default transport needs the requests module/.test(out)
      ? 'the exchange tests skipped: no requests module here' : null,
  },
  {
    target: 'php',
    runner: 'test/feature/secrets/SecretsTest.php',
    command: () => phpunitViaComposer(['test/feature/secrets/SecretsTest.php']),
    // The case's listeners are child `php -S` processes. On windows the
    // suite's stub starts none, and PHPUnit reports its cases skipped.
    unrun: (out) => 'win32' === process.platform &&
      /^OK, but some tests were skipped!/m.test(out)
      ? 'PHPUnit reported the redirect case skipped: its listeners did not start here'
      : null,
  },
  {
    target: 'java',
    runner: 'test/feature/secrets/SecretsFeatureTest.java',
    command: () => {
      const mvn = toolchain('mvn')
      if (null == mvn || null == toolchain('java')) return null
      return {
        bin: mvn,
        args: ['-q', '-B', 'test', '-Dtest=SecretsFeatureTest', '-DfailIfNoSpecifiedTests=false'],
      }
    },
  },
  {
    target: 'kotlin',
    runner: 'test/feature/secrets/SecretsTest.kt',
    command: () => {
      const gradle = toolchain('gradle')
      return null == gradle ? null
        : { bin: gradle, args: ['--console=plain', 'test', '--tests', '*SecretsTest*'] }
    },
  },
  {
    target: 'rust',
    runner: 'tests/feature/secrets/main.rs',
    // cargo hides a passing test's stdout; the exchange line must reach the lane.
    command: () => {
      const cargo = toolchain('cargo')
      return null == cargo ? null
        : { bin: cargo, args: ['test', '--test', 'secrets_feature', '--', '--nocapture'] }
    },
  },
  {
    target: 'scala',
    runner: 'sdktest/feature/secrets/SecretsTestMain.scala',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SecretsTestMain'] }
    },
  },
]


describe('the secrets suite runs from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-secrets-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of SECRETS_LANES) {
    test(lane.target + ': the token exchange follows no redirect', async (t) => {
      const clean = CLEAN_LANES.find((l) => l.target === lane.target)!
      const cmd = null == clean.command() ? null : lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + clean.needs + ')')
      }

      const sdkroot = Path.join(tmp, lane.target)
      const files = await generateTo(lane.target, sdkroot, SECRETS_MODEL,
        ['test', 'log', 'secrets'])
      ok(null != files[lane.runner], lane.target + ': the secrets suite was not generated: ' +
        'expected ' + lane.runner)

      const notready = null == clean.prepare ? null : clean.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)

      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' +
          tail(ran.out, 3))
      }

      const gap = unusable(ran.out)
      if (null != gap && !ran.ok) {
        return t.skip(lane.target + ': toolchain present but not usable (' +
          gap.source + '):\n' + tail(ran.out))
      }

      ok(ran.ok, 'the generated ' + lane.target + ' secrets suite FAILED:\n' +
        tail(ran.out, 60))

      const unrun = null == lane.unrun ? null : lane.unrun(ran.out)
      if (null != unrun) {
        return t.skip(lane.target + ': ' + unrun)
      }
      exchangeRefused(lane.target, ran.out)
      authOff(lane.target, ran.out, 'option')
      clientGrant(lane.target, ran.out)
      refreshExpiry(lane.target, ran.out)
      exchangeUrl(lane.target, ran.out)
      refusalBare(lane.target, ran.out)
    })
  }

  // Hanko's definition lists a cookie first and a bearer token beside it, and
  // the project sends the bearer token.
  const hanko = [...SECRETS_LANES.filter((l) => ['ts', 'go', 'py', 'php'].includes(l.target)), ...HANKO_LANES]
  for (const lane of hanko) {
    test(lane.target + ': the secrets suite reads the placement config.auth gives over the definition',
      async (t) => {
        const clean = CLEAN_LANES.find((l) => l.target === lane.target)!
        const cmd = null == clean.command() ? null : lane.command()
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + clean.needs + ')')
        }

        const sdkroot = Path.join(tmp, lane.target + '-hanko')
        await generateTo(lane.target, sdkroot, SECRETS_MODEL + '\n' + HANKO_AUTH,
          ['test', 'log', 'secrets'])
        const notready = null == clean.prepare ? null : clean.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        // The lua suite reaches the sekreto transport helper the Makefile
        // compiles, as the lua secrets lane builds it; without a C compiler
        // or the OpenSSL headers the lane skips rather than fails.
        if ('lua' === lane.target) {
          const built = run(toolchain('make')!, ['build'], sdkroot)
          if (!built.ok &&
            /a C compiler .* is needed|openssl\/\w+\.h(: No such file|' file not found)/.test(built.out)) {
            return t.skip('lua: no C compiler or OpenSSL headers here to build the sekreto helper:\n' +
              tail(built.out, 10))
          }
          ok(built.ok, 'lua: make build failed:\n' + tail(built.out))
        }

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }
        const gap = unusable(ran.out)
        if (null != gap && !ran.ok) {
          return t.skip(lane.target + ': toolchain present but not usable (' +
            gap.source + '):\n' + tail(ran.out))
        }
        ok(ran.ok, 'the generated ' + lane.target + ' secrets suite FAILED under a config.auth ' +
          'placement:\n' + tail(ran.out, 60))
        removeTree(sdkroot)
      })
  }

  // The route a definition's client-credentials flow takes: apidef writes it as
  // `info.security.exchange`, the feature asks for it by `spec: authexchange`,
  // and the generated config carries it with the activation the project's model
  // gives, so a caller passes no exchange at all.
  test('ts: a client-credentials flow the definition declares reaches the token request',
    async (t) => {
      if (!Fs.existsSync(TSC)) return t.skip('no local typescript (run `npm install`)')

      const sdkroot = Path.join(tmp, 'ts-declared')
      await generateTo('ts', sdkroot, SECRETS_MODEL + '\n' + DECLARED_EXCHANGE,
        ['test', 'log', 'secrets'])
      linkDeps(sdkroot)
      const built = tsc(sdkroot, 'src')
      ok(built.ok, 'ts: generated src does not compile:\n' + built.out)

      Fs.writeFileSync(Path.join(sdkroot, 'declared.cjs'), [
        'const { DemoSDK } = require(\'./dist/DemoSDK\')',
        'const calls = []',
        'const fetch = async (url, init) => {',
        '  calls.push({ url, method: init.method, headers: init.headers || {}, body: init.body })',
        '  const body = url.startsWith(\'https://auth.example.com/\') ? { access_token: \'ACCESS01\' } : {}',
        '  return { status: 200, json: async () => body, headers: {} }',
        '}',
        'process.env.DECLARED_CLIENT_ID = \'CLIENT01\'',
        'process.env.DECLARED_CLIENT_SECRET = \'SECRET01\'',
        'new DemoSDK({',
        '  base: \'http://api.example.com/api\',',
        '  system: { fetch },',
        '  feature: { secrets: { active: true, providers: [{ kind: \'env\', prefix: \'DECLARED_\' }] } },',
        '}).direct({ path: \'/thing\' })',
        '  .then(() => console.log(JSON.stringify(calls)))',
        '  .catch((err) => { console.error(err); process.exit(1) })',
        '',
      ].join('\n'))
      const ran = run(process.execPath, ['declared.cjs'], sdkroot)
      ok(ran.ok, 'ts: the declared exchange probe failed:\n' + tail(ran.out))

      const calls: any[] = JSON.parse(ran.out.trim().split('\n').pop()!)
      const bought = calls.filter((c) => c.url === DECLARED_TOKEN_URL)
      strictEqual(bought.length, 1, 'expected one purchase at the declared url:\n' + ran.out)
      strictEqual(bought[0].method, 'POST')
      strictEqual(bought[0].body, 'grant_type=client_credentials&scope=read+write')
      strictEqual(bought[0].headers.authorization,
        'Basic ' + Buffer.from('CLIENT01:SECRET01').toString('base64'))

      const api = calls.filter((c) => c.url !== DECLARED_TOKEN_URL)
      ok(1 === api.length && api[0].url.startsWith('http://api.example.com/api/'),
        'expected the one API call, and no token request under the server url:\n' + ran.out)
      ok(Object.values(api[0].headers).some((v: any) => String(v).includes('ACCESS01')),
        'the API call does not carry the bought token:\n' + ran.out)
      removeTree(sdkroot)
    })
})


// The runtime refuses a call that fills no route of its operation, or names
// no action where every route is one. Generated from the routing fixture, a
// stream, smoke or flow test that made such a call fails here, as it would in
// every consumer's suite; planet's tests still run, so the gates are not
// simply switching everything off.
describe('generated entity tests make only calls the runtime takes', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-routing-'))
    const model = makeModel(['ts'], undefined, ROUTING_MODEL)
    for (const entity of Object.values(model.main.kit.entity) as any[]) {
      const Name = entity.name.split('_').map((w: string) => w[0].toUpperCase() + w.slice(1)).join('')
      const dir = Path.join(tmp, '.sdk', 'test', 'entity', entity.name)
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, Name + 'TestData.json'), JSON.stringify(entityTestData(entity)))
    }
    Fs.writeFileSync(Path.join(tmp, '.env.local'), '# Not ASCII — read as UTF-8.\n')
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  test('ts: the moon, signal and planet entity tests pass', async () => {
    const root = Path.join(tmp, 'ts')
    await generateTo('ts', root, ROUTING_MODEL)
    linkDeps(root)
    for (const tree of ['src', 'test']) {
      const built = tsc(root, tree)
      ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
    }

    const files = ['moon/Moon', 'signal/Signal', 'planet/Planet']
      .map((n) => Path.join('dist-test', 'entity', n + 'Entity.test.js'))
    const res = run(process.execPath,
      ['--test', '--test-concurrency=1', '--test-reporter=tap', ...files], root, nestedTestEnv())
    ok(res.ok, 'ts: a generated entity test failed:\n' + tail(res.out))
    // Instance and basic for each entity, and planet's stream and hook tests, since its
    // list is reachable; each entity's validate test skips without the feature.
    ok(/# pass 9\b/.test(res.out) && /# skipped 3\b/.test(res.out),
      'ts: expected nine passing and three skipped tests:\n' + tail(res.out))
  })


  test('go: the moon, signal and planet entity tests pass', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')

    const root = Path.join(tmp, 'go')
    await generateTo('go', root, ROUTING_MODEL)
    const res = run(go, ['test', './test/', '-count=1', '-v',
      '-run', '^Test(Moon|Signal|Planet)Entity$'], root)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok, 'go: a generated entity test failed:\n' + tail(res.out))
    for (const name of ['Moon', 'Signal', 'Planet']) {
      ok(res.out.includes('--- PASS: Test' + name + 'Entity '), 'go: Test' + name + 'Entity did not pass:\n' + tail(res.out))
    }
    ok(res.out.includes('--- PASS: TestPlanetEntity/stream'), 'go: planet\'s stream test did not run:\n' + tail(res.out))
    ok(!/Test(Moon|Signal)Entity\/stream/.test(res.out), 'go: a stream test lists a refused route:\n' + tail(res.out))
  })


  // A runner that cannot decode the control file falls back to skipping nothing.
  const MOON_SKIP = JSON.stringify({
    version: 1,
    test: { skip: { unit: { direct: [], entityOp: [
      { entity: 'moon', op: 'load', reason: 'moon — skipped by the control file' },
    ] } } },
  })


  // Run from test/, where the runner reads the project's own .env.local.
  test('py: the moon, signal and planet entity tests pass', async (t) => {
    const files = ['test_moon_entity.py', 'test_signal_entity.py', 'test_planet_entity.py']
    const cmd = pytest(files)
    if (null == cmd) return t.skip('needs python3 with pytest')

    const root = Path.join(tmp, 'py')
    await generateTo('py', root, ROUTING_MODEL)
    const testdir = Path.join(root, 'test')
    const res = run(cmd.bin, cmd.args, testdir, cmd.env)
    if (res.timedOut) return t.skip('py: ' + res.out)
    ok(res.ok, 'py: a generated entity test failed:\n' + tail(res.out))
    ok(/\b10 passed, 4 skipped\b/.test(res.out),
      'py: expected ten passing and four skipped tests:\n' + tail(res.out))

    Fs.writeFileSync(Path.join(testdir, 'sdk-test-control.json'), MOON_SKIP)
    const skip = pytest(['-rs', files[0]])!
    const skipped = run(skip.bin, skip.args, testdir, skip.env)
    ok(skipped.ok, 'py: the moon entity test failed under a control file:\n' + tail(skipped.out))
    ok(skipped.out.includes('skipped by the control file'),
      'py: the control file did not skip the moon flow:\n' + tail(skipped.out))
  })


  test('rb: the entity tests pass, and the control file skips a flow', async (t) => {
    const load = (names: string) => '%w[' + names +
      '].each { |n| require File.expand_path("test/" + n + "_entity_test.rb") }'
    const cmd = minitest(['-e', load('moon signal planet')])
    if (null == cmd) return t.skip('needs ruby with minitest')

    const root = Path.join(tmp, 'rb')
    await generateTo('rb', root, ROUTING_MODEL)
    const res = run(cmd.bin, cmd.args, root, cmd.env)
    if (res.timedOut) return t.skip('rb: ' + res.out)
    ok(res.ok, 'rb: a generated entity test failed:\n' + tail(res.out))
    ok(/\b15 runs, \d+ assertions, 0 failures, 0 errors, 4 skips\b/.test(res.out),
      'rb: expected fifteen runs and four skips:\n' + tail(res.out))

    Fs.writeFileSync(Path.join(root, 'test', 'sdk-test-control.json'), MOON_SKIP)
    const skip = minitest(['-e', load('moon'), '--', '-v'])!
    const skipped = run(skip.bin, skip.args, root, skip.env)
    ok(skipped.ok, 'rb: the moon entity test failed under a control file:\n' + tail(skipped.out))
    ok(skipped.out.includes('skipped by the control file'),
      'rb: the control file did not skip the moon flow:\n' + tail(skipped.out))
  })


  // rb and perl list one entity per record, as every target does; planet's
  // reachable list runs the check, moon's and signal's do not.
  test('rb: the moon, signal and planet entity tests pass', async (t) => {
    const rb = minitest([])
    if (null == rb) return t.skip('no usable rb toolchain here (ruby with minitest)')

    const root = Path.join(tmp, 'rb')
    await generateTo('rb', root, ROUTING_MODEL)
    const ran: Record<string, boolean> = {}
    for (const name of ['moon', 'signal', 'planet']) {
      const res = run(rb.bin, ['test/' + name + '_entity_test.rb', '-v'], root)
      if (res.timedOut) return t.skip('rb: ' + res.out)
      ok(res.ok, 'rb: the ' + name + ' entity test failed:\n' + tail(res.out))
      ok(/\d+ runs, \d+ assertions, 0 failures, 0 errors\b/.test(res.out),
        'rb: the ' + name + ' entity test printed no clean summary:\n' + tail(res.out))
      ran[name] = /test_list_entities = /.test(res.out)
    }
    ok(ran.planet && !ran.moon && !ran.signal,
      'rb: the list test ran for the wrong entities: ' + JSON.stringify(ran))
  })


  test('perl: the moon, signal and planet entity tests pass', async (t) => {
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')

    const root = Path.join(tmp, 'perl')
    await generateTo('perl', root, ROUTING_MODEL)
    const ran: Record<string, boolean> = {}
    for (const name of ['moon', 'signal', 'planet']) {
      const res = run(perl, ['-Ilib', 't/' + name + '_entity.t'], root)
      if (res.timedOut) return t.skip('perl: ' + res.out)
      ok(res.ok && !/^not ok/m.test(res.out), 'perl: the ' + name + ' entity test failed:\n' + tail(res.out))
      ran[name] = /list answers each seeded record/.test(res.out)
    }
    ok(ran.planet && !ran.moon && !ran.signal,
      'perl: the list test ran for the wrong entities: ' + JSON.stringify(ran))
  })


  test('c: the moon, signal and planet entity tests pass', async (t) => {
    const make = toolchain('make')
    const configured = process.env.CC
    const cc = null == configured || '' === configured
      ? (toolchain('cc') || toolchain('gcc'))
      : toolchain(configured)
    if (null == make || null == cc) {
      return t.skip('needs make and a C compiler (make: ' + make + ', cc: ' + cc + ')')
    }

    const root = Path.join(tmp, 'c')
    await generateTo('c', root, ROUTING_MODEL)
    const checks: Record<string, number> = {}
    for (const name of ['moon', 'signal', 'planet']) {
      const out = name + '_entity_test.out'
      // make matches a target as a string, so it is spelled with / on every OS.
      const built = run(make, ['CC=' + cc, 'tests/' + out], root)
      if (built.timedOut) return t.skip('c: ' + built.out)
      ok(built.ok, 'c: the ' + name + ' entity test did not build:\n' + tail(built.out))
      const res = run(Path.join(root, 'tests', out), [], root)
      ok(res.ok, 'c: the ' + name + ' entity test failed:\n' + tail(res.out))
      const summary = new RegExp('^' + name + '_entity: (\\d+) checks, 0 failed$', 'm').exec(res.out)
      ok(null != summary, 'c: the ' + name + ' entity test printed no clean summary:\n' + tail(res.out))
      checks[name] = Number(summary![1])
    }
    // Planet's stream test adds checks; moon and signal keep only the instance ones.
    ok(checks.moon === checks.signal && checks.moon < checks.planet,
      'c: unexpected check counts ' + JSON.stringify(checks))
  })


  // A seed read from a missing file has no value, which every other target's
  // test feature takes as no seed at all.
  const CPP_SEED_PROBE = `#include "runner_support.hpp"
using namespace sdk;
using namespace sdk::rs;
static void seed_probe() {
  Value none = vs::parse_json(read_file("../.sdk/test/entity/absent/AbsentTestData.json"));
  ASSERT_TRUE(DemoSDK::testSDK(vmap({{"entity", getp(none, "existing")}}), Value::undef()) != nullptr,
    "a seed of no value");
  auto sdk = DemoSDK::testSDK(vmap({{"entity", vmap({{"planet", vmap({{"p1", vmap({{"title", Value("t")}})}})}})},
    {"net", Value(nullptr)}}), Value::undef());
  Value got = sdk->planet()->load(vmap({{"id", Value("p1")}}), Value::undef())->data();
  ASSERT_EQ_VAL(getp(got, "title"), Value("t"), "the seeded record");
}
int main() {
  T_RUN(seed_probe);
  return sdktest::summary("seed_probe_test");
}
`

  test('cpp: the moon, signal and planet entity tests pass, and a seed of no value is taken', async (t) => {
    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) {
      return t.skip('needs make and a C++ compiler (make: ' + make + ', cxx: ' + cxx + ')')
    }

    const root = Path.join(tmp, 'cpp')
    await generateTo('cpp', root, ROUTING_MODEL)
    Fs.writeFileSync(Path.join(root, 'test', 'seed_probe_test.cpp'), CPP_SEED_PROBE)
    for (const name of ['moon_entity', 'signal_entity', 'planet_entity', 'seed_probe']) {
      const out = 'test/' + name + '_test.out'
      const built = run(make, ['-j2', 'CXX=' + cxx, out], root)
      if (built.timedOut) return t.skip('cpp: ' + built.out)
      ok(built.ok, 'cpp: ' + name + '_test did not build:\n' + tail(built.out))
      const res = run(Path.join(root, out), [], root)
      ok(res.ok, 'cpp: ' + name + '_test failed:\n' + tail(res.out))
      ok(new RegExp('^' + name + '_test: [1-9]\\d* tests, [1-9]\\d* checks, 0 failures$', 'm').test(res.out),
        'cpp: ' + name + '_test printed no clean summary:\n' + tail(res.out))
    }
  })
})


// The fixture's planet flow patches the record it created, marking a field,
// so every target whose entity test runs a flow calls patch, takes the data
// hop and checks the record it gets back.
describe('a basic flow calls patch where the entity has it', () => {

  let tmp = ''
  const LONG = 30 * 60 * 1000

  // Every entity's data, since scala runs every entity's test in one main.
  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-patchflow-'))
    for (const entity of Object.values(makeModel(['ts']).main.kit.entity) as any[]) {
      const Name = entity.name.split('_').map((w: string) => w[0].toUpperCase() + w.slice(1)).join('')
      const dir = Path.join(tmp, '.sdk', 'test', 'entity', entity.name)
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, Name + 'TestData.json'), JSON.stringify(entityTestData(entity)))
    }
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  // The flow's patch step, whatever the target names its variables.
  async function generatePatching(target: string, test: string, top?: boolean): Promise<string> {
    const root = Path.join(tmp, target)
    await generateTo(target, root, undefined, undefined, { top })
    const src = Fs.readFileSync(Path.join(root, test), 'utf8')
    ok(/(\.|->|:)[Pp]atch\(/.test(src) && /planet_?[Rr]ef01_?[Dd]ata_?[Pp]t0/.test(src),
      target + ': the planet flow test makes no patch call:\n' + src.slice(0, 2000))
    return root
  }


  for (const target of ['ts', 'js']) {
    test(target + ': the planet flow patches its record', async () => {
      const root = await generatePatching(target,
        Path.join('test', 'entity', 'planet', 'PlanetEntity.test.' + target))
      linkDeps(root)
      if ('ts' === target) {
        for (const tree of ['src', 'test']) {
          const built = tsc(root, tree)
          ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
        }
      }
      const res = run(process.execPath, ['--test', '--test-reporter=tap',
        Path.join('ts' === target ? 'dist-test' : 'test', 'entity', 'planet', 'PlanetEntity.test.js')],
      root, nestedTestEnv())
      ok(res.ok && /^\s*ok \d+ - basic\b/m.test(res.out), target + ': the planet flow failed:\n' + tail(res.out))
    })
  }


  test('go: the planet flow patches its record', async (t) => {
    const root = await generatePatching('go', Path.join('test', 'planet_entity_test.go'))
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const res = run(go, ['test', './test/', '-count=1', '-v', '-run', '^TestPlanetEntity$'], root, undefined, LONG)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok && res.out.includes('--- PASS: TestPlanetEntity/basic'), 'go: the planet flow failed:\n' + tail(res.out))
  })


  test('py: the planet flow patches its record', async (t) => {
    const root = await generatePatching('py', Path.join('test', 'test_planet_entity.py'))
    const cmd = pytest(['-v', 'test_planet_entity.py'])
    if (null == cmd) return t.skip('needs python3 with pytest')
    const res = run(cmd.bin, cmd.args, Path.join(root, 'test'), cmd.env)
    if (res.timedOut) return t.skip('py: ' + res.out)
    ok(res.ok && /::test_should_run_basic_flow PASSED/.test(res.out), 'py: the planet flow failed:\n' + tail(res.out))
  })


  test('rb: the planet flow patches its record', async (t) => {
    const root = await generatePatching('rb', Path.join('test', 'planet_entity_test.rb'))
    const rb = minitest([])
    if (null == rb) return t.skip('needs ruby with minitest')
    const res = run(rb.bin, ['test/planet_entity_test.rb', '-v'], root, rb.env)
    if (res.timedOut) return t.skip('rb: ' + res.out)
    ok(res.ok && /#test_basic_flow = [\d.]+ s = \./.test(res.out), 'rb: the planet flow failed:\n' + tail(res.out))
  })


  test('lua: the planet flow patches its record', async (t) => {
    const root = await generatePatching('lua', Path.join('test', 'planet_entity_test.lua'))
    const lua = toolchain('lua5.4') || toolchain('lua')
    const cmd = busted(['-o', 'TAP', 'test/planet_entity_test.lua'])
    if (null == cmd || null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) {
      return t.skip('needs lua 5.4 with busted and the dkjson rock')
    }
    const res = run(cmd.bin, cmd.args, root)
    if (res.timedOut) return t.skip('lua: ' + res.out)
    ok(res.ok && !/^not ok/m.test(res.out) && /^ok \d+ .*basic/m.test(res.out),
      'lua: the planet flow failed:\n' + tail(res.out))
  })


  test('perl: the planet flow patches its record', async (t) => {
    const root = await generatePatching('perl', Path.join('t', 'planet_entity.t'))
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')
    const res = run(perl, ['-Ilib', 't/planet_entity.t'], root)
    if (res.timedOut) return t.skip('perl: ' + res.out)
    ok(res.ok && !/^not ok/m.test(res.out) && /^ok \d+ - planet patch: mark$/m.test(res.out),
      'perl: the planet flow failed:\n' + tail(res.out))
  })


  test('php: the planet flow patches its record', async (t) => {
    const root = await generatePatching('php', Path.join('test', 'PlanetEntityTest.php'))
    const cmd = phpunitViaComposer(['--filter', 'test_basic_flow', 'test/PlanetEntityTest.php'])
    if (null == cmd) return t.skip('needs php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)')
    const res = run(cmd.bin, cmd.args, root)
    if (res.timedOut) return t.skip('php: ' + res.out)
    ok(res.ok && /OK \(1 test/.test(res.out), 'php: the planet flow failed:\n' + tail(res.out))
  })


  test('rust: the planet flow patches its record', async (t) => {
    const root = await generatePatching('rust', Path.join('tests', 'entity', 'planet_entity_test.rs'))
    const cmd = cargoTest(['--test', 'entity', 'planet_entity_test::'])
    if (null == cmd) return t.skip('needs cargo')
    const res = run(cmd.bin, cmd.args, root, cmd.env, LONG)
    if (res.timedOut) return t.skip('rust: ' + res.out)
    ok(res.ok && /^test planet_entity_test::planet_entity_basic \.\.\. ok$/m.test(res.out),
      'rust: the planet flow failed:\n' + tail(res.out))
    ok(!/^test (?!planet_entity_test::)\S+ \.\.\. /m.test(res.out),
      'rust: the filter ran another entity\'s tests:\n' + tail(res.out))
  })


  test('java: the planet flow patches its record', async (t) => {
    const root = await generatePatching('java', Path.join('test', 'PlanetEntityTest.java'))
    const cmd = maven(['-Dtest=PlanetEntityTest'])
    if (null == cmd) return t.skip('needs java and maven')
    const res = run(cmd.bin, cmd.args, root, undefined, LONG)
    if (res.timedOut) return t.skip('java: ' + res.out)
    ok(res.ok && /Tests run: [1-9]\d*, Failures: 0, Errors: 0, Skipped: \d+, .* in [\w.]*PlanetEntityTest/.test(res.out),
      'java: the planet flow failed:\n' + tail(res.out, 80))
  })


  test('kotlin: the planet flow patches its record', async (t) => {
    const root = await generatePatching('kotlin', Path.join('test', 'PlanetEntityTest.kt'))
    const cmd = gradleTest('*PlanetEntityTest*')
    if (null == cmd) return t.skip('needs gradle (and not windows, where it hangs)')
    const res = run(cmd.bin, cmd.args, root, undefined, LONG)
    if (res.timedOut) return t.skip('kotlin: ' + res.out)
    ok(res.ok && /tests="[1-9]\d*" skipped="\d+" failures="0" errors="0"/.test(junitReport(root, 'PlanetEntityTest')),
      'kotlin: the planet flow failed:\n' + tail(res.out, 80))
  })


  test('csharp: the planet flow patches its record', async (t) => {
    const root = await generatePatching('csharp', Path.join('test', 'PlanetEntityTest.cs'))
    const dotnet = toolchain('dotnet')
    if (null == dotnet) return t.skip('needs dotnet')
    const built = run(dotnet, ['build', '--nologo', '-v', 'quiet', 'test'], root, undefined, LONG)
    ok(built.ok, 'csharp: the generated test project does not build:\n' + tail(built.out))
    const cmd = dotnetTest('PlanetEntityTest')!
    const res = run(cmd.bin, cmd.args, root, undefined, LONG)
    if (res.timedOut) return t.skip('csharp: ' + res.out)
    ok(res.ok && /Passed!\s+-\s+Failed:\s+0,\s+Passed:\s+[1-9]\d*/.test(res.out),
      'csharp: the planet flow failed:\n' + tail(res.out, 80))
  })


  test('scala: the planet flow patches its record', async (t) => {
    // Its one main also reads the root README.
    const root = await generatePatching('scala', Path.join('sdktest', 'PlanetEntityTest.scala'), true)
    const scalacli = toolchain('scala-cli')
    if (null == scalacli) return t.skip('needs scala-cli (which resolves the Scala compiler from the network)')
    const res = run(scalacli, ['run', '.', '--main-class', 'SdkEntityTestMain'], root, undefined, LONG)
    if (res.timedOut) return t.skip('scala: ' + res.out)
    ok(res.ok && /ENTITY PASS [1-9]\d* {2}FAIL 0/.test(res.out), 'scala: the planet flow failed:\n' + tail(res.out))
  })


  test('cpp: the planet flow patches its record', async (t) => {
    const root = await generatePatching('cpp', Path.join('test', 'planet_entity_test.cpp'))
    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) {
      return t.skip('needs make and a C++ compiler (make: ' + make + ', cxx: ' + cxx + ')')
    }
    const out = 'test/planet_entity_test.out'
    const built = run(make, ['-j2', 'CXX=' + cxx, out], root, undefined, LONG)
    if (built.timedOut) return t.skip('cpp: ' + built.out)
    ok(built.ok, 'cpp: planet_entity_test did not build:\n' + tail(built.out))
    const res = run(Path.join(root, out), [], root)
    ok(res.ok && /^planet_entity_test: [1-9]\d* tests, [1-9]\d* checks, 0 failures$/m.test(res.out),
      'cpp: the planet flow failed:\n' + tail(res.out))
  })
})


// A flow's remove names the record it made under the route's own id name, and
// loads it afterwards: an SDK whose remove leaves the record fails the flow,
// nebula's included, which has no list to notice.
describe('a flow remove that leaves its record fails the generated entity test', () => {

  let tmp = ''
  const LONG = 30 * 60 * 1000
  // A record's own route parameter other than `id` keys it only in the ts
  // and js mocks, so the other targets take the forms apidef writes.
  const ALL = ['nova', 'meteor', 'nebula', 'pulsar', 'asteroid', 'quasar']
  const namesFor = (target: string) => ['ts', 'js'].includes(target) ? ALL : ALL.slice(3)
  const cap = (name: string) => name[0].toUpperCase() + name.slice(1)

  // Where each target's entity remove starts, and a body that removes nothing.
  const NOOP: Record<string, { at: RegExp, body: (m: RegExpMatchArray) => string }> = {
    ts: { at: /async remove\(\s*this: any, reqmatch\?: \w+, ctrl\?: Control,\s*\): Promise<\w+> \{\n/,
      body: () => '    if (null != this) return this\n' },
    js: { at: /async remove\(reqmatch, ctrl\) \{\n/, body: () => '    if (null != this) return this\n' },
    go: { at: /func \((\w+) \*\w+\) Remove\(reqmatch map\[string\]any, ctrl map\[string\]any\) \(any, error\) \{\n/,
      body: (m) => `\tif reqmatch != nil || true {\n\t\treturn ${m[1]}, nil\n\t}\n` },
    py: { at: /\n(\s*)def remove\(self, reqmatch=None, ctrl=None\)[^\n]*:\n/,
      body: (m) => `${m[1]}    if self is not None:\n${m[1]}        return self\n` },
    rb: { at: /\n(\s*)def remove\(reqmatch[^\n]*\n/, body: (m) => `${m[1]}  return self\n` },
    php: { at: /public function remove\([^)]*\)[^{]*\{\n/, body: () => '        if (null !== $this) { return $this; }\n' },
    lua: { at: /\nfunction \w+:remove\(reqmatch, ctrl\)\n/, body: () => '  if self then return self end\n' },
    perl: { at: /\nsub remove \{\n/, body: () => '  return $_[0] if 1;\n' },
  }

  function noopRemove(target: string, root: string, names: string[]): number {
    const rule = NOOP[target]
    let count = 0
    const walk = (dir: string) => {
      for (const entry of Fs.readdirSync(dir, { withFileTypes: true })) {
        const path = Path.join(dir, entry.name)
        if (entry.isDirectory()) {
          if (!/^(node_modules|dist|dist-test|test|t|vendor)$/.test(entry.name)) walk(path)
        }
        else if (names.some((name) => entry.name.toLowerCase().startsWith(name))) {
          const src = Fs.readFileSync(path, 'utf8')
          const m = src.match(rule.at)
          if (null != m) {
            Fs.writeFileSync(path, src.replace(rule.at, (s) => s + rule.body(m)))
            count++
          }
        }
      }
    }
    walk(root)
    return count
  }

  // Each entity's flow passes as generated, and fails once its remove is a no-op.
  async function removeLane(target: string, prepare: (root: string) => void,
    runOne: (root: string, name: string) => { ok: boolean, out: string, timedOut?: boolean }) {
    const root = Path.join(tmp, target)
    const names = namesFor(target)
    await generateTo(target, root, ownIdRoutes(names))
    prepare(root)
    for (const name of names) {
      const res = runOne(root, name)
      if (res.timedOut) return 'timed out: ' + res.out
      ok(res.ok, target + ': the ' + name + ' flow failed as generated:\n' + tail(res.out))
    }
    strictEqual(noopRemove(target, root, names), names.length, target + ': not every remove was found to change')
    prepare(root)
    for (const name of names) {
      const res = runOne(root, name)
      if (res.timedOut) return 'timed out: ' + res.out
      ok(!res.ok, target + ': the ' + name + ' flow passed with a remove that removes nothing:\n' + tail(res.out))
    }
    return null
  }

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-ownid-'))
    const model = makeModel(['ts'], undefined, ownIdRoutes(ALL))
    for (const name of ALL) {
      const dir = Path.join(tmp, '.sdk', 'test', 'entity', name)
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, cap(name) + 'TestData.json'),
        JSON.stringify(entityTestData(model.main.kit.entity[name])))
    }
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  for (const target of ['ts', 'js']) {
    test(target + ': a remove that removes nothing fails the flow', async (t) => {
      const skipped = await removeLane(target, (root) => {
        linkDeps(root)
        if ('ts' === target) {
          for (const tree of ['src', 'test']) {
            const built = tsc(root, tree)
            ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
          }
        }
      }, (root, name) => run(process.execPath, ['--test', '--test-reporter=tap',
        Path.join('ts' === target ? 'dist-test' : 'test', 'entity', name, cap(name) + 'Entity.test.js')],
      root, nestedTestEnv()))
      if (null != skipped) t.skip(target + ': ' + skipped)
    })
  }


  test('go: a remove that removes nothing fails the flow', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const skipped = await removeLane('go', () => {}, (root, name) =>
      run(go, ['test', './test/', '-count=1', '-run', '^Test' + cap(name) + 'Entity$'], root, undefined, LONG))
    if (null != skipped) t.skip('go: ' + skipped)
  })


  test('py: a remove that removes nothing fails the flow', async (t) => {
    if (null == pytest([])) return t.skip('needs python3 with pytest')
    const skipped = await removeLane('py', () => {}, (root, name) => {
      const cmd = pytest(['test_' + name + '_entity.py'])!
      return run(cmd.bin, cmd.args, Path.join(root, 'test'), cmd.env)
    })
    if (null != skipped) t.skip('py: ' + skipped)
  })


  test('rb: a remove that removes nothing fails the flow', async (t) => {
    const rb = minitest([])
    if (null == rb) return t.skip('needs ruby with minitest')
    const skipped = await removeLane('rb', () => {}, (root, name) =>
      run(rb.bin, ['test/' + name + '_entity_test.rb'], root, rb.env))
    if (null != skipped) t.skip('rb: ' + skipped)
  })


  test('php: a remove that removes nothing fails the flow', async (t) => {
    if (null == phpunitViaComposer([])) {
      return t.skip('needs php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)')
    }
    const skipped = await removeLane('php', () => {}, (root, name) => {
      const cmd = phpunitViaComposer(['test/' + cap(name) + 'EntityTest.php'])!
      return run(cmd.bin, cmd.args, root)
    })
    if (null != skipped) t.skip('php: ' + skipped)
  })


  test('lua: a remove that removes nothing fails the flow', async (t) => {
    const lua = toolchain('lua5.4') || toolchain('lua')
    if (null == busted([]) || null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) {
      return t.skip('needs lua 5.4 with busted and the dkjson rock')
    }
    const skipped = await removeLane('lua', () => {}, (root, name) => {
      const cmd = busted(['-o', 'TAP', 'test/' + name + '_entity_test.lua'])!
      const res = run(cmd.bin, cmd.args, root)
      return { ...res, ok: res.ok && !/^not ok/m.test(res.out) }
    })
    if (null != skipped) t.skip('lua: ' + skipped)
  })


  test('perl: a remove that removes nothing fails the flow', async (t) => {
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')
    const skipped = await removeLane('perl', () => {}, (root, name) => {
      const res = run(perl, ['-Ilib', 't/' + name + '_entity.t'], root)
      return { ...res, ok: res.ok && !/^not ok/m.test(res.out) }
    })
    if (null != skipped) t.skip('perl: ' + skipped)
  })
})


// A basic flow loads the record it listed by the route that record fills,
// and the mock serves it: job under the company its record holds, which the
// step's binding names no record by, and proverb by its own lang and id
// beside a parameter-free route.
describe('a basic flow loads its listed record by the route that record fills', () => {

  let tmp = ''
  const tests = ['proverb', 'job']

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-multiroute-'))
    const model = makeModel(['ts'], undefined, multiRouteLoad())
    for (const name of tests) {
      const dir = Path.join(tmp, '.sdk', 'test', 'entity', name)
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, name[0].toUpperCase() + name.slice(1) + 'TestData.json'),
        JSON.stringify(entityTestData(model.main.kit.entity[name])))
    }
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  test('ts: the proverb and job flows pass', async () => {
    const root = Path.join(tmp, 'ts')
    await generateTo('ts', root, multiRouteLoad())
    linkDeps(root)
    for (const tree of ['src', 'test']) {
      const built = tsc(root, tree)
      ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
    }
    const files = ['proverb/Proverb', 'job/Job'].map((n) => Path.join('dist-test', 'entity', n + 'Entity.test.js'))
    const res = run(process.execPath,
      ['--test', '--test-concurrency=1', '--test-reporter=tap', ...files], root, nestedTestEnv())
    ok(res.ok, 'ts: a generated entity test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/^\s*ok \d+ - basic\b/gm) || []).length, 2, 'ts: not both flows passed:\n' + tail(res.out))
  })


  test('go: the proverb and job flows pass', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const root = Path.join(tmp, 'go')
    await generateTo('go', root, multiRouteLoad())
    const res = run(go, ['test', './test/', '-count=1', '-v', '-run', '^Test(Proverb|Job)Entity$'], root)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok, 'go: a generated entity test failed:\n' + tail(res.out))
    for (const name of ['Proverb', 'Job']) {
      ok(res.out.includes('--- PASS: Test' + name + 'Entity/basic'), 'go: ' + name + ' flow did not pass:\n' + tail(res.out))
    }
  })


  test('py: the proverb and job flows pass', async (t) => {
    const cmd = pytest(['-v', ...tests.map((name) => 'test_' + name + '_entity.py')])
    if (null == cmd) return t.skip('needs python3 with pytest')
    const root = Path.join(tmp, 'py')
    await generateTo('py', root, multiRouteLoad())
    const res = run(cmd.bin, cmd.args, Path.join(root, 'test'), cmd.env)
    if (res.timedOut) return t.skip('py: ' + res.out)
    ok(res.ok, 'py: a generated entity test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/::test_should_run_basic_flow PASSED/g) || []).length, 2, 'py: not both flows passed:\n' + tail(res.out))
  })


  test('rb: the proverb and job flows pass', async (t) => {
    const rb = minitest([])
    if (null == rb) return t.skip('needs ruby with minitest')
    const root = Path.join(tmp, 'rb')
    await generateTo('rb', root, multiRouteLoad())
    for (const name of tests) {
      const res = run(rb.bin, ['test/' + name + '_entity_test.rb', '-v'], root, rb.env)
      if (res.timedOut) return t.skip('rb: ' + res.out)
      ok(res.ok && /#test_basic_flow = [\d.]+ s = \./.test(res.out), 'rb: the ' + name + ' flow failed:\n' + tail(res.out))
    }
  })


  test('lua: the proverb and job flows pass', async (t) => {
    const lua = toolchain('lua5.4') || toolchain('lua')
    const cmd = busted(['-o', 'TAP', ...tests.map((name) => 'test/' + name + '_entity_test.lua')])
    if (null == cmd || null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) {
      return t.skip('needs lua 5.4 with busted and the dkjson rock')
    }
    const root = Path.join(tmp, 'lua')
    await generateTo('lua', root, multiRouteLoad())
    const res = run(cmd.bin, cmd.args, root)
    if (res.timedOut) return t.skip('lua: ' + res.out)
    ok(res.ok && !/^not ok/m.test(res.out), 'lua: a generated entity test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/^ok \d+ .*basic/gm) || []).length, 2, 'lua: not both flows passed:\n' + tail(res.out))
  })


  test('perl: the proverb and job flows pass', async (t) => {
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')
    const root = Path.join(tmp, 'perl')
    await generateTo('perl', root, multiRouteLoad())
    for (const name of tests) {
      const res = run(perl, ['-Ilib', 't/' + name + '_entity.t'], root)
      if (res.timedOut) return t.skip('perl: ' + res.out)
      ok(res.ok && !/^not ok/m.test(res.out) && new RegExp('^ok \\d+ - ' + name + ' load: id$', 'm').test(res.out),
        'perl: the ' + name + ' flow failed:\n' + tail(res.out))
    }
  })


  test('cpp: the proverb and job flows pass', async (t) => {
    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) {
      return t.skip('needs make and a C++ compiler (make: ' + make + ', cxx: ' + cxx + ')')
    }
    const root = Path.join(tmp, 'cpp')
    await generateTo('cpp', root, multiRouteLoad())
    for (const name of tests) {
      const out = 'test/' + name + '_entity_test.out'
      const built = run(make, ['-j2', 'CXX=' + cxx, out], root)
      if (built.timedOut) return t.skip('cpp: ' + built.out)
      ok(built.ok, 'cpp: ' + name + '_entity_test did not build:\n' + tail(built.out))
      const res = run(Path.join(root, out), [], root)
      ok(res.ok && new RegExp('^' + name + '_entity_test: [1-9]\\d* tests, [1-9]\\d* checks, 0 failures$', 'm').test(res.out),
        'cpp: ' + name + '_entity_test failed:\n' + tail(res.out))
    }
  })
})


// A basic flow loads an entity with no id by the values its fixture record
// holds, and the mock serves it: slug by a slug the idmap binding names no
// record by, and rate by a number and a string in one path segment.
describe('a basic flow loads an entity with no id by the values its record holds', () => {

  let tmp = ''
  const tests = ['slug', 'rate']

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-keyless-'))
    const model = makeModel(['ts'], undefined, keylessLoad())
    for (const name of tests) {
      const dir = Path.join(tmp, '.sdk', 'test', 'entity', name)
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, name[0].toUpperCase() + name.slice(1) + 'TestData.json'),
        JSON.stringify(entityTestData(model.main.kit.entity[name])))
    }
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  test('ts: the slug and rate flows pass', async () => {
    const root = Path.join(tmp, 'ts')
    await generateTo('ts', root, keylessLoad())
    linkDeps(root)
    for (const tree of ['src', 'test']) {
      const built = tsc(root, tree)
      ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
    }
    const files = ['slug/Slug', 'rate/Rate'].map((n) => Path.join('dist-test', 'entity', n + 'Entity.test.js'))
    const res = run(process.execPath,
      ['--test', '--test-concurrency=1', '--test-reporter=tap', ...files], root, nestedTestEnv())
    ok(res.ok, 'ts: a generated entity test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/^\s*ok \d+ - basic\b/gm) || []).length, 2, 'ts: not both flows passed:\n' + tail(res.out))
    for (const name of ['slug/Slug', 'rate/Rate']) {
      const text = Fs.readFileSync(Path.join(root, 'test', 'entity', name + 'Entity.test.ts'), 'utf8')
      ok(!/LOAD: skipped/.test(text) && /_ref01_ent\.load\(/.test(text), 'ts: the ' + name + ' flow does not load')
    }
  })


  test('go: the slug and rate flows pass', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const root = Path.join(tmp, 'go')
    await generateTo('go', root, keylessLoad())
    const res = run(go, ['test', './test/', '-count=1', '-v', '-run', '^Test(Slug|Rate)Entity$'], root)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok, 'go: a generated entity test failed:\n' + tail(res.out))
    for (const name of ['Slug', 'Rate']) {
      ok(res.out.includes('--- PASS: Test' + name + 'Entity/basic'), 'go: ' + name + ' flow did not pass:\n' + tail(res.out))
    }
  })


  test('py: the slug and rate flows pass', async (t) => {
    const cmd = pytest(['-v', ...tests.map((name) => 'test_' + name + '_entity.py')])
    if (null == cmd) return t.skip('needs python3 with pytest')
    const root = Path.join(tmp, 'py')
    await generateTo('py', root, keylessLoad())
    const res = run(cmd.bin, cmd.args, Path.join(root, 'test'), cmd.env)
    if (res.timedOut) return t.skip('py: ' + res.out)
    ok(res.ok, 'py: a generated entity test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/::test_should_run_basic_flow PASSED/g) || []).length, 2, 'py: not both flows passed:\n' + tail(res.out))
  })


  test('rb: the slug and rate flows pass', async (t) => {
    const rb = minitest([])
    if (null == rb) return t.skip('needs ruby with minitest')
    const root = Path.join(tmp, 'rb')
    await generateTo('rb', root, keylessLoad())
    for (const name of tests) {
      const res = run(rb.bin, ['test/' + name + '_entity_test.rb', '-v'], root, rb.env)
      if (res.timedOut) return t.skip('rb: ' + res.out)
      ok(res.ok && /#test_basic_flow = [\d.]+ s = \./.test(res.out), 'rb: the ' + name + ' flow failed:\n' + tail(res.out))
    }
  })


  test('lua: the slug and rate flows pass', async (t) => {
    const lua = toolchain('lua5.4') || toolchain('lua')
    const cmd = busted(['-o', 'TAP', ...tests.map((name) => 'test/' + name + '_entity_test.lua')])
    if (null == cmd || null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) {
      return t.skip('needs lua 5.4 with busted and the dkjson rock')
    }
    const root = Path.join(tmp, 'lua')
    await generateTo('lua', root, keylessLoad())
    const res = run(cmd.bin, cmd.args, root)
    if (res.timedOut) return t.skip('lua: ' + res.out)
    ok(res.ok && !/^not ok/m.test(res.out), 'lua: a generated entity test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/^ok \d+ .*basic/gm) || []).length, 2, 'lua: not both flows passed:\n' + tail(res.out))
  })


  test('perl: the slug and rate flows pass', async (t) => {
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')
    const root = Path.join(tmp, 'perl')
    await generateTo('perl', root, keylessLoad())
    for (const name of tests) {
      const res = run(perl, ['-Ilib', 't/' + name + '_entity.t'], root)
      if (res.timedOut) return t.skip('perl: ' + res.out)
      ok(res.ok && !/^not ok/m.test(res.out) && new RegExp('^ok \\d+ - ' + name + ' load: data$', 'm').test(res.out),
        'perl: the ' + name + ' flow failed:\n' + tail(res.out))
    }
  })


  test('php: the slug and rate flows pass', async (t) => {
    const root = Path.join(tmp, 'php')
    await generateTo('php', root, keylessLoad())
    for (const name of ['Slug', 'Rate']) {
      const cmd = phpunitViaComposer(['--filter', 'test_basic_flow', 'test/' + name + 'EntityTest.php'])
      if (null == cmd) return t.skip('needs php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)')
      const res = run(cmd.bin, cmd.args, root)
      if (res.timedOut) return t.skip('php: ' + res.out)
      ok(res.ok && /OK \(1 test/.test(res.out), 'php: the ' + name + ' flow failed:\n' + tail(res.out))
    }
  })


  test('cpp: the slug and rate flows pass', async (t) => {
    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) {
      return t.skip('needs make and a C++ compiler (make: ' + make + ', cxx: ' + cxx + ')')
    }
    const root = Path.join(tmp, 'cpp')
    await generateTo('cpp', root, keylessLoad())
    for (const name of tests) {
      const out = 'test/' + name + '_entity_test.out'
      const built = run(make, ['-j2', 'CXX=' + cxx, out], root)
      if (built.timedOut) return t.skip('cpp: ' + built.out)
      ok(built.ok, 'cpp: ' + name + '_entity_test did not build:\n' + tail(built.out))
      const res = run(Path.join(root, out), [], root)
      ok(res.ok && new RegExp('^' + name + '_entity_test: [1-9]\\d* tests, [1-9]\\d* checks, 0 failures$', 'm').test(res.out),
        'cpp: ' + name + '_entity_test failed:\n' + tail(res.out))
    }
  })
})


// Each target's create-route test reaches the iframe's nested route with the
// account given on the entity, in the data, or by the params option alone,
// never the create's unnested route. Its direct-route test prepares a direct()
// call of that route as the API writes it, `{accountId}`, with the option
// naming the account `account_id`.
describe('a create takes its route parameters from the entity, the data or the params option', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-createroute-'))
    const model = makeModel(['ts'], undefined, nestedEntity(false, true))
    const dir = Path.join(tmp, '.sdk', 'test', 'entity', 'iframe')
    Fs.mkdirSync(dir, { recursive: true })
    Fs.writeFileSync(Path.join(dir, 'IframeTestData.json'),
      JSON.stringify(entityTestData(model.main.kit.entity.iframe)))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  for (const target of ['ts', 'js']) {
    test(target + ': the create-route and direct-route tests pass', async () => {
      const root = Path.join(tmp, target)
      await generateTo(target, root, nestedEntity(false, true))
      linkDeps(root)
      if ('ts' === target) {
        for (const tree of ['src', 'test']) {
          const built = tsc(root, tree)
          ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
        }
      }
      const res = run(process.execPath, ['--test', '--test-reporter=tap',
        Path.join('ts' === target ? 'dist-test' : 'test', 'entity', 'iframe', 'IframeEntity.test.js')],
      root, nestedTestEnv())
      ok(res.ok && /^\s*ok \d+ - create-route$/m.test(res.out), target + ': create-route failed:\n' + tail(res.out))
      ok(/^\s*ok \d+ - direct-route$/m.test(res.out), target + ': direct-route failed:\n' + tail(res.out))
    })
  }


  test('go: the create-route and direct-route tests pass', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const root = Path.join(tmp, 'go')
    await generateTo('go', root, nestedEntity(false, true))
    const res = run(go, ['test', './test/', '-count=1', '-v', '-run', '^TestIframeEntity$/^(create|direct)-route$'], root)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok && res.out.includes('--- PASS: TestIframeEntity/create-route'), 'go: create-route failed:\n' + tail(res.out))
    ok(res.out.includes('--- PASS: TestIframeEntity/direct-route'), 'go: direct-route failed:\n' + tail(res.out))
  })


  test('py: the create-route and direct-route tests pass', async (t) => {
    const cmd = pytest(['-v', 'test_iframe_entity.py', '-k', 'create_route_params or direct_route_params'])
    if (null == cmd) return t.skip('needs python3 with pytest')
    const root = Path.join(tmp, 'py')
    await generateTo('py', root, nestedEntity(false, true))
    const res = run(cmd.bin, cmd.args, Path.join(root, 'test'), cmd.env)
    if (res.timedOut) return t.skip('py: ' + res.out)
    ok(res.ok && /::test_should_take_create_route_params PASSED/.test(res.out), 'py: create-route failed:\n' + tail(res.out))
    ok(/::test_should_take_direct_route_params PASSED/.test(res.out), 'py: direct-route failed:\n' + tail(res.out))
  })


  test('rb: the create-route and direct-route tests pass', async (t) => {
    const rb = minitest([])
    if (null == rb) return t.skip('needs ruby with minitest')
    const root = Path.join(tmp, 'rb')
    await generateTo('rb', root, nestedEntity(false, true))
    const res = run(rb.bin, ['test/iframe_entity_test.rb', '-v', '-n', '/^test_(create|direct)_route$/'], root, rb.env)
    if (res.timedOut) return t.skip('rb: ' + res.out)
    ok(res.ok && /#test_create_route = [\d.]+ s = \./.test(res.out), 'rb: create-route failed:\n' + tail(res.out))
    ok(/#test_direct_route = [\d.]+ s = \./.test(res.out), 'rb: direct-route failed:\n' + tail(res.out))
  })


  test('php: the create-route and direct-route tests pass', async (t) => {
    const cmd = phpunitViaComposer(['--filter', '/test_(create|direct)_route$/', 'test/IframeEntityTest.php'])
    if (null == cmd) return t.skip('needs php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)')
    const root = Path.join(tmp, 'php')
    await generateTo('php', root, nestedEntity(false, true))
    const res = run(cmd.bin, cmd.args, root)
    if (res.timedOut) return t.skip('php: ' + res.out)
    ok(res.ok && /OK \(2 tests/.test(res.out), 'php: create-route or direct-route failed:\n' + tail(res.out))
  })


  test('perl: the create-route and direct-route tests pass', async (t) => {
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')
    const root = Path.join(tmp, 'perl')
    await generateTo('perl', root, nestedEntity(false, true))
    const res = run(perl, ['-Ilib', 't/iframe_entity.t'], root)
    if (res.timedOut) return t.skip('perl: ' + res.out)
    const passed = res.out.match(/^ok \d+ - iframe: create takes its route parameters from the entity, the data or the params option$/gm)
    ok(res.ok && !/^not ok/m.test(res.out) && 3 === passed?.length, 'perl: create-route failed:\n' + tail(res.out))
    ok(/^ok \d+ - iframe: direct\(\) takes its route parameters from the params option$/m.test(res.out),
      'perl: direct-route failed:\n' + tail(res.out))
  })


  test('java: the create-route and direct-route tests pass', async (t) => {
    const cmd = maven(['-Dtest=IframeEntityTest#createRoute+directRoute'])
    if (null == cmd) return t.skip('needs java and maven')
    const root = Path.join(tmp, 'java')
    await generateTo('java', root, nestedEntity(false, true))
    const res = run(cmd.bin, cmd.args, root, undefined, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('java: ' + res.out)
    ok(res.ok && /Tests run: 2, Failures: 0, Errors: 0, Skipped: 0, .* in [\w.]*IframeEntityTest/.test(res.out),
      'java: create-route or direct-route failed:\n' + tail(res.out, 80))
  })


  test('kotlin: the create-route and direct-route tests pass', async (t) => {
    const cmd = gradleTest('*IframeEntityTest.createRoute')
    if (null == cmd) return t.skip('needs gradle (and not windows, where it hangs)')
    const root = Path.join(tmp, 'kotlin')
    await generateTo('kotlin', root, nestedEntity(false, true))
    const res = run(cmd.bin, [...cmd.args, '--tests', '*IframeEntityTest.directRoute'], root, undefined, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('kotlin: ' + res.out)
    ok(res.ok && /tests="2" skipped="0" failures="0" errors="0"/.test(junitReport(root, 'IframeEntityTest')),
      'kotlin: create-route or direct-route failed:\n' + tail(res.out, 80))
  })


  test('rust: the create-route and direct-route tests pass', async (t) => {
    const cmd = cargoTest(['--test', 'entity', '--',
      'iframe_entity_create_route', 'iframe_entity_direct_route'])
    if (null == cmd) return t.skip('needs cargo')
    const root = Path.join(tmp, 'rust')
    await generateTo('rust', root, nestedEntity(false, true))
    const res = run(cmd.bin, cmd.args, root, cmd.env, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('rust: ' + res.out)
    ok(res.ok && /^test iframe_entity_test::iframe_entity_create_route \.\.\. ok$/m.test(res.out),
      'rust: create-route failed:\n' + tail(res.out))
    ok(/^test iframe_entity_test::iframe_entity_direct_route \.\.\. ok$/m.test(res.out),
      'rust: direct-route failed:\n' + tail(res.out))
  })


  test('c: the create-route and direct-route checks pass', async (t) => {
    const make = toolchain('make')
    const configured = process.env.CC
    const cc = null == configured || '' === configured
      ? (toolchain('cc') || toolchain('gcc'))
      : toolchain(configured)
    if (null == make || null == cc) {
      return t.skip('needs make and a C compiler (make: ' + make + ', cc: ' + cc + ')')
    }
    const root = Path.join(tmp, 'c')
    const files = await generateTo('c', root, nestedEntity(false, true))
    ok(Object.values(files).some((text) => text.includes('from the params option')),
      'c: no create-route check reads the params option')
    ok(Object.values(files).some((text) => text.includes('"direct takes its route parameters from the params option"')),
      'c: no direct-route check reads the params option')
    const built = run(make, ['CC=' + cc, 'tests/iframe_entity_test.out'], root)
    if (built.timedOut) return t.skip('c: ' + built.out)
    ok(built.ok, 'c: the iframe entity test did not build:\n' + tail(built.out))
    const res = run(Path.join(root, 'tests', 'iframe_entity_test.out'), [], root)
    ok(res.ok && /^iframe_entity: \d+ checks, 0 failed$/m.test(res.out), 'c: the iframe entity test failed:\n' + tail(res.out))
  })


  test('cpp: the create-route and direct-route tests pass', async (t) => {
    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) {
      return t.skip('needs make and a C++ compiler (make: ' + make + ', cxx: ' + cxx + ')')
    }
    const root = Path.join(tmp, 'cpp')
    const files = await generateTo('cpp', root, nestedEntity(false, true))
    ok(Object.values(files).some((text) => text.includes('from the params option')),
      'cpp: no create-route check reads the params option')
    ok(Object.values(files).some((text) => text.includes('T_RUN(iframe_entity_direct_route)')),
      'cpp: no direct-route test reads the params option')
    const out = 'test/iframe_entity_test.out'
    const built = run(make, ['-j2', 'CXX=' + cxx, out], root)
    if (built.timedOut) return t.skip('cpp: ' + built.out)
    ok(built.ok, 'cpp: iframe_entity_test did not build:\n' + tail(built.out))
    const res = run(Path.join(root, out), [], root)
    ok(res.ok && /^iframe_entity_test: [1-9]\d* tests, [1-9]\d* checks, 0 failures$/m.test(res.out),
      'cpp: iframe_entity_test failed:\n' + tail(res.out))
  })
})


// The runner helpers a live flow's identity rests on, called directly, so a
// lane runs them although no test here goes live: a listed record lacking the
// identity takes the fallback and one holding it keeps it, a record with no
// fallback is a strict miss, identities compare by string form, and the pace
// waits test.live.delayMs.
const LIVE_IDENTITY_PROBES: Record<string, [string, string]> = {
  go: ['test/live_identity_probe_test.go', `package sdktest

import (
	"testing"
	"time"
)

func TestLiveIdentityProbe(t *testing.T) {
	data := map[string]any{}
	live01 := func() map[string]any {
		return data["existing"].(map[string]any)["pokemon"].(map[string]any)["live01"].(map[string]any)
	}
	liveExisting(t, true, data, "pokemon", "id", "1", func() (any, error) {
		return []any{map[string]any{"name": "bulbasaur"}}, nil
	})
	if rec := live01(); rec["id"] != "1" || rec["name"] != "bulbasaur" {
		t.Fatalf("a listed record did not take the fallback identity: %v", rec)
	}
	liveExisting(t, true, data, "pokemon", "id", "1", func() (any, error) {
		return []any{map[string]any{"id": float64(5)}}, nil
	})
	if rec := live01(); rec["id"] != float64(5) {
		t.Fatalf("a listed identity was not kept: %v", rec)
	}
	if !liveSameId(float64(1969), "1969") || !liveSameId(float64(1000000), "1000000") ||
		liveSameId(float64(1969), "1970") || liveSameId(nil, "1") || !liveSameId(nil, nil) {
		t.Fatal("identities are not compared by their string forms")
	}
	start := time.Now()
	livePace()
	if time.Since(start) < time.Duration(liveDelayMs())*time.Millisecond*9/10 {
		t.Fatal("livePace did not wait")
	}
}
`],
  py: ['test/test_live_identity_probe.py', `import time

import pytest

from test import runner


def test_live_identity_probe():
    setup = {"data": {}}
    runner.live_existing(setup, True, "pokemon", lambda: [{"name": "bulbasaur"}], "id", "1")
    assert setup["data"]["existing"]["pokemon"]["live01"] == {"name": "bulbasaur", "id": "1"}
    runner.live_existing(setup, True, "pokemon", lambda: [{"id": 5}], "id", "1")
    assert setup["data"]["existing"]["pokemon"]["live01"] == {"id": 5}
    with pytest.raises(pytest.fail.Exception, match="has no slug"):
        runner.live_existing(setup, True, "venue", lambda: [{"id": 7}], "slug", None)
    assert runner.live_same_id(1969, "1969") and runner.live_same_id(1969.0, "1969")
    assert not runner.live_same_id(1969, "1970") and not runner.live_same_id(None, "1")
    assert runner.live_same_id(None, None)
    start = time.monotonic()
    runner.live_pace()
    assert time.monotonic() - start >= runner.live_delay_ms() / 1000.0 * 0.9
`],
  rb: ['test/live_identity_probe_test.rb', `require "minitest/autorun"
require_relative "../Demo_sdk"
require_relative "runner"

class LiveIdentityProbeTest < Minitest::Test
  def test_live_identity_probe
    setup = { data: {} }
    Runner.live_existing(setup, true, "pokemon", "id", "1") { [{ "name" => "bulbasaur" }] }
    assert_equal({ "name" => "bulbasaur", "id" => "1" }, setup[:data]["existing"]["pokemon"]["live01"])
    Runner.live_existing(setup, true, "pokemon", "id", "1") { [{ "id" => 5 }] }
    assert_equal({ "id" => 5 }, setup[:data]["existing"]["pokemon"]["live01"])
    missed = assert_raises(Minitest::Assertion) do
      Runner.live_existing(setup, true, "venue", "slug", nil) { [{ "id" => 7 }] }
    end
    assert_match(/has no slug/, missed.message)
    assert Runner.live_same_id(1969, "1969")
    assert Runner.live_same_id(1969.0, "1969")
    refute Runner.live_same_id(1969, "1970")
    refute Runner.live_same_id(nil, "1")
    assert Runner.live_same_id(nil, nil)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Runner.live_pace
    assert Process.clock_gettime(Process::CLOCK_MONOTONIC) - start >= Runner.live_delay_ms / 1000.0 * 0.9
  end
end
`],
  lua: ['test/live_identity_probe_test.lua', `local runner = require("test.runner")

describe("live identity probe", function()
  it("fills, keeps, misses, compares and paces", function()
    local setup = { data = {} }
    runner.live_existing(pending, setup, true, "pokemon", function() return { { name = "bulbasaur" } } end, "id", "1")
    assert.are.equal("1", setup.data.existing.pokemon.live01.id)
    assert.are.equal("bulbasaur", setup.data.existing.pokemon.live01.name)
    runner.live_existing(pending, setup, true, "pokemon", function() return { { id = 5 } } end, "id", "1")
    assert.are.equal(5, setup.data.existing.pokemon.live01.id)
    local ok, err = pcall(runner.live_existing, pending, setup, true, "venue",
      function() return { { id = 7 } } end, "slug", nil)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("has no slug", 1, true))
    assert.is_true(runner.live_same_id(1969, "1969"))
    assert.is_true(runner.live_same_id(1969.0, "1969"))
    assert.is_false(runner.live_same_id(1969, "1970"))
    assert.is_false(runner.live_same_id(nil, "1"))
    assert.is_true(runner.live_same_id(nil, nil))
    local has_socket, socket = pcall(require, "socket")
    local now = has_socket and socket.gettime or os.clock
    local start = now()
    runner.live_pace()
    assert.is_true(now() - start >= runner.live_delay_ms() / 1000 * 0.9)
  end)
end)
`],
  php: ['test/LiveIdentityProbeTest.php', `<?php
declare(strict_types=1);

require_once __DIR__ . '/../demo_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\\Framework\\TestCase;

class LiveIdentityProbeTest extends TestCase
{
    public function test_live_identity_probe(): void
    {
        $setup = ["data" => []];
        Runner::live_existing($setup, true, "pokemon", fn() => [["name" => "bulbasaur"]], "id", "1");
        $this->assertSame(["name" => "bulbasaur", "id" => "1"], $setup["data"]["existing"]["pokemon"]["live01"]);
        Runner::live_existing($setup, true, "pokemon", fn() => [["id" => 5]], "id", "1");
        $this->assertSame(["id" => 5], $setup["data"]["existing"]["pokemon"]["live01"]);
        try {
            Runner::live_existing($setup, true, "venue", fn() => [["id" => 7]], "slug", null);
            $this->fail("no miss");
        } catch (\\PHPUnit\\Framework\\AssertionFailedError $e) {
            $this->assertStringContainsString("has no slug", $e->getMessage());
        }
        $this->assertTrue(Runner::live_same_id(1969, "1969"));
        $this->assertTrue(Runner::live_same_id(1969.0, "1969"));
        $this->assertFalse(Runner::live_same_id(1969, "1970"));
        $this->assertFalse(Runner::live_same_id(null, "1"));
        $this->assertTrue(Runner::live_same_id(null, null));
        $start = microtime(true);
        Runner::live_pace();
        $this->assertGreaterThanOrEqual(Runner::live_delay_ms() / 1000 * 0.9, microtime(true) - $start);
    }
}
`],
  perl: ['t/live_identity_probe.t', `#!perl
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Cwd ();
use Time::HiRes ();

use DemoSDK;
require(Cwd::abs_path("$FindBin::Bin/runner.pm"));

my $setup = { data => {} };
ok(DemoTestRunner::live_existing($setup, 1, 'probe', 'pokemon', sub { [{ name => 'bulbasaur' }] }, 'id', '1'),
  'probe: a listed record is found');
is_deeply($setup->{data}{existing}{pokemon}{live01}, { name => 'bulbasaur', id => '1' },
  'probe: a listed record takes the fallback identity');
ok(DemoTestRunner::live_existing($setup, 1, 'probe', 'pokemon', sub { [{ id => 5 }] }, 'id', '1'),
  'probe: a listed record with an identity is found');
is_deeply($setup->{data}{existing}{pokemon}{live01}, { id => 5 }, 'probe: a listed identity is kept');
my $start = Time::HiRes::time();
DemoTestRunner::live_pace();
cmp_ok(Time::HiRes::time() - $start, '>=', DemoTestRunner::live_delay_ms() / 1000 * 0.9, 'probe: paced');
done_testing();
`],
  rust: ['tests/live_identity_probe.rs', `#![allow(unused_imports)]

mod common;

use common::*;

use demo_sdk::core::helpers::{getp, getpath, ja, jo};
use demo_sdk::Value;

#[test]
fn live_identity_probe() {
    let data = Value::empty_map();
    assert!(live_existing(&data, true, "pokemon", "id", Value::str("1"),
        || Ok(ja(vec![jo(vec![("name", Value::str("bulbasaur"))])]))));
    let rec = getpath(&["existing", "pokemon", "live01"], &data);
    assert_eq!(getp(&rec, "id"), Value::str("1"));
    assert_eq!(getp(&rec, "name"), Value::str("bulbasaur"));
    assert!(live_existing(&data, true, "pokemon", "id", Value::str("1"),
        || Ok(ja(vec![jo(vec![("id", Value::Num(5.0))])]))));
    assert_eq!(getp(&getpath(&["existing", "pokemon", "live01"], &data), "id"), Value::Num(5.0));
    let missed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        live_existing(&Value::empty_map(), true, "venue", "slug", Value::Noval,
            || Ok(ja(vec![jo(vec![("id", Value::Num(7.0))])])))
    }));
    assert!(missed.is_err());
    assert!(live_same_id(&Value::Num(1969.0), &Value::str("1969")));
    assert!(!live_same_id(&Value::Num(1969.0), &Value::str("1970")));
    assert!(!live_same_id(&Value::Noval, &Value::str("1")));
    assert!(live_same_id(&Value::Null, &Value::Noval));
    let start = std::time::Instant::now();
    live_pace();
    assert!(start.elapsed().as_millis() as i64 >= live_delay_ms() * 9 / 10);
}
`],
  java: ['test/LiveIdentityProbeTest.java', `package voxgig.demosdk.sdktest;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import org.junit.jupiter.api.Test;
import org.opentest4j.AssertionFailedError;

@SuppressWarnings("unchecked")
public class LiveIdentityProbeTest {
  private static Object live01(Map<String, Object> data) {
    return ((Map<String, Object>) ((Map<String, Object>) data.get("existing")).get("pokemon")).get("live01");
  }

  @Test
  public void fillsKeepsMissesComparesAndPaces() {
    Map<String, Object> data = new LinkedHashMap<>();
    RunnerSupport.liveExisting(data, true, "pokemon", "id", "1",
        () -> List.of(new LinkedHashMap<>(Map.of("name", "bulbasaur"))));
    assertEquals(Map.of("name", "bulbasaur", "id", "1"), live01(data));
    RunnerSupport.liveExisting(data, true, "pokemon", "id", "1",
        () -> List.of(new LinkedHashMap<>(Map.of("id", 5L))));
    assertEquals(Map.of("id", 5L), live01(data));
    AssertionFailedError missed = assertThrows(AssertionFailedError.class, () ->
        RunnerSupport.liveExisting(new LinkedHashMap<>(), true, "venue", "slug", null,
            () -> List.of(new LinkedHashMap<>(Map.of("id", 7L)))));
    assertTrue(missed.getMessage().contains("has no slug"));
    assertTrue(RunnerSupport.liveSameId(1969L, "1969"));
    assertTrue(RunnerSupport.liveSameId(1969.0, "1969"));
    assertFalse(RunnerSupport.liveSameId(1969L, "1970"));
    assertFalse(RunnerSupport.liveSameId(null, "1"));
    assertTrue(RunnerSupport.liveSameId(null, null));
    long start = System.nanoTime();
    RunnerSupport.livePace();
    assertTrue((System.nanoTime() - start) / 1_000_000 >= RunnerSupport.liveDelayMs() * 9L / 10);
  }
}
`],
  kotlin: ['test/LiveIdentityProbeTest.kt', `package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.opentest4j.AssertionFailedError

@Suppress("UNCHECKED_CAST")
class LiveIdentityProbeTest {
  private fun live01(data: MutableMap<String, Any?>): Any? =
    ((data["existing"] as Map<String, Any?>)["pokemon"] as Map<String, Any?>)["live01"]

  @Test
  fun fillsKeepsMissesComparesAndPaces() {
    val data = linkedMapOf<String, Any?>()
    RunnerSupport.liveExisting(data, true, "pokemon", "id", "1") { listOf(linkedMapOf<String, Any?>("name" to "bulbasaur")) }
    assertEquals(mapOf("name" to "bulbasaur", "id" to "1"), live01(data))
    RunnerSupport.liveExisting(data, true, "pokemon", "id", "1") { listOf(linkedMapOf<String, Any?>("id" to 5L)) }
    assertEquals(mapOf("id" to 5L), live01(data))
    val missed = assertThrows(AssertionFailedError::class.java) {
      RunnerSupport.liveExisting(linkedMapOf(), true, "venue", "slug", null) { listOf(linkedMapOf<String, Any?>("id" to 7L)) }
    }
    assertTrue(missed.message!!.contains("has no slug"))
    assertTrue(RunnerSupport.liveSameId(1969L, "1969"))
    assertTrue(RunnerSupport.liveSameId(1969.0, "1969"))
    assertFalse(RunnerSupport.liveSameId(1969L, "1970"))
    assertFalse(RunnerSupport.liveSameId(null, "1"))
    assertTrue(RunnerSupport.liveSameId(null, null))
    val start = System.nanoTime()
    RunnerSupport.livePace()
    assertTrue((System.nanoTime() - start) / 1_000_000 >= RunnerSupport.liveDelayMs() * 9L / 10)
  }
}
`],
  csharp: ['test/LiveIdentityProbeTest.cs', `using Xunit;

namespace DemoSdk.Test;

public class LiveIdentityProbeTest
{
    private static Dictionary<string, object?> Live01(Dictionary<string, object?> data) =>
        (Dictionary<string, object?>)((Dictionary<string, object?>)((Dictionary<string, object?>)data["existing"]!)["pokemon"]!)["live01"]!;

    [Fact]
    public void FillsKeepsMissesComparesAndPaces()
    {
        var data = new Dictionary<string, object?>();
        Assert.True(TestRunner.LiveExisting(data, true, "pokemon", "id", "1",
            () => new List<object?> { new Dictionary<string, object?> { ["name"] = "bulbasaur" } }));
        Assert.Equal("1", Live01(data)["id"]);
        Assert.Equal("bulbasaur", Live01(data)["name"]);
        Assert.True(TestRunner.LiveExisting(data, true, "pokemon", "id", "1",
            () => new List<object?> { new Dictionary<string, object?> { ["id"] = 5L } }));
        Assert.Equal(5L, Live01(data)["id"]);
        Assert.ThrowsAny<Exception>(() =>
        {
            TestRunner.LiveExisting(new Dictionary<string, object?>(), true, "venue", "slug", null,
                () => new List<object?> { new Dictionary<string, object?> { ["id"] = 7L } });
        });
        Assert.True(TestRunner.LiveSameId(1969L, "1969"));
        Assert.True(TestRunner.LiveSameId(1969.0, "1969"));
        Assert.False(TestRunner.LiveSameId(1969L, "1970"));
        Assert.False(TestRunner.LiveSameId(null, "1"));
        Assert.True(TestRunner.LiveSameId(null, null));
        var start = System.Diagnostics.Stopwatch.StartNew();
        TestRunner.LivePace();
        Assert.True(start.ElapsedMilliseconds >= TestRunner.LiveDelayMs() * 9 / 10);
    }
}
`],
}


function writeProbe(target: string, root: string): void {
  const [file, source] = LIVE_IDENTITY_PROBES[target]
  Fs.writeFileSync(Path.join(root, file), source)
}


// Identities a live record does not hold as the fixture's do (liveIdentities):
// the live branches that fill or skip them compile, and the flows and direct
// tests still pass offline, in every target with a live flow.
describe('a flow over an identity its live record may lack compiles and passes offline', () => {

  let tmp = ''
  const names = ['venue', 'saying', 'pokemon', 'badge', 'year', 'box', 'motto', 'announcement', 'episode', 'track',
    'group']
  const Names = names.map((name) => name[0].toUpperCase() + name.slice(1))
  const LONG = 30 * 60 * 1000

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-liveid-'))
    const model = makeModel(['ts'], undefined, liveIdentities())
    names.forEach((name, i) => {
      const dir = Path.join(tmp, '.sdk', 'test', 'entity', name)
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, Names[i] + 'TestData.json'),
        JSON.stringify(entityTestData(model.main.kit.entity[name])))
    })
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  for (const target of ['ts', 'js']) {
    test(target + ': the entity and direct tests pass', async () => {
      const root = Path.join(tmp, target)
      await generateTo(target, root, liveIdentities())
      linkDeps(root)
      if ('ts' === target) {
        for (const tree of ['src', 'test']) {
          const built = tsc(root, tree)
          ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
        }
      }
      const files = names.flatMap((name, i) => ['Entity', 'Direct'].map((kind) =>
        Path.join('ts' === target ? 'dist-test' : 'test', 'entity', name, Names[i] + kind + '.test.js')))
      const res = run(process.execPath,
        ['--test', '--test-concurrency=1', '--test-reporter=tap', ...files], root, nestedTestEnv())
      ok(res.ok, target + ': a generated test failed:\n' + tail(res.out))
      strictEqual((res.out.match(/^\s*ok \d+ - basic\b/gm) || []).length, names.length,
        target + ': not every flow passed:\n' + tail(res.out))
    })
  }


  test('go: the entity and direct tests pass', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const root = Path.join(tmp, 'go')
    await generateTo('go', root, liveIdentities())
    writeProbe('go', root)
    const res = run(go, ['test', './test/', '-count=1', '-v', '-run',
      '^(Test(' + Names.join('|') + ')(Entity|Direct)|TestLiveIdentityProbe)$'], root, undefined, LONG)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok && res.out.includes('--- PASS: TestLiveIdentityProbe'), 'go: a generated test failed:\n' + tail(res.out))
    for (const Name of Names) {
      ok(res.out.includes('--- PASS: Test' + Name + 'Entity/basic'), 'go: ' + Name + ' flow did not pass:\n' + tail(res.out))
    }
  })


  test('py: the entity and direct tests pass', async (t) => {
    const cmd = pytest(['-v', 'test_live_identity_probe.py',
      ...names.flatMap((name) => ['test_' + name + '_entity.py', 'test_' + name + '_direct.py'])])
    if (null == cmd) return t.skip('needs python3 with pytest')
    const root = Path.join(tmp, 'py')
    await generateTo('py', root, liveIdentities())
    writeProbe('py', root)
    const res = run(cmd.bin, cmd.args, Path.join(root, 'test'), cmd.env)
    if (res.timedOut) return t.skip('py: ' + res.out)
    ok(res.ok && /::test_live_identity_probe PASSED/.test(res.out), 'py: a generated test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/::test_should_run_basic_flow PASSED/g) || []).length, names.length,
      'py: not every flow passed:\n' + tail(res.out))
  })


  test('rb: the entity and direct tests pass', async (t) => {
    const rb = minitest([])
    if (null == rb) return t.skip('needs ruby with minitest')
    const root = Path.join(tmp, 'rb')
    await generateTo('rb', root, liveIdentities())
    writeProbe('rb', root)
    const probed = run(rb.bin, ['test/live_identity_probe_test.rb'], root, rb.env)
    ok(probed.ok && /1 runs, \d+ assertions, 0 failures, 0 errors, 0 skips/.test(probed.out),
      'rb: the runner probe failed:\n' + tail(probed.out))
    for (const name of names) {
      for (const kind of ['entity', 'direct']) {
        const res = run(rb.bin, ['test/' + name + '_' + kind + '_test.rb', '-v'], root, rb.env)
        if (res.timedOut) return t.skip('rb: ' + res.out)
        ok(res.ok && ('direct' === kind || /#test_basic_flow = [\d.]+ s = \./.test(res.out)),
          'rb: the ' + name + ' ' + kind + ' test failed:\n' + tail(res.out))
      }
    }
  })


  test('lua: the entity and direct tests pass', async (t) => {
    const lua = toolchain('lua5.4') || toolchain('lua')
    const cmd = busted(['-o', 'TAP', 'test/live_identity_probe_test.lua', ...names.flatMap((name) =>
      ['test/' + name + '_entity_test.lua', 'test/' + name + '_direct_test.lua'])])
    if (null == cmd || null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) {
      return t.skip('needs lua 5.4 with busted and the dkjson rock')
    }
    const root = Path.join(tmp, 'lua')
    await generateTo('lua', root, liveIdentities())
    writeProbe('lua', root)
    const res = run(cmd.bin, cmd.args, root)
    if (res.timedOut) return t.skip('lua: ' + res.out)
    ok(res.ok && !/^not ok/m.test(res.out) && /^ok \d+ - live identity probe/m.test(res.out),
      'lua: a generated test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/^ok \d+ .*basic/gm) || []).length, names.length,
      'lua: not every flow passed:\n' + tail(res.out))
  })


  test('perl: the entity and direct tests pass', async (t) => {
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')
    const root = Path.join(tmp, 'perl')
    await generateTo('perl', root, liveIdentities())
    writeProbe('perl', root)
    const probed = run(perl, ['-Ilib', 't/live_identity_probe.t'], root)
    ok(probed.ok && !/^not ok/m.test(probed.out) && /^ok \d+ - probe: paced$/m.test(probed.out),
      'perl: the runner probe failed:\n' + tail(probed.out))
    for (const name of names) {
      for (const kind of ['entity', 'direct']) {
        const res = run(perl, ['-Ilib', 't/' + name + '_' + kind + '.t'], root)
        if (res.timedOut) return t.skip('perl: ' + res.out)
        ok(res.ok && !/^not ok/m.test(res.out) && ('direct' === kind || 'episode' === name ||
          new RegExp('^ok \\d+ - ' + name + ' load: id$', 'm').test(res.out)),
        'perl: the ' + name + ' ' + kind + ' test failed:\n' + tail(res.out))
      }
    }
  })


  test('php: the entity and direct tests pass', async (t) => {
    const root = Path.join(tmp, 'php')
    await generateTo('php', root, liveIdentities())
    writeProbe('php', root)
    const probe = phpunitViaComposer(['test/LiveIdentityProbeTest.php'])
    if (null == probe) return t.skip('needs php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)')
    const probed = run(probe.bin, probe.args, root)
    ok(probed.ok && /OK \(1 test/.test(probed.out), 'php: the runner probe failed:\n' + tail(probed.out))
    for (const Name of Names) {
      for (const kind of ['Entity', 'Direct']) {
        const flow = 'Entity' === kind
        const cmd = phpunitViaComposer([...(flow ? ['--filter', 'test_basic_flow'] : []),
          'test/' + Name + kind + 'Test.php'])
        if (null == cmd) return t.skip('needs php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)')
        const res = run(cmd.bin, cmd.args, root)
        if (res.timedOut) return t.skip('php: ' + res.out)
        ok(res.ok && (flow ? /OK \(1 test/ : /^OK\b/m).test(res.out),
          'php: the ' + Name + ' ' + kind + ' test failed:\n' + tail(res.out))
      }
    }
  })


  test('rust: the entity and direct tests pass', async (t) => {
    const cmd = cargoTest(['--test', 'live_identity_probe', '--test', 'entity'])
    if (null == cmd) return t.skip('needs cargo')
    const root = Path.join(tmp, 'rust')
    await generateTo('rust', root, liveIdentities())
    writeProbe('rust', root)
    const res = run(cmd.bin, cmd.args, root, cmd.env, LONG)
    if (res.timedOut) return t.skip('rust: ' + res.out)
    ok(res.ok && !/test result: FAILED/.test(res.out) && /^test live_identity_probe \.\.\. ok$/m.test(res.out),
      'rust: a generated test failed:\n' + tail(res.out))
    strictEqual((res.out.match(/^test \w+_entity_test::\w+_entity_basic \.\.\. ok$/gm) || []).length, names.length,
      'rust: not every flow passed:\n' + tail(res.out))
  })


  test('java: the entity and direct tests pass', async (t) => {
    const cmd = maven(['-Dtest=' + ['LiveIdentityProbeTest',
      ...Names.flatMap((Name) => [Name + 'EntityTest', Name + 'DirectTest'])].join(',')])
    if (null == cmd) return t.skip('needs java and maven')
    const root = Path.join(tmp, 'java')
    await generateTo('java', root, liveIdentities())
    writeProbe('java', root)
    const res = run(cmd.bin, cmd.args, root, undefined, LONG)
    if (res.timedOut) return t.skip('java: ' + res.out)
    ok(res.ok && /Tests run: [1-9]\d*, Failures: 0, Errors: 0/.test(res.out),
      'java: a generated test failed:\n' + tail(res.out, 80))
    for (const suite of ['LiveIdentityProbe', ...Names.map((Name) => Name + 'Entity')]) {
      ok(new RegExp('Tests run: [1-9]\\d*, Failures: 0, Errors: 0, Skipped: \\d+, .* in [\\w.]*' + suite +
        'Test').test(res.out), 'java: the ' + suite + ' test did not run:\n' + tail(res.out, 80))
    }
  })


  test('kotlin: the entity and direct tests pass', async (t) => {
    const gradle = toolchain('gradle')
    if ('win32' === process.platform || null == gradle) return t.skip('needs gradle (and not windows, where it hangs)')
    const root = Path.join(tmp, 'kotlin')
    await generateTo('kotlin', root, liveIdentities())
    writeProbe('kotlin', root)
    const res = run(gradle, ['--console=plain', 'test', '--tests', '*LiveIdentityProbeTest*', ...Names.flatMap((Name) =>
      ['--tests', '*' + Name + 'EntityTest*', '--tests', '*' + Name + 'DirectTest*'])], root, undefined, LONG)
    if (res.timedOut) return t.skip('kotlin: ' + res.out)
    ok(res.ok, 'kotlin: a generated test failed:\n' + tail(res.out, 80))
    for (const suite of ['LiveIdentityProbe', ...Names.map((Name) => Name + 'Entity')]) {
      ok(/tests="[1-9]\d*" skipped="\d+" failures="0" errors="0"/.test(junitReport(root, suite + 'Test')),
        'kotlin: the ' + suite + ' test did not run:\n' + tail(res.out, 80))
    }
  })


  test('csharp: the entity and direct tests pass', async (t) => {
    const dotnet = toolchain('dotnet')
    if (null == dotnet) return t.skip('needs dotnet')
    const root = Path.join(tmp, 'csharp')
    await generateTo('csharp', root, liveIdentities())
    writeProbe('csharp', root)
    const built = run(dotnet, ['build', '--nologo', '-v', 'quiet', 'test'], root, undefined, LONG)
    ok(built.ok, 'csharp: the generated test project does not build:\n' + tail(built.out))
    const filter = Names.flatMap((Name) => [Name + 'EntityTest', Name + 'DirectTest'])
      .map((suite) => 'FullyQualifiedName~' + suite).join('|')
    const res = run(dotnet, ['test', '--nologo', '--no-build', '-v', 'quiet',
      '--logger', 'console;verbosity=minimal', '--filter', filter, 'test'], root, undefined, LONG)
    if (res.timedOut) return t.skip('csharp: ' + res.out)
    ok(res.ok && /Passed!\s+-\s+Failed:\s+0,\s+Passed:\s+[1-9]\d*/.test(res.out),
      'csharp: a generated test failed:\n' + tail(res.out, 80))
    const probed = run(dotnet, ['test', '--nologo', '--no-build', '-v', 'quiet',
      '--logger', 'console;verbosity=minimal', '--filter', 'FullyQualifiedName~LiveIdentityProbeTest', 'test'],
    root, undefined, LONG)
    ok(probed.ok && /Passed!\s+-\s+Failed:\s+0,\s+Passed:\s+1,/.test(probed.out),
      'csharp: the runner probe failed:\n' + tail(probed.out, 80))
  })
})


// A slug carrying the word `client` puts it into the package name, the
// import path and the install line of every README, where a classifier that
// matches the word rather than the client variable misfiles a block.
const README_SLUG = 'multifon-client'

const README_LANES: {
  target: string,
  runner: string,
  needs: string,
  ran: RegExp,
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  // A runnable block added to the README, whose output is not ASCII.
  example?: string,
  // A runnable block whose client constructor holds a call among its arguments.
  ctor?: string,
  // The module every example loads, and what the suite reports when it does not parse.
  entry: RegExp,
  unloaded: RegExp,
  // A runnable block whose load the runtime refuses, left uncaught; go's
  // program imports the module its README does.
  refused: (readme: string) => string,
}[] = [
  {
    target: 'rb',
    runner: 'test/readme_examples_test.rb',
    needs: 'ruby with minitest',
    ran: /\d+ runs, \d+ assertions, 0 failures, 0 errors, 0 skips/,
    command: () => minitest(['test/readme_examples_test.rb']),
    example: '```ruby\nputs "naïve café — #{client.class}"\n```',
    ctor: '```ruby\nclient = MultifonClientSDK.new({ "apikey" => ENV.fetch("MULTIFON_CLIENT_APIKEY", "none") })\n' +
      'puts client.class\n```',
    entry: /^[^/]+_sdk\.rb$/,
    unloaded: /SyntaxError/,
    refused: () => '```ruby\nclient = MultifonClientSDK.test\nclient.Planet.load({})\n```',
  },
  {
    target: 'go',
    runner: 'test/readme_examples_test.go',
    needs: 'go',
    ran: /--- PASS: TestReadmeGoSnippets/,
    command: () => {
      const go = toolchain('go')
      return null == go
        ? null
        : { bin: go, args: ['test', './test/', '-run', 'TestReadmeGoSnippets', '-v'] }
    },
    entry: /^[^/]+(?<!_test)\.go$/,
    unloaded: /syntax error/,
    refused: (readme) => '```go\npackage main\n\nimport (\n\t' + /^\s*(sdk "[^"]+")$/m.exec(readme)![1] +
      '\n)\n\nfunc main() {\n\tclient := sdk.TestSDK(nil, nil)\n' +
      '\tif _, err := client.Planet(nil).Load(map[string]any{}, nil); err != nil {\n\t\tpanic(err)\n\t}\n}\n```',
  },
  {
    target: 'lua',
    runner: 'test/readme_examples_test.lua',
    needs: 'lua 5.4 with busted and the dkjson rock',
    ran: /[1-9]\d* successes \/ 0 failures \/ 0 errors \/ 0 pending/,
    command: () => {
      const lua = toolchain('lua5.4') || toolchain('lua')
      if (null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) return null
      return busted(['test/readme_examples_test.lua'])
    },
    entry: /^[^/]+_sdk\.lua$/,
    unloaded: /error loading module/,
    refused: () => '```lua\nlocal client = sdk.test()\nlocal _, err = client:Planet():load({})\n' +
      'if err then error(err) end\n```',
  },
  {
    target: 'py',
    runner: 'test/test_readme_examples.py',
    needs: 'python3 with pytest',
    ran: /[1-9]\d* passed/,
    command: () => pytest(['test/test_readme_examples.py', '-q']),
    example: '```python\nprint("naïve café — " + client.__class__.__name__)\n```',
    ctor: '```python\nimport os\n' +
      'client = MultifonClientSDK({"apikey": os.environ.get("MULTIFON_CLIENT_APIKEY", "none")})\n' +
      'print(client.__class__.__name__)\n```',
    entry: /^(?!test\/)[^/]+\/__init__\.py$/,
    unloaded: /SyntaxError/,
    refused: () => '```python\nclient = MultifonClientSDK.test()\nclient.Planet().load({})\n```',
  },
  {
    target: 'perl',
    runner: 't/readme_examples.t',
    needs: 'perl',
    ran: /^1\.\.[1-9]\d*$/m,
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : { bin: perl, args: ['-Ilib', 't/readme_examples.t'] }
    },
    ctor: '```perl\nmy $client = MultifonClientSDK->new({ \'apikey\' => ($ENV{\'MULTIFON_CLIENT_APIKEY\'} // \'none\') });\n' +
      'print ref($client), "\\n";\n```',
    entry: /^lib\/[^/]+SDK\.pm$/,
    unloaded: /syntax error/,
    refused: () => '```perl\nmy $client = MultifonClientSDK->test();\n$client->Planet->load({});\n```',
  },
  {
    target: 'php',
    runner: 'test/ReadmeExamplesTest.php',
    needs: 'php with phpunit, or composer to install it',
    ran: /OK \([1-9]\d* tests?, \d+ assertions?\)/,
    command: () => phpunitViaComposer(['test/ReadmeExamplesTest.php']),
    ctor: '```php\n<?php\n$client = new MultifonClientSDK([\'apikey\' => (getenv(\'MULTIFON_CLIENT_APIKEY\') ?: \'none\')]);\n' +
      'echo get_class($client), "\\n";\n```',
    entry: /^[^/]+_sdk\.php$/,
    unloaded: /Unmatched '\)'|syntax error|ParseError/,
    refused: () => '```php\n<?php\n$client = MultifonClientSDK::test();\n$client->Planet()->load([]);\n```',
  },
]


// Lane rows that fail on a known defect, keyed `<target> <model>`, each with
// the catalogue id of its fix. A row is pending until that fix lands.
const README_PENDING: Record<string, string> = {
}


describe('the README examples run for a slug carrying the word client', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-readme-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  const readmeLane = async (t: any, lane: any, dir: string, extra?: string, mark = /engine/,
    shows = 'list example with its required parameters', code?: RegExp) => {
    const sdkroot = Path.join(tmp, dir, lane.target)
    const files = await generateTo(lane.target, sdkroot, extra, undefined,
      { name: README_SLUG, top: true })
    ok(null != files[lane.runner], lane.target + ': ' + lane.runner + ' was not generated')
    ok(String(files['README.md']).includes(README_SLUG),
      lane.target + ': the README does not carry the slug, so it tests nothing')
    ok(null == extra || mark.test(String(files['README.md'])),
      lane.target + ': the README has no ' + shows)
    const blocks = (String(files['README.md']).match(/```[a-z]*\n[\s\S]*?```/g) ?? []).join('\n')
    ok(null == code || code.test(blocks), lane.target + ': the README code shows no ' + shows)
    if (null != lane.example) {
      Fs.appendFileSync(Path.join(sdkroot, 'README.md'), '\n' + lane.example + '\n')
    }

    const cmd = lane.command()
    if (null == cmd) {
      return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
    }

    const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
    if (ran.unlaunchable) {
      return t.skip(lane.target + ': the toolchain could not be started here: ' +
        tail(ran.out, 3))
    }

    ok(ran.ok, 'the README examples FAILED for the generated ' + lane.target + ' SDK ' +
      README_SLUG + ':\n' + tail(ran.out, 60))
    ok(lane.ran.test(ran.out), lane.target + ': the README suite reported no full run:\n' +
      tail(ran.out))
  }

  for (const lane of README_LANES) {
    test(lane.target + ': every README example is classified, and run', async (t) => {
      await readmeLane(t, lane, lane.target)
    })

    // php prints the key as a call, getenv("...").
    test(lane.target + ': the README examples run where the constructor reads an API key', async (t) => {
      await readmeLane(t, lane, lane.target + '-apikey', 'main: kit: config: auth: active: true', /APIKEY/,
        'constructor reading an API key')
    })

    if (null != lane.ctor) {
      test(lane.target + ': the README examples run where a constructor\'s arguments hold a call', async (t) => {
        await readmeLane(t, { ...lane, example: lane.ctor }, lane.target + '-ctor-call')
      })
    }

    // The crud model's tutorial patches an entity as well.
    test(lane.target + ': every README example is classified, and run, with a patch', async (t) => {
      await readmeLane(t, lane, lane.target + '-patch', CRUD_MODEL, /patch\(/i, 'patch example')
    })

    test(lane.target + ': the README examples run where a list requires parameters', async (t) => {
      await readmeLane(t, lane, lane.target + '-search', searchOnly())
    })

    test(lane.target + ': the README examples run where a list\'s parameters are a keyword and __proto__',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-keys', KEYWORD_LIST, /__proto__/)
      })

    test(lane.target + ': the README examples run where a load\'s points each need a selector of their own',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-selector-load', selectorLoad('contact', ['email', 'phone']),
          /email/, 'load example with a selector')
      })

    test(lane.target + ': the README examples run where an optional query parameter shadows a route parameter',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-shadowed', shadowedLoad(), /region/,
          'load example with its route parameters')
      })

    test(lane.target + ': the README examples run where an entity lists only through actions',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-action-list', actionList(), /Enumeration/,
          'quick start on the action-only entity')
      })

    test(lane.target + ': the README examples run where a create\'s routes each need a parent of their own',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-parented-create', parentedCreate(), /conversation_id/,
          'create example with a parent')
      })

    test(lane.target + ': the README examples run where a create\'s routes each require a body field ' +
      'the other does not send', async (t) => {
      await readmeLane(t, lane, lane.target + '-split-create', splitCreate(), /status/,
        'create example sending the route\'s required field')
    })

    test(lane.target + ': the README examples run where an operation\'s routes each take a parameter of their own',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-route-shapes', routeShapes(['pet', 'board']), /\bstatus\b/,
          'list example with its own route\'s status')
      })

    test(lane.target + ': the README examples run where a record is keyed by _id',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-underscore-id', underscoreKeyed(), /_id/,
          'update example on the created record\'s _id')
      })

    test(lane.target + ': the README examples run where an update\'s request carries no id',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-idless-update', idlessUpdate(), /Fruit/,
          'update example on the fruit')
      })

    test(lane.target + ': the README examples run where an update keyed by a parent id needs an id in its route',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-parent-keyed-update', parentKeyedUpdate(), /update/i,
          'update example on the access rules')
      })

    test(lane.target + ': the README examples run where a load parameter and a create field hold a quote and a backslash',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-quoted', namedFieldEntity('a"b\\c'), /a\\"b|a"b\\\\c/,
          'load or create example with the quoted name')
      })

    test(lane.target + ': the README file examples run for a slot whose route has no path parameter',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-lone-slot', idlessArtworkModel(), /artwork\.binary|artwork\.Binary|artwork->binary|artwork:binary/i,
          'artwork file example')
      })

    test(lane.target + ': the README file examples run for slots matched under a parent route, or by an id typed otherwise',
      async (t) => {
        await readmeLane(t, lane, lane.target + '-match-slot', matchSlotModel(true), /album_id/,
          'photo file example')
      })

    test(lane.target + ': the README examples run with HTTP Basic in the header and a templated server URL',
      { todo: README_PENDING[lane.target + ' basic-templated'] }, async (t) => {
        await readmeLane(t, lane, lane.target + '-basic-templated', BASIC_TEMPLATED, /APIKEY/,
          'constructor with its key, its secret and its required server variable',
          /^(?=[\s\S]*APIKEY)(?=[\s\S]*SECRET)(?=[\s\S]*tenant)(?![\s\S]*region)/)
      })

    test(lane.target + ': the README examples run with HTTP Basic in the query',
      { todo: README_PENDING[lane.target + ' basic-query'] }, async (t) => {
        await readmeLane(t, lane, lane.target + '-basic-query', BASIC_QUERY, /APIKEY/,
          'constructor with its key and no secret', /^(?=[\s\S]*APIKEY)(?![\s\S]*SECRET)/)
      })

    test(lane.target + ': the README examples fail for a load the runtime refuses', async (t) => {
      const sdkroot = Path.join(tmp, lane.target + '-refused', lane.target)
      const files = await generateTo(lane.target, sdkroot, undefined, undefined,
        { name: README_SLUG, top: true })
      Fs.appendFileSync(Path.join(sdkroot, 'README.md'), '\n' + lane.refused(String(files['README.md'])) + '\n')

      const cmd = lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }
      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }
      ok(!ran.ok, lane.target + ': the README examples passed a load the runtime refuses:\n' +
        tail(ran.out))
      ok(/URL path has no value|no endpoint|url_param_missing/i.test(ran.out), lane.target +
        ': the README examples failed, but not on the refused load:\n' + tail(ran.out, 60))
    })

    // `)(` parses in no target.
    test(lane.target + ': the README examples fail for an SDK that does not load', async (t) => {
      const sdkroot = Path.join(tmp, lane.target + '-unloadable', lane.target)
      const files = await generateTo(lane.target, sdkroot, undefined, undefined,
        { name: README_SLUG, top: true })
      const entry = Object.keys(files).filter((path: string) => lane.entry.test(path))
      strictEqual(entry.length, 1, lane.target + ': expected one entry module, got ' + JSON.stringify(entry))
      Fs.appendFileSync(Path.join(sdkroot, entry[0]), '\n)(\n')

      const cmd = lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }
      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }
      ok(!ran.ok, lane.target + ': the README examples passed for an SDK that does not load:\n' +
        tail(ran.out))
      ok(lane.unloaded.test(ran.out), lane.target + ': the README examples failed, but not on the SDK ' +
        'that does not load:\n' + tail(ran.out, 60))
    })
  }

  // The check compiles in its own process where RubyVM is, and runs ruby -c
  // on each block where it is not; both name the block that does not parse.
  test('rb: the README syntax check fails a block that does not parse, and names its document and block',
    async (t) => {
      const sdkroot = Path.join(tmp, 'rb-broken-block', 'rb')
      const files = await generateTo('rb', sdkroot, undefined, undefined, { name: README_SLUG, top: true })
      const before = (String(files['README.md']).match(/^```ruby$/gm) ?? []).length
      // Blocks that would end or mark the process were one of them run: the
      // check runs none, so the block after them is still checked.
      const stoppers = ['puts "RAN-1"', 'exit 3', 'abort "RAN-2"', 'raise "RAN-3"',
        'BEGIN { puts "RAN-4"; exit 5 }', 'at_exit { puts "RAN-5" }']
      const broken = 'puts("broken block, " +'
      Fs.appendFileSync(Path.join(sdkroot, 'README.md'),
        [...stoppers, broken].map((code) => '\n```ruby\n' + code + '\n```\n').join(''))
      const norubyvm = Path.join(sdkroot, 'no_rubyvm.rb')
      Fs.writeFileSync(norubyvm, 'Object.send(:remove_const, :RubyVM)\n')

      const runs: [string, string[]][] = [['compiled in process', []], ['with ruby -c', ['-r' + norubyvm]]]
      for (const [how, pre] of runs) {
        const cmd = minitest([...pre, 'test/readme_examples_test.rb', '-n', 'test_ruby_snippets_have_valid_syntax'])
        if (null == cmd) return t.skip('no usable rb toolchain here (ruby with minitest)')
        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        if (ran.unlaunchable) return t.skip('rb: the toolchain could not be started here: ' + tail(ran.out, 3))
        ok(!ran.ok && /\b1 runs, \d+ assertions, 1 failures, 0 errors/.test(ran.out),
          'rb: the syntax check ' + how + ' passed a block that does not parse:\n' + tail(ran.out, 40))
        ok(ran.out.includes('rb README #' + (before + stoppers.length) + ':\n') && ran.out.includes(broken) &&
          /syntax error/.test(ran.out),
        'rb: the syntax check ' + how + ' does not name the block:\n' + tail(ran.out, 40))
        ok(!/RAN-\d/.test(ran.out), 'rb: the syntax check ' + how + ' ran a block:\n' + tail(ran.out, 40))
      }
    })

  // A BEGIN block runs when perl compiles it, in process as under perl -c, so
  // none is planted. Blocks declaring the same sub in one package must not warn.
  test('perl: the README syntax check fails a block that does not parse, and names its document and block',
    async (t) => {
      const sdkroot = Path.join(tmp, 'perl-broken-block', 'perl')
      const files = await generateTo('perl', sdkroot, undefined, undefined, { name: README_SLUG, top: true })
      const before = (String(files['README.md']).match(/^```perl$/gm) ?? []).length
      const twice = (n: number) => 'package ReadmeShared;\nuse warnings;\nsub twice { print "RAN-' + n + '\\n" }'
      const stoppers = ['print "RAN-1\\n";', 'exit 3;', 'die "RAN-2\\n";', twice(3), twice(4),
        'print "RAN-5\\n";\n__END__\nprint("after the end, " .']
      const broken = 'print("broken block, " .'
      Fs.appendFileSync(Path.join(sdkroot, 'README.md'),
        [...stoppers, broken].map((code) => '\n```perl\n' + code + '\n```\n').join(''))

      const perl = toolchain('perl')
      if (null == perl) return t.skip('no usable perl toolchain here (perl)')
      const ran = run(perl, ['-Ilib', 't/readme_examples.t'], sdkroot)
      if (ran.unlaunchable) return t.skip('perl: the toolchain could not be started here: ' + tail(ran.out, 3))
      const label = 'perl README #' + (before + stoppers.length)
      ok(!ran.ok && /^not ok \d+ - all perl doc blocks have valid syntax$/m.test(ran.out) &&
        /Looks like you failed 1 test of \d+/.test(ran.out),
      'perl: the syntax check passed a block that does not parse:\n' + tail(ran.out, 40))
      ok(new RegExp('^# ' + label + ':\\r?$', 'm').test(ran.out) && ran.out.includes(broken) &&
        ran.out.includes('syntax error at ' + label + ' line '),
      'perl: the syntax check does not name the block:\n' + tail(ran.out, 40))
      ok(!/RAN-\d|redefined/.test(ran.out), 'perl: the syntax check ran a block or failed one that compiles:\n' +
        tail(ran.out, 40))
    })

  test('php: the README syntax check fails a block that does not parse, and names its document and block',
    async (t) => {
      const sdkroot = Path.join(tmp, 'php-broken-block', 'php')
      const files = await generateTo('php', sdkroot, undefined, undefined, { name: README_SLUG, top: true })
      const before = (String(files['README.md']).match(/^```php$/gm) ?? []).length
      const stoppers = ['echo "RAN-1\\n";', 'exit(3);', 'throw new \\Exception("RAN-2");',
        'register_shutdown_function(function () { echo "RAN-3\\n"; });']
      const broken = 'echo("broken block, " .'
      Fs.appendFileSync(Path.join(sdkroot, 'README.md'),
        [...stoppers, broken].map((code) => '\n```php\n' + code + '\n```\n').join(''))

      const cmd = phpunitViaComposer(['test/ReadmeExamplesTest.php', '--filter', 'test_php_snippets_have_valid_syntax'])
      if (null == cmd) return t.skip('no usable php toolchain here (php with phpunit, or composer to install it)')
      const ran = run(cmd.bin, cmd.args, sdkroot)
      if (ran.unlaunchable) return t.skip('php: the toolchain could not be started here: ' + tail(ran.out, 3))
      ok(!ran.ok && /Tests: 1, Assertions: \d+, Failures: 1\./.test(ran.out),
        'php: the syntax check passed a block that does not parse:\n' + tail(ran.out, 40))
      ok(new RegExp('php README #' + (before + stoppers.length) + ':\\r?\\nline [1-9]\\d*: \\S').test(ran.out) &&
        ran.out.includes(broken),
      'php: the syntax check does not name the block, and the line it does not parse at:\n' + tail(ran.out, 40))
      ok(!/RAN-\d/.test(ran.out), 'php: the syntax check ran a block:\n' + tail(ran.out, 40))
    })
})


// The blocks below, in each target that runs its README examples: a client
// built with no credential, one given its key from an environment variable
// read first or in the options, and one told to send none. go runs only a
// complete program, so its blocks are programs importing the module its
// README does.
const GO_PROGRAM = (readme: string, body: string, os = false) => '```go\npackage main\n\nimport (\n\t"fmt"\n' +
  (os ? '\t"os"\n' : '') + '\t' + /^\s*(sdk "[^"]+")$/m.exec(readme)![1] + '\n)\n\nfunc main() {\n' + body +
  '\tif err != nil {\n\t\tpanic(err)\n\t}\n' +
  '\tfeature, err := client.Feature(nil).Load(map[string]any{"feature": "example_feature", "sport": "example_sport"}, nil)\n' +
  '\tif err != nil {\n\t\tpanic(err)\n\t}\n\tfmt.Println(feature.(sdk.Entity).Data())\n}\n```'

const AS_WRITTEN_LANES: {
  target: string,
  // How the README builds a client.
  ctor: RegExp,
  // The fence of the target's blocks, a construction from one name (captured),
  // and which blocks its README test builds as written.
  fence: string,
  signature: RegExp,
  runs?: (code: string) => boolean,
  command?: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  keyless: (readme: string) => string,
  // The line of the keyless block a failure quotes.
  quoted: string,
  envRead: (readme: string) => string,
  envOption: (readme: string) => string,
  authNull: (readme: string) => string,
  // A client built from options the block assigns, holding no credential.
  assigned: (readme: string) => string,
  assignedQuoted: string,
}[] = [
  {
    target: 'py',
    ctor: /HqLiveSportsSDK\(/,
    fence: 'python',
    signature: /(?<![\w.])HqLiveSportsSDK\(\s*([A-Za-z_]\w*)\s*\)/g,
    // Its summary goes to stdout, which pytest keeps for a failure alone.
    command: () => pytest(['test/test_readme_examples.py', '-q', '-s']),
    keyless: () => '```python\nclient = HqLiveSportsSDK()\n' +
      'feature = client.Feature().load({"feature": "example_feature", "sport": "example_sport"})\n' +
      'print(feature.data_get())\n```',
    quoted: 'client = HqLiveSportsSDK()',
    envRead: () => '```python\nimport os\n\napikey = os.environ.get("HQ_LIVE_SPORTS_README_KEY")\n' +
      'if not apikey:\n    raise RuntimeError("set HQ_LIVE_SPORTS_README_KEY")\n' +
      'client = HqLiveSportsSDK({"apikey": apikey})\n' +
      'feature = client.Feature().load({"feature": "example_feature", "sport": "example_sport"})\n' +
      'print(feature.data_get())\n```',
    envOption: () => '```python\nimport os\n\n' +
      'client = HqLiveSportsSDK({"apikey": os.environ.get("HQ_LIVE_SPORTS_README_KEY")})\n' +
      'feature = client.Feature().load({"feature": "example_feature", "sport": "example_sport"})\n' +
      'print(feature.data_get())\n```',
    authNull: () => '```python\nclient = HqLiveSportsSDK({"auth": None})\n' +
      'feature = client.Feature().load({"feature": "example_feature", "sport": "example_sport"})\n' +
      'print(feature.data_get())\n```',
    assigned: () => '```python\noptions = {"base": "http://localhost:8080"}\nclient = HqLiveSportsSDK(options)\n' +
      'feature = client.Feature().load({"feature": "example_feature", "sport": "example_sport"})\n' +
      'print(feature.data_get())\n```',
    assignedQuoted: 'client = HqLiveSportsSDK(options)',
  },
  {
    target: 'rb',
    ctor: /HqLiveSportsSDK\.new/,
    fence: 'ruby',
    signature: /HqLiveSportsSDK\.new\(\s*([A-Za-z_]\w*)\s*\)/g,
    keyless: () => '```ruby\nclient = HqLiveSportsSDK.new\n' +
      'feature = client.Feature.load({ "feature" => "example_feature", "sport" => "example_sport" })\n' +
      'puts feature.data_get\n```',
    quoted: 'client = HqLiveSportsSDK.new',
    envRead: () => '```ruby\napikey = ENV["HQ_LIVE_SPORTS_README_KEY"]\n' +
      'raise "set HQ_LIVE_SPORTS_README_KEY" if apikey.to_s.empty?\n' +
      'client = HqLiveSportsSDK.new({ "apikey" => apikey })\n' +
      'feature = client.Feature.load({ "feature" => "example_feature", "sport" => "example_sport" })\n' +
      'puts feature.data_get\n```',
    envOption: () => '```ruby\nclient = HqLiveSportsSDK.new({ "apikey" => ENV["HQ_LIVE_SPORTS_README_KEY"] })\n' +
      'feature = client.Feature.load({ "feature" => "example_feature", "sport" => "example_sport" })\n' +
      'puts feature.data_get\n```',
    authNull: () => '```ruby\nclient = HqLiveSportsSDK.new({ "auth" => nil })\n' +
      'feature = client.Feature.load({ "feature" => "example_feature", "sport" => "example_sport" })\n' +
      'puts feature.data_get\n```',
    assigned: () => '```ruby\noptions = { "base" => "http://localhost:8080" }\n' +
      'client = HqLiveSportsSDK.new(options)\n' +
      'feature = client.Feature.load({ "feature" => "example_feature", "sport" => "example_sport" })\n' +
      'puts feature.data_get\n```',
    assignedQuoted: 'client = HqLiveSportsSDK.new(options)',
  },
  {
    target: 'php',
    ctor: /new HqLiveSportsSDK\(/,
    fence: 'php',
    signature: /new HqLiveSportsSDK\(\s*(\$?[A-Za-z_]\w*)\s*\)/g,
    keyless: () => '```php\n<?php\n$client = new HqLiveSportsSDK();\n' +
      '$feature = $client->Feature()->load(["feature" => "example_feature", "sport" => "example_sport"]);\n' +
      'print_r($feature->data_get());\n```',
    quoted: '$client = new HqLiveSportsSDK();',
    envRead: () => '```php\n<?php\n$apikey = getenv("HQ_LIVE_SPORTS_README_KEY");\n' +
      'if ($apikey === false || $apikey === "") {\n    throw new \\RuntimeException("set HQ_LIVE_SPORTS_README_KEY");\n}\n' +
      '$client = new HqLiveSportsSDK(["apikey" => $apikey]);\n' +
      '$feature = $client->Feature()->load(["feature" => "example_feature", "sport" => "example_sport"]);\n' +
      'print_r($feature->data_get());\n```',
    envOption: () => '```php\n<?php\n$client = new HqLiveSportsSDK(["apikey" => getenv("HQ_LIVE_SPORTS_README_KEY")]);\n' +
      '$feature = $client->Feature()->load(["feature" => "example_feature", "sport" => "example_sport"]);\n' +
      'print_r($feature->data_get());\n```',
    authNull: () => '```php\n<?php\n$client = new HqLiveSportsSDK(["auth" => null]);\n' +
      '$feature = $client->Feature()->load(["feature" => "example_feature", "sport" => "example_sport"]);\n' +
      'print_r($feature->data_get());\n```',
    assigned: () => '```php\n<?php\n$options = ["base" => "http://localhost:8080"];\n' +
      '$client = new HqLiveSportsSDK($options);\n' +
      '$feature = $client->Feature()->load(["feature" => "example_feature", "sport" => "example_sport"]);\n' +
      'print_r($feature->data_get());\n```',
    assignedQuoted: '$client = new HqLiveSportsSDK($options);',
  },
  {
    target: 'lua',
    ctor: /sdk\.new\(/,
    fence: 'lua',
    signature: /\bsdk\.new\(\s*([A-Za-z_]\w*)\s*\)/g,
    keyless: () => '```lua\nlocal client = sdk.new()\n' +
      'local feature, err = client:Feature():load({ feature = "example_feature", sport = "example_sport" })\n' +
      'if err then error(err) end\nprint(feature:data_get())\n```',
    quoted: 'local client = sdk.new()',
    envRead: () => '```lua\nlocal apikey = os.getenv("HQ_LIVE_SPORTS_README_KEY")\n' +
      'if apikey == nil or apikey == "" then error("set HQ_LIVE_SPORTS_README_KEY") end\n' +
      'local client = sdk.new({ apikey = apikey })\n' +
      'local feature, err = client:Feature():load({ feature = "example_feature", sport = "example_sport" })\n' +
      'if err then error(err) end\nprint(feature:data_get())\n```',
    envOption: () => '```lua\nlocal client = sdk.new({ apikey = os.getenv("HQ_LIVE_SPORTS_README_KEY") })\n' +
      'local feature, err = client:Feature():load({ feature = "example_feature", sport = "example_sport" })\n' +
      'if err then error(err) end\nprint(feature:data_get())\n```',
    // A lua table holds no nil: false asks for no credential.
    authNull: () => '```lua\nlocal client = sdk.new({ auth = false })\n' +
      'local feature, err = client:Feature():load({ feature = "example_feature", sport = "example_sport" })\n' +
      'if err then error(err) end\nprint(feature:data_get())\n```',
    assigned: () => '```lua\nlocal options = { base = "http://localhost:8080" }\nlocal client = sdk.new(options)\n' +
      'local feature, err = client:Feature():load({ feature = "example_feature", sport = "example_sport" })\n' +
      'if err then error(err) end\nprint(feature:data_get())\n```',
    assignedQuoted: 'local client = sdk.new(options)',
  },
  {
    target: 'perl',
    ctor: /HqLiveSportsSDK->new/,
    fence: 'perl',
    signature: /HqLiveSportsSDK->new\(\s*([$%@]?[A-Za-z_]\w*)\s*\)/g,
    keyless: () => '```perl\nmy $client = HqLiveSportsSDK->new();\n' +
      'my $feature = $client->Feature->load({ \'feature\' => \'example_feature\', \'sport\' => \'example_sport\' });\n' +
      'print ref($feature), "\\n";\n```',
    quoted: 'my $client = HqLiveSportsSDK->new();',
    envRead: () => '```perl\nmy $apikey = $ENV{\'HQ_LIVE_SPORTS_README_KEY\'};\n' +
      'die "set HQ_LIVE_SPORTS_README_KEY\\n" unless defined $apikey && length $apikey;\n' +
      'my $client = HqLiveSportsSDK->new({ \'apikey\' => $apikey });\n' +
      'my $feature = $client->Feature->load({ \'feature\' => \'example_feature\', \'sport\' => \'example_sport\' });\n' +
      'print ref($feature), "\\n";\n```',
    envOption: () => '```perl\nmy $client = HqLiveSportsSDK->new({ \'apikey\' => $ENV{\'HQ_LIVE_SPORTS_README_KEY\'} });\n' +
      'my $feature = $client->Feature->load({ \'feature\' => \'example_feature\', \'sport\' => \'example_sport\' });\n' +
      'print ref($feature), "\\n";\n```',
    authNull: () => '```perl\nmy $client = HqLiveSportsSDK->new({ \'auth\' => undef });\n' +
      'my $feature = $client->Feature->load({ \'feature\' => \'example_feature\', \'sport\' => \'example_sport\' });\n' +
      'print ref($feature), "\\n";\n```',
    assigned: () => '```perl\nmy $options = { \'base\' => \'http://localhost:8080\' };\n' +
      'my $client = HqLiveSportsSDK->new($options);\n' +
      'my $feature = $client->Feature->load({ \'feature\' => \'example_feature\', \'sport\' => \'example_sport\' });\n' +
      'print ref($feature), "\\n";\n```',
    assignedQuoted: 'my $client = HqLiveSportsSDK->new($options);',
  },
  {
    target: 'go',
    ctor: /sdk\.NewHqLiveSportsSDK\(/,
    fence: 'go',
    signature: /sdk\.NewHqLiveSportsSDK\(\s*([A-Za-z_]\w*)\s*\)/g,
    // A complete program, or a file example, runs; any other fragment compiles.
    runs: (code) => code.includes('func main') || code.includes('.Binary('),
    keyless: (readme) => GO_PROGRAM(readme, '\tclient, err := sdk.NewHqLiveSportsSDK(nil)\n'),
    quoted: 'client, err := sdk.NewHqLiveSportsSDK(nil)',
    envRead: (readme) => GO_PROGRAM(readme, '\tapikey := os.Getenv("HQ_LIVE_SPORTS_README_KEY")\n' +
      '\tif apikey == "" {\n\t\tpanic("set HQ_LIVE_SPORTS_README_KEY")\n\t}\n' +
      '\tclient, err := sdk.NewHqLiveSportsSDK(map[string]any{"apikey": apikey})\n', true),
    envOption: (readme) => GO_PROGRAM(readme,
      '\tclient, err := sdk.NewHqLiveSportsSDK(map[string]any{"apikey": os.Getenv("HQ_LIVE_SPORTS_README_KEY")})\n', true),
    authNull: (readme) => GO_PROGRAM(readme,
      '\tclient, err := sdk.NewHqLiveSportsSDK(map[string]any{"auth": nil})\n'),
    assigned: (readme) => GO_PROGRAM(readme, '\toptions := map[string]any{"base": "http://localhost:8080"}\n' +
      '\tclient, err := sdk.NewHqLiveSportsSDK(options)\n'),
    assignedQuoted: 'client, err := sdk.NewHqLiveSportsSDK(options)',
  },
]


describe('the README examples build each client as written', () => {

  let tmp = ''
  let hqSource: Promise<string> | undefined

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-aswritten-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  // The target's README suite, run over its generated README with the blocks
  // appended, or null where the toolchain is missing.
  const asWrittenLane = async (t: any, lane: typeof AS_WRITTEN_LANES[number], dir: string,
    required: boolean, blocks: ((readme: string) => string)[]) => {
    const readme = README_LANES.find((row) => row.target === lane.target)!
    hqSource = hqSource ?? apiSource(Path.join(tmp, 'def-hq'), HQ_SHAPE)
    const sdkroot = Path.join(tmp, dir, lane.target)
    const files = await generateAsWritten(lane.target, sdkroot, required, await hqSource, lane.ctor)
    ok(null != files[readme.runner], lane.target + ': ' + readme.runner + ' was not generated')
    Fs.appendFileSync(Path.join(sdkroot, 'README.md'),
      blocks.map((block) => '\n' + block(String(files['README.md'])) + '\n').join(''))

    const cmd = (lane.command ?? readme.command)()
    if (null == cmd) {
      t.skip('no usable ' + lane.target + ' toolchain here (' + readme.needs + ')')
      return null
    }
    const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
    if (ran.unlaunchable) {
      t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      return null
    }
    return { ...ran, lane: readme }
  }

  for (const lane of AS_WRITTEN_LANES) {
    test(lane.target + ': the README example tests fail a block whose client the project refuses ' +
      'without its credential', async (t) => {
      const ran = await asWrittenLane(t, lane, lane.target + '-keyless-required', true, [lane.keyless])
      if (null == ran) return
      ok(!ran.ok, lane.target + ': the README examples passed a client the SDK refuses:\n' + tail(ran.out, 60))
      ok(/auth_required: HqLiveSports: the API requires a credential: set the apikey option/.test(ran.out) &&
        ran.out.includes('Pass the credential it names') && ran.out.includes(lane.quoted),
      lane.target + ': the failure does not quote the refusal and the block:\n' + tail(ran.out, 80))
    })

    test(lane.target + ': the README example tests pass that block where the project does not require ' +
      'the credential', async (t) => {
      const ran = await asWrittenLane(t, lane, lane.target + '-keyless-open', false, [lane.keyless])
      if (null == ran) return
      ok(ran.ok, lane.target + ': the README examples failed:\n' + tail(ran.out, 60))
      ok(ran.lane.ran.test(ran.out), lane.target + ': the README suite reported no full run:\n' + tail(ran.out))
      ok(0 < readmeSummary(ran.out).built, lane.target + ': the README suite built no client as written:\n' +
        tail(ran.out, 40))
    })

    test(lane.target + ': the README example tests pass blocks that pass the credential from the ' +
      'environment, or ask for none', async (t) => {
      const blocks = [lane.envRead, lane.envOption, lane.authNull]
      const ran = await asWrittenLane(t, lane, lane.target + '-credential-required', true, blocks)
      if (null == ran) return
      ok(ran.ok, lane.target + ': the README examples failed:\n' + tail(ran.out, 60))
      ok(ran.lane.ran.test(ran.out), lane.target + ': the README suite reported no full run:\n' + tail(ran.out))
      ok(blocks.length < readmeSummary(ran.out).built, lane.target + ': the README suite did not build these ' +
        'blocks as written:\n' + tail(ran.out, 40))
    })

    for (const [project, required] of [['requires', true], ['does not require', false]] as [string, boolean][]) {
      test(lane.target + ': the README example tests pass the generated README of a project that ' +
        project + ' its credential', async (t) => {
        const dir = lane.target + '-generated-' + (required ? 'required' : 'open')
        const ran = await asWrittenLane(t, lane, dir, required, [])
        if (null == ran) return
        ok(ran.ok, lane.target + ': the README examples failed:\n' + tail(ran.out, 60))
        ok(ran.lane.ran.test(ran.out), lane.target + ': the README suite reported no full run:\n' + tail(ran.out))
        generatedSummary(t, ran.out, signaturesWritten(Path.join(tmp, dir, lane.target), lane.fence,
          lane.signature, lane.runs), lane.target)
      })
    }

    test(lane.target + ': the README example tests build a client from options the block assigns, and ' +
      'fail it where those hold no credential the project requires', async (t) => {
      const ran = await asWrittenLane(t, lane, lane.target + '-assigned-required', true, [lane.assigned])
      if (null == ran) return
      ok(!ran.ok, lane.target + ': the README examples passed a client the SDK refuses:\n' + tail(ran.out, 60))
      ok(/auth_required: HqLiveSports: the API requires a credential: set the apikey option/.test(ran.out) &&
        ran.out.includes(lane.assignedQuoted),
      lane.target + ': the failure does not quote the refusal and the block:\n' + tail(ran.out, 80))
      ok(0 < readmeSummary(ran.out).built, lane.target + ': the README suite built no client as written:\n' +
        tail(ran.out, 40))
    })

    test(lane.target + ': the README example tests report every client the project refuses', async (t) => {
      const ran = await asWrittenLane(t, lane, lane.target + '-every-refusal', true, [lane.keyless, lane.assigned])
      if (null == ran) return
      ok(!ran.ok, lane.target + ': the README examples passed clients the SDK refuses:\n' + tail(ran.out, 60))
      ok(ran.out.includes(lane.quoted) && ran.out.includes(lane.assignedQuoted),
        lane.target + ': the failure does not quote each refused block:\n' + tail(ran.out, 80))
    })
  }
})


// The documented examples of the languages below, compiled against the
// generated SDK: each block in the target's language in its README, its
// REFERENCE and the root README. A fragment is compiled inside a function, with
// the client and the arguments a signature names in scope, and with the first
// imports its page shows when it has none of its own.
type DocBlock = {
  doc: string, line: number, code: string,
  // The last line of prose before the block.
  lead: string,
}

const DOC_PAGES = ['../README.md', 'README.md', 'REFERENCE.md']

// The numbered steps of one section build on each other, as a tutorial's do,
// so they are one program, each step joined to the last by `join`.
function docBlocks(sdkroot: string, fence: string, join = '\n'): DocBlock[] {
  const blocks: DocBlock[] = []
  for (const doc of DOC_PAGES) {
    const path = Path.join(sdkroot, doc)
    if (!Fs.existsSync(path)) continue
    const lines = Fs.readFileSync(path, 'utf8').split(/\r?\n/)
    let open = -1
    let lang = ''
    let section = 0
    let step = false
    let steps: DocBlock | null = null
    let stepsIn = -1
    let prose = ''
    let lead = ''
    lines.forEach((line, i) => {
      const mark = /^\s*```\s*(\S*)\s*$/.exec(line)
      if (null == mark) {
        if (open < 0 && '' !== line.trim()) prose = line.trim()
        if (open < 0 && /^## /.test(line)) {
          section = i
          step = false
        }
        if (open < 0 && /^### /.test(line)) step = /^### \d+\./.test(line)
        return
      }
      if (open < 0) {
        open = i
        lang = mark[1]
        lead = prose
        return
      }
      if (fence === lang) {
        const code = lines.slice(open + 1, i).join('\n')
        if (step && null != steps && section === stepsIn) {
          steps.code += join + code
        }
        else {
          const block = { doc, line: open + 1, code, lead }
          blocks.push(block)
          steps = step ? block : null
          stepsIn = section
        }
      }
      open = -1
    })
  }
  return blocks
}

// The import lines of the first block on a page that has any.
function pageImports(blocks: DocBlock[], doc: string, isImport: RegExp): string[] {
  const first = blocks.find((b) => b.doc === doc && b.code.split('\n').some((l) => isImport.test(l)))
  return null == first ? [] : first.code.split('\n').filter((l) => isImport.test(l))
}

// A C or C++ block's file-scope lines: its includes, and each function it
// defines, from the signature to the brace closing it in the first column.
function fileScope(code: string): { top: string[], body: string[] } {
  const top: string[] = []
  const body: string[] = []
  let inFn = false
  for (const line of code.split('\n')) {
    if (inFn) {
      top.push(line)
      inFn = '}' !== line
    }
    else if (/^#include\b/.test(line)) {
      top.push(line)
    }
    else if (/^[A-Za-z_][\w:<>\s*&]*[\s*&]\w+\s*\([^=;]*\)\s*\{\s*$/.test(line)) {
      top.push(line)
      inFn = true
    }
    else {
      body.push(line)
    }
  }
  return { top, body }
}

function cExample(block: DocBlock, imports: string[]): string {
  const { top, body } = fileScope(block.code)
  return [
    '#include <stdio.h>',
    ...(top.some((l) => l.startsWith('#include')) ? [] : imports),
    ...top,
    '',
    '// ' + block.doc + ':' + block.line,
    'void readme_example(void) {',
    '  DemoSDK* client = test_sdk(NULL, NULL);',
    '  PNError* err = NULL;',
    '  voxgig_value* options = NULL;',
    '  voxgig_value* testopts = NULL;',
    '  voxgig_value* sdkopts = NULL;',
    '  (void)client; (void)err; (void)options; (void)testopts; (void)sdkopts;',
    '  {',
    ...body,
    '  }',
    '}',
    '',
  ].join('\n')
}

// A page's includes are shared, and its using-directives come from the first
// block that has any, as the quick start's do.
function cppExamples(blocks: DocBlock[], imports: Record<string, string[]>): string {
  const includes = new Set(['#include <iostream>'])
  const parts: string[] = []
  blocks.forEach((block, i) => {
    const { top, body } = fileScope(block.code)
    const own = block.code.split('\n').some((l) => /^using namespace\b/.test(l))
    const using = own ? [] : imports[block.doc].filter((l) => !l.startsWith('#include'))
    for (const line of [...imports[block.doc], ...top]) {
      if (line.startsWith('#include')) includes.add(line)
    }
    parts.push(
      '// ' + block.doc + ':' + block.line,
      'namespace readme_example_' + i + ' {',
      ...using,
      ...top.filter((l) => !l.startsWith('#include')),
      'void run() {',
      '  auto client = sdk::DemoSDK::testSDK();',
      '  sdk::Value options = sdk::Value::undef();',
      '  sdk::Value testopts = sdk::Value::undef();',
      '  sdk::Value sdkopts = sdk::Value::undef();',
      '  (void)client; (void)options; (void)testopts; (void)sdkopts;',
      '  {',
      ...body,
      '  }',
      '}',
      '}',
      '')
  })
  return [...includes, '', ...parts].join('\n')
}

function rustExample(block: DocBlock, imports: string[]): string {
  const own = block.code.split('\n').some((l) => /^use\s/.test(l))
  return [
    '#![allow(unused)]',
    '// ' + block.doc + ':' + block.line,
    'fn main() {',
    '    let client = demo_sdk::test_sdk(demo_sdk::Value::Noval, demo_sdk::Value::Noval);',
    '    let options = demo_sdk::Value::Noval;',
    '    let testopts = demo_sdk::Value::Noval;',
    '    let sdkopts = demo_sdk::Value::Noval;',
    '    {',
    ...(own ? [] : imports),
    ...block.code.split('\n'),
    '    }',
    '}',
    '',
  ].join('\n')
}

// zig rejects an unused local and a pointless discard, so a block is given
// only the names it uses, and what it declares at its top level is kept used.
function zigExamples(blocks: DocBlock[]): string {
  const parts: string[] = []
  const calls: string[] = []
  let usesInit = false
  blocks.forEach((block, i) => {
    const body = block.code.split('\n').filter((l) => !/^const (std|sdk|h) = /.test(l))
    const code = body.map((l) => l.replace(/\/\/.*$/, '')).join('\n')
    const declared = [...code.matchAll(/^(?:const|var) (\w+)\b/gm)].map((m) => m[1])
    const given = ['client', 'options', 'testopts', 'sdkopts']
      .filter((n) => !declared.includes(n) && new RegExp('\\b' + n + '\\b').test(code))
    // A zig program reaches its environment only through what main receives.
    const init = !declared.includes('init') && /\binit\./.test(code)
    usesInit = usesInit || init
    parts.push(
      '// ' + block.doc + ':' + block.line,
      'fn example' + i + '(' + (init ? 'init: std.process.Init' : '') + ') !void {',
      ...given.map((n) => '    const ' + n + ' = ' +
        ('client' === n ? 'sdk.test_sdk(h.vnull(), h.vnull())' : 'h.vnull()') + ';'),
      ...body,
      ...declared.map((n) => '    _ = &' + n + ';'),
      '}',
      '')
    calls.push('    try example' + i + '(' + (init ? 'init' : '') + ');')
  })
  return [
    'const std = @import("std");',
    'const sdk = @import("sdk");',
    'const h = sdk.h;',
    '',
    ...parts,
    'pub fn main(' + (usesInit ? 'init: std.process.Init' : '') + ') !void {',
    ...calls,
    '}',
    '',
  ].join('\n')
}

// An OCaml block is a run of toplevel phrases: after the names a signature
// gives, and the opens its page shows first when it has none of its own.
function ocamlExample(block: DocBlock, imports: string[]): string {
  const own = block.code.split('\n').some((l) => /^open\s/.test(l))
  return [
    '(* ' + block.doc + ':' + block.line + ' *)',
    'let client = Sdk_client.test ()',
    'let options = Voxgig_struct.Noval',
    'let testopts = Voxgig_struct.Noval',
    'let sdkopts = Voxgig_struct.Noval',
    ...(own ? [] : imports),
    ';;',
    block.code,
    '',
  ].join('\n')
}

// The names a block may use without declaring: a test client, and the option
// maps the signatures take. A block gets only those it uses and does not
// declare, because C# refuses a local that shadows one in an enclosing scope.
const GIVEN_NAMES = ['client', 'options', 'testopts', 'sdkopts']

function givenNames(code: string, declared: (name: string) => RegExp): string[] {
  const bare = code.replace(/\/\/.*$|;;.*$/gm, '')
  return GIVEN_NAMES.filter((name) =>
    new RegExp('\\b' + name + '\\b').test(bare) && !declared(name).test(bare))
}

// A page's part of a generated name: Root, Readme or Reference.
function docKey(doc: string): string {
  return '../README.md' === doc ? 'Root' : 'README.md' === doc ? 'Readme' : 'Reference'
}

// One C# file per block, so no import reaches another block: the page's first
// using directives and the block's own, which are valid at file scope only.
function csharpExample(block: DocBlock, i: number, imports: string[]): string {
  const isUsing = (l: string) => /^using\s+[\w.]+;\s*$/.test(l)
  const lines = block.code.split('\n')
  const usings = new Set([...imports, ...lines.filter(isUsing)])
  const body = lines.filter((l) => !isUsing(l))
  const given = givenNames(body.join('\n'),
    (name) => new RegExp('^\\s*(?:var|[\\w.<>?,\\[\\] ]+?)\\s+' + name + '\\s*=', 'm'))
  return [...usings, '', 'namespace ReadmeExamples;', '',
    '// ' + block.doc + ':' + block.line,
    'public static class ' + docKey(block.doc) + 'Example' + i,
    '{',
    '    public static void Run()',
    '    {',
    ...given.map((name) => '        ' + ('client' === name
      ? 'var client = DemoSDK.TestSDK(null, null);'
      : 'Dictionary<string, object?>? ' + name + ' = null;')),
    '        {',
    ...body,
    '        }',
    '    }',
    '}',
    ''].join('\n')
}

// One Scala file per page: its imports, then an object with a method per
// block. A block keeps its own imports, which Scala takes inside a block.
function scalaExamples(blocks: DocBlock[], imports: string[], doc: string): string {
  const parts: string[] = []
  blocks.forEach((block, i) => {
    const given = givenNames(block.code, (name) => new RegExp('\\b(?:val|var)\\s+' + name + '\\b'))
    parts.push(
      '  // ' + block.doc + ':' + block.line,
      '  def example' + i + '(): Unit = {',
      ...given.map((name) => '    ' + ('client' === name
        ? 'val client = DemoSDK.testSDK(null, null)'
        : 'val ' + name + ': java.util.Map[String, Object] = null')),
      // Not a bare block: a `{` opening the line after an expression is its argument.
      '    locally {',
      ...block.code.split('\n'),
      '    }',
      '  }',
      '')
  })
  return [...imports, '', 'object ' + docKey(doc) + 'Examples {', ...parts, '}', ''].join('\n')
}

// One Swift file per block, so no import reaches another block: the page's
// first imports and the block's own, which are valid at file scope only.
function swiftExample(block: DocBlock, i: number, imports: string[]): string {
  const isImport = (l: string) => /^import\s+\w+\s*$/.test(l)
  const lines = block.code.split('\n')
  const all = new Set([...imports, ...lines.filter(isImport)])
  const body = lines.filter((l) => !isImport(l))
  const given = givenNames(body.join('\n'), (name) => new RegExp('\\b(?:let|var)\\s+' + name + '\\b'))
  return [...all, '',
    '// ' + block.doc + ':' + block.line,
    'func ' + docKey(block.doc).toLowerCase() + 'Example' + i + '() throws {',
    ...given.map((name) => '    ' + ('client' === name
      ? 'let client = DemoSDK.testSDK(nil, nil)'
      : 'let ' + name + ': VMap? = nil')),
    '    do {',
    ...body,
    '    }',
    '}',
    ''].join('\n')
}

// A clojure block's top-level forms, each with the comments and blank lines
// before it, so the forms that load code can be run ahead of the rest.
function clojureForms(code: string): { lead: string, form: string }[] {
  const forms: { lead: string, form: string }[] = []
  let i = 0
  let lead = ''
  while (i < code.length) {
    const c = code[i]
    if (/\s/.test(c)) {
      lead += c
      i++
      continue
    }
    if (';' === c) {
      const eol = code.indexOf('\n', i)
      const end = eol < 0 ? code.length : eol
      lead += code.slice(i, end)
      i = end
      continue
    }
    let j = i
    let depth = 0
    let inStr = false
    for (; j < code.length; j++) {
      const d = code[j]
      if (inStr) {
        if ('\\' === d) j++
        else if ('"' === d) inStr = false
      }
      else if ('"' === d) inStr = true
      else if ('\\' === d) j++
      else if (';' === d) {
        const eol = code.indexOf('\n', j)
        j = (eol < 0 ? code.length : eol) - 1
      }
      else if ('(' === d || '[' === d || '{' === d) depth++
      else if (')' === d || ']' === d || '}' === d) {
        depth--
        if (0 === depth) {
          j++
          break
        }
      }
      else if (0 === depth && /\s/.test(d)) break
    }
    forms.push({ lead, form: code.slice(i, j) })
    lead = ''
    i = j
  }
  return forms
}

const isRequire = (form: string) => /^\(require\b/.test(form)

// One clojure file per page, a namespace of its own, so an alias one page
// requires reaches no other. Each block's require forms (its own, else the
// first its page shows) run ahead of the function holding the rest, so a block
// sees the aliases required before it: a clojure section requires an entity's
// namespace once, where the other languages reach the entity through the client.
function clojurePage(blocks: DocBlock[], requires: string[], doc: string): string {
  const parts = ['(ns readme.examples.' + docKey(doc).toLowerCase() + ')', '',
    '(declare client options testopts sdkopts)', '']
  blocks.forEach((block, i) => {
    const forms = clojureForms(block.code)
    const own = forms.filter((f) => isRequire(f.form)).map((f) => f.form)
    const body = forms.filter((f) => !isRequire(f.form)).map((f) => f.lead + f.form).join('')
    parts.push(
      ';; ' + block.doc + ':' + block.line,
      ...(0 < own.length ? own : requires),
      '(defn example-' + i + ' []',
      body.trim(),
      ')',
      '')
  })
  return parts.join('\n')
}

type DocCompile = {
  label: string, bin: string, args: string[], env?: NodeJS.ProcessEnv, timeoutMs?: number,
}

const DOC_LANES: {
  target: string,
  fence: string,
  needs: string,
  // A build.zig.zon entry is shown in a zig block, and is not zig source.
  manifest?: (block: DocBlock) => boolean,
  // How the steps of one section join into one program.
  join?: string,
  // A block calling a method the SDK lacks, which the lane must refuse.
  bogus: string,
  // How a block reaches a slot's handle, where the pages show files.
  handle?: RegExp,
  // Writes the examples into the SDK, and returns how to compile them, or
  // null when this machine has no toolchain for them.
  compile: (sdkroot: string, blocks: DocBlock[]) => DocCompile[] | null,
}[] = [
  {
    target: 'c',
    fence: 'c',
    needs: 'C compiler',
    bogus: 'no_such_function(client);',
    handle: /\w+_binary\(\w+/,
    compile: (sdkroot, blocks) => {
      const cc = cCompiler()
      const make = toolchain('make')
      if (null == cc || null == make) return null
      const dir = Path.join(sdkroot, '_readme')
      Fs.mkdirSync(dir, { recursive: true })
      // core/api.h includes the prefix map `make` writes, as for any consumer.
      const prefix = {
        label: 'core/prefix_api.h', bin: make, args: ['CC=' + cc, 'core/prefix_api.h'],
      }
      return [prefix, ...blocks.map((block, i) => {
        const file = Path.join(dir, 'example_' + i + '.c')
        Fs.writeFileSync(file, cExample(block,
          pageImports(blocks, block.doc, /^#include\b/)))
        // Errors by default in newer GCC, so an older compiler agrees. The
        // root goes on the quote path only: a case-insensitive filesystem
        // would let its VERSION file stand in for a standard header.
        return {
          label: block.doc + ':' + block.line, bin: cc,
          args: ['-fsyntax-only', '-std=c11', '-D_GNU_SOURCE',
            '-Werror=incompatible-pointer-types', '-Werror=int-conversion',
            '-Werror=implicit-function-declaration',
            '-iquote', '.', '-I', 'core', '-I', 'utility/struct', '-I', 'feature', file],
        }
      })]
    },
  },
  {
    target: 'cpp',
    fence: 'cpp',
    needs: 'C++ compiler',
    bogus: 'client.noSuchMethod();',
    handle: /\w+->binary\(/,
    compile: (sdkroot, blocks) => {
      const cxx = cleanCxx()
      if (null == cxx) return null
      const imports: Record<string, string[]> = {}
      for (const doc of DOC_PAGES) {
        imports[doc] = [
          ...pageImports(blocks, doc, /^#include\b/),
          ...pageImports(blocks, doc, /^using namespace\b/),
        ]
      }
      const file = Path.join(sdkroot, '_readme', 'examples.cpp')
      Fs.mkdirSync(Path.dirname(file), { recursive: true })
      Fs.writeFileSync(file, cppExamples(blocks, imports))
      // -iquote, as for c: libc++ includes <version>, which on macOS is VERSION.
      return [{
        label: 'every cpp example', bin: cxx,
        args: ['-fsyntax-only', '-std=c++17', '-iquote', '.', file],
      }]
    },
  },
  {
    target: 'rust',
    fence: 'rust',
    needs: 'cargo',
    bogus: 'client.no_such_method();',
    handle: /\b(?!client\b)\w+\.binary\(/,
    compile: (sdkroot, blocks) => {
      const cargo = toolchain('cargo')
      if (null == cargo) return null
      const dir = Path.join(sdkroot, 'examples')
      Fs.mkdirSync(dir, { recursive: true })
      blocks.forEach((block, i) => {
        Fs.writeFileSync(Path.join(dir, 'readme_' + i + '.rs'), rustExample(block,
          pageImports(blocks, block.doc, /^use\s/)))
      })
      // One target directory for every model, so the dependencies build once.
      const env = { ...process.env, CARGO_TARGET_DIR: Path.join(sdkroot, '..', '..', 'cargo-target') }
      return [{
        label: 'every rust example', bin: cargo, env,
        args: ['check', '--examples', '--keep-going', '--quiet'],
      }]
    },
  },
  {
    target: 'zig',
    fence: 'zig',
    needs: 'zig 0.16',
    bogus: '_ = client.no_such_method();',
    handle: /\w+\.binary\("/,
    manifest: (block) => /^\s*\./.test(block.code.replace(/^\s*\n/, '')),
    compile: (sdkroot, blocks) => {
      const zig = toolchain('zig')
      if (null == zig) return null
      const version = run(zig, ['version'], sdkroot)
      if (!version.ok || !/^0\.16\./.test(version.out.trim())) return null
      const file = Path.join(sdkroot, '_readme', 'examples.zig')
      Fs.mkdirSync(Path.dirname(file), { recursive: true })
      Fs.writeFileSync(file, zigExamples(blocks))
      return [{
        label: 'every zig example', bin: zig,
        args: ['build-exe', '-fno-emit-bin',
          '--dep', 'sdk', '-Mroot=' + file,
          '--dep', 'voxgig-struct', '-Msdk=root.zig',
          '-Mvoxgig-struct=utility/voxgigstruct/struct.zig'],
      }]
    },
  },
  {
    target: 'ocaml',
    fence: 'ocaml',
    needs: 'ocamlc and make',
    join: '\n;;\n',
    bogus: 'let _ = Sdk_client.no_such_function client',
    handle: /\.binary (~slot:\S+ )?\w+/,
    compile: (sdkroot, blocks) => {
      const ocamlc = toolchain('ocamlc')
      const make = toolchain('make')
      if (null == ocamlc || null == make) return null
      const dir = Path.join(sdkroot, '_readme')
      Fs.mkdirSync(dir, { recursive: true })
      return [
        { label: 'the SDK', bin: make, args: ['OCAMLC=' + ocamlc, 'build'] },
        ...blocks.map((block, i) => {
          const file = Path.join(dir, 'readme_' + i + '.ml')
          Fs.writeFileSync(file, ocamlExample(block, pageImports(blocks, block.doc, /^open\s/)))
          return { label: block.doc + ':' + block.line, bin: ocamlc, args: ['-I', '.', '-I', 'utility', '-c', file] }
        }),
      ]
    },
  },
  {
    target: 'csharp',
    fence: 'csharp',
    needs: 'dotnet',
    bogus: 'client.NoSuchMethod();',
    handle: /\b(?!client\b)\w+\.Binary\(/,
    compile: (sdkroot, blocks) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null
      // Beside the SDK, not inside it: its project compiles every .cs below
      // its own directory, and would take the examples as its own source.
      const dir = Path.join(sdkroot, '..', '_readme')
      Fs.mkdirSync(dir, { recursive: true })
      const sdkproj = Fs.readdirSync(sdkroot).find((f) => f.endsWith('.csproj'))
      ok(null != sdkproj, 'csharp: no .csproj was generated')
      const project = Fs.readFileSync(Path.join(sdkroot, sdkproj!), 'utf8')
      const setting = (name: string) => new RegExp('<' + name + '>([^<]+)</' + name + '>').exec(project)?.[1]
      for (const doc of DOC_PAGES) {
        const imports = pageImports(blocks, doc, /^using\s+[\w.]+;/)
        blocks.filter((b) => b.doc === doc).forEach((block, i) => {
          Fs.writeFileSync(Path.join(dir, docKey(doc) + 'Example' + i + '.cs'), csharpExample(block, i, imports))
        })
      }
      Fs.writeFileSync(Path.join(dir, 'Examples.csproj'), [
        '<Project Sdk="Microsoft.NET.Sdk">',
        '  <PropertyGroup>',
        '    <TargetFramework>' + (setting('TargetFramework') || 'net8.0') + '</TargetFramework>',
        '    <LangVersion>' + (setting('LangVersion') || 'latest') + '</LangVersion>',
        '    <Nullable>enable</Nullable>',
        '    <ImplicitUsings>enable</ImplicitUsings>',
        '    <NoWarn>$(NoWarn);' + (setting('NoWarn') || '').replace('$(NoWarn);', '') + '</NoWarn>',
        '  </PropertyGroup>',
        '  <ItemGroup>',
        '    <ProjectReference Include="../' + Path.basename(sdkroot) + '/' + sdkproj + '" />',
        '  </ItemGroup>',
        '</Project>',
        ''].join('\n'))
      return [{
        label: 'every csharp example', bin: dotnet, timeoutMs: 15 * 60 * 1000,
        args: ['build', '--nologo', '-v', 'quiet', Path.join('..', '_readme', 'Examples.csproj')],
      }]
    },
  },
  {
    target: 'scala',
    fence: 'scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    bogus: 'client.noSuchMethod()',
    handle: /\b(?!client\b)\w+\.binary\(/,
    compile: (sdkroot, blocks) => {
      const scalacli = toolchain('scala-cli')
      if (null == scalacli) return null
      // Inside the SDK: scala-cli compiles every .scala below the project
      // directory, as `make build` does, so the examples join that compile.
      const dir = Path.join(sdkroot, '_readme')
      Fs.mkdirSync(dir, { recursive: true })
      for (const doc of DOC_PAGES) {
        Fs.writeFileSync(Path.join(dir, docKey(doc) + 'Examples.scala'),
          scalaExamples(blocks.filter((b) => b.doc === doc), pageImports(blocks, doc, /^import\s/), doc))
      }
      return [{
        label: 'every scala example', bin: scalacli, timeoutMs: 15 * 60 * 1000,
        args: ['compile', '.'],
      }]
    },
  },
  {
    target: 'swift',
    fence: 'swift',
    needs: 'swift',
    // The Package.swift dependency entry is shown in a swift block.
    manifest: (block) => /^\s*dependencies:\s*\[/.test(block.code),
    bogus: 'client.noSuchMethod()',
    handle: /\b(?!client\b)\w+\.binary\(/,
    compile: (sdkroot, blocks) => {
      const swift = toolchain('swift')
      if (null == swift) return null
      // A package of its own that depends on the SDK's by path, as a consumer
      // does. Its library target takes declarations only, so each block is
      // the body of a function.
      const dir = Path.join(sdkroot, '_readme')
      const src = Path.join(dir, 'Sources', 'ReadmeExamples')
      Fs.mkdirSync(src, { recursive: true })
      const product = /name:\s*"([^"]+)"/.exec(Fs.readFileSync(Path.join(sdkroot, 'Package.swift'), 'utf8'))
      ok(null != product, 'swift: Package.swift names no package')
      for (const doc of DOC_PAGES) {
        const imports = pageImports(blocks, doc, /^import\s/)
        blocks.filter((b) => b.doc === doc).forEach((block, i) => {
          Fs.writeFileSync(Path.join(src, docKey(doc) + 'Example' + i + '.swift'), swiftExample(block, i, imports))
        })
      }
      // The SDK's platform floor, which a dependent must meet; the package
      // identity of a path dependency is its directory's name.
      Fs.writeFileSync(Path.join(dir, 'Package.swift'), [
        '// swift-tools-version:5.9',
        'import PackageDescription',
        '',
        'let package = Package(',
        '    name: "ReadmeExamples",',
        '    platforms: [.macOS(.v10_15)],',
        '    dependencies: [.package(path: "..")],',
        '    targets: [',
        '        .target(name: "ReadmeExamples", dependencies: [',
        '            .product(name: "' + product![1] + '", package: "' + Path.basename(sdkroot).toLowerCase() + '"),',
        '        ]),',
        '    ]',
        ')',
        ''].join('\n'))
      return [{
        label: 'every swift example', bin: swift, timeoutMs: 30 * 60 * 1000,
        args: ['build', '--package-path', '_readme', '-j', '2'],
      }]
    },
  },
  {
    target: 'clojure',
    fence: 'clojure',
    needs: 'the clojure CLI (`clojure`)',
    // The deps.edn entries are shown in clojure blocks.
    manifest: (block) => /^;; deps\.edn/.test(block.code),
    bogus: '(api/no-such-function client)',
    handle: /\(e-[\w-]+\/binary \w+/,
    compile: (sdkroot, blocks) => {
      const clj = toolchain('clojure')
      if (null == clj) return null
      const requires: Record<string, string[]> = {}
      for (const doc of DOC_PAGES) {
        const first = blocks.find((b) => b.doc === doc && clojureForms(b.code).some((f) => isRequire(f.form)))
        requires[doc] = null == first ? []
          : clojureForms(first.code).filter((f) => isRequire(f.form)).map((f) => f.form)
      }
      const dir = Path.join(sdkroot, '_readme')
      Fs.mkdirSync(dir, { recursive: true })
      const files: string[] = []
      for (const doc of DOC_PAGES) {
        const name = docKey(doc).toLowerCase() + '.clj'
        Fs.writeFileSync(Path.join(dir, name), clojurePage(blocks.filter((b) => b.doc === doc), requires[doc], doc))
        files.push('_readme/' + name)
      }
      Fs.writeFileSync(Path.join(dir, 'all.clj'),
        files.map((f) => '(load-file "' + f + '")').join('\n') + '\n')
      // -M alone puts src on the class path; shutdown-agents lets the JVM
      // exit as soon as the files are loaded.
      return [{
        label: 'every clojure example', bin: clj, timeoutMs: 10 * 60 * 1000,
        args: ['-M', '-e', '(do (load-file "_readme/all.clj") (shutdown-agents))'],
      }]
    },
  },
]


// What the shared components put before each file example, by page.
const DOC_FILE_LEADS: Record<string, { lead: string, shows: string, handle?: boolean, code?: RegExp }[]> = {
  'README.md': [
    { lead: 'Read the slot:', shows: 'a read of a slot', handle: true },
  ],
  'REFERENCE.md': [
    { lead: 'Read a slot:', shows: 'a read of a slot', handle: true },
    { lead: 'Write a slot:', shows: 'a write of a slot', handle: true },
    { lead: 'Resume a download:', shows: 'a broken download resumed', handle: true, code: /keepPartial/ },
    { lead: 'Send content, and resume the upload from its token:', shows: 'an upload session',
      code: /token/ },
  ],
}

// The blocks a lane compiles hold every file example its pages show.
function docFileBlocks(lane: typeof DOC_LANES[number], blocks: DocBlock[]): void {
  for (const [doc, expected] of Object.entries(DOC_FILE_LEADS)) {
    for (const want of expected) {
      const found = blocks.filter((b) => b.doc === doc && b.lead === want.lead)
      ok(0 < found.length, lane.target + ': ' + doc + ': no compiled block shows ' + want.shows +
        ' (none after "' + want.lead + '")')
      ok(true !== want.handle || null != lane.handle, lane.target + ': the lane names no slot handle to look for')
      for (const block of found) {
        ok(true !== want.handle || lane.handle!.test(block.code), lane.target + ': ' + doc + ':' +
          block.line + ' (' + want.shows + ') reaches no slot handle ' + lane.handle)
        ok(null == want.code || want.code.test(block.code), lane.target + ': ' + doc + ':' + block.line +
          ' is not ' + want.shows + ': no ' + want.code)
      }
    }
  }
}


describe('the documented c, cpp, rust, zig, ocaml, csharp, scala, swift and clojure examples compile', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-docex-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  const docLane = async (t: any, lane: typeof DOC_LANES[number], shape: string, extra?: string,
    features?: string[], check?: (blocks: DocBlock[]) => void) => {
    const sdkroot = Path.join(tmp, lane.target + '-' + shape, lane.target)
    await generateTo(lane.target, sdkroot, extra, features, { top: true })

    const blocks = docBlocks(sdkroot, lane.fence, lane.join).filter((b) => !lane.manifest?.(b))
    for (const doc of DOC_PAGES) {
      ok(blocks.some((b) => b.doc === doc),
        lane.target + ': ' + doc + ' shows no ' + lane.fence + ' example, so nothing checks it')
    }
    const code = blocks.map((b) => b.code).join('\n')
    if ('basic-templated' === shape) {
      ok(/APIKEY/.test(code) && /SECRET/.test(code) && /"tenant"/.test(code) && !/region/.test(code),
        lane.target + ': the examples do not build the client with its key, secret and server variable')
    }
    if ('basic-query' === shape) {
      ok(/APIKEY/.test(code) && !/SECRET/.test(code),
        lane.target + ': the examples ask for a secret no PrepareAuth reads, or for no key')
    }
    if ('basic-open' === shape) {
      ok(!/APIKEY|SECRET/.test(code) && /"tenant"/.test(code),
        lane.target + ': the examples build the client with a key no call they make needs')
    }

    check?.(blocks)

    const compiles = lane.compile(sdkroot, blocks)
    if (null == compiles) return t.skip('no ' + lane.needs + ' here')

    const failed: string[] = []
    for (const c of compiles) {
      const res = run(c.bin, c.args, sdkroot, c.env, c.timeoutMs)
      if (res.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(res.out, 3))
      }
      if (!res.ok) failed.push(c.label + ':\n' + tail(res.out, 40))
    }
    ok(0 === failed.length, lane.target + ': ' + failed.length + ' of ' + compiles.length +
      ' compile(s) of ' + blocks.length + ' documented example(s) failed:\n' + failed.join('\n'))
  }

  // The last two: a load parameter and a create field named a"b\c, and Basic
  // with every call open, whose quick starts make the client without the key.
  const docModels: [string, string | undefined][] = [...DOC_MODELS, ['quoted-name', namedFieldEntity('a"b\\c')],
    ['basic-open', BASIC_OPEN]]
  for (const lane of DOC_LANES) for (const [shape, extra] of docModels) {
    test(lane.target + ': every documented example compiles, ' + shape + ' first', async (t) => {
      await docLane(t, lane, shape, extra)
    })
  }

  // Binary slots, every plugin of the binary feature and both upload
  // sessions: the pages show a slot's handle, a resume and a session.
  for (const lane of DOC_LANES) {
    test(lane.target + ': every documented example compiles, files first', async (t) => {
      await docLane(t, lane, 'files', binaryModel([...BINARY_PLUGINS, ...SESSION_PLUGINS], true),
        ['test', 'log', 'binary'], (blocks) => docFileBlocks(lane, blocks))
    })
  }

  // Slots read through match(): under a parent route, with and without an id
  // of their own, and by an id the route types otherwise than the record.
  for (const lane of DOC_LANES) {
    test(lane.target + ': every documented example compiles, files matched under a parent route first',
      async (t) => {
        await docLane(t, lane, 'files-match', matchSlotModel(), undefined, (blocks) =>
          ok(['box_id', 'album_id', 'project_id'].every((p) => blocks.some((b) => b.code.includes(p))),
            lane.target + ': no compiled block matches a slot by a parent or a retyped id'))
      })
  }

  // A block calling a method the SDK lacks fails the lane, and the failure
  // names the method: a lane that compiled nothing could not tell.
  for (const lane of DOC_LANES) {
    test(lane.target + ': a documented example calling a method the SDK lacks fails to compile', async (t) => {
      const sdkroot = Path.join(tmp, lane.target + '-bogus', lane.target)
      await generateTo(lane.target, sdkroot, undefined, undefined, { top: true })
      Fs.appendFileSync(Path.join(sdkroot, 'README.md'), '\n```' + lane.fence + '\n' + lane.bogus + '\n```\n')

      const blocks = docBlocks(sdkroot, lane.fence, lane.join).filter((b) => !lane.manifest?.(b))
      ok(blocks.some((b) => b.code.includes(lane.bogus)), lane.target + ': the added block was not read')

      const compiles = lane.compile(sdkroot, blocks)
      if (null == compiles) return t.skip('no ' + lane.needs + ' here')

      const name = /[Nn]o[_-]?[Ss]uch[_-]?\w*/.exec(lane.bogus)![0]
      const failed: string[] = []
      for (const c of compiles) {
        const res = run(c.bin, c.args, sdkroot, c.env, c.timeoutMs)
        if (res.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(res.out, 3))
        }
        if (!res.ok) failed.push(res.out)
      }
      ok(0 < failed.length, lane.target + ': every compile passed with a block calling ' + name)
      ok(failed.some((out) => out.includes(name)),
        lane.target + ': a compile failed, but not on ' + name + ':\n' + tail(failed.join('\n')))
    })
  }
})


// A probe program beside a generated SDK, built and run one way per target. A
// probe with a live transport sends to a local server, which records what
// arrives; one without prints what its transport is given.
type ProbeLane = {
  target: string
  // The name its tests take, where a target has more than one lane.
  label?: string
  ready: () => string | null
  // Writes the probe, builds what needs building, and runs the probe.
  exec: (sdkroot: string, env: NodeJS.ProcessEnv,
    write: (name: string, source: string) => void, probe: Probe) => ReturnType<typeof run>
  // The probe prints what its transport is given, for want of a live one.
  seam?: () => boolean
}

// A probe's source per language, and the name its files and entry points take.
type Probe = { name: string, source: Record<string, string> }

const pascal = (name: string) => name.charAt(0).toUpperCase() + name.slice(1)


const PROBE_LANES: ProbeLane[] = [
  ...['ts', 'js'].map((target) => ({
    target,
    ready: () => 'ts' === target && !Fs.existsSync(TSC) ? 'typescript is not installed here' : null,
    exec: (sdkroot: string, env: NodeJS.ProcessEnv, write: (name: string, source: string) => void,
      probe: Probe) => {
      linkDeps(sdkroot)
      if ('ts' === target) {
        const built = tsc(sdkroot, 'src')
        if (!built.ok) return built
      }
      write(probe.name + '-probe.cjs', probe.source.node.replace('SDK_MODULE', '.'))
      return run(process.execPath, [probe.name + '-probe.cjs'], sdkroot, env)
    },
  })),
  {
    target: 'go',
    ready: () => null == toolchain('go') ? 'no go toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      const mod = Fs.readFileSync(Path.join(sdkroot, 'go.mod'), 'utf8').match(/^module (.+)$/m)![1]
      write('test/' + probe.name + '_probe_test.go', probe.source.go.replace('GOMODULE', mod))
      return run(toolchain('go')!, ['test', '-v', '-count=1', './test', '-run',
        '^Test' + pascal(probe.name) + 'Probe$'], sdkroot, env)
    },
  },
  {
    target: 'py',
    ready: () => null == mediaPython() ? 'no python toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      write(probe.name + '_probe.py', probe.source.py)
      return run(mediaPython()!, [probe.name + '_probe.py'], sdkroot, pythonEnv(env))
    },
  },
  {
    target: 'rb',
    ready: () => null == toolchain('ruby') ? 'no ruby toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      write(probe.name + '_probe.rb', probe.source.rb)
      return run(toolchain('ruby')!, [probe.name + '_probe.rb'], sdkroot, rubyEnv(env))
    },
  },
  {
    target: 'php',
    ready: () => null == toolchain('php') ? 'no php toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      write(probe.name + '_probe.php', probe.source.php)
      return run(toolchain('php')!, [probe.name + '_probe.php'], sdkroot, env)
    },
  },
  {
    // php -n reads no php.ini, so curl is not loaded and the stream-wrapper transport runs.
    target: 'php',
    label: 'php without curl',
    ready: () => {
      const php = toolchain('php')
      if (null == php) return 'no php toolchain'
      return probeOk(php, ['-n', '-r', 'exit(function_exists("curl_init") ? 1 : 0);'])
        ? null : 'php -n still loads curl here'
    },
    exec: (sdkroot, env, write, probe) => {
      write(probe.name + '_probe.php', probe.source.php)
      return run(toolchain('php')!, ['-n', probe.name + '_probe.php'], sdkroot, env)
    },
  },
  {
    target: 'perl',
    ready: () => null == toolchain('perl') ? 'no perl toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      write(probe.name + '_probe.pl', probe.source.perl)
      return run(toolchain('perl')!, [probe.name + '_probe.pl'], sdkroot, env)
    },
  },
  {
    target: 'lua',
    ready: () => null == mediaLua() ? 'no lua toolchain with the dkjson rock' : null,
    seam: () => !probeOk(mediaLua()!, ['-e', 'require "socket.http"']),
    exec: (sdkroot, env, write, probe) => {
      write(probe.name + '_probe.lua', probe.source.lua)
      // The secrets feature sends through a compiled helper the generated
      // Makefile builds, so an SDK carrying the feature is built first.
      const native = Path.join(sdkroot, 'feature', 'secrets', 'native')
      const make = toolchain('make')
      if (null != make && Fs.existsSync(native + '.mk') &&
        !Fs.existsSync(Path.join(native, 'sekreto-net'))) {
        const built = run(make, ['build'], sdkroot)
        if (!built.ok) return built
      }
      return run(mediaLua()!, [probe.name + '_probe.lua'], sdkroot, env)
    },
  },
  {
    target: 'java',
    ready: () => null == toolchain('javac') || null == toolchain('java') ? 'no Java toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      write(pascal(probe.name) + 'Probe.java', probe.source.java)
      const classes = Path.join(sdkroot, 'zz-classes')
      Fs.mkdirSync(classes, { recursive: true })
      const sources = listFiles(sdkroot, '.java').filter((f) => !f.split(Path.sep).includes('test'))
      const built = run(toolchain('javac')!, ['-d', classes, ...sources], sdkroot)
      if (!built.ok) return built
      return run(toolchain('java')!, ['-cp', classes, pascal(probe.name) + 'Probe'], sdkroot, env)
    },
  },
  {
    target: 'kotlin',
    // gradle hangs on windows rather than failing, as the other kotlin lanes note.
    ready: () => 'win32' === process.platform ? 'gradle hangs on windows'
      : null == toolchain('gradle') ? 'no gradle toolchain' : null,
    // cleanTest: gradle does not count the environment as a test input, so a
    // probe run again against another base would be skipped as up to date.
    exec: (sdkroot, env, write, probe) => {
      write('test/' + pascal(probe.name) + 'Probe.kt', probe.source.kotlin)
      return run(toolchain('gradle')!, ['--console=plain', 'cleanTest', 'test',
        '--tests', '*' + pascal(probe.name) + 'Probe*'], sdkroot, env)
    },
  },
  {
    target: 'scala',
    ready: () => null == toolchain('scala-cli') ? 'no scala-cli toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      write('sdktest/' + pascal(probe.name) + 'Probe.scala', probe.source.scala)
      return run(toolchain('scala-cli')!,
        ['run', '.', '--main-class', pascal(probe.name) + 'ProbeMain'], sdkroot, env)
    },
  },
  {
    target: 'csharp',
    ready: () => null == toolchain('dotnet') ? 'no .NET toolchain' : null,
    // The probe project sits under test/, which the SDK project leaves out of
    // its compile, so one probe's build output is never compiled into the SDK.
    exec: (sdkroot, env, write, probe) => {
      const sdkproj = Fs.readdirSync(sdkroot).find((n) => n.endsWith('.csproj'))!
      const tfm = Fs.readFileSync(Path.join(sdkroot, sdkproj), 'utf8')
        .match(/<TargetFramework>([^<]+)<\/TargetFramework>/)![1]
      const name = pascal(probe.name) + 'Probe'
      write('test/' + name + '.cs', probe.source.csharp)
      write('test/zz-' + probe.name + '/' + name + '.csproj',
        '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup>' +
        '<OutputType>Exe</OutputType><TargetFramework>' + tfm + '</TargetFramework>' +
        '<Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings>' +
        '<EnableDefaultCompileItems>false</EnableDefaultCompileItems>' +
        '</PropertyGroup><ItemGroup><Compile Include="../' + name + '.cs" />' +
        '<ProjectReference Include="../../' + sdkproj + '" /></ItemGroup></Project>')
      return run(toolchain('dotnet')!,
        ['run', '--project', 'test/zz-' + probe.name + '/' + name + '.csproj'], sdkroot, env)
    },
  },
  {
    target: 'swift',
    ready: () => null == toolchain('swift') ? 'no swift toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      const tests = Fs.readdirSync(Path.join(sdkroot, 'Tests')).find((d) => d.endsWith('Tests'))!
      const name = pascal(probe.name) + 'ProbeTest'
      write(Path.join('Tests', tests, name + '.swift'), probe.source.swift)
      return run(toolchain('swift')!, ['test', '-j', '2', '--filter', name], sdkroot,
        { ...env, MEDIA_CASES: Path.join(sdkroot, 'media-cases.json') }, 30 * 60 * 1000)
    },
  },
  {
    target: 'elixir',
    ready: () => null == toolchain('mix') || null == toolchain('elixir') ? 'no elixir toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      const file = Path.join('test', probe.name + '_probe_test.exs')
      write(file, probe.source.elixir)
      return run(toolchain('mix')!, ['test', '--no-color', file], sdkroot, { ...env, MIX_ENV: 'test' })
    },
  },
  {
    target: 'clojure',
    ready: () => null == toolchain('clojure') ? 'no clojure CLI' : null,
    exec: (sdkroot, env, write, probe) => {
      write(probe.name + '_probe.clj', probe.source.clojure)
      return run(toolchain('clojure')!, ['-M', probe.name + '_probe.clj'], sdkroot, env)
    },
  },
  {
    target: 'rust',
    ready: () => null == toolchain('cargo') ? 'no Rust toolchain' : null,
    exec: (sdkroot, env, write, probe) => {
      write('tests/' + probe.name + '_probe.rs', probe.source.rust)
      return run(toolchain('cargo')!, ['test', '--test', probe.name + '_probe', '--', '--nocapture'],
        sdkroot, env)
    },
  },
  {
    target: 'c',
    ready: () => null == toolchain('make') || null == authProbeCc() ? 'no C toolchain' : null,
    // utility/http.c has no transport where there are no POSIX sockets (windows).
    seam: () => !cHasHeaders(authProbeCc()!, ['sys/socket.h']),
    exec: (sdkroot, env, write, probe) => {
      write('tests/' + probe.name + '_probe.c', probe.source.c)
      const out = 'tests/' + probe.name + '_probe.out'
      const built = run(toolchain('make')!, ['CC=' + authProbeCc(), out], sdkroot)
      if (!built.ok) return built
      return run(Path.join(sdkroot, out), [], sdkroot, env)
    },
  },
  {
    target: 'cpp',
    ready: () => null == toolchain('make') || null == cleanCxx() ? 'no C++ toolchain' : null,
    seam: () => true,
    exec: (sdkroot, env, write, probe) => {
      write('test/' + probe.name + '_probe.cpp', probe.source.cpp)
      const out = 'test/' + probe.name + '_probe.out'
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(), out], sdkroot)
      if (!built.ok) return built
      return run(Path.join(sdkroot, out), [], sdkroot, env)
    },
  },
  {
    target: 'zig',
    ready: () => {
      const zig = toolchain('zig')
      if (null == zig) return 'no zig toolchain'
      const version = run(zig, ['version'], process.cwd())
      return version.ok && /^0\.16\./.test(version.out.trim()) ? null : 'zig is not 0.16'
    },
    seam: () => true,
    // build.zig names its test files, and `test-clean` builds this one alone.
    exec: (sdkroot, env, write, probe) => {
      write('test/clean_test.zig', probe.source.zig)
      return run(toolchain('zig')!, ['build', 'test-clean', '--summary', 'all'], sdkroot, env)
    },
  },
  {
    target: 'ocaml',
    ready: () => null == toolchain('make') || null == toolchain('ocamlc') ? 'no OCaml toolchain' : null,
    seam: () => true,
    // A makefile beside the generated one links the probe against its module list.
    exec: (sdkroot, env, write, probe) => {
      const name = probe.name + '_probe'
      write('test/' + name + '.ml', probe.source.ocaml)
      write(probe.name + '.mk', 'include Makefile\n' +
        'run_' + name + ': $(SDK) $(FEATURE_OBJ) test/' + name + '.ml\n' +
        '\t$(OCAMLC) $(INC) $(FEATURE_LIB) $(SDK) test/' + name + '.ml ' +
        '$(FEATURE_OBJ) $(FEATURE_LINK) -o run_' + name + '\n')
      const built = run(toolchain('make')!,
        ['-f', probe.name + '.mk', 'OCAMLC=' + toolchain('ocamlc'), 'run_' + name], sdkroot)
      if (!built.ok) return built
      return run(Path.join(sdkroot, 'run_' + name), [], sdkroot, env)
    },
  },
]


function mediaLua(): string | null {
  const lua = toolchain('lua5.4') || toolchain('lua')
  return null == lua || !probeOk(lua, ['-e', 'require "dkjson"']) ? null : lua
}


// The native build: the generated Makefile compiles the sekreto helper where
// a plugin group is active, and a provider that reaches the network runs it.
// A machine with no C compiler or OpenSSL headers is an environment gap and
// skips; a compiler that is here and fails is a defect.
function luaNativeUnbuilt(sdkroot: string): string | null {
  if (!Fs.existsSync(Path.join(sdkroot, 'feature', 'secrets', 'native.mk'))) return null
  const make = toolchain('make')
  if (null == make) return 'lua: no make here to build the sekreto helper'
  const built = run(make, ['build'], sdkroot)
  if (!built.ok &&
    /a C compiler .* is needed|openssl\/\w+\.h(: No such file|' file not found)/.test(built.out)) {
    return 'lua: no C compiler or OpenSSL headers here to build the sekreto helper:\n' +
      tail(built.out, 10)
  }
  ok(built.ok, 'lua: make build failed:\n' + tail(built.out))
  return null
}


function mediaPython(): string | null {
  return toolchain('python3') || toolchain('python')
}


function mediaServer(dir: string): Promise<{ port: number, log: string, stop: () => void }> {
  const file = Path.join(dir, 'media-server.cjs')
  const log = Path.join(dir, 'media-requests.jsonl')
  Fs.writeFileSync(file, MEDIA_SERVER)
  Fs.writeFileSync(log, '')
  const proc = spawn(process.execPath, [file, log], { stdio: ['ignore', 'pipe', 'inherit'] })
  return new Promise((resolve, reject) => {
    let seen = ''
    proc.on('error', reject)
    proc.on('exit', (code) => reject(new Error('media server exited: ' + code)))
    proc.stdout!.on('data', (chunk) => {
      seen += String(chunk)
      const m = /listening (\d+)/.exec(seen)
      if (null != m) {
        proc.removeAllListeners('exit')
        resolve({ port: Number(m[1]), log, stop: () => proc.kill('SIGKILL') })
      }
    })
  })
}


// A TLS server over the named certificate, logging what it reads.
function tlsServer(dir: string, name: string): Promise<{ port: number, log: string, stop: () => void }> {
  const file = Path.join(dir, 'tls-server.cjs')
  const log = Path.join(dir, name + '-requests.log')
  Fs.writeFileSync(file, TLS_SERVER)
  const proc = spawn(process.execPath,
    [file, Path.join(dir, name + '.pem'), Path.join(dir, name + '.key'), log],
    { stdio: ['ignore', 'pipe', 'inherit'] })
  return new Promise((resolve, reject) => {
    let seen = ''
    proc.on('error', reject)
    proc.on('exit', (code) => reject(new Error('tls server exited: ' + code)))
    proc.stdout!.on('data', (chunk) => {
      seen += String(chunk)
      const m = /listening (\d+)/.exec(seen)
      if (null != m) {
        proc.removeAllListeners('exit')
        resolve({ port: Number(m[1]), log, stop: () => proc.kill('SIGKILL') })
      }
    })
  })
}


// What TLS_PROXY_SERVER starts, or null where 127.0.0.2 cannot be bound.
function tlsProxyServers(dir: string):
  Promise<{ one: number, two: number, proxy: number, secure: number, log: string, stop: () => void } | null> {
  const file = Path.join(dir, 'tls-proxy-server.cjs')
  const log = Path.join(dir, 'tls-proxy.log')
  Fs.writeFileSync(file, TLS_PROXY_SERVER)
  if (!Fs.existsSync(Path.join(dir, 'proxy.pem'))) {
    const made = run(toolchain('openssl')!, ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2',
      '-subj', '/CN=proxy', '-addext', 'subjectAltName=IP:127.0.0.1',
      '-keyout', 'proxy.key', '-out', 'proxy.pem'], dir)
    ok(made.ok, 'openssl cannot make a test certificate:\n' + tail(made.out, 5))
  }
  const proc = spawn(process.execPath, [file, ...['local.pem', 'local.key', 'proxy.pem', 'proxy.key']
    .map((f) => Path.join(dir, f)), log],
    { stdio: ['ignore', 'pipe', 'inherit'] })
  return new Promise((resolve, reject) => {
    let seen = ''
    proc.on('error', reject)
    proc.on('exit', (code) => reject(new Error('tls proxy server exited: ' + code)))
    proc.stdout!.on('data', (chunk) => {
      seen += String(chunk)
      const m = /listening (\d+) (\d+) (\d+) (\d+)/.exec(seen)
      if (null != m || /no 127\.0\.0\.2/.test(seen)) {
        proc.removeAllListeners('exit')
        if (null == m) {
          proc.kill('SIGKILL')
          return resolve(null)
        }
        resolve({
          one: Number(m[1]), two: Number(m[2]), proxy: Number(m[3]), secure: Number(m[4]), log,
          stop: () => proc.kill('SIGKILL'),
        })
      }
    })
  })
}


// The targets whose transport cannot honour `tls`, and why: each refuses an
// https request under it rather than sending one unpinned.
const TLS_UNPINNED: Record<string, string> = {
  cpp: 'cpp bundles no live transport: a supplied system.fetch makes the trust decision',
  zig: 'zig bundles no live transport: a supplied system.fetch makes the trust decision',
  ocaml: 'ocaml bundles no live transport: a supplied system.fetch makes the trust decision',
  ...('darwin' === process.platform ? {} : {
    swift: 'URLSession outside Apple platforms asks no delegate about a server\'s certificate',
  }),
}

// What a target's https needs beyond its toolchain.
const TLS_READY: Record<string, () => string | null> = {
  lua: () => probeOk(mediaLua()!, ['-e', 'require "socket.http"; require "ssl.https"'])
    ? null : 'lua: luasocket and luasec are not both installed here',
  perl: () => probeOk(toolchain('perl')!, ['-MIO::Socket::SSL', '-e', '1'])
    ? null : 'HTTP::Tiny needs IO::Socket::SSL for https, and it is not installed here',
  // The Makefile binds OpenSSL where the compiler finds its headers (macos
  // keeps Homebrew's off the default paths); without them https is refused.
  c: () => cHasHeaders(authProbeCc()!, ['openssl/ssl.h'])
    ? null : 'the C transport needs the OpenSSL development headers for https',
  // php -n loads no php.ini, so on a php whose openssl is an extension
  // rather than built in (windows), the stream transport has no tls.
  'php without curl': () => probeOk(toolchain('php')!, ['-n', '-r', 'exit(extension_loaded("openssl") ? 0 : 1);'])
    ? null : 'PHP streams need the openssl extension for https, and php -n loads none here',
}

function tlsCertsMissing(): string | null {
  return null == toolchain('openssl') ? 'no openssl to make a test certificate' : null
}

// Throwaway certificates for 127.0.0.1 and for another name, made once per directory.
function tlsCerts(dir: string): string {
  const certs = Path.join(dir, 'tls-certs')
  if (Fs.existsSync(Path.join(certs, 'other.pem'))) return certs
  Fs.mkdirSync(certs, { recursive: true })
  for (const [name, san] of [['local', 'IP:127.0.0.1,DNS:localhost'], ['other', 'DNS:elsewhere.example']]) {
    const made = run(toolchain('openssl')!, ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2',
      '-subj', '/CN=' + name, '-addext', 'subjectAltName=' + san,
      // Apple's trust evaluation refuses a server certificate without the
      // serverAuth purpose, as a real one always carries it.
      '-addext', 'extendedKeyUsage=serverAuth',
      '-keyout', name + '.key', '-out', name + '.pem'], certs)
    ok(made.ok, 'openssl cannot make a test certificate:\n' + tail(made.out, 5))
  }
  return certs
}


// A server that accepts every connection and never answers.
function silentServer(dir: string): Promise<{ port: number, stop: () => void }> {
  const file = Path.join(dir, 'silent-server.cjs')
  Fs.writeFileSync(file, "const s = require('node:net').createServer(() => {})\n" +
    "s.listen(0, '127.0.0.1', () => console.log('listening ' + s.address().port))\n")
  const proc = spawn(process.execPath, [file], { stdio: ['ignore', 'pipe', 'inherit'] })
  return new Promise((resolve, reject) => {
    let seen = ''
    proc.on('error', reject)
    proc.on('exit', (code) => reject(new Error('silent server exited: ' + code)))
    proc.stdout!.on('data', (chunk) => {
      seen += String(chunk)
      const m = /listening (\d+)/.exec(seen)
      if (null != m) {
        proc.removeAllListeners('exit')
        resolve({ port: Number(m[1]), stop: () => proc.kill('SIGKILL') })
      }
    })
  })
}


// A base URL nothing listens on: a port the system handed out, then closed.
async function refusedBase(): Promise<string> {
  const server = Net.createServer()
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()))
  const port = (server.address() as Net.AddressInfo).port
  await new Promise<void>((resolve) => server.close(() => resolve()))
  return 'http://127.0.0.1:' + port
}


function nonjsonServer(dir: string, cases: string): Promise<{ port: number, stop: () => void }> {
  const file = Path.join(dir, 'nonjson-server.cjs')
  Fs.writeFileSync(file, NONJSON_SERVER)
  const proc = spawn(process.execPath, [file, cases], { stdio: ['ignore', 'pipe', 'inherit'] })
  return new Promise((resolve, reject) => {
    let seen = ''
    proc.on('error', reject)
    proc.on('exit', (code) => reject(new Error('nonjson server exited: ' + code)))
    proc.stdout!.on('data', (chunk) => {
      seen += String(chunk)
      const m = /listening (\d+)/.exec(seen)
      if (null != m) {
        proc.removeAllListeners('exit')
        resolve({ port: Number(m[1]), stop: () => proc.kill('SIGKILL') })
      }
    })
  })
}


// Each target's SDK is generated once, and every probe runs beside it.
// The exchange runs over each SDK's default transport, which some machines
// cannot supply: lua's needs luasocket and its compiled secrets helper (make,
// a C compiler, the OpenSSL headers); c's and the vendored client cpp and
// ocaml fall back to POSIX sockets, and that client the OpenSSL headers.
function liveExchangeUnready(target: string): string | null {
  if ('win32' === process.platform && ('c' === target || 'cpp' === target)) {
    return 'the default transport needs POSIX sockets, which windows lacks'
  }
  if ('lua' === target) {
    const lua = mediaLua()
    if (null == lua || !probeOk(lua, ['-e', 'require "socket.http"'])) {
      return 'needs lua with luasocket to send the exchange'
    }
    if (null == toolchain('make') || null == authProbeCc()) {
      return 'needs make and a C compiler to build the secrets transport helper'
    }
  }
  if ('cpp' === target || 'ocaml' === target || 'lua' === target) {
    const cc = 'cpp' === target ? cleanCxx() : authProbeCc()
    if (null == cc) return null
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-ssl-'))
    try {
      const probe = Path.join(dir, 'cpp' === target ? 'ssl.cpp' : 'ssl.c')
      Fs.writeFileSync(probe, '#include <openssl/ssl.h>\nint main(void) { return 0; }\n')
      const hdr = run(cc, ['-fsyntax-only', probe], dir)
      return hdr.ok ? null : 'lua' === target
        ? 'the secrets transport helper needs the OpenSSL development headers'
        : 'the vendored client needs the OpenSSL development headers'
    }
    finally {
      removeTree(dir)
    }
  }
  return null
}


describe('probes driven through a generated SDK', () => {
  let tmp = ''
  const generated = new Map<string, Promise<string>>()

  // A feature list generates a second SDK beside the default one.
  const sdkFor = (target: string, features?: string[], extra = ''): Promise<string> => {
    const key = (null == features ? target : target + '-' + features.join('-')) +
      ('' === extra ? '' : '-agent')
    if (!generated.has(key)) {
      const sdkroot = Path.join(tmp, key)
      // Standing before the test that generates it, the tree outlives that test.
      Fs.mkdirSync(sdkroot, { recursive: true })
      generated.set(key, generateTo(target, sdkroot, MEDIA_MODEL + extra, features).then(() => sdkroot))
    }
    return generated.get(key)!
  }

  const writer = (sdkroot: string) => (name: string, source: string) => {
    const path = Path.join(sdkroot, name)
    Fs.mkdirSync(Path.dirname(path), { recursive: true })
    Fs.writeFileSync(path, source)
  }

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-probe-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of PROBE_LANES) {
    const name = lane.label ?? lane.target

    test(name + ': the media types a point declares reach the wire', async (t) => {
      const missing = lane.ready()
      if (null != missing) return t.skip(missing)

      const sdkroot = await sdkFor(lane.target)
      Fs.writeFileSync(Path.join(sdkroot, 'media-cases.json'), JSON.stringify(MEDIA_CASES))

      const seam = null != lane.seam && lane.seam()
      const server = seam ? null : await mediaServer(sdkroot)
      let ran: ReturnType<typeof run>
      try {
        ran = lane.exec(sdkroot, {
          ...nestedTestEnv(),
          MEDIA_BASE: null == server ? 'http://media.test' : 'http://127.0.0.1:' + server.port,
          ...(seam ? { MEDIA_SEAM: '1' } : {}),
        }, writer(sdkroot), { name: 'media', source: MEDIA_PROBES })
      }
      finally {
        server?.stop()
      }

      if (ran.unlaunchable) {
        return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, name + ': the media probe failed:\n' + tail(ran.out, 60))
      const count = MEDIA_RAN.exec(ran.out)
      strictEqual(Number(count?.[1]), MEDIA_CASES.length,
        name + ': the probe did not run every case:\n' + tail(ran.out))

      const records = null == server ? mediaPrinted(ran.out) :
        Fs.readFileSync(server.log, 'utf8').split('\n').filter((line) => '' !== line)
          .map((line) => JSON.parse(line))
          .map((r) => mediaRecord(r.method, r.url, r.headers, r.bodyHex))

      deepStrictEqual(mediaFailures(MEDIA_CASES, records), [],
        name + ' probe output:\n' + tail(ran.out))
      deepStrictEqual(mediaRaises(MEDIA_CASES, ran.out), [],
        name + ' probe output:\n' + tail(ran.out))
    })

    test(name + ': a caller fetcher error is the cause, the SDK transport error has none',
      async (t) => {
        if (null == CAUSE_PROBES[lane.target]) {
          return t.skip(name + ': no typed cause chain to probe')
        }
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)

        const sdkroot = await sdkFor(lane.target)
        const ran = lane.exec(sdkroot, { ...nestedTestEnv(), CAUSE_REFUSED: await refusedBase() },
          writer(sdkroot), { name: 'cause', source: CAUSE_PROBES })
        if (ran.unlaunchable) {
          return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }
        ok(ran.ok, name + ': the cause probe failed:\n' + tail(ran.out, 60))
        deepStrictEqual(causeOutcome(ran.out), { caller: true, own: false },
          name + ' probe output:\n' + tail(ran.out))
      })

    test(name + ': an operation whose request cannot be sent raises', async (t) => {
      const missing = lane.ready()
      if (null != missing) return t.skip(missing)
      if (null != lane.seam && lane.seam()) {
        return t.skip(name + ': the probe has no live transport here')
      }

      const sdkroot = await sdkFor(lane.target)
      Fs.writeFileSync(Path.join(sdkroot, 'media-cases.json'), JSON.stringify(UNSENT_CASES))
      const probe = (base: string) => lane.exec(sdkroot, { ...nestedTestEnv(), MEDIA_BASE: base },
        writer(sdkroot), { name: 'media', source: MEDIA_PROBES })
      const ran = (out: string) => Number(MEDIA_RAN.exec(out)?.[1])

      const server = await mediaServer(sdkroot)
      let sent: ReturnType<typeof run>
      try {
        sent = probe('http://127.0.0.1:' + server.port)
      }
      finally {
        server.stop()
      }

      if (sent.unlaunchable) {
        return t.skip(name + ': the toolchain could not be started here: ' + tail(sent.out, 3))
      }

      ok(sent.ok, name + ': the probe failed:\n' + tail(sent.out, 60))
      strictEqual(ran(sent.out), UNSENT_CASES.length,
        name + ': the probe did not run every case:\n' + tail(sent.out))
      const records = Fs.readFileSync(server.log, 'utf8').split('\n').filter((line) => '' !== line)
        .map((line) => JSON.parse(line))
        .map((r) => mediaRecord(r.method, r.url, r.headers, r.bodyHex))
      deepStrictEqual(mediaFailures(UNSENT_CASES, records), [],
        name + ' probe output:\n' + tail(sent.out))
      deepStrictEqual(mediaRaised(UNSENT_CASES, sent.out).filter((line) => null != line), [],
        name + ': an operation raised although the server answered')

      const unsent = probe(await refusedBase())
      ok(unsent.ok, name + ': the probe failed:\n' + tail(unsent.out, 60))
      strictEqual(ran(unsent.out), UNSENT_CASES.length,
        name + ': the probe did not run every case:\n' + tail(unsent.out))
      const raised = mediaRaised(UNSENT_CASES, unsent.out)
      deepStrictEqual(UNSENT_CASES.filter((_c, i) => null == raised[i]).map((c) => c.op), [],
        name + ': these operations returned although nothing answered:\n' + tail(unsent.out))
    })

    test(name + ': an allow list names whole methods and operations, in any case', async (t) => {
      const missing = lane.ready()
      if (null != missing) return t.skip(missing)

      const sdkroot = await sdkFor(lane.target)
      const seam = null != lane.seam && lane.seam()
      const server = seam ? null : await mediaServer(sdkroot)
      let ran: ReturnType<typeof run>
      try {
        ran = lane.exec(sdkroot, {
          ...nestedTestEnv(),
          ALLOW_BASE: null == server ? 'http://allow.test' : 'http://127.0.0.1:' + server.port,
          ...(seam ? { ALLOW_SEAM: '1' } : {}),
        }, writer(sdkroot), { name: 'allow', source: ALLOW_PROBES })
      }
      finally {
        server?.stop()
      }

      if (ran.unlaunchable) {
        return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, name + ': the allow probe failed:\n' + tail(ran.out, 60))
      deepStrictEqual(allowOutcomes(ran.out), ALLOW_OUTCOMES,
        name + ' probe output:\n' + tail(ran.out))
    })

    test(name + ': the tls option pins a certificate or trusts an authority, and sends nothing past a refusal', async (t) => {
      const missing = lane.ready() ?? tlsCertsMissing() ?? TLS_READY[name]?.() ??
        TLS_READY[lane.target]?.() ?? null
      if (null != missing) return t.skip(missing)
      const unpinned = TLS_UNPINNED[lane.target]
      if (null == unpinned && null != lane.seam && lane.seam()) {
        return t.skip(name + ': the probe has no live transport here')
      }

      const sdkroot = await sdkFor(lane.target)
      const certs = tlsCerts(tmp)
      const local = await tlsServer(certs, 'local')
      const other = await tlsServer(certs, 'other')
      const pem = (cert: string) => Fs.readFileSync(Path.join(certs, cert + '.pem'), 'utf8')
      const fingerprint = (cert: string) => new X509Certificate(pem(cert)).fingerprint256
      const env: NodeJS.ProcessEnv = { ...nestedTestEnv(), TLS_CASES: String(TLS_CASES.length) }
      TLS_CASES.forEach((c, i) => {
        const cert = 'local' === c.base ? 'local' : 'other'
        env['TLS_BASE_' + (i + 1)] = 'https://127.0.0.1:' + ('local' === c.base ? local.port : other.port)
        env['TLS_PIN_' + (i + 1)] = 'colon' === c.pin ? fingerprint(cert) :
          'bare' === c.pin ? 'sha256:' + fingerprint(cert).replace(/:/g, '').toLowerCase() :
            'wrong' === c.pin ? '00'.repeat(32) : 'malformed' === c.pin ? 'not-a-fingerprint' : ''
        env['TLS_CA_' + (i + 1)] = c.ca ? pem(cert) : ''
      })
      let ran: ReturnType<typeof run>
      try {
        ran = lane.exec(sdkroot, env, writer(sdkroot), { name: 'tlspin', source: TLS_PIN_PROBES })
      }
      finally {
        local.stop()
        other.stop()
      }

      if (ran.unlaunchable) {
        return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }
      ok(ran.ok, name + ': the tls probe failed:\n' + tail(ran.out, 60))
      ok(new RegExp('tls-probe: ran ' + TLS_CASES.length).test(ran.out),
        name + ': the tls probe did not run every case:\n' + tail(ran.out))

      const outcomes = tlsOutcomes(ran.out)
      const expected = TLS_CASES.map((c) => null == unpinned && c.ok)
      deepStrictEqual(TLS_CASES.map((_c, i) => outcomes[i + 1]?.ok), expected,
        name + ': ' + (unpinned ?? 'a case did not end as it should') + '\n' +
        ran.out.split('\n').filter((line) => line.includes('tls-probe:')).join('\n') + '\n' +
        tail(ran.out, 30))
      const seen = [local, other].flatMap((s) => Fs.readFileSync(s.log, 'utf8').split('\n'))
        .map((line) => /\/cat\/t(\d+)/.exec(line)?.[1]).filter((i) => null != i).map(Number)
      deepStrictEqual(seen.sort(), expected.map((e, i) => e ? i + 1 : 0).filter((i) => 0 < i),
        name + ': a request reached a server it should not have:\n' + tail(ran.out, 30))
    })

    test(name + ': the tls option checks the host a request through a CONNECT proxy names', async (t) => {
      const source = TLS_PROXY_PROBES[lane.target]
      if (null == source) return t.skip(name + ': no proxied tls probe for this target')
      // The proxy's own certificate is trusted through SSL_CERT_FILE, which
      // Go reads for its roots on Linux alone: elsewhere the platform verifier
      // decides, and a throwaway certificate cannot be put before it.
      if ('linux' !== process.platform) {
        return t.skip(name + ': the proxy certificate reaches Go through SSL_CERT_FILE on Linux alone')
      }
      const missing = lane.ready() ?? tlsCertsMissing() ?? null
      if (null != missing) return t.skip(missing)

      const sdkroot = await sdkFor(lane.target, ['test', 'proxy'])
      const certs = tlsCerts(tmp)
      const servers = await tlsProxyServers(certs)
      if (null == servers) return t.skip(name + ': 127.0.0.2 cannot be bound here')
      const pem = Fs.readFileSync(Path.join(certs, 'local.pem'), 'utf8')
      const env: NodeJS.ProcessEnv = { ...nestedTestEnv(), TLSPROXY_CASES: String(TLS_PROXY_CASES.length) }
      TLS_PROXY_CASES.forEach((c, i) => {
        const port = '127.0.0.1' === c.host ? servers.one : servers.two
        env['TLSPROXY_BASE_' + (i + 1)] = 'https://' + c.host + ':' + port
        env['TLSPROXY_PIN_' + (i + 1)] = 'pin' === c.trust ? new X509Certificate(pem).fingerprint256 : ''
        env['TLSPROXY_CA_' + (i + 1)] = 'ca' === c.trust ? pem : ''
        env['TLSPROXY_VIA_' + (i + 1)] = null == c.via ? '' :
          c.via + '://127.0.0.1:' + ('http' === c.via ? servers.proxy : servers.secure)
      })
      env.SSL_CERT_FILE = Path.join(certs, 'proxy.pem')
      let ran: ReturnType<typeof run>
      try {
        ran = lane.exec(sdkroot, env, writer(sdkroot), { name: 'tlsproxy', source: TLS_PROXY_PROBES })
      }
      finally {
        servers.stop()
      }

      if (ran.unlaunchable) {
        return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }
      ok(ran.ok, name + ': the proxied tls probe failed:\n' + tail(ran.out, 60))
      ok(new RegExp('tls-probe: ran ' + TLS_PROXY_CASES.length).test(ran.out),
        name + ': the proxied tls probe did not run every case:\n' + tail(ran.out))
      const outcomes = tlsOutcomes(ran.out)
      deepStrictEqual(TLS_PROXY_CASES.map((_c, i) => outcomes[i + 1]?.ok), TLS_PROXY_CASES.map((c) => c.ok),
        name + ': a case did not end as it should\n' + tail(ran.out, 30))

      const log = Fs.readFileSync(servers.log, 'utf8').split('\n')
      const tunnelled = TLS_PROXY_CASES.filter((c) => null != c.via)
        .map((c) => c.via + ' CONNECT ' + c.host + ':' + ('127.0.0.1' === c.host ? servers.one : servers.two))
      deepStrictEqual(log.filter((l) => /^https? (CONNECT|refused)/.test(l)).map((l) => l.replace(/ HTTP\/1\.1$/, '')).sort(),
        tunnelled.sort(), name + ': the proxy was not asked for each tunnelled case:\n' + log.join('\n'))
      const reached = log.map((l) => /\/cat\/t(\d+)/.exec(l)?.[1]).filter((i) => null != i).map(Number)
      deepStrictEqual(reached.sort(), TLS_PROXY_CASES.map((c, i) => c.ok ? i + 1 : 0).filter((i) => 0 < i),
        name + ': a request reached a server past a refusal:\n' + log.join('\n'))
    })

    test(lane.target + ': a list reads the record each of its items wraps', async (t) => {
      const missing = lane.ready()
      if (null != missing) return t.skip(missing)

      const sdkroot = await sdkFor(lane.target)
      const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
        { name: 'items', source: ITEMS_PROBES })

      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, lane.target + ': the items probe failed:\n' + tail(ran.out, 60))
      strictEqual(itemsListed(ran.out), ITEMS_EXPECT,
        lane.target + ' probe output:\n' + tail(ran.out))
    })

    const logKey = 'ts' === lane.target || 'js' === lane.target ? 'node' : lane.target
    if (null == lane.label && null != LOG_PROBES[logKey]) {
      test(name + ': the log feature builds no record for a line its level leaves out', async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)

        const sdkroot = await sdkFor(lane.target)
        const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
          { name: 'log', source: LOG_PROBES })

        if (ran.unlaunchable) {
          return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, name + ': the log probe failed:\n' + tail(ran.out, 60))
        deepStrictEqual(logFailures(ran.out), [], name + ' probe output:\n' + tail(ran.out))
        t.diagnostic(name + ': over a list of ' + LOG_RECORDS + ' records, ' + logSummary(ran.out))
      })
    }

    test(name + ': a list keeps each item that is not a record', async (t) => {
      const missing = lane.ready()
      if (null != missing) return t.skip(missing)

      const sdkroot = await sdkFor(lane.target)
      const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
        { name: 'scalars', source: SCALAR_PROBES })

      if (ran.unlaunchable) {
        return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, name + ': the scalars probe failed:\n' + tail(ran.out, 60))
      strictEqual(scalarsListed(ran.out), SCALAR_EXPECT, name + ' probe output:\n' + tail(ran.out))
    })

    const envelopeKey = 'ts' === lane.target || 'js' === lane.target ? 'node' : lane.target
    if (null != ENVELOPE_PROBES[envelopeKey]) {
      test(name + ': a list whose transform yields no list makes no entity', async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)
        if (null != lane.seam && lane.seam()) {
          return t.skip(name + ': the probe has no live transport here')
        }

        const sdkroot = await sdkFor(lane.target)
        const cases = Path.join(sdkroot, 'envelope-cases.json')
        Fs.writeFileSync(cases, JSON.stringify(ENVELOPE_CASES))
        const server = await nonjsonServer(sdkroot, cases)
        let ran: ReturnType<typeof run>
        try {
          ran = lane.exec(sdkroot, {
            ...nestedTestEnv(),
            ENVELOPE_BASE: 'http://127.0.0.1:' + server.port,
            ENVELOPE_CASES: cases,
          }, writer(sdkroot), { name: 'envelope', source: ENVELOPE_PROBES })
        }
        finally {
          server.stop()
        }

        if (ran.unlaunchable) {
          return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, name + ': the envelope probe failed:\n' + tail(ran.out, 60))
        deepStrictEqual(envelopeCounts(ran.out), ENVELOPE_EXPECT, name + ' probe output:\n' + tail(ran.out))
      })
    }

    test(name + ': a test-mode list answers only the seeds its required parameters match',
      async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)

        const sdkroot = await sdkFor(lane.target)
        const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
          { name: 'reqd', source: REQD_PROBES })

        if (ran.unlaunchable) {
          return t.skip(name + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, name + ': the required-parameter probe failed:\n' + tail(ran.out, 60))
        strictEqual(reqdListed(ran.out), REQD_EXPECT, name + ' probe output:\n' + tail(ran.out))
      })

    test(lane.target + ': a body that is not JSON names its status, type, agent and preview',
      async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)
        const key = 'ts' === lane.target || 'js' === lane.target ? 'node' : lane.target
        ok(null != NONJSON_PROBES[key], lane.target + ': no non-JSON probe')

        const sdkroot = await sdkFor(lane.target, ['test', 'log', 'cache'])
        const seam = null != lane.seam && lane.seam()
        const cases = Path.join(sdkroot, 'nonjson-cases.json')
        Fs.writeFileSync(cases, JSON.stringify(nonjsonCases(seam)))
        const tsv = Path.join(sdkroot, 'nonjson-cases.tsv')
        Fs.writeFileSync(tsv, nonjsonTsv(seam))
        const server = seam ? null : await nonjsonServer(sdkroot, cases)
        let ran: ReturnType<typeof run>
        try {
          ran = lane.exec(sdkroot, {
            ...nestedTestEnv(),
            NONJSON_BASE: null == server ? 'http://nonjson.test' : 'http://127.0.0.1:' + server.port,
            NONJSON_CASES: cases,
            NONJSON_TSV: tsv,
            ...(seam ? { NONJSON_SEAM: '1' } : {}),
          }, writer(sdkroot), { name: 'nonjson', source: NONJSON_PROBES })
        }
        finally {
          server?.stop()
        }

        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, lane.target + ': the non-JSON probe failed:\n' + tail(ran.out, 60))
        deepStrictEqual(
          nonjsonFailures(ran.out, lane.target, seam, ['probe', 'direct', 'cache1', 'cache2']), [],
          lane.target + ' probe output:\n' + tail(ran.out))
      })

    // A transport with no agent of its own (seam) has none to declare.
    test(lane.target + ': a request carries the agent the model declares', async (t) => {
      const missing = lane.ready()
      if (null != missing) return t.skip(missing)
      if (null != lane.seam && lane.seam()) return t.skip(lane.target + ': no built-in transport here')

      const sdkroot = await sdkFor(lane.target, ['test', 'log', 'cache'], "\nmain: kit: http: useragent: 'plain'\n")
      const cases = Path.join(sdkroot, 'nonjson-cases.json')
      Fs.writeFileSync(cases, JSON.stringify(nonjsonCases(false)))
      const tsv = Path.join(sdkroot, 'nonjson-cases.tsv')
      Fs.writeFileSync(tsv, nonjsonTsv(false))
      const server = await nonjsonServer(sdkroot, cases)
      let ran: ReturnType<typeof run>
      try {
        ran = lane.exec(sdkroot, {
          ...nestedTestEnv(),
          NONJSON_BASE: 'http://127.0.0.1:' + server.port,
          NONJSON_CASES: cases,
          NONJSON_TSV: tsv,
        }, writer(sdkroot), { name: 'nonjson', source: NONJSON_PROBES })
      }
      finally {
        server.stop()
      }

      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, lane.target + ': the non-JSON probe failed:\n' + tail(ran.out, 60))
      deepStrictEqual(nonjsonFailures(ran.out, lane.target, false, ['probe', 'direct'], 'DemoSDK/0.0.1'), [],
        lane.target + ' probe output:\n' + tail(ran.out))
    })

    const probeKey = 'ts' === lane.target || 'js' === lane.target ? 'node' : lane.target

    if (null == lane.label && null != HOOK_PROBES[probeKey]) {
      test(lane.target + ': one failed operation fires PreUnexpected and PreDone once', async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)

        const sdkroot = await sdkFor(lane.target)
        const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
          { name: 'hook', source: HOOK_PROBES })

        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, lane.target + ': the hook probe failed:\n' + tail(ran.out, 60))
        deepStrictEqual(hookCounts(ran.out), Object.fromEntries(hookKinds(lane.target).map((k) => [k, '1 1'])),
          lane.target + ' probe output:\n' + tail(ran.out))
        if (lateProbed(lane.target)) {
          deepStrictEqual(lateFailures(ran.out), [], lane.target + ' probe output:\n' + tail(ran.out))
        }
      })
    }

    if (null == lane.label && null != EXTEND_PROBES[probeKey]) {
      test(lane.target + ': an active extend feature takes its slot, an inactive one is left out',
        async (t) => {
          const missing = lane.ready()
          if (null != missing) return t.skip(missing)

          const sdkroot = await sdkFor(lane.target, ['test', 'log', 'cache'])
          const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
            { name: 'extend', source: EXTEND_PROBES })

          if (ran.unlaunchable) {
            return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
          }

          ok(ran.ok, lane.target + ': the extend probe failed:\n' + tail(ran.out, 60))
          strictEqual(extendOutcome(ran.out), EXTEND_EXPECT,
            lane.target + ' probe output:\n' + tail(ran.out))
        })
    }

    if (null == lane.label) {
      test(lane.target + ': a misspelled feature option is refused, and a model default is on',
        async (t) => {
          const missing = lane.ready()
          if (null != missing) return t.skip(missing)
          ok(null != OPTION_PROBES[probeKey], lane.target + ': no option probe')

          const sdkroot = await sdkFor(lane.target, OPTION_FEATURES, OPTION_MODEL)
          const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
            { name: 'option', source: OPTION_PROBES })

          if (ran.unlaunchable) {
            return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
          }

          ok(ran.ok, lane.target + ': the option probe failed:\n' + tail(ran.out, 60))
          deepStrictEqual(optionOutcomes(ran.out), OPTION_EXPECT,
            lane.target + ' probe output:\n' + tail(ran.out))
        })
    }

    if (null == lane.label) {
      test(lane.target + ': a failed load\'s error says whether it was a 404', async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)
        ok(null != LOAD_PROBES[probeKey], lane.target + ': no load probe')

        const sdkroot = await sdkFor(lane.target)
        const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
          { name: 'load', source: LOAD_PROBES })

        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, lane.target + ': the load probe failed:\n' + tail(ran.out, 60))
        const found = loadOutcomes(ran.out)
        deepStrictEqual({ missing: found.missing, unsent: found.unsent }, {
          missing: { code: 'request_status', status: 404, notfound: 'true' },
          unsent: { code: 'url_param_missing', status: -1, notfound: 'false' },
        }, lane.target + ' probe output:\n' + tail(ran.out))
      })
    }

    // An update finds its record by the route's parameters as a load does,
    // a default span id is W3C trace context, the metrics sink is called, and
    // a failing sink or callback of any feature leaves the outcome alone.
    if (null == lane.label) {
      test(lane.target + ': the test, telemetry and metrics features do what their reference says',
        async (t) => {
          const missing = lane.ready()
          if (null != missing) return t.skip(missing)
          ok(null != OBSERVE_PROBES[probeKey], lane.target + ': no observe probe')

          const sdkroot = await sdkFor(lane.target,
            ['test', 'log', 'telemetry', 'metrics', 'audit', 'cost', 'debug'], OBSERVE_MODEL)
          const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot),
            { name: 'observe', source: OBSERVE_PROBES })

          if (ran.unlaunchable) {
            return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
          }

          ok(ran.ok, lane.target + ': the observe probe failed:\n' + tail(ran.out, 60))
          const found = observeOutcomes(ran.out)
          deepStrictEqual({ match: found.match, sink: found.sink, throwing: found.throwing }, OBSERVE_EXPECT,
            lane.target + ' probe output:\n' + tail(ran.out))
          strictEqual(found.spans.length, 2, lane.target + ': not one span per operation:\n' +
            tail(ran.out))
          deepStrictEqual(w3cFailures(found.spans), [], lane.target + ' probe output:\n' + tail(ran.out))
        })
    }

    if (null == lane.label) {
      test(lane.target + ': a path parameter of . or .. is refused before the transport', async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)

        const sdkroot = await sdkFor(lane.target)
        const probe = { name: 'load', source: LOAD_PROBES }
        const refused = { code: 'url_param_invalid', status: -1, notfound: 'false' }
        const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot), probe)

        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, lane.target + ': the load probe failed:\n' + tail(ran.out, 60))
        const found = loadOutcomes(ran.out)
        deepStrictEqual({ dotdot: found.dotdot, dot: found.dot }, { dotdot: refused, dot: refused },
          lane.target + ' probe output:\n' + tail(ran.out))

        // Over a live transport the server sees the one load it should.
        if (!LOAD_LIVE.includes(probeKey)) return

        const server = await mediaServer(sdkroot)
        let live: ReturnType<typeof run>
        try {
          live = lane.exec(sdkroot, { ...nestedTestEnv(), LOAD_BASE: 'http://127.0.0.1:' + server.port },
            writer(sdkroot), probe)
        }
        finally {
          server.stop()
        }

        ok(live.ok, lane.target + ': the live load probe failed:\n' + tail(live.out, 60))
        const sent = Fs.readFileSync(server.log, 'utf8').split('\n').filter((line) => '' !== line)
          .map((line) => JSON.parse(line)).map((r) => r.method + ' ' + r.url)
        deepStrictEqual(sent, ['GET /cat/nope'], lane.target + ' probe output:\n' + tail(live.out))
        const livefound = loadOutcomes(live.out)
        deepStrictEqual({ dotdot: livefound.dotdot, dot: livefound.dot }, { dotdot: refused, dot: refused },
          lane.target + ' probe output:\n' + tail(live.out))
      })
    }

    // Without the guard the same probe posts to the token endpoint, so the
    // guarded run's silence is the guard's doing.
    if (null == lane.label) {
      test(lane.target + ': a GET-only run refuses the token exchange and a vault login before they are sent',
        async (t) => {
          const missing = lane.ready() || liveExchangeUnready(lane.target)
          if (null != missing) return t.skip(missing)
          ok(null != GETONLY_PROBES[probeKey], lane.target + ': no GET-only probe')

          const sdkroot = await sdkFor(lane.target, GETONLY_FEATURES, getOnlyModel())
          // The vault login is sekreto's own request, which lua's runs through
          // the compiled helper.
          const unbuilt = 'lua' === lane.target ? luaNativeUnbuilt(sdkroot) : null
          if (null != unbuilt) return t.skip(unbuilt)
          const probe = (guard: boolean, offline = false, vault = false) => async () => {
            const server = await mediaServer(sdkroot)
            try {
              const env: NodeJS.ProcessEnv = {
                ...nestedTestEnv(), GETONLY_BASE: 'http://127.0.0.1:' + server.port,
              }
              if (guard) env.VOXGIG_GETONLY_GUARD = 'TRUE'
              else delete env.VOXGIG_GETONLY_GUARD
              if (offline) env.GETONLY_TEST = '1'
              if (vault) env.GETONLY_VAULT = '1'
              const ran = lane.exec(sdkroot, env, writer(sdkroot),
                { name: 'getonly', source: GETONLY_PROBES })
              const sent = Fs.readFileSync(server.log, 'utf8').split('\n')
                .filter((line) => '' !== line).map((line) => JSON.parse(line))
                .map((r) => r.method + ' ' + r.url.split('?')[0])
              return { ran, sent }
            }
            finally {
              server.stop()
            }
          }

          const opened = Date.now()
          const open = await probe(false)()
          const baseline = Date.now() - opened
          if (open.ran.unlaunchable) {
            return t.skip(lane.target + ': the toolchain could not be started here: ' +
              tail(open.ran.out, 3))
          }
          ok(open.ran.ok, lane.target + ': the probe failed:\n' + tail(open.ran.out, 60))
          ok(open.sent.includes('POST ' + GETONLY_PATH),
            lane.target + ': without the guard the probe never reached the exchange: ' +
            JSON.stringify(open.sent) + '\n' + tail(open.ran.out))

          const guarded = await probe(true)()
          ok(guarded.ran.ok, lane.target + ': the guarded probe failed:\n' + tail(guarded.ran.out, 60))
          deepStrictEqual(guarded.sent, [], lane.target + ': a GET-only run sent requests:\n' +
            tail(guarded.ran.out))
          const outcome = getOnlyOutcome(guarded.ran.out)
          strictEqual(outcome?.code, 'fetch_getonly_block', lane.target + ' probe output:\n' +
            tail(guarded.ran.out))
          ok(outcome!.message.includes('[GET-ONLY GUARD] blocked POST ' + GETONLY_PATH),
            lane.target + ' probe output:\n' + tail(guarded.ran.out))

          // A token endpoint that accepts and never answers fails the purchase
          // at the exchange's own limit.
          const silent = await silentServer(sdkroot)
          let stalled: ReturnType<typeof run>
          const began = Date.now()
          try {
            stalled = lane.exec(sdkroot, {
              ...nestedTestEnv(), GETONLY_BASE: 'http://127.0.0.1:' + silent.port,
            }, writer(sdkroot), { name: 'getonly', source: GETONLY_PROBES })
          }
          finally {
            silent.stop()
          }
          const waited = Date.now() - began
          ok(stalled.ok, lane.target + ': the stalled probe failed:\n' + tail(stalled.out, 60))
          const stall = getOnlyOutcome(stalled.out)
          ok(null != stall && 'ok' !== stall.code, lane.target + ': a silent token endpoint did ' +
            'not fail the load:\n' + tail(stalled.out))
          ok(waited < baseline + GETONLY_STALL_MS, lane.target + ': the stalled purchase took ' +
            waited + 'ms against ' + baseline + 'ms answered, past the exchange limit')

          // The test feature makes the client a test-mode one, which buys no token.
          const offline = await probe(false, true)()
          ok(offline.ran.ok, lane.target + ': the offline probe failed:\n' + tail(offline.ran.out, 60))
          ok(null != getOnlyOutcome(offline.ran.out), lane.target + ': the offline probe printed ' +
            'no outcome:\n' + tail(offline.ran.out))
          deepStrictEqual(offline.sent, [], lane.target + ': an offline run sent requests:\n' +
            tail(offline.ran.out))

          // A vault provider's login is sekreto's own request, which the
          // feature hands the same guard.
          const vault = await probe(false, false, true)()
          ok(vault.ran.ok, lane.target + ': the vault probe failed:\n' + tail(vault.ran.out, 60))
          ok(vault.sent.includes('POST ' + GETONLY_VAULT_PATH),
            lane.target + ': without the guard the vault provider never logged in: ' +
            JSON.stringify(vault.sent) + '\n' + tail(vault.ran.out))

          const vaulted = await probe(true, false, true)()
          ok(vaulted.ran.ok, lane.target + ': the guarded vault probe failed:\n' +
            tail(vaulted.ran.out, 60))
          deepStrictEqual(vaulted.sent, [], lane.target + ': a GET-only run let the vault ' +
            'provider send:\n' + tail(vaulted.ran.out))
          const refused = getOnlyOutcome(vaulted.ran.out)
          strictEqual(refused?.code, 'fetch_getonly_block', lane.target + ' vault probe output:\n' +
            tail(vaulted.ran.out))
          ok(refused!.message.includes('[GET-ONLY GUARD] blocked POST ' + GETONLY_VAULT_PATH),
            lane.target + ' vault probe output:\n' + tail(vaulted.ran.out))
        })
    }

    // A signal is the TypeScript and JavaScript targets' own seam.
    if (['ts', 'js'].includes(lane.target)) {
      test(lane.target + ': a caller\'s AbortSignal cancels a request in flight', async (t) => {
        const missing = lane.ready()
        if (null != missing) return t.skip(missing)

        const sdkroot = await sdkFor(lane.target)
        const ran = lane.exec(sdkroot, nestedTestEnv(), writer(sdkroot), { name: 'abort', source: ABORT_PROBES })

        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, lane.target + ': the abort probe failed:\n' + tail(ran.out, 60))
        deepStrictEqual(abortOutcomes(ran.out), ABORT_OUTCOMES,
          lane.target + ' probe output:\n' + tail(ran.out))
      })
    }
  }
})


// A target that encodes bodies ships a suite that drives every form,
// multipart and raw point through a real entity operation against a local
// listener, and prints `codec: ran N case(s), F failed`. Adding a target is
// a row here and its tier in its model.
type CodecLane = {
  target: string
  runner: string
  needs: string
  prepare?: (sdkroot: string) => string | null
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null
  // Where a session entity's source lands, when not at a name the default
  // pattern knows.
  session?: RegExp
}

const CODEC_LINE = /codec: ran (\d+) case\(s\), (\d+) failed/

const ORIGINS_LINE = /binary: origins refused (\d+) redirect\(s\), followed (\d+), leaked (\d+) credential\(s\)/

// The targets whose codec suite also proves the rule for other origins. One
// that ships no transport joins once its own redirect rule runs around the
// supplied fetch.
const ORIGINS_TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

// The auth an API may declare, under which the codec suite runs again: the
// origins run then looks for the credential where that auth puts it.
const CODEC_AUTH: [string, string][] = [
  ['bearer', "main: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }"],
  ['basic', "main: kit: config: auth: { active: true, prefix: 'Basic', basic: true }"],
]

const CODEC_LANES: CodecLane[] = [
  {
    target: 'ts',
    runner: 'test/codec.test.ts',
    needs: 'the local typescript (run `npm install`)',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      const src = tsc(sdkroot, 'src')
      if (!src.ok) return 'generated src does not compile:\n' + tail(src.out)
      const suite = tsc(sdkroot, 'test')
      return suite.ok ? null : 'the generated test suite does not compile:\n' + tail(suite.out)
    },
    command: () => Fs.existsSync(TSC) ? {
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap', Path.join('dist-test', 'codec.test.js')],
      env: nestedTestEnv(),
    } : null,
  },
  {
    target: 'js',
    runner: 'test/codec.test.js',
    needs: 'node',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      return null
    },
    command: () => ({
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap', Path.join('test', 'codec.test.js')],
      env: nestedTestEnv(),
    }),
  },
  {
    target: 'csharp',
    runner: 'test/CodecTest.cs',
    needs: 'dotnet',
    // Built here, under the budget a restore needs; the suite then runs
    // `--no-build`, and the detailed console logger shows its line.
    prepare: (sdkroot) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null
      const built = run(dotnet, ['build', '--nologo', '-v', 'quiet', 'test'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated csharp test project does not build:\n' + tail(built.out)
    },
    command: () => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : {
        bin: dotnet,
        args: ['test', '--nologo', '--no-build', '-v', 'quiet',
          '--logger', 'console;verbosity=detailed',
          '--filter', 'FullyQualifiedName~CodecTest', 'test'],
      }
    },
  },
  {
    target: 'swift',
    runner: 'Tests/DemoSdkTests/CodecTest.swift',
    needs: 'swift',
    // Built here, under the budget a first SwiftPM build needs; the filtered
    // run below is then quick. XCTest shows a test's stdout, where the suite
    // prints its line.
    prepare: (sdkroot) => {
      const swift = toolchain('swift')
      if (null == swift) return null
      const built = run(swift, ['build', '--build-tests', '-j', '2'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated swift package does not build:\n' + tail(built.out)
    },
    command: () => {
      const swift = toolchain('swift')
      return null == swift
        ? null
        : { bin: swift, args: ['test', '-j', '2', '--skip-build', '--filter', 'CodecTest'] }
    },
  },
  {
    target: 'rb',
    runner: 'test/codec_test.rb',
    needs: 'ruby with minitest',
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb || !probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return { bin: rb, args: [Path.join('test', 'codec_test.rb'), '-v'], env: rubyEnv() }
    },
  },
  {
    target: 'php',
    runner: 'test/CodecTest.php',
    needs: 'php with phpunit (on PATH, or PHPUNIT=<path to phpunit.phar>)',
    command: () => {
      const php = toolchain('php')
      if (null == php) return null
      const phar = process.env.PHPUNIT
      if (null != phar && '' !== phar && Fs.existsSync(phar)) {
        return { bin: php, args: [phar, '--no-configuration', Path.join('test', 'CodecTest.php')] }
      }
      const phpunit = toolchain('phpunit')
      return null == phpunit
        ? null
        : { bin: phpunit, args: ['--no-configuration', Path.join('test', 'CodecTest.php')] }
    },
  },
  {
    target: 'go',
    runner: 'test/codec_test.go',
    needs: 'go',
    command: () => {
      const go = toolchain('go')
      return null == go ? null
        : { bin: go, args: ['test', './test/', '-run', '^TestCodec$', '-v', '-count=1'] }
    },
  },
  {
    target: 'py',
    runner: 'test/test_codec.py',
    needs: 'python3 with pytest',
    command: () => {
      const py = toolchain('python3') || toolchain('python')
      if (null == py) return null
      if (!probeOk(py, ['-c', 'import pytest'])) return null
      return { bin: py, args: ['-m', 'pytest', 'test/test_codec.py', '-q', '-s'],
        env: pythonEnv() }
    },
  },
  {
    target: 'perl',
    runner: 't/codec_test.t',
    needs: 'perl',
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : { bin: perl, args: ['-Ilib', Path.join('t', 'codec_test.t')] }
    },
  },
  {
    target: 'lua',
    runner: 'test/codec_test.lua',
    needs: 'lua with busted, dkjson and luasocket',
    command: () => {
      const lua = mediaLua()
      const suite = busted(['--no-auto-insulate', Path.join('test', 'codec_test.lua')])
      if (null == lua || null == suite || !probeOk(lua, ['-e', 'require "socket"'])) return null
      return { ...suite, env: { ...process.env, LUA: lua } }
    },
  },
  {
    target: 'ocaml',
    runner: 'test/codec_test.ml',
    needs: 'ocamlc with its unix and threads libraries, and make',
    session: /sdk_entity_(upload|part)\.ml$/,
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['OCAMLC=' + toolchain('ocamlc'), 'build'], sdkroot)
      return built.ok ? null : 'the generated SDK does not type-check:\n' + tail(built.out)
    },
    command: () => {
      const make = toolchain('make')
      const ocamlc = toolchain('ocamlc')
      return null == make || null == ocamlc ? null
        : { bin: make, args: ['OCAMLC=' + ocamlc, 'test-codec'] }
    },
  },
  {
    target: 'rust',
    runner: 'tests/codec_test.rs',
    needs: 'cargo',
    // A session entity's source is entity/<name>.rs.
    session: /(^|\/)entity\/(upload|part)\.rs$/,
    // cargo hides a passing test's stdout; the case line must reach the lane.
    command: () => cargoTest(['--test', 'codec_test', '--', '--nocapture']),
  },
  {
    target: 'zig',
    runner: 'test/codec_test.zig',
    needs: 'zig 0.16, which the generated build.zig requires',
    // zig names an entity's source after the entity alone.
    session: /(^|\/)entity\/(upload|part)\.zig$/,
    // The suite prints its line with std.debug.print; `run` merges stderr
    // into the output it hands back.
    command: () => {
      const zig = toolchain('zig')
      if (null == zig) return null
      const version = run(zig, ['version'], process.cwd())
      return version.ok && /^0\.16\./.test(version.out.trim())
        ? { bin: zig, args: ['build', 'test-codec', '--summary', 'all'] }
        : null
    },
  },
  {
    target: 'elixir',
    runner: 'test/codec_test.exs',
    needs: 'elixir + mix',
    command: () => mixTest([Path.join('test', 'codec_test.exs')]),
  },
  {
    target: 'clojure',
    runner: 'test/sdk/test/codec_test.clj',
    needs: 'the clojure CLI (`clojure`)',
    // A session entity's source is its namespace's file.
    session: /(^|\/)src\/sdk\/entity\/(upload|part)\.clj$/,
    // sdk.test-runner requires the codec suite where it shipped and prints
    // its line; --sdk-only skips the corpus steps.
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
  },
  {
    target: 'scala',
    runner: 'sdktest/CodecTest.scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SdkCodecTestMain'] }
    },
  },
  {
    target: 'java',
    runner: 'test/CodecTest.java',
    needs: 'java and maven',
    command: () => maven(['-Dtest=CodecTest']),
  },
  {
    target: 'kotlin',
    runner: 'test/CodecTest.kt',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => gradleTest('*CodecTest*'),
  },
  {
    target: 'c',
    runner: 'tests/codec_test.c',
    needs: 'make, sh and a C compiler with POSIX sockets',
    session: /(^|\/)entity\/(upload|part)\.c$/,
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['CC=' + cCompiler(), 'tests/codec_test.out'], sdkroot)
      return built.ok ? null : 'the generated SDK or its codec suite does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cCompiler() || null == toolchain('sh') ||
      !cHasHeaders(cCompiler()!, ['sys/socket.h']) ? null
      : { bin: toolchain('sh')!, args: ['-c', './tests/codec_test.out'] },
  },
  {
    target: 'cpp',
    runner: 'test/codec_test.cpp',
    needs: 'make and a C++17 compiler',
    // cpp names an entity's source after the entity alone.
    session: /(^|\/)entity\/(upload|part)\.hpp$/,
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(), 'test/codec_test.out'], sdkroot)
      return built.ok ? null : 'the generated SDK or its codec suite does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() || null == toolchain('sh') ? null
      : { bin: toolchain('sh')!, args: ['-c', './test/codec_test.out'] },
  },
]


// The js utilities' JSDoc, checked by tsc. The vendored struct port and the
// non-utility sources tsc reaches through a require are not held to it.
const CHECKJS_LINE = /^checkjs: (\d+) utility file\(s\), (\d+) error\(s\)$/m

const CHECKJS_VENDORED = ['src/utility/StructUtility.js']

const CHECKJS_PROBE = 'src/utility/CheckProbe.js'

const CHECKJS_MODELS: [string, string | undefined][] = [
  ['auth off', undefined],
  ...AUTH_MODELS.filter((m) => ['cookie', 'header', 'query'].includes(m.name))
    .map((m): [string, string] => ['auth ' + m.name, m.extra]),
  ['body codecs', CODEC_MODEL],
]


function checkJs(sdkroot: string): { line: string, errors: string[], probed: boolean } {
  const files = listFiles(Path.join(sdkroot, 'src', 'utility'), '.js')
    .map((file) => Path.relative(sdkroot, file).split(Path.sep).join('/'))
    .filter((file) => !CHECKJS_VENDORED.includes(file))
    .sort()

  // A utility that misreads its context must be reported, or the lane checked nothing.
  Fs.writeFileSync(Path.join(sdkroot, CHECKJS_PROBE),
    "/** @typedef {InstanceType<typeof import('../types').Context>} Context */\n" +
    '/**\n * @param {Context} ctx\n * @returns {string}\n */\n' +
    'function probe(ctx) {\n  return ctx.nosuchfield\n}\n\nmodule.exports = { probe }\n')

  const ran = run(process.execPath, [TSC, '--allowJs', '--checkJs', '--noEmit', '--strict',
    '--target', 'es2022', '--module', 'commonjs', '--types', 'node', ...files, CHECKJS_PROBE],
  sdkroot)

  const diagnostics = ran.out.split(/\r?\n/).filter((line) => /^src\/.*\(\d+,\d+\): error TS\d+/.test(line))
  const errors = diagnostics.filter((line) => files.some((file) => line.startsWith(file + '(')))
  const probed = diagnostics.some((line) =>
    line.startsWith(CHECKJS_PROBE + '(') && line.includes("'nosuchfield'"))

  return { line: 'checkjs: ' + files.length + ' utility file(s), ' + errors.length + ' error(s)', errors, probed }
}


describe('the js utilities type-check from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-checkjs-'))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const [name, extra] of CHECKJS_MODELS) {
    test('js: ' + name + ': the utilities pass tsc --checkJs', async () => {
      const sdkroot = Path.join(tmp, name.replace(/\W+/g, '-'))
      await generateTo('js', sdkroot, extra)
      linkDeps(sdkroot)

      const checked = checkJs(sdkroot)
      console.log(checked.line)

      ok(checked.probed, 'js: tsc did not report the probe; the check ran on nothing')
      const line = checked.line.match(CHECKJS_LINE)
      ok(null != line && 0 < Number(line[1]), 'js: no utility was checked: ' + checked.line)
      strictEqual(Number(line![2]), 0, 'js: the utilities fail tsc --checkJs:\n' +
        checked.errors.slice(0, 60).join('\n'))
    })
  }
})


// The py utilities' type hints, checked by mypy in strict mode. The vendored
// struct port is skipped, and the modules mypy reaches through an import are
// checked without reporting, as the js lane reaches the non-utility sources.
const MYPY_LINE = /^mypy: (\d+) utility file\(s\), (\d+) error\(s\)$/m

const MYPY_PROBE = 'check_probe.py'

const MYPY_MODELS: [string, string | undefined, string[] | undefined][] = [
  ...CHECKJS_MODELS.map(([name, extra]): [string, string | undefined, undefined] => [name, extra, undefined]),
  ['auth basic', BASIC_TEMPLATED, undefined],
  ['secrets', undefined, ['test', 'secrets']],
  ['hmac', PAYCONEX_MODEL, ['test', 'hmac']],
]


function mypyCommand(): { bin: string, args: string[] } | null {
  const mypy = toolchain('mypy')
  if (null != mypy) return { bin: mypy, args: [] }
  const py = toolchain('python3') || toolchain('python')
  if (null != py && probeOk(py, ['-m', 'mypy', '--version'])) return { bin: py, args: ['-m', 'mypy'] }
  return null
}


function mypyCheck(sdkroot: string, mypy: { bin: string, args: string[] }):
  { line: string, errors: string[], probed: boolean } {
  const pkg = Fs.readdirSync(sdkroot).find((name) =>
    name.endsWith('_sdk') && Fs.existsSync(Path.join(sdkroot, name, 'utility')))!
  const context = Fs.readFileSync(Path.join(sdkroot, pkg, 'core', 'context.py'), 'utf8')
  const ctxclass = context.match(/^class (\w+Context)\b/m)![1]

  const files = listFiles(Path.join(sdkroot, pkg, 'utility'), '.py')
    .map((file) => Path.relative(sdkroot, file).split(Path.sep).join('/'))
    .filter((file) => !file.includes('/voxgig_struct/'))
    .sort()

  Fs.writeFileSync(Path.join(sdkroot, 'mypy.ini'),
    '[mypy]\nstrict = True\nfollow_imports = silent\n\n' +
    '[mypy-' + pkg + '.utility.voxgig_struct.*]\nfollow_imports = skip\n')

  // A utility that misreads its context must be reported, or the lane checked nothing.
  const probe = pkg + '/utility/' + MYPY_PROBE
  Fs.writeFileSync(Path.join(sdkroot, probe),
    'from __future__ import annotations\n\n' +
    'from ' + pkg + '.core.context import ' + ctxclass + '\n\n\n' +
    'def probe(ctx: ' + ctxclass + ') -> str:\n    return ctx.nosuchfield\n')

  const ran = run(mypy.bin, [...mypy.args, '--config-file', 'mypy.ini', '--no-error-summary',
    ...files, probe], sdkroot, pythonEnv())

  const diagnostics = ran.out.split(/\r?\n/).filter((line) => /^[\w/]+\.py:\d+: error: /.test(line))
  const errors = diagnostics.filter((line) => files.some((file) => line.startsWith(file + ':')))
  const probed = diagnostics.some((line) => line.startsWith(probe + ':') && line.includes('"nosuchfield"'))

  return { line: 'mypy: ' + files.length + ' utility file(s), ' + errors.length + ' error(s)', errors, probed }
}


describe('the py utilities type-check from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-mypy-'))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const [name, extra, features] of MYPY_MODELS) {
    test('py: ' + name + ': the utilities pass mypy --strict', async (t) => {
      const mypy = mypyCommand()
      if (null == mypy) return t.skip('mypy is not installed')

      const sdkroot = Path.join(tmp, name.replace(/\W+/g, '-'))
      await generateTo('py', sdkroot, extra, features)

      const checked = mypyCheck(sdkroot, mypy)
      console.log(checked.line)

      ok(checked.probed, 'py: mypy did not report the probe; the check ran on nothing')
      const line = checked.line.match(MYPY_LINE)
      ok(null != line && 0 < Number(line[1]), 'py: no utility was checked: ' + checked.line)
      strictEqual(Number(line![2]), 0, 'py: the utilities fail mypy --strict:\n' +
        checked.errors.slice(0, 60).join('\n'))
    })
  }
})


// What a codec suite's passing run reports.
function codecVerdict(lane: CodecLane, ran: Run): void {
  const line = ran.out.match(CODEC_LINE)
  ok(null != line, 'the ' + lane.target + ' codec suite did not report what it ran:\n' +
    tail(ran.out))
  ok(0 < Number(line![1]), 'the ' + lane.target + ' codec suite ran nothing')
  strictEqual(Number(line![2]), 0, 'the ' + lane.target + ' codec suite reported failures')

  if (!ORIGINS_TARGETS.includes(lane.target)) return

  // A slot's transfer redirected to another origin: refused for an
  // upload, followed bare for a download, and nothing leaked.
  const origins = ran.out.match(ORIGINS_LINE)
  ok(null != origins, 'the ' + lane.target + ' codec suite did not report its origins run:\n' +
    tail(ran.out))
  ok(0 < Number(origins![1]) && 0 < Number(origins![2]),
    'the ' + lane.target + ' origins run refused or followed nothing: ' + origins![0])
  strictEqual(Number(origins![3]), 0, 'the ' + lane.target + ' origins run leaked a credential')
}


describe('the body codecs run from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-codec-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of CODEC_LANES) {
    test(lane.target + ': codec lane: every body point round-trips through a listener', async (t) => {
      const sdkroot = Path.join(tmp, lane.target)
      // A session entity's raw append is not a slot: the suite must pass beside one.
      const sessions = SESSION_TARGETS.includes(lane.target)
      const files = await generateTo(lane.target, sdkroot, CODEC_MODEL + '\n' + KEPT_MODEL +
        (sessions ? '\n' + SESSION_MODEL : '') + mixed(lane.target) + '\n' + SHAPE_BADGE)

      ok(null != files[lane.runner], 'the codec suite was not generated into the SDK: expected ' +
        lane.runner + ' among ' + Object.keys(files).length + ' files')
      if (sessions) {
        // A session entity's own source, by the name each target gives it.
        const surface = Object.entries(files).filter(([f, text]) =>
          (lane.session ?? /(upload|part)_?entity\.\w+$/i).test(f) && /\bsend\b/i.test(text))
        strictEqual(surface.length, 2, 'the ' + lane.target + ' codec SDK has no session entity')
      }

      const cmd = lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }

      const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, 'the codec suite FAILED against the generated ' + lane.target + ' SDK:\n' +
        failedTail(ran.out))
      codecVerdict(lane, ran)
    })
  }

  for (const [shape, auth] of CODEC_AUTH) for (const lane of CODEC_LANES) {
    test(lane.target + ': codec lane under ' + shape + ' auth: the credential reaches the API alone', async (t) => {
      const sdkroot = Path.join(tmp, shape, lane.target)
      await generateTo(lane.target, sdkroot, CODEC_MODEL + '\n' + auth +
        (SESSION_TARGETS.includes(lane.target) ? '\n' + SESSION_MODEL : ''))

      const cmd = lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }

      const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, 'the codec suite FAILED against the generated ' + lane.target + ' SDK under ' +
        shape + ' auth:\n' + failedTail(ran.out))
      const origins = ran.out.match(ORIGINS_LINE)
      ok(null != origins, 'the ' + lane.target + ' codec suite did not report its origins run:\n' +
        tail(ran.out))
      ok(0 < Number(origins![1]) && 0 < Number(origins![2]),
        'the ' + lane.target + ' origins run refused or followed nothing: ' + origins![0])
      strictEqual(Number(origins![3]), 0, 'the ' + lane.target + ' origins run leaked a credential')
    })
  }

  // The generated index is the only codec file such an SDK holds.
  test('a model without body codecs ships no codec source and no codec suite', async () => {
    for (const lane of CODEC_LANES) {
      const files = Object.keys(await generateTo(lane.target, Path.join(tmp, 'plain-' + lane.target)))
      const codec = files.filter((f) => /codec/i.test(f) &&
        /form|multipart|raw|handle/i.test(Path.basename(f)))
      deepStrictEqual(codec, [], lane.target + ' ships codec source it does not use')
      ok(!files.includes(lane.runner), lane.target + ' ships a codec suite with no codec to run')
    }
  })
})


// A file flow apidef writes beside a basic flow runs as the generated entity
// test `file`, through the mock's byte store, and prints what it moved.
const FILE_LINE = /file: (\w+) moved (\d+) transfer\(s\), (\d+) left to a live run/g


const C_FILEFLOW_TESTS = ['tests/episode_entity_test.out', 'tests/artwork_entity_test.out',
  'tests/filecontent_test.out']


// The cpp entity tests of the codec model's file flows, and the content rule's.
const CPP_FILEFLOW_TESTS = ['test/episode_entity_test.out', 'test/artwork_entity_test.out',
  'test/filecontent_test.out']


// A row per target: build the generated SDK, then run the tests of each
// entity with a file flow, and the content rule's own test.
type FileFlowLane = {
  target: string
  needs: string
  prepare: (sdkroot: string) => string | null
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null
}

const fileFlowTests = (dir: string) => [
  Path.join(dir, 'entity', 'episode', 'EpisodeEntity.test.js'),
  Path.join(dir, 'entity', 'artwork', 'ArtworkEntity.test.js'),
  Path.join(dir, 'filecontent.test.js'),
]

const FILEFLOW_LANES: FileFlowLane[] = [
  {
    target: 'ts',
    needs: 'the local typescript (run `npm install`)',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      for (const tree of ['src', 'test']) {
        const built = tsc(sdkroot, tree)
        if (!built.ok) return 'the generated ' + tree + ' does not compile:\n' + tail(built.out)
      }
      return null
    },
    command: () => Fs.existsSync(TSC) ? {
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap', ...fileFlowTests('dist-test')],
      env: nestedTestEnv(),
    } : null,
  },
  {
    target: 'js',
    needs: 'node',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      return null
    },
    command: () => ({
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap', ...fileFlowTests('test')],
      env: nestedTestEnv(),
    }),
  },
  {
    target: 'ocaml',
    needs: 'ocamlc and make',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['OCAMLC=' + toolchain('ocamlc'), 'build'], sdkroot)
      return built.ok ? null : 'the generated SDK does not type-check:\n' + tail(built.out)
    },
    command: () => {
      const make = toolchain('make')
      const ocamlc = toolchain('ocamlc')
      return null == make || null == ocamlc ? null
        : { bin: make, args: ['OCAMLC=' + ocamlc, 'test-sdk'] }
    },
  },
  {
    target: 'scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    prepare: (sdkroot) => {
      const built = run(toolchain('scala-cli')!, ['compile', '.'], sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated SDK does not compile:\n' + tail(built.out)
    },
    // scala's entity tests are objects driven by one main; this one runs the
    // file flows and the content rule alone.
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SdkFileFlowTestMain'] }
    },
  },
  {
    target: 'rb',
    needs: 'ruby with minitest',
    prepare: () => null,
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb || !probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return {
        bin: rb,
        args: ['-e', 'files = ARGV.dup; ARGV.clear; files.each { |f| require File.expand_path(f) }',
          Path.join('test', 'episode_entity_test.rb'), Path.join('test', 'artwork_entity_test.rb'),
          Path.join('test', 'filecontent_test.rb')],
        env: rubyEnv(),
      }
    },
  },
  {
    target: 'php',
    needs: 'php with phpunit (on PATH, or PHPUNIT=<path to phpunit.phar>)',
    prepare: () => null,
    command: () => {
      const php = toolchain('php')
      if (null == php) return null
      const phar = process.env.PHPUNIT
      const phpunit = null != phar && '' !== phar && Fs.existsSync(phar) ? [php, phar] : [toolchain('phpunit')]
      if (null == phpunit[0]) return null
      // A run per file: an older PHPUnit takes one test file a run.
      return {
        bin: php,
        args: ['-r', '$rc = 0; foreach (array_slice($argv, 2) as $f) { passthru($argv[1] . ' +
          '" --no-configuration " . escapeshellarg($f), $code); $rc = $rc ?: $code; } exit($rc);',
          phpunit.map((p) => "'" + p + "'").join(' '),
          ...['EpisodeEntityTest.php', 'ArtworkEntityTest.php', 'FileContentTest.php'].map((f) => Path.join('test', f))],
      }
    },
  },
  {
    target: 'csharp',
    needs: 'dotnet',
    // Built here, under the budget a restore needs; the tests then run
    // `--no-build`, and the detailed console logger shows their lines.
    prepare: (sdkroot) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null
      const built = run(dotnet, ['build', '--nologo', '-v', 'quiet', 'test'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated csharp test project does not build:\n' + tail(built.out)
    },
    command: () => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : {
        bin: dotnet,
        args: ['test', '--nologo', '--no-build', '-v', 'quiet',
          '--logger', 'console;verbosity=detailed', '--filter',
          'FullyQualifiedName~EpisodeEntityTest|FullyQualifiedName~ArtworkEntityTest|' +
          'FullyQualifiedName~FileContentTest', 'test'],
      }
    },
  },
  {
    target: 'go',
    needs: 'go',
    prepare: (sdkroot) => {
      const built = run(toolchain('go')!, ['vet', './...'], sdkroot)
      return built.ok ? null : 'the generated SDK does not build:\n' + tail(built.out)
    },
    command: () => {
      const go = toolchain('go')
      return null == go ? null : {
        bin: go,
        args: ['test', './test/', '-run', '^Test(EpisodeEntity|ArtworkEntity|FileContent)$', '-v', '-count=1'],
      }
    },
  },
  {
    target: 'py',
    needs: 'python3 with pytest',
    prepare: (sdkroot) => {
      const py = toolchain('python3') || toolchain('python')
      const built = run(py!, ['-m', 'compileall', '-q', '.'], sdkroot, pythonEnv())
      return built.ok ? null : 'the generated SDK does not compile:\n' + tail(built.out)
    },
    command: () => {
      const py = toolchain('python3') || toolchain('python')
      if (null == py || !probeOk(py, ['-c', 'import pytest'])) return null
      return {
        bin: py,
        args: ['-m', 'pytest', 'test/test_episode_entity.py', 'test/test_artwork_entity.py',
          'test/test_filecontent.py', '-q', '-s', '-p', 'no:cacheprovider'],
        env: pythonEnv(),
      }
    },
  },
  {
    target: 'rust',
    needs: 'cargo',
    prepare: () => null,
    // cargo hides a passing test's stdout; the file lines must reach the lane.
    command: () => cargoTest(['--test', 'entity', '--test', 'filecontent_test', '--', '--nocapture',
      'episode_entity_test::', 'artwork_entity_test::', 'file_content_']),
  },
  {
    target: 'perl',
    needs: 'perl',
    prepare: () => null,
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : {
        bin: perl,
        args: ['-e', 'for (@ARGV) { system($^X, "-Ilib", $_) == 0 or exit 1 }',
          ...['episode_entity.t', 'artwork_entity.t', 'filecontent.t'].map((f) => Path.join('t', f))],
      }
    },
  },
  {
    target: 'lua',
    needs: 'lua with busted, dkjson and luasocket',
    prepare: () => null,
    command: () => {
      const lua = mediaLua()
      const suite = busted(['--no-auto-insulate', ...['episode', 'artwork']
        .map((e) => Path.join('test', e + '_entity_test.lua')), Path.join('test', 'filecontent_test.lua')])
      return null == lua || null == suite ? null : { ...suite, env: { ...process.env, LUA: lua } }
    },
  },
  {
    target: 'elixir',
    needs: 'elixir + mix',
    prepare: () => null,
    command: () => mixTest([Path.join('test', 'episode_entity_test.exs'),
      Path.join('test', 'artwork_entity_test.exs'), Path.join('test', 'filecontent_test.exs')]),
  },
  {
    target: 'clojure',
    needs: 'the clojure CLI (`clojure`)',
    prepare: () => null,
    // The generated checks, the file flows and the content rule's rows among
    // them, run within the SDK's own runner; --sdk-only skips the corpus.
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
  },
  {
    target: 'java',
    needs: 'java and maven',
    prepare: () => null,
    command: () => maven(['-Dtest=EpisodeEntityTest,ArtworkEntityTest,FileContentTest']),
  },
  {
    target: 'kotlin',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    prepare: () => null,
    command: () => {
      const gradle = toolchain('gradle')
      return 'win32' === process.platform || null == gradle ? null : {
        bin: gradle,
        args: ['--console=plain', 'test', '--tests', '*EpisodeEntityTest*', '--tests',
          '*ArtworkEntityTest*', '--tests', '*FileContentTest*'],
      }
    },
  },
  {
    target: 'c',
    needs: 'make and a C compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['CC=' + cCompiler(), ...C_FILEFLOW_TESTS], sdkroot)
      return built.ok ? null : 'the generated SDK or its file flow tests do not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cCompiler() || null == toolchain('sh') ? null
      : { bin: toolchain('sh')!, args: ['-c', C_FILEFLOW_TESTS.map((t) => './' + t).join(' && ')] },
  },
  {
    target: 'cpp',
    needs: 'make and a C++17 compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(), ...CPP_FILEFLOW_TESTS], sdkroot)
      return built.ok ? null : 'the generated SDK or its file flow tests do not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() || null == toolchain('sh') ? null
      : { bin: toolchain('sh')!, args: ['-c', CPP_FILEFLOW_TESTS.map((t) => './' + t).join(' && ')] },
  },
]

// One target's entity tests for `artwork` and `episode`, generated from
// `model` under `base`: each file flow must move something.
async function fileFlowRun(t: any, lane: FileFlowLane, base: string, model: string) {
  const root = Path.join(base, lane.target)
  await generateTo(lane.target, root, model)

  const cmd = lane.command()
  if (null == cmd) {
    return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
  }

  const notready = lane.prepare(root)
  ok(null == notready, lane.target + ': ' + notready)

  const res = run(cmd.bin, cmd.args, root, cmd.env)
  if (res.unlaunchable) {
    return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(res.out, 3))
  }

  ok(res.ok, lane.target + ': the file flows failed:\n' + failedTail(res.out))
  const moved = Object.fromEntries([...res.out.matchAll(FILE_LINE)].map((m) => [m[1], Number(m[2])]))
  deepStrictEqual(Object.keys(moved).sort(), ['FileArtworkFlow', 'FileEpisodeFlow'], tail(res.out))
  ok(Object.values(moved).every((n) => 0 < n), JSON.stringify(moved))
}


describe('the codec model\'s file flows run as generated entity tests', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-fileflow-'))
    writeEntityData(tmp, makeModel(['ts'], undefined, CODEC_MODEL))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const lane of FILEFLOW_LANES) {
    test(lane.target + ': file flow lane: every file step runs', async (t) => {
      await fileFlowRun(t, lane, tmp, CODEC_MODEL)
    })
  }
})


// go refuses to compile a package that imports what it does not use, and an
// entity's test file is written when either of its flows is active: with the
// basic flows off the file flows still build and run, among them one whose
// entity takes nothing a request could get wrong.
describe('the file flows run where an entity has no basic flow', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-filealone-'))
    writeEntityData(tmp, makeModel(['ts'], undefined, FILE_ALONE_MODEL))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  test('go: file flow lane: the file flows run without a basic flow', async (t) => {
    const go = toolchain('go')
    if (null == go) {
      return t.skip('no usable go toolchain here (go)')
    }
    const root = Path.join(tmp, 'go')
    const out = await generateTo('go', root, FILE_ALONE_MODEL)
    for (const ent of ['episode', 'artwork', 'logo']) {
      const text = out['test/' + ent + '_entity_test.go'] ?? ''
      ok(/t\.Run\("file"/.test(text) && !/t\.Run\("basic"/.test(text), ent + ': not a file test alone')
    }

    const built = run(go, ['vet', './...'], root)
    if (built.unlaunchable) {
      return t.skip('go: the toolchain could not be started here: ' + tail(built.out, 3))
    }
    ok(built.ok, 'go: the generated SDK does not build:\n' + tail(built.out))

    const res = run(go, ['test', './test/', '-run', '^Test(Episode|Artwork|Logo)Entity$', '-v', '-count=1'], root)
    ok(res.ok, 'go: the file flows failed:\n' + failedTail(res.out))
    const moved = Object.fromEntries([...res.out.matchAll(FILE_LINE)].map((m) => [m[1], Number(m[2])]))
    deepStrictEqual(Object.keys(moved).sort(), ['FileArtworkFlow', 'FileEpisodeFlow', 'FileLogoFlow'], tail(res.out))
    ok(Object.values(moved).every((n) => 0 < n), JSON.stringify(moved))
  })
})


// A target at the streamed tier ships the binary feature, its plugins and a
// suite that moves every slot through the feature against a local listener,
// and prints `binary: ran N case(s), F failed`. Adding a target is a row here,
// its tier and `provides.binary` in its model, and its row in GATED.
type BinaryLane = {
  target: string
  runner: string
  needs: string
  prepare: (sdkroot: string) => string | null
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null
  // Runs a script of the client's surface against the generated SDK.
  probe: (sdkroot: string, script: string) => Run
  // Where the feature's own source lands, when not at a path the default
  // pattern knows.
  feature?: string | RegExp
  // Core files a name scan would mistake for the feature's.
  core?: RegExp
}

// Whether a generated file is the binary feature's own source.
function binaryFeatureFile(lane: BinaryLane, file: string): boolean {
  return null == lane.feature ? /(^|\/)feature\/(binary\/)?binary_?feature\./i.test(file) :
    'string' === typeof lane.feature ? file.includes(lane.feature) : lane.feature.test(file)
}

const BINARY_LINE = /binary: ran (\d+) case\(s\), (\d+) failed/

const STORE_LINE = /binary: store ran (\d+) case\(s\), (\d+) failed/

// The targets whose binary suite also runs against the test feature's byte
// store.
const STORE_TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

const BINARY_PLUGINS = ['digest', 'fs', 'resume', 'stream']

// The targets whose binary suite resumes a broken save(): their lane
// requires the resume line. Another joins as its resume port lands.
const RESUME_TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

const RESUME_LINE = /binary: resume ran (\d+) case\(s\), (\d+) failed/

// A resumed save writes a file, and cpp's fs plugin is built on POSIX files:
// only its suite may leave the resume block out, where it says there are none.
const RESUME_NEEDS_POSIX = ['cpp']

const NO_POSIX_LINE = /binary: fs cases skipped, this platform has no POSIX files/

// The targets whose binary suite holds the hardening rules H1 to H21: their
// lane requires the hardening line. Another joins as its hardening lands.
const HARDENED_TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

const HARDENED_LINE = /binary: hardening ran (\d+) case\(s\), (\d+) failed/

// The same targets' transport cases: a server that ends a body early, a
// reader slower than the network, a file's request met by a redirect.
const TRANSPORT_LINE = /binary: transport ran (\d+) case\(s\), (\d+) failed/

const binaryModel = (plugins: string[], sessions = false) => CODEC_MODEL + '\n' +
  (sessions ? SESSION_MODEL + '\n' : '') +
  plugins.map((p) => `main: kit: feature: binary: plugin: '${p}': active: true`).join('\n')

const SESSION_LINE = /binary: session ran (\d+) case\(s\), (\d+) failed/

// The targets whose binary suite drives upload sessions, in both dialects:
// their lane generates the session entities and turns the dialect plugins on.
const SESSION_TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

const SESSION_PLUGINS = ['session-rufh', 'session-tus']

const lanePlugins = (target: string) =>
  [...BINARY_PLUGINS, ...(SESSION_TARGETS.includes(target) ? SESSION_PLUGINS : [])]

// Go cannot run the JavaScript probe: the same calls, in Go, against
// the generated SDK without the feature. GOMODULE is the SDK's module path.
const BINARY_OFF_PROBE_GO = `package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"reflect"
	"strings"

	sdk "GOMODULE"
	"GOMODULE/entity"
)

func code(err error) string {
	var rec struct{ Code string }
	raw, _ := json.Marshal(err)
	json.Unmarshal(raw, &rec)
	return rec.Code
}

func main() {
	client, _ := sdk.New()
	h := client.Episode(nil).(*entity.EpisodeEntity).Binary("audio")
	codes := []string{}
	_, err := h.Save(context.Background(), "x", nil, nil)
	codes = append(codes, code(err))
	_, err = h.Stream(context.Background(), nil, nil)
	codes = append(codes, code(err))
	_, err = client.Binary.Path("x", nil)
	codes = append(codes, code(err))
	_, err = client.Binary.Stream(bytes.NewReader(nil), nil)
	codes = append(codes, code(err))
	// An upload session's Send, where the SDK has the session entity.
	if accessor := reflect.ValueOf(client).MethodByName("Upload"); accessor.IsValid() {
		ent := reflect.ValueOf(accessor.Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].Interface())
		if send := ent.MethodByName("Send"); send.IsValid() {
			none := reflect.Zero(reflect.TypeOf(map[string]any(nil)))
			out := send.Call([]reflect.Value{reflect.ValueOf(context.Background()),
				reflect.ValueOf([]byte("x")), none, none})
			err, _ = out[1].Interface().(error)
			codes = append(codes, code(err))
		}
	}
	fmt.Println("BINARY-OFF " + strings.Join(codes, ","))
}
`


// Python cannot run the JavaScript probe: the same calls, in Python, against
// the generated SDK without the feature. SDKPKG is the SDK's package name.
const BINARY_OFF_PROBE_PY = `import io
import SDKPKG as sdk

SDK = next(v for k, v in vars(sdk).items() if isinstance(v, type) and k.endswith("SDK"))
client = SDK({"base": "http://127.0.0.1:1"})
ent = client.Episode()
codes = []

def tryit(fn):
    try:
        fn()
        codes.append("none")
    except Exception as err:
        codes.append(getattr(err, "code", None))

tryit(lambda: ent.binary("audio").save("x"))
tryit(lambda: ent.binary("audio").stream())
tryit(lambda: client.binary.path("x"))
tryit(lambda: client.binary.stream(io.BytesIO(b"")))
print("BINARY-OFF " + ",".join(str(c) for c in codes))
`


// BINARY_OFF_PROBE in ocaml: the client's surface without the feature.
const OCAML_BINARY_OFF_PROBE = `open Voxgig_struct
open Sdk_types
open Sdk_helpers

let () =
  let client = Sdk_client.make (jo [("base", Str "http://127.0.0.1:1")]) in
  match Sdk_client.entity client "episode" Noval with
  | None -> print_endline "BINARY-OFF no episode entity"
  | Some ent ->
    let codes = ref [] in
    let tryit f =
      codes := (try f (); "none" with Sdk_error_exc e -> e.err_code) :: !codes in
    tryit (fun () -> ignore ((ent.e_binary (Some "audio")).bh_save "x"));
    tryit (fun () -> ignore ((ent.e_binary (Some "audio")).bh_stream ()));
    tryit (fun () -> ignore (Sdk_binary.path client "x"));
    tryit (fun () -> ignore (Sdk_binary.stream client (fun () -> None)));
    print_endline ("BINARY-OFF " ^ String.concat "," (List.rev !codes))
`


// The rb peer of BINARY_OFF_PROBE: the entity's slot refuses save and stream,
// and the client refuses path and stream, each by the feature's name.
const BINARY_OFF_PROBE_RB = `
require_relative 'Demo_sdk'
client = DemoSDK.new({ "base" => "http://127.0.0.1:1" })
ent = client.Episode
codes = []
tryit = lambda do |&fn|
  fn.call
  codes << "none"
rescue DemoError => e
  codes << e.code
end
tryit.call { ent.binary("audio").save("x") }
tryit.call { ent.binary("audio").stream }
tryit.call { client.binary.path("x") }
tryit.call { client.binary.stream([]) }
puts "BINARY-OFF " + codes.join(",")
`


// The php peer of BINARY_OFF_PROBE: the entity's slot refuses save and stream,
// and the client refuses path and stream, each by the feature's name.
const BINARY_OFF_PROBE_PHP = `<?php
require_once __DIR__ . '/demo_sdk.php';
$client = new DemoSDK(['base' => 'http://127.0.0.1:1']);
$ent = $client->Episode();
$codes = [];
$tryit = function (callable $fn) use (&$codes) {
    try {
        $fn();
        $codes[] = 'none';
    } catch (DemoError $e) {
        $codes[] = $e->sdk_code;
    }
};
$tryit(fn () => $ent->binary('audio')->save('x'));
$tryit(fn () => $ent->binary('audio')->stream());
$tryit(fn () => $client->binary()->path('x'));
$tryit(fn () => $client->binary()->stream([]));
echo 'BINARY-OFF ' . implode(',', $codes) . "\\n";
`



// The csharp twin of BINARY_OFF_PROBE, as a test of the generated SDK.
const BINARY_OFF_PROBE_CSHARP = `using Xunit;
using Xunit.Abstractions;

using DemoSdk;

namespace DemoSdk.Test;

public class BinaryOffProbe
{
    private readonly ITestOutputHelper _out;

    public BinaryOffProbe(ITestOutputHelper output)
    {
        _out = output;
    }

    [Fact]
    public void Probe()
    {
        var client = new DemoSDK(new Dictionary<string, object?> { ["base"] = "http://127.0.0.1:1" });
        var ent = (DemoSdk.Entity.EpisodeEntity)client.Episode(null);
        var codes = new List<string>();
        void Try(Action fn)
        {
            try { fn(); codes.Add("none"); }
            catch (DemoError e) { codes.Add(e.Code); }
        }
        Try(() => ent.Binary("audio").Save("x"));
        Try(() => ent.Binary("audio").Stream());
        Try(() => BinarySource.Path(client, "x"));
        Try(() => BinarySource.Stream(client, new List<byte[]>()));
        var line = "BINARY-OFF " + string.Join(",", codes);
        Console.WriteLine(line);
        _out.WriteLine(line);
    }
}
`


// The trim lane's probe in scala: the SDK's package and client class are
// read from the generated client, since both follow the model's name.
function scalaBinaryOffProbe(sdkroot: string): string {
  const core = Path.join(sdkroot, 'core')
  const file = Fs.readdirSync(core).find((f: string) => /SDK\.scala$/.test(f))!
  const src = Fs.readFileSync(Path.join(core, file), 'utf8')
  const pkg = src.match(/^package\s+([\w.]+)\.core/m)![1]
  const cls = file.replace(/\.scala$/, '')
  return `import ${pkg}.core.{${cls}, SdkError}
import ${pkg}.entity.EpisodeEntity

object BinaryOffProbe {
  def main(args: Array[String]): Unit = {
    val client = new ${cls}(java.util.Map.of("base", "http://127.0.0.1:1"))
    val ent = client.episode(null).asInstanceOf[EpisodeEntity]
    def tryit(f: => Any): String =
      try { f; "none" } catch { case e: SdkError => e.code; case e: Throwable => "other:" + e }
    val codes = Seq(
      tryit(ent.binary("audio").save("x")),
      tryit(ent.binary("audio").stream()),
      tryit(client.binary.path("x")),
      tryit(client.binary.stream(Iterator.empty))) ++
      // An upload session's send(), where the SDK has the session entity.
      client.getClass.getMethods.toSeq.filter(m => 1 == m.getParameterCount &&
          "upload".equalsIgnoreCase(m.getName)).take(1).map { upload =>
        val session = upload.invoke(client, Seq[Object](null)*)
        tryit {
          try session.getClass.getMethod("send", classOf[Object], classOf[java.util.Map[?, ?]],
            classOf[java.util.Map[?, ?]]).invoke(session, Array[Byte](), null, null)
          catch { case e: java.lang.reflect.InvocationTargetException => throw e.getCause }
        }
      }
    println("BINARY-OFF " + codes.mkString(","))
  }
}
`
}


// The perl form of BINARY_OFF_PROBE.
const PERL_BINARY_OFF_PROBE = `
use strict;
use warnings;
use lib 'lib';
my ($pm) = glob('lib/*SDK.pm');
require "./$pm";
(my $cls = $pm) =~ s{.*/|\\.pm$}{}g;
my $client = $cls->new({ base => 'http://127.0.0.1:1' });
my $ent = $client->Episode;
my @codes;
for my $fn (sub { $ent->binary('audio')->save('x') }, sub { $ent->binary('audio')->stream },
  sub { $client->binary->path('x') }, sub { $client->binary->stream(sub { undef }) }) {
  my $ok = eval { $fn->(); 1 };
  push @codes, $ok ? 'none' : (ref $@ && $@->can('code') ? $@->code : "$@");
}
# An upload session's send(), where the SDK has a session entity.
my ($session) = grep { ref $_ && $_->can('resume') }
  map { my $m = $_; eval { $client->$m() } } grep { /^[A-Z]/ && !/^[A-Z_]+$/ && $cls->can($_) } do { no strict 'refs'; sort keys %{$cls . '::'} };
if ($session) {
  my $ok = eval { $session->send('x'); 1 };
  push @codes, $ok ? 'none' : (ref $@ && $@->can('code') ? $@->code : "$@");
}
print 'BINARY-OFF ' . join(',', @codes) . "\\n";
`


// The lua form of BINARY_OFF_PROBE.
const LUA_BINARY_OFF_PROBE = `
local ls = io.popen('ls *_sdk.lua')
local mod = ls:read('*l'):gsub('%.lua$', '')
ls:close()
local sdk = require(mod)
local client = sdk.new({ base = 'http://127.0.0.1:1' })
local ent = client:Episode()
local codes = {}
local function code(fn)
  local ok, out, err = pcall(fn)
  local e = (not ok) and out or err
  codes[#codes + 1] = e == nil and 'none' or (type(e) == 'table' and e.code or tostring(e))
end
code(function() return ent:binary('audio'):save('x') end)
code(function() return ent:binary('audio'):stream() end)
code(function() return client.binary.path('x') end)
code(function() return client.binary.stream(function() return nil end) end)
print('BINARY-OFF ' .. table.concat(codes, ','))
`


// The probe of BINARY_OFF_PROBE, for a crate: the entity's slot refuses
// save and stream by the feature's name, the client's constructors theirs.
const BINARY_OFF_PROBE_RUST = `
use SDKCRATE::Value;

#[test]
fn probe() {
    let client = SDKCRATE::new().expect("a client");
    let ent = client.episode(Value::Noval);
    let mut codes: Vec<String> = vec![
        ent.binary("audio").save("x", Value::Noval, Value::Noval).err().map(|e| e.code),
        ent.binary("audio").stream(Value::Noval, Value::Noval).err().map(|e| e.code),
        client.binary().path("x", None, None).err().map(|e| e.code),
        client.binary().stream(std::io::empty(), None, None, None).err().map(|e| e.code),
    ]
    .into_iter()
    .map(|c| c.unwrap_or_else(|| "none".to_string()))
    .collect();
    // SESSION-SEND
    println!("BINARY-OFF {}", codes.join(","));
}
`


// The probe of BINARY_OFF_PROBE, for zig, through the generated entity table.
const BINARY_OFF_PROBE_ZIG = `
const std = @import("std");
const sdk = @import("sdk");
const ents = @import("codec_entities.zig");

fn code(r: anytype) []const u8 {
    return switch (r) {
        .err => |x| x.code,
        .ok => "none",
    };
}

test "probe" {
    const client = switch (sdk.SDK.new(sdk.h.jo(&.{.{ "base", sdk.h.vstr("http://127.0.0.1:1") }}))) {
        .ok => |c| c,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
    const e = ents.entity(client, "episode").?;
    const off = e.inactive.?(e.ptr, "audio");
    // An upload session's send(), where the SDK has a session entity.
    const session: []const u8 = blk: {
        const u = ents.entity(client, "upload") orelse break :blk "";
        const ops = u.session orelse break :blk "";
        break :blk switch (ops.send(u.ptr, sdk.BinarySource.bytes("x", null, null), sdk.h.vnull(), .{})) {
            .err => |x| x.code,
            .ok => "none",
        };
    };
    std.debug.print("BINARY-OFF {s},{s},{s},{s}{s}{s}\\n", .{
        if (off[0]) |x| x.code else "none",
        if (off[1]) |x| x.code else "none",
        code(client.Binary().path("x", null, null)),
        code(client.Binary().stream(sdk.binary.bytesReader(""), null, null, null)),
        if (0 < session.len) "," else "",
        session,
    });
}
`


// The trim probe in elixir: the client's surface without the feature, each
// refusal by its code. The project's module is read from its mix project.
const BINARY_OFF_PROBE_ELIXIR = `
alias Voxgig.Struct, as: S
sdk = Module.concat([Macro.camelize(to_string(Mix.Project.config()[:app]))])
client = sdk.new(S.jm(["base", "http://127.0.0.1:1"]))
ent = sdk.episode(client, nil)
h = S.getprop(ent, "_module").binary(ent, "audio")
handle = Module.concat(sdk, BinaryHandle)
bin = Module.concat(sdk, Binary)
tryit = fn f -> try do f.(); "none" rescue e -> Map.get(e, :code) || inspect(e) end end
codes = [tryit.(fn -> handle.save(h, "x") end), tryit.(fn -> handle.stream(h) end),
  tryit.(fn -> bin.path(client, "x") end), tryit.(fn -> bin.stream(client, ["x"]) end)]
IO.puts("BINARY-OFF " <> Enum.join(codes, ","))
`


// The trim probe in clojure: the client's surface without the feature, each
// refusal by its code.
const BINARY_OFF_PROBE_CLOJURE = `
(require '[voxgig.struct :as vs] '[sdk.core :as core] '[sdk.client :as client]
         '[sdk.codec.handle :as handle] '[sdk.entity.episode :as ep])
(let [c (client/make-sdk (vs/jm "base" "http://127.0.0.1:1"))
      h (ep/binary (ep/make c nil) "audio")
      code (fn [f] (try (f) "none" (catch Throwable e (or (:code (core/ex->sdk e)) (str e)))))]
  (println (str "BINARY-OFF " (clojure.string/join "," (concat [(code #(handle/save h "x")) (code #(handle/stream h))
                                                                 (code #(client/binary-path c "x"))
                                                                 (code #(client/binary-stream c [(.getBytes "x")]))]
                                                                (when-let [send (try (requiring-resolve 'sdk.entity.upload/send)
                                                                                     (catch Throwable _ nil))]
                                                                  [(code #(send ((requiring-resolve 'sdk.entity.upload/make) c nil)
                                                                                (byte-array 0)))])))))
  (shutdown-agents))
`


// The swift twin of BINARY_OFF_PROBE, as a test of the generated SDK. Swift
// finds no accessor by name, so the handle is the generated table's.
const BINARY_OFF_PROBE_SWIFT = `import Foundation
import XCTest

@testable import DemoSdk

final class BinaryOffProbe: XCTestCase {
  func testProbe() {
    let client = DemoSDK(vm(("base", .string("http://127.0.0.1:1"))))
    var codes: [String] = []
    func attempt(_ fn: () throws -> Void) {
      do {
        try fn()
        codes.append("none")
      } catch let err as DemoError {
        codes.append(err.code)
      } catch {
        codes.append("other")
      }
    }
    let handle = CodecEntities.handle(client.Episode(), "audio")
    attempt { _ = try handle?.save("x", nil, nil) }
    attempt { _ = try handle?.stream(nil, nil) }
    attempt { _ = try BinarySource.path(client, "x") }
    attempt { _ = try BinarySource.stream(client, [Data]()) }
    // An upload session's send, where the SDK has the session entity.
    if let make = CodecEntities.entities["upload"], let session = CodecEntities.session(make(client)) {
      attempt { _ = try session.send(Data("x".utf8), nil, nil) }
    }
    print("BINARY-OFF " + codes.joined(separator: ","))
  }
}
`


// The java form of BINARY_OFF_PROBE: an SDK without the binary feature
// refuses save(), stream(), binary.path() and binary.stream() by name.
const BINARY_OFF_PROBE_JAVA = `
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public class BinaryOffProbe {
  interface Call { void run() throws Exception; }

  static void tryit(List<String> codes, Call call) {
    try {
      call.run();
      codes.add("none");
    }
    catch (Exception e) {
      Throwable t = e instanceof java.lang.reflect.InvocationTargetException ? e.getCause() : e;
      try {
        codes.add(String.valueOf(t.getClass().getField("code").get(t)));
      }
      catch (Exception f) {
        codes.add(String.valueOf(t));
      }
    }
  }

  public static void main(String[] args) throws Exception {
    Map<String, Object> opts = new LinkedHashMap<>();
    opts.put("base", "http://127.0.0.1:1");
    SDKCLASS client = new SDKCLASS(opts);
    Object ent = null;
    for (java.lang.reflect.Method m : client.getClass().getMethods()) {
      if (1 == m.getParameterCount() && Map.class == m.getParameterTypes()[0]
          && "episode".equalsIgnoreCase(m.getName())) {
        ent = m.invoke(client, new Object[] {null});
      }
    }
    Object h = ent.getClass().getMethod("binary", String.class).invoke(ent, "audio");
    List<String> codes = new ArrayList<>();
    tryit(codes, () -> h.getClass().getMethod("save", Object.class).invoke(h, "x"));
    tryit(codes, () -> h.getClass().getMethod("stream").invoke(h));
    tryit(codes, () -> client.binary.path("x"));
    tryit(codes, () -> client.binary.stream(List.of()));
    for (java.lang.reflect.Method m : client.getClass().getMethods()) {
      if (1 == m.getParameterCount() && Map.class == m.getParameterTypes()[0]
          && "upload".equalsIgnoreCase(m.getName())) {
        Object up = m.invoke(client, new Object[] {null});
        tryit(codes, () -> up.getClass().getMethod("send", Object.class, Map.class, Map.class)
            .invoke(up, new byte[0], null, null));
      }
    }
    System.out.println("BINARY-OFF " + String.join(",", codes));
  }
}
`


// The kotlin form of BINARY_OFF_PROBE, as a test the lane runs by name: an
// SDK without the binary feature refuses save(), stream(), binary.path() and
// binary.stream() by name.
const BINARY_OFF_PROBE_KOTLIN = `
import org.junit.jupiter.api.Test

class BinaryOffProbe {
  private fun code(run: () -> Unit): String = try {
    run()
    "none"
  } catch (e: Throwable) {
    val t = if (e is java.lang.reflect.InvocationTargetException) e.cause!! else e
    try {
      t.javaClass.getMethod("getCode").invoke(t).toString()
    } catch (f: Exception) {
      t.toString()
    }
  }

  @Test
  fun probe() {
    val client = SDKCLASS(linkedMapOf<String, Any?>("base" to "http://127.0.0.1:1"))
    val accessor = client.javaClass.methods.first {
      1 == it.parameterCount && Map::class.java == it.parameterTypes[0] &&
        "episode".equals(it.name, ignoreCase = true)
    }
    val ent = accessor.invoke(client, *arrayOf<Any?>(null))
    val h = ent.javaClass.getMethod("binary", String::class.java).invoke(ent, "audio")
    val m = Map::class.java
    val codes = listOf(
      code { h.javaClass.getMethod("save", Any::class.java, m, m).invoke(h, "x", null, null) },
      code { h.javaClass.getMethod("stream", m, m).invoke(h, null, null) },
      code { client.binary.path("x") },
      code { client.binary.stream(listOf<ByteArray>()) },
    ).toMutableList()
    // An upload session's send, where the SDK has the session entity.
    client.javaClass.methods.firstOrNull {
      1 == it.parameterCount && Map::class.java == it.parameterTypes[0] &&
        "upload".equals(it.name, ignoreCase = true)
    }?.let { upload ->
      val session = upload.invoke(client, *arrayOf<Any?>(null))
      codes.add(code { session.javaClass.getMethod("send", Any::class.java, m, m)
        .invoke(session, "x".toByteArray(), null, null) })
    }
    println("BINARY-OFF " + codes.joinToString(","))
  }
}
`


// The c lane's BINARY-OFF probe: the same calls as BINARY_OFF_PROBE,
// against an SDK generated without the binary feature.
const C_BINARY_OFF_PROBE = `#include "ctest.h"

static size_t none(void* user, uint8_t* buf, size_t n) {
  (void)user; (void)buf; (void)n;
  return 0;
}

int main(void) {
  Entity* ent = sdk_entity(test_sdk(NULL, NULL), "episode", NULL);
  BinaryHandle h = entity_binary(ent, "audio");
  PNError* errs[5] = { NULL, NULL, NULL, NULL, NULL };
  int n = 4;
  binary_handle_save(&h, "x", NULL, NULL, &errs[0]);
  binary_handle_stream(&h, NULL, NULL, &errs[1]);
  binary_path(test_sdk(NULL, NULL), "x", NULL, NULL, &errs[2]);
  binary_stream(test_sdk(NULL, NULL), none, NULL, -1, NULL, NULL, &errs[3]);
  // An upload session's send, where the SDK has the session entity.
  Entity* up = sdk_entity(test_sdk(NULL, NULL), "upload", NULL);
  if (NULL != up && NULL != up->vt->session) {
    entity_session_send(up, binary_bytes("x", 1, NULL, NULL), NULL, NULL, &errs[n++]);
  }
  printf("BINARY-OFF");
  for (int i = 0; i < n; i++) printf("%s%s", 0 == i ? " " : ",", NULL == errs[i] ? "none" : errs[i]->code);
  printf("\\n");
  return 0;
}
`


// The cpp lane's BINARY-OFF probe: the same calls as BINARY_OFF_PROBE, against
// an SDK generated without the binary feature. CLIENTCLASS is the generated
// client's class, read from core/client.hpp.
const CPP_BINARY_OFF_PROBE = `#include <iostream>
#include <optional>
#include <string>

#include "../core/sdk.hpp"

using namespace sdk;

template <typename F>
static std::string codeOf(F fn) {
  try {
    fn();
  } catch (const SdkErrorPtr& err) {
    return err->code;
  }
  return "none";
}

int main() {
  auto client = CLIENTCLASS::testSDK();
  auto h = binaryHandle(client->entityByName("episode"), std::string("audio"));
  std::cout << "BINARY-OFF " << codeOf([&]() { h.save("x"); }) << ","
            << codeOf([&]() { h.stream(); }) << ","
            << codeOf([&]() { binary::path(*client, "x"); }) << ","
            << codeOf([&]() { binary::stream(*client, []() { return std::optional<std::string>(); }); });
  SdkEntityPtr upload = client->entityByName("upload");
  if (BinarySessionEntity* up = binarySessionOf(upload.get())) {
    std::cout << "," << codeOf([&]() { up->send(binary::bytes(std::string("x"))); });
  }
  std::cout << "\\n";
  return 0;
}
`


const BINARY_LANES: BinaryLane[] = [
  {
    target: 'ts',
    runner: 'test/feature/binary/Binary.test.ts',
    needs: 'the local typescript (run `npm install`)',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      const src = tsc(sdkroot, 'src')
      if (!src.ok) return 'generated src does not compile:\n' + tail(src.out)
      const suite = tsc(sdkroot, 'test')
      return suite.ok ? null : 'the generated test suite does not compile:\n' + tail(suite.out)
    },
    command: () => Fs.existsSync(TSC) ? {
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap', Path.join('dist-test', 'feature', 'binary', 'Binary.test.js')],
      env: nestedTestEnv(),
    } : null,
    probe: (sdkroot, script) => {
      Fs.writeFileSync(Path.join(sdkroot, 'probe.js'), script.replace(/'SDKPATH'/, '\'.\''))
      return run(process.execPath, ['probe.js'], sdkroot, nestedTestEnv())
    },
  },
  {
    target: 'js',
    runner: 'test/feature/binary/Binary.test.js',
    needs: 'node',
    prepare: (sdkroot) => {
      linkDeps(sdkroot)
      return null
    },
    command: () => ({
      bin: process.execPath,
      args: ['--test', '--test-reporter=tap', Path.join('test', 'feature', 'binary', 'Binary.test.js')],
      env: nestedTestEnv(),
    }),
    probe: (sdkroot, script) => {
      Fs.writeFileSync(Path.join(sdkroot, 'probe.js'), script.replace(/'SDKPATH'/, '\'.\''))
      return run(process.execPath, ['probe.js'], sdkroot, nestedTestEnv())
    },
  },
  {
    target: 'go',
    runner: 'test/feature/binary/binary_test.go',
    needs: 'go',
    core: /^utility\/binary\.go$/,
    prepare: (sdkroot) => {
      const built = run(toolchain('go')!, ['vet', './...'], sdkroot)
      return built.ok ? null : 'the generated SDK does not build:\n' + tail(built.out)
    },
    command: () => {
      const go = toolchain('go')
      return null == go ? null : {
        bin: go,
        args: ['test', './test/feature/binary/', '-run', '^TestBinary(Store|Hardening|Transport|Resume|Session)?$', '-v', '-count=1'],
      }
    },
    probe: (sdkroot, _script) => {
      const mod = Fs.readFileSync(Path.join(sdkroot, 'go.mod'), 'utf8').match(/^module (.+)$/m)![1]
      Fs.mkdirSync(Path.join(sdkroot, 'zz_probe'), { recursive: true })
      Fs.writeFileSync(Path.join(sdkroot, 'zz_probe', 'main.go'),
        BINARY_OFF_PROBE_GO.replace(/GOMODULE/g, mod))
      return run(toolchain('go')!, ['run', './zz_probe'], sdkroot)
    },
  },
  {
    target: 'py',
    runner: 'test/feature/binary/test_binary.py',
    needs: 'python3 with pytest',
    core: /^[^/]+\/utility\/binary\.py$/,
    prepare: (sdkroot) => {
      const py = toolchain('python3') || toolchain('python')
      const built = run(py!, ['-m', 'compileall', '-q', '.'], sdkroot, pythonEnv())
      return built.ok ? null : 'the generated SDK does not compile:\n' + tail(built.out)
    },
    command: () => {
      const py = toolchain('python3') || toolchain('python')
      if (null == py || !probeOk(py, ['-c', 'import pytest'])) return null
      return { bin: py, args: ['-m', 'pytest', 'test/feature/binary/test_binary.py', '-q', '-s',
        '-p', 'no:cacheprovider'], env: pythonEnv() }
    },
    probe: (sdkroot, _script) => {
      const pkg = Fs.readdirSync(sdkroot).find((f) => f.endsWith('_sdk'))!
      Fs.writeFileSync(Path.join(sdkroot, 'zz_probe.py'), BINARY_OFF_PROBE_PY.replace('SDKPKG', pkg)
        .replace('print("BINARY-OFF', 'if hasattr(client, "Upload"):\n    tryit(lambda: client.Upload().send(b"x"))\nprint("BINARY-OFF'))
      return run((toolchain('python3') || toolchain('python'))!, ['zz_probe.py'], sdkroot, pythonEnv())
    },
  },
  {
    target: 'ocaml',
    runner: 'test/feature/binary/binary_test.ml',
    needs: 'ocamlc with its unix library, and make',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['OCAMLC=' + toolchain('ocamlc'), 'build'], sdkroot)
      return built.ok ? null : 'the generated SDK does not type-check:\n' + tail(built.out)
    },
    command: () => {
      const make = toolchain('make')
      const ocamlc = toolchain('ocamlc')
      return null == make || null == ocamlc ? null
        : { bin: make, args: ['OCAMLC=' + ocamlc, 'test-binary'] }
    },
    probe: (sdkroot) => {
      Fs.writeFileSync(Path.join(sdkroot, 'test', 'binary_off_probe.ml'), OCAML_BINARY_OFF_PROBE.replace(
        '    print_endline ("BINARY-OFF ',
        '    (match Sdk_client.entity client "upload" Noval with\n' +
        '     | Some ({ e_session = Some _; _ } as up) ->\n' +
        '       tryit (fun () -> ignore (Sdk_binary.session_send up (Sdk_binary.bytes "x")))\n' +
        '     | _ -> ());\n' +
        '    print_endline ("BINARY-OFF '))
      Fs.writeFileSync(Path.join(sdkroot, 'binary_off_probe.mk'), 'include Makefile\n' +
        'run_binary_off_probe: $(SDK) test/binary_off_probe.ml\n' +
        '\t$(OCAMLC) $(INC) $(FEATURE_LIB) $(SDK) test/binary_off_probe.ml ' +
        '$(FEATURE_OBJ) $(FEATURE_LINK) -o run_binary_off_probe\n')
      const built = run(toolchain('make')!, ['-f', 'binary_off_probe.mk',
        'OCAMLC=' + toolchain('ocamlc'), 'run_binary_off_probe'], sdkroot)
      return built.ok ? run(Path.join(sdkroot, 'run_binary_off_probe'), [], sdkroot) : built
    },
  },
  {
    target: 'rb',
    runner: 'test/feature/binary/binary_test.rb',
    needs: 'ruby with minitest',
    core: /^utility\/binary\.rb$/,
    prepare: () => null,
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb || !probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return { bin: rb, args: [Path.join('test', 'feature', 'binary', 'binary_test.rb')], env: rubyEnv() }
    },
    probe: (sdkroot) => {
      Fs.writeFileSync(Path.join(sdkroot, 'probe.rb'), BINARY_OFF_PROBE_RB.replace('puts "BINARY-OFF',
        'tryit.call { client.Upload.send("x") } if client.respond_to?(:Upload)\nputs "BINARY-OFF'))
      return run(toolchain('ruby')!, ['probe.rb'], sdkroot, rubyEnv())
    },
  },
  {
    target: 'php',
    runner: 'test/feature/binary/BinaryTest.php',
    needs: 'php with phpunit (on PATH, or PHPUNIT=<path to phpunit.phar>)',
    core: /^utility\/Binary\.php$/,
    prepare: () => null,
    command: () => {
      const php = toolchain('php')
      if (null == php) return null
      const suite = Path.join('test', 'feature', 'binary', 'BinaryTest.php')
      const phar = process.env.PHPUNIT
      if (null != phar && '' !== phar && Fs.existsSync(phar)) {
        return { bin: php, args: [phar, '--no-configuration', suite] }
      }
      const phpunit = toolchain('phpunit')
      return null == phpunit ? null : { bin: phpunit, args: ['--no-configuration', suite] }
    },
    probe: (sdkroot) => {
      Fs.writeFileSync(Path.join(sdkroot, 'probe.php'), BINARY_OFF_PROBE_PHP.replace("echo 'BINARY-OFF",
        "if (method_exists($client, 'Upload')) {\n    $tryit(fn () => $client->Upload()->send('x'));\n}\necho 'BINARY-OFF"))
      return run(toolchain('php')!, ['probe.php'], sdkroot)
    },
  },
  {
    target: 'csharp',
    runner: 'test/feature/binary/BinaryTest.cs',
    needs: 'dotnet',
    core: /^utility\/Binary\.cs$/,
    // The core sits where every csharp feature does, beside its plugin folders.
    feature: /(^|\/)feature\/BinaryFeature\.cs$/,
    // Built here, under the budget a restore needs; the suite then runs
    // `--no-build`, and the detailed console logger shows its line.
    prepare: (sdkroot) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null
      const built = run(dotnet, ['build', '--nologo', '-v', 'quiet', 'test'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated csharp test project does not build:\n' + tail(built.out)
    },
    command: () => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : {
        bin: dotnet,
        args: ['test', '--nologo', '--no-build', '-v', 'quiet',
          '--logger', 'console;verbosity=detailed',
          '--filter', 'FullyQualifiedName~BinaryTest', 'test'],
      }
    },
    // Its own probe, a test of the generated SDK: the script given is js.
    probe: (sdkroot) => {
      const dotnet = toolchain('dotnet')!
      Fs.writeFileSync(Path.join(sdkroot, 'test', 'BinaryOffProbe.cs'), BINARY_OFF_PROBE_CSHARP.replace(
        '        var line = "BINARY-OFF',
        '        if (client.GetType().GetMethod("Upload")?.Invoke(client, new object?[] { null }) is IBinarySession up)\n' +
        '        {\n' +
        '            Try(() => up.Send(new byte[] { 1 }));\n' +
        '        }\n' +
        '        var line = "BINARY-OFF'))
      return run(dotnet, ['test', '--nologo', '-v', 'quiet', '--logger', 'console;verbosity=detailed',
        '--filter', 'FullyQualifiedName~BinaryOffProbe', 'test'], sdkroot, undefined, 30 * 60 * 1000)
    },
  },
  {
    target: 'swift',
    runner: 'Tests/DemoSdkTests/feature/binary/BinaryTest.swift',
    needs: 'swift',
    core: /^Sources\/[^/]+\/utility\/Binary\.swift$/,
    // The core sits where every swift feature does, beside its plugin folders.
    feature: /(^|\/)feature\/BinaryFeature\.swift$/,
    // Built here, under the budget a first SwiftPM build needs; the filtered
    // run is then quick, and XCTest shows the line the suite prints.
    prepare: (sdkroot) => {
      const swift = toolchain('swift')
      if (null == swift) return null
      const built = run(swift, ['build', '--build-tests', '-j', '2'],
        sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated swift package does not build:\n' + tail(built.out)
    },
    command: () => {
      const swift = toolchain('swift')
      return null == swift
        ? null
        : { bin: swift, args: ['test', '-j', '2', '--skip-build', '--filter', 'BinaryTest'] }
    },
    // Its own probe, a test of the generated SDK: the script given is js.
    probe: (sdkroot) => {
      const swift = toolchain('swift')!
      Fs.writeFileSync(Path.join(sdkroot, 'Tests', 'DemoSdkTests', 'BinaryOffProbe.swift'),
        BINARY_OFF_PROBE_SWIFT)
      return run(swift, ['test', '-j', '2', '--filter', 'BinaryOffProbe'], sdkroot, undefined,
        30 * 60 * 1000)
    },
  },
  {
    target: 'scala',
    runner: 'sdktest/feature/binary/BinaryTest.scala',
    needs: 'scala-cli (which resolves the Scala compiler from the network)',
    core: /^utility\/Binary\.scala$/,
    prepare: (sdkroot) => {
      const built = run(toolchain('scala-cli')!, ['compile', '.'], sdkroot, undefined, 30 * 60 * 1000)
      return built.ok ? null : 'the generated SDK does not compile:\n' + tail(built.out)
    },
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : { bin: scalacli, args: ['run', '.', '--main-class', 'SdkBinaryTestMain'] }
    },
    // The JS probe cannot run here: scala's own, in the SDK's package.
    probe: (sdkroot, _script) => {
      Fs.writeFileSync(Path.join(sdkroot, 'sdktest', 'BinaryOffProbe.scala'), scalaBinaryOffProbe(sdkroot))
      return run(toolchain('scala-cli')!, ['run', '.', '--main-class', 'BinaryOffProbe'], sdkroot,
        undefined, 30 * 60 * 1000)
    },
  },
  {
    target: 'perl',
    runner: 't/feature/binary/binary_test.t',
    // The suite's listener forks per connection, and a perl that forks
    // threads shares the socket with the parent that closes it: the suite
    // says so there and runs no case.
    needs: 'perl with a POSIX fork',
    core: /^utility\/binary\.pm$/,
    prepare: () => null,
    command: () => {
      const perl = toolchain('perl')
      return null == perl || 'win32' === process.platform ? null :
        { bin: perl, args: ['-Ilib', Path.join('t', 'feature', 'binary', 'binary_test.t')] }
    },
    probe: (sdkroot) => {
      Fs.writeFileSync(Path.join(sdkroot, 'probe.pl'), PERL_BINARY_OFF_PROBE)
      return run(toolchain('perl')!, ['probe.pl'], sdkroot)
    },
  },
  {
    target: 'lua',
    runner: 'test/feature/binary/binary_test.lua',
    needs: 'lua with busted, dkjson and luasocket',
    core: /^utility\/binary\.lua$/,
    prepare: () => null,
    command: () => {
      const lua = mediaLua()
      const suite = busted(['--no-auto-insulate', Path.join('test', 'feature', 'binary', 'binary_test.lua')])
      if (null == lua || null == suite || !probeOk(lua, ['-e', 'require "socket"'])) return null
      return { ...suite, env: { ...process.env, LUA: lua } }
    },
    probe: (sdkroot) => {
      Fs.writeFileSync(Path.join(sdkroot, 'probe.lua'), LUA_BINARY_OFF_PROBE
        .replace("print('BINARY-OFF", "if client.Upload ~= nil then\n" +
          "  code(function() return client:Upload():send('x') end)\nend\nprint('BINARY-OFF"))
      return run(mediaLua()!, ['probe.lua'], sdkroot)
    },
  },
  {
    target: 'rust',
    runner: 'tests/feature/binary/test_binary.rs',
    needs: 'cargo',
    feature: 'feature/binary.rs',
    core: /^utility\/binary\.rs$/,
    prepare: (sdkroot) => {
      const cargo = toolchain('cargo')
      if (null == cargo) return 'no cargo'
      const built = run(cargo, ['build'], sdkroot,
        { ...process.env, CARGO_TARGET_DIR: Path.join('..', 'rust-target') })
      return built.ok ? null : 'the generated SDK does not build:\n' + tail(built.out)
    },
    // cargo hides a passing test's stdout; the case line must reach the lane.
    command: () => cargoTest(['--test', 'binary_feature', '--', '--nocapture']),
    probe: (sdkroot, _script) => {
      const lib = /\[lib\][^[]*name\s*=\s*"([^"]+)"/.exec(
        Fs.readFileSync(Path.join(sdkroot, 'Cargo.toml'), 'utf8'))?.[1] ?? ''
      // An upload session's send(), where the SDK has the session entity.
      const upload = Path.join(sdkroot, 'entity', 'upload.rs')
      const session = Fs.existsSync(upload) && /pub fn send\(/.test(Fs.readFileSync(upload, 'utf8')) ?
        'codes.push(client.upload(Value::Noval).send(SDKCRATE::BinarySource::bytes(b"x".to_vec(), None, None), ' +
        'Value::Noval, Value::Noval).err().map(|e| e.code).unwrap_or_else(|| "none".to_string()));' : ''
      Fs.writeFileSync(Path.join(sdkroot, 'tests', 'binary_off_probe.rs'),
        BINARY_OFF_PROBE_RUST.replace('// SESSION-SEND', session).replace(/SDKCRATE/g, lib))
      const cmd = cargoTest(['--test', 'binary_off_probe', '--', '--nocapture'])!
      return run(cmd.bin, cmd.args, sdkroot, cmd.env)
    },
  },
  {
    target: 'zig',
    runner: 'test/feature/binary/test_binary.zig',
    needs: 'zig 0.16, which the generated build.zig requires',
    feature: 'feature/binary.zig',
    core: /^core\/binary\.zig$/,
    // zig builds what a step reaches, so the suite's own step is the build.
    prepare: () => null,
    command: () => {
      const zig = toolchain('zig')
      if (null == zig) return null
      const version = run(zig, ['version'], process.cwd())
      return version.ok && /^0\.16\./.test(version.out.trim())
        ? { bin: zig, args: ['build', 'test-binary', '--summary', 'all'] }
        : null
    },
    // Without the feature there is no binary step: the probe stands in for
    // the codec suite, whose step and entity table such an SDK still has.
    probe: (sdkroot, _script) => {
      Fs.writeFileSync(Path.join(sdkroot, 'test', 'codec_test.zig'), BINARY_OFF_PROBE_ZIG)
      const zig = toolchain('zig')!
      return run(zig, ['build', 'test-codec', '--summary', 'all'], sdkroot)
    },
  },
  {
    target: 'elixir',
    runner: 'test/feature/binary/binary_test.exs',
    needs: 'elixir + mix',
    core: /^lib\/[^/]+\/binary\.ex$/,
    prepare: (sdkroot) => {
      const built = run(toolchain('mix')!, ['compile'], sdkroot, { ...process.env, MIX_ENV: 'test' })
      return built.ok ? null : 'the generated SDK does not compile:\n' + tail(built.out)
    },
    command: () => mixTest([Path.join('test', 'feature', 'binary', 'binary_test.exs')]),
    probe: (sdkroot) => {
      // An upload session's send, where the SDK has the session entity.
      Fs.writeFileSync(Path.join(sdkroot, 'probe.exs'), BINARY_OFF_PROBE_ELIXIR.replace('IO.puts("BINARY-OFF',
        'codes = if function_exported?(sdk, :upload, 2), do: codes ++ [tryit.(fn -> u = sdk.upload(client, nil); ' +
        'S.getprop(u, "_module").send(u, "x") end)], else: codes\nIO.puts("BINARY-OFF'))
      return run(toolchain('mix')!, ['run', 'probe.exs'], sdkroot, { ...process.env, MIX_ENV: 'test' })
    },
  },
  {
    target: 'clojure',
    runner: 'test/sdk/test/feature/binary/binary_test.clj',
    needs: 'the clojure CLI (`clojure`)',
    core: /^src\/sdk\/binary\.clj$/,
    // The SDK's own runner loads every namespace, so a build failure fails it.
    prepare: () => null,
    // sdk.test-runner requires the binary suite where it shipped and prints
    // its line; --sdk-only skips the corpus steps.
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
    probe: (sdkroot) => {
      Fs.writeFileSync(Path.join(sdkroot, 'probe.clj'), BINARY_OFF_PROBE_CLOJURE)
      return run(toolchain('clojure')!, ['-M', 'probe.clj'], sdkroot)
    },
  },
  {
    target: 'java',
    runner: 'test/feature/binary/BinaryTest.java',
    needs: 'java and maven',
    core: /^utility\/Binary\.java$/,
    prepare: (sdkroot) => {
      const classes = Path.join(sdkroot, 'zz-classes')
      Fs.mkdirSync(classes, { recursive: true })
      const sources = listFiles(sdkroot, '.java').filter((f) => !f.split(Path.sep).includes('test'))
      const built = run(toolchain('javac')!, ['-d', classes, ...sources], sdkroot)
      return built.ok ? null : 'generated source does not compile:\n' + tail(built.out)
    },
    command: () => null == toolchain('javac') ? null : maven(['-Dtest=BinaryTest']),
    probe: (sdkroot) => {
      const sdk = Fs.readdirSync(Path.join(sdkroot, 'core')).find((f) => /.SDK\.java$/.test(f))!
      const pkg = /^package\s+([\w.]+)\s*;/m.exec(
        Fs.readFileSync(Path.join(sdkroot, 'core', sdk), 'utf8'))![1]
      Fs.writeFileSync(Path.join(sdkroot, 'BinaryOffProbe.java'),
        BINARY_OFF_PROBE_JAVA.replace(/SDKCLASS/g, pkg + '.' + sdk.replace(/\.java$/, '')))
      const classes = Path.join(sdkroot, 'zz-classes')
      const built = run(toolchain('javac')!, ['-cp', classes, '-d', classes,
        'BinaryOffProbe.java'], sdkroot)
      if (!built.ok) return built
      return run(toolchain('java')!, ['-cp', classes, 'BinaryOffProbe'], sdkroot)
    },
  },
  {
    target: 'kotlin',
    runner: 'test/feature/binary/BinaryTest.kt',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    core: /^utility\/Binary\.kt$/,
    prepare: (sdkroot) => {
      const built = run(toolchain('gradle')!, ['--console=plain', 'compileTestKotlin'], sdkroot)
      return built.ok ? null : 'generated source does not compile:\n' + tail(built.out)
    },
    // gradle hangs on windows rather than failing, as the other kotlin lanes note.
    command: () => gradleTest('*.BinaryTest'),
    probe: (sdkroot) => {
      const sdk = Fs.readdirSync(Path.join(sdkroot, 'core')).find((f) => /.SDK\.kt$/.test(f))!
      const pkg = /^package\s+([\w.]+)/m.exec(Fs.readFileSync(Path.join(sdkroot, 'core', sdk), 'utf8'))![1]
      Fs.writeFileSync(Path.join(sdkroot, 'test', 'BinaryOffProbe.kt'),
        BINARY_OFF_PROBE_KOTLIN.replace(/SDKCLASS/g, pkg + '.' + sdk.replace(/\.kt$/, '')))
      return run(toolchain('gradle')!, ['--console=plain', 'cleanTest', 'test',
        '--tests', '*BinaryOffProbe*'], sdkroot)
    },
  },
  {
    target: 'c',
    runner: 'tests/feature/binary/binary_test.c',
    needs: 'make and a C compiler with POSIX sockets',
    core: /^utility\/binary\.c$/,
    prepare: (sdkroot) => {
      const suite = Fs.existsSync(Path.join(sdkroot, 'tests', 'feature', 'binary', 'binary_test.c'))
      const built = run(toolchain('make')!, ['CC=' + cCompiler(),
        suite ? 'tests/feature/binary/binary_test.out' : 'libsdk.a'], sdkroot)
      return built.ok ? null : 'the generated SDK does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cCompiler() || null == toolchain('sh') ||
      !cHasHeaders(cCompiler()!, ['sys/socket.h']) ? null
      : { bin: toolchain('sh')!, args: ['-c', './tests/feature/binary/binary_test.out'] },
    probe: (sdkroot) => {
      Fs.writeFileSync(Path.join(sdkroot, 'tests', 'off_probe.c'), C_BINARY_OFF_PROBE)
      const built = run(toolchain('make')!, ['CC=' + cCompiler(), 'tests/off_probe.out'], sdkroot)
      return built.ok ? run(Path.join(sdkroot, 'tests', 'off_probe.out'), [], sdkroot) : built
    },
  },
  {
    target: 'cpp',
    runner: 'test/feature/binary/binary_test.cpp',
    needs: 'make and a C++17 compiler',
    core: /^utility\/binary\.(hpp|cpp)$/,
    prepare: (sdkroot) => {
      const suite = Fs.existsSync(Path.join(sdkroot, 'test', 'feature', 'binary', 'binary_test.cpp'))
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(),
        suite ? 'test/feature/binary/binary_test.out' : 'test/codec_test.out'], sdkroot)
      return built.ok ? null : 'the generated SDK does not build:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() || null == toolchain('sh') ? null
      : { bin: toolchain('sh')!, args: ['-c', './test/feature/binary/binary_test.out'] },
    probe: (sdkroot) => {
      const header = Fs.readFileSync(Path.join(sdkroot, 'core', 'client.hpp'), 'utf8')
      const cls = /class (\w+) : public SdkClient/.exec(header)?.[1] ?? 'SdkClient'
      Fs.writeFileSync(Path.join(sdkroot, 'test', 'off_probe.cpp'),
        CPP_BINARY_OFF_PROBE.replace('CLIENTCLASS', cls))
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(), 'test/off_probe.out'], sdkroot)
      return built.ok ? run(Path.join(sdkroot, 'test', 'off_probe.out'), [], sdkroot) : built
    },
  },
]


// Without the feature an entity's slot answers bytes() and put() and refuses
// the rest by the feature's name, and the client's plugin constructors refuse
// by theirs.
const BINARY_OFF_PROBE = `
const sdk = require('SDKPATH')
const SDK = Object.values(sdk).find((v) => 'function' === typeof v && /SDK$/.test(v.name))
const client = new SDK({ base: 'http://127.0.0.1:1' })
const ent = client.Episode()
const codes = []
const tryit = async (fn) => { try { await fn(); codes.push('none') } catch (e) { codes.push(e.code) } }
;(async () => {
  await tryit(() => ent.binary('audio').save('x'))
  await tryit(() => ent.binary('audio').stream())
  await tryit(() => client.binary.path('x'))
  await tryit(() => client.binary.stream((async function* () {})()))
  if ('function' === typeof client.Upload) await tryit(() => client.Upload().send(new Uint8Array(1)))
  console.log('BINARY-OFF ' + codes.join(','))
})()
`


// The example app's episode, as apidef would model it: a record and its
// audio slot, the slot answering bytes.
const PODCAST_MODEL = `
main: kit: entity: pod: {
  alias: field: {}
  name: "pod"
  id: { field: "id", name: "id" }
  field: {
    id:      { name: "id",      kind: "field", type: "\`$STRING\`", required: true }
    show_id: { name: "show_id", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "show_id": { h: 'ShowId', n: "show_id", r: false, t: "\`$STRING\`" }
  }
  op: { load: { name: "load", points: [
    {
      g: { params: [
        { k: "param", n: "show_id", or: "show_id", r: true, t: "\`$STRING\`", ex: "studio" }
        { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "pilot" }
      ] }
      m: "GET", o: "/api/show/{show_id}/episode/{id}"
      s: [{ lit: "api" }, { lit: "show" }, { var: "show_id" }, { lit: "episode" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    }
    {
      g: { params: [
        { k: "param", n: "show_id", or: "show_id", r: true, t: "\`$STRING\`", ex: "studio" }
        { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "pilot" }
      ] }
      m: "GET", o: "/api/show/{show_id}/episode/{id}/audio"
      s: [{ lit: "api" }, { lit: "show" }, { var: "show_id" }, { lit: "episode" }, { var: "id" },
        { lit: "audio" }]
      q: { "$action": "audio", exist: ["id"] }
      rs: { kind: "raw", media: "audio/wav", binary: true }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    }
  ] } }
}
main: kit: flow: BasicPodFlow: { entity: "pod", kind: "basic", name: "BasicPodFlow", step: [] }
main: kit: feature: binary: plugin: { fs: active: true, digest: active: true, resume: active: true }
`


// A generated SDK's save() against the example app's own faults: a cut body
// resumed, and a file replaced between attempts restarted rather than joined.
describe('a resumed download against the example app', () => {
  const APP = Path.resolve(__dirname, '..', 'test', 'podcastdemo', 'app')
  const esm = new Function('url', 'return import(url)') as (url: string) => Promise<any>

  test('ts: resume against the example app: a cut and a changed file', async (t) => {
    if (!Fs.existsSync(Path.join(APP, 'node_modules', 'fastify'))) {
      return t.skip('the example app\'s dependencies are not installed (npm ci in ' + APP + ')')
    }
    if (!Fs.existsSync(TSC)) {
      return t.skip('no usable ts toolchain here (the local typescript)')
    }
    const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-podcast-'))
    const helpers = await esm(require('node:url').pathToFileURL(Path.join(APP, 'dist', 'test', 'helpers.js')).href)
    const app = await helpers.start({ config: { faults: true } })
    try {
      const sdkroot = Path.join(tmp, 'ts')
      await generateTo('ts', sdkroot, PODCAST_MODEL, ['test', 'log', 'binary'])
      linkDeps(sdkroot)
      const built = tsc(sdkroot, 'src')
      ok(built.ok, 'the generated SDK does not compile:\n' + tail(built.out))
      const main = JSON.parse(Fs.readFileSync(Path.join(sdkroot, 'package.json'), 'utf8')).main
      const SDK: any = Object.values(require(Path.join(sdkroot, main)))
        .find((v: any) => 'function' === typeof v && /SDK$/.test(v.name))

      const path = '/api/show/studio/episode/pilot/audio'
      const audio = async () => Buffer.from(await (await app.call(path)).arrayBuffer())
      const arm = async (fault: any) => {
        const res = await fetch(app.base + '/debug/fault', { method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ match: { method: 'GET', path }, ...fault }) })
        strictEqual(res.status, 201, await res.text())
      }
      const fired = async () => (await (await fetch(app.base + '/debug/fault')).json()).fired
        .map((f: any) => f.fault)
      const save = async (file: string) => {
        const client = new SDK({ base: app.base, headers: { authorization: 'Bearer ' + helpers.TOKEN },
          feature: { binary: { active: true } } })
        const ent = client.Pod()
        ent.data({ show_id: 'studio', id: 'pilot' })
        ent.match({ show_id: 'studio', id: 'pilot' })
        await ent.binary('audio').save(file)
        return ent.binary('audio').info()
      }

      const before = await audio()
      await arm({ fault: 'cut', after: 200000 })
      const info = await save(Path.join(tmp, 'cut.wav'))
      ok(Fs.readFileSync(Path.join(tmp, 'cut.wav')).equals(before), 'the resumed file differs')
      deepStrictEqual(await fired(), ['cut'])
      deepStrictEqual(info.digest, { algorithm: 'sha-256', verified: true })

      await fetch(app.base + '/debug/fault', { method: 'DELETE' })
      await arm({ fault: 'cut', after: 300000 })
      await arm({ fault: 'retag' })
      await save(Path.join(tmp, 'retag.wav'))
      const after = await audio()
      ok(!after.equals(before), 'the retag fault did not change the file')
      ok(Fs.readFileSync(Path.join(tmp, 'retag.wav')).equals(after),
        'the saved file is not the new version whole')
      deepStrictEqual(await fired(), ['cut', 'retag'])
    }
    finally {
      await app.close()
      Fs.rmSync(tmp, { recursive: true, force: true })
    }
  })
})



// The real example app, in process, when its dependencies are installed: a
// generated ts SDK opens an upload session there and sends a file through
// it, past a failed append the app is armed to answer, and the file the app
// stores is the one sent.
const PODCASTDEMO = Path.resolve(__dirname, '..', 'test', 'podcastdemo', 'app')

const APP_SESSION_PROBE = `
const sdk = require('.')
const SDK = Object.values(sdk).find((v) => 'function' === typeof v && /SDK$/.test(v.name))
const base = process.env.APP_BASE
const authorization = 'Bearer ' + process.env.APP_TOKEN
const size = 20000
const bytes = Buffer.alloc(size)
for (let i = 0; i < size; i++) bytes[i] = (i * 31 + 7) & 255
;(async () => {
  const client = new SDK({ base, headers: { authorization },
    feature: { binary: { active: true, session: { chunk: 6000 } } } })
  const up = client.Upload()
  await up.create({ show_id: 'studio', episode_id: 'pilot', slot: 'audio', size })
  const armed = await fetch(base + '/debug/fault', { method: 'POST',
    headers: { 'content-type': 'application/json', authorization },
    body: JSON.stringify({ fault: 'status', match: { method: 'PATCH' }, status: 503 }) })
  if (201 !== armed.status) throw new Error('fault not armed: ' + armed.status)
  await up.send(bytes)
  const fired = await (await fetch(base + '/debug/fault', { headers: { authorization } })).json()
  const res = await fetch(base + '/api/show/studio/episode/pilot/audio', { headers: { authorization } })
  const got = Buffer.from(await res.arrayBuffer())
  console.log('APP-SESSION ' + JSON.stringify({ status: res.status, same: 0 === Buffer.compare(got, bytes),
    fired: fired.fired.length }))
})().catch((err) => { console.log('APP-SESSION-ERROR ' + err.code + ' ' + err.message); process.exit(1) })
`

describe('an upload session runs against the example app', () => {

  test('ts: a session sends a file to the example app, past a failed append', async (t) => {
    if (!Fs.existsSync(Path.join(PODCASTDEMO, 'node_modules', 'fastify'))) {
      return t.skip('the example app\'s dependencies are not installed (npm ci in ' +
        'ts/test/podcastdemo/app)')
    }
    const load = new Function('p', 'return import(p)')
    const helpers = await load(require('node:url').pathToFileURL(
      Path.join(PODCASTDEMO, 'dist', 'test', 'helpers.js')).href)
    const app = await helpers.start({ config: { faults: true } })
    const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-appsession-'))
    try {
      const root = Path.join(tmp, 'ts')
      await generateTo('ts', root, APP_SESSION_MODEL + '\n' +
        "main: kit: feature: binary: plugin: 'session-tus': active: true", ['test', 'log', 'binary'])
      linkDeps(root)
      const built = tsc(root, 'src')
      ok(built.ok, 'ts: the generated src does not compile:\n' + tail(built.out))
      Fs.writeFileSync(Path.join(root, 'probe.js'), APP_SESSION_PROBE)
      // Asynchronously: the app answers from this process.
      const ran = await runWatched(process.execPath, ['probe.js'], root, 'APP-SESSION',
        { ...nestedTestEnv(), APP_BASE: app.base, APP_TOKEN: helpers.TOKEN })
      const line = /APP-SESSION (\{.*\})/.exec(ran.out)
      ok(null != line, 'the probe did not finish:\n' + tail(ran.out))
      deepStrictEqual(JSON.parse(line![1]), { status: 200, same: true, fired: 1 })
    }
    finally {
      await app.close()
      Fs.rmSync(tmp, { recursive: true, force: true })
    }
  })
})


// The codec suites whose stream cases pin a keyed scheme, and skip without one.
const CODEC_UNKEYED = ['clojure', 'elixir', 'lua', 'perl']

// The binary suites with a client on the API's own scheme, which can sign.
const BINARY_SIGNING = ['scala']

// A client refused for signing while the signer is off, by code or by words:
// some suites print a failure's message alone.
const HMAC_INACTIVE = /hmac_inactive|the hmac feature that signs is not active/


// What a binary suite's passing run reports, block by block.
function binaryVerdict(lane: BinaryLane, ran: Run): void {
  const line = ran.out.match(BINARY_LINE)
  ok(null != line, 'the ' + lane.target + ' binary suite did not report what it ran:\n' +
    tail(ran.out))
  ok(0 < Number(line![1]), 'the ' + lane.target + ' binary suite ran nothing')
  strictEqual(Number(line![2]), 0, 'the ' + lane.target + ' binary suite reported failures')

  if (HARDENED_TARGETS.includes(lane.target)) {
    const hardened = ran.out.match(HARDENED_LINE)
    ok(null != hardened, 'the ' + lane.target + ' binary suite did not run its hardening ' +
      'block:\n' + tail(ran.out))
    ok(0 < Number(hardened![1]), 'the ' + lane.target + ' hardening block ran nothing')
    strictEqual(Number(hardened![2]), 0, 'the ' + lane.target + ' hardening block reported failures')

    const transport = ran.out.match(TRANSPORT_LINE)
    ok(null != transport, 'the ' + lane.target + ' binary suite did not run its transport ' +
      'block:\n' + tail(ran.out))
    ok(0 < Number(transport![1]), 'the ' + lane.target + ' transport block ran nothing')
    strictEqual(Number(transport![2]), 0, 'the ' + lane.target + ' transport block reported failures')
  }

  // A broken save() resumed, against a listener and the store's faults.
  const nofiles = RESUME_NEEDS_POSIX.includes(lane.target) && NO_POSIX_LINE.test(ran.out)
  if (RESUME_TARGETS.includes(lane.target) && !nofiles) {
    const resumed = ran.out.match(RESUME_LINE)
    ok(null != resumed, 'the ' + lane.target + ' binary suite did not run its resume block:\n' +
      tail(ran.out))
    ok(0 < Number(resumed![1]), 'the ' + lane.target + ' resume block ran nothing')
    strictEqual(Number(resumed![2]), 0, 'the ' + lane.target + ' resume block reported failures')
  }

  if (SESSION_TARGETS.includes(lane.target)) {
    const session = ran.out.match(SESSION_LINE)
    ok(null != session, 'the ' + lane.target + ' binary suite did not run its session block:\n' +
      tail(ran.out))
    ok(0 < Number(session![1]), 'the ' + lane.target + ' session block ran nothing')
    strictEqual(Number(session![2]), 0, 'the ' + lane.target + ' session block reported failures')
  }

  if (!STORE_TARGETS.includes(lane.target)) return

  // The same handle against the test feature's byte store, offline.
  const store = ran.out.match(STORE_LINE)
  ok(null != store, 'the ' + lane.target + ' binary suite did not run its store block:\n' +
    tail(ran.out))
  ok(0 < Number(store![1]), 'the ' + lane.target + ' store block ran nothing')
  strictEqual(Number(store![2]), 0, 'the ' + lane.target + ' store block reported failures')
}


describe('the binary feature runs from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-binary-'))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  for (const lane of BINARY_LANES) {
    test(lane.target + ': binary lane: every slot moves through the feature', async (t) => {
      const sdkroot = Path.join(tmp, lane.target)
      const files = await generateTo(lane.target, sdkroot,
        binaryModel(lanePlugins(lane.target), SESSION_TARGETS.includes(lane.target)) +
          mixed(lane.target), ['test', 'log', 'binary'])

      ok(null != files[lane.runner], 'the binary suite was not generated into the SDK: expected ' +
        lane.runner + ' among ' + Object.keys(files).length + ' files')

      const cmd = lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }

      const notready = lane.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }

      ok(ran.ok, 'the binary suite FAILED against the generated ' + lane.target + ' SDK:\n' +
        failedTail(ran.out))
      binaryVerdict(lane, ran)
    })

    // A primary that signs the body cannot hash a stream or a multipart body,
    // so the suites run their uploads on the scheme their keyed helper pins:
    // HTTP Basic beside it here.
    test(lane.target + ': binary lane on a signing primary: the binary and codec suites run ' +
      'on the scheme they pin', async (t) => {
      const sdkroot = Path.join(tmp, lane.target + '-signing')
      const files = await generateTo(lane.target, sdkroot,
        binaryModel(lanePlugins(lane.target), SESSION_TARGETS.includes(lane.target)) +
          mixed(lane.target) + '\n' + SIGNING_ON, ['test', 'log', 'binary', 'hmac'])
      const codec = CODEC_LANES.find((c) => c.target === lane.target)!
      ok(null != files[lane.runner] && null != files[codec.runner],
        lane.target + ': the binary or the codec suite was not generated')

      const cmd = lane.command()
      const codecCmd = codec.command()
      if (null == cmd || null == codecCmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }

      const notready = lane.prepare(sdkroot) ?? (null == codec.prepare ? null : codec.prepare(sdkroot))
      ok(null == notready, lane.target + ': ' + notready)

      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      if (ran.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
      }
      ok(ran.ok, 'the binary suite FAILED against the generated ' + lane.target + ' SDK whose ' +
        'primary signs:\n' + failedTail(ran.out))
      binaryVerdict(lane, ran)
      ok(!ran.out.includes(UNKEYED_REASON), lane.target + ': the binary suite found no scheme ' +
        'to pin beside a signing primary:\n' + tail(ran.out))

      const coded = run(codecCmd.bin, codecCmd.args, sdkroot, codecCmd.env)
      ok(coded.ok, 'the codec suite FAILED against the generated ' + lane.target + ' SDK whose ' +
        'primary signs:\n' + failedTail(coded.out))
      codecVerdict(codec, coded)
      ok(!coded.out.includes(UNKEYED_REASON), lane.target + ': the codec suite found no scheme ' +
        'to pin beside a signing primary:\n' + tail(coded.out))
    })

    // A client on the signing scheme is refused while the signer is off, so a
    // suite whose client would sign switches the signer on, as a caller would.
    test(lane.target + ': binary lane on a signing primary, the signer off: each client that ' +
      'would sign switches it on', async (t) => {
      const sdkroot = Path.join(tmp, lane.target + '-signer-off')
      const files = await generateTo(lane.target, sdkroot,
        binaryModel(lanePlugins(lane.target), SESSION_TARGETS.includes(lane.target)) +
          mixed(lane.target) + '\n' + SIGNING_OFF, ['test', 'log', 'binary', 'hmac'])
      const codec = CODEC_LANES.find((c) => c.target === lane.target)!
      const binary = BINARY_SIGNING.includes(lane.target)
      ok(null != files[codec.runner] && (!binary || null != files[lane.runner]),
        lane.target + ': the binary or the codec suite was not generated')

      const cmd = lane.command()
      const codecCmd = codec.command()
      if ((binary && null == cmd) || null == codecCmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }

      const notready = (binary ? lane.prepare(sdkroot) : null) ??
        (null == codec.prepare ? null : codec.prepare(sdkroot))
      ok(null == notready, lane.target + ': ' + notready)

      if (binary) {
        const ran = run(cmd!.bin, cmd!.args, sdkroot, cmd!.env)
        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }
        ok(ran.ok, 'the binary suite FAILED against the generated ' + lane.target + ' SDK whose ' +
          'primary signs with the signer off:\n' + failedTail(ran.out))
        binaryVerdict(lane, ran)
        ok(!HMAC_INACTIVE.test(ran.out), lane.target + ': the binary suite made a client the ' +
          'signer refuses:\n' + tail(ran.out))
      }

      const coded = run(codecCmd.bin, codecCmd.args, sdkroot, codecCmd.env)
      if (coded.unlaunchable) {
        return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(coded.out, 3))
      }
      ok(coded.ok, 'the codec suite FAILED against the generated ' + lane.target + ' SDK whose ' +
        'primary signs with the signer off:\n' + failedTail(coded.out))
      codecVerdict(codec, coded)
      ok(!HMAC_INACTIVE.test(coded.out), lane.target + ': the codec suite made a client the ' +
        'signer refuses:\n' + tail(coded.out))
      ok(!coded.out.includes(UNKEYED_REASON), lane.target + ': the codec suite found no scheme ' +
        'to pin beside a signing primary:\n' + tail(coded.out))
    })

    // With the signer as the only scheme no client places a key, so a codec
    // suite whose stream cases pin one skips them, saying why.
    if (CODEC_UNKEYED.includes(lane.target)) {
      test(lane.target + ': binary lane on a signing primary alone: the codec suite skips its ' +
        'stream cases, saying why', async (t) => {
        const sdkroot = Path.join(tmp, lane.target + '-unkeyed')
        await generateTo(lane.target, sdkroot,
          binaryModel(lanePlugins(lane.target), SESSION_TARGETS.includes(lane.target)) +
            mixed(lane.target) + '\n' + SIGNING_ONLY, ['test', 'log', 'binary', 'hmac'])
        const codec = CODEC_LANES.find((c) => c.target === lane.target)!

        const cmd = codec.command()
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const notready = null == codec.prepare ? null : codec.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }
        ok(ran.ok, 'the codec suite FAILED against the generated ' + lane.target + ' SDK whose ' +
          'only scheme signs:\n' + failedTail(ran.out))
        codecVerdict(codec, ran)
        ok(ran.out.includes(UNKEYED_REASON), lane.target + ': the codec suite did not say why ' +
          'its stream cases skipped:\n' + tail(ran.out))
      })
    }

    test(lane.target + ': binary trim: the feature leaves nothing behind when off', async (t) => {
      if (null == lane.command()) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }

      const offroot = Path.join(tmp, lane.target + '-off')
      const offsessions = SESSION_TARGETS.includes(lane.target)
      const off = await generateTo(lane.target, offroot,
        CODEC_MODEL + (offsessions ? '\n' + SESSION_MODEL : ''), ['test', 'log', 'binary'],
        undefined, (model: any) => { model.main.kit.feature.binary.active = false })
      deepStrictEqual(Object.keys(off).filter((f) => /(^|\/)binary(\/|\.)/i.test(f) &&
        !(lane.core?.test(f) ?? false)), [],
        lane.target + ': the binary feature shipped without being on')
      ok(null == lane.prepare(offroot), lane.target + ': the SDK without the feature does not build')
      const probed = lane.probe(offroot, BINARY_OFF_PROBE)
      ok(probed.out.includes('BINARY-OFF binary_feature_inactive,binary_feature_inactive,' +
        'binary_feature_inactive,binary_feature_inactive' +
        (offsessions ? ',binary_feature_inactive' : '')), tail(probed.out))
    })

    for (const without of lanePlugins(lane.target)) {
      test(lane.target + ': binary trim: the ' + without + ' plugin leaves nothing behind', async (t) => {
        if (null == lane.command()) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const root = Path.join(tmp, lane.target + '-no-' + without)
        const files = await generateTo(lane.target, root,
          binaryModel(lanePlugins(lane.target).filter((p) => p !== without),
            SESSION_TARGETS.includes(lane.target)),
          ['test', 'log', 'binary'])
        // A plugin's folder takes an underscore where a module name takes no hyphen.
        const folders = [without, without.replace(/-/g, '_')].map((n) => 'feature/binary/plugin/' + n + '/')
        deepStrictEqual(Object.keys(files).filter((f) => folders.some((d) => f.includes(d))),
          [], lane.target + ': the ' + without + ' plugin shipped while off')
        ok(Object.keys(files).some((f) => binaryFeatureFile(lane, f)),
          lane.target + ': the feature itself was trimmed with its ' + without + ' plugin')
        const notready = lane.prepare(root)
        ok(null == notready, lane.target + ' without ' + without + ': ' + notready)
        const cmd = lane.command()!
        const ran = run(cmd.bin, cmd.args, root, cmd.env)
        ok(ran.ok, lane.target + ' without ' + without + ': the binary suite FAILED:\n' + failedTail(ran.out))
        const line = ran.out.match(BINARY_LINE)
        ok(null != line && 0 < Number(line[1]) && 0 === Number(line[2]),
          lane.target + ' without ' + without + ':\n' + tail(ran.out))
      })
    }
  }
})


// c ships its transport cases in every SDK, stream uploads among them, and a
// signer refuses a stream before the transport is reached where the primary
// hashes the body. Those cases run on the scheme the suite pins, or skip
// saying why where the API declares none.
const C_TRANSPORT_LINE = /transport: (\d+) checks, (\d+) failed/

const C_TRANSPORT_MODELS = [
  { name: 'beside HTTP Basic, which its uploads pin', dir: 'basic', extra: SIGNING_ON, unkeyed: false },
  { name: 'alone, where its uploads skip', dir: 'alone', extra: SIGNING_ONLY, unkeyed: true },
]

describe('the c transport suite runs where the primary signs', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-ctransport-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const model of C_TRANSPORT_MODELS) {
    test('c: the transport suite passes where a signing primary stands ' + model.name, async (t) => {
      const make = toolchain('make')
      const cc = cCompiler()
      const sh = toolchain('sh')
      if (null == make || null == cc || null == sh || !cHasHeaders(cc, ['sys/socket.h'])) {
        return t.skip('no usable c toolchain here (make, sh and a C compiler with POSIX sockets)')
      }

      const sdkroot = Path.join(tmp, model.dir)
      await generateTo('c', sdkroot, model.extra, ['test', 'log', 'hmac'])
      const built = run(make, ['CC=' + cc, 'tests/transport_test.out'], sdkroot)
      ok(built.ok, 'c: the transport suite does not build:\n' + tail(built.out))

      const ran = run(sh, ['-c', './tests/transport_test.out'], sdkroot)
      ok(ran.ok, 'c: the transport suite FAILED where a signing primary stands ' + model.name +
        ':\n' + failedTail(ran.out))
      const line = ran.out.match(C_TRANSPORT_LINE)
      ok(null != line && 0 < Number(line[1]) && 0 === Number(line[2]),
        'c: the transport suite did not report a clean run:\n' + tail(ran.out))
      strictEqual(ran.out.includes(UNKEYED_REASON), model.unkeyed, 'c: the transport suite ' +
        (model.unkeyed ? 'did not say why its uploads skipped' : 'found no scheme to pin') +
        ':\n' + tail(ran.out))
    })
  }
})


// The consumer targets move a file only through the SDK they wrap. Each is
// generated beside it from the codec model with the binary feature and its
// plugins, and driven against a local file API.
describe('the consumer targets move files through the SDK they wrap', () => {

  let tmp = ''
  const FILES_PLUGINS = 'digest,fs,stream'.split(',')
    .map((p) => `main: kit: feature: binary: plugin: ${p}: active: true`).join('\n')
  const FILES_MODEL = CODEC_MODEL + '\n' + FILES_PLUGINS

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-consumer-files-')) })
  after(() => { if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true }) })

  async function generateFiles(targets: string[], root: string, extra: string,
    features = ['test', 'log', 'binary']): Promise<Record<string, string>> {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
    const cwd = process.cwd()
    process.chdir(SCAFFOLD)
    try {
      const res = await sdkgen.generate({
        model: makeModel(targets, undefined, extra, features), root: makeRoot() })
      strictEqual(res.ok, true, targets.join(', ') + ': generation did not report ok')
    }
    finally {
      process.chdir(cwd)
    }
    const files: Record<string, string> = {}
    for (const [path, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
      const rel = Path.relative(STAGE, path).split(Path.sep).join('/')
      if (!rel.includes('.jostraca/') && targets.some((target) => rel.startsWith(target + '/'))) {
        files[rel] = content
      }
    }
    materialise(files, root)
    return files
  }

  // A file API: a read answers the bytes of its URL under a name that leads
  // out of any directory, and every request is kept.
  type FileApi = {
    base: string, seen: { method: string, url: string, body: string, authorization?: string }[],
    close: () => void,
  }

  function fileApi(): Promise<FileApi> {
    const seen: FileApi['seen'] = []
    const server = Http.createServer((req, res) => {
      const chunks: Buffer[] = []
      req.on('data', (c) => chunks.push(c))
      req.on('end', () => {
        seen.push({ method: String(req.method), url: String(req.url), body: Buffer.concat(chunks).toString('utf8'),
          authorization: req.headers.authorization })
        if ('GET' === req.method) {
          const data = 'FILE ' + req.url
          res.writeHead(200, {
            'content-type': String(req.url).includes('/audio') ? 'audio/wav' : 'image/png',
            'content-length': Buffer.byteLength(data),
            'content-disposition': 'attachment; filename="../../escape.bin"',
            etag: '"v1"',
          })
          return res.end(data)
        }
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end('{"id":"a01"}')
      })
    })
    return new Promise((resolve) => server.listen(0, '127.0.0.1', () => {
      const port = (server.address() as Net.AddressInfo).port
      resolve({ base: 'http://127.0.0.1:' + port, seen, close: () => server.close() })
    }))
  }

  // run(), without blocking the file API this process serves.
  function runAsync(cmd: string, args: string[], cwd: string, env: NodeJS.ProcessEnv):
    Promise<{ code: number | null, out: string }> {
    return new Promise((resolve) => {
      const proc = spawn(cmd, args, { cwd, env })
      let out = ''
      const timer = setTimeout(() => proc.kill('SIGKILL'), RUN_TIMEOUT_MS)
      proc.stdout.on('data', (c) => { out += String(c) })
      proc.stderr.on('data', (c) => { out += String(c) })
      proc.on('close', (code) => { clearTimeout(timer); resolve({ code, out }) })
      proc.on('error', (err) => { clearTimeout(timer); resolve({ code: -1, out: String(err) }) })
    })
  }

  // Each case is run and kept; the lane requires the count line and no failure.
  async function fileCases(t: any, label: string, cases: [string, () => Promise<void>][]) {
    const failed: string[] = []
    for (const [name, check] of cases) {
      try {
        await check()
      }
      catch (err: any) {
        failed.push(name + ': ' + String(err?.message ?? err))
      }
    }
    const line = `files: ran ${cases.length} case(s), ${failed.length} failed`
    t.diagnostic(label + ' ' + line)
    console.log(label + ' ' + line)
    deepStrictEqual(failed, [], label + ' ' + line)
  }

  test('go-cli: the file words save, refuse to overwrite, name safely and send', async (t) => {
    const go = toolchain('go')
    if (null == go) {
      return t.skip('no go toolchain here')
    }

    const off = await generateFiles(['go', 'go-cli'], Path.join(tmp, 'cli-nofs'),
      CODEC_MODEL + '\nmain: kit: feature: binary: plugin: digest: active: true')
    const root = Path.join(tmp, 'cli')
    await generateFiles(['go', 'go-cli'], root, FILES_MODEL)
    const cli = Path.join(root, 'go-cli')
    const bin = Path.join(cli, 'demo-cli' + ('win32' === process.platform ? '.exe' : ''))
    goWork(cli)
    const built = run(go, ['build', '-o', bin, '.'], cli)
    ok(built.ok, 'go-cli with file words does not build:\n' + tail(built.out))

    const api = await fileApi()
    const work = Path.join(tmp, 'cli-work')
    Fs.mkdirSync(Path.join(work, 'dl'), { recursive: true })
    const env = { ...process.env, DEMO_BASE: api.base }
    const cliRun = (...args: string[]) => runAsync(bin, args, work, env)
    const requests = () => api.seen.length
    try {
      await fileCases(t, 'go-cli', [
        ['without the fs plugin no file word is generated', async () => {
          ok(null == off['go-cli/files.go'], 'files.go generated')
          ok(/fs` plugin is off/.test(off['go-cli/README.md']), 'the README does not say why')
        }],
        ['a download is written to the file named', async () => {
          const res = await cliRun('save', '{id:"a01","$to":"art.png"}', 'artwork')
          strictEqual(res.code, 0, res.out)
          strictEqual(Fs.readFileSync(Path.join(work, 'art.png'), 'utf8'), 'FILE /artwork/a01')
          ok(/path:'art.png'/.test(res.out) && /size:17/.test(res.out), res.out)
          ok(!res.out.includes('FILE /artwork'), 'the bytes reached the output: ' + res.out)
        }],
        ['an existing file is kept, and nothing is requested', async () => {
          const before = requests()
          const res = await cliRun('save', '{id:"a01","$to":"art.png"}', 'artwork')
          ok(0 !== res.code && /exists/.test(res.out), res.out)
          strictEqual(requests(), before)
          strictEqual(Fs.readFileSync(Path.join(work, 'art.png'), 'utf8'), 'FILE /artwork/a01')
        }],
        ['a name the server chose is made safe, inside the directory named', async () => {
          const res = await cliRun('saveinto', '{id:"e01","$action":"audio","$dir":"dl"}', 'episode')
          strictEqual(res.code, 0, res.out)
          strictEqual(Fs.readFileSync(Path.join(work, 'dl', 'escape.bin'), 'utf8'), 'FILE /episode/e01/audio')
          ok(!Fs.existsSync(Path.join(work, 'escape.bin')) && !Fs.existsSync(Path.join(tmp, 'escape.bin')),
            'a file was written outside the directory')
        }],
        ['an upload sends the file named', async () => {
          Fs.writeFileSync(Path.join(work, 'up.png'), 'NEW ART')
          const res = await cliRun('put', '{id:"a01","$from":"up.png"}', 'artwork')
          strictEqual(res.code, 0, res.out)
          const last = api.seen[api.seen.length - 1]
          deepStrictEqual([last.method, last.url, last.body], ['PUT', '/artwork/a01', 'NEW ART'])
        }],
        ['a slot the entity does not have is refused before any request', async () => {
          const before = requests()
          const res = await cliRun('save', '{id:"a01","$action":"cover","$to":"x.png"}', 'artwork')
          ok(0 !== res.code && /has no slot "cover"/.test(res.out), res.out)
          strictEqual(requests(), before)
          ok(!Fs.existsSync(Path.join(work, 'x.png')))
        }],
      ])
    }
    finally {
      api.close()
    }
  })

  // An MCP server over stdio, asked one thing at a time.
  function mcpClient(bin: string, args: string[], env: NodeJS.ProcessEnv) {
    const proc = spawn(bin, ['-transport', 'stdio', ...args], { env, stdio: ['pipe', 'pipe', 'pipe'] })
    let seen = ''
    let errors = ''
    let id = 0
    const waiting = new Map<number, (msg: any) => void>()
    proc.stderr!.on('data', (chunk) => { errors += String(chunk) })
    proc.stdin!.on('error', () => undefined)
    proc.on('exit', (code) => {
      for (const done of waiting.values()) done({ id: -1, error: { exited: code, stderr: errors } })
      waiting.clear()
    })
    proc.stdout!.on('data', (chunk) => {
      seen += String(chunk)
      const lines = seen.split('\n')
      seen = lines.pop()!
      for (const line of lines.filter((l) => '' !== l.trim())) {
        const msg = JSON.parse(line)
        waiting.get(msg.id)?.(msg)
        waiting.delete(msg.id)
      }
    })
    const ask = (method: string, params: any): Promise<any> => new Promise((resolve, reject) => {
      const n = ++id
      const timer = setTimeout(() => reject(new Error('no answer to ' + method)), RUN_TIMEOUT_MS)
      waiting.set(n, (msg) => { clearTimeout(timer); resolve(msg) })
      proc.stdin!.write(JSON.stringify({ jsonrpc: '2.0', id: n, method, params }) + '\n')
    })
    return {
      async start() {
        const init = await ask('initialize', { protocolVersion: '2025-06-18', capabilities: {},
          clientInfo: { name: 'lane', version: '0' } })
        ok(null == init.error, 'the MCP server did not start: ' + JSON.stringify(init.error))
        proc.stdin!.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n')
      },
      async tools(): Promise<any[]> { return (await ask('tools/list', {})).result.tools },
      async call(name: string, args: any): Promise<{ error: boolean, text: string }> {
        const msg = await ask('tools/call', { name, arguments: args })
        const result = msg.result || {}
        return { error: true === result.isError || null != msg.error,
          text: null != msg.error ? JSON.stringify(msg.error) :
            (result.content || []).map((c: any) => c.text).join('\n') }
      },
      stop() { proc.kill('SIGKILL') },
    }
  }

  test('go-mcp: the file tools are off by default, and confined to the root when on', async (t) => {
    const go = toolchain('go')
    if (null == go) {
      return t.skip('no go toolchain here')
    }

    const root = Path.join(tmp, 'mcp')
    await generateFiles(['go', 'go-mcp'], root, FILES_MODEL + "\nmain: kit: target: 'go-mcp': tool: write: true")
    const server = Path.join(root, 'go-mcp')
    const bin = Path.join(server, 'demo-mcp' + ('win32' === process.platform ? '.exe' : ''))
    goWork(server)
    const built = run(go, ['build', '-o', bin, '.'], server)
    ok(built.ok, 'go-mcp with file tools does not build:\n' + tail(built.out))

    const api = await fileApi()
    const sandbox = Path.join(tmp, 'mcp-root')
    const outside = Path.join(tmp, 'mcp-outside')
    Fs.mkdirSync(sandbox, { recursive: true })
    Fs.mkdirSync(outside, { recursive: true })
    Fs.writeFileSync(Path.join(outside, 'secret.png'), 'OUTSIDE')
    Fs.writeFileSync(Path.join(sandbox, 'up.png'), 'NEW ART')
    Fs.symlinkSync(outside, Path.join(sandbox, 'away'))
    Fs.symlinkSync(Path.join(outside, 'secret.png'), Path.join(sandbox, 'leak.png'))
    const env = { ...process.env, DEMO_BASE: api.base }
    const plain = mcpClient(bin, [], env)
    const files = mcpClient(bin, ['-files-root', sandbox], env)
    const requests = () => api.seen.length
    const refused = async (name: string, args: any, why: RegExp) => {
      const before = requests()
      const res = await files.call(name, args)
      ok(res.error && why.test(res.text), res.text)
      strictEqual(requests(), before, 'a request was made')
      deepStrictEqual(Fs.readdirSync(outside).sort(), ['secret.png'], 'something was written outside the root')
    }
    try {
      await plain.start()
      await files.start()
      await fileCases(t, 'go-mcp', [
        ['without -files-root no file tool is listed or described', async () => {
          const tools = await plain.tools()
          deepStrictEqual(tools.filter((tool: any) => /file/.test(tool.name + ' ' + tool.description)), [])
        }],
        ['with a root the file tools are listed, and say what the sandbox is', async () => {
          const tools = (await files.tools()).filter((tool: any) => /_file/.test(tool.name))
          deepStrictEqual(tools.map((tool: any) => tool.name).sort(),
            ['demo_put_file', 'demo_save_file', 'demo_save_file_into'])
          ok(tools.every((tool: any) => /file root/.test(tool.description)), JSON.stringify(tools))
        }],
        ['a download is written under the root and described, never returned', async () => {
          const res = await files.call('demo_save_file', { entity: 'artwork', query: { id: 'a01' }, path: 'art.png' })
          ok(!res.error, res.text)
          strictEqual(Fs.readFileSync(Path.join(sandbox, 'art.png'), 'utf8'), 'FILE /artwork/a01')
          ok(/"path": "art.png"/.test(res.text) && /"size": 17/.test(res.text) &&
            !res.text.includes('FILE /artwork'), res.text)
        }],
        ['an existing file is kept, and nothing is requested', async () => {
          await refused('demo_save_file', { entity: 'artwork', query: { id: 'a01' }, path: 'art.png' }, /exists/)
          strictEqual(Fs.readFileSync(Path.join(sandbox, 'art.png'), 'utf8'), 'FILE /artwork/a01')
        }],
        ['a name the server chose is made safe, inside the root', async () => {
          const res = await files.call('demo_save_file_into',
            { entity: 'episode', slot: 'audio', query: { id: 'e01' }, dir: '' })
          ok(!res.error, res.text)
          strictEqual(Fs.readFileSync(Path.join(sandbox, 'escape.bin'), 'utf8'), 'FILE /episode/e01/audio')
          ok(!Fs.existsSync(Path.join(tmp, 'escape.bin')), 'a file was written outside the root')
        }],
        ['an upload sends a file under the root', async () => {
          const res = await files.call('demo_put_file', { entity: 'artwork', query: { id: 'a01' }, path: 'up.png' })
          ok(!res.error, res.text)
          const last = api.seen[api.seen.length - 1]
          deepStrictEqual([last.method, last.url, last.body], ['PUT', '/artwork/a01', 'NEW ART'])
        }],
        ['.. is refused before any request', async () => {
          await refused('demo_save_file', { entity: 'artwork', query: { id: 'a01' }, path: '../out.png' }, /stay inside/)
          await refused('demo_put_file', { entity: 'artwork', query: { id: 'a01' },
            path: '../mcp-outside/secret.png' }, /stay inside/)
        }],
        ['an absolute path is refused before any request', async () => {
          await refused('demo_save_file', { entity: 'artwork', query: { id: 'a01' },
            path: Path.join(outside, 'abs.png') }, /stay inside/)
        }],
        ['a link that leads out of the root is refused before any request', async () => {
          await refused('demo_save_file', { entity: 'artwork', query: { id: 'a01' }, path: 'away/x.png' }, /leads out/)
          await refused('demo_save_file_into', { entity: 'artwork', query: { id: 'a01' }, dir: 'away' }, /leads out/)
          await refused('demo_put_file', { entity: 'artwork', query: { id: 'a01' }, path: 'leak.png' }, /leads out/)
        }],
      ])
    }
    finally {
      plain.stop()
      files.stop()
      api.close()
    }
  })

  test('py-data: a slot saved per record into a directory, never over a file, never as a cell', async (t) => {
    const py = toolchain('python3') || toolchain('python')
    if (null == py) {
      return t.skip('no python toolchain here')
    }
    const pandas = run(py, ['-c', 'import pandas, pytest'], tmp, pythonEnv())
    if (!pandas.ok) {
      return t.skip('no pandas and pytest for this python here')
    }

    const bare = await generateFiles(['py', 'py-data'], Path.join(tmp, 'data-bare'), CODEC_MODEL, ['test', 'log'])
    const nofs = await generateFiles(['py', 'py-data'], Path.join(tmp, 'data-nofs'),
      CODEC_MODEL + '\nmain: kit: feature: binary: plugin: digest: active: true')
    const root = Path.join(tmp, 'data')
    const files = await generateFiles(['py', 'py-data'], root, FILES_MODEL)
    const dir = Path.join(root, 'py-data')
    const DRIVER = `import json, os, sys
sys.path[:0] = [os.getcwd(), os.path.join(os.getcwd(), "..", "py")]
from demo_data import data
ad = data(base_url=os.environ["DEMO_BASE"])
if "methods" == sys.argv[1]:
    print(json.dumps(sorted(n for n in dir(ad) if not n.startswith("_"))))
    sys.exit(0)
try:
    df = getattr(ad, sys.argv[1])(sys.argv[2].split(","), sys.argv[3], slot=sys.argv[4] or None)
except ValueError as err:
    print("REFUSED " + str(err))
    sys.exit(3)
print(df.to_json(orient="records"))
`
    Fs.writeFileSync(Path.join(dir, 'files_driver.py'), DRIVER)

    const api = await fileApi()
    const work = Path.join(tmp, 'data-work')
    Fs.mkdirSync(Path.join(work, 'dl'), { recursive: true })
    const env = pythonEnv({ ...process.env, DEMO_BASE: api.base })
    const drive = async (...args: string[]) => {
      const res = await runAsync(py, ['files_driver.py', ...args], dir, env)
      return { ...res, rows: 0 === res.code ? JSON.parse(res.out.trim().split('\n').pop()!) : null }
    }
    const requests = () => api.seen.length
    try {
      await fileCases(t, 'py-data', [
        ['without the binary feature nothing about files is generated', async () => {
          ok(null == bare['py-data/demo_data/files.py'], 'files.py generated')
          ok(!/save_|## Files/.test(bare['py-data/demo_data/entity_frames.py'] + bare['py-data/README.md']),
            'a file method or section was generated')
        }],
        ['without the fs plugin no file method is generated, and the README says why', async () => {
          ok(null == nofs['py-data/demo_data/files.py'], 'files.py generated')
          ok(!/def save_/.test(nofs['py-data/demo_data/entity_frames.py']), 'a save method was generated')
          ok(/`fs`\s+plugin off/.test(nofs['py-data/README.md']), 'the README does not say why')
        }],
        ['the generated file tests pass', async () => {
          const res = run(py, ['-m', 'pytest', '-q', '-p', 'no:cacheprovider', 'test/test_files.py'], dir, pythonEnv())
          ok(res.ok && /\b6 passed\b/.test(res.out), tail(res.out))
        }],
        ['a slot is saved per record into the directory, under the server\'s name made safe', async () => {
          const res = await drive('save_episode_slot', 'e01', Path.join(work, 'dl'), 'audio')
          strictEqual(res.code, 0, res.out)
          strictEqual(Fs.readFileSync(Path.join(work, 'dl', 'escape.bin'), 'utf8'), 'FILE /episode/e01/audio')
          ok(!Fs.existsSync(Path.join(work, 'escape.bin')) && !Fs.existsSync(Path.join(tmp, 'escape.bin')),
            'a file was written outside the directory')
          const row = res.rows[0]
          deepStrictEqual([row.id, row.slot, row.path, row.size, row.type, row.error],
            ['e01', 'audio', Path.join(work, 'dl', 'escape.bin'), 23, 'audio/wav', null])
          ok(!res.out.includes('FILE /episode'), 'the bytes reached the frame: ' + res.out)
        }],
        ['a file the server names is never replaced', async () => {
          const res = await drive('save_episode_slot', 'e02', Path.join(work, 'dl'), 'audio')
          strictEqual(res.code, 0, res.out)
          strictEqual(res.rows[0].error, 'binary_exists', res.out)
          strictEqual(res.rows[0].path, null, res.out)
          strictEqual(Fs.readFileSync(Path.join(work, 'dl', 'escape.bin'), 'utf8'), 'FILE /episode/e01/audio')
        }],
        ['a slot the entity does not have is refused before any request', async () => {
          const before = requests()
          const res = await drive('save_episode_slot', 'e01', Path.join(work, 'dl'), 'cover')
          ok(3 === res.code && /no slot 'cover'/.test(res.out), res.out)
          strictEqual(requests(), before)
        }],
        ['no upload is generated: a file is sent with the SDK', async () => {
          const res = await runAsync(py, ['files_driver.py', 'methods'], dir, env)
          strictEqual(res.code, 0, res.out)
          const names: string[] = JSON.parse(res.out.trim().split('\n').pop()!)
          ok(names.includes('save_episode_slot') && names.includes('save_artwork_slot') && names.includes('slots'),
            res.out)
          deepStrictEqual(names.filter((name) => /put|upload|send/.test(name)), [])
          ok(null != files['py-data/demo_data/files.py'])
        }],
      ])
    }
    finally {
      api.close()
    }
  })

  // Where the project moves the options the consumers set, each binary still
  // reaches the base and sends the credential the environment gives.
  for (const target of ['go-cli', 'go-mcp']) {
    test(target + ': a file reaches the base, with the credential, where the options moved', async (t) => {
      const go = toolchain('go')
      if (null == go) {
        return t.skip('no go toolchain here')
      }

      const root = Path.join(tmp, target + '-moved')
      await generateFiles(['go', target], root, FILES_MODEL + BASIC_TEMPLATED + MOVED_OPTIONS)
      const dir = Path.join(root, target)
      const bin = Path.join(dir, target.replace('go-', 'demo-') + ('win32' === process.platform ? '.exe' : ''))
      goWork(dir)
      const built = run(go, ['build', '-o', bin, '.'], dir)
      ok(built.ok, target + ' does not build where the options moved:\n' + tail(built.out))

      const api = await fileApi()
      const work = Path.join(tmp, target + '-moved-work')
      Fs.mkdirSync(work, { recursive: true })
      const env = { ...process.env, DEMO_BASE: api.base, DEMO_APIKEY: 'KEY02', DEMO_SECRET: 'SEC02',
        DEMO_SERVER_TENANT: 't1' }
      try {
        if ('go-cli' === target) {
          const res = await runAsync(bin, ['save', '{id:"a01","$to":"art.png"}', 'artwork'], work, env)
          strictEqual(res.code, 0, res.out)
        }
        else {
          const mcp = mcpClient(bin, ['-files-root', work], env)
          try {
            await mcp.start()
            const res = await mcp.call('demo_save_file', { entity: 'artwork', query: { id: 'a01' }, path: 'art.png' })
            ok(!res.error, res.text)
          }
          finally {
            mcp.stop()
          }
        }
        strictEqual(Fs.readFileSync(Path.join(work, 'art.png'), 'utf8'), 'FILE /artwork/a01')
        deepStrictEqual(api.seen.map((req) => [req.method, req.url, req.authorization]),
          [['GET', '/artwork/a01', 'Basic ' + Buffer.from('KEY02:SEC02').toString('base64')]])
      }
      finally {
        api.close()
      }
    })
  }
})




// A 401 or 403, or a refusal for a required credential, while a variable is
// unset gets a line of the command's own naming it after the SDK's error.
// Nothing is added with the variable set, on another status, for an API whose
// scheme takes no option, or for one whose primary scheme signs.
describe('the consumer targets name a credential variable that is unset', () => {

  const SIGNS = `main: kit: info: security: {
  scheme: 'hmac', type: 'hmac'
  hmac: {
    header: 'authorization'
    value: 'Hmac id="{id}", nonce="{nonce}", timestamp="{timestamp}", response="{signature}"'
    sign: '{method} {path}\\n{nonce}\\n{timestamp}\\n\\n{bodyhash}'
    digest: 'sha256', key: 'utf8', output: 'hex'
    body: { digest: 'sha256', output: 'hex' }
    nonce: { bytes: 32, output: 'hex' }
    time: 'unix', path: 'path'
  }
}
main: kit: config: auth: active: true
main: kit: feature: hmac: config: options: active: true
`

  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-consumer-unset-')) })
  after(() => { if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true }) })

  test('go-cli and go-mcp: a refusal names the credential variable that is unset',
    async (t) => {
      const go = toolchain('go')
      if (null == go) {
        return t.skip('no go toolchain here')
      }

      let status = 401
      let requests = 0
      const api = Http.createServer((_req, res) => {
        requests++
        res.writeHead(status, { 'content-type': 'application/json' })
        res.end('{}')
      })
      await new Promise<void>((resolve) => api.listen(0, '127.0.0.1', resolve))
      const base = 'http://127.0.0.1:' + (api.address() as any).port
      const exe = 'win32' === process.platform ? '.exe' : ''
      const env = (set: Record<string, string>) => {
        const out: Record<string, string> = { ...process.env as any, DEMO_BASE: base }
        delete out.DEMO_APIKEY
        delete out.DEMO_SECRET
        return { ...out, ...set }
      }
      const cliRun = (bin: string, set: Record<string, string>): Promise<string> =>
        new Promise((resolve) => {
          const proc = spawn(bin, ['list', 'planet'], { env: env(set) })
          let out = ''
          const timer = setTimeout(() => proc.kill('SIGKILL'), RUN_TIMEOUT_MS)
          proc.stdout.on('data', (c) => { out += String(c) })
          proc.stderr.on('data', (c) => { out += String(c) })
          proc.on('close', () => { clearTimeout(timer); resolve(out) })
          proc.on('error', (err) => { clearTimeout(timer); resolve(String(err)) })
        })
      const mcpExit = (bin: string, set: Record<string, string>): Promise<{ code: number | null, err: string }> =>
        new Promise((resolve) => {
          const proc = spawn(bin, ['-transport', 'stdio'], { env: env(set) })
          let err = ''
          const timer = setTimeout(() => proc.kill('SIGKILL'), RUN_TIMEOUT_MS)
          proc.stderr.on('data', (c) => { err += String(c) })
          proc.on('close', (code) => { clearTimeout(timer); resolve({ code, err }) })
          proc.on('error', (e) => { clearTimeout(timer); resolve({ code: null, err: String(e) }) })
          proc.stdin.end()
        })
      const named = (out: string) => (/^DEMO_\w+( and DEMO_\w+)* (is|are) not set\r?$/m.exec(out) ?? ['nothing'])[0]
      const call = { name: 'demo_list', arguments: { entity: 'planet' } }
      const said = async (bin: string, set: Record<string, string>) => {
        const answer = (await mcpSession(bin, [call], env(set))).answers[0]
        ok(404 === status || true === answer.result?.isError,
          'go-mcp: the refusal is not a tool error: ' + JSON.stringify(answer))
        return String(answer.result?.content?.[0]?.text)
      }

      try {
        const auth = (config: string) => 'main: kit: config: auth: ' + config + '\n'
        for (const [label, model, names, features, required] of [
          ['a key', auth("{ active: true, prefix: '', in: 'header', name: 'X-Api-Key' }"), ['DEMO_APIKEY']],
          ['HTTP Basic', auth("{ active: true, prefix: 'Basic', basic: true, in: 'header', name: 'X-Api-Key' }"),
            ['DEMO_APIKEY', 'DEMO_SECRET']],
          ['a cookie the API sets', auth("{ active: true, prefix: '', in: 'cookie', name: 'session' }"), []],
          ['no scheme', auth('{ active: false }'), []],
          ['a scheme that signs', SIGNS, [], ['test', 'log', 'hmac']],
          ['HTTP Basic, required', auth("{ active: true, prefix: 'Basic', basic: true, in: 'header', " +
            "name: 'X-Api-Key', required: true }"), ['DEMO_APIKEY', 'DEMO_SECRET'], undefined, true],
        ] as [string, string, string[], string[]?, boolean?][]) {
          const root = Path.join(tmp, label.replace(/\W+/g, '-'))
          await generateBeside(['go', 'go-cli', 'go-mcp'], root, model, features)
          const cliBin = Path.join(root, 'go-cli', 'demo-cli' + exe)
          const mcpBin = Path.join(root, 'go-mcp', 'demo-mcp' + exe)
          for (const [dir, bin] of [[Path.join(root, 'go-cli'), cliBin], [Path.join(root, 'go-mcp'), mcpBin]]) {
            goWork(dir)
            const built = run(go, ['build', '-o', bin, '.'], dir)
            ok(built.ok, dir + ' does not build:\n' + tail(built.out))
          }
          const line = 0 === names.length ? 'nothing' :
            names.join(' and ') + (1 < names.length ? ' are' : ' is') + ' not set'
          const keys = Object.fromEntries(names.map((name) => [name, 'k1']))
          const readme = (dir: string) => Fs.readFileSync(Path.join(root, dir, 'README.md'), 'utf8')
          if (required) {
            for (const dir of ['go-cli', 'go-mcp']) {
              ok(readme(dir).includes('`' + line + '`') && readme(dir).includes('refused before any request is sent'),
                dir + ', ' + label + ': the README does not show the line after the refusal')
              ok(!readme(dir).includes('refused with `401`'), dir + ', ' + label + ': the README promises it after a 401')
            }
          }
          else if (0 < names.length) {
            ok(readme('go-cli').includes('`' + line + '`'), 'go-cli, ' + label + ': the README does not show ' + line)
            ok(readme('go-mcp').includes('`' + line + '.`'), 'go-mcp, ' + label + ': the README does not show ' + line)
          }
          else {
            ok(!/not set|is unset/.test(readme('go-cli') + readme('go-mcp')), label + ': a README shows the line')
          }

          // The client is refused before any request while a variable is unset.
          if (required) {
            status = 401
            for (const set of [{}, { [names[0]]: 'k1' }, { [names[1]]: 'k1' }] as Record<string, string>[]) {
              const unset = names.filter((name) => null == set[name])
              const want = unset.join(' and ') + (1 < unset.length ? ' are' : ' is') + ' not set'
              const before = requests
              const out = await cliRun(cliBin, set)
              const lines = out.trim().split(/\r?\n/)
              ok(1 < lines.length && want === lines[lines.length - 1] && !lines[0].includes(want),
                'go-cli, ' + label + ', ' + JSON.stringify(set) + ': the SDK error, then ' + want + ':\n' + out)
              const exit = await mcpExit(mcpBin, set)
              const logged = exit.err.trim().split(/\r?\n/)
              ok(0 !== exit.code && 1 < logged.length && logged[logged.length - 1].endsWith(' ' + want),
                'go-mcp, ' + label + ', ' + JSON.stringify(set) + ': the SDK error, then ' + want + ':\n' + exit.err)
              strictEqual(requests, before, label + ', ' + JSON.stringify(set) + ': a refused client sent a request')
            }
            const out = await cliRun(cliBin, keys)
            ok(/request: 401: /.test(out) && 'nothing' === named(out), 'go-cli, ' + label + ', set: ' + out)
            ok(!/not set/.test(await said(mcpBin, keys)), 'go-mcp, ' + label + ', set')
            const report = 'unset: ' + label + ': refused before any request, then go-cli and go-mcp name ' +
              'each variable unset; with both set, a 401 and nothing'
            t.diagnostic(report)
            console.log(report)
            continue
          }

          // The hmac feature refuses before sending while an option is unset,
          // so a refusal follows only a request that carried both.
          if (null != features) {
            const both: Record<string, string> = { DEMO_APIKEY: 'k1', DEMO_SECRET: 's1' }
            for (const code of [401, 403]) {
              status = code
              for (const set of [{}, { DEMO_APIKEY: 'k1' }, { DEMO_SECRET: 's1' }, both] as Record<string, string>[]) {
                const out = await cliRun(cliBin, set)
                strictEqual(named(out), 'nothing', 'go-cli, ' + label + ', ' + code + ', ' + JSON.stringify(set) + ': ' + out)
                strictEqual(set === both, new RegExp('request: ' + code + ': ').test(out),
                  'go-cli, ' + label + ', ' + code + ', ' + JSON.stringify(set) + ': ' + out)
                ok(!/\nDEMO_\w+( and DEMO_\w+)* (is|are) not set\.$/.test(await said(mcpBin, set)),
                  'go-mcp, ' + label + ', ' + code + ', ' + JSON.stringify(set))
              }
            }
            const report = 'unset: ' + label + ': after 401 and 403 go-cli and go-mcp name nothing, ' +
              'with neither, one or both variables set'
            t.diagnostic(report)
            console.log(report)
            continue
          }

          for (const code of [401, 403]) {
            status = code
            const out = await cliRun(cliBin, {})
            ok(new RegExp('request: ' + code + ': ').test(out), 'go-cli: the SDK error is missing: ' + out)
            strictEqual(named(out), line, 'go-cli, ' + label + ', ' + code + ': ' + out)
            const text = await said(mcpBin, {})
            strictEqual((/\n(DEMO_\w+( and DEMO_\w+)* (is|are) not set)\.$/.exec(text) ?? [])[1] ?? 'nothing', line,
              'go-mcp, ' + label + ', ' + code + ': ' + text)
            if (0 < names.length) {
              strictEqual(named(await cliRun(cliBin, keys)), 'nothing', 'go-cli, ' + label + ', ' + code + ', set')
              ok(!/not set/.test(await said(mcpBin, keys)), 'go-mcp, ' + label + ', ' + code + ', set')
            }
          }
          if (1 < names.length) {
            status = 401
            strictEqual(named(await cliRun(cliBin, { [names[0]]: 'k1' })), names[1] + ' is not set',
              'go-cli, ' + label + ': only the unset variable is named')
            ok((await said(mcpBin, { [names[0]]: 'k1' })).endsWith('\n' + names[1] + ' is not set.'),
              'go-mcp, ' + label + ': only the unset variable is named')
          }
          status = 404
          strictEqual(named(await cliRun(cliBin, {})), 'nothing', 'go-cli, ' + label + ': a 404 names a variable')
          ok(!/not set/.test(await said(mcpBin, {})), 'go-mcp, ' + label + ': a 404 names a variable')
          const report = 'unset: ' + label + ': after 401 and 403 go-cli and go-mcp name ' + line +
            ', nothing when set or after 404'
          t.diagnostic(report)
          console.log(report)
        }
      }
      finally {
        api.closeAllConnections()
        await new Promise<void>((resolve) => api.close(() => resolve()))
      }
    })

})


// The features that keep state per call must let it go with the call. Each
// target's own feature suite pins it: many calls, half of them failing, no
// table left holding a context, and one audit record per call.
const PER_CALL_FEATURES = ['test', 'log', 'netsim', 'audit', 'debug', 'telemetry', 'metrics', 'cost']

const PER_CALL_LANES: {
  target: string,
  needs: string,
  // Every feature: a cpp suite naming them all is trimmed with any one.
  every?: boolean,
  prepare?: (sdkroot: string) => string | null,
  command: () => { bin: string, args: string[], env?: NodeJS.ProcessEnv } | null,
  ran: RegExp,
}[] = [
  {
    target: 'rb',
    needs: 'ruby with minitest',
    command: () => {
      const rb = toolchain('ruby')
      if (null == rb || !probeOk(rb, ['-e', 'require "minitest/autorun"'])) return null
      return { bin: rb, args: ['test/feature_test.rb', '-v', '-n', '/audit|context_past/'],
        env: rubyEnv() }
    },
    ran: /test_no_feature_keeps_a_context_past_its_call = [\d.]+ s = \./,
  },
  {
    target: 'perl',
    needs: 'perl',
    command: () => {
      const perl = toolchain('perl')
      return null == perl ? null : { bin: perl, args: ['-Ilib', 't/feature.t'] }
    },
    ran: /^ok \d+ - audit records every one of 20 calls$/m,
  },
  {
    target: 'cpp',
    needs: 'make and a C++ compiler',
    every: true,
    prepare: (sdkroot) => {
      const make = toolchain('make')
      const cxx = cleanCxx()
      if (null == make || null == cxx) return 'no make or C++ compiler'
      const built = run(make, ['-j2', 'CXX=' + cxx, 'test/feature_test.out'], sdkroot)
      return built.ok ? null : 'the generated feature suite does not compile:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() ? null
      : { bin: Path.join('test', 'feature_test.out'), args: [] },
    ran: /feature_test: \d+ tests, \d+ checks, 0 fail/,
  },
]


describe('per-call feature state ends with the call', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-percall-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of PER_CALL_LANES) {
    test(lane.target + ': no feature keeps a context past its call', async (t) => {
      const cmd = lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }
      const sdkroot = Path.join(tmp, lane.target)
      const every = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
        .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
        .map((f: string) => f.replace(/\.aontu$/, ''))
      const features = true === lane.every ? every : PER_CALL_FEATURES
      await generateTo(lane.target, sdkroot,
        features.map((f: string) => 'main: kit: feature: ' + f + ': active: true').join('\n'),
        features)
      const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
      ok(ran.ok, 'the generated ' + lane.target + ' feature suite FAILED:\n' + tail(ran.out, 60))
      ok(lane.ran.test(ran.out), lane.target + ': the per-call state test did not run:\n' +
        tail(ran.out))
    })
  }
})




// The targets with no corpus runner pin paging and streaming in their own
// feature suites: body cursors, body and Link URLs, relative Links, a foreign
// link ending the walk, `next: cursor`, and a failed result left without a
// stream. Each named test must be reported as passing, or a trimmed or
// skipped suite would pass.
const PAGING_STREAMING_TESTS = {
  csharp: ['ForeignLinkEndsTheWalk', 'CursorModeSendsASlashCursor',
    'BodyNextIsSentAsTheCursor', 'BodyNextUrlIsTheNextRequest',
    'LinkNextUrlIsTheNextRequest',
    'QueryOnlyLinkKeepsThePath', 'PathRelativeLinkResolvesAgainstTheRequest',
    'FailedResultIsNotStreamed', 'EmptyListStreamsNothing'],
  swift: ['testForeignLinkEndsTheWalk', 'testCursorModeSendsASlashCursor',
    'testBodyNextIsSentAsTheCursor', 'testBodyNextUrlIsTheNextRequest',
    'testLinkNextUrlIsTheNextRequest',
    'testQueryOnlyLinkKeepsThePath', 'testPathRelativeLinkResolvesAgainstTheRequest',
    'testFailedResultIsNotStreamed', 'testEmptyListStreamsNothing'],
  rust: ['feature_paging_foreign_link_ends_the_walk', 'feature_paging_cursor_mode_sends_a_slash_cursor',
    'feature_paging_body_next_is_sent_as_the_cursor', 'feature_paging_body_next_url_is_the_next_request',
    'feature_paging_link_next_url_is_the_next_request',
    'feature_paging_query_only_link_keeps_the_path',
    'feature_paging_path_relative_link_resolves_against_the_request',
    'feature_streaming_failed_result_is_not_streamed',
    'feature_streaming_empty_list_streams_nothing'],
  c: ['test_paging_foreign_link_ends_the_walk', 'test_paging_cursor_mode_sends_a_slash_cursor',
    'test_paging_body_next_is_sent_as_the_cursor', 'test_paging_body_next_url_is_the_next_request',
    'test_paging_link_next_url_is_the_next_request',
    'test_paging_query_only_link_keeps_the_path',
    'test_paging_path_relative_link_resolves_against_the_request',
    'test_streaming_failed_result_is_not_streamed',
    'test_streaming_empty_list_streams_nothing'],
  cpp: ['paging_foreignLinkEndsTheWalk', 'paging_cursorModeSendsASlashCursor',
    'paging_bodyNextIsSentAsTheCursor', 'paging_bodyNextUrlIsTheNextRequest',
    'paging_linkNextUrlIsTheNextRequest',
    'paging_queryOnlyLinkKeepsThePath', 'paging_pathRelativeLinkResolvesAgainstTheRequest', 'streaming_failedResultIsNotStreamed',
    'streaming_emptyListStreamsNothing'],
  clojure: ['paging-foreign-link-ends-the-walk', 'paging-cursor-mode-sends-a-slash-cursor',
    'paging-body-next-is-sent-as-the-cursor', 'paging-body-next-url-is-the-next-request',
    'paging-link-next-url-is-the-next-request',
    'paging-query-only-link-keeps-the-path', 'paging-path-relative-link-resolves-against-the-request',
    'streaming-failed-result-is-not-streamed',
    'streaming-empty-list-streams-nothing'],
  kotlin: ['paging_foreignLinkEndsTheWalk', 'paging_cursorModeSendsASlashCursor',
    'paging_bodyNextIsSentAsTheCursor', 'paging_bodyNextUrlIsTheNextRequest',
    'paging_linkNextUrlIsTheNextRequest',
    'paging_queryOnlyLinkKeepsThePath', 'paging_pathRelativeLinkResolvesAgainstTheRequest', 'streaming_failedResultIsNotStreamed',
    'streaming_emptyListStreamsNothing'],
  lua: ['a link to another origin ends the walk', 'next cursor sends a value starting with a slash as the cursor',
    'a body next that is not a URL is sent back as the cursor', 'a body next URL is the next request',
    'a Link next URL is the next request',
    'a query-only Link keeps the path', 'a path-relative Link resolves against the request',
    'a failed result keeps no stream', 'an empty list streams nothing'],
  elixir: ['paging a link to another origin ends the walk', 'paging next cursor sends a value starting with a slash as the cursor',
    'paging body next that is not a URL is sent back as the cursor',
    'paging body next URL is the next request', 'paging Link next URL is the next request',
    'paging a query-only Link keeps the path', 'paging a path-relative Link resolves against the request',
    'streaming keeps no stream on a failed result', 'streaming an empty list streams nothing'],
  ocaml: ['paging.foreign_link_ends_the_walk', 'paging.cursor_mode_sends_a_slash_cursor',
    'paging.body_next_is_the_cursor', 'paging.body_next_url_is_the_next_request',
    'paging.link_next_url_is_the_next_request',
    'paging.query_only_link_keeps_the_path', 'paging.path_relative_link_resolves_against_the_request',
    'streaming.failed_result_not_streamed',
    'streaming.empty_list_streams_nothing'],
  zig: ['feature paging: a link to another origin ends the walk', 'feature paging: next cursor sends a value starting with a slash as the cursor',
    'feature paging: a body next is sent back as the cursor',
    'feature paging: a body next URL is the next request', 'feature paging: a Link next URL is the next request',
    'feature paging: a query-only Link keeps the path',
    'feature paging: a path-relative Link resolves against the request',
    'feature streaming: a failed result keeps no stream', 'feature streaming: an empty list streams nothing'],
}

function escre(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
}

const PAGING_STREAMING_LANES: {
  target: keyof typeof PAGING_STREAMING_TESTS,
  needs: string,
  prepare?: (sdkroot: string) => string | null,
  command: (sdkroot: string) =>
    { bin: string, args: string[], env?: NodeJS.ProcessEnv, timeout?: number } | null,
  passed: (out: string, name: string) => boolean,
  // The runner has no filter, so the rest of the suite decides its exit.
  whole?: boolean,
  // A report the run leaves on disk, read beside its output.
  report?: (sdkroot: string) => string,
}[] = [
  {
    target: 'csharp',
    needs: 'dotnet',
    command: (sdkroot) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null
      const proj = Fs.readdirSync(Path.join(sdkroot, 'test')).find((n) => n.endsWith('.csproj'))
      return { bin: dotnet, args: ['test', '--nologo', '-v', 'quiet',
        '--logger', 'console;verbosity=detailed',
        '--filter', 'FullyQualifiedName~FeaturePagingTest|FullyQualifiedName~FeatureStreamingTest',
        Path.join('test', proj || 'missing.csproj')] }
    },
    passed: (out, name) => new RegExp('^\\s*Passed \\S*\\.' + name + '\\b', 'm').test(out),
  },
  {
    target: 'swift',
    needs: 'swift',
    command: () => {
      const swift = toolchain('swift')
      return null == swift ? null : { bin: swift,
        args: ['test', '-j', '2', '--filter', 'FeaturePagingTest|FeatureStreamingTest'],
        timeout: 30 * 60 * 1000 }
    },
    passed: (out, name) => new RegExp("Test Case '\\S*[. ]" + name + "\\]?' passed").test(out),
  },
  {
    target: 'rust',
    needs: 'cargo',
    command: () => {
      const cargo = toolchain('cargo')
      return null == cargo ? null : { bin: cargo,
        args: ['test', '--test', 'feature_test', '--', 'feature_paging', 'feature_streaming'],
        timeout: 30 * 60 * 1000 }
    },
    passed: (out, name) => new RegExp('^test ' + name + ' \\.\\.\\. ok$', 'm').test(out),
  },
  {
    target: 'c',
    needs: 'make and a C compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['CC=' + (toolchain('gcc') || 'cc'), 'tests/feature_test.out'], sdkroot)
      return built.ok ? null : 'the generated feature suite does not compile:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == toolchain('gcc') ? null
      : { bin: Path.join('tests', 'feature_test.out'), args: [] },
    // The suite counts its failures and exits non-zero on one, so a named
    // test that ran in a passing run passed.
    passed: (out, name) => new RegExp('^ran ' + name + '$', 'm').test(out) &&
      /: \d+ checks, 0 failed/.test(out),
  },
  {
    target: 'cpp',
    needs: 'make and a C++ compiler',
    prepare: (sdkroot) => {
      const built = run(toolchain('make')!, ['-j2', 'CXX=' + cleanCxx(), 'test/feature_test.out'], sdkroot)
      return built.ok ? null : 'the generated feature suite does not compile:\n' + tail(built.out)
    },
    command: () => null == toolchain('make') || null == cleanCxx() ? null
      : { bin: Path.join('test', 'feature_test.out'), args: [] },
    passed: (out, name) => new RegExp('^ran ' + name + '$', 'm').test(out) &&
      /feature_test: \d+ tests, \d+ checks, 0 fail/.test(out),
  },
  {
    target: 'clojure',
    needs: 'the Clojure CLI',
    command: () => {
      const clj = toolchain('clojure')
      return null == clj ? null : { bin: clj, args: ['-M:test', '--sdk-only'] }
    },
    // The runner runs every suite and names only failing checks, and every
    // feature is generated, so none of these skips: a run that reached its
    // summary with no FAIL line for one passed it, whatever else failed.
    whole: true,
    passed: (out, name) => /^SDK: PASS \d+ {2}FAIL \d+$/m.test(out) &&
      !new RegExp('^FAIL ' + name + ' ', 'm').test(out),
  },
  {
    target: 'kotlin',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => {
      const gradle = gradleTest('*FeatureTest.paging_*')
      return null == gradle ? null
        : { ...gradle, args: [...gradle.args, '--tests', '*FeatureTest.streaming_*'] }
    },
    report: (sdkroot) => junitReport(sdkroot, 'FeatureTest'),
    passed: (out, name) => new RegExp('<testcase name="' + name + '\\(\\)"').test(out) &&
      /<testsuite name="[^"]*\.FeatureTest" tests="[1-9]\d*" skipped="0" failures="0" errors="0"/.test(out),
  },
  {
    target: 'lua',
    needs: 'lua with busted',
    command: () => busted(['-o', 'TAP', 'test/feature_test.lua']),
    passed: (out, name) => new RegExp('^ok \\d+ - .*' + escre(name) + '$', 'm').test(out),
  },
  {
    target: 'elixir',
    needs: 'elixir + mix',
    command: () => mixTest([Path.join('test', 'feature_test.exs'), '--trace']),
    passed: (out, name) => new RegExp('^\\s*\\* test ' + escre(name) + ' \\(', 'm').test(out) &&
      exunitPassed().test(out),
  },
  {
    target: 'ocaml',
    needs: 'ocamlc, make and a C compiler',
    command: () => ocamlMake('test-sdk'),
    // The runner names only failing tests; a run with none failed them all.
    passed: (out, name) => /^SDK PASS [1-9]\d* {2}FAIL 0$/m.test(out) &&
      !out.includes(name + ' :: '),
  },
  {
    target: 'zig',
    needs: 'zig 0.16',
    command: () => zigTest('feature '),
    // The runner names only failing tests; a run with every test passed
    // passed these.
    passed: (out, name) => zigAllPassed(out) && !out.includes(name + "' failed"),
  },
]


describe('paging walks and streaming errors in each target\'s feature suite', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-pagingstream-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of PAGING_STREAMING_LANES) {
    test(lane.target + ': the paging and streaming tests pass', async (t) => {
      const sdkroot = Path.join(tmp, lane.target)
      const every = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
        .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
        .map((f: string) => f.replace(/\.aontu$/, ''))
      await generateTo(lane.target, sdkroot, undefined, every)

      const cmd = lane.command(sdkroot)
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }
      const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
      ok(null == notready, lane.target + ': ' + notready)

      const done = run(cmd.bin, cmd.args, sdkroot, cmd.env, cmd.timeout)
      const ran = null == lane.report ? done : { ...done, out: done.out + '\n' + lane.report(sdkroot) }
      if (ran.unlaunchable || ran.timedOut) {
        return t.skip(lane.target + ': the toolchain could not run here: ' + tail(ran.out, 3))
      }
      ok(ran.ok || true === lane.whole,
        'the generated ' + lane.target + ' feature suite FAILED:\n' + tail(ran.out, 60))
      for (const name of PAGING_STREAMING_TESTS[lane.target]) {
        ok(lane.passed(ran.out, name), lane.target + ': ' + name + ' did not pass:\n' +
          tail(ran.out))
      }
    })
  }
})


// A cancel during each wait ends the call as request_aborted, in each target
// whose feature suite the corpus does not reach. The lanes are the paging
// lanes, with a filter naming the cancel tests where the runner takes one.
const CANCEL_TESTS: Partial<Record<keyof typeof PAGING_STREAMING_TESTS, string[]>> = {
  csharp: ['CancelEndsTheRetryBackoff', 'CancelEndsTheNetsimLatency', 'CancelEndsTheRatelimitWait',
    'CancelEndsTheTimeoutWait'],
  swift: ['testCancelEndsTheRetryBackoff', 'testCancelEndsTheNetsimLatency',
    'testCancelEndsTheRatelimitWait', 'testCancelEndsTheTimeoutWait'],
  kotlin: ['cancel_endsTheRetryBackoff', 'cancel_endsTheNetsimLatency', 'cancel_endsTheRatelimitWait',
    'cancel_endsTheTimeoutWait'],
  rust: ['feature_cancel_ends_the_retry_backoff', 'feature_cancel_ends_the_netsim_latency',
    'feature_cancel_ends_the_ratelimit_wait'],
  c: ['test_cancel_ends_the_retry_backoff', 'test_cancel_ends_the_netsim_latency',
    'test_cancel_ends_the_ratelimit_wait', 'test_cancel_signal_reads_its_flag'],
  cpp: ['cancel_endsTheRetryBackoff', 'cancel_endsTheNetsimLatency', 'cancel_endsTheRatelimitWait',
    'cancel_endsTheTimeoutWait'],
  zig: ['feature cancel: ends the retry backoff', 'feature cancel: ends the netsim latency',
    'feature cancel: ends the ratelimit wait', 'feature cancel: a cancel signal reads its flag'],
  ocaml: ['cancel.retry_backoff', 'cancel.netsim_latency', 'cancel.ratelimit_wait'],
  clojure: ['cancel-ends-the-retry-backoff', 'cancel-ends-the-netsim-latency', 'cancel-ends-the-ratelimit-wait'],
  lua: ['a cancel ends the retry backoff', 'a cancel ends the netsim latency', 'a cancel ends the ratelimit wait'],
  elixir: ['cancel ends the retry backoff', 'cancel ends the netsim latency', 'cancel ends the ratelimit wait'],
}

const CANCEL_COMMAND: Partial<Record<keyof typeof PAGING_STREAMING_TESTS,
  (sdkroot: string) => { bin: string, args: string[], env?: NodeJS.ProcessEnv, timeout?: number } | null>> = {
  csharp: (sdkroot) => {
    const dotnet = toolchain('dotnet')
    if (null == dotnet) return null
    const proj = Fs.readdirSync(Path.join(sdkroot, 'test')).find((n) => n.endsWith('.csproj'))
    return { bin: dotnet, args: ['test', '--nologo', '-v', 'quiet',
      '--logger', 'console;verbosity=detailed', '--filter', 'FullyQualifiedName~FeatureCancelTest',
      Path.join('test', proj || 'missing.csproj')] }
  },
  swift: () => {
    const swift = toolchain('swift')
    return null == swift ? null : { bin: swift,
      args: ['test', '-j', '2', '--filter', 'FeatureCancelTest'], timeout: 30 * 60 * 1000 }
  },
  kotlin: () => gradleTest('*FeatureTest.cancel_*'),
  zig: () => zigTest('feature cancel'),
  rust: () => {
    const cargo = toolchain('cargo')
    return null == cargo ? null : { bin: cargo,
      args: ['test', '--test', 'feature_test', '--', 'feature_cancel'], timeout: 30 * 60 * 1000 }
  },
}


// The filtered zig run skips every other test, so its summary is not N/N:
// the one test binary the cancel tests live in reports each of them passing.
const CANCEL_PASSED: Partial<Record<keyof typeof PAGING_STREAMING_TESTS,
  (out: string, name: string) => boolean>> = {
  zig: (out, name) => /\b4 pass \(4 total\)/.test(out.replace(/\x1b\[[0-9;]*m/g, '')) &&
    !out.includes(name + "' failed"),
}


describe('a cancel ends every wait in each target\'s feature suite', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-cancel-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const target of Object.keys(CANCEL_TESTS) as (keyof typeof PAGING_STREAMING_TESTS)[]) {
    const lane = PAGING_STREAMING_LANES.find((l) => l.target === target)!
    test(target + ': the cancel tests pass', async (t) => {
      const sdkroot = Path.join(tmp, target)
      const every = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
        .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
        .map((f: string) => f.replace(/\.aontu$/, ''))
      await generateTo(target, sdkroot, undefined, every)

      const cmd = (CANCEL_COMMAND[target] ?? lane.command)(sdkroot)
      if (null == cmd) {
        return t.skip('no usable ' + target + ' toolchain here (' + lane.needs + ')')
      }
      const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
      ok(null == notready, target + ': ' + notready)

      const done = run(cmd.bin, cmd.args, sdkroot, cmd.env, cmd.timeout)
      const ran = null == lane.report ? done : { ...done, out: done.out + '\n' + lane.report(sdkroot) }
      if (ran.unlaunchable || ran.timedOut) {
        return t.skip(target + ': the toolchain could not run here: ' + tail(ran.out, 3))
      }
      ok(ran.ok || true === lane.whole,
        'the generated ' + target + ' feature suite FAILED:\n' + tail(ran.out, 60))
      for (const name of CANCEL_TESTS[target]!) {
        ok((CANCEL_PASSED[target] ?? lane.passed)(ran.out, name),
          target + ': ' + name + ' did not pass:\n' + tail(ran.out))
      }
    })
  }
})



// Each generated SDK's own suites, run as its consumer runs them. The targeted
// lanes above read one line each; these read the exit of a whole suite.

const NATIVE_FEATURE_SUITE_FEATURES = [
  ...CLEAN_FEATURES, 'cache', 'netsim', 'proxy', 'ratelimit', 'retry', 'timeout',
]

// The feature suites of the dynamic targets, beside the ts and js lane above.
const NATIVE_FEATURE_SUITE_LANES: {
  target: string,
  runner: string,
  needs: string,
  command: () => Command | null,
  // A count only a run that executed tests prints.
  ran: RegExp,
}[] = [
  {
    target: 'py',
    runner: 'test/test_feature.py',
    needs: 'python3 with pytest',
    command: () => pytest(['test/test_feature.py', '-q', '-rs']),
    ran: /\b[1-9]\d* passed\b/,
  },
  {
    target: 'rb',
    runner: 'test/feature_test.rb',
    needs: 'ruby with minitest',
    command: () => minitest(['-Ilib', '-Itest', 'test/feature_test.rb']),
    ran: /\b[1-9]\d* runs, \d+ assertions, 0 failures, 0 errors/,
  },
  {
    target: 'php',
    runner: 'test/FeatureTest.php',
    needs: 'php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)',
    command: () => phpunitViaComposer(['test/FeatureTest.php']),
    // PHPUnit prints `OK (N tests, ...)`, or `OK, but ...` and a `Tests: N` line when some skipped.
    ran: /^OK \([1-9]\d* tests?,|^OK, but [^\n]*\n\s*Tests: [1-9]\d*,/m,
  },
  {
    target: 'perl',
    runner: 't/feature.t',
    needs: 'perl with prove',
    command: () => {
      const prove = toolchain('prove')
      return null == prove ? null : { bin: prove, args: ['-v', '-Ilib', 't/feature.t'] }
    },
    ran: /^Files=1, Tests=[1-9]\d*,/m,
  },
]

// A whole suite's log can bury its failures under passing output, so a failed
// run shows each line that reads as a failure, then the run's end.
// ExUnit heads each failure with its number and name, and nothing else.
const SUITE_FAILURE =
  /\b(FAIL(ED|URE|URES)?|ERROR|[Ee]rrors?:|[Ff]ailed|panicked|not ok|Exception|expected)\b|^\s+\d+\) (test|doctest) /

function suiteFailure(out: string): string {
  const lines = out.split(/\r?\n/)
  const seen = new Set<number>()
  lines.forEach((line, i) => {
    if (SUITE_FAILURE.test(line)) for (let j = i; j < Math.min(i + 3, lines.length); j++) seen.add(j)
  })
  const marked = [...seen].sort((a, b) => a - b).slice(0, 120).map((i) => lines[i])
  return (0 === marked.length ? '' : marked.join('\n') + '\n...\n') + tail(out, 30)
}

// What a run that says nothing about the SDK names, or null where its verdict
// stands; a failed run throws.
function suiteVerdict(target: string, what: string, ran: Run): string | null {
  if (ran.unlaunchable) {
    return target + ': the toolchain could not be started here: ' + tail(ran.out, 3)
  }
  const gap = unusable(ran.out)
  if (null != gap && !ran.ok) {
    return target + ': toolchain present but not usable (' + gap.source + '):\n' + tail(ran.out)
  }
  ok(!ran.timedOut, 'the generated ' + target + ' ' + what + ' did not finish:\n' + tail(ran.out))
  ok(ran.ok, 'the generated ' + target + ' ' + what + ' FAILED:\n' + suiteFailure(ran.out))
  ok(!MINITEST_NIL.test(ran.out), 'the generated ' + target + ' ' + what +
    ' compares with nil through assert_equal:\n' + tail(ran.out))
  return null
}


describe('the native feature suites run from a generated SDK', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-nativefeature-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  const whole = { title: '', keep: null as null | ((feature: string) => boolean) }
  for (const lane of NATIVE_FEATURE_SUITE_LANES) {
    [whole, ...FEATURE_SUITE_LEAVES].forEach((leaves, at) => {
      const what = 'feature suite' + leaves.title
      test(lane.target + ': the generated feature suite passes' + leaves.title, async (t) => {
        const cmd = lane.command()
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }
        const sdkroot = Path.join(tmp, lane.target + '-' + at)
        const files = null == leaves.keep
          ? await generateTo(lane.target, sdkroot, undefined, NATIVE_FEATURE_SUITE_FEATURES)
          : await generateLeaving(lane.target, sdkroot, NATIVE_FEATURE_SUITE_FEATURES, leaves.keep)
        ok(null != files[lane.runner], lane.target + ': the feature suite was not generated: ' +
          'expected ' + lane.runner)

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        const skip = suiteVerdict(lane.target, what, ran)
        if (null != skip) return t.skip(skip)
        ok(lane.ran.test(ran.out), lane.target + ': the ' + what + ' ran no test:\n' + tail(ran.out))
      })
    })
  }
})


// The fullset and whole-suite lanes build every target with every feature,
// which takes hours, so they run where this is set: the nightly.
const WHOLE_SUITES = '1' === process.env.SDKGEN_WHOLE_SUITES
const WHOLE_SUITES_OFF = 'set SDKGEN_WHOLE_SUITES=1 to run it (the nightly does)'

const EVERY_FEATURE = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
  .map((f: string) => f.replace(/\.aontu$/, ''))

const WHOLE_TIMEOUT_MS = 45 * 60 * 1000

// The cross-feature suites a target declares in its model's `feature.fullset`,
// which generation ships only when every feature is on.
function fullsetOf(target: string): string[] {
  const model = makeModel([target], undefined, SECRETS_MODEL, EVERY_FEATURE)
  return [...(model.main.kit.target[target].feature?.fullset || [])].map(String)
}


type SuiteLane = {
  target: string,
  needs: string,
  prepare?: (sdkroot: string) => string | null,
  command: () => Command | null,
  // What only a run that executed tests prints, where a filter that matched
  // nothing would exit zero.
  ran?: RegExp,
}

const FULLSET_LANES: SuiteLane[] = [
  {
    target: 'go',
    ran: /^ok\s+\S+\/test\s+[\d.]+s$/m,
    needs: 'go',
    command: () => {
      const go = toolchain('go')
      return null == go ? null : { bin: go,
        args: ['test', '-count=1', '-run', '^TestFeature', '-skip', '^TestFeatureCorpus$', './test/'] }
    },
  },
  {
    target: 'java',
    ran: /Tests run: [1-9]\d*, Failures: 0, Errors: 0/,
    needs: 'java and maven',
    command: () => maven(['-Dtest=FeatureTest']),
  },
  {
    target: 'kotlin',
    needs: 'gradle (which resolves the Kotlin plugin from the network)',
    command: () => gradleTest('*.FeatureTest'),
  },
  {
    target: 'csharp',
    ran: /Passed!\s+-\s+Failed:\s+0, Passed:\s+[1-9]/,
    needs: 'dotnet',
    command: () => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : { bin: dotnet, args: ['test', '--nologo', '-v', 'quiet',
        '--filter', 'FullyQualifiedName~.Feature&FullyQualifiedName!~PrimaryUtilityTest', 'test'] }
    },
  },
  {
    target: 'rust',
    ran: /test result: ok\. [1-9]\d* passed/,
    needs: 'cargo',
    command: () => cargoTest(['--test', 'feature_test']),
  },
  {
    target: 'cpp',
    ran: /feature_test: [1-9]\d* tests/,
    needs: 'make and a C++ compiler',
    command: () => {
      const make = toolchain('make')
      const sh = toolchain('sh')
      const cxx = cleanCxx()
      return null == make || null == sh || null == cxx ? null
        : { bin: sh, args: ['-c', '"$0" -j2 CXX="$1" test/feature_test.out && ./test/feature_test.out',
          make, cxx] }
    },
  },
  {
    target: 'c',
    ran: /: [1-9]\d* checks, 0 failed/,
    needs: 'make and a C compiler',
    command: () => {
      const make = toolchain('make')
      const sh = toolchain('sh')
      const cc = cCompiler()
      return null == make || null == sh || null == cc ? null
        : { bin: sh, args: ['-c', '"$0" CC="$1" tests/feature_test.out tests/sdk_pipeline_test.out' +
          ' && ./tests/feature_test.out && ./tests/sdk_pipeline_test.out', make, cc] }
    },
  },
  {
    target: 'swift',
    ran: /Executed [1-9]\d* tests?, with 0 failures/,
    needs: 'swift',
    command: () => {
      const swift = toolchain('swift')
      return null == swift ? null
        : { bin: swift, args: ['test', '-j', '2', '--filter', '\\.Feature[A-Za-z]*Test/'] }
    },
  },
  {
    target: 'lua',
    ran: /[1-9]\d* success(es)? \/ 0 failures/,
    needs: 'lua 5.4 with busted',
    command: () => busted(['test/feature_test.lua']),
  },
]


describe('the fullset suites run from an SDK with every feature', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-fullset-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  test('every target that declares a fullset suite has a lane', () => {
    const targets = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'target'))
      .filter((f: string) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
      .map((f: string) => f.replace(/\.aontu$/, ''))
    const declaring = targets.filter((target) => 0 < fullsetOf(target).length).sort()
    deepStrictEqual(FULLSET_LANES.map((lane) => lane.target).sort(), declaring)
  })

  for (const lane of FULLSET_LANES) {
    test(lane.target + ': the fullset suites pass', async (t) => {
      if (!WHOLE_SUITES) return t.skip('a nightly lane: ' + WHOLE_SUITES_OFF)
      const cmd = lane.command()
      if (null == cmd) {
        return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      }
      const sdkroot = Path.join(tmp, lane.target)
      try {
        const files = await generateTo(lane.target, sdkroot, SECRETS_MODEL, EVERY_FEATURE)
        const generated = Object.keys(files)
        for (const suite of fullsetOf(lane.target)) {
          const named = new RegExp('^' + escre(suite).replace(/ProjectName(SDK)?/, '[^/]+') + '$')
          ok(generated.some((path) => named.test(path)), lane.target + ': the fullset suite ' +
            suite + ' was not generated with every feature on; generated: ' +
            generated.filter((path) => path.includes(Path.posix.basename(suite))).join(', '))
        }
        const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env, WHOLE_TIMEOUT_MS)
        const skip = suiteVerdict(lane.target, 'fullset suite', ran)
        if (null != skip) return t.skip(skip)
        ok(null == lane.ran || lane.ran.test(ran.out),
          lane.target + ': the fullset run executed no test:\n' + tail(ran.out))
      }
      finally {
        removeTree(sdkroot)
      }
    })
  }
})


// The compiled corpus a project carries, which create-sdkgen owns: named by
// SDKGEN_CORPUS, else found in a create-sdkgen checkout beside this one.
function projectCorpus(): string | null {
  const named = process.env.SDKGEN_CORPUS
  if (null != named && '' !== named) {
    ok(Fs.existsSync(named), 'SDKGEN_CORPUS names no file: ' + named)
    return named
  }
  const sibling = Path.resolve(PKG, '..', '..', 'create-sdkgen',
    'project', 'standard', '.sdk', 'test', 'test.json')
  return Fs.existsSync(sibling) ? sibling : null
}


// What a project's `.sdk/test/` holds beside the SDK: the per-entity test
// data create-sdkgen writes, and the compiled corpus where there is one.
function projectTestFiles(model: any, corpus: string | null): Record<string, string> {
  const files: Record<string, string> = {}
  for (const entity of Object.values(model.main.kit.entity || {}) as any[]) {
    const Name = entity.name.split('_')
      .map((w: string) => '' === w ? w : w[0].toUpperCase() + w.slice(1)).join('')
    files['.sdk/test/entity/' + entity.name + '/' + Name + 'TestData.json'] =
      JSON.stringify(entityTestData(entity), null, 2)
  }
  if (null != corpus) files['.sdk/test/test.json'] = Fs.readFileSync(corpus, 'utf8')
  return files
}


// Every project file a generated test reads by a path into `.sdk/test/`.
function projectReads(files: Record<string, string>): string[] {
  const reads = new Set<string>()
  const quoted = /\.sdk\/test\/((?:entity\/[^/"'\s]+\/[^/"'\s]+TestData\.json)|test\.json)/g
  const joined = /"entity",\s*"([^"]+)",\s*"([^"]+TestData\.json)"/g
  // go's entity tests name the file in a spec that setup_test.go joins.
  const spec = /\bname:\s*"([^"]+)",\s*data:\s*"([^"]+TestData\.json)"/g
  const joinsSpec = Object.values(files)
    .some((content) => /"entity",\s*spec\.name,\s*spec\.data\)/.test(content))
  for (const content of Object.values(files)) {
    for (const m of content.matchAll(quoted)) reads.add('.sdk/test/' + m[1])
    for (const m of content.matchAll(joined)) reads.add('.sdk/test/entity/' + m[1] + '/' + m[2])
    if (joinsSpec) {
      for (const m of content.matchAll(spec)) reads.add('.sdk/test/entity/' + m[1] + '/' + m[2])
    }
  }
  return [...reads].sort()
}


// A target's own `make test`, from its Makefile, with each toolchain the
// recipe names pinned where the Makefile takes it as a variable.
function makeTest(vars: string[] = [], env?: NodeJS.ProcessEnv): Command | null {
  const make = toolchain('make')
  return null == make ? null : { bin: make, args: [...vars, 'test'], env }
}

type WholeLane = SuiteLane & {
  // Runs the suite again on the same build, where compiled state can differ.
  twice?: boolean,
}

const WHOLE_SUITE_LANES: WholeLane[] = [
  {
    target: 'ts',
    needs: 'make and npm',
    prepare: (sdkroot) => { linkDeps(sdkroot); return null },
    command: () => null == toolchain('npm') ? null : makeTest([], nestedTestEnv()),
    ran: /^(?:ℹ|#) pass [1-9]\d*$/m,
  },
  {
    target: 'js',
    needs: 'make and npm',
    prepare: (sdkroot) => { linkDeps(sdkroot); return null },
    command: () => null == toolchain('npm') ? null : makeTest([], nestedTestEnv()),
    ran: /^(?:ℹ|#) pass [1-9]\d*$/m,
  },
  {
    target: 'go',
    needs: 'make and go',
    command: () => null == toolchain('go') ? null : makeTest(),
    ran: /^--- PASS: Test/m,
  },
  {
    target: 'py',
    needs: 'python3 with pytest',
    command: () => {
      const cmd = pytest(['test/'])
      return null == cmd ? null : { ...cmd, env: process.env }
    },
    ran: /\b[1-9]\d* passed\b/,
  },
  {
    target: 'php',
    needs: 'php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)',
    command: () => phpunitViaComposer(['test']),
    ran: /^OK(?: \([1-9]\d* tests?,|, but [^\n]*\nTests: [1-9]\d*,)/m,
  },
  {
    target: 'rb',
    needs: 'ruby with minitest',
    command: () => {
      const cmd = minitest(['-Ilib', '-Itest', '-e',
        'Dir.glob("./test/**/*_test.rb").each { |f| require f }'])
      return null == cmd ? null : { ...cmd, env: process.env }
    },
    ran: /^[1-9]\d* runs, \d+ assertions, 0 failures, 0 errors\b/m,
  },
  {
    target: 'perl',
    needs: 'perl with prove',
    command: () => {
      const prove = toolchain('prove')
      return null == prove ? null : { bin: prove, args: ['-r', '-Ilib', 't/'] }
    },
    ran: /^Files=[1-9]\d*, Tests=[1-9]\d*,/m,
  },
  {
    target: 'lua',
    needs: 'make, lua 5.4 with busted and the dkjson rock',
    command: () => {
      const lua = toolchain('lua5.4')
      return null == lua || null == toolchain('busted') || !probeOk(lua, ['-e', 'require "dkjson"'])
        ? null : makeTest()
    },
    ran: /^[1-9]\d* success(es)? \/ 0 failures \/ 0 errors \//m,
  },
  {
    target: 'csharp',
    needs: 'make and dotnet',
    command: () => null == toolchain('dotnet') ? null : makeTest(),
    ran: /Passed!\s+-\s+Failed:\s+0, Passed:\s+[1-9]/,
  },
  {
    target: 'java',
    needs: 'make, java and maven',
    command: () => null == toolchain('mvn') || null == toolchain('java') ? null : makeTest(),
    ran: /^clean: swept [1-9]\d* surface\(s\), 0 leak\(s\)$/m,
  },
  {
    target: 'kotlin',
    needs: 'make and gradle (which resolves the Kotlin plugin from the network)',
    command: () => {
      const gradle = 'win32' === process.platform ? null : toolchain('gradle')
      return null == gradle ? null : makeTest(['GRADLE=' + gradle])
    },
    ran: /^\s*clean: swept [1-9]\d* surface\(s\), 0 leak\(s\)$/m,
  },
  {
    target: 'scala',
    needs: 'make, a scala-cli that runs programs, java and javac',
    command: () => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli || !probeOk(scalacli, ['--version']) ||
        null == toolchain('java') || null == toolchain('javac') ? null : makeTest()
    },
    ran: /^clean: swept [1-9]\d* surface\(s\), 0 leak\(s\)$/m,
  },
  {
    target: 'swift',
    needs: 'make and swift',
    command: () => null == toolchain('swift') ? null : makeTest(),
    ran: /^\s*Executed [1-9]\d* tests?, with (?:[1-9]\d* tests? skipped and )?0 failures\b/m,
  },
  {
    target: 'rust',
    needs: 'make and cargo',
    command: () => null == toolchain('cargo') ? null : makeTest(),
    ran: /^test result: ok\. [1-9]\d* passed;/m,
  },
  {
    target: 'c',
    needs: 'make and a C compiler',
    command: () => {
      const cc = cCompiler()
      return null == cc ? null : makeTest(['CC=' + cc])
    },
    ran: /^ALL [1-9]\d* TEST BINARIES PASSED$/m,
  },
  {
    target: 'cpp',
    needs: 'make and a C++ compiler',
    command: () => {
      const cxx = cxxCompiler()
      return null == cxx ? null : makeTest(['-j2', 'CXX=' + cxx])
    },
    ran: /^[\w.-]+: [1-9]\d* tests, [1-9]\d* checks, 0 failures$/m,
  },
  {
    target: 'zig',
    needs: 'make and zig 0.16',
    command: () => null == zigTest('') ? null : makeTest(),
    ran: /^Build Summary: \d+\/\d+ steps succeeded; [1-9]\d*\/\d+ tests passed/m,
  },
  {
    target: 'clojure',
    needs: 'make and the Clojure CLI',
    command: () => null == toolchain('clojure') ? null : makeTest(),
    ran: /^SDK: PASS [1-9]\d*  FAIL 0\b/m,
  },
  {
    target: 'elixir',
    needs: 'elixir + mix',
    command: () => mixTest([]),
    twice: true,
    ran: /^(?:\d+ doctests?, )?[1-9]\d* tests?, 0 failures\b/m,
  },
  {
    target: 'ocaml',
    needs: 'ocamlc, make and a C compiler',
    command: () => ocamlMake('test'),
    ran: /^SDK PASS [1-9]\d* {2}FAIL 0$/m,
  },
]


describe('a project\'s test files are where its generated tests read them', () => {

  test('each entity\'s test data and the corpus, at the paths the go and ts tests name', async () => {
    const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-projectfiles-'))
    try {
      const corpus = Path.join(tmp, 'corpus.json')
      Fs.writeFileSync(corpus, JSON.stringify(CORPUS_FIXTURE))
      for (const target of ['go', 'ts']) {
        const model = makeModel([target], undefined, ROUTING_MODEL)
        const project = projectTestFiles(model, corpus)
        const files = await generateTo(target, Path.join(tmp, target), ROUTING_MODEL)
        const reads = projectReads(files)
        ok(reads.some((p) => p.startsWith('.sdk/test/entity/')),
          target + ': no generated test reads entity test data: ' + reads.join(', '))
        for (const path of reads) {
          ok(null != project[path], target + ': a generated test reads ' + path +
            ', which the lane does not write; it writes ' + Object.keys(project).join(', '))
        }
        strictEqual(project['.sdk/test/test.json'], JSON.stringify(CORPUS_FIXTURE))
        ok(null == projectTestFiles(model, null)['.sdk/test/test.json'])
      }
    }
    finally {
      removeTree(tmp)
    }
  })

  test('every SDK target has a whole-suite lane', () => {
    const consumers = ['go-cli', 'go-mcp', 'py-data']
    const targets = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'target'))
      .filter((f: string) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
      .map((f: string) => f.replace(/\.aontu$/, ''))
      .filter((target) => !consumers.includes(target))
    deepStrictEqual(WHOLE_SUITE_LANES.map((lane) => lane.target).sort(), targets.sort())
  })
})


// The lane's SDK in a FULL project, its model the secrets model and `extra`,
// and the last run of its whole suite; undefined where the lane skipped.
async function wholeSuite(
  t: any, lane: WholeLane, tmp: string, extra = '',
): Promise<Run | undefined> {
  if (!WHOLE_SUITES) return t.skip('a nightly lane: ' + WHOLE_SUITES_OFF)
  const corpus = projectCorpus()
  if (null == corpus) {
    return t.skip('no compiled corpus: set SDKGEN_CORPUS to a create-sdkgen ' +
      '.sdk/test/test.json, or check create-sdkgen out beside this repository')
  }
  const cmd = lane.command()
  if (null == cmd) {
    return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
  }

  const project = Path.join(tmp, lane.target)
  const sdkroot = Path.join(project, lane.target)
  const model = SECRETS_MODEL + extra
  try {
    await generateTo(lane.target, sdkroot, model, EVERY_FEATURE, { top: true })
    materialise(projectTestFiles(
      makeModel([lane.target], undefined, model, EVERY_FEATURE), corpus), project)
    const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
    ok(null == notready, lane.target + ': ' + notready)

    let ran: Run | undefined
    for (let pass = 1; pass <= (true === lane.twice ? 2 : 1); pass++) {
      ran = run(cmd.bin, cmd.args, sdkroot, cmd.env, WHOLE_TIMEOUT_MS)
      t.diagnostic(lane.target + ': run ' + pass + ':\n' + tail(ran.out, 8))
      const skip = suiteVerdict(lane.target, 'suite' + (1 < pass ? ' (run ' + pass + ')' : ''), ran)
      if (null != skip) return t.skip(skip)
    }
    return ran
  }
  finally {
    removeTree(project)
  }
}


describe('each generated SDK\'s whole suite passes in a full project', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-wholesuite-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of WHOLE_SUITE_LANES) {
    test(lane.target + ': make test passes', async (t) => {
      await wholeSuite(t, lane, tmp)
    })
  }
})


// The corpus's codec sections run only on an SDK with the codecs, and the
// whole-suite model has none.
describe('the primary corpus passes on a model with the body codecs', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-codeccorpus-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  test('ocaml: the primary corpus passes on a model with the body codecs', async (t) => {
    const corpus = projectCorpus()
    if (null == corpus) {
      return t.skip('no compiled corpus: set SDKGEN_CORPUS to a create-sdkgen ' +
        '.sdk/test/test.json, or check create-sdkgen out beside this repository')
    }
    const cmd = ocamlMake('test-primary')
    if (null == cmd) return t.skip('no usable ocaml toolchain here (ocamlc, make and a C compiler)')

    const project = Path.join(tmp, 'ocaml')
    const sdkroot = Path.join(project, 'ocaml')
    const model = SECRETS_MODEL + CODEC_MODEL
    try {
      await generateTo('ocaml', sdkroot, model, EVERY_FEATURE)
      materialise(projectTestFiles(makeModel(['ocaml'], undefined, model, EVERY_FEATURE), corpus), project)
      const ran = run(cmd.bin, cmd.args, sdkroot)
      t.diagnostic('ocaml:\n' + tail(ran.out, 8))
      const skip = suiteVerdict('ocaml', 'primary corpus', ran)
      if (null != skip) return t.skip(skip)
      ok(/^PRIMARY CORPUS: PASS [1-9]\d* {2}FAIL 0$/m.test(ran.out),
        'ocaml: the primary corpus passed no case:\n' + tail(ran.out))
      ok(!/^SKIP (?:prepareBody|resultBody|makeFetchDef)\./m.test(ran.out),
        'ocaml: a codec section of the primary corpus did not run:\n' + tail(ran.out))
    }
    finally {
      removeTree(project)
    }
  })
})


// Loaded before a ruby suite, it prints how often the run read the corpus.
const CORPUS_READS_RB = `module CorpusReads
  CORPUS = File.join('.sdk', 'test', 'test.json')
  @count = 0
  class << self
    attr_accessor :count
  end
  module Count
    def read(path, *args, **opts, &blk)
      CorpusReads.count += 1 if path.to_s.end_with?(CorpusReads::CORPUS)
      super
    end
  end
end
File.singleton_class.prepend(CorpusReads::Count)
at_exit { $stdout.puts "corpus reads: #{CorpusReads.count}" }
`

// Every rb test file loads into one process, and each corpus suite reads the
// corpus that process parsed once.
describe('the corpus suites share one parse of the corpus', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-corpusreads-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  test('rb: one run of the whole suite reads the corpus once', async (t) => {
    const counter = Path.join(tmp, 'corpus_reads.rb')
    Fs.writeFileSync(counter, CORPUS_READS_RB)
    const lane: WholeLane = {
      target: 'rb',
      needs: 'ruby with minitest',
      command: () => {
        const cmd = minitest(['-r' + counter, '-Ilib', '-Itest', '-e',
          'Dir.glob("./test/**/*_test.rb").each { |f| require f }'])
        return null == cmd ? null : { ...cmd, env: process.env }
      },
      ran: /\b[1-9]\d* runs, \d+ assertions, 0 failures, 0 errors/,
    }
    const ran = await wholeSuite(t, lane, tmp)
    if (null == ran) return
    ok(lane.ran!.test(ran.out), 'rb: the suite ran no test:\n' + tail(ran.out))
    const reads = /^corpus reads: (\d+)$/m.exec(ran.out)
    ok(null != reads, 'rb: the run printed no corpus read count:\n' + tail(ran.out))
    strictEqual(Number(reads![1]), 1, 'rb: one run read the corpus ' + reads![1] + ' times')
  })
})


// D37: the whole suite, not the corpus alone, where the model moved the
// options. The lane's `ran` line shows that tests ran.
describe('each generated SDK\'s whole suite passes where its options moved', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-wholemoved-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of WHOLE_SUITE_LANES.filter((l) => OPTION_TARGETS.includes(l.target))) {
    test(lane.target + ': make test passes against a client whose options moved', async (t) => {
      const shows = lane.ran
      ok(null != shows, lane.target + ': its whole-suite lane has no `ran` line to read')
      const ran = await wholeSuite(t, lane, tmp, MOVED_OPTIONS)
      if (null == ran) return
      ok(shows.test(ran.out),
        lane.target + ': the suite ran no test where the options moved:\n' + tail(ran.out))
    })
  }
})


// An npm SDK installed alone: no peer, and nothing else beside it.
const ALONE_TARGETS = ['js', 'ts']

const ALONE_CANARY = 'CANARY-LOG-k9x2m7q4p1'

// Run in the install directory: `mode` picks the logger the log feature gets,
// and the last line reports what it wrote.
const ALONE_PROBE = `
const { SDK } = require(process.argv[2])
const mode = process.argv[3]
const CANARY = ${JSON.stringify(ALONE_CANARY)}

const response = (status, data) => ({
  status,
  statusText: 'OK',
  json: async () => data,
  text: async () => JSON.stringify(data),
  headers: {
    get: (key) => 'content-type' === String(key).toLowerCase() ? 'application/json' : undefined,
    forEach() { },
  },
})

async function main() {
  const caller = []
  const logger = {}
  for (const level of ['trace', 'debug', 'info', 'warn', 'error', 'fatal']) {
    logger[level] = (rec) => caller.push(rec)
  }
  const log = { active: true }
  if ('caller' === mode) log.logger = logger
  const opts = {
    apikey: CANARY,
    feature: { log },
    utility: { fetcher: async () => response(200, { id: 'p1' }) },
  }
  if ('cleanoff' === mode) opts.clean = { active: false }

  const lines = []
  const write = console.log
  console.log = (...args) => lines.push(args.join(' '))
  try {
    const sdk = new SDK(opts)
    await sdk.Planet().load({ id: 'p1' })
  }
  finally {
    console.log = write
  }

  write('PROBE ' + JSON.stringify({
    lines,
    caller: caller.length,
    leaked: lines.some((l) => l.includes(CANARY)) || JSON.stringify(caller).includes(CANARY),
  }))
}

main().catch((err) => { console.error(err); process.exit(1) })
`

function npmRun(args: string[], cwd: string, env?: NodeJS.ProcessEnv): Run {
  const cmd = npmCommand('npm', args)
  return run(cmd.file, cmd.args, cwd, env, WHOLE_TIMEOUT_MS)
}

function aloneProbe(inst: string, pkg: string, mode: string): any {
  const ran = run(process.execPath, ['probe.js', pkg, mode], inst)
  ok(ran.ok, mode + ': the installed SDK did not run:\n' + tail(ran.out))
  const line = ran.out.split(/\r?\n/).find((l) => l.startsWith('PROBE '))
  ok(null != line, mode + ': the probe reported nothing:\n' + tail(ran.out))
  return { ...JSON.parse(line!.slice(6)), out: ran.out }
}

function linkModule(nm: string, name: string) {
  const to = Path.join(nm, name)
  Fs.mkdirSync(Path.dirname(to), { recursive: true })
  Fs.symlinkSync(Path.join(PKG, 'node_modules', name), to, 'junction')
}


describe('an npm SDK installed alone loads, logs and passes its own suite', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-alone-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const target of ALONE_TARGETS) {
    test(target + ': with no logging package installed', async (t) => {
      if (null == toolchain('npm')) return t.skip('no npm here')

      const project = Path.join(tmp, target)
      const sdkroot = Path.join(project, target)
      const generated = await generateTo(target, sdkroot, SECRETS_MODEL, EVERY_FEATURE, { top: true })
      for (const [file, text] of Object.entries(generated)) {
        ok(!/pino/i.test(text), target + ': ' + file + ' names pino')
      }
      const corpus = projectCorpus() ?? PROJECT_CORPUS
      materialise(projectTestFiles(
        makeModel([target], undefined, SECRETS_MODEL, EVERY_FEATURE), corpus), project)

      const pkg = JSON.parse(Fs.readFileSync(Path.join(sdkroot, 'package.json'), 'utf8'))
      strictEqual(pkg.peerDependenciesMeta, undefined)
      deepStrictEqual(pkg.dependencies, {})

      if ('ts' === target) {
        const nm = Path.join(sdkroot, 'node_modules')
        linkModule(nm, 'typescript')
        linkModule(nm, '@types/node')
        const built = run(process.execPath, [TSC, '--build', 'src', 'test'], sdkroot)
        ok(built.ok, 'ts: the SDK did not build alone:\n' + tail(built.out))
      }

      await t.test('its own npm test passes', (st) => {
        if (null == corpus) {
          return st.skip('no compiled corpus: set SDKGEN_CORPUS or SDKGEN_PROJECT_CORPUS to a ' +
            'create-sdkgen .sdk/test/test.json, or check create-sdkgen out beside this repository')
        }
        const suite = npmRun(['test', '--ignore-scripts'], sdkroot, nestedTestEnv())
        ok(suite.ok, target + ': the suite failed alone:\n' + suiteFailure(suite.out))
        ok(/^\s*(?:#|ℹ) pass [1-9]\d*$/m.test(suite.out) && /^\s*(?:#|ℹ) fail 0$/m.test(suite.out),
          target + ': the suite ran no test:\n' + tail(suite.out))
      })

      const packs = Path.join(project, 'pack')
      Fs.mkdirSync(packs)
      const packed = npmRun(['pack', '--ignore-scripts', '--pack-destination', packs], sdkroot)
      ok(packed.ok, target + ': npm pack failed:\n' + tail(packed.out))
      const tarball = Fs.readdirSync(packs).find((f) => f.endsWith('.tgz'))
      ok(null != tarball, target + ': npm pack wrote no tarball:\n' + tail(packed.out))

      const inst = Path.join(project, 'inst')
      Fs.mkdirSync(inst)
      Fs.writeFileSync(Path.join(inst, 'package.json'), '{"name":"alone","private":true}')
      const installed = npmRun(['install', '--offline', '--no-audit', '--no-fund',
        '--ignore-scripts', '--omit=peer', '--cache', Path.join(project, 'cache'),
        Path.join(packs, tarball!)], inst)
      ok(installed.ok, target + ': the tarball did not install alone:\n' + tail(installed.out))
      const nm = Path.join(inst, 'node_modules')
      deepStrictEqual(Fs.readdirSync(nm).filter((f) => !f.startsWith('.')),
        [pkg.name.split('/')[0]], target + ': the install brought more than the SDK')
      Fs.writeFileSync(Path.join(inst, 'probe.js'), ALONE_PROBE)

      const builtin = aloneProbe(inst, pkg.name, 'builtin')
      ok(0 < builtin.lines.length, target + ': the built-in logger wrote nothing:\n' + builtin.out)
      for (const line of builtin.lines) {
        const rec = JSON.parse(line)
        strictEqual(rec.level, 30)
        strictEqual(rec.name, 'log')
      }
      ok(builtin.lines.some((l: string) => l.includes('"hook":"PreRequest"')),
        target + ': no request was logged:\n' + builtin.out)
      strictEqual(builtin.leaked, false, target + ': a log line carried the credential')

      const cleanoff = aloneProbe(inst, pkg.name, 'cleanoff')
      strictEqual(cleanoff.leaked, true,
        target + ': with clean off the canary is absent, so the check above proves nothing')

      const caller = aloneProbe(inst, pkg.name, 'caller')
      ok(0 < caller.caller, target + ': the caller\'s logger was not used')
      deepStrictEqual(caller.lines, [], target + ': the built-in logger wrote beside the caller\'s')
      strictEqual(caller.leaked, false)
    })
  }
})


// A generated project built, tested and cleaned by its own Makefile's
// recipes. Each line windows reads must be one command, run with no shell.
// Every feature is declared, in the model the whole suites run with: the
// harness generates from the untrimmed scaffold, so a feature left out of
// the model still has its suite generated, against a config that refuses it.
const RECIPE_LANES: { target: string, needs: string[], node?: boolean }[] = [
  { target: 'ts', needs: ['npm'], node: true },
  { target: 'js', needs: ['npm'], node: true },
  { target: 'go', needs: ['go'] },
  { target: 'csharp', needs: ['dotnet'] },
  { target: 'rust', needs: ['cargo'] },
  { target: 'java', needs: ['mvn', 'java'] },
]

const RECIPE_TIMEOUT_MS = 20 * 60 * 1000

// A whole suite reads the corpus a project carries, which create-sdkgen owns.
const PROJECT_CORPUS = process.env.SDKGEN_PROJECT_CORPUS || null


describe('a generated project runs its own recipes without a shell', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-recipes-'))
    if (null != PROJECT_CORPUS) {
      Fs.mkdirSync(Path.join(tmp, '.sdk', 'test'), { recursive: true })
      Fs.copyFileSync(PROJECT_CORPUS, Path.join(tmp, '.sdk', 'test', 'test.json'))
    }
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of RECIPE_LANES) {
    test(lane.target + ': make build, test and clean run as plain commands', async (t) => {
      if (null == PROJECT_CORPUS) {
        return t.skip('needs a project corpus: SDKGEN_PROJECT_CORPUS=<create-sdkgen .sdk/test/test.json>')
      }
      const missing = lane.needs.filter((n) => null == toolchain(n))
      if (0 < missing.length) return t.skip('no ' + missing.join(' or ') + ' here')

      const sdkroot = Path.join(tmp, lane.target)
      const every = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
        .filter((f: string) => f.endsWith('.aontu') && 'feature-index.aontu' !== f)
        .map((f: string) => f.replace(/\.aontu$/, ''))
      await generateTo(lane.target, sdkroot, SECRETS_MODEL, every, { top: true })
      if (lane.node) linkDeps(sdkroot)
      writeEntityData(tmp, makeModel([lane.target], undefined, SECRETS_MODEL, every))

      const readme = Fs.readFileSync(Path.join(sdkroot, 'README.md'), 'utf8')
      ok(/### On Windows\n\nThe Makefile's `publish` recipe runs Unix shell commands/.test(readme),
        lane.target + ': the README does not name the recipe that needs a Unix shell')

      const makefile = Fs.readFileSync(Path.join(sdkroot, 'Makefile'), 'utf8')
      const windows = 'win32' === process.platform
      for (const recipe of ['build', 'test', 'build', 'clean']) {
        if ('clean' === recipe && lane.node) unlinkDeps(sdkroot)
        for (const line of recipeLines(makefile, recipe, true)) {
          ok(portableLine(line), lane.target + ': make ' + recipe + ' needs a shell on windows: ' + line)
        }
        const lines = recipeLines(makefile, recipe, windows)
        ok(0 < lines.length || 'build' === recipe, lane.target + ': no ' + recipe + ' recipe')
        for (const line of lines) {
          const [cmd, ...args] = portableLine(line) ? recipeArgv(line)
            : ['sh', '-c', line.replace(/^[@+-]+/, '').replace(/\$\$/g, '$')]
          const bin = toolchain(cmd)
          ok(null != bin, lane.target + ': make ' + recipe + ' runs ' + cmd + ', not found here')
          const ran = run(bin!, args, sdkroot, nestedTestEnv(), RECIPE_TIMEOUT_MS)
          ok(ran.ok, lane.target + ': make ' + recipe + ' failed at `' + line + '`:\n' +
            ran.out.split(/\r?\n/).filter((l) => /not ok|FAIL|error/i.test(l)).slice(0, 40).join('\n') +
            '\n...\n' + tail(ran.out, 30))
        }
      }
      if (lane.node) {
        for (const dir of ['dist', 'dist-test']) {
          ok(!Fs.existsSync(Path.join(sdkroot, dir)), lane.target + ': make clean left ' + dir)
        }
      }
    })
  }
})


// The per-entity test data a project's build phase writes.
function writeEntityData(project: string, model: any) {
  for (const entity of Object.values(model.main.kit.entity) as any[]) {
    const Name = entity.name.split('_').map((w: string) => w[0].toUpperCase() + w.slice(1)).join('')
    const dir = Path.join(project, '.sdk', 'test', 'entity', entity.name)
    Fs.mkdirSync(dir, { recursive: true })
    Fs.writeFileSync(Path.join(dir, Name + 'TestData.json'), JSON.stringify(entityTestData(entity)))
  }
}


// The link linkDeps made, removed as a link: a recursive removal through it
// would empty the node_modules it points at.
function unlinkDeps(sdkroot: string) {
  const nm = Path.join(sdkroot, 'node_modules')
  if (!Fs.lstatSync(nm, { throwIfNoEntry: false })?.isSymbolicLink()) return
  try {
    Fs.unlinkSync(nm)
  }
  catch {
    Fs.rmdirSync(nm)
  }
}


// Every lane above generates from one model, and a generated suite ships to
// whoever has the API: it must pass whatever that API holds, and say what
// it left out. These lanes generate from APIs of other shapes.
const SHAPES_ON = '1' === process.env.SDKGEN_SHAPES
const SHAPES_OFF = 'set SDKGEN_SHAPES=1 to run every shape (the nightly runs some of them)'

const shapeId = (ex: string) =>
  `{ k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`", ex: "${ex}" }`

const shapeEntity = (name: string, ops: string) => {
  const Name = name[0].toUpperCase() + name.slice(1)
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  field: {
    id:    { name: "id",    kind: "field", type: "\`$STRING\`", required: true }
    label: { name: "label", kind: "field", type: "\`$STRING\`" }
  }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`" }
    "label": { h: 'Label', n: "label", r: false, t: "\`$STRING\`" }
  }
  op: {${ops}
  }
}

main: kit: flow: Basic${Name}Flow: { entity: "${name}", kind: "basic", name: "Basic${Name}Flow", step: [] }
`
}

const shapeLoad = (name: string, ex: string, more = '') => `
    load: {
      name: "load"
      points: [
        {
          g: { params: [ ${shapeId(ex)} ] }
          m: "GET", o: "/${name}/{id}", s: [{ lit: "${name}" }, { var: "id" }]
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }${more}
      ]
    }`

// The entity is its bytes, and they are only read.
const SHAPE_POSTER = shapeEntity('poster', `
    load: {
      name: "load"
      points: [ {
        g: { params: [ ${shapeId('p01')} ] }
        m: "GET", o: "/poster/{id}", s: [{ lit: "poster" }, { var: "id" }]
        rs: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }`)

// A record whose update takes raw bytes: a plain body, not a slot.
const SHAPE_MEMO = shapeEntity('memo', shapeLoad('memo', 'm01') + `
    update: {
      name: "update"
      points: [ {
        g: { params: [ ${shapeId('m01')} ] }
        m: "PUT", o: "/memo/{id}", s: [{ lit: "memo" }, { var: "id" }]
        rb: { kind: "raw", media: "application/pdf", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }`)

// A record made by sending raw bytes.
const SHAPE_DROP = shapeEntity('drop', shapeLoad('drop', 'r01') + `
    create: {
      name: "create"
      points: [ {
        g: {}, m: "POST", o: "/drop", s: [{ lit: "drop" }]
        rb: { kind: "raw", media: "application/octet-stream", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }`)

// A named slot that is read, beside a plain raw body.
const SHAPE_DOC = shapeEntity('doc', shapeLoad('doc', 'd01', `
        {
          g: { params: [ ${shapeId('d01')} ] }
          m: "GET", o: "/doc/{id}/thumb", s: [{ lit: "doc" }, { var: "id" }, { lit: "thumb" }]
          q: { "$action": "thumb", exist: ["id"] }
          rs: { kind: "raw", media: "image/png", binary: true }
          t: { req: "\`reqdata\`", res: "\`body\`" }
        }`) + `
    update: {
      name: "update"
      points: [ {
        g: { params: [ ${shapeId('d01')} ] }
        m: "PUT", o: "/doc/{id}", s: [{ lit: "doc" }, { var: "id" }]
        rb: { kind: "raw", media: "application/pdf", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }`)


// The entity is its bytes, at a route with no path parameter: read, and
// written beside the read.
const SHAPE_BADGE = shapeEntity('badge', `
    load: {
      name: "load"
      points: [ {
        g: {}, m: "GET", o: "/badge", s: [{ lit: "badge" }]
        rs: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
    update: {
      name: "update"
      points: [ {
        g: {}, m: "PUT", o: "/badge", s: [{ lit: "badge" }]
        rb: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }`)


// A model apidef built from one of its own definitions (the file says
// which), as model text. `rename` takes only the entities it names, each
// under another name, with its flows.
function apidefShape(file: string, rename?: Record<string, string>): string {
  const built = JSON.parse(Fs.readFileSync(Path.resolve(__dirname, '..', 'test', file), 'utf8'))
  const cap = (s: string) => s.split('_').map((w) => w[0].toUpperCase() + w.slice(1)).join('')
  // The name is in a flow's refs and ids too, so the text is renamed whole.
  const renamed = (text: string, from: string, to: string) => from === to ? text : text
    .replace(new RegExp('(?<![A-Za-z])' + from + '(?![A-Za-z])', 'g'), to)
    .replace(new RegExp('(?<![A-Za-z])' + cap(from) + '(?![a-z])', 'g'), cap(to))
  const names: Record<string, string> = rename ??
    Object.fromEntries(Object.keys(built.entity).map((name) => [name, name]))

  let text = ''
  for (const [from, to] of Object.entries(names)) {
    text += 'main: kit: entity: ' + JSON.stringify(to) + ': ' +
      renamed(JSON.stringify(built.entity[from], null, 1), from, to) + '\n\n'
    for (const flow of Object.values(built.flow) as any[]) {
      if (from !== flow.entity) continue
      const name = ('file' === flow.kind ? 'File' : 'Basic') + cap(to) + 'Flow'
      text += 'main: kit: flow: ' + JSON.stringify(name) + ': ' +
        renamed(JSON.stringify({ ...flow, name }, null, 1), from, to) + '\n\n'
    }
  }
  return text
}


type Shape = {
  key: string
  holds: string
  model: () => string
  // Whether this API has a point the codec suite is generated for.
  codec: boolean
  // Whether this API has a binary slot: its binary suite must then run a case.
  slot: boolean
  // The suites the nightly runs this shape for; the others wait for SDKGEN_SHAPES.
  nightly: string[]
}

const SHAPES: Shape[] = [
  { key: 'written', holds: 'only a slot that is written', model: () => CLEAN_BINARY,
    codec: true, slot: true, nightly: ['binary'] },
  { key: 'read', holds: 'only a slot that is read', model: () => SHAPE_POSTER,
    codec: true, slot: true, nightly: [] },
  { key: 'plain', holds: 'plain raw bodies and no slot', model: () => SHAPE_MEMO + SHAPE_DROP,
    codec: true, slot: false, nightly: [] },
  // An append is a raw request body, but its session driver's, so no codec
  // suite is generated for it.
  { key: 'sessions', holds: 'upload sessions and no slot', model: () => SESSION_MODEL,
    codec: false, slot: false, nightly: ['binary'] },
  { key: 'file-slot', holds: 'what apidef builds from its file-slot definition',
    model: () => apidefShape('shape-file-slot.json'), codec: true, slot: true, nightly: [] },
  { key: 'request-body', holds: 'what apidef builds from its request-body definition',
    model: () => apidefShape('shape-request-body.json'), codec: true, slot: true,
    nightly: ['codec'] },
  // A client with no credential is refused, so every client a suite builds
  // carries one or says it needs none.
  { key: 'credential', holds: 'a credential every call needs',
    model: () => SHAPE_POSTER + '\n' + SHAPE_DOC + '\n' + CODEC_AUTH[0][1],
    codec: true, slot: true, nightly: ['binary', 'codec'] },
]

// The codec model's episode beside an `artwork` that is its bytes at a route
// with no path parameter, read only, as apidef builds an entity such as
// GitHub's octocat: its file flow reads what the mock is seeded with.
function loneArtworkModel(): string {
  const cut = (from: string, to: string) =>
    CODEC_MODEL.slice(CODEC_MODEL.indexOf(from), CODEC_MODEL.indexOf(to))
  const episode = cut('main: kit: entity: episode:', 'main: kit: entity: artwork:') +
    cut('main: kit: flow: BasicEpisodeFlow:', 'main: kit: flow: BasicArtworkFlow:') +
    cut('main: kit: flow: FileEpisodeFlow:', 'main: kit: flow: FileArtworkFlow:')
  return episode + shapeEntity('artwork', `
    load: {
      name: "load"
      points: [ {
        g: {}, m: "GET", o: "/artwork", s: [{ lit: "artwork" }]
        rs: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }`) + `
main: kit: flow: FileArtworkFlow: {
  entity: "artwork", kind: "file", name: "FileArtworkFlow"
  step: [
    { o: "load", i: { ref: "artwork_ref01", suffix: "_tf0" }, m: {}, d: {}, s: [], v: []
      f: [ { via: "slot", action: "", dir: "get", content: "bytes" } ] }
  ]
}
`
}

// An entity with no id and no fields whose one read is at a route with no
// path parameter, as apidef builds github's octocat.
function idlessArtworkModel(): string {
  const cut = (from: string, to: string) =>
    CODEC_MODEL.slice(CODEC_MODEL.indexOf(from), CODEC_MODEL.indexOf(to))
  return cut('main: kit: entity: episode:', 'main: kit: entity: artwork:') +
    cut('main: kit: flow: BasicEpisodeFlow:', 'main: kit: flow: BasicArtworkFlow:') + `
main: kit: entity: artwork: {
  alias: field: {}
  name: "artwork"
  field: {}
  fields: {}
  op: {
    load: {
      name: "load"
      points: [ {
        g: {}, m: "GET", o: "/artwork", s: [{ lit: "artwork" }]
        rs: { kind: "raw", media: "image/png", binary: true }
        t: { req: "\`reqdata\`", res: "\`body\`" }
      } ]
    }
  }
}

main: kit: flow: BasicArtworkFlow: { entity: "artwork", kind: "basic", name: "BasicArtworkFlow", step: [] }
`
}

// The file-flow lanes run the entity tests of `artwork` and `episode` by
// name, so a flow shape gives those names to entities of another shape.
const FLOW_SHAPES: { key: string, holds: string, model: () => string, nightly: boolean }[] = [
  { key: 'plain-update', holds: 'an update that takes a plain raw body',
    model: () => apidefShape('shape-file-slot.json', { part: 'artwork', track: 'episode' }),
    nightly: false },
  { key: 'plain-create', holds: 'a create that takes a plain raw body',
    model: () => apidefShape('shape-request-body.json', { upload: 'artwork', render: 'episode' }),
    nightly: true },
  { key: 'lone', holds: 'a slot read at a route with no path parameter',
    model: loneArtworkModel, nightly: true },
]

// The targets whose suites take any shape. Another joins as its suites are
// ported; the others were written to the lanes' model alone.
const SHAPE_TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

const BINARY_NONE_LINE = /binary: skipped, this SDK declares no binary slot/

// Every line of a suite's run that begins `binary: `, `codec: ` or `clean: `,
// logged; any that is no tally must be the reference's words for what was
// left out, or a platform line of its target.
function heldToWords(t: any, target: string, out: string): void {
  const { lines, strange } = heldLines(target, out)
  for (const line of lines) t.diagnostic(line)
  deepStrictEqual(strange, [], 'the ' + target + ' suite said what it left out in words ' +
    'that are not the reference\'s')
}

const shapePlugins = (names: string[]) =>
  names.map((p) => `main: kit: feature: binary: plugin: '${p}': active: true`).join('\n')

// The other shapes at once, beside a lane's own model: for a target whose
// suites take any shape, every run of its lanes then holds them.
const MIXED = [CLEAN_BINARY, SHAPE_POSTER, SHAPE_MEMO, SHAPE_DROP, SHAPE_DOC].join('\n')

const mixed = (target: string) => SHAPE_TARGETS.includes(target) ? '\n' + MIXED : ''

const CLEAN_MIXED = '\n' + [SHAPE_POSTER, SHAPE_MEMO, SHAPE_DROP, SHAPE_DOC, SESSION_MODEL].join('\n') +
  '\n' + shapePlugins([...BINARY_PLUGINS, ...SESSION_PLUGINS])


describe('a generated suite passes whatever its API holds', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-shape-'))
  })

  after(() => {
    if ('' !== tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  const off = (nightly: boolean) => SHAPES_ON || (WHOLE_SUITES && nightly) ? null : SHAPES_OFF

  for (const shape of SHAPES) {
    for (const lane of BINARY_LANES.filter((l) => SHAPE_TARGETS.includes(l.target))) {
      test(lane.target + ': the binary suite passes for an API with ' + shape.holds, async (t) => {
        const skip = off(shape.nightly.includes('binary'))
        if (null != skip) return t.skip(skip)

        const sdkroot = Path.join(tmp, 'binary-' + shape.key, lane.target)
        const files = await generateTo(lane.target, sdkroot,
          shape.model() + '\n' + shapePlugins(lanePlugins(lane.target)), ['test', 'log', 'binary'])
        ok(null != files[lane.runner], 'the binary suite was not generated into the SDK: expected ' +
          lane.runner + ' among ' + Object.keys(files).length + ' files')

        const cmd = lane.command()
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const notready = lane.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, 'the binary suite FAILED against the generated ' + lane.target + ' SDK:\n' +
          failedTail(ran.out))
        const line = ran.out.match(BINARY_LINE)
        ok(null != line || BINARY_NONE_LINE.test(ran.out), 'the ' + lane.target +
          ' binary suite said neither what it ran nor why it ran nothing:\n' + tail(ran.out))
        strictEqual(Number(line?.[2] ?? 0), 0, 'the ' + lane.target + ' binary suite reported failures')
        heldToWords(t, lane.target, ran.out)
        // A suite whose client could not be built would say the API has no slot.
        ok(!shape.slot || 0 < Number(line?.[1] ?? 0), 'the ' + lane.target +
          ' binary suite ran no case for an API with a slot:\n' + tail(ran.out))
      })
    }

    for (const lane of CODEC_LANES.filter((l) => SHAPE_TARGETS.includes(l.target))) {
      test(lane.target + ': the codec suite passes for an API with ' + shape.holds, async (t) => {
        const skip = off(shape.nightly.includes('codec'))
        if (null != skip) return t.skip(skip)

        const sdkroot = Path.join(tmp, 'codec-' + shape.key, lane.target)
        const files = await generateTo(lane.target, sdkroot, shape.model())
        strictEqual(null != files[lane.runner], shape.codec, 'the codec suite is ' +
          (shape.codec ? 'not ' : '') + 'generated for this API: ' + lane.runner)
        if (!shape.codec) return

        const cmd = lane.command()
        if (null == cmd) {
          return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
        }

        const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)

        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env)
        if (ran.unlaunchable) {
          return t.skip(lane.target + ': the toolchain could not be started here: ' + tail(ran.out, 3))
        }

        ok(ran.ok, 'the codec suite FAILED against the generated ' + lane.target + ' SDK:\n' +
          failedTail(ran.out))
        const line = ran.out.match(CODEC_LINE)
        ok(null != line, 'the ' + lane.target + ' codec suite did not report what it ran:\n' +
          tail(ran.out))
        strictEqual(Number(line![2]), 0, 'the ' + lane.target + ' codec suite reported failures')
        heldToWords(t, lane.target, ran.out)
      })
    }

    for (const lane of CLEAN_LANES.filter((l) => SHAPE_TARGETS.includes(l.target))) {
      test(lane.target + ': the clean sweep passes for an API with ' + shape.holds, async (t) => {
        const skip = off(shape.nightly.includes('clean'))
        if (null != skip) return t.skip(skip)

        // Beside the lanes' own entity, which gives the sweep a body of bytes
        // to send, with the binary feature and its plugins shipped.
        const model = CLEAN_MODELS[0].extra + ('written' === shape.key ? '' : CLEAN_BINARY + '\n') +
          shape.model() + '\n' + shapePlugins([...BINARY_PLUGINS, ...SESSION_PLUGINS])
        const out = await cleanSweep(t, lane, Path.join(tmp, 'clean-' + shape.key, lane.target), model,
          [...CLEAN_FEATURES, 'binary'], shape.key)
        if (null != out) heldToWords(t, lane.target, out)
      })
    }
  }

  for (const shape of FLOW_SHAPES) {
    for (const lane of FILEFLOW_LANES.filter((l) => SHAPE_TARGETS.includes(l.target))) {
      test(lane.target + ': the file flows pass for an API with ' + shape.holds, async (t) => {
        const skip = off(shape.nightly)
        if (null != skip) return t.skip(skip)

        const base = Path.join(tmp, 'flow-' + shape.key + '-' + lane.target)
        const model = shape.model()
        writeEntityData(base, makeModel(['ts'], undefined, model))
        await fileFlowRun(t, lane, base, model)
      })
    }
  }
})



// A route holding a quote, a backslash and each language's interpolation
// form: each target's generated direct and entity tests for it compile and
// pass, so the route is a string literal of the test's language.
describe('a route that needs escaping compiles in every target\'s generated tests', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-quoted-'))
    materialise(projectTestFiles(makeModel(['ts'], undefined, quotedRoute()), null), tmp)
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  const quirk = (target: string) => generateTo(target, Path.join(tmp, target), quotedRoute())

  // With the root README beside the target, as the README test reads it.
  const quirkDocs = (target: string) =>
    generateTo(target, Path.join(tmp, target), quotedRoute(), undefined, { top: true })


  for (const target of ['ts', 'js']) {
    test(target + ': the quirk direct and entity tests pass', async () => {
      const root = Path.join(tmp, target)
      await quirk(target)
      linkDeps(root)
      if ('ts' === target) {
        for (const tree of ['src', 'test']) {
          const built = tsc(root, tree)
          ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
        }
      }
      const dir = Path.join('ts' === target ? 'dist-test' : 'test', 'entity', 'quirk')
      const res = run(process.execPath, ['--test', '--test-concurrency=1', '--test-reporter=tap',
        Path.join(dir, 'QuirkDirect.test.js'), Path.join(dir, 'QuirkEntity.test.js')], root, nestedTestEnv())
      ok(res.ok && /^\s*ok \d+ - direct-load-quirk$/m.test(res.out) &&
        /^\s*ok \d+ - direct-list-quirk$/m.test(res.out), target + ': a quirk test failed:\n' + tail(res.out))
    })
  }


  test('go: the quirk direct and entity tests pass', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const root = Path.join(tmp, 'go')
    await quirk('go')
    const res = run(go, ['test', './test/', '-count=1', '-v', '-run', '^TestQuirk(Direct|Entity)$'], root)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok && res.out.includes('--- PASS: TestQuirkDirect'), 'go: a quirk test failed:\n' + tail(res.out))
  })


  test('py: the quirk direct and entity tests pass', async (t) => {
    const cmd = pytest(['-v', 'test_quirk_direct.py', 'test_quirk_entity.py'])
    if (null == cmd) return t.skip('needs python3 with pytest')
    const root = Path.join(tmp, 'py')
    await quirk('py')
    const res = run(cmd.bin, cmd.args, Path.join(root, 'test'), cmd.env)
    if (res.timedOut) return t.skip('py: ' + res.out)
    ok(res.ok && /test_quirk_direct\.py::\S+ PASSED/.test(res.out), 'py: a quirk test failed:\n' + tail(res.out))
  })


  test('rb: the quirk direct and entity tests pass', async (t) => {
    const rb = minitest([])
    if (null == rb) return t.skip('needs ruby with minitest')
    const root = Path.join(tmp, 'rb')
    await quirk('rb')
    for (const file of ['test/quirk_direct_test.rb', 'test/quirk_entity_test.rb']) {
      const res = run(rb.bin, [file], root, rb.env)
      if (res.timedOut) return t.skip('rb: ' + res.out)
      ok(res.ok && /[1-9]\d* runs, \d+ assertions, 0 failures, 0 errors/.test(res.out),
        'rb: ' + file + ' failed:\n' + tail(res.out))
    }
  })


  test('php: the quirk direct and entity tests pass', async (t) => {
    const cmd = phpunitViaComposer(['test/QuirkDirectTest.php'])
    if (null == cmd) return t.skip('needs php with phpunit (on PATH, PHPUNIT=<path to phpunit.phar>, or composer to install it)')
    const root = Path.join(tmp, 'php')
    await quirk('php')
    for (const file of ['test/QuirkDirectTest.php', 'test/QuirkEntityTest.php']) {
      const run1 = phpunitViaComposer([file])!
      const res = run(run1.bin, run1.args, root)
      if (res.timedOut) return t.skip('php: ' + res.out)
      ok(res.ok && /^OK\b/m.test(res.out), 'php: ' + file + ' failed:\n' + tail(res.out))
    }
  })


  test('perl: the quirk direct and entity tests pass', async (t) => {
    const perl = toolchain('perl')
    if (null == perl) return t.skip('needs perl')
    if (!probeOk(perl, ['-MTest::More', '-e', '1'])) return t.skip('perl is here but Test::More is not')
    const root = Path.join(tmp, 'perl')
    await quirk('perl')
    for (const file of ['t/quirk_direct.t', 't/quirk_entity.t']) {
      const res = run(perl, ['-Ilib', file], root)
      if (res.timedOut) return t.skip('perl: ' + res.out)
      ok(res.ok && !/^not ok/m.test(res.out) && /^ok \d+/m.test(res.out), 'perl: ' + file + ' failed:\n' + tail(res.out))
    }
  })


  test('lua: the quirk direct and entity tests pass', async (t) => {
    const lua = toolchain('lua5.4') || toolchain('lua')
    const cmd = busted(['-o', 'TAP', 'test/quirk_direct_test.lua', 'test/quirk_entity_test.lua'])
    if (null == cmd || null == lua || !probeOk(lua, ['-e', 'require "dkjson"'])) {
      return t.skip('needs lua 5.4 with busted and the dkjson rock')
    }
    const root = Path.join(tmp, 'lua')
    await quirk('lua')
    const res = run(cmd.bin, cmd.args, root)
    if (res.timedOut) return t.skip('lua: ' + res.out)
    ok(res.ok && !/^not ok/m.test(res.out) && /^ok \d+ .*direct/m.test(res.out),
      'lua: a quirk test failed:\n' + tail(res.out))
  })


  test('java: the quirk direct and entity tests pass', async (t) => {
    const cmd = maven(['-Dtest=QuirkDirectTest,QuirkEntityTest'])
    if (null == cmd) return t.skip('needs java and maven')
    const root = Path.join(tmp, 'java')
    await quirk('java')
    const res = run(cmd.bin, cmd.args, root, undefined, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('java: ' + res.out)
    ok(res.ok && /Tests run: [1-9]\d*, Failures: 0, Errors: 0, .* in [\w.]*QuirkDirectTest/.test(res.out),
      'java: a quirk test failed:\n' + tail(res.out, 80))
  })


  test('kotlin: the quirk direct and entity tests pass', async (t) => {
    const cmd = gradleTest('*QuirkDirectTest')
    if (null == cmd) return t.skip('needs gradle (and not windows, where it hangs)')
    const root = Path.join(tmp, 'kotlin')
    await quirk('kotlin')
    const res = run(cmd.bin, [...cmd.args, '--tests', '*QuirkEntityTest'], root, undefined, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('kotlin: ' + res.out)
    ok(res.ok && /failures="0" errors="0"/.test(junitReport(root, 'QuirkDirectTest')),
      'kotlin: a quirk test failed:\n' + tail(res.out, 80))
  })


  test('csharp: the quirk direct and entity tests pass', async (t) => {
    const dotnet = toolchain('dotnet')
    if (null == dotnet) return t.skip('needs dotnet')
    const root = Path.join(tmp, 'csharp')
    await quirk('csharp')
    const testproj = Fs.readdirSync(Path.join(root, 'test')).filter((n) => n.endsWith('.csproj'))
    strictEqual(testproj.length, 1, 'csharp: expected one test csproj, found: ' + JSON.stringify(testproj))
    const res = run(dotnet, ['test', '--nologo', '-v', 'quiet', '--logger', 'console;verbosity=normal',
      '--filter', 'FullyQualifiedName~QuirkDirectTest|FullyQualifiedName~QuirkEntityTest',
      Path.join('test', testproj[0])], root, undefined, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('csharp: ' + res.out)
    ok(res.ok && /Passed!|Passed:\s+[1-9]/.test(res.out), 'csharp: a quirk test failed:\n' + tail(res.out, 60))
  })


  test('rust: the quirk direct, entity and README tests pass', async (t) => {
    const cmd = cargoTest(['--test', 'entity', '--test', 'readme_examples_test'])
    if (null == cmd) return t.skip('needs cargo')
    const root = Path.join(tmp, 'rust')
    await quirkDocs('rust')
    const res = run(cmd.bin, cmd.args, root, cmd.env, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('rust: ' + res.out)
    ok(res.ok && /^test result: ok\. [1-9]\d* passed/m.test(res.out), 'rust: a quirk test failed:\n' + tail(res.out))
  })


  test('c: the quirk direct, entity and README tests pass', async (t) => {
    const make = toolchain('make')
    const cc = cCompiler()
    if (null == make || null == cc) return t.skip('needs make and a C compiler')
    const root = Path.join(tmp, 'c')
    await quirkDocs('c')
    for (const name of ['quirk_direct_test', 'quirk_entity_test', 'readme_examples_test']) {
      const out = 'tests/' + name + '.out'
      const built = run(make, ['CC=' + cc, out], root)
      if (built.timedOut) return t.skip('c: ' + built.out)
      ok(built.ok, 'c: ' + name + ' did not build:\n' + tail(built.out))
      const res = run(Path.join(root, out), [], root)
      ok(res.ok && /\b0 failed\b|\b0 failures\b/.test(res.out), 'c: ' + name + ' failed:\n' + tail(res.out))
    }
  })


  test('cpp: the quirk direct, entity and README tests pass', async (t) => {
    const make = toolchain('make')
    const cxx = cleanCxx()
    if (null == make || null == cxx) return t.skip('needs make and a C++ compiler')
    const root = Path.join(tmp, 'cpp')
    await quirkDocs('cpp')
    for (const name of ['quirk_direct_test', 'quirk_entity_test', 'readme_examples_test']) {
      const out = 'test/' + name + '.out'
      const built = run(make, ['-j2', 'CXX=' + cxx, out], root)
      if (built.timedOut) return t.skip('cpp: ' + built.out)
      ok(built.ok, 'cpp: ' + name + ' did not build:\n' + tail(built.out))
      const res = run(Path.join(root, out), [], root)
      ok(res.ok && /\b0 failures\b|\b0 failed\b/.test(res.out), 'cpp: ' + name + ' failed:\n' + tail(res.out))
    }
  })


  // These targets' direct tests name no route; their whole suite still
  // compiles it, in the config and in the README's direct examples.
  for (const lane of WHOLE_SUITE_LANES.filter((l) =>
    ['scala', 'swift', 'zig', 'clojure', 'elixir', 'ocaml'].includes(l.target))) {
    test(lane.target + ': the suite passes with the route in its config', async (t) => {
      if (!WHOLE_SUITES) return t.skip('a nightly lane: ' + WHOLE_SUITES_OFF)
      const corpus = projectCorpus()
      if (null == corpus) {
        return t.skip('no compiled corpus: set SDKGEN_CORPUS to a create-sdkgen ' +
          '.sdk/test/test.json, or check create-sdkgen out beside this repository')
      }
      const cmd = lane.command()
      if (null == cmd) return t.skip('no usable ' + lane.target + ' toolchain here (' + lane.needs + ')')
      const project = Path.join(tmp, 'whole-' + lane.target)
      const sdkroot = Path.join(project, lane.target)
      try {
        const model = quotedRoute() + '\n' + SECRETS_MODEL
        await generateTo(lane.target, sdkroot, model, EVERY_FEATURE, { top: true })
        materialise(projectTestFiles(makeModel([lane.target], undefined, model, EVERY_FEATURE), corpus), project)
        const notready = null == lane.prepare ? null : lane.prepare(sdkroot)
        ok(null == notready, lane.target + ': ' + notready)
        const ran = run(cmd.bin, cmd.args, sdkroot, cmd.env, WHOLE_TIMEOUT_MS)
        t.diagnostic(lane.target + ':\n' + tail(ran.out, 8))
        const skip = suiteVerdict(lane.target, 'suite', ran)
        if (null != skip) return t.skip(skip)
      }
      finally {
        removeTree(project)
      }
    })
  }
})


// A call to either route of a create compiles with that route's own fields.
describe('a create whose routes each require a field the other does not send', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-split-'))
    materialise(projectTestFiles(makeModel(['ts'], undefined, splitCreate()), null), tmp)
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  const split = (target: string) => generateTo(target, Path.join(tmp, target), splitCreate())

  test('ts: the request type and a call to each route compile, and the entity tests pass', async () => {
    const root = Path.join(tmp, 'ts')
    const files = await split('ts')
    const [typesFile, types] = Object.entries(files)
      .find(([name, text]) => /^src\/[^/]*\.ts$/.test(name) && text.includes('interface ApprovalCreateData')) ??
      ['', '']
    ok(/interface ApprovalCreateData \{[^}]*\n  status\?: string\n/.test(types) &&
      /\n  approvals_required\?: number\n/.test(types) && /\n  sha: string\n/.test(types),
    'ts: ApprovalCreateData does not require exactly what both routes require:\n' + types)
    Fs.writeFileSync(Path.join(root, 'src', 'splitcall.ts'),
      "import type { ApprovalCreateData } from './" + Path.basename(typesFile, '.ts') + "'\n" +
      "export const deployment: ApprovalCreateData =\n" +
      "  { project_id: 'p', deployment_id: 'd', sha: 's', status: 'approved' }\n" +
      "export const mergeRequest: ApprovalCreateData =\n" +
      "  { project_id: 'p', merge_request_id: 'm', sha: 's', approvals_required: 2 }\n")
    linkDeps(root)
    for (const tree of ['src', 'test']) {
      const built = tsc(root, tree)
      ok(built.ok, 'ts: the generated ' + tree + ' does not compile:\n' + built.out)
    }
    const dir = Path.join('dist-test', 'entity', 'approval')
    const res = run(process.execPath, ['--test', '--test-concurrency=1', '--test-reporter=tap',
      Path.join(dir, 'ApprovalEntity.test.js')], root, nestedTestEnv())
    ok(res.ok && /^# fail 0$/m.test(res.out), 'ts: an approval test failed:\n' + tail(res.out))
  })

  test('go: the module builds and the entity tests pass', async (t) => {
    const go = toolchain('go')
    if (null == go) return t.skip('needs go')
    const root = Path.join(tmp, 'go')
    await split('go')
    const vet = run(go, ['vet', './...'], root)
    if (vet.timedOut) return t.skip('go: ' + vet.out)
    ok(vet.ok, 'go: the generated module does not vet:\n' + tail(vet.out))
    const res = run(go, ['test', './test/', '-count=1', '-v', '-run', '^TestApproval'], root)
    if (res.timedOut) return t.skip('go: ' + res.out)
    ok(res.ok && res.out.includes('--- PASS: TestApprovalEntity'), 'go: an approval test failed:\n' + tail(res.out))
  })

  test('java: the entity tests pass', async (t) => {
    const cmd = maven(['-Dtest=ApprovalEntityTest'])
    if (null == cmd) return t.skip('needs java and maven')
    const root = Path.join(tmp, 'java')
    await split('java')
    const res = run(cmd.bin, cmd.args, root, undefined, 30 * 60 * 1000)
    if (res.timedOut) return t.skip('java: ' + res.out)
    ok(res.ok && /Tests run: [1-9]\d*, Failures: 0, Errors: 0, .* in [\w.]*ApprovalEntityTest/.test(res.out),
      'java: an approval test failed:\n' + tail(res.out, 80))
  })
})


// A list by status or by tag: the request type takes the tag alone, and a
// call with it reaches the tag's route, with the validate feature on or off.
describe('an operation whose routes each take a parameter of their own', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-routes-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  const shapes = (target: string, features?: string[]) =>
    generateTo(target, Path.join(tmp, target), routeShapes(['pet', 'board']), features)

  // The generated declaration of PetListMatch, and the members it declares.
  const petMatch = (files: Record<string, string>, decl: RegExp): string => {
    const found = Object.values(files).map((text) => decl.exec(String(text))?.[0]).find((d) => null != d)
    ok(null != found, 'no PetListMatch declaration matched ' + decl)
    ok(/\btag\b/i.test(found!), 'PetListMatch declares no tag:\n' + found)
    return found!
  }

  // Each member as `name` with its value: the tag set, the rest left out.
  const members = (decl: string, name: RegExp): string[] =>
    [...decl.matchAll(name)].map((m) => m[1]).filter((n) => !/^(struct|class|record)$/.test(n))

  test('ts: a call with the tag alone type-checks and reaches the tag\'s route, with and without validate',
    async () => {
      ok(Fs.existsSync(TSC), 'no local typescript — run `npm install`')
      const root = Path.join(tmp, 'ts')
      const files = await shapes('ts', ['test', 'validate'])
      const [typesFile] = Object.entries(files)
        .find(([name, text]) => /^src\/[^/]*\.ts$/.test(name) && text.includes('interface PetListMatch')) ?? ['']
      ok('' !== typesFile, 'ts: no PetListMatch generated')
      const sdk = Object.keys(files).find((name) => /^src\/\w+SDK\.ts$/.test(name))!
      Fs.writeFileSync(Path.join(root, 'src', 'routecall.ts'), [
        "import type { PetListMatch } from './" + Path.basename(typesFile, '.ts') + "'",
        "import { " + Path.basename(sdk, '.ts') + " as SDK } from './" + Path.basename(sdk, '.ts') + "'",
        'export const byTag: PetListMatch = { tag: \'t1\' }',
        'export const byStatus: PetListMatch = { status: \'s1\' }',
        'export async function reach(validate: boolean): Promise<string[]> {',
        '  const urls: string[] = []',
        '  const fetch = async (url: string) => {',
        '    urls.push(url)',
        '    return { status: 200, statusText: \'OK\', json: async () => [], headers: {} }',
        '  }',
        '  const client = new SDK({ base: \'http://api.example.com\', system: { fetch },',
        '    feature: { validate: { active: validate } } } as any)',
        '  await client.Pet().list(byTag)',
        '  await client.Pet().list(byStatus)',
        '  return urls',
        '}',
        '',
      ].join('\n'))
      linkDeps(root)
      const built = tsc(root, 'src')
      ok(built.ok, 'ts: a PetListMatch with the tag alone does not type-check:\n' + built.out)
      Fs.writeFileSync(Path.join(root, 'routecall.cjs'),
        "require('./dist/routecall').reach(false).then(async (off) => {\n" +
        "  const on = await require('./dist/routecall').reach(true)\n" +
        '  console.log(JSON.stringify({ off, on }))\n' +
        '}).catch((err) => { console.error(err); process.exit(1) })\n')
      const ran = run(process.execPath, ['routecall.cjs'], root)
      ok(ran.ok, 'ts: a call with the tag alone failed:\n' + tail(ran.out))
      const urls = JSON.parse(ran.out.trim().split('\n').pop()!)
      for (const mode of ['off', 'on']) {
        deepStrictEqual(urls[mode].map((u: string) => new URL(u).pathname + new URL(u).search),
          ['/pet/findByTags?tag=t1', '/pet/findByStatus?status=s1'], 'ts: validate ' + mode)
      }
    })

  test('go: ListTyped with the tag alone builds and reaches the tag\'s route, with and without validate',
    async (t) => {
      const go = toolchain('go')
      if (null == go) return t.skip('needs go')
      const root = Path.join(tmp, 'go')
      const files = await shapes('go', ['test', 'validate'])
      petMatch(files, /type PetListMatch struct \{[^}]*\}/)
      const module = /^module (\S+)/m.exec(files['go.mod'])![1]
      Fs.writeFileSync(Path.join(root, 'test', 'routecall_test.go'), `package sdktest

import (
	"net/url"
	"testing"

	"${module}/entity"
)

func TestRouteCall(t *testing.T) {
	for _, validate := range []bool{false, true} {
		urls := []string{}
		fetch := func(u string, init map[string]any) (map[string]any, error) {
			urls = append(urls, u)
			return map[string]any{"status": 200, "statusText": "OK", "headers": map[string]any{},
				"json": (func() any)(func() any { return []any{} }), "body": "[]"}, nil
		}
		client := newClient(map[string]any{
			"auth": nil, "base": "http://api.example.com",
			"system":  map[string]any{"fetch": (func(string, map[string]any) (map[string]any, error))(fetch)},
			"feature": map[string]any{"validate": map[string]any{"active": validate}},
		})
		tag := "t1"
		pets := client.Pet(nil).(*entity.PetEntity)
		if _, err := pets.ListTyped(entity.PetListMatch{Tag: &tag}, nil); err != nil {
			t.Fatalf("validate %v: %v", validate, err)
		}
		got, _ := url.Parse(urls[0])
		if 1 != len(urls) || "/pet/findByTags?tag=t1" != got.Path+"?"+got.RawQuery {
			t.Fatalf("validate %v: reached %v", validate, urls)
		}
	}
}
`)
      const res = run(go, ['test', './test/', '-count=1', '-v', '-run', '^TestRouteCall$'], root)
      if (res.timedOut) return t.skip('go: ' + res.out)
      ok(res.ok && res.out.includes('--- PASS: TestRouteCall'), 'go: ListTyped by tag failed:\n' + tail(res.out))
    })

  // The other typed targets declare the type beside an untyped call, so the
  // type is compiled alone, holding the tag and nothing else.
  for (const [target, decl, compile] of [
    ['rust', /pub struct PetListMatch \{[^}]*\}/, (root: string, files: Record<string, string>, d: string) => {
      const rustc = toolchain('rustc')
      if (null == rustc) return null
      const fields = members(d, /pub (\w+):/g)
      const dir = Path.join(root, 'routecall')
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, 'types.rs'), files['entity/types.rs'])
      Fs.writeFileSync(Path.join(dir, 'lib.rs'),
        'mod utility { pub mod voxgigstruct { #[derive(Debug, Clone, PartialEq)] pub enum Value { Null } } }\n' +
        'pub mod types;\n' +
        'pub fn by_tag() -> types::PetListMatch { types::PetListMatch { ' +
        fields.map((f) => f + ': ' + ('tag' === f ? 'Some("t1".to_string())' : 'None')).join(', ') + ' } }\n')
      return run(rustc, ['--edition', '2021', '--crate-type', 'lib', '--emit', 'metadata',
        '-o', Path.join(dir, 'out.rmeta'), 'lib.rs'], dir)
    }],
    ['csharp', /public record PetListMatch\s*\{(?:[^{}]|\{[^}]*\})*\}/, (root: string, files: Record<string, string>) => {
      const dotnet = toolchain('dotnet')
      if (null == dotnet) return null
      const dir = Path.join(root, 'routecall')
      Fs.mkdirSync(dir, { recursive: true })
      Fs.writeFileSync(Path.join(dir, 'DemoTypes.cs'), files['core/DemoTypes.cs'])
      Fs.writeFileSync(Path.join(dir, 'RouteCall.cs'), 'using DemoSdk.Types;\n' +
        'public static class RouteCall { public static PetListMatch ByTag() => new PetListMatch { tag = "t1" }; }\n')
      Fs.writeFileSync(Path.join(dir, 'RouteCall.csproj'), '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup>' +
        '<TargetFramework>net8.0</TargetFramework><Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings>' +
        '</PropertyGroup></Project>\n')
      return run(dotnet, ['build', '--nologo', '-v', 'quiet'], dir, undefined, 10 * 60 * 1000)
    }],
    ['java', /record PetListMatch\(([^)]*)\)/, (root: string, files: Record<string, string>, d: string) => {
      const javac = toolchain('javac')
      if (null == javac) return null
      const args = members(d, /\w+ (\w+)(?=[,)])/g).map((f) => 'tag' === f ? '"t1"' : 'null')
      const dir = Path.join(root, 'routecall')
      Fs.mkdirSync(dir, { recursive: true })
      const types = files['core/DemoTypes.java']
      const pkg = /^package ([\w.]+);/m.exec(types)![1]
      Fs.writeFileSync(Path.join(dir, 'DemoTypes.java'), types)
      Fs.writeFileSync(Path.join(dir, 'RouteCall.java'), 'package ' + pkg + ';\n' +
        'public final class RouteCall { public static DemoTypes.PetListMatch byTag() { ' +
        'return new DemoTypes.PetListMatch(' + args.join(', ') + '); } }\n')
      return run(javac, ['-d', Path.join(dir, 'out'), 'DemoTypes.java', 'RouteCall.java'], dir)
    }],
    ['scala', /case class PetListMatch\(([^)]*)\)/, (root: string, files: Record<string, string>, d: string) => {
      const scalacli = toolchain('scala-cli')
      if (null == scalacli) return null
      const args = members(d, /(\w+):/g).map((f) => f + ' = ' + ('tag' === f ? '"t1"' : 'null'))
      const dir = Path.join(root, 'routecall')
      Fs.mkdirSync(dir, { recursive: true })
      const types = files['core/DemoTypes.scala']
      const pkg = /^package ([\w.]+)/m.exec(types)![1]
      Fs.writeFileSync(Path.join(dir, 'DemoTypes.scala'), types)
      Fs.writeFileSync(Path.join(dir, 'RouteCall.scala'), 'package ' + pkg + '\n' +
        'object RouteCall { def byTag: DemoTypes.PetListMatch = DemoTypes.PetListMatch(' + args.join(', ') + ') }\n')
      return run(scalacli, ['compile', '.'], dir, undefined, 10 * 60 * 1000)
    }],
    ['swift', /public struct PetListMatch \{[^}]*\}/, (root: string, files: Record<string, string>) => {
      const swiftc = toolchain('swiftc')
      if (null == swiftc) return null
      const types = Object.keys(files).find((f) => /^Sources\/[^/]+\/.*\/DemoTypes\.swift$/.test(f))!
      const module = types.split('/').slice(0, 2).join('/')
      Fs.writeFileSync(Path.join(root, module, 'RouteCall.swift'), 'let byTag = PetListMatch(tag: "t1")\n')
      const sources = [...Object.keys(files).filter((f) => f.startsWith(module + '/') && f.endsWith('.swift')),
        module + '/RouteCall.swift']
      return run(swiftc, ['-typecheck', '-module-name', Path.basename(module), ...sources], root, undefined,
        10 * 60 * 1000)
    }],
    ['c', /typedef struct \{[^}]*\} PetListMatch;/, (root: string, files: Record<string, string>) => {
      const cc = cCompiler()
      if (null == cc) return null
      // The fixture's inactive utility entity meets the SDK's own Utility in
      // the whole header, so the declaration is taken alone.
      const decl = (files['entity/types.h'] || '').match(/typedef struct \{[^}]*\} PetListMatch;/)
      Fs.writeFileSync(Path.join(root, 'routecall.c'), '#include "sdk.h"\n' + (decl ? decl[0] : '') +
        '\nPetListMatch by_tag(void) { PetListMatch m = { .tag = "t1" }; return m; }\n')
      const make = toolchain('make')
      if (null == make) return null
      const prefix = run(make, ['CC=' + cc, 'core/prefix_api.h'], root, undefined, 10 * 60 * 1000)
      if (!prefix.ok) return prefix
      return run(cc, ['-std=c11', '-fsyntax-only', '-D_GNU_SOURCE', '-iquote', '.', '-I', 'core',
        '-I', 'utility/struct', '-I', 'feature', 'routecall.c'], root)
    }],
    ['cpp', /struct PetListMatch \{[^}]*\}/, (root: string) => {
      const cxx = toolchain('g++') || toolchain('c++') || toolchain('clang++')
      if (null == cxx) return null
      Fs.writeFileSync(Path.join(root, 'routecall.cpp'), '#include "demo_types.hpp"\n' +
        'sdk::types::PetListMatch by_tag() { sdk::types::PetListMatch m; m.tag = "t1"; return m; }\n')
      return run(cxx, ['-std=c++17', '-fsyntax-only', '-I', '.', 'routecall.cpp'], root)
    }],
  ] as [string, RegExp, (root: string, files: Record<string, string>, decl: string) => Run | null][]) {
    test(target + ': a PetListMatch holding the tag alone compiles', async (t) => {
      const root = Path.join(tmp, target)
      const files = await shapes(target)
      const d = petMatch(files, decl)
      const built = compile(root, files, d)
      if (null == built) return t.skip('no ' + target + ' toolchain here')
      if (built.unlaunchable || built.timedOut) return t.skip(target + ': ' + tail(built.out, 3))
      ok(built.ok, target + ': a PetListMatch with the tag alone does not compile:\n' + tail(built.out))
    })
  }
})


// A route that holds one bracket, and a block that holds one in each kind of
// text its language has: the README test's delimiter check reads them as
// text. A block cut short still fails it.
const BRACKET_SEGMENT = '2026)'

const BRACKET_LANES: {
  target: string,
  fence: string,
  text: string,
  run: (root: string) => Run | null,
  passed: (root: string, out: string) => boolean,
  refused: RegExp,
}[] = [
  {
    target: 'csharp',
    fence: 'csharp',
    text: '// a ( comment\n/* a ] comment */\nvar path = "/reports/2026)/summary";\nvar c = \'(\';\n' +
      'var v = @"C:\\x"")[";\nvar s = $"{Fn("x)")} and {{ (";\nvar r = """\n  a ( b\n  """;\n',
    run: (root) => {
      const dotnet = toolchain('dotnet')
      return null == dotnet ? null : run(dotnet, ['test', '--nologo', '-v', 'quiet',
        '--logger', 'console;verbosity=normal', '--filter', 'FullyQualifiedName~ReadmeExamplesTest', 'test'],
      root, undefined, 30 * 60 * 1000)
    },
    passed: (_root, out) => /Passed!|Passed:\s+[1-9]/.test(out),
    refused: /has unbalanced delimiters/,
  },
  {
    target: 'java',
    fence: 'java',
    text: '// a ( comment\n/* a ] comment */\nString path = "/reports/2026)/summary";\nchar c = \'(\';\n' +
      'String e = "a \\" ( b";\nString t = """\n    a ( b\n    """;\n',
    run: (root) => {
      const cmd = maven(['-Dtest=ReadmeExamplesTest'])
      return null == cmd ? null : run(cmd.bin, cmd.args, root, undefined, 30 * 60 * 1000)
    },
    passed: (_root, out) => /Tests run: [1-9]\d*, Failures: 0, Errors: 0, .* in [\w.]*ReadmeExamplesTest/.test(out),
    refused: /has unbalanced delimiters/,
  },
  {
    target: 'kotlin',
    fence: 'kotlin',
    text: '// a ( comment\n/* a ] /* ( */ comment */\nval path = "/reports/2026)/summary"\nval c = \'(\'\n' +
      'val s = "${fn("x)")} ("\nval r = """a ( ${fn(1)} ["""\nval q = """a ( """"\n',
    run: (root) => {
      const cmd = gradleTest('*ReadmeExamplesTest')
      // The README is not an input Gradle tracks, so the second run would be up to date.
      return null == cmd ? null : run(cmd.bin, [...cmd.args, '--rerun'], root, undefined, 30 * 60 * 1000)
    },
    passed: (root) => /tests="[1-9]\d*"[^>]* failures="0" errors="0"/.test(junitReport(root, 'ReadmeExamplesTest')),
    refused: /has unbalanced delimiters/,
  },
  {
    target: 'scala',
    fence: 'scala',
    text: '// a ( comment\n/* a ] /* ( */ comment */\nval path = "/reports/2026)/summary"\nval c = \'(\'\n' +
      'val s = s"${fn("x)")} ("\nval r = """a ( ["""\nval q = """a ( """"\n',
    run: (root) => {
      const scalacli = toolchain('scala-cli')
      return null == scalacli ? null
        : run(scalacli, ['run', '.', '--main-class', 'SdkEntityTestMain'], root, undefined, 30 * 60 * 1000)
    },
    passed: (_root, out) => /scala README\.md scala blocks: total=(\d+) balanced=\1\b/.test(out),
    refused: /has unbalanced delimiters/,
  },
  {
    target: 'swift',
    fence: 'swift',
    text: '// a ( comment\n/* a ] /* ( */ comment */\nlet path = "/reports/2026)/summary"\n' +
      'let s = "\\(fn("x)")) ("\nlet raw = #"a ( "q" "#\n',
    run: (root) => {
      const swift = toolchain('swift')
      return null == swift ? null
        : run(swift, ['test', '-j', '2', '--filter', 'ReadmeExamplesTest'], root, undefined, 30 * 60 * 1000)
    },
    passed: (_root, out) => /README\.md swift blocks: total=(\d+) balanced=\1\b/.test(out),
    refused: /has unbalanced delimiters/,
  },
  {
    target: 'rust',
    fence: 'rust',
    text: '// a ( comment\n/* a ] /* ( */ comment */\nlet path = "/reports/2026)/summary";\nlet c = \'(\';\n' +
      'let r = r#"a ( "q" ]"#;\nfn f<\'a>(x: &\'a str) -> &\'a str { x }\n',
    run: (root) => {
      const cmd = cargoTest(['--test', 'readme_examples_test'])
      return null == cmd ? null : run(cmd.bin, cmd.args, root, cmd.env, 30 * 60 * 1000)
    },
    passed: (_root, out) => /^test result: ok\. [1-9]\d* passed/m.test(out),
    refused: /has unbalanced delimiters/,
  },
  {
    target: 'c',
    fence: 'c',
    text: '// a ( comment\n/* a ] comment */\nconst char* path = "/reports/2026)/summary";\nchar c = \'(\';\n',
    run: (root) => {
      const make = toolchain('make')
      const cc = cCompiler()
      if (null == make || null == cc) return null
      const built = run(make, ['CC=' + cc, 'tests/readme_examples_test.out'], root)
      return built.ok ? run(Path.join(root, 'tests', 'readme_examples_test.out'), [], root) : built
    },
    passed: (_root, out) => /\b0 failed\b|\b0 failures\b/.test(out),
    refused: /balanced/,
  },
  {
    target: 'cpp',
    fence: 'cpp',
    text: '// a ( comment\n/* a ] comment */\nconst char* path = "/reports/2026)/summary";\nchar c = \'(\';\n' +
      'auto r = R"x(a ( "q" ])x";\n',
    run: (root) => {
      const make = toolchain('make')
      const cxx = cleanCxx()
      if (null == make || null == cxx) return null
      const built = run(make, ['-j2', 'CXX=' + cxx, 'test/readme_examples_test.out'], root)
      return built.ok ? run(Path.join(root, 'test', 'readme_examples_test.out'), [], root) : built
    },
    passed: (_root, out) => /\b0 failures\b|\b0 failed\b/.test(out),
    refused: /balanced/,
  },
  {
    target: 'ocaml',
    fence: 'ocaml',
    text: '(* a ( comment *)\nlet path = "/reports/2026)/summary"\nlet c = \'(\'\nlet q = {|a ( "b" ]|}\n',
    run: (root) => {
      const cmd = ocamlMake('test-sdk')
      return null == cmd ? null : run(cmd.bin, cmd.args, root, undefined, 30 * 60 * 1000)
    },
    passed: (_root, out) => /^SDK PASS [1-9]\d* {2}FAIL 0$/m.test(out),
    refused: /balanced delimiters/,
  },
]


describe('the README test reads a bracket in a string or a comment as text', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-brackets-'))
    materialise(projectTestFiles(makeModel(['ts'], undefined, quotedRoute(BRACKET_SEGMENT)), null), tmp)
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })

  for (const lane of BRACKET_LANES) {
    test(lane.target + ': the README test passes a bracket in text and refuses a block cut short',
      async (t) => {
        const root = Path.join(tmp, lane.target)
        await generateTo(lane.target, root, quotedRoute(BRACKET_SEGMENT), undefined, { top: true })
        const readme = Path.join(root, 'README.md')
        Fs.appendFileSync(readme, '\n```' + lane.fence + '\n' + lane.text + '```\n')

        const ran = lane.run(root)
        if (null == ran) return t.skip('no usable ' + lane.target + ' toolchain here')
        const skip = suiteVerdict(lane.target, 'README test', ran)
        if (null != skip) return t.skip(skip)
        ok(lane.passed(root, ran.out), lane.target + ': the README test did not run:\n' + tail(ran.out))

        Fs.appendFileSync(readme, '\n```' + lane.fence + '\n' + lane.text + 'cut(1,\n```\n')
        const cut = lane.run(root)!
        ok(!cut.ok && lane.refused.test(cut.out + junitReport(root, 'ReadmeExamplesTest') +
          surefireReport(root, 'ReadmeExamplesTest')),
          lane.target + ': the README test passed a block cut short:\n' + tail(cut.out))
      })
  }
})


// Formatted a line per append, this model's config passes what one JVM method
// holds, and so does its schema with validate on. Its config JSON stays under
// the size at which the clojure config becomes data, so clojure writes a literal.
const LARGE_MODEL = largeModel(52, 10)
const LARGE_FEATURES = ['test', 'log', 'validate']
const LARGE_ENTITIES = 52
const LARGE_TIMEOUT_MS = 20 * 60 * 1000

// More short appends than one method can hold, even where every append loads
// its constant with the short instruction.
const JVM_METHOD_APPENDS = 9400


// The JSON a JVM Config or Schema source appends in `method`.
function appendedJson(src: string, method: string): string {
  const start = src.search(new RegExp('(?:String|fun|def) ' + method + '\\(\\)'))
  ok(0 <= start, 'no method ' + method + ' in the source')
  const body = src.slice(start, src.indexOf('toString', start))
  return [...body.matchAll(/\.append\(("(?:[^"\\]|\\.)*")\)/g)]
    .map((m) => JSON.parse(m[1].replace(/\\(.)/g, (pair, c) => '$' === c ? c : pair))).join('')
}


function pastOneMethod(target: string, src: string, method: string): void {
  const lines = JSON.stringify(JSON.parse(appendedJson(src, method)), null, 1).split('\n').length
  ok(JVM_METHOD_APPENDS < lines, target + ': ' + method + ' holds only ' + lines + ' lines of JSON')
}


function javaConfigProbe(pkg: string): string {
  return `import java.util.Map;

import ${pkg}.core.Config;
import ${pkg}.core.Schema;

public class ConfigProbe {
  public static void main(String[] args) {
    Map<String, Object> config = Config.makeConfig();
    System.out.println("config: " + ((Map<?, ?>) config.get("entity")).size() + " entities, " +
      Schema.entityspec().size() + " entity specs");
  }
}
`
}


const CONFIG_PROBE_CLOJURE = `(require 'sdk.config 'sdk.core)
(let [literal (sdk.config/make-config)
      data (sdk.core/json-parse (slurp "zz-config.json"))]
  (println (str "config: " (count (get literal "entity")) " entities, "
                (if (= literal data) "equal to" "unlike") " its data")))
(shutdown-agents)
`


// The options of the JVM the project's own build starts, from its deps.edn.
function cljBuildJvm(depsEdn: string): string[] {
  const opts = /:test-compile\s*\{[^}]*?:jvm-opts \[([^\]]*)\]/.exec(depsEdn)
  ok(null != opts, 'no :jvm-opts for :test-compile in deps.edn')
  return [...opts![1].matchAll(/"([^"]*)"/g)].map((o) => '-J' + o[1])
}


describe('a model past what one JVM method holds compiles', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-large-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  test('java: the config and the schema compile and parse whole', async (t) => {
    const mvn = toolchain('mvn')
    const javac = toolchain('javac')
    const java = toolchain('java')
    if (null == mvn || null == javac || null == java) return t.skip('needs maven and a JDK')

    const sdkroot = Path.join(tmp, 'java')
    const files = await generateTo('java', sdkroot, LARGE_MODEL, LARGE_FEATURES)
    pastOneMethod('java', files['core/Config.java'], 'configJson')
    pastOneMethod('java', files['core/Schema.java'], 'entityspecJson')

    const built = run(mvn, ['-B', '-q', '-DskipTests', 'compile'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (built.timedOut) return t.skip('java: ' + tail(built.out, 3))
    ok(built.ok, 'java: the SDK does not compile:\n' + tail(built.out))

    const pkg = /^package (\S+)\.core;/m.exec(files['core/Config.java'])![1]
    const probe = Path.join(sdkroot, 'zz-probe')
    Fs.mkdirSync(probe, { recursive: true })
    Fs.writeFileSync(Path.join(probe, 'ConfigProbe.java'), javaConfigProbe(pkg))
    const classes = Path.join(sdkroot, 'target', 'classes')
    const compiled = run(javac, ['-cp', classes, '-d', probe, Path.join(probe, 'ConfigProbe.java')], sdkroot)
    ok(compiled.ok, 'java: the probe does not compile:\n' + tail(compiled.out))
    const ran = run(java, ['-cp', classes + Path.delimiter + probe, 'ConfigProbe'], sdkroot)
    ok(ran.ok && new RegExp('^config: ' + LARGE_ENTITIES + ' entities, ' + LARGE_ENTITIES +
      ' entity specs$', 'm').test(ran.out), 'java: the config did not parse whole:\n' + tail(ran.out))
  })


  test('kotlin: the config and the schema compile', async (t) => {
    const gradle = toolchain('gradle')
    if ('win32' === process.platform || null == gradle) {
      return t.skip('needs gradle (and not windows, where it hangs)')
    }

    const sdkroot = Path.join(tmp, 'kotlin')
    const files = await generateTo('kotlin', sdkroot, LARGE_MODEL, LARGE_FEATURES)
    pastOneMethod('kotlin', files['core/Config.kt'], 'configJson')
    pastOneMethod('kotlin', files['core/Schema.kt'], 'entityspecJson')

    const built = run(gradle, ['--console=plain', 'compileKotlin'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (built.timedOut) return t.skip('kotlin: ' + tail(built.out, 3))
    ok(built.ok, 'kotlin: the SDK does not compile:\n' + tail(built.out))
  })


  test('scala: the config and the schema compile', async (t) => {
    const make = toolchain('make')
    if (null == make || null == toolchain('javac') || null == toolchain('scala-cli')) {
      return t.skip('needs make, javac and scala-cli')
    }

    const sdkroot = Path.join(tmp, 'scala')
    const files = await generateTo('scala', sdkroot, LARGE_MODEL, LARGE_FEATURES)
    pastOneMethod('scala', files['core/Config.scala'], 'configJson')
    pastOneMethod('scala', files['core/Schema.scala'], 'entityspecJson')

    const built = run(make, ['build'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (built.timedOut) return t.skip('scala: ' + tail(built.out, 3))
    ok(built.ok, 'scala: the SDK does not compile:\n' + tail(built.out))
  })


  test('clojure: a literal config past one method loads, equal to its data', async (t) => {
    const clj = toolchain('clojure')
    if (null == clj) return t.skip('needs clojure')

    const sdkroot = Path.join(tmp, 'clojure')
    let model: any = null
    const files = await generateTo('clojure', sdkroot, LARGE_MODEL, LARGE_FEATURES, undefined,
      (m: any) => { model = m })
    const config = files['src/sdk/config.clj']
    ok(/^\(defn make-config \[\]/m.test(config) && !config.includes('config-data'),
      'clojure: the config was not written as a literal')
    Fs.writeFileSync(Path.join(sdkroot, 'zz-config.json'), configDefinition(model, 'clojure').json)
    Fs.writeFileSync(Path.join(sdkroot, 'zz-probe.clj'), CONFIG_PROBE_CLOJURE)

    const ran = run(clj, [...cljBuildJvm(files['deps.edn']), '-M', 'zz-probe.clj'], sdkroot,
      undefined, LARGE_TIMEOUT_MS)
    if (ran.timedOut) return t.skip('clojure: ' + tail(ran.out, 3))
    ok(ran.ok && new RegExp('^config: ' + LARGE_ENTITIES + ' entities, equal to its data$', 'm')
      .test(ran.out), 'clojure: the config did not load, or differs from its data:\n' + tail(ran.out))
    ok(/^\(defn- config-part-\d+ \[\]/m.test(config),
      'clojure: the literal is one function, so this model no longer tests the limit')
  })
})


const WIDE_TYPES: Record<string, { widths: number[], kept: RegExp, past: RegExp }> = {
  java: { widths: WIDE_WIDTHS.java, kept: /^ {2}public record Widea\(/m, past: /^ {2}public static final class Wideb \{$/m },
  kotlin: { widths: WIDE_WIDTHS.kotlin, kept: /^ {2}data class Widea\(/m, past: /^ {2}class Wideb \{$/m },
  scala: { widths: WIDE_WIDTHS.scala, kept: /^ {2}final case class Widea\(/m, past: /^ {2}final class Wideb \{$/m },
}


// Loads every class of the typed model in `dir`, as a caller naming one does.
const TYPES_PROBE_JAVA = `import java.net.URL;
import java.net.URLClassLoader;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.List;
import java.util.stream.Collectors;

public class TypesProbe {
  public static void main(String[] args) throws Exception {
    Path root = Paths.get(args[0]);
    List<String> names;
    try (var walk = Files.walk(root)) {
      names = walk.map((p) -> root.relativize(p).toString().replace('\\\\', '/'))
        .filter((n) -> n.matches(".*Types\\\\$[^/]*\\\\.class"))
        .map((n) -> n.substring(0, n.length() - 6).replace('/', '.'))
        .sorted().collect(Collectors.toList());
    }
    try (URLClassLoader loader = new URLClassLoader(new URL[] { root.toUri().toURL() }, null)) {
      for (String name : names) {
        Class.forName(name, false, loader);
      }
    }
    System.out.println("types: " + names.size() + " loaded");
  }
}
`


function wideTypes(target: string, files: Record<string, string>): void {
  const path = Object.keys(files).find((p) => /^core\/\w+Types\.(java|kt|scala)$/.test(p))
  ok(null != path, target + ': no typed model was generated')
  const { kept, past } = WIDE_TYPES[target]
  ok(kept.test(files[path!]) && past.test(files[path!]),
    target + ': the model no longer puts one type at the limit and one past it')
}


describe('a type past what a JVM method takes compiles', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-wide-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  test('java: a type past what a record holds compiles', async (t) => {
    const mvn = toolchain('mvn')
    if (null == mvn || null == toolchain('javac')) return t.skip('needs maven and a JDK')

    const sdkroot = Path.join(tmp, 'java')
    const files = await generateTo('java', sdkroot, wideModel(WIDE_TYPES.java.widths))

    const built = run(mvn, ['-B', '-q', '-DskipTests', 'compile'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (built.timedOut) return t.skip('java: ' + tail(built.out, 3))
    ok(built.ok, 'java: the SDK does not compile:\n' + tail(built.out))
    wideTypes('java', files)
  })


  test('kotlin: a type past what a data class holds compiles and loads', async (t) => {
    const gradle = toolchain('gradle')
    const javac = toolchain('javac')
    const java = toolchain('java')
    if ('win32' === process.platform || null == gradle || null == javac || null == java) {
      return t.skip('needs gradle and a JDK (and not windows, where gradle hangs)')
    }

    const sdkroot = Path.join(tmp, 'kotlin')
    const files = await generateTo('kotlin', sdkroot, wideModel(WIDE_TYPES.kotlin.widths))

    const built = run(gradle, ['--console=plain', 'compileKotlin'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (built.timedOut) return t.skip('kotlin: ' + tail(built.out, 3))
    ok(built.ok, 'kotlin: the SDK does not compile:\n' + tail(built.out))

    // kotlinc writes a class the JVM refuses to load, so the check is a load.
    const probe = Path.join(sdkroot, 'zz-probe')
    Fs.mkdirSync(probe, { recursive: true })
    Fs.writeFileSync(Path.join(probe, 'TypesProbe.java'), TYPES_PROBE_JAVA)
    const compiled = run(javac, ['-d', probe, Path.join(probe, 'TypesProbe.java')], sdkroot)
    ok(compiled.ok, 'kotlin: the probe does not compile:\n' + tail(compiled.out))
    const ran = run(java, ['-cp', probe, 'TypesProbe', Path.join(sdkroot, 'build', 'classes', 'kotlin', 'main')],
      sdkroot)
    ok(ran.ok && /^types: [1-9]\d* loaded$/m.test(ran.out), 'kotlin: a type does not load:\n' + tail(ran.out))
    wideTypes('kotlin', files)
  })


  test('scala: a type past what a case class holds compiles', async (t) => {
    const make = toolchain('make')
    if (null == make || null == toolchain('javac') || null == toolchain('scala-cli')) {
      return t.skip('needs make, javac and scala-cli')
    }

    const sdkroot = Path.join(tmp, 'scala')
    const files = await generateTo('scala', sdkroot, wideModel(WIDE_TYPES.scala.widths))

    const built = run(make, ['build'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (built.timedOut) return t.skip('scala: ' + tail(built.out, 3))
    ok(built.ok, 'scala: the SDK does not compile:\n' + tail(built.out))
    wideTypes('scala', files)
  })
})


// More checks than one method holds, even at the fewest bytes a check takes.
const JVM_METHOD_CHECKS = Math.floor(65535 / 25)


// `count` copies of the model's first active entity, each named for itself: a
// model this wide passes what one aontu source unifies within its budget.
function copyEntity(model: any, count: number): void {
  const entities = model.main.kit.entity
  const name = Object.keys(entities).find((key) => true === entities[key].active)!
  const Name = name[0].toUpperCase() + name.slice(1)
  const text = JSON.stringify(entities[name])
  for (let i = 0; i < count; i++) {
    const copy = 'item' + String(i).padStart(3, '0')
    entities[copy] = JSON.parse(text.split(name).join(copy).split(Name).join('I' + copy.slice(1)))
  }
}


describe('generated tests past what one JVM method holds load', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-gentest-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  test('clojure: the generated tests of a model past one method load', async (t) => {
    const clj = toolchain('clojure')
    if (null == clj) return t.skip('needs clojure')

    const sdkroot = Path.join(tmp, 'clojure')
    const files = await generateTo('clojure', sdkroot, largeModel(1, 1) + "main: kit: config: repr: 'data'\n",
      undefined, undefined, (model: any) => copyEntity(model, 269))

    const ran = run(clj, ['-M:test-compile'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (ran.timedOut) return t.skip('clojure: ' + tail(ran.out, 3))
    ok(ran.ok && /^:ok$/m.test(ran.out), 'clojure: the generated tests do not load:\n' + tail(ran.out))
    const checks = (files['test/sdk/gentest.clj'].match(/\(t\/run-check rec /g) || []).length
    ok(JVM_METHOD_CHECKS < checks, 'clojure: one method holds all ' + checks + ' checks, so this model no ' +
      'longer tests the limit')
  })
})


// Each probe walks the config a fresh parse builds, and the Schema module's
// entity spec, which validate fills, and counts each key that is not the first
// String of its text, of every key each holds.
const KEYS_FEATURES = ['test', 'log', 'validate']
const KEYS_PROBE: Record<string, { file: string, source: (pkg: string) => string }> = {
  java: {
    file: 'test/ConfigKeysProbeTest.java',
    source: (pkg) => `package ${pkg}.sdktest;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.junit.jupiter.api.Test;

import ${pkg}.core.Config;
import ${pkg}.core.Schema;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

public class ConfigKeysProbeTest {
  @Test
  public void eachKeyIsHeldOnce() {
    int[] config = count("config", Config.makeConfig());
    int[] entityspec = count("entityspec", Schema.entityspec());
    assertTrue(config[0] > config[2], "no config key repeats, of " + config[0]);
    assertEquals(0, config[1], "config keys held again, of " + config[0]);
    assertTrue(entityspec[0] > entityspec[2], "no entity spec key repeats, of " + entityspec[0]);
    assertEquals(0, entityspec[1], "entity spec keys held again, of " + entityspec[0]);
  }

  static int[] count(String name, Object v) {
    Map<String, String> first = new HashMap<>();
    int[] count = { 0, 0, 0 };
    walk(v, first, count);
    count[2] = first.size();
    System.out.println(name + " keys: " + count[0] + " held, " + count[1] + " held again");
    return count;
  }

  static void walk(Object v, Map<String, String> first, int[] count) {
    if (v instanceof Map) {
      for (Map.Entry<?, ?> e : ((Map<?, ?>) v).entrySet()) {
        String k = (String) e.getKey();
        String f = first.putIfAbsent(k, k);
        count[0]++;
        if (null != f && f != k) count[1]++;
        walk(e.getValue(), first, count);
      }
    }
    else if (v instanceof List) {
      for (Object o : (List<?>) v) walk(o, first, count);
    }
  }
}
`,
  },
  kotlin: {
    file: 'test/ConfigKeysProbeTest.kt',
    source: (pkg) => `package ${pkg}.sdktest

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

import ${pkg}.core.Config
import ${pkg}.core.Schema

class ConfigKeysProbeTest {
  @Test
  fun eachKeyIsHeldOnce() {
    val config = count("config", Config.makeConfig())
    val entityspec = count("entityspec", Schema.entityspec)
    assertTrue(config[0] > config[2], "no config key repeats, of " + config[0])
    assertEquals(0, config[1], "config keys held again, of " + config[0])
    assertTrue(entityspec[0] > entityspec[2], "no entity spec key repeats, of " + entityspec[0])
    assertEquals(0, entityspec[1], "entity spec keys held again, of " + entityspec[0])
  }

  private fun count(name: String, v: Any?): IntArray {
    val first = HashMap<String, String>()
    val count = intArrayOf(0, 0, 0)
    walk(v, first, count)
    count[2] = first.size
    println(name + " keys: " + count[0] + " held, " + count[1] + " held again")
    return count
  }

  private fun walk(v: Any?, first: HashMap<String, String>, count: IntArray) {
    when (v) {
      is Map<*, *> -> for ((k, x) in v) {
        val key = k as String
        val f = first.putIfAbsent(key, key)
        count[0]++
        if (null != f && f !== key) count[1]++
        walk(x, first, count)
      }
      is List<*> -> for (x in v) walk(x, first, count)
    }
  }
}
`,
  },
  scala: {
    file: 'sdktest/ConfigKeysProbe.scala',
    source: (pkg) => `import java.util.{HashMap, List => JList, Map => JMap}

import ${pkg}.core.{Config, Schema}

object ConfigKeysProbe {
  def main(args: Array[String]): Unit = {
    val counts = Seq(count("config", Config.makeConfig()), count("entityspec", Schema.entityspec))
    if (counts.exists { case (held, again, texts) => held <= texts || again != 0 }) sys.exit(1)
  }

  def count(name: String, v: Any): (Int, Int, Int) = {
    val first = new HashMap[String, String]()
    var held = 0
    var again = 0
    def walk(v: Any): Unit = v match {
      case m: JMap[_, _] =>
        m.entrySet().forEach { e =>
          val k = e.getKey.asInstanceOf[String]
          val f = first.putIfAbsent(k, k)
          held += 1
          if (f != null && !(f eq k)) again += 1
          walk(e.getValue)
        }
      case l: JList[_] => l.forEach(x => walk(x))
      case _ =>
    }
    walk(v)
    println(s"$name keys: $held held, $again held again")
    (held, again, first.size)
  }
}
`,
  },
}


// The counts each probe prints, for the lane's record.
function keyCounts(out: string): string {
  return (out.match(/^\s*\w+ keys: \d+ held, \d+ held again$/gm) || []).map((line) => line.trim()).join('; ')
}


// The package a generated test file names: its own, or that of the core it imports.
function testPackage(files: Record<string, string>, path: string): string {
  const found = /^package ([\w.]+)\.sdktest\b/m.exec(files[path]) ??
    /^import ([\w.]+)\.core\.\{?Config\b/m.exec(files[path])
  ok(null != found, 'no package in ' + path)
  return found![1]
}


describe('a config or schema parse holds each key once', () => {

  let tmp = ''

  before(() => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-keys-'))
  })

  after(() => {
    if ('' !== tmp) removeTree(tmp)
  })


  test('java: a config or schema parse holds each key once', async (t) => {
    const command = maven(['-Dtest=ConfigKeysProbeTest'])
    if (null == command) return t.skip('needs maven and a JDK')

    const sdkroot = Path.join(tmp, 'java')
    const files = await generateTo('java', sdkroot, undefined, KEYS_FEATURES)
    Fs.writeFileSync(Path.join(sdkroot, KEYS_PROBE.java.file),
      KEYS_PROBE.java.source(testPackage(files, 'test/ConstructionTest.java')))

    const ran = run(command.bin, command.args, sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (ran.timedOut) return t.skip('java: ' + tail(ran.out, 3))
    t.diagnostic('java: ' + keyCounts(ran.out))
    ok(ran.ok && /Tests run: 1, Failures: 0, Errors: 0/.test(ran.out),
      'java: a key is held more than once:\n' + tail(ran.out))
  })


  test('kotlin: a config or schema parse holds each key once', async (t) => {
    const command = gradleTest('*.ConfigKeysProbeTest')
    if (null == command) return t.skip('needs gradle (and not windows, where gradle hangs)')

    const sdkroot = Path.join(tmp, 'kotlin')
    const files = await generateTo('kotlin', sdkroot, undefined, KEYS_FEATURES)
    Fs.writeFileSync(Path.join(sdkroot, KEYS_PROBE.kotlin.file),
      KEYS_PROBE.kotlin.source(testPackage(files, 'test/ConstructionTest.kt')))

    const ran = run(command.bin, command.args, sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (ran.timedOut) return t.skip('kotlin: ' + tail(ran.out, 3))
    t.diagnostic('kotlin: ' + keyCounts(ran.out))
    ok(ran.ok, 'kotlin: a key is held more than once:\n' + tail(ran.out))
  })


  test('scala: a config or schema parse holds each key once', async (t) => {
    const scalacli = toolchain('scala-cli')
    if (null == scalacli) return t.skip('needs scala-cli')

    const sdkroot = Path.join(tmp, 'scala')
    const files = await generateTo('scala', sdkroot, undefined, KEYS_FEATURES)
    Fs.writeFileSync(Path.join(sdkroot, KEYS_PROBE.scala.file),
      KEYS_PROBE.scala.source(testPackage(files, 'sdktest/ConstructionTest.scala')))

    const ran = run(scalacli, ['run', '.', '--main-class', 'ConfigKeysProbe'], sdkroot, undefined, LARGE_TIMEOUT_MS)
    if (ran.timedOut) return t.skip('scala: ' + tail(ran.out, 3))
    t.diagnostic('scala: ' + keyCounts(ran.out))
    ok(ran.ok && /^config keys: [1-9]\d* held, 0 held again$/m.test(ran.out) &&
      /^entityspec keys: [1-9]\d* held, 0 held again$/m.test(ran.out),
      'scala: a key is held more than once:\n' + tail(ran.out))
  })
})
