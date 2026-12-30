
import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'

import * as struct from '@voxgig/struct'

import { configDefinition } from '../dist/sdkgen'

import { schema } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')


// Load a shipped template module. Type-only imports (`../types`) vanish in
// the transpile; value imports are shimmed, or else loaded from the sibling
// templates.
function loadTemplate(rel: string, shims: Record<string, any> = {}): any {
  const file = Path.join(TM, rel)
  const js = transform(readFileSync(file, 'utf8'), {
    transforms: ['typescript', 'imports'],
    filePath: file,
  }).code

  const req = (p: string) => {
    for (const key of Object.keys(shims)) {
      if (p === key || p.endsWith(key)) {
        return shims[key]
      }
    }
    return p.startsWith('.') ? loadTemplate(
      Path.relative(TM, Path.resolve(Path.dirname(file), p)) + Path.extname(file), shims) : require(p)
  }

  const mod: any = { exports: {} }
  const fn = new Function('exports', 'require', 'module', '__dirname', '__filename', js)
  fn(mod.exports, req, mod, Path.dirname(file), file)
  return mod.exports
}


const IMPL: [string, any, any][] = [
  [
    'ts',
    loadTemplate('ts/src/utility/PrepareQueryUtility.ts', { '../types': {}, '../Schema': schema() }).prepareQuery,
    loadTemplate('ts/src/utility/TransformRequestUtility.ts', { '../types': {}, '../Schema': schema() })
      .transformRequest,
  ],
  [
    'js',
    loadTemplate('js/src/utility/PrepareQueryUtility.js', { '../Schema': schema() }).prepareQuery,
    loadTemplate('js/src/utility/TransformRequestUtility.js', { '../Schema': schema() }).transformRequest,
  ],
]


const utility = {
  struct,
  makeError: (_ctx: any, err: any) => { throw err },
}


function queryCtx(reqmatch: any, params: string[] = ['id']) {
  return { utility, point: { params }, reqmatch }
}


function bodyCtx(reqdata: any, req: any = '`reqdata`') {
  return { utility, spec: {}, point: { transform: { req } }, reqdata }
}


