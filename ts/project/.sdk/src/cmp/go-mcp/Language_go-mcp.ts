
import type { Language } from '@voxgig/sdkgen'


const LANG: Language = {
  name: 'go',

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
  },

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
}
