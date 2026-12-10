
import { test, describe } from 'node:test'
import assert from 'node:assert/strict'

import Fs from 'node:fs'
import Path from 'node:path'

import { shippedProvides } from '../dist/helpers/applicability.js'


// D37's first check, ahead of the moved-options lane: in a target that reads
// its options through the table, no source reads one from the options map.
// Only the files that build the table and read it may walk that map.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')

// Sources that emit tests or documents are outside the scan.
const SKIP = /(^|[\\/])(Test|Readme|fileexample)[^\\/]*$|\.test\.fragment\./

const JS_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b_?(ctx|rootctx)\??\.options\b(?!\s*=[^=])/],
  ['the copy options() hands a caller', /\b_?client\??\.options\(\)/],
  ['the client\'s own options map', /\b_client\??\._options\b/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id', /\bconfig\??\.options\??\.\w/],
  ['a credential key constant', /\bOPTION_(apikey|secret)\b/],
]

const PY_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b_?(ctx|rootctx)\.options\b(?!\s*=[^=])/],
  ['the copy options_map() hands a caller', /\b_?client\.options_map\(\)/],
  ['the client\'s own options map', /\b_client\._options\b/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id', /\bconfig(\.get\(\s*["']options["']|\[\s*["']options["']\s*\])/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
]

// The client's own map, where the client reads it rather than builds it.
const CLIENT_MAP = /\bthis\._options\??\.\w/
const PY_CLIENT_MAP = /\bself\._?options\b\s*(\.get\(|\[)|\bget(prop|path)\(\s*self\._?options\b/

// A py target's templates comment with a hash, its components as ts does.
const PY_COMMENT = /^\s*(#|\/\/|\*|\/\*)/

type Reader = {
  forms: [string, RegExp][], boundary: RegExp, main: RegExp,
  tree?: string, comment?: RegExp, client?: RegExp,
}

const READERS: Record<string, Reader> = {
  ts: {
    forms: JS_FORMS,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)Utility\.ts$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.ts$/,
  },
  js: {
    forms: JS_FORMS,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)Utility\.js$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.js$/,
  },
  py: {
    forms: PY_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.py$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.py$/,
    tree: 'pkg', comment: PY_COMMENT, client: PY_CLIENT_MAP,
  },
  'py-data': {
    forms: PY_FORMS,
    boundary: /[\\/]pkg[\\/]options\.py$/,
    main: /[\\/]Main_py-data\.ts$/,
    tree: 'pkg', comment: PY_COMMENT, client: PY_CLIENT_MAP,
  },
}


function files(dir: string): string[] {
  if (!Fs.existsSync(dir)) {
    return []
  }
  return Fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = Path.join(dir, entry.name)
    return entry.isDirectory() ? files(path) : [path]
  })
}


function targets(): string[] {
  return Fs.readdirSync(Path.join(SDK, 'model', 'target'))
    .filter((name) => name.endsWith('.aontu'))
    .map((name) => name.replace(/\.aontu$/, ''))
    .sort()
}


function sources(target: string): string[] {
  const tree = READERS[target]?.tree ?? 'src'
  return [...files(Path.join(SDK, 'tm', target, tree)), ...files(Path.join(SDK, 'src', 'cmp', target))]
    .filter((path) => !SKIP.test(Path.basename(path)) && !SKIP.test(path))
}


// Each line that reads an option from the options map, with what it reads.
function mapReads(target: string): string[] {
  const reader = READERS[target]
  const found: string[] = []
  for (const path of sources(target)) {
    if (reader.boundary.test(path)) {
      continue
    }
    const lines = Fs.readFileSync(path, 'utf8').split('\n')
    lines.forEach((line, i) => {
      if ((reader.comment ?? /^\s*(\/\/|\*|\/\*)/).test(line)) {
        return
      }
      const where = Path.relative(SDK, path) + ':' + (i + 1)
      for (const [what, form] of reader.forms) {
        if (form.test(line)) {
          found.push(where + ': ' + what + ': ' + line.trim())
        }
      }
      if (reader.main.test(path) && (reader.client ?? CLIENT_MAP).test(line)) {
        found.push(where + ': the client\'s own options map: ' + line.trim())
      }
    })
  }
  return found
}


describe('options are read through the table', () => {

  test('every target that reads options through the table has its read forms here', () => {
    const tabled = targets().filter((target) => shippedProvides(target).includes('option'))
    assert.ok(tabled.includes('ts') && tabled.includes('js'), JSON.stringify(tabled))
    assert.deepEqual(tabled.filter((target) => null == READERS[target]), [],
      'a target provides `option` with no read forms to scan for')
  })


  test('each form finds the read it names', () => {
    const old = [
      "const listed = options.__derived__?.scheme?.needs",
      "const base = null == ctx.spec ? ctx.options?.base : ctx.spec.base",
      "const options = this._client.options()",
      "const auth = this._client._options.auth",
      "const secret = getprop(options, OPTION_secret, NOTFOUND)",
      "const declared = ctx.config?.options?.auth",
      "if (!allowed(this._options.allow.op, 'direct')) {",
    ]
    for (const line of old) {
      assert.ok(JS_FORMS.some(([, form]) => form.test(line)) || CLIENT_MAP.test(line), line)
    }
    assert.ok(!JS_FORMS.some(([, form]) => form.test('    this._rootctx.options = this._options')))
  })


  test('py: each form finds the read it names', () => {
    const old = [
      'testmode = vs.getpath(options, "__derived__.testmode") is True',
      'limit = numeric_option((ctx.options or {}).get("maxBuffer"), 16777216)',
      'options = ctx.client.options_map()',
      'b = vs.getprop(options, "base")',
      'co = config.get("options")',
      'secret = vs.getprop(options, OPTION_SECRET, NOT_FOUND)',
      'if vs.getpath(self.options, "feature.test.active") is True:',
    ]
    for (const line of old) {
      assert.ok(PY_FORMS.some(([, form]) => form.test(line)) || PY_CLIENT_MAP.test(line), line)
    }
    assert.ok(!PY_FORMS.some(([, form]) => form.test('        self._rootctx.options = self.options')))
  })


  for (const target of Object.keys(READERS)) {
    test(target + ': no template or component reads an option the old way', () => {
      assert.ok(0 < sources(target).length, target + ': no sources to scan')
      assert.deepEqual(mapReads(target), [])
    })
  }
})
