'use strict'

const { test } = require('node:test')
const assert = require('node:assert/strict')
const Fs = require('node:fs')
const Os = require('node:os')
const Path = require('node:path')
const Child = require('node:child_process')

const shapes = require('./transfer-shapes.cjs')

const SCRIPT = Path.join(__dirname, 'transfer-shapes.cjs')

const run = (...args) => Child.spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8' })

const TEXT = { type: 'string' }

const props = (...names) => ({
  type: 'object',
  properties: Object.fromEntries(names.map((name) => [name, TEXT])),
})

const answer = (schema) => ({ 200: { content: { 'application/json': { schema } } } })

const oas3 = (paths, schemas) => ({ openapi: '3.0.0', paths, ...(schemas ? { components: { schemas } } : {}) })

// The signals of a definition with one operation, and the names each matched.
const signalsOf = (path, method, op, schemas) => {
  const row = shapes.classify({ slug: 'x', def: oas3({ [path]: { [method]: op } }, schemas), unread: '' })
  assert.equal(row.ops, 1)
  return Object.fromEntries(Object.entries(row.found).map(([id, found]) => [id, found.names]))
}

const reads = (schema, path = '/files/{id}', schemas) =>
  signalsOf(path, 'get', { responses: answer(schema) }, schemas)


test('a transfer word with an expiry, a presign field or an operation word is a link', () => {
  assert.deepEqual(reads(props('id', 'download_url', 'expires_at')),
    { 'link-guess': ['download_url'], link: ['download_url'] })
  assert.deepEqual(reads(props('uploadUri', 'uploadHeaders')),
    { 'link-guess': ['uploadUri'], link: ['uploadUri'] })
  assert.deepEqual(reads(props('uploadUrl'), '/sources/generateUploadUrl'),
    { 'link-guess': ['uploadUrl'], link: ['uploadUrl'] })
})


test('an expiry is known under each name a definition gives it', () => {
  for (const name of ['expiresAt', 'expires', 'expiration_date', 'expireTime', 'expirationTime',
    'expirationDateTime', 'expires_in', 'ttl', 'upload_expires_at']) {
    assert.deepEqual(reads(props('upload_url', name)).link, ['upload_url'], name)
  }
  assert.equal(reads(props('upload_url', 'jobExpireTime')).link, undefined)
})


test('a transfer word alone is a weak link, and a URL with neither is none', () => {
  assert.deepEqual(reads(props('id', 'download_url')), { 'link-weak': ['download_url'] })
  assert.deepEqual(reads(props('id', 'html_url', 'avatar_url')), {})
})


test('an expiry beside a page, a callback or a configured address is no link', () => {
  assert.deepEqual(reads(props('url', 'headers', 'ttl')), { 'link-guess': ['url'] })
  assert.deepEqual(reads(props('contentUrl', 'expirationDateTime')), { 'link-guess': ['contentUrl'] })
  assert.deepEqual(reads(props('notificationUrl', 'expirationDateTime')), {})
})


test('an operation word speaks for a URL with no word of its own, unless one beside it has', () => {
  assert.deepEqual(reads(props('url', 'expiresAt'), '/files/{id}/signed-url').link, ['url'])
  assert.deepEqual(reads(props('contentUrl'), '/images/getImageUploadUrl').link, ['contentUrl'])
  assert.deepEqual(reads(props('fetchUrl', 'putUrl', 'fields'), '/pre-sign-attachment').link, ['putUrl'])
  assert.deepEqual(reads(props('selfLink'), '/buckets/{id}/addSignedUrlKey'), {})
})


test('a link is read on the record or in its envelope, and not in a list or deeper', () => {
  const file = props('download_url', 'expires_at')
  const under = (name, schema) => ({ type: 'object', properties: { [name]: schema } })
  assert.deepEqual(reads(under('data', file)).link, ['download_url'])
  for (const deeper of [
    { type: 'array', items: file },
    under('data', { type: 'array', items: file }),
    under('data', under('file', file)),
  ]) {
    assert.deepEqual(reads(deeper), { 'link-guess': ['download_url'] })
  }
})


