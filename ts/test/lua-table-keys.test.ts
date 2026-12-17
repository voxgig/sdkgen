import { test, describe } from 'node:test'
import { deepStrictEqual } from 'node:assert'

import Path from 'node:path'
import Fs from 'node:fs'


const CMP_LUA = Path.join(__dirname, '..', 'project', '.sdk', 'src', 'cmp', 'lua')

const DEFINER = 'Language_lua.ts'

const LOCAL_DEF = /(?:^|\s)(?:function\s+luaKey\s*\(|const\s+luaKey\s*(?::[^=]*)?=)/m

const IMPORTS_IT = /import \{[^}]*\bluaKey\b[^}]*\} from '\.\/Language_lua'/


function luaComponents(): Array<[string, string]> {
  return Fs.readdirSync(CMP_LUA)
    .filter((f) => f.endsWith('.ts'))
    .map((f) => [f, Fs.readFileSync(Path.join(CMP_LUA, f), 'utf8')] as [string, string])
}


function keyCallers(): Array<[string, string]> {
  return luaComponents()
    .filter(([f]) => DEFINER !== f)
    .filter(([, src]) => /\bluaKey\(/.test(src))
}


describe('lua table key guard', () => {

  test('the language module alone defines the key helper', () => {
    const definers = luaComponents()
      .filter(([, src]) => LOCAL_DEF.test(src))
      .map(([f]) => f)

    deepStrictEqual(definers, [DEFINER],
      'luaKey is defined beside the keyword list it reads; a second copy drifts from it')
  })


  test('every lua component that emits a key imports the shared helper', () => {
    const missing = keyCallers()
      .filter(([, src]) => !IMPORTS_IT.test(src))
      .map(([f]) => f)

    deepStrictEqual(missing, [], 'these call luaKey without importing it')
  })


  test('the components that emit table keys are wired up', () => {
    const callers = keyCallers()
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
      'Wording_lua.ts',
      'fileexample_lua.ts',
      'utility_lua.ts',
    ])
  })

})
