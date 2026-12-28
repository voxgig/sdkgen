
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { camelify, canonScalarKey, typeNames } from '@voxgig/sdkgen'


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


const RESERVED = new Set([
  'abstract', 'assert', 'boolean', 'break', 'byte', 'case', 'catch', 'char',
  'class', 'const', 'continue', 'default', 'do', 'double', 'else', 'enum',
  'extends', 'final', 'finally', 'float', 'for', 'goto', 'if', 'implements',
  'import', 'instanceof', 'int', 'interface', 'long', 'native', 'new',
  'package', 'private', 'protected', 'public', 'return', 'short', 'static',
  'strictfp', 'super', 'switch', 'synchronized', 'this', 'throw', 'throws',
  'transient', 'try', 'void', 'volatile', 'while',
  'true', 'false', 'null', 'var', 'record', 'yield',
])


function lowerCamel(name: string): string {
  const pascal = camelify(name)
  return pascal.charAt(0).toLowerCase() + pascal.slice(1)
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


// javac refuses a record component named after a method of Object that takes
// no parameter, as its accessor would.
const OBJECT_METHODS = new Set<string>([
  'clone', 'finalize', 'getClass', 'hashCode', 'notify', 'notifyAll', 'toString', 'wait',
])


// Java has no escaped form for a reserved word.
function javaComponent(name: string): string {
  return RESERVED.has(name) || OBJECT_METHODS.has(name) ? name + '_' : name
}


const jsonString = (s: string) => JSON.stringify(s)


function mavenGroup(origin: string): string {
  return 'com.' + origin.replace(/-sdk$/, '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
}


const varName: LanguageCall['varName'] = (name) => suffixed(lowerCamel(name), RESERVED)


// The client's own members, which the accessor of an entity must not meet.
const SDK_MEMBERS = new Set<string>([
  'direct', 'prepare',
])


function javaAccessor(name: string): string {
  const accessor = varName(name)
  return SDK_MEMBERS.has(accessor) ? accessor + '_' : accessor
}


const factory: LanguageCall['factory'] = (x) => `client.${javaAccessor(x.ent.name)}(null)`


const mapOf = (pairs: [string, string][]): string =>
  javaMapOf(pairs.map(([k, v]) => `${jsonString(k)}, ${v}`))


const grammar: Grammar = {
  str: jsonString, int: '1L', float: '1.0', bool: 'true', nul: 'null', arr: 'List.of()', obj: 'Map.of()',
  map: mapOf,
  none: () => 'null',
  dropNull: true,
}


// What the types file writes a member's type with; an entity's type spelled as
// one would take its place there.
const JAVA_MEMBER_TYPES = new Set<string>([
  'Boolean', 'Double', 'List', 'Long', 'Map', 'Object', 'String',
])


function isJavaMemberType(Name: string): boolean {
  return JAVA_MEMBER_TYPES.has(Name)
}


function javaTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'java', isJavaMemberType)[ent?.Name] ??
    (isJavaMemberType(ent?.Name) ? ent.Name + 'Type' : ent?.Name)
}


const LANG: Language = {
  name: 'java',

  type: {
    canon: {
      STRING: 'String',
      INTEGER: 'Long',
      NUMBER: 'Double',
      BOOLEAN: 'Boolean',
      NULL: 'Object',
      ARRAY: 'List<Object>',
      OBJECT: 'Map<String, Object>',
      ANY: 'Object',
      BINARY: 'byte[]',
    },
    any: 'Object',
  },

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
  },

  value: {
    num: (n) => Number.isInteger(n) ? n + 'L' : String(n),
    // In full, since a page that shows a client need not import it.
    list: (items) => `java.util.List.of(${items.join(', ')})`,
    map: mapOf,
  },

  call: { varName, factory, grammar },

  fence: 'java',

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
  javaTypeName,
  isJavaMemberType,
  javaAccessor,
  JVM_CHUNK_BYTES,
  LANG,
  javaComponent,
  jvmStringChunks,
  javaMap,
  javaMapOf,
  javaMapItems,
}
