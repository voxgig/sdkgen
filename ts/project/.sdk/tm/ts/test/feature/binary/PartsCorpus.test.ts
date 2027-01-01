import type { Got, Kind } from './CorpusSupport'
import type { PartsWorld } from './PartsUploads'

import { isDeepStrictEqual } from 'node:util'

import { place } from '../../utility/index'
import { inFuture, signature } from './BinarySupport'
import {
  bytesOf, changed, differs, filledIn, lacksOf, note, ORIGIN, recorded, runSections, runSteps,
} from './CorpusSupport'
import {
  ACCESSOR, argsOf, argumentsFor, factsOf, HASHES, keyOf, kindOf, openingOf, pointOf, recordOf, stating, textsOf,
  uploadsFor, valueOf, valuesOf, wordOf,
} from './PartsUploads'


// The shared cases of a file that an entity sends in numbered parts. Each runs on every
// upload of this SDK that it is for, with what it states in place of the model's facts.

// The bytes of the file that a form has under a name.
function fileIn(body: Buffer, field: string): Buffer {
  const from = body.indexOf('\r\n\r\n', body.indexOf('; name="' + field + '"')) + 4
  return body.subarray(from, body.indexOf('\r\n' + body.subarray(0, body.indexOf('\r\n')), from))
}


function check(world: PartsWorld, want: any, got: Got): boolean {
  const { entity, kase } = world
  const wrong = (what: string) => note(world, 'wire', what)
  const role = 'ask' === want.op ? 'part' : want.op
  const n = want.part ?? kase.file.parts.length
  const { offset, size } = valuesOf(world, n)
  const isPart = (bytes: Buffer) => {
    if (!bytes.equals(bytesOf(world, { from: offset, size }))) wrong('its ' + bytes.length + ' byte(s) are not part ' + n)
  }
  if ('leg' === role) {
    differs(got, { url: world.url, method: 'PUT' }, 'it').forEach(wrong)
    isPart(got.body)
    return true
  }
  const args = argsOf(world, role, n)
  const point = pointOf(world, role, args)
  const { origin, pathname, searchParams } = new URL(got.url)
  const path = (point?.parts ?? []).map((part: string) =>
    part.replace(/^\{(.+)\}$/, (_all, name) => encodeURIComponent(args[name])))
  differs({ method: got.method, url: origin + pathname },
    { method: point?.method, url: ORIGIN.api + '/' + path.join('/') }, 'it').forEach(wrong)

  const { kind, field } = factsOf(entity).part.bytes
  if ('part' === want.op) isPart('raw' === kind ? got.body : fileIn(got.body, field))
  const json = 0 < got.body.length && /^application\/json/.test(got.headers['content-type'] ?? '') ? JSON.parse(String(got.body)) : {}
  for (const [name, value] of Object.entries<any>(args).filter(([name]) => !point?.parts.includes('{' + name + '}'))) {
    const [query, header] = ['query', 'header'].map((kind) => point?.args?.[kind]?.find((arg: any) => name === arg.name))
    const is = null != query ? searchParams.get(query.orig ?? name) :
      null != header ? got.headers[(header.orig ?? name).toLowerCase()] : json[name]
    if ('#ANY' === value ? null == is : !isDeepStrictEqual(is, null == query && null == header ? value : String(value))) {
      wrong('its ' + name + ' is ' + JSON.stringify(is) + ', not ' + JSON.stringify(value))
    }
  }
  return false
}


