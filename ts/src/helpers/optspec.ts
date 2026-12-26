import { each } from 'jostraca'
import { KIT, getModelPath } from '@voxgig/apidef'

import { configFeatures, configOff, configOptions } from '../utility'
import { fact } from './facts'
import { targetFeatures } from './applicability'
import { entitySpecs } from './canonSpec'
import { EXCHANGE_FEATURE, optionRead } from './credential'
import {
  assembleOptionSpec, checkedSpec, exampleOf, featureRecords, featureSpec, legacyRoot, memberAt,
  modelText, schemeBound, schemeSlots, startingOptions, tableEntries, unset,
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


// A default a project's record gives a feature's option, which the client
// starts from the feature's own config instead.
function warnFeatureDefaults(model: any, log: any): void {
  const kit = model.main[KIT]
  const records = Object.values(fact(kit, 'option')) as OptionRecord[]
  for (const rec of records.filter((r) => null != r.feature)) {
    const given = kit.option?.[rec.name]?.default
    if (undefined === given || JSON.stringify(given) === JSON.stringify(rec.default)) {
      continue
    }
    const write = modelText(['main', KIT, 'feature', rec.feature as string, 'config', 'options',
      ...configKeys(kit.feature[rec.feature as string], rec.key as string)]) +
      (rec.secret ? '...' : JSON.stringify(given))
    log.warn({
      point: 'option-default', option: rec.name, write,
      note: 'the default of option `' + rec.name + '` changes nothing: a client starts the option ' +
        "from its feature's own config. Set it there: " + write,
    })
  }
}


// A dotted key is a member of a map option, unless the feature declares the
// key itself.
function configKeys(feature: any, key: string): string[] {
  const own = [feature?.config?.options, feature?.config?.optspec]
    .some((at) => null != at && Object.prototype.hasOwnProperty.call(at, key))
  return own ? [key] : key.split('.')
}


// Each required option, with what a client starts it from before its caller sets one.
function requiredStarts(model: any): [OptionRecord, any][] {
  const records = Object.values(fact(model.main[KIT], 'option')) as OptionRecord[]
  const required = records.filter((rec) => rec.active && rec.required)
  if (0 === required.length) {
    return []
  }
  const held = startingOptions(records, configOptions(model), configFeatures(model),
    assembledOptionSpec(model))
  return required.map((rec) => [rec, null != rec.feature ? rec.default : memberAt(held, rec.path)])
}


function warnIdleRequired(model: any, log: any): void {
  for (const [rec, start] of requiredStarts(model)) {
    if (unset(start)) {
      continue
    }
    log.warn({
      point: 'option-required', option: rec.name,
      note: 'option `' + rec.name + '` is marked required, which refuses no client that leaves it ' +
        'out: each starts from ' + (rec.secret ? 'a default' : JSON.stringify(start)) + '.',
    })
  }
}


// Leaves an example on the records of the required options alone, and lists those a live
// client is refused without.
function placeExamples(model: any): void {
  const kit = model.main[KIT]
  const auth = fact(kit, 'auth')
  const named: Record<string, any> = {
    'auth.name': auth.name,
    'auth.scheme': fact(kit, 'sets')[0]?.name || auth.kind,
    'server.name': fact(kit, 'servers')[0]?.name,
  }
  // Given again, one of these would replace the server, the mode or the scheme a test chooses.
  const chosen = ['base', 'test.active',
    ...(1 < fact(kit, 'schemes').length ? ['auth.name', 'auth.prefix'] : [])]
  const starts = requiredStarts(model).filter(([rec, start]) => 'test' !== rec.feature &&
    (unset(start) || !chosen.includes(rec.name)))
  const examples = new Map(starts.map(([rec, start]) =>
    [rec, unset(start) ? exampleOf(rec, named[rec.name]) : start]))
  for (const rec of Object.values(fact(kit, 'option')) as OptionRecord[]) {
    delete rec.example
    if (undefined !== examples.get(rec)) {
      rec.example = examples.get(rec)
    }
  }
  const bound = schemeBound(kit)
  kit.fact.required = starts.filter(([rec, start]) => unset(start) && !bound.has(rec.path))
    .map(([rec]) => rec.name)
}


// What an example of a live client has to set, by id; `on` names the features it turns on.
function requiredOptions(model: any, target: any, on: string[] = []): [string, any][] {
  const name = 'string' === typeof target ? target : target.name
  const asked = fact(model.main[KIT], 'required') as string[]
  if (0 === asked.length) {
    return []
  }
  const active = (feature: string) => on.includes(feature) ||
    true === model.main[KIT].feature?.[feature]?.fact?.on
  return optionTable(model, name)
    .filter((entry) => asked.includes(entry.id) && undefined !== entry.example &&
      (null == entry.feature || active(entry.feature)))
    .map((entry) => [entry.id, entry.example])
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
  placeExamples,
  requiredOptions,
  warnFeatureDefaults,
  warnIdleRequired,
}
