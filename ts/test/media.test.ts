
import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { existsSync, readdirSync, readFileSync } from 'node:fs'
import Path from 'node:path'

import { memfs } from 'memfs'
import { transform } from 'sucrase'

import * as struct from '@voxgig/struct'

import { SdkGen, configDefinition, bodyNote, opRawBody } from '../dist/sdkgen'

import { STAGE, SCAFFOLD, makeLog, layeredFs, makeModel, makeRoot } from './generateharness'
import { jsSchema, loadBase, loadFeature, sandboxLoad, schema, transformRequest } from './featureharness'
import { MEDIA_MODEL } from './mediaprobes'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')


function loadTs(rel: string, shims: Record<string, any> = {}): any {
  const file = Path.join(TM, rel)
  const js = transform(readFileSync(file, 'utf8'), {
    transforms: ['typescript', 'imports'],
    filePath: file,
  }).code

  const req = (p: string) => p in shims ? shims[p] : '../types' === p ? {} :
    /(^|\/)Schema$/.test(p) ? schema() : p.startsWith('.') ?
    loadTs(Path.relative(TM, Path.resolve(Path.dirname(file), p)) + '.ts', shims) : require(p)

  const mod: any = { exports: {} }
  const fn = new Function('exports', 'require', 'module', '__dirname', '__filename', js)
  fn(mod.exports, req, mod, Path.dirname(file), file)
  return mod.exports
}


const STEPS = ['Param', 'PrepareHeaders', 'PrepareBody', 'PrepareQuery', 'TransformRequest',
  'MakeFetchDef']

jsSchema()
const PIPES: Record<string, any> = {
  ts: Object.assign({}, ...STEPS.map((s) => loadTs('ts/src/utility/' + s + 'Utility.ts'))),
  js: Object.assign({}, ...STEPS.map((s) =>
    require(Path.join(TM, 'js', 'src', 'utility', s + 'Utility.js')))),
}


const CODECS: Record<string, any> = {
  ts: loadTs('ts/src/utility/codec/MultipartCodec.ts'),
  js: require(Path.join(TM, 'js', 'src', 'utility', 'codec', 'MultipartCodec.js')),
}


const TRANSFORM = { req: '`reqdata`', res: '`body`' }

const CATAAS = {
  kind: 'json', media: 'application/json', alternatives: [
    { kind: 'raw', media: 'image/jpeg', binary: true },
    { kind: 'raw', media: 'image/png', binary: true },
    { kind: 'raw', media: 'text/html' },
  ],
}

const IMAGES = {
  kind: 'raw', media: 'image/jpeg', binary: true, alternatives: [
    { kind: 'raw', media: 'image/png', binary: true },
    { kind: 'raw', media: 'text/html' },
  ],
}

const UPLOAD = {
  kind: 'raw', media: 'application/pdf', binary: true, alternatives: [
    { kind: 'raw', media: 'image/png', binary: true },
  ],
}


// One point per case, as apidef writes it, made runtime config by
// configDefinition, the function every generated SDK's config comes from.
function point(opname: string, extra: any): any {
  const model = {
    const: { Name: 'Media' },
    main: {
      kit: {
        entity: {
          cat: {
            name: 'cat', fields: {},
            op: {
              [opname]: {
                name: opname, points: [{
                  m: 'create' === opname ? 'POST' : 'GET', o: '/cat/{id}',
                  s: [{ lit: 'cat' }, { var: 'id' }],
                  g: {
                    params: [{ k: 'param', n: 'id', or: 'id', r: true, t: '`$STRING`' }],
                    header: [
                      { k: 'header', n: 'accept', or: 'Accept', r: false, t: '`$STRING`' },
                      { k: 'header', n: 'content_type', or: 'Content-Type', r: false, t: '`$STRING`' },
                    ],
                  },
                  q: { exist: ['id'] },
                  t: TRANSFORM,
                  ...extra,
                }],
              },
            },
          },
        },
        config: { headers: {} },
        info: { servers: [{ url: 'https://api.test' }] },
      },
    },
  }
  return configDefinition(model as any).def.entity.cat.op[opname].points[0]
}


