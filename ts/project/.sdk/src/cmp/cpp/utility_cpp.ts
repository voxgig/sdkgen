
import {
  clone,
  walk,
} from '@voxgig/struct'

import {
  canonScalarKey, envName, fact, clientPairs, requiredItems, serverVariableOption, credentialIds,
  exampleValue, mockExample,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG } from './Language_cpp'


const CPP_RESERVED = new Set<string>([
  'alignas', 'alignof', 'and', 'and_eq', 'asm', 'auto', 'bitand', 'bitor',
  'bool', 'break', 'case', 'catch', 'char', 'char16_t', 'char32_t', 'class',
  'compl', 'const', 'constexpr', 'const_cast', 'continue', 'decltype',
  'default', 'delete', 'do', 'double', 'dynamic_cast', 'else', 'enum',
  'explicit', 'export', 'extern', 'false', 'float', 'for', 'friend', 'goto',
  'if', 'inline', 'int', 'long', 'mutable', 'namespace', 'new', 'noexcept',
  'not', 'not_eq', 'nullptr', 'operator', 'or', 'or_eq', 'private',
  'protected', 'public', 'register', 'reinterpret_cast', 'return', 'short',
  'signed', 'sizeof', 'static', 'static_assert', 'static_cast', 'struct',
  'switch', 'template', 'this', 'thread_local', 'throw', 'true', 'try',
  'typedef', 'typeid', 'typename', 'union', 'unsigned', 'using', 'virtual',
  'void', 'volatile', 'wchar_t', 'while', 'xor', 'xor_eq',
])


function cppVarName(name: string): string {
  const snake = String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
  return CPP_RESERVED.has(snake) ? snake + '_' : snake
}


// A generated per-entity test: its file under test/, and the namespace that
// keeps its definitions apart from the other tests of a grouped program.
function cppEntityTest(entity: any, kind: 'entity' | 'direct'): { file: string, suite: string } {
  return {
    file: entity.name + '_' + kind + '_test.cpp',
    suite: cppVarName(entity.name) + '_' + kind + '_test',
  }
}


const LIBRARIES = 'sekreto|plugin|hmaccrypto|minivaultfile'
const NAMESPACES = '(sdk|structlib|' + LIBRARIES + ')'
const GUARDS = '(SDK|SEKRETO|VOXGIG_PLUGIN|VOXGIG_STRUCT)_\\w*HPP'


// The namespace of this SDK's own names, within each namespace every SDK declares.
function ownNamespace(model: any): string {
  return cppVarName(model.name) + '_sdk'
}


// The SDKs of one program would otherwise declare the same names, and the linker would keep one
// of each. The inner namespace is inline, so `sdk::Value` still names the SDK's.
function ownNames(model: any): Record<string, any> {
  const own = ownNamespace(model)
  const guard = cppVarName(model.name).toUpperCase() + '_'
  return {
    ['/namespace ' + NAMESPACES + ' \\{/']:
      (groups: any) => groups['$&'] + '\ninline namespace ' + own + ' {',
    ['/\\} *// namespace ' + NAMESPACES + '\\b/']:
      (groups: any) => '}  // namespace ' + own + '\n' + groups['$&'],
    ['/\\b(' + LIBRARIES + ')::/']:
      (groups: any) => groups['$&'] + own + '::',
    '/\\bvoxgig::structlib\\b/':
      (groups: any) => groups['$&'] + '::' + own,
    ['/#ifndef (?<guard>' + GUARDS + ')\\n#define ' + GUARDS + '\\n/']:
      (groups: any) => '#ifndef ' + guard + groups.guard + '\n#define ' + guard + groups.guard + '\n',
    ['/#endif *// (?<guard>' + GUARDS + ')/']:
      (groups: any) => '#endif  // ' + guard + groups.guard,
  }
}


const MODEL_META = ['index$', 'key$', 'val$']

const CONFIG_DEFAULT: Record<string, any> = {
  active: true,
  req: false,
  reqd: false,
}

// Subtrees carrying user payload rather than schema. An active:true inside an
// OpenAPI example is DATA, not a default, so default-pruning stops at these
// keys and everything below them is passed through untouched.
const PAYLOAD_KEYS = ['default', 'example', 'examples']

