
import type { Language } from '@voxgig/sdkgen'

import { names, typeNames } from '@voxgig/sdkgen'


const PHP_RESERVED_TYPES = new Set<string>([
  'abstract', 'and', 'array', 'as', 'break', 'callable', 'case', 'catch',
  'class', 'clone', 'const', 'continue', 'declare', 'default', 'do', 'echo',
  'else', 'elseif', 'empty', 'enddeclare', 'endfor', 'endforeach', 'endif',
  'endswitch', 'endwhile', 'enum', 'eval', 'exit', 'extends', 'final',
  'finally', 'fn', 'for', 'foreach', 'function', 'global', 'goto', 'if',
  'implements', 'include', 'include_once', 'instanceof', 'insteadof',
  'interface', 'isset', 'list', 'match', 'namespace', 'new', 'or', 'print',
  'private', 'protected', 'public', 'readonly', 'require', 'require_once',
  'return', 'static', 'switch', 'throw', 'trait', 'try', 'unset', 'use',
  'var', 'while', 'xor', 'yield',
  '__class__', '__dir__', '__file__', '__function__', '__line__',
  '__method__', '__namespace__', '__trait__',
  // reserved as type names / cannot be declared as a class
  'bool', 'false', 'float', 'int', 'iterable', 'mixed', 'never', 'null',
  'numeric', 'object', 'parent', 'resource', 'self', 'string', 'true', 'void',
])


function isPhpReservedType(Name: string): boolean {
  return PHP_RESERVED_TYPES.has(String(Name).toLowerCase())
}


const PHP_SDK_CLASSES = new Set<string>([
  'cleantest', 'constructiontest', 'existstest', 'featurecorpustest', 'featuretest',
  'filecontenttest',
  'netsimtest',
  'omnismoketest', 'pipelinetest', 'primaryutilitytest',
  'readmeexamplestest', 'structutilitytest',
  'ftclient', 'ftclock', 'ftctrl', 'ftentity', 'ftharness', 'ftrecorder',
  'plclient', 'plentity', 'plentityitem', 'pllevel', 'plword',
])


function isPhpSdkClass(Name: string): boolean {
  return PHP_SDK_CLASSES.has(String(Name).toLowerCase())
}


function phpSafeTypeName(Name: string): string {
  return isPhpReservedType(Name) || isPhpSdkClass(Name) ? Name + 'Type' : Name
}


// PHP compares class names ignoring case.
function phpTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'php', (N) => isPhpReservedType(N) || isPhpSdkClass(N), true)[ent?.Name] ??
    phpSafeTypeName(ent?.Name)
}


const PHP_SDK_METHODS = new Set([
  'binary', 'construct', '__construct', 'direct', 'get_root_ctx',
  'get_utility', 'graphql', 'jsonserialize', 'op_allowed', 'op_denied',
  'prepare', 'raw_request', 'test',
])


function phpEntityAccessor(Name: string): string {
  return PHP_SDK_METHODS.has(String(Name).toLowerCase()) ? Name + '_' : Name
}


function literal(s: string): string {
  return `"${String(s).replace(/[\\"$]/g, '\\$&').replace(/\n/g, '\\n').replace(/\r/g, '\\r')}"`
}


const LANG: Language = {
  name: 'php',

  type: {
    canon: {
      STRING: 'string',
      INTEGER: 'int',
      NUMBER: 'float',
      BOOLEAN: 'bool',
      NULL: 'null',
      ARRAY: 'array',
      OBJECT: 'array',
      ANY: 'mixed',
    },
    any: 'mixed',
    fold: true,
  },

  string: {
    dollar: '\\u{24}',
    literal,
  },

  value: {
    map: (pairs) => `[${pairs.map(([k, v]) => `${literal(k)} => ${v}`).join(', ')}]`,
  },

  words: 'snake',

  example: {
    nul: 'null',
    object: '[]',
    pair: (name, value) => `${literal(name)} => ${value}`,
    match: ['[', ']'],
    data: ['[', ']'],
    // The accessor is mangled where it would collide with an SDK class member.
    factory: (Name) => `$client->${phpEntityAccessor(Name)}()`,
    sep: '->',
    bind: (call) => (call.isVoid ? '' : '$' + call.resultVar + ' = ') + call.expr + ';',
  },

  fence: 'php',
  rank: 30,

  package: {
    name: (x) => `${x.origin}/${x.base}`,
    install: (name) => `composer require ${name}`,
    registries: { packagist: 'Packagist' },
  },

  sdk: {
    testClient: (Name) => Name + 'SDK::test()',
  },

  commands: {
    install: 'composer install',
    viaMake: true,
  },
}


export {
  LANG,
  isPhpReservedType,
  isPhpSdkClass,
  phpSafeTypeName,
  phpTypeName,
  phpEntityAccessor,
}
