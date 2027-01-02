
import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { SCAFFOLD, bundledTargets } from './generateharness'
import { isJunk } from '../dist/helpers/junk.js'


// These languages give a program one pool of threads, about as many as the
// machine has cores, and everything in it shares them. Callers can hold every
// one while they wait for an SDK, so work that a call waits for starts there
// late or never. An SDK runs it on threads of its own, which `own` names in an
// argument that follows the work.
type Row = { targets: string[], shared: RegExp, own?: RegExp, finds: string[], passes?: string[] }

const ROWS: Row[] = [
  {
    targets: ['java', 'kotlin', 'scala'],
    shared: new RegExp('\\b(?:supplyAsync|runAsync|sendAsync|commonPool|parallelStream|' +
      '(?:then|when|handle|exceptionally)\\w*Async)\\b|\\.par(?:allel\\(\\)|\\b(?!\\())|' +
      '\\bExecutionContext\\.|\\bGlobalScope\\b|\\bDispatchers\\.'),
    own: /\bThreads(?:::|\.)start\b/,
    finds: ['CompletableFuture.supplyAsync(() -> inner.fetch(ctx, (url), def));', 'client.sendAsync(req, handler)',
      'ForkJoinPool.commonPool()', 'calls.parallelStream()', 'calls.stream().parallel()', 'done.thenApplyAsync(next)',
      'calls.par.map(send)', 'Future(send())(ExecutionContext.global)', 'GlobalScope.launch { send() }',
      'withContext(Dispatchers.IO) { send() }', 'CompletableFuture.supplyAsync(() -> Threads.offPool(send));',
      'CompletableFuture.supplyAsync(() -> put(at, Threads.start(work)), pool)'],
    passes: ['CompletableFuture.supplyAsync(() -> { return put(at, body); }, Threads::start);',
      'CompletableFuture.supplyAsync(sup, (work: Runnable) => Threads.start(work))'],
  },
  // A thread of the agents' pool keeps a program that has ended alive for a minute.
  {
    targets: ['clojure'],
    shared: new RegExp('\\bCompletableFuture/(?:supply|run)Async\\b|\\.sendAsync\\b|\\bForkJoinPool/commonPool\\b|' +
      '\\.parallelStream\\b|\\((?:future|future-call|send-off|pmap|pcalls)\\s'),
    finds: ['(java.util.concurrent.CompletableFuture/supplyAsync work)', '(.sendAsync client req handler)',
      '(java.util.concurrent.ForkJoinPool/commonPool)', '(.parallelStream calls)',
      '(future (.send client req handler))', '(pmap send calls)'],
    passes: ['(on-own-thread (fn [] (.send client req handler)))', '(future-cancel task)'],
  },
  {
    targets: ['csharp'],
    shared: /\bTask\.Run\b|\bTask\.Factory\.StartNew\b|\bThreadPool\.|\bParallel\.|\.AsParallel\b/,
    own: /\bTaskCreationOptions\.LongRunning\b/,
    finds: ['Task.Run(() => send(own, def))', 'Task.Factory.StartNew(work)', 'ThreadPool.QueueUserWorkItem(send)',
      'Parallel.ForEach(calls, send)', 'calls.AsParallel()',
      'Task.Factory.StartNew(() => Log(TaskCreationOptions.LongRunning))'],
    passes: ['Task.Factory.StartNew(work, none, TaskCreationOptions.LongRunning, TaskScheduler.Default)'],
  },
  {
    targets: ['swift'],
    shared: /\bDispatchQueue\.global\b|\bdelegateQueue:\s*nil\b|\bTask(?:\.detached)?\s*(?:\([^()]*\)\s*)?\{/,
    finds: ['DispatchQueue.global().async { send() }',
      'URLSession(configuration: config, delegate: self, delegateQueue: nil)', 'Task { send() }',
      'Task.detached(priority: .high) { send() }'],
    passes: ['Thread.detachNewThread { send() }', 'URLSession(configuration: c, delegate: d, delegateQueue: callbackQueue())'],
  },
]

// A program of these has no such pool: each piece of work is a thread, a
// process or a routine of its own, or there is one thread for all.
const FREE = ['c', 'cpp', 'elixir', 'go', 'js', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'ts', 'zig']

// Each emits the language of the target it wraps.
const CONSUMERS = ['go-cli', 'go-mcp', 'py-data']

// Work that no call waits for, or that had no other thread to be had.
const LATER: [string, string][] = [
  ['tm/csharp/utility/ResultBody.cs', 'Task.Run(() => held.Dispose())'],
  ['tm/csharp/utility/Threads.cs', 'return Task.Run(work);'],
  ['tm/java/utility/Threads.java', 'ForkJoinPool.commonPool().execute(work);'],
  ['tm/kotlin/utility/Threads.kt', 'ForkJoinPool.commonPool().execute(work)'],
  ['tm/scala/utility/Threads.scala', 'ForkJoinPool.commonPool().execute(work)'],
  ['tm/swift/Sources/ProjectNameSDK/utility/ResultUtil.swift', 'DispatchQueue.global().async { held() }'],
]

// The suites are to call an SDK from such a pool.
const SUITES = /^tm\/[^/]+\/(?:test|sdktest|Tests)\//

const VENDORED = new Set(Object.values<any>(JSON.parse(
  Fs.readFileSync(Path.join(__dirname, '..', 'test', 'vendored.json'), 'utf8')).library)
  .flatMap((entry) => Object.keys(entry.file)))


function files(rel: string): string[] {
  if (isJunk(Path.basename(rel)) || VENDORED.has(rel) || SUITES.test(rel + '/')) return []
  const path = Path.join(SCAFFOLD, rel)
  return !Fs.statSync(path).isDirectory() ? [rel] :
    Fs.readdirSync(path).sort().flatMap((name) => files(rel + '/' + name))
}


// The arguments in the parentheses that follow a call's name.
function args(text: string, at: number): string[] {
  const out = ['']
  let depth = 0
  for (const c of text.slice(at)) {
    if (/[)\]}]/.test(c) && 0 === --depth) return out
    if (0 === depth && '(' !== c && !/\s/.test(c)) return []
    if (1 === depth && ',' === c) out.push('')
    else out[out.length - 1] += c
    if (/[(\[{]/.test(c)) depth++
  }
  return out
}


function found(row: Row, text: string): { line: number, text: string }[] {
  return [...text.matchAll(new RegExp(row.shared, 'g'))]
    .filter((m) => !args(text, m.index + m[0].length).slice(1).some((arg) => row.own?.test(arg)))
    .map((m) => text.slice(0, m.index).split('\n').length)
    .map((line) => ({ line, text: text.split('\n')[line - 1].trim() }))
    .filter((call) => !/^(?:\/\/|\*|;)/.test(call.text))
}


describe('no SDK waits for a thread of a pool that its program shares', () => {

  const calls = ROWS.flatMap((row) => row.targets.flatMap((target) => {
    const own = ['tm/' + target, 'src/cmp/' + target + '/fragment'].flatMap(files)
    ok(20 < own.length, target + ': only ' + own.length + ' file(s) of its own')
    return own.flatMap((file) => found(row, Fs.readFileSync(Path.join(SCAFFOLD, file), 'utf8'))
      .map((call) => ({ file, ...call })))
  }))

  const later = (call: { file: string, text: string }, [file, text]: [string, string]) =>
    file === call.file && call.text.includes(text)


  test('every bundled target is in the table or needs no row', () => {
    deepStrictEqual([...ROWS.flatMap((row) => row.targets), ...FREE, ...CONSUMERS].sort(), [...bundledTargets()].sort())
  })


  test('each pattern finds the calls it is there for, and no other', () => {
    for (const row of ROWS) {
      for (const call of row.finds) ok(0 < found(row, call).length, row.targets.join(' ') + ': not found: ' + call)
      for (const call of row.passes ?? []) deepStrictEqual(found(row, call), [], row.targets.join(' ') + ': ' + call)
    }
  })


  test('no template hands work to such a pool', () => {
    deepStrictEqual(calls.filter((call) => !LATER.some((entry) => later(call, entry)))
      .map((call) => call.file + ':' + call.line + ': ' + call.text), [],
      'run it on a thread of the SDK\'s own, or add work that no call waits for to LATER')
  })


  test('each line of LATER is still there', () => {
    deepStrictEqual(LATER.filter((entry) => !calls.some((call) => later(call, entry))), [])
  })
})
