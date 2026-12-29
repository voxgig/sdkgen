
import { isSource } from './BinaryUtility'
import { hasText, partUrl, simpleItems } from './MakeUrlUtility'
import { isForm, isRawValue } from './MediaUtility'
import { isnode, stringify } from './StructUtility'


const BOXED = ['String', 'Number', 'Boolean', 'BigInt']
const BYTES = ['Uint8Array', 'Uint8ClampedArray', 'DataView']

// Stands where a value holds itself, so that no later walk runs on and on.
class Loop { }
const LOOP = new Loop()

// The forms of one value by the name it stands under, which a toJSON is given.
class Named extends Map<string, any> { }


type OwnText = (val: any) => any
type Walk = { forms: Map<any, any>, loops: number, own: boolean, text?: OwnText, root?: any }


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
function queryForm(val: any): any {
  return plainIn(val, newWalk((own) => {
    const form = bodyForm(own)
    return isnode(form) ? form : String(own)
  }, val))
}


// A value as the server that gets it in a URL reads it.
function sentForm(val: any, root?: any): any {
  return plainIn(val, newWalk(String, root))
}


function bodyForm(val: any): any {
  return plainIn(val, newWalk())
}


// The forms hold what a walk has reached: the loop until a form is known, and
// from then on where that form holds a loop, so what the walk gives never
// outgrows what it was given. It is JSON's own until the walk leaves a value
// that JSON.stringify would not write as jsonBody does.
function newWalk(text?: OwnText, root?: any): Walk {
  return { forms: new Map([[LOOP, LOOP]]), loops: 0, own: true, text, root }
}


function plainIn(val: any, walk: Walk, name: string = ''): any {
  if (settled(val)) {
    return val
  }
  if ('bigint' === typeof val && 'function' !== typeof (val as any).toJSON &&
    Number.isSafeInteger(Number(val))) {
    return Number(val)
  }
  if ('object' !== typeof val || isRawValue(val) || isSource(val)) {
    walk.own = false
    return val
  }
  const met = walk.forms.get(val)
  if (LOOP === met) {
    walk.loops++
    walk.own = false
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


// An entity's own JSON names the entity too, which no API declares.
function jsonOf(val: any, name: string): any {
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
  if (null == val || 'object' !== typeof val || isRawValue(val)) {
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


function wireText(val: any): string {
  return 'object' !== typeof val || hasText(val) ? String(val) : stringify(val)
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
  if ('object' !== typeof args || Array.isArray(args)) {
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


function withQuery(path: string, text: string): string {
  if ('' === text) {
    return path
  }
  const [route, query, fragment] = partUrl(path)
  return route + query + ('' === query ? '?' : /[?&]$/.test(query) ? '' : '&') + text + fragment
}


// A body's JSON text, with every digit of a bigint. An Error names the first
// value JSON has no form for.
function jsonBody(body: any): string | Error {
  const walk = newWalk()
  const val = plainIn(body, walk)
  try {
    return (walk.own ? JSON.stringify(val) : JSON.stringify(val, jsonForm)) ?? 'null'
  }
  catch (err: any) {
    const at = formless(val, [])
    if (null == at) {
      return err
    }
    const where = 0 === at.path.length ? '' : ' of "' + at.path.join('.') + '"'
    return new Error('request body: the value' + where + ' has no JSON form (' + at.kind + ')')
  }
}


// An array of numbers is a list. One of bytes keeps the form JSON.stringify
// gives it. A file source describes itself to a log, but is no part of a body.
function jsonForm(this: any, key: string, val: any): any {
  if (LOOP === val || isSource(this[key])) {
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


function formless(val: any, path: string[]): { path: string[], kind: string } | undefined {
  const kind = LOOP === val ? 'a circular reference' :
    isSource(val) ? kindOf(val).replace('Object', 'BinarySource') :
      'bigint' === typeof val && !writesDigits() ? 'BigInt' : undefined
  if (null != kind) {
    return { path, kind }
  }
  for (const key of null != val && 'object' === typeof val ? Object.keys(val) : []) {
    const found = formless(val[key], path.concat([key]))
    if (null != found) {
      return found
    }
  }
  return undefined
}


export {
  bodyForm,
  directArgs,
  headerMap,
  headerText,
  jsonBody,
  nameMap,
  plain,
  plainRecord,
  queryForm,
  sentForm,
  wireText,
}
