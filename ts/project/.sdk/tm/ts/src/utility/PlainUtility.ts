
import { isSource } from './BinaryUtility'
import { isForm, isRawValue } from './MediaUtility'
import { LOOP, ringAt } from './RingUtility'
import { islist, ismap, isnode, items as itemsOf } from './StructUtility'


const BOXED = ['String', 'Number', 'Boolean', 'BigInt']
const BYTES = ['Uint8Array', 'Uint8ClampedArray', 'DataView']

// What a promise, a fetch response and an open file give their content by.
const OPAQUE = ['then', 'arrayBuffer', 'readFile']

// The forms of one value by the name it stands under, which a toJSON is given.
class Named extends Map<string, any> { }


type OwnText = (val: any) => any
type Walk = { forms: Map<any, any>, loops: number, own: boolean, text?: OwnText, root?: any, mark: any }
type Formless = { path: string[], kind: string }


// What a program passes, as the values JSON has: a Map as a map, a Set or
// another iterable as a list, an object with a toJSON as what that gives. The
// same value where nothing in it changes, and one JSON has no form for stays.
// So does an object with a text of its own, which a path and a header send. In
// a body it is what it holds.
function plain(val: any): any {
  return plainIn(val, newWalk((own) => own))
}


// The same for a whole match or record, which is read for its names.
function plainRecord(val: any): any {
  return plainIn(val, newWalk((own) => own, val))
}


// A whole query, where such an object is the names or the items it holds, else its text.
function queryForm(val: any, point: any): any {
  const query = plainRecord(val)
  const out: Record<string, any> = {}
  for (const name of isnode(query) ? Object.keys(query) : []) {
    put(out, name, queryValue(query[name], 'deepObject' === queryArg(point, name)?.style))
  }
  return isnode(query) ? out : query
}


// An item goes out by its own text, in brackets at any depth. The method that gives one is no item.
function queryValue(val: any, deep: boolean): any {
  const own = hasText(val)
  const held = own ? plainRecord(val) : val
  if (!isnode(held) || LOOP === held || isSource(held) || isOpaque(held)) {
    return own ? String(val) : held
  }
  const out: any = islist(held) ? [] : {}
  const text = (item: any) => hasText(item) ? String(item) : deep ? sentForm(item) : bodyForm(item)
  for (const key of Object.keys(held)) {
    const item = held[key]
    if (!own || val.toString !== item) {
      put(out, key, deep && ismap(held) && isFlat(item) ? item.map(text) : text(item))
    }
  }
  return own && 0 === Object.keys(out).length ? String(val) || out : out
}


// The query parameter of a name: the one sent under it, else the one the model calls so.
function queryArg(point: any, name: string): any {
  const args: any[] = point?.args?.query ?? []
  return args.find((arg) => name === arg?.orig) ?? args.find((arg) => name === arg?.name)
}


// Whether a list holds no list or map, but for objects with a text of their own.
function isFlat(val: any): boolean {
  return islist(val) && val.every((item: any) => !isnode(item) || hasText(item))
}


// A value as the server that gets it in a URL reads it.
function sentForm(val: any, root?: any): any {
  return plainIn(val, newWalk(String, root))
}


function bodyForm(val: any): any {
  return plainIn(val, newWalk())
}


// What is written of a value for a reader: one that holds itself ends there.
function endedForm(val: any): any {
  return null == ringAt(val, isnode) ? val : plainIn(val, { ...newWalk(), mark: '[circular]' })
}


// The forms hold what a walk has reached: the loop until a form is known, and
// from then on where that form holds a loop, so what the walk gives never
// outgrows what it was given. It is JSON's own until the walk leaves a value
// that JSON.stringify would not write as jsonBody does.
function newWalk(text?: OwnText, root?: any): Walk {
  return { forms: new Map([[LOOP, LOOP]]), loops: 0, own: true, text, root, mark: LOOP }
}


