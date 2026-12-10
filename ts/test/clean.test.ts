import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok, throws } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { Aontu } from 'aontu'
import * as struct from '@voxgig/struct'

import { CLEAN_DEFAULTS, sandboxLoad, schema } from './featureharness'
import { applyFacts, fact } from '../dist/helpers/facts'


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


// A context carrying a clean registry, as makeOptions leaves it.
function ctxWith(mod: any, over?: any, values?: string[]): any {
  const ctx = { cleancfg: mod.makeCleanConfig({ ...CLEAN_DEFAULTS, ...(over || {}) }) }
  for (const v of values || []) mod.cleanAdd(ctx, v)
  return ctx
}


describe('clean: the shipped ts utility', () => {

  test('the harness defaults are the model defaults', () => {
    deepStrictEqual(clientOptspec().clean, CLEAN_DEFAULTS)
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
    const ctx2 = ctxWith(mod, { min: '2' }, ['abc'])
    strictEqual(mod.clean(ctx2, 'abc abc'), MASK + ' ' + MASK)
  })


  test('mask and hint are configurable', () => {
    const mod = loadClean()
    const ctx = ctxWith(mod, { mask: '***', hint: '3' }, ['SECRET-abc123'])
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


  test('splitvalues reads the comma-separated option and a list alike', () => {
    const mod = loadClean()
    deepStrictEqual(mod.splitvalues('a1234, b5678,,'), ['a1234', 'b5678'])
    deepStrictEqual(mod.splitvalues(['x', 1, 'y']), ['x', 'y'])
    deepStrictEqual(mod.splitvalues(undefined), [])
  })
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


describe('clean: the registry makeOptions builds', () => {

  function loadOptions(extra?: any): { cleanmod: any, makeOptions: any } {
    const OPTSPEC = { ...clientOptspec(), ...(extra || {}) }
    const cleanmod = loadClean()
    const { makeOptions } = sandboxLoad(
      Path.join(TM, 'ts', 'src', 'utility', 'MakeOptionsUtility.ts'), {
        '../types': {},
        '../Schema': schema({ OPTSPEC }),
        './CleanUtility': cleanmod,
      })
    return { cleanmod, makeOptions }
  }


  test('with no clean block the defaults still register and mask', () => {
    const { cleanmod, makeOptions } = loadOptions()
    for (const block of [{}, { clean: null }]) {
      const ctx: any = { utility: { struct }, config: {}, options: {
        apikey: 'NOCLEAN-KEY-12345', headers: { 'x-api-key': 'NOCLEAN-HDR-67890' }, ...block,
      } }
      ctx.options = makeOptions(ctx)
      strictEqual(cleanmod.clean(ctx, 'a NOCLEAN-KEY-12345 b NOCLEAN-HDR-67890'), 'a ' + MASK + ' b ' + MASK)
      deepStrictEqual(cleanmod.clean(ctx, { authorization: 'Bearer zz' }), { authorization: MASK })
    }
  })


  test('an entity block is not read: entity names, record ids and aliases are not field names', () => {
    const { cleanmod, makeOptions } = loadOptions({ feature: { '`$OPEN`': true } })
    const seed = { token: { TOKEN01: { id: 'TOKEN01', note: 'SEEDED-RECORD-1' } } }
    const plain = 'TOKEN01 SEEDED-RECORD-1 CONFIG-ALIAS-2 CALLER-ALIAS-3'
    for (const feature of [
      { test: { active: true, entity: seed } },
      [{ name: 'test', active: true, entity: seed }],
    ]) {
      // The config declares each feature switched on here: makeOptions refuses any other.
      const config = { options: { entity: { token: { alias: { key: 'CONFIG-ALIAS-2' } } } }, feature: { test: {} } }
      const ctx: any = { utility: { struct }, config, options: {
        apikey: 'ENTITY-KEY-12345', feature, test: { entity: seed },
        entity: { secret: { alias: { apikey: 'CALLER-ALIAS-3' } } },
      } }
      ctx.options = makeOptions(ctx)
      strictEqual(cleanmod.clean(ctx, plain), plain)
      strictEqual(cleanmod.clean(ctx, 'a ENTITY-KEY-12345'), 'a ' + MASK)
    }
  })


  test('rbac\'s rules are not read: their keys name an entity and an operation', () => {
    const { cleanmod, makeOptions } = loadOptions({ feature: { '`$OPEN`': true } })
    const rules = { 'token.load': 'RULE-PERMISSION-1', 'secret.remove': 'RULE-PERMISSION-2' }
    const other = { 'token.load': 'OTHER-RULE-3' }
    const plain = 'RULE-PERMISSION-1 RULE-PERMISSION-2'
    for (const feature of [
      { rbac: { active: true, permissions: ['reader'], rules }, zzfeat: { rules: other } },
      [{ name: 'rbac', active: true, permissions: ['reader'], rules }, { name: 'zzfeat', rules: other }],
    ]) {
      const ctx: any = { utility: { struct }, config: { feature: { rbac: {} } },
        options: { apikey: 'RBAC-KEY-12345', feature } }
      ctx.options = makeOptions(ctx)
      strictEqual(cleanmod.clean(ctx, plain), plain)
      strictEqual(cleanmod.clean(ctx, 'b OTHER-RULE-3'), 'b ' + MASK)
      strictEqual(cleanmod.clean(ctx, 'a RBAC-KEY-12345'), 'a ' + MASK)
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


  test('an exchange refresh token is registered before validation, so a rejection cannot quote it', () => {
    const { cleanmod, makeOptions } = loadOptions({ feature: { '`$OPEN`': true } })
    const ctx: any = { utility: { struct }, config: { feature: { secrets: {} } },
      options: { feature: { secrets: {
        active: true, exchange: { active: true, refresh: 'RT-REFRESH-12345' } } } } }
    ctx.options = makeOptions(ctx)
    strictEqual(cleanmod.clean(ctx, 'found map: {refresh:RT-REFRESH-12345}'),
      'found map: {refresh:' + MASK + '}')
  })


  test('the registry is held beside the options, not in them', () => {
    const { cleanmod, makeOptions } = loadOptions()
    const ctx: any = { utility: { struct }, config: {}, options: { apikey: 'BESIDE-KEY-12345' } }
    ctx.options = makeOptions(ctx)
    strictEqual(JSON.stringify(ctx.options).split('BESIDE-KEY-12345').length, 2)
    ok(ctx.cleancfg.values.includes('BESIDE-KEY-12345'))
    strictEqual(cleanmod.clean(ctx, 'a BESIDE-KEY-12345'), 'a ' + MASK)
  })


  test('the generated config\'s own clean block is honoured', () => {
    const { cleanmod, makeOptions } = loadOptions()
    const config = { options: { clean: { keys: 'zzsens', values: 'CONFIG-SEEDED-1' } } }
    const ctx: any = { utility: { struct }, config, options: { clean: { values: 'CALLER-SEEDED-2' } } }
    ctx.options = makeOptions(ctx)
    strictEqual(cleanmod.clean(ctx, 'a CONFIG-SEEDED-1 b CALLER-SEEDED-2'), 'a ' + MASK + ' b ' + MASK)
    deepStrictEqual(cleanmod.clean(ctx, { my_zzsens: 'x', other: 'y' }), { my_zzsens: MASK, other: 'y' })
    strictEqual(config.options.clean.values, 'CONFIG-SEEDED-1')
  })
})


// A project may move a credential to a path no word of clean.keys names: its
// record's secret flag registers it there, before validation and after merge.
describe('clean: a credential registers at the path its record names', () => {

  const MOVED: Record<string, string> = { apikey: 'login.value', password: 'login.pass' }

  function movedOptions(lang: 'ts' | 'js', moved: Record<string, string> = MOVED):
    { cleanmod: any, makeOptions: any } {
    const errs: any[] = []
    const base: any = new Aontu().generate(readFileSync(MODEL, 'utf8'), { path: MODEL, errs })
    strictEqual(errs.length, 0, 'model errors: ' + errs.map((e: any) => e.msg).join(' | '))
    const option = base.main.kit.option
    const shipped = schema().OPTION
    const OPTION = { ...shipped }
    for (const [id, path] of Object.entries(moved)) {
      option[id].path = path
      OPTION[id] = { ...shipped[id], path }
    }
    const model = applyFacts({ name: 'demo', main: { kit: { option } } })
    const { feature, ...OPTSPEC } = fact(model.main.kit, 'optspec')
    const cleanmod = 'ts' === lang ? loadClean() : loadCleanJs()
    const { makeOptions } = sandboxLoad(
      Path.join(TM, lang, 'src', 'utility', 'MakeOptionsUtility.' + lang), {
        '../types': {},
        '../Schema': schema({ OPTSPEC, OPTION }),
        './CleanUtility': cleanmod,
      })
    return { cleanmod, makeOptions }
  }

  for (const lang of ['ts', 'js'] as const) {
    test(lang + ': the caller\'s credentials are masked', () => {
      const { cleanmod, makeOptions } = movedOptions(lang)
      const ctx: any = { utility: { struct }, config: {}, options: {
        login: { value: 'MOVED-KEY-12345', pass: 'MOVED-PASS-67890' } } }
      ctx.options = makeOptions(ctx)
      strictEqual(ctx.options.login.value, 'MOVED-KEY-12345')
      strictEqual(cleanmod.clean(ctx, 'a MOVED-KEY-12345 b MOVED-PASS-67890'),
        'a ' + MASK + ' b ' + MASK)
    })

    test(lang + ': a credential the config sets there is masked', () => {
      const { cleanmod, makeOptions } = movedOptions(lang)
      const ctx: any = { utility: { struct },
        config: { options: { login: { value: 'CONFIG-KEY-12345' } } }, options: {} }
      ctx.options = makeOptions(ctx)
      strictEqual(cleanmod.clean(ctx, 'a CONFIG-KEY-12345'), 'a ' + MASK)
    })

    test(lang + ': the validation that rejects a mistyped credential cannot quote it', () => {
      const { makeOptions } = movedOptions(lang)
      throws(() => makeOptions({ utility: { struct }, config: {},
        options: { login: { value: { held: 'TYPED-KEY-12345' } } } }),
      (err: any) => {
        ok(!String(err.message).includes('TYPED-KEY-12345'), err.message)
        ok(String(err.message).includes(MASK), err.message)
        return true
      })
    })

    test(lang + ': a clean setting registers nothing where the model moves it', () => {
      const { cleanmod, makeOptions } = movedOptions(lang, { 'clean.keys': 'redact.keys' })
      const ctx: any = { utility: { struct }, config: {}, options: { redact: { keys: 'key,pass' } } }
      ctx.options = makeOptions(ctx)
      strictEqual(cleanmod.clean(ctx, 'a key,pass b'), 'a key,pass b')
      deepStrictEqual(cleanmod.clean(ctx, { pass: 'v' }), { pass: MASK })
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

  test('the clean block validates by example and rejects a wrong type', () => {
    const spec = struct.clone(clientOptspec().clean)

    const good = struct.validate({ keys: 'a,b', values: 'v1', hint: '2' }, spec)
    strictEqual(good.active, true)
    strictEqual(good.mask, MASK)
    strictEqual(good.min, '4')

    throws(() => struct.validate({ active: 'yes' }, struct.clone(spec)))
  })
})
