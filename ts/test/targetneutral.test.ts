
import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { bundledTargets, generateFiles, makeModel, makeRoot } from './generateharness'


// ADR-008: the generator names no target. This scans its source, its base
// model and its CLI for a target's name in any form, and holds what it finds
// to the pins, which may only shrink.

const TS = Path.resolve(__dirname, '..')

const PINS_FILE = Path.join(TS, 'test', 'targetneutral-pins.json')

// Set by `npm run targetneutral-update`.
const UPDATE = '1' === process.env.SDKGEN_TARGETNEUTRAL_UPDATE

const CORE = ['src', 'model', 'bin']

const LEGACY = 'src/legacy/'

// The loader falls back to it for a target that supplies no module, and each
// package entry re-exports what a published pack still calls by name.
const LEGACY_IMPORTERS = ['src/helpers/targetLanguage.ts', 'src/sdkgen.ts', 'src/testkit.ts']

const SCANNED = /\.(ts|aontu)$|^voxgig-sdkgen$/

// Upstream's source, vendored into the generator at the targets' tag: only a
// resync changes it, and the vendor guard holds it to its hash.
const VENDORED = new Set(Object.values<any>(JSON.parse(
  Fs.readFileSync(Path.join(TS, 'test', 'vendored.json'), 'utf8')).library)
  .filter((entry) => 'generator' === entry.root)
  .flatMap((entry) => Object.keys(entry.file)))

const MANIFEST = JSON.parse(
  Fs.readFileSync(Path.join(TS, 'project', 'sdkgen-package.json'), 'utf8'))

const BUNDLED: string[] = MANIFEST.provides.target

// Targets a pack supplies; none is listed in this repository's manifest.
const PACKAGED = ['dart', 'haskell', 'lean', 'seneca-provider', 'terraform-provider', 'postman',
  'ts-seed', 'ts-mock']

// Other spellings a target takes inside an identifier or a sentence.
const SPELLINGS = new Map<string, string>([
  ['clj', 'clojure'], ['cs', 'csharp'], ['golang', 'go'], ['typescript', 'ts'],
  ['javascript', 'js'], ['python', 'py'], ['ruby', 'rb'], ['c#', 'csharp'], ['c++', 'cpp'],
  ['jvm', 'java'],
])

const GO_TOOL = /\bgo (get|install|build|test|mod|work|run|vet)\b|\bgo\.(mod|sum|work)\b/g

const TARGETS = [...BUNDLED, ...PACKAGED]

// A one-letter name reads as a variable, so it counts only where it is quoted
// whole, keys a map or begins a compound identifier.
const WORDS = new Set(TARGETS.filter((name) => 2 < name.length && !name.includes('-')))

const TITLES: [RegExp, string][] = BUNDLED
  .map((name) => [name, targetTitle(name)] as [string, string])
  .filter(([, title]) => 1 < title.length && !title.includes(' '))
  .map(([name, title]) => [new RegExp('(?<![A-Za-z0-9_])' + escapeRe(title) + '(?![A-Za-z0-9_+#])', 'g'), name])


function targetTitle(name: string): string {
  const model = Fs.readFileSync(
    Path.join(TS, 'project', '.sdk', 'model', 'target', name + '.aontu'), 'utf8')
  const found = model.match(/^\s*title:\s*'?([^'\n]+?)'?\s*$/m)
  return null == found ? '' : found[1]
}


function escapeRe(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
}


function files(dir: string): string[] {
  return Fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = Path.join(dir, entry.name)
    return entry.isDirectory() ? files(path) : SCANNED.test(entry.name) ? [path] : []
  }).sort()
}


type Piece = { kind: 'code' | 'text', value: string }


