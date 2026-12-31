
import { before, describe, test } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import { mockExample } from '../dist/sdkgen.js'

import {
  DECLARED_SHAPES, bundledTargets, docsRoot, entityOnly, generateFiles, makeModel, ownIdRoutes, seedableList, soleOp,
} from './generateharness'


const KIT = 'kit'


// A literal of an example: a text, a number, or a map key written as a bare name.
type Literal = { text: string, is: 'text' | 'number' | 'name' }

type Example = {
  entity: Literal
  key: Literal
  record: Record<string, Literal>
  call: Record<string, Literal>
}


const TOKEN = new RegExp([
  /\/\/.*|^\s*#.*|--.*|;;.*|\(\*[^]*?\*\)/,
  /"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'/,
  /\d+(?:\.\d*)?/,
  /[A-Za-z_$][\w$]*/,
  /::|:=|->|=>|==|[^\s]/,
].map((re) => re.source).join('|'), 'gm')


// The tokens of a block in any target's language, its comments left out.
function tokens(code: string): string[] {
  return (code.match(TOKEN) ?? []).filter((t) => !/^(\/\/|\s*#.|--|;;|\(\*)/.test(t))
}


// The index that closes the bracket opened at `at`.
function closing(toks: string[], at: number): number {
  let depth = 0
  for (let i = at; i < toks.length; i++) {
    if ('([{'.includes(toks[i])) depth++
    else if (')]}'.includes(toks[i]) && 0 === --depth) return i
  }
  return toks.length
}


// The literals from one token up to another. C's cmap takes the number of its pairs first.
function literals(toks: string[], from: number, to: number): Literal[] {
  const found: Literal[] = []
  for (let i = from; i < to; i++) {
    const tok = toks[i]
    if (/^["']/.test(tok)) found.push({ text: tok.slice(1, -1), is: 'text' })
    else if (/^\d/.test(tok)) {
      if ('cmap' !== toks[i - 2]) found.push({ text: String(Number(tok)), is: 'number' })
    }
    else if (/^\w/.test(tok) && [':', '='].includes(toks[i + 1])) found.push({ text: tok, is: 'name' })
  }
  return found
}


function pairs(found: Literal[], code: string): Record<string, Literal> {
  ok(0 === found.length % 2, 'a key without a value in:\n' + code)
  return Object.fromEntries(Array.from({ length: found.length / 2 },
    (_, i) => [found[2 * i].text, found[2 * i + 1]]))
}


const SEED = /(["'])entity\1|\bentity\s*[:=]/g

// What a block seeds its mock client with, and what its call of `op` sends; null where it seeds
// no record.
function readExample(code: string, op: string): Example | null {
  const toks = tokens(code)
  const open: number[] = []
  let from = -1
  for (let i = 0; i < toks.length && -1 === from; i++) {
    if ('([{'.includes(toks[i])) open.push(i)
    else if (')]}'.includes(toks[i])) open.pop()
    else if (/^(["'])entity\1$/.test(toks[i]) || ('entity' === toks[i] && [':', '='].includes(toks[i + 1]))) from = i
  }
  if (-1 === from) return null

  const end = closing(toks, open[0])
  const [entity, key, ...held] = literals(toks, from + 1, end)
  if (null == key) return null

  // A Lisp call holds its arguments in the bracket its name opens.
  const at = toks.findIndex((t, i) => end < i && ['.', '->', '>', ':', '/'].includes(toks[i - 1]) &&
    [op, 'e_' + op].includes(t.toLowerCase()))
  ok(-1 < at, 'no call of ' + op + ' in:\n' + code)
  const args = '/' === toks[at - 1] ? toks.lastIndexOf('(', at) :
    toks.findIndex((t, i) => at < i && '([{'.includes(t))
  return { entity, key, record: pairs(held, code), call: pairs(literals(toks, at + 1, closing(toks, args)), code) }
}


type Row = {
  what: string
  source?: string
  entity: string
  op: string
  // What the call names its record by, first the one the mock sets to the record's key.
  by: Record<string, 'text' | 'number'>
}

// Why the call of an example does not find the record it seeds.
function unfound(example: Example | null, row: Row): string[] {
  if (null == example) return ['it seeds no record']
  const { entity, key, record, call } = example
  const show = (lit?: Literal) => null == lit ? 'nothing' : lit.is + ' ' + lit.text
  const wrong: string[] = []
  if (row.entity !== entity.text) wrong.push('it seeds a record of ' + entity.text + ', not ' + row.entity)
  if ('number' === key.is) wrong.push('the key ' + key.text + ' is not a text')

  const read = ['load', 'list', 'remove'].includes(row.op)
  for (const name of new Set([...Object.keys(row.by), ...(read ? Object.keys(call) : [])])) {
    if (show(call[name]) !== show(record[name])) {
      wrong.push(name + ': the call sends ' + show(call[name]) + ', the record holds ' + show(record[name]))
    }
    if (null != row.by[name] && row.by[name] !== call[name]?.is) {
      wrong.push(name + ': the call sends ' + show(call[name]) + ', not a ' + row.by[name])
    }
  }

  const [own] = Object.keys(row.by)
  if ('list' !== row.op && null != own && key.text !== call[own]?.text) {
    wrong.push(own + ': the call sends ' + show(call[own]) + ' for the key ' + key.text)
  }
  return wrong
}


const TRACK = entityOnly(DECLARED_SHAPES) +
  [...DECLARED_SHAPES.matchAll(/^main: kit: entity: (\w+): \{$/gm)].map((m) => m[1]).filter((name) => 'track' !== name)
    .map((name) => `main: kit: entity: ${name}: active: false\n`).join('')

const ROWS: Row[] = [
  { what: 'an integer id', source: soleOp('load'), entity: 'leaf', op: 'load', by: { id: 'number', planet_id: 'text' } },
  { what: 'a decimal id', source: soleOp('load', 'NUMBER'), entity: 'leaf', op: 'load', by: { id: 'number', planet_id: 'text' } },
  { what: 'a text id', source: soleOp('load', 'STRING'), entity: 'leaf', op: 'load', by: { id: 'text', planet_id: 'text' } },
  { what: 'the id parameter of its own route', source: ownIdRoutes(['nebula']), entity: 'nebula', op: 'load', by: { nebula_id: 'text' } },
  { what: 'an id parameter that its part goes on after', source: TRACK, entity: 'track', op: 'load', by: { code: 'text', album_id: 'text' } },
  { what: 'nothing', entity: 'ambient', op: 'load', by: {} },
  { what: 'an id, to update it', source: soleOp('update'), entity: 'leaf', op: 'update', by: { id: 'number', planet_id: 'text' } },
  { what: 'an id, to patch it', source: soleOp('patch'), entity: 'leaf', op: 'patch', by: { id: 'number', planet_id: 'text' } },
  { what: 'an id, to remove it', source: soleOp('remove'), entity: 'leaf', op: 'remove', by: { id: 'number', planet_id: 'text' } },
  { what: 'its parent, in a list', source: soleOp('list'), entity: 'leaf', op: 'list', by: { planet_id: 'text' } },
  { what: 'the parameters a list requires', source: seedableList(), entity: 'crate_box', op: 'list', by: { id: 'text', q: 'text', tag: 'text' } },
  { what: 'nothing, in a list', source: ownIdRoutes(['nova']), entity: 'nova', op: 'list', by: {} },
]


describe('the test-mode examples of the READMEs', () => {

  let targets: string[] = []

  before(() => {
    const all: Record<string, any> = makeModel(bundledTargets(), undefined, '', []).main[KIT].target
    targets = Object.keys(all).filter((t: string) => '' === all[t].consumes).sort()
  })

  // The example each target has in the root README, and the one in its own.
  const examples = async (source?: string): Promise<{ where: string, code: string }[]> => {
    const model = makeModel(targets, undefined, source)
    const files = await generateFiles(model, docsRoot({ nodes: [] }))
    const block = (text: string, ...headings: string[]): string => {
      const section = headings.reduce((rest, heading) => {
        const at = rest.indexOf('\n' + heading + '\n')
        return -1 === at ? '' : rest.slice(at + heading.length + 1)
      }, text)
      return /^[^]*?\n```\w+\n([^]*?)\n```/.exec(section.split(/\n#{2,3} /)[0])?.[1] ?? ''
    }
    return targets.flatMap((t: string) => [
      { where: 'README.md, ' + t, code: block(files['README.md'], '## Offline unit testing', '### ' + model.main[KIT].target[t].title) },
      { where: t + '/README.md', code: block(files[t + '/README.md'], '### Use test mode') },
    ])
  }

  for (const row of ROWS) {
    test('seed the record their call names by ' + row.what + ', in every target', async () => {
      const wrong: string[] = []
      for (const { where, code } of await examples(row.source)) {
        ok('' !== code, where + ': no test-mode example')
        wrong.push(...unfound(readExample(code, row.op), row).map((why) => where + ': ' + why + ':\n' + code))
      }
      deepStrictEqual(wrong, [], wrong.join('\n\n'))
    })
  }

  test('are read in every target: one that seeds another record, or none, is seen', async () => {
    const [row] = ROWS
    const unseen: string[] = []
    for (const { where, code } of await examples(row.source)) {
      const at = [...code.matchAll(SEED)].pop()?.index ?? 0
      for (const [from, to] of [['entity', 'other'], ['leaf', 'other'], [/(["'])1\1/, '$12$1'], ['example', 'other']] as const) {
        const other = code.slice(0, at) + code.slice(at).replace(from, to)
        if (other === code || 0 === unfound(readExample(other, row.op), row).length) unseen.push(where + ': ' + other)
      }
    }
    deepStrictEqual(unseen, [], unseen.join('\n\n'))
  })
})


describe('mockExample', () => {

  const lit = (it: any) => ['`$INTEGER`', '`$NUMBER`'].includes(it.type) ? 1 : it.text
  const example = (source: string | undefined, name: string, op: string | null, more?: number) =>
    mockExample(makeModel([], undefined, source, []).main[KIT].entity[name], op, lit as any, more)

  const held = [['id', 1], ['planet_id', 'example']]

  test('gives the record the id and the parent its call sends', () => {
    for (const op of ['load', 'remove']) {
      deepStrictEqual(example(soleOp(op, 'NUMBER'), 'leaf', op), { key: '1', record: held, call: held })
    }
    const text = [['id', 'test01'], ['planet_id', 'example']]
    deepStrictEqual(example(soleOp('load', 'STRING'), 'leaf', 'load'), { key: 'test01', record: text, call: text })
    deepStrictEqual(example(soleOp('list'), 'leaf', 'list'), { key: '1', record: held, call: held.slice(1) })
  })

  test('changes a field of the record an update or a patch names', () => {
    for (const op of ['update', 'patch']) {
      deepStrictEqual(example(soleOp(op), 'leaf', op), { key: '1', record: held, call: [...held, ['colour', 'example']] })
    }
  })

  test('sends the key as the id parameter of the entity\'s own route', () => {
    deepStrictEqual(example(ownIdRoutes(['nebula']), 'nebula', 'load'), {
      key: 'test01', record: [['id', 'test01'], ['nebula_id', 'test01']], call: [['nebula_id', 'test01']],
    })
    const call = [['code', 'test01'], ['album_id', 'example']]
    deepStrictEqual(example(TRACK, 'track', 'load'), { key: 'test01', record: [['id', 'test01'], ...call], call })
  })

  test('seeds a field where the call sends nothing, and the fields of a create where asked', () => {
    deepStrictEqual(example(undefined, 'ambient', 'load'), { key: 'test01', record: [['flow', 1]], call: null })
    deepStrictEqual(example(undefined, 'planet', 'list'), { key: 'test01', record: [['id', 'test01']], call: null })
    deepStrictEqual(example(undefined, 'planet', 'list', 3),
      { key: 'test01', record: [['id', 'test01'], ['title', 'example']], call: null })
  })

  test('sends a header its endpoint requires, which no record holds', () => {
    const text = { t: '`$STRING`', r: true }
    const order = {
      Name: 'Order', name: 'order', fields: { id: { n: 'id', ...text } },
      op: { load: { name: 'load', points: [{ m: 'GET', o: '/orders/{id}', co: {}, g: {
        params: [{ n: 'id', or: 'id', k: 'param', ...text }],
        header: [{ n: 'shop_key', or: 'Shop-Key', k: 'header', ...text }],
      } }] } },
    }
    deepStrictEqual(mockExample(order, 'load', lit as any),
      { key: 'test01', record: [['id', 'test01']], call: [['id', 'test01'], ['shop_key', 'example']] })
  })

  test('leaves out a member the language writes no literal for', () => {
    const planned = mockExample(makeModel([], undefined, soleOp('load'), []).main[KIT].entity.leaf, 'load',
      ((it: any) => it.id ? 1 : null) as any)
    deepStrictEqual(planned, { key: '1', record: [['id', 1]], call: [['id', 1]] })
  })

  test('writes no record for a create, an entity with no operation, or none', () => {
    const leaf = soleOp('create')
    deepStrictEqual(example(leaf, 'leaf', 'create'), {
      key: '1', record: null, call: [['id', 1], ['planet_id', 'example'], ['colour', 'example']],
    })
    deepStrictEqual(example(leaf, 'leaf', null), { key: '', record: null, call: null })
    deepStrictEqual(mockExample(undefined, 'load', lit as any), { key: '', record: null, call: null })
  })
})
