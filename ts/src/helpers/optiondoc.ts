import { KIT } from '@voxgig/apidef'

import { configOptions } from '../utility'
import { targetFeatures } from './applicability'
import { alternatives, isAnyOf, sentinel } from './canonSpec'
import { renderValue, sentinelName } from './doctext'
import type { DocText } from './doctext'
import {
  OPTION_GROUPS, assembleOptionSpec, clone, featureOptions, isOptionKey, legacyRoot, placeDefaults,
} from './option'
import type { OptionRecord } from './option'


// A row of the client options table, before its texts are escaped. `id` and
// `group` are those of the record set at the row's path.
type OptionDocRow = {
  name: string
  id?: string
  group: string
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
    if (S_CHILD === spec[0]) {
      return 'list'
    }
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


// A record typed apart from its default: the spec holds the type, the table the default.
function typedDefault(rec: OptionRecord | undefined): any {
  return undefined === rec?.type ? undefined : rec.default
}


function valueAt(obj: any, path: string[]): any {
  return path.reduce((at: any, key: string) => isMap(at) ? at[key] : undefined, obj)
}


// A group's place in the table: the concerns in their order, then any other
// group by name, then rows with none.
function groupRank(group: string): [number, string] {
  const at = OPTION_GROUPS.indexOf(group)
  return -1 < at ? [at, ''] : '' === group ? [OPTION_GROUPS.length + 1, ''] :
    [OPTION_GROUPS.length, group]
}


function byGroup(a: OptionDocRow, b: OptionDocRow): number {
  const [ra, ga] = groupRank(a.group)
  const [rb, gb] = groupRank(b.group)
  return ra - rb || (ga < gb ? -1 : ga > gb ? 1 : 0) || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
}


// One row per option of the assembled spec, by group and then by name. A
// block's members are rows of their own, named by their dotted path, and the
// block is a row before them where a record is set at its path.
function optionDocRows(model: any, records: OptionRecord[]): OptionDocRow[] {
  const client = new Map<string, OptionRecord>(records
    .filter((rec) => rec.active && null == rec.feature)
    .map((rec) => [rec.path, rec]))
  if (0 === client.size) {
    return []
  }

  const configured = clone(configOptions(model))
  placeDefaults(records, configured, {})
  const rows: OptionDocRow[] = []

  // A block's value leaves out the members whose own default is not printed.
  const shown = (value: any, name: string): any => !isMap(value) ? value :
    Object.fromEntries(Object.entries(value)
      .filter(([key]: [string, any]) => true !== client.get(name + '.' + key)?.secret)
      .map(([key, member]: [string, any]) => [key, shown(member, name + '.' + key)]))

  const walk = (spec: any, path: string[]) => {
    for (const key of Object.keys(spec).filter(isOptionKey).sort()) {
      const at = [...path, key]
      const name = at.join('.')
      const block = isMap(spec[key]) && !isOpenMap(spec[key])
      const rec = client.get(name)
      if (!block || undefined !== rec) {
        const credential = true === rec?.secret
        rows.push({
          name,
          id: rec?.name,
          group: rec?.group ?? '',
          type: optionType(true === rec?.required ? rec.type ?? spec[key] : spec[key]),
          value: credential ? undefined : shown(startValue(spec[key],
            valueAt(configured, at) ?? typedDefault(rec)), name),
          desc: rec?.desc ?? '',
          required: rec?.when?.required.desc ?? '',
          credential,
        })
      }
      if (block) {
        walk(spec[key], at)
      }
    }
  }
  walk(assembleOptionSpec(records, targetFeatures(model, undefined), undefined,
    legacyRoot(model.main[KIT])), [])

  return rows.sort(byGroup)
}


// Each row's fact, in table order; its escaped texts are placed beside it.
// `decided` is keyed by record id.
function optionDocFacts(rows: OptionDocRow[], decided: any): Record<string, any> {
  return Object.fromEntries(rows.map((row: OptionDocRow) => [row.name, {
    name: row.name,
    ...(null == row.id ? {} : { id: row.id }),
    group: row.group,
    credential: row.credential,
    listed: false !== (isMap(decided) && null != row.id ? decided[row.id]?.listed : undefined),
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


// Each option of a feature by the name a caller sets it under: its default,
// else its type, beside the feature.
function featureOptionTexts(kit: any, records: OptionRecord[]): DocText[] {
  return (Object.values(kit.feature ?? {}) as any[]).flatMap((feat: any) =>
    featureOptions(feat, records).map(([name, rec]) => {
      const typed = undefined === rec.default || rec.secret
      return {
        raw: typed ? optionType(rec.type ?? rec.default) : renderValue(rec.default),
        vendor: false, at: feat, path: ['option', name, typed ? 'type' : 'value'],
      }
    }))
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
  featureOptionTexts,
  optionDocRows,
  optionDocFacts,
  optionDocTexts,
  optionType,
}
