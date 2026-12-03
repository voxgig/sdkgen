
// The log feature's logger choice, run from the shipped ts and js templates:
// a caller's logger, else the built-in one.

import { test, describe } from 'node:test'
import { strictEqual, ok, deepStrictEqual, throws } from 'node:assert'

import Path from 'node:path'

import { sandboxLoad, loadBase } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')

const TEMPLATES: Record<string, string> = {
  ts: Path.join(TM, 'ts', 'src', 'feature', 'log', 'LogFeature.ts'),
  js: Path.join(TM, 'js', 'src', 'feature', 'log', 'LogFeature.js'),
}

const LEVELS = ['trace', 'debug', 'info', 'warn', 'error', 'fatal']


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
      throws(() => started(loadLog(file), { level: 'verbose' }), /verbose/)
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
  })
}


test('the ts and js templates load nothing outside the SDK', () => {
  for (const file of Object.values(TEMPLATES)) {
    const src = require('node:fs').readFileSync(file, 'utf8')
    ok(!/^import .* from '(?!\.)/m.test(src), file + ' imports a package')
    ok(!/require\(\s*(?!'\.)/.test(src), file + ' requires something other than a relative path')
    ok(!/pino/i.test(src), file + ' names pino')
  }
})
