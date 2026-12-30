
import * as Path from 'node:path'

import {
  clone,
  walk,
} from '@voxgig/struct'

import {
  envName,
  fact,
  credentialIds,
  listMatchArg,
  litFor,
  mockExample,
  clientPairs,
  serverVariableOption,
  stringLiteral,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG } from './Language_rb'


// A list's required route and query parameters, as its call's arguments.
function rbListArgs(entity: any): string {
  const arg = listMatchArg(LANG, entity)
  return '' === arg ? '' : `(${arg})`
}


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


function formatRubyHash(obj: any, indent: number = 0): string {
  if (obj == null) {
    return 'nil'
  }

  const pad = '  '.repeat(indent)
  const padInner = '  '.repeat(indent + 1)

  if (Array.isArray(obj)) {
    if (obj.length === 0) {
      return '[]'
    }
    const items = obj.map(v => padInner + formatRubyValue(v, indent + 1)).join(',\n')
    return `[\n${items},\n${pad}]`
  }

  if (typeof obj === 'object') {
    const entries = Object.entries(obj)
    if (entries.length === 0) {
      return '{}'
    }
    const items = entries
      .map(([k, v]) => `${padInner}"${k}" => ${formatRubyValue(v, indent + 1)}`)
      .join(',\n')
    return `{\n${items},\n${pad}}`
  }

  return formatRubyValue(obj, indent)
}


function formatRubyValue(val: any, indent: number = 0): string {
  if (val === null || val === undefined) {
    return 'nil'
  }
  if (typeof val === 'string') {
    // `#` is escaped only where it OPENS an interpolation (#{, #$, #@), so
    // this changes output solely for values that would otherwise interpolate.
    return `"${val.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/#(?=[{$@])/g, '\\#')}"`
  }
  if (typeof val === 'number') {
    return String(val)
  }
  if (typeof val === 'boolean') {
    return val ? 'true' : 'false'
  }
  if (Array.isArray(val)) {
    return formatRubyHash(val, indent)
  }
  if (typeof val === 'object') {
    return formatRubyHash(val, indent)
  }
  return String(val)
}


const MODEL_META = ['index$', 'key$', 'val$']

// Keys whose value IS the default the runtime already assumes when the key is
// absent, so emitting them is pure payload.
const CONFIG_DEFAULT: Record<string, any> = {
  active: true,
  req: false,
  reqd: false,
}

// Subtrees carrying user payload rather than schema. An active:true inside an
// OpenAPI example is DATA, not a default, so default-pruning stops at these
// keys and everything below them is passed through untouched.
const PAYLOAD_KEYS = ['default', 'example', 'examples']

function clean(o: any, dropDefaults?: boolean): any {
  const prune = (node: any, defaults: boolean): any => {
    if (Array.isArray(node)) {
      return node.map((n: any) => prune(n, defaults))
    }
    if (null != node && 'object' === typeof node) {
      const out: any = {}
      for (const k of Object.keys(node)) {
        if (MODEL_META.includes(k)) {
          continue
        }
        if (defaults && k in CONFIG_DEFAULT && CONFIG_DEFAULT[k] === node[k]) {
          continue
        }
        out[k] = prune(node[k], defaults && !PAYLOAD_KEYS.includes(k))
      }
      return out
    }
    return node
  }
  return prune(o, true === dropDefaults)
}


// Option pairs as a ruby hash literal: inline, or with an indent one key per
// line, each nested block on lines of its own.
function rbObject(pairs: OptionPairs, indent?: string, step: string = '  '): string {
  if (null == indent) {
    return '{ ' + pairs.map(([k, v]) =>
      stringLiteral(LANG, k) + ' => ' + (Array.isArray(v) ? rbObject(v) : v)).join(', ') + ' }'
  }
  const inner = indent + step
  return '{' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '# ' + note) +
    '\n' + inner + stringLiteral(LANG, k) + ' => ' + (Array.isArray(v) ? rbObject(v, inner, step) : v) + ',')
    .join('') + '\n' + indent + '}'
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != credId ?
      [[credId, `ENV["${envName(model)}_APIKEY"]`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `ENV["${envName(model)}_SECRET"]`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `${model.const.Name}SDK.new${0 === pairs.length ? '' : '(' + rbObject(pairs, '') + ')'}`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) => litFor(LANG, it.type, it.text))
  const seed = null == record ? '' :
    '(' + rbObject([['entity', rbObject([[ent.name, [[key, record]]]])]], '') + ')'
  return {
    client: `${model.const.Name}SDK.test${seed}`,
    arg: null == call ? '' : 0 === call.length ? '{}' : rbObject(call),
    seeded: null != record,
  }
}


// Ruby reopens a module of the same name, so a second SDK's copy of a library needs a name of its own.
function ownLibraries(model: any): Record<string, any> {
  return {
    '/\\bVoxgig(?=(Plugin|Sekreto)\\b)/': () => model.const.Name,
  }
}


export {
  clean,
  formatRubyHash,
  formatRubyValue,
  ownLibraries,
  projectPath,
  quickClient,
  quickOptions,
  rbListArgs,
  rbObject,
  testExample,
}
