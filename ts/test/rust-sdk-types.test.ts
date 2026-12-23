import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Path from 'node:path'
import Fs from 'node:fs'

import { bundledModule } from './generateharness'

const { rustTypeName, isRustSdkType } = bundledModule('rust')


const EMITTER = Path.join(__dirname, '..', 'project', '.sdk', 'src', 'cmp', 'rust', 'EntityTypes_rust.ts')


// The type names entity/types.rs brings in with a use declaration.
function imported(src: string): string[] {
  return [...src.matchAll(/^use [\w:]+::(?:\{([^}]*)\}|(\w+));$/gm)]
    .flatMap((m) => (m[1] ?? m[2]).split(',').map((n) => n.trim().split(/\s+as\s+/).pop()!))
    .filter((n) => /^[A-Z]/.test(n))
}


describe('rust SDK type guard', () => {

  test('every type the rust types module imports is in the collision guard', () => {
    const names = imported(Fs.readFileSync(EMITTER, 'utf8'))
    ok(0 < names.length, 'no use declaration found in ' + EMITTER + ': the derivation is broken, not the guard')
    deepStrictEqual(names.filter((n) => !isRustSdkType(n)), [],
      'These types are imported by entity/types.rs but missing from RUST_SDK_TYPES in ' +
      'src/cmp/rust/Language_rust.ts. An entity of the same name declares it twice. Add them.')
  })


  test('an entity type the module imports takes a suffix another entity does not hold', () => {
    const coll = {
      value: { name: 'value', op: { load: {} } },
      value_type: { name: 'value_type' },
      planet: { name: 'planet' },
    }
    deepStrictEqual(['value', 'value_type', 'planet'].map((n) => rustTypeName(coll[n as keyof typeof coll], coll)),
      ['ValueType2', 'ValueType', 'Planet'])
  })
})
