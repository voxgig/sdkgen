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


// Each target's one predicate for the constructor's exemption and the mark:
// where it is defined, and the name the auth step calls it by.
const PREDICATE: Record<string, [string, RegExp, string]> = {
  ts: ['ts/src/utility/OptionUtility.ts', /^function secretsActive\(/m, 'secretsActive('],
  js: ['js/src/utility/OptionUtility.js', /^function secretsActive\(/m, 'secretsActive('],
  go: ['go/core/option.go', /^func SecretsActive\(/m, 'SecretsActive('],
  py: ['py/pkg/utility/option.py', /^def secrets_active\(/m, 'secrets_active('],
  php: ['php/utility/Option.php', /public static function secretsActive\(/, 'secretsActive('],
  rb: ['rb/utility/option.rb', /def self\.secrets_active\?\(/, 'secrets_active?('],
  lua: ['lua/utility/option.lua', /^local function secrets_active\(/m, 'secrets_active('],
  csharp: ['csharp/utility/Option.cs', /public static bool SecretsActive\(/, 'SecretsActive('],
  java: ['java/utility/Option.java', /public static boolean secretsActive\(/, 'secretsActive('],
  kotlin: ['kotlin/utility/Option.kt', /fun secretsActive\(/, 'secretsActive('],
  scala: ['scala/utility/Option.scala', /def secretsActive\(/, 'secretsActive('],
  swift: ['swift/Sources/ProjectNameSDK/utility/Option.swift', /public func secretsActive\(/,
    'secretsActive('],
  rust: ['rust/utility/option.rs', /pub fn secrets_active\(/, 'secrets_active('],
  c: ['c/utility/option.c', /^bool secrets_active\(/m, 'secrets_active('],
  cpp: ['cpp/utility/option.cpp', /^bool secretsActive\(/m, 'secretsActive('],
  zig: ['zig/utility/option.zig', /pub fn secrets_active\(/, 'secrets_active('],
  perl: ['perl/utility/option.pm', /^sub secrets_active \{/m, 'secrets_active('],
  clojure: ['clojure/src/sdk/option.clj', /\(defn secrets-active\? /, 'secrets-active? '],
  elixir: ['elixir/lib/projectname/option.ex', /def secrets_active\?\(/, 'secrets_active?('],
  ocaml: ['ocaml/sdk_option.ml', /^let secrets_active /m, 'secrets_active '],
}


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


// The secrets and station features each place the credential after the auth
// step, so either one active exempts the client and leaves the call unmarked.
describe('the exemption and the mark read one predicate', () => {

  test('every target has one', () => {
    assert.deepEqual(Object.keys(PREDICATE).sort(), [...TARGETS].sort())
  })

  for (const target of TARGETS) {
    test(target + ': the predicate names secrets and station, and the auth step reads it', () => {
      const [file, defined, called] = PREDICATE[target]
      const text = Fs.readFileSync(Path.join(SDK, 'tm', file), 'utf8')
      const at = text.search(defined)
      assert.ok(0 <= at, target + ': no predicate in ' + file)
      const body = text.slice(at, text.indexOf('\n\n', at))
      for (const name of ['secrets', 'station']) {
        assert.match(body, new RegExp('["\']' + name + '["\']'), target + ': ' + name + ' in\n' + body)
      }
      const step = Fs.readFileSync(Path.join(SDK, 'src', 'cmp', target, 'PrepareAuth_' + target + '.ts'),
        'utf8')
      assert.ok(step.includes(called), target + ': the auth step does not call ' + called)
    })
  }
})
