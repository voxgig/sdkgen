#!/usr/bin/env node

'use strict'

// How many APIs move a file outside one plain request, as their own
// definitions state it: a link handed out, an upload session, a file in parts.
// Reports from the committed snapshot (tools/transfer-shapes.json), or scans.
// A new signal is an entry in SIGNALS: what it says, and the names it matches
// in one operation.

const Fs = require('node:fs')
const Path = require('node:path')

const { pickDefinition, readDefinition } = require('./auth-shapes.cjs')

const SNAPSHOT = Path.join(__dirname, 'transfer-shapes.json')
const SOURCE = 'the preferred version of each API in https://api.apis.guru/v2/list.json'

const METHODS = ['get', 'put', 'post', 'patch', 'delete']
const DEFINITION_RE = /\.(json|ya?ml)$/i

// A definition's own schemas nest without end where they refer to themselves.
const DEPTH = 3
const OBJECTS = 400

const URL_WORDS = new Set(['url', 'uri', 'link'])
const TRANSFER_WORDS = new Set(['upload', 'download', 'put', 'signed', 'presigned', 'presign'])
const FILE_WORDS = new Set([...TRANSFER_WORDS, 'temporary', 'get', 'file', 'content', 'media'])

const EXPIRY_RE = /^((upload|download|link|url)?(expiresat|expires|expiresin|expiry|expirydate|expiretime|expiration|expirationdate|expirationtime|expirationdatetime)|ttl|validuntil)$/
const PRESIGN_RE = /^((upload|form|http)?(headers|fields|method))$/
const LINK_OPERATION_RE = /presign|(signed|upload|download|temporary)(url|uri|link)s?$/

const PART_RE = /^(part|chunk|block|segment)(number|no|id|index)$/
const PART_LIST_RE = /^(parts|partids|etags|blocks|blockids|chunks|segments)$/
const COMMIT_WORDS = new Set(['complete', 'commit', 'finish', 'finalize', 'finalise'])

// BINARY_MEDIA_RE in @voxgig/apidef's guide/heuristic01.ts.
const FILE_MEDIA_RE = /^(application\/(octet-stream|pdf|zip|gzip)|image\/|audio\/|video\/)/i

const SIGNALS = {
  'link-guess': {
    says: 'a URL in an answer, with two of: a file word, an expiry, a presign field, an operation word',
    names: (op) => op.links.filter((l) => 1 < l.signs).map((l) => l.name),
  },
  link: {
    says: 'a transfer word, with an expiry, a presign field or an operation word, on the record itself',
    names: (op) => op.links.filter((l) => l.own && l.transfer && l.second).map((l) => l.name),
  },
  'link-weak': {
    says: 'a transfer word alone, on the record itself',
    names: (op) => op.links.filter((l) => l.own && l.transfer && !l.second).map((l) => l.name),
  },
  'graph-session': {
    says: 'uploadUrl beside nextExpectedRanges or expirationDateTime',
    names: (op) => op.links.filter((l) => l.graph).map((l) => l.name),
  },
  'google-name': {
    says: 'a query parameter uploadType',
    names: (op) => op.query.filter((name) => 'uploadtype' === flat(name)),
  },
  'google-session': {
    says: 'a query parameter uploadType, on an operation that sends a file',
    names: (op) => op.file ? op.query.filter((name) => 'uploadtype' === flat(name)) : [],
  },
  'range-part': {
    says: 'a write with a Content-Range header argument',
    names: (op) => op.write ? op.headers.filter((name) => 'content-range' === name.toLowerCase()) : [],
  },
  'numbered-part': {
    says: 'a write that sends a file or answers a link, with an argument named for a part\'s number',
    names: (op) => op.write && (op.file || op.links.some((l) => l.transfer)) ?
      op.args.filter((name) => PART_RE.test(flat(name))) : [],
  },
  'parts-commit': {
    says: 'a write named for completion, whose body lists the parts',
    names: (op) => op.commit ? op.lists.filter((name) => PART_LIST_RE.test(flat(name))) : [],
  },
}


function isObject(v) {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


function words(name) {
  return String(name)
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2').replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2')
    .split(/[^A-Za-z0-9]+/).filter((w) => '' !== w).map((w) => w.toLowerCase())
}


function flat(name) {
  return words(name).join('')
}


function pointed(def, ref) {
  if ('string' !== typeof ref || !ref.startsWith('#/')) return undefined
  let at = def
  for (const part of ref.slice(2).split('/')) {
    if (null == at || 'object' !== typeof at) return undefined
    let key
    try { key = decodeURIComponent(part) }
    catch { key = part }
    at = at[key.replace(/~1/g, '/').replace(/~0/g, '~')]
  }
  return at
}


