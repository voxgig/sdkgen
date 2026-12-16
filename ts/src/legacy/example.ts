/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { canonScalarKey } from '../helpers/canonType'
import type { LanguageExample } from '../helpers/language'
import { jsKey, luaKey, phpEntityAccessor } from './names'
import { phpString, rbString } from './strings'


type ExampleLang = 'ts' | 'js' | 'py' | 'php' | 'rb' | 'lua' | 'go'

type LiteralLang = ExampleLang | 'json'

// The call languages, in the order a reader is likeliest to want one.
const EXAMPLE_LANGS: ExampleLang[] = ['ts', 'js', 'py', 'go', 'php', 'rb', 'lua']


// The language of a section shared by every target: its own, else TypeScript.
function helperLang(target: string): ExampleLang {
  return EXAMPLE_LANGS.includes(target as ExampleLang) ? target as ExampleLang : 'ts'
}


const JS_EXAMPLE: LanguageExample = {
  nul: 'null',
  pair: (name, value) => `${jsKey(name)}: ${value}`,
}


const EXAMPLE: Record<string, LanguageExample> = {
  ts: JS_EXAMPLE,
  js: JS_EXAMPLE,
  py: {
    nul: 'None',
    truth: 'True',
    match: ['{', '}'],
  },
  php: {
    nul: 'null',
    object: '[]',
    pair: (name, value) => `${phpString(name)} => ${value}`,
    match: ['[', ']'],
    data: ['[', ']'],
    // The accessor is mangled where it would collide with an SDK class member.
    factory: (Name) => `$client->${phpEntityAccessor(Name)}()`,
    sep: '->',
  },
  rb: {
    nul: 'nil',
    pair: (name, value) => `${rbString(name)} => ${value}`,
    factory: (Name) => `client.${Name}`,
  },
  lua: {
    nul: 'nil',
    array: '{}',
    pair: (name, value) => `${luaKey(name)} = ${value}`,
    factory: (Name) => `client:${Name}()`,
    sep: ':',
  },
  go: {
    nul: 'nil',
    array: '[]any{}',
    object: 'map[string]any{}',
    match: ['map[string]any{', '}'],
    noMatch: 'nil',
    data: ['map[string]any{', '}'],
    method: (op) => op.charAt(0).toUpperCase() + op.slice(1),
    factory: (Name) => `client.${Name}(nil)`,
    noArg: 'nil',
    args: (arg) => arg + ', nil',
  },
}


// Java's Map.of has an overload per pair count up to ten, and Map.ofEntries takes any.
function javaMap(count: number, pkg = ''): { open: string, pair: (kv: string) => string } {
  const many = 10 < count
  return {
    open: pkg + (many ? 'Map.ofEntries(' : 'Map.of('),
    pair: (kv: string) => many ? pkg + 'Map.entry(' + kv + ')' : kv,
  }
}


function javaMapOf(pairs: string[], pkg = ''): string {
  const map = javaMap(pairs.length, pkg)
  return map.open + pairs.map(map.pair).join(', ') + ')'
}


// Map.of rejects a null value, so a Java or Scala map leaves out a null-only member.
function javaMapItems(items: any[]): any[] {
  return items.filter((it: any) => 'NULL' !== canonScalarKey(it.type))
}


export type {
  ExampleLang,
  LiteralLang,
}

export {
  EXAMPLE,
  EXAMPLE_LANGS,
  helperLang,
  javaMap,
  javaMapOf,
  javaMapItems,
}