const DEFAULT_HEADERS = { 'content-type': 'application/json' }


// A call through the shipped templates, as makeSpec and makeRequest run them,
// stopping at the definition the fetcher would be given.
function call(lang: string, opname: string, pt: any, args: any, headers: any = DEFAULT_HEADERS) {
  const pipe = PIPES[lang]
  const input = 'create' === opname || 'update' === opname || 'patch' === opname ? 'data' : 'match'

  const ctx: any = {
    out: {},
    op: { name: opname, input, points: [pt] },
    point: pt,
    client: { options: () => ({ headers: struct.clone(headers) }) },
    utility: {
      struct,
      transformRequest: pipe.transformRequest,
      codec: { multipart: CODECS[lang].encodeMultipart },
      multipartBoundary: () => 'B',
      makeUrl: () => 'https://api.test/cat/c1',
      makeError: (_c: any, err: any) => { throw err },
    },
    match: {},
    data: {},
    reqmatch: 'match' === input ? args : {},
    reqdata: 'data' === input ? args : {},
    result: {},
    error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
  }

  ctx.spec = { method: pt.method, headers: pipe.prepareHeaders(ctx) }
  ctx.spec.body = pipe.prepareBody(ctx)

  return pipe.makeFetchDef(ctx)
}


const BYTES = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x00, 0x0d, 0x0a, 0xff])


describe('media: the config carries what a point declares', () => {

  test('rb and rs reach the runtime point as body and response', () => {
    const pt = point('create', { rb: UPLOAD, rs: CATAAS })
    deepStrictEqual(pt.body, UPLOAD)
    deepStrictEqual(pt.response, CATAAS)
  })

  test('a point without them carries neither', () => {
    const pt = point('load', {})
    strictEqual('body' in pt, false)
    strictEqual('response' in pt, false)
  })
})


describe('media: Accept follows the success response', () => {

  for (const lang of Object.keys(PIPES)) {

    test(lang + ': JSON beside images and HTML asks for JSON alone', () => {
      const def = call(lang, 'load', point('load', { rs: CATAAS }), { id: 'c1' })
      strictEqual(def.headers.accept, 'application/json')
    })

    test(lang + ': a JSON-only response asks for JSON', () => {
      const def = call(lang, 'load', point('load', { rs: { kind: 'json', media: 'application/json' } }),
        { id: 'c1' })
      strictEqual(def.headers.accept, 'application/json')
    })

    test(lang + ': a +json type is asked for as declared', () => {
      const def = call(lang, 'load',
        point('load', { rs: { kind: 'json', media: 'application/vnd.cat+json' } }), { id: 'c1' })
      strictEqual(def.headers.accept, 'application/vnd.cat+json')
    })

    test(lang + ': no JSON asks for every declared type, in order', () => {
      const def = call(lang, 'load', point('load', { rs: IMAGES }), { id: 'c1' })
      strictEqual(def.headers.accept, 'image/jpeg, image/png, text/html')
    })

    test(lang + ': no declared response body sends no Accept', () => {
      const def = call(lang, 'load', point('load', {}), { id: 'c1' })
      deepStrictEqual(def.headers, { 'content-type': 'application/json' })
    })

    test(lang + ': the client option wins, whatever its case', () => {
      const def = call(lang, 'load', point('load', { rs: CATAAS }), { id: 'c1' },
        { Accept: 'image/png' })
      deepStrictEqual(def.headers, { Accept: 'image/png' })
    })

    test(lang + ': a header argument wins', () => {
      const def = call(lang, 'load', point('load', { rs: CATAAS }), { id: 'c1', accept: 'text/html' })
      strictEqual(def.headers.accept, 'text/html')
    })
  }
})


