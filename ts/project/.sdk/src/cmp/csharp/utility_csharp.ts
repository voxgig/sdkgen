
import * as Path from 'node:path'


import {
  camelify,
  credentialIds,
  each,
  safeVarName,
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

import { LANG } from './Language_csharp'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


function csVarName(name: string): string {
  const pascal = camelify(name)
  const lower = pascal.charAt(0).toLowerCase() + pascal.slice(1)
  return CS_RESERVED.has(lower) ? lower + '_' : lower
}


function csPascalName(name: string): string {
  return camelify(name)
}


const CS_RESERVED = new Set<string>([
  'abstract', 'as', 'base', 'bool', 'break', 'byte', 'case', 'catch',
  'char', 'checked', 'class', 'const', 'continue', 'decimal', 'default',
  'delegate', 'do', 'double', 'else', 'enum', 'event', 'explicit',
  'extern', 'false', 'finally', 'fixed', 'float', 'for', 'foreach',
  'goto', 'if', 'implicit', 'in', 'int', 'interface', 'internal', 'is',
  'lock', 'long', 'namespace', 'new', 'null', 'object', 'operator',
  'out', 'override', 'params', 'private', 'protected', 'public',
  'readonly', 'ref', 'return', 'sbyte', 'sealed', 'short', 'sizeof',
  'stackalloc', 'static', 'string', 'struct', 'switch', 'this', 'throw',
  'true', 'try', 'typeof', 'uint', 'ulong', 'unchecked', 'unsafe',
  'ushort', 'using', 'virtual', 'void', 'volatile', 'while',
])


// Render a plain JSON-like value as a C# collection-literal expression in
// the SDK's loose object model: maps -> new Dictionary<string, object?>,
// lists -> new List<object?>, scalars -> literals.
function formatCsMap(obj: any, indent: number = 0): string {
  if (obj == null) {
    return 'null'
  }

  const pad = '    '.repeat(indent)
  const padInner = '    '.repeat(indent + 1)

  if (Array.isArray(obj)) {
    if (obj.length === 0) {
      return 'new List<object?>()'
    }
    const items = obj.map(v => padInner + formatCsValue(v, indent + 1)).join(',\n')
    return `new List<object?>\n${pad}{\n${items},\n${pad}}`
  }

  if (typeof obj === 'object') {
    const entries = Object.entries(obj)
    if (entries.length === 0) {
      return 'new Dictionary<string, object?>()'
    }
    const items = entries
      .map(([k, v]) => `${padInner}[${formatCsString(k)}] = ${formatCsValue(v, indent + 1)}`)
      .join(',\n')
    return `new Dictionary<string, object?>\n${pad}{\n${items},\n${pad}}`
  }

  return formatCsValue(obj, indent)
}


const CS_NEWLINE = /[\u0085\u2028\u2029]/g

function csEscapeNewlines(s: string): string {
  return s.replace(CS_NEWLINE,
    (c) => '\\u' + (c.codePointAt(0) as number).toString(16).padStart(4, '0'))
}


function formatCsString(val: string): string {
  return '"' + csEscapeNewlines(val
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/\n/g, '\\n')
    .replace(/\r/g, '\\r')
    .replace(/\t/g, '\\t')) + '"'
}


function xmlText(s: string): string {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
}


// The whole config JSON as a C# string literal.
//
// JSON.stringify output is otherwise a valid C# literal - every escape it
// emits means the same thing in C#, and it never emits \/ or \0 - but it
// leaves U+0085/U+2028/U+2029 RAW, and those three end a C# string literal.
function csStringLiteral(s: string): string {
  return csEscapeNewlines(JSON.stringify(s))
}


const CS_INT_MIN = -2147483648n
const CS_INT_MAX = 2147483647n
const CS_LONG_MIN = -9223372036854775808n
const CS_LONG_MAX = 9223372036854775807n

