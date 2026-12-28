import { each } from 'jostraca'
import { KIT } from '@voxgig/apidef'
import { canonScalarKey } from './canonType'
import { exampleArgItems } from './opExample'
import type { ArgItem } from './opExample'
import { entityIdField, entityOps, exampleReach } from './opShape'
import { optionPath } from './optionkey'
import type { Language } from './language'


type ExampleInput = {
  model: any
  ent: any
  op: string
  idF: string | null
}

// `v` names the entity, `factory` makes it and `arg` is its primary op's argument.
type ExampleParts = {
  v: string
  factory: string
  arg: string
}

type OwnFetchLoad = {
  at: string[]
  ent: any
  idF: string | null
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
  // For a map constructor that rejects a null value.
  dropNull?: boolean
}


// The names an example's own code declares or is given, which an entity's
// variable must not shadow.
const EXAMPLE_TAKEN = new Set(['client', 'err', 'result', 'sdk', 'std', 'h', 'e', 'i', 'item'])


function entityName(ent: any): string {
  return ent.Name || (ent.name[0].toUpperCase() + ent.name.slice(1))
}

function exampleValue(g: Grammar, type: any, placeholder: string = 'example'): string {
  switch (canonScalarKey(type)) {
    case 'NULL': return g.nul
    case 'INTEGER': return g.int
    case 'NUMBER': return g.float
    case 'BOOLEAN': return g.bool
    case 'ARRAY': return g.arr
    case 'OBJECT': return g.obj
    default: return g.str(placeholder)
  }
}


// An id is numeric when its type is, and otherwise a string.
function valueFor(g: Grammar, it: ArgItem): string {
  if (!it.id) {
    return exampleValue(g, it.type)
  }
  const k = canonScalarKey(it.type)
  return 'INTEGER' === k ? g.int : ('NUMBER' === k ? g.float : g.str('example_id'))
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


// What a README's test calls on a client that a block gives a transport of its own: the load of the
// first entity that keeps the JSON of its answer whole as its record, beside where the options hold
// the transport. Null where the SDK has no such load, or the project retired the option.
function ownFetchLoad(model: any): OwnFetchLoad | null {
  const at = optionPath(model, 'system.fetch')
  const ent = each(model.main[KIT].entity).find((e: any) => {
    if (null == e || false === e.active || !entityOps(e).includes('load')) return false
    const { pt } = exampleReach(e, 'load')
    return '`body`' === pt?.t?.res && 'graphql' !== pt.k && 'json' === (pt.rs?.kind ?? 'json')
  })
  return null == at || null == ent ? null : { at: at.split('.'), ent, idF: entityIdField(ent) }
}


export {
  exampleParts,
  exampleValue,
  entityName,
  ownFetchLoad,
}

export type {
  ExampleInput,
  ExampleParts,
  Grammar,
  OwnFetchLoad,
}
