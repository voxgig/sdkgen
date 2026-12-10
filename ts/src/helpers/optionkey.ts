import { KIT } from '@voxgig/apidef'

import { fact } from './facts'
import { jsKey } from './naming'
import { pathKeys } from './option'
import type { OptionRecord } from './option'


// [key, value, note?]: a value is code, or the pairs of a map nested under its key.
type OptionPairs = [string, any, string?][]


function activeRecord(model: any, id: string): OptionRecord | undefined {
  const rec: OptionRecord | undefined = fact(model.main[KIT], 'option')[id]
  return null != rec && true === rec.active ? rec : undefined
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


// With an indent, one key per line, each note a comment on the line before it.
function jsObject(pairs: OptionPairs, indent?: string, step: string = '  '): string {
  if (null == indent) {
    return 0 === pairs.length ? '{}' : '{ ' + pairs.map(([k, v]) =>
      jsKey(k) + ': ' + (Array.isArray(v) ? jsObject(v) : v)).join(', ') + ' }'
  }
  const inner = indent + step
  return '{' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '// ' + note) +
    '\n' + inner + jsKey(k) + ': ' + (Array.isArray(v) ? jsObject(v, inner, step) : v) + ',')
    .join('') + '\n' + indent + '}'
}


export type {
  OptionPairs,
}

export {
  jsObject,
  optionPairs,
  optionPath,
  serverVariableOption,
}
