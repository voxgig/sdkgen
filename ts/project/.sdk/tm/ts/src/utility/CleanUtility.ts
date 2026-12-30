
import { Context } from '../types'
import { OPTION, OPTSPEC } from '../Schema'

import { RAW_BODY, headerValue, isBinaryResponse, isStream } from './MediaUtility'
import { getpath } from './StructUtility'


// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.

const MAXDEPTH = 32
const CIRCULAR = '[circular]'

// The key of what stands in for a body of bytes; its value is the kind.
const BINARY = 'binary$'

// An escape that can hide what a JSON string says from a search of the text.
const ESCAPED = /\\["/u]/

// An escape that the end of a text cuts short.
const CUT = /\\(u[0-9a-f]{0,3})?$/i

// Where a URL begins in a text, as it stands or encoded, and what none holds.
const URL_START = /https?(?::\/\/|%3A%2F%2F)|aHR0c(?:HM6Ly|DovL)/gi
const URL_END = /[\s"<>\\]|$/


type CleanConfig = {
  active: boolean
  keys: string[]
  values: string[]
  mask: string
  hint: number
  min: number
  links?: Links
}


// The links that a call holds, in every form each travels in, and their lengths.
type Links = {
  held: Set<string>
  spans: number[]
}


// A live body of this call that is bytes, and its type. A response read as
// text does not say how many bytes it was, so it is not sized.
type BinaryBody = {
  live: any[]
  type?: string
  sized: boolean
}


function normkey(key: any): string {
  return String(key).toLowerCase().replace(/[-_]/g, '')
}


// The names a list of keys gives, each as a key is compared.
function cleanKeys(keys: any): string[] {
  return cleanValues(keys).map(normkey).filter((k: string) => '' !== k)
}


function cleanValues(values: any): string[] {
  return Array.isArray(values) ? values.filter((v: any) => 'string' === typeof v) : []
}


function count(val: any, dflt: number): number {
  return Number.isInteger(val) && 0 <= val ? val : dflt
}


// Each clean setting's default: the table's where the spec holds a type, else the spec's.
function cleanDefaults(): Record<string, any> {
  return Object.fromEntries(['active', 'keys', 'values', 'mask', 'hint', 'min'].map((key) => {
    const entry = OPTION['clean.' + key]
    return [key, undefined !== entry?.default ? entry.default :
      getpath(OPTSPEC, entry?.path ?? 'clean.' + key)]
  }))
}


// A context without options (makeError accepts a bare one) still masks by
// the defaults.
function cleanConfig(ctx?: Partial<Context>): CleanConfig {
  const derived = ctx?.cleancfg
  if (null != derived) {
    return derived
  }
  return makeCleanConfig(cleanDefaults())
}


// The client's registry, and what this call alone masks beside it.
function callConfig(ctx?: Partial<Context>): CleanConfig {
  const cfg = cleanConfig(ctx)
  const own = ctx?.out?.clean
  const links = callLinks(ctx, cfg.min)
  return null == own && null == links ? cfg :
    { ...cfg, values: longestFirst([...cfg.values, ...own || []]), links }
}


// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
function callLinks(ctx: Partial<Context> | undefined, min: number): Links | undefined {
  const paths: any = ctx?.config?.entity?.[ctx.entity?.name]?.links
  if (!Array.isArray(paths)) {
    return undefined
  }

  const held = new Set<string>()
  const add = (link: any) => {
    if ('string' === typeof link && min <= link.length && /[/?]/.test(link)) {
      forms(link).forEach((form) => held.add(form))
    }
  }

  const fields: string[][] = []
  for (const path of paths) {
    if (path.startsWith('header:')) add(headerValue(ctx!.response?.headers, path.slice(7).toLowerCase()))
    else fields.push(path.split('.'))
  }

  // The set grows as it is walked, and takes each value once.
  const { body, resdata, text }: any = ctx!.result || {}
  const nodes = new Set<any>([ctx!.entity._data, ctx!.reqdata, body,
    ...(Array.isArray(resdata) ? resdata : [resdata]).map((record: any) => record?._data ?? record)])
  for (const node of nodes) {
    if (isMap(node)) fields.forEach((path) => add(path.reduce((at: any, name) => at?.[name], node)))
    else if (!Array.isArray(node)) continue
    for (const sub of Object.values(node)) {
      if (null != sub && 'object' === typeof sub) nodes.add(sub)
    }
  }

  // An event stream, or an answer that did not parse, has its fields there alone.
  if ('string' === typeof text) {
    fields.forEach((path) => fieldTexts(text, path[path.length - 1]).forEach(add))
  }

  return 0 === held.size ? undefined :
    { held, spans: [...new Set([...held].map((form) => form.length))].sort((a, b) => b - a) }
}


function isMap(val: any): boolean {
  const proto = null == val || 'object' !== typeof val ? undefined : Object.getPrototypeOf(val)
  return null === proto || 'Object' === proto?.constructor?.name
}


function makeCleanConfig(cleanopts: any): CleanConfig {
  const opts = cleanopts || {}
  return {
    active: false !== opts.active,
    keys: cleanKeys(opts.keys),
    values: [],
    mask: 'string' === typeof opts.mask ? opts.mask : '[redacted]',
    hint: count(opts.hint, 0),
    min: Math.max(1, count(opts.min, 4)),
  }
}


// The encoded forms a value travels in.
function forms(value: string): string[] {
  const out = [value]
  const add = (s: string) => { if ('' !== s && !out.includes(s)) out.push(s) }
  try { add(Buffer.from(value, 'utf8').toString('base64')) } catch (_e) { }
  try { add(encodeURIComponent(value)) } catch (_e) { }
  try { add(JSON.stringify(value).slice(1, -1)) } catch (_e) { }
  return out
}


// Longest first, so a prefix of one value cannot break another.
function longestFirst(values: string[]): string[] {
  return values.sort((a, b) => b.length - a.length)
}


function register(values: string[], min: number, value: any): void {
  if ('string' !== typeof value || value.length < min) {
    return
  }
  const held = values.length
  for (const form of forms(value)) {
    if (form.length >= min && !values.includes(form)) {
      values.push(form)
    }
  }
  if (held < values.length) {
    longestFirst(values)
  }
}


function cleanAdd(ctx: Partial<Context>, value: any): void {
  const cfg = cleanConfig(ctx)
  register(cfg.values, cfg.min, value)
}


// For a value that is a secret of this call alone, which ends with it: a
// client that kept each would hold and search more with every download.
function cleanAddCall(ctx: Partial<Context>, value: any): void {
  const cfg = cleanConfig(ctx)
  register(null == ctx.out ? cfg.values : ctx.out.clean ??= [], cfg.min, value)
}


function maskValue(cfg: CleanConfig, value: string): string {
  if (0 < cfg.hint && value.length > 2 * cfg.hint) {
    return cfg.mask + value.slice(-cfg.hint)
  }
  return cfg.mask
}


function cleanString(cfg: CleanConfig, text: string): string {
  // The links first: a value masked inside one would hide it from its search.
  let out = cleanLinks(cfg, text)
  for (const value of cfg.values) {
    if (out.includes(value)) {
      out = out.split(value).join(maskValue(cfg, value))
    }
  }
  return cleanFields(cfg, out)
}


// Each URL of a text is looked up, not each of many links searched for: whole,
// then by every length a link has, as what follows one may be a URL's too.
function cleanLinks(cfg: CleanConfig, text: string): string {
  if (null == cfg.links) {
    return text
  }
  const { held, spans } = cfg.links
  if (held.has(text)) {
    return maskValue(cfg, text)
  }
  let out = ''
  let kept = 0
  for (const { index } of text.matchAll(URL_START)) {
    if (index < kept) continue
    const rest = text.slice(index)
    const url = rest.slice(0, rest.search(URL_END))
    const span = held.has(url) ? url.length :
      spans.find((n) => n < url.length && held.has(url.slice(0, n)))
    if (undefined !== span) {
      out += text.slice(kept, index) + maskValue(cfg, url.slice(0, span))
      kept = index + span
    }
  }
  return 0 === kept ? text : out + text.slice(kept)
}


// JSON inside a text: a value under a sensitive name is masked where it
// stands, as the same field of a structure is, and the rest of the text stays
// as it was written. A text that is cut short is read to where it ends.
function cleanFields(cfg: CleanConfig, text: string): string {
  const named = new Map<string, boolean>()
  let out = ''
  let kept = 0
  let next = 0
  for (let at; -1 < (at = text.indexOf('"', next));) {
    next = stringEnd(text, at)
    const token = text.slice(at, next)
    const from = fieldValue(text, next)
    let secret = -1 === from ? false : named.get(token)
    if (undefined === secret) {
      secret = sensitiveKey(cfg, unquote(token))
      named.set(token, secret)
    }
    let clear: string | undefined
    if (secret) {
      at = from
      next = valueEnd(text, from)
      const value = text.slice(from, next)
      if ('' !== value && 'null' !== value) {
        const held = unquote(value)
        clear = undefined === held ? cfg.mask : maskValue(cfg, held)
      }
    }
    else if (true === cfg.links?.held.has(between(token))) {
      // A link without a host is told by standing alone.
      clear = maskValue(cfg, between(token))
    }
    else if (-1 === from) {
      const held = ESCAPED.test(token) ? unquoteCut(token) : undefined
      if (undefined === held) {
        // Its last quote may be the first of the next string: a text need not
        // begin where a string does.
        next = Math.max(at + 1, next - 1)
      }
      else {
        clear = cleanString(cfg, held)
        if (held === clear) clear = undefined
      }
    }
    if (undefined !== clear) {
      out += text.slice(kept, at) + JSON.stringify(clear)
      kept = next
    }
  }
  return 0 === kept ? text : out + text.slice(kept)
}


// Where the value of a JSON field begins, for a name that ends at `end`; -1
// where no value follows it.
function fieldValue(text: string, end: number): number {
  const colon = pastSpace(text, end)
  return ':' === text[colon] ? pastSpace(text, colon + 1) : -1
}


// What a text states, as JSON does, for each field of a name.
function fieldTexts(text: string, name: string): (string | undefined)[] {
  const token = JSON.stringify(name)
  const out: (string | undefined)[] = []
  for (let at = -1; -1 < (at = text.indexOf(token, at + 1));) {
    const from = fieldValue(text, at + token.length)
    if (-1 < from && '"' === text[from]) {
      out.push(unquoteCut(text.slice(from, stringEnd(text, from))))
    }
  }
  return out
}


function pastSpace(text: string, at: number): number {
  while (at < text.length && text.charCodeAt(at) <= 32) at++
  return at
}


// Past the JSON string that begins at `at`.
function stringEnd(text: string, at: number): number {
  for (let i = at + 1; i < text.length; i++) {
    const c = text.charCodeAt(i)
    if (92 === c) i++
    else if (34 === c) return i + 1
  }
  return text.length
}


// Past the JSON value that begins at `at`, a list or a map whole.
function valueEnd(text: string, at: number): number {
  let depth = 0
  for (let i = at; i < text.length; i++) {
    const c = text[i]
    if ('"' === c) {
      i = stringEnd(text, i) - 1
      if (0 === depth) return i + 1
    }
    else if ('{' === c || '[' === c) depth++
    else if ('}' === c || ']' === c) {
      if (0 === depth) return i
      if (0 === --depth) return i + 1
    }
    else if (0 === depth && (',' === c || c <= ' ')) return i
  }
  return text.length
}


// What a JSON string says; undefined where the text is no whole one.
function unquote(token: string): string | undefined {
  if (token.includes('\\')) {
    try { return JSON.parse(token) } catch (_e) { return undefined }
  }
  return 1 < token.length && token.startsWith('"') && token.endsWith('"') ? token.slice(1, -1) : undefined
}


// What stands between a string's quotes, the last of which a cut text lacks.
function between(token: string): string {
  return token.slice(1, 1 < token.length && token.endsWith('"') ? -1 : undefined)
}


// As unquote, for a string that may run past the end of its text.
function unquoteCut(token: string): string | undefined {
  return unquote(token) ?? unquote(token + '"') ?? unquote(token.replace(CUT, '') + '"')
}


function sensitiveKey(cfg: CleanConfig, key: any): boolean {
  if (null == key || 'number' === typeof key) {
    return false
  }
  const nk = normkey(key)
  for (const k of cfg.keys) {
    if (nk.includes(k)) {
      return true
    }
  }
  return false
}


// A string sent as a body goes as UTF-8.
function utf8Length(text: string): number {
  return 'undefined' !== typeof Buffer ? Buffer.byteLength(text, 'utf8') :
    new TextEncoder().encode(text).length
}


// The request body of a point the model marks binary, and a response body
// that is bytes. A string shorter than the registry accepts is not told
// from ordinary text.
function binaryBodies(ctx: Partial<Context>, cfg: CleanConfig): BinaryBody[] {
  const known = (v: any) => null != v && ('string' !== typeof v || cfg.min <= v.length)
  const bodies: BinaryBody[] = []

  const body = ctx?.point?.body
  if ('raw' === body?.kind && true === body.binary) {
    const raw = ctx.sources?.[RAW_BODY] ?? ctx.reqdata?.[RAW_BODY]
    bodies.push({
      live: [ctx.spec?.body, raw, raw?.data].filter(known),
      type: 'string' === typeof body.media ? body.media : undefined,
      sized: true,
    })
  }

  // An encoded multipart body, and a form body that carries a file.
  const files = Array.isArray(body?.fields) && body.fields.some((f: any) => true === f?.binary)
  if ('multipart' === body?.kind || ('form' === body?.kind && files)) {
    bodies.push({
      live: [ctx.spec?.body].filter(known),
      type: headerValue(ctx.spec?.headers, 'content-type') || undefined,
      sized: true,
    })
  }

  const response = ctx?.response
  const type = headerValue(response?.headers, 'content-type')
  if (null != response && isBinaryResponse(ctx.point, type)) {
    bodies.push({ live: [response.body, ctx.result?.text].filter(known), type: '' === type ? undefined : type, sized: false })
  }

  return bodies.filter((bin: BinaryBody) => 0 < bin.live.length)
}


// Bytes are described, never copied (ADR-006): the kind, and the size and
// media type where they are known. A string is bytes only as a live body.
function describeBinary(val: any, bins: BinaryBody[]): any {
  const bin = bins.find((b: BinaryBody) => b.live.includes(val))
  let desc: any = undefined

  if ('string' === typeof val) {
    if (null != bin) {
      desc = bin.sized ? { [BINARY]: 'bytes', size: utf8Length(val) } : { [BINARY]: 'bytes' }
    }
  }
  else if (val instanceof ArrayBuffer || ArrayBuffer.isView(val) ||
    ('undefined' !== typeof SharedArrayBuffer && val instanceof SharedArrayBuffer)) {
    desc = { [BINARY]: 'bytes', size: val.byteLength }
  }
  else if ('undefined' !== typeof Blob && val instanceof Blob) {
    desc = { [BINARY]: 'bytes', size: val.size }
    if ('' !== val.type) {
      desc.type = val.type
    }
  }
  else if (isStream(val)) {
    desc = { [BINARY]: 'stream' }
  }

  if (null != desc && null == desc.type && null != bin?.type) {
    desc.type = bin.type
  }

  return desc
}


// A masked plain-data copy: toJSON honoured, functions dropped, cycles cut,
// and nothing shared with the live value, whose spec must stay raw.
function snapshot(
  cfg: CleanConfig, bin: BinaryBody[], val: any, key: any, depth: number, seen: any[]
): any {
  if (null == val) {
    return val
  }

  const t = typeof val

  if ('string' === t) {
    if (sensitiveKey(cfg, key)) {
      return maskValue(cfg, val)
    }
    return describeBinary(val, bin) ?? cleanString(cfg, val)
  }

  if ('function' === t) {
    return undefined
  }

  if ('object' !== t) {
    return sensitiveKey(cfg, key) ? cfg.mask : val
  }

  if (MAXDEPTH <= depth || seen.includes(val)) {
    return CIRCULAR
  }

  if (sensitiveKey(cfg, key)) {
    return cfg.mask
  }

  const desc = describeBinary(val, bin)
  if (undefined !== desc) {
    return desc
  }

  seen.push(val)
  try {
    if (Array.isArray(val)) {
      const out: any[] = []
      for (let i = 0; i < val.length; i++) {
        out.push(snapshot(cfg, bin, val[i], i, depth + 1, seen))
      }
      return out
    }

    if (val instanceof Error) {
      const out: any = {
        message: cleanString(cfg, String(val.message)),
        stack: cleanString(cfg, String(val.stack || '')),
      }
      for (const k of Object.keys(val)) {
        const v = snapshot(cfg, bin, (val as any)[k], k, depth + 1, seen)
        if (undefined !== v) out[k] = v
      }
      return out
    }

    if ('function' === typeof (val as any).toJSON) {
      const json = (val as any).toJSON()
      return json === val ? plain(cfg, bin, val, depth, seen) :
        snapshot(cfg, bin, json, key, depth + 1, seen)
    }

    return plain(cfg, bin, val, depth, seen)
  }
  finally {
    seen.pop()
  }
}


function plain(
  cfg: CleanConfig, bin: BinaryBody[], val: any, depth: number, seen: any[]
): any {
  const out: any = {}
  for (const k of Object.keys(val)) {
    const v = snapshot(cfg, bin, val[k], k, depth + 1, seen)
    if (undefined !== v) out[cleanName(cfg, out, k)] = v
  }
  return out
}


// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
function cleanName(cfg: CleanConfig, out: any, key: string): string {
  const name = cleanString(cfg, key)
  if (name === key || !Object.prototype.hasOwnProperty.call(out, name)) {
    return name
  }
  let i = 1
  while (Object.prototype.hasOwnProperty.call(out, name + '#' + i)) i++
  return name + '#' + i
}


// An Error is cleaned in place, since it is about to be thrown.
function clean(ctx: Partial<Context>, val: any): any {
  if (false === cleanConfig(ctx).active) {
    return val
  }

  const cfg = callConfig(ctx)

  if ('string' === typeof val) {
    return cleanString(cfg, val)
  }

  const bin = binaryBodies(ctx, cfg)

  if (val instanceof Error) {
    setMessage(val, cleanString(cfg, String(val.message)))
    if ('string' === typeof val.stack) {
      val.stack = cleanString(cfg, val.stack)
    }
    for (const k of Object.keys(val)) {
      let v = (val as any)[k]
      if ('string' === typeof v) {
        v = sensitiveKey(cfg, k) ? maskValue(cfg, v) : cleanString(cfg, v)
      }
      else if (null != v && 'object' === typeof v) {
        v = snapshot(cfg, bin, v, k, 1, [])
      }
      const name = cleanString(cfg, k)
      if (name !== k) {
        delete (val as any)[k]
      }
      (val as any)[name === k ? k : cleanName(cfg, val, k)] = v
    }
    return val
  }

  return snapshot(cfg, bin, val, undefined, 0, [])
}


// Assigned where assignment works. A DOMException's message is an inherited
// getter with no setter, which strict code cannot assign, so it is defined
// on the instance; an own message that can be neither is left as it is.
function setMessage(err: any, text: string): void {
  let owner = err
  let desc = Object.getOwnPropertyDescriptor(owner, 'message')
  while (null == desc && null != (owner = Object.getPrototypeOf(owner))) {
    desc = Object.getOwnPropertyDescriptor(owner, 'message')
  }
  if (null == desc || desc.writable || null != desc.set) {
    err.message = text
  }
  else if (owner !== err || desc.configurable) {
    Object.defineProperty(err, 'message', {
      value: text,
      writable: true,
      enumerable: owner === err && !!desc.enumerable,
      configurable: true,
    })
  }
}


function cleanKey(ctx: Partial<Context>, key: any): boolean {
  return sensitiveKey(cleanConfig(ctx), key)
}


// Whether a named value is a secret: by its name, or since clean would mask
// what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
function cleanSecret(ctx: Partial<Context>, key: any, value: any): boolean {
  const cfg = callConfig(ctx)
  return sensitiveKey(cfg, key) || ('string' === typeof value && value !== cleanString(cfg, value))
}


// Every scalar under a sensitive name, at any depth and of any shape: a
// credential mistyped as an object or a number is still a credential, and
// the validation error that rejects it quotes it.
function cleanAddSensitive(
  ctx: Partial<Context>, val: any, under = false, depth = 0, seen: any[] = [], parent?: string
): void {
  if (null == val || MAXDEPTH <= depth) {
    return
  }
  const t = typeof val
  if ('string' === t || 'number' === t || 'bigint' === t) {
    if (under) cleanAdd(ctx, String(val))
    return
  }
  if ('object' !== t || seen.includes(val)) {
    return
  }
  seen.push(val)
  // The keys under `feature` name features, not fields: `secrets` is no secret.
  const named = !(1 === depth && 'feature' === parent)
  for (const k of Object.keys(val)) {
    cleanAddSensitive(ctx, val[k], under || (named && cleanKey(ctx, k)), depth + 1, seen, k)
  }
}


export {
  clean,
  cleanAdd,
  cleanAddCall,
  cleanAddSensitive,
  cleanDefaults,
  cleanKey,
  cleanSecret,
  cleanValues,
  makeCleanConfig,
  setMessage,
}