describe('media: a raw request body is sent as given', () => {

  for (const lang of Object.keys(PIPES)) {

    test(lang + ': bytes go out unencoded, under the declared type', () => {
      const def = call(lang, 'create', point('create', { rb: UPLOAD, rs: CATAAS }),
        { id: 'c1', name: 'a.png', $body: BYTES })
      strictEqual(def.body, BYTES)
      deepStrictEqual(Buffer.from(def.body), BYTES)
      strictEqual(def.headers['content-type'], 'application/pdf')
      strictEqual(def.headers.accept, 'application/json')
      strictEqual(def.duplex, undefined)
    })

    test(lang + ': a content-type the client sets is kept', () => {
      const def = call(lang, 'create', point('create', { rb: UPLOAD }),
        { id: 'c1', $body: BYTES }, { 'Content-Type': 'image/png' })
      deepStrictEqual(def.headers, { 'Content-Type': 'image/png' })
    })

    test(lang + ': a caller content-type wins over a default beside it', () => {
      const def = call(lang, 'create', point('create', { rb: UPLOAD }),
        { id: 'c1', $body: BYTES }, { 'content-type': 'application/json', 'Content-Type': 'image/png' })
      deepStrictEqual(def.headers, { 'Content-Type': 'image/png' })
    })

    test(lang + ': a content-type header argument wins', () => {
      const def = call(lang, 'create', point('create', { rb: UPLOAD }),
        { id: 'c1', content_type: 'image/png', $body: BYTES })
      deepStrictEqual(def.headers, { 'content-type': 'image/png' })
      deepStrictEqual(Buffer.from(def.body), BYTES)
    })

    test(lang + ': typed arrays, ArrayBuffers and Blobs pass through', () => {
      const pt = point('create', { rb: UPLOAD })
      const u8 = new Uint8Array(BYTES)
      strictEqual(call(lang, 'create', pt, { $body: u8 }).body, u8)
      const ab = u8.buffer
      strictEqual(call(lang, 'create', pt, { $body: ab }).body, ab)
      const blob = new Blob([BYTES])
      strictEqual(call(lang, 'create', pt, { $body: blob }).body, blob)
    })

    test(lang + ': a stream passes through, half duplex', () => {
      const stream = new ReadableStream({ start(c) { c.enqueue(BYTES); c.close() } })
      const def = call(lang, 'create', point('create', { rb: UPLOAD }), { $body: stream })
      strictEqual(def.body, stream)
      strictEqual(def.duplex, 'half')
    })

    test(lang + ': text is sent as the string it is', () => {
      const def = call(lang, 'create', point('create', {
        rb: { kind: 'raw', media: 'text/plain', alternatives: [{ kind: 'raw', media: 'text/x-markdown' }] },
      }), { $body: '# Title' })
      strictEqual(def.body, '# Title')
      strictEqual(def.headers['content-type'], 'text/plain')
    })

    test(lang + ': without $body nothing is sent, and no field leaks', () => {
      const def = call(lang, 'create', point('create', { rb: UPLOAD }), { id: 'c1', name: 'a.png' })
      strictEqual(def.body, undefined)
      strictEqual('body' in def, false)
    })
  }
})


