// Streaming read per PORT, as paging is: see COMMENT-NOTES.md.

import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { SCAFFOLD } from './actionharness'


const STREAMING_SOURCE: Record<string, string> = {
  c: 'feature/streaming.c',
  clojure: 'src/sdk/features.clj',
  cpp: 'feature/streaming.hpp',
  csharp: 'feature/StreamingFeature.cs',
  elixir: 'lib/projectname/feature/streaming.ex',
  go: 'feature/streaming_feature.go',
  java: 'feature/StreamingFeature.java',
  js: 'src/feature/streaming/StreamingFeature.js',
  kotlin: 'feature/StreamingFeature.kt',
  lua: 'feature/streaming_feature.lua',
  ocaml: 'sdk_features.ml',
  perl: 'feature/streaming_feature.pm',
  php: 'feature/StreamingFeature.php',
  py: 'pkg/feature/streaming_feature.py',
  rb: 'feature/streaming_feature.rb',
  rust: 'feature/streaming.rs',
  scala: 'feature/StreamingFeature.scala',
  swift: 'Sources/ProjectNameSDK/feature/StreamingFeature.swift',
  ts: 'src/feature/streaming/StreamingFeature.ts',
  zig: 'feature/streaming.zig',
}

const NO_FEATURES = ['go-cli', 'go-mcp', 'py-data']

const KEEPS_NO_STREAM = 'A failed result keeps no stream'


describe('streaming parity', () => {

  test('every SDK target declares where its streaming lives', () => {
    const shipped = Fs.readdirSync(Path.join(SCAFFOLD, 'tm'))
      .filter((n: string) => Fs.statSync(Path.join(SCAFFOLD, 'tm', n)).isDirectory())
      .filter((n: string) => !NO_FEATURES.includes(n))
      .sort()
    deepStrictEqual(shipped, Object.keys(STREAMING_SOURCE).sort(),
      'the declared streaming ports and the shipped targets disagree')
  })


  // A stream on a failed result yields nothing and ends without the error.
  test('every port attaches no stream to a result carrying an error', () => {
    const missing = Object.keys(STREAMING_SOURCE).filter((t: string) => {
      const path = Path.join(SCAFFOLD, 'tm', t, ...STREAMING_SOURCE[t].split('/'))
      ok(Fs.existsSync(path), t + ': no streaming source at ' + STREAMING_SOURCE[t])
      const lines = Fs.readFileSync(path, 'utf8').split('\n')
      const at = lines.findIndex((line: string) => line.includes(KEEPS_NO_STREAM))
      return at < 0 || !/err/i.test(lines.slice(at + 1, at + 5).join('\n'))
    })
    deepStrictEqual(missing, [], 'ports streaming a failed result')
  })

})
