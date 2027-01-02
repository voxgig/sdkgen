import { test, describe, before, after, mock } from 'node:test'
import { ok, deepStrictEqual, strictEqual, throws } from 'node:assert'

import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { createHash } from 'node:crypto'
import { gzipSync } from 'node:zlib'
import Fs from 'node:fs'
import Path from 'node:path'

import { BaseFeature, ProjectNameSDK } from '../../..'
import { atPath, finishes } from '../../utility/index'
import {
  accessors, client, CONFIG, featured, handle, has, held, lacking, needs, partials, PROBE,
  recording, refused, SET_HEADERS, sha, takesAny, tmpdir, TRANSFER_HEADERS, unretried,
} from './BinarySupport'
import type { Slot } from './BinarySupport'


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

type BinaryCase = { name: string, run: (net: Net) => Promise<void> }


const ETAG = '"v1"'
const SIZE = 70000


// The slots, as the generator makes them: a raw binary load is a read slot,
// by its action or ''; a raw binary write by update, patch or create is one
// by its action, and an unnamed one only beside an unnamed read. Any other
// raw binary write is an operation's own body, or an upload session's append.
function slots(): { read: Slot[], write: Slot[], multipart: Slot[] } {
  const acc = accessors(PROBE)
  const out = { read: [] as Slot[], write: [] as Slot[], multipart: [] as Slot[] }
  for (const ename of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[ename]
    if (null == accessor) continue
    if ('function' === typeof PROBE[accessor]().send) continue
    const ops = CONFIG.entity[ename].op || {}
    const named = (point: any) => null == point.select?.$action ? '' : point.select.$action
    const reads = new Set<string>()
    for (const point of ops.load?.points || []) {
      if ('raw' === point.response?.kind && true === point.response.binary) {
        reads.add(named(point))
        out.read.push({ entity: ename, accessor, slot: named(point), op: 'load', point })
      }
    }
    for (const opname of ['update', 'patch', 'create']) {
      for (const point of ops[opname]?.points || []) {
        const slot = named(point)
        if ('raw' === point.body?.kind && true === point.body.binary && ('' !== slot || reads.has('')) &&
          !out.write.some((w) => w.entity === ename && w.slot === slot)) {
          out.write.push({ entity: ename, accessor, slot, op: opname, point })
        }
      }
    }
    for (const opname of Object.keys(ops).sort()) {
      if (!['create', 'update', 'patch'].includes(opname)) continue
      for (const point of ops[opname].points || []) {
        if ('multipart' === point.body?.kind && (point.body.fields || []).some((f: any) => true === f.binary)) {
          out.multipart.push({ entity: ename, accessor, slot: named(point), op: opname, point })
        }
      }
    }
  }
  return { read: out.read.filter(reached), write: out.write.filter(reached),
    multipart: out.multipart.filter(reached) }
}


// What the suite leaves out, by name: an endpoint that a call reaches only by giving
// a transfer header, for which the suite has no value. A call reaches its operation's
// only endpoint, and the only one without an action, whatever it lacks.
const LEFT = new Set<string>()

function reached(slot: Slot): boolean {
  const rivals = CONFIG.entity[slot.entity].op[slot.op].points
    .filter((one: any) => '' !== slot.slot || null == one.select?.$action)
  const header = 1 === rivals.length ? undefined : (slot.point.args?.header || [])
    .find((arg: any) => (slot.point.select?.exist || []).includes(arg.name) &&
      TRANSFER_HEADERS.includes(String(arg.orig || arg.name).toLowerCase()))
  if (null != header) {
    LEFT.add('binary: ' + slot.entity + '.' + slot.op + ('' === slot.slot ? '' : ':' + slot.slot) +
      ' left out, its endpoint requires ' + (header.orig || header.name))
  }
  return null == header
}


type SlotArg = { kind: string, name: string, wire: string, needed: boolean, value: any }

type Argued = { slot: Slot, args: SlotArg[] }


// A value of its own for the nth argument, where its type is a plain one.
function plainValue(arg: any, n: number): any {
  const values: Record<string, any> =
    { STRING: 'a' + n, ANY: 'a' + n, INTEGER: 10 + n, NUMBER: 10 + n, BOOLEAN: true }
  return values[String(arg.type).replace(/[^A-Z]/g, '')]
}


// The arguments an endpoint takes outside its path that hold one plain value,
// each by a name no other one has.
function slotArgs(point: any): SlotArg[] {
  const out: SlotArg[] = []
  const names = argNames(point)
  for (const kind of ['query', 'header', 'cookie']) {
    for (const arg of point.args?.[kind] || []) {
      const wire = String(arg.orig || arg.name)
      const value = plainValue(arg, out.length)
      const alone = names.indexOf(String(arg.name)) === names.lastIndexOf(String(arg.name))
      if (alone && undefined !== value &&
        !('header' === kind && SET_HEADERS.includes(wire.toLowerCase()))) {
        out.push({ kind, name: arg.name, wire, value,
          needed: (point.select?.exist || []).includes(arg.name) })
      }
    }
  }
  return out
}


function changed(arg: SlotArg): SlotArg {
  const { value } = arg
  return { ...arg, value: true === value ? value : 'number' === typeof value ? value + 100 : value + 'x' }
}


function argNames(point: any): string[] {
  return ['params', 'query', 'header', 'cookie']
    .flatMap((kind) => (point.args?.[kind] || []).map((arg: any) => String(arg.name)))
}


// What a request carries under any name of these arguments, and what it is to.
function carried(url: string, headers: any, args: SlotArg[]): string[] {
  const out: string[] = []
  const note = (kind: string, name: string, value: string) => {
    const key = (one: string) => 'header' === kind ? one.toLowerCase() : one
    if (!('header' === kind && SET_HEADERS.includes(key(name))) &&
      args.some((arg) => [arg.name, arg.wire].map(key).includes(key(name)))) {
      out.push(kind + ' ' + key(name) + '=' + value)
    }
  }
  for (const [name, value] of new URL(url).searchParams) note('query', name, value)
  for (const [name, value] of Object.entries(headers || {})) {
    note('header', name, String(value))
    for (const pair of 'cookie' === name.toLowerCase() ? String(value).split(/; */) : []) {
      note('cookie', pair.split('=')[0], pair.slice(pair.indexOf('=') + 1))
    }
  }
  return out.sort()
}

function expected(args: SlotArg[]): string[] {
  return args.map(({ kind, wire, value }) =>
    kind + ' ' + ('header' === kind ? wire.toLowerCase() : wire) + '=' + value).sort()
}


