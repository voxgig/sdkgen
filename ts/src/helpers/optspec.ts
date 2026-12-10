import { each } from 'jostraca'
import { KIT, getModelPath } from '@voxgig/apidef'

import { configOff } from '../utility'
import { fact } from './facts'
import { providedBy, targetFeatures } from './applicability'
import { jsKey } from './naming'
import { entitySpecs } from './canonSpec'
import {
  assembleOptionSpec, checkedSpec, featureRecords, featureSpec, legacyRoot, schemeBound,
  tableEntries,
} from './option'
import type { OptionEntry, OptionRecord } from './option'


function featureOptionSpec(feat: any): Record<string, any> {
  return featureSpec(feat, featureRecords(feat))
}


// The assembled option spec for a target, from the option records.
//
// `targetname` gates the feature half exactly as `configDefinition` does: a
// target must not validate against — or document — a feature it has no
// implementation for. Without a name every active feature is included.
function optionSpec(model: any, targetname?: string): Record<string, any> {
  return checkedSpec(targetname, assembledOptionSpec(model, targetname))
}


function assembledOptionSpec(model: any, targetname?: string): Record<string, any> {
  const records = Object.values(fact(model.main[KIT], 'option')) as OptionRecord[]
  return assembleOptionSpec(records,
    targetFeatures(model, null == targetname ? undefined : targetname), targetname,
    legacyRoot(model.main[KIT]))
}


// What a target's make-options builds its table from: one entry per option.
function optionTable(model: any, targetname: string): OptionEntry[] {
  const records = Object.values(fact(model.main[KIT], 'option')) as OptionRecord[]
  return tableEntries(records, Object.keys(targetFeatures(model, targetname)), targetname,
    configOff(model, targetname), schemeBound(model.main[KIT]))
}


// Where a caller of the target writes what the generator sets at a path: the
// model's path in a target that reads options through the table, and
// undefined where the model retired the option there.
function optionPath(model: any, targetname: string, home: string): string | undefined {
  const target = model.main?.[KIT]?.target?.[targetname]
  if (null == target || !providedBy(target).includes('option')) {
    return home
  }
  const under = (path: string) => home === path || home.startsWith(path + '.')
  const table = optionTable(model, targetname)
  if (table.some((entry) => null != entry.retired && under(entry.path))) {
    return undefined
  }
  const moved = table.filter((entry) => null != entry.home && under(entry.home))
    .sort((a, b) => (b.home as string).length - (a.home as string).length)[0]
  return null == moved ? home : moved.path + home.slice((moved.home as string).length)
}


// An example's client option by the generator's path: code or map entries, and a note.
type OptionField = [string, string | [string, string][], string?]

type OptionNode = {
  key: string, code?: string, entries?: [string, string][], note?: string, fields?: OptionNode[]
}


// The fields as a caller of the target writes them, each where the model sets
// it, nested by path in the order given. A retired option is left out.
function optionNodes(model: any, targetname: string, fields: OptionField[]): OptionNode[] {
  const out: OptionNode[] = []
  for (const [home, value, note] of fields) {
    const path = optionPath(model, targetname, home)
    if (null == path) {
      continue
    }
    const keys = path.split('.')
    let level = out
    for (const key of keys.slice(0, -1)) {
      let node = level.find((n) => key === n.key && null != n.fields)
      if (null == node) {
        node = { key, fields: [] }
        level.push(node)
      }
      level = node.fields as OptionNode[]
    }
    level.push({ key: keys[keys.length - 1], note,
      ...('string' === typeof value ? { code: value } : { entries: value }) })
  }
  return out
}


// The nodes as ts or js map fields: one a line at the indent given, else inline.
function jsOptionText(nodes: OptionNode[], indent?: string): string {
  const field = (node: OptionNode, at?: string): string => {
    const key = jsKey(node.key) + ': '
    const inner = null != at ? at + '  ' : undefined
    const body = null != node.code ? node.code :
      null != node.entries ? map(node.entries.map(([k, v]) => k + ': ' + v), inner) :
        map((node.fields as OptionNode[]).map((n) => field(n, inner)), inner, true)
    return null == at ? key + body :
      (null == node.note ? '' : '\n' + at + '// ' + node.note) + '\n' + at + key + body + ','
  }
  const map = (items: string[], at?: string, led = false): string => null == at ?
    '{ ' + items.join(', ') + ' }' :
    '{' + items.map((item) => led ? item : '\n' + at + item + ',').join('') + '\n' +
      at.slice(2) + '}'
  return nodes.map((node) => field(node, indent)).join(null == indent ? ', ' : '')
}


function entitySpecMap(model: any, targetname?: string): Record<string, any> | null {
  const feats = targetFeatures(model, null == targetname ? undefined : targetname)
  const validate = (feats as any).validate

  if (null == validate || false === validate.active) {
    return null
  }

  const entity = getModelPath(model, `main.${KIT}.entity`, { required: false }) || {}

  const specs: Record<string, any> = {}
  each(entity).forEach((ent: any) => {
    if (null == ent || null == ent.name) {
      return
    }
    specs[ent.name] = entitySpecs(ent)
  })

  return checkedSpec(targetname, specs)
}


export type {
  OptionField,
  OptionNode,
}

export {
  jsOptionText,
  optionNodes,
  optionPath,
  optionSpec,
  optionTable,
  assembledOptionSpec,
  featureOptionSpec,
  entitySpecMap,
}
