import type { World } from './CorpusSupport'

import { place } from '../../utility/index'
import { accessors, CONFIG, has, needs, PROBE } from './BinarySupport'
import { changed, ORIGIN } from './CorpusSupport'


// The uploads in numbered parts that this SDK has, and what a case's requests hold by its model.

type PartsWorld = World & {
  // The upload's entity, what opens it, and how many the API has opened.
  entity: string, opening: any, uploads: number,
  // The API's record of each by its key, and of the one that the entity stands for.
  records: Record<string, any>, record?: any,
  // What a completion is to list of each part that the API was sent.
  entries: any[],
  // How many parts were asked for, and the link of the last.
  asked: number, url: string,
  // What the upload's entity held before a send, and what it is to hold, or answer, after it.
  before?: any, made?: any,
}


const ACCESSOR = accessors(PROBE)

// Whether the API's own signature holds a hash of the body, which a form has none of.
const SIGNER: any = CONFIG.schemes?.[0]?.hmac ?? {}
const HASHES = [SIGNER.sign, SIGNER.value].some((part) => String(part).includes('bodyhash'))

const ROLES = ['part', 'complete', 'abort', 'held']


const factsOf = (entity: string): any => CONFIG.entity[entity].session

const textsOf = (item: any): string[] => 'string' === typeof item ? [item] : Object.values(item ?? {})

const inside = (from: any, path: string): any => path.split('.').reduce((at, name) => at?.[name], from)

const partSize = ({ file: { part, parts } }: any): number => part ?? parts[0]

const argumentsOf = (point: any): any[] =>
  ['params', 'query', 'header', 'cookie'].flatMap((kind) => point.args?.[kind] ?? [])

// The names of what a load is to be given, which the model's facts leave out.
const argumentsFor = (entity: string, role: string): string[] => 'load' !== role ? [] :
  pointsOf(entity, { op: role }).flatMap(argumentsOf).map(({ name }) => name)

function keyOf(entity: string): { name: string, field: string } {
  const { name = 'id', field = name } = CONFIG.entity[entity].id ?? {}
  return { name, field }
}

const operations = (entity: string): any[] =>
  ROLES.map((role) => factsOf(entity)[role]).filter((op) => null != op)

function pointsOf(own: string, { entity = own, op, action }: any): any[] {
  return (CONFIG.entity[entity]?.op?.[op]?.points ?? [])
    .filter((point: any) => (action ?? '') === (point.select?.$action ?? ''))
}