function deref(def, node) {
  let at = node
  for (let hop = 0; hop < 12 && isObject(at) && 'string' === typeof at.$ref; hop++) {
    at = pointed(def, at.$ref)
  }
  return isObject(at) ? at : undefined
}


// The records a schema describes: one, or one for each alternative it offers.
function recordsOf(def, schema, hop = 0) {
  const s = deref(def, schema)
  if (undefined === s || 8 < hop) return []
  let records = [new Map(Object.entries(isObject(s.properties) ? s.properties : {}))]
  const join = (others) => {
    const held = others.filter((other) => 0 < other.size)
    if (0 === held.length) return
    records = records.flatMap((record) => held.map((other) => new Map([...other, ...record])))
      .slice(0, OBJECTS)
  }
  const partsOf = (key) => (Array.isArray(s[key]) ? s[key] : []).map((part) => recordsOf(def, part, hop + 1))
  partsOf('allOf').forEach(join)
  for (const key of ['oneOf', 'anyOf']) join(partsOf(key).flat())
  return records
}


function nests(schema) {
  return undefined !== schema && ['properties', 'items', 'allOf', 'oneOf', 'anyOf'].some((k) => schema[k])
}


function isText(def, schema) {
  const s = deref(def, schema)
  const type = Array.isArray(s?.type) ? s.type.find((t) => 'null' !== t) : s?.type
  return 'string' === type || (undefined !== s && undefined === type && !nests(s))
}


// Each object an answer holds. `own` is the answer's record: outside every
// list, and at most one level down, where an envelope puts it.
function objectsOf(def, schema, depth = 0, listed = false, seen = new Set(), out = []) {
  const s = deref(def, schema)
  if (undefined === s || DEPTH < depth || seen.has(s) || OBJECTS < out.length) return out
  const within = new Set(seen).add(s)
  if (s.items) return objectsOf(def, s.items, depth, true, within, out)
  const records = recordsOf(def, s).filter((props) => 0 < props.size)
  for (const props of records) out.push({ props, own: !listed && depth < 2 })
  for (const prop of new Set(records.flatMap((props) => [...props.values()]))) {
    if (nests(deref(def, prop))) objectsOf(def, prop, depth + 1, listed, within, out)
  }
  return out
}


function answersOf(def, op) {
  const out = []
  for (const [code, given] of Object.entries(isObject(op.responses) ? op.responses : {})) {
    const res = /^2/.test(code) ? deref(def, given) : undefined
    if (isObject(res?.schema)) out.push(res.schema)
    const json = Object.entries(isObject(res?.content) ? res.content : {})
      .find(([type, media]) => /json|^\*\/\*$/i.test(type) && isObject(media?.schema))
    if (undefined !== json) out.push(json[1].schema)
  }
  return out
}


function isFile(def, type, schema) {
  const s = deref(def, schema)
  return FILE_MEDIA_RE.test(type) || ('string' === s?.type && 'binary' === s.format)
}


function bodyOf(def, op, params) {
  const consumes = [op.consumes, def.consumes].find(Array.isArray) ?? []
  let file = false
  const names = []
  const lists = []
  const read = (schema) => {
    for (const [name, prop] of recordsOf(def, schema).flatMap((props) => [...props])) {
      names.push(name)
      if (undefined !== deref(def, prop)?.items) lists.push(name)
      if (isFile(def, '', prop)) file = true
    }
  }
  for (const [type, media] of Object.entries(deref(def, op.requestBody)?.content ?? {})) {
    if (isFile(def, type, media?.schema)) file = true
    read(media?.schema)
  }
  for (const param of params) {
    if ('body' === param.in) {
      if (['', ...consumes].some((type) => isFile(def, type, param.schema))) file = true
      read(param.schema)
    }
    if ('formData' === param.in) {
      names.push(param.name)
      if ('file' === param.type) file = true
    }
  }
  return { file, names, lists }
}


