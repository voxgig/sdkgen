
import type { Language } from '@voxgig/sdkgen'

import { matchTypeNames, typeNames } from '@voxgig/sdkgen'


const RESERVED = new Set<string>([
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
  'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally',
  'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal',
  'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
])


// Python's constants, and what the types file imports: a record type of that
// name is no class, or takes the import's place there.
const PY_TYPES_NAMES = new Set<string>(['Any', 'BinarySourceBase', 'False', 'IO', 'None', 'True', 'TypedDict'])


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
  pyTypeName,
  LANG,
  pyMatchTypeName,
}