describe('media: every other body is JSON, as before', () => {

  for (const lang of Object.keys(PIPES)) {

    test(lang + ': no rb sends the data as JSON', () => {
      const def = call(lang, 'create', point('create', {}), { id: 'c1', name: 'Tom' })
      deepStrictEqual(JSON.parse(def.body), { name: 'Tom' })
      deepStrictEqual(def.headers, { 'content-type': 'application/json' })
    })

    test(lang + ': a declared JSON type replaces the default', () => {
      const def = call(lang, 'create', point('create', {
        rb: { kind: 'json', media: 'application/merge-patch+json' },
      }), { id: 'c1', name: 'Tom' })
      deepStrictEqual(JSON.parse(def.body), { name: 'Tom' })
      deepStrictEqual(def.headers, { 'content-type': 'application/merge-patch+json' })
    })

    test(lang + ': a multipart body is encoded, not sent as JSON', () => {
      const def = call(lang, 'create', point('create', {
        rb: { kind: 'multipart', media: 'multipart/form-data', fields: [{ name: 'file', binary: true }] },
      }), { id: 'c1', name: 'Tom' })
      strictEqual(def.headers['content-type'], 'multipart/form-data; boundary=B')
      strictEqual(Buffer.from(def.body).toString(),
        '--B\r\nContent-Disposition: form-data; name="name"\r\n\r\nTom\r\n--B--\r\n')
    })

    test(lang + ': a request with no point sets neither header', () => {
      const pipe = PIPES[lang]
      const ctx: any = {
        client: { options: () => ({ headers: { 'content-type': 'application/json' } }) },
        utility: { struct },
      }
      deepStrictEqual(pipe.prepareHeaders(ctx), { 'content-type': 'application/json' })
    })
  }
})


// The query a call sends, from the same shipped templates.
function query(lang: string, pt: any, args: any): Record<string, any> {
  return PIPES[lang].prepareQuery({ point: pt, reqmatch: args, reqdata: {}, utility: { struct } })
}

test('the config leaves out which fields of a form its body requires', () => {
  const form = (...fields: any[]) => ({ kind: 'form', media: 'application/x-www-form-urlencoded', fields })
  const said = form({ name: 'code', required: true }, { name: 'scope', join: ' ' })
  const kept = form({ name: 'code' }, { name: 'scope', join: ' ' })
  const json = { kind: 'json', media: 'application/json' }
  deepStrictEqual(point('create', { rb: said }).body, kept)
  deepStrictEqual(point('create', { rb: { ...json, alternatives: [said] } }).body, { ...json, alternatives: [kept] })
  deepStrictEqual(point('create', { rs: json }).response, json)
  strictEqual('body' in point('create', {}), false)
})


const SEARCH = { m: 'POST', o: '/cat/search', s: [{ lit: 'cat' }, { lit: 'search' }] }
const PAGE = { k: 'query', n: 'page', or: 'page', r: false, t: '`$STRING`' }