function kindOf(entity: string): any {
  const { part, complete, abort, held, loads } = factsOf(entity)
  const stated = [part.fields, complete?.item, complete?.fields].flatMap(textsOf).join()
  return {
    bytes: part.bytes.kind, reads: 'load' === part.op, loads: true === loads,
    apart: null != part.entity || !['create', 'load'].includes(part.op),
    complete: null != complete, made: null != complete?.entity, list: null != complete?.list,
    held: null != held, abort: null != abort, ranged: stated.includes('{range}'),
    plugins: [...(/\{(md5|sha\d+)/.test(stated) ? ['digest'] : []), ...('link' === part.bytes.kind ? ['indirect'] : [])],
  }
}


// What the words of a case stand for, beside a signature.
function wordOf(entity: string, word: string, n: number): string | undefined {
  const { part, complete, abort } = factsOf(entity)
  const key = ({ entity: of = entity, op, action }: any) => of + '.' + op + (action ? ':' + action : '')
  const words: Record<string, any> = {
    API: ORIGIN.api, FAR: ORIGIN.far, NO: String((part.first ?? 1) + n), MADE: complete?.entity ?? entity,
    PARTOP: key(part), WRITEOP: key('load' === part.op ? { ...part, op: 'update' } : part),
    ENDOP: key(complete ?? { op: 'create' }), OPENOP: key({ op: 'create' }), LOADOP: key({ op: 'load' }),
    GIVEUP: abort?.op, GIVEACT: abort?.action ?? '', KEY: keyOf(entity).name, FIELD: keyOf(entity).field,
  }
  return words[word]
}


// What opens an upload: what its endpoint needs, the size of its parts where the API
// says that, and what of this body another operation requires as well.
function openingOf(entity: string, kase: any): any {
  const { size } = factsOf(entity)
  const ops = operations(entity)
  const declared = ops.flatMap((op) => pointsOf(entity, op)).flatMap(argumentsOf).map(({ name }) => name)
  const owed = ops.flatMap((op) => op.args ?? []).filter((name) => !declared.includes(name))
  const opening = { ...needs(pointsOf(entity, { op: 'create' })[0]).data,
    ...Object.fromEntries(owed.map((name) => [name, name + '-1'])) }
  if ('string' === typeof size?.part) place(opening, size.part, partSize(kase))
  return opening
}


function recordOf({ entity, kase }: PartsWorld, id: any, given: any): any {
  const { size } = factsOf(entity)
  const { field } = keyOf(entity)
  const record: any = {}
  operations(entity).flatMap((op) => textsOf(op.fields)).filter((path) => !path.includes('{'))
    .forEach((path) => place(record, path, id + '-' + path.replace(/\W/g, '-')))
  if ('string' === typeof size?.part) place(record, size.part, partSize(kase))
  return { ...record, [field]: id, ...given }
}


// What the braces stand for in the nth part, or in the whole file after the last.
function valuesOf({ entity, kase }: PartsWorld, n: number): any {
  const { size, parts, hash = {} } = kase.file
  const [from, length] = n < parts.length ? [parts.slice(0, n).reduce((sum: number, one: number) => sum + one, 0), parts[n]] : [0, size]
  return { number: (factsOf(entity).part.first ?? 1) + n, offset: from, size: length,
    range: 'bytes ' + from + '-' + (from + length - 1) + '/' + size,
    ...Object.fromEntries(Object.entries<any>(hash).map(([name, all]) => [name, all[n]])) }
}

// What a text of the model stands for: a value alone in braces keeps its type, and a
// text without braces is a path.
function valueOf(text: string, values: any, from: any): any {
  if (!text.includes('{')) return inside(from, text)
  const lone = /^\{(\w+)\}$/.exec(text)
  const value = null != lone ? values[lone[1]] : text.replace(/\{([\w:]+)\}/g, (_all, name) => values[name] ?? '#ANY')
  return String(value ?? '#ANY').includes('#ANY') ? '#ANY' : value
}


// What a request is to give its endpoint, by the model's names.
function argsOf(world: PartsWorld, role: string, n: number): any {
  const { entity, kase, opening, record, entries } = world
  const { [role]: op = {} } = factsOf(entity)
  const { name: key, field } = keyOf(entity)
  const own = null == op.entity && 'open' !== role
  const values = valuesOf(world, n)
  const names: string[] = 'open' === role ? Object.keys(opening) : op.args ?? argumentsFor(entity, role)
  return Object.fromEntries([
    ...names.map((name) => [name, opening[name]]),
    ...Object.entries<string>(op.fields ?? {}).map(([name, text]) => {
      const value = valueOf(text, values, record)
      return [name, null != value && op.text?.includes(name) ? String(value) : value]
    }),
    ...(own ? [[key, record?.[field]]] : []),
    ...('complete' === role && null != op.list ? [[op.list, entries.slice(0, kase.file.parts.length)]] : []),
  ].filter(([, value]) => null != value))
}


// The endpoint that a request is for: the one that asks for the most of what it is given.
function pointOf(world: PartsWorld, role: string, args: any): any {
  const { [role]: op = { op: 'open' === role ? 'create' : role } } = factsOf(world.entity)
  const asks = (point: any): string[] => point.select?.exist ?? []
  return pointsOf(world.entity, op).filter((point) => asks(point).every((name) => null != args[name]))
    .sort((a, b) => asks(b).length - asks(a).length)[0]
}


// Runs with the facts of a case. An operation takes each value whose name begins with `x-`,
// which only a case gives it, in a header, and there each of the case's own arguments too.
async function stating(entity: string, kase: any, run: () => Promise<void>): Promise<void> {
  const model = CONFIG.entity[entity]
  const { session, id } = model
  const { name, field } = keyOf(entity)
  const fixed = 'string' === typeof session.size?.part ? session.size : { part: partSize(kase) }
  const facts = { slot: { action: 'whole' }, ...changed(session, kase.session ?? {}),
    size: undefined === kase.size ? fixed : kase.size ?? undefined, ...(null === kase.session?.slot ? { slot: undefined } : {}) }
  const undo: (() => void)[] = [() => { Object.assign(model, { session, id }) }]
  for (const role of ['open', 'load', ...ROLES]) {
    const op = facts[role]
    const fields = Object.entries<string>(op?.fields ?? {})
    const added = Object.entries<any>(kase.args ?? {}).map(([arg, reqd]) => [arg, reqd[role]]).filter(([, reqd]) => null != reqd)
    // The model names the key of the record, which a case can spell otherwise.
    if (null != op) {
      facts[role] = { ...op, args: [...(op.args ?? []), ...added.map(([arg]) => arg)],
        fields: Object.fromEntries(fields.map(([arg, text]) => [arg, text === field ? kase.key ?? field : text])) }
    }
    const headers = [...fields.map(([arg]) => [arg, false]).filter(([arg]) => String(arg).startsWith('x-')), ...added]
    for (const point of pointsOf(entity, op ?? { op: 'open' === role ? 'create' : role })) {
      const { args } = point
      undo.unshift(() => { point.args = args })
      point.args = { ...args, header: [...(args?.header ?? []),
        ...headers.map(([arg, reqd]) => ({ name: arg, orig: arg, type: '`$STRING`', kind: 'header', reqd }))] }
    }
  }
  Object.assign(model, { session: facts, id: { name, field: kase.key ?? field } })
  try { await run() }
  finally { undo.forEach((back) => back()) }
}


function uploadsFor({ upload = {} }: any): string[] {
  return Object.keys(ACCESSOR).filter((entity) => 'parts' === factsOf(entity)?.dialect).sort().filter((entity) => {
    const kind = kindOf(entity)
    return kind.plugins.every(has) && Object.entries(upload).every(([name, want]) => [want].flat().includes(kind[name]))
  })
}


export {
  ACCESSOR,
  argsOf,
  argumentsFor,
  factsOf,
  HASHES,
  keyOf,
  kindOf,
  openingOf,
  pointOf,
  recordOf,
  stating,
  textsOf,
  uploadsFor,
  valueOf,
  valuesOf,
  wordOf,
}

export type {
  PartsWorld,
}
