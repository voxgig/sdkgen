
const { OPTION, option } = require('./OptionUtility')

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


// The origins a link declares for itself; the model's bn.link.origins.
/**
 * @param {any} [link]
 * @returns {string[]}
 */
function linkOrigins(link) {
  return Array.isArray(link?.origins) ? link.origins : []
}


// The API's origins: the client's base, a server the context's point
// declares, and an origin the link declares, compared by exact origin. A URL
// that does not parse, and a server still naming a variable, name none.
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
  /** @type {any} */
  const point = ctx?.point
  /** @type {any[]} */
  const servers = Array.isArray(point?.servers) ? point.servers : []
  return [option(ctx, OPTION.base), ...servers.map((server) => server?.url), ...linkOrigins(link)]
    .some((declared) => 'string' === typeof declared && !/[{}]/.test(declared) &&
      origin === originOf(declared))
}


// A bare request is a fetch definition whose `bare` key holds the headers it
// was built with, by lower-cased name. No wrapper adds to it, signs it or
// answers its refusal with a credential, and the base transport sends it
// only while its headers are still those.
/**
 * @param {Record<string, any>} fetchdef
 * @returns {Record<string, any>}
 */
function markBare(fetchdef) {
  fetchdef.bare = Object.freeze(headerRecord(fetchdef.headers))
  return fetchdef
}


/**
 * @param {any} fetchdef
 * @returns {boolean}
 */
function isBare(fetchdef) {
  return null != fetchdef && null != fetchdef.bare && 'object' === typeof fetchdef.bare
}


/**
 * @param {any} headers
 * @returns {Record<string, string>}
 */
function headerRecord(headers) {
  /** @type {Record<string, string>} */
  const out = {}
  for (const name of Object.keys(headers || {})) {
    out[name.toLowerCase()] = String(headers[name])
  }
  return out
}


/**
 * @param {Context} ctx
 * @param {Record<string, any>} fetchdef
 * @returns {Error | undefined}
 */
function bareRefusal(ctx, fetchdef) {
  /** @type {Record<string, string>} */
  const built = fetchdef.bare
  const now = headerRecord(fetchdef.headers)
  const names = [...new Set([...Object.keys(built), ...Object.keys(now)])]
    .filter((name) => built[name] !== now[name]).sort()
  return 0 === names.length ? undefined : ctx.error('binary_link_refused',
    'a request to another origin had its headers changed after it was built: ' + names.join(', '))
}


module.exports = {
  apiOrigin,
  bareRefusal,
  isBare,
  linkOrigins,
  markBare,
  originOf,
}
