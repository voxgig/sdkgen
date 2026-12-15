
import type { Language } from '@voxgig/sdkgen'

import { matchTypeNames } from '@voxgig/sdkgen'


const RESERVED = new Set<string>([
  'break', 'case', 'chan', 'const', 'continue', 'default', 'defer', 'else',
  'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'import', 'interface',
  'map', 'package', 'range', 'return', 'select', 'struct', 'switch', 'type',
  'var',
])


function goMatchTypeName(ent: any, entityColl: any): string {
  return matchTypeNames(entityColl, 'go', { constructors: true })[ent?.name] ?? ent?.Name + 'Match'
}


const LANG: Language = {
  name: 'go',

  type: {
    canon: {
      STRING: 'string',
      INTEGER: 'int',
      NUMBER: 'float64',
      BOOLEAN: 'bool',
      NULL: 'any',
      ARRAY: '[]any',
      OBJECT: 'map[string]any',
      ANY: 'any',
    },
    any: 'any',
  },

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
  },

  reserved: RESERVED,
  globals: ['fmt'],

  example: {
    nul: 'nil',
    array: '[]any{}',
    object: 'map[string]any{}',
    match: ['map[string]any{', '}'],
    noMatch: 'nil',
    data: ['map[string]any{', '}'],
    method: (op) => op.charAt(0).toUpperCase() + op.slice(1),
    factory: (Name) => `client.${Name}(nil)`,
    noArg: 'nil',
    args: (arg) => arg + ', nil',
  },
}


export {
  LANG,
  goMatchTypeName,
}
