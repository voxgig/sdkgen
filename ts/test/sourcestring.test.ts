import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'
import Fs from 'node:fs'
import Path from 'node:path'

import { JSON_LANG, sourceString, stringLiteral } from '../dist/sdkgen.js'
import { valueLiteral } from '../dist/helpers/sourcestring'

import { bundledLanguage, bundledModule } from './generateharness'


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


// One value of each kind, as a document writes an option's.
describe('valueLiteral', () => {

  const VALUE = { 'a-b': 'x$', on: [true, -2, 0.5, null], none: [], open: {} }

  const WRITTEN: Record<string, string> = {
    c: `cmap(4, "a-b", v_str("x$"), "on", clist(4, v_bool(true), v_num(-2), v_num(0.5), v_null()), ` +
      `"none", v_list(), "open", v_map())`,
    clojure: `(vs/jm "a-b" "x$" "on" (vs/jt true -2 0.5 nil) "none" (vs/jt) "open" (vs/jm))`,
    cpp: `vmap({{"a-b", Value("x$")}, {"on", vlist({Value(true), Value(-2), Value(0.5), Value(nullptr)})}, ` +
      `{"none", vlist()}, {"open", vmap()}})`,
    csharp: `new Dictionary<string, object?> { ["a-b"] = "x$", ` +
      `["on"] = new List<object?> { true, -2L, 0.5, null }, ["none"] = new List<object?>(), ` +
      `["open"] = new Dictionary<string, object?>() }`,
    elixir: `%{"a-b" => "x$", "on" => [true, -2, 0.5, nil], "none" => [], "open" => %{}}`,
    go: `map[string]any{"a-b": "x$", "on": []any{true, -2, 0.5, nil}, "none": []any{}, "open": map[string]any{}}`,
    java: `Map.of("a-b", "x$", "on", java.util.List.of(true, -2L, 0.5, null), "none", java.util.List.of(), ` +
      `"open", Map.of())`,
    js: `{ 'a-b': 'x$', on: [true, -2, 0.5, null], none: [], open: {} }`,
    kotlin: `mutableMapOf<String, Any?>("a-b" to "x\\$", "on" to listOf<Any?>(true, -2L, 0.5, null), ` +
      `"none" to listOf<Any?>(), "open" to mutableMapOf<String, Any?>())`,
    lua: `{ ["a-b"] = "x$", on = { true, -2, 0.5, nil }, none = setmetatable({}, { __jsontype = "array" }), open = {} }`,
    ocaml: `(jo [("a-b", (Str "x$")); ("on", (ja [(Bool true); (Num (-2.)); (Num 0.5); Null])); ` +
      `("none", (empty_list ())); ("open", (empty_map ()))])`,
    perl: `{ 'a-b' => 'x$', 'on' => [1, -2, 0.5, undef], 'none' => [], 'open' => {} }`,
    php: `["a-b" => "x\\$", "on" => [true, -2, 0.5, null], "none" => [], "open" => []]`,
    py: `{"a-b": "x$", "on": [True, -2, 0.5, None], "none": [], "open": {}}`,
    rb: `{ "a-b" => "x$", "on" => [true, -2, 0.5, nil], "none" => [], "open" => {} }`,
    rust: `jo(vec![("a-b", Value::str("x$")), ` +
      `("on", Value::list(vec![Value::Bool(true), Value::Num(-2.0), Value::Num(0.5), Value::Null])), ` +
      `("none", Value::empty_list()), ("open", Value::empty_map())])`,
    scala: `java.util.Map.of("a-b", "x$", "on", java.util.List.of(java.lang.Boolean.TRUE, ` +
      `java.lang.Long.valueOf(-2L), java.lang.Double.valueOf(0.5), null), "none", java.util.List.of(), ` +
      `"open", java.util.Map.of())`,
    swift: `.map(VMap([("a-b", .string("x$")), ("on", .list([.bool(true), .int(-2), .double(0.5), .null])), ` +
      `("none", .list([])), ("open", .map(VMap()))]))`,
    ts: `{ 'a-b': 'x$', on: [true, -2, 0.5, null], none: [], open: {} }`,
    zig: `h.jo(&.{.{ "a-b", h.vstr("x$") }, .{ "on", h.ja(&.{ h.vbool(true), h.vnum(-2), h.vfloat(0.5), h.vnull() }) }, ` +
      `.{ "none", h.olist() }, .{ "open", h.omap() }})`,
  }

  test('every bundled SDK language writes each kind of value', () => {
    deepStrictEqual(Object.fromEntries(SDKS.map((t: string) => [t, valueLiteral(lang(t), VALUE)])), WRITTEN)
  })

  test('JavaScript reads the value back', () => {
    deepStrictEqual(new Function('return ' + valueLiteral(lang('js'), VALUE))(), VALUE)
  })

  test('a language that states nothing of a value writes the neutral form', () => {
    const plain = { name: 'cobol', string: { literal: JSON.stringify } }
    strictEqual(valueLiteral(plain, { a: ['x', 1, true, null, {}] }), '{ "a": ["x", 1, true, null, {}] }')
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


// The bytes of a class-file string constant: modified UTF-8.
function classFileBytes(text: string): number {
  let bytes = 0
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i)
    bytes += 0 < code && code < 0x80 ? 1 : code < 0x800 ? 2 : 3
  }
  return bytes
}


// The JVM targets each define the helper in their own language module.
const JVM = ['clojure', 'java', 'kotlin', 'scala']


describe('jvmStringChunks', () => {

  for (const target of JVM) {
    const { jvmStringChunks, JVM_CHUNK_BYTES } = bundledModule(target)

    describe(target, () => {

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
  }
})
