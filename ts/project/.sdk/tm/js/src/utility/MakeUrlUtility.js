/** @typedef {InstanceType<typeof import('../types').Context>} Context */

/**
 * @param {Context} ctx
 * @returns {Error | string}
 */
function makeUrl(ctx) {
  const utility = ctx.utility
  const spec = ctx.spec
  const result = ctx.result

  const struct = utility.struct
  const escurl = struct.escurl
  const escre = struct.escre
  const join = struct.join
  const items = struct.items

  if (null == spec) {
    return ctx.error('url_no_spec', 'Expected context spec property to be defined.')
  }

  if (null == result) {
    return ctx.error('url_no_result', 'Expected context result property to be defined.')
  }

  // join merges the // a followed link may hold; with no origin before it, a leading // names a host.
  let url = spec.followed ? spec.base + '/' + (spec.path || '').replace(spec.base ? /^\// : /^\/+/, '') :
    join([spec.base, spec.prefix, spec.path, spec.suffix], '/', true)

  // A route's final / is kept, for Django; a host with no path takes /, or luasocket reads a query as the host.
  const orig = spec.followed ? undefined : ctx.point && ctx.point.orig
  const slashed = ('string' === typeof orig && orig.endsWith('/')) ||
    ('string' === typeof spec.path && spec.path.endsWith('/'))
  if (slashed && !spec.suffix && !url.endsWith('/')) {
    url += '/'
  }
  const authority = url.indexOf('://')
  if (0 < authority && !/[/?#]/.test(url.slice(authority + 3))) {
    url += '/'
  }
  /** @type {Record<string, any>} */
  let resmatch = {}

  // Sent with the request, never recorded as the entity's match.
  const authquery = spec.authquery || []

  const params = spec.params

  for (let [key, val] of items(params)) {
    if (null != val) {
      // A whole . or .. is a dot segment, which moves the request to another route.
      const text = String(val)
      if ('.' === text || '..' === text) {
        return ctx.error('url_param_invalid', 'URL path parameter ' + key + ' cannot be "' + text + '".')
      }
      url = url.replace(RegExp('{' + escre(key) + '}'), escurl(val))
      resmatch[key] = val
    }
  }

  // A placeholder left in the route would send the request to the wrong route.
  // The base's own placeholders are server variables, resolved with the options.
  const base = ('string' === typeof spec.base ? spec.base : '').replace(/\/+$/, '')
  const route = url.startsWith(base) ? url.slice(base.length) : url
  const unfilled = route.match(/\{[^{}\/]+\}/g)
  if (null != unfilled) {
    return ctx.error('url_param_missing', 'URL path has no value for ' + unfilled.join(', ') + '.')
  }

  let qsep = '?'
  for (let [key, val] of items(spec.query)) {
    if (null != val) {
      for (const pair of queryPairs(ctx, key, val)) {
        url += qsep + pair
        qsep = '&'
      }
      if (!authquery.includes(key)) {
        resmatch[key] = val
      }
    }
  }

  result.resmatch = resmatch

  return url
}


/** @type {Record<string, string>} */
const QUERY_DELIMITER = {
  spaceDelimited: '%20', pipeDelimited: '%7C', tabDelimited: '%09',
}


// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
/**
 * @param {Context} ctx
 * @param {string} key
 * @param {any} val
 * @returns {string[]}
 */
function queryPairs(ctx, key, val) {
  const struct = ctx.utility.struct
  const { escurl, items, islist, ismap } = struct
  if (!islist(val) && !ismap(val)) {
    return [escurl(key) + '=' + escurl(val)]
  }
  /** @type {any[]} */
  const args = struct.getpath(ctx.point, 'args.query') || []
  const arg = args.find((a) => key === a?.orig) ?? args.find((a) => key === a?.name)
  const style = 'string' === typeof arg?.style ? arg.style : 'form'
  const explode = 'boolean' === typeof arg?.explode ? arg.explode : 'form' === style
  /** @type {[string, any][]} */
  const entries = items(val)
  if (ismap(val) && 'deepObject' === style) {
    return entries.map(([k, v]) => escurl(key + '[' + k + ']') + '=' + escurl(v))
  }
  if (explode) {
    return entries.map(([k, v]) => escurl(islist(val) ? key : k) + '=' + escurl(v))
  }
  const parts = entries.flatMap(([k, v]) => islist(val) ? [escurl(v)] : [escurl(k), escurl(v)])
  return 0 === parts.length ? [] : [escurl(key) + '=' + parts.join(QUERY_DELIMITER[style] ?? ',')]
}

module.exports = {
  makeUrl
}
