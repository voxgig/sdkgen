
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


const jsonString = (s: string) => JSON.stringify(s)


function mavenGroup(origin: string): string {
  return 'com.' + origin.replace(/-sdk$/, '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
}


const varName: LanguageCall['varName'] = (name) => suffixed(lowerCamel(name), RESERVED)


const factory: LanguageCall['factory'] = (x) => `client.${varName(x.ent.name)}(null)`


const grammar: Grammar = {
  str: jsonString, int: '1L', float: '1.0', bool: 'true', nul: 'null', arr: 'List.of()', obj: 'Map.of()',
  map: (pairs) => javaMapOf(pairs.map(([k, v]) => `${jsonString(k)}, ${v}`)),
  none: () => 'null',
  dropNull: true,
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
    },
    any: 'Object',
  },

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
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


export {
  LANG,
  javaMap,
  javaMapOf,
  javaMapItems,
}
