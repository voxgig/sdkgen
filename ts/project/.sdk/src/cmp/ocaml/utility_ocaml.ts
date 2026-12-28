
import {
  clone,
  walk,
} from '@voxgig/struct'

import { sdkName, canonScalarKey, credentialIds, requiredItems, envName, fact, clientPairs, serverVariableOption, exampleValue, mockExample } from '@voxgig/sdkgen'
import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG } from './Language_ocaml'


// OCaml keywords that are illegal as a lowercase identifier. sdkgen's shared
// safeVarName has no ocaml entry, so the guard lives here.
const OCAML_RESERVED = new Set<string>([
  'and', 'as', 'assert', 'asr', 'begin', 'class', 'constraint', 'do', 'done',
  'downto', 'else', 'end', 'exception', 'external', 'false', 'for', 'fun',
  'function', 'functor', 'if', 'in', 'include', 'inherit', 'initializer',
  'land', 'lazy', 'let', 'lor', 'lsl', 'lsr', 'lxor', 'match', 'method', 'mod',
  'module', 'mutable', 'new', 'nonrec', 'object', 'of', 'open', 'or', 'private',
  'rec', 'sig', 'struct', 'then', 'to', 'true', 'try', 'type', 'val', 'virtual',
  'when', 'while', 'with',
])


function ocamlVarName(name: string): string {
  let snake = String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
  if ('' === snake || !/^[a-z_]/.test(snake)) {
    snake = '_' + snake
  }
  return OCAML_RESERVED.has(snake) ? snake + '_' : snake
}


function entityModule(name: string): string {
  return 'sdk_entity_' + ocamlVarName(name)
}


// The entity_obj field holding an operation's closure.
function ocamlOpField(opname: string): string {
  return 'e_' + opname
}


// Escape a JS string as an OCaml string literal body (byte string). OCaml
// accepts `\\`, `\"`, `\n`, `\r`, `\t` and decimal `\ddd` escapes; other bytes
// (incl. UTF-8) pass through literally.
function ocamlString(s: string): string {
  let out = ''
  for (let i = 0; i < s.length; i++) {
    const c = s[i]
    const code = s.charCodeAt(i)
    if ('\\' === c) out += '\\\\'
    else if ('"' === c) out += '\\"'
    else if ('\n' === c) out += '\\n'
    else if ('\r' === c) out += '\\r'
    else if ('\t' === c) out += '\\t'
    else if (code < 0x20) out += '\\' + String(code).padStart(3, '0')
    else out += c
  }
  return out
}


// Render a JSON-shaped JS value as OCaml source constructing the equivalent
// voxgig struct `value` (the OCaml twin of go's formatGoMap). Uses the
// sdk_helpers `jo`/`ja` builders.
function formatOcamlValue(val: any, indent: number = 0): string {
  const pad = '  '.repeat(indent)
  const padInner = '  '.repeat(indent + 1)

  if (null === val || undefined === val) {
    return 'Null'
  }
  if ('string' === typeof val) {
    return `(Str "${ocamlString(val)}")`
  }
  if ('number' === typeof val) {
    const n = Number.isInteger(val) ? val + '.' : String(val)
    return `(Num (${n}))`
  }
  if ('boolean' === typeof val) {
    return `(Bool ${val})`
  }
  if (Array.isArray(val)) {
    if (0 === val.length) {
      return '(empty_list ())'
    }
    const items = val
      .map((v) => padInner + formatOcamlValue(v, indent + 1))
      .join(';\n')
    return `(ja [\n${items} ])`
  }
  if ('object' === typeof val) {
    const entries = Object.entries(val)
    if (0 === entries.length) {
      return '(empty_map ())'
    }
    const items = entries
      .map(
        ([k, v]) =>
          `${padInner}("${ocamlString(k)}", ${formatOcamlValue(v, indent + 1)})`
      )
      .join(';\n')
    return `(jo [\n${items} ])`
  }
  return `(Str "${ocamlString(String(val))}")`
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
function ocamlListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'Null', INTEGER: '(Num 1.)', NUMBER: '(Num 1.)', BOOLEAN: '(Bool true)', ARRAY: '(empty_list ())', OBJECT: '(empty_map ())' }) as any)[canonScalarKey(type)] ?? '(Str "example")'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `(jo [${items.map((it: any) => `("${ocamlString(it.name)}", ${lit(it.type)})`).join('; ')}])`
    : '(empty_map ())'
}


// Option pairs as a `jo` map; with an indent, one pair to a line as deep as
// `depth` nests, and a map below on its key's line.
function ocamlOptions(pairs: OptionPairs, indent?: string, depth: number = 1): string {
  const pair = ([k, v]: [string, any, string?]): string => '("' + ocamlString(k) + '", ' +
    (Array.isArray(v) ? ocamlOptions(v, depth < 2 ? undefined : indent + '    ', depth - 1) : v) + ')'
  if (null == indent) {
    return 'jo [' + pairs.map(pair).join('; ') + ']'
  }
  return 'jo [' + pairs.map((p) => (null == p[2] ? '' : '\n' + indent + '    (* ' + p[2] + ' *)') +
    '\n' + indent + '    ' + pair(p) + ';').join('') + '\n' + indent + ']'
}


// Sys.getenv raises Not_found where the variable is unset, before any client is made.
function ocamlEnv(name: string): string {
  return `Str (Option.value (Sys.getenv_opt "${name}") ~default:"")`
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const env = (name: string) => ocamlEnv(envName(model) + '_' + name)
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != credId ? [[credId, env('APIKEY')] as [string, any]] : []),
    ...(showSecret && null != secretId ? [[secretId, env('SECRET')] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `Str "<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return 0 === pairs.length ? 'Sdk_client.make0 ()' : 'Sdk_client.make (' + ocamlOptions(pairs) + ')'
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  return {
    client: null == record ? 'Sdk_client.test ()' :
      `Sdk_client.test_with (${ocamlOptions([['entity', [[ent.name, [[key, record]]]]]], '  ')}) Noval`,
    arg: null == call || 0 === call.length ? '(empty_map ())' : `(${ocamlOptions(call)})`,
    seeded: null != record,
  }
}


export {
  clean,
  entityModule,
  formatOcamlValue,
  ocamlEnv,
  ocamlListMatch,
  ocamlOpField,
  ocamlOptions,
  ocamlString,
  ocamlVarName,
  quickClient,
  quickOptions,
  testExample,
}
