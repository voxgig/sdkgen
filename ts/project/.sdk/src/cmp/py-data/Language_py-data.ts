
import type { Language } from '@voxgig/sdkgen'

import { canonKey } from '@voxgig/sdkgen'


const PANDAS_DTYPE: Record<string, string> = {
  STRING: 'string',
  INTEGER: 'Int64',
  NUMBER: 'Float64',
  BOOLEAN: 'boolean',
  NULL: 'object',
  // Frames flatten one level of OBJECT into dotted columns first, so one
  // that reaches here is nested, and stays a boxed value like an array.
  ARRAY: 'object',
  OBJECT: 'object',
  ANY: 'object',
}

// A union column can hold members of different dtypes, so it is object too.
function canonToDtype(sentinel: unknown): string {
  if (Array.isArray(sentinel)) {
    return 'object'
  }
  return PANDAS_DTYPE[canonKey(sentinel)] ?? 'object'
}


// Python's constants, which no method can be named.
const PY_CONSTANTS = new Set<string>(['False', 'None', 'True'])


function pyAccessor(Name: any): string {
  return PY_CONSTANTS.has(Name) ? Name + '_' : Name
}


const LANG: Language = {
  name: 'py',

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
  },

  value: {
    truth: (b) => b ? 'True' : 'False',
    nul: 'None',
    map: (pairs) => `{${pairs.map(([k, v]) => `${JSON.stringify(k)}: ${v}`).join(', ')}}`,
  },

  example: {
    nul: 'None',
    truth: 'True',
    match: ['{', '}'],
  },

  package: {
    name: (x) => `${x.origin}-${x.base}-data`,
    install: (name) => `pip install ${name}`,
    registries: { pypi: 'PyPI' },
    named: true,
  },

  commands: {
    install: 'make dev',
    viaMake: true,
    note: 'A pandas/notebook surface layered on the sibling Python SDK, not an SDK client library.',
  },
}


export {
  pyAccessor,
  LANG,
  canonToDtype,
}
