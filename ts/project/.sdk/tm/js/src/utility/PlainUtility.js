
const { isSource } = require('./BinaryUtility')
const { isForm, isRawValue } = require('./MediaUtility')
const { LOOP, ringAt } = require('./RingUtility')
const { islist, ismap, isnode, items: itemsOf } = require('./StructUtility')


const BOXED = ['String', 'Number', 'Boolean', 'BigInt']
const BYTES = ['Uint8Array', 'Uint8ClampedArray', 'DataView']

// What a promise, a fetch response and an open file give their content by.
const OPAQUE = ['then', 'arrayBuffer', 'readFile']

// The forms of one value by the name it stands under, which a toJSON is given.
class Named extends Map { }


/** @typedef {{ forms: Map<any, any>, loops: number, own: boolean, text: ((val: any) => any) | undefined, root: any, mark: any }} Walk */
/** @typedef {{ path: string[], kind: string }} Formless */


// What a program passes, as the values JSON has: a Map as a map, a Set or
// another iterable as a list, an object with a toJSON as what that gives. The
// same value where nothing in it changes, and one JSON has no form for stays.
// So does an object with a text of its own, which a path and a header send. In
// a body it is what it holds.
/**
 * @param {any} val
 * @returns {any}
 */
function plain(val) {
  return plainIn(val, newWalk((own) => own))
}


// The same for a whole match or record, which is read for its names.
/**
 * @param {any} val
 * @returns {any}
 */
function plainRecord(val) {
  return plainIn(val, newWalk((own) => own, val))
}


// A whole query, where such an object is the names or the items it holds, else its text.
/**
 * @param {any} val
 * @param {any} point
 * @returns {any}
 */
function queryForm(val, point) {
  const query = plainRecord(val)
  /** @type {Record<string, any>} */
  const out = {}
  for (const name of isnode(query) ? Object.keys(query) : []) {
    put(out, name, queryValue(query[name], 'deepObject' === queryArg(point, name)?.style))
  }
  return isnode(query) ? out : query
}


// An item goes out by its own text, in brackets at any depth. The method that gives one is no item.
/**
 * @param {any} val
 * @param {boolean} deep whether its parameter's style is deepObject
 * @returns {any}
 */
function queryValue(val, deep) {
  const own = hasText(val)
  const held = own ? plainRecord(val) : val
  if (!isnode(held) || LOOP === held || isSource(held) || isOpaque(held)) {
    return own ? String(val) : held
  }
  /** @type {any} */
  const out = islist(held) ? [] : {}
  const text = (/** @type {any} */ item) =>
    hasText(item) ? String(item) : deep ? sentForm(item) : bodyForm(item)
  for (const key of Object.keys(held)) {
    const item = held[key]
    if (!own || val.toString !== item) {
      put(out, key, deep && ismap(held) && isFlat(item) ? item.map(text) : text(item))
    }
  }
  return own && 0 === Object.keys(out).length ? String(val) || out : out
}


// The query parameter of a name: the one sent under it, else the one the model calls so.
/**
 * @param {any} point
 * @param {string} name
 * @returns {any}
 */
function queryArg(point, name) {
  /** @type {any[]} */
  const args = point?.args?.query ?? []
  return args.find((arg) => name === arg?.orig) ?? args.find((arg) => name === arg?.name)
}


// Whether a list holds no list or map, but for objects with a text of their own.
/**
 * @param {any} val
 * @returns {boolean}
 */
function isFlat(val) {
  return islist(val) && val.every((/** @type {any} */ item) => !isnode(item) || hasText(item))
}


// A value as the server that gets it in a URL reads it.
/**
 * @param {any} val
 * @param {any} [root] a value read for its names, whatever its text
 * @returns {any}
 */
function sentForm(val, root) {
  return plainIn(val, newWalk(String, root))
}


/**
 * @param {any} val
 * @returns {any}
 */
function bodyForm(val) {
  return plainIn(val, newWalk())
}


// What is written of a value for a reader: one that holds itself ends there.
/**
 * @param {any} val
 * @returns {any}
 */
