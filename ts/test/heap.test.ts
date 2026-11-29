import { test, describe } from 'node:test'
import { deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'


// Each target's trees are written and released before the next target is
// defined, so the heap a run needs is the largest target's, not the sum. One
// target of this fixture needs most of the limit; several held together need
// well over it.
const ENTITIES = 120
const TARGETS = ['go', 'php', 'py', 'ts']
const HEAP_MB = 240


describe('generating a large SDK', () => {

  test('several targets fit the heap one of them needs', () => {
    const out = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-heap-'))
    try {
      const res = spawnSync(process.execPath, [
        '--max-old-space-size=' + HEAP_MB,
        Path.join(__dirname, 'heapchild.js'), String(ENTITIES), TARGETS.join(','), out,
      ], { encoding: 'utf8', timeout: 600000 })

      deepStrictEqual({ status: res.status, signal: res.signal }, { status: 0, signal: null },
        String(res.stderr).split('\n').filter((l) => !/^\s+at /.test(l)).slice(-20).join('\n'))
      deepStrictEqual(JSON.parse(String(res.stdout).trim().split('\n').pop() as string).generated,
        TARGETS)
    }
    finally {
      Fs.rmSync(out, { recursive: true, force: true })
    }
  })
})
