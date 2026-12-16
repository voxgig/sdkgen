
import * as Path from 'node:path'


import {
  camelify,
  canonScalarKey,
  requiredItems,
  stringLiteral,
} from '@voxgig/sdkgen'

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


export {
  kotlinString,
  kotlinListMatch,
  cleanModel,
  kotlinPackage,
  kotlinVarName,
  jsonAppendLines,
  projectPath,
}
