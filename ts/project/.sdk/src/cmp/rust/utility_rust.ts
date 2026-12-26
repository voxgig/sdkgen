
import {
  clone,
  walk,
} from '@voxgig/struct'

import { sdkName, canonScalarKey, requiredItems, envName, fact, clientPairs, serverVariableOption, credentialIds, exampleValue, mockExample } from '@voxgig/sdkgen'
import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG } from './Language_rust'


// Rust keywords (strict + reserved) that are illegal as an identifier.
// sdkgen's shared safeVarName has no rust entry, so the guard lives here.
const RUST_RESERVED = new Set<string>([
  'as', 'async', 'await', 'break', 'const', 'continue', 'crate', 'dyn',
  'else', 'enum', 'extern', 'false', 'fn', 'for', 'if', 'impl', 'in',
  'let', 'loop', 'match', 'mod', 'move', 'mut', 'pub', 'ref', 'return',
  'self', 'Self', 'static', 'struct', 'super', 'trait', 'true', 'type',
  'unsafe', 'use', 'where', 'while',
  'abstract', 'become', 'box', 'do', 'final', 'macro', 'override', 'priv',
  'try', 'typeof', 'unsized', 'virtual', 'yield',
])


const RUST_METHOD_RESERVED = new Set<string>([
  'clone', 'new', 'default', 'drop', 'from', 'into', 'to_string',
  'as_ref', 'as_mut', 'borrow', 'borrow_mut', 'deref', 'deref_mut',
  'eq', 'ne', 'cmp', 'partial_cmp', 'hash', 'fmt', 'next', 'iter',
  'binary',
])


// A snake_case rust METHOD name for a model name — rustVarName, plus a guard
// against shadowing a method the generated code calls on the same struct.
function rustMethodName(name: string): string {
  const ident = rustVarName(name)
  return RUST_METHOD_RESERVED.has(ident) ? ident + '_' : ident
}


function rustVarName(name: string): string {
  let snake = name.replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
  if (/^[0-9]/.test(snake)) {
    snake = '_' + snake
  }
  return RUST_RESERVED.has(snake) ? snake + '_' : snake
}


// The rust library (crate) identifier used in `use <crate>::...` paths,
// e.g. solar_sdk. This is the RUSTCRATE placeholder value.
function crateIdent(model: any): string {
  return `${model.name}_sdk`.toLowerCase().replace(/[^a-z0-9_]/g, '_')
}


// Render a JSON-shaped JS value as rust source constructing the equivalent
// voxgig struct Value (the rust twin of go's formatGoMap).
function formatRustValue(val: any, indent: number = 0): string {
  const pad = '    '.repeat(indent)
  const padInner = '    '.repeat(indent + 1)

  if (val === null || val === undefined) {
    return 'Value::Null'
  }
  if (typeof val === 'string') {
    return `Value::str(${JSON.stringify(val)})`
  }
  if (typeof val === 'number') {
    return `Value::Num(${Number.isInteger(val) ? val + 'f64' : String(val)})`
  }
  if (typeof val === 'boolean') {
    return `Value::Bool(${val})`
  }
  if (Array.isArray(val)) {
    if (val.length === 0) {
      return 'Value::empty_list()'
    }
    const items = val
      .map((v) => padInner + formatRustValue(v, indent + 1))
      .join(',\n')
    return `Value::list(vec![\n${items},\n${pad}])`
  }
  if (typeof val === 'object') {
    const entries = Object.entries(val)
    if (entries.length === 0) {
      return 'Value::empty_map()'
    }
    const items = entries
      .map(
        ([k, v]) =>
          `${padInner}(${JSON.stringify(k)}.to_string(), ${formatRustValue(v, indent + 1)})`
      )
      .join(',\n')
    return `Value::map_of([\n${items},\n${pad}])`
  }
  return `Value::str(${JSON.stringify(String(val))})`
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


function rustRawString(s: string): string {
  let level = 0
  while (s.includes('"' + '#'.repeat(level))) {
    level++
  }
  const hashes = '#'.repeat(level)
  return 'r' + hashes + '"' + s + '"' + hashes
}

// A list's required route and query parameters, as the match it is called with.
function rustListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'Value::Null', INTEGER: 'Value::Num(1.0)', NUMBER: 'Value::Num(1.0)', BOOLEAN: 'Value::Bool(true)', ARRAY: 'Value::empty_list()', OBJECT: 'Value::empty_map()' }) as any)[canonScalarKey(type)] ?? 'Value::str("example")'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `jo(vec![${items.map((it: any) => `(${JSON.stringify(it.name)}, ${lit(it.type)})`).join(', ')}])`
    : 'Value::Noval'
}


// Option pairs as a map of `jo` calls; with an indent, one pair to a line and
// a nested map on its key's line.
function rustOptions(pairs: OptionPairs, indent?: string): string {
  const pair = ([k, v]: [string, any, string?]): string =>
    '(' + JSON.stringify(k) + ', ' + (Array.isArray(v) ? rustOptions(v) : v) + ')'
  if (null == indent) {
    return 'jo(vec![' + pairs.map(pair).join(', ') + '])'
  }
  return 'jo(vec![' + pairs.map((p) => (null == p[2] ? '' : '\n' + indent + '    // ' + p[2]) +
    '\n' + indent + '    ' + pair(p) + ',').join('') + '\n' + indent + '])'
}


// The constructor refuses a templated URL it has no value for, and a client
// without an option the model requires.
function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const env = (name: string) => `Value::str(std::env::var("${envName(model)}_${name}").unwrap_or_default())`
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  const pairs = clientPairs(model, target, LANG, [
    ...(showKey && null != credId ? [[credId, env('APIKEY')] as [string, any]] : []),
    ...(showSecret && null != secretId ? [[secretId, env('SECRET')] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `Value::str(${JSON.stringify('<' + v.name + '>')})`])] as [string, any]]),
  ])
  return `${model.const.Name}SDK::new(` + (0 === pairs.length ? 'Value::Noval' : rustOptions(pairs, '')) +
    ').expect("valid client options")'
}


const THREADS_TEXT = `A client, its entities and each \`Value\` are built on \`Rc\` and
\`RefCell\`, so none of them moves to another thread, and each thread that
calls the API makes a client of its own. Each thread that makes a client holds
one copy of the model's config: the thread builds it with its first client,
its clients share it, and it stays until the thread ends. For a model of 20
entities, in a release build on Linux, one client on one thread raised a
program's resident size by about 2.4 MB: 1 MB of it was the thread's copy of
the config, and the rest the SDK's code, loaded once per program. One client
on each of four threads raised it by about 5.4 MB, four copies of 1 MB, and a
second client on a thread that already had one added about 40 KB. The copy
grows with the model. A program with many threads makes its clients on a few
of them, such as a small pool of workers that each keep one client, rather
than on every thread.
`


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? 'Value::Noval' :
    rustOptions([['entity', [[ent.name, [[key, record]]]]]], '')
  return {
    client: `test_sdk(${seed}, Value::Noval)`,
    arg: null == call ? 'Value::Noval' : 0 === call.length ? 'Value::empty_map()' : rustOptions(call),
    seeded: null != record,
  }
}


export {
  THREADS_TEXT,
  rustListMatch,
  rustMethodName,
  rustRawString,
  clean,
  crateIdent,
  formatRustValue,
  quickClient,
  rustOptions,
  rustVarName,
  testExample,
}
