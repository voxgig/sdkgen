import { before, describe, test } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import {
  actionEntities, bundledLanguage, bundledTargets, docsRoot, entityOnly, generateFiles, makeModel, matchSlotModel,
} from './generateharness'


const KIT = 'kit'

// What the table holds of each entity of actionEntities: a row is an action,
// its operation, its endpoint and what it requires.
const ROWS: Record<string, string[][]> = {
  Badge: [['rename', 'update', 'PUT /badge/{id}/name', 'id, X-Reason']],
  Crew: [['create_with_list', 'create', 'POST /crew/createWithList', 'members']],
  Depot: [['inventory', 'load', 'GET /depot/inventory', 'none']],
  Lease: [['release', 'remove', 'DELETE /lease/{id}/hold', 'id']],
  Note: [['append', 'patch', 'PATCH /note/{id}/text', 'id, $body']],
  Parcel: [['track', 'list', 'GET /parcel/track', 'codes, area, limit, weight, open, $filter, page[size]']],
  Roster: [
    ['clone', 'create', 'POST /roster/{id}/clone', 'id'],
    ['clone', 'create', 'POST /league/{league_id}/roster/{id}/clone', 'league_id, id'],
  ],
  Scan: [
    ['image', 'load', 'GET /scan/{id}/image', 'id'],
    ['upload', 'create', 'POST /scan/{id}/upload', 'id'],
  ],
}

const SENTENCE = 'has actions: endpoints that a call uses only when it asks for them by name.'
const SUMMARY = 'An entity can also have actions:'


type Section = { text: string, rows: string[][], fence?: string, code?: string }


describe('the actions section of each REFERENCE', () => {

  let targets: string[] = []

  before(() => {
    const all: Record<string, any> = makeModel(bundledTargets(), undefined, '', []).main[KIT].target
    targets = Object.keys(all).filter((t: string) => '' === all[t].consumes).sort()
  })

  const generated = (source: string) =>
    generateFiles(makeModel(targets, undefined, source), docsRoot({ nodes: [] }))

  // The section of each entity that has one, by target.
  const written = async (source: string): Promise<Record<string, Record<string, Section>>> => {
    const files = await generated(source)
    return Object.fromEntries(targets.map((target) => [target, Object.fromEntries(
      files[target + '/REFERENCE.md'].split('\n## ').slice(1).flatMap((part) => {
        const [before, section, twice] = part.split('\n### Actions\n')
        ok(null == twice, target + ' has the section twice in one entity')
        if (null == section) return []
        const text = section.split('\n### ')[0]
        const [, fence, code] = /```(\w+)\n([\s\S]*?)\n```/.exec(text) ?? []
        const rows = text.split('\n').filter((line) => line.startsWith('| `'))
          .map((line) => line.split('|').slice(1, -1).map((cell) => cell.replaceAll('`', '').trim()))
        // Planet, PlanetEntity, Planet entity or Demo.Entity.Planet, as the target heads it.
        const name = /(\w+?)(?: ?entity)?$/i.exec(before.split('\n')[0])![1]
        return [[name, { text, rows, fence, code }]]
      }))]))
  }

  const inEach = (value: any) => Object.fromEntries(targets.map((target) => [target, value]))


  test('names each action with its operation, its endpoint and what it requires', async () => {
    const rows = Object.entries(await written(actionEntities())).map(([target, sections]) =>
      [target, Object.fromEntries(Object.entries(sections).map(([name, section]) => [name, section.rows]))])
    deepStrictEqual(Object.fromEntries(rows), inEach({ ...ROWS, Planet: [
      ['terraform', 'create', 'POST /planet/{id}/terraform', 'id, title'],
    ] }))
  })


  test('shows a call of one action, with everything that it requires', async () => {
    for (const [target, sections] of Object.entries(await written(actionEntities()))) {
      for (const [name, { fence, code, rows }] of Object.entries(sections)) {
        // The example leaves an action that is a file to its slot.
        const [action, op, , needs] = rows.find((row) => 'image' !== row[0])!
        const shown = String(code).replaceAll('\\$', '$')
        const here = target + ' ' + name
        strictEqual(fence, bundledLanguage(target).fence, here)
        ok(new RegExp('(?:\\b|_)' + op + '\\b', 'i').test(shown), here + ' calls no ' + op + ':\n' + code)
        for (const word of ['$action', action, ...('none' === needs ? [] : needs.split(', '))]) {
          ok(shown.includes(word), here + ' passes no ' + word + ':\n' + code)
        }
      }
    }
  })


  test('leaves an action that is a file to its slot', async () => {
    for (const [target, sections] of Object.entries(await written(entityOnly(matchSlotModel())))) {
      deepStrictEqual(Object.entries(sections).filter(([, { code }]) => null != code).map(([name]) => name), [], target)
      ok(sections.Photo.text.includes('To move the file of `image`, use the slot of its name: see Files below.'),
        target + ':\n' + sections.Photo.text)
    }
    const { Scan, Crew } = (await written(actionEntities())).ts
    ok(Scan.text.includes('To move the file of `image`,'), Scan.text)
    ok(!Crew.text.includes('To move the file'), Crew.text)
  })


  test('says of a shared name and of a raw body what only their entities need', async () => {
    for (const [target, sections] of Object.entries(await written(actionEntities()))) {
      const saying = (words: string) => Object.entries(sections)
        .filter(([, { text }]) => text.includes(words)).map(([name]) => name)
      deepStrictEqual(saying('Where several endpoints share a name'), ['Roster'], target)
      deepStrictEqual(saying('`$body` is the whole body of the request.'), ['Note'], target)
    }
  })


  test('is named by the README of the target and of the repository', async () => {
    const files = await generated(actionEntities())
    const line = (file: string) => files[file].replace(/\s+/g, ' ')
    for (const target of targets) {
      for (const name of Object.keys(ROWS)) {
        ok(line(target + '/README.md').includes('`' + name + '` ' + SENTENCE), target + ' ' + name)
      }
      ok(!line(target + '/README.md').includes('`Console` ' + SENTENCE), target)
    }
    ok(line('README.md').includes(SUMMARY), 'README.md')
  })


  test('is left out, and no README names it, where no endpoint is an action', async () => {
    const source = entityOnly('', 'ambient')
    deepStrictEqual(await written(source), inEach({}))
    const files = await generated(source)
    for (const file of ['README.md', ...targets.map((target) => target + '/README.md')]) {
      ok(!/\bactions\b/.test(files[file]), file)
    }
  })
})
