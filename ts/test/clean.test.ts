import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok, throws } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { Aontu } from 'aontu'
import * as struct from '@voxgig/struct'

import { CLEAN_DEFAULTS, sandboxLoad, schema, struct as vendored } from './featureharness'
import { API_MODEL, makeModel } from './generateharness'
import { configDefinition } from '../dist/sdkgen'
import { applyFacts, fact } from '../dist/helpers/facts'
import { optionSpec, optionTable } from '../dist/helpers/optspec'


// The shipped ts clean utility, run for real against a case table (the
// resultcontract pattern): what every port must reproduce, in data.

const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')
const MODEL = Path.resolve(__dirname, '..', 'model', 'sdkgen.aontu')

const MASK = '[redacted]'


function loadClean(mod: any = schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } })): any {
  return sandboxLoad(Path.join(TM, 'ts', 'src', 'utility', 'CleanUtility.ts'), {
    '../types': {},
    '../Schema': mod,
    './MediaUtility': sandboxLoad(Path.join(TM, 'ts', 'src', 'utility', 'MediaUtility.ts'), {}),
  })
}


function loadCleanJs(mod: any = schema({ OPTSPEC: { clean: CLEAN_DEFAULTS } })): any {
  return sandboxLoad(Path.join(TM, 'js', 'src', 'utility', 'CleanUtility.js'), {
    '../Schema': mod,
    './MediaUtility': sandboxLoad(Path.join(TM, 'js', 'src', 'utility', 'MediaUtility.js'), {}),
  })
}


// fetch rejects a timed-out or aborted request with a DOMException, and a
// third-party error class may define its message without `configurable`.
const ERROR_SHAPES: Record<string, () => any> = {
  'a DOMException, whose message is a getter with no setter': () =>
    new DOMException('timed out sending SECRET-abc123', 'TimeoutError'),
  'an Error whose own message is writable but not configurable': () =>
    Object.defineProperty(new Error(), 'message', {
      value: 'timed out sending SECRET-abc123', writable: true }),
}


function loadMakeError(lang: string): { cleanmod: any, makeError: any } {
  const cleanmod = 'ts' === lang ? loadClean() : loadCleanJs()
  const { makeError } = sandboxLoad(
    Path.join(TM, lang, 'src', 'utility', 'MakeErrorUtility.' + lang), {
      '../types': {},
      '../Result': { Result: class { } },
      './CleanUtility': cleanmod,
      './StructUtility': { clone: struct.clone, delprop: struct.delprop },
    })
  return { cleanmod, makeError }
}


// The client half of the option spec the shipped option records assemble.
function clientOptspec(): any {
  const errs: any[] = []
  const base: any = new Aontu().generate(readFileSync(MODEL, 'utf8'), { path: MODEL, errs })
  strictEqual(errs.length, 0, 'model errors: ' + errs.map((e: any) => e.msg).join(' | '))
  const model = applyFacts({ name: 'demo', main: { kit: { option: base.main.kit.option } } })
  const { feature, ...client } = fact(model.main.kit, 'optspec')
  return client
}


const ctxerror = (code: string, msg: string) => Object.assign(new Error(msg), { code })


// A context carrying a clean registry, as makeOptions leaves it.
function ctxWith(mod: any, over?: any, values?: string[]): any {
  const ctx = { cleancfg: mod.makeCleanConfig({ ...CLEAN_DEFAULTS, ...(over || {}) }) }
  for (const v of values || []) mod.cleanAdd(ctx, v)
  return ctx
}