describe('actionstrip: the $action selector never reaches the wire', () => {

  for (const [lang, prepareQuery, transformRequest] of IMPL) {

    test(lang + ': prepareQuery drops $action and keeps the other match keys', () => {
      const reqmatch = { $action: 'archive', id: 'i1', page: 2, q: 'x' }
      const before = JSON.stringify(reqmatch)

      const query = prepareQuery(queryCtx(reqmatch))

      deepStrictEqual(query, { page: 2, q: 'x' })
      strictEqual(JSON.stringify(reqmatch), before, 'reqmatch was mutated')
    })


    test(lang + ': prepareQuery without $action is unchanged', () => {
      deepStrictEqual(prepareQuery(queryCtx({ id: 'i1', page: 2 })), { page: 2 })
      deepStrictEqual(prepareQuery(queryCtx({})), {})
    })


    test(lang + ': transformRequest drops $action from the body via the spec path', () => {
      const reqdata = { $action: 'merge', name: 'n', nested: { $action: 'kept' } }
      const before = JSON.stringify(reqdata)

      const body = transformRequest(bodyCtx(reqdata))

      deepStrictEqual(body, { name: 'n', nested: { $action: 'kept' } })
      ok(!Object.prototype.hasOwnProperty.call(body, '$action'))
      strictEqual(JSON.stringify(reqdata), before, 'reqdata was mutated')
    })


    test(lang + ': transformRequest drops $action from a function transform too', () => {
      const reqform = (ctx: any) => ({ ...ctx.reqdata, extra: true })
      const body = transformRequest(bodyCtx({ $action: 'merge', name: 'n' }, reqform))

      deepStrictEqual(body, { name: 'n', extra: true })
    })


    test(lang + ': transformRequest keeps a header argument out of the body', () => {
      const reqdata = { name: 'n', idempotency_key: 'k' }
      const before = JSON.stringify(reqdata)
      const args = { header: [{ name: 'idempotency_key', orig: 'Idempotency-Key' }] }
      const plain: any = bodyCtx(reqdata)
      plain.point.args = args
      deepStrictEqual(transformRequest(plain), { name: 'n' })
      const wrapped: any = bodyCtx(reqdata, { thing: '`reqdata`' })
      wrapped.point.args = args
      deepStrictEqual(transformRequest(wrapped), { thing: { name: 'n' } })
      strictEqual(JSON.stringify(reqdata), before, 'reqdata was mutated')
    })


    test(lang + ': transformRequest keeps a cookie argument out of the body', () => {
      const reqdata = { name: 'n', session_id: 's1' }
      const plain: any = bodyCtx(reqdata)
      plain.point.args = { cookie: [{ name: 'session_id', orig: 'SESSIONID' }] }
      deepStrictEqual(transformRequest(plain), { name: 'n' })
    })


    test(lang + ': transformRequest keeps a query argument out of the body', () => {
      const reqdata = { name: 'n', api_key: 'x' }
      const before = JSON.stringify(reqdata)
      const ctx: any = bodyCtx(reqdata)
      ctx.point.args = { query: [{ name: 'api_key', orig: 'apiKey' }] }
      deepStrictEqual(transformRequest(ctx), { name: 'n' })
      strictEqual(JSON.stringify(reqdata), before, 'reqdata was mutated')
    })


    test(lang + ': transformRequest keeps a path argument out of the body', () => {
      const reqdata = { name: 'n', id: 'i1', thing_id: 'i1' }
      const before = JSON.stringify(reqdata)
      const args = { params: [{ name: 'id', orig: 'thingId' }], path: [{ name: 'id' }, { name: 'thing_id' }] }
      const plain: any = bodyCtx(reqdata)
      plain.point.args = args
      deepStrictEqual(transformRequest(plain), { name: 'n' })
      const wrapped: any = bodyCtx(reqdata, { thing: '`reqdata`' })
      wrapped.point.args = args
      deepStrictEqual(transformRequest(wrapped), { thing: { name: 'n' } })
      strictEqual(JSON.stringify(reqdata), before, 'reqdata was mutated')
    })


    test(lang + ': transformRequest keeps an argument its point marks as a field', () => {
      const reqdata = { name: 'n', locale: 'en', session_id: 's1' }
      for (const kind of ['header', 'cookie', 'query']) {
        const ctx: any = bodyCtx(reqdata)
        ctx.point.args = { [kind]: [
          { name: 'locale', orig: 'Locale', field: true },
          { name: 'session_id', orig: 'SESSIONID' },
        ] }
        deepStrictEqual(transformRequest(ctx), { name: 'n', locale: 'en' }, kind)
      }
    })


    test(lang + ': transformRequest leaves a body without $action alone', () => {
      const same = (ctx: any) => ctx.reqdata
      const reqdata = { name: 'n' }
      strictEqual(transformRequest(bodyCtx(reqdata, same)), reqdata, 'no copy when nothing to strip')
      deepStrictEqual(transformRequest(bodyCtx({ name: 'n' })), { name: 'n' })
      deepStrictEqual(transformRequest(bodyCtx([1, 2], same)), [1, 2])
      strictEqual(transformRequest(bodyCtx('s', same)), 's')
    })
  }
})


// An update whose `version` is read-only and `hidden` inactive, beside the
// writable `title`, `locale`, `theme` and `lang`, several of them routed too.
// `more` replaces parts of the point, `op` names the operation it belongs to,
// and `field` the record field the entity keeps its identity in.
function updatePoint(bf?: any, more: any = {}, op = 'update', field = 'id'): any {
  const arg = (k: string, n: string, or = n) => ({ k, n, or, t: '`$STRING`' })
  const model = {
    const: { Name: 'Marker' },
    main: {
      kit: {
        config: { headers: {} },
        info: { servers: [{ url: 'https://api.test' }] },
        entity: {
          thing: {
            name: 'thing',
            id: { name: 'id', field },
            fields: {
              id: { n: 'id' }, title: { n: 'title' }, locale: { n: 'locale' },
              theme: { n: 'theme' }, lang: { n: 'lang' },
              version: { n: 'version', ro: true }, hidden: { n: 'hidden', a: false },
              ...('id' === field ? {} : { [field]: { n: field } }),
            },
            op: {
              [op]: {
                name: op, points: [{
                  m: 'PUT', o: '/things/{id}', s: [{ lit: 'things' }, { var: 'id' }],
                  g: {
                    params: [arg('param', 'id')],
                    header: [arg('header', 'locale', 'X-Locale'), arg('header', 'trace', 'X-Trace')],
                    cookie: [arg('cookie', 'theme')],
                    query: [arg('query', 'lang'), arg('query', 'version'), arg('query', 'hidden')],
                  },
                  t: { req: '`reqdata`', res: '`body`' },
                  ...(undefined === bf ? {} : { bf }),
                  ...more,
                }],
              },
            },
          },
        },
      },
    },
  }
  return configDefinition(model as any).def.entity.thing.op[op].points[0]
}


