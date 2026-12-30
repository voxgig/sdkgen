
import {
  clone,
  walk,
} from '@voxgig/struct'

import {
  sdkName, canonScalarKey, requiredItems, envName, fact, clientPairs, serverVariableOption, credentialIds,
  exampleValue, mockExample,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG } from './Language_c'


// C reserved keywords illegal as identifiers.
const C_RESERVED = new Set<string>([
  'auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do',
  'double', 'else', 'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline',
  'int', 'long', 'register', 'restrict', 'return', 'short', 'signed', 'sizeof',
  'static', 'struct', 'switch', 'typedef', 'union', 'unsigned', 'void',
  'volatile', 'while', 'bool', 'true', 'false',
])


// A collision-free snake_case C identifier for a model name.
function cVarName(name: string): string {
  let snake = String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
  if (/^[0-9]/.test(snake)) snake = '_' + snake
  return C_RESERVED.has(snake) ? snake + '_' : snake
}


function cIdent(model: any): string {
  return String(model.name).toLowerCase().replace(/[^a-z0-9]/g, '')
}


// Package-ish name (used in comments only), e.g. voxgig-solar-sdk.
function cName(model: any): string {
  const org = (model.origin || 'voxgig-sdk').replace(/-sdk$/, '')
  return `${org}-${sdkName(model.name)}`.toLowerCase().replace(/[^a-z0-9-]/g, '-')
}


// Render a JSON-shaped JS value as C source constructing the equivalent
// voxgig struct Value (the C twin of go's formatGoMap). Uses
// the SDK helper builders declared in sdk.h: cmap / clist / v_str / v_num /
// v_bool / v_null.
function formatCValue(val: any, indent: number = 0): string {
  const pad = '  '.repeat(indent)
  const padInner = '  '.repeat(indent + 1)

  if (val === null || val === undefined) {
    return 'v_null()'
  }
  if (typeof val === 'string') {
    return `v_str(${JSON.stringify(val)})`
  }
  if (typeof val === 'number') {
    return `v_num(${Number.isFinite(val) ? val : 0})`
  }
  if (typeof val === 'boolean') {
    return `v_bool(${val})`
  }
  if (Array.isArray(val)) {
    if (val.length === 0) {
      return 'v_list()'
    }
    const items = val
      .map((v) => padInner + formatCValue(v, indent + 1))
      .join(',\n')
    return `clist(${val.length},\n${items})`
  }
  if (typeof val === 'object') {
    const entries = Object.entries(val)
    if (entries.length === 0) {
      return 'v_map()'
    }
    const items = entries
      .map(
        ([k, v]) =>
          `${padInner}${JSON.stringify(k)}, ${formatCValue(v, indent + 1)}`
      )
      .join(',\n')
    return `cmap(${entries.length},\n${items})`
  }
  return `v_str(${JSON.stringify(String(val))})`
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



// A C string literal.
function cString(s: string): string {
  return '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


function cStringLiteral(json: string, chunkSize: number = 2000): string {
  const parts: string[] = []
  let i = 0
  while (i < json.length) {
    let end = Math.min(i + chunkSize, json.length)
    const code = json.charCodeAt(end - 1)
    if (end < json.length && 0xd800 <= code && code <= 0xdbff) {
      end++
    }
    parts.push(json.slice(i, end))
    i = end
  }
  return parts
    .map((p) => '  ' + cString(p))
    .join('\n')
}

// A type-correct C expression constructing a voxgig struct Value.
function cLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'v_null()'
  if ('INTEGER' === k || 'NUMBER' === k) return 'v_num(1)'
  if ('BOOLEAN' === k) return 'v_bool(true)'
  if ('ARRAY' === k) return 'v_list()'
  if ('OBJECT' === k) return 'v_map()'
  return `v_str(${cString(placeholder)})`
}


// A list's required route and query parameters, as the match it is called with.
function cListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'v_null()', INTEGER: 'v_num(1)', NUMBER: 'v_num(1)', BOOLEAN: 'v_bool(true)', ARRAY: 'v_list()', OBJECT: 'v_map()' }) as any)[canonScalarKey(type)] ?? 'v_str("example")'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `cmap(${items.length}, ${items.map((it: any) => `${cString(it.name)}, ${lit(it.type)}`).join(', ')})`
    : 'NULL'
}


// Option pairs as a cmap: one pair a line as deep as `depth` nests, the rest inline.
function cOptions(pairs: OptionPairs, depth: number = 1, indent: string = '    '): string {
  const items = pairs.map(([k, v]) =>
    cString(k) + ', ' + (Array.isArray(v) ? cOptions(v, depth - 1, indent + '    ') : v))
  return 'cmap(' + pairs.length + ',' +
    (depth < 1 ? ' ' + items.join(', ') : items.map((i) => '\n' + indent + i).join(',')) + ')'
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != credId ? [[credId, `v_str(getenv("${envName(model)}_APIKEY"))`] as [string, any]] : []),
    ...(showSecret && null != secretId ? [[secretId, `v_str(getenv("${envName(model)}_SECRET"))`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `v_str(${cString('<' + v.name + '>')})`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, ident: string, showKey: boolean,
  showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `${ident}_sdk_new(` + (0 === pairs.length ? 'NULL' : cOptions(pairs)) + ', &err)'
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? 'NULL' : cOptions([['entity', [[ent.name, [[key, record]]]]]])
  return {
    client: `test_sdk(${seed}, NULL)`,
    arg: null == call || 0 === call.length ? 'NULL' : cOptions(call, 0),
    seeded: null != record,
  }
}


export {
  cListMatch,
  cLit,
  cOptions,
  quickClient,
  quickOptions,
  cString,
  cStringLiteral,
  clean,
  cIdent,
  cName,
  cVarName,
  formatCValue,
  testExample,
}
