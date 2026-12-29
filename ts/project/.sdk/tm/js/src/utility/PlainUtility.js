
const { isSource } = require('./BinaryUtility')
const { partUrl, simpleItems } = require('./MakeUrlUtility')
const { isForm, isRawValue } = require('./MediaUtility')
const { stringify } = require('./StructUtility')


const BOXED = ['String', 'Number', 'Boolean', 'BigInt']
const BYTES = ['Uint8Array', 'Uint8ClampedArray', 'DataView']


// What a program passes, as the values JSON has: a Map as a map, a Set or
// another iterable as a list, an object with a toJSON as what that gives. The
// same value where nothing in it changes, and one JSON has no form for stays.
/**
 * @param {any} val
 * @returns {any}
 */
function plain(val) {
  return plainIn(val, new Map())
}


// The forms hold each object the walk has reached: itself, until its form is
// known, so that one that holds itself ends the walk.
/**
 * @param {any} val
 * @param {Map<any, any>} forms
 * @returns {any}
 */
function plainIn(val, forms) {
  if ('bigint' === typeof val && 'function' !== typeof (/** @type {any} */ (val)).toJSON) {
    return Number.isSafeInteger(Number(val)) ? Number(val) : val
  }
  if (null == val || 'object' !== typeof val || isRawValue(val) || isSource(val)) {
    return val
  }
  if (!forms.has(val)) {
    forms.set(val, val)
    forms.set(val, formOf(val, forms))
  }
  return forms.get(val)
}


/**
 * @param {any} val
 * @param {Map<any, any>} forms
 * @returns {any}
 */
function formOf(val, forms) {
  if (BOXED.includes(kindOf(val))) {
    return plainIn(val.valueOf(), forms)
  }
  if ('function' === typeof val.toJSON) {
    const json = jsonOf(val)
    if (val !== json) {
      return plainIn(json, forms)
    }
  }
  if (holdsNames(val)) {
    return plainIn(mapOf([...val]), forms)
  }
  if (iterates(val)) {
    return plainIn([...val], forms)
  }

  /** @type {any} */
  let out = undefined
  for (const key of Object.keys(val)) {
    const item = plainIn(val[key], forms)
    if (!Object.is(item, val[key])) {
      out = out ?? (Array.isArray(val) ? val.slice() : { ...val })
      put(out, key, item)
    }
  }
  return out ?? val
}


/**
 * An entity's own JSON names the entity too, which no API declares.
 * @param {any} val
 * @returns {any}
 */
function jsonOf(val) {
  const json = val.toJSON('')
  if (null == json?.['voxgig$entity']) {
    return json
  }
  const { 'voxgig$entity': _name, ...data } = json
  return data
}


/**
 * @param {any} val
 * @returns {string}
 */
function kindOf(val) {
  return Object.prototype.toString.call(val).slice(8, -1)
}


// An object of no keys of its own that gives items.
/**
 * @param {any} val
 * @returns {boolean}
 */
function iterates(val) {
  return !Array.isArray(val) && 'function' === typeof val[Symbol.iterator] &&
    0 === Object.keys(val).length
}


/**
 * @param {any} val
 * @returns {boolean}
 */
function holdsNames(val) {
  return isForm(val) || ['Map', 'Headers'].includes(kindOf(val))
}


// A name given twice holds the list of its values.
/**
 * @param {any[]} pairs
 * @returns {Record<string, any>}
 */
function mapOf(pairs) {
  /** @type {Map<string, any[]>} */
  const lists = new Map()
  for (const [name, val] of pairs) {
    lists.set(String(name), (lists.get(String(name)) ?? []).concat([val]))
  }
  /** @type {Record<string, any>} */
  const out = {}
  for (const [name, vals] of lists) {
    put(out, name, 1 === vals.length ? vals[0] : vals)
  }
  return out
}


// `__proto__` is a legal name; plain assignment would set the prototype.
/**
 * @param {any} map
 * @param {string} key
 * @param {any} val
 * @returns {void}
 */
function put(map, key, val) {
  Object.defineProperty(map, key, { value: val, enumerable: true, writable: true, configurable: true })
}


// Names with their values, from any form that holds them: an object, a Map, a
// Headers, a URLSearchParams or a list of pairs. Undefined for anything else.
/**
 * @param {any} val
 * @returns {Record<string, any> | undefined}
 */
function nameMap(val) {
  if (null == val || 'object' !== typeof val || isRawValue(val)) {
    return undefined
  }
  const list = Array.isArray(val) ? val : iterates(val) ? [...val] : undefined
  if (null == list) {
    return plain(val)
  }
  return list.every((pair) => Array.isArray(pair) && 2 === pair.length) ?
    plain(mapOf(list)) : undefined
}