function marked(point: any): string[] {
  return ['header', 'cookie', 'query'].flatMap((kind) =>
    (point.args[kind] || []).filter((arg: any) => true === arg.field).map((arg: any) => arg.name))
}


describe('actionstrip: the config marks a routed argument the body keeps', () => {

  test('a bf list marks what the JSON body declares, less a read-only field', () => {
    deepStrictEqual(marked(updatePoint(['lang', 'title', 'trace', 'version'])), ['trace', 'lang'])
  })


  test('a bf list marks a name it lists, an inactive field included', () => {
    deepStrictEqual(marked(updatePoint(['hidden', 'title'])), ['hidden'])
  })


  test('bf false marks no routed argument', () => {
    deepStrictEqual(marked(updatePoint(false)), [])
  })


  test('without bf every active field is marked, less a read-only one', () => {
    deepStrictEqual(marked(updatePoint()), ['locale', 'theme', 'lang'])
  })


  for (const [lang, , transformRequest] of IMPL) {
    test(lang + ': a field the body does not keep goes out as its argument alone', () => {
      const ctx: any = bodyCtx({
        id: 't1', title: 'x', locale: 'en', theme: 'dark', lang: 'fr', version: '2', trace: 't1',
      })
      ctx.point.args = updatePoint(['lang', 'title', 'version']).args
      deepStrictEqual(transformRequest(ctx), { title: 'x', lang: 'fr' })
    })
  }
})


describe('actionstrip: the config names the path parameters a body leaves out', () => {

  const left = (...args: Parameters<typeof updatePoint>) =>
    (updatePoint(...args).args.path || []).map((arg: any) => arg.name)
  const params = (...names: string[]) => ({
    g: { params: names.map((n) => ({ k: 'param', n, or: n, t: '`$STRING`' })) },
  })


  test('a parameter the JSON body does not declare is left out', () => {
    deepStrictEqual(left(['title']), ['id'])
    deepStrictEqual(left(false), ['id'])
  })


  test('a parameter the JSON body declares too is kept', () => {
    deepStrictEqual(left(['id', 'title']), [])
  })


  test('without bf an active field is kept, and a name that is no field is left out', () => {
    deepStrictEqual(left(undefined, params('id', 'group_id')), ['group_id'])
    deepStrictEqual(left(undefined, params('hidden', 'version')), ['hidden', 'version'])
  })


  test('a parameter that a form does not declare is left out, and one that it does is kept', () => {
    const form = (kind: string, ...names: string[]) =>
      ({ rb: { kind, media: 'x/y', fields: names.map((name) => ({ name })) } })
    for (const kind of ['form', 'multipart']) {
      deepStrictEqual(left(undefined, form(kind, 'title')), ['id'], kind)
      deepStrictEqual(left(undefined, form(kind, 'id', 'title')), [], kind)
      deepStrictEqual(left(undefined, { ...form(kind, 'lo[cale]'), ...params('id', 'locale') }), ['id'], kind)
      deepStrictEqual(left(undefined, form(kind)), [], kind + ' that names no field')
    }
    deepStrictEqual(marked(updatePoint(undefined, form('form', 'lang', 'title'))), ['lang'])
  })


  test('the record field an entity keeps its identity in is left out beside the parameter', () => {
    deepStrictEqual(left(['title'], {}, 'update', 'thing_id'), ['id', 'thing_id'])
    deepStrictEqual(left(['thing_id', 'title'], {}, 'update', 'thing_id'), ['id'])
  })


  test('a parameter the request transform reads is kept', () => {
    deepStrictEqual(left(['title'], { t: { req: { ref: '`reqdata.id`' }, res: '`body`' } }), [])
  })


  test('a match and a GraphQL call have no such list', () => {
    for (const op of ['load', 'list', 'remove']) {
      deepStrictEqual(left(['title'], {}, op), [], op)
    }
    deepStrictEqual(left(['title'], { k: 'graphql' }), [])
  })


  for (const op of ['create', 'update', 'patch']) {
    test('a ' + op + ' leaves its path parameter out', () => {
      deepStrictEqual(left(['title'], {}, op), ['id'])
    })
  }
})


