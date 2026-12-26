
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { camelify } from '@voxgig/sdkgen'


// `$` opens a template in a Kotlin string, which has no `\f` escape.
function literal(s: string): string {
  return JSON.stringify(s).replace(/\\\\|\\f|\$/g,
    (m) => '\\f' === m ? '\\u000c' : '$' === m ? '\\$' : m)
}


const RESERVED = new Set([
  'as', 'break', 'class', 'continue', 'do', 'else', 'false', 'for', 'fun',
  'if', 'in', 'interface', 'is', 'null', 'object', 'package', 'return',
  'super', 'this', 'throw', 'true', 'try', 'typealias', 'typeof', 'val',
  'var', 'when', 'while',
])


function lowerCamel(name: string): string {
  const pascal = camelify(name)
  return pascal.charAt(0).toLowerCase() + pascal.slice(1)
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


function mavenGroup(origin: string): string {
  return 'com.' + origin.replace(/-sdk$/, '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
}


const varName: LanguageCall['varName'] = (name) => suffixed(lowerCamel(name), RESERVED)


const factory: LanguageCall['factory'] = (x) => `client.${varName(x.ent.name)}(null)`


const mutableMap = (pairs: [string, string][]): string => `mutableMapOf<String, Any?>(${pairs.map(([k, v]) =>
  `${JSON.stringify(k).replace(/\$/g, '\\$')} to ${v}`).join(', ')})`


const grammar: Grammar = {
  str: (s) => JSON.stringify(s).replace(/\$/g, '\\$'), int: '1L', float: '1.0', bool: 'true',
  nul: 'null', arr: 'listOf<Any?>()', obj: 'mapOf<String, Any?>()',
  map: mutableMap,
  none: () => 'null',
}


const LANG: Language = {
  name: 'kotlin',

  type: {
    canon: {
      STRING: 'String?',
      INTEGER: 'Long?',
      NUMBER: 'Double?',
      BOOLEAN: 'Boolean?',
      NULL: 'Any?',
      ARRAY: 'List<Any?>?',
      OBJECT: 'Map<String, Any?>?',
      ANY: 'Any?',
      BINARY: 'ByteArray?',
    },
    any: 'Any?',
  },

  string: {
    dollar: '\\u0024',
    literal,
  },

  value: {
    num: (n) => Number.isInteger(n) ? n + 'L' : String(n),
    list: (items) => `listOf<Any?>(${items.join(', ')})`,
    map: mutableMap,
  },

  call: { varName, factory, grammar },

  fence: 'kotlin',

  package: {
    name: (x) => mavenGroup(x.origin) + ':' + x.base,
    declared: (declared, x) =>
      declared.includes(':') ? declared : mavenGroup(x.origin) + ':' + declared,
    registries: { 'maven-central': 'Maven Central' },
  },

  sdk: {
    testClient: (Name) => Name + 'SDK.testSDK(null, null)',
  },
}


// A class-file string constant holds under 64 KB of modified UTF-8. Pieces
// this size keep a method of one append per piece small at any model size.
const JVM_CHUNK_BYTES = 20000

// Counted as modified UTF-8, which writes NUL in a two-byte form and each half
// of a surrogate pair in three; a pair is never cut.
function jvmStringChunks(text: string, maxBytes: number = JVM_CHUNK_BYTES): string[] {
  const chunks: string[] = []
  let start = 0
  let bytes = 0
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i)
    bytes += 0 < code && code < 0x80 ? 1 : code < 0x800 ? 2 : 3
    if (maxBytes <= bytes && !(0xd800 <= code && code <= 0xdbff)) {
      chunks.push(text.slice(start, i + 1))
      start = i + 1
      bytes = 0
    }
  }
  if (start < text.length) {
    chunks.push(text.slice(start))
  }
  return 0 === chunks.length ? [''] : chunks
}


export {
  JVM_CHUNK_BYTES,
  LANG,
  jvmStringChunks,
}
