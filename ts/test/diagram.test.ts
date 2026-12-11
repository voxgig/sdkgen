import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import { entityDiagram } from '../dist/helpers/diagram'
import { diagramHref } from '../dist/helpers/packageMeta'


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
const rows = (d: any) => d.rows.map((row: any[]) => row.map((c: any) => c.kind[0] + ':' + c.name).join(' '))

// Each entity has a box of its own, or is counted in a box, once.
function counted(d: any): number {
  return d.boxes.reduce((sum: number, b: any) => sum + 1 + b.more, 0) +
    d.areas.reduce((sum: number, a: any) => sum + a.count, 0) + d.rest
}


describe('entityDiagram', () => {
  const made = entityDiagram
  const seen: any[] = []
  const entityDiagramChecked = (...args: any[]) => {
    const d = (made as any)(...args)
    seen.push(d)
    return d
  }

  test('a small model draws every entity, those with no link in rows as wide as the arrows', () => {
    const d = entityDiagramChecked({
      project: ent(),
      session: ent([[['field', 'project']]]),
      usage: ent(),
      meter_event: ent([[['segment', 'usage']]]),
      model: ent(),
      client_secret: ent(),
      completion: ent(),
      openapi: ent(),
    })
    strictEqual(d.form, 'all')
    deepStrictEqual(boxes(d), ['project', 'session', 'usage', 'meter_event',
      'client_secret', 'completion', 'model', 'openapi'])
    deepStrictEqual(arrows(d), ['project -field-> session', 'usage -segment-> meter_event'])
    deepStrictEqual(rows(d), ['e:client_secret e:completion', 'e:model e:openapi'])
    deepStrictEqual([d.drawn, d.total, d.rest, d.areas], [8, 8, 0, []])
  })

  test('the kinds drawn are listed in the order the arrows first use them', () => {
    const d = entityDiagramChecked({
      a: ent(), b: ent([[['field', 'a']]]), c: ent([[['segment', 'a']]]), d: ent([[['field', 'c']]]),
    })
    deepStrictEqual(arrows(d), ['a -field-> b', 'a -segment-> c', 'c -field-> d'])
    deepStrictEqual(d.kinds, ['field', 'segment'])
  })

  test('an entry of an older model is a link by path parameter', () => {
    const d = entityDiagramChecked({
      planet: {},
      moon: { relations: { ancestors: [[REF + 'planet']] } },
      ring: { relations: { ancestors: ['planet'] } },
    })
    deepStrictEqual(arrows(d), ['planet -param-> moon', 'planet -param-> ring'])
    deepStrictEqual([d.drawn, d.rest], [3, 0])
  })

  test('a link is drawn from the last entry of each chain, by its strongest kind', () => {
    const d = entityDiagramChecked({
      account: ent(),
      recording: ent([[['param', 'account']]]),
      url: ent([[['param', 'account'], ['segment', 'recording']]]),
      member: ent([[['segment', 'account']], [['param', 'account']], [['field', 'account']]]),
    })
    deepStrictEqual(arrows(d), [
      'account -param-> member', 'account -param-> recording', 'recording -segment-> url'])
  })

  test('links to itself, to an inactive entity and to no entity are not drawn', () => {
    const d = entityDiagramChecked({
      a: ent(),
      b: ent([[['param', 'b']], [['param', 'gone']], [['param', 'off']], [['param', 'a']]]),
      c: ent([[['param', 'a'], ['segment', 'off']]]),
      off: { active: false, relations: ent([[['param', 'a']]]).relations },
    })
    deepStrictEqual(arrows(d), ['a -param-> b', 'a -param-> c'])
    strictEqual(d.total, 3)
  })

  test('an entry of the entity map that is no entity is not counted', () => {
    const d = entityDiagramChecked({ a: ent(), b: ent([[['param', 'a']]]), note: 'text', count: 3, none: null })
    deepStrictEqual([arrows(d), d.total], [['a -param-> b'], 2])
  })

  test('a kind this version does not know is drawn, and ranks last', () => {
    const d = entityDiagramChecked({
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
    deepStrictEqual(entityDiagramChecked(reversed), entityDiagramChecked(entity))
  })

  test('a model of fewer than two entities draws nothing', () => {
    for (const entity of [undefined, {}, { a: ent() }, { a: ent(), b: { active: false } }]) {
      const d = entityDiagramChecked(entity, true, 'https://github.com/o/r')
      strictEqual(d.form, 'none')
      deepStrictEqual([d.boxes, d.links, d.areas, d.rows, d.rest, d.href], [[], [], [], [], 0, ''])
    }
  })

  test('a model with no link draws each entity, three to a row', () => {
    for (const entity of [{ a: ent(), b: ent() }, { a: {}, b: { relations: {} } }]) {
      const d = entityDiagramChecked(entity)
      deepStrictEqual([d.form, boxes(d), d.links, rows(d)], ['flat', ['a', 'b'], [], ['e:a e:b']])
    }
    const five = entityDiagramChecked(named('e', 5, () => ent()))
    deepStrictEqual(rows(five), ['e:e00 e:e01 e:e02', 'e:e03 e:e04'])
    deepStrictEqual([five.drawn, five.rest, five.kinds], [5, 0, []])
  })

  test('a project that switches the diagram off draws nothing', () => {
    const d = entityDiagramChecked({ a: ent(), b: ent([[['param', 'a']]]) }, false, 'https://github.com/o/r')
    deepStrictEqual([d.form, d.boxes, d.links, d.rest, d.total, d.href], ['none', [], [], 0, 2, ''])
  })

  test('the page the boxes lead to is kept for the README', () => {
    strictEqual(entityDiagramChecked({ a: ent(), b: ent() }, true, 'https://github.com/o/r').href,
      'https://github.com/o/r')
    strictEqual(entityDiagramChecked({ a: ent(), b: ent() }).href, '')
  })

  test('more unlinked entities than twelve are counted in one box, not drawn', () => {
    const entity = { parent: ent(), child: ent([[['param', 'parent']]]), ...named('lone', 13, () => ent()) }
    const d = entityDiagramChecked(entity)
    strictEqual(d.form, 'all')
    deepStrictEqual(boxes(d), ['parent', 'child'])
    deepStrictEqual([d.drawn, d.rest, d.total, d.areas, d.rows], [2, 13, 15, [], []])

    const few = entityDiagramChecked({ parent: ent(), child: ent([[['param', 'parent']]]), ...named('lone', 12, () => ent()) })
    deepStrictEqual([few.drawn, few.rest], [14, 0])
    deepStrictEqual(few.rows.map((row: any[]) => row.length), [2, 2, 2, 2, 2, 2])
  })

  test('rows of a small drawing are as wide as its arrows, from two to four', () => {
    const chain = (depth: number) => {
      const entity: Record<string, any> = { l1: ent() }
      for (let i = 2; i <= depth; i++) {
        entity['l' + i] = ent([[['param', 'l' + (i - 1)]]])
      }
      return entityDiagramChecked({ ...entity, ...named('lone', 6, () => ent()) })
    }
    deepStrictEqual(chain(3).rows.map((row: any[]) => row.length), [3, 3])
    deepStrictEqual(chain(6).rows.map((row: any[]) => row.length), [4, 2])
  })

  test('a model with no link past twelve entities and no area draws eleven and counts the rest', () => {
    const d = entityDiagramChecked(named('e', 20, () => ent()))
    strictEqual(d.form, 'flat')
    deepStrictEqual([d.drawn, d.rest, d.areas], [11, 9, []])
    deepStrictEqual(d.rows.map((row: any[]) => row.length), [3, 3, 3, 2])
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
    const d = entityDiagramChecked(entity)
    strictEqual(d.form, 'all')
    deepStrictEqual(d.areas, [
      { name: 'issuing', title: 'Issuing', count: 5 },
      { name: 'tax', title: 'Tax', count: 3 },
      { name: 'tax_forms', title: 'Tax forms', count: 2 },
    ])
    deepStrictEqual([boxes(d), d.rest], [['parent', 'child'], 5])
    deepStrictEqual(rows(d), ['a:issuing a:tax', 'a:tax_forms r:rest'])
  })

  test('one area alone is not drawn', () => {
    const d = entityDiagramChecked({
      parent: ent(), child: ent([[['param', 'parent']]]),
      ...named('card', 9, () => ent([], 'issuing')), ...named('lone', 5, () => ent()),
    })
    deepStrictEqual([d.form, d.areas, d.rows, d.rest], ['all', [], [], 14])
  })

  test('with no link at all, areas are drawn only for a model too large to draw whole', () => {
    const large = entityDiagramChecked({
      ...named('card', 7, () => ent([], 'issuing')), ...named('rate', 6, () => ent([], 'tax')),
    })
    strictEqual(large.form, 'flat')
    deepStrictEqual(large.areas.map((a: any) => a.name + ' ' + a.count), ['issuing 7', 'tax 6'])
    deepStrictEqual([large.drawn, large.rest, large.total, rows(large)], [0, 0, 13, ['a:issuing a:tax']])

    const small = entityDiagramChecked({
      ...named('card', 6, () => ent([], 'issuing')), ...named('rate', 6, () => ent([], 'tax')),
    })
    deepStrictEqual([small.form, small.areas, small.drawn], ['flat', [], 12])
  })

  test('at most eight areas are drawn, the largest first, and the rest counted in one box', () => {
    const entity: Record<string, any> = {}
    for (let a = 0; a < 10; a++) {
      Object.assign(entity, named('a' + a + '_', 2 + a, () => ent([], 'area' + a)))
    }
    const d = entityDiagramChecked(entity)
    deepStrictEqual(d.areas.map((a: any) => a.count), [11, 10, 9, 8, 7, 6, 5, 4])
    deepStrictEqual([d.rest, d.rows.map((row: any[]) => row.length)], [5, [3, 3, 3]])
    deepStrictEqual(d.rows[2].map((c: any) => c.kind), ['area', 'area', 'rest'])
  })

  test('a large model draws parents within a budget, each with what is not drawn beneath it', () => {
    const d = entityDiagramChecked({ tool: ent(), ...named('calc', 17, () => ent([[['segment', 'tool']]])) })
    strictEqual(d.form, 'parents')
    deepStrictEqual(boxes(d), ['tool+11', 'calc00', 'calc01', 'calc02', 'calc03', 'calc04', 'calc05'])
    strictEqual(d.links.length, 6)
    deepStrictEqual([d.drawn, d.rest, d.total], [7, 0, 18])
  })

  test('a reduced drawing counts the entities with no link, however few', () => {
    const d = entityDiagramChecked({ tool: ent(), ...named('calc', 17, () => ent([[['segment', 'tool']]])),
      lone_a: ent(), lone_b: ent() })
    strictEqual(d.form, 'parents')
    deepStrictEqual([d.drawn, d.rest, d.total], [7, 2, 20])
    deepStrictEqual(boxes(d).filter((name: string) => name.startsWith('lone')), [])
  })

  test('the budget goes to the heaviest parents first, then to their children in turn', () => {
    const d = entityDiagramChecked({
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
    const d = entityDiagramChecked({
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
    const d = entityDiagramChecked({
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
    const d = entityDiagramChecked(entity)
    strictEqual(d.form, 'parents')
    deepStrictEqual(boxes(d), ['l1', 'l2', 'l3', 'l4+15'])
  })

  test('parents with nothing drawn beneath them are set in rows', () => {
    const entity: Record<string, any> = {}
    for (let p = 0; p < 9; p++) {
      entity['p' + p] = ent()
      Object.assign(entity, named('p' + p + 'kid', 7, () => ent([[['param', 'p' + p]]])))
    }
    const d = entityDiagramChecked(entity)
    strictEqual(d.form, 'parents')
    strictEqual(d.drawn, 14)
    deepStrictEqual(d.rows.map((row: any[]) => row.length), [4])
    deepStrictEqual(d.rows[0].map((c: any) => c.kind), ['entity', 'entity', 'entity', 'entity'])
    deepStrictEqual(d.boxes.filter((b: any) => /^p\d$/.test(b.name)).map((b: any) => b.more),
      [6, 6, 6, 6, 6, 7, 7, 7, 7])
  })

  test('every diagram above has each entity in a box of its own or counted in one', () => {
    ok(20 < seen.length)
    for (const d of seen.filter((d: any) => 'none' !== d.form)) {
      strictEqual(counted(d), d.total)
    }
  })
})


describe('diagramHref', () => {
  test('the boxes lead to the repository on GitHub, and nowhere on another host', () => {
    strictEqual(diagramHref({ name: 'demo' }), 'https://github.com/voxgig-sdk/demo-sdk')
    strictEqual(diagramHref({ name: 'demo', main: { kit: { repo: { path: 'acme/demo' } } } }),
      'https://github.com/acme/demo')
    strictEqual(diagramHref({ name: 'demo', main: { kit: { repo: { host: 'gitlab.com' } } } }), '')
  })

  test('a model without a name, as a package check builds, names no repository', () => {
    strictEqual(diagramHref({}), '')
    strictEqual(diagramHref({ main: { kit: { repo: { path: 'acme/demo' } } } }), '')
  })
})
