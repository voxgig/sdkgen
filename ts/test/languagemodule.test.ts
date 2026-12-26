
import { test, describe } from 'node:test'
import { ok, deepStrictEqual, notStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { cmp } from 'jostraca'
import { memfs } from 'memfs'

import {
  SCAFFOLD, STAGE, bundledLanguage, bundledTargets, layeredFs, makeLog, makeModel, makeRoot,
} from './generateharness'
import { SdkGen } from '../dist/sdkgen.js'
import { bindTargets, languageFor, wordingFor } from '../dist/helpers/targetLanguage.js'


// ADR-008: each target states its own language, and the generator loads it.

const cmpFile = (target: string, file: string): string =>
  Path.join(SCAFFOLD, 'src', 'cmp', target, file + '_' + target + '.ts')

const modelOf = (target: Record<string, any>): any => ({ main: { kit: { target } } })


function consumes(target: string): string {
  const model = Fs.readFileSync(Path.join(SCAFFOLD, 'model', 'target', target + '.aontu'), 'utf8')
  return model.match(/^\s*consumes:\s*'([^']+)'/m)?.[1] ?? ''
}


// The top-level functions of a module, by name.
function functions(file: string): Record<string, string> {
  const out: Record<string, string> = {}
  for (const found of Fs.readFileSync(file, 'utf8').matchAll(/^function (\w+)\([\s\S]*?^}$/gm)) {
    out[found[1]] = found[0]
  }
  return out
}


describe('a target states its own language', () => {

  const targets = bundledTargets()

  test('every bundled target supplies a language module, and every SDK target its wording', () => {
    for (const target of targets) {
      const lang = bundledLanguage(target)
      ok('string' === typeof lang?.name && '' !== lang.name, target + ': LANG has no name')
      strictEqual(Fs.existsSync(cmpFile(target, 'Wording')), '' === consumes(target),
        target + ': an SDK target supplies Wording_' + target + '.ts, and a consumer none')
    }
  })

  test('the generator reads a bound target from its own module', () => {
    const model = modelOf(Object.fromEntries(targets.map((name: string) => [name, { name }])))
    bindTargets(model, STAGE)
    for (const target of targets) {
      strictEqual(languageFor(model, target), bundledLanguage(target), target)
      const wording = Path.join(STAGE, '.sdk', 'dist', 'cmp', target, 'Wording_' + target + '.js')
      if (Fs.existsSync(wording)) {
        strictEqual(wordingFor(model, target), require(wording).WORDING, target)
      }
    }
  })

  test('a target with no module reads as its origin did', () => {
    const copy = languageFor(modelOf({ gox: { name: 'gox', origname: 'go' } }), 'gox')
    const own = bundledLanguage('go')
    // The frozen tables name no type for the content of a file, which reads as a string there.
    const canon = Object.fromEntries(Object.entries(own.type!.canon!).filter(([key]) => 'BINARY' !== key))
    deepStrictEqual([copy.fence, copy.rank, copy.placeholders, copy.type?.canon],
      [own.fence, own.rank, own.placeholders, canon])
  })

  test('a target nobody has described reads the neutral form of every part', () => {
    const model = modelOf({ fsharp: { name: 'fsharp' } })
    const lang: any = languageFor(model, 'fsharp')
    strictEqual(lang.name, 'fsharp')
    deepStrictEqual(lang.type.canon, {})
    for (const part of ['reserved', 'globals', 'example', 'call', 'fence', 'rank', 'placeholders',
      'sdk', 'commands']) {
      strictEqual(lang[part], undefined, part)
    }
    const wording: any = wordingFor(model, 'fsharp')
    deepStrictEqual([wording.errors, wording.explanation, wording.intro],
      [undefined, undefined, undefined])
  })

  // A consumer carries the helpers of the language it wraps, as that target does.
  test('a consumer carries the helpers of the language it writes, word for word', () => {
    let shared = 0
    for (const target of targets.filter((name: string) => '' !== consumes(name))) {
      const own = functions(cmpFile(target, 'Language'))
      const wrapped = functions(cmpFile(consumes(target), 'Language'))
      for (const name of Object.keys(own).filter((fn: string) => null != wrapped[fn])) {
        strictEqual(own[name], wrapped[name],
          target + ': ' + name + ' differs from the one ' + consumes(target) + ' carries')
        shared++
      }
    }
    ok(0 < shared, 'no consumer shares a helper with the target it wraps')
  })

  // docgen writes an entity page's examples in each language that answers `bind`.
  test('a target that binds an example call keeps the result as its language does', () => {
    const kept = { expr: 'CALL', resultVar: 'planet', isVoid: false }
    const none = { expr: 'CALL', resultVar: 'removed', isVoid: true }
    const want: Record<string, string[]> = {
      go: ['planet, err := CALL\nif err != nil {\n    panic(err)\n}\nfmt.Println(planet)',
        'removed, err := CALL\nif err != nil {\n    panic(err)\n}\nfmt.Println(removed)'],
      js: ['const planet = await CALL', 'await CALL'],
      lua: ['local planet, err = CALL', 'local removed, err = CALL'],
      php: ['$planet = CALL;', 'CALL;'],
      py: ['planet = CALL', 'CALL'],
      rb: ['planet = CALL', 'CALL'],
      ts: ['const planet = await CALL', 'await CALL'],
    }
    const binding = targets.filter((name: string) => null != bundledLanguage(name).example?.bind)
    deepStrictEqual(binding, Object.keys(want))
    for (const target of binding) {
      const bind = bundledLanguage(target).example.bind
      deepStrictEqual([bind(kept), bind(none)], want[target], target)
    }
  })
})


