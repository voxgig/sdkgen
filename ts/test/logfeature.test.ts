
// The log feature's logger choice, run from the shipped ts and js templates:
// a caller's logger, else pino where it loads, else the built-in one.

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


function missing(name: string): Error {
  const err: any = new Error("Cannot find module '" + name + "'")
  err.code = 'MODULE_NOT_FOUND'
  return err
}


function loadLog(file: string, modules: Record<string, any>): any {
  return sandboxLoad(file, {
    '../base/BaseFeature': { BaseFeature: loadBase() },
    '../../types': {},
    '../../ProjectNameSDK': {},
    ...modules,
  }).LogFeature
}


const ABSENT = { 'pino': missing('pino'), 'pino-pretty': missing('pino-pretty') }


// A pino stand-in recording how it was built.
function fakePino() {
  const made: any[] = []
  const pino: any = (...args: any[]) => {
    made.push(args)
    const logger: any = { pino: true }
    for (const level of LEVELS) logger[level] = () => { }
    return logger
  }
  const pretty: any = (opts: any) => ({ pretty: opts })
  return { made, pino, pretty }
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

    test('loads with neither pino nor pino-pretty installed', () => {
      const LogFeature = loadLog(file, ABSENT)
      const feature = new LogFeature()
      feature.init({ client: {} }, { active: false })
      strictEqual(feature._logger, undefined)
    })

    test('without pino writes one JSON line per record at info', () => {
      const feature = started(loadLog(file, ABSENT), {})
      const lines = captured(() => feature._loghook('PreRequest', makeCtx()))
      strictEqual(lines.length, 1)
      const rec = JSON.parse(lines[0])
      strictEqual(rec.level, 30)
      strictEqual(rec.name, 'log')
      strictEqual(rec.hook, 'PreRequest')
      strictEqual('number', typeof rec.time)
      deepStrictEqual(rec.spec, makeCtx().spec)
    })

    test('without pino filters by the configured level', () => {
      const feature = started(loadLog(file, ABSENT), { level: 'warn' })
      const lines = captured(() => {
        for (const level of LEVELS) feature._logger[level]({ at: level })
      })
      deepStrictEqual(lines.map((l) => JSON.parse(l).at), ['warn', 'error', 'fatal'])
      deepStrictEqual(lines.map((l) => JSON.parse(l).level), [40, 50, 60])
    })

    test('without pino, silent writes nothing', () => {
      const feature = started(loadLog(file, ABSENT), { level: 'silent' })
      const lines = captured(() => {
        for (const level of LEVELS) feature._logger[level]({ at: level })
      })
      deepStrictEqual(lines, [])
    })

    test('without pino refuses a level it does not know, naming it', () => {
      throws(() => started(loadLog(file, ABSENT), { level: 'verbose' }), /verbose/)
    })

    test('without pino writes a cycle as such and a repeated value whole', () => {
      const feature = started(loadLog(file, ABSENT), {})
      const shared = { a: 1 }
      const loop: any = { shared, again: shared, big: BigInt(7) }
      loop.self = loop
      const rec = JSON.parse(captured(() => feature._logger.info({ loop }))[0])
      deepStrictEqual(rec.loop, { shared: { a: 1 }, again: { a: 1 }, big: '7', self: '[Circular]' })
    })

    test('uses pino with pino-pretty when both load', () => {
      const fake = fakePino()
      const feature = started(loadLog(file, { 'pino': fake.pino, 'pino-pretty': fake.pretty }),
        { level: 'debug' })
      strictEqual(feature._logger.pino, true)
      deepStrictEqual(fake.made,
        [[{ name: 'log', level: 'debug' }, { pretty: { sync: true, ignore: 'ctx' } }]])
    })

    test('uses plain pino when pino-pretty is absent', () => {
      const fake = fakePino()
      const feature = started(loadLog(file, { 'pino': fake.pino, 'pino-pretty': missing('pino-pretty') }), {})
      strictEqual(feature._logger.pino, true)
      deepStrictEqual(fake.made, [[{ name: 'log', level: 'info' }]])
    })

    test('a caller\'s logger wins over pino', () => {
      const fake = fakePino()
      const logger = { info: () => { } }
      const feature = started(loadLog(file, { 'pino': fake.pino, 'pino-pretty': fake.pretty }), { logger })
      strictEqual(feature._logger, logger)
      deepStrictEqual(fake.made, [])
    })

    test('a pino that is installed but fails to load is not taken for absent', () => {
      const broken: any = new Error("Cannot find module 'sonic-boom'")
      broken.code = 'MODULE_NOT_FOUND'
      throws(() => started(loadLog(file, { 'pino': broken, 'pino-pretty': missing('pino-pretty') }), {}),
        /sonic-boom/)
    })
  })
}


test('the ts and js templates load nothing outside the SDK', () => {
  for (const file of Object.values(TEMPLATES)) {
    const src = require('node:fs').readFileSync(file, 'utf8')
    ok(!/^import .* from '(?!\.)/m.test(src), file + ' imports a package')
    ok(!/^const .*require\('(?!\.)/m.test(src), file + ' requires a package at load')
  }
})
