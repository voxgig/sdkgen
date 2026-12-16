/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { canonScalarKey } from '../helpers/canonType'
import { idLiteral, requestExampleItems } from '../helpers/opExample'
import { optionMap } from '../helpers/optionkey'
import type { IntroWording } from '../helpers/wording'
import { exampleVarName, introCall, listMatchArg, matchArg } from './keyed'
import { jsKey } from './names'


const quoted = (v: string) => JSON.stringify(v)


const JS_MAP = {
  open: '{ ', close: ' }', sep: ': ', key: jsKey, str: (v: string) => "'" + v + "'",
}


function tsExampleLiteral(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return `'example'`
}


const INTRO: Record<string, IntroWording> = {
  ts: {
    rank: 10,
    example: (x) => {
      const ex = x.entity.Name
      const v = exampleVarName(ex.toLowerCase(), 'ts')
      let call = ''
      if ('list' === x.op) {
        call = `const items = await client.${ex}().list(${listMatchArg('ts', x.entity)})`
      }
      else if ('load' === x.op) {
        const arg = matchArg('ts', x.entity, 'load', x.idF, idLiteral(x.entity, 'load', x.idF))
        call = `const ${v} = await client.${ex}().load(${arg})`
      }
      else if ('create' === x.op || 'update' === x.op || 'patch' === x.op) {
        // The id is left out only where the request shape says it is
        // optional: one that comes from a path parameter is required.
        const items = requestExampleItems(x.entity, x.op)
          .filter((it: any) => (it.name !== x.idF && it.name !== 'id') || !it.optional)
        const required = items.filter((it: any) => !it.optional)
        const lines = (required.length ? required : items.slice(0, 3))
          .map((it: any) => `  ${jsKey(it.name)}: ${tsExampleLiteral(it.type)},`)
        const body = lines.length ? `\n${lines.join('\n')}\n` : ''
        call = `const ${v} = await client.${ex}().${x.op}({${body}})`
      }
      return `const client = new ${x.Name}SDK(${optionMap(x.needs, JS_MAP)})${call ? '\n' + call : ''}`
    },
  },

  js: {
    rank: 20,
    example: (x) => {
      const call = introCall('js', x)
      return `const client = new ${x.Name}SDK(${optionMap(x.needs, JS_MAP)})` +
        (call ? `\nconst ${call.resultVar} = await ${call.expr}` : '')
    },
  },

  py: {
    rank: 30,
    example: (x) => {
      const call = introCall('py', x)
      const args = optionMap(x.needs, { open: '{', close: '}', sep: ': ', key: quoted, str: quoted })
      return `client = ${x.Name}SDK(${args})` +
        (call ? `\n${call.resultVar} = ${call.expr}` : '')
    },
  },

  go: {
    rank: 40,
    example: (x) => {
      const call = introCall('go', x)
      const args = optionMap(x.needs,
        { open: 'map[string]any{', close: '}', sep: ': ', key: quoted, str: quoted })
      return `client, err := sdk.New${x.Name}SDK(${'' === args ? 'nil' : args})` +
        (call ? `\n${call.resultVar}, err := ${call.expr}` : '')
    },
  },

  php: {
    rank: 50,
    example: (x) => {
      const call = introCall('php', x)
      const args = optionMap(x.needs, { open: '[', close: ']', sep: ' => ', key: quoted, str: quoted })
      return `$client = new ${x.Name}SDK(${args});` +
        (call ? `\n$${call.resultVar} = ${call.expr};` : '')
    },
  },

  rb: {
    rank: 60,
    example: (x) => {
      const call = introCall('rb', x)
      const args = optionMap(x.needs, { open: '{', close: '}', sep: ' => ', key: quoted, str: quoted })
      return `client = ${x.Name}SDK.new${'' === args ? '' : '(' + args + ')'}` +
        (call ? `\n${call.resultVar} = ${call.expr}` : '')
    },
  },

  lua: {
    rank: 70,
    example: (x) => {
      const call = introCall('lua', x)
      const args = optionMap(x.needs,
        { open: '{', close: '}', sep: ' = ', key: (k) => '[' + quoted(k) + ']', str: quoted })
      return `local client = sdk.new(${args})` +
        (call ? `\nlocal ${call.resultVar}, err = ${call.expr}` : '')
    },
  },
}


export {
  INTRO,
}
