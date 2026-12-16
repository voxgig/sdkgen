/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { Language } from '../helpers/language'

import { JSON_LANG } from '../helpers/language'

import { FACTORY, GRAMMAR, VAR_NAME } from './call'
import { CANON_TYPE, CANON_ANY, CANON_UNION_JOIN } from './canon'
import { EXAMPLE } from './example'
import { EXAMPLE_GLOBALS, KEBAB_VARS, RESERVED, SNAKE_VARS } from './names'
import { legacyPackage } from './package'
import { legacyCommands, legacyFence, legacyPlaceholders, legacyRank, legacySdk } from './sdk'
import { DOLLAR, STRING_LITERAL } from './strings'


const built = new Map<string, Language>()
const used = new Set<string>()


// The language a target name stood for while the generator held every
// target's tables: for a target that supplies no language module, and for a
// caller that still passes a name.
function legacyLanguage(name: string): Language {
  used.add(name)

  let language = built.get(name)
  if (null == language) {
    language = build(name)
    built.set(name, language)
  }
  return language
}


function build(name: string): Language {
  const own = (table: Record<string, any>): any =>
    Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined

  const canon: Record<string, string> = {}
  for (const key of Object.keys(CANON_TYPE)) {
    const type = own(CANON_TYPE[key])
    if (null != type) {
      canon[key] = type
    }
  }

  return {
    name,
    type: {
      canon,
      any: own(CANON_ANY),
      union: own(CANON_UNION_JOIN),
      fold: 'php' === name,
    },
    string: {
      dollar: own(DOLLAR),
      literal: own(STRING_LITERAL),
    },
    reserved: own(RESERVED),
    globals: own(EXAMPLE_GLOBALS),
    words: KEBAB_VARS.has(name) ? 'kebab' : SNAKE_VARS.has(name) ? 'snake' : 'camel',
    example: own(EXAMPLE),
    call: null == own(GRAMMAR) ? undefined :
      { varName: own(VAR_NAME), factory: own(FACTORY), grammar: own(GRAMMAR) },
    fence: legacyFence(name),
    rank: legacyRank(name),
    placeholders: legacyPlaceholders(name),
    package: legacyPackage(name),
    sdk: legacySdk(name),
    commands: legacyCommands(name),
  }
}


function languageOf(language: Language | string): Language {
  if ('string' !== typeof language) {
    return language
  }
  return 'json' === language ? JSON_LANG : legacyLanguage(language)
}


// The names resolved since the last call: a bundled target that reaches one
// has not taken its language as its own.
function legacyUses(): string[] {
  const names = [...used].sort()
  used.clear()
  return names
}


export {
  legacyLanguage,
  legacyUses,
  languageOf,
}
