
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { camelify, canonScalarKey } from '@voxgig/sdkgen'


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


const jsonString = (s: string) => JSON.stringify(s)


function mavenGroup(origin: string): string {
  return 'com.' + origin.replace(/-sdk$/, '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
}


const varName: LanguageCall['varName'] = (name) => suffixed(lowerCamel(name), RESERVED)


const factory: LanguageCall['factory'] = (x) => `client.${varName(x.ent.name)}(null)`


const grammar: Grammar = {
  str: jsonString, int: '1L', float: '1.0', bool: 'true', nul: 'null',
  arr: 'java.util.List.of()', obj: 'java.util.Map.of()',
  map: (pairs) => javaMapOf(pairs.map(([k, v]) => `${jsonString(k)}, ${v}`), 'java.util.'),
  none: () => 'null',
  dropNull: true,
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
    },
    any: 'Object',
  },

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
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


export {
  LANG,
  javaMap,
  javaMapOf,
  javaMapItems,
}
