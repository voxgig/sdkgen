import { test, describe, before, after } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'

import { ProjectNameSDK } from '..'
import { atHome, atPath, credential, signed, signs } from './utility/index'


// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity.

type Answer = { status?: number, type?: string, body?: Buffer | string }

type Arrived = { method: string, url: string, headers: Record<string, any>, body: Buffer }

type CodecCase = {
  name: string
  run: (client: any, net: Net) => Promise<void>
}

type Net = {
  answer: (answer: Answer) => void
  arrived: () => Arrived
  count: () => number
}


const PROBE: any = new (ProjectNameSDK as any)(atPath({ base: 'http://127.0.0.1:1', auth: { active: false } }))
const CONFIG: any = PROBE._rootctx.config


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


// Headers that state a transfer's length, range or condition. A value of a
// test's own there would spoil it, so a point that requires one goes without.
const TRANSFER_HEADERS = ['accept-encoding', 'content-length', 'if-match', 'if-none-match', 'if-range',
  'range']


// The transfer header a call must give to reach an endpoint. The suite has no value for
// one, so it leaves the endpoint out and says so. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
function transferHeader(points: any[], point: any): string | undefined {
  const named = null != point.select?.$action
  const rivals = points.filter((one) => named || null == one.select?.$action)
  const arg = 1 === rivals.length ? undefined : (point.args?.header || [])
    .find((arg: any) => (point.select?.exist || []).includes(arg.name) &&
      TRANSFER_HEADERS.includes(String(arg.orig || arg.name).toLowerCase()))
  return arg && String(arg.orig || arg.name)
}

const LEFT: string[] = []


const WRITES = ['create', 'update', 'patch']
const CODED = ['form', 'multipart', 'raw']

function labelOf(ename: string, opname: string, point: any): string {
  return ename + '.' + opname + (null == point.select?.$action ? '' : ':' + point.select.$action)
}

// The operations that may read a slot, in the order the generator asks them.
const READERS = ['load', 'create', 'update', 'patch', 'remove']

// An endpoint that answers bytes is read through its slot: its plain call is refused.
function answersBytes(point: any): boolean {
  return 'raw' === point.response?.kind && true === point.response.binary
}

function sendsBytes(point: any): boolean {
  return 'raw' === point.body?.kind && true === point.body.binary
}

function readsSlot(ename: string, opname: string, point: any): boolean {
  return answersBytes(point) && opname === slotsOf(ename)[point.select?.$action ?? '']?.op
}

// Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
// sends the body of a write, and reads the answer of a load or a slot.
function coded(): { label: string, driven: boolean }[] {
  const out: { label: string, driven: boolean }[] = []
  for (const ename of Object.keys(CONFIG.entity).sort()) {
    const ops = CONFIG.entity[ename].op || {}
    for (const opname of Object.keys(ops).sort()) {
      for (const point of ops[opname].points || []) {
        const sends = CODED.includes(point.body?.kind)
        const answers = 'raw' === point.response?.kind
        if (sends || answers) {
          out.push({
            label: labelOf(ename, opname, point),
            driven: answersBytes(point) ? readsSlot(ename, opname, point) :
              (sends && WRITES.includes(opname)) || (answers && 'load' === opname),
          })
        }
      }
    }
  }
  return out
}


// What a call on a point needs: a value for each path parameter and each
// field its selector requires (the match), and those with its action (the data).
function needs(point: any): { match: Record<string, string>, data: Record<string, any> } {
  const match: Record<string, string> = {}
  for (const part of point.parts || []) {
    const m = /^\{(.+)\}$/.exec(String(part))
    if (null != m) match[m[1]] = 'p1'
  }
  for (const p of point.args?.params || []) {
    if ('string' === typeof p?.name) match[p.name] = 'p1'
  }
  const left = (point.args?.header || [])
    .filter((arg: any) => TRANSFER_HEADERS.includes(String(arg.orig || arg.name).toLowerCase()))
    .map((arg: any) => arg.name)
  for (const name of point.select?.exist || []) {
    if (!left.includes(name)) match[name] = 'p1'
  }
  const action = point.select?.$action
  return { match, data: { ...match, ...(null == action ? {} : { $action: action }) } }
}


// An entity's slots, as the generator makes them: a raw binary answer is a read
// slot, by its action or '', of the first operation that may read one; a raw
// binary write is one by its action, and an unnamed one only beside an unnamed
// read.
type SlotDef = { name: string, op?: string, read?: any, write: { op: string, point: any }[] }