describe('media: a list, load or remove sends the fields its body declares', () => {

  test('the config gives such a point the fields its body declares', () => {
    deepStrictEqual(point('list', { ...SEARCH, bf: ['range', 'limit'] }).fields, ['range', 'limit'])
    deepStrictEqual(point('load', { m: 'POST', bf: ['detail'] }).fields, ['detail'])
    deepStrictEqual(point('remove', { m: 'POST', bf: ['id'] }).fields, ['id'])
    deepStrictEqual(point('remove', { m: 'DELETE', bf: ['token'] }).fields, ['token'])
  })

  test('a DELETE sends a body only where the call gives a field of it', () => {
    const body = (more: any) => point('remove', { m: 'DELETE', ...more }).body
    deepStrictEqual(body({ bf: ['token'] }), { kind: 'none' })
    deepStrictEqual(body({ bf: ['token'], rb: { kind: 'json', media: 'application/vnd.x+json' } }),
      { kind: 'json', media: 'application/vnd.x+json' })
    strictEqual(body({ bf: false }), undefined)
    strictEqual(point('remove', { m: 'POST', bf: ['token'] }).body, undefined)
  })

  test('a GET, a create and a point that declares no body carry none', () => {
    strictEqual('fields' in point('list', { bf: ['range'] }), false)
    strictEqual('fields' in point('create', { bf: ['name'] }), false)
    strictEqual('fields' in point('list', { m: 'POST' }), false)
    strictEqual('fields' in point('list', { m: 'POST', bf: [] }), false)
  })

  for (const lang of Object.keys(PIPES)) {

    test(lang + ': a search sends its filters as JSON, and the rest in the query', () => {
      const pt = point('list', { ...SEARCH, g: { query: [PAGE] }, bf: ['range', 'limit'] })
      const args = { range: '1h', limit: 5, page: '2', other: 'x' }
      deepStrictEqual(JSON.parse(call(lang, 'list', pt, args).body), { range: '1h', limit: 5 })
      deepStrictEqual(query(lang, pt, args), { page: '2', other: 'x' })
    })

    test(lang + ': a remove sends the id its body declares, and no query', () => {
      const pt = point('remove', { m: 'POST', o: '/cat/delete', s: [{ lit: 'cat' }, { lit: 'delete' }],
        g: {}, bf: ['id'] })
      deepStrictEqual(JSON.parse(call(lang, 'remove', pt, { id: 'c1' }).body), { id: 'c1' })
      deepStrictEqual(query(lang, pt, { id: 'c1' }), {})
    })

    test(lang + ': a path parameter stays in the path, though the body names it', () => {
      const pt = point('load', { m: 'POST', bf: ['id', 'detail'] })
      const args = { id: 'c1', detail: 'full' }
      deepStrictEqual(JSON.parse(call(lang, 'load', pt, args).body), { detail: 'full' })
      deepStrictEqual(query(lang, pt, args), {})
    })

    test(lang + ': a query argument the body also declares goes to both', () => {
      const pt = point('list', { ...SEARCH, g: { query: [PAGE] }, bf: ['range', 'page'] })
      const args = { range: '1h', page: '2' }
      deepStrictEqual(JSON.parse(call(lang, 'list', pt, args).body), { range: '1h', page: '2' })
      deepStrictEqual(query(lang, pt, args), { page: '2' })
    })

    test(lang + ': no field given sends an empty JSON object', () => {
      const pt = point('list', { ...SEARCH, bf: ['range'] })
      deepStrictEqual(JSON.parse(call(lang, 'list', pt, {}).body), {})
    })

    test(lang + ': a list on GET sends no body, as before', () => {
      const pt = point('list', { bf: ['range'] })
      const def = call(lang, 'list', pt, { id: 'c1', range: '1h' })
      strictEqual(def.body, undefined)
      deepStrictEqual(query(lang, pt, { id: 'c1', range: '1h' }), { range: '1h' })
    })
  }
})


