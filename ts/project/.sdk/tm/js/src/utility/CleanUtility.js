
const { OPTION, OPTSPEC } = require('../Schema')

const { RAW_BODY, headerValue, isBinaryResponse, isStream } = require('./MediaUtility')
const { getpath } = require('./StructUtility')

/** @typedef {{ live: any[], type?: string, sized: boolean }} BinaryBody */
// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, and the ones
// that name no host, which are told by standing alone.
/** @typedef {{ urls: string[], inner: number[], alone: Set<string> }} Links */
/** @typedef {{ active: boolean, keys: string[], values: string[], mask: string, hint: number, min: number, links?: Links }} CleanConfig */
/** @typedef {{ from: number, to: number, clear: string }} Span */
/** @typedef {InstanceType<typeof import('../types').Context>} Context */


// Everything that leaves the pipeline passes through clean: the error, the
// explain record, the serialised context, and whatever a feature emits.
// Two layers: every registered secret VALUE (and its encoded forms) is
// replaced wherever it appears in a string, and every value under a
// sensitive KEY name is masked whatever it holds. Inside the pipeline data
// stays raw, so a hook can still read the header it must add to.

const MAXDEPTH = 32
const CIRCULAR = '[circular]'

// The key of what stands in for a body of bytes; its value is the kind.
const BINARY = 'binary$'

