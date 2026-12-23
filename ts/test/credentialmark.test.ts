import { test, describe } from 'node:test'
import assert from 'node:assert/strict'

import Fs from 'node:fs'
import Path from 'node:path'


// The credential mark is the auth step's alone. A feature that wraps the
// transport may run on the copy of the call an attempt gets from the timeout
// feature, so a mark written there reaches the caller only where that attempt
// was taken in time.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')

const TARGETS = ['ts', 'js', 'go', 'py', 'php', 'rb', 'lua', 'csharp', 'java', 'kotlin',
  'scala', 'swift', 'rust', 'c', 'cpp', 'zig', 'perl', 'clojure', 'elixir', 'ocaml']

const VENDORED = /[\\/](struct|voxgigstruct|voxgig_struct|sekreto|plugins|node_modules)[\\/]/

const TESTS = /(^|[\\/])(test|tests|t|sdktest)[\\/]/

const FEATURE = /(^|[\\/])features?([\\/._]|$)|_feature\.|Feature\./

// Each target's spelling of the mark on the call's context.
const MARK = new RegExp([
  /\bout\.credential\b/,
  /\b[Oo]ut\[\s*["']credential["']\s*\]/,
  /\{out\}\{credential\}/,
  /\bout\.put\(\s*"credential"/,
  /\bout_set\(\s*"credential"/,
  /\bextra\[\s*"credential"\s*\]/,
  /ctx_out_extra_set\([^,]*,\s*"credential"/,
  /scratch_set\s+\w+\s+"credential"/,
  /out-set!\s+\w+\s+"credential"/,
  /getprop\(\w+,\s*"out"\),\s*"credential"/,
].map((re) => re.source).join('|'))


function files(dir: string): string[] {
  return Fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = Path.join(dir, entry.name)
    return entry.isDirectory() ? files(path) : [path]
  })
}


function marks(file: string): string[] {
  return Fs.readFileSync(file, 'utf8').split('\n').flatMap((line, n) =>
    MARK.test(line) ? [Path.relative(SDK, file) + ':' + (n + 1)] : [])
}


describe('only the auth step marks a credential', () => {

  for (const target of TARGETS) {
    test(target + ': the auth step marks, and no feature does', () => {
      const step = Path.join(SDK, 'src', 'cmp', target, 'PrepareAuth_' + target + '.ts')
      assert.notDeepEqual(marks(step), [], target + ': the pattern does not see the auth step mark')

      const tree = Path.join(SDK, 'tm', target)
      const features = files(tree).filter((file) => {
        const rel = Path.relative(tree, file)
        return FEATURE.test(rel) && !TESTS.test(rel) && !VENDORED.test(file)
      })
      assert.ok(features.some((file) => /secrets/i.test(Path.basename(file))),
        target + ': no secrets feature source was read')
      assert.deepEqual(features.flatMap(marks), [])
    })
  }
})
