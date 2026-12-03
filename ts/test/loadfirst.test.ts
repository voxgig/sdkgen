
import { test } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


const DIST = Path.resolve(__dirname, '..', 'dist')


function jsFiles(dir: string): string[] {
  return Fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = Path.join(dir, entry.name)
    return entry.isDirectory() ? jsFiles(path) : path.endsWith('.js') ? [path] : []
  }).sort()
}


// The full suite loads modules in one order, and an import cycle that reaches
// a constant before it exists fails only for a caller that starts elsewhere.
test('every module loads when it is the first one required', () => {
  const files = jsFiles(DIST)
  ok(100 < files.length, 'found ' + files.length + ' modules under ' + DIST)

  const failed: string[] = []
  for (const file of files) {
    for (const key of Object.keys(require.cache)) {
      if (key.startsWith(DIST)) {
        delete require.cache[key]
      }
    }
    try {
      require(file)
    }
    catch (err: any) {
      failed.push(Path.relative(DIST, file) + ': ' + err.message)
    }
  }

  deepStrictEqual(failed, [])
})
