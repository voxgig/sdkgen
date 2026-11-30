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
    // An upload session's append is its driver's, not a slot.
    if ('function' === typeof PROBE[accessor]().send) continue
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


// A transport that keeps each fetch definition it is handed, then sends it.
function recording(): { defs: any[], fetch: any } {
  const defs: any[] = []
  return { defs, fetch: async (url: string, def: any) => { defs.push(def); return fetch(url, def) } }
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

    add('a file upload is marked a transfer, with a reopen for another attempt', async (_net, base) => {
      const file = Path.join(tmpdir(), 'again.bin')
      Fs.writeFileSync(file, content)
      const seen = recording()
      const sdk = client(base, {}, { system: { fetch: seen.fetch } })
      const { h } = handle(sdk, slot)
      await h.put(sdk.binary.path(file))
      strictEqual(seen.defs[0].transfer?.direction, 'write')
      strictEqual(typeof seen.defs[0].reopen, 'function')
      deepStrictEqual(Buffer.from(await new Response(seen.defs[0].reopen()).arrayBuffer()), content)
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

    add('a streamed upload is marked a transfer, with no reopen', async (_net, base) => {
      const seen = recording()
      const sdk = client(base, {}, { system: { fetch: seen.fetch } })
      const { h } = handle(sdk, slot)
      await h.put(sdk.binary.stream((async function* () { yield content })()))
      strictEqual(seen.defs[0].transfer?.direction, 'write')
      strictEqual(seen.defs[0].transfer?.slot, slot.slot)
      strictEqual(seen.defs[0].reopen, undefined)
    })

    add('a stream source past maxBuffer still moves, unbuffered', async (net, base) => {
      const sdk = client(base, {}, { maxBuffer: 1024 })
      const { h } = handle(sdk, slot)
      await h.put(sdk.binary.stream((async function* () {
        for (let i = 0; i < 64; i++) yield new Uint8Array(512).fill(i)
      })()))
      strictEqual(net.arrivals[0].body.length, 64 * 512)
      strictEqual(net.arrivals[0].body[64 * 512 - 1], 63)
    })

    add('a source that fails mid-send under its transfer limits reports its own error', async (_net, base) => {
      const sdk = client(base, { idle: 5000, connect: 5000 })
      const { h } = handle(sdk, slot)
      const src = sdk.binary.stream((async function* () {
        yield new Uint8Array(65536)
        throw new Error('the source broke mid-send')
      })())
      const err = await refused(h.put(src))
      strictEqual(err.code, 'binary_source_refused')
      ok(!/the source broke mid-send/.test(err.message + JSON.stringify(err)), err.message)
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


// The same handle in test mode, against the test feature's byte store: no
// listener, every slot seeded or written through the feature itself.
describe('binary: store', () => {
  const found = slots()
  const STORE = 1000
  let ran = 0
  let failed = 0

  const seeded = (slot: Slot): Buffer => {
    const buf = Buffer.alloc(STORE)
    for (let i = 0; i < STORE; i++) buf[i] = (i * 13 + slot.slot.length) & 255
    return buf
  }

  // A test client whose slot holds `content`, served as the point declares.
  function offline(slot: Slot, extra: Record<string, any> = {}): any {
    const media = String(slot.point.response?.media || slot.point.body?.media ||
      'application/octet-stream')
    return (ProjectNameSDK as any).test({
      entity: { [slot.entity]: { p1: params(slot.point) } },
      binary: { [slot.entity]: { p1: { [slot.slot || '$body']: {
        data: new Uint8Array(seeded(slot)), type: media, ...extra } } } },
    }, { feature: { binary: { active: true } } })
  }

  const cases: BinaryCase[] = []
  const add = (slot: Slot, name: string, run: () => Promise<void>) => cases.push({
    name: slot.entity + ':' + (slot.slot || '(unnamed)') + ': ' + name, run: () => run() })

  for (const slot of found.read) {
    add(slot, 'bytes() reads the seeded slot, verified where it can be', async () => {
      const { h } = handle(offline(slot), slot)
      deepStrictEqual(Buffer.from(await h.bytes()), seeded(slot))
      const info = h.info()
      strictEqual(info.size, STORE)
      ok(/^"[0-9a-f]{32}"$/.test(info.etag), info.etag)
      strictEqual(info.digest?.verified, has('digest'))
    })

    add(slot, 'bytes() reads a range of each form', async () => {
      const { h } = handle(offline(slot), slot)
      deepStrictEqual(Buffer.from(await h.bytes({ range: { start: 10, length: 5 } })),
        seeded(slot).subarray(10, 15))
      deepStrictEqual(h.info().range, { start: 10, end: 14, total: STORE })
      deepStrictEqual(Buffer.from(await h.bytes({ range: { last: 4 } })), seeded(slot).subarray(STORE - 4))
    })

    add(slot, 'ifMatch reads the version named, and refuses another', async () => {
      const { h } = handle(offline(slot), slot)
      await h.bytes()
      const etag = h.info().etag
      deepStrictEqual(Buffer.from(await h.bytes({ ifMatch: etag })), seeded(slot))
      strictEqual((await refused(h.bytes({ ifMatch: '"other"' }))).status, 412)
    })

    add(slot, 'a seeded digest that does not match fails closed', async () => {
      const wrong = sha('sha-256', Buffer.from('not the content'))
      const { h } = handle(offline(slot, { digest: wrong }), slot)
      if (has('digest')) {
        strictEqual((await refused(h.bytes())).code, 'binary_digest_mismatch')
      }
      else {
        await h.bytes()
        strictEqual(h.info().digest?.verified, false)
      }
    })

    if (has('stream')) {
      add(slot, 'stream() and pipe() read the slot', async () => {
        const { h } = handle(offline(slot), slot)
        const chunks: Buffer[] = []
        for await (const chunk of await h.stream()) chunks.push(Buffer.from(chunk))
        deepStrictEqual(Buffer.concat(chunks), seeded(slot))
        const piped: Buffer[] = []
        await h.pipe((chunk: Uint8Array) => { piped.push(Buffer.from(chunk)) })
        deepStrictEqual(Buffer.concat(piped), seeded(slot))
      })
    }

    if (has('fs')) {
      add(slot, 'save() writes the slot to a file', async () => {
        const { ent, h } = handle(offline(slot), slot)
        const file = Path.join(tmpdir(), 'saved.bin')
        strictEqual(await h.save(file), ent)
        deepStrictEqual(Fs.readFileSync(file), seeded(slot))
      })
    }
  }

  for (const slot of found.write) {
    const read = found.read.find((r) => r.entity === slot.entity && r.slot === slot.slot)
    if (null == read) continue
    const content = Buffer.from('stored\u0000ÿ' + slot.slot, 'latin1')

    add(slot, 'put() stores what bytes() then reads, under its conditions', async () => {
      const sdk = offline(read)
      const { h } = handle(sdk, slot)
      await h.bytes()
      const before = h.info().etag
      strictEqual((await refused(h.put(sdk.binary.bytes(content), { ifMatch: '"other"' }))).status, 412)
      strictEqual((await refused(h.put(sdk.binary.bytes(content), { ifNoneMatch: '*' }))).status, 412)
      await h.put(sdk.binary.bytes(content), { ifMatch: before })
      ok(before !== h.info().etag, 'the stored version did not change')
      deepStrictEqual(Buffer.from(await h.bytes()), content)
    })

    if (has('digest')) {
      add(slot, 'put() with a digest is checked by the store', async () => {
        const sdk = offline(read)
        const { h } = handle(sdk, slot)
        await h.put(sdk.binary.bytes(content), { digest: 'sha-256' })
        deepStrictEqual(Buffer.from(await h.bytes()), content)
      })
    }

    if (has('stream')) {
      add(slot, 'put() of a stream source stores it whole', async () => {
        const sdk = offline(read)
        const { h } = handle(sdk, slot)
        await h.put(sdk.binary.stream((async function* () {
          yield content.subarray(0, 3)
          yield content.subarray(3)
        })()))
        deepStrictEqual(Buffer.from(await h.bytes()), content)
      })
    }
  }

  after(() => {
    console.log('binary: store ran ' + ran + ' case(s), ' + failed + ' failed')
  })

  test('this SDK has a slot to store', () => {
    ok(0 < cases.length, 'no binary slot was found')
  })

  for (const kase of cases) {
    test(kase.name, async () => {
      ran++
      try {
        await kase.run({} as Net)
      }
      catch (err) {
        failed++
        throw err
      }
    })
  }
})


// A save() that survives a broken body, against a listener that cuts its
// answers, changes its file, ignores ranges or offers only a weak validator;
// then the same against the test feature's store, offline.
describe('binary: resume', () => {
  const found = slots()
  const read = found.read[0]
  let server: any
  let base = ''
  let ran = 0
  let failed = 0

  type Plan = { cuts: number[], version: number, weak: boolean, norange: boolean, lie: boolean,
    retagAfter?: number }
  let plan: Plan = { cuts: [], version: 1, weak: false, norange: false, lie: false }
  const gets: Record<string, any>[] = []

  const version = (v: number): Buffer => {
    const buf = Buffer.alloc(SIZE)
    for (let i = 0; i < SIZE; i++) buf[i] = (i * 7 + v * 31) & 255
    return buf
  }
  const tag = (v: number) => (plan.weak ? 'W/' : '') + '"r' + v + '"'

  before(async () => {
    server = createServer((req, res) => {
      gets.push(req.headers)
      if (null != plan.retagAfter && plan.retagAfter < gets.length) plan.version = 2
      const body = version(plan.version)
      const media = String(read?.point?.response?.media || 'application/octet-stream')
      const headers: Record<string, any> = {
        'content-type': media, etag: tag(plan.version), 'accept-ranges': 'bytes',
        'repr-digest': sha('sha-256', body),
      }
      const range = /^bytes=(\d+)-(\d*)$/.exec(String(req.headers.range || ''))
      const ifRange = req.headers['if-range']
      const honour = null != range && !plan.norange && (null == ifRange || ifRange === tag(plan.version))
      let status = 200
      let part = body
      if (honour || (plan.lie && null != range)) {
        const start = Number(range![1])
        const end = '' === range![2] ? SIZE - 1 : Number(range![2])
        part = body.subarray(start, end + 1)
        status = 206
        headers['content-range'] = 'bytes ' + start + '-' + end + '/' + SIZE
      }
      headers['content-length'] = part.byteLength
      res.writeHead(status, headers)
      const cut = plan.cuts.shift()
      if (null == cut) return res.end(part)
      res.write(part.subarray(0, cut), () => setTimeout(() => res.socket?.destroy(), 20))
    })
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
    base = 'http://127.0.0.1:' + (server.address() as AddressInfo).port
  })

  after(async () => {
    console.log('binary: resume ran ' + ran + ' case(s), ' + failed + ' failed')
    server.closeAllConnections?.()
    await new Promise((resolve) => server.close(resolve))
  })

  const cases: { name: string, run: () => Promise<void> }[] = []
  const add = (name: string, run: () => Promise<void>) => cases.push({ name, run })

  if (null != read && has('fs') && has('resume')) {
    add('a cut body is asked again from where it stopped, If-Range on its validator', async () => {
      plan.cuts = [1000]
      const { h } = handle(client(base), read)
      const file = Path.join(tmpdir(), 'r.bin')
      const seen: any[] = []
      await h.save(file, undefined, { progress: (p: any) => seen.push(p) })
      deepStrictEqual(Fs.readFileSync(file), version(1))
      strictEqual(gets.length, 2)
      strictEqual(gets[1].range, 'bytes=1000-' + (SIZE - 1))
      strictEqual(gets[1]['if-range'], '"r1"')
      const last = seen[seen.length - 1]
      strictEqual(last.count, SIZE)
      strictEqual(last.attempt, 2)
      strictEqual(last.restarted, false)
      deepStrictEqual(partials(Path.dirname(file)), [])
    })

    add('three cuts at different offsets still make one whole file', async () => {
      plan.cuts = [500, 20000, 9000]
      const { h } = handle(client(base), read)
      const file = Path.join(tmpdir(), 'r.bin')
      await h.save(file)
      deepStrictEqual(Fs.readFileSync(file), version(1))
      strictEqual(gets.length, 4)
      deepStrictEqual(gets.slice(1).map((g) => g.range),
        ['bytes=500-69999', 'bytes=20500-69999', 'bytes=29500-69999'])
    })

    add('a server that ignores the range restarts the file from zero, and says so', async () => {
      plan.cuts = [4000]
      plan.norange = true
      const { h } = handle(client(base), read)
      const file = Path.join(tmpdir(), 'r.bin')
      const seen: any[] = []
      await h.save(file, undefined, { progress: (p: any) => seen.push(p) })
      deepStrictEqual(Fs.readFileSync(file), version(1))
      strictEqual(seen[seen.length - 1].restarted, true)
    })

    add('a file that changes between attempts is never joined: it restarts whole', async () => {
      plan.cuts = [30000]
      plan.retagAfter = 1
      const { h } = handle(client(base), read)
      const file = Path.join(tmpdir(), 'r.bin')
      await h.save(file)
      deepStrictEqual(Fs.readFileSync(file), version(2))
      strictEqual(gets[1]['if-range'], '"r1"')
    })

    add('with restart: false a changed file fails binary_changed, and leaves nothing', async () => {
      plan.cuts = [30000]
      plan.retagAfter = 1
      const { h } = handle(client(base, { restart: false }), read)
      const dir = tmpdir()
      strictEqual((await refused(h.save(Path.join(dir, 'r.bin')))).code, 'binary_changed')
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    add('a server that answers a resume with another version is refused', async () => {
      plan.cuts = [30000]
      plan.retagAfter = 1
      plan.lie = true
      const { h } = handle(client(base), read)
      const dir = tmpdir()
      strictEqual((await refused(h.save(Path.join(dir, 'r.bin')))).code, 'binary_truncated')
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    add('a weak validator means no resume: one request, and the failure is final', async () => {
      plan.cuts = [1000]
      plan.weak = true
      const { h } = handle(client(base), read)
      const dir = tmpdir()
      await refused(h.save(Path.join(dir, 'r.bin'), { keepPartial: true }))
      strictEqual(gets.length, 1)
      deepStrictEqual(Fs.readdirSync(dir), [])
      strictEqual(h.token(), undefined)
    })

    add('the attempts option bounds the loop', async () => {
      plan.cuts = [100, 100, 100, 100]
      const { h } = handle(client(base, { attempts: 3 }), read)
      const dir = tmpdir()
      await refused(h.save(Path.join(dir, 'r.bin')))
      strictEqual(gets.length, 3)
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    if (has('digest')) {
      add('the digest is verified over the whole resumed file', async () => {
        plan.cuts = [33333]
        const { h } = handle(client(base), read)
        await h.save(Path.join(tmpdir(), 'r.bin'))
        deepStrictEqual(h.info().digest, { algorithm: 'sha-256', verified: true })
      })
    }

    add('a kept partial resumes in another client from its token', async () => {
      plan.cuts = [5000]
      const dir = tmpdir()
      const file = Path.join(dir, 'r.bin')
      const first = handle(client(base, { attempts: 1 }), read).h
      await refused(first.save(file, { keepPartial: true }))
      const token = first.token()
      strictEqual(token.offset, 5000)
      strictEqual(token.size, SIZE)
      strictEqual(token.etag, '"r1"')
      ok(!JSON.stringify(token).includes(dir), 'the token names a path')
      strictEqual(partials(dir).length, 1)

      const other = handle(client(base), read).h
      for (const bad of [{ ...token, slot: 'other' }, { ...token, offset: 4000 },
        { ...token, etag: 'W/"r1"' }, { ...token, part: '../x.part' }]) {
        strictEqual((await refused(other.save(file, { resume: bad }))).code, 'binary_resume_invalid')
      }
      strictEqual(gets.length, 1)
      await other.save(file, { resume: token })
      deepStrictEqual(Fs.readFileSync(file), version(1))
      strictEqual(gets[1].range, 'bytes=5000-69999')
      strictEqual(gets[1]['if-range'], '"r1"')
      deepStrictEqual(partials(dir), [])
    })

    if (has('stream')) {
      add('stream() is not resumed: a cut stream fails once', async () => {
        plan.cuts = [1000]
        const { h } = handle(client(base), read)
        const reader = await h.stream()
        await refused((async () => { for await (const _c of reader) { } })())
        strictEqual(gets.length, 1)
      })
    }
  }
  else if (null != read && has('fs')) {
    add('without the resume plugin a cut save fails once, and a token is refused', async () => {
      plan.cuts = [1000]
      const { h } = handle(client(base), read)
      const dir = tmpdir()
      await refused(h.save(Path.join(dir, 'r.bin'), { keepPartial: true }))
      strictEqual(gets.length, 1)
      deepStrictEqual(Fs.readdirSync(dir), [])
      const err = await refused(h.save(Path.join(dir, 'r.bin'), { resume: { binary$: 'resume' } }))
      strictEqual(err.code, 'binary_feature_inactive')
      ok(err.message.includes('resume plugin'), err.message)
    })
  }

  // The same loop against the store and its simulated faults: no socket.
  if (null != read && has('fs') && has('resume')) {
    const seed = version(3)
    const offline = (net: any, opts: any = {}) => (ProjectNameSDK as any).test({
      entity: { [read.entity]: { p1: params(read.point) } },
      binary: { [read.entity]: { p1: { [read.slot || '$body']: {
        data: new Uint8Array(seed), type: read.point.response.media } } } },
      net,
    }, { feature: { binary: { active: true, ...opts } } })

    add('offline: a cut in the store\'s answer is resumed to the whole file', async () => {
      const { h } = handle(offline({ body: { cut: { after: 12345, times: 2 } } }), read)
      const file = Path.join(tmpdir(), 'r.bin')
      await h.save(file)
      deepStrictEqual(Fs.readFileSync(file), seed)
      if (has('digest')) strictEqual(h.info().digest?.verified, true)
    })

    if (has('digest')) {
      add('offline: a corrupt byte fails the digest, and nothing is kept', async () => {
        const { h } = handle(offline({ body: { corrupt: { at: 777 } } }), read)
        const dir = tmpdir()
        strictEqual((await refused(h.save(Path.join(dir, 'r.bin'), { keepPartial: true }))).code,
          'binary_digest_mismatch')
        deepStrictEqual(Fs.readdirSync(dir), [])
      })
    }

    add('offline: a stall shorter than the idle limit is waited through', async () => {
      const slept: number[] = []
      const { h } = handle(offline({ sleep: (ms: number) => { slept.push(ms) },
        body: { stall: { after: 100, ms: 5 } } }), read)
      const file = Path.join(tmpdir(), 'r.bin')
      await h.save(file)
      deepStrictEqual(Fs.readFileSync(file), seed)
      deepStrictEqual(slept, [5])
    })
  }

  test('this SDK has a save() to resume, or says why not', () => {
    ok(0 < cases.length || null == read || !has('fs'), 'no resume case was built')
  })

  for (const kase of cases) {
    test(kase.name, async () => {
      ran++
      gets.length = 0
      plan = { cuts: [], version: 1, weak: false, norange: false, lie: false }
      try {
        await kase.run()
      }
      catch (err) {
        failed++
        throw err
      }
    })
  }
})


// Every upload session entity this SDK has, driven by send() against a
// listener that speaks the entity's dialect (tus 1.0.0, or the IETF draft
// "Resumable Uploads for HTTP", revision 15) and misbehaves per case: drops
// the connection mid-append, moves the offset on, expires the session, or
// puts it on another origin.

type SessionFault = 'drop' | 'advance' | 'expire' | 'lapse' | 'elsewhere' | 'limit' | undefined

type SessionRef = { entity: string, accessor: string, path: string, dialect: string }

type Kept = { id: string, size: number, bytes: Buffer, dialect: string, location: string }


const SESSION_SIZE = 5000

function sessionContent(seed: number): Buffer {
  const buf = Buffer.alloc(SESSION_SIZE)
  for (let i = 0; i < SESSION_SIZE; i++) buf[i] = (i * 13 + seed) & 255
  return buf
}


function sessions(): SessionRef[] {
  const acc = accessors(PROBE)
  const out: SessionRef[] = []
  for (const ename of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[ename]
    if (null == accessor || 'function' !== typeof PROBE[accessor]().send) continue
    let dialect = ''
    try { dialect = client('http://127.0.0.1:1')[accessor]().token().dialect } catch (_e) { }
    const create = (CONFIG.entity[ename].op?.create?.points || [])[0]
    if (null == create || '' === dialect) continue
    out.push({ entity: ename, accessor, path: '/' + create.parts.join('/'), dialect })
  }
  return out
}


describe('binary: session', () => {
  const FOUND = sessions()
  let server: any
  let elsewhere: any
  let base = ''
  let other = ''
  let fault: SessionFault = undefined
  let ran = 0
  let failed = 0
  const kept: Record<string, Kept> = {}
  const patches: { headers: Record<string, any>, length: number }[] = []
  const reads: any[] = []

  const dialectOf = (url: string) => FOUND.find((f) => url.startsWith(f.path))?.dialect

  const answer = (res: any, status: number, headers: Record<string, any>, body?: any) => {
    res.writeHead(status, headers)
    res.end(null == body ? undefined : JSON.stringify(body))
  }

  before(async () => {
    server = createServer((req, res) => {
      const url = String(req.url).split('?')[0]
      const dialect = dialectOf(url)
      const chunks: Buffer[] = []
      let dropped = false
      req.on('data', (c: Buffer) => {
        chunks.push(c)
        if ('drop' === fault && 'PATCH' === req.method && 1000 <= Buffer.concat(chunks).length) {
          fault = undefined
          dropped = true
          const at = /\/([^/]+)$/.exec(url)?.[1] || ''
          const k = kept[at]
          if (null != k) k.bytes = Buffer.concat([k.bytes, Buffer.concat(chunks).subarray(0, 600)])
          req.socket.destroy()
        }
      })
      req.on('end', () => {
        if (dropped) return
        const body = Buffer.concat(chunks)
        const own = 'tus' === dialect ? { 'tus-resumable': '1.0.0' } : {}
        if ('POST' === req.method) {
          const spec = JSON.parse(body.toString('utf8') || '{}')
          const id = 's' + Object.keys(kept).length
          const location = 'elsewhere' === fault ? other + url + '/' + id : url + '/' + id
          kept[id] = { id, size: Number(spec.size), bytes: Buffer.alloc(0), dialect: String(dialect), location }
          return answer(res, 201, { 'content-type': 'application/json', location, ...own },
            { id, size: kept[id].size, offset: 0 })
        }
        const id = /\/([^/]+)$/.exec(url)?.[1] || ''
        const k = kept[id]
        if (null == k || 'expire' === fault || ('lapse' === fault && 'PATCH' === req.method)) {
          return answer(res, 404, { 'content-type': 'application/json' }, { error: 'gone' })
        }
        if ('GET' === req.method) {
          reads.push(id)
          return answer(res, 200, {
            'content-type': 'application/json', ...own,
            ...('ietf' === k.dialect ? { 'upload-offset': String(k.bytes.length) } : {}),
            ...('limit' === fault ? { 'upload-limit': 'max-append-size=700' } : {}),
          }, { id, size: k.size, offset: k.bytes.length })
        }
        if ('DELETE' === req.method) {
          delete kept[id]
          return answer(res, 204, own)
        }
        patches.push({ headers: req.headers, length: body.length })
        const type = String(req.headers['content-type'] || '')
        const offset = Number(req.headers['upload-offset'])
        if ('tus' === k.dialect && ('1.0.0' !== req.headers['tus-resumable'] ||
          'application/offset+octet-stream' !== type)) {
          return answer(res, 412, own)
        }
        if ('ietf' === k.dialect && ('10' !== req.headers['upload-draft-interop-version'] ||
          'application/partial-upload' !== type)) {
          return answer(res, 400, {})
        }
        if ('advance' === fault) {
          fault = undefined
          k.bytes = Buffer.concat([k.bytes, body.subarray(0, 100)])
        }
        if (offset !== k.bytes.length) {
          return answer(res, 409, { ...own, 'upload-offset': String(k.bytes.length),
            ...('ietf' === k.dialect ? { 'upload-complete': '?0' } : {}) })
        }
        k.bytes = Buffer.concat([k.bytes, body])
        const complete = k.bytes.length === k.size
        if ('ietf' === k.dialect && complete !== ('?1' === req.headers['upload-complete'])) {
          return answer(res, 400, {})
        }
        return answer(res, 204, { ...own, 'upload-offset': String(k.bytes.length),
          ...('ietf' === k.dialect ? { 'upload-complete': complete ? '?1' : '?0' } : {}) })
      })
    })
    elsewhere = createServer((_req, res) => answer(res, 500, {}))
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
    await new Promise<void>((resolve) => elsewhere.listen(0, 'localhost', resolve))
    base = 'http://127.0.0.1:' + (server.address() as AddressInfo).port
    other = 'http://localhost:' + (elsewhere.address() as AddressInfo).port
  })

  after(async () => {
    console.log('binary: session ran ' + ran + ' case(s), ' + failed + ' failed')
    server.closeAllConnections?.()
    await new Promise((resolve) => server.close(resolve))
    await new Promise((resolve) => elsewhere.close(resolve))
  })

  const opened = async (sdk: any, ref: SessionRef) => {
    const ent = sdk[ref.accessor]()
    await ent.create({ size: SESSION_SIZE })
    return ent
  }

  const stored = (ent: any) => kept[ent.data().id]?.bytes

  const cases: { name: string, run: (ref: SessionRef) => Promise<void> }[] = []
  const add = (name: string, run: (ref: SessionRef) => Promise<void>) => cases.push({ name, run })
  const plugin = (ref: SessionRef) => 'tus' === ref.dialect ? 'session-tus' : 'session-rufh'

  add('send() moves the whole source in chunks, with the dialect\'s own headers', async (ref) => {
    const sdk = client(base, { session: { chunk: 1000 } })
    const ent = await opened(sdk, ref)
    const seen: any[] = []
    strictEqual(await ent.send(sessionContent(1), undefined, { progress: (p: any) => seen.push(p) }), ent)
    deepStrictEqual(stored(ent), sessionContent(1))
    strictEqual(patches.length, 5)
    const last = patches[patches.length - 1].headers
    if ('tus' === ref.dialect) strictEqual(last['tus-resumable'], '1.0.0')
    else {
      strictEqual(last['upload-complete'], '?1')
      strictEqual(patches[0].headers['upload-complete'], '?0')
    }
    strictEqual(seen[seen.length - 1].count, SESSION_SIZE)
  })

  add('a dropped append resumes from the offset the server holds', async (ref) => {
    if (!has('fs')) return
    const file = Path.join(tmpdir(), 'up.bin')
    Fs.writeFileSync(file, sessionContent(2))
    const sdk = client(base, { session: { chunk: 2000 } })
    const ent = await opened(sdk, ref)
    fault = 'drop'
    await ent.send(sdk.binary.path(file))
    deepStrictEqual(stored(ent), sessionContent(2))
  })

  add('a stream source that failed after bytes left is spent, never buffered', async (ref) => {
    if (!has('stream')) return
    const sdk = client(base, { session: { chunk: 2000 } })
    const ent = await opened(sdk, ref)
    fault = 'drop'
    const content = sessionContent(3)
    const src = sdk.binary.stream((async function* () {
      for (let i = 0; i < content.length; i += 500) yield content.subarray(i, i + 500)
    })(), { size: content.length })
    strictEqual((await refused(ent.send(src))).code, 'binary_source_spent')
    strictEqual(reads.length, 1)
  })

  add('a 409 moves the append to the offset it names', async (ref) => {
    const sdk = client(base, { session: { chunk: 1000 } })
    const ent = await opened(sdk, ref)
    fault = 'advance'
    await ent.send(sessionContent(4))
    deepStrictEqual(stored(ent), sessionContent(4))
    strictEqual(reads.length, 1)
  })

  add('an expired session is final, with its status', async (ref) => {
    for (const lapse of ['expire', 'lapse'] as SessionFault[]) {
      const sdk = client(base)
      const ent = await opened(sdk, ref)
      fault = lapse
      const err = await refused(ent.send(sessionContent(5)))
      strictEqual(err.code, 'binary_session_expired', String(lapse))
      strictEqual(err.status, 404, String(lapse))
    }
  })

  add('a token resumes the session in another client', async (ref) => {
    const sdk = client(base, { session: { chunk: 2000, attempts: 1 } })
    const ent = await opened(sdk, ref)
    fault = 'drop'
    ok(null != (await refused(ent.send(sessionContent(6)))))
    const token = JSON.parse(JSON.stringify(ent.token()))
    strictEqual(token.binary$, 'session')
    strictEqual(token.entity, ref.entity)
    const again = client(base, { session: { chunk: 2000 } })[ref.accessor]().resume(token)
    await again.send(sessionContent(6))
    deepStrictEqual(kept[token.match.id].bytes, sessionContent(6))
  })

  add('a token for another entity, or none, is refused', async (ref) => {
    const ent = client(base)[ref.accessor]()
    for (const token of [null, { binary$: 'session', entity: 'other', dialect: ref.dialect, match: {},
      offset: 0 }, { binary$: 'session', entity: ref.entity, dialect: ref.dialect, match: { id: {} },
      offset: 0 }, { binary$: 'session', entity: ref.entity, dialect: ref.dialect, match: {},
      offset: -1 }]) {
      let err: any
      try { ent.resume(token) } catch (e) { err = e }
      strictEqual(err?.code, 'binary_resume_invalid', JSON.stringify(token))
    }
  })

  add('a session on another origin is refused, and its URL is a secret', async (ref) => {
    const sdk = client(base)
    fault = 'elsewhere'
    const ent = await opened(sdk, ref)
    fault = undefined
    const told = kept[ent.data().id].location
    ok(!JSON.stringify(sdk._utility.clean(sdk._rootctx, { told })).includes(told))
    strictEqual((await refused(ent.send(sessionContent(7)))).code, 'binary_redirect_refused')
    const url = ent.token().url
    ok(url.startsWith(other), url)
    ok(!JSON.stringify(sdk._utility.clean(sdk._rootctx, { url })).includes(url))
  })

  add('write: false refuses before any request', async (ref) => {
    const ent = await opened(client(base, { write: false }), ref)
    patches.length = 0
    strictEqual((await refused(ent.send(sessionContent(8)))).code, 'binary_denied')
    strictEqual(patches.length, 0)
  })

  add('a server\'s max-append-size bounds each append', async (ref) => {
    if ('ietf' !== ref.dialect) return
    const sdk = client(base, { session: { chunk: 4000 } })
    const ent = await opened(sdk, ref)
    fault = 'limit'
    await ent.send(sessionContent(9))
    ok(patches.every((p) => p.length <= 700), JSON.stringify(patches.map((p) => p.length)))
    deepStrictEqual(stored(ent), sessionContent(9))
  })

  add('send() names the dialect\'s plugin when the SDK lacks it', async (ref) => {
    if (has(plugin(ref))) return
    const ent = await opened(client(base), ref)
    const err = await refused(ent.send(sessionContent(10)))
    strictEqual(err.code, 'binary_feature_inactive')
    ok(err.message.includes(plugin(ref) + ' plugin'), err.message)
  })

  for (const ref of FOUND) {
    for (const kase of cases) {
      const named = kase.name.startsWith('send() names')
      if (named === has(plugin(ref))) continue
      test(ref.entity + ' (' + ref.dialect + '): ' + kase.name, async () => {
        ran++
        fault = undefined
        patches.length = 0
        reads.length = 0
        try {
          await kase.run(ref)
        }
        catch (err) {
          failed++
          throw err
        }
      })
    }
  }
})



// What a server, a file system or a caller's own code may not do to a
// transfer: each case scripts the transport, or a listener of its own.
describe('binary: hardening', () => {
  const found = slots()
  const read = found.read[0]
  const write = found.write.find((w) => null != found.read.find((r) => r.entity === w.entity &&
    r.slot === w.slot)) ?? found.write[0]
  const multi = found.multipart[0]
  const media = String(read?.point?.response?.media || 'application/octet-stream')
  const FILE = Buffer.from('FILE-' + 'x'.repeat(995))
  let ran = 0
  let failed = 0
  let stall: any
  let stallBase = ''

  // A system.fetch that answers each request from a script, and counts them.
  const scripted = (reply: (url: string, def: any, n: number) => any) => {
    const calls: { url: string, def: any }[] = []
    return {
      calls,
      fetch: async (url: string, def: any) => {
        calls.push({ url, def })
        return reply(url, def, calls.length)
      },
    }
  }
  const answer = (status: number, headers: Record<string, string> = {}, body?: any) =>
    new Response([204, 304].includes(status) || null == body ? null : body, { status, headers })
  const typed = (extra: Record<string, string> = {}) => ({ 'content-type': media, ...extra })
  const via = (fetch: any, opts: Record<string, any> = {}, sdkopts: Record<string, any> = {}) =>
    client('http://api.test', opts, { ...sdkopts, system: { fetch } })
  // A body that counts what its consumer has pulled from it.
  const counted = (chunks: number, size: number, onCancel?: () => void) => {
    const seen = { pulls: 0, cancelled: false }
    const stream = new ReadableStream({
      pull(c) {
        seen.pulls++
        if (chunks < seen.pulls) c.close()
        else c.enqueue(new Uint8Array(size).fill(seen.pulls & 255))
      },
      cancel() { seen.cancelled = true; onCancel?.() },
    }, { highWaterMark: 0 })
    return { seen, stream }
  }
  const settle = async (until: () => boolean) => {
    for (let i = 0; i < 200 && !until(); i++) await new Promise((r) => setImmediate(r))
  }

  const cases: { name: string, run: () => Promise<void> }[] = []
  const add = (name: string, run: () => Promise<void>) => cases.push({ name, run })

  if (null != read) {
    add('H1: a 204, a 300 and a redirect past the hop limit are their status errors', async () => {
      for (const [status, body] of [[204, undefined], [300, 'CHOICES']] as [number, any][]) {
        const s = scripted(() => answer(status, typed(), body))
        const err = await refused(handle(via(s.fetch), read).h.bytes())
        strictEqual(err.code, 'request_status', String(status))
        strictEqual(err.status, status)
      }
      const loop = scripted((url) => answer(302, typed({ location: url }), 'NOT-THE-FILE'))
      const err = await refused(handle(via(loop.fetch), read).h.bytes())
      strictEqual(err.code, 'request_status')
      strictEqual(err.status, 302)
      strictEqual(loop.calls.length, 6)
    })

    add('H2: a Content-Range other than the range asked, or unparsable, is refused', async () => {
      const table: [any, string][] = [
        [{ last: 10 }, 'bytes 0-9/*'],
        [{ start: 0, length: 10 }, 'bytes 0-9/5'],
        [{ start: 5, length: 3 }, 'bytes 7-5/*'],
        [{ start: 0, length: 10 }, 'bytes 0-9/99999999999999999999'],
        [{ start: 0, length: 10 }, 'bytes +0-9/10'],
        [{ start: 0, length: 10 }, 'bytes 0x0-9/10'],
      ]
      for (const [range, header] of table) {
        const s = scripted(() => answer(206, typed({ 'content-range': header, 'content-length': '10' }),
          FILE.subarray(0, 10)))
        strictEqual((await refused(handle(via(s.fetch), read).h.bytes({ range }))).code,
          'binary_truncated', header)
      }
      const s = scripted(() => answer(206, typed({ 'content-range': 'bytes 0-9/1000',
        'content-length': '10' }), FILE.subarray(0, 10)))
      deepStrictEqual(Buffer.from(await handle(via(s.fetch), read).h.bytes({ range: { start: 0, length: 10 } })),
        FILE.subarray(0, 10))
    })

    add('H3: a Content-Length not all digits is undeclared; one that does not fit is too large', async () => {
      const hex = scripted(() => answer(200, typed({ 'content-length': '0x10' }), FILE))
      strictEqual((await handle(via(hex.fetch), read).h.bytes()).byteLength, FILE.length)
      const big = scripted(() => answer(200, typed({ 'content-length': '99999999999999999999' }), FILE))
      strictEqual((await refused(handle(via(big.fetch), read).h.bytes())).code, 'binary_too_large')
    })

    add('H4: a body that ends before its declared length is binary_truncated, its cause unseen', async () => {
      const s = scripted(() => answer(200, typed({ 'content-length': '10' }), new ReadableStream({
        start(c) { c.enqueue(new Uint8Array(5)); c.error(new TypeError('terminated at /local/x')) },
      })))
      const err = await refused(handle(via(s.fetch), read).h.bytes())
      strictEqual(err.code, 'binary_truncated')
      ok(!Object.keys(err).includes('cause'), 'the cause is enumerable')
      ok(!(JSON.stringify(err) + err.message).includes('/local/x'), err.message)
    })

    add('H5: a numeric option out of range takes its default; a range past 2^53 is invalid', async () => {
      if (has('stream')) {
        for (const bad of [-1, NaN, Infinity, 1.5]) {
          const s = scripted(() => answer(200, typed(), FILE))
          const reader = await handle(via(s.fetch, { maxBytes: bad }), read).h.stream()
          let n = 0
          for await (const chunk of reader) n += chunk.byteLength
          strictEqual(n, FILE.length, 'maxBytes ' + bad)
        }
      }
      const s = scripted(() => answer(200, typed(), FILE))
      strictEqual((await refused(handle(via(s.fetch), read).h.bytes({
        range: { start: Number.MAX_SAFE_INTEGER, length: 2 } }))).code, 'binary_range_invalid')
      strictEqual(s.calls.length, 0)
    })

    add('H6: a digest that does not parse fails closed; of two, the last counts', async () => {
      const bad = scripted(() => answer(200, typed({ 'repr-digest': 'sha-256=:not base64!:' }), FILE))
      strictEqual((await refused(handle(via(bad.fetch), read).h.bytes())).code, 'binary_digest_mismatch')
      const twice = scripted(() => answer(200, typed({ 'repr-digest': sha('sha-256', Buffer.from('x')) +
        ', ' + sha('sha-256', FILE) }), FILE))
      const { h } = handle(via(twice.fetch), read)
      deepStrictEqual(Buffer.from(await h.bytes()), FILE)
      strictEqual(h.info().digest?.verified, has('digest'))
    })

    add('H7: an error answer to a file point is read to 64 KiB, the rest cancelled', async () => {
      const body = counted(1024, 1024)
      const s = scripted(() => answer(500, { 'content-type': 'application/json' }, body.stream))
      const err = await refused(handle(via(s.fetch), read).h.bytes())
      strictEqual(err.status, 500)
      ok(body.seen.pulls <= 64 + 3, 'pulled ' + body.seen.pulls + ' chunks of the error body')
    })

    add('H13: the explain record never holds the transfer record', async () => {
      const canary = Buffer.from('H13-CANARY-' + 'z'.repeat(40))
      const s = scripted(() => answer(200, typed(), canary))
      const explain: any = {}
      await handle(via(s.fetch), read).h.bytes(undefined, { explain })
      ok(null != explain.fetchdef, 'no explain record')
      ok(!('transfer' in explain.fetchdef) && !('reopen' in explain.fetchdef), 'the transfer is shown')
      ok(!JSON.stringify(explain).includes(canary.toString()), 'the content reached the record')
    })

    add('H16: a refused or abandoned download releases its body', async () => {
      const wrong = counted(10, 100)
      const s = scripted(() => answer(200, { 'content-type': 'text/html' }, wrong.stream))
      strictEqual((await refused(handle(via(s.fetch), read).h.bytes())).code, 'binary_type_unexpected')
      await settle(() => wrong.seen.cancelled)
      ok(wrong.seen.cancelled, 'the refused body was not cancelled')
      if (has('stream')) {
        const left = counted(10, 100)
        const t = scripted(() => answer(200, typed(), left.stream))
        const reader = await handle(via(t.fetch), read).h.stream()
        for await (const _c of reader) break
        await settle(() => left.seen.cancelled)
        ok(left.seen.cancelled, 'an abandoned stream() did not cancel its body')
      }
    })

    add('H17: the feature knows its records weakly', async () => {
      const feature = client('http://api.test')._binary
      ok(feature._mine instanceof WeakSet, 'transfer records')
      ok(feature._info instanceof WeakMap && feature._tokens instanceof WeakMap, 'slot records')
    })

    if (has('stream')) {
      add('H19: a slow reader holds the download back', async () => {
        const body = counted(64, 1024)
        const s = scripted(() => answer(200, typed(), body.stream))
        const reader = await handle(via(s.fetch), read).h.stream()
        let taken = 0
        for await (const _c of reader) {
          if (3 <= ++taken) break
          await new Promise((r) => setImmediate(r))
        }
        ok(body.seen.pulls <= taken + 3, 'pulled ' + body.seen.pulls + ' for ' + taken + ' read')
      })
    }

    add('H20: a supplied fetch is asked not to follow, and its own redirect is refused', async () => {
      const hop = scripted(() => answer(302, typed({ location: 'http://elsewhere.test/f' }), ''))
      strictEqual((await refused(handle(via(hop.fetch), read).h.bytes())).code, 'binary_redirect_refused')
      strictEqual(hop.calls[0].def.redirect, 'manual')
      const followed = scripted(() => ({ status: 200, statusText: 'OK', redirected: true,
        url: 'http://elsewhere.test/f', headers: new Headers(typed()), body: Buffer.from(FILE) }))
      strictEqual((await refused(handle(via(followed.fetch), read).h.bytes())).code,
        'binary_redirect_refused')
    })
  }

  if (null != read && has('fs')) {
    add('H1: a 304 to a conditional save leaves the file and creates nothing', async () => {
      const dir = tmpdir()
      const file = Path.join(dir, 'keep.wav')
      Fs.writeFileSync(file, 'PRECIOUS-LOCAL-COPY')
      const s = scripted(() => answer(304, typed({ etag: '"v1"' })))
      const err = await refused(handle(via(s.fetch), read).h.save(file,
        { overwrite: true, ifNoneMatch: '"v1"' }))
      strictEqual(err.code, 'request_status')
      strictEqual(err.status, 304)
      strictEqual(Fs.readFileSync(file, 'utf8'), 'PRECIOUS-LOCAL-COPY')
      deepStrictEqual(partials(dir), [])
    })

    add('H8 H9: a missing directory and a long name are refused before any request, naming no path', async () => {
      const dir = tmpdir()
      for (const [file, secret] of [[Path.join(dir, 'no-such-sub', 'x.wav'), 'no-such-sub'],
        [Path.join(dir, 'n'.repeat(300) + '.wav'), 'nnnnnnnnnn']]) {
        const s = scripted(() => answer(200, typed(), FILE))
        const explain: any = {}
        const err = await refused(handle(via(s.fetch), read).h.save(file, undefined, { explain }))
        strictEqual(err.code, 'binary_path_refused', err.message)
        strictEqual(s.calls.length, 0)
        const text = err.message + JSON.stringify(err) + String(err.stack) + JSON.stringify(explain)
        ok(!text.includes(dir) && !text.includes(secret), text)
      }
    })

    add('H9: a special file is never a destination, nor a source', async () => {
      const dir = tmpdir()
      const fifo = Path.join(dir, 'pipe')
      const made = require('node:child_process').spawnSync('mkfifo', [fifo]).status
      if (0 === made) {
        const s = scripted(() => answer(200, typed(), FILE))
        strictEqual((await refused(handle(via(s.fetch), read).h.save(fifo, { overwrite: true }))).code,
          'binary_path_refused')
        strictEqual(s.calls.length, 0)
      }
      if (Fs.existsSync('/dev/zero')) {
        let err: any
        try { client('http://api.test').binary.path('/dev/zero') } catch (e) { err = e }
        strictEqual(err?.code, 'binary_source_refused')
      }
    })

    add('H10: a server name of 250 bytes saves whole; of 300, cut at a character', async () => {
      const long = 'a'.repeat(246) + '.wav'
      const wide = 'é'.repeat(150) + '.wav'
      for (const name of [long, wide]) {
        const dir = tmpdir()
        const s = scripted(() => answer(200, typed({ 'content-disposition':
          'attachment; filename*=UTF-8\'\'' + encodeURIComponent(name) }), FILE))
        await handle(via(s.fetch), read).h.saveInto(dir)
        const [saved] = Fs.readdirSync(dir)
        ok(Buffer.byteLength(saved) <= 255, saved)
        ok(name.startsWith(saved.replace(/\.wav$/, '')) || saved === name, saved)
        strictEqual(Buffer.from(saved).toString(), saved)
        deepStrictEqual(partials(dir), [])
      }
    })

    add('H11: dotfiles, controls and bidi controls never reach a saved name', async () => {
      const table: [string, string | undefined][] = [
        ['attachment; filename=".bashrc"', 'bashrc'],
        ['attachment; filename*=UTF-8\'\'' + encodeURIComponent('invoice‮txt.exe'), 'invoicetxt.exe'],
        ['attachment; filename*=UTF-8\'\'' + encodeURIComponent('a\u0085b c.wav'), 'abc.wav'],
        ['attachment; filename="plain.wav"; filename*=UTF-8\'\'bad%ZZ.wav', 'plain.wav'],
        ['attachment; filename*=UTF-8\'\'%E3%80%80', undefined],
      ]
      for (const [header, want] of table) {
        const dir = tmpdir()
        const s = scripted(() => answer(200, typed({ 'content-disposition': header }), FILE))
        const done = handle(via(s.fetch), read).h.saveInto(dir)
        if (null == want) {
          strictEqual((await refused(done)).code, 'binary_path_refused', header)
        }
        else {
          await done
          deepStrictEqual(Fs.readdirSync(dir), [want], header)
        }
      }
    })

    add('H12: a progress callback that throws leaves no partial', async () => {
      const dir = tmpdir()
      const s = scripted(() => answer(200, typed(), FILE))
      await refused(handle(via(s.fetch), read).h.save(Path.join(dir, 'p.wav'), undefined,
        { progress: () => { throw new Error('caller') } }))
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    add('H14: a cancel from another task interrupts a stalled save, and leaves nothing', async () => {
      const dir = tmpdir()
      const control = new AbortController()
      const { h } = handle(client(stallBase), read)
      const began = Date.now()
      const saving = h.save(Path.join(dir, 's.wav'), undefined, { signal: control.signal,
        progress: () => { setTimeout(() => control.abort(), 50) } })
      const err = await refused(saving)
      strictEqual(err.code, 'request_aborted')
      ok(Date.now() - began < 10000, 'the stalled read was not interrupted')
      deepStrictEqual(Fs.readdirSync(dir), [])
    })
  }

  if (null != write) {
    add('H8: a path source removed after it was made fails naming no path', async () => {
      if (!has('fs')) return
      const dir = tmpdir()
      const src = Path.join(dir, 'secret-source-name.wav')
      Fs.writeFileSync(src, FILE)
      const sdk = via(scripted(async (_u, def) => {
        await new Response(def.body).arrayBuffer()
        return answer(200, { 'content-type': 'application/json' }, '{}')
      }).fetch)
      const source = sdk.binary.path(src)
      Fs.unlinkSync(src)
      const err = await refused(handle(sdk, write).h.put(source))
      strictEqual(err.code, 'binary_source_refused', err.message)
      const text = err.message + JSON.stringify(err) + String(err.stack)
      ok(!text.includes(dir) && !text.includes('secret-source-name'), text)
    })

    if (has('stream')) {
      add('a stream source declaring more bytes than it yields, or fewer, is refused', async () => {
        for (const size of [10, 3]) {
          const sdk = via(scripted(async (_u, def) => {
            await new Response(def.body).arrayBuffer()
            return answer(200, { 'content-type': 'application/json' }, '{}')
          }).fetch)
          const source = sdk.binary.stream((async function* () { yield new Uint8Array(5) })(), { size })
          strictEqual((await refused(handle(sdk, write).h.put(source))).code, 'binary_source_refused',
            'size ' + size)
        }
      })

      add('H15: an upload answered early releases its stream source', async () => {
        let cancelled = false
        const sdk = via(scripted(() => answer(413, { 'content-type': 'application/json' }, '{}')).fetch)
        const source = sdk.binary.stream(new ReadableStream({
          pull(c) { c.enqueue(new Uint8Array(1024)) },
          cancel() { cancelled = true },
        }))
        strictEqual((await refused(handle(sdk, write).h.put(source))).status, 413)
        await settle(() => cancelled)
        ok(cancelled, 'the caller\'s stream was not cancelled')
      })

      add('H19: a slow transport holds the upload back', async () => {
        let produced = 0
        let seen = -1
        const sdk = via(scripted(async (_u, def) => {
          const reader = def.body.getReader()
          await reader.read()
          await reader.read()
          await new Promise((r) => setImmediate(r))
          seen = produced
          await reader.cancel()
          return answer(413, { 'content-type': 'application/json' }, '{}')
        }).fetch)
        const source = sdk.binary.stream((async function* () {
          for (; ;) { produced++; yield new Uint8Array(1024) }
        })())
        await refused(handle(sdk, write).h.put(source))
        ok(0 <= seen && seen <= 2 + 3, 'produced ' + seen + ' chunks for 2 read')
      })
    }
  }

  if (null != multi) {
    add('H21: a multipart create answered 302 is refused; a 303 is followed', async () => {
      const field = multi.point.body.fields.find((f: any) => true === f.binary)
      const select = null == multi.point.select?.$action ? {} : { $action: multi.point.select.$action }
      for (const status of [302, 301]) {
        const sdk = via(scripted((_u, def) => 'POST' === def.method ?
          answer(status, { location: '/elsewhere' }, '') :
          answer(200, { 'content-type': 'application/json' }, '{"id":"p1"}')).fetch)
        const err = await refused(sdk[multi.accessor]()[multi.op]({ ...params(multi.point), ...select,
          [field.name]: sdk.binary.bytes(FILE) }))
        strictEqual(err.code, 'binary_redirect_refused', String(status))
      }
      const see = scripted((_u, def) => 'POST' === def.method ?
        answer(303, { location: '/done' }, '') :
        answer(200, { 'content-type': 'application/json' }, '{"id":"p1"}'))
      const sdk = via(see.fetch)
      await sdk[multi.accessor]()[multi.op]({ ...params(multi.point), ...select,
        [field.name]: sdk.binary.bytes(FILE) })
      deepStrictEqual(see.calls.map((c) => c.def.method), ['POST', 'GET'])
    })
  }

  before(async () => {
    stall = createServer((req, res) => {
      res.writeHead(200, { 'content-type': media, 'content-length': String(SIZE) })
      res.write(Buffer.alloc(1000))
    })
    await new Promise<void>((resolve) => stall.listen(0, '127.0.0.1', resolve))
    stallBase = 'http://127.0.0.1:' + (stall.address() as AddressInfo).port
  })

  after(async () => {
    console.log('binary: hardening ran ' + ran + ' case(s), ' + failed + ' failed')
    stall.closeAllConnections?.()
    await new Promise((resolve) => stall.close(resolve))
  })

  test('this SDK has a slot to harden', () => {
    ok(0 < cases.length, 'no binary slot was found')
  })

  for (const kase of cases) {
    test(kase.name, async () => {
      ran++
      try {
        await kase.run()
      }
      catch (err) {
        failed++
        throw err
      }
    })
  }
})