// The names and values of a call's own headers, each value as the text that
// goes out. A null stays, since it drops the client's header of its name.
/**
 * @param {any} val
 * @returns {Record<string, any> | undefined}
 */
function headerMap(val) {
  const map = nameMap(val)
  if (null == map) {
    return undefined
  }
  /** @type {Record<string, any>} */
  const out = {}
  for (const name of Object.keys(map)) {
    put(out, name, null == map[name] ? null : headerText(name, map[name]))
  }
  return out
}


/**
 * @param {string} name
 * @param {any} val
 * @returns {string}
 */
function headerText(name, val) {
  return simpleItems(val).map((item) => stringify(item))
    .join('cookie' === name.toLowerCase() ? '; ' : ',')
}


// A raw request's arguments as the pipeline reads them: its headers, query and
// params as maps and its path as text, which takes a query given as text. An
// Error names an argument that is none of these.
/**
 * @param {any} given
 * @returns {any}
 */
function directArgs(given) {
  if (given instanceof Error) {
    return given
  }
  const args = null == given ? {} : holdsNames(given) ? mapOf([...given]) : given
  if ('object' !== typeof args || Array.isArray(args)) {
    return new Error('raw request: takes a map of arguments, got ' + kindOf(args))
  }

  const text = 'string' === typeof args.query ? args.query.replace(/^[?&]/, '') : ''
  /** @type {any} */
  const out = { ...args, path: withQuery(String(args.path ?? ''), text) }
  for (const name of ['headers', 'query', 'params']) {
    out[name] = nameMap(args[name])
    if (null != args[name] && null == out[name] && !('query' === name && 'string' === typeof args.query)) {
      return new Error('raw request: "' + name + '" takes names with their values, got ' +
        kindOf(args[name]))
    }
  }
  return out
}


/**
 * @param {string} path
 * @param {string} text
 * @returns {string}
 */
function withQuery(path, text) {
  if ('' === text) {
    return path
  }
  const [route, query, fragment] = partUrl(path)
  return route + query + ('' === query ? '?' : /[?&]$/.test(query) ? '' : '&') + text + fragment
}


// A body's JSON text, with every digit of a bigint. An Error names the first
// value JSON has no form for.
/**
 * @param {any} body
 * @returns {string | Error}
 */
function jsonBody(body) {
  const val = plain(body)
  try {
    return JSON.stringify(val, jsonForm) ?? 'null'
  }
  catch (err) {
    const at = formless(val, [], [])
    if (null == at) {
      return /** @type {Error} */ (err)
    }
    const where = 0 === at.path.length ? '' : ' of "' + at.path.join('.') + '"'
    return new Error('request body: the value' + where + ' has no JSON form (' + at.kind + ')')
  }
}


// An array of numbers is a list. One of bytes keeps the form JSON.stringify
// gives it. A file source describes itself to a log, but is no part of a body.
/**
 * @this {any}
 * @param {string} key
 * @param {any} val
 * @returns {any}
 */
function jsonForm(key, val) {
  if (isSource(this[key])) {
    throw new TypeError(kindOf(this[key]))
  }
  if (ArrayBuffer.isView(val) && !BYTES.includes(kindOf(val))) {
    return Array.from(/** @type {any} */ (val))
  }
  return 'bigint' === typeof val && writesDigits() ?
    (/** @type {any} */ (JSON)).rawJSON(String(val)) : val
}


/**
 * @returns {boolean}
 */
function writesDigits() {
  return 'function' === typeof (/** @type {any} */ (JSON)).rawJSON
}


/**
 * @param {any} val
 * @param {string[]} path
 * @param {any[]} above
 * @returns {{ path: string[], kind: string } | undefined}
 */
function formless(val, path, above) {
  const kind = above.includes(val) ? 'a circular reference' :
    isSource(val) ? kindOf(val).replace('Object', 'BinarySource') :
      'bigint' === typeof val && !writesDigits() ? 'BigInt' : undefined
  if (null != kind) {
    return { path, kind }
  }
  for (const key of null != val && 'object' === typeof val ? Object.keys(val) : []) {
    const found = formless(val[key], path.concat([key]), above.concat([val]))
    if (null != found) {
      return found
    }
  }
  return undefined
}


module.exports = {
  directArgs,
  headerMap,
  headerText,
  jsonBody,
  nameMap,
  plain,
}
