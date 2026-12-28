
import * as Path from 'node:path'


import {
  canonKey,
  canonScalarKey,
  each,
  mockExample,
  opParams,
  opTypeShape,
  envName,
  fact,
  credentialIds,
  clientPairs,
  serverVariableOption,
  templateSafe,
} from '@voxgig/sdkgen'
import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import {
  clone,
  walk,
} from '@voxgig/struct'

import { LANG, jsObject, jsQuote } from './Language_ts'



// The declared canon-type sentinel of a named parameter of an op — looked up
// in the op's `points[].g.params[]` exactly as the typed-model generator
// does. Falls back to the entity field of the same name (used when the op
// has no params and the generated match type is `Partial<Entity>`). Returns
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


function exampleLiteral(type: unknown, placeholder: string): string {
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
    return '[]'
  }
  if ('OBJECT' === key) {
    return '{}'
  }
  if ('NULL' === key) {
    return 'null'
  }
  return jsQuote(placeholder)
}


function exampleValue(entity: any, op: any, paramName: string, placeholder: string): string {
  return exampleLiteral(paramCanonType(entity, op, paramName), placeholder)
}


// A test-mode example: the mock client, seeded with the record its call reads, and what the
// call sends.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) =>
    exampleLiteral(it.type, it.id ? it.text : 'example_' + it.name), 3)
  const seed = null == record ? '' :
    jsObject([['entity', [[ent.name, [[key, jsObject(record)]]]]]], '')
  return {
    client: `${model.const.Name}SDK.test(${seed})`,
    arg: null == call ? '' : jsObject(call),
    seeded: null != record,
  }
}


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
}


function formatJSONSrc(jsonsrc: string) {
  return jsonsrc
    .replace(/([{:\[,])/g, '$1 ')
    .replace(/([}\]])/g, ' $1')
}


function formatJson(obj: any, flags?: { line?: boolean, margin?: number }): string {
  const marginSize = flags?.margin ?? 0
  const marginStr = ' '.repeat(marginSize)

  let json: string

  if (flags?.line) {
    json = JSON.stringify(obj)
      .replace(/([{:\[,])/g, '$1 ')
      .replace(/([}\]])/g, ' $1')
  }
  else {
    json = JSON.stringify(obj, null, 2)
  }

  if (marginSize > 0) {
    json = json.split('\n').map(line => marginStr + line).join('\n')
  }

  return json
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


// A value only a test run reads, as JSON.parse of a JSON string: tsc types
// every key of a literal. The marks generation leaves on the model are dropped.
function parsedJson(value: any): string {
  if (undefined === value) return 'undefined'
  const json = JSON.stringify(value, (key: string, v: any) => MODEL_META.includes(key) ? undefined : v)
  return 'JSON.parse(' + templateSafe(LANG, JSON.stringify(json)) + ')'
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
      [[credId, `process.env.${envName(model)}_APIKEY`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `process.env.${envName(model)}_SECRET`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, `'<${v.name}>'`]),
      'Required: this API\'s server URL is templated on these.'] as [string, any, string]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `new ${model.const.Name}SDK(${0 === pairs.length ? '' : jsObject(pairs, '')})`
}


export {
  clean,
  formatJSONSrc,
  formatJson,
  parsedJson,
  projectPath,
  exampleLiteral,
  exampleValue,
  quickClient,
  quickOptions,
  testExample,
}
