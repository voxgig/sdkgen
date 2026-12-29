import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


// The timeout feature runs an attempt on a copy of its call, and an explain
// record holds a copy of its result where clean is off. The other targets copy
// an object whole; swift lists the fields, so one left out is empty there.

const CORE = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm', 'swift',
  'Sources', 'ProjectNameSDK', 'core')

const STORED =
  /^ {2}(?:(?:public|internal|private|fileprivate)(?:\(set\))? )*(?:weak )?(?:var|let) (\w+)[^{\n]*$/gm

// The copy holds its client itself, so it needs no weak reference to it.
const LEFT: Record<string, string[]> = { Context: ['ownerClient'] }


describe('swift: the copy of a call an attempt runs on, and of a result', () => {

  for (const name of ['Context', 'Control', 'Spec', 'Result']) {
    test(name + ' carries every stored property', () => {
      const source = Fs.readFileSync(Path.join(CORE, name + '.swift'), 'utf8')
      const copy = source.match(/^ {2}init\(copying \w+: \w+\) \{\n([\s\S]*?)^ {2}\}$/m)
      ok(null != copy, name + ' has no init(copying:)')

      const stored = [...source.matchAll(STORED)].map((m) => m[1])
      ok(5 < stored.length, name + ': the pattern does not see its stored properties')
      const copied = [...copy[1].matchAll(/^ {4}(\w+) = /gm)].map((m) => m[1])
      deepStrictEqual(copied.sort(),
        stored.filter((field) => !(LEFT[name] ?? []).includes(field)).sort())
    })
  }
})
