
const { callArgs } = require('./ParamUtility')
const { mediaHeaders } = require('./MediaUtility')
const { OPTION, declaredSet, option } = require('./OptionUtility')
const { cleanAddSensitive } = require('./CleanUtility')
const { hasText, headerMap, headerText, nameMap, partUrl, wireText } = require('./PlainUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('./StructUtility').StructUtility>} StructUtility */

/**
 * @param {Context} ctx
 * @returns {Record<string, any>}
 */
function prepareHeaders(ctx) {
  const struct = ctx.utility.struct
  const clone = struct.clone

  // A call's own headers replace the client's of the same name, whatever its case.
  const own = clone(option(ctx, OPTION.headers) || {})
  const call = headerMap(ctx.ctrl?.headers)
  if (null != call) {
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
  for (const arg of carriedArgs(ctx, 'header')) {
    const wire = arg.wire.toLowerCase()
    dropHeaders(out, [wire])
    out[wire] = headerText(wire, arg.val)
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a same-named cookie the caller's headers send.
  const sent = carriedArgs(ctx, 'cookie')
  if (0 < sent.length) {
    const names = sent.flatMap((arg) => struct.ismap(arg.val) && !hasText(arg.val) ?
      struct.keysof(arg.val).map((/** @type {string} */ key) => struct.escurl(key)) : [arg.wire])
    const pairs = sent.map((arg) => cookiePair(struct, arg.wire, arg.val)).filter((pair) => '' !== pair)
    setCookies(out, [...sentCookies(out, names), ...pairs])
  }

  // One cookie header goes out, however often the caller spells its name.
  if (1 < Object.keys(out).filter((key) => 'cookie' === key.toLowerCase()).length) {
    setCookies(out, sentCookies(out, []))
  }

  return out
}


// An argument that the entity's match holds gives way to the call's own headers.
/**
 * @param {Context} ctx
 * @param {string} kind
 * @returns {import('./ParamUtility').CallArg[]}
 */
function carriedArgs(ctx, kind) {
  const headers = headerMap(ctx.ctrl?.headers)
  const own = [...Object.keys(headers ?? {}).map((name) => placed('header', name)),
    ...cookieNames(sentCookies(headers, []))]
  return callArgs(ctx, kind).filter((arg) =>
    null != arg.val && !(arg.held && own.includes(placed(kind, arg.wire))))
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
  const esc = (/** @type {any} */ v) => struct.escurl(wireText(v))
  const own = hasText(val)
  const pairs = !own && struct.islist(val) ? val.map((item) => wire + '=' + esc(item)) :
    !own && struct.ismap(val) ?
      struct.keysof(val).map((/** @type {string} */ key) => struct.escurl(key) + '=' + esc(val[key])) :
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


// The cookies these headers send, however the header is spelled, less the named ones.
/**
 * @param {any} headers
 * @param {string[]} names
 * @returns {string[]}
 */
function sentCookies(headers, names) {
  return Object.keys(headers ?? {})
    .filter((key) => 'cookie' === key.toLowerCase() && 'string' === typeof headers[key])
    .flatMap((key) => cookieKeep(headers[key], names))
}


/**
 * @param {any} headers
 * @param {string[]} cookies
 */
function setCookies(headers, cookies) {
  dropHeaders(headers, ['cookie'])
  if (0 < cookies.length) {
    headers.cookie = cookies.join('; ')
  }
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
  const headers = { ...nameMap(ctrl.headers) }
  dropHeaders(headers, Object.keys(fetchargs.headers).map((name) => name.toLowerCase()))
  return { ...ctrl, headers: { ...headers, ...fetchargs.headers } }
}


// A name after the place it is sent in. A header's has no case; a cookie's
// and a query parameter's have one.
/**
 * @param {string} where
 * @param {string} name
 * @returns {string}
 */
function placed(where, name) {
  return where + ':' + ('header' === where ? name.toLowerCase() : name)
}


/**
 * @param {string} pair
 * @returns {[string, string]}
 */
function parted(pair) {
  const at = pair.indexOf('=')
  return at < 0 ? [pair.trim(), ''] : [pair.slice(0, at).trim(), pair.slice(at + 1).trim()]
}


/**
 * @param {string} text
 * @returns {string}
 */
function unescaped(text) {
  try {
    return decodeURIComponent(text)
  }
  catch (_err) {
    return text
  }
}


/**
 * @param {any} path
 * @returns {[string, string][]}
 */
function pathQuery(path) {
  const query = 'string' === typeof path ? partUrl(path)[1].slice(1) : ''
  return query.split('&').filter((pair) => '' !== pair).map(parted)
    .map(([name, value]) => [unescaped(name), value])
}


/**
 * @param {string[]} cookies
 * @returns {string[]}
 */
function cookieNames(cookies) {
  return cookies.map((cookie) => placed('cookie', parted(cookie)[0]))
}


/**
 * @param {any} headers
 * @param {any} query
 * @param {any} path
 * @returns {string[]}
 */
function namesIn(headers, query, path) {
  const set = (/** @type {any} */ bag) => Object.keys(bag ?? {}).filter((key) => null != bag[key])
  return [
    ...set(headers).map((name) => placed('header', name)),
    ...cookieNames(sentCookies(headers, [])),
    ...[...set(query), ...pathQuery(path).map(([name]) => name)].map((name) => placed('query', name)),
  ]
}


// The names a call passes itself: in its headers, its declared header and
// cookie arguments, the query of a direct call or of the path, and the headers
// that its link states. A query argument gives way to the client's credential:
// the types name it, so a call may pass a placeholder there.
/**
 * @param {Context} ctx
 * @returns {string[]}
 */
function ownNames(ctx) {
  const point = /** @type {any} */ (ctx.point)
  const struct = ctx.utility?.struct
  const given = (/** @type {string} */ kind) => null == point ? [] : carriedArgs(ctx, kind)
  const cookies = given('cookie').map((arg) => cookiePair(struct, arg.wire, arg.val))
  const direct = ctx.out?.direct
  return [
    ...given('header').map((arg) => placed('header', arg.wire)),
    ...cookieNames(cookieKeep(cookies.join(';'), [])),
    ...namesIn(headerMap(ctx.ctrl?.headers), direct?.query, direct?.path ?? point?.orig),
    ...namesIn(direct?.headers, undefined, undefined),
  ]
}


/**
 * @param {Context} ctx
 * @returns {string[]}
 */
function sentNames(ctx) {
  const spec = /** @type {any} */ (ctx.spec)
  return namesIn(spec?.headers, spec?.query, spec?.path)
}


/**
 * @param {Context} ctx
 * @param {any[]} schemes
 * @param {boolean} lone
 * @returns {string[]}
 */
function schemeNames(ctx, schemes, lone) {
  const asked = lone ? option(ctx, OPTION['auth.name']) : undefined
  return schemes.flatMap((scheme) => {
    const signs = 'hmac' === scheme?.kind
    const where = signs ? 'header' : scheme?.auth?.in ?? 'header'
    return (signs ? [scheme.hmac?.header] : [scheme?.auth?.name, asked])
      .filter((name) => 'string' === typeof name && '' !== name)
      .map((name) => placed(where, name))
  })
}


// The names these sets and the client's own send a credential under.
/**
 * @param {Context} ctx
 * @param {any[]} [sets]
 * @returns {string[]}
 */
function credentialNames(ctx, sets) {
  /** @type {any[]} */
  const set = declaredSet(ctx)?.scheme ?? []
  return [
    ...schemeNames(ctx, (sets ?? []).flatMap((one) => one?.scheme ?? []), false),
    ...schemeNames(ctx, set, 1 === set.length),
  ]
}


// Beside a credential of the client's, what the caller set under a scheme's
// name stays only where the call passes it or its scheme lacks a credential.
// Takes the rest out of the headers, and returns the query parameters that go.
/**
 * @param {Context} ctx
 * @param {any} headers
 * @param {string[]} own
 * @param {any[]} lacking
 * @returns {string[]}
 */
function dropCaller(ctx, headers, own, lacking) {
  const kept = [...own, ...schemeNames(ctx, lacking, 1 === declaredSet(ctx)?.scheme?.length)]
  const names = credentialNames(ctx, ctx.config?.sets?.slice(0, 1))
    .filter((name) => !kept.includes(name))
  const sentIn = (/** @type {string} */ where) =>
    names.filter((name) => name.startsWith(where + ':')).map((name) => name.slice(where.length + 1))
  dropHeaders(headers, sentIn('header'))
  const cookies = sentCookies(headers, sentIn('cookie'))
  if (cookies.length < sentCookies(headers, []).length) {
    setCookies(headers, cookies)
  }
  return sentIn('query')
}


// A value the caller sends under a scheme's name is a credential: a redirect
// to another origin and a cleaned copy drop only what the registry knows.
/**
 * @param {Context} ctx
 */
function registerCaller(ctx) {
  const { headers, query, path, params } = /** @type {any} */ (ctx.spec ?? {})
  const names = credentialNames(ctx, ctx.config?.sets)
  const add = (/** @type {string} */ where, /** @type {string} */ name, /** @type {any[]} */ ...values) => {
    for (const value of names.includes(placed(where, name)) ? values : []) {
      if (null != value) {
        ctx.utility.cleanAdd(ctx, wireText(value))
      }
    }
  }
  for (const key of Object.keys(headers ?? {})) {
    add('header', key, headers[key])
  }
  for (const [name, value] of sentCookies(headers, []).map(parted)) {
    add('cookie', name, value, unescaped(value))
  }
  for (const key of Object.keys(query ?? {})) {
    add('query', key, query[key])
  }
  for (const [name, value] of pathQuery(path)) {
    const param = /^\{(.*)\}$/.exec(value)
    add('query', name, ...(null == param ? [value, unescaped(value)] : [params?.[param[1]]]))
  }
}


module.exports = {
  prepareHeaders,
  carriedArgs,
  credentialNames,
  directCtrl,
  dropCaller,
  dropHeaders,
  ownNames,
  placed,
  registerCaller,
  schemeNames,
  sentCookies,
  sentNames,
  setCookies,
}