// A point whose definition declares no request body (`nb`) sends one only
// where the call gives a name that is none of the operation's arguments.
describe('actionstrip: a point that declares no request body', () => {

  const bodiless = (more: any = {}, op = 'update', field = 'id') =>
    updatePoint(undefined, { nb: true, ...more }, op, field)

  test('the config gives its body no kind, and says nothing without the mark', () => {
    for (const op of ['create', 'update', 'patch', 'load', 'list', 'remove']) {
      deepStrictEqual(bodiless({}, op).body, { kind: 'none' }, op)
    }
    strictEqual(updatePoint().body, undefined)
    strictEqual(updatePoint(undefined, { nb: false }).body, undefined)
    strictEqual(bodiless({ k: 'graphql' }).body, undefined)
  })


  test('the config marks no argument as a field of the body', () => {
    deepStrictEqual(marked(bodiless()), [])
    const left = (point: any) => (point.args.path || []).map((arg: any) => arg.name)
    deepStrictEqual(left(bodiless()), ['id'])
    deepStrictEqual(left(bodiless({}, 'update', 'thing_id')), ['id', 'thing_id'])
    for (const op of ['load', 'list', 'remove']) {
      deepStrictEqual(bodiless({}, op).fields || [], [], op)
    }
  })


  for (const [lang, , transformRequest] of IMPL) {
    const shims = { '../types': {}, '../Schema': schema() }
    const { prepareBody } = loadTemplate(lang + '/src/utility/PrepareBodyUtility.' + lang, shims)
    const { makeFetchDef } = loadTemplate(lang + '/src/utility/MakeFetchDefUtility.' + lang, shims)

    const send = (reqdata: any, over: any = {}, input = 'data') => {
      const ctx: any = {
        utility: { ...utility, transformRequest, makeUrl: () => 'https://api.test/things/t1' },
        op: { name: 'update', input },
        spec: {
          method: over.method ?? 'PUT',
          headers: { 'Content-Type': 'application/json', 'x-client': 'c1', ...over.headers },
        },
        point: over.point ?? bodiless(),
        ctrl: over.ctrl ?? {},
        result: {},
        ['data' === input ? 'reqdata' : 'reqmatch']: reqdata,
      }
      const body = ctx.spec.body = prepareBody(ctx)
      return { body, headers: makeFetchDef(ctx).headers }
    }
    const ARGS = { id: 't1', locale: 'en', trace: 't1', theme: 'dark', lang: 'fr', version: '2' }

    test(lang + ': arguments alone send no body, and no content type in any case', () => {
      deepStrictEqual(send(ARGS), { body: undefined, headers: { 'x-client': 'c1' } })
      deepStrictEqual(send({ ...ARGS, $action: 'close' }), { body: undefined, headers: { 'x-client': 'c1' } })
      deepStrictEqual(send({}), { body: undefined, headers: { 'x-client': 'c1' } })
      deepStrictEqual(send(ARGS, {}, 'match'), { body: undefined, headers: { 'x-client': 'c1' } })
    })


    test(lang + ': the content type a call passes itself stays without a body', () => {
      deepStrictEqual(send(ARGS, { headers: { 'Content-Type': 'text/plain' },
        ctrl: { headers: { 'Content-Type': 'text/plain' } } }),
      { body: undefined, headers: { 'Content-Type': 'text/plain', 'x-client': 'c1' } })
      const point = bodiless()
      point.args.header.push({ kind: 'header', name: 'sent_as', orig: 'content-type' })
      deepStrictEqual(send({ ...ARGS, sent_as: 'text/csv' }, { point, headers: { 'Content-Type': 'text/csv' } }),
        { body: undefined, headers: { 'Content-Type': 'text/csv', 'x-client': 'c1' } })
    })


    test(lang + ': a name beyond the arguments is sent, with the content type', () => {
      const headers = { 'Content-Type': 'application/json', 'x-client': 'c1' }
      deepStrictEqual(send({ ...ARGS, title: 'x' }), { body: { title: 'x' }, headers })
      // A falsy value was given all the same.
      deepStrictEqual(send({ ...ARGS, title: null }).body, { title: null })
      deepStrictEqual(send({ ...ARGS, count: 0 }).body, { count: 0 })
    })


    test(lang + ': without the mark an empty object is sent, as before', () => {
      const headers = { 'Content-Type': 'application/json', 'x-client': 'c1' }
      deepStrictEqual(send({ id: 't1' }, { point: updatePoint(['title']) }), { body: {}, headers })
    })


    test(lang + ': a request but a GET or a HEAD states a content type for a body, or where the call passes one', () => {
      const headers = { 'Content-Type': 'application/json', 'x-client': 'c1' }
      const remove = (reqmatch: any, over: any = {}) =>
        send(reqmatch, { point: updatePoint(undefined, {}, 'remove'), method: 'DELETE', ...over }, 'match')
      for (const method of ['DELETE', 'POST', 'PUT', 'PATCH', 'OPTIONS']) {
        deepStrictEqual(remove({ id: 't1' }, { method }), { body: undefined, headers: { 'x-client': 'c1' } }, method)
      }
      for (const method of ['GET', 'HEAD']) {
        deepStrictEqual(remove({ id: 't1' }, { method }), { body: undefined, headers }, method)
      }
      deepStrictEqual(remove({ id: 't1', title: 'x' }, { point: updatePoint(['title'], {}, 'remove') }),
        { body: { title: 'x' }, headers })
      const own = { 'Content-Type': 'text/plain' }
      deepStrictEqual(remove({ id: 't1' }, { headers: own, ctrl: { headers: own } }),
        { body: undefined, headers: { ...headers, ...own } })
    })
  }
})


