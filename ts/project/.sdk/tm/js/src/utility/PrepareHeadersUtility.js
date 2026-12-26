
const { callArgs } = require('./ParamUtility')
const { mediaHeaders } = require('./MediaUtility')
const { OPTION, declaredSet, option } = require('./OptionUtility')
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
      dropHeaders(own, [name.toLowerCase()])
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
      dropHeaders(out, [wire])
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


/**
 * @param {any} headers
 * @param {string[]} names
 */
function dropHeaders(headers, names) {
  for (const key of Object.keys(headers ?? {})) {
    if (names.includes(key.toLowerCase())) delete headers[key]
  }
}


// The control of a direct call, with the headers it passes beside it over the control's own.
/**
 * @param {any} fetchargs
 * @returns {any}
 */
function directCtrl(fetchargs) {
  const ctrl = fetchargs?.ctrl || {}
  if (null == fetchargs?.headers) {
    return ctrl
  }
  const headers = { ...ctrl.headers }
  dropHeaders(headers, Object.keys(fetchargs.headers).map((name) => name.toLowerCase()))
  return { ...ctrl, headers: { ...headers, ...fetchargs.headers } }
}


// The lower-case names of the headers a call passes itself.
/**
 * @param {Context} ctx
 * @returns {string[]}
 */
function ownHeaders(ctx) {
  const args = null == ctx.point ? [] : callArgs(ctx, 'header')
  /** @type {Record<string, any>} */
  const call = ctx.ctrl?.headers ?? {}
  return [
    ...args.filter((arg) => null != arg.val).map((arg) => arg.wire),
    ...Object.keys(call).filter((key) => null != call[key]),
  ].map((name) => name.toLowerCase())
}


// The lower-case names of the headers the schemes send a credential in.
/**
 * @param {Context} ctx
 * @param {any[]} schemes
 * @param {boolean} lone
 * @returns {string[]}
 */
function schemeHeaders(ctx, schemes, lone) {
  const asked = lone ? option(ctx, OPTION['auth.name']) : undefined
  return schemes
    .flatMap((scheme) => 'hmac' === scheme?.kind ? [scheme.hmac?.header] :
      'header' === (scheme?.auth?.in ?? 'header') ? [scheme?.auth?.name, asked] : [])
    .filter((name) => 'string' === typeof name && '' !== name)
    .map((name) => name.toLowerCase())
}


// Beside a credential of the client's, a caller's header under a scheme's name
// stays only where the call passes it or its scheme lacks a credential.
/**
 * @param {Context} ctx
 * @param {any} headers
 * @param {string[]} own
 * @param {any[]} lacking
 */
function dropCallerHeaders(ctx, headers, own, lacking) {
  /** @type {any[]} */
  const set = declaredSet(ctx)?.scheme ?? []
  const kept = [...own, ...schemeHeaders(ctx, lacking, 1 === set.length)]
  const names = [
    ...schemeHeaders(ctx, ctx.config?.sets?.[0]?.scheme ?? [], false),
    ...schemeHeaders(ctx, set, 1 === set.length),
  ]
  dropHeaders(headers, names.filter((name) => !kept.includes(name)))
}


// A redirect to another origin drops only the headers the registry knows.
/**
 * @param {Context} ctx
 */
function registerHeaders(ctx) {
  /** @type {any[]} */
  const set = declaredSet(ctx)?.scheme ?? []
  const names = [
    ...schemeHeaders(ctx, (ctx.config?.sets ?? [])
      .flatMap((/** @type {any} */ one) => one?.scheme ?? []), false),
    ...schemeHeaders(ctx, set, 1 === set.length),
  ]
  /** @type {any} */
  const headers = ctx.spec?.headers ?? {}
  for (const key of Object.keys(headers)) {
    if (null != headers[key] && names.includes(key.toLowerCase())) {
      ctx.utility.cleanAdd(ctx, ctx.utility.struct.stringify(headers[key]))
    }
  }
}


module.exports = {
  prepareHeaders,
  cookieKeep,
  directCtrl,
  dropCallerHeaders,
  dropHeaders,
  ownHeaders,
  registerHeaders,
  schemeHeaders,
}
