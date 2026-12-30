#!/usr/bin/env node

'use strict'

// How many APIs a refusing default stops: each API's primary credential scheme,
// and how many of its operations its own definition answers without one.
// Reports from the committed snapshot (tools/auth-shapes.json), or scans.
// A new rule is an entry in RULES: what it says, and `refuses(row)`.

const Fs = require('node:fs')
const Path = require('node:path')

const { withSecurity } = require('../ts/dist/helpers/security')

const SNAPSHOT = Path.join(__dirname, 'auth-shapes.json')
const SOURCE = 'the public APIs the SDK fleet is built from'

const METHODS = ['get', 'put', 'post', 'delete', 'options', 'head', 'patch', 'trace']

// main.kit.derive.auth.static in ts/model/fact.aontu; fact.auth.credential
// then drops a cookie, which the API sets itself.
const STATIC_TYPES = new Set(['http', 'basic', 'apikey', 'hmac'])

const KINDS = {
  none: 'no scheme declared',
  other: 'declared, not static (oauth, cookie)',
  static: 'static scheme declared',
  unknown: 'no model, definition unread',
}

const SHAPES = {
  all: 'every operation requires it',
  some: 'some operations require it',
  'none-required': 'no operation requires it',
  unread: 'definition unread',
}

const RULES = {
  declared: {
    says: 'refuses every API with a static scheme (sdkgen 4.61.0 and 4.62.0)',
    refuses: (row) => 'static' === row.kind,
  },
  'all-required': {
    says: 'refuses only where every operation requires the credential',
    refuses: (row) => 'static' === row.kind && 'all' === row.shape,
  },
  'opt-in': {
    says: 'refuses none unless the project asks for it (sdkgen 4.63.0)',
    refuses: () => false,
  },
  // fact.auth.apikey, which any declared scheme sets.
  'py-data': {
    says: 'py-data\'s data() refuses every API that declares a scheme (to sdkgen 4.63.1)',
    refuses: (row) => 'static' === row.kind || 'other' === row.kind,
  },
  // option_unused: with no scheme, no credential option is read.
  unused: {
    says: 'refuses a client given apikey or any credential option where the API declares ' +
      'no scheme (sdkgen 5.0.0)',
    refuses: (row) => 'none' === row.kind,
  },
}

const DEFINITION_RE = /\.(json|ya?ml|graphql)$/i


