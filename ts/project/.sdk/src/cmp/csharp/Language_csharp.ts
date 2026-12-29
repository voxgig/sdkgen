
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { camelify, entityName, names } from '@voxgig/sdkgen'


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


// The project's Name as the Root names its classes and modules.
function projectName(slug: string): string {
  const named: any = {}
  names(named, String(slug))
  return named.Name
}


const varName: LanguageCall['varName'] = (name) => suffixed(lowerCamel(name), RESERVED)


// The client's own members, which the accessor of an entity must not meet.
const SDK_MEMBERS = new Set<string>([
  'CleanErr', 'Direct', 'Equals', 'Features', 'GetHashCode', 'GetRootCtx',
  'GetType', 'GetUtility', 'Graphql', 'Mode', 'OpAllowed', 'OpDenied',
  'Options', 'Prepare', 'RawRequest', 'ReadArgs', 'Signer', 'TestSDK',
  'ToString',
])


function csharpAccessor(Name: any): string {
  return SDK_MEMBERS.has(Name) ? Name + '_' : Name
}


const factory: LanguageCall['factory'] = (x) => `client.${csharpAccessor(entityName(x.ent))}()`


const dictionary = (pairs: [string, string][]): string => 0 === pairs.length ?
  'new Dictionary<string, object?>()' :
  `new Dictionary<string, object?> {${pairs.map(([k, v]) => ` [${literal(k)}] = ${v}`).join(',')} }`


const grammar: Grammar = {
  str: literal, int: '1L', float: '1.0', bool: 'true', nul: 'null',
  arr: 'new List<object?>()', obj: dictionary([]), map: dictionary,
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
      BINARY: 'byte[]',
    },
    any: 'object?',
  },

  string: {
    dollar: '\\u0024',
    literal,
  },

  value: {
    num: (n) => Number.isInteger(n) ? n + 'L' : String(n),
    list: (items) => 0 === items.length ? grammar.arr : `new List<object?> { ${items.join(', ')} }`,
    map: dictionary,
  },

  call: { varName, factory, grammar },

  fence: 'csharp',

  package: {
    name: (x) => projectName(x.slug) + '.Sdk',
    install: (name) => `dotnet add package ${name}`,
    registries: { nuget: 'NuGet' },
  },

  sdk: {
    testClient: (Name) => Name + 'SDK.TestSDK(null, null)',
  },
}


export {
  csharpAccessor,
  LANG,
}
