
import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { SCAFFOLD, STAGE, bundledLanguage, bundledTargets } from './generateharness'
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
    deepStrictEqual([copy.fence, copy.rank, copy.placeholders, copy.type?.canon],
      [own.fence, own.rank, own.placeholders, own.type?.canon])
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
})
