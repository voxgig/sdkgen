
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'


const LEVELS: Record<string, number> = { trace: 10, debug: 20, info: 30, warn: 40, error: 50, fatal: 60 }



class LogFeature extends BaseFeature {
  version = '0.0.1'
  name = 'log'
  active = true

  _client?: ProjectNameSDK
  _options?: any
  _logger?: any


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options as any
    this.active = options.active

    if (this.active) {
      let logger = this._options.logger

      if (null == logger) {
        logger = makeLogger(this._options.level || 'info')
      }

      this._logger = logger
    }
  }


  PostConstruct(this: any, ctx: any) {
    this._loghook('PostConstruct', ctx)
  }

  PostConstructEntity(this: any, ctx: any) {
    this._loghook('PostConstructEntity', ctx)
  }

  SetData(this: any, ctx: any) {
    this._loghook('SetData', ctx)
  }

  GetData(this: any, ctx: any) {
    this._loghook('GetData', ctx)
  }

  GetMatch(this: any, ctx: any) {
    this._loghook('GetMatch', ctx)
  }


  PrePoint(this: any, ctx: any) {
    this._loghook('PrePoint', ctx)
  }

  PreSpec(this: any, ctx: any) {
    this._loghook('PreSpec', ctx)
  }

  PreRequest(this: any, ctx: any) {
    this._loghook('PreRequest', ctx)
  }

  PreResponse(this: any, ctx: any) {
    this._loghook('PreResponse', ctx)
  }

  PreResult(this: any, ctx: any) {
    this._loghook('PreResult', ctx)
  }

  // A log line leaves the pipeline, so it carries the cleaned record: the
  // spec after auth holds the credential, and a logger serialises whatever
  // it is handed.
  _loghook(this: any, hook: any, ctx: any, level: any) {
    level = level || 'info'
    if (this._logger) {
      const clean = ctx.utility.clean
      this._logger[level](clean(ctx, {
        hook,
        op: ctx.op,
        spec: ctx.spec,
        ctx: 'function' === typeof ctx.toJSON ? ctx.toJSON() : ctx,
      }))
    }
  }
}


// pino and pino-pretty are optional peers, so an SDK installed alone has
// neither: they are looked for only once logging is on.
function makeLogger(level: string): any {
  const pino = optionalModule('pino')
  if (null == pino) {
    return consoleLogger(level)
  }

  const pretty = optionalModule('pino-pretty')
  return null == pretty ? pino({ name: 'log', level }) :
    pino({ name: 'log', level }, pretty({ sync: true, ignore: 'ctx' }))
}


// Only the module itself being absent means "not installed"; a module that
// is present and fails to load is an error to see.
function optionalModule(name: string): any {
  try {
    return require(name)
  }
  catch (err: any) {
    if ('MODULE_NOT_FOUND' === err.code && String(err.message).includes("'" + name + "'")) {
      return null
    }
    throw err
  }
}


// pino's line shape and level numbers, written to stdout as pino does.
function consoleLogger(level: string): any {
  const floor = LEVELS[level]
  if (null == floor && 'silent' !== level) {
    throw new Error('log: unknown level: ' + level)
  }

  const logger: any = { level }
  for (const [name, num] of Object.entries(LEVELS)) {
    logger[name] = (null == floor || num < floor) ? () => { } :
      (rec: any) => console.log(jsonLine({ level: num, time: Date.now(), name: 'log', ...rec }))
  }
  return logger
}


// A value repeated off its own ancestor chain is not a cycle, so only the
// chain is checked.
function jsonLine(rec: any): string {
  const ancestors: any[] = []
  return JSON.stringify(rec, function (this: any, _key: string, val: any) {
    if ('bigint' === typeof val) {
      return String(val)
    }
    if (null == val || 'object' !== typeof val) {
      return val
    }
    while (0 < ancestors.length && ancestors[ancestors.length - 1] !== this) {
      ancestors.pop()
    }
    if (ancestors.includes(val)) {
      return '[Circular]'
    }
    ancestors.push(val)
    return val
  })
}


export {
  LogFeature
}