describe('media: the generator', () => {

  const op = (rb: any) => ({ points: [{ m: 'POST', o: '/x', rb }] })

  test('a raw body is found on an active point only', () => {
    deepStrictEqual(opRawBody(op(UPLOAD)), UPLOAD)
    strictEqual(opRawBody(op({ kind: 'json', media: 'application/json' })), undefined)
    strictEqual(opRawBody({ points: [{ a: false, rb: UPLOAD }] }), undefined)
  })

  test('the reference note names $body, the type, and the alternatives', () => {
    const note = bodyNote(op(UPLOAD), { values: 'bytes' })
    ok(note.includes('`$body`'), note)
    ok(note.includes('`application/pdf`'), note)
    ok(note.includes('`image/png`'), note)
  })

  test('a target that cannot send bytes says so', () => {
    const note = bodyNote(op(UPLOAD), { values: 'text', binary: false })
    ok(note.includes('cannot send'), note)
    strictEqual(bodyNote(op({ kind: 'raw', media: 'text/plain' }), { values: 'text', binary: false })
      .includes('cannot send'), false)

    const upload = { o: '/pet/{petId}/image', rb: UPLOAD }
    const sent = (action: string, ...points: any[]) =>
      bodyNote({ points }, { values: 'text', binary: false }, action)
    const rest = ' takes a binary `application/pdf` body, which this SDK cannot send yet.\n\n'
    strictEqual(sent('image', { ...upload, q: { $action: 'image' } }), 'A call of `image`' + rest)
    strictEqual(sent('', { o: '/pet', rb: { kind: 'json', media: 'application/json' } }, upload),
      'A call to `/pet/{petId}/image`' + rest)
  })

  test('a raw body is found behind a multipart point', () => {
    const multipart = { kind: 'multipart', media: 'multipart/form-data', fields: [{ name: 'file', binary: true }] }
    const two = { points: [{ a: true, rb: multipart }, { a: true, rb: UPLOAD }] }
    deepStrictEqual(opRawBody(two), UPLOAD)
    const note = bodyNote(two, { values: 'bytes' })
    ok(note.includes('pass it as `$body`, bytes.'), note)
    ok(note.includes('Its other endpoints declare `multipart/form-data` bodies, which this SDK sends as JSON.'), note)
    ok(!bodyNote(op(UPLOAD), { values: 'bytes' }).includes('other endpoints'))
  })

  test('the note names the endpoint it holds for, and leaves an action out', () => {
    const FORM = { kind: 'form', media: 'application/x-www-form-urlencoded' }
    const PARTS = { kind: 'multipart', media: 'multipart/form-data' }
    const JSON_BODY = { kind: 'json', media: 'application/json' }
    const target = { values: 'text', tier: 'encoded' }
    const note = (...points: any[]) => bodyNote({ points }, target)
    const list = { o: '/pet', rb: JSON_BODY }

    strictEqual(note(list, { o: '/pet/{petId}', rb: FORM }),
      'A call to `/pet/{petId}` sends its data form-encoded, as `' + FORM.media + '`.\n\n')
    strictEqual(note(list, { o: '/pet/{petId}', rb: FORM }, { o: '/pet/form', rb: FORM }),
      'A call to `/pet/{petId}` or `/pet/form` sends its data form-encoded, as `' + FORM.media + '`.\n\n')
    ok(note(list, { o: '/pet/raw', rb: { kind: 'raw', media: 'text/plain' } })
      .startsWith('A call to `/pet/raw` sends its body unencoded, as `text/plain`: pass it as `$body`, text.'))
    strictEqual(note({ o: '/pet', rb: FORM }), 'Sends its data form-encoded, as `' + FORM.media + '`.\n\n')
    strictEqual(note(list, { o: '/pet/import', rb: PARTS, q: { $action: 'import' } }), '')
    ok(note({ o: '/pet/import', rb: PARTS, q: { $action: 'import' } }).includes('multipart'))
  })

  test('the note says a stream is read in full, where a target accepts one', () => {
    const note = bodyNote(op(UPLOAD), { values: 'bytes or a stream', once: 'a stream' })
    ok(note.includes('bytes or a stream. A stream is read in full before the request is sent, so that a retry sends the same bytes.'), note)
    ok(!bodyNote(op(UPLOAD), { values: 'bytes' }).includes('read in full'))
  })

  test('a multipart body is noted as sent as JSON', () => {
    ok(bodyNote(op({ kind: 'multipart', media: 'multipart/form-data' }), { values: 'x' })
      .includes('as JSON'))
    strictEqual(bodyNote(op({ kind: 'json', media: 'application/json' }), { values: 'x' }), '')
    strictEqual(bodyNote(op(undefined), { values: 'x' }), '')
  })
})


// The targets whose `$body` may be a stream, which is read once.
const STREAMS = ['clojure', 'csharp', 'go', 'java', 'js', 'kotlin', 'perl', 'php', 'py', 'rb', 'scala', 'ts']


describe('media: every target documents a raw body', () => {

  test('the reference names $body for each raw create and update', async () => {
    const cmpdir = Path.join(SCAFFOLD, 'src', 'cmp')
    const targets = readdirSync(cmpdir)
      .filter((t) => existsSync(Path.join(cmpdir, t, 'ReadmeRef_' + t + '.ts')))
      .sort()
    ok(20 <= targets.length, 'expected every bundled target, got ' + targets.length)

    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
    const cwd = process.cwd()
    process.chdir(SCAFFOLD)
    try {
      await sdkgen.generate({ model: makeModel(targets, undefined, MEDIA_MODEL), root: makeRoot() })
    }
    finally {
      process.chdir(cwd)
    }

    const out = vol.toJSON() as Record<string, string>
    const missing: string[] = []
    for (const target of targets) {
      const ref = Object.entries(out).find(([p]) =>
        Path.relative(STAGE, p).split(Path.sep).join('/') === target + '/REFERENCE.md')
      const text = String(ref?.[1] ?? '')
      const notes = text.split('\n').filter((line) => line.includes('pass it as `$body`'))
      const once = notes.filter((n) => n.includes('is read in full before the request is sent')).length
      if (2 !== notes.length ||
        !notes.some((n) => n.includes('`application/pdf`') && n.includes('`image/png`')) ||
        !notes.some((n) => n.includes('`text/plain`')) ||
        (STREAMS.includes(target) ? 2 : 0) !== once) {
        missing.push(target + ': ' + JSON.stringify(notes))
      }
    }
    deepStrictEqual(missing, [])
  })
})


