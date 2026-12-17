
import * as Path from 'node:path'


import {
  camelify,
  canonScalarKey,
  envName,
  fact,
  optionPairs,
  requiredItems,
  serverVariableOption,
  stringLiteral,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import {
  clone,
  walk,
} from '@voxgig/struct'

import { LANG, jvmStringChunks } from './Language_kotlin'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


// The Kotlin package root, from the project's origin and name. Each runtime piece
// lives under it: <pkg>.core, <pkg>.utility, <pkg>.utility.struct,
// <pkg>.feature, <pkg>.entity, <pkg>.sdktest.
function kotlinPackage(model: any): string {
  const word = (s: any) => String(s ?? '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
  return word(String(model.origin || 'voxgig-sdk').replace(/-sdk$/, '')) + '.' + word(model.name) + 'sdk'
}


const KOTLIN_KEYWORDS = new Set([
  'as', 'break', 'class', 'continue', 'do', 'else', 'false', 'for', 'fun',
  'if', 'in', 'interface', 'is', 'null', 'object', 'package', 'return',
  'super', 'this', 'throw', 'true', 'try', 'typealias', 'typeof', 'val',
  'var', 'when', 'while',
])


function kotlinVarName(name: string): string {
  const pascal = camelify(name)
  const out = pascal.charAt(0).toLowerCase() + pascal.slice(1)
  return KOTLIN_KEYWORDS.has(out) ? out + '_' : out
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


// Kotlin source that rebuilds the JSON of a value in the StringBuilder
// `bufname`, one append per chunk, for utility/Json.kt to parse.
function jsonAppendLines(value: any, bufname: string): string {
  return jvmStringChunks(JSON.stringify(value))
    .map((chunk) => `    ${bufname}.append(${stringLiteral(LANG, chunk)})\n`)
    .join('')
}

// A list's required route and query parameters, as the match it is called with.
// A Kotlin string literal, whose `$` would start a template.
function kotlinString(s: string): string {
  return JSON.stringify(s).replace(/\$/g, '\\$')
}


function kotlinListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'null', INTEGER: '1L', NUMBER: '1.0', BOOLEAN: 'true', ARRAY: 'listOf<Any?>()', OBJECT: 'mapOf<String, Any?>()' }) as any)[canonScalarKey(type)] ?? '"example"'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `mutableMapOf<String, Any?>(${items.map((it: any) => `${kotlinString(it.name)} to ${lit(it.type)}`).join(', ')})`
    : 'null'
}


// Options as a map literal, each at its record's path. A block is a map of its
// own pairs opened with `nest`; `lines` puts each top-level option on a line.
function kotlinOptions(pairs: OptionPairs, nest: string, lines = false): string {
  const value = (v: any): string => Array.isArray(v) ? nest + items(v).join(', ') + ')' : v
  const items = (block: OptionPairs): string[] =>
    block.map(([key, v]) => kotlinString(key) + ' to ' + value(v))
  return 'mutableMapOf<String, Any?>(' + (lines ?
    items(pairs).map((item) => '\n    ' + item + ',').join('') + '\n)' :
    items(pairs).join(', ') + ')')
}


const SLOT_ORDER = ['key', 'token', 'user', 'id', 'pass', 'secret']

// The options the primary scheme binds, its first slot's first.
function credentialIds(model: any): string[] {
  const slot: Record<string, string> = fact(model.main[KIT], 'auth').slot ?? {}
  return Object.keys(slot).sort((a, b) => SLOT_ORDER.indexOf(a) - SLOT_ORDER.indexOf(b))
    .map((name) => slot[name])
}


// The options a quick start's client is given: its credential read from the
// environment where the start shows one, and each server variable the URL has
// no default for.
function quickOptions(model: any, showKey: boolean, showSecret: boolean): OptionPairs {
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const [first, second] = credentialIds(model)
  return optionPairs(model, [
    ...(showKey && null != first ?
      [[first, `System.getenv("${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != second ?
      [[second, `System.getenv("${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
  ])
}


function quickClient(model: any, options: OptionPairs): string {
  const SDK = model.const.Name + 'SDK'
  return 0 === options.length ? `${SDK}()` :
    `${SDK}(${kotlinOptions(options, 'mutableMapOf<String, Any?>(', true)})`
}


export {
  credentialIds,
  kotlinOptions,
  quickClient,
  quickOptions,
  kotlinString,
  kotlinListMatch,
  cleanModel,
  kotlinPackage,
  kotlinVarName,
  jsonAppendLines,
  projectPath,
}
