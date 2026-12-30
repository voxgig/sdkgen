import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


// Every SDK target splits its pipeline into one source per utility, named as
// the ts target names it (ADR-007), with the target's own casing.

const SDK = Path.join(__dirname, '..', 'project', '.sdk')
const TM = Path.join(SDK, 'tm')
const CMP = Path.join(SDK, 'src', 'cmp')

const CONSUMER_TARGETS = ['go-cli', 'go-mcp', 'py-data']


// The reference list, as ts names each utility (<Name>Utility.ts). The ts
// template tree alone does not hold it: PrepareAuth is emitted by a component.
const UTILITIES = [
  'Binary', 'Clean', 'Done', 'FeatureAdd', 'FeatureHook', 'FeatureInit', 'Fetcher',
  'Graphql', 'MakeContext', 'MakeError', 'MakeFetchDef', 'MakeOptions', 'MakePoint',
  'MakeRequest', 'MakeResponse', 'MakeResult', 'MakeSpec', 'MakeUrl', 'Media',
  'OpKey', 'Option', 'Origin', 'Param', 'Plain', 'PrepareAuth', 'PrepareBody', 'PrepareHeaders',
  'PrepareMethod',
  'PrepareParams', 'PreparePath', 'PrepareQuery', 'Random', 'ResultBasic', 'ResultBody',
  'ResultHeaders', 'Transfer', 'TransformRequest', 'TransformResponse',
]


const snake = (name: string) => name.replace(/([a-z0-9])([A-Z])/g, '$1_$2').toLowerCase()

type Layout = { dir: string, files: (name: string) => string[] }

// Where each target keeps its utilities, and the file names one has.
const LAYOUT: Record<string, Layout> = {
  c: { dir: 'utility', files: (n) => [snake(n) + '.c'] },
  clojure: { dir: 'src/sdk', files: (n) => [snake(n) + '.clj'] },
  cpp: { dir: 'utility', files: (n) => [snake(n) + '.hpp', snake(n) + '.cpp'] },
  csharp: { dir: 'utility', files: (n) => [n + '.cs'] },
  elixir: { dir: 'lib/projectname', files: (n) => [snake(n) + '.ex'] },
  go: { dir: 'utility', files: (n) => [snake(n) + '.go'] },
  java: { dir: 'utility', files: (n) => [n + '.java'] },
  js: { dir: 'src/utility', files: (n) => [n + 'Utility.js'] },
  kotlin: { dir: 'utility', files: (n) => [n + '.kt'] },
  lua: { dir: 'utility', files: (n) => [snake(n) + '.lua'] },
  ocaml: { dir: '', files: (n) => ['sdk_' + snake(n) + '.ml'] },
  perl: { dir: 'utility', files: (n) => [snake(n) + '.pm'] },
  php: { dir: 'utility', files: (n) => [n + '.php'] },
  py: { dir: 'pkg/utility', files: (n) => [snake(n) + '.py'] },
  rb: { dir: 'utility', files: (n) => [snake(n) + '.rb'] },
  rust: { dir: 'utility', files: (n) => [snake(n) + '.rs'] },
  scala: { dir: 'utility', files: (n) => [n + '.scala'] },
  swift: { dir: 'Sources/ProjectNameSDK/utility', files: (n) => [n + '.swift'] },
  ts: { dir: 'src/utility', files: (n) => [n + 'Utility.ts'] },
  zig: { dir: 'utility', files: (n) => [snake(n) + '.zig'] },
}


const allBut = (...has: string[]) => UTILITIES.filter((name) => !has.includes(name))

const ORIGIN = 'the origin rule, apiOrigin and the bare mark, is in ts and js first'
const PLAIN = 'its value type is closed, so every value of a call has a JSON form'
const RANDOM = 'random hex digits come from a function of the helpers or the feature options'

