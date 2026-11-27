import { test, describe, before, after } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { createHash } from 'node:crypto'
import { gzipSync } from 'node:zlib'
import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { ProjectNameSDK } from '../../..'


// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity.

type Fault = 'norange' | 'badrange' | 'wrongtype' | 'corrupt' | 'nodigest' | 'sha512' |
  'gzip' | 'stall' | 'chunked' | undefined

type Arrived = { method: string, url: string, headers: Record<string, any>, body: Buffer }

type Net = {
  fault: (fault: Fault, name?: string) => void
  arrivals: Arrived[]
  file: (url: string) => Buffer
}

type Slot = { entity: string, accessor: string, slot: string, op: string, point: any }

type BinaryCase = { name: string, run: (net: Net) => Promise<void> }


const PROBE: any = new (ProjectNameSDK as any)({ base: 'http://127.0.0.1:1' })
const CONFIG: any = PROBE._rootctx.config
// The plugins this SDK was generated with, as the active feature holds them.
const PLUGINS: string[] = Object.keys(new (ProjectNameSDK as any)({
  base: 'http://127.0.0.1:1', feature: { binary: { active: true } },
})._binary._plugins).sort()
const has = (plugin: string) => PLUGINS.includes(plugin)

const ETAG = '"v1"'
const SIZE = 70000


function accessors(client: any): Record<string, string> {
  const out: Record<string, string> = {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) continue
    let inst: any
    try { inst = client[m]() } catch (e) { continue }
    if (null != inst && 'string' === typeof inst.name && null != CONFIG.entity[inst.name]) {
      out[inst.name] = m
    }
  }
  return out
}


function params(point: any): Record<string, string> {
  const out: Record<string, string> = {}
  for (const part of point.parts || []) {
    const m = /^\{(.+)\}$/.exec(String(part))
    if (null != m) out[m[1]] = 'p1'
  }
  return out
}


// The slots: an action's (or the entity's own) raw binary load, and its raw
// binary upload by update, patch or create.
function slots(): { read: Slot[], write: Slot[], multipart: Slot[] } {
  const acc = accessors(PROBE)
  const out = { read: [] as Slot[], write: [] as Slot[], multipart: [] as Slot[] }
  for (const ename of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[ename]
    if (null == accessor) continue
    const ops = CONFIG.entity[ename].op || {}
    for (const opname of Object.keys(ops).sort()) {
      for (const point of ops[opname].points || []) {
        const slot = null == point.select?.$action ? '' : point.select.$action
        const one = { entity: ename, accessor, slot, op: opname, point }
        if ('load' === opname && 'raw' === point.response?.kind && true === point.response.binary) {
          out.read.push(one)
        }
        if (['update', 'patch', 'create'].includes(opname) && 'raw' === point.body?.kind &&
          true === point.body.binary && !out.write.some((w) => w.entity === ename && w.slot === slot)) {
          out.write.push(one)
        }
        if (['create', 'update', 'patch'].includes(opname) && 'multipart' === point.body?.kind &&
          (point.body.fields || []).some((f: any) => true === f.binary)) {
          out.multipart.push(one)
        }
      }
    }
  }
  return out
}


function client(base: string, opts: Record<string, any> = {}, sdkopts: Record<string, any> = {}): any {
  return new (ProjectNameSDK as any)({
    base, ...sdkopts, feature: { binary: { active: true, ...opts } },
  })
}


function handle(sdk: any, slot: Slot): any {
  const ent = sdk[slot.accessor]()
  ent.data(params(slot.point))
  ent.match(params(slot.point))
  return { ent, h: '' === slot.slot ? ent.binary() : ent.binary(slot.slot) }
}


async function refused(what: Promise<any>): Promise<any> {
  try {
    await what
  }
  catch (err: any) {
    return err
  }
  throw new Error('expected a refusal')
}


function sha(alg: string, body: Buffer): string {
  return alg + '=:' + createHash(alg.replace('-', '')).update(body).digest('base64') + ':'
}


function tmpdir(): string {
  return Fs.mkdtempSync(Path.join(Os.tmpdir(), 'binary-test-'))
}


function partials(dir: string): string[] {
  return Fs.readdirSync(dir).filter((f) => f.endsWith('.part'))
}


