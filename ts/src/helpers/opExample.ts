
import { each } from 'jostraca'
import { canonScalarKey } from './canonType'
import { opRequestShape, opParams, selectablePoints, pointRequires } from './opShape'
import type { OpShapeItem } from './opShape'

import { phpEntityAccessor, entityListVar, jsKey, jsQuote, luaKey, luaString } from './naming'


type ExampleLang = 'ts' | 'js' | 'py' | 'php' | 'rb' | 'lua' | 'go'

// The languages a literal is written in: the call languages, and JSON.
type LiteralLang = ExampleLang | 'json'

// The call languages, in the order a reader is likeliest to want one.
const EXAMPLE_LANGS: ExampleLang[] = ['ts', 'js', 'py', 'go', 'php', 'rb', 'lua']


// The language of a section shared by every target: its own, else TypeScript.
function helperLang(target: string): ExampleLang {
  return EXAMPLE_LANGS.includes(target as ExampleLang) ? target as ExampleLang : 'ts'
}


function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


const NULL_LIT: Record<LiteralLang, string> = {
  ts: 'null', js: 'null', py: 'None', php: 'null', rb: 'nil', lua: 'nil', go: 'nil', json: 'null',
}


// A type-correct literal for a canonical type sentinel, in the target language.
function litFor(lang: LiteralLang, type: any, text: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return NULL_LIT[lang]
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'py' === lang ? 'True' : ('rb' === lang ? 'true' : 'true')
  if ('ARRAY' === k) return ('lua' === lang) ? '{}' : ('go' === lang ? '[]any{}' : '[]')
  // PHP has no `{}` literal (`["data" => {}]` does not parse) and its arrays
  // serve as maps; Ruby and Lua spell an empty map their own way too.
  if ('OBJECT' === k) {
    if ('go' === lang) return 'map[string]any{}'
    if ('php' === lang) return '[]'
    if ('rb' === lang) return '{}'
    if ('lua' === lang) return '{}'
    if ('py' === lang) return '{}'
    return '{}'
  }
  return `"${text}"`
}


function idLiteral(ent: any, op: string, idF: string | null): string {
  if (null == idF) return '"example_id"'
  const item = opRequestShape(ent, op).items.find((it: any) => it.name === idF)
  const k = canonScalarKey(item && item.type)
  return ('INTEGER' === k || 'NUMBER' === k) ? '1' : '"example_id"'
}


