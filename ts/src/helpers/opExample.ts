import { each } from 'jostraca'
import { canonScalarKey } from './canonType'
import {
  activeArgs, bodyFieldNames, entityDataIdField, entityIdField, entitySession, exampleReach, exampleRequired, opParams,
  opRequestShape, ownPoint, selectablePoints, slotCall, slotSends, withMore,
} from './opShape'
import type { BinarySlot, OpShapeItem, SlotWay } from './opShape'
import { isCredentialArg } from './sentArg'
import { pointSegments, pointTerminalParam } from './pointPath'
import { entityListVar, exampleVarName } from './naming'
import { stringLiteral } from './sourcestring'
import type { Language } from './language'
import type { OptionPairs } from './optionkey'
import type { IntroExample } from './wording'


// A type-correct literal for a canonical type sentinel, in the language.
function litFor(language: Language, type: any, text: string = 'example'): string {
  const ex = language.example ?? {}
  const k = canonScalarKey(type)
  if ('NULL' === k) return ex.nul ?? 'null'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return ex.truth ?? 'true'
  if ('ARRAY' === k) return ex.array ?? '[]'
  if ('OBJECT' === k) return ex.object ?? '{}'
  return `"${text}"`
}


function idLiteral(ent: any, op: string, idF: string | null): string {
  if (null == idF) return '"example_id"'
  const item = opRequestShape(ent, op).items.find((it: any) => it.name === idF)
  const k = canonScalarKey(item && item.type)
  return ('INTEGER' === k || 'NUMBER' === k) ? '1' : '"example_id"'
}


function litString(language: Language, s: string): string {
  return stringLiteral(language, s)
}


function litPair(language: Language, name: string, value: string): string {
  const pair = language.example?.pair
  return null == pair ? `${litString(language, name)}: ${value}` : pair(name, value)
}


// The members an example call must give, as the endpoint it shows requires.
function requiredItems(ent: any, op: string): any[] {
  return exampleRequired(ent, op)
}


// Shape-ordered request members, required as requiredItems decides, so an example reaches a route,
// with the optional query arguments last: an example that shows only some shows fields.
// A member the model only assumes, and the client's own credential, are never shown.
function requestExampleItems(ent: any, op: string): OpShapeItem[] {
  const needed = requiredItems(ent, op)
  const required = new Set(needed.map((it: any) => it.name))
  const items = withMore(opRequestShape(ent, op).items
    .filter((it: OpShapeItem) => !it.assumed && !it.credential)
    .map((it: OpShapeItem) => ({ ...it, optional: !required.has(it.name) })), needed.filter(outside))
  const points = selectablePoints(ent?.op?.[op])
  const asked = new Set(points.flatMap((pt: any) => activeArgs(pt?.g).query || []).map((q: any) => q.n))
  const fields = ent?.fields ? each(ent.fields) : []
  const sent = new Set(points.flatMap((pt: any) => bodyFieldNames(pt, fields)))
  const last = (it: OpShapeItem) => it.optional && asked.has(it.name) && !sent.has(it.name)
  return [...items.filter((it) => !last(it)), ...items.filter(last)]
}


// Sent as a header, a cookie or a match's body, so no part of a record.
function outside(it: OpShapeItem): boolean {
  return null != it.in
}


function sendsId(ent: any, op: string, idF: string | null): idF is string {
  return null != idF && opRequestShape(ent, op).items.some((it: OpShapeItem) => it.name === idF)
}


// A load or remove example's members: requiredItems and the id, in shape order.
function matchExampleItems(ent: any, op: string, idF: string | null): any[] {
  const needed = requiredItems(ent, op)
  const required: Record<string, any> = Object.create(null)
  needed.forEach((it: any) => { required[it.name] = it })
  return withMore(opRequestShape(ent, op).items
    .filter((it: any) => null != required[it.name] || it.name === idF)
    .map((it: any) => required[it.name] || it), needed.filter(outside))
}


// What a file example passes to an operation: the id first, then what else the call requires.
function fileCallItems(ent: any, op: string, idF: string | null = entityIdField(ent)): OpShapeItem[] {
  return requestExampleItems(ent, op)
    .filter((it) => !it.optional || idF === it.name)
    .sort((a, b) => Number(idF === b.name) - Number(idF === a.name))
}


