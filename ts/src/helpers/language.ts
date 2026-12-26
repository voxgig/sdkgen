/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { ExampleInput, Grammar } from './exampleCall'
import type { PrimaryCall } from './opExample'

// What the generator asks a target about the language it writes. A target
// supplies it as `LANG` in `src/cmp/<target>/Language_<target>.ts`; every part
// but the name is optional, and docs/reference/project-layout.md says what
// each part holds and how a missing one reads.
type Language = {
  name: string
  type?: LanguageTypes
  string?: LanguageStrings
  value?: LanguageValues
  reserved?: ReadonlySet<string>
  globals?: readonly string[]
  words?: 'camel' | 'snake' | 'kebab'
  example?: LanguageExample
  call?: LanguageCall
  fence?: string
  rank?: number
  placeholders?: Record<string, string>
  package?: LanguagePackage
  sdk?: LanguageSdk
  commands?: LanguageCommands
}


// `canon` is keyed as `canonKey` gives. Its BINARY is the content of a file, which
// reads as its STRING where it names none.
type LanguageTypes = {
  canon?: Record<string, string>
  any?: string
  union?: string
  fold?: boolean
}


type LanguageStrings = {
  dollar?: string
  literal?: (text: string) => string
}


// A JSON value on one line, as an option's value is written: `valueLiteral`
// reads it, and takes `string.literal` where `str` is left out.
type LanguageValues = {
  str?: (text: string) => string
  num?: (n: number) => string
  truth?: (b: boolean) => string
  nul?: string
  list?: (items: string[]) => string
  map?: (pairs: [string, string][]) => string
}


type LanguageExample = {
  nul?: string
  truth?: string
  array?: string
  object?: string
  pair?: (name: string, value: string) => string
  match?: [string, string]
  noMatch?: string
  data?: [string, string]
  method?: (op: string) => string
  factory?: (Name: string) => string
  sep?: string
  noArg?: string
  args?: (arg: string) => string
  bind?: (call: PrimaryCall) => string
}


type LanguageCall = {
  varName: (name: string) => string
  factory: (x: ExampleInput) => string
  grammar: Grammar
}


type PackageInput = {
  model: any
  target: string
  slug: string
  origin: string
  base: string
  tagsUrl: string
}


type LanguagePackage = {
  name?: (x: PackageInput) => string
  declared?: (name: string, x: PackageInput) => string
  install?: (name: string, x: PackageInput) => string
  vendor?: (name: string, x: PackageInput) => string
  registries?: Record<string, string>
  tagged?: boolean
  home?: string
  named?: boolean
  requiresTag?: string
  main?: boolean
}


type LanguageSdk = {
  testClient?: (Name: string) => string
  direct?: boolean
  entity?: boolean
  ordered?: boolean
  recipes?: boolean
}


type LanguageCommands = {
  install?: string
  build?: string
  test?: string
  viaMake?: boolean
  buildFirst?: boolean
  note?: string
}


// JSON is the generator's own notation for data, which every target embeds.
const JSON_LANG: Language = {
  name: 'json',
  string: { dollar: '\\u0024', literal: JSON.stringify },
  example: { noMatch: '{}' },
}


export type {
  Language,
  LanguageCall,
  LanguageCommands,
  LanguageExample,
  LanguagePackage,
  LanguageSdk,
  LanguageStrings,
  LanguageTypes,
  LanguageValues,
  PackageInput,
}

export {
  JSON_LANG,
}