// Where each SDK target assembles the query and the body. A port that loses
// the strip stops mentioning the selector in that function, and fails here.
// The consumer targets (go-cli, go-mcp, py-data) wrap a sibling and have no
// pipeline of their own.
type Site = [file: string, fn?: string]

const SITES: Record<string, { query: Site, body: Site }> = {
  ts: {
    query: ['ts/src/utility/PrepareQueryUtility.ts'],
    body: ['ts/src/utility/TransformRequestUtility.ts'],
  },
  js: {
    query: ['js/src/utility/PrepareQueryUtility.js'],
    body: ['js/src/utility/TransformRequestUtility.js'],
  },
  go: {
    query: ['go/utility/prepare_query.go'],
    body: ['go/utility/transform_request.go'],
  },
  py: {
    query: ['py/pkg/utility/prepare_query.py'],
    body: ['py/pkg/utility/transform_request.py'],
  },
  rb: {
    query: ['rb/utility/prepare_query.rb'],
    body: ['rb/utility/transform_request.rb'],
  },
  php: {
    query: ['php/utility/PrepareQuery.php'],
    body: ['php/utility/TransformRequest.php'],
  },
  java: {
    query: ['java/utility/PrepareQuery.java'],
    body: ['java/utility/TransformRequest.java'],
  },
  c: {
    query: ['c/utility/prepare_query.c'],
    body: ['c/utility/transform_request.c'],
  },
  csharp: {
    query: ['csharp/utility/PrepareQuery.cs'],
    body: ['csharp/utility/TransformRequest.cs'],
  },
  lua: {
    query: ['lua/utility/prepare_query.lua'],
    body: ['lua/utility/transform_request.lua'],
  },
  perl: {
    query: ['perl/utility/prepare_query.pm'],
    body: ['perl/utility/transform_request.pm'],
  },
  rust: {
    query: ['rust/utility/prepare_query.rs'],
    body: ['rust/utility/transform_request.rs'],
  },
  cpp: {
    query: ['cpp/utility/prepare_query.cpp', 'Value prepareQuery('],
    body: ['cpp/utility/transform_request.cpp', 'Value transformRequest('],
  },
  zig: {
    query: ['zig/core/utility.zig', 'pub fn prepare_query_util('],
    body: ['zig/core/utility.zig', 'pub fn transform_request_util('],
  },
  swift: {
    query: ['swift/Sources/ProjectNameSDK/utility/Prepare.swift', 'func prepareQueryUtil('],
    body: ['swift/Sources/ProjectNameSDK/utility/ResultUtil.swift', 'func transformRequestUtil('],
  },
  kotlin: {
    query: ['kotlin/utility/PrepareQuery.kt', 'fun prepareQuery('],
    body: ['kotlin/utility/TransformRequest.kt', 'fun transformRequest('],
  },
  scala: {
    query: ['scala/utility/Prepare.scala', 'def prepareQuery('],
    body: ['scala/utility/Transform.scala', 'def transformRequest('],
  },
  elixir: {
    query: ['elixir/lib/projectname/prepare_query.ex', 'def prepare_query_impl('],
    body: ['elixir/lib/projectname/transform_request.ex', 'def transform_request_impl('],
  },
  clojure: {
    query: ['clojure/src/sdk/core.clj', '(defn u-prepare-query'],
    body: ['clojure/src/sdk/core.clj', '(defn u-transform-request'],
  },
  ocaml: {
    query: ['ocaml/sdk_prepare_query.ml', 'let prepare_query_util '],
    body: ['ocaml/sdk_transform_request.ml', 'let transform_request_util '],
  },
}