describe('clean: the shipped ts utility', () => {

  test('the harness defaults are the model defaults', () => {
    const OPTSPEC = clientOptspec()
    for (const load of [loadClean, loadCleanJs]) {
      deepStrictEqual(load(schema({ OPTSPEC })).cleanDefaults(), CLEAN_DEFAULTS)
    }
  })


  test('a registered value is masked wherever it appears in a string', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, {}, ['SECRET-abc123'])
    strictEqual(mod.clean(ctx, 'token SECRET-abc123 here'), 'token ' + MASK + ' here')
    strictEqual(mod.clean(ctx, 'twice SECRET-abc123 SECRET-abc123'), 'twice ' + MASK + ' ' + MASK)
    strictEqual(mod.clean(ctx, 'nothing here'), 'nothing here')
  })


  test('the encoded forms travel with the value', () => {
    const mod = loadClean()
    const raw = 'k"e/y+SECRET'
    const ctx = ctxWith(mod, {}, [raw])
    strictEqual(mod.clean(ctx, 'Basic ' + Buffer.from(raw).toString('base64')), 'Basic ' + MASK)
    strictEqual(mod.clean(ctx, '?api_key=' + encodeURIComponent(raw)), '?api_key=' + MASK)
    strictEqual(mod.clean(ctx, JSON.stringify({ k: raw })), '{"k":"' + MASK + '"}')
  })


  test('longer values win, so a prefix of one secret cannot break another', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, {}, ['SECRET', 'SECRET-LONGER'])
    strictEqual(mod.clean(ctx, 'SECRET-LONGER and SECRET'), MASK + ' and ' + MASK)
  })


  test('a value shorter than min is not registered', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, {}, ['abc'])
    strictEqual(mod.clean(ctx, 'abc abc'), 'abc abc')
    const ctx2 = ctxWith(mod, { min: 2 }, ['abc'])
    strictEqual(mod.clean(ctx2, 'abc abc'), MASK + ' ' + MASK)
    // makeOptions refuses any other type; here it reads as the default.
    const ctx3 = ctxWith(mod, { min: '2' }, ['abc'])
    strictEqual(mod.clean(ctx3, 'abc abc'), 'abc abc')
  })


  test('mask and hint are configurable', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, { mask: '***', hint: 3 }, ['SECRET-abc123'])
    strictEqual(mod.clean(ctx, 'SECRET-abc123'), '***123')
    strictEqual(mod.clean(ctx, { apikey: 'plain-value-xyz' }).apikey, '***xyz')
  })


  test('a sensitive key masks its value by normalised containment', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod)
    const out = mod.clean(ctx, {
      headers: {
        Authorization: 'Bearer whatever',
        'X-Api-Key': 'k1',
        'PRIVATE-TOKEN': 'k2',
        'set-cookie': 'session=1',
        'content-type': 'application/json',
      },
      query: { api_key: 'q1', page: '2' },
      body: { password: 'p', passwd: 'p', client_secret: 's', signature: 'sig', refresh: 'r', name: 'n' },
      nested: [{ refresh_token: 'r' }, { token: 't', ok: true }],
    })
    deepStrictEqual(out, {
      headers: {
        Authorization: MASK, 'X-Api-Key': MASK, 'PRIVATE-TOKEN': MASK, 'set-cookie': MASK,
        'content-type': 'application/json',
      },
      query: { api_key: MASK, page: '2' },
      body: { password: MASK, passwd: MASK, client_secret: MASK, signature: MASK, refresh: MASK, name: 'n' },
      nested: [{ refresh_token: MASK }, { token: MASK, ok: true }],
    })
  })


  test('a sensitive key masks a non-string value too', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod)
    deepStrictEqual(mod.clean(ctx, { token: 12345, secret: { inner: 'x' }, n: 7 }),
      { token: MASK, secret: MASK, n: 7 })
  })


  test('the copy is plain data and the live object is untouched', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, {}, ['SECRET-abc123'])
    class Spec { headers: any = { authorization: 'Bearer SECRET-abc123' }; fn() { return 1 } }
    const spec = new Spec()
    const out = mod.clean(ctx, spec)
    strictEqual(out.headers.authorization, MASK)
    strictEqual(spec.headers.authorization, 'Bearer SECRET-abc123')
    strictEqual(out.fn, undefined)
    strictEqual(Object.getPrototypeOf(out), Object.prototype)
  })


  test('toJSON is honoured and a cycle is cut', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, {}, ['SECRET-abc123'])
    const entity: any = { _client: {}, toJSON() { return { id: 'e1', note: 'SECRET-abc123' } } }
    entity._client.entity = entity
    const out = mod.clean(ctx, { entity })
    deepStrictEqual(out, { entity: { id: 'e1', note: MASK } })

    const loop: any = { a: 'SECRET-abc123' }
    loop.self = loop
    deepStrictEqual(mod.clean(ctx, loop), { a: MASK, self: '[circular]' })
  })


  test('an Error is cleaned in place: message, stack and own properties', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, {}, ['SECRET-abc123'])
    const err: any = new Error('failed with SECRET-abc123')
    err.spec = { headers: { authorization: 'Bearer SECRET-abc123' } }
    err.detail = 'SECRET-abc123'
    const out = mod.clean(ctx, err)
    strictEqual(out, err)
    strictEqual(err.message, 'failed with ' + MASK)
    ok(!String(err.stack).includes('SECRET-abc123'))
    strictEqual(err.spec.headers.authorization, MASK)
    strictEqual(err.detail, MASK)
  })


  for (const lang of ['ts', 'js']) {
    for (const [shape, make] of Object.entries(ERROR_SHAPES)) {
      test(lang + ': ' + shape + ' is cleaned in place', () => {
        const mod = 'ts' === lang ? loadClean() : loadCleanJs()
        const ctx = ctxWith(mod, {}, ['SECRET-abc123'])
        const err = make()
        const name = err.name
        strictEqual(mod.clean(ctx, err), err)
        strictEqual(err.name, name)
        strictEqual(err.message, 'timed out sending ' + MASK)
      })
    }
  }


  test('non-string scalars pass through', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod)
    strictEqual(mod.clean(ctx, 42), 42)
    strictEqual(mod.clean(ctx, true), true)
    strictEqual(mod.clean(ctx, null), null)
    strictEqual(mod.clean(ctx, undefined), undefined)
  })


  test('active false returns the value untouched', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, { active: false }, ['SECRET-abc123'])
    const val = { authorization: 'SECRET-abc123' }
    strictEqual(mod.clean(ctx, val), val)
  })


  test('a context without options still masks by the schema defaults', () => {
    const mod = loadClean()
    deepStrictEqual(mod.clean({}, { apikey: 'k1', name: 'n' }), { apikey: MASK, name: 'n' })
  })


  test('a context without options reads each default where its option record puts it', () => {
    const { mask, ...rest } = CLEAN_DEFAULTS
    const moved = schema({ OPTSPEC: { clean: rest, redact: { mask: '#' + mask } } })
    moved.OPTION = { ...moved.OPTION, 'clean.mask': { ...moved.OPTION['clean.mask'], path: 'redact.mask' } }
    for (const load of [loadClean, loadCleanJs]) {
      deepStrictEqual(load(moved).clean({}, { apikey: 'k1', name: 'n' }), { apikey: '#' + MASK, name: 'n' })
    }
  })


  test('cleanKey answers the key rule and values register once', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod)
    ok(mod.cleanKey(ctx, 'X-Api-Key'))
    ok(mod.cleanKey(ctx, 'refresh_token'))
    ok(!mod.cleanKey(ctx, 'content-type'))
    ok(!mod.cleanKey(ctx, 0))
    mod.cleanAdd(ctx, 'SECRET-abc123')
    mod.cleanAdd(ctx, 'SECRET-abc123')
    const values = ctx.cleancfg.values
    strictEqual(values.filter((v: string) => 'SECRET-abc123' === v).length, 1)
    ok(values.includes(Buffer.from('SECRET-abc123').toString('base64')))
  })


  test('a registered value used as a property name is masked, collisions kept', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, {}, ['ZZVAL-abc123', 'ZZVAL-xyz789'])
    const out = mod.clean(ctx, { 'ZZVAL-abc123': 1, 'ZZVAL-xyz789': 2, plain: 3 })
    deepStrictEqual(out, { [MASK]: 1, [MASK + '#1']: 2, plain: 3 })

    const err: any = new Error('boom')
    err['ZZVAL-abc123'] = 'x'
    mod.clean(ctx, err)
    ok(!Object.keys(err).includes('ZZVAL-abc123'))
    strictEqual(err[MASK], 'x')
  })


  test('cleanAddSensitive registers every scalar under a sensitive name, at any depth', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod)
    mod.cleanAddSensitive(ctx, {
      apikey: { value: 'NESTED-SECRET-1' },
      headers: { 'X-Api-Token': ['LISTED-SECRET-2'] },
      secret: 123456789,
      name: 'not-a-secret',
    })
    const values = ctx.cleancfg.values
    ok(values.includes('NESTED-SECRET-1'))
    ok(values.includes('LISTED-SECRET-2'))
    ok(values.includes('123456789'))
    ok(!values.includes('not-a-secret'))

    const loop: any = { token: 'LOOP-SECRET-3' }
    loop.self = loop
    mod.cleanAddSensitive(ctx, loop)
    ok(values.includes('LOOP-SECRET-3'))
  })


  test('a feature name is not a field name: the secrets feature settings stay plain', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod)
    mod.cleanAddSensitive(ctx, {
      feature: { secrets: { provider: 'filestore', path: '/etc/app', token: 'FEATURE-TOKEN-4' } },
    })
    const values = ctx.cleancfg.values
    ok(!values.includes('filestore'))
    ok(!values.includes('/etc/app'))
    ok(values.includes('FEATURE-TOKEN-4'))
  })


  test('cleanValues reads the strings of a list, and nothing else', () => {
    for (const mod of [loadClean(), loadCleanJs()]) {
      deepStrictEqual(mod.cleanValues(['x', 1, 'y']), ['x', 'y'])
      deepStrictEqual(mod.cleanValues('a1234,b5678'), [])
      deepStrictEqual(mod.cleanValues(undefined), [])
    }
  })
})