function cleanModel(o: any, dropDefaults?: boolean): any {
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


function cppEscape(s: string): string {
  return s.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


// Render a JSON-able config value as a sequence of adjacent C++ string
// literals (compact JSON, chunked so no single literal is unreasonably
// large), parsed at runtime by the vendored struct JSON parser. Byte-stable.
function cppConfigLiterals(value: any): string {
  const json = JSON.stringify(value)
  const escaped = cppEscape(json)
  const CHUNK = 2000
  const parts: string[] = []
  let i = 0
  while (i < escaped.length) {
    let end = Math.min(i + CHUNK, escaped.length)
    // Never split in the middle of a `\x` escape: back off if the chunk would
    // end on an odd run of trailing backslashes (the last escapes the next char).
    if (end < escaped.length) {
      let bs = 0
      let j = end - 1
      while (j >= i && escaped[j] === '\\') { bs++; j-- }
      if (bs % 2 === 1) end--
    }
    parts.push('    "' + escaped.slice(i, end) + '"')
    i = end
  }
  if (parts.length === 0) {
    return '    ""'
  }
  return parts.join('\n')
}

// A list's required route and query parameters, as the match it is called with.
function cppListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'Value(nullptr)', INTEGER: 'Value(1)', NUMBER: 'Value(1)', BOOLEAN: 'Value(true)', ARRAY: 'vlist()', OBJECT: 'vmap()' }) as any)[canonScalarKey(type)] ?? 'Value("example")'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `vmap({${items.map((it: any) => `{"${cppEscape(it.name)}", ${lit(it.type)}}`).join(', ')}})`
    : 'Value::undef()'
}


// An option's value: code as given, or a vmap of its pairs, one a line under an indent.
function cppOptionValue(value: any, indent?: string): string {
  if (!Array.isArray(value)) {
    return value
  }
  const pairs = value.map(([key, val]: [string, any]) =>
    '{"' + cppEscape(key) + '", ' + cppOptionValue(val) + '}')
  return 'vmap({' + (null == indent ? pairs.join(', ') :
    pairs.map((pair: string) => '\n' + indent + '    ' + pair + ',').join('') + '\n' + indent) + '})'
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != credId ? [[credId, 'Value(key ? key : "")'] as [string, any]] : []),
    ...(showSecret && null != secretId ? [[secretId, 'Value(secret ? secret : "")'] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, 'Value("<' + v.name + '>")'])] as [string, any]]),
    ...own,
  ], on)
}


// The client of these options, after the environment variables they read.
function quickClient(model: any, options: OptionPairs, showKey: boolean, showSecret: boolean,
  lines: boolean = false): string {
  const SDK = model.const.Name + 'SDK'
  const [credId, secretId] = credentialIds(model)
  return 0 === options.length ? 'auto client = ' + SDK + '::create();' :
    (showKey && null != credId ? 'const char* key = std::getenv("' + envName(model) + '_APIKEY");\n' : '') +
    (showSecret && null != secretId ? 'const char* secret = std::getenv("' + envName(model) + '_SECRET");\n' : '') +
    'auto client = std::make_shared<' + SDK + '>(vmap({' +
    options.map(([k, v]) => '\n    {"' + cppEscape(k) + '", ' + cppOptionValue(v, lines ? '    ' : undefined) + '},').join('') +
    '\n}));'
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? '' :
    `vmap({\n    {"entity", ${cppOptionValue([[ent.name, [[key, record]]]])}},\n}), Value::undef()`
  return {
    client: `${model.const.Name}SDK::testSDK(${seed})`,
    arg: null == call ? 'Value::undef()' : 0 === call.length ? 'vmap()' : cppOptionValue(call),
    seeded: null != record,
  }
}


export {
  CPP_RESERVED,
  cppEntityTest,
  cppListMatch,
  cleanModel,
  cppConfigLiterals,
  cppEscape,
  cppOptionValue,
  cppVarName,
  ownNames,
  ownNamespace,
  quickClient,
  quickOptions,
  testExample,
}
