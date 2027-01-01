import { test, describe, before, after } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import type { AddressInfo } from 'node:net'
import { createHash } from 'node:crypto'
import Fs from 'node:fs'
import Path from 'node:path'
import { isDeepStrictEqual } from 'node:util'

import { ProjectNameSDK } from '../../..'
import { atPath } from '../../utility/index'
import {
  accessors, carries, client, CONFIG, counting, credentialed, featured, has, inFuture, kept, lacking, listen, needs,
  place, PROBE, probing, quoted, refused, signature, strange, tmpdir, turnedOn, unretried,
} from './BinarySupport'
import type { Arrived, Said } from './BinarySupport'


// Every entity whose upload goes in parts, against a listener for the API and one
// for the storage that the links of parts are at. The API keeps what it is sent,
// and each value that a request states of its bytes is held against them.

type Ref = { entity: string, accessor: string }

// A part that the API has: what the completion is to list for it, and the record of it.
type Part = { offset: number, bytes: Buffer, entry: any, record: any, values: Record<string, string> }

type Upload = { id: string, record: any, parts: Part[], made?: Buffer, gone: boolean }

type Asked = { role: string, args: Record<string, any>, req: Arrived }

type Plan = {
  // What the record of an upload holds beside what the model needs, by who answers it.
  record?: (role: string) => any
  // What the API says to its nth request for one operation, and the storage to its
  // nth, in place of the usual answer, which each can give as well.
  api?: (role: string, n: number, usual: () => Said, req: Arrived) => Said | undefined
  far?: (n: number, usual: () => Said, req: Arrived) => Said | undefined
  // How many records a page of the API's own list of parts holds.
  page?: number
  // Which part is answered without what the completion lists of it.
  bare?: number
  // What the answer to each part holds besides, and how the API's own list spells a record of one.
  beside?: any
  spelt?: (record: any) => any
}


const PART = 1000
const SIZE = 2600
// No run of these bytes comes twice, so that a part says itself where it stands.
const FILE = Buffer.concat(Array.from({ length: 90 }, (_v, i) =>
  createHash('sha256').update('block ' + i).digest())).subarray(0, SIZE)

const HASHES = ['md5', 'sha1', 'sha256', 'sha512']
// Whether the API's own signature holds a hash of the body. A form is sent as a
// stream, which such a signer refuses.
const SIGNER: any = CONFIG.schemes?.[0]?.hmac ?? {}
const SIGNS = [SIGNER.sign, SIGNER.value].some((part) => String(part).includes('bodyhash'))
const VALUES = ['number', 'offset', 'size', 'range', ...HASHES, ...HASHES.map((name) => name + ':hex')]

// What the operation that completes an upload answers, where it is another entity's.
const MADE = { title: 'finished' }

const UPLOADS: Ref[] = Object.entries(accessors(PROBE)).map(([entity, accessor]) => ({ entity, accessor }))
  .filter(({ entity }) => 'parts' === CONFIG.entity[entity].session?.dialect &&
    'function' === typeof PROBE[accessors(PROBE)[entity]]().send)
  .sort((a, b) => a.entity < b.entity ? -1 : 1)

const OFF = 0 === UPLOADS.length && 'this SDK declares no upload in parts'


let api: any
let storage: any
let base = ''
let far = ''
let current: Ref = UPLOADS[0]
let plan: Plan = {}
// The file that a case sends, and the size of its parts.
let file = FILE
let cut = PART
// How many parts the API was asked to take, each by a link of its own where it has them.
let taken = 0
const uploads: Upload[] = []
const places: Map<string, { upload: Upload, args: Record<string, any>, record: any }> = new Map()
const asked: Asked[] = []
const gets: Arrived[] = []
// What a request stated that does not hold.
const wrong: string[] = []


const facts = (): any => CONFIG.entity[current.entity].session
const keyOf = (entity = current.entity) => {
  const { name = 'id', field = name } = CONFIG.entity[entity].id ?? {}
  return { name, field }
}
const pointsOf = ({ entity, op, action }: any): any[] =>
  (CONFIG.entity[entity ?? current.entity]?.op?.[op]?.points ?? [])
    .filter((point: any) => (action ?? '') === (point.select?.$action ?? ''))
const textsOf = (item: any): string[] => 'string' === typeof item ? [item] : Object.values(item ?? {})
const operations = (): any[] => ['part', 'complete', 'abort', 'held'].map((role) => facts()[role])
  .filter((op) => null != op)
const completes = () => null != facts().complete
const lists = () => null != facts().complete?.list
const holds = () => null != facts().held
const linked = () => 'link' === facts().part.bytes.kind
const formed = () => 'form' === facts().part.bytes.kind
const stated = () => [facts().part.fields, facts().complete?.item, facts().complete?.fields].flatMap(textsOf)
const hashed = () => stated().some((text) => HASHES.some((name) => text.includes('{' + name)))
const ranged = () => stated().some((text) => text.includes('{range}'))
// The plugins that an upload goes by.
const needed = (): string[] => ['session-parts', ...(hashed() ? ['digest'] : []), ...(linked() ? ['indirect'] : [])]
const valueAt = (from: any, path: string) => path.split('.').reduce((at, name) => at?.[name], from)

// An expression for a text in which each name in braces stands for some text.
const matching = (text: string, names: string[], each: string): string =>
  text.split(/(\{[^{}]+\})/).map((part) => part.startsWith('{') ?
    (names.push(part.slice(1, -1)), each) : part.replace(/\W/g, '\\$&')).join('')


// The members of a form, each file as its bytes.
function formOf(body: Buffer, type: string): Record<string, any> {
  const mark = '--' + /boundary="?([^";]+)/.exec(type)![1]
  const out: Record<string, any> = {}
  for (let at = body.indexOf(mark); 0 <= at;) {
    const from = body.indexOf('\r\n\r\n', at)
    const to = body.indexOf('\r\n' + mark, from)
    if (from < 0 || to < 0) break
    const head = String(body.subarray(at, from))
    const held = body.subarray(from + 4, to)
    const name = / name="([^"]*)"/.exec(head)![1]
    out[name] = name === facts().part.bytes.field ? held : String(held)
    at = to + 2
  }
  return out
}


// What a request gives an endpoint that it is for, by the model's names.
function given(req: Arrived, point: any): Record<string, any> | undefined {
  const { pathname, searchParams } = new URL(req.url, 'http://api.invalid')
  const names: string[] = []
  const path = (point.parts ?? []).map((part: any) => matching(String(part), names, '([^/]+)')).join('/')
  const m = new RegExp('^/' + path + '$').exec(pathname)
  if (null == m || req.method !== point.method) return undefined
  const type = String(req.headers['content-type'])
  const { query = [], header = [] } = point.args ?? {}
  return Object.fromEntries([
    ...Object.entries(0 === req.body.byteLength ? {} : type.startsWith('application/json') ?
      JSON.parse(String(req.body)) : type.startsWith('multipart/') ? formOf(req.body, type) : {}),
    ...names.map((name, i) => [name, decodeURIComponent(m[i + 1])]),
    ...query.map((arg: any) => [arg.name, searchParams.get(arg.orig ?? arg.name)]),
    ...header.map((arg: any) => [arg.name, req.headers[String(arg.orig ?? arg.name).toLowerCase()]]),
  ].filter(([, value]) => null != value))
}


// The values in braces that a request's arguments hold.
function statedIn(op: any, args: Record<string, any>): Record<string, string> {
  return Object.fromEntries(Object.entries<string>(op.fields ?? {}).flatMap(([name, text]) => {
    const names: string[] = []
    const m = new RegExp('^' + matching(text, names, '(.*)') + '$').exec(String(args[name]))
    return names.map((one, i) => [one, m?.[i + 1] ?? 'none in ' + args[name]])
  }))
}

function valueOf(name: string, bytes: Buffer, offset: number): any {
  const [alg, form] = name.split(':')
  const size = bytes.byteLength
  return ({
    number: (facts().part.first ?? 1) + Math.ceil(offset / cut), offset, size,
    range: 'bytes ' + offset + '-' + (offset + size - 1) + '/' + file.byteLength,
  } as any)[name] ?? createHash(alg).update(bytes).digest('hex' === form ? 'hex' : 'base64')
}

// Holds what a request states against the bytes that it is of.
function check(values: Record<string, string>, bytes: Buffer, offset: number): void {
  for (const [name, text] of Object.entries(values)) {
    const value = String(valueOf(name, bytes, offset))
    if (text !== value) wrong.push(name + ' is ' + value + ', not ' + text)
  }
}


const json = (body: any, headers: any = {}, status = 200): Said =>
  ({ status, headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify(body) })
const fail = (status: number, headers?: any): Said => json({ reason: 'not now' }, headers, status)

// A record as the endpoint answers it: where its response transform takes it from.
const answered = (point: any, record: any, headers?: any): Said => {
  const at = /^`body\.(.+)`$/.exec(point.transform?.res)?.[1]
  const body: any = null == at ? record : {}
  if (null != at) place(body, at, record)
  return json(body, headers)
}

// The headers of an answer that the completion is to list a value of.
const tags = (n: number) => n === plan.bare ? {} : Object.fromEntries(textsOf(facts().complete?.item)
  .filter((path) => path.startsWith('header:')).map((path) => [path.slice(7), '"tag-' + n + '"']))

// The paths of the session's record that its operations take values from.
const paths = () => operations().flatMap((op) => textsOf(op.fields))
  .filter((path) => !path.includes('{') && path !== keyOf().field)


// The record of an upload: what each path that the model names is to hold.
function recordOf(id: string, role: string): any {
  const { size } = facts()
  const record: any = { [keyOf().field]: id }
  paths().forEach((path) => place(record, path, id + '-' + path.replace(/\W/g, '-')))
  if ('string' === typeof size?.part) place(record, size.part, cut)
  if ('string' === typeof size?.total) place(record, size.total, file.byteLength)
  return JSON.parse(JSON.stringify({ ...record, ...plan.record?.(role) }))
}


// Takes the bytes of a part, whose answer is `record` with `headers`.
function take(upload: Upload, args: Record<string, any>, bytes: Buffer, record: any, headers: any): void {
  const offset = file.indexOf(bytes)
  if (offset < 0) wrong.push('no part of the file: ' + bytes.byteLength + ' bytes')
  const values = statedIn(facts().part, args)
  check(values, bytes, offset)
  const { item } = facts().complete ?? {}
  const at = (path: string) => path.startsWith('header:') ? headers[path.slice(7)] :
    path.includes('{') ? valueOf(path.slice(1, -1), bytes, offset) : valueAt(record, path)
  const entry = null == item ? record : 'string' === typeof item ? at(item) :
    Object.fromEntries(Object.entries<string>(item).map(([name, path]) => [name, at(path)]))
  upload.parts.push({ offset, bytes, entry, record, values })
}

// The last version of each part, in the order of the file.
const parts = (upload = uploads.at(-1)!): Part[] => [...upload.parts].reverse()
  .filter((part, i, all) => i === all.findIndex(({ offset }) => offset === part.offset))
  .sort((a, b) => a.offset - b.offset)


