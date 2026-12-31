import { before, describe, test } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import {
  applyFacts, canonToSpec, configDefinition, entityMatchItems, entityOpSpec, entitySlots, listMatchArg, matchArg,
  opTypeShape, pointSelect, requestExampleItems, slotMatchItems,
} from '../dist/sdkgen.js'

import { bundledLanguage, generateFiles, withoutGoColumns, keyedRoutes, makeModel, makeRoot } from './generateharness'


const TS = bundledLanguage('ts')

const KEY = { scheme: 'key', type: 'apiKey', in: 'query', name: 'api_key' }
const arg = (k: string, n: string, more: any = {}) => ({ k, n, or: n, r: true, t: '`$STRING`', ...more })
const key = arg('query', 'api_key')
const sid = arg('cookie', 'sid')
const author = arg('param', 'author_id')

const point = (o: string, exist: string[], g: any = {}, more: any = {}) => ({ m: 'GET', o, g, q: { exist }, ...more })
const TWO = { info: { security: { ...KEY, alternatives: [[{ ...KEY, scheme: 'session', in: 'cookie', name: 'sid' }]] } } }
const nested = point('/authors/{author_id}/books', ['api_key', 'author_id'], { params: [author], query: [key] })
const plain = point('/books', ['api_key'], { query: [key] })
const open = point('/open/books', [])


// The one entity of an API with these points, its facts applied.
function book(opname: string, points: any[], kit: any = {}, id: any = { field: 'id' }): any {
  const model = applyFacts({ name: 'shop', const: { Name: 'Shop' }, main: { kit: {
    info: { security: KEY }, config: {}, ...kit,
    entity: { book: {
      name: 'book', Name: 'Book', id, fields: { title: { n: 'title', t: '`$STRING`', r: true } },
      op: { [opname]: { name: opname, points: structuredClone(points) } },
    } },
  } } } as any)
  return Object.assign(model.main.kit.entity.book, { model })
}

const chosen = (ent: any) => ent.op.list.points.map((pt: any) => pointSelect(pt)?.exist)