function endedForm(val) {
  return null == ringAt(val, isnode) ? val : plainIn(val, { ...newWalk(), mark: '[circular]' })
}


// The forms hold what a walk has reached: the loop until a form is known, and
// from then on where that form holds a loop, so what the walk gives never
// outgrows what it was given. It is JSON's own until the walk leaves a value
// that JSON.stringify would not write as jsonBody does.
/**
 * @param {(val: any) => any} [text] what an object with a text of its own becomes
 * @param {any} [root]
 * @returns {Walk}
 */
function newWalk(text, root) {
  return { forms: new Map([[LOOP, LOOP]]), loops: 0, own: true, text, root, mark: LOOP }
}


/**
 * @param {any} val
 * @param {Walk} walk
 * @param {string} [name]
 * @returns {any}
 */
function plainIn(val, walk, name = '') {
  if (settled(val)) {
    return val
  }
  if ('bigint' === typeof val && 'function' !== typeof (/** @type {any} */ (val)).toJSON &&
    Number.isSafeInteger(Number(val))) {
    return Number(val)
  }
  if ('object' !== typeof val || isRawValue(val) || isSource(val) || isOpaque(val)) {
    walk.own = false
    return val
  }
  const met = walk.forms.get(val)
  if (LOOP === met) {
    walk.loops++
    walk.own = false
    return walk.mark
  }
  if (undefined !== met && !(met instanceof Named)) {
    return met
  }
  if (true === met?.has(name)) {
    return met?.get(name)
  }
  walk.forms.set(val, LOOP)
  const before = walk.loops
  const form = formOf(val, walk, name)
  if (before === walk.loops) {
    walk.forms.set(val, givesJson(val) ? (met ?? new Named()).set(name, form) : form)
  }
  return form
}


// Whether a value stays as it is: a scalar, or a few levels of objects and
// arrays of them. Most of a body is that, so a walk does not remember one.
/**
 * @param {any} val
 * @param {number} [levels]
 * @returns {boolean}
 */
function settled(val, levels = 4) {
  if (null === val || ('object' !== typeof val && 'bigint' !== typeof val)) {
    return true
  }
  if (0 === levels || 'bigint' === typeof val || 'function' === typeof val.toJSON) {
    return false
  }
  if (Array.isArray(val)) {
    return val.every((item) => settled(item, levels - 1))
  }
  if (Object.prototype !== Object.getPrototypeOf(val) || Symbol.iterator in val) {
    return false
  }
  for (const key in val) {
    if (!settled(val[key], levels - 1)) {
      return false
    }
  }
  return true
}


/**
 * @param {any} val
 * @returns {boolean}
 */
function givesJson(val) {
  return 'function' === typeof val.toJSON && 'Date' !== kindOf(val)
}


/**
 * @param {any} val
 * @param {Walk} walk
 * @param {string} name
 * @returns {any}
 */
function formOf(val, walk, name) {
  if (BOXED.includes(kindOf(val))) {
    return plainIn(val.valueOf(), walk)
  }
  const json = 'function' === typeof val.toJSON ? jsonOf(val, name) : val
  if (null != walk.text && val !== walk.root && hasText(val) && !isEntity(val) && json !== String(val)) {
    return walk.text(val)
  }
  if (val !== json) {
    return plainIn(json, walk, name)
  }
  if (holdsNames(val)) {
    return plainIn(mapOf([...val]), walk)
  }
  if (iterates(val)) {
    return plainIn([...val], walk)
  }

  /** @type {any} */
  let out = undefined
  for (const key of Object.keys(val)) {
    const item = plainIn(val[key], walk, key)
    if (!Object.is(item, val[key])) {
      out = out ?? (Array.isArray(val) ? val.slice() : { ...val })
      put(out, key, item)
    }
  }
  return out ?? val
}


/**
 * @param {any} val
 * @returns {boolean}
 */
function isEntity(val) {
  return 'function' === typeof val.data && 'function' === typeof val.match && 'function' === typeof val.toJSON
}


