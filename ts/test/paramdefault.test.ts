import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'

import { memfs } from 'memfs'

import { SdkGen } from '../dist/sdkgen'

import { STAGE, SCAFFOLD, makeLog, layeredFs, makeModel, makeRoot, nestedEntity } from './generateharness'


const PKG = Path.resolve(__dirname, '..')

const TARGETS = ['ts', 'js']


type Sent = { method: string, path: string, query: Record<string, string>, body: any }


// An account loaded by its own `{accountId}`, which the model names `id`, while
// the iframe's route names it `account_id`.
const ACCOUNT_ENTITY = `
main: kit: entity: account: {
  alias: field: {}
  name: "account"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "label": { h: 'Label', n: "label", r: false, t: "\`$STRING\`" }
  }
  op: {
    load: { name: "load", points: [ {
      g: { params: [ { k: "param", n: "id", or: "accountId", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/accounts/{accountId}"
      r: { param: { accountId: "id" } }
      s: [{ lit: "accounts" }, { var: "id" }]
      t: { req: "\`reqdata\`", res: "\`body\`" }
      q: { exist: ["id"] } } ] }
  }
}

main: kit: flow: BasicAccountFlow: { entity: "account", kind: "basic", name: "BasicAccountFlow", step: [] }
`


// The `params` client option gives a path or query parameter an operation
// declares a value when nothing more specific does: the call, the entity's
// match, the request data or the entity's data. It never adds a parameter the
// operation does not declare, and it never reaches the body.
describe('the params client option, a default for declared parameters', () => {
  let tmp = ''
  const mods: Record<string, any> = {}
  const sent: Sent[] = []

  async function fetch(url: string, init: any) {
    const parsed = new URL(url, 'http://x/')
    sent.push({
      method: init.method,
      path: parsed.pathname.replace(/^\/+/, '/'),
      query: Object.fromEntries(parsed.searchParams.entries()),
      body: null == init.body ? undefined : JSON.parse(init.body),
    })
    const json = 'GET' === init.method && !/\/i1$/.test(parsed.pathname) ?
      [{ id: 'i1', label: 'L' }] : { id: 'i1', label: 'L' }
    return {
      status: 200, statusText: 'OK', ok: true,
      headers: { get: (k: string) => 'content-type' === k.toLowerCase() ? 'application/json' : null,
        forEach: () => { } },
      json: async () => json, text: async () => JSON.stringify(json),
    }
  }

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-paramdefault-'))
    for (const target of TARGETS) {
      const model = makeModel([target], undefined, nestedEntity(true) + ACCOUNT_ENTITY, ['test'])
      const { fs, vol } = memfs({})
      const generator = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
      const cwd = process.cwd()
      try {
        process.chdir(SCAFFOLD)
        await generator.generate({ model, root: makeRoot() })
      }
      finally { process.chdir(cwd) }
      const root = Path.join(tmp, target)
      for (const [file, content] of Object.entries(vol.toJSON())) {
        const rel = Path.relative(STAGE, file).split(Path.sep).join('/')
        if (!rel.startsWith(target + '/') || null == content) continue
        const dest = Path.join(root, rel.slice(target.length + 1))
        Fs.mkdirSync(Path.dirname(dest), { recursive: true })
        Fs.writeFileSync(dest, content)
      }
      Fs.symlinkSync(Path.join(PKG, 'node_modules'), Path.join(root, 'node_modules'), 'dir')
      if ('ts' === target) {
        const compiled = spawnSync(process.execPath,
          [Path.join(PKG, 'node_modules/typescript/bin/tsc'), '--build', 'src'],
          { cwd: root, encoding: 'utf8', timeout: 60000 })
        strictEqual(compiled.status, 0, compiled.stdout + compiled.stderr)
      }
      mods[target] = require(root)
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  function client(target: string, params?: any): any {
    return new mods[target].DemoSDK({ apikey: 'k', system: { fetch }, ...(null == params ? {} : { params }) })
  }

  async function call(run: () => Promise<any>): Promise<Sent> {
    sent.length = 0
    await run()
    strictEqual(sent.length, 1, 'expected one request')
    return sent[0]
  }

  const BASE = '/accounts/D1/payment-iframe'
  const FIELDS = { label: 'L', currency: 'EUR' }

  // Each operation with the parent parameter left to the option.
  const CASES: [string, string, string, any, (c: any) => Promise<any>][] = [
    ['create', 'POST', BASE, FIELDS, (c) => c.Iframe().create({ ...FIELDS })],
    ['list', 'GET', BASE, undefined, (c) => c.Iframe().list()],
    ['load', 'GET', BASE + '/i1', undefined, (c) => c.Iframe().load({ id: 'i1' })],
    ['update', 'PUT', BASE + '/i1', FIELDS, (c) => c.Iframe().update({ id: 'i1', ...FIELDS })],
    ['patch', 'PATCH', BASE + '/i1', FIELDS, (c) => c.Iframe().patch({ id: 'i1', ...FIELDS })],
    ['remove', 'DELETE', BASE + '/i1', undefined, (c) => c.Iframe().remove({ id: 'i1' })],
  ]

  for (const target of TARGETS) {
    for (const [op, method, path, body, run] of CASES) {
      test(`${target}: ${op} takes a path parameter from the option`, async () => {
        deepStrictEqual(await call(() => run(client(target, { account_id: 'D1' }))),
          { method, path, query: {}, body })
      })
    }

    test(`${target}: the call's value wins over the option`, async () => {
      const c = client(target, { account_id: 'D1' })
      strictEqual((await call(() => c.Iframe().list({ account_id: 'A1' }))).path,
        '/accounts/A1/payment-iframe')
      strictEqual((await call(() => c.Iframe().load({ account_id: 'A1', id: 'i1' }))).path,
        '/accounts/A1/payment-iframe/i1')
    })

    test(`${target}: the entity's match wins over the option`, async () => {
      const c = client(target, { account_id: 'D1' })
      strictEqual((await call(() => c.Iframe({ account_id: 'A1' }).list())).path,
        '/accounts/A1/payment-iframe')
    })

    test(`${target}: the request data wins over the option`, async () => {
      const c = client(target, { account_id: 'D1' })
      deepStrictEqual(await call(() => c.Iframe().create({ account_id: 'A1', ...FIELDS })),
        { method: 'POST', path: '/accounts/A1/payment-iframe', query: {}, body: FIELDS })
    })

    test(`${target}: the entity's data wins over the option`, async () => {
      const c = client(target, { account_id: 'D1' })
      const ent = c.Iframe()
      ent.data({ account_id: 'A1', id: 'i1' })
      strictEqual((await call(() => ent.load({ id: 'i1' }))).path, '/accounts/A1/payment-iframe/i1')
    })

    test(`${target}: the option names a parameter as the model or as the API does`, async () => {
      strictEqual((await call(() => client(target, { accountId: 'D2' }).Iframe().list())).path,
        '/accounts/D2/payment-iframe')
      strictEqual((await call(() => client(target, { account_id: 'D1', accountId: 'D2' }).Iframe().list())).path,
        '/accounts/D1/payment-iframe')
    })

    test(`${target}: a declared query parameter takes the option, under either name`, async () => {
      deepStrictEqual((await call(() => client(target, { account_id: 'D1', page_size: 5 }).Iframe().list())).query,
        { pageSize: '5' })
      deepStrictEqual((await call(() => client(target, { account_id: 'D1', pageSize: 7 }).Iframe().list())).query,
        { pageSize: '7' })
      deepStrictEqual((await call(() =>
        client(target, { account_id: 'D1', page_size: 5 }).Iframe().list({ page_size: 9 }))).query,
      { pageSize: '9' })
      deepStrictEqual((await call(() =>
        client(target, { account_id: 'D1', page_size: 5 }).Iframe().list({ pageSize: 9 }))).query,
      { pageSize: '9' })
    })

    test(`${target}: a parameter the operation does not declare is not added`, async () => {
      const c = client(target, { account_id: 'D1', page_size: 5, other: 'X', currency: 'GBP', id: 'i9' })
      deepStrictEqual(await call(() => c.Iframe().load({ id: 'i1' })),
        { method: 'GET', path: BASE + '/i1', query: {}, body: undefined })
      deepStrictEqual((await call(() => c.Iframe().list())).query, { pageSize: '5' })
    })

    test(`${target}: the option never reaches the body`, async () => {
      const c = client(target, { account_id: 'D1', page_size: 5, other: 'X', currency: 'GBP', label: 'Z' })
      deepStrictEqual(await call(() => c.Iframe().create({ label: 'L' })),
        { method: 'POST', path: BASE, query: { pageSize: '5' }, body: { label: 'L' } })
      deepStrictEqual(await call(() => c.Iframe().update({ id: 'i1', label: 'L' })),
        { method: 'PUT', path: BASE + '/i1', query: {}, body: { label: 'L' } })
    })

    test(`${target}: direct() fills a placeholder of its path from the option`, async () => {
      const c = client(target, { account_id: 'D1', page_size: 5 })
      deepStrictEqual(await call(() => c.direct({ path: 'accounts/{account_id}/payment-iframe', method: 'GET' })),
        { method: 'GET', path: BASE, query: {}, body: undefined })
      strictEqual((await call(() => c.direct({
        path: 'accounts/{account_id}/payment-iframe', method: 'GET', params: { account_id: 'A1' },
      }))).path, '/accounts/A1/payment-iframe')
    })

    test(`${target}: direct() fills a placeholder the API names from the option, under the model's name`, async () => {
      const path = 'accounts/{accountId}/payment-iframe'
      deepStrictEqual(await call(() =>
        client(target, { account_id: 'D1', id: 'i9' }).direct({ path: path + '/{iframeId}', method: 'GET' })),
      { method: 'GET', path: BASE + '/i9', query: {}, body: undefined })
      strictEqual((await call(() =>
        client(target, { account_id: 'D1', accountId: 'D2' }).direct({ path, method: 'GET' }))).path, BASE)
      strictEqual((await call(() =>
        client(target, { accountId: 'D2' }).direct({ path, method: 'GET' }))).path, '/accounts/D2/payment-iframe')
      strictEqual((await call(() => client(target, { account_id: 'D1' }).direct({
        path, method: 'GET', params: { accountId: 'A1' },
      }))).path, '/accounts/A1/payment-iframe')
    })

    test(`${target}: direct() takes the first model name the option holds, in sorted order`, async () => {
      const path = 'accounts/{accountId}'
      strictEqual((await call(() => client(target, { id: 'X1' }).direct({ path, method: 'GET' }))).path,
        '/accounts/X1')
      strictEqual((await call(() =>
        client(target, { id: 'X1', account_id: 'D1' }).direct({ path, method: 'GET' }))).path, '/accounts/D1')
    })

    test(`${target}: without the option a missing parameter is still refused`, async () => {
      const c = client(target)
      sent.length = 0
      const res = await c.direct({ path: 'accounts/{account_id}/payment-iframe', method: 'GET' })
      strictEqual(res.ok, false)
      strictEqual(sent.length, 0)
      deepStrictEqual(c.options().params, {})
    })
  }
})
