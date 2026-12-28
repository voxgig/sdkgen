
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { entityCollection, entityNames, exampleVarName, safeNames } from '@voxgig/sdkgen'


const RESERVED = new Set<string>([
  'after', 'and', 'catch', 'do', 'else', 'end', 'false', 'fn', 'in', 'nil',
  'not', 'or', 'rescue', 'true', 'when',
])


// Erlang's zero-arity built-ins (`erl_internal:is_type/2`), Elixir's own, and
// `record`, which compiles only with a warning that it overrides the built-in.
const ELIXIR_BUILTIN_TYPES = new Set<string>([
  'any', 'arity', 'atom', 'binary', 'bitstring', 'bool', 'boolean', 'byte',
  'char', 'charlist', 'dynamic', 'float', 'function', 'identifier', 'integer',
  'iodata', 'iolist', 'keyword', 'list', 'map', 'maybe_improper_list', 'mfa',
  'module', 'neg_integer', 'nil', 'no_return', 'node', 'non_neg_integer',
  'none', 'nonempty_binary', 'nonempty_bitstring', 'nonempty_charlist',
  'nonempty_list', 'nonempty_maybe_improper_list', 'nonempty_string',
  'number', 'pid', 'port', 'pos_integer', 'record', 'reference', 'string',
  'struct', 'term', 'timeout', 'tuple', 'var',
])


function isElixirReservedType(name: string): boolean {
  return ELIXIR_BUILTIN_TYPES.has(name) || RESERVED.has(name)
}


// For the bare entity type alone.
function elixirSafeTypeName(name: string): string {
  return isElixirReservedType(name) ? name + '_type' : name
}


const _elixirTypeNames = new WeakMap<object, Record<string, string>>()


// The bare type each entity declares in the one types module: a safe name
// another entity already holds (`mfa` beside `mfa_type`) takes the lowest
// free number from 2.
function elixirTypeNames(entityColl: any): Record<string, string> {
  const cached = _elixirTypeNames.get(entityColl)
  if (null != cached) {
    return cached
  }

  const all = entityNames(entityColl)
  const out = safeNames(all, all.filter((n) => !isElixirReservedType(n)),
    isElixirReservedType, '_type')

  if (null != entityColl && 'object' === typeof entityColl) {
    _elixirTypeNames.set(entityColl, out)
  }
  return out
}


function elixirTypeName(ent: any, entityColl: any): string {
  return elixirTypeNames(entityColl)[ent?.name] ?? elixirSafeTypeName(ent?.name)
}


const _elixirAccessors = new WeakMap<object, Record<string, string>>()


// The main module's own functions, and Kernel's that it calls.
const SDK_FUNCTIONS = new Set<string>([
  'def', 'defmodule', 'defp', 'direct', 'get_root_ctx', 'get_utility',
  'graphql', 'if', 'is_binary', 'is_boolean', 'mode', 'new', 'op_denied',
  'options', 'prepare', 'raise', 'raw_request', 'test', 'to_string', 'unless',
])


// The function the main module gives an entity (`Demo.widget(client)`). A
// reserved word does not parse as one, and one of the module's own functions
// would meet it, so either takes `_entity`, numbered when another entity
// already has that name.
function elixirAccessorNames(entityColl: any): Record<string, string> {
  const cached = _elixirAccessors.get(entityColl)
  if (null != cached) {
    return cached
  }

  const all = entityNames(entityColl)
  const reserved = (name: string) => RESERVED.has(name) || SDK_FUNCTIONS.has(name)
  const out = safeNames(all, all.filter((n) => !reserved(n)), reserved, '_entity')

  if (null != entityColl && 'object' === typeof entityColl) {
    _elixirAccessors.set(entityColl, out)
  }
  return out
}


function elixirAccessor(ent: any, entityColl: any): string {
  return elixirAccessorNames(entityColl)[ent?.name] ?? ent?.name
}


// `#` too: a double-quoted elixir string interpolates `#{...}`.
function literal(s: string): string {
  return '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/#/g, '\\#')
    .replace(/\n/g, '\\n').replace(/\t/g, '\\t').replace(/\r/g, '\\r') + '"'
}


const hex = (c: string, width: number) => c.codePointAt(0)!.toString(16).padStart(width, '0')


const varName: LanguageCall['varName'] = (name) => exampleVarName(name, LANG)


const factory: LanguageCall['factory'] = (x) => `${x.model.const.Name}.${elixirAccessor(x.ent, entityCollection(x.model))}(sdk)`


const map = (pairs: [string, string][]): string =>
  `%{${pairs.map(([k, v]) => `${literal(k)} => ${v}`).join(', ')}}`


const grammar: Grammar = {
  str: literal, int: '1', float: '1', bool: 'true', nul: 'nil', arr: '[]', obj: '%{}',
  map: (pairs, x) => `${x.model.const.Name}.Helpers.deep(${map(pairs)})`,
  // list takes no match at all; the other ops take an empty one.
  none: (op, x) => 'list' === op ? '' : `${x.model.const.Name}.Helpers.deep(%{})`,
}


const LANG: Language = {
  name: 'elixir',

  type: {
    canon: {
      STRING: 'String.t()',
      INTEGER: 'integer()',
      NUMBER: 'float()',
      BOOLEAN: 'boolean()',
      NULL: 'nil',
      ARRAY: 'list()',
      OBJECT: 'map()',
      ANY: 'any()',
      BINARY: 'binary() | struct()',
    },
    any: 'any()',
    union: ' | ',
  },

  string: {
    dollar: '\\u0024',
    literal,
  },

  value: {
    nul: grammar.nul,
    map,
  },

  reserved: RESERVED,
  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'elixir',

  package: {
    name: (x) => String(x.slug).toLowerCase().replace(/[^a-z0-9_]+/g, '_'),
    registries: { hex: 'Hex' },
  },

  sdk: {
    testClient: (Name) => Name + '.test()',
  },
}


export {
  LANG,
  isElixirReservedType,
  elixirSafeTypeName,
  elixirTypeNames,
  elixirTypeName,
  elixirAccessorNames,
  elixirAccessor,
}