// Generation copies the model and reloads its components; neither may lose
// what the targets supply.
describe('a binding outlives copies of the model and reloads', () => {

  const targets = bundledTargets()

  test('a copy of the model, or one read through a proxy, reads what its targets supply', () => {
    const model = modelOf(Object.fromEntries(targets.map((name: string) => [name, { name }])))
    bindTargets(model, STAGE)
    const wrapped = (obj: any): any => new Proxy(obj, {
      get: (t: any, p: any, r: any) => {
        const val = Reflect.get(t, p, r)
        return null != val && 'object' === typeof val ? wrapped(val) : val
      },
    })
    const copies = [
      { ...model },
      { ...model, main: { ...model.main, kit: { ...model.main.kit, repo: { host: 'h', path: 'p' } } } },
      wrapped(model),
    ]
    for (const copy of copies) {
      for (const target of targets) {
        strictEqual(languageFor(copy, target), bundledLanguage(target), target)
      }
    }
  })

  test('a fresh load of the binding module reads what a generation bound', () => {
    const model = modelOf({ go: { name: 'go' } })
    bindTargets(model, STAGE)
    const file = require.resolve('../dist/helpers/targetLanguage.js')
    const held = require.cache[file]
    delete require.cache[file]
    try {
      const fresh = require(file)
      notStrictEqual(fresh.languageFor, languageFor, 'the module did not load afresh')
      strictEqual(fresh.languageFor(model, 'go'), bundledLanguage('go'))
    }
    finally {
      require.cache[file] = held
    }
  })

  // Last in the file: the rebuild evicts and reloads modules this file holds.
  test('a rebuild binds the language modules its reloaded components import', async () => {
    const seen: any[] = []
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-rebind-'))
    const rootfile = Path.join(dir, 'Root.js')
    ;(globalThis as any).__sdkgenRebind = (lang: any, binding: any) => makeRoot([
      cmp(function Probe(props: any) {
        if ('go' === props.target.name) {
          seen.push([binding.languageFor(props.ctx$.model, 'go'), lang.LANG])
        }
      }),
    ])
    Fs.writeFileSync(rootfile, [
      'const lang = require(' +
        JSON.stringify(Path.join(STAGE, '.sdk', 'dist', 'cmp', 'go', 'Language_go.js')) + ')',
      'const binding = require(' +
        JSON.stringify(require.resolve('../dist/helpers/targetLanguage.js')) + ')',
      'module.exports = { Root: globalThis.__sdkgenRebind(lang, binding) }',
    ].join('\n') + '\n')

    const cwd = process.cwd()
    process.chdir(SCAFFOLD)
    try {
      const build = await SdkGen.makeBuild({ folder: STAGE, root: rootfile } as any)
      for (let run = 0; run < 2; run++) {
        const { fs } = memfs({})
        const res = await build(makeModel(['go']), { fs: layeredFs(fs), log: makeLog(), spec: {} }, {})
        ok(res.ok, 'run ' + run)
      }
    }
    finally {
      process.chdir(cwd)
      Fs.rmSync(dir, { recursive: true, force: true })
    }

    strictEqual(seen.length, 2)
    notStrictEqual(seen[0][1], seen[1][1], 'the rebuild did not reload the components')
    seen.forEach(([bound, own]: any[], run: number) => strictEqual(bound, own, 'run ' + run))
  })
})