// What a slot's example gives its entity's match, which holds every argument that the slot's
// own endpoint requires, wherever it is sent. A read that sends a body gives some of it.
function slotMatchItems(ent: any, slot: BinarySlot, way: SlotWay): OpShapeItem[] {
  const args = slotArgsItems(ent, slot, way).map((it) => it.name)
  const items = slotCallItems(ent, slot, way).filter((it) => !args.includes(it.name))
  const sent = 'read' === way ? slotSends(ent, slot) : []
  const files = sent.filter((it) => null != it.file)
  const some = sent.some((it) => items.some((have) => it.name === have.name)) ? [] :
    [...files, ...sent].slice(0, 1)
  return withMore(items, some.map((it) => ({ ...it, optional: false }))).map((it) => {
    const file = files.find((sends) => it.name === sends.name)
    return null == file ? it : { ...it, type: file.type, file: file.file }
  })
}


// What it gives as `args`: what the operation that hands out the link requires in its body.
function slotArgsItems(ent: any, slot: BinarySlot, way: SlotWay): OpShapeItem[] {
  if (null != slot[way]) {
    return []
  }
  const placed = slotCall(ent, slot, way).points.map((pt: any) => activeArgs(pt?.g))
    .flatMap((g) => [...(g.params || []), ...(g.query || [])]).map((arg: any) => arg.n)
  return slotCallItems(ent, slot, way).filter((it) => !outside(it) && !placed.includes(it.name))
}


function slotCallItems(ent: any, slot: BinarySlot, way: SlotWay): OpShapeItem[] {
  const { op = '', points } = slotCall(ent, slot, way)
  return fileCallItems({ ...ent, op: { ...ent.op, [op]: { ...ent.op?.[op], points } } }, op,
    entityIdField(ent))
}


// What an upload session's example gives its entity's match: each argument its send requires,
// but for the path, which the record its create answered fills.
function sessionMatchItems(ent: any): OpShapeItem[] {
  const session = entitySession(ent)
  return null == session ? [] : [session.offset, session.append].map((op) => {
    const { params = [] } = activeArgs(exampleReach(ent, op).pt?.g)
    return requiredItems(ent, op).filter((it: any) => !params.some((p: any) => p.n === it.name))
  }).reduce(withMore)
}


// Takes `*` from a caller that knows no entity tag: any stored file meets it.
function isIfMatch(it: OpShapeItem): boolean {
  return 'header' === it.in && 'if-match' === String(it.wire).toLowerCase()
}


// The text a file example gives an argument: the entity's id, `*` for If-Match, or its own name.
function fileExampleText(ent: any, it: OpShapeItem): string {
  return it.name === entityIdField(ent) ? ent.name + '_id' : isIfMatch(it) ? '*' : it.name.replace(/^\$/, '')
}


function matchArg(
  language: Language, ent: any, op: string, idF: string | null, idLit: string
): string {
  const items = requiredItems(ent, op)
  return 0 === items.length ? language.example?.noMatch ?? '' :
    matchLiteral(language, items.map((it: any) =>
      [it.name, it.name === idF ? idLit : litFor(language, it.type)]))
}


function matchLiteral(language: Language, pairs: OptionPairs): string {
  const [open, close] = language.example?.match ?? ['{ ', ' }']
  return open + pairs.map(([name, value]) => litPair(language, name, value)).join(', ') + close
}


// What an entity's match holds after the call matchArg writes, null where that is nothing: a
// query parameter by the name it is sent under, and no null, header or cookie.
function heldMatch(
  language: Language, ent: any, op: string, idF: string | null, idLit: string
): string | null {
  const { params = [], query = [] } = activeArgs(exampleReach(ent, op).pt?.g)
  const inPath = params.map((p: any) => p.n)
  const wire = new Map<string, string>(query.filter((q: any) => !inPath.includes(q.n))
    .map((q: any) => [q.n, q.or || q.n]))
  const pairs = requiredItems(ent, op)
    .filter((it: OpShapeItem) => null == it.in && 'NULL' !== canonScalarKey(it.type))
    .map((it: OpShapeItem): [string, string] =>
      [wire.get(it.name) ?? it.name, it.name === idF ? idLit : litFor(language, it.type)])
  return 0 === pairs.length ? null : matchLiteral(language, pairs)
}


// A list's required route and query parameters.
function listMatchArg(language: Language, ent: any): string {
  return matchArg(language, ent, 'list', null, '')
}


// A test-mode list call's pairs and the record seeded for it: the mock gives a
// seeded record its key as `id`, so `id` and the load key are sent as that key.
function seededList(language: Language, ent: any, idF: string | null, key: string):
  { call: string[], record: string[] } {
  const items = [...requiredItems(ent, 'list')]
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
  const lit = (it: any): string =>
    litFor(language, it.type, it.name === idF || 'id' === it.name ? key : 'example')
  const record = new Map<string, string>(null == idF ? [] : [[idF, `"${key}"`]])
  items.filter((it: any) => !outside(it))
    .forEach((it: any) => record.set(it.name, 'id' === it.name ? `"${key}"` : lit(it)))
  return {
    call: items.map((it: any) => litPair(language, it.name, lit(it))),
    record: [...record].map(([name, value]) => litPair(language, name, value)),
  }
}