function slotsOf(ename: string): Record<string, SlotDef> {
  const ops = CONFIG.entity[ename]?.op || {}
  const slots: Record<string, SlotDef> = {}
  for (const op of READERS) {
    for (const point of (ops[op]?.points || []).filter(answersBytes)) {
      const name = point.select?.$action ?? ''
      slots[name] = slots[name] || { name, op, write: [] }
      if (op === slots[name].op && null == transferHeader(ops[op].points, point)) {
        slots[name].read = slots[name].read || point
      }
    }
  }
  for (const op of ['update', 'patch', 'create']) {
    for (const point of ops[op]?.points || []) {
      if ('raw' !== point.body?.kind || true !== point.body.binary) continue
      const name = point.select?.$action ?? ''
      if ('' === name && null == slots['']) continue
      slots[name] = slots[name] || { name, write: [] }
      if (slots[name].write.every((w) => op === w.op)) slots[name].write.push({ op, point })
    }
  }
  return slots
}


function isSlotWrite(ename: string, point: any): boolean {
  return (slotsOf(ename)[point.select?.$action ?? '']?.write || []).some((w) => w.point === point)
}


// The last path argument that every endpoint of a slot asks for, where its operation has
// others: a call without it reaches none of them.
function lackedArg(points: any[], point: any, moves: (point: any) => boolean): string | undefined {
  const names = (one: any) => (one.parts || [])
    .flatMap((part: any) => /^\{(.+)\}$/.exec(String(part))?.[1] ?? [])
  const own = points.filter((one) => moves(one) && point.select?.$action === one.select?.$action)
  return 1 === points.length ? undefined :
    names(point).filter((name: string) => own.every((one) => names(one).includes(name))).pop()
}


function content(name: string): Buffer {
  return Buffer.from('file:' + name + '\u0000ÿ\r\n--', 'latin1')
}


type Expect = { name: string, value?: string, file?: Buffer, filename?: string, type?: string }


// The data a form or multipart point is sent, and the parts it must arrive as.
function plan(client: any, body: any): { data: Record<string, any>, expect: Expect[] } {
  const data: Record<string, any> = {}
  const expect: Expect[] = []
  for (const field of body.fields || []) {
    const name = field.name
    if (true === field.binary) {
      const type = 'form' === body.kind ? undefined : field.media || 'application/octet-stream'
      data[name] = client.binary.bytes(new Uint8Array(content(name)),
        { name: '/local/dir/' + name + '.bin', type })
      expect.push('form' === body.kind ? { name, value: content(name).toString('latin1') } :
        { name, file: content(name), filename: name.split(/[\\/]/).pop() + '.bin', type })
    }
    else if ('deepObject' === field.style) {
      data[name] = true === field.list ? ['a', 'b c'] : { a: 'b c', d: [{ e: ['f'] }] }
      expect.push(...(true === field.list ? [{ name: name + '[]', value: 'a' }, { name: name + '[]', value: 'b c' }] :
        [{ name: name + '[a]', value: 'b c' }, { name: name + '[d][0][e][]', value: 'f' }]))
    }
    else if (true === field.list) {
      data[name] = ['a', 'b c']
      expect.push({ name, value: 'a' }, { name, value: 'b c' })
    }
    else if ('string' === typeof field.join) {
      data[name] = ['a', 'b']
      expect.push({ name, value: 'a' + field.join + 'b' })
    }
    else {
      data[name] = 'v"' + name + '\r\n'
      expect.push({ name, value: 'v"' + name + '\r\n' })
    }
  }
  return { data, expect }
}


function multipart(arrived: Arrived): Expect[] {
  const type = String(arrived.headers['content-type'] || '')
  const boundary = /boundary=([^;]+)/.exec(type)?.[1]
  ok(null != boundary, 'no boundary in ' + type)
  const text = arrived.body.toString('latin1')
  ok(text.endsWith('--' + boundary + '--\r\n'), 'the body does not close')
  const parts: Expect[] = []
  for (const chunk of text.split('--' + boundary).slice(1, -1)) {
    const at = chunk.indexOf('\r\n\r\n')
    const head = chunk.slice(2, at)
    const body = chunk.slice(at + 4, -2)
    const disp = /^Content-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?$/m.exec(head)
    ok(null != disp, 'a part without a disposition: ' + JSON.stringify(head))
    const ctype = /^Content-Type: (.*)$/m.exec(head)?.[1]
    parts.push(null == disp![2] ? { name: disp![1], value: body } :
      { name: disp![1], file: Buffer.from(body, 'latin1'), filename: disp![2], type: ctype })
  }
  return parts
}


// Form pairs, each value its bytes as latin1.
function formPairs(arrived: Arrived): Expect[] {
  const bytes = (text: string) => Buffer.from(text.replace(/\+/g, ' ')
    .replace(/%([0-9a-f]{2})/gi, (_m, hex) => String.fromCharCode(parseInt(hex, 16))), 'latin1')
  return arrived.body.toString('latin1').split('&').filter((pair) => '' !== pair).map((pair) => {
    const at = (pair + '=').indexOf('=')
    return { name: bytes(pair.slice(0, at)).toString('utf8'), value: bytes(pair.slice(at + 1)).toString('latin1') }
  })
}


