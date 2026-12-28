
import * as Path from 'node:path'

import {
  clone,
  walk,
} from '@voxgig/struct'

import {
  canonScalarKey,
  credentialIds,
  envName,
  fact,
  clientPairs,
  requiredItems,
  serverVariableOption,
  exampleValue,
  mockExample,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG, jvmStringChunks } from './Language_clojure'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


// Estimated bytecode, from what the Clojure compiler emits: a string or a
// boolean is a constant load, a number a static field set in the class
// initializer as well, a call a var load and an invoke, and each argument
// past the twentieth, or in a segment list, an array store.
const CLJ_CALL = 14
const CLJ_ARG = 5
const CLJ_PART = 32

// Half of the JVM's 64 KB limit on one method's bytecode.
const CLJ_FN_BUDGET = 32 * 1024

type CljForm = { cost: number, text: (indent: number) => string }
type CljUnit = { forms: CljForm[], cost: number }


function cljLeaf(text: string, cost: number): CljForm {
  return { cost, text: () => text }
}


function cljUnit(forms: CljForm[]): CljUnit {
  return { forms, cost: forms.reduce((sum, form) => sum + form.cost, 0) }
}


function cljCall(op: string, units: CljUnit[]): CljForm {
  const args = units.reduce((n, unit) => n + unit.forms.length, 0)
  return {
    cost: CLJ_CALL + units.reduce((sum, unit) => sum + unit.cost, 0) +
      CLJ_ARG * Math.max(0, args - 20),
    text: (indent: number) => {
      if (0 === units.length) {
        return `(${op})`
      }
      const pad = '  '.repeat(indent + 1)
      return `(${op}\n` + units.map((unit) =>
        pad + unit.forms.map((form) => form.text(indent + 1)).join(' ')).join('\n') + ')'
    },
  }
}


// Past the budget, the arguments go in order into lists, each the body of a
// function of its own, and `op` is applied to their concatenation.
function cljFit(op: string, units: CljUnit[], parts: string[] | undefined, budget: number): CljForm {
  const whole = cljCall(op, units)
  if (null == parts || whole.cost <= budget) {
    return whole
  }

  const segments: CljUnit[][] = [[]]
  let cost = CLJ_CALL
  for (const unit of units) {
    const add = unit.cost + CLJ_ARG * unit.forms.length
    if (0 < segments[segments.length - 1].length && budget < cost + add) {
      segments.push([])
      cost = CLJ_CALL
    }
    segments[segments.length - 1].push(unit)
    cost += add
  }
  // Only where the calls cost less than what they replace, so a split ends.
  if (whole.cost <= 2 * CLJ_CALL + CLJ_ARG + segments.length * (CLJ_PART + CLJ_ARG)) {
    return whole
  }

  const defined: string[] = parts
  const calls = segments.map((segment) => {
    const name = 'config-part-' + (defined.length + 1)
    defined.push(`(defn- ${name} []\n  ${cljCall('list', segment).text(1)})`)
    return cljUnit([cljLeaf(`(${name})`, CLJ_PART)])
  })
  const joined = cljFit('concat', calls, defined, budget)
  return {
    cost: CLJ_CALL + CLJ_ARG + joined.cost,
    text: (indent: number) => `(apply ${op} ${joined.text(indent)})`,
  }
}


function cljForm(val: any, parts: string[] | undefined, budget: number): CljForm {
  if (val === null || val === undefined) {
    return cljLeaf('nil', 1)
  }
  if (typeof val === 'string') {
    return cljLeaf(cljString(val), 3)
  }
  if (typeof val === 'number') {
    return cljLeaf(Number.isFinite(val) ? String(val) : '0', 12)
  }
  if (typeof val === 'boolean') {
    return cljLeaf(val ? 'true' : 'false', 3)
  }
  if (Array.isArray(val)) {
    return cljFit('vs/jt', val.map((v) => cljUnit([cljForm(v, parts, budget)])), parts, budget)
  }
  if (typeof val === 'object') {
    return cljFit('vs/jm', Object.keys(val).sort().map((k) =>
      cljUnit([cljLeaf(cljString(k), 3), cljForm(val[k], parts, budget)])), parts, budget)
  }
  return cljLeaf('nil', 1)
}


// Clojure compiles each function to a method, which holds at most 64 KB of
// bytecode. Given `parts`, a literal past the budget is built by functions
// appended to `parts` in the order they must be defined.
function formatCljValue(val: any, indent: number = 0, parts?: string[],
  budget: number = CLJ_FN_BUDGET): string {
  return cljForm(val, parts, budget).text(indent)
}


function cljString(s: string): string {
  return '"' + String(s)
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/\n/g, '\\n')
    .replace(/\t/g, '\\t')
    .replace(/\r/g, '\\r') + '"'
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


function cljStringChunks(json: string, maxBytes?: number): string[] {
  return jvmStringChunks(json, maxBytes)
}


// A list's required route and query parameters, as the match it is called with.
function cljListMatch(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'nil', INTEGER: '1', NUMBER: '1', BOOLEAN: 'true', ARRAY: '(vs/jt)', OBJECT: '(vs/jm)' }) as any)[canonScalarKey(type)] ?? '"example"'
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `(vs/jm ${items.map((it: any) => `${cljString(it.name)} ${lit(it.type)}`).join(' ')})`
    : 'nil'
}


// Option pairs as a struct map; given the column of its keys, one pair a line as
// deep as `depth` nests, and a map below inline.
function cljOptions(pairs: OptionPairs, indent?: string, depth: number = 1): string {
  const pair = ([k, v]: [string, any, string?]): string => JSON.stringify(k) +
    (!Array.isArray(v) ? ' ' + v : null == indent || depth < 2 ? ' ' + cljOptions(v) :
      '\n' + indent + cljOptions(v, indent + '       ', depth - 1))
  return '(vs/jm ' + pairs.map(pair).join(null == indent ? ' ' : '\n' + indent) + ')'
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
      [[credId, `(System/getenv "${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `(System/getenv "${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return 0 === pairs.length ? '(api/make-sdk nil)' : `(api/make-sdk ${cljOptions(pairs)})`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op,
    (it) => exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? 'nil' : cljOptions([['entity', [[ent.name, [[key, record]]]]]])
  return {
    client: `(api/test-sdk ${seed} nil)`,
    arg: null == call ? 'nil' : 0 === call.length ? '(vs/jm)' : cljOptions(call),
    seeded: null != record,
  }
}


export {
  cljListMatch,
  cljOptions,
  cljStringChunks,
  clean,
  formatCljValue,
  cljString,
  projectPath,
  quickClient,
  quickOptions,
  testExample,
}
