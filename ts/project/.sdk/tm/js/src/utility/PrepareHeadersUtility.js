
const { callArgs } = require('./ParamUtility')
const { mediaHeaders } = require('./MediaUtility')
const { OPTION, option } = require('./OptionUtility')
const { cleanAddSensitive } = require('./CleanUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('./StructUtility').StructUtility>} StructUtility */

/**
 * @param {Context} ctx
 * @returns {Record<string, any>}
 */
function prepareHeaders(ctx) {
  const struct = ctx.utility.struct
  const clone = struct.clone
  const stringify = struct.stringify

  // A call's own headers replace the client's of the same name, whatever its case.
  const own = clone(option(ctx, OPTION.headers) || {})
  const call = ctx.ctrl?.headers
  if (null != call && 'object' === typeof call) {
    cleanAddSensitive(ctx, { headers: call })
    for (const name of Object.keys(call)) {
      const lower = name.toLowerCase()
      for (const key of Object.keys(own)) {
        if (lower === key.toLowerCase()) delete own[key]
      }
      if (null != call[name]) {
        own[name] = call[name]
      }
    }
  }

  let out = mediaHeaders(ctx.point, own)

  // A header argument replaces a default of the same name, whatever its case.
  for (const arg of callArgs(ctx, 'header')) {
    if (null != arg.val) {
      const wire = arg.wire.toLowerCase()
      for (const key of Object.keys(out)) {
        if (wire === key.toLowerCase()) delete out[key]
      }
      out[wire] = stringify(arg.val)
    }
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a cookie of the same name among those the
  // caller's headers already send.
  const sent = callArgs(ctx, 'cookie').filter((arg) => null != arg.val)
  if (0 < sent.length) {
    const names = sent.flatMap((arg) => struct.ismap(arg.val) ?
      struct.keysof(arg.val).map((/** @type {string} */ key) => struct.escurl(key)) : [arg.wire])
    const kept = []
    for (const key of Object.keys(out)) {
      if ('cookie' !== key.toLowerCase()) continue
      if ('string' === typeof out[key]) kept.push(...cookieKeep(out[key], names))
      delete out[key]
    }
    for (const arg of sent) {
      const pair = cookiePair(struct, arg.wire, arg.val)
      if ('' !== pair) kept.push(pair)
    }
    if (0 < kept.length) out['cookie'] = kept.join('; ')
  }

  return out
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
/**
 * @param {StructUtility} struct
 * @param {string} wire
 * @param {any} val
 * @returns {string}
 */
function cookiePair(struct, wire, val) {
  const esc = (/** @type {any} */ v) => struct.escurl(struct.stringify(v))
  const pairs = struct.islist(val) ? val.map((item) => wire + '=' + esc(item)) :
    struct.ismap(val) ? struct.keysof(val).map((/** @type {string} */ key) => struct.escurl(key) + '=' + esc(val[key])) :
      [wire + '=' + esc(val)]
  return pairs.join('; ')
}


// The caller's cookie pieces with the named cookies removed: a cookie is one
// `;`-delimited piece, whatever its value holds.
/**
 * @param {string} header
 * @param {string[]} names
 * @returns {string[]}
 */
function cookieKeep(header, names) {
  const kept = []
  for (const piece of header.split(';')) {
    const cookie = piece.trim()
    if ('' !== cookie && !names.includes(cookie.split('=')[0].trim())) kept.push(cookie)
  }
  return kept
}


module.exports = {
  prepareHeaders,
  cookieKeep
}