function plainIn(val: any, walk: Walk, name: string = ''): any {
  if (settled(val)) {
    return val
  }
  if ('bigint' === typeof val && 'function' !== typeof (val as any).toJSON &&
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
function settled(val: any, levels = 4): boolean {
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


function givesJson(val: any): boolean {
  return 'function' === typeof val.toJSON && 'Date' !== kindOf(val)
}


function formOf(val: any, walk: Walk, name: string): any {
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

  let out: any = undefined
  for (const key of Object.keys(val)) {
    const item = plainIn(val[key], walk, key)
    if (!Object.is(item, val[key])) {
      out = out ?? (Array.isArray(val) ? val.slice() : { ...val })
      put(out, key, item)
    }
  }
  return out ?? val
}


function isEntity(val: any): boolean {
  return 'function' === typeof val.data && 'function' === typeof val.match && 'function' === typeof val.toJSON
}


// An entity's own JSON names the entity too, which no API declares, and ends
// where its data holds itself, which a request has to refuse.
function jsonOf(val: any, name: string): any {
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


function kindOf(val: any): string {
  return Object.prototype.toString.call(val).slice(8, -1)
}


function classOf(val: any): string {
  const kind = kindOf(val)
  return 'Object' === kind ? val.constructor?.name || kind : kind
}


// Whether an object shows nothing of what it holds, so that JSON.stringify would write {} for it.
function isOpaque(val: any): boolean {
  return null != val && 'object' === typeof val && 'function' !== typeof val.toJSON &&
    ((isRawValue(val) && !ArrayBuffer.isView(val)) || OPAQUE.some((name) => 'function' === typeof val[name]))
}


// Whether an object of a class shows no field, so that a file given as this holds nothing.
function isFieldless(val: any): boolean {
  if (!ismap(val) || 'function' === typeof val.toJSON || BOXED.includes(kindOf(val)) || iterates(val)) {
    return false
  }
  const proto = Object.getPrototypeOf(val)
  return null != proto && null != Object.getPrototypeOf(proto) && 0 === Object.keys(val).length
}


function iterates(val: any): boolean {
  return !Array.isArray(val) && 'function' === typeof val[Symbol.iterator] &&
    0 === Object.keys(val).length
}


function holdsNames(val: any): boolean {
  return isForm(val) || ['Map', 'Headers'].includes(kindOf(val))
}


// A name given twice holds the list of its values.
function mapOf(pairs: any[]): Record<string, any> {
  const lists = new Map<string, any[]>()
  for (const [name, val] of pairs) {
    lists.set(String(name), (lists.get(String(name)) ?? []).concat([val]))
  }
  const out: Record<string, any> = {}
  for (const [name, vals] of lists) {
    put(out, name, 1 === vals.length ? vals[0] : vals)
  }
  return out
}


// `__proto__` is a legal name; plain assignment would set the prototype.
function put(map: any, key: string, val: any): void {
  Object.defineProperty(map, key, { value: val, enumerable: true, writable: true, configurable: true })
}


// Names with their values, from any form that holds them: an object, a Map, a
// Headers, a URLSearchParams or a list of pairs. Undefined for anything else.
function nameMap(val: any): Record<string, any> | undefined {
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
function headerMap(val: any): Record<string, any> | undefined {
  const map = nameMap(val)
  if (null == map) {
    return undefined
  }
  const out: Record<string, any> = {}
  for (const name of Object.keys(map)) {
    put(out, name, null == map[name] ? null : headerText(name, map[name]))
  }
  return out
}


// Whether a path and a header take an object's own text: not a date's, nor a collection's.
function hasText(val: any): boolean {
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
function wireText(val: any): string {
  if ('object' !== typeof val || hasText(val)) {
    return String(val)
  }
  const json = jsonBody(val)
  return 'string' === typeof json ? json : ''
}


// The first value in an argument with no text: an item goes out by its own, what is deeper as JSON.
function textless(val: any, path: string[], whole = true): Formless | undefined {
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
function simpleItems(val: any): any[] {
  const given = (item: any) => null != item
  if (hasText(val)) {
    return [val]
  }
  return ismap(val) ? itemsOf(val).filter(([, item]: [string, any]) => given(item)).flat() :
    (islist(val) ? val : [val]).filter(given)
}


function headerText(name: string, val: any): string {
  return simpleItems(val).map((item) => wireText(item))
    .join('cookie' === name.toLowerCase() ? '; ' : ',')
}


// A raw request's arguments as the pipeline reads them: its headers, query and
// params as maps and its path as text, which takes a query given as text. An
// Error names an argument that is none of these.
function directArgs(given: any): any {
  if (given instanceof Error) {
    return given
  }
  const args = null == given ? {} : holdsNames(given) ? mapOf([...given]) : given
  if ('object' !== typeof args || Array.isArray(args) || isOpaque(args)) {
    return new Error('raw request: takes a map of arguments, got ' + kindOf(args))
  }

  const text = 'string' === typeof args.query ? args.query.replace(/^[?&]/, '') : ''
  const out: any = { ...args, path: withQuery(String(args.path ?? ''), text) }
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
function partUrl(url: string): string[] {
  return (/^([^?#]*)(\??[^#]*)(.*)$/s.exec(url) as string[]).slice(1)
}


function withQuery(path: string, text: string): string {
  if ('' === text) {
    return path
  }
  const [route, query, fragment] = partUrl(path)
  return route + query + ('' === query ? '?' : /[?&]$/.test(query) ? '' : '&') + text + fragment
}


// A body's JSON text, with every digit of a bigint. An Error names the first
// value JSON has no form for, below the path.
function jsonBody(body: any, path: string[] = [], file = false): string | Error {
  const walk = newWalk()
  const val = plainIn(body, walk)
  let at = unwritten(val) ? { path, kind: kindOf(val) } :
    file && isFieldless(body) ? { path, kind: classOf(body) } : undefined
  try {
    if (null == at) {
      return (walk.own ? JSON.stringify(val) : JSON.stringify(val, jsonForm)) ?? 'null'
    }
  }
  catch (err: any) {
    at = formless(val, path)
    if (null == at) {
      return err
    }
  }
  const where = 0 === at.path.length ? '' : ' of "' + at.path.join('.') + '"'
  return new Error('request body: the value' + where + ' has no JSON form (' + at.kind + ')')
}


// An array of numbers is a list. One of bytes keeps the form JSON.stringify
// gives it. A file source describes itself to a log, but is no part of a body.
function jsonForm(this: any, key: string, val: any): any {
  if (LOOP === val || isSource(this[key]) || isOpaque(this[key])) {
    throw new TypeError(kindOf(this[key]))
  }
  if (ArrayBuffer.isView(val) && !BYTES.includes(kindOf(val))) {
    return Array.from(val as any)
  }
  return 'bigint' === typeof val && writesDigits() ? (JSON as any).rawJSON(String(val)) : val
}


function writesDigits(): boolean {
  return 'function' === typeof (JSON as any).rawJSON
}


// A form's fields, with a list's items by their own text and any other list or map as JSON,
// but as it is in a field of `deep`. An Error names the first value JSON has no form for:
// a function is one in place of a file, and in any other field is left out.
function formData(data: any, deep: string[], files = false): any {
  const out: Record<string, any> = {}
  for (const name of ismap(data) ? Object.keys(data) : []) {
    const listed = islist(data[name])
    const items = (listed ? data[name] : [data[name]]).map((item: any, at: number) => {
      if (unwritten(item) && !files) {
        return undefined
      }
      if (!(isnode(item) || unwritten(item)) || isRawValue(item) || isSource(item)) {
        return item
      }
      const text = jsonBody(item, listed ? [name, String(at)] : [name], files)
      return deep.includes(name) && 'string' === typeof text ? bodyForm(item) : text
    })
    const refused = items.find((item: any) => item instanceof Error)
    if (null != refused) {
      return refused
    }
    put(out, name, listed ? items : items[0])
  }
  return out
}


function unwritten(val: any): boolean {
  return 'function' === typeof val || 'symbol' === typeof val
}


function formless(val: any, path: string[], strict = false): Formless | undefined {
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


export {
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
