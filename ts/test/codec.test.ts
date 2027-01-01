
import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { readFileSync, existsSync, readdirSync, statSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'

import * as struct from '@voxgig/struct'

import { CLEAN_DEFAULTS, schema } from './featureharness'
import { CODEC_CASES, CodecCase } from './codeccases'


// The shipped ts and js body codecs, run for real: what each sends for a
// form or multipart body, how a raw response is read to a bound, and what a
// binary handle runs. CODEC_TM points the suite at another scaffold tree.

const TM = process.env.CODEC_TM || Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')

const OPTSPEC = { limit: { buffer: 16777216 }, clean: CLEAN_DEFAULTS }


// A loader for one target's src tree: relative imports resolve inside it and
// share one module cache, so a class is the same class everywhere.
function loader(lang: string): (rel: string) => any {
  const cache: Record<string, any> = {}
  const root = Path.join(TM, lang, 'src')

  const load = (file: string): any => {
    if (null != cache[file]) {
      return cache[file].exports
    }
    const mod: any = { exports: {} }
    cache[file] = mod
    const code = transform(readFileSync(file, 'utf8'), {
      transforms: ['typescript', 'imports'],
      filePath: file,
    }).code
    const req = (p: string) => {
      if (/(^|\/)types$/.test(p)) return {}
      if (/(^|\/)Schema$/.test(p)) return schema({ OPTSPEC })
      if (!p.startsWith('.')) return require(p)
      const base = Path.resolve(Path.dirname(file), p)
      const found = [base + '.' + lang, Path.join(base, 'index.' + lang)].find(existsSync)
      if (null == found) throw new Error('codec test: no module ' + p + ' from ' + file)
      return load(found)
    }
    new Function('exports', 'require', 'module', '__dirname', '__filename', code)(
      mod.exports, req, mod, Path.dirname(file), file)
    return mod.exports
  }

  return (rel: string) => load(Path.join(root, rel + '.' + lang))
}


function runtime(lang: string): any {
  const load = loader(lang)
  const mod = (name: string) => load('utility/' + name)
  return {
    binary: mod('BinaryUtility'),
    form: mod('codec/FormCodec'),
    multipart: mod('codec/MultipartCodec'),
    raw: mod('codec/RawCodec'),
    handle: mod('codec/HandleCodec'),
    point: mod('MakePointUtility'),
    body: mod('PrepareBodyUtility'),
    headers: mod('PrepareHeadersUtility'),
    request: mod('TransformRequestUtility'),
    fetchdef: mod('MakeFetchDefUtility'),
    result: mod('ResultBodyUtility'),
    clean: mod('CleanUtility'),
    response: load('Response'),
  }
}

const LANGS = ['ts', 'js']

const RT: Record<string, any> = Object.fromEntries(LANGS.map((lang) => [lang, runtime(lang)]))


function codedError(code: string, msg: string): Error {
  return Object.assign(new Error(msg), { code, sdk: 'Test' })
}


function makeCtx(rt: any, kase: { op?: string, body?: any, response?: any, data?: any,
  match?: any, ctrl?: any, action?: string, options?: any }): any {
  const op = kase.op || 'create'
  const input = ['create', 'update', 'patch'].includes(op) ? 'data' : 'match'
  const point: any = {
    method: 'create' === op ? 'POST' : 'load' === op ? 'GET' : 'PUT',
    parts: ['episode'], args: {}, params: [], alias: {},
    select: null == kase.action ? {} : { $action: kase.action },
    transform: { req: '`reqdata`', res: '`body`' },
  }
  if (null != kase.body) point.body = kase.body
  if (null != kase.response) point.response = kase.response

  const ctx: any = {
    out: {},
    op: { name: op, entity: 'episode', input, points: [point] },
    point,
    ctrl: kase.ctrl || {},
    options: { headers: {}, ...(kase.options || {}) },
    client: { options: () => ({ headers: { 'content-type': 'application/json' } }) },
    match: {},
    data: {},
    reqmatch: 'match' === input ? (kase.match ?? kase.data ?? {}) : (kase.match ?? {}),
    reqdata: 'data' === input ? (kase.data ?? {}) : {},
    result: { status: 200, headers: {} },
    error: codedError,
  }
  ctx.utility = {
    struct,
    makeError: (_c: any, err: any) => { throw err },
    makeUrl: () => 'http://api.test/episode',
    transformRequest: rt.request.transformRequest,
    clean: rt.clean.clean,
    multipartBoundary: () => 'BOUNDARY',
    codec: {
      form: rt.form.encodeForm,
      multipart: rt.multipart.encodeMultipart,
      raw: rt.raw.readRaw,
    },
  }
  return ctx
}


// The source a case names, built by the target's own constructor.
function sourceOf(rt: any, spec: any): any {
  if (null == spec || 'object' !== typeof spec) {
    return spec
  }
  if (Array.isArray(spec)) {
    return spec.map((s) => sourceOf(rt, s))
  }
  if ('string' === typeof spec.$source) {
    const data = Buffer.from(spec.$source, 'latin1')
    return true === spec.blob ?
      rt.binary.binary.bytes(new Blob([data], { type: spec.type || '' }), { name: spec.name }) :
      rt.binary.binary.bytes(new Uint8Array(data), { name: spec.name, type: spec.type })
  }
  if ('string' === typeof spec.$bytes) {
    return new Uint8Array(Buffer.from(spec.$bytes, 'latin1'))
  }
  return Object.fromEntries(Object.keys(spec).map((k) => [k, sourceOf(rt, spec[k])]))
}


// makePoint's own checks, then the request as makeSpec and makeFetchDef build it.
async function send(rt: any, kase: CodecCase): Promise<{ type?: string, body?: string } | Error> {
  const ctx = makeCtx(rt, { ...kase, data: sourceOf(rt, kase.data), match: sourceOf(rt, kase.match) })
  try {
    const refused = rt.binary.bytesRefused(ctx) ?? rt.binary.liftSources(ctx)
    if (refused) return refused
    ctx.spec = { method: ctx.point.method, headers: rt.headers.prepareHeaders(ctx) }
    ctx.spec.body = rt.body.prepareBody(ctx)
    const def = rt.fetchdef.makeFetchDef(ctx)
    const raw = def.body
    const body = null == raw ? undefined : raw instanceof Blob ?
      Buffer.from(await raw.arrayBuffer()).toString('latin1') :
      'string' === typeof raw ? raw : Buffer.from(raw).toString('latin1')
    return { type: def.headers['content-type'], body }
  }
  catch (err: any) {
    return err
  }
}


describe('codec: the request body, by the point\'s kind', () => {
  for (const lang of LANGS) {
    for (const kase of CODEC_CASES.filter((c) => 'request' === c.side)) {
      test(lang + ': ' + kase.name, async () => {
        const out: any = await send(RT[lang], kase)
        if (null != kase.error) {
          ok(out instanceof Error, 'expected ' + kase.error + ', got ' + JSON.stringify(out))
          strictEqual((out as any).code, kase.error, (out as any).message)
          return
        }
        ok(!(out instanceof Error), String(out?.message) + ' ' + String(out?.code))
        strictEqual(out.type, kase.type)
        strictEqual(out.body, kase.wire)
      })
    }
  }
})


// A transport response as the shipped Response class holds one.
function response(body: any, headers: Record<string, string> = {}): any {
  const lower: Record<string, string> = {}
  for (const k of Object.keys(headers)) lower[k.toLowerCase()] = headers[k]
  return {
    status: 200,
    body,
    headers: { get: (k: string) => lower[k.toLowerCase()], forEach: (f: any) => Object.keys(lower).forEach((k) => f(lower[k], k)) },
    json: async () => { throw new Error('a raw body is never parsed as JSON') },
  }
}


function streamOf(chunks: string[], read: { n: number }): ReadableStream {
  let i = 0
  return new ReadableStream({
    pull(ctl) {
      if (i < chunks.length) {
        read.n++
        ctl.enqueue(new Uint8Array(Buffer.from(chunks[i++], 'latin1')))
      }
      else {
        ctl.close()
      }
    },
  })
}


describe('codec: a raw response is read to limit.buffer', () => {
  for (const lang of LANGS) {
    const rt = RT[lang]

    const read = async (rs: any, res: any, options: any = {}, ctrl: any = {}) => {
      const ctx = makeCtx(rt, { op: 'load', response: rs, options, ctrl })
      ctx.response = res
      await rt.result.resultBody(ctx)
      return ctx
    }

    test(lang + ': text comes back under $body, and as the result\'s text', async () => {
      const ctx = await read({ kind: 'raw', media: 'text/vtt' },
        response(streamOf(['WEBVTT\n\n', '00:01 cafÃ©'], { n: 0 }), { 'content-length': '22' }))
      strictEqual(ctx.result.err, undefined)
      deepStrictEqual(ctx.result.body, { $body: 'WEBVTT\n\n00:01 café' })
      strictEqual(ctx.result.text, 'WEBVTT\n\n00:01 café')
    })

    test(lang + ': a declared length past the bound is refused unread', async () => {
      const seen = { n: 0 }
      const ctx = makeCtx(rt, { op: 'load', response: { kind: 'raw', media: 'text/plain' },
        options: { limit: { buffer: 8 } } })
      ctx.response = response(streamOf(['0123456789'], seen), { 'Content-Length': '10' })
      let err: any
      try { await rt.result.resultBody(ctx) } catch (e) { err = e }
      strictEqual(err?.code, 'response_too_large')
      strictEqual(seen.n, 0, 'the body was read')
      ok(/10 bytes exceeds limit\.buffer \(8 bytes\)/.test(err.message), err.message)
    })

    test(lang + ': an undeclared length is counted as it arrives', async () => {
      const ctx = makeCtx(rt, { op: 'load', response: { kind: 'raw', media: 'text/plain' },
        options: { limit: { buffer: 8 } } })
      ctx.response = response(streamOf(['01234', '56789', 'abcde'], { n: 0 }))
      let err: any
      try { await rt.result.resultBody(ctx) } catch (e) { err = e }
      strictEqual(err?.code, 'response_too_large')
      ok(/longer than limit\.buffer \(8 bytes\)/.test(err.message), err.message)
    })

    test(lang + ': the bound is inclusive', async () => {
      const ctx = await read({ kind: 'raw', media: 'text/plain' },
        response(streamOf(['01234567'], { n: 0 })), { limit: { buffer: 8 } })
      deepStrictEqual(ctx.result.body, { $body: '01234567' })
    })

    test(lang + ': a binary handle read takes the bytes, the record none', async () => {
      const transfer: any = { slot: 'audio', direction: 'read' }
      const ctx = await read({ kind: 'raw', media: 'audio/wav', binary: true },
        response(streamOf(['RIFF\u0000ÿ'], { n: 0 }), { 'content-type': 'audio/wav' }), {}, { transfer })
      strictEqual(ctx.result.body, undefined)
      strictEqual(ctx.result.text, undefined)
      deepStrictEqual(Array.from(transfer.bytes), [0x52, 0x49, 0x46, 0x46, 0, 0xff])
    })

    test(lang + ': bytes past the bound are binary_too_large', async () => {
      const ctx = makeCtx(rt, { op: 'load', response: { kind: 'raw', media: 'audio/wav', binary: true },
        options: { limit: { buffer: 4 } }, ctrl: { transfer: { slot: 'audio', direction: 'read' } } })
      ctx.response = response(streamOf(['RIFF', 'data'], { n: 0 }), { 'content-type': 'audio/wav' })
      let err: any
      try { await rt.result.resultBody(ctx) } catch (e) { err = e }
      strictEqual(err?.code, 'binary_too_large')
    })

    test(lang + ': a binary route through a plain operation is refused before it is sent', () => {
      const ctx = makeCtx(rt, { op: 'load', action: 'audio',
        response: { kind: 'raw', media: 'audio/wav', binary: true } })
      const err: any = rt.binary.bytesRefused(ctx)
      strictEqual(err?.code, 'binary_sink_required')
      ok(err.message.includes('binary(\'audio\').bytes()'), err.message)
      strictEqual(rt.binary.bytesRefused(makeCtx(rt, { op: 'load', ctrl: { transfer: {} },
        response: { kind: 'raw', media: 'audio/wav', binary: true } })), undefined)
    })

    test(lang + ': a JSON response is read as before', async () => {
      const ctx = makeCtx(rt, { op: 'load', response: { kind: 'json', media: 'application/json' } })
      ctx.response = { ...response('x'), json: async () => ({ id: 'e1' }) }
      await rt.result.resultBody(ctx)
      deepStrictEqual(ctx.result.body, { id: 'e1' })
    })
  }
})


describe('codec: a response with no body has empty text', () => {
  for (const lang of LANGS) {
    const rt = RT[lang]

    const answer = async (resmap: any) => {
      const ctx = makeCtx(rt, { op: 'load' })
      ctx.result.status = resmap.status
      ctx.response = new rt.response.Response(resmap)
      await rt.result.resultBody(ctx)
      return ctx.result
    }

    for (const status of [204, 304]) {
      test(lang + ': a ' + status, async () => {
        const result = await answer({ status, headers: {}, body: null, text: async () => '' })
        strictEqual(result.text, '')
        strictEqual(result.body, undefined)
      })
    }

    test(lang + ': a zero content-length', async () => {
      const result = await answer({ status: 200, headers: response(null, { 'Content-Length': '0' }).headers,
        body: streamOf([], { n: 0 }), text: async () => '' })
      strictEqual(result.text, '')
      strictEqual(result.body, undefined)
    })

    test(lang + ': a body keeps its own text', async () => {
      const result = await answer({ status: 200, headers: {}, body: streamOf([], { n: 0 }),
        text: async () => '{"id":"e1"}' })
      strictEqual(result.text, '{"id":"e1"}')
      deepStrictEqual(result.body, { id: 'e1' })
    })

    test(lang + ': a transport that offers no text leaves it unset', async () => {
      const result = await answer({ status: 200, headers: {}, body: 'not-used',
        json: async () => ({ id: 'e1' }) })
      strictEqual(result.text, undefined)
      deepStrictEqual(result.body, { id: 'e1' })
    })
  }
})


describe('codec: the binary handle runs the entity\'s own operation', () => {
  const SLOTS = {
    '': { action: '', read: 'load' },
    audio: { action: 'audio', read: 'load', write: 'update' },
    cover: { action: 'cover', write: 'create' },
  }

  for (const lang of LANGS) {
    const rt = RT[lang]

    const entity = () => {
      const calls: any[] = []
      const ent: any = {
        name: 'episode',
        calls,
        _entctx: { error: codedError },
        async load(match: any, ctrl: any) {
          calls.push(['load', match, ctrl])
          ctrl.transfer.bytes = new Uint8Array([1, 2, 3])
          return ent
        },
        async update(data: any, ctrl: any) { calls.push(['update', data, ctrl]); return ent },
        async create(data: any, ctrl: any) { calls.push(['create', data, ctrl]); return ent },
      }
      return ent
    }

    test(lang + ': bytes() is a load of the slot\'s action, resolving to the bytes', async () => {
      const ent = entity()
      const got = await new rt.handle.BinaryHandle(ent, SLOTS, 'audio').bytes(undefined, { explain: {} })
      deepStrictEqual(Array.from(got), [1, 2, 3])
      deepStrictEqual(ent.calls[0][1], { $action: 'audio' })
      deepStrictEqual(ent.calls[0][2].transfer.direction, 'read')
      ok(null != ent.calls[0][2].explain, 'the caller\'s control is passed on')
    })

    test(lang + ': the unnamed slot is the plain load', async () => {
      const ent = entity()
      await new rt.handle.BinaryHandle(ent, SLOTS).bytes()
      deepStrictEqual(ent.calls[0][1], {})
    })

    test(lang + ': put() sends the source as the raw body and resolves to the entity', async () => {
      const ent = entity()
      const src = rt.binary.binary.bytes(new Uint8Array([9]))
      strictEqual(await new rt.handle.BinaryHandle(ent, SLOTS, 'audio').put(src), ent)
      deepStrictEqual(ent.calls[0][0], 'update')
      strictEqual(ent.calls[0][1].$body, src)
      strictEqual(ent.calls[0][1].$action, 'audio')
      strictEqual(ent.calls[0][2].transfer.direction, 'write')
      await new rt.handle.BinaryHandle(ent, SLOTS, 'cover').put(src)
      strictEqual(ent.calls[1][0], 'create')
    })

    for (const [method, args] of [['save', ['/tmp/x']], ['stream', []], ['open', []]] as const) {
      test(lang + ': ' + method + '() needs the binary feature', async () => {
        let err: any
        try { await (new rt.handle.BinaryHandle(entity(), SLOTS, 'audio') as any)[method](...args) }
        catch (e) { err = e }
        strictEqual(err?.code, 'binary_feature_inactive')
      })
    }

    test(lang + ': a range needs the binary feature', async () => {
      let err: any
      try { await new rt.handle.BinaryHandle(entity(), SLOTS, 'audio').bytes({ range: { start: 0 } }) }
      catch (e) { err = e }
      strictEqual(err?.code, 'binary_feature_inactive')
    })

    test(lang + ': an unknown slot and a missing direction are refused', async () => {
      let err: any
      try { await new rt.handle.BinaryHandle(entity(), SLOTS, 'nope').bytes() } catch (e) { err = e }
      strictEqual(err?.code, 'binary_slot_unknown')
      err = undefined
      try { await new rt.handle.BinaryHandle(entity(), SLOTS, 'cover').bytes() } catch (e) { err = e }
      strictEqual(err?.code, 'binary_slot_direction')
      err = undefined
      try { await new rt.handle.BinaryHandle(entity(), SLOTS).put(new Uint8Array(1)) } catch (e) { err = e }
      strictEqual(err?.code, 'binary_slot_direction')
    })
  }
})


describe('codec: bodies are described in every diagnostic', () => {
  for (const lang of LANGS) {
    const rt = RT[lang]

    test(lang + ': an encoded multipart body, and a source, never their bytes', async () => {
      const kase = CODEC_CASES.find((c) => 'multipart: a file part, a list and a text field' === c.name)!
      const ctx = makeCtx(rt, { ...kase, data: sourceOf(rt, kase.data) })
      rt.binary.liftSources(ctx)
      ctx.spec = { method: 'POST', headers: rt.headers.prepareHeaders(ctx) }
      ctx.spec.body = rt.body.prepareBody(ctx)
      ctx.cleancfg = rt.clean.makeCleanConfig(CLEAN_DEFAULTS)

      const out = JSON.stringify(rt.clean.clean(ctx, { spec: ctx.spec, sources: ctx.sources }))
      ok(!out.includes('RIFF'), out)
      ok(!out.includes('Pilot'), out)
      const desc = rt.clean.clean(ctx, ctx.spec).body
      deepStrictEqual(desc, { binary$: 'bytes', size: ctx.spec.body.byteLength,
        type: 'multipart/form-data; boundary=BOUNDARY' })
      deepStrictEqual(JSON.parse(JSON.stringify(ctx.sources.file)),
        { binary$: 'bytes', size: 8, type: 'audio/wav' })
    })
  }
})


describe('codec: core opens no file', () => {
  // The multipart boundary reads the operating system's random source, which
  // is the one file core may open.
  test('no perl codec utility opens a file', () => {
    for (const rel of ['utility/binary.pm', 'utility/prepare_body.pm', 'utility/make_point.pm',
      'utility/codec/form.pm', 'utility/codec/multipart.pm', 'utility/codec/raw.pm',
      'utility/codec/handle.pm', 'utility/result_body.pm']) {
      const src = readFileSync(Path.join(TM, 'perl', rel), 'utf8')
        .replace(/open\(my \$fh, '<:raw', '\/dev\/urandom'\)/g, '')
      ok(!/(?<!->)\b(sys)?open(dir)?\s*\(|\bopen\s+my\b|IO::File|File::Slurp|Path::Tiny|-[ef]\s+\$/
        .test(src), 'perl ' + rel + ' opens a file')
    }
  })

  test('no lua codec utility opens a file', () => {
    for (const rel of ['utility/binary.lua', 'utility/prepare_body.lua', 'utility/make_point.lua',
      'utility/codec/form.lua', 'utility/codec/multipart.lua', 'utility/codec/raw.lua',
      'utility/codec/handle.lua', 'utility/response_body.lua']) {
      const src = readFileSync(Path.join(TM, 'lua', rel), 'utf8')
        .replace(/io\.open\("\/dev\/urandom", "rb"\)/g, '')
      ok(!/\bio\.(open|lines|input)\b|\bos\.(remove|rename)\b|require\(?\s*["']lfs["']/.test(src),
        'lua ' + rel + ' opens a file')
    }
  })

  test('no ts or js utility imports fs', () => {
    for (const lang of LANGS) {
      for (const rel of ['BinaryUtility', 'PrepareBodyUtility', 'MakePointUtility',
        'ResultBodyUtility', 'codec/FormCodec', 'codec/MultipartCodec', 'codec/RawCodec', 'codec/HandleCodec']) {
        const src = readFileSync(Path.join(TM, lang, 'src', 'utility', rel + '.' + lang), 'utf8')
        ok(!/['"](node:)?fs(\/promises)?['"]/.test(src), lang + ' ' + rel + ' imports fs')
      }
    }
  })

  // C# has no import to scan: System.IO is implicit, and Stream lives in it.
  test('no csharp codec source touches a file', () => {
    for (const rel of ['core/BinarySource.cs', 'utility/Binary.cs', 'utility/PrepareBody.cs',
      'utility/MakePoint.cs', 'utility/ResultBody.cs', 'utility/codec/FormCodec.cs',
      'utility/codec/MultipartCodec.cs', 'utility/codec/RawCodec.cs', 'utility/codec/HandleCodec.cs']) {
      const src = readFileSync(Path.join(TM, 'csharp', rel), 'utf8')
      ok(!/\b(File|FileInfo|FileStream|Directory|DirectoryInfo)\s*[.(]/.test(src) &&
        !/\bnew\s+(FileStream|FileInfo|StreamReader)\b/.test(src), 'csharp ' + rel + ' touches a file')
    }
  })

  test('no swift codec source touches a file', () => {
    for (const rel of ['core/BinarySource.swift', 'utility/Binary.swift', 'utility/Prepare.swift',
      'utility/Make.swift', 'utility/ResultUtil.swift', 'utility/codec/FormCodec.swift',
      'utility/codec/MultipartCodec.swift', 'utility/codec/RawCodec.swift',
      'utility/codec/HandleCodec.swift']) {
      const src = readFileSync(Path.join(TM, 'swift', 'Sources', 'ProjectNameSDK', rel), 'utf8')
      ok(!/\b(FileManager|FileHandle|InputStream)\b|contentsOfFile|fileURLWithPath|(Data|String)\(contentsOf/.test(src),
        'swift ' + rel + ' touches a file')
    }
  })

  test('no rb codec, lift or handle source reaches the filesystem', () => {
    for (const rel of ['binary', 'prepare_body', 'make_point', 'result_body', 'codec/form_codec',
      'codec/multipart_codec', 'codec/raw_codec', 'codec/handle_codec']) {
      const src = readFileSync(Path.join(TM, 'rb', 'utility', rel + '.rb'), 'utf8')
      ok(!/(^|[^.\w])(File|IO|Dir|Pathname|Kernel|URI)\.(open|read|new|binread|foreach)\b|require\s+['"](fileutils|pathname|open-uri)['"]/m
        .test(src), 'rb ' + rel + ' reaches the filesystem')
    }
  })

  test('no php codec, lift or handle source reaches the filesystem', () => {
    for (const rel of ['Binary', 'PrepareBody', 'MakePoint', 'ResultBody', 'codec/FormCodec',
      'codec/MultipartCodec', 'codec/RawCodec', 'codec/HandleCodec']) {
      const src = readFileSync(Path.join(TM, 'php', 'utility', rel + '.php'), 'utf8')
      ok(!/\b(fopen|file_get_contents|file_put_contents|readfile|file|opendir|scandir|tmpfile|tempnam|SplFileObject|SplFileInfo)\s*\(/
        .test(src), 'php ' + rel + ' reaches the filesystem')
    }
  })

  test('no ocaml codec, lift or handle source reaches the filesystem', () => {
    for (const rel of ['sdk_binary', 'sdk_result_body', 'codec/form_codec', 'codec/multipart_codec',
      'codec/raw_codec', 'codec/handle_codec']) {
      const src = readFileSync(Path.join(TM, 'ocaml', rel + '.ml'), 'utf8')
      ok(!/\b(open_in\w*|open_out\w*|In_channel|Out_channel|Unix|Filename|Sys\.(file_exists|readdir|is_directory|remove|rename))\b/
        .test(src), 'ocaml ' + rel + ' reaches the filesystem')
    }
  })

  test('no rust codec, lift or body step reaches the filesystem', () => {
    for (const rel of ['binary', 'prepare_body', 'make_point', 'result_body', 'codec/form', 'codec/multipart',
      'codec/raw', 'codec/handle']) {
      const src = readFileSync(Path.join(TM, 'rust', 'utility', rel + '.rs'), 'utf8')
      ok(!/\bstd::fs\b|\bfs::|File::(open|create)|OpenOptions/.test(src), 'rust ' + rel + ' opens a file')
    }
  })

  test('no zig codec, lift or body step reaches the filesystem', () => {
    for (const rel of ['core/binary', 'core/utility', 'utility/codec/form', 'utility/codec/multipart',
      'utility/codec/raw', 'utility/codec/handle']) {
      const src = readFileSync(Path.join(TM, 'zig', rel + '.zig'), 'utf8')
      ok(!/\bstd\.fs\b|\bIo\.Dir\b|\bopenFile\b|\bcreateFile\b/.test(src), 'zig ' + rel + ' opens a file')
    }
  })

  test('no elixir or clojure codec source names the filesystem', () => {
    const scans: [string, string[], RegExp][] = [
      ['elixir', ['lib/projectname/binary.ex', 'lib/projectname/result_body.ex',
        'lib/projectname/codec/form.ex', 'lib/projectname/codec/multipart.ex',
        'lib/projectname/codec/raw.ex', 'lib/projectname/codec/handle.ex'], /\bFile\.(?!Stream\b)|:file\.|\bPath\./],
      ['clojure', ['src/sdk/core.clj', 'src/sdk/binary.clj', 'src/sdk/codec/form.clj',
        'src/sdk/codec/multipart.clj', 'src/sdk/codec/raw.clj', 'src/sdk/codec/handle.clj'],
      /clojure\.java\.io|java\.io\.File\b|java\.nio\.file|\bslurp\b|FileInputStream/],
    ]
    for (const [lang, files, fsre] of scans) {
      for (const rel of files) {
        const src = readFileSync(Path.join(TM, lang, rel), 'utf8')
        ok(!fsre.test(src), lang + ' ' + rel + ' names the filesystem')
      }
    }
  })

  test('no scala codec source touches a file', () => {
    for (const rel of ['core/BinarySource.scala', 'utility/Binary.scala', 'utility/Prepare.scala',
      'utility/Make.scala', 'utility/Results.scala', 'utility/codec/FormCodec.scala',
      'utility/codec/MultipartCodec.scala', 'utility/codec/RawCodec.scala',
      'utility/codec/HandleCodec.scala']) {
      const src = readFileSync(Path.join(TM, 'scala', rel), 'utf8')
      ok(!/\bjava\.nio\.file\b|\bjava\.io\.(File|RandomAccessFile)|\b(FileInputStream|FileReader|Files|Paths)\b|\bscala\.io\.Source\b|fromFile/.test(src),
        'scala ' + rel + ' touches a file')
    }
  })

  test('no java or kotlin core source, lift or codec reaches the filesystem', () => {
    const files: [string, string[]][] = [
      ['java', ['core/BinarySources', 'core/BinarySource', 'utility/Binary', 'utility/PrepareBody',
        'utility/MakePoint', 'utility/ResultBody']],
      ['kotlin', ['core/BinarySources', 'core/BinarySource', 'utility/Binary', 'utility/PrepareBody',
        'utility/MakePoint', 'utility/ResultBody']],
    ]
    for (const [lang, rels] of files) {
      const ext = 'java' === lang ? '.java' : '.kt'
      for (const rel of [...rels, 'utility/codec/FormCodec', 'utility/codec/MultipartCodec',
        'utility/codec/RawCodec', 'utility/codec/HandleCodec']) {
        const src = readFileSync(Path.join(TM, lang, rel + ext), 'utf8')
        ok(!/\b(java|kotlin)\.(nio\.file|io\.path)\b|\bjava\.io\.(File|RandomAccessFile)\b|\bFile(Input|Output)Stream\b|\bFile(Reader|Writer)\b|\bFile\(/
          .test(src), lang + ' ' + rel + ' reaches the filesystem')
      }
    }
  })
})


// Go has no module named fs: a file is reached through os, io/fs, io/ioutil
// or path/filepath, and none of them may be imported by the core codec path.
describe('codec: core opens no file, in go', () => {
  test('no go codec, lift or prepareBody source imports a filesystem package', () => {
    const files = ['core/binary_source.go', 'utility/binary.go', 'utility/prepare_body.go',
      'utility/make_point.go', 'utility/codec/form_codec.go', 'utility/codec/multipart_codec.go',
      'utility/codec/raw_codec.go', 'utility/codec/handle_codec.go', 'core/response.go']
    for (const rel of files) {
      const src = readFileSync(Path.join(TM, 'go', rel), 'utf8')
      ok(!/^\s*(\w+\s+)?"(os|io\/fs|io\/ioutil|path\/filepath)"\s*$/m.test(src),
        'go ' + rel + ' imports a filesystem package')
    }
  })
})


// Python opens a file with the open builtin, or through os, io, pathlib or
// shutil: the core codec path names none of them.
describe('codec: core opens no file, in py', () => {
  test('no py codec, lift or prepare_body source opens a file', () => {
    const files = ['core/binary_source.py', 'utility/binary.py', 'utility/prepare_body.py',
      'utility/make_point.py', 'utility/codec/form_codec.py', 'utility/codec/multipart_codec.py',
      'utility/codec/raw_codec.py', 'utility/codec/handle_codec.py', 'utility/result_body.py']
    for (const rel of files) {
      const src = readFileSync(Path.join(TM, 'py', 'pkg', rel), 'utf8')
      ok(!/^\s*(import|from)\s+(os|io|pathlib|shutil)\b/m.test(src),
        'py ' + rel + ' imports a filesystem module')
      ok(!/(^|[^.\w])open\(/m.test(src.replace(/def open\(/g, '')),
        'py ' + rel + ' calls open()')
    }
  })
})


describe('codec: core opens no file, in the closed-union targets', () => {
  const FILE_API = /\bfopen\s*\(|::open\s*\(|<(fcntl|dirent|sys\/stat)\.h>|\bstd::(i|o)?fstream\b|<fstream>|<filesystem>/

  const SOURCES: Record<string, string[]> = {
    c: ['utility/binary.c', 'utility/prepare_body.c', 'utility/make_point.c',
      'utility/result_body.c', 'utility/codec/form.c', 'utility/codec/multipart.c',
      'utility/codec/raw.c', 'utility/codec/handle.c'],
    cpp: ['utility/binary.hpp', 'utility/binary.cpp', 'utility/prepare_body.cpp',
      'utility/make_point.cpp', 'utility/result_body.cpp', 'utility/codec/form.hpp',
      'utility/codec/multipart.hpp', 'utility/codec/raw.hpp', 'utility/codec/handle.hpp'],
  }

  for (const [lang, files] of Object.entries(SOURCES)) {
    test(lang + ': no codec, lift or handle source names a file API', () => {
      for (const rel of files) {
        const src = readFileSync(Path.join(TM, lang, rel), 'utf8')
        ok(!FILE_API.test(src), lang + ' ' + rel + ' names a file API')
      }
    })
  }
})


// S1: a file is opened only by the binary feature's fs plugin, at the paths
// it declares. The secrets feature's vendored sekreto reads the secret files
// its providers are configured with, and moves no transfer content.
const FILE_OPENERS: Record<string, RegExp[]> = {
  'binary fs plugin': [/^src\/feature\/binary\/plugin\/fs\//],
  'secrets providers': [/^src\/feature\/secrets\/sekreto\//],
}

const FS_IMPORT =
  /require\(\s*['"](node:)?fs(\/promises)?['"]\s*\)|from\s+['"](node:)?fs(\/promises)?['"]|import\(\s*['"](node:)?fs/

function files(dir: string, rel = ''): string[] {
  return readdirSync(dir).sort().flatMap((name: string) => {
    const abs = Path.join(dir, name)
    const sub = '' === rel ? name : rel + '/' + name
    return statSync(abs).isDirectory() ? files(abs, sub) : [sub]
  })
}

describe('binary: only the fs plugin opens a file', () => {
  test('no ts or js source outside the declared openers imports fs', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'src/feature/binary/plugin/fs/'"), 'the fs plugin no longer declares its folder')
    const allowed = Object.values(FILE_OPENERS).flat()
    for (const lang of LANGS) {
      const root = Path.join(TM, lang)
      const opens = files(Path.join(root, 'src'))
        .map((rel) => 'src/' + rel)
        .filter((rel) => FS_IMPORT.test(readFileSync(Path.join(root, rel), 'utf8')))
      deepStrictEqual(opens.filter((rel) => !allowed.some((re) => re.test(rel))), [],
        lang + ': a file is opened outside the fs plugin')
      ok(opens.some((rel) => FILE_OPENERS['binary fs plugin'][0].test(rel)),
        lang + ': the scan found no fs import in the fs plugin, so it reads nothing')
    }
  })
})


// S1 in go: a file is opened through os or io/ioutil, and only by the binary
// feature's fs plugin, at the folder it declares. The secrets feature's
// vendored sekreto and its provider plugins read the secret files they are
// configured with. Tests and the vendored struct library are not SDK code paths.
describe('binary: only the fs plugin opens a file, in go', () => {
  const GO_OPEN = /\bos\.(Open|OpenFile|Create|CreateTemp|ReadFile|WriteFile|Stat|Lstat|Link|Rename|Remove|RemoveAll|MkdirTemp|ReadDir)\(|"io\/ioutil"/
  const GO_OPENERS = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\//]

  test('no go source outside the declared openers opens a file', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'feature/binary/plugin/fs/'"), 'the go fs plugin no longer declares its folder')
    const root = Path.join(TM, 'go')
    const opens = files(root)
      .filter((rel) => rel.endsWith('.go') && !rel.startsWith('test/') && !rel.startsWith('utility/struct/'))
      .filter((rel) => GO_OPEN.test(readFileSync(Path.join(root, rel), 'utf8')))
    deepStrictEqual(opens.filter((rel) => !GO_OPENERS.some((re) => re.test(rel))), [],
      'go: a file is opened outside the fs plugin')
    ok(opens.some((rel) => GO_OPENERS[0].test(rel)),
      'go: the scan found no file opened in the fs plugin, so it reads nothing')
  })
})


// S1 in py: a file is opened by the open builtin, os, io, pathlib, shutil or
// tempfile, and only by the binary feature's fs plugin, at the folder it
// declares. The secrets feature's vendored sekreto reads the secret files
// its providers are configured with; the vendored struct library is not an
// SDK code path. A method named open is not a file opened.
describe('binary: only the fs plugin opens a file, in py', () => {
  const PY_OPEN = /(^|[^.\w])open\(|\bos\.(open|stat|lstat|link|rename|replace|unlink|remove|fstat|fsync|scandir|listdir)\(|\bio\.open\(|\bpathlib\b|\bshutil\.|\btempfile\./
  const PY_OPENERS = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\//]

  test('no py source outside the declared openers opens a file', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'pkg/feature/binary/plugin/fs/'"), 'the py fs plugin no longer declares its folder')
    const root = Path.join(TM, 'py', 'pkg')
    const opens = files(root)
      .filter((rel) => rel.endsWith('.py') && !rel.startsWith('utility/voxgig_struct/'))
      .filter((rel) => PY_OPEN.test(readFileSync(Path.join(root, rel), 'utf8').replace(/def open\(/g, '')))
    deepStrictEqual(opens.filter((rel) => !PY_OPENERS.some((re) => re.test(rel))), [],
      'py: a file is opened outside the fs plugin')
    ok(opens.some((rel) => PY_OPENERS[0].test(rel)),
      'py: the scan found no file opened in the fs plugin, so it reads nothing')
  })
})


describe('binary: only the ocaml fs plugin opens a file', () => {
  const OCAML_FS = /\b(open_in\w*|open_out\w*|In_channel|Out_channel|Unix\.(openfile|stat|lstat|link|rename|unlink|realpath|mkdir|opendir|symlink)|Sys\.(file_exists|readdir|is_directory|remove|rename))\b/
  // The fs plugin, and the secrets feature's container, whose vendored
  // sekreto providers read their own stores.
  const OCAML_OPENERS = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets(_feature\.ml$|\/)/]
  // The system's random device, read for an id or a boundary, holds no content.
  const OCAML_URANDOM = /open_in_bin "\/dev\/urandom"/g

  function mlFiles(dir: string, rel = ''): string[] {
    if (!existsSync(dir)) return []
    return readdirSync(dir).sort().flatMap((name: string) => {
      const abs = Path.join(dir, name)
      const sub = '' === rel ? name : rel + '/' + name
      return statSync(abs).isDirectory() ? ('test' === sub ? [] : mlFiles(abs, sub)) :
        sub.endsWith('.ml') ? [sub] : []
    })
  }

  test('no ocaml source outside the declared openers reaches the filesystem', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'feature/binary/plugin/fs/'"), 'the ocaml fs plugin no longer declares its folder')
    const root = Path.join(TM, 'ocaml')
    const opens = mlFiles(root).filter((rel) =>
      OCAML_FS.test(readFileSync(Path.join(root, rel), 'utf8').replace(OCAML_URANDOM, '')))
    deepStrictEqual(opens.filter((rel) => !OCAML_OPENERS.some((re) => re.test(rel))), [],
      'ocaml: a file is opened outside the fs plugin')
    ok(opens.some((rel) => OCAML_OPENERS[0].test(rel)),
      'ocaml: the scan found no file call in the fs plugin, so it reads nothing')
  })
})


// S1 in rb and php: a file is opened only by the binary feature's fs plugin
// and by the secrets feature's vendored sekreto providers. Their tests open
// files of their own and are not scanned.
describe('binary: only the fs plugin opens a file, in rb and php', () => {
  const SCANS: Record<string, { ext: string, opens: RegExp, allowed: RegExp[] }> = {
    rb: {
      ext: '.rb',
      opens: /(^|[^.\w])(File|IO|Dir|FileUtils|Pathname)\.(open|new|read|binread|readlines|foreach|write|binwrite|stat|lstat|link|rename|unlink|delete|realpath|mkdir|exist\?|file\?)\b|require\s+['"](fileutils|pathname|open-uri)['"]|(?<!def )(?<![.\w])open\(/m,
      allowed: [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/voxgig_sekreto\//],
    },
    php: {
      ext: '.php',
      // A method by one of these names, such as link(), is no such function.
      opens: /(?<!->|::|\bfunction )\b(fopen|file_get_contents|file_put_contents|readfile|file|opendir|scandir|tmpfile|tempnam|unlink|rename|link|symlink|lstat|stat|realpath|is_file|is_dir|filesize|mkdir|chmod)\s*\(|\bnew\s+\\?Spl(FileObject|FileInfo)\b/,
      // The transport's fallback without cURL reads a URL through a stream wrapper.
      allowed: [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/sekreto\//, /^utility\/Fetcher\.php$/],
    },
  }

  for (const [lang, scan] of Object.entries(SCANS)) {
    test(lang + ': no source outside the declared openers touches a file', () => {
      const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
      ok(model.includes("'feature/binary/plugin/fs/'"), lang + ': the fs plugin no longer declares its folder')
      const root = Path.join(TM, lang)
      const opens = files(root)
        .filter((rel) => rel.endsWith(scan.ext) && !rel.startsWith('test/') && !rel.startsWith('src/'))
        .filter((rel) => scan.opens.test(readFileSync(Path.join(root, rel), 'utf8')))
      deepStrictEqual(opens.filter((rel) => !scan.allowed.some((re) => re.test(rel))), [],
        lang + ': a file is opened outside the fs plugin')
      ok(opens.some((rel) => scan.allowed[0].test(rel)),
        lang + ': the scan found no file access in the fs plugin, so it reads nothing')
    })
  }
})


// S1 in csharp: System.IO is implicit, so the scan looks for the file API
// itself. The secrets feature's vendored sekreto and its plugins read the
// secret files their providers are configured with.
describe('binary: only the fs plugin opens a file, in csharp', () => {
  const OPENERS = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/sekreto\//,
    /^feature\/secrets\/plugins\//]
  const FILE_API = /\b(File|FileInfo|FileStream|Directory|DirectoryInfo)\s*[.(]|\bnew\s+(FileStream|FileInfo|StreamReader|StreamWriter|DirectoryInfo)\b/

  test('no csharp source outside the declared openers names the file API', () => {
    const root = Path.join(TM, 'csharp')
    const opens = files(root).filter((rel) => rel.endsWith('.cs') && !rel.startsWith('test/'))
      .filter((rel) => FILE_API.test(readFileSync(Path.join(root, rel), 'utf8')))
    deepStrictEqual(opens.filter((rel) => !OPENERS.some((re) => re.test(rel))), [],
      'csharp: a file is opened outside the fs plugin')
    ok(opens.some((rel) => OPENERS[0].test(rel)),
      'csharp: the scan found no file API in the fs plugin, so it reads nothing')
  })
})


describe('binary: only the fs plugin opens a file, in swift', () => {
  const SOURCES = 'Sources/ProjectNameSDK/'
  const OPENERS = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/sekreto\//,
    /^feature\/secrets\/plugins\//]
  const FILE_API = /\bFileHandle\s*\(|\bFileManager\b|\bfopen\(|Data\(contentsOf|contentsOfFile|\.write\(to(File)?:|InputStream\((fileAtPath|url)|OutputStream\(toFileAtPath|\bopen\(\w+,\s*O_/

  test('no swift source outside the declared openers names the file API', () => {
    const root = Path.join(TM, 'swift')
    const opens = files(root).filter((rel) => rel.startsWith(SOURCES) && rel.endsWith('.swift'))
      .filter((rel) => FILE_API.test(readFileSync(Path.join(root, rel), 'utf8')))
      .map((rel) => rel.slice(SOURCES.length))
    deepStrictEqual(opens.filter((rel) => !OPENERS.some((re) => re.test(rel))), [],
      'swift: a file is opened outside the fs plugin')
    ok(opens.some((rel) => OPENERS[0].test(rel)),
      'swift: the scan found no file API in the fs plugin, so it reads nothing')
  })
})


// scala: java.nio.file, java.io.File and the file streams are the ways in.
// The test tree under sdktest/ reads its own fixtures and is not shipped code.
describe('binary: only the scala fs plugin opens a file', () => {
  const SCALA_OPENS =
    /\bjava\.nio\.file\b|\bjava\.io\.(File|RandomAccessFile)\b|\b(FileInputStream|FileOutputStream|FileReader|FileWriter|FileChannel|Files|Paths)\b|\bscala\.io\.Source\b|\bfromFile\b/
  const SCALA_OPENERS = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/sekreto\//]

  test('no scala source outside the declared openers names a file API', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'feature/binary/plugin/fs/'"), 'the scala fs plugin no longer declares its folder')
    const root = Path.join(TM, 'scala')
    const opens = files(root)
      .filter((rel) => /\.(scala|java)$/.test(rel) && !rel.startsWith('sdktest/'))
      .filter((rel) => SCALA_OPENS.test(readFileSync(Path.join(root, rel), 'utf8')))
    deepStrictEqual(opens.filter((rel) => !SCALA_OPENERS.some((re) => re.test(rel))), [],
      'scala: a file is opened outside the fs plugin')
    ok(opens.some((rel) => SCALA_OPENERS[0].test(rel)),
      'scala: the scan found no file API in the fs plugin, so it reads nothing')
  })
})


// S1 in perl: a file is opened only by the binary feature's fs plugin, and the
// operating system's random device by the multipart boundary. A handle over a
// string in memory opens no file.
describe('binary: only the fs plugin opens a file (perl)', () => {
  const PERL_OPEN = /(?<!->)\b(?:CORE::)?(?:sys)?open(?:dir)?\s*\(|\bopen\s+(?:my\b|\$)|\bIO::File\b|\bFile::Slurp\b|\bPath::Tiny\b|(?<!->)\b(?:unlink|rename|link|symlink|mkdir|rmdir)\s*\(/
  const URANDOM = /(?:CORE::)?open\(my \$fh, '<:raw', '\/dev\/urandom'\)/g
  const INMEMORY = /(?:CORE::)?open\(my \$\w+, '<(?::raw)?', \\(?:'[^'\n]*'|\$\w+)\)/g
  const PERL_OPENERS: RegExp[] = [
    /^feature\/binary\/plugin\/fs\//,
    /^feature\/secrets\//,
  ]

  test('no perl source outside the declared openers opens a file', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'feature/binary/plugin/fs/'"), 'the fs plugin no longer declares its perl folder')
    const root = Path.join(TM, 'perl')
    const opens = ['utility', 'core', 'feature']
      .flatMap((dir) => files(Path.join(root, dir)).map((rel) => dir + '/' + rel))
      .filter((rel) => rel.endsWith('.pm'))
      .filter((rel) => PERL_OPEN.test(readFileSync(Path.join(root, rel), 'utf8')
        .replace(URANDOM, '').replace(INMEMORY, '')))
    deepStrictEqual(opens.filter((rel) => !PERL_OPENERS.some((re) => re.test(rel))), [],
      'perl: a file is opened outside the fs plugin')
    ok(opens.some((rel) => PERL_OPENERS[0].test(rel)),
      'perl: the scan found no file open in the fs plugin, so it reads nothing')
  })
})


// S1 in lua: a file is opened only by the binary feature's fs plugin. The
// multipart boundary reads the operating system's random device, and the TLS
// setup probes the system's trust store; neither moves transfer content.
describe('binary: only the fs plugin opens a file (lua)', () => {
  const LUA_OPEN = /\bio\.(?:open|lines|input|output|popen)\b|\bos\.(?:remove|rename|execute|tmpname)\b|require\(?\s*["'](?:lfs|posix)/
  const URANDOM = /io\.open\("\/dev\/urandom", "rb"\)/g
  const LUA_OPENERS: RegExp[] = [
    /^feature\/binary\/plugin\/fs\//,
    /^feature\/secrets\//,
    /^utility\/tls\.lua$/,
  ]

  test('no lua source outside the declared openers opens a file', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'feature/binary/plugin/fs/fs_plugin.lua'"), 'the fs plugin no longer declares its lua file')
    const root = Path.join(TM, 'lua')
    const opens = ['utility', 'core', 'feature']
      .flatMap((dir) => files(Path.join(root, dir)).map((rel) => dir + '/' + rel))
      .filter((rel) => rel.endsWith('.lua'))
      .filter((rel) => LUA_OPEN.test(readFileSync(Path.join(root, rel), 'utf8').replace(URANDOM, '')))
    deepStrictEqual(opens.filter((rel) => !LUA_OPENERS.some((re) => re.test(rel))), [],
      'lua: a file is opened outside the fs plugin')
    ok(opens.some((rel) => LUA_OPENERS[0].test(rel)),
      'lua: the scan found no file open in the fs plugin, so it reads nothing')
  })
})


describe('binary: only the rust fs plugin opens a file', () => {
  test('no rust source outside the declared openers names the filesystem', () => {
    const OPEN = /\bstd::fs\b|\bfs::|\bFile::(open|create)\b|\bOpenOptions\b/
    const ALLOWED = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/(sekreto|plugins)\//]
    // The system's random device, read for an id, holds no content.
    const URANDOM = /std::fs::File::open\("\/dev\/urandom"\)/g
    const root = Path.join(TM, 'rust')
    const opens = files(root)
      .filter((rel) => rel.endsWith('.rs') && !rel.startsWith('tests/'))
      .filter((rel) => OPEN.test(readFileSync(Path.join(root, rel), 'utf8').replace(URANDOM, '')))
    deepStrictEqual(opens.filter((rel) => !ALLOWED.some((re) => re.test(rel))), [],
      'rust: a file is opened outside the fs plugin')
    ok(opens.some((rel) => ALLOWED[0].test(rel)),
      'rust: the scan found no file open in the fs plugin, so it reads nothing')
  })
})


describe('binary: only the zig fs plugin opens a file', () => {
  test('no zig source outside the declared openers names the filesystem', () => {
    const OPEN = /\bstd\.fs\b|\bIo\.Dir\b|\.openFile\(|\.createFile\(/
    const ALLOWED = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/(sekreto|plugins)\//]
    const root = Path.join(TM, 'zig')
    const code = (rel: string) => readFileSync(Path.join(root, rel), 'utf8')
      .split('\n').map((line) => line.replace(/\/\/.*$/, '')).join('\n')
    const opens = files(root)
      .filter((rel) => rel.endsWith('.zig') && !rel.startsWith('test/'))
      .filter((rel) => OPEN.test(code(rel)))
    deepStrictEqual(opens.filter((rel) => !ALLOWED.some((re) => re.test(rel))), [],
      'zig: a file is opened outside the fs plugin')
    ok(opens.some((rel) => ALLOWED[0].test(rel)),
      'zig: the scan found no file open in the fs plugin, so it reads nothing')
  })
})


// S1 in elixir: only the fs plugin, and the secrets feature's vendored
// sekreto providers, name a file API.
describe('binary: only the fs plugin opens a file, in elixir', () => {
  const OPENERS = [/^lib\/projectname\/feature\/binary\/plugin\/fs\//, /^lib\/projectname\/feature\/secrets\/sekreto\//]
  const FILE_API = /\bFile\.(?!Stream\b|Stat\b|Error\b)|:file\./

  test('no elixir source outside the declared openers names a file API', () => {
    const root = Path.join(TM, 'elixir')
    const opens = files(Path.join(root, 'lib')).map((rel) => 'lib/' + rel)
      .filter((rel) => rel.endsWith('.ex') && FILE_API.test(readFileSync(Path.join(root, rel), 'utf8')))
    deepStrictEqual(opens.filter((rel) => !OPENERS.some((re) => re.test(rel))), [],
      'elixir: a file is opened outside the fs plugin')
    ok(opens.some((rel) => OPENERS[0].test(rel)), 'elixir: the scan found nothing in the fs plugin')
  })
})


// S1 in clojure: only the fs plugin, and the secrets feature's vendored
// sekreto providers, name a file API.
describe('binary: only the fs plugin opens a file, in clojure', () => {
  const OPENERS = [/^feature\/binary\/sdk\/feature\/binary\/plugin\/fs\//, /^feature\/secrets\/voxgig\//]
  const FILE_API = /java\.nio\.file|java\.io\.File\b|clojure\.java\.io|\bslurp\b|\bspit\b|File(In|Out)putStream|RandomAccessFile/

  test('no clojure source outside the declared openers names a file API', () => {
    const root = Path.join(TM, 'clojure')
    const opens = ['src', 'feature'].flatMap((top) => files(Path.join(root, top)).map((rel) => top + '/' + rel))
      .filter((rel) => rel.endsWith('.clj') && FILE_API.test(readFileSync(Path.join(root, rel), 'utf8')))
    deepStrictEqual(opens.filter((rel) => !OPENERS.some((re) => re.test(rel))), [],
      'clojure: a file is opened outside the fs plugin')
    ok(opens.some((rel) => OPENERS[0].test(rel)), 'clojure: the scan found nothing in the fs plugin')
  })
})


describe('binary: only the java fs plugin opens a file', () => {
  test('no java source outside the declared openers names a file API', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'feature/binary/plugin/fs/'"), 'the java fs plugin no longer declares its folder')
    const opener = /\bjava\.nio\.file\b|\bjava\.io\.(File|RandomAccessFile)\b|\bFile(Input|Output)Stream\b|\bFile(Reader|Writer)\b/
    const allowed = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/sekreto\//]
    const root = Path.join(TM, 'java')
    const opens = files(root)
      .filter((rel) => rel.endsWith('.java') && !rel.startsWith('test/'))
      .filter((rel) => opener.test(readFileSync(Path.join(root, rel), 'utf8')))
    deepStrictEqual(opens.filter((rel) => !allowed.some((re) => re.test(rel))), [],
      'java: a file is opened outside the fs plugin')
    ok(opens.some((rel) => allowed[0].test(rel)),
      'java: the scan found no file API in the fs plugin, so it reads nothing')
  })
})


describe('binary: only the kotlin fs plugin opens a file', () => {
  test('no kotlin source outside the declared openers names a file API', () => {
    const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
    ok(model.includes("'feature/binary/plugin/fs/'"), 'the kotlin fs plugin no longer declares its folder')
    const opener = /\b(java|kotlin)\.(nio\.file|io\.path)\b|\bjava\.io\.(File|RandomAccessFile)\b|\bFile(Input|Output)Stream\b|\bFile(Reader|Writer)\b|\bFile\(/
    const allowed = [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/sekreto\//]
    const root = Path.join(TM, 'kotlin')
    const opens = files(root)
      .filter((rel) => rel.endsWith('.kt') && !rel.startsWith('test/'))
      .filter((rel) => opener.test(readFileSync(Path.join(root, rel), 'utf8')))
    deepStrictEqual(opens.filter((rel) => !allowed.some((re) => re.test(rel))), [],
      'kotlin: a file is opened outside the fs plugin')
    ok(opens.some((rel) => allowed[0].test(rel)),
      'kotlin: the scan found no file API in the fs plugin, so it reads nothing')
  })
})


// S1 in c and cpp: a file is opened only by the binary feature's fs plugin.
// The secrets feature's vendored providers read the files they are
// configured with, and the vendored struct library's file reader is never
// handed transfer content.
describe('binary: only the fs plugin opens a file, in c and cpp', () => {
  const SCANS: Record<string, { open: RegExp, openers: RegExp[], ext: RegExp }> = {
    c: {
      open: /(^|[^\w>.])(fopen|open|openat|creat|opendir|stat|lstat|realpath)\(|<(dirent|sys\/stat)\.h>/m,
      openers: [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/(sekreto|plugins)\//,
        /^utility\/struct\/value_io\.c$/],
      ext: /\.[ch]$/,
    },
    cpp: {
      open: /<(fstream|filesystem|fcntl\.h|sys\/stat\.h|dirent\.h)>|\bfopen\(|::open\(|std::(i|o)?fstream/,
      openers: [/^feature\/binary\/plugin\/fs\//, /^feature\/secrets\/(sekreto|plugins)\//,
        /^utility\/voxgigstruct\/value_io\.hpp$/],
      ext: /\.(hpp|cpp)$/,
    },
  }

  // The system's random device, read for an id, holds no content.
  const URANDOM = /fopen\("\/dev\/urandom", "rb"\)/g

  for (const [lang, scan] of Object.entries(SCANS)) {
    test(lang + ': no source outside the declared openers opens a file', () => {
      const model = readFileSync(Path.resolve(TM, '..', 'model', 'feature', 'binary.aontu'), 'utf8')
      ok(model.includes("'feature/binary/plugin/fs/'"), lang + ': the fs plugin no longer declares its folder')
      const root = Path.join(TM, lang)
      const opens = ['core', 'utility', 'feature'].flatMap((dir) =>
        files(Path.join(root, dir)).map((rel) => dir + '/' + rel))
        .filter((rel) => scan.ext.test(rel))
        .filter((rel) => scan.open.test(readFileSync(Path.join(root, rel), 'utf8').replace(URANDOM, '')))
      deepStrictEqual(opens.filter((rel) => !scan.openers.some((re) => re.test(rel))), [],
        lang + ': a file is opened outside the fs plugin')
      ok(opens.some((rel) => scan.openers[0].test(rel)), lang + ': the scan found no open in the fs plugin')
    })
  }
})
