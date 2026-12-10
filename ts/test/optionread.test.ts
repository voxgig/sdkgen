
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

// A nil check or an assignment builds the context; it reads no option.
const GO_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\.Options\b(?!\s*(=[^=]|[!=]=\s*nil\b))/],
  ['the copy OptionsMap() hands a caller', /\.OptionsMap\(\)/],
  ['an option by a literal key in a map', /\bGet(Prop|Path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id',
    /\b[cC]onfig\s*\[\s*"options"\s*\]|\bGet(Prop|Path)\(\s*(ctx\.)?[cC]onfig\s*,\s*(\[\]any\{\s*)?"options\b/],
  ['a credential key constant', /\boption(Apikey|Secret)\b/],
]

// A consumer reads no option. It sets those its client takes, from flags and
// the environment, each at the path its record gives, never at a literal key.
const GO_CONSUMER_FORMS: [string, RegExp][] = [
  ...GO_FORMS,
  ['an option set at its default path',
    /\bf?opts\[\s*"(apikey|secret|server|base|feature)"\s*\]\s*=|map\[string\]any\{\s*"(apikey|secret|server|base)"\s*:/],
]

// The client's own map, where the client reads it rather than builds it.
const CLIENT_MAP = /\bthis\._options\??\.\w/
const GO_CLIENT_MAP = /\bGet(Prop|Path)\(\s*sdk\.options\b|\bsdk\.options\s*\[|:=\s*sdk\.options\b/

type Reader = {
  forms: [string, RegExp][], client: RegExp, boundary: RegExp, main: RegExp,
  root: string, skip?: RegExp,
}

const READERS: Record<string, Reader> = {
  ts: {
    forms: JS_FORMS,
    client: CLIENT_MAP,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)Utility\.ts$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.ts$/,
    root: 'src',
  },
  js: {
    forms: JS_FORMS,
    client: CLIENT_MAP,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)Utility\.js$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.js$/,
    root: 'src',
  },
  // go's sources sit at the top of its tree, beside its tests.
  go: {
    forms: GO_FORMS,
    client: GO_CLIENT_MAP,
    boundary: /[\\/](utility[\\/]make_options|core[\\/]option)\.go$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.go$/,
    root: '',
    skip: /^tm[\\/]go[\\/]test[\\/]|_test\.go$/,
  },
}

// A consumer builds no table, so none of its files is exempt.
for (const consumer of ['go-cli', 'go-mcp']) {
  READERS[consumer] = {
    forms: GO_CONSUMER_FORMS,
    client: GO_CLIENT_MAP,
    boundary: /^$/,
    main: /[\\/]fragment[\\/]main\.fragment\.go$/,
    root: '',
  }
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
  const reader = READERS[target]
  return [...files(Path.join(SDK, 'tm', target, reader.root)), ...files(Path.join(SDK, 'src', 'cmp', target))]
    .filter((path) => !SKIP.test(Path.basename(path)) && !SKIP.test(path) &&
      !reader.skip?.test(Path.relative(SDK, path)))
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
      if (/^\s*(\/\/|\*|\/\*)/.test(line)) {
        return
      }
      const where = Path.relative(SDK, path) + ':' + (i + 1)
      for (const [what, form] of reader.forms) {
        if (form.test(line)) {
          found.push(where + ': ' + what + ': ' + line.trim())
        }
      }
      if (reader.main.test(path) && reader.client.test(line)) {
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

    const goOld = [
      'testmode := true == vs.GetPath(options, []any{"__derived__", "testmode"})',
      'base, _ := ctx.Options["base"].(string)',
      'options := ctx.Client.OptionsMap()',
      'if name, ok := vs.GetPath(options, []any{"auth", "name"}).(string); ok && name != "" {',
      'configopts, _ := ctx.Config["options"].(map[string]any)',
      'apikey := vs.GetProp(options, optionApikey, notFound)',
      'return Allowed(vs.GetPath(sdk.options, []any{"allow", "op"}), op)',
      'options := sdk.options',
    ]
    for (const line of goOld) {
      assert.ok(GO_FORMS.some(([, form]) => form.test(line)) || GO_CLIENT_MAP.test(line), line)
    }
    const goBuilds = [
      '\tsdk.rootctx.Options = sdk.options',
      '\tif ctx.Options == nil && basectx != nil {',
      '\tout := vs.Clone(sdk.options)',
      '\tentity := core.ToMapAny(vs.GetProp(f.options, "entity"))',
    ]
    for (const line of goBuilds) {
      assert.ok(!GO_FORMS.some(([, form]) => form.test(line)) && !GO_CLIENT_MAP.test(line), line)
    }

    const consumerOld = [
      '    `\\t\\topts = map[string]any{"apikey": apikey}\\n\\t}\\n` :',
      '\t\topts["base"] = base',
      '\t\t\tfopts["feature"] = map[string]any{"binary": map[string]any{"active": true}}',
    ]
    for (const line of consumerOld) {
      assert.ok(GO_CONSUMER_FORMS.some(([, form]) => form.test(line)), line)
    }
    const consumerCalls = [
      '\t\topts := map[string]any{"overwrite": overwrite}',
      '\t\t\topts["name"] = given',
      '\t\t\topts["ifMatch"] = match',
    ]
    for (const line of consumerCalls) {
      assert.ok(!GO_CONSUMER_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  for (const target of Object.keys(READERS)) {
    test(target + ': no template or component reads an option the old way', () => {
      assert.ok(0 < sources(target).length, target + ': no sources to scan')
      assert.deepEqual(mapReads(target), [])
    })
  }
})
