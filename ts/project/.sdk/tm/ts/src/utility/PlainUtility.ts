
import { isSource } from './BinaryUtility'
import { partUrl } from './MakeUrlUtility'
import { isForm, isRawValue } from './MediaUtility'


const BOXED = ['String', 'Number', 'Boolean', 'BigInt']
const BYTES = ['Uint8Array', 'Uint8ClampedArray', 'DataView']


// What a program passes, as the values JSON has: a Map as a map, a Set or
// another iterable as a list, an object with a toJSON as what that gives. The
// same value where nothing in it changes, and one JSON has no form for stays.
function plain(val: any): any {
  return plainIn(val, [])
}


function plainIn(val: any, above: any[]): any {
  if ('bigint' === typeof val && 'function' !== typeof (val as any).toJSON) {
    return Number.isSafeInteger(Number(val)) ? Number(val) : val
  }
  if (null == val || 'object' !== typeof val || above.includes(val) ||
    isRawValue(val) || isSource(val)) {
    return val
  }

  const within = above.concat([val])
  if (BOXED.includes(kindOf(val))) {
    return plainIn(val.valueOf(), within)
  }
  if ('function' === typeof val.toJSON) {
    const json = val.toJSON('')
    if (val !== json) {
      return plainIn(json, within)
    }
  }
  if (holdsNames(val)) {
    return plainIn(mapOf([...val]), within)
  }
  if (iterates(val)) {
    return plainIn([...val], within)
  }

  let out: any = undefined
  for (const key of Object.keys(val)) {
    const item = plainIn(val[key], within)
    if (!Object.is(item, val[key])) {
      out = out ?? (Array.isArray(val) ? val.slice() : { ...val })
      put(out, key, item)
    }
  }
  return out ?? val
}


function kindOf(val: any): string {
  return Object.prototype.toString.call(val).slice(8, -1)
}


// An object of no keys of its own that gives items.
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
    return plain(val)
  }
  return list.every((pair) => Array.isArray(pair) && 2 === pair.length) ?
    plain(mapOf(list)) : undefined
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
  const val = plain(body)
  try {
    return JSON.stringify(val, jsonForm) ?? 'null'
  }
  catch (err: any) {
    const at = formless(val, [], [])
    return null == at ? err : new Error('request body: the value of "' + at.path.join('.') +
      '" has no JSON form (' + at.kind + ')')
  }
}


// An array of numbers is a list. One of bytes keeps the form JSON.stringify gives it.
function jsonForm(_key: string, val: any): any {
  if (ArrayBuffer.isView(val) && !BYTES.includes(kindOf(val))) {
    return Array.from(val as any)
  }
  const raw = (JSON as any).rawJSON
  return 'bigint' === typeof val && 'function' === typeof raw ? raw(String(val)) : val
}


function formless(val: any, path: string[], above: any[]): { path: string[], kind: string } | undefined {
  if ('bigint' === typeof val || above.includes(val)) {
    return { path, kind: 'bigint' === typeof val ? 'BigInt' : 'a circular reference' }
  }
  for (const key of null != val && 'object' === typeof val ? Object.keys(val) : []) {
    const found = formless(val[key], path.concat([key]), above.concat([val]))
    if (null != found) {
      return found
    }
  }
  return undefined
}


export {
  directArgs,
  jsonBody,
  nameMap,
  plain,
}
