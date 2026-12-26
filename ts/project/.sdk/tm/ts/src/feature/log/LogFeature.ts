
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'


// A Map, since the name looked up is the caller's.
const LEVELS = new Map<string, number>([
  ['trace', 10], ['debug', 20], ['info', 30], ['warn', 40], ['error', 50], ['fatal', 60],
])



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
        logger = consoleLogger(this._options.level || 'info')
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

  SetMatch(this: any, ctx: any) {
    this._loghook('SetMatch', ctx)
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
    if (this._logger && levelEnabled(this._logger, level)) {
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


// One JSON line per record on stdout, with the conventional level numbers.
function consoleLogger(level: string): any {
  if (!LEVELS.has(level) && 'silent' !== level) {
    throw new Error('log: unknown level: ' + level)
  }

  const logger: any = { level, isLevelEnabled: (name: string) => writes(level, name) }
  for (const [name, num] of LEVELS) {
    logger[name] = !writes(level, name) ? () => { } :
      (rec: any) => console.log(jsonLine({ level: num, time: Date.now(), name: 'log', ...rec }))
  }
  return logger
}


// The built-in logger picks its methods by this comparison, and answers
// isLevelEnabled by it.
function writes(threshold: string, level: string): boolean {
  const floor = LEVELS.get(threshold)
  return null != floor && floor <= (LEVELS.get(level) ?? floor)
}


// A logger that cannot say, or fails to, is called as before: a wrong guess
// would lose a line it was meant to write.
function levelEnabled(logger: any, level: string): boolean {
  try {
    if ('function' === typeof logger.isLevelEnabled) {
      return false !== logger.isLevelEnabled(level)
    }
    const threshold = logger.level
    return !('silent' === threshold || LEVELS.has(threshold)) ||
      writes(threshold, level)
  }
  catch (_e) {
    return true
  }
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