describe('what a call chooses a point by', () => {

  test('leaves out what the client sends, beside what the model asks', () => {
    const [pt] = book('list', [nested, plain]).op.list.points
    deepStrictEqual([pt.q, pt.fact], [nested.q, { exist: ['author_id'] }])
    deepStrictEqual(pointSelect(pt), { exist: ['author_id'] })
    deepStrictEqual(pointSelect({ ...pt, q: { ...pt.q, $action: 'mine' } }), { exist: ['author_id'], $action: 'mine' })
    deepStrictEqual([pointSelect(open), pointSelect({}), pointSelect(undefined)], [open.q, undefined, undefined])
  })

  test('is the model\'s own where nothing else tells two points apart', () => {
    deepStrictEqual(chosen(book('list', [nested, plain, open])), [['author_id'], ['api_key'], []])
    // Two that asked for the same are told apart by nothing, with it or without.
    deepStrictEqual(chosen(book('list', [plain, { ...plain, o: '/mine/books' }])), [[], []])
    deepStrictEqual(chosen(book('list', [{ ...plain, q: { ...plain.q, $action: 'mine' } }, open])), [[], []])
    deepStrictEqual(chosen(book('list', [plain, { ...open, a: false }])), [[], []])
  })

  // Of the points a call satisfies equally, the SDK takes the first.
  test('is the model\'s own for a point that would take the calls of a later one', () => {
    const by = arg('query', 'isbn')
    const isbn = point('/books/isbn', ['isbn'], { query: [by] })
    deepStrictEqual(chosen(book('list', [plain, isbn])), [['api_key'], ['isbn']])
    deepStrictEqual(chosen(book('list', [isbn, plain])), [['isbn'], []])
    const keyed = point('/books/isbn', ['api_key', 'isbn'], { query: [key, by] })
    deepStrictEqual(chosen(book('list', [plain, keyed])), [[], ['isbn']])
    deepStrictEqual(chosen(book('list', [plain, { ...isbn, q: { ...isbn.q, $action: 'isbn' } }])), [[], ['isbn']])
  })

  // A path that holds the key's name asks the caller for it.
  test('is the model\'s own for a point that would then equal one of those', () => {
    const path = point('/keys/{api_key}/books', ['api_key', 'sid'], { params: [arg('param', 'api_key')], cookie: [sid] })
    deepStrictEqual(chosen(book('list', [path], TWO)), [['api_key']])
    deepStrictEqual(chosen(book('list', [path, plain, open], TWO)), [['api_key', 'sid'], ['api_key'], []])
  })

  test('holds a name that is an argument of the call too', () => {
    const both = point('/keys/{api_key}/books', ['api_key'], { params: [arg('param', 'api_key')], query: [key] })
    deepStrictEqual(chosen(book('list', [both])), [['api_key']])
  })

  test('leaves out each credential of the API, and a default header', () => {
    const all = point('/books', ['api_key', 'sid', 'x_version'],
      { query: [key], cookie: [sid], header: [arg('header', 'x_version', { or: 'X-Version' })] })
    deepStrictEqual(chosen(book('list', [all], TWO)), [['x_version']])
    deepStrictEqual(chosen(book('list', [all], { config: { headers: { 'x-version': '2' } } })), [['sid']])
  })

  test('holds it where the client sends none', () => {
    const asked = [['api_key', 'author_id'], ['api_key']]
    for (const kit of [{ config: { auth: { active: false } } }, { info: {} }, { info: { auth: false } }]) {
      deepStrictEqual(chosen(book('list', [nested, plain], kit)), asked, JSON.stringify(kit))
    }
  })

  // The SDK takes the point whose path a call names most, and of equals the first.
  test('names what a call gives another point, where that one is passed over', () => {
    const appid = arg('param', 'app_id')
    const id = arg('param', 'id')
    const asks = (...names: string[]) => names.map((name) => arg('query', name))
    const own = point('/apps/{app_id}/books/{id}', ['app_id', 'id'], { params: [appid, id] })
    const typed = point('/apps/{app_id}/reconcile', ['app_id', 'id', 'type'],
      { params: [appid], query: asks('id', 'type') })
    const unless = (opname: string, points: any[]) =>
      book(opname, points).op[opname].points.map((pt: any) => pointSelect(pt)?.unless)

    for (const opname of ['load', 'list', 'remove']) {
      deepStrictEqual(unless(opname, [typed, own]), [undefined, [['type']]])
      deepStrictEqual(unless(opname, [own, typed]), [[['type']], undefined])
    }
    deepStrictEqual(book('remove', [typed, own]).op.remove.points.map(pointSelect),
      [typed.q, { ...own.q, unless: [['type']] }])

    // A field of a write's body may have the name.
    deepStrictEqual(unless('create', [typed, own]), [undefined, undefined])
    // Another action is another call, and an inactive point is none.
    deepStrictEqual(unless('load', [{ ...typed, q: { ...typed.q, $action: 'mine' } }, own]), [undefined, undefined])
    deepStrictEqual(unless('load', [{ ...typed, a: false }, own]), [undefined, undefined])
    // The point takes the name itself.
    const both = { ...own, g: { ...own.g, query: [{ ...asks('type')[0], r: false }] } }
    deepStrictEqual(unless('load', [typed, both]), [undefined, undefined])
    // The other names as much of its path.
    const deeper = point('/apps/{app_id}/{type}/{id}', ['app_id', 'id', 'type'],
      { params: [appid, id, arg('param', 'type')] })
    deepStrictEqual(unless('load', [own, deeper]), [undefined, undefined])
    // A path asks for what it holds, whether the model lists it or not.
    const byid = point('/books/{id}', [], { params: [id] })
    const shelf = point('/shelf/{shelf_id}/top', ['shelf_id'], { params: [arg('param', 'shelf_id')] })
    deepStrictEqual(unless('load', [byid, shelf]), [undefined, undefined])
    // Of equals the first is taken.
    const list = point('/books', [])
    const isbn = point('/books/isbn', ['isbn'], { query: asks('isbn') })
    deepStrictEqual(unless('list', [list, isbn]), [[['isbn']], undefined])
    deepStrictEqual(unless('list', [isbn, list]), [undefined, undefined])
  })

  // The SDK takes a record's identity from the call under its field's name as well.
  test('names the field of the identity, where another point asks for that', () => {
    const own = point('/books/{isbn}', ['id'], { params: [arg('param', 'id', { or: 'isbn' })] })
    const stock = point('/stock', ['isbn'], { query: [arg('query', 'isbn')] })
    const unless = (opname: string, points: any[], id: any = { field: 'isbn', name: 'id' }) =>
      book(opname, points, {}, id).op[opname].points.map((pt: any) => pointSelect(pt)?.unless)

    for (const opname of ['load', 'list', 'remove']) {
      deepStrictEqual(unless(opname, [own, stock]), [[['isbn']], undefined], opname)
      deepStrictEqual(unless(opname, [stock, own]), [undefined, [['isbn']]], opname)
    }
    // An identity under its own name takes no other point's call.
    deepStrictEqual(unless('load', [own, stock], { field: 'id', name: 'id' }), [undefined, undefined])
    deepStrictEqual(unless('load', [own, stock], null), [undefined, undefined])
    // A write may send the name in its body: only a list of the body's fields rules it out.
    deepStrictEqual(unless('update', [own, stock]), [undefined, undefined])
    deepStrictEqual(unless('update', [{ ...own, bf: ['title', 'isbn'] }, stock]), [undefined, undefined])
    deepStrictEqual(unless('update', [{ ...own, bf: ['title'] }, stock]), [[['isbn']], undefined])
  })

  test('is not read from a variable of a GraphQL operation', () => {
    const [pt] = book('list', [{ ...plain, k: 'graphql', gq: { field: 'books' } }]).op.list.points
    deepStrictEqual([pointSelect(pt), pt.g.query[0].fact], [plain.q, undefined])
  })

  test('is the same after a second pass, and follows a client that then sends none', () => {
    const { model } = book('list', [nested, plain])
    const again = () => applyFacts(model).main.kit.entity.book
    deepStrictEqual(chosen(again()), [['author_id'], []])
    model.main.kit.config.auth = { active: false }
    deepStrictEqual(chosen(again()), [['api_key', 'author_id'], ['api_key']])
  })

  // A reader of its own would send a call to another route than the SDK does.
  test('is read by no generator source or bundled component itself', () => {
    const root = Path.resolve(__dirname, '..')
    const helper = Path.join('src', 'helpers', 'sentArg.ts')
    const found: string[] = []
    for (const top of ['src', Path.join('project', '.sdk', 'src', 'cmp')]) {
      const files = (Fs.readdirSync(Path.join(root, top), { recursive: true }) as string[])
        .map((rel) => Path.join(top, rel)).filter((file) => file.endsWith('.ts') && helper !== file)
      ok(20 < files.length, 'too few sources under ' + top + ': ' + files.length)
      for (const file of files) {
        Fs.readFileSync(Path.join(root, file), 'utf8').split('\n').forEach((line, i) => {
          if (/\.q\b(?!\?*\.?\[?'?\$action| && )/.test(line) && !/^\s*(?:\/\/|\*)/.test(line)) {
            found.push(file + ':' + (i + 1) + ': ' + line.trim())
          }
        })
      }
    }
    deepStrictEqual(found, [], 'read what chooses a point through pointSelect')
  })
})


describe('a query parameter that carries the client\'s own credential', () => {

  const items = (ent: any, opname: string) => opTypeShape(ent, opname).items
    .map((it: any) => [it.name, it.optional ? 'optional' : 'required', ...(it.requiredBy ? [it.requiredBy] : [])])

  test('may be left out by its type, in the place it had there', () => {
    deepStrictEqual(items(book('list', [nested, plain]), 'list'),
      [['author_id', 'optional', ['GET /authors/{author_id}/books']], ['api_key', 'optional']])
    const create = { ...plain, m: 'POST', bf: ['title'] }
    deepStrictEqual(items(book('create', [create]), 'create'), [['api_key', 'optional'], ['title', 'required']])
    // One the client sends none for is the caller's to give.
    deepStrictEqual(items(book('list', [plain], { info: {} }), 'list'), [['api_key', 'required']])
  })

  test('is said to be required by a route that it chooses, and is optional all the same', () => {
    deepStrictEqual(items(book('list', [nested, plain, open]), 'list'),
      [['author_id', 'optional', ['GET /authors/{author_id}/books']], ['api_key', 'optional', ['GET /books']]])
    const mine = point('/mine/books', ['api_key', 'sid'], { query: [key], cookie: [sid] })
    deepStrictEqual(items(book('list', [plain, mine], TWO), 'list'),
      [['api_key', 'optional', ['GET /books', 'GET /mine/books']]])
  })

  test('is in no example', () => {
    strictEqual(listMatchArg(TS, book('list', [nested, plain])), '')
    strictEqual(listMatchArg(TS, book('list', [nested])), '{ author_id: "example" }')
    const load = point('/books/{id}', ['api_key', 'id'], { params: [arg('param', 'id')], query: [key] })
    strictEqual(matchArg(TS, book('load', [load]), 'load', 'id', "'b1'"), "{ id: 'b1' }")
    const create = { ...plain, m: 'POST', bf: ['title'] }
    deepStrictEqual(requestExampleItems(book('create', [create]), 'create').map((it: any) => it.name), ['title'])
  })

  const scan: any = point('/books/{id}/scan', ['api_key', 'id', 'sid'],
    { params: [arg('param', 'id')], query: [key], cookie: [sid] },
    { rs: { kind: 'raw', media: 'image/png', binary: true } })
  scan.q.$action = 'scan'

  test('is no choice of a slot\'s route, and its handle\'s match may hold it', () => {
    const names = (items: any[]) => items.map((it: any) => it.name)

    const ent = book('load', [scan])
    deepStrictEqual(pointSelect(ent.op.load.points[0]), { exist: ['id', 'sid'], $action: 'scan' })
    deepStrictEqual(names(slotMatchItems(ent, entitySlots(ent)[0], 'read')), ['id', 'sid'])
    deepStrictEqual(names(entityMatchItems(ent)), ['title', 'id', 'api_key', 'sid'])

    // A cookie the client sends its own credential in is no member of it, as of an operation's type.
    const two = book('load', [scan], TWO)
    deepStrictEqual(pointSelect(two.op.load.points[0]), { exist: ['id'], $action: 'scan' })
    deepStrictEqual(names(slotMatchItems(two, entitySlots(two)[0], 'read')), ['id'])
    deepStrictEqual(names(entityMatchItems(two)), ['title', 'id', 'api_key'])

    // Nor of the data that a create asks for the file with.
    const made = book('create', [{ ...scan, m: 'POST', bf: ['paper'], br: ['paper'] }], TWO)
    deepStrictEqual(pointSelect(made.op.create.points[0]), { exist: ['id'], $action: 'scan' })
    deepStrictEqual(names(slotMatchItems(made, entitySlots(made)[0], 'read')), ['id', 'paper'])
    deepStrictEqual(names(entityMatchItems(made)), ['title', 'id', 'api_key', 'paper'])
  })

  test('is given by no step of a file flow, which gives the rest that its route requires', () => {
    const f = [{ via: 'slot', action: 'scan', dir: 'get', content: 'bytes' }]
    const flow = { FileBookFlow: { entity: 'book', kind: 'file', name: 'FileBookFlow', step: [
      { o: 'load', m: { id: 'book01' }, f },
      { o: 'load', m: { id: 'book01', sid: 'mine' }, f },
      { o: 'load', m: { id: 'book01' } },
    ] } }
    const { model } = book('load', [scan], { flow })
    const given = () => model.main.kit.flow.FileBookFlow.step.map((step: any) => step.m)
    const wants = [{ id: 'book01', sid: 'sid01' }, { id: 'book01', sid: 'mine' }, { id: 'book01' }]
    deepStrictEqual(given(), wants)
    applyFacts(model)
    deepStrictEqual(given(), wants)
  })

  test('is asked for neither by validate nor by the mock', () => {
    const ent = book('list', [nested, plain])
    const optional = canonToSpec('`$STRING`', true)
    deepStrictEqual(entityOpSpec(ent, 'list'), { '`$OPEN`': true, author_id: optional, api_key: optional })
    const { args } = (configDefinition(ent.model) as any).def.entity.book.op.list.points[0]
    deepStrictEqual([...args.params, ...args.query].map((a: any) => [a.name, a.reqd]),
      [['author_id', true], ['api_key', undefined]])
  })
})


describe('the SDK of an API whose every route requires its key', () => {

  const TARGETS = ['ts', 'go', 'py', 'go-cli', 'go-mcp']
  const PLACES: [string, string][] = [['header', 'X-Key'], ['cookie', 'sid'], ['query', 'api_key']]
  const CALLS: [string, string][] = [
    ['README.md', 'await client.Book().list()\n'],
    ['README.md', 'client.Book().load({"id": "example_id"})\n'],
    ['README.md', 'client.Book(nil).List(nil, nil)\n'],
    ['ts/README.md', "client.Book().load({ id: 'example_id' })\n"],
    ['go/README.md', 'client.Book(nil).Create(map[string]any{"title": "example_title"}, nil)\n'],
    ['go-cli/README.md', './demo-cli list book\n'],
    ['go-mcp/README.md', '{ "entity": "book" }\n'],
  ]
  const sdk: Record<string, Record<string, string>> = {}

  before(async () => {
    for (const [place, name] of PLACES) {
      sdk[place] = await generateFiles(makeModel(TARGETS, undefined, keyedRoutes(place, name), ['test']), makeRoot())
    }
  })

  const file = (place: string, path: string): string => {
    ok(null != sdk[place][path], 'no ' + path + ' among ' + Object.keys(sdk[place]).filter((p) => p.endsWith(Path.extname(path))))
    return sdk[place][path]
  }

  for (const [place] of PLACES) {
    test('calls it without one in its documents, from a ' + place, () => {
      for (const [path, call] of CALLS) {
        ok(file(place, path).includes(call), place + ', ' + path + ': no ' + call)
      }
      for (const [path, text] of Object.entries(sdk[place])) {
        ok(!/\.md$|^go-cli\/|^go-mcp\//.test(path) || !/my_key|MyKey/.test(text), path + ' names the key\'s argument')
      }
    })
  }

  test('takes one in the query of a call, by an optional member', () => {
    const member = (path: string, opens: string, closes: string) => {
      const text = withoutGoColumns(file('query', path))
      ok(text.includes(opens), path + ': no ' + opens)
      return text.split(opens)[1].split(closes)[0].split('\n').map((line) => line.trim()).filter((line) => '' !== line)
    }
    deepStrictEqual(member('ts/src/DemoTypes.ts', 'interface BookListMatch {', '}'), ['author_id?: string', 'my_key?: string'])
    deepStrictEqual(member('ts/src/DemoTypes.ts', 'interface BookLoadMatch {', '}'), ['id: string', 'my_key?: string'])
    deepStrictEqual(member('go/entity/types.go', 'type BookLoadMatch struct {', '}'),
      ['Id string `json:"id"`', 'MyKey *string `json:"my_key,omitempty"`'])
    deepStrictEqual(member('py/demo_sdk/demo_types.py', 'class BookListMatch(TypedDict, total=False):', 'class'),
      ['author_id: str', 'my_key: str'])
    for (const place of ['header', 'cookie']) {
      ok(!/my_key|MyKey/.test(file(place, 'ts/src/DemoTypes.ts') + file(place, 'go/entity/types.go')), place)
    }
  })

  // The type of a list whose routes ask for the key holds no field of the record.
  test('refuses what each target\'s validate test sends', async () => {
    const SDKS = ['ts', 'js', 'go', 'py', 'php', 'rb', 'lua', 'csharp', 'java', 'kotlin',
      'scala', 'swift', 'rust', 'c', 'cpp', 'zig', 'perl', 'clojure', 'elixir', 'ocaml']
    const files = await generateFiles(
      makeModel(SDKS, undefined, keyedRoutes('query', 'api_key'), ['test', 'validate']), makeRoot())
    const mistyped = /(list|load|create)\b(?:(?!list\b|load\b|create\b)[^;]){0,90}?\bid\b[^0-9\n]{1,24}\b1\b/gi
    const calls = SDKS.map((target) => [target, ...new Set(Object.keys(files)
      .filter((path) => path.startsWith(target + '/') && !/schema/i.test(path))
      .flatMap((path) => [...files[path].matchAll(mistyped)].map((found) => found[1].toLowerCase())))])
    deepStrictEqual(calls, SDKS.map((target) => [target, 'load']))
  })
})
