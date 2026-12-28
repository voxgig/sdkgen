
import type { Language } from '@voxgig/sdkgen'

import { repoInfo } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'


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
    factory: (Name) => `client.${goAccessor(Name)}(nil)`,
    noArg: 'nil',
    args: (arg) => arg + ', nil',
  },

  placeholders: {
    GOMODULE: 'Go module path',
  },

  package: {
    name: (x) => goModule(x.model, x.target),
    vendor: (name) => `go install ${name}@latest`,
    named: true,
    requiresTag: 'go.mod',
  },

  commands: {
    build: 'go build ./...',
    note: 'An MCP server surface for AI agents, not an SDK client library.',
  },
}


export {
  LANG,
  goModule,
  goAccessor,
  goVersion,
}
