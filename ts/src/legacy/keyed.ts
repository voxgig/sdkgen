/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

// The helpers that took a target's name, each resolving the name through
// `legacyLanguage` and then running the code a language module's caller runs.

import type { Language } from '../helpers/language'

import { canonToType as canonToTypeOf } from '../helpers/canonType'
import {
  entityListVar as entityListVarOf,
  exampleVarName as exampleVarNameOf,
  fileExampleVarName as fileExampleVarNameOf,
  isReservedName as isReservedNameOf,
  safeVarName as safeVarNameOf,
} from '../helpers/naming'
import { exampleParts as examplePartsOf } from '../helpers/exampleCall'
import type { ExampleInput, ExampleParts } from '../helpers/exampleCall'
import {
  dataArg as dataArgOf,
  introCall as introCallOf,
  listMatchArg as listMatchArgOf,
  litFor as litForOf,
  litPair as litPairOf,
  litString as litStringOf,
  matchArg as matchArgOf,
  primaryOpCall as primaryOpCallOf,
  seededList as seededListOf,
} from '../helpers/opExample'
import type { PrimaryCall } from '../helpers/opExample'
import type { IntroExample } from '../helpers/wording'
import { warnEntityTypeCollisions as warnEntityTypeCollisionsOf } from '../helpers/opShape'
import {
  sourceString as sourceStringOf,
  stringLiteral as stringLiteralOf,
  templateSafe as templateSafeOf,
} from '../helpers/sourcestring'

import { languageOf } from './language'
import { ecoPackageName } from './package'
import { packageName as packageNameOf } from '../helpers/packageMeta'


type LanguageRef = Language | string


function canonToType(sentinel: unknown, language: LanguageRef): string {
  return canonToTypeOf(sentinel, languageOf(language))
}


function warnEntityTypeCollisions(entityColl: any, log: any, language: LanguageRef): string[] {
  return warnEntityTypeCollisionsOf(entityColl, log, languageOf(language))
}


function sourceString(language: LanguageRef, text: string): string {
  return sourceStringOf(languageOf(language), text)
}


function stringLiteral(language: LanguageRef, text: string): string {
  return stringLiteralOf(languageOf(language), text)
}


function templateSafe(language: LanguageRef, text: string): string {
  return templateSafeOf(languageOf(language), text)
}


function isReservedName(name: string, language: LanguageRef): boolean {
  return isReservedNameOf(name, languageOf(language))
}


function safeVarName(name: string, language: LanguageRef): string {
  return safeVarNameOf(name, languageOf(language))
}


function exampleVarName(name: string, language: LanguageRef): string {
  return exampleVarNameOf(name, languageOf(language))
}


function fileExampleVarName(name: string, language: LanguageRef, locals: string[]): string {
  return fileExampleVarNameOf(name, languageOf(language), locals)
}


function entityListVar(name: string, language: LanguageRef): string {
  return entityListVarOf(name, languageOf(language))
}


function litFor(language: LanguageRef, type: any, text?: string): string {
  return litForOf(languageOf(language), type, text)
}


function litString(language: LanguageRef, s: string): string {
  return litStringOf(languageOf(language), s)
}


function litPair(language: LanguageRef, name: string, value: string): string {
  return litPairOf(languageOf(language), name, value)
}


function matchArg(
  language: LanguageRef, ent: any, op: string, idF: string | null, idLit: string
): string {
  return matchArgOf(languageOf(language), ent, op, idF, idLit)
}


function listMatchArg(language: LanguageRef, ent: any): string {
  return listMatchArgOf(languageOf(language), ent)
}


function seededList(language: LanguageRef, ent: any, idF: string | null, key: string):
  { call: string[], record: string[] } {
  return seededListOf(languageOf(language), ent, idF, key)
}


function dataArg(language: LanguageRef, ent: any, op: string, idF: string | null): string {
  return dataArgOf(languageOf(language), ent, op, idF)
}


function primaryOpCall(
  language: LanguageRef,
  eName: string,
  eLower: string,
  op: string,
  idF: string | null,
  ent: any,
): PrimaryCall {
  return primaryOpCallOf(languageOf(language), eName, eLower, op, idF, ent)
}


function exampleParts(language: LanguageRef, x: ExampleInput): ExampleParts {
  return examplePartsOf(languageOf(language), x)
}


function introCall(language: LanguageRef, x: IntroExample): PrimaryCall | null {
  return introCallOf(languageOf(language), x)
}


// A target's package name, or an ecosystem's: `npm` asked for the ts target's.
function packageName(model: any, name: string): string {
  return ecoPackageName(model, name) ?? packageNameOf(model, name)
}


export type {
  LanguageRef,
}

export {
  canonToType,
  dataArg,
  packageName,
  entityListVar,
  exampleParts,
  exampleVarName,
  fileExampleVarName,
  introCall,
  isReservedName,
  listMatchArg,
  litFor,
  litPair,
  litString,
  matchArg,
  primaryOpCall,
  safeVarName,
  seededList,
  sourceString,
  stringLiteral,
  templateSafe,
  warnEntityTypeCollisions,
}