// An update or patch addressed only by id and route also changes a field.
function dataItems(ent: any, op: string, idF: string | null): any[] {
  const routed = new Set(opParams(ent?.op?.[op]).map((p: any) => p.n))
  const addresses = (it: any) => it.name === idF || it.name === 'id' || routed.has(it.name)
  const all = requestExampleItems(ent, op)
  const items = all
    .filter((it: any) => !outside(it) &&
      ((it.name !== idF && it.name !== 'id') || !it.optional))
  const required = items.filter((it: any) => !it.optional)
  const changed = ('update' === op || 'patch' === op) && required.every(addresses) ?
    items.filter((it: any) => it.optional && !addresses(it)).slice(0, 1) : []
  return [...(required.length ? [...required, ...changed] : items.slice(0, 3)), ...all.filter(outside)]
}


function dataArg(language: Language, ent: any, op: string, idF: string | null): string {
  const chosen = dataItems(ent, op, idF)
  const pairs = chosen.map((it: any) => litPair(language, it.name, litFor(language, it.type)))
  const [open, close] = language.example?.data ?? ['{ ', ' }']
  return 0 === pairs.length ? open.trimEnd() + close.trimStart() :
    open + pairs.join(', ') + close
}


type ArgItem = {
  name: string
  type: any
  id: boolean
}


// The members a primary-op example sends: those matchArg, listMatchArg and
// dataArg write, each marked when it carries the entity's id.
function exampleArgItems(ent: any, op: string, idF: string | null): ArgItem[] {
  const item = (it: any, id: boolean) => ({ name: it.name, type: it.type, id })
  if ('list' === op) {
    return requiredItems(ent, 'list').map((it: any) => item(it, false))
  }
  if ('load' === op || 'remove' === op) {
    return requiredItems(ent, op).map((it: any) => item(it, it.name === idF))
  }
  if ('create' === op || 'update' === op || 'patch' === op) {
    return dataItems(ent, op, idF).map((it: any) => item(it, false))
  }
  return []
}


// A member a test-mode example writes. `id` marks one that holds the seed's key, and `text`
// is what its literal says where its type is a text.
type MockItem = ArgItem & { text: string }

// The record a test-mode example seeds under `key`, null where its call reads none, and
// what the call sends, null where that is nothing.
type MockExample = {
  key: string
  record: OptionPairs | null
  call: OptionPairs | null
}


function isNumeric(type: any): boolean {
  return ['INTEGER', 'NUMBER'].includes(canonScalarKey(type))
}


// The parameter that names one record on the entity's own route, which the mock sets to a
// seeded record's key: the last in a path that ends in one, the only query parameter
// required, or else the last in a path that ends in a literal.
function ownRouteParam(ent: any): string | undefined {
  const lastInPath = (pt: any): string | undefined =>
    pointSegments(pt).map((seg) => seg.var).filter((name) => null != name).pop()
  const own = ['load', 'remove', 'update', 'patch'].map((op) =>
    ownPoint(selectablePoints(ent?.op?.[op]).filter((pt: any) => false !== pt?.a)))

  for (const pt of own) {
    if (pointTerminalParam(pt)) {
      return lastInPath(pt)
    }
    const query = (activeArgs(pt?.g).query || []).filter((q: any) => true === q.r && !isCredentialArg(q))
    if (1 === query.length) {
      return query[0].n
    }
  }
  return own.map(lastInPath).find((name) => null != name)
}


// The members of a record that holds these: its id first, with the type its field declares,
// and where it would hold nothing, the first field with a plain value.
function recordItems(ent: any, held: any[]): any[] {
  const fields = (ent?.fields ? each(ent.fields) : []).filter((f: any) => false !== f?.a)
  const idF = entityIdField(ent) ?? entityDataIdField(ent)
  if (null != idF) {
    const id = [...fields.map((f: any) => ({ name: f.n, type: f.t })),
      ...['load', 'remove'].flatMap((op) => opRequestShape(ent, op).items)]
      .find((it: any) => idF === it.name)
    return withMore([{ name: idF, type: id?.type, optional: false }], held)
  }
  const plain = fields.find((f: any) => isNumeric(f.t) ||
    ['STRING', 'BOOLEAN'].includes(canonScalarKey(f.t)))
  return 0 < held.length ? held : [{ name: plain?.n ?? 'id', type: plain?.t, optional: false }]
}


