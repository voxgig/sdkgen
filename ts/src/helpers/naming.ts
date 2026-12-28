import { CANON_OP_ORDER, deriveEntityNames, entityClassNames, opTypeName } from './opShape'
import type { Language } from './language'
import { trimCharEnd } from './text'


// The name each entity takes over a whole collection: a reserved one takes
// `suffix`, and one another entity holds the lowest free number from 2.
function safeNames(all: string[], taken: string[], reserved: (name: string) => boolean,
  suffix: string, fold = false): Record<string, string> {
  const key = (name: string) => fold ? name.toLowerCase() : name
  const held = new Set(taken.map(key))
  const out: Record<string, string> = {}

  for (const name of all) {
    let safe = reserved(name) ? name + suffix : name
    if (safe !== name) {
      for (let n = 2; held.has(key(safe)); n++) {
        safe = name + suffix + n
      }
      held.add(key(safe))
    }
    out[name] = safe
  }
  return out
}


function entityNames(entityColl: any): string[] {
  return [...new Set(Object.values(entityColl || {})
    .map((e: any) => e?.name)
    .filter((n: any): n is string => 'string' === typeof n))]
    .sort()
}


const TYPE_OPS = CANON_OP_ORDER

const _typeNames = new WeakMap<object, Record<string, Record<string, string>>>()

// The data type each entity declares: an escaped name never lands on one
// another entity derives. The result is kept under `key`, the caller's rule.
function typeNames(entityColl: any, key: string, reserved: (Name: string) => boolean,
  fold = false): Record<string, string> {
  const byKey = _typeNames.get(entityColl) || {}
  if (null != byKey[key]) {
    return byKey[key]
  }

  const ents = deriveEntityNames(entityColl)
  const all = [...new Set(ents.map((e: any) => String(e.Name)))].sort()
  const taken: string[] = []
  for (const e of ents) {
    if (!reserved(e.Name)) {
      taken.push(e.Name)
    }
    for (const op of TYPE_OPS) {
      if (e.op && e.op[op]) {
        taken.push(opTypeName(e.Name, op))
      }
    }
  }

  byKey[key] = safeNames(all, taken, reserved, 'Type', fold)
  if (null != entityColl && 'object' === typeof entityColl) {
    _typeNames.set(entityColl, byKey)
  }
  return byKey[key]
}


const _constructorNames = new WeakMap<object, Record<string, Record<string, string>>>()

// The constructor each entity's class takes, as `form` writes it, numbered
// from 2 where a data, op or class name or another constructor holds it.
function constructorNames(entityColl: any, key: string, form: (cls: string) => string):
  Record<string, string> {
  const byKey = _constructorNames.get(entityColl) || {}
  if (null != byKey[key]) {
    return byKey[key]
  }

  const ents = deriveEntityNames(entityColl)
  const classes = entityClassNames(entityColl)
  const taken = new Set<string>(Object.values(classes))
  for (const e of ents) {
    taken.add(e.Name)
    for (const op of TYPE_OPS) {
      if (e.op && e.op[op]) {
        taken.add(opTypeName(e.Name, op))
      }
    }
  }

  const out: Record<string, string> = {}
  for (const e of ents) {
    const base = form(classes[e.name])
    let name = base
    for (let n = 2; taken.has(name); n++) {
      name = base + n
    }
    taken.add(name)
    out[e.name] = name
  }

  byKey[key] = out
  if (null != entityColl && 'object' === typeof entityColl) {
    _constructorNames.set(entityColl, byKey)
  }
  return out
}


// The member a type declares for each of `names`, as `form` writes it: a name
// that is its own form keeps it, and one that meets it is numbered from 2.
function memberNames(names: string[], form: (name: string) => string): string[] {
  const taken = new Set(names.filter((name) => name === form(name)))
  return names.map((name) => {
    const base = form(name)
    if (name === base) return name
    let member = base
    for (let n = 2; taken.has(member); n++) {
      member = base + n
    }
    taken.add(member)
    return member
  })
}


type MatchTypeRule = {
  // Other names the language declares beside each entity's types.
  held?: (entityColl: any) => string[]
  // The data type's name, where the language renames one it reserves.
  typeName?: (ent: any, entityColl: any) => string
}

