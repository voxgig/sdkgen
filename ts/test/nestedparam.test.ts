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


type Sent = { method: string, path: string, body: any }


// A parent path parameter reaches every operation from the entity,
// `client.Iframe({ account_id })`, or from the call's own argument, and never
// travels in the body.
describe('a parent path parameter, on the entity or in the call', () => {
  let tmp = ''
  const clients: Record<string, any> = {}
  const sent: Sent[] = []

  async function fetch(url: string, init: any) {
    const path = new URL(url, 'http://x/').pathname.replace(/^\/+/, '/')
    sent.push({ method: init.method, path, body: null == init.body ? undefined : JSON.parse(init.body) })
    const json = 'GET' === init.method && !/\/i1$/.test(path) ?
      [{ id: 'i1', label: 'L' }] : { id: 'i1', label: 'L' }
    return {
      status: 200, statusText: 'OK', ok: true,
      headers: { get: (k: string) => 'content-type' === k.toLowerCase() ? 'application/json' : null,
        forEach: () => { } },
      json: async () => json, text: async () => JSON.stringify(json),
    }
  }

  before(async () => {
    tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-nested-'))
    for (const target of TARGETS) {
      const model = makeModel([target], undefined, nestedEntity(), ['test'])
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
      const mod = require(root)
      clients[target] = new mod.DemoSDK({ apikey: 'k', system: { fetch } })
    }
  })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  async function call(run: () => Promise<any>): Promise<Sent> {
    sent.length = 0
    await run()
    strictEqual(sent.length, 1, 'expected one request')
    return sent[0]
  }

  const BASE = '/accounts/A1/payment-iframe'
  const FIELDS = { label: 'L', currency: 'EUR' }

  // Each operation, called with the parameter on the entity, then in its own argument.
  const CASES: [string, string, string, any, (c: any) => Promise<any>, (c: any) => Promise<any>][] = [
    ['create', 'POST', BASE, FIELDS,
      (c) => c.Iframe({ account_id: 'A1' }).create({ ...FIELDS }),
      (c) => c.Iframe().create({ account_id: 'A1', ...FIELDS })],
    ['list', 'GET', BASE, undefined,
      (c) => c.Iframe({ account_id: 'A1' }).list(),
      (c) => c.Iframe().list({ account_id: 'A1' })],
    ['load', 'GET', BASE + '/i1', undefined,
      (c) => c.Iframe({ account_id: 'A1' }).load({ id: 'i1' }),
      (c) => c.Iframe().load({ account_id: 'A1', id: 'i1' })],
    ['update', 'PUT', BASE + '/i1', FIELDS,
      (c) => c.Iframe({ account_id: 'A1' }).update({ id: 'i1', ...FIELDS }),
      (c) => c.Iframe().update({ account_id: 'A1', id: 'i1', ...FIELDS })],
    ['patch', 'PATCH', BASE + '/i1', FIELDS,
      (c) => c.Iframe({ account_id: 'A1' }).patch({ id: 'i1', ...FIELDS }),
      (c) => c.Iframe().patch({ account_id: 'A1', id: 'i1', ...FIELDS })],
    ['remove', 'DELETE', BASE + '/i1', undefined,
      (c) => c.Iframe({ account_id: 'A1' }).remove({ id: 'i1' }),
      (c) => c.Iframe().remove({ account_id: 'A1', id: 'i1' })],
  ]

  for (const target of TARGETS) {
    for (const [op, method, path, body, onEntity, inCall] of CASES) {
      for (const [route, run] of [['on the entity', onEntity], ['in the call', inCall]] as const) {
        test(`${target}: ${op} with the parent ${route}`, async () => {
          deepStrictEqual(await call(() => run(clients[target])), { method, path, body })
        })
      }
    }

    test(`${target}: the accessor's active option stays an option`, () => {
      const ent = clients[target].Iframe({ account_id: 'A1', active: false })
      deepStrictEqual(ent.match(), { account_id: 'A1' })
      deepStrictEqual(ent.entopts(), { active: false })
      deepStrictEqual(ent.make().match(), {})
    })
  }
})
