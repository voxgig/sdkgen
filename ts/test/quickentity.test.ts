import { describe, test } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { fact } from '../dist/sdkgen'

import { DOC_MODELS, SCAFFOLD, docsRoot, entityOnly, generateFiles, makeModel } from './generateharness'


// Which entity the root README's examples call, and that every target's quick
// start calls it.
const KIT = 'kit'
const TARGETS = Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp'))
  .filter((t: string) => Fs.existsSync(Path.join(SCAFFOLD, 'src', 'cmp', t, `ReadmeTopQuick_${t}.ts`))).sort()

const ROUTES: Record<string, [string, string]> = {
  list: ['GET', ''], load: ['GET', '/{id}'], create: ['POST', ''],
  update: ['PUT', '/{id}'], patch: ['PATCH', '/{id}'], remove: ['DELETE', '/{id}'],
}

// An entity with the operations given, at /name or under a parent's route.
function entity(name: string, ops: string[], parent?: string): string {
  const str = '"`$STRING`"'
  const param = (n: string) => `{ k: "param", n: "${n}", or: "${n}", r: true, t: ${str}, ex: "x01" }`
  const root = (null == parent ? '' : `/${parent}/{${parent}_id}`) + '/' + name
  const op = (o: string): string => {
    const path = root + ROUTES[o][1]
    const params = [...path.matchAll(/\{(\w+)\}/g)].map((m) => param(m[1]))
    const segs = path.slice(1).split('/')
      .map((s) => s.startsWith('{') ? `{ var: "${s.slice(1, -1)}" }` : `{ lit: "${s}" }`)
    return `    ${o}: { name: "${o}", points: [ { g: { params: [${params.join(', ')}] }, m: "${ROUTES[o][0]}",
      o: "${path}", s: [${segs.join(', ')}], t: { req: "\`reqdata\`", res: "\`body\`" } } ] }\n`
  }
  return `
main: kit: entity: ${name}: {
  alias: field: {}
  name: "${name}"
  id: { field: "id", name: "id" }
  fields: { "id": { h: 'Id', n: "id", r: false, t: ${str} }, "title": { h: 'Title', n: "title", r: true, t: ${str} } }
  op: {
${ops.map(op).join('')}  }
${null == parent ? '' : `  relations: ancestors: [[{ kind: "param", entity: path($.main.kit.entity.${parent}) }]]\n`}}
`
}

const doc = (name: string): string | undefined => DOC_MODELS.find(([n]) => name === n)![1]


describe('the entity the root README\'s examples call', () => {
  const chosen = (extra?: string): [string, string[]] => {
    const top = fact(makeModel(['ts'], undefined, extra).main[KIT], 'quick').top
    return [top.entity, top.calls.map((c: any) => c.entity + '.' + c.op)]
  }

  const CASES: [string, string | undefined, string, string[]][] = [
    ['the first with a list, past one that only loads', doc('singleton'), 'console', ['console.list']],
    ['the first with a list, past one that only creates', doc('create-first'), 'console', ['console.list']],
    ['with no list, the first whose load needs no parent', entityOnly(entity('acid', ['create']) +
      entity('base', ['load'], 'cell') + entity('cell', ['load']) + entity('dose', ['load'])),
      'cell', ['cell.load', 'base.load']],
    ['with no other read, a load that needs its parent', entityOnly(entity('acid', ['create']) +
      entity('base', ['load'], 'cell') + entity('cell', ['create'])), 'base', ['base.load']],
    ['with no read, the first that creates', entityOnly(entity('acid', ['update']) +
      entity('base', ['create', 'remove'])), 'base', ['base.create']],
    ['with no read and no create, the first with any operation', entityOnly(entity('acid', []) +
      entity('base', ['remove'])), 'base', ['base.remove']],
    ['with no operation at all, the first active one', entityOnly(entity('acid', [])), 'acid', []],
    ['with no active entity, none', entityOnly(''), '', []],
  ]

  for (const [name, extra, key, calls] of CASES) {
    test(name, () => deepStrictEqual(chosen(extra), [key, calls]))
  }
})


