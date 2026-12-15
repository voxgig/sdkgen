/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { ExampleInput, Grammar } from './exampleCall'

// What the generator asks a target about the language it writes. A target
// supplies it as `LANG` in `src/cmp/<target>/Language_<target>.ts`; every part
// but the name is optional.
type Language = {
  name: string
  type?: LanguageTypes
  string?: LanguageStrings
  // Words a variable cannot be named.
  reserved?: ReadonlySet<string>
  // Names an example's own code uses, which an entity's variable must miss.
  globals?: readonly string[]
  // How a variable joins its words; camel where the language does not say.
  words?: 'camel' | 'snake' | 'kebab'
  example?: LanguageExample
  call?: LanguageCall
}


// `canon` is keyed as `canonKey` gives: STRING, INTEGER, NUMBER, BOOLEAN,
// NULL, ARRAY, OBJECT, ANY. Without `union` a union type reads as `any`.
type LanguageTypes = {
  canon?: Record<string, string>
  any?: string
  union?: string
  fold?: boolean
}


// `dollar` is how `$` is written inside an escape-processing string literal,
// and `literal` writes the whole literal, quotes included.
type LanguageStrings = {
  dollar?: string
  literal?: (text: string) => string
}


// How an example spells a value, a map of them and the call that takes it.
// Each part left out reads as JSON does, and the call as `client.Name().op(arg)`.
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
}


// How a language whose values are built, not written, names an entity
// variable, makes the entity and writes the argument of its primary op.
type LanguageCall = {
  varName: (name: string) => string
  factory: (x: ExampleInput) => string
  grammar: Grammar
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
  LanguageExample,
  LanguageStrings,
  LanguageTypes,
}

export {
  JSON_LANG,
}
