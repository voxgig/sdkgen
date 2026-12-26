

const { BaseFeature } = require('../base/BaseFeature')


// A Map, since the name looked up is the caller's.
const LEVELS = new Map([
  ['trace', 10], ['debug', 20], ['info', 30], ['warn', 40], ['error', 50], ['fatal', 60],
])



class LogFeature extends BaseFeature {
  version = '0.0.1'
  name = 'log'
  active = true

  _client
  _options
  _logger


  init(ctx, options) {
    this._client = ctx.client
    this._options = options
    this.active = options.active

    if (this.active) {
      let logger = this._options.logger

      if (null == logger) {
        logger = consoleLogger(this._options.level || 'info')
      }

      this._logger = logger
    }
  }


  PostConstruct(ctx) {
    this._loghook('PostConstruct', ctx)
  }

  PostConstructEntity(ctx) {
    this._loghook('PostConstructEntity', ctx)
  }

  SetData(ctx) {
    this._loghook('SetData', ctx)
  }

  GetData(ctx) {
    this._loghook('GetData', ctx)
  }

  SetMatch(ctx) {
    this._loghook('SetMatch', ctx)
  }

  GetMatch(ctx) {
    this._loghook('GetMatch', ctx)
  }


  PrePoint(ctx) {
    this._loghook('PrePoint', ctx)
  }

  PreSpec(ctx) {
    this._loghook('PreSpec', ctx)
  }

  PreRequest(ctx) {
    this._loghook('PreRequest', ctx)
  }

  PreResponse(ctx) {
    this._loghook('PreResponse', ctx)
  }

  PreResult(ctx) {
    this._loghook('PreResult', ctx)
  }

  // A log line leaves the pipeline, so it carries the cleaned record: the
  // spec after auth holds the credential, and a logger serialises whatever
  // it is handed.
  _loghook(hook, ctx, level) {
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
function consoleLogger(level) {
  if (!LEVELS.has(level) && 'silent' !== level) {
    throw new Error('log: unknown level: ' + level)
  }

  const logger = { level, isLevelEnabled: (name) => writes(level, name) }
  for (const [name, num] of LEVELS) {
    logger[name] = !writes(level, name) ? () => { } :
      (rec) => console.log(jsonLine({ level: num, time: Date.now(), name: 'log', ...rec }))
  }
  return logger
}


// The built-in logger picks its methods by this comparison, and answers
// isLevelEnabled by it.
function writes(threshold, level) {
  const floor = LEVELS.get(threshold)
  return null != floor && floor <= (LEVELS.get(level) ?? floor)
}


// A logger that cannot say, or fails to, is called as before: a wrong guess
// would lose a line it was meant to write.
function levelEnabled(logger, level) {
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
function jsonLine(rec) {
  const ancestors = []
  return JSON.stringify(rec, function (_key, val) {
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


module.exports = {
  LogFeature
}
