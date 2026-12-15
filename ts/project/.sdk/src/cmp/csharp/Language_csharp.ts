
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { camelify, entityName } from '@voxgig/sdkgen'


// U+0085, U+2028 and U+2029 end a C# string literal.
function literal(s: string): string {
  return JSON.stringify(s).replace(/[\u0085\u2028\u2029]/g,
    (c) => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'))
}


const RESERVED = new Set([
  'abstract', 'as', 'base', 'bool', 'break', 'byte', 'case', 'catch',
  'char', 'checked', 'class', 'const', 'continue', 'decimal', 'default',
  'delegate', 'do', 'double', 'else', 'enum', 'event', 'explicit',
  'extern', 'false', 'finally', 'fixed', 'float', 'for', 'foreach',
  'goto', 'if', 'implicit', 'in', 'int', 'interface', 'internal', 'is',
  'lock', 'long', 'namespace', 'new', 'null', 'object', 'operator',
  'out', 'override', 'params', 'private', 'protected', 'public',
  'readonly', 'ref', 'return', 'sbyte', 'sealed', 'short', 'sizeof',
  'stackalloc', 'static', 'string', 'struct', 'switch', 'this', 'throw',
  'true', 'try', 'typeof', 'uint', 'ulong', 'unchecked', 'unsafe',
  'ushort', 'using', 'virtual', 'void', 'volatile', 'while',
])


function lowerCamel(name: string): string {
  const pascal = camelify(name)
  return pascal.charAt(0).toLowerCase() + pascal.slice(1)
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


const varName: LanguageCall['varName'] = (name) => suffixed(lowerCamel(name), RESERVED)


const factory: LanguageCall['factory'] = (x) => `client.${entityName(x.ent)}()`


const grammar: Grammar = {
  str: literal, int: '1L', float: '1.0', bool: 'true', nul: 'null',
  arr: 'new List<object?>()', obj: 'new Dictionary<string, object?>()',
  map: (pairs) => `new Dictionary<string, object?> {${pairs.map(([k, v]) => ` [${literal(k)}] = ${v}`).join(',')} }`,
  none: () => 'null',
}


const LANG: Language = {
  name: 'csharp',

  type: {
    canon: {
      STRING: 'string',
      INTEGER: 'long',
      NUMBER: 'double',
      BOOLEAN: 'bool',
      NULL: 'object?',
      ARRAY: 'List<object?>',
      OBJECT: 'Dictionary<string, object?>',
      ANY: 'object?',
    },
    any: 'object?',
  },

  string: {
    dollar: '\\u0024',
    literal,
  },

  call: { varName, factory, grammar },
}


export {
  LANG,
}
