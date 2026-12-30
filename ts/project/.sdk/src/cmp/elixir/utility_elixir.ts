
import * as Path from 'node:path'

import {
  clone,
  walk,
} from '@voxgig/struct'

import {
  canonKey,
  canonScalarKey,
  canonToType,
  credentialIds,
  envName,
  fact,
  clientPairs,
  requiredItems,
  serverVariableOption,
  mockExample,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG } from './Language_elixir'


// Map a canonical type sentinel ($STRING, $INTEGER, ...) to an idiomatic
// Elixir typespec. Unknown/missing sentinels fall back to `any()` (never
// throws). Thin delegate to the SHARED canonToType 'elixir' column (the
// single source of truth per language — do not keep a local table here);
// kept as an exported function so existing importers keep working.
function elixirType(sentinel: unknown): string {
  return canonToType(sentinel, LANG)
}


function elixirLit(sentinel: unknown, placeholder: string = 'example'): string {
  switch (canonScalarKey(sentinel)) {
    case 'NULL': return 'nil'
    case 'INTEGER':
    case 'NUMBER': return '1'
    case 'BOOLEAN': return 'true'
    case 'ARRAY': return '[]'
    case 'OBJECT': return '%{}'
    default: return elixirString(placeholder)
  }
}


// A list's required route and query parameters, as the match argument after the entity.
function elixirListArgs(entity: any, name: string): string {
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `, ${name}.Helpers.deep(%{${items.map((it: any) => `${elixirString(it.name)} => ${elixirLit(it.type)}`).join(', ')}})`
    : ''
}


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


function formatElixir(obj: any, indent: number = 0): string {
  const pad = '  '.repeat(indent)
  const padInner = '  '.repeat(indent + 1)

  if (obj === null || obj === undefined) {
    return 'nil'
  }

  if (Array.isArray(obj)) {
    if (obj.length === 0) {
      return '[]'
    }
    const items = obj.map(v => padInner + formatElixir(v, indent + 1)).join(',\n')
    return `[\n${items}\n${pad}]`
  }

  if (typeof obj === 'object') {
    const entries = Object.entries(obj)
    if (entries.length === 0) {
      return '%{}'
    }
    const items = entries
      .map(([k, v]) => `${padInner}${elixirString(k)} => ${formatElixir(v, indent + 1)}`)
      .join(',\n')
    return `%{\n${items}\n${pad}}`
  }

  if (typeof obj === 'string') {
    return elixirString(obj)
  }
  if (typeof obj === 'number') {
    return String(obj)
  }
  if (typeof obj === 'boolean') {
    return obj ? 'true' : 'false'
  }

  return elixirString(String(obj))
}


function elixirString(s: string): string {
  return '"' + String(s)
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    // `#` escaped because Elixir INTERPOLATES `\#{...}` inside a double-quoted
    // string. Without this a model value containing `#{` is evaluated as code
    // at compile time rather than emitted as text - which is both a wrong
    // value and an arbitrary-expression hole. Escaping every `#` is simpler to
    // reason about than escaping only `#{`, and `\#` is just `#` in Elixir.
    .replace(/#/g, '\\#')
    .replace(/\n/g, '\\n')
    .replace(/\t/g, '\\t')
    + '"'
}


const MODEL_META = ['index$', 'key$', 'val$']

const CONFIG_DEFAULT: Record<string, any> = {
  active: true,
  req: false,
  reqd: false,
}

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


// Option pairs as an elixir map literal: inline, or with an indent one key
// per line as deep as `depth` nests, a map below inline.
function elixirOptions(pairs: OptionPairs, indent?: string, depth: number = 1): string {
  if (null == indent || depth < 1) {
    return '%{' + pairs.map(([k, v]) =>
      elixirString(k) + ' => ' + (Array.isArray(v) ? elixirOptions(v) : v)).join(', ') + '}'
  }
  return '%{' + pairs.map(([k, v]) => '\n' + indent + '  ' + elixirString(k) + ' => ' +
    (Array.isArray(v) ? elixirOptions(v, indent + '  ', depth - 1) : v)).join(',') + '\n' + indent + '}'
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != credId ? [[credId, `System.get_env("${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != secretId ? [[secretId, `System.get_env("${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `${model.const.Name}.new(${0 === pairs.length ? '' : 'H.deep(' + elixirOptions(pairs) + ')'})`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) => elixirLit(it.type, it.text))
  const seed = null == record ? '' :
    `H.deep(${elixirOptions([['entity', [[ent.name, [[key, record]]]]]], '')})`
  return {
    client: `${model.const.Name}.test(${seed})`,
    arg: `H.deep(${elixirOptions(call ?? [])})`,
    seeded: null != record,
  }
}


export {
  clean,
  formatElixir,
  elixirOptions,
  elixirString,
  elixirType,
  elixirLit,
  elixirListArgs,
  projectPath,
  quickClient,
  quickOptions,
  testExample,
}