function formatCsNumber(val: number): string {
  if (!Number.isFinite(val)) {
    return 'null'
  }
  const text = String(val)
  // An integer TOKEN, not merely an integral value: `String` switches to
  // exponential form at 1e21, which is not an integer literal on either side.
  if (Number.isInteger(val) && /^-?\d+$/.test(text)) {
    const n = BigInt(text)
    if (CS_INT_MIN <= n && n <= CS_INT_MAX) {
      return CS_INT_MIN === n ? 'int.MinValue' : text
    }
    if (CS_LONG_MIN <= n && n <= CS_LONG_MAX) {
      return text + 'L'
    }
  }
  // Fractional, or outside the long range: a double literal. The `D` suffix is
  // required for the whole-valued case, where the digits alone would be read
  // as an integer literal (and rejected as too large).
  return text + 'D'
}


function formatCsValue(val: any, indent: number = 0): string {
  if (val === null || val === undefined) {
    return 'null'
  }
  if (typeof val === 'string') {
    return formatCsString(val)
  }
  if (typeof val === 'number') {
    return formatCsNumber(val)
  }
  if (typeof val === 'boolean') {
    return val ? 'true' : 'false'
  }
  if (Array.isArray(val)) {
    return formatCsMap(val, indent)
  }
  if (typeof val === 'object') {
    return formatCsMap(val, indent)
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

// A list's required route and query parameters, as the match it is called with.
// A type-correct, JSON-serialisable C# literal for a field's canonical type.
function csLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k) return '1L'
  if ('NUMBER' === k) return '1.0'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return 'new List<object?>()'
  if ('OBJECT' === k) return 'new Dictionary<string, object?>()'
  return csStringLiteral(placeholder)
}


function csListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'null', INTEGER: '1L', NUMBER: '1.0', BOOLEAN: 'true', ARRAY: 'new List<object?>()', OBJECT: 'new Dictionary<string, object?>()' }) as any)[canonScalarKey(type)] ?? '"example"'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `new Dictionary<string, object?> {${items.map((it: any) => ` [${csStringLiteral(it.name)}] = ${lit(it.type)}`).join(',')} }`
    : 'null'
}


// A Dictionary of option pairs, each at its record's path, nested as the
// pairs are, `indent` levels in. A block is one line where `inline` says so.
function csOptionMap(pairs: OptionPairs, indent: number = 0,
  inline: (block: OptionPairs) => boolean = () => false): string {
  const value = (v: any, depth: number): string =>
    Array.isArray(v) ? csOptionMap(v, depth, inline) : v
  if (inline(pairs)) {
    return 'new Dictionary<string, object?> { ' + pairs.map(([key, v]) =>
      '[' + csStringLiteral(key) + '] = ' + value(v, indent)).join(', ') + ' }'
  }
  const pad = '    '.repeat(indent)
  const inner = '    '.repeat(indent + 1)
  return 'new Dictionary<string, object?>\n' + pad + '{' + pairs.map(([key, v]) =>
    '\n' + inner + '[' + csStringLiteral(key) + '] = ' + value(v, indent + 1) + ',').join('') +
    '\n' + pad + '}'
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const env = (name: string) => `Environment.GetEnvironmentVariable("${envName(model)}_${name}")`
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [first, second] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != first ? [[first, env('APIKEY')] as [string, any]] : []),
    ...(showSecret && null != second ? [[second, env('SECRET')] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, options: OptionPairs): string {
  const SDK = model.const.Name + 'SDK'
  return 0 === options.length ? `new ${SDK}()` : `new ${SDK}(${csOptionMap(options)})`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? 'null' :
    csOptionMap([['entity', [[ent.name, [[key, record]]]]]], 0, (block) => record === block)
  return {
    client: `${model.const.Name}SDK.TestSDK(${seed}, null)`,
    arg: null == call ? 'null' : 0 === call.length ? 'new Dictionary<string, object?>()' :
      csOptionMap(call, 0, () => true),
    seeded: null != record,
  }
}


export {
  csListMatch,
  csOptionMap,
  quickClient,
  quickOptions,
  csLit,
  clean,
  csPascalName,
  csStringLiteral,
  csVarName,
  formatCsMap,
  formatCsValue,
  formatCsString,
  projectPath,
  xmlText,
  testExample,
}
