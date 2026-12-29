
import * as Path from 'node:path'


import {
  camelify,
  canonKey,
  canonScalarKey,
  each,
  entityListVar,
  envName,
  fact,
  litFor,
  litString,
  mockExample,
  opParams,
  opTypeShape,
  exampleVarName,
  names,
  credentialIds,
  clientPairs,
  serverVariableOption,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT, nom } from '@voxgig/apidef'

import {
  clone,
  walk,
} from '@voxgig/struct'

import { LANG, goAccessor } from './Language_go'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}



// The declared canon-type sentinel of a named parameter of an op — looked up
// in the op's `points[].g.params[]` exactly as the typed-model generator
// does. Falls back to the entity field of the same name (used when the op
// has no params and the request shape mirrors the entity fields). Returns
// undefined when neither is present.
function paramCanonType(entity: any, op: any, paramName: string): unknown {
  const params = op ? each(opParams(op)) : []
  const found = (params as any[]).find((p: any) => p && p.n === paramName)
  if (found) {
    return found.t
  }
  const field = (entity && entity.fields ? each(entity.fields) : [])
    .find((f: any) => f && f.n === paramName) as any
  const opname = Object.keys(entity?.op ?? {}).find((name) => op === entity.op[name]) ?? ''
  return field ? field.t :
    opTypeShape(entity, opname).items.find((it: any) => paramName === it.name)?.type
}


// A type-correct Go example literal for a named match/data parameter of an
// op, derived entirely from the model. INTEGER/NUMBER render as the bare
// number `1`, BOOLEAN as `true`, ARRAY as the empty `[]any{}` and OBJECT as
// the empty `map[string]any{}`, everything else (STRING, unknown, missing)
// as the quoted `placeholder`.
function exampleValue(entity: any, op: any, paramName: string, placeholder: string): string {
  return exampleLiteral(paramCanonType(entity, op, paramName), placeholder)
}


function exampleLiteral(type: any, placeholder: string): string {
  // canonScalarKey, not canonKey: a nullable field's sentinel is the union
  // ['`$ONE`', ['`$NUMBER`','`$NULL`']], which canonKey stringifies into
  // nothing recognizable — so a `number | null` id fell through to the
  // quoted placeholder and the example failed to compile against the type
  // generated from that very sentinel.
  const key = canonScalarKey(type)
  if ('INTEGER' === key || 'NUMBER' === key) {
    return '1'
  }
  if ('BOOLEAN' === key) {
    return 'true'
  }
  if ('ARRAY' === key) {
    return '[]any{}'
  }
  if ('OBJECT' === key) {
    return 'map[string]any{}'
  }
  if ('NULL' === key) {
    return 'nil'
  }
  return formatGoString(placeholder)
}


function goVarName(name: string): string {
  const pascal = camelify(name)
  return exampleVarName(pascal.charAt(0).toLowerCase() + pascal.slice(1), LANG)
}


type GoEntry = [key: string, value: string]


// Where gofmt's exprList ends its columns: at a longer key whose length is this
// far from the mean of those before it.
const SMALL_KEY = 40
const FAR_KEY = 2.5


// The entries of a literal, a line each, in columns as gofmt puts them. A value of
// several lines stands alone.
function goEntries(entries: GoEntry[], pad: string): string {
  const runs: GoEntry[][] = []
  let last = 0
  let sum = 0

  for (const entry of entries) {
    const size = entry[1].includes('\n') ? 0 : Buffer.byteLength(entry[0])
    const run = runs[runs.length - 1]
    const near = () => {
      const ratio = size / Math.exp(sum / run.length)
      return 1 < FAR_KEY * ratio && ratio < FAR_KEY
    }
    if (0 < last && 0 < size && ((last <= SMALL_KEY && size <= SMALL_KEY) || near())) {
      run.push(entry)
    }
    else {
      runs.push([entry])
      sum = 0
    }
    sum += 0 < size ? Math.log(size) : 0
    last = size
  }

  return runs.map((run) => {
    const width = Math.max(...run.map(([key]) => [...key].length))
    return run.map(([key, value]) =>
      `${pad}${key}: ${' '.repeat(width - [...key].length)}${value},\n`).join('')
  }).join('')
}


function goMap(entries: GoEntry[], indent: number = 0): string {
  const pad = '\t'.repeat(indent)
  return 0 === entries.length ? 'map[string]any{}' :
    `map[string]any{\n${goEntries(entries, pad + '\t')}${pad}}`
}


