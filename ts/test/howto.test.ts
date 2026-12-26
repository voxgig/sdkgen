import { test, describe, before } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { memfs } from 'memfs'

import { SdkGen, fact } from '../dist/sdkgen'

import { SCAFFOLD, STAGE, layeredFs, makeLog, makeModel, makeRoot } from './generateharness'


// The how-to guides build clients outside test mode. Where the project
// requires its credential, each construction passes every option the
// credential fact lists, read as the target's quick start reads it; where it
// does not, the how-to reads as it did.
const KIT = 'kit'
const CMP = Path.join(SCAFFOLD, 'src', 'cmp')
const TARGETS = Fs.readdirSync(CMP)
  .filter((t: string) => Fs.existsSync(Path.join(CMP, t, `ReadmeHowto_${t}.ts`))).sort()

const KEY = "main: kit: config: auth: { active: true, prefix: 'Bearer', in: 'header', name: 'Authorization' }\n"
const BASIC = "main: kit: config: auth: { active: true, prefix: 'Basic', basic: true, in: 'header', name: 'Authorization' }\n"
const REQUIRED = 'main: kit: config: auth: required: true\n'

// Each target's constructor outside test mode, as its documents spell it.
const SDK = '[A-Z]\\w*SDK'
const CTOR: Record<string, RegExp> = {
  c: /\w+_sdk_new\s*\(/,
  clojure: /\(api\/make-sdk\b/,
  cpp: new RegExp('make_shared<' + SDK + '>\\s*\\('),
  csharp: new RegExp('new\\s+' + SDK + '\\s*\\('),
  elixir: /\b[A-Z]\w*\.new\s*\(/,
  go: new RegExp('\\.New' + SDK + '\\s*\\('),
  java: new RegExp('new\\s+' + SDK + '\\s*\\('),
  js: new RegExp('new\\s+' + SDK + '\\s*\\('),
  kotlin: new RegExp('(?<![\\w.])' + SDK + '\\s*\\('),
  lua: /\bsdk\.new\s*\(/,
  ocaml: /\bSdk_client\.make\b/,
  perl: new RegExp(SDK + '->new\\b'),
  php: new RegExp('new\\s+' + SDK + '\\s*\\('),
  py: new RegExp('(?<![\\w.])' + SDK + '\\s*\\('),
  rb: new RegExp(SDK + '\\.new\\b'),
  rust: new RegExp(SDK + '::new\\s*\\('),
  scala: new RegExp('new\\s+' + SDK + '\\s*\\('),
  swift: new RegExp('(?<![\\w.])' + SDK + '\\s*\\('),
  ts: new RegExp('new\\s+' + SDK + '\\s*\\('),
  zig: new RegExp(SDK + '\\.new\\s*\\('),
}

// A client the test feature is switched on for is in test mode: never refused.
const TEST_MODE = /\btest\b[^\n]{0,24}\bactive\b/


async function generate(extra: string): Promise<{ kit: any, files: Record<string, string> }> {
  const model = makeModel(TARGETS, undefined, extra, ['test'])
  const kit = model.main[KIT]
  const { fs, vol } = memfs({})
  const generator = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
  const cwd = process.cwd()
  try {
    process.chdir(SCAFFOLD)
    const res = await generator.generate({ model, root: makeRoot() })
    strictEqual(res.ok, true, 'generation did not report ok')
  }
  finally { process.chdir(cwd) }

  const files: Record<string, string> = {}
  for (const [file, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
    const rel = Path.relative(STAGE, file).split(Path.sep).join('/')
    if (null != content && rel.endsWith('.md') && !rel.includes('.jostraca/')) files[rel] = content
  }
  return { kit, files }
}

function howto(doc: string): string {
  const at = doc.indexOf('\n## How-to guides\n')
  ok(-1 < at, 'no "## How-to guides"')
  const rest = doc.slice(at + 1)
  const next = rest.indexOf('\n## ', 3)
  return -1 === next ? rest : rest.slice(0, next)
}

// The how-to's code blocks that build a client outside test mode.
function constructions(files: Record<string, string>, t: string): string[] {
  return (howto(files[t + '/README.md']).match(/```[a-z]*\n[\s\S]*?```/g) ?? [])
    .filter((block: string) => CTOR[t].test(block) && !TEST_MODE.test(block))
}

// The how-to less what passing the credential adds besides the lines that
// name it: Python's import of os, and the count a C map is built with.
function less(text: string, names: string[]): string {
  return text.split('\n').filter((line: string) => !names.some((n: string) => line.includes(n)))
    .join('\n').replace(/^import os\n\n/gm, '').replace(/\bcmap\(\d+,/g, 'cmap(N,')
}


describe('the how-to guides build each client with the credential a project requires', () => {
  const built: Record<string, { kit: any, files: Record<string, string> }> = {}

  before(async () => {
    built.key = await generate(KEY)
    built.keyRequired = await generate(KEY + REQUIRED)
    built.basic = await generate(BASIC)
    built.basicRequired = await generate(BASIC + REQUIRED)
  })

  test('every SDK target has a how-to here', () => {
    strictEqual(TARGETS.length, 20, TARGETS.join(' '))
  })

  test('the credential fact names the options each project refuses a client without', () => {
    deepStrictEqual(Object.fromEntries(Object.entries(built).map(([name, { kit }]) =>
      [name, fact(kit, 'auth').credential])),
      { key: [], keyRequired: ['token'], basic: [], basicRequired: ['username', 'password'] })
  })

  for (const name of ['keyRequired', 'basicRequired']) {
    test(name + ': each how-to construction outside test mode passes each option the fact ' +
      'lists', () => {
      const { kit, files } = built[name]
      const credential: string[] = fact(kit, 'auth').credential
      const missing: string[] = []
      for (const t of TARGETS) {
        for (const block of constructions(files, t)) {
          for (const option of credential) {
            if (!new RegExp('\\b' + option + '\\b').test(block)) {
              missing.push(t + ' does not pass ' + option + ':\n' + block)
            }
          }
        }
      }
      deepStrictEqual(missing, [])
      // C++'s how-to builds only test clients; every other target builds one outside test mode.
      deepStrictEqual(TARGETS.filter((t: string) => 0 === constructions(files, t).length), ['cpp'])
    })
  }

  for (const [open, required] of [['key', 'keyRequired'], ['basic', 'basicRequired']]) {
    test(open + ': without required, no how-to construction reads the credential, and the ' +
      'how-to is the requiring project\'s less it', () => {
      const env = fact(built[open].kit, 'env')
      const needs: string[] = fact(built[open].kit, 'auth').needs
      ok(0 < needs.length, 'the scheme takes no credential at construction, so nothing is tested')
      const names = [...needs, ...needs.map((n: string) => env[n])]
      const reads: string[] = []
      for (const t of TARGETS) {
        for (const block of constructions(built[open].files, t)) {
          reads.push(...needs.filter((n: string) => block.includes(env[n])).map((n: string) =>
            t + ' reads ' + env[n] + ':\n' + block))
        }
      }
      deepStrictEqual(reads, [])
      const doc = (name: string, t: string) => less(howto(built[name].files[t + '/README.md']), names)
      deepStrictEqual(TARGETS.filter((t: string) => doc(required, t) !== doc(open, t)), [])
    })
  }
})
