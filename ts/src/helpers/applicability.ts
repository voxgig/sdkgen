
import Fs from 'node:fs'

import { Aontu } from 'aontu'
import { KIT, getModelPath } from '@voxgig/apidef'

import { definitionPathAny, migrateIncludes } from './definition'
import { scaffoldFolder } from './shipped'
import { resolvesBundled } from '../action/resolve'


function tags(val: any): string[] {
  if (Array.isArray(val)) {
    return val.filter((t: any) => 'string' === typeof t)
  }

  if (null == val || 'object' !== typeof val) {
    return []
  }

  // A number is the version of what the tag names, as `option: 5`.
  return Object.keys(val).filter((name: string) => true === val[name] || 'number' === typeof val[name])
}


// A feature named true makes the map the whole list; one named false is out.
function carries(target: any, feature: any): boolean {
  const map = target?.feature?.carries
  if (null == map || 'object' !== typeof map) {
    return true
  }

  const names = [feature?.name, feature?.origname]
    .filter((n: any) => 'string' === typeof n && '' !== n)

  if (names.some((n: string) => false === map[n])) {
    return false
  }

  return 0 === tags(map).length || names.some((n: string) => true === map[n])
}


// What the feature needs and the target does not provide.
function unmetNeeds(feature: any, target: any): string[] {
  const needs = tags(feature?.needs)

  if (0 === needs.length) {
    return []
  }

  const provides = providedBy(target)

  return needs.filter((need: string) => !provides.includes(need))
}


// Does this feature apply to this target?
function featureApplies(feature: any, target: any): boolean {
  return carries(target, feature) && 0 === unmetNeeds(feature, target).length
}


// An add keeps an alias's own model file, so one that declares no `provides`
// takes its origin's.
function providedBy(target: any): string[] {
  const own = target?.provides
  const origin = target?.origname
  if ((null != own && 0 < Object.keys(own).length) || 'string' !== typeof origin ||
    '' === origin || origin === target.name || !resolvesBundled(target, target.name)) {
    return tags(own)
  }
  return shippedProvides(origin)
}


function targetFeatures(model: any, target: any): Record<string, any> {
  const feature = getModelPath(model, `main.${KIT}.feature`, { required: false }) || {}

  const t = 'string' === typeof target ?
    (getModelPath(model, `main.${KIT}.target`, { required: false }) || {})[target] :
    target

  // A name that names no target gates nothing: a caller that cannot say
  // which target it is generating for must not silently lose features.
  if (null == t) {
    return feature
  }

  const applies: Record<string, any> = {}
  for (const [name, f] of Object.entries(feature as Record<string, any>)) {
    if (featureApplies(f, t)) {
      applies[name] = f
    }
  }

  return applies
}


const shipped = new Map<string, Record<string, any>>()

// What this package's own copy of a target provides; a project's older copy
// of the same target may lack it.
function shippedProvidesMap(origin: string): Record<string, any> {
  if (!shipped.has(origin)) {
    const path = definitionPathAny(Fs, scaffoldFolder(), 'target', origin)
    let provides: Record<string, any> = {}
    if (Fs.existsSync(path)) {
      const errs: any[] = []
      const model = new Aontu().generate(migrateIncludes(Fs.readFileSync(path, 'utf8')), { path, errs })
      const own = model?.main?.[KIT]?.target?.[origin]?.provides
      if (0 === errs.length && null != own && 'object' === typeof own) {
        provides = own
      }
    }
    shipped.set(origin, provides)
  }
  return shipped.get(origin) as Record<string, any>
}


function shippedProvides(origin: string): string[] {
  return tags(shippedProvidesMap(origin))
}


function shippedOption(origin: string): any {
  return shippedProvidesMap(origin).option
}


// Whether this package ships a target of the name.
function shipsTarget(name: string): boolean {
  return Fs.existsSync(definitionPathAny(Fs, scaffoldFolder(), 'target', name))
}


const TAGS = [
  // A vendored sekreto port lives in this target's feature container.
  'sekreto',

  'schema',

  'binary',
  'sign',
  'option',
]


// The tags named by `needs`/`provides` that are not in the vocabulary.
function unknownTags(val: any): string[] {
  return tags(val).filter((t: string) => !TAGS.includes(t))
}


export {
  carries,
  featureApplies,
  providedBy,
  shippedOption,
  shippedProvides,
  shipsTarget,
  targetFeatures,
  unmetNeeds,
  tags as featureTags,
  unknownTags,
  TAGS,
}