const _matchTypeNames = new WeakMap<object, Record<string, Record<string, string>>>()

// The type an entity's match takes, `<Name>Match`, numbered from 2 where a
// data, op or class name, a name the rule holds, or another match type has it.
function matchTypeNames(entityColl: any, key: string, rule: MatchTypeRule = {}): Record<string, string> {
  const byKey = _matchTypeNames.get(entityColl) || {}
  if (null != byKey[key]) {
    return byKey[key]
  }

  const ents = deriveEntityNames(entityColl)
  const held = new Set<string>(Object.values(entityClassNames(entityColl)))
  if (null != rule.held) {
    rule.held(entityColl).forEach((n) => held.add(n))
  }
  for (const e of ents) {
    held.add(null != rule.typeName ? rule.typeName(e, entityColl) : e.Name)
    for (const op of TYPE_OPS) {
      if (e.op && e.op[op]) {
        held.add(opTypeName(e.Name, op))
      }
    }
  }

  const out: Record<string, string> = {}
  for (const e of ents) {
    let name = e.Name + 'Match'
    for (let n = 2; held.has(name); n++) {
      name = e.Name + 'Match' + n
    }
    held.add(name)
    out[e.name] = name
  }

  byKey[key] = out
  if (null != entityColl && 'object' === typeof entityColl) {
    _matchTypeNames.set(entityColl, byKey)
  }
  return out
}


function isReservedName(name: string, language: Language): boolean {
  return true === language.reserved?.has(name)
}


// The name, with a trailing `_` where the language reserves it.
function safeVarName(name: string, language: Language): string {
  return isReservedName(name, language) ? name + '_' : name
}


// Backing fields the generated SDK object already holds, in every target that
// caches its entity accessors in `_<name>`: an accessor's cache slot of the
// same name would hand back the SDK's own field.
const SDK_FIELDS = new Set([
  'binary', 'client', 'entctx', 'op_allowed', 'op_denied', 'options', 'raw_request', 'rootctx',
  'secrets', 'utility',
])


function entityCacheField(name: string): string {
  return SDK_FIELDS.has(String(name).toLowerCase()) ? name + '_' : name
}


function exampleVarName(name: string, language: Language): string {
  const v = safeVarName(name, language)
  if ('client' === v) return v + '_'
  if ((language.globals || []).includes(v)) return v + '_'
  return v
}


// A file example's variable for its entity: the entity's usual example name,
// unless the example declares that name for something of its own.
function fileExampleVarName(name: string, language: Language, locals: string[]): string {
  let v = exampleVarName(name, language)
  while (locals.includes(v)) {
    v += '_'
  }
  return v
}


// Plurals go on a fixed noun, never on an entity name.
function entityItemsPhrase(name: string): string {
  return 'the ' + name + ' items'
}


// What an example's call does, as the comment over it says.
function entityOpPhrase(op: string, name: string): string {
  return op.charAt(0).toUpperCase() + op.slice(1) +
    ('create' === op ? ' a new ' : ' a specific ') + name
}


// The variable holding a list result, from the variable for one of its items.
function entityListVar(name: string, language: Language): string {
  const base = trimCharEnd(String(name), '_')
  if ('kebab' === language.words) return base + '-list'
  if ('snake' === language.words) return base + '_list'
  return base + 'List'
}


function prefixLeadingDigit(s: string): string {
  if (null == s || '' === s) return s
  const first = s.charCodeAt(0)
  if (first < 48 || first > 57) return s
  const letter = s.match(/[a-zA-Z]/)
  const upper = null != letter && letter[0] >= 'A' && letter[0] <= 'Z'
  return (upper ? 'N' : 'n') + s
}


export type {
  MatchTypeRule,
}

export {
  isReservedName,
  safeVarName,
  exampleVarName,
  fileExampleVarName,
  entityItemsPhrase,
  entityOpPhrase,
  entityListVar,
  entityCacheField,
  entityNames,
  constructorNames,
  matchTypeNames,
  memberNames,
  prefixLeadingDigit,
  safeNames,
  typeNames,
}
