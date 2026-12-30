
import * as Path from 'node:path'


import {
  camelify,
  credentialIds,
  envName,
  exampleValue,
  fact,
  clientPairs,
  requiredItems,
  serverVariableOption,
  stringLiteral,
  canonScalarKey,
  mockExample,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import {
  clone,
  walk,
} from '@voxgig/struct'

import { LANG, javaMapItems, javaMapOf, jvmStringChunks } from './Language_scala'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


function scalaPackage(model: any): string {
  const word = (s: any) => String(s ?? '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
  return word(String(model.origin || 'voxgig-sdk').replace(/-sdk$/, '')) + '.' + word(model.name) + 'sdk'
}


const SCALA_KEYWORDS = new Set([
  'abstract', 'case', 'catch', 'class', 'def', 'do', 'else', 'enum', 'export',
  'extends', 'false', 'final', 'finally', 'for', 'forSome', 'given', 'if',
  'implicit', 'import', 'lazy', 'match', 'new', 'null', 'object', 'override',
  'package', 'private', 'protected', 'return', 'sealed', 'super', 'then',
  'this', 'throw', 'trait', 'true', 'try', 'type', 'val', 'var', 'while',
  'with', 'yield',
])


function scalaVarName(name: string): string {
  const pascal = camelify(name)
  const out = pascal.charAt(0).toLowerCase() + pascal.slice(1)
  return SCALA_KEYWORDS.has(out) ? out + '_' : out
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


// Scala source that rebuilds the JSON of a value in the StringBuilder
// `bufname`, one append per chunk, for utility/Json.java to parse.
function jsonAppendLines(value: any, bufname: string): string {
  return jvmStringChunks(JSON.stringify(value))
    .map((chunk) => `    ${bufname}.append(${stringLiteral(LANG, chunk)})\n`)
    .join('')
}

// javaMapItems leaves a null-only member out of Map.of, which rejects a null.
function scalaLit(type: any, placeholder: string = 'example'): string {
  return exampleValue(LANG.call!.grammar, type, placeholder)
}


// A list's required parameters as its match.
function scalaListMatch(entity: any): string {
  const items = javaMapItems(requiredItems(entity, 'list'))
  return 0 < items.length
    ? javaMapOf(items.map((it: any) => `${JSON.stringify(it.name)}, ${scalaLit(it.type)}`), 'java.util.')
    : 'null'
}


// A put per option on the map `on`, each at its record's path. A block is one
// java.util.Map.of where `inline` says so, else a map declared before its own puts.
function scalaOptionPuts(pairs: OptionPairs, on: string, taken: string[],
  inline: (block: OptionPairs) => boolean = () => false): string {
  return pairs.map(([key, value]) => {
    if (!Array.isArray(value) || inline(value)) {
      return on + '.put(' + JSON.stringify(key) + ', ' +
        (Array.isArray(value) ? scalaOptionMap(value) : value) + ')\n'
    }
    let name = scalaVarName(key)
    for (let n = 2; taken.includes(name); n++) {
      name = scalaVarName(key) + n
    }
    taken.push(name)
    return 'val ' + name + ' = new java.util.LinkedHashMap[String, Object]()\n' +
      scalaOptionPuts(value, name, taken, inline) +
      on + '.put(' + JSON.stringify(key) + ', ' + name + ')\n'
  }).join('')
}


function scalaOptionMap(pairs: OptionPairs): string {
  return javaMapOf(pairs.map(([key, value]) =>
    JSON.stringify(key) + ', ' + (Array.isArray(value) ? scalaOptionMap(value) : value)), 'java.util.')
}


// The options of a client a document creates, each at its path: the credential
// where shown, each server variable with no default, an example's `own`, and
// those the model requires, a feature's where `on` names it.
function quickOptions(model: any, target: any, showKey: boolean, showSecret: boolean,
  own: [string, any][] = [], on: string[] = []): OptionPairs {
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [first, second] = credentialIds(model)
  return clientPairs(model, target, LANG, [
    ...(showKey && null != first ?
      [[first, `System.getenv("${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != second ?
      [[second, `System.getenv("${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, options: OptionPairs, taken: string[] = []): string {
  const SDK = model.const.Name + 'SDK'
  return 0 === options.length ? `val client = new ${SDK}()` :
    'val options = new java.util.LinkedHashMap[String, Object]()\n' +
    scalaOptionPuts(options, 'options', ['options', 'client', ...taken]) +
    `val client = new ${SDK}(options)`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) =>
    'NULL' === canonScalarKey(it.type) ? null : scalaLit(it.type, it.text))
  const seed = null == record ? 'null' :
    `java.util.Map.of(\n    "entity", ${scalaOptionMap([[ent.name, [[key, record]]]])})`
  return {
    client: `${model.const.Name}SDK.testSDK(${seed}, null)`,
    arg: null == call ? 'null' : scalaOptionMap(call),
    seeded: null != record,
  }
}


export {
  quickClient,
  quickOptions,
  scalaOptionMap,
  scalaOptionPuts,
  scalaLit,
  scalaListMatch,
  cleanModel,
  jsonAppendLines,
  projectPath,
  scalaPackage,
  scalaVarName,
  testExample,
}
