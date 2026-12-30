
import * as Path from 'node:path'

import {
  clone,
  walk,
} from '@voxgig/struct'

import {
  credentialIds,
  envName,
  fact,
  litFor,
  mockExample,
  clientPairs,
  serverVariableOption,
  targetFeatures,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG, luaKey, luaString } from './Language_lua'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


// The folder of the SDK's own modules, beside the main module of the same name.
function luaPackage(model: any): string {
  return model.name + '_sdk'
}


// The folders of the template tree that hold those modules, and everything else in it.
const MODULE_FOLDER = /^(core|entity|feature|utility)(\/|$)/
const ROOT_FILE = /^(?!(core|entity|feature|utility)(\/|$))/


// A template, a project's own or a pack's included, requires a module by its path in the
// template tree. A Lua program has one table of modules, so the SDK's name goes in front.
function ownModules(model: any): Record<string, any> {
  return {
    'project-name-_sdk': luaPackage(model),
    ['/require[(, ]*["\'](?=(core|entity|feature|utility)\\.|' +
      '(config|config_plugins|config_shared|features|schema)["\'])/']:
      ({ '$&': found }: any) => found + luaPackage(model) + '.',
  }
}


function formatLuaTable(obj: any, indent: number = 0): string {
  if (obj == null) {
    return 'nil'
  }

  const pad = '  '.repeat(indent)
  const padInner = '  '.repeat(indent + 1)

  if (Array.isArray(obj)) {
    // A bare {} reads as a map; the struct port's marker keeps an empty list a list.
    if (obj.length === 0) {
      return 'setmetatable({}, { __jsontype = "array" })'
    }
    const items = obj.map(v => padInner + formatLuaValue(v, indent + 1)).join(',\n')
    return `{\n${items},\n${pad}}`
  }

  if (typeof obj === 'object') {
    const entries = Object.entries(obj)
    if (entries.length === 0) {
      return '{}'
    }
    const items = entries
      .map(([k, v]) => `${padInner}["${k}"] = ${formatLuaValue(v, indent + 1)}`)
      .join(',\n')
    return `{\n${items},\n${pad}}`
  }

  return formatLuaValue(obj, indent)
}


function formatLuaValue(val: any, indent: number = 0): string {
  if (val === null || val === undefined) {
    return 'nil'
  }
  if (typeof val === 'string') {
    // A Lua quoted string cannot hold a line break.
    return `"${val.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
      .replace(/\n/g, '\\n').replace(/\r/g, '\\r')}"`
  }
  if (typeof val === 'number') {
    return String(val)
  }
  if (typeof val === 'boolean') {
    return val ? 'true' : 'false'
  }
  if (Array.isArray(val)) {
    return formatLuaTable(val, indent)
  }
  if (typeof val === 'object') {
    return formatLuaTable(val, indent)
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



function luaLongString(s: string): string {
  let level = 0
  while (s.includes(']' + '='.repeat(level) + ']')) {
    level++
  }
  const eq = '='.repeat(level)
  // A long bracket swallows an immediately following newline, so start the
  // content on the same line as the opener.
  return '[' + eq + '[' + s + ']' + eq + ']'
}

// A table of option pairs, on one line, or one pair to a line under indent.
// A key already written as `[...]` is kept as written.
function luaObject(pairs: OptionPairs, indent?: string, step: string = '  '): string {
  const key = (k: string): string => k.startsWith('[') ? k : luaKey(k)
  if (null == indent) {
    return '{ ' + pairs.map(([k, v]) =>
      key(k) + ' = ' + (Array.isArray(v) ? luaObject(v) : v)).join(', ') + ' }'
  }
  const inner = indent + step
  return '{' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '-- ' + note) +
    '\n' + inner + key(k) + ' = ' + (Array.isArray(v) ? luaObject(v, inner, step) : v) + ',')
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
      [[credId, `os.getenv("${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `os.getenv("${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => ['[' + luaString(v.name) + ']', `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `sdk.new(${0 === pairs.length ? '' : luaObject(pairs, '')})`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) => litFor(LANG, it.type, it.text))
  const seed = null == record ? '' :
    luaObject([['entity', luaObject([[ent.name, [[key, record]]]])]], '')
  return {
    client: `sdk.test(${seed})`,
    arg: null == call ? '' : 0 === call.length ? '{}' : luaObject(call),
    seeded: null != record,
  }
}


// The active provider groups of the secrets feature, whose kinds run a helper written in C.
function helperGroups(model: any, target: any): { name: string, kinds: string[] }[] {
  const secrets = targetFeatures(model, target).secrets
  return Object.entries<any>(secrets?.plugin || {})
    .filter(([, group]) => true === group.active)
    .map(([name, group]) => ({ name, kinds: Object.keys(group.def?.lua || {}).sort() }))
    .filter((group) => 0 < group.kinds.length)
    .sort((a, b) => a.name < b.name ? -1 : 1)
}


export {
  MODULE_FOLDER,
  ROOT_FILE,
  helperGroups,
  luaLongString,
  luaPackage,
  ownModules,
  clean,
  formatLuaTable,
  formatLuaValue,
  luaObject,
  projectPath,
  quickClient,
  quickOptions,
  testExample,
}