function decoded(parts: Expect[]): any[] {
  return parts.map((p) => null == p.file ? { name: p.name, value: p.value } :
    { name: p.name, file: p.file.toString('latin1'), filename: p.filename, type: p.type })
}


function arrivedAs(body: any, arrived: Arrived, expect: Expect[]): void {
  if ('form' === body.kind) {
    strictEqual(arrived.headers['content-type'], body.media)
    deepStrictEqual(formPairs(arrived).filter((g) => expect.some((e) => e.name === g.name)), expect)
  }
  else {
    deepStrictEqual(decoded(multipart(arrived))
      .filter((g) => expect.some((e) => e.name === g.name)), decoded(expect))
  }
}


type Filled = { data: Record<string, any>, check: (arrived: Arrived) => void }

// What a slot's read is given for its body beside what `needs` holds, and the check of what
// arrives: a value for each part it declares, its bytes or text, or one name of JSON.
function filled(client: any, opname: string, point: any, label: string): Filled {
  const { body } = point
  if ('form' === body?.kind || 'multipart' === body?.kind) {
    const { data, expect } = plan(client, body)
    return { data, check: (arrived) => arrivedAs(body, arrived, expect) }
  }
  if ('raw' === body?.kind) {
    const text = 'text "' + label + '"\n'
    return {
      data: { $body: true === body.binary ?
        client.binary.bytes(new Uint8Array(content(label)), { type: body.media }) : text },
      check: (arrived) => {
        deepStrictEqual(arrived.body, true === body.binary ? content(label) : Buffer.from(text))
        strictEqual(arrived.headers['content-type'], body.media)
      },
    }
  }
  if ('none' === body?.kind || !WRITES.includes(opname) || '`reqdata`' !== point.transform?.req) {
    return { data: {}, check: (arrived) => { 'none' === body?.kind && strictEqual(arrived.body.length, 0) } }
  }
  return { data: { codec_note: 'v"' + label }, check: (arrived) =>
    strictEqual(JSON.parse(arrived.body.toString('utf8')).codec_note, 'v"' + label) }
}


