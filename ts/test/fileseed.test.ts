
import { describe, test } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { SCAFFOLD, STAGE, makeModel, matchSlotModel } from './generateharness'


// The records a README test seeds for the file examples it runs, in each
// target whose test runs them.
const KIT = 'kit'
const TARGETS = Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp')).filter((t: string) => {
  const suite = Path.join(SCAFFOLD, 'src', 'cmp', t, `ReadmeExamplesTest_${t}.ts`)
  return Fs.existsSync(suite) && Fs.readFileSync(suite, 'utf8').includes('fileSeed(')
}).sort()

// What each entity's example passes, by the parameter it passes it for.
const PASSED: Record<string, Record<string, any>> = {
  export_job: { box_id: 'box_id' },
  item_page: { box_id: 'box_id', item_id: 'item_id', page_number: 1 },
  photo: { id: 'photo_id', album_id: 'album_id' },
  project: { id: 'project_id' },
  scan: { id: 1 },
  snippet_file: { id: 'snippet_file_id', secret: 'secret', filename: 'filename' },
  vault: { id: 'vault_id' },
  voucher: { code: 'code' },
}


describe('the seed of the README file examples', () => {
  const model = makeModel(TARGETS, undefined, matchSlotModel())
  const entities: any[] = Object.values(model.main[KIT].entity)

  test('every target whose test runs a file example is covered', () => {
    deepStrictEqual(TARGETS, ['go', 'lua', 'perl', 'php', 'py', 'rb', 'ts'])
  })

  for (const target of TARGETS) {
    test(target + ': a record under every value an example passes holds the slot it reads', () => {
      const { fileSeed } = require(Path.join(STAGE, '.sdk', 'dist', 'cmp', target, `fileexample_${target}.js`))
      const seed = fileSeed(model, entities, model.main[KIT].target[target])
      deepStrictEqual(Object.keys(seed.entity).sort(), Object.keys(PASSED), target + ': the entities seeded')

      for (const [name, params] of Object.entries(PASSED)) {
        const ids = ['example_id', ...Object.values(params).map(String)].sort()
        deepStrictEqual(Object.keys(seed.entity[name] ?? {}).sort(), ids, target + ': the records of ' + name)
        deepStrictEqual(Object.keys(seed.binary[name] ?? {}).sort(), ids, target + ': the content of ' + name)
        for (const id of ids) {
          deepStrictEqual(seed.entity[name][id], { ...params, id }, target + ': record ' + id + ' of ' + name)
          const held: any[] = Object.values(seed.binary[name][id])
          strictEqual(held.length, 1, target + ': record ' + id + ' of ' + name + ' does not hold its one slot')
          ok('string' === typeof held[0].data && '' !== held[0].data &&
            'application/octet-stream' === held[0].type, target + ': the slot of ' + name + ' is empty')
        }
      }
    })
  }
})


describe('the ts example that writes a slot', () => {
  const { fileLang } = require(Path.join(STAGE, '.sdk', 'dist', 'cmp', 'ts', 'fileexample_ts.js'))

  const address = (extra: string, name: string): string => {
    const model = makeModel(['ts'], undefined, extra)
    const write = fileLang(model, model.main[KIT].entity[name], model.main[KIT].target.ts).write
    return /^\w+(\.\w+\(\{.*\))$/m.exec(write)?.[1] ?? write
  }

  const label = (args: string) => `
main: kit: entity: label: {
  alias: field: {}
  name: "label"
  id: { field: "id", name: "id" }
  fields: {
    "id": { h: 'Id', n: "id", r: false, t: "\`$STRING\`" }
    "text": { h: 'Text', n: "text", r: false, t: "\`$STRING\`" }
  }
  op: load: {
    name: "load"
    points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ] }
      m: "GET", o: "/label/{id}", s: [ { lit: "label" }, { var: "id" } ]
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ]
  }
  op: update: {
    name: "update"
    points: [ {
      g: { params: [ { k: "param", n: "id", or: "id", r: true, t: "\`$STRING\`" } ]${args} }
      m: "PUT", o: "/label/{id}/print", s: [ { lit: "label" }, { var: "id" }, { lit: "print" } ]
      q: { "$action": "print", exist: [ "id" ] }
      rb: { kind: "raw", media: "application/pdf", binary: true }
      t: { req: "\`reqdata\`", res: "\`body\`" }
    } ]
  }
}
`

  test('names its record in match(), and a parent the record does not declare', () => {
    strictEqual(address(label(''), 'label'), ".match({ id: 'label_id' })")
    strictEqual(address(matchSlotModel(), 'photo'), ".match({ id: 'photo_id', album_id: 'album_id' })")
    strictEqual(address(matchSlotModel(), 'project'), ".match({ id: 'project_id' })")
  })

  test('finds a file there to replace, though nothing reads the slot', () => {
    for (const target of TARGETS) {
      const { fileSeed } = require(Path.join(STAGE, '.sdk', 'dist', 'cmp', target, `fileexample_${target}.js`))
      const model = makeModel([target], undefined, label(''))
      const seed = fileSeed(model, [model.main[KIT].entity.label], model.main[KIT].target[target])
      deepStrictEqual(Object.keys(seed.binary.label.label_id), ['print'], target)
    }
  })

  test('gives there an argument outside the path that the route requires, and no other', () => {
    const arg = (n: string, r: boolean) => `{ k: "query", n: "${n}", or: "${n}", r: ${r}, t: "\`$INTEGER\`" }`
    strictEqual(address(label(`, query: [ ${arg('copies', false)}, ${arg('dpi', true)} ]`), 'label'),
      ".match({ id: 'label_id', dpi: 1 })")
  })
})
