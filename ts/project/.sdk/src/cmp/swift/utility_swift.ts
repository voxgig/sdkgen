
import * as Path from 'node:path'

import {
  camelify,
  credentialIds,
  targetFeatures,
  canonScalarKey,
  requiredItems,
  envName,
  fact,
  clientPairs,
  serverVariableOption,
  exampleValue,
  mockExample,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import {
  clone,
  walk,
} from '@voxgig/struct'

import { LANG } from './Language_swift'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


function swiftVarName(name: string): string {
  const pascal = camelify(name.replace(/[^\p{L}\p{N}_]/gu, '_'))
  const lower = pascal.charAt(0).toLowerCase() + pascal.slice(1)
  if (SWIFT_RESERVED.has(lower)) {
    return lower + '_'
  }
  return leadingDigitSafe(lower)
}


function leadingDigitSafe(ident: string): string {
  return /^[0-9]/.test(ident) ? '_' + ident : ident
}


// A PascalCase Swift identifier for a snake_case model name.
function swiftPascalName(name: string): string {
  return leadingDigitSafe(camelify(name))
}


// Swift keywords - illegal as a plain local-variable binding.
const SWIFT_RESERVED = new Set<string>([
  'associatedtype', 'class', 'deinit', 'enum', 'extension', 'fileprivate',
  'func', 'import', 'init', 'inout', 'internal', 'let', 'open', 'operator',
  'private', 'precedencegroup', 'protocol', 'public', 'rethrows', 'static',
  'struct', 'subscript', 'typealias', 'var', 'break', 'case', 'catch',
  'continue', 'default', 'defer', 'do', 'else', 'fallthrough', 'for', 'guard',
  'if', 'in', 'repeat', 'return', 'switch', 'where', 'while', 'as', 'false',
  'is', 'nil', 'self', 'super', 'throw', 'throws', 'true', 'try', 'any',
  'some', 'await', 'actor',
])


// Escape a string for a Swift double-quoted literal.
function swiftString(val: string): string {
  return '"' + val
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/\n/g, '\\n')
    .replace(/\r/g, '\\r')
    .replace(/\t/g, '\\t') + '"'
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


function swiftTargetDir(model: any): string {
  return model.const.Name + 'Sdk'
}


function swiftTestDir(model: any): string {
  return swiftTargetDir(model) + 'Tests'
}


function swiftSecretsActive(model: any, target: any): boolean {
  return null != targetFeatures(model, target)['secrets']
}

// A list's required route and query parameters, as the match it is called with.
function swiftListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: '.null', INTEGER: '.int(1)', NUMBER: '.double(1.0)', BOOLEAN: '.bool(true)', ARRAY: '.list([])', OBJECT: '.map(VMap())' }) as any)[canonScalarKey(type)] ?? '.string("example")'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `VMap([${items.map((it: any) => `(${swiftString(it.name)}, ${lit(it.type)})`).join(', ')}])`
    : 'nil'
}


function freshName(key: string, taken: string[]): string {
  let name = swiftVarName(key)
  for (let n = 2; taken.includes(name); n++) {
    name = swiftVarName(key) + n
  }
  taken.push(name)
  return name
}


// A line per option set on the map `on`, each at its record's path; a block is
// a map of its own, declared before it is set.
function swiftOptionLines(pairs: OptionPairs, on: string, taken: string[]): string[] {
  return pairs.flatMap(([key, value]) => {
    if (!Array.isArray(value)) {
      return [on + '.entries[' + swiftString(key) + '] = ' + value]
    }
    const name = freshName(key, taken)
    return ['let ' + name + ' = VMap()', ...swiftOptionLines(value, name, taken),
      on + '.entries[' + swiftString(key) + '] = .map(' + name + ')']
  })
}


// The map `on` declared after the blocks it holds, then each option set on it.
function swiftOptionsAfterBlocks(pairs: OptionPairs, on: string, taken: string[]): string[] {
  const blocks: string[] = []
  const sets = pairs.map(([key, value]) => {
    if (!Array.isArray(value)) {
      return on + '.entries[' + swiftString(key) + '] = ' + value
    }
    const name = freshName(key, taken)
    blocks.push(...swiftOptionsAfterBlocks(value, name, taken))
    return on + '.entries[' + swiftString(key) + '] = .map(' + name + ')'
  })
  return [...blocks, 'let ' + on + ' = VMap()', ...sets]
}


function swiftOptionMap(pairs: OptionPairs): string {
  return 'VMap([' + pairs.map(([key, value]) => '(' + swiftString(key) + ', ' +
    (Array.isArray(value) ? '.map(' + swiftOptionMap(value) + ')' : value) + ')').join(', ') + '])'
}


// A client of these options, each block at the top declared first as a map.
function swiftClient(Name: string, pairs: OptionPairs, taken: string[]): string {
  const blocks: string[] = []
  const items = pairs.map(([key, value]) => {
    if (!Array.isArray(value)) {
      return '(' + swiftString(key) + ', ' + value + ')'
    }
    const name = freshName(key, taken)
    blocks.push('let ' + name + ' = ' + swiftOptionMap(value) + '\n')
    return '(' + swiftString(key) + ', .map(' + name + '))'
  })
  return blocks.join('') + 'let client = try ' + Name + 'SDK(' +
    (0 === items.length ? 'nil' : 'VMap([' + items.join(', ') + '])') + ')\n'
}


function swiftEnv(name: string): string {
  return '.string(\n    ProcessInfo.processInfo.environment["' + name + '"] ?? "")'
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [first, second] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != first ? [[first, swiftEnv(envName(model) + '_APIKEY')] as [string, any]] : []),
    ...(showSecret && null != second ?
      [[second, swiftEnv(envName(model) + '_SECRET')] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model), svars.map((v: any) =>
      [v.name, '.string(' + swiftString('<' + v.name + '>') + ')'])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, options: OptionPairs, taken: string[] = []): string {
  const SDK = model.const.Name + 'SDK'
  return 0 === options.length ? `let client = try ${SDK}()` :
    ['let options = VMap()', ...swiftOptionLines(options, 'options', ['options', 'client', ...taken]),
      `let client = try ${SDK}(options)`].join('\n')
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? 'nil' :
    `VMap([\n    ("entity", .map(${swiftOptionMap([[ent.name, [[key, record]]]])})),\n])`
  return {
    client: `${model.const.Name}SDK.testSDK(${seed}, nil)`,
    arg: null == call ? 'nil' : swiftOptionMap(call),
    seeded: null != record,
  }
}


export {
  quickClient,
  quickOptions,
  swiftOptionMap,
  swiftClient,
  swiftEnv,
  swiftOptionLines,
  swiftOptionsAfterBlocks,
  swiftListMatch,
  clean,
  projectPath,
  swiftPascalName,
  swiftSecretsActive,
  swiftTargetDir,
  swiftTestDir,
  swiftVarName,
  swiftString,
  testExample,
}