describe('media: a stream body is read once', () => {

  // What the SDK's own types module gives makeRequest.
  const TYPES = {
    Response: class { constructor(o: any) { Object.assign(this, o || {}) } },
    Result: class { constructor(o: any) { Object.assign(this, o || {}) } },
  }

  const REQUEST: Record<string, any> = {
    ts: loadTs('ts/src/utility/MakeRequestUtility.ts', { '../types': TYPES }),
    js: require(Path.join(TM, 'js', 'src', 'utility', 'MakeRequestUtility.js')),
  }

  const RETRY: Record<string, any> = {
    ts: loadFeature('retry'),
    js: require(Path.join(TM, 'js', 'src', 'feature', 'retry', 'RetryFeature.js')).RetryFeature,
  }

  // A transport that consumes a stream body, as fetch does, and fails the
  // first attempt so that retry makes a second.
  function transport(seen: Buffer[]) {
    let attempt = 0
    return async (_ctx: any, _url: string, fetchdef: any) => {
      let body = fetchdef.body
      if (null != body && 'function' === typeof body[Symbol.asyncIterator]) {
        const chunks: Buffer[] = []
        for await (const chunk of body) {
          chunks.push(Buffer.from(chunk))
        }
        body = Buffer.concat(chunks)
      }
      seen.push(Buffer.from(body))
      return 0 === attempt++ ?
        { status: 503, statusText: 'Unavailable', headers: {}, json: async () => null } :
        { status: 200, statusText: 'OK', headers: {}, json: async () => ({}) }
    }
  }

  for (const lang of Object.keys(PIPES)) {
    test(lang + ': a retry sends the same bytes again', async () => {
      const seen: Buffer[] = []
      const utility: any = {
        struct,
        fetcher: transport(seen),
        makeFetchDef: PIPES[lang].makeFetchDef,
        makeUrl: () => 'https://api.test/cat/c1',
      }
      const retry = new RETRY[lang]()
      retry.init({ client: {}, utility }, { active: true, retries: 1, minDelay: 1, jitter: false, sleep: async () => { } })

      const stream = new ReadableStream({
        start(c) { c.enqueue(BYTES.subarray(0, 3)); c.enqueue(BYTES.subarray(3)); c.close() },
      })
      const ctx: any = {
        out: {}, ctrl: {}, utility,
        spec: { method: 'POST', headers: { 'content-type': 'application/pdf' }, body: stream },
        error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
      }

      const response = await REQUEST[lang].makeRequest(ctx)
      strictEqual(response.err, undefined)
      strictEqual(response.status, 200)
      strictEqual(seen.length, 2, 'one failure, one retry')
      deepStrictEqual(seen[0], BYTES)
      deepStrictEqual(seen[1], BYTES, 'the retry sent the same bytes')
    })

    test(lang + ': bytes and text still go out as they are', async () => {
      const seen: Buffer[] = []
      const utility: any = {
        struct, fetcher: transport(seen), makeFetchDef: PIPES[lang].makeFetchDef,
        makeUrl: () => 'https://api.test/cat/c1',
      }
      const ctx: any = {
        out: {}, ctrl: {}, utility,
        spec: { method: 'POST', headers: {}, body: BYTES },
        error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
      }
      await REQUEST[lang].makeRequest(ctx)
      deepStrictEqual(seen, [BYTES])
    })
  }
})