// A transport that answers with the listener's headers and fewer bytes than
// they declare, as a reader: the response `stream` of the transport contract.
function shortFetch(): any {
  return async (url: string, def: any) => {
    const res = await fetch(url, def)
    const all = new Uint8Array(await res.arrayBuffer())
    return {
      status: res.status, statusText: res.statusText, headers: res.headers,
      json: async () => undefined,
      stream: (async function* () { yield all.subarray(0, all.byteLength - 1) })(),
    }
  }
}


function readCases(slot: Slot): BinaryCase[] {
  const label = slot.entity + '.' + slot.op + (('' === slot.slot) ? '' : ':' + slot.slot)
  const url = '/' + (slot.point.parts || []).map((p: string) => /^\{/.test(p) ? 'p1' : p).join('/')
  const out: BinaryCase[] = []
  const add = (name: string, run: (net: Net, base: string) => Promise<void>) =>
    out.push({ name: label + ': ' + name, run: (net: Net) => run(net, (net as any).base) })

  add('bytes() reads the whole file, verified', async (net, base) => {
    const { h } = handle(client(base), slot)
    const got = await h.bytes()
    deepStrictEqual(Buffer.from(got), net.file(url))
    const info = h.info()
    strictEqual(info.size, SIZE)
    strictEqual(info.etag, ETAG)
    strictEqual(info.name, 'take.bin')
    strictEqual(info.digest?.verified, has('digest'))
    strictEqual(net.arrivals[0].headers['accept-encoding'], 'identity')
  })

  add('bytes() reads a range { start, length }', async (net, base) => {
    const { h } = handle(client(base), slot)
    const got = await h.bytes({ range: { start: 10, length: 5 } })
    deepStrictEqual(Buffer.from(got), net.file(url).subarray(10, 15))
    strictEqual(net.arrivals[0].headers.range, 'bytes=10-14')
    deepStrictEqual(h.info().range, { start: 10, end: 14, total: SIZE })
  })

  add('bytes() reads a range { last }', async (net, base) => {
    const { h } = handle(client(base), slot)
    const got = await h.bytes({ range: { last: 4 } })
    deepStrictEqual(Buffer.from(got), net.file(url).subarray(SIZE - 4))
  })

  add('a range the server ignores is refused, unless taken whole', async (net, base) => {
    net.fault('norange')
    const { h } = handle(client(base), slot)
    strictEqual((await refused(h.bytes({ range: { start: 0, length: 4 } }))).code,
      'binary_range_ignored')
    const whole = await h.bytes({ range: { start: 0, length: 4 }, acceptWhole: true })
    strictEqual(whole.byteLength, SIZE)
  })

  add('a 206 for another range is refused', async (net, base) => {
    net.fault('badrange')
    const { h } = handle(client(base), slot)
    strictEqual((await refused(h.bytes({ range: { start: 0, length: 4 } }))).code,
      'binary_truncated')
  })

  add('an invalid range is refused before any request', async (net, base) => {
    const { h } = handle(client(base), slot)
    strictEqual((await refused(h.bytes({ range: { start: -1, length: 4 } }))).code,
      'binary_range_invalid')
    strictEqual(net.arrivals.length, 0)
  })

  add('an undeclared media type is refused', async (net, base) => {
    net.fault('wrongtype')
    const { h } = handle(client(base), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_type_unexpected')
  })

  add('a compressed answer is refused', async (net, base) => {
    net.fault('gzip')
    const { h } = handle(client(base), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_type_unexpected')
  })

  add('fewer bytes than declared is a failed transfer', async (_net, base) => {
    const { h } = handle(client(base, {}, { system: { fetch: shortFetch() } }), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_truncated')
  })

  add('past maxBuffer is refused in memory', async (_net, base) => {
    const { h } = handle(client(base, {}, { maxBuffer: 100 }), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_too_large')
  })

  add('past maxBuffer with no declared length is refused as it arrives', async (net, base) => {
    net.fault('chunked')
    const { h } = handle(client(base, {}, { maxBuffer: 100 }), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_too_large')
  })

  add('a digest that does not match fails closed', async (net, base) => {
    net.fault('corrupt')
    const { h } = handle(client(base), slot)
    if (has('digest')) {
      strictEqual((await refused(h.bytes())).code, 'binary_digest_mismatch')
    }
    else {
      await h.bytes()
      strictEqual(h.info().digest.verified, false)
    }
  })

  add('a SHA-512 Content-Digest is verified', async (net, base) => {
    net.fault('sha512')
    const { h } = handle(client(base), slot)
    await h.bytes()
    deepStrictEqual(h.info().digest, { algorithm: 'sha-512', verified: has('digest') })
  })

  add('requireDigest refuses a file with no digest', async (net, base) => {
    net.fault('nodigest')
    const { h } = handle(client(base, { requireDigest: true }), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_digest_required')
  })

  add('read: false refuses before any request', async (net, base) => {
    const { h } = handle(client(base, { read: false }), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_denied')
    if (has('fs')) {
      const dir = tmpdir()
      Fs.writeFileSync(Path.join(dir, 'kept.bin'), 'mine')
      strictEqual((await refused(h.save(Path.join(dir, 'kept.bin')))).code, 'binary_denied')
    }
    strictEqual(net.arrivals.length, 0)
  })

  add('progress reports the count, and once at the end', async (net, base) => {
    const seen: any[] = []
    const { h } = handle(client(base), slot)
    await h.bytes(undefined, { progress: (p: any) => seen.push(p) })
    ok(0 < seen.length)
    deepStrictEqual(seen[seen.length - 1], { slot: slot.slot, direction: 'read', count: SIZE,
      total: SIZE, attempt: 1, restarted: false })
  })

  if (has('stream')) {
    add('stream() yields the file a chunk at a time', async (net, base) => {
      const { h } = handle(client(base), slot)
      const reader = await h.stream()
      const chunks: Buffer[] = []
      for await (const chunk of reader) chunks.push(Buffer.from(chunk))
      deepStrictEqual(Buffer.concat(chunks), net.file(url))
      strictEqual(reader.info.size, SIZE)
    })

    add('stream() fails on its last read when bytes are missing', async (_net, base) => {
      const { h } = handle(client(base, {}, { system: { fetch: shortFetch() } }), slot)
      const reader = await h.stream()
      let err: any
      try { for await (const _chunk of reader) { } } catch (e) { err = e }
      strictEqual(err?.code, 'binary_truncated')
    })

    add('pipe() writes into a callback and a WritableStream', async (net, base) => {
      const { ent, h } = handle(client(base), slot)
      const got: Buffer[] = []
      strictEqual(await h.pipe((chunk: Uint8Array) => { got.push(Buffer.from(chunk)) }), ent)
      deepStrictEqual(Buffer.concat(got), net.file(url))
      const written: Buffer[] = []
      await h.pipe(new WritableStream({ write: (c: Uint8Array) => { written.push(Buffer.from(c)) } }))
      deepStrictEqual(Buffer.concat(written), net.file(url))
    })
  }
  else {
    add('stream() and pipe() name the stream plugin', async (_net, base) => {
      const { h } = handle(client(base), slot)
      for (const err of [await refused(h.stream()), await refused(h.pipe(() => undefined))]) {
        strictEqual(err.code, 'binary_feature_inactive')
        ok(err.message.includes('stream plugin'), err.message)
      }
    })
  }

  if (has('fs')) {
    add('save() writes the file whole, owner-only, and never over one', async (net, base) => {
      const dir = tmpdir()
      const file = Path.join(dir, 'out.bin')
      const { ent, h } = handle(client(base), slot)
      strictEqual(await h.save(file), ent)
      deepStrictEqual(Fs.readFileSync(file), net.file(url))
      if ('win32' !== process.platform) strictEqual(Fs.statSync(file).mode & 0o777, 0o600)
      Fs.writeFileSync(file, 'mine')
      net.arrivals.length = 0
      strictEqual((await refused(h.save(file))).code, 'binary_exists')
      strictEqual(Fs.readFileSync(file, 'utf8'), 'mine')
      strictEqual(net.arrivals.length, 0, 'an existing file is refused before any request')
      await h.save(file, { overwrite: true })
      deepStrictEqual(Fs.readFileSync(file), net.file(url))
      deepStrictEqual(partials(dir), [])
    })

    add('save() never writes through a link', async (net, base) => {
      const dir = tmpdir()
      const aim = Path.join(dir, 'aim.txt')
      Fs.writeFileSync(aim, 'kept')
      const link = Path.join(dir, 'link.bin')
      try { Fs.symlinkSync(aim, link) } catch (_e) { return }
      const { h } = handle(client(base), slot)
      strictEqual((await refused(h.save(link, { overwrite: true }))).code, 'binary_path_refused')
      strictEqual(Fs.readFileSync(aim, 'utf8'), 'kept')
      strictEqual(net.arrivals.length, 0, 'a link is refused before any request')
    })

    add('a failed save leaves no partial file', async (_net, base) => {
      const dir = tmpdir()
      const { h } = handle(client(base, {}, { system: { fetch: shortFetch() } }), slot)
      strictEqual((await refused(h.save(Path.join(dir, 'x.bin')))).code, 'binary_truncated')
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    add('an undeclared length past maxBytes fails, and leaves no partial file', async (net, base) => {
      net.fault('chunked')
      const dir = tmpdir()
      const { h } = handle(client(base, { maxBytes: 100 }), slot)
      strictEqual((await refused(h.save(Path.join(dir, 'x.bin')))).code, 'binary_too_large')
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    add('a cancelled save leaves no partial file', async (net, base) => {
      net.fault('stall')
      const dir = tmpdir()
      const ctl = new AbortController()
      const { h } = handle(client(base), slot)
      const err = await refused(h.save(Path.join(dir, 'x.bin'), undefined, {
        signal: ctl.signal, progress: () => ctl.abort(),
      }))
      strictEqual(err.code, 'request_aborted')
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    for (const [given, expected] of [
      ['../../etc/passwd', 'passwd'], ['/abs/x.wav', 'x.wav'], ['C:\\dir\\y.wav', 'y.wav'],
      ['CON.wav', '_CON.wav'], ['a\u0001b\r\n.wav', 'ab.wav'], ['..', undefined],
    ] as [string, string | undefined][]) {
      add('saveInto() makes the name ' + JSON.stringify(given) + ' safe', async (net, base) => {
        net.fault(undefined, given)
        const dir = tmpdir()
        const { h } = handle(client(base), slot)
        if (null == expected) {
          strictEqual((await refused(h.saveInto(dir))).code, 'binary_path_refused')
          await h.saveInto(dir, { name: 'mine.bin' })
          deepStrictEqual(Fs.readdirSync(dir), ['mine.bin'])
        }
        else {
          await h.saveInto(dir)
          deepStrictEqual(Fs.readdirSync(dir), [expected])
          deepStrictEqual(Fs.readFileSync(Path.join(dir, expected)), net.file(url))
        }
      })
    }
  }
  else {
    add('save() and saveInto() name the fs plugin', async (_net, base) => {
      const { h } = handle(client(base), slot)
      for (const err of [await refused(h.save('x')), await refused(h.saveInto('.'))]) {
        strictEqual(err.code, 'binary_feature_inactive')
        ok(err.message.includes('fs plugin'), err.message)
      }
    })
  }

  return out
}


function writeCases(slot: Slot): BinaryCase[] {
  const label = slot.entity + '.' + slot.op + (('' === slot.slot) ? '' : ':' + slot.slot)
  const out: BinaryCase[] = []
  const add = (name: string, run: (net: Net, base: string) => Promise<void>) =>
    out.push({ name: label + ': ' + name, run: (net: Net) => run(net, (net as any).base) })
  const content = Buffer.from('RIFF\u0000\u00ff' + label + '\r\n--', 'latin1')

  add('put() sends bytes and resolves to the entity', async (net, base) => {
    const sdk = client(base)
    const { ent, h } = handle(sdk, slot)
    strictEqual(await h.put(sdk.binary.bytes(new Uint8Array(content))), ent)
    deepStrictEqual(net.arrivals[0].body, content)
    strictEqual(h.info().etag, '"v2"')
  })

  add('a string is content, never a path', async (net, base) => {
    const { h } = handle(client(base), slot)
    await h.put('/etc/passwd')
    strictEqual(net.arrivals[0].body.toString('utf8'), '/etc/passwd')
  })

  add('put() is conditional', async (net, base) => {
    const sdk = client(base)
    const { h } = handle(sdk, slot)
    strictEqual((await refused(h.put(sdk.binary.bytes(content), { ifMatch: '"other"' }))).status, 412)
    await h.put(sdk.binary.bytes(content), { ifMatch: ETAG })
    strictEqual(net.arrivals[1].headers['if-match'], ETAG)
    strictEqual((await refused(h.put(sdk.binary.bytes(content), { ifNoneMatch: '*' }))).status, 412)
  })

  add('write: false refuses before any request, by handle and by operation', async (net, base) => {
    const sdk = client(base, { write: false })
    const { ent, h } = handle(sdk, slot)
    strictEqual((await refused(h.put(sdk.binary.bytes(content)))).code, 'binary_denied')
    const select = '' === slot.slot ? {} : { $action: slot.slot }
    strictEqual((await refused(ent[slot.op]({ ...params(slot.point), ...select,
      $body: sdk.binary.bytes(content) }))).code, 'binary_denied')
    strictEqual(net.arrivals.length, 0)
  })

  if (has('digest')) {
    add('put() sends a digest of the content', async (net, base) => {
      const sdk = client(base)
      const { h } = handle(sdk, slot)
      await h.put(sdk.binary.bytes(content), { digest: 'sha-256' })
      strictEqual(net.arrivals[0].headers['repr-digest'], sha('sha-256', content))
    })
  }

  if (has('fs')) {
    add('put() streams a file named in code', async (net, base) => {
      const dir = tmpdir()
      const file = Path.join(dir, 'up.bin')
      Fs.writeFileSync(file, content)
      const sdk = client(base)
      const { h } = handle(sdk, slot)
      const seen: any[] = []
      await h.put(sdk.binary.path(file), undefined, { progress: (p: any) => seen.push(p) })
      deepStrictEqual(net.arrivals[0].body, content)
      strictEqual(net.arrivals[0].headers['content-length'], String(content.byteLength))
      strictEqual(seen[seen.length - 1].count, content.byteLength)
    })

    add('a failed upload of a file carries neither its bytes nor its path', async (net, base) => {
      const dir = tmpdir()
      const file = Path.join(dir, 'secret-name.bin')
      Fs.writeFileSync(file, content)
      const sdk = client(base)
      const { h } = handle(sdk, slot)
      const err = await refused(h.put(sdk.binary.path(file), { ifMatch: '"other"' }))
      const text = JSON.stringify(err) + String(err.message) + String(err.stack)
      ok(!text.includes(label), text)
      ok(!text.includes('secret-name'), text)
    })
  }
  else {
    add('binary.path() names the fs plugin', async (_net, base) => {
      let err: any
      try { client(base).binary.path('x') } catch (e) { err = e }
      strictEqual(err?.code, 'binary_feature_inactive')
      ok(err.message.includes('fs plugin'), err.message)
    })
  }

  if (has('stream')) {
    add('put() streams a source once, and refuses it spent', async (net, base) => {
      const sdk = client(base)
      const { h } = handle(sdk, slot)
      const src = sdk.binary.stream((async function* () { yield content.subarray(0, 3); yield content.subarray(3) })())
      await h.put(src)
      deepStrictEqual(net.arrivals[0].body, content)
      strictEqual((await refused(h.put(src))).code, 'binary_source_spent')
    })
  }
  else {
    add('binary.stream() names the stream plugin', async (_net, base) => {
      let err: any
      try { client(base).binary.stream((async function* () { })()) } catch (e) { err = e }
      strictEqual(err?.code, 'binary_feature_inactive')
      ok(err.message.includes('stream plugin'), err.message)
    })
  }

  return out
}


function multipartCases(slot: Slot): BinaryCase[] {
  const label = slot.entity + '.' + slot.op + (null == slot.point.select?.$action ? '' :
    ':' + slot.point.select.$action)
  const out: BinaryCase[] = []
  if (!has('fs') && !has('stream')) return out
  const field = slot.point.body.fields.find((f: any) => true === f.binary)
  const content = Buffer.from('part\u0000\u00ff' + label, 'latin1')

  out.push({
    name: label + ': a multipart body streams its file part',
    run: async (net) => {
      const sdk = client((net as any).base)
      let src: any
      if (has('fs')) {
        const file = Path.join(tmpdir(), 'part.bin')
        Fs.writeFileSync(file, content)
        src = sdk.binary.path(file, { type: 'application/octet-stream' })
      }
      else {
        src = sdk.binary.stream((async function* () { yield content })(), { name: 'part.bin' })
      }
      const select = null == slot.point.select?.$action ? {} : { $action: slot.point.select.$action }
      await sdk[slot.accessor]()[slot.op]({ ...params(slot.point), ...select, [field.name]: src })
      const body = net.arrivals[0].body.toString('latin1')
      ok(body.includes('filename="part.bin"'), body)
      ok(body.includes(content.toString('latin1')), body)
    },
  })
  return out
}


describe('binary', () => {
  const found = slots()
  const CASES = [
    ...found.read.flatMap(readCases),
    ...found.write.flatMap(writeCases),
    ...found.multipart.flatMap(multipartCases),
  ]

  let server: any
  let base = ''
  let fault: Fault = undefined
  let name = 'take.bin'
  const files: Record<string, Buffer> = {}
  const arrivals: Arrived[] = []
  let ran = 0
  let failed = 0

  const file = (url: string): Buffer => {
    if (null == files[url]) {
      const buf = Buffer.alloc(SIZE)
      for (let i = 0; i < SIZE; i++) buf[i] = (i * 7 + url.length) & 255
      files[url] = buf
    }
    return files[url]
  }

  const net: any = {
    fault: (f: Fault, n?: string) => { fault = f; name = n ?? 'take.bin' },
    arrivals,
    file,
  }

  const point = (url: string): any => {
    for (const s of [...found.read, ...found.write]) {
      const u = '/' + (s.point.parts || []).map((p: string) => /^\{/.test(p) ? 'p1' : p).join('/')
      if (u === url) return s.point
    }
    return undefined
  }

  before(async () => {
    server = createServer((req, res) => {
      const chunks: Buffer[] = []
      req.on('data', (c: Buffer) => chunks.push(c))
      req.on('end', () => {
        const url = String(req.url).split('?')[0]
        arrivals.push({ method: String(req.method), url, headers: req.headers,
          body: Buffer.concat(chunks) })

        if ('GET' !== req.method) {
          if ((null != req.headers['if-match'] && ETAG !== req.headers['if-match']) ||
            '*' === req.headers['if-none-match']) {
            res.writeHead(412, { 'content-type': 'application/json' })
            return res.end(JSON.stringify({ error: 'precondition' }))
          }
          res.writeHead(200, { 'content-type': 'application/json', etag: '"v2"' })
          return res.end(JSON.stringify({ id: 'p1' }))
        }

        const body = file(url)
        const media = String(point(url)?.response?.media || 'application/octet-stream')
        const headers: Record<string, any> = {
          'content-type': 'wrongtype' === fault ? 'text/html' : media,
          etag: ETAG,
          'accept-ranges': 'bytes',
          'content-disposition': /^[\x20-\x7e]*$/.test(name) ?
            'attachment; filename="' + name.replace(/["\\]/g, (c) => '\\' + c) + '"' :
            'attachment; filename*=UTF-8\'\'' + encodeURIComponent(name),
        }
        if ('nodigest' !== fault && 'sha512' !== fault) {
          headers['repr-digest'] = sha('sha-256', 'corrupt' === fault ? Buffer.from('x') : body)
        }
        if ('sha512' === fault) {
          headers['content-digest'] = sha('sha-512', body)
        }

        const range = /^bytes=(\d*)-(\d*)$/.exec(String(req.headers.range || ''))
        if (null != range && 'norange' !== fault) {
          let start = '' === range[1] ? SIZE - Number(range[2]) : Number(range[1])
          let end = '' === range[1] ? SIZE - 1 : Math.min(Number(range[2]), SIZE - 1)
          if ('badrange' === fault) { start += 1; end += 1 }
          const part = body.subarray(start, end + 1)
          res.writeHead(206, { ...headers, 'content-range': 'bytes ' + start + '-' + end + '/' + SIZE,
            'content-length': part.byteLength })
          return res.end(part)
        }

        if ('gzip' === fault) {
          const zipped = gzipSync(body)
          res.writeHead(200, { ...headers, 'content-encoding': 'gzip', 'content-length': zipped.byteLength })
          return res.end(zipped)
        }

        if ('chunked' === fault) {
          res.writeHead(200, headers)
          res.write(body.subarray(0, 1000))
          return res.end(body.subarray(1000))
        }

        res.writeHead(200, { ...headers, 'content-length': body.byteLength })
        if ('stall' === fault) {
          res.write(body.subarray(0, 1000))
          return
        }
        res.end(body)
      })
    })
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
    base = 'http://127.0.0.1:' + (server.address() as AddressInfo).port
    net.base = base
  })

  after(async () => {
    console.log('binary: ran ' + ran + ' case(s), ' + failed + ' failed')
    server.closeAllConnections?.()
    await new Promise((resolve) => server.close(resolve))
  })

  test('this SDK has a binary slot to drive', () => {
    ok(0 < CASES.length, 'no binary slot was found')
  })

  for (const kase of CASES) {
    test(kase.name, async () => {
      ran++
      arrivals.length = 0
      fault = undefined
      name = 'take.bin'
      try {
        await kase.run(net)
      }
      catch (err) {
        failed++
        throw err
      }
    })
  }
})
