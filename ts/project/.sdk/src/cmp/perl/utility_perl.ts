
import * as Path from 'node:path'

import {
  clone,
  walk,
} from '@voxgig/struct'

import {
  targetFeatures, canonScalarKey, requiredItems, envName, exampleValue, fact, credentialIds,
  mockExample, clientPairs, serverVariableOption,
} from '@voxgig/sdkgen'

import type { OptionPairs } from '@voxgig/sdkgen'

import { KIT } from '@voxgig/apidef'

import { LANG } from './Language_perl'


function projectPath(suffix?: string): string {
  return Path.normalize(Path.join(__dirname, '../../..', suffix ?? ''))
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


// A Perl SINGLE-quoted string literal. Single quotes do not interpolate, so a
// spec-derived value containing $foo or @foo survives verbatim; only the
// backslash and the quote itself need escaping. A double-quoted literal (what
// JSON.stringify emits) would interpolate them.
function perlStringLiteral(val: string): string {
  return "'" + String(val).replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


// The secrets plugin needs builtin::is_bool, from perl 5.36.
function minPerl(model: any, target: any): string {
  return null != (targetFeatures(model, target) as any).secrets ? '5.036' : '5.018'
}


function perlVersionLabel(version: string): string {
  const [major, minor] = version.split('.')
  return major + '.' + Number(minor.slice(0, 3))
}

function perlListArgs(entity: any): string {
  const lit = (type: any): string =>
    (({ NULL: 'undef', INTEGER: '1', NUMBER: '1', BOOLEAN: '1', ARRAY: '[]', OBJECT: '{}' }) as any)[canonScalarKey(type)] ?? "'example'"
  const items = requiredItems(entity, 'list')
  return 0 < items.length
    ? `({ ${items.map((it: any) => `${perlStringLiteral(it.name)} => ${lit(it.type)}`).join(', ')} })`
    : ''
}


// Inline without an indent; with one, each key on a line of its own after its note.
function perlObject(pairs: OptionPairs, indent?: string, step: string = '    '): string {
  if (null == indent) {
    return '{ ' + pairs.map(([k, v]) =>
      perlStringLiteral(k) + ' => ' + (Array.isArray(v) ? perlObject(v) : v)).join(', ') + ' }'
  }
  const inner = indent + step
  return '{' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '# ' + note) +
    '\n' + inner + perlStringLiteral(k) + ' => ' + (Array.isArray(v) ? perlObject(v, inner, step) : v) + ',')
    .join('') + '\n' + indent + '}'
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
      [[credId, `$ENV{'${envName(model)}_APIKEY'}`] as [string, any]] : []),
    ...(showSecret && null != secretId ?
      [[secretId, `$ENV{'${envName(model)}_SECRET'}`] as [string, any]] : []),
    ...(0 === svars.length ? [] : [[serverVariableOption(model),
      svars.map((v: any) => [v.name, perlStringLiteral('<' + v.name + '>')])] as [string, any]]),
    ...own,
  ], on)
}


function quickClient(model: any, target: any, showKey: boolean, showSecret: boolean): string {
  const pairs = quickOptions(model, target, showKey, showSecret)
  return `${model.const.Name}SDK->new` + (0 === pairs.length ? '' : `(${perlObject(pairs, '')})`)
}


// A test-mode example: the mock client, seeded with the record its call reads, and the call.
function testExample(model: any, ent: any, op: string | null):
  { client: string, arg: string, seeded: boolean } {
  const { key, record, call } = mockExample(ent, op, (it) =>
    exampleValue(LANG.call!.grammar, it.type, it.text))
  const seed = null == record ? 'undef' :
    perlObject([['entity', perlObject([[ent.name, [[key, record]]]])]], '')
  return {
    client: `${model.const.Name}SDK->test(${seed}, undef)`,
    arg: null == call ? '' : 0 === call.length ? '{}' : perlObject(call),
    seeded: null != record,
  }
}


export {
  perlListArgs,
  perlObject,
  perlStringLiteral,
  quickClient,
  quickOptions,
  testExample,
  clean,
  projectPath,
  minPerl,
  perlVersionLabel,
}
