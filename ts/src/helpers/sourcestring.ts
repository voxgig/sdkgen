/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { Language } from './language'


// The text for the inside of a string literal of the language, which the copy
// writes double-quoted, every `$` escaped so that vendor text a copy prints
// never shows jostraca's template pass a `$$`.
function sourceString(language: Language, text: string): string {
  const dollar = language.string?.dollar
  if (null == dollar) {
    throw new Error(`sdkgen: no string escape for the language '${language.name}'`)
  }
  return String(text).replace(/\$/g, dollar)
}


// Formatted source with only its `$$` runs escaped, which is all the template
// pass reads; each such run lies inside a string literal of the language.
function templateSafe(language: Language, text: string): string {
  return String(text).replace(/\${2,}/g, (run: string) => sourceString(language, run))
}


// The whole literal, quotes included, with every quote, escape and interpolation form inert.
function stringLiteral(language: Language, text: string): string {
  const literal = language.string?.literal
  if (null == literal) {
    throw new Error(`sdkgen: no string literal for the language '${language.name}'`)
  }
  return literal(String(text))
}


export {
  sourceString,
  stringLiteral,
  templateSafe,
}
