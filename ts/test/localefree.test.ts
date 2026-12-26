
import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { SCAFFOLD, bundledTargets, generateFiles, makeModel, makeRoot } from './generateharness'


// A program that takes its user's language changes what these calls do: in
// Turkish `I` in small is not `i`, and in German 2.5 is written 2,5.
// An SDK reads and writes the same everywhere, so its own code calls none of
// them. `finds` holds a call that each part of the pattern is there for.
type Row = { targets: string[], follows: RegExp, finds: string[], apart?: Apart }

// A program a test gives an interpreter of its own: it takes no locale and
// holds none of the test's names.
type Apart = { text: RegExp, held: RegExp }

// A printf conversion of a fraction, told from a percent-encoded byte.
const FRACTION = '%[-+ #0,]*[\\d*]?(?:\\.(?:\\d+|\\*))?l?[efg](?![0-9A-Fa-f])'
const QUOTED = '"[^"\\n]*' + FRACTION + '[^"\\n]*"'

const ROWS: Row[] = [
  {
    targets: ['c', 'cpp'],
    follows: new RegExp('\\b(?:to(?:lower|upper)|is(?:alnum|alpha|lower|upper|space|punct|print)|' +
      'strto(?:d|f|ld)|sto(?:d|f|ld)|atof|strn?casecmp|strcoll)\\s*\\(|' + QUOTED),
    finds: ['tolower(c)', 'isspace(*s)', 'strtod(s, &end)', 'std::stod(text)', 'strcasecmp(a, b)',
      'snprintf(buf, sizeof(buf), "%.17g", d)'],
  },
  {
    targets: ['lua'],
    follows: new RegExp('\\bstring\\.(?:lower|upper)\\b|:(?:lower|upper)\\(\\)|\\bformat\\(' + QUOTED),
    finds: ['string.lower(name)', 'name:upper()', 'string.format("%.1f", n)'],
    apart: { text: /\[(=*)\[\n[\s\S]*?\]\1\]/g, held: /\bascii\.\w+/ },
  },
  {
    targets: ['clojure'],
    follows: new RegExp('/(?:lower|upper)-case\\b|\\(\\.to(?:Lower|Upper)Case\\b(?![\\s\\S]{0,200}?Locale/ROOT)|' +
      '\\(format\\s+' + QUOTED),
    finds: ['(str/lower-case name)', '(.toUpperCase ^String method)', '(format "%.2f" n)'],
  },
  {
    targets: ['java', 'kotlin', 'scala'],
    follows: new RegExp('(?<!\\bCharacter)\\.to(?:Lower|Upper)Case\\b(?!\\((?:java\\.util\\.)?Locale\\.ROOT\\))|' +
      '\\bformat\\(\\s*' + QUOTED + '|\\bf' + QUOTED + '|' + QUOTED + '\\.format(?:ted)?\\('),
    finds: ['name.toLowerCase()', 'name.toUpperCase == other', 'String.format("%.10f", n)', 'f"$n%.2f"',
      '"%.2f".format(n)'],
  },
  {
    targets: ['csharp'],
    follows: new RegExp('\\.To(?:Lower|Upper)\\(\\)|\\bConvert\\.ToString\\((?:[^(),]|\\([^()]*\\))*\\)|' +
      '\\.(?:StartsWith|EndsWith|LastIndexOf)\\("(?:[^"\\\\]|\\\\.)*"\\)|' +
      '\\bRegexOptions\\.IgnoreCase\\b(?!\\s*\\|\\s*[\\w.]*\\bRegexOptions\\.CultureInvariant)'),
    finds: ['name.ToLower()', 'Convert.ToString(value)', 'Convert.ToString(pair.Get("v"))',
      'text.StartsWith("http")', 'new Regex(link, RegexOptions.IgnoreCase)'],
  },
  {
    targets: ['swift'],
    follows: /\b(?:lower|upper)cased\(with:|\blocalized(?:Lower|Upper)case\b|\bNumberFormatter\b/,
    finds: ['name.lowercased(with: .current)', 'name.localizedLowercase', 'NumberFormatter()'],
  },
  {
    targets: ['ts', 'js'],
    follows: /\.toLocale(?:(?:Lower|Upper)Case|String)\(/,
    finds: ['name.toLocaleLowerCase()', 'n.toLocaleString()'],
  },
  { targets: ['perl'], follows: /\buse locale\b/, finds: ['use locale;'] },
]

// Letters and numbers follow no locale in these languages, whatever is called.
const FREE = ['elixir', 'go', 'ocaml', 'php', 'py', 'rb', 'rust', 'zig']

// Each emits the language of the target it wraps.
const CONSUMERS = ['go-cli', 'go-mcp', 'py-data']

const VENDORED: string[] = Object.values<any>(JSON.parse(
  Fs.readFileSync(Path.join(__dirname, '..', 'test', 'vendored.json'), 'utf8')).library)
  .filter((entry) => 'generator' !== entry.root)
  .flatMap((entry) => Object.keys(entry.file))

const FEATURES = Fs.readdirSync(Path.join(SCAFFOLD, 'model', 'feature'))
  .filter((f) => f.endsWith('.aontu') && 'feature-index.aontu' !== f).map((f) => f.replace(/\.aontu$/, ''))


function templates(target: string): string[] {
  const held = new Set(VENDORED)
  const root = Path.join(SCAFFOLD, 'tm', target)
  return Fs.readdirSync(root, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => Path.relative(SCAFFOLD, Path.join(entry.parentPath, entry.name)).split(Path.sep).join('/'))
    .filter((path) => !held.has(path))
}

function calls(row: Row, path: string, text: string): string[] {
  const at = (index: number) => path + ':' + text.slice(0, index).split('\n').length + ': '
  const astray: string[] = []
  const own = null == row.apart ? text : text.replace(row.apart.text, (program, _level, index) => {
    const name = row.apart!.held.exec(program)
    if (null != name) astray.push(at(index + name.index) + name[0] + ' in a program of its own')
    return program.replace(/[^\n]/g, ' ')
  })
  return [...own.matchAll(new RegExp(row.follows, 'g'))].map((m) => at(m.index) + m[0]).concat(astray)
}


describe('no SDK reads or writes by the locale of its process', () => {

  test('every bundled target is in the table or needs no row', () => {
    deepStrictEqual([...ROWS.flatMap((row) => row.targets), ...FREE, ...CONSUMERS].sort(),
      [...bundledTargets()].sort())
  })

  test('each pattern finds the calls it is there for', () => {
    for (const row of ROWS) {
      for (const call of row.finds) {
        ok(0 < calls(row, 'sample', call).length, row.targets.join(' ') + ': not found: ' + call)
      }
    }
  })

  test('a program a lua test starts keeps the interpreter\'s own calls and names none of the test\'s', () => {
    const row = ROWS.find((one) => null != one.apart)!
    const starts = (line: string) => calls(row, 'sample', 'local SERVER = [==[\nlocal k = "K"\n' + line + '\n]==]\nk:lower()\n')
    deepStrictEqual(starts('k = k:lower()'), ['sample:5: :lower()'])
    deepStrictEqual(starts('k = ascii.lower(k)'),
      ['sample:5: :lower()', 'sample:3: ascii.lower in a program of its own'])
  })

  test('no template makes such a call', () => {
    const found: string[] = []
    for (const row of ROWS) {
      for (const target of row.targets) {
        const files = templates(target)
        ok(20 < files.length, target + ': ' + files.length + ' templates of its own')
        for (const path of files) {
          found.push(...calls(row, path, Fs.readFileSync(Path.join(SCAFFOLD, path), 'utf8')))
        }
      }
    }
    deepStrictEqual(found, [])
  })

  test('no generated file makes such a call', async () => {
    const targets = ROWS.flatMap((row) => row.targets)
    const out = await generateFiles(makeModel(targets, undefined,
      "main: kit: config: auth: { active: true, prefix: '', in: 'header', name: 'X-Declared' }",
      FEATURES), makeRoot())
    const held = new Set(VENDORED.map((path) => path.split('/')[1] + ' ' + Path.basename(path)))
    const found: string[] = []
    for (const row of ROWS) {
      for (const target of row.targets) {
        const files = Object.entries(out).filter(([path]) => path.startsWith(target + '/') &&
          !path.endsWith('.md') && !held.has(target + ' ' + Path.basename(path)))
        ok(20 < files.length, target + ': ' + files.length + ' generated files')
        for (const [path, text] of files) found.push(...calls(row, path, text))
      }
    }
    deepStrictEqual(found, [])
  })
})