// A string literal in the target language.
function litString(lang: LiteralLang, s: string): string {
  switch (lang) {
    case 'php': return `"${s.replace(/[\\"$]/g, '\\$&')}"`
    case 'rb': return JSON.stringify(s).replace(/#(?=[{$@])/g, '\\#')
    case 'lua': return luaString(s)
    case 'ts':
    case 'js': return jsQuote(s)
    default: return JSON.stringify(s)
  }
}


function litPair(lang: LiteralLang, name: string, value: string): string {
  switch (lang) {
    case 'php':
    case 'rb': return `${litString(lang, name)} => ${value}`
    case 'lua': return `${luaKey(name)} = ${value}`
    case 'ts':
    case 'js': return `${jsKey(name)}: ${value}`
    default: return `${litString(lang, name)}: ${value}`
  }
}


// The members an example call must give. Points of one route that each need
// a selector of their own share none, so the example takes the point that
// needs fewest when no point is reached by those every point needs.
function requiredItems(ent: any, op: string): any[] {
  const needed = (e: any) => opRequestShape(e, op).items.filter((it: any) => !it.optional)
  const items = needed(ent)
  const given = items.map((it: any) => it.name)
  const points = selectablePoints(ent?.op?.[op])
  if (points.length < 2 || points.some((pt: any) => pointRequires(pt).every((n) => given.includes(n)))) {
    return items
  }
  const fewest = points.reduce((a: any, b: any) => pointRequires(b).length < pointRequires(a).length ? b : a)
  return needed({ ...ent, op: { ...ent.op, [op]: { ...ent.op[op], points: [fewest] } } })
}


// Shape-ordered request members, required as requiredItems decides, so an example reaches a route.
function requestExampleItems(ent: any, op: string): OpShapeItem[] {
  const required = new Set(requiredItems(ent, op).map((it: any) => it.name))
  return opRequestShape(ent, op).items.map((it: OpShapeItem) => ({ ...it, optional: !required.has(it.name) }))
}


function sendsId(ent: any, op: string, idF: string | null): idF is string {
  return null != idF && opRequestShape(ent, op).items.some((it: OpShapeItem) => it.name === idF)
}


// A load or remove example's members: requiredItems and the id, in shape order.
function matchExampleItems(ent: any, op: string, idF: string | null): any[] {
  const required: Record<string, any> = Object.create(null)
  requiredItems(ent, op).forEach((it: any) => { required[it.name] = it })
  return opRequestShape(ent, op).items
    .filter((it: any) => null != required[it.name] || it.name === idF)
    .map((it: any) => required[it.name] || it)
}


function matchArg(
  lang: LiteralLang, ent: any, op: string, idF: string | null, idLit: string
): string {
  const items = requiredItems(ent, op)
  if (0 === items.length) return 'go' === lang ? 'nil' : ('json' === lang ? '{}' : '')
  const pairs = items.map((it: any) =>
    litPair(lang, it.name, it.name === idF ? idLit : litFor(lang, it.type)))
  switch (lang) {
    case 'py': return `{${pairs.join(', ')}}`
    case 'php': return `[${pairs.join(', ')}]`
    case 'go': return `map[string]any{${pairs.join(', ')}}`
    default: return `{ ${pairs.join(', ')} }`
  }
}


// Java's Map.of has an overload per pair count up to ten, and Map.ofEntries takes any.
function javaMap(count: number, pkg = ''): { open: string, pair: (kv: string) => string } {
  const many = 10 < count
  return {
    open: pkg + (many ? 'Map.ofEntries(' : 'Map.of('),
    pair: (kv: string) => many ? pkg + 'Map.entry(' + kv + ')' : kv,
  }
}


function javaMapOf(pairs: string[], pkg = ''): string {
  const map = javaMap(pairs.length, pkg)
  return map.open + pairs.map(map.pair).join(', ') + ')'
}


// Map.of rejects a null value, so a Java or Scala map leaves out a null-only member.
function javaMapItems(items: any[]): any[] {
  return items.filter((it: any) => 'NULL' !== canonScalarKey(it.type))
}


// A list's required route and query parameters.
function listMatchArg(lang: LiteralLang, ent: any): string {
  return matchArg(lang, ent, 'list', null, '')
}


// A test-mode list call's pairs and the record seeded for it: the mock gives a
// seeded record its key as `id`, so `id` and the load key are sent as that key.
function seededList(lang: LiteralLang, ent: any, idF: string | null, key: string):
  { call: string[], record: string[] } {
  const items = [...requiredItems(ent, 'list')]
    .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
  const lit = (it: any): string =>
    litFor(lang, it.type, it.name === idF || 'id' === it.name ? key : 'example')
  const record = new Map<string, string>(null == idF ? [] : [[idF, `"${key}"`]])
  items.forEach((it: any) => record.set(it.name, 'id' === it.name ? `"${key}"` : lit(it)))
  return {
    call: items.map((it: any) => litPair(lang, it.name, lit(it))),
    record: [...record].map(([name, value]) => litPair(lang, name, value)),
  }
}


// An update or patch addressed only by id and route also changes a field.
function dataItems(ent: any, op: string, idF: string | null): any[] {
  const routed = new Set(opParams(ent?.op?.[op]).map((p: any) => p.n))
  const addresses = (it: any) => it.name === idF || it.name === 'id' || routed.has(it.name)
  const items = requestExampleItems(ent, op)
    .filter((it: any) =>
      (it.name !== idF && it.name !== 'id') || !it.optional)
  const required = items.filter((it: any) => !it.optional)
  const changed = ('update' === op || 'patch' === op) && required.every(addresses) ?
    items.filter((it: any) => it.optional && !addresses(it)).slice(0, 1) : []
  return required.length ? [...required, ...changed] : items.slice(0, 3)
}


function dataArg(lang: LiteralLang, ent: any, op: string, idF: string | null): string {
  const chosen = dataItems(ent, op, idF)
  const pairs = chosen.map((it: any) => litPair(lang, it.name, litFor(lang, it.type)))
  switch (lang) {
    case 'php': return `[${pairs.join(', ')}]`
    case 'lua': return `{ ${pairs.join(', ')} }`
    case 'go': return `map[string]any{${pairs.join(', ')}}`
    default: return `{ ${pairs.join(', ')} }`
  }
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


// Render the entity's PRIMARY-op invocation in `lang`. `eName` is the
// Capitalised entity name, `eLower` the variable-safe lowercase name, `op` the
// primary op name. Method spelling / factory syntax follow each language's
// idiom (Go PascalCase + ctrl arg, Lua `:` calls, Ruby paren-less factory).
function primaryOpCall(
  lang: ExampleLang,
  eName: string,
  eLower: string,
  op: string,
  idF: string | null,
  ent: any,
): PrimaryCall {
  const isMatch = 'load' === op || 'remove' === op
  const isList = 'list' === op
  const isData = 'create' === op || 'update' === op || 'patch' === op
  const idLit = idLiteral(ent, op, idF)

  const method = 'go' === lang ? cap(op) : op
  let factory: string
  let sep: string
  if ('go' === lang) { factory = `client.${eName}(nil)`; sep = '.' }
  else if ('lua' === lang) { factory = `client:${eName}()`; sep = ':' }
  else if ('rb' === lang) { factory = `client.${eName}`; sep = '.' }
  // php mangles an accessor that would collide with an SDK class member
  // (see phpEntityAccessor); the example has to call the name that is
  // actually declared, or it invokes the SDK's own method instead.
  else if ('php' === lang) { factory = `$client->${phpEntityAccessor(eName)}()`; sep = '->' }
  else { factory = `client.${eName}()`; sep = '.' }

  let arg: string
  if (isList) {
    arg = listMatchArg(lang, ent)
  } else if (isMatch) {
    arg = matchArg(lang, ent, op, idF, idLit)
  } else if (isData) {
    arg = dataArg(lang, ent, op, idF)
  } else {
    arg = 'go' === lang ? 'nil' : ''
  }
  if ('go' === lang) {
    arg = arg + ', nil'
  }

  const expr = `${factory}${sep}${method}(${arg})`
  const resultVar = isList ? entityListVar(eLower, lang) : eLower
  return { expr, resultVar, isVoid: 'remove' === op }
}


export {
  EXAMPLE_LANGS,
  helperLang,
  primaryOpCall,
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
  javaMap,
  javaMapOf,
  javaMapItems,
  litFor,
  litPair,
  litString,
}

export type {
  ArgItem,
  ExampleLang,
  LiteralLang,
  PrimaryCall,
}
