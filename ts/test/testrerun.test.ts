import { test, describe, before } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import Path from 'node:path'

import { memfs } from 'memfs'

import { SdkGen } from '../dist/sdkgen.js'
import { STAGE, SCAFFOLD, layeredFs, makeLog, makeModel, makeRoot } from './generateharness'
import { recipeLines } from './makerecipes'


// Go and Gradle replay the last test result while they see no change to an
// input, and a file a test opens outside its sources is not one.

const norm = (path: string) => Path.posix.normalize(path)

const literals = (text: string) => [...text.matchAll(/"([^"]*)"/g)].map((m) => m[1])


// The relative paths the kotlin tests open, from the module directory.
function kotlinReads(out: Record<string, string>): string[] {
  const reads = new Set<string>()
  for (const [path, text] of Object.entries(out)) {
    if (!/^kotlin\/test\/.*\.kt$/.test(path)) continue
    for (const m of text.matchAll(/Paths\.get\(\s*((?:"[^"]*"\s*,\s*)*"[^"]*")\s*\)/g)) {
      reads.add(norm(literals(m[1]).join('/')))
    }
    for (const m of text.matchAll(/const val \w+ = "([^":]*\/[^":]*\.\w+)"/g)) {
      reads.add(norm(m[1]))
    }
    for (const m of text.matchAll(/arrayOf\("[^"]+",\s*((?:"[^"]*"\s*\+\s*File\.separator\s*\+\s*)*"[^"]*")\)/g)) {
      reads.add(norm(literals(m[1]).join('/')))
    }
  }
  return [...reads].sort()
}


describe('a generated suite runs again when a file it reads changes', () => {

  let out: Record<string, string> = {}

  before(async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
    const cwd = process.cwd()
    process.chdir(SCAFFOLD)
    try {
      const res = await sdkgen.generate({ model: makeModel(['go', 'kotlin']), root: makeRoot() })
      strictEqual(res.ok, true, 'generation did not report ok')
    }
    finally {
      process.chdir(cwd)
    }
    const stage = STAGE.split('\\').join('/').replace(/^[A-Za-z]:/, '') + '/'
    for (const [path, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
      const key = path.split('\\').join('/').replace(/^[A-Za-z]:/, '')
      if (key.startsWith(stage) && null != content) out[key.slice(stage.length)] = content
    }
  })


  test('go: every go test command runs the tests rather than report the last run', () => {
    deepStrictEqual(recipeLines(out['go/Makefile'], 'test', false), ['go test -count=1 ./... -v'])

    const commands = Object.keys(out).sort()
      .filter((path) => path.startsWith('go/') || !path.includes('/'))
      .flatMap((path) => out[path].split('\n').map((line) => path + ': ' + line.trim()))
      .filter((line) => /\bgo test (-|\.\/)/.test(line) && !/^[^:]+: (#|\/\/)/.test(line))
    ok(commands.some((line) => line.startsWith('go/README.md: ')),
      'no go test command in the README: ' + commands.join('\n'))
    deepStrictEqual(commands.filter((line) => !/\sgo test -count=1\s/.test(line)), [])
  })


  test('kotlin: the test task declares every file the tests read as an input', () => {
    const task = /^tasks\.test \{[\s\S]*?^\}/m.exec(out['kotlin/build.gradle.kts'])![0]
    const trees = [...task.matchAll(/inputs\.files\(fileTree\(("[^"]*")\)\)/g)]
      .map((m) => norm(literals(m[1])[0]))
    const files = [...task.matchAll(/inputs\.files\(((?:"[^"]*"(?:,\s*)?)+)\)/g)]
      .flatMap((m) => literals(m[1]).map(norm))
    deepStrictEqual(trees, ['../.sdk/test'])

    const reads = kotlinReads(out)
    for (const path of ['../.env.local', '../.sdk/test/test.json', 'test/sdk-test-control.json',
      'README.md', 'REFERENCE.md', '../README.md']) {
      ok(reads.includes(path), 'the scan did not find the tests reading ' + path + ': ' + reads.join(', '))
    }
    ok(reads.some((path) => /^\.\.\/\.sdk\/test\/entity\/[^/]+\/\w+TestData\.json$/.test(path)),
      'the scan did not find an entity test reading its data: ' + reads.join(', '))

    deepStrictEqual(reads.filter((path) =>
      !files.includes(path) && !trees.some((tree) => path.startsWith(tree + '/'))), [],
    'the tests read these, and Gradle does not run them again when one changes')
  })

})
