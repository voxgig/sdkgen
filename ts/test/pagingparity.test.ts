// Paging read per PORT, not per file — see COMMENT-NOTES.md.

import { test, describe } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { SCAFFOLD } from './actionharness'
import { PAGING_CASES, PAGING_WALKS } from './pagingcases'


const UNWALKED = ['clojure', 'csharp', 'elixir', 'ocaml', 'scala', 'swift', 'zig']


const PAGING_SOURCE: Record<string, string> = {
  c: 'feature/paging.c',
  clojure: 'src/sdk/features.clj',
  cpp: 'feature/paging.hpp',
  csharp: 'feature/PagingFeature.cs',
  elixir: 'lib/projectname/feature/paging.ex',
  go: 'feature/paging_feature.go',
  java: 'feature/PagingFeature.java',
  js: 'src/feature/paging/PagingFeature.js',
  kotlin: 'feature/PagingFeature.kt',
  lua: 'feature/paging_feature.lua',
  ocaml: 'sdk_features.ml',
  perl: 'feature/paging_feature.pm',
  php: 'feature/PagingFeature.php',
  py: 'pkg/feature/paging_feature.py',
  rb: 'feature/paging_feature.rb',
  rust: 'feature/paging.rs',
  scala: 'feature/PagingFeature.scala',
  swift: 'Sources/ProjectNameSDK/feature/PagingFeature.swift',
  ts: 'src/feature/paging/PagingFeature.ts',
  zig: 'feature/paging.zig',
}

const PAGING_SUITE: Record<string, string> = {
  c: 'tests/feature_test.c',
  clojure: 'test/sdk/test/feature.clj',
  cpp: 'test/feature_test.cpp',
  csharp: 'test/FeatureTest.cs',
  elixir: 'test/feature_test.exs',
  go: 'test/feature_test.go',
  java: 'test/FeatureTest.java',
  js: 'test/feature.test.js',
  kotlin: 'test/FeatureTest.kt',
  lua: 'test/feature_test.lua',
  ocaml: 'test/t_feature.ml',
  perl: 't/feature.t',
  php: 'test/FeatureTest.php',
  py: 'test/test_feature.py',
  rb: 'test/feature_test.rb',
  rust: 'tests/feature_test.rs',
  scala: 'sdktest/SdkTestMain.scala',
  swift: 'Tests/ProjectNameSDKTests/FeatureTest.swift',
  ts: 'test/feature.test.ts',
  zig: 'test/feature_test.zig',
}

const NO_FEATURES = ['go-cli', 'go-mcp', 'py-data']


function template(target: string, rel: string): string {
  const path = Path.join(SCAFFOLD, 'tm', target, ...rel.split('/'))
  ok(Fs.existsSync(path), target + ': no template at ' + rel)
  return Fs.readFileSync(path, 'utf8')
}


function source(target: string): string {
  return template(target, PAGING_SOURCE[target])
}


describe('paging parity', () => {

  test('every SDK target declares where its paging lives', () => {
    const shipped = Fs.readdirSync(Path.join(SCAFFOLD, 'tm'))
      .filter((n: string) => Fs.statSync(Path.join(SCAFFOLD, 'tm', n)).isDirectory())
      .filter((n: string) => !NO_FEATURES.includes(n))
      .sort()

    deepStrictEqual(shipped, Object.keys(PAGING_SOURCE).sort(),
      'the declared paging ports and the shipped targets disagree')
  })


  // Reading only camelCase loses the underscore APIs silently: hasMore
  // stays false forever.
  for (const spelling of ['next_cursor', 'next_page', 'has_more']) {
    test('every port reads ' + spelling, () => {
      const missing = Object.keys(PAGING_SOURCE)
        .filter((t: string) => !source(t).includes(spelling))
      deepStrictEqual(missing, [], 'ports not reading ' + spelling)
    })
  }


  // `nextPage` alone proves nothing: it is also a key of the record
  // PreResult builds. Match it beside the page PARAMETER write.
  test('every port prefers nextPage over page when building the request', () => {
    const PAGE_PARAM = /page[-_]?param/i

    const missing = Object.keys(PAGING_SOURCE).filter((t: string) => {
      const src = source(t)
      const lines = src.split('\n')
      return !lines.some((line: string, i: number) => {
        if (!PAGE_PARAM.test(line)) return false
        // A port reads it above the write or in it, and the selection wraps in
        // the wordier ones.
        return lines.slice(Math.max(0, i - 8), i + 8).join('\n').includes('nextPage')
      })
    })
    deepStrictEqual(missing, [],
      'ports not reading nextPage where the page parameter is set')
  })


  test('every port reads where the model says a list puts the parts of a page', () => {
    const missing = Object.keys(PAGING_SOURCE)
      .filter((t: string) => !/transform\W+page\b/.test(source(t)))
    deepStrictEqual(missing, [], 'ports not reading the page transform')
  })


  test('every port drives a list by what the config says of its paging', () => {
    deepStrictEqual(Object.keys(PAGING_SUITE).sort(), Object.keys(PAGING_SOURCE).sort())
    const missing = Object.keys(PAGING_SUITE).flatMap((t: string) => {
      const suite = template(t, PAGING_SUITE[t])
      return [...PAGING_CASES, ...(UNWALKED.includes(t) ? [] : PAGING_WALKS)]
        .filter((c: any) => !new RegExp(`["']${c.name}\\\\?["']`).test(suite))
        .map((c: any) => t + ': ' + c.name)
    })
    deepStrictEqual(missing, [], 'suites without a case')
  })


  // A next link is followed on the SDK's own origin, keeping the credential
  // the query carries.
  test('every port follows a next link with its credential query', () => {
    const missing = Object.keys(PAGING_SOURCE).filter((t: string) => {
      const src = source(t)
      return !(/follow/i.test(src) && /auth_?query/i.test(src) && /:\/\/\[\^\/\?#\]|'\?'|"\?"|\?#/.test(src))
    })
    deepStrictEqual(missing, [], 'ports not following a next link')
  })


  test('every port records a foreign link and reads the next option', () => {
    const missing = Object.keys(PAGING_SOURCE).filter((t: string) => {
      const src = source(t)
      return !(/["']foreign["']|\.foreign\b/.test(src) && src.split('\n')
        .some((line: string) => /next/.test(line) && /["']auto["']/.test(line)))
    })
    deepStrictEqual(missing, [], 'ports without the foreign record or the next option')
  })


  test('every port writes the record back into the control object', () => {
    const missing = Object.keys(PAGING_SOURCE).filter((t: string) => {
      const src = source(t)
      // Each port spells its control differently.
      return !src.split('\n').some((line: string) =>
        /ctrl/i.test(line) && /paging/i.test(line) &&
        /=|<-|put|set|oset|insert/i.test(line))
    })
    deepStrictEqual(missing, [], 'ports with no control write-back')
  })

})