function formatGoMap(obj: any, indent: number = 0): string {
  if (obj == null) {
    return 'nil'
  }

  const pad = '\t'.repeat(indent)
  const padInner = '\t'.repeat(indent + 1)

  if (Array.isArray(obj)) {
    if (obj.length === 0) {
      return '[]any{}'
    }
    const items = obj.map(v => padInner + formatGoValue(v, indent + 1)).join(',\n')
    return `[]any{\n${items},\n${pad}}`
  }

  if (typeof obj === 'object') {
    return goMap(Object.entries(obj)
      .map(([k, v]): GoEntry => [formatGoString(k), formatGoValue(v, indent + 1)]), indent)
  }

  return formatGoValue(obj, indent)
}


function formatGoString(value: string): string {
  return JSON.stringify(value).replace(/\uFEFF/g, '\\ufeff')
}


function formatGoValue(val: any, indent: number = 0): string {
  if (val === null || val === undefined) {
    return 'nil'
  }
  if (typeof val === 'string') {
    return formatGoString(val)
  }
  if (typeof val === 'number') {
    if (Number.isInteger(val)) {
      return String(val)
    }
    return String(val)
  }
  if (typeof val === 'boolean') {
    return val ? 'true' : 'false'
  }
  if (Array.isArray(val)) {
    return formatGoMap(val, indent)
  }
  if (typeof val === 'object') {
    return formatGoMap(val, indent)
  }
  return String(val)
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



function goFeatureName(feat: any): string {
  if (null == feat.Name) {
    names(feat, feat.name)
  }
  return feat.Name
}


// With an indent, one key per line, as deep as `depth` nests.
function goObject(pairs: OptionPairs, indent?: string, step: string = '    ',
  depth: number = Infinity): string {
  if (null == indent || depth < 1) {
    return 'map[string]any{' + pairs.map(([k, v]) => litString(LANG, k) + ': ' +
      (Array.isArray(v) ? goObject(v) : v)).join(', ') + '}'
  }
  const inner = indent + step
  return 'map[string]any{' + pairs.map(([k, v]) => '\n' + inner + litString(LANG, k) + ': ' +
    (Array.isArray(v) ? goObject(v, inner, step, depth - 1) : v) + ',').join('') + '\n' + indent + '}'
}


function goOptionRef(path: string): string {
  return 'options' + path.split('.').map((k) => '[' + litString(LANG, k) + ']').join('')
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
      [[credId, `os.Getenv("${envName(model)}_APIKEY")`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `os.Getenv("${envName(model)}_SECRET")`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `"<${v.name}>"`])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean, indent: string): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return 0 === pairs.length ? 'sdk.New()' :
    `sdk.New${model.const.Name}SDK(${goObject(pairs, indent)})`
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) => litFor(LANG, it.type, it.text))
  const seed = null == record ? '' : goObject([['entity', [[ent.name, [[key, record]]]]]], '', '    ', 1)
  return {
    client: null == record ? 'sdk.Test()' : `sdk.TestSDK(${seed}, nil)`,
    arg: null == call ? 'nil' : goObject(call),
    seeded: null != record,
  }
}


// The call of a test-mode example, and what it prints: a list answers an entity per record.
function testCall(ent: any, op: string, arg: string): string {
  const one = goVarName(ent.name)
  const isList = 'list' === op
  const name = isList ? entityListVar(one, LANG) : one
  return `${name}, err := client.${goAccessor(nom(ent, 'Name'))}(nil).${op.charAt(0).toUpperCase() + op.slice(1)}(
    ${arg}, nil,
)
if err != nil {
    panic(err)
}
` + (isList ? `// A []any of entities, one per mock record.
for _, item := range ${name}.([]any) {
    fmt.Println(item.(sdk.Entity).Data())
}` : `fmt.Println(${name}.(sdk.Entity).Data()) // the entity's mock record`)
}


export {
  goFeatureName,
  clean,
  exampleLiteral,
  exampleValue,
  formatGoMap,
  formatGoString,
  formatGoValue,
  goEntries,
  goMap,
  goObject,
  goOptionRef,
  goVarName,
  projectPath,
  quickClient,
  quickOptions,
  testCall,
  testExample,
}

export type { GoEntry }