// The targets not yet split, each with exactly the utilities it lacks. An
// entry that differs from what the target lacks fails, so the list shrinks
// as each target is split.
const PENDING: Record<string, { missing: string[], reason: string }> = {
  clojure: { missing: allBut('Binary', 'MakeOptions', 'Option', 'Plain', 'PrepareAuth'),
    reason: 'the pipeline is one namespace, src/sdk/core.clj' },
  scala: { missing: allBut('Binary', 'Fetcher', 'Graphql', 'MakeOptions', 'MakeSpec', 'Media',
    'Option', 'Plain', 'PrepareAuth', 'Transfer'),
    reason: 'grouped: FeatureUtils.scala, Make.scala, Misc.scala, Prepare.scala, ' +
      'Results.scala and Transform.scala' },
  swift: { missing: allBut('Binary', 'Fetcher', 'Graphql', 'MakeError', 'MakeOptions', 'Media',
    'OpKey', 'Option', 'PrepareAuth', 'Transfer'),
    reason: 'grouped: Feature.swift, Make.swift, Prepare.swift and ResultUtil.swift' },
  zig: { missing: allBut('MakeOptions', 'Option', 'Origin', 'PrepareAuth'),
    reason: 'the pipeline beyond the option utilities is one file, core/utility.zig' },
  go: { missing: ['Option', 'Origin', 'Plain', 'Random'],
    reason: 'the accessors are in core/option.go, where templates call them; ' +
      'moving them waits for 5.0.0; ' + ORIGIN + '; core/plain.go reads the values of a call, ' +
      'since the context calls it; and ' + RANDOM },
  ...Object.fromEntries(['csharp', 'elixir', 'java', 'kotlin', 'lua', 'perl', 'php', 'py',
    'rb'].map((target) =>
    [target, { missing: ['Origin', 'Random'], reason: ORIGIN + '; and ' + RANDOM }])),
  ...Object.fromEntries(['c', 'ocaml'].map((target) =>
    [target, { missing: ['Origin', 'Plain', 'Random'], reason: ORIGIN + '; ' + PLAIN + '; and ' + RANDOM }])),
  ...Object.fromEntries(['cpp', 'rust'].map((target) =>
    [target, { missing: ['Plain', 'Random'], reason: PLAIN + '; and ' + RANDOM }])),
}


function sdkTargets(): string[] {
  const manifest = JSON.parse(Fs.readFileSync(
    Path.join(SDK, '..', 'sdkgen-package.json'), 'utf8'))
  return manifest.provides.target.filter((t: string) => !CONSUMER_TARGETS.includes(t)).sort()
}


function targetExt(target: string): string {
  const model = Fs.readFileSync(Path.join(SDK, 'model', 'target', target + '.aontu'), 'utf8')
  return /^\s*ext:\s*(\w+)/m.exec(model)?.[1] ?? ''
}


// A file the template tree holds, or the utility's own component emits.
function present(target: string, name: string, file: string): boolean {
  if (Fs.existsSync(Path.join(TM, target, LAYOUT[target].dir, file))) return true
  const cmp = Path.join(CMP, target, name + '_' + target + '.ts')
  if (!Fs.existsSync(cmp)) return false
  const src = Fs.readFileSync(cmp, 'utf8')
  const stem = file.replace(/\.[^.]+$/, '')
  return src.includes(`'${file}'`) ||
    (file === stem + '.' + targetExt(target) && src.includes(`'${stem}.' + target.ext`))
}


function missing(target: string): string[] {
  return UTILITIES.filter((name) =>
    !LAYOUT[target].files(name).every((file) => present(target, name, file)))
}


describe('utility tree', () => {

  test('the reference list is the ts target\'s utilities', () => {
    const vendored = JSON.parse(Fs.readFileSync(Path.resolve(__dirname, '..', 'test', 'vendored.json'), 'utf8'))
    const shipped = new Set(Object.values(vendored.library)
      .flatMap((lib: any) => Object.keys(lib.file)))
    const templated = Fs.readdirSync(Path.join(TM, 'ts', 'src', 'utility'))
      .filter((f) => !shipped.has('tm/ts/src/utility/' + f))
      .map((f) => /^([A-Z]\w*)Utility\.ts$/.exec(f)?.[1])
    const emitted = Fs.readdirSync(Path.join(CMP, 'ts'))
      .map((f) => /^([A-Z]\w*)_ts\.ts$/.exec(f)?.[1])
      .filter((name) => null != name && Fs.readFileSync(Path.join(CMP, 'ts', name + '_ts.ts'), 'utf8')
        .includes(`'${name}Utility.' + target.ext`))
    deepStrictEqual([...templated, ...emitted].filter((n) => null != n).sort(), [...UTILITIES].sort())
  })


  test('every SDK target declares where its utilities live', () => {
    deepStrictEqual(Object.keys(LAYOUT).sort(), sdkTargets())
    deepStrictEqual(Object.keys(PENDING).filter((t) => !sdkTargets().includes(t)), [],
      'a pending entry names no SDK target')
  })


  for (const target of Object.keys(LAYOUT).sort()) {
    test(target + ': one source per utility, named as ts names it', () => {
      const lacks = missing(target)
      const pending = PENDING[target]
      ok(null == pending || 0 < pending.missing.length, target + ': an empty pending entry')
      deepStrictEqual(lacks, pending?.missing ?? [],
        null == pending
          ? target + ': no source for these utilities in ' + Path.posix.join(target, LAYOUT[target].dir)
          : target + ': the pending entry no longer matches what the target lacks; update or remove it')
    })
  }
})
