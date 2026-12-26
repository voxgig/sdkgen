
import type { Language } from '@voxgig/sdkgen'

import { typeNames } from '@voxgig/sdkgen'


const RESERVED = new Set<string>([
  'alias', 'and', 'begin', 'break', 'case', 'class', 'def', 'defined?',
  'do', 'else', 'elsif', 'end', 'ensure', 'false', 'for', 'if', 'in',
  'module', 'next', 'nil', 'not', 'or', 'redo', 'rescue', 'retry', 'return',
  'self', 'super', 'then', 'true', 'undef', 'unless', 'until', 'when',
  'while', 'yield', '__FILE__', '__LINE__', '__ENCODING__', 'BEGIN', 'END',
])


const RB_CORE_CONSTANTS = new Set<string>([
  'Array', 'Binding', 'Class', 'Comparable', 'Complex', 'Data', 'Dir',
  'Encoding', 'Enumerator', 'Exception', 'Fiber', 'File', 'Float', 'Hash',
  'IO', 'Integer', 'Method', 'Module', 'Mutex', 'Numeric', 'Object', 'Proc',
  'Queue', 'Random', 'Range', 'Rational', 'Regexp', 'Set', 'Signal', 'String',
  'Struct', 'Symbol', 'Thread', 'Time', 'UnboundMethod',
  'Enumerable', 'GC', 'Kernel', 'Marshal', 'Math', 'ObjectSpace', 'Process',
  'Warning',
  'ArgumentError', 'IndexError', 'IOError', 'KeyError', 'NameError',
  'NotImplementedError', 'RangeError', 'RuntimeError', 'StandardError',
  'StopIteration', 'SystemExit', 'TypeError', 'ZeroDivisionError',
  'FalseClass', 'NilClass', 'TrueClass',
])


function isRbCoreConstant(Name: string): boolean {
  return RB_CORE_CONSTANTS.has(Name)
}


const RB_SDK_CONSTANTS = new Set<string>([
  'Helpers', 'Runner', 'Vs',
  'StructRunner', 'StructTestClient', 'StructUtilityTest', 'VoxgigStruct',
  'STRUCT_TEST_JSON_FILE',
  'VoxgigOmni', 'OmniSmokeTest',
  // vendored sekreto and its plugin host — the `secrets` feature's library,
  // shipped only when that feature is selected, but declared at the top
  // level when it is
  'VoxgigSekreto', 'VoxgigPlugin',
  'ConcurrencyTest', 'ConstructionTest', 'ExistsTest', 'FeatureCorpusTest', 'FeatureTest',
  'FileContentTest', 'NetsimTest', 'PipelineTest', 'PrimaryUtilityTest', 'ReadmeExamplesTest',
  'HmacFeatureTest', 'SecretsFeatureTest',
  'TestHookFeature', 'TestInitFeature',
])


// Does `Name` collide with a constant the generated Ruby SDK already declares?
function isRbSdkConstant(Name: string): boolean {
  return RB_SDK_CONSTANTS.has(Name)
}


function rbSafeTypeName(Name: string): string {
  return isRbCoreConstant(Name) || isRbSdkConstant(Name) ? Name + 'Type' : Name
}


function rbTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'rb', (N) => isRbCoreConstant(N) || isRbSdkConstant(N))[ent?.Name] ??
    rbSafeTypeName(ent?.Name)
}


function literal(s: string): string {
  return JSON.stringify(s).replace(/#(?=[{$@])/g, '\\#')
}


const LANG: Language = {
  name: 'rb',

  type: {
    canon: {
      STRING: 'String',
      INTEGER: 'Integer',
      NUMBER: 'Float',
      BOOLEAN: 'Boolean',
      NULL: 'NilClass',
      ARRAY: 'Array',
      OBJECT: 'Hash',
      ANY: 'Object',
    },
    any: 'Object',
  },

  string: {
    dollar: '\\u0024',
    literal,
  },

  value: {
    nul: 'nil',
    map: (pairs) => 0 === pairs.length ? '{}' :
      `{ ${pairs.map(([k, v]) => `${literal(k)} => ${v}`).join(', ')} }`,
  },

  reserved: RESERVED,
  globals: ['puts'],
  words: 'snake',

  example: {
    nul: 'nil',
    pair: (name, value) => `${literal(name)} => ${value}`,
    factory: (Name) => `client.${Name}`,
    bind: (call) => (call.isVoid ? '' : `${call.resultVar} = `) + call.expr,
  },

  fence: 'ruby',
  rank: 50,

  package: {
    install: (name) => `gem install ${name}`,
    registries: { rubygems: 'RubyGems' },
  },

  sdk: {
    testClient: (Name) => Name + 'SDK.test',
  },

  commands: {
    install: 'bundle install',
    viaMake: true,
  },
}


export {
  LANG,
  isRbCoreConstant,
  isRbSdkConstant,
  rbSafeTypeName,
  rbTypeName,
}
