
import type { Language } from '@voxgig/sdkgen'

import { matchTypeNames, typeNames } from '@voxgig/sdkgen'


const RESERVED = new Set<string>([
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
  'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally',
  'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal',
  'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
])


// Python's constants, which no method can be named.
const PY_CONSTANTS = new Set<string>(['False', 'None', 'True'])


function pyAccessor(Name: any): string {
  return PY_CONSTANTS.has(Name) ? Name + '_' : Name
}


// What the types file imports too: a record type of that name takes the
// import's place there.
const PY_TYPES_NAMES = new Set<string>([...PY_CONSTANTS, 'Any', 'BinarySourceBase', 'IO', 'TypedDict'])


function isPyTypesName(Name: string): boolean {
  return PY_TYPES_NAMES.has(Name)
}


function pyTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'py', isPyTypesName)[ent?.Name] ??
    (isPyTypesName(ent?.Name) ? ent.Name + 'Type' : ent?.Name)
}


function pyMatchTypeName(ent: any, entityColl: any): string {
  return matchTypeNames(entityColl, 'py', { typeName: pyTypeName })[ent?.name] ?? ent?.Name + 'Match'
}


const LANG: Language = {
  name: 'py',

  type: {
    canon: {
      STRING: 'str',
      INTEGER: 'int',
      NUMBER: 'float',
      BOOLEAN: 'bool',
      NULL: 'None',
      ARRAY: 'list',
      OBJECT: 'dict',
      ANY: 'Any',
      BINARY: 'bytes | bytearray | memoryview | BinarySourceBase | str',
    },
    any: 'Any',
    union: ' | ',
  },

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
  },

  value: {
    truth: (b) => b ? 'True' : 'False',
    nul: 'None',
    map: (pairs) => `{${pairs.map(([k, v]) => `${JSON.stringify(k)}: ${v}`).join(', ')}}`,
  },

  reserved: RESERVED,
  globals: ['print'],
  words: 'snake',

  example: {
    nul: 'None',
    truth: 'True',
    match: ['{', '}'],
    bind: (call) => (call.isVoid ? '' : `${call.resultVar} = `) + call.expr,
  },

  fence: 'python',
  rank: 20,

  package: {
    install: (name) => `pip install ${name}`,
    registries: { pypi: 'PyPI' },
  },

  sdk: {
    testClient: (Name) => Name + 'SDK.test()',
  },

  commands: {
    install: 'pip install -e .',
    viaMake: true,
  },
}


export {
  pyAccessor,
  pyTypeName,
  LANG,
  pyMatchTypeName,
}