const SPEAK: Record<string, (op: any, point: any, args: any, req: Arrived, upload: Upload) => Said> = {
  open: (_op, point) => {
    const id = 'up-' + (1 + uploads.length)
    uploads.push({ id, record: recordOf(id, 'open'), parts: [], gone: false })
    return answered(point, uploads.at(-1)!.record)
  },

  load: (_op, point, _args, _req, upload) => answered(point, recordOf(upload.id, 'load')),

  part: (op, point, args, req, upload) => {
    const n = ++taken
    const bare = n === plan.bare
    // The API answers a part with the upload where nothing completes that.
    const record: any = { ...(bare ? {} : completes() || null != op.entity ? { id: 'part-' + n } : upload.record), note: 'n' + n,
      ...plan.beside }
    textsOf(facts().complete?.item).filter((path) => !bare && !/[{:]/.test(path) && null == valueAt(record, path))
      .forEach((path) => place(record, path, 'value-' + n))
    const { kind, field, slot } = op.bytes
    if ('link' !== kind) {
      take(upload, args, 'raw' === kind ? req.body : args[field] ?? Buffer.alloc(0), record, tags(n))
      return bare && null == facts().complete?.item ? { status: 204 } : answered(point, record, tags(n))
    }
    const { url, expires, method, headers, fields } =
      point.links.find((one: any) => 'write' === one.dir && slot === one.slot)
    const path = '/parts/' + n + '?sig=' + signature(n)
    places.set(path, { upload, args, record: { ...record } })
    const told: [any, any][] = [[url, far + path], [expires, inFuture(3600000)], [method, 'PUT'],
      ['string' === typeof headers ? headers : undefined, {}], [fields, undefined]]
    told.filter(([at, value]) => 'string' === typeof at && null != value)
      .forEach(([at, value]) => place(record, at, value))
    return answered(point, record)
  },

  complete: (op, point, args, _req, upload) => {
    const listed: any[] | undefined = null == op.list ? undefined : args[op.list] ?? []
    const found = null == listed ? parts(upload) :
      listed.map((entry) => [...upload.parts].reverse().find((part) => isDeepStrictEqual(part.entry, entry)))
    const bytes = Buffer.concat(found.map((part) => part?.bytes ?? Buffer.alloc(0)))
    if (found.includes(undefined) || !file.equals(bytes) || 0 === found.length) {
      return json({ reason: 'not every part is here' }, {}, 400)
    }
    check(statedIn(op, args), bytes, 0)
    upload.made = bytes
    return answered(point, null == op.entity ? { ...upload.record, ...MADE } :
      { ...MADE, [keyOf(op.entity).field]: 'made-' + upload.id })
  },

  abort: (_op, point, _args, _req, upload) => {
    upload.gone = true
    return answered(point, upload.record)
  },

  held: (_op, point, _args, req, upload) => {
    const records = parts(upload).map(({ entry, record, bytes }) => ({
      ...record, ...('object' === typeof entry ? entry : { tag: entry }), size: bytes.byteLength,
    })).map((one) => Object.fromEntries(Object.entries<any>(one).map(([name, value]) =>
      [name, 'string' === typeof value ? value.replace(/"/g, '') : value])))
    const { pathname, searchParams } = new URL(req.url, 'http://api.invalid')
    const at = Number(searchParams.get('from') ?? 0)
    const next = at + (plan.page ?? Infinity)
    const spelt = records.map((one) => plan.spelt?.(one) ?? one)
    return answered(point, spelt.slice(at, next), next < records.length ?
      { link: '<' + pathname + '?from=' + next + '>; rel="next"' } : {})
  },
}


// The upload that a request names, by its key or by what its record holds.
const named = (role: string, op: any, args: any): Upload | undefined => 'open' === role ? undefined :
  [...uploads].reverse().find(({ id, record }) => (null != op.entity || id === args[keyOf().name]) &&
    Object.entries<string>(op.fields ?? {}).every(([name, path]) =>
      path.includes('{') || String(valueAt(record, path) ?? args[name]) === String(args[name])))

function speak(req: Arrived): Said {
  const { part, complete, abort, held: list } = facts()
  const [found] = Object.entries<any>({ open: { op: 'create' }, part, complete, abort, held: list, load: { op: 'load' } })
    .filter(([, op]) => null != op)
    .flatMap(([role, op]) => pointsOf(op).map((point) => ({ role, op, point, args: given(req, point) })))
    .filter(({ args, point }) => null != args &&
      (point.select?.exist ?? []).every((name: string) => null != args[name]))
    .sort((a, b) => (b.point.select?.exist ?? []).length - (a.point.select?.exist ?? []).length)
  if (null == found) {
    wrong.push('no operation of an upload: ' + req.method + ' ' + req.url)
    return { status: 404 }
  }
  const { role, op, point, args = {} } = found
  asked.push({ role, args, req })
  const upload = named(role, op, args)
  const usual = () => 'open' !== role && (null == upload || upload.gone) ?
    json({ reason: 'no such upload' }, {}, 404) : SPEAK[role](op, point, args, req, upload!)
  return plan.api?.(role, asked.filter((one) => role === one.role).length, usual, req) ?? usual()
}

function keep(req: Arrived): Said {
  gets.push(req)
  const usual = () => {
    const at = places.get(req.url)
    if (null == at || 'PUT' !== req.method) return json({ reason: 'no such place' }, {}, 403)
    take(at.upload, at.args, req.body, at.record, tags(taken))
    return { status: 200, headers: tags(taken) }
  }
  return plan.far?.(gets.length, usual, req) ?? usual()
}

// A fault of the listener's own is the case's, and leaves no request open.
const guarded = (answer: (req: Arrived) => Said) => (req: Arrived): Said => {
  try {
    return answer(req)
  }
  catch (err: any) {
    wrong.push(String(err.stack))
    return { status: 500 }
  }
}

before(async () => {
  api = await listen('127.0.0.1', guarded(speak))
  storage = await listen('localhost', guarded(keep))
  base = 'http://127.0.0.1:' + (api.address() as AddressInfo).port
  far = 'http://localhost:' + (storage.address() as AddressInfo).port
})

after(async () => {
  for (const server of [api, storage]) {
    server.closeAllConnections?.()
    await new Promise((resolve) => server.close(resolve))
  }
})


// What opens an upload: what its endpoint needs, and what of the body that opens
// it another operation requires as well.
const opening = (): Record<string, any> => {
  const [point] = pointsOf({ op: 'create' })
  const { data } = needs(point)
  const known = operations().flatMap((op) => pointsOf(op)).flatMap((one) =>
    Object.values<any>(one.args ?? {}).flat().map(({ name }) => name))
  const owed = operations().flatMap((op) => op.args ?? []).filter((name) => !known.includes(name))
  return { ...data, ...Object.fromEntries(owed.map((name) => [name, name + '-1'])) }
}

const cleared = () => { asked.length = gets.length = 0 }

const opened = async (sdk: any): Promise<any> => {
  const ent = sdk[current.accessor]()
  await ent.create(opening())
  cleared()
  return ent
}

// A client that sends nothing again by itself, beside what an upload does.
const plainly = (opts: any = {}, more: any = {}): any => client(base, opts, more, unretried())
const once = (more: any = {}): any => plainly({ session: { attempts: 1 } }, more)
// The client's credential, but where a signer would refuse the parts.
const authed = (over: any = {}): any => SIGNS && formed() ? { headers: credentialed().headers, ...over } : credentialed(over)

// What answers the bytes of a part, the storage or the API, and what a completion.
const atPart = (say: (n: number, usual: () => Said, req: Arrived) => Said | undefined): Plan => linked() ?
  { far: say } : { api: (role, n, usual, req) => 'part' === role ? say(n, usual, req) : undefined }
const atEnd = (say: (n: number, usual: () => Said) => Said | undefined): Plan =>
  ({ api: (role, n, usual) => 'complete' === role ? say(n, usual) : undefined })

// An upload that failed for good after so many of its parts.
const stopped = async (sdk: any, went = 1): Promise<any> => {
  const ent = await opened(sdk)
  plan = atPart((n) => went < n ? fail(500) : undefined)
  await refused(ent.send(file))
  plan = {}
  cleared()
  return ent
}

const latest = () => uploads.at(-1)!
const first = () => facts().part.first ?? 1
const roles = () => asked.map(({ role }) => role)
const sizes = () => parts().map(({ bytes }) => bytes.byteLength)
const entries = () => parts().map(({ entry }) => entry)
const arrived = () => latest().made ?? Buffer.concat(parts().map(({ bytes }) => bytes))
// The requests of an upload from its nth part on, with its completion.
const flow = (from = 0, count = Math.max(1, Math.ceil(file.byteLength / cut))): string[] =>
  [...Array(count - from).fill('part'), ...(completes() ? ['complete'] : [])]
// An API that has lost these parts by the time it is first to complete the upload.
const losing = (indexes: number[], times = 1): Plan => atEnd((n) => {
  if (n <= times) latest().parts = latest().parts.filter(({ offset }) => !indexes.includes(offset / cut))
  return undefined
})

const streamed = (bytes: Buffer, step = 700, breaks = Infinity): AsyncIterable<Uint8Array> => (async function* () {
  for (let at = 0; at < bytes.byteLength; at += step) {
    if (breaks <= at) throw new Error('the tape broke')
    yield new Uint8Array(bytes.subarray(at, at + step))
  }
})()

// Runs with the session's facts changed, and a header argument for each name that
// an operation is given besides, by its role. A name that ends in ! is required.
async function stating(over: any, run: () => Promise<void>, more: Record<string, string[]> = {}): Promise<void> {
  const entity = CONFIG.entity[current.entity]
  const { session, id } = entity
  const undo: (() => void)[] = [() => { Object.assign(entity, { session, id }) }]
  entity.session = { ...session, ...over }
  for (const [role, names] of Object.entries(more)) {
    for (const point of pointsOf(session[role] ?? { op: 'open' === role ? 'create' : role })) {
      const { args } = point
      undo.push(() => { point.args = args })
      point.args = { ...args, header: [...(args?.header ?? []),
        ...names.map((text) => [text.replace('!', ''), text]).map(([name, text]) =>
          ({ name, orig: name, type: '`$STRING`', kind: 'header', reqd: text !== name }))] }
    }
  }
  try {
    await run()
  }
  finally {
    undo.forEach((back) => back())
  }
}

// Runs with more values for the part's operation, or for the completion, each in a header.
const told = (role: string, fields: Record<string, string>, run: () => Promise<void>, over: any = {}) => {
  const op = facts()[role]
  return stating({ [role]: { ...op, ...over, fields: { ...op.fields, ...fields } } }, run, { [role]: Object.keys(fields) })
}

// The answer of send(), and what the upload's own entity holds then.
const resolved = (ent: any, answer: any, data: any) => {
  const { part, complete } = facts()
  const { id, record } = latest()
  strictEqual(ent.match()[keyOf().name] ?? ent.data()[keyOf().field], id)
  if (null != complete?.entity) {
    deepStrictEqual([answer.name, answer.data(), ent.data()],
      [complete.entity, { ...MADE, [keyOf(complete.entity).field]: 'made-' + id }, data])
    return
  }
  strictEqual(answer, ent)
  deepStrictEqual(ent.data(), null != complete ? { ...record, ...MADE } :
    null != part.entity ? data : parts().at(-1)!.record)
}


describe('binary: uploads in parts', { skip: lacking('uploads in parts', OFF) }, () => {
  const counted = counting('uploads in parts', () => {
    uploads.length = wrong.length = taken = 0
    places.clear()
    cleared()
    plan = {}
    file = FILE
    cut = PART
  })

  type Case = { name: string, run: () => Promise<void>, of: () => boolean }

  const CASES: Case[] = []
  const add = (name: string, run: () => Promise<void>, of = () => true) => CASES.push({ name, run, of })


  add('a file goes in parts, and send() answers what completes it', async () => {
    const ent = await opened(client(base, {}, authed()))
    const data = ent.data()
    resolved(ent, await ent.send(FILE), data)
    deepStrictEqual([roles(), sizes(), gets.length], [flow(), [PART, PART, 600], linked() ? 3 : 0])
    ok(FILE.equals(arrived()))
    // Each operation has what opened the upload where it requires it.
    const began = opening()
    asked.forEach(({ role, args, req }) => {
      ok(0 < carries(req).length)
      ;(facts()[role].args ?? []).filter((name: string) => null != began[name])
        .forEach((name: string) => strictEqual(args[name], began[name]))
    })
    // The storage is told nothing of the API's.
    gets.forEach((req) => deepStrictEqual([strange(req, ['content-length', 'content-type']), carries(req)], [[], []]))
  })

  add('a signature that holds a hash of the body refuses a part in a form before any request', async () => {
    const ent = await opened(client(base, {}, credentialed(), turnedOn({ hmac: {} })))
    strictEqual((await refused(ent.send(FILE))).code, 'hmac_body')
    deepStrictEqual([roles(), ent.token().offset], [[], 0])
  }, () => SIGNS && formed())

  add('a file of one part, and one without a byte', async () => {
    for (const size of [700, PART, 0]) {
      file = FILE.subarray(0, size)
      const ent = await opened(client(base))
      if (0 === size && ranged()) {
        const err = await refused(ent.send(file))
        deepStrictEqual([err.code, err.message.includes('empty'), roles()], ['binary_source_refused', true, []])
        continue
      }
      await ent.send(file)
      deepStrictEqual([roles(), sizes()], [flow(), [size]])
      ok(file.equals(arrived()))
    }
  })

  add('an entity whose upload is complete sends no more, and answers as it did', async () => {
    const sdk = client(base)
    const ent = await opened(sdk)
    const answer = await ent.send(FILE)
    cleared()
    strictEqual(await ent.send(FILE), answer)
    strictEqual(await ent.send(FILE.subarray(1)), answer)
    deepStrictEqual(roles(), [])
    // Another upload that it opens begins afresh, as does one after a part of the last.
    await ent.create(opening())
    cleared()
    await ent.send(FILE)
    deepStrictEqual([roles(), uploads.length], [flow(), 2])
    const left = await stopped(once())
    await left.create(opening())
    cleared()
    resolved(left, await left.send(FILE), latest().record)
    deepStrictEqual([roles(), uploads.length], [flow(), 4])
  })

  add('the one part of an empty file goes once, whatever becomes of its completion', async () => {
    const { list: _list, item: _item, ...unlisted } = facts().complete
    file = FILE.subarray(0, 0)
    for (const complete of [facts().complete, unlisted]) {
      await stating({ complete }, async () => {
        plan = atEnd((n) => 1 === n ? fail(500) : undefined)
        await (await opened(plainly())).send(file)
        deepStrictEqual([roles(), sizes()], [[...flow(), 'complete'], [0]])
        plan = atEnd(() => fail(500))
        const left = await opened(once())
        await refused(left.send(file))
        plan = {}
        cleared()
        await client(base)[current.accessor]().resume(left.token()).send(file)
        // Where the completion lists no part, nothing says that one went.
        deepStrictEqual(roles(), lists() ? ['complete'] : flow())
      })
    }
  }, () => completes() && !ranged())

  add('an upload keeps its own key, whatever its completion answers', async () => {
    const ent = await opened(client(base))
    const { id } = latest()
    plan = atEnd((_n, usual) => {
      const said = usual()
      return { ...said, body: String(said.body).replaceAll(id, 'file-9') }
    })
    strictEqual(await ent.send(FILE), ent)
    deepStrictEqual([ent.data()[keyOf().field], ent.token().match[keyOf().name]], ['file-9', id])
    cleared()
    strictEqual(await ent.send(FILE), ent)
    deepStrictEqual(roles(), [])
  }, () => completes() && null == facts().complete.entity)

  add('an entity that stands for an upload sends to it, whoever opened that', async () => {
    await opened(client(base))
    const { id, record } = latest()
    const began = opening()
    const ent = client(base)[current.accessor]()
    if (true === facts().loads) await ent.load({ ...began, [keyOf().name]: id })
    const data = { ...began, ...record }
    ent.data(data)
    cleared()
    resolved(ent, await ent.send(FILE), data)
    deepStrictEqual(roles(), flow())
  })


  add('an upload that an entity loads goes on by the path of that load, where the record says nothing of it', async () => {
    await opened(client(base))
    const began = opening()
    const names = pointsOf({ op: 'load' })[0].args.params.map(({ name }: any) => name).filter((name: string) => null != began[name])
    const given = (value: any) => Object.fromEntries(names.map((name: string) => [name, value(name)]))
    plan = { record: () => given(() => undefined) }
    const ent = client(base)[current.accessor]()
    await ent.load({ ...given((name: string) => began[name]), [keyOf().name]: latest().id })
    const match = ent.match()
    deepStrictEqual(client(base)[current.accessor]().resume(ent.token()).match(), match)
    cleared()
    await ent.send(FILE)
    deepStrictEqual([roles(), ent.match()], [flow(), match])
    ok(FILE.equals(arrived()))
  }, () => true === facts().loads)

  add('an entity that its match alone names sends to that upload, and learns nothing of it', async () => {
    await opened(client(base))
    const ent = client(base)[current.accessor]()
    const { id } = latest()
    ent.match({ ...opening(), [keyOf().name]: id })
    await ent.send(FILE)
    deepStrictEqual(roles().filter((role) => 'load' !== role), flow())
    ok(FILE.equals(arrived()))
  }, () => null != facts().part.entity)

  add('an argument that the session leaves open is what the caller gave, and a required one else what the upload holds', async () => {
    const names = ['x-match', 'x-given', 'x-record', 'x-body', 'x-free']
    const open = (op: any) => null == op ? op : { ...op, args: [...(op.args ?? []), ...names] }
    const saying = (text: string, ...of: string[]) => Object.fromEntries(of.map((name) => [name, text]))
    const needed = ['x-match!', 'x-given!', 'x-record!', 'x-body!', 'x-free']
    const { part, complete } = facts()
    const own = opening()
    const inPath: string[] = (pointsOf({ op: 'create' })[0].args?.params ?? []).map(({ name }: any) => name)
    await stating({ part: open(part), complete: open(complete) }, async () => {
      const sdk = once()
      const ent = sdk[current.accessor]()
      await ent.create({ ...own, ...saying('body', ...names), ...saying('opened', 'x-match', 'x-given') })
      ent.match({ ...ent.match(), 'x-match': 'matched' })
      ent.data({ ...ent.data(), ...saying('record', 'x-match', 'x-given', 'x-record', 'x-free', ...inPath) })
      cleared()
      // Another action of the operation can require what this one leaves to the caller.
      await stating({}, async () => {
        plan = atPart((n) => 2 === n ? fail(500) : undefined)
        await refused(ent.send(FILE))
        await sdk[current.accessor]().resume(ent.token()).send(FILE)
      }, { open: ['x-free!'] })
      const calls = asked.filter(({ role }) => ['part', 'complete'].includes(role))
      strictEqual(calls.length, flow(-1).length)
      calls.forEach(({ args }) => deepStrictEqual([...names, ...inPath].map((name) => args[name]),
        ['matched', 'opened', 'record', 'body', undefined, ...inPath.map((name) => own[name])]))
    }, { open: ['x-match', 'x-given'], part: needed, ...(completes() ? { complete: needed } : {}) })
  })


  add('an entity that comes to stand for another upload sends all of the file there', async () => {
    const taking = (op: any) => null == op ? op : { ...op, args: [...(op.args ?? []), 'x-given'] }
    const { part, complete, loads, size } = facts()
    const sdk = once()
    // No value of the other record is taken: where one is needed, the upload is loaded.
    const reads = true === loads && [...paths(), size?.part].some((path) => 'string' === typeof path)
    await stating({ part: taking(part), complete: taking(complete) }, async () => {
      const turns: [(ent: any, match: any) => any, string[]][] = [
        [(ent, match) => ent.match({ ...match, 'x-given': 'told' }), [...(reads ? ['load'] : []), ...flow()]],
      ]
      if (loads) {
        // A load that leaves an argument out takes none back.
        turns.push([async (ent, match) => {
          await ent.load({ ...match, 'x-given': 'told' })
          await ent.load(match)
        }, flow()])
      }
      for (const [turn, went] of turns) {
        const ent = await stopped(sdk)
        await opened(sdk)
        await turn(ent, { ...opening(), [keyOf().name]: latest().id })
        cleared()
        await ent.send(FILE)
        deepStrictEqual(roles(), went)
        ok(FILE.equals(arrived()))
        ok(asked.every(({ args }) => 'told' === args['x-given']))
      }
    }, { load: ['x-given'], part: ['x-given!'], ...(completes() ? { complete: ['x-given!'] } : {}) })
  })

  add('the record of an entity is read where it names the upload as the match does, or not at all', async () => {
    const record = (await opened(client(base))).data()
    const { name, field } = keyOf()
    for (const [key, held, size] of [['7', 7, PART], ['7', undefined, PART], ['7', 8, undefined]] as any[]) {
      const ent = client(base)[current.accessor]()
      ent.match({ [name]: key })
      ent.data({ ...record, [field]: held })
      strictEqual(ent.token().part, size, String(held))
    }
  }, () => 'string' === typeof facts().size?.part)

  add('the key that a create is given goes with no other request of its upload', async () => {
    const key = 'Idempotency-Key'
    const taking = (op: any) => null == op ? op : { ...op, args: [...(op.args ?? []), key] }
    const { part, complete } = facts()
    await stating({ part: taking(part), complete: taking(complete) }, async () => {
      const ent = client(base, {}, {}, turnedOn({ idempotency: { header: key } }))[current.accessor]()
      await ent.create({ ...opening(), [key]: 'mine' })
      await ent.send(FILE)
      deepStrictEqual([...asked, ...gets.map((req) => ({ req }))].map(({ req }) => 'mine' === req.headers['idempotency-key']),
        [true, ...Array(asked.length - 1 + gets.length).fill(false)])
    }, { open: [key], part: [key + '!'], ...(completes() ? { complete: [key + '!'] } : {}) })
  })

  add('a call that fails leaves the upload as it was', async () => {
    const ent = await stopped(once())
    const token = ent.token()
    strictEqual(token.offset, PART)
    plan = { api: (role) => 'open' === role ? fail(422) : undefined }
    strictEqual((await refused(ent.create(opening()))).status, 422)
    plan = {}
    deepStrictEqual(ent.token(), token)
    cleared()
    await ent.send(FILE)
    deepStrictEqual(roles(), flow(1))
    ok(FILE.equals(arrived()))
  })

  add('an action that the caller runs on the entity leaves what its upload has counted', async () => {
    const ent = await stopped(once())
    const token = ent.token()
    const { complete } = facts()
    const [point] = pointsOf(complete)
    plan = atEnd(() => answered(point, latest().record))
    strictEqual(await ent[complete.op]({ ...opening(), ...needs(point).data, ...ent.match(), [keyOf().name]: latest().id }), ent)
    deepStrictEqual([roles(), ent.token().offset, ent.token().parts], [['complete'], token.offset, token.parts])
  }, () => completes() && null == facts().complete.entity)


  add('the size of a part is the API\'s own whatever chunk says, else chunk within its limits', async () => {
    const given: [any, number | undefined, number[]][] = [
      [{ part: 1300 }, 400, [1300, 1300]],
      [{ part: 'limits.fixed' }, 400, [1300, 1300]],
      [{ part: 'limits.text', max: 500 }, 400, [1300, 1300]],
      [{ part: 'limits.none', max: 5000 }, 900, [900, 900, 800]],
      [{ part: 'limits.zero', max: 5000 }, 900, [900, 900, 800]],
      [undefined, 900, [900, 900, 800]],
      [{ max: 800 }, 5000, [800, 800, 800, 200]],
      [{ min: 1200 }, 500, [1200, 1200, 200]],
      [{ multiple: 256 }, 1000, [768, 768, 768, 296]],
      [{ min: 1000, multiple: 256 }, 100, [1024, 1024, 552]],
      [{ max: 1000, multiple: 256 }, 5000, [768, 768, 768, 296]],
      [{ count: 2 }, 500, [1300, 1300]],
      [{ count: 2, multiple: 256, max: 2000 }, 500, [1536, 1064]],
      [{ min: 4000, max: 3000 }, 500, [SIZE]],
      [{}, undefined, [SIZE]],
    ]
    plan = { record: () => ({ limits: { fixed: 1300, text: '1300', zero: 0 } }) }
    for (const [size, chunk, cuts] of given) {
      cut = cuts[0]
      await stating({ size }, async () => {
        await (await opened(client(base))).send(FILE, null == chunk ? undefined : { chunk })
        deepStrictEqual(sizes(), cuts, JSON.stringify([size, chunk]))
      })
    }
    cut = 900
    await stating({ size: undefined }, async () => {
      await (await opened(client(base, { session: { chunk: 900 } }))).send(FILE)
      deepStrictEqual(sizes(), [900, 900, 800])
    })
  })

  add('a file that no size of a part suits is refused before any request', () =>
    stating({ size: { min: 500, max: 1000, multiple: 100, count: 2 } }, async () => {
      const err = await refused((await opened(client(base))).send(FILE))
      deepStrictEqual([err.code, roles()], ['binary_source_refused', []])
      for (const limit of [SIZE, 'at least 500', 'at most 1000', 'a multiple of 100', 'at most 2 of them']) {
        ok(err.message.includes(String(limit)), err.message)
      }
    }))

  add('a size that does not agree with the file\'s is refused before a part goes', async () => {
    const ent = await opened(client(base))
    strictEqual((await refused(ent.send(FILE, { size: SIZE + 1 }))).code, 'binary_source_refused')
    plan = { record: () => ({ whole: SIZE + 1 }) }
    await stating({ size: { part: PART, total: 'whole' } }, async () => {
      strictEqual((await refused((await opened(client(base))).send(FILE))).code, 'binary_source_refused')
      if (!has('stream')) return
      plan = { record: () => ({ whole: SIZE }) }
      const sdk = client(base)
      await (await opened(sdk)).send(sdk.binary.stream(streamed(FILE)))
      ok(FILE.equals(arrived()))
      cleared()
    })
    deepStrictEqual(roles(), [])
  })


  add('each value in braces is what it says, and a hash of it in hexadecimal', async () => {
    const texts = (names: string[]) => Object.fromEntries(names.map((name) => ['x-' + name.replace(':', '-'), '{' + name + '}']))
    await told('part', { ...texts(VALUES), 'x-said': 'part {number} of {size} bytes, {md5:hex}' }, async () => {
      await (await opened(client(base))).send(FILE)
      deepStrictEqual(parts().map(({ values }) => VALUES.filter((name) => !(name in values))), [[], [], []])
    })
    if (!completes()) return
    const whole = VALUES.filter((name) => !['number', 'offset', 'range'].includes(name))
    await told('complete', texts(whole), async () => {
      const ent = await opened(client(base))
      await ent.send(FILE)
      const { args } = asked.at(-1)!
      deepStrictEqual([args['x-size'], args['x-sha256']],
        [String(SIZE), createHash('sha256').update(FILE).digest('base64')])
    })
  }, () => has('digest'))

  add('a value in braces alone is a number, and text where the model declares that', async () => {
    const seen: any[] = []
    const extend = [probing((step, ctx) => {
      const { 'x-number': number, ...more } = { ...ctx.reqdata, ...ctx.reqmatch }
      if ('PreSpec' === step && null != number) seen.push([number, more['x-size'], more['x-offset'], more['x-both']])
    })]
    await told('part', { 'x-number': '{number}', 'x-size': '{size}', 'x-offset': '{offset}', 'x-both': '{number}/{size}' },
      async () => {
        await (await opened(client(base, {}, { extend }))).send(FILE)
        deepStrictEqual(seen, [[1, '1000', 0, '1/1000'], [2, '1000', 1000, '2/1000'], [3, '600', 2000, '3/600']]
          .map(([number, size, offset, both]: any) => [number + first() - 1, size, offset,
            both.replace(/^\d/, (n: string) => String(Number(n) + first() - 1))]))
      }, { text: [...(facts().part.text ?? []), 'x-size'] })
  })

  add('an upload whose record spells its key otherwise is found by it', async () => {
    const { name, field } = keyOf()
    const spelt = (op: any) => null == op ? op : { ...op, fields: Object.fromEntries(Object.entries(op.fields ?? {})
      .map(([arg, path]) => [arg, path === field ? 'upload_ref' : path])) }
    const { part, complete, abort, held } = facts()
    await stating({ part: spelt(part), complete: spelt(complete), abort: spelt(abort), held: spelt(held) }, async () => {
      CONFIG.entity[current.entity].id = { name, field: 'upload_ref' }
      const ent = await opened(client(base))
      const data = ent.data()
      deepStrictEqual([data.upload_ref, data[field]], [latest().id, undefined])
      const { match } = ent.token()
      strictEqual(match[name], latest().id)
      resolved(ent, await ent.send(FILE), data)
      ok(FILE.equals(arrived()))
    })
  })

  add('a value that the entity does not hold is loaded once, on an instance of its own', async () => {
    plan = { record: (role) => ({ plan: 'load' === role ? { code: 'c-7' } : undefined }) }
    await told('part', { 'x-code': 'plan.code', 'x-none': 'plan.nowhere' }, async () => {
      const ent = await opened(client(base))
      const data = ent.data()
      resolved(ent, await ent.send(FILE), data)
      const { loads } = facts()
      deepStrictEqual(roles(), [...(loads ? ['load'] : []), ...flow()])
      asked.filter(({ role }) => 'part' === role).forEach(({ args }) =>
        deepStrictEqual([args['x-code'], args['x-none']], [loads ? 'c-7' : undefined, undefined]))
    })
  })


  add('the size of the parts, and of the file, is loaded once where the entity does not hold it', async () => {
    plan = { record: (role) => ({ limits: 'load' === role ? { part: PART, whole: SIZE } : undefined }) }
    const { record } = plan
    await stating({ size: { part: 'limits.part', total: 'limits.whole' } }, async () => {
      const sdk = plainly()
      const ent = await opened(sdk)
      plan = { record, ...atPart((n) => 1 === n ? fail(500) : undefined) }
      await ent.send(FILE)
      deepStrictEqual([roles(), sizes()], [['load', ...flow(-1)], [PART, PART, 600]])
      plan = { record }
      if (!has('stream')) return
      await (await opened(sdk)).send(sdk.binary.stream(streamed(FILE)))
      deepStrictEqual([roles(), sizes()], [['load', ...flow()], [PART, PART, 600]])
    })
    // A source that knows its size asks for no other.
    await stating({ size: { part: PART, total: 'limits.whole' } }, async () => {
      const sdk = client(base)
      await (await opened(sdk)).send(FILE)
      deepStrictEqual(roles(), flow())
      if (!has('stream')) return
      await (await opened(sdk)).send(sdk.binary.stream(streamed(FILE)))
      deepStrictEqual(roles(), ['load', ...flow()])
    })
    await stating({ size: { part: 'limits.part', total: 'limits.whole' } }, async () => {
      plan = { record: () => ({ limits: { part: PART, whole: SIZE } }) }
      const { size, part } = (await opened(client(base))).token()
      deepStrictEqual([size, part], [SIZE, PART])
    })
  }, () => true === facts().loads)


  add('a part whose operation requires what nothing gives fails as any call without it', async () => {
    const { part } = facts()
    const paths = pointsOf(part).flatMap((point) => point.args?.params ?? []).map(({ name }) => name)
    const fields = Object.fromEntries(Object.entries<string>(part.fields ?? {}).map(([name, text]) =>
      [name, paths.includes(name) && !text.includes('{') ? 'plan.nowhere' : text]))
    plan = { record: () => ({ plan: undefined }) }
    await stating({ part: { ...part, args: [], fields } }, async () => {
      const sdk = client(base)
      const alone = await refused(sdk[accessors(sdk)[part.entity]]()[part.op]({}))
      const ent = await opened(sdk)
      strictEqual((await refused(ent.send(FILE))).code, alone.code)
      deepStrictEqual([roles().filter((role) => 'load' !== role), ent.token().offset], [[], 0])
    })
  }, () => null != facts().part.entity)


  add('an upload that failed leaves a token, and another client goes on by it', async () => {
    for (const went of [0, 1, 2]) {
      const ent = await stopped(once(), went)
      const { id } = latest()
      const token = ent.token()
      const { match, sha256, ...rest } = token
      const at = went * PART
      deepStrictEqual(rest, { binary$: 'session', entity: current.entity, dialect: 'parts', offset: at, size: SIZE,
        part: PART, ...(lists() && 0 < went ? { parts: entries() } : {}) })
      deepStrictEqual([match[keyOf().name], sha256],
        [id, createHash('sha256').update(FILE.subarray(0, at)).digest('base64')])
      const next = client(base)[current.accessor]().resume(JSON.parse(JSON.stringify(token)))
      deepStrictEqual(JSON.parse(JSON.stringify(next.token())), JSON.parse(JSON.stringify(token)))
      const data = next.data()
      resolved(next, await next.send(FILE), data)
      deepStrictEqual([roles(), sizes()], [flow(went), [PART, PART, 600]])
      ok(FILE.equals(arrived()))
      cleared()
    }
  })

  add('a resumed upload keeps the size of its parts, whatever chunk says', () => stating({ size: undefined }, async () => {
    const ent = await opened(once())
    plan = atPart((n) => 1 < n ? fail(500) : undefined)
    await refused(ent.send(FILE, { chunk: PART }))
    plan = {}
    const token = ent.token()
    strictEqual(token.part, PART)
    await client(base)[current.accessor]().resume(token).send(FILE, { chunk: 300 })
    deepStrictEqual(sizes(), [PART, PART, 600])
    // One that no part of went is cut anew.
    const none = await opened(once())
    plan = atPart(() => fail(500))
    await refused(none.send(FILE, { chunk: PART }))
    plan = {}
    cut = 1300
    await none.send(FILE, { chunk: cut })
    deepStrictEqual(sizes(), [1300, 1300])
  }))

  add('a token holds what a load of its upload requires, and the match of its entity', async () => {
    const { part } = facts()
    plan = { record: (role) => ({ limits: 'load' === role ? { most: 'm-7' } : undefined }) }
    await stating({ part: { ...part, fields: { ...part.fields, 'x-most': 'limits.most' } } }, async () => {
      const ent = client(base)[current.accessor]()
      // The load takes one of them in a header of its own, as the create does, and one that the create had in its body.
      await ent.create({ ...opening(), 'x-load': 'given', 'x-body': 'said', 'x-free': 'given' })
      ent.match({ ...ent.match(), own: 'kept' })
      const { match } = ent.token()
      deepStrictEqual(['x-load', 'x-body', 'x-free', 'own'].map((name) => match[name]), ['given', 'said', undefined, 'kept'])
      for (const one of [ent, client(base)[current.accessor]().resume(ent.token())]) {
        cleared()
        await one.send(FILE)
        const [{ args }, first] = asked
        deepStrictEqual([roles(), args['x-load'], args['x-body'], first.args['x-most']], [['load', ...flow()], 'given', 'said', 'm-7'])
      }
    }, { open: ['x-load', 'x-free'], load: ['x-load!', 'x-body!', 'x-free'], part: ['x-most'] })
  }, () => true === facts().loads)

  add('a token names its upload, also where no operation takes the key', () => {
    const { part } = facts()
    return stating({ part: { ...part, args: [], fields: {} }, complete: undefined, abort: undefined, held: undefined }, async () => {
      const token = (await opened(client(base))).token()
      strictEqual(token.match[keyOf().name], latest().id)
      strictEqual(client(base)[current.accessor]().resume(token).match()[keyOf().name], latest().id)
    })
  }, () => true !== facts().loads)

  add('a token is as its upload was, and a value of the record there fills no argument of its name', async () => {
    const { part } = facts()
    plan = { record: () => ({ grade: 'record' }) }
    const { record } = plan
    await stating({ part: { ...part, args: [...(part.args ?? []), 'grade'], fields: { ...part.fields, 'x-grade': 'grade' } } },
      async () => {
        const ent = await opened(once())
        plan = { record, ...atPart((n) => 1 < n ? fail(500) : undefined) }
        await refused(ent.send(FILE))
        plan = { record }
        const token = ent.token()
        const text = JSON.stringify(token)
        cleared()
        const next = client(base)[current.accessor]().resume(token)
        strictEqual(next.match()[keyOf().name], latest().id)
        for (const one of [next, ent]) {
          await one.send(FILE)
          strictEqual(JSON.stringify(token), text)
          asked.filter(({ role }) => 'part' === role).forEach(({ args }) =>
            deepStrictEqual([args.grade, args['x-grade']], [undefined, 'record']))
        }
      }, { part: ['grade', 'x-grade'] })
  })

  add('the key of an upload is a secret of each client that had its token', async () => {
    const shown = (sdk: any) =>
      JSON.stringify(sdk._utility.clean(sdk._rootctx, { seen: 'at ' + latest().id })).includes(latest().id)
    const [one, two] = [client(base), client(base)]
    const ent = await opened(one)
    deepStrictEqual([shown(one), shown(two)], [true, true])
    const token = ent.token()
    deepStrictEqual([shown(one), shown(two)], [false, true])
    two[current.accessor]().resume(token)
    strictEqual(shown(two), false)
  })

  add('an upload whose parts are all there is completed without a byte', async () => {
    const ent = await opened(once())
    plan = atEnd(() => fail(500))
    strictEqual((await refused(ent.send(FILE))).status, 500)
    plan = {}
    cleared()
    const token = ent.token()
    strictEqual(token.offset, SIZE)
    const next = client(base)[current.accessor]().resume(token)
    const data = next.data()
    resolved(next, await next.send(FILE), data)
    // The entity that sent the parts can ask for the completion as well.
    await ent.send(FILE)
    deepStrictEqual([roles(), gets.length], [['complete', 'complete'], 0])
  }, completes)

  add('a stream whose parts are all there is asked for nothing but its size, also once the completion failed', async () => {
    const ent = await opened(once())
    plan = atEnd((n) => n < 3 ? fail(500) : undefined)
    await refused(ent.send(FILE))
    strictEqual(ent.token().sha256, createHash('sha256').update(FILE).digest('base64'))
    cleared()
    const sdk = plainly()
    plan = atEnd((n) => 1 === n ? fail(500) : undefined)
    await sdk[current.accessor]().resume(ent.token()).send(sdk.binary.stream(streamed(FILE), { size: SIZE }))
    deepStrictEqual(roles(), ['complete', 'complete'])
    ok(FILE.equals(arrived()))
  }, () => completes() && has('stream'))

  add('a source that is not the file whose parts went is refused before any request', async () => {
    const token = (await stopped(once())).token()
    for (const other of [Buffer.from(FILE).reverse(), FILE.subarray(1), FILE.subarray(0, PART - 1)]) {
      const err = await refused(client(base)[current.accessor]().resume(token).send(other))
      strictEqual(err.code, 'binary_resume_invalid', err.message)
    }
    deepStrictEqual(roles(), [])
  })

  add('a token that no upload in parts leaves is refused', async () => {
    const token = (await stopped(once())).token()
    const listed: [any, string][] = lists() ? [[{ parts: 'one' }, 'no list'], [{ parts: [null] }, 'no list'],
      [{ parts: [] }, 'another number of parts'], [{ parts: [1, 2] }, 'another number of parts'],
      [{ parts: undefined }, 'another number of parts']] : []
    const given: [any, string][] = [...listed, [{ part: 0 }, 'size of its parts'], [{ part: '1000' }, 'size of its parts'],
      [{ part: undefined, parts: undefined }, 'an offset that no part ends at'], [{ offset: 999 }, 'an offset that no part ends at'],
      [{ offset: -1 }, 'whole offset'], [{ size: 999 }, 'past its size'], [{ sha256: 'short' }, 'SHA-256'],
      [{ match: undefined }, 'no record'], [{ match: { id: {} } }, 'no record'], [{ dialect: 'tus' }, 'another entity or dialect'],
      [{ entity: 'other' }, 'another entity or dialect'], [{ slot: 'a' }, 'slot'], [{ binary$: 'partial' }, 'not an upload session']]
    const ent = client(base)[current.accessor]()
    for (const [over, why] of given) {
      const err = await refused((async () => ent.resume({ ...token, ...over }))())
      deepStrictEqual([err.code, err.message.includes(why)], ['binary_resume_invalid', true], why + ': ' + err.message)
    }
    // One whose last part, a smaller one, ended the file is a token.
    const { part, size } = token
    ent.resume({ ...token, offset: size, ...(lists() ? { parts: Array(Math.ceil(size / part)).fill('one') } : {}) })
    deepStrictEqual(roles(), [])
  })


  add('each thing that holds a file is sent as it is', async () => {
    const sdk = client(base, {}, { limit: { buffer: PART } })
    const given: any[] = [FILE, new Uint8Array(FILE), new Blob([FILE]), sdk.binary.bytes(FILE)]
    if (has('fs')) {
      const path = Path.join(tmpdir(), 'take.wav')
      Fs.writeFileSync(path, FILE)
      given.push(sdk.binary.path(path))
    }
    if (has('stream')) given.push(sdk.binary.stream(streamed(FILE), { size: SIZE }))
    for (const source of given) {
      await (await opened(sdk)).send(source)
      deepStrictEqual(sizes(), [PART, PART, 600])
      ok(FILE.equals(arrived()))
      if (formed() && 'take.wav' === source.name) {
        ok(asked.slice(0, 3).every(({ req }) => req.body.includes('filename="take.wav"')))
      }
    }
  })

  add('a part over limit.buffer goes from the file itself, also once it failed, and a stream of such is refused', async () => {
    const sdk = plainly({}, { limit: { buffer: PART - 1 } })
    const ent = await opened(sdk)
    if (has('stream')) {
      const err = await refused(ent.send(sdk.binary.stream(streamed(FILE), { size: SIZE })))
      deepStrictEqual([err.code, err.message.includes(String(PART - 1)), roles()], ['binary_source_refused', true, []])
    }
    plan = atPart((n) => 2 === n ? fail(500) : undefined)
    await ent.send(FILE)
    deepStrictEqual([roles(), sizes()], [flow(-1), [PART, PART, 600]])
    ok(FILE.equals(arrived()))
  })

  add('a part that memory holds is read once, whatever is asked of it, and a larger one each time', async () => {
    for (const [buffer, once] of [[PART, true], [PART - 1, false]] as [number, boolean][]) {
      const sdk = plainly({}, { limit: { buffer } })
      const source = sdk.binary.bytes(FILE)
      const { openAt } = source
      const opens: number[] = []
      source.openAt = (ctx: any, at: number) => {
        opens.push(at)
        return openAt.call(source, ctx, at)
      }
      const ent = await opened(sdk)
      plan = atPart((n) => 2 === n ? fail(500) : undefined)
      await ent.send(source)
      strictEqual(opens.filter((at) => PART === at).length < 2, once, String(opens))
      if (!once && has('stream')) {
        // Its parts are as large, and the one that it has is not.
        file = FILE.subarray(0, 600)
        await (await opened(sdk)).send(sdk.binary.stream(streamed(file), { size: 600 }))
        ok(file.equals(arrived()))
      }
    }
  })

  add('a stream is read once, and a part of it that failed goes again', async () => {
    plan = atPart((n) => 2 === n ? fail(500) : 4 === n ? fail(503) : undefined)
    const sdk = plainly()
    const ent = await opened(sdk)
    await ent.send(sdk.binary.stream(streamed(FILE), { size: SIZE }))
    deepStrictEqual([roles(), sizes()], [flow(-2), [PART, PART, 600]])
    ok(FILE.equals(arrived()))
    strictEqual(ent.token().sha256, createHash('sha256').update(FILE).digest('base64'))
  }, () => has('stream'))

  add('a stream is let go where the upload has its file already', async () => {
    const sdk = client(base)
    const ent = await opened(sdk)
    await ent.send(FILE)
    let gone = false
    await ent.send(sdk.binary.stream(new ReadableStream({ cancel: () => { gone = true } }), { size: SIZE }))
    ok(gone)
  }, () => has('stream'))

  add('each part in a form has the name of the file and its type', async () => {
    for (const buffer of [PART, PART - 1]) {
      const sdk = client(base, {}, { limit: { buffer } })
      await (await opened(sdk)).send(sdk.binary.bytes(FILE, { name: 'tape.wav', type: 'audio/wav' }))
      asked.slice(0, 3).forEach(({ req }) => ok(/filename="tape\.wav"[^]{0,80}audio\/wav/.test(String(req.body))))
    }
  }, formed)

  add('a source that breaks ends the upload by what broke it', async () => {
    const sdk = plainly()
    const ent = await opened(sdk)
    const err = await refused(ent.send(sdk.binary.stream(streamed(FILE, 700, 1400), { size: SIZE })))
    strictEqual((err.cause ?? err).message, 'the tape broke')
    const token = ent.token()
    deepStrictEqual([roles(), token.offset], [['part'], PART])
    // Its rest goes from another source, or from another stream of the whole file.
    await sdk[current.accessor]().resume(token).send(sdk.binary.stream(streamed(FILE), { size: SIZE }))
    ok(FILE.equals(arrived()))
    const short = await refused((await opened(sdk)).send(sdk.binary.stream(streamed(FILE.subarray(0, 1500)), { size: SIZE })))
    deepStrictEqual([short.code, roles()], ['binary_source_refused', ['part']])
  }, () => has('stream'))


  add('progress names the part under way and counts whole parts, and a token fits it', async () => {
    const tokens: any[] = []
    const seen: any[] = []
    const ent = await opened(client(base))
    const data = ent.data()
    await ent.send(FILE, undefined, { progress: ({ part, count, total }: any) => {
      const token = ent.token()
      tokens.push(token)
      seen.push([part, count, total, token.offset, token.parts?.length ?? 0])
      if (null != part) deepStrictEqual(ent.data(), data)
    } })
    const kept = (n: number) => lists() ? n : 0
    deepStrictEqual(seen.filter(([part]) => null != part), [0, 1, 2].map((n) =>
      [first() + n, n * PART, SIZE, n * PART, kept(n)]))
    deepStrictEqual(seen.at(-1), [undefined, SIZE, SIZE, SIZE, kept(3)])
    // A token that was taken on the way holds no part that went later.
    deepStrictEqual(tokens.map(({ parts }) => parts?.length ?? 0), seen.map(([, , , , count]) => count))
  })


  add('progress says with each part which attempt of the upload it is', async () => {
    const seen: any[] = []
    plan = atPart((n) => 2 === n ? fail(500) : undefined)
    await (await opened(plainly())).send(FILE, undefined, { progress: ({ part, attempt }: any) => {
      if (null != part) seen.push([part - first(), attempt])
    } })
    deepStrictEqual(seen, [[0, 1], [1, 1], [1, 2], [2, 2]])
  })


  add('a part that failed goes again, and no other', async () => {
    const lost = { lost: true }
    for (const answer of [() => fail(500), () => fail(503), () => fail(429), () => fail(408), () => lost,
      // The API took the part, and its answer was lost.
      (usual: () => Said) => ({ ...usual(), lost: true })]) {
      plan = atPart((n, usual) => 2 === n ? answer(usual) : undefined)
      const ent = await opened(plainly())
      await ent.send(FILE)
      deepStrictEqual([roles(), sizes()], [flow(-1), [PART, PART, 600]])
      ok(FILE.equals(arrived()))
      if (lists()) strictEqual(ent.token().parts.length, 3)
    }
  })

  add('a call that is told not to throw goes on after a part that failed, and throws what ends it', async () => {
    plan = atPart((n) => 2 === n ? fail(500) : undefined)
    await (await opened(plainly())).send(FILE, undefined, { throw: false })
    ok(FILE.equals(arrived()))
    plan = atPart(() => fail(403))
    const err = await refused((await opened(plainly())).send(FILE, undefined, { throw: false }))
    strictEqual(err.status, 403)
  })

  add('explain says what the last request of an upload was, and what ended one', async () => {
    const explain: any = {}
    await (await opened(client(base))).send(FILE, undefined, { explain })
    const { pathname, search } = new URL(explain.fetchdef.url)
    strictEqual(pathname + search, asked.at(-1)!.req.url)
    plan = atPart(() => fail(403))
    const ctrl: any = { explain: {} }
    const err = await refused((await opened(plainly())).send(FILE, undefined, ctrl))
    strictEqual(ctrl.explain.err.message, err.message)
  })


  add('a part that keeps failing ends the call once the attempts are spent, and none counts for another', async () => {
    plan = atPart((n) => 2 <= n ? fail(500) : undefined)
    const ent = await opened(plainly({ session: { attempts: 3 } }))
    const err = await refused(ent.send(FILE))
    deepStrictEqual([err.status, roles().length, ent.token().offset], [500, 4, PART])
    plan = atPart((n) => 0 === n % 2 ? fail(500) : undefined)
    cleared()
    await ent.send(FILE)
    ok(FILE.equals(arrived()))
  })

  add('a refusal that asks for time gets it, but no more than a stall may take', async () => {
    const waited = async (opts: any, ways: Plan): Promise<number> => {
      const ent = await opened(plainly(opts))
      plan = ways
      const from = Date.now()
      await ent.send(FILE)
      ok(FILE.equals(arrived()))
      plan = {}
      return Date.now() - from
    }
    const asking = (say: Said) => [atPart((n) => 2 === n ? say : undefined), ...(completes() ? [atEnd((n) => 1 === n ? say : undefined)] : [])]
    for (const way of asking(fail(503, { 'retry-after': '1' }))) {
      const second = await waited({}, way)
      ok(990 <= second && second < 20000, String(second))
    }
    for (const way of [...asking(fail(429, { 'retry-after': '60' })),
      ...(completes() ? [atEnd((n) => 1 === n ? { status: 202, headers: { 'retry-after': '60' } } : undefined)] : [])]) {
      const brief = await waited({ idle: 300 }, way)
      ok(290 <= brief && brief < 20000, String(brief))
    }
  })

  add('a part that the API refuses ends the call at once, and leaves the token', async () => {
    for (const status of [400, 409, 422]) {
      const ent = await opened(plainly())
      plan = atPart((n) => 2 <= n ? fail(status) : undefined)
      const err = await refused(ent.send(FILE))
      // A link that is refused is asked for once more.
      deepStrictEqual([err.status, linked() ? gets.length : roles().length, ent.token().offset], [status, linked() ? 3 : 2, PART])
      plan = {}
      cleared()
      await ent.send(FILE)
      deepStrictEqual(roles(), flow(1))
      ok(FILE.equals(arrived()))
    }
  })

  add('an upload that is gone fails so, and says where the file may have arrived', async () => {
    const maybe = async (say: Plan): Promise<boolean> => {
      const ent = await opened(plainly())
      plan = say
      const err = await refused(ent.send(FILE))
      deepStrictEqual([err.code, [404, 410].includes(err.status)], ['binary_session_expired', true], err.message)
      return err.message.includes('may have arrived')
    }
    const gone = (role: string, from: number, status = 404): Plan => ({ api: (one, n, usual) =>
      role !== one ? undefined : from <= n ? fail(status) : from - 1 === n ? { ...usual(), lost: true } : undefined })
    strictEqual(await maybe({ api: (role, n) => 'part' === role && 2 === n ? fail(410) : undefined }), false)
    if (completes()) {
      strictEqual(await maybe(atEnd(() => fail(404))), false)
      strictEqual(await maybe(gone('complete', 2, 410)), true)
    }
    else {
      strictEqual(await maybe(gone('part', 4)), true)
    }
  })

  add('a call given up on ends at once, and leaves a token to go on by', async () => {
    const slow: Said = { wait: 3000 }
    const busy = fail(503, { 'retry-after': '20' })
    const ways: [(say: () => Said) => Plan, Said, number][] = [
      [(say) => atPart((n) => 2 === n ? say() : undefined), slow, PART],
      [(say) => atPart((n) => 2 === n ? say() : undefined), busy, PART],
      ...(completes() ? [[atEnd, slow, SIZE], [atEnd, busy, SIZE],
        [atEnd, { status: 202, headers: { 'retry-after': '20' } }, SIZE]] as [any, Said, number][] : []),
    ]
    for (const [way, answer, offset] of ways) {
      const stop = new AbortController()
      const ent = await opened(plainly())
      plan = way(() => {
        setTimeout(() => stop.abort(new Error('changed my mind')), 30)
        return answer
      })
      const from = Date.now()
      const err = await refused(ent.send(FILE, undefined, { signal: stop.signal }))
      deepStrictEqual([err.code, err.cause?.message, ent.token().offset], ['request_aborted', 'changed my mind', offset])
      ok(Date.now() - from < 2500)
      plan = {}
      cleared()
      await ent.send(FILE)
      deepStrictEqual(roles(), flow(offset / PART === 1 ? 1 : 3))
      ok(FILE.equals(arrived()))
    }
    const ent = await opened(client(base))
    strictEqual((await refused(ent.send(FILE, undefined, { signal: AbortSignal.abort() }))).code, 'request_aborted')
    deepStrictEqual(roles(), [])
  })


  add('a completion that fails for now goes again, alone', async () => {
    for (const answer of [() => fail(500), () => fail(429), () => fail(425), () => ({ lost: true }),
      (usual: () => Said) => ({ ...usual(), lost: true })]) {
      plan = atEnd((n, usual) => 1 === n ? answer(usual) : undefined)
      const ent = await opened(plainly())
      const data = ent.data()
      resolved(ent, await ent.send(FILE), data)
      deepStrictEqual(roles(), [...flow(), 'complete'])
    }
  }, completes)

  add('a completion that the API still works on is asked for again, as often as the attempts allow', async () => {
    const busy: Said = { status: 202, headers: { 'retry-after': '0' } }
    plan = atEnd((n) => n < 3 ? busy : undefined)
    const ent = await opened(client(base))
    const data = ent.data()
    resolved(ent, await ent.send(FILE), data)
    deepStrictEqual(roles(), [...flow(), 'complete', 'complete'])
    // One that goes on so leaves the token, by which the upload ends later.
    plan = atEnd(() => busy)
    const slow = await opened(client(base, { session: { attempts: 2 } }))
    const err = await refused(slow.send(FILE))
    deepStrictEqual([err.code, err.status, err.message.includes('still works'), slow.token().offset, roles()],
      ['binary_session_conflict', 202, true, SIZE, [...flow(), 'complete']])
    // An answer that names no time to wait is the completion's.
    plan = atEnd((_n, usual) => ({ ...usual(), status: 202 }))
    cleared()
    const last = slow.data()
    resolved(slow, await slow.send(FILE), last)
    deepStrictEqual(roles(), ['complete'])
    plan = atEnd((_n, usual) => {
      const said = usual()
      return { ...said, headers: { ...said.headers, 'retry-after': '60' } }
    })
    await (await opened(client(base))).send(FILE)
    deepStrictEqual(roles(), flow())
  }, completes)

  add('a completion that answers nothing leaves the upload its record', async () => {
    plan = atEnd((_n, usual) => {
      usual()
      return { status: 204 }
    })
    const ent = await opened(client(base))
    const data = ent.data()
    strictEqual(await ent.send(FILE), ent)
    deepStrictEqual(ent.data(), data)
  }, () => completes() && null == facts().complete.entity)

  add('a completion gets a value of the record as that is, a list of its own too', async () => {
    const { complete } = facts()
    const labels = ['a', 'b']
    plan = { record: () => ({ labels }) }
    await stating({ complete: { ...complete, fields: { ...complete.fields, labels: 'labels' } } }, async () => {
      await (await opened(client(base))).send(FILE)
      deepStrictEqual(asked.at(-1)!.args.labels, labels)
    })
  }, completes)

  add('a completion that is refused for no part that is missing fails as it was refused', async () => {
    for (const status of [400, 409, 422, 401, 403]) {
      plan = atEnd(() => fail(status))
      const ent = await opened(plainly())
      const err = await refused(ent.send(FILE))
      const asks = null != facts().held && ![401, 403].includes(status)
      deepStrictEqual([err.code, err.status, roles()], ['request_status', status, [...flow(), ...(asks ? ['held'] : [])]])
      strictEqual(ent.token().offset, SIZE)
    }
  }, completes)

  add('a part that the API does not hold goes again where its completion is refused', async () => {
    for (const lost of [[1], [0, 2], [2]]) {
      plan = losing(lost)
      const ent = await opened(plainly())
      const data = ent.data()
      // What a list before this call told its control is nothing to the list of the parts.
      resolved(ent, await ent.send(FILE, undefined, { paging: { hasMore: true } }), data)
      deepStrictEqual(roles(), [...flow(), 'held', ...lost.map(() => 'part'), 'complete'])
      deepStrictEqual(latest().parts.slice(3 - lost.length).map(({ offset }) => offset / PART), lost)
      ok(FILE.equals(arrived()))
      if (lists()) deepStrictEqual(ent.token().parts, entries())
    }
  }, holds)

  add('the API\'s own list of the parts is read by what it says of each, however it spells that', async () => {
    const all = (record: any, change: (name: string, value: any) => [string, any]) =>
      Object.fromEntries(Object.entries(record).map(([name, value]) => change(name, value)))
    const after = (value: any) => 'number' === typeof value ? value + 1 :
      String(value).replace(/\d+$/, (n) => String(Number(n) + 1))
    const ways: ((record: any) => any)[] = [
      // Each text as an entity tag that is marked as weak.
      (record) => all(record, (name, value) => [name, 'string' === typeof value ? 'W/"' + value + '"' : value]),
      // Within another record, by names of its own.
      (record) => ({ about: all(record, (name, value) => ['its_' + name, value]) }),
      // Without what is null, and with what the next part has.
      (record) => ({ ...all(record, (name, value) => [name, value ?? undefined]),
        ...all(record, (name, value) => ['next_' + name, null == value ? undefined : after(value)]) }),
    ]
    for (const spelt of ways) {
      const beside = { kind: 'part', until: null }
      plan = { spelt, beside, ...atEnd(() => fail(400)) }
      strictEqual((await refused((await opened(plainly())).send(FILE))).code, 'request_status')
      deepStrictEqual(roles(), [...flow(), 'held'])
      plan = { spelt, beside, ...losing([1]) }
      await (await opened(plainly())).send(FILE)
      deepStrictEqual([roles(), latest().parts.at(-1)!.offset], [[...flow(), 'held', 'part', 'complete'], PART])
    }
  }, () => holds() && lists())

  add('the API\'s own list of the parts is read to its end where the paging feature is on', async () => {
    plan = { ...losing([2]), page: 1 }
    await (await opened(client(base, {}, {}, { ...unretried(), ...turnedOn({ paging: {} }) }))).send(FILE)
    deepStrictEqual(roles(), [...flow(), 'held', 'held', 'part', 'complete'])
    // Its first page alone names fewer than there are, and those that it does not go again.
    plan = { ...losing([2]), page: 1 }
    await (await opened(client(base, {}, {}, { ...unretried(), paging: { active: false } }))).send(FILE)
    deepStrictEqual(roles(), [...flow(), 'held', 'part', 'part', 'complete'])
    // One that names another page for ever, each of its own, is asked for as often as there are parts.
    plan = { ...losing([2]), page: -1 }
    await (await opened(client(base, {}, {}, { ...unretried(), ...turnedOn({ paging: {} }) }))).send(FILE)
    deepStrictEqual(roles(), [...flow(), ...Array(3).fill('held'), 'part', 'part', 'complete'])
  }, () => holds() && featured('paging'))

  add('parts that the API does not hold are named as the API numbers them', () =>
    stating({ part: { ...facts().part, first: 7 } }, async () => {
      plan = losing([0, 2], Infinity)
      const { message } = await refused((await opened(plainly())).send(FILE))
      ok(message.includes(': 7, 9.'), message)
    }), holds)

  add('parts that the API does not hold when they went again are named, and the token stays', async () => {
    plan = losing([0, 2], Infinity)
    const ent = await opened(plainly())
    const err = await refused(ent.send(FILE))
    deepStrictEqual([err.code, err.status, err.cause?.code, err.cause?.status],
      ['binary_parts_incomplete', 400, 'request_status', 400])
    ok(err.message.includes(': ' + first() + ', ' + (first() + 2) + '.'), err.message)
    deepStrictEqual([roles(), ent.token().offset], [[...flow(), 'held', 'part', 'part', 'complete'], SIZE])
    plan = {}
    cleared()
    await ent.send(FILE)
    deepStrictEqual(roles(), ['complete', 'held', 'part', 'part', 'complete'])
    ok(FILE.equals(arrived()))
  }, holds)

  add('a token counts every part, also once one before the last went again', async () => {
    plan = losing([1], Infinity)
    const ent = await opened(plainly())
    await refused(ent.send(FILE))
    plan = losing([1])
    cleared()
    strictEqual(ent.token().offset, SIZE)
    await client(base)[current.accessor]().resume(ent.token()).send(FILE)
    deepStrictEqual(roles(), ['complete', 'held', 'part', 'complete'])
    ok(FILE.equals(arrived()))
  }, holds)

  add('a stream cannot give a part again that the API does not hold, but for its last', async () => {
    const sdk = plainly()
    const tape = () => sdk.binary.stream(streamed(FILE), { size: SIZE })
    plan = losing([2])
    await (await opened(sdk)).send(tape())
    deepStrictEqual(roles(), [...flow(), 'held', 'part', 'complete'])
    plan = losing([1])
    const ent = await opened(sdk)
    const err = await refused(ent.send(tape()))
    deepStrictEqual([err.code, err.status, err.message.includes('stream'), roles()],
      ['binary_parts_incomplete', 400, true, [...flow(), 'held']])
    plan = {}
    await ent.send(FILE)
    ok(FILE.equals(arrived()))
    // Its last one is still there after a completion that failed for now.
    const { api: lose } = losing([2], 2)
    plan = { api: (role, n, usual, req) => 'complete' === role && 1 === n ? fail(500) : lose!(role, n, usual, req) }
    await (await opened(sdk)).send(tape())
    deepStrictEqual(roles(), [...flow(), 'complete', 'held', 'part', 'complete'])
  }, () => holds() && has('stream'))

  add('a list of the parts that cannot be read leaves the refusal, and one that fails for now is asked again', async () => {
    plan = { api: (role) => 'held' === role ? fail(403) : 'complete' === role ? fail(422) : undefined }
    const ent = await opened(plainly())
    deepStrictEqual([(await refused(ent.send(FILE))).status, roles()], [422, [...flow(), 'held']])
    const { api: lose } = losing([1])
    plan = { api: (role, n, usual, req) => 'held' === role && 1 === n ? fail(503) : lose!(role, n, usual, req) }
    await (await opened(plainly())).send(FILE)
    deepStrictEqual(roles(), [...flow(), 'held', 'complete', 'held', 'part', 'complete'])
  }, holds)

  add('a part whose answer lacks what the completion lists of it ends the call at once, naming that', async () => {
    const { item } = facts().complete
    plan = { bare: 2 }
    const ent = await opened(client(base))
    const err = await refused(ent.send(FILE))
    strictEqual(err.code, 'binary_session_conflict')
    ok([...textsOf(item), 'without a record'].some((text) => err.message.includes(text)), err.message)
    deepStrictEqual([roles(), ent.token().offset, ent.token().parts.length], [['part', 'part'], PART, 1])
    plan = {}
    cleared()
    await ent.send(FILE)
    deepStrictEqual(roles(), flow(1))
  }, () => lists() && (null == facts().complete.item ? !linked() :
    textsOf(facts().complete.item).some((text) => !text.includes('{'))))


  add('the operation that gives an upload up is called on its entity', async () => {
    const { op, action, args = [] } = facts().abort
    const began = opening()
    const names = args.filter((name: string) => name !== keyOf().name && null != began[name])
    for (const went of [0, 1]) {
      const ent = await stopped(once(), went)
      await ent[op]({ ...Object.fromEntries(names.map((name: string) => [name, began[name]])),
        ...(null == action ? {} : { $action: action }) })
      deepStrictEqual([roles(), latest().gone], [['abort'], true])
      strictEqual((await refused(ent.send(FILE))).code, 'binary_session_expired')
    }
  }, () => null != facts().abort)

  add('client.binary.abort() refuses the token of an entity, and says what gives its upload up', async () => {
    const token = (await stopped(once())).token()
    const { abort } = facts()
    for (const [fact, says] of [[abort, abort?.op + '(' + (null == abort?.action ? '' : '{ $action: \'' + abort.action + '\' }') + ')'],
      [undefined, 'no operation']]) {
      await stating({ abort: fact }, async () => {
        const err = await refused(client(base).binary.abort(token))
        deepStrictEqual([err.code, err.message.includes(null == fact ? 'no operation' : says), roles()],
          ['binary_resume_invalid', true, []], err.message)
      })
    }
  }, () => has('indirect'))


  add('a link that is refused is asked for once more in each part, and no link is used twice', async () => {
    plan = { far: (n) => [1, 3].includes(n) ? fail(403) : undefined }
    await (await opened(once())).send(FILE)
    deepStrictEqual([roles(), new Set(gets.map(({ url }) => url)).size, gets.length], [flow(-2), 5, 5])
    ok(FILE.equals(arrived()))
    plan = { far: (n) => 2 <= n ? fail(403) : undefined }
    const ent = await opened(plainly())
    const err = await refused(ent.send(FILE))
    deepStrictEqual([err.code, err.status, gets.length, ent.token().offset], ['binary_link_expired', 403, 3, PART])
    if (!featured('cache')) return
    plan = {}
    await (await opened(client(base, {}, {}, turnedOn({ cache: {} })))).send(FILE)
    strictEqual(new Set(gets.map(({ url }) => url)).size, 3)
  }, linked)

  add('a link that is gone is no upload that is gone', async () => {
    plan = { far: (n) => 2 <= n ? fail(410) : undefined }
    const ent = await opened(plainly())
    const err = await refused(ent.send(FILE))
    deepStrictEqual([err.code, err.status, gets.length, ent.token().offset], ['binary_link_expired', 410, 3, PART])
  }, linked)

  add('a part whose operation is the upload\'s own asks for its link each time, whatever the record holds', async () => {
    const { part: { entity: _entity, accessor: _accessor, ...part } } = facts()
    const [own] = pointsOf({ op: 'load' })
    const [{ links }] = pointsOf(facts().part)
    const record = {}
    place(record, links[0].url, far + '/parts/none')
    place(record, links[0].expires, inFuture(3600000))
    plan = { record: (role) => 'open' === role ? record : undefined }
    const before = own.links
    own.links = links
    try {
      // The completion then lists each answer whole, but for its link.
      const complete = completes() ? { ...facts().complete, item: undefined } : undefined
      await stating({ part: { ...part, args: [...(part.args ?? []), keyOf().name] }, complete }, async () => {
        const ent = await opened(client(base))
        await ent.send(FILE)
        deepStrictEqual([roles(), gets.length], [flow(), 3])
        ok(FILE.equals(arrived()))
        if (lists()) deepStrictEqual(ent.token().parts, entries())
      }, { load: Object.keys(part.fields) })
    }
    finally {
      own.links = before
    }
  }, () => linked() && 'load' === facts().part.op && true === facts().loads)

  add('a part is what its storage answered, also where its link has a completion of its own', async () => {
    const [link] = pointsOf(facts().part)[0].links
    const { complete } = link
    const { held: { op, fields } } = facts()
    link.complete = { op, fields: Object.fromEntries(Object.keys(fields).map((name) => [name, 'of'])) }
    try {
      const ent = await opened(client(base))
      plan = { beside: { of: latest().id } }
      await ent.send(FILE)
      deepStrictEqual(roles(), [...flow().flatMap((role) => 'part' === role ? [role, 'held'] : [role])])
      ok(FILE.equals(arrived()))
    }
    finally {
      link.complete = complete
    }
  }, () => linked() && holds() && facts().held.entity === facts().part.entity)

  add('nothing that an upload says, keeps or fails with shows a link, and no token holds one', async () => {
    const shown = async (over: any) => {
      const lines: any[] = []
      const line = (rec: any) => { lines.push(rec) }
      const logger = Object.fromEntries(['trace', 'debug', 'info', 'warn', 'error', 'fatal'].map((name) => [name, line]))
      const sdk = client(base, { session: { attempts: 1 } }, credentialed(over), { ...unretried(),
        ...turnedOn({ log: { logger }, debug: {}, telemetry: {}, audit: {} }) })
      const ent = await opened(sdk)
      plan = { far: (n, _usual, req) => 2 === n ? json({ reason: 'no place ' + req.url }, {}, 500) : undefined }
      const ctrl: any = { explain: {} }
      const err = await refused(ent.send(FILE, undefined, ctrl))
      ok(err.message.includes('no place'), err.message)
      return [JSON.stringify(ent.token()), quoted(err), [ctrl.explain, lines].map((one) => JSON.stringify(one)) + kept(sdk)]
        .map((text) => Array.from({ length: taken }, (_v, i) => signature(1 + i)).some((secret) => text.includes(secret)))
    }
    deepStrictEqual(await shown({}), [false, false, false])
    deepStrictEqual(await shown({ clean: { active: false } }), [false, true, true])
  }, linked)

  add('what the completion lists of a part is its whole answer less the link in it', () =>
    stating({ complete: { ...facts().complete, item: undefined } }, async () => {
      const ent = await opened(client(base))
      await ent.send(FILE)
      deepStrictEqual([ent.token().parts, entries().map(({ note }) => note)], [entries(), ['n1', 'n2', 'n3']])
    }), () => lists() && linked())


  add('the answer to a part keeps its link for the call that had it', async () => {
    const told: any[] = []
    const extend = [probing((step, ctx) => {
      if ('PreDone' === step && null != ctx.result?.resdata) told.push(ctx.result)
    })]
    await stating({ complete: { ...facts().complete, item: undefined } }, async () => {
      const ent = await opened(client(base, {}, { extend }))
      told.length = 0
      await ent.send(FILE)
      const { url } = pointsOf(facts().part)[0].links[0]
      strictEqual(told.filter(({ resdata }) => String(valueAt(resdata, url)).startsWith(far)).length, 3)
    })
  }, () => lists() && linked())


  // The keys that a call of an operation goes by. What a link moves is a write as well.
  const keyed = ({ entity, op, action }: any) =>
    (entity ?? current.entity) + '.' + op + (null == action ? '' : ':' + action)
  const writes = (op: any) => ['create', 'update', 'patch'].includes(op.op) ? op : { ...op, op: 'update' }

  add('each part is a call of its own operation, as is the completion', async () => {
    const sdk = client(base, {}, {}, { ...unretried(), ...turnedOn({ metrics: {}, audit: {} }) })
    const ent = await opened(sdk)
    const before = sdk._audit.records.length
    plan = atPart((n) => 2 === n ? fail(500) : undefined)
    await ent.send(FILE)
    const { part, complete } = facts()
    const filed = (op: any, outcome = 'ok') => [op.entity ?? current.entity, op.op, op.action, outcome]
    deepStrictEqual(sdk._audit.records.slice(before).map(({ entity, op, action, outcome }: any) => [entity, op, action, outcome]),
      [filed(writes(part)), filed(writes(part), 'error'), filed(writes(part)), filed(writes(part)),
        ...(completes() ? [filed(complete)] : [])])
    const { count, err, bytes } = sdk._metrics.ops[keyed(writes(part))]
    // A part that the API refused was sent as well.
    deepStrictEqual([count, err, bytes.written], [4, 1, SIZE + PART])
  }, () => featured('metrics') && featured('audit'))

  // Clients that name some operations, and refuse any other.
  const policed = async (sdk: (keys: string[], opts: any) => any, code: string) => {
    const { part, complete } = facts()
    let calls = 0
    const extend = [probing((step) => { if ('PrePoint' === step) calls++ })]
    const others = [{ op: 'create' }, { op: 'load' }, ...(completes() ? [complete] : [])].map(keyed)
    const own = [...new Set([keyed(part), ...(linked() ? [keyed(writes(part))] : [])])]
    for (const keys of [[], ...(1 < own.length ? own.map((key) => [key]) : []), own]) {
      const ent = await opened(sdk([...others, ...keys], { extend }))
      calls = 0
      const sending = ent.send(FILE)
      if (own.length === keys.length) {
        await sending
        ok(FILE.equals(arrived()))
        continue
      }
      strictEqual((await refused(sending)).code, code)
      deepStrictEqual([roles(), gets.length, ent.token().offset, calls], [[], 0, 0, 1])
    }
  }
  const apart = () => !['create', 'load'].map((op) => current.entity + '.' + op).includes(keyed(facts().part).split(':')[0])

  add('an upload needs its part to be an operation that is allowed', () =>
    policed((op, opts) => client(base, {}, { allow: { op }, ...opts }), 'point_op_allow'), apart)

  add('an upload needs a rule of its part\'s operation', () =>
    policed((keys, opts) => client(base, {}, opts, turnedOn({ rbac: { deny: true, permissions: ['any'],
      rules: Object.fromEntries(keys.map((key) => [key, 'any'])) } })), 'rbac_denied'), () => apart() && featured('rbac'))

  add('write: false refuses an upload before any request', async () => {
    const token = (await stopped(once())).token()
    const sdk = client(base, { write: false })
    for (const ent of [await opened(sdk), sdk[current.accessor]().resume(token)]) {
      strictEqual((await refused(ent.send(FILE))).code, 'binary_denied')
    }
    deepStrictEqual(roles(), [])
  })

  add('the retry feature sends a part again by itself, which the upload does not count', async () => {
    const sdk = client(base, { session: { attempts: 1 } }, {}, turnedOn({ retry: { delay: { min: 1, max: 2 } } }))
    for (const source of [FILE, ...(has('stream') ? [sdk.binary.stream(streamed(FILE), { size: SIZE })] : [])]) {
      plan = atPart((n) => 2 === n ? fail(503) : undefined)
      await (await opened(sdk)).send(source)
      deepStrictEqual([roles(), gets.length], linked() ? [flow(), 4] : [flow(-1), 0])
      ok(FILE.equals(arrived()))
    }
  }, () => featured('retry'))

  add('the headers of the call go with each request of it, and its key with none', async () => {
    const ent = await opened(client(base, {}, {}, turnedOn({ idempotency: {} })))
    await ent.send(FILE, undefined, { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } })
    const keys = asked.map(({ req }) => req.headers['idempotency-key']).filter((key) => null != key)
    deepStrictEqual([asked.every(({ req }) => 'c1' === req.headers['x-call']), keys.includes('mine'), new Set(keys).size],
      [true, false, keys.length])
    ok(gets.every((req) => null == req.headers['x-call'] && null == req.headers['idempotency-key']))
  }, () => featured('idempotency'))

  add('an upload goes beside the features that hold or shape a request', async () => {
    const all = ['audit', 'cache', 'clienttrack', 'cost', 'debug', 'idempotency', 'metrics', 'paging', 'ratelimit',
      'retry', 'streaming', 'telemetry', 'timeout', 'validate']
    const ent = await opened(client(base, {}, authed(), turnedOn({ validate: { response: true } }, all)))
    const data = ent.data()
    resolved(ent, await ent.send(FILE), data)
    deepStrictEqual([roles(), sizes()], [flow(), [PART, PART, 600]])
  })

  add('what an upload leaves on its client and its calls does not grow with its parts', async () => {
    // Every list, map and set there, with how much it holds.
    const within = (at: any, name: string, seen: Set<any>): [string, number][] => {
      if (null == at || 'object' !== typeof at || seen.has(at)) return []
      seen.add(at)
      const size = Array.isArray(at) ? at.length : at instanceof Map || at instanceof Set ? at.size : Object.keys(at).length
      return [[name, size], ...Object.entries(at).flatMap(([key, value]) => within(value, name + '.' + key, seen))]
    }
    const left: any[] = []
    cut = 100
    for (const count of [3, 12]) {
      await stating({ size: { part: cut } }, async () => {
        const outs: any[] = []
        const extend = [probing((step, ctx) => { if ('PreDone' === step) outs.push(ctx.out) })]
        const sdk = client(base, {}, authed({ extend }))
        const ent = await opened(sdk)
        outs.length = 0
        file = FILE.subarray(0, count * cut)
        await ent.send(file)
        strictEqual(sizes().length, count)
        left.push([within(sdk, 'sdk', new Set()), within(outs[count - 1], 'out', new Set())])
      })
    }
    deepStrictEqual(left[1], left[0])
  })

  add('a plugin that an upload needs is named before any request, and no other is needed', async () => {
    const token = (await stopped(once())).token()
    for (const name of ['session-parts', 'digest', 'indirect']) {
      const sdk = client(base)
      const ent = await opened(sdk)
      delete sdk._binary._plugins[name]
      if (!needed().includes(name)) {
        await ent.send(FILE)
        ok(FILE.equals(arrived()))
        continue
      }
      const calls = [() => ent.send(FILE), ...('session-parts' !== name ? [] :
        [async () => ent.token(), async () => sdk[current.accessor]().resume(token)])]
      for (const call of calls) {
        const err = await refused(call())
        deepStrictEqual([err.code, err.message.includes(name), roles()], ['binary_feature_inactive', true, []])
      }
    }
    // A hash of the whole file is one that no part states.
    const { complete } = facts()
    if (!completes() || hashed()) return
    await stating({ complete: { ...complete, fields: { ...complete.fields, 'x-sum': '{sha256}' } } }, async () => {
      const sdk = client(base)
      const ent = await opened(sdk)
      delete sdk._binary._plugins.digest
      const err = await refused(ent.send(FILE))
      deepStrictEqual([err.code, err.message.includes('digest'), roles()], ['binary_feature_inactive', true, []])
    })
  })


  // Test mode: no listener. The mock takes the parts, and puts them together.
  const mock = (sdk: any) => sdk._features.find((one: any) => 'test' === one.name)
  const beside = () => [facts().complete?.entity, facts().slot?.entity].filter((name) => null != name)
  const offline = (opts: any = {}, entity: any = Object.fromEntries(beside().map((name) => [name, { p1: {} }]))) =>
    (ProjectNameSDK as any).test({ entity }, atPath({ feature: { binary: { active: true, ...opts }, ...unretried() } }))
  const naming = (id: string) => Object.fromEntries(beside().map((name) => [name + '_id', id]))
  const oneTry = { session: { attempts: 1 } }
  const began = async (sdk: any, more: any = {}): Promise<any> => {
    const ent = sdk[current.accessor]()
    const data = { ...opening(), ...more }
    if ('string' === typeof facts().size.part) place(data, facts().size.part, cut)
    await ent.create(data)
    return ent
  }

  // What the mock is asked. The nth of it is lost, on its way there or its answer on the way back.
  const watched = (sdk: any, nth = 0, late = false): string[] => {
    const seen: string[] = []
    const inner = sdk._utility.fetcher
    sdk._utility.fetcher = async (ctx: any, url: string, def: any) => {
      const [role = ctx.op.name] = ['part', 'complete', 'held'].filter((one) => {
        const { entity = current.entity, op, action } = facts()[one] ?? {}
        return entity === ctx.op.entity && op === ctx.op.name && action === ctx.point?.select?.$action
      })
      if (nth !== seen.push(true === def.transfer?.leg ? 'link' : role)) return inner(ctx, url, def)
      if (late) await inner(ctx, url, def)
      return ctx.error('lost', 'The connection was lost')
    }
    return seen
  }
  const legs = (names: string[]) => names.flatMap((name) => 'part' === name && linked() ? [name, 'link'] : [name])
  // Which request has the bytes of a part, by its index.
  const bytesOf = (index: number) => (linked() ? 2 : 1) * (1 + index)

  // Runs with a slot for the file, where the API names none, and reads what the mock has there.
  const slotted = (run: (inSlot: (sdk: any, ent: any, beside?: string) => any[]) => Promise<void>) => {
    const slot = { action: 'whole', ...facts().slot }
    return stating({ slot }, () => run((sdk, ent, beside = 'p1') => {
      const { entity = current.entity, action } = slot
      const id = entity === current.entity ? ent.data()[keyOf().field] : beside
      const { size, etag } = mock(sdk).slots()[entity]?.[id]?.[action] ?? {}
      return [size, etag]
    }))
  }
  const whole = (bytes: Buffer) =>
    [bytes.byteLength, '"' + createHash('sha256').update(bytes).digest('hex').slice(0, 32) + '"']

  // A token that counts a part which the mock never had.
  const claiming = (token: any, bytes: Buffer) => {
    const { item } = facts().complete ?? {}
    const entry = null == item ? { id: 'none' } : 'string' === typeof item ? 'none' :
      Object.fromEntries(Object.keys(item).map((name) => [name, 'none']))
    return { ...token, offset: 2 * PART, size: bytes.byteLength,
      sha256: createHash('sha256').update(bytes.subarray(0, 2 * PART)).digest('base64'),
      ...(lists() ? { parts: [...token.parts, entry] } : {}) }
  }

  add('in test mode a file goes in parts to the mock, and the slot that the upload is for has it', () =>
    slotted(async (inSlot) => {
      const item = { tag: 'header:x-tag', name: 'part.name', number: '{number}' }
      for (const complete of new Set([facts().complete, undefined, ...(lists() ? [{ ...facts().complete, item }] : [])])) {
        await stating({ complete }, async () => {
          for (const size of [SIZE, PART, 700, ...(ranged() ? [] : [0])]) {
            file = FILE.subarray(0, size)
            const sdk = offline()
            const ent = await began(sdk)
            const data = ent.data()
            const seen = watched(sdk)
            const answer = await ent.send(file)
            deepStrictEqual([seen, inSlot(sdk, ent), ent.data()], [legs(flow()), whole(file), data])
            const { entity } = complete ?? {}
            if (null == entity) strictEqual(answer, ent)
            else deepStrictEqual([answer.name, answer.data()[keyOf(entity).field]], [entity, 'p1'])
          }
        })
      }
      strictEqual(asked.length + gets.length, 0)
    }))

  add('in test mode a file goes nowhere where the model names no slot for it', () => stating({ slot: undefined }, async () => {
    const sdk = offline()
    await (await began(sdk)).send(FILE)
    deepStrictEqual(mock(sdk).slots(), {})
  }))

  add('in test mode an upload that failed goes on by its token, at the mock that holds it', () => slotted(async (inSlot) => {
    const sdk = offline(oneTry)
    const ent = await began(sdk)
    watched(sdk, bytesOf(1))
    strictEqual((await refused(ent.send(FILE))).code, 'lost')
    const token = ent.token()
    deepStrictEqual([token.offset, inSlot(sdk, ent)], [PART, [undefined, undefined]])
    const strangers = offline()[current.accessor]().resume(token)
    strictEqual((await refused(strangers.send(FILE))).code, 'binary_session_expired')
    const next = sdk[current.accessor]().resume(token)
    await next.send(FILE)
    deepStrictEqual(inSlot(sdk, next), whole(FILE))
  }))

  add('in test mode a part that is sent again takes the place of the one before', () => slotted(async (inSlot) => {
    const sdk = offline()
    const ent = await began(sdk)
    const seen = watched(sdk, bytesOf(1), true)
    await ent.send(FILE)
    deepStrictEqual([seen, inSlot(sdk, ent)], [legs(flow(-1)), whole(FILE)])
  }))

  add('in test mode the last part ends an upload that no operation completes, and another file can come', () =>
    slotted((inSlot) => stating({ complete: undefined }, async () => {
      const sdk = offline(oneTry)
      const ent = await began(sdk)
      const sends = (bytes: Buffer) => {
        const next = sdk[current.accessor]()
        next.data(ent.data())
        return next.send(bytes)
      }
      await sends(FILE)
      deepStrictEqual(inSlot(sdk, ent), whole(FILE))
      // Its last part alone is no file.
      const other = Buffer.from(FILE).reverse()
      await sdk[current.accessor]().resume(claiming(ent.token(), other)).send(other)
      deepStrictEqual(inSlot(sdk, ent), whole(FILE))
      // One that fails leaves parts there, as many as the next has, or more.
      let there = FILE
      for (const next of [other.subarray(0, PART + 1), other.subarray(0, 10)]) {
        watched(sdk, bytesOf(2))
        await refused(sends(FILE))
        deepStrictEqual(inSlot(sdk, ent), whole(there))
        await sends(next)
        there = next
        deepStrictEqual(inSlot(sdk, ent), whole(there))
      }
    })))

  add('in test mode uploads that run beside each other do not mix', () => slotted(async (inSlot) => {
    const other = Buffer.from(FILE).reverse()
    const sdk = offline(oneTry, Object.fromEntries(beside().map((name) => [name, { p1: {}, p2: {} }])))
    const stopped = async (id: string, bytes: Buffer) => {
      const ent = await began(sdk, naming(id))
      watched(sdk, bytesOf(2))
      await refused(ent.send(bytes))
      return ent
    }
    const one = await stopped('p1', other)
    const two = await stopped('p2', FILE)
    // An upload of another entity can have the key of this one.
    const own = current
    current = UPLOADS.find(({ entity }) => entity !== own.entity) ?? own
    if (own !== current) await began(sdk, { [keyOf().field]: one.data()[keyOf(own.entity).field] })
    current = own
    await sdk[current.accessor]().resume(one.token()).send(other)
    deepStrictEqual([inSlot(sdk, one), inSlot(sdk, two, 'p2')], [whole(other), [undefined, undefined]])
    await sdk[current.accessor]().resume(two.token()).send(FILE)
    deepStrictEqual([inSlot(sdk, one), inSlot(sdk, two, 'p2')], [whole(other), whole(FILE)])
  }))

  add('in test mode a completion before every part is there is refused, and those that the list lacks go again', () =>
    slotted(async (inSlot) => {
      const { part, complete } = facts()
      const { list: _list, item: _item, ...unlisted } = complete
      for (const more of [{}, { part: { ...part, first: 0 }, complete: unlisted }]) {
        await stating(more, async () => {
          const sdk = offline(oneTry)
          const ent = await began(sdk)
          watched(sdk, bytesOf(1))
          await refused(ent.send(FILE))
          const next = sdk[current.accessor]().resume(claiming(ent.token(), FILE))
          const seen = watched(sdk)
          if (holds()) {
            await next.send(FILE)
            deepStrictEqual([seen, inSlot(sdk, next)], [[...legs(flow(2)), 'held', ...legs(flow(2))], whole(FILE)])
            return
          }
          const err = await refused(next.send(FILE))
          deepStrictEqual([err.status, err.message.includes('has 2 of its 3 parts')], [400, true], err.message)
          deepStrictEqual([seen, inSlot(sdk, next)], [legs(flow(2)), [undefined, undefined]])
        })
      }
    }), completes)

  add('in test mode a completion whose answer is lost finds the upload gone, and the file is there', () => slotted(async (inSlot) => {
    const sdk = offline()
    const ent = await began(sdk)
    watched(sdk, legs(flow()).length, true)
    const err = await refused(ent.send(FILE))
    deepStrictEqual([err.code, err.message.includes('may have arrived')], ['binary_session_expired', true])
    deepStrictEqual(inSlot(sdk, ent), whole(FILE))
  }), completes)

  add('in test mode an upload that was given up is gone', async () => {
    const { op, action } = facts().abort
    const gives = null == action ? {} : { $action: action }
    const sdk = offline(oneTry)
    const ent = await began(sdk)
    watched(sdk, bytesOf(1))
    await refused(ent.send(FILE))
    const token = ent.token()
    await ent[op](gives)
    strictEqual((await refused(sdk[current.accessor]().resume(token).send(FILE))).code, 'binary_session_expired')
    // Another can have the key of one that is gone.
    const key = { [keyOf().field]: 'again' }
    await (await began(sdk, key))[op](gives)
    await (await began(sdk, key)).send(FILE)
    // One can go while the bytes of a part are on their way, which are then no file.
    const late = offline(oneTry)
    const one = await began(late)
    const inner = late._utility.fetcher
    let count = 0
    late._utility.fetcher = async (ctx: any, url: string, def: any) => {
      if (bytesOf(1) === ++count) {
        const other = late[current.accessor]()
        other.data(one.data())
        await other[op](gives)
      }
      return inner(ctx, url, def)
    }
    strictEqual((await refused(one.send(FILE))).code, 'binary_session_expired')
    deepStrictEqual(mock(late).slots(), {})
  }, () => null != facts().abort)

  add('in test mode a create says the size of the parts where the API does, and no other record is changed', async () => {
    const { size } = facts()
    for (const [limits, part] of [[{}, 8388608], [{ max: 5000 }, 5000]] as [any, number][]) {
      await stating({ size: { part: size.part, ...limits } }, async () => {
        const ent = offline()[current.accessor]()
        await ent.create(opening())
        strictEqual(valueAt(ent.data(), size.part), part)
        await ent.send(FILE)
      })
    }
    strictEqual(valueAt((await began(offline())).data(), size.part), PART)
    if (true !== facts().loads) return
    const seed = opening()
    place(seed, size.part, 700)
    const ent = offline({}, { [current.entity]: { p1: seed, p2: opening() } })[current.accessor]()
    await ent.load({ ...opening(), [keyOf().name]: 'p1' })
    strictEqual(valueAt(ent.data(), size.part), 700)
    await ent.load({ ...opening(), [keyOf().name]: 'p2' })
    strictEqual(valueAt(ent.data(), size.part), undefined)
  }, () => 'string' === typeof facts().size?.part)

  add('in test mode a completion answers a record that is there: the one that the upload names, else the first', async () => {
    const { entity } = facts().complete
    const kept = { p1: {}, p2: {} }
    const sdk = offline({}, { [entity]: kept })
    for (const [name, id] of [['p2', 'p2'], ['p9', 'p1'], [undefined, 'p1']]) {
      const answer = await (await began(sdk, { [entity + '_id']: name })).send(FILE)
      deepStrictEqual([answer.data()[keyOf(entity).field], Object.keys(kept)], [id, ['p1', 'p2']])
    }
    const err = await refused((await began(offline({}, {}))).send(FILE))
    deepStrictEqual([err.status, err.message.includes('no ' + entity)], [400, true], err.message)
  }, () => null != facts().complete?.entity)

  add('in test mode a call of the same operations that the caller makes is answered as any, and changes no upload', () =>
    slotted(async (inSlot) => {
      const { part, complete } = facts()
      const sdk = offline()
      const ent = await began(sdk, naming('p1'))
      for (const { entity = current.entity, op, action, fields = {} } of [part, ...(completes() ? [complete] : [])]) {
        if ('create' !== op) continue
        const { data } = needs(pointsOf({ entity, op, action })[0])
        const named = Object.entries<string>(fields).filter(([, path]) => !path.includes('{'))
          .map(([name, path]) => [name, valueAt(ent.data(), path)])
        const listed = null == complete?.list ? {} : { [complete.list]: [] }
        const other = sdk[accessors(sdk)[entity]]()
        const own = entity === current.entity ? ent.data() : {}
        strictEqual(await other.create({ ...data, ...own, ...listed, ...Object.fromEntries(named),
          ...(null == action ? {} : { $action: action }) }), other)
      }
      deepStrictEqual(inSlot(sdk, ent), [undefined, undefined])
      await ent.send(FILE)
      deepStrictEqual(inSlot(sdk, ent), whole(FILE))
    }))

  for (const { entity, accessor } of UPLOADS) {
    current = { entity, accessor }
    const lacks = needed().find((name) => !has(name))
    if (null != lacks) {
      test(entity + ': an upload is refused for the plugin that this SDK lacks', () => counted(async () => {
        current = { entity, accessor }
        const err = await refused((await opened(client(base))).send(FILE))
        deepStrictEqual([err.code, err.message.includes(lacks), roles()], ['binary_feature_inactive', true, []])
      }))
      continue
    }
    for (const { name, run, of } of CASES) {
      if (!of()) continue
      test(entity + ': ' + name, () => counted(async () => {
        current = { entity, accessor }
        const { size } = facts()
        await stating({ size: 'string' === typeof size?.part ? size : { part: PART } }, run)
        deepStrictEqual(wrong, [])
      }))
    }
  }
})
