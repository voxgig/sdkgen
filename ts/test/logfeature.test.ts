
// The log feature's logger choice, run from the shipped ts and js templates:
// a caller's logger, else the built-in one.

import { test, describe } from 'node:test'
import { strictEqual, ok, deepStrictEqual, throws } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { sandboxLoad, loadBase } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')

const TEMPLATES: Record<string, string> = {
  ts: Path.join(TM, 'ts', 'src', 'feature', 'log', 'LogFeature.ts'),
  js: Path.join(TM, 'js', 'src', 'feature', 'log', 'LogFeature.js'),
}

const LEVELS = ['trace', 'debug', 'info', 'warn', 'error', 'fatal']

// The names every object inherits, which no table of levels holds.
const INHERITED = ['constructor', 'toString', 'hasOwnProperty', '__proto__']

// The hooks the feature's model says it takes.
const HOOKS = [...Fs.readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'log.aontu'), 'utf8')
  .matchAll(/^ +([A-Z]\w+): active: true$/gm)].map((m) => m[1])


function loadLog(file: string): any {
  return sandboxLoad(file, {
    '../base/BaseFeature': { BaseFeature: loadBase() },
    '../../types': {},
    '../../ProjectNameSDK': {},
  }).LogFeature
}


function makeCtx(): any {
  return {
    utility: { clean: (_ctx: any, val: any) => val },
    op: { name: 'load' },
    spec: { method: 'GET', headers: { accept: 'application/json' } },
  }
}


// What console.log received while fn ran.
function captured(fn: () => void): string[] {
  const lines: string[] = []
  const write = console.log
  console.log = (...args: any[]) => { lines.push(args.join(' ')) }
  try {
    fn()
  }
  finally {
    console.log = write
  }
  return lines
}


function started(LogFeature: any, options: any): any {
  const feature = new LogFeature()
  feature.init({ client: {} }, { active: true, ...options })
  return feature
}


// A context that counts what building a record costs: each clean and each
// serialisation of the context.
function countedCtx(): { ctx: any, built: { clean: number, toJSON: number } } {
  const built = { clean: 0, toJSON: 0 }
  const ctx: any = makeCtx()
  ctx.utility.clean = (_ctx: any, val: any) => { built.clean++; return val }
  ctx.toJSON = () => { built.toJSON++; return { id: 'C1', op: 'load' } }
  return { ctx, built }
}


// A caller's logger that keeps each record it is handed. Its other members
// are copied as defined, so a getter is not read here.
function keeping(members: any): { logger: any, seen: any[] } {
  const seen: any[] = []
  const logger: any = Object.defineProperties({}, Object.getOwnPropertyDescriptors(members))
  logger.info = (rec: any) => seen.push(rec)
  return { logger, seen }
}


