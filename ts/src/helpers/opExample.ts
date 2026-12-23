import { each } from 'jostraca'
import { canonScalarKey } from './canonType'
import { opRequestShape, opParams, exampleRequired, withMore } from './opShape'
import type { OpShapeItem } from './opShape'
import { entityListVar, exampleVarName } from './naming'
import { stringLiteral } from './sourcestring'
import type { Language } from './language'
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


// Shape-ordered request members, required as requiredItems decides, so an example reaches a route.
// A member the model only assumes is never shown as part of the request.
function requestExampleItems(ent: any, op: string): OpShapeItem[] {
  const needed = requiredItems(ent, op)
  const required = new Set(needed.map((it: any) => it.name))
  return withMore(opRequestShape(ent, op).items.filter((it: OpShapeItem) => !it.assumed)
    .map((it: OpShapeItem) => ({ ...it, optional: !required.has(it.name) })), needed.filter(carried))
}


// Sent as a header or a cookie, so no part of a record.
function carried(it: OpShapeItem): boolean {
  return null != it.wire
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
    .map((it: any) => required[it.name] || it), needed.filter(carried))
}


function matchArg(
  language: Language, ent: any, op: string, idF: string | null, idLit: string
): string {
  const ex = language.example ?? {}
  const items = requiredItems(ent, op)
  if (0 === items.length) return ex.noMatch ?? ''
  const pairs = items.map((it: any) =>
    litPair(language, it.name, it.name === idF ? idLit : litFor(language, it.type)))
  const [open, close] = ex.match ?? ['{ ', ' }']
  return open + pairs.join(', ') + close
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
  items.filter((it: any) => !carried(it))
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
    .filter((it: any) => !carried(it) &&
      ((it.name !== idF && it.name !== 'id') || !it.optional))
  const required = items.filter((it: any) => !it.optional)
  const changed = ('update' === op || 'patch' === op) && required.every(addresses) ?
    items.filter((it: any) => it.optional && !addresses(it)).slice(0, 1) : []
  return [...(required.length ? [...required, ...changed] : items.slice(0, 3)), ...all.filter(carried)]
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
  matchArg,
  listMatchArg,
  seededList,
  dataArg,
  dataItems,
  exampleArgItems,
  litFor,
  litPair,
  litString,
}

export type {
  ArgItem,
  PrimaryCall,
}
