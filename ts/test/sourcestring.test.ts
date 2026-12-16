import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'
import Fs from 'node:fs'
import Path from 'node:path'

import { jvmStringChunks, sourceString, stringLiteral } from '../dist/sdkgen.js'
import { DOLLAR, JVM_CHUNK_BYTES } from '../dist/helpers/sourcestring.js'


// The SDK targets: each prints its configuration from a Config component.
const CMP = Path.join(__dirname, '..', 'project', '.sdk', 'src', 'cmp')
const SDKS = Fs.readdirSync(CMP).filter((t: string) => Fs.existsSync(Path.join(CMP, t, `Config_${t}.ts`))).sort()


describe('sourceString', () => {

  test('every bundled SDK language has an escape, and JSON has one', () => {
    strictEqual(SDKS.length, 20)
    deepStrictEqual(SDKS.filter((t: string) => null == DOLLAR[t]), [])
    ok(null != DOLLAR.json)
  })

  test('no dollar sign survives, and JSON and JavaScript read the text back', () => {
    const text = 'cost $$name$$ and $1 and $'
    for (const lang of Object.keys(DOLLAR)) {
      ok(!sourceString(lang, text).includes('$'), lang)
    }
    strictEqual(JSON.parse('"' + sourceString('json', text) + '"'), text)
    strictEqual(new Function('return "' + sourceString('js', text) + '"')(), text)
  })

  test("C's escape stops before a following hex digit", () => {
    strictEqual(sourceString('c', '$a1'), '\\044a1')
  })

  test('a language it does not know is refused', () => {
    throws(() => sourceString('cobol', '$'), /no string escape for the language 'cobol'/)
  })
})


describe('stringLiteral', () => {

  test('kotlin writes a form feed as a unicode escape, and keeps a backslash before f', () => {
    strictEqual(stringLiteral('kotlin', 'a\fb'), '"a\\u000cb"')
    strictEqual(stringLiteral('kotlin', 'a\\fb'), '"a\\\\fb"')
    strictEqual(stringLiteral('kotlin', '$x'), '"\\$x"')
  })

  test('JSON and JavaScript read the literal back', () => {
    const text = `it's "x" \\ $y #@z \f\n`
    strictEqual(JSON.parse(stringLiteral('json', text)), text)
    strictEqual(new Function('return ' + stringLiteral('js', text))(), text)
  })

  test('a language it does not know is refused', () => {
    throws(() => stringLiteral('cobol', 'x'))
  })
})


// The bytes of a class-file string constant: modified UTF-8.
function classFileBytes(text: string): number {
  let bytes = 0
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i)
    bytes += 0 < code && code < 0x80 ? 1 : code < 0x800 ? 2 : 3
  }
  return bytes
}


describe('jvmStringChunks', () => {

  test('a megabyte of JSON is a few dozen pieces, each well inside a string constant', () => {
    const json = JSON.stringify(Array.from({ length: 20000 }, (_, i) =>
      ({ name: 'field' + i, title: 'Título ' + i, note: 'ünïcødé € \u{1F600}' })))
    ok(1000000 < json.length, 'the text is only ' + json.length + ' characters')
    const chunks = jvmStringChunks(json)
    strictEqual(chunks.join(''), json)
    ok(chunks.length <= Math.ceil(classFileBytes(json) / JVM_CHUNK_BYTES),
      chunks.length + ' pieces')
    for (const chunk of chunks) {
      ok(classFileBytes(chunk) < JVM_CHUNK_BYTES + 6, 'a piece of ' + classFileBytes(chunk) + ' bytes')
    }
  })

  test('NUL takes two bytes, as a class file stores it', () => {
    deepStrictEqual(jvmStringChunks('\u0000\u0000', 2), ['\u0000', '\u0000'])
    deepStrictEqual(jvmStringChunks('aaaa', 2), ['aa', 'aa'])
    deepStrictEqual(jvmStringChunks('\u20ac\u20ac', 3), ['\u20ac', '\u20ac'])
  })

  test('a surrogate pair is never cut', () => {
    const astral = '\u{1F600}'.repeat(5)
    const chunks = jvmStringChunks(astral, 3)
    strictEqual(chunks.join(''), astral)
    deepStrictEqual(chunks, Array(5).fill('\u{1F600}'))
  })

  test('an empty text is one empty piece', () => {
    deepStrictEqual(jvmStringChunks(''), [''])
  })
})
