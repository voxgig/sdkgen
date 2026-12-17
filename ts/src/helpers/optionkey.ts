import { KIT } from '@voxgig/apidef'

import { fact } from './facts'
import { pathKeys } from './option'
import type { OptionRecord } from './option'


// [key, value, note?]: a value is code, or the pairs of a map nested under its key.
type OptionPairs = [string, any, string?][]


function activeRecord(model: any, id: string): OptionRecord | undefined {
  const rec: OptionRecord | undefined = fact(model.main[KIT], 'option')[id]
  return null != rec && true === rec.active ? rec : undefined
}


// Scaffolding for components not yet ported to the option table of sdkgen 5,
// which name the primary scheme's credentials `apikey` and `password`: where
// that id names no active record, it reads as the record the scheme binds to
// the slot it stood for, until test/earlierids.test.ts has no pin left.
const EARLIER_SLOT: Record<string, number> = { apikey: 0, password: 1 }

let earlierWatch: ((id: string) => void) | undefined

function credentialId(model: any, id: string): string {
  const at = EARLIER_SLOT[id]
  if (null == at || null != activeRecord(model, id)) {
    return id
  }
  const bound = Object.values(fact(model.main[KIT], 'auth').slot ?? {})[at]
  if ('string' !== typeof bound) {
    return id
  }
  earlierWatch?.(id)
  return bound
}

function watchEarlierIds(watch?: (id: string) => void): void {
  earlierWatch = watch
}


// The options the primary scheme binds, by slot: its credential first.
function credentialIds(model: any): string[] {
  return Object.values(fact(model.main[KIT], 'auth').slot ?? {})
    .filter((id): id is string => 'string' === typeof id && null != activeRecord(model, id))
}


// Null where the record is retired or the model has none.
function optionPath(model: any, id: string): string | null {
  return activeRecord(model, credentialId(model, id))?.path ?? null
}


function serverVariableOption(model: any): string {
  return null == activeRecord(model, 'server.variable') ? 'server.name' : 'server.variable'
}


// Options that share a block share its pairs; one the model lacks is left out.
function optionPairs(model: any, values: [string, any, string?][]): OptionPairs {
  const out: OptionPairs = []
  for (const [id, value, note] of values) {
    const rec = activeRecord(model, credentialId(model, id))
    if (null == rec) {
      continue
    }
    const keys = pathKeys(rec)
    let at = out
    for (const key of keys.slice(0, -1)) {
      let pair = at.find(([k]) => k === key)
      if (null == pair || !Array.isArray(pair[1])) {
        pair = [key, []]
        at.push(pair)
      }
      at = pair[1]
    }
    const last = keys[keys.length - 1]
    const here = at.find(([k]) => k === last)
    if (null == here) {
      at.push(null == note ? [last, value] : [last, value, note])
    }
    else if (Array.isArray(here[1]) && Array.isArray(value)) {
      here[1].push(...value)
    }
    else {
      here[1] = value
    }
  }
  return out
}


// A map literal of option pairs, nested as the pairs are and spelled as the
// language says; '' for none.
function optionMap(pairs: OptionPairs, spell: {
  open: string, close: string, sep: string,
  key: (name: string) => string, str: (value: string) => string,
}): string {
  if (0 === pairs.length) {
    return ''
  }
  const map = (items: OptionPairs): string =>
    spell.open + items.map(([k, v]) => spell.key(k) + spell.sep +
      ('string' === typeof v ? spell.str(v) : map(v))).join(', ') + spell.close
  return map(pairs)
}


export type {
  OptionPairs,
}

export {
  credentialIds,
  optionPairs,
  optionMap,
  optionPath,
  serverVariableOption,
  watchEarlierIds,
}
