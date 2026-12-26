
import type { Language } from '@voxgig/sdkgen'

import { matchTypeNames } from '@voxgig/sdkgen'


const RESERVED = new Set<string>([
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
  'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally',
  'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal',
  'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
])


function pyMatchTypeName(ent: any, entityColl: any): string {
  return matchTypeNames(entityColl, 'py')[ent?.name] ?? ent?.Name + 'Match'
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
  LANG,
  pyMatchTypeName,
}
