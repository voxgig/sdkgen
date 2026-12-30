import { KIT } from '@voxgig/apidef'

import { fact } from './facts'
import type { Language } from './language'
import { pathKeys, recordSpec, specKind } from './option'
import type { OptionRecord } from './option'
import { requiredOptions } from './optspec'
import { envToken } from './packageMeta'
import { valueLiteral } from './sourcestring'


// [key, value, note?]: a value is code, or the pairs of a map nested under its key.
type OptionPairs = [string, any, string?][]

// `text` where the variable's own text is the value, which is JSON otherwise.
type OptionVariable = { id: string, path: string, name: string, text: boolean, example: any }


function activeRecord(model: any, id: string): OptionRecord | undefined {
  const rec: OptionRecord | undefined = fact(model.main[KIT], 'option')[id]
  return null != rec && true === rec.active ? rec : undefined
}


// The options the primary scheme binds, by slot: its credential first.
function credentialIds(model: any): string[] {
  return Object.values(fact(model.main[KIT], 'auth').slot ?? {})
    .filter((id): id is string => 'string' === typeof id && null != activeRecord(model, id))
}


// Null where the record is retired or the model has none.
function optionPath(model: any, id: string): string | null {
  return activeRecord(model, id)?.path ?? null
}


function serverVariableOption(model: any): string {
  return null == activeRecord(model, 'server.variable') ? 'server.name' : 'server.variable'
}


// Options that share a block share its pairs; one the model lacks is left out.
function optionPairs(model: any, values: [string, any, string?][]): OptionPairs {
  const out: OptionPairs = []
  for (const [id, value, note] of values) {
    const rec = activeRecord(model, id)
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


// What a live client of a document passes: `values`, then each option the model
// refuses one without that they leave out, its example as `write` gives it. A
// feature's is asked for where `on` names it or the model starts it.
function clientPairs(model: any, target: any, language: Language, values: [string, any, string?][],
  on: string[] = [], write = (code: string): any => code): OptionPairs {
  const given = values.map(([id]) => id)
  const nested = (val: any): any =>
    null != val && 'object' === typeof val && !Array.isArray(val) && 0 < Object.keys(val).length ?
      Object.entries(val).map(([k, v]) => [k, nested(v)]) : write(valueLiteral(language, val))
  return optionPairs(model, [...values, ...requiredOptions(model, target, on)
    .filter(([id]) => !given.includes(id))
    .map(([id, val]): [string, any] => [id, nested(val)])])
}


// Each map of the second level becomes the code that `line` writes of it.
function optionLines(pairs: OptionPairs, line: (entry: OptionPairs) => string): OptionPairs {
  return pairs.map(([key, value, note]) => [key, !Array.isArray(value) ? value :
    value.map(([name, entry]: [string, any]) => [name, Array.isArray(entry) ? line(entry) : entry]), note])
}


// The environment variable a program takes each option of `requiredOptions` from.
function optionVariables(model: any, target: any, on: string[] = []): OptionVariable[] {
  const kit = model.main[KIT]
  const records: Record<string, OptionRecord> = fact(kit, 'option')
  return requiredOptions(model, target, on).map(([id, example]) => ({
    id, path: records[id].path, name: fact(kit, 'env').prefix + '_' + envToken(id),
    text: 'string' === specKind(recordSpec(records[id])), example,
  }))
}


// A map literal of option pairs, nested as the pairs are and spelled as the
// language says, but for a value given as `{ code }`; '' for none.
function optionMap(pairs: OptionPairs, spell: {
  open: string, close: string, sep: string,
  key: (name: string) => string, str: (value: string) => string,
}): string {
  if (0 === pairs.length) {
    return ''
  }
  const map = (items: OptionPairs): string =>
    spell.open + items.map(([k, v]) => spell.key(k) + spell.sep +
      ('string' === typeof v ? spell.str(v) : Array.isArray(v) ? map(v) : v.code)).join(', ') + spell.close
  return map(pairs)
}


export type {
  OptionPairs,
  OptionVariable,
}

export {
  clientPairs,
  credentialIds,
  optionLines,
  optionPairs,
  optionMap,
  optionPath,
  optionVariables,
  serverVariableOption,
}
