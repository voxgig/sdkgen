import { KIT } from '@voxgig/apidef'

import { configOptions } from '../utility'
import { alternatives, isAnyOf, sentinel } from './canonSpec'
import { renderValue, sentinelName } from './doctext'
import type { DocText } from './doctext'
import { assembledOptionSpec } from './optspec'


// A row of the client options table, before its texts are escaped.
type OptionDocRow = {
  name: string
  type: string
  value?: any
  desc: string
  // The desc in a project that requires the credential, '' where it is the same.
  required: string
  credential: boolean
}


const S_CHILD = sentinel('CHILD')
const S_OPEN = sentinel('OPEN')


function isMap(v: any): boolean {
  return null != v && 'object' === typeof v && !Array.isArray(v)
}


function isSentinel(v: any): boolean {
  return 'string' === typeof v && /^`\$/.test(v)
}


// Struct's own keys, and internal keys wrapped in double underscores, name no option.
function isOptionKey(key: string): boolean {
  return !isSentinel(key) && !/^__\w+__$/.test(key)
}


// A map whose keys the caller chooses is one row; any other map is a block.
function isOpenMap(spec: any): boolean {
  return undefined !== spec[S_CHILD] || true === spec[S_OPEN] ||
    0 === Object.keys(spec).filter(isOptionKey).length
}


// Struct's word for a spec, as the feature reference prints a type.
function optionType(spec: any): string {
  if (isMap(spec)) {
    return 'map'
  }
  if (Array.isArray(spec)) {
    const members = isAnyOf(spec) ? alternatives(spec) : isSentinel(spec[0]) ? spec.slice(1) : null
    return null == members ? 'list' : [...new Set(members.map(optionType))].join(' | ')
  }
  return isSentinel(spec) ? sentinelName(spec) : typeof spec
}


// What validate fills for an absent option.
function specDefault(spec: any): any {
  if (isMap(spec)) {
    return Object.fromEntries(Object.keys(spec).filter(isOptionKey)
      .map((key: string) => [key, specDefault(spec[key])])
      .filter(([, dflt]: any[]) => undefined !== dflt))
  }
  return Array.isArray(spec) || isSentinel(spec) ? undefined : spec
}


// The generated config's value, else the spec's. A map's empty entries set
// nothing, and a map left with no entry has no default.
function startValue(spec: any, configured: any): any {
  if (!isMap(spec)) {
    return undefined === configured ? specDefault(spec) : configured
  }
  const entries = Object.entries({ ...specDefault(spec), ...(isMap(configured) ? configured : {}) })
    .filter(([, v]: [string, any]) => !(isMap(v) && 0 === Object.keys(v).length))
  return 0 === entries.length ? undefined : Object.fromEntries(entries)
}


function valueAt(obj: any, path: string[]): any {
  return path.reduce((at: any, key: string) => isMap(at) ? at[key] : undefined, obj)
}


// One row per option of the assembled spec, in name order. A block's members
// are rows of their own, named by their dotted path, and the block is a row
// before them where `optdoc` describes it.
function optionDocRows(model: any): OptionDocRow[] {
  const kit = model?.main?.[KIT]
  if (!isMap(kit?.optspec)) {
    return []
  }

  const configured = configOptions(model)
  const docs = isMap(kit.optdoc) ? kit.optdoc : {}
  const rows: OptionDocRow[] = []

  // A block's value leaves out the members whose own default is not printed.
  const shown = (value: any, name: string): any => !isMap(value) ? value :
    Object.fromEntries(Object.entries(value)
      .filter(([key]: [string, any]) => true !== docs[name + '.' + key]?.credential)
      .map(([key, member]: [string, any]) => [key, shown(member, name + '.' + key)]))

  const walk = (spec: any, path: string[]) => {
    for (const key of Object.keys(spec).filter(isOptionKey).sort()) {
      const at = [...path, key]
      const name = at.join('.')
      const block = isMap(spec[key]) && !isOpenMap(spec[key])
      if (!block || isMap(docs[name])) {
        const doc = isMap(docs[name]) ? docs[name] : {}
        const credential = true === doc.credential
        rows.push({
          name,
          type: optionType(spec[key]),
          value: credential ? undefined : shown(startValue(spec[key], valueAt(configured, at)), name),
          desc: 'string' === typeof doc.desc ? doc.desc : '',
          required: 'string' === typeof doc.required ? doc.required : '',
          credential,
        })
      }
      if (block) {
        walk(spec[key], at)
      }
    }
  }
  walk(assembledOptionSpec(model), [])

  return rows
}


// Each row's fact, in table order; its escaped texts are placed beside it.
function optionDocFacts(rows: OptionDocRow[], decided: any): Record<string, any> {
  return Object.fromEntries(rows.map((row: OptionDocRow) => [row.name, {
    name: row.name,
    credential: row.credential,
    listed: false !== (isMap(decided) ? decided[row.name]?.listed : undefined),
  }]))
}


function optionDocTexts(kit: any, rows: OptionDocRow[]): DocText[] {
  const texts: DocText[] = []
  const add = (row: OptionDocRow, part: string, raw: string) =>
    texts.push({ raw, vendor: false, at: kit, path: ['optdoc', row.name, part] })

  for (const row of rows) {
    add(row, 'type', row.type)
    if (undefined !== row.value) {
      add(row, 'value', renderValue(row.value))
    }
    if ('' !== row.desc) {
      add(row, 'desc', row.desc)
    }
    if ('' !== row.required) {
      add(row, 'required', row.required)
    }
  }
  return texts
}


// Once the auth facts are known, a row's escaped `required` text replaces its desc.
function chooseOptionDescs(kit: any, rows: OptionDocRow[]): void {
  const required = true === kit.fact?.auth?.required
  for (const row of rows) {
    const doc = kit.fact?.optdoc?.[row.name]
    if (isMap(doc) && undefined !== doc.required) {
      if (required) {
        doc.desc = doc.required
      }
      delete doc.required
    }
  }
}


export type {
  OptionDocRow,
}

export {
  chooseOptionDescs,
  optionDocRows,
  optionDocFacts,
  optionDocTexts,
  optionType,
}
