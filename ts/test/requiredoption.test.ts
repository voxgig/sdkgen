import { test, describe, before } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import {
  AUTH_REQUIRED, BASIC_TEMPLATED, REQUIRED_OPTIONS, bundledTargets, docsRoot, generateFiles, makeModel,
} from './generateharness'

import { CODEC_MODEL } from './codeccases'


// What the documents of a project that requires options of its clients say:
// outside test mode, a client made without one of them is refused.

// How each language makes a client, and how many live ones its documents show.
const MAKES: Record<string, [RegExp, number]> = {
  c: [/\bdemo_sdk_new\(/, 4],
  clojure: [/\(api\/make-sdk\b/, 3],
  cpp: [/\bDemoSDK::create\(|\bmake_shared<DemoSDK>\(/, 2],
  csharp: [/\bnew DemoSDK\(/, 3],
  elixir: [/\bDemo\.new\(/, 3],
  go: [/\bsdk\.New(DemoSDK)?\(/, 3],
  java: [/\bnew DemoSDK\(/, 3],
  js: [/\bnew DemoSDK\(/, 4],
  kotlin: [/\bDemoSDK\(/, 3],
  lua: [/\bsdk\.new\(/, 3],
  ocaml: [/\bSdk_client\.make0?\b/, 3],
  perl: [/\bDemoSDK->new\b/, 3],
  php: [/\bnew DemoSDK\(/, 3],
  py: [/\bDemoSDK\(/, 3],
  rb: [/\bDemoSDK\.new\b/, 3],
  rust: [/\bDemoSDK::new\(/, 3],
  scala: [/\bnew DemoSDK\(/, 3],
  swift: [/\bDemoSDK\(/, 3],
  ts: [/\bnew DemoSDK\(/, 5],
  zig: [/\bDemoSDK\.new\(/, 3],
}
const TARGETS = Object.keys(MAKES)

// Those of the codec model's file examples, in the README and the reference.
const FILE_CLIENTS = 5

// What a client that sets REQUIRED_OPTIONS holds, in every language.
const SET = ['buffer', '16777216', 'ratio', '0.5', 'region', 'eu-west-1', 'sandbox', 'shard', 'span', 'count', 'from',
  'tags', 'zones', 'west', 'east', 'weight']
const IDS = ['limit.buffer', 'ratio', 'region', 'sandbox', 'shard', 'span', 'tags', 'zones']

const LEVEL = "main: kit: option: 'feature.log.level': required: true\n"
// What a client sets for BASIC_TEMPLATED where the project requires its credential.
const HELD = ['username', 'DEMO_APIKEY', 'password', 'DEMO_SECRET', 'tenant', '<tenant>']
// Options a project adds to a bundled feature, which start with no value.
const GRADE = "main: kit: option: 'feature.binary.grade': { type: '`$STRING`', required: true, example: 'fine' }\n"
const MARK = "main: kit: option: 'feature.paging.mark': { type: '`$STRING`', required: true, example: 'm1' }\n"


// The code blocks a document writes in a target's language.
function blocks(doc: string, target: string): string[] {
  const tag = ({ py: 'python', rb: 'ruby' } as Record<string, string>)[target] ?? target
  return [...doc.matchAll(/^```(\w+)\n([\s\S]*?)^```$/gm)].filter((m) => tag === m[1]).map((m) => m[2])
}

// Whether a block shows how the constructor is called, and is no client to run.
function signature(block: string): boolean {
  return /[( ]\$?options(\)|\?|:|, &err|\n)/.test(block) && !/\boptions(\.put|\.entries| = )/.test(block)
}

// The blocks of a target's documents that make a client outside test mode.
function live(files: Record<string, string>, target: string): string[] {
  return ['README.md', target + '/README.md', target + '/REFERENCE.md']
    .flatMap((path) => blocks(files[path], target))
    .filter((block) => MAKES[target][0].test(block) && !signature(block) && !/\btest\b/.test(block))
}

function sets(shown: string[], count: number, words: string[]): void {
  strictEqual(shown.length, count, shown.join('\n---\n'))
  shown.forEach((block) => deepStrictEqual(words.filter((word) => !block.includes(word)), [], block))
}


describe('the documents of a project that requires options of its clients', () => {
  const files: Record<string, Record<string, string>> = {}

  before(async () => {
    const make = async (extra: string, features: string[]) =>
      generateFiles(makeModel(TARGETS, undefined, extra, features), docsRoot({ nodes: [] }))
    files.none = await make(BASIC_TEMPLATED, ['test', 'log'])
    files.asked = await make(BASIC_TEMPLATED + REQUIRED_OPTIONS + LEVEL, ['test', 'log'])
    files.slots = await make(CODEC_MODEL + REQUIRED_OPTIONS + GRADE, ['test', 'log', 'binary'])
    files.held = await make(CODEC_MODEL + BASIC_TEMPLATED + AUTH_REQUIRED, ['test', 'log', 'binary'])
  })

  test('every bundled SDK target is here', () => {
    deepStrictEqual(TARGETS, bundledTargets().filter((t: string) => !/^go-|-data$/.test(t)).sort())
  })

  for (const target of TARGETS) {
    test(target + ': each live client sets every one of them, and none where the project requires none', () => {
      sets(live(files.asked, target), MAKES[target][1], SET)
      const plain = live(files.none, target)
      strictEqual(plain.length, MAKES[target][1])
      deepStrictEqual(plain.filter((block) => /16777216|eu-west-1/.test(block)), [])
    })

    test(target + ': the client of a file example sets one of the feature it turns on, and no other client does', () => {
      const [on, off] = [true, false].map((want) => live(files.slots, target)
        .filter((block) => want === (/\bbinary\b/.test(block) && /\bactive\b/.test(block))))
      sets(on, FILE_CLIENTS, [...SET, 'grade', 'fine'])
      ok(0 < off.length && !off.some((block) => block.includes('grade')), off.join('\n---\n'))
    })

    test(target + ': the client of a file example holds the credential and the server variable the project requires', () => {
      sets(live(files.held, target).filter((block) => /\bbinary\b/.test(block) && /\bactive\b/.test(block)),
        FILE_CLIENTS, HELD)
    })

    test(target + ': the options tables mark them, and the section of a feature names its own', () => {
      for (const path of [target + '/README.md', target + '/REFERENCE.md']) {
        const marked = [...files.asked[path].matchAll(/^\| `([^`]+)` \|.* \*\*Required\.\*\*/gm)].map((m) => m[1])
        deepStrictEqual(marked, ['server.variable', ...IDS], path)
        const note = '\nWith `log` on, a client made without `level` is refused, except in test mode.\n'
        ok(files.asked[path].includes(note), path + ' does not say when `level` is required')
        ok(!files.none[path].includes('is refused, except in test mode'), path)
      }
    })
  }
})


describe('py-data passes the options the project requires to data()', () => {
  const files: Record<string, Record<string, string>> = {}

  // The calls of data() that the README, the agent guide and the notebook show.
  function calls(of: Record<string, string>): string[] {
    const cells = JSON.parse(of['py-data/notebooks/quickstart.ipynb']).cells
      .filter((cell: any) => 'code' === cell.cell_type).map((cell: any) => cell.source.join(''))
    return [...blocks(of['py-data/README.md'], 'py'), ...blocks(of['py-data/AGENTS.md'], 'py'), ...cells]
      .flatMap((text: string) => text.match(/^ad = data\((?:[^\n]*\)|[^\n]*\n(?: {4}[^\n]*\n)+\))/gm) ?? [])
  }

  before(async () => {
    const make = async (extra: string, features: string[]) =>
      generateFiles(makeModel(['py', 'py-data'], undefined, extra, features), docsRoot({ nodes: [] }))
    files.none = await make('', ['test', 'log'])
    files.asked = await make(REQUIRED_OPTIONS + LEVEL, ['test', 'log'])
    files.based = await make(BASIC_TEMPLATED + REQUIRED_OPTIONS, ['test', 'log'])
    files.paged = await make(REQUIRED_OPTIONS + MARK, ['test', 'log', 'paging'])
  })

  test('in every document, and none where the project requires none', () => {
    sets(calls(files.asked), 3, SET)
    deepStrictEqual(calls(files.none), Array(3).fill('ad = data()'))
  })

  test('beside the base URL, where the server needs a value', () => {
    sets(calls(files.based), 4, [...SET, 'base_url="https://'])
  })

  // data() turns paging on only for a caller who sets nothing of it.
  test('with paging on beside an option of its own', () => {
    sets(calls(files.paged), 3, [...SET, 'feature={"paging": {"active": True, "mark": "m1"}}'])
  })
})