function isObject(v) {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


// Own properties even for `__proto__`, as JSON.parse makes them.
function put(obj, key, value) {
  Object.defineProperty(obj, key, { value, enumerable: true, writable: true, configurable: true })
  return obj
}


function lower(v) {
  return 'string' === typeof v ? v.toLowerCase() : ''
}


function requiresCredential(security) {
  return Array.isArray(security) && 0 < security.length &&
    !security.some((req) => isObject(req) && 0 === Object.keys(req).length)
}


function countOperations(def) {
  let ops = 0
  let required = 0
  for (const item of Object.values(isObject(def.paths) ? def.paths : {})) {
    if (!isObject(item)) continue
    for (const method of METHODS) {
      const op = item[method]
      if (!isObject(op)) continue
      ops++
      if (requiresCredential(Array.isArray(op.security) ? op.security : def.security)) required++
    }
  }
  return { ops, required, open: ops - required }
}


// From here to definitionScheme mirrors specDeclaresAuth, resolveSecurity and
// withGuideSecurity in @voxgig/apidef's transform/top.ts, as far as the
// primary scheme's type and placement.
function securitySchemes(def) {
  const defined = def.components?.securitySchemes ?? def.securityDefinitions
  return isObject(defined) ? defined : {}
}


function declaresAuth(def) {
  const filled = (v) => isObject(v) && 0 < Object.keys(v).length
  if (filled(def.components?.securitySchemes) || filled(def.securityDefinitions)) return true
  if (Array.isArray(def.security) && 0 < def.security.length) return true
  for (const item of Object.values(isObject(def.paths) ? def.paths : {})) {
    if (!isObject(item)) continue
    for (const op of Object.values(item)) {
      if (isObject(op) && Array.isArray(op.security) && 0 < op.security.length) return true
    }
  }
  return false
}


function firstSingleScheme(reqs, declared) {
  if (!Array.isArray(reqs)) return undefined
  for (const req of reqs) {
    const names = isObject(req) ? Object.keys(req) : []
    if (1 === names.length && declared(names[0])) return names[0]
  }
  return undefined
}


function describeScheme(scheme) {
  const type = String(scheme.type ?? '')
  const oauth = ['oauth2', 'openidconnect'].includes(type.toLowerCase())
  return { type, in: oauth ? 'header' : String(scheme.in ?? 'header') }
}


function primaryScheme(def) {
  const schemes = securitySchemes(def)
  const declared = (name) => Object.hasOwn(schemes, name) && isObject(schemes[name])

  const firsts = new Set()
  for (const item of Object.values(isObject(def.paths) ? def.paths : {})) {
    if (!isObject(item)) continue
    for (const method of METHODS) {
      const op = item[method]
      if (!isObject(op)) continue
      const reqs = Array.isArray(op.security) ? op.security : def.security
      if (Array.isArray(reqs)) firsts.add(firstSingleScheme(reqs, declared))
    }
  }
  firsts.delete(undefined)

  const name = (1 === firsts.size ? [...firsts][0] : undefined) ??
    firstSingleScheme(def.security, declared) ?? Object.keys(schemes)[0]
  const scheme = null == name ? null : schemes[name]
  return isObject(scheme) ? describeScheme(scheme) : null
}


// A guide scheme marked primary wins; otherwise the guide's first, by name,
// only where the definition gave none.
function guideScheme(guide, fallback) {
  const declared = isObject(guide) ? guide : {}
  const names = Object.keys(declared).sort().filter((name) => isObject(declared[name]))
  const primary = names.find((name) => true === declared[name].primary) ??
    (null == fallback ? names[0] : undefined)
  return null == primary ? null : describeScheme(declared[primary])
}


function definitionScheme(def, guide) {
  const fromDef = declaresAuth(def) ? primaryScheme(def) : null
  const fromGuide = guideScheme(guide, fromDef)
  return null != fromGuide ?
    { scheme: fromGuide, from: 'guide' } :
    { scheme: fromDef, from: 'definition' }
}


// The model record wins: it is what the generator reads. A guide scheme the
// record lacks still counts, since the next build writes it there.
function pickScheme({ def, info, guide }) {
  if (null != info) {
    if (isObject(info.security) && '' !== lower(info.security.type)) {
      return { scheme: info.security, from: 'model' }
    }
    const fromGuide = guideScheme(guide, null)
    if (null != fromGuide) return { scheme: fromGuide, from: 'guide' }
    return { scheme: null, from: 'model' }
  }
  if (null != def) return definitionScheme(def, guide)
  const fromGuide = guideScheme(guide, null)
  return null != fromGuide ? { scheme: fromGuide, from: 'guide' } : null
}


// One API's row. `def` is the parsed definition, or null with `unread` saying
// why; `info` is the model's main.kit.info, `config` its main.kit.config, and
// `guide` the guide's `security` block.
function classify({ slug, def = null, unread = '', info = null, config = null, guide = null }) {
  const picked = pickScheme({ def, info, guide })
  const counted = null == def ? { ops: 0, required: 0, open: 0 } : countOperations(def)
  const note = null == def ? unread : ''

  if (null == picked) {
    return { slug, scheme: '', kind: 'unknown', shape: '', ...counted, from: '', note }
  }

  const type = lower(picked.scheme?.type)
  const where = lower(picked.scheme?.in) || 'header'
  const configured = true === config?.auth?.active
  const kind = '' === type ? (configured ? 'static' : 'none') :
    STATIC_TYPES.has(type) && 'cookie' !== where ? 'static' : 'other'

  const shape = 'static' !== kind ? '' :
    null == def ? 'unread' :
      0 < counted.ops && counted.required === counted.ops ? 'all' :
        0 < counted.required ? 'some' : 'none-required'

  return {
    slug,
    scheme: '' === type ? '' : type + '/' + where,
    kind,
    shape,
    ...counted,
    from: picked.from,
    note,
  }
}


function readYaml(text) {
  const lines = text.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').split('\n')
  const anchors = new Map()
  let i = 0

  const fail = (what, at = i) => {
    throw new Error('YAML ' + what + ' at line ' + (at + 1))
  }
  const blank = (s) => /^\s*(#.*)?$/.test(s)
  const indent = (s) => {
    const n = /^ */.exec(s)[0].length
    if ('\t' === s[n] && !blank(s)) fail('tab indentation')
    return n
  }
  const isDash = (body) => '-' === body || body.startsWith('- ')
  const skip = () => {
    while (i < lines.length && blank(lines[i])) i++
  }

  const at = (c) => {
    const s = lines[c.li]
    return undefined === s ? '' : c.ci < s.length ? s[c.ci] : '\n'
  }
  const after = (c) => {
    const s = lines[c.li]
    return undefined === s ? '' : c.ci + 1 < s.length ? s[c.ci + 1] : '\n'
  }
  const step = (c) => {
    if (c.ci < lines[c.li].length) c.ci++
    else { c.li++; c.ci = 0 }
  }
  const spaces = (c) => {
    while (' ' === at(c) || '\t' === at(c)) step(c)
  }
  const gap = (c) => {
    for (;;) {
      const ch = at(c)
      if (' ' === ch || '\t' === ch || '\n' === ch) step(c)
      else if ('#' === ch && (0 === c.ci || /\s/.test(lines[c.li][c.ci - 1]))) {
        c.ci = lines[c.li].length
      }
      else return
    }
  }
  const lineEnd = (c) => {
    spaces(c)
    const ch = at(c)
    if ('\n' !== ch && '' !== ch && '#' !== ch) fail('text after a value', c.li)
    i = c.li + 1
  }

  function resolve(s) {
    if (/^(~|null|Null|NULL|)$/.test(s)) return null
    if (/^(true|True|TRUE)$/.test(s)) return true
    if (/^(false|False|FALSE)$/.test(s)) return false
    if (/^[-+]?[0-9]+$/.test(s)) return Number(s)
    if (/^0o[0-7]+$/.test(s)) return parseInt(s.slice(2), 8)
    if (/^0x[0-9a-fA-F]+$/.test(s)) return parseInt(s.slice(2), 16)
    if (/^[-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?$/.test(s)) return Number(s)
    if (/^[-+]?\.(inf|Inf|INF)$/.test(s)) return '-' === s[0] ? -Infinity : Infinity
    if (/^\.(nan|NaN|NAN)$/.test(s)) return NaN
    return s
  }

  function escape(c) {
    const e = at(c)
    if ('\n' === e) {
      step(c)
      spaces(c)
      return ''
    }
    step(c)
    const simple = {
      0: '\0', a: '\x07', b: '\b', t: '\t', '\t': '\t', n: '\n', v: '\v', f: '\f', r: '\r',
      e: '\x1b', ' ': ' ', '"': '"', '/': '/', '\\': '\\', N: '\x85', _: '\xa0',
      L: '\u2028', P: '\u2029',
    }
    if (Object.hasOwn(simple, e)) return simple[e]
    const width = { x: 2, u: 4, U: 8 }[e]
    if (null == width) fail('unknown escape \\' + e, c.li)
    let hex = ''
    for (let k = 0; k < width; k++) { hex += at(c); step(c) }
    if (!/^[0-9a-fA-F]+$/.test(hex) || hex.length !== width) fail('bad escape', c.li)
    return String.fromCodePoint(parseInt(hex, 16))
  }

  function quoted(c) {
    const q = at(c)
    step(c)
    let out = ''
    let escaped = 0
    for (;;) {
      const ch = at(c)
      if ('' === ch) fail('unterminated string', c.li)
      if ('\n' === ch) {
        out = out.slice(0, escaped) + out.slice(escaped).replace(/[ \t]+$/, '')
        step(c)
        let breaks = 0
        for (spaces(c); '\n' === at(c); spaces(c)) { breaks++; step(c) }
        out += 0 === breaks ? ' ' : '\n'.repeat(breaks)
        continue
      }
      if (q === ch) {
        if ("'" === q && "'" === after(c)) { out += "'"; step(c); step(c); continue }
        step(c)
        return out
      }
      if ('\\' === ch && '"' === q) {
        step(c)
        out += escape(c)
        escaped = out.length
        continue
      }
      out += ch
      step(c)
    }
  }

  function props(c) {
    let anchor = null
    if ('!' === at(c)) fail('tag', c.li)
    if ('&' === at(c)) {
      const m = /^&([^\s,[\]{}]+)/.exec(lines[c.li].slice(c.ci))
      anchor = m[1]
      c.ci += m[0].length
      spaces(c)
    }
    if ('!' === at(c)) fail('tag', c.li)
    return anchor
  }

  function alias(c) {
    const m = /^\*([^\s,[\]{}]+)/.exec(lines[c.li].slice(c.ci))
    if (!anchors.has(m[1])) fail('undefined alias *' + m[1], c.li)
    c.ci += m[0].length
    return anchors.get(m[1])
  }

  function flowPlain(c) {
    let out = ''
    for (;;) {
      const ch = at(c)
      if ('' === ch || ',[]{}'.includes(ch)) break
      if (':' === ch && /^[\s,[\]{}]?$/.test(after(c))) break
      if ('#' === ch && /\s$/.test(out)) break
      if ('\n' === ch) {
        out = out.replace(/[ \t]+$/, '') + ' '
        step(c)
        spaces(c)
        continue
      }
      out += ch
      step(c)
    }
    return resolve(out.trim())
  }

  function flowValue(c) {
    gap(c)
    return ',]}'.includes(at(c)) ? null : flow(c)
  }

  function flow(c) {
    gap(c)
    const anchor = props(c)
    const ch = at(c)
    let out
    if ('' === ch) fail('end of input in a flow collection', c.li)
    if ('[' === ch) {
      step(c)
      out = []
      for (gap(c); ']' !== at(c); gap(c)) {
        let item = flow(c)
        gap(c)
        if (':' === at(c)) { step(c); item = put({}, String(item), flowValue(c)); gap(c) }
        out.push(item)
        if (',' === at(c)) step(c)
        else if (']' !== at(c)) fail('expected , or ]', c.li)
      }
      step(c)
    }
    else if ('{' === ch) {
      step(c)
      out = {}
      for (gap(c); '}' !== at(c); gap(c)) {
        const key = String(flow(c))
        gap(c)
        const value = ':' === at(c) ? (step(c), flowValue(c)) : null
        if (Object.hasOwn(out, key)) fail('duplicate key ' + key, c.li)
        put(out, key, value)
        gap(c)
        if (',' === at(c)) step(c)
        else if ('}' !== at(c)) fail('expected , or }', c.li)
      }
      step(c)
    }
    else if ('"' === ch || "'" === ch) out = quoted(c)
    else if ('*' === ch) out = alias(c)
    else out = flowPlain(c)
    if (null != anchor) anchors.set(anchor, out)
    return out
  }

  // A block scalar folds and chomps as js-yaml's readBlockScalar does.
  function block(header, parent, li) {
    const m = /^([|>])([-+]?)([1-9]?)([-+]?)[ \t]*(#.*)?$/.exec(header)
    if (!m) fail('block scalar header', li)
    const folded = '>' === m[1]
    const chomp = m[2] || m[4]
    let width = '' === m[3] ? 0 : Math.max(0, parent) + Number(m[3])

    const content = []
    while (i < lines.length) {
      const t = lines[i]
      const n = /^ */.exec(t)[0].length
      if (n === t.length && (0 === width || n <= width)) { content.push(''); i++; continue }
      if (0 === width) {
        if (n <= parent) break
        width = n
      }
      if (n < width) break
      content.push(t.slice(width))
      i++
    }

    let out = ''
    let empty = 0
    let read = false
    let deeper = false
    for (const line of content) {
      if ('' === line) { empty++; continue }
      if (!folded) out += '\n'.repeat(read ? 1 + empty : empty)
      else if (' ' === line[0] || '\t' === line[0]) {
        deeper = true
        out += '\n'.repeat(read ? 1 + empty : empty)
      }
      else if (deeper) {
        deeper = false
        out += '\n'.repeat(empty + 1)
      }
      else if (0 === empty) out += read ? ' ' : ''
      else out += '\n'.repeat(empty)
      out += line
      read = true
      empty = 0
    }
    if ('+' === chomp) out += '\n'.repeat(read ? 1 + empty : empty)
    else if ('-' !== chomp && read) out += '\n'
    return out
  }

  function plain(li, col, parent) {
    const part = (s) => {
      const text = s.replace(/(^|[ \t])#.*$/, '').trim()
      if (/:([ \t]|$)/.test(text)) fail('mapping inside a plain scalar')
      return text
    }
    if (/^[@`%|>]/.test(lines[li].slice(col))) fail('reserved indicator', li)
    let out = part(lines[li].slice(col))
    i = li + 1
    let empty = 0
    while (i < lines.length) {
      const t = lines[i]
      if (/^\s*$/.test(t)) { empty++; i++; continue }
      const n = indent(t)
      if (n <= parent || '#' === t[n]) break
      out += (0 === empty ? ' ' : '\n'.repeat(empty)) + part(t.slice(n))
      empty = 0
      i++
    }
    return resolve(out)
  }

  // The value that starts at line li, column col: on that line, or the block
  // node below it.
  function value(li, col, parent) {
    const c = { li, ci: col }
    spaces(c)
    const anchor = props(c)
    const ch = at(c)
    let out
    if ('\n' === ch || '' === ch || '#' === ch) {
      i = li + 1
      out = node(parent, true)
    }
    else if ('*' === ch) { out = alias(c); lineEnd(c) }
    else if ('|' === ch || '>' === ch) {
      i = li + 1
      out = block(lines[li].slice(c.ci), parent, li)
    }
    else if ('"' === ch || "'" === ch || '[' === ch || '{' === ch) {
      out = flow(c)
      lineEnd(c)
    }
    else out = plain(li, c.ci, parent)
    if (null != anchor) anchors.set(anchor, out)
    return out
  }

  // The key a line opens, and the column after its colon; null if it opens none.
  function keyOf(li, col) {
    const body = lines[li].slice(col)
    if ('"' === body[0] || "'" === body[0]) {
      const c = { li, ci: col }
      const name = quoted(c)
      if (c.li !== li) return null
      spaces(c)
      if (':' !== at(c) || !/^[\s]?$/.test(after(c))) return null
      return { name, end: c.ci + 1 }
    }
    if (/^[[\]{},#&*!|>%@`]/.test(body) || /^[-?:]([ \t]|$)/.test(body)) return null
    const m = /^(.*?)[ \t]*:([ \t]|$)/.exec(body)
    if (null == m || '' === m[1] || /(^|[ \t])#/.test(m[1])) return null
    return { name: m[1], end: col + m[0].length - m[2].length }
  }

  function seq(ind) {
    const out = []
    for (skip(); i < lines.length; skip()) {
      const s = lines[i]
      const n = indent(s)
      if (n < ind || !isDash(s.slice(n))) break
      if (n > ind) fail('bad indentation')
      lines[i] = ' '.repeat(n + 1) + s.slice(n + 1)
      out.push(node(ind, false))
    }
    return out
  }

  // `? key` then `: value`, each read as a sequence entry is, past its indicator.
  function explicit(n) {
    lines[i] = ' '.repeat(n + 1) + lines[i].slice(n + 1)
    const name = String(node(n, false))
    skip()
    const s = lines[i] ?? ''
    if (indent(s) !== n || !/^:([ \t]|$)/.test(s.slice(n))) fail('complex key without a value')
    lines[i] = ' '.repeat(n + 1) + s.slice(n + 1)
    return { name, value: node(n, false) }
  }

  function map(ind) {
    const out = {}
    for (skip(); i < lines.length; skip()) {
      const n = indent(lines[i])
      if (n < ind) break
      if (n > ind) fail('bad indentation')
      let entry
      if (/^\?([ \t]|$)/.test(lines[i].slice(n))) entry = explicit(n)
      else {
        const key = keyOf(i, n)
        if (null == key) fail('expected a key')
        entry = { name: key.name, value: undefined, at: key.end }
      }
      if (Object.hasOwn(out, entry.name)) fail('duplicate key ' + entry.name)
      put(out, entry.name, undefined === entry.at ? entry.value : value(i, entry.at, n))
    }
    return out
  }

  function node(parent, compact) {
    skip()
    if (i >= lines.length) return null
    const n = indent(lines[i])
    const body = lines[i].slice(n)
    if (n < parent || (n === parent && !(compact && isDash(body)))) return null
    if (n === parent || isDash(body)) return seq(n)
    if (/^\?([ \t]|$)/.test(body) || null != keyOf(i, n)) return map(n)
    return value(i, n, parent)
  }

  while (i < lines.length && (blank(lines[i]) || '%' === lines[i][0])) i++
  if (i < lines.length && /^---([ \t]|$)/.test(lines[i])) {
    if (!blank(lines[i].slice(3))) fail('content after ---')
    i++
  }
  const root = node(-1, false)
  skip()
  if (i < lines.length && /^\.\.\.[ \t]*$/.test(lines[i])) {
    i++
    skip()
  }
  if (i < lines.length) fail('a second document or stray text')
  return root
}


// Literal aontu data: maps, lists, strings, numbers, booleans, `a: b: c:`
// paths, and repeated paths merged. An expression keeps its source text,
// and a brace no key leads to is read but attached nowhere.
function readAontu(text) {
  const tokens = []
  for (let k = 0; k < text.length;) {
    const ch = text[k]
    if ('\n' === ch) { tokens.push({ t: 'nl' }); k++ }
    else if (/\s/.test(ch)) k++
    else if ('#' === ch) { while (k < text.length && '\n' !== text[k]) k++ }
    else if ('{}[]:,'.includes(ch)) { tokens.push({ t: ch }); k++ }
    else if ('"\'`'.includes(ch)) {
      let v = ''
      for (k++; k < text.length && ch !== text[k]; k++) {
        if ('\\' === text[k]) {
          k++
          v += { n: '\n', t: '\t', r: '\r' }[text[k]] ?? text[k]
        }
        else v += text[k]
      }
      k++
      tokens.push({ t: 's', v })
    }
    else {
      const m = /^[^\s{}[\]:,#"'`]+/.exec(text.slice(k, k + 512))
      tokens.push({ t: 'w', v: m[0] })
      k += m[0].length
    }
  }

  const literal = (tok) => {
    if ('s' === tok.t) return tok.v
    if ('true' === tok.v) return true
    if ('false' === tok.v) return false
    if ('null' === tok.v) return null
    return /^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/.test(tok.v) ? Number(tok.v) : tok.v
  }

  const descend = (into, path, leaf) => {
    if (Array.isArray(into)) {
      if (0 < path.length) return leaf
      into.push(leaf)
      return leaf
    }
    if (0 === path.length) return leaf
    let at = into
    for (const key of path.slice(0, -1)) {
      if (!isObject(at[key])) put(at, key, {})
      at = at[key]
    }
    const last = path[path.length - 1]
    if (isObject(leaf) && isObject(at[last])) return at[last]
    put(at, last, leaf)
    return leaf
  }

  const root = {}
  const stack = [root]
  let path = []
  let values = []
  const flush = (end) => {
    if (0 < values.length) {
      const leaf = 1 === values.length ? literal(values[0]) :
        values.map((tok) => 's' === tok.t ? JSON.stringify(tok.v) : tok.v).join(' ')
      descend(stack[stack.length - 1], path, leaf)
      path = []
    }
    else if (end) path = []
    values = []
  }

  for (let k = 0; k < tokens.length; k++) {
    const tok = tokens[k]
    if (('w' === tok.t || 's' === tok.t) && 0 === values.length && ':' === tokens[k + 1]?.t) {
      path.push(String(tok.v))
      k++
    }
    else if ('{' === tok.t || '[' === tok.t) {
      const keyed = 0 < path.length || Array.isArray(stack[stack.length - 1])
      const leaf = '{' === tok.t ? {} : []
      stack.push(keyed ? descend(stack[stack.length - 1], path, leaf) : leaf)
      path = []
      values = []
    }
    else if ('}' === tok.t || ']' === tok.t) {
      flush(true)
      if (1 < stack.length) stack.pop()
    }
    else if (',' === tok.t) flush(true)
    else if ('nl' === tok.t) flush(false)
    else values.push(tok)
  }
  flush(true)
  return root
}


function mergeInto(into, from) {
  for (const [key, value] of Object.entries(from)) {
    if (isObject(value) && isObject(into[key])) mergeInto(into[key], value)
    else put(into, key, value)
  }
  return into
}


function dig(obj, path) {
  let at = obj
  for (const key of path) {
    if (!isObject(at) || !Object.hasOwn(at, key)) return undefined
    at = at[key]
  }
  return at
}


function readDefinition(file) {
  const name = Path.basename(file)
  if (/\.graphql$/i.test(name)) {
    return { def: null, unread: 'a GraphQL schema, which has no OpenAPI operations' }
  }
  let text
  try { text = Fs.readFileSync(file, 'utf8') }
  catch (err) { return { def: null, unread: 'cannot read ' + name + ': ' + err.code } }
  const yaml = /\.ya?ml$/i.test(name)
  try {
    const def = yaml ? readYaml(text) : JSON.parse(text.replace(/^\uFEFF/, ''))
    if (!isObject(def)) return { def: null, unread: name + ' is not an object' }
    return { def, unread: '' }
  }
  catch (err) {
    return { def: null, unread: (yaml ? '' : 'JSON: ') + err.message }
  }
}


// JSON before YAML, and a name starting with the slug before any other.
function pickDefinition(dir, names, slug, named) {
  const found = names.filter((n) => DEFINITION_RE.test(n) && !/meta\.json$/i.test(n))
  if (null != named && found.includes(named)) return readDefinition(Path.join(dir, named))
  const rank = (n) => (/\.json$/i.test(n) ? 0 : /\.ya?ml$/i.test(n) ? 2 : 4) +
    (n.startsWith(slug + '_') || n.startsWith(slug + '-') ? 0 : 1)
  const best = found.sort((a, b) => rank(a) - rank(b) || (a < b ? -1 : a > b ? 1 : 0))[0]
  return null == best ? { def: null, unread: 'no definition' } : readDefinition(Path.join(dir, best))
}


function readModel(files) {
  const merged = {}
  for (const file of files) mergeInto(merged, readAontu(Fs.readFileSync(file, 'utf8')))
  return merged
}


// aontu reads only `.aontu`, so a retired `.aon` counts only where it has no
// `.aontu` beside it.
function listFiles(dir, re) {
  let names
  try { names = Fs.readdirSync(dir).filter((n) => re.test(n)) }
  catch { return [] }
  return names.filter((n) => !(/\.aon$/.test(n) && names.includes(n + 'tu')))
    .sort().map((n) => Path.join(dir, n))
}


function isDir(p) {
  try { return Fs.statSync(p).isDirectory() }
  catch { return false }
}


function scanApi(slug, { defDir, defName, modelFiles, guideFiles }) {
  const { def, unread } = pickDefinition(
    defDir, isDir(defDir) ? Fs.readdirSync(defDir) : [], slug, defName)
  const model = 0 < modelFiles.length ? readModel(modelFiles) : null
  const guide = 0 < guideFiles.length ? readModel(guideFiles) : null
  return classify({
    slug,
    def,
    unread,
    info: null == model ? null : withSecurity(dig(model, ['main', 'kit', 'info']) ?? {}),
    config: null == model ? null : (dig(model, ['main', 'kit', 'config']) ?? {}),
    guide: null == guide ? null : (dig(guide, ['guide', 'security']) ?? null),
  })
}


// api/<slug>/ holds the definition, and the model where one has been built.
function scanCorpus(dir) {
  const api = Path.join(dir, 'api')
  if (!isDir(api)) throw new Error('no api/ directory in ' + dir)
  const rows = []
  for (const slug of Fs.readdirSync(api).sort()) {
    const folder = Path.join(api, slug)
    if (!isDir(folder)) continue
    const modelFiles = listFiles(Path.join(folder, 'model', 'api'), /-api-info\.aon(tu)?$/)
    const hasDef = Fs.readdirSync(folder).some((n) => DEFINITION_RE.test(n) && !/meta\.json$/i.test(n))
    if (!hasDef && 0 === modelFiles.length) continue
    rows.push(scanApi(slug, {
      defDir: folder,
      modelFiles,
      guideFiles: [
        ...listFiles(Path.join(folder, 'model', 'guide'), /\.aon(tu)?$/),
        ...listFiles(folder, /^guide\.aon(tu)?$/),
      ],
    }))
  }
  return rows
}


// A generated project: the definition in .sdk/def/, the model in .sdk/model/.
function scanSdk(dir) {
  const sdk = Path.join(dir, '.sdk')
  const modelDir = Path.join(sdk, 'model')
  if (!isDir(modelDir)) throw new Error('no .sdk/model/ directory in ' + dir)
  const top = listFiles(modelDir, /^(sdk|config|project)\.aon(tu)?$/)
  const head = readModel(top.filter((f) => /^sdk\./.test(Path.basename(f))))
  let info = listFiles(Path.join(modelDir, 'api'), /api-info\.aon(tu)?$/)
  if (0 === info.length) {
    info = listFiles(Path.join(modelDir, '.jostraca', 'generated', 'api'), /api-info\.aon(tu)?$/)
  }
  const slug = 'string' === typeof head.name && '' !== head.name ?
    head.name : Path.basename(Path.resolve(dir)).replace(/-sdk$/, '')
  return scanApi(slug, {
    defDir: Path.join(sdk, 'def'),
    defName: 'string' === typeof head.def ? head.def : undefined,
    modelFiles: [...info, ...top],
    guideFiles: listFiles(Path.join(modelDir, 'guide'), /\.aon(tu)?$/),
  })
}


function bySlug(a, b) {
  return a.slug < b.slug ? -1 : a.slug > b.slug ? 1 : 0
}


function snapshotText(rows, taken) {
  const lines = [...rows].sort(bySlug).map((row) => '    ' + JSON.stringify(row))
  return '{\n' +
    '  "taken": ' + JSON.stringify(taken) + ',\n' +
    '  "source": ' + JSON.stringify(SOURCE) + ',\n' +
    '  "rows": [\n' + lines.join(',\n') + '\n  ]\n' +
    '}\n'
}


function readSnapshot(file = SNAPSHOT) {
  return JSON.parse(Fs.readFileSync(file, 'utf8'))
}


function tally(rows) {
  const kinds = Object.fromEntries(Object.keys(KINDS).map((k) => [k, 0]))
  const shapes = Object.fromEntries(Object.keys(SHAPES).map((s) => [s, 0]))
  for (const row of rows) {
    kinds[row.kind]++
    if ('static' === row.kind) shapes[row.shape]++
  }
  const rules = {}
  for (const [name, rule] of Object.entries(RULES)) {
    const refused = rows.filter((row) => rule.refuses(row))
    rules[name] = { refuses: refused.length, open: refused.filter((row) => 0 < row.open).length }
  }
  return { apis: rows.length, kinds, shapes, rules }
}


function report(rows, label) {
  const t = tally(rows)
  const out = ['auth shapes: ' + t.apis + ' APIs (' + label + ')']
  for (const [kind, says] of Object.entries(KINDS)) {
    if ('unknown' === kind && 0 === t.kinds.unknown) continue
    out.push('  ' + says.padEnd(36) + String(t.kinds[kind]).padStart(6))
    if ('static' !== kind) continue
    for (const [shape, text] of Object.entries(SHAPES)) {
      out.push('    ' + text.padEnd(34) + String(t.shapes[shape]).padStart(6))
    }
  }
  out.push('')
  out.push('rule           refuses   of those, leave a call open')
  for (const [name, r] of Object.entries(t.rules)) {
    out.push(name.padEnd(15) + String(r.refuses).padStart(7) + String(r.open).padStart(5))
  }
  return out.join('\n')
}


function usage() {
  return [
    'usage: node tools/auth-shapes.cjs [options]',
    '',
    '  (no options)      report from the committed snapshot, tools/auth-shapes.json',
    '  --corpus <dir>    scan a corpus directory of api/<slug>/ folders instead',
    '  --sdk <dir>       scan a generated SDK project instead (repeatable)',
    '  --write           write the snapshot from the --corpus scan',
    '  --taken <date>    the date the snapshot records (default: today)',
    '  --list <class>    the slugs of a kind (' + Object.keys(KINDS).join(', ') +
      ') or shape (' + Object.keys(SHAPES).join(', ') + ')',
    '  --rule <name>     the slugs a rule refuses',
    '  --json            the rows',
    '',
    'rules:',
    ...Object.entries(RULES).map(([name, rule]) => '  ' + name.padEnd(15) + rule.says),
  ].join('\n')
}


function parseArgs(argv) {
  const opts = { corpus: [], sdk: [], write: false, json: false, taken: null, list: null, rule: null }
  for (let k = 0; k < argv.length; k++) {
    const arg = argv[k]
    const next = () => {
      if (k + 1 >= argv.length) throw new Error(arg + ' needs a value')
      return argv[++k]
    }
    if ('--corpus' === arg) opts.corpus.push(next())
    else if ('--sdk' === arg) opts.sdk.push(next())
    else if ('--write' === arg) opts.write = true
    else if ('--json' === arg) opts.json = true
    else if ('--taken' === arg) opts.taken = next()
    else if ('--list' === arg) opts.list = next()
    else if ('--rule' === arg) opts.rule = next()
    else if ('--help' === arg || '-h' === arg) opts.help = true
    else throw new Error('unknown option ' + arg)
  }
  if (null != opts.list && !Object.hasOwn(KINDS, opts.list) && !Object.hasOwn(SHAPES, opts.list)) {
    throw new Error('--list takes a kind or a shape, not ' + opts.list)
  }
  if (null != opts.rule && !Object.hasOwn(RULES, opts.rule)) {
    throw new Error('no rule named ' + opts.rule)
  }
  if (opts.write && (1 !== opts.corpus.length || 0 < opts.sdk.length)) {
    throw new Error('--write takes exactly one --corpus scan')
  }
  if (null != opts.taken && !/^\d{4}-\d{2}-\d{2}$/.test(opts.taken)) {
    throw new Error('--taken is a YYYY-MM-DD date')
  }
  return opts
}


function main(argv) {
  let opts
  try { opts = parseArgs(argv) }
  catch (err) {
    console.error('auth-shapes: ' + err.message + '\n\n' + usage())
    return 2
  }
  if (opts.help) {
    console.log(usage())
    return 0
  }

  let rows
  let label
  if (0 < opts.corpus.length || 0 < opts.sdk.length) {
    rows = []
    for (const dir of opts.corpus) {
      try { rows.push(...scanCorpus(dir)) }
      catch (err) {
        console.error('auth-shapes: ' + err.message)
        return 2
      }
    }
    for (const dir of opts.sdk) {
      try { rows.push(scanSdk(dir)) }
      catch (err) {
        console.error('auth-shapes: ' + err.message)
        return 2
      }
    }
    rows.sort(bySlug)
    label = 'scan'
  }
  else {
    const snap = readSnapshot()
    rows = snap.rows
    label = 'snapshot ' + snap.taken
  }

  if (opts.write) {
    const taken = opts.taken ?? new Date().toISOString().slice(0, 10)
    Fs.writeFileSync(SNAPSHOT, snapshotText(rows, taken))
    label = 'snapshot ' + taken
  }

  if (opts.json) console.log(JSON.stringify(rows, null, 2))
  else if (null != opts.list) {
    for (const row of rows) {
      if (opts.list === row.kind || ('static' === row.kind && opts.list === row.shape)) {
        console.log(row.slug)
      }
    }
  }
  else if (null != opts.rule) {
    for (const row of rows) if (RULES[opts.rule].refuses(row)) console.log(row.slug)
  }
  else console.log(report(rows, label))
  return 0
}


if (require.main === module) {
  process.exitCode = main(process.argv.slice(2))
}

module.exports = {
  RULES,
  KINDS,
  SHAPES,
  SNAPSHOT,
  SOURCE,
  classify,
  countOperations,
  definitionScheme,
  readYaml,
  readAontu,
  readDefinition,
  pickDefinition,
  scanCorpus,
  scanSdk,
  snapshotText,
  readSnapshot,
  tally,
  report,
  main,
}
