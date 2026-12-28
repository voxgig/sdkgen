
import * as Path from 'node:path'

import {
  envName,
  fact,
  credentialIds,
  litFor,
  mockExample,
  clientPairs,
  serverVariableOption,
  stringLiteral,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import {
  clone,
  walk,
} from '@voxgig/struct'

import { LANG } from './Language_php'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


// The namespace of the entity classes, the typed models and the SDK's copies of its libraries.
function phpNamespace(model: any): string {
  return model.const.Name + 'SDK'
}


// PHP has one table of classes, so a second SDK's copy of a library needs a name of its own.
function ownLibraries(model: any): Record<string, any> {
  return {
    '/Voxgig\\\\(?=(Plugin|Sekreto|Struct)\\b)/': () => phpNamespace(model) + '\\',
  }
}


function formatPhpArray(obj: any, indent: number = 0): string {
  if (obj == null) {
    return 'null'
  }

  const pad = '  '.repeat(indent)
  const padInner = '  '.repeat(indent + 1)

  if (Array.isArray(obj)) {
    if (obj.length === 0) {
      return '[]'
    }
    const items = obj.map(v => padInner + formatPhpValue(v, indent + 1)).join(',\n')
    return `[\n${items},\n${pad}]`
  }

  if (typeof obj === 'object') {
    const entries = Object.entries(obj)
    if (entries.length === 0) {
      return '[]'
    }
    const items = entries
      .map(([k, v]) => `${padInner}'${k}' => ${formatPhpValue(v, indent + 1)}`)
      .join(',\n')
    return `[\n${items},\n${pad}]`
  }

  return formatPhpValue(obj, indent)
}


function formatPhpValue(val: any, indent: number = 0): string {
  if (val === null || val === undefined) {
    return 'null'
  }
  if (typeof val === 'string') {
    // Use single quotes to avoid PHP variable interpolation (e.g. $STRING)
    return `'${val.replace(/\\/g, '\\\\').replace(/'/g, "\\'")}'`
  }
  if (typeof val === 'number') {
    return String(val)
  }
  if (typeof val === 'boolean') {
    return val ? 'true' : 'false'
  }
  if (Array.isArray(val)) {
    return formatPhpArray(val, indent)
  }
  if (typeof val === 'object') {
    return formatPhpArray(val, indent)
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


// Option pairs as a php array literal: inline, or with an indent one key per
// line, each nested block on lines of its own.
function phpOptionArray(pairs: OptionPairs, indent?: string, step: string = '    '): string {
  if (null == indent) {
    return '[' + pairs.map(([k, v]) =>
      stringLiteral(LANG, k) + ' => ' + (Array.isArray(v) ? phpOptionArray(v) : v)).join(', ') + ']'
  }
  const inner = indent + step
  return '[' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '// ' + note) +
    '\n' + inner + stringLiteral(LANG, k) + ' => ' +
    (Array.isArray(v) ? phpOptionArray(v, inner, step) : v) + ',')
    .join('') + '\n' + indent + ']'
}


// A key-value pair at a dotted path, as php writes it inside an array.
function phpPair(path: string, value: string): string {
  const keys = path.split('.')
  let out = "'" + keys.pop() + "' => " + value
  for (const key of keys.reverse()) {
    out = "'" + key + "' => [" + out + ']'
  }
  return out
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
      [[credId, `getenv("${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `getenv("${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `new ${model.const.Name}SDK(${0 === pairs.length ? '' : phpOptionArray(pairs, '')})`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) => litFor(LANG, it.type, it.text))
  const seed = null == record ? '' :
    phpOptionArray([['entity', phpOptionArray([[ent.name, [[key, record]]]])]], '')
  return {
    client: `${model.const.Name}SDK::test(${seed})`,
    arg: null == call ? '' : phpOptionArray(call),
    seeded: null != record,
  }
}


export {
  clean,
  formatPhpArray,
  formatPhpValue,
  ownLibraries,
  phpNamespace,
  phpOptionArray,
  phpPair,
  projectPath,
  quickClient,
  quickOptions,
  testExample,
}
