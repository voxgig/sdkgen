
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
  'abstract', 'case', 'catch', 'class', 'def', 'do', 'else', 'enum', 'export',
  'extends', 'false', 'final', 'finally', 'for', 'forSome', 'given', 'if',
  'implicit', 'import', 'lazy', 'match', 'new', 'null', 'object', 'override',
  'package', 'private', 'protected', 'return', 'sealed', 'super', 'then',
  'this', 'throw', 'trait', 'true', 'try', 'type', 'val', 'var', 'while',
  'with', 'yield',
])


function lowerCamel(name: string): string {
  const pascal = camelify(name)
  return pascal.charAt(0).toLowerCase() + pascal.slice(1)
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


// scalac refuses a field that would override one of these members of Any,
// AnyRef or Product, backquoted or not.
const INHERITED_MEMBERS = new Set<string>([
  'clone', 'finalize', 'hashCode', 'notify', 'notifyAll', 'toString', 'wait',
  'productArity', 'productElementNames', 'productIterator', 'productPrefix',
])


function scalaName(name: string): string {
  return INHERITED_MEMBERS.has(name) ? name + '_' : name
}


// A name ending in `_` lexes with the colon after it as one identifier.
function scalaParam(name: string): string {
  const field = scalaName(name)
  return RESERVED.has(field) || field.endsWith('_') ? '`' + field + '`' : field
}


const jsonString = (s: string) => JSON.stringify(s)


function mavenGroup(origin: string): string {
  return 'com.' + origin.replace(/-sdk$/, '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
}


const varName: LanguageCall['varName'] = (name) => suffixed(lowerCamel(name), RESERVED)


// The client's own members, which the accessor of an entity must not meet.
const SDK_MEMBERS = new Set<string>([
  'direct', 'options', 'prepare', 'secrets',
])


function scalaAccessor(name: string): string {
  const accessor = varName(name)
  return SDK_MEMBERS.has(accessor) ? accessor + '_' : accessor
}


const factory: LanguageCall['factory'] = (x) => `client.${scalaAccessor(x.ent.name)}(null)`


const mapOf = (pairs: [string, string][]): string =>
  javaMapOf(pairs.map(([k, v]) => `${jsonString(k)}, ${v}`), 'java.util.')


const grammar: Grammar = {
  str: jsonString, int: '1L', float: '1.0', bool: 'true', nul: 'null',
  arr: 'java.util.List.of()', obj: 'java.util.Map.of()',
  map: mapOf,
  none: () => 'null',
  dropNull: true,
}


// What the types file writes a member's type with; an entity's type spelled as
// one would take its place there.
const SCALA_MEMBER_TYPES = new Set<string>([
  'Array', 'Byte', 'Object', 'String',
])


function isScalaMemberType(Name: string): boolean {
  return SCALA_MEMBER_TYPES.has(Name)
}


function scalaTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'scala', isScalaMemberType)[ent?.Name] ??
    (isScalaMemberType(ent?.Name) ? ent.Name + 'Type' : ent?.Name)
}


const LANG: Language = {
  name: 'scala',

  type: {
    canon: {
      STRING: 'String',
      INTEGER: 'java.lang.Long',
      NUMBER: 'java.lang.Double',
      BOOLEAN: 'java.lang.Boolean',
      NULL: 'Object',
      ARRAY: 'java.util.List[Object]',
      OBJECT: 'java.util.Map[String, Object]',
      ANY: 'Object',
      BINARY: 'Array[Byte]',
    },
    any: 'Object',
  },

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
  },

  value: {
    // Boxed, as an Object takes neither a number nor a boolean as it stands.
    num: (n) => Number.isInteger(n) ? `java.lang.Long.valueOf(${n}L)` : `java.lang.Double.valueOf(${n})`,
    truth: (b) => 'java.lang.Boolean.' + String(b).toUpperCase(),
    list: (items) => `java.util.List.of(${items.join(', ')})`,
    map: mapOf,
  },

  call: { varName, factory, grammar },

  fence: 'scala',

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
  scalaTypeName,
  isScalaMemberType,
  scalaAccessor,
  JVM_CHUNK_BYTES,
  LANG,
  jvmStringChunks,
  javaMap,
  javaMapOf,
  javaMapItems,
  scalaName,
  scalaParam,
}
