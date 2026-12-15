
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


const grammar: Grammar = {
  str: (s) => JSON.stringify(s).replace(/\$/g, '\\$'), int: '1L', float: '1.0', bool: 'true',
  nul: 'null', arr: 'listOf<Any?>()', obj: 'mapOf<String, Any?>()',
  map: (pairs) => `mutableMapOf<String, Any?>(${pairs.map(([k, v]) =>
    `${JSON.stringify(k).replace(/\$/g, '\\$')} to ${v}`).join(', ')})`,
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
    },
    any: 'Any?',
  },

  string: {
    dollar: '\\u0024',
    literal,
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


export {
  LANG,
}