function cases(): CodecCase[] {
  const out: CodecCase[] = []
  const acc = accessors(PROBE)

  for (const ename of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[ename]
    if (null == accessor) continue
    const ops = CONFIG.entity[ename].op || {}

    for (const opname of Object.keys(ops).sort()) {
      for (const point of ops[opname].points || []) {
        const label = labelOf(ename, opname, point)
        const rb = point.body
        const rs = point.response

        const header = transferHeader(ops[opname].points, point)
        if (null != header) {
          if (CODED.includes(rb?.kind) || 'raw' === rs?.kind) {
            LEFT.push(label)
            console.log('codec: ' + label + ' left out, its endpoint requires ' + header)
          }
          continue
        }

        const action = point.select?.$action
        const made = 'load' !== opname && answersBytes(point)
        if (made && !readsSlot(ename, opname, point)) continue

        if (made) {
          out.push({
            name: label + ' sends what the match holds, and reads its answer through a slot',
            run: async (client, net) => {
              const { match, data } = needs(point)
              const given = filled(client, opname, point, label)
              const ent = client[accessor]()
              ent.match({ ...match, ...given.data })
              net.answer({ type: rs.media, body: content(label) })
              deepStrictEqual(Buffer.from(await ent.binary(action).bytes()), content(label))
              given.check(net.arrived())
              let refused: any
              try { await ent[opname]({ ...data, ...filled(client, opname, point, label).data }) }
              catch (err) { refused = err }
              strictEqual(refused?.code, 'binary_sink_required')
              strictEqual(net.count(), 1)
            },
          })
        }

        if (!made && ('form' === rb?.kind || 'multipart' === rb?.kind) && WRITES.includes(opname)) {
          out.push({
            name: label + ' sends a ' + rb.kind + ' body',
            run: async (client, net) => {
              const { data, expect } = plan(client, rb)
              net.answer({ type: 'application/json', body: JSON.stringify({ id: 'p1' }) })
              await client[accessor]()[opname]({ ...needs(point).data, ...data })
              arrivedAs(rb, net.arrived(), expect)
            },
          })
        }

        // An upload session's append is its driver's, not a slot. A raw binary
        // body that is no slot is the operation's own, sent as `$body`.
        const slot = sendsBytes(point) && isSlotWrite(ename, point)
        if ('raw' === rb?.kind && WRITES.includes(opname) && (!made || slot) &&
          'function' !== typeof PROBE[accessor]().send) {
          out.push({
            name: label + ' sends a raw ' + (true === rb.binary ? 'binary' : 'text') + ' body' +
              (true === rb.binary && !slot ? ' through its operation' : ''),
            run: async (client, net) => {
              net.answer({ type: 'application/json', body: JSON.stringify({ id: 'p1' }) })
              const { match, data } = needs(point)
              const ent = client[accessor]()
              ent.data(match)
              ent.match(match)
              if (slot) {
                const got = await ent.binary(action).put(client.binary.bytes(
                  new Uint8Array(content(label)), { type: rb.media }))
                strictEqual(got, ent)
                deepStrictEqual(net.arrived().body, content(label))
              }
              else if (true === rb.binary) {
                const got = await ent[opname]({ ...data, $body: client.binary.bytes(
                  new Uint8Array(content(label)), { type: rb.media }) })
                strictEqual(got, ent)
                deepStrictEqual(net.arrived().body, content(label))
              }
              else {
                await ent[opname]({ ...data, $body: 'text "' + label + '"\n' })
                strictEqual(net.arrived().body.toString('utf8'), 'text "' + label + '"\n')
              }
              strictEqual(net.arrived().headers['content-type'], rb.media)
            },
          })
        }

        if ('raw' === rb?.kind && WRITES.includes(opname)) {
          out.push({
            name: label + ' refuses a bare stream past limit.buffer, read no further',
            run: async (client, net) => {
              const small = new (ProjectNameSDK as any)(atPath({
                base: atHome(client.options()).base, auth: { active: false }, limit: { buffer: 1024 } }))
              let pulled = 0
              const stream = (async function* () {
                for (let i = 0; i < 64; i++) { pulled++; yield new Uint8Array(512) }
              })()
              const { match, data } = needs(point)
              const ent = small[accessor]()
              ent.data(match)
              ent.match(match)
              const send = ($body: any): Promise<any> => {
                if (!made) return ent[opname]({ ...data, $body })
                ent.match({ ...match, $body })
                return ent.binary(action).bytes()
              }
              let refused: any
              try { await send(stream) }
              catch (err) { refused = err }
              strictEqual(refused?.code, 'binary_too_large')
              ok(/client\.binary\.stream\(/.test(refused.message), refused.message)
              ok(pulled <= 4, 'the stream was read on to chunk ' + pulled)
              try { net.arrived(); ok(false, 'the body was sent') } catch (e: any) { ok(/nothing arrived/.test(e.message)) }

              net.answer(made ? { type: rs.media, body: content(label) } :
                { type: 'application/json', body: JSON.stringify({ id: 'p1' }) })
              await send((async function* () { yield new Uint8Array(1024) })())
              strictEqual(net.arrived().body.length, 1024)
            },
          })
        }

        const lacked = {
          read: answersBytes(point) ? lackedArg(ops[opname].points, point, answersBytes) : undefined,
          write: slot && 'function' !== typeof PROBE[accessor]().send ?
            lackedArg(ops[opname].points, point, sendsBytes) : undefined,
        }
        for (const [way, name] of Object.entries(lacked).filter(([, name]) => null != name) as [string, string][]) {
          out.push({
            name: label + ' names the path argument that a ' + way + ' of its slot lacks, and asks for nothing',
            run: async (client, net) => {
              const { [name]: _left, ...match } = needs(point).match
              const ent = client[accessor]()
              ent.match(match)
              const handle = ent.binary(action)
              let refused: any
              try {
                await ('read' === way ? handle.bytes() : handle.put(client.binary.bytes(
                  new Uint8Array(content(label)), { type: rb.media })))
              }
              catch (err) { refused = err }
              strictEqual(refused?.code, 'point_no_match')
              ok(refused.message.includes(name), refused.message)
              strictEqual(net.count(), 0)
            },
          })
        }

        if ('raw' === rs?.kind && 'load' === opname) {
          out.push({
            name: label + ' reads a raw ' + (true === rs.binary ? 'binary' : 'text') + ' body',
            run: async (client, net) => {
              const { match, data } = needs(point)
              const ent = client[accessor]()
              ent.data(match)
              ent.match(match)
              if (true === rs.binary) {
                net.answer({ type: rs.media, body: content(label) })
                const bytes = await ent.binary(action).bytes()
                deepStrictEqual(Buffer.from(bytes), content(label))
                let refused: any
                try { await ent.load(data) }
                catch (err) { refused = err }
                strictEqual(refused?.code, 'binary_sink_required')
              }
              else {
                net.answer({ type: rs.media, body: 'café ' + label })
                const explain: any = {}
                const got = await ent.load(data, { explain })
                strictEqual(got, ent)
                strictEqual(ent.data().$body, 'café ' + label)
                strictEqual(explain.result.text, 'café ' + label)
              }
            },
          })
        }
      }
    }
  }
  return out.concat(storeCases(acc))
}


// The slots of an entity that answer bytes, by name, and the write points of
// any binary field, so the test feature's byte store is driven offline.
function storeCases(acc: Record<string, string>): CodecCase[] {
  const out: CodecCase[] = []
  for (const ename of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[ename]
    if (null == accessor) continue
    const ops = CONFIG.entity[ename].op || {}
    const reads: Record<string, any> = {}
    for (const def of Object.values(slotsOf(ename))) {
      if (null != def.read) reads[def.name] = def.read
    }

    if (0 < Object.keys(reads).length) {
      out.push({
        name: ename + ': data() refuses a binary source, and keeps the record it had',
        run: async (client: any) => {
          const ent = client[accessor]()
          ent.data({ title: 'kept' })
          let refused: any
          try { ent.data({ title: 'lost', meta: { file: client.binary.bytes('x') } }) }
          catch (err) { refused = err }
          strictEqual(refused?.code, 'binary_source_refused')
          ok(refused.message.includes('meta.file'), refused.message)
          deepStrictEqual(ent.data(), { title: 'kept' })
        },
      })
    }

    const offline = (point: any) => {
      const id = needs(point).match
      const client = (ProjectNameSDK as any).test({ entity: { [ename]: { p1: { ...id } } } })
      const ent = client[accessor]()
      ent.data(id)
      ent.match(id)
      return { client, ent }
    }

    for (const [slot, point] of Object.entries(reads)) {
      out.push({
        name: ename + ': slot "' + slot + '" never written answers 404, and a seeded one its bytes',
        run: async () => {
          const { ent } = offline(point)
          let missing: any
          try { await ent.binary(slot || undefined).bytes() }
          catch (err) { missing = err }
          strictEqual(missing?.status, 404)

          const seeded = (ProjectNameSDK as any).test({
            entity: { [ename]: { p1: needs(point).match } },
            binary: { [ename]: { p1: { [slot || '$body']: { data: 'seed\u0000' + slot,
              type: point.response.media } } } },
          })[accessor]()
          seeded.data(needs(point).match)
          seeded.match(needs(point).match)
          deepStrictEqual(Buffer.from(await seeded.binary(slot || undefined).bytes()),
            Buffer.from('seed\u0000' + slot))
        },
      })
    }

    for (const opname of ['create', 'update', 'patch']) {
      for (const point of ops[opname]?.points || []) {
        if (null != transferHeader(ops[opname].points, point)) continue
        const rb = point.body
        const slot = point.select?.$action ?? ''
        if (isSlotWrite(ename, point) && null != reads[slot]) {
          out.push({
            name: ename + '.' + opname + ': slot "' + slot + '" round-trips offline, outside the record',
            run: async () => {
              const { client, ent } = offline(point)
              ent.match({ ...needs(reads[slot]).match, ...needs(point).match })
              const bytes = content('offline ' + slot)
              const got = await ent.binary(slot || undefined).put(
                client.binary.bytes(new Uint8Array(bytes), { type: rb.media }))
              strictEqual(got, ent)
              deepStrictEqual(Buffer.from(await ent.binary(slot || undefined).bytes()), bytes)
              ok(!JSON.stringify(ent.data()).includes('offline'), 'the bytes reached the record')
              const store = client._features.find((f: any) => 'test' === f.name).slots()
              deepStrictEqual(Object.keys(store[ename].p1[slot]).sort(), ['etag', 'size', 'type'])
              strictEqual(store[ename].p1[slot].size, bytes.length)
            },
          })
        }
        // A raw binary body that is no slot is the operation's own: in test
        // mode it answers as declared, a record or text, and no bytes are kept.
        if ('raw' === rb?.kind && true === rb.binary && null == slotsOf(ename)[slot] &&
          'function' !== typeof PROBE[accessor]().send) {
          out.push({
            name: ename + '.' + opname + ': a plain raw binary body answers a record offline',
            run: async () => {
              const { match, data } = needs(point)
              const client = (ProjectNameSDK as any).test({ entity: { [ename]: { p1: { ...match } } } })
              const ent = client[accessor]()
              if ('create' !== opname) {
                ent.data(match)
                ent.match(match)
              }
              const bytes = content('plain ' + opname)
              const got = await ent[opname]({ ...data, $body: client.binary.bytes(
                new Uint8Array(bytes), { type: rb.media }) })
              strictEqual(got, ent)
              const record = ent.data()
              ok(null != record && 'object' === typeof record, 'no record was answered')
              ok('raw' === point.response?.kind || null != record.id, 'the record has no id: ' + JSON.stringify(record))
              ok(!JSON.stringify(record).includes('plain '), 'the bytes reached the record')
              const store = client._features.find((f: any) => 'test' === f.name).slots()
              deepStrictEqual(store[ename] ?? {}, {})
            },
          })
        }
        if ('multipart' === rb?.kind && 'create' === opname && !answersBytes(point)) {
          for (const field of (rb.fields || []).filter((f: any) => true === f.binary)) {
            if (null == reads[field.name]) continue
            out.push({
              name: ename + '.create: multipart field "' + field.name + '" fills its slot offline',
              run: async () => {
                const client = (ProjectNameSDK as any).test({ entity: { [ename]: {} } })
                const bytes = content('part ' + field.name)
                const ent = client[accessor]()
                await ent.create({ ...needs(point).data,
                  [field.name]: client.binary.bytes(new Uint8Array(bytes), { type: field.media }) })
                ok(!JSON.stringify(ent.data()).includes('part '), 'the bytes reached the record')
                const made = ent.data()
                ent.match(Object.fromEntries(Object.keys(needs(reads[field.name]).match)
                  .map((name) => [name, made[name] ?? made.id])))
                deepStrictEqual(Buffer.from(await ent.binary(field.name).bytes()), bytes)
              },
            })
          }
        }
      }
    }
  }
  return out
}


describe('codec', () => {
  const CASES = cases()
  let server: any
  let base = ''
  let answer: Answer = {}
  const arrivals: Arrived[] = []
  let ran = 0
  let failed = 0

  const net: Net = {
    answer: (a) => { answer = a },
    arrived: () => {
      ok(0 < arrivals.length, 'nothing arrived')
      return arrivals[arrivals.length - 1]
    },
    count: () => arrivals.length,
  }

  before(async () => {
    server = createServer((req, res) => {
      const chunks: Buffer[] = []
      req.on('data', (c: Buffer) => chunks.push(c))
      req.on('end', () => {
        arrivals.push({ method: String(req.method), url: String(req.url), headers: req.headers,
          body: Buffer.concat(chunks) })
        const body = null == answer.body ? '' : answer.body
        res.writeHead(answer.status || 200, {
          'content-type': answer.type || 'application/json',
          'content-length': Buffer.byteLength(body),
        })
        res.end(body)
      })
    })
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
    base = 'http://127.0.0.1:' + (server.address() as AddressInfo).port
  })

  after(async () => {
    console.log('codec: ran ' + ran + ' case(s), ' + failed + ' failed')
    await new Promise((resolve) => server.close(resolve))
  })

  test('this SDK has a point to drive', (t: any) => {
    const points = coded()
    ok(0 < points.length, 'no form, multipart or raw point was found')
    deepStrictEqual(points.filter((it) => it.driven && !LEFT.includes(it.label) &&
      !CASES.some((kase) => kase.name.startsWith(it.label + ' '))).map((it) => it.label), [],
      'no case drives these')
    if (!points.some((it) => it.driven)) {
      t.skip('the suite sends what a write sends and reads what a load or a slot reads, so it drives none of ' +
        points.map((it) => it.label).join(', '))
    }
  })

  for (const kase of CASES) {
    test(kase.name, async () => {
      ran++
      arrivals.length = 0
      answer = {}
      try {
        await kase.run(new (ProjectNameSDK as any)(atPath({ base, auth: { active: false } })), net)
      }
      catch (err) {
        failed++
        throw err
      }
    })
  }
})


type Way = 'read' | 'send' | 'write'

type OriginSlot = {
  accessor: string, slot: string, point: any, way: Way, hop: number, data: (client: any) => any
}

// The raw binary slots, read and written, that another origin can be tried with. A read
// that sends data is tried by a 303, which drops its body, and by a 307, which keeps it.
function originSlots(): OriginSlot[] {
  const slots: OriginSlot[] = []
  const acc = accessors(PROBE)
  for (const ename of Object.keys(CONFIG.entity).sort()) {
    if (null == acc[ename] || 'function' === typeof PROBE[acc[ename]]().send) continue
    const ops = CONFIG.entity[ename].op || {}
    for (const opname of ['load', 'update', 'patch', 'create', 'remove']) {
      for (const point of ops[opname]?.points || []) {
        if (null != transferHeader(ops[opname].points, point)) continue
        const slot = { accessor: acc[ename], slot: point.select?.$action ?? '', point,
          data: (client: any) => 'load' === opname ? {} : filled(client, opname, point, 'origin').data }
        if (readsSlot(ename, opname, point)) {
          slots.push({ ...slot, way: 'read', hop: 'load' === opname ? 302 : 303 })
          if (0 < Object.keys(slot.data(PROBE)).length) slots.push({ ...slot, way: 'send', hop: 307 })
        }
        if ('load' !== opname && isSlotWrite(ename, point)) {
          slots.push({ ...slot, way: 'write', hop: 307 })
        }
      }
    }
  }
  return slots
}


// A slot's transfer and other origins, through the client's own handle: the
// API redirects, a second origin records what reaches it. A download follows
// bare of every credential, an upload is refused, and the Location's query
// never reaches a diagnostic.
const ORIGINS = originSlots()
const ORIGINS_LACK = [
  ORIGINS.some((s) => 'read' === s.way) ? '' : 'no read slot to follow',
  ORIGINS.some((s) => 'write' === s.way) ? '' : 'no write slot to refuse',
].filter((lack) => '' !== lack)
if (0 === ORIGINS.length) {
  console.log('binary: origins skipped, this SDK declares no binary slot')
  console.log('binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)')
}
else if (0 < ORIGINS_LACK.length) {
  console.log('binary: origins has ' + ORIGINS_LACK.join(' and '))
}

describe('binary: origins', {
  skip: 0 === ORIGINS.length ? 'this SDK declares no binary slot' : false,
}, () => {
  const slots = ORIGINS
  const SECRET = 'ORIGIN-SECRET-w2e3r4t5'
  const CAPABILITY = 'CAPSIG-q1w2e3r4t5'
  // Where this SDK carries it, retry is on: it repeats no refusal.
  const retry = null == CONFIG.feature?.retry ? {} : { retry: { active: true, delay: { min: 1 } } }
  const tally = { refused: 0, followed: 0, leaked: 0 }
  const arrived: { where: string, method: string, url: string, headers: any, size: number }[] = []
  let api: any
  let other: any
  let apibase = ''
  let otherbase = ''

  function listener(where: string) {
    return createServer((req, res) => {
      let size = 0
      req.on('data', (chunk) => { size += chunk.length })
      req.on('end', () => {
        arrived.push({ where, method: String(req.method), url: String(req.url), headers: req.headers, size })
        if ('other' === where) {
          res.writeHead(200, { 'content-type': String(req.headers['x-want'] || 'application/octet-stream'),
            connection: 'close' })
          res.end('GET' === req.method ? 'FAR-BYTES' : '{}')
          return
        }
        res.writeHead(Number(req.headers['x-hop']), {
          location: otherbase + '/far?sig=' + CAPABILITY, connection: 'close',
        })
        res.end()
      })
    })
  }

  before(async () => {
    api = listener('api')
    other = listener('other')
    await new Promise<void>((resolve) => api.listen(0, '127.0.0.1', resolve))
    await new Promise<void>((resolve) => other.listen(0, '127.0.0.1', resolve))
    apibase = 'http://127.0.0.1:' + (api.address() as AddressInfo).port
    otherbase = 'http://localhost:' + (other.address() as AddressInfo).port
  })

  after(async () => {
    console.log('binary: origins refused ' + tally.refused + ' redirect(s), followed ' +
      tally.followed + ', leaked ' + tally.leaked + ' credential(s)')
    await new Promise((resolve) => api.close(resolve))
    await new Promise((resolve) => other.close(resolve))
  })

  // The credential where a listener may see it: where this API's own auth
  // puts it (a header, a Basic pair, a cookie, the query), or in the header
  // these cases set, which is all an API declaring no auth carries.
  function carries(a: { url: string, headers: any }): boolean {
    const basic = /^basic\s+(\S+)/i.exec(String(a.headers.authorization ?? ''))
    return JSON.stringify(a.headers).includes(SECRET) || a.url.includes(SECRET) ||
      (null != basic && Buffer.from(basic[1], 'base64').toString().includes(SECRET))
  }

  function bare() {
    ok(arrived.some((a) => 'api' === a.where && carries(a)),
      'the API itself was not sent the credential')
    for (const a of arrived.filter((a) => 'other' === a.where)) {
      if (carries(a)) tally.leaked++
    }
    strictEqual(tally.leaked, 0, 'a credential reached another origin')
  }

  test('this SDK has a slot to send to another origin', () => {
    ok(0 < slots.length, 'no binary slot was found')
  })

  const RULES: Record<Way, string> = {
    read: 'a download follows to another origin, bare',
    send: 'the data of a read never follows to another origin',
    write: 'an upload never follows to another origin',
  }

  for (const { accessor, slot, point, way, hop, data } of slots) {
    test(accessor + ' slot "' + slot + '": ' + RULES[way], async () => {
      arrived.length = 0
      const want = 'write' === way ? 'application/json' : point.response.media
      const opts = { base: apibase, ...credential(SECRET, SECRET), clean: { values: [SECRET] },
        headers: { authorization: 'Bearer ' + SECRET, 'x-want': want, 'x-hop': String(hop) }, feature: retry }
      // A signer refuses a form it cannot hash, so there the header is the credential.
      const client = new (ProjectNameSDK as any)(atPath('multipart' === point.body?.kind && signs(opts) ?
        { ...opts, auth: { active: false } } : signed(opts)))
      const { match } = needs(point)
      const ent = client[accessor]()
      ent.data(match)
      ent.match('write' === way ? match : { ...match, ...data(client) })
      const handle = ent.binary(slot || undefined)
      const explain: any = {}
      if ('read' === way) {
        deepStrictEqual(Buffer.from(await handle.bytes(undefined, { explain })).toString(), 'FAR-BYTES')
        deepStrictEqual(arrived.map((a) => a.where), ['api', 'other'])
        deepStrictEqual([arrived[1].method, arrived[1].size], ['GET', 0])
        bare()
        tally.followed++
      }
      else {
        let refused: any
        try {
          await ('send' === way ? handle.bytes(undefined, { explain }) : handle.put(
            client.binary.bytes('UP', { type: point.body.media }), undefined, { explain }))
        }
        catch (err) { refused = err }
        strictEqual(refused?.code, 'binary_redirect_refused')
        deepStrictEqual(arrived.map((a) => a.where), ['api'])
        ok(null != explain.fetchdef && null != explain.err, 'the explain record is empty')
        ok(!JSON.stringify({ refused, message: refused.message, explain }).includes(CAPABILITY),
          'the Location reached a diagnostic')
        tally.refused++
      }
    })
  }
})


// The core read, without the binary feature, holds a file to the feature's
// rules: the bytes as stored, a declared type, the whole declared length.
describe('codec: core read', () => {
  const acc = accessors(PROBE)
  const reads: { accessor: string, point: any, op?: string }[] = []
  for (const ename of Object.keys(CONFIG.entity).sort()) {
    if (null == acc[ename] || 'function' === typeof PROBE[acc[ename]]().send) continue
    for (const def of Object.values(slotsOf(ename))) {
      if (null != def.read) reads.push({ accessor: acc[ename], point: def.read, op: def.op })
    }
  }
  const read = reads.find((it) => 'load' === it.op) ?? reads[0]
  const FILE = Buffer.from('CORE-' + 'c'.repeat(95))

  const core = (status: number, headers: Record<string, string>, body: any) => {
    const sent: any[] = []
    const client = new (ProjectNameSDK as any)(atPath({ base: 'http://api.test', auth: { active: false }, system: {
      fetch: async (_url: string, def: any) => {
        sent.push(def.headers)
        return new Response(body, { status, headers })
      },
    } }))
    const ent = client[read.accessor]()
    ent.data(needs(read.point).match)
    ent.match(needs(read.point).match)
    return { sent, handle: ent.binary(read.point.select?.$action) }
  }

  const refusal = async (what: Promise<any>) => {
    try {
      await what
    }
    catch (err: any) {
      return err
    }
    throw new Error('expected a refusal')
  }

  test('H31: the core read refuses a coded answer, another type and a short body', async (t) => {
    if (null == read) return t.skip('this SDK has no binary read')
    const media = String(read.point.response.media)
    const typed = { 'content-type': media, 'content-length': String(FILE.byteLength) }

    const whole = core(200, { ...typed, 'content-encoding': 'identity, IDENTITY' }, FILE)
    deepStrictEqual(Buffer.from(await whole.handle.bytes()), FILE)
    const asked = Object.entries(whole.sent[0] || {})
      .filter(([name]) => 'accept-encoding' === name.toLowerCase()).map(([, value]) => value)
    deepStrictEqual(asked, ['identity'])

    const coded = await refusal(core(200, { ...typed, 'content-encoding': 'gzip' }, FILE).handle.bytes())
    strictEqual(coded.code, 'binary_type_unexpected', coded.message)
    ok(coded.message.includes('content-encoding gzip'), coded.message)

    const other = await refusal(core(200, { 'content-type': 'text/html' }, '<b>x').handle.bytes())
    strictEqual(other.code, 'binary_type_unexpected', other.message)

    const short = await refusal(core(200, { ...typed, 'content-length': '200' }, FILE).handle.bytes())
    strictEqual(short.code, 'binary_truncated', short.message)
    ok(short.message.includes('100 of the 200 bytes'), short.message)

    const broken = new ReadableStream({
      start(c) { c.enqueue(new Uint8Array(FILE.subarray(0, 40))) },
      pull(c) { c.error(new Error('socket hang up')) },
    })
    const failed = await refusal(core(200, typed, broken).handle.bytes())
    strictEqual(failed.code, 'binary_truncated', failed.message)
    ok(!failed.message.includes('socket hang up'), failed.message)
  })
})
