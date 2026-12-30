
import {
  clone,
  walk,
} from '@voxgig/struct'

import { canonScalarKey, credentialIds, envName, fact, clientPairs, requiredItems, serverVariableOption, exampleValue, mockExample } from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG, zigVarName } from './Language_zig'


// CRC-32 (IEEE 802.3, reflected, poly 0xEDB88320) — the one zig's
// std.hash.Crc32 and zlib both compute.
function crc32(text: string): number {
  let crc = 0xffffffff
  for (let i = 0; i < text.length; i++) {
    crc ^= text.charCodeAt(i) & 0xff
    for (let b = 0; b < 8; b++) {
      crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1))
    }
  }
  return (crc ^ 0xffffffff) >>> 0
}


function zigPackageFingerprint(name: string): string {
  const checksum = crc32(name)

  // FNV-1a 32-bit, folded into the 1..0xfffffffe zig accepts.
  let fnv = 0x811c9dc5
  for (let i = 0; i < name.length; i++) {
    fnv ^= name.charCodeAt(i) & 0xff
    fnv = Math.imul(fnv, 0x01000193) >>> 0
  }
  const id = (fnv % 0xfffffffd) + 1

  const hex = (n: number) => n.toString(16).padStart(8, '0')
  return `0x${hex(checksum)}${hex(id)}`
}


// Render a JSON-shaped JS value as zig source constructing the equivalent
// voxgig struct Value via the `h` (helpers) namespace. Byte-stable (each()
// sorted-key iteration upstream).
function formatZigValue(val: any, indent: number = 0): string {
  const pad = '    '.repeat(indent)
  const padInner = '    '.repeat(indent + 1)

  if (val === null || val === undefined) {
    return 'h.vnull()'
  }
  if (typeof val === 'string') {
    return `h.vstr(${JSON.stringify(val)})`
  }
  if (typeof val === 'number') {
    return Number.isInteger(val) ? `h.vnum(${val})` : `h.vfloat(${val})`
  }
  if (typeof val === 'boolean') {
    return `h.vbool(${val})`
  }
  if (Array.isArray(val)) {
    if (val.length === 0) {
      return 'h.olist()'
    }
    const items = val
      .map((v) => padInner + formatZigValue(v, indent + 1))
      .join(',\n')
    return `h.ja(&.{\n${items},\n${pad}})`
  }
  if (typeof val === 'object') {
    const entries = Object.entries(val)
    if (entries.length === 0) {
      return 'h.omap()'
    }
    const items = entries
      .map(
        ([k, v]) =>
          `${padInner}.{ ${JSON.stringify(k)}, ${formatZigValue(v, indent + 1)} }`
      )
      .join(',\n')
    return `h.jo(&.{\n${items},\n${pad}})`
  }
  return `h.vstr(${JSON.stringify(String(val))})`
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

// A list's required route and query parameters, as the match it is called with.
function zigListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'h.vnull()', INTEGER: 'h.vnum(1)', NUMBER: 'h.vnum(1)', BOOLEAN: 'h.vbool(true)', ARRAY: 'h.olist()', OBJECT: 'h.omap()' }) as any)[canonScalarKey(type)] ?? 'h.vstr("example")'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `h.jo(&.{${items.map((it: any) => `.{ ${JSON.stringify(it.name)}, ${lit(it.type)} }`).join(', ')}})`
    : 'h.vnull()'
}


// jostraca's indent pads blank lines too, and zig fmt refuses them.
function zigIndent(text: string, indent: any): string {
  const pad = 'number' === typeof indent ? ' '.repeat(indent) : (indent ?? '')
  return text.replace(/^(?=.)/gm, pad)
}

// zig fmt writes a lone array element tight against its braces.
function zigElems(items: string[]): string {
  if (0 === items.length) {
    return '{}'
  }
  if (1 === items.length) {
    return '{' + items[0] + '}'
  }
  return '{ ' + items.join(', ') + ' }'
}


// Option pairs as a map of `h.jo` calls; with an indent, one pair to a line as deep
// as `depth` nests. A map below is spaced inside its braces, or as zig fmt writes it.
function zigOptions(pairs: OptionPairs, indent?: string, fmt?: boolean, depth: number = 1): string {
  const pair = ([k, v]: [string, any, string?]): string => '.{ ' + JSON.stringify(k) + ', ' +
    (Array.isArray(v) ? zigOptions(v, depth < 2 ? undefined : indent + '    ', fmt, depth - 1) : v) + ' }'
  if (null == indent) {
    const items = pairs.map(pair)
    return 'h.jo(&.' + (fmt ? zigElems(items) : '{ ' + items.join(', ') + ' }') + ')'
  }
  return 'h.jo(&.{' + pairs.map((p) => '\n' + indent + '    ' + pair(p) + ',').join('') + '\n' + indent + '})'
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const env = (name: string) => `h.vstr(init.environ_map.get("${envName(model)}_${name}") orelse "")`
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != credId ? [[credId, env('APIKEY')] as [string, any]] : []),
    ...(showSecret && null != secretId ? [[secretId, env('SECRET')] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `h.vstr(${JSON.stringify('<' + v.name + '>')})`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `sdk.${model.const.Name}SDK.new(` + (0 === pairs.length ? 'h.vnull()' : zigOptions(pairs, '')) + ')'
}


// A test-mode example: the mock client, seeded with the record its call reads, and the call.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? 'h.vnull()' :
    zigOptions([['entity', [[ent.name, [[key, record]]]]]], '', true)
  return {
    client: `sdk.test_sdk(${seed}, h.vnull())`,
    arg: null == call ? 'h.vnull()' : 0 === call.length ? 'h.omap()' : zigOptions(call, undefined, true),
    seeded: null != record,
  }
}


export {
  quickClient,
  quickOptions,
  zigElems,
  zigIndent,
  zigListMatch,
  zigOptions,
  clean,
  formatZigValue,
  zigPackageFingerprint,
  zigVarName,
  testExample,
}