test('references and compositions are read through, and a schema within itself ends', () => {
  const schemas = {
    File: { allOf: [props('download_url'), { $ref: '#/components/schemas/Expiring' }] },
    Expiring: props('expires_at'),
    Node: {
      type: 'object',
      properties: { download_url: TEXT, expires_at: TEXT, parent: { $ref: '#/components/schemas/Node' } },
    },
    Loop: { $ref: '#/components/schemas/Loop' },
  }
  assert.deepEqual(reads({ $ref: '#/components/schemas/File' }, '/a', schemas).link, ['download_url'])
  assert.deepEqual(reads({ $ref: '#/components/schemas/Node' }, '/a', schemas).link, ['download_url'])
  assert.deepEqual(reads({ $ref: '#/components/schemas/Loop' }, '/a', schemas), {})
  assert.deepEqual(reads({ $ref: '#/components/schemas/Gone' }, '/a', schemas), {})
})


test('alternatives are records of their own, each with the fields declared beside them', () => {
  for (const union of ['oneOf', 'anyOf']) {
    assert.deepEqual(reads({ [union]: [props('download_url'), props('expires_at')] }),
      { 'link-weak': ['download_url'] }, union)
    assert.deepEqual(reads({ ...props('expires_at'), [union]: [props('download_url'), props('state')] }).link,
      ['download_url'], union)
    assert.deepEqual(reads({ [union]: [props('download_url', 'expires_at'), { type: 'null' }] }).link,
      ['download_url'], union)
  }
})


test('an array within itself ends, and what else the answer holds is read', () => {
  const schemas = {
    Nested: { type: 'array', items: { $ref: '#/components/schemas/Nested' } },
    Holder: {
      type: 'object',
      properties: { rows: { $ref: '#/components/schemas/Nested' }, download_url: TEXT, expires_at: TEXT },
    },
  }
  assert.deepEqual(reads({ $ref: '#/components/schemas/Nested' }, '/a', schemas), {})
  assert.deepEqual(reads({ $ref: '#/components/schemas/Holder' }, '/a', schemas).link, ['download_url'])
})


test('an upload session is read by the names of its answer, or a parameter and a file', () => {
  assert.deepEqual(signalsOf('/items/{id}/createUploadSession', 'post',
    { responses: answer(props('uploadUrl', 'expirationDateTime', 'nextExpectedRanges')) }), {
    'link-guess': ['uploadUrl'], link: ['uploadUrl'], 'graph-session': ['uploadUrl'],
  })

  const google = { parameters: [{ name: 'uploadType', in: 'query', schema: TEXT }] }
  assert.deepEqual(signalsOf('/b/{bucket}/o', 'get', google), { 'google-name': ['uploadType'] })
  assert.deepEqual(signalsOf('/b/{bucket}/o', 'post', {
    ...google,
    requestBody: { content: { 'application/octet-stream': { schema: props('name') } } },
  }), { 'google-name': ['uploadType'], 'google-session': ['uploadType'] })
})


test('a part is a file with a range or a number, and a page of parts is none', () => {
  const file = { requestBody: { content: { 'application/octet-stream': { schema: { type: 'string', format: 'binary' } } } } }
  const at = (name, place) => ({ parameters: [{ name, in: place, schema: TEXT }] })
  assert.deepEqual(signalsOf('/uploads/{id}', 'put', { ...file, ...at('Content-Range', 'header') }),
    { 'range-part': ['Content-Range'] })
  assert.deepEqual(signalsOf('/uploads/{id}/parts/{partNumber}', 'put', { ...file, ...at('partNumber', 'path') }),
    { 'numbered-part': ['partNumber'] })
  assert.deepEqual(signalsOf('/videos', 'post', { ...file, ...at('part', 'query') }), {})
  assert.deepEqual(signalsOf('/issues/{index}/assets', 'post', { ...file, ...at('index', 'path') }), {})
  assert.deepEqual(signalsOf('/parts/{partNumber}', 'put', at('partNumber', 'path')), {})
})


test('a completion lists its parts, whatever else a commit lists', () => {
  const commits = (list) => ({
    requestBody: {
      content: {
        'application/json': { schema: { type: 'object', properties: { [list]: { type: 'array', items: TEXT } } } },
      },
    },
  })
  assert.deepEqual(signalsOf('/uploads/{id}/commit', 'post', commits('parts')), { 'parts-commit': ['parts'] })
  assert.deepEqual(signalsOf('/repos/{id}/commits', 'post', commits('parents')), {})
  assert.deepEqual(signalsOf('/kits', 'post', commits('parts')), {})
})