// What an answer names for one call, such as a signed URL, ends with it: the
// client's registry is searched by every later call.
describe('clean: what one call masks beside the client', () => {

  for (const [lang, load] of Object.entries({ ts: loadClean, js: loadCleanJs })) {
    test(lang + ': a value of a call is masked for it alone, and the client keeps none', () => {
      const mod = load()
      const client = ctxWith(mod, {}, ['CLIENT-abc123'])
      const kept = [...client.cleancfg.values]
      const call = { ...client, out: {} as any }
      const other = { ...client, out: {} as any }
      mod.cleanAddCall(call, 'CALL-s3cr/t+xyz')

      const text = 'raw CALL-s3cr/t+xyz, encoded ' + encodeURIComponent('CALL-s3cr/t+xyz') + ', CLIENT-abc123'
      strictEqual(mod.clean(call, text), 'raw ' + MASK + ', encoded ' + MASK + ', ' + MASK)
      strictEqual(mod.clean(other, text), text.replace('CLIENT-abc123', MASK))
      strictEqual(mod.cleanSecret(call, 'x-note', 'v1 CALL-s3cr/t+xyz'), true)
      strictEqual(mod.cleanSecret(other, 'x-note', 'v1 CALL-s3cr/t+xyz'), false)
      deepStrictEqual(client.cleancfg.values, kept)
    })

    test(lang + ': the longest value wins, whichever of the two holds it', () => {
      const mod = load()
      for (const [client, call] of [['SECRET-abc', 'SECRET-abc123'], ['SECRET-abc123', 'SECRET-abc']]) {
        const ctx = { ...ctxWith(mod, {}, [client]), out: {} }
        mod.cleanAddCall(ctx, call)
        strictEqual(mod.clean(ctx, 'x SECRET-abc123 y'), 'x ' + MASK + ' y')
      }
    })

    test(lang + ': a value shorter than min is not registered; with no call to hold it, the client does', () => {
      const mod = load()
      const ctx = { ...ctxWith(mod, { min: 6 }), out: {} }
      mod.cleanAddCall(ctx, 'short')
      strictEqual(mod.clean(ctx, 'a short word'), 'a short word')
      const none = ctxWith(mod)
      mod.cleanAddCall(none, 'SECRET-abc123')
      strictEqual(mod.clean(none, 'x SECRET-abc123'), 'x ' + MASK)
    })
  }
})