const SDK_TARGETS = [
  'ts', 'js', 'go', 'py', 'php', 'rb', 'lua', 'csharp', 'java', 'kotlin',
  'scala', 'swift', 'rust', 'c', 'cpp', 'zig', 'perl', 'clojure', 'elixir',
  'ocaml',
]


// A window around the named definition: wide enough to hold the strip helper
// declared beside it, past the typed signatures between them, narrow enough
// to exclude the target's makePoint, which legitimately reads `$action`.
function siteText([file, fn]: Site): string {
  const lines = readFileSync(Path.join(TM, file), 'utf8').split('\n')
  if (null == fn) {
    return lines.join('\n')
  }
  const at = lines.findIndex((l) => l.includes(fn))
  ok(-1 < at, file + ': function not found: ' + fn)
  return lines.slice(Math.max(0, at - 60), at + 60).join('\n')
}


describe('actionstrip: every SDK target strips the selector', () => {

  test('the site table covers exactly the SDK targets', () => {
    deepStrictEqual(Object.keys(SITES).sort(), [...SDK_TARGETS].sort())
  })


  for (const lang of SDK_TARGETS) {
    test(lang + ': transform-request builds the body without the header arguments', () => {
      ok(/\bheader\b/.test(siteText(SITES[lang].body)),
        lang + ': ' + SITES[lang].body[0] + ' never reads the header arguments')
    })

    test(lang + ': transform-request builds the body without the query arguments', () => {
      const text = siteText(SITES[lang].body)
      ok(/call[_-]?args/i.test(text) && /["']query["']/.test(text),
        lang + ': ' + SITES[lang].body[0] + ' never leaves the query arguments out')
    })

    test(lang + ': transform-request builds the body without the path arguments', () => {
      ok(/\bheader\W+cookie\W+query\W+path\b/.test(siteText(SITES[lang].body)),
        lang + ': ' + SITES[lang].body[0] + ' never leaves the path arguments out')
    })

    test(lang + ': transform-request keeps an argument its point marks as a field', () => {
      ok(/["']field["']|\.field\b/.test(siteText(SITES[lang].body)),
        lang + ': ' + SITES[lang].body[0] + ' never reads the field marker on an argument')
    })

    test(lang + ': prepare-query and transform-request both mention $action', () => {
      const site = SITES[lang]
      ok(siteText(site.query).includes('$action'),
        lang + ': ' + site.query[0] + ' no longer strips $action from the query')
      ok(siteText(site.body).includes('$action'),
        lang + ': ' + site.body[0] + ' no longer strips $action from the body')
    })
  }
})


// Where each target builds a request body.
const BODY_SITES: Record<string, Site> = {
  ts: ['ts/src/utility/PrepareBodyUtility.ts'],
  js: ['js/src/utility/PrepareBodyUtility.js'],
  go: ['go/utility/prepare_body.go'],
  py: ['py/pkg/utility/prepare_body.py'],
  rb: ['rb/utility/prepare_body.rb'],
  php: ['php/utility/PrepareBody.php'],
  java: ['java/utility/PrepareBody.java'],
  c: ['c/utility/prepare_body.c'],
  csharp: ['csharp/utility/PrepareBody.cs'],
  lua: ['lua/utility/prepare_body.lua'],
  perl: ['perl/utility/prepare_body.pm'],
  rust: ['rust/utility/prepare_body.rs'],
  cpp: ['cpp/utility/prepare_body.cpp', 'Value prepareBody('],
  zig: ['zig/core/utility.zig', 'pub fn prepare_body_util('],
  swift: ['swift/Sources/ProjectNameSDK/utility/Prepare.swift', 'func prepareBodyUtil('],
  kotlin: ['kotlin/utility/PrepareBody.kt', 'fun prepareBody('],
  scala: ['scala/utility/Prepare.scala', 'def prepareBody('],
  elixir: ['elixir/lib/projectname/prepare_body.ex', 'defp match_body('],
  clojure: ['clojure/src/sdk/core.clj', '(defn- match-body '],
  ocaml: ['ocaml/sdk_prepare_body.ml', 'let prepare_body_util '],
}


// Where each target builds the fetch definition, and settles the content type.
const FETCH_SITES: Record<string, Site> = {
  ts: ['ts/src/utility/MakeFetchDefUtility.ts'],
  js: ['js/src/utility/MakeFetchDefUtility.js'],
  go: ['go/utility/make_fetch_def.go'],
  py: ['py/pkg/utility/make_fetch_def.py'],
  rb: ['rb/utility/make_fetch_def.rb'],
  php: ['php/utility/MakeFetchDef.php'],
  java: ['java/utility/MakeFetchDef.java'],
  c: ['c/utility/make_fetch_def.c'],
  csharp: ['csharp/utility/MakeFetchDef.cs'],
  lua: ['lua/utility/make_fetch_def.lua'],
  perl: ['perl/utility/make_fetch_def.pm'],
  rust: ['rust/utility/make_fetch_def.rs'],
  cpp: ['cpp/utility/make_fetch_def.cpp'],
  zig: ['zig/core/utility.zig', 'fn drop_unused_type('],
  swift: ['swift/Sources/ProjectNameSDK/utility/Make.swift', 'func dropUnusedType('],
  kotlin: ['kotlin/utility/MakeFetchDef.kt'],
  scala: ['scala/utility/Make.scala', 'def dropUnusedType('],
  elixir: ['elixir/lib/projectname/make_fetch_def.ex'],
  clojure: ['clojure/src/sdk/core.clj', '(defn- drop-unused-type! '],
  ocaml: ['ocaml/sdk_make_fetch_def.ml'],
}


describe('actionstrip: every SDK target keeps an undeclared body off the wire', () => {

  // Those whose rule stands too far from the match body to share its window.
  const UNDECLARED: Record<string, Site> = {
    elixir: ['elixir/lib/projectname/prepare_body.ex'],
    clojure: ['clojure/src/sdk/core.clj', '(defn- undeclared-body '],
  }

  test('the fetch site table covers exactly the SDK targets', () => {
    deepStrictEqual(Object.keys(FETCH_SITES).sort(), [...SDK_TARGETS].sort())
  })

  for (const lang of SDK_TARGETS) {
    test(lang + ': prepare-body reads the kind that declares none', () => {
      ok(/["']none["']/.test(siteText(UNDECLARED[lang] ?? BODY_SITES[lang])),
        lang + ': ' + BODY_SITES[lang][0] + ' sends an undeclared body')
    })

    test(lang + ': the fetch definition of a request without a body reads the call\'s own headers', () => {
      const text = siteText(FETCH_SITES[lang])
      ok(/["']GET["']/.test(text) && /["']HEAD["']/.test(text) && /["']content-type["']/.test(text),
        lang + ': ' + FETCH_SITES[lang][0] + ' states a content type without a body')
      ok(/own[_-]?names/i.test(text),
        lang + ': ' + FETCH_SITES[lang][0] + ' drops a content type the call passes itself')
    })
  }
})


// A list, load or remove routed to POST sends the fields its point lists in
// the body, and the query leaves them out; the media probe checks the wire.
describe('actionstrip: every SDK target sends a match op its body fields', () => {

  test('the body site table covers exactly the SDK targets', () => {
    deepStrictEqual(Object.keys(BODY_SITES).sort(), [...SDK_TARGETS].sort())
  })

  for (const lang of SDK_TARGETS) {
    test(lang + ': prepare-body reads the point fields', () => {
      ok(/["']fields["']|\.fields\b|:fields\b/.test(siteText(BODY_SITES[lang])),
        lang + ': ' + BODY_SITES[lang][0] + ' never reads the fields a point lists')
    })

    test(lang + ': prepare-query leaves the point fields out', () => {
      ok(/["']fields["']|\.fields\b|:fields\b/.test(siteText(SITES[lang].query)),
        lang + ': ' + SITES[lang].query[0] + ' never leaves the point fields out')
    })
  }
})
