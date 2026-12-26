/* Copyright (c) 2026 Voxgig Ltd, MIT License */

import Fs from 'node:fs'
import { describe, test } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import { fact } from '../dist/sdkgen.js'
import { PAGE, migration, migrationModel, migrationPage } from './migration'


const UPDATE = '1' === process.env.SDKGEN_MIGRATION_UPDATE


describe('the option migration page', () => {

  const m = migration('ts')

  test('is what the option records say', () => {
    const page = migrationPage(m)
    if (UPDATE) {
      Fs.writeFileSync(PAGE, page)
    }
    const committed = Fs.existsSync(PAGE) ?
      Fs.readFileSync(PAGE, 'utf8').replace(/\r\n/g, '\n') : ''
    strictEqual(committed, page,
      'docs/reference/option-migration.md differs from the option records: ' +
      'run `npm run migration-update` in ts/')
  })

  test('lists every record that moves, is retyped or is retired', () => {
    const records: any[] = Object.values(fact(migrationModel('ts').main.kit, 'option'))
    const missing: string[] = []
    for (const rec of records) {
      for (const from of rec.was) {
        if (!m.moved.some((r) => r.from === from && r.to === rec.path)) {
          missing.push(from + ' -> ' + rec.path)
        }
      }
      const at = rec.retyped?.at || rec.path
      if ('' !== (rec.retyped?.from ?? '') && !m.retyped.some((r) => r.key === at)) {
        missing.push(at + ' retyped')
      }
      if (!rec.active && undefined === rec.unused && '' !== rec.reason &&
        !m.retired.some((r) => r.key === rec.path)) {
        missing.push(rec.path + ' retired')
      }
    }
    deepStrictEqual(missing, [])
    ok(0 < m.moved.length && 0 < m.retyped.length && 0 < m.retired.length)
  })

  test('holds for js as for ts', () => {
    deepStrictEqual(migration('js'), m)
  })
})