// A signed link to a file is a capability under an ordinary name, so the
// config says where an entity's answers may hold one.
describe('clean: a link to a file that an answer hands out', () => {
  const LINK = 'https://files.example.test/e1/audio.mp3?sig=aB3%2Fx+9&exp=60'
  const PAGE = 'https://www.example.test/episodes/e1?from=feed'
  const escaped = (text: string) => text.split('/').join('\\/').split('&').join('\\u0026')
  const CONFIG = { entity: { episode: { links: ['header:location', 'upload.url', 'url'] }, note: {} } }

  // A call of an operation of that entity, with what it holds so far.
  const callOf = (mod: any, parts: any, over?: any, values?: string[]): any =>
    ({ ...ctxWith(mod, over, values), out: {}, config: CONFIG, entity: { name: 'episode', _data: {} }, ...parts })
  const answered = (body: any) => ({ result: { body, resdata: body, text: JSON.stringify(body) } })

  const HOLDERS: { name: string, parts: any }[] = [
    { name: 'the record of an answer', parts: answered({ id: 'e1', url: LINK }) },
    { name: 'a record in an envelope', parts: answered({ data: { id: 'e1', url: LINK }, ok: true }) },
    { name: 'a record of a list', parts: answered([{ id: 'e0' }, { id: 'e1', url: LINK }]) },
    { name: 'the entities of a list', parts: { result: { resdata: [{ _data: { url: LINK } }] } } },
    { name: 'a map in the record', parts: answered({ id: 'e1', upload: { url: LINK, method: 'PUT' } }) },
    { name: 'the entity, from an earlier call', parts: { entity: { name: 'episode', _data: { url: LINK } } } },
    { name: 'the data of the request', parts: { reqdata: { url: LINK } } },
    { name: 'a header of the answer', parts: { response: { headers: new Headers({ Location: LINK }) } } },
    { name: 'a header map of the answer', parts: { response: { headers: { Location: LINK } } } },
    { name: 'an event stream', parts: { result: { body: { $body: 'data: ' + JSON.stringify({ url: LINK }) + '\n\n' },
      text: 'data: ' + JSON.stringify({ url: LINK }) + '\n\n' } } },
    { name: 'an answer that is no JSON', parts: { result: { text: JSON.stringify({ url: LINK, id: 1 }).slice(0, -1) } } },
    { name: 'an answer that no result is made of yet', parts: { response: { headers: {}, body: JSON.stringify({ url: LINK }) } } },
    { name: 'an answer that is no JSON, under a name written with an escape',
      parts: { result: { text: JSON.stringify({ url: LINK, id: 1 }).replace('url', '\\u0075rl').slice(0, -1) } } },
  ]

  const TEXTS: { name: string, text: string, want: string }[] = [
    { name: 'by itself', text: LINK, want: MASK },
    { name: 'in a sentence', text: 'GET ' + LINK + ', then ' + LINK + '.', want: 'GET ' + MASK + ', then ' + MASK + '.' },
    { name: 'in brackets and quotes', text: '<' + LINK + '> "' + LINK + '" (' + LINK + ')', want: '<' + MASK + '> "' + MASK + '" (' + MASK + ')' },
    { name: 'with more behind it', text: LINK + '&part=2', want: MASK + '&part=2' },
    { name: 'percent-encoded in another URL', text: 'https://proxy.test/?to=' + encodeURIComponent(LINK) + '&n=1',
      want: 'https://proxy.test/?to=' + MASK + '&n=1' },
    { name: 'in base64', text: 'Basic ' + Buffer.from(LINK).toString('base64') + ',', want: 'Basic ' + MASK + ',' },
    { name: 'in JSON', text: JSON.stringify({ link: LINK, id: 'e1' }), want: JSON.stringify({ link: MASK, id: 'e1' }) },
    { name: 'in JSON whose slashes and ampersands are escaped',
      text: '{"url":"' + escaped(LINK) + '","id":"e1"}', want: '{"url":"' + MASK + '","id":"e1"}' },
    { name: 'beside another URL', text: PAGE + ' ' + LINK, want: PAGE + ' ' + MASK },
    { name: 'the URL of its file without what signs it', text: LINK.split('?')[0], want: LINK.split('?')[0] },
  ]

  for (const [lang, load] of Object.entries({ ts: loadClean, js: loadCleanJs })) {
    for (const { name, parts } of HOLDERS) {
      test(lang + ': held by ' + name + ', it leaves in no form', () => {
        const mod = load()
        const ctx = callOf(mod, parts)
        for (const { text, want } of TEXTS) strictEqual(mod.clean(ctx, text), want)

        const shown = JSON.stringify(mod.clean(ctx, { ...parts, note: PAGE }))
        ok(!shown.includes('sig='), shown)
        ok(shown.includes(PAGE), shown)
      })
    }

    for (const { name, text } of TEXTS) {
      test(lang + ': ' + name + ', it stays readable where clean is off, and in a call of another entity', () => {
        const mod = load()
        const parts = answered({ url: LINK })
        strictEqual(mod.clean(callOf(mod, parts, { active: false }), text), text)
        strictEqual(mod.clean(callOf(mod, { ...parts, entity: { name: 'note', _data: {} } }), text), text)
      })
    }

    test(lang + ': the bytes of a file are not searched for one', () => {
      const mod = load()
      const read = (type: string, point?: any) => mod.clean(callOf(mod, {
        point, response: { headers: { 'content-type': type }, body: JSON.stringify({ url: LINK }) } }), 'GET ' + LINK)
      strictEqual(read('application/json'), 'GET ' + MASK)
      strictEqual(read('image/png'), 'GET ' + LINK)
      strictEqual(read('text/plain', { response: { binary: true } }), 'GET ' + LINK)
    })

    test(lang + ': the text of an answer whose link is still to be taken is described', () => {
      const mod = load()
      const text = JSON.stringify({ url: LINK, fields: { policy: 'eyJ-stated' } })
      const response = { headers: { 'content-type': 'application/json' }, body: text }
      const shown = (parts: any) => mod.clean(callOf(mod, { response, ...parts }), { response }).response.body
      const transfer = { answered: () => { } }
      deepStrictEqual(shown({ transfer, result: {} }), { binary$: 'bytes', type: 'application/json' })
      strictEqual(shown({ transfer, result: { body: JSON.parse(text) } }), text.replace(LINK, MASK))
      strictEqual(shown({ transfer: {}, result: {} }), text.replace(LINK, MASK))
    })

    test(lang + ': the client and the call register none, and a later call without it shows the text', () => {
      const mod = load()
      const ctx = callOf(mod, answered({ url: LINK }))
      strictEqual(mod.clean(ctx, LINK), MASK)
      deepStrictEqual([ctx.cleancfg.values, ctx.out], [[], {}])
      strictEqual(mod.clean({ ...ctx, result: undefined }, LINK), LINK)
    })

    test(lang + ': a link that begins as another does is masked whole', () => {
      const mod = load()
      const ctx = callOf(mod, answered([{ url: LINK }, { url: LINK + '&v=2' }, { url: 'https://files.example.test/e2' }]))
      strictEqual(mod.clean(ctx, LINK + '&v=2 ' + LINK + ' https://files.example.test/e2, https://files.example.test/e3'),
        MASK + ' ' + MASK + ' ' + MASK + ', https://files.example.test/e3')
    })

    test(lang + ': a secret in a link, or a part of its host, hides neither the link nor what follows it', () => {
      const mod = load()
      for (const value of ['aB3%2Fx+9', 'https://', 'example', LINK.slice(0, -1), LINK + '&n=1', '"url":"' + LINK]) {
        const ctx = callOf(mod, answered({ url: LINK }), {}, [value])
        const { text } = mod.clean(ctx, { text: 'at ' + LINK + ' and ' + LINK + ', {"url":"' + LINK + '"}' })
        strictEqual(text.replace(/"url":"\[redacted\]/, MASK), 'at ' + MASK + ' and ' + MASK + ', {' + MASK + '"}', value)
      }
    })

    test(lang + ': a field with the name of a link, at a place the model does not name, stays readable', () => {
      const mod = load()
      const body = { id: 'e1', upload: { url: LINK }, size: 3 }
      const config = { entity: { episode: { links: ['upload.url'] } } }
      const ctx = callOf(mod, { ...answered({ ...body, url: PAGE }), config })
      const text = JSON.stringify({ ...body, url: PAGE })
      strictEqual(mod.clean(ctx, text), text.replace(LINK, MASK))
      strictEqual(mod.clean(ctx, 'GET ' + PAGE), 'GET ' + PAGE)
    })

    test(lang + ': a link without a host is masked where it stands alone', () => {
      const mod = load()
      const ctx = callOf(mod, answered({ url: '/files/e1?sig=aB3' }))
      strictEqual(mod.clean(ctx, '/files/e1?sig=aB3'), MASK)
      strictEqual(mod.clean(ctx, '{"url":"/files/e1?sig=aB3","path":"/files/e1"}'), '{"url":"' + MASK + '","path":"/files/e1"}')
      strictEqual(mod.clean(ctx, '{"url":"\\/files\\/e1?sig=aB3"}'), '{"url":"' + MASK + '"}')
      const cut = '{"id":"e1","url":"/files/e1?sig=a'
      strictEqual(mod.clean(callOf(mod, { result: { text: cut } }), cut), '{"id":"e1","url":"' + MASK)
    })

    test(lang + ': a link that holds many URLs is masked where it stands alone', () => {
      const mod = load()
      const many = (urls: number) => 'https://a.test/?next='.repeat(urls) + 'x'
      for (const [urls, sentence] of [[8, 'GET ' + MASK], [9, 'GET ' + many(9)]] as [number, string][]) {
        const ctx = callOf(mod, answered({ url: many(urls) }))
        strictEqual(mod.clean(ctx, 'GET ' + many(urls)), sentence)
        strictEqual(mod.clean(ctx, many(urls)), MASK)
        strictEqual(mod.clean(ctx, JSON.stringify({ note: many(urls) })), '{"note":"' + MASK + '"}')
      }
    })

    test(lang + ': a link made of URL starts costs no more than its length', () => {
      const mod = load()
      const run = 'https://'.repeat(16000)
      const ctx = callOf(mod, answered([{ url: run + 'z' }, { note: run }]))
      const start = performance.now()
      mod.clean(ctx, ctx.result)
      ok(performance.now() - start < 3000, 'took ' + (performance.now() - start) + ' ms')
    })

    test(lang + ': the letters of a scheme may each be a capital', () => {
      const mod = load()
      for (const scheme of ['http', 'https']) {
        for (let capital = 0; capital < 1 << scheme.length; capital++) {
          const link = [...scheme].map((c, i) => capital >> i & 1 ? c.toUpperCase() : c).join('') + LINK.slice(5)
          const ctx = callOf(mod, answered({ url: link }))
          for (const form of [link, encodeURIComponent(link), Buffer.from(link).toString('base64')]) {
            strictEqual(mod.clean(ctx, 'GET ' + form + ' failed'), 'GET ' + MASK + ' failed', link)
          }
        }
      }
    })

    test(lang + ': an answer cut at any place says no more of a link than the whole one', () => {
      const mod = load()
      const text = '{"id":"e1","url":"' + escaped(LINK) + '","n":1}'
      for (let end = 0; end <= text.length; end++) {
        const cut = text.slice(0, end)
        const got = mod.clean(callOf(mod, { result: { text: cut } }), { text: cut }).text
        ok(!got.includes('sig='), cut + ' reads ' + got)
      }
    })

    test(lang + ': what is no link under that name hides no word', () => {
      const mod = load()
      for (const url of ['none', 'pending', '', null, 7, true, ['x'], { of: 'none' }]) {
        const ctx = callOf(mod, answered({ url, id: 'e1' }))
        strictEqual(mod.clean(ctx, 'none pending 7 x'), 'none pending 7 x', JSON.stringify(url))
      }
    })

    test(lang + ': a header that holds a link, or JSON with a sensitive name, is a secret', () => {
      const mod = load()
      const ctx = callOf(mod, answered({ url: LINK }))
      strictEqual(mod.cleanSecret(ctx, 'x-source', LINK), true)
      strictEqual(mod.cleanSecret(ctx, 'x-source', PAGE), false)
      strictEqual(mod.cleanSecret(ctx, 'x-note', '{"password":"p1"}'), true)
      strictEqual(mod.cleanSecret(ctx, 'x-note', '{"title":"p1"}'), false)
      strictEqual(mod.cleanSecret(callOf(mod, answered({ url: LINK }), { active: false }), 'x-source', LINK), true)
    })

    test(lang + ': records that hold each other are walked once', () => {
      const mod = load()
      const one: any = { id: 'e1', url: LINK }
      const two: any = { id: 'e2', of: one }
      one.next = two
      const ctx = callOf(mod, { result: { body: two, resdata: two } })
      deepStrictEqual(mod.clean(ctx, { text: LINK, one }), { text: MASK, one: { id: 'e1', url: MASK, next: { id: 'e2', of: '[circular]' } } })
    })
  }
})


// An answer's text is kept beside the body parsed from it, so a field that
// is masked in the one by its name is masked in the other, where it stands.
// JSON strings around a text, one in the other, their escapes as short as a hostile writer makes them.
function nested(text: string, depth: number): string {
  return 0 === depth ? text
    : nested('"' + text.replace(/\\/g, '\\u005c').replace(/"/g, '\\u0022') + '"', depth - 1)
}


describe('clean: JSON inside a text', () => {

  const CASES: { name: string, text: string, want: string }[] = [
    { name: 'a string', text: '{"access_token":"tok-1","id":1}', want: '{"access_token":"[redacted]","id":1}' },
    { name: 'the name in any case, with - and _', text: '{"X-Api_KEY":"k1"}', want: '{"X-Api_KEY":"[redacted]"}' },
    { name: 'a number', text: '{"pin_token": 1234 }', want: '{"pin_token": "[redacted]" }' },
    { name: 'a boolean', text: '{"token":true,"ok":true}', want: '{"token":"[redacted]","ok":true}' },
    { name: 'a list, whole', text: '{"tokens":["a",{"b":"]"}],"n":[1,2]}', want: '{"tokens":"[redacted]","n":[1,2]}' },
    { name: 'a map, whole', text: '{"credential":{"user":"u\\"}","n":{}},"z":0}', want: '{"credential":"[redacted]","z":0}' },
    { name: 'an empty string', text: '{"token":""}', want: '{"token":"[redacted]"}' },
    { name: 'a null stays', text: '{"token":null,"key": null}', want: '{"token":null,"key": null}' },
    { name: 'at any depth', text: '[{"user":{"name":"n","password":"p"}}]',
      want: '[{"user":{"name":"n","password":"[redacted]"}}]' },
    { name: 'the rest as it was written', want: '{ "n" : 12345678901234567890, "s": "a\\/b\\u00e9",\n\t"apikey" : "[redacted]", "x": 1.50e0 }',
      text: '{ "n" : 12345678901234567890, "s": "a\\/b\\u00e9",\n\t"apikey" : "k", "x": 1.50e0 }' },
    { name: 'a name written with an escape', text: '{"access\\u005ftoken":"t"}', want: '{"access\\u005ftoken":"[redacted]"}' },
    { name: 'a value that ends in an escape', text: '{"token":"a\\\\","id":"b"}', want: '{"token":"[redacted]","id":"b"}' },
    { name: 'JSON in a JSON string', text: '{"note":"{\\"password\\":\\"p\\",\\"a\\":1}"}',
      want: '{"note":"{\\"password\\":\\"[redacted]\\",\\"a\\":1}"}' },
    { name: 'JSON in it twice over', text: JSON.stringify({ a: JSON.stringify({ b: JSON.stringify({ token: 't' }) }) }),
      want: JSON.stringify({ a: JSON.stringify({ b: JSON.stringify({ token: MASK }) }) }) },
    { name: 'a text cut inside a value', text: '{"a":1,"access_token":"tok-cana', want: '{"a":1,"access_token":"[redacted]"' },
    { name: 'a text cut inside a map', text: '{"credential":{"user":"u"', want: '{"credential":"[redacted]"' },
    { name: 'a text cut after the colon', text: '{"token": ', want: '{"token": ' },
    { name: 'an event stream', text: 'event: a\ndata: {"token":"t1"}\n\ndata: {"id":"t2"}\n',
      want: 'event: a\ndata: {"token":"[redacted]"}\n\ndata: {"id":"t2"}\n' },
    { name: 'a list of JSON lines', text: '{"token":"t1"}\n{"token":"t2","id":3}\n',
      want: '{"token":"[redacted]"}\n{"token":"[redacted]","id":3}\n' },
    { name: 'a text around it', text: 'got {"secret":"s"} from the server', want: 'got {"secret":"[redacted]"} from the server' },
    { name: 'a text that quotes it', text: 'the body is "{"token":"t","id":"a"}", not text',
      want: 'the body is "{"token":"[redacted]","id":"a"}", not text' },
    { name: 'a lone quote before it', text: 'a 5" pipe: {"id":"b","tokens":["t"]}', want: 'a 5" pipe: {"id":"b","tokens":"[redacted]"}' },
    { name: 'a string that begins with a colon', text: '{"a":["x",":y"],"token":"t"}', want: '{"a":["x",":y"],"token":"[redacted]"}' },
    { name: 'a name that begins with a colon', text: '{"a":"hi",":token":"t",":":"u"}', want: '{"a":"hi",":token":"[redacted]",":":"u"}' },
    { name: 'JSON as a name', text: '{"{\\"note\\":{\\"cookie\\":\\"c\\"}}":1}',
      want: '{"{\\"note\\":{\\"cookie\\":\\"[redacted]\\"}}":"[redacted]"}' },
    { name: 'an odd quote and an escape before it', text: '5" \\u0041 "token":"t"', want: '5" \\u0041 "token":"[redacted]"' },
    { name: 'a text cut inside JSON in a JSON string', text: '{"note":"{\\"password\\":\\"p1', want: '{"note":"{\\"password\\":\\"[redacted]\\""' },
    { name: 'no field at all', text: 'the "token" is said: "x", not "key"', want: 'the "token" is said: "x", not "key"' },
    { name: 'a lone quote', text: 'a " and "token', want: 'a " and "token' },
    { name: 'a quote at the end', text: 'a "b" "', want: 'a "b" "' },
    { name: 'an escape that is none', text: '"a\\x" {"token":"t"}', want: '"a\\x" {"token":"[redacted]"}' },
  ]

  for (const [lang, load] of Object.entries({ ts: loadClean, js: loadCleanJs })) {
    for (const { name, text, want } of CASES) {
      test(lang + ': ' + name, () => {
        const mod = load()
        const ctx = ctxWith(mod)
        strictEqual(mod.clean(ctx, text), want)
        deepStrictEqual(mod.clean(ctx, { result: { text } }), { result: { text: want } })
        strictEqual(mod.clean(ctx, want), want, 'cleaned again, it changed')
        strictEqual(mod.clean(ctxWith(mod, { active: false }), text), text)
      })
    }

    test(lang + ': the text says what the cleaned structure says', () => {
      const mod = load()
      const ctx = ctxWith(mod, { hint: 2 }, ['REGISTERED-1/2'])
      for (const val of [
        { data: [{ id: 'a', nextPageToken: 'p-1234567', tags: ['x', 'y'], note: null }], total: 1 },
        [[], {}, '', { key: { deep: ['v'] }, cookie: false, refresh: 0, plain: 'say "token": "t"' }],
        { echo: 'Bearer REGISTERED-1/2', deep: { 'REGISTERED-1/2': 'as a name' }, authorization: 'Bearer abcdef' },
      ]) {
        for (const indent of [0, 2]) {
          deepStrictEqual(JSON.parse(mod.clean(ctx, JSON.stringify(val, null, indent))), mod.clean(ctx, val))
        }
      }
    })

    // Any name and any text, a registered value as either: a mask must hide no field from the search.
    test(lang + ': the text says what the structure says, whatever names and values it holds', () => {
      const KEYFILE = '{"type":"sa","private_key":"K1K1","id":"p-9"}'
      const VALUES = ['token', 'pass', 'my"token', 'REG/istered"1', 'one\ntwo"', KEYFILE]
      const NAMES = ['id', '', ' ', ':', ': ', '"', '\\', 'x:y', 'a"b', ':token', '{token', '[token":', 'my"token', 'bypass',
        'access_token', 'X-Api-Key', '{"password":"CANARY"}', '{"n":1}', 'REG/istered"1']
      const TEXTS = ['', 'v', ':', ' : "x"', ',', '","', '":"', '\\', '\\"', 'token', 'null', 'say "token": "t"', 'a/b', 'é\u0001',
        '[{]}', 'my"token', 'REG/istered"1', 'one\ntwo"', 'one\\ntwo\\"', KEYFILE, JSON.stringify(KEYFILE)]
      const mod = load()
      let seed = 7
      const upto = (n: number) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff, (seed >> 8) % n)
      const pick = (from: string[]) => from[upto(from.length)]
      const make = (depth: number, secret: boolean): any => {
        const kind = upto(3 < depth ? 4 : 8)
        if (0 === kind) return upto(1000) / 8
        if (1 === kind) return [true, false, null][upto(3)]
        if (kind < 4) return (secret ? 'CANARY' : pick(TEXTS)) + pick(TEXTS)
        if (4 === kind) return Array.from({ length: upto(4) }, () => make(depth + 1, secret))
        if (5 === kind && !secret) return JSON.stringify(make(depth + 1, false))
        return Object.fromEntries(Array.from({ length: upto(4) }, () => pick(NAMES))
          .map((name) => [name, make(depth + 1, secret || /token|key|password/i.test(name))]))
      }
      let compared = 0
      for (let i = 0; i < 600; i++) {
        const ctx = ctxWith(mod, { hint: [0, 0, 1, 3][upto(4)] }, VALUES.filter(() => 0 === upto(3)))
        const val = make(0, false)
        const text = JSON.stringify(val, null, upto(2))
        const got = mod.clean(ctx, text)
        ok(!got.includes('CANA'), text + ' reads ' + got)
        const held = JSON.stringify(mod.clean(ctx, val))
        // Names that mask alike are one in the text and take a counter in the structure.
        if (!held.includes('#1"')) {
          deepStrictEqual(JSON.parse(got), JSON.parse(held), text)
          compared++
        }
      }
      ok(500 < compared, String(compared))
    })

    test(lang + ': a text cut at any place says no more of a value than the whole text', () => {
      const mod = load()
      const ctx = ctxWith(mod)
      const text = JSON.stringify({ id: 'a', token: 'CANARY-1"\\é', note: JSON.stringify({ n: 'x"y', password: 'CANARY-2"\\\u0001/é' }) })
      for (let end = 0; end <= text.length; end++) {
        const got = mod.clean(ctx, text.slice(0, end))
        ok(!got.includes('CANA'), text.slice(0, end) + ' reads ' + got)
      }
    })

    test(lang + ': a registered value is found behind the escapes of a JSON string', () => {
      const mod = load()
      const ctx = ctxWith(mod, {}, ['user/pass+SECRET'])
      strictEqual(mod.clean(ctx, '{"echo":"Basic user\\/pass+SECRET","at":"a\\/b"}'), '{"echo":"Basic [redacted]","at":"a\\/b"}')
      strictEqual(mod.clean(ctx, '{"echo":"user\\u002fpass+SECRET"}'), '{"echo":"[redacted]"}')
    })

    test(lang + ': a registered value hides no name of a field', () => {
      const mod = load()
      const ctx = ctxWith(mod, {}, ['token', 'pass'])
      strictEqual(mod.clean(ctx, '{"token":"t-1","id":"a token"}'), '{"[redacted]":"[redacted]","id":"a [redacted]"}')
      strictEqual(mod.clean(ctx, '{"my_password":"p-1'), '{"my_[redacted]word":"[redacted]"')
      strictEqual(mod.clean(ctx, '{"note":"{\\"token\\":\\"t-1\\"}"}'), '{"note":"{\\"[redacted]\\":\\"[redacted]\\"}"}')
    })

    test(lang + ': a registered value that holds a field is masked whole', () => {
      const mod = load()
      const keyfile = '{"type":"sa","private_key":"K1","id":"p-9"}'
      const ctx = ctxWith(mod, {}, [keyfile, 'x","token":"ab'])
      strictEqual(mod.clean(ctx, 'read ' + keyfile + ', and {"key":"k"}'), 'read [redacted], and {"key":"[redacted]"}')
      strictEqual(mod.clean(ctx, JSON.stringify({ env: 'A=' + keyfile })), '{"env":"A=[redacted]"}')
      strictEqual(mod.clean(ctx, '{"a":"x","token":"abc"}'), '{"a":"[redacted]}')
    })

    test(lang + ': a hint shows the end of a whole value alone', () => {
      const mod = load()
      const ctx = ctxWith(mod, { hint: 3 })
      strictEqual(mod.clean(ctx, '{"token":["a\\\\b","c","FULL"]}'), '{"token":"[redacted]"}')
      strictEqual(mod.clean(ctx, '{"token":{"a":"\\\\","length":9}}'), '{"token":"[redacted]"}')
      strictEqual(mod.clean(ctx, '{"token":"abcdefghij"}'), '{"token":"[redacted]hij"}')
      strictEqual(mod.clean(ctx, '{"token":"abcdefghij'), '{"token":"[redacted]"')
      strictEqual(mod.clean(ctx, '{"token":1234567890}'), '{"token":"[redacted]"}')
    })

    test(lang + ': JSON nested in strings is searched eight strings deep, and masked whole below', () => {
      const mod = load()
      const ctx = ctxWith(mod, { hint: 2 })
      const quoted = (text: string, times: number): string => 0 === times ? text : quoted(JSON.stringify(text), times - 1)
      for (const depth of [1, 7, 8]) {
        strictEqual(mod.clean(ctx, nested('{"token":"t","id":"a"}', depth)), quoted('{"token":"' + MASK + '","id":"a"}', depth))
      }
      for (const depth of [9, 10, 200]) {
        strictEqual(mod.clean(ctx, nested('{"id":"a"}', depth)), quoted(MASK, 9), 'at depth ' + depth)
      }
    })

    test(lang + ': an error that quotes an answer is masked in place', () => {
      const mod = load()
      const err: any = Object.assign(new Error('refused: {"password":"p1"}'), { body: '{"password":"p1","id":7}' })
      strictEqual(mod.clean(ctxWith(mod), err), err)
      strictEqual(err.message, 'refused: {"password":"[redacted]"}')
      strictEqual(err.body, '{"password":"[redacted]","id":7}')
      ok(!err.stack.includes('p1'), err.stack)
    })
  }
})


describe('clean: the error makeError throws', () => {

  for (const lang of ['ts', 'js']) {
    for (const [shape, make] of Object.entries(ERROR_SHAPES)) {
      test(lang + ': ' + shape + ' is prefixed and cleaned, not replaced', () => {
        const { cleanmod, makeError } = loadMakeError(lang)
        const err = make()
        const ctx: any = { ...ctxWith(cleanmod, {}, ['SECRET-abc123']),
          op: { name: 'load' }, ctrl: { throw: true }, spec: {}, result: { err } }
        let thrown: any = null
        try {
          makeError(ctx)
        }
        catch (e: any) {
          thrown = e
        }
        strictEqual(thrown, err)
        strictEqual(err.message, 'ProjectNameSDK: load: timed out sending ' + MASK)
        ok(!String(err.stack).includes('SECRET-abc123'))
        strictEqual(err.status, -1)
      })
    }
  }
})


// An API whose primary scheme is HTTP Basic, as apidef records it.
const BASIC_API = API_MODEL.replace('auth: false', 'auth: true')
const BASIC = "main: kit: info: security: { scheme: 'basicAuth', type: 'http', in: 'header', " +
  "name: 'Authorization', prefix: 'Basic' }\n"


// makeOptions with the option table, spec and config a model generates.
function modelOptions(lang: 'ts' | 'js', extra: string = '', features: string[] = ['test']):
  { cleanmod: any, makeOptions: any, config: any } {
  const model = makeModel(['ts'], undefined, BASIC + extra, features, undefined, BASIC_API)
  model.const = { name: model.name, Name: 'Demo' }
  const config = configDefinition(model, 'ts').def
  const OPTION = Object.fromEntries(optionTable(model, 'ts').map(({ id, ...entry }) => [id, entry]))
  const sch = schema({ OPTION, OPTSPEC: optionSpec(model, 'ts') })
  const dir = Path.join(TM, lang, 'src', 'utility')
  const cleanmod = 'ts' === lang ? loadClean(sch) : loadCleanJs(sch)
  const option = sandboxLoad(Path.join(dir, 'OptionUtility.' + lang), { '../types': {}, '../Schema': sch })
  const { makeOptions } = sandboxLoad(Path.join(dir, 'MakeOptionsUtility.' + lang), {
    '../types': {}, '../Schema': sch, './CleanUtility': cleanmod, './OptionUtility': option })
  return { cleanmod, makeOptions, config }
}


// The struct a generated SDK vendors validates the feature options; the npm peer can lag it.
function construct(made: { makeOptions: any, config: any }, options: any, config: any = made.config): any {
  const ctx: any = { utility: { struct: vendored }, error: ctxerror, config: struct.clone(config), options }
  ctx.options = made.makeOptions(ctx)
  return ctx
}


describe('clean: the registry makeOptions builds', () => {

  test('with no clean block the defaults still register and mask', () => {
    const made = modelOptions('ts')
    for (const block of [{}, { clean: null }]) {
      const ctx = construct(made, {
        username: 'NOCLEAN-KEY-12345', headers: { 'x-api-key': 'NOCLEAN-HDR-67890' }, ...block,
      })
      strictEqual(made.cleanmod.clean(ctx, 'a NOCLEAN-KEY-12345 b NOCLEAN-HDR-67890'), 'a ' + MASK + ' b ' + MASK)
      deepStrictEqual(made.cleanmod.clean(ctx, { authorization: 'Bearer zz' }), { authorization: MASK })
    }
  })


  test('the test feature\'s entity block is not read: entity names and record ids are not field names', () => {
    const made = modelOptions('ts')
    const seed = { token: { TOKEN01: { id: 'TOKEN01', note: 'SEEDED-RECORD-1' } } }
    const plain = 'TOKEN01 SEEDED-RECORD-1'
    for (const feature of [
      { test: { active: true, entity: seed } },
      [{ name: 'test', active: true, entity: seed }],
    ]) {
      const ctx = construct(made, { username: 'ENTITY-KEY-12345', feature })
      strictEqual(made.cleanmod.clean(ctx, plain), plain)
      strictEqual(made.cleanmod.clean(ctx, 'a ENTITY-KEY-12345'), 'a ' + MASK)
    }
  })


  test('rbac\'s rules are not read: their keys name an entity and an operation', () => {
    const made = modelOptions('ts', '', ['test', 'rbac'])
    const rules = { 'token.load': 'RULE-PERMISSION-1', 'secret.remove': 'RULE-PERMISSION-2' }
    const other = { 'token.load': 'OTHER-RULE-3' }
    const plain = 'RULE-PERMISSION-1 RULE-PERMISSION-2'
    for (const feature of [
      { rbac: { active: true, permissions: ['reader'], rules }, zzfeat: { rules: other } },
      [{ name: 'rbac', active: true, permissions: ['reader'], rules }, { name: 'zzfeat', rules: other }],
    ]) {
      const ctx = construct(made, { username: 'RBAC-KEY-12345', feature })
      strictEqual(made.cleanmod.clean(ctx, plain), plain)
      strictEqual(made.cleanmod.clean(ctx, 'b OTHER-RULE-3'), 'b ' + MASK)
      strictEqual(made.cleanmod.clean(ctx, 'a RBAC-KEY-12345'), 'a ' + MASK)
    }
  })


  test('done cleans the caller\'s explain record in place, and prunes err from a copy', () => {
    const cleanmod = loadClean()
    const { done } = sandboxLoad(Path.join(TM, 'ts', 'src', 'utility', 'DoneUtility.ts'), {
      '../types': {}, './CleanUtility': cleanmod })
    for (const active of [true, false]) {
      const err = new Error('boom')
      const result: any = { ok: false, err }
      const spec = { headers: { authorization: 'Bearer LIVE-TOKEN-1' } }
      const explain: any = { result, spec }
      const ctx: any = { ...ctxWith(cleanmod, { active }), result, ctrl: { explain },
        utility: { struct, makeError: (c: any) => c.result.err } }
      strictEqual(done(ctx), err)
      strictEqual(ctx.ctrl.explain, explain)
      strictEqual(result.err, err)
      strictEqual(explain.result.err, undefined)
      strictEqual(explain.spec.headers.authorization, active ? MASK : 'Bearer LIVE-TOKEN-1')
      strictEqual(spec.headers.authorization, 'Bearer LIVE-TOKEN-1')
    }
  })


  test('a refresh token is registered before validation, so a rejection cannot quote it', () => {
    for (const lang of ['ts', 'js'] as const) {
      const made = modelOptions(lang, '', ['test', 'secrets'])
      const exchange = { feature: { secrets: { active: true, exchange: { active: true } } } }
      const ctx = construct(made, { refresh: 'RT-REFRESH-12345', ...exchange })
      strictEqual(made.cleanmod.clean(ctx, 'found map: {refresh:RT-REFRESH-12345}'),
        'found map: {refresh:' + MASK + '}')
      throws(() => construct(made, { refresh: { held: 'RT-REFRESH-12345' }, ...exchange }), (err: any) => {
        strictEqual(err.code, 'options_invalid', err.message)
        ok(!err.message.includes('RT-REFRESH-12345'), err.message)
        return true
      })
      throws(() => construct(made, { feature: { secrets: { active: true,
        exchange: { active: true, refresh: 'RT-REFRESH-12345' } } } }), (err: any) => {
        strictEqual(err.code, 'option_moved', err.message)
        ok(!err.message.includes('RT-REFRESH-12345'), err.message)
        return true
      })
    }
  })


  test('the registry is held beside the options, not in them', () => {
    const made = modelOptions('ts')
    const ctx = construct(made, { username: 'BESIDE-KEY-12345' })
    strictEqual(JSON.stringify(ctx.options).split('BESIDE-KEY-12345').length, 2)
    ok(ctx.cleancfg.values.includes('BESIDE-KEY-12345'))
    strictEqual(made.cleanmod.clean(ctx, 'a BESIDE-KEY-12345'), 'a ' + MASK)
  })


  test('the generated config\'s own clean block is honoured', () => {
    const made = modelOptions('ts')
    const clean = { keys: ['zzsens'], values: ['CONFIG-SEEDED-1'] }
    const config = { ...made.config, options: { ...made.config.options, clean } }
    const ctx = construct(made, { clean: { values: ['CALLER-SEEDED-2'] } }, config)
    strictEqual(made.cleanmod.clean(ctx, 'a CONFIG-SEEDED-1 b CALLER-SEEDED-2'), 'a ' + MASK + ' b ' + MASK)
    deepStrictEqual(made.cleanmod.clean(ctx, { my_zzsens: 'x', other: 'y' }), { my_zzsens: MASK, other: 'y' })
    deepStrictEqual(config.options.clean.values, ['CONFIG-SEEDED-1'])
  })
})


// A project may move a credential to a path no word of clean.keys names: its
// record's secret flag registers it there, before validation and after merge.
describe('clean: a credential registers at the path its record names', () => {

  const MOVED = "main: kit: option: { username: path: 'login.value', password: path: 'login.pass' }\n"

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': the caller\'s credentials are masked', () => {
      const made = modelOptions(lang, MOVED)
      const ctx = construct(made, { login: { value: 'MOVED-KEY-12345', pass: 'MOVED-PASS-67890' } })
      strictEqual(ctx.options.login.value, 'MOVED-KEY-12345')
      strictEqual(made.cleanmod.clean(ctx, 'a MOVED-KEY-12345 b MOVED-PASS-67890'),
        'a ' + MASK + ' b ' + MASK)
    })

    test(lang + ': a credential the config sets there is masked', () => {
      const made = modelOptions(lang, MOVED)
      const config = { ...made.config, options: { ...made.config.options, login: { value: 'CONFIG-KEY-12345' } } }
      const ctx = construct(made, {}, config)
      strictEqual(made.cleanmod.clean(ctx, 'a CONFIG-KEY-12345'), 'a ' + MASK)
    })

    test(lang + ': the validation that rejects a mistyped credential cannot quote it', () => {
      const made = modelOptions(lang, MOVED)
      throws(() => construct(made, { login: { value: { held: 'TYPED-KEY-12345' } } }), (err: any) => {
        strictEqual(err.code, 'options_invalid', err.message)
        ok(!String(err.message).includes('TYPED-KEY-12345'), err.message)
        ok(String(err.message).includes(MASK), err.message)
        return true
      })
    })

    test(lang + ': a clean setting registers nothing where the model moves it', () => {
      const made = modelOptions(lang, "main: kit: option: 'clean.keys': path: 'redact.keys'\n")
      const ctx = construct(made, { redact: { keys: ['key', 'pass'] } })
      strictEqual(made.cleanmod.clean(ctx, 'a key pass b'), 'a key pass b')
      deepStrictEqual(made.cleanmod.clean(ctx, { pass: 'v' }), { pass: MASK })
    })
  }
})