// An operation word speaks for a URL only where no other beside it has a
// transfer word of its own.
function linksOf(def, op, operation) {
  const out = []
  for (const schema of answersOf(def, op)) {
    for (const { props, own } of objectsOf(def, schema)) {
      const names = [...props.keys()]
      const urls = names.filter((name) => URL_WORDS.has(words(name).pop()) && isText(def, props.get(name)))
      const worded = urls.filter((name) => words(name).some((w) => TRANSFER_WORDS.has(w)))
      const expiry = names.some((name) => EXPIRY_RE.test(flat(name)))
      const presign = names.some((name) => PRESIGN_RE.test(flat(name)))
      for (const name of urls) {
        const file = words(name).some((w) => FILE_WORDS.has(w))
        const transfer = worded.includes(name) || (operation && 0 === worded.length)
        out.push({
          name,
          own,
          transfer,
          signs: [file, expiry, presign, operation].filter(Boolean).length,
          second: expiry || presign || operation,
          graph: 'uploadUrl' === name &&
            (names.includes('nextExpectedRanges') || names.includes('expirationDateTime')),
        })
      }
    }
  }
  return out
}


function readOperation(def, path, item, method) {
  const op = deref(def, item[method])
  if (undefined === op) return undefined
  const read = (list) => (Array.isArray(list) ? list : []).map((p) => deref(def, p))
    .filter((p) => 'string' === typeof p?.name)
  const own = read(op.parameters)
  const params = [...own, ...read(item.parameters)
    .filter((p) => !own.some((q) => q.name === p.name && q.in === p.in))]
  const named = (place) => params.filter((p) => place === p.in).map((p) => p.name)
  const last = path.split('/').filter((part) => '' !== part && !part.startsWith('{')).pop() ?? ''
  const titles = [last, op.operationId ?? '']
  const operation = titles.some((title) => LINK_OPERATION_RE.test(flat(title)))
  const body = bodyOf(def, op, params)
  const write = 'get' !== method && 'delete' !== method
  return {
    links: linksOf(def, op, operation),
    query: named('query'),
    headers: named('header'),
    args: [...params.map((p) => p.name), ...body.names],
    file: body.file,
    lists: body.lists,
    commit: write && titles.some((title) => words(title).some((w) => COMMIT_WORDS.has(w))),
    write,
  }
}


function classify({ slug, def, unread }) {
  const row = { slug, ops: 0, found: {}, note: unread ?? '' }
  for (const [path, given] of Object.entries(isObject(def?.paths) ? def.paths : {})) {
    const item = deref(def, given)
    if (undefined === item) continue
    for (const method of METHODS) {
      const op = readOperation(def, path, item, method)
      if (undefined === op) continue
      row.ops++
      for (const [id, signal] of Object.entries(SIGNALS)) {
        const names = signal.names(op)
        if (0 === names.length) continue
        const found = row.found[id] ??= { ops: 0, names: [] }
        found.ops++
        found.names = [...new Set([...found.names, ...names])].sort()
      }
    }
  }
  return row
}


function folders(dir) {
  return Fs.readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory())
    .map((e) => e.name).sort()
}


// api/<slug>/ holds one API's definition, as tools/auth-shapes.cjs reads it.
function scanCorpus(dir) {
  const api = Path.join(dir, 'api')
  if (!Fs.existsSync(api)) throw new Error('no api/ directory in ' + dir)
  return folders(api).map((slug) => {
    const folder = Path.join(api, slug)
    return classify({ slug, ...pickDefinition(folder, Fs.readdirSync(folder), slug) })
  })
}


// A folder of definitions, one file for each API.
function scanFiles(dir) {
  return Fs.readdirSync(dir).filter((name) => DEFINITION_RE.test(name)).sort()
    .map((name) => classify({
      slug: name.replace(DEFINITION_RE, ''),
      ...readDefinition(Path.join(dir, name)),
    }))
}


// Versions and services of one provider follow `__` in a slug.
function providerOf(slug) {
  return slug.split('__')[0]
}


function tally(rows) {
  const signals = {}
  for (const id of Object.keys(SIGNALS)) {
    const having = rows.filter((row) => Object.hasOwn(row.found, id))
    signals[id] = {
      ops: having.reduce((n, row) => n + row.found[id].ops, 0),
      apis: having.length,
      providers: new Set(having.map((row) => providerOf(row.slug))).size,
    }
  }
  return signals
}


function totalsOf(rows) {
  return {
    apis: rows.length,
    ops: rows.reduce((n, row) => n + row.ops, 0),
    unread: rows.filter((row) => '' !== row.note).length,
  }
}


// Only the APIs with a signal are kept, and what was read as three totals.
function snapshotText(rows, taken) {
  const lines = rows.filter((row) => 0 < Object.keys(row.found).length)
    .sort((a, b) => a.slug < b.slug ? -1 : a.slug > b.slug ? 1 : 0)
    .map((row) => '    ' + JSON.stringify({ slug: row.slug, ops: row.ops, found: row.found }))
  return '{\n' +
    '  "taken": ' + JSON.stringify(taken) + ',\n' +
    '  "source": ' + JSON.stringify(SOURCE) + ',\n' +
    '  "totals": ' + JSON.stringify(totalsOf(rows)) + ',\n' +
    '  "rows": [\n' + lines.join(',\n') + '\n  ]\n' +
    '}\n'
}


