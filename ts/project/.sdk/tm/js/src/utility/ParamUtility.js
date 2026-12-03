
function param(ctx, paramdef) {
  const point = ctx.point
  const spec = ctx.spec

  const utility = ctx.utility
  const struct = utility.struct

  const getprop = struct.getprop
  const setprop = struct.setprop

  const typify = struct.typify
  const T_string = struct.T_string

  const pt = typify(paramdef)

  const key = 0 < (T_string & pt) ? paramdef : getprop(paramdef, 'name')

  const akey = getprop(point.alias, key)

  if (null != spec && null != akey &&
    null == getprop(ctx.reqmatch, key) && null == getprop(ctx.match, key)) {
    setprop(spec.alias, akey, key)
  }

  return paramValue(ctx, point, key)
}


// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
function paramValue(ctx, point, key) {
  const getprop = ctx.utility.struct.getprop
  const akey = getprop(point && point.alias, key)

  let val = getprop(ctx.reqmatch, key)

  if (null == val) {
    val = getprop(ctx.match, key)
  }

  if (null == val && null != akey) {
    val = getprop(ctx.reqmatch, akey)
  }

  if (null == val) {
    val = getprop(ctx.reqdata, key)
  }

  if (null == val) {
    val = getprop(ctx.data, key)
  }

  if (null == val && null != akey) {
    val = getprop(ctx.reqdata, akey)

    if (null == val) {
      val = getprop(ctx.data, akey)
    }
  }

  if (null == val) {
    const pd = ((point && point.args && point.args.params) || []).find((p) => p && key === p.name)
    if (null != pd) {
      val = paramDefault(ctx, key, pd.orig)
    }
  }

  return val
}


// The client's params option for a parameter, under the model's name for it,
// else the API's.
function paramDefault(ctx, name, orig) {
  const getprop = ctx.utility.struct.getprop
  const params = getprop(ctx.options, 'params')

  let val = getprop(params, name)

  if (null == val && 'string' === typeof orig && '' !== orig) {
    val = getprop(params, orig)
  }

  return val
}


const MODEL_NAMES = new WeakMap()


// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
function modelNames(ctx) {
  const config = ctx.config
  const known = null == config ? undefined : MODEL_NAMES.get(config)
  if (null != known) {
    return known
  }

  const found = new Map()
  for (const entity of Object.values((config && config.entity) || {})) {
    for (const op of Object.values((entity && entity.op) || {})) {
      for (const point of Array.isArray(op && op.points) ? op.points : []) {
        const params = point && point.args && point.args.params
        for (const pd of Array.isArray(params) ? params : []) {
          if (null != pd && 'string' === typeof pd.name && '' !== pd.name &&
            'string' === typeof pd.orig && '' !== pd.orig) {
            found.set(pd.orig, (found.get(pd.orig) || new Set()).add(pd.name))
          }
        }
      }
    }
  }

  const names = new Map()
  for (const [orig, named] of found) {
    names.set(orig, [...named].sort())
  }
  if (null != config) {
    MODEL_NAMES.set(config, names)
  }
  return names
}


// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
function directDefault(ctx, name) {
  for (const model of modelNames(ctx).get(name) || []) {
    const val = paramDefault(ctx, model)
    if (null != val) {
      return val
    }
  }
  return paramDefault(ctx, name)
}


// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
function directParams(ctx, path, params) {
  const struct = ctx.utility.struct
  const out = { ...(params || {}) }

  for (const [, name] of String(path || '').matchAll(/\{([^{}\/]+)\}/g)) {
    if (null == struct.getprop(out, name)) {
      const val = directDefault(ctx, name)
      if (null != val) {
        struct.setprop(out, name, val)
      }
    }
  }

  return out
}


// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. Unlike a path parameter, the entity's stored match and data
// never supply one.
function callArgs(ctx, kind) {
  const getprop = ctx.utility.struct.getprop
  const declared = (ctx.point && ctx.point.args && ctx.point.args[kind]) || []
  const out = []

  for (const arg of declared) {
    if (null == arg || 'string' !== typeof arg.name || '' === arg.name) continue
    let val = getprop(ctx.reqmatch, arg.name)
    if (null == val) val = getprop(ctx.reqdata, arg.name)
    out.push({ name: arg.name, wire: String(arg.orig || arg.name), val })
  }

  return out
}

module.exports = {
  param,
  paramValue,
  paramDefault,
  directParams,
  callArgs,
}
