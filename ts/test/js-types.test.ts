import { after, before, describe, test } from 'node:test'
import { deepStrictEqual } from 'node:assert'
import { spawnSync } from 'node:child_process'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { entityOnly, generateLoadable, graphqlOnly, makeModel } from './generateharness'


const TSC = Path.resolve(__dirname, '..', 'node_modules/typescript/bin/tsc')

const TRANSFORM = 't: { req: "\`reqdata\`", res: "\`body\`" }'
const ROUTE = 'o: "/blob", s: [{ lit: "blob" }], g: {}'
const BY_ID = `g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
    o: "/blob/{id}", s: [{ lit: "blob" }, { var: "id" }]`

const PREVIEW = `g: { query: [ { k: "query", n: "scale", or: "scale", r: true, t: "\`$INTEGER\`" } ] }
    o: "/blob/preview", s: [{ lit: "blob" }, { lit: "preview" }]`

// An entity with a global's name, a list field, and a patch and an update of different members.
const BLOB = entityOnly(`
main: kit: entity: blob: {
  alias: field: {}
  name: "blob"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`", ro: true }
    "size": { h: 'Size', n: "size", r: false, t: "\`$INTEGER\`" }
    "tags": { h: 'Tags', n: "tags", r: false, t: "\`$ARRAY\`" }
  }
  op: {
    load: { name: "load", points: [ { m: "GET", ${BY_ID}, ${TRANSFORM} }
      { m: "GET", ${PREVIEW}, ${TRANSFORM}, q: { "$action": "preview", exist: ["scale"] } } ] }
    list: { name: "list", points: [ { m: "GET", ${ROUTE}, ${TRANSFORM} } ] }
    create: { name: "create", points: [ { m: "POST", ${ROUTE}, ${TRANSFORM}, bf: ["tags"] } ] }
    update: { name: "update", points: [ { m: "PUT", ${BY_ID}, ${TRANSFORM}, bf: ["size"] } ] }
    patch: { name: "patch", points: [ { m: "PATCH", ${BY_ID}, ${TRANSFORM}, bf: ["tags"] } ] }
    remove: { name: "remove", points: [ { m: "DELETE", ${BY_ID}, ${TRANSFORM} } ] }
  }
}

main: kit: flow: BasicBlobFlow: {
  entity: "blob", kind: "basic", name: "BasicBlobFlow"
  step: [ { o: "load", i: { ref: "blob_ref01", srcdatavar: "blob_ref01_data", suffix: "_dt0" } } ]
}
`)

const USE = `// @ts-check
const { DemoSDK } = require('./DemoSDK')
const { BlobEntity } = require('./entity/BlobEntity')

/** @type {import('./DemoTypes').Blob} */
exports.record = { id: 'b1', size: 1, tags: ['a', 1] }
/** @type {import('./DemoTypes').Blob} */
// @ts-expect-error tags is a list
exports.word = { id: 'b1', tags: 'a' }
/** @type {Blob} */
exports.own = new Blob(['a'])

/** @param {InstanceType<typeof BlobEntity>} blob */
exports.calls = async (blob) => {
  await blob.load({ id: 'b1' })
  await blob.load({ scale: 2, $action: 'preview' })
  await blob.load({ scale: 2, $action: 'preview', page: 1 })
  await blob.load({ id: 'b1', $action: 'other' })
  await blob.list({ size: 1 })
  await blob.create({ tags: ['a'] })
  await blob.update({ id: 'b1', size: 1 })
  await blob.patch({ id: 'b1', tags: ['a'] })
  await blob.remove({ id: 'b1' })
  // @ts-expect-error a load takes the id
  await blob.load({ size: 1 })
  // @ts-expect-error the action takes the scale
  await blob.load({ $action: 'preview' })
  // @ts-expect-error a scale is a number
  await blob.load({ scale: 'a', $action: 'preview' })
  // @ts-expect-error a list has no action
  await blob.list({ $action: 'preview' })
  // @ts-expect-error a size is a number
  await blob.list({ size: 'a' })
  // @ts-expect-error a create takes the tags alone
  await blob.create({ size: 1 })
  // @ts-expect-error an update takes the size
  await blob.update({ id: 'b1', tags: ['a'] })
  // @ts-expect-error a patch takes the tags
  await blob.patch({ id: 'b1', size: 1 })
  // @ts-expect-error a remove takes the id
  await blob.remove({ size: 1 })
}

/** @param {InstanceType<typeof DemoSDK>} client */
exports.accessor = async (client) => {
  await client.Blob().load({ id: 'b1' })
  // @ts-expect-error an accessor answers its own entity
  await client.Blob().load({ size: 1 })
}
`

// The teams' list declares no argument.
const calls = (param: string) => `
${param}
exports.calls = async (client) => {
  await client.Issue().list({ after: 'c1' })
  await client.Team().list()
  await client.Team().list({})
  await client.Team().list({}, { signal: undefined })
  // @ts-expect-error the operation takes no argument
  await client.Team().list({ id: 't1' })
  // @ts-expect-error
  await client.Team().list('t1')
  // @ts-expect-error
  await client.Team().list(1)
}
`


describe('the types of a generated ts or js SDK', () => {

  let tmp = ''

  before(() => { tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-jstypes-')) })

  after(() => {
    if (tmp) Fs.rmSync(tmp, { recursive: true, force: true })
  })

  const check = (root: string, file: string, source: string, project: string) => {
    Fs.writeFileSync(Path.join(root, 'src', file), source)
    const checked = spawnSync(process.execPath, [TSC, '-p', project, '--noEmit'],
      { cwd: root, encoding: 'utf8', timeout: 120000 })
    deepStrictEqual({ status: checked.status, out: checked.stdout + checked.stderr }, { status: 0, out: '' })
  }
  const checkJs = (root: string, source: string) => {
    const types = Path.join(root, 'src', 'DemoTypes.js')
    Fs.writeFileSync(types, '// @ts-check\n' + Fs.readFileSync(types, 'utf8'))
    check(root, 'use.js', source, 'jsconfig.json')
  }

  test('js: a checked file reads the types, beside a global of the same name', async () => {
    checkJs((await generateLoadable(makeModel(['js'], undefined, BLOB), Path.join(tmp, 'blob'))).js, USE)
  })

  test('ts, js: a GraphQL operation without arguments refuses one', async () => {
    const roots = await generateLoadable(makeModel(['ts', 'js'], undefined, graphqlOnly()), Path.join(tmp, 'gql'))
    checkJs(roots.js, '// @ts-check\n' + calls("/** @param {InstanceType<typeof import('./DemoSDK').DemoSDK>} client */"))
    check(roots.ts, 'use.ts', "import type { DemoSDK } from './DemoSDK'\n" +
      calls('').replace('exports.calls = async (client)', 'export const calls = async (client: DemoSDK)'), 'src')
  })
})
