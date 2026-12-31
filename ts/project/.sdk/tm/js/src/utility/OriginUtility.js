
const { DERIVED, OPTION, option } = require('./OptionUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */


/**
 * @param {string} url
 * @returns {string}
 */
function originOf(url) {
  try {
    return new URL(url).origin
  }
  catch (_e) {
    return ''
  }
}


/**
 * @param {any} [link]
 * @returns {string[]}
 */
function linkOrigins(link) {
  return Array.isArray(link?.origins) ? link.origins : []
}


const SERVER_VARIABLE = /\{([^{}]+)\}/g
// A variable that opens the URL stands for its origin, as apidef reads it.
const ORIGIN_VARIABLE = /^\{[^{}]+\}($|[/?#])/


/**
 * @param {any} value
 * @returns {string}
 */
function text(value) {
  return 'string' === typeof value ? value : ''
}


/**
 * @param {any} map
 * @param {string} name
 * @returns {string}
 */
function own(map, name) {
  return null != map && 'object' === typeof map && Object.prototype.hasOwnProperty.call(map, name) ?
    text(map[name]) : ''
}


// A point's server as the client reaches it: each variable at the caller's
// value by its name, else its default, else, in test mode, a stand-in.
/**
 * @param {Context} ctx
 * @param {any} server
 * @returns {{ url: string, missing: string[] }}
 */
function serverUrl(ctx, server) {
  const given = option(ctx, DERIVED.server)?.variable
  const testmode = true === option(ctx, DERIVED.testmode)
  /** @type {string[]} */
  const missing = []
  const declared = text(server?.template) || text(server?.url)
  let url = declared.replace(SERVER_VARIABLE,
    (/** @type {string} */ whole, /** @type {string} */ name) => {
      const value = own(given, name) || own(server?.variables, name)
      if ('' !== value) return value
      if (testmode) return 'test-' + name
      missing.push(name)
      return whole
    })
  if (0 < missing.length) {
    return { url, missing }
  }
  if (ORIGIN_VARIABLE.test(declared) && !/^([a-z][a-z0-9+.-]*:)?\/\//i.test(url) && !url.startsWith('/')) {
    url = 'https://' + url
  }
  const base = text(option(ctx, OPTION.base))
  if ('' !== url && !/^[a-z][a-z0-9+.-]*:/i.test(url) && '' !== base) {
    try {
      url = new URL(url, base).href
    }
    catch (_e) { }
  }
  return { url, missing }
}


// The API's origins: the client's base, a server the point declares, an
// origin the link declares, and, without a base, a direct() call's URL. A
// server with a variable left names none.
/**
 * @param {Context} ctx
 * @param {string} url
 * @param {any} [link]
 * @returns {boolean}
 */
function apiOrigin(ctx, url, link) {
  const origin = 'string' === typeof url ? originOf(url) : ''
  if ('' === origin || 'null' === origin) {
    return false
  }
  const base = option(ctx, OPTION.base)
  /** @type {any} */
  const point = ctx?.point
  /** @type {any[]} */
  const declared = Array.isArray(point?.servers) ? point.servers : []
  const servers = declared.map((server) => serverUrl(ctx, server))
    .filter((server) => 0 === server.missing.length).map((server) => server.url)
  /** @type {any} */
  const call = ctx
  const direct = '' === text(base) ? call?.out?.direct?.path : undefined
  return [base, ...servers, ...linkOrigins(link), direct]
    .some((found) => 'string' === typeof found && !/[{}]/.test(found) &&
      origin === originOf(found))
}


/** @typedef {{ url: string, method: string, headers: Record<string, string> }} BareRecord */


// The link whose URL a transfer is at: its definition's, else its call's.
/**
 * @param {any} ctx
 * @param {any} [fetchdef]
 * @returns {any}
 */
function linkOf(ctx, fetchdef) {
  return (fetchdef?.transfer ?? ctx?.transfer ?? ctx?.ctrl?.transfer)?.link
}


// A bare request's `bare` key holds its URL, method and headers as built,
// and bareRequest records the same on its call, so a wrapper that rebuilds
// the definition does not lose it. No wrapper signs it or adds to it, and it
// is refused unless all three still read as built.
/**
 * @param {string} url
 * @param {Record<string, any>} fetchdef
 * @returns {Record<string, any>}
 */
function markBare(url, fetchdef) {
  fetchdef.bare = Object.freeze({
    url,
    method: String(fetchdef.method || 'GET').toUpperCase(),
    headers: Object.freeze(headerRecord(fetchdef.headers) ?? Object.create(null)),
  })
  return fetchdef
}


/**
 * @param {any} fetchdef
 * @returns {boolean}
 */
function isBare(fetchdef) {
  return null != fetchdef && null != fetchdef.bare && 'object' === typeof fetchdef.bare
}


// The client's own `tls` trust judges the API's origins, and where a request that is not bare began.
/**
 * @param {Context} ctx
 * @param {string} url
 * @param {string} first
 * @param {any} fetchdef
 * @returns {boolean}
 */
function trustHolds(ctx, url, first, fetchdef) {
  return (!isBare(fetchdef) && originOf(first) === originOf(url)) ||
    apiOrigin(ctx, url, linkOf(ctx, fetchdef))
}


// The record of a bare request: its definition's, else its call's latest for
// the URL, an ended one too: an attempt given up on can still come. One to
// neither such a URL nor one of the API's origins is bare with its URL changed.
/**
 * @param {Context} ctx
 * @param {string} url
 * @param {any} fetchdef
 * @returns {BareRecord | undefined}
 */
function bareOf(ctx, url, fetchdef) {
  if (isBare(fetchdef)) {
    return fetchdef.bare
  }
  /** @type {any} */
  const call = ctx
  const { bare, bared } = call?.out ?? {}
  /** @type {BareRecord[]} */
  const live = Array.isArray(bare) ? bare : []
  /** @type {BareRecord[]} */
  const calls = [...(Array.isArray(bared) ? bared : []), ...live].reverse()
  const same = calls.find((record) => url === record.url)
  if (null != same || 0 === calls.length) {
    return same
  }
  const ours = apiOrigin(ctx, url, linkOf(ctx, fetchdef)) || (0 === live.length && '' === originOf(url))
  return ours ? undefined : calls[0]
}


/**
 * @param {any} headers
 * @returns {Record<string, string> | undefined}
 */
function headerRecord(headers) {
  /** @type {Headers} */
  let read
  try {
    read = new Headers(headers || undefined)
  }
  catch (_e) {
    return undefined
  }
  /** @type {Record<string, string>} */
  const out = Object.create(null)
  read.forEach((value, name) => {
    out[name] = name in out ? out[name] + ', ' + value : value
  })
  return out
}


/**
 * @param {Context} ctx
 * @param {string} url
 * @param {Record<string, any>} fetchdef
 * @param {BareRecord} built
 * @returns {Error | undefined}
 */
function bareRefusal(ctx, url, fetchdef, built) {
  const changed = url !== built.url ? 'URL' :
    String(fetchdef.method || 'GET').toUpperCase() !== built.method ? 'method' : undefined
  if (null != changed) {
    return ctx.error('binary_link_refused',
      'a request to another origin had its ' + changed + ' changed after it was built')
  }
  const now = headerRecord(fetchdef.headers)
  if (null == now) {
    return ctx.error('binary_link_refused',
      'a request to another origin carries headers that cannot be read')
  }
  const names = [...new Set([...Object.keys(built.headers), ...Object.keys(now)])]
    .filter((name) => built.headers[name] !== now[name]).sort()
  return 0 === names.length ? undefined : ctx.error('binary_link_refused',
    'a request to another origin had its headers changed after it was built: ' + names.join(', '))
}


// A bare request as sent, with its own headers and none of the platform's
// credentials, else refused; any other request as it is.
/**
 * @param {Context} ctx
 * @param {string} url
 * @param {Record<string, any>} fetchdef
 * @returns {Record<string, any> | Error}
 */
function bareChecked(ctx, url, fetchdef) {
  const bare = bareOf(ctx, url, fetchdef)
  return null == bare ? fetchdef : bareRefusal(ctx, url, fetchdef, bare) ??
    { ...fetchdef, headers: { ...bare.headers }, credentials: 'omit', bare }
}


// The check in front of the transport the client installed: its own, the mock or a caller's fetcher.
/**
 * @param {(ctx: Context, url: string, fetchdef: any) => Promise<any>} inner
 * @returns {(ctx: Context, url: string, fetchdef: any) => Promise<any>}
 */
function bareGuard(inner) {
  return async function (ctx, url, fetchdef) {
    const checked = bareChecked(ctx, url, fetchdef)
    return checked instanceof Error ? checked : inner(ctx, url, checked)
  }
}


module.exports = {
  apiOrigin,
  bareChecked,
  bareGuard,
  bareOf,
  bareRefusal,
  isBare,
  linkOf,
  linkOrigins,
  markBare,
  originOf,
  serverUrl,
  trustHolds,
}