/**
 * An entity's own JSON names the entity too, which no API declares, and ends
 * where its data holds itself, which a request has to refuse.
 * @param {any} val
 * @param {string} name
 * @returns {any}
 */
function jsonOf(val, name) {
  if (isEntity(val) && null != ringAt(val._data, isnode)) {
    return val._data
  }
  const json = val.toJSON(name)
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


/**
 * @param {any} val
 * @returns {string}
 */
function classOf(val) {
  const kind = kindOf(val)
  return 'Object' === kind ? val.constructor?.name || kind : kind
}


// Whether an object shows nothing of what it holds, so that JSON.stringify would write {} for it.
/**
 * @param {any} val
 * @returns {boolean}
 */
function isOpaque(val) {
  return null != val && 'object' === typeof val && 'function' !== typeof val.toJSON &&
    ((isRawValue(val) && !ArrayBuffer.isView(val)) || OPAQUE.some((name) => 'function' === typeof val[name]))
}


// Whether an object of a class shows no field, so that a file given as this holds nothing.
/**
 * @param {any} val
 * @returns {boolean}
 */
function isFieldless(val) {
  if (!ismap(val) || 'function' === typeof val.toJSON || BOXED.includes(kindOf(val)) || iterates(val)) {
    return false
  }
  const proto = Object.getPrototypeOf(val)
  return null != proto && null != Object.getPrototypeOf(proto) && 0 === Object.keys(val).length
}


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
  if (null == val || 'object' !== typeof val || isRawValue(val) || isOpaque(val)) {
    return undefined
  }
  const list = Array.isArray(val) ? val : iterates(val) ? [...val] : undefined
  if (null == list) {
    return plainRecord(val)
  }
  return list.every((pair) => Array.isArray(pair) && 2 === pair.length) ?
    plainRecord(mapOf(list)) : undefined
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


// Whether a path and a header take an object's own text: not a date's, nor a collection's.
/**
 * @param {any} val
 * @returns {boolean}
 */
function hasText(val) {
  if (null == val || 'object' !== typeof val || 'function' !== typeof val.toString ||
    'function' === typeof val.toISOString) {
    return false
  }
  let owner = val
  while (null != owner && !Object.prototype.hasOwnProperty.call(owner, 'toString')) {
    owner = Object.getPrototypeOf(owner)
  }
  // Object's own ends the chain in any realm, and Array's is itself an array.
  return null != owner && null != Object.getPrototypeOf(owner) && !Array.isArray(owner) &&
    (ArrayBuffer.isView(val) || 'function' !== typeof val[Symbol.iterator] || 'function' !== typeof val.toJSON)
}


// A value's own text, or the JSON text of a list or a map.
/**
 * @param {any} val
 * @returns {string}
 */
function wireText(val) {
  if ('object' !== typeof val || hasText(val)) {
    return String(val)
  }
  const json = jsonBody(val)
  return 'string' === typeof json ? json : ''
}


// The first value in an argument with no text: an item goes out by its own, what is deeper as JSON.
/**
 * @param {any} val
 * @param {string[]} path
 * @returns {Formless | undefined}
 */
function textless(val, path, whole = true) {
  if ('bigint' === typeof val || hasText(val)) {
    return undefined
  }
  if (!whole || !isnode(val) || LOOP === val || isSource(val) || isOpaque(val)) {
    return formless(bodyForm(val), path, true)
  }
  for (const key of Object.keys(val)) {
    const found = textless(val[key], path.concat([key]), false)
    if (null != found) {
      return found
    }
  }
  return undefined
}


// The simple style of a path or a header: a list's items, or a map's names and values in turn.
/**
 * @param {any} val
 * @returns {any[]}
 */
function simpleItems(val) {
  const given = (/** @type {any} */ item) => null != item
  if (hasText(val)) {
    return [val]
  }
  return ismap(val) ? itemsOf(val).filter((/** @type {any[]} */ [, item]) => given(item)).flat() :
    (islist(val) ? val : [val]).filter(given)
}


/**
 * @param {string} name
 * @param {any} val
 * @returns {string}
 */
function headerText(name, val) {
  return simpleItems(val).map((item) => wireText(item))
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
  if ('object' !== typeof args || Array.isArray(args) || isOpaque(args)) {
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


// A URL's or a path's route, its query with the ?, and its fragment with the #.
/**
 * @param {string} url
 * @returns {string[]}
 */
function partUrl(url) {
  return /** @type {string[]} */ (/^([^?#]*)(\??[^#]*)(.*)$/s.exec(url)).slice(1)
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
// value JSON has no form for, below the path.
/**
 * @param {any} body
 * @param {string[]} path
 * @param {boolean} file whether it is a file's content
 * @returns {string | Error}
 */
function jsonBody(body, path = [], file = false) {
  const walk = newWalk()
  const val = plainIn(body, walk)
  let at = unwritten(val) ? { path, kind: kindOf(val) } :
    file && isFieldless(body) ? { path, kind: classOf(body) } : undefined
  try {
    if (null == at) {
      return (walk.own ? JSON.stringify(val) : JSON.stringify(val, jsonForm)) ?? 'null'
    }
  }
  catch (err) {
    at = formless(val, path)
    if (null == at) {
      return /** @type {Error} */ (err)
    }
  }
  const where = 0 === at.path.length ? '' : ' of "' + at.path.join('.') + '"'
  return new Error('request body: the value' + where + ' has no JSON form (' + at.kind + ')')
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
  if (LOOP === val || isSource(this[key]) || isOpaque(this[key])) {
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


// A form's fields, with a list's items by their own text and any other list or map as JSON,
// but as it is in a field of `deep`. An Error names the first value JSON has no form for:
// a function is one in place of a file, and in any other field is left out.
/**
 * @param {any} data
 * @param {string[]} deep
 * @param {boolean} files
 * @returns {any}
 */
function formData(data, deep, files = false) {
  const out = {}
  for (const name of ismap(data) ? Object.keys(data) : []) {
    const listed = islist(data[name])
    /** @type {any[]} */
    const items = (listed ? data[name] : [data[name]]).map((/** @type {any} */ item, /** @type {number} */ at) => {
      if (unwritten(item) && !files) {
        return undefined
      }
      if (!(isnode(item) || unwritten(item)) || isRawValue(item) || isSource(item)) {
        return item
      }
      const text = jsonBody(item, listed ? [name, String(at)] : [name], files)
      return deep.includes(name) && 'string' === typeof text ? bodyForm(item) : text
    })
    const refused = items.find((item) => item instanceof Error)
    if (null != refused) {
      return refused
    }
    put(out, name, listed ? items : items[0])
  }
  return out
}


/**
 * @param {any} val
 * @returns {boolean}
 */
function unwritten(val) {
  return 'function' === typeof val || 'symbol' === typeof val
}


/**
 * @param {any} val
 * @param {string[]} path
 * @returns {Formless | undefined}
 */
function formless(val, path, strict = false) {
  const kind = LOOP === val ? 'a circular reference' :
    isSource(val) ? kindOf(val).replace('Object', 'BinarySource') :
      'bigint' === typeof val && !writesDigits() ? 'BigInt' :
        isOpaque(val) ? classOf(val) :
          strict && unwritten(val) ? kindOf(val) : undefined
  if (null != kind) {
    return { path, kind }
  }
  for (const key of null != val && 'object' === typeof val ? Object.keys(val) : []) {
    const found = formless(val[key], path.concat([key]), strict)
    if (null != found) {
      return found
    }
  }
  return undefined
}


module.exports = {
  bodyForm,
  directArgs,
  endedForm,
  formData,
  hasText,
  headerMap,
  headerText,
  isFlat,
  isOpaque,
  jsonBody,
  nameMap,
  partUrl,
  plain,
  plainRecord,
  queryArg,
  queryForm,
  sentForm,
  simpleItems,
  textless,
  wireText,
}