// Where each target's validate and test features live.
const VALIDATE_FEATURES = [
  'c/feature/validate.c', 'clojure/src/sdk/features.clj', 'cpp/feature/validate.hpp',
  'csharp/feature/ValidateFeature.cs', 'elixir/lib/projectname/feature/validate.ex',
  'go/feature/validate_feature.go', 'java/feature/ValidateFeature.java',
  'js/src/feature/validate/ValidateFeature.js', 'kotlin/feature/ValidateFeature.kt',
  'lua/feature/validate_feature.lua', 'ocaml/sdk_features.ml', 'perl/feature/validate_feature.pm',
  'php/feature/ValidateFeature.php', 'py/pkg/feature/validate_feature.py',
  'rb/feature/validate_feature.rb', 'rust/feature/validate.rs', 'scala/feature/ValidateFeature.scala',
  'swift/Sources/ProjectNameSDK/feature/ValidateFeature.swift',
  'ts/src/feature/validate/ValidateFeature.ts', 'zig/feature/validate.zig',
]

const TEST_FEATURES = VALIDATE_FEATURES.map((rel) => rel
  .replace('validate_feature', 'test_feature').replace('ValidateFeature', 'TestFeature')
  .replace('/validate/', '/test/').replace('/validate.', '/test.'))

const COMMENT = /^\s*(\/\/|#|--|;;|\(\*|\*)/


describe('media: $body is not a record field', () => {

  test('ts: validate strict accepts $body beside the fields', () => {
    const { ValidateFeature } = sandboxLoad(Path.join(TM, 'ts/src/feature/validate/ValidateFeature.ts'), {
      '../base/BaseFeature': { BaseFeature: loadBase() },
      '../../types': {},
      '../../ProjectNameSDK': {},
      '../../Schema': { ENTITYSPEC: { cat: { op: { create: { name: '`$STRING`' } } } } },
      '../../utility/TransformRequestUtility': transformRequest,
    })
    const validate = new ValidateFeature()
    validate.init({ client: {} }, { active: true, strict: true })

    const ctx = (reqdata: any) => ({
      op: { name: 'create', entity: 'cat' }, entity: { name: 'cat' }, out: {}, data: {}, reqdata,
      utility: { struct },
      error: (code: string, msg: string) => Object.assign(new Error(msg), { code }),
    })
    strictEqual(validate.PreSpec(ctx({ name: 'Tom', $body: BYTES })), undefined)
    strictEqual(validate.PreSpec(ctx({ name: 'Tom', $action: 'feed', $body: BYTES })), undefined)

    const err = validate.PreSpec(ctx({ name: 'Tom', extra: 1 }))
    ok(err instanceof Error && err.message.includes('extra'), 'strict still rejects an unknown field: ' + err)
  })

  test('every validate feature drops $body where it drops $action', () => {
    strictEqual(VALIDATE_FEATURES.length, 20)
    const missing: string[] = []
    for (const rel of VALIDATE_FEATURES) {
      const lines = readFileSync(Path.join(TM, rel), 'utf8').split('\n')
      const paired = lines.some((line, i) => line.includes('$action') && !COMMENT.test(line) &&
        [lines[i + 1], lines[i + 2]].some((next) => null != next && next.includes('$body') && !COMMENT.test(next)))
      if (!paired) {
        missing.push(rel)
      }
    }
    deepStrictEqual(missing, [])
  })

  test('every test feature keeps $body out of its records', () => {
    const missing: string[] = []
    for (const rel of TEST_FEATURES) {
      const lines = readFileSync(Path.join(TM, rel), 'utf8').split('\n')
      if (!lines.some((line) => line.includes('$body') && !COMMENT.test(line))) {
        missing.push(rel)
      }
    }
    deepStrictEqual(missing, [])
  })
})
