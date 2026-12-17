/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { KIT } from '../types'
import { loadOptional } from '../utility'
import { legacyConsumer, legacyTerm } from '../legacy/consumer'
import { legacyLanguage } from '../legacy/language'
import { legacyProjectPackages } from '../legacy/package'
import { legacyTitle } from '../legacy/title'
import { legacyWording } from '../legacy/wording'

import type { Language } from './language'
import type { Wording } from './wording'


type Supplied = {
  language: Language
  wording: Wording
}

// A lookup on the model itself, which a copy of the model, a fresh load of
// this module and a reader that wraps the model's objects all pass on.
const BOUND = Symbol.for('@voxgig/sdkgen/targets')


// A target that supplies no module reads as its origin did before targets
// owned theirs. `base` says where the targets' compiled components are.
function supplied(base: any, model: any, name: string): Supplied {
  const own = (file: string, key: string): any => null == base ? undefined :
    loadOptional(base, `./cmp/${name}/${file}_${name}`)?.[key]

  const orig = model?.main?.[KIT]?.target?.[name]?.origname
  const origin = (null != orig && '' !== orig) ? String(orig) : String(name)

  return {
    language: own('Language', 'LANG') ?? legacyLanguage(origin),
    wording: own('Wording', 'WORDING') ?? legacyWording(origin),
  }
}


// Once for a generation: a helper that is given only the model then reads
// what each of its targets supplies.
function bindTargets(model: any, folder: string): void {
  const targets = new Map<string, Supplied>()
  for (const name of Object.keys(model?.main?.[KIT]?.target ?? {})) {
    targets.set(name, supplied({ folder }, model, name))
  }
  model[BOUND] = (name: string): Supplied | undefined => targets.get(name)
}


function suppliedBy(model: any, name: string, base?: any): Supplied {
  const lookup = null != model && 'object' === typeof model ? model[BOUND] : undefined
  return ('function' === typeof lookup ? lookup(name) : undefined) ?? supplied(base, model, name)
}


function languageFor(model: any, name: string): Language {
  return suppliedBy(model, name).language
}


function wordingFor(model: any, name: string): Wording {
  return suppliedBy(model, name).wording
}


function targetLanguage(ctx$: any, target: any): Language {
  return suppliedBy(ctx$?.model, target?.name, ctx$).language
}


function targetWording(ctx$: any, target: any): Wording {
  return suppliedBy(ctx$?.model, target?.name, ctx$).wording
}


export {
  bindTargets,
  languageFor,
  wordingFor,
  targetLanguage,
  targetWording,
  legacyConsumer,
  legacyProjectPackages,
  legacyTerm,
  legacyTitle,
}