test('Swagger 2 answers, bodies and form fields are read as OpenAPI 3 ones are', () => {
  const row = shapes.classify({
    slug: 'x',
    unread: '',
    def: {
      swagger: '2.0',
      paths: {
        '/exports': { post: { responses: { 201: { schema: props('download_url', 'expires') } } } },
        '/uploads/{id}': {
          parameters: [{ name: 'part_number', in: 'query', type: 'integer' }],
          put: { parameters: [{ name: 'file', in: 'formData', type: 'file' }] },
        },
      },
    },
  })
  assert.deepEqual([row.ops, Object.keys(row.found)], [2, ['link-guess', 'link', 'numbered-part']])
})


test('a Swagger 2 body is a file by the media types it takes, the operation\'s before the document\'s', () => {
  const found = (consumes, own, schema = TEXT) => {
    const row = shapes.classify({
      slug: 'x',
      unread: '',
      def: {
        swagger: '2.0',
        ...(consumes ? { consumes } : {}),
        paths: {
          '/uploads/{id}': {
            put: {
              ...(own ? { consumes: own } : {}),
              parameters: [{ name: 'partNumber', in: 'query', type: 'integer' }, { name: 'body', in: 'body', schema }],
            },
          },
        },
      },
    })
    return Object.keys(row.found)
  }
  const FILE = ['application/octet-stream']
  const JSON_ONLY = ['application/json']
  assert.deepEqual(found(undefined, FILE), ['numbered-part'])
  assert.deepEqual(found(FILE, undefined), ['numbered-part'])
  assert.deepEqual(found(FILE, JSON_ONLY), [])
  assert.deepEqual(found(JSON_ONLY, undefined), [])
  assert.deepEqual(found(undefined, undefined), [])
})


test('a scan reads one definition for each file or folder, and names what it could not read', () => {
  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'transfer-shapes-'))
  try {
    const def = JSON.stringify(oas3({ '/a': { get: { responses: answer(props('download_url', 'ttl')) } } }))
    Fs.writeFileSync(Path.join(dir, 'acme__files.json'), def)
    Fs.writeFileSync(Path.join(dir, 'acme__mail.json'), def)
    Fs.writeFileSync(Path.join(dir, 'broken.json'), '{')
    Fs.writeFileSync(Path.join(dir, 'notes.txt'), 'no definition')
    const files = shapes.scanFiles(dir)
    assert.deepEqual(files.map((row) => [row.slug, row.ops, '' === row.note]),
      [['acme__files', 1, true], ['acme__mail', 1, true], ['broken', 0, false]])
    assert.deepEqual(shapes.tally(files).link, { ops: 2, apis: 2, providers: 1 })
    assert.deepEqual(shapes.totalsOf(files), { apis: 3, ops: 2, unread: 1 })

    Fs.mkdirSync(Path.join(dir, 'api', 'acme'), { recursive: true })
    Fs.writeFileSync(Path.join(dir, 'api', 'acme', 'acme.json'), def)
    assert.deepEqual(shapes.scanCorpus(dir).map((row) => [row.slug, row.ops]), [['acme', 1]])

    const listed = run('--files', dir, '--list', 'link')
    assert.deepEqual([listed.status, listed.stdout],
      [0, 'acme__files 1 download_url\nacme__mail 1 download_url\n'])
  }
  finally { Fs.rmSync(dir, { recursive: true, force: true }) }
})


test('the committed snapshot holds only APIs with a signal, in order, and is what the report reads', () => {
  const snap = shapes.readSnapshot()
  assert.match(snap.taken, /^\d{4}-\d{2}-\d{2}$/)
  assert.equal(snap.source, shapes.SOURCE)
  assert.deepEqual(snap.rows.map((row) => row.slug), snap.rows.map((row) => row.slug).sort())
  for (const row of snap.rows) {
    const ids = Object.keys(row.found)
    assert.ok(0 < ids.length && ids.every((id) => Object.hasOwn(shapes.SIGNALS, id)), row.slug)
  }
  const out = run()
  assert.equal(out.status, 0, out.stderr)
  assert.equal(out.stdout, shapes.report(snap, 'snapshot ' + snap.taken) + '\n')
  for (const [id, n] of Object.entries(shapes.tally(snap.rows))) assert.ok(0 < n.ops, id)
})


test('a wrong option prints the usage and exits 2', () => {
  for (const args of [['--list', 'nothing'], ['--files'], ['--write'], ['--bogus'], ['--taken', 'today'],
    ['--files', 'a', '--corpus', 'b'], ['--corpus', '/nonexistent']]) {
    const out = run(...args)
    assert.equal(out.status, 2, args.join(' '))
    assert.match(out.stderr, /usage: node tools\/transfer-shapes\.cjs/)
  }
})