// A FIFO the platform itself sees as one: an emulated `mkfifo` (Git's, on
// Windows) leaves a plain file.
function mkfifo(path: string): boolean {
  const made = require('node:child_process').spawnSync('mkfifo', [path]).status
  let fifo = false
  try { fifo = 0 === made && Fs.lstatSync(path).isFIFO() } catch (_e) { }
  if (!fifo) {
    try { Fs.unlinkSync(path) } catch (_e) { }
  }
  return fifo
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

  add('past limit.buffer is refused in memory', async (_net, base) => {
    const { h } = handle(client(base, {}, { limit: { buffer: 100 } }), slot)
    strictEqual((await refused(h.bytes())).code, 'binary_too_large')
  })

  add('past limit.buffer with no declared length is refused as it arrives', async (net, base) => {
    net.fault('chunked')
    const { h } = handle(client(base, {}, { limit: { buffer: 100 } }), slot)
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

  add('digest.required refuses a file with no digest', async (net, base) => {
    net.fault('nodigest')
    const { h } = handle(client(base, { digest: { required: true } }), slot)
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

    add('pipe() lets go of a WritableStream however it ends', async (net, base) => {
      const fresh = () => new WritableStream({ write: () => undefined })
      const denied = fresh()
      strictEqual((await refused(handle(client(base, { read: false }), slot).h.pipe(denied))).code,
        'binary_denied')
      strictEqual(denied.locked, false)
      denied.getWriter().releaseLock()
      const badrange = fresh()
      strictEqual((await refused(handle(client(base), slot).h.pipe(badrange,
        { range: { start: -1, length: 4 } }))).code, 'binary_range_invalid')
      strictEqual(badrange.locked, false)
      net.fault('wrongtype')
      const refusedAnswer = fresh()
      strictEqual((await refused(handle(client(base), slot).h.pipe(refusedAnswer))).code,
        'binary_type_unexpected')
      strictEqual(refusedAnswer.locked, false)
      if (has('digest')) {
        net.fault('corrupt')
        const broken = fresh()
        strictEqual((await refused(handle(client(base), slot).h.pipe(broken))).code,
          'binary_digest_mismatch')
        strictEqual(broken.locked, false)
      }
      net.fault(undefined)
      const done = fresh()
      await handle(client(base), slot).h.pipe(done)
      strictEqual(done.locked, false)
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

    add('an undeclared length past size.max fails, and leaves no partial file', async (net, base) => {
      net.fault('chunked')
      const dir = tmpdir()
      const { h } = handle(client(base, { size: { max: 100 } }), slot)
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

  if (!Object.values<any>(CONFIG.entity[slot.entity].op).some((op) => (op.points || []).some((point: any) =>
    (point.links || []).some((link: any) => slot.slot === link.slot && null != link.session)))) {
    add('put() takes no token, as no upload session writes the slot', async (net, base) => {
      const { h } = handle(client(base), slot)
      const err = await refused(h.put(content, { resume: { binary$: 'session' } }))
      deepStrictEqual([err.code, net.arrivals.length], ['binary_resume_invalid', 0])
    })
  }

  add('write: false refuses before any request, by handle and by operation', async (net, base) => {
    const sdk = client(base, { write: false })
    const { ent, h } = handle(sdk, slot)
    strictEqual((await refused(h.put(sdk.binary.bytes(content)))).code, 'binary_denied')
    strictEqual((await refused(ent[slot.op]({ ...needs(slot.point).data,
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

    add('a file that holds no bytes arrives with a length of zero', async (net, base) => {
      const file = Path.join(tmpdir(), 'empty.bin')
      Fs.writeFileSync(file, '')
      const sdk = client(base)
      await handle(sdk, slot).h.put(sdk.binary.path(file))
      const { body, headers } = net.arrivals[0]
      deepStrictEqual([body.length, headers['content-length']], [0, '0'])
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

    add('a stream that holds no bytes arrives with a length of zero', async (net, base) => {
      const sdk = client(base)
      await handle(sdk, slot).h.put(sdk.binary.stream((async function* () { })(), { size: 0 }))
      const { body, headers } = net.arrivals[0]
      deepStrictEqual([body.length, headers['content-length']], [0, '0'])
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

    add('a stream source past limit.buffer still moves, unbuffered', async (net, base) => {
      const sdk = client(base, {}, { limit: { buffer: 1024 } })
      const { h } = handle(sdk, slot)
      await h.put(sdk.binary.stream((async function* () {
        for (let i = 0; i < 64; i++) yield new Uint8Array(512).fill(i)
      })()))
      strictEqual(net.arrivals[0].body.length, 64 * 512)
      strictEqual(net.arrivals[0].body[64 * 512 - 1], 63)
    })

    add('a source that fails mid-send under its transfer limits reports its own error', async (net, base) => {
      const sdk = client(base, { idle: 5000, connect: 5000 })
      const { h } = handle(sdk, slot)
      const src = sdk.binary.stream((async function* () {
        yield new Uint8Array(65536)
        throw new Error('the source broke mid-send')
      })())
      const err = await refused(h.put(src))
      strictEqual(err.code, 'binary_source_refused')
      ok(!/the source broke mid-send/.test(err.message + JSON.stringify(err)), err.message)
      strictEqual(net.arrivals.length, 0, 'the broken request came whole')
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
  const field = slot.point.body.fields.find((f: any) => true === f.binary)
  const content = Buffer.from('part\u0000\u00ff' + label, 'latin1')

  return [{
    name: label + ': a multipart body carries its file part',
    run: async (net) => {
      const sdk = client((net as any).base)
      let src: any
      if (has('fs')) {
        const file = Path.join(tmpdir(), 'part.bin')
        Fs.writeFileSync(file, content)
        src = sdk.binary.path(file, { type: 'application/octet-stream' })
      }
      else if (has('stream')) {
        src = sdk.binary.stream((async function* () { yield content })(), { name: 'part.bin' })
      }
      else {
        src = sdk.binary.bytes(content, { name: 'part.bin' })
      }
      await sdk[slot.accessor]()[slot.op]({ ...needs(slot.point).data, [field.name]: src })
      const body = net.arrivals[0].body.toString('latin1')
      ok(body.includes('filename="part.bin"'), body)
      ok(body.includes(content.toString('latin1')), body)
    },
  }]
}


// An SDK that declares no binary slot and no upload session has nothing to
// drive: every block skips, by name, and one line says why.
const NO_SLOT = (() => {
  const found = slots()
  return 0 === found.read.length + found.write.length + found.multipart.length &&
    0 === sessions().length
})()
const SKIP: string | false = NO_SLOT ? 'this SDK declares no binary slot' : false
for (const line of LEFT) console.log(line)
if (NO_SLOT) {
  console.log('binary: skipped, this SDK declares no binary slot')
  for (const block of ['', 'store ', 'arguments ', 'resume ', 'session ', 'hardening ',
    'transport ']) {
    console.log('binary: ' + block + 'ran 0 case(s), 0 failed')
  }
}
const SLOTS = slots()
const READ = 0 < SLOTS.read.length ? false : 'this SDK declares no binary slot to read'
const ANY = 0 < SLOTS.read.length + SLOTS.write.length + SLOTS.multipart.length ? false :
  'this SDK declares no binary slot, only upload sessions'
// The slots whose endpoint takes an argument outside its path, where no other
// endpoint of the operation serves the slot.
const ARGUED: Argued[] = [...SLOTS.read, ...SLOTS.write]
  .map((slot) => ({ slot, args: slotArgs(slot.point) }))
  .filter(({ slot, args }) => 0 < args.length && 1 === CONFIG.entity[slot.entity].op[slot.op].points
    .filter((point: any) => slot.slot === (point.select?.$action ?? '')).length)


describe('binary', { skip: SKIP || lacking('', ANY) }, () => {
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
describe('binary: store', { skip: SKIP || lacking('store', READ) }, () => {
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
  function offline(slot: Slot, extra: Record<string, any> = {}, whole?: any, net?: any): any {
    const media = String(slot.point.response?.media || slot.point.body?.media ||
      'application/octet-stream')
    return (ProjectNameSDK as any).test({
      entity: { [slot.entity]: { p1: needs(slot.point).match } },
      binary: { [slot.entity]: { p1: { [slot.slot || '$body']: whole ?? {
        data: new Uint8Array(seeded(slot)), type: media, ...extra } } } },
      ...(null == net ? {} : { net }),
    }, atPath({ feature: { binary: { active: true, ...(null == net ? {} : { attempts: 1 }) } } }))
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

    add(slot, 'a slot seeded with a Buffer reads back its bytes', async () => {
      for (const client of [offline(slot, { data: seeded(slot) }), offline(slot, {}, seeded(slot))]) {
        deepStrictEqual(Buffer.from(await handle(client, slot).h.bytes()), seeded(slot))
      }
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
    const stored = (sdk: any) => {
      const { ent, h } = handle(sdk, slot)
      ent.match({ ...held(read), ...held(slot) })
      return h
    }

    add(slot, 'put() stores what bytes() then reads, under its conditions', async () => {
      const sdk = offline(read)
      const h = stored(sdk)
      await h.bytes()
      const before = h.info().etag
      strictEqual((await refused(h.put(sdk.binary.bytes(content), { ifMatch: '"other"' }))).status, 412)
      strictEqual((await refused(h.put(sdk.binary.bytes(content), { ifNoneMatch: '*' }))).status, 412)
      await h.put(sdk.binary.bytes(content), { ifMatch: before })
      ok(before !== h.info().etag, 'the stored version did not change')
      deepStrictEqual(Buffer.from(await h.bytes()), content)
    })

    add(slot, 'a fault inside a body strikes the next read, not the answer to a put()', async () => {
      const sdk = offline(read, {}, undefined, { body: { cut: { after: 3 } } })
      const h = stored(sdk)
      await h.put(sdk.binary.bytes(content))
      strictEqual((await refused(h.bytes())).code, 'binary_truncated')
      deepStrictEqual(Buffer.from(await h.bytes()), content)
    })

    if (has('digest')) {
      add(slot, 'put() with a digest is checked by the store', async () => {
        const sdk = offline(read)
        const h = stored(sdk)
        await h.put(sdk.binary.bytes(content), { digest: 'sha-256' })
        deepStrictEqual(Buffer.from(await h.bytes()), content)
      })
    }

    if (has('stream')) {
      add(slot, 'put() of a stream source stores it whole', async () => {
        const sdk = offline(read)
        const h = stored(sdk)
        await h.put(sdk.binary.stream((async function* () {
          yield content.subarray(0, 3)
          yield content.subarray(3)
        })()))
        deepStrictEqual(Buffer.from(await h.bytes()), content)
      })

      add(slot, 'put() of a source that reads from the same client stores it whole', async () => {
        const sdk = offline(read)
        const h = stored(sdk)
        const other = stored(sdk)
        await h.put(sdk.binary.stream((async function* () {
          yield await other.bytes()
          yield content
        })()))
        deepStrictEqual(Buffer.from(await h.bytes()), Buffer.concat([seeded(read), content]))
      })
    }
  }

  for (const slot of has('stream') ? found.multipart : []) {
    const field = slot.point.body.fields.find((f: any) => true === f.binary)

    add(slot, 'a file part whose source writes with the same client is stored whole', async () => {
      const sdk = (ProjectNameSDK as any).test({
        entity: { [slot.entity]: { p1: needs(slot.point).match } },
      }, atPath({ feature: { binary: { active: true } } }))
      const write = (chunks: AsyncIterable<any>) => sdk[slot.accessor]()[slot.op](
        { ...needs(slot.point).data, [field.name]: sdk.binary.stream(chunks, { name: 'part.bin' }) })

      const ent = await write((async function* () {
        yield Buffer.from('whole ')
        await write((async function* () { yield Buffer.from('other') })())
        yield Buffer.from('part')
      })())
      const store = sdk._features.find((f: any) => 'test' === f.name).slots()
      strictEqual(store[slot.entity][ent.data().id][field.name].size, 10)
    })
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


// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them.
describe('binary: arguments', { skip: SKIP || lacking('arguments', 0 < ARGUED.length ? false :
  'this SDK declares no binary slot that takes an argument outside its path') }, () => {
  const FILE = Buffer.from('FILE-' + 'z'.repeat(995))
  let ran = 0
  let failed = 0

  // The slot's handle on an entity that holds `match` alone, and what each
  // request carried. A read is cut short at each of `cuts` in turn, or
  // answered by a record.
  const opened = ({ slot, args }: Argued, match: Record<string, any>,
    { opts = {}, params = {}, feature = {}, cuts = [] as number[], record = false } = {}) => {
    const sent: string[][] = []
    const fetch = async (url: string, def: any) => {
      sent.push(carried(url, def.headers, args))
      if (record || 'load' !== slot.op) {
        return new Response('{"id":"p1"}', { headers: { 'content-type': 'application/json' } })
      }
      const range = /^bytes=(\d+)-(\d+)$/.exec(new Headers(def.headers).get('range') ?? '')
      const start = null == range ? 0 : Number(range[1])
      const part = FILE.subarray(start, null == range ? FILE.length : Number(range[2]) + 1)
      return new Response(part.subarray(0, cuts.shift()), {
        status: null == range ? 200 : 206,
        headers: {
          'content-type': String(slot.point.response.media || 'application/octet-stream'),
          'content-length': String(part.length), etag: '"v1"',
          ...(null == range ? {} : { 'content-range':
            'bytes ' + start + '-' + (start + part.length - 1) + '/' + FILE.length }),
        },
      })
    }
    const sdk = client('http://api.test', opts, { params, system: { fetch } }, feature)
    const ent = sdk[slot.accessor]()
    ent.match(match)
    const h = '' === slot.slot ? ent.binary() : ent.binary(slot.slot)
    const send = (ctrl?: any) => 'load' === slot.op ? h.bytes(undefined, ctrl) :
      h.put(sdk.binary.bytes(FILE), undefined, ctrl)
    return { sent, ent, h, send }
  }

  const cases: { name: string, run: () => Promise<void> }[] = []

  for (const argued of ARGUED) {
    const { slot, args } = argued
    const points = CONFIG.entity[slot.entity].op[slot.op].points
    const needed = args.filter((arg) => arg.needed)
    const others = args.map(changed)
    const add = (name: string, run: () => Promise<void>) => cases.push({
      name: slot.entity + '.' + slot.op + ':' + (slot.slot || '(unnamed)') + ': ' + name, run })
    const named = (given: { name: string, value: any }[]) =>
      Object.fromEntries(given.map((arg) => [arg.name, arg.value]))
    const matching = (given: { name: string, value: any }[]): Record<string, any> =>
      ({ ...held(slot), ...named(given) })

    add('each argument the match holds is sent once, by its own name', async () => {
      const { sent, h, send } = opened(argued, matching(args))
      await send()
      if ('load' === slot.op) {
        await h.bytes({ range: { start: 0, length: 5 } })
        if (has('stream')) {
          for await (const _c of await h.stream()) { }
        }
      }
      strictEqual(sent.length, 'load' !== slot.op ? 1 : has('stream') ? 3 : 2)
      deepStrictEqual(sent, sent.map(() => expected(args)))
    })

    add('an argument the match leaves out is not sent', async () => {
      const { sent, send } = opened(argued, matching(needed))
      await send()
      deepStrictEqual(sent, [expected(needed)])
    })

    const renamed = args.filter((arg) => !argNames(slot.point).includes(arg.wire))
    if (0 < renamed.length) {
      add('the match may hold an argument by the name it is sent under', async () => {
        const match = matching(args)
        for (const arg of renamed) {
          delete match[arg.name]
          match[arg.wire] = arg.value
        }
        const { sent, send } = opened(argued, match)
        await send()
        deepStrictEqual(sent, [expected(args)])
      })
    }

    add('a call leaves the match as it was, and the next one sends what it then holds', async () => {
      const { sent, ent, send } = opened(argued, matching(args))
      await send()
      await send()
      deepStrictEqual(ent.match(), matching(args))
      ent.match(matching(others))
      await send()
      deepStrictEqual(sent, [expected(args), expected(args), expected(others)])
    })

    const header = args.find((arg) => 'header' === arg.kind)
    if (null != header) {
      add('a header the call passes itself is sent instead', async () => {
        const { sent, send } = opened(argued, matching(args))
        await send({ headers: { [header.wire]: 'own' } })
        deepStrictEqual(sent, [expected(args.map((arg) =>
          header === arg ? { ...arg, value: 'own' } : arg))])
      })
    }

    // The client's params are strings and numbers.
    const query = args.filter((arg) => 'query' === arg.kind && true !== arg.value)
    if (0 < query.length) {
      add('the match comes before the client\'s params, which give what it lacks', async () => {
        const params = Object.fromEntries(query.map((arg) => [arg.name, changed(arg).value]))
        const { sent, ent, send } = opened(argued, matching(args), { params })
        await send()
        const less = matching(args)
        for (const arg of query) delete less[arg.name]
        ent.match(less)
        await send()
        deepStrictEqual(sent, [expected(args), expected(args.map((arg) =>
          query.includes(arg) ? changed(arg) : arg))])
      })
    }

    // An operation's only endpoint is taken whatever the match lacks.
    const lacked = needed[needed.length - 1]
    if (null != lacked && '' !== slot.slot && 1 < points.length) {
      add('a required argument the match lacks stops the call before a request', async () => {
        const match = matching(args)
        delete match[lacked.name]
        const { sent, send } = opened(argued, match)
        strictEqual((await refused(send())).code, 'point_no_match')
        deepStrictEqual(sent, [])
      })
    }

    const plain = (CONFIG.entity[slot.entity].op.load?.points || [])
      .find((point: any) => null == point.select?.$action && true !== point.response?.binary)
    const shared = args.filter((arg) => !(plain?.select?.exist || []).includes(arg.name) &&
      (plain?.args?.[arg.kind] || []).some((one: any) => arg.name === one.name))
    if (0 < shared.length) {
      add('the entity\'s own load takes them from its call alone', async () => {
        const { sent, ent } = opened({ slot, args: shared }, matching(args), { record: true })
        const { match } = needs(plain)
        await ent.load(match)
        await ent.load({ ...match, ...named(shared) })
        deepStrictEqual(sent, [[], expected(shared)])
      })
    }

    // What every call gives, each a value of its type where that is a plain one.
    const given = ['params', 'query', 'header', 'cookie'].flatMap((kind) => slot.point.args?.[kind] || [])
      .filter((arg: any) => arg.name in held(slot))
      .map((arg: any) => ({ name: arg.name, value: plainValue(arg, 0) }))
    if (featured('validate') && given.every((arg: any) => undefined !== arg.value)) {
      add('validate passes what the match holds, strict or not', async () => {
        for (const strict of [false, true]) {
          const { sent, send } = opened(argued, matching([...given, ...args]),
            { feature: { validate: { active: true, strict } } })
          await send()
          deepStrictEqual(sent, [expected(args)])
        }
      })
    }

    if ('load' === slot.op && has('fs') && has('resume')) {
      add('a save that is resumed sends them on each request, from a kept token too', async () => {
        const file = Path.join(tmpdir(), 'args.bin')
        const whole = opened(argued, matching(args), { cuts: [400] })
        await whole.h.save(file)
        deepStrictEqual(Fs.readFileSync(file), FILE)
        deepStrictEqual(whole.sent, [expected(args), expected(args)])

        Fs.unlinkSync(file)
        const first = opened(argued, matching(args), { opts: { attempts: 1 }, cuts: [400] })
        const { resume } = await refused(first.h.save(file, { keepPartial: true }))
        const next = opened(argued, matching(args))
        await next.h.save(file, { resume })
        deepStrictEqual(Fs.readFileSync(file), FILE)
        deepStrictEqual(next.sent, [expected(args)])
      })
    }
  }

  after(() => {
    console.log('binary: arguments ran ' + ran + ' case(s), ' + failed + ' failed')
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


// A save() that survives a broken body, against a listener that cuts its
// answers, changes its file, ignores ranges or offers only a weak validator;
// then the same against the test feature's store, offline.
describe('binary: resume', { skip: SKIP || lacking('resume', READ) }, () => {
  const found = slots()
  const read = found.read[0]
  let server: any
  let base = ''
  let ran = 0
  let failed = 0

  type Plan = { cuts: number[], version: number, weak: boolean, norange: boolean, lie: boolean,
    retagAfter?: number, unsized?: boolean, shortRange?: number, starShort?: number,
    nodigest?: boolean, unready?: number[] }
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
      if (plan.unready?.includes(gets.length)) {
        res.writeHead(202, { 'retry-after': '0' })
        return res.end()
      }
      if (null != plan.retagAfter && plan.retagAfter < gets.length) plan.version = 2
      const body = version(plan.version)
      const media = String(read?.point?.response?.media || 'application/octet-stream')
      const headers: Record<string, any> = {
        'content-type': media, etag: tag(plan.version), 'accept-ranges': 'bytes',
      }
      if (!plan.nodigest) headers['repr-digest'] = sha('sha-256', body)
      const range = /^bytes=(\d+)-(\d*)$/.exec(String(req.headers.range || ''))
      const ifRange = req.headers['if-range']
      const honour = null != range && !plan.norange && (null == ifRange || ifRange === tag(plan.version))
      let status = 200
      let part = body
      let star = false
      if (honour || (plan.lie && null != range)) {
        const start = Number(range![1])
        let end = '' === range![2] ? SIZE - 1 : Number(range![2])
        end -= plan.shortRange ?? 0
        part = body.subarray(start, end + 1)
        status = 206
        star = null != plan.starShort
        headers['content-range'] = 'bytes ' + start + '-' + end + '/' + (star ? '*' : SIZE)
        if (star) {
          part = part.subarray(0, part.byteLength - plan.starShort!)
          plan.starShort = undefined
        }
      }
      if (!star && !(plan.unsized && 200 === status)) {
        headers['content-length'] = part.byteLength
      }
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

    add('a file that is not ready is asked for again, by a resume as well', async () => {
      plan.cuts = [1000]
      plan.unready = [1, 3]
      const { h } = handle(client(base), read)
      const file = Path.join(tmpdir(), 'r.bin')
      const seen: any[] = []
      await h.save(file, undefined, { progress: (p: any) => seen.push(p) })
      deepStrictEqual(Fs.readFileSync(file), version(1))
      deepStrictEqual(gets.map((g) => g.range), [undefined, undefined, 'bytes=1000-69999',
        'bytes=1000-69999'])
      strictEqual(gets[3]['if-range'], '"r1"')
      strictEqual(seen[seen.length - 1].attempt, 2)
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

    add('a cut body of no declared length takes its length from the resume', async () => {
      plan.cuts = [1000]
      plan.unsized = true
      const { h } = handle(client(base), read)
      const file = Path.join(tmpdir(), 'r.bin')
      const seen: any[] = []
      await h.save(file, undefined, { progress: (p: any) => seen.push(p) })
      deepStrictEqual(Fs.readFileSync(file), version(1))
      strictEqual(gets[1].range, 'bytes=1000-')
      strictEqual(seen[seen.length - 1].total, SIZE)
    })

    add('a resume of no declared length that stops short of the file is refused', async () => {
      plan.cuts = [1000]
      plan.unsized = true
      plan.shortRange = 100
      plan.nodigest = true
      const { h } = handle(client(base), read)
      const dir = tmpdir()
      strictEqual((await refused(h.save(Path.join(dir, 'r.bin')))).code, 'binary_truncated')
      deepStrictEqual(Fs.readdirSync(dir), [])
    })

    add('a resume of unknown total is held to its own range, and asked again', async () => {
      plan.cuts = [1000]
      plan.unsized = true
      plan.starShort = 2000
      plan.nodigest = true
      const { h } = handle(client(base), read)
      const file = Path.join(tmpdir(), 'r.bin')
      await h.save(file)
      deepStrictEqual(Fs.readFileSync(file), version(1))
      deepStrictEqual(gets.slice(1).map((g) => g.range),
        ['bytes=1000-', 'bytes=' + (SIZE - 2000) + '-' + (SIZE - 1)])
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
      entity: { [read.entity]: { p1: needs(read.point).match } },
      binary: { [read.entity]: { p1: { [read.slot || '$body']: {
        data: new Uint8Array(seed), type: read.point.response.media } } } },
      net,
    }, atPath({ feature: { binary: { active: true, ...opts } } }))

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
// "Resumable Uploads for HTTP", revision 16) and misbehaves per case: drops
// the connection mid-append, moves the offset on, expires the session, or
// puts it on another origin.

type SessionFault = 'drop' | 'advance' | 'expire' | 'lapse' | 'elsewhere' | 'limit' | undefined

type SessionRef = { entity: string, accessor: string, path: string, dialect: string }

type Kept = { id: string, size: number, bytes: Buffer, dialect: string, location: string }


const SESSION_SIZE = 5000

const SIGNED = 'q8Zt4LmW2xYb'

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
    // An upload in parts has a suite of its own.
    if (null == create || ['', 'parts'].includes(dialect)) continue
    out.push({ entity: ename, accessor, path: '/' + create.parts.join('/'), dialect })
  }
  return out
}


describe('binary: session', {
  skip: SKIP || lacking('session', 0 < sessions().length ? false : 'this SDK declares no upload session'),
}, () => {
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
          const location = 'elsewhere' === fault ? other + url + '/' + id + '?signature=' + SIGNED :
            url + '/' + id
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
            ...('limit' === fault ? { 'upload-limit': 'max-append-size=1024' } : {}),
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
        if ('ietf' === k.dialect && ('11' !== req.headers['upload-draft-interop-version'] ||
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

  add('a 409 moves the append to the offset read after it', async (ref) => {
    const sdk = client(base, { session: { chunk: 1000 } })
    const ent = await opened(sdk, ref)
    fault = 'advance'
    await ent.send(sessionContent(4))
    deepStrictEqual(stored(ent), sessionContent(4))
    strictEqual(reads.length, 2)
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

  add('a token on the server its operations declare resumes there', async (ref) => {
    const points: any[] = Object.values(CONFIG.entity[ref.entity].op).flatMap((op: any) => op.points)
    const held = points.map((point) => point.servers)
    points.forEach((point) => { point.servers = [{ url: base }] })
    try {
      const own = () => client('', { session: { chunk: 2000, attempts: 1 } })[ref.accessor]()
      const ent = own()
      await ent.create({ size: SESSION_SIZE })
      fault = 'drop'
      ok(null != (await refused(ent.send(sessionContent(10)))))
      const token = JSON.parse(JSON.stringify(ent.token()))
      ok(token.url.startsWith(base), token.url)
      await own().resume(token).send(sessionContent(10))
      deepStrictEqual(kept[token.match.id].bytes, sessionContent(10))
      throws(() => own().resume({ ...token, url: other + '/x' }), { code: 'binary_resume_invalid' })
    }
    finally {
      points.forEach((point, n) => { point.servers = held[n] })
    }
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
    const url = kept[ent.data().id].location
    const forms = [url, url.slice('http://'.length), 'signature=' + SIGNED, SIGNED]
    const masked = (own: any) =>
      deepStrictEqual(own._utility.clean(own._rootctx, forms), forms.map(() => '[redacted]'))
    masked(sdk)
    strictEqual((await refused(ent.send(sessionContent(7)))).code, 'binary_redirect_refused')
    strictEqual(ent.token().url, url)
    const later = client(base, { hosts: ['localhost'] })
    later[ref.accessor]().resume(ent.token())
    masked(later)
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
    ok(patches.every((p) => p.length <= 1024), JSON.stringify(patches.map((p) => p.length)))
    deepStrictEqual(stored(ent), sessionContent(9))
  })

  add('send() names the dialect\'s plugin when the SDK lacks it', async (ref) => {
    if (has(plugin(ref))) return
    const ent = await opened(client(base), ref)
    const err = await refused(ent.send(sessionContent(10)))
    strictEqual(err.code, 'binary_feature_inactive')
    ok(err.message.includes(plugin(ref) + ' plugin'), err.message)
  })

  // What a session server, a token or the caller's own code may not do to a
  // send(): each case scripts the server on system.fetch, so none depends on
  // the listener above or on a clock.

  type Said = { status: number, headers?: Record<string, any>, body?: any }

  type Script = {
    read?: (s: any) => Said | undefined
    append?: (s: any, offset: number, body: Buffer, last: boolean) => Said | undefined
    location?: string
  }

  const bodyOf = async (body: any): Promise<Buffer> =>
    null == body ? Buffer.alloc(0) : 'string' === typeof body || body instanceof Uint8Array ?
      Buffer.from(body) : Buffer.from(await new Response(body).arrayBuffer())

  const headerOf = (headers: any, name: string): string => {
    if ('function' === typeof headers?.get) return String(headers.get(name) ?? '')
    const key = Object.keys(headers || {}).find((k) => name === k.toLowerCase())
    return null == key ? '' : String(headers[key])
  }

  const ietfDone = (ref: SessionRef, done: boolean): Record<string, string> =>
    'ietf' === ref.dialect ? { 'upload-complete': done ? '?1' : '?0' } : {}

  // A session server that keeps one upload and answers as its dialect does,
  // unless the case's script answers first.
  const scriptedSession = (ref: SessionRef, script: Script = {}) => {
    const s: any = { size: 0, bytes: Buffer.alloc(0), patches: 0, reads: 0, puts: [], complete: false, asked: '' }
    const say = (said: Said) => new Response(null == said.body ? null : JSON.stringify(said.body), {
      status: said.status,
      headers: {
        'content-type': 'application/json',
        ...('tus' === ref.dialect ? { 'tus-resumable': '1.0.0' } : {}),
        ...(said.headers || {}),
      },
    })
    s.fetch = async (url: string, def: any) => {
      const method = String(def.method || 'GET').toUpperCase()
      const body = await bodyOf(def.body)
      if ('POST' === method) {
        s.size = Number(JSON.parse(body.toString('utf8') || '{}').size)
        s.complete = 'tus' === ref.dialect && 0 === s.size
        s.asked = url
        return say({ status: 201, headers: { location: script.location ?? new URL(url).pathname + '/s1' },
          body: { id: 's1', size: s.size, offset: 0 } })
      }
      if ('GET' === method) {
        s.reads++
        return say(script.read?.(s) ?? { status: 200,
          headers: { 'upload-offset': String(s.bytes.length), ...ietfDone(ref, s.complete) },
          body: { id: 's1', size: s.size, offset: s.bytes.length } })
      }
      s.patches++
      s.puts.push(headerOf(def.headers, 'upload-complete'))
      const offset = Number(headerOf(def.headers, 'upload-offset'))
      const last = '?1' === headerOf(def.headers, 'upload-complete')
      const scripted = script.append?.(s, offset, body, last)
      if (null != scripted) return say(scripted)
      if (offset !== s.bytes.length) {
        return say({ status: 409, headers: { 'upload-offset': String(s.bytes.length) } })
      }
      s.bytes = Buffer.concat([s.bytes, body])
      s.complete = s.bytes.length === s.size && ('tus' === ref.dialect || last)
      return say({ status: 204,
        headers: { 'upload-offset': String(s.bytes.length), ...ietfDone(ref, s.complete) } })
    }
    return s
  }

  const scriptedOpen = async (ref: SessionRef, s: any, opts: Record<string, any> = {},
    size = SESSION_SIZE, sdkopts: Record<string, any> = {}) => {
    const sdk = client('http://api.test', opts, { ...sdkopts, system: { fetch: s.fetch } })
    const ent = sdk[ref.accessor]()
    await ent.create({ size })
    return { sdk, ent }
  }

  // A caller's stream that says whether it was let go.
  const callerStream = (total: number) => {
    const seen = { cancelled: false, given: 0 }
    const stream = new ReadableStream({
      pull(c) {
        if (total <= seen.given) return c.close()
        c.enqueue(new Uint8Array(500).fill(seen.given & 255))
        seen.given += 500
      },
      cancel() { seen.cancelled = true },
    }, { highWaterMark: 0 })
    return { seen, stream }
  }

  const drained = async (until: () => boolean) => {
    for (let i = 0; i < 200 && !until(); i++) await new Promise((r) => setImmediate(r))
  }

  const sha256Of = (bytes: Buffer) => createHash('sha256').update(bytes).digest('base64')

  const conflicted = async (what: Promise<any>, why: string) => {
    const err = await refused(what)
    strictEqual(err.code, 'binary_session_conflict', why + ': ' + err.message)
    strictEqual(err.status, 409, why)
    return err
  }

  add('H32: an append answered with an offset past what it sent is refused for good', async (ref) => {
    const s = scriptedSession(ref, {
      append: (s, _offset, body) => {
        s.bytes = Buffer.concat([s.bytes, body])
        return { status: 204, headers: { 'upload-offset': String(SESSION_SIZE) } }
      },
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
    await conflicted(ent.send(sessionContent(11)), 'offset past the bytes sent')
    strictEqual(s.patches, 1)
    strictEqual(s.bytes.length, 1000)
  })

  add('H32: an offset read past the size is refused before any append', async (ref) => {
    const s = scriptedSession(ref, {
      read: (s) => ({ status: 200, headers: { 'upload-offset': '999999' },
        body: { id: 's1', size: s.size, offset: 999999 } }),
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
    await conflicted(ent.send(sessionContent(12)), 'read past the size')
    strictEqual(s.patches, 0)
  })

  add('H32: an offset that does not fit a safe integer is refused, read or answered', async (ref) => {
    const huge = '99999999999999999999'
    const read = scriptedSession(ref, {
      read: (s) => ({ status: 200, headers: { 'upload-offset': huge }, body: { id: 's1', size: s.size } }),
    })
    const first = await scriptedOpen(ref, read)
    await conflicted(first.ent.send(sessionContent(13)), 'read')
    strictEqual(read.patches, 0)
    const answered = scriptedSession(ref, {
      append: () => ({ status: 204, headers: { 'upload-offset': huge } }),
    })
    const second = await scriptedOpen(ref, answered, { session: { chunk: 1000 } })
    ok(/safe integer/.test((await conflicted(second.ent.send(sessionContent(13)), 'answered')).message))
    strictEqual(answered.patches, 1)
  })

  add('H32: a 409 is judged by the offset read after it, never by its own header', async (ref) => {
    const s = scriptedSession(ref, {
      append: () => ({ status: 409, headers: { 'upload-offset': String(SESSION_SIZE) } }),
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000, attempts: 3 } })
    await refused(ent.send(sessionContent(14)))
    strictEqual(s.bytes.length, 0)
    strictEqual(s.patches, 3)
    strictEqual(s.reads, 3)
  })

  add('H32: an append answered without the offset it reached is refused', async (ref) => {
    const s = scriptedSession(ref, {
      append: (s, _offset, body) => {
        s.bytes = Buffer.concat([s.bytes, body])
        return { status: 204 }
      },
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
    ok(/without the offset/.test((await conflicted(ent.send(sessionContent(15)), 'no offset')).message))
    strictEqual(s.patches, 1)
  })

  add('H32: an offset short of what was sent is continued from', async (ref) => {
    const s = scriptedSession(ref, {
      append: (s, offset, body, last) => {
        if (offset !== s.bytes.length) return undefined
        const taken = body.length <= 100 ? body : body.subarray(0, body.length - 100)
        s.bytes = Buffer.concat([s.bytes, taken])
        s.complete = s.bytes.length === s.size && ('tus' === ref.dialect || last)
        return { status: 204,
          headers: { 'upload-offset': String(s.bytes.length), ...ietfDone(ref, s.complete) } }
      },
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
    await ent.send(sessionContent(16))
    deepStrictEqual(s.bytes, sessionContent(16))
  })

  add('H32: an append the server takes no bytes of is a failure', async (ref) => {
    const s = scriptedSession(ref, {
      append: (s) => 20 < s.patches ? { status: 410, body: {} } :
        { status: 204, headers: { 'upload-offset': String(s.bytes.length), ...ietfDone(ref, false) } },
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000, attempts: 3 } })
    await conflicted(ent.send(sessionContent(17)), 'no advance')
    strictEqual(s.patches, 3)
  })

  // One append is refused; what the session is asked after that depends on the refusal.
  const refusing = async (ref: SessionRef, opts: Record<string, any>, status: number, after?: string) => {
    const s = scriptedSession(ref, {
      append: (s) => 1 !== s.patches ? undefined :
        { status, headers: null == after ? {} : { 'retry-after': after }, body: {} },
    })
    const { ent } = await scriptedOpen(ref, s, { ...opts, session: { chunk: 1000 } }, SESSION_SIZE,
      { feature: unretried() })
    return { s, ent }
  }

  add('a refusal\'s time to wait passes, but for no longer than a stall may', async (ref) => {
    const waited = async (opts: Record<string, any>, status: number, after?: string) => {
      const { s, ent } = await refusing(ref, opts, status, after)
      const from = Date.now()
      await ent.send(sessionContent(19))
      deepStrictEqual([s.bytes.equals(sessionContent(19)), s.patches, s.reads], [true, 6, 2])
      return Date.now() - from
    }
    for (const status of [429, 503]) {
      const brief = await waited({ idle: 300 }, status, '60')
      ok(290 <= brief && brief < 20000, String(brief))
      const second = await waited({}, status, '1')
      ok(990 <= second && second < 20000, String(second))
    }
    ok(await waited({}, 500, '60') < 20000)
    ok(await waited({}, 503) < 20000)
  })

  add('a send given up on as it waits ends at once', async (ref) => {
    const { s, ent } = await refusing(ref, {}, 503, '20')
    const stop = new AbortController()
    const from = Date.now()
    const sending = ent.send(sessionContent(19), undefined, { signal: stop.signal })
    setTimeout(() => stop.abort(new Error('changed my mind')), 50)
    const err = await refused(sending)
    deepStrictEqual([err.code, err.cause?.message, s.patches, s.reads],
      ['request_aborted', 'changed my mind', 1, 1])
    ok(Date.now() - from < 15000)
  })

  add('H32: an empty source completes the session the dialect\'s way', async (ref) => {
    for (const streamed of has('stream') ? [false, true] : [false]) {
      const s = scriptedSession(ref)
      const { sdk, ent } = await scriptedOpen(ref, s, {}, 0)
      const source = streamed ? sdk.binary.stream((async function* () { })(), { size: 0 }) : new Uint8Array(0)
      strictEqual(await ent.send(source), ent)
      deepStrictEqual(s.puts, 'ietf' === ref.dialect ? ['?1'] : [])
      ok(s.complete, 'the server does not hold the upload complete')
    }
  })

  add('a stream that declares no bytes and gives some is refused by send()', async (ref) => {
    if (!has('stream')) return
    const s = scriptedSession(ref)
    const { sdk, ent } = await scriptedOpen(ref, s, {}, 0)
    const source = sdk.binary.stream((async function* () { yield new Uint8Array(3) })(), { size: 0 })
    deepStrictEqual([(await refused(ent.send(source))).code, s.patches], ['binary_source_refused', 0])
  })

  add('a send given up on as its stream stalls ends at once', async (ref) => {
    if (!has('stream')) return
    const s = scriptedSession(ref)
    const { sdk, ent } = await scriptedOpen(ref, s, {}, 0)
    const stop = new AbortController()
    const source = sdk.binary.stream((async function* () {
      setImmediate(() => stop.abort(new Error('enough')))
      await new Promise(() => undefined)
    })(), { size: 0 })
    const err = await refused(ent.send(source, undefined, { signal: stop.signal }))
    deepStrictEqual([err.code, err.cause?.message, s.patches], ['request_aborted', 'enough', 0])
  })

  add('H32: the IETF upload ends only when the server says it is complete', async (ref) => {
    if ('ietf' !== ref.dialect) return
    const unconfirmed = scriptedSession(ref, {
      append: (s, offset, body, last) => {
        if (offset !== s.bytes.length) return undefined
        s.bytes = Buffer.concat([s.bytes, body])
        return { status: 204, headers: { 'upload-offset': String(s.bytes.length),
          ...(last ? { 'upload-complete': '?0' } : {}) } }
      },
    })
    const first = await scriptedOpen(ref, unconfirmed, { session: { chunk: 1000 } })
    await conflicted(first.ent.send(sessionContent(18)), 'unconfirmed')
    strictEqual(unconfirmed.reads, 2)

    const confirmed = scriptedSession(ref, {
      append: (s, offset, body, last) => {
        if (offset !== s.bytes.length) return undefined
        s.bytes = Buffer.concat([s.bytes, body])
        s.complete = last
        return last ? { status: 200, headers: { 'upload-complete': '?1' }, body: { id: 's1' } } :
          { status: 204, headers: { 'upload-offset': String(s.bytes.length) } }
      },
    })
    const second = await scriptedOpen(ref, confirmed, { session: { chunk: 1000 } })
    strictEqual(await second.ent.send(sessionContent(18)), second.ent)
    deepStrictEqual(confirmed.bytes, sessionContent(18))
  })

  add('H32: an IETF append answered with Upload-Complete alone took all it was sent', async (ref) => {
    if ('ietf' !== ref.dialect) return
    const s = scriptedSession(ref, {
      append: (s, offset, body, last) => {
        if (offset !== s.bytes.length) return undefined
        s.bytes = Buffer.concat([s.bytes, body])
        s.complete = last
        return { status: 204, headers: ietfDone(ref, last) }
      },
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
    strictEqual(await ent.send(sessionContent(18)), ent)
    deepStrictEqual(s.bytes, sessionContent(18))
    deepStrictEqual([s.patches, s.reads], [5, 1])
  })

  add('H32: an IETF upload whose target refuses it is over', async (ref) => {
    if ('ietf' !== ref.dialect) return
    for (const [status, at] of [[403, 1], [422, 5]] as [number, number][]) {
      const s = scriptedSession(ref, {
        append: (s, _offset, body) => {
          if (at !== s.patches) return undefined
          s.bytes = Buffer.concat([s.bytes, body])
          s.complete = true
          return { status, headers: ietfDone(ref, true), body: { message: 'refused' } }
        },
      })
      const { sdk, ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
      strictEqual((await refused(ent.send(sessionContent(18)))).status, status)
      const again = await conflicted(ent.send(sessionContent(18)), 'sent again')
      ok(again.message.includes('ended with HTTP ' + status), again.message)
      deepStrictEqual([s.patches, s.reads], [at, 1], 'requests after ' + status)
      const token = JSON.parse(JSON.stringify(ent.token()))
      strictEqual(token.refused, status)
      throws(() => sdk[ref.accessor]().resume(token), { code: 'binary_resume_invalid' })
    }
  })

  add('H32: an IETF upload that is complete before its last byte is refused', async (ref) => {
    if ('ietf' !== ref.dialect) return
    const early = async (script: Script, patches: number) => {
      const s = scriptedSession(ref, script)
      const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
      const err = await conflicted(ent.send(sessionContent(18)), 'complete early')
      ok(/before its last byte/.test(err.message), err.message)
      deepStrictEqual([s.patches, s.reads], [patches, 1])
    }
    for (const stated of [{ 'upload-offset': '1000' }, {}]) {
      await early({ append: () => ({ status: 204, headers: { ...stated, ...ietfDone(ref, true) } }) }, 1)
    }
    await early({
      read: (s) => ({ status: 200, headers: { 'upload-offset': '1000', ...ietfDone(ref, true) },
        body: { id: 's1', size: s.size, offset: 1000 } }),
    }, 0)
  })

  add('H32: a parameter on a header of the IETF dialect changes nothing', async (ref) => {
    if ('ietf' !== ref.dialect) return
    const said = (s: any): Record<string, string> => ({ 'upload-offset': s.bytes.length + ';a=1',
      'upload-length': s.size + ';a', 'upload-complete': (s.complete ? '?1' : '?0') + ';a="b;c"',
      'upload-limit': 'max-size=9000;a, max-append-size=2000;a="b"' })
    const s = scriptedSession(ref, {
      read: (s) => ({ status: 200, headers: said(s), body: { id: 's1', offset: s.bytes.length } }),
      append: (s, offset, body, last) => {
        if (offset !== s.bytes.length) return undefined
        s.bytes = Buffer.concat([s.bytes, body])
        s.complete = last
        return { status: 204, headers: said(s) }
      },
    })
    const { ent } = await scriptedOpen(ref, s)
    strictEqual(await ent.send(sessionContent(18)), ent)
    deepStrictEqual(s.bytes, sessionContent(18))
    deepStrictEqual([s.patches, s.reads], [3, 1])
  })

  add('H33: a server that rewinds after every success fails within attempts', async (ref) => {
    const s = scriptedSession(ref, {
      append: (s, offset, body) => {
        if (50 < s.patches) return undefined
        if (0 !== offset) {
          s.bytes = Buffer.alloc(0)
          return { status: 409, headers: { 'upload-offset': '0' } }
        }
        s.bytes = Buffer.from(body)
        return { status: 204, headers: { 'upload-offset': String(s.bytes.length),
          ...ietfDone(ref, false) } }
      },
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000, attempts: 3 } })
    await conflicted(ent.send(sessionContent(19)), 'rewinds')
    ok(s.patches <= 6, 'appends sent: ' + s.patches)
  })

  add('H22: a progress callback that throws, or rejects, changes nothing in send()', async (ref) => {
    const sources: [string, (sdk: any) => any][] = [['bytes', () => sessionContent(20)]]
    if (has('stream')) {
      sources.push(['stream', (sdk: any) => sdk.binary.stream((async function* () {
        const content = sessionContent(20)
        for (let i = 0; i < content.length; i += 500) yield content.subarray(i, i + 500)
      })(), { size: SESSION_SIZE })])
    }
    for (const [kind, make] of sources) {
      for (const progress of [() => { throw new Error('caller bug') },
        () => Promise.reject(new Error('caller bug'))]) {
        const s = scriptedSession(ref)
        const { sdk, ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
        let calls = 0
        strictEqual(await ent.send(make(sdk), undefined, { progress: () => { calls++; return progress() } }),
          ent, kind)
        deepStrictEqual(s.bytes, sessionContent(20), kind)
        strictEqual(s.reads, 1, kind)
        ok(0 < calls, kind)
      }
    }
  })

  add('H22: a progress callback that throws does not cut a put()\'s body', async (ref) => {
    const write = slots().write[0]
    if (ref !== FOUND[0] || null == write) return
    const content = Buffer.alloc(70000, 7)
    const file = Path.join(tmpdir(), 'up.bin')
    Fs.writeFileSync(file, content)
    const sources: [string, (sdk: any) => any][] = []
    if (has('stream')) {
      sources.push(['stream', (sdk: any) => sdk.binary.stream((async function* () {
        for (let i = 0; i < content.length; i += 7000) yield content.subarray(i, i + 7000)
      })(), { size: content.length })])
    }
    if (has('fs')) sources.push(['path', (sdk: any) => sdk.binary.path(file)])
    for (const [kind, make] of sources) {
      const arrived: number[] = []
      const sdk = client('http://api.test', {}, { system: { fetch: async (_url: string, def: any) => {
        arrived.push((await bodyOf(def.body)).length)
        return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
      } } })
      const { ent, h } = handle(sdk, write)
      strictEqual(await h.put(make(sdk), undefined,
        { progress: () => { throw new Error('caller bug') } }), ent, kind)
      deepStrictEqual(arrived, [content.length], kind)
    }
  })

  add('H35: send() lets the caller\'s stream go, whatever the end', async (ref) => {
    if (!has('stream')) return
    for (const status of [410, 413]) {
      const s = scriptedSession(ref, { append: () => ({ status, body: {} }) })
      const { sdk, ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
      const { seen, stream } = callerStream(SESSION_SIZE)
      ok(null != await refused(ent.send(sdk.binary.stream(stream, { size: SESSION_SIZE }))))
      await drained(() => seen.cancelled)
      ok(seen.cancelled && !stream.locked, String(status) + ': the caller\'s stream was kept')
    }
    const unread = scriptedSession(ref, { read: () => ({ status: 410, body: {} }) })
    const early = await scriptedOpen(ref, unread)
    const caller = callerStream(SESSION_SIZE)
    strictEqual((await refused(early.ent.send(early.sdk.binary.stream(caller.stream,
      { size: SESSION_SIZE })))).code, 'binary_session_expired')
    await drained(() => caller.seen.cancelled)
    ok(caller.seen.cancelled && !caller.stream.locked, 'the unread stream was kept')

    const s = scriptedSession(ref)
    const { sdk, ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } }, 3000)
    const { seen, stream } = callerStream(SESSION_SIZE)
    strictEqual(await ent.send(sdk.binary.stream(stream), { size: 3000 }), ent)
    strictEqual(s.bytes.length, 3000)
    await drained(() => seen.cancelled)
    ok(seen.cancelled && !stream.locked, 'the longer stream was kept after the send')
  })

  // A session the server dropped after its first append, and its token.
  const dropped = async (ref: SessionRef, content: Buffer) => {
    const s = scriptedSession(ref, {
      append: (s) => 2 === s.patches ? { status: 500, body: {} } : undefined,
    })
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000, attempts: 1 } })
    ok(null != await refused(ent.send(content)))
    return { s, token: JSON.parse(JSON.stringify(ent.token())) }
  }

  add('H36: a resumed session refuses a source of another size', async (ref) => {
    const { s, token } = await dropped(ref, sessionContent(21))
    strictEqual(token.offset, 1000)
    const again = client('http://api.test', {}, { system: { fetch: s.fetch } })[ref.accessor]()
    const patches = s.patches
    const bigger = Buffer.concat([sessionContent(21), sessionContent(21)])
    strictEqual((await refused(again.resume(token).send(bigger))).code, 'binary_resume_invalid')
    strictEqual((await refused(again.resume(token).send(sessionContent(21), { size: 6000 }))).code,
      'binary_resume_invalid')
    strictEqual(s.patches, patches)

    const fresh = scriptedSession(ref)
    const { ent } = await scriptedOpen(ref, fresh)
    strictEqual((await refused(ent.send(sessionContent(21), { size: 6000 }))).code,
      'binary_source_refused')
    const told = scriptedSession(ref, {
      read: (s) => ({ status: 200, headers: { 'upload-offset': '0', 'upload-length': '6000' },
        body: { id: 's1', size: s.size, offset: 0 } }),
    })
    const opened = await scriptedOpen(ref, told)
    strictEqual((await refused(opened.ent.send(sessionContent(21)))).code, 'binary_source_refused')
    strictEqual(fresh.patches + told.patches, 0)
  })

  add('H36: a resumed session refuses a source of other content, and takes its own', async (ref) => {
    const { s, token } = await dropped(ref, sessionContent(22))
    strictEqual(token.sha256, sha256Of(sessionContent(22).subarray(0, 1000)))
    const again = client('http://api.test', { session: { chunk: 1000 } },
      { system: { fetch: s.fetch } })[ref.accessor]()
    const patches = s.patches
    strictEqual((await refused(again.resume(token).send(sessionContent(23)))).code,
      'binary_resume_invalid')
    strictEqual(s.patches, patches)
    const resumed = again.resume(token)
    strictEqual(await resumed.send(sessionContent(22)), resumed)
    deepStrictEqual(s.bytes, sessionContent(22))
    strictEqual(resumed.token().sha256, sha256Of(sessionContent(22)))
  })

  add('H39: a token naming credentials, another scheme or an unlisted origin is refused', async (ref) => {
    const token = (extra: Record<string, any>) => ({ binary$: 'session', entity: ref.entity,
      dialect: ref.dialect, match: { id: 's1' }, offset: 0, size: 10, ...extra })
    const ent = client('http://api.test', { hosts: ['cdn.test'] })[ref.accessor]()
    for (const extra of [
      { url: 'http://user:pw@api.test/upload/s1' },
      { url: 'ftp://api.test/upload/s1' },
      { url: 'ftp://cdn.test/upload/s1' },
      { url: 'javascript:alert(1)' },
      { url: 'http://elsewhere.test/upload/s1' },
      { offset: 11 },
      { sha256: 'not a digest' },
    ]) {
      let err: any
      try { ent.resume(token(extra)) } catch (e) { err = e }
      strictEqual(err?.code, 'binary_resume_invalid', JSON.stringify(extra))
    }
    for (const url of ['http://api.test/upload/s1', 'https://cdn.test/upload/s1']) {
      strictEqual(ent.resume(token({ url })).token().url, url)
    }
  })

  add('H39: a session whose Location is a query alone keeps the path of its create', async (ref) => {
    const s = scriptedSession(ref, { location: '?upload_id=s1' })
    const { ent } = await scriptedOpen(ref, s)
    strictEqual(ent.token().url, s.asked.split('?')[0] + '?upload_id=s1')
  })

  add('H39: resume() makes the token\'s URL and record a secret of the client', async (ref) => {
    const sdk = client('http://api.test')
    const url = 'http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9'
    const id = 'CAPID-o9i8u7y6t5'
    sdk[ref.accessor]().resume({ binary$: 'session', entity: ref.entity, dialect: ref.dialect,
      match: { id }, offset: 0, url })
    const seen = JSON.stringify(sdk._utility.clean(sdk._rootctx, { url, id }))
    ok(!seen.includes('CAPSIG') && !seen.includes(id), seen)
  })

  add('H39: an append limit below the floor is refused; a limit of zero is none', async (ref) => {
    if ('ietf' !== ref.dialect) return
    for (const [limit, patches] of [['500', 0], ['0', 5]] as [string, number][]) {
      const s = scriptedSession(ref, {
        read: (s) => ({ status: 200, headers: { 'upload-offset': String(s.bytes.length),
          'upload-limit': 'max-append-size=' + limit, ...ietfDone(ref, s.complete) },
        body: { id: 's1', size: s.size, offset: s.bytes.length } }),
      })
      const { ent } = await scriptedOpen(ref, s, { session: { chunk: 1000 } })
      if ('500' === limit) {
        ok((await conflicted(ent.send(sessionContent(24)), 'limit')).message.includes('500'))
      }
      else {
        await ent.send(sessionContent(24))
      }
      strictEqual(s.patches, patches, 'max-append-size=' + limit)
    }
  })

  add('a chunk option of 0 takes the default chunk', async (ref) => {
    const s = scriptedSession(ref)
    const { ent } = await scriptedOpen(ref, s, { session: { chunk: 0 } })
    await ent.send(sessionContent(25))
    strictEqual(s.patches, 1)
    deepStrictEqual(s.bytes, sessionContent(25))
  })

  add('resume() takes no token of a slot, whose file goes to another session', async (ref) => {
    const ent = client('http://api.test')[ref.accessor]()
    for (const slot of ['', 'content']) {
      throws(() => ent.resume({ binary$: 'session', entity: ref.entity, dialect: ref.dialect, match: { id: 's1' },
        offset: 0, size: 10, slot }), { code: 'binary_resume_invalid' }, slot)
    }
  })

  add('a size that neither the source nor the session says is asked for', async (ref) => {
    if (!has('stream')) return
    const s = scriptedSession(ref, {
      read: () => ({ status: 200, headers: { 'upload-offset': '0' }, body: { id: 's1', offset: 0 } }),
    })
    const { sdk, ent } = await scriptedOpen(ref, s)
    const err = await refused(ent.send(sdk.binary.stream(callerStream(20).stream)))
    strictEqual(err.code, 'binary_source_refused')
    ok(err.message.includes('send() needs the size'), err.message)
    strictEqual(s.patches, 0)
  })

  add('a source in a field the operation does not declare binary is refused, unsent', async (ref) => {
    const s = scriptedSession(ref)
    const sdk = client('http://api.test', {}, { system: { fetch: s.fetch } })
    const err = await refused(sdk[ref.accessor]().create({ size: 5, note: sdk.binary.bytes('x') }))
    strictEqual(err.code, 'binary_source_refused')
    strictEqual(s.size, 0)
  })

  add('a source that changes, says more than it has, or is spent is refused', async (ref) => {
    const write = slots().write[0]
    if (ref !== FOUND[0] || null == write) return
    const calls: number[] = []
    const sdk = client('http://api.test', {}, { system: { fetch: async (_url: string, def: any) => {
      const at = calls.push(-1) - 1
      calls[at] = (await bodyOf(def.body)).length
      return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
    } } })
    if (has('stream')) {
      const more = sdk.binary.stream((async function* () { yield new Uint8Array(4000) })(),
        { size: 3000 })
      const err = await refused(handle(sdk, write).h.put(more))
      strictEqual(err.code, 'binary_source_refused')
      ok(/more than the 3000 bytes/.test(err.message), err.message)

      calls.length = 0
      const once = sdk.binary.stream((async function* () { yield new Uint8Array(100) })(),
        { size: 100 })
      await handle(sdk, write).h.put(once)
      strictEqual((await refused(handle(sdk, write).h.put(once))).code, 'binary_source_spent')
      deepStrictEqual(calls, [100])
    }
    if (has('fs')) {
      const file = Path.join(tmpdir(), 'grows.bin')
      Fs.writeFileSync(file, Buffer.alloc(3000, 1))
      const named = sdk.binary.path(file)
      Fs.appendFileSync(file, Buffer.alloc(10, 2))
      const err = await refused(handle(sdk, write).h.put(named))
      strictEqual(err.code, 'binary_source_refused')
      ok(/changed size/.test(err.message), err.message)
    }
  })

  // The arguments outside their path that both endpoints send() calls declare.
  const sessionArgs = (ref: SessionRef): SlotArg[] => {
    const ops = CONFIG.entity[ref.entity].op
    const append = ['update', 'patch', 'create'].flatMap((opname) => ops[opname]?.points || [])
      .find((point: any) => 'raw' === point.body?.kind && true === point.body.binary)
    const others = slotArgs(append ?? {})
    return slotArgs(ops.load?.points?.[0] ?? {}).filter((arg) => others.some((other) =>
      arg.kind === other.kind && arg.name === other.name && arg.wire === other.wire))
  }

  add('send() takes the arguments its entity\'s match holds', async (ref) => {
    const args = sessionArgs(ref)
    const s = scriptedSession(ref)
    const sent: string[][] = []
    const fetch = async (url: string, def: any) => {
      if ('POST' !== def.method) sent.push(carried(url, def.headers, args))
      return s.fetch(url, def)
    }
    const { ent } = await scriptedOpen(ref, { fetch }, { session: { chunk: 2000 } })
    ent.match({ ...ent.match(), ...Object.fromEntries(args.map((arg) => [arg.name, arg.value])) })
    await ent.send(sessionContent(16))
    strictEqual(s.bytes.length, SESSION_SIZE)
    ok(0 < s.reads && 0 < s.patches, s.reads + ' ' + s.patches)
    deepStrictEqual(sent, new Array(s.reads + s.patches).fill(expected(args)))
  })

  for (const ref of FOUND) {
    for (const kase of cases) {
      const named = kase.name.startsWith('send() names')
      if (named === has(plugin(ref))) continue
      if (kase.name.startsWith('send() takes the arguments') && 0 === sessionArgs(ref).length) continue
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
describe('binary: hardening', { skip: SKIP || lacking('hardening', ANY) }, () => {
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
          const reader = await handle(via(s.fetch, { size: { max: bad } }), read).h.stream()
          let n = 0
          for await (const chunk of reader) n += chunk.byteLength
          strictEqual(n, FILE.length, 'size.max ' + bad)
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

    // A project may start retry for every client: one body serves one attempt.
    const once = { feature: { retry: { active: false } } }

    add('H7: an error answer to a file point is read to 64 KiB, the rest cancelled', async () => {
      const body = counted(1024, 1024)
      const s = scripted(() => answer(500, { 'content-type': 'application/json' }, body.stream))
      const err = await refused(handle(via(s.fetch, {}, once), read).h.bytes())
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

    add('H47: an answer that comes once the transfer timer has lapsed is let go', async () => {
      const shapes: Record<string, number> = {}
      for (const shape of ['after the lapse', 'at the lapse']) {
        let released = 0
        const body = counted(4, 100, () => released++)
        let reply: () => void = () => undefined
        const s = scripted((_url, def) => new Promise((resolve) => {
          reply = () => resolve(answer(200, typed(), body.stream))
          if ('at the lapse' === shape) def.signal?.addEventListener('abort', reply, { once: true })
        }))
        const err = await refused(handle(via(s.fetch, { connect: 20 }, once), read).h.bytes())
        strictEqual(err.code, 'timeout', shape + ': ' + err.message)
        if ('after the lapse' === shape) reply()
        await settle(() => 0 < released)
        shapes[shape] = released
      }
      deepStrictEqual(shapes, { 'after the lapse': 1, 'at the lapse': 1 },
        'the answers were let go ' + JSON.stringify(shapes) + ' time(s)')
    })

    if (has('stream')) {
      add('H42: a stream() that was never read is let go by cancel()', async () => {
        for (const times of [1, 2]) {
          const body = counted(64, 1024)
          const s = scripted(() => answer(200, typed(), body.stream))
          const reader = await handle(via(s.fetch), read).h.stream()
          for (let i = 0; i < times; i++) await reader.cancel()
          await settle(() => body.seen.cancelled)
          ok(body.seen.cancelled, times + ': the response of an unread stream was kept open')
        }
      })
    }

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

    const unready = (said: any, body: any = null, status = 202) =>
      answer(status, null == said ? {} : { 'retry-after': said }, body)
    // Not ready for as many requests as `times`, and then the file.
    const readied = (times: number, said: any, status = 202) => scripted((_url, _def, n) =>
      n <= times ? unready(said, null, status) : answer(200, typed(), FILE))

    add('a file that is not ready is asked for again by the same request', async () => {
      const bodies = [counted(3, 8), counted(3, 8)]
      const s = scripted((_url, _def, n) => n <= 2 ? unready('0', bodies[n - 1].stream) :
        answer(206, typed({ 'content-range': 'bytes 0-9/1000' }), FILE.subarray(0, 10)))
      const steps: string[] = []
      const probe: any = Object.assign(new BaseFeature(), { name: 'probe', active: true,
        ...Object.fromEntries(['PreRequest', 'PreResponse', 'PreDone'].map((step) =>
          [step, (ctx: any) => { steps.push(step + ' ' + ctx.response?.status) }])) })
      const { h } = handle(via(s.fetch, {}, { extend: [probe] }), read)
      const explain: any = {}
      ok(FILE.subarray(0, 10).equals(Buffer.from(
        await h.bytes({ range: { start: 0, length: 10 } }, { explain }))))
      strictEqual(s.calls.length, 3)
      for (const { url, def } of s.calls) {
        deepStrictEqual([url, def.method, def.headers],
          [s.calls[0].url, 'GET', s.calls[0].def.headers])
      }
      deepStrictEqual([h.info().status, explain.result.status], [206, 206])
      deepStrictEqual(steps, ['PreRequest undefined', 'PreResponse 206', 'PreDone 206'])
      ok(bodies.every(({ seen }) => seen.cancelled), 'an answer was not let go')
    })

    add('a wait is as long as the server says, and no longer than idle', async () => {
      const now = Date.UTC(2026, 0, 2, 3, 4, 5)
      for (const [said, idle, wait] of [['2', 30000, 2000], ['90', 30000, 30000], ['90', 0, 90000],
        ['Fri, 02 Jan 2026 03:04:12 GMT', 30000, 7000], ['9999999999', 0, 2147483647]] as
        [string, number, number][]) {
        const s = readied(1, said)
        mock.timers.enable({ apis: ['Date', 'setTimeout'], now })
        try {
          const got = handle(via(s.fetch, { idle }), read).h.bytes()
          await settle(() => false)
          mock.timers.tick(wait - 1)
          await settle(() => false)
          strictEqual(s.calls.length, 1, said + ' was not waited for')
          mock.timers.tick(1)
          await settle(() => 2 === s.calls.length)
          strictEqual(s.calls.length, 2, said + ' was waited for too long')
          ok(FILE.equals(Buffer.from(await got)), said)
        }
        finally {
          mock.timers.reset()
        }
      }
    })

    add('a file that stays unready fails with its status once attempts are used', async () => {
      for (const [opts, calls] of [[{}, 5], [{ attempts: 3 }, 3], [{ attempts: 1 }, 1]] as [any, number][]) {
        const s = readied(9, '0')
        const err = await refused(handle(via(s.fetch, opts), read).h.bytes())
        deepStrictEqual([err.code, err.status, s.calls.length], ['request_status', 202, calls])
      }
    })

    add('only a 202 that says when to ask again is waited for', async () => {
      for (const [status, said] of [[202, undefined], [202, ''], [202, '-5'], [202, '1e3'],
        [202, 'soon'], [503, '0']] as [number, any][]) {
        const s = readied(1, said, status)
        const err = await refused(handle(via(s.fetch, {}, once), read).h.bytes())
        deepStrictEqual([err.code, err.status, s.calls.length], ['request_status', status, 1],
          status + ' ' + said)
      }
    })

    add('a file asked for by another method than GET is not asked for again', async () => {
      const { method } = read.point
      const s = readied(1, '0')
      try {
        read.point.method = 'POST'
        const err = await refused(handle(via(s.fetch), read).h.bytes())
        deepStrictEqual([err.code, err.status, s.calls.length], ['request_status', 202, 1])
        strictEqual(s.calls[0].def.method, 'POST')
      }
      finally {
        read.point.method = method
      }
    })

    add('a cancel ends the wait, and nothing is asked again', async () => {
      const s = readied(1, '2')
      const stop = new AbortController()
      const got = refused(handle(via(s.fetch), read).h.bytes(undefined, { signal: stop.signal }))
      await settle(() => 1 === s.calls.length)
      stop.abort(new Error('enough'))
      const err = await got
      deepStrictEqual([err.code, err.cause.message, s.calls.length], ['request_aborted', 'enough', 1])
    })

    if (featured('cache')) {
      add('the cache keeps no answer that says to ask again', async () => {
        const s = scripted((_url, _def, n) => 1 === n ? answer(202,
          { 'retry-after': '0', 'content-type': 'application/json' }, '{"state":"pending"}') :
          answer(200, typed(), FILE))
        const { h } = handle(via(s.fetch, {}, { feature: { cache: { active: true } } }), read)
        for (const calls of [2, 3]) {
          ok(FILE.equals(Buffer.from(await h.bytes())))
          strictEqual(s.calls.length, calls)
        }
      })
    }

    if (has('stream')) {
      add('a stream() is handed over once its file is ready', async () => {
        const s = readied(2, '0')
        const chunks: Buffer[] = []
        for await (const chunk of await handle(via(s.fetch), read).h.stream()) {
          chunks.push(Buffer.from(chunk))
        }
        ok(FILE.equals(Buffer.concat(chunks)))
        strictEqual(s.calls.length, 3)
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
      if (mkfifo(fifo)) {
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

    add('H12: a progress callback that throws is ignored; a body that breaks leaves no partial', async () => {
      const dir = tmpdir()
      const s = scripted(() => answer(200, typed(), FILE))
      await handle(via(s.fetch), read).h.save(Path.join(dir, 'p.wav'), undefined,
        { progress: () => { throw new Error('caller') } })
      deepStrictEqual(Fs.readdirSync(dir), ['p.wav'])
      const broken = tmpdir()
      const t = scripted(() => answer(200, typed({ 'content-length': String(FILE.length) }),
        new ReadableStream({ pull(c) { c.enqueue(new Uint8Array(FILE.subarray(0, 100))); c.error(new TypeError('cut')) } })))
      await refused(handle(via(t.fetch, { attempts: 1 }), read).h.save(Path.join(broken, 'p.wav')))
      deepStrictEqual(Fs.readdirSync(broken), [])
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

      add('a stream longer than it declares gives no request the whole of that length', async () => {
        let got = 0
        const sdk = via(async (_u: string, def: any) => {
          for await (const piece of def.body) {
            got += piece.byteLength
          }
          return answer(200, { 'content-type': 'application/json' }, '{}')
        })
        const source = sdk.binary.stream((async function* () {
          yield new Uint8Array(3)
          yield new Uint8Array(2)
        })(), { size: 3 })
        strictEqual((await refused(handle(sdk, write).h.put(source))).code, 'binary_source_refused')
        ok(got < 3, got + ' of the 3 bytes went')
      })

      add('a stream that declares no bytes and gives some sends nothing', async () => {
        const s = scripted(() => answer(200, { 'content-type': 'application/json' }, '{}'))
        const sdk = via(s.fetch)
        const source = sdk.binary.stream((async function* () { yield new Uint8Array(3) })(), { size: 0 })
        const err = await refused(handle(sdk, write).h.put(source))
        deepStrictEqual([err.code, s.calls.length], ['binary_source_refused', 0])
      })

      add('an empty file that has grown when it is sent again is refused', async () => {
        if (!has('fs')) return
        const file = Path.join(tmpdir(), 'grown.bin')
        for (const [status, feature] of [[307, {}], [503, { retry: { active: true, delay: { min: 1, max: 2 } } }]] as [number, any][]) {
          if (503 === status && !featured('retry')) continue
          Fs.writeFileSync(file, '')
          const s = scripted(() => {
            Fs.writeFileSync(file, 'late')
            return answer(status, { location: '/moved' })
          })
          const sdk = client('http://api.test', {}, { system: { fetch: s.fetch } }, feature)
          const err = await refused(handle(sdk, write).h.put(sdk.binary.path(file)))
          deepStrictEqual([err.code, s.calls.length], ['binary_source_refused', 1], String(status))
        }
      })

      add('a source that fills one buffer again for each piece has every piece sent as it was given', async () => {
        const refill = async function* () {
          const piece = new Uint8Array(1000)
          for (const n of [1, 2, 3]) yield piece.fill(n)
          piece.fill(0)
        }
        const want = [1, 2, 3].map((n) => [n, 1000])
        for (const source of [
          (sdk: any) => sdk.binary.stream(refill(), { size: 3000 }),
          (sdk: any) => sdk.binary.stream(refill()),
          () => (ReadableStream as any).from(refill()),
        ]) {
          const got: number[][] = []
          const sdk = via(async (_u: string, def: any) => {
            const body = new Uint8Array(await new Response(def.body).arrayBuffer())
            for (const n of body) {
              if (n !== got.at(-1)?.[0]) got.push([n, 0])
              got.at(-1)![1]++
            }
            return answer(200, { 'content-type': 'application/json' }, '{}')
          })
          await handle(sdk, write).h.put(source(sdk))
          deepStrictEqual(got, want)
        }
      })

      add('an upload that is answered 202 is done, whatever the answer says to ask', async () => {
        const s = scripted(() => answer(202, { 'retry-after': '0', 'content-type': 'application/json' }, '{}'))
        const { ent, h } = handle(via(s.fetch), write)
        strictEqual(await h.put(new Uint8Array(FILE)), ent)
        deepStrictEqual([s.calls.length, h.info().status], [1, 202])
      })

      add('a stream given as it is ends with the call, and none of it is sent', async () => {
        for (const ahead of [true, false]) {
          const s = scripted(() => answer(200, { 'content-type': 'application/json' }, '{}'))
          const stop = new AbortController()
          if (ahead) stop.abort(new Error('enough'))
          const seen = { pulls: 0, cancelled: false }
          const tape = new ReadableStream({
            pull(c) {
              seen.pulls++
              if (1 === seen.pulls) return c.enqueue(new Uint8Array(8))
              setImmediate(() => stop.abort(new Error('enough')))
              return new Promise(() => undefined)
            },
            cancel() { seen.cancelled = true },
          }, { highWaterMark: 0 })
          const put = handle(via(s.fetch), write).h.put(tape, undefined, { signal: stop.signal })
          const err = await refused(finishes(put))
          deepStrictEqual([err.code, err.cause?.message, s.calls.length], ['request_aborted', 'enough', 0])
          deepStrictEqual(seen, ahead ? { pulls: 0, cancelled: false } : { pulls: 2, cancelled: true })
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

      add('a read that lands after its call has ended is not reported', async () => {
        let land: any = undefined
        const held = new Promise<void>((done) => { land = done })
        const sdk = via(scripted(async (_u, def) => {
          const reader = def.body.getReader()
          await reader.read()
          reader.read()
          return answer(413, { 'content-type': 'application/json' }, '{}')
        }).fetch)
        const source = sdk.binary.stream((async function* () {
          yield new Uint8Array(1024)
          await held
          yield new Uint8Array(1024)
        })())
        let reports = 0
        await refused(handle(sdk, write).h.put(source, undefined, { progress: () => { reports++ } }))
        const during = reports
        // Reports come at most ten a second.
        await new Promise((r) => setTimeout(r, 150))
        land()
        await new Promise((r) => setTimeout(r, 10))
        deepStrictEqual([during, reports], [1, 1])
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
      for (const status of [302, 301]) {
        const sdk = via(scripted((_u, def) => 'POST' === def.method ?
          answer(status, { location: '/elsewhere' }, '') :
          answer(200, { 'content-type': 'application/json' }, '{"id":"p1"}')).fetch)
        const err = await refused(sdk[multi.accessor]()[multi.op]({ ...needs(multi.point).data,
          [field.name]: sdk.binary.bytes(FILE) }))
        strictEqual(err.code, 'binary_redirect_refused', String(status))
      }
      const see = scripted((_u, def) => 'POST' === def.method ?
        answer(303, { location: '/done' }, '') :
        answer(200, { 'content-type': 'application/json' }, '{"id":"p1"}'))
      const sdk = via(see.fetch)
      await sdk[multi.accessor]()[multi.op]({ ...needs(multi.point).data,
        [field.name]: sdk.binary.bytes(FILE) })
      deepStrictEqual(see.calls.map((c) => c.def.method), ['POST', 'GET'])
    })
  }

  // The read side and the file plugins: a caller's progress callback, a
  // resume's continuation and its partial, a failed call's token, a server's
  // name, a coded answer, and caller-keyed tables.
  {
    // A body that gives `head` and then fails.
    const broken = (head: Uint8Array) => {
      let pulls = 0
      return new ReadableStream({ pull(c) {
        if (0 === pulls++) c.enqueue(new Uint8Array(head))
        else c.error(new TypeError('cut'))
      } })
    }
    const RSIZE = 20000
    const FULL = Buffer.alloc(RSIZE)
    for (let i = 0; i < RSIZE; i++) FULL[i] = (i * 11 + 17) & 255
    const cut = (at: number, headers: Record<string, string> = {}) =>
      answer(200, typed({ etag: '"k1"', 'content-length': String(RSIZE), ...headers }),
        broken(FULL.subarray(0, at)))
    // A 206 for the rest of the file from `first`, each header overridable,
    // or left out when given as null.
    const rest = (first: number, over: Record<string, string | null> = {},
      body?: Uint8Array | ReadableStream<Uint8Array>) => {
      const headers: Record<string, string> = typed({ etag: '"k1"',
        'content-range': 'bytes ' + first + '-' + (RSIZE - 1) + '/' + RSIZE,
        'content-length': String(RSIZE - first) })
      for (const [name, value] of Object.entries(over)) {
        if (null == value) delete headers[name]
        else headers[name] = value
      }
      return answer(206, headers, body ?? FULL.subarray(first))
    }
    // A save broken at `at` bytes that kept its partial.
    const kept = async (at = 5000) => {
      const dir = tmpdir()
      const file = Path.join(dir, 'k.bin')
      const { h } = handle(via(scripted(() => cut(at)).fetch, { attempts: 1 }), read)
      const err = await refused(h.save(file, { keepPartial: true }))
      const token = h.token()
      const part = Path.join(dir, String(token?.part))
      return { dir, file, err, token, part, h, bytes: () => Fs.readFileSync(part) }
    }
    const quiet = async (run: () => Promise<void>) => {
      const unhandled: any[] = []
      const on = (e: any) => { unhandled.push(e) }
      process.on('unhandledRejection', on)
      try {
        await run()
        await new Promise((r) => setTimeout(r, 20))
      }
      finally {
        process.off('unhandledRejection', on)
      }
      deepStrictEqual(unhandled, [], 'a rejected progress promise reached the process')
    }
    const throwing = () => { throw new Error('CALLER-CALLBACK') }
    const rejecting = async () => { throw new Error('CALLER-CALLBACK') }

    if (null != read) {
      add('H22: a progress callback that throws or rejects never changes a read', async () => {
        await quiet(async () => {
          for (const progress of [throwing, rejecting]) {
            const s = scripted(() => answer(200, typed(), FILE))
            const { h } = handle(via(s.fetch), read)
            deepStrictEqual(Buffer.from(await h.bytes(undefined, { progress })), FILE)
            strictEqual(s.calls.length, 1)
            if (has('stream')) {
              const t = scripted(() => answer(200, typed(), FILE))
              const reader = await handle(via(t.fetch), read).h.stream(undefined, { progress })
              const got: Uint8Array[] = []
              for await (const chunk of reader) got.push(chunk)
              deepStrictEqual(Buffer.concat(got), FILE)
            }
          }
        })
      })

      add('H29: a coded answer is never digest-verified; identity listed twice is identity', async () => {
        const coded = gzipSync(FILE)
        const digests = { 'content-digest': sha('sha-256', coded), 'repr-digest': sha('sha-256', coded) }
        const s = scripted(() => answer(200, typed({ 'content-encoding': 'gzip', ...digests }), FILE))
        const { h } = handle(via(s.fetch, { identity: false }), read)
        deepStrictEqual(Buffer.from(await h.bytes()), FILE)
        deepStrictEqual(h.info().digest, { algorithm: 'sha-256', verified: false, reason: 'coded' })
        const required = scripted(() => answer(200, typed({ 'content-encoding': 'gzip', ...digests }), FILE))
        strictEqual((await refused(handle(via(required.fetch, { identity: false, digest: { required: true } }),
          read).h.bytes())).code, 'binary_digest_required')
        for (const listed of ['identity, identity', ' IDENTITY ,identity']) {
          const t = scripted(() => answer(200, typed({ 'content-encoding': listed,
            'repr-digest': sha('sha-256', FILE) }), FILE))
          const one = handle(via(t.fetch), read).h
          deepStrictEqual(Buffer.from(await one.bytes()), FILE, listed)
          strictEqual(one.info().digest?.verified, has('digest'), listed)
        }
      })

      add('A11: a slot name is never a key of a plain table, nor is a digest name', async () => {
        const s = scripted(() => answer(200, typed({ 'repr-digest': '__proto__=:AAAA:, constructor=x, ' +
          sha('sha-256', FILE) }), FILE))
        const { h } = handle(via(s.fetch), read)
        await h.bytes()
        strictEqual(h.info().digest?.verified, has('digest'))
        // Only an entity with named slots takes a slot name.
        const named = found.read.find((r) => '' !== r.slot)
        if (null != named) {
          const t = scripted(() => answer(200, { 'content-type': String(named.point.response.media) }, FILE))
          const { ent } = handle(via(t.fetch), named)
          await ent.binary(named.slot).bytes()
          for (const name of ['toString', '__proto__', 'constructor', 'hasOwnProperty']) {
            for (const what of ['info', 'token']) {
              let err: any
              try { ent.binary(name)[what]() } catch (e) { err = e }
              strictEqual(err?.code, 'binary_slot_unknown', name + ' ' + what)
            }
          }
        }
      })

      add('A11: an unread body that is an async iterator is returned', async () => {
        for (const status of [304, 200]) {
          let returned = false
          const body = {
            [Symbol.asyncIterator]() { return this },
            async next() { return { done: false, value: new Uint8Array(10) } },
            async return() { returned = true; return { done: true, value: undefined } },
          }
          const s = scripted(() => ({ status, statusText: 'x', headers: new Headers(
            { 'content-type': 304 === status ? media : 'text/html' }), stream: body }))
          await refused(handle(via(s.fetch), read).h.bytes())
          await settle(() => returned)
          ok(returned, 'the body of a ' + status + ' was not returned')
        }
      })

      if (has('stream') && has('digest')) {
        add('A6: a stream() that fails while it is read is the SDK\'s error, with its prefix', async () => {
          const s = scripted(() => answer(200, typed({ 'repr-digest': sha('sha-256', Buffer.from('other')) }), FILE))
          const reader = await handle(via(s.fetch), read).h.stream()
          const err = await refused((async () => { for await (const _c of reader) { } })())
          strictEqual(err.code, 'binary_digest_mismatch')
          ok(/^\w+SDK: \w+: The file does not match/.test(err.message), err.message)
        })
      }
    }

    if (null != read && has('fs')) {
      add('H22: a progress callback that throws never changes a save, nor makes it ask again', async () => {
        const dir = tmpdir()
        const file = Path.join(dir, 'g.bin')
        const s = scripted(() => answer(200, typed({ etag: '"k1"' }), FULL))
        const { h } = handle(via(s.fetch), read)
        const seen: any[] = []
        await h.save(file, undefined, { progress: () => { seen.push(h.info()?.status); throwing() } })
        deepStrictEqual(Fs.readFileSync(file), FULL)
        strictEqual(s.calls.length, 1)
        strictEqual(h.info().status, 200)
        strictEqual(seen[seen.length - 1], 200, 'the final report came before the record')
        deepStrictEqual(Fs.readdirSync(dir), ['g.bin'])
      })

      add('H27: a name the server gives never replaces a file, whatever overwrite says', async () => {
        const dir = tmpdir()
        Fs.writeFileSync(Path.join(dir, 'keep-me.cfg'), 'LOCAL')
        const s = scripted(() => answer(200, typed({ 'content-disposition': 'attachment; filename="keep-me.cfg"' }), FILE))
        const err = await refused(handle(via(s.fetch), read).h.saveInto(dir, { overwrite: true, name: 'mine.bin' }))
        strictEqual(err.code, 'binary_exists')
        ok(err.message.includes('keep-me.cfg') && err.message.includes('server'), err.message)
        ok(!err.message.includes(dir), err.message)
        strictEqual(Fs.readFileSync(Path.join(dir, 'keep-me.cfg'), 'utf8'), 'LOCAL')
        deepStrictEqual(Fs.readdirSync(dir), ['keep-me.cfg'])
        Fs.writeFileSync(Path.join(dir, 'mine.bin'), 'OLD')
        const t = scripted(() => answer(200, typed(), FILE))
        await handle(via(t.fetch), read).h.saveInto(dir, { overwrite: true, name: 'mine.bin' })
        deepStrictEqual(Fs.readFileSync(Path.join(dir, 'mine.bin')), FILE)
      })

      add('A11: format characters never reach a saved name; the header is read parameter by parameter', async () => {
        const table: [string, string | undefined][] = [
          ['attachment; filename*=UTF-8\'\'' + encodeURIComponent('invoice؜txt.exe'), 'invoicetxt.exe'],
          ['attachment; filename*=UTF-8\'\'' + encodeURIComponent('pay​pal.exe'), 'paypal.exe'],
          ['attachment; filename*=UTF-8\'\'' + encodeURIComponent('﻿report.pdf'), 'report.pdf'],
          ['attachment; filename*=UTF-8\'\'' + encodeURIComponent('​'), undefined],
          ['attachment; filename="safe.txt; filename*=UTF-8\'\'evil.exe"', 'safe.txt; filename=UTF-8\'\'evil.exe'],
          ['attachment; xfilename="chosen.exe"', undefined],
          ['attachment; filename="a.wav"; xfilename*=UTF-8\'\'b.wav', 'a.wav'],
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
    }

    if (null != read && has('fs') && has('resume')) {
      // Every answer the loop leaves behind is let go once: a cut one before
      // the rest is asked for, a refused continuation as it fails, an aborted
      // one where the signal stopped it.
      add('every answer the loop leaves is let go once, a broken one before the rest is asked for', async () => {
        const head = 5000
        const problems: string[] = []
        const expect = (good: boolean, what: string) => {
          if (!good) problems.push(what)
        }
        type Tally = { n: number }
        const tally = (): Tally => ({ n: 0 })
        // A body read from a script that its request's signal stops, as fetch
        // does. A stream is let go by its end, its failure or one cancel, and
        // runs no cancel after either, so each of the three is a release.
        const held = (released: Tally, signal: AbortSignal | undefined,
          script: (n: number) => Uint8Array | undefined | Promise<Uint8Array | undefined>) => {
          let open = true
          let pulls = 0
          const end = (how: () => void) => {
            if (open) {
              open = false
              released.n++
              how()
            }
          }
          return new ReadableStream<Uint8Array>({
            start(ctl) {
              signal?.addEventListener('abort', () => end(() => ctl.error(signal?.reason)), { once: true })
            },
            async pull(ctl) {
              let chunk: Uint8Array | undefined
              try {
                chunk = await script(++pulls)
              }
              catch (err) {
                return end(() => ctl.error(err))
              }
              if (!open) return
              if (null == chunk) end(() => ctl.close())
              else ctl.enqueue(chunk)
            },
            cancel() {
              open = false
              released.n++
            },
          }, { highWaterMark: 0 })
        }
        const pieces = (...parts: Uint8Array[]) => (n: number) => parts[n - 1]
        const breaking = (part: Uint8Array) => (n: number) => {
          if (1 < n) throw new TypeError('cut')
          return part
        }
        const opening = (released: Tally, def: any, script: (n: number) => any) =>
          answer(200, typed({ etag: '"k1"', 'content-length': String(RSIZE) }),
            held(released, def.signal, script))
        const restOf = (first: number, released: Tally, def: any,
          script: (n: number) => any = pieces(FULL.subarray(first))) =>
          rest(first, {}, held(released, def.signal, script))

        const a = tally()
        const b = tally()
        const c = tally()
        const seenAtAsk: number[] = []
        const twice = scripted((_u, def, n) => {
          if (1 === n) return opening(a, def, breaking(FULL.subarray(0, head)))
          if (2 === n) {
            seenAtAsk.push(a.n)
            return restOf(head, b, def, breaking(FULL.subarray(head, 2 * head)))
          }
          seenAtAsk.push(b.n)
          return restOf(2 * head, c, def)
        })
        const file = Path.join(tmpdir(), 'r.bin')
        await handle(via(twice.fetch), read).h.save(file)
        ok(Fs.readFileSync(file).equals(FULL), 'the file is not the whole')
        expect('1,1' === seenAtAsk.join(), 'cut: released before each ask [' + seenAtAsk.join(', ') + ']')
        expect(1 === a.n && 1 === b.n && 1 === c.n, 'cut: released ' + a.n + ', ' + b.n + ', ' + c.n)

        const d = tally()
        const e = tally()
        const refusedRest = scripted((_u, def, n) => 1 === n ?
          opening(d, def, breaking(FULL.subarray(0, head))) : restOf(head + 1, e, def))
        const err = await refused(handle(via(refusedRest.fetch), read).h.save(Path.join(tmpdir(), 'r.bin')))
        strictEqual(err.code, 'binary_truncated', err.message)
        expect(1 === d.n && 1 === e.n, 'refused: released ' + d.n + ', ' + e.n)

        const f = tally()
        const control = new AbortController()
        const aborted = scripted((_u, def) =>
          opening(f, def, pieces(FULL.subarray(0, head), FULL.subarray(head))))
        const stop = await refused(handle(via(aborted.fetch), read).h.save(Path.join(tmpdir(), 'r.bin'),
          undefined, { signal: control.signal, progress: () => control.abort() }))
        strictEqual(stop.code, 'request_aborted', stop.message)
        expect(1 === f.n, 'aborted: released ' + f.n)

        const g = tally()
        const h2 = tally()
        const stallSeen: number[] = []
        const stalled = scripted((_u, def, n) => {
          if (1 === n) {
            return opening(g, def, async (k: number) => {
              if (1 === k) return FULL.subarray(0, head)
              if (2 === k) {
                await new Promise((r) => setTimeout(r, 800))
                return FULL.subarray(head)
              }
              return undefined
            })
          }
          stallSeen.push(g.n)
          return restOf(head, h2, def)
        })
        const saved = Path.join(tmpdir(), 'r.bin')
        await handle(via(stalled.fetch, { idle: 200 }), read).h.save(saved)
        ok(Fs.readFileSync(saved).equals(FULL), 'the stalled file is not the whole')
        expect('1' === stallSeen.join() && 1 === g.n && 1 === h2.n,
          'stall: at ask [' + stallSeen.join(', ') + '], released ' + g.n + ', ' + h2.n)

        const s1 = tally()
        const s2 = tally()
        const shortSeen: number[] = []
        const short = scripted((_u, def, n) => {
          if (1 === n) return opening(s1, def, pieces(FULL.subarray(0, head)))
          shortSeen.push(s1.n)
          return restOf(head, s2, def)
        })
        const ended = Path.join(tmpdir(), 'r.bin')
        await handle(via(short.fetch), read).h.save(ended)
        ok(Fs.readFileSync(ended).equals(FULL), 'the short file is not the whole')
        expect('1' === shortSeen.join() && 1 === s1.n && 1 === s2.n,
          'short: at ask [' + shortSeen.join(', ') + '], released ' + s1.n + ', ' + s2.n)
        ok(0 === problems.length, problems.join('; '))
      })

      add('H22: a progress callback that throws is not a broken body to the resume loop', async () => {
        const dir = tmpdir()
        const file = Path.join(dir, 'g.bin')
        const s = scripted((_u, _d, n) => 1 === n ? cut(5000) : rest(5000))
        await handle(via(s.fetch), read).h.save(file, undefined, { progress: throwing })
        deepStrictEqual(Fs.readFileSync(file), FULL)
        strictEqual(s.calls.length, 2)
      })

      add('H24: a token resume takes a 206 only as its continuation; the partial is left as it was', async () => {
        const k = await kept()
        strictEqual(k.err.code, 'binary_truncated')
        const before = k.bytes()
        const others: [string, () => any][] = [
          ['no etag', () => rest(5000, { etag: null })],
          ['a weak etag', () => rest(5000, { etag: 'W/"k1"' })],
          ['another etag', () => rest(5000, { etag: '"k2"' })],
          ['another first byte', () => rest(4000)],
          ['another total', () => rest(5000, { 'content-range': 'bytes 5000-19999/30000' })],
          ['no total', () => rest(5000, { 'content-range': 'bytes 5000-19999/*' })],
        ]
        for (const [name, reply] of others) {
          const s = scripted(() => reply())
          const err = await refused(handle(via(s.fetch), read).h.save(k.file, { resume: k.token }))
          strictEqual(err.code, 'binary_resume_invalid', name)
          deepStrictEqual(k.bytes(), before, name)
          ok(!Fs.existsSync(k.file), name)
        }
        const whole = scripted(() => answer(200, typed({ etag: '"k2"', 'content-length': String(RSIZE) }), FULL))
        strictEqual((await refused(handle(via(whole.fetch, { restart: false }), read).h.save(k.file,
          { resume: k.token }))).code, 'binary_changed')
        deepStrictEqual(k.bytes(), before)
        const elsewhere = { ...k.token, match: { ...k.token.match, other: 'p2' } }
        const s = scripted(() => rest(5000))
        strictEqual((await refused(handle(via(s.fetch), read).h.save(k.file, { resume: elsewhere }))).code,
          'binary_resume_invalid')
        strictEqual(s.calls.length, 0)
        const t = scripted(() => rest(5000, { 'content-digest': sha('sha-256', FULL.subarray(5000)) }))
        const { h } = handle(via(t.fetch), read)
        await h.save(k.file, { resume: k.token })
        deepStrictEqual(Fs.readFileSync(k.file), FULL)
        ok(true !== h.info().digest?.verified, 'a digest of the part verified the file')
        deepStrictEqual(partials(k.dir), [])
      })

      add('H24: a continuation that sends more than it declared, or starts elsewhere, is final', async () => {
        const k = await kept()
        const more = scripted(() => rest(5000, {}, Buffer.concat([FULL.subarray(5000), Buffer.alloc(100)])))
        strictEqual((await refused(handle(via(more.fetch), read).h.save(k.file, { resume: k.token }))).code,
          'binary_truncated')
        strictEqual(more.calls.length, 1)
        ok(!Fs.existsSync(k.file))
        const dir = tmpdir()
        const s = scripted((_u, _d, n) => 1 === n ? cut(5000) : rest(6000))
        strictEqual((await refused(handle(via(s.fetch), read).h.save(Path.join(dir, 'g.bin')))).code,
          'binary_truncated')
        strictEqual(s.calls.length, 2)
        deepStrictEqual(Fs.readdirSync(dir), [])
      })

      add('H40: a continuation is checked as the first answer is: its media type and its coding', async () => {
        const wrongs: [string, Record<string, string>][] = [
          ['another media type', { 'content-type': 'text/html' }],
          ['a coded answer', { 'content-encoding': 'gzip' }],
        ]
        for (const [name, over] of wrongs) {
          const dir = tmpdir()
          const file = Path.join(dir, 'g.bin')
          const s = scripted((_u, _d, n) => 1 === n ? cut(5000) : rest(5000, over))
          const err = await refused(handle(via(s.fetch), read).h.save(file, { keepPartial: true }))
          strictEqual(err.code, 'binary_type_unexpected', name)
          strictEqual(s.calls.length, 2, name)
          ok(!Fs.existsSync(file), name)
          deepStrictEqual(Fs.readFileSync(Path.join(dir, String(err.resume?.part))),
            FULL.subarray(0, 5000), name + ': the continuation was written')

          const bare = tmpdir()
          const t = scripted((_u, _d, n) => 1 === n ? cut(5000) : rest(5000, over))
          strictEqual((await refused(handle(via(t.fetch), read).h.save(Path.join(bare, 'g.bin')))).code,
            'binary_type_unexpected', name)
          deepStrictEqual(Fs.readdirSync(bare), [], name)

          const k = await kept()
          const before = k.bytes()
          const u = scripted(() => rest(5000, over))
          strictEqual((await refused(handle(via(u.fetch), read).h.save(k.file, { resume: k.token }))).code,
            'binary_type_unexpected', name)
          deepStrictEqual(k.bytes(), before, name)
          ok(!Fs.existsSync(k.file), name)
        }
      })

      if (has('digest')) {
        add('H41: a digest on a resumed download is verified, or it does not count', async () => {
          const part = (alg: string) => sha(alg, FULL.subarray(5000))
          const wrong = sha('sha-256', Buffer.from('another file'))
          const resumed = async (over: Record<string, string>, opts: Record<string, any> = {}) => {
            const k = await kept()
            const before = k.bytes()
            const { h } = handle(via(scripted(() => rest(5000, over)).fetch, opts), read)
            let err: any
            try { await h.save(k.file, { resume: k.token }) } catch (e) { err = e }
            return { k, h, err, before }
          }

          let r = await resumed({ 'content-digest': wrong })
          strictEqual(r.err?.code, 'binary_digest_mismatch', 'a wrong digest of the part passed')
          ok(!Fs.existsSync(r.k.file))

          r = await resumed({ 'content-digest': part('sha-256') }, { digest: { required: true } })
          strictEqual(r.err?.code, 'binary_digest_required', 'a digest of the part stood for the file')
          ok(!Fs.existsSync(r.k.file))
          deepStrictEqual(r.k.bytes(), r.before)

          r = await resumed({ 'content-digest': part('sha-256') })
          strictEqual(r.err, undefined)
          ok(true !== r.h.info().digest?.verified, 'a digest of the part verified the file')

          for (const alg of ['sha-256', 'sha-512']) {
            r = await resumed({ 'repr-digest': sha(alg, FULL) }, { digest: { required: true } })
            strictEqual(r.err, undefined, alg)
            deepStrictEqual(Fs.readFileSync(r.k.file), FULL, alg)
            deepStrictEqual(r.h.info().digest, { algorithm: alg, verified: true }, alg)
          }

          r = await resumed({ 'repr-digest': wrong })
          strictEqual(r.err?.code, 'binary_digest_mismatch')
          ok(!Fs.existsSync(r.k.file))

          const dir = tmpdir()
          const s = scripted((_u, _d, n) => 1 === n ? cut(5000) : rest(5000, { 'content-digest': wrong }))
          strictEqual((await refused(handle(via(s.fetch), read).h.save(Path.join(dir, 'g.bin')))).code,
            'binary_digest_mismatch', 'a continuation\'s wrong digest passed')
          deepStrictEqual(Fs.readdirSync(dir), [])
          const t = scripted((_u, _d, n) => 1 === n ? cut(5000, { 'repr-digest': sha('sha-256', FULL) }) :
            rest(5000, { 'content-digest': part('sha-256') }))
          const { h } = handle(via(t.fetch), read)
          await h.save(Path.join(dir, 'g.bin'))
          deepStrictEqual(Fs.readFileSync(Path.join(dir, 'g.bin')), FULL)
          strictEqual(h.info().digest.verified, true)
        })
      }

      add('H25: a kept partial that is a link, has another name, or other content is refused', async () => {
        const k = await kept()
        ok('string' === typeof k.token.sha256, 'the token binds no content')
        const before = k.bytes()
        const victim = Path.join(tmpdir(), 'victim.bin')
        const resume = async (file = k.file, token = k.token) => {
          const s = scripted(() => rest(5000))
          const err = await refused(handle(via(s.fetch), read).h.save(file, { resume: token }))
          strictEqual(s.calls.length, 0)
          return err.code
        }

        Fs.writeFileSync(victim, before)
        Fs.renameSync(k.part, k.part + '.away')
        Fs.symlinkSync(victim, k.part)
        strictEqual(await resume(), 'binary_resume_invalid', 'a link')
        deepStrictEqual(Fs.readFileSync(victim), before)
        Fs.unlinkSync(k.part)
        Fs.renameSync(k.part + '.away', k.part)

        Fs.linkSync(k.part, victim + '.hard')
        strictEqual(await resume(), 'binary_resume_invalid', 'a second link')
        Fs.unlinkSync(victim + '.hard')

        const other = Buffer.from(before)
        other[100] ^= 0xff
        Fs.writeFileSync(k.part, other)
        strictEqual(await resume(), 'binary_resume_invalid', 'other content')
        deepStrictEqual(k.bytes(), other)
        Fs.writeFileSync(k.part, before)

        strictEqual(await resume(Path.join(k.dir, 'z.bin')), 'binary_resume_invalid', 'another destination')
        strictEqual(await resume(Path.join(k.dir, Path.basename(k.file, Path.extname(k.file)))),
          'binary_resume_invalid', 'a destination it prefixes')
        strictEqual(await resume(k.file, { ...k.token, sha256: undefined }), 'binary_resume_invalid', 'no hash')
        deepStrictEqual(k.bytes(), before)
        ok(!Fs.existsSync(k.file))
      })

      add('H25: a partial swapped for a link while it is written is never moved into place', async () => {
        const k = await kept()
        const victim = Path.join(tmpdir(), 'victim.bin')
        Fs.writeFileSync(victim, 'VICTIM')
        let swapped = false
        const s = scripted(() => rest(5000))
        const err = await refused(handle(via(s.fetch), read).h.save(k.file, { resume: k.token }, {
          progress: () => {
            if (swapped) return
            swapped = true
            Fs.renameSync(k.part, k.part + '.away')
            Fs.symlinkSync(victim, k.part)
          },
        }))
        ok(swapped, 'no progress was reported')
        strictEqual(err.code, 'binary_resume_invalid')
        strictEqual(Fs.readFileSync(victim, 'utf8'), 'VICTIM')
        ok(!Fs.existsSync(k.file), 'the destination was written')
      })

      add('H26: a failed save\'s token is on its error, and a later save of the slot keeps it', async () => {
        const dir = tmpdir()
        const s = scripted((_u, def, n) => 1 === n ? cut(7000) :
          null != def.headers?.range ? rest(7000) : answer(200, typed({ etag: '"k1"' }), FULL))
        const { h } = handle(via(s.fetch, { attempts: 1 }), read)
        const err = await refused(h.save(Path.join(dir, 'a.bin'), { keepPartial: true }))
        strictEqual(err.resume?.offset, 7000)
        ok(!JSON.stringify(err).includes(dir), 'the error names a path')
        // The error masks a credential that the token's match holds.
        const token = h.token()
        deepStrictEqual({ ...err.resume, match: token.match }, token)
        await h.save(Path.join(dir, 'b.bin'))
        deepStrictEqual(h.token(), token)
        await h.save(Path.join(dir, 'a.bin'), { resume: err.resume })
        deepStrictEqual(Fs.readFileSync(Path.join(dir, 'a.bin')), FULL)
        strictEqual(h.token(), undefined)
        deepStrictEqual(Fs.readdirSync(dir).sort(), ['a.bin', 'b.bin'])
      })

      // The sink's file calls are faulted on the platform's FileHandle,
      // reached from a handle the case opens itself.
      const fileHandle = async () => {
        const dir = tmpdir()
        Fs.writeFileSync(Path.join(dir, 'probe'), '')
        const probe = await Fs.promises.open(Path.join(dir, 'probe'), 'r')
        await probe.close()
        return Object.getPrototypeOf(probe)
      }
      const errno = (code: string, text: string, call: string) =>
        Object.assign(new Error(code + ': ' + text + ', ' + call), { code, syscall: call })
      // A disk that fills: the first write passes, the second writes half of
      // what it is given, and every one after fails.
      const filling = (proto: any) => {
        const real = proto.write
        let calls = 0
        return mock.method(proto, 'write', async function (this: any, buf: any, at: number,
          length: number, position: number) {
          if (2 < ++calls) throw errno('ENOSPC', 'no space left on device', 'write')
          return real.call(this, buf, at, 2 === calls ? Math.floor(length / 2) : length, position)
        })
      }
      const stuck = (proto: any) => mock.method(proto, 'truncate', async () => {
        throw errno('EIO', 'i/o error', 'ftruncate')
      })
      // The whole file, with a strong validator, a quarter at a time.
      const quarters = () => {
        const size = RSIZE / 4
        let i = 0
        return answer(200, typed({ etag: '"k1"', 'content-length': String(RSIZE) }),
          new ReadableStream({ pull(c) {
            if (4 === i) return c.close()
            const at = size * i++
            c.enqueue(new Uint8Array(FULL.subarray(at, at + size)))
          } }))
      }

      add('H44: a write that fails partway through a chunk keeps the partial its token resumes', async () => {
        const proto = await fileHandle()
        const dir = tmpdir()
        const file = Path.join(dir, 'w.bin')
        const disk = filling(proto)
        let err: any
        try {
          err = await refused(handle(via(scripted(quarters).fetch), read).h.save(file, { keepPartial: true }))
        }
        finally {
          disk.mock.restore()
        }
        strictEqual(err.code, 'binary_path_refused', err.message)
        const token = err.resume
        ok(0 < token?.offset, 'the error carries no token')
        const part = Path.join(dir, String(token.part))
        ok(Fs.existsSync(part), 'the token\'s partial is gone')
        const held = Fs.statSync(part).size
        strictEqual(held, token.offset, 'the partial holds ' + held + ' bytes, its token ' + token.offset)
        await handle(via(scripted(() => rest(token.offset)).fetch), read).h.save(file, { resume: token })
        deepStrictEqual(Fs.readFileSync(file), FULL)
        deepStrictEqual(partials(dir), [])
      })

      add('H44: a partial that cannot be rolled back is not kept', async () => {
        const proto = await fileHandle()
        const dir = tmpdir()
        const file = Path.join(dir, 'w.bin')
        const { h } = handle(via(scripted(quarters).fetch), read)
        const disk = filling(proto)
        const cutback = stuck(proto)
        let err: any
        try {
          err = await refused(h.save(file, { keepPartial: true }))
        }
        finally {
          disk.mock.restore()
          cutback.mock.restore()
        }
        strictEqual(err.code, 'binary_path_refused', err.message)
        strictEqual(err.resume, undefined, 'the error carries a token from ' + err.resume?.offset)
        strictEqual(h.token(), undefined, 'the client holds a token for the slot')
        deepStrictEqual(partials(dir), [], 'a partial is left beside the destination')
        ok(!Fs.existsSync(file), 'the destination was written')
        ok(0 < cutback.mock.callCount(), 'the partial was never cut back')
      })

      add('H44: a restart whose truncation fails lets its answer go', async () => {
        const proto = await fileHandle()
        const dir = tmpdir()
        let released = 0
        const restarted = counted(4, RSIZE / 4, () => released++)
        const s = scripted((_u, _d, n) => 1 === n ? cut(5000) :
          answer(200, typed({ etag: '"k2"', 'content-length': String(RSIZE) }), restarted.stream))
        const { h } = handle(via(s.fetch), read)
        const cutback = stuck(proto)
        let err: any
        try {
          err = await refused(h.save(Path.join(dir, 'g.bin'), { keepPartial: true }))
        }
        finally {
          cutback.mock.restore()
        }
        strictEqual(err.code, 'EIO', err.message)
        strictEqual(s.calls.length, 2)
        strictEqual(released, 1, 'the restart\'s answer was let go ' + released + ' time(s)')
        deepStrictEqual(partials(dir), [], 'a partial is left beside the destination')
        strictEqual(h.token(), undefined, 'the client holds a token for the slot')
      })

      if (has('digest')) {
        add('H44: a resume whose partial cannot be re-read lets its answer go', async () => {
          const proto = await fileHandle()
          const k = await kept()
          let released = 0
          const continued = counted(1, RSIZE - 5000, () => released++)
          let armed = false
          const s = scripted(() => {
            armed = true
            return rest(5000, { 'repr-digest': sha('sha-256', FULL) }, continued.stream)
          })
          const real = proto.read
          const unreadable = mock.method(proto, 'read', async function (this: any, ...args: any[]) {
            if (armed) throw errno('EIO', 'i/o error', 'read')
            return real.apply(this, args)
          })
          let err: any
          try {
            err = await refused(handle(via(s.fetch), read).h.save(k.file, { resume: k.token }))
          }
          finally {
            unreadable.mock.restore()
          }
          strictEqual(err.code, 'EIO', err.message)
          strictEqual(released, 1, 'the continuation was let go ' + released + ' time(s)')
        })
      }

      add('H45: a save whose final sync or close fails places nothing', async () => {
        const proto = await fileHandle()
        // A handle's close is its own, not its prototype's, so each handle the
        // save opens is faulted as it is opened. A close that fails has still
        // let its descriptor go.
        const faults: Record<string, () => any> = {
          sync: () => mock.method(proto, 'sync', async () => {
            throw errno('EIO', 'i/o error', 'fsync')
          }),
          close: () => {
            const open: any = Fs.promises.open
            return mock.method(Fs.promises, 'open', async (...args: any[]) => {
              const opened = await open(...args)
              const close = opened.close
              opened.close = async () => {
                await close()
                throw errno('EIO', 'i/o error', 'close')
              }
              return opened
            })
          },
        }
        const failing = async (call: string, save: () => Promise<any>) => {
          const fault = faults[call]()
          try {
            return await refused(save())
          }
          finally {
            fault.mock.restore()
          }
        }
        for (const call of ['sync', 'close']) {
          const dir = tmpdir()
          const file = Path.join(dir, 'c.bin')
          const err = await failing(call, () =>
            handle(via(scripted(() => answer(200, typed(), FILE)).fetch), read).h.save(file))
          strictEqual(err.code, 'binary_path_refused', call + ': ' + err.message)
          ok(!Fs.existsSync(file), call + ': the destination was written')
          deepStrictEqual(partials(dir), [], call + ': a partial is left beside the destination')
        }
        const k = await kept()
        const err = await failing('close', () =>
          handle(via(scripted(() => rest(5000)).fetch), read).h.save(k.file, { resume: k.token }))
        strictEqual(err.code, 'binary_path_refused', 'resumed: ' + err.message)
        ok(!Fs.existsSync(k.file), 'resumed: the destination was written')
        deepStrictEqual(partials(k.dir), [], 'resumed: a partial is left beside the destination')
      })
    }

    if (null != read && has('stream')) {
      // A WritableStream is committed by its close.
      add('H45: a stream sink whose final flush fails fails the transfer', async () => {
        const fault = () => Object.assign(new Error('ENOSPC: no space left on device'), { code: 'ENOSPC' })
        const piped = (sink: WritableStream) =>
          refused(handle(via(scripted(() => answer(200, typed(), FILE)).fetch), read).h.pipe(sink))
        const wrote = await piped(new WritableStream({ write() { throw fault() } }))
        let written = 0
        const closed = await piped(new WritableStream({
          write(chunk: Uint8Array) { written += chunk.byteLength },
          close() { throw fault() },
        }))
        strictEqual(written, FILE.length, 'the close came before the last write')
        deepStrictEqual([closed.code, closed.message], [wrote.code, wrote.message])
      })
    }

    if (null != write) {
      add('H22 B10: a progress callback that throws never changes a put; info() has the bytes sent', async () => {
        const ok200 = () => answer(200, { 'content-type': 'application/json' },
          JSON.stringify(needs(write.point).match))
        for (const progress of [throwing, rejecting]) {
          await quiet(async () => {
            const sdk = via(scripted(async (_u, def) => {
              if (null != def.body) await new Response(def.body).arrayBuffer()
              return ok200()
            }).fetch)
            const { h } = handle(sdk, write)
            await h.put(new Uint8Array(300), undefined, { progress })
            strictEqual(h.info().size, 300)
            if (has('stream')) {
              await h.put(sdk.binary.stream((async function* () { yield new Uint8Array(400) })(),
                { size: 400 }), undefined, { progress })
              strictEqual(h.info().size, 400)
            }
          })
        }
      })

      if (has('fs')) {
        add('H37: a path source replaced by a FIFO or another file is refused, without blocking', async () => {
          const dir = tmpdir()
          const src = Path.join(dir, 'src.bin')
          const sdk = via(scripted(async (_u, def) => {
            if (null != def.body) await new Response(def.body).arrayBuffer()
            return answer(200, { 'content-type': 'application/json' }, '{}')
          }).fetch)
          Fs.writeFileSync(src, FILE)
          const same = sdk.binary.path(src)
          Fs.writeFileSync(src + '.new', Buffer.alloc(FILE.length, 1))
          Fs.renameSync(src + '.new', src)
          strictEqual((await refused(handle(sdk, write).h.put(same))).code, 'binary_source_refused')
          const fifo = sdk.binary.path(src)
          Fs.unlinkSync(src)
          if (mkfifo(src)) {
            const began = Date.now()
            strictEqual((await refused(handle(sdk, write).h.put(fifo))).code, 'binary_source_refused')
            ok(Date.now() - began < 5000, 'the open blocked')
          }
        })
      }
    }
  }

  if (null != read && has('fs')) {
    add('H43: a partial replaced by a file whose 64-bit ID differs only in its low bits is refused',
      async () => {
        // NTFS-shaped file IDs past 2^53: equal as numbers, distinct as bigints.
        const written = (4096n << 48n) + 0x1234n
        const other = (4096n << 48n) + 0x1235n
        const dir = tmpdir()
        Fs.writeFileSync(Path.join(dir, 'probe'), '')
        const probe = await Fs.promises.open(Path.join(dir, 'probe'), 'r')
        const proto = Object.getPrototypeOf(probe)
        await probe.close()
        const fstat = proto.stat
        const lstat: any = Fs.promises.lstat
        const ided = (stat: any, ino: bigint) => {
          stat.ino = 'bigint' === typeof stat.ino ? ino : Number(ino)
          return stat
        }
        const opened = mock.method(proto, 'stat', async function (this: any, ...args: any[]) {
          return ided(await fstat.apply(this, args), written)
        })
        const named = mock.method(Fs.promises as any, 'lstat',
          async (...args: any[]) => ided(await lstat(...args), other))
        try {
          const s = scripted(() => answer(200, typed({ 'content-length': String(FILE.length) }), FILE))
          const file = Path.join(dir, 'out.bin')
          strictEqual((await refused(handle(via(s.fetch), read).h.save(file))).code, 'binary_path_refused')
          ok(!Fs.existsSync(file), 'nothing is moved into place')
          ok(0 < opened.mock.callCount() && 0 < named.mock.callCount(), 'the file IDs were read')
        }
        finally {
          opened.mock.restore()
          named.mock.restore()
        }
      })
  }

  if (null != read && has('stream') && featured('metrics') && featured('audit')) {
    add('A6: a stream() is recorded as handed over, with no byte count', async () => {
      const s = scripted(() => answer(200, typed({ 'content-length': String(FILE.length) }), FILE))
      const sdk = new (ProjectNameSDK as any)(atPath({
        base: 'http://api.test', auth: { active: false }, system: { fetch: s.fetch },
        feature: { binary: { active: true }, metrics: { active: true }, audit: { active: true } },
      }))
      const { h } = handle(sdk, read)
      let size = 0
      for await (const chunk of await h.stream()) size += chunk.byteLength
      strictEqual(size, FILE.length)
      const records = sdk._audit.records
      strictEqual(sdk._metrics.total.bytes, undefined)
      strictEqual(records[records.length - 1].streamed, true)
      ok(!('bytes' in records[records.length - 1]))
      ok(FILE.equals(Buffer.from(await h.bytes())))
      deepStrictEqual(sdk._metrics.total.bytes, { read: FILE.length, written: 0 })
      strictEqual(records[records.length - 1].bytes, FILE.length)
      ok(!('streamed' in records[records.length - 1]))
      if (has('fs')) {
        const dir = tmpdir()
        await h.save(Path.join(dir, 'saved.bin'))
        deepStrictEqual(sdk._metrics.total.bytes, { read: 2 * FILE.length, written: 0 })
        strictEqual(records[records.length - 1].bytes, FILE.length)
      }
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


// What the wire may do to a transfer: a server that closes early, a slow
// reader, a suffix range, a redirect to a request that carries a file, a
// simulated fault. None of it may end the process or resolve a call wrongly.
describe('binary: transport', { skip: SKIP || lacking('transport', ANY) }, () => {
  const found = slots()
  const read = found.read[0]
  const write = found.write[0]
  const own = takesAny(found.write)
  const multi = found.multipart[0]
  const media = String(read?.point?.response?.media || 'application/octet-stream')
  const FILE = Buffer.from('FILE-' + 'y'.repeat(995))
  const BIG = 1048576
  const CUT = 200000
  const WHOLE = Buffer.alloc(BIG)
  for (let i = 0; i < BIG; i++) WHOLE[i] = (i * 13 + 5) & 255
  let ran = 0
  let failed = 0
  let early: any
  let earlyBase = ''
  const asked: string[] = []
  let flood: any
  let floodBase = ''
  let slow: any
  let slowBase = ''
  const sent: Record<string, Buffer[]> = {}

  const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))
  const scripted = (reply: (url: string, def: any, n: number) => any) => {
    const calls: { url: string, def: any, size: number }[] = []
    return {
      calls,
      fetch: async (url: string, def: any) => {
        const size = null == def.body ? 0 : (await new Response(def.body).arrayBuffer()).byteLength
        calls.push({ url, def, size })
        return reply(url, def, calls.length)
      },
    }
  }
  const answer = (status: number, headers: Record<string, string> = {}, body?: any) =>
    new Response([204, 304].includes(status) || null == body ? null : body, { status, headers })
  const typed = (extra: Record<string, string> = {}) => ({ 'content-type': media, ...extra })
  const via = (fetch: any, opts: Record<string, any> = {}, sdkopts: Record<string, any> = {}) =>
    client('http://api.test', opts, { ...sdkopts, system: { fetch } })
  const json = (body: string) => answer(200, { 'content-type': 'application/json' }, body)

  // A file of 64 MB, and how much of its first 48 is still in memory when the
  // last of those passes.
  const PASSES = 64 << 20
  const passing = async () => {
    const V8 = await import('node:v8')
    const Vm = await import('node:vm')
    V8.setFlagsFromString('--expose-gc')
    const collect: () => void = Vm.runInNewContext('gc')
    // The second collection waits for what the first has freed.
    const weigh = () => {
      collect()
      collect()
      return process.memoryUsage().arrayBuffers
    }
    const before = weigh()
    let count = 0
    let held = Infinity
    const pass = async () => {
      if (48 === ++count) {
        await sleep(0)
        held = weigh() - before
      }
    }
    return {
      pass,
      file: async function* () {
        for (let i = 0; i < 64; i++) {
          const chunk = new Uint8Array(1 << 20)
          await pass()
          yield chunk
        }
      },
      letGo: () => ok(held < 16 << 20, held + ' bytes of 48 MB are still held'),
    }
  }

  // Runs a case with a listener for an exception no caller could catch; one
  // that fires ends the wait, as the call it came from may never settle.
  const contained = async (run: () => Promise<void>) => {
    const seen: any[] = []
    let fired: () => void = () => undefined
    const firing = new Promise<void>((resolve) => { fired = resolve })
    const listen = (err: any) => { seen.push(err); fired() }
    process.on('uncaughtException', listen)
    try {
      await Promise.race([run(), firing])
      await sleep(50)
    }
    finally {
      process.removeListener('uncaughtException', listen)
    }
    deepStrictEqual(seen.map((e) => String(e?.stack ?? e).split('\n').slice(0, 3).join(' | ')), [],
      'an exception reached the process')
  }

  const cases: { name: string, run: () => Promise<void> }[] = []
  const add = (name: string, run: () => Promise<void>) => cases.push({ name, run })

  if (null != read) {
    if (has('stream')) {
      add('H23: a body closed early under a slow reader fails the call, not the process', async () => {
        await contained(async () => {
          const { h } = handle(client(earlyBase), read)
          let took = 0
          const err = await refused(h.pipe(new WritableStream({
            async write(chunk: Uint8Array) { took += chunk.byteLength; await sleep(15) },
          })))
          strictEqual(err.code, 'binary_truncated', String(err.stack))
          ok(took < BIG, 'took ' + took)
        })
      })
    }

    if (has('fs')) {
      add('H23: a body closed early fails a save and leaves nothing behind', async () => {
        await contained(async () => {
          const dir = tmpdir()
          const { h } = handle(client(earlyBase, { attempts: 1 }), read)
          const err = await refused(h.save(Path.join(dir, 'early.bin')))
          strictEqual(err.code, 'binary_truncated', String(err.stack))
          deepStrictEqual(Fs.readdirSync(dir), [])
        })
      })
    }

    if (has('fs') && has('resume')) {
      add('H23: a body closed early is asked again from where it stopped, and completes', async () => {
        await contained(async () => {
          asked.length = 0
          const file = Path.join(tmpdir(), 'resumed.bin')
          const { h } = handle(client(earlyBase), read)
          await h.save(file)
          strictEqual(asked.length, 2, JSON.stringify(asked))
          strictEqual(asked[0], '')
          ok(0 < Number(asked[1]) && Number(asked[1]) <= CUT, JSON.stringify(asked))
          strictEqual(sha('sha-256', Fs.readFileSync(file)), sha('sha-256', WHOLE))
        })
      })
    }

    add('H28: a suffix range is answered whole, or refused', async () => {
      const short = scripted(() => answer(206, typed({ 'content-range': 'bytes 998-999/1000',
        'content-length': '2' }), FILE.subarray(0, 2)))
      strictEqual((await refused(handle(via(short.fetch), read).h.bytes({ range: { last: 100 } }))).code,
        'binary_truncated')
      const whole = scripted(() => answer(206, typed({ 'content-range': 'bytes 0-69/70',
        'content-length': '70' }), FILE.subarray(0, 70)))
      deepStrictEqual(Buffer.from(await handle(via(whole.fetch), read).h.bytes({ range: { last: 100 } })),
        FILE.subarray(0, 70))
    })

    if (has('stream')) {
      add('a download lets go of each chunk that it has handed over', async () => {
        const { pass, letGo } = await passing()
        let left = 64
        const body = new ReadableStream({
          pull: (to) => { 0 < left-- ? to.enqueue(new Uint8Array(1 << 20)) : to.close() },
        }, { highWaterMark: 0 })
        const { h } = handle(via(async () => answer(200, typed({ 'content-length': String(PASSES) }), body)), read)
        await h.pipe(new WritableStream({ write: pass }))
        letGo()
      })

      add('H30: the idle limit times the network, not a reader that waits', async () => {
        // Each reader waits once, half as long again as the limit; the three run
        // side by side.
        const opts = { idle: 1000 }
        const WAIT = 1500
        const streamed = async () => {
          const reader = await handle(client(floodBase, opts), read).h.stream()
          let got = 0
          for await (const chunk of reader) {
            if (0 === got) await sleep(WAIT)
            got += chunk.byteLength
          }
          strictEqual(got, CUT)
        }
        const piped = async () => {
          let took = 0
          await handle(client(floodBase, opts), read).h.pipe(new WritableStream({
            async write(chunk: Uint8Array) {
              if (0 === took) await sleep(WAIT)
              took += chunk.byteLength
            },
          }))
          strictEqual(took, CUT)
        }
        const unread = async () => {
          const reader = await handle(client(floodBase, opts), read).h.stream()
          await sleep(WAIT)
          let late = 0
          for await (const chunk of reader) late += chunk.byteLength
          strictEqual(late, CUT)
        }
        await Promise.all([streamed(), piped(), unread()])
      })
    }

    add('A11: a redirect\'s body that is an iterator is released, followed or refused', async () => {
      const released: string[] = []
      const iterable = (name: string) => ({
        async *[Symbol.asyncIterator]() { yield new Uint8Array(1) },
        async next() { return { done: false, value: new Uint8Array(1) } },
        async return() { released.push(name); return { done: true, value: undefined } },
      })
      const hop = scripted((url) => url.endsWith('/g') ? answer(200, typed(), FILE) :
        ({ status: 302, statusText: 'Found', headers: new Headers({ location: '/g' }), body: iterable('hop') }))
      deepStrictEqual(Buffer.from(await handle(via(hop.fetch), read).h.bytes()), FILE)
      const away = scripted(() => ({ status: 302, statusText: 'Found',
        headers: new Headers({ location: 'http://elsewhere.test/f' }), body: iterable('away') }))
      strictEqual((await refused(handle(via(away.fetch), read).h.bytes())).code, 'binary_redirect_refused')
      deepStrictEqual(released, ['hop', 'away'])
    })

    if (featured('netsim')) {
      add('H38: a simulated body fault touches a transfer and nothing else', async () => {
        const s = scripted((url) => url.includes('/plain') ?
          json('{"id":"p1","pad":"' + 'z'.repeat(40) + '"}') : answer(200, typed(), FILE))
        const sdk = new (ProjectNameSDK as any)(atPath({ base: 'http://api.test', auth: { active: false },
          system: { fetch: s.fetch }, feature: { binary: { active: true },
            netsim: { active: true, body: { cut: { after: 10 }, corrupt: { at: 2 } } } } }))
        const plain: any = await sdk.direct({ path: '/plain' })
        strictEqual(plain.ok, true)
        deepStrictEqual(plain.data, { id: 'p1', pad: 'z'.repeat(40) })
        strictEqual((await refused(handle(sdk, read).h.bytes())).code, 'binary_truncated')
        deepStrictEqual(Buffer.from(await handle(sdk, read).h.bytes()), FILE)
      })
    }
  }

  // A request that carries a file follows a 307 or 308 by the upload rule,
  // or fails; the redirect is never its answer.
  const redirected = async (send: (sdk: any, source: (sdk: any) => any) => Promise<any>,
    type: string) => {
    for (const status of [307, 308]) {
      const near = scripted((url) => url.endsWith('/moved') ? json('{"id":"p1"}') :
        answer(status, { location: '/moved' }, ''))
      const sdk = via(near.fetch)
      let dir = ''
      const source = (s: any) => {
        if (!has('fs')) return s.binary.bytes(FILE, { type })
        dir = tmpdir()
        Fs.writeFileSync(Path.join(dir, 'up.bin'), FILE)
        return s.binary.path(Path.join(dir, 'up.bin'), { type })
      }
      await send(sdk, source)
      deepStrictEqual(near.calls.map((c) => c.url).slice(1), ['http://api.test/moved'], String(status))
      strictEqual(near.calls[1].size, near.calls[0].size, String(status))
      ok(FILE.byteLength <= near.calls[1].size, String(status))

      for (const location of ['https://elsewhere.test/moved', undefined]) {
        const far = scripted(() => answer(status, null == location ? {} : { location }, ''))
        const err = await refused(send(via(far.fetch), (s: any) => s.binary.bytes(FILE, { type })))
        strictEqual(err.code, 'binary_redirect_refused', status + ' ' + location)
        strictEqual(far.calls.length, 1)
      }
    }
  }

  if (null != multi) {
    add('H34: a multipart create answered 307 or 308 follows by the upload rule, or fails', async () => {
      const field = multi.point.body.fields.find((f: any) => true === f.binary)
      await redirected((sdk, source) => sdk[multi.accessor]()[multi.op]({ ...needs(multi.point).data,
        [field.name]: source(sdk) }), String(field.media || 'application/octet-stream'))
    })
  }

  if (null != write) {
    add('H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails', async () => {
      await redirected((sdk, source) => sdk[write.accessor]()[write.op]({ ...needs(write.point).data,
        $body: source(sdk) }), String(write.point.body.media || 'application/octet-stream'))
    })
  }

  // The same rule holds a file given as data, bytes or a string.
  const REFUSED: [string | undefined, string][] = [
    ['https://elsewhere.test/moved', 'an upload never follows a redirect to another origin'],
    [undefined, 'it names no location'],
  ]
  const asData = async (send: (sdk: any, file: any) => Promise<any>) => {
    for (const file of [new Uint8Array(FILE), FILE.toString()]) {
      for (const status of [307, 308]) {
        for (const [location, why] of REFUSED) {
          const far = scripted(() => answer(status, null == location ? {} : { location }, ''))
          const err = await refused(send(via(far.fetch), file))
          strictEqual(err.code, 'binary_redirect_refused', status + ' ' + location)
          ok(String(err.message).includes(why), err.message)
          strictEqual(far.calls.length, 1)
        }

        const near = scripted((url) => url.endsWith('/moved') ? json('{"id":"p1"}') :
          answer(status, { location: '/moved' }, ''))
        await send(via(near.fetch), file)
        deepStrictEqual(near.calls.map((c) => c.url).slice(1), ['http://api.test/moved'], String(status))
        strictEqual(near.calls[1].size, near.calls[0].size, String(status))
        ok(FILE.byteLength <= near.calls[1].size, String(status))
      }
    }
  }

  if (null != multi) {
    add('H34: a multipart create sending a file as data follows a 307 or 308 by the upload rule, or fails', async () => {
      const field = multi.point.body.fields.find((f: any) => true === f.binary)
      await asData((sdk, file) => sdk[multi.accessor]()[multi.op]({ ...needs(multi.point).data,
        [field.name]: file }))
    })
  }

  if (null != write) {
    add('H34: a plain operation sending a file as data in $body follows a 307 or 308 by the upload rule, or fails', async () => {
      await asData((sdk, file) => sdk[write.accessor]()[write.op]({ ...needs(write.point).data,
        $body: file }))
    })
  }

  if (null != write && has('stream')) {
    add('a stream sent as $body lets go of each chunk that it has sent', async () => {
      const { file, letGo } = await passing()
      let took = 0
      const taker = createServer((req, res) => {
        req.on('data', (data: Buffer) => { took += data.byteLength })
        req.on('end', () => {
          res.writeHead(200, { 'content-type': 'application/json' })
          res.end('{"id":"p1"}')
        })
      })
      await new Promise<void>((resolve) => taker.listen(0, '127.0.0.1', resolve))
      try {
        const sdk = client('http://127.0.0.1:' + (taker.address() as AddressInfo).port)
        await sdk[write.accessor]()[write.op]({ ...needs(write.point).data,
          $body: sdk.binary.stream(file(), { size: PASSES }) })
      }
      finally {
        taker.closeAllConnections?.()
        taker.close()
      }
      strictEqual(took, PASSES)
      letGo()
    })
  }

  if (null != own) {
    add('an upload answered before it was read whole ends with that answer', async () => {
      await contained(async () => {
        // More than the sockets take at once.
        const large = new Uint8Array(1 << 24)
        const sources = [
          () => large,
          ...has('stream') ? [{ size: large.byteLength }, {}].map((opts) =>
            (sdk: any) => sdk.binary.stream((async function* () { yield large })(), opts)) : [],
        ]
        for (const [base, status] of [[earlyBase, 413], [earlyBase + '/done', 200]] as [string, number][]) {
          for (const source of sources) {
            const sdk = client(base)
            const got: number = await handle(sdk, own).h.put(source(sdk)).then(() => 200, (err: any) => err.status)
            // Elsewhere than on Linux a reset can take the answer with it before it is read.
            ok(status === got || 'linux' !== process.platform && -1 === got, status + ' ' + got)
          }
        }
      })
    })

    if (has('stream')) {
      add('an upload lets go of each chunk that it has sent', async () => {
        const { file, letGo } = await passing()
        let took = 0
        const sdk = via(async (_url: string, def: any) => {
          for await (const chunk of def.body) took += chunk.byteLength
          return json('{"id":"p1"}')
        })
        await handle(sdk, own).h.put(sdk.binary.stream(file(), { size: PASSES }))
        strictEqual(took, PASSES)
        letGo()
      })
    }

    add('an upload from memory runs on past the connect limit while it moves', async () => {
      const bytes = WHOLE.subarray(0, 200000)
      const text = 'line\n'.repeat(40000)
      const forms: [any, Buffer][] = [[bytes, bytes], [text, Buffer.from(text)], [new Blob([bytes]), bytes]]
      await Promise.all(forms.map(async ([form, content], i) => {
        const late = client(slowBase + '/late/' + i, { connect: 1000, idle: 20000 })
        await handle(late, own).h.put(form)
        const got = Buffer.concat(sent['/late/' + i])
        const head = got.subarray(0, got.indexOf('\r\n\r\n') + 4)
        ok(/\r\ncontent-length: 200000\r\n/i.test(head.toString('latin1')), head.toString('latin1'))
        ok(content.equals(got.subarray(head.byteLength)), 'form ' + i + ' arrived otherwise')

        const never = client(slowBase + '/never/' + i, { connect: 20000, idle: 300 })
        const err = await refused(handle(never, own).h.put(form))
        deepStrictEqual([err.code, err.timeout], ['timeout', { kind: 'idle', ms: 300 }])
      }))
    })

    add('an upload from memory ends with its caller\'s signal', async () => {
      const Net = await import('node:net')
      const stop = new AbortController()
      const large = new Uint8Array(1 << 24)
      let took = 0
      // Reads bit by bit, and has the call cancelled by the first of them.
      const slowly = Net.createServer((socket: any) => {
        socket.on('error', () => undefined)
        socket.on('data', (data: Buffer) => {
          took += data.byteLength
          stop.abort()
          socket.pause()
          setTimeout(() => socket.resume(), 10)
        })
      })
      const ended = new Promise((resolve) =>
        slowly.on('connection', (socket: any) => socket.on('close', resolve)))
      await new Promise<void>((resolve) => slowly.listen(0, '127.0.0.1', resolve))
      const sdk = client('http://127.0.0.1:' + (slowly.address() as AddressInfo).port)
      const err = await refused(handle(sdk, own).h.put(large, undefined, { signal: stop.signal }))
      strictEqual(err.code, 'request_aborted')
      await ended
      slowly.close()
      ok(took < large.byteLength, took + ' bytes arrived')
    })

    add('a connection that is never made ends at the connect limit', async () => {
      for (const on of [[], ['timeout'], ['retry', 'timeout']].filter((names) => names.every(featured))) {
        const sdk = client(slowBase.replace('http:', 'https:'), { connect: 300, idle: 20000 }, {},
          { ...unretried(), ...Object.fromEntries(on.map((name) => [name, { active: true }])) })
        const forms = [FILE, ...has('stream') ?
          [sdk.binary.stream((async function* () { yield FILE })(), { size: FILE.byteLength })] : []]
        for (const form of forms) {
          const err = await refused(handle(sdk, own).h.put(form))
          deepStrictEqual([err.code, err.timeout], ['timeout', { kind: 'connect', ms: 300 }])
        }
      }
    })

    add('a supplied fetch has the time that an upload from memory may take', async () => {
      const late = scripted(() => sleep(400).then(() => json('{"id":"p1"}')))
      await handle(via(late.fetch, { connect: 100, idle: 20000 }), own).h.put(FILE)
      const never = scripted(() => new Promise(() => undefined))
      const err = await refused(handle(via(never.fetch, { connect: 100, idle: 200 }), own).h.put(FILE))
      deepStrictEqual([err.code, err.timeout], ['timeout', { kind: 'idle', ms: 200 }])
    })
  }

  before(async () => {
    const Net = await import('node:net')
    early = Net.createServer((socket: any) => {
      socket.on('error', () => undefined)
      let head = ''
      socket.on('data', (data: Buffer) => {
        head += data.toString('latin1')
        if (!head.includes('\r\n\r\n')) return
        const [method, path] = head.split(' ')
        if ('GET' !== method) {
          // An upload is answered unread, and its connection closed.
          socket.pause()
          socket.end('HTTP/1.1 ' + (path.startsWith('/done/') ? '200 OK' : '413 Content Too Large') +
            '\r\ncontent-type: application/json\r\ncontent-length: 2\r\n\r\n{}')
          setTimeout(() => socket.destroy(), 300)
          return
        }
        const range = /\r\nrange: *bytes=(\d+)-/i.exec(head)
        head = ''
        asked.push(null == range ? '' : range[1])
        const start = null == range ? 0 : Number(range[1])
        const part = WHOLE.subarray(start)
        const lines = [null == range ? 'HTTP/1.1 200 OK' : 'HTTP/1.1 206 Partial Content',
          'content-type: ' + media, 'content-length: ' + part.byteLength, 'etag: "t1"',
          'accept-ranges: bytes', 'repr-digest: ' + sha('sha-256', WHOLE), 'connection: close']
        if (null != range) lines.push('content-range: bytes ' + start + '-' + (BIG - 1) + '/' + BIG)
        socket.write(lines.join('\r\n') + '\r\n\r\n')
        if (null == range) socket.write(part.subarray(0, CUT), () => socket.destroy())
        else socket.end(part)
      })
    })
    await new Promise<void>((resolve) => early.listen(0, '127.0.0.1', resolve))
    earlyBase = 'http://127.0.0.1:' + (early.address() as AddressInfo).port
    flood = createServer((_req, res) => {
      res.writeHead(200, { 'content-type': media, 'content-length': String(CUT) })
      res.end(WHOLE.subarray(0, CUT))
    })
    await new Promise<void>((resolve) => flood.listen(0, '127.0.0.1', resolve))
    floodBase = 'http://127.0.0.1:' + (flood.address() as AddressInfo).port
    // Takes every request whole, and answers those under /late/ after a while.
    slow = Net.createServer((socket: any) => {
      let got: Buffer[] | undefined
      socket.on('error', () => undefined)
      socket.on('data', (data: Buffer) => {
        if (null == got) {
          const way = /^[A-Z]+ (\/late\/\d+)/.exec(data.toString('latin1'))?.[1]
          got = null == way ? [] : sent[way] = []
          null != way && setTimeout(() => socket.end('HTTP/1.1 200 OK\r\n' +
            'content-type: application/json\r\ncontent-length: 2\r\n\r\n{}'), 2000)
        }
        got.push(data)
      })
    })
    await new Promise<void>((resolve) => slow.listen(0, '127.0.0.1', resolve))
    slowBase = 'http://127.0.0.1:' + (slow.address() as AddressInfo).port
  })

  after(async () => {
    console.log('binary: transport ran ' + ran + ' case(s), ' + failed + ' failed')
    for (const server of [early, flood, slow]) {
      server.closeAllConnections?.()
      await new Promise((resolve) => server.close(resolve))
    }
  })

  test('this SDK has a slot to send over the wire', () => {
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
