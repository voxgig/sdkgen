import { before, describe, test } from 'node:test'
import { deepStrictEqual } from 'node:assert'

import {
  bundledTargets, docsRoot, entityOnly, generateFiles, makeModel, soleOp, splitCreate, underscoreKeyed,
} from './generateharness'


const KIT = 'kit'

const TRANSFORM = 't: { req: "\`reqdata\`", res: "\`body\`" }'
const ROUTE = 'o: "/photo", s: [{ lit: "photo" }]'
const BY_ID = `g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
    o: "/photo/{id}", s: [{ lit: "photo" }, { var: "id" }]`

// Fields that a filter, a body or a route takes, one that only an answer holds, and a patch
// whose definition names no member of its body.
const PHOTO = entityOnly(`
main: kit: entity: photo: {
  alias: field: {}
  name: "photo"
  id: { field: "id", name: "id" }
  fields: {
    "created_at": { h: 'CreatedAt', n: "created_at", r: false, t: "\`$STRING\`", ro: true }
    "id": { h: 'Id', n: "id", r: true, t: "\`$STRING\`", ro: true }
    "status": { h: 'Status', n: "status", r: false, t: "\`$STRING\`" }
    "title": { h: 'Title', n: "title", r: true, t: "\`$STRING\`" }
    "token": { h: 'Token', n: "token", r: false, t: "\`$STRING\`", wo: true, op: { create: { req: true } } }
  }
  op: {
    load: { name: "load", points: [ { m: "GET", ${BY_ID}, ${TRANSFORM} } ] }
    list: { name: "list", points: [ { m: "GET", ${ROUTE}, ${TRANSFORM}
      g: { query: [ { k: "query", n: "status", or: "status", r: false, t: "\`$STRING\`" } ] } } ] }
    create: { name: "create", points: [ { m: "POST", ${ROUTE}, ${TRANSFORM}, g: {}, bf: ["status", "title", "token"] } ] }
    update: { name: "update", points: [ { m: "PUT", ${BY_ID}, ${TRANSFORM}, bf: ["status", "title"] } ] }
    patch: { name: "patch", points: [ { m: "PATCH", ${BY_ID}, ${TRANSFORM}, co: { version: 2, id: "patchPhoto", source: "openapi" } } ] }
    remove: { name: "remove", points: [ { m: "DELETE", ${BY_ID}, ${TRANSFORM} } ] }
  }
}

main: kit: flow: BasicPhotoFlow: {
  entity: "photo", kind: "basic", name: "BasicPhotoFlow"
  step: [ { o: "load", i: { ref: "photo_ref01", srcdatavar: "photo_ref01_data", suffix: "_dt0" } } ]
}
`)

// A list that answers with a field no call takes.
const ANSWERS = entityOnly(`
main: kit: entity: photo: {
  alias: field: {}
  name: "photo"
  fields: { "title": { h: 'Title', n: "title", r: false, t: "\`$STRING\`", op: { list: { req: true } } } }
  op: list: { name: "list", points: [ { m: "GET", ${ROUTE}, ${TRANSFORM}, g: {} } ] }
}

main: kit: flow: BasicPhotoFlow: {
  entity: "photo", kind: "basic", name: "BasicPhotoFlow"
  step: [ { o: "list", i: { ref: "photo_ref01", srcdatavar: "photo_ref01_data", suffix: "_dt0" } } ]
}
`)


describe('the field usage table of each REFERENCE', () => {

  let targets: string[] = []

  before(() => {
    const all: Record<string, any> = makeModel(bundledTargets(), undefined, '', []).main[KIT].target
    targets = Object.keys(all).filter((t: string) => '' === all[t].consumes).sort()
  })

  // The operations each field is marked for, by target; null where there is no table.
  const marked = async (source: string): Promise<Record<string, any>> => {
    const files = await generateFiles(makeModel(targets, undefined, source), docsRoot({ nodes: [] }))
    return Object.fromEntries(targets.map((target: string) => {
      const table = files[target + '/REFERENCE.md'].split('### Field Usage by Operation\n')[1]
      if (null == table) return [target, null]
      const [head, , ...rows] = table.split(/\n##+ /)[0].split('\n').filter((line) => line.startsWith('|'))
        .map((line) => line.split('|').slice(1, -1).map((cell) => cell.trim()))
      return [target, Object.fromEntries(rows.map(([field, ...cells]) => [field.replaceAll('`', ''),
        head.slice(1).filter((_op, i) => 'Yes' === cells[i])]))]
    }))
  }

  const inEach = (table: any) => Object.fromEntries(targets.map((target: string) => [target, table]))

  test('marks a field for each operation that takes it, and for no other', async () => {
    deepStrictEqual(await marked(PHOTO), inEach({
      created_at: [],
      id: ['load', 'update', 'patch', 'remove'],
      status: ['list', 'create', 'update'],
      title: ['create', 'update'],
      token: ['create'],
    }))
  })

  test('marks a field that one endpoint of an operation takes', async () => {
    deepStrictEqual(await marked(splitCreate()), inEach({
      approvals_required: ['create'], comment: ['create'], id: [], sha: ['create'], status: ['create'],
    }))
  })

  test('marks no field for an operation that declares no argument', async () => {
    deepStrictEqual(await marked(underscoreKeyed()), inEach({
      _id: [], exposure: ['create', 'update'], name: ['create', 'update'],
    }))
  })

  test('is left out where every operation agrees with the record, or takes none of its fields', async () => {
    deepStrictEqual(await marked(soleOp('load')), inEach(null))
    deepStrictEqual(await marked(ANSWERS), inEach(null))
  })
})