// An escape that can hide what a JSON string says from a search of the text.
const ESCAPED = /\\["/u\\]/

// An escape that the end of a text cuts short.
const CUT = /\\(u[0-9a-f]{0,3})?$/i

// Where a URL begins in a text, its scheme in any case: as it stands, percent-encoded or in base64.
const URL_START = /https?(?::\/\/|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)/gi

// The search of a text for held links stays linear while no link holds more URLs than this.
const MOST_URLS = 8

// How many JSON strings deep a text is searched: each doubles the backslashes of what it holds.
const MAXNEST = 8


/**
 * @param {any} key
 * @returns {string}
 */
function normkey(key) {
  return String(key).toLowerCase().replace(/[-_]/g, '')
}


// The names a list of keys gives, each as a key is compared.
/**
 * @param {any} keys
 * @returns {string[]}
 */
function cleanKeys(keys) {
  return cleanValues(keys).map(normkey).filter((k) => '' !== k)
}


/**
 * @param {any} values
 * @returns {string[]}
 */
function cleanValues(values) {
  return Array.isArray(values) ? values.filter((v) => 'string' === typeof v) : []
}


/**
 * @param {any} val
 * @param {number} dflt
 * @returns {number}
 */
function count(val, dflt) {
  return Number.isInteger(val) && 0 <= val ? val : dflt
}


// Each clean setting's default: the table's where the spec holds a type, else the spec's.
/**
 * @returns {Record<string, any>}
 */
function cleanDefaults() {
  return Object.fromEntries(['active', 'keys', 'values', 'mask', 'hint', 'min'].map((key) => {
    const entry = OPTION['clean.' + key]
    return [key, undefined !== entry?.default ? entry.default :
      getpath(OPTSPEC, entry?.path ?? 'clean.' + key)]
  }))
}


// A context without options (makeError accepts a bare one) still masks by
// the defaults.
/**
 * @param {Partial<Context>} [ctx]
 * @returns {CleanConfig}
 */
function cleanConfig(ctx) {
  const derived = ctx?.cleancfg
  if (null != derived) {
    return derived
  }
  return makeCleanConfig(cleanDefaults())
}


// The client's registry, and what this call alone masks beside it.
/**
 * @param {Partial<Context>} [ctx]
 * @returns {CleanConfig}
 */
function callConfig(ctx) {
  const cfg = cleanConfig(ctx)
  const own = ctx?.out?.clean
  const links = callLinks(ctx, cfg.min)
  return null == own && null == links ? cfg :
    { ...cfg, values: longestFirst([...cfg.values, ...own || []]), links }
}


// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
/**
 * @param {any} ctx
 * @param {number} min
 * @returns {Links | undefined}
 */
function callLinks(ctx, min) {
  const paths = ctx?.config?.entity?.[ctx.entity?.name]?.links
  if (!Array.isArray(paths)) {
    return undefined
  }

  /** @type {Set<string>} */
  const held = new Set()
  /** @type {Set<string>} */
  const alone = new Set()
  const add = (/** @type {any} */ link) => {
    if ('string' === typeof link && min <= link.length && /[/?]/.test(link)) {
      forms(link).forEach((form) => (0 === form.search(URL_START) &&
        (form.match(URL_START) || []).length <= MOST_URLS ? held : alone).add(form))
    }
  }

  /** @type {string[][]} */
  const fields = []
  for (const path of paths) {
    if (path.startsWith('header:')) add(headerValue(ctx.response?.headers, path.slice(7).toLowerCase()))
    else fields.push(path.split('.'))
  }

  // An answer already read has its text on the response before a result is made.
  const { point, response } = ctx
  const read = isBinaryResponse(point, headerValue(response?.headers, 'content-type')) ? undefined : response?.body
  const { body, resdata, text = read } = ctx.result || {}

  // The set grows as it is walked, and takes each value once.
  const nodes = new Set([ctx.entity._data, ctx.reqdata, body,
    ...(Array.isArray(resdata) ? resdata : [resdata]).map((record) => record?._data ?? record)])
  for (const node of nodes) {
    if (isMap(node)) fields.forEach((path) => add(path.reduce((at, name) => at?.[name], node)))
    else if (!Array.isArray(node)) continue
    for (const sub of Object.values(node)) {
      if (null != sub && 'object' === typeof sub) nodes.add(sub)
    }
  }

  // An event stream, or an answer that did not parse, has its fields there alone.
  if ('string' === typeof text && (null == body || null != body[RAW_BODY])) {
    fieldTexts(text, fields.map((path) => path[path.length - 1])).forEach(add)
  }

  return 0 === held.size + alone.size ? undefined : { ...sortLinks([...held]), alone }
}


/**
 * @param {string[]} urls
 * @returns {{ urls: string[], inner: number[] }}
 */
function sortLinks(urls) {
  /** @type {number[]} */
  const inner = []
  for (const [i, url] of urls.sort().entries()) {
    let at = i - 1
    while (-1 < at && !url.startsWith(urls[at])) at = inner[at]
    inner.push(at)
  }
  return { urls, inner }
}


// The longest URL held that a text begins with. Each one that it does begins
// the last of them sorted before the text as well.
/**
 * @param {Links} links
 * @param {string} text
 * @returns {string | undefined}
 */
function linkAt({ urls, inner }, text) {
  let at = -1
  for (let end = urls.length; at + 1 < end;) {
    const mid = (at + 1 + end) >> 1
    if (urls[mid] <= text) at = mid
    else end = mid
  }
  const last = urls[at] ?? ''
  let same = 0
  while (same < last.length && last[same] === text[same]) same++
  while (-1 < at && same < urls[at].length) at = inner[at]
  return urls[at]
}


/**
 * @param {any} val
 * @returns {boolean}
 */
function isMap(val) {
  const proto = null == val || 'object' !== typeof val ? undefined : Object.getPrototypeOf(val)
  return null === proto || 'Object' === proto?.constructor?.name
}


/**
 * @param {any} cleanopts
 * @returns {CleanConfig}
 */
function makeCleanConfig(cleanopts) {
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


// The encoded forms a value travels in: Basic and Bearer both carry base64,
// a query credential is percent-encoded, and a JSON dump escapes it.
/**
 * @param {string} value
 * @returns {string[]}
 */
function forms(value) {
  const out = [value]
  const add = (/** @type {string} */ s) => { if ('' !== s && !out.includes(s)) out.push(s) }
  try { add(Buffer.from(value, 'utf8').toString('base64')) } catch (_e) { }
  try { add(encodeURIComponent(value)) } catch (_e) { }
  try { add(JSON.stringify(value).slice(1, -1)) } catch (_e) { }
  return out
}


// Longest first, so a prefix of one value cannot break another.
/**
 * @param {string[]} values
 * @returns {string[]}
 */
function longestFirst(values) {
  return values.sort((a, b) => b.length - a.length)
}


// Idempotent; shorter than `min` is not a secret the SDK can mask without
// blanking ordinary text.
/**
 * @param {string[]} values
 * @param {number} min
 * @param {any} value
 * @returns {void}
 */
function register(values, min, value) {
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


/**
 * @param {Partial<Context>} ctx
 * @param {any} value
 * @returns {void}
 */
function cleanAdd(ctx, value) {
  const cfg = cleanConfig(ctx)
  register(cfg.values, cfg.min, value)
}


// For a value that is a secret of this call alone, which ends with it: a
// client that kept each would hold and search more with every download.
/**
 * @param {Partial<Context>} ctx
 * @param {any} value
 * @returns {void}
 */
function cleanAddCall(ctx, value) {
  const cfg = cleanConfig(ctx)
  register(null == ctx.out ? cfg.values : ctx.out.clean ??= [], cfg.min, value)
}


/**
 * @param {CleanConfig} cfg
 * @param {string} value
 * @returns {string}
 */
function maskValue(cfg, value) {
  if (0 < cfg.hint && value.length > 2 * cfg.hint) {
    return cfg.mask + value.slice(-cfg.hint)
  }
  return cfg.mask
}


/**
 * @param {CleanConfig} cfg
 * @param {string} text
 * @param {number} [nest]
 * @returns {string}
 */
function cleanString(cfg, text, nest = 0) {
  if (true === cfg.links?.alone.has(text)) {
    return maskValue(cfg, text)
  }
  const fields = fieldSpans(cfg, text, nest)
  let out = maskSpans(cfg, text, null == cfg.links ? fields : fields.concat(linkSpans(cfg, cfg.links, text)))
  for (const value of cfg.values) {
    if (out.includes(value)) {
      out = out.split(value).join(maskValue(cfg, value))
    }
  }
  return out
}


// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
/**
 * @param {CleanConfig} cfg
 * @param {string} text
 * @param {Span[]} spans
 * @returns {string}
 */
function maskSpans(cfg, text, spans) {
  if (0 === spans.length) {
    return text
  }

  for (const value of cfg.values) {
    for (let from = text.indexOf(value); -1 < from; from = text.indexOf(value, from + value.length)) {
      spans.push({ from, to: from + value.length, clear: maskValue(cfg, value) })
    }
  }

  let out = ''
  /** @type {Span} */
  let last = { from: 0, to: 0, clear: '' }
  for (const span of spans.sort((a, b) => a.from - b.from || b.to - a.to)) {
    if (last.to <= span.from) {
      out += last.clear + text.slice(last.to, span.from)
      last = span
    }
    else if (last.to < span.to) {
      last = { from: last.from, to: span.to, clear: cfg.mask }
    }
  }
  return out + last.clear + text.slice(last.to)
}


/**
 * @param {CleanConfig} cfg
 * @param {Links} links
 * @param {string} text
 * @returns {Span[]}
 */
function linkSpans(cfg, links, text) {
  /** @type {Span[]} */
  const spans = []
  for (let found; null != (found = URL_START.exec(text));) {
    const link = linkAt(links, text.slice(found.index))
    if (undefined !== link) {
      spans.push({ from: found.index, to: found.index + link.length, clear: maskValue(cfg, link) })
    }
  }
  return spans
}


// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
/**
 * @param {CleanConfig} cfg
 * @param {string} text
 * @param {number} nest
 * @returns {Span[]}
 */
function fieldSpans(cfg, text, nest) {
  /** @type {Span[]} */
  const spans = []
  /** @type {Map<string, boolean>} */
  const named = new Map()
  const alone = cfg.links?.alone
  const masked = [0, 0]
  let reading = 0
  for (let at = text.indexOf('"'), next; -1 < at; at = text.indexOf('"', Math.max(at + 1, next - 1))) {
    next = stringEnd(text, at)
    const token = text.slice(at, next)
    const from = fieldValue(text, next)
    if (masked[reading] <= from) {
      let secret = named.get(token)
      if (undefined === secret) {
        secret = sensitiveKey(cfg, unquote(token))
        named.set(token, secret)
      }
      if (secret) {
        const to = masked[reading] = valueEnd(text, from)
        const value = text.slice(from, to)
        if ('' !== value && 'null' !== value) {
          const held = unquote(value)
          spans.push({ from, to, clear: JSON.stringify(undefined === held ? cfg.mask : maskValue(cfg, held)) })
        }
      }
    }
    const held = ESCAPED.test(token) ? unquoteCut(token) : undefined
    const clear = undefined === held ? held : nest < MAXNEST ? cleanString(cfg, held, nest + 1) : cfg.mask
    if (held !== clear) {
      spans.push({ from: at, to: next, clear: JSON.stringify(clear) })
    }
    const link = null == alone ? '' : between(token)
    if (true === alone?.has(link)) {
      spans.push({ from: at + 1, to: at + 1 + link.length, clear: maskValue(cfg, link) })
    }
    reading = 1 - reading
  }
  return spans
}


// Where the value of a JSON field begins, for a name that ends at `end`; -1
// where no value follows it.
/**
 * @param {string} text
 * @param {number} end
 * @returns {number}
 */
function fieldValue(text, end) {
  const colon = pastSpace(text, end)
  return ':' === text[colon] ? pastSpace(text, colon + 1) : -1
}


// What a text states, as JSON does, for each field of these names, however it spells them.
/**
 * @param {string} text
 * @param {(string | undefined)[]} names
 * @returns {(string | undefined)[]}
 */
function fieldTexts(text, names) {
  const out = []
  for (let at = text.indexOf('"'), next; -1 < at; at = text.indexOf('"', Math.max(at + 1, next - 1))) {
    next = stringEnd(text, at)
    const from = fieldValue(text, next)
    if (-1 < from && '"' === text[from] && names.includes(unquote(text.slice(at, next)))) {
      out.push(unquoteCut(text.slice(from, stringEnd(text, from))))
    }
  }
  return out
}


/**
 * @param {string} text
 * @param {number} at
 * @returns {number}
 */
function pastSpace(text, at) {
  while (at < text.length && text.charCodeAt(at) <= 32) at++
  return at
}


// Past the JSON string that begins at `at`.
/**
 * @param {string} text
 * @param {number} at
 * @returns {number}
 */
function stringEnd(text, at) {
  for (let i = at + 1; i < text.length; i++) {
    const c = text.charCodeAt(i)
    if (92 === c) i++
    else if (34 === c) return i + 1
  }
  return text.length
}


// Past the JSON value that begins at `at`, a list or a map whole.
/**
 * @param {string} text
 * @param {number} at
 * @returns {number}
 */
function valueEnd(text, at) {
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
/**
 * @param {string} token
 * @returns {string | undefined}
 */
function unquote(token) {
  if (token.length < 2 || !token.startsWith('"') || !token.endsWith('"')) {
    return undefined
  }
  if (!token.includes('\\')) {
    return token.slice(1, -1)
  }
  try { return JSON.parse(token) } catch (_e) { return undefined }
}


// What stands between a string's quotes, the last of which a cut text lacks.
/**
 * @param {string} token
 * @returns {string}
 */
function between(token) {
  return token.slice(1, 1 < token.length && token.endsWith('"') ? -1 : undefined)
}


// As unquote, for a string that may run past the end of its text.
/**
 * @param {string} token
 * @returns {string | undefined}
 */
function unquoteCut(token) {
  return unquote(token) ?? unquote(token + '"') ?? unquote(token.replace(CUT, '') + '"')
}


/**
 * @param {CleanConfig} cfg
 * @param {any} key
 * @returns {boolean}
 */
function sensitiveKey(cfg, key) {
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
/**
 * @param {string} text
 * @returns {number}
 */
function utf8Length(text) {
  return 'undefined' !== typeof Buffer ? Buffer.byteLength(text, 'utf8') :
    new TextEncoder().encode(text).length
}


// The live bodies of this call that are bytes, each with its type: the
// request body of a point the model marks binary, and a response body that
// is bytes. A response read as text does not say how many bytes it was, so
// it is not sized. A string shorter than the registry accepts is not told
// from ordinary text.
/**
 * @param {Partial<Context>} ctx
 * @param {CleanConfig} cfg
 * @returns {BinaryBody[]}
 */
function binaryBodies(ctx, cfg) {
  const known = (/** @type {any} */ v) => null != v && ('string' !== typeof v || cfg.min <= v.length)
  const bodies = []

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
  const files = Array.isArray(body?.fields) && body.fields.some((/** @type {any} */ f) => true === f?.binary)
  if ('multipart' === body?.kind || ('form' === body?.kind && files)) {
    bodies.push({
      live: [ctx.spec?.body].filter(known),
      type: headerValue(ctx.spec?.headers, 'content-type') || undefined,
      sized: true,
    })
  }

  const response = ctx?.response
  const type = headerValue(response?.headers, 'content-type')
  if (null != response && (untakenLink(ctx) || isBinaryResponse(ctx.point, type))) {
    bodies.push({ live: [response.body, ctx.result && ctx.result.text].filter(known), type: '' === type ? undefined : type, sized: false })
  }

  return bodies.filter((bin) => 0 < bin.live.length)
}


/**
 * What a link states for itself is secret, so its answer's text is not shown until it is taken.
 *
 * @param {any} ctx
 * @returns {boolean}
 */
function untakenLink(ctx) {
  return 'function' === typeof ctx.transfer?.answered && null == ctx.result?.body
}


// Bytes are described, never copied (ADR-006): the kind, and the size and
// media type where they are known. A string is bytes only as a live body.
/**
 * @param {any} val
 * @param {BinaryBody[]} bins
 * @returns {any}
 */
function describeBinary(val, bins) {
  const bin = bins.find((b) => b.live.includes(val))
  /** @type {any} */
  let desc = undefined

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


// A plain-data copy of what is about to leave: toJSON is honoured (an entity
// serialises as its data, a context as its record), functions are dropped,
// cycles are cut, and no live object is shared with the copy - masking the
// copy must never mask the pipeline's own spec.
/**
 * @param {CleanConfig} cfg
 * @param {BinaryBody[]} bin
 * @param {any} val
 * @param {any} key
 * @param {number} depth
 * @param {any[]} seen
 * @returns {any}
 */
function snapshot(cfg, bin, val, key, depth, seen) {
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
      const out = []
      for (let i = 0; i < val.length; i++) {
        out.push(snapshot(cfg, bin, val[i], i, depth + 1, seen))
      }
      return out
    }

    if (val instanceof Error) {
      /** @type {Record<string, any>} */
      const out = {
        message: cleanString(cfg, String(val.message)),
        stack: cleanString(cfg, String(val.stack || '')),
      }
      for (const k of Object.keys(val)) {
        const v = snapshot(cfg, bin, /** @type {any} */ (val)[k], k, depth + 1, seen)
        if (undefined !== v) out[k] = v
      }
      return out
    }

    if ('function' === typeof val.toJSON) {
      const json = val.toJSON()
      return json === val ? plain(cfg, bin, val, depth, seen) :
        snapshot(cfg, bin, json, key, depth + 1, seen)
    }

    return plain(cfg, bin, val, depth, seen)
  }
  finally {
    seen.pop()
  }
}


/**
 * @param {CleanConfig} cfg
 * @param {BinaryBody[]} bin
 * @param {any} val
 * @param {number} depth
 * @param {any[]} seen
 * @returns {any}
 */
function plain(cfg, bin, val, depth, seen) {
  /** @type {Record<string, any>} */
  const out = {}
  for (const k of Object.keys(val)) {
    const v = snapshot(cfg, bin, val[k], k, depth + 1, seen)
    if (undefined !== v) out[cleanName(cfg, out, k)] = v
  }
  return out
}


// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
/**
 * @param {CleanConfig} cfg
 * @param {any} out
 * @param {string} key
 * @returns {string}
 */
function cleanName(cfg, out, key) {
  const name = cleanString(cfg, key)
  if (name === key || !Object.prototype.hasOwnProperty.call(out, name)) {
    return name
  }
  let i = 1
  while (Object.prototype.hasOwnProperty.call(out, name + '#' + i)) i++
  return name + '#' + i
}


// Clean a value on its way out. A string is redacted; an Error is redacted
// IN PLACE (it is about to be thrown, and its identity matters to the
// caller); anything else comes back as a masked plain-data copy.
/**
 * @param {Partial<Context>} ctx
 * @param {any} val
 * @returns {any}
 */
function clean(ctx, val) {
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
      let v = /** @type {any} */ (val)[k]
      if ('string' === typeof v) {
        v = sensitiveKey(cfg, k) ? maskValue(cfg, v) : cleanString(cfg, v)
      }
      else if (null != v && 'object' === typeof v) {
        v = snapshot(cfg, bin, v, k, 1, [])
      }
      const name = cleanString(cfg, k)
      if (name !== k) {
        delete /** @type {any} */ (val)[k]
      }
      /** @type {any} */ (val)[name === k ? k : cleanName(cfg, val, k)] = v
    }
    return val
  }

  return snapshot(cfg, bin, val, undefined, 0, [])
}


// Is this key name sensitive under the context's clean configuration?
// Assigned where assignment works. A DOMException's message is an inherited
// getter with no setter, which strict code cannot assign, so it is defined
// on the instance; an own message that can be neither is left as it is.
/**
 * @param {any} err
 * @param {string} text
 * @returns {void}
 */
function setMessage(err, text) {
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


/**
 * @param {Partial<Context>} ctx
 * @param {any} key
 * @returns {boolean}
 */
function cleanKey(ctx, key) {
  return sensitiveKey(cleanConfig(ctx), key)
}


// Whether a named value is a secret: by its name, or since clean would mask
// what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
/**
 * @param {Partial<Context>} ctx
 * @param {any} key
 * @param {any} value
 * @returns {boolean}
 */
function cleanSecret(ctx, key, value) {
  const cfg = callConfig(ctx)
  return sensitiveKey(cfg, key) || ('string' === typeof value && value !== cleanString(cfg, value))
}


// Every scalar under a sensitive name, at any depth and of any shape: a
// credential mistyped as an object or a number is still a credential, and
// the validation error that rejects it quotes it.
/**
 * @param {Partial<Context>} ctx
 * @param {any} val
 * @param {boolean} [under]
 * @param {number} [depth]
 * @param {any[]} [seen]
 * @param {string} [parent]
 * @returns {void}
 */
function cleanAddSensitive(ctx, val, under = false, depth = 0, seen = [], parent) {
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


module.exports = {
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
