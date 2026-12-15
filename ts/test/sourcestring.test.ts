import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'
import Fs from 'node:fs'
import Path from 'node:path'

import { JSON_LANG, sourceString, stringLiteral } from '../dist/sdkgen.js'

import { bundledLanguage } from './generateharness'


// The SDK targets: each prints its configuration from a Config component.
const CMP = Path.join(__dirname, '..', 'project', '.sdk', 'src', 'cmp')
const SDKS = Fs.readdirSync(CMP).filter((t: string) => Fs.existsSync(Path.join(CMP, t, `Config_${t}.ts`))).sort()


const lang = (target: string): any => bundledLanguage(target)


describe('sourceString', () => {

  test('every bundled SDK language has an escape, and JSON has one', () => {
    strictEqual(SDKS.length, 20)
    deepStrictEqual(SDKS.filter((t: string) => null == lang(t).string?.dollar), [])
    ok(null != JSON_LANG.string?.dollar)
  })

  test('no dollar sign survives, and JSON and JavaScript read the text back', () => {
    const text = 'cost $$name$$ and $1 and $'
    for (const target of SDKS) {
      ok(!sourceString(lang(target), text).includes('$'), target)
    }
    strictEqual(JSON.parse('"' + sourceString(JSON_LANG, text) + '"'), text)
    strictEqual(new Function('return "' + sourceString(lang('js'), text) + '"')(), text)
  })

  test("C's escape stops before a following hex digit", () => {
    strictEqual(sourceString(lang('c'), '$a1'), '\\044a1')
  })

  test('a language that states no escape is refused', () => {
    throws(() => sourceString({ name: 'cobol' }, '$'), /no string escape for the language 'cobol'/)
  })
})


describe('stringLiteral', () => {

  test('kotlin writes a form feed as a unicode escape, and keeps a backslash before f', () => {
    strictEqual(stringLiteral(lang('kotlin'), 'a\fb'), '"a\\u000cb"')
    strictEqual(stringLiteral(lang('kotlin'), 'a\\fb'), '"a\\\\fb"')
    strictEqual(stringLiteral(lang('kotlin'), '$x'), '"\\$x"')
  })

  test('JSON and JavaScript read the literal back', () => {
    const text = `it's "x" \\ $y #@z \f\n`
    strictEqual(JSON.parse(stringLiteral(JSON_LANG, text)), text)
    strictEqual(new Function('return ' + stringLiteral(lang('js'), text))(), text)
  })

  test('a language that states no literal is refused', () => {
    throws(() => stringLiteral({ name: 'cobol' }, 'x'), /no string literal for the language 'cobol'/)
  })
})


// A component that predates the language modules passes the name.
describe('a bundled language is still taken by name', () => {

  test('each answers as its own module does', () => {
    const text = `it's "x" \\ $y #@z \f\n`
    for (const target of SDKS) {
      strictEqual(sourceString(target, text), sourceString(lang(target), text), target)
      strictEqual(stringLiteral(target, text), stringLiteral(lang(target), text), target)
    }
    strictEqual(sourceString('json', text), sourceString(JSON_LANG, text))
  })

  test('a name nobody knows is refused', () => {
    throws(() => sourceString('cobol', '$'), /no string escape for the language 'cobol'/)
    throws(() => stringLiteral('cobol', 'x'))
  })
})