// A test-mode example in the literals `lit` writes; one it answers null for is left out. The
// mock finds a record by its key and by each parameter the route requires, so the record
// holds those as the call sends them, and up to `more` of the fields a create requires.
function mockExample(
  ent: any, op: string | null | undefined, lit: (it: MockItem) => string | null, more: number = 0
): MockExample {
  if (null == ent || null == op) {
    return { key: '', record: null, call: null }
  }
  const idF = entityIdField(ent)
  const own = new Set([idF, 'id', ent?.id?.field, ownRouteParam(ent)])
  const isKey = (it: any): boolean => own.has(it.name) && !outside(it)
  const isMatch = 'list' === op || 'load' === op || 'remove' === op

  const sent = [...('list' === op ? requiredItems(ent, op) :
    isMatch ? matchExampleItems(ent, op, idF) : dataItems(ent, op, idF))]
    .sort((a: any, b: any) => Number(isKey(b)) - Number(isKey(a)))
  const routed = new Set(selectablePoints(ent?.op?.[op]).map((pt: any) => activeArgs(pt?.g))
    .flatMap((g: any) => [...(g.params || []), ...(g.query || [])]).map((p: any) => p.n))
  const record = 'create' === op ? [] : withMore(
    recordItems(ent, sent.filter((it: any) => !outside(it) &&
      (isMatch || isKey(it) || routed.has(it.name)))),
    requestExampleItems(ent, 'create').filter((it) => !it.optional && !outside(it)).slice(0, more))

  const numeric = [...record, ...sent].some((it: any) => isKey(it) && isNumeric(it.type))
  const key = numeric ? '1' : 'test01'
  const pairs = (items: any[]): OptionPairs => items.flatMap((it: any): OptionPairs => {
    const id = isKey(it)
    const value = lit({
      name: it.name,
      type: id && isNumeric(it.type) ? '`$INTEGER`' : it.type,
      id,
      text: id ? key : 'example',
    })
    return null == value ? [] : [[it.name, value]]
  })
  return {
    key,
    record: 'create' === op ? null : pairs(record),
    call: isMatch && 0 === sent.length ? null : pairs(sent),
  }
}


type PrimaryCall = {
  expr: string
  resultVar: string
  isVoid: boolean
}


// The entity's primary-op call, spelled as the language's `example` part says:
// `eName` is the capitalised entity name and `eLower` its variable.
function primaryOpCall(
  language: Language,
  eName: string,
  eLower: string,
  op: string,
  idF: string | null,
  ent: any,
): PrimaryCall {
  const ex = language.example ?? {}
  const isMatch = 'load' === op || 'remove' === op
  const isList = 'list' === op
  const isData = 'create' === op || 'update' === op || 'patch' === op
  const idLit = idLiteral(ent, op, idF)

  const method = null == ex.method ? op : ex.method(op)
  const factory = null == ex.factory ? `client.${eName}()` : ex.factory(eName)

  let arg: string
  if (isList) {
    arg = listMatchArg(language, ent)
  } else if (isMatch) {
    arg = matchArg(language, ent, op, idF, idLit)
  } else if (isData) {
    arg = dataArg(language, ent, op, idF)
  } else {
    arg = ex.noArg ?? ''
  }
  if (null != ex.args) {
    arg = ex.args(arg)
  }

  const expr = `${factory}${ex.sep ?? '.'}${method}(${arg})`
  const resultVar = isList ? entityListVar(eLower, language) : eLower
  return { expr, resultVar, isVoid: 'remove' === op }
}


// The entity's primary-op call for the intro example, or null where the op
// is not one an example calls.
function introCall(language: Language, x: IntroExample): PrimaryCall | null {
  const ex = x.entity.Name
  return ['list', 'load', 'create', 'update', 'patch'].includes(String(x.op))
    ? primaryOpCall(language, ex, exampleVarName(ex.toLowerCase(), language), x.op!, x.idF, x.entity)
    : null
}


export {
  primaryOpCall,
  introCall,
  idLiteral,
  requiredItems,
  requestExampleItems,
  sendsId,
  matchExampleItems,
  fileCallItems,
  slotMatchItems,
  slotArgsItems,
  sessionMatchItems,
  fileExampleText,
  isIfMatch,
  matchArg,
  heldMatch,
  listMatchArg,
  seededList,
  dataArg,
  dataItems,
  exampleArgItems,
  mockExample,
  litFor,
  litPair,
  litString,
}

export type {
  ArgItem,
  MockExample,
  MockItem,
  PrimaryCall,
}
