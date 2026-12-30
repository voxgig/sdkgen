
import type { Language } from '@voxgig/sdkgen'

import { constructorNames, entityClassName, matchTypeNames, repoInfo } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'


const RESERVED = new Set<string>([
  'break', 'case', 'chan', 'const', 'continue', 'default', 'defer', 'else',
  'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'import', 'interface',
  'map', 'package', 'range', 'return', 'select', 'struct', 'switch', 'type',
  'var',
])


// Go declares each constructor in the entity package beside every type.
function goConstructorNames(entityColl: any): Record<string, string> {
  return constructorNames(entityColl, 'go', (cls: string) => 'New' + cls)
}


function goConstructorName(ent: any, entityColl: any): string {
  if (null == ent) {
    return ''
  }
  return goConstructorNames(entityColl)[ent.name] || ('New' + entityClassName(ent, entityColl))
}


function goMatchTypeName(ent: any, entityColl: any): string {
  const held = (coll: any) => Object.values(goConstructorNames(coll))
  return matchTypeNames(entityColl, 'go', { held })[ent?.name] ?? ent?.Name + 'Match'
}


function goModule(model: any, target: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.module?.path
  if (null != declared && '' !== declared) {
    return String(declared)
  }

  const { host, path } = repoInfo(model)
  return `${host}/${path}/${target}`
}


function goVersion(model: any, target: string, fallback?: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.module?.goversion
  if (null != declared && '' !== declared) {
    return String(declared)
  }
  return fallback || '1.21'
}


function goPackageIdent(model: any, target: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.module?.package
  if (null != declared && '' !== declared) {
    return String(declared)
  }

  const ident = (s: string) => String(s || '').replace(/[^a-z0-9]/gi, '').toLowerCase()

  const org = ident((model.origin || 'voxgig-sdk').replace(/-sdk$/, ''))
  let slug = ident(model.name)

  if ('' !== org && slug.startsWith(org)) {
    slug = slug.slice(org.length)
  }

  return org + slug + 'sdk'
}


// The client's own members, which the accessor of an entity must not meet.
const SDK_MEMBERS = new Set<string>([
  'Binary', 'BinarySeam', 'Direct', 'Features', 'GetRootCtx', 'GetUtility',
  'GoString', 'Graphql', 'Mode', 'Options', 'Prepare', 'SetBinarySeam',
  'Signer', 'String',
])


function goAccessor(Name: any): string {
  return SDK_MEMBERS.has(Name) ? Name + '_' : Name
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
      BINARY: '[]byte',
    },
    any: 'any',
  },

  string: {
    dollar: '\\u0024',
    literal: JSON.stringify,
  },

  value: {
    nul: 'nil',
    list: (items) => `[]any{${items.join(', ')}}`,
    map: (pairs) => `map[string]any{${pairs.map(([k, v]) => `${JSON.stringify(k)}: ${v}`).join(', ')}}`,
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
    factory: (Name) => `client.${goAccessor(Name)}(nil)`,
    noArg: 'nil',
    args: (arg) => arg + ', nil',
    // Go rejects an unused variable, so every result is printed.
    bind: (call) => `${call.resultVar}, err := ${call.expr}\nif err != nil {\n    panic(err)\n}\nfmt.Println(${call.resultVar})`,
  },

  fence: 'go',
  rank: 40,

  placeholders: {
    GOMODULE: 'Go module path',
  },

  package: {
    name: (x) => goModule(x.model, x.target),
    install: (name) => `go get ${name}`,
    vendor: (name) => `go get ${name}@latest`,
    tagged: true,
    home: 'the Go module',
  },

  sdk: {
    testClient: () => 'sdk.Test()',
  },

  commands: {
    viaMake: true,
  },
}


export {
  LANG,
  goConstructorName,
  goMatchTypeName,
  goModule,
  goAccessor,
  goVersion,
  goPackageIdent,
}
