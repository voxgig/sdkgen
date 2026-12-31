import { before, describe, test } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import {
  actionEntities, bundledLanguage, bundledTargets, docsRoot, entityOnly, generateFiles, madeFileEntities, makeModel, matchSlotModel,
} from './generateharness'
import { INDIRECT_MODEL } from './codeccases'


const KIT = 'kit'

// What the table holds of each entity of actionEntities: a row is an action,
// its operation, its endpoint and what it requires.
const ROWS: Record<string, string[][]> = {
  Badge: [['rename', 'update', 'PUT /badge/{id}/name', 'id, X-Reason, what the body requires']],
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
    ['upload', 'create', 'POST /scan/{id}/upload', 'id, what the body requires'],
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

  // An entity whose create has these endpoints.
  const creates = (name: string, ...points: any[]) => `main: kit: entity: ${name}: ${JSON.stringify({
    alias: { field: {} }, name, fields: {}, op: { create: { name: 'create', points } },
  })}\n`

  const line = (section: Section) => section.text.replace(/\s+/g, ' ')

  const lead = (section: Section) => /Call (.*?):/.exec(line(section))![1]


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
        for (const word of ['$action', action, ...needs.split(', ').filter((need) => !/^(none|what .*)$/.test(need))]) {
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


  // Its operation refuses such an action, so the table names the handle in its place.
  test('names the handle of an action that answers a file to what it is sent', async () => {
    const PLAIN = creates('note', {
      m: 'POST', o: '/note/{id}/pin', s: [{ lit: 'note' }, { var: 'id' }, { lit: 'pin' }], q: { $action: 'pin', exist: ['id'] },
      g: { params: [{ k: 'param', n: 'id', or: 'id', r: true, t: '`$STRING`' }] },
    }, {
      m: 'POST', o: '/note/{id}/poster', s: [{ lit: 'note' }, { var: 'id' }, { lit: 'poster' }], q: { $action: 'poster', exist: ['id'] },
      g: { params: [{ k: 'param', n: 'id', or: 'id', r: true, t: '`$STRING`' }] },
      bf: ['paper'], br: ['paper'], rs: { kind: 'raw', media: 'application/pdf', binary: true },
    })
    for (const [target, sections] of Object.entries(await written(madeFileEntities() + PLAIN))) {
      const { Bill, Note } = sections
      const said = (section: Section, name: string) => section.rows.find((row) => name === row[0])!
      // Each language spells the handle its own way, with the slot's name.
      for (const [name, route, needs] of [['render', 'POST /bill/{id}/render', 'id, locale'],
        ['stamp', 'POST /bill/{id}/stamp', 'id, image'], ['sign', 'PUT /bill/{id}/sign', 'id, name']]) {
        const [, handle, at, needed] = said(Bill, name)
        ok(/binary/i.test(handle) && handle.toLowerCase().includes(name), target + ' ' + name + ': ' + handle)
        deepStrictEqual([at, needed], [route, needs], target + ' ' + name)
      }
      strictEqual(Bill.code, undefined, target + ':\n' + Bill.text)
      ok(line(Bill).includes('Each of these answers a file: give its arguments to the entity\'s match, and read the ' +
        'file through the handle that the table names. See Files below.'), target + ':\n' + Bill.text)

      strictEqual(said(Note, 'pin')[1], 'create', target)
      ok(/binary/i.test(said(Note, 'poster')[1]), target + ':\n' + Note.text)
      ok(line(Note).includes('Pass the name as `$action`'), target + ':\n' + Note.text)
      ok(line(Note).includes('`poster` answers a file: give its arguments to the entity\'s match, and read the file ' +
        'through the handle that the table names.'), target + ':\n' + Note.text)
      ok(!line(Note).includes('To move the file of') && /pin/.test(Note.code!) && !/poster/.test(Note.code!),
        target + ':\n' + Note.text)
    }
  })


  test('says which slot takes the file that an action answers with a link to, where the target has the plugin', async () => {
    const files = await generateFiles(makeModel(targets, undefined, INDIRECT_MODEL +
      '\nmain: kit: feature: binary: plugin: indirect: active: true', ['test', 'log', 'binary']), docsRoot({ nodes: [] }))
    const says = targets.filter((target) => files[target + '/REFERENCE.md'].includes('`poster_link` answers with a link ' +
      'to a file. To read the file, use the entity\'s slot `poster`: see Files below.'))
    const word = targets.filter((target) => /link to a file/.test(files[target + '/REFERENCE.md']))
    deepStrictEqual([says, word], [['js', 'ts'], ['js', 'ts']])
    for (const [action, slot] of [['audio_upload_link', 'audio'], ['master_upload_link', 'master']]) {
      const writes = targets.filter((target) => files[target + '/REFERENCE.md'].includes('`' + action + '` answers with ' +
        'a link to a file. To write the file, use the entity\'s slot `' + slot + '`: see Files below.'))
      deepStrictEqual(writes, ['js', 'ts'], action)
    }
  })


  // The model names the fields of an action's body, and of a GraphQL input its type alone.
  test('says where the API definition holds what a body requires', async () => {
    const call = (action: string, vars: any[], exist: string[] = []) => ({
      k: 'graphql', m: 'POST', o: action + 'Suite', q: { $action: action, exist },
      gq: { optype: 'mutation', field: action + 'Suite', doc: '', vars }, t: { req: '`reqdata`', res: '`body.data`' },
    })
    const id = { name: 'id', from: 'id', gqltype: 'ID!' }
    const source = creates('suite', call('hold', [id, { name: 'input', from: '', gqltype: '[HoldInput!]!' }], ['id'])) +
      creates('check', call('audit', [{ name: 'input', from: '', gqltype: 'AuditInput!' }]),
        call('close', [id, { name: 'input', from: '', gqltype: 'CloseInput' }], ['id']))

    const said = 'are arguments too, and the API definition says which ones are required.'
    for (const [target, sections] of Object.entries(await written(actionEntities() + source))) {
      deepStrictEqual(Object.entries(sections).filter(([, section]) => line(section).includes(said))
        .map(([name, section]) => [name, /The fields of (.*?) are/.exec(line(section))![1], lead(section)]), [
        ['Badge', 'a body', '`rename`, and add what its body requires'],
        ['Check', 'an input type', '`close`'],
        ['Scan', 'a body', '`upload`, and add what its body requires'],
        ['Suite', 'an input type', '`hold`, and add what `HoldInput` requires'],
      ], target)
      deepStrictEqual([sections.Suite.rows, sections.Check.rows], [
        [['hold', 'create', 'holdSuite', 'id, what HoldInput requires']],
        [['audit', 'create', 'auditSuite', 'what AuditInput requires'], ['close', 'create', 'closeSuite', 'id']],
      ], target)
    }
  })


  test('shows the action that a call can give the most of', async () => {
    const point = (action: string, more: any) => ({
      m: 'POST', o: '/' + action, s: [{ lit: action }], g: {}, q: { $action: action },
      t: { req: '`reqdata`', res: '`body`' }, ...more,
    })
    const known = point('fire', { bf: ['clay'], br: false })
    const untyped = point('bake', { bf: ['clay', 'glaze'], br: ['clay'] })
    const unsaid = point('char', { bf: ['clay'] })
    const filed = point('add', { rb: { kind: 'multipart', fields: [{ name: 'file', binary: true, required: true }] } })
    const source = creates('kiln', filed, unsaid, untyped, known) + creates('loom', filed, unsaid, untyped) +
      creates('oven', filed, unsaid) + creates('press', filed)
    for (const [target, { Kiln, Loom, Oven, Press }] of Object.entries(await written(source))) {
      deepStrictEqual([Kiln, Loom, Oven, Press].map(lead),
        ['`fire`', '`bake`', '`char`, and add what its body requires', '`add`'], target)
      deepStrictEqual(Kiln.rows.map((row) => row[3]), ['file', 'clay', 'what the body requires', 'none'], target)
      deepStrictEqual([Kiln, Loom, Oven, Press].map(({ code }) => /example_\w+/.exec(code!)?.[0]),
        [undefined, 'example_clay', undefined, 'example_file'], target)
    }
  })


  test('says of a shared name, of a raw body and of a file what only their entities need', async () => {
    for (const [target, sections] of Object.entries(await written(actionEntities()))) {
      const saying = (words: string) => Object.entries(sections)
        .filter(([, section]) => line(section).includes(words)).map(([name]) => name)
      deepStrictEqual(saying('Where several endpoints share a name'), ['Roster'], target)
      deepStrictEqual(saying('A call of `append` sends its body unencoded, as `text/plain`: pass it as `$body`, '),
        ['Note'], target)
      deepStrictEqual(saying('A call of `upload` sends its data as multipart parts, as `multipart/form-data`. ' +
        'The field `file` carries a file: pass a'), ['Scan'], target)
      deepStrictEqual(saying('A call of'), ['Note', 'Scan'], target)
      // The component's own words, which a target replaces with how its caller builds one.
      deepStrictEqual(saying('pass a binary source'), [], target)
    }
  })


  test('is named by the README of the target and of the repository', async () => {
    const files = await generated(actionEntities())
    const flat = (file: string) => files[file].replace(/\s+/g, ' ')
    for (const target of targets) {
      for (const name of Object.keys(ROWS)) {
        ok(flat(target + '/README.md').includes('`' + name + '` ' + SENTENCE), target + ' ' + name)
      }
      ok(!flat(target + '/README.md').includes('`Console` ' + SENTENCE), target)
    }
    ok(flat('README.md').includes(SUMMARY), 'README.md')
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