describe('the entity whose table a data consumer loads first', () => {
  const chosen = (extra: string): [string, string[]] => {
    const data = fact(makeModel(['py', 'py-data'], undefined, entityOnly(extra)).main[KIT], 'quick').data
    return [data.entity, data.calls.map((c: any) => c.entity + '.' + c.op)]
  }

  const CASES: [string, string, string, string[]][] = [
    ['the first whose list needs no argument, past one beneath a parent',
      entity('acid', ['list'], 'cell') + entity('base', ['load']) + entity('cell', ['list']) + entity('dose', ['list']),
      'cell', ['cell.list']],
    ['the first with a list, where each needs an argument',
      entity('acid', ['load']) + entity('base', ['list'], 'cell') + entity('cell', ['list'], 'acid'), 'base', ['base.list']],
    ['none, where no entity has a list', entity('acid', ['create', 'load']), '', ['acid.load', 'acid.create']],
  ]

  for (const [name, extra, key, calls] of CASES) {
    test(name, () => deepStrictEqual(chosen(extra), [key, calls]))
  }
})


describe('every root README quick start calls an operation', () => {
  const docs = (model: any): Promise<Record<string, string>> => generateFiles(model, docsRoot({ nodes: [] }))

  // Each target's quick start: the fenced code under its title.
  const blocks = async (extra?: string): Promise<Record<string, string>> => {
    const model = makeModel(TARGETS, undefined, extra)
    const readme = (await docs(model))['README.md']
    const start = readme.indexOf('\n## Quickstart\n')
    const other = readme.indexOf('\n## Quickstart in other languages\n')
    ok(-1 < start && start < other, 'the root README has no quick starts')
    const sections = readme.slice(start, readme.indexOf('\n## ', start + 4)) +
      readme.slice(other, readme.indexOf('\n## ', other + 4))
    return Object.fromEntries(TARGETS.map((t: string) => {
      const at = sections.indexOf('\n### ' + model.main[KIT].target[t].title + '\n')
      ok(-1 < at, t + ': no quick start')
      return [t, /```\w+\n([\s\S]*?)\n```/.exec(sections.slice(at))![1]]
    }))
  }

  test('every SDK target has a quick start here', () => {
    strictEqual(TARGETS.length, 20, TARGETS.join(' '))
  })

  // The `create()` that makes a C++ client is not a call to an operation.
  const calls = (code: string, op: string): boolean =>
    new RegExp('(?:\\.|->|(?<!SDK:?):|/)(?:e_)?' + op + '\\b', 'i').test(code)

  test('the list of the first entity that has one, where the first only creates', async () => {
    const shown = await blocks(doc('create-first'))
    deepStrictEqual(Object.keys(shown).filter((t) => !calls(shown[t], 'list') || !/console/i.test(shown[t])), [])
  })

  for (const op of ['create', 'update', 'patch', 'remove']) {
    test('its ' + op + ', where no entity reads', async () => {
      const shown = await blocks(entityOnly(entity('acid', [op])))
      const missing = Object.keys(shown).filter((t) => !calls(shown[t], op) ||
        ('create' === op && !shown[t].includes('title')))
      deepStrictEqual(missing.map((t) => t + ':\n' + shown[t]), [])
    })
  }

  // OCaml's `let ... in` needs an expression after it.
  for (const [name, extra] of [['no operation', entity('acid', [])], ['no entity', '']]) {
    test('ocaml: no example ends at a binding, where the API has ' + name, async () => {
      const pages = Object.values(await docs(makeModel(['ocaml'], undefined, entityOnly(extra))))
      const examples = pages.flatMap((page) => [...page.matchAll(/```ocaml\n([\s\S]*?)\n```/g)].map((m) => m[1]))
      ok(1 < examples.length, 'no ocaml example was read')
      deepStrictEqual(examples.filter((code) => /\bin\s*$/.test(code)), [])
    })
  }
})