for (const [lang, file] of Object.entries(TEMPLATES)) {
  describe(lang + ': the log feature', () => {

    test('loads and starts inactive with no logger', () => {
      const LogFeature = loadLog(file)
      const feature = new LogFeature()
      feature.init({ client: {} }, { active: false })
      strictEqual(feature._logger, undefined)
    })

    test('writes one JSON line per record at info', () => {
      const feature = started(loadLog(file), {})
      const lines = captured(() => feature._loghook('PreRequest', makeCtx()))
      strictEqual(lines.length, 1)
      const rec = JSON.parse(lines[0])
      strictEqual(rec.level, 30)
      strictEqual(rec.name, 'log')
      strictEqual(rec.hook, 'PreRequest')
      strictEqual('number', typeof rec.time)
      deepStrictEqual(rec.spec, makeCtx().spec)
    })

    test('filters by the configured level', () => {
      const feature = started(loadLog(file), { level: 'warn' })
      const lines = captured(() => {
        for (const level of LEVELS) feature._logger[level]({ at: level })
      })
      deepStrictEqual(lines.map((l) => JSON.parse(l).at), ['warn', 'error', 'fatal'])
      deepStrictEqual(lines.map((l) => JSON.parse(l).level), [40, 50, 60])
    })

    test('silent writes nothing', () => {
      const feature = started(loadLog(file), { level: 'silent' })
      const lines = captured(() => {
        for (const level of LEVELS) feature._logger[level]({ at: level })
      })
      deepStrictEqual(lines, [])
    })

    test('refuses a level it does not know, naming it', () => {
      const LogFeature = loadLog(file)
      for (const level of ['verbose', 'INFO', ...INHERITED]) {
        throws(() => started(LogFeature, { level }), new RegExp('log: unknown level: ' + level + '$'))
      }
    })

    test('writes one line for each hook its model declares', () => {
      ok(HOOKS.includes('SetMatch') && HOOKS.includes('PreResult'), 'hooks read: ' + HOOKS.join(', '))
      const feature = started(loadLog(file), {})
      const lines = captured(() => { for (const hook of HOOKS) feature[hook](makeCtx()) })
      deepStrictEqual(lines.map((line) => JSON.parse(line).hook), HOOKS)

      const silent = started(loadLog(file), { level: 'silent' })
      deepStrictEqual(captured(() => { for (const hook of HOOKS) silent[hook](makeCtx()) }), [])
    })

    test('writes a cycle as such and a repeated value whole', () => {
      const feature = started(loadLog(file), {})
      const shared = { a: 1 }
      const loop: any = { shared, again: shared, big: BigInt(7) }
      loop.self = loop
      const rec = JSON.parse(captured(() => feature._logger.info({ loop }))[0])
      deepStrictEqual(rec.loop, { shared: { a: 1 }, again: { a: 1 }, big: '7', self: '[Circular]' })
    })

    test('a caller\'s logger wins, and is called at info with the cleaned record', () => {
      const seen: any[] = []
      const logger = { info: (rec: any) => seen.push(rec) }
      const feature = started(loadLog(file), { logger })
      strictEqual(feature._logger, logger)
      const ctx = makeCtx()
      ctx.utility.clean = (_ctx: any, val: any) => ({ cleaned: val.hook })
      const lines = captured(() => feature._loghook('PreRequest', ctx))
      deepStrictEqual(seen, [{ cleaned: 'PreRequest' }])
      deepStrictEqual(lines, [])
    })

    test('builds a record only for a line the built-in logger writes', () => {
      const LogFeature = loadLog(file)
      for (const configured of [...LEVELS, 'silent']) {
        for (const level of LEVELS) {
          const feature = started(LogFeature, { level: configured })
          const { ctx, built } = countedCtx()
          const lines = captured(() => feature._loghook('PreRequest', ctx, level))
          const writes = 'silent' !== configured && LEVELS.indexOf(configured) <= LEVELS.indexOf(level)
          const at = configured + ' at ' + level
          strictEqual(lines.length, writes ? 1 : 0, at)
          deepStrictEqual(built, writes ? { clean: 1, toJSON: 1 } : { clean: 0, toJSON: 0 }, at)
        }
      }
    })

    test('writes at info the line it wrote before', () => {
      const feature = started(loadLog(file), {})
      const { ctx } = countedCtx()
      const now = Date.now
      Date.now = () => 1700000000000
      let lines: string[]
      try {
        lines = captured(() => feature._loghook('PreRequest', ctx))
      }
      finally {
        Date.now = now
      }
      deepStrictEqual(lines, ['{"level":30,"time":1700000000000,"name":"log","hook":"PreRequest",' +
        '"op":{"name":"load"},"spec":{"method":"GET","headers":{"accept":"application/json"}},' +
        '"ctx":{"id":"C1","op":"load"}}'])
    })

    test('asks a caller\'s logger with isLevelEnabled, and builds nothing it turns down', () => {
      const LogFeature = loadLog(file)
      for (const answer of [false, true]) {
        const asked: string[] = []
        const { logger, seen } = keeping({
          isLevelEnabled: (level: string) => { asked.push(level); return answer },
        })
        const { ctx, built } = countedCtx()
        started(LogFeature, { logger })._loghook('PreRequest', ctx)
        deepStrictEqual(asked, ['info'])
        strictEqual(seen.length, answer ? 1 : 0, 'isLevelEnabled answered ' + answer)
        deepStrictEqual(built, answer ? { clean: 1, toJSON: 1 } : { clean: 0, toJSON: 0 })
      }
    })

    test('reads the level a caller\'s logger exposes, where it is one this feature knows', () => {
      const LogFeature = loadLog(file)
      const cases: [string, boolean][] = [['warn', false], ['silent', false], ['info', true], ['trace', true]]
      for (const [level, writes] of cases) {
        const { logger, seen } = keeping({ level })
        const { ctx, built } = countedCtx()
        started(LogFeature, { logger })._loghook('PreRequest', ctx)
        strictEqual(seen.length, writes ? 1 : 0, 'level ' + level)
        strictEqual(built.clean, writes ? 1 : 0, 'level ' + level)
      }
    })

    test('calls a caller\'s logger that cannot say, or fails to, as before', () => {
      const LogFeature = loadLog(file)
      const failing = (): any => { throw new Error('logger failure') }
      const loggers: Record<string, any> = {
        'neither member': {},
        'a level this feature does not know': { level: 'verbose' },
        'a numeric level': { level: 40 },
        'a level that throws': { get level() { return failing() } },
        'an isLevelEnabled that throws': { isLevelEnabled: failing },
        'an isLevelEnabled that answers nothing': { isLevelEnabled: () => undefined },
        'an isLevelEnabled that answers a string': { isLevelEnabled: () => 'no' },
        'an isLevelEnabled beside a level that turns it down': { isLevelEnabled: () => true, level: 'warn' },
        ...Object.fromEntries(INHERITED.map((level) => ['the level ' + level, { level }])),
      }
      for (const [title, members] of Object.entries(loggers)) {
        const { logger, seen } = keeping(members)
        const { ctx, built } = countedCtx()
        started(LogFeature, { logger })._loghook('PreRequest', ctx)
        strictEqual(seen.length, 1, title)
        strictEqual(seen[0].hook, 'PreRequest', title)
        deepStrictEqual(built, { clean: 1, toJSON: 1 }, title)
      }
    })
  })
}


test('the ts and js templates load nothing outside the SDK', () => {
  for (const file of Object.values(TEMPLATES)) {
    const src = Fs.readFileSync(file, 'utf8')
    ok(!/^import .* from '(?!\.)/m.test(src), file + ' imports a package')
    ok(!/require\(\s*(?!'\.)/.test(src), file + ' requires something other than a relative path')
    ok(!/pino/i.test(src), file + ' names pino')
  }
})
