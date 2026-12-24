import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'
import Fs from 'node:fs'
import Path from 'node:path'

import { boundIds, credentialShapes, shapeModel } from './credentialshapes'


// What 5.1.0 bound, recorded once with its own code.
const RECORDED = JSON.parse(Fs.readFileSync(
  Path.join(__dirname, '..', 'test', 'credential-ids.json'), 'utf8')).ids

describe('credential ids: no record a 5.1.0 scheme read moves', () => {

  test('every shape has a record, and every record a shape', () => {
    deepStrictEqual(credentialShapes().map((s) => s.name).sort(), Object.keys(RECORDED).sort())
  })

  for (const shape of credentialShapes()) {
    test(shape.name, () => {
      const was = RECORDED[shape.name]
      const now = boundIds(shapeModel(shape))
      for (const [name, scheme] of Object.entries(was.schemes) as [string, any][]) {
        const kept = now.schemes[name]
        ok(null != kept && Object.prototype.hasOwnProperty.call(now.schemes, name),
          'scheme ' + name + ' is still sent')
        for (const [slot, id] of Object.entries(scheme.slot)) {
          strictEqual(kept.slot[slot], id, name + '.' + slot)
        }
      }
      for (const [slot, id] of Object.entries(was.auth.slot)) {
        strictEqual(now.auth.slot[slot], id, 'the primary\'s ' + slot)
      }
      for (const [id, path] of Object.entries(was.records)) {
        strictEqual(now.records[id], path, 'record ' + id)
      }
    })
  }
})
