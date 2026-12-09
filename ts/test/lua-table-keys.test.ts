import { test, describe } from 'node:test'
import { deepStrictEqual } from 'node:assert'

import Path from 'node:path'
import Fs from 'node:fs'


const CMP_LUA = Path.join(__dirname, '..', 'project', '.sdk', 'src', 'cmp', 'lua')

const LOCAL_DEF = /(?:^|\s)(?:function\s+luaKey\s*\(|const\s+luaKey\s*(?::[^=]*)?=)/m

const IMPORTS_IT = /import \{[^}]*\bluaKey\b[^}]*\} from '@voxgig\/sdkgen'/


function luaComponents(): Array<[string, string]> {
  return Fs.readdirSync(CMP_LUA)
    .filter((f) => f.endsWith('.ts'))
    .map((f) => [f, Fs.readFileSync(Path.join(CMP_LUA, f), 'utf8')] as [string, string])
}


describe('lua table key guard', () => {

  test('no lua component defines its own key helper', () => {
    const definers = luaComponents()
      .filter(([, src]) => LOCAL_DEF.test(src))
      .map(([f]) => f)

    deepStrictEqual(definers, [],
      'luaKey must come from @voxgig/sdkgen — a local copy drifts from the keyword list')
  })


  test('every lua component that emits a key imports the shared helper', () => {
    const missing = luaComponents()
      .filter(([, src]) => /\bluaKey\(/.test(src))
      .filter(([, src]) => !IMPORTS_IT.test(src))
      .map(([f]) => f)

    deepStrictEqual(missing, [], 'these call luaKey without importing it')
  })


  test('the components that emit table keys are wired up', () => {
    const callers = luaComponents()
      .filter(([, src]) => /\bluaKey\(/.test(src))
      .map(([f]) => f)
      .sort()

    deepStrictEqual(callers, [
      'ReadmeEntity_lua.ts',
      'ReadmeHowto_lua.ts',
      'ReadmeQuick_lua.ts',
      'ReadmeRef_lua.ts',
      'ReadmeTopHowto_lua.ts',
      'ReadmeTopQuick_lua.ts',
      'ReadmeTopTest_lua.ts',
      'TestEntity_lua.ts',
      'fileexample_lua.ts',
    ])
  })

})
