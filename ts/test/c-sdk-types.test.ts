import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Path from 'node:path'
import Fs from 'node:fs'

import { bundledModule } from './generateharness'

const { cTypeName, isCSdkType } = bundledModule('c')


const SCAFFOLD = Path.join(__dirname, '..', 'project', '.sdk')
const TM_C = Path.join(SCAFFOLD, 'tm', 'c')
const CMP_C = Path.join(SCAFFOLD, 'src', 'cmp', 'c')

// The headers a program includes beside entity/types.h. The secrets plugin,
// sekreto, TLS and test headers are read only by the SDK's own sources.
const PUBLIC_DIRS = ['core', Path.join('utility', 'struct'), 'feature', Path.join('feature', 'binary')]


function uncommented(src: string): string {
  return src.replace(/\/\*[\s\S]*?\*\//g, ' ').replace(/\/\/.*$/gm, '').replace(/"(?:\\.|[^"\\])*"/g, '""')
}


// Every type name declared, as a typedef, a tag or a macro, in the form an
// entity type takes: a capital and then letters and digits.
function declared(src: string, found: Set<string>): void {
  const text = uncommented(src)
  const add = (name: string) => {
    if (/^[A-Z][A-Za-z0-9]*$/.test(name) && !name.includes('ProjectName')) found.add(name)
  }
  for (const m of text.matchAll(/\btypedef\b[^;{]*?(?:\{[^{}]*(?:\{[^{}]*\}[^{}]*)*\})?[^;{]*?\b([A-Za-z_]\w*)\s*(?:\[[^\]]*\]\s*)*;/g)) {
    add(m[1])
  }
  for (const m of text.matchAll(/\btypedef\b[^;]*\(\s*\*\s*([A-Za-z_]\w*)\s*\)/g)) add(m[1])
  for (const m of text.matchAll(/\b(?:struct|union|enum)\s+([A-Za-z_]\w*)/g)) add(m[1])
  for (const m of text.matchAll(/^\s*#\s*define\s+([A-Za-z_]\w*)/gm)) add(m[1])
}


function sdkTypes(): Set<string> {
  const found = new Set<string>()
  for (const dir of PUBLIC_DIRS) {
    for (const f of Fs.readdirSync(Path.join(TM_C, dir)).filter((f) => f.endsWith('.h'))) {
      declared(Fs.readFileSync(Path.join(TM_C, dir, f), 'utf8'), found)
    }
  }
  // The headers the components write, but for the entity types themselves.
  for (const f of Fs.readdirSync(CMP_C)
    .filter((f) => f.endsWith('.ts') && !f.startsWith('Test') && 'EntityTypes_c.ts' !== f)) {
    declared(Fs.readFileSync(Path.join(CMP_C, f), 'utf8'), found)
  }
  return found
}


describe('c SDK type guard', () => {

  test('every type the c SDK headers declare is in the collision guard', () => {
    const types = [...sdkTypes()].sort()

    ok(40 < types.length, 'only ' + types.length + ' types found in the c headers: ' +
      'the derivation is broken, not the guard')

    deepStrictEqual(types.filter((n) => !isCSdkType(n)), [],
      'These types are declared in the c SDK headers but missing from C_SDK_TYPES in ' +
      'src/cmp/c/Language_c.ts. An entity of the same name redeclares it in ' +
      'entity/types.h. Add them.')
  })


  test('the guard covers the reported collisions', () => {
    deepStrictEqual(['Utility', 'Context', 'Entity', 'Operation', 'Spec', 'Response', 'Point',
      'Feature', 'Fetcher', 'SdkResult'].filter((n) => !isCSdkType(n)), [])
    deepStrictEqual(['Order', 'Planet', 'Value'].filter((n) => isCSdkType(n)), [])
  })


  test('an entity type the SDK holds takes a suffix another entity does not hold', () => {
    const coll = {
      utility: { name: 'utility', op: { load: {} } },
      utility_type: { name: 'utility_type' },
      planet: { name: 'planet' },
    }
    deepStrictEqual(['utility', 'utility_type', 'planet'].map((n) => cTypeName(coll[n as keyof typeof coll], coll)),
      ['UtilityType2', 'UtilityType', 'Planet'])
  })
})