function readSnapshot(file = SNAPSHOT) {
  return JSON.parse(Fs.readFileSync(file, 'utf8'))
}


function report({ rows, totals }, label) {
  const out = [
    'transfer shapes: ' + totals.apis + ' APIs, ' + totals.ops + ' operations, ' +
      totals.unread + ' unread (' + label + ')',
    '',
    'signal            ops   APIs  providers',
  ]
  for (const [id, n] of Object.entries(tally(rows))) {
    out.push(id.padEnd(15) + String(n.ops).padStart(6) + String(n.apis).padStart(7) +
      String(n.providers).padStart(11))
  }
  return out.join('\n')
}


function usage() {
  return [
    'usage: node tools/transfer-shapes.cjs [options]',
    '',
    '  (no options)      report from the committed snapshot, tools/transfer-shapes.json',
    '  --corpus <dir>    scan a corpus directory of api/<slug>/ folders instead',
    '  --files <dir>     scan a folder of definitions, one file for each API',
    '  --write           write the snapshot from the scan',
    '  --taken <date>    the date the snapshot records (default: today)',
    '  --list <signal>   each API with the signal, and the names it matched',
    '  --json            the rows',
    '',
    'signals:',
    ...Object.entries(SIGNALS).map(([id, signal]) => '  ' + id.padEnd(15) + signal.says),
  ].join('\n')
}


function parseArgs(argv) {
  const opts = { corpus: null, files: null, write: false, json: false, taken: null, list: null }
  for (let k = 0; k < argv.length; k++) {
    const arg = argv[k]
    const next = () => {
      if (k + 1 >= argv.length) throw new Error(arg + ' needs a value')
      return argv[++k]
    }
    if ('--corpus' === arg) opts.corpus = next()
    else if ('--files' === arg) opts.files = next()
    else if ('--write' === arg) opts.write = true
    else if ('--json' === arg) opts.json = true
    else if ('--taken' === arg) opts.taken = next()
    else if ('--list' === arg) opts.list = next()
    else if ('--help' === arg || '-h' === arg) opts.help = true
    else throw new Error('unknown option ' + arg)
  }
  if (null != opts.list && !Object.hasOwn(SIGNALS, opts.list)) {
    throw new Error('no signal named ' + opts.list)
  }
  if (null != opts.corpus && null != opts.files) {
    throw new Error('--corpus and --files are two scans; give one')
  }
  if (opts.write && null == opts.corpus && null == opts.files) {
    throw new Error('--write takes a --corpus or a --files scan')
  }
  if (null != opts.taken && !/^\d{4}-\d{2}-\d{2}$/.test(opts.taken)) {
    throw new Error('--taken is a YYYY-MM-DD date')
  }
  return opts
}


function main(argv) {
  let opts
  let shown
  let label = 'scan'
  try {
    opts = parseArgs(argv)
    if (opts.help) {
      console.log(usage())
      return 0
    }
    if (null == opts.corpus && null == opts.files) {
      shown = readSnapshot()
      label = 'snapshot ' + shown.taken
    }
    else {
      const rows = null != opts.corpus ? scanCorpus(opts.corpus) : scanFiles(opts.files)
      shown = { rows, totals: totalsOf(rows) }
    }
  }
  catch (err) {
    console.error('transfer-shapes: ' + err.message + '\n\n' + usage())
    return 2
  }

  if (opts.write) {
    const taken = opts.taken ?? new Date().toISOString().slice(0, 10)
    Fs.writeFileSync(SNAPSHOT, snapshotText(shown.rows, taken))
    label = 'snapshot ' + taken
  }

  if (opts.json) console.log(JSON.stringify(shown.rows, null, 2))
  else if (null != opts.list) {
    for (const row of shown.rows) {
      const found = row.found[opts.list]
      if (undefined !== found) console.log(row.slug + ' ' + found.ops + ' ' + found.names.join(','))
    }
  }
  else console.log(report(shown, label))
  return 0
}


if (require.main === module) {
  process.exitCode = main(process.argv.slice(2))
}

module.exports = {
  SIGNALS,
  SNAPSHOT,
  SOURCE,
  classify,
  scanCorpus,
  scanFiles,
  snapshotText,
  readSnapshot,
  tally,
  totalsOf,
  report,
  main,
}
