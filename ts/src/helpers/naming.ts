import { CANON_OP_ORDER, deriveEntityNames, entityClassNames, entityConstructorNames, opTypeName } from './opShape'
import type { Language } from './language'


// The name each entity takes over a whole collection: one the language
// reserves takes `suffix`, and one that another entity already holds the
// lowest free number from 2. `fold` compares as a case-insensitive language.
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

// The data type each entity declares, over the whole collection: an escaped
// name never lands on a name another entity derives for a type or an op type.
// `key` names the caller's rule, which the result is kept under.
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


type MatchTypeRule = {
  // The language also declares a constructor beside each entity.
  constructors?: boolean
  // The data type's name, where the language renames one it reserves.
  typeName?: (ent: any, entityColl: any) => string
}

const _matchTypeNames = new WeakMap<object, Record<string, Record<string, string>>>()

// The type an entity's match takes, `<Name>Match`, numbered from 2 where a
// data, op or class name, a constructor, or another match type holds it.
// `key` names the caller's rule, which the result is kept under.
function matchTypeNames(entityColl: any, key: string, rule: MatchTypeRule = {}): Record<string, string> {
  const byKey = _matchTypeNames.get(entityColl) || {}
  if (null != byKey[key]) {
    return byKey[key]
  }

  const ents = deriveEntityNames(entityColl)
  const held = new Set<string>(Object.values(entityClassNames(entityColl)))
  if (rule.constructors) {
    Object.values(entityConstructorNames(entityColl)).forEach((n) => held.add(n))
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


// A collision-free variable name for the language: the name unchanged unless
// it is reserved, in which case a trailing `_` is appended.
function safeVarName(name: string, language: Language): string {
  return isReservedName(name, language) ? name + '_' : name
}


// Backing fields the generated SDK object already holds, in EVERY target that
// caches its entity accessors in `_<name>`. php spells it `$this->_utility`
// and lua `self._utility`, but it is one hazard: the accessor's cache slot
// silently aliases the SDK's own field, so `client:Utility()` hands back the
// internal utility object and every entity method on it is nil.
const SDK_FIELDS = new Set(['rootctx', 'utility', 'client', 'entctx'])


/**
 * The backing field for an entity accessor's cache slot (`$this->_<name>`,
 * `self._<name>`). Target-neutral: the colliding names are the SDK's own
 * fields, which the targets share.
 */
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


// The variable holding a list result, from the variable for one of its items.
function entityListVar(name: string, language: Language): string {
  const base = String(name).replace(/_+$/, '')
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
  entityListVar,
  entityCacheField,
  entityNames,
  matchTypeNames,
  prefixLeadingDigit,
  safeNames,
  typeNames,
}
