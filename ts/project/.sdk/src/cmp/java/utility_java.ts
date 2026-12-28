
import * as Path from 'node:path'


import {
  camelify,
  credentialIds,
  exampleValue,
  requiredItems,
  fact,
  envName,
  clientPairs,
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

import { LANG, javaMapItems, javaMapOf, jvmStringChunks } from './Language_java'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


// The Java package root, from the project's origin and name. Each runtime piece
// lives under it: <pkg>.core, <pkg>.utility, <pkg>.utility.struct,
// <pkg>.feature, <pkg>.entity, <pkg>.sdktest.
function javaPackage(model: any): string {
  const word = (s: any) => String(s ?? '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
  return word(String(model.origin || 'voxgig-sdk').replace(/-sdk$/, '')) + '.' + word(model.name) + 'sdk'
}


const JAVA_KEYWORDS = new Set([
  'abstract', 'assert', 'boolean', 'break', 'byte', 'case', 'catch', 'char',
  'class', 'const', 'continue', 'default', 'do', 'double', 'else', 'enum',
  'extends', 'final', 'finally', 'float', 'for', 'goto', 'if', 'implements',
  'import', 'instanceof', 'int', 'interface', 'long', 'native', 'new',
  'package', 'private', 'protected', 'public', 'return', 'short', 'static',
  'strictfp', 'super', 'switch', 'synchronized', 'this', 'throw', 'throws',
  'transient', 'try', 'void', 'volatile', 'while',
  'true', 'false', 'null', 'var', 'record', 'yield',
])


function javaVarName(name: string): string {
  const pascal = camelify(name)
  const out = pascal.charAt(0).toLowerCase() + pascal.slice(1)
  return JAVA_KEYWORDS.has(out) ? out + '_' : out
}


const MODEL_META = ['index$', 'key$', 'val$']

const CONFIG_DEFAULT: Record<string, any> = {
  active: true,
  req: false,
  reqd: false,
}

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


// Java source that rebuilds the JSON of a value in the StringBuilder
// `bufname`, one append per chunk, for utility/Json.java to parse.
function jsonAppendLines(value: any, bufname: string): string {
  return jvmStringChunks(JSON.stringify(value))
    .map((chunk) => `    ${bufname}.append(${stringLiteral(LANG, chunk)});\n`)
    .join('')
}

// javaMapItems leaves a null-only member out of Map.of, which rejects a null.
function javaLit(type: any, placeholder: string = 'example'): string {
  return exampleValue(LANG.call!.grammar, type, placeholder)
}


// A list's required parameters as its match.
function javaListMatch(entity: any): string {
  const items = javaMapItems(requiredItems(entity, 'list'))
  return 0 < items.length
    ? javaMapOf(items.map((it: any) => `${JSON.stringify(it.name)}, ${javaLit(it.type)}`))
    : 'null'
}


// A put per option on the map `on`, each at its record's path. A block is one
// Map.of where `inline` says so, else a map declared before its own puts.
function javaOptionPuts(pairs: OptionPairs, on: string, taken: string[],
  inline: (block: OptionPairs) => boolean = () => false): string {
  return pairs.map(([key, value]) => {
    if (!Array.isArray(value) || inline(value)) {
      return on + '.put(' + JSON.stringify(key) + ', ' +
        (Array.isArray(value) ? javaOptionMap(value) : value) + ');\n'
    }
    let name = javaVarName(key)
    for (let n = 2; taken.includes(name); n++) {
      name = javaVarName(key) + n
    }
    taken.push(name)
    return 'Map<String, Object> ' + name + ' = new java.util.LinkedHashMap<>();\n' +
      javaOptionPuts(value, name, taken, inline) +
      on + '.put(' + JSON.stringify(key) + ', ' + name + ');\n'
  }).join('')
}


function javaOptionMap(pairs: OptionPairs): string {
  return javaMapOf(pairs.map(([key, value]) =>
    JSON.stringify(key) + ', ' + (Array.isArray(value) ? javaOptionMap(value) : value)))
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
      [[credId, `System.getenv("${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `System.getenv("${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, options: OptionPairs, taken: string[] = []): string {
  const SDK = model.const.Name + 'SDK'
  return 0 === options.length ? `${SDK} client = new ${SDK}();\n` :
    'Map<String, Object> options = new java.util.LinkedHashMap<>();\n' +
    javaOptionPuts(options, 'options', ['options', 'client', ...taken]) +
    `${SDK} client = new ${SDK}(options);\n`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) =>
    'NULL' === canonScalarKey(it.type) ? null : javaLit(it.type, it.text))
  const seed = null == record ? 'null' :
    `Map.of(\n    "entity", ${javaOptionMap([[ent.name, [[key, record]]]])})`
  return {
    client: `${model.const.Name}SDK.testSDK(${seed}, null)`,
    arg: null == call ? 'null' : javaOptionMap(call),
    seeded: null != record,
  }
}


export {
  javaLit,
  javaListMatch,
  javaOptionMap,
  javaOptionPuts,
  quickClient,
  quickOptions,
  cleanModel,
  javaPackage,
  javaVarName,
  jsonAppendLines,
  projectPath,
  testExample,
}