// What the API answers, where the case does not say it: a part with values for the
// completion to list, which a link's bytes are answered with in part.
function reply(world: PartsWorld, { req, res }: any): any {
  const { entity, entries } = world
  if (null == res.record && (null != res.status || null != res.body)) return res
  const { complete, part } = factsOf(entity)
  const role = 'ask' === req.op ? 'part' : req.op
  const tags = (n: number) => Object.fromEntries(textsOf(complete?.item)
    .filter((path) => path.startsWith('header:')).map((path) => [path.slice(7), '"tag-' + n + '"']))
  if ('leg' === role) return { headers: tags(world.asked) }

  const point = pointOf(world, role, 'open' === role ? world.opening : argsOf(world, role, req.part ?? 0))
  const { field } = keyOf(entity)
  if ('open' === role) {
    Object.assign(world, { uploads: world.uploads + 1, entries: [], made: undefined })
    world.record = recordOf(world, 'up-' + world.uploads, res.record)
  }
  if ('load' === role) world.record = { ...world.opening, ...recordOf(world, world.record[field], res.record) }
  if ('complete' === role) {
    world.made = changed(null == complete.entity ? { ...world.record, title: 'finished' } :
      { [keyOf(complete.entity).field]: 'made-1', title: 'finished' }, res.record ?? {})
    return { ...res, ...recorded(point, world.made, res.headers) }
  }
  if ('held' === role) {
    // The API lists its parts in records of its own, with their tags bare of quotes. It
    // gives the number of each only where the completion lists nothing.
    const records = res.record ?? res.parts.map((n: number) => null == complete?.list ? { no: valuesOf(world, n).number } :
      'object' === typeof entries[n] ? entries[n] : { tag: entries[n] })
    return recorded(point, null != res.record ? records : JSON.parse(JSON.stringify(records).replace(/\\"/g, '')), res.headers)
  }
  if ('part' !== role) return recorded(point, world.record, res.headers)

  const n = world.asked += 1
  const record: any = null == complete && null == part.entity ? { ...world.record, note: 'n' + n } : { id: 'part-' + n, note: 'n' + n }
  textsOf(complete?.item).filter((path) => !/[{:]/.test(path) && 'id' !== path).forEach((path) => place(record, path, 'value-' + n))
  const headers: any = tags(n)
  const at = (path: string) => path.startsWith('header:') ? headers[path.slice(7)] : valueOf(path, valuesOf(world, req.part), record)
  entries[req.part] = null == complete?.item ? { ...record } : 'string' === typeof complete.item ? at(complete.item) :
    Object.fromEntries(Object.entries<string>(complete.item).map(([name, path]) => [name, at(path)]))
  if (null == complete && null == part.entity) world.made = record
  if ('ask' === req.op) {
    const { url, expires } = point.links.find((one: any) => 'write' === one.dir && part.bytes.slot === one.slot)
    world.url = ORIGIN.far + '/parts/' + n + '?sig=' + signature(n)
    place(record, url, world.url)
    if (null != expires) place(record, expires, inFuture(3600000))
  }
  return recorded(point, record, headers)
}


// A new client's entity stands for the upload that there is.
function begin(world: PartsWorld): void {
  world.ent = world.client[ACCESSOR[world.entity]]()
  if (null != world.record) world.ent.data({ ...world.opening, ...world.record })
}


// In test mode a mock holds records of each entity that an upload's file can go to.
function mocked({ entity }: PartsWorld, { empty, ...one }: any): any {
  const { complete, slot } = factsOf(entity)
  const others = [complete?.entity, slot?.entity].filter((name) => null != name && true !== empty)
  return { ...one, entity: Object.fromEntries(others.map((name) => [name, { p1: {}, p2: {} }])) }
}


async function call(world: PartsWorld, step: any, ctrl: any): Promise<any> {
  const { client, entity, opening, kase } = world
  const { part, complete, abort } = factsOf(entity)
  const named = (names: string[]) => Object.fromEntries(names.filter((name) => null != opening[name]).map((name) => [name, opening[name]]))
  const { name, field } = keyOf(entity)
  world.before = undefined
  if ('open' === step.do) {
    world.record = undefined
    await world.ent.create(changed(opening, step.give ?? {}), ctrl)
    world.record = world.record ?? world.ent.data()
    world.records[world.record[field]] = world.record
    return
  }
  // A step can name another upload, by what it loads or by its match.
  const key = { ...step.give, ...step.match }[name]
  if (null != key) world.record = { ...world.records[key], [field]: key }
  if ('load' === step.do) {
    await world.ent.load({ ...named(argumentsFor(entity, 'load')), [name]: world.record[field], ...step.give }, ctrl)
    return
  }
  if ('give up' === step.do) {
    return world.ent[abort.op]({ ...named(abort.args ?? []), ...(null == abort.action ? {} : { $action: abort.action }) }, ctrl)
  }
  if ('abort' === step.do) {
    return client.binary.abort(world.token, ctrl)
  }
  if (null != step.token) {
    world.ent = client[ACCESSOR[entity]]().resume(changed(world.token, step.token))
  }
  if (null != step.match) world.ent.match({ ...opening, ...world.ent.match(), ...step.match })
  if (null != step.data) world.ent.data(changed(world.ent.data(), step.data))
  kase.file.parts = step.parts ?? kase.file.parts
  // A link is asked for each part before its bytes go, and nothing completes an upload that
  // its last part ends.
  const linked = 'link' === part.bytes.kind
  world.wire = world.wire.filter(({ req }) => 'complete' !== req.op || null != complete).flatMap(({ req, res }) => {
    const leg = { req: { op: 'leg', part: req.part, headers: { 'content-type': '#ANY' } }, res }
    return 'leg' === req.op ? [leg] : linked && 'part' === req.op ? [{ req: { ...req, op: 'ask' } }, leg] :
      [{ req: { ...req, op: linked || 'ask' !== req.op ? req.op : 'part' }, res }]
  })
  const held = world.ent.data()
  const { name: called, type, ...cut } = step.source ?? {}
  const bytes = bytesOf(world, { size: kase.file.size, ...cut })
  const answer = await world.ent.send(null == called ? bytes : client.binary.bytes(bytes, { name: called, type }), step.opts, ctrl)
  world.before = held
  return answer
}


// What send() leaves: the token, the entity that it answers, and in test mode the file.
function outcome(world: PartsWorld, out: any, got: any, token: any): string[] {
  const { client, ent, entity, kase, records, entries, before, made } = world
  const { part, complete, slot } = factsOf(entity)
  const { field } = keyOf(entity)
  const wrong = differs(token, out.token, 'the token')
  const is = (what: string, value: any, want: any) => {
    if (!isDeepStrictEqual(value, want)) wrong.push(what + ' is ' + JSON.stringify(value) + ', not ' + JSON.stringify(want))
  }
  if (null != out.token?.offset && 0 < entries.length) {
    const went = kase.file.parts.filter((_size: number, n: number) => valuesOf(world, n).offset < token.offset || 0 === kase.file.size)
    is('what the token lists', token.parts, null == complete?.list || 0 === went.length ? undefined : entries.slice(0, went.length))
  }
  if (null != before) {
    const other = complete?.entity
    // The entity keeps its record where nothing that it sends answers one.
    const own = null == complete && null != part.entity ? before : records[got?.data()[field]]
    if (null == other) is('what send() answers', got === ent, true)
    else is('the entity that send() answers', got?.name, other)
    if (null != other) is('the record of the upload', ent.data(), before)
    if (null != out.made) is('the record of the file', got.data()[keyOf(other ?? entity).field], out.made)
    else is('the record of the file', got.data(), made ?? (null == other ? own : got.data()))
  }
  if (undefined !== out.slot) {
    const slots = client._features.find((one: any) => 'test' === one.name).slots()
    const { entity: of = entity, action } = slot ?? {}
    const { id = of === entity ? ent.data()[field] : 'p1', ...want } = out.slot ?? {}
    is('the file in the slot', null != slots[of]?.[id]?.[action], null != out.slot)
    wrong.push(...differs(slots[of]?.[id]?.[action], want, 'the file in the slot'))
  }
  return wrong
}


const PARTS: Kind = { begin, mocked, call, token: ({ ent }) => ent.token(), outcome, check, reply }


function missing(kase: any): string | undefined {
  return lacksOf(kase, ['session-parts']) ??
    (0 === uploadsFor(kase).length ? 'an upload like ' + JSON.stringify(kase.upload ?? {}) : undefined)
}


async function runCase(raw: any): Promise<string[]> {
  const found: string[] = []
  for (const entity of uploadsFor(raw)) {
    await stating(entity, raw, async () => {
      const kase = { ...filledIn(raw, Date.now(), (word, n) => wordOf(entity, word, n)), origin: ORIGIN }
      const world: PartsWorld = { kase, kind: PARTS, entity, opening: openingOf(entity, kase), uploads: 0, records: {}, entries: [],
        asked: 0, url: '', open: HASHES && 'form' === kindOf(entity).bytes, wire: [], at: [0, 0], lines: [], found: [] }
      found.push(...(await runSteps(world)).map((what) => what + ' (' + entity + ')'))
    })
  }
  return found
}


runSections('PartsCorpus', ['parts'], missing, runCase)
