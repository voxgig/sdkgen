import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'

import { entityDiagram } from '../dist/helpers/diagram'


const REF = '$.main.kit.entity.'

type LinkSpec = [kind: string, entity: string]

function link([kind, entity]: LinkSpec): any {
  return { kind, entity: REF + entity }
}

function ent(chains: LinkSpec[][] = [], area?: string): any {
  const relations: any = { ancestors: chains.map((chain) => chain.map(link)) }
  if (null != area) {
    relations.area = '$.main.kit.area.' + area
  }
  return { relations }
}

function named(prefix: string, count: number, make: (i: number) => any): Record<string, any> {
  return Object.fromEntries(Array.from({ length: count }, (_, i) =>
    [prefix + String(i).padStart(2, '0'), make(i)]))
}

const arrows = (d: any) => d.links.map((l: any) => `${l.from} -${l.kind}-> ${l.to}`)
const boxes = (d: any) => d.boxes.map((b: any) => b.more ? `${b.name}+${b.more}` : b.name)


describe('entityDiagram', () => {

  test('a small model draws every linked entity and names the rest', () => {
    const d = entityDiagram({
      project: ent(),
      session: ent([[['field', 'project']]]),
      usage: ent(),
      meter_event: ent([[['segment', 'usage']]]),
      model: ent(),
      client_secret: ent(),
    })
    strictEqual(d.form, 'all')
    deepStrictEqual(boxes(d), ['project', 'session', 'usage', 'meter_event'])
    deepStrictEqual(arrows(d), ['project -field-> session', 'usage -segment-> meter_event'])
    deepStrictEqual(d.also, ['client_secret', 'model'])
    deepStrictEqual([d.drawn, d.total], [4, 6])
    deepStrictEqual([d.rows, d.areas, d.arearows], [[], [], []])
  })

  test('an entry of an older model is a link by path parameter', () => {
    const d = entityDiagram({
      planet: {},
      moon: { relations: { ancestors: [[REF + 'planet']] } },
      ring: { relations: { ancestors: ['planet'] } },
    })
    deepStrictEqual(arrows(d), ['planet -param-> moon', 'planet -param-> ring'])
    deepStrictEqual(d.also, [])
  })

  test('a link is drawn from the last entry of each chain, by its strongest kind', () => {
    const d = entityDiagram({
      account: ent(),
      recording: ent([[['param', 'account']]]),
      url: ent([[['param', 'account'], ['segment', 'recording']]]),
      member: ent([[['segment', 'account']], [['param', 'account']], [['field', 'account']]]),
    })
    deepStrictEqual(arrows(d), [
      'account -param-> member', 'account -param-> recording', 'recording -segment-> url'])
  })

  test('links to itself, to an inactive entity and to no entity are not drawn', () => {
    const d = entityDiagram({
      a: ent(),
      b: ent([[['param', 'b']], [['param', 'gone']], [['param', 'off']], [['param', 'a']]]),
      c: ent([[['param', 'a'], ['segment', 'off']]]),
      off: { active: false, relations: ent([[['param', 'a']]]).relations },
    })
    deepStrictEqual(arrows(d), ['a -param-> b', 'a -param-> c'])
    strictEqual(d.total, 3)
  })

  test('an entry of the entity map that is no entity is not counted', () => {
    const d = entityDiagram({ a: ent(), b: ent([[['param', 'a']]]), note: 'text', count: 3, none: null })
    deepStrictEqual([arrows(d), d.total], [['a -param-> b'], 2])
  })

  test('a kind this version does not know is drawn, and ranks last', () => {
    const d = entityDiagram({
      a: ent(),
      b: ent([[['schema', 'a']], [['field', 'a']]]),
      c: ent([[['schema', 'a']]]),
    })
    deepStrictEqual(arrows(d), ['a -field-> b', 'a -schema-> c'])
  })

  test('the result does not depend on the order of the entity map', () => {
    const entity: Record<string, any> = {
      a: ent(), b: ent([[['param', 'a']]]), c: ent([[['param', 'b']], [['field', 'a']]]), d: ent(),
    }
    const reversed = Object.fromEntries(Object.entries(entity).reverse())
    deepStrictEqual(entityDiagram(reversed), entityDiagram(entity))
  })

  test('nothing is drawn where no entity links to another', () => {
    for (const entity of [undefined, {}, { a: ent(), b: ent() }, { a: {}, b: { relations: {} } }]) {
      const d = entityDiagram(entity)
      strictEqual(d.form, 'none')
      deepStrictEqual([d.boxes, d.links, d.areas, d.also], [[], [], [], []])
    }
  })

  test('a project that switches the diagram off draws nothing', () => {
    const d = entityDiagram({ a: ent(), b: ent([[['param', 'a']]]) }, false)
    deepStrictEqual([d.form, d.boxes, d.links, d.also, d.total], ['none', [], [], [], 2])
  })

  test('more unlinked entities than a line holds are counted, not named', () => {
    const entity = { parent: ent(), child: ent([[['param', 'parent']]]), ...named('lone', 13, () => ent()) }
    const d = entityDiagram(entity)
    strictEqual(d.form, 'all')
    deepStrictEqual(d.also, [])
    deepStrictEqual([d.drawn, d.total], [2, 15])
    deepStrictEqual(d.areas, [])

    const few = entityDiagram({ parent: ent(), child: ent([[['param', 'parent']]]), ...named('lone', 12, () => ent()) })
    strictEqual(few.also.length, 12)
  })

  test('unlinked entities too many to name are boxed by area, two or more to a box', () => {
    const entity = {
      parent: ent(), child: ent([[['param', 'parent']]], 'issuing'),
      ...named('card', 5, () => ent([], 'issuing')),
      ...named('rate', 3, () => ent([], 'tax')),
      ...named('lone', 4, () => ent()),
      reader: ent([], 'terminal'),
      form_w8: ent([], 'tax_forms'), form_w9: ent([], 'tax_forms'),
    }
    const d = entityDiagram(entity)
    strictEqual(d.form, 'all')
    deepStrictEqual(d.areas, [
      { name: 'issuing', title: 'Issuing', count: 5 },
      { name: 'tax', title: 'Tax', count: 3 },
      { name: 'tax_forms', title: 'Tax forms', count: 2 },
    ])
    deepStrictEqual(d.arearows, [['issuing', 'tax', 'tax_forms']])
    deepStrictEqual(d.also, [])
  })

  test('one area alone is not drawn', () => {
    const d = entityDiagram({
      parent: ent(), child: ent([[['param', 'parent']]]),
      ...named('card', 9, () => ent([], 'issuing')), ...named('lone', 5, () => ent()),
    })
    deepStrictEqual([d.form, d.areas, d.arearows], ['all', [], []])
  })

  test('with no link at all, areas are drawn only for a model too large to name', () => {
    const large = entityDiagram({
      ...named('card', 7, () => ent([], 'issuing')), ...named('rate', 6, () => ent([], 'tax')),
    })
    strictEqual(large.form, 'areas')
    deepStrictEqual(large.areas.map((a: any) => a.name + ' ' + a.count), ['issuing 7', 'tax 6'])
    deepStrictEqual([large.drawn, large.total], [0, 13])

    const small = entityDiagram({
      ...named('card', 6, () => ent([], 'issuing')), ...named('rate', 6, () => ent([], 'tax')),
    })
    deepStrictEqual([small.form, small.areas], ['none', []])
  })

  test('at most eight areas are drawn, the largest first, four to a row', () => {
    const entity: Record<string, any> = {}
    for (let a = 0; a < 10; a++) {
      Object.assign(entity, named('a' + a + '_', 2 + a, () => ent([], 'area' + a)))
    }
    const d = entityDiagram(entity)
    deepStrictEqual(d.areas.map((a: any) => a.count), [11, 10, 9, 8, 7, 6, 5, 4])
    deepStrictEqual(d.arearows.map((row: string[]) => row.length), [4, 4])
  })

  test('a large model draws parents within a budget, each with what is not drawn beneath it', () => {
    const d = entityDiagram({ tool: ent(), ...named('calc', 17, () => ent([[['segment', 'tool']]])) })
    strictEqual(d.form, 'parents')
    deepStrictEqual(boxes(d), ['tool+11', 'calc00', 'calc01', 'calc02', 'calc03', 'calc04', 'calc05'])
    strictEqual(d.links.length, 6)
    deepStrictEqual([d.drawn, d.total], [7, 18])
  })

  test('the budget goes to the heaviest parents first, then to their children in turn', () => {
    const d = entityDiagram({
      org: ent(),
      repo: ent([[['param', 'org']]]),
      team: ent([[['param', 'org']]]),
      ...named('issue', 12, () => ent([[['param', 'org'], ['param', 'repo']]])),
      ...named('member', 3, () => ent([[['param', 'org'], ['param', 'team']]])),
      solo: ent(), child: ent([[['field', 'solo']]]),
    })
    strictEqual(d.form, 'parents')
    strictEqual(d.drawn, 14)
    deepStrictEqual(boxes(d).slice(0, 3), ['org', 'repo+6', 'issue00'])
    deepStrictEqual(d.boxes.find((b: any) => 'team' === b.name), { name: 'team', more: 0 })
    deepStrictEqual(arrows(d).filter((a: string) => a.startsWith('solo')), ['solo -field-> child'])
  })

  test('one parent is chosen per entity: a path link before a field, the shortest chain, then the heaviest', () => {
    const d = entityDiagram({
      hub: ent(), other: ent(), owner: ent(),
      ...named('leaf', 15, () => ent([[['param', 'hub']]])),
      mixed: ent([[['field', 'owner']], [['param', 'other'], ['segment', 'hub']]]),
      short: ent([[['param', 'other']], [['param', 'owner'], ['param', 'hub']]]),
      heavy: ent([[['param', 'other']], [['param', 'hub']]]),
    })
    const parentOf = (name: string) => d.links.filter((l: any) => l.to === name).map((l: any) => l.from)
    strictEqual(d.form, 'parents')
    deepStrictEqual(d.boxes.find((b: any) => 'hub' === b.name), { name: 'hub', more: 11 })
    deepStrictEqual(parentOf('short'), ['other'])
    deepStrictEqual(d.boxes.find((b: any) => 'other' === b.name), { name: 'other', more: 0 })
  })

  test('a loop is cut at the entity placed least well', () => {
    const d = entityDiagram({
      user: ent([[['param', 'repo'], ['param', 'branch']]]),
      org: ent([[['param', 'user']]]),
      repo: ent([[['param', 'org']]]),
      branch: ent([[['param', 'repo']]]),
      ...named('issue', 14, () => ent([[['param', 'repo']]])),
    })
    strictEqual(d.form, 'parents')
    deepStrictEqual(boxes(d).slice(0, 3), ['user', 'org', 'repo+9'])
    deepStrictEqual(arrows(d).slice(0, 2), ['user -param-> org', 'org -param-> repo'])
  })

  test('no more than four levels are drawn', () => {
    const entity: Record<string, any> = { l1: ent() }
    for (let i = 2; i <= 7; i++) {
      entity['l' + i] = ent([[['param', 'l' + (i - 1)]]])
    }
    Object.assign(entity, named('leaf', 12, () => ent([[['param', 'l7']]])))
    const d = entityDiagram(entity)
    strictEqual(d.form, 'parents')
    deepStrictEqual(boxes(d), ['l1', 'l2', 'l3', 'l4+15'])
  })

  test('parents with nothing drawn beneath them are set in rows', () => {
    const entity: Record<string, any> = {}
    for (let p = 0; p < 9; p++) {
      entity['p' + p] = ent()
      Object.assign(entity, named('p' + p + 'kid', 7, () => ent([[['param', 'p' + p]]])))
    }
    const d = entityDiagram(entity)
    strictEqual(d.form, 'parents')
    strictEqual(d.drawn, 14)
    deepStrictEqual(d.rows.map((row: string[]) => row.length), [4])
    deepStrictEqual(d.boxes.filter((b: any) => /^p\d$/.test(b.name)).map((b: any) => b.more),
      [6, 6, 6, 6, 6, 7, 7, 7, 7])
  })
})
