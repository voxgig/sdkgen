import { each } from 'jostraca'
import { KIT, getModelPath } from '@voxgig/apidef'

import { configOff } from '../utility'
import { fact } from './facts'
import { targetFeatures } from './applicability'
import { entitySpecs } from './canonSpec'
import { EXCHANGE_FEATURE, optionRead } from './credential'
import {
  assembleOptionSpec, checkedSpec, featureRecords, featureSpec, legacyRoot, schemeBound,
  schemeSlots, tableEntries,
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
  const features = targetFeatures(model, null == targetname ? undefined : targetname)
  return assembleOptionSpec(targetRecords(model, Object.keys(features)), features, targetname,
    legacyRoot(model.main[KIT]))
}


// What a target's make-options builds its table from: one entry per option.
function optionTable(model: any, targetname: string): OptionEntry[] {
  const features = Object.keys(targetFeatures(model, targetname))
  return tableEntries(targetRecords(model, features), features, targetname,
    configOff(model, targetname), schemeBound(model.main[KIT]))
}


// The records as a target holds them: as in a model with every feature it does
// not take switched off.
function targetRecords(model: any, features: string[]): OptionRecord[] {
  const kit = model.main[KIT]
  const records = Object.values(fact(kit, 'option')) as OptionRecord[]
  const apart = (rec: OptionRecord) => null != rec.serves && !features.includes(rec.serves.feature)
  if (!records.some(apart)) {
    return records
  }
  const bound = schemeSlots(kit)
  const exchange = features.includes(EXCHANGE_FEATURE)
  return records.map((rec) => {
    if (!apart(rec)) {
      return rec
    }
    const held: OptionRecord = { ...rec }
    delete held.serves
    return rec.active && !optionRead(rec.name, exchange, bound) ?
      { ...held, active: false, unused: '' } : held
  })
}


// The ids of the options on in the model that a target holds off.
function heldOff(model: any, target: any): Set<string> {
  const name = 'string' === typeof target ? target : target?.name
  if ('string' !== typeof name) {
    return new Set()
  }
  const on = fact(model.main[KIT], 'option')
  return new Set(targetRecords(model, Object.keys(targetFeatures(model, name)))
    .filter((rec) => !rec.active && true === on[rec.name]?.active)
    .map((rec) => rec.name))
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


export {
  heldOff,
  optionSpec,
  optionTable,
  assembledOptionSpec,
  featureOptionSpec,
  entitySpecMap,
}
