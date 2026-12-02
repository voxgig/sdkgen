

const { BaseFeature } = require('../base/BaseFeature')


const LEVELS = { trace: 10, debug: 20, info: 30, warn: 40, error: 50, fatal: 60 }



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
        logger = makeLogger(this._options.level || 'info')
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
function makeLogger(level) {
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
function optionalModule(name) {
  try {
    return require(name)
  }
  catch (err) {
    if ('MODULE_NOT_FOUND' === err.code && String(err.message).includes("'" + name + "'")) {
      return null
    }
    throw err
  }
}


// pino's line shape and level numbers, written to stdout as pino does.
function consoleLogger(level) {
  const floor = LEVELS[level]
  if (null == floor && 'silent' !== level) {
    throw new Error('log: unknown level: ' + level)
  }

  const logger = { level }
  for (const [name, num] of Object.entries(LEVELS)) {
    logger[name] = (null == floor || num < floor) ? () => { } :
      (rec) => console.log(jsonLine({ level: num, time: Date.now(), name: 'log', ...rec }))
  }
  return logger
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
