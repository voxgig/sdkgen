import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Path from 'node:path'
import Fs from 'node:fs'

import { bundledModule } from './generateharness'

const { isZigPrimitive, isZigSdkName, zigAccessor, zigVarName } = bundledModule('zig')


const CMP_ZIG = Path.join(__dirname, '..', 'project', '.sdk', 'src', 'cmp', 'zig')


// The names core/sdk.zig holds where an accessor meets them: the file's own
// declarations, and in the client struct every member and every name its
// methods bind. An accessor is lowercase, so only lowercase names count.
function clientNames(): string[] {
  const fragment = Fs.readFileSync(Path.join(CMP_ZIG, 'fragment', 'Main.fragment.zig'), 'utf8')
    .replace(/\/\/.*$/gm, '')
  const found = new Set<string>()
  const add = (text: string, re: RegExp) => {
    for (const m of text.matchAll(re)) found.add(m[1])
  }

  add(fragment, /^(?:pub\s+)?(?:const|var|fn)\s+([A-Za-z_]\w*)/gm)

  const start = fragment.indexOf('SDK = struct {')
  ok(0 < start, 'the client struct was not found in the fragment')
  const struct = fragment.slice(start, fragment.indexOf('\n};', start))
  add(struct, /(?<![\]*]\s*)\b(?:const|var|fn)\s+([A-Za-z_]\w*)/g)
  add(struct, /\|\s*\*?([A-Za-z_]\w*)\s*\|/g)
  add(struct, /^\s*([A-Za-z_]\w*)\s*:\s/gm)
  for (const sig of struct.matchAll(/\bfn\s+\w+\s*\(([^{]*)\{/g)) {
    add(sig[1], /([A-Za-z_]\w*)\s*:/g)
  }

  const accessor = Fs.readFileSync(Path.join(CMP_ZIG, 'MainEntity_zig.ts'), 'utf8')
    .match(/pub fn \$\{method\}\(([^{]*)\{/)
  ok(null != accessor, 'the accessor MainEntity_zig emits was not found')
  add(accessor![1], /([A-Za-z_]\w*)\s*:/g)

  return [...found].filter((n) => n === n.toLowerCase()).sort()
}


describe('zig client name guard', () => {

  test('every name the zig client declares or binds is in the guard', () => {
    const declared = clientNames()

    ok(50 < declared.length, 'only ' + declared.length + ' names found in the zig client: ' +
      'the derivation is broken, not the guard')

    deepStrictEqual(declared.filter((n) => !isZigSdkName(n)), [],
      'These names are declared or bound in the zig client struct but missing from ' +
      'ZIG_SDK_NAMES in src/cmp/zig/Language_zig.ts. An entity of the same name gets ' +
      'an accessor zig refuses. Add them.')
  })


  test('the guard covers the reported collisions and the accessor parameters', () => {
    deepStrictEqual(['status', 'role', 'query', 'url', 'new', 'prepare', 'direct', 'graphql',
      'options_map', 'self', 'entopts'].filter((n) => !isZigSdkName(n)), [])
  })


  test('an accessor zig or the client holds takes a trailing underscore', () => {
    deepStrictEqual(['status', 'Role', 'new', 'test', 'type', 'u8', 'i32', 'usize', 'utility', 'planet']
      .map(zigAccessor),
    ['status_', 'role_', 'new_', 'test_', 'type_', 'u8_', 'i32_', 'usize_', 'utility', 'planet'])
  })


  test('a local takes a trailing underscore only where zig holds the name', () => {
    deepStrictEqual(['status', 'test', 'type', 'u8', 'f32', 'i', 'u', 'f8', 'planet'].map(zigVarName),
      ['status', 'test_', 'type_', 'u8_', 'f32_', 'i', 'u', 'f8', 'planet'])
    deepStrictEqual(['u0', 'i65535', 'c_int', 'anyopaque', 'comptime_int', 'null']
      .filter((n) => !isZigPrimitive(n)), [])
  })
})