// Source split into code and the text of its string literals, comments
// dropped. A regular expression is skipped whole, since a quote inside one
// would open a string that never closes; `hash` reads an aontu file.
function pieces(source: string, hash: boolean): Piece[] {
  const out: Piece[] = []
  let code = ''
  let tail = ''
  let i = 0

  const flush = () => {
    if ('' !== code) out.push({ kind: 'code', value: code })
    code = ''
  }

  const text = (value: string) => {
    flush()
    out.push({ kind: 'text', value })
    tail = '"'
  }

  const quoted = (quote: string) => {
    let value = ''
    i++
    while (i < source.length && quote !== source[i]) {
      if ('\\' === source[i]) {
        value += source[i + 1] ?? ''
        i += 2
        continue
      }
      if (!hash && '`' === quote && '$' === source[i] && '{' === source[i + 1]) {
        text(value)
        value = ''
        i += 2
        read(true)
        continue
      }
      value += source[i++]
    }
    i++
    text(value)
  }

  const regexStarts = () => '' === tail || /[(,=:[!&|?{};+\-*%<>~^]/.test(tail) ||
    /\b(return|typeof|case|in|of|delete|void|throw)\s*$/.test(code)

  const read = (inTemplate: boolean) => {
    let depth = 0
    while (i < source.length) {
      const c = source[i]
      const next = source[i + 1]

      if (inTemplate && '}' === c && 0 === depth) {
        i++
        flush()
        return
      }
      if (hash ? '#' === c : '/' === c && '/' === next) {
        while (i < source.length && '\n' !== source[i]) i++
        continue
      }
      if (!hash && '/' === c && '*' === next) {
        const end = source.indexOf('*/', i + 2)
        i = -1 === end ? source.length : end + 2
        continue
      }
      if ('\'' === c || '"' === c || '`' === c) {
        quoted(c)
        continue
      }
      if (!hash && '/' === c && regexStarts()) {
        let inClass = false
        i++
        while (i < source.length && '\n' !== source[i] && ('/' !== source[i] || inClass)) {
          if ('\\' === source[i]) i++
          else if ('[' === source[i]) inClass = true
          else if (']' === source[i]) inClass = false
          i++
        }
        i++
        tail = '"'
        continue
      }
      if ('{' === c) depth++
      if ('}' === c) depth--
      if (!/\s/.test(c)) tail = c
      code += c
      i++
    }
    flush()
  }

  read(false)
  return out
}


function segments(ident: string): string[] {
  return ident.split(/_+|(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])/)
    .filter((part) => '' !== part).map((part) => part.toLowerCase())
}


function nameOf(word: string): string | undefined {
  const lower = word.toLowerCase()
  return TARGETS.includes(lower) ? lower : SPELLINGS.get(lower)
}


function count(found: Record<string, number>, token: string): void {
  found[token] = (found[token] ?? 0) + 1
}


function scanCode(code: string, found: Record<string, number>): void {
  for (const match of code.matchAll(/[A-Za-z_$][A-Za-z0-9_$]*/g)) {
    const ident = match[0]
    const parts = segments(ident)

    if (1 === parts.length) {
      const name = TARGETS.includes(ident) ? ident : SPELLINGS.get(ident)
      if (null == name) continue
      const key = /^\s*\??:(?!:)/.test(code.slice(match.index + ident.length))
      const before = code.slice(0, match.index)
      const member = /\.\s*$/.test(before) && !/\.\.\.\s*$/.test(before)
      if (WORDS.has(ident) || 1 < ident.length && (key || member)) {
        count(found, name)
      }
      continue
    }

    const named = new Set(parts
      .filter((part, at) => 1 < part.length || 0 === at)
      .map(nameOf).filter((name): name is string => null != name))
    named.forEach((name) => count(found, name))
  }
}


function scanText(text: string, found: Record<string, number>): void {
  if (TARGETS.includes(text)) {
    count(found, text)
    return
  }

  for (const word of text.matchAll(/[A-Za-z][A-Za-z0-9#+-]*/g)) {
    const lower = word[0].toLowerCase()
    if (word[0] === lower && (WORDS.has(lower) || TARGETS.includes(lower) && lower.includes('-'))) {
      count(found, lower)
    }
    else if (2 < lower.length && SPELLINGS.has(lower)) {
      count(found, SPELLINGS.get(lower)!)
    }
  }
  for (const [title, name] of TITLES) {
    for (const _hit of text.matchAll(title)) count(found, name)
  }
  for (const _hit of text.matchAll(GO_TOOL)) count(found, 'go')
}


function scan(file: string): Record<string, number> {
  const found: Record<string, number> = {}
  const source = Fs.readFileSync(file, 'utf8')
  for (const piece of pieces(source, file.endsWith('.aontu'))) {
    if ('code' === piece.kind) scanCode(piece.value, found)
    else scanText(piece.value, found)
  }
  return Object.fromEntries(Object.entries(found).sort(([a], [b]) => a < b ? -1 : 1))
}


type Pin = { file: string, reason: string, names: Record<string, number> }


function findings(): Record<string, Record<string, number>> {
  const out: Record<string, Record<string, number>> = {}
  for (const dir of CORE) {
    for (const file of files(Path.join(TS, dir))) {
      const rel = Path.relative(TS, file).split(Path.sep).join('/')
      if (VENDORED.has(rel)) continue
      const found = scan(file)
      if (0 < Object.keys(found).length) {
        out[rel] = found
      }
    }
  }
  return out
}


function total(names: Record<string, number>): number {
  return Object.values(names).reduce((sum, n) => sum + n, 0)
}


describe('the generator names no target', () => {

  const found = findings()
  const pinned: { pins: Pin[] } = Fs.existsSync(PINS_FILE) ?
    JSON.parse(Fs.readFileSync(PINS_FILE, 'utf8')) : { pins: [] }

  if (UPDATE) {
    const reasons = Object.fromEntries(pinned.pins.map((pin) => [pin.file, pin.reason]))
    const pins = Object.keys(found).sort().map((file) =>
      ({ file, reason: reasons[file] ?? 'TODO', names: found[file] }))
    Fs.writeFileSync(PINS_FILE, JSON.stringify({ pins }, null, 2) + '\n')
    return
  }

  test('every mention is pinned, and no pin is stale', () => {
    const pins = Object.fromEntries(pinned.pins.map((pin) => [pin.file, pin.names]))
    const unpinned = Object.keys(found).filter((file) => null == pins[file])
    const stale = Object.keys(pins).filter((file) => null == found[file])
    const moved = Object.keys(found).filter((file) => null != pins[file] &&
      JSON.stringify(pins[file]) !== JSON.stringify(found[file]))
      .map((file) => file + ': pinned ' + JSON.stringify(pins[file]) + ', found ' +
        JSON.stringify(found[file]))

    deepStrictEqual({ unpinned, stale, moved }, { unpinned: [], stale: [], moved: [] },
      'the generator names a target outside test/targetneutral-pins.json, or a pin no longer ' +
      'matches. A target\'s knowledge goes in its own tree (ADR-008); once a file names fewer, ' +
      'run npm run targetneutral-update and commit the pins.')
  })

  test('every pin gives its reason', () => {
    deepStrictEqual(pinned.pins.filter((pin) => !/^(pending|legacy|not a target): \S/.test(pin.reason))
      .map((pin) => pin.file), [],
      'a pin\'s reason starts with pending:, legacy: or not a target:, and says which')
  })

  test('a legacy pin is a file of the legacy folder, and each of those is one', () => {
    const wrong = pinned.pins.filter((pin) =>
      pin.file.startsWith(LEGACY) !== pin.reason.startsWith('legacy:')).map((pin) => pin.file)
    deepStrictEqual(wrong, [], 'legacy: is the reason for a file under ' + LEGACY + ', and only there')
  })

  test('only the package entries and the language loader import the legacy folder', () => {
    const importers = files(Path.join(TS, 'src'))
      .map((file) => Path.relative(TS, file).split(Path.sep).join('/'))
      .filter((file) => !file.startsWith(LEGACY))
      .filter((file) => /from '(\.\.?\/)+legacy(\/[A-Za-z]+)?'/.test(
        Fs.readFileSync(Path.join(TS, file), 'utf8')))
    deepStrictEqual(importers, LEGACY_IMPORTERS)
  })

  test('generating every bundled target resolves no name in the legacy folder', async () => {
    const { legacyUses } = require('../dist/legacy/language.js')
    legacyUses()
    await generateFiles(makeModel(bundledTargets()), makeRoot())
    deepStrictEqual(legacyUses(), [],
      'a bundled target took its language from the legacy tables: it passed a name to a ' +
      'helper, or supplies no src/cmp/<target>/Language_<target>.ts')
  })

  test('the pins are sorted, one to a file', () => {
    const names = pinned.pins.map((pin) => pin.file)
    deepStrictEqual(names, [...new Set(names)].sort())
  })

  test('the scan finds a planted name of each kind', () => {
    const planted: [string, string][] = [
      ['const x = \'rust\'', 'rust'],
      ['const t = { go: 1 }', 'go'],
      ['function zigName() {}', 'zig'],
      ['const RB_RESERVED = 1', 'rb'],
      ['x = "the Kotlin SDK"', 'kotlin'],
      ['x = `run go get ${m}`', 'go'],
      ['if (t.dart) {}', 'dart'],
      ['const s = cString(x)', 'c'],
    ]
    for (const [source, name] of planted) {
      const hit: Record<string, number> = {}
      for (const piece of pieces(source, false)) {
        if ('code' === piece.kind) scanCode(piece.value, hit)
        else scanText(piece.value, hit)
      }
      ok(0 < (hit[name] ?? 0), 'missed ' + name + ' in: ' + source)
    }

    const clean: Record<string, number> = {}
    const quiet = '// the rust target\nconst c = (n: number) => c + 1 /* lua */\n' +
      'const q = s.replace(/\'/g, "x") // php\nconst t = `a ${b ? `x` : d} e` // zig\n'
    for (const piece of pieces(quiet, false)) {
      if ('code' === piece.kind) scanCode(piece.value, clean)
      else scanText(piece.value, clean)
    }
    deepStrictEqual(clean, {})
  })

  test('the scan skips a file only while the vendor manifest holds it there', () => {
    ok(0 < VENDORED.size, 'the generator vendors nothing, so the skip has nothing to excuse')
    for (const rel of VENDORED) {
      ok(Fs.existsSync(Path.join(TS, rel)), rel + ' is in the vendor manifest but not on disk')
      ok(CORE.some((dir) => rel.startsWith(dir + '/')), rel + ' is outside the scanned trees')
    }
  })

  test('the pending total is reported', () => {
    const pending = pinned.pins.filter((pin) => pin.reason.startsWith('pending:'))
    const legacy = pinned.pins.filter((pin) => pin.reason.startsWith('legacy:'))
    console.log('targetneutral: ' + pending.length + ' file(s) pending with ' +
      pending.reduce((sum, pin) => sum + total(pin.names), 0) + ' mention(s), ' +
      legacy.length + ' legacy with ' + legacy.reduce((sum, pin) => sum + total(pin.names), 0))
  })
})
