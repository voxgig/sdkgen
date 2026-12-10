import { each } from 'jostraca'
import { KIT, getModelPath } from '@voxgig/apidef'

import { configOff } from '../utility'
import { fact } from './facts'
import { targetFeatures } from './applicability'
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
  optionSpec,
  optionTable,
  assembledOptionSpec,
  featureOptionSpec,
  entitySpecMap,
}