// The transport is handed the body serialised, where clean masks a registered
// secret but not a field by its name, so the cleaned record keeps its size.
describe('clean: the fetch definition in the explain record', () => {

  const FIELD = 'CANARY-PW-j4k8m2n6p0'

  function loadDone(lang: string): { cleanmod: any, done: any, cleanExplain: any } {
    const cleanmod = 'ts' === lang ? loadClean() : loadCleanJs()
    const { done, cleanExplain } = sandboxLoad(
      Path.join(TM, lang, 'src', 'utility', 'DoneUtility.' + lang), {
        '../types': {}, './CleanUtility': cleanmod })
    return { cleanmod, done, cleanExplain }
  }

  function call(cleanmod: any, body: any, sent: any, over?: any) {
    const headers = { 'content-type': 'application/json', authorization: 'Bearer LIVE-TOKEN-1' }
    const fetchdef: any = { url: 'http://h/p', method: 'POST', headers }
    if (undefined !== sent) fetchdef.body = sent
    const result: any = { ok: true, status: 200, resdata: { id: 'p1' } }
    const explain: any = { spec: { method: 'POST', headers, body }, fetchdef, result }
    const ctx: any = { ...ctxWith(cleanmod, over), result, ctrl: { explain },
      utility: { struct, makeError: (c: any) => c.result.err } }
    return { ctx, explain, fetchdef }
  }

  for (const lang of ['ts', 'js']) {
    test(lang + ': a field of the serialised body never leaves, its size does', () => {
      const { cleanmod, done, cleanExplain } = loadDone(lang)
      const body = { password: FIELD, title: 'tÿ' }
      const sent = JSON.stringify(body, null, 2)
      const { ctx, explain, fetchdef } = call(cleanmod, body, sent)
      deepStrictEqual(done(ctx), { id: 'p1' })
      ok(sent.includes(FIELD), 'the transport was not handed the field')
      ok(!JSON.stringify(explain).includes(FIELD), 'the explain record carries the field')
      strictEqual(explain.spec.body.password, MASK)
      deepStrictEqual(explain.fetchdef, {
        url: 'http://h/p', method: 'POST',
        headers: { 'content-type': 'application/json', authorization: MASK },
        bodySize: sent.length,
      })
      // A failed call cleans the record again, from what the first pass left.
      cleanExplain(ctx)
      strictEqual(explain.fetchdef.bodySize, sent.length)
      strictEqual(fetchdef.body, sent)
      strictEqual(fetchdef.headers.authorization, 'Bearer LIVE-TOKEN-1')
    })

    test(lang + ': bytes are sized in bytes, and a call with no body has no size', () => {
      const { cleanmod, done } = loadDone(lang)
      const bytes = call(cleanmod, undefined, new Uint8Array([1, 2, 255, 4]))
      done(bytes.ctx)
      strictEqual(bytes.explain.fetchdef.bodySize, 4)
      ok(!('body' in bytes.explain.fetchdef))
      const none = call(cleanmod, undefined, undefined)
      done(none.ctx)
      ok(!('bodySize' in none.explain.fetchdef))
      ok(!('body' in none.explain.fetchdef))
    })

    test(lang + ': with clean off the record is the live one, field and all', () => {
      const { cleanmod, done } = loadDone(lang)
      const body = { password: FIELD }
      const { ctx, explain, fetchdef } = call(cleanmod, body, JSON.stringify(body), { active: false })
      done(ctx)
      strictEqual(explain.fetchdef, fetchdef)
      ok(JSON.stringify(explain).includes(FIELD), 'clean off should leave the field in the record')
    })
  }
})


describe('clean: the option spec', () => {

  test('the clean block takes lists and integers, and rejects their earlier strings', () => {
    const spec = struct.clone(clientOptspec().clean)

    const good = struct.validate({ keys: ['a', 'b'], values: ['v1'], hint: 2, min: 4 }, spec)
    strictEqual(good.active, true)
    strictEqual(good.mask, MASK)
    strictEqual(good.min, 4)

    for (const bad of [{ active: 'yes' }, { keys: 'a,b' }, { values: 'v1' }, { hint: '2' }, { min: '4' }]) {
      throws(() => struct.validate({ hint: 0, min: 4, ...bad }, struct.clone(spec)), JSON.stringify(bad))
    }
  })
})
