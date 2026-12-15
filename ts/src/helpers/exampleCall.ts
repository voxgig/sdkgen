import { canonScalarKey } from './canonType'
import { exampleArgItems } from './opExample'
import type { ArgItem } from './opExample'
import type { Language } from './language'


type ExampleInput = {
  model: any
  ent: any
  op: string
  idF: string | null
}

type ExampleParts = {
  // A local naming the entity, clear of the names the examples declare.
  v: string
  // The expression that makes the entity, from `client` (`sdk` in elixir).
  factory: string
  // The primary op's argument, or the language's empty value.
  arg: string
}

type Grammar = {
  str: (s: string) => string
  int: string
  float: string
  bool: string
  nul: string
  arr: string
  obj: string
  map: (pairs: [string, string][], x: ExampleInput) => string
  none: (op: string, x: ExampleInput) => string
  // Map.of rejects a null value.
  dropNull?: boolean
}


// The names the wording tables' own examples declare or are given, which an
// entity variable would shadow; zig refuses any shadowing outright.
const EXAMPLE_TAKEN = new Set(['client', 'err', 'result', 'sdk', 'std', 'h', 'e', 'i', 'item'])


function entityName(ent: any): string {
  return ent.Name || (ent.name[0].toUpperCase() + ent.name.slice(1))
}

// An id is numeric when its type is, and otherwise the string the ts row sends.
function valueFor(g: Grammar, it: ArgItem): string {
  const k = canonScalarKey(it.type)
  if (it.id) {
    return 'INTEGER' === k ? g.int : ('NUMBER' === k ? g.float : g.str('example_id'))
  }
  switch (k) {
    case 'NULL': return g.nul
    case 'INTEGER': return g.int
    case 'NUMBER': return g.float
    case 'BOOLEAN': return g.bool
    case 'ARRAY': return g.arr
    case 'OBJECT': return g.obj
    default: return g.str('example')
  }
}


// The parts of a primary-op example in a language whose `call` part says how
// it names an entity, makes one and writes a value.
function exampleParts(language: Language, x: ExampleInput): ExampleParts {
  const call = language.call
  if (null == call) {
    throw new Error(`sdkgen: no call grammar for the language '${language.name}'`)
  }
  const g = call.grammar
  const items = exampleArgItems(x.ent, x.op, x.idF)
    .filter((it: ArgItem) => !g.dropNull || 'NULL' !== canonScalarKey(it.type))
  const v = call.varName(x.ent.name)
  return {
    v: EXAMPLE_TAKEN.has(v) ? v + '_' : v,
    factory: call.factory(x),
    arg: 0 === items.length ? g.none(x.op, x) :
      g.map(items.map((it: ArgItem) => [it.name, valueFor(g, it)]), x),
  }
}


export {
  exampleParts,
  entityName,
}

export type {
  ExampleInput,
  ExampleParts,
  Grammar,
}
